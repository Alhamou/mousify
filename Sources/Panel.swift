import AppKit
import SwiftUI

/// Everything the panel shows. Mutated on the main thread only.
final class UIModel: ObservableObject {
    enum Phase { case idle, connecting, listening, hearing, working, approval }
    enum Kind { case answer, question, error, info }
    /// What the user can do about a message, as a button on it.
    enum Fix { case accessibility, microphone, screen, key }
    struct Message: Equatable { let kind: Kind; let text: String; var fix: Fix? = nil; let id = UUID() }
    struct Approval { let title: String; let detail: String; let decide: (Bool) -> Void }

    @Published var phase: Phase = .idle {
        didSet {
            if phase != .working && phase != .approval { acting = false }
            if phase != .idle && phase != .listening { outcome = nil }
        }
    }
    @Published var acting = false              // the running task has taken its first step
    @Published var outcome: Bool?              // for a moment after a task: whether it worked
    @Published var hover = false               // the pointer is over the panel, or one of its menus is open
    @Published var opensUp = false             // the panel sits low on the screen, so messages appear above it
    @Published var textSize = TextSize.current
    @Published var hideIdle = UserDefaults.standard.bool(forKey: "hideIdle")
    @Published var hotkey = HotKey.current
    @Published var heard = ""
    @Published var status = ""
    @Published var understood = ""          // the model's reading of the request, shown under what was heard
    @Published var message: Message?
    @Published var level: Float = 0
    @Published var typing = false
    @Published var typed = ""
    @Published var mode: SafetyMode = SafetyMode.current
    @Published var engine: Engine = Engine.current
    @Published var lang: Lang = Lang.current
    @Published var browser: Browser.App? = Browser.current
    @Published var pictures = Look.wanted
    var onEngine: ((Engine) -> Void)?
    var onPictures: ((Bool) -> Void)?
    var onDrag: ((Bool) -> Void)?             // true while the user drags the panel, false when they let go
    @Published var device = ""
    var onFix: ((Fix) -> Void)?
    var onSettings: (() -> Void)?
    @Published var approval: Approval?

    var onMic: (() -> Void)?
    var onStop: (() -> Void)?
    var onSubmitText: ((String) -> Void)?
    var onTypingChanged: ((Bool) -> Void)?

    var micOn: Bool { [.connecting, .listening, .hearing].contains(phase) || (phase == .working && listeningFlag) }
    var listeningFlag = false

    var stage: Stage {
        switch phase {
        case .connecting: return .connecting
        case .hearing: return .hearing
        case .working: return acting ? .acting : .thinking
        case .approval: return .approval
        case .idle, .listening:
            if let o = outcome { return o ? .done : .failed }
            if message?.kind == .question { return .reply }
            if message?.kind == .error { return .failed }
            return phase == .idle ? .idle : .listening
        }
    }
    /// A short notice ("Stopped") fits in the capsule itself; anything longer gets a card.
    var notice: String? { message.flatMap { $0.kind == .info && $0.fix == nil && $0.text.count <= 34 ? $0.text : nil } }
    /// Nothing to show and nothing going on: the panel may step aside, if the user wants that.
    var resting: Bool { phase == .idle && message == nil && approval == nil && !typing && !hover && outcome == nil }

    /// A tick or a mark for a moment, when a task ends without anything else to show.
    func finish(_ worked: Bool) {
        outcome = worked
        outcomeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.outcome = nil }
        outcomeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: w)
    }
    private var outcomeWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    /// Arabic text whose line starts with a bullet or an English word would otherwise lay out left-to-right.
    static func isArabic(_ s: String) -> Bool { s.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) }
    static func rtl(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) else { return s }
        return s.split(separator: "\n", omittingEmptySubsequences: false).map { "\u{200F}" + $0 }.joined(separator: "\n")
    }

    func show(_ kind: Kind, _ text: String, seconds: Double? = nil, fix: Fix? = nil) {
        message = Message(kind: kind, text: UIModel.rtl(text), fix: fix)
        hideWork?.cancel()
        if kind != .question { hide(after: seconds ?? max(8, Double(text.count) * 0.11)) }
    }
    /// A message that is being read stays: while the pointer is on the panel, its time doesn't run out.
    private func hide(after s: Double) {
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.hover { self.hide(after: 1.5) } else { self.message = nil }
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }
}

