import AppKit

/// Folders and files, for what the user asks to be kept: a new folder, screenshots, the files of what they are working on.
/// Nothing is ever deleted or overwritten here, and only the user's own folders can be reached.
enum Files {
    /// The tests use a folder of their own instead of the user's.
    static let testing = Config.env["MOUSIFY_HOME"] != nil
    static let home = URL(fileURLWithPath: Config.env["MOUSIFY_HOME"] ?? NSHomeDirectory(), isDirectory: true).resolvingSymlinksInPath()
    private static let fm = FileManager.default

    // MARK: the folder of the topic they are working on

    /// The last folder that was made or asked for: what is saved next goes there, too. Forgotten when it is gone, or after a day without use.
    static var topic: URL? {
        get {
            guard let path = UserDefaults.standard.string(forKey: key), let at = UserDefaults.standard.object(forKey: key + "At") as? Date,
                  Date().timeIntervalSince(at) < 86400 else { return nil }
            let url = URL(fileURLWithPath: path, isDirectory: true)
            return isFolder(url) && allowed(url) ? url : nil
        }
        set {
            UserDefaults.standard.set(newValue?.path, forKey: key)
            UserDefaults.standard.set(newValue == nil ? nil : Date(), forKey: key + "At")
        }
    }
    private static var key: String { testing ? "topicFolderTest" : "topicFolder" }

    // MARK: finding a folder

