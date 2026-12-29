import AppKit
import OvernightCore

/// What a left click shows: whether the Mac stays awake, what the agents are
/// doing, and what needs you. Everything else is in Settings.
final class PopoverContent: NSViewController {
    private unowned let c: Controller
    private let sky = Sky()
    private let top = NSStackView()
    private let body = NSStackView()
    private var topShown: [String] = [], bodyShown: [String] = []
    /// Read once per opening; names don't change while you look.
    private var titles: [String: String] = [:]
    private var lastRun: EventLog.Summary?
    /// The meters fill once, as the popover opens.
    private var opened = false
    /// The prompt that's on the clipboard.
    private var copied: String?
    static let width: CGFloat = 340
    var resized: () -> Void = {}

    init(_ c: Controller) {
        self.c = c
        super.init(nibName: nil, bundle: nil)
        let run = EventLog.summarize(c.log.read(since: Date() - 40 * 3600), now: Date())
        if let end = run?.to, Date().timeIntervalSince(end) < 16 * 3600, hidden != run!.from.timeIntervalSince1970 { lastRun = run }
    }
    required init?(coder _: NSCoder) { nil }

    /// The run whose summary you hid.
    private var hidden: Double {
        get { UserDefaults.standard.double(forKey: "hiddenRun") }
        set { UserDefaults.standard.set(newValue, forKey: "hiddenRun") }
    }