enum TextSize: Int, CaseIterable {
    case small, regular, large
    static var current: TextSize {
        get { TextSize(rawValue: UserDefaults.standard.object(forKey: "textSize") as? Int ?? 1) ?? .regular }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "textSize") }
    }
    var title: String { [L("Small", "صغير"), L("Regular", "عادي"), L("Large", "كبير")][rawValue] }
    /// Short answers are read at a glance from afar, long ones like a text.
    func points(for text: String) -> CGFloat { (text.count <= 70 ? 21 : text.count <= 220 ? 17.5 : 15.5) * [0.86, 1, 1.22][rawValue] }
}

/// The key that starts and stops listening, tapped on its own.
enum HotKey: String, CaseIterable {
    case option, command, control
    static var current: HotKey {
        get { UserDefaults.standard.string(forKey: "hotkey").flatMap(HotKey.init(rawValue:)) ?? .option }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "hotkey") }
    }
    var code: UInt16 { switch self { case .option: return 61; case .command: return 54; case .control: return 62 } }
    var flag: NSEvent.ModifierFlags { switch self { case .option: return .option; case .command: return .command; case .control: return .control } }
    var sign: String { switch self { case .option: return "⌥"; case .command: return "⌘"; case .control: return "⌃" } }
    var title: String {
        switch self {
        case .option: return L("Right Option ⌥", "مفتاح Option الأيمن ⌥")
        case .command: return L("Right Command ⌘", "مفتاح Command الأيمن ⌘")
        case .control: return L("Right Control ⌃", "مفتاح Control الأيمن ⌃")
        }
    }
}

// MARK: - views

private let ink = Color(red: 0.055, green: 0.058, blue: 0.066)

/// The dark, slightly see-through surface of the capsule and the cards: blur, tint, edge and shadow, all plain layers.
/// With "Reduce transparency" on, macOS makes the blur solid by itself.
private final class BackdropView: NSView {
    private let shade = CALayer(), tint = CALayer(), blur = NSVisualEffectView(), front = NSView()
    var radius: CGFloat = 0 {
        didSet {
            guard radius != oldValue else { return }
            let r = radius
            let mask = NSImage(size: NSSize(width: 2 * r + 1, height: 2 * r + 1), flipped: false) { NSColor.black.setFill(); NSBezierPath(roundedRect: $0, xRadius: r, yRadius: r).fill(); return true }
            mask.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r); mask.resizingMode = .stretch
            blur.maskImage = mask; tint.cornerRadius = r; needsLayout = true
        }
    }
    var edge = NSColor.white { didSet { tint.borderColor = edge.cgColor } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; front.wantsLayer = true
        shade.shadowColor = NSColor.black.cgColor; shade.shadowOpacity = 0.32; shade.shadowRadius = 10; shade.shadowOffset = CGSize(width: 0, height: -5)
        layer?.addSublayer(shade)
        blur.material = .hudWindow; blur.blendingMode = .behindWindow; blur.state = .active
        tint.backgroundColor = NSColor(srgbRed: 0.055, green: 0.058, blue: 0.066, alpha: 0.80).cgColor; tint.borderWidth = 1
        addSubview(blur); addSubview(front); front.layer?.addSublayer(tint)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }               // clicks and drags belong to SwiftUI
    override func layout() {
        super.layout()
        blur.frame = bounds; front.frame = bounds
        CATransaction.begin(); CATransaction.setDisableActions(true)
        tint.frame = bounds; shade.frame = bounds
        shade.shadowPath = bounds.width > 2 * radius && bounds.height >= 2 * radius ? CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil) : nil
        CATransaction.commit()
    }
}
private struct Backdrop: NSViewRepresentable {
    var radius: CGFloat, edge: NSColor
    func makeNSView(context: Context) -> BackdropView { let v = BackdropView(); v.radius = radius; v.edge = edge; return v }
    func updateNSView(_ v: BackdropView, context: Context) { v.radius = radius; v.edge = edge }
}

