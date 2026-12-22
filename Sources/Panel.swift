import AppKit
import SwiftUI

/// Everything the panel shows. Mutated on the main thread only.
final class UIModel: ObservableObject {
    enum Phase { case idle, connecting, listening, hearing, working, approval }
    enum Kind { case answer, question, error, info }
    struct Message: Equatable { let kind: Kind; let text: String; let id = UUID() }
    struct Approval { let title: String; let detail: String; let decide: (Bool) -> Void }

    @Published var phase: Phase = .idle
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
    @Published var approval: Approval?

    var onMic: (() -> Void)?
    var onStop: (() -> Void)?
    var onSubmitText: ((String) -> Void)?
    var onTypingChanged: ((Bool) -> Void)?

    var micOn: Bool { [.connecting, .listening, .hearing].contains(phase) || (phase == .working && listeningFlag) }
    var listeningFlag = false

    private var hideWork: DispatchWorkItem?
    /// Arabic text whose line starts with a bullet or an English word would otherwise lay out left-to-right.
    static func isArabic(_ s: String) -> Bool { s.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) }
    static func rtl(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) else { return s }
        return s.split(separator: "\n", omittingEmptySubsequences: false).map { "\u{200F}" + $0 }.joined(separator: "\n")
    }

    func show(_ kind: Kind, _ text: String, seconds: Double? = nil) {
        message = Message(kind: kind, text: UIModel.rtl(text))
        hideWork?.cancel()
        let s = seconds ?? max(8, Double(text.count) * 0.11)
        if kind != .question {
            let w = DispatchWorkItem { [weak self] in self?.message = nil }
            hideWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
        }
    }
}

// MARK: - views

private let ink = Color(red: 0.04, green: 0.04, blue: 0.045)

