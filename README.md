<p align="center">
  <img src="brand/elfhub-icon-1024.png" alt="elfhub" width="112">
</p>

<h1 align="center">elfhub</h1>

<p align="center"><b>AI agents that live on your Mac — they see your screen, talk with you, point at what matters, and act when you ask.</b></p>

<p align="center">
  <a href="https://github.com/eshan-chawla/elfhub-mac/releases/latest/download/elfhub.dmg"><img src="https://img.shields.io/badge/Download_for_macOS-000000?style=for-the-badge&logo=apple&logoColor=white" alt="Download elfhub for macOS" height="36"></a>
</p>

<p align="center"><sub>Public beta · macOS 14.2 or later on Apple silicon (M1 or newer) · free and open source (AGPL-3.0) · signed and notarized by Apple · <a href="https://github.com/eshan-chawla/elfhub-mac/releases">all releases</a> · <a href="https://discord.gg/ZGVzhv4ggS">Discord</a></sub></p>

---

Hold **Control + Option**, ask about whatever is on your screen, and let go. Your **Elf** — an AI agent you name and shape — answers out loud, points right at the button you need, circles what matters, writes the steps into a notepad, and, if you let it, does the clicking and typing for you, one checked step at a time.

elfhub is **desktop-first and bring-your-own-key**. There is no elfhub server, account or analytics: you pick the models (your ChatGPT plan, a cloud API with your own key, or models running on your Mac), and everything you say, type and save stays between you, your Mac and the services you chose.

## What elfhub can do

### Talk, and be heard

- **Push-to-talk anywhere.** Hold the shortcut (`Control + Option` by default, or pick your own), speak, let go. Or just type — every question, spoken or typed, lands in the same conversation.
- **Draw while you talk.** With the shortcut held, drag the mouse to circle or underline what you mean. Your blue marks go to the model on the screenshot.
- **Answers you can hear.** Replies stream as text and are spoken sentence by sentence — in the most natural Apple voice on your Mac, a natural voice that runs on your Mac (Kokoro and others), ElevenLabs, or any OpenAI-compatible voice. Optional **live captions** follow the voice word by word.
- **Hands-free, when you want it.** A switch in the menu bar panel lets you talk without holding a key. Speech is detected on your Mac and only your sentences go to your speech service; the status pill shows it the whole time, it turns off after two quiet minutes, and for now it needs headphones.
- **Stop anything, instantly.** Esc stops listening, thinking, talking and acting. During a screen task you can also just say "stop".

### See and show

- **It sees what you see — when it needs to.** Your Elf asks for a look at the display under your mouse when your question is about the screen, and you can draw on the screen to show it something. Nothing is sent otherwise, except while it does a screen task for you and to a model that can't use tools, which gets a screenshot with each question.
- **Points and annotates.** A pointer appears right on the element it means; highlights, circles, arrows, underlines and notes are drawn on screen in the Elf's orange, stroke by stroke as it speaks, on any monitor. Marks stay until the page changes or you press Esc, follow the page as you scroll, and change when you ask ("move the arrow to Cancel").
- **Cards on your screen.** Ask by voice and a checklist, table, chart or picture opens as a card you can drag anywhere, until you close it.
- **Lessons.** A reply that drew is kept on your Mac as a lesson. Ask to see it again and it replays — the same voice over a still of the screen, personal numbers blacked out, nothing sent; ask something similar and your Elf redraws the steps on your screen as it is now, with "Play the original" under its reply. Pin the ones you want to keep for good; the oldest others make room past 200 MB.
- **Writes it down.** Steps, commands and code go into a floating notepad, line by line as it talks — selectable, copyable as text or Markdown, and saved with the reply.

### Act on your Mac — with your say-so