    /// The everyday places, by what people call them. The first one is the name on disk.
    private static let places: [[String]] = [
        ["Documents", "المستندات", "مستندات", "الوثائق", "وثائق", "الدوكيومنتس", "دوكيومنت"], ["Desktop", "سطح المكتب", "الديسكتوب", "ديسكتوب"],
        ["Downloads", "التنزيلات", "تنزيلات", "التحميلات", "الداونلود"], ["Pictures", "الصور", "صور", "photos"], ["Movies", "الأفلام", "أفلام", "الفيديو", "videos"],
        ["Music", "الموسيقى", "موسيقى"]]
    private static func place(_ name: String) -> URL? {
        let n = Names.bare(name)
        if ["home", "~", "المنزل", "البيت"].contains(n) { return home }
        if ["icloud", "icloud drive", "ايكلاود"].contains(n) { return home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true) }
        return places.first { $0.contains { Names.bare($0) == n } }.map { home.appendingPathComponent($0[0], isDirectory: true) }
    }

    static func isFolder(_ url: URL) -> Bool { var dir: ObjCBool = false; return fm.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue }

    /// Only inside the user's home folder or on another disk, and nothing hidden: no settings, no keys, no Library.
    static func allowed(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let inHome = path == home.path || path.hasPrefix(home.path + "/")
        guard inHome || path.hasPrefix("/Volumes/") else { return false }
        let parts = (inHome ? path.dropFirst(home.path.count) : path.dropFirst("/Volumes".count)).split(separator: "/")
        if parts.contains(where: { $0.hasPrefix(".") }) { return false }
        return !inHome || parts.first != "Library" || parts.starts(with: ["Library", "Mobile Documents", "com~apple~CloudDocs"])
    }

    /// How a place is told to the user and the model: "Documents/Trip to Rome".
    static func short(_ url: URL) -> String {
        let path = url.resolvingSymlinksInPath().path.replacingOccurrences(of: "/Library/Mobile Documents/com~apple~CloudDocs", with: "/iCloud Drive")
        return path == home.path ? "~" : path.hasPrefix(home.path + "/") ? String(path.dropFirst(home.path.count + 1)) : path
    }

    /// "Documents", «المستندات», "Documents/Trip", "~/Desktop/x", or only the name of a folder in one of the usual places.
    /// nil comes with the reason, in words the model can act on.
    static func folder(_ text: String) -> (URL?, String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return (topic ?? home.appendingPathComponent("Desktop", isDirectory: true), "") }
        if let url = path(text) {
            guard allowed(url) else { return (nil, "«\(text)» is outside the user's own folders") }
            return isFolder(url) ? (url, "") : (nil, "there is no folder «\(text)». make_folder makes one")
        }
        if let t = topic, same(t.lastPathComponent, text) { return (t, "") }
        // one place after the other: macOS asks the user before an app may look into each of them
        var close: [URL] = [], seen: [URL] = []
        for base in ["Documents", "Desktop", "Downloads", ""] {
            let all = folders(in: base.isEmpty ? home : home.appendingPathComponent(base, isDirectory: true))
            if let it = all.first(where: { same($0.lastPathComponent, text) }) { return (it, "") }
            seen += all.filter { allowed($0) && !(base.isEmpty && place($0.lastPathComponent) != nil) }
            close += all.filter { allowed($0) && Names.alike($0.lastPathComponent, text) }
        }
        if close.count == 1 { return (close[0], "") }
        return (nil, close.isEmpty ? "there is no folder called «\(text)» in Documents, on the Desktop, in Downloads or in the home folder." + others(seen)
            : "several folders fit «\(text)»: \(close.prefix(4).map(short).joined(separator: ", ")). Ask which one, or give the whole path")
    }
    /// What there is instead. The user says «السفر» and the folder is called Travel: without this a second one gets made.
    private static func others(_ all: [URL]) -> String {
        let new = "make_folder makes one, but only when the user wants a new folder"
        if all.isEmpty { return " " + new }
        return " There are: \(all.sorted { added($0) > added($1) }.prefix(20).map { "«\(short($0))»" }.joined(separator: ", ")). A name can be in another language: when one of them means the same, use it. Else ask; " + new
    }
    private static func same(_ a: String, _ b: String) -> Bool { Names.bare(a) == Names.bare(b) }
    private static func folders(in url: URL) -> [URL] {
        list(url).filter { ((try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map { $0.isDirectory == true && $0.isPackage != true }) ?? false }
    }
    private static func list(_ url: URL) -> [URL] {
        (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .addedToDirectoryDateKey, .contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
    }

    /// A path as written, or one that starts with one of the everyday places. nil: it is only a name.
    private static func path(_ text: String) -> URL? {
        if text.hasPrefix("/") { return URL(fileURLWithPath: text).standardizedFileURL }
        if text.hasPrefix("~/") { return home.appendingPathComponent(String(text.dropFirst(2))).standardizedFileURL }
        let parts = text.split(separator: "/").map(String.init)
        guard let first = parts.first, let base = place(first) else { return nil }
        return parts.dropFirst().reduce(base) { $0.appendingPathComponent($1) }.standardizedFileURL
    }

    // MARK: making and filling one

    /// A name as the file system and the Finder take it.
    static func clean(_ name: String) -> String {
        let n = name.replacingOccurrences(of: "[/:\\\\\\p{Cc}]+", with: "-", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: " .-\n\t"))
        return String(n.prefix(80)).trimmingCharacters(in: .whitespaces)
    }

    /// The same name with a number when it is taken: nothing is overwritten.
    static func free(_ url: URL) -> URL {
        var now = url, n = 2
        let ext = url.pathExtension, stem = url.deletingPathExtension().lastPathComponent, dir = url.deletingLastPathComponent()
        while fm.fileExists(atPath: now.path) {
            now = dir.appendingPathComponent("\(stem) \(n)" + (ext.isEmpty ? "" : ".\(ext)")); n += 1
        }
        return now
    }

    /// A new folder, by default in Documents. From then on it is the folder of the topic.
    static func make(_ name: String, in parent: String) -> (url: URL?, new: Bool, why: String) {
        let name = clean(name)
        guard !name.isEmpty else { return (nil, false, "the folder needs a name: ask the user, or take one from the topic they are working on") }
        let (base, why) = folder(parent.trimmingCharacters(in: .whitespaces).isEmpty ? "Documents" : parent)
        guard let base else { return (nil, false, why) }
        let url = base.appendingPathComponent(name, isDirectory: true)
        if isFolder(url) { topic = url; return (url, false, "") }
        guard !fm.fileExists(atPath: url.path) else { return (nil, false, "a file is called «\(name)» there already: take another name") }
        do { try fm.createDirectory(at: url, withIntermediateDirectories: false) } catch { return (nil, false, blocked(error, base)) }
        topic = url
        return (url, true, "")
    }

    /// The files that are meant: names as they are, parts of names, patterns ("Screenshot*"), or whole paths. `since`: only what came after that.
    static func find(_ names: [String], in from: String, since: Date?) -> ([URL], String) {
        var found: [URL] = [], places: [URL] = []
        if from.trimmingCharacters(in: .whitespaces).isEmpty { places = [topic, home.appendingPathComponent("Desktop"), home.appendingPathComponent("Downloads"), home.appendingPathComponent("Documents")].compactMap { $0 } }
        else { let (url, why) = folder(from); guard let url else { return ([], why) }; places = [url] }
        for name in names.isEmpty ? ["*"] : names {
            if name.contains("/") {
                guard let url = path(name), allowed(url), fm.fileExists(atPath: url.path) else { return ([], "there is no file «\(name)»") }
                found.append(url); continue
            }
            var hits: [URL] = []
            for p in places where hits.isEmpty {
                let all = list(p).filter { url in since.map { added(url) >= $0 } ?? true }
                if name.contains("*") {
                    let r = "^" + NSRegularExpression.escapedPattern(for: Names.bare(name)).replacingOccurrences(of: "\\*", with: ".*") + "$"
                    hits = all.filter { !isFolder($0) && Names.bare($0.lastPathComponent).range(of: r, options: .regularExpression) != nil }
                } else {
                    hits = all.filter { same($0.lastPathComponent, name) || same($0.deletingPathExtension().lastPathComponent, name) }
                    if hits.isEmpty { hits = all.filter { Names.bare($0.lastPathComponent).contains(Names.bare(name)) } }
                    if hits.count > 1 { return ([], "\(hits.count) files fit «\(name)»: \(newest(hits)). Give the whole name, or «\(name)*» if all of them are meant") }
                }
            }
            if hits.isEmpty {
                let there = places.flatMap(list).filter { !isFolder($0) }
                return ([], "no file fits «\(name)»" + (since == nil ? "" : " since then") + " in \(places.map(short).joined(separator: ", "))." + (there.isEmpty ? "" : " The newest there: \(newest(there)). A name can be in another language: when one or more of them can be meant, use it or ask which"))
            }
            found += hits
        }
        var seen = Set<String>()
        found = found.filter { seen.insert($0.path).inserted }
        return found.count > 200 ? ([], "that would be \(found.count) files, more than 200 at once: ask the user to narrow it down") : (found, "")
    }
    private static func added(_ url: URL) -> Date {
        let v = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .contentModificationDateKey])
        return v?.addedToDirectoryDate ?? v?.contentModificationDate ?? .distantPast
    }
    private static func newest(_ all: [URL]) -> String { all.sorted { added($0) > added($1) }.prefix(12).map { "«\($0.lastPathComponent)»" }.joined(separator: ", ") }

    /// Puts files into a folder. Returns where they are now, and what went wrong with the others.
    static func put(_ files: [URL], into dir: URL, copy: Bool) -> ([URL], String) {
        var now: [URL] = [], wrong: [String] = []
        let fixed = Set(([home] + places.compactMap { place($0[0]) }).map(\.path))
        for f in files {
            let from = f.resolvingSymlinksInPath().path, to = dir.resolvingSymlinksInPath().path
            if f.deletingLastPathComponent().resolvingSymlinksInPath().path == to, !copy { now.append(f); continue }       // it is there already
            guard !fixed.contains(from), to != from, !to.hasPrefix(from + "/") else { wrong.append("«\(f.lastPathComponent)» can't go in there"); continue }
            let target = free(dir.appendingPathComponent(f.lastPathComponent))
            do {
                if copy { try fm.copyItem(at: f, to: target) } else { try fm.moveItem(at: f, to: target) }
                now.append(target)
            } catch { wrong.append(blocked(error, f)) }
        }
        if !now.isEmpty { topic = dir }
        return (now, wrong.joined(separator: "; "))
    }

    /// Saves a picture as a file, and says where.
    static func save(_ png: Data, _ name: String, in dir: URL) -> (URL?, String) {
        let url = free(dir.appendingPathComponent(name + ".png"))
        do { try png.write(to: url, options: .withoutOverwriting); return (url, "") } catch { return (nil, blocked(error, dir)) }
    }

    /// Why macOS didn't let us: mostly the user has said no to "Mousify would like to access files in your Documents folder".
    private static func blocked(_ error: Error, _ at: URL) -> String {
        let e = error as NSError
        let denied = [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(e.code) && e.domain == NSCocoaErrorDomain
        return denied ? "macOS doesn't let Mousify into «\(short(at))»: the user can allow it under System Settings → Privacy & Security → Files & Folders" : "«\(short(at))»: \(e.localizedDescription)"
    }

    /// "2026-12-22" or "2026-12-22 18:30", in the user's own time.
    static func date(_ text: String) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        for form in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"] { f.dateFormat = form; if let d = f.date(from: text.trimmingCharacters(in: .whitespaces)) { return d } }
        return nil
    }

    // MARK: passing them on

    /// For pasting: into a chat, a mail or a folder. One picture goes along as a picture, too, for apps that take no files.
    static func copy(_ files: [URL]) {
        DispatchQueue.main.sync {
            let items = files.map { url -> NSPasteboardItem in
                let it = NSPasteboardItem(); it.setString(url.absoluteString, forType: .fileURL)
                if files.count == 1, url.pathExtension.lowercased() == "png", let data = try? Data(contentsOf: url) { it.setData(data, forType: .png) }
                return it
            }
            NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects(items)
        }
    }
}

