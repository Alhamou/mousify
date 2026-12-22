import Foundation
import Security

/// Everything tunable lives here. No settings files, no database: the API key comes from the environment, the Keychain
/// (where the settings window puts it) or the user's shell profile, the switches from UserDefaults.
enum Config {
    /// Environment, with the old SAWT_* names still accepted for MOUSIFY_*.
    static let env: [String: String] = {
        var e = ProcessInfo.processInfo.environment
        for (k, v) in e where k.hasPrefix("SAWT_") {
            let new = "MOUSIFY_" + k.dropFirst(5)
            if e[new] == nil { e[new] = v }
        }
        return e
    }()
    static var model: String { env["MOUSIFY_MODEL"] ?? "gemini-3.8-live" }
    /// "Smart" engine (Flash.swift): a regular thinking model through generateContent.
    static var flashModel: String { env["MOUSIFY_FLASH_MODEL"] ?? "gemini-3.8-flash" }
    static var flashThinking: String { env["MOUSIFY_FLASH_THINKING"] ?? "low" }
    /// Optional thinking level for Live models that support it (gemini-4-live: MINIMAL/LOW/MEDIUM/HIGH).
    static var thinking: String? { env["MOUSIFY_THINKING"].flatMap { $0.isEmpty ? nil : $0.uppercased() } }
    /// Silence (ms) after which Gemini decides you finished speaking.
    static var silenceMs: Int { Int(env["MOUSIFY_SILENCE_MS"] ?? "") ?? 850 }
    /// Stop listening after this long with no speech and no running task.
    /// Words the speech transcript should expect (Gemini Live `customVocabulary`): app names and the verbs
    /// people use with a computer. Without it short Arabic commands often come back as Spanish or Hindi gibberish.
    /// It pulls towards itself: with «سطح المكتب» in it, «صورة البيت» was heard as that. `tools/live/brain.py --hear` tells.
    /// MOUSIFY_VOCAB=0 turns it off; it is also dropped for the rest of the run if the Live setup refuses it.
    static var vocabRejected = false
    static var vocabulary: [String] {
        if env["MOUSIFY_VOCAB"] == "0" || vocabRejected { return [] }
        return ["Mousify", "Safari", "Chrome", "Google Chrome", "Finder", "Gmail", "YouTube", "Facebook", "WhatsApp",
                "Telegram", "Notes", "Calculator", "System Settings", "Downloads", "Screenshot", "Claude", "ChatGPT",
                "سكّر", "سكّرها", "افتح", "افتحها", "فوت", "طلاع", "ارجع", "رجّع", "كبّس", "اضغط", "دوّر", "فتّش", "نزّل",
                "طلّع", "كبّر", "صغّر", "وريني", "فرجيني", "اعرضلي", "قلي", "شو", "قديش", "وين", "مين", "هاد", "هي", "هلق",
                "خلص", "خلاص", "وقّف", "كمان", "لقطة شاشة", "سكرين شوت", "AirDrop", "مجلد", "المستندات", "أغلق", "احفظ", "أرسل", "التانية", "اللي بعدها", "اللي قبلها", "التنزيلات", "الإعدادات",
                "المتصفح", "كروم", "سفاري", "فيسبوك", "يوتيوب", "واتساب", "جيميل", "موافقة", "إرسال", "حذف"]
    }
    static let idleTimeout: TimeInterval = 45
    /// The log and the task records go here; the live tests (tools/live) use a folder of their own.
    static let logDir = URL(fileURLWithPath: env["MOUSIFY_LOG_DIR"] ?? NSHomeDirectory() + "/Library/Logs", isDirectory: true)
    /// What looks at pictures for the Live engine (Eyes in Look.swift).
    static var eyesModel: String { env["MOUSIFY_EYES_MODEL"] ?? "gemini-3.5-flash-lite" }
    /// Where Gemini is; the live tests answer on this Mac instead, with a scripted model.
    static var apiBase: String { env["MOUSIFY_API_BASE"] ?? "https://generativelanguage.googleapis.com" }
    static let maxSteps = 25

    /// OpenAI engine (GPT.swift).
    static var gptModel: String { env["MOUSIFY_GPT_MODEL"] ?? "gpt-realtime-2.1-mini" }
    static var gptTranscribe: String { env["MOUSIFY_GPT_TRANSCRIBE"] ?? "gpt-4o-mini-transcribe" }
    static func openAIKey() -> String? { apiKey(name: "OPENAI_API_KEY") }

