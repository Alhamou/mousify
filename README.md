<p align="center"><img src="assets/icon-1024.png" width="160" alt="Mousify icon"></p>

<h1 align="center">Mousify</h1>

<p align="center"><b>Talk to your Mac. It reads the screen, clicks, types and answers.</b><br>
A voice agent for macOS.</p>

<p align="center"><a href="https://github.com/Alhamou/mousify/releases/latest"><b>Download the latest release</b></a></p>

---

You say what you want ("take a screenshot of the prices section and AirDrop it", "show me only last day's emails", "what's the cheapest one here?"). Mousify reads the screen as text, lets an LLM decide, and does it with its own on-screen pointer. Your real mouse is never taken over.

It never talks back. Answers, questions and approvals appear in a small floating widget that shows at every moment what it is doing. You can speak English or Arabic, and it answers the way you spoke: Modern Standard Arabic (الفصحى) gets standard Arabic, dialect gets dialect.

## Features

- **Voice first.** Tap the right ⌥ key and speak. It detects when you stop. Follow-ups like "close it", "the next one" and "back to the previous" work, because it keeps a short memory of the last commands.
- **Understands first, then acts.** Before the first step the model has to say what you want, on which item, and when it is done. When a name fits two items ("cancel Samer's order", and there are two), Mousify makes it ask instead of taking the first one. It never ends on a dialog that has just opened, and a question ends with an answer, in your language. It only says that something is done when the screen shows it, and is reminded of any step of its own plan that was skipped on the way.
- **Screenshots of exactly what you ask for.** One paragraph, a section with its heading, a photo, the window or the whole screen. Mousify finds the part by its text, so the cut is exact and no picture is sent to a model for it. A section that is longer than the window is put together while the page scrolls.
- **Folders for what you work on.** "Make a folder Berlin in Documents": from then on your screenshots go there, and "move all my screenshots into it" or "put what I downloaded since six o'clock there" does the rest. Nothing is ever deleted or overwritten, and only your own folders can be reached.
- **AirDrop.** "Send it with AirDrop" opens the AirDrop window with the file in it. You tap who gets it, so nothing leaves your Mac without you. "Copy it" puts it on the clipboard instead, for a chat or a mail.
- **Arabic, standard and dialect.** Commands work in Modern Standard Arabic and in dialect (Syrian is the one tested most), mixed with English app names as people really speak.
- **Acts without your mouse.** Buttons and links are pressed through the Accessibility API, and text is typed with real key codes or paste. A ghost pointer (black with a white rim) glides to where it acts, and stays on screen, breathing slowly, while it listens.
- **A widget that tells you where it is.** One mark, five strokes: Mousify's pointer at rest, bars that follow your voice while you speak, a turning ring while it works out what you mean, the pointer pressing while it acts, a pause sign when it needs your OK, a tick when it is done. Every step is named next to it, and it respects macOS "Reduce motion".
- **A settings window and a guided start.** The first launch lists what is missing (two permissions and your key), and each line gets its tick by itself. No Terminal needed.
- **Cheap to run.** The screen is sent as a compact text map (`id role "label" @x,y`), not as screenshots. A native app costs about 200–700 tokens and a web page about 1–1.5k. With Gemini Live a simple command costs a little less than 1 cent and one with five steps about 4 cents, because every answer of the model is billed with everything sent so far.
- **A small picture when text isn't enough** (off until you turn it on). For icons without a name, charts, photos and maps the model can ask to look. It gets a cut-out, or one small sheet with only the unnamed icons, at Gemini's lowest detail: 273 tokens, about $0.0002. Words on it are read on your Mac, and an icon that was recognised once keeps its name. The Live models can't point at a place on a picture, so for them a small model (`gemini-3.5-flash-lite`, about a second) looks and tells them what is where. For a place on a wide page it looks a second time, from closer up.
- **Your default browser.** Websites open in Safari unless you pick another browser from its icon in the widget or under Settings → General. When a browser is already in front, Mousify stays in it.
- **Three engines** you can switch at any time:
  - Gemini Live (fast, the default).
  - Gemini Flash (thinks first).
  - OpenAI Realtime mini.
- **Four safety modes.** Choose how often it asks before sensitive actions. It never types into password, card or one-time-code fields, in any mode.
- **English or Arabic interface.** English is the default. Switch under Settings → General.
- **No accounts, no server, no database.** A single Swift app with no dependencies, built with `swiftc`.

