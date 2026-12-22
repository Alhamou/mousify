import AppKit
import ApplicationServices
import AVFoundation
import Combine
import ServiceManagement
import SwiftUI

/// What macOS and the engines need before Mousify can work, read fresh each time the window asks.
final class Setup: ObservableObject {
    @Published var accessibility = false
    @Published var screen = false
    @Published var microphone = AVAuthorizationStatus.notDetermined
    @Published var keys: [String: String] = [:]            // name of a key → where it was found
    static let gemini = "GEMINI_API_KEY", openAI = "OPENAI_API_KEY"

    init() { refresh() }
    func refresh() {
        let ax = AXIsProcessTrusted(), shot = CGPreflightScreenCaptureAccess(), mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if ax != accessibility { accessibility = ax }
        if shot != screen { screen = shot }
        if mic != microphone { microphone = mic }
        var found: [String: String] = [:]
        for name in [Setup.gemini, Setup.openAI] where Config.apiKey(name: name) != nil {
            found[name] = !(Config.env[name] ?? "").isEmpty ? L("From the environment", "من بيئة النظام")
                : Keychain.get(name) != nil ? L("In your Keychain", "في سلسلة المفاتيح") : L("From your shell profile", "من ملف إعدادات الطرفية")
        }
        if found != keys { keys = found }
    }
    /// The key the chosen engine needs.
    static var needed: String { Engine.current == .gpt ? openAI : gemini }
    var ready: Bool { accessibility && microphone == .authorized && keys[Setup.needed] != nil }

    static func open(_ pane: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane)!) }
    static func askAccessibility() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)     // puts Mousify on the list
        open("Privacy_Accessibility")
    }
    func askMicrophone() {
        if microphone == .notDetermined { Mic.requestPermission { [weak self] _ in self?.refresh() } } else { Setup.open("Privacy_Microphone") }
    }
    static func askScreen() { CGRequestScreenCaptureAccess(); open("Privacy_ScreenCapture") }

    /// Asks the provider whether it knows the key. Lists models only, so it costs nothing.
    static func check(_ key: String, for name: String, _ done: @escaping (Bool?) -> Void) {
        var r: URLRequest
        if name == openAI {
            r = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!); r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        } else {
            r = URLRequest(url: URL(string: Config.apiBase + "/v1beta/models?pageSize=1")!); r.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        r.timeoutInterval = 12
        URLSession.shared.dataTask(with: r) { _, answer, _ in
            let code = (answer as? HTTPURLResponse)?.statusCode
            DispatchQueue.main.async { done(code.flatMap { $0 == 200 ? true : [400, 401, 403].contains($0) ? false : nil }) }
        }.resume()
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case setup, general, widget, safety, engine, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .setup: return L("Setup", "التجهيز")
        case .general: return L("General", "عام")
        case .widget: return L("Widget", "الودجت")
        case .safety: return L("Safety", "الأمان")
        case .engine: return L("Engine", "المحرك")
        case .about: return L("About", "حول")
        }
    }
    var symbol: String {
        switch self {
        case .setup: return "checklist"
        case .general: return "gearshape"
        case .widget: return "capsule"
        case .safety: return "shield"
        case .engine: return "bolt"
        case .about: return "info.circle"
        }
    }
}

final class SettingsRoute: ObservableObject { @Published var page = SettingsPage.setup }

struct SettingsView: View {
    @ObservedObject var m: UIModel
    @ObservedObject var setup: Setup
    @ObservedObject var route: SettingsRoute
    var resetPosition: () -> Void = {}
    private let clock = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            Group {
                switch route.page {
                case .setup: SetupPage(m: m, setup: setup)
                case .general: GeneralPage(m: m)
                case .widget: WidgetPage(m: m, resetPosition: resetPosition)
                case .safety: SafetyPage(m: m)
                case .engine: EnginePage(m: m, setup: setup)
                case .about: AboutPage()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 720, height: 520)
        .environment(\.layoutDirection, m.lang == .ar ? .rightToLeft : .leftToRight)
        .onReceive(clock) { _ in setup.refresh() }        // a permission is granted in another window: show it without being asked
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsPage.allCases) { p in
                Button { route.page = p } label: {
                    HStack(spacing: 9) {
                        Image(systemName: p.symbol).font(.system(size: 13)).frame(width: 20)
                        Text(p.title)
                        Spacer(minLength: 0)
                        if p == .setup && !setup.ready { Circle().fill(.orange).frame(width: 7, height: 7).accessibilityLabel(L("Not finished", "لم يكتمل")) }
                    }
                    .padding(.horizontal, 9).frame(height: 30)
                    .foregroundStyle(route.page == p ? Color.white : Color.primary)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(route.page == p ? Color.accentColor : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(route.page == p ? .isSelected : [])
            }
            Spacer()
        }
        .padding(10).frame(width: 176)
    }
}

