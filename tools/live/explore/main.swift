// TEMPORARY: how Safari shows web controls to the Accessibility API. Compiled with the app's own sources (without main.swift).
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
func visit(_ path: String, _ s: Double = 2.5) { sh("open -a Safari '\(base)\(path)'"); nap(s) }
func state() -> String { sh("curl -s \(base)/api/state") }
func section(_ t: String) { print("\n::endgroup::\n::group::\(t)") }
func safari() -> NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first }
func web() -> AXUIElement? { safari().flatMap { AX.window($0) }.flatMap { AX.webArea(in: $0) } }

func show(_ v: AnyObject) -> String {
    if CFGetTypeID(v) == AXUIElementGetTypeID() { return "<\(AX.role(v as! AXUIElement))>" }
    if let a = v as? [AnyObject] { return "[" + a.prefix(6).map(show).joined(separator: ",") + (a.count > 6 ? "…\(a.count)" : "") + "]" }
    return String(String(describing: v).replacingOccurrences(of: "\n", with: "⏎").prefix(70))
}
func names(_ e: AXUIElement) -> [String] { var n: CFArray?; AXUIElementCopyAttributeNames(e, &n); return n as? [String] ?? [] }
func acts(_ e: AXUIElement) -> [String] { var n: CFArray?; AXUIElementCopyActionNames(e, &n); return n as? [String] ?? [] }
func settable(_ e: AXUIElement, _ k: String) -> Bool { var b: DarwinBoolean = false; return AXUIElementIsAttributeSettable(e, k as CFString, &b) == .success && b.boolValue }
func full(_ e: AXUIElement) {
    print("  — all attributes of \(AX.role(e)); actions \(acts(e))")
    for k in names(e).sorted() { if let v = AX.attr(e, k) { print("    \(k)\(settable(e, k) ? "*" : "") = \(show(v))") } }
}
func line(_ e: AXUIElement) -> String {
    var s = AX.role(e).replacingOccurrences(of: "AX", with: "")
    if let v = AX.str(e, kAXSubroleAttribute) { s += "/" + v }
    for (k, n) in [("t", kAXTitleAttribute as String), ("d", kAXDescriptionAttribute as String), ("h", kAXHelpAttribute as String), ("p", "AXPlaceholderValue")] {
        if let v = AX.str(e, n) { s += " \(k)=«\(v.prefix(36).replacingOccurrences(of: "\n", with: "⏎"))»" }
    }
    if let v = AX.attr(e, kAXValueAttribute) { s += " v=«\(show(v))»" }
    if (AX.attr(e, kAXEnabledAttribute) as? Bool) == false { s += " DISABLED" }
    for k in ["AXExpanded", "AXSelected", "AXHasPopup", "AXPopupValue", "AXInvalid", "AXRequired", "AXARIACurrent", "AXModal", "AXElementBusy"] {
        if let v = AX.attr(e, k), !["0", "false", ""].contains(show(v)) || k == "AXExpanded" { s += " \(k.dropFirst(2))=\(show(v))" }
    }
    let a = acts(e).map { $0.replacingOccurrences(of: "AX", with: "") }.filter { !["ShowMenu", "ScrollToVisible"].contains($0) }
    if !a.isEmpty { s += " {\(a.joined(separator: ","))}" }
    if let f = AX.frame(e) { s += " @\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))" }
    return s
}
var budget = 0
func dump(_ e: AXUIElement, _ d: Int = 0, max: Int = 12) {
    if budget <= 0 || d > max { return }
    budget -= 1
    print(String(repeating: "  ", count: d) + line(e))
    for k in AX.kids(e) { dump(k, d + 1, max: max) }
}
func tree(_ e: AXUIElement?, _ n: Int = 140, max: Int = 14) { guard let e else { print("(none)"); return }; budget = n; dump(e, max: max); if budget <= 0 { print("…") } }
func find(_ root: AXUIElement?, _ test: (AXUIElement) -> Bool) -> AXUIElement? {
    guard let root else { return nil }
    var q = [root], n = 0
    while !q.isEmpty, n < 6000 { let e = q.removeFirst(); n += 1; if test(e) { return e }; q += AX.kids(e) }
    return nil
}
func label(_ e: AXUIElement) -> String { [AX.str(e, kAXTitleAttribute), AX.str(e, kAXDescriptionAttribute), AX.attr(e, kAXValueAttribute) as? String].compactMap { $0 }.joined(separator: "|") }
func named(_ role: String, _ text: String, in root: AXUIElement? = nil) -> AXUIElement? { find(root ?? web()) { AX.role($0) == role && (text.isEmpty || label($0).contains(text)) } }
func press(_ e: AXUIElement?) -> Int32 { let t = Date(); let r = e.map { AXUIElementPerformAction($0, kAXPressAction as CFString).rawValue } ?? -1; print("  press → \(r) in \(Int(Date().timeIntervalSince(t) * 1000)) ms"); return r }
func put(_ e: AXUIElement?, _ k: String, _ v: AnyObject) -> Int32 { e.map { AXUIElementSetAttributeValue($0, k as CFString, v).rawValue } ?? -1 }
func center(_ e: AXUIElement?) -> CGPoint { e.flatMap { AX.frame($0) }.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero }
func app() -> AXUIElement { AX.appElement(safari()!) }

