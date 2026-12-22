import AppKit
import ApplicationServices
import Carbon

/// Performs actions without taking the user's mouse: Accessibility actions first; when a real mouse click is
/// unavoidable the pointer is put back where it was once the task is over.
enum Actions {
    static let src: CGEventSource? = {
        let s = CGEventSource(stateID: .hidSystemState)
        s?.localEventsSuppressionInterval = 0
        return s
    }()

    static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
        "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
        "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36, "enter": 36, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "delete": 51, "backspace": 51, "escape": 53, "esc": 53, "forwarddelete": 117, "left": 123, "right": 124,
        "down": 125, "up": 126, "pageup": 116, "pagedown": 121, "home": 115, "end": 119,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
        "f11": 103, "f12": 111,
    ]

    /// Bring the target app forward (keyboard events go to the front app).
    static func activate(_ app: NSRunningApplication) {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { return }
        app.activate()
        for _ in 0..<15 {
            usleep(20_000)
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { break }
        }
        usleep(60_000)
    }

    // MARK: clicking

    /// Returns a description of what happened, "gone" when the page has just drawn it anew: at its place there may be something else
    /// now. `real` leaves Accessibility out and uses the mouse, for controls that only react to a pointer.
    static func click(_ it: Item, double: Bool = false, right: Bool = false, real: Bool = false) -> String {
        if !double && !right && !real {
            if Screen.pressable.contains(it.role) || it.role == "img" || it.role == "text" && isWebLinkish(it.el) {
                if axPress(it.el) { return "pressed" }
            }
            if it.role == "row" || it.role == "cell" {   // list rows: select without the mouse
                if AXUIElementSetAttributeValue(it.el, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success { return "selected" }
            }
        }
        if right, !real, AXUIElementPerformAction(it.el, kAXShowMenuAction as CFString) == .success { return "opened menu" }
        // Opening an item (Finder…): make it the ONLY selection first, or an earlier selection opens along with it.
        if double, selectOnly(it.el) {
            usleep(60_000)
            if pid(of: it.el).flatMap({ NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }) == "com.apple.finder" {
                _ = press("cmd+down"); return "opened (selected only this item)"
            }
        }
        guard let r = AX.frame(it.el) else { return "gone" }
        mouseClick(at: CGPoint(x: r.midX, y: r.midY), double: double, right: right)
        return double ? "double-clicked" : (right ? "right-clicked" : "clicked")
    }

    /// Press through Accessibility. An app that opens a menu or a dialog answers only once that is closed again, so running
    /// into the time limit means it worked: a second click would hit whatever just opened.
    private static func axPress(_ e: AXUIElement) -> Bool {
        let r = AXUIElementPerformAction(e, kAXPressAction as CFString)
        return r == .success || r == .cannotComplete
    }

    private static func isWebLinkish(_ e: AXUIElement) -> Bool {
        var names: CFArray?
        AXUIElementCopyActionNames(e, &names)
        return ((names as? [String]) ?? []).contains(kAXPressAction as String)
    }

    private static func pid(of e: AXUIElement) -> pid_t? { var p: pid_t = 0; return AXUIElementGetPid(e, &p) == .success ? p : nil }

    /// Select exactly this item in its list/outline/icon view (replacing any earlier selection), without the mouse.
    static func selectOnly(_ el: AXUIElement) -> Bool {
        var node: AXUIElement? = el
        for _ in 0..<6 {
            guard let n = node, let parent = AX.attr(n, kAXParentAttribute).map({ $0 as! AXUIElement }) else { return false }
            for key in [kAXSelectedRowsAttribute, kAXSelectedChildrenAttribute] {
                var settable: DarwinBoolean = false
                if AXUIElementIsAttributeSettable(parent, key as CFString, &settable) == .success, settable.boolValue,
                   AXUIElementSetAttributeValue(parent, key as CFString, [n] as CFArray) == .success {
                    return true
                }
            }
            node = parent
        }
        return false
    }

    /// Where the pointer was before we took it, and where we left it. It stays on what it clicked until the task ends:
    /// a menu that opens under the pointer closes as soon as the pointer leaves.
    private static var away: (from: CGPoint, at: CGPoint)?
    private static func park(at p: CGPoint) {
        away = (away?.from ?? CGEvent(source: nil)?.location ?? p, p)
    }
    /// Gives the pointer back, unless the user has taken it already.
    static func unpark() {
        guard let a = away else { return }
        away = nil
        guard let now = CGEvent(source: nil)?.location, hypot(now.x - a.at.x, now.y - a.at.y) < 4 else { return }
        CGWarpMouseCursorPosition(a.from)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// A real click at `p`.
    static func mouseClick(at p: CGPoint, double: Bool, right: Bool) {
        park(at: p)
        let (downT, upT, btn): (CGEventType, CGEventType, CGMouseButton) =
            right ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: btn)?.post(tap: .cghidEventTap)
        usleep(15_000)
        for n in (double ? [1, 2] : [1]) {
            for t in [downT, upT] {
                let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: btn)
                e?.flags = []                                  // never inherit a held modifier (cmd/shift would extend the selection)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                e?.post(tap: .cghidEventTap)
                usleep(12_000)
            }
        }
        usleep(25_000)
    }

    /// Press at `a`, move over to `b` in steps (pages only follow a pointer that really travels), let go there.
    static func drag(from a: CGPoint, to b: CGPoint) {
        park(at: b)
        func post(_ t: CGEventType, _ p: CGPoint, _ pause: useconds_t) {
            let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)
            e?.flags = []; e?.setIntegerValueField(.mouseEventClickState, value: 1); e?.post(tap: .cghidEventTap)
            usleep(pause)
        }
        post(.mouseMoved, a, 40_000)
        post(.leftMouseDown, a, 180_000)                       // some lists pick an item up only after a short hold
        for i in 1...24 {
            let t = CGFloat(i) / 24
            post(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), 14_000)
        }
        post(.leftMouseDragged, b, 160_000)
        post(.leftMouseUp, b, 60_000)
    }

    // MARK: typing

    /// What typing did: in words, what the field shows when that isn't simply the text, and why it failed.
    typealias Typed = (how: String, shows: String?, problem: String?)

    /// Focus `it` (or keep the current focus), then type. Single-line fields are replaced, text areas go on at their end
    /// unless `clear` empties them first. Lists, sliders and date fields are set to the value instead.
    static func type(_ text: String, into it: Item?, submit: Bool, clear: Bool = false) -> Typed {
        if let it, let r = set(text, on: it) { return r }
        let before = it.map { shown($0.el) }
        if let it { focus(it); makeRoom(in: it, clear: clear) }
        if text.isEmpty, it != nil { _ = press("delete") } else if !typeKeys(text) { typeUnicode(text) }
        var now = it.map { shown($0.el) }
        if let it, let old = before, now == old, old != text, !text.isEmpty {          // nothing arrived: click into it for real
            usleep(150_000)
            now = shown(it.el)
            if now == old {
                mouseClick(at: it.center, double: false, right: false)
                usleep(80_000)
                makeRoom(in: it, clear: clear)
                typeUnicode(text)
                now = shown(it.el)
            }
        }
        let enter = submit && !text.hasSuffix("=")       // "12*3=" already computes; Enter would repeat it (Calculator)
        if enter { _ = press("return") }
        let whole = now.map { $0.hasSuffix(text) || $0.isEmpty } ?? true
        return ((it.map { "typed into \($0.role) \"\($0.label)\"" } ?? "typed into focused field") + (enter ? " + Enter" : ""),
                whole ? nil : String(now!.suffix(80)), nil)
    }

    private static func shown(_ e: AXUIElement) -> String { AX.attr(e, kAXValueAttribute) as? String ?? "" }

    private static func focus(_ it: Item) {
        let ok = AXUIElementSetAttributeValue(it.el, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
        if !ok || !isFocused(it.el) {
            if !axPress(it.el) { mouseClick(at: it.center, double: false, right: false) }
        }
        usleep(60_000)
    }
    private static func makeRoom(in it: Item, clear: Bool) {
        if clear || ["input", "search", "combo"].contains(it.role) { _ = press("cmd+a") }
        else if it.role == "textarea", !shown(it.el).isEmpty { _ = press("cmd+down") } else { return }
        usleep(50_000)
    }

    // MARK: lists, sliders, dates

    /// These hold a value that is chosen, not typed. nil: `it` is an ordinary field.
    private static func set(_ text: String, on it: Item) -> Typed? {
        switch it.role {
        case "select": return choose(text, in: it)
        case "slider", "stepper": return slide(text, it)
        case "date": return pick(day: text, it)
        default: return nil
        }
    }

    /// Picks an option of a list by its name: opens the list and presses the item, as a hand would.
    private static func choose(_ want: String, in it: Item) -> Typed {
        func low(_ s: String) -> String { s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let role = AX.role(it.el)
        func now() -> String { let e = AX.inPlace(of: it.el, role: role, it.center); return shown(e).isEmpty ? AX.str(e, kAXTitleAttribute) ?? "" : shown(e) }
        if low(now()) == low(want) { return ("“\(now())” was chosen already", nil, nil) }
        guard axPress(it.el) else { return ("", nil, "this list does not open: click it") }
        var options: [(el: AXUIElement, name: String)] = []
        for _ in 0..<20 where options.isEmpty { usleep(60_000); options = menuItems(near: it.el) }
        func rank(_ s: String) -> Int? { let l = low(s), w = low(want); return l == w ? 0 : l.hasPrefix(w) ? 1 : l.contains(w) ? 2 : nil }
        let hits = options.compactMap { o in rank(o.name).map { (o, $0) } }.sorted { $0.1 < $1.1 }
        guard let hit = hits.first?.0 else {
            _ = press("escape")
            return ("", nil, options.isEmpty ? "the list opened but its options can't be read: type the first letters of the option and press return"
                    : "no option «\(want)». The options are: " + options.prefix(30).map(\.name).joined(separator: ", "))
        }
        _ = axPress(hit.el)
        usleep(250_000)
        let v = now()
        return ("chose “\(hit.name)” in \(it.name)", low(v) == low(hit.name) ? nil : v, nil)
    }

    /// The items of the menu that is open now: below the control itself, or in a window of its own.
    private static func menuItems(near e: AXUIElement) -> [(el: AXUIElement, name: String)] {
        var found: [(el: AXUIElement, name: String)] = [], seen = 0
        func walk(_ e: AXUIElement, _ d: Int, _ inMenu: Bool) {
            if d > 8 || seen > 1500 { return }
            seen += 1
            let role = AX.role(e)
            if role == "AXMenuBar" || role == "AXWebArea" { return }
            if role == "AXMenuItem", inMenu, let t = AX.str(e, kAXTitleAttribute) { found.append((e, t)); return }
            for k in AX.kids(e) { walk(k, d + 1, inMenu || role == "AXMenu") }
        }
        walk(e, 0, false)
        if found.isEmpty, let app = pid(of: e).map(AXUIElementCreateApplication) { walk(app, 0, false) }
        return found
    }

    /// "70", "70%", "1:05" (minutes and seconds) between the ends of a slider.
    static func amount(_ text: String, _ lo: Double, _ hi: Double) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ",", with: ".")
        if ["max", "maximum", "full"].contains(t) { return hi }
        if ["min", "minimum"].contains(t) { return lo }
        let parts = t.split(separator: ":").map { Double($0) }
        if parts.count > 1 { return parts.contains(nil) ? nil : min(hi, max(lo, parts.reduce(0) { $0 * 60 + $1! })) }
        guard let n = Double(t.filter { "0123456789.-".contains($0) }) else { return nil }
        return min(hi, max(lo, t.hasSuffix("%") ? lo + (hi - lo) * n / 100 : n))
    }

    /// Something that goes up and down step by step: a slider, or one part of a date (its month, its year).
    private final class Dial {
        private(set) var el: AXUIElement
        private let role: String, place: CGPoint
        private var redrawn = false                         // every change makes a new one, so the steps go one by one

        init(_ el: AXUIElement) {
            let r = AX.frame(el) ?? .zero
            self.el = el; role = AX.role(el); place = CGPoint(x: r.midX, y: r.midY)
        }
        var value: Double? {
            let v = AX.attr(el, kAXValueAttribute)
            return (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        }
        func step(_ up: Bool) { AXUIElementPerformAction(el, (up ? kAXIncrementAction : kAXDecrementAction) as CFString) }
        /// Goes on with what is in this place now.
        func follow() {
            let e = AX.inPlace(of: el, role: role, place)
            if !CFEqual(e, el) { el = e; redrawn = true }
        }

        /// The value once it is another one than `v`: Safari tells it a moment late. The same `v` when nothing moves.
        func moved(from v: Double?, within seconds: TimeInterval = 0.6) -> Double? {
            let end = Date().addingTimeInterval(seconds); var n = 0
            repeat {
                usleep(25_000); n += 1
                if n % 3 == 0 { follow() }
                if let now = value, now != v { return now }
            } while Date() < end
            return v
        }

        /// Walks to `goal`: one step to see how far it goes, then all the others at once. `far` covers a long way in one go.
        /// Returns where it ended, `v` when it doesn't move this way.
        func walk(from v: Double?, to goal: Double, by step: (Bool) -> Void, far: (() -> Void)? = nil) -> Double? {
            func go(_ n: Int, up: Bool, from old: Double?) -> Double? {
                var now = old
                if redrawn { for _ in 0..<n { step(up); let next = moved(from: now); if next == now { break }; now = next }; return now }
                for _ in 0..<n { step(up); usleep(12_000) }
                now = moved(from: old)
                for _ in 0..<12 { let next = moved(from: now, within: 0.12); if next == now { break }; now = next }
                return now
            }
            guard var now = go(1, up: (v ?? -Double.infinity) < goal, from: v), now != v else { return v }
            let size = v.map { abs(now - $0) } ?? 1
            for _ in 0..<3 where abs(now - goal) > size / 2 {
                let n = Int((abs(now - goal) / size).rounded())
                if n > (redrawn ? 6 : 40), let far { far(); now = moved(from: now) ?? now } else { now = go(n, up: now < goal, from: now) ?? now }
            }
            return now
        }
    }

    private static func slide(_ text: String, _ it: Item) -> Typed {
        let dial = Dial(it.el)
        func number(_ k: String) -> Double? { (AX.attr(it.el, k) as? NSNumber)?.doubleValue }
        guard let start = dial.value else { return ("", nil, "this slider doesn't tell its value: drag it, or click it and use the arrow keys") }
        let lo = number(kAXMinValueAttribute) ?? 0, hi = number(kAXMaxValueAttribute) ?? 100
        guard let goal = amount(text, lo, hi) else { return ("", nil, "not a number: \(text). It goes from \(short(lo)) to \(short(hi))") }
        func close(_ v: Double) -> Bool { abs(v - goal) <= (hi - lo) / 200 }
        AXUIElementSetAttributeValue(it.el, kAXValueAttribute as CFString, NSNumber(value: goal))
        var v = dial.moved(from: start, within: 0.25) ?? start
        if !close(v) {                                                                  // Safari says it was set, and nothing happened
            let far = { mouseClick(at: CGPoint(x: it.rect.minX + it.rect.width * CGFloat((goal - lo) / max(hi - lo, 0.001)), y: it.rect.midY), double: false, right: false) }
            let before = v
            v = dial.walk(from: v, to: goal, by: dial.step, far: far) ?? v
            if v == before {
                AXUIElementSetAttributeValue(dial.el, kAXFocusedAttribute as CFString, kCFBooleanTrue); usleep(60_000)
                v = dial.walk(from: v, to: goal, by: { up in _ = press(up ? "right" : "left") }, far: far) ?? v
            }
        }
        let says = AX.str(dial.el, kAXValueDescriptionAttribute) ?? short(v)
        if v == start, !close(v) { return ("", nil, "the slider stays at \(says)") }
        return ("set \(it.role) \"\(it.label)\" to \(says)", close(v) ? nil : says, nil)
    }
    private static func short(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v) }

    /// Date and time fields take "2027-02-14", "14:30" or both.
    private static func pick(day text: String, _ it: Item) -> Typed {
        let text = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "T", with: " ")
        let read = DateFormatter(); read.locale = Locale(identifier: "en_US_POSIX"); read.timeZone = Screen.isWeb(it.el) ? TimeZone(identifier: "UTC") : .current
        var want: Date?, template = ""
        for (format, t) in [("yyyy-MM-dd", "yyyyMMdd"), ("HH:mm", "jjmm"), ("yyyy-MM-dd HH:mm", "yyyyMMddjjmm")] where want == nil {
            read.dateFormat = format; want = read.date(from: text); template = t
        }
        guard let want else { return ("", nil, "write a date as YYYY-MM-DD and a time as HH:MM") }
        let field = Dial(it.el)
        func now() -> String { field.follow(); return Screen.dateText(field.el, AX.attr(field.el, kAXValueAttribute)) }
        func there() -> Bool { let s = now(); return s == text || s.hasPrefix(text + " ") || s.hasSuffix(" " + text) }
        let before = now()
        if there() { return ("it shows \(text) already", nil, nil) }
        AXUIElementSetAttributeValue(it.el, kAXValueAttribute as CFString, want as NSDate)           // Mac apps take the date itself
        for _ in 0..<6 where !there() { usleep(40_000) }
        let order = Array(DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: .current) ?? template)      // how this Mac writes dates
            .reduce(into: [Character]()) { l, c in if "yMdHhma".contains(c), !l.contains(c) { l.append(c) } }
        if !there() {                                                                               // web pages: month, day and year each step up and down
            var parts: [AXUIElement] = [], seen = 0
            func look(_ e: AXUIElement) { seen += 1; if seen > 60 { return }; for k in AX.kids(e) { if AX.role(k) == "AXIncrementor" { parts.append(k) } else { look(k) } } }
            look(it.el)
            var cal = Calendar(identifier: .gregorian); cal.timeZone = read.timeZone
            let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: want), hour = c.hour ?? 0
            let half = order.contains("a")
            let goals: [Character: Int?] = ["y": c.year, "M": c.month, "d": c.day, "H": hour, "h": half ? (hour + 11) % 12 + 1 : hour, "m": c.minute]
            func letter(_ i: Int) -> Character? {
                let name = (AX.str(parts[i], kAXDescriptionAttribute) ?? "").lowercased()
                let known: [(Character, [String])] = [("y", ["year", "jahr", "سنة", "عام"]), ("M", ["month", "monat", "شهر"]), ("d", ["day", "tag", "يوم"]),
                                                      ("h", ["hour", "stunde", "ساع"]), ("m", ["minute", "دقي"]), ("a", ["am/pm", "صباح", "ص/م"])]
                return known.first { $0.1.contains { name.contains($0) } }?.0 ?? (parts.count == order.count ? order[i] : nil)
            }
            let named = parts.indices.compactMap { i in letter(i).map { (Dial(parts[i]), $0) } }
            for k in Array("yMdHhm") {                                                               // the year first: it decides whether the day exists
                guard let dial = named.first(where: { $0.1 == k })?.0, let goal = goals[k] ?? nil else { continue }
                dial.follow()
                if let v = dial.value, Int(v) == goal { continue }
                _ = dial.walk(from: dial.value, to: Double(goal), by: dial.step)
            }
            if let part = named.first(where: { $0.1 == "a" })?.0, let v = AX.str(part.el, kAXValueAttribute)?.lowercased() {
                if (v.contains("p") || v.contains("م")) != (hour >= 12) { part.step(true) }
            }
            for _ in 0..<8 where !parts.isEmpty && !there() { usleep(50_000) }
        }
        if !there(), now() == before {                                                              // typed digit by digit, in the order this Mac writes dates
            let type = DateFormatter(); type.locale = Locale(identifier: "en_US_POSIX"); type.timeZone = read.timeZone
            type.dateFormat = String(order).replacingOccurrences(of: "y", with: "yyyy").replacingOccurrences(of: "M", with: "MM").replacingOccurrences(of: "d", with: "dd")
                .replacingOccurrences(of: "H", with: "HH").replacingOccurrences(of: "h", with: "hh").replacingOccurrences(of: "m", with: "mm")
            mouseClick(at: CGPoint(x: it.rect.minX + min(14, it.rect.width / 6), y: it.rect.midY), double: false, right: false)
            usleep(80_000)
            _ = typeKeys(type.string(from: want))
            for _ in 0..<8 where !there() { usleep(50_000) }
        }
        let shows = now()
        if !there(), shows == before { return ("", nil, "the date stays at \(shows.isEmpty ? "nothing" : shows): open its calendar and click the day") }
        return ("set \(it.role) \"\(it.label)\" to \(text)", there() ? nil : shows, nil)
    }

    private static func isFocused(_ e: AXUIElement) -> Bool { (AX.attr(e, kAXFocusedAttribute) as? Bool) ?? false }

    /// Short text that the current keyboard layout can produce is typed as real key presses (works in apps that
    /// don't take paste, e.g. Calculator). Anything else (other scripts, long text) is pasted.
    static func typeKeys(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 80 else { return false }
        let map = layoutMap()
        var seq: [(CGKeyCode, CGEventFlags)] = []
        for ch in s { guard let k = map[ch] else { return false }; seq.append(k) }
        for (k, f) in seq {
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: k, keyDown: down)
                e?.flags = f
                e?.post(tap: .cghidEventTap)
            }
            usleep(2_500)
        }
        usleep(40_000)
        return true
    }

    private static var layoutCache: (id: String, map: [Character: (CGKeyCode, CGEventFlags)])?

    /// character → (key code, modifiers) for the active keyboard layout (main-row keys win over the keypad).
    static func layoutMap() -> [Character: (CGKeyCode, CGEventFlags)] {
        var result: [Character: (CGKeyCode, CGEventFlags)] = [:]
        let read = {
            guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
                  let idPtr = TISGetInputSourceProperty(src, kTISPropertyInputSourceID),
                  let dataPtr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return }
            let id = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
            if let c = layoutCache, c.id == id { result = c.map; return }
            let data = Unmanaged<CFData>.fromOpaque(dataPtr).takeUnretainedValue()
            guard let bytes = CFDataGetBytePtr(data) else { return }
            let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
            let keypad: Set<Int> = [65, 67, 69, 71, 75, 76, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92]
            for (mods, flags) in [(UInt32(0), CGEventFlags()), (UInt32(shiftKey >> 8), .maskShift), (UInt32(optionKey >> 8), .maskAlternate)] {
                for kc in 0..<128 where !keypad.contains(kc) && kc != 36 && kc != 48 && kc != 76 {
                    var dead: UInt32 = 0, len = 0
                    var chars = [UniChar](repeating: 0, count: 4)
                    let st = UCKeyTranslate(layout, UInt16(kc), UInt16(kUCKeyActionDown), mods, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
                    guard st == noErr, len == 1, chars[0] >= 0x20, chars[0] != 0x7F,
                          let ch = String(utf16CodeUnits: chars, count: 1).first, result[ch] == nil else { continue }
                    result[ch] = (CGKeyCode(kc), flags)
                }
            }
            layoutCache = (id, result)
        }
        if Thread.isMainThread { read() } else { DispatchQueue.main.sync(execute: read) }
        return result
    }

    /// Inserts text by pasting it (works in every app and with any keyboard layout, Arabic included; Chrome ignores
    /// synthetic unicode key events). The user's clipboard is put back right after.
    static func typeUnicode(_ s: String) {
        var saved: [[(NSPasteboard.PasteboardType, Data)]] = []
        DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            saved = (pb.pasteboardItems ?? []).map { item in item.types.compactMap { t in item.data(forType: t).map { (t, $0) } } }
            pb.clearContents()
            pb.setString(s, forType: .string)
            pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))   // clipboard managers: skip
        }
        var stamp = 0
        DispatchQueue.main.sync { stamp = NSPasteboard.general.changeCount }
        _ = press("cmd+v")
        usleep(280_000)
        DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            guard pb.changeCount == stamp else { return }      // the user copied something meanwhile: keep theirs
            pb.clearContents()
            let items: [NSPasteboardItem] = saved.map { pairs in
                let it = NSPasteboardItem(); for (t, d) in pairs { it.setData(d, forType: t) }; return it
            }
            for it in items { it.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) }
            if !items.isEmpty { pb.writeObjects(items) }
        }
    }

    /// "cmd+shift+t", "ctrl+tab", "escape", "pagedown"…
    static func press(_ combo: String) -> Bool {
        var flags: CGEventFlags = []; var key: CGKeyCode?
        for p in combo.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch p {
            case "cmd", "command", "⌘": flags.insert(.maskCommand)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            case "shift", "⇧": flags.insert(.maskShift)
            case "alt", "option", "opt", "⌥": flags.insert(.maskAlternate)
            case "fn": flags.insert(.maskSecondaryFn)
            default: key = keyCodes[p] ?? keyCodes[p.replacingOccurrences(of: " ", with: "")]
            }
        }
        guard let key else { return false }
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
        return true
    }

    // MARK: scrolling

    /// Scrolls the main scroll area. Prefers the Accessibility scroll bar (exact, no mouse); falls back to keys.
    static func scroll(_ app: NSRunningApplication, _ direction: String) -> String {
        let dir = direction.lowercased()
        if let win = AX.window(app), let (bar, page) = mainScrollBar(win) {
            let cur = (AX.attr(bar, kAXValueAttribute) as? NSNumber)?.doubleValue ?? 0
            var v: Double
            switch dir {
            case "top": v = 0
            case "bottom": v = 1
            case "up": v = cur - page
            default: v = cur + page
            }
            v = min(1, max(0, v))
            if AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: v)) == .success {
                return String(format: "scrolled %@ (%.0f%%)", dir, v * 100)
            }
        }
        let key = ["top": "home", "bottom": "end", "up": "pageup"][dir] ?? "pagedown"
        _ = press(key)
        return "scrolled \(dir)"
    }

    /// Largest vertical scroll bar whose value can be set, plus how much of the content one screen is.
    private static func mainScrollBar(_ win: AXUIElement) -> (AXUIElement, Double)? {
        var best: (AXUIElement, Double, CGFloat)?
        func walk(_ e: AXUIElement, _ d: Int) {
            if d > 30 { return }
            if AX.role(e) == "AXScrollArea", let area = AX.frame(e) {
                let kids = AX.kids(e)
                if let bar = kids.first(where: { AX.role($0) == "AXScrollBar" && AX.str($0, kAXOrientationAttribute) == "AXVerticalOrientation" }) {
                    var settable: DarwinBoolean = false
                    AXUIElementIsAttributeSettable(bar, kAXValueAttribute as CFString, &settable)
                    let size = area.width * area.height
                    if settable.boolValue && size > (best?.2 ?? 0) {
                        let content = kids.compactMap { AX.role($0) == "AXScrollBar" ? nil : AX.frame($0)?.height }.max() ?? 0
                        let page = content > area.height + 1 ? Double(area.height * 0.85 / (content - area.height)) : 0.2
                        best = (bar, page, size)
                    }
                }
            }
            for k in AX.kids(e) { walk(k, d + 1) }
        }
        walk(win, 0)
        return best.map { ($0.0, $0.1) }
    }

    /// Bring the text into view (AXScrollToVisible works in Safari, Chrome and native apps).
    static func scrollTo(_ app: NSRunningApplication, _ text: String) -> (String, CGPoint?) {
        guard let el = Screen.findText(app, text) else { return ("text not found on this page", nil) }
        AXUIElementPerformAction(el, "AXScrollToVisible" as CFString)
        usleep(150_000)
        return ("scrolled to \"\(text)\"", AX.frame(el).map { CGPoint(x: $0.minX + 8, y: $0.midY) })
    }

    // MARK: apps

    static func openApp(_ name: String) -> (String, NSRunningApplication?) {
        let n = name.lowercased().replacingOccurrences(of: ".app", with: "")
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.activationPolicy == .regular && ($0.localizedName?.lowercased() == n || $0.bundleURL?.deletingPathExtension().lastPathComponent.lowercased() == n)
        }) {
            running.unhide(); running.activate()
            // if it has no window open (e.g. all closed), ask it to reopen one
            if AX.window(running) == nil, let url = running.bundleURL { NSWorkspace.shared.open(url) }
            return ("switched to \(running.localizedName ?? name)", running)
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open"); p.arguments = ["-a", name]
        p.standardError = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { return ("no app named \(name)", nil) }
        for _ in 0..<40 {   // up to 2 s for it to come forward
            usleep(50_000)
            if let f = NSWorkspace.shared.frontmostApplication, f.processIdentifier != Screen.ownPID,
               f.localizedName?.lowercased().contains(n.prefix(4)) == true { return ("opened \(f.localizedName ?? name)", f) }
        }
        return ("opened \(name)", NSWorkspace.shared.frontmostApplication)
    }

    /// Quit a running app the normal way (it may still ask to save). Works where cmd+q doesn't, e.g. Chrome's "hold ⌘Q".
    static func quitApp(_ name: String) -> String {
        let n = name.lowercased().replacingOccurrences(of: ".app", with: "")
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != Screen.ownPID }
        func names(_ a: NSRunningApplication) -> [String] {
            [a.localizedName?.lowercased(), a.bundleURL?.deletingPathExtension().lastPathComponent.lowercased()].compactMap { $0 }
        }
        guard let app = apps.first(where: { names($0).contains(n) })
                ?? apps.first(where: { names($0).contains { $0.contains(n) } }) else { return "no running app named \(name)" }
        let title = app.localizedName ?? name
        guard app.terminate() else { return "could not quit \(title)" }
        for _ in 0..<30 {   // up to 1.5 s to close
            usleep(50_000)
            if app.isTerminated { return "quit \(title)" }
        }
        return "asked \(title) to quit (it may be showing a save or confirm dialog)"
    }
}
