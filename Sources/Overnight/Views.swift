import AppKit

// Small pieces the popover and the settings window are made of. Plain
// functions: a view is an AppKit control, configured, and nothing around it.

extension NSColor {
    private static func pair(_ light: UInt32, _ dark: UInt32) -> NSColor {
        func c(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? c(dark) : c(light) }
    }
    static let brand = pair(0x5856D6, 0x5E5CE6)
    /// The moon of the app icon, and what's written on it.
    static let moon = pair(0xF7D680, 0xF7D680)
    static let ink = pair(0x23264F, 0x23264F)
    static let good = pair(0x1D7A35, 0x30D158)
    static let warn = pair(0xA35200, 0xFF9F0A)
    static let bad = pair(0xC41E14, 0xFF7A72)
}

func copyText(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}

func label(_ s: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular, _ color: NSColor = .labelColor, lines: Int = 0) -> NSTextField {
    let l = lines == 1 ? NSTextField(labelWithString: s) : NSTextField(wrappingLabelWithString: s)
    l.font = .systemFont(ofSize: size, weight: weight)
    l.textColor = color
    l.isSelectable = false
    if lines == 1 {
        l.lineBreakMode = .byTruncatingTail
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    return l
}

func stack(_ views: [NSView], _ axis: NSUserInterfaceLayoutOrientation = .vertical, spacing: CGFloat = 8, align: NSLayoutConstraint.Attribute? = nil) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = axis
    s.spacing = spacing
    s.alignment = align ?? (axis == .vertical ? .leading : .centerY)
    return s
}

/// A row with something at each end.
func row(_ left: NSView, _ right: NSView) -> NSStackView {
    let gap = NSView()
    gap.setContentHuggingPriority(.init(1), for: .horizontal)
    right.setContentHuggingPriority(.required, for: .horizontal)
    right.setContentCompressionResistancePriority(.required, for: .horizontal)
    return stack([left, gap, right], .horizontal)
}

extension NSStackView {
    /// Makes every view as wide as the stack, links and small buttons aside.
    @discardableResult func filled() -> NSStackView {
        for v in arrangedSubviews where v is SkyButton || (v as? NSButton).map({ $0.isBordered && $0.controlSize != .small }) ?? true { v.widthAnchor.constraint(equalTo: widthAnchor, constant: -(edgeInsets.left + edgeInsets.right)).isActive = true }
        return self
    }
}

/// The meters' scale for heat: from a cool Mac to one that's far too hot.
enum Heat {
    static let limits = [38, 40, 42, 45, 48, 50, 55]
    static func scale(_ celsius: Double) -> Double { min(max((celsius - 20) / 40, 0), 1) }
}

/// Runs a closure for a control, which keeps it.
final class Act: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

private var actKey = 0
extension NSControl {
    @discardableResult func on(_ run: @escaping () -> Void) -> Self {
        let a = Act(run)
        objc_setAssociatedObject(self, &actKey, a, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        target = a
        action = #selector(Act.fire)
        return self
    }
}

func button(_ title: String, _ run: @escaping () -> Void) -> NSButton {
    NSButton(title: title, target: nil, action: nil).on(run)
}

/// The button on the sky: the moon's gold for the one that starts the night, a
/// pane of glass for the other. Drawn here because a system button loses its
/// color, and with it the contrast of its title, when the window isn't active.
final class SkyButton: NSButton {
    private var gold = false
    convenience init(_ title: String, gold: Bool, _ run: @escaping () -> Void) {
        self.init(title: title, target: nil, action: nil)
        self.gold = gold
        on(run)
        isBordered = false
        wantsLayer = true
        focusRingType = .exterior
        heightAnchor.constraint(equalToConstant: 34).isActive = true
        paint()
    }
    private func paint() {
        let ink: NSColor = !isEnabled ? .white.withAlphaComponent(0.6) : gold ? .ink : .white
        attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: ink, .font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
        needsDisplay = true
    }
    private var over = false { didSet { needsDisplay = true } }
    override var isEnabled: Bool { didSet { paint() } }
    override var isHighlighted: Bool { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 10
        let a = isHighlighted ? 0.26 : over ? 0.2 : 0.13
        let moon = NSColor.moon.blended(withFraction: isHighlighted ? 0.18 : over ? 0.3 : 0, of: isHighlighted ? .black : .white) ?? .moon
        layer?.backgroundColor = gold && isEnabled ? moon.cgColor : NSColor.white.withAlphaComponent(isEnabled ? a : 0.08).cgColor
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with _: NSEvent) { over = true }
    override func mouseExited(with _: NSEvent) { over = false }
}

func link(_ title: String, _ color: NSColor = .linkColor, size: CGFloat = 11, _ run: @escaping () -> Void) -> NSButton {
    let b = NSButton(title: title, target: nil, action: nil).on(run)
    b.isBordered = false
    b.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: size)])
    return b
}

