import AppKit
import ApplicationServices

/// Connects everything: mic → Gemini Live (with the screen as text) → function calls → actions → new screen → …
/// Threads: UI state on main; screen reading and actions on `work` (serial); network callbacks hop to one of those.
final class Agent {
    let ui: UIModel
    let cursor: GhostCursor
    let panel: PanelController

    private let mic = Mic()
    private var fileMic: FileMic?
    private let work = DispatchQueue(label: "mousify.work", qos: .userInitiated)

    private let liveLock = NSLock()
    private var _live: ModelSession?
    private var live: ModelSession? {
        get { liveLock.lock(); defer { liveLock.unlock() }; return _live }
        set { liveLock.lock(); _live = newValue; liveLock.unlock() }
    }
    private let genLock = NSLock()
    private var _gen = 0
    private var sessionGen: Int {               // written on main, read on main and work
        get { genLock.lock(); defer { genLock.unlock() }; return _gen }
        set { genLock.lock(); _gen = newValue; genLock.unlock() }
    }
    private var listening = false              // main
    private var lastActivity = Date()          // main
    private var idleTimer: Timer?
    private var failures: [Date] = []          // main: recent session failures (stop retrying when flapping)
    private var barge = ""                     // main: what the user says while a task runs
    private var bargeArmed = false             // main: the user started speaking again during a task

    // task state: work queue
    private var map: ScreenMap?
    private var lastClicked: Item?             // work queue: for learning what an unnamed icon does
    private var lastSentHash: Int?
    private var taskActive = false
    private var steps = 0
    private var taskStart = Date()
    private var tokensIn = 0
    private var finishedByModel = false
    private var userDeclined = false
    private var said = ""
    private let cancelLock = NSLock()
    private var _cancelled = false
    private var cancelled: Bool {
        get { cancelLock.lock(); defer { cancelLock.unlock() }; return _cancelled }
        set { cancelLock.lock(); _cancelled = newValue; cancelLock.unlock() }
    }

    var exitWhenDone = false                   // test mode
    var onTaskEnd: (() -> Bool)?               // test mode: returns true when it queued another command
    /// Working memory: what each recent command meant, what was done and where it ended. Every command runs in a
    /// fresh, small session, so this note is how the model understands "it", "the next one", "again", "close it"…
    private struct Memory { let at: Date; let text: String; var place: String }
    private var memory: [Memory] = []          // main
    private var lastOpened = ""                // main: the last file/item opened (for "the next one", "close it"…)
    private var opened = ""                    // work: item opened by the running task
    private var nudged = false                 // work: already reminded the model to use functions in this task
    private var voiceNudged = false            // main: same, for a spoken request before any call arrived
    private var lastResult = ""                // work: what the model showed at the end of the task
    private var trace: [String] = []           // work: the actions of the running task, in plain words
    private var intent = ""                    // work: the model's own reading of the request (first `intent` arg)
    private var typedInto: [Int: Int] = [:]    // work: values typed per field id in the running task (guessing guard)
    // understanding before acting (work): what the model declared on its first call, and the guards built on it
    private var kind = ""                      // question | show | action
    private var target = ""                    // the item the user means, or "unclear"
    private var doneWhen = ""                  // what must be true (or answered) for the task to be complete
    private var isQuestion = false             // the user asked something: the task must end in answer or ask
    private var cue: QuestionCue = .none       // what the user's words alone say about that
    private var askedFirstFields = false       // already sent back a first action that lacked intent/kind/done_when
    private var refusals = 0                   // done/finish refused because nothing was answered or checked yet
    private var unchangedRun = 0               // actions in a row with no visible effect
    private var tokensOut = 0
    private var callLog: [String] = []         // every call of the task, for the task record
    private var guards: [String] = []          // which guards fired, for the task record
    private var endCall = ""                   // answer | ask | done | finish | "" (how the task ended)
    private var awaitingReply = false          // main: the last task ended with ask; keep its session for the reply
    private var waitingForReply = false        // work: same, read where the model's calls arrive
    private var ignoredWhileWaiting = 0        // work: calls the model made anyway while it should wait