    /// Agents on this Mac you said you don't use.
    private var unused: [String] {
        get { UserDefaults.standard.stringArray(forKey: "unusedAgents") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "unusedAgents") }
    }
    private var unconnected: Agent? {
        let skip = unused
        return Agent.allCases.first { c.statuses[$0] == .off && !skip.contains($0.rawValue) }
    }

    override func loadView() {
        for (s, spacing, above) in [(top, 5.0, Sky.height + 6), (body, 14.0, 16.0)] {
            s.orientation = .vertical
            s.alignment = .leading
            s.spacing = spacing
            s.edgeInsets = NSEdgeInsets(top: above, left: 16, bottom: 14, right: 16)
            s.wantsLayer = true
        }
        sky.embed(top)
        let all = stack([sky, body], spacing: 0)
        all.filled()
        all.translatesAutoresizingMaskIntoConstraints = false
        all.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        view = all
        refresh()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        resized()
    }

    /// Rebuilds a half only when what it says has changed.
    func refresh() {
        // Not under an open menu.
        if RunLoop.main.currentMode == .eventTracking {
            return DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refresh() }
        }
        let e = c.engine
        let status = e.status
        let morning = e.armed ? nil : lastRun
        sky.show(look(morning))
        let topNow = [status.title, status.detail, "\(e.armed)\(c.arming)\(e.pausing)\(morning != nil)\(e.settings.armedBefore)", e.error ?? ""]
        if topNow != topShown {
            topShown = topNow
            let views = header(status, morning)
            fill(top, views)
            if let i = views.firstIndex(where: { $0 is NSButton }) {
                top.setCustomSpacing(14, after: views[i - 1])
                if i > 2 { top.setCustomSpacing(10, after: views[1]) } // the facts of the morning
                if i + 1 < views.count { top.setCustomSpacing(8, after: views[i]) }
            }
        }
        let u = c.updates
        let sessions = shownSessions
        let limit = e.limit
        let p = e.power
        let bodyNow = ["\(e.settings.mode)\(e.settings.stopEnabled)\(e.connected)\(e.diskLow)\(e.sleepDisabled)\(e.armed)\(c.arming)", footer, "\(vitals(p))", "\(c.autoContinue)", copied ?? "",
                       u.found?.version ?? "", "\(u.installing)", u.error ?? "", "\(String(describing: limit))"]
            + sessions.map { "\($0.agent)\($0.id)\($0.activity)\($0.holds)" + state($0).text } + c.statuses.map { "\($0.key)\($0.value)" }.sorted() + unused
        if bodyNow != bodyShown {
            bodyShown = bodyNow
            fill(body, controls() + notices(limit) + list(sessions) + [vitalsRow(p), footerRow])
            opened = true
        }
    }

    private func fill(_ s: NSStackView, _ views: [NSView]) {
        if !s.arrangedSubviews.isEmpty { Motion.fade(s) }
        s.setViews(views, in: .top)
        s.filled()
    }

    // MARK: Top

    /// The moon crosses from when you turned it on to the stop time.
    private func look(_ morning: EventLog.Summary?) -> Sky.Look {
        let e = c.engine
        if let m = morning, let to = m.to { return .init(hour: .morning, progress: 1, from: Mac.clock(m.from), to: Mac.clock(to)) }
        guard let from = e.armedAt else {
            return .init(to: e.settings.nextStop(after: Date()).map(Mac.clock) ?? "")
        }
        // Past the stop time by a little is still the end of the night.
        let done = e.stopsAt.map { min(1, Date().timeIntervalSince(from) / max(60, $0.timeIntervalSince(from))) } ?? 0.5
        return .init(hour: e.holding ? .night : .dusk, progress: done, from: Mac.clock(from), to: e.stopsAt.map(Mac.clock) ?? "")
    }

    private func header(_ status: (title: String, detail: String), _ morning: EventLog.Summary?) -> [NSView] {
        let e = c.engine
        let soft = NSColor.white.withAlphaComponent(0.78)
        var views: [NSView] = []
        if let m = morning, let to = m.to {
            let hour = Calendar.current.component(.hour, from: to)
            views += [label((4..<13).contains(hour) ? "Last night" : "Your last run", 18, .semibold, .white),
                      label(sentence(m.endedBy), 12, .regular, soft)]
            var facts = [("Agents worked", duration(m.worked)), ("Held awake", duration(m.held))]
            if let a = m.batteryStart, let b = m.batteryEnd { facts.append(("Battery", "\(a)% → \(b)%")) }
            let columns = stack(facts.map { stack([label($0.1, 13, .semibold, .white, lines: 1), label($0.0, 11, .regular, soft, lines: 1)], spacing: 1) }, .horizontal, spacing: 20)
            views.append(columns)
        } else {
            views += [label(status.title, 18, .semibold, .white), label(status.detail, 12, .regular, soft)]
        }
        let b = SkyButton(c.arming ? "Waiting for your password…" : e.armed ? "Let it sleep" : "Keep awake tonight", gold: !e.armed) { [unowned self] in
            lastRun = nil
            c.toggle()
        }
        b.isEnabled = !c.arming
        if !e.armed { b.keyEquivalent = "\r" }
        views.append(b)
        if e.armed, !e.pausing {
            let s = link("Sleep now", soft, size: 12) { [unowned self] in c.sleepNow() }
            s.toolTip = "Sleeps the Mac once. Overnight stays on and keeps it awake again when you\u{2019}re back."
            views.append(centered(s))
        } else if morning != nil {
            views.append(centered(link("Hide this summary", soft, size: 12) { [unowned self] in
                hidden = morning!.from.timeIntervalSince1970
                lastRun = nil
                refresh()
            }))
        } else if !e.armed, !e.settings.armedBefore {
            views.append(label("macOS asks for your password once a night.", 11, .regular, soft))
        }
        if let error = e.error { views.append(label(error, 12, .regular, NSColor(srgbRed: 1, green: 0.72, blue: 0.68, alpha: 1))) }
        return views
    }

    private func centered(_ v: NSView) -> NSView {
        let box = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(v)
        NSLayoutConstraint.activate([v.centerXAnchor.constraint(equalTo: box.centerXAnchor), v.topAnchor.constraint(equalTo: box.topAnchor),
                                     v.bottomAnchor.constraint(equalTo: box.bottomAnchor)])
        return box
    }

    private func sentence(_ s: String?) -> String {
        guard let s, !s.isEmpty else { return "" }
        return s.hasSuffix(".") ? s : s + "."
    }

    // MARK: Body

    private func controls() -> [NSView] {
        let s = c.engine.settings
        let modes = NSSegmentedControl(labels: ["While agents work", "All night"], trackingMode: .selectOne, target: nil, action: nil)
        modes.selectedSegment = s.mode == .agents ? 0 : 1
        modes.segmentDistribution = .fillEqually
        modes.setAccessibilityLabel("Stay awake")
        modes.on { [unowned self, unowned modes] in c.change { $0.mode = modes.selectedSegment == 0 ? .agents : .night } }
        let time = NSDatePicker()
        time.datePickerStyle = .textFieldAndStepper
        time.datePickerElements = .hourMinute
        time.isEnabled = s.stopEnabled
        time.widthAnchor.constraint(equalToConstant: time.intrinsicContentSize.width + 8).isActive = true
        time.setAccessibilityLabel("Stop time")
        let day = Calendar.current.startOfDay(for: Date())
        time.dateValue = Calendar.current.date(bySettingHour: s.stopAt / 60, minute: s.stopAt % 60, second: 0, of: day) ?? day
        time.on { [unowned self, unowned time] in
            let t = Calendar.current.dateComponents([.hour, .minute], from: time.dateValue)
            c.change { $0.stopAt = t.hour! * 60 + t.minute! }
        }
        return [modes, row(check("Stop at", s.stopEnabled) { [unowned self] on in c.change { $0.stopEnabled = on } }, time)]
    }

    private func notices(_ limit: Engine.LimitView?) -> [NSView] {
        let e = c.engine
        var views: [NSView] = []
        if let r = c.updates.found {
            let u = c.updates
            let b = button(u.installing ? "Updating…" : e.armed ? "Stop and Update" : "Update") { [unowned self] in c.updates.install(c) }
            b.controlSize = .small
            b.isEnabled = !u.installing && !c.arming
            let detail = u.installing
                ? e.armed ? "Downloading. Keep the lid open: this run ends when Overnight restarts." : "Downloading. Overnight restarts when it\u{2019}s done."
                : u.error ?? "You have \(Controller.version)." + (e.armed ? " Updating ends this run. To start again, you enter your password." : "")
            views.append(Card(.brand, [row(label("Overnight \(r.version) is available", 12, .semibold, lines: 1), b), label(detail, 11, .regular, .secondaryLabelColor),
                                       link("What\u{2019}s new") { [unowned self] in c.open(Links.release(r.version)) }]).wide())
        }
        if let limit {
            let one = limit.count == 1
            let title: String, text: String
            let at = limit.resetsAt.map(Mac.clock)
            if limit.paused {
                title = "Paused on a usage limit until \(at ?? "it resets")"
                text = e.autoContinue()
                    ? "\(one ? "The session" : "\(limit.count) sessions") should continue once the limit has reset and the Mac is awake."
                    : "Auto-continue is off, so \(one ? "it" : "they") won\u{2019}t continue without you."
            } else {
                title = one ? "A session stopped" : "\(limit.count) sessions stopped"
                text = "\(sentence(limit.message)) Open \(one ? "it" : "each one") and send \u{201C}continue\u{201D}\(at.map { " after \($0)" } ?? "")."
            }
            var card: [NSView] = [label(title, 12, .semibold), label(text, 11, .regular, .secondaryLabelColor)]
            if limit.agents.contains(Agent.claude.name), at != nil, !limit.paused || !e.autoContinue() {
                card.append(link("Make it continue by itself") { [unowned self] in c.openSettings(.agents) })
            }
            views.append(Card(limit.paused ? .systemOrange : .systemRed, card).wide())
        }
        let trust = c.statuses[.codex] == .needsTrust
        if !e.connected || trust {
            let b = button(trust ? "How to finish" : "Connect…") { [unowned self] in c.openSettings(.agents) }
            b.controlSize = .small
            views.append(Card(.brand, [
                label(trust ? "Codex needs your OK" : "Connect your agents", 12, .semibold),
                label(trust ? "Codex runs Overnight\u{2019}s hooks once you\u{2019}ve trusted them." :
                    "Then Overnight knows when they\u{2019}re working, done, or waiting for you. Until then it can only stay awake all night.", 11, .regular, .secondaryLabelColor), b]).wide())
        }
        if limit == nil, let card = continueCard { views.append(card) }
        // Its sessions would go unseen, and the Mac could sleep in the middle of one.
        if e.connected, !trust, let a = unconnected {
            let b = button("Connect…") { [unowned self] in c.openSettings(.agents) }
            b.controlSize = .small
            views.append(Card(.brand, [row(label("Not connected: \(a.product)", 12, .semibold), b),
                                       label("Overnight can\u{2019}t tell when it works, so the Mac may sleep in the middle of it."
                                           + (a.experimental ? " Support for it is experimental." : ""), 11, .regular, .secondaryLabelColor),
                                       link("I don\u{2019}t use it") { [unowned self] in
                                           unused.append(a.rawValue)
                                           refresh()
                                       }]).wide())
        }
        if e.diskLow {
            views.append(Card(.systemOrange, [
                row(label("Only \(Engine.gb(e.disk.free)) of disk space left", 12, .semibold, lines: 1), copyButton(Storage.cleanupPrompt)),
                label(copied == Storage.cleanupPrompt ? "Now paste it into any agent. It asks before it deletes anything." : "Any of your agents can clean up with this prompt.",
                      11, .regular, .secondaryLabelColor),
                link("What takes up space") { [unowned self] in c.openSettings(.storage) }]).wide())
        }
        return views
    }

    /// Claude is connected but would wait for you after a usage limit.
    private var continueCard: NSView? {
        let skip = "skipAutoContinue"
        guard [.off, .tooOld].contains(c.autoContinue), !UserDefaults.standard.bool(forKey: skip) else { return nil }
        return Card(.brand, [
            label("Claude won\u{2019}t go on after a usage limit", 12, .semibold),
            label(copied == SettingsWindow.resume ? "Now paste it into any agent. It shows you each change before it makes it."
                : c.autoContinue == .off ? "Auto-continue is off, so its sessions stay stopped after the limit resets. Any of your agents can fix that with this prompt."
                : "One of your sessions runs a Claude Code that\u{2019}s too old for auto-continue. Any of your agents can fix that with this prompt.",
                11, .regular, .secondaryLabelColor),
            row(link("Don\u{2019}t suggest this") { [unowned self] in
                UserDefaults.standard.set(true, forKey: skip)
                bodyShown = []
                refresh()
            }, copyButton(SettingsWindow.resume))]).wide()
    }

    private func copyButton(_ prompt: String) -> NSButton {
        let b = button(copied == prompt ? "Copied" : "Copy Prompt") { [unowned self] in
            copyText(prompt)
            copied = prompt
            refresh()
        }
        b.controlSize = .small
        return b
    }

    /// What needs you first, then what's working, then what you last used.
    private var shownSessions: [Session] {
        func rank(_ s: Session) -> Int { s.activity == .stopped || s.asks ? 0 : s.holds ? 1 : s.activity == .paused ? 2 : 3 }
        return Array(c.engine.sessions.all.sorted { (rank($0), $1.since) < (rank($1), $0.since) }.prefix(6))
    }

    private func state(_ s: Session) -> (text: String, color: NSColor, why: String) {
        switch s.activity {
        case .question: return ("asking you", .warn, "Asked you something and waits for your answer.")
        case .approval: return ("needs approval", .warn, "Waits for you to allow something.")
        case .stopped: return ("stopped", .bad, s.limit?.message ?? "Stopped before it was done.")
        case .paused: return ("paused", .warn, "Paused on the usage limit until it resets.")
        case .working: return ("working", .good, "Working since \(Mac.clock(s.since)).")
        case .idle where s.background: return ("in background", .good, "Its turn ended, but work it started is still going.")
        case .idle where s.settling: return ("finishing", .good, "Its turn just ended. Overnight is making sure nothing is still running.")
        case .idle: return (Mac.clock(s.since), .secondaryLabelColor, "Done.")
        }
    }

    private func title(_ s: Session) -> String {
        if let t = titles[s.id] { return t }
        let t = (s.agent == .claude ? Title.claude(pid: s.pid, c.connections.claudeFolder) : s.agent == .codex ? Title.codex(session: s.id, home: c.home) : nil)
            ?? s.project ?? "\(s.agent.name) session"
        titles[s.id] = t
        return t
    }

    private func list(_ sessions: [Session]) -> [NSView] {
        guard !sessions.isEmpty else {
            return c.engine.connected ? [label("No agent has reported in yet. Sessions show up here with their next message.", 12, .regular, .secondaryLabelColor)] : []
        }
        let rows = sessions.map { s -> NSView in
            let st = state(s), name = title(s)
            let sub = [s.name, s.project == name ? nil : s.project].compactMap { $0 }.joined(separator: " · ")
            let text = stack([label(name, 13, .regular, lines: 1), label(sub, 11, .regular, .secondaryLabelColor, lines: 1)], spacing: 1)
            let dot = Dot(s.holds && !s.asks ? .working : s.activity == .idle ? .quiet : .waiting, st.color)
            let r = SessionRow(views: [row(stack([dot, text], .horizontal, spacing: 10), label(st.text, 11, .medium, st.color, lines: 1))])
            r.filled()
            r.click = { [unowned self] in c.reveal(s) }
            r.toolTip = "\(name)\n\(st.why)\nClick to go to it."
            r.setAccessibilityLabel("\(name), \(sub), \(st.text)")
            return r
        }
        return [stack(rows, spacing: 11).filled()]
    }

    // MARK: What would end the night

    private struct Vital {
        var symbol: String, name: String, value: String, limit: String
        /// Of the meter's length.
        var at: Double, mark: Double?
        var color: NSColor
    }

    /// The battery and the heat, each next to the limit that lets the Mac sleep.
    private func vitals(_ p: Power) -> [Vital] {
        let s = c.engine.settings
        var all: [Vital] = []
        if let n = p.percent {
            let near = !p.onAC && n < s.batteryFloor + 10
            all.append(.init(symbol: p.onAC ? "bolt.fill" : "battery.75", name: "Battery", value: "\(n)%",
                             limit: p.onAC ? p.charging ? "Charging" : "Plugged in" : "Sleeps below \(s.batteryFloor)%",
                             at: Double(n) / 100, mark: Double(s.batteryFloor) / 100, color: near ? .warn : .good))
        }
        if let t = c.engine.world.heat() {
            let near = s.thermalGuard && t > Double(s.heatLimit) - 4
            all.append(.init(symbol: "thermometer", name: "Heat", value: Mac.degrees(t),
                             limit: heatLimit(s, t),
                             at: Heat.scale(t), mark: s.thermalGuard ? Heat.scale(Double(s.heatLimit)) : nil, color: near ? .warn : .good))
        }
        return all
    }

    private func heatLimit(_ s: Settings, _ now: Double) -> String {
        guard s.thermalGuard else { return "No limit" }
        let limit = Mac.degrees(Double(s.heatLimit))
        guard s.heatLidOnly else { return "Sleeps at \(limit)" }
        return s.overheats(now) ? "Too hot to close" : "Lid closed: max \(limit)"
    }

    private func vitalsRow(_ p: Power) -> NSView {
        let tiles = vitals(p).map { v -> NSView in
            let icon = NSImageView(image: NSImage(systemSymbolName: v.symbol, accessibilityDescription: nil) ?? NSImage())
            icon.symbolConfiguration = .init(pointSize: 11, weight: .medium)
            icon.contentTintColor = .secondaryLabelColor
            let value = label(v.value, 13, .semibold, lines: 1)
            value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            let head = row(stack([icon, label(v.name, 11, .regular, .secondaryLabelColor, lines: 1)], .horizontal, spacing: 4), value)
            let t = Tile([head, Meter(v.at, limit: v.mark, v.color, grows: !opened), label(v.limit, 11, .regular, .secondaryLabelColor, lines: 1)])
            t.click = { [unowned self] in c.openSettings(.general) }
            t.toolTip = v.name == "Heat" ? "Measured at the battery, the part that heat harms. The chip runs much hotter and protects itself.\nClick to change the limit, or when it counts."
                : (p.minutesLeft.map { "About \(duration(Double($0) * 60)) left.\n" } ?? "") + "Click to change the limit."
            t.setAccessibilityLabel("\(v.name) \(v.value). \(v.limit).")
            return t
        }
        let s = stack(tiles, .horizontal, spacing: 8)
        s.distribution = .fillEqually
        return s
    }

    private var footer: String { c.engine.sleepDisabled ? "Lid lock on" : "Lid lock off" }

    private var footerRow: NSView {
        let gear = NSButton(image: NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")!, target: nil, action: nil)
        gear.on { [unowned self] in c.openSettings() }
        gear.isBordered = false
        gear.toolTip = "Settings"
        gear.contentTintColor = .secondaryLabelColor
        let on = c.engine.sleepDisabled
        let lock = NSImageView(image: NSImage(systemSymbolName: on ? "lock.fill" : "lock.open", accessibilityDescription: nil) ?? NSImage())
        lock.symbolConfiguration = .init(pointSize: 10, weight: .medium)
        lock.contentTintColor = .secondaryLabelColor
        let words = stack([lock, label(footer, 11, .regular, .secondaryLabelColor, lines: 1)], .horizontal, spacing: 4)
        words.toolTip = on ? "macOS keeps the Mac awake when you close the lid." : "The Mac sleeps when you close the lid."
        return row(words, gear)
    }
}

