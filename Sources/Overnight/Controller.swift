import AppKit
import IOKit.pwr_mgt
import notify
import OvernightCore
import UserNotifications

/// Connects the engine to the Mac: turns what macOS and the agents report into
/// ticks, keeps the one timer, and carries out what the engine decides. All of
/// it runs on the main queue.
final class Controller: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let home: String
    let data: String
    let log: EventLog
    let connections: Connections
    let login: Login
    let engine: Engine
    let updates = Updates()
    private let helper: Helper
    private let inbox: Inbox
    private let stirs = Stirs()
    private var menuBar: MenuBar!
    private var settingsWindow: SettingsWindow?
    private let timer = DispatchSource.makeTimerSource(queue: .main)
    private var powerTokens: [Int32] = []
    private var percentToken: Int32?
    private var rootPort: IONotificationPortRef?

    /// Phone alerts on their way, and what waits for them.
    private var sending = 0
    private var afterSending: (() -> Void)?

    /// The password prompt is up, or the helper is starting.
    private(set) var arming = false
    private(set) var statuses: [Agent: Connections.Status] = [:]
    /// Whether Claude goes on after a usage limit. Looked up when you look.
    private(set) var autoContinue = Connections.AutoContinue.on
    private(set) var scan: [Storage.Item]?
    private(set) var scannedAt: Date?
    private(set) var scanning = false

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    init(home: String, data: String) {
        self.home = home
        self.data = data
        log = EventLog(path: data + "/events.jsonl")
        let helpers = Bundle.main.bundlePath + "/Contents/Helpers"
        connections = Connections(home: home, bundledHook: helpers + "/overnight-hook")
        login = Login(home: home, executable: Bundle.main.executablePath ?? "")
        helper = Helper(dir: data + "/ctl", binary: helpers + "/overnight-helper")
        inbox = Inbox(dir: connections.inbox)
        engine = Engine(world: World(), settings: Settings.load(data + "/settings.json"))
        super.init()
    }

    func applicationDidFinishLaunching(_: Notification) {
        menuBar = MenuBar(self)
        log.closeOpenRun()
        connectEngine()
        login.defaultOn(data: data)
        if statuses.isEmpty { readStatuses() }
        // An update may have brought a new hook.
        if engine.connected || statuses[.codex] == .needsTrust { try? connections.installHook() }
        adoptRunning()
        inbox.start()
        observe()
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        tick()
        if access(data + "/.welcomed", F_OK) != 0 {
            FileManager.default.createFile(atPath: data + "/.welcomed", contents: nil)
            // The menu bar has to place the icon before anything can hang from it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.menuBar.open() }
        }
    }

    func applicationWillTerminate(_: Notification) {
        // The helper also lets go by itself once this process is gone; this
        // just makes it immediate, and explains it in the log.
        if engine.armed { engine.disarm("Overnight was quit.") }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { menuBar.open() }
        return false
    }

    private func connectEngine() {
        engine.world.setHold = { [helper] in helper.hold($0) }
        engine.world.sleep = { [helper] in helper.sleep() }
        engine.world.release = { [unowned self] in
            engine.releasing = helper.pid != nil
            // With the lid closed the Mac sleeps right after this. curl gives up
            // after 10 s, so an alert can't keep it awake for longer.
            if sending > 0 { afterSending = { [helper] in helper.release() } } else { helper.release() }
        }
        engine.world.log = { [log] in log.append($0, $1, battery: $2) }
        engine.world.notify = { [unowned self] in note($0, $1, $2) }
        engine.world.withdraw = { [unowned self] in takeBack(Alert.asks.subject) }
        engine.autoContinue = { [connections] in connections.autoContinue() == .on }
        helper.stopped = { [unowned self] in
            engine.releasing = arming
            engine.armed ? engine.helperStopped() : engine.tick()
            changed()
        }
        helper.reapplied = { [unowned self] in engine.holdReapplied() }
        inbox.received = { [unowned self] messages in
            for m in messages {
                engine.sessions.apply(m)
                if statuses[m.agent] == .needsTrust {
                    connections.heard(m.agent)
                    readStatuses()
                }
            }
            tick()
        }
        stirs.stirred = { [unowned self] agent, id, wrote in
            if engine.sessions.stir(agent, id, wrote: wrote, soon: Mac.userActive(), Date()) { tick() }
        }
        inbox.exited = { [unowned self] pid in
            engine.sessions.remove(pid: pid)
            tick()
        }
    }

    // MARK: Time and the Mac

    private func observe() {
        let tick = { [weak self] (_: Notification) in self?.tick() ?? () }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: tick)
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: tick)
        // Asking once is what turns the notifications on.
        _ = ProcessInfo.processInfo.thermalState
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main, using: tick)
        listen("com.apple.system.powersources.source").map { powerTokens.append($0) }

        // The lid. The power manager reports it with a few other things.
        guard let port = IONotificationPortCreate(0) else { return }
        IONotificationPortSetDispatchQueue(port, .main)
        rootPort = port
        var n: io_object_t = 0
        IOServiceAddInterestNotification(port, Mac.rootDomain, kIOGeneralInterest, { me, _, type, _ in
            // kIOPMMessageClamshellStateChange, a macro Swift can't import.
            if type == 0xE003_4100 { Unmanaged<Controller>.fromOpaque(me!).takeUnretainedValue().tick() }
        }, Unmanaged.passUnretained(self).toOpaque(), &n)
    }

    private func listen(_ name: String) -> Int32? {
        var token: Int32 = 0
        let ok = notify_register_dispatch(name, &token, .main) { [weak self] _ in self?.tick() }
        return ok == NOTIFY_STATUS_OK ? token : nil
    }

    func tick() {
        engine.tick()
        updates.tick(self)
        changed()
    }

    /// Sets the timer for the next deadline, and shows what changed.
    func changed() {
        stirs.follow(engine.sessions)
        // The battery's percentage only matters while its floor does.
        if engine.armed, percentToken == nil {
            percentToken = listen("com.apple.system.powersources.percent")
        } else if !engine.armed, let t = percentToken {
            notify_cancel(t)
            percentToken = nil
        }
        var due = min(engine.next, updates.next)
        // The temperature and the moon move while someone looks at them.
        if menuBar.isOpen || settingsWindow?.live == true { due = min(due, Date() + 30) }
        let wait = max(0.1, due.timeIntervalSinceNow)
        // Wall time, so a deadline that passes during sleep is due on waking.
        // The longer the wait, the more macOS may shift it to join another wake.
        timer.schedule(wallDeadline: .now() + wait, leeway: .milliseconds(Int(min(wait * 100, 60_000))))
        menuBar.refresh()
        settingsWindow?.refresh()
    }

    // MARK: Your buttons

    func toggle() { engine.armed ? disarm("You stopped it.") : arm() }

    func arm() {
        guard !arming, !engine.armed else { return }
        arming = true
        engine.releasing = true
        engine.error = nil
        if afterSending != nil {
            afterSending = nil
            helper.release()
        }
        askForNotifications()
        adoptRunning()
        changed()
        helper.start { [self] failure in
            arming = false
            engine.releasing = false
            // The password prompt closed the popover, and this is its answer.
            defer { menuBar.open() }
            if let failure {
                engine.error = failure
                return tick()
            }
            if !engine.settings.armedBefore { change { $0.armedBefore = true } }
            engine.arm()
            changed()
        }
    }

    func disarm(_ reason: String) {
        engine.disarm(reason)
        changed()
    }

    func sleepNow() {
        menuBar.close()
        if engine.armed {
            engine.sleepOnce()
            return changed()
        }
        // pmset quietly does nothing while sleep is disabled.
        guard !Mac.sleepDisabled() else {
            engine.error = "Sleep is turned off on this Mac (pmset disablesleep), so it can\u{2019}t sleep. Start and stop Overnight once to turn it back on."
            return changed()
        }
        Command.run("/usr/bin/pmset", ["sleepnow"])
    }

    func change(_ edit: (inout Settings) -> Void) {
        var s = engine.settings
        edit(&s)
        guard s != engine.settings else { return }
        engine.settings = s
        do { try s.save(data + "/settings.json") } catch { engine.error = "Overnight can\u{2019}t save its settings: \(error.localizedDescription)" }
        tick()
    }

    func openSettings(_ tab: SettingsWindow.Tab = .general) {
        menuBar.close()
        if settingsWindow == nil {
            settingsWindow = SettingsWindow(self)
            settingsWindow!.closed = { [weak self] in
                self?.settingsWindow = nil
                giveBackMemory()
            }
        }
        settingsWindow!.show(tab)
    }

    func open(_ url: String) { NSWorkspace.shared.open(URL(string: url)!) }

    func reportProblem() {
        open(Links.issue(version: Self.version, macOS: ProcessInfo.processInfo.operatingSystemVersionString))
    }

    /// Brings the app a session runs in to the front: the terminal, or the agent's own.
    func reveal(_ s: Session) {
        var pid = s.pid
        for _ in 0..<12 where pid > 1 {
            if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular {
                menuBar.close()
                app.activate(options: .activateIgnoringOtherApps)
                return
            }
            pid = Processes.parent(pid)
        }
    }

    // MARK: Agents

    func readStatuses() {
        for a in Agent.allCases { statuses[a] = connections.status(a) }
        engine.connected = statuses.values.contains(.on)
        autoContinue = statuses[.claude] == .on ? connections.autoContinue(Running.claude(connections.claudeFolder).versions) : .on
    }

    private func adoptRunning() {
        guard statuses[.claude] == .on else { return }
        for m in Running.claude(connections.claudeFolder).working {
            engine.sessions.adopt(m)
            inbox.follow(m.pid)
        }
    }

    /// `done` gets nil, or what went wrong.
    func connect(_ a: Agent, done: @escaping (String?) -> Void) {
        let finish = { [self] (interrupt: Bool) in
            var failure: String?
            do { try connections.connect(a, interrupt: interrupt) } catch { failure = error.localizedDescription }
            readStatuses()
            adoptRunning()
            inbox.start()
            askForNotifications()
            tick()
            done(failure)
        }
        guard a == .claude else { return finish(true) }
        // Only a recent Claude Code knows every event; ask each one here.
        var versions = Running.claude(connections.claudeFolder).versions
        guard let claude = connections.claudeCommand else { return finish(Connections.knowsInterrupt(versions)) }
        Command.run(claude, ["--version"]) { _, out, _ in
            if let v = out.split(separator: " ").first { versions.append(String(v)) }
            finish(Connections.knowsInterrupt(versions))
        }
    }

    func disconnect(_ a: Agent) -> String? {
        do { try connections.disconnect(a) } catch { return error.localizedDescription }
        engine.sessions.remove(a)
        readStatuses()
        tick()
        return nil
    }

    // MARK: Notifications

    /// The bundle macOS files notifications under; missing when the program is run bare.
    private var center: UNUserNotificationCenter? { Bundle.main.bundleIdentifier == nil ? nil : .current() }

    /// Asked for while you're here, so the first one at night isn't a question.
    private func askForNotifications() {
        center?.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func note(_ alert: Alert, _ title: String, _ body: String) {
        let s = engine.settings
        if s.onMac(alert) { show(title, body, about: alert.subject) }
        guard s.phoneAlerts, !s.ntfyURL.isEmpty, s.onPhone(alert), !s.phoneOnlyWhenAway || engine.away else { return }
        sending += 1
        Phone.send(s.ntfyURL, title, body, about: alert.subject) { [self] failure in
            sending -= 1
            if sending == 0, let next = afterSending {
                afterSending = nil
                next()
            }
            if let failure { log.append("phone_failed", "Phone alert not sent: \(failure)") }
        }
    }

    /// Takes the place of an earlier one about the same thing, so a night leaves
    /// a few notifications and not a pile.
    func show(_ title: String, _ body: String, about: String = "overnight") {
        guard let center else { return }
        center.delegate = self
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        center.add(UNNotificationRequest(identifier: about, content: c, trigger: nil))
    }

    func takeBack(_ about: String) { center?.removeDeliveredNotifications(withIdentifiers: [about]) }

    func userNotificationCenter(_: UNUserNotificationCenter, willPresent _: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) { done([.banner, .list]) }

    func userNotificationCenter(_: UNUserNotificationCenter, didReceive _: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        DispatchQueue.main.async { self.menuBar.open() }
        done()
    }

    // MARK: Storage

    func scanStorage() {
        guard !scanning else { return }
        scanning = true
        changed()
        Storage.scan(home: home) { [self] items in
            scanning = false
            scan = items
            scannedAt = Date()
            changed()
        }
    }

    var popoverOpen: Bool { menuBar.isOpen }
    func openPopover() { menuBar.open() }
}