private extension View {
    func surface(_ radius: CGFloat, edge: NSColor = NSColor(white: 1, alpha: 0.14)) -> some View { background(Backdrop(radius: radius, edge: edge)) }
    func direction(of text: String) -> some View { environment(\.layoutDirection, UIModel.isArabic(text) ? .rightToLeft : .leftToRight) }
}

/// A round button of the panel, with a visible answer to the pointer.
private struct RoundButton: ButtonStyle {
    var fill = Color.clear, ink = Color.white
    @State private var over = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.foregroundStyle(ink)
            .frame(width: 30, height: 30)
            .background(Circle().fill(fill).overlay(Circle().fill(.white.opacity(over ? 0.14 : 0))))
            .contentShape(Circle())
            .scaleEffect(c.isPressed ? 0.9 : 1)
            .onHover { over = $0 }
            .animation(.easeOut(duration: 0.12), value: over)
    }
}

private struct WideButton: ButtonStyle {
    var primary = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(primary ? ink : .white)
            .padding(.horizontal, 16).frame(height: 32)
            .background(Capsule().fill(primary ? Color.white : Color.white.opacity(0.13)))
            .contentShape(Capsule())
            .opacity(c.isPressed ? 0.75 : 1)
    }
}

struct PanelView: View {
    @ObservedObject var m: UIModel
    @FocusState private var fieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    static let pillHeight: CGFloat = 44, above: CGFloat = 8, below: CGFloat = 26      // the free edge is room for the shadow
    private let cardWidth: CGFloat = 460