print("::group::first look: Safari has just been started")
sh("osascript -e 'quit app \"Safari\"'"); nap(2)
sh("open -a Safari '\(base)/shop.html?run=1'")
var t0 = Date()
for _ in 0..<30 {
    nap(0.2)
    guard let s = safari() else { continue }
    let m = Screen.build(s)
    print(String(format: "%.2f s: %d items, url %@, ready %@, %d ms", Date().timeIntervalSince(t0), m.items.count, m.url ?? "-", sh("curl -s \(base)/api/state").contains("\"at\"") ? "yes" : "no", m.buildMs))
    if m.items.count > 60 { break }
}
section("a second tab, another process")
t0 = Date(); sh("open -a Safari '\(base)/orders.html?run=1'")
for _ in 0..<15 { nap(0.2); let m = Screen.build(safari()!); print(String(format: "%.2f s: %d items, url %@, %d ms", Date().timeIntervalSince(t0), m.items.count, m.url ?? "-", m.buildMs)); if m.items.count > 60 { break } }

section("speed: one attribute at a time against many at once")
visit("/shop.html?run=2")
var nodes: [AXUIElement] = []
func collect(_ e: AXUIElement) { nodes.append(e); for k in AX.kids(e) { collect(k) } }
if let w = web() { collect(w) }
print("nodes in the page:", nodes.count)
let keys = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, "AXPlaceholderValue", kAXValueAttribute, kAXChildrenAttribute] as [String]
for round in 1...2 {
    var t = Date(); for e in nodes { for k in keys { _ = AX.attr(e, k) } }
    print("round \(round) one by one: \(Int(Date().timeIntervalSince(t) * 1000)) ms")
    t = Date(); var got = 0
    for e in nodes { var v: CFArray?; if AXUIElementCopyMultipleAttributeValues(e, keys as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &v) == .success { got += (v as? [AnyObject])?.count ?? 0 } }
    print("round \(round) all at once: \(Int(Date().timeIntervalSince(t) * 1000)) ms (\(got) values)")
}
for _ in 0..<3 { let m = Screen.build(safari()!); print("Screen.build: \(m.items.count) items in \(m.buildMs) ms") }

section("shop: the page")
tree(web(), 90)
section("shop: what Mousify sees now")
print(Screen.build(safari()!).text)

section("select")
var sort = named("AXPopUpButton", "Sort by")
if let sort { full(sort); print("children:"); tree(sort, 12) }
print("set AXValue →", put(sort, kAXValueAttribute, "Price: low to high" as NSString)); nap(0.8); print(state())
sort = named("AXPopUpButton", "Sort by")
_ = press(sort); nap(0.7)
print("app children:", AX.kids(app()).map { line($0) })
print("popup children now:"); tree(sort, 20)
let item = find(sort) { AX.role($0) == "AXMenuItem" && label($0).contains("Best rated") } ?? find(app()) { AX.role($0) == "AXMenuItem" && label($0).contains("Best rated") }
if let item { print("menu item:", line(item)); full(item); _ = press(item) } else { print("no menu item found") }
nap(1); print(state())
print("what Mousify sees with the list open or closed:"); print(Screen.build(safari()!).text.split(separator: "\n").prefix(30).joined(separator: "\n"))
_ = Actions.press("escape"); nap(0.5)
sort = named("AXPopUpButton", "Sort by")
print("focus →", put(sort, kAXFocusedAttribute, kCFBooleanTrue)); nap(0.2)
print("typed keys:", Actions.typeKeys("Price: high")); nap(1); print(state())

