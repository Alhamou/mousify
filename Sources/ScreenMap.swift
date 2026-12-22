import AppKit
import ApplicationServices

/// Reads the screen as text through the Accessibility tree: no screenshots, no pixels.
struct Item {
    let id: Int
    var role: String
    var label: String                 // its name; an icon without one is "icon" or "icon:zoom-in"
    var value = ""                    // what a field, list or slider holds now
    var marks: [String] = []          // on, off, disabled, open, closed, selected, required, invalid
    var place = ""                    // the row or card it is in, when others on screen have the same name
    var rect: CGRect
    let el: AXUIElement
    var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
    /// About how large its letters are, however many lines they fill.
    var letters: CGFloat { (rect.width * rect.height / CGFloat(max(1, label.count))).squareRoot() }
    /// `btn "Add to cart" in "Luma Desk Lamp" [disabled]`: what the model reads, without id and position.
    var name: String {
        "\(role) \"\(label)\"" + (value.isEmpty ? "" : " = \"\(value)\"") + (place.isEmpty ? "" : " in \"\(place)\"") + marks.map { " [\($0)]" }.joined()
    }
    var line: String { "\(id) \(name) @\(Int(rect.midX)),\(Int(rect.midY))" }
}

struct ScreenMap {
    let app: NSRunningApplication
    let tree: Walker          // the items, and which row, card or box holds which of them
    let text: String          // what the model sees
    let buildMs: Int
    let url: String?
    var items: [Item] { tree.items }
    var hash: Int { text.hashValue }
    /// What is there, without positions, to tell whether an action had an effect. In a browser that is the page (and what
    /// opened over it): Safari swaps its own toolbar buttons whenever it likes. `whole`: the toolbar counts, too.
    func gist(whole: Bool) -> Int {
        let own = items.enumerated().filter { whole || tree.pageCount == nil || !tree.isChrome($0.offset) }.map { $0.element.name }
        return "\(app.processIdentifier) \(url ?? "") \(own)".hashValue
    }

    /// What an action changed, in one line: what shows something else now, what is new, what is gone.
    func changes(since old: ScreenMap) -> String? {
        if let url, url != old.url { return "another page is open now" }
        func key(_ i: Item) -> String { "\(i.role) \(i.label) \(i.value) \(i.marks)" }
        var left: [String: Int] = [:]
        for i in old.items { left[key(i), default: 0] += 1 }
        var new = items.filter { i in let k = key(i); if let n = left[k], n > 0 { left[k] = n - 1; return false }; return true }
        var gone = old.items.filter { i in let k = key(i); if let n = left[k], n > 0 { left[k] = n - 1; return true }; return false }
        if new.count > 40, new.count * 2 > items.count { return "most of the screen is new" }
        var said: [String] = []
        for i in new {      // the same control with another name, value or state
            guard let j = gone.firstIndex(where: { $0.role == i.role && (CFEqual($0.el, i.el) || hypot($0.center.x - i.center.x, $0.center.y - i.center.y) < 14 || !i.label.isEmpty && $0.label == i.label) }) else { continue }
            let o = gone.remove(at: j)
            new.removeAll { $0.id == i.id }
            if i.role == "img", i.label.hasPrefix("photo "), o.label.hasPrefix("photo ") {
                let a = o.rect.width * o.rect.height, b = i.rect.width * i.rect.height
                if a > 0, abs(b - a) / a > 0.05 { said.append("photo \(i.id) zoomed \(b > a ? "in" : "out"): \(Int(o.rect.width))x\(Int(o.rect.height)) → \(Int(i.rect.width))x\(Int(i.rect.height))") }
            } else if said.count < 8 { said.append("\(o.name) → \(i.name)") }
        }
        func list(_ l: [Item]) -> String { l.prefix(8).map(\.name).joined(separator: ", ") + (l.count > 8 ? ", … \(l.count) in all" : "") }
        if !new.isEmpty { said.append("new: " + list(new)) }
        if !gone.isEmpty { said.append("gone: " + list(gone)) }
        return said.isEmpty ? nil : said.joined(separator: "; ")
    }
}