    var body: some View {
        VStack(spacing: 8) {
            if m.opensUp { below; pill } else { pill; below }
        }
        .fixedSize()
        .padding(.top, Self.above).padding(.bottom, Self.below).padding(.horizontal, 24)
        // drag anywhere on the panel (not on its buttons) to move it; the window follows the real mouse position
        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { _ in m.onDrag?(true) }
            .onEnded { _ in m.onDrag?(false) })
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: m.opensUp ? .bottom : .top)
        .environment(\.layoutDirection, m.lang == .ar ? .rightToLeft : .leftToRight)
        .animation(motion, value: m.message)
        .animation(motion, value: m.typing)
        .animation(motion, value: m.approval != nil)
        .animation(motion, value: m.stage)
        .animation(motion, value: m.hover)
        .animation(motion, value: m.status)
    }
    private var motion: Animation { still ? .easeOut(duration: 0.15) : .spring(response: 0.34, dampingFraction: 0.86) }
    private var arrive: AnyTransition { still ? .opacity : .scale(scale: 0.96, anchor: m.opensUp ? .bottom : .top).combined(with: .opacity) }

    /// What hangs under the capsule: one thing at a time.
    @ViewBuilder private var below: some View {
        if m.typing { field.transition(arrive) }
        if let a = m.approval { approvalCard(a).transition(arrive) }
        else if let msg = m.message, m.notice == nil { card(msg).id(msg.id).transition(arrive) }
        else if !m.heard.isEmpty && [.hearing, .working].contains(m.phase) { heardLine.transition(arrive) }
    }

    // MARK: the capsule

    private var pill: some View {
        HStack(spacing: 4) {
            StageMark(stage: m.stage, level: m.level).opacity(m.stage == .idle ? 0.8 : 1)
                .environment(\.layoutDirection, .leftToRight)
                .padding(.trailing, 6)
            caption.padding(.trailing, 8)
            if m.hover || m.mode == .full { modeMenu.transition(.opacity) }
            if m.hover {
                browserMenu.transition(.opacity)
                button("gearshape", L("Settings", "الإعدادات")) { m.onSettings?() }.transition(.opacity)
            }
            button("keyboard", L("Type a command", "اكتب أمراً"), on: m.typing) { m.typing.toggle(); m.onTypingChanged?(m.typing) }
            if m.phase == .working || m.phase == .approval {
                Button { m.onStop?() } label: { Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold)) }
                    .buttonStyle(RoundButton(fill: .white.opacity(0.16)))
                    .help(L("Stop the task", "أوقف المهمة")).accessibilityLabel(L("Stop the task", "أوقف المهمة"))
                    .transition(.scale.combined(with: .opacity))
            } else {
                Button { m.onMic?() } label: { Image(systemName: m.micOn ? "mic.fill" : "mic").font(.system(size: 13, weight: .semibold)).id(m.micOn).transaction { $0.animation = nil } }     // a symbol that changes shape needs Metal, which a Mac in the cloud lacks
                    .buttonStyle(RoundButton(fill: m.micOn ? .white : .white.opacity(0.12), ink: m.micOn ? ink : .white))
                    .help(micHelp).accessibilityLabel(micHelp)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.leading, 13).padding(.trailing, 7).frame(height: Self.pillHeight)
        .surface(Self.pillHeight / 2, edge: m.stage == .approval ? Stage.approval.tint.withAlphaComponent(0.6) : NSColor(white: 1, alpha: 0.14))
    }
    private var micHelp: String { (m.micOn ? L("Stop listening", "أوقف الاستماع") : L("Start listening", "ابدأ الاستماع")) + "  \(m.hotkey.sign)" }

    private var caption: some View {
        Group {
            if m.stage == .idle && m.notice == nil {
                HStack(spacing: 6) {
                    Text(m.hotkey.sign).font(.system(size: 12, weight: .bold))
                        .frame(width: 21, height: 21).background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.13)))
                    Text(L("to talk", "للتحدث"))
                }
                .foregroundStyle(.white.opacity(0.72))
                .help(L("Tap the \(m.hotkey.title) key on its own", "اضغط \(m.hotkey.title) وحده"))
            } else {
                Text(line).foregroundStyle(Color(nsColor: [.approval, .failed].contains(m.stage) ? m.stage.tint : .white).opacity(0.94))
                    .id(line).transition(.opacity)
            }
        }
        .font(.system(size: 13.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
        .frame(maxWidth: 250).fixedSize(horizontal: line.count < 34, vertical: false)
        .direction(of: line)
    }
    private var line: String {
        if let n = m.notice { return n }
        return m.stage == .acting && !m.status.isEmpty ? UIModel.rtl(m.status) : m.stage.title
    }

    private func button(_ symbol: String, _ help: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 13.5, weight: .medium)) }
            .buttonStyle(RoundButton(fill: .white.opacity(on ? 0.2 : 0), ink: .white.opacity(0.88))).help(help).accessibilityLabel(help)
    }

    private var modeMenu: some View {
        Menu {
            Section(L("Safety mode", "وضع الأمان")) {
                ForEach(SafetyMode.allCases, id: \.rawValue) { mode in
                    choice(mode == m.mode, "\(mode.title): \(mode.detail)", Image(systemName: mode.symbol)) { m.mode = mode; SafetyMode.current = mode }
                }
            }
            Section(L("Engine", "المحرك")) {
                ForEach(Engine.allCases, id: \.rawValue) { e in
                    choice(e == m.engine, "\(e.title): \(e.detail)", Image(systemName: e.symbol)) { m.onEngine?(e) }
                }
            }
        } label: {
            Image(systemName: m.mode.symbol).font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(m.mode == .full ? Color(nsColor: Stage.failed.tint) : .white.opacity(0.88))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width: 30, height: 30)
        .help(L("Safety mode: ", "وضع الأمان: ") + m.mode.title)
    }
    /// The browser websites open in: its own icon, so one look tells which one it is.
    private var browserMenu: some View {
        Menu {
            Section(L("Open websites in", "افتح المواقع في")) {
                ForEach(Browser.installed, id: \.id) { b in
                    choice(b == m.browser, b.name, Image(nsImage: b.icon)) { m.browser = b; Browser.choose(b) }
                }
            }
        } label: {
            if let b = m.browser { Image(nsImage: b.icon) } else { Image(systemName: "globe").foregroundStyle(.white.opacity(0.88)) }
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width: 30, height: 30)
        .help(L("Websites open in ", "تُفتح المواقع في ") + (m.browser?.name ?? "-"))
    }
    /// An entry of a menu that has a tick when it is the chosen one.
    private func choice(_ on: Bool, _ title: String, _ icon: Image, _ choose: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding(get: { on }, set: { _ in choose() })) { Label { Text(title) } icon: { icon } }
    }

    // MARK: under the capsule

    private var field: some View {
        HStack(spacing: 10) {
            TextField("", text: $m.typed)
                .textFieldStyle(.plain)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
                .focused($fieldFocused)
                .background(alignment: .leading) {      // a prompt of its own: macOS draws the usual one too dark to read here
                    if m.typed.isEmpty { Text(L("What do you need?", "ماذا تريد؟")).font(.system(size: 18, weight: .medium)).foregroundStyle(.white.opacity(0.55)) }
                }
                .accessibilityLabel(L("What do you need?", "ماذا تريد؟"))
                .onSubmit(submit)
                .onExitCommand { m.typing = false; m.onTypingChanged?(false) }
            Button(action: submit) { Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)) }
                .buttonStyle(RoundButton(fill: empty ? .white.opacity(0.12) : .white, ink: empty ? .white.opacity(0.5) : ink))
                .disabled(empty).help(L("Send", "أرسل")).accessibilityLabel(L("Send", "أرسل"))
        }
        .padding(.leading, 18).padding(.trailing, 10).frame(width: cardWidth, height: 50)
        .surface(18)
        .onAppear { DispatchQueue.main.async { fieldFocused = true } }
    }
    private var empty: Bool { m.typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private func submit() {
        let t = m.typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        m.typed = ""; m.typing = false; m.onTypingChanged?(false)
        m.onSubmitText?(t)
    }

    /// What was heard, and what it was taken to mean, before it acts: a wrong reading can be stopped.
    private var heardLine: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(UIModel.rtl(m.heard))
                .font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.92))
                .lineLimit(3).multilineTextAlignment(.leading)
            if !m.understood.isEmpty && m.phase == .working {
                Text(m.understood)
                    .font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.62))
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .direction(of: m.understood)
            }
        }
        .fixedSize(horizontal: m.heard.count < 44 && m.understood.count < 56, vertical: true)
        .frame(maxWidth: cardWidth - 36)
        .padding(.horizontal, 18).padding(.vertical, 11)
        .surface(18)
        .direction(of: m.heard)
    }

    private func card(_ msg: UIModel.Message) -> some View {
        let size = m.textSize.points(for: msg.text)
        let text = Text(msg.text).font(.system(size: size, weight: msg.text.count <= 70 ? .semibold : .regular)).foregroundStyle(.white)
            .lineSpacing(size * 0.28).multilineTextAlignment(.leading)
            .frame(width: cardWidth - 40, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        let long = msg.text.count > 700 || msg.text.filter { $0 == "\n" }.count > 12
        return VStack(alignment: .leading, spacing: 14) {
            if long { ScrollView { text }.frame(height: 340) } else { text }
            HStack(spacing: 8) {
                if msg.kind == .question {
                    if !m.micOn { Button(L("Answer by voice", "أجب بصوتك")) { m.onMic?() }.buttonStyle(WideButton(primary: true)) }
                    if !m.typing { Button(L("Type", "اكتب")) { m.typing = true; m.onTypingChanged?(true) }.buttonStyle(WideButton()) }
                } else if let f = msg.fix {
                    Button(f.title) { m.message = nil; m.onFix?(f) }.buttonStyle(WideButton(primary: true))
                }
                Spacer(minLength: 0)
                if msg.kind == .answer { CopyButton(text: msg.text) }
                button("xmark", L("Close", "إغلاق")) { m.message = nil }
            }
            .environment(\.layoutDirection, m.lang == .ar ? .rightToLeft : .leftToRight)
        }
        .padding(.leading, 20).padding(.trailing, 20).padding(.top, 17).padding(.bottom, msg.kind == .question || msg.fix != nil ? 16 : 10)
        .surface(22)
        .direction(of: msg.text)
    }

    private func approvalCard(_ a: UIModel.Approval) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(UIModel.rtl(a.title)).font(.system(size: 19, weight: .semibold)).foregroundStyle(.white)
                .lineLimit(3).lineSpacing(4).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Text(UIModel.rtl(a.detail)).font(.system(size: 13)).foregroundStyle(.white.opacity(0.66))
            HStack(spacing: 8) {
                Button(L("Allow", "موافق")) { a.decide(true) }.buttonStyle(WideButton(primary: true))
                Button(L("Don’t do it", "لا تنفّذ")) { a.decide(false) }.buttonStyle(WideButton()).keyboardShortcut(.cancelAction)
            }
            .padding(.top, 12)
        }
        .frame(width: cardWidth - 40, alignment: .leading)
        .padding(20)
        .surface(22, edge: Stage.approval.tint.withAlphaComponent(0.6))
    }
}

