import AppKit
import OvernightCore

/// The night sky behind the status, darker while the Mac is kept awake.
private final class Sky: NSView {
    enum Hour { case dusk, night, morning }
    var hour = Hour.dusk { didSet { if hour != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // White text on it in either theme, so its controls are dark ones.
        appearance = NSAppearance(named: .darkAqua)
    }
    required init?(coder _: NSCoder) { nil }

    override func draw(_: NSRect) {
        func rgb(_ v: Int) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
        let colors: [Int]
        switch hour {
        case .dusk: colors = [0x2A2D3B, 0x3F4459]
        case .night: colors = [0x23264F, 0x3A316F]
        case .morning: colors = [0x4F3D70, 0x6B4A7A]
        }
        NSGradient(colors: colors.map(rgb))?.draw(in: bounds, angle: -60)
    }
}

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
        for (s, spacing) in [(top, 6.0), (body, 12.0)] {
            s.orientation = .vertical
            s.alignment = .leading
            s.spacing = spacing
            s.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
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
        sky.hour = e.armed && e.holding ? .night : morning != nil ? .morning : .dusk
        let topNow = [status.title, status.detail, "\(e.armed)\(c.arming)\(e.pausing)\(morning != nil)\(e.settings.armedBefore)", e.error ?? ""]
        if topNow != topShown {
            topShown = topNow
            let views = header(status, morning)
            fill(top, views)
            if let i = views.firstIndex(where: { $0 is NSButton }) { top.setCustomSpacing(12, after: views[i - 1]) }
        }
        let u = c.updates
        let sessions = shownSessions
        let limit = e.limit
        let p = e.power
        let bodyNow = ["\(e.settings.mode)\(e.settings.stopEnabled)\(e.connected)\(e.diskLow)\(e.sleepDisabled)\(e.armed)", footer(p),
                       u.found?.version ?? "", "\(u.installing)", u.error ?? "", "\(String(describing: limit))"]
            + sessions.map { "\($0.agent)\($0.id)\($0.activity)\($0.holds)" + state($0).text } + c.statuses.map { "\($0.key)\($0.value)" }.sorted() + unused
        if bodyNow != bodyShown {
            bodyShown = bodyNow
            fill(body, controls() + notices(limit) + list(sessions) + [footerRow(p)])
        }
    }

    private func fill(_ s: NSStackView, _ views: [NSView]) {
        s.setViews(views, in: .top)
        s.filled()
    }

    // MARK: Top

