import AppKit
import SwiftUI

// Pictures of the interface in every state, without a key, a permission or a model: to look at a change before it is released.
//   tools/shots/run.sh <folder>
// Draws the real views in windows of its own. --film films one command from start to end; --screen also takes pictures of the
// real widget on the real screen and moves the pointer onto it, so leave the Mac alone meanwhile.

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/shots", isDirectory: true)
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
if let icon = NSImage(contentsOfFile: "assets/Mousify.icns") { app.applicationIconImage = icon }
UserDefaults.standard.set("en", forKey: "lang")

func window<V: View>(_ v: V, _ size: NSSize, dark: Bool) -> NSWindow {
    let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: 40, y: 40), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    w.contentView = NSHostingView(rootView: v)
    w.orderFrontRegardless()
    return w
}
func save(_ w: NSWindow, _ name: String, jpeg: Bool = false) {
    let k = jpeg ? 1 : 2                         // a film needs speed more than detail
    guard let v = w.contentView, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(v.bounds.width) * k, pixelsHigh: Int(v.bounds.height) * k, bitsPerSample: 8, samplesPerPixel: 4,
                                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
    rep.size = v.bounds.size
    v.cacheDisplay(in: v.bounds, to: rep)
    let data = jpeg ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) : rep.representation(using: .png, properties: [:])
    try? data?.write(to: out.appendingPathComponent(name + (jpeg ? ".jpg" : ".png")))
}
func wait(_ s: Double) {          // hands on the events, too, or nothing would notice the pointer
    let end = Date().addingTimeInterval(s)
    repeat { if let e = app.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) { app.sendEvent(e) } } while Date() < end
}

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

for lang in CommandLine.arguments.contains("--no-stills") ? [] : Lang.allCases {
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
            let route = SettingsRoute(), setup = Setup(); route.page = page
            if !dark { setup.accessibility = false; setup.microphone = .notDetermined; setup.screen = false }     // as on a new Mac
            let w = window(SettingsView(m: fresh(), setup: setup, route: route).background(Color(nsColor: .windowBackgroundColor)), NSSize(width: 720, height: 520), dark: dark)
            wait(1)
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

// the real widget, on the screen
if CommandLine.arguments.contains("--screen") {
    func shot(_ name: String) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = ["-x", out.appendingPathComponent("screen-\(name).png").path]
        try? p.run(); p.waitUntilExit()
    }
    func pointer(_ x: CGFloat, _ y: CGFloat) { CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap) }
    let screen = NSScreen.screens[0].frame, visible = NSScreen.screens[0].visibleFrame
    Lang.current = .en
    for (place, anchor) in [("top", nil), ("low-left", [40, 160]), ("low-right", [Double(screen.width) - 40, 200])] as [(String, [Double]?)] {
        UserDefaults.standard.set(anchor, forKey: "panelAnchor")
        let m = fresh(), c = PanelController(model: m)
        func frame(_ what: String) { print("real \(place) \(what): \(c.panel.frame) hover \(m.hover) up \(m.opensUp) visible \(c.panel.isVisible)"); fflush(stdout) }
        pointer(screen.width / 2, screen.height / 2); wait(0.8); frame("idle")
        let f = c.panel.frame
        pointer(f.midX, screen.height - (m.opensUp ? f.minY + 48 : f.maxY - 30)); wait(1); frame("pointer on it"); shot(place + "-hover")
        pointer(screen.width / 2, screen.height / 2); wait(1.3); frame("pointer gone")
        m.show(.question, "There are two orders from Samer. Which one should I cancel, the shoes or the lamp?"); wait(1); frame("question"); shot(place + "-question")
        m.message = nil; wait(1); frame("closed")
        m.hideIdle = true; wait(0.8); frame("hidden while idle"); m.phase = .listening; wait(0.8); frame("listening")
        print("  inside the screen: \(visible.insetBy(dx: -26, dy: -26).contains(c.panel.frame))")
        c.panel.orderOut(nil)
    }
    UserDefaults.standard.removeObject(forKey: "panelAnchor")
}
exit(0)