/// Looks for new versions, and installs one when you ask, or by itself when
/// that's on. Never while the Mac is being kept awake.
final class Updates {
    private(set) var found: Release?
    private(set) var installing = false
    private(set) var error: String?
    private(set) var next = Date() + 60
    private var checking = false

    func tick(_ c: Controller) {
        let s = c.engine.settings
        guard s.checkUpdates else { return next = .distantFuture }
        if next == .distantFuture || Date() >= next {
            next = Date() + 6 * 3600
            check(c)
        }
        if s.installUpdates, found != nil, error == nil, !c.engine.armed, !c.arming, !c.popoverOpen { install(c, byItself: true) }
    }

    /// `answer` is for a check you asked for: it always says something.
    func check(_ c: Controller, answer: Bool = false) {
        guard !checking, !installing else { return }
        checking = true
        Updater.check(current: Controller.version) { [self] result in
            checking = false
            switch result {
            case .failure(let e): if answer { c.show("Couldn\u{2019}t check for updates", e.localizedDescription) }
            case .success(nil):
                found = nil
                if answer { c.show("Overnight is up to date", "You have version \(Controller.version).") }
            case .success(let r?):
                found = r
                error = nil
                announce(r, c, quiet: answer)
                if answer { c.openPopover() }
            }
            c.changed()
        }
    }

