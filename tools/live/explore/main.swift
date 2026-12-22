// TEMPORARY: what the panel, its menus and the menu bar item look like. Compiled with the app's own sources.
import AppKit
import ApplicationServices

setbuf(stdout, nil)
let base = "http://localhost:8765"
@discardableResult func sh(_ cmd: String) -> String {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-c", cmd]; p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    try? p.run()
    let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
}
func nap(_ s: Double) { usleep(useconds_t(s * 1_000_000)) }
func section(_ t: String) { print("\n::endgroup::\n::group::\(t)") }
func safari() -> NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first }
func find(_ root: AXUIElement?, _ test: (AXUIElement) -> Bool) -> AXUIElement? {
    guard let root else { return nil }
    var q = [root], n = 0
    while !q.isEmpty, n < 6000 { let e = q.removeFirst(); n += 1; if test(e) { return e }; q += AX.kids(e) }
    return nil
}
func dump(_ e: AXUIElement, _ d: Int = 0) {
    if d > 9 { return }
    let t = [kAXTitleAttribute as String, kAXDescriptionAttribute, kAXHelpAttribute].compactMap { AX.str(e, $0) }.joined(separator: "|")
    print(String(repeating: "  ", count: d) + AX.role(e) + " «\(t.prefix(60))» \(AX.frame(e).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "")")
    for k in AX.kids(e) { dump(k, d + 1) }
}
func shot(_ name: String, _ data: Data) { print("JPEG \(name) \(data.base64EncodedString())") }
func screen(_ name: String, _ r: CGRect) {
    sh("screencapture -x -R \(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height)) /tmp/s.png; sips -s format jpeg -s formatOptions 70 /tmp/s.png --out /tmp/s.jpg")
    if let d = try? Data(contentsOf: URL(fileURLWithPath: "/tmp/s.jpg")) { shot(name, d) } else { print("no screenshot of \(name)") }
}

DispatchQueue.global().async {
    print("::group::start"); sh("open -a Safari '\(base)/shop.html?run=1'"); nap(4)
    section("the panel and the menu bar")
    let bin = CommandLine.arguments.dropFirst().first ?? ""
    for lang in ["en", "ar"] {
        sh("MOUSIFY_LANG=\(lang) GEMINI_API_KEY=scripted MOUSIFY_LOG_DIR=/tmp '\(bin)' >/tmp/app-\(lang).log 2>&1 &"); nap(3)
        guard let me = NSWorkspace.shared.runningApplications.first(where: { $0.executableURL?.path == bin }) else { print("the app is not running"); print(sh("cat /tmp/app-\(lang).log")); continue }
        let ax = AXUIElementCreateApplication(me.processIdentifier)
        dump(ax)
        let screenSize = NSScreen.main?.frame.size ?? .zero
        for word in ["browser", "المتصفح", "Safety", "الأمان"] {
            guard let b = find(ax, { (AX.str($0, kAXHelpAttribute) ?? "").contains(word) }), let r = AX.frame(b) else { continue }
            Actions.mouseClick(at: CGPoint(x: r.midX, y: r.midY), double: false, right: false); nap(1)
            screen("\(lang)-\(word)", CGRect(x: max(0, r.midX - 380), y: max(0, r.midY - 420), width: 760, height: min(480, screenSize.height)))
            _ = Actions.press("escape"); nap(0.5)
        }
        if let bar = AX.attr(ax, "AXExtrasMenuBar"), let item = AX.kids(bar as! AXUIElement).first, let r = AX.frame(item) {
            Actions.mouseClick(at: CGPoint(x: r.midX, y: r.midY), double: false, right: false); nap(1)
            screen("\(lang)-menubar", CGRect(x: max(0, screenSize.width - 760), y: 0, width: 760, height: screenSize.height))
            _ = Actions.press("escape"); nap(0.3)
        } else { print("no menu bar item found") }
        me.terminate(); nap(1)
    }
    print("::endgroup::")
    exit(0)
}
RunLoop.main.run()