struct PanelView: View {
    @ObservedObject var m: UIModel
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            pill
            if m.typing { field.transition(.move(edge: .top).combined(with: .opacity)) }
            if let a = m.approval { approvalCard(a).transition(.scale(scale: 0.96).combined(with: .opacity)) }
            else if let msg = m.message { card(msg).environment(\.layoutDirection, UIModel.isArabic(msg.text) ? .rightToLeft : .leftToRight).transition(.scale(scale: 0.96).combined(with: .opacity)) }
            else if !m.heard.isEmpty && [.hearing, .working].contains(m.phase) { heardLine.environment(\.layoutDirection, UIModel.isArabic(m.heard) ? .rightToLeft : .leftToRight) }
        }
        .padding(.top, 6).padding(.bottom, 18).padding(.horizontal, 18)   // room for shadows
        // drag anywhere on the panel (not on its buttons) to move it; the window follows the real mouse position
        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { _ in m.onDrag?(true) }
            .onEnded { _ in m.onDrag?(false) })
        .environment(\.layoutDirection, m.lang == .ar ? .rightToLeft : .leftToRight)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: m.message)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: m.typing)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: m.approval != nil)
        .animation(.easeOut(duration: 0.2), value: m.phase)
    }

    // The always-there capsule.
    private var pill: some View {
        HStack(spacing: 12) {
            modeMenu
            browserMenu
            center.frame(minWidth: 150, alignment: .center)
            iconButton(m.typing ? "keyboard.fill" : "keyboard", help: L("Type a command", "اكتب أمر")) {
                m.typing.toggle(); m.onTypingChanged?(m.typing)
            }
            micButton
            if m.phase == .working || m.phase == .approval {
                iconButton("stop.fill", help: L("Stop the task", "وقّف المهمة")) { m.onStop?() }
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 14).frame(height: 40)
        .background(Capsule().fill(ink.opacity(0.94)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.13), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }

    @ViewBuilder private var center: some View {
        switch m.phase {
        case .idle:
            HStack(spacing: 5) {
                Text(L("Tap right", "اكبس")).font(.system(size: 13, weight: .medium))
                Image(systemName: "option").font(.system(size: 12, weight: .bold))
                Text(L("to talk", "اليمين لتحكي")).font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.55)).lineLimit(1)
        case .connecting:
            Dots().frame(width: 40)
        case .listening, .hearing:
            HStack(spacing: 8) {
                Wave(level: m.level, active: m.phase == .hearing)
                Text(m.phase == .hearing ? L("Listening…", "عم اسمعك") : L("Say what you need", "قول شو بدك")).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
            }
        case .working:
            HStack(spacing: 8) {
                Dots()
                Text(m.status.isEmpty ? L("Working", "عم اشتغل") : m.status).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85)).lineLimit(1).frame(maxWidth: 260)
            }
        case .approval:
            Text(L("Needs your OK", "بدي موافقتك")).font(.system(size: 13, weight: .bold)).foregroundStyle(Color(red: 1, green: 0.78, blue: 0.35))
        }
    }

    private var modeMenu: some View {
        Menu {
            Section(L("Safety mode", "وضع الأمان")) {
                ForEach(SafetyMode.allCases, id: \.rawValue) { mode in
                    choice(mode == m.mode, "\(mode.title) — \(mode.detail)", Image(systemName: mode.symbol)) { m.mode = mode; SafetyMode.current = mode }
                }
            }
            Section(L("Engine", "المحرك")) {
                ForEach(Engine.allCases, id: \.rawValue) { e in
                    choice(e == m.engine, "\(e.title) — \(e.detail)", Image(systemName: e.symbol)) { m.onEngine?(e) }
                }
            }
            Section(L("Pictures", "الصور")) {
                choice(m.pictures, "\(Look.title) — \(Look.detail)", Image(systemName: "eye")) { m.onPictures?(!m.pictures) }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: m.mode.symbol).font(.system(size: 13, weight: .semibold))
                Text(m.mode.title).font(.system(size: 12, weight: .semibold))
                if m.engine != .live { Image(systemName: m.engine.symbol).font(.system(size: 11, weight: .semibold)) }
            }
            .foregroundStyle(modeColor)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(L("Safety mode, engine and pictures", "وضع الأمان والمحرك والصور"))
    }
    /// The browser websites open in: its own icon, so one look tells which one it is.
    private var browserMenu: some View {
        Menu {
            Section(L("Open websites in", "افتح المواقع بـ")) {
                ForEach(Browser.installed, id: \.id) { b in
                    choice(b == m.browser, b.name, Image(nsImage: b.icon)) { m.browser = b; Browser.choose(b) }
                }
            }
        } label: {
            if let b = m.browser { Image(nsImage: b.icon) } else { Image(systemName: "globe").foregroundStyle(.white.opacity(0.85)) }
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(L("Default browser: ", "المتصفح الافتراضي: ") + (m.browser?.name ?? "-"))
    }
    /// An entry of a menu that has a tick when it is the chosen one.
    private func choice(_ on: Bool, _ title: String, _ icon: Image, _ choose: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding(get: { on }, set: { _ in choose() })) { Label { Text(title) } icon: { icon } }
    }
    private var modeColor: Color {
        switch m.mode {
        case .careful: return Color(red: 0.55, green: 0.85, blue: 0.6)
        case .balanced: return .white.opacity(0.85)
        case .guarded: return Color(red: 1, green: 0.78, blue: 0.35)
        case .full: return Color(red: 1, green: 0.45, blue: 0.4)
        }
    }

    private var micButton: some View {
        Button { m.onMic?() } label: {
            ZStack {
                Circle().fill(m.micOn ? Color.white : Color.white.opacity(0.10)).frame(width: 28, height: 28)
                Image(systemName: m.micOn ? "mic.fill" : "mic").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(m.micOn ? ink : .white.opacity(0.9))
            }
        }
        .buttonStyle(.plain).help(m.micOn ? L("Stop listening", "وقّف السمع") : L("Start listening", "ابدأ السمع"))
    }

    private func iconButton(_ name: String, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }

    private var field: some View {
        TextField("", text: $m.typed, prompt: Text(L("Type what you need… then Enter", "اكتب شو بدك… وEnter")).foregroundColor(.white.opacity(0.4)))
            .textFieldStyle(.plain)
            .font(.system(size: 21, weight: .medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.leading)
            .focused($fieldFocused)
            .onSubmit {
                let t = m.typed.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                m.typed = ""; m.typing = false; m.onTypingChanged?(false)
                m.onSubmitText?(t)
            }
            .onExitCommand { m.typing = false; m.onTypingChanged?(false) }
            .padding(.horizontal, 18).frame(width: 540, height: 52)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ink.opacity(0.95)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
            .onAppear { DispatchQueue.main.async { fieldFocused = true } }
    }

    private var heardLine: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(UIModel.rtl(m.heard))
                .font(.system(size: 16, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                .lineLimit(2).multilineTextAlignment(.leading)
            if !m.understood.isEmpty && m.phase == .working {   // what it understood, before it acts: a wrong reading can be stopped
                Text("→ " + m.understood)
                    .font(.system(size: 12, weight: .regular)).foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8).frame(maxWidth: 540)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(ink.opacity(0.85)))
    }

    private func card(_ msg: UIModel.Message) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if msg.kind == .question || msg.kind == .error {
                Text(msg.kind == .question ? L("Question", "سؤال") : L("Didn't work", "ما زبط"))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(msg.kind == .question ? Color(red: 0.55, green: 0.8, blue: 1) : Color(red: 1, green: 0.5, blue: 0.45))
            }
            Text(msg.text)
                .font(.system(size: 25, weight: .medium))
                .foregroundStyle(.white)
                .lineSpacing(7)
                .multilineTextAlignment(.leading)
                .lineLimit(9)
                .minimumScaleFactor(0.55)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 22).padding(.vertical, 18)
        .frame(width: 560, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(ink.opacity(0.95)))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.13), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
        .contentShape(Rectangle())
        .onTapGesture { m.message = nil }
        .help(L("Click to close", "اكبس لتسكّر"))
    }

    private func approvalCard(_ a: UIModel.Approval) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(UIModel.rtl(a.title)).font(.system(size: 23, weight: .semibold)).foregroundStyle(.white)
                .lineLimit(3).minimumScaleFactor(0.7).fixedSize(horizontal: false, vertical: true)
            Text(a.detail).font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.6))
            HStack(spacing: 10) {
                Button { a.decide(true) } label: {
                    Text(L("Allow", "موافق")).font(.system(size: 17, weight: .bold)).foregroundStyle(ink)
                        .frame(width: 120, height: 40).background(Capsule().fill(.white))
                }.buttonStyle(.plain)
                Button { a.decide(false) } label: {
                    Text(L("No", "لا")).font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 90, height: 40).overlay(Capsule().strokeBorder(.white.opacity(0.4), lineWidth: 1.2))
                }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 560, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(ink.opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color(red: 1, green: 0.78, blue: 0.35).opacity(0.55), lineWidth: 1.2))
        .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
    }
}

