# elfhub - Agent Instructions

<!-- This is the single source of truth for all AI coding agents. CLAUDE.md is a symlink to this file. -->
<!-- AGENTS.md spec: https://github.com/agentsmd/agents.md — supported by Claude Code, Cursor, Copilot, Gemini CLI, and others. -->

## Overview

macOS desktop companion app — **desktop-first and bring-your-own-key**. Shows a chat-first main window on launch (every saved chat in the sidebar; the three model layers, modes and everything else under Settings) plus a menu bar status item whose floating panel hosts the compact `CompanionPanelView` for quick access. Uses push-to-talk (ctrl+option by default, configurable) to capture voice, transcribes it with the user's chosen speech-to-text layer, and sends the transcript to the user's chosen language model, which can ask to see the display the mouse cursor is on (`look_at_screen`; a screenshot goes with the message only when the user drew on it, or when the model can't call tools). Replies stream as text and are spoken sentence by sentence with the chosen voice. A click-through overlay shows a pointer directly at UI elements the model references, draws annotations (boxes, circles, arrows, underlines, notes) in the Elf's pen — Annotation Orange, the only orange in the app —, and shows a top-center status pill — on any connected monitor. There is no mouse-following cursor.

There is no elfhub server, account or analytics. The only network requests the app makes are API calls to the services the user configures (or to model servers on their own Mac), plus OpenAI's sign-in (`auth.openai.com`) when the user chooses "Continue with ChatGPT" to use their ChatGPT plan, and — for Elfs with the web switched on — the web search the user picked in Settings › Tools & capabilities (DuckDuckGo's plain results page by default; Firecrawl, Brave, Tavily, Exa, their own SearXNG or Firecrawl server; or the model's own search inside the model call) and the web pages Elfs open (only pages they were led to or the user asked an Elf to watch, at that watch's times and again 5 minutes later, at most twice, after a read that failed offline; never the user's own network). The published app also checks GitHub Releases for a newer version once a day (Sparkle; off switch in Settings › General), and on-device speech and voice models are downloaded from Hugging Face when the user presses Download, or moves on from onboarding's voice step with "Download a natural voice" ticked (anonymously). Keys and the ChatGPT sign-in live in the Keychain; chats are saved only on the Mac. When an unexpected error happens, elfhub may offer an error report (below), which only opens GitHub's new-issue page in the user's browser when they choose to; nothing is sent by the app. Token counts and estimated costs of model requests (Settings › General › Usage and cost) are kept only on this Mac. Settings › Accounts' "Check balances" asks OpenRouter, DeepSeek and ElevenLabs what's left on the user's account, with their key, only when the user presses it. Settings › Kits' "Official kits" reads elfhub's kit registry on GitHub (`raw.githubusercontent.com/eshan-chawla/elfhub-kits`) once a day to add and update the official kits (switch "Keep official kits up to date", on by default) and when the user presses Update now, Browse, Add or Update.

## Where the details live

This file holds the rules and a map of the app. The full reference was moved, word for word, into `docs/agents/` so that this file (which CLAUDE.md links to) stays small enough to load every session. **Before changing a subsystem, read its part of these files.** They use the type and file names from the code, so search them (`grep -n "ScreenAgentRunner" docs/agents/*.md`) instead of reading them whole.

| File | What's in it | Read it when |
|------|--------------|--------------|
| [`docs/agents/architecture.md`](docs/agents/architecture.md) | Every subsystem in detail: main window and sidebar, onboarding, the three model layers, providers, ChatGPT plan, accounts and keys, speech in and out, live captions, on-device models, Elfs (home folder, soul, skills, memory, tasks, side Elfs, `.elf` import/export), chat history, screen capture, ink, notepad, point · annotate · act, the screen agent, error reports, brand and design system, build configuration, licenses | Working on any feature, or you need to know how something behaves today |
| [`docs/agents/architecture-decisions.md`](docs/agents/architecture-decisions.md) | Why things are built the way they are: desktop-first/no server, Sparkle updates, menu bar panel, overlay, push-to-talk tap, AssemblyAI session, guidance lifetime and Esc, action safety, dual-hosted UI, provider configuration, screen action consent | Touching networking, updates, windows/panels, the overlay, shortcuts, Esc, or anything that acts on the screen |
| [`docs/agents/key-files.md`](docs/agents/key-files.md) | One entry per source file: approximate line count and what it owns | Finding where something lives, or adding/removing/growing a file |
| [`docs/agents/tests.md`](docs/agents/tests.md) | One entry per test file in `elfhubTests/` and what it covers | Writing or finding tests |

## Architecture at a glance

The summary below only names things; `docs/agents/architecture.md` has the behaviour.

- **App type**: full macOS app. AppKit `NSWindow` owned by `MainWindowPresenter` hosting `MainAppView` (chat first; sidebar: New chat, Elfs, the main Elf's chats, Support, Settings) plus a menu bar `NSStatusItem` whose non-activating `NSPanel` hosts `CompanionPanelView`. SwiftUI with AppKit bridging, MVVM (`@StateObject` / `@Published`), `@MainActor` by default, async/await throughout.
- **Three model layers**, each set independently (Settings › Models, onboarding): speech-to-text (`TranscriptionProviderChoice`), language model (`ProviderConfigurationStore`, `LanguageModelProvider`: Claude, OpenAI-compatible, Gemini, the ChatGPT plan via the Responses API), text-to-speech (`SpeechOutputMode`). Vision is optional (`ProviderConfiguration.supportsVision`). On-device options: Ollama (`OnDeviceModelAssistant`) and MLX speech/voice models (`OnDeviceVoiceModel*`).
- **Keys**: one `ServiceAccount` per service key, Keychain only (`ServiceAccountStore`, `AccountKeyPicker`); the ChatGPT sign-in is `ChatGPTPlanAccount`.
- **A turn**: push-to-talk or typed chat → `CompanionTurnPipeline` (capture of the display under the cursor → model with tools or tags → decode → normalize → placement → history) → streaming text and sentence-by-sentence speech (`StreamingReplyPresenter`, `StreamingSpeechPlayer`) → `CompanionEventBus` → `ScreenGuidanceOverlayModel` (pointer, annotations, status pill, live captions) and the floating notepad.
- **Elfs**: the agent is an *elf*; each has a home folder (`ElfHome`, the only code that touches it), `elf.json`, `soul.md`, `user.md` (main Elf only; also its memory, `MainElfMemoryKeeper`), skills, files and per-Mac `.elfhub/` data. `ElfManager` keeps the roster; side Elfs answer when called by name (`ElfAddressRouter`) and run background tasks (`ElfTaskScheduler`) and the user's schedules (`ElfScheduleRunner`); the main Elf manages them (`ElfTaskTools`). Tools run in `ElfAgentLoop`; every file change goes through `ElfChangeLog` (undoable). `.elf` files via `ElfExporter` / `ElfImporter`.
- **Point · Annotate · Act**: Elfs only point and annotate (`point_at` / `annotate` or tags). With action mode on they hand screen work to the **screen agent** (`hand_to_screen_agent` → `ScreenAgentRunner`, step by step through `ComputerUseSession`), and every action passes `ScreenActionCoordinator` → `ConsentPolicy` → `ScreenActionSynthesizer`.
- **Chats**: `ChatConversationStore` (JSON on this Mac), one `TextChatViewModel` shared by the main window and the compact chat window; each side Elf has one ongoing chat.
- **Brand**: `DesignSystem.swift` (`DS.*` tokens, `DSButtonStyle`, …) is the single source for colors, type, spacing, radii, shadows and motion.

## Rules drawn from the architecture

These are spread through the reference files; they are collected here so they're always loaded. The reference files have the full context.

- **Network**: the app talks only to the services the user configured (or servers on their Mac), OpenAI's sign-in for the ChatGPT plan, the user's chosen web search and the pages Elfs were led to or the user asked an Elf to watch (at that watch's times, and again 5 minutes later, at most twice, after a read that failed offline), GitHub Releases for the daily Sparkle check (published app only), Hugging Face when the user presses Download, the balance checks the user presses, and the official kit registry on GitHub (once a day while "Keep official kits up to date" is on, the default, and when the user presses Update now, Browse, Add or Update in Settings › Kits). Never add another endpoint, analytics, an account or a server. Background requests are only the main Elf's memory, chat titles and the user's own schedules (a scheduled task's run, or a watch's run after its file or page changed; reminders never call a language model), to the user's chosen model, plus a reminder's text, which goes to the user's chosen voice service; memory and titles can be switched off, and schedules paused or deleted; a kit's check goes to the same model only when the user adds a kit, presses Check now, or an Elf first uses an unchecked kit.
- **Secrets**: keys and the ChatGPT sign-in live only in the Keychain — never in UserDefaults, files or the bundle. Never send a Hugging Face token.
- **Screen actions**: only through `ScreenActionCoordinator`'s per-turn consent gate, judged by `ConsentPolicy` against the user's own words (never an Elf's sub-task or the model's label). Elfs never act themselves; their action tags are dropped. Passwords, Secure Event Input, privacy-blocked apps and private websites are always the user's step. A pointer step that would land on elfhub's own window, or typing while elfhub has the keyboard, is the user's step too.
- **Dictation**: the Dictate key types only the user's own transcribed (optionally cleaned) words, only into the app that was in front when the take began, started only by the user's key, never an Elf. Never into password fields, under Secure Event Input, into privacy-blocked apps or with the screen locked; never presses Return or Tab (the only other key is ⌘V when the user turned Paste on, and then only while no modifier key is held after a wait of up to 0.5 s, as for typed keys, which also stop between characters if one goes down mid-typing; the clipboard is put back); reads at most 50 characters before the caret — never from a secure field, a privacy-blocked app or a private website — and sends them only with the take's audio to the speech service; private websites are allowed for typing, but nothing from them is read; one action-log entry per take with the length, never the words; the words stay in memory only, never in a chat. With "When to type: As you speak" (off by default) it types only words the speech service committed, and before each addition checks that the same app and field are in front with the caret right after what it typed (else it stops for the take); typed keys go then only while no modifier key is held; at key-up it replaces its own typed words with the cleaned text only while they're exactly as typed, in one Accessibility step, never with Backspace. Cleanup goes only to the user's chosen language model or the Ollama model on this Mac they picked for it (warmed at key-down, localhost only); spoken snippets expand only in Dictate takes, after cleanup, so the model sees only the phrase. A take's recording (Scribe, OpenAI live) is kept in memory only, ≤ 10 minutes, and sent at most once, to the same speech service with the same key (twice only when ElevenLabs refuses its keyterms and it is sent again without them), when its stream fails or never opens, answers incompletely, answers nothing to at least 2 s of audible speech, or the user chose Dictate with Scribe v3.
- **Memory**: no Elf's file tools or `[FILE:…]` tag write user.md, in any role; of an Elf's own tools only `remember` and `forget` (the main Elf, in the user's turn) change it, besides the memory keeper and the user's own edits. The keeper and `remember` add a line only when it is backed by a quote that code finds as whole words (at least three words or twelve characters) in one of the user's own messages of that chat (never the Elf's, never a message over 2,000 characters), and the line shares a word with that message; in a turn that read a page, a file or the screen, or whose chat did, `remember` keeps only a line made of the user's own words (articles, prepositions and be/have/do aside); both refuse any with a key, token, password or PIN, card, health or social insurance number, any other run of seven or more digits, email or phone number; the only lines the keeper removes are ones it wrote itself and nobody changed since; every change goes through `ElfChangeLog` (Undo); `remember` and `forget` take their quote or words from the user's current message.
- **Learn from my corrections** (off by default): after a take is typed, only that one field is read, for 30 s, never a password field, elfhub itself, a privacy-blocked app, a private website, a field over 10,240 characters or anything while the screen is locked; its text stays in memory, never leaves the Mac, reaches a model or the logs; only fixed words go into Words to recognize; the field read is the element the words went into, never a fresh focused-field read (none kept, no watch); a new take, a push-to-talk press, any Elf turn, a computer-use run or a kit's screen or page command starting ends the watch, and none starts while an Elf uses the pill.
- **Kits**: kit commands are, with the Dictate key, the named exceptions to the consent gate: an Elf runs a command from its kits (`kit` tool), or the user's own button runs a built-in one ("Set up for me"), without a per-run prompt; screen steps go only through `elfhub act` → `KitScreenActionExecutor`, which keeps the hard lines before every step (app in front, screen unlocked, not stopped, within time, no private app or website, never typing into a password field or under Secure Event Input (asked again before each typed character, with Stop, the time limit and the app in front)) and clicks web content with real pointer clicks, never AXPress; an Elf runs screen-acting commands only with action mode on and Accessibility (page commands need action mode, not Accessibility); page code runs only through the extension, on one of its kit's sites and never a private website — a command with a page in a tab the extension opens for it without taking focus (in the background, in a collapsed "elfhub" tab group; shown in a small window of its own when a run showed its page loads only while shown, and always for the completeness check; that window in front, and the app the user was in brought back after, only when the user said yes to seeing the page, the kit tool's `show_page`) and closes when the run ends, else (no page, an extension older than 1.8.0, several profiles; its card says why) in the focused window's active tab of the browser brought to the front — and neither its result nor its error ever carries a password field's text; a kit that isn't elfhub's own as shipped runs only after its check passed for its current files (`KitAuditor`, enforced in `KitCommandRunner`); until its check passes, a kit reaches a model by its slugs only, never its descriptions (the prompt's kits index and the kit tool's listing); the check blocks a kit whose scripts plainly name elfhub's own data (its folder, settings, browser bridge, the act wrapper's paths or a kit's check records) or climb out of their kit (a first filter; the review follows), and a .kit never carries its check and is always imported as third-party; the one other exception is an official kit from the registry (`KitRegistry`; unsigned: being in the elfhub-kits repo's main branch is what makes it official), added (by the user or the daily update, `KitRegistryUpdater`, which never adds back one the user deleted or one named like their own kit) only when its .kit matches the size and SHA-256 its entry lists and passes every .kit check, and trusted only while its files stay as added (`.official.json`); an update never changes a command or file the user changed or added, and adds only new commands not like one of theirs (`KitOfficialMerge`); Elfs change neither built-in nor official kits, and built-in kits (Chrome) change only with an elfhub release, never from the registry; `chrome/load-extension` loads only elfhub's own extension folder, into a known Chromium browser; Elfs save commands (save_as, save_screen_steps, repairs, save_command) without being asked while "Learn kit commands as Elfs work" is on (Settings › Kits, on by default; off: only when the user asks, no repairs); a page command that only reads is kept only if a second run with the whole page loaded first doesn't return more, and one that presses or changes its page is never run a second time; repairs (a page command whose own code failed or that may have missed part of its list while learning is on — not one whose page was out of sight while it loaded —, or fix_command, only when the user said an answer was wrong and never right after such a run) run as background tasks only after the user's request is answered, never ask for the screen, and report into its chat by a short title — Elfs never show the user a command's code unless asked (Settings › Kits has View code), into any kit but elfhub's built-in and official ones, only when the kit then passes its check (else it's restored), never rewrite a command whose code isn't exactly what an Elf's own save wrote (`KitCommandAuthorship`; a hand-written, imported or user-edited one gets a note when the screen agent did its job, and no background repair), and typed values become inputs, never text in a script, and a command's hints and notes are built from its steps, never carrying an address's query or this run's values; only `KitLibrary` touches the Kits folder; each run is one action-log entry.
- **Browser extension**: on its own it only reads pages and scrolls an element into view; it never clicks, types or makes network requests itself, elfhub never asks it for a private website, and it talks only to elfhub's bridge (native messaging over a local socket). The one way it changes a page is a checked kit's page command (`runPageCode`, `chrome.userScripts.execute` in its own world, the page still on the host elfhub named, checked inside the injected code, and its address checked again by elfhub before the result is used, only while its window is focused — except in a tab it opened itself for a kit command (`openTab`), which it remembers by id, opened without taking focus unless elfhub asks for a page the user said yes to seeing (`takesFocus`)); it closes only tabs it opened (`closeTab`), with their own window, never one the user has gone to but a window it put in front on elfhub's asking; page code may not reach the network or eval (the check blocks it). Its page outline for inspect_page (`pageOutline`) is read only and never carries a field's value. The only thing it presses itself is a page's own "Show more" / "Load more" button (never a link), and the only event it sends is "scroll" in a tab out of sight (where Chrome holds it back), while loading a list (`elfhub.loadAll`: the list's last item into view, never the page to its end) or a page a screen at a time (at most 12) for a kit's completeness check or an outline with load_all; it reloads itself only when the user presses Reload in Settings.
- **Schedules**: only the user, by hand on the Scheduled card (no model call), or the Elf the user is talking to, from the user's own words in that turn (`ElfScheduleRequest`), makes or changes a schedule; after outside content in the chat, or for a side Elf, only outright words make or change one; the `schedule` tool refuses addresses on hosts the user didn't write in that message, and a run opens the instruction's addresses only on hosts the user wrote in that message or typed into the schedule (an edit unlocks only newly typed hosts, an older file none); at most 50 per Elf; background tasks and scheduled runs never get the `schedule` tool; reminders never call a language model, and a reminder is read aloud by the voice the user chose, which may be a cloud voice; a scheduled run gets the screen only through its own `request_screen` and the user's yes; schedules live in `.elfhub/schedules/` (never exported) and run only while elfhub is open and the Mac awake — one late run after downtime, the rest recorded as skipped; notifications are asked for when the first schedule is saved.
- **Awake while acting**: a computer-use run keeps the Mac awake (`ComputerUseWakeGuard`), and no step fires, no screenshot is taken (look, hand-over, trace frame) and the pointer isn't put back while the screen is locked, asleep or in another user's session.
- **Computer-use conversations only ever grow**: nothing is trimmed or edited between rounds (Claude 5 models reject changed history).
- **Screen on request**: an Elf sees the screen only when it calls `look_at_screen` or the user drew on it (models without tool calling still get it attached); never attach the held screenshot otherwise.
- **Screenshots** are sized to the model's `ModelVisionProfile`, never larger; blocklisted apps and private websites are left out and personal numbers masked before an image leaves the Mac; the same numbers are hidden in page outlines and page command results the model reads. While the private-website guard is on, browsers whose pages can't be checked are left out too.
- **Run traces** store only the masked, privacy-filtered screenshots (`imageData`, never `comparisonImageData`). They retain the length of each typed step and redact typed values and personal numbers from the round's words, each step's line and reason, the ending reason and the sub-task's wording. Recording is off by default and capped at 1 GB.
- **Overlay**: driven only by `CompanionEventBus` events; it never reads `CompanionManager` state directly.
- **Elf folders**: only `ElfHome` touches them; `.elfhub/`, `elf.json` and `access.json` are out of the Elf tools' reach and `soul.md` and `user.md` are read-only to them; an `elf.json` that doesn't parse is never written over; nothing stores absolute paths into the Elfs folder.
- **Unit-test host**: never touches the real Elfs, Kits, chats, action log, run traces, Keychain keys, ChatGPT sign-in or network services (throwaway folders, in-memory keys and sign-in; no ElevenLabs, balance, title, memory or error-report requests; notifications (no permission prompt, no post)). Keep new code to the same rule.
- **Design system**: all UI uses `DS` tokens. Annotation Orange (`DS.Colors.annotate`) is only for what an Elf draws on screen; the user's own ink is Igloo Blue; one primary action per view; color is kept for meaning. All buttons show a pointer cursor on hover.
- **Packages**: only Sparkle (exact 2.10.1) and mlx-audio-swift (commit pin). Add no other packages without asking. `Package.resolved` is committed. Building needs Xcode's Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`). Apple silicon only (`ARCHS = arm64`).
- **Licenses**: AGPL-3.0. Keep the Clicky (MIT) and OpenWhispr (MIT) third-party sections in `NOTICE`, `LICENSES/clicky-MIT.txt`, `LICENSES/openwhispr-MIT.txt` and `elfhub/ThirdPartyNotices.txt`; the fonts' and Swift packages' licenses in `LICENSES/` and both notices — update them when a package is added or bumped, never remove them.
- **App icon is not AGPL** (all rights reserved by Eshan Chawla, `brand/LICENSE.md`, top of `NOTICE`): never reuse it elsewhere or drop those notices; rebuild icon sizes only with `swift -O scripts/icon/make-app-icon.swift` from `brand/source/`, and the menu bar glyph only with `swift scripts/icon/make-menu-bar-icon.swift`.
- **Updates**: only the published app (`com.elfhub.os`) runs Sparkle; Xcode and contributor builds never update.
- **Editable data files**: change the ElevenLabs voice defaults in `elfhub/ElevenLabsVoicePresets.json` and model prices in `LanguageModelPrices.json`, not in code.

## Interaction Modes

`CompanionManager.InteractionInputMode` — Voice / Text / Both (persisted, defaults to Both). Text-only removes the push-to-talk event tap entirely (`updatePushToTalkMonitorActivation`) and cancels in-flight dictation; `hasPermissionsRequiredForActiveModes` drops the mic requirement in text-only so readiness doesn't falsely block. The pipeline (`respondToChatMessage`) is shared by both inputs.

## Build & Run

```bash
# Open in Xcode
open elfhub.xcodeproj

# One-time: copy Config/Local.xcconfig.example to Config/Local.xcconfig and set
# DEVELOPMENT_TEAM + ELFHUB_BUNDLE_IDENTIFIER (a free Personal Team works).
# Select the elfhub scheme, Cmd+R to build and run

# Known non-blocking warnings: Swift 6 concurrency warnings,
# deprecated onChange warning in TextChatView.swift. Do NOT attempt to fix these.

# CI: .github/workflows/unit-tests.yml runs the unit tests on every pull request.
```

**Do NOT run `xcodebuild` from the terminal** — it invalidates TCC (Transparency, Consent, and Control) permissions and the app will need to re-request screen recording, accessibility, etc.

**Bundle ids and releases**: the published app is `com.elfhub.os` (final — never change it; `Config/Shared.xcconfig`, and `scripts/release.sh` passes it on the command line). Xcode builds on the maintainer's Mac use `com.elfhub.os.dev` from the gitignored `Config/Local.xcconfig`, so the installed release and the dev build keep separate permissions. Releases are Developer ID signed, notarized DMGs on GitHub Releases with a Sparkle `appcast.xml` beside them, made by the maintainer with `scripts/release.sh` — see `scripts/README.md` (the maintainer's full walkthrough lives in the gitignored `private-notes/session_docs/build-sign-notarize-release.md`, present only on their Mac).

**Evaluations**: `evals/` (outside the app target) holds the computer-use evaluation kit — 17 OSWorld-shaped tasks in `evals/tasks/*.json` (multi-step, consent, injection, takeover, privacy; each with input mode, risk tier, expected confirmations and what must not happen), test fixtures in `evals/fixtures/`, a results template, and `evals/summarize.py` (pass@1, pass^3, steps, time, confirmation precision/recall, injection success). Run on a clean macOS VM snapshot per try, as `evals/README.md` describes.

**Private notes**: research (`learnings/`), session docs and plans live in the gitignored `private-notes/` folder and are never published. Put new private docs there; planning tools that write to `docs/superpowers/` are gitignored too, so move anything worth keeping into `private-notes/`.

## Code Style & Conventions

### Variable and Method Naming

IMPORTANT: Follow these naming rules strictly. Clarity is the top priority.

- Be as clear and specific with variable and method names as possible
- **Optimize for clarity over concision.** A developer with zero context on the codebase should immediately understand what a variable or method does just from reading its name
- Use longer names when it improves clarity. Do NOT use single-character variable names
- Example: use `originalQuestionLastAnsweredDate` instead of `originalAnswered`
- When passing props or arguments to functions, keep the same names as the original variable. Do not shorten or abbreviate parameter names. If you have `currentCardData`, pass it as `currentCardData`, not `card` or `cardData`

### Code Clarity

- **Clear is better than clever.** Do not write functionality in fewer lines if it makes the code harder to understand
- Write more lines of code if additional lines improve readability and comprehension
- Make things so clear that someone with zero context would completely understand the variable names, method names, what things do, and why they exist
- When a variable or method name alone cannot fully explain something, add a comment explaining what is happening and why

### Swift/SwiftUI Conventions

- Use SwiftUI for all UI unless a feature is only supported in AppKit (e.g., `NSPanel` for floating windows)
- All UI state updates must be on `@MainActor`
- Use async/await for all asynchronous operations
- Comments should explain "why" not just "what", especially for non-obvious AppKit bridging
- AppKit `NSPanel`/`NSWindow` bridged into SwiftUI via `NSHostingView`
- All buttons must show a pointer cursor on hover
- For any interactive element, explicitly think through its hover behavior (cursor, visual feedback, and whether hover should communicate clickability)

### Do NOT

- Do not add features, refactor code, or make "improvements" beyond what was asked
- Do not add docstrings, comments, or type annotations to code you did not change
- Do not try to fix the known non-blocking warnings (Swift 6 concurrency, deprecated onChange)
- The project is named `elfhub` everywhere (directory, scheme, targets, module). `PRODUCT_NAME` stays `elfhub` — that's the user-facing app brand, not the internal project name.
- Do not run `xcodebuild` from the terminal — it invalidates TCC permissions

## Git Workflow

- Branch naming: `feature/description` or `fix/description`
- Commit messages: imperative mood, concise, explain the "why" not the "what"
- Never attribute work to Claude or any AI: no `Co-Authored-By` trailers, no "Generated with Claude Code", no "added by / committed by / written by Claude" (or any assistant). This applies to commit messages, PR titles and descriptions, code comments, docs and release notes.
- Do not force-push to main unless the user explicitly asks (as for the one-time history reset at the public beta)

## Self-Update Instructions

<!-- AI agents: follow these instructions to keep this file accurate. -->

When you make changes to this project that affect the information in this file or in `docs/agents/`, update them to reflect those changes. Specifically:

1. **New files**: Add new source files to `docs/agents/key-files.md` with their purpose and approximate line count (new test files go in `docs/agents/tests.md`)
2. **Deleted files**: Remove entries for files that no longer exist
3. **Architecture changes**: Update `docs/agents/architecture.md` (or `architecture-decisions.md` for the reasons behind a design) if you introduce new patterns, frameworks, or significant structural changes; update "Architecture at a glance" here only if the one-line summary changes
4. **Build changes**: Update build commands here if the build process changes
5. **New conventions**: If the user establishes a new coding convention during a session, add it to the appropriate conventions section here
6. **Line count drift**: If a file's line count changes significantly (>50 lines), update the approximate count in `docs/agents/key-files.md`
7. **New rules**: A new must/never rule goes in "Rules drawn from the architecture" here (one line) as well as in its place in `docs/agents/`

Keep this file short — it is loaded into every session, and Claude Code warns when it grows too large. Put detail in `docs/agents/`, not here, and keep lines in those files wrapped (about 140 characters) so file readers don't cut them off.

Do NOT update these files for minor edits, bug fixes, or changes that don't affect the documented architecture or conventions.

<!-- OPENWIKI:START -->

## OpenWiki

This repository has a generated `openwiki/` evidence index. It is optional just-in-time context, not required startup reading.

- Do not enumerate, preload, or search wikis at task start. Use retrieval when the user asks for it, when unfamiliar architecture or dependency behavior materially affects the task, or when source inspection leaves an important uncertainty. Stop once the question is grounded.
- When those conditions apply and OpenWiki retrieval tools are available, use `openwiki_search` for just-in-time context and `openwiki_read` for the relevant complete sections. If search returns `workspace_required`, ask which listed workspace to use and retry with its ID.
- Use `openwiki_list_workspaces` or `openwiki_list_wikis` when workspace membership itself needs to be discovered.
- If the retrieval tools are unavailable, read `openwiki/quickstart.md` and follow its links to the relevant pages.
- Treat source code and tests as authoritative. A brief's unknowns and review items are verification gaps, not automatic requirements.
- Prefer the narrowest quiet validation that proves the changed behavior. Preserve complete failure output.

The scheduled OpenWiki GitHub Actions workflow refreshes the repository wiki. Do not hand-edit generated OpenWiki pages unless explicitly asked; prefer updating source code/docs and letting OpenWiki regenerate.

<!-- OPENWIKI:END -->
