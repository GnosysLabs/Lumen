<p align="center">
  <img src="assets/lumen-hero.jpg" alt="Lumen for Mac. Say it. Lumen does it. A voice and screen agent that sees what you see and uses your Mac for you, shown beside the Lumen command window running a task." width="100%">
</p>

<p align="center">
  <a href="https://github.com/GnosysLabs/Lumen/actions/workflows/ci.yml"><img src="https://github.com/GnosysLabs/Lumen/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-8B5CF6" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-111111?logo=apple" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/models-any-C4B5FD" alt="Works with any model">
  <img src="https://img.shields.io/badge/voice-on%20your%20Mac-1FE26A" alt="Voice transcribed on your Mac">
</p>

<h3 align="center">Talk to your Mac. Lumen sees the screen, understands what you mean, and does it.</h3>

<p align="center">
  <a href="#-install">Install</a> ·
  <a href="#-what-it-does">What it does</a> ·
  <a href="#-how-it-works">How it works</a> ·
  <a href="#-what-leaves-your-mac">Privacy</a> ·
  <a href="#-safety">Safety</a> ·
  <a href="#-faq">FAQ</a>
</p>

---

Say *"Lumen, reply to Sam that Thursday works"* or *"rename these screenshots by date"* and watch it happen. Lumen lives in your menu bar as a small point of light. When you ask for something, it reads the screen and the app you are in, plans each step with the model you choose, and uses your mouse and keyboard to do the work. It outlines what it is about to touch, checks that every step actually landed, and stops the moment you press **Esc twice**.

It works with **any model**: OpenAI, Anthropic, Google Gemini, OpenRouter, DeepSeek, your ChatGPT plan, or a model running on your own Mac with Ollama. Your voice can be transcribed **entirely on your Mac**.

## ⚡ Install

<p>
  <a href="https://github.com/GnosysLabs/Lumen/releases/latest/download/Lumen-macOS.dmg"><img src="https://img.shields.io/badge/Download-Lumen%20for%20macOS-8B5CF6?style=for-the-badge&logo=apple&logoColor=white" alt="Download Lumen for macOS"></a>
</p>

Or one line in Terminal. It checks the download's SHA-256 before it installs anything, and needs no `sudo`:

```bash
curl -fsSL https://gnosyslabs.github.io/Lumen/install.sh | sh
```

Needs macOS 14 or later. On-device voice needs Apple silicon. If macOS says it cannot check the app the first time you open it, open **System Settings → Privacy & Security** and click **Open Anyway**. You only need to do this once.

Then Lumen walks you through six short steps: pick a model, see exactly what is sent and to whom, grant three permissions, set up your voice, and try it on a practice app that touches nothing on your Mac.

<table>
  <tr>
    <td width="50%"><img src="assets/lumen-onboarding-welcome.png" alt="Lumen's welcome screen: Lumen's light rising over a violet horizon, with Say what you want done. Lumen sees your screen and does it."></td>
    <td width="50%"><img src="assets/lumen-onboarding-model.png" alt="Onboarding step 1, Pick your model: providers hang on threads of light from Lumen, with the chosen one lit; below, cards for ChatGPT plan, OpenAI key, other providers and fully local."></td>
  </tr>
  <tr>
    <td><img src="assets/lumen-onboarding-voice.png" alt="Onboarding step 4, Talk to it: your voice flows into Lumen as light and the answer comes back written on glass; hold Control and Space to talk, and choose where speech is turned into text."></td>
    <td><img src="assets/lumen-onboarding-drive.png" alt="Onboarding step 5, How it works with you: Lumen outlines the Search button it is about to press, and Esc twice stops it."></td>
  </tr>
</table>

## ✨ What it does

<table>
  <tr>
    <td width="33%" valign="top">
      <h4>🎙️ Talk, or just say "Lumen"</h4>
      Hold <kbd>⌃</kbd> <kbd>Space</kbd> from any app and speak. Or turn on hands-free and start with "Lumen", as in <i>"Lumen, open Safari"</i>. Everything else you say is ignored and never leaves your Mac.
    </td>
    <td width="33%" valign="top">
      <h4>🔒 Voice that stays home</h4>
      Cohere Transcribe 2 Nano runs on your Mac with Apple's MLX. One verified download, then nothing about your voice is sent anywhere. Whisper on your Mac works too.
    </td>
    <td width="33%" valign="top">
      <h4>🧠 Any model</h4>
      One choice in Settings picks the model that plans every step: OpenAI, Anthropic, Gemini, OpenRouter, DeepSeek, your ChatGPT plan through the Codex CLI, or Ollama on your Mac. Keys stay in your Keychain.
    </td>
  </tr>
  <tr>
    <td valign="top">
      <h4>🖱️ Uses your Mac like you do</h4>
      Real clicks and keystrokes in real apps, through each app's own accessibility controls where it can. No browser extension, no special integrations.
    </td>
    <td valign="top">
      <h4>✅ Checks its own work</h4>
      After every action Lumen compares the app before and after: what appeared, what changed, what is gone. A step that already worked is never pressed again, so toggles and likes are not undone.
    </td>
    <td valign="top">
      <h4>✏️ Shows you what it is doing</h4>
      Boxes, arrows, numbered steps and written answers drawn right on your screen. They disappear the moment the page under them changes.
    </td>
  </tr>
  <tr>
    <td valign="top">
      <h4>📏 Follows your rules</h4>
      Write how Lumen should use your computer, one rule per line: <i>"Use Safari for anything on the web. Never close my tabs."</i> It follows them in every task.
    </td>
    <td valign="top">
      <h4>💭 Remembers what helps</h4>
      Your recent tasks and stated preferences are kept on your Mac and sent along as a short summary, so you can say <i>"do that again for Friday"</i>. One switch turns it off.
    </td>
    <td valign="top">
      <h4>🛑 Always yours to stop</h4>
      <kbd>Esc</kbd> <kbd>Esc</kbd> stops everything, in every app, at any moment. Sends, deletes, payments and passwords wait for your yes, and nothing happens if you do not answer.
    </td>
  </tr>
