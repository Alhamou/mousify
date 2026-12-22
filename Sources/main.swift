import AppKit

/// Mousify — talk to your Mac. Menu-bar app + floating panel; tap the right ⌥ key to talk.
/// Test flags: --text "command"  --audio file.wav  --exit (quit after the first task)
final class AppDelegate: NSObject, NSApplicationDelegate {
    var ui: UIModel!
    var panel: PanelController!
    var cursor: GhostCursor!
    var agent: Agent!
    var status: NSStatusItem!
    private var optDownAt: Date?
    private var optClean = false
    private var monitors: [Any] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.5)      // an app that doesn't answer may not hold us up for 6 s
        ui = UIModel()
        panel = PanelController(model: ui)
        cursor = GhostCursor()
        agent = Agent(ui: ui, cursor: cursor, panel: panel)
        setupStatusItem()
        setupHotkey()
        Log.d("Mousify started · engine \(Engine.current.rawValue) (\(Engine.current.model)) · mode \(SafetyMode.current.title) · AX trusted \(AXIsProcessTrusted())")
        if !AXIsProcessTrusted() {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            ui.show(.error, L("First run: give Mousify Accessibility access in System Settings → Privacy & Security", "أول مرة: اعطي Mousify صلاحية Accessibility من System Settings ← Privacy & Security"), seconds: 20)
        } else if Config.apiKey() == nil {
            ui.show(.error, L("No GEMINI_API_KEY found in ~/.zprofile", "ما لقيت GEMINI_API_KEY بـ ~/.zprofile"), seconds: 20)
        }

        let args = CommandLine.arguments
        if args.contains("--map") || args.contains("--page") {          // debugging: print what the model would see
            DispatchQueue.global().async {
                if let app = Screen.targetApp() {
                    print(args.contains("--page") ? Screen.readPage(app) : Screen.build(app).text)
                }
                exit(0)
            }
            return
        }
        if let i = args.firstIndex(of: "--press"), i + 1 < args.count {   // tests: one shortcut in the front app
            DispatchQueue.global().async {
                if let app = Screen.targetApp() { Actions.activate(app); _ = Actions.press(args[i + 1]); usleep(300_000) }
                exit(0)
            }
            return
        }
        agent.exitWhenDone = args.contains("--exit")
        if let i = args.firstIndex(of: "--text"), i + 1 < args.count {
            // several commands: "first || second || third" run one after another
            var queue = args[i + 1].components(separatedBy: "||").map { $0.trimmingCharacters(in: .whitespaces) }
            let first = queue.removeFirst()
            agent.onTaskEnd = { [weak self] in
                guard !queue.isEmpty else { return false }
                let next = queue.removeFirst()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { Log.d("── next command: \(next)"); self?.agent.submitText(next) }
                return true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.agent.submitText(first) }
        }
        if let i = args.firstIndex(of: "--panel-text"), i + 1 < args.count {   // test: the real typing path (panel takes the keyboard)
            let t = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                ui.typing = true; ui.onTypingChanged?(true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
                    Log.d("panel key before submit: \(panel.panel.isKeyWindow)")
                    ui.typed = ""; ui.typing = false; ui.onTypingChanged?(false)
                    Log.d("panel key after submit: \(panel.panel.isKeyWindow)")
                    ui.onSubmitText?(t)
                }
            }
        }
        if let i = args.firstIndex(of: "--audio"), i + 1 < args.count {
            let f = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.agent.startListening(file: f) }
        }
        if args.contains("--listen") { agent.startListening() }
    }

    // MARK: menu bar

    private func setupStatusItem() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Mousify")
        rebuildMenu()
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.addItem(item(L("Talk / stop listening   (right ⌥)", "احكي / وقّف السمع   (⌥ اليمين)"), #selector(toggleListen)))
        menu.addItem(item(L("Type a command", "اكتب أمر"), #selector(typeCommand)))
        menu.addItem(.separator())
        let header = NSMenuItem(title: L("Safety mode", "وضع الأمان"), action: nil, keyEquivalent: ""); header.isEnabled = false
        menu.addItem(header)
        for mode in SafetyMode.allCases {
            let mi = item("\(mode.title) — \(mode.detail)", #selector(setMode(_:)))
            mi.tag = mode.rawValue
            mi.state = mode == SafetyMode.current ? .on : .off
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        let eh = NSMenuItem(title: L("Engine", "المحرك"), action: nil, keyEquivalent: ""); eh.isEnabled = false
        menu.addItem(eh)
        for (i, e) in Engine.allCases.enumerated() {
            let mi = item("\(e.title) — \(e.detail)", #selector(setEngine(_:)))
            mi.tag = i
            mi.state = e == Engine.current ? .on : .off
            menu.addItem(mi)
        }
        let pi = item("\(Look.title) — \(Look.detail)", #selector(togglePictures)); pi.state = Look.wanted ? .on : .off
        menu.addItem(pi)
        menu.addItem(.separator())
        let bh = NSMenuItem(title: L("Open websites in", "افتح المواقع بـ"), action: nil, keyEquivalent: ""); bh.isEnabled = false
        menu.addItem(bh)
        for b in Browser.installed {
            let mi = item(b.name, #selector(setBrowser(_:)))
            mi.representedObject = b.id; mi.image = b.icon
            mi.state = b == Browser.current ? .on : .off
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        let lh = NSMenuItem(title: L("Language", "اللغة"), action: nil, keyEquivalent: ""); lh.isEnabled = false
        menu.addItem(lh)
        for (i, l) in Lang.allCases.enumerated() {
            let mi = item(l.title, #selector(setLang(_:)))
            mi.tag = i
            mi.state = l == Lang.current ? .on : .off
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        menu.addItem(item(L("Reset panel position", "رجّع الشريط لمكانه"), #selector(resetPanel)))
        menu.addItem(item(L("Open log", "افتح السجل"), #selector(openLog)))
        menu.addItem(item(L("Quit Mousify", "اطلع من Mousify"), #selector(quit)))
        menu.delegate = self
        status.menu = menu
    }
    private func item(_ t: String, _ s: Selector) -> NSMenuItem {
        let m = NSMenuItem(title: t, action: s, keyEquivalent: ""); m.target = self; return m
    }
    @objc private func toggleListen() { agent.hotkey() }
    @objc private func typeCommand() { ui.typing = true; panel.focusForTyping(true) }
    @objc private func setMode(_ sender: NSMenuItem) {
        if let m = SafetyMode(rawValue: sender.tag) { SafetyMode.current = m; ui.mode = m }
        rebuildMenu()
    }
    @objc private func setEngine(_ sender: NSMenuItem) {
        agent.setEngine(Engine.allCases[sender.tag]); rebuildMenu()
    }
    @objc private func togglePictures() { agent.setPictures(!Look.wanted); rebuildMenu() }
    @objc private func setBrowser(_ sender: NSMenuItem) {
        guard let b = Browser.installed.first(where: { $0.id == sender.representedObject as? String }) else { return }
        Browser.choose(b); ui.browser = b; rebuildMenu()
    }
    @objc private func setLang(_ sender: NSMenuItem) {
        let l = Lang.allCases[sender.tag]
        Lang.current = l; ui.lang = l
        ui.mode = SafetyMode.current                 // re-publish so titles redraw in the new language
        rebuildMenu()
    }
    @objc private func openLog() { NSWorkspace.shared.open(Log.url) }
    @objc private func resetPanel() { panel.resetPosition() }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: hotkey — tap the right Option key alone

    private func setupHotkey() {
        let handler: (NSEvent) -> Void = { [weak self] e in self?.key(e) }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: handler) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { e in handler(e); return e }) { monitors.append(l) }
    }

    private func key(_ e: NSEvent) {
        if e.type == .keyDown { optClean = false; return }
        guard e.keyCode == 61 else { optClean = false; return }          // 61 = right Option
        let down = e.modifierFlags.contains(.option)
        if down {
            optDownAt = Date(); optClean = e.modifierFlags.intersection([.command, .control, .shift]).isEmpty
        } else if optClean, let t = optDownAt, Date().timeIntervalSince(t) < 0.45 {
            optClean = false
            agent.hotkey()
        }
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        for mi in menu.items where mi.action == #selector(setMode(_:)) { mi.state = mi.tag == SafetyMode.current.rawValue ? .on : .off }
        for mi in menu.items where mi.action == #selector(togglePictures) { mi.state = Look.wanted ? .on : .off }
        for mi in menu.items where mi.action == #selector(setBrowser(_:)) { mi.state = mi.representedObject as? String == Browser.current?.id ? .on : .off }
    }
}

// tests (tools/live/brain.py): the prompt, the tools and the words that need an OK, without starting the app
if CommandLine.arguments.contains("--prompt") {
    let all: [String: Any] = ["system": Prompt.system, "flashNote": Prompt.flashNote, "first": Prompt.first, "tools": Prompt.tools, "flashTools": Prompt.flashTools,
                              "safety": ["critical": Safety.critical, "finishing": Safety.finishing, "deals": Safety.deals, "moderate": Safety.moderate, "replies": Safety.replies,
                                         "firstOnly": Safety.firstOnly, "aloneOnly": Safety.aloneOnly, "before": Safety.before, "harmless": [Safety.harmless], "bin": Safety.bin, "final": Safety.final,
                                         "wayOut": Safety.wayOut, "composers": Safety.composers, "searches": Safety.searches, "secrets": Safety.secrets],
                              "vocabulary": Config.vocabulary,
                              "eyes": Eyes.prompt, "eyesAnswer": Eyes.answer]
    FileHandle.standardOutput.write((try? JSONSerialization.data(withJSONObject: all)) ?? Data())
    exit(0)
}

// tests (tools/live/risk.py): what needs an OK, for a list of clicks and keys
if CommandLine.arguments.contains("--risk") {
    let asked = (try? JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile())) as? [[String: String]] ?? []
    let risks = asked.map { a -> Int in
        let label = a["label"] ?? "", role = a["role"] ?? "", draft = a["draft"] != nil
        if a["drop"] != nil { return Safety.risk(droppedOn: label, role: role).rawValue }
        return (a["keys"].map { Safety.risk(keys: $0, role: role, label: label, draft: draft, title: a["title"], dialog: a["dialog"]) } ?? Safety.risk(of: label, role: role, draft: draft, dialog: a["dialog"])).rawValue
    }
    FileHandle.standardOutput.write((try? JSONSerialization.data(withJSONObject: risks)) ?? Data())
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