extension UIModel.Fix {
    var title: String {
        switch self {
        case .accessibility: return L("Open Accessibility settings", "افتح إعدادات Accessibility")
        case .microphone: return L("Open Microphone settings", "افتح إعدادات الميكروفون")
        case .screen: return L("Open Screen Recording settings", "افتح إعدادات Screen Recording")
        case .key: return L("Add a key", "أضف المفتاح")
        }
    }
}

private struct CopyButton: View {
    let text: String
    @State private var copied = false
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text.replacingOccurrences(of: "\u{200F}", with: ""), forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 13, weight: .medium)) }
        .buttonStyle(RoundButton(ink: .white.opacity(0.88)))
        .help(L("Copy", "نسخ")).accessibilityLabel(copied ? L("Copied", "تم النسخ") : L("Copy", "نسخ"))
    }
}

// MARK: - window

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Tells when the pointer comes and goes, also while another app is in front.
final class PanelHost: NSHostingView<PanelView> {
    var onHover: ((Bool) -> Void)?
    private var area: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: watcher, userInfo: nil)
        addTrackingArea(a); area = a
    }
    private lazy var watcher = Watcher(self)      // kept here: a tracking area doesn't keep its owner
    /// Its own object, so that the events SwiftUI tracks for itself don't get mixed up with this.
    private final class Watcher: NSObject {
        weak var host: PanelHost?
        init(_ h: PanelHost) { host = h }
        @objc(mouseEntered:) func mouseEntered(with e: NSEvent) { host?.onHover?(true) }
        @objc(mouseExited:) func mouseExited(with e: NSEvent) { host?.onHover?(false) }
    }
}

