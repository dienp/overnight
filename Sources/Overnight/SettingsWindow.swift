import AppKit
import OvernightCore

/// The settings, one tab at a time: a tab's views exist while it's shown, and
/// the window goes when you close it.
final class SettingsWindow: NSObject, NSWindowDelegate, NSToolbarDelegate, NSTextFieldDelegate {
    enum Tab: String, CaseIterable {
        case general = "General", agents = "Agents", notifications = "Notifications", storage = "Storage", log = "Log"
        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .agents: return "terminal"
            case .notifications: return "bell.badge"
            case .storage: return "internaldrive"
            case .log: return "list.bullet.rectangle"
            }
        }
    }

    var closed: () -> Void = {}
    private unowned let c: Controller
    private let window: NSWindow
    private var tab = Tab.general
    private var shown: [String] = []
    /// What went wrong with a connection, or how a test alert went.
    private var message: [String: String] = [:]
    private static let width: CGFloat = 480

    init(_ c: Controller) {
        self.c = c
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width + 48, height: 300), styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: true)
        super.init()
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none // see MenuBar.open
        window.delegate = self
        window.toolbarStyle = .preference
        let bar = NSToolbar(identifier: "settings")
        bar.delegate = self
        bar.displayMode = .iconAndLabel
        bar.allowsUserCustomization = false
        window.toolbar = bar
        window.center()
    }

    func show(_ t: Tab) {
        window.makeFirstResponder(nil) // saves a field, and lets the tab change
        tab = t
        shown = []
        window.title = t.rawValue
        window.toolbar?.selectedItemIdentifier = .init(t.rawValue)
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_: Notification) {
        window.makeFirstResponder(nil) // saves a field you were typing in
        window.contentView = nil
        window.toolbar = nil
        // Opening it again makes a new one. This one goes once AppKit is done with it.
        closed()
        DispatchQueue.main.async { withExtendedLifetime(self) {} }
    }

    // MARK: Toolbar

    func toolbarAllowedItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] { Tab.allCases.map { .init($0.rawValue) } }
    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarAllowedItemIdentifiers(t) }
    func toolbarSelectableItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarAllowedItemIdentifiers(t) }
    func toolbar(_: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar _: Bool) -> NSToolbarItem? {
        guard let t = Tab(rawValue: id.rawValue) else { return nil }
        let i = NSToolbarItem(itemIdentifier: id)
        i.label = t.rawValue
        i.image = NSImage(systemSymbolName: t.symbol, accessibilityDescription: nil)
        i.target = self
        i.action = #selector(pick)
        return i
    }
    @objc private func pick(_ i: NSToolbarItem) { Tab(rawValue: i.itemIdentifier.rawValue).map(show) }

    // MARK: Content

    /// Rebuilds the tab when what it says has changed.
    func refresh() {
        if RunLoop.main.currentMode == .eventTracking || (window.firstResponder as? NSText)?.isEditable == true { return }
        let now = facts
        guard now != shown else { return }
        shown = now
        let content: [NSView]
        switch tab {
        case .general: content = general()
        case .agents: content = agents()
        case .notifications: content = notifications()
        case .storage: content = storage()
        case .log: content = night()
        }
        let s = stack(content, spacing: 14)
        s.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 22, right: 24)
        s.filled()
        s.translatesAutoresizingMaskIntoConstraints = false
        s.widthAnchor.constraint(equalToConstant: Self.width + 48).isActive = true
        let topLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        window.contentView = s
        window.setContentSize(s.fittingSize)
        window.setFrameTopLeftPoint(topLeft)
    }

    /// Everything the tab shows that can change while it's open.
    private var facts: [String] {
        switch tab {
        case .general: return [tab.rawValue, "\(c.engine.settings.checkUpdates)", "\(c.login.on)", message["login"] ?? ""]
        case .agents: return [tab.rawValue] + Agent.allCases.map { "\(c.statuses[$0] ?? .off)" + (message[$0.rawValue] ?? "") }
        case .notifications: return [tab.rawValue, "\(c.engine.settings.phoneAlerts)", message["phone"] ?? ""]
        case .storage: return [tab.rawValue, Engine.gb(c.engine.disk.free), "\(c.engine.diskLow)", "\(c.scanning)", "\(c.scannedAt?.timeIntervalSince1970 ?? 0)", message["cleanup"] ?? ""]
        case .log: return [tab.rawValue, "\(Tail.modified(c.log.path)?.timeIntervalSince1970 ?? 0)"]
        }
    }

    private func note(_ s: String, _ color: NSColor = .secondaryLabelColor) -> NSTextField { label(s, 11, .regular, color) }
    private func trouble(_ about: String) -> [NSView] { message[about].map { [note($0, .bad)] } ?? [] }
    private func head(_ s: String) -> NSTextField { label(s, 13, .semibold, lines: 1) }
    private func line() -> NSView {
        let b = NSBox()
        b.boxType = .separator
        return b
    }

    private func general() -> [NSView] {
        let s = c.engine.settings
        let auto = check("Install updates automatically", s.installUpdates) { [unowned self] on in c.change { $0.installUpdates = on } }
        auto.isEnabled = s.checkUpdates
        return [
            head("Let the Mac sleep again when"),
            row(label("The battery drops below"), menu([10, 15, 20, 25, 30, 40, 50], s.batteryFloor, "%") { [unowned self] v in c.change { $0.batteryFloor = v } }),
            check("It runs hot", s.thermalGuard) { [unowned self] on in c.change { $0.thermalGuard = on } },
            row(label("No agent has started within"), menu([5, 10, 15, 20, 30, 45, 60, 90, 120], s.idleMinutes, " min") { [unowned self] v in c.change { $0.idleMinutes = v } }),
            note("A turn that shows no sign of life for this long also stops counting as work. A command that\u{2019}s still running gets up to 2 hours."),
            line(),
            check("Open at login", c.login.on) { [unowned self] on in
                do {
                    try c.login.set(on)
                    message["login"] = nil
                } catch { message["login"] = error.localizedDescription }
                refresh()
            },
        ] + trouble("login") + [
            check("Check for updates", s.checkUpdates) { [unowned self] on in c.change { $0.checkUpdates = on } },
            auto,
            note("Version \(Controller.version). Updates never install while Overnight is keeping the Mac awake."),
            stack([button("Check Now") { [unowned self] in c.updates.check(c, answer: true) }, button("Help") { [unowned self] in c.open(Links.docs) }], .horizontal),
        ]
    }

    // MARK: Agents

    private func agents() -> [NSView] {
        var views: [NSView] = [note("Connected agents tell Overnight when a turn starts, when it ends, and when they need you. "
            + "They report which session it was and what happened, never your prompts or their replies. Nothing leaves this Mac.")]
        for a in Agent.allCases {
            let s = c.statuses[a] ?? .off
            let name = a.product
            let on = s == .on || s == .needsTrust
            let b = button(on ? "Disconnect" : "Connect") { [unowned self] in
                if on {
                    message[a.rawValue] = c.disconnect(a)
                    return refresh()
                }
                c.connect(a) { [weak self] failure in
                    self?.message[a.rawValue] = failure
                    self?.refresh()
                }
            }
            b.isEnabled = s != .notInstalled
            b.setAccessibilityLabel("\(on ? "Disconnect" : "Connect") \(name)")
            let path = (c.connections.file(a) as NSString).abbreviatingWithTildeInPath
            let detail: NSTextField
            switch s {
            case .notInstalled: detail = note("Not on this Mac.")
            case .off: detail = note("Adds hooks to \(path) and leaves the rest of it as it is.")
            case .on: detail = note(a == .window ? "Connected. It doesn\u{2019}t report approvals, so a session waiting for one looks like it\u{2019}s working." : "Connected.", .good)
            case .needsTrust: detail = note("One step left: Codex asks before it runs new hooks. Type /hooks in Codex, or open Settings > Hooks in its app, and trust Overnight\u{2019}s.", .warn)
            }
            var text: [NSView] = [head(name), detail]
            if let m = message[a.rawValue] { text.append(note(m, .bad)) }
            views += [line(), row(stack(text, spacing: 3), b)]
        }
        let copy = button("Copy Prompt") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(Self.resume, forType: .string)
        }
        views += [line(), row(stack([head("Continue after a usage limit"),
                                     note("Claude Code can go on by itself once a limit resets. Paste this prompt into a Claude session: it checks the settings for that and shows you each change first.")], spacing: 3), copy)]
        return views
    }

    static let resume = """
    My Claude Code sessions stop when they hit the usage limit and don't continue after it resets, even though my Mac stays awake overnight. Please check and fix this:
    1. In ~/.claude/settings.json, make sure "autoContinueAtUsageLimit" isn't false (it defaults to true) and that the "env" block has "CLAUDE_CODE_RETRY_WATCHDOG": "1".
    2. Look for project or managed settings that turn either of these off.
    3. Check that my Claude Code version is 2.1.234 or later, which auto-continue needs.
    Show me each change before you save it.
    """

    // MARK: Notifications

    private static let alerts: [(Alert, String)] = [
        (.asks, "An agent asks you something or needs approval"), (.done, "The work is done, after 5 minutes or more"),
        (.limitHit, "Claude pauses on a usage limit"), (.limitMissed, "An agent stops and needs you to go on"),
        (.stopTime, "The stop time is reached"), (.guardTripped, "The battery is low, or the Mac is hot"),
        (.helper, "Overnight stops early"), (.sleepOutside, "Something else changes the sleep setting"), (.disk, "Disk space is low"),
    ]

    private func notifications() -> [NSView] {
        let s = c.engine.settings
        let grid = NSGridView()
        grid.rowSpacing = 7
        grid.columnSpacing = 18
        grid.addRow(with: [NSGridCell.emptyContentView, label("Mac", 11, .medium, .secondaryLabelColor, lines: 1), label("Phone", 11, .medium, .secondaryLabelColor, lines: 1)])
        for (a, text) in Self.alerts {
            let mac = check("", s.onMac(a)) { [unowned self] on in c.change { $0.setMac(a, on) } }
            let phone = check("", s.onPhone(a)) { [unowned self] on in c.change { $0.setPhone(a, on) } }
            mac.setAccessibilityLabel("\(text), on the Mac")
            phone.setAccessibilityLabel("\(text), on the phone")
            phone.isEnabled = s.phoneAlerts
            let name = label(text, lines: 1)
            name.setContentHuggingPriority(.init(1), for: .horizontal)
            grid.addRow(with: [name, mac, phone])
        }
        grid.column(at: 1).xPlacement = .center
        grid.column(at: 2).xPlacement = .center
        var views: [NSView] = [grid, line(), check("Send alerts to my phone", s.phoneAlerts) { [unowned self] on in
            c.change {
                $0.phoneAlerts = on
                if on, $0.ntfyURL.isEmpty { $0.ntfyURL = Phone.newTopic() }
            }
        }, note("Through ntfy, a free app for iPhone and Android. Alerts never name a session or project.")]
        guard s.phoneAlerts else { return views }
        let topic = NSTextField(string: s.ntfyURL)
        topic.identifier = .init("topic")
        topic.delegate = self
        topic.setAccessibilityLabel("ntfy topic")
        let copy = button("Copy Topic Name") { [unowned self] in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(Phone.split(c.engine.settings.ntfyURL)?.topic ?? "", forType: .string)
        }
        let line2 = stack([topic, copy], .horizontal)
        topic.setContentHuggingPriority(.init(1), for: .horizontal)
        views += [line2, note("In the ntfy app, tap + and subscribe to this topic. Anyone who knows the name can read your alerts, so keep the random one."),
                  check("Only when I\u{2019}m away: the lid is closed, or 5 minutes without input", s.phoneOnlyWhenAway) { [unowned self] on in c.change { $0.phoneOnlyWhenAway = on } },
                  stack([button("Send a Test Alert") { [unowned self] in test() }, note(message["phone"] ?? "")], .horizontal)]
        return views
    }

    private func test() {
        window.makeFirstResponder(nil)
        message["phone"] = "Sending…"
        refresh()
        Phone.send(c.engine.settings.ntfyURL, "Overnight can reach your phone", "This is a test. Real alerts look like this.") { [weak self] failure in
            self?.message["phone"] = failure ?? "Sent. Check your phone."
            self?.refresh()
        }
    }

    func controlTextDidEndEditing(_ n: Notification) {
        guard let f = n.object as? NSTextField else { return }
        let text = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        switch f.identifier?.rawValue {
        case "topic": c.change { $0.ntfyURL = text }
        case "prompt": c.change { $0.cleanupPrompt = text.isEmpty ? Settings.defaultCleanupPrompt : text }
        default: break
        }
    }

    // MARK: Storage

    private func storage() -> [NSView] {
        let e = c.engine
        let bar = NSProgressIndicator()
        bar.isIndeterminate = false
        bar.maxValue = 1
        bar.doubleValue = e.disk.total > 0 ? 1 - Double(e.disk.free) / Double(e.disk.total) : 0
        bar.setAccessibilityLabel("Disk used")
        let scan = button(c.scanning ? "Measuring…" : "Measure") { [unowned self] in c.scanStorage() }
        scan.isEnabled = !c.scanning
        var views: [NSView] = [
            row(head("\(Engine.gb(e.disk.free)) free"), label("of \(Engine.gb(e.disk.total))", 12, .regular, .secondaryLabelColor, lines: 1)), bar,
            row(label("Warn me below"), menu([10, 20, 30, 50, 100, 200], e.settings.storageWarnGB, " GB") { [unowned self] v in c.change { $0.storageWarnGB = v } }),
            line(), row(head("What\u{2019}s piling up"), scan),
        ]
        if let items = c.scan {
            for i in items.prefix(10) {
                views.append(row(stack([label(i.label, 12, lines: 1), label(i.path, 11, .regular, .secondaryLabelColor, lines: 1)], spacing: 1),
                                 label(size(i.bytes), 12, .medium, lines: 1)))
            }
            views.append(note("\(size(items.reduce(0) { $0 + $1.bytes })) in these folders."))
        } else {
            views.append(note("Measures caches, simulators, worktrees and agents\u{2019} data. It can take a minute."))
        }
        let prompt = NSTextField(string: e.settings.cleanupPrompt)
        prompt.identifier = .init("prompt")
        prompt.delegate = self
        prompt.setAccessibilityLabel("Request to Claude")
        views += [line(), prompt, row(note("Opens Claude Code in Terminal with this request, so you can watch it work. Overnight itself never deletes anything."),
                                      button("Ask Claude to Clean Up") { [unowned self] in
                                          window.makeFirstResponder(nil)
                                          c.cleanUp { [weak self] failure in
                                              self?.message["cleanup"] = failure
                                              self?.refresh()
                                          }
                                      })] + trouble("cleanup")
        return views
    }

    // MARK: Log

    private func night() -> [NSView] {
        let events = c.log.read(since: Date() - 48 * 3600)
        var views: [NSView] = []
        if let s = EventLog.summarize(events, now: Date()) {
            let end = s.to ?? Date()
            views += [head(s.to == nil ? "Tonight so far" : "Last run"),
                      label("\(Mac.clock(s.from)) to \(s.to.map(Mac.clock) ?? "now"), \(duration(end.timeIntervalSince(s.from)))", 12, .regular, .secondaryLabelColor),
                      label("Held awake \(duration(s.held)) · agents worked \(duration(s.worked))"
                          + (s.batteryStart.flatMap { a in s.batteryEnd.map { " · battery \(a)% → \($0)%" } } ?? ""), 12, .medium)]
            if let by = s.endedBy { views.append(note("Ended: \(by)")) }
        } else {
            views += [head("No nights yet"), note("Press Keep awake tonight, and in the morning you\u{2019}ll see here what happened.")]
        }
        guard !events.isEmpty else { return views }
        let day = DateFormatter()
        day.setLocalizedDateFormatFromTemplate("EEEjmm")
        let text = NSMutableAttributedString()
        for e in events.reversed().prefix(300) {
            text.append(NSAttributedString(string: day.string(from: e.at) + "\t", attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
            text.append(NSAttributedString(string: e.text + (e.battery.map { e.kind == "battery" ? "" : "  \($0)%" } ?? "") + "\n", attributes: [.foregroundColor: NSColor.labelColor]))
        }
        let p = NSMutableParagraphStyle()
        p.tabStops = [NSTextTab(textAlignment: .left, location: 100)]
        p.headIndent = 100
        p.paragraphSpacing = 4
        text.addAttributes([.font: NSFont.systemFont(ofSize: 12), .paragraphStyle: p], range: NSRange(location: 0, length: text.length))
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = false
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.textStorage?.setAttributedString(text)
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: 280).isActive = true
        views += [scroll, stack([button("Show Log File") { [unowned self] in NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: c.log.path)]) }])]
        return views
    }
}