enum AX {
    static func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
    }
    /// Several attributes in one message. Every single read is a round trip to the other app, so this is much faster.
    /// `late`: the app was too busy to answer.
    static func many(_ e: AXUIElement, _ keys: [String], late: UnsafeMutablePointer<Bool>? = nil) -> [AnyObject?] {
        var v: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(e, keys as CFArray, AXCopyMultipleAttributeOptions(), &v)
        if error == .cannotComplete { late?.pointee = true }
        guard error == .success, let a = v as? [AnyObject], a.count == keys.count else { return Array(repeating: nil, count: keys.count) }
        return a.map { x in
            if CFGetTypeID(x) == AXValueGetTypeID(), AXValueGetType(x as! AXValue) == .axError { return nil }   // it has no such attribute
            return x is NSNull ? nil : x
        }
    }
    static func str(_ e: AXUIElement, _ a: String) -> String? { text(attr(e, a)) }
    static func text(_ v: AnyObject?) -> String? {
        guard let s = (v as? String).map(plain), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }
    /// Without the letters of icon fonts, which mean nothing outside their own font.
    static func plain(_ s: String) -> String { s.unicodeScalars.contains(where: isGlyph) ? String(String.UnicodeScalarView(s.unicodeScalars.filter { !isGlyph($0) })) : s }
    private static func isGlyph(_ c: Unicode.Scalar) -> Bool { (0xE000...0xF8FF).contains(c.value) }
    static func frame(_ e: AXUIElement) -> CGRect? { rect(attr(e, kAXPositionAttribute), attr(e, kAXSizeAttribute)) }
    static func rect(_ p: AnyObject?, _ s: AnyObject?) -> CGRect? {
        guard let p, let s, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &pt), AXValueGetValue(s as! AXValue, .cgSize, &sz) else { return nil }
        return CGRect(origin: pt, size: sz)
    }
    static func settable(_ e: AXUIElement, _ k: String) -> Bool {
        var b: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(e, k as CFString, &b) == .success && b.boolValue
    }
    static func takesText(_ e: AXUIElement) -> Bool { ["AXTextField", "AXTextArea", "AXComboBox"].contains(role(e)) || settable(e, kAXValueAttribute) }
    /// Whether it stands in a text that is being written: a line of a note, of a mail.
    static func inText(_ e: AXUIElement) -> Bool {
        var e = e
        for _ in 0..<8 where role(e) != "AXWebArea" {
            if takesText(e) { return true }
            guard let up = attr(e, kAXParentAttribute) else { return false }
            e = up as! AXUIElement
        }
        return false
    }
    static func kids(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
    static func role(_ e: AXUIElement) -> String { str(e, kAXRoleAttribute) ?? "" }

    /// What is in the place of `e` now. Pages that draw themselves again put a new element there, and the old one keeps its old value for ever.
    static func inPlace(of e: AXUIElement, role: String, _ p: CGPoint) -> AXUIElement {
        var pid: pid_t = 0, hit: AXUIElement?
        guard AXUIElementGetPid(e, &pid) == .success, AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(pid), Float(p.x), Float(p.y), &hit) == .success else { return e }
        for _ in 0..<4 {
            guard let h = hit else { break }
            if self.role(h) == role { return h }
            hit = attr(h, kAXParentAttribute).map { $0 as! AXUIElement }
        }
        return e
    }

    static func appElement(_ app: NSRunningApplication) -> AXUIElement {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.6)
        AXUIElementSetAttributeValue(ax, "AXManualAccessibility" as CFString, kCFBooleanTrue)   // Electron / Chromium
        AXUIElementSetAttributeValue(ax, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) // Chrome
        return ax
    }
    static func window(_ app: NSRunningApplication) -> AXUIElement? {
        let ax = appElement(app)
        if let w = attr(ax, kAXFocusedWindowAttribute) { return (w as! AXUIElement) }
        return (attr(ax, kAXWindowsAttribute) as? [AXUIElement])?.first
    }
    /// The web page inside a browser window, if any (the largest AXWebArea).
    static func webArea(in root: AXUIElement) -> AXUIElement? {
        var best: (AXUIElement, CGFloat)?
        func walk(_ e: AXUIElement, _ d: Int) {
            if d > 25 { return }
            let v = many(e, [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute])
            if v[0] as? String == "AXWebArea" {
                let a = rect(v[1], v[2]).map { $0.width * $0.height } ?? 0
                if a > (best?.1 ?? -1) { best = (e, a) }
                return
            }
            for k in (v[3] as? [AXUIElement]) ?? [] { walk(k, d + 1) }
        }
        walk(root, 0)
        return best?.0
    }
}

/// One element with everything the map needs to know about it, read in a single message.
struct Node {
    private static let keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                               kAXHelpAttribute, "AXPlaceholderValue", kAXValueAttribute, kAXEnabledAttribute, "AXExpanded", kAXSelectedAttribute,
                               "AXHasPopup", "AXInvalid", "AXRequired", kAXURLAttribute, "AXElementBusy", kAXChildrenAttribute] as [String]
    let el: AXUIElement
    let role, subrole: String
    let frame: CGRect?
    let name: String?                 // title, description, help or placeholder
    let value: AnyObject?
    let enabled, selected, popup, invalid, required, busy, late: Bool
    let expanded: Bool?
    let url: String?                  // where a link goes
    let children: [AXUIElement]

    init(_ e: AXUIElement) {
        var slow = false
        let v = AX.many(e, Node.keys, late: &slow)
        el = e; late = slow
        role = v[0] as? String ?? ""; subrole = v[1] as? String ?? ""
        frame = AX.rect(v[2], v[3])
        name = AX.text(v[4]) ?? AX.text(v[5]) ?? AX.text(v[6]) ?? AX.text(v[7])
        value = v[8]
        enabled = (v[9] as? NSNumber)?.boolValue ?? true
        expanded = (v[10] as? NSNumber)?.boolValue
        selected = (v[11] as? NSNumber)?.boolValue ?? false
        popup = (v[12] as? NSNumber)?.boolValue ?? false
        invalid = !["false", "0", ""].contains(v[13].map { "\($0)" } ?? "")
        required = (v[14] as? NSNumber)?.boolValue ?? false
        url = (v[15] as? URL)?.absoluteString
        busy = (v[16] as? NSNumber)?.boolValue ?? false
        children = v[17] as? [AXUIElement] ?? []
    }
}

/// Walks part of the tree and keeps what is worth telling the model, with the boxes (rows, cards, dialogs) it is in.
final class Walker {
    private(set) var items: [Item] = []
    private(set) var above: [AXUIElement] = [], below: [AXUIElement] = []     // parts of the page that are scrolled away
    private(set) var page: (el: AXUIElement, frame: CGRect, url: String?)?    // the largest web page
    private(set) var view: CGRect?                                            // the part of the screen it shows in
    private(set) var focusedId: Int?
    private(set) var full = false                                             // stopped early: more than it may keep
    private(set) var late = false                                             // the app was too busy to tell everything in time
    private var spans: [Range<Int>] = []                                      // the items inside each box
    private var chains: [[Int]] = []                                          // per item: its boxes, outermost first
    private var chain: [Int] = []
    private var links: [Int: String] = [:]                                    // index of a link: where it goes
    private var dialogBox: Int?, pageBox: Int?, pageRoot: Int?                 // pageRoot: the window around the page
    fileprivate(set) var busy = false                                         // part of it is still loading: a spinner, "Loading…"
    private var visited = 0
    private let pid: pid_t, focused: AXUIElement?, limit: Int, end: Date

    init(_ app: NSRunningApplication, focused: AXUIElement? = nil, limit: Int, seconds: TimeInterval) {
        pid = app.processIdentifier; self.focused = focused; self.limit = limit; end = Date().addingTimeInterval(seconds)
    }

