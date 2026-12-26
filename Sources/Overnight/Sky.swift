import AppKit

/// Motion for the things that are on screen. All of it is Core Animation: the
/// window server plays it, this process only says what should move, and it ends
/// with the view.
enum Motion {
    /// The loops and the travel go. Colors still fade, because they mean something.
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let out = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)

    /// Back and forth for as long as the layer is there, at a frame rate that
    /// suits something this slow.
    static func breathe(_ l: CALayer, _ key: String, _ from: Any, _ to: Any, _ seconds: CFTimeInterval, back: Bool = true) {
        guard !reduced else { return }
        let a = CABasicAnimation(keyPath: key)
        (a.fromValue, a.toValue, a.duration, a.autoreverses, a.repeatCount) = (from, to, seconds, back, .infinity)
        a.timingFunction = CAMediaTimingFunction(name: back ? .easeInEaseOut : .easeOut)
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 24)
        l.add(a, forKey: key)
    }

    /// Fades in. The view itself is never see-through, so it can't stay that way
    /// when the animation doesn't run, as with the display asleep.
    static func appear(_ v: NSView, _ seconds: CFTimeInterval) {
        v.wantsLayer = true
        let a = CABasicAnimation(keyPath: "opacity")
        (a.fromValue, a.duration) = (0, seconds)
        v.layer?.add(a, forKey: "in")
    }

    /// Fades to whatever the layer's content is about to become.
    static func fade(_ v: NSView) {
        let t = CATransition()
        t.duration = 0.2
        v.layer?.add(t, forKey: "fade")
    }
}

/// The night sky behind the status. The moon rises when the Mac is kept awake
/// and crosses to the stop time; in the morning the sun is there instead.
final class Sky: NSView {
    enum Hour { case dusk, night, morning }
    struct Look: Equatable {
        var hour = Hour.dusk
        /// How far the night has come, 0 to 1. Without a stop time the moon
        /// stands at its highest.
        var progress = 0.0
        var from = "", to = ""
    }

    /// The height of the sky above the words.
    static let height: CGFloat = 92
    private static let gold = NSColor(srgbRed: 0.969, green: 0.839, blue: 0.502, alpha: 1).cgColor

