import AppKit
import QuartzCore

/// Mousify's own pointer: a click-through overlay that shows where the agent is acting.
/// The user's real mouse is never moved by it. A classic pointer (same shape as the app icon): black inside,
/// a white rim and a thin black outline, with a light trail. While Mousify listens it stays on screen and breathes slowly.
final class GhostCursor {
    private var overlays: [(screen: NSScreen, window: NSWindow, root: CALayer)] = []
    private let cursor = CALayer()
    private let body = CALayer()                     // holds the three shape layers; breathes while waiting
    private var stay = false                         // listening: don't fade out
    private var breatheWork: DispatchWorkItem?
    private var current: CGPoint?          // AX coordinates (top-left origin)
    private var currentRoot: CALayer?
    private var fadeWork: DispatchWorkItem?
    private var pulse: CAShapeLayer?

    init() {
        rebuild()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.rebuild()
        }
        // The pointer: drawn three times (black outline, white rim, black fill), tip at the anchor point.
        let path = GhostCursor.arrowPath()
        for (color, width, fill) in [(NSColor.black, CGFloat(2 * (GhostCursor.rim + GhostCursor.line)), false),
                                     (NSColor.white, CGFloat(2 * GhostCursor.rim), false)] {
            let l = CAShapeLayer()
            l.path = path
            l.fillColor = fill ? color.cgColor : nil
            l.strokeColor = fill ? nil : color.cgColor
            l.lineWidth = width
            l.lineJoin = .round
            l.frame = CGRect(origin: .zero, size: GhostCursor.size)
            body.addSublayer(l)
        }
        // inside: dark gradient (lighter at the top), like the app icon
        let inside = CAGradientLayer()
        inside.frame = CGRect(origin: .zero, size: GhostCursor.size)
        inside.colors = [NSColor(white: 0.30, alpha: 1).cgColor, NSColor(white: 0.02, alpha: 1).cgColor]
        inside.startPoint = CGPoint(x: 0.5, y: 1); inside.endPoint = CGPoint(x: 0.5, y: 0)   // y-up: top → bottom
        let mask = CAShapeLayer(); mask.path = path; mask.frame = inside.bounds
        inside.mask = mask
        body.addSublayer(inside)
        cursor.bounds = CGRect(origin: .zero, size: GhostCursor.size)
        let tip = GhostCursor.tip
        cursor.anchorPoint = CGPoint(x: tip.x / GhostCursor.size.width, y: tip.y / GhostCursor.size.height)   // the tip sits on the target
        body.bounds = cursor.bounds
        body.anchorPoint = cursor.anchorPoint          // breathe around the tip, so it never drifts off target
        body.position = tip
        cursor.addSublayer(body)
        cursor.shadowColor = NSColor.black.cgColor
        cursor.shadowOpacity = 0.35
        cursor.shadowRadius = 4
        cursor.shadowOffset = CGSize(width: 0, height: -2)
        cursor.opacity = 0
    }

    // Outline of the pointer, traced from the reference drawing (y-up units, 148 × 176); the icon uses the same one.
    private static let outline: [(CGFloat, CGFloat)] = [(26.4,176.0), (31.0,174.0), (33.9,172.0), (36.4,170.0), (38.8,168.0), (41.2,166.0), (43.8,164.0), (46.1,162.0), (48.6,160.0), (51.0,158.0), (53.4,156.0), (55.8,154.0), (58.2,152.0), (60.6,150.0), (63.0,148.0), (65.5,146.0), (68.0,144.0), (70.4,142.0), (72.8,140.0), (75.3,138.0), (77.6,136.0), (80.0,134.0), (82.3,132.0), (84.8,130.0), (87.4,128.0), (89.7,126.0), (92.3,124.0), (94.6,122.0), (97.0,120.0), (99.5,118.0), (101.8,116.0), (104.2,114.0), (106.6,112.0), (109.1,110.0), (111.6,108.0), (113.9,106.0), (116.5,104.0), (118.8,102.0), (121.2,100.0), (123.7,98.0), (126.0,96.0), (128.5,94.0), (130.9,92.0), (133.3,90.0), (135.8,88.0), (138.2,86.0), (140.7,84.0), (142.8,82.0), (144.5,80.0), (145.8,78.0), (146.8,76.0), (147.4,74.0), (147.8,72.0), (148.0,70.0), (148.0,68.0), (147.6,66.0), (147.2,64.0), (146.3,62.0), (145.2,60.0), (143.8,58.0), (141.9,56.0), (139.3,54.0), (134.3,52.0), (81.0,50.0), (75.7,48.0), (72.1,46.0), (69.2,44.0), (66.8,42.0), (64.8,40.0), (63.1,38.0), (61.7,36.0), (60.0,34.0), (58.6,32.0), (57.0,30.0), (55.6,28.0), (54.0,26.0), (52.6,24.0), (50.9,22.0), (49.5,20.0), (47.9,18.0), (46.4,16.0), (44.9,14.0), (43.5,12.0), (41.9,10.0), (40.4,8.0), (38.8,6.0), (36.9,4.0), (34.3,2.0), (30.1,0.0), (19.5,0.0), (15.2,2.0), (12.6,4.0), (10.7,6.0), (9.2,8.0), (8.2,10.0), (7.6,12.0), (7.0,14.0), (6.8,16.0), (6.7,18.0), (6.7,20.0), (6.6,22.0), (6.5,24.0), (6.2,26.0), (6.0,28.0), (5.9,30.0), (5.9,32.0), (5.9,34.0), (5.8,36.0), (5.7,38.0), (5.7,40.0), (5.6,42.0), (5.5,44.0), (5.3,46.0), (5.1,48.0), (5.0,50.0), (4.9,52.0), (4.8,54.0), (4.8,56.0), (4.8,58.0), (4.7,60.0), (4.6,62.0), (4.5,64.0), (4.4,66.0), (4.2,68.0), (4.1,70.0), (4.0,72.0), (3.9,74.0), (3.8,76.0), (3.8,78.0), (3.7,80.0), (3.6,82.0), (3.5,84.0), (3.4,86.0), (3.3,88.0), (3.2,90.0), (3.0,92.0), (2.9,94.0), (2.8,96.0), (2.8,98.0), (2.7,100.0), (2.7,102.0), (2.6,104.0), (2.5,106.0), (2.4,108.0), (2.2,110.0), (2.0,112.0), (1.8,114.0), (1.8,116.0), (1.8,118.0), (1.7,120.0), (1.7,122.0), (1.6,124.0), (1.6,126.0), (1.5,128.0), (1.3,130.0), (1.1,132.0), (0.9,134.0), (0.9,136.0), (0.8,138.0), (0.7,140.0), (0.7,142.0), (0.6,144.0), (0.6,146.0), (0.5,148.0), (0.4,150.0), (0.2,152.0), (0.0,154.0), (0.0,156.0), (0.0,158.0), (0.5,160.0), (0.8,162.0), (1.6,164.0), (2.6,166.0), (3.7,168.0), (5.4,170.0), (7.4,172.0), (10.3,174.0), (14.8,176.0)]
    private static let height: CGFloat = 28, margin: CGFloat = 4, rim: CGFloat = 2, line: CGFloat = 1
    private static var scale: CGFloat { height / 176 }
    static var size: CGSize { CGSize(width: 148 * scale + 2 * margin, height: height + 2 * margin) }
    /// The click point: the rounded top-left tip of the pointer.
    static var tip: CGPoint { CGPoint(x: margin + 8 * scale, y: margin + 172 * scale) }

    static func arrowPath() -> CGPath {
        let q = outline.map { CGPoint(x: margin + $0.0 * scale, y: margin + $0.1 * scale) }
        let n = q.count
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        let p = CGMutablePath()
        p.move(to: mid(q[n - 1], q[0]))
        for i in 0..<n { p.addQuadCurve(to: mid(q[i], q[(i + 1) % n]), control: q[i]) }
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
        stopBreathing(resumeAfter: dur + 0.6)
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

    /// Listening on: the pointer stays visible (under the panel if it hasn't acted yet) and breathes slowly.
    /// Listening off: it fades out.
    func setListening(_ on: Bool) {
        stay = on
        if on {
            fadeWork?.cancel()
            if cursor.superlayer == nil, let root = overlays.first?.root {
                CATransaction.begin(); CATransaction.setDisableActions(true)
                root.addSublayer(cursor); currentRoot = root
                cursor.position = CGPoint(x: root.bounds.midX, y: root.bounds.maxY - 70)
                CATransaction.commit()
            }
            if cursor.opacity < 0.5 {
                cursor.opacity = 1
                let f = CABasicAnimation(keyPath: "opacity"); f.fromValue = 0; f.toValue = 1; f.duration = 0.3
                cursor.add(f, forKey: "in")
            }
            breathe()
        } else {
            hide()
        }
    }

    private func breathe() {
        guard stay, body.animation(forKey: "breathe") == nil else { return }
        let s = CABasicAnimation(keyPath: "transform.scale"); s.fromValue = 1; s.toValue = 1.12
        let o = CABasicAnimation(keyPath: "opacity"); o.fromValue = 1; o.toValue = 0.72
        let g = CAAnimationGroup(); g.animations = [s, o]
        g.duration = 1.4; g.autoreverses = true; g.repeatCount = .infinity
        g.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        body.add(g, forKey: "breathe")
    }

    private func stopBreathing(resumeAfter delay: Double) {
        breatheWork?.cancel()
        body.removeAnimation(forKey: "breathe")
        guard stay else { return }
        let w = DispatchWorkItem { [weak self] in self?.breathe() }
        breatheWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    func hide() {
        breatheWork?.cancel(); body.removeAnimation(forKey: "breathe")
        pulse?.removeFromSuperlayer(); pulse = nil
        let f = CABasicAnimation(keyPath: "opacity"); f.fromValue = cursor.opacity; f.toValue = 0; f.duration = 0.4
        cursor.opacity = 0
        cursor.add(f, forKey: "out")
    }

    private func scheduleFade() {
        fadeWork?.cancel()
        guard !stay else { return }
        let w = DispatchWorkItem { [weak self] in self?.hide() }
        fadeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: w)
    }
}