    private func header(_ status: (title: String, detail: String), _ morning: EventLog.Summary?) -> [NSView] {
        let e = c.engine
        let soft = NSColor.white.withAlphaComponent(0.78)
        var views: [NSView] = []
        if let m = morning, let to = m.to {
            let hour = Calendar.current.component(.hour, from: to)
            views += [label((4..<13).contains(hour) ? "Last night" : "Your last run", 17, .semibold, .white),
                      label("\(Mac.clock(m.from)) to \(Mac.clock(to)). \(sentence(m.endedBy))", 12, .regular, soft)]
            var facts = ["Agents worked \(duration(m.worked))", "held awake \(duration(m.held))"]
            if let a = m.batteryStart, let b = m.batteryEnd { facts.append("battery \(a)% → \(b)%") }
            views.append(label(facts.joined(separator: " · "), 12, .medium, .white))
        } else {
            views += [label(status.title, 17, .semibold, .white), label(status.detail, 12, .regular, soft)]
        }
        let b = button(c.arming ? "Waiting for your password…" : e.armed ? "Let it sleep" : "Keep awake tonight") { [unowned self] in
            lastRun = nil
            c.toggle()
        }
        b.controlSize = .large
        b.isEnabled = !c.arming
        if !e.armed {
            b.keyEquivalent = "\r"
            b.bezelColor = .brand
        }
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
            let u = c.updates, busy = e.armed || c.arming
            let b = button(u.installing ? "Updating…" : "Update") { [unowned self] in c.updates.install(c) }
            b.controlSize = .small
            b.isEnabled = !u.installing && !busy
            let detail = u.installing ? "Downloading. Overnight restarts when it\u{2019}s done." : u.error ?? (busy ? Updates.busy : "You have \(Controller.version).")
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
                    : "Auto-continue is off in Claude Code, so \(one ? "it" : "they") won\u{2019}t continue without you."
            } else {
                title = one ? "A session stopped" : "\(limit.count) sessions stopped"
                text = "\(sentence(limit.message)) Open \(one ? "it" : "each one") and send \u{201C}continue\u{201D}\(at.map { " after \($0)" } ?? "")."
            }
            var card: [NSView] = [label(title, 12, .semibold), label(text, 11, .regular, .secondaryLabelColor)]
            if limit.agents.contains(Agent.claude.name), at != nil, !limit.paused || !e.autoContinue() {
                card.append(link("Make Claude continue by itself") { [unowned self] in c.openSettings(.agents) })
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
        // Its sessions would go unseen, and the Mac could sleep in the middle of one.
        if e.connected, !trust, let a = unconnected {
            let b = button("Connect…") { [unowned self] in c.openSettings(.agents) }
            b.controlSize = .small
            views.append(Card(.brand, [row(label("Not connected: \(a.product)", 12, .semibold), b),
                                       label("Overnight can\u{2019}t tell when it works, so the Mac may sleep in the middle of it.", 11, .regular, .secondaryLabelColor),
                                       link("I don\u{2019}t use it") { [unowned self] in
                                           unused.append(a.rawValue)
                                           refresh()
                                       }]).wide())
        }
        if e.diskLow {
            views.append(Card(.systemOrange, [row(label("Only \(Engine.gb(e.disk.free)) of disk space left", 12, .semibold, lines: 1),
                                                  link("Clean up…") { [unowned self] in c.openSettings(.storage) })]).wide())
        }
        return views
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
            let r = SessionRow(views: [row(text, label(st.text, 11, .medium, st.color, lines: 1))])
            r.orientation = .vertical
            r.filled()
            r.click = { [unowned self] in c.reveal(s) }
            r.toolTip = "\(name)\n\(st.why)\nClick to go to it."
            r.setAccessibilityElement(true)
            r.setAccessibilityRole(.button)
            r.setAccessibilityLabel("\(name), \(sub), \(st.text)")
            return r
        }
        return [stack(rows, spacing: 9).filled()]
    }

    private func footer(_ p: Power) -> String {
        var parts: [String] = []
        if let pct = p.percent {
            parts.append("Battery \(pct)%" + (p.onAC ? p.charging ? ", charging" : ", plugged in" : p.minutesLeft.map { ", \(duration(Double($0) * 60)) left" } ?? ""))
        }
        parts.append(c.engine.sleepDisabled ? "Lid lock on" : "Lid lock off")
        return parts.joined(separator: " · ")
    }

    private func footerRow(_ p: Power) -> NSView {
        let gear = NSButton(image: NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")!, target: nil, action: nil)
        gear.on { [unowned self] in c.openSettings() }
        gear.isBordered = false
        gear.toolTip = "Settings"
        gear.contentTintColor = .secondaryLabelColor
        return row(label(footer(p), 11, .regular, .secondaryLabelColor, lines: 1), gear)
    }
}

private final class SessionRow: NSStackView {
    var click: () -> Void = {}
    override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { click() } }
    override func accessibilityPerformPress() -> Bool { click(); return true }
    // Tab reaches it when keyboard navigation is on, as it does buttons.
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill() }
    override func keyDown(with e: NSEvent) { [36, 49, 76].contains(e.keyCode) ? click() : super.keyDown(with: e) }
    override func hitTest(_ p: NSPoint) -> NSView? { super.hitTest(p) == nil ? nil : self }
}

private extension Card {
    /// Cards sit in stacks that give them their width.
    func wide() -> NSView {
        (subviews.first as? NSStackView)?.filled()
        return self
    }
}