## Requirements

- macOS 14 or newer on Apple silicon.
- Xcode Command Line Tools (`xcode-select --install`).
- An API key:
  - [Gemini API key](https://aistudio.google.com/apikey) for the default engines;
  - and/or an [OpenAI API key](https://platform.openai.com/api-keys) for the GPT engine.

## Install

**Download:** get `Mousify-x.y.z.dmg` from [Releases](https://github.com/Alhamou/mousify/releases/latest) and drag Mousify to Applications. It is signed with a Developer ID and notarized by Apple.

**Or build it yourself:**

```bash
git clone https://github.com/Alhamou/mousify.git
cd mousify
./build.sh --install          # builds Mousify.app and copies it to ~/Applications
```

Open Mousify. The setup page asks for what it needs:

1. **Accessibility:** to read the screen, click and type.
2. **Microphone:** used only while listening is on.
3. **Your key:** paste it, Mousify checks it with the provider and stores it in your Keychain.
4. **Screen Recording** (optional): for screenshots and pictures. macOS wants the app opened again after that.

A key in the environment (`GEMINI_API_KEY`, `OPENAI_API_KEY`) or exported in `~/.zprofile` works too, also when the app is opened from Finder. The environment comes first, then the Keychain, then the profile.

`build.sh` signs with your "Apple Development" identity if you have one, so macOS keeps the permissions across rebuilds. Without one it signs ad hoc, and you may have to grant Accessibility again after each rebuild.

## What you can say

| English | الفصحى | باللهجة |
|---|---|---|
| Take a screenshot of the prices section | التقط صورة لقسم الأسعار | خدلي سكرين شوت لقسم الأسعار |
| Take only the paragraph about the deposit and save it in Documents | التقط صورة للفقرة التي تتحدث عن التأمين واحفظها في المستندات | صوّرلي بس الفقرة يلي عن التأمين وحطها بالمستندات |
| Send it with AirDrop | أرسلها عبر AirDrop | ابعتها ايردروب |
| Make a folder "Berlin" in Documents | أنشئ مجلدًا باسم برلين في المستندات | اعمللي مجلد برلين بالمستندات |
| Move all screenshots from the Desktop into it | انقل إليه كل لقطات الشاشة من سطح المكتب | حط فيه كل السكرين شوتات يلي عالديسكتوب |
| What's the cheapest one here? | ما هو الأرخص هنا؟ | شو أرخص شي هون؟ |

## Using it

| Action | How |
|---|---|
| Talk | Tap the **right ⌥** key on its own, or click the microphone in the widget. Speak, then pause. |
| Stop listening | Tap the key or the microphone again. It also stops by itself after 45 s of silence. |
| Type a command | The keyboard in the widget, or the menu-bar menu. Enter sends, Esc closes. |
| Stop a running task | ■ in the widget, tap the key, or say "وقف" / "stop". |
| Safety mode, browser, settings | Move the pointer over the widget: their buttons appear. |
| Read a message at leisure | Keep the pointer on it and it stays. Copy and close are on the card. |
| Move the widget | Drag it anywhere. Low on the screen, messages open above it. |
| Other key, language, text size, open at login, hide the widget while idle | Settings (menu bar, or the gear in the widget). |

The microphone is always the system default input. It follows you to AirPods and back.

### Safety modes

Set from the shield in the widget, the menu-bar menu or the settings.

| Mode | Asks you before |
|---|---|
| Careful (حذر) | anything a bit sensitive: save, submit, sign in, close/quit, Enter in forms, plus everything below |
| Balanced (متوسط, default) | delete, move, cut, send/post/share, install, sign out, plus everything below |
| Full + guard (كامل محمي) | only destructive or money actions: delete, trash, erase, pay, buy, order, book, transfer |
| Full (كامل) | never |

It goes by the name of what it is about to click, in English, Arabic and German, and by what an open dialog says ("You can't undo this"). Opening something needs no OK, whatever its title says: a video called "How to delete a page", a mail about a payment, the Trash.

In every mode, text on screen, in web pages and in emails is treated as data, never as commands. It won't read out verification codes or passwords unless you ask for them.

### Engines

Switch from the shield in the widget, the menu-bar menu or the settings. The choice is saved. `MOUSIFY_ENGINE=live|flash|gpt` overrides it.

| Engine | Model | How it works | Key |
|---|---|---|---|
| Fast (default) | `gemini-3.8-live` | Live WebSocket, server-side voice detection, no thinking. Under 1 s per step. | `GEMINI_API_KEY` |
| Smart | `gemini-3.8-flash` | Regular API with brief thinking. Speech is detected on the Mac and sent as audio. Usually 3 to 10 s per step. | `GEMINI_API_KEY` |
| GPT | `gpt-realtime-2.1-mini` | OpenAI Realtime WebSocket, text output. Cheapest, but noticeably weaker at multi-step tasks in our tests. | `OPENAI_API_KEY` |

## How it works

```
mic (16 kHz) ──► model session (Live / Flash / Realtime)
                     ▲  on speech: screen map (Accessibility tree as text)
                     │  function call ──► Actions (AX press / type / keys / scroll)
                     └── new screen ◄─────┘   ghost pointer shows where it acts
```

- **Screen as text.**
  - Every visible control is one line.
  - `read_page` returns the full page text, including the parts scrolled away. That is how it reads docs and emails without scrolling.
- **Tools:** `click`, `type_text`, `drag`, `press_keys`, `scroll`, `scroll_to`, `read_page`, `wait`, `open_url`, `open_app`, `quit_app`, `screenshot`, `make_folder`, `put_files`, `send_files`, `answer`, `ask`, `done`, and `look` when pictures are on.
- **One fresh session per command** keeps the context, and so the cost, small. A short working memory (the last few commands, what was done, where it ended) is carried over for follow-ups.
- **`finish=true`** on an action ends the task without another model turn, so a simple command is a single round trip.

## Privacy

- What leaves your Mac: your voice while listening, and the text map of the front window. Both go to the engine you picked (Google or OpenAI), using your own API key.
- With pictures on, also a cut-out of the front window whenever the model asks to look. It only ever shows the app in front, never other windows or the desktop.
- Screenshots you ask for stay on your Mac. They go only where you send them.
- When you ask for files or folders, the names of the ones that fit go to the engine, never what is in them. When nothing fits, it gets the newest names instead (up to 12 files or 20 folders from Documents, Desktop, Downloads and your home folder), so that it can find «السفر» in a folder called "Travel".
- Nothing else is sent, nothing is stored remotely, and there is no telemetry.
- A small log is kept at `~/Library/Logs/Mousify.log`; at 512 KB it moves to `Mousify.1.log`.
- One line per finished task (what was heard, what the model understood, its steps, how it ended, tokens) goes to `~/Library/Logs/Mousify-tasks.jsonl`, rotated at 2 MB. It stays on this Mac. `MOUSIFY_TASKLOG=0` turns it off.

## Project layout

| Path | What |
|---|---|
| `Sources/main.swift` | app, menu-bar item, the key to talk, test flags |
| `Sources/Agent.swift` | the loop: sessions, function calls, memory, safety gate |
| `Sources/Live.swift` | Gemini Live WebSocket client |
| `Sources/Flash.swift` | Gemini Flash client, engine switch, local voice detection |
| `Sources/GPT.swift` | OpenAI Realtime client |
| `Sources/ScreenMap.swift` | Accessibility tree → text map, page text, page-load wait |
| `Sources/Look.swift` | the small pictures: cut-outs, the icon sheet, reading words on them, and who looks at them for Live |
| `Sources/Capture.swift` | screenshots of a paragraph, a section, an element, the window or the screen |
| `Sources/Files.swift` | folders, moving files, the topic folder, AirDrop and the clipboard |
| `Sources/Actions.swift` | click, type (key codes or paste), lists, sliders, dates, drag, keys, scroll, open app |
| `Sources/Browser.swift` | which browser websites open in |
| `Sources/Mic.swift` | microphone that follows the default input device |
| `Sources/Panel.swift` | the floating widget: capsule, cards, its window |
| `Sources/Stage.swift` | the stages of a command and the mark that shows them |
| `Sources/Settings.swift` | the settings window, first-launch setup |
| `Sources/GhostCursor.swift` | the on-screen pointer |
| `Sources/Safety.swift` | safety modes, risk words (EN/AR/DE), secret-field guard |
| `Sources/Names.swift` | whether what was said («سامر») fits several names on screen ("Samer …"), by sound; standard Arabic or dialect |
| `Sources/Prompt.swift` | system prompt and tool declarations |
| `Sources/Config.swift` | models, keys (environment, Keychain, profile), log |
| `tools/make-icon.swift` | draws `assets/icon-1024.png` |
| `tools/live/` | live browser tests: a small test website and what people ask for on it |
| `build.sh` | local build, signed with your Apple Development identity |
| `release.sh` | Developer ID signing, notarization and DMG for a release |

## Debug and test flags

Run the binary directly: `build/Mousify.app/Contents/MacOS/Mousify …`

- `--text "cmd1 || cmd2"`: run typed commands one after another.
- `--audio file.wav`: use a 16 kHz mono WAV file as the microphone.
- `--panel-text "cmd"`: go through the real panel typing path.
- `--exit`: quit when the task ends.
- `--map` / `--page`: print what the model sees for the front app.
- Environment variables:
  - `MOUSIFY_ENGINE`, `MOUSIFY_MODEL`, `MOUSIFY_FLASH_MODEL`, `MOUSIFY_GPT_MODEL`, `MOUSIFY_EYES_MODEL`: engine and models.
  - `MOUSIFY_SILENCE_MS`: end-of-speech pause, default 850.
  - `MOUSIFY_TARGET=AppName`: the app to act on.
  - `MOUSIFY_LANG=en|ar`: interface language.
  - `MOUSIFY_DEBUG=1`: verbose log.
  - `MOUSIFY_VOCAB=0`: turn off the speech-recognition word list (app names and common verbs) sent to Gemini Live.
  - `MOUSIFY_TASKLOG=0`: don't write the per-task record.
  - `MOUSIFY_BROWSER=Safari`, `MOUSIFY_PICTURES=1|0`: override the two switches.
  - `MOUSIFY_LOG_DIR`, `MOUSIFY_API_BASE`: another place for the logs, another address for Gemini (used by the tests).
  - `MOUSIFY_HOME`: another home folder for screenshots and folders (used by the tests).

### Pictures of the interface

`tools/shots/run.sh [folder]` draws the widget in every state and every settings page, in both languages, light and dark, into PNG files. It needs no key and no permission. Look at them after a change to the interface.

### Live browser tests

`tools/live` has a small website (shop, orders, mail, ads, travel, video, forms, …) and a list of real commands for it, many in Arabic, dialect and standard. The pages report what happened, so a test passes only when the right thing was bought, sent, set or left alone.

```bash
python3 tools/live/risk.py                 # does it ask before what can't be taken back, and only then? 215 names of real buttons and links
python3 tools/live/run.py                  # Mousify drives Safari with a scripted model: tests its eyes and hands, no API key
python3 tools/live/run.py --engine live --spoken mail     # through the Live engine, and said instead of typed
python3 tools/live/run.py --brain live     # the same with the real model of an engine: live, flash or gpt
python3 tools/live/brain.py --chrome --model gemini-3.8-flash shop orders     # only the understanding, in a hidden browser
python3 tools/live/brain.py --chrome --model gemini-3.8-live --voice talk     # the same, with the commands spoken instead of typed
```

`run.py` uses the real screen and pointer, so leave the Mac alone while it runs. GitHub runs it on every pull request. `brain.py` needs Node and `playwright-core`, runs many commands at once, and prints what the round cost (with Gemini Live about 3 cents per command, the scripted model is free).

### Scenario suite

`tools/run-scenarios.sh` runs each typed command in `tools/scenarios.tsv` through the built app and scores how the task ended (answer, ask, done) from the task record, with its steps, its seconds and how many answers of the model it took. Run it before and after a change to the prompt or the agent loop. It acts on the real Mac (risky steps are declined automatically), so set up the screen each scenario's comment names and leave the Mac alone while it runs.

## Releasing

```bash
./release.sh 1.0.0      # → dist/Mousify-1.0.0.dmg, signed and notarized
```

It needs a "Developer ID Application" certificate and a notarytool profile. Set `TEAM_ID` and `NOTARY_PROFILE` to use your own.

## Contributing

Issues and pull requests are welcome. Keep it small: no dependencies, plain `swiftc`. Run a few `--text` commands against a real app before sending a change.

## License

[MIT](LICENSE)
