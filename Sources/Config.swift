import Foundation

/// Everything tunable lives here. No settings files, no database: the API key comes from the
/// environment or the user's shell profile, the safety mode from UserDefaults.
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
    /// Words the speech transcript should expect (Gemini Live `customVocabulary`): app names and the Syrian verbs
    /// people use with a computer. Without it short Arabic commands often come back as Spanish or Hindi gibberish.
    /// MOUSIFY_VOCAB=0 turns it off; it is also dropped for the rest of the run if the Live setup refuses it.
    static var vocabRejected = false
    static var vocabulary: [String] {
        if env["MOUSIFY_VOCAB"] == "0" || vocabRejected { return [] }
        return ["Mousify", "Safari", "Chrome", "Google Chrome", "Finder", "Gmail", "YouTube", "Facebook", "WhatsApp",
                "Telegram", "Notes", "Calculator", "System Settings", "Desktop", "Downloads", "Screenshot", "Claude", "ChatGPT",
                "سكّر", "سكّرها", "افتح", "افتحها", "فوت", "طلاع", "ارجع", "رجّع", "كبّس", "اضغط", "دوّر", "فتّش", "نزّل",
                "طلّع", "كبّر", "صغّر", "وريني", "فرجيني", "اعرضلي", "قلي", "شو", "قديش", "وين", "مين", "هاد", "هي", "هلق",
                "خلص", "خلاص", "وقّف", "كمان", "التانية", "اللي بعدها", "اللي قبلها", "سطح المكتب", "التنزيلات", "الإعدادات",
                "المتصفح", "كروم", "سفاري", "فيسبوك", "يوتيوب", "واتساب", "جيميل", "موافقة", "إرسال", "حذف"]
    }
    static let idleTimeout: TimeInterval = 45
    static let maxSteps = 25

    /// OpenAI engine (GPT.swift).
    static var gptModel: String { env["MOUSIFY_GPT_MODEL"] ?? "gpt-realtime-2.1-mini" }
    static var gptTranscribe: String { env["MOUSIFY_GPT_TRANSCRIBE"] ?? "gpt-4o-mini-transcribe" }
    static func openAIKey() -> String? { apiKey(name: "OPENAI_API_KEY") }

    static func apiKey(name: String = "GEMINI_API_KEY") -> String? {
        if let k = env[name], !k.isEmpty { return k }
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

/// Tiny logger: stdout + ~/Library/Logs/Mousify.log (truncated at 512 KB).
enum Log {
    private static let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/Mousify.log")
    private static let q = DispatchQueue(label: "mousify.log")
    private static let t0 = Date()
    static func d(_ s: String) {
        let line = String(format: "[%7.2f] ", Date().timeIntervalSince(t0)) + s
        print(line); fflush(stdout)
        q.async {
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 512_000 {
                try? FileManager.default.removeItem(at: url)
            }
            guard let data = (line + "\n").data(using: .utf8) else { return }
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
            else { try? data.write(to: url) }
        }
    }
}
