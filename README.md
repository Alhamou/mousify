# Sawt (صوت)

A personal voice agent for macOS. You talk; it reads the screen as text, decides with **Gemini Live**, and acts with the keyboard and the Accessibility API. Your own mouse is never taken over. The model never speaks: answers, questions and approvals appear in a small black panel with large white Arabic text.

## Build and run

```bash
./build.sh              # → build/Sawt.app (signed with your Apple Development identity, so permissions survive rebuilds)
./build.sh --install    # also copies it to ~/Applications
open build/Sawt.app
```

- The API key comes from `GEMINI_API_KEY`, either in the environment or as `export GEMINI_API_KEY="…"` in `~/.zprofile`, which is read directly.
- On first run, grant Sawt two permissions:
  - **Accessibility**: System Settings → Privacy & Security → Accessibility.
  - **Microphone**: asked automatically the first time it listens.

## Using it

- **Talk:** tap the **right ⌥ (Option)** key on its own, or click the 🎙 in the panel. Speak, then pause and it acts.
  - It keeps listening for follow-ups.
  - Tap ⌥ or click 🎙 again to stop listening.
  - It stops by itself after 45 s of silence.
- **Type:** ⌨ in the panel, or in the menu-bar menu. Press Enter to send and Esc to close.
- **Stop a running task:** ■ in the panel, tap right ⌥, or just say "وقف".
- **Microphone:** always the system default input. When you put AirPods in, it switches to them, and back again when they disconnect.
- **The panel:** drag it anywhere. To return it to its original spot, use the menu-bar menu → "رجّع الشريط لمكانه".
- **Safety mode:** set it from the shield in the panel or from the menu-bar menu.

| Mode | Asks you before |
|---|---|
| حذر (careful) | anything a bit sensitive: save, submit, sign in, close/quit, Enter in forms, plus everything below |
| متوسط (balanced, default) | delete, move, cut, send/post/share, install, sign out, plus everything below |
| كامل محمي (full + guard) | only destructive or money actions: delete, trash, erase, pay, buy, transfer |
| كامل (full) | never |

Regardless of mode, Sawt never types into password, card or one-time-code fields. It asks you to type those yourself. Text on screen, in pages or in emails is treated as data, never as commands.

## Engines

Pick one from the panel's shield menu or the menu-bar menu (section "المحرك"). The choice is saved; `SAWT_ENGINE=live|flash|gpt` overrides it.

| Engine | Model | How | Key |
|---|---|---|---|
| Fast (default) | `gemini-3.8-live` | Live WebSocket, server voice detection, no thinking | `GEMINI_API_KEY` |
| Smart | `gemini-3.8-flash` (`SAWT_FLASH_MODEL`, thinking `SAWT_FLASH_THINKING`=low) | generateContent; voice detected on the Mac, audio sent as WAV | `GEMINI_API_KEY` |
| GPT | `gpt-realtime-2.1-mini` (`SAWT_GPT_MODEL`) | OpenAI Realtime WebSocket, text output, 24 kHz input | `OPENAI_API_KEY` |

Keys are read from the environment or `~/.zprofile`. `Sources/Live.swift` is untouched by the other engines; the git tag `live-only` is the version from before they were added.

## How it works

```
mic (16 kHz PCM, default device) ──► Gemini Live (gemini-3.8-live, no thinking)
                                          ▲  speech start → screen map (Accessibility tree as text)
                                          │  function call ─► Actions (AXPress / paste / keys / AX scroll)
                                          └── new screen ◄──┘   ghost cursor shows where it acts
```

- **Screen as text.**
  - Every visible control becomes one line: `id role "label" @x,y`.
  - A browser page costs about 1–1.5k tokens. A native app costs 200–700 tokens.
  - `read_page` returns the full page text, including the parts scrolled away. That is how it reads documentation or emails without scrolling.
- **Actions without your mouse.**
  - Buttons and links use Accessibility "press".
  - Typing uses paste, and your clipboard is put back right after.
  - Scrolling uses the Accessibility scroll bar (Safari and native apps) or PageDown (Chrome). `scroll_to` jumps straight to a sentence.
  - Only a rare double-click (for example, opening a file in Finder) uses a real click. The pointer returns to where it was in the same instant.
- **One fresh Live session per command.** This keeps the context, and so the cost, small. The last three commands are carried over, so follow-ups like "افتحه" work.
- **`finish=true` on an action.** When one action completes the request, the model marks it and isn't called again, so a simple command is a single model turn.

## Files

| File | What |
|---|---|
| `Sources/main.swift` | app, menu-bar item, right-⌥ hotkey, test flags |
| `Sources/Agent.swift` | the loop: session lifecycle, function calls, safety gate |
| `Sources/Live.swift` | Gemini Live WebSocket client |
| `Sources/ScreenMap.swift` | Accessibility → text map, page text, find text, page-load wait |
| `Sources/Actions.swift` | click / paste-type / keys / scroll / open app |
| `Sources/Mic.swift` | microphone that follows the default input device |
| `Sources/Panel.swift` | the floating panel (SwiftUI) |
| `Sources/GhostCursor.swift` | Sawt's own pointer: rounded black triangle, white rim, light trail |
| `Sources/Safety.swift` | 4 modes, risk words (EN/AR), secret-field guard |
| `Sources/Prompt.swift` | system prompt and tool declarations |
| `Sources/Config.swift` | model, key lookup, log (`~/Library/Logs/Sawt.log`) |

## Debug and test flags

Run the binary directly: `build/Sawt.app/Contents/MacOS/Sawt …`

- `--text "cmd1 || cmd2"`: run typed commands one after another.
- `--audio file.wav`: feed a 16 kHz mono WAV as the microphone.
- `--exit`: quit when the task ends.
- `--map` / `--page`: print what the model sees for the front app.
- Environment variables:
  - `SAWT_MODEL`: the Live model to use.
  - `SAWT_SILENCE_MS`: end-of-speech pause, default 700.
  - `SAWT_TARGET=AppName`: the app to act on.
  - `SAWT_DEBUG=1`: log mic levels.