/// A floating, non-activating panel at the top centre of the main screen that resizes to its content.
final class PanelController: NSObject, NSWindowDelegate {
    let panel: KeyPanel
    let host: PanelHost
    private let model: UIModel
    private var menuOpen = false
    private var inside = false
    private var observer: Any?
    private var layingOut = false
    private var layoutQueued = false
    /// Where the user dragged the panel (top-centre point); nil = default top centre.
    private var anchor: CGPoint? {
        get { (UserDefaults.standard.array(forKey: "panelAnchor") as? [Double]).map { CGPoint(x: $0[0], y: $0[1]) } }
        set { if let p = newValue { UserDefaults.standard.set([p.x, p.y], forKey: "panelAnchor") } else { UserDefaults.standard.removeObject(forKey: "panelAnchor") } }
    }

    init(model: UIModel) {
        self.model = model
        host = PanelHost(rootView: PanelView(m: model))
        host.sizingOptions = [.intrinsicContentSize]     // what the content needs; the window's size is set here (fit), not by SwiftUI
        panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 60),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 60))      // between the two, or the content would push the window around
        host.frame = holder.bounds; host.autoresizingMask = [.width, .height]
        holder.addSubview(host)
        panel.contentView = holder
        panel.appearance = NSAppearance(named: .darkAqua)          // it is always dark: on a light Mac its menu buttons would be black on black
        super.init()
        model.onDrag = { [weak self] dragging in self?.drag(dragging) }
        panel.delegate = self
        observer = model.objectWillChange.sink { [weak self] _ in      // coalesce: one layout per burst of changes
            guard let self, !self.layoutQueued else { return }
            self.layoutQueued = true
            DispatchQueue.main.async { self.layoutQueued = false; self.layout() }
        }
        host.onHover = { [weak self] on in self?.inside = on; self?.hover() }
        for (name, open) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.menuOpen = open; self?.hover() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.layout() }
        layout()
        if !(model.hideIdle && model.resting) { panel.orderFrontRegardless() }
    }

    /// The extra buttons come at once and leave a moment later, but not from under an open menu.
    private func hover() {
        if inside { if !model.hover { model.hover = true }; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, !self.inside, !self.menuOpen, self.model.hover else { return }
            self.model.hover = false
        }
    }

    /// Sizes the window to its content. It grows at once and shrinks only after the content has finished moving.
    func layout() {
        if model.hideIdle && model.resting { settle?.cancel(); fit(false); panel.orderOut(nil); return }
        fit(true)
        if !panel.isVisible { panel.orderFrontRegardless() }
        settle?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.fit(false) }
        settle = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }
    private var settle: DispatchWorkItem?

    private func fit(_ growing: Bool) {
        guard dragStart == nil, let main = NSScreen.screens.first else { return }
        var size = host.intrinsicContentSize
        if growing { size.width = max(size.width, panel.frame.width); size.height = max(size.height, panel.frame.height) }
        let kept = anchor.flatMap { a in NSScreen.screens.first { $0.frame.insetBy(dx: -2, dy: -2).contains(a) }.map { (a, $0) } }
        let (top, screen) = kept ?? (CGPoint(x: main.frame.midX, y: main.visibleFrame.maxY), main)
        let area = screen.visibleFrame
        let up = kept != nil && top.y < area.midY
        if model.opensUp != up { model.opensUp = up }
        var f = NSRect(x: round(top.x - size.width / 2), y: round(up ? top.y - Self.pill : top.y - size.height), width: size.width, height: size.height)
        // whatever opens stays on the screen; the free edge around it may hang over
        f.origin.x = max(area.minX - 20, min(f.minX, area.maxX + 20 - f.width))
        if panel.frame != f { layingOut = true; panel.setFrame(f, display: true); layingOut = false }
    }
    /// The height of the window when there is only the capsule in it.
    private static let pill = PanelView.above + PanelView.pillHeight + PanelView.below

    func windowDidMove(_ n: Notification) {
        guard !layingOut else { return }
        anchor = CGPoint(x: panel.frame.midX, y: model.opensUp ? panel.frame.minY + Self.pill : panel.frame.maxY)    // the user dragged it: remember
    }

    func resetPosition() { anchor = nil; layout() }

    private var dragStart: (mouse: CGPoint, origin: CGPoint)?
    private func drag(_ dragging: Bool) {
        guard dragging else { dragStart = nil; layout(); return }
        let mouse = NSEvent.mouseLocation
        guard let st = dragStart else { dragStart = (mouse, panel.frame.origin); return }
        let o = CGPoint(x: st.origin.x + mouse.x - st.mouse.x, y: st.origin.y + mouse.y - st.mouse.y)
        panel.setFrameOrigin(o)                     // windowDidMove saves the new anchor
    }

    /// The panel takes the keyboard only while the text field is open. Giving it back must really release key
    /// status, or Mousify's own keystrokes (cmd+v, return…) would land in the panel instead of the target app.
    func focusForTyping(_ on: Bool) {
        if on { panel.makeKey(); return }
        guard panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        NSWorkspace.shared.frontmostApplication.flatMap { $0 == NSRunningApplication.current ? nil : $0 }?.activate()
    }
}

import Combine
