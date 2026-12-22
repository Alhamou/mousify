import AppKit
import SwiftUI

/// What Mousify is doing right now, as the user sees it: one mark, one colour and one short line for each.
enum Stage: String, CaseIterable {
    case idle, connecting, listening, hearing, thinking, acting, approval, reply, done, failed

    var tint: NSColor {
        switch self {
        case .listening, .hearing, .reply: return NSColor(srgbRed: 0.46, green: 0.80, blue: 1, alpha: 1)
        case .approval: return NSColor(srgbRed: 1, green: 0.78, blue: 0.35, alpha: 1)
        case .done: return NSColor(srgbRed: 0.49, green: 0.88, blue: 0.58, alpha: 1)
        case .failed: return NSColor(srgbRed: 1, green: 0.50, blue: 0.45, alpha: 1)
        default: return .white
        }
    }
    var title: String {
        switch self {
        case .idle: return L("Ready", "جاهز")
        case .connecting: return L("Connecting", "جارٍ الاتصال")
        case .listening: return L("Say what you need", "قل ما تريد")
        case .hearing: return L("Listening", "أسمعك")
        case .thinking: return L("Understanding", "أفهم طلبك")
        case .acting: return L("Working", "أعمل على طلبك")
        case .approval: return L("Needs your OK", "بانتظار موافقتك")
        case .reply: return L("Waiting for your answer", "بانتظار جوابك")
        case .done: return L("Done", "تم")
        case .failed: return L("Didn’t work", "لم ينجح")
        }
    }
    var detail: String {
        switch self {
        case .idle: return L("The microphone is off.", "الميكروفون مغلق.")
        case .connecting: return L("Opening the line to the model.", "يفتح الاتصال بالنموذج.")
        case .listening: return L("The microphone is on, nothing said yet.", "الميكروفون يعمل ولم تتكلم بعد.")
        case .hearing: return L("The bars follow your voice.", "الأشرطة تتبع صوتك.")
        case .thinking: return L("You finished speaking. It reads the screen and works out what you want.", "انتهيت من الكلام، وهو يقرأ الشاشة ويفهم ما تريد.")
        case .acting: return L("It clicks and types, and says each step.", "يضغط ويكتب ويذكر كل خطوة.")
        case .approval: return L("Paused before a sensitive step.", "توقف قبل خطوة حساسة.")
        case .reply: return L("It asked you something. Speak or type.", "سألك سؤالاً. أجب بالصوت أو بالكتابة.")
        case .done: return L("The request is finished.", "انتهى الطلب.")
        case .failed: return L("The message below says why and what to do.", "الرسالة تحته تشرح السبب والحل.")
        }
    }
}