// MARK: - pages

private struct Page<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View { Form { content }.formStyle(.grouped).scrollContentBackground(.hidden) }
}

/// What a group of settings means, under it.
private struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading) }
}

/// A line of the setup: what it is for, and either a tick or the button that gets it done.
private struct Need: View {
    let symbol: String, title: String, why: String, done: Bool, button: String
    var optional = false
    let act: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(why).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if done { Image(systemName: "checkmark.circle.fill").font(.system(size: 17)).foregroundStyle(.green).accessibilityLabel(L("Done", "تم")) }
            else if optional { Button(button, action: act) }
            else { Button(button, action: act).buttonStyle(.borderedProminent) }
        }
        .padding(.vertical, 3)
    }
}

private struct SetupPage: View {
    @ObservedObject var m: UIModel
    @ObservedObject var setup: Setup
    var body: some View {
        Page {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(setup.ready ? L("Mousify is ready", "Mousify جاهز") : L("A few steps before the first command", "خطوات قليلة قبل أول أمر")).font(.title3.weight(.semibold))
                        Text(setup.ready ? L("Tap \(m.hotkey.title) and say what you need.", "اضغط \(m.hotkey.title) وقل ما تريد.")
                                         : L("You do this once. Each line gets its tick by itself.", "تقوم بها مرة واحدة، وتظهر علامة الإتمام تلقائياً."))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section(L("Needed", "مطلوب")) {
                Need(symbol: "accessibility", title: L("Accessibility", "إمكانية الوصول (Accessibility)"),
                     why: L("To read what is on the screen, click and type.", "لقراءة ما على الشاشة والضغط والكتابة."),
                     done: setup.accessibility, button: L("Allow", "السماح")) { Setup.askAccessibility() }
                Need(symbol: "mic", title: L("Microphone", "الميكروفون"),
                     why: L("To hear you, only while listening is on.", "لسماعك، فقط أثناء تشغيل الاستماع."),
                     done: setup.microphone == .authorized, button: L("Allow", "السماح")) { setup.askMicrophone() }
                KeyRow(name: Setup.needed, setup: setup)
            }
            Section(L("Optional", "اختياري")) {
                Need(symbol: "camera.viewfinder", title: L("Screen Recording", "تسجيل الشاشة (Screen Recording)"),
                     why: L("For screenshots you ask for, and for letting the model see pictures. Open Mousify again afterwards.",
                            "للقطات الشاشة التي تطلبها، ولكي يرى النموذج الصور. أعد فتح Mousify بعدها."),
                     done: setup.screen, button: L("Allow", "السماح"), optional: true) { Setup.askScreen() }
            }
        }
    }
}

