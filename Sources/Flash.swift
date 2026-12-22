import Foundation

/// What the agent needs from a model connection. Two engines implement it:
/// - LiveSession (fast): Gemini Live over a WebSocket, server-side voice detection, no thinking.
/// - FlashSession (smart): plain generateContent with a thinking model; voice detection happens here, on the Mac.
protocol ModelSession: AnyObject {
    var onReady: (() -> Void)? { get set }
    var onToolCalls: (([LiveSession.Call]) -> Void)? { get set }
    var onHeard: ((String) -> Void)? { get set }
    var onSaid: ((String) -> Void)? { get set }
    var onVoice: ((Bool) -> Void)? { get set }
    var onTurnComplete: (() -> Void)? { get set }
    var onInterrupted: (() -> Void)? { get set }
    var onCancelled: (([String]) -> Void)? { get set }
    var onClosed: ((String?) -> Void)? { get set }
    var onUsage: ((Int, Int) -> Void)? { get set }
    var ready: Bool { get }
    var closed: Bool { get }
    func connect(apiKey: String, system: String, tools: [[String: Any]])
    func close()
    func sendAudio(_ pcm: Data)
    func sendText(_ text: String, turnComplete: Bool)
    /// The results of the model's calls. `wait`: the last call was a question, so the next turn is the user's.
    func sendToolResponses(_ responses: [[String: Any]], wait: Bool)
}

extension LiveSession: ModelSession {}

/// UI language: English by default, Arabic as the second option. Model answers follow the language the user speaks.
enum Lang: String, CaseIterable {
    case en, ar
    static var current: Lang {
        get {
            if let l = Config.env["MOUSIFY_LANG"].flatMap(Lang.init(rawValue:)) { return l }
            return UserDefaults.standard.string(forKey: "lang").flatMap(Lang.init(rawValue:)) ?? .en
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "lang") }
    }
    var title: String { self == .en ? "English" : "العربية" }
}

/// Pick the English or Arabic text for the current UI language.
func L(_ en: String, _ ar: String) -> String { Lang.current == .ar ? ar : en }

enum Engine: String, CaseIterable {
    case live, flash, gpt
    static var current: Engine {
        get {
            if let e = Config.env["MOUSIFY_ENGINE"].flatMap(Engine.init(rawValue:)) { return e }
            return UserDefaults.standard.string(forKey: "engine").flatMap(Engine.init(rawValue:)) ?? .live
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "engine") }
    }
    var title: String {
        switch self {
        case .live: return L("Fast (Live)", "سريع (Live)")
        case .flash: return L("Smart (Flash)", "ذكي (Flash)")
        case .gpt: return "GPT (Realtime mini)"
        }
    }
    var detail: String {
        switch self {
        case .live: return L("quickest replies, no thinking", "أسرع رد، دون تفكير")
        case .flash: return L("thinks before acting, a bit slower", "يفكّر قبل التنفيذ، أبطأ قليلاً")
        case .gpt: return L("from OpenAI, fast, needs an OpenAI key", "من OpenAI، سريع، يحتاج مفتاح OpenAI")
        }
    }
    var model: String {
        switch self { case .live: return Config.model; case .flash: return Config.flashModel; case .gpt: return Config.gptModel }
    }
    /// Whether the model looks at pictures itself; for Live, Eyes does (Look.swift).
    var sees: Bool { self != .live }
    /// Whether it thinks before it acts. The others are quick to act and quick to call it done.
    var thinks: Bool { self == .flash }
    var symbol: String {
        switch self { case .live: return "bolt"; case .flash: return "brain"; case .gpt: return "sparkles" }
    }
}

/// "Smart" engine: gemini-3.8-flash (thinking) through generateContent.
/// - Listens to the mic stream itself: a small energy-based voice detector cuts out each spoken request.
/// - Sends the request as audio together with the screen text; the model answers with function calls only
///   (function calling mode ANY), so there is never a silent turn.
/// - Keeps the turn history (with the model's thought signatures) for the multi-step loop of one command.
final class FlashSession: ModelSession {
    var onReady: (() -> Void)?
    var onToolCalls: (([LiveSession.Call]) -> Void)?
    var onHeard: ((String) -> Void)?
    var onSaid: ((String) -> Void)?
    var onVoice: ((Bool) -> Void)?
    var onTurnComplete: (() -> Void)?
    var onInterrupted: (() -> Void)?
    var onCancelled: (([String]) -> Void)?
    var onClosed: ((String?) -> Void)?
    var onUsage: ((Int, Int) -> Void)?