    static func apiKey(name: String = "GEMINI_API_KEY") -> String? {
        if let k = env[name], !k.isEmpty { return k }
        if let k = Keychain.get(name) { return k }
        // A Finder-launched app doesn't see shell exports, so read them from the profile files.
        for f in [".zprofile", ".zshrc", ".zshenv", ".bash_profile", ".profile"] {
            guard let s = try? String(contentsOfFile: NSHomeDirectory() + "/" + f, encoding: .utf8) else { continue }
            for raw in s.split(separator: "\n") {
                var l = raw.trimmingCharacters(in: .whitespaces)
                if l.hasPrefix("#") { continue }
                if l.hasPrefix("export ") { l.removeFirst(7) }
                guard l.hasPrefix(name + "=") else { continue }
                let v = String(l.dropFirst(name.count + 1)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if !v.isEmpty, !v.contains("$") { return v }
            }
        }
        return nil
    }
}

/// API keys typed into the settings window. Read once: every engine asks for its key at each connection.
enum Keychain {
    private static let lock = NSLock()
    private static var cache: [String: String?] = [:]
    private static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "io.github.alhamou.mousify", kSecAttrAccount as String: name]
    }
    static func get(_ name: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[name] { return c }
        var out: CFTypeRef?
        let q = query(name).merging([kSecReturnData as String: true]) { $1 }
        let value = SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? (out as? Data).flatMap { String(data: $0, encoding: .utf8) } : nil
        cache[name] = .some(value)
        return value
    }
    /// nil or nothing removes the key. Says whether it worked.
    @discardableResult static func set(_ name: String, _ value: String?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        cache[name] = nil
        let gone = SecItemDelete(query(name) as CFDictionary)
        guard let value, !value.isEmpty else { return gone == errSecSuccess || gone == errSecItemNotFound }
        return SecItemAdd(query(name).merging([kSecValueData as String: Data(value.utf8)]) { $1 } as CFDictionary, nil) == errSecSuccess
    }
}

/// Tiny logger: stdout + ~/Library/Logs/Mousify.log. At 512 KB the file moves to Mousify.1.log (one old file kept).
enum Log {
    static let url = Config.logDir.appendingPathComponent("Mousify.log")
    private static let q = DispatchQueue(label: "mousify.log")
    private static let t0 = Date()
    private static var started = false
    static func d(_ s: String) {
        let line = String(format: "[%7.2f] ", Date().timeIntervalSince(t0)) + s
        print(line); fflush(stdout)
        q.async {
            if !started {     // the [secs] stamps count from launch: give each run its wall-clock start
                started = true
                append("── run started \(ISO8601DateFormatter.string(from: t0, timeZone: .current, formatOptions: [.withInternetDateTime]))", to: url)
            }
            append(line, to: url)
        }
    }

    /// Append one line; at `limit` bytes the file is rotated to <name>.1.<ext> instead of deleted.
    static func append(_ line: String, to url: URL, limit: Int = 512_000) {
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > limit {
            let old = url.deletingPathExtension().appendingPathExtension("1").appendingPathExtension(url.pathExtension)
            try? fm.removeItem(at: old); try? fm.moveItem(at: url, to: old)
        }
        guard let data = (line + "\n").data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { try? data.write(to: url) }
    }
}

/// One JSON line per finished task in ~/Library/Logs/Mousify-tasks.jsonl (local only; MOUSIFY_TASKLOG=0 turns it off).
/// It is what the scenario runner (tools/run-scenarios.sh) scores, and how a change is shown to help or not.
/// The record is written a moment after the task ends: when a task ends on a finishing action, the model's usage
/// report for that turn arrives after the end, and is still added to the record.
enum TaskLog {
    static let url = Config.logDir.appendingPathComponent("Mousify-tasks.jsonl")
    private static let q = DispatchQueue(label: "mousify.tasklog")
    private static var pending: [String: Any]?
    private static var gen = 0

    static func finish(_ record: [String: Any]) {
        guard Config.env["MOUSIFY_TASKLOG"] != "0" else { return }
        q.async {
            flush()
            pending = record; gen += 1
            let g = gen
            q.asyncAfter(deadline: .now() + 2.5) { if g == gen { flush() } }
        }
    }

    /// Usage that arrived after the task ended (from the retired session).
    static func lateUsage(prompt: Int, response: Int) {
        q.async {
            guard var r = pending else { return }
            r["tokens_in"] = (r["tokens_in"] as? Int ?? 0) + prompt
            r["tokens_out"] = (r["tokens_out"] as? Int ?? 0) + response
            pending = r
        }
    }

    /// Write what is pending now (the app is about to quit).
    static func close() { q.sync { flush() } }

    private static func flush() {
        guard let r = pending else { return }
        pending = nil
        guard let data = try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else { return }
        Log.append(line, to: url, limit: 2_000_000)
    }
}