</table>

### It draws on your screen as it works

<p align="center">
  <img src="assets/lumen-drawing.png" alt="Lumen's drawings over an app: a numbered step on the search field, an outlined Search button, a circled result labelled This one, an arrow to Send labelled Send it, and a written answer card listing two steps." width="88%">
</p>

Every outline sits exactly on the control it means: Lumen snaps its boxes to the element the app reports, so they are never a guess in the wrong place. A drawing fades soon after the action it explained, and vanishes at once if the page beneath it changes, so it never hangs over the wrong window.

### One light, many moods

<p align="center">
  <img src="assets/lumen-states.png" alt="Lumen's companion in eight states, each its own colour: Idle white, Listening blue, Hearing green, Thinking magenta, Working violet, Waiting amber, Done teal and Stuck red." width="100%">
</p>

Lumen's companion follows your cursor while it waits, and you can tell at a glance what it is doing: white when idle, blue while listening, green while you talk, magenta while it thinks, violet while it works, amber while it waits for your yes, teal when it is done, and red when it is stuck and says why.

### Your Mac, your rules

<table>
  <tr>
    <td width="50%"><img src="assets/lumen-settings-voice.png" alt="Settings, Voice: microphone, transcription with Cohere Transcribe 2 Nano on this Mac, ready, language detection, hands-free and the Lumen wake word."></td>
    <td width="50%"><img src="assets/lumen-settings-rules.png" alt="Settings, Rules: four rules Lumen always follows, such as Use Safari for anything on the web and Never close my tabs."></td>
  </tr>
</table>

## 🔭 How it works

```mermaid
flowchart LR
    V["🎙️ Your voice<br/>transcribed on your Mac<br/>or by your provider"] --> P
    S["🖥️ Your screen<br/>changed frames only"] --> P
    A["🧩 The app's controls<br/>buttons, fields, values"] --> P
    P["🧠 Your model<br/>plans one command per line"] -->|each line as it is written| G
    G{"🛡️ Safety gate<br/>your rules, risk, your yes"} --> E["🖱️ Your Mac<br/>mouse and keyboard"]
    E -->|what changed| C["✅ Check<br/>did it land?"]
    C --> P
    U(["⎋ Esc Esc"]) -.->|stops everything| E
```

- **It sees.** The screen streams to the model only when it changes, scaled down and time-stamped. For the app you are using, Lumen also reads its controls through Accessibility, so the model can say *press element 7* instead of guessing pixels. Before acting, Lumen checks that element is still there and still the same.
- **It acts as it thinks.** The model writes one command per line, and each line runs the moment it is complete. The first click happens while the model is still writing the second.
- **It checks.** After each action Lumen waits for the app to settle, then tells the model exactly what changed. A step is finished when its effect is there, never when the click was merely sent.
- **It stays in its lane.** Lumen acts on the app in front of you and refuses clicks that would land on another window.

## 🔐 What leaves your Mac

Lumen tells you plainly, before anything is sent: *"Lumen sends your screen, your voice and the text of the app you are using to OpenAI, while it is running."* You agree once, and again whenever you pick a different company. The menu bar always shows where your screen is going.

| What | Whole screen (default) | Private mode (one app) |
|---|---|---|
| Screen | Every window on the display you use | Only the app you pick; everything else is blacked out first |
| App text | The app Lumen is acting in. Never password fields | That app only. Never password fields |
| Voice | Only while you talk, and only if transcription is not on your Mac | Same |
| Memory | A short summary of recent tasks and preferences | Same |

**Keep it all on your Mac:** transcribe with Cohere or Whisper on this Mac, and pick **Fully local** (Ollama) as the model. Then nothing leaves your computer at all. There is no telemetry; logs stay on your Mac.

## 🛡️ Safety

