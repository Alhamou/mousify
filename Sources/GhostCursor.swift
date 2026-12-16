import AppKit
import QuartzCore

/// Sawt's own pointer: a click-through overlay that shows where the agent is acting.
/// The user's real mouse is never moved by it. Black rounded triangle, white rim, a light trail.
final class GhostCursor {
    private var overlays: [(screen: NSScreen, window: NSWindow, root: CALayer)] = []
    private let cursor = CALayer()
    private let shape = CAShapeLayer()
    private var current: CGPoint?          // AX coordinates (top-left origin)
    private var currentRoot: CALayer?
    private var fadeWork: DispatchWorkItem?
    private var pulse: CAShapeLayer?

    init() {
        rebuild()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.rebuild()
        }
        // The arrow: tip at the layer's top-left, pointing up-left (y-up layer coordinates).
        let path = GhostCursor.arrowPath()
        shape.path = path
        shape.fillColor = NSColor(white: 0.03, alpha: 1).cgColor
        shape.strokeColor = NSColor.white.cgColor
        shape.lineWidth = 2
        shape.lineJoin = .round
        cursor.addSublayer(shape)
        cursor.bounds = CGRect(x: 0, y: 0, width: 26, height: 26)
        cursor.anchorPoint = CGPoint(x: 0, y: 1)          // the layer's top-left (0,26) sits on the target = the tip
        shape.frame = cursor.bounds
        cursor.shadowColor = NSColor.black.cgColor
        cursor.shadowOpacity = 0.35
        cursor.shadowRadius = 4
        cursor.shadowOffset = CGSize(width: 0, height: -2)
        cursor.opacity = 0
    }

    static func arrowPath() -> CGPath {
        // Rounded triangle: sharp-ish tip at the top-left, two soft corners below it.
        let p = CGMutablePath()
        // y-up: the tip (0,26) is the click point, the body hangs down-right.
        let H: CGFloat = 26
        let a = CGPoint(x: 0, y: H), b = CGPoint(x: 19, y: H - 7.5), c = CGPoint(x: 7.5, y: H - 19)
        func lerp(_ p1: CGPoint, _ p2: CGPoint, _ t: CGFloat) -> CGPoint { CGPoint(x: p1.x + (p2.x - p1.x) * t, y: p1.y + (p2.y - p1.y) * t) }
        p.move(to: lerp(a, b, 0.07))
        p.addLine(to: lerp(a, b, 0.82))
        p.addQuadCurve(to: lerp(b, c, 0.2), control: b)
        p.addLine(to: lerp(b, c, 0.8))
        p.addQuadCurve(to: lerp(c, a, 0.18), control: c)
        p.addLine(to: lerp(c, a, 0.93))
        p.addQuadCurve(to: lerp(a, b, 0.07), control: a)
        p.closeSubpath()
        return p
    }

    private func rebuild() {
        for o in overlays { o.window.orderOut(nil) }
        overlays = NSScreen.screens.map { screen in
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
            w.ignoresMouseEvents = true
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let v = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            v.wantsLayer = true
            w.contentView = v
            w.orderFrontRegardless()
            return (screen, w, v.layer!)
        }
        currentRoot = nil
    }

    /// AX global point → (overlay layer, local y-up point)
    private func locate(_ p: CGPoint) -> (CALayer, CGPoint)? {
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let cocoa = CGPoint(x: p.x, y: primaryH - p.y)
        guard let o = overlays.first(where: { $0.screen.frame.contains(cocoa) }) ?? overlays.first else { return nil }
        return (o.root, CGPoint(x: cocoa.x - o.screen.frame.minX, y: cocoa.y - o.screen.frame.minY))
    }

    /// Glide to `p`; returns the travel time so the caller can act as it lands.
    @discardableResult
    func move(to p: CGPoint) -> TimeInterval {
        guard let (root, local) = locate(p) else { return 0 }
        fadeWork?.cancel()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if currentRoot !== root {
            cursor.removeFromSuperlayer(); root.addSublayer(cursor); currentRoot = root
            if current == nil || locate(current!)?.0 !== root {
                // start near the top centre, under the panel
                cursor.position = CGPoint(x: root.bounds.midX, y: root.bounds.maxY - 70)
            }
        }
        CATransaction.commit()
        let from = cursor.position
        let dist = hypot(local.x - from.x, local.y - from.y)
        let dur = dist < 2 ? 0.0 : min(0.3, max(0.14, Double(dist) / 3200))
        // a gentle arc rather than a straight line
        let mid = CGPoint(x: (from.x + local.x) / 2, y: (from.y + local.y) / 2)
        let n = CGPoint(x: -(local.y - from.y), y: local.x - from.x)
        let len = max(1, hypot(n.x, n.y))
        let bend = min(60, dist * 0.12)
        let ctrl = CGPoint(x: mid.x + n.x / len * bend, y: mid.y + n.y / len * bend)
        let path = CGMutablePath(); path.move(to: from); path.addQuadCurve(to: local, control: ctrl)

        let wasHidden = cursor.opacity < 0.5
        cursor.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursor.position = local
        cursor.opacity = 1
        CATransaction.commit()
        if dur > 0 {
            let a = CAKeyframeAnimation(keyPath: "position")
            a.path = path; a.duration = dur
            a.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.0, 0.2, 1)
            a.calculationMode = .paced
            cursor.add(a, forKey: "move")
            trail(path, in: root, duration: dur)
        }
        if wasHidden {
            let f = CABasicAnimation(keyPath: "opacity"); f.fromValue = 0; f.toValue = 1; f.duration = 0.15
            cursor.add(f, forKey: "in")
        }
        current = p
        scheduleFade()
        return dur
    }

    private func trail(_ path: CGPath, in root: CALayer, duration: Double) {
        let t = CAShapeLayer()
        t.path = path
        t.fillColor = nil
        t.strokeColor = NSColor.white.withAlphaComponent(0.55).cgColor
        t.lineWidth = 3
        t.lineCap = .round
        t.shadowColor = NSColor.black.cgColor; t.shadowOpacity = 0.25; t.shadowRadius = 3
        t.strokeEnd = 1; t.strokeStart = 1
        root.insertSublayer(t, below: cursor)
        let end = CABasicAnimation(keyPath: "strokeEnd"); end.fromValue = 0; end.toValue = 1
        end.duration = duration; end.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.0, 0.2, 1)
        let start = CABasicAnimation(keyPath: "strokeStart"); start.fromValue = 0; start.toValue = 1
        start.duration = duration * 1.5; start.timingFunction = CAMediaTimingFunction(name: .easeIn)
        let g = CAAnimationGroup(); g.animations = [end, start]; g.duration = duration * 1.5
        t.add(g, forKey: "trail")
        DispatchQueue.main.asyncAfter(deadline: .now() + duration * 1.5 + 0.05) { t.removeFromSuperlayer() }
    }

    /// Ripple + tiny press under the tip.
    func click(at p: CGPoint) {
        guard let (root, local) = locate(p) else { return }
        let r = CAShapeLayer()
        r.path = CGPath(ellipseIn: CGRect(x: -10, y: -10, width: 20, height: 20), transform: nil)
        r.position = local
        r.fillColor = NSColor.white.withAlphaComponent(0.25).cgColor
        r.strokeColor = NSColor.white.withAlphaComponent(0.9).cgColor
        r.lineWidth = 1.5
        root.insertSublayer(r, below: cursor)
        let s = CABasicAnimation(keyPath: "transform.scale"); s.fromValue = 0.4; s.toValue = 2.0
        let o = CABasicAnimation(keyPath: "opacity"); o.fromValue = 1; o.toValue = 0
        let g = CAAnimationGroup(); g.animations = [s, o]; g.duration = 0.42
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        r.opacity = 0
        r.add(g, forKey: "ripple")
        let press = CAKeyframeAnimation(keyPath: "transform.scale")
        press.values = [1, 0.82, 1.06, 1]; press.keyTimes = [0, 0.3, 0.7, 1]; press.duration = 0.28
        cursor.add(press, forKey: "press")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { r.removeFromSuperlayer() }
        scheduleFade()
    }

    /// Amber breathing ring while waiting for the user's approval.
    func waitRing(at p: CGPoint?) {
        pulse?.removeFromSuperlayer(); pulse = nil
        guard let p, let (root, local) = locate(p) else { return }
        fadeWork?.cancel()
        let r = CAShapeLayer()
        r.path = CGPath(ellipseIn: CGRect(x: -18, y: -18, width: 36, height: 36), transform: nil)
        r.position = local
        r.fillColor = nil
        r.strokeColor = NSColor(red: 1, green: 0.78, blue: 0.35, alpha: 0.95).cgColor
        r.lineWidth = 2.5
        root.insertSublayer(r, below: cursor)
        let s = CABasicAnimation(keyPath: "transform.scale"); s.fromValue = 0.8; s.toValue = 1.25
        s.duration = 0.7; s.autoreverses = true; s.repeatCount = .infinity
        s.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        r.add(s, forKey: "breathe")
        pulse = r
    }

    func hide() {
        pulse?.removeFromSuperlayer(); pulse = nil
        let f = CABasicAnimation(keyPath: "opacity"); f.fromValue = cursor.opacity; f.toValue = 0; f.duration = 0.4
        cursor.opacity = 0
        cursor.add(f, forKey: "out")
    }

    private func scheduleFade() {
        fadeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.hide() }
        fadeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: w)
    }
}
