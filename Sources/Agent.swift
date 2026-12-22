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
    private var lastItem: Item?                // work queue: the item of the last click or typing
    private var pressedInVain: AXUIElement?    // work queue: pressed a moment ago, and nothing on screen changed
    private var atPress: (gist: Int, whole: Bool, called: String)?   // work queue: what was there when the last click happened, and what the model called the item
    private var seen: Look.Picture?            // work queue: the picture the model looked at last
    private var before: Look.Picture?          // work queue: what the last click was made on, just before it (never sent)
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
    private var costKnown = false              // the model's API told what this task took
    private var callLog: [String] = []         // every call of the task, for the task record
    private var guards: [String] = []          // which guards fired, for the task record
    private var endCall = ""                   // answer | ask | done | finish | "" (how the task ended)
    private var awaitingReply = false          // main: the last task ended with ask; keep its session for the reply
    private var waitingForReply = false        // work: same, read where the model's calls arrive
    private var ignoredWhileWaiting = 0        // work: calls the model made anyway while it should wait
    private var carriedOn = false              // work: this task already survived one dropped connection
    private var askedModel: Date?              // work: when the model got something to think about, nil once it has reacted
    private var pages: Set<String> = []        // work: the pages this request has been to
    private var request = ""                   // work: the user's words
    private var away = ""                      // work: what is scrolled away, as the model was told
    private var acted = 0                      // work: actions of the running task that worked
    private var pending = false                // work: one of them has not shown any effect so far
    private var worked = false                 // work: at least one of them has
    private var warned: Set<String> = []       // work: objections that are made only once per task
    private var shown = ""                     // work: everything the model got to read for this request
    private var owed: [Step] = []              // work: calls of its own plan that never ran,
    private var turns = 0                      // work: by the turn they were part of,
    private var resumed: Set<Int> = []         // work: and the plans it went on with all the same
    private var stuck = false                  // work: the last thing the model heard was a refusal or an error
    private var lastChanges: (did: [String], at: Date) = ([], .distantPast)      // work: what the request before this one changed
    private var kept: [URL] = []               // work: the files that were saved or moved last («ابعتها», "send it")
    private var toldUser = false               // work: the app itself has said in this task what was done
    private var filed = ""                     // work: what the last of these calls did, for the working memory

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
        ui.onPictures = { [weak self] on in self?.setPictures(on) }
        ui.onSubmitText = { [weak self] t in self?.submitText(t) }
        ui.onTypingChanged = { [weak self] on in self?.panel.focusForTyping(on) }
        ui.device = ""
        Look.warmUp()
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
            if ui.message?.kind != .question { ui.message = nil }          // the question stays readable while it is answered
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
            if ok { go() } else { ui.show(.error, L("Mousify may not use the microphone yet. Turn it on in the settings, then try again", "لا يوجد إذن لاستخدام الميكروفون. فعّل Mousify في الإعدادات ثم حاول مجدداً"), fix: .microphone) }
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
                if m.hash != lastSentHash { ctx = told(m) + "\n\n"; lastSentHash = m.hash } else { ctx = "(screen unchanged)\n\n" }
                ctx += Prompt.first + "\n\n"
            }
            live?.sendText(ctx + "COMMAND (typed" + (UIModel.isArabic(text) ? "" : ", in English: answer in English") + (Speech.isStandard(text) ? ", in \(Speech.standard): answer in it" : "") + "): " + text, turnComplete: true)
            askedModel = Date()
        }
    }

    /// Stop button: abandon the running task and start a clean session (the model forgets the half-done task).
    func stopTask() {
        cancelled = true
        if let a = ui.approval { a.decide(false) }
        cursor.waitRing(at: nil)
        ui.show(.info, L("Stopped", "تم الإيقاف"), seconds: 1.5)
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

    /// Let the model ask for a picture (Look), or not. A running task goes on as it is: the next one gets a new session anyway.
    func setPictures(_ on: Bool) {
        Look.wanted = on; ui.pictures = on
        if !taskActiveOnMain { closeSession(); if listening { ensureSession() } }
        Look.warmUp()
        if on, !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            ui.show(.info, L("Turn Mousify on under Screen Recording, then open it again", "فعّل Mousify في إعدادات Screen Recording ثم افتحه من جديد"), seconds: 15, fix: .screen)
        } else {
            ui.show(.info, on ? L("Pictures: when needed", "الصور: عند الحاجة") : L("Pictures: off", "الصور: متوقفة"), seconds: 2)
        }
    }
    private var taskActiveOnMain: Bool { ui.phase == .working || ui.phase == .approval }

    private func checkAccessibility() -> Bool {
        if AXIsProcessTrusted() { return true }
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        ui.show(.error, L("Mousify needs Accessibility access to see the screen and click for you. Turn it on, then try again", "يحتاج Mousify إذن Accessibility ليرى الشاشة ويضغط بدلاً عنك. فعّله ثم حاول مجدداً"), fix: .accessibility)
        return false
    }

    // MARK: - session (main)

    private func ensureSession() {
        if let l = live, !l.closed { return }
        let engine = Engine.current
        let keyName = engine == .gpt ? "OPENAI_API_KEY" : "GEMINI_API_KEY"
        guard let key = engine == .gpt ? Config.openAIKey() : Config.apiKey() else {
            ui.show(.error, L("This engine needs your own \(engine == .gpt ? "OpenAI" : "Gemini") key", "يحتاج هذا المحرك إلى مفتاح \(engine == .gpt ? "OpenAI" : "Gemini") خاص بك"), fix: .key); ui.phase = .idle; return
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
                let stop: Set<String> = ["وقف", "وقّف", "وقفي", "خلص", "خلاص", "بس", "stop", "cancel", "توقف", "توقّف", "اوقف", "أوقف", "قف", "كفى", "إلغاء"]
                if words.count <= 3, words.contains(where: { stop.contains($0) }) {
                    Log.d("heard stop word: \(self.barge)"); self.barge = ""; self.stopTask(); return
                }
                return
            }
            self.ui.heard += t
        } }
        s.onSaid = { [weak self] t in self?.work.async { self?.said += t; self?.askedModel = Date() } }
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
                if self.taskActive { self.tokensIn += p; self.tokensOut += r; self.costKnown = true } else { TaskLog.lateUsage(prompt: p, response: r) }
                Log.d("  usage: prompt \(p) · response \(r)")
            }
        }
        s.onCancelled = { ids in Log.d("live: tool calls cancelled \(ids)") }
        s.onClosed = { [weak self] why in DispatchQueue.main.async { self?.sessionClosed(why, gen) } }
        if engine == .flash { s.connect(apiKey: key, system: Prompt.system + Prompt.flashNote, tools: Prompt.flashTools) }
        else { s.connect(apiKey: key, system: Prompt.system, tools: Prompt.tools) }
        // each command gets a fresh session; carry a short memory of the last commands for follow-ups
        memory.removeAll { Date().timeIntervalSince($0.at) > 30 * 60 }
        let topic = Files.topic.map { "TOPIC FOLDER: \(Files.short($0)) (screenshots and files go there unless the user names another place)" }
        let note: String? = memory.isEmpty ? topic : "MEMORY (this conversation so far, oldest first; use it to understand what the user refers to):\n"
            + memory.map { m -> String in
                let mins = Int(Date().timeIntervalSince(m.at) / 60)
                return "- " + (mins >= 1 ? "(\(mins) min ago) " : "") + m.text + (m.place.isEmpty ? "" : "\n  ended on: \(m.place)")
            }.joined(separator: "\n")
            + (lastOpened.isEmpty ? "" : "\nLAST ITEM YOU OPENED: \(lastOpened)") + (topic.map { "\n" + $0 } ?? "")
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
        let reason = why ?? ""
        var refused = reason.contains("1007") || reason.contains("1008") || reason.contains("flash 4")
        // the speech word list is new: if the Live setup is refused, drop it once and carry on without it
        if Engine.current == .live, !Config.vocabulary.isEmpty, reason.contains("1007") || reason.lowercased().contains("vocabulary") {
            Config.vocabRejected = true; refused = false
            Log.d("live: setup refused with the word list, retrying without it")
        }
        let asked = ui.phase == .working && !ui.heard.isEmpty          // a request that got no call yet counts, too
        work.async { [self] in
            let go = !refused && (taskActive ? !carriedOn && !cancelled : asked)
            if go { beginTask(); carriedOn = true } else if taskActive { endTask("session closed", recycle: false) }
            DispatchQueue.main.async { [self] in if go { carryOn() } else { afterClose(reason, refused) } }
        }
    }

    private func afterClose(_ reason: String, _ refused: Bool) {
        resetPhase()
        if !(reason.contains("goAway") || reason.contains(" 1000") || Config.vocabRejected && !refused && reason.contains("1007")) {
            failures = failures.filter { Date().timeIntervalSince($0) < 30 } + [Date()]
            ui.show(.error, refused ? L("The model refused the session: ", "رفض النموذج الجلسة: ") + reason.prefix(120) : L("Connection to the model dropped", "انقطع الاتصال بالنموذج"))
        }
        if listening {
            if failures.count >= 3 { stopListening(); ui.show(.error, L("The connection keeps dropping. Try again later", "الاتصال ينقطع باستمرار. حاول بعد قليل")); return }
            ensureSession()
        } else if ui.phase != .idle {
            ui.phase = .idle
        }
    }

    /// The connection dropped in the middle of a request: open a new one and go on from the screen as it is now.
    private func carryOn() {
        let command = ui.heard
        ensureSession()
        guard live != nil else { work.async { self.endTask("session closed", recycle: false) }; return }
        work.async { [self] in
            guard taskActive, let m = refreshMap(send: false) else { return }
            Log.d("  (carrying on in a new session)")
            lastSentHash = m.hash
            live?.sendText(told(m) + "\n\nThe connection dropped in the middle of a request. Go on from this screen; don't repeat what is done.\n"
                + (intent.isEmpty ? "" : "goal: \(intent)\n") + (doneWhen.isEmpty ? "" : "done when: \(doneWhen)\n")
                + (trace.isEmpty ? "" : "done so far: \(trace.joined(separator: " → "))\n") + "COMMAND: " + command, turnComplete: true)
            askedModel = Date()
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
            work.async { self.askedModel = Date() }
        }
    }

    private func idleCheck() {
        guard ui.phase != .working, ui.phase != .approval else { lastActivity = Date(); work.async { self.reviveModel() }; return }
        if live != nil && Date().timeIntervalSince(lastActivity) > Config.idleTimeout {
            Log.d("idle: closing session")
            if listening { stopListening() } else { closeSession(); ui.phase = .idle }
        }
    }

    /// A Live model sometimes falls silent in the middle of a request. After a while that counts as a dropped connection:
    /// the request goes on in a new session. (The Smart engine has time limits of its own.)
    private func reviveModel() {
        guard Engine.current != .flash, let t = askedModel, Date().timeIntervalSince(t) > 15 else { return }
        askedModel = nil
        let gen = sessionGen
        DispatchQueue.main.async { self.sessionClosed("nothing from the model for 15 s", gen) }
    }

    // MARK: - task lifecycle (work)

    private func beginTask() {
        if taskActive { return }
        taskActive = true; cancelled = false; steps = 0; taskStart = Date(); tokensIn = 0
        finishedByModel = false; said = ""; userDeclined = false; trace = []; intent = ""; opened = ""; nudged = false; typedInto = [:]
        kind = ""; target = ""; doneWhen = ""; isQuestion = false; cue = .none; askedFirstFields = false; refusals = 0; unchangedRun = 0
        tokensOut = 0; costKnown = false; turns = 0; callLog = []; guards = []; endCall = ""; carriedOn = false; pressedInVain = nil; seen = nil; pages = []
        request = ""; toldUser = false; acted = 0; pending = false; worked = false; warned = []; owed = []; resumed = []; stuck = false; shown = (map?.text ?? "") + away
        DispatchQueue.main.async { self.ui.phase = .working }
    }

    private func endTask(_ why: String, recycle: Bool = true) {
        guard taskActive else { return }
        taskActive = false; askedModel = nil
        Actions.unpark()
        if recycle { sessionGen += 1 }      // retire the session now: calls still queued for it must not run
        let result = lastResult; lastResult = ""
        let did = trace, meant = intent, item = opened
        lastChanges = (worked ? did.filter { l in !["read ", "looked ", "scrolled ", "showed ", "saved "].contains { l.hasPrefix($0) } } : [], Date())
        let secs = Date().timeIntervalSince(taskStart)
        let asked = endCall == "ask"
        let record: [String: Any] = [
            "at": ISO8601DateFormatter().string(from: taskStart), "engine": Engine.current.rawValue, "model": Engine.current.model,
            "intent": meant, "kind": kind, "target": target, "done_when": doneWhen, "question": isQuestion,
            "end": why, "end_call": endCall, "result": result, "steps": steps, "calls": callLog, "did": did, "guards": guards,
            "secs": (secs * 100).rounded() / 100, "tokens_in": tokensIn, "tokens_out": tokensOut, "answers": turns,
        ]
        // Live tells what a task took only when its turn is complete, and answer or done ends the task before that. One answer costs about
        // 0.8 cents there: everything sent so far is billed again each time, and most of it is the prompt (measured in December 2026).
        Log.d(String(format: "task end (%@): %d steps in %d answers of the model, %.2f s, ", why, steps, turns, secs)
            + (costKnown || Engine.current != .live ? String(format: "%d input tokens ≈ $%.4f", tokensIn, Double(tokensIn) * 0.75 / 1e6) : String(format: "about $%.3f", Double(turns) * 0.008)))
        let worked = ["done", "finish"].contains(endCall) && why == "done"
        DispatchQueue.main.async { [self] in
            ui.status = ""
            if ui.phase == .working || ui.phase == .approval {
                ui.phase = listening ? .listening : .idle
                if worked, ui.message == nil { ui.finish(true) }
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
        askedModel = nil
        let s = said.trimmingCharacters(in: .whitespacesAndNewlines), talked = !s.isEmpty && !finishedByModel
        let asks = talked && (s.hasSuffix("?") || s.hasSuffix("؟"))
        if talked, taskActive, toldUser, !asks, !isQuestion { Log.d("  💬 (aloud, not shown) \(s)"); said = ""; endTask("done"); return }      // the user knows already
        if talked {      // instead of calling answer or ask: show it rather than lose it, and keep the session for the reply to a question
            Log.d("  💬 (aloud) \(s)")
            DispatchQueue.main.async { self.ui.show(asks ? .question : .answer, s) }
        }
        said = ""
        let nudge = "(You ended your turn without calling any function, so the user saw nothing. Handle the request now " +
            "with function calls: answer for a question, actions for a command, done if nothing is needed.)"
        if taskActive {
            if (steps == 0 || stuck) && s.isEmpty && !nudged { nudged = true; Log.d("  (no function call: nudging once)"); live?.sendText(nudge, turnComplete: true); askedModel = Date(); return }
            if steps == 0 && s.isEmpty { DispatchQueue.main.async { self.ui.show(.info, L("No answer this time. Try saying it another way", "لم أصل إلى جواب. حاول صياغته بطريقة أخرى"), seconds: 4) } }
            if talked { endCall = asks ? "ask" : "answer"; guards.append("talked"); lastResult = "you \(asks ? "asked" : "answered"): \(s)" }
            endTask(asks ? "asked" : finishedByModel ? "done" : "turn complete", recycle: !asks)
        } else {
            DispatchQueue.main.async { [self] in
                if awaitingReply { return }              // the ask's turn ending: keep the session for the reply
                // the user spoke but the model only talked (or stayed silent): ask it once to act properly
                if ui.phase == .working, s.isEmpty, !ui.heard.trimmingCharacters(in: .whitespaces).isEmpty, !voiceNudged {
                    voiceNudged = true; Log.d("  (no function call: nudging once)")
                    live?.sendText(nudge, turnComplete: true); work.async { self.askedModel = Date() }; return
                }
                if voiceNudged, s.isEmpty, ui.phase == .working { ui.show(.info, L("No answer this time. Try saying it another way", "لم أصل إلى جواب. حاول صياغته بطريقة أخرى"), seconds: 4) }
                let heard = ui.heard.trimmingCharacters(in: .whitespacesAndNewlines)
                if !heard.isEmpty {
                    let arabic = heard.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
                    var t = "user said: «\(heard.prefix(160))»" + (arabic ? "" : " (speech transcript, may be misheard)")
                    t += "\n  result: " + (s.isEmpty ? "nothing was done (no action)" : "you replied: \(s.prefix(200))")
                    memory.append(Memory(at: Date(), text: t, place: ""))
                    if memory.count > 6 { memory.removeFirst() }
                }
                if ui.phase == .working || ui.phase == .hearing { ui.phase = listening ? .listening : .idle; ui.heard = "" }
                if asks { awaitingReply = true; return }
                closeSession(); ensureSession()
            }
        }
    }

    // MARK: - screen (work)

    /// What a picture shows, for a model that doesn't see (Eyes). On the picture of a wide page they point a little beside the thing:
    /// so for a place they look twice, the second time from closer up.
    private func eyes(_ picture: Look.Picture, _ question: String) -> (words: [String: Any], at: CGPoint?) {
        let (told, at, read, wrote) = Eyes.look(at: picture, question)
        tokensIn += read; tokensOut += wrote
        guard let at, let (part, whole) = Look.closer(picture, at) else { return (told, at) }
        let (_, exact, more, said) = Eyes.look(at: part, "\(question) It was seen near the middle of this part: \(told["seen"] ?? ""). Where exactly is it?")
        tokensIn += more; tokensOut += said
        return (told, exact.map(whole) ?? at)
    }

    /// The screen as the model gets it: what is visible, and the names of what is scrolled away.
    private func told(_ m: ScreenMap) -> String { away = Screen.glance(m); shown += m.text + away; return m.text + away }

    @discardableResult
    private func refreshMap(send: Bool) -> ScreenMap? {
        guard let app = Screen.targetApp() else { return nil }
        let m = Screen.build(app)
        map = m
        if send, m.hash != lastSentHash {
            live?.sendText(told(m) + "\n\n" + Prompt.first, turnComplete: false)
            lastSentHash = m.hash
            Log.d("screen → \(app.localizedName ?? "?"): \(m.items.count) items, \(m.text.count / 4) tok, \(m.buildMs) ms")
        }
        return m
    }

    // MARK: - function calls (work)

    private func handle(_ calls: [LiveSession.Call], gen: Int) {
        guard gen == sessionGen else { Log.d("  (ignored \(calls.count) call(s) from a finished session)"); return }
        askedModel = nil
        if waitingForReply && !taskActive {
            // the model's turn after an ask: it must wait for the user, not act on its own
            Log.d("  (ignored \(calls.count) call(s) while waiting for the user's reply)")
            ignoredWhileWaiting += 1
            if ignoredWhileWaiting >= 2 {   // it won't wait: fall back to a fresh session (the reply then arrives with MEMORY)
                waitingForReply = false
                DispatchQueue.main.async { [self] in closeSession(); ensureSession() }
                return
            }
            live?.sendToolResponses(calls.map { response($0, ["error": "wait for the user's reply to your question before doing anything"]) }, wait: true)
            return
        }
        if !taskActive { beginTask() }
        turns += 1
        var responses: [[String: Any]] = []
        var settle: Settle = .none
        var terminal = false, failed = false
        var skipRest: String?
        var askResponse: [String: Any]?
        if calls.count > 12 { Log.d("  ⚠️ \(calls.count) calls in one turn: keeping the first 12") }
        for c in calls.prefix(12) where !terminal {
            Log.d("→ \(c.name) \(compact(c.args))")
            if cancelled || gen != sessionGen {
                responses.append(response(c, ["error": "stopped by the user"])); continue
            }
            if skipRest == nil, failed, !Agent.stillFine(c) { skipRest = "skipped: an earlier call in this turn failed. Put that right first, then make this call again, too." }
            if let why = skipRest { owe(c); responses.append(response(c, ["error": why])); continue }
            callLog.append(c.name)
            steps += 1
            if steps > Config.maxSteps {                // runaway model: end the task here
                Log.d("  step limit reached"); terminal = true; lastResult = "stopped: too many steps"; endCall = "limit"
                DispatchQueue.main.async { self.ui.show(.error, L("Stopped: too many steps. Try splitting the request", "توقفت لأن الطلب احتاج خطوات كثيرة. حاول تقسيمه")) }
                continue
            }
            noteUnderstanding(c)
            if let refusal = refuse(c) {
                Log.d("  ⛔ \(refusal.tag)"); guards.append(refusal.tag)
                if refusal.tag.hasPrefix("first action") { owe(c) }             // nothing is wrong with the call itself
                responses.append(response(c, ["error": refusal.message]))
                skipRest = "skipped: an earlier call in this turn was refused. Fix that first, then make this call again, too."
                continue
            }
            lastItem = nil; atPress = nil; before = nil
            let objections = guards.count
            let (firstResult, s) = perform(c)
            var result = firstResult
            settle = max(settle, s)
            for k in ["page", "seen", "words"] { if let t = result[k] as? String { shown += "\n" + t } }
            if result["error"] == nil, let line = describe(c) { trace.append(line); madeUp(by: c) }
            if result["error"] != nil, Agent.changing.contains(c.name), !guards.dropFirst(objections).contains(where: { $0.hasPrefix("already") }) { failed = true }     // what is on already needs no click
            if result["error"] == nil, Agent.filing.contains(c.name) { worked = true }          // these say themselves whether it went well, and change nothing on screen
            if result["error"] == nil, s != .none {
                acted += 1
                if ["open_url", "open_app", "quit_app"].contains(c.name) { worked = true } else if Agent.changing.contains(c.name) { pending = true }      // the first three say themselves whether it went well
            }
            if ["answer", "ask", "done"].contains(c.name) || userDeclined {
                terminal = true; endCall = userDeclined ? "declined" : lastResult.hasPrefix("you answered") ? "answer" : c.name
                if c.name == "ask" {
                    askResponse = response(c, ["result": "shown to the user. Wait for their reply: call no function until they answer."])
                }
                continue
            }
            if c.args["finish"] as? Bool == true, result["error"] == nil {
                if let why = finishBlocked(s, c) {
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
                live?.sendToolResponses(responses + [ask], wait: true)
                endTask("asked", recycle: false); return
            }
            endTask("done"); return
        }
        if settle != .none, !cancelled, !responses.isEmpty {
            let old = map
            let m = settledMap(settle, since: old)
            var last = responses.removeLast()
            var r = last["response"] as? [String: Any] ?? [:]
            pressedInVain = nil
            let still = atPress.map { p in m?.gist(whole: p.whole) == p.gist } ?? (m?.hash == lastSentHash)      // nothing in the text says that it had an effect
            let look = still ? newLook() : nil, icon = lastItem?.label == "icon" ? lastItem : nil
            if pending, !still || look != nil { worked = true; pending = false }
            var name = seen?.isSheet == true ? atPress?.called ?? "" : ""                                       // what the model saw in that icon
            if let look {
                r["look"] = "it looks different now"
                if Engine.current.sees { r["look"] = "it looks different now: see the picture"; last["picture"] = look.jpeg; seen = look }
                else if let was = before, let now = eyes(Look.pair(was, look, lastItem?.rect), "What changed?").words["seen"] { r["look"] = "it looks different now: \(now)" }
                Log.d("  👁 it looks different now (\(look.jpeg.count / 1024) KB)")
            }
            if let m, m.hash != lastSentHash {
                r["screen"] = told(m); lastSentHash = m.hash; unchangedRun = 0
                if still, look == nil, lastItem != nil {      // it was scrolled to, or the browser changed something of its own
                    pressedInVain = lastItem?.el
                    r["warning"] = "about the click itself: " + noEffect
                }
                if let u = old?.url { pages.insert(u) }
                if let u = m.url, pages.insert(u).inserted, isQuestion, pages.count > 4 {
                    r["warning"] = "This is page \(pages.count) for one question. Answer now with what you found, or say plainly that it isn't there."
                    guards.append("many pages")
                } else if isQuestion, steps > 9 {
                    r["warning"] = "\(steps) steps for one question are too many. Answer now with what you found, or say plainly that you couldn't find it."
                    guards.append("many steps")
                }
                if let old, let what = m.changes(since: old) {
                    r["changed"] = what; Log.d("  📐 \(what)")
                    if let zoom = what.range(of: "zoomed (in|out)", options: .regularExpression) { name = what[zoom].hasSuffix("in") ? "zoom-in" : "zoom-out" }
                }
            } else {
                r["screen"] = "unchanged"
                unchangedRun = look == nil ? unchangedRun + 1 : 0
                if look == nil { pressedInVain = lastItem?.el }
                if unchangedRun >= 2 {
                    r["warning"] = "\(unchangedRun) actions in a row had no visible effect. Don't repeat them and don't wander " +
                        "(back, reload, side menus): answer with what you found so far, or ask the user."
                    guards.append("no-effect warning")
                } else if last["name"] as? String == "type_text" {
                    r["warning"] = "nothing on the screen changed. Don't type it again: check the field first, and don't say that it's done unless it is."
                } else if look == nil, lastItem != nil {
                    r["warning"] = noEffect
                } else if look == nil, before != nil {
                    r["warning"] = "nothing changed, on the picture neither: there is nothing to click at that place. Look again."
                }
            }
            // an icon without a name did something: from now on it shows with one (icon:zoom-in), and needs no picture
            if let icon, let old, look != nil || !still, !name.isEmpty, !name.hasPrefix("icon") { Screen.learn(icon, in: old, name: name) }
            Log.d("  screen after: \(m.map { r["screen"] as? String != "unchanged" ? "changed, \($0.items.count) items, \($0.text.count / 4) tok, \($0.buildMs) ms" : "unchanged" } ?? "none")")
            last["response"] = r
            responses.append(last)
        }
        // keep the goal in front of the model on every step (long tasks can push the request out of its context)
        if !intent.isEmpty, var last = responses.popLast() {
            var r = last["response"] as? [String: Any] ?? [:]
            let lost = !Names.numbers(request).isSubset(of: Names.numbers("\(intent) \(doneWhen)"))      // a date or a price that isn't in its goal gets lost on the way
            let missing = r["error"] == nil ? stillOwed() : []
            r["task"] = "goal: \(intent)" + (doneWhen.isEmpty ? "" : " | done when: \(doneWhen)") + (lost ? " | in the user's words: «\(request)»" : "") +
                (missing.isEmpty ? "" : " | NOT DONE YET: \(missing.prefix(3).map(\.line).joined(separator: ", "))") + " | step \(steps)/\(Config.maxSteps)" + (Speech.tongue(request).map { " | answer in \($0)" } ?? "")
            last["response"] = r
            responses.append(last)
        }
        guard gen == sessionGen else { return }
        said = ""                                       // what it said before a step is not the answer
        stuck = (responses.last?["response"] as? [String: Any])?["error"] != nil
        live?.sendToolResponses(responses, wait: false)
        askedModel = Date()
    }

    // MARK: - understanding before acting (work)

    /// Calls that change something on screen. The first one of a request must say what the model understood.
    private static let changing: Set<String> = filing.union(["click", "type_text", "press_keys", "drag", "open_url", "open_app", "quit_app"])
    /// Screenshots, folders and files (Capture, Files).
    private static let filing: Set<String> = ["screenshot", "make_folder", "put_files", "send_files"]

    /// Take what the model declared about the request (first call: intent, kind, done_when; target whenever it is given).
    private func noteUnderstanding(_ c: LiveSession.Call) {
        let a = c.args
        func str(_ k: String) -> String { (a[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let heard = DispatchQueue.main.sync { ui.heard }                                                // the end of a transcript may come after the first call
        if heard.unicodeScalars.starts(with: request.unicodeScalars) { request = heard; cue = Agent.questionCue(heard) }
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
        if ["click", "type_text", "press_keys", "open_app", "open_url", "drag", "screenshot", "put_files", "send_files"].contains(c.name), target.lowercased().contains("unclear"),
           guards.filter({ $0.hasPrefix("unclear target") }).count < 2 {
            return ("unclear target",
                    "You marked the target as unclear. Don't act on a guess: call ask with the likely options you can see, " +
                    "by name. If you now know the exact item, put it in target and call again.")
        }
        if let front = notice(before: c), warned.insert("closes the tab").inserted {
            return ("closes the tab", "Something is open on the page itself: \(front). When the user says to close «هالشباك», «هي» or «the window», they mean that: close it there, " +
                    "without agreeing to anything. Only if they mean the whole tab, make the same call again.")
        }
        if ["answer", "ask"].contains(c.name), UIModel.isArabic(request), let text = c.args["text"] as? String, !UIModel.isArabic(text),
           text.split(whereSeparator: { !$0.isLetter }).filter({ $0.count > 1 }).count > 2, warned.insert("wrong language").inserted {
            return ("wrong language", "The user speaks Arabic. Write it in \(Speech.tongue(request) ?? "Arabic") and call \(c.name) again.")
        }
        if let why = refuseFiling(c) { return why }
        if ["ask", "answer"].contains(c.name), acted == 0, !callLog.contains("read_page"), Agent.misses(c.args["text"] as? String ?? ""), let m = map {
            let shut = unopened(m)
            if !shut.isEmpty || !away.isEmpty, warned.insert("did not look").inserted {
                return ("did not look", "You say that it isn't there, but you have not looked yet. It may be " + (shut.isEmpty ? "" : "behind \(shut.prefix(4).joined(separator: ", "))" + (away.isEmpty ? "" : " or ")) + (away.isEmpty ? "" : "further down") +
                        ". Open the likeliest of them, or call read_page. If it isn't there either, tell the user what you did find.")
            }
        }
        if c.name == "ask", acted == 0, !callLog.contains("read_page"), let line = codeOnPage(for: c.args["text"] as? String ?? ""), warned.insert("the page says it").inserted {
            return ("the page says it", "Before you ask: the page itself says «\(line)». If that is what you need, use it. If not, make the same call again.")
        }
        if c.name == "open_url", let to = Browser.address(c.args["url"] as? String ?? "") {
            // a hasty model just makes the same call again, so for a question it has to look twice before it is let go
            let shut = map.map(unopened) ?? [], tries = guards.filter { $0 == "leaves the page" }.count, most = isQuestion && !Engine.current.thinks ? 2 : 1
            if tries < most, acted == 0, !(shut.isEmpty && callLog.contains("read_page")), let here = map?.url.flatMap({ URL(string: $0)?.host }), to.host != here, !Agent.travels(request, to: to) {
                let first = shut.isEmpty ? "call read_page" : "open the likeliest of \(shut.prefix(4).joined(separator: ", ")), or call read_page"
                return ("leaves the page", "The user is looking at a page of \(here) and most likely means something on it. Look here first: \(first). Names may be written a little differently here." +
                        (tries + 1 < most ? "" : " Only if their words have nothing to do with this site, make the same call again."))
            }
            if !warned.insert("opened \(to)").inserted, warned.insert("opened \(to) again").inserted {
                return ("same address again", "You opened this address already for this request, and it won't show more the second time. Read what is there (wait first if it is still loading), or say what you found. " +
                        "Only if you must go back to it, make the same call again.")
            }
            let place = (to.host ?? "") + to.path
            if to.query != nil, !warned.insert("1 \(place)").inserted, !warned.insert("2 \(place)").inserted, warned.insert("another search").inserted {
                return ("another search", "You searched there twice already for this request. Say what you found so far, or ask the user what exactly they mean. Only if the request really needs one more search, make the same call again.")
            }
        }
        if c.name == "answer", !worked, cue == .none, Agent.claims(c.args["text"] as? String ?? ""), warned.insert("nothing was done").inserted {
            return ("nothing was done", "You say that you did it, but no click, key or typing of yours for this request has changed anything on the screen so far. " +
                    "Look at the screen: if it is done, make the same call again. If not, do it now, or say plainly that it isn't done.")
        }
        if c.name == "answer", isQuestion, acted > 0 || callLog.contains("read_page"), let m = map {
            let names = Agent.names(in: intent), read = Set("\(shown) \(c.args["text"] ?? "")".split(whereSeparator: \.isWhitespace)).joined(separator: " ")
            let known = names.isEmpty ? [] : Names.sounds(read)
            if !names.isEmpty, names.allSatisfy({ !known.contains(Names.sound($0)) }), warned.insert("about something else").inserted {
                let shut = unopened(m), place = shut.isEmpty ? "" : " (behind \(shut.prefix(4).joined(separator: ", "))?)"
                return ("about something else", "The user asked about \(names.joined(separator: " ")), and that name was on none of the screens you looked at. If your answer is about something else, don't give it: " +
                        "look where it may be\(place), or say that you don't see it and name what is there instead. Only if the answer is right all the same, make the same call again.")
            }
        }
        if c.name == "answer", isQuestion, let why = onlyPart() { return ("only a part", why) }
        if ["answer", "done"].contains(c.name), let left = leftOut() { return ("left out", left) }
        if ["answer", "done"].contains(c.name), let left = notTakenBack() { return ("the wrong one", left) }
        if c.name == "done", isQuestion, steps > 1, refusals < (kind == "action" && worked ? 1 : 2) {     // done as the only call = chatter / "not for me"
            refusals += 1
            return ("done on a question",
                    "The user asked a question" + (intent.isEmpty ? "" : " (\(intent))") + ". Don't end with done: call answer " +
                    "with what you found (say plainly if you could not find it or are not sure), or ask.")
        }
        return nil
    }

    /// The same for screenshots, folders and files. Each is from a real failure.
    private func refuseFiling(_ c: LiveSession.Call) -> (tag: String, message: String)? {
        func said(_ k: String) -> String { (c.args[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        if ["ask", "answer"].contains(c.name) || c.name == "open_app" && said("name").lowercased() == "finder", Agent.aboutFiles(request),
           !callLog.contains(where: ["put_files", "send_files", "make_folder"].contains), c.name == "open_app" || Agent.misses(said("text")), warned.insert("did not search the files").inserted {
            return ("did not search the files", "Files and folders of the Mac are not on this screen. put_files and send_files look for them by themselves, in Documents, on the Desktop and in Downloads: call one of them now with the name the user said. " +
                    "It tells you what is there when nothing fits. Only if the user doesn't mean files on this Mac, or only wants to see a folder, make the same call again.")
        }
        if c.name == "make_folder", UIModel.isArabic(request), !UIModel.isArabic(said("name")), !request.lowercased().contains(said("name").lowercased()), warned.insert("another name").inserted {
            return ("another name", "The user said the name in Arabic. Call it exactly as they said it, in Arabic letters («\(request)»), not «\(said("name"))». Only if they want it in another language, make the same call again.")
        }
        guard c.name == "screenshot" else { return nil }
        if !Agent.wantsPicture(request + " " + intent), warned.insert("no screenshot asked for").inserted {
            return ("no screenshot asked for", "The user didn't ask for a screenshot, and it doesn't show you anything. Do what they asked for. Only if they do want one, make the same call again.")
        }
        // a quick model takes the paragraph it can see, also when the one that is meant is further down
        let id = Agent.number(c.args["id"]), on = map?.items.first { Double($0.id) == id }, part = said("part").isEmpty ? (on.map { ["text", "h"].contains($0.role) ? $0.label : "" } ?? "") : said("part")
        let heading = on?.role == "h" || map?.items.contains { $0.role == "h" && Names.bare($0.label) == Names.bare(part) } == true || Names.bare(away).contains("h \"\(Names.bare(part))\"")
        if !part.isEmpty, !heading, !away.isEmpty, !callLog.contains("read_page"), let app = map?.app, warned.insert("saw only a part").inserted {
            let page = Screen.readPage(app, limit: 9000)
            shown += "\n" + page
            return ("saw only a part", "The page is longer than the screen. Here is all of it. Which paragraph is about what the user asked for («\(request)»)? Call screenshot again with part = the first words of that one. Only if it is the one you chose, make the same call again.\n\(page)")
        }
        return nil
    }
    static func aboutFiles(_ said: String) -> Bool {
        Names.bare(said).range(of: "(^|[^ء-ي])[وف]?(ال|بال|لل|عال|هال|ب|ل)?(ملف|ملفات|مجلد|مجلدات|فولدر)($|[^ء-ي])|\\b(files?|folders?)\\b", options: .regularExpression) != nil
    }
    static func wantsPicture(_ said: String) -> Bool {
        Names.bare(said).range(of: "سكرين|شوت|لقط|صور|شاشة|screen|shot|captur|snap|picture|image", options: .regularExpression) != nil
    }

    /// «شو أرخص شي؟» is about the whole list, and what the model has read is only the first part of it. Asked once per request. (What a search engine finds has no such order.)
    private func onlyPart() -> String? {
        let inOrder = "sort|ترتيب|رتب|فرز"
        guard Agent.most(request), let m = map, m.url?.range(of: "://(www\\.)?(google|bing|duckduckgo|ecosia)\\.", options: .regularExpression) == nil,
              !trace.contains(where: { $0.range(of: inOrder + "|next|more|التالي|المزيد", options: [.regularExpression, .caseInsensitive]) != nil }) else { return nil }
        let sort = m.items.first { ["select", "menu", "combo", "btn"].contains($0.role) && $0.label.range(of: inOrder, options: [.regularExpression, .caseInsensitive]) != nil }
        let next = shown.range(of: Agent.goesOn, options: .regularExpression).map { "behind «\(shown[$0].trimmingCharacters(in: CharacterSet(charactersIn: " \"\n")))»" }
        guard let rest = next ?? (sort != nil && away.contains("BELOW") && !callLog.contains("read_page") ? "further down" : nil), warned.insert("only a part").inserted else { return nil }
        return "The list goes on \(rest), and you have seen only the first part of it. For the cheapest, newest or most of all, put it in that order first " +
            "(\(sort.map { "\($0.id) \($0.name)" } ?? "a sort list or button, a column title")), or look at the rest, too. Only if it is the right one of all of them, make the same call again."
    }
    static func most(_ said: String) -> Bool {
        let t = Names.bare(said)
        return t.range(of: "(^|[^ء-ي])(ال)?(ارخص|اغلى|اكبر|اصغر|اكتر|اكثر|اقل|اعلى|اسرع|احدث|اقدم|افضل|احسن|اطول|اقصر)($|[^ء-ي])|\\b(cheapest|lowest|highest|most|least|biggest|largest|smallest|fastest|newest|oldest|best)\\b", options: .regularExpression) != nil
    }
    static let goesOn = "(?m)(^|[\" ])(Next( page| results)?|(Show|Load|See|View) more( results| products)?|More results|(الصفحة )?التالية|التالي|(عرض|شوف|إظهار|تحميل) المزيد|Nächste( Seite)?|Mehr (anzeigen|laden)) ?[›»→>]?(\"|$)"

    /// A call that changes something, by what it is about: what is clicked or typed, and where.
    private struct Step { let verb: String, what: String, into: String, place: String, turn: Int
        var line: String { (verb == "type" ? "" : verb + " ") + "«\(what.prefix(60))»" + (into.isEmpty ? "" : " into «\(into.prefix(60))»") + (place.isEmpty ? "" : " of «\(place)»") }
    }

    private func step(_ c: LiveSession.Call, on it: Item?) -> Step? {
        func said(_ k: String) -> String { (c.args[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let label = said("label").isEmpty ? it?.label ?? "" : said("label"), place = said("near").isEmpty ? it?.place ?? "" : said("near")
        let verbs = ["click": ("click", label), "drag": ("drag", label), "type_text": ("type", said("text")), "press_keys": ("press", said("combo")),
                     "open_url": ("open", said("url")), "open_app": ("open", said("name")), "quit_app": ("quit", said("name")),
                     "screenshot": ("screenshot of", said("part").isEmpty ? it?.label ?? "the window" : said("part")), "make_folder": ("folder", said("name")), "put_files": ("files into", said("folder")), "send_files": ("send by", said("how"))]
        guard let (verb, what) = verbs[c.name], !what.isEmpty else { return nil }
        return Step(verb: verb, what: what, into: verb == "type" ? label : "", place: place, turn: turns)
    }

    /// The model planned this call, and it never ran, because one before it in the same turn was refused or failed. A fast model forgets
    /// it and goes on: the flights were found, but both ways and for no day. So it is kept until it is made up for.
    /// `sure`: it was tried, and has to be done another way.
    private func owe(_ c: LiveSession.Call, sure: Bool = false) {
        let id = Agent.number(c.args["id"])
        guard let s = step(c, on: map?.items.first { Double($0.id) == id }) else { return }
        owed.removeAll { $0.line == s.line }; owed.append(s)
        if sure { resumed.insert(turns) }
    }

    /// The same button or field now, or the day picked instead of typed: that makes up for it.
    private func madeUp(by c: LiveSession.Call) {
        guard let now = step(c, on: lastItem) else { return }
        let did = [now.what, now.into].filter { !$0.isEmpty } + (c.args["submit"] as? Bool == true ? ["return", "enter"] : [])
        owed.removeAll { old in
            guard old.place.isEmpty || now.place.isEmpty || Names.alike(old.place, now.place),
                  did.contains(where: { Names.alike(old.what, $0) }) || old.verb == "type" && now.verb == "type" && !now.into.isEmpty && Names.alike(old.into, now.into) else { return false }
            resumed.insert(old.turn); return true
        }
    }

    /// What is missing from a plan that the model did go on with. One that it gave up says nothing.
    private func stillOwed() -> [Step] {
        let text = Names.bare(map?.text ?? "")
        owed.removeAll { $0.verb == "type" && text.contains(Names.bare($0.what)) }          // it is there all the same
        return owed.filter { resumed.contains($0.turn) }
    }

    /// Asked once, before the request ends.
    private func leftOut() -> String? {
        let missing = stillOwed()
        guard acted > 0, !missing.isEmpty, warned.insert("left out").inserted else { return nil }
        return "Part of your own plan never happened, because a call before it had failed: \(missing.prefix(4).map(\.line).joined(separator: ", ")). If the request needs it, do it now, and after it again what depends on it (a search, for example). " +
            "If it doesn't, or if that is done by now, make the same call again."
    }

    /// What still makes sense in a turn after one of its calls has failed: to look, to ask, to fill in another field. Not to press "Send", or to say that it's done.
    private static func stillFine(_ c: LiveSession.Call) -> Bool {
        if c.name == "type_text" { return c.args["submit"] as? Bool != true && c.args["finish"] as? Bool != true && (c.args["label"] ?? c.args["id"]) != nil }
        return !changing.contains(c.name) && !["answer", "done"].contains(c.name)
    }

    /// «طبّق كود الخصم», and the model wants to ask for the code: the line of the page that has one, and the user's own word for it.
    private func codeOnPage(for question: String) -> String? {
        let about = Names.stems(question).intersection(Names.stems(request))
        guard !about.isEmpty, let m = map, m.tree.page != nil else { return nil }
        return Screen.readPage(m.app).split(separator: "\n").map(String.init).first {
            $0.count < 200 && $0.range(of: "\\b([A-Z]{2,}[0-9]+|[0-9]+[A-Z]{2,}|[A-Z]{5,})[A-Z0-9]*\\b", options: .regularExpression) != nil && !Names.stems($0).isDisjoint(with: about)
        }
    }

    /// «لا، قصدي البرو»: the wrong thing that was done for the request before has to go, too. Asked once, before the request ends.
    private func notTakenBack() -> String? {
        guard acted > 0, !lastChanges.did.isEmpty, Date().timeIntervalSince(lastChanges.at) < 300, Agent.corrects(request), warned.insert("the wrong one").inserted else { return nil }
        return "The user took back what you did before (\(lastChanges.did.suffix(3).joined(separator: ", "))). Does it still hold, like a wrong item in the cart or a switch? Then undo it now. If it is undone, or there is nothing to undo, make the same call again."
    }
    static func corrects(_ said: String) -> Bool {
        let t = Names.bare(said)
        return t.range(of: "(^|[^ء-ي])(قصدي|قصدت|اقصد|كنت اعني|ليس(ت)? (هذا|هذه|هكذا|ذلك|تلك)|خطا|(مو|مش) (هيك|هاد|هادا|هاي|هي)|غلط)($|[^ء-ي])|\\b(i meant?|not (that|this)|wrong)\\b", options: .regularExpression) != nil
    }

    /// Whether an answer says that something was done: «ضفتها عالسلة», "Added it".
    static func claims(_ text: String) -> Bool {
        let t = Names.bare(text)
        let verbs = "تم|تمت|ضفت|اضفت|حطيت|بعتت|بعت|ارسلت|لغيت|الغيت|فتحت|اخترت|نقيت|شلت|حذفت|مسحت|غيرت|فعلت|شغلت|وقفت|سكرت|طفيت|كتبت|عبيت|رتبت|نزلت|حفظت|رجعت|حجزت|دفعت|جهزت|اجلت|نقلت|نسخت|عدلت|بدلت|طبقت|ارشفت|انشات|اغلقت|اوقفت|ازلت|نشرت|التقطت|قمت"
        return t.range(of: "(^|[^ء-ي])(?<!ما )(\(verbs))(لك|لو|لها|ها|و|هن)?($|[^ء-ي])", options: .regularExpression) != nil
            || t.range(of: "^(done\\b|(i |i've |i have )?(added|sent|deleted|removed|cancell?ed|opened|selected|chose|picked|turned|changed|saved|closed|played|paused|booked|paid)\\b)", options: .regularExpression) != nil
    }

    /// The names in the model's own words for a request: "check if Karim Haddad's account is verified" has two.
    static func names(in intent: String) -> [String] {
        let common: Set<String> = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march", "april", "may", "june", "july",
                                   "august", "september", "october", "november", "december", "arabic", "english", "syrian", "safari", "mac", "internet"]
        return intent.split(whereSeparator: { !$0.isLetter }).dropFirst().map(String.init)
            .filter { $0.count > 2 && $0.first?.isUppercase == true && $0 != $0.uppercased() && !common.contains($0.lowercased()) }
    }

    /// Whether an answer or a question says that something can't be found: «مو موجود», "I don't see it".
    static func misses(_ text: String) -> Bool {
        let t = Names.bare(text)
        return t.range(of: "(^|[^ء-ي])((مو|مش|مانو|ماهو|غير) (موجود|ظاهر|مبين|هون)|ما (لقيت|عم لاقي|بلاقي|شايف|عم شوف|بشوف|شفت|مبين)|وين (?!بدك|حابب|بتحب|تحب|بتريد|تريد)|(لم|لا) (اجد|اعثر|ارى|يظهر|تظهر)|لا (يوجد|توجد)|ليس(ت)? (موجودا|موجودة|هنا)|(^|[.?!:،] *)اين (?!تريد|تود|تحب|ترغب|احفظ|اضع|انشئ|انقل))|" +
                       "\\b(don't see|(can't|cannot|couldn't|could not) (see|find)|didn't find|not (found|visible|listed|here)|isn't (here|there|on))\\b|(^|[.?!:,] *)where (?!do you want|would you like|should i (put|save|send|add|write))", options: .regularExpression) != nil
    }

    /// Whether the user's own words lead to that address: they name the site, or the web.
    static func travels(_ said: String, to url: URL) -> Bool {
        let site = (url.host ?? "").components(separatedBy: ".").max { $0.count < $1.count } ?? ""
        return said.lowercased().contains(site) || !Names.sounds(said, spoken: true).isDisjoint(with: Names.sounds(site))
            || said.range(of: "[غجقك]و[غجقك]ل|[إا]نترن[يت]|(^|[^ء-ي])(ال)?نت($|[^ء-ي])|موقع|جيميل|\\b(google|web|internet|online|website|site|gmail)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Where on the page something may be that isn't on the screen: closed menus and lists, the search field.
    private func unopened(_ m: ScreenMap) -> [String] {
        m.items.filter { i in
            (["select", "menu", "combo", "search"].contains(i.role) || i.marks.contains("closed") || i.label.range(of: "[▾▼⌄˅]$|search|بحث|ابحث", options: [.regularExpression, .caseInsensitive]) != nil)
                && !i.marks.contains("disabled") && (m.tree.page == nil || m.tree.isInPage(i))
        }.map { "«\($0.label)»" }
    }

    /// «طفي …», "turn … off": which way the user wants a switch. nil when that isn't said, or both are.
    static func wish(_ said: String) -> String? {
        let s = Names.bare(said)
        func has(_ arabic: String, _ english: String) -> Bool { s.range(of: "(^|[^ء-ي])[وف]?(\(arabic))(لي|ها|ه|هن|و)?($|[^ء-ي])|\\b(\(english))\\b", options: .regularExpression) != nil }
        let off = has("طفي|اطفي|اطفئ|عطل|عطلي|وقف|وقفي|اوقف|اوقفي|سكر|سكري|اغلق|اغلقي|(ب|ل)?(ايقاف|تعطيل|اطفاء|اغلاق)", "(turn|switch)\\b.*\\boff|disable|deactivate"), on = has("شغل|شغلي|فعل|فعلي|ضوي|(ب|ل)?(تشغيل|تفعيل)", "(turn|switch)\\b.*\\bon|enable|activate")
        return off == on ? nil : off ? "off" : "on"
    }

    /// Switches where on and off are not what the user's «شغل» and «طفي» are about: a "Mute" works the other way round, and an "I agree" is only a step.
    static let otherWay = "mute|silen|disturb|block|hide|airplane|agree|accept|confirm|understand|select|كتم|صامت|[إا]زعاج|حظر|[إا]خفاء|طيران|موافق|[أا]وافق|[أا]فهم|ت[أا]كيد|اختيار|تحديد"

    /// Buttons that do something to an item, where a question only wants to know something about it.
    static let touches = "^(icon:)?((not )?(starred|important)|star|like|follow|subscribe|archive|delete|remove|trash|add to|buy|send|post|publish|block|report|mute|pin|flag|spam|mark as)\\b|^(حذف|[أا]رشفة|[إا]رسال|[إا]ضافة|[أا]ضف|شراء|نشر|كتم|حظر|تثبيت|متابعة$|اشتراك$|[إا]عجاب|نجمة|تمييز)"

    /// «سكّر هالشباك» means the notice on the page, not the tab behind it. What is open there, when the call would close the tab.
    private func notice(before c: LiveSession.Call) -> String? {
        let combo = (c.args["combo"] as? String ?? "").lowercased().replacingOccurrences(of: " ", with: ""), label = (c.args["label"] as? String ?? "").lowercased(), said = request.lowercased()
        guard let m = map, m.tree.page != nil, combo == "cmd+w" || c.name == "click" && ["close window", "close tab"].contains(label),
              !["tab", "تاب", "تبويب", "page", "صفحة", "safari", "سفاري", "chrome", "كروم", "browser", "متصفح"].contains(where: said.contains) else { return nil }
        return m.tree.dialog.map { "«\($0)»" } ?? m.items.first { ["btn", "link"].contains($0.role) && m.tree.isInPage($0) && Safety.closes($0.label) }?.name
    }

    /// What else on the page fits the user's words as well as the item the model picked: «طلب سامر» with two of them in the list.
    private func rivals(of it: Item, in m: ScreenMap) -> [String] {
        func name(_ label: String, _ place: String) -> String { place.isEmpty ? label : "\(label) · \(place)" }
        let twins = !it.place.isEmpty, plain = NSRegularExpression.escapedPattern(for:)
        var others = m.items.filter { $0.role == it.role && (twins ? $0.label == it.label : $0.place.isEmpty) }.map { name($0.label, $0.place) }
        if let r = try? NSRegularExpression(pattern: twins ? "\(it.role) \"\(plain(it.label))\"[^,]*? in \"([^\"]+)\"" : "\(it.role) \"([^\"]+)\"") {
            others += r.matches(in: away, range: NSRange(away.startIndex..., in: away)).compactMap { Range($0.range(at: 1), in: away) }.map { twins ? name(it.label, String(away[$0])) : String(away[$0]) }
        }
        let same = Names.rivals(of: name(it.label, it.place), among: others, said: request, twins: twins)
        return it.role == "link" && same.count > 3 ? [] : same           // a list of results on what they asked for: the first is as good as any
    }

    /// finish=true ends the task without looking at the screen again. Refuse it where that hides the result.
    private func finishBlocked(_ s: Settle, _ c: LiveSession.Call) -> (tag: String, message: String)? {
        if isQuestion, refusals < 2 {
            refusals += 1
            return ("question", "Not finished: the user asked a question. Look at the new screen (read_page if needed) and call answer.")
        }
        if s >= .nav {
            return ("page or app loading", "Not finished: this step loads a page or opens an app. Look at the new screen first; " +
                    "then call answer (if the user must know something) or done.")
        }
        if let left = leftOut() { return ("left out", "Not finished yet: " + left) }
        if let left = notTakenBack() { return ("the wrong one", "Not finished yet: " + left) }
        if lastItem?.label == "icon" {
            return ("an icon without a name", "Not finished yet: that icon has no name. See what it did first.")
        }
        if !Engine.current.thinks, acted > 1 {
            return ("several steps", "Not finished yet: after several steps look at the new screen first. Then go on, or end with done.")
        }
        guard c.name == "click" else { return nil }
        guard let now = reaction(within: 0.7) else { return newLook() == nil ? ("no effect", "Not finished yet: " + noEffect) : nil }
        if let d = now.tree.dialog, map?.tree.dialog == nil { return ("a dialog opened", "Not finished: a dialog opened, «\(d)». Look at it and go on.") }
        if lastItem?.role == "menu", lastItem?.marks.contains("open") != true { return ("a menu opened", "Not finished: a menu opened. Look at it and go on.") }       // its entries can come a moment later
        if now.items.contains(where: { $0.role == "mitem" }), map?.items.contains(where: { $0.role == "mitem" }) == false { return ("a menu opened", "Not finished: a menu opened. Look at it and go on.") }
        return nil
    }

    /// What was clicked, when it looks different now: a like, a mute or a chosen seat often shows nowhere in the text.
    private func newLook() -> Look.Picture? {
        before.flatMap { b in Screen.targetApp().flatMap { Look.again(b, $0) }.flatMap { $0.looksLike(b) ? nil : $0 } }
    }
    /// What a click without an effect may mean. Clicking a like twice takes it back, clicking "Add" twice adds two.
    private var noEffect: String {
        "nothing changed in the text of the screen" + (before == nil ? "" : ", and it looks the same as before") + ". If this button does something (like, mute, add, send, save), " +
            "it most likely did, without showing it: never click it again, end the request. Only if it should have opened something (a menu, a list, a page), " +
            "click it once more: the second click uses the real mouse."
    }

    /// The screen once the click that was just made shows an effect; nil when it doesn't within that time. Read twice: while
    /// a dialog is still closing, the screen can look different for a moment and then be the old one again.
    private func reaction(within seconds: TimeInterval) -> ScreenMap? {
        guard let before = atPress else { return map }
        let end = Date().addingTimeInterval(seconds)
        repeat {
            usleep(90_000)
            guard let app = Screen.targetApp() else { return map }
            if Screen.build(app).gist(whole: before.whole) == before.gist { continue }
            usleep(60_000)
            let now = Screen.build(app)
            if now.gist(whole: before.whole) != before.gist { return now }
        } while Date() < end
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
                  "تأكدلي", "تأكد من", "تأكد مما", "تحقق", "تحقّق", "اتأكد إذا", "اتأكد اذا", "check if", "check whether", "tell me", "find out", "let me know"] where s.contains(p) {
            return .strong
        }
        let words = s.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }).map(String.init)
        let strong: Set<String> = ["هل", "قديش", "قدّيش", "قلي", "قللي", "قوللي", "خبرني", "أخبرني", "اخبرني", "أخبريني"]
        if words.contains(where: strong.contains) { return .strong }
        let weak: Set<String> = ["شو", "شنو", "كم", "مين", "وين", "ليش", "ليه", "فهمني", "ماذا", "أين", "اين", "متى", "لماذا", "كيف", "أي", "اشرح"]
        if words.contains(where: weak.contains) { return .weak }
        let en: Set<String> = ["is", "are", "was", "were", "does", "did", "what", "what's", "whats", "how", "who", "where", "when", "which", "why"]
        return words.first.map(en.contains) == true ? .weak : .none
    }

    /// `picture` travels beside the response, not in it: each engine sends pictures its own way.
    private func response(_ c: LiveSession.Call, _ r: [String: Any]) -> [String: Any] {
        ["id": c.id, "name": c.name, "response": r.filter { $0.key != "picture" }].merging(r["picture"].map { ["picture": $0] } ?? [:]) { a, _ in a }
    }

    enum Settle: Int, Comparable { case none, light, nav, app
        static func < (a: Settle, b: Settle) -> Bool { a.rawValue < b.rawValue } }

    /// Let the UI react, then read the screen again once it holds still. A fixed wait reads a menu half-way through its
    /// animation or a list before it has loaded (the model sees "unchanged" and clicks again), and waits far too long on
    /// pages that never stop changing (Facebook). So: poll until something has changed, no new spinner turns and two reads
    /// in a row match, each within its own time limit.
    private func settledMap(_ s: Settle, since old: ScreenMap?) -> ScreenMap? {
        let start = Date()
        if s == .app { usleep(400_000) }
        if s >= .nav, let app = Screen.targetApp(), s == .nav || Browser.isOne(app) {
            Screen.waitForPage(app, previousURL: old?.app == app ? old?.url : nil, timeout: 3)
            usleep(120_000)
        } else if s < .nav {
            usleep(150_000)
        }
        let polled = Date()
        let patience: TimeInterval = s >= .nav || lastItem != nil ? 2.5 : 0.4     // how long "nothing has happened yet" is worth waiting for
        let whole = atPress?.whole ?? lastItem.map { i in old.map { !$0.tree.isInPage(i) } ?? true } ?? true
        let was = atPress?.gist ?? old?.gist(whole: whole)
        var m = refreshMap(send: false)
        while let cur = m {
            let effect = cur.gist(whole: whole) != was
            let spins = cur.tree.busy && old?.tree.busy != true                   // one that was there before never stops
            let bare = s >= .nav && (cur.tree.pageCount ?? cur.items.filter { $0.role != "mbar" }.count) < 3   // nothing has been drawn yet
            let limit = !effect ? patience : spins || bare && cur.tree.page != nil ? 5 : s >= .nav ? 2 : 1
            if Date().timeIntervalSince(polled) > limit { break }
            usleep(130_000)
            guard let next = refreshMap(send: false) else { break }
            m = next
            if effect, next.hash == cur.hash, !spins, !bare { break }
        }
        if Date().timeIntervalSince(start) > 2.5 { Log.d(String(format: "  (settle took %.1f s)", Date().timeIntervalSince(start))) }
        return m
    }

    private func status(_ s: String) { DispatchQueue.main.async { self.ui.status = s; self.ui.acting = true } }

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
            let aloud = said.trimmingCharacters(in: .whitespacesAndNewlines)
            if isQuestion, !aloud.isEmpty {        // a Live model that said the answer instead of showing it
                lastResult = "you answered: " + aloud
                DispatchQueue.main.async { self.ui.show(.answer, aloud) }
            }
            if lastResult.isEmpty { lastResult = "done (\(steps - 1) actions)" }
            return (["result": "ok"], .none)

        case "read_page":
            guard let app = map?.app ?? Screen.targetApp() else { return (["error": "no window"], .none) }
            status(L("Reading the page", "أقرأ الصفحة"))
            let t = Screen.readPage(app)
            Log.d("  read_page: \(t.count) chars")
            if isQuestion {   // the answer is usually right here: say so, instead of wandering off the page
                return (["page": t, "hint": "If this text answers the user's question, call answer now. Don't navigate away (back, reload, menus)."], .none)
            }
            return (["page": t], .none)

        case "look":
            guard let m = map else { return (["error": "no window"], .none) }
            status(L("Taking a look", "ألقي نظرة"))
            let (picture, why) = Look.take(Agent.number(a["id"]).flatMap { Int(exactly: $0) }, page: a["page"] as? Bool ?? false, of: m)
            guard let picture else { return (["error": why], .none) }
            seen = picture
            Log.d("  👁 \(picture.about): \(picture.jpeg.count / 1024) KB")
            if !Engine.current.sees {
                var told = eyes(picture, a["question"] as? String ?? target)
                if let at = told.at, let p = Look.point(at.x, at.y, on: picture, or: nil, page: nil) {      // what has an id is clicked by it: a small model is off by a little
                    let there = m.items.filter { !Screen.passive.contains($0.role) && max($0.rect.width, $0.rect.height) < 200 && $0.rect.insetBy(dx: -8, dy: -8).contains(p) }
                    if let it = there.min(by: { hypot($0.center.x - p.x, $0.center.y - p.y) < hypot($1.center.x - p.x, $1.center.y - p.y) }) { told.words["element"] = "\(it.id) \(it.name)" }
                    else { told.words["point"] = "x=\(Int(at.x)) y=\(Int(at.y))" }
                }
                return (told.words, .none)
            }
            return (["result": picture.about, "picture": picture.jpeg].merging(picture.words.isEmpty ? [:] : ["words": picture.words]) { a, _ in a }, .none)

        case "open_url":
            guard let url = Browser.address(a["url"] as? String ?? "") else {
                return (["error": "not a web address. To search the web open https://www.google.com/search?q=words"], .none)
            }
            let front = Screen.targetApp().flatMap { Browser.isOne($0) ? $0.bundleURL : nil }       // in a browser: stay in it
            guard let browser = front ?? Browser.current?.url else { return (["error": "no browser found"], .none) }
            status(L("Opening ", "أفتح ") + (url.host ?? ""))
            return Browser.open(url, in: browser) ? (["result": "opened \(url.absoluteString) in \(browser.deletingPathExtension().lastPathComponent)"], .app)
                : (["error": "\(browser.lastPathComponent) did not open it"], .none)

        case "open_app":
            let name = a["name"] as? String ?? ""
            status(L("Opening ", "أفتح ") + name)
            let (r, opened) = Actions.openApp(name)
            return opened == nil ? (["error": r], .none) : (["result": r], .app)

        case "quit_app":
            let name = a["name"] as? String ?? ""
            guard let app = map?.app ?? Screen.targetApp() else { return (["error": "no app"], .none) }
            if !gate(Safety.risk(of: "quit"), L("Quit ", "إغلاق ") + name, app: app, at: nil) { return declined() }
            status(L("Quitting ", "أغلق ") + name)
            let r = Actions.quitApp(name)
            return (r.hasPrefix("no running") || r.hasPrefix("could not") ? ["error": r] : ["result": r], .app)

        case "click":
            guard let m = map else { return (["error": "no window"], .none) }
            let double = a["double"] as? Bool ?? false, right = a["right"] as? Bool ?? false, drawn = drawnPlace(a, in: m).map { (x: Double($0.x), y: Double($0.y)) }
            if let x = Agent.number(a["x"]) ?? drawn?.x, let y = Agent.number(a["y"]) ?? drawn?.y {        // a place on the picture: a seat, a pin on a map
                let on = Agent.number(a["id"]).flatMap { i in m.items.first { Double($0.id) == i } }
                guard let p = Look.point(x, y, on: seen, or: on, page: m.tree.page?.el) else {
                    return (["error": seen?.isSheet == true ? "that was a sheet of cut-outs: click by the number above the one you want, as id, without x and y"
                        : "x and y are a place on the picture you looked at last: call look with an id or page=true first"], .none)
                }
                let what = short("\(a["label"] ?? "")")
                if !gate(Safety.risk(of: what), L("Click “\(what)”", "الضغط على «\(what)»"), app: m.app, at: p) { return declined() }
                status(L("Clicking “\(what)”", "أضغط «\(what)»"))
                point(at: p)
                Actions.activate(m.app)
                atPress = (m.gist(whole: false), false, what)
                before = seen.flatMap { Look.again($0, m.app) } ?? on.flatMap { Look.around($0, "", m.app).0 }
                through { Actions.mouseClick(at: p, double: double, right: right) }
                return (["result": "clicked at \(Int(x)),\(Int(y))"], double ? .nav : .light)
            }
            let (found, why) = resolve(a, in: m)
            guard let found else { return (["error": why], .none) }
            // «طفي الإشعارات», and this one is off: a click would turn it on. (On a "Mute" or an "I agree" the words say nothing about it.)
            if found.role == "check", let wish = Agent.wish(request), found.marks.contains(wish), found.label.range(of: Agent.otherWay, options: [.regularExpression, .caseInsensitive]) == nil,
               warned.insert("\(found.name)\(found.place)").inserted {
                guards.append("already \(wish)"); Log.d("  ⛔ \(found.name) is \(wish) already")
                return (["error": "«\(found.label)» is \(wish) already: a click would turn it \(wish == "on" ? "off" : "on"). Leave it and go on with the rest; if nothing is left to do, say that it was \(wish) already. " +
                    "Only if a click really does what the user wants, make the same call again."], .none)
            }
            // to read a mail it is easy to hit the star beside it
            if kind == "question", !["link", "text", "h"].contains(found.role), found.label.range(of: Agent.touches, options: [.regularExpression, .caseInsensitive]) != nil, warned.insert("only a question").inserted {
                guards.append("only a question"); Log.d("  ⛔ only a question, but it changes something: \(found.name)")
                return (["error": "The user only asked something, and «\(found.label)» changes something. To read an item, click its title or its row. Only if they asked for this, too, make the same call again."], .none)
            }
            let same = rivals(of: found, in: m)
            if !same.isEmpty, warned.insert("several fit").inserted {
                guards.append("several fit"); Log.d("  ⛔ several fit: \(found.name), \(same)")
                return (["error": "Wait: what the user said also fits \(same.prefix(3).map { "«\($0)»" }.joined(separator: ", ")). Is «\(found.label)\(found.place.isEmpty ? "" : " · " + found.place)» the only one that fits everything " +
                    "they said (another word for it, a date, a price, first, last) or that MEMORY names? Then make the same call again. If not, don't pick one yourself: call ask and name them."], .none)
            }
            if !found.place.isEmpty, let why = onlyPart() {
                guards.append("only a part"); Log.d("  ⛔ only a part of the list: \(found.name)")
                return (["error": why], .none)
            }
            let what = short(found.label) + (found.place.isEmpty ? "" : " · " + short(found.place))
            let dialog = m.tree.dialogText(around: found)
            let about = dialog == nil ? "" : m.tree.dialog.map { " · " + short($0, 60) } ?? ""                  // "Yes, cancel" alone says too little
            let word = found.label.hasPrefix("icon") ? "\(found.label) \(a["label"] ?? "")" : found.label      // no name of its own: what the model takes it for
            if !gate(right ? .none : Safety.risk(of: word, role: found.role, draft: hasDraft(m), dialog: dialog), L("Click “\(what)”", "الضغط على «\(what)»") + about, app: m.app, at: found.center) { return declined() }
            status(L("Clicking “\(short(found.label, 28))”", "أضغط «\(short(found.label, 28))»"))
            let gone: ([String: Any], Settle) = (["error": "\(found.name) is gone, the page changed. Look at the new screen."], .light)
            guard var it = stillThere(found, a, m) else { return gone }
            point(at: it.center)
            Actions.activate(m.app)
            let now = it.rect == found.rect ? m : Screen.build(m.app)                      // scrolling to it is not an effect yet
            atPress = (now.gist(whole: !m.tree.isInPage(it)), !m.tree.isInPage(it), "\(a["label"] ?? "")")
            if Look.on, ["btn", "img"].contains(it.role) { before = Look.around(it, "", m.app).0 }
            // pressed a moment ago and nothing happened: some controls only react to a real mouse
            let again = pressedInVain.map { CFEqual($0, it.el) } ?? false
            var how = through { Actions.click(it, double: double, right: right, real: again) }
            if how == "gone", let moved = stillThere(found, a, m) {                      // a list that keeps re-sorting
                it = moved
                how = through { Actions.click(it, double: double, right: right, real: again) }
            }
            if how == "gone" { return gone }
            lastItem = it
            if how == "pressed", ["menu", "toggle"].contains(it.role), reaction(within: 0.45) == nil, through({ Actions.click(it, real: true) }) != "gone" { how = "clicked" }
            return (["result": "\(how) \(it.name)"], it.role == "link" || double ? .nav : .light)

        case "type_text":
            let text = a["text"] as? String ?? ""
            let submit = a["submit"] as? Bool ?? false
            var it: Item?
            if a["id"] != nil || a["label"] != nil {
                guard let m = map else { return (["error": "no window"], .none) }
                let (found, why) = resolve(a, in: m)
                guard let found else { return (["error": why], .none) }
                it = found
                if Screen.pressable.contains(found.role), found.role != "select", found.role != "combo" {        // keys on a button go nowhere, and a space presses it
                    let fields = m.items.filter { Screen.typed.contains($0.role) && $0.label.lowercased().contains(found.label.lowercased()) }
                    guard fields.count == 1 else { owe(c, sure: true); return (["error": "\(found.name) takes no text: click it first, then choose or type in what opens"], .none) }
                    it = fields[0]
                } else if ["text", "h"].contains(found.role), !AX.inText(found.el) {                             // a caption: its field stands beside or below it
                    let next = beside(found, in: m)
                    guard let next, Screen.fields.contains(next.role), next.label.isEmpty || Names.alike(next.label, found.label) || Names.alike(next.place, found.label) else {
                        owe(c, sure: true)
                        return (["error": "\(found.name) is only a caption and takes no text." + (next.map { " Next to it is \($0.id) \($0.name): " + (Screen.fields.contains($0.role) ? "type there, if that is the right one" : "click that first, then choose or type in what opens") } ?? "")], .none)
                    }
                    it = next
                }
            } else if let m = map, m.tree.page != nil, let focus = AX.attr(AX.appElement(m.app), kAXFocusedUIElementAttribute).map({ $0 as! AXUIElement }), !AX.takesText(focus) {
                let fields = m.items.filter { Screen.typed.contains($0.role) && m.tree.isInPage($0) && !$0.marks.contains("disabled") }       // the page would swallow it
                if fields.count > 1 { return (["error": "no field has the focus, so the text would go nowhere. Say which one with label: " + fields.prefix(5).map { "«\($0.label)»" }.joined(separator: ", ")], .none) }
                it = fields.first
            }
            let field = it ?? map.flatMap { m in m.items.first { $0.id == m.tree.focusedId } }
            if it == nil, a["replace"] as? Bool == true, let field, Screen.typed.contains(field.role) { it = field }        // to replace a text it must be known whose
            if field?.role == "password" || Safety.looksSecret(field?.label ?? "") { return (["error": "this looks like a password/code field: ask the user to type it"], .none) }
            let dialog = map?.tree.dialogText(around: field)
            let risk = submit ? Safety.risk(enterIn: field?.label ?? "", title: dialog == nil ? nil : map?.tree.dialog, dialog: dialog) : .none
            if let app = map?.app ?? Screen.targetApp(),
               !gate(risk, L("Type “\(short(text))”", "كتابة «\(short(text))»") + (submit ? L(" and press Enter", " ثم Enter") : ""), app: app, at: it?.center) {
                return declined()
            }
            status(L("Typing", "أكتب"))
            if let found = it, let m = map {
                guard let now = stillThere(found, a, m) else { return (["error": "\(found.name) is gone, the page changed. Look at the new screen."], .light) }
                it = now
                point(at: now.center)
            }
            if let app = map?.app ?? Screen.targetApp() { Actions.activate(app) }
            lastItem = it
            let r = through { Actions.type(text, into: it, submit: submit, clear: a["replace"] as? Bool ?? false) }
            if let problem = r.problem { return (["error": problem], .light) }
            var out: [String: Any] = ["result": r.how]
            if let now = r.shows { out["field_shows"] = now }
            if let it {
                typedInto[it.id, default: 0] += 1
                if typedInto[it.id]! >= 3 {
                    out["warning"] = "You have typed \(typedInto[it.id]!) different values into this same field. Stop guessing: " +
                        "submit (Next/Enter) to see whether the value is accepted and read the message on screen, or ask the user."
                }
            }
            return (out, submit ? .nav : .light)

        case "drag":
            guard let m = map else { return (["error": "no window"], .none) }
            let (from, why) = resolve(a, in: m)
            let (to, whyTo) = resolve(["id": a["to_id"], "label": a["to_label"]].compactMapValues { $0 }, in: m)
            guard let from, let to else { return (["error": from == nil ? why : whyTo], .none) }
            if !gate(Safety.risk(droppedOn: to.label, role: to.role), L("Drag “\(short(from.label))” to “\(short(to.label))”", "سحب «\(short(from.label))» على «\(short(to.label))»"), app: m.app, at: from.center) { return declined() }
            status(L("Dragging", "أسحب"))
            lastItem = from
            point(at: from.center)
            Actions.activate(m.app)
            through { Actions.drag(from: from.center, to: to.center) }
            return (["result": "dragged \(from.name) onto \(to.name)"], .light)

        case "press_keys":
            let combo = a["combo"] as? String ?? ""
            guard let app = map?.app ?? Screen.targetApp() else { return (["error": "no app"], .none) }
            let on = map.flatMap { m in m.items.first { $0.id == m.tree.focusedId } }, dialog = map?.tree.dialogText(around: on)
            let risk = Safety.risk(keys: combo, role: on?.role ?? "", label: on?.label ?? "", draft: map.map(hasDraft) ?? false, title: dialog == nil ? nil : map?.tree.dialog, dialog: dialog)
            if !gate(risk, L("Press ", "الضغط على ") + combo, app: app, at: nil) {
                return declined()
            }
            status("⌨︎ \(combo)")
            Actions.activate(app)
            let ok = Actions.press(combo)
            let nav = ["cmd+t", "cmd+w", "cmd+r", "cmd+[", "cmd+]", "ctrl+tab", "ctrl+shift+tab", "return", "enter", "cmd+q", "cmd+n", "cmd+down"]
                .contains(combo.lowercased().replacingOccurrences(of: " ", with: ""))
            return (ok ? ["result": "pressed \(combo)"] : ["error": "unknown key \(combo)"], nav ? .nav : .light)

        case "screenshot": return screenshot(a)

        case "make_folder":
            let name = a["name"] as? String ?? ""
            guard let app = map?.app ?? Screen.targetApp() else { return (["error": "no app"], .none) }
            if !gate(.light, L("Make the folder “\(short(name))”", "إنشاء المجلد «\(short(name))»"), app: app, at: nil) { return declined() }
            status(L("Making a folder", "أُنشئ مجلدًا"))
            let (url, new, why) = Files.make(name, in: a["in"] as? String ?? "")
            guard let url else { return (["error": why], .none) }
            filed = "\(new ? "made" : "chose") the folder «\(Files.short(url))»"
            tell("\(new ? "New folder" : "The folder is already there"): \(Files.short(url))", "\(new ? "أُنشئ المجلد" : "المجلد موجود من قبل"): \(Files.short(url))")
            return (["result": filed + ". What is saved from now on goes there. The user was told"], .none)

        case "put_files":
            let copy = a["copy"] as? Bool ?? false, names = Agent.list(a["files"])
            let since = (a["since"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let since, Files.date(since) == nil { return (["error": "since must look like 2026-12-22 18:30"], .none) }
            if names.isEmpty, since == nil, kept.isEmpty { return (["error": "say which files: their names, or since when"], .none) }
            let (dir, noDir) = Files.folder(a["folder"] as? String ?? "")
            guard let dir else { return (["error": noDir], .none) }
            var (files, why) = names.isEmpty && since == nil ? (kept.filter { FileManager.default.fileExists(atPath: $0.path) }, "") : Files.find(names, in: a["from"] as? String ?? "", since: since.flatMap(Files.date))
            files.removeAll { $0.resolvingSymlinksInPath().path == dir.resolvingSymlinksInPath().path }
            guard !files.isEmpty else { return (["error": why.isEmpty ? "these files are gone" : why], .none) }
            guard let app = map?.app ?? Screen.targetApp() else { return (["error": "no app"], .none) }
            let what = files.count == 1 ? "“\(short(files[0].lastPathComponent))”" : L("\(files.count) files", "\(files.count) ملفات")
            if !gate(copy ? .light : .moderate, L("\(copy ? "Copy" : "Move") \(what) to \(Files.short(dir))", "\(copy ? "نسخ" : "نقل") \(what) إلى \(Files.short(dir))"), app: app, at: nil) { return declined() }
            status(copy ? L("Copying files", "أنسخ الملفات") : L("Moving files", "أنقل الملفات"))
            let (now, wrong) = Files.put(files, into: dir, copy: copy)
            guard !now.isEmpty else { return (["error": wrong], .none) }
            kept = now
            let from = Set(files.map { Files.short($0.deletingLastPathComponent()) }).sorted().joined(separator: ", ")
            filed = "\(copy ? "copied" : "moved") \(now.prefix(5).map { "«\($0.lastPathComponent)»" }.joined(separator: ", "))\(now.count > 5 ? " and \(now.count - 5) more" : "") from «\(from)» to «\(Files.short(dir))»"
            tell("\(now.count == 1 ? now[0].lastPathComponent : "\(now.count) files") → \(Files.short(dir))", "\(now.count == 1 ? now[0].lastPathComponent : "\(now.count) ملفات") ← \(Files.short(dir))")
            return (["result": filed + ". The user was told"].merging(wrong.isEmpty ? [:] : ["warning": "not all of them: \(wrong)"]) { a, _ in a }, .none)

        case "send_files":
            let names = Agent.list(a["files"])
            let (files, why) = names.isEmpty ? (kept.filter { FileManager.default.fileExists(atPath: $0.path) }, "there is nothing saved a moment ago: say which files") : Files.find(names, in: a["from"] as? String ?? "", since: nil)
            guard !files.isEmpty else { return (["error": why], .none) }
            let (sent, wrong) = send(files, a["how"] as? String ?? "airdrop")
            guard let sent else { return (["error": wrong], .none) }
            if sent.isEmpty { return declined() }
            filed = "\(sent): \(files.prefix(5).map { "«\($0.lastPathComponent)»" }.joined(separator: ", "))"
            return (["result": filed], .none)

        case "wait":
            let secs = min(5, max(0.3, (a["seconds"] as? Double) ?? Double(a["seconds"] as? Int ?? 1)))
            status(L("One moment…", "لحظة…"))
            usleep(useconds_t(secs * 1_000_000))
            return (["result": "waited \(secs) s"], .light)

        case "scroll":
            guard let app = map?.app ?? Screen.targetApp() else { return (["error": "no app"], .none) }
            let d = a["direction"] as? String ?? "down"
            status(d == "up" || d == "top" ? L("Scrolling up", "أصعد في الصفحة") : L("Scrolling down", "أنزل في الصفحة"))
            Actions.activate(app)
            return (["result": Actions.scroll(app, d)], .light)

        case "scroll_to":
            guard let app = map?.app ?? Screen.targetApp() else { return (["error": "no app"], .none) }
            let t = a["text"] as? String ?? ""
            status(L("Searching the page", "أبحث في الصفحة"))
            let (r, p) = Actions.scrollTo(app, t)
            if let p { point(at: p, click: false) }
            return (r.hasPrefix("text not found") ? ["error": r] : ["result": r], .light)

        default:
            return (["error": "unknown function \(c.name)"], .none)
        }
    }

    // MARK: - screenshots and files (work)

    /// Told by the app itself, in the language of the request: so the model needs no turn of its own for it.
    private func tell(_ en: String, _ ar: String) {
        let text = (request.isEmpty ? Lang.current == .ar : UIModel.isArabic(request)) ? ar : en
        toldUser = true
        DispatchQueue.main.async { self.ui.show(.answer, text) }
    }
    private static func list(_ v: Any?) -> [String] {
        ((v as? [Any])?.map { "\($0)" } ?? (v as? String).map { [$0] } ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func screenshot(_ a: [String: Any]) -> ([String: Any], Settle) {
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            DispatchQueue.main.async { self.ui.show(.error, L("Mousify needs Screen Recording for screenshots. Turn it on, then open Mousify again", "يحتاج Mousify إذن Screen Recording لالتقاط الصور. فعّله ثم افتح Mousify من جديد"), seconds: 20, fix: .screen) }
            return (["error": "macOS doesn't allow Mousify to take screenshots yet. The user was told how to turn it on: end with done"], .none)
        }
        guard let m = map else { return (["error": "no window"], .none) }
        let words = a["part"] as? String ?? "", id = Agent.number(a["id"]).flatMap { Int(exactly: $0) }, whole = a["whole"] as? String ?? ""
        let place = a["folder"] as? String ?? "", how = a["send"] as? String ?? ""
        let (dir, noDir) = Files.folder(place)
        guard let dir else { return (["error": noDir], .none) }
        status(L("Taking a screenshot", "ألتقط صورة للشاشة"))
        let (shot, why): (Capture.Shot?, String)
        if !words.isEmpty { (shot, why) = Capture.part(words, to: a["to"] as? String ?? "", in: m.app) }
        else if let id { (shot, why) = m.items.first { $0.id == id }.map { Capture.item($0, of: m) } ?? (nil, "no element \(id) on the current screen") }
        else { (shot, why) = whole == "screen" ? Capture.screen(m.app) : Capture.window(m.app) }
        guard let shot, let png = Capture.png(shot.image) else { return (["error": why], .none) }
        let name = Files.clean(a["name"] as? String ?? ""), (url, wrong) = Files.save(png, name.isEmpty ? Capture.name() : name, in: dir)
        guard let url else { return (["error": wrong], .none) }
        kept = [url]
        if !place.isEmpty { Files.topic = dir }
        Log.d("  📸 \(shot.about): \(shot.image.width)x\(shot.image.height) px, \(png.count / 1024) KB\(shot.cut ? ", cut off" : "")")
        filed = "saved \(shot.about) as «\(url.lastPathComponent)» in «\(Files.short(dir))»"
        let end = shot.cut ? (" (the end is missing: it didn't fit)", " (ينقصها جزء لم تتّسع له النافذة)") : ("", "")
        tell("Screenshot saved in \(Files.short(dir))\(end.0)", "حُفظت اللقطة في \(Files.short(dir))\(end.1)")
        var r: [String: Any] = ["result": filed + ". The user was told"]
        if shot.cut { r["warning"] = "a part of it is missing, because it can't be shown completely" }
        if !how.isEmpty {
            let (sent, wrong) = send([url], how)
            if let sent, !sent.isEmpty { filed += ", \(sent)"; r["result"] = filed } else { r["warning"] = sent == nil ? wrong : "it is saved, but the user didn't want it sent" }
        }
        return (r, .none)
    }

    /// nil: it didn't work, with the reason. Empty: the user said no.
    private func send(_ files: [URL], _ how: String) -> (String?, String) {
        if how == "copy" {
            Files.copy(files)
            tell("Copied. Paste it wherever you like", "نُسخت. الصقها حيث تريد")
            return ("copied to the clipboard; paste with cmd+v", "")
        }
        guard let app = map?.app ?? Screen.targetApp() else { return (nil, "no app") }
        let what = files.count == 1 ? "“\(short(files[0].lastPathComponent))”" : L("\(files.count) files", "\(files.count) ملفات")
        if !gate(.light, L("Open AirDrop with \(what)", "فتح AirDrop مع \(what)"), app: app, at: nil) { return ("", "") }
        status(L("Opening AirDrop", "أفتح AirDrop"))
        let arabic = UIModel.isArabic(request)
        let ok = AirDrop.send(files) { [weak self] arrived, why in
            DispatchQueue.main.async { self?.ui.show(arrived ? .info : .error, arrived ? (arabic ? "أُرسلت عبر AirDrop" : "Sent with AirDrop") : (arabic ? "لم يتم الإرسال: " : "Not sent: ") + why, seconds: 5) }
        }
        guard ok else { return (nil, "AirDrop is not available now: Wi-Fi and Bluetooth must be on") }
        tell("Pick who gets it in the AirDrop window", "اختر المستلم من نافذة AirDrop")
        return ("opened AirDrop with it. The user picks the receiver there, you can't", "")
    }

    /// One action in plain words, for the working memory.
    private func describe(_ c: LiveSession.Call) -> String? {
        let a = c.args
        func q(_ k: String) -> String { "«\(String(describing: a[k] ?? "").prefix(70))»" }
        func target() -> String { lastItem.map { ($0.label == "icon" ? q("label") : "«\($0.label.prefix(60))»") + ($0.place.isEmpty ? "" : " of «\($0.place)»") } ?? q("label") }
        switch c.name {
        case "click":
            let how = (a["double"] as? Bool == true) ? "opened" : (a["right"] as? Bool == true) ? "right-clicked" : "clicked"
            let win = map.flatMap { m in m.text.range(of: "window=\"").map { r in m.text[r.upperBound...].prefix { $0 != "\"" } } }
            let line = "\(how) \(target())" + (win.map { " in \(map?.app.localizedName ?? "") window «\($0.prefix(50))»" } ?? "")
            if how == "opened" { opened = String(line.dropFirst(7)) }
            return line
        case "type_text":
            return "typed \(q("text"))" + (lastItem == nil ? "" : " into \(target())") + ((a["submit"] as? Bool == true) ? " + Enter" : "")
        case "drag": return "dragged \(target()) onto \(q("to_label"))"
        case "open_url": return "opened \(a["url"] ?? "")"
        case "press_keys": return "keys \(a["combo"] ?? "")"
        case "open_app": return "switched to \(a["name"] ?? "")"
        case "quit_app": return "quit \(a["name"] ?? "")"
        case "screenshot", "make_folder", "put_files", "send_files": return filed
        case "scroll": return "scrolled \(a["direction"] ?? "")"
        case "scroll_to": return "showed \(q("text"))"
        case "read_page": return "read the page"
        case "look": return "looked at a picture"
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
        DispatchQueue.main.async { self.ui.show(.info, L("OK, I didn't do anything", "حسناً، لم أفعل شيئاً"), seconds: 2) }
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
        guards.append("approval"); Log.d("  approval needed (\(risk), mode \(mode.title)): \(title)")
        if let auto = Config.env["MOUSIFY_AUTO_APPROVE"] {          // tests only: answer the approval automatically after 2 s
            DispatchQueue.main.async { [self] in
                ui.phase = .approval
                ui.approval = UIModel.Approval(title: title, detail: L("In \(app.localizedName ?? "-"). Risk: ", "في \(app.localizedName ?? "-"). التصنيف: ") + risk.arabic) { _ in }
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
            ui.approval = UIModel.Approval(title: title, detail: L("In \(app.localizedName ?? "-"). Risk: ", "في \(app.localizedName ?? "-"). التصنيف: ") + risk.arabic) { [weak self] yes in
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

    /// The element the model means: by id when the label it copied fits, else by label (and the row or card it named),
    /// also where the page is scrolled away. nil comes with the reason, in words the model can act on.
    private func resolve(_ a: [String: Any], in m: ScreenMap) -> (Item?, String) {
        func low(_ s: String) -> String { s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let id = Agent.number(a["id"]).flatMap { Int(exactly: $0) }
        let byId = id.flatMap { i in m.items.first { $0.id == i } }
        let want = a["label"].map { low("\($0)") } ?? "", near = a["near"] as? String
        if want.isEmpty { return (byId, "no element \(id ?? 0) on the current screen") }
        // copied with or without its value and marks, or one without a name, described in the model's own words
        let fits = byId.map { $0.label.isEmpty || $0.label == "icon" || seen != nil && $0.label.hasPrefix("photo ") || low($0.label).contains(want) || want.contains(low($0.label)) } ?? false
        /// Several icons or photos without a name, and no telling which: a click would be a guess.
        func nameless(_ it: Item) -> String? {
            let same = m.items.filter { $0.role == it.role && $0.label == it.label }
            let beside = near.map { n in m.tree.homes(n).filter { i in same.contains { $0.id == m.items[i].id } }.count }
            guard it.label == "icon" || it.label.hasPrefix("photo "), same.count > 1, beside != 1 else { return nil }
            return "\(same.count) \(it.label == "icon" ? "icons" : "pictures") here have no name: \(Look.on ? "look first, then " : "")call it by the id of the one you mean"
        }
        if let near, !near.isEmpty {
            if fits, let it = byId, it.place.isEmpty || low(it.place).contains(low(near)) { return (it, "") }
            if let it = m.tree.pick(want, near: near) { return nameless(it).map { (nil, $0) } ?? (it, "") }
            if let it = Screen.find(m.app, want, near: near) { return (it, "") }
            return (nil, "no «\(want)» next to «\(near)» on this page")
        }
        if fits { return (byId, "") }
        if let it = m.tree.pick(want) {
            if let why = nameless(it) { return (nil, why) }
            let twins = m.items.filter { $0.role == it.role && $0.label == it.label && !$0.place.isEmpty }
            if twins.count > 1 { return (nil, "\(twins.count) elements are called «\(it.label)»: say which one with near, e.g. near=\"\(twins[0].place)\"") }
            if let id { Log.d("  🔧 id \(id) → \(it.id) (label «\(want)»)") }
            return (it, "")
        }
        if let it = Screen.find(m.app, want, near: nil) { Log.d("  🔭 \(it.name) is scrolled away"); return (it, "") }
        let words = want.split(separator: " ").filter { $0.count > 2 }
        let close = m.items.filter { i in !Screen.passive.contains(i.role) && words.contains { low(i.label).contains($0) } }.prefix(4).map(\.name)
        return (nil, "nothing is called «\(want)» on this page" + (close.isEmpty ? "" : ". Close to it: " + close.joined(separator: ", ")))
    }

    /// The control that a caption belongs to: the nearest one beside or below it.
    private func beside(_ it: Item, in m: ScreenMap) -> Item? {
        func gap(_ r: CGRect) -> CGFloat { max(0, r.minX - it.rect.maxX, it.rect.minX - r.maxX) + max(0, r.minY - it.rect.maxY, it.rect.minY - r.maxY) }
        return m.items.filter { !Screen.passive.contains($0.role) && $0.rect.maxY > it.rect.minY + 4 && gap($0.rect) < 60 && m.tree.isInPage($0) == m.tree.isInPage(it) }.min { gap($0.rect) < gap($1.rect) }
    }

    /// «1F» on the seating plan, «Beirut» on the map: the model names a thing on a picture, by the picture's id or after a look at
    /// the whole page. Where that is, from 0 to 1000 across and down, the eyes can tell.
    private func drawnPlace(_ a: [String: Any], in m: ScreenMap) -> CGPoint? {
        guard Look.on, !Engine.current.sees, a["x"] == nil, let what = a["label"] as? String, !what.isEmpty, m.tree.pick(what) == nil else { return nil }
        let id = Agent.number(a["id"]), on = m.items.first { Double($0.id) == id && $0.role == "img" }
        if let on { guard !on.label.lowercased().contains(what.lowercased()), !what.hasPrefix("photo") else { return nil } }
        else { guard id == nil, seen?.isSheet == false, Screen.find(m.app, what, near: nil) == nil else { return nil } }
        guard let picture = Look.take(on?.id, page: on == nil, of: m).0 else { return nil }
        seen = picture
        return eyes(picture, "Where is «\(what)»?").at
    }

    /// The item as it is right now, scrolled into view. Pages rebuild their elements all the time: if this one is gone, its
    /// successor with the same name takes its place, never whatever sits at the old spot.
    private func stillThere(_ it: Item, _ a: [String: Any], _ m: ScreenMap) -> Item? {
        if let now = Screen.reveal(it, in: m) { return now }
        guard let fresh = refreshMap(send: false) else { return nil }
        let same = fresh.items.filter { $0.role == it.role && $0.label == it.label }
        return (same.first { $0.place == it.place } ?? (same.count == 1 ? same[0] : nil)).flatMap { Screen.reveal($0, in: fresh) }
    }

    /// Mousify's own panel can lie over the target: let the real mouse through it for a moment.
    @discardableResult private func through<T>(_ act: () -> T) -> T {
        DispatchQueue.main.sync { panel.panel.ignoresMouseEvents = true }
        defer { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.panel.panel.ignoresMouseEvents = false } }
        return act()
    }

    /// A message, a mail or a comment is being written.
    private func hasDraft(_ m: ScreenMap) -> Bool { m.items.contains { !$0.value.isEmpty && ($0.role == "textarea" || Safety.composes($0.label)) } }

    /// Models write numbers as numbers, and now and then as text.
    private static func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init) }
    private func short(_ s: String, _ n: Int = 40) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }
    private func compact(_ a: [String: Any]) -> String {
        a.map { "\($0.key)=\(String(describing: $0.value).prefix(60))" }.sorted().joined(separator: " ")
    }
}