func check(_ title: String, _ value: Bool, _ set: @escaping (Bool) -> Void) -> NSButton {
    let b = NSButton(checkboxWithTitle: title, target: nil, action: nil)
    b.state = value ? .on : .off
    return b.on { [unowned b] in set(b.state == .on) }
}

/// A menu of numbers. One that isn't on the list, from the settings file, joins it.
func menu(_ values: [Int], _ value: Int, _ unit: String, _ set: @escaping (Int) -> Void) -> NSPopUpButton {
    let all = Set(values + [value]).sorted()
    let p = NSPopUpButton()
    p.addItems(withTitles: all.map { "\($0)\(unit)" })
    p.selectItem(at: all.firstIndex(of: value)!)
    p.on { [unowned p] in set(all[p.indexOfSelectedItem]) }
    return p
}

/// A tinted card, for something that needs you.
final class Card: NSView {
    private let tint: NSColor
    init(_ tint: NSColor, _ views: [NSView]) {
        self.tint = tint
        super.init(frame: .zero)
        let s = stack(views, spacing: 4)
        s.edgeInsets = NSEdgeInsets(top: 9, left: 11, bottom: 9, right: 11)
        embed(s)
    }
    required init?(coder _: NSCoder) { nil }
    override func draw(_: NSRect) {
        tint.withAlphaComponent(0.13).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
}

/// The ground that rows in Settings share, with a line between them.
final class Group: NSView {
    init(_ rows: [NSView]) {
        super.init(frame: .zero)
        wantsLayer = true
        var views: [NSView] = []
        for r in rows {
            if !views.isEmpty {
                let line = NSBox()
                line.boxType = .separator
                views.append(line)
            }
            views.append(r)
        }
        let s = stack(views, spacing: 10)
        s.edgeInsets = NSEdgeInsets(top: 11, left: 14, bottom: 11, right: 14)
        embed(s.filled())
    }
    required init?(coder _: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.035).cgColor
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
    }
}

/// A word about a word, such as "Experimental".
final class Badge: NSView {
    init(_ text: String) {
        super.init(frame: .zero)
        wantsLayer = true
        let l = label(text, 10, .semibold, .warn, lines: 1)
        l.translatesAutoresizingMaskIntoConstraints = false
        addSubview(l)
        NSLayoutConstraint.activate([l.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5), l.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
                                     l.topAnchor.constraint(equalTo: topAnchor, constant: 1), l.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)])
        setContentHuggingPriority(.required, for: .horizontal)
    }
    required init?(coder _: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 5
        layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.14).cgColor
    }
}

extension NSView {
    func embed(_ v: NSView) {
        v.translatesAutoresizingMaskIntoConstraints = false
        addSubview(v)
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: topAnchor), v.bottomAnchor.constraint(equalTo: bottomAnchor),
                                     v.leadingAnchor.constraint(equalTo: leadingAnchor), v.trailingAnchor.constraint(equalTo: trailingAnchor)])
    }
}

/// "3 h 5 min", "12 min", "under a minute".
func duration(_ t: TimeInterval) -> String {
    let m = Int(t / 60)
    if m < 1 { return "under a minute" }
    return m < 60 ? "\(m) min" : m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
}

func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

/// A closed window leaves freed memory that malloc would keep for the next
/// one. That can be days away, so macOS gets it back.
func giveBackMemory() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { malloc_zone_pressure_relief(nil, 0) }
}