/// Five bars that follow the mic level.
struct Wave: View {
    var level: Float
    var active: Bool
    private let weights: [CGFloat] = [0.45, 0.8, 1, 0.7, 0.4]
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<5, id: \.self) { i in
                    let wobble = CGFloat(sin(t * 7 + Double(i) * 1.3) * 0.5 + 0.5)
                    let l = CGFloat(min(1, level * 1.4))
                    let h = 4 + (active ? (l * 14 + wobble * 3) : wobble * 3) * weights[i]
                    Capsule().fill(.white).frame(width: 3, height: h)
                }
            }
            .frame(height: 20)
        }
    }
}

/// Three soft pulsing dots ("working").
struct Dots: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(.white)
                        .frame(width: 5, height: 5)
                        .opacity(0.3 + 0.7 * (sin(t * 5 - Double(i) * 0.7) * 0.5 + 0.5))
                }
            }
        }
    }
}

// MARK: - window

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// A floating, non-activating panel at the top centre of the main screen that resizes to its content.
final class PanelController: NSObject, NSWindowDelegate {
    let panel: KeyPanel
    let host: NSHostingView<PanelView>
    private var observer: Any?
    private var layingOut = false
    private var layoutQueued = false
    /// Where the user dragged the panel (top-centre point); nil = default top centre.
    private var anchor: CGPoint? {
        get { (UserDefaults.standard.array(forKey: "panelAnchor") as? [Double]).map { CGPoint(x: $0[0], y: $0[1]) } }
        set { if let p = newValue { UserDefaults.standard.set([p.x, p.y], forKey: "panelAnchor") } else { UserDefaults.standard.removeObject(forKey: "panelAnchor") } }
    }

    init(model: UIModel) {
        host = NSHostingView(rootView: PanelView(m: model))
        panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 60),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = host
        panel.appearance = NSAppearance(named: .darkAqua)          // it is always dark: on a light Mac its menu buttons would be black on black
        super.init()
        model.onDrag = { [weak self] dragging in self?.drag(dragging) }
        panel.delegate = self
        observer = model.objectWillChange.sink { [weak self] _ in      // coalesce: one layout per burst of changes
            guard let self, !self.layoutQueued else { return }
            self.layoutQueued = true
            DispatchQueue.main.async { self.layoutQueued = false; self.layout() }
        }
        layout()
        panel.orderFrontRegardless()
    }

    func layout() {
        let size = host.fittingSize
        guard let screen = NSScreen.screens.first else { return }
        var top = CGPoint(x: screen.frame.midX, y: screen.visibleFrame.maxY)
        if let a = anchor, NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -2, dy: -2).contains(a) }) { top = a }
        let f = NSRect(x: round(top.x - size.width / 2), y: round(top.y - size.height), width: size.width, height: size.height)
        if panel.frame != f { layingOut = true; panel.setFrame(f, display: true); layingOut = false }
    }

    func windowDidMove(_ n: Notification) {
        guard !layingOut else { return }
        anchor = CGPoint(x: panel.frame.midX, y: panel.frame.maxY)    // the user dragged it: remember
    }

    func resetPosition() { anchor = nil; layout() }

    private var dragStart: (mouse: CGPoint, origin: CGPoint)?
    private func drag(_ dragging: Bool) {
        guard dragging else { dragStart = nil; return }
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