/// Enter, check and store an API key.
private struct KeyRow: View {
    let name: String
    @ObservedObject var setup: Setup
    @State private var text = ""
    @State private var editing = false
    @State private var checking = false
    @State private var problem = ""
    private var gemini: Bool { name == Setup.gemini }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Image(systemName: "key").font(.system(size: 16)).foregroundStyle(.secondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(gemini ? L("Gemini key", "مفتاح Gemini") : L("OpenAI key", "مفتاح OpenAI"))
                    Text(setup.keys[name] ?? L("Your own key, so you pay the provider directly.", "مفتاحك الخاص، والدفع مباشرة إلى المزوّد."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if setup.keys[name] != nil && !editing {
                    Button(L("Change", "تغيير")) { editing = true }
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 17)).foregroundStyle(.green).accessibilityLabel(L("Done", "تم"))
                } else {
                    Link(L("Get a key", "احصل على مفتاح"), destination: URL(string: gemini ? "https://aistudio.google.com/apikey" : "https://platform.openai.com/api-keys")!)
                }
            }
            if setup.keys[name] == nil || editing {
                HStack(spacing: 8) {
                    SecureField("", text: $text, prompt: Text(L("Paste the key here", "ألصق المفتاح هنا"))).textFieldStyle(.roundedBorder).labelsHidden().onSubmit(save)
                    if editing { Button(L("Cancel", "إلغاء")) { editing = false; text = ""; problem = "" } }
                    Button(checking ? L("Checking…", "جارٍ التحقق…") : L("Save", "حفظ"), action: save).disabled(checking || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.leading, 36)
                if !problem.isEmpty { Text(problem).font(.callout).foregroundStyle(.red).padding(.leading, 36).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .padding(.vertical, 3)
    }

    private func save() {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !checking else { return }
        checking = true; problem = ""
        Setup.check(key, for: name) { ok in
            checking = false
            if ok == false { problem = L("The provider doesn’t accept this key. Copy it again in full.", "المزوّد لا يقبل هذا المفتاح. انسخه كاملاً من جديد."); return }
            guard Keychain.set(name, key) else { problem = L("The Keychain didn’t take it. Unlock your Keychain and save again.", "لم تقبله سلسلة المفاتيح. افتح قفلها واحفظ مجدداً."); return }
            text = ""; editing = false
            setup.refresh()
        }
    }
}

private struct GeneralPage: View {
    @ObservedObject var m: UIModel
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    @State private var problem = ""
    var body: some View {
        Page {
            Section {
                Picker(L("Language", "اللغة"), selection: Binding(get: { m.lang }, set: { Lang.current = $0; m.lang = $0 })) {
                    ForEach(Lang.allCases, id: \.rawValue) { Text($0.title).tag($0) }
                }
            } footer: {
                Note(L("The language of this window and the widget. You can speak Arabic, standard or dialect, or English at any time.",
                       "لغة هذه النافذة والودجت. يمكنك التحدث بالعربية، فصحى أو لهجة، أو بالإنجليزية في أي وقت."))
            }
            Section {
                Picker(L("Key to talk", "مفتاح التحدث"), selection: Binding(get: { m.hotkey }, set: { HotKey.current = $0; m.hotkey = $0 })) {
                    ForEach(HotKey.allCases, id: \.rawValue) { Text($0.title).tag($0) }
                }
            } footer: {
                Note(L("Tap it on its own to start, and again to stop. While a task runs, it stops the task.",
                       "اضغطه وحده للبدء، ومرة أخرى للإيقاف. وأثناء تنفيذ مهمة فإنه يوقفها."))
            }
            Section {
                Picker(L("Open websites in", "فتح المواقع في"), selection: Binding(get: { m.browser?.id ?? "" }, set: { id in
                    if let b = Browser.installed.first(where: { $0.id == id }) { Browser.choose(b); m.browser = b }
                })) { ForEach(Browser.installed, id: \.id) { Text($0.name).tag($0.id) } }
                Toggle(L("Open Mousify at login", "فتح Mousify عند تسجيل الدخول"), isOn: Binding(get: { atLogin }, set: { on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; problem = "" }
                    catch { problem = L("macOS didn’t allow it. Move Mousify to Applications and try again.", "لم يسمح النظام بذلك. انقل Mousify إلى مجلد التطبيقات وحاول مجدداً.") }
                    atLogin = SMAppService.mainApp.status == .enabled
                }))
                if !problem.isEmpty { Text(problem).font(.callout).foregroundStyle(.red) }
            }
        }
    }
}

private struct WidgetPage: View {
    @ObservedObject var m: UIModel
    var resetPosition: () -> Void
    @State private var shown = Stage.hearing
    private let stages: [Stage] = [.idle, .listening, .hearing, .thinking, .acting, .approval, .reply, .done, .failed]
    var body: some View {
        Page {
            Section(L("What the mark tells you", "ماذا تعني العلامة")) {
                VStack(spacing: 0) {
                    VStack(spacing: 12) {
                        StageMark(stage: shown, level: shown == .hearing ? 0.45 : 0, scale: 2.6).frame(width: 70, height: 70)
                            .environment(\.layoutDirection, .leftToRight)
                        VStack(spacing: 3) {
                            Text(shown.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                            Text(shown.detail).font(.callout).foregroundStyle(.white.opacity(0.68)).multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity).frame(height: 158)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(red: 0.07, green: 0.074, blue: 0.084)))
                    HStack(spacing: 4) {
                        ForEach(stages, id: \.rawValue) { s in
                            Button { shown = s } label: {
                                Circle().fill(s == shown ? Color.accentColor : Color.primary.opacity(0.2)).frame(width: 8, height: 8)
                                    .frame(width: 24, height: 24).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help(s.title).accessibilityLabel(s.title)
                        }
                    }
                    .padding(.top, 6)
                }
            }
            Section {
                Picker(L("Show the widget", "إظهار الودجت"), selection: Binding(get: { m.hideIdle }, set: { UserDefaults.standard.set($0, forKey: "hideIdle"); m.hideIdle = $0 })) {
                    Text(L("Always", "دائماً")).tag(false)
                    Text(L("Only while in use", "أثناء الاستخدام فقط")).tag(true)
                }
                Picker(L("Text size of answers", "حجم نص الإجابات"), selection: Binding(get: { m.textSize }, set: { TextSize.current = $0; m.textSize = $0 })) {
                    ForEach(TextSize.allCases, id: \.rawValue) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent(L("Position", "الموضع")) { Button(L("Back to the top centre", "إعادته إلى أعلى الوسط"), action: resetPosition) }
            } footer: {
                Note(L("Drag the widget anywhere. Low on the screen, messages open above it.", "اسحب الودجت إلى أي مكان. في أسفل الشاشة تظهر الرسائل فوقه."))
            }
        }
    }
}

/// One of several choices, with what it means written under it.
private struct ChoiceRow: View {
    let on: Bool, symbol: String, title: String, detail: String
    let choose: () -> Void
    var body: some View {
        Button(action: choose) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(on ? Color.accentColor : .secondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if on { Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.accentColor) }
            }
            .padding(.vertical, 3).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct SafetyPage: View {
    @ObservedObject var m: UIModel
    var body: some View {
        Page {
            Section(L("When it asks you first", "متى يسألك أولاً")) {
                ForEach(SafetyMode.allCases, id: \.rawValue) { mode in
                    ChoiceRow(on: mode == m.mode, symbol: mode.symbol, title: mode.title, detail: sentence(mode.detail)) { SafetyMode.current = mode; m.mode = mode }
                }
            }
            Section {
                Label(L("It never types into password, card or one-time-code fields, in any mode.", "لا يكتب أبداً في حقول كلمات المرور أو البطاقات أو رموز التحقق، في أي وضع."), systemImage: "lock")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
private func sentence(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() + "." }

private struct EnginePage: View {
    @ObservedObject var m: UIModel
    @ObservedObject var setup: Setup
    var body: some View {
        Page {
            Section(L("Which model understands you", "النموذج الذي يفهمك")) {
                ForEach(Engine.allCases, id: \.rawValue) { e in
                    ChoiceRow(on: e == m.engine, symbol: e.symbol, title: e.title, detail: sentence(e.detail)) { m.onEngine?(e) }
                }
            }
            Section {
                Toggle(isOn: Binding(get: { m.pictures }, set: { m.onPictures?($0) })) {
                    Text(Look.title)
                    Text(sentence(Look.detail)).font(.callout).foregroundStyle(.secondary)
                }
            }
            Section(L("Keys", "المفاتيح")) {
                KeyRow(name: Setup.gemini, setup: setup)
                KeyRow(name: Setup.openAI, setup: setup)
            }
        }
    }
}

private struct AboutPage: View {
    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 104, height: 104)
            Text("Mousify").font(.title.weight(.semibold))
            Text(L("Version ", "الإصدار ") + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-")).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button(L("Releases", "الإصدارات")) { NSWorkspace.shared.open(URL(string: "https://github.com/Alhamou/mousify/releases")!) }
                Button(L("Source code", "الشيفرة المصدرية")) { NSWorkspace.shared.open(URL(string: "https://github.com/Alhamou/mousify")!) }
                Button(L("Open the log", "فتح السجل")) { NSWorkspace.shared.open(Log.url) }
            }
            .padding(.top, 8)
            Spacer()
            Text(L("Your voice and the text of the front window go to the engine you picked. Nothing else leaves this Mac.",
                   "يُرسل صوتك ونص النافذة الأمامية إلى المحرك الذي اخترته، ولا شيء غير ذلك يغادر هذا الجهاز."))
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 40).padding(.bottom, 22)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - window

final class SettingsWindow {
    let route = SettingsRoute(), setup = Setup()
    private let model: UIModel, resetPosition: () -> Void
    private var window: NSWindow?
    private var titles: Any?

    init(model: UIModel, resetPosition: @escaping () -> Void) {
        self.model = model; self.resetPosition = resetPosition
        titles = model.$lang.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.window?.title = SettingsWindow.title }
    }
    private static var title: String { L("Mousify Settings", "إعدادات Mousify") }

    func show(_ page: SettingsPage? = nil) {
        setup.refresh()
        if let page { route.page = page } else if window == nil { route.page = setup.ready ? .general : .setup }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 520), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.contentView = NSHostingView(rootView: SettingsView(m: model, setup: setup, route: route, resetPosition: resetPosition))
            w.isReleasedWhenClosed = false
            w.title = SettingsWindow.title
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
