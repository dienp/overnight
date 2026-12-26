import AppKit
import OvernightCore

/// The menu bar icon, its right-click menu, and the popover under it. The menu
/// and the popover exist only while they're open.
final class MenuBar: NSObject, NSWindowDelegate {
    private unowned let c: Controller
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var popover: Popover?
    private var clicks: Any?
    private var icon = ""
    private var closedAt = Date.distantPast
    /// When you last saw the sessions. The number counts from here.
    private var lookedAt = Date()
    private var waiting = 0

    init(_ c: Controller) {
        self.c = c
        super.init()
        let b = item.button!
        b.target = self
        b.action = #selector(clicked)
        b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        refresh()
    }

    var isOpen: Bool { popover != nil }

    func refresh() {
        let e = c.engine
        let now = !e.armed ? "MenuOff" : e.holding ? "MenuOn" : "MenuStandby"
        if now != icon {
            icon = now
            // One image at a time: the bundle's file, not a cached name.
            let image = Bundle.main.path(forResource: now + "@2x", ofType: "png").flatMap(NSImage.init(contentsOfFile:))
                ?? NSImage(systemSymbolName: e.armed ? "moon.fill" : "moon", accessibilityDescription: nil)
            image?.size = NSSize(width: 18, height: 18)
            image?.isTemplate = true
            item.button?.image = image
        }
        let n = isOpen || !e.settings.onMac(.asks) ? 0 : e.waiting(since: lookedAt)
        if n != waiting {
            waiting = n
            item.button?.attributedTitle = NSAttributedString(string: n == 0 ? "" : " \(n)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)])
            item.button?.imagePosition = n == 0 ? .imageOnly : .imageLeading
        }
        let title = "Overnight: \(e.status.title)" + (n == 0 ? "" : ". \(n) \(n == 1 ? "session is" : "sessions are") waiting for you")
        if item.button?.toolTip != title {
            item.button?.toolTip = title
            item.button?.setAccessibilityLabel(title)
        }
        popover?.content.refresh()
    }

    @objc private func clicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true { return showMenu() }
        // The click that closes the popover arrives here too, right after.
        if isOpen { close() } else if Date().timeIntervalSince(closedAt) > 0.3 { open() }
    }

    func open() {
        guard !isOpen, let b = item.button else { return }
        c.readStatuses()
        c.tick()
        let p = Popover(PopoverContent(c), under: b)
        p.delegate = self
        popover = p
        c.takeBack(Alert.asks.subject) // you see them now
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(nil) // or the stop time would look like it's being edited
        Motion.appear(p.contentView!, 0.12)
        refresh()
        // Clicking anywhere else closes it, like a menu. A click on the icon
        // does that by itself. Other apps' clicks only: ours go to the window.
        clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self, weak b] _ in
            guard let b, let icon = b.window?.convertToScreen(b.convert(b.bounds, to: nil)), !icon.contains(NSEvent.mouseLocation) else { return }
            self?.close()
        }
    }

    func close() {
        guard let p = popover else { return }
        popover = nil
        closedAt = Date()
        lookedAt = closedAt
        clicks.map(NSEvent.removeMonitor)
        clicks = nil
        p.delegate = nil
        p.close()
        giveBackMemory()
        // An update that waited for you to look away.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak c] in
            guard let c, !c.popoverOpen else { return }
            c.updates.tick(c)
        }
    }

    func windowDidResignKey(_: Notification) { close() }

    private func showMenu() {
        let m = NSMenu()
        func add(_ title: String, _ run: @escaping () -> Void) {
            let a = Act(run)
            let i = NSMenuItem(title: title, action: #selector(Act.fire), keyEquivalent: "")
            i.target = a
            i.representedObject = a // the item's target is weak
            m.addItem(i)
        }
        add("Open Overnight") { [unowned self] in open() }
        add(c.engine.armed ? "Let It Sleep" : "Keep Awake Tonight") { [unowned self] in c.toggle() }
        add("Sleep Now") { [unowned self] in c.sleepNow() }
        m.addItem(.separator())
        add("Settings…") { [unowned self] in c.openSettings() }
        add("Help") { [unowned self] in c.open(Links.docs) }
        add("Report a Problem…") { [unowned self] in c.reportProblem() }
        add("Check for Updates…") { [unowned self] in c.updates.check(c, answer: true) }
        add("Overnight on GitHub") { [unowned self] in c.open(Links.repo) }
        m.addItem(.separator())
        add("Quit Overnight") { NSApp.terminate(nil) }
        // Attached only for this click, so a left click still reaches the popover.
        item.menu = m
        item.button?.performClick(nil)
        item.menu = nil
    }
}

/// The window under the menu bar icon. NSPopover would do the same, but on
/// macOS 26 it's made of glass, which takes 110 MB while it appears and keeps
/// a few more each time. This one is a plain color.
final class Popover: NSPanel {
    let content: PopoverContent
    private var top = NSPoint.zero

    init(_ content: PopoverContent, under button: NSView) {
        self.content = content
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        animationBehavior = .none // see giveBackMemory
        level = .popUpMenu
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        let round = NSBox()
        round.boxType = .custom
        round.borderWidth = 0
        round.cornerRadius = 12
        round.fillColor = .windowBackgroundColor
        round.contentViewMargins = .zero
        round.contentView = content.view
        round.wantsLayer = true
        round.layer?.cornerRadius = 12
        round.layer?.masksToBounds = true
        contentView = round
        let icon = button.window?.convertToScreen(button.convert(button.bounds, to: nil)) ?? .zero
        let screen = (button.window?.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        top = NSPoint(x: max(screen.minX + 8, min(icon.midX - PopoverContent.width / 2, screen.maxX - PopoverContent.width - 8)), y: icon.minY - 5)
        fit()
        content.resized = { [weak self] in self?.fit() }
    }

    /// Grows and shrinks downward: the top stays under the icon.
    private func fit() {
        let size = NSSize(width: PopoverContent.width, height: content.view.fittingSize.height)
        guard size != frame.size else { return }
        setFrame(NSRect(x: top.x, y: top.y - size.height, width: size.width, height: size.height), display: true)
        invalidateShadow()
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_: Any?) { (delegate as? MenuBar)?.close() }
}