    private func announce(_ r: Release, _ c: Controller, quiet: Bool) {
        let seen = c.data + "/update-announced"
        if let d = FileManager.default.contents(atPath: seen), String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == r.version { return }
        FileManager.default.createFile(atPath: seen, contents: Data(r.version.utf8))
        c.log.append("update_available", "Overnight \(r.version) is available")
        if !quiet {
            c.show("Overnight \(r.version) is available", c.engine.settings.installUpdates
                ? "It installs by itself after this run." : "Open Overnight to update.")
        }
    }

    /// During a run this is your Stop and Update. The run goes on until the new
    /// app is in place, so an update that fails doesn't cost you the night.
    func install(_ c: Controller, byItself: Bool = false) {
        guard let r = found, !installing, !c.arming else { return }
        let e = c.engine, run = e.armedAt, lid = e.world.lidClosed()
        installing = true
        error = nil
        c.changed()
        Updater.install(r, bundle: Bundle.main.bundleURL, mayInstall: {
            // A run you started since, or closed the lid on, is one you want.
            !c.arming && (!e.armed || e.armedAt == run && (lid == true || e.world.lidClosed() != true))
        }) { [self] result in
            installing = false
            if case .failure(let e) = result {
                error = e.localizedDescription
                return c.changed()
            }
            if e.armed {
                e.disarm("Stopped to update to \(r.version).")
                // The new app opens its popover, to start again from.
                unlink(c.data + "/.welcomed")
            }
            c.log.append("updated", "Updated to \(r.version)")
            if byItself { c.show("Overnight updated to \(r.version)", "It was installed automatically.") }
            Updater.relaunch(bundle: Bundle.main.bundleURL)
            NSApp.terminate(nil)
        }
    }
}