- **Real computer use, step by step.** With action mode on, your Elf clicks, types, scrolls, presses shortcuts, opens apps and websites — taking a fresh look at the screen after every step, reading the window's controls through Accessibility, and waiting for pages, downloads or builds to finish instead of guessing.
- **You choose how much it asks.** *Ask first* (a popup before each new task and each new app), *Auto* (asks only before sending, deleting, buying or anything else that can't be undone), or *Allow all* for when you're watching (never remembered after you quit). Pick 15 to 250 steps per task.
- **Choose how far it goes in each app:** look only, click, or full (the default), in Settings › Privacy and permissions.
- **Web pages, step by step.** In Chrome and other Chromium browsers with elfhub's extension, it reads a numbered outline of the page, clicks with a real pointer click and fills text fields. At a password, one-time code, card, ID or bank field it stops and says "Your turn", then picks up when the page moves on.
- **Talk to it while it works.** Type in the chat or hold push-to-talk ("only the first three", "use Safari instead"): your words narrow or redirect the next step, never skip a check. In Mac apps it can press buttons and fill fields through Accessibility while you keep working elsewhere, and asks before it needs your mouse.
- **Guardrails that don't move.** Only your own words count as permission — never text on the screen. Passwords, secure fields, password managers and private websites (banks, payment pages, patient portals) are always your step. Quit, lock, log out, switching apps and a web page's pay, buy, send or transfer button ask in every mode unless you named that exact action. Before Return in a terminal, a card shows the exact line; a save into a place that holds keys or runs code (`.ssh`, shell startup files, git hooks) shows every changed line first. Touching the mouse or keyboard takes over at once, and every decision is written to a local action log.

### A team of Elfs

- **One conversation per Elf.** Each Elf has a single, continuous stream that picks up where you left off — no list of chats to manage. Switch Elfs from the sidebar; one that finishes work while you're with another shows a badge, and its report waits in its own stream.
- **Each Elf keeps its own memory** of you and of what you've talked about (`user.md`), which you can read, edit and undo any time — no Elf's model sees another's.
- **Add more Elfs** — your own, or the Researcher and Writer starters. Each is a profile with its own stream, voice, model, instructions, skills, schedules, background work and permissions, all in one place.
- **Background tasks you can follow.** Anything that needs the web, several files or many steps goes to a background task while you keep talking — up to three at once. Each has a live page with its plan and findings; "Tell it…" steers it while it works, Continue… picks a finished one up again, and it can ask to borrow the screen — only with your yes.
- **Skills, files and folders.** Elfs keep working notes and files in their own folder, learn skills when you ask (the agentskills.io `SKILL.md` layout, so Hermes-style skills drop right in), and can work in folders you grant them. Every change they make is listed with **Undo**.
- **Commands**, for Elfs you switch them on for (off by default): each line asks on a card with the exact command, folder and time limit, unless it matches a pattern you allowed ("git status"). Anything with shell symbols, the network or a path outside its folder always asks.
- **Web search, only in background tasks:** DuckDuckGo by default, or Brave, Tavily, Exa, Firecrawl, your own SearXNG — or the model's own web search. No Elf uses the web while answering you; each Elf's profile has the switch.
- **Share an Elf** as a `.elf` file: its personality, skills and files — never your keys, folder access, or its web, data, connector or command switches.

### Your files, calendar and connectors

- **Attach files** to a message: up to five images and documents (PDF, Word, RTF, CSV, Markdown, text). Documents are read on your Mac; images are sized for your model with personal numbers blacked out.
- **Calendar, Reminders, Contacts and Messages**, off until you switch them on in Settings › Tools and capabilities. Looking needs no OK; every add, change or delete shows on a card first, exactly as it will be made, with Undo in Settings. Contacts are looked up by name only; Messages are read only, never sent, with one-time codes left out.
- **Connectors (MCP servers)** you add by address or as a command on your Mac, with browser sign-in when a server asks. You see a server's tools before adding it, and every call asks on a card with its exact arguments until you choose Always allow for that tool.
- **One approval card** for every change: Allow, Don't allow or, where offered, Always allow. Always allow never applies after an Elf read a page, a file, a connector's answer or your Mac's data in that session of its conversation, and a background task waiting for you never goes ahead on its own.

### Dictate, kits and schedules

- **Dictate into any app.** Hold the Dictate key and your own words — cleaned up, if you like — are typed into the app that was in front when you started. Never into password fields, secure input, apps you've kept private or a locked screen.
- **Kits.** Saved commands — a script, a web page job or steps on screen — that your Elfs run without asking you each time, except ones that post, send, buy, delete or change an account, which always ask. A kit that isn't elfhub's own runs only after it passes a check, and official kits come from elfhub's registry on GitHub.
- **Browser extension.** elfhub's Chrome extension reads pages for your Elf, runs a kit's page commands only on that kit's own sites, and fills a text field only for a screen step that passed elfhub's checks — never a password, code, card or bank field. elfhub never asks it for a private website, and it never clicks or goes online itself.
- **Schedules.** Reminders, scheduled tasks and watches on a file or page, made only from your own words or by hand, and run only while elfhub is open and your Mac is awake. Each schedule keeps one page that every run updates. A reminder never calls a model, and a scheduled run sees the screen only if you say yes.
- **Morning brief.** Pick weekdays or every day and a time on your main Elf's Scheduled card, and a page fills each morning with your calendar, reminders, open tasks and, if you tick it, messages. It only reads.
- **Providers and keys.** Each key is saved once, in your Keychain, and picked wherever it's needed. Each provider has one row with its keys and what uses them; **Check balance** on the OpenRouter, DeepSeek and ElevenLabs rows asks what's left on your account.

### Chat, history and costs

- **Every conversation saved on your Mac** (one database per Elf), or kept only in memory until you quit. **Search every Elf** from the magnifier at the top of the chat (⌘F) and jump straight to the message.
- **Remembers long conversations**: older turns fold into a short summary in your Elf's profile, which you can read and edit, and your Elf can look up exact earlier turns when you refer back to them. Clear an Elf's history, or part of it, any time.
- **Cards and pages in replies.** Plans, checklists, tables, charts, files and sources show as cards; ask for a small page, like a timer or a chart, and it opens in its own window with no network access.
- **Screenshots in context** (optional): see the screenshot each question sent, with a Before / After switch for your drawing and the Elf's marks.
- **Usage and limits**: tokens and an estimated cost per model and kind of work, kept only on your Mac.
- **Built to stay affordable on long sessions**: prompt caching, a trimmed history, and only the newest screenshots of a long screen run are sent. Set monthly spend limits per provider, and fallback models for when one can't answer.

### From anywhere, in your language

- **Shortcuts:** Ask an Elf, Start a task and Run a schedule now. A Shortcut's text never counts as your own words: it can't approve anything, add a memory or make a schedule.
- **Services › Ask elfhub:** select text in any app and it lands in the composer as a quote, unsent. **`elfhub://` links** open the chat, select an Elf or open a Settings page, and nothing else.
- **English, Español and हिन्दी.** elfhub follows your Mac's language, or pick one for elfhub alone in Settings › General.
- **What's new, when you update:** a short guided walk through each release, with a Try it button for each part.

## Your models, your choice

| Layer | Options |
|-------|---------|
| **Speech-to-text** | Apple on-device recognition (default), on-device models you download (Whisper, Parakeet and more, run with MLX), AssemblyAI, ElevenLabs Scribe, OpenAI's live transcription, or any OpenAI-compatible endpoint (OpenAI, Groq, a local faster-whisper server) |
| **Language model** | **Continue with ChatGPT** (uses your ChatGPT plan, no key — with a fallback model for when the plan's limit is reached) · Anthropic, OpenAI, Google Gemini, OpenRouter, Mistral, xAI, Groq, DeepSeek, Together AI with your key · Ollama, LM Studio or llama.cpp on your Mac · any OpenAI-compatible endpoint |
| **Voice** | Apple voices (default), natural voices that run on your Mac (Kokoro and more), ElevenLabs, any OpenAI-compatible speech endpoint, or off |

A model that can see images looks at your screen, points and acts; a text-only model still talks and chats. The on-device model assistant finds Ollama, downloads recommended models with live progress, and switches to them in a click.

## Privacy

There's no elfhub server, account or analytics. This is everything that leaves your Mac:

- **Your questions** go only to the language model you chose (or the fallback models you listed) — straight from the app, with your key from the Keychain or your ChatGPT sign-in.
- **What an Elf reads for you** goes to that model as part of the question: files you attach (images with personal numbers blacked out), and your calendar, reminders, contacts and messages once you switch them on (personal numbers hidden, one-time codes left out of messages).
- **Your voice** goes to the speech-to-text service you chose, when it's a cloud one (AssemblyAI, ElevenLabs Scribe, OpenAI or another endpoint you set). Apple's recognition and the models you download stay on your Mac. In hands-free mode, speech is detected on your Mac and only your sentences are sent.
- **Replies read aloud** go as text to the voice you chose, when it's a cloud one (ElevenLabs or an OpenAI-compatible voice). Apple's voices and the voices you download stay on your Mac. A reminder you set is read aloud the same way.
- **Dictation** (the Dictate key): your voice goes to the same speech service. With cleanup on, the words it heard go to the model you picked for cleanup (an Ollama model stays on your Mac). With ElevenLabs Scribe, up to 50 characters before the cursor go along with the audio, so names and capitals come out right — never from a password field, an app you've kept private (password managers are by default) or a private website.
- **Screenshots** leave only when your Elf asks to look, when you draw on the screen, or while it does a screen task for you — and only if your model can see images (one that can't use tools gets a screenshot with each question). Password managers and private websites are left out, and card, insurance, health and ID numbers are blacked out first.
- **Background requests to your model**, each of which you can switch off, pause or delete: an ended session of an Elf's conversation, to build that Elf's memory; turns that fall out of view, to that Elf's own model, to keep the summary of earlier conversation; the tasks you scheduled (the Morning brief included), at their times; a watch, on its first check and whenever what it watches has changed; a Shortcut you made, when it runs, only while elfhub is open and under your spend limits; and, while "Learn kit commands as Elfs work" is on (the default; switch it off in Settings › Kits), an Elf's repair of a kit command in the background.
- **Connectors** reach only the servers you add: when you list one to add it or press Refresh, and for each call you allowed on its card or always allowed for that tool. A server that asks you to sign in reaches its sign-in service only when you press Sign in, a sign-in needs renewing, or you sign out or remove it; the sign-in page opens in your browser, and tokens stay in your Keychain and go only to that server. A connector that is a command on your Mac runs only while an Elf uses it, with none of elfhub's keys.
- **Commands** an Elf runs on your yes (or a pattern you allowed) are your own programs and reach what they reach; one that uses the network always asks.
- **Kits:** when you add a kit or press Check now, when an Elf saves a command, and when an Elf first uses a kit that hasn't been checked, the kit's files go to your model to be checked. Once a day, and when you press Update now, Browse, Add or Update, elfhub reads its list of official kits on GitHub and adds or updates them; switch the daily update off in Settings › Kits. Official kits are not signed: a kit is official because it is in the main branch of `eshan-chawla/elfhub-kits`, which only its maintainer can change, and elfhub checks each download against the size and SHA-256 in that repository's index.
- **Web searches and pages** — only in background tasks of Elfs that may use the web (on by default; each Elf's profile has the switch), through the search you chose, and the pages you asked an Elf to watch, at the watch's times (if your Mac was offline, read again 5 minutes later, at most twice). No Elf uses the web while answering you, and Elfs never open a page on your own network.
- **Model downloads** from Hugging Face — when you press Download, or when you leave "Download a natural voice" ticked during setup. No account.
- **Balance checks** — when you press Check balance on a row, OpenRouter, DeepSeek and ElevenLabs are asked what's left on your account, with your key.
- **A daily update check** with GitHub (turn it off in Settings › General).
- **ChatGPT sign-in** goes to OpenAI when you choose Continue with ChatGPT.

Pages made by Elfs and lesson replays send nothing, and the tour's demos use your own model. Keys and sign-ins live in your Keychain. Chats, attachments, memory, files and the action log stay in your Library folder. When something unexpected breaks, elfhub can draft a GitHub issue for you, with keys and personal details taken out — nothing is sent unless you submit it yourself.

## Install

1. [Download `elfhub.dmg`](https://github.com/eshan-chawla/elfhub-mac/releases/latest/download/elfhub.dmg) (always the latest version).
2. Open it and drag **elfhub** into **Applications**.
3. Open elfhub. It's signed and notarized, so macOS only asks you to confirm opening an app from the internet.

Setup takes eight short steps — name your Elf, pick a model, choose how it hears and sounds, set the shortcut and permissions, try the Dictate key, connect your browser if you like, and decide what stays on your Mac — then an optional tour of short live demos.

**Updates:** once a day elfhub checks GitHub Releases and shows what's new with Install, Remind me later and Skip. Updates are signed, so only real elfhub releases install. Your settings, keys and Elfs carry over (0.3.0 starts conversations afresh: earlier chats go to the Trash), and the first time you open a new version a short What's new walk shows what changed.

### Permissions

| Permission | Why |
|---|---|
| **Microphone** | Push-to-talk, and hands-free while you switch it on (not needed if you only type) |
| **Speech Recognition** | Apple's on-device speech-to-text, and saying "stop" during screen actions |
| **Accessibility** | The global shortcut, reading on-screen controls, acting for you, and typing what you dictate |
| **Screen Recording** | Screenshots when your Elf looks or does a screen task (takes effect after a restart; setup has a Quit and reopen button) |
| **Notifications** | Reminders, the results of scheduled tasks, and a background task waiting for your OK (asked when you save your first schedule) |
| **Calendars and Reminders** | Only if you switch them on in Settings › Tools and capabilities, for Elfs to find, add and change events and reminders |
| **Contacts** | Only if you switch it on, to look someone up by name |
| **Full Disk Access** | Only to read Messages, if you switch it on — it covers far more than Messages, so it's your call |

## Build from source

You need an Apple silicon Mac with macOS 14.2+, and Xcode 26+ with its Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`) for the on-device speech engine (MLX).

1. `open elfhub.xcodeproj`
2. Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and set `DEVELOPMENT_TEAM` and `ELFHUB_BUNDLE_IDENTIFIER` (a free Personal Team works).
3. Select the `elfhub` scheme and press **⌘R**.

Build from Xcode rather than `xcodebuild` in a terminal — terminal builds reset macOS privacy permissions (Screen Recording, Accessibility, …). The unit tests (`elfhubTests/`, about 5,100 of them) run with the `elfhub-OnlyUnitTest` scheme. Every pull request runs them in CI.

### How it fits together

A native SwiftUI app with AppKit where it needs it: a chat-first main window (the Elf switcher in the sidebar, each Elf's stream beside it, Settings at the bottom), a menu bar panel for quick access, and a click-through overlay on every screen for the pointer, marks and status pill. One turn pipeline serves voice and chat alike: capture → model (with tools for the Elf's files, screen steps and pointing) → speech, marks and actions → history. Provider-agnostic model clients speak Anthropic, OpenAI-compatible, Gemini and the ChatGPT plan's Responses API.

The full technical map — every file, decision and convention — is in [`AGENTS.md`](AGENTS.md) (also `CLAUDE.md`), written so a coding agent can work on elfhub from day one.

```
elfhub/          Swift source (flat; see `docs/agents/key-files.md`)
elfhubTests/     Unit tests
brand/           App icon artwork (all rights reserved, not AGPL — see brand/LICENSE.md)
evals/           Computer-use evaluation tasks
scripts/         Release, DMG, appcast and icon scripts
release-notes/   Notes for each release
browser-extension/  The Chrome extension (a copy is embedded in the app)
docs/agents/     The full technical reference
Config/          Build settings
LICENSES/        Third-party licences
```

## Feedback and contributing

elfhub is in public beta, so tell us what breaks:

- **[Discord](https://discord.gg/ZGVzhv4ggS)** — the quickest way in for questions and help.
- **[GitHub issues](https://github.com/eshan-chawla/elfhub-mac/issues)** — bug reports and feature requests (or use **Support** at the bottom of the app's sidebar).
- **Security issues** — please report privately, as described in [SECURITY.md](SECURITY.md).

To send a change, read [CONTRIBUTING.md](CONTRIBUTING.md) first.

elfhub is licensed under the [GNU AGPL v3.0](LICENSE) — fork it, hack on it, build your own version. Pull requests are welcome. Parts of the code began in [Clicky](https://github.com/farzaa/clicky) (MIT); see [NOTICE](NOTICE).

The app icon is the exception: the igloo icon, menu bar icon and artwork (`brand/` and the app's icon images) are all rights reserved and not part of the open-source licence. If you ship your own build, give it your own icon — see [brand/LICENSE.md](brand/LICENSE.md).