/// Opens the AirDrop window with the files in it. Who gets them is up to the user, who taps the person or device there: so nothing
/// leaves this Mac without them.
final class AirDrop: NSObject, NSSharingServiceDelegate {
    private static var now: AirDrop?                      // kept until it is over
    private var ended: (Bool, String) -> Void = { _, _ in }

    /// Whether the window could be opened. `ended`: whether they arrived, or why not; not called when the user closes the window.
    static func send(_ files: [URL], ended: @escaping (Bool, String) -> Void) -> Bool {
        if Files.testing {
            try? files.map { Files.short($0) }.joined(separator: "\n").write(to: Files.home.appendingPathComponent("airdrop.txt"), atomically: true, encoding: .utf8)
            return true
        }
        return DispatchQueue.main.sync {
            guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: files) else { return false }
            let me = AirDrop(); me.ended = ended; now = me
            service.delegate = me
            NSApp.activate(ignoringOtherApps: true)       // a menu-bar app is never in front by itself, and the window would open behind the others
            service.perform(withItems: files)
            return true
        }
    }
    func sharingService(_ s: NSSharingService, didShareItems items: [Any]) { ended(true, ""); AirDrop.now = nil }
    func sharingService(_ s: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        let e = error as NSError
        if e.domain != NSCocoaErrorDomain || e.code != NSUserCancelledError { ended(false, e.localizedDescription) }
        AirDrop.now = nil
    }
}