/// Something to click that isn't a system button: it lights up under the
/// pointer, and works with the keyboard and VoiceOver.
class ClickStack: NSStackView {
    var click: () -> Void = {}
    /// Where the light goes, around the content.
    var reach: CGSize { CGSize(width: 8, height: 5) }
    private let light = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        light.cornerRadius = 7
        light.opacity = 0
        layer?.addSublayer(light)
        orientation = .vertical
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder _: NSCoder) { nil }

    override func layout() {
        super.layout()
        layer?.masksToBounds = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        light.frame = bounds.insetBy(dx: -reach.width, dy: -reach.height)
        CATransaction.commit()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with _: NSEvent) { lit(0.07) }
    override func mouseExited(with _: NSEvent) { lit(0) }
    override func mouseDown(with _: NSEvent) { lit(0.14) }
    private func lit(_ a: Float) {
        effectiveAppearance.performAsCurrentDrawingAppearance { light.backgroundColor = NSColor.labelColor.withAlphaComponent(1).cgColor }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        light.opacity = a
        CATransaction.commit()
    }
    override func mouseUp(with e: NSEvent) {
        let inside = bounds.contains(convert(e.locationInWindow, from: nil))
        lit(inside ? 0.07 : 0)
        if inside { click() }
    }
    override func accessibilityPerformPress() -> Bool { click(); return true }
    // Tab reaches it when keyboard navigation is on, as it does buttons.
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: -reach.width, dy: -reach.height) }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 7, yRadius: 7).fill() }
    override func keyDown(with e: NSEvent) { [36, 49, 76].contains(e.keyCode) ? click() : super.keyDown(with: e) }
    override func hitTest(_ p: NSPoint) -> NSView? { super.hitTest(p) == nil ? nil : self }
}

private final class SessionRow: ClickStack {
    convenience init(views: [NSView]) {
        self.init(frame: .zero)
        setViews(views, in: .top)
    }
}

/// One of the two readings, on a ground of its own.
private final class Tile: ClickStack {
    override var reach: CGSize { .zero }
    convenience init(_ views: [NSView]) {
        self.init(frame: .zero)
        spacing = 6
        edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        setViews(views, in: .top)
        filled()
    }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 8
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
    }
}

private extension Card {
    /// Cards sit in stacks that give them their width.
    func wide() -> NSView {
        (subviews.first as? NSStackView)?.filled()
        return self
    }
}
