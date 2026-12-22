import Foundation

/// Third engine: OpenAI Realtime (gpt-realtime-2.1-mini) over a WebSocket. Same job as LiveSession:
/// it hears the mic stream, sees the screen as text, and answers only with function calls (text output, no voice).
/// - Server voice detection, but responses are started here (create_response off), so speech while a task runs
///   is only transcribed (for "وقف") and then removed instead of becoming a new request mid-task.
/// - The API takes 24 kHz PCM; the mic gives 16 kHz, so each chunk is resampled ×1.5.
final class GPTSession: NSObject, ModelSession, URLSessionWebSocketDelegate {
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
    private var task: URLSessionWebSocketTask?
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: queue)
    private let queue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 1; q.name = "mousify.gpt"; return q }()
    private let lock = NSLock()
    private var pending: [String] = []
    private var setup: [String: Any] = [:]
    private var busy = false                 // a response is running or the agent is executing its calls
    private var gotDelta: Set<String> = []   // transcription items that streamed deltas
    private var dropItems: Set<String> = []  // audio committed while busy: transcribe, then delete
    private var lastSample: Int16 = 0

    func connect(apiKey: String, system: String, tools: [[String: Any]]) {
        let decls = tools.flatMap { ($0["functionDeclarations"] as? [[String: Any]]) ?? [] }
        let fns: [[String: Any]] = decls.map { d in
            ["type": "function", "name": d["name"] ?? "", "description": d["description"] ?? "",
             "parameters": d["parameters"] ?? ["type": "object", "properties": [:]]]
        }
        setup = ["type": "session.update", "session": [
            "type": "realtime",
            "output_modalities": ["text"],
            "instructions": system,
            "tools": fns,
            "tool_choice": "required",
            "audio": ["input": [
                "format": ["type": "audio/pcm", "rate": 24000],
                "noise_reduction": ["type": "near_field"],
                "transcription": ["model": Config.gptTranscribe],
                "turn_detection": ["type": "server_vad", "threshold": 0.5, "prefix_padding_ms": 300,
                                   "silence_duration_ms": Config.silenceMs, "create_response": false, "interrupt_response": false],
            ]],
        ] as [String: Any]]
        var req = URLRequest(url: URL(string: "wss://api.openai.com/v1/realtime?model=\(Config.gptModel)")!)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let t = session.webSocketTask(with: req)
        t.maximumMessageSize = 16 * 1024 * 1024
        lock.lock(); task = t; lock.unlock()
        t.resume()
        receive()
    }

    func close() {
        lock.lock(); closed = true; ready = false; pending.removeAll(); let t = task; task = nil; lock.unlock()
        t?.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }

    // MARK: sending

    func sendAudio(_ pcm: Data) {
        send(["type": "input_audio_buffer.append", "audio": upsample(pcm).base64EncodedString()], queue: false)
    }

    func sendText(_ text: String, turnComplete: Bool) {
        send(["type": "conversation.item.create",
              "item": ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]]])
        if turnComplete { respond() }
    }

    func sendToolResponses(_ responses: [[String: Any]], wait: Bool) {
        for r in responses {
            let out = (try? JSONSerialization.data(withJSONObject: r["response"] ?? [:])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            send(["type": "conversation.item.create",
                  "item": ["type": "function_call_output", "call_id": r["id"] as? String ?? "", "output": out]])
            if let jpeg = r["picture"] as? Data {
                send(["type": "conversation.item.create", "item": ["type": "message", "role": "user", "content": [
                    ["type": "input_image", "detail": "low", "image_url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]]] as [String: Any]])
            }
        }
        if wait { lock.lock(); busy = false; lock.unlock() } else { respond() }
    }

    private func respond() {
        lock.lock(); busy = true; lock.unlock()
        send(["type": "response.create"])
    }

    private func send(_ obj: [String: Any], queue: Bool = true) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: data, encoding: .utf8) else { return }
        lock.lock()
        if closed { lock.unlock(); return }
        if !ready { if queue { pending.append(s) }; lock.unlock(); return }
        let t = task
        lock.unlock()
        t?.send(.string(s)) { [weak self] e in if let e { self?.finish("gpt send: \(e.localizedDescription)") } }
    }

    // MARK: receiving

    private func receive() {
        lock.lock(); let t = task; lock.unlock()
        t?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let e): self.finish("gpt: \(e.localizedDescription)")
            case .success(let m):
                var data: Data?
                switch m { case .string(let s): data = s.data(using: .utf8); case .data(let d): data = d; @unknown default: break }
                if let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { self.handle(obj) }
                self.receive()
            }
        }
    }

    private func handle(_ e: [String: Any]) {
        let type = e["type"] as? String ?? ""
        if Config.env["MOUSIFY_DEBUG"] != nil, !type.hasSuffix(".delta") { Log.d("gpt ← \(type)") }
        switch type {
        case "session.created":
            if let d = try? JSONSerialization.data(withJSONObject: setup), let s = String(data: d, encoding: .utf8) {
                lock.lock(); let t = task; lock.unlock()
                t?.send(.string(s)) { _ in }
            }
        case "session.updated":
            lock.lock()
            let first = !ready
            ready = true
            let queued = pending; pending.removeAll()
            let t = task
            lock.unlock()
            guard first else { return }
            for s in queued { t?.send(.string(s)) { _ in } }
            onReady?()
        case "input_audio_buffer.speech_started":
            onVoice?(true)
        case "input_audio_buffer.speech_stopped":
            onVoice?(false)
        case "input_audio_buffer.committed":
            lock.lock(); let wasBusy = busy; lock.unlock()
            if wasBusy { if let id = e["item_id"] as? String { dropItems.insert(id) } }
            else { respond() }
        case "conversation.item.input_audio_transcription.delta":
            if let id = e["item_id"] as? String { gotDelta.insert(id) }
            if let d = e["delta"] as? String, !d.isEmpty { onHeard?(d) }
        case "conversation.item.input_audio_transcription.completed":
            let id = e["item_id"] as? String ?? ""
            if !gotDelta.contains(id), let t = e["transcript"] as? String, !t.isEmpty { onHeard?(t) }
            if dropItems.remove(id) != nil { send(["type": "conversation.item.delete", "item_id": id]) }
        case "response.done":
            let r = e["response"] as? [String: Any] ?? [:]
            if let u = r["usage"] as? [String: Any] {
                let det = u["input_token_details"] as? [String: Any] ?? [:]
                Log.d("  gpt usage: in \(u["input_tokens"] ?? 0) (cached \(det["cached_tokens"] ?? 0), audio \(det["audio_tokens"] ?? 0)) · out \(u["output_tokens"] ?? 0)")
                onUsage?(u["input_tokens"] as? Int ?? 0, u["output_tokens"] as? Int ?? 0)
            }
            let status = r["status"] as? String ?? ""
            if status == "failed" || status == "incomplete" { Log.d("gpt response \(status): \(r["status_details"] ?? "")") }
            var calls: [LiveSession.Call] = []
            var text = ""
            for item in r["output"] as? [[String: Any]] ?? [] {
                if item["type"] as? String == "function_call" {
                    let raw = (item["arguments"] as? String ?? "{}").data(using: .utf8) ?? Data()
                    let args = (try? JSONSerialization.jsonObject(with: raw) as? [String: Any]) ?? [:]
                    calls.append(.init(id: item["call_id"] as? String ?? "", name: item["name"] as? String ?? "", args: args))
                } else if item["type"] as? String == "message" {
                    for c in item["content"] as? [[String: Any]] ?? [] { text += c["text"] as? String ?? "" }
                }
            }
            if !calls.isEmpty { onToolCalls?(calls); return }      // stays busy until the agent answers or ends the task
            lock.lock(); busy = false; lock.unlock()
            if !text.isEmpty { onSaid?(text) }
            onTurnComplete?()
        case "error":
            let err = e["error"] as? [String: Any] ?? [:]
            let msg = "gpt error \(err["code"] ?? ""): \(err["message"] ?? "")"
            Log.d(msg)
            lock.lock(); let isReady = ready; lock.unlock()
            if !isReady { finish(msg) }
        default: break
        }
    }

    private func finish(_ why: String) {
        lock.lock(); if closed { lock.unlock(); return }; closed = true; ready = false; lock.unlock()
        Log.d(why)
        onClosed?(why)
    }

    // URLSessionWebSocketDelegate
    func urlSession(_ s: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        finish("gpt closed \(code.rawValue) \(reason.flatMap { String(data: $0, encoding: .utf8) } ?? "")")
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish("gpt: \(error.localizedDescription)") }
    }

    /// 16 kHz → 24 kHz, linear interpolation; carries the last sample so chunk joins stay smooth.
    private func upsample(_ pcm: Data) -> Data {
        let src: [Int16] = pcm.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        guard !src.isEmpty else { return Data() }
        let x = [lastSample] + src                    // x[k] is input sample k-1; positions run from 0 to n
        let m = src.count * 3 / 2
        var out = [Int16](repeating: 0, count: m)
        for j in 0..<m {
            let pos = Float(j + 1) * 2 / 3
            let k = min(Int(pos), x.count - 1), k2 = min(k + 1, x.count - 1)
            let f = pos - Float(k)
            out[j] = Int16(Float(x[k]) + (Float(x[k2]) - Float(x[k])) * f)
        }
        lastSample = src[src.count - 1]
        return out.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
