import AppKit
import ApplicationServices

/// Screenshots the user asks for: one paragraph, a section with its heading, a photo, the window or the whole screen. What is
/// meant is found by its text, so the cut is exact, and no picture goes to a model for it. A part that is longer than the window is
/// put together while the page scrolls.
enum Capture {
    struct Shot { let image: CGImage, about: String, cut: Bool }          // cut: the end of it is missing

    // MARK: what the page is made of

    /// A paragraph, a heading, a line of a list: what stands together. `level`: of a heading, else 0.
    private struct Block {
        let el: AXUIElement, text: String, level: Int, range: CFRange?, marks: [Int]        // marks: the landmarks it is in (main, footer, …)
        var frame: CGRect? {
            guard var r = range, let v = AXValueCreate(.cfRange, &r) else { return AX.frame(el) }
            var out: CFTypeRef?; var rect = CGRect.zero
            guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, v, &out) == .success, let out,
                  AXValueGetValue(out as! AXValue, .cgRect, &rect), rect.height > 0 else { return nil }
            return rect
        }
    }
    private struct Page { var blocks: [Block] = [], clip = CGRect.null }

    /// Inside a paragraph, not a paragraph of its own.
    private static func inline(_ n: Node) -> Bool {
        ["AXStaticText", "AXLink", "AXListMarker", "AXImage", "AXButton", "AXCheckBox"].contains(n.role) || n.role == "AXGroup" && n.subrole.hasSuffix("StyleGroup")
    }

    private static func read(_ app: NSRunningApplication) -> Page {
        guard let win = AX.window(app) else { return Page() }
        let root = AX.webArea(in: win) ?? win, end = Date().addingTimeInterval(5)
        var page = Page(), nodes = 0, marks: [Int] = []
        let screens = NSScreen.screens.reduce(CGRect.null) { $0.union(Screen.axRect($1.frame)) }
        page.clip = (AX.frame(win) ?? screens).intersection(screens)
        // what lies around the page cuts it off: a scroll area does, the page itself is as long as it is
        var up: AXUIElement? = root
        while let e = up, !CFEqual(e, win) {
            if AX.role(e) == "AXScrollArea", let r = AX.frame(e) { page.clip = page.clip.intersection(r) }
            up = AX.attr(e, kAXParentAttribute).map { $0 as! AXUIElement }
        }
        func words(_ n: Node, _ depth: Int = 0) -> String {
            if n.role == "AXStaticText" { return AX.text(n.value) ?? n.name ?? "" }
            if depth > 12 { return "" }
            let inside = n.children.map { words(Node($0), depth + 1) }.filter { !$0.isEmpty }.joined(separator: " ")
            return inside.isEmpty && n.role != "AXGroup" ? n.name ?? "" : inside
        }
        func keep(_ n: Node, _ text: String, _ level: Int = 0, _ range: CFRange? = nil) { page.blocks.append(Block(el: n.el, text: plain(text), level: level, range: range, marks: marks)) }
        func walk(_ n: Node, _ depth: Int) {
            nodes += 1
            if depth > 80 || nodes > 20000 || Date() > end { return }
            switch n.role {
            case "AXColumn", "AXScrollBar", "AXMenuBar": return
            case "AXHeading": keep(n, words(n), (n.value as? NSNumber)?.intValue ?? 2); return
            case "AXTextArea", "AXStaticText":
                let text = AX.text(n.value) ?? n.name ?? ""
                if n.role == "AXTextArea" || text.contains("\n") {        // a note, a mail, a page of a PDF: one long text, line by line
                    var at = 0
                    for line in text.components(separatedBy: "\n") {
                        let len = (line as NSString).length
                        if !plain(line).isEmpty { keep(n, line, 0, CFRange(location: at, length: len)) }
                        at += len + 1
                    }
                } else if !text.isEmpty { keep(n, text) }
                return
            default: break
            }
            let parts = n.children.map { Node($0) }
            if depth > 0, !parts.isEmpty, n.frame != nil, n.role != "AXWebArea", n.role != "AXScrollArea", parts.contains(where: { $0.role == "AXStaticText" }), parts.allSatisfy(inline) {
                keep(n, words(n)); return
            }
            if parts.isEmpty { if ["AXImage", "AXLink", "AXButton"].contains(n.role) || n.role == "AXGroup" && n.name != nil { keep(n, n.name ?? "") }; return }
            let landmark = n.subrole.hasPrefix("AXLandmark")
            if landmark { marks.append(nodes) }
            for p in parts { walk(p, depth + 1) }
            if landmark { marks.removeLast() }
        }
        walk(Node(root), 0)
        return page
    }

    /// Only the letters and digits: quotes, dashes and spaces are seldom copied exactly.
    private static func plain(_ s: String) -> String {
        Names.bare(s).replacingOccurrences(of: "ـ", with: "").split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    // MARK: which part is meant

    /// `text`: how it begins, or its heading; `to`: how it ends, when that is somewhere else.
    static func part(_ text: String, to: String, in app: NSRunningApplication) -> (Shot?, String) {
        let page = read(app), blocks = page.blocks, start = plain(text), stop = plain(to)
        guard !start.isEmpty else { return (nil, "say with `part` which paragraph or section: its heading, or its first words") }
        func seen(_ i: Int) -> Bool { blocks[i].frame.map { page.clip.intersects($0) } ?? false }
        func fits(_ words: String, from: Int = 0) -> [Int] {
            let all = blocks.indices.filter { $0 >= from && " \(blocks[$0].text) ".contains(" \(words)") }
            let exact = all.filter { blocks[$0].text == words }
            return exact.first { blocks[$0].level > 0 }.map { h in exact.filter { blocks[$0].level > 0 && blocks[$0].level == blocks[h].level } } ?? (exact.isEmpty ? all : exact)
        }
        var first = fits(start), last: Int?
        let words = start.split(separator: " ")
        if first.isEmpty, words.count > 6 {                   // more than one paragraph was copied, or a word of it differs
            first = fits(words.prefix(5).joined(separator: " "))
            if let f = first.first, stop.isEmpty { last = fits(words.suffix(4).joined(separator: " "), from: f).first }
        }
        if first.count > 1 { let visible = first.filter(seen); if !visible.isEmpty { first = visible } }
        guard let from = first.first else {
            return (nil, "nothing on this page begins with «\(text.prefix(60))». Copy the heading or the first words exactly from the screen or from read_page. If it is a part of a picture, a chart or a table, give its id instead")
        }
        if first.count > 1, blocks[from].text != start || Set(first.map { blocks[$0].level }).count == 1 {
            return (nil, "\(first.count) parts of this page have «\(text.prefix(60))» in them: " + first.prefix(4).map { "«\(blocks[$0].text.prefix(70))…»" }.joined(separator: ", ") + ". Copy more of the one that is meant, or ask the user")
        }
        /// A heading stands for its section: up to the next one that ranks as high, or the footer.
        func sectionEnd(_ h: Int) -> Int {
            let home = blocks[h].marks.last
            return (blocks.indices.first { i in i > h && (blocks[i].level > 0 && blocks[i].level <= blocks[h].level || home.map { !blocks[i].marks.contains($0) } ?? false) } ?? blocks.count) - 1
        }
        if !stop.isEmpty {
            last = fits(stop, from: from).first.map { blocks[$0].level > 0 && blocks[$0].text == stop ? sectionEnd($0) : $0 }
            if last == nil { return (nil, "after «\(text.prefix(40))» nothing says «\(to.prefix(60))». Copy the last words exactly, or leave `to` out") }
        } else if last == nil, blocks[from].level > 0 { last = sectionEnd(from) }
        let range = from...max(from, last ?? from), wanted = blocks[range]
        guard let area = union(wanted) else { return (nil, "«\(text.prefix(40))» can't be seen on this page: it may be folded away") }
        // a little air around it, but nothing of its neighbours
        var x: CGFloat = 14, above: CGFloat = 12, below: CGFloat = 12
        for (i, b) in blocks.enumerated() where !range.contains(i) && !b.text.isEmpty {
            guard let r = b.frame, r.width > 1, r.height > 1 else { continue }
            if r.minX < area.maxX, r.maxX > area.minX {
                if r.maxY <= area.minY + 1 { above = min(above, max(0, (area.minY - r.maxY) / 2)) } else if r.minY >= area.maxY - 1 { below = min(below, max(0, (r.minY - area.maxY) / 2)) }
            } else if r.minY < area.maxY, r.maxY > area.minY { x = min(x, max(0, r.minX >= area.maxX ? (r.minX - area.maxX) / 2 : (area.minX - r.maxX) / 2)) }
        }
        let title = wanted.first.map { $0.level > 0 ? "the section" : "the paragraph" } ?? ""
        return shoot({ union(wanted).map { CGRect(x: $0.minX - x, y: $0.minY - above, width: $0.width + 2 * x, height: $0.height + above + below) } },
                     within: page.clip, show: wanted.first!.el, "\(title) «\(text.prefix(60))»" + (range.count > 1 && !stop.isEmpty ? " to «\(to.prefix(40))»" : ""), app)
    }
    private static func union(_ blocks: ArraySlice<Block>) -> CGRect? {
        let all = blocks.compactMap(\.frame).filter { $0.width > 1 && $0.height > 1 }.reduce(CGRect.null) { $0.union($1) }
        return all.isNull ? nil : all
    }

    /// One thing on the screen: a photo, a chart, a row, a card.
    static func item(_ it: Item, of m: ScreenMap) -> (Shot?, String) {
        if ["text", "h"].contains(it.role) { return part(it.label.replacingOccurrences(of: "…", with: ""), to: "", in: m.app) }
        return shoot({ AX.frame(it.el)?.insetBy(dx: -4, dy: -4) }, within: m.tree.isInPage(it) ? m.tree.view ?? AX.window(m.app).flatMap(AX.frame) ?? it.rect : it.rect.insetBy(dx: -4, dy: -4),
                     show: it.el, "a screenshot of \(it.name)", m.app)
    }

    static func window(_ app: NSRunningApplication) -> (Shot?, String) {
        guard let r = AX.window(app).flatMap(AX.frame), let image = Look.grab(app, r)?.image else { return (nil, "no picture could be taken of the window") }
        return (Shot(image: image, about: "the whole window of \(app.localizedName ?? "the app")", cut: false), "")
    }

    /// Everything on the display that the front window is on, without Mousify's own panel.
    static func screen(_ app: NSRunningApplication?) -> (Shot?, String) {
        let all = NSScreen.screens.map { Screen.axRect($0.frame) }, at = app.flatMap(AX.window).flatMap(AX.frame)
        guard let r = all.first(where: { s in at.map { a in s.contains(CGPoint(x: a.midX, y: a.midY)) } ?? true }) ?? all.first, let image = Look.grab(nil, r)?.image else { return (nil, "no picture could be taken of the screen") }
        return (Shot(image: image, about: "the whole screen", cut: false), "")
    }

    // MARK: taking it

    /// Takes what `wanted` covers, which moves while the page scrolls. Every piece adds only the lines below the last one, so a bar that
    /// stays at the top of the page isn't repeated.
    private static func shoot(_ wanted: () -> CGRect?, within clip: CGRect, show el: AXUIElement, _ about: String, _ app: NSRunningApplication) -> (Shot?, String) {
        guard var r = wanted(), !clip.isNull else { return (nil, "it is not on the screen any more") }
        if !clip.insetBy(dx: -2, dy: -2).contains(r) {
            AXUIElementPerformAction(el, "AXScrollToVisible" as CFString)
            r = still(wanted) ?? r
            // it begins too low: page on until as much of it as possible fits
            if r.maxY > clip.maxY + 2, r.minY > clip.minY + clip.height * 0.86 { _ = Actions.scroll(app, "down"); r = still(wanted) ?? r }
        }
        let size = r.size, left = max(r.minX, clip.minX), right = min(r.maxX, clip.maxX)
        guard right - left > 4, size.height > 4 else { return (nil, "it is not on the screen: it may be folded away, or behind something") }
        var pieces: [(image: CGImage, y: CGFloat, h: CGFloat)] = [], done: CGFloat = 0
        for turn in 0..<24 {
            if turn > 0 {
                let was = r.minY
                _ = Actions.scroll(app, "down")
                guard let now = still(wanted) else { break }
                r = now
                if abs(r.minY - was) < 2 || abs(r.height - size.height) > 40 { break }         // the end of the page, or it is not the same any more
            }
            let top = r.minY + done, bottom = min(r.maxY, clip.maxY)
            if turn == 0, top < clip.minY { done = clip.minY - r.minY }                          // its beginning can't be scrolled to
            else if top < clip.minY - 1 { break }                                                // scrolled too far: lines would be missing
            let from = r.minY + done
            guard bottom - from > 1 else { if turn == 0 { return (nil, "it is not on the screen: it may be behind something") }; continue }
            guard let shot = Look.grab(app, CGRect(x: left, y: from, width: right - left, height: bottom - from)) else { break }
            pieces.append((shot.image, done, shot.area.height)); done = bottom - r.minY
            if done >= size.height - 2 || size.height > 16000 { break }
        }
        guard let first = pieces.first else { return (nil, "no picture could be taken") }
        let cut = done < size.height - 2 || first.y > 2
        if pieces.count == 1 { return (Shot(image: first.image, about: about, cut: cut), "") }
        let k = CGFloat(first.image.width) / (right - left), height = Int(((done - first.y) * k).rounded())
        guard let c = CGContext(data: nil, width: first.image.width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return (nil, "the picture is too large") }
        c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: first.image.width, height: height))
        for p in pieces { c.draw(p.image, in: CGRect(x: 0, y: CGFloat(height) - ((p.y - first.y) * k).rounded() - CGFloat(p.image.height), width: CGFloat(p.image.width), height: CGFloat(p.image.height))) }
        guard let image = c.makeImage() else { return (nil, "the picture is too large") }
        return (Shot(image: image, about: about, cut: cut), "")
    }

    /// Where it is once it stops moving: pages scroll smoothly.
    private static func still(_ wanted: () -> CGRect?) -> CGRect? {
        usleep(220_000)
        var last = wanted()
        for _ in 0..<12 { usleep(80_000); let now = wanted(); if now == last { return now }; last = now }
        return last
    }

    static func png(_ image: CGImage) -> Data? { NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) }
    /// As macOS names them.
    static func name(_ date: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screenshot \(f.string(from: date))"
    }
}
