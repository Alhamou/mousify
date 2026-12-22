import AppKit
import ApplicationServices

/// Reads the screen as text through the Accessibility tree: no screenshots, no pixels.
struct Item {
    let id: Int
    let role: String
    let label: String
    let rect: CGRect
    let el: AXUIElement
    var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
}

struct ScreenMap {
    let app: NSRunningApplication
    let items: [Item]
    let text: String          // what the model sees
    let buildMs: Int
    var url: String? = nil
    var hash: Int { text.hashValue }
}

enum AX {
    static func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
    }
    static func str(_ e: AXUIElement, _ a: String) -> String? {
        guard let s = attr(e, a) as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }
    static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &pt), AXValueGetValue(s as! AXValue, .cgSize, &sz) else { return nil }
        return CGRect(origin: pt, size: sz)
    }
    static func kids(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
    static func role(_ e: AXUIElement) -> String { str(e, kAXRoleAttribute) ?? "" }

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
            if role(e) == "AXWebArea" {
                let a = frame(e).map { $0.width * $0.height } ?? 0
                if a > (best?.1 ?? -1) { best = (e, a) }
                return
            }
            for k in kids(e) { walk(k, d + 1) }
        }
        walk(root, 0)
        return best?.0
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
        "AXIncrementor": "stepper", "AXColorWell": "color", "AXDockItem": "dock",
    ]
    static let pressable: Set<String> = ["btn", "link", "check", "radio", "select", "menu", "tab", "mbar", "mitem", "toggle", "combo"]
    static let maxItems = 320
    /// Unnamed icons whose effect we saw (zoom in / zoom out), per app and position; shown as their name next time.
    static var learned: [(pid: pid_t, at: CGPoint, name: String)] = []
    static let learnedLock = NSLock()
    static func learn(_ app: NSRunningApplication, at p: CGPoint, name: String) {
        learnedLock.lock(); defer { learnedLock.unlock() }
        learned.removeAll { $0.pid == app.processIdentifier && hypot($0.at.x - p.x, $0.at.y - p.y) < 12 }
        learned.append((app.processIdentifier, p, name)); if learned.count > 40 { learned.removeFirst() }
    }
    static func learnedName(_ pid: pid_t, _ p: CGPoint) -> String? {
        learnedLock.lock(); defer { learnedLock.unlock() }
        return learned.last { $0.pid == pid && hypot($0.at.x - p.x, $0.at.y - p.y) < 12 }?.name
    }

    static func build(_ app: NSRunningApplication) -> ScreenMap {
        let t0 = Date()
        let ax = AX.appElement(app)
        let screens = NSScreen.screens.reduce(CGRect.null) { $0.union(axRect($1.frame)) }
        var items: [Item] = []; var visited = 0
        var focusedId: Int?
        let focused = AX.attr(ax, kAXFocusedUIElementAttribute).map { $0 as! AXUIElement }

        func walk(_ e: AXUIElement, _ depth: Int, _ clip: CGRect) {
            if depth > 60 || visited > 12000 || items.count >= maxItems { return }
            visited += 1
            let role = AX.role(e)
            let r = AX.frame(e)
            if let r, r.width > 0, r.height > 0, !r.intersects(clip) { return }
            if let short = keepRoles[role], let r, r.width >= 2, r.height >= 2 {
                let name = String((AX.str(e, kAXTitleAttribute) ?? AX.str(e, kAXDescriptionAttribute)
                                   ?? AX.str(e, kAXHelpAttribute) ?? AX.str(e, "AXPlaceholderValue") ?? "").prefix(70))
                let rawVal = AX.attr(e, kAXValueAttribute)
                let val = String(((rawVal as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(70))
                var label = name.isEmpty ? val : (val.isEmpty || val == name ? name : "\(name)=\(val)")
                if short == "check" || short == "radio", let n = rawVal as? NSNumber { label += n.intValue == 1 ? " [on]" : " [off]" }
                // icon-only web buttons: name them from the icon's CSS classes (lucide-zoom-in, fa-plus, …)
                if label.isEmpty, short == "btn" || short == "link" {
                    label = "icon" + ((iconName(e) ?? learnedName(app.processIdentifier, CGPoint(x: r.midX, y: r.midY))).map { ":" + $0 } ?? "")
                }
                label = label.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\"", with: "'")
                // photos without alt text still matter (documents, galleries): keep the big ones
                let bigImage = short == "img" && r.width >= 48 && r.height >= 48
                let unlabeledOK = !["text", "img", "row", "cell", "h", "mitem"].contains(short) || bigImage
                // skip repeats: same label nearby, or plain text already contained in a neighbour's label.
                // When a caption and its control share a label ("Username" text + field), keep the control.
                let passive: Set<String> = ["text", "img", "h"]
                var dup = false
                if !label.isEmpty, !label.hasPrefix("icon"), let j = items.indices.suffix(4).last(where: {
                    items[$0].label == label && abs(items[$0].rect.midY - r.midY) < 40 && abs(items[$0].rect.midX - r.midX) < 160 }) {
                    dup = true
                    if !passive.contains(short), passive.contains(items[j].role) {
                        items[j] = Item(id: items[j].id, role: short, label: label, rect: r, el: e)
                        if let focused, CFEqual(focused, e) { focusedId = items[j].id }
                    }
                }
                if !dup, short == "text", label.count > 2, items.suffix(3).contains(where: {
                    $0.label.count > label.count && $0.label.contains(label) && abs($0.rect.midY - r.midY) < 60 }) { dup = true }
                if (!label.isEmpty || unlabeledOK) && !dup {
                    items.append(Item(id: items.count + 1, role: short, label: label, rect: r, el: e))
                    if let focused, CFEqual(focused, e) { focusedId = items.count }
                }
            }
            // scroll areas clip their children, so off-screen rows don't leak in
            let childClip = (role == "AXScrollArea" ? r.map { $0.intersection(clip) } : nil) ?? clip
            for k in AX.kids(e) { walk(k, depth + 1, childClip) }
        }

        let win = AX.attr(ax, kAXFocusedWindowAttribute).map { $0 as! AXUIElement } ?? (AX.attr(ax, kAXWindowsAttribute) as? [AXUIElement])?.first
        var header = "SCREEN app=\(app.localizedName ?? "?")"
        var pageURL: String?
        if let win {
            if let t = AX.str(win, kAXTitleAttribute) { header += " window=\"\(t.prefix(80))\"" }
            if let web = AX.webArea(in: win), let url = AX.attr(web, "AXURL") as? URL {
                pageURL = url.absoluteString
                header += " url=\(url.absoluteString.prefix(150))"
                if (AX.attr(web, "AXLoaded") as? Bool) == false { header += " (page still loading)" }
            }
            walk(win, 0, screens)
            // sheets/popovers/menus that live in their own windows (e.g. open popup menus)
            for w in (AX.attr(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? [] where !CFEqual(w, win) {
                if let sub = AX.str(w, kAXSubroleAttribute), sub == "AXStandardWindow" { continue }
                walk(w, 0, screens)
            }
        }
        if let mb = AX.attr(ax, kAXMenuBarAttribute) { walk(mb as! AXUIElement, 0, screens) }
        // unlabeled photos: name them after the caption right above (or below) them, and give their size
        for (i, it) in items.enumerated() where it.role == "img" && it.label.isEmpty {
            let cap = items.filter { c in
                (c.role == "text" || c.role == "h") && !c.label.isEmpty && c.rect.maxX > it.rect.minX && c.rect.minX < it.rect.maxX
                    && ((it.rect.minY - c.rect.maxY) > -4 && (it.rect.minY - c.rect.maxY) < 70
                        || (c.rect.minY - it.rect.maxY) > -4 && (c.rect.minY - it.rect.maxY) < 40)
            }.min { abs($0.rect.midY - it.rect.midY) < abs($1.rect.midY - it.rect.midY) }
            let label = "photo \(Int(it.rect.width))x\(Int(it.rect.height))" + (cap.map { " · \($0.label.prefix(40))" } ?? "")
            items[i] = Item(id: it.id, role: it.role, label: label, rect: it.rect, el: it.el)
        }
        if items.count >= maxItems { header += " (truncated)" }
        if let f = focusedId { header += " focus=\(f)" }
        let body = items.map { "\($0.id) \($0.role) \"\($0.label)\" @\(Int($0.rect.midX)),\(Int($0.rect.midY))" }.joined(separator: "\n")
        return ScreenMap(app: app, items: items, text: header + "\n" + body, buildMs: Int(Date().timeIntervalSince(t0) * 1000), url: pageURL)
    }

    /// A readable name for an icon-only control, from the CSS classes of it and its first few descendants
    /// (web pages only: AXDOMClassList). "lucide lucide-zoom-in" → "zoom-in", "fa-solid fa-plus" → "plus".
    static func iconName(_ e: AXUIElement) -> String? {
        let prefixes = ["lucide-", "fa-", "bi-", "icon-", "mdi-", "ri-", "tabler-", "heroicon-", "ph-", "feather-", "glyphicon-", "material-icons-"]
        let skip: Set<String> = ["solid", "regular", "light", "lg", "sm", "xs", "xl", "2x", "fw", "icon", "outline", "filled"]
        var queue: [(AXUIElement, Int)] = [(e, 0)]; var seen = 0
        while let (n, d) = queue.first, seen < 12 {
            queue.removeFirst(); seen += 1
            for c in (AX.attr(n, "AXDOMClassList") as? [String]) ?? [] {
                let low = c.lowercased()
                if let p = prefixes.first(where: { low.hasPrefix($0) }) {
                    let name = String(low.dropFirst(p.count))
                    if !name.isEmpty, !skip.contains(name) { return name }
                }
            }
            if let id = AX.str(n, "AXDOMIdentifier"), id.count < 30 { return id }
            // plain class names that say what the control does ("x", "close-btn", "zoomIn", "next")
            let words = ["zoom", "plus", "minus", "close", "delete", "remove", "add", "edit", "next", "prev", "back", "left", "right",
                         "up", "down", "download", "upload", "search", "menu", "more", "rotate", "reset", "fullscreen", "play", "pause", "copy", "share", "send", "save", "x"]
            for c in (AX.attr(n, "AXDOMClassList") as? [String]) ?? [] where c.count <= 24 && !c.contains(":") {
                let low = c.lowercased()
                if low == "x" { return "close" }
                if words.contains(where: { $0 != "x" && low.contains($0) }) { return low }
            }
            if d < 3 { for k in AX.kids(n) { queue.append((k, d + 1)) } }
        }
        return nil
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
    static func readPage(_ app: NSRunningApplication, limit: Int = 24000) -> String {
        guard let win = AX.window(app) else { return "(no window)" }
        let root = AX.webArea(in: win) ?? win
        var out = ""; var lastY: CGFloat = -1; var nodes = 0; var pending = ""
        func add(_ s: String, newline: Bool) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, out.count < limit else { return }
            if out.isEmpty { out = pending + t }
            else if newline || !pending.isEmpty { if !out.hasSuffix("\n") { out += "\n" }; out += pending + t }
            else { if !out.hasSuffix(" "), !out.hasSuffix("\n") { out += " " }; out += t }
            pending = ""
        }
        func walk(_ e: AXUIElement, _ d: Int) {
            if d > 80 || nodes > 20000 || out.count >= limit { return }
            nodes += 1
            let role = AX.role(e)
            switch role {
            case "AXStaticText":
                let v = AX.str(e, kAXValueAttribute) ?? ""
                let y = AX.frame(e)?.minY ?? lastY
                add(v, newline: abs(y - lastY) > 6); lastY = y
                return
            case "AXHeading":
                if let t = AX.str(e, kAXTitleAttribute) ?? AX.str(e, kAXDescriptionAttribute) {
                    add("## " + t, newline: true); out += "\n"; lastY = -1; return
                }
                pending = "## "; lastY = -1
            case "AXTextArea", "AXTextField":
                if let v = AX.str(e, kAXValueAttribute) { add(v, newline: true); return }
            case "AXImage":
                if let t = AX.str(e, kAXDescriptionAttribute) { add("[image: \(t)]", newline: false) }
            default: break
            }
            for k in AX.kids(e) { walk(k, d + 1) }
            if role == "AXHeading" || role == "AXParagraph" || role == "AXRow" || role == "AXListItem" || (role == "AXGroup" && d < 6) {
                if !out.isEmpty, !out.hasSuffix("\n") { out += "\n" }; lastY = -1; pending = ""
            }
        }
        walk(root, 0)
        if out.count >= limit { out += "\n…(truncated)" }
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