    /// With a clip only what is visible is kept; without one, everything.
    func walk(_ e: AXUIElement, clip: CGRect?, depth: Int = 0, scrolls: Bool = false) {
        if depth > 60 { return }
        if visited > 12000 || items.count >= limit { full = true; return }
        if Date() > end { late = true; busy = true; return }
        visited += 1
        let n = Node(e)
        if n.late { late = true; busy = true; return }
        if let clip, let r = n.frame, r.width > 0, r.height > 0, !r.intersects(clip) {
            if scrolls, above.count + below.count < 120 { if r.minY >= clip.maxY { below.append(e) } else if r.maxY <= clip.minY { above.append(e) } }
            return
        }
        let box = spans.count
        spans.append(items.count..<items.count); chain.append(box)
        if n.busy { busy = true }
        if n.role == "AXWebArea", let r = n.frame, r.width * r.height > (page.map { $0.frame.width * $0.frame.height } ?? -1) { page = (e, r, n.url); pageBox = box; pageRoot = chain.first; view = clip.map { $0.intersection(r) } }
        if depth > 0, ["AXApplicationDialog", "AXApplicationAlertDialog", "AXDialog"].contains(n.subrole) || n.role == "AXSheet" { dialogBox = box }
        if let it = read(n) { keep(it, link: n.role == "AXLink" ? n.url : nil) }
        // scroll areas clip their children, so rows that are scrolled away don't leak in
        let area = n.role == "AXScrollArea"
        let inner = area ? clip.map { c in n.frame.map { $0.intersection(c) } ?? c } : clip
        // a table lists its cells once more by column, and web tables their header, too: the rows are enough
        var parts = n.children
        if n.role == "AXTable" || n.role == "AXOutline", let j = parts.firstIndex(where: { AX.role($0) == "AXColumn" }) {
            parts = page != nil ? Array(parts[..<j]) : parts.filter { AX.role($0) != "AXColumn" }
        }
        for k in parts { walk(k, clip: inner, depth: depth + 1, scrolls: scrolls || area || n.role == "AXWebArea") }
        chain.removeLast()
        spans[box] = spans[box].lowerBound..<items.count
    }