    init(ui: UIModel, cursor: GhostCursor, panel: PanelController) {
        self.ui = ui; self.cursor = cursor; self.panel = panel
        mic.onPCM = { [weak self] d in self?.live?.sendAudio(d) }
        mic.onLevel = { [weak self] l in                       // only redraw for visible changes
            guard let self, abs(self.ui.level - l) > 0.04 || (l == 0) != (self.ui.level == 0) else { return }
            self.ui.level = l
        }
        mic.onDevice = { [weak self] name in
            guard let self else { return }
            self.ui.device = name
            if self.ui.message == nil, self.listening { self.ui.show(.info, "🎙 \(name)", seconds: 2.5) }
        }
        ui.onMic = { [weak self] in self?.toggleListening() }
        ui.onStop = { [weak self] in self?.stopTask() }
        ui.onEngine = { [weak self] e in self?.setEngine(e) }
        ui.onSubmitText = { [weak self] t in self?.submitText(t) }
        ui.onTypingChanged = { [weak self] on in self?.panel.focusForTyping(on) }
        ui.device = ""
        idleTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.idleCheck() }
    }

    // MARK: - user controls (main)

    /// Right-Option tap / mic button.
    func hotkey() {
        if ui.phase == .working || ui.phase == .approval { stopTask() } else { toggleListening() }
    }

    func toggleListening() { listening ? stopListening() : startListening() }

    func startListening(file: String? = nil) {
        guard checkAccessibility() else { return }
        let go = { [self] in
            listening = true; ui.listeningFlag = true
            cursor.setListening(true)
            lastActivity = Date()
            ui.message = nil
            if ui.phase != .working { ui.phase = live?.ready == true ? .listening : .connecting }
            ensureSession()
            if let file {
                let f = FileMic(); fileMic = f
                f.onPCM = { [weak self] d in self?.live?.sendAudio(d) }
                f.start(file, delay: 0.8)
            } else {
                mic.start()
            }
        }
        if file != nil { go(); return }
        Mic.requestPermission { [self] ok in
            if ok { go() } else { ui.show(.error, L("No microphone access. Open System Settings → Privacy → Microphone and enable Mousify", "ما عندي إذن للمايك. افتح System Settings ← Privacy ← Microphone وفعّل Mousify")) }
        }
    }

    func stopListening() {
        listening = false; ui.listeningFlag = false
        cursor.setListening(false)
        mic.stop(); fileMic?.stop(); fileMic = nil
        ui.level = 0
        if ui.phase == .listening || ui.phase == .hearing || ui.phase == .connecting {
            ui.phase = .idle; ui.heard = ""
            closeSession()
        }
    }

    func submitText(_ text: String) {
        guard checkAccessibility() else { return }
        lastActivity = Date()
        ui.message = nil; ui.heard = text; ui.understood = ""; ui.phase = .working; ui.status = L("One moment…", "لحظة…")
        awaitingReply = false
        work.async { self.waitingForReply = false }
        ensureSession()
        guard live != nil else { return }
        work.async { [self] in
            beginTask()
            let m = refreshMap(send: false)
            var ctx = ""
            if let m {
                if m.hash != lastSentHash { ctx = m.text + "\n\n"; lastSentHash = m.hash } else { ctx = "(screen unchanged)\n\n" }
            }
            live?.sendText(ctx + "COMMAND (typed" + (UIModel.isArabic(text) ? "" : ", in English: answer in English") + "): " + text, turnComplete: true)
        }
    }

    /// Stop button: abandon the running task and start a clean session (the model forgets the half-done task).
    func stopTask() {
        cancelled = true
        if let a = ui.approval { a.decide(false) }
        cursor.waitRing(at: nil)
        ui.show(.info, L("Stopped", "وقّفت"), seconds: 1.5)
        closeSession()
        work.async { [self] in
            let wasActive = taskActive
            endTask("stopped", recycle: false)
            if !wasActive { DispatchQueue.main.async { [self] in resetPhase() } }
        }
        ensureSession()
    }

    /// Back to listening/idle when no task is running (e.g. stopped between end of speech and the first call).
    private func resetPhase() {
        if ui.phase == .working || ui.phase == .approval || ui.phase == .hearing {
            ui.phase = listening ? .listening : .idle; ui.heard = ""; ui.status = ""
        }
        bargeArmed = false; barge = ""
    }

    /// Switch between the fast (Live) and smart (Flash) engine; takes effect with a fresh session right away.
    func setEngine(_ e: Engine) {
        guard e != Engine.current || ui.engine != e else { return }
        Engine.current = e; ui.engine = e
        Log.d("engine → \(e.rawValue) (\(e.model))")
        if taskActiveOnMain { stopTask() } else { closeSession(); if listening { ensureSession() } }
        ui.show(.info, L("Engine: ", "المحرك: ") + e.title, seconds: 2)
    }
    private var taskActiveOnMain: Bool { ui.phase == .working || ui.phase == .approval }

    private func checkAccessibility() -> Bool {
        if AXIsProcessTrusted() { return true }
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        ui.show(.error, L("Mousify needs Accessibility access: System Settings → Privacy & Security → Accessibility, then try again", "لازم تعطي Mousify صلاحية Accessibility من System Settings ← Privacy & Security ← Accessibility، وبعدين جرّب"))
        return false
    }

    // MARK: - session (main)

    private func ensureSession() {
        if let l = live, !l.closed { return }
        let engine = Engine.current
        let keyName = engine == .gpt ? "OPENAI_API_KEY" : "GEMINI_API_KEY"
        guard let key = engine == .gpt ? Config.openAIKey() : Config.apiKey() else {
            ui.show(.error, L("No \(keyName) found (environment or ~/.zprofile)", "ما لقيت \(keyName) (لا بالبيئة ولا بـ ~/.zprofile)")); ui.phase = .idle; return
        }
        let s: ModelSession
        switch engine { case .live: s = LiveSession(); case .flash: s = FlashSession(); case .gpt: s = GPTSession() }
        sessionGen += 1
        let gen = sessionGen
        let t0 = Date()
        live = s
        s.onReady = { [weak self] in DispatchQueue.main.async {
            guard let self, gen == self.sessionGen else { return }
            Log.d("\(engine.rawValue): ready in \(Int(Date().timeIntervalSince(t0) * 1000)) ms (\(engine.model))")
            if self.ui.phase == .connecting { self.ui.phase = .listening }
        } }
        s.onVoice = { [weak self] start in DispatchQueue.main.async { self?.voice(start, gen) } }
        s.onHeard = { [weak self] t in DispatchQueue.main.async {
            guard let self, gen == self.sessionGen else { return }
            self.lastActivity = Date()
            if self.ui.phase == .listening { self.ui.phase = .hearing }
            if (self.ui.phase == .working || self.ui.phase == .approval) && self.bargeArmed {
                self.barge += t
                let words = self.barge.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }).map { $0.lowercased() }
                let stop: Set<String> = ["وقف", "وقّف", "وقفي", "خلص", "خلاص", "بس", "stop", "cancel", "توقف", "اوقف"]
                if words.count <= 3, words.contains(where: { stop.contains($0) }) {
                    Log.d("heard stop word: \(self.barge)"); self.barge = ""; self.stopTask(); return
                }
                return
            }
            self.ui.heard += t
        } }
        s.onSaid = { [weak self] t in self?.work.async { self?.said += t } }
        s.onToolCalls = { [weak self] calls in
            guard let self else { return }
            self.work.async { self.handle(calls, gen: gen) }
        }
        s.onTurnComplete = { [weak self] in
            guard let self else { return }
            self.work.async { self.turnComplete(gen) }
        }
        s.onUsage = { [weak self] p, r in
            guard let self else { return }
            self.work.async {
                if self.taskActive { self.tokensIn += p; self.tokensOut += r } else { TaskLog.lateUsage(prompt: p, response: r) }
                Log.d("  usage: prompt \(p) · response \(r)")
            }
        }
        s.onCancelled = { ids in Log.d("live: tool calls cancelled \(ids)") }
        s.onClosed = { [weak self] why in DispatchQueue.main.async { self?.sessionClosed(why, gen) } }
        if engine == .flash { s.connect(apiKey: key, system: Prompt.system + Prompt.flashNote, tools: Prompt.flashTools) }
        else { s.connect(apiKey: key, system: Prompt.system, tools: Prompt.tools) }
        // each command gets a fresh session; carry a short memory of the last commands for follow-ups
        memory.removeAll { Date().timeIntervalSince($0.at) > 30 * 60 }
        let note: String? = memory.isEmpty ? nil : "MEMORY (this conversation so far, oldest first; use it to understand what the user refers to):\n"
            + memory.map { m -> String in
                let mins = Int(Date().timeIntervalSince(m.at) / 60)
                return "- " + (mins >= 1 ? "(\(mins) min ago) " : "") + m.text + (m.place.isEmpty ? "" : "\n  ended on: \(m.place)")
            }.joined(separator: "\n")
            + (lastOpened.isEmpty ? "" : "\nLAST ITEM YOU OPENED: \(lastOpened)")
        work.async { [self] in
            lastSentHash = nil
            if let note { s.sendText(note, turnComplete: false); if Config.env["MOUSIFY_DEBUG"] != nil { Log.d(note) } }
        }
    }

    private func closeSession() {
        sessionGen += 1
        awaitingReply = false
        work.async { self.waitingForReply = false }
        guard let old = live else { return }
        live = nil
        // keep the old socket a moment so its final usage report still arrives (logged for cost tracking)
        old.onToolCalls = nil; old.onVoice = nil; old.onHeard = nil; old.onClosed = nil; old.onTurnComplete = nil
        old.onSaid = nil; old.onReady = nil
        old.onUsage = { p, r in
            Log.d(String(format: "  usage (closed task): prompt %d · response %d ≈ $%.4f", p, r, Double(p) * 0.75 / 1e6 + Double(r) * 12 / 1e6))
            TaskLog.lateUsage(prompt: p, response: r)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { old.close() }
    }

    private func sessionClosed(_ why: String?, _ gen: Int) {
        guard gen == sessionGen else { return }
        live?.close(); live = nil
        Log.d("live: closed (\(why ?? "-"))")
        work.async { [self] in
            if taskActive { endTask("session closed", recycle: false) }
            else { DispatchQueue.main.async { [self] in resetPhase() } }
        }
        let reason = why ?? ""
        // the speech word list is new: if the Live setup is refused, drop it once and carry on without it
        if Engine.current == .live, !Config.vocabulary.isEmpty, reason.contains("1007") || reason.lowercased().contains("vocabulary") {
            Config.vocabRejected = true
            Log.d("live: setup refused with the word list, retrying without it")
            if listening { ensureSession() }
            return
        }
        let normal = reason.contains("goAway") || reason.contains(" 1000")
        if !normal {
            failures = failures.filter { Date().timeIntervalSince($0) < 30 } + [Date()]
            let msg = reason.contains("1007") || reason.contains("1008") ? L("The model refused the session: ", "النموذج رفض الجلسة: ") + reason.prefix(120) : L("Connection to the model dropped", "انقطع الاتصال بالنموذج")
            ui.show(.error, msg)
        }
        if listening {
            if failures.count >= 3 { stopListening(); ui.show(.error, L("The connection keeps dropping. Try again later", "الاتصال عم ينقطع. جرّب بعد شوي")); return }
            ensureSession()
        } else if ui.phase != .idle {
            ui.phase = .idle
        }
    }

    private func voice(_ start: Bool, _ gen: Int) {
        guard gen == sessionGen else { return }
        lastActivity = Date()
        if start {
            if ui.phase == .working || ui.phase == .approval { barge = ""; bargeArmed = true; return }   // barge-in: transcript decides
            ui.phase = .hearing; ui.heard = ""; ui.understood = ""; ui.message = nil; voiceNudged = false; awaitingReply = false
            work.async { self.waitingForReply = false }
            work.async { [self] in if !taskActive { refreshMap(send: true) } }
        } else if ui.phase == .hearing {
            Log.d("heard: \(ui.heard)")
            ui.phase = .working; ui.status = L("One moment…", "لحظة…")
        }
    }

    private func idleCheck() {
        guard ui.phase != .working, ui.phase != .approval else { lastActivity = Date(); return }
        if live != nil && Date().timeIntervalSince(lastActivity) > Config.idleTimeout {
            Log.d("idle: closing session")
            if listening { stopListening() } else { closeSession(); ui.phase = .idle }
        }
    }

    // MARK: - task lifecycle (work)

    private func beginTask() {
        if taskActive { return }
        taskActive = true; cancelled = false; steps = 0; taskStart = Date(); tokensIn = 0
        finishedByModel = false; said = ""; userDeclined = false; trace = []; intent = ""; opened = ""; nudged = false; typedInto = [:]
        kind = ""; target = ""; doneWhen = ""; isQuestion = false; cue = .none; askedFirstFields = false; refusals = 0; unchangedRun = 0
        tokensOut = 0; callLog = []; guards = []; endCall = ""
        DispatchQueue.main.async { self.ui.phase = .working }
    }

    private func endTask(_ why: String, recycle: Bool = true) {
        guard taskActive else { return }
        taskActive = false
        if recycle { sessionGen += 1 }      // retire the session now: calls still queued for it must not run
        let result = lastResult; lastResult = ""
        let did = trace, meant = intent, item = opened
        let secs = Date().timeIntervalSince(taskStart)
        let asked = endCall == "ask"
        let record: [String: Any] = [
            "at": ISO8601DateFormatter().string(from: taskStart), "engine": Engine.current.rawValue, "model": Engine.current.model,
            "intent": meant, "kind": kind, "target": target, "done_when": doneWhen, "question": isQuestion,
            "end": why, "end_call": endCall, "result": result, "steps": steps, "calls": callLog, "did": did, "guards": guards,
            "secs": (secs * 100).rounded() / 100, "tokens_in": tokensIn, "tokens_out": tokensOut,
        ]
        // rough cost at Live text-input pricing ($0.75 / 1M); audio in adds ~$0.005/min of listening
        Log.d(String(format: "task end (%@): %d steps, %.2f s, ~%d input tokens ≈ $%.4f", why, steps, secs, tokensIn, Double(tokensIn) * 0.75 / 1e6))
        DispatchQueue.main.async { [self] in
            ui.status = ""
            if ui.phase == .working || ui.phase == .approval {
                ui.phase = listening ? .listening : .idle
            }
            let cmd = ui.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            var rec = record; rec["heard"] = cmd
            TaskLog.finish(rec)
            if !cmd.isEmpty || !did.isEmpty {
                let arabic = cmd.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
                var t = "user said: «\(cmd.prefix(160))»" + (arabic || cmd.isEmpty ? "" : " (speech transcript, may be misheard)")
                if !meant.isEmpty { t += "\n  understood: \(meant.prefix(140))" }
                if !did.isEmpty { t += "\n  did: " + did.suffix(8).joined(separator: " → ") }
                t += "\n  result: " + (result.isEmpty ? why : String(result.prefix(200)))
                memory.append(Memory(at: Date(), text: t, place: ""))
                if memory.count > 6 { memory.removeFirst() }
                let at = memory.last!.at
                work.asyncAfter(deadline: .now() + 0.7) { [self] in      // where it ended, once the screen settled
                    let p = Agent.whereNow()
                    DispatchQueue.main.async { [self] in
                        if let i = memory.firstIndex(where: { $0.at == at }) { memory[i].place = p }
                    }
                }
            }
            if !item.isEmpty { lastOpened = item }
            ui.heard = ""; ui.understood = ""
            lastActivity = Date()
            // after a question to the user, keep this session: the reply lands with the whole context (the options
            // offered, the screen, the plan), not just the short MEMORY line a fresh session would get
            if asked && !recycle { awaitingReply = true }
            if recycle { closeSession(); ensureSession() }   // fresh, small context for the next command
            if onTaskEnd?() == true { return }
            if exitWhenDone {      // Live reports the usage of a finishing turn late: give the task record time to get it
                DispatchQueue.main.asyncAfter(deadline: .now() + (Engine.current == .live ? 3.2 : 0.4)) { TaskLog.close(); NSApp.terminate(nil) }
            }
        }
    }

    private func turnComplete(_ gen: Int) {
        guard gen == sessionGen else { return }
        let s = said.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.isEmpty && !finishedByModel {
            // the model talked instead of calling answer: show it rather than lose it
            DispatchQueue.main.async { self.ui.show(.answer, s) }
        }
        said = ""
        let nudge = "(You ended your turn without calling any function, so the user saw nothing. Handle the request now " +
            "with function calls: answer for a question, actions for a command, done if nothing is needed.)"
        if taskActive {
            if steps == 0 && s.isEmpty && !nudged { nudged = true; Log.d("  (no function call: nudging once)"); live?.sendText(nudge, turnComplete: true); return }
            if steps == 0 && s.isEmpty { DispatchQueue.main.async { self.ui.show(.info, L("No answer this time. Try saying it another way", "ما طلع معي جواب، جرّب تقولها بطريقة تانية"), seconds: 4) } }
            endTask(finishedByModel ? "done" : "turn complete")
        } else {
            DispatchQueue.main.async { [self] in
                if awaitingReply { return }              // the ask's turn ending: keep the session for the reply
                // the user spoke but the model only talked (or stayed silent): ask it once to act properly
                if ui.phase == .working, s.isEmpty, !ui.heard.trimmingCharacters(in: .whitespaces).isEmpty, !voiceNudged {
                    voiceNudged = true; Log.d("  (no function call: nudging once)")
                    live?.sendText(nudge, turnComplete: true); return
                }
                if voiceNudged, s.isEmpty, ui.phase == .working { ui.show(.info, L("No answer this time. Try saying it another way", "ما طلع معي جواب، جرّب تقولها بطريقة تانية"), seconds: 4) }
                let heard = ui.heard.trimmingCharacters(in: .whitespacesAndNewlines)
                if !heard.isEmpty {
                    let arabic = heard.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
                    var t = "user said: «\(heard.prefix(160))»" + (arabic ? "" : " (speech transcript, may be misheard)")
                    t += "\n  result: " + (s.isEmpty ? "nothing was done (no action)" : "you replied: \(s.prefix(200))")
                    memory.append(Memory(at: Date(), text: t, place: ""))
                    if memory.count > 6 { memory.removeFirst() }
                }
                if ui.phase == .working || ui.phase == .hearing { ui.phase = listening ? .listening : .idle; ui.heard = "" }
                closeSession(); ensureSession()
            }
        }
    }

    // MARK: - screen (work)

    @discardableResult
    private func refreshMap(send: Bool) -> ScreenMap? {
        guard let app = Screen.targetApp() else { return nil }
        let m = Screen.build(app)
        map = m
        if send, m.hash != lastSentHash {
            live?.sendText(m.text, turnComplete: false)
            lastSentHash = m.hash
            Log.d("screen → \(app.localizedName ?? "?"): \(m.items.count) items, \(m.text.count / 4) tok, \(m.buildMs) ms")
        }
        return m
    }

    // MARK: - function calls (work)

    private func handle(_ calls: [LiveSession.Call], gen: Int) {
        lastClicked = nil
        guard gen == sessionGen else { Log.d("  (ignored \(calls.count) call(s) from a finished session)"); return }
        if waitingForReply && !taskActive {
            // the model's turn after an ask: it must wait for the user, not act on its own
            Log.d("  (ignored \(calls.count) call(s) while waiting for the user's reply)")
            ignoredWhileWaiting += 1
            if ignoredWhileWaiting >= 2 {   // it won't wait: fall back to a fresh session (the reply then arrives with MEMORY)
                waitingForReply = false
                DispatchQueue.main.async { [self] in closeSession(); ensureSession() }
                return
            }
            live?.sendToolResponses(calls.map { response($0, ["error": "wait for the user's reply to your question before doing anything"]) })
            return
        }
        if !taskActive { beginTask() }
        var responses: [[String: Any]] = []
        var settle: Settle = .none
        var terminal = false
        var skipRest: String?
        var askResponse: [String: Any]?
        if calls.count > 12 { Log.d("  ⚠️ \(calls.count) calls in one turn: keeping the first 12") }
        for c in calls.prefix(12) where !terminal {
            Log.d("→ \(c.name) \(compact(c.args))")
            if cancelled || gen != sessionGen {
                responses.append(response(c, ["error": "stopped by the user"])); continue
            }
            if let why = skipRest { responses.append(response(c, ["error": why])); continue }
            callLog.append(c.name)
            steps += 1
            if steps > Config.maxSteps {                // runaway model: end the task here
                Log.d("  step limit reached"); terminal = true; lastResult = "stopped: too many steps"; endCall = "limit"
                DispatchQueue.main.async { self.ui.show(.error, L("Stopped: too many steps. Try splitting the request", "وقفت: الطلب أخد خطوات كتير. جرّب تقسمه")) }
                continue
            }
            noteUnderstanding(c)
            if let refusal = refuse(c) {
                Log.d("  ⛔ \(refusal.tag)"); guards.append(refusal.tag)
                responses.append(response(c, ["error": refusal.message]))
                skipRest = "skipped: an earlier call in this turn was refused. Fix that first, then call again."
                continue
            }
            let (firstResult, s) = perform(c)
            var result = firstResult
            settle = max(settle, s)
            if result["error"] == nil, let line = describe(c) { trace.append(line) }
            if ["answer", "ask", "done"].contains(c.name) || userDeclined {
                terminal = true; endCall = userDeclined ? "declined" : c.name
                if c.name == "ask" {
                    askResponse = response(c, ["result": "shown to the user. Wait for their reply: call no function until they answer."])
                }
                continue
            }
            if c.args["finish"] as? Bool == true, result["error"] == nil {
                if let why = finishBlocked(s) {
                    Log.d("  ⛔ finish ignored (\(why.tag))"); guards.append("finish ignored: " + why.tag)
                    result["note"] = why.message
                } else {
                    Log.d("  (finish)"); terminal = true; finishedByModel = true; endCall = "finish"
                    if lastResult.isEmpty { lastResult = "done: \(result["result"] ?? "")" }
                    continue
                }
            }
            Log.d("  ✓ \(result["result"] ?? result["error"] ?? "page")")
            responses.append(response(c, result))
        }
        if cancelled { return }                         // Stop already ended the task and opened a new session
        if terminal {
            usleep(settle >= .nav ? 300_000 : 150_000)   // let the last action land before the next session looks at the screen
            if let ask = askResponse, gen == sessionGen {
                // keep this session for the reply: answer every call of the turn so the model can end its turn and wait
                waitingForReply = true; ignoredWhileWaiting = 0
                live?.sendToolResponses(responses + [ask])
                endTask("asked", recycle: false); return
            }
            endTask("done"); return
        }
        if settle != .none, !cancelled, !responses.isEmpty {
            let before = lastSentHash
            let oldPhotos = (map?.items ?? []).filter { $0.role == "img" && $0.label.hasPrefix("photo ") }
            let m = settledMap(settle, previous: before)
            var last = responses.removeLast()
            var r = last["response"] as? [String: Any] ?? [:]
            if let m, m.hash != before { r["screen"] = m.text; lastSentHash = m.hash; unchangedRun = 0 }
            else {
                r["screen"] = "unchanged"; unchangedRun += 1
                if unchangedRun >= 2 {
                    r["warning"] = "\(unchangedRun) actions in a row had no visible effect. Don't repeat them and don't wander " +
                        "(back, reload, side menus): answer with what you found so far, or ask the user."
                    guards.append("no-effect warning")
                }
            }
            // say plainly when a photo got bigger or smaller (zoom buttons often have no name)
            if let m {
                let notes: [String] = m.items.compactMap { n in
                    guard n.role == "img", n.label.hasPrefix("photo "),
                          let o = oldPhotos.min(by: { hypot($0.center.x - n.center.x, $0.center.y - n.center.y) < hypot($1.center.x - n.center.x, $1.center.y - n.center.y) }),
                          hypot(o.center.x - n.center.x, o.center.y - n.center.y) < 40 else { return nil }
                    let a0 = o.rect.width * o.rect.height, a1 = n.rect.width * n.rect.height
                    guard a0 > 0, abs(a1 - a0) / a0 > 0.05 else { return nil }
                    return "photo \(n.id) got \(a1 > a0 ? "BIGGER (zoomed in)" : "SMALLER (zoomed out)"): \(Int(o.rect.width))x\(Int(o.rect.height)) → \(Int(n.rect.width))x\(Int(n.rect.height))"
                }
                if !notes.isEmpty {
                    r["change"] = notes.joined(separator: "; "); Log.d("  📐 " + notes.joined(separator: "; "))
                    // the icon just pressed did that: remember it, so it shows as icon:zoom-in / icon:zoom-out next time
                    if notes.count == 1, let it = lastClicked, it.label == "icon" {
                        Screen.learn(m.app, at: it.center, name: notes[0].contains("BIGGER") ? "zoom-in" : "zoom-out")
                    }
                }
            }
            Log.d("  screen after: \(m.map { $0.hash != before ? "changed, \($0.items.count) items, \($0.text.count / 4) tok" : "unchanged" } ?? "none")")
            last["response"] = r
            responses.append(last)
        }
        // keep the goal in front of the model on every step (long tasks can push the request out of its context)
        if !intent.isEmpty, var last = responses.popLast() {
            var r = last["response"] as? [String: Any] ?? [:]
            r["task"] = "goal: \(intent)" + (doneWhen.isEmpty ? "" : " | done when: \(doneWhen)") + " | step \(steps)/\(Config.maxSteps)"
            last["response"] = r
            responses.append(last)
        }
        guard gen == sessionGen else { return }
        live?.sendToolResponses(responses)
    }

    // MARK: - understanding before acting (work)

    /// Calls that change something on screen. The first one of a request must say what the model understood.
    private static let changing: Set<String> = ["click", "type_text", "press_keys", "open_app", "quit_app"]

    /// Take what the model declared about the request (first call: intent, kind, done_when; target whenever it is given).
    private func noteUnderstanding(_ c: LiveSession.Call) {
        let a = c.args
        func str(_ k: String) -> String { (a[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        if steps == 1 { cue = Agent.questionCue(DispatchQueue.main.sync { ui.heard }) }
        if intent.isEmpty, !str("intent").isEmpty {
            intent = str("intent"); Log.d("  💡 \(intent)")
            let shown = intent
            DispatchQueue.main.async { self.ui.understood = shown }
        }
        if kind.isEmpty, !str("kind").isEmpty { kind = str("kind").lowercased() }
        isQuestion = kind == "question" || cue == .strong || (cue == .weak && kind.isEmpty)
        if doneWhen.isEmpty, !str("done_when").isEmpty { doneWhen = str("done_when"); Log.d("  🎯 done when: \(doneWhen)") }
        if !str("target").isEmpty, str("target") != target { target = str("target"); Log.d("  🔎 target: \(target)") }
    }

    /// Guards enforced in code, not only asked for in the prompt. nil = go ahead.
    private func refuse(_ c: LiveSession.Call) -> (tag: String, message: String)? {
        if Agent.changing.contains(c.name), intent.isEmpty || kind.isEmpty || doneWhen.isEmpty, !askedFirstFields {
            askedFirstFields = true     // once per task: a model that still leaves them out is not blocked forever
            return ("first action without intent/kind/done_when",
                    "Before the first action of a request, say what you understood: fill intent, kind, target and done_when " +
                    "on this call (done_when = what must be true on screen, or what must be answered, at the end). Then call it again.")
        }
        if ["click", "type_text", "press_keys", "open_app"].contains(c.name), target.lowercased().contains("unclear"),
           guards.filter({ $0.hasPrefix("unclear target") }).count < 2 {
            return ("unclear target",
                    "You marked the target as unclear. Don't act on a guess: call ask with the likely options you can see, " +
                    "by name. If you now know the exact item, put it in target and call again.")
        }
        if c.name == "done", isQuestion, steps > 1, refusals < 2 {     // done as the only call = chatter / "not for me"
            refusals += 1
            return ("done on a question",
                    "The user asked a question" + (intent.isEmpty ? "" : " (\(intent))") + ". Don't end with done: call answer " +
                    "with what you found (say plainly if you could not find it or are not sure), or ask.")
        }
        return nil
    }

    /// finish=true ends the task without looking at the screen again. Refuse it where that hides the result.
    private func finishBlocked(_ s: Settle) -> (tag: String, message: String)? {
        if isQuestion, refusals < 2 {
            refusals += 1
            return ("question", "Not finished: the user asked a question. Look at the new screen (read_page if needed) and call answer.")
        }
        if s >= .nav {
            return ("page or app loading", "Not finished: this step loads a page or opens an app. Look at the new screen first; " +
                    "then call answer (if the user must know something) or done.")
        }
        return nil
    }

    /// How sure the words alone make it that the user asked a question (the answer must be shown, not just a page opened).
    enum QuestionCue { case none, weak, strong }

    /// strong: "هل", "قديش", "شوف إذا", "check if", a question mark. weak: "شو", "مين", "وين", a leading "what/how/…",
    /// which also open commands and chatter, so they count only when the model didn't call the request an action.
    static func questionCue(_ text: String) -> QuestionCue {
        let s = text.lowercased()
        if s.contains("?") || s.contains("؟") { return .strong }
        for p in ["شوف إذا", "شوف اذا", "شوف ازا", "شوف إزا", "شوفلي إذا", "شوفلي اذا", "شوف لي إذا", "شوف لي اذا", "تأكد إذا", "تأكد اذا",
                  "تأكدلي", "اتأكد إذا", "اتأكد اذا", "check if", "check whether", "tell me", "find out", "let me know"] where s.contains(p) {
            return .strong
        }
        let words = s.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }).map(String.init)
        let strong: Set<String> = ["هل", "قديش", "قدّيش", "قلي", "قللي", "قوللي", "خبرني"]
        if words.contains(where: strong.contains) { return .strong }
        let weak: Set<String> = ["شو", "شنو", "كم", "مين", "وين", "ليش", "ليه", "فهمني"]
        if words.contains(where: weak.contains) { return .weak }
        let en: Set<String> = ["is", "are", "was", "were", "does", "did", "what", "what's", "whats", "how", "who", "where", "when", "which", "why"]
        return words.first.map(en.contains) == true ? .weak : .none
    }

    private func response(_ c: LiveSession.Call, _ r: [String: Any]) -> [String: Any] {
        ["id": c.id, "name": c.name, "response": r]
    }

    enum Settle: Int, Comparable { case none, light, nav, app
        static func < (a: Settle, b: Settle) -> Bool { a.rawValue < b.rawValue } }

    /// Let the UI react, then read the screen again once it holds still. A fixed wait either reads a menu or sheet
    /// half-way through its animation (the model sees "unchanged" and clicks again) or, on pages that never stop
    /// changing (Facebook), waits far too long. So: poll until two reads in a row match, within a time budget.
    private func settledMap(_ s: Settle, previous: Int?) -> ScreenMap? {
        let start = Date()
        if s == .nav, let app = map?.app {
            Screen.waitForPage(app, previousURL: map?.url, timeout: 3)
            usleep(120_000)
        } else {
            usleep(s == .app ? 400_000 : 150_000)
        }
        let polled = Date()
        // light: a menu or sheet appears within ~1 s; nav/app: a single-page app keeps building after "loaded"
        let budget: TimeInterval = s >= .nav ? 2.0 : 1.0
        let minWait: TimeInterval = s >= .nav ? 0.3 : 0.35      // how long "nothing changed yet" is worth waiting for
        var m = refreshMap(send: false)
        while let cur = m, Date().timeIntervalSince(polled) < budget {
            let elapsed = Date().timeIntervalSince(start)
            let thin = s >= .nav && cur.items.count < 25
            if cur.hash == previous && elapsed < minWait + 0.15 || thin {
                usleep(150_000); m = refreshMap(send: false); continue      // not changed yet / still nearly empty
            }
            usleep(120_000)
            guard let next = refreshMap(send: false) else { break }
            m = next
            if next.hash == cur.hash { break }                          // stable
        }
        if Date().timeIntervalSince(start) > 2.5 { Log.d(String(format: "  (settle took %.1f s)", Date().timeIntervalSince(start))) }
        return m
    }

    private func status(_ s: String) { DispatchQueue.main.async { self.ui.status = s } }

    private func perform(_ c: LiveSession.Call) -> ([String: Any], Settle) {
        let a = c.args
        switch c.name {
        case "answer", "ask":
            let text = (a["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            finishedByModel = true
            lastResult = (c.name == "ask" ? "you asked: " : "you answered: ") + text
            Log.d("  💬 \(text.replacingOccurrences(of: "\n", with: " ⏎ "))")
            DispatchQueue.main.async { self.ui.show(c.name == "ask" ? .question : .answer, text) }
            return (["result": c.name == "ask" ? "shown; the user will reply by voice or typing" : "shown to the user"], .none)

        case "done":
            finishedByModel = true
            if lastResult.isEmpty { lastResult = "done (\(steps - 1) actions)" }
            return (["result": "ok"], .none)

        case "read_page":
            guard let app = map?.app ?? Screen.targetApp() else { return (["error": "no window"], .none) }
            status(L("Reading the page", "عم اقرا الصفحة"))
            let t = Screen.readPage(app)
            Log.d("  read_page: \(t.count) chars")
            if isQuestion {   // the answer is usually right here: say so, instead of wandering off the page
                return (["page": t, "hint": "If this text answers the user's question, call answer now. Don't navigate away (back, reload, menus)."], .none)
            }
            return (["page": t], .none)

        case "open_app":
            let name = a["name"] as? String ?? ""
            status(L("Opening ", "عم افتح ") + name)
            let (r, _) = Actions.openApp(name)
            return (["result": r], .app)

        case "quit_app":
            let name = a["name"] as? String ?? ""
            guard let app = map?.app ?? Screen.targetApp() else { return (["error": "no app"], .none) }
            if !gate(Safety.risk(of: "quit"), L("Quit ", "بدي سكّر ") + name, app: app, at: nil) { return declined() }
            status(L("Quitting ", "عم سكّر ") + name)
            let r = Actions.quitApp(name)
            return (r.hasPrefix("no running") || r.hasPrefix("could not") ? ["error": r] : ["result": r], .app)

        case "click":
            guard let m = map, let it = resolve(a, in: m) else { return (["error": "no element with that id/label on the current screen"], .none) }
            let double = a["double"] as? Bool ?? false, right = a["right"] as? Bool ?? false
            let risk = Safety.risk(of: it.label)
            if !gate(risk, L("Click “\(short(it.label))”", "بدي اكبس «\(short(it.label))»"), app: m.app, at: it.center) { return declined() }
            status(L("Clicking “\(short(it.label, 28))”", "عم اكبس «\(short(it.label, 28))»"))
            point(at: it.center)
            Actions.activate(m.app)
            let how = Actions.click(it, double: double, right: right)
            lastClicked = it
            return (["result": "\(how) \(it.role) \"\(it.label)\""], it.role == "link" || double ? .nav : .light)

        case "type_text":
            let text = a["text"] as? String ?? ""
            let submit = a["submit"] as? Bool ?? false
            let m = map
            let it = (a["id"] != nil || a["label"] != nil) ? m.flatMap { resolve(a, in: $0) } : nil
            if (a["id"] != nil || a["label"] != nil) && it == nil { return (["error": "no element with that id/label on the current screen"], .none) }
            let label = it?.label ?? focusedLabel(m)
            if Safety.looksSecret(label) { return (["error": "this looks like a password/code field: ask the user to type it"], .none) }
            let risk = Safety.risk(typing: text, into: label, submit: submit)
            if let app = m?.app ?? Screen.targetApp(),
               !gate(risk, L("Type “\(short(text))”", "بدي اكتب «\(short(text))»") + (submit ? L(" and press Enter", " واكبس Enter") : ""), app: app, at: it?.center) {
                return declined()
            }
            status(L("Typing", "عم اكتب"))
            if let it { point(at: it.center) }
            if let app = m?.app ?? Screen.targetApp() { Actions.activate(app) }
            let r = Actions.type(text, into: it, submit: submit)
            var out: [String: Any] = ["result": r]
            if let it {
                typedInto[it.id, default: 0] += 1
                if typedInto[it.id]! >= 3 {
                    out["warning"] = "You have typed \(typedInto[it.id]!) different values into this same field. Stop guessing: " +
                        "submit (Next/Enter) to see whether the value is accepted and read the message on screen, or ask the user."
                }
            }
            return (out, submit ? .nav : .light)

        case "press_keys":
            let combo = a["combo"] as? String ?? ""
            guard let app = map?.app ?? Screen.targetApp() else { return (["error": "no app"], .none) }
            if !gate(Safety.risk(keys: combo, focused: focusedLabel(map)), L("Press ", "بدي اكبس ") + combo, app: app, at: nil) {
                return declined()
            }
            status("⌨︎ \(combo)")
            Actions.activate(app)
            let ok = Actions.press(combo)
            let nav = ["cmd+t", "cmd+w", "cmd+r", "cmd+[", "cmd+]", "ctrl+tab", "ctrl+shift+tab", "return", "enter", "cmd+q", "cmd+n", "cmd+down"]
                .contains(combo.lowercased().replacingOccurrences(of: " ", with: ""))
            return (ok ? ["result": "pressed \(combo)"] : ["error": "unknown key \(combo)"], nav ? .nav : .light)

        case "wait":
            let secs = min(5, max(0.3, (a["seconds"] as? Double) ?? Double(a["seconds"] as? Int ?? 1)))
            status(L("One moment…", "لحظة…"))
            usleep(useconds_t(secs * 1_000_000))
            return (["result": "waited \(secs) s"], .light)

        case "scroll":
            guard let app = map?.app ?? Screen.targetApp() else { return (["error": "no app"], .none) }
            let d = a["direction"] as? String ?? "down"
            status(d == "up" || d == "top" ? L("Scrolling up", "سكرول لفوق") : L("Scrolling down", "سكرول لتحت"))
            Actions.activate(app)
            return (["result": Actions.scroll(app, d)], .light)

        case "scroll_to":
            guard let app = map?.app ?? Screen.targetApp() else { return (["error": "no app"], .none) }
            let t = a["text"] as? String ?? ""
            status(L("Searching the page", "عم دوّر بالصفحة"))
            let (r, p) = Actions.scrollTo(app, t)
            if let p { point(at: p, click: false) }
            return (r.hasPrefix("text not found") ? ["error": r] : ["result": r], .light)

        default:
            return (["error": "unknown function \(c.name)"], .none)
        }
    }

    /// One action in plain words, for the working memory.
    private func describe(_ c: LiveSession.Call) -> String? {
        let a = c.args
        func q(_ k: String) -> String { "«\(String(describing: a[k] ?? "").prefix(70))»" }
        switch c.name {
        case "click":
            let how = (a["double"] as? Bool == true) ? "opened" : (a["right"] as? Bool == true) ? "right-clicked" : "clicked"
            let win = map.flatMap { m in m.text.range(of: "window=\"").map { r in m.text[r.upperBound...].prefix { $0 != "\"" } } }
            let line = "\(how) \(q("label"))" + (win.map { " in \(map?.app.localizedName ?? "") window «\($0.prefix(50))»" } ?? "")
            if how == "opened" { opened = String(line.dropFirst(7)) }
            return line
        case "type_text":
            return "typed \(q("text"))" + ((a["label"] as? String).map { " into «\($0.prefix(40))»" } ?? "") + ((a["submit"] as? Bool == true) ? " + Enter" : "")
        case "press_keys": return "keys \(a["combo"] ?? "")"
        case "open_app": return "switched to \(a["name"] ?? "")"
        case "quit_app": return "quit \(a["name"] ?? "")"
        case "scroll": return "scrolled \(a["direction"] ?? "")"
        case "scroll_to": return "showed \(q("text"))"
        case "read_page": return "read the page"
        default: return nil
        }
    }

    /// Front app, window and page right now (cheap: two AX reads).
    static func whereNow() -> String {
        guard let app = Screen.targetApp() else { return "" }
        var s = app.localizedName ?? "?"
        if let w = AX.window(app), let t = AX.str(w, kAXTitleAttribute) { s += " — window «\(t.prefix(90))»" }
        return s
    }

    /// The user said no: stop the whole task (the model would otherwise try another way).
    private func declined() -> ([String: Any], Settle) {
        if cancelled { return (["error": "stopped by the user"], .none) }    // Stop pressed: stopTask handles the rest
        userDeclined = true
        lastResult = "the user declined the action, task stopped"
        DispatchQueue.main.async { self.ui.show(.info, L("OK, I didn't do anything", "تمام، ما عملت شي"), seconds: 2) }
        return (["error": "the user declined"], .none)
    }

    /// Ghost cursor: glide there (and ripple); give the glide a head start so the action lands with it.
    private func point(at p: CGPoint, click: Bool = true) {
        var dur: TimeInterval = 0
        DispatchQueue.main.sync { dur = cursor.move(to: p) }
        usleep(useconds_t(min(dur, 0.45) * 1_000_000))   // arrive first, then click
        if click { DispatchQueue.main.async { self.cursor.click(at: p) } }
    }

    /// Safety gate: asks the user (panel buttons) when the current mode requires it. Blocks the work queue.
    private func gate(_ risk: Risk, _ title: String, app: NSRunningApplication, at p: CGPoint?) -> Bool {
        let mode = SafetyMode.current
        guard Safety.needsApproval(risk, mode) else { return true }
        Log.d("  approval needed (\(risk), mode \(mode.title)): \(title)")
        if let auto = Config.env["MOUSIFY_AUTO_APPROVE"] {          // tests only: answer the approval automatically after 2 s
            DispatchQueue.main.async { [self] in
                ui.phase = .approval
                ui.approval = UIModel.Approval(title: title, detail: "\(app.localizedName ?? "") · \(risk.arabic) · \(L("mode", "وضع")) \(mode.title)") { _ in }
                if let p { cursor.move(to: p); cursor.waitRing(at: p) }
            }
            usleep(2_000_000)
            DispatchQueue.main.async { [self] in ui.approval = nil; cursor.waitRing(at: nil); if ui.phase == .approval { ui.phase = .working } }
            Log.d("  approval (auto): \(auto)")
            return auto == "yes"
        }
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        DispatchQueue.main.async { [self] in
            if let p { cursor.move(to: p); cursor.waitRing(at: p) }
            ui.phase = .approval
            ui.approval = UIModel.Approval(title: title, detail: "\(app.localizedName ?? "") · \(risk.arabic) · \(L("mode", "وضع")) \(mode.title)") { [weak self] yes in
                guard let self, self.ui.approval != nil else { return }
                ok = yes
                self.ui.approval = nil
                self.cursor.waitRing(at: nil)
                if self.ui.phase == .approval { self.ui.phase = .working }
                self.panel.focusForTyping(false)
                sem.signal()
            }
            panel.focusForTyping(true)
            NSSound(named: "Tink")?.play()
        }
        if sem.wait(timeout: .now() + 90) == .timedOut {
            DispatchQueue.main.async { self.ui.approval?.decide(false) }
            return false
        }
        Log.d("  approval: \(cancelled ? "stopped" : ok ? "yes" : "no")")
        return ok && !cancelled
    }

    /// id → element, verified against the label the model copied (models sometimes swap ids).
    private func resolve(_ a: [String: Any], in m: ScreenMap) -> Item? {
        let id = (a["id"] as? Int) ?? (a["id"] as? Double).map(Int.init) ?? (a["id"] as? String).flatMap { Int($0) }
        let byId = id.flatMap { i in m.items.first { $0.id == i } }
        guard let raw = a["label"] else { return byId }
        let want = "\(raw)".lowercased().trimmingCharacters(in: .whitespaces)
        if want.isEmpty { return byId }
        func matches(_ it: Item) -> Bool { let l = it.label.lowercased(); return l == want || l.hasPrefix(want + "=") || l.hasPrefix(want + " [") }
        if let it = byId, matches(it) || it.label.lowercased().contains(want) { return it }
        let fixed = m.items.first(where: matches)
            ?? byId.flatMap { $0.label.lowercased().contains(want) ? $0 : nil }
            ?? m.items.first { $0.label.lowercased().contains(want) }
        if let f = fixed, f.id != byId?.id { Log.d("  🔧 id \(id ?? -1) → \(f.id) (label «\(want)»)") }
        if let f = fixed { return f }
        // the id's element has another label and nothing matches: clicking it would hit the wrong control
        func base(_ l: String) -> Substring { l.lowercased().prefix { $0 != "=" } }
        // unnamed element, a longer label than the screen's, or a field whose value changed since: trust the id
        if let it = byId, it.label.isEmpty || want.contains(it.label.lowercased()) || base(it.label) == base(want) { return it }
        if let it = byId { Log.d("  ✋ id \(it.id) is «\(it.label.prefix(40))», not «\(want.prefix(40))»: refused") }
        return nil
    }

    private func focusedLabel(_ m: ScreenMap?) -> String {
        guard let m, let r = m.text.range(of: " focus=") else { return "" }
        let id = Int(m.text[r.upperBound...].prefix { $0.isNumber }) ?? -1
        return m.items.first { $0.id == id }?.label ?? ""
    }

    private func short(_ s: String, _ n: Int = 40) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }
    private func compact(_ a: [String: Any]) -> String {
        a.map { "\($0.key)=\(String(describing: $0.value).prefix(60))" }.sorted().joined(separator: " ")
    }
}