    /// Hangs from the top, whatever the words under it need.
    private let scene = CALayer()
    private let dots = CAShapeLayer(), sparkles = CAShapeLayer()
    /// The way ahead, dotted, and the part behind.
    private let ahead = CAShapeLayer(), behind = CAShapeLayer()
    private let body = CALayer(), glow = CAGradientLayer(), disc = CAShapeLayer()
    private let from = label("", 11, .medium, .white.withAlphaComponent(0.72), lines: 1)
    private let to = label("", 11, .medium, .white.withAlphaComponent(0.72), lines: 1)
    private var look: Look?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // White text on it in either theme, so its controls are dark ones.
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        (dots.fillColor, sparkles.fillColor) = (NSColor.white.withAlphaComponent(0.8).cgColor, NSColor.white.cgColor)
        for l in [ahead, behind] {
            l.fillColor = nil
            l.lineCap = .round
        }
        (ahead.strokeColor, ahead.lineWidth, ahead.lineDashPattern) = (NSColor.white.withAlphaComponent(0.4).cgColor, 1.6, [0, 6])
        (behind.strokeColor, behind.lineWidth) = (Self.gold.copy(alpha: 0.75), 1.6)
        glow.type = .radial
        (glow.startPoint, glow.endPoint) = (CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 1))
        glow.colors = [Self.gold.copy(alpha: 0.5)!, Self.gold.copy(alpha: 0.14)!, Self.gold.copy(alpha: 0)!]
        glow.locations = [0, 0.45, 1]
        glow.frame = CGRect(x: -46, y: -46, width: 92, height: 92)
        disc.fillColor = Self.gold
        [glow, disc].forEach(body.addSublayer)
        [dots, sparkles, ahead, behind, body].forEach(scene.addSublayer)
        layer!.addSublayer(scene)
        drawSparkles()
        for t in [from, to] {
            t.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            t.translatesAutoresizingMaskIntoConstraints = false
            addSubview(t)
            t.topAnchor.constraint(equalTo: topAnchor, constant: Self.height - 17).isActive = true
        }
        from.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16).isActive = true
        to.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16).isActive = true
    }
    required init?(coder _: NSCoder) { nil }

    override func makeBackingLayer() -> CALayer {
        let g = CAGradientLayer()
        (g.startPoint, g.endPoint) = (CGPoint(x: 0.2, y: 1), CGPoint(x: 0.8, y: 0))
        return g
    }

    private static func colors(_ h: Hour) -> [CGColor] {
        func rgb(_ v: Int) -> CGColor { CGColor(srgbRed: CGFloat(v >> 16) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
        switch h {
        case .dusk: return [rgb(0x2A2D3B), rgb(0x3F4459)]
        case .night: return [rgb(0x1B1E41), rgb(0x3A316F)]
        case .morning: return [rgb(0x4F3D70), rgb(0x7A4B70)]
        }
    }

    // MARK: Shapes

    /// A point on the arc from the left horizon to the right one.
    private func place(_ p: Double) -> CGPoint {
        CGPoint(x: PopoverContent.width / 2 - 128 * cos(.pi * p), y: 26 + 42 * sin(.pi * p))
    }
    private func arc(_ a: Double, _ b: Double) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: (0...40).map { place(a + (b - a) * Double($0) / 40) })
        return path
    }

    /// The app icon's crescent.
    private static let crescent: CGPath = {
        let r = 13.0, p = CGMutablePath(), d = Double.pi / 180
        p.addArc(center: .zero, radius: r, startAngle: 96.7 * d, endAngle: 344.1 * d, clockwise: false)
        p.addArc(center: CGPoint(x: 0.54 * r, y: 0.46 * r), radius: 0.846 * r, startAngle: 299.9 * d, endAngle: 140.9 * d, clockwise: true)
        p.closeSubpath()
        return p
    }()

    /// The same stars every night, kept above the words.
    private static let stars: [(x: CGFloat, y: CGFloat, r: CGFloat)] = [
        (22, 20, 0.8), (47, 44, 0.6), (70, 14, 1), (96, 30, 0.6), (121, 12, 0.7), (150, 38, 0.6), (168, 10, 0.9), (194, 26, 0.6), (215, 46, 0.7),
        (232, 13, 0.8), (258, 33, 0.6), (287, 16, 1), (306, 44, 0.7), (325, 25, 0.6), (136, 58, 0.5), (270, 60, 0.5), (60, 66, 0.5),
    ]
    /// None of them where the moon is: they would show through the crescent.
    private func drawStars(around moon: CGPoint) {
        let small = CGMutablePath()
        for s in Self.stars where hypot(s.x - moon.x, Self.height - s.y - moon.y) > 15 {
            small.addEllipse(in: CGRect(x: s.x - s.r, y: Self.height - s.y - s.r, width: s.r * 2, height: s.r * 2))
        }
        dots.path = small
    }
    private func drawSparkles() {
        let big = CGMutablePath()
        for (x, y, r) in [(292.0, 30.0, 4.5), (248.0, 20.0, 3.0), (34.0, 32.0, 3.5)] as [(CGFloat, CGFloat, CGFloat)] {
            let c = CGPoint(x: x, y: Self.height - y)
            big.addLines(between: (0..<8).map { i in
                let a = CGFloat(i) * .pi / 4, l = i % 2 == 0 ? r : r * 0.26
                return CGPoint(x: c.x + l * cos(a), y: c.y + l * sin(a))
            })
            big.closeSubpath()
        }
        sparkles.path = big
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scene.frame = CGRect(x: 0, y: bounds.maxY - Self.height, width: bounds.width, height: Self.height)
        CATransaction.commit()
    }

    /// Where the moon stands. Never quite on the horizon, where the times are.
    private static func spot(_ l: Look) -> Double { l.hour == .morning ? 0.9 : min(max(l.progress, 0.1), 0.9) }

    // MARK: Change

    func show(_ new: Look) {
        guard new != look else { return }
        let old = look
        look = new
        (from.stringValue, to.stringValue) = (new.from, new.to)
        let night = new.hour == .night, morning = new.hour == .morning
        let lit = night || morning

        CATransaction.begin()
        CATransaction.setAnimationDuration(old == nil ? 0 : 0.8)
        CATransaction.setAnimationTimingFunction(Motion.out)
        // AppKit turns off the animations of a view's own layer.
        if old != nil {
            let a = CABasicAnimation(keyPath: "colors")
            a.fromValue = (layer as? CAGradientLayer)?.colors
            layer?.add(a, forKey: "colors")
        }
        (layer as? CAGradientLayer)?.colors = Self.colors(new.hour)
        dots.opacity = night ? 1 : morning ? 0 : 0.3
        sparkles.opacity = night ? 1 : 0
        glow.opacity = lit ? 1 : 0
        body.opacity = lit ? 1 : 0.55
        ahead.opacity = morning ? 0 : lit ? 1 : 0.6
        behind.opacity = lit ? 1 : 0
        CATransaction.setDisableActions(true)
        let end = Self.spot(new)
        body.position = place(end)
        drawStars(around: place(end))
        // The line leaves room for the moon, or it would show through the crescent.
        ahead.path = arc(min(end + 0.09, 1), 1)
        // Just risen, there's no way behind it worth a line.
        behind.path = end > 0.12 ? arc(0, end - 0.07) : nil
        CATransaction.commit()

        // The sun is a disc with the same light around it.
        disc.path = morning ? CGPath(ellipseIn: CGRect(x: -11, y: -11, width: 22, height: 22), transform: nil) : Self.crescent
        if night, old?.hour != .night {
            Motion.breathe(dots, "opacity", 1, 0.45, 2.6)
            Motion.breathe(sparkles, "opacity", 0.35, 1, 1.9)
        } else if !night {
            [dots, sparkles].forEach { $0.removeAllAnimations() }
        }
        if lit, old?.hour != new.hour { Motion.breathe(glow, "opacity", 1, 0.6, 3.2) } else if !lit { glow.removeAnimation(forKey: "opacity") }

        // It rises when it's lit, sinks when it's put out, and settles when the
        // popover opens.
        let start = old.map { $0.hour == new.hour ? Self.spot($0) : lit ? 0 : Self.spot($0) } ?? (lit ? max(0, end - 0.14) : end)
        guard !Motion.reduced, abs(end - start) > 0.005 || lit && old == nil else { return }
        let move = CAKeyframeAnimation(keyPath: "position")
        move.path = arc(start, end)
        move.calculationMode = .paced
        let line = CABasicAnimation(keyPath: "strokeEnd")
        (line.fromValue, line.toValue) = (min(start / end, 1), 1)
        for (l, a) in [(body, move), (behind, line)] as [(CALayer, CAAnimation)] {
            a.duration = old == nil ? 0.9 : 1.1
            a.timingFunction = Motion.out
            l.add(a, forKey: "move")
        }
        guard lit, old?.hour != new.hour, old != nil else { return }
        // Lit up: it grows out of the horizon, and its light spreads after it.
        for (l, from, seconds) in [(body, 0.45, 0.9), (glow, 0.2, 1.6)] as [(CALayer, Double, Double)] {
            let grow = CABasicAnimation(keyPath: "transform.scale")
            (grow.fromValue, grow.duration, grow.timingFunction) = (from, seconds, Motion.out)
            l.add(grow, forKey: "grow")
        }
    }
}

