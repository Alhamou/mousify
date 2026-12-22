import AppKit
import SwiftUI

// Pictures of the interface in every state, without a key, a permission or a model: to look at a change before it is released.
//   tools/shots/run.sh <folder>
// Draws the real views in windows of its own, off the screen, and films one command from start to end.

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/shots", isDirectory: true)
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if let icon = NSImage(contentsOfFile: "assets/Mousify.icns") { app.applicationIconImage = icon }
UserDefaults.standard.set("en", forKey: "lang")

func window<V: View>(_ v: V, _ size: NSSize, dark: Bool) -> NSWindow {
    let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: 0), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    w.contentView = NSHostingView(rootView: v)
    w.orderFrontRegardless()
    return w
}
func save(_ w: NSWindow, _ name: String, jpeg: Bool = false) {
    guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
    v.cacheDisplay(in: v.bounds, to: rep)
    let data = jpeg ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) : rep.representation(using: .png, properties: [:])
    try? data?.write(to: out.appendingPathComponent(name + (jpeg ? ".jpg" : ".png")))
}
func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

/// The widget over something like a desktop, so the edges and the shadow can be judged.
struct Desk: View {
    let m: UIModel
    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.55, green: 0.66, blue: 0.78), Color(red: 0.86, green: 0.80, blue: 0.74)], startPoint: .top, endPoint: .bottom)
            PanelView(m: m)
        }
    }
}
func fresh() -> UIModel { UIModel() }

for lang in Lang.allCases {
    Lang.current = lang
    let ar = lang == .ar
    func text(_ e: String, _ a: String) -> String { ar ? a : e }
    let states: [(String, (UIModel) -> Void)] = [
        ("idle", { _ in }),
        ("hover", { $0.hover = true }),
        ("listening", { $0.phase = .listening }),
        ("hearing", { $0.phase = .hearing; $0.level = 0.5; $0.heard = text("open the latest screenshot on the Desktop", "افتح آخر لقطة شاشة على سطح المكتب") }),
        ("thinking", { $0.phase = .working; $0.heard = text("open the latest screenshot on the Desktop", "افتح آخر لقطة شاشة على سطح المكتب"); $0.understood = "open the newest screenshot on the Desktop" }),
        ("acting", { $0.phase = .working; $0.acting = true; $0.status = text("Clicking “Screenshot 14.02”", "أضغط «Screenshot 14.02»"); $0.heard = text("open the latest screenshot on the Desktop", "افتح آخر لقطة شاشة على سطح المكتب") }),
        ("approval", { $0.phase = .approval; $0.approval = UIModel.Approval(title: text("Click “Send” in the mail to Lina", "الضغط على «إرسال» في الرسالة إلى لينا"), detail: text("In Mail. Risk: change/send", "في Mail. التصنيف: تعديل/إرسال")) { _ in } }),
        ("question", { $0.show(.question, text("There are two orders from Samer. Which one should I cancel, the shoes or the lamp?", "يوجد طلبان لسامر. أيهما ألغي، الحذاء أم المصباح؟")) }),
        ("answer-short", { $0.show(.answer, text("The cheapest one is the IKEA lamp for €12.99.", "الأرخص هو مصباح ايكيا بسعر 12.99 يورو.")) }),
        ("answer-long", { $0.show(.answer, text("You have four mails since yesterday:\n- Lina asks for the signed contract by Thursday\n- The bank confirms the transfer of 240 euros\n- GitHub: your build passed\n- The dentist moves your appointment to 9 January at 10:30", "لديك أربع رسائل منذ الأمس:\n- لينا تطلب العقد الموقّع قبل الخميس\n- البنك يؤكد تحويل 240 يورو\n- GitHub: نجح البناء\n- طبيب الأسنان ينقل موعدك إلى 9 كانون الثاني الساعة 10:30")) }),
        ("error", { $0.show(.error, text("Mousify needs Accessibility access to see the screen and click for you. Turn it on, then try again", "يحتاج Mousify إذن Accessibility ليرى الشاشة ويضغط بدلاً عنك. فعّله ثم حاول مجدداً"), fix: .accessibility) }),
        ("notice", { $0.show(.info, text("Stopped", "تم الإيقاف")) }),
        ("done", { $0.finish(true) }),
        ("typing", { $0.typing = true }),
    ]
    for (name, set) in states {
        let m = fresh()
        let w = window(Desk(m: m), NSSize(width: 560, height: 320), dark: true)
        print(lang.rawValue, name); fflush(stdout)
        wait(0.1); set(m); wait(0.9)
        save(w, "widget-\(lang.rawValue)-\(name)"); w.orderOut(nil)
    }
    for dark in [false, true] {
        for page in SettingsPage.allCases {
            let route = SettingsRoute(); route.page = page
            let w = window(SettingsView(m: fresh(), setup: Setup(), route: route).background(Color(nsColor: .windowBackgroundColor)), NSSize(width: 720, height: 520), dark: dark)
            wait(0.6)
            save(w, "settings-\(lang.rawValue)-\(dark ? "dark" : "light")-\(page.rawValue)"); w.orderOut(nil)
        }
    }
}

// one command, filmed
if CommandLine.arguments.contains("--film") {
    Lang.current = .ar
    let m = fresh(), w = window(Desk(m: m), NSSize(width: 560, height: 250), dark: true)
    let words = ["أرسل ", "آخر ", "لقطة ", "شاشة ", "إلى ", "لينا"]
    var steps: [(Double, () -> Void)] = [
        (1.2, { m.phase = .connecting }), (1.9, { m.phase = .listening }), (3.4, { m.phase = .hearing }),
        (5.9, { m.level = 0; m.phase = .working }), (7.2, { m.understood = "send the newest screenshot to Lina" }),
        (7.9, { m.acting = true; m.status = "أفتح Mail" }), (9.4, { m.status = "أكتب" }), (10.7, { m.status = "أضغط «إرفاق»" }),
        (12.2, { m.phase = .approval; m.approval = UIModel.Approval(title: "الضغط على «إرسال» في الرسالة إلى لينا", detail: "في Mail. التصنيف: تعديل/إرسال") { _ in } }),
        (14.8, { m.approval = nil; m.phase = .working; m.acting = true; m.status = "أضغط «إرسال»" }),
        (16.2, { m.phase = .idle; m.heard = ""; m.understood = ""; m.finish(true) }),
    ]
    for (i, word) in words.enumerated() { steps.append((3.6 + Double(i) * 0.36, { m.heard += word })) }
    steps.sort { $0.0 < $1.0 }
    let start = Date(); var n = 0
    while Date().timeIntervalSince(start) < 19 {
        let t = Date().timeIntervalSince(start)
        while let s = steps.first, s.0 <= t { s.1(); steps.removeFirst() }
        if m.phase == .hearing { m.level = Float(0.25 + 0.3 * abs(sin(t * 6)) + 0.2 * abs(sin(t * 11))) }
        wait(0.02)
        save(w, String(format: "film-%05d-%06d", n, Int(t * 1000)), jpeg: true); n += 1
    }
}
exit(0)
