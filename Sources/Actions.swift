import AppKit
import ApplicationServices
import Carbon

/// Performs actions without taking the user's mouse: Accessibility actions first; when a real mouse
/// click is unavoidable the pointer is put back where it was in the same instant.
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

    /// Returns a description of what happened.
    static func click(_ it: Item, double: Bool = false, right: Bool = false) -> String {
        if !double && !right {
            if Screen.pressable.contains(it.role) || it.role == "img" || it.role == "text" && isWebLinkish(it.el) {
                if AXUIElementPerformAction(it.el, kAXPressAction as CFString) == .success { return "pressed" }
            }
            if it.role == "row" || it.role == "cell" {   // list rows: select without the mouse
                if AXUIElementSetAttributeValue(it.el, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success { return "selected" }
            }
        }
        if right, AXUIElementPerformAction(it.el, kAXShowMenuAction as CFString) == .success { return "opened menu" }
        // Opening an item (Finder…): make it the ONLY selection first, or an earlier selection opens along with it.
        if double, selectOnly(it.el) {
            usleep(60_000)
            if pid(of: it.el).flatMap({ NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }) == "com.apple.finder" {
                _ = press("cmd+down"); return "opened (selected only this item)"
            }
        }
        mouseClick(at: it.center, double: double, right: right)
        return double ? "double-clicked" : (right ? "right-clicked" : "clicked")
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

    /// A real click at `p`, then the user's pointer goes straight back.
    static func mouseClick(at p: CGPoint, double: Bool, right: Bool) {
        let home = CGEvent(source: nil)?.location ?? p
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
        CGWarpMouseCursorPosition(home)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    // MARK: typing

    /// Focus `it` (or keep the current focus), then type. Single-line fields are replaced, text areas appended to.
    static func type(_ text: String, into it: Item?, submit: Bool) -> String {
        var how = "typed into focused field"
        if let it {
            let ok = AXUIElementSetAttributeValue(it.el, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
            if !ok || !isFocused(it.el) {
                if AXUIElementPerformAction(it.el, kAXPressAction as CFString) != .success { mouseClick(at: it.center, double: false, right: false) }
            }
            usleep(60_000)
            if ["input", "search", "combo"].contains(it.role) { _ = press("cmd+a"); usleep(50_000) }
            how = "typed into \(it.role) \"\(it.label)\""
        }
        if !typeKeys(text) { typeUnicode(text) }
        let enter = submit && !text.hasSuffix("=")       // "12*3=" already computes; Enter would repeat it (Calculator)
        if enter { _ = press("return") }
        return how + (enter ? " + Enter" : "")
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
