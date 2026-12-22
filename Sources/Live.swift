import Foundation

/// Minimal Gemini Live (BidiGenerateContent) client over URLSessionWebSocketTask. No SDK.
/// The model hears the mic stream, sees the screen as text, and answers only with function calls.
final class LiveSession: NSObject, URLSessionWebSocketDelegate {
    struct Call { let id: String; let name: String; let args: [String: Any] }

    var onReady: (() -> Void)?
    var onToolCalls: (([Call]) -> Void)?
    var onHeard: ((String) -> Void)?           // input transcription (incremental)
    var onSaid: ((String) -> Void)?            // output transcription, if the model speaks anyway
    var onVoice: ((Bool) -> Void)?             // server VAD: speech started / ended
    var onTurnComplete: (() -> Void)?
    var onInterrupted: (() -> Void)?
    var onCancelled: (([String]) -> Void)?
    var onClosed: ((String?) -> Void)?
    var onUsage: ((Int, Int) -> Void)?         // prompt tokens, response tokens (per turn)

    private(set) var ready = false
    private(set) var closed = false
    private var task: URLSessionWebSocketTask?
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: queue)
    private let queue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 1; q.name = "mousify.live"; return q }()
    private var pending: [String] = []          // messages queued until setupComplete
    private let lock = NSLock()

    func connect(apiKey: String, system: String, tools: [[String: Any]]) {
        let url = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
        var req = URLRequest(url: url)
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        let t = session.webSocketTask(with: req)
        t.maximumMessageSize = 16 * 1024 * 1024
        lock.lock(); task = t; lock.unlock()
        t.resume()
        let setup: [String: Any] = ["setup": [
            "model": "models/\(Config.model)",
            "generationConfig": ["responseModalities": ["AUDIO"], "mediaResolution": "MEDIA_RESOLUTION_LOW"].merging(Config.thinking.map { ["thinkingConfig": ["thinkingLevel": $0]] } ?? [:]) { $1 } as [String: Any],
            "systemInstruction": ["parts": [["text": system]]],
            "tools": tools,
            "inputAudioTranscription": (Config.vocabulary.isEmpty ? [:] : ["customVocabulary": Config.vocabulary]) as [String: Any],
            "outputAudioTranscription": [:],
            "realtimeInputConfig": ["automaticActivityDetection": ["silenceDurationMs": Config.silenceMs, "prefixPaddingMs": 120],
                                    "turnCoverage": "TURN_INCLUDES_ONLY_ACTIVITY"],
            "contextWindowCompression": ["triggerTokens": 20000, "slidingWindow": ["targetTokens": 8000]],
        ]]
        rawSend(setup)
        receive()
    }

    func close() {
        lock.lock(); closed = true; ready = false; pending.removeAll(); let t = task; task = nil; lock.unlock()
        t?.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()        // URLSession holds its delegate (self) until invalidated
    }

    private var currentTask: URLSessionWebSocketTask? { lock.lock(); defer { lock.unlock() }; return task }

    // MARK: sending

    /// 16 kHz mono s16le PCM.
    func sendAudio(_ pcm: Data) {
        send(["realtimeInput": ["audio": ["data": pcm.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"]]])
    }
    /// Context (the screen) or a typed command. `turnComplete: true` makes the model act now.
    func sendText(_ text: String, turnComplete: Bool) {
        send(["clientContent": ["turns": [["role": "user", "parts": [["text": text]]]], "turnComplete": turnComplete]])
    }
    func sendToolResponses(_ responses: [[String: Any]], wait: Bool) {      // after a question the model ends its turn by itself
        send(["toolResponse": ["functionResponses": responses.map { r in
            var r = r      // a picture belongs to the response: sent as a video frame, the model answers without having seen it
            if let jpeg = r.removeValue(forKey: "picture") as? Data { r["parts"] = [["inlineData": ["mimeType": "image/jpeg", "data": jpeg.base64EncodedString()]]] }
            return r
        }]])
    }

    private func send(_ obj: [String: Any], queueIfNotReady: Bool = true) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: data, encoding: .utf8) else { return }
        lock.lock()
        if closed { lock.unlock(); return }
        if !ready {
            if queueIfNotReady { pending.append(s); if pending.count > 300 { pending.removeFirst() } }
            lock.unlock(); return
        }
        let t = task
        lock.unlock()
        t?.send(.string(s)) { [weak self] err in
            if let err, self?.closed == false { Log.d("live send error: \(err.localizedDescription)") }
        }
    }
    private func rawSend(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: data, encoding: .utf8) else { return }
        currentTask?.send(.string(s)) { _ in }
    }

    // MARK: receiving

    private func receive() {
        currentTask?.receive { [weak self] result in
            guard let self, !self.closed else { return }
            switch result {
            case .failure(let e):
                self.finish("\(e.localizedDescription)")
            case .success(let msg):
                let data: Data?
                switch msg {
                case .string(let s): data = s.data(using: .utf8)
                case .data(let d): data = d
                @unknown default: data = nil
                }
                if let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { self.handle(obj) }
                self.receive()
            }
        }
    }

    private func handle(_ m: [String: Any]) {
        if m["setupComplete"] != nil {
            lock.lock()                      // flush in order before any new send can slip in
            ready = true
            for s in pending { task?.send(.string(s)) { _ in } }
            pending.removeAll()
            lock.unlock()
            onReady?()
        }
        if let u = m["usageMetadata"] as? [String: Any] {   // before turnComplete, so the task total includes it
            onUsage?(u["promptTokenCount"] as? Int ?? 0, u["responseTokenCount"] as? Int ?? 0)
        }
        if let va = m["voiceActivity"] as? [String: Any], let type = va["type"] as? String {
            onVoice?(type == "ACTIVITY_START")
        }
        if Config.env["MOUSIFY_DEBUG"] != nil, m["toolCall"] == nil {
            if let sc = m["serverContent"] as? [String: Any], sc["modelTurn"] != nil || sc["outputTranscription"] != nil || sc["turnComplete"] != nil {
                var d = sc; if var mt = d["modelTurn"] as? [String: Any], let parts = mt["parts"] as? [[String: Any]] {
                    mt["parts"] = parts.map { p in p["inlineData"] != nil ? ["inlineData": "…audio…"] : p }; d["modelTurn"] = mt }
                Log.d("  live ← \(String(describing: d).prefix(300))")
            }
        }
        if let sc = m["serverContent"] as? [String: Any] {
            if let t = (sc["inputTranscription"] as? [String: Any])?["text"] as? String { onHeard?(t) }
            if let t = (sc["outputTranscription"] as? [String: Any])?["text"] as? String { onSaid?(t) }
            if sc["interrupted"] as? Bool == true { onInterrupted?() }
            if sc["turnComplete"] as? Bool == true { onTurnComplete?() }
        }
        if let tc = m["toolCall"] as? [String: Any], let fcs = tc["functionCalls"] as? [[String: Any]] {
            onToolCalls?(fcs.map { Call(id: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "", args: $0["args"] as? [String: Any] ?? [:]) })
        }
        if let c = m["toolCallCancellation"] as? [String: Any], let ids = c["ids"] as? [String] { onCancelled?(ids) }
        if m["goAway"] != nil { Log.d("live: goAway"); finish("goAway") }
    }

    private func finish(_ why: String?) {
        lock.lock(); let was = closed; closed = true; ready = false; let t = task; task = nil; lock.unlock()
        if !was { onClosed?(why) }
        t?.cancel(with: .normalClosure, reason: nil)
        session.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let r = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        finish("closed \(closeCode.rawValue) \(r)")
    }
}