    private(set) var ready = false
    private(set) var closed = false

    private let q = DispatchQueue(label: "mousify.flash")
    private var apiKey = ""
    private var system = ""
    private var tools: [[String: Any]] = []
    private var history: [[String: Any]] = []        // contents sent so far (user / model turns)
    private var pending: [[String: Any]] = []        // parts waiting for the next user turn
    private var busy = false                         // a request is being handled: ignore the mic
    private var task: URLSessionDataTask?
    private var hadId: [String: Bool] = [:]          // our call id → did the model give one

    // voice detection (all on q)
    private var noise: Float = 0.004
    private var speaking = false
    private var loudRun = 0
    private var quietMs = 0
    private var speech = Data()
    private var preroll: [Data] = []

    func connect(apiKey: String, system: String, tools: [[String: Any]]) {
        self.apiKey = apiKey
        self.system = system
        // the Live-only "behavior" field is not part of generateContent
        self.tools = tools.map { group in
            var g = group
            if let decls = group["functionDeclarations"] as? [[String: Any]] {
                g["functionDeclarations"] = decls.map { d in var x = d; x.removeValue(forKey: "behavior"); return x }
            }
            return g
        }
        q.async { [self] in ready = true; onReady?() }
    }

    func close() {
        q.async { [self] in
            closed = true; ready = false
            task?.cancel(); task = nil
            pending.removeAll(); history.removeAll(); speech.removeAll()
        }
    }

    // MARK: input

    func sendText(_ text: String, turnComplete: Bool) {
        q.async { [self] in
            guard !closed else { return }
            pending.append(["text": text])
            if turnComplete { generate() }
        }
    }

    func sendToolResponses(_ responses: [[String: Any]], wait: Bool) {
        q.async { [self] in
            guard !closed else { return }
            let parts: [[String: Any]] = responses.map { r in
                let id = r["id"] as? String ?? ""
                var fr: [String: Any] = ["name": r["name"] ?? "", "response": r["response"] ?? [:]]
                if hadId[id] == true { fr["id"] = id }
                if let jpeg = r["picture"] as? Data {       // low detail: 273 tokens, whatever the size of the picture
                    fr["parts"] = [["inlineData": ["mimeType": "image/jpeg", "data": jpeg.base64EncodedString()], "mediaResolution": ["level": "media_resolution_low"]] as [String: Any]]
                }
                return ["functionResponse": fr]
            }
            history.append(["role": "user", "parts": parts])
            if wait { busy = false } else { generate(appendPending: false) }      // after a question: listen, don't think on
        }
    }

    /// 16 kHz mono s16le, 40 ms chunks.
    func sendAudio(_ pcm: Data) {
        q.async { [self] in
            guard !closed, !busy else { return }
            let rms = FlashSession.rms(pcm)
            let startAt = max(0.012, noise * 4), stayAt = max(0.007, noise * 2.2)
            if !speaking {
                noise = noise * 0.97 + min(rms, 0.03) * 0.03       // follow the room
                preroll.append(pcm); if preroll.count > 10 { preroll.removeFirst() }   // keep 400 ms before speech
                loudRun = rms > startAt ? loudRun + 1 : 0
                if loudRun >= 3 {                                   // 120 ms of voice
                    speaking = true; quietMs = 0
                    speech = preroll.reduce(Data(), +); preroll.removeAll()
                    onVoice?(true)
                }
                return
            }
            speech.append(pcm)
            quietMs = rms < stayAt ? quietMs + 40 : 0
            let tooLong = speech.count > 16000 * 2 * 30            // 30 s
            if quietMs >= Config.silenceMs || tooLong {
                speaking = false; loudRun = 0
                let voiced = speech.count - quietMs * 32            // bytes of actual speech
                let clip = speech; speech = Data()
                guard voiced > 16000 * 2 * 3 / 10 else { onVoice?(false); return }   // < 0.3 s: a click or cough
                onVoice?(false)
                pending.append(["text": "The user's spoken request is in this audio:"])
                pending.append(["inlineData": ["mimeType": "audio/wav", "data": FlashSession.wav(clip).base64EncodedString()]])
                generate()
            }
        }
    }

    // MARK: the model call