section("slider and date")
visit("/controls.html?only=native&run=3")
tree(web(), 60)
var vol = named("AXSlider", "")
if let vol { full(vol) }
print("set AXValue 70 →", put(vol, kAXValueAttribute, 70 as NSNumber)); nap(0.7); print(state())
vol = named("AXSlider", ""); print("increment →", vol.map { AXUIElementPerformAction($0, kAXIncrementAction as CFString).rawValue } ?? -1); nap(0.7); print(state())
let date = find(web()) { let r = AX.role($0); return r.contains("Date") || label($0).contains("Due date") }
if let date {
    full(date); print("inside:"); tree(date, 20)
    print("set string →", put(date, kAXValueAttribute, "2027-02-14" as NSString)); nap(0.7); print(state())
    print("set NSDate →", put(date, kAXValueAttribute, ISO8601DateFormatter().date(from: "2027-02-14T00:00:00Z")! as NSDate)); nap(0.7); print(state())
    let first = AX.kids(date).first ?? date
    print("focus →", put(first, kAXFocusedAttribute, kCFBooleanTrue)); nap(0.3)
    print("typed:", Actions.typeKeys("02142027")); nap(0.7); print(state())
}

section("menu that opens on pointerdown")
visit("/orders.html?run=4")
var dots = named("AXPopUpButton", "Actions") ?? named("AXButton", "Actions") ?? named("AXMenuButton", "Actions")
if let dots { full(dots) }
_ = press(dots); nap(0.6); print("menu after AXPress:", named("AXMenu", "").map(line) ?? "none")
Actions.mouseClick(at: center(dots), double: false, right: false); nap(0.6)
print("menu after a real click:"); tree(named("AXMenu", ""), 20)
print("dots now:", dots.map(line) ?? "-")
_ = press(named("AXMenuItem", "Cancel order") ?? find(web()) { label($0).contains("Cancel order") }); nap(0.6)
print("with a modal dialog the page is:"); tree(web(), 60)

section("hover")
visit("/controls.html?only=hover&run=5")
let prod = find(web()) { label($0).contains("Products") }
print(prod.map(line) ?? "-")
CGEvent(mouseEventSource: Actions.src, mouseType: .mouseMoved, mouseCursorPosition: center(prod), mouseButton: .left)?.post(tap: .cghidEventTap); nap(0.6)
tree(web(), 30)
_ = press(find(web()) { label($0).contains("Cameras") }); nap(0.6); print(state())

section("browser dialog")
visit("/controls.html?only=confirm&run=6")
_ = press(named("AXButton", "Clear history")); nap(0.8)
print("windows:", (AX.attr(app(), kAXWindowsAttribute) as? [AXUIElement] ?? []).map(line)); print("focused window:", AX.window(safari()!).map(line) ?? "-")
print(Screen.build(safari()!).text)
let ok = find(app()) { AX.role($0) == "AXButton" && label($0) == "OK" }
print("OK button:", ok.map(line) ?? "none"); _ = press(ok); nap(0.8); print(state())

for (n, p) in ["/controls.html", "/settings.html", "/video.html", "/mail.html", "/ads.html", "/chat.html", "/travel.html", "/live.html?mode=cookies", "/docs.html", "/wizard.html", "/contact.html"].enumerated() {
    section("tree \(p)")
    visit(p + (p.contains("?") ? "&" : "?") + "run=\(20 + n)")
    if p == "/mail.html" { _ = press(find(web()) { label($0).contains("Invoice 221") }); nap(0.6); _ = press(named("AXButton", "Reply")); nap(0.6) }
    tree(web(), p == "/controls.html" ? 230 : 110)
    section("what Mousify sees \(p)")
    print(Screen.build(safari()!).text)
}
section("scrolled away")
visit("/settings.html?run=40")
let dark = find(web()) { label($0).contains("داكن") && AX.role($0) == "AXRadioButton" } ?? find(web()) { label($0).contains("داكن") }
print(dark.map(line) ?? "-"); print("scroll to visible →", dark.map { AXUIElementPerformAction($0, "AXScrollToVisible" as CFString).rawValue } ?? -1); nap(0.4); print(dark.map(line) ?? "-")
if let w = AX.window(safari()!), let area = find(w, { AX.role($0) == "AXScrollArea" }) { print("scroll area:", line(area)); for k in AX.kids(area) { print("  ", line(k)) } }
section("the browser window")
if let w = AX.window(safari()!) { tree(w, 70, max: 9) }
print("::endgroup::")
print("installed browsers:", NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!).map(\.path))
print("default:", NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)?.path ?? "-")