/// The mark: five strokes that are Mousify's pointer at rest and turn into sound bars, a turning ring, a pause sign, a tick…
/// Plain layers moved by the display's own clock: nothing runs while it rests, and SwiftUI has nothing to redraw.
final class StageMarkView: NSView {
    private struct Stroke { var x, y, len, angle, alpha: CGFloat }          // middle of the stroke, points from the centre, y up; degrees
    static let box: CGFloat = 24
    private let strokes = (0..<5).map { _ in CALayer() }
    private let holder = CALayer()
    private var link: CADisplayLink?
    private var previous = Stage.idle, changed = CACurrentMediaTime() - 10, pointer = Stage.idle
    private var heard: CGFloat = 0
    var level: Float = 0
    var scale: CGFloat = 1 { didSet { if scale != oldValue { invalidateIntrinsicContentSize(); tick() } } }
    var stage: Stage = .idle {
        didSet {
            guard stage != oldValue else { return }
            previous = oldValue; changed = CACurrentMediaTime(); run()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(holder)
        strokes.forEach { holder.addSublayer($0) }
        tick()
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.box * scale, height: Self.box * scale) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }               // clicks and drags belong to the panel
    override func layout() { super.layout(); tick() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); link?.invalidate(); link = nil; if window != nil { run() } }

    private func run() {
        guard window != nil else { return }
        if link == nil { link = displayLink(target: self, selector: #selector(step)); link?.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 60); link?.add(to: .main, forMode: .common) }
        link?.isPaused = false
    }
    @objc private func step() {
        tick()
        if CACurrentMediaTime() - changed > 1, calm || stage == .idle || stage == .done || stage == .failed { link?.isPaused = true }
    }
    private var calm: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && stage != .hearing }

    /// The five strokes of `s` at time `t`.
    private func pose(_ s: Stage, _ t: Double) -> [Stroke] {
        let t = calm ? 0 : t
        func line(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat), _ alpha: CGFloat = 1) -> Stroke {
            Stroke(x: (a.0 + b.0) / 2, y: (a.1 + b.1) / 2, len: hypot(b.0 - a.0, b.1 - a.1), angle: atan2(b.1 - a.1, b.0 - a.0) * 180 / .pi, alpha: alpha)
        }
        func wave(_ i: Int, _ speed: Double, _ lag: Double) -> CGFloat { CGFloat(sin(t * speed - Double(i) * lag) * 0.5 + 0.5) }
        switch s {
        case .idle, .acting:
            // the pointer; while it works it presses down once in a while, like a finger on a button
            let beat = s == .acting ? t.truncatingRemainder(dividingBy: 1.3) / 1.3 : 1
            let press = beat < 0.28 ? CGFloat(sin(beat / 0.28 * .pi)) : 0, k = 1 - 0.17 * press
            let tip: (CGFloat, CGFloat) = (-6.6, 7.4)
            func p(_ x: CGFloat, _ y: CGFloat) -> (CGFloat, CGFloat) { (tip.0 + (x - tip.0) * k, tip.1 + (y - tip.1) * k) }
            let right = p(8.2, -1.2), notch = p(0.6, -2.6), low = p(-4.4, -8.6)
            return [line(tip, right), line(right, notch), line(notch, low), line(low, tip), line(tip, tip, 0)]
        case .connecting:
            return (0..<5).map { Stroke(x: CGFloat($0 - 2) * 4.4, y: 0, len: 0, angle: 90, alpha: 0.25 + 0.75 * wave($0, 5, 0.9)) }
        case .listening, .reply:
            return (0..<5).map { Stroke(x: CGFloat($0 - 2) * 4.4, y: 0, len: 1.5 + 4.5 * wave($0, 2.4, 0.8), angle: 90, alpha: 1) }
        case .hearing:
            let weight: [CGFloat] = [0.5, 0.85, 1, 0.75, 0.45]
            return (0..<5).map { Stroke(x: CGFloat($0 - 2) * 4.4, y: 0, len: 2 + (heard * 15 + wave($0, 9, 1.3) * 3) * weight[$0], angle: 90, alpha: 1) }
        case .thinking:
            return (0..<5).map {
                let a = -t * 3.4 + Double($0) * 2 * .pi / 5
                return Stroke(x: CGFloat(cos(a)) * 7.2, y: CGFloat(sin(a)) * 7.2, len: 2.6, angle: CGFloat(a * 180 / .pi) + 90, alpha: 1 - CGFloat($0) * 0.17)
            }
        case .approval:
            let a = 0.65 + 0.35 * wave(0, 3, 0)
            return [-3.6, -3.6, 0, 3.6, 3.6].enumerated().map { Stroke(x: $1, y: 0, len: $0 == 2 ? 0 : 10, angle: 90, alpha: $0 == 2 ? 0 : a) }
        case .done:
            let short = line((-7, -0.4), (-2.2, -5.4)), long = line((-2.2, -5.4), (7.4, 5.6))
            return [short, short, long, long, long]
        case .failed:
            let bar = line((0, 7.6), (0, -1.4)), dot = line((0, -7), (0, -7))
            return [bar, bar, bar, dot, dot]
        }
    }

    private func tick() {
        let now = CACurrentMediaTime(), want = CGFloat(min(1, level * 1.4))
        heard += (want - heard) * (want > heard ? 0.45 : 0.14)                // up at once, down softly
        let u = min(1, max(0, (now - changed) / 0.42))
        let k = CGFloat(1 + 2.2 * pow(u - 1, 3) + 1.2 * pow(u - 1, 2))        // eases out a little past the end
        let a = pose(previous, now), b = pose(stage, now)
        let color = previous.tint.blended(withFraction: min(1, u * 1.6), of: stage.tint) ?? stage.tint
        let width = 2.5 * scale
        CATransaction.begin(); CATransaction.setDisableActions(true)
        holder.position = CGPoint(x: bounds.midX, y: bounds.midY)
        holder.opacity = 1
        for i in 0..<5 {
            func mix(_ p: CGFloat, _ q: CGFloat) -> CGFloat { p + (q - p) * k }
            var turn = (b[i].angle - a[i].angle).truncatingRemainder(dividingBy: 180)
            if turn > 90 { turn -= 180 } else if turn < -90 { turn += 180 }
            let l = strokes[i]
            l.backgroundColor = color.cgColor
            l.cornerRadius = width / 2
            l.bounds = CGRect(x: 0, y: 0, width: max(0, mix(a[i].len, b[i].len)) * scale + width, height: width)
            l.position = CGPoint(x: mix(a[i].x, b[i].x) * scale, y: mix(a[i].y, b[i].y) * scale)
            l.setAffineTransform(CGAffineTransform(rotationAngle: (a[i].angle + turn * k) * .pi / 180))
            l.opacity = Float(min(1, max(0, mix(a[i].alpha, b[i].alpha))))
        }
        CATransaction.commit()
    }
}

struct StageMark: NSViewRepresentable {
    var stage: Stage
    var level: Float = 0
    var scale: CGFloat = 1
    func makeNSView(context: Context) -> StageMarkView { let v = StageMarkView(); v.scale = scale; v.stage = stage; return v }
    func updateNSView(_ v: StageMarkView, context: Context) { v.scale = scale; v.level = level; v.stage = stage }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: StageMarkView, context: Context) -> CGSize? { nsView.intrinsicContentSize }
}