- **Esc twice stops everything.** Always on, in every app, and it cannot be turned off or rebound.
- **Asks before what you cannot undo.** Sending a message or email, deleting, paying and entering passwords wait for your **Now**. The countdown is 10 seconds by default; if you do not answer, Lumen does not do it.
- **Your hand wins.** Touch the mouse or keyboard and Lumen stops, releasing anything it held. Using a head pointer or other assistive device? Set **Pointer tolerance** to Assistive in Settings → Safety.
- **Passwords stay out.** Secure fields are never read, never sent, and never drawn over.
- **Keys stay in your Keychain** and go only to the local brain process Lumen starts. They are never written to files or logs, and provider errors that echo a key back are scrubbed.

## 🧠 Use any model

Pick it in onboarding or **Settings → Models**:

| Choice | What it uses |
|---|---|
| **OpenAI** | Your OpenAI API key |
| **ChatGPT plan** | No API key: the Codex CLI you already signed in with (`codex login`), locked down to one tool that returns commands |
| **Anthropic**, **Gemini**, **DeepSeek** | Your key for that company |
| **OpenRouter** | One key for hundreds of models |
| **Fully local** | Ollama on this Mac. No key, no cloud |
| **Demo** | A scripted model that plans and never clicks, for a look around |

## ⌨️ Shortcuts

| | |
|---|---|
| <kbd>⌃</kbd> <kbd>Space</kbd> (hold) | Talk to Lumen from any app. On a Mac with more than one keyboard layout the default is <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>Space</kbd>, because macOS uses <kbd>⌃</kbd> <kbd>Space</kbd> to switch layouts |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>Space</kbd> | Open the command box to type a request |
| <kbd>Esc</kbd> <kbd>Esc</kbd> | Stop everything |
| <kbd>Return</kbd> / <kbd>Esc</kbd> | Confirm or cancel a step that asks first |

Quick commands such as *"scroll down"*, *"next tab"*, *"zoom in"*, *"press cmd+t"* and *"open Safari"* run instantly, with no model call at all.

## 🛠️ Build from source

You need the Command Line Tools (`xcode-select --install`; Xcode itself is not needed) and Python 3.11 or later, or [uv](https://docs.astral.sh/uv/).

```bash
git clone https://github.com/GnosysLabs/Lumen && cd Lumen
make app-stable               # the brain in .venv, and the app, signed so permissions survive rebuilds
open app/build/Lumen.app
```

`make app` builds the same app with an ad-hoc signature, and `make doctor` explains in plain words anything that is missing. The app starts its own brain, and stops it when you quit.

<details>
<summary><b>Command line, MCP and advanced setup</b></summary>

<br>

The brain also runs on its own, from the `lumen` command in `.venv`.

```bash
lumen doctor                                   # permissions, keys and models, with what to fix
lumen run --dry-run --text "search for Jev in Directory" --provider openai:gpt-6-luna
lumen serve --provider openrouter:anthropic/claude-haiku-5.5   # a brain the app can connect to
lumen replay runs/                             # the timing table of the last run
```

Provider strings: `openai:`, `anthropic:`, `gemini:`, `openrouter:`, `deepseek:`, `ollama:`, `lmstudio:`, `vllm:`, `openai-compatible:` and `chatgpt:`. Keys come from the usual environment variables (`OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, ...) and are never written to disk; see `.env.example`.

**Other agents can drive Lumen** through MCP, with the same safety gate:

```bash
claude mcp add lumen -- lumen mcp
```

The tools let an agent look at the screen, start and follow tasks, send commands and stop everything. Over HTTP (`lumen mcp --http 127.0.0.1:8766`) every request needs the bearer token in `LUMEN_MCP_TOKEN`.

**Tests** run offline, with no network and no real input:

```bash
make test
```

</details>

## 💬 FAQ

**Do I need an API key?** Not to try it: the Demo model needs no key, and a local model through Ollama needs none either. For everyday use, one OpenRouter key covers most models, or use your ChatGPT plan.

**Will it take over my mouse?** Only while it works on something you asked for, and only until you press Esc twice or touch the mouse yourself.

**Does it work in any app?** Yes. It works best in apps that expose their controls to Accessibility, which most Mac apps do; elsewhere it falls back to the screen.

**What about Windows and Linux?** Not yet. Lumen is for macOS 14 or later. [Say hello on the issues page](https://github.com/GnosysLabs/Lumen/issues) if you want to help.

**The app says it cannot find its brain.** Run `make app` in the Lumen folder, then click Retry. `make doctor` explains anything else.

## 🗺️ Roadmap

- Signed and notarized downloads, and built-in updates signed with Lumen's own key
- Windows and Linux

## 🤝 Contributing

Pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) for setup and the rules that keep Lumen safe to run on people's machines, and report vulnerabilities privately as described in [SECURITY.md](SECURITY.md).

## 📄 License

MIT. See [LICENSE](LICENSE).