/// How full or how hot, with a mark where the limit is.
final class Meter: NSView {
    private let fill = CALayer(), mark = CALayer()
    private let value: Double, limit: Double?, color: NSColor, grows: Bool
    private static let thick: CGFloat = 5

    init(_ value: Double, limit: Double?, _ color: NSColor, grows: Bool) {
        (self.value, self.limit, self.color, self.grows) = (min(max(value, 0), 1), limit, color, grows && !Motion.reduced)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.thick / 2
        fill.cornerRadius = Self.thick / 2
        fill.anchorPoint = .zero
        mark.cornerRadius = 1
        mark.isHidden = limit == nil
        [fill, mark].forEach { layer?.addSublayer($0) }
        // The words next to it say the same.
        setAccessibilityElement(false)
    }
    required init?(coder _: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.thick) }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.masksToBounds = false
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
        fill.backgroundColor = color.cgColor
        mark.backgroundColor = NSColor.labelColor.withAlphaComponent(0.65).cgColor
    }

    override func layout() {
        super.layout()
        let full = CGRect(x: 0, y: 0, width: max(bounds.width * value, Self.thick), height: Self.thick)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let first = fill.bounds.isEmpty
        (fill.position, fill.bounds) = (.zero, full)
        mark.frame = CGRect(x: (bounds.width * (limit ?? 0) - 1).rounded(), y: -2.5, width: 2, height: Self.thick + 5)
        CATransaction.commit()
        guard first, grows, bounds.width > 0 else { return }
        let a = CABasicAnimation(keyPath: "bounds.size.width")
        (a.fromValue, a.duration, a.timingFunction) = (Self.thick, 0.8, Motion.out)
        fill.add(a, forKey: "grow")
    }
}

/// A session's state as a dot: it sends out a ring while there's work.
final class Dot: NSView {
    enum Kind { case working, waiting, quiet }
    private let kind: Kind, color: NSColor
    private let core = CALayer(), ring = CALayer()

    init(_ kind: Kind, _ color: NSColor) {
        (self.kind, self.color) = (kind, color)
        super.init(frame: .zero)
        wantsLayer = true
        for l in [ring, core] {
            l.frame = CGRect(x: 0, y: 0, width: 8, height: 8)
            l.cornerRadius = 4
            layer?.addSublayer(l)
        }
        ring.opacity = 0
        setAccessibilityElement(false)
    }
    required init?(coder _: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 8, height: 8) }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        core.backgroundColor = kind == .quiet ? nil : color.cgColor
        core.borderColor = NSColor.tertiaryLabelColor.cgColor
        core.borderWidth = kind == .quiet ? 1.5 : 0
        ring.backgroundColor = color.cgColor
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layer?.masksToBounds = false
        guard window != nil, kind == .working else { return }
        Motion.breathe(ring, "transform.scale", 1, 2.4, 1.8, back: false)
        Motion.breathe(ring, "opacity", 0.45, 0, 1.8, back: false)
    }
}