    private static func clean(_ s: String?, _ max: Int = 70) -> String {
        guard let s else { return "" }
        return String(AX.plain(s).replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\"", with: "'").trimmingCharacters(in: .whitespacesAndNewlines).prefix(max))
    }

    private func read(_ n: Node) -> Item? {
        guard var role = Screen.keepRoles[n.role], let r = n.frame, r.width >= 2, r.height >= 2 else { return nil }
        var label = Walker.clean(n.name), marks: [String] = []
        let number = n.value as? NSNumber, on = number?.intValue == 1
        var value = number == nil ? Walker.clean(n.value as? String) : ""
        if n.subrole == "AXTabButton" { role = "tab"; if on || n.selected { marks.append("selected") } }
        else if role == "check" || role == "radio" { marks.append(on ? "on" : number?.intValue == 2 ? "mixed" : "off") }
        if role == "select", value.isEmpty { role = "menu" }                  // a button that opens a menu, not a list with a choice
        if n.subrole == "AXSecureTextField" { role = "password"; value = "" }
        if role == "slider" || role == "stepper" { value = Walker.clean(AX.str(n.el, kAXValueDescriptionAttribute)); if value.isEmpty { value = number.map { "\($0)" } ?? "" } }
        if role == "date" { value = Walker.clean(Screen.dateText(n.el, n.value)) }
        if role == "textarea", label.isEmpty, !value.isEmpty, !AX.settable(n.el, kAXValueAttribute) { role = "text" }      // what a browser dialog says
        if role == "busy" {                                                   // a spinner; a bar that says how far it is isn't one
            if (number?.doubleValue ?? 0) > 0 { role = "text"; label += (label.isEmpty ? "" : " ") + "\(number!)" } else { busy = true; if label.isEmpty { label = "loading" } }
        } else if role == "text", value.count < 24, value.lowercased().hasPrefix("loading") || value.hasPrefix("جاري التحميل") || value.hasPrefix("يتم التحميل") { busy = true }
        let field = Screen.fields.contains(role)
        if !field { if label.isEmpty { label = value }; if value == label || role == "text" { value = "" } }
        if n.role == "AXButton", let own = Screen.windowButtons[n.subrole] { label = own }
        // icon-only web buttons: name them from the icon's CSS classes (lucide-zoom-in, fa-plus, …)
        if label.isEmpty, ["btn", "link", "menu", "check"].contains(role) {
            label = "icon" + ((Screen.iconName(n.el) ?? Screen.learnedName(pid, n.el, page?.url, CGPoint(x: r.midX, y: r.midY))).map { ":" + $0 } ?? "")
        }
        // photos without alt text still matter (documents, galleries): keep the big ones
        if label.isEmpty, ["text", "img", "row", "cell", "h", "mitem"].contains(role), !(role == "img" && r.width >= 48 && r.height >= 48) { return nil }
        if !Screen.passive.contains(role) {
            if !n.enabled { marks.append("disabled") }
            if n.expanded == true { marks.append("open") } else if n.expanded == false, role == "toggle" || role == "menu" { marks.append("closed") }
        }
        if n.selected, ["row", "cell", "text", "mitem", "img"].contains(role) { marks.append("selected") }
        if field { if n.invalid { marks.append("invalid") }; if n.required, value.isEmpty { marks.append("required") } }
        return Item(id: items.count + 1, role: role, label: label, value: value, marks: marks, rect: r, el: n.el)
    }

    /// Skips what says nothing new: the text inside a heading or link of the same name, the caption of a control that has
    /// that name itself, a second link to the same address, and text a neighbour already contains.
    private func keep(_ it: Item, link: String? = nil) {
        let isFocused = focused.map { CFEqual($0, it.el) } ?? false
        let passive = Screen.passive.contains(it.role)
        if !it.label.isEmpty, !it.label.hasPrefix("icon"), let j = items.indices.suffix(4).last(where: { k in
            let o = items[k]
            guard o.label == it.label else { return false }
            if link != nil, links[k] == link { return true }
            if o.rect.insetBy(dx: -3, dy: -3).contains(it.rect) || it.rect.insetBy(dx: -3, dy: -3).contains(o.rect) { return true }
            // the gaps between them, below 0 where they overlap: a caption is in the same row, or close to its field
            let dx = max(o.rect.minX, it.rect.minX) - min(o.rect.maxX, it.rect.maxX), dy = max(o.rect.minY, it.rect.minY) - min(o.rect.maxY, it.rect.maxY)
            return passive != Screen.passive.contains(o.role) && (abs(o.rect.midY - it.rect.midY) < 8 || dy < 16 && dx < 60)
        }) {
            if !passive, Screen.passive.contains(items[j].role) {                            // the control stays
                items[j] = Item(id: j + 1, role: it.role, label: it.label, value: it.value, marks: it.marks, rect: it.rect, el: it.el)
                chains[j] = chain; links[j] = link
                if isFocused { focusedId = j + 1 }
            }
            return
        }
        if it.role == "text", items.suffix(3).contains(where: {
            $0.label.count > it.label.count && (it.label.count > 2 || !Screen.passive.contains($0.role)) && $0.label.contains(it.label)
                && $0.rect.insetBy(dx: -3, dy: -3).contains(it.rect) }) { return }
        // pages draw "52°" or "Humidity: 50%" in pieces: put them together again, and leave out what only separates
        if it.role == "text" {
            if let i = items.indices.last, items[i].role == "text", items[i].label.count + it.label.count < 90, !items[i].label.contains(where: \.isLetter) || !it.label.contains(where: \.isLetter) {
                let a = items[i].rect, b = it.rect, gap = max(a.minX, b.minX) - min(a.maxX, b.maxX), tall = max(a.height, b.height)
                if abs(a.midY - b.midY) < tall / 2, gap > -3, gap < max(6, tall * 0.3) {
                    items[i].label += (gap > 1.5 ? " " : "") + it.label
                    items[i].rect = a.union(b)
                    return
                }
            }
            if it.label.allSatisfy({ " |()[]·•›»/:,;-–—".contains($0) }) { return }
        }
        // a field inside a nameless one: the inner one is the one to type into
        if Screen.typed.contains(it.role), !it.label.isEmpty, let i = items.indices.last, items[i].label.isEmpty, Screen.typed.contains(items[i].role),
           items[i].rect.insetBy(dx: -3, dy: -3).contains(it.rect) {
            items[i] = Item(id: i + 1, role: it.role, label: it.label, value: it.value, marks: it.marks, rect: it.rect, el: it.el)
            chains[i] = chain
            if isFocused { focusedId = i + 1 }
            return
        }
        // a button inside a button of the same size is the same button (Safari's toolbar has three on top of each other)
        if !passive, let o = items.last, !Screen.passive.contains(o.role), let box = chains.last?.last, chain.contains(box),
           hypot(o.center.x - it.center.x, o.center.y - it.center.y) < 5, abs(o.rect.width - it.rect.width) < 12, !Screen.fields.contains(it.role) { return }
        links[items.count] = link
        items.append(it); chains.append(chain)
        if isFocused { focusedId = items.count }
    }

    // MARK: rows, cards and dialogs

    /// After the walk: tell look-alikes apart by the row or card they are in, and name photos after their caption.
    func finish() {
        var same: [String: [Int]] = [:]
        for (i, it) in items.enumerated() where !Screen.passive.contains(it.role) && it.role != "mbar" { same[it.role + it.label, default: []].append(i) }
        var count: [String: Int] = [:]
        for it in items where ["text", "h", "link"].contains(it.role) { count[it.label, default: 0] += 1 }
        for group in same.values where group.count > 1 || items[group[0]].label.isEmpty || items[group[0]].label == "icon" {
            let between = zip(group, group.dropFirst()).filter { a, b in items[a..<b].contains { $0.role == "h" && $0.label.contains(where: \.isLetter) } }
            let all = Set(group), headed = between.count * 2 >= group.count - 1, places = group.map { place($0, all, count, headed) }
            if group.count > 1, Set(places).count == 1 { continue }           // it says nothing new
            for (i, p) in zip(group, places) { items[i].place = p }
        }
        for (i, it) in items.enumerated() where it.role == "img" && it.label.isEmpty {
            let cap = items.filter { c in
                (c.role == "text" || c.role == "h") && !c.label.isEmpty && c.rect.maxX > it.rect.minX && c.rect.minX < it.rect.maxX
                    && ((it.rect.minY - c.rect.maxY) > -4 && (it.rect.minY - c.rect.maxY) < 70
                        || (c.rect.minY - it.rect.maxY) > -4 && (c.rect.minY - it.rect.maxY) < 40)
            }.min { abs($0.rect.midY - it.rect.midY) < abs($1.rect.midY - it.rect.midY) }
            items[i].label = "photo \(Int(it.rect.width))x\(Int(it.rect.height))" + (cap.map { " · \($0.label.prefix(40))" } ?? "")
        }
    }

    private func place(_ i: Int, _ lookAlikes: Set<Int>, _ count: [String: Int], _ headed: Bool) -> String {
        var texts = ""
        for box in chains[i].reversed() {                                     // from the smallest box outwards, up to the next look-alike
            let inside = spans[box]
            if inside.count > 60 || inside.contains(where: { $0 != i && lookAlikes.contains($0) }) { break }
            let near = inside.filter { $0 != i && items[$0].label.count > 1 && items[$0].label != items[i].label && !items[$0].label.hasPrefix("icon") }.map { items[$0] }
            if let h = near.first(where: { $0.role == "h" }) ?? near.first(where: { $0.role == "link" && $0.label.first?.isLetter == true }) { return String(h.label.prefix(40)) }      // not "1 of 5 stars"
            let t = near.filter { $0.role == "text" }.map(\.label)
            if texts.isEmpty, let first = t.first ?? near.first?.label {
                texts = first.count <= 12 && t.count > 1 ? first + " " + t[1] : first                       // "#1042 Dana Rahal"
            }
        }
        if texts.contains(where: \.isLetter) { return String(texts.prefix(40)) }
        // Safari leaves most boxes out, so a card is often just what stands before its button, back to the button of the card before.
        // The first card has none before it: it is as long as the shortest of the others.
        let icon = items[i].label.isEmpty || items[i].label.hasPrefix("icon"), all = lookAlikes.sorted()
        let back = icon ? 6 : i == all.first ? min(25, zip(all, all.dropFirst()).map { $1 - $0 }.min() ?? 7) - 1 : 25
        var before: [Item] = []
        for j in stride(from: i - 1, through: max(0, i - back), by: -1) {
            if lookAlikes.contains(j) { break }
            if ["text", "h", "link"].contains(items[j].role), items[j].label.count > 1 { before.append(items[j]) }
        }
        // Its title stands on this card alone, and is no price or date: a heading, if the cards have their own, or the link in the largest
        // letters (a very tall one is a picture), or the largest text. An icon belongs to what is right beside it.
        func isTitle(_ o: Item) -> Bool {
            let others = count[o.label, default: 0] - before.filter { $0.label == o.label }.count
            return o.label.first?.isLetter == true && o.label.filter(\.isLetter).count > o.label.filter(\.isNumber).count && others < min(2, all.count - 1)
        }
        let told = icon ? [] : before.filter(isTitle), links = told.filter { $0.role == "link" }, lines = links.filter { $0.rect.height < 80 }, tallest = lines.map(\.rect.height).max() ?? 0
        let heading = headed ? told.first(where: { $0.role == "h" }) : nil, link = lines.first(where: { $0.rect.height > tallest - 2 }) ?? links.first
        let title = heading ?? link ?? told.filter { $0.role == "text" }.max(by: { $0.letters < $1.letters })
        let best = title ?? before.first { $0.label.contains(where: \.isLetter) } ?? before.first
        return String((best?.label ?? texts).prefix(40))
    }

    /// How much of the web page there is; nil without a page.
    var pageCount: Int? { pageBox.map { spans[$0].count } }
    /// Whether the item with this index is part of the browser itself: its window without the page, or its menu bar.
    func isChrome(_ i: Int) -> Bool {
        guard let pageBox else { return false }
        return items[i].role == "mbar" || chains[i].first == pageRoot && !chains[i].contains(pageBox)
    }

    /// Whether an item belongs to the web page, not to the browser around it. One that is not on the map was found in the page.
    func isInPage(_ it: Item) -> Bool {
        guard let i = items.firstIndex(where: { CFEqual($0.el, it.el) }) else { return true }
        return pageBox.map { chains[i].contains($0) } ?? false
    }

    /// The dialog in front, by name; nil when there is none.
    var dialog: String? {
        guard let box = dialogBox, !spans[box].isEmpty else { return nil }
        let inside = items[spans[box]]
        return (inside.first { $0.role == "h" } ?? inside.first { $0.role == "text" } ?? inside.first)?.label
    }
    /// Everything the open dialog says, when `it` stands in it (nil: nothing particular is meant).
    func dialogText(around it: Item?) -> String? {
        guard let box = dialogBox, !spans[box].isEmpty, it.map({ it in items[spans[box]].contains { CFEqual($0.el, it.el) } }) ?? true else { return nil }
        return items[spans[box]].filter { $0.role == "h" || $0.role == "text" }.map(\.label).joined(separator: " ")
    }

    /// What is called `near` or stands in a row or card of that name. Where something has just this name, it is meant: with an
    /// Orbit Mouse on the page, «Orbit Mouse» isn't the Orbit Mouse Pro.
    func homes(_ near: String) -> [Int] {
        func low(_ s: String) -> String { s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        func letters(_ s: String) -> String { s.lowercased().filter(\.isLetter) }
        let fits = items.indices.filter { low(items[$0].label).contains(low(near)) || low(items[$0].place).contains(low(near)) }, name = letters(near)
        let exact = name.isEmpty ? [] : fits.filter { letters(items[$0].label) == name || letters(items[$0].place) == name }
        return exact.isEmpty ? fits : exact
    }

    /// The item called `label`; with `near`, the one in the same row or card as that text (or right beside it).
    func pick(_ label: String, near: String? = nil) -> Item? {
        func low(_ s: String) -> String { s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        func rank(_ it: Item) -> Int? {
            let l = low(it.label), w = low(label)
            let r = l == w || l == "icon:" + w || low(it.label + "=" + it.value) == w ? 0 : l.hasPrefix(w) ? 2 : l.contains(w) ? 4 : nil
            return r.map { $0 + (Screen.passive.contains(it.role) ? 1 : 0) }
        }
        let ranked = items.indices.compactMap { i in rank(items[i]).map { (i, $0) } }
        guard let best = ranked.map(\.1).min() else { return nil }
        guard let near, !near.isEmpty else { return items[ranked.first { $0.1 == best }!.0] }
        let homes = self.homes(near)
        guard !homes.isEmpty else { return nil }
        // the smallest box that holds both of them wins: a row before the table, a card before the page
        func distance(_ i: Int) -> Int {
            if homes.contains(i) { return 0 }
            for box in chains[i].reversed() where homes.contains(where: { spans[box].contains($0) }) { return spans[box].count }
            return Int.max
        }
        let close = ranked.filter { $0.1 - best < 2 }.map(\.0).filter { !homes.contains($0) || low(items[$0].place).contains(low(near)) }
        return close.min { (distance($0), abs($0 - homes[0])) < (distance($1), abs($1 - homes[0])) }.map { items[$0] }
    }
}

enum Screen {
    static let ownPID = ProcessInfo.processInfo.processIdentifier

    /// The app the user is looking at: the front-most normal window that isn't ours.
    static func targetApp() -> NSRunningApplication? {
        if let forced = Config.env["MOUSIFY_TARGET"],
           let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == forced }) { return app }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID,
           front.activationPolicy == .regular { return front }
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in info where (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular else { continue }
            if let b = w[kCGWindowBounds as String] as? [String: Any], (b["Width"] as? Double ?? 0) < 120 { continue }
            return app
        }
        return nil
    }

    static let keepRoles: [String: String] = [
        "AXButton": "btn", "AXLink": "link", "AXTextField": "input", "AXTextArea": "textarea", "AXCheckBox": "check",
        "AXRadioButton": "radio", "AXPopUpButton": "select", "AXMenuButton": "menu", "AXComboBox": "combo", "AXTab": "tab",
        "AXSlider": "slider", "AXMenuBarItem": "mbar", "AXMenuItem": "mitem", "AXCell": "cell", "AXSearchField": "search",
        "AXStaticText": "text", "AXHeading": "h", "AXImage": "img", "AXRow": "row", "AXDisclosureTriangle": "toggle",
        "AXIncrementor": "stepper", "AXColorWell": "color", "AXDockItem": "dock", "AXDateField": "date", "AXTimeField": "date", "AXDateTimeArea": "date",
        "AXProgressIndicator": "busy", "AXBusyIndicator": "busy",
    ]
    static let windowButtons = ["AXCloseButton": "close window", "AXMinimizeButton": "minimize window", "AXFullScreenButton": "full screen", "AXZoomButton": "zoom window"]
    static let pressable: Set<String> = ["btn", "link", "check", "radio", "select", "menu", "tab", "mbar", "mitem", "toggle", "combo"]
    static let fields: Set<String> = ["input", "textarea", "search", "combo", "select", "slider", "stepper", "date", "password"]   // they hold a value
    /// Roles that text is typed into.
    static let typed: Set<String> = ["input", "search", "textarea", "combo"]
    static let passive: Set<String> = ["text", "img", "h", "row", "cell", "busy"]
    static let maxItems = 320
    /// Unnamed icons whose effect we saw, or that were recognised on a picture: shown with that name from then on. It is the
    /// same icon when it is the same element, or sits at the same place of the same page.
    private static var learned: [(pid: pid_t, el: AXUIElement, url: String?, at: CGPoint, name: String)] = []
    private static let learnedLock = NSLock()
    static func learn(_ it: Item, in m: ScreenMap, name: String) {
        let name = String(name.lowercased().replacingOccurrences(of: "\"", with: "").prefix(24))
        learnedLock.lock(); defer { learnedLock.unlock() }
        learned.append((m.app.processIdentifier, it.el, m.url, it.center, name)); if learned.count > 60 { learned.removeFirst() }
    }
    static func learnedName(_ pid: pid_t, _ e: AXUIElement, _ url: String?, _ p: CGPoint) -> String? {
        learnedLock.lock(); defer { learnedLock.unlock() }
        return learned.last { $0.pid == pid && (CFEqual($0.el, e) || $0.url == url && hypot($0.at.x - p.x, $0.at.y - p.y) < 12) }?.name
    }

    /// What is on screen now. The first look at a page can come back empty: WebKit builds its accessibility tree only
    /// once somebody asks for it. So in a browser, wait for the page to appear before saying what is there.
    static func build(_ app: NSRunningApplication) -> ScreenMap {
        var m = look(app)
        if Browser.isOne(app), m.tree.page == nil, firstLook(app) {
            let end = Date().addingTimeInterval(4)
            while m.tree.page == nil, Date() < end { usleep(100_000); m = look(app) }
            Log.d("  first look at \(app.localizedName ?? "the browser"): \(m.tree.page == nil ? "no page" : "page is there")")
        }
        return m
    }
    private static var lookedAt = Set<pid_t>()
    private static func firstLook(_ app: NSRunningApplication) -> Bool {
        learnedLock.lock(); defer { learnedLock.unlock() }
        return lookedAt.insert(app.processIdentifier).inserted
    }

    private static func look(_ app: NSRunningApplication) -> ScreenMap {
        let t0 = Date()
        let ax = AX.appElement(app)
        let screens = NSScreen.screens.reduce(CGRect.null) { $0.union(axRect($1.frame)) }
        let tree = Walker(app, focused: AX.attr(ax, kAXFocusedUIElementAttribute).map { $0 as! AXUIElement }, limit: maxItems, seconds: 3)
        let windows = (AX.attr(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        let win = AX.attr(ax, kAXFocusedWindowAttribute).map { $0 as! AXUIElement } ?? windows.first
        var header = "SCREEN app=\(app.localizedName ?? "?")", url: String?
        if let win {
            if let t = AX.str(win, kAXTitleAttribute) { header += " window=\"\(t.prefix(80))\"" }
            tree.walk(win, clip: screens)
            // sheets, popovers and menus that live in their own windows (e.g. open popup menus)
            for w in windows where !CFEqual(w, win) && AX.str(w, kAXSubroleAttribute) != "AXStandardWindow" { tree.walk(w, clip: screens) }
            var loading = tree.late
            if let page = tree.page, let u = page.url {
                url = u
                header += " url=\(u.prefix(150))"
                loading = loading || tree.busy || (AX.attr(page.el, "AXLoaded") as? Bool) == false
            } else if tree.page == nil, Browser.isOne(app), tree.items.contains(where: { Screen.fields.contains($0.role) && $0.value.contains("://") }) {
                loading = true; tree.busy = true                              // an address, but its page is not there yet
            }
            if loading { header += " (still loading)" }
        }
        if let mb = AX.attr(ax, kAXMenuBarAttribute) { tree.walk(mb as! AXUIElement, clip: screens) }
        tree.finish()
        if tree.full { header += " (truncated)" }
        if let d = tree.dialog { header += " dialog=\"\(d.prefix(60))\"" }
        if let f = tree.focusedId { header += " focus=\(f)" }
        return ScreenMap(app: app, tree: tree, text: header + "\n" + tree.items.map(\.line).joined(separator: "\n"),
                         buildMs: Int(Date().timeIntervalSince(t0) * 1000), url: url)
    }

    /// The headings and controls of the page that are scrolled away, in a line or two, so the model knows they exist.
    static func glance(_ m: ScreenMap) -> String {
        func names(_ parts: [AXUIElement]) -> String {
            let t = Walker(m.app, limit: 200, seconds: 0.15)
            for p in parts { t.walk(p, clip: nil) }
            t.finish()
            let all = t.items.filter { ($0.role == "h" || !passive.contains($0.role)) && !$0.label.isEmpty && $0.label != "icon" }.map(\.name)
            if all.isEmpty { return t.items.isEmpty ? "" : "only text" }
            let next = all.dropFirst(24).first { $0.range(of: Agent.goesOn, options: .regularExpression) != nil }        // that the list has another page is worth knowing
            return (all.prefix(24) + (next.map { ["…", $0] } ?? [])).joined(separator: ", ") + (all.count > 24 || t.full ? ", …" : "")
        }
        let up = names(m.tree.above), down = names(m.tree.below)
        return (up.isEmpty ? "" : "\nABOVE (scrolled away): " + up) + (down.isEmpty ? "" : "\nBELOW (scrolled away): " + down)
    }

    /// An element anywhere in the window or page, also where it is scrolled out of view.
    static func find(_ app: NSRunningApplication, _ label: String, near: String?) -> Item? {
        guard let win = AX.window(app) else { return nil }
        let t = Walker(app, limit: 3000, seconds: 1.5)
        t.walk(AX.webArea(in: win) ?? win, clip: nil)
        t.finish()
        return t.pick(label, near: near)
    }

    /// Scrolls an item of the page into view if it isn't, and reads where it is now. nil: it no longer exists.
    static func reveal(_ it: Item, in m: ScreenMap) -> Item? {
        guard let r = AX.frame(it.el) else { return nil }
        var now = it; now.rect = r
        guard let view = m.tree.view, !view.contains(now.center), m.tree.isInPage(it) else { return now }
        AXUIElementPerformAction(it.el, "AXScrollToVisible" as CFString)
        usleep(220_000)
        now.rect = AX.frame(it.el) ?? r
        return now
    }

    static func isWeb(_ e: AXUIElement) -> Bool { AX.attr(e, "AXDOMClassList") != nil }
    /// What a date field holds, written the way type_text takes it. Web pages have no time zone: what they show is the UTC time.
    static func dateText(_ e: AXUIElement, _ v: AnyObject?) -> String {
        guard let d = v as? Date else { return v as? String ?? "" }
        let t = d.timeIntervalSince1970, web = isWeb(e)
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = web ? TimeZone(identifier: "UTC") : .current
        f.dateFormat = web && abs(t) < 86400 ? "HH:mm" : web && t.truncatingRemainder(dividingBy: 86400) == 0 ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }

    /// A readable name for an icon-only control, from the CSS classes of it and its first few descendants
    /// (web pages only: AXDOMClassList). "lucide lucide-zoom-in" → "zoom-in", "fa-solid fa-plus" → "plus".
    static func iconName(_ e: AXUIElement) -> String? {
        let sets = ["lucide-", "fa-", "bi-", "icon-", "mdi-", "ri-", "tabler-", "heroicon-", "ph-", "feather-", "glyphicon-", "material-icons-"]
        let skip: Set<String> = ["solid", "regular", "light", "lg", "sm", "xs", "xl", "2x", "fw", "outline", "filled", "only", "small", "large", "primary", "secondary"]
        var queue: [(AXUIElement, Int)] = [(e, 0)]; var seen = 0
        while let (n, d) = queue.first, seen < 12 {
            queue.removeFirst(); seen += 1
            let classes = (AX.attr(n, "AXDOMClassList") as? [String]) ?? []
            for c in classes {
                let low = c.lowercased()
                if let p = sets.first(where: { low.hasPrefix($0) }) {
                    let name = String(low.dropFirst(p.count))
                    if !name.isEmpty, !skip.contains(name), !dull.contains(name) { return name }
                }
            }
            if let id = AX.str(n, "AXDOMIdentifier"), let name = saying(id) { return name }
            if let c = classes.first(where: does) { return c.lowercased() == "x" ? "close" : c.lowercased() }
            if d < 3 { for k in AX.kids(n) { queue.append((k, d + 1)) } }
        }
        return nil
    }
    private static let dull: Set<String> = ["btn", "button", "icon", "link", "item", "div", "img", "svg", "wrapper", "container", "radix", "react", "mui", "headlessui", "ember"]
    /// The words in an id or a class: "closeBtn", "close-btn" → close, btn.
    private static func words(_ s: String) -> [String] {
        s.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
    }
    /// An id that says something about its element: "zoomIn", "up_51006486" → "up". Not one that a program made up: "radix-_r_b_", "kupr9ern7ry_2fro5wxd".
    static func saying(_ id: String) -> String? {
        guard id.count < 30, words(id).contains(where: { ($0.count > 2 || $0 == "up") && !dull.contains($0) }), id.range(of: "[a-zA-Z][0-9]+[a-zA-Z]+[0-9]+[a-zA-Z]", options: .regularExpression) == nil else { return nil }
        return id.replacingOccurrences(of: "[-_:]*[0-9]+$", with: "", options: .regularExpression)
    }
    /// A class that says what its control does ("x", "close-btn", "zoomIn"), not only how it looks ("text-right", "btn-group", "bg-background").
    static func does(_ c: String) -> Bool {
        let deeds = ["zoom", "plus", "minus", "close", "delete", "remove", "add", "edit", "next", "prev", "back", "left", "right", "up", "down", "download", "upload", "search", "menu",
                     "more", "rotate", "reset", "fullscreen", "play", "pause", "copy", "share", "send", "save"]
        let all = words(c)
        if c.count > 24 || c.contains(":") || all.contains(where: { ["text", "float", "pull", "border", "margin", "padding", "align", "justify", "rounded", "dropdown"].contains($0) }) { return false }
        return all == ["x"] || all.contains { w in deeds.contains { $0 == w || $0.count > 4 && (w.hasPrefix($0) || w.hasSuffix($0)) } }
    }

    /// After a click/Enter in a browser: wait for navigation to start and the page to finish loading (max `timeout` s).
    static func waitForPage(_ app: NSRunningApplication, previousURL: String?, timeout: TimeInterval = 6) {
        let start = Date(); var sawChange = false
        while Date().timeIntervalSince(start) < timeout {
            guard let win = AX.window(app), let web = AX.webArea(in: win) else { return }   // not a browser
            let loaded = (AX.attr(web, "AXLoaded") as? Bool) ?? true
            let url = (AX.attr(web, "AXURL") as? URL)?.absoluteString
            let t = Date().timeIntervalSince(start)
            if !loaded || url != previousURL { sawChange = true }
            if sawChange && loaded && t > 0.25 { return }
            if !sawChange && t > 0.9 { return }      // nothing is navigating (in-page action)
            usleep(100_000)
        }
    }

    /// Full readable text of the window (including what's scrolled off-screen), for reading docs/pages/emails.
    /// Fields, lists and switches come with what they are set to.
    static func readPage(_ app: NSRunningApplication, limit: Int = 24000) -> String {
        guard let win = AX.window(app) else { return "(no window)" }
        let root = AX.webArea(in: win) ?? win
        var out = "", lastY: CGFloat = -1, nodes = 0, pending = ""
        let end = Date().addingTimeInterval(4)
        func add(_ s: String, newline: Bool) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, out.count < limit else { return }
            if out.isEmpty { out = pending + t }
            else if newline || !pending.isEmpty { if !out.hasSuffix("\n") { out += "\n" }; out += pending + t }
            else { if !out.hasSuffix(" "), !out.hasSuffix("\n") { out += " " }; out += t }
            pending = ""
        }
        func walk(_ e: AXUIElement, _ d: Int) {
            if d > 80 || nodes > 20000 || out.count >= limit || Date() > end { return }
            nodes += 1
            let n = Node(e), y = n.frame?.minY ?? lastY, value = AX.text(n.value)
            switch n.role {
            case "AXStaticText":
                add(value ?? n.name ?? "", newline: abs(y - lastY) > 6); lastY = y
                return
            case "AXHeading":
                if let t = n.name { add("## " + t, newline: true); out += "\n"; lastY = -1; return }
                pending = "## "; lastY = -1
            case "AXTextArea", "AXTextField", "AXComboBox", "AXPopUpButton":
                if n.subrole == "AXSecureTextField" { return }
                if let value { add((n.name.map { $0 == value ? "" : $0 + ": " } ?? "") + value, newline: true); return }
            case "AXCheckBox", "AXRadioButton":
                if let t = n.name { add(((n.value as? NSNumber)?.intValue == 1 ? "[on] " : "[off] ") + t, newline: abs(y - lastY) > 6); lastY = y; return }
            case "AXSlider":
                if let t = n.name { add("\(t): \(AX.str(e, kAXValueDescriptionAttribute) ?? (n.value as? NSNumber).map { "\($0)" } ?? "")", newline: true); return }
            case "AXImage":
                if let t = n.name { add("[image: \(t)]", newline: false) }
            default: break
            }
            for k in n.children { walk(k, d + 1) }
            if n.role == "AXHeading" || n.role == "AXParagraph" || n.role == "AXRow" || n.role == "AXListItem" || (n.role == "AXGroup" && d < 6) {
                if !out.isEmpty, !out.hasSuffix("\n") { out += "\n" }; lastY = -1; pending = ""
            }
        }
        walk(root, 0)
        if out.count >= limit || Date() > end { out += "\n…(truncated)" }
        return out.isEmpty ? "(no readable text)" : out
    }

    /// Element whose text contains `query`, preferring one that's currently off-screen (that's why we scroll).
    static func findText(_ app: NSRunningApplication, _ query: String) -> AXUIElement? {
        guard let win = AX.window(app) else { return nil }
        let root = AX.webArea(in: win) ?? win
        let view = AX.frame(root).map { $0.intersection(axRect(NSScreen.main?.frame ?? .zero)) } ?? .zero
        let q = query.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var visible: AXUIElement?; var hidden: AXUIElement?; var nodes = 0
        func walk(_ e: AXUIElement, _ d: Int) {
            if d > 80 || nodes > 20000 || hidden != nil { return }
            nodes += 1
            let role = AX.role(e)
            if role == "AXStaticText" || role == "AXHeading" || role == "AXLink" || role == "AXCell" {
                let t = [AX.str(e, kAXValueAttribute), AX.str(e, kAXTitleAttribute), AX.str(e, kAXDescriptionAttribute)]
                    .compactMap { $0 }.joined(separator: " ").lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !t.isEmpty, t.contains(q) {
                    let f = AX.frame(e) ?? .zero
                    let onScreen = f.height > 2 && view.contains(CGPoint(x: f.midX, y: f.midY))
                    if onScreen { visible = visible ?? e } else { hidden = e }
                    return
                }
            }
            for k in AX.kids(e) { walk(k, d + 1) }
        }
        walk(root, 0)
        return hidden ?? visible
    }

    /// Converts a Cocoa (bottom-left origin) rect into AX/CG global coordinates (top-left origin).
    static func axRect(_ r: CGRect) -> CGRect {
        let h = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }
}
