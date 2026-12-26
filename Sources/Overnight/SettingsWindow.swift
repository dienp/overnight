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
    /// Another tab was picked, so its page fades in.
    private var turning = false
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

    /// It shows something that changes by itself, and someone can see it.
    var live: Bool { tab == .general && window.occlusionState.contains(.visible) }

    func show(_ t: Tab) {
        window.makeFirstResponder(nil) // saves a field, and lets the tab change
        c.readStatuses()
        turning = tab != t
        tab = t
        shown = []
        window.title = t.rawValue
        window.toolbar?.selectedItemIdentifier = .init(t.rawValue)
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Back from Claude, or wherever you changed something.
    func windowDidBecomeKey(_: Notification) {
        c.readStatuses()
        refresh()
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
        let s = stack(content, spacing: 10)
        for (i, v) in content.enumerated() where i > 0 && v.identifier == Self.heading { s.setCustomSpacing(20, after: content[i - 1]) }
        for (i, v) in content.enumerated() where v.identifier == Self.heading { s.setCustomSpacing(8, after: content[i]) }
        s.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 22, right: 24)
        s.filled()
        s.translatesAutoresizingMaskIntoConstraints = false
        s.widthAnchor.constraint(equalToConstant: Self.width + 48).isActive = true
        let page = NSView()
        page.addSubview(s)
        NSLayoutConstraint.activate([s.topAnchor.constraint(equalTo: page.topAnchor), s.leadingAnchor.constraint(equalTo: page.leadingAnchor)])
        // Once for the widths, which tell the notes how many lines they take.
        page.layoutSubtreeIfNeeded()
        let turned = window.isVisible && turning
        turning = false
        let full = s.fittingSize, bars = window.frame.height - (window.contentView?.frame.height ?? 0)
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
        let height = min(full.height, screen.height - bars)
        if height < full.height {
            // A small screen: the page scrolls, from the top.
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            page.frame.size = full
            scroll.documentView = page
            window.contentView = scroll
            page.scroll(NSPoint(x: 0, y: full.height))
        } else {
            window.contentView = page
        }
        let frame = NSRect(x: window.frame.minX, y: max(window.frame.maxY - height - bars, screen.minY), width: window.frame.width, height: height + bars)
        // At once: animating the height draws the window at every size on the way,
        // and AppKit keeps about 100 MB of that.
        window.setFrame(frame, display: true)
        if turned { Motion.appear(page, 0.2) }
    }

    /// Everything the tab shows that can change while it's open.
    private var facts: [String] {
        switch tab {
        case .general: return [tab.rawValue, "\(c.engine.settings.checkUpdates)\(c.engine.settings.thermalGuard)\(c.engine.settings.heatLimit)", heat.map(Mac.degrees) ?? "", "\(c.login.on)", message["login"] ?? ""]
        case .agents: return [tab.rawValue, "\(c.autoContinue)", message["prompt"] ?? ""] + Agent.allCases.map { "\(c.statuses[$0] ?? .off)" + (message[$0.rawValue] ?? "") }
        case .notifications: return [tab.rawValue, "\(c.engine.settings.phoneAlerts)", message["phone"] ?? ""]
        case .storage: return [tab.rawValue, Engine.gb(c.engine.disk.free), "\(c.engine.diskLow)", "\(c.scanning)", "\(c.scannedAt?.timeIntervalSince1970 ?? 0)", message["cleanup"] ?? ""]
        case .log: return [tab.rawValue, "\(Tail.modified(c.log.path)?.timeIntervalSince1970 ?? 0)"]
        }
    }

    private func note(_ s: String, _ color: NSColor = .secondaryLabelColor) -> NSTextField { label(s, 11, .regular, color) }
    private func trouble(_ about: String) -> [NSView] { message[about].map { [note($0, .bad)] } ?? [] }
    private func head(_ s: String) -> NSTextField { label(s, 13, .semibold, lines: 1) }

    // MARK: Pieces

    private static let heading = NSUserInterfaceItemIdentifier("heading")

    /// Rows that belong together, on one ground, with a title above and a note below.
    private func group(_ title: String?, _ rows: [NSView], _ footnote: String? = nil) -> [NSView] {
        var views: [NSView] = []
        if let title {
            let t = head(title)
            t.identifier = Self.heading
            views.append(t)
        }
        views.append(Group(rows))
        if let footnote { views.append(note(footnote)) }
        return views
    }

    /// What it is, more about it, and the control at the right.
    private func item(_ title: String, more: [NSView] = [], _ control: NSView) -> NSView {
        control.setAccessibilityLabel(control.accessibilityLabel() ?? title)
        return row(stack([label(title)] + more, spacing: 3), control)
    }

    private func toggle(_ name: String, _ on: Bool, _ set: @escaping (Bool) -> Void) -> NSSwitch {
        let s = NSSwitch()
        s.controlSize = .small
        s.state = on ? .on : .off
        s.setAccessibilityLabel(name)
        return s.on { [unowned s] in set(s.state == .on) }
    }
    private func option(_ title: String, more: String? = nil, _ on: Bool, _ set: @escaping (Bool) -> Void) -> NSView {
        item(title, more: more.map { [note($0)] } ?? [], toggle(title, on, set))
    }

    private var heat: Double? { c.engine.world.heat() }

    private func general() -> [NSView] {
        let s = c.engine.settings
        let updates = toggle("Install updates automatically", s.installUpdates) { [unowned self] on in c.change { $0.installUpdates = on } }
        updates.isEnabled = s.checkUpdates
        return group("Let the Mac sleep again when", [
            item("The battery drops below", menu([10, 15, 20, 25, 30, 40, 50], s.batteryFloor, "%") { [unowned self] v in c.change { $0.batteryFloor = v } }),
            heatItem(s),
            item("No agent has started within", more: [note("A turn that shows no sign of life for this long also stops counting as work, unless a command is still running. That gets up to 2 hours.")],
                 menu([5, 10, 15, 20, 30, 45, 60, 90, 120], s.idleMinutes, " min") { [unowned self] v in c.change { $0.idleMinutes = v } }),
        ]) + group("Overnight", [
            option("Open at login", c.login.on) { [unowned self] on in
                do {
                    try c.login.set(on)
                    message["login"] = nil
                } catch { message["login"] = error.localizedDescription }
                refresh()
            },
        ] + trouble("login") + [
            option("Check for updates", s.checkUpdates) { [unowned self] on in c.change { $0.checkUpdates = on } },
            item("Install updates automatically", more: [note("Never while Overnight is keeping the Mac awake.")], updates),
        ]) + [row(note("Version \(Controller.version)"),
                  stack([button("Help") { [unowned self] in c.open(Links.docs) }, button("Check for Updates") { [unowned self] in c.updates.check(c, answer: true) }], .horizontal))]
    }

    /// How hot the Mac is now, next to how hot it may get.
    private func heatItem(_ s: Settings) -> NSView {
        let limits = Set(Heat.limits + [s.heatLimit]).sorted()
        let m = NSPopUpButton()
        m.addItems(withTitles: limits.map { Mac.degrees(Double($0)) })
        m.menu?.addItem(.separator())
        m.addItem(withTitle: "No Limit")
        s.thermalGuard ? m.selectItem(at: limits.firstIndex(of: s.heatLimit)!) : m.select(m.lastItem)
        m.on { [unowned self, unowned m] in
            let i = m.indexOfSelectedItem
            c.change {
                $0.thermalGuard = i < limits.count
                if i < limits.count { $0.heatLimit = limits[i] }
            }
        }
        guard let now = heat else {
            return item("The Mac gets hotter than", more: [note("This Mac doesn\u{2019}t report its temperature, so Overnight goes by macOS\u{2019}s own heat warning.")], m)
        }
        let near = s.thermalGuard && now > Double(s.heatLimit) - 4
        let top = item("The Mac gets hotter than", more: [note("It\u{2019}s \(Mac.degrees(now)) now.", near ? .warn : .good)], m)
        let meter = Meter(Heat.scale(now), limit: s.thermalGuard ? Heat.scale(Double(s.heatLimit)) : nil, near ? .warn : .good, grows: turning)
        let all = stack([top, meter, note("Measured at the battery, which heat wears out. \(Mac.degrees(45)) is a good limit for most people. The chip runs much hotter than this and protects itself.")], spacing: 9)
        return all.filled()
    }

    // MARK: Agents

    private func agents() -> [NSView] {
        let rows = Agent.allCases.flatMap { a -> [NSView] in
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
            case .on: detail = note(a == .window ? "Connected. It doesn\u{2019}t report approvals, so a session waiting for one looks like it\u{2019}s working."
                : a == .claude && c.autoContinue == .on ? "Connected. Goes on by itself after a usage limit." : "Connected.", .good)
            case .needsTrust: detail = note("One step left: Codex asks before it runs new hooks. Type /hooks in Codex, or open Settings > Hooks in its app, and trust Overnight\u{2019}s.", .warn)
            }
            let title = stack([head(name)] + (a.experimental ? [Badge("Experimental")] : []), .horizontal, spacing: 6)
            var text: [NSView] = [title, detail]
            if let m = message[a.rawValue] { text.append(note(m, .bad)) }
            return [row(stack(text, spacing: 3), b)] + (a == .claude ? continueItem : [])
        }
        return group(nil, rows, "Agents report which session it was and what happened, never your prompts or their replies. Nothing leaves this Mac.")
            + [note("Experimental: support for these agents is newer and less tested. Now and then a session may show the wrong state.")]
    }

    /// Only when Claude is connected and would wait for you after a usage limit.
    private var continueItem: [NSView] {
        let why: String
        switch c.autoContinue {
        case .on: return []
        case .off: why = "Auto-continue is off in Claude\u{2019}s settings, so a session stays stopped after its limit resets."
        case .tooOld: why = "One of your sessions runs a Claude Code older than 2.1.234, which can\u{2019}t continue by itself."
        case .offByOrganization:
            return [stack([label("Claude won\u{2019}t go on after a usage limit"), note("Your organization turned auto-continue off.")], spacing: 3)]
        }
        let b = button("Copy Prompt") { [unowned self] in
            Self.copyPrompt()
            message["prompt"] = "Copied. Paste it into a Claude session. It shows you each change before it makes it."
            refresh()
        }
        return [item("Claude won\u{2019}t go on after a usage limit", more: [note(message["prompt"] ?? why, message["prompt"] == nil ? .warn : .good)], b)]
    }

    static func copyPrompt() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(resume, forType: .string)
    }

    static let resume = """
    My Claude Code sessions stop when they hit the usage limit and don't continue after it resets, even though my Mac stays awake overnight. Please check and fix this:
    1. In ~/.claude/settings.json, make sure "autoContinueAtUsageLimit" isn't false (it defaults to true).
    2. Look for managed settings that turn it off, and tell me if there are any.
    3. Check that every Claude Code I run is version 2.1.234 or later, which auto-continue needs. Update the ones that aren't.
    4. Optional: "CLAUDE_CODE_RETRY_WATCHDOG": "1" in the "env" block keeps a session retrying when the servers are busy. Tell me what it does and ask if I want it.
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
        var phone = [option("Send alerts to my phone", more: "Through ntfy, a free app for iPhone and Android. Alerts never name a session or project.", s.phoneAlerts) { [unowned self] on in
            c.change {
                $0.phoneAlerts = on
                if on, $0.ntfyURL.isEmpty { $0.ntfyURL = Phone.newTopic() }
            }
        }]
        if s.phoneAlerts {
            let topic = NSTextField(string: s.ntfyURL)
            topic.identifier = .init("topic")
            topic.delegate = self
            topic.setAccessibilityLabel("ntfy topic")
            topic.setContentHuggingPriority(.init(1), for: .horizontal)
            let copy = button("Copy Topic Name") { [unowned self] in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Phone.split(c.engine.settings.ntfyURL)?.topic ?? "", forType: .string)
            }
            phone += [stack([stack([topic, copy], .horizontal), note("Subscribe to this topic in the ntfy app. Keep the random name: anyone who knows it can read your alerts.")], spacing: 6).filled(),
                      option("Only when I\u{2019}m away", more: "The lid is closed, or there was no input for 5 minutes.", s.phoneOnlyWhenAway) { [unowned self] on in c.change { $0.phoneOnlyWhenAway = on } },
                      row(note(message["phone"] ?? "See if it works."), button("Send a Test Alert") { [unowned self] in test() })]
        }
        return group("Tell me when", [grid])
            + group("With many sessions", [
                option("Keep questions in the menu bar while I\u{2019}m here", more: "A number next to the moon counts the new ones. If you leave without answering, you\u{2019}re notified.",
                       s.asksInMenuBar) { [unowned self] on in c.change { $0.asksInMenuBar = on } },
            ], "While you\u{2019}re away, one notification sums up all your sessions: at once, then after 10 minutes, 30, and every hour if there\u{2019}s news, and always before the Mac sleeps.") + group("Phone", phone)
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
        var piles: [NSView] = []
        if let items = c.scan {
            for i in items.prefix(10) {
                piles.append(row(stack([label(i.label, 12, lines: 1), label(i.path, 11, .regular, .secondaryLabelColor, lines: 1)], spacing: 1),
                                 label(size(i.bytes), 12, .medium, lines: 1)))
            }
            piles.append(row(note("\(size(items.reduce(0) { $0 + $1.bytes })) in these folders."), scan))
        } else {
            piles.append(row(note("Measures caches, simulators, worktrees and agents\u{2019} data. It can take a minute."), scan))
        }
        let prompt = NSTextField(string: e.settings.cleanupPrompt)
        prompt.identifier = .init("prompt")
        prompt.delegate = self
        prompt.setAccessibilityLabel("Request to Claude")
        let ask = button("Ask Claude to Clean Up") { [unowned self] in
            window.makeFirstResponder(nil)
            c.cleanUp { [weak self] failure in
                self?.message["cleanup"] = failure
                self?.refresh()
            }
        }
        return group("This Mac", [
            stack([row(head("\(Engine.gb(e.disk.free)) free"), label("of \(Engine.gb(e.disk.total))", 12, .regular, .secondaryLabelColor, lines: 1)), bar], spacing: 6).filled(),
            item("Warn me below", menu([10, 20, 30, 50, 100, 200], e.settings.storageWarnGB, " GB") { [unowned self] v in c.change { $0.storageWarnGB = v } }),
        ]) + group("What\u{2019}s piling up", piles) + group("Clean up", [
            prompt, row(note("Opens Claude Code in Terminal with this request, so you can watch it work. Overnight itself never deletes anything."), ask),
        ] + trouble("cleanup"))
    }

    // MARK: Log

    private func night() -> [NSView] {
        let events = c.log.read(since: Date() - 48 * 3600)
        var views: [NSView] = []
        if let s = EventLog.summarize(events, now: Date()) {
            let end = s.to ?? Date()
            let title = head(s.to == nil ? "Tonight so far" : "Last run")
            let lines = [label("\(Mac.clock(s.from)) to \(s.to.map(Mac.clock) ?? "now"), \(duration(end.timeIntervalSince(s.from)))", 12, .regular, .secondaryLabelColor),
                      label("Held awake \(duration(s.held)) · agents worked \(duration(s.worked))"
                          + (s.batteryStart.flatMap { a in s.batteryEnd.map { " · battery \(a)% → \($0)%" } } ?? ""), 12, .medium)] + (s.endedBy.map { [note("Ended: \($0)")] } ?? [])
            views += [title, Group([stack(lines, spacing: 4)])]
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
        tv.textContainer?.lineFragmentPadding = 0
        tv.textStorage?.setAttributedString(text)
        // On the group's ground. One of its own costs 100 MB while it appears.
        (scroll.drawsBackground, tv.drawsBackground) = (false, false)
        scroll.heightAnchor.constraint(equalToConstant: 280).isActive = true
        views += [Group([scroll]), stack([button("Show Log File") { [unowned self] in NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: c.log.path)]) }])]
        return views
    }
}
