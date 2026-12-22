import AppKit

/// The browser websites open in: the one picked in the menu, Safari until something else is picked.
enum Browser {
    struct App: Equatable {
        let id: String, name: String, url: URL
        var icon: NSImage { let i = NSWorkspace.shared.icon(forFile: url.path); i.size = NSSize(width: 17, height: 17); return i }
    }
    static let safari = "com.apple.Safari"
    private static let lock = NSLock()
    private static var cache: (at: Date, apps: [App])?

    /// The installed apps that open web pages, Safari first.
    static var installed: [App] {
        lock.lock(); defer { lock.unlock() }
        if let c = cache, Date().timeIntervalSince(c.at) < 60 { return c.apps }
        var seen = Set<String>()
        let apps = NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!).compactMap { u -> App? in
            guard let id = Bundle(url: u)?.bundleIdentifier, seen.insert(id).inserted else { return nil }
            return App(id: id, name: u.deletingPathExtension().lastPathComponent, url: u)
        }.sorted { a, b in a.id == safari || (b.id != safari && a.name.lowercased() < b.name.lowercased()) }
        cache = (Date(), apps)
        return apps
    }

    /// Where a website opens when no browser is in front.
    static var current: App? {
        let want = Config.env["MOUSIFY_BROWSER"] ?? UserDefaults.standard.string(forKey: "browser") ?? safari
        let apps = installed
        return apps.first { $0.id == want || $0.name == want } ?? apps.first
    }
    static func choose(_ b: App) { UserDefaults.standard.set(b.id, forKey: "browser") }

    static func isOne(_ app: NSRunningApplication) -> Bool { installed.contains { $0.id == app.bundleIdentifier } }

    /// "youtube.com" → https://youtube.com. Only web addresses: never files, scripts or other apps' links.
    static func address(_ text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(where: \.isWhitespace) else { return nil }
        let local = t.hasPrefix("localhost") || t.hasPrefix("127.")
        guard let u = URL(string: t.contains("://") ? t : (local ? "http://" : "https://") + t), let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = u.host, host.contains(".") || host == "localhost" else { return nil }
        return u
    }

    /// Opens a page in `app`, and says whether it took it.
    static func open(_ url: URL, in app: URL) -> Bool {
        let done = DispatchSemaphore(value: 0); var ok = false
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in ok = error == nil; done.signal() }
        return done.wait(timeout: .now() + 8) == .success && ok
    }
}
