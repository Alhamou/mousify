import Foundation

/// Everything tunable lives here. No settings files, no database: the API key comes from the
/// environment or the user's shell profile, the safety mode from UserDefaults.
enum Config {
    static let env = ProcessInfo.processInfo.environment
    static var model: String { env["SAWT_MODEL"] ?? "gemini-3.8-live" }
    /// "Smart" engine (Flash.swift): a regular thinking model through generateContent.
    static var flashModel: String { env["SAWT_FLASH_MODEL"] ?? "gemini-3.8-flash" }
    static var flashThinking: String { env["SAWT_FLASH_THINKING"] ?? "low" }
    /// Optional thinking level for Live models that support it (gemini-4-live: MINIMAL/LOW/MEDIUM/HIGH).
    static var thinking: String? { env["SAWT_THINKING"].flatMap { $0.isEmpty ? nil : $0.uppercased() } }
    /// Silence (ms) after which Gemini decides you finished speaking.
    static var silenceMs: Int { Int(env["SAWT_SILENCE_MS"] ?? "") ?? 850 }
    /// Stop listening after this long with no speech and no running task.
    static let idleTimeout: TimeInterval = 45
    static let maxSteps = 25

    /// OpenAI engine (GPT.swift).
    static var gptModel: String { env["SAWT_GPT_MODEL"] ?? "gpt-realtime-2.1-mini" }
    static var gptTranscribe: String { env["SAWT_GPT_TRANSCRIBE"] ?? "gpt-4o-mini-transcribe" }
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

/// Tiny logger: stdout + ~/Library/Logs/Sawt.log (truncated at 512 KB).
enum Log {
    private static let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/Sawt.log")
    private static let q = DispatchQueue(label: "sawt.log")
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
