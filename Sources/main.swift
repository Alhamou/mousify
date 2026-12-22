import AppKit

/// Mousify — talk to your Mac. Menu-bar app + floating panel; tap the right ⌥ key (or the one chosen in the settings) to talk.
/// Test flags: --text "command"  --audio file.wav  --exit (quit after the first task)
final class AppDelegate: NSObject, NSApplicationDelegate {
    var ui: UIModel!
    var panel: PanelController!
    var cursor: GhostCursor!
    var agent: Agent!
    var status: NSStatusItem!
    var settings: SettingsWindow!
    private var optDownAt: Date?
    private var optClean = false
    private var monitors: [Any] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.5)      // an app that doesn't answer may not hold us up for 6 s
        ui = UIModel()
        panel = PanelController(model: ui)
        cursor = GhostCursor()
        agent = Agent(ui: ui, cursor: cursor, panel: panel)
        settings = SettingsWindow(model: ui) { [weak self] in self?.panel.resetPosition() }
        ui.onSettings = { [weak self] in self?.settings.show() }
        ui.onFix = { [weak self] fix in
            switch fix {
            case .accessibility: Setup.askAccessibility()
            case .microphone: Setup.open("Privacy_Microphone")
            case .screen: Setup.askScreen()
            case .key: self?.settings.show(.engine)
            }
        }
        setupEditMenu()
        setupStatusItem()
        setupHotkey()
        Log.d("Mousify started · engine \(Engine.current.rawValue) (\(Engine.current.model)) · mode \(SafetyMode.current.title) · AX trusted \(AXIsProcessTrusted())")
        let args = CommandLine.arguments
        if args.count == 1 || args[1].hasPrefix("-NS") || args[1].hasPrefix("-psn"), !settings.setup.ready { settings.show(.setup) }     // not in the tests, which pass flags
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

    /// Short on purpose: what is used often, and the way to the settings. Filled in each time it opens, so it is never out of date.
    private func rebuildMenu() {
        let menu = status.menu ?? NSMenu()
        menu.removeAllItems()
        menu.addItem(item(ui.micOn ? L("Stop listening", "أوقف الاستماع") : L("Talk", "تحدث"), #selector(toggleListen), "mic", hint: ui.hotkey.title))
        menu.addItem(item(L("Type a command", "اكتب أمراً"), #selector(typeCommand), "keyboard"))
        menu.addItem(.separator())
        let modes = NSMenu()
        for mode in SafetyMode.allCases {
            let mi = item(mode.title, #selector(setMode(_:)), mode.symbol, hint: mode.detail)
            mi.tag = mode.rawValue; mi.state = mode == SafetyMode.current ? .on : .off
            modes.addItem(mi)
        }
        menu.addItem(submenu(L("Safety mode", "وضع الأمان"), "shield", modes))
        let engines = NSMenu()
        for (i, e) in Engine.allCases.enumerated() {
            let mi = item(e.title, #selector(setEngine(_:)), e.symbol, hint: e.detail)
            mi.tag = i; mi.state = e == Engine.current ? .on : .off
            engines.addItem(mi)
        }
        menu.addItem(submenu(L("Engine", "المحرك"), "bolt", engines))
        let s = item(L("Settings…", "الإعدادات…"), #selector(openSettings), "gearshape"); s.keyEquivalent = ","
        menu.addItem(s)
        menu.addItem(.separator())
        let q = item(L("Quit Mousify", "إنهاء Mousify"), #selector(quit), nil); q.keyEquivalent = "q"
        menu.addItem(q)
        menu.delegate = self
        menu.userInterfaceLayoutDirection = Lang.current == .ar ? .rightToLeft : .leftToRight
        status.menu = menu
    }
    private func submenu(_ title: String, _ symbol: String, _ menu: NSMenu) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        mi.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil); mi.submenu = menu
        return mi
    }
    private func item(_ t: String, _ s: Selector, _ symbol: String?, hint: String = "") -> NSMenuItem {
        let m = NSMenuItem(title: t, action: s, keyEquivalent: ""); m.target = self
        if let symbol { m.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        if #available(macOS 14.4, *), !hint.isEmpty { m.subtitle = hint }
        return m
    }
    /// Never seen, as Mousify has no menu bar of its own, but without it ⌘V, ⌘C, ⌘A and ⌘W do nothing in its windows.
    private func setupEditMenu() {
        let edit = NSMenu()
        for (key, action) in [("x", #selector(NSText.cut(_:))), ("c", #selector(NSText.copy(_:))), ("v", #selector(NSText.paste(_:))), ("a", #selector(NSText.selectAll(_:))), ("w", #selector(NSWindow.performClose(_:)))] {
            edit.addItem(NSMenuItem(title: key, action: action, keyEquivalent: key))
        }
        let holder = NSMenuItem(); holder.submenu = edit
        let main = NSMenu(); main.addItem(NSMenuItem()); main.addItem(holder)
        NSApp.mainMenu = main
    }
    @objc private func toggleListen() { agent.hotkey() }
    @objc private func typeCommand() { ui.typing = true; panel.focusForTyping(true) }
    @objc private func setMode(_ sender: NSMenuItem) {
        if let m = SafetyMode(rawValue: sender.tag) { SafetyMode.current = m; ui.mode = m }
    }
    @objc private func setEngine(_ sender: NSMenuItem) { agent.setEngine(Engine.allCases[sender.tag]) }
    @objc private func openSettings() { settings.show() }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: hotkey — tap the chosen key alone (the right Option key at first)

    private func setupHotkey() {
        let handler: (NSEvent) -> Void = { [weak self] e in self?.key(e) }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: handler) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { e in handler(e); return e }) { monitors.append(l) }
    }

    private func key(_ e: NSEvent) {
        if e.type == .keyDown { optClean = false; return }
        let hot = ui.hotkey
        guard e.keyCode == hot.code else { optClean = false; return }
        let down = e.modifierFlags.contains(hot.flag)
        if down {
            optDownAt = Date(); optClean = e.modifierFlags.intersection([.option, .command, .control, .shift]).subtracting(hot.flag).isEmpty
        } else if optClean, let t = optDownAt, Date().timeIntervalSince(t) < 0.45 {
            optClean = false
            agent.hotkey()
        }
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) { rebuildMenu() }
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