    private func generate(appendPending: Bool = true) {
        if appendPending {
            guard !pending.isEmpty else { return }
            history.append(["role": "user", "parts": pending]); pending.removeAll()
        }
        busy = true
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": history,
            "tools": tools,
            "toolConfig": ["functionCallingConfig": ["mode": "ANY"]],
            "generationConfig": ["thinkingConfig": ["thinkingLevel": Config.flashThinking]],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        send(data, attempt: 1)
    }

    /// One request; a busy server or a short network drop is tried again instead of losing the user's task.
    private func send(_ body: Data, attempt: Int) {
        let t0 = Date()
        let t = URLSession.shared.dataTask(with: FlashSession.request(Config.flashModel, body, apiKey)) { [weak self] data, resp, err in
            self?.q.async {
                guard let self, !self.closed else { return }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if attempt < 3, err != nil || code == 429 || code >= 500 {
                    Log.d("  flash: \(err?.localizedDescription ?? "HTTP \(code)"), trying again")
                    self.q.asyncAfter(deadline: .now() + (attempt == 1 ? 0.6 : 2)) { if !self.closed { self.send(body, attempt: attempt + 1) } }
                    return
                }
                self.received(data, resp as? HTTPURLResponse, err, since: t0)
            }
        }
        task = t
        t.resume()
    }

    /// One generateContent request, for the Smart engine and for Eyes.
    static func request(_ model: String, _ body: Data, _ key: String) -> URLRequest {
        var req = URLRequest(url: URL(string: "\(Config.apiBase)/v1beta/models/\(model):generateContent")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = body
        req.timeoutInterval = 30
        return req
    }

    private func received(_ data: Data?, _ resp: HTTPURLResponse?, _ err: Error?, since t0: Date) {
        guard !closed else { return }
        task = nil
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        guard let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            busy = false; finish("flash: \(err?.localizedDescription ?? "no response")"); return
        }
        if let e = obj["error"] as? [String: Any] {
            busy = false; finish("flash \(resp?.statusCode ?? 0): \(e["message"] ?? "")"); return
        }
        if let u = obj["usageMetadata"] as? [String: Any] {
            let out = (u["candidatesTokenCount"] as? Int ?? 0) + (u["thoughtsTokenCount"] as? Int ?? 0)
            if let c = u["cachedContentTokenCount"] as? Int, c > 0 { Log.d("  flash: \(c) prompt tokens from cache") }
            onUsage?(u["promptTokenCount"] as? Int ?? 0, out)
        }
        let content = ((obj["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any]) ?? [:]
        let parts = content["parts"] as? [[String: Any]] ?? []
        history.append(["role": "model", "parts": parts])           // keeps thought signatures for the next step
        var calls: [LiveSession.Call] = []
        var text = ""
        for (i, p) in parts.enumerated() {
            if let fc = p["functionCall"] as? [String: Any] {
                let given = fc["id"] as? String
                let id = given ?? "f\(history.count)-\(i)"
                hadId[id] = given != nil
                calls.append(.init(id: id, name: fc["name"] as? String ?? "", args: fc["args"] as? [String: Any] ?? [:]))
            } else if let t = p["text"] as? String, p["thought"] as? Bool != true {
                text += t
            }
        }
        Log.d("  flash: \(ms) ms, \(calls.count) call(s)")
        if let heard = calls.compactMap({ $0.args["heard"] as? String }).first, !heard.isEmpty { onHeard?(heard) }
        if !calls.isEmpty {
            onToolCalls?(calls)            // busy until the agent answers (tool responses) or ends the task (close)
        } else {
            busy = false
            if !text.isEmpty { onSaid?(text) }
            onTurnComplete?()
        }
    }

    private func finish(_ why: String) {
        guard !closed else { return }
        closed = true; ready = false
        Log.d(why)
        onClosed?(why)
    }

    // MARK: audio helpers

    static func rms(_ pcm: Data) -> Float {
        pcm.withUnsafeBytes { raw -> Float in
            let s = raw.bindMemory(to: Int16.self)
            guard !s.isEmpty else { return 0 }
            var sum: Float = 0
            for v in s { let f = Float(v) / 32768; sum += f * f }
            return (sum / Float(s.count)).squareRoot()
        }
    }

    static func wav(_ pcm: Data, rate: Int = 16000) -> Data {
        var d = Data()
        func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(36 + pcm.count); d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(pcm.count); d.append(pcm)
        return d
    }
}
