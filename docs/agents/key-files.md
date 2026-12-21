# elfhub key files

<!-- Moved verbatim out of AGENTS.md (which CLAUDE.md links to) to keep the always-loaded instructions small. Long lines are only
     re-wrapped. Keep this file current: see "Self-Update Instructions" in AGENTS.md. -->

One entry per source file: **file** (approximate line count) — purpose. The unit tests are listed in [tests.md](tests.md).

- **`elfhubApp.swift`** (~235 lines) — The app, started by `ElfhubEntryPoint`; `application(_:open:)` hands double-clicked `.elf` files
  (type `com.elfhub.elf`, declared in Info.plist) to `CompanionManager.requestElfImport`, `.kit` files (type `com.elfhub.kit`) to
  `CompanionManager.requestKitImport` and `elfhub://` links to `CompanionManager.openElfhubLink`; at launch it sets the Services
  provider (`AskElfhubServiceProvider` → `CompanionManager.askElfhubAboutSelectedText`). `MainWindowPresenter` owns the AppKit main window hosting `MainAppView`
  (shown at launch and on Dock clicks; closing hides it); the only SwiftUI scene is an empty `Settings`, which carries the app menu's
  About elfhub (`AboutWindowPresenter.show()`, replacing the system's About panel), Settings… (⌘,, `OpenSettingsMenuItem`: opens the
  main window on Settings › Models, or just the window during onboarding) and Check for updates… (`CheckForUpdatesMenuItem`, published
  app only); `@NSApplicationDelegateAdaptor` with `CompanionAppDelegate` creates
  `MenuBarPanelManager` and starts `CompanionManager`. `MainWindowPresenter` brings the main window forward from AppKit.
  `LaunchAtLoginSetting` handles opt-in launch at login (`SMAppService`).
- **`ElfhubLinkRouter.swift`** (~180 lines) — `elfhub://` links: `ElfhubLinkDestination` (current chat; new chat and a chat, still read but
  only bringing the window forward; an Elf; a Settings page; identifiers only, never text), the strict parser (`destination(for:)`: fixed
  grammar, no query, fragment, user, port or
  percent escape, one path part, ≤ 512 characters), `linkURL(for:)` (writes a destination's link), `settingsPageSlug(for:)` and `opening(for:…)` → `ElfhubLinkOpening` (bring the
  window forward, show a section, select an Elf when switching is allowed). It never sends, runs or changes anything.
- **`AskElfhubService.swift`** (~150 lines) — Services › Ask elfhub: `ServicesQuote` (the composer text a selection becomes, `> ` lines
  cut at 8,000 quoted characters per composer with a quoted note, a huge selection cut before it's read; `messageCarriesServicesQuote`,
  judged on the text; `usersOwnWords(in:)`, a message without its quoted lines) and `AskElfhubServiceProvider` (the
  `askElfhub` NSServices message: reads the pasteboard's text and hands it on, never writes back).
- **`ElfhubAppIntents.swift`** (~145 lines) — the Shortcuts actions: `AskAnElfIntent`, `StartAnElfTaskIntent`,
  `RunElfScheduleNowIntent`, and the pickers `ShortcutElfEntity` / `ShortcutScheduleEntity` with their queries. Each only hands its
  values to `CompanionManager.shortcutActions`. No "Start dictation" (App Intents can't tell a hand run from an automation).
- **`ElfhubShortcutActions.swift`** (~385 lines) — what the Shortcuts actions do: `ElfhubLaunchTime` (elfhub's own launch time, noted
  in `ElfhubEntryPoint`), `ShortcutReadiness` (open elfhub first: not started, or within 10 s of launch; finish setup first) and
  `ElfhubShortcutActions` (`askElf`, `startTask`, `runScheduleNow`; background tasks marked `.sharedText` and `instructionCameFromAShortcut`,
  refused at a spend limit with the turn's words or past five at once; paused schedules refused; the answer or where it will appear).
- **`CompanionManager.swift`** (~4,600 lines) — Central state machine and router. Owns dictation, the push-to-talk shortcut setting, overlay
  mounting, the event bus, the model store, chat store + shared `TextChatViewModel`, `OnDeviceModelAssistant`, `GuidedTutorialController`,
  speech output (`StreamingSpeechPlayer`), the speech-recognition choice, and onboarding completion; delegates each turn to
  `CompanionTurnPipeline`; sets up a background task's screen work (`screenAccessForBackgroundTask`: the worker hands it to the screen
  agent, the run begins on its first hand-over). Spend limits: the gate's notices and limit changes (`bindSpendLimitNotices`), a stopped
  turn's banner and pill line (`elfIdentifierAnsweringOnItsOwnModel`: a side Elf's own model, read from the stop's
  `stoppedConfigurationIdentifier`), taking a stop down when a turn is let through, the banner's buttons (`openSettingsPage(for:)`,
  `requestedSpendLimitScopeToEdit`, `requestedElfSettings`). The model switch banner's button (`openPage(for:)`). Hands-free
  (`handsFreeSession`, `setHandsFreeModeOn`, the `HandsFreeUtteranceSink` extension: a sentence through push-to-talk's take, the held
  screenshot from its end, never answering a card; pauses for push-to-talk, Dictate and runs; ends in text-only, at a turn's spend-limit
  stop and when the overlay unmounts). What's new (`whatsNewPresenter`, `offerPendingWhatsNewAtQuietMoment`, `reopenWhatsNew`,
  `previewWhatsNew(release:)`, `performWhatsNewAction`; onboarding's end marks the release seen; `isReplyOrPushToTalkRunning` and
  `isScreenWorkRunning`, read by its quiet moment and by `appRelaunchAvailability`). Relaunch for a new app language
  (`appRelaunchAvailability`: also hands-free and running background tasks; `relaunchForNewAppLanguage`, checked again on press).
- **`MenuBarPanelManager.swift`** (~300 lines) — NSStatusItem + custom NSPanel lifecycle. Creates the menu bar icon (igloo template image
  from the `MenuBarIcon` asset), hosts `CompanionPanelView` via `NSHostingView`, manages the floating panel (show/hide/position), installs
  click-outside-to-dismiss monitor. Follows `handsFreeModeChanged` on the bus: `MenuBarStatusItemAppearance` (pure: tooltip, VoiceOver
  label, dot) and `MenuBarHandsFreeDotView` (the orange listening dot drawn on the glyph while hands-free is on).
- **`AboutWindow.swift`** (~200 lines) — The app's own About window: `AboutWindowPresenter` (one titled, closable, fixed-size AppKit window
  titled "About elfhub", 360 pt wide and as tall as its content, centred, kept and reused; opened from the app menu, never counted as the
  main window), `AboutView` (the logo, `versionLine(shortVersion:buildNumber:)` read from the bundle, one line on what elfhub is, the
  licence; no buttons; Option-clicking the version line is Developer mode's hidden switch, a small confirmation popover) and `BrandLockup` (the `BrandMark` tile at `tileSize`, a gap of a quarter of it, `BrandWordmark` set at half of it;
  one VoiceOver element, "elfhub").
- **`MainWindowChrome.swift`** (~60 lines) — The main window's title bar as content: `MainWindowChrome` (band height, room for the window
  buttons) and `WindowDragArea` (drag to move, double-click per System Settings).
- **`MainAppView.swift`** (~1,080 lines) — Chat-first main-window shell: `MainAppSection` (chat, tutorial, settings(category),
  developer) and `MainAppNavigation` (Back from Settings returns to the chat or tutorial; `settingsBackTitle`), the sidebar (the
  `ElfSwitcher`, a spacer and the Tour row, or Settings categories) with `SidebarFooterButtons` (What's new, Support → `SupportSheet`,
  Developer, Settings; when the Continue What's new and Developer rows show: `SidebarFooterRowVisibility`), `MainAppPage` (the shared
  fixed reading column) and the card modifier; opens the `ElfProfileSheet` on `requestedElfProfile`. The chat opens on the remembered
  selected Elf (never forced back to the main Elf). Shows
  `WhatsNewPresenter.presentation` as the `WhatsNewSheet`, and offers a waiting What's new when it appears, when the main window becomes
  key and once setup is complete (`offerPendingWhatsNewAtQuietMoment`, with whether another of its sheets is open); Support's "What's new
  in …" opens it after Support closes; its other sheets wait until What's new has gone (`bindingWaitingForWhatsNew`). The footer's
  "Continue What's new · n of m" (above Support, while `savedWalk` is set; context menu "Done with What's new"); the hammer "Developer"
  row when Developer mode is available, its pages' sidebar (`MainAppSection.developer`), and the "Developer preview · Leave" bar.
- **`MainAppOnboardingViews.swift`** (~950 lines) — Eight-step onboarding (welcome, shown by `MainAppView` as `WelcomeScreenView` → your
  Elf → model → voice → shortcut and permissions → dictate (the Dictate key and a box to try it in) → browser (the extension's Install
  list) → your data with the "Take the tour" checkbox), `NameYourElfCard`, the revoked-permissions checklist.
- **`GuidedTutorialPane.swift`** (~415 lines) — The tour's page in the main window: the four demos' list (done, skipped, or not set up
  with its reason, a "Set up" link and "Try it now" once it is), the introduction card (tokens, spend limits, Leave tour; "Finish or stop
  the reply first" when its chat can't open), the current demo's card (the example phrase, shown only; the dictation field with an
  example sentence and its caption; a spend-limit stop with Skip; a failed task with Try again; Skip, Next — secondary under a chat demo,
  whose Send is the one primary — Leave tour), the finished card, Esc's hidden shortcut (off unless `GuidedTourEscapeFacts.leavesTheTour`),
  and the real `TextChatView` under the card for the chat demos; the natural voice's download status.
- **`MainElfMemory.swift`** (~665 lines) — An Elf's memory: `MainElfMemorySettings` (on by default), `MainElfMemoryState` (per Mac, in
  the Elf's own .elfhub/), `MainElfMemoryChat` (a session; every message from its first turn that read outside content on is never a
  quote), `MainElfMemoryPlanner` (pure: which ended sessions to fold, the transcript in windows of 16,000 characters, at most 8 — a
  longer session is never sent or folded —, the request that asks for quoted additions, how a failure is sorted and how long it waits)
  and `MainElfMemoryKeeper` (one per Elf, `elfIdentifier`: the timer, the checks, every window of a session before it counts as
  folded, the backoff and the change-log write into that Elf's own user.md).
- **`ElfMemoryKeepers.swift`** (~80 lines) — A memory keeper for every Elf but the main one (whose keeper is CompanionManager's), kept in
  step with the roster and started outside the test host; `ElfMemorySessionReader` reads an Elf's newest 60 sessions for its keeper,
  each whole (`ElfStreamStore.wholeSession`, at most 400 messages) or left out.
- **`MainElfMemoryChanges.swift`** (~590 lines) — What the memory keeper may change in user.md, checked in code:
  `MainElfMemorySection`, `MainElfMemoryProposal` (the model's quoted additions and removals, read leniently from its JSON) and
  `MainElfMemoryChangeValidator` (a quote must be in the user's own messages, never the Elf's replies; a fact is one line under 300
  characters, not already in user.md, and holds no key, token, password/PIN with its value, card/health or other long number, email or
  phone number), `MainElfMemoryLineRecord` and
  `MainElfMemoryEditor` (writes additions with
  their source comment, removes only lines the keeper wrote and nobody changed, the 40-line cap and the character limit; its
  `MainElfMemoryEditOutcome` tells a change from nothing to note and from no room).
- **`MainElfMemoryTools.swift`** (~260 lines) — Every Elf's `remember` and `forget` tools (group memory, the Elf answering in the
  user's turn only, on its own user.md): `MainElfMemoryRequest` (whole-word remember and forget wording), `MainElfMemoryForgetting` (which list lines `about` matches,
  at most 5) and the two tools, which write user.md through `ElfChangeLog` using the validator and editor above.
- **`ErrorReporting.swift`** (~478 lines) — Error reports, pure: `ErrorReportSettings`, `ErrorReportEligibility` (which errors are offered,
  once-per-launch signature), `ErrorReportRedactor` (keys, tokens, secret fields, emails, names, home folders, addresses, phone and personal
  numbers, blobs; the Keychain's secrets by value), `ErrorReportStackTrace` + `SwiftSymbolDemangler`, `ErrorReportContext`,
  `ErrorReportComposer` (title from an API's message, body sections, the new-issue link shortened to fit).
- **`ErrorReportPanel.swift`** (~330 lines) — `ErrorReportPresenter` (decides, gathers the stack, log, Keychain secrets and personal names
  off the main thread, shows the window, opens the link, copies a too-long report), `ErrorReportLogReader` (`OSLogStore`),
  `ErrorReportPersonalStrings`, and `ErrorReportView` (title and issue editors, privacy note, Copy / Not now Esc / Open on GitHub ↩,
  ⌘Return while editing).
- **`SupportViews.swift`** (~420 lines) — Support: `SupportRequestKind` (bug report / feature request / question: issue title prefix, label,
  template, email subject), `SupportLinks` (Discord invite — shown first, Recommended —, GitHub new issue per kind, the developers' email,
  website report form — `published`; a missing link hides its row), `SupportDiagnostics` (app and macOS versions only, put into the issue or
  email template) and `SupportSheet` (with "What's new in …" beside the version line, `SupportWhatsNewLink`). Every option opens in the
  user's browser or mail app; elfhub sends nothing.
- **`AppLanguagePreference.swift`** (~255 lines) — The app's own language choice, pure: `AppLanguageChoice` (`.system` or a localization
  code), `AppLanguageCatalog` (choices from the bundle's localizations without Base — a language added later appears with no code change —,
  System first, then English, then the rest by code; each named in its own language, first letter capitalized; `matchingLocalizationCode`
  ("es-MX" → "es"); `effectiveLocalizationCode` (System: macOS's own `Bundle.preferredLocalizations`, so "hi-Latn" isn't "hi"; English
  with no languages); `needsRelaunch` against the
  localization this launch runs in; `languageNameAfterRelaunch`) and `AppLanguagePreferenceStore` (the app domain's `AppleLanguages`, the
  key System Settings › Language & Region › Applications writes: `[code]`, System removes it; read from the app's own persistent domain,
  never through to the Mac's global one; a non-list or empty value is System; `systemPreferredLanguages()` reads the global domain's order,
  else the any-application value, never `Locale.preferredLanguages`) and `MacLanguage` (`speechLocale`: with System chosen, the
  localization elfhub runs in plus the Mac's region, as before the picker; with a language picked, the Mac's own first language with its
  region; Apple speech-to-text's fallback, the default system voice and the Mac language named in Settings follow it).
- **`AppLanguageSettingsRow.swift`** (~170 lines) — Settings › General's Language row (first in General), also inline on What's new's
  language page: a menu (System shown as "Same as this Mac (…)", each language in its own name); once the choice differs from this launch,
  "elfhub will use … after it relaunches" with Relaunch now (`AppLanguageRelaunchLine`, rechecked once a second: disabled with the reason
  under it while `CompanionManager.appRelaunchAvailability` holds it back, its pointer only when enabled; why a relaunch failed). The saved
  choice and the Mac's languages are read on appear and when defaults change, so Settings' row and What's new's agree. Its ⓘ names the
  English words elfhub listens for as arguments.
- **`AppRelauncher.swift`** (~185 lines) — `AppRelaunchBlockingReason` (screen work, a reply or push-to-talk, hands-free, a Dictate take,
  a model download, a background task, the tour; each with its shown reason), `AppRelaunchAvailability` (pure; the first reason, or none;
  What's new's quiet moment reads the same facts) and `AppRelauncher` (only on the user's press: `relaunchMethod` — Sparkle's waiting
  update opens Sparkle's own window (Install and Relaunch), else starts `/bin/sh` that waits up to 30 s for this process to end — its id and the bundle path
  as arguments, never in the script, `relaunchCommand` — then `/usr/bin/open`s the bundle, once more after 0.5 s if that fails, and
  quits; when the helper can't start elfhub stays open with `helperCouldNotStartMessage`; two copies never run at once).
- **`WhatsNew.swift`** (~815 lines) — What's new's model and rules, pure: `AppVersion` (dotted numbers, trailing zeros ignored, anything
  else none; 0.0.0 is an Xcode build), `WhatsNewSetupStep` (`.appLanguage`, `.reloadBrowserExtension`), `WhatsNewAction` (try in chat,
  open Settings, open an `ElfhubLinkDestination`, start the tour, an inline setup), `WhatsNewPage`, `WhatsNewRelease`,
  `WhatsNewPresentationPolicy` (`releasesToShow`: none before onboarding, else the releases newer than the last seen and not newer than the
  app, an upgrader without a record coming from 0.2.0, newest first, ≤ 10 pages; `effectiveCurrentVersion`: an Xcode build counts as the
  newest catalog release; `releaseToReopen`), `WhatsNewRecordKeeping` (the unit-test host's throwaway suite; `recordsAreWritable`: never
  for a 0.0.0 build with the published bundle id) and `WhatsNewSeenStore` (`whatsNewLastSeenVersion`, only moves forward); for showing
  it, `WhatsNewPresentation` (one showing: releases newest first, its pages, its reason — after an update, reopened, or a developer
  preview, which `marksSeenWhenClosed` never), `WhatsNewQuietMomentFacts` (setup complete, no tour, reply, push-to-talk, hands-free,
  screen work or other sheet; built from `AppRelaunchAvailability`), `WhatsNewActionHost` (where a page's button leads, as closures) and
  `WhatsNewWalkProgress` / `WhatsNewProgressStore` (`whatsNewWalkProgress`: a walk left part way — its releases, the page to open at, how
  it began (a reopened walk is kept though its release was seen), and whether it opens again by itself after elfhub's own relaunch,
  cleared when that relaunch failed) and `WhatsNewPresenter` (owned by `CompanionManager.whatsNewPresenter`:
  the releases found unseen at launch, shown once at a quiet moment, less any seen since; a saved walk (`savedWalk`, the sidebar's
  "Continue What's new") replaces them unless a newer release came out; `reopen`, `preview` (from any page) close an open sheet first;
  `close` (Skip, Done, Esc) ends the walk and records its newest version seen unless it was a preview; a page's button (`perform`, routed
  through the host, only the window forward before onboarding is done, links by `linkURL(for:)`) pauses it at the next page — on the
  last page it ends it; `setAsideForAnotherSheet` and `closeBecauseTheSheetWentAway` (only for the sheet on screen) pause it on its page;
  `resumeSavedWalk`, `finishSavedWalk`, `saveWalkBeforeRelaunch`; `noteOnboardingCompleted` forgets it all; previews write nothing).
- **`WhatsNewSheet.swift`** (~270 lines) — The What's new sheet: a page at a time (symbol, title, words, its setup inline, its buttons,
  secondary), page dots, Skip, Back, and Next or Done (the one primary); pages swap in place, the title is a header and VoiceOver hears it on
  each page; Esc (a hidden Cancel) closes on every page. `WhatsNewSetupStepView` (the app language: `WhatsNewAppLanguageStepView`, the
  Language row itself, `AppLanguageSettingsRow`, inline; the extension: `BrowserExtensionReloadRow`) and each action's button words.
  `CompanionManager.performWhatsNewAction` hands the button to `WhatsNewPresenter.perform` (Try it fills the composer, unsent; a Settings
  page; an `elfhub://` destination through `openElfhubLink`; the tour); MainAppView's other sheets wait until it has gone; `reopenWhatsNew` (Settings › General › Updates, Support) and `previewWhatsNew(release:)` (Developer mode) open it.
- **`WhatsNewCatalog.swift`** (~135 lines) — The pages of every release (`releases`, one entry each, newest last) and
  `releasesWithoutPages` (patch releases); `firstVersionWithWhatsNew` (0.3.0). 0.3.0's nine pages, drawn from release-notes/v0.3.0.md.
- **`ElfPagesViews.swift`** (~350 lines) — Parts of an Elf's profile that aren't editor cards: `ElfPageHeader`, `ElfFilesSection` +
  `ElfFilePreviewSheet` (everything in an Elf's folder by folder, newest first, files the Elf changed marked, read-only preview, Show in
  Finder), `UserNotesLine` and `UserNotesSections` (user.md split into its memory sections for display).
- **`ElfProfileSheet.swift`** (~680 lines) — An Elf's profile, from the switcher's gear, an imported Elf, a notification about its
  background work or "switch model": `ElfProfileSection` in order (About, Model and voice, Memory, Files, Skills, Schedules, Background
  work — every task control: Stop, Tell it…, answer, page, details, Continue…, Delete… —, Permissions, Changes, then History,
  export and delete), `ElfProfileRequest` (which section to scroll to), `ElfMemorySection` (the Elf's own memory keeper status and
  Update memory now, the user.md editor through `ElfHome`, the "From earlier conversations" summary editor saved with
  `saveUserEditedSummary`; `hoverText` for keeper-written lines), Clear history… (`ElfHistoryClearChoice`: all, or older than a day, a
  week or a month; asks first; `ElfHistoryClearing` refuses while a turn runs and says why), Export (`.elf`, never its history) and
  Delete Elf (side Elfs only).
- **`ElfSwitcherViews.swift`** (~340 lines) — `ElfSwitcher` (`.sidebar` in the main window, `.compact` in the menu bar panel and the
  compact chat window): the selected Elf's avatar and name, a dot when another Elf has something waiting, a gear for its profile, and a
  popover listing every Elf (`ElfSwitcherEntry.entries`: main first, the selected one ticked, a count badge from
  `ElfAttention.counts(forElf:)` that never names what waits); while a turn or screen work runs a switch is refused and the reason shown
  (rows dimmed with it as a tooltip); then New Elf…, Import .elf… and the starter Elfs.
- **`ElfNameSuggestions.swift`** (~45 lines) — The names onboarding suggests for the main Elf (each passes `ElfNameRules`, isn't an everyday
  word, routes without a pause), the first suggestion skipping names in use, and "Suggest another".
- **`OnboardingNaturalVoice.swift`** (~60 lines) — The natural voice onboarding offers (Kokoro 82M, its featured voices), when to offer it,
  and when a finished download becomes the voice.
- **`OnboardingComponents.swift`** (~150 lines) — `BrandWordmark`, `OnboardingStepHeading`, `ElfAvatarColorPicker`,
  `NaturalVoiceDownloadStatusRow`.
- **`WelcomeScreenView.swift`** (~210 lines) — The whole-window blue welcome before setup begins (`WelcomeScreenView`: the igloo, the
  Mac line, the AI-agent sentence, "Set up your Elf", three facts) and its one arrival (`WelcomeArrival`: each part's rise, fade and beat,
  standing still under Reduce Motion; `WelcomeArrivalRecord`: it plays once per launch).
- **`ElfNamingPrompt.swift`** (~40 lines) — When to offer the one-time "Name your elf" card (`ElfNamingPrompt`) and the voice preview
  sentence in the elf's name (`ElfVoicePreview`).
- **`ModelsSettingsView.swift`** (~120 lines) — `ModelsSettingsTab` (Language model · Speech-to-text · Voice, with `initialTab`: the first
  layer that needs setup) and `ModelsSettingsContent`, the Models page: a segmented picker above one `ModelLayerCard`, set once on appear.
- **`MainAppSettingsViews.swift`** (~1340 lines) — `SettingsCategory` (eight pages, in order: General — startup, sounds, error reports,
  updates, with the tour and setup (Take the tour, or Resume the tour and Start over; Redo onboarding…) under More; Models (`ModelsSettingsContent`,
  ModelsSettingsView.swift); Providers and keys (`ProvidersAndKeysSettingsContent`); Usage and limits (`UsageAndLimitsSettingsContent`,
  hosting `UsageAndLimitsPage` with `requestedSpendLimitScopeToEdit`); Tools and capabilities — acting on your screen (Take actions with
  only the chosen "Before acting" mode's short line (all three behind its ⓘ), the model for screen work (`ScreenAgentModelSettingsRow`),
  spoken stop, the browser extension (`BrowserExtensionSettingsRow`), the pending consent card; under More: steps per task, speak updates,
  show marks, "Record screen agent runs" (`RunTraceRecordingSettingsRow`)), web search and the Elfs' reach; Kits (`KitsSettingsContent`,
  KitsSettingsView.swift); Controls — input mode, keys, live captions, task reports; Privacy and permissions — macOS permissions, chats
  (incl. "Summarize earlier conversation" and Delete all chats) and memory, screenshots (personal numbers, private websites, blocked apps),
  action log, run traces
  (`RunTraceStorageSettingsSection`: Replays… (`ComputerUseRunTraceListSheet`), space used, Show in Finder, Delete all traces…); delete
  buttons are red-labelled and set apart at the right edge, `dsDestructiveSecondaryButtonStyle`) and `SettingsCategoryPage` (sets
  `usesSettingsListStyle`; one `*SettingsContent` view per page), reusing the model-layer, modes, permission and privacy components;
  `ChatHistorySettingsSection`; `ComputerUseAuditLogSettingsSection`; the General page's Updates section (`AppUpdatesSettingsSection`).
- **`SettingsListComponents.swift`** (~280 lines) — The Settings pages' look, like Claude's settings: no boxes — `SettingsSection` (heading,
  optional caption, rows), `SettingsRowDivider` (hairline between rows), `SettingsLabeledRow` (title, grey description, a button or picker
  on the right), and the `usesSettingsListStyle` environment flag with `SettingsRowMetrics` / `SettingsRowIcon`, so shared rows
  (`SettingsToggleRow`, `PermissionRow`, `InputModePicker`, the push-to-talk and Esc rows, `ScreenActionModeControls`, …) drop their icon
  and use list typography only on Settings pages, keeping their compact look in onboarding, the menu bar panel and the Elf profile. Also
  `SettingsInfoButton` (ⓘ with a popover holding a line's full explanation), `SettingsInfoLine` (a line plus its ⓘ), `SettingsRowDetail`
  (a custom row's grey detail) and `SettingsMoreDisclosure` (rare rows behind a "More" row, closed on every visit); `info:` on
  `SettingsSection`, `SettingsLabeledRow`, `SettingsToggleRow`, `ModelLayerCard` and `subtitleInfo:` on `MainAppPage`.
- **`CompanionPanelView.swift`** (~310 lines) — Compact floating-panel content hosted by the menu bar `NSPanel`: wordmark and close (no
  status label), how to talk (and dictate), input mode, the Hands-free switch (`HandsFreeModeToggleRow`, following the session), screen actions, the last dictation with Copy, and a footer with Chat (the main
  window's chat) and Settings (Settings › General)
  — no model or voice settings and no Quit (those live in Settings, the Dock and ⌘Q); points to the main window until setup is complete.
- **`CompanionPanelComponents.swift`** (~370 lines) — Shared rows for panel and main window: `InputModePicker`, `SoundCuesToggleRow`,
  `SettingsToggleRow`, `LaunchAtLoginToggleRow`, permission rows.
- **`ModelLayerComponents.swift`** (~1645 lines) — The three model-layer sections, each a list + "Add" grid (the language model's add and
  edit are the Add a model sheet; speech endpoints open `AddSpeechEndpointSheet` — the grid's endpoint tiles, "Custom URL…" beside each
  speech layer's add button and the endpoint row's pencil; the other speech and voice choices keep an inline editor; keys through
  `AccountKeyPicker`; removing a row keeps its key): `SpeechToTextLayerSection` (Apple, AssemblyAI, ElevenLabs Scribe with its model
  picker and "Dictate with Scribe v3", OpenAI live, a Whisper endpoint, a downloaded speech model; the language picker,
  `TranscriptionVocabularyRow`, "Words to recognize", and the retired-model note), `LanguageModelLayerSection` (`ProviderSettingsView` +
  the text-only note + the fallback list, left out in onboarding (`showsFallbackList`) + the ChatGPT sign-in finisher),
  `TextToSpeechLayerSection` (Apple voices, ElevenLabs, an OpenAI-compatible voice, a downloaded voice, Don't speak; Preview voice); the
  on-device model assistant view (Ollama downloads, opened from the Add a model sheet's Ollama row), Apple speech model status,
  `PushToTalkShortcutPicker`, `EscapeShortcutInfoRow`, `InUseBadge`.
- **`LanguageModelProviderCatalog.swift`** (~275 lines) — Language-model provider presets (cloud APIs with key pages, on-this-Mac servers)
  that build `ProviderConfiguration`s, each with a one-line setup hint for Connect, a one-line search summary (xAI: "Grok models, with an
  xAI API key"; Groq: "Fast open models … (not Grok)") and search aliases; `customOpenAICompatibleConfiguration` (text-only with tools
  until the capability check says otherwise).
- **`OnDeviceModelAssistant.swift`** (~580 lines) — Ollama status / list / pull (with progress) / delete / use, `OnDeviceModelCatalog` of
  recommended models, Ollama wire-format parsing, and Apple speech-model pre-download.
- **`ChatConversationStore.swift`** (~1,055 lines) — `StoredChatMessage` (typed or spoken, optional screenshot, its place in a
  stream's session and whether its turn read outside content), `ChatConversation` (the loaded window over one Elf's stream: its
  messages, the current session's safety mark, places by message) and `ChatConversationStore`, a thin adapter over `ElfStreamLibrary`
  (saving and screenshot toggles, screenshot files and size, reveal in Finder); a reply's `keptLesson` and the lesson files beside its
  stream (`<stream>/Lessons/<reply id>/<lesson id>/`, in memory while "Save chats" is off; size for the total cap; removed with the
  reply or the history); a question's `attachments` and their `ChatAttachmentStore`. No chat list, titles or per-chat files.
- **`SQLiteDatabase.swift`** (~350 lines) — The small read-write layer over the system's SQLite (C API, no package) under the Elf
  streams: `SQLiteValue`, `SQLiteRow` (read by column name), `SQLiteDatabaseLocation` (file, WAL, or in memory), `SQLiteError`,
  `SQLiteDatabase` (not thread safe: one owning actor; statements bound by position and always finalized, one statement at a time (a
  trailing comment is fine), a 2 s busy timeout, a file refused unless it really is in WAL, `inTransaction` rolls back when its work throws, the file header's `userVersion`, `integrityCheckPasses`). Messages' read-only
  reader in `ContactsAndMessagesSources.swift` is separate.
- **`ElfStreamSchema.swift`** (~120 lines) — The tables of an Elf's stream database: `messages` (`sequence` never reused), `sessions`,
  `summary` (one row), `messages_fts` (FTS5 over `messages.text`, case and accents ignored, kept by triggers), and
  `ElfStreamSchema.migrate` (stepwise by version, all in one transaction: creates them in a new database, nothing to a current one; `ElfStreamSchemaError` for a newer elfhub's file).
- **`ElfStreamStore.swift`** (~890 lines) — One Elf's stream (an actor, one SQLite database each: `Streams/<elf id>/stream.sqlite`, with
  `Attachments/` and `Lessons/` beside it, or in memory with no folders while "Save chats" is off): `ElfStreamLocation`,
  `ElfStreamStore` (append, update, newest/earlier/around pages, a whole session or none for the memory keeper, sessions — a new one after `ElfStreamSessionRule.quietGap` (30 min) of
  quiet or `startNewSessionAfterRelaunch`, each carrying the safety mark and its outside-content kinds, `markTurnReadOutsideContent` —,
  `deleteMessage` / `clearHistory` (rows, search entries, folders, WAL and index made clean so the words are gone from the files; the
  summary stale or cleared; the live session's mark kept; a full clear removes damaged copies too), the one running summary, `search` and `recall`, a damaged file copied aside as
  `stream.sqlite.damaged-<date>` with `takeDamagedNotice()`; a newer elfhub's file refused, never moved), `ElfStreamSession`,
  `ElfStreamMessageRecord`, `ElfStreamSummary`.
- **`ElfStreamSearch.swift`** (~90 lines) — `ElfStreamSearchQuery.ftsMatchExpression` (the user's words as quoted FTS5 strings, the last as
  a prefix, nil when nothing searchable: never a syntax error), `ElfStreamSearchHit`, and `ElfStreamSearchSnippet` (SQLite's marked
  excerpt as plain text plus the matched ranges).
- **`StreamSearchBar.swift`** (~350 lines) — The chat's header band search: `StreamSearchModel` (the magnifier or ⌘F opens it, typing
  is debounced into one search of every Elf on the roster, newest first, at most 50 hits; Esc, clearing the field or an opened result
  closes it; a hit selects its Elf and reveals the message, or says why switching is refused), `StreamSearchField`,
  `StreamSearchResultsList` (the Elf, the date and a snippet with the match in bold) and `StreamDivider` / `StreamDividerView` (a day
  divider at each new day, a session divider with the time at each new session).
- **`ElfStreamLibrary.swift`** (~520 lines) — Every Elf's stream: one `ElfStreamStore` per Elf, opened lazily off the main actor
  (a newer elfhub's file kept as it is with an in-memory store and `ElfStreamNotice`; a damaged one's notice; a new session once per
  launch), each Elf's steps run one at a time in order (`perform`, `enqueue`), the stable per-Elf `conversationIdentifier(forElf:)`,
  where a message's attachments and lessons go, `removeStream` (a removed stream never opened again until its Elf is back on the
  roster, `isElfOnTheRoster`), `deleteMessage` / `clearHistory` (reaching what an earlier launch saved while Save chats is off),
  `setSavesChats` (into memory with the newest page and the safety mark,
  back onto disk) and `search` across Elfs, newest first.
- **`ElfStreamHistoryBuilder.swift`** (~210 lines) — What the model sees of a stream each turn: the current session whole, from earlier
  sessions only turns that read nothing from outside (a marked one gives its question only, a report one line "Background work
  finished: <title>"), the running summary first and fenced (≤ 4,000 characters), then `ConversationHistoryBudget`;
  `ElfStreamCarriedTurn` (a turn with the messages it came from, for the summarizer).
- **`ElfStreamSummarizer.swift`** (~380 lines) — The running summary: `SummarizeEarlierConversationSettings` (Settings › "Summarize
  earlier conversation", on by default), `ElfStreamSummarizer` (`foldIfNeeded` after a reply: the turns the history budget leaves out
  and the summary doesn't cover, folded at five or at a session's end in one `.other` request to the Elf's model through the fallback list
  and spend limits; marked turns as their question only; answer cleaned and capped at 4,000; saved only while nothing it was made from
  changed; a stale summary rebuilt; `saveUserEditedSummary`) and `ElfStreamFoldPlan` (the rules, without side effects). Wired by
  CompanionManager only outside the unit-test host.
- **`MainElfNotesCopy.swift`** (~70 lines) — Once, at the switch to per-Elf notes (`sideElfsGotMainMemoryCopy`): each Elf that read
  the main Elf's user.md (no user.md of its own, not imported from a .elf file) gets a copy of it, the keeper's source comments left
  out, through its `ElfChangeLog`; the flag is set only when every copy was written. An unmarked Elf with its web saved off is taken
  for an import from before imports were marked (`mayHaveBeenImportedBeforeImportsWereMarked`: marked, no copy). Called by
  CompanionManager outside the test host.
- **`ElfAttention.swift`** (~225 lines) — What each Elf has waiting, for the switcher's badges: `ElfAttentionCounts` (waiting approvals,
  waiting questions, unread reports, total) and `ElfAttention` (`counts(forElf:)`, `anyOtherElfNeedsAttention`): cards and questions
  counted from the scheduler's tasks (so a parked card counts again after a relaunch and clears once answered); unread reports —
  `recordReport` counts a report of an Elf that isn't selected — remembered per Elf in UserDefaults (`elfUnreadReportTaskIdentifiers`,
  task ids only; none in the unit-test host), counted only while their task is on the list, pruned to existing tasks and Elfs on the
  roster once the tasks have loaded, cleared when that Elf is selected and by `elfWasDeleted`; never touches `reportedToUser`.
  `ElfTaskReportPresentation.plan`: the selected Elf's report goes on the pill, is notified as before and spoken when the user is idle;
  another Elf's is never spoken nor on the pill, and is notified with fixed words.
- **`SelectedElfStore.swift`** (~105 lines) — Which Elf the user is talking to, the one source every way in reads (typing,
  push-to-talk, hands-free, Services, a Shortcut with no Elf picked): `select` (refused with `.workIsRunning` while a turn or screen work
  runs, `.noSuchElf` off the roster), remembered under `selectedElfIdentifier`, back to the main Elf when the remembered or selected Elf is
  gone (`selectMainElfIfTheSelectedElfIsGone`, `elfWasDeleted`); `isOnTheRoster` for reports and cards; `keptInMemory()` for tests.
- **`RecallConversationTool.swift`** (~165 lines) — `recall_conversation` for foreground turns: the answering Elf's own stream only, by
  words and an optional date range, ≤ 8 excerpts of ≤ 600 characters with date and speaker, personal numbers hidden as in page results,
  fenced; a reply of a marked turn adds `.earlierConversation` to the turn's influences (judged as a file). Never the user's words.
- **`LegacyChatReset.swift`** (~50 lines) — `LegacyChatReset.runOnce`: moves the old chats' folder (`Conversations/`, with `Attachments/`,
  `Screenshots/` and `Lessons/` inside) to the Trash once (flag `legacyChatsWereResetForElfStreams`); not called by the app yet.
- **`ChatAttachment.swift`** (~445 lines) — A file attached in the composer: `ChatAttachmentKind` (what's taken, by extension and the
  system's type), `ChatAttachment` (the record on a question: display name, never a path; stored file name; delivery note; the history's
  names-only text), `ChatAttachmentLimits` (5 a message, 20 MB images, 25 MB documents, 60,000 characters of text),
  `PendingChatAttachment`, `ChatAttachmentPayload` and `ChatAttachmentIntake` (files, pasted images, limits, the composer's notice).
- **`ChatAttachmentStore.swift`** (~240 lines) — Keeps attached files beside their chat in `Conversations/Attachments/<chat id>/` while
  "Save chats" is on, else in memory for the session; writes them when saving is turned on; deletes with the chat; preview targets
  (the kept copy, the user's original, or a pasted image's bytes), chip thumbnails (cached by chat, made off the main thread) and
  whether each file is there (asked of the disk once); `replyCardAttachments(of:)`, a chat's attachments as its reply cards may
  name them (stored copy or bytes in memory; a name two files share left out).
- **`ChatAttachmentFileReading.swift`** (~90 lines) — Reads a composer file safely, off the main thread: symlinks followed and held to
  the target's limit, only ordinary files (never a pipe, device or socket), a cloud file not on this Mac refused rather than
  downloaded, and never more than one byte past the limit.
- **`ChatAttachmentImageSafety.swift`** (~70 lines) — An attached image's pixel size read from its header (nothing decoded), the 100
  megapixel limit, and bounded chip thumbnails (ImageIO's thumbnail maker, 160 pixels at most).
- **`ZipArchiveInspector.swift`** (~150 lines) — Reads a zip's central directory by hand (no packages) so a Word file that would
  unpack past 100 MB, has over 5,000 entries, packs over 1,000 to 1, uses zip64 sizes or an unknown method is refused before it's opened.
- **`AttachedDocumentTextReader.swift`** (~220 lines) — Reads a document on this Mac (PDFKit pages; RTF and Word paragraphs via
  `NSAttributedString`; text, Markdown and CSV lines and rows) and `AttachedDocumentBudget`: fences it as outside content as far as it
  fits, never splitting the fence, with `AttachedDocumentStop` ("Stopped at page 8 of 20").
- **`ChatAttachmentTurnContent.swift`** (~210 lines) — `ChatAttachmentTurnPreparation`: what a question's files add to one attempt's
  message — images sized to the model's `ModelVisionProfile` and masked before the request is built, a model that can't see told to
  say so, documents fenced within the budget, each file's delivery note.
- **`ChatAttachmentViews.swift`** (~620 lines) — Attachment chips (composer strip with remove, under a question), the preview sheet
  (Quick Look's `QLPreviewView`, or plain text for text, Markdown and Word: `ChatAttachmentPreviewStyle`), the paperclip's file picker, dropping files or images on the composer, and Command + V for a copied file or
  image.
- **`DeveloperMode.swift`** (~190 lines) — Developer mode's rules: `DeveloperModeAvailability` (dev builds always, the published app
  only with the hidden switch `developerModeEnabled`, never the unit-test host; where the onboarding preview's Leave goes and what the
  detail pane shows when Developer mode went away: the chat), `DeveloperPage`, `OnboardingDeveloperPreview` (start at a
  step, Leave restores onboarding done and the resume step, also at launch after a quit) and `DeveloperWhatsNewTools` (the versions to
  pretend an update from).
- **`DeveloperPanelViews.swift`** (~410 lines) — Developer mode's pages (`DeveloperPanelPage`: What's new, Onboarding, Tour, Language,
  About this build) in Settings' look, and `DeveloperPreviewBar` ("Developer preview · Leave" over the welcome or onboarding).
- **`GuidedTutorialController.swift`** (~850 lines) — The tour: `GuidedTourDemo` (ask about the screen, one consented step, a dictation,
  a background task), `GuidedTourSetupFacts.availability` (not set up with a one-line reason and its Settings page, or at a spend limit),
  `GuidedTourProgress` (with the tasks its demos started) and its UserDefaults store (resume), `GuidedTourHost` (the app's closures: open
  the tour's chat, stop the tour's work, reopen the earlier chat or drop a waiting reopening, the current turn's chat, a Dictate take,
  the pill hint), `GuidedTourWorkStopper` (what leaving stops: the tour chat's reply, that turn's screen work and cards, the tour's
  tasks — nothing else), `GuidedTourEscapeFacts`, `GuidedTourCardLayout`, and `GuidedTutorialController`, which moves only on the user's
  press and completes a demo from what it watches, for the tour's own chat only: a pointer placed in its turn,
  `ScreenActionCoordinator.consentedStepPerformed` for its turn, a Dictate take begun during the demo that changed its field, a task it
  started that finished as done (a failed one shows why, with Try again).
- **`OverlayWindow.swift`** (~410 lines) — `OverlayWindow` (click-through, per screen), `OverlayWindowManager` (mount/unmount, rebuild on
  display changes), `ScreenGuidanceOverlayView`, and `PointerAtTargetView` (pointer appears at its target with a pulse, element ring and
  label).
- **`CompanionTurnPipeline.swift`** (~2,345 lines) — One turn shared by voice and chat (capture → model w/ tools or tags → decode → normalize
  → placement → history) + `CompanionPromptBuilder`; the turn's model picked through the fallback list and admitted
  (`SpendLimitRouting.admitTurn`, the one notifying spend-limit check) at its start, before the turn takes or sends a screenshot, and again
  before each restart (`admitRestart`: a stop found then gives back the failure): a failed attempt starts over on the next model only when
  nothing would be repeated and that model is under its limit (`restartAfterFailure`, `LanguageModelTurnRestart`; offline only on a model
  off the internet, never a cooling ChatGPT plan model, `configurationIdentifiersARestartLeavesOut`), each model at most once
  (`TurnAttempts`); "Back on …" only for the turn's own model; a text-only fallback told it can't see the screen
  (`fallbackCannotSeeTheScreen`, `systemPrompt`'s `answeringWithoutTheScreenOnAFallback`); `takesKeyUpScreenCapture` (the key-up capture
  follows the model that will answer; none when it can't see or every model left is at a limit); the Elf only points and annotates — with
  action mode on it hands screen work to the screen agent (`handsScreenWorkToScreenAgent`, when
  `screenAgentConfiguration(elfTurnConfiguration:elfPrimaryConfiguration:)` finds a model that can act; one `ScreenWorkForTurn` and one
  `ComputerUseRunApproval` per turn, `HandToScreenAgentTool` in the Elf's registry, `screenAgentHandoverInstructions`; each sub-task's
  `prepareScreenAgent` picks its model afresh — `screenAgentSelection` from the turn's admitted model, or the model chosen after the last
  sub-task's model failed (`switchToFallbackAfterModelFailure`, through `selectionForNextSubtaskAfterModelFailure`) —, refuses at a stop
  (`spendLimitCheckTellingTheUserAtAStop`), makes that model's provider, captures the turn's display at its size and builds a
  `ComputerUseLiveScreen` given only the user's words); the Elf's request has no computer toolset, controls list or executor. The screen on
  request: one `ScreenLookForTurn` per turn whose model sees images;
  `LookAtScreenTool` in the registry when `offersLookAtScreen` (plus one model round); `screenCapturesAttachedToFirstMessage` (the inked
  screenshot, or every message for a model without tool calling); `guidanceCaptures(latestCaptureShownToElf:)`; `savedTurnScreenshots` (the
  question's and the reply's own screenshot for chat); `turnMayGoWithoutAHeldCapture` / `heldScreenCaptures` (a failed held capture doesn't
  fail a turn whose Elf looks on request); `turnToolContext` (the turn's `ElfToolContext`, with `chatHasReadOutsideContent` from its chat; a
  turn that reads any marks its chat).
- **`StreamingSpeechPlayer.swift`** (~760 lines) — Sentence-queue speech player with next-sentence prefetch, on-device fallback, follow-up
  utterances and per-sentence start actions, `onSentencePlayed` (after them, dropped, not run, when speech is cut off: a lesson's recording
  and a card's reveal), `onUtteranceFinished` for an utterance that ended on its own, `onUtteranceEnded` for a lesson's recording;
  `StreamingReplyPresenter` (live captions + speech + notepad lines while streaming, `.replySpeechOpened` for a spoken reply; holds speech
  around hand-overs with spoken updates off; its `speechRecording`; in a spoken turn decides once per card whether it opens on screen and
  opens it with its mention) and `NotepadItemRevealer`.
- **`SpeakableMarkdown.swift`** (~190 lines) — `SpeakableMarkdownFilter`: stateful, one per reply; strips markdown marks (emphasis,
  headings, list and quote marks, code ticks, link syntax), skips fenced code (saying "(the code is in the chat)" once, and, where an
  `elfhub-` card's fence closes, its `ReplyCardKind.spokenMention(shownIn:)`, by its `ReplyCardPlace` or a per-card
  `ReplyCardPlaceDecision`, reporting the card's place in the reply (`takeClosedReplyCardIndices`); a fence only at a real line
  start, a card closed only by a line that is exactly ```) and
  reads table rows as cells joined by commas. `StreamingReplyPresenter` applies it before speech and captions,
  `enqueueSentences` to complete texts (task reports, reminders) and `captionText(fromMarkdown:)` to unspoken
  captions; the chat keeps the markdown.
- **`SpokenSentenceSegmenter.swift`** (~280 lines) — Pure streaming text → speakable sentences (tag stripping, held-back partial tags,
  silent elf blocks never spoken, short-sentence joining, `endOfModelRound` flush), each carrying the notepad items to show as it starts
  and whether it starts a line of the reply (`startsAtLineStart`, so the markdown filter reads ``` as a fence only there).
- **`SpokenStopListener.swift`** (~230 lines) — Saying “stop” while a run acts, no push-to-talk (Settings › Tools and capabilities, off by
  default): the microphone runs only while `isComputerUseRunActive` (checked again when push-to-talk finishes, so a spoken yes to a card
  doesn't end it, and when the setting or input mode changes), with echo cancellation without ducking other audio and on-device
  `SFSpeechRecognizer` only; each session numbered so late results are ignored, restarted only after a normal end and at most 3 times a run,
  an error ends it; Speech Recognition asked for when the switch is turned on, with the reason shown when it can't work; `SpokenStopCommand`
  (pure: stop / cancel / wait / hold on among the newest words, not negated or a noun; only "stop" while elfhub is talking) → the same as
  Esc.
- **`HandsFreeSession.swift`** (~545 lines) — Hands-free mode: `HandsFreeSession` (state machine off → listening → hearing speech →
  listening, paused (and started paused) while another take or a run holds the microphone; `state`'s didSet emits `handsFreeModeChanged`,
  so the indicator can't be off while the mode is on; the quiet clock (turns and the Elf's speech only, running while paused), the lock
  watcher, the spend and route checks before each sentence, the route re-checked after changes; its sink held weakly), the seams
  `HandsFreeMicrophone` and `HandsFreeUtteranceSink`, `HandsFreeConfiguration` (two quiet minutes, 0.8 s pre-roll, `HandsFreeEchoHandling`,
  headphones only by default), `HandsFreeEchoPlan` (pure: echo cancelling, headphones, or ask for headphones), `HandsFreeStartRefusal`
  and `HandsFreeEndReason` with their pill lines.
- **`HandsFreeVoiceProcessingMicrophone.swift`** (~330 lines) — Hands-free's microphone: its own `AVAudioEngine` with voice processing
  (echo cancelling) when asked, other-audio ducking at its minimum, the output side running silent; the first channel copied into
  `HandsFreeAudioRing` (made when it opens; the audio thread allocates nothing) and drained on the main actor in order; restarted after a
  route change (reported so the session re-checks the route), else the mode ends; `isOutputLikelyHeadphones` (CoreAudio: only the
  headphone data source; Bluetooth alone counts as speakers). Never opened in the unit-test host.
- **`SpeechActivityDetector.swift`** (~310 lines) — On-device speech detection for hands-free, pure: 20 ms windows, level over a noise
  floor that is the quietest window of the last 4 s (steady sound becomes the room), at most 2,500 zero crossings a second (voiced, any
  sample rate) and syllable-like rise and fall at a start — 0.3 s of voice starts an utterance, 0.9 s of quiet ends it, 30 s at most and
  then a quiet gap before the next; stricter while a reply plays. `AudioPreRollBuffer`: the last moments before speech, in memory only.
- **`SpeechAnalyzerTranscriptionProvider.swift`** (~250 lines) — On-device transcription with SpeechAnalyzer/SpeechTranscriber (macOS 26+),
  incl. model download (also ahead of time, `prepareModelInBackground`, at launch and on onboarding's Dictate step) and format conversion.
- **`CompanionStatusPillView.swift`** (~280 lines) — Top-center status pill, solid night — a small status only (`ListeningDotView`, an
  orange dot that swells with the microphone and stays still under Reduce Motion → thinking spinner → acting with an `Esc` keycap, hints
  with the flat glyph; dictating in the user's blue, then Transcribing… / Cleaning up… / Typing…; "Hands-free on", and the orange dot
  after any other phase's words while hands-free is on); the words heard so far under the
  label while listening or dictating (newest dimmer), never the Elf's reply — and `LiveCaptionPanel` under it (night rectangle, sized to
  its text up to four lines, newest line at the bottom, older lines fade off the top).
- **`LiveCaptions.swift`** (~170 lines) — Live captions, pure: `LiveCaptionSettings` ("Show live captions", off by default; unspoken replies
  always show), `SpeechPlaybackProgress`, `SpokenWordTiming` (Apple's spoken ranges or the played audio fraction → characters revealed,
  always on a word boundary), `LiveCaptionTranscript` (finished sentences + the spoken part of the current one, newest 600 characters).
- **`ScreenAnnotationLayerView.swift`** (~210 lines) — Draws annotations with the Elf's pen (Annotation Orange with a light edge; drawn
  stroke by stroke with `drawProgress` while a reply is spoken, else fading in; bold or dashed emphasis), labels as white words on
  `elfPenLabel` pills once a mark is drawn, and `ScreenNoteCard` notes.
- **`CompanionEventBus.swift`** (~820 lines) — `CompanionEvent`, `CompanionEventBus`, and `ScreenGuidanceOverlayModel` (overlay state +
  display-timing rules; the Elf's lasting marks through `ScreenMarkBoard` and `ScreenMarkTimeline`; every hide goes through an injectable `DelayedActionScheduler`, the real clock by default, so tests fire hides by
  hand); heard text (throttled to 50 ms) and the dictation pill phases; `HeardTextDisplay` (pure: the newest six words apart);
  `isHandsFreeModeOn` and `shownStatusPillPhase` (pure: hands-free fills the pill whenever the turn leaves it hidden).
- **`ScreenGuidanceCommand.swift`** (~163 lines) — Internal guidance vocabulary (`ScreenGuidanceCommand`, `ScreenAnnotation`), coordinate
  normalizer, and placed (screen-point) types.
- **`GuidanceDecoders.swift`** (~385 lines) — `PointTagParser`, `TagGuidanceDecoder`, `GuidanceToolDefinitions` (an Elf's guidance tools:
  `point_at` and `annotate` only — `toolNames` is those two; `screenActionToolName` stays for the screen agent's step tool) and
  `ToolCallGuidanceDecoder`.
- **`ScreenAnnotationParsing.swift`** (~250 lines) — Pure parser for annotation tags, with a mark's `#id` and the edit tags
  (`[ERASE:id]`, `[EMPHASIS:id:style]`, `[KEEP_MARKS]`).
- **`ScreenMarkAnchor.swift`** (~680 lines) — Marks that follow scrolling (Show S3): `ScreenMarkAnchor`/`ScreenMarkAnchorMath` (anchor
  point per shape, offset from the element's frame, clip to its page within the window, new page on a gone element or another page,
  usable anchors), `ScreenMarkPageIdentity` (a browser page's address, a window's title less counts and "Edited"),
  `ScreenMarkAnchorPrivacy` (Secure Event Input, privacy-blocked apps, password fields, private websites, browser pages that couldn't be
  checked, the screenshot rule), `ScreenMarkElementReading` and its Accessibility reader, `ScreenMarkAnchorPollSchedule` (0.1 s moving,
  0.5 s still, paused while the screen is away) and `ScreenMarkAnchorTracker` (only while anchored marks are up; follows to other displays).
- **`ScreenMarkTimeline.swift`** (~280 lines) — Marks in time with speech (Show S2), pure: `ScreenMarkSpokenCue` (a tag's cue from the
  sentence it follows, the tool's `with_words`, whole-word matching) and `ScreenMarkTimeline` (marks wait for their sentence, drawn as it
  is said, sharing a sentence in turn, paused by an interruption, whole when speech ends, at once without speech or with Reduce Motion).
- **`ScreenMarks.swift`** (~555 lines) — Marks that last (Show S1): `ScreenMarkEmphasis` (normal, bold, dashed; never a colour),
  `ScreenMarkEdits`, `ScreenMarkIdentifiers` (sanitized ids, the lowest free "mark-N", repeats renamed "save-2"), `ScreenMarkBoard` (a
  reply's marks replace the ones up unless it refers to one still up; moves, erasures, emphasis, keep; at most six, the oldest untouched
  taken down first), `ScreenMarkSummary` (the prompt and history notes), `ScreenMarkPageWatch` (pure) and `ScreenMarkPageTracker` (another
  app, window or Space coming forward takes the marks down; front window checked every 0.5 s while marks are up).
- **`ScreenshotGeometry.swift`** (~235 lines) — `ModelCoordinateConvention`, `ModelVisionProfile`, per-model capture sizing and coordinate
  conversion.
- **`ScreenGuidancePlacement.swift`** (~116 lines) — Places pointer/annotations on real screens with Accessibility refinement (element ring,
  highlight snapping).
- **`AccessibilityElementLocator.swift`** (~1,330 lines) — AX hit-test/focused-element facts (off main thread, 50 ms timeout; web page host
  and web-content flag from the enclosing `AXWebArea`), the reads a mark's anchor makes (`screenMarkElementCandidate`,
  `screenMarkElementFacts`, `screenMarkAnchorReading`: frames, role, window title, never a field's value), `focusedTextFieldContext` for dictation (role, whether the caret can be set, ≤ 50
  characters before it, never from a secure field; 250 ms timeout), Type as I speak's field reading and one-step replace
  (`liveTypingFieldReading`, `replaceText(inRange:of:with:)` → `TextSpanReplacementResult`: after a failure it collapses a selection
  it can read to its end, and reports `unknown` when it can't; its steps are a pure `replaceText(inRange:with:…)` over the calls
  given), `fieldText` for the corrections watch (length checked first), pure
  `AccessibilitySnapping` rules, `AccessibilityElementActions` (`AXPress` for
  native buttons, verified text insertion for long plain text), CG↔AppKit global conversion.
- **`ConsentPolicy.swift`** (~1,100 lines) — Pure consent decision per action (proceed / explicit confirmation / user's step): negation- and
  noun-aware authorization, button and menu title effects in English, then Spanish, Hindi and German, typed newline = Return, sensitive apps and web pages (`isSensitiveWebPage`), Secure Event Input,
  `requiresFreshApproval`, `consequentialEffect`; `SystemCommand` (quit, force quit, lock, log out, switch apps, the Apple menu's
  Shut Down, Restart and Sleep: `systemCommand(of:)`, `userUtteranceNamesSystemCommand`); `UtteranceWords` tokenizer.
- **`WebCommitmentConsent.swift`** (~370 lines) — Payments and sends on a web page (`WebCommitmentAction`: transfer, donate, subscribe,
  book, place order, pay, buy, send), known by a clicked button's or link's own title or the step's label (browser_click's carries a
  submit button's form, `BrowserStepRules.clickLabel`), a submit button's part of the form from the outline, or Return/Space on it
  (Return in a form's field: the button it presses), in several languages; money-only words with money around, "Confirm" only in a
  checkout or payment form, ordinary phrases (codes, histories) taken out, accents kept for unaccented words; `userRequestNames`
  (`WebCommitmentRequestReading`; steering words can only take it back). `ConsentPolicy` asks for an unnamed one on the card in every mode
  (`ResolvedScreenAction.asksInEveryMode`, answered by its own verb) and gives a named one its effect, so it is held once for the check.
- **`WebCommitmentRequestReading.swift`** (~220 lines) — whether the user's own request names a web commitment as a command:
  multilingual words (folded, marks kept, French elisions split), clauses, negation before (3 words) and after (2: nicht, pas, मत),
  noun markers before and noun followers after, question clauses, "check out" only before now/with/the cart; Chinese, Japanese and
  Korean stems only in a command form (帮我购买, 購入して, 결제해 줘), never a noun (购买记录) or negated (不要, しないで, 하지 마);
  `takesBack` for steering words.
- **`WebPageControlFacts.swift`** (~110 lines) — the latest browser outline's controls kept for every step's gate (host, each
  control's frame on screen from the page's web area, role, name, secret-field kind, part of the form, submit button, the button
  Return presses, price nearby; payment context on the page); `control(matching:)` by site and frame (a secret field also by name)
  and `enriched(_:)` into `AccessibilityElementFacts.webControlFromTheOutline` / `webPageHasPaymentContext`.
- **`AppAccessLevels.swift`** (~555 lines) — App levels: `AppAccessLevel` (look only, click, full; full by default),
  `AppAccessLevelPolicy` (the level each step kind and kit step needs, the apps a resolved step is judged in, the refusal's words, the
  screen agent's line), `AppAccessLevelStore` (per Mac, UserDefaults, by bundle id; never exported) and `AppAccessLevelEditor`
  (Settings › Privacy and permissions › Acting in apps).
- **`SpokenConfirmationParser.swift`** (~95 lines) — Pure reading of a spoken answer to a pending action: confirmed / declined / needs the
  verb said back / unrelated (a new request).
- **`ComputerUseAuditLog.swift`** (~210 lines) — Local JSONL log of every screen action decision and outcome (target, consent decision,
  approval provenance; typed text only as a length), size-capped, toggle/reveal/delete in Settings › Privacy and permissions.
- **`CompanionTurnLatencyTimeline.swift`** (~80 lines) — `companionLogger` (unified log, private user text) and per-turn latency milestones
  (transcript, first reply text, first speech, first screen action) as log lines and signposts; a Dictate take has its own instance
  (key pressed → microphone ready → first heard text → transcript → cleanup → text inserted).
- **`UserInterruptionMonitor.swift`** (~315 lines) — Esc and physical-input takeover detection (active tap while acting and a listen-only
  Esc tap at other times); input to elfhub's own key window while the user addresses the run isn't taking over
  (`isInputForElfhubWhileAddressingTheRun`). The stopped tap passes events through until two polls in a row see no new event or the
  400-poll cap is reached.
  The next step in the same mode reuses it. `CoreGraphicsInterruptionEventTap` is the real tap behind `InterruptionEventTap`.
- **`CompanionScreenCaptureUtility.swift`** (~480 lines) — ScreenCaptureKit capture of the display under the cursor (or a given display,
  `captureDisplayAsJPEG`, and a full-resolution zoom of part of it, `captureZoomedRegionAsJPEG`), sized by `ModelVisionProfile`, excluding
  elfhub and privacy-blocklisted windows; pixel→AppKit/CG mapping (and back: `screenshotPixel(fromCoreGraphicsGlobalPoint:
  coreGraphicsDisplayBounds:)`, nil off the display, for click_element); shared `targetCapture(screenNumber:in:)`.
- **`BuddyDictationManager.swift`** (~1245 lines) — Push-to-talk voice pipeline. Handles microphone capture via `AVAudioEngine` (started
  before the speech service connects; what's heard meanwhile waits in `CaptureFirstAudioBuffer`, and a take let go while connecting is
  still transcribed, or says the service didn't answer in time after 15 s), provider-aware permission checks, keyboard/button dictation
  sessions and Dictate takes (`startFocusedFieldDictation`, `currentTakePurpose`), the text before the speech handed to the session
  (`provideTextBeforeSpeechForCurrentTake`), heard-text updates, committed text for typing as you speak (`TranscriptionSessionOptions`
  for Dictate takes), transcript finalization, the persisted shortcut choice and shortcut parsing (the fn and right Option presets,
  matching an explicit option, `conflicts(with:)`), contextual keyterms (a Dictate take's snippet phrases after the user's words), and
  live audio-level reporting for the listening dot.
- **`CaptureFirstAudioBuffer.swift`** (~100 lines) — Copies of the microphone's buffers while the speech service connects (locked, at
  most 30 s; `append` says when a buffer couldn't wait, and the first drop is logged), handed to the session in order when it attaches;
  afterwards buffers go straight through. The recording fallback keeps one for its stream.
- **`BuddyTranscriptionProvider.swift`** (~545 lines) — Transcription protocol (sessions may take `provideTextBeforeSpeech`; most ignore
  it; `TranscriptionSessionOptions`: commit text while speaking, a Dictate take; `canCommitTextWhileSpeaking`),
  `TranscriptionWebSocket` (the live sessions' socket: `URLSessionWebSocketTask`, or a test's fake), `TranscriptionDeadline` (when a
  live session stops waiting for its service to be ready, `streamOpenTimeoutSeconds` = 8, and for the last words after key-up; tests
  pass it by hand), `TranscriptionStreamOpenTimeoutError`, `TranscriptionProviderChoice`, `WhisperTranscriptionEndpointPreset`,
  `WhisperTranscriptionSettings`, and the factory (Apple's recognition and a downloaded model wrapped in
  `OnThisMacTranscriptionUsageCountingProvider`, so their seconds count as free on this Mac).
- **`AssemblyAIStreamingTranscriptionProvider.swift`** (~560 lines) — AssemblyAI v3 websocket streaming with the user's own key. Shares
  one URLSession across sessions; reports formatted turns as committed text for typing as you speak. The session gives up on a service
  not ready in 8 s and closes its socket when it fails (not wrapped in the recording fallback: the take reports the error). Its
  connected time, from "Begin" to its cancel or failure, is counted under `.assemblyAIStream` (`speechModelIdentifier`, `u3-rt-pro`,
  also the socket address's model).
- **`OpenAIAudioTranscriptionProvider.swift`** (~745 lines) — Upload-based transcription for any OpenAI-compatible `/audio/transcriptions`
  endpoint (OpenAI, Groq or local Whisper servers); key optional for local. `OpenAITranscriptionRequestBody` (pure): `gpt-transcribe`
  gets `languages[]`, `keywords[]` and a context prompt, Whisper-family servers `language` and a keyterm prompt; the wait for the answer
  grows with the take (`OpenAITranscriptionTiming`). A silent take isn't uploaded. OpenAI's own transcribe models answer with
  `stream=true` (`OpenAITranscriptionStreaming`, `OpenAITranscriptionStreamedText`: partials to the pill); `transcribeRecording` sends
  a whole recording (OpenAI live's fallback). Each upload answered 2xx (plain or streamed) counts the take's seconds under the
  address's provider and model (`SpeechServiceUsageTarget.speechToTextEndpoint`).
- **`TranscriptionAudioUpload.swift`** (~220 lines) — `AudioSilenceGate` (pure: loudest 100 ms window below 0.002 RMS is silence) and
  `TranscriptionAudioUpload` (AAC in M4A at 32 kbps encoded in memory (AudioToolbox callbacks) for `api.openai.com` and Scribe
  batch, WAV for any other server or if encoding fails; never a file).
- **`TranscriptionVocabulary.swift`** (~370 lines) — `TranscriptionKeytermBudget` (pure): each service's keyterm limits (ElevenLabs
  realtime 100 terms / 1,000 characters / 50 each, AssemblyAI 100, OpenAI `keywords` 900 with `<>` and line breaks removed, Apple 100),
  first terms kept, blanks and repeats dropped; the Whisper prompt (≤ 890 characters, most important last). `TranscriptionVocabularyStore`:
  the user's "Words to recognize" (one per line, ≤ 200, JSON in Application Support, a throwaway folder in tests), sent first in every
  service's keyterms. `TranscriptionEchoFilter` (pure, from OpenWhispr, MIT): a take that is only the expected words recited is dropped,
  a recited last sentence cut; saying one multi-word term is speech.
- **`AppleSpeechTranscriptionProvider.swift`** (~147 lines) — Local fallback transcription provider backed by Apple's Speech framework.
- **`BuddyAudioConversionSupport.swift`** (~135 lines) — Audio conversion helpers. Converts live mic buffers to PCM16 mono audio (and
  flushes the resampler's tail at the end of a take, `flushRemainingAudio`) and builds WAV payloads for upload-based providers.
- **`GlobalPushToTalkShortcutMonitor.swift`** (~295 lines) — System-wide push-to-talk monitor. Owns the listen-only `CGEvent` tap and
  publishes press/release transitions, and the Dictate key's presses, releases and other keys pressed while it's held;
  `ShortcutPressArbiter` (pure: whichever shortcut is pressed first wins).
- **`DictationSettings.swift`** (~210 lines) — The Dictate key's settings (right Option by default, or Off, hold or tap, cleanup and
  Paste both off, which model cleans up, when to type, learn from corrections off), moving off push-to-talk's keys, and
  `GlobeKeySystemSetting` (reads macOS's "Press 🌐 key to", only to warn).
- **`DictationKeyGesture.swift`** (~140 lines) — Pure: the Dictate key's presses → start, finish or throw away a take (slips under 0.3 s,
  hands-free after a tap, another key while held, Esc, the 10-minute cap).
- **`FocusedFieldDictationController.swift`** (~845 lines) — Runs a Dictate take: the held-alone wait before anything starts, refusals,
  quieting the Elf, noting the target app and field (its text before the caret goes to speech recognition as context, as
  `DictationPrivacyGate` allows), the pill, the recited-words filter, warming a cleanup model on this Mac, cleanup, spoken snippets,
  inserting or finishing what was typed as it was said (`FocusedFieldLiveTyper`), the corrections watch, the action-log entry (length
  only), the last take for Copy, and the take's own latency timeline.
- **`DictationTypingLedger.swift`** (~370 lines) — Pure: Type as I speak's bookkeeping — what's typed, what a new committed text adds,
  whether the field still matches (`LiveTypingFieldReading`), when to stop, and the swap to the cleaned text at key-up.
- **`FocusedFieldLiveTyper.swift`** (~445 lines) — Types committed text into the field while the user speaks: checks the field before
  each addition, pauses on a held modifier and records what went in, and
  `finish(finalText:cleanedText:)` (`LiveTypingOutcome`) at key-up (after a failed swap, and again after the modifier wait right before
  the rest goes in: the field read again, the hard lines and the field's identity
  and caret judged on that fresh read). `LiveTypingFieldAccess`: its key-up reads
  and writes, every addition's write and the read before each addition, `live` or a test's fake field.
- **`DictationCorrectionLearner.swift`** (~384 lines) — Learn from my corrections (off by default): `DictationCorrectionLearner` (pure,
  from OpenWhispr's correctionLearner.js, MIT: the edited region, word substitutions, the checks), `DictationCorrectionWatch` (pure: 30 s
  watch, 0.5 s poll, 1.5 s settle) and `DictationCorrectionWatcher` (reads only that field, never a secure one, private website,
  privacy-blocked app or locked screen; adds learned words to Words to recognize).
- **`DictationCleanupOnThisMac.swift`** (~90 lines) — Cleanup with an Ollama model on this Mac: `DictationCleanupModelChoice`, the
  localhost provider configuration, and the key-down warm-up (empty generate with `keep_alive`, `WarmUpSchedule` at most every 30 s).
- **`DictationSnippets.swift`** (~155 lines) — Spoken snippets: `DictationSnippet`, `DictationSnippetExpander` (pure: one pass, whole
  words, longer phrases first; after cleanup, or the words as heard if cleanup lost a phrase) and `DictationSnippetStore` (JSON in
  Application Support, ≤ 100, a throwaway folder in tests).
- **`DictationTranscriptCleaner.swift`** (~285 lines) — Dictation cleanup with the user's own model or one on this Mac (off by
  default): `DictationToneCategory` (personal chat, work chat, email or other, by bundle ID or web host), the fixed instructions
  (system prompt, never varied, so it caches; design from OpenWhispr, MIT) and the varying user text (words, tone, `<transcript>` tags,
  the rule restated), the request (low effort, `usageCategory .dictation`, ≥ 1,024 output tokens, 5 s + 1 s per 100 words, on this Mac
  15 s + 1 s per 20 words, no retry), and `checkedCleanText` (pure: cut off, blank, said twice, speech dropped or much longer → typed
  as heard, with a note).
- **`FocusedFieldTextInserter.swift`** (~545 lines) — `DictationInsertionPlanner` (pure: the hard lines and the insert → paste → type
  order), `DictationSpacing`, `DictationTarget`, and the inserter (elfhub's own text view, Accessibility insert, paste, typing with line
  breaks as spaces; `insertByTheFirstMethodThatWorks` stops at an unread ⌘V, `DictationInsertionAttempt`, the unread paste's pill text).
- **`DictationPrivacyGate.swift`** (~115 lines) — What the Dictate key may read from a field and whether it may type there, judged by
  the field's owner as well as the app in front (`mayReadOrType`): nothing read from a privacy-blocked app, a private website or a
  browser in front whose page host can't be read (the last two only while "Keep private websites private" is on, which tests pass in
  as `isPrivateWebsiteGuardEnabled`); typing refused only for a privacy-blocked app. Gives the take's text before speech
  (`textBeforeSpeech`), and is asked by the inserter, the live typer and the corrections watch.
- **`ClipboardPasteInserter.swift`** (~320 lines) — Dictation's paste fallback: a current-host, transient, concealed clipboard promise, ⌘V
  for the layout's "v"; read within 1 s it counts as pasted, unread it may still paste (`ClipboardPasteResult`), never typed after
  either; the promise answers every read until 3 s after ⌘V and only then is the clipboard put back (`ClipboardRestoreTiming`, pure);
  no borrowing while those 3 s are open; a generation per paste; the clipboard behind `PasteFallbackClipboard`
  (`SystemPasteFallbackClipboard`), ⌘V and the waits injected for tests.
- **`DictationSettingsViews.swift`** (~725 lines) — Settings › Controls › "Dictate into any app" rows (with "When to type", "Clean up
  with" `DictationCleanupModelPicker`, and `DictationSnippetsRow`), onboarding's Dictate controls, the fn-key warning row, and the menu
  bar panel's `LastDictationRow`.
- **`ClaudeAPI.swift`** (~960 lines) — Claude Messages client (direct with the user's key), SSE streaming, the waiting sub-task's cache keep-alive (`keepPromptCacheWarm(for:)`: the same body with `max_tokens` 0, not streamed, direct only), prompt-cache breakpoints, effort,
  preserved thinking's history check on the models that run it (`modelChecksEditedThinkingHistory`: adaptive thinking with
  `block_binding.prefix_mismatch_behavior` "error" under `thinking-binding-controls-2026-08-01`, direct only; one resend with "drop_block"
  after "bound to a different conversation"; the dropped blocks read from `input_transformations`),
  the web search server tool (direct only, `webSearchToolType`) and the computer toolset (`computer_toolset_20260801`, direct and Claude 5
  models only, members it doesn't carry out switched off in `configs`, `toolset_name` kept on calls and echoed on results, no server-side
  fallback with it), joined `anthropic-beta` values, `AnthropicStreamAccumulator` (text deltas, tool calls — each announced the moment its
  block completes, so screen steps can start early —, verbatim content blocks, usage, stream errors, refusal / fallback handling), TLS
  warmup.
- **`LanguageModelProvider.swift`** (~705 lines) — Provider-agnostic protocol + normalized request/response model (capabilities, content
  blocks incl. `computerToolResult` — a screen step's text, screenshot, error flag and toolset name; each provider puts the image where it
  can, tool definitions/calls, delta stream events, reasoning effort, stop reason, usage), `LanguageModelRetryPolicy` and
  `LanguageModelHTTPStreaming.openStream` (retries before anything streams).; `LanguageModelURLSession.shared` (the one session every model
  request uses; offline fails at once); `LanguageModelProviderError.declined` (a filter stopped the reply before any text);
  `LanguageModelDroppedThinkingBlock` (earlier thinking Claude dropped, and why) and the request's
  `dropsThinkingThatNoLongerMatchesItsHistory`.
- **`AnthropicLanguageModelProvider.swift`** (~29 lines) — Adapts `ClaudeAPI` to `LanguageModelProvider`.
- **`OpenAICompatibleLanguageModelProvider.swift`** (~355 lines) — `/chat/completions` provider (OpenAI, OpenRouter, Groq, Mistral, xAI,
  Ollama, LM Studio, llama.cpp, vLLM…) with tools; `OpenAIStreamAccumulator` stitches streamed tool calls.
- **`GeminiLanguageModelProvider.swift`** (~270 lines) — Gemini `streamGenerateContent` provider with function declarations / calls /
  responses (a turn's function responses first, then the rest in order — a result's screenshot with its label among them).
- **`ProviderConfiguration.swift`** (~245 lines) — One LLM endpoint (kind, base URL, model, vision, tool calling, coordinate convention,
  preset id → `visionProfile` / capabilities); the key rules: `acceptsAPIKey` (a key saved for it is sent; false only for the ChatGPT
  plan and an OpenAI-compatible server on this Mac) and `requiresAPIKey` (readiness; also false on the user's own network,
  `isOnPrivateNetwork`); `LocalModelServerPreset`.
- **`ProviderConfigurationStore.swift`** (~625 lines) — The user's persisted model configs and the active one (read one entry at a time: an
  entry a newer build wrote is kept exactly as stored and nothing is written back until the user changes a model, so a downgrade never
  erases setups); the fallback list through its `LanguageModelFallbackListStore` (`fallbackEntries`, `fallbackEntryChoices`; re-published; a
  removed model leaves the list); every model pick (`primaryConfiguration`, `selection(primary:requirement:…)`, `configurationForNextTurn`,
  quiet spend-limit checks; `spendLimitCheckTellingTheUserAtAStop`, whose stop names its model); the in-memory `cooldownBook`
  (`recordModelFailure` from each provider it builds, `recordModelAnswered`, cleared by a changed setup, key or sign-in) and the switch
  announcements (`noticeForSwitch`, `noticeWhenOnlyCloudFallbacksWereLeft`); builds providers (OpenAI's own API gets
  `max_completion_tokens`, `usesMaxCompletionTokens`; `makeProvider(for:spendLimitEnforcement:)` counts usage, checks spend limits and
  records failures through the static `usageRecordingProvider`); `LocalModelServerDiscovery` (per-kind model detection incl. Anthropic and
  Gemini).
- **`KeychainSecretStore.swift`** (~195 lines) — Keychain wrapper for account keys (`account(forServiceAccountIdentifier:)`), the ChatGPT
  sign-in and the items older builds kept keys in (`account(forProviderID:)`, `ServiceSecretAccount`), with a lock-protected in-memory cache
  (only elfhub writes these items; a failed read is never cached).
- **`ChatGPTPlanSignIn.swift`** (~640 lines) — Pure "Continue with ChatGPT" pieces: endpoints/scopes, PKCE, host id, discovery document,
  `ChatGPTPlanAuthorizationRequest` (authorize URL for first registration vs returning sign-in, callback checks, code-exchange body),
  refresh/revocation bodies and terminal refresh errors, `ChatGPTPlanTokenResponse`, `ChatGPTPlanCredentials` / `ChatGPTPlanRegistration`,
  `ChatGPTPlanIDTokenValidator` (RS256 via a PKCS#1 key built from the JWK).
- **`ChatGPTPlanAccount.swift`** (~530 lines) — `ChatGPTPlanAccount.shared`: sign-in flow, Keychain storage (`ChatGPTPlanAccountStorage`,
  injectable for tests), single-flight token renewal, sign-out with revocation, model list (`ChatGPTPlanModel`), first-sign-in welcome flag.
- **`LoopbackOAuthCallbackListener.swift`** (~225 lines) — One-shot HTTP listener on `127.0.0.1` (port 1455, else any free port) for the
  sign-in callback; callbacks on the main queue.
- **`OpenAIResponsesLanguageModelProvider.swift`** (~500 lines) — Responses API provider for the ChatGPT plan (body rules, namespace tools,
  raw-item replay, 401 → renew once), `ChatGPTPlanUsageError` (a 403 naming no plan error is the plan briefly unavailable, never a refused
  key), `OpenAIResponsesStreamAccumulator`.
- **`LanguageModelFallbackPolicy.swift`** (~475 lines) — `LanguageModelTurnRouting` (an elf's own model when it has a ready one, else the
  active model; a side Elf on the ChatGPT plan keeps it while the fallback list has a ready model for it) and the switch notices:
  `LanguageModelFallbackSwitch`, `LanguageModelSwitchNotice` (banner sentence, pill line, fix button, `restartsTheReply`),
  `LanguageModelSwitchNoticeAction`, `LanguageModelSwitchAnnouncements` (each switch told once, under the model the turn started from,
  until that model answers a turn again; "Back on …" only for it) and
  `LanguageModelSwitchChatNotice`.
- **`LanguageModelFallbackReason.swift`** (~190 lines) — `LanguageModelFallbackReason.forFailure` (which failures let a fallback answer),
  `allowsRestart(afterSomethingStreamed:)`, `LanguageModelFallbackReasonKind`, `LanguageModelOutageKind`, `LanguageModelCooldown` and the
  in-memory `LanguageModelCooldownBook` (5 minutes, an hour, or until the setup changes; a plan problem cools every ChatGPT plan model).
- **`LanguageModelFallbackChain.swift`** (~295 lines) — `LanguageModelFallbackChain.select` (pure: the primary, then the fallback list in
  order; ready models before cooling ones and a signed-out plan primary; quiet spend-limit checks; the first stop stands when every model
  left is at a limit; the cloud tick judged against `privacyOriginConfiguration` when given), `LanguageModelFallbackEntry` (up to 3; the
  tick that lets a cloud model answer for one on this Mac or the network), `LanguageModelWorkRequirement`, `LanguageModelPassOverReason`,
  `LanguageModelPassedOver`, `LanguageModelSelection` and `ProviderConfiguration.keepsRequestsOffTheInternet`.
- **`LanguageModelFallbackListStore.swift`** (~140 lines) — The user's fallback list (`languageModelFallbackList`, JSON in UserDefaults;
  a throwaway suite in the test host): add (up to 3, each model once), remove, move, the cloud tick, dropping removed models; today's
  ChatGPT-plan fallback becomes entry 1 once; entry 1 is mirrored to `languageModelFallbackProviderID` for an older build; elements it
  can't read are skipped, a value that isn't a list is never written over until the user adds a model; the old plan pause keys go at launch.
- **`LanguageModelFallbackListSection.swift`** (~185 lines) — Settings › Models › Language model's "If it can't answer, use…": the
  numbered rows with Try earlier / Try later / Remove, the cloud tick under a cloud entry, "Add a fallback"; `LanguageModelFallbackListRows`
  (pure: a row's detail, when the tick shows, the Add menu's help).
- **`ChatGPTPlanViews.swift`** (~490 lines) — `ChatGPTPlanEditor` (the plan's editor, opened from the Add a model sheet or its row; its
  fallbacks are the shared list, one line points there), `finishesChatGPTPlanSignIn` (finishes a sign-in and shows the welcome wherever
  the language model layer is), `ContinueWithChatGPTButton`, `ChatGPTPlanWelcomeSheet`.
- **`ModelProviderLists.swift`** (~490 lines) — Pure: what each Models layer lists and offers to add — `ModelProviderAddGroup` (ChatGPT plan
  / cloud / this Mac), `LanguageModelAddChoice` (title, one-line summary and search aliases for the Add a model search; Ollama opens
  downloads) and `LanguageModelAddChoices` (the groups, with Custom URL kept apart so the sheet pins it first; `cooldownBadgeText`),
  `TextToSpeechProviderList` / `SpeechToTextProviderList` (rows built from saved keys, endpoints and downloads — no new storage; names from
  the endpoint; removing the one in use falls back to Apple; which endpoint an Add replaces) and their `…AddChoice` tiles.
- **`ModelProviderListComponents.swift`** (~300 lines) — The shared look of every Models layer: `ModelProviderRow` (radio, In use with a
  blue edge, badges, edit, remove), `ModelProviderAddButton`, `ModelProviderPresetTile` / `ModelProviderPresetGroup` /
  `ModelProviderAddPicker` (the Add grid), `ModelProviderEditorPanel` (inline editor with header, Done / Cancel).
- **`ProviderSettingsView.swift`** (~225 lines) — Language-model layer UI: configured models as `ModelProviderRow`s (in use / sees screen /
  needs key or sign-in / cooling down after a failure; "on this Mac", "on your network" or "cloud") and their removal, "Add a model"
  and "Custom URL…" (both open `AddLanguageModelSheet`, the second at Connect), the pencil opening the sheet on the model step (the
  ChatGPT plan's opens its panel), and the inline ChatGPT plan (`ChatGPTPlanEditor`) and Ollama download panels the sheet's rows open
  (Ollama's "add a model you already have manually" opens the sheet for Ollama).
- **`ModelEndpointAddress.swift`** (~340 lines) — Pure: `ModelEndpointAddress` cleans what's typed or pasted as a model address (quotes,
  spaces, a query, no scheme — http for localhost, `.local` and private-network IPs, else https —, a pasted `/chat/completions`,
  `/v1/messages` or Gemini `/models…`), the base URLs to try (`candidateBaseURLs`: a bare host also tries `/v1`), the likely format from the
  host, address or not (`looksLikeAddress`), the host, and whether it's on the user's own network (`isOnPrivateNetwork`,
  `isPrivateNetworkIPv4Address`: 10/8, 172.16/12, 192.168/16; `isKeyOptionalForSpeech`: this Mac or that network;
  `whereAnEndpointRuns`: "on this Mac" / "on your network" / "cloud"); `ModelEndpointListing` (`ModelEndpointListingAttempt` →
  `ModelEndpointListingDecision`) decides what a sheet's model lists add up to;
  `ModelConnectionProblem` turns a failed request into a full sentence (a
  rejected key or 429 with the service's own message, a 404 with the service's JSON message or else "most end in /v1", a server not
  reached, an invalid address, "Add its API key." for a missing Claude or Gemini key).
- **`AddLanguageModelSearch.swift`** (~295 lines) — Pure: Add a model's one search box. `ServiceKeyRecognizer` (a pasted key's service from
  its prefix alone, longest first; `crsr_` is a Cursor / Grok Build agent key, not a model key; a bare `sk-` stays unknown but
  `looksLikeUnrecognizedKey`), `ServiceKeyNotice` (the one-line notes about a key, never containing it: where a non-model key belongs,
  "This looks like an API key — choose its provider.", and under Connect's key field "This looks like a <service> key." for another
  known service's key than the address's), `ModelSubscriptionNote` / `ModelSubscriptionAdvice` (one line when the search names a plan,
  matched as whole words: Cursor / Grok Build, Claude Pro, Google AI, ChatGPT, Copilot, with the choices that work here),
  `ChatModelListFilter` (drops speech, image, embedding and safety models from a list, never down to nothing), `LanguageModelAddSearch`
  (a pasted address → a "use this" row then the choices it matches; a pasted key → a "use this" row, never carrying the key in its id; a
  generic key → the note over every choice; a plan → its recommended choices, then other matches, then Custom URL; a name → title, alias,
  then summary matches, Custom URL first when it matches and last otherwise; Grok and Groq told apart).
- **`ModelCapabilityCheck.swift`** (~220 lines) — `ModelCapabilityChecker`: when a new or changed OpenAI-compatible model is saved, three
  tiny requests to the user's chosen service (a one-word answer, a `report_ready` tool call, a 64×64 square in a colour picked per check,
  `ModelCapabilityProbeColour`: red, green, blue, yellow, orange or purple, only its name counts) set "uses tools" and "sees your screen";
  4096 output tokens each, for reasoning models; a failed answer is thrown for the user to read, a failed tool or image probe means "no",
  a probe cut off at the token limit before it passed is inconclusive (nil in `ModelCapabilityCheckResult`), and a cancel always ends the
  check (`URLError.cancelled` included). Claude and Gemini are never checked. The provider factory and the colour are injected, for tests.
- **`AddLanguageModelDraft.swift`** (~320 lines) — Pure state of the Add a model sheet: `AddLanguageModelStep` (Choose → Connect → Pick a
  model) and `AddLanguageModelDraft` — starting points (choosing, a preset with an optional pasted key, a custom address, a pasted address
  that opens its catalog provider, editing a saved model on the model step; `showsAddressField` decided at the start, true for a saved
  cloud provider moved to another host), `applyAddressInput` (a custom address takes its host as the name until the user names it, and
  its format — with that format's capability defaults — only until one is chosen, `hasUserChosenAPIFormat`, true when editing),
  `chooseAPIFormat`, the key rules (`showsKeyField`, `isKeyOptional`, `showsOptionalKeyCaption`, `keyAccountKind`, `keyForRequests`,
  `keyToSave`, `showsKeyFieldOnPickModelStep`, `typedKeyNotice`), the base URLs to list, `applyDetectedModels` (keeps the address that
  answered, chat models only, never picks a model), `applyCapabilityCheckResult` (an inconclusive capability keeps its value), and whether
  Continue and Save are possible and Save runs the capability check (a new model, or a changed model or address).
- **`AddSpeechEndpointDraft.swift`** (~320 lines) — Pure logic of adding a custom speech-to-text or voice endpoint: `SpeechEndpointLayer`
  (its account slot, the sheet's adding title, the endpoint's row title), `SpeechEndpointAddress` (the model-address cleanup minus a pasted
  `/audio/transcriptions|translations|speech`), `SpeechModelListFilter` (a layer's own models, never OpenAI's retired ones),
  `AddSpeechEndpointDraft` (steps Connect → Pick a model, presets, editing, the key rule, the key requests send and the note when a saved
  key hides a typed one, "Replaces <endpoint>.", a model the list lacks kept in the typed field, saving a typed key once, and
  `SpeechEndpointSettingsToSave`) and `SpeechEndpointModelLookup` (asks each candidate address, stops once cancelled, then
  `ModelEndpointListing.decision`).
- **`AddSpeechEndpointSheet.swift`** (~590 lines) — The speech and voice endpoint sheet (`AddSpeechEndpointSheetRequest`,
  `AddSpeechEndpointSheet`: title "Add speech recognition" / "Add a voice" / "Edit <endpoint>", Cancel, footer, every request), as Add a
  model: Connect (`AddSpeechEndpointConnectStepFields`: "Replaces <endpoint>." when adding over a set-up slot, the local-server hint, the
  address, its key right under it — a plain field until the address has a host, then `AccountKeyPicker` —; Continue lists models through
  `SpeechEndpointModelLookup`) → Pick a model (`AddSpeechEndpointPickModelStepFields`: address · key ending with Change, radio rows with a
  filter over 8, "Not listed? Type its ID", a voice's name). Add / Save saves a typed key (a Keychain refusal shown, the sheet stays), the
  settings and the slot's account, and makes a new endpoint the layer's choice. Network only on Continue and, when editing, one silent
  listing on opening; Cancel and Esc stop the request before closing.
- **`AddLanguageModelSheet.swift`** (~1215 lines) — The Add a model sheet (`AddLanguageModelSheetRequest`, `AddLanguageModelSheet`: state,
  header with Back / Cancel, footer, every request), a step per private view (its model row and labeled field are shared with
  `AddSpeechEndpointSheet`). Choose (`AddLanguageModelChooseStep`): "Search, or paste a URL
  or key", Custom URL pinned first, then Your ChatGPT plan / Cloud / On this Mac with "key saved" badges; pasted address and key rows; a
  Cursor / Grok Build or ElevenLabs key says where it belongs. Connect (`AddLanguageModelConnectStepFields`): the preset's hint; a custom,
  on-this-Mac or moved address with its key right under it (`AddLanguageModelKeyField`: a plain key field until the address has a host,
  then `AccountKeyPicker` for its service or host, optional on the user's network; no key when the model takes none — `acceptsAPIKey`
  false, an OpenAI-compatible server on this Mac —, as in chats; one line on what a typed key is); a cloud provider's key; Continue lists
  models at each candidate base URL with the typed or saved key and lets `ModelEndpointListing` decide, else shows the full,
  selectable problem and "Type the model ID instead". Pick a model (`AddLanguageModelPickModelStepFields`): "service · key …a1b2" with
  Change, the key field when the chosen format needs a key and none resolves, a filter over 8 models, radio rows (≤ 260 pt), "Not
  listed? Type its ID", Advanced (name, sees your screen, uses tools, API format, address, screen coordinates). Add model / Save runs the
  capability check with its stage, saves through
  `ProviderConfigurationStore.upsert(_:apiKey:)` (a Keychain refusal shown, the sheet stays), makes a new model the one in use, shows "Works
  · uses tools · sees your screen" for a second and closes; a failed check offers "Save anyway". Network only on Continue / Add model / Save
  and, when editing, one silent model-list fetch on opening; closing the sheet cancels any request.
- **`ChatScreenshotViews.swift`** (~315 lines) — Saved screenshots in chat: off-main image loading, `ScreenshotWithGuidanceView` (marks
  redrawn at display size, scaled to fit), `CollapsibleScreenshotRow`, `ScreenshotViewerSheet` (Original / With marks).
- **`Notepad.swift`** (~245 lines) — Pure notepad model: `NotepadTagParser` (`[NOTEPAD:...]` / `[NOTEPAD_LINE:...]`), `SavedNotepad`
  (plain-text and markdown copies, history text), `NotepadBlock` (markdown lines → headings, lists, quotes, code, rules).
- **`NotepadViews.swift`** (~430 lines) — `NotepadContentView` (rendered, selectable lines; numbered steps as outlined circles in the
  notepad's own style, "1." text in the `.chatReply` style that draws chat replies; links open only http(s)/mailto), `NotepadCopyButton`
  (Copy / Copy as Markdown), `FloatingNotepadView` (the window's content: exactly the card — close, title, copy, scrolling lines),
  `SavedNotepadCard` (the notepad in chat).
- **`ReplyCard.swift`** (~1,430 lines) — Reply cards, no UI: `ReplyCardKind` (plan, checklist, table, chart, files, question,
  source, image; fence names `elfhub-<kind>`, the voice's short mention by `ReplyCardPlace` (`place(forCardOfKind:)`: on screen only
  for `isShownOnScreen` kinds), display names and symbols), `ReplyCardScalar` (a cell, heading or
  label kept as its JSON type), the `Codable` card structs (optional item ids) and `ReplyCard` (`{"kind", "card"}`, `plainText`
  for Copy with quoted tab-separated cells), `ReplyCardWriter` (a card back to its fenced block, one canonical JSON line),
  `ReplyCardLimits` (incl. nesting depth 32, chart values ±1e15), `ReplyCardParser` (a reply → `IdentifiedReplyMarkdownSegment`s
  named by start line and kind; malformed, partial, too-deep or over-limit cards become plain code; `closedCardBlocks` →
  `ClosedReplyCardBlock`s for the voice's decision; `textWithCardsAsMentions` for the chat-title request), `ReplyCardFileLocator`
  (built from the speaking Elf and the chat's `ReplyCardChatAttachment`s, named `attachment:<name>`, exact and unique; asks `ElfHome`; `reachableImage(forCardPath:)` →
  `ReplyCardReachableImage` with its file version, `ReplyCardImageOrigin`, `originDescription` and real `displayPath`),
  `ReplyCardPictureDecoder` (raster types only, ≤ 100 MP from the header, no ImageIO caching, thumbnails kept per file version),
  `ReplyCardChecklist`'s `togglingItem(atIndex:)`,
  `ReplyCardSourceLink` (only http(s) opens, on click; the host shown whole in punycode) and `ReplyCardSegmentsCache` (a reply
  parsed once per message and text version). Shared by chat replies and cards on screen (S4), result pages (W2) later.
- **`ReplyCardViews.swift`** (~725 lines) — `ReplyMarkdownWithCardsView` (a reply's parsed segments, keyed by their stable names:
  markdown through `NotepadContentView` with its cards in place), `ReplyCardView` (the frame, title and Copy menu),
  `ReplyCardContentView` (a card's content without frame, shared with cards on screen; tickable checklist boxes when given
  `onToggleChecklistItem`), `ReplyCardText` (the Elf's words, the only selectable text) and one view per kind (ticks, a `Grid`
  table, a Swift Charts bar or line chart in the non-blue reply chart tokens, file rows checked when shown and again at each
  click, the display-only question, sources as title, whole ASCII host and cut path, with Open; a picture read off the main thread
  through `ReplyCardFileLocator` (cancelled when the view goes) and drawn from `ReplyCardPictureDecoder`'s thumbnail of at most
  1200 px, with where it came from whole and its real path cut in the middle).
- **`ScreenCards.swift`** (~385 lines) — Cards on screen (S4), no windows: `ScreenReplyCard` (the event's payload, with its
  reply and place in it, `ScreenReplyCardOfReply`), `ReplyCardScreenRevealer` (the presenter's helper: nothing after a stop),
  `ScreenCardStack` (open cards and frames: open with the cap of 3, oldest closed first; move, resize from the top edge, tick,
  close, close all; Esc closes all but a checklist the user is working through, `hasCardsEscapeCloses`), `ScreenCardPlacement`
  (pure: right edge from the top, beside the notepad and other cards, next column, cascade) and `ScreenCardsController` (applies
  `.replyCardShownOnScreen` once per card of a reply, Esc's `.allGuidanceDismissed` / `.screenCardsDismissedOnEscape`, and hides
  cards between `.computerUseRunStarted` and `.computerUseRunFinished`; nothing else closes or moves a card).
- **`ScreenCardPanelManager.swift`** (~435 lines) — The cards' windows, following the controller's stack: notepad-style
  `NotepadPanel`s (`makeCardPanel`: exactly the card, key only when needed, system shadow, all Spaces, no window animation,
  `ScreenCardPanelStyle`), ordered out while the screen agent runs, header drag, moves by the system recorded,
  `FloatingScreenCardView` (close, title, Copy, `ReplyCardContentView`, height from content).
- **`NotepadPanelManager.swift`** (~315 lines) — The floating notepad `NSPanel` (exactly the card, with the system's shadow) driven by
  `.notepadOpened` / `.notepadLineWritten`; closing and the header drag; `NotepadWindowPlacement` (pure: opening place and growth);
  `NotepadPanel` and `FirstClickHostingView`, shared with cards on screen; `notepadWindowFrame` (cards open beside it).
- **`UserScreenInk.swift`** (~350 lines) — Drawing on screen while holding push-to-talk: `UserInkStroke`, `UserScreenInkRecorder` (active
  mouse tap while the keys are held), `UserInkScreenshotRenderer` (burns ink into the sent screenshot), `UserInkDescriber` (circle / line /
  spot note in model coordinates).
- **`SavedScreenGuidance.swift`** (~170 lines) — A reply's pointer and marks (`SavedScreenGuidance`) and the user's own drawing
  (`SavedUserInk`) saved as display-local vector data — never a second image — and rebuilt for the overlay's views;
  `displayLocalShape` (also used by lessons).
- **`SavedLesson.swift`** (~675 lines) — Lessons (Show S5): `SavedLesson` / `SavedLessonMark` / `SavedLessonSentence` (what's kept,
  with its title, app and pin — an older lesson decodes as pinned; decoding accepts only `SavedLessonFileNames`), `SavedLessonLimits`
  and `SavedLessonCaps` (12 MB a lesson, 200 MB and 100 lessons in all), `SavedLessonTextTiming`, the
  held material (`ReplyLessonScreen` with its app, `ReplySpeechRecording` with chained finished handlers, `LessonSentenceMaterial`,
  `ReplyLessonMaterial` with its title), `SavedLessonKeeper`
  (masks again, compacts audio, caps) and `SavedLessonAudioCompressor` (AVFoundation, measured in memory: compressed audio kept, WAV →
  raw AAC only while chats are saved, ADTS recognised, file type hints, leftover work folders removed at launch).
- **`SavedLessonReplay.swift`** (~460 lines) — `LessonFileReading` and `SavedLessonFiles` (a lesson's own files, read once),
  `SavedLessonReplayTimeline` (the stored sentences through `ScreenMarkTimeline`), `LessonAudioClip` / `LessonReplayAudioOutput`
  (`AVAudioPlayer` from the stored bytes, next clip prepared, finish reported), `SavedLessonReplayCoordinator` (one replay at a time)
  and `SavedLessonReplayPlayer` (play / pause / stop, sentences moving on when their time and clip are both done, run identifier).
  No model, voice or network.
- **`SavedLessonViews.swift`** (~480 lines) — `KeepLessonRow` ("Keep as lesson" and why it couldn't be kept, while lessons aren't
  kept automatically), `KeptLessonRow` (Replay lesson / Hide lesson, Pin / Unpin), `PlayTheOriginalLessonRow` and
  `SavedLessonReplayCard` (the replay inside the reply from its `SavedLessonFiles`, readable labels, with Remove on its own reply
  only; starts on a request only once its window is visible; stopped when its window hides, `WindowHiddenObserver`).
- **`SavedLessonIndex.swift`** (~275 lines) — Bringing lessons back: `SavedLessonCatalogEntry`, `SavedLessonUse` (a reply's replay
  or build-on, saved on it), `SavedLessonSpace` (which unpinned lessons make room, oldest first), `SavedLessonIndex` (titles from the
  user's own words, word-overlap matching with same-app ranking, at most 3, and the fenced prompt section of ids, titles, apps and
  dates), `LessonUseForTurn` and `LessonTool` (`lesson(id, mode)`: replay records it, build_on returns the Elf's own earlier words
  fenced and marks the turn `.file`). No model, voice or network.
- **`TextChatViewModel+Lessons.swift`** (~675 lines) — `ReplyLessonOffer`, `ReplyLessonCard` / `ReplyLessonCardKey`,
  `ReplyLessonLink`; holding the last five replies' material and keeping it automatically once its voice is said through (switch on;
  never a stopped reply) or on the press (pinned), one at a time (chat still in the store, measure off the main actor, caps and the
  in-memory cap, store the new files, then drop the oldest unpinned lessons' files and records in place, record on the reply; a
  failed measure or write drops nothing; automatic failures silent), Pin / Unpin in place, the lesson catalog per Elf, replay
  cards shown and started on request (a replayed lesson once the reply's voice is said through, bringing the main window forward on
  its chat through `LessonReplayWindowPresenting` unless the turn read outside content), dropping all on Delete all chats, removing a
  lesson, and `ChatLessonFileReader`.
- **`TextChatView.swift`** (~3,150 lines) — `TextChatViewModel` (the selected Elf's stream window, exchange recording for typed and voice
  turns into the answering Elf's stream, the turn's safety mark on its question and reply and on the session
  (`markTurnReadOutsideContent`, `currentSessionHasReadOutsideContent`), the main Elf's sessions for memory,
  the chat a Shortcut's run reports in (`conversationIdentifierForShortcutRun`, `recordShortcutRunStarted`),
  a Services quote placed in the composer, unsent, and a message sent with it marked as outside content (`OutgoingChatMessage`),
  What's new's Try it example placed the same way as plain words, unsent (`placeExampleInComposer`),
  delete a message, clear history, the spend-limit notice and when it's replaced or taken down, the model switch notice and
  its button), the chat UI (model-setup banner in the main window,
  `LanguageModelSwitchNoticeBanner` above the chat whose turn switched, `SpendLimitNoticeBanner` above any open chat),
  spoken-question markers, a reply's lesson section (Keep as lesson or the
  replay card) and collapsible saved-screenshot rows with the in-app
  viewer sheet; the composer's attachments (pending files, sending them with the question, delivery notes, re-attaching on Try again).
- **`TextChatWindowManager.swift`** (~53 lines) — Owns the compact chat `NSWindow`, sharing the app's single `TextChatViewModel`.
- **`SpeechSynthesisProvider.swift`** (~450 lines) — `SpeechOutputMode`, `ElfSpeechChoice` (an elf's own voice or main's),
  `SpeechSynthesisEndpointPreset`, `OpenAICompatibleSpeechSettings`, `SystemVoiceSettings`, prepare/play speech providers
  (`NetworkAudioSpeechSynthesisProvider`, on-device `AVSpeechSynthesizer`, which counts each sentence's characters as free usage),
  `CompanionEarcon`.
- **`SystemVoiceChooser.swift`** (~545 lines) — The Apple voice chooser: `SystemVoiceOption` / `SystemVoiceCatalog` (installed voices for
  the user's language, most natural → standard → novelty (hidden unless asked), one entry per name and region, search, selected voice always
  listed), `SystemVoicePreviewPlayer` (per-voice sample), and `SystemVoiceChooserSheet` (refreshes when voices finish downloading).
- **`Elf.swift`** (~300 lines) — `Elf`, `ElfConfiguration` (elf.json: identity incl. aliases, behaviour, preferred models; tolerant
  decoding) and the per-Mac `ElfLocalSettings` / `ElfVoiceSelection`.
- **`ElfSkill.swift`** (~300 lines) — `ElfSkill` in the agentskills.io / Hermes `skills/<slug>/SKILL.md` layout, `SkillFrontmatterParser`
  (the YAML subset skills use: plain, quoted and `>`/`|` block values; unknown keys kept verbatim), slugs, and `ElfLegacySkillMigration` for
  phase-1 single-file skills.
- **`ElfNameRules.swift`** (~165 lines) — Pure elf-name rules (`ElfNameProblem`: empty, over 32 characters, `[ ] :`, reserved words like
  main/everyone, duplicates ignoring case and accents, whole-word prefix of another name = warning), `namesInUse` (every other elf's name
  and aliases), `cleanedAliases` (at most `maximumAliasCount` = 5), `normalizedEmoji` (first emoji only) and `uniqueIdentifier` (folder id
  from the name, `-2`, `-3`…, never `main`).
- **`ElfHome.swift`** (~955 lines) — The elf's home folder: layout, starter soul/profile, reading and writing elf.json, soul, profile and
  skills, size caps, `resolvedURLInsideHome`; `replyCardFile(forCardPath:)` (and `insideFolder:` for attachments) — whether a reply
  card's file may be reached now and whether it opens or is only shown in Finder (`ElfHomeReplyCardFile`); `elfPage(forPath:)` — an
  .html page that may open in elfhub's sandbox and what it may load (its folder, or only itself at the top of the Elf's folder).
- **`ElfPage.swift`** (~305 lines) — Pages an Elf makes, no UI and no WebKit: `ElfPageLocation` (the page, its path, whether it
  serves its whole folder), `ElfPageLink` (a reply's bare-path link to a page), `ElfPageAddress` (the private `elfhub-page://`
  scheme, a random token per window), `ElfPageFileServer` (which file each request may read: inside the folder, no link anywhere in
  the path, one hard link, no hidden name; the Content-Security-Policy every answer carries; an earlier version's HTML from memory),
  `ElfPageContentRules` (the rule list: block everything, then the private scheme and data:/blob: images, fonts and media),
  `ElfPageNavigationPolicy` (`ElfPageNavigationDecision`: allow, refuse, offer a clicked web link to the browser) and
  `ElfPageUserClickCheck` (a link counts as the user's click only within 1 s of a real mouse-down).
- **`ElfPageSandboxView.swift`** (~315 lines) — `ElfPageSandbox` (compiles the content rules, makes the configuration: non-persistent
  data with a dead loopback proxy, the page's scheme handler, the rules, WebRTC off by WebKit's private preference and the
  peer-connection and share removal script, Safe Browsing off; sweeps temporary leftovers at launch), `ElfPageSchemeHandler` (answers
  `elfhub-page://` from `ElfPageFileServer`), `ElfPageWebViewDelegate` (every navigation by the policy; no windows, file pickers,
  camera or microphone), `ElfPageWebView` (notes the last mouse-down) and `ElfPageSandboxView`.
- **`ElfPageWindow.swift`** (~475 lines) — `ElfPageWindowPresenter` (one window per page), `ElfPageWindowModel` (loads the current
  page or an earlier version in a fresh web view with a fresh token, reloads on the Elf's changes, reads versions only when the
  list opens, Save as PDF, Show in Finder, the offered web address) and `ElfPageWindowView` (the bar with the path, Versions (a
  popover list, `ElfPageVersionsList`), Save as PDF, Show in Finder; the "Open in browser" bar).
- **`ElfManager.swift`** (~285 lines) — The roster of Elfs (`Elfs`: main first, then by name; every visible folder in `Elfs/` is an elf;
  `reloadRoster`; `mainElf`), `createElf` / `renameElf` / `deleteElf` (names checked with `ElfNameRules`; main can't be deleted; deleted
  Elfs go to the Trash; every new Elf gets a starter user.md), `ElfManagerError`, and an Elf's prompt (`promptContext(for:)`, its own
  home, the main Elf's by default, read off the main actor).
- **`ElfPromptAssembler.swift`** (~330 lines) — The elf's part of every system prompt per role (`ElfPromptRole`: `.foreground`, any
  Elf the user picked to talk to, and a background worker with its task): `ElfPromptAssembler.elfSections` (identity → soul → the
  user's settings → its own notes about the user (its user.md) → skills index + bodies → own notes index (50) → hand-off rule
  (`foregroundHandOffRule` / `…WithItsWebOff` (+ `followUpRule`), `…WithTaskTags`, `…WithoutTools`: answer from what it knows, hand
  the web, several files or many steps to a background copy of itself with start_background_task, then stop; a worker with folders and
  the web, `webOrFoldersRuleForWorkers`) → `writingRules` → `screenContentSafetyRule`) and `ElfPromptContext` (the data, read from a
  home with `reading(home:role:)`).
- **`ElfChangeLog.swift`** (~635 lines) — Every change an elf's tools make — in its folder, or (by absolute path) in a folder the user
  granted, never inside elfhub's own data — made and recorded (hub edits and imports can use it later): `.elfhub/changes.jsonl`
  (`ElfChangeLogEntry`: create / modify / delete / rename / revert, origin, what influenced it — screen, file, web) plus content-addressed
  backups in `.elfhub/change-backups/<sha256>` (none for a credentials file, judged where a link lands, nor a command's output,
  `keepsNoUndoCopy` / `NoUndoCopyReason`, which can't be undone; a rename to a credentials name and the launch purge,
  `purgeUndoCopiesOfCredentialsFiles`, drop older copies); `undo` (refused
  when the file changed since unless forced; an undo can be undone); `prune`
  (500 entries, 30 days, 20 MB, but never a change from the last day); `didRecordChangeNotification` after each recorded change (the Elf's
  folder and the changed paths), which a task's result page view follows.
- **`ElfToolRegistry.swift`** (~510 lines) — `ElfTool` (definition, group, whether its result feeds back, availability per role, `run` →
  `ElfToolOutcome`), `ElfToolContext` (elf, change log, origin, the user's words, what the elf has read this turn, whether an earlier turn
  of the chat read outside content, the one task whose report is all the prompt read and whether a tool read more since,
  `outsideContentIsOnlyTheReport(ofTask:)`), `ElfToolsThatOnlyRead` (the allow list of tools a turn may call and still restart on the next model;
  any other tool, and the kit tool running a command, counts as changing something), `ElfTurnEffectLedger`
  (every file change of the turn, reported as it happens so an Esc-stopped reply still shows it; a restarted turn doesn't repeat writes or
  task assignments; whether the turn called a tool that may change something, recorded as each call starts; which files' content the
  turn or run has seen, by SHA-256, for read before replace — reads count from the next model round, `promotePendingReads`),
  `ElfToolRegistry` and `SkillSaveRequest` (did the user's own words ask to save a skill).
- **`ElfFileTools.swift`** (~550 lines) — The elf's tools on its own folder: `list_files`, `read_file` (pages of 20,000 characters; marks
  the turn as file-influenced), `write_file` / `delete_file` / `rename_file` (only files/…, never user.md, which the file tools read only;
  through the change log; a background session changes an existing file only after seeing its current content in an earlier round
  of that run, `refusalToChangeAFileNotSeenInThisRun`, also used by `write_user_file`; a non-text file read is recorded so it can be
  moved), `load_skill`, `save_skill` (only when the user asked and it learns skills; a session updates a skill only after loading it).
- **`ElfAgentLoop.swift`** (~1,055 lines) — Lets the model use its tools within one turn: runs the elf's tool calls (`hand_to_screen_agent`
  among them in action mode) and feeds results back for another round, hands a run's screen calls to its `ComputerUseStepExecutor` (only the
  screen agent's run has one; Elf turns and background workers pass none) — each one starting as soon as the provider announces it complete
  while the reply still streams (`LanguageModelStreamEvent.toolCallCompleted`, `StreamedComputerUseRound`: in order, never on the last
  round, stopped from any thread by the turn's cancellation and on every early way out of the round; a call to a run-ending tool
  (`runEndingToolNames`, the screen agent's `report_back`) closes the round with `closeToNewSteps`, so no step announced after it starts) —
  (results with screenshots fed back; the user stopping ends it at once; the guard's stop is written into the last step's result, so the
  summing-up round adds nothing to the conversation, which only ever grows — even when a reminder round follows; a `hand_to_screen_agent`
  call in the last round, with no round left to read its report, is answered "no room left to read a report this turn; …" without starting
  the screen agent; when a tool ends the run, steps that started while the reply arrived finish and count, through
  `finishRound(looksAtTheScreen: false)` with no screenshot after them, and the round's other screen calls never run; the result counts
  those and says whether a started one failed), offers the model's own web search (`providerWebSearch`: the user picked it in Settings ›
  Tools and capabilities, web on, a model that has it, replacing the stand-in web_search, no user folders in the run unless the elf allows
  both; decided once per run so the tools never change mid-turn; a search it ran counts as using the web and its results may be opened with
  fetch_page), sends a turn the server paused back to continue, collects guidance calls from every round (answered "shown"; all dropped when
  a tool's outcome `invalidatesEarlierGuidance`, that round's answered "not shown", `guidanceWasInvalidated`; before the Elf saw any
  screenshot, `reasonGuidanceIsNotShown` returning the look-first reason, they're answered "not shown: look at the screen first
  (look_at_screen)", never drawn, and get another round; with marks off after a hand-over, the marks-off reason, with no extra round; a
  `look_at_screen` in the last round isn't taken), sends a tool outcome with an
  image as `.computerToolResult` without a toolset name, stops when it has answered and needs no result, caps rounds (main 3) with "answer
  now" on the last — `lastRoundInstruction`, the screen agent's "report now" — (the only text added for one round, since none follows it),
  checks cancellation before every round and tool.
- **`ElfToolTags.swift`** (~210 lines) — For models without tool calling: `[FILE:path]…[/FILE]`, `[DELETE_FILE:path]`,
  `[SKILL:name]…[/SKILL]` (only when asked) parsed into the same tool calls (`ElfToolTags`, `ElfTagInvocation`; tags inside notepad lines
  don't count), their prompt instructions, `ElfPromptBudget` (the newest notes preloaded into the prompt, 6,000 characters), and
  `lineWhenAHandOffIsRefused` (a refused `[BACKGROUND_TASK:…]`'s reason in plain words for the reply).
- **`ScreenAgent.swift`** (~855 lines) — The screen agent. The hand-over, pure: `ScreenAgentSubtask` (task, context from the Elf,
  done-when; read from the tool's JSON, trimmed and cut to 2,000 / 4,000 / 500 characters, nil without a task) and `ScreenAgentReport`
  (status, update, findings, steps taken, how it ended, steps left, and hand-overs left once `ScreenWorkForTurn` sets them; cut to 600
  / 1,500 characters and 40 listed steps, each step name to 80 and the ending's reason to 300 characters with « » swapped for plain
  quotes; `textForElf` quotes what the agent read on screen as information, never instructions; `closesScreenWorkForThisTurn` after a
  stop or a step that is the user's). The runner: `ScreenAgentPrompt` (the system prompt from app-owned text only — what it is,
  coordinates, the step-by-step rules without speaking, the same for every sub-task (`stepByStepRules`, private to it), the sub-task's
  scope, the report contract, `reportBackAloneRule` (report_back alone in its reply, after the last step's result), the screen-text
  safety rule; never the Elf's name, soul or notes — the first message: sub-task, what the Elf knows, done when, the budget line (its
  steps, the request's active time and waiting left), the controls list, with the first screenshot; `reportReminder` for a model that
  only talks, `reportNowInstruction` on its last allowed round) and `ScreenAgentRunner.runSubtask` (a fresh conversation per sub-task:
  `ElfAgentLoop` with a new `ComputerUseSession`, the computer toolset or `perform_screen_action`, `open_app_or_website`, `read_page`,
  `click_element` and its own `report_back` tool (`ElfToolGroup.screen`, ends the run; an unknown status counts as partly done), with
  `remember` and `update_plan` (`ScreenAgentWorkingNotes`; kept facts join the findings on every ending), medium
  effort, counted as screen work, never spoken; the report from the session's ending first — Esc or a no → stopped by the user, a step
  that's theirs → their step with its reason — then report_back (out of steps when the guard ended the run; when screen calls sent with
  it never ran or a started one failed — `ElfAgentLoopResult.screenCallsNotCarriedOut` / `screenStepFailedInEndingRound` — done becomes
  partly done and the update says so, with no extra request), else partly done with the reply text; the session shares the request's
  budget, and its loop stops at the request's deadline (`ElfAgentLoopBudget`) as out of steps, "this request's time ran out"; a failing
  model becomes a report, only cancellation throws; `ScreenAgentRunResult` adds the record's step lines, apps, the step left waiting
  for approval, whether it tried to act, whether the Mac sleeping or locking ended it, and `fallbackReasonOfModelFailure` when another
  model could take over after the failure, never at a spend limit). With recording on (`recordsRunTraces`, a
  `ComputerUseRunTraceIdentity`) it makes the sub-task's `ComputerUseRunTraceRecorder`, feeds it each round's words and finishes the
  trace with the report's ending (also on Esc).
- **`ScreenAgentWorkingNotes.swift`** (~170 lines) — The screen agent's notes for one long sub-task, in memory only:
  `ScreenAgentWorkingNotes` (facts ≤ 30 × 300 characters, personal numbers hidden; a plan of ≤ 20 `ScreenAgentPlanStep`s, todo / doing /
  done, replaced whole; `findingsAddingFacts(to:)` puts the newest facts that fit after the agent's findings within 1,500 characters),
  `ScreenAgentWorkingNotesRecord` and its two tools, `ScreenAgentRememberTool` (`remember`) and `ScreenAgentUpdatePlanTool`
  (`update_plan`) — not steps, never the Elf's memory.
- **`PausedScreenAgentRun.swift`** (~115 lines) — Screen work paused rather than ended: `ScreenAgentPauseReason` (user took over,
  approval timed out, out of steps, out of time; the others are named but unused), `PausedScreenAgentRun` (the sub-task, its whole
  conversation, system prompt, tools, model and provider ids, steps and notes; `mayResumeByAppending` only on the same model and
  provider; `notesForAFreshStart` for another model) and `PausedScreenAgentRunStore` (in memory, one per chat, an hour; `keep`,
  `latest(forChat:now:)`, `remove`, `removeAll(forChat:)`).
- **`PromptCacheKeepAlive.swift`** (~35 lines) — `PromptCacheKeepAlivePlanner`: when a waiting screen sub-task sends its conversation
  again to keep Claude's 5-minute prompt cache warm (every 270 s of a wait, counted from the cache's last use).
- **`ScreenAgentSteering.swift`** (~190 lines) — The user's words to a running screen agent (Act A7): `ScreenAgentSteering`, one
  foreground turn's inbox (`receive`, taking words only while a sub-task runs; `takeWordsForTheModel`, each once;
  `receivedWords` for consent; `messageTextForTheModel`, `stepNotDoneForTheUsersWordsText`, `noteText`, `reportNoteForTheElf`), and
  routing (`route`: a message that just says "stop" / "cancel" / "never mind" stops as Esc does, a card's own yes or no, else
  steering; typed words only from the turn's chat).
- **`ScreenAgentRunViews.swift`** (~460 lines) — The "Screen agent" card (`ScreenAgentRunCard(run:isLive:)`) under a reply and on a
  background task: collapsed to "Screen agent · N sub-tasks · X of Y steps · Z s active · waited W (· asked N times)" in the style of
  `CollapsibleScreenshotRow`; open, in `SavedNotepadCard` styling, each sub-task — the Elf's wording in quotes, context and "done when",
  model, a status badge, update, findings, the numbered step receipts (one line per action), how it ended and why ("Stopped at a limit" for
  steps, time, waits or failures in a row), and what it used (its steps are the rounds that acted or looked, so one round can list several
  lines). An open sub-task reads "Running…" only while `isLive` (the reply is the one with live screen work,
  `TextChatViewModel.replyIdentifierWithLiveScreenWork`, or the task is running and it's the newest run), else "Stopped". Everything from
  the Elf or the screen is `Text(verbatim:)` — never markdown or links. `ScreenAgentRunWording` holds the words. A sub-task whose run
  trace is still kept shows "Replay" (checked off the main actor and on `tracesDidChangeNotification`; `runTraceStore:` defaults to
  `.shared`), which opens `ComputerUseRunReplayView` in a sheet.
- **`ScreenAgentHandover.swift`** (~1,215 lines) — How an Elf hands screen work over: `HandToScreenAgentTool` (`hand_to_screen_agent`:
  task, context, done_when; `ElfToolGroup.screen`, its result feeds back; no task → "say what to do in task.") and `ScreenWorkForTurn`,
  what one request shares across its sub-tasks — one `requestBudget` of steps, active time, waits and approval cards with a deadline
  (each sub-task gets at most `maximumStepsPerSubtask` = 25 of the steps left; `stepsLeftForRequest` reads it), at most
  `maximumHandovers` (max(5, ceil(steps / 25) + 2); each report's last line says how many are left — "1 hand-over left", and "no
  hand-overs left this turn" after a stop or the user's step), the steps done and their apps, the
  step left waiting for approval, whether it tried to act, every report in order (`reports`; `lastReport` for the scheduler), and
  `isClosedForThisTurn` once the user stopped it or the next step is theirs. `handOver` refuses before preparing or counting anything
  (screen work over, no steps left, the request out of active time or past its deadline — "this request's time on the screen is used
  up. …" —, the hand-over cap — its own refusal, "you've handed over N times this request, the most allowed. …" —, `prepareScreenAgent`
  failing with a `ScreenWorkUnavailable` reason); a sub-task stopped by Esc counts as having tried to act, so the run's clean-up
  (pointer back, the pill cleared) still runs; `prepareScreenAgent` (the caller's: the screen agent's model, a screenshot at that
  model's size, the screen it acts through with one `ComputerUseRunApproval` for the whole request) gets only the user's own words for
  consent, never the sub-task; the report marks the turn screen-influenced and only the user stopping it ends the Elf's run (their step
  leaves one round to tell them) — and, in a foreground turn, the Mac itself going to sleep (`endsTheElfsRunWhenTheMacSleeps`,
  `stoppedBecauseTheMacWentToSleep`, `macWentToSleepReply`); a locked session refuses the hand-over before any capture and again once
  the first one is in (`currentScreenUnavailability`), a sub-task a sleep or lock ended, or a lock that came before or during the
  after-work capture, takes no screenshot for the Elf, and `screenUnavailabilityThatStoppedTheWork` feeds the history note. A model failure
  another model could answer through (`ScreenAgentRunResult.fallbackReasonOfModelFailure`) is told once to
  `switchToFallbackAfterModelFailure`; when that chose the next model and the run left the screen alone (no steps, never tried to act), the
  sub-task runs once more on it under a new sub-task record, from a fresh first capture and still one hand-over (not past the request's
  time, nor on a locked screen); a second failure is reported, never run again. `selectionForNextSubtaskAfterModelFailure` is the pick's
  rule (quiet-allowed, can act, not cooling). `ComputerUseLiveScreen` takes that shared approval. Every foreground Elf turn in action mode
  (`CompanionTurnPipeline`, with `ComputerUseRequestBudget.foregroundDeadline`) and every background task run the user let use the screen
  (`CompanionManager.screenAccessForBackgroundTask`, with `ElfTaskScheduler.screenWorkDeadline(runDeadline:)`, which ends screen work
  before the run so the worker can read the last report) uses it; both begin the computer-use run (Esc and takeover watched, the spoken
  stop listening) only when the first hand-over's screen agent is ready, so a turn that just answers never starts one, and a screen
  agent model that can't be made reports the real reason in a model's words ("the screen agent's model couldn't be set up (…)",
  `ScreenWorkUnavailable.screenAgentModelCouldNotBeSetUp`). The audit record:
  `savedRun` (`SavedScreenAgentRun`: steps, active and waiting seconds allowed, start, and a `SavedScreenAgentSubtask` per hand-over —
  the Elf's task, context and done-when, the model (`ScreenAgentSetup.modelName`, from `screenAgentModelName(for:)`: "Claude ·
  claude-opus-5-5"), status, update, findings, step receipts with the role, app and site each hit (`ComputerUseStepReceipt.recordLine`,
  "click “Appearance” (button) in System Settings (example.com) ×2", typed text only as its length; the report, the reply's step list,
  and history keep the short `performedStepDescriptions`), `Ending` (reported / didNotReport / outOfSteps / stoppedByUser / usersStep /
  modelFailed / interrupted; nil while it runs; `Ending.recordedEnding(for:)` maps a report's ending) and reason, its steps, active
  time, waits and approval cards — differences on the shared budget, so they're right even when Esc ends it — and `hasTrace`, set when
  the sub-task's run trace was written (its id is the trace's; `runTraceStore`, `recordsRunTraces` injectable), and `usageTotals`
  (`ScreenAgentUsageTotals`: its rounds' tokens, cache reads and writes — a cut-off last round included —, the cost `pricedRequest`
  gives them, and how many rounds lost earlier thinking Claude dropped (`roundsThatLostEarlierThinking`: a round counts only when it lost
  a block no earlier round had); written with the record's next change, and on the run trace too); both types decode field
  by field with defaults, an unknown ending reading as interrupted. It's sent through `onScreenAgentProgress` (`ScreenAgentProgress`:
  `.stepPerformed` for the flat step list, `.runChanged` with the whole record when a sub-task starts, after each step and when it
  ends) and `onRunChanged` (set by `ElfTaskScheduler`); `handOver`'s catch closes the open sub-task as stopped by the user (or
  interrupted) before the error goes on. The screenshot the Elf gets after a sub-task that acted is also written to the turn's
  `ScreenLookForTurn` (`recordScreenAfterScreenAgentWork`), as the newest screen it saw.
- **`ScreenLookTool.swift`** (~245 lines) — The screen on request: `PendingHeldScreenCapture` (a key-up capture perhaps still being
  taken, with its display id known at once; `isStillOnTheUsersScreen`), `ScreenLookForTurn` (one per turn: `heldCaptures` taken when
  the request ended — or a pending one the first look awaits, a fresh capture when it failed or doesn't fit the model —,
  `captureFreshScreen` for the held capture's display with the privacy checks, `currentScreenUnavailability` — no look while the session
  is locked or another user's —, `latestCaptureShownToElf` — where pointing lands — and `firstCaptureShownToElf` — the held or inked
  capture once shown, saved with the question; the attached inked screenshot and a hand-over's fresh one count as shown),
  `HeldVoiceScreenCapture` (the key-up screenshot until its turn takes it; dropped otherwise) and `LookAtScreenTool` (`look_at_screen`,
  no arguments, `ElfToolGroup.screen`, never for background workers): the held capture on the first look when nothing was shown yet, a
  fresh one after; an image result that says what it is and its size, marks the turn `influencedBy .screen` and
  `invalidatesEarlierGuidance`; "couldn't capture the screen: …" when it fails, "couldn't look: <reason>" when the screen is locked.
- **`ElfScreenHolder.swift`** (~40 lines) — Which elf holds the screen (may point, annotate, act): whoever the user is talking to; one at a
  time; Esc returns it to main (`CompanionManager.elfScreenHolder`, `.screenHolderChanged` → the pill says "Juniper is acting: …").
- **`ElfTask.swift`** (~725 lines) — Background tasks: `ElfTask` (elf, instruction, context from main, chat excerpt
  (`ElfTaskConversationHandOff`: last 3 exchanges, 4,000 characters a side, and the chat's mark), `scheduledRunNote`
  (what a schedule adds to its run, such as a watch's fenced texts; never the instruction), status, progress notes, pending question,
  answers, result, budget use, reported, `sessionMessages` and `lastActivityAt`, `instructionCameFromAShortcut` (a
  Shortcut's text: its tools find no words of the user's)), `ElfTaskSessionMessage` (the session's own
  conversation: kind — instruction, follow-up, question, answer, result, couldn't finish — with its role, text, date and outside-content
  mark, and for a follow-up the user's own words; an unknown kind is dropped and an unreadable mark read as `.file`, never the task),
  `outputTokensAtLastContinuation` (a continue's fresh allowance), `ElfTaskStatusMachine` (queued → running → needsInput ⇄ queued →
  done / failed / cancelled; `canContinue`: a finished task back to queued, only through `moveToQueuedToContinue`),
  `ElfTaskOrigin` (`.chat`, or `.schedule(identifier:revision:)` for a run a schedule queued; `ElfTask.origin` loads as `.chat` when
  missing or unreadable), `materializeRebuiltSession()` (an old file's rebuilt messages kept before its fields change),
  `ElfTaskStore` (`.elfhub/tasks/<id>.json`, never exported; running tasks requeued at launch).
- **`ElfNotifications.swift`** (~300 lines) — `ElfNotificationRoute` (chat, an Elf's profile at Background work (`elfWork`) or a message in an Elf's stream,
  round-tripped through `userInfo`),
  `ElfNotification`, `ElfNotificationPermission` and `ElfNotificationPostResult`, `ElfNotificationPosting` (`currentPermission()` reads
  `getNotificationSettings`; `post` answers `.posted` or `.notPosted`), `UserNotificationCenterPoster` (the only code on
  `UNUserNotificationCenter`, never in `init`; permission asked once; logs a failed `add` by identifier only; clicks to `onOpen`),
  `SilentNotificationPoster` (unit-test host) and `ElfNotificationPolicy` (a scheduled task's
  result; a question only while elfhub isn't in front; a report or question of an Elf that isn't the selected one always, with fixed
  words that never carry the report, the question or the task's title, leading to its message).
- **`ElfScheduleRunner.swift`** (~875 lines) — `noteTaskFinished` (moves a watch's pending reading to its baseline when its run ends
  done) and the `.checkedNoChange` / `.checkFailed` run outcomes; `ElfScheduleRunner` (`@MainActor`, owned by `CompanionManager`;
  published `schedules` and `lastRunRecordByScheduleIdentifier`): the pure `plan` (fire the first missed time late, list the rest as
  skipped, skip while a run goes), `secondsUntilNextLook` (1…60 s), `lookNow` (guarded against running twice; next time saved before
  `fire`), add / update / pause / delete / `runNow`, the missed notice (`undeliveredNoticeByScheduleIdentifier`, dismiss; kept in
  memory across reloads if its file can't be saved), `refreshNotificationPermission` and `notificationsAreOff`, and `start()`/`stop()`
  (a launch wait, then look and sleep; looks on wake through an injected `NotificationCenter`). Also `ElfScheduleFiring` (what a due
  schedule does), `ElfScheduleFiringResult` and `ElfScheduleDecision`.
- **`ElfScheduleTool.swift`** (~715 lines) — `ScheduleTool` (the `schedule` tool: create (reminder, task or watch on a `file` or
  `url`), list, pause, resume, delete, run_now; foreground turns only, from the user's own words; at most 50 per Elf; a pill notice for
  each change), `ElfScheduleToolAction`, `ElfScheduleRequest` (do the user's words ask; stricter after outside content),
  `ElfScheduleTimingArguments` and `ElfScheduleTimingProblem` (day, time, in_minutes resolved in code), `ElfScheduleDescription` (fixed
  en_US_POSIX wording), `ElfScheduleTextCheck` (refuses secrets and card, health, insurance numbers), `ElfScheduleAddressCheck` (only
  addresses on hosts the user wrote) and `ElfScheduleChangeNotice` (the pill's "Scheduled: …", "Paused: …", "Deleted: …").
- **`ElfScheduleViews.swift`** (~835 lines) — The Scheduled card in an Elf's profile (Schedules): `ElfSchedulesSection` (only that Elf's own
  schedules; footer with "Open at login…"), `ElfScheduleRow` (kind badge, On switch, next and last-run lines, Run now, Edit, Delete
  with confirmation, the last run's task), `ElfScheduleEditSheet`, and the pure `ElfScheduleRowText` (timing, next, last-run and
  lateness wording) and `ElfScheduleEditDraft` (which also adds the hosts of addresses typed in the edit to `allowedAddressHosts`); the
  Missed line with Dismiss and the notifications-off notice (read by `refreshNotificationPermission`); the card's "Add…" button opens
  `ElfScheduleAddSheet`, and on the main Elf's card "Morning brief…" opens `ElfMorningBriefSheet`, or the existing brief's Edit
  sheet; a schedule from a newer elfhub's template shows `templateNote`.
- **`ElfScheduleDraft.swift`** (~310 lines) — `ElfScheduleDraft` (the Add form as a value; `validated()` gives an `ElfSchedule` or an
  `ElfScheduleDraftError`), `ElfScheduleTypedAddresses` (hosts of the http(s) addresses typed in a form) and the draft's kind and
  target choices.
- **`ElfScheduleAddSheet.swift`** (~310 lines) — The Add form's sheet: kind, name, words or watch target, When; saves through
  `ElfScheduleRunner.add` for the Elf whose card it is on. `ElfMorningBriefSheet`: the Morning brief template (When, Time, the
  Include Messages tick; Add saves `ElfMorningBriefDraft.validated()` with no model call).
- **`ElfMorningBrief.swift`** (~165 lines) — The Morning brief (W6): `ElfScheduleTemplate` (with `.unrecognized` for a newer build's,
  kept as written and never run), `ElfMorningBriefDraft` (7:30 on weekdays, Messages off, one per Elf; an ordinary `.task` schedule for the main Elf with the fixed title and instruction, localizable), and
  `ElfMorningBrief` (`title`, `instruction`, `toolsForRun`: the allow list a brief's run keeps — report_progress, ask_user, finish_task,
  update_result_page, the Mac data tools that only read, connector tools whose server marks them read-only, `list_open_tasks`, and
  web_search / fetch_page only when its schedule allows the web — `existingBrief`, and `OpenTasksTool`, `list_open_tasks`, which
  lists only the brief's own Elf's unfinished sessions, carries the listed tasks' marks and hides the words of tasks that read Messages from a brief without the tick).
- **`ElfScheduleFiring.swift`** (~270 lines) — `LiveElfScheduleFiring` (a reminder: notification plus `presentReminder`, never a model;
  a task: `ElfTaskScheduler.enqueue` with the schedule's origin and revision; a watch: reads its target, then `.checkedNoChange` /
  `.checkFailed` with no model, or a task whose `scheduledRunNote` holds the fenced texts and whose pending reading is saved),
  `ElfReminderAnnouncement` and `ElfReminderText` (the spoken line and notification, with " (it was due at 15:00)" when late).
- **`ElfSchedule.swift`** (~345 lines) — Schedules: `ElfScheduleTiming` (once, daily, weekdays, weekly), `ElfScheduleKind` (reminder,
  task, watch), `ElfSchedule` (older files load with `isPaused` false, `revision` 1; `template` nil, or one it doesn't know),
  `ElfSchedulePlanner.nextDueDate` (walks days in
  the schedule's time zone, so 8:00 stays 8:00 across daylight-saving changes; a skipped time runs after the gap, a repeated one once),
  run records (`ElfScheduleRunOutcome` incl. `checkedNoChange` and `checkFailed`, `ElfScheduleSkipReason`) and `ElfScheduleStore`
  (`.elfhub/schedules/<id>.json` plus `<id>.runs.jsonl`, newest 100 kept; and `<id>.missed.json`, an `ElfScheduleUndeliveredNotice`;
  never exported).
- **`ElfTaskJournal.swift`** (~200 lines) — `ElfTaskJournal`: an append-only record of what each run of a background task did, as JSON Lines
  in `.elfhub/tasks/<id>.events.jsonl` (`ElfTaskJournalEvent`, `ElfTaskEffectKind`, `ElfTaskRunEndReason`); summaries are redacted with
  `ErrorReportRedactor` (no Keychain reads) and cut to 200 characters; undecodable lines are skipped (so an older build skips
  `followUpAdded`, the event a continued session's follow-up writes); deleted with its task.
- **`ElfTaskSessionMemory.swift`** (~255 lines) — `ElfTaskSessionMemory.make(task:earlierRunEntries:)`: what each task run starts from —
  history (the chat excerpt, then the session's messages as user → Elf exchanges, text only) and the first message (work now, the
  scheduled-run note, the main Elf's context, answers, waiting follow-ups, the fenced "where things stand" with notes, last summary or
  newest note and the files written, then `ElfTaskResumeBrief`); `sessionMessages(of:)` rebuilds an old file's; bounds stated on the type;
  text cut before it's fenced, marked messages fenced.
- **`ElfTaskResumeBrief.swift`** (~60 lines) — `ElfTaskResumeBrief.make(from:)`: the fenced "Earlier runs:" block (one line per tool or
  outside effect, newest 60, older counted) a resumed task is given from its journal, plus the check-first sentence after a run cut off
  by an effect; nil with no earlier run.
- **`ElfTaskScheduler.swift`** (~1,755 lines) — Runs background tasks (`ElfTaskScheduler`, owned by `CompanionManager`; `tell` queues the user's steering words for a running
  session's next round): three in all, in
  the order they joined the queue, several of them the same elf's (`tasksToStart`; the roster row shows one, a task waiting on the user first,
  `taskToShowOnTheRoster`); each run is `ElfAgentLoop` as `.backgroundWorker` with the elf's file/skill tools plus `ElfWorkerTools` (`report_progress`,
  `ask_user`, `request_screen`, `finish_task`; no pointing or task tools; a run the user said yes to the screen for gets
  `hand_to_screen_agent` instead of `request_screen` and never sees the screen itself — the screen agent's last report decides whether a run
  that didn't finish parks with a question, `questionAfterScreenWorkStopped`, and a hand-over refused at a spend limit ends the run and
  parks it with `questionAtSpendLimit`), 25 rounds and 15 minutes per run (plus one round per possible
  hand-over and the screen run's time with the screen; the screen work's own deadline, `screenWorkDeadline(runDeadline:)`, comes 8 minutes
  before the run's so the worker can read the last report), 80,000 output tokens per task (`ElfAgentLoopBudget`; these cover the worker only
  — the screen agent's tokens aren't counted and the deadline is checked between the worker's rounds, so the screen agent's work is bounded
  by its steps and hand-overs); a model that can't use tools falls back to main's (`workerConfiguration`); only `finish_task` finishes a
  task (a worker that only talks is nudged twice, then stops as failed); listed files are checked; deleting an elf stops and forgets its
  tasks first (`cancelAndForgetTasks`); App Nap held off but the Mac may sleep; Esc never cancels tasks. Sessions: `continueTask` (a
  finished one back in the queue with a follow-up and a fresh allowance), `continueTaskFromTheWorkTab` (the words typed into Continue… in the
  profile's Background work, the user's own, unmarked), `addFollowUpToQueuedTask` (keeps its queue place), `deleteFinishedTask` (not while
  its run is still closing),
  `workerTaskInstruction` (the instruction plus the newest follow-up) and `wordsThatCountAsTheUsersOwn`.
  A run whose tool parked an effect on its approval card parks the task (`parkOnApprovalCard`, with a notification) and
  `answerEffectApproval` carries out exactly the parked request when the user answers on the card, saving the task first with the card
  gone and `effectBeingCarriedOut` set (a relaunch that finds it asks the user to check, since it may have happened; a stop meanwhile
  says so, then records the outcome).
- **`ElfResultPage.swift`** (~850 lines) — A task session's result page, no UI: `ElfResultPage` / `ElfResultPageSection` (the
  file's section markers with their read marks, parsed and written), `ElfResultPageLimits` (30 sections, 40,000 characters a
  section, 256 KB a page), `ElfResultPageEdit` and `ElfResultPageEditor` (add, replace, remove, tick one item by id through
  `ReplyCardWriter`; refusals as `ElfResultPageEditError`; `itemIdentifiers(inSectionMarkdown:)`), `ElfResultPageSectionFingerprint`
  and `ElfResultPageChanges` (what a scheduled run changed on its schedule's page, by code), `ElfResultPageHistory`
  (a page's own earlier versions beside it: the last 20, at most 2 MB), `ElfResultPageWriter` (read, edit, keep the
  version before, save; `undoLastChange`; refused once the page's owner is gone; posts `didChangePageNotification`),
  `UpdateResultPageTool` (`update_result_page`, background workers only, always the session's own page),
  `ElfResultPageQuestion` (a parked question as a question card) and `ElfResultPageViewModel` (reads the page again on its
  change events; "Undo last change"; a unique id per drawn section).
- **`ElfResultPageViews.swift`** (~240 lines) — `ElfResultPageView` (a page's sections with the reply card views, updating in
  place, and the page's "Undo last change"), `ElfTaskTellControl` ("Tell it…" for a running task, on its row and page),
  `ElfResultPageQuestionView` (the parked question with the task row's answer field) and `ChatTaskResultPageCard`
  (under the reply that started a task: title, state, a "Working on it in the background" line with Stop while it hasn't finished,
  question, page).
- **`ElfEffectApproval.swift`** (~790 lines) — The approval card's pure parts: `ElfEffectKind`, `ElfEffectKindDefinition` (a feature's
  Codable payload, its payload-free plain words, the card's text rendered from the payload, `runsCommands`, its Always allow pattern and
  matcher), `ElfEffectStructuredPayload`, `ElfEffectAlwaysAllowProposal` / `ElfEffectAlwaysAllowOffer` (an encoded pattern and its label),
  `ElfEffectRequestRefusal`, `ElfEffectPayloadText` (hidden characters shown as ⟨U+XXXX⟩, found in every string of a payload),
  `ElfEffectApprovalRequest` (`make` from a definition and the tool's context), answers and their sources (a click or typed text),
  `ElfEffectApprovalPolicy` (allow without asking / ask / park; when Always allow may apply or be remembered),
  `ElfEffectApprovalTypedAnswer` (exact "allow", "yes", "don't allow", "no" or "always allow", foreground cards only),
  `ElfEffectPerforming` (precondition and perform on the decoded payload), `ElfEffectKindHandler` and `ElfEffectApprovalCard`.
- **`ElfEffectApprovalGate.swift`** (~400 lines) — `ElfEffectApprovalGate` (owned by `CompanionManager`, passed to the scheduler): the
  waiting cards, `register(_:)` per performer, `refusal(for:)` (no handler, text or plain words not what the payload renders to, a
  command hiding characters), Always allow by the kind's matcher (`isAlwaysAllowed`), `carryOut(_:in:)` for tools (asks and waits in a
  foreground turn, parks a background run), answers from the card only, carries out the approved request through the registered performer
  after its precondition, one action-log entry each without the payload, the pill events; `registerScreenStepKind` and
  `askBeforeAScreenStep` for a card a screen step waits on (A2: terminal lines, Save dialogs; with its own timeout), and
  `answerBySpokenWords` for a kind that names its verb.
- **`ElfEffectAlwaysAllowStore.swift`** (~75 lines) — Always allow per Mac, per Elf, per kind and stored pattern, in
  `.elfhub/always-allow.json` (never exported): list, check through the kind's matcher, allow, revoke; posts a change notification.
- **`MacDataSources.swift`** (~425 lines) — Calendar and Reminders values (`MacCalendarEventFields`, `MacCalendarEventReference` with
  its `token`, `MacReminderFields`, `MacDataRecurrence`, `MacDataAccessStatus`), the `CalendarDataSource` / `RemindersDataSource`
  protocols, the in-memory stand-ins used by the unit-test host, and `MacDataDateFormats` (reads the model's dates, writes result times).
- **`MacDataTools.swift`** (~700 lines) — `MacDataToolGroup`, `MacDataToolSwitches`, `MacDataAccessText`, `MacDataTools.tools` and
  the four tools (`find_calendar_events`, `change_calendar_event`, `find_reminders`, `change_reminder`), `MacDataResultText`.
- **`MacDataEffects.swift`** (~690 lines) — `CalendarChangeEffect` / `ReminderChangeEffect` (payloads, card text, Always allow for one
  calendar or list), their performers, `MacDataChangeLog` and `MacDataUndoAction` (Undo while unchanged since).
- **`EventKitMacDataSource.swift`** (~315 lines) — the real stores through EventKit (`EventKitMacDataSource` for events,
  `EventKitRemindersDataSource` for reminders): full-access requests, one occurrence per change, recurrence rules on create.
- **`MacDataSettingsViews.swift`** (~330 lines) — `MacDataServices` (the stores, access and change log CompanionManager owns) and
  Settings › Tools and capabilities' "Your Mac's data" section (a switch per group, access problem with Allow access or Open System
  Settings, recent changes with Undo), and `IncludeMessagesCheckbox` (the per-task and per-schedule tick).
- **`ContactsAndMessagesSources.swift`** (~585 lines) — `ContactsDataSource` / `MessagesDataSource`, `MacContact`, `MacMessage`, the
  in-memory stand-ins, `MessagesSearchMatching`, `MessagesOneTimeCodeFilter`, `MessagesAttributedBodyDecoder`, and
  `MessagesDatabaseDataSource` (chat.db read-only through SQLite, Full Disk Access check).
- **`ConnectorProtocol.swift`** (~595 lines) — MCP versions, `ConnectorProtocolEra`, `ConnectorError`, header value encoding,
  `x-mcp-header` checks, `ConnectorToolDescription` (with the server's `readOnlyHint`, `isMarkedReadOnlyByItsServer`) /
  `ConnectorToolListing`, `ConnectorToolCatalog` (caps, exclusions),
  `ConnectorSchemaForModel` (provider schema), `ConnectorToolCallResult` (reading and cutting an answer).
- **`ConnectorTransport.swift`** (~580 lines) — `ConnectorTransport` protocol, `ConnectorHTTPTransport` (Streamable HTTP: headers,
  token, session id, JSON or SSE answer, a closed legacy stream resumed, its ping and requests answered, DELETE at session end,
  401/403, size and deadline), `ConnectorAddressRule`, `ConnectorURLSessionExchanger` (no
  redirects, own line splitter), `ConnectorRefusingExchanger` for the unit-test host.
- **`ConnectorClient.swift`** (~190 lines) — `ConnectorClient`: tools/list with paging, tools/call, the 2026-07-28 request and the
  initialize fallback for older servers.
- **`ConnectorStore.swift`** (~1025 lines) — `ConnectorServer`, `ConnectorStore` (Connectors.json, tokens in the Keychain),
  `ConnectorServices` (preview for the add card, add, refresh dropping changed tools' Always allow, remove, a client per server,
  browser sign-in on the add card and a server's row, sign out, Start over revoking lost connectors' sign-ins, a command saved
  again after review); an unreadable file kept aside and never written over; `ConnectorServer.addressProblem`.
- **`ConnectorTools.swift`** (~380 lines) — `ConnectorToolNaming`, `ConnectorToolCallTool`, `ConnectorToolCallEffect` (the card and
  its Always allow), `ConnectorToolCallPerformer`.
- **`ConnectorLocalCommand.swift`** (~530 lines) — a connector that is a command on this Mac: `ConnectorLocalCommand` (path,
  arguments, PATH, variables, launch fingerprint), `ConnectorRunTimeDownload` (unpinned package runners), `ConnectorScriptInterpreter`, `ConnectorCommandLine` (shell-like splitting without a shell, single-quoted display, finding the
  executable), `ConnectorLocalEnvironment` (the environment built from nothing), the login shell PATH reader, `ConnectorLocalCommandDraft`.
- **`ConnectorStdioTransport.swift`** (~1180 lines) — `ConnectorChildProcess` (posix_spawn in its own process group, pipes, stderr tail, raw streams for the command tool,
  close-input/SIGTERM/SIGKILL), `ConnectorStandardErrorCleaner`, `ConnectorLocalProcessRegistry` (quit, the per-bundle crash
  record with a locked part per running elfhub, the next launch's cleanup), `ConnectorProcessOwner`, `ConnectorLeftoverGroup` (when a
  crashed elfhub's group may be killed), `ConnectorProcessInformation` (a process's start time, a group's members, the boot time), `ConnectorStdioTransport` (newline-delimited JSON-RPC, limits,
  restart after a crash) and `ConnectorLocalRun` (a turn's or task's commands, stopped when it ends).
- **`ConnectorSettingsViews.swift`** (~700 lines) — Settings › Tools and capabilities › Connectors: add form, the add card
  (`ConnectorPreviewCard`) with the tools before Add, server rows with their tools as plain text, Refresh and Remove, an unreadable
  Connectors.json's Read again / Start over, "Sign in with your browser" (with an optional pasted client ID and "I trust this
  sign-in page") and Sign out, and a pre-fingerprint command's "Review and save again".
- **`ConnectorSignIn.swift`** (~1230 lines) — a connector's browser sign-in (R8): `ConnectorAuthenticationChallenge` (WWW-Authenticate),
  `ConnectorSignInAddressRule`, `ConnectorSignInDiscovery`, the resource and authorization server metadata checks, client
  registration, PKCE, the authorization request and its return's checks, token requests and answers, `ConnectorSignInCredentials`,
  `ConnectorBearerTokenSource`, `ConnectorSignInNetworkBudget` and `ConnectorSignInService` (the flow, Keychain storage, request
  deadlines, renewal at most once a minute, the sign-in generation, a pasted client's issuer and trust, sign out and revocation).
- **`ContactsFrameworkDataSource.swift`** (~115 lines) — the real Contacts: access request, lookup by name fetching only the asked-for keys.
- **`ContactsAndMessagesTools.swift`** (~295 lines) — `ContactsAndMessagesTools` (limits, the tools' offer, `messagesToolNames`) and the
  `look_up_contact` and `find_messages` tools.
- **`ElfCommandAskReason.swift`** (~455 lines) — `ElfCommandAskReason`: why a command runs through zsh or always asks, as a stable
  code with the parts of the line it names (stored as {code, values, english} in a parked payload; a plain string decodes as `.written`);
  `englishText` for the model and pattern errors, `shownShellSentence` / `shownAlwaysAsksSentence` (one translated card line each), and
  `shownShellLines` / `shownAlwaysAsksLines`, which keep a pre-code card's earlier wording.
- **`ElfCommandLine.swift`** (~500 lines) — The command tool's reading (A3): `ElfCommandLine.read` (plain words or why it needs a
  shell), `ElfCommandStaticFlags` (the kits' shell findings, security/osascript/launchctl/shutdown, programs that run other commands,
  options that run code — find -exec, git -c, python -c, awk's system, sed's e/w —, `open`, the network, script interpreters),
  `CommandPattern` (an allowed pattern, matched on words; `*` covers no option) and `CommandPatternAllowList`.
- **`ElfCommandOutsideInfluence.swift`** (~165 lines) — Files steered by outside content make an allowed command ask (A3 review):
  `ElfCommandInfluencedFolders` (folders a command ran in after outside content), `ElfOutsideInfluenceReview` (the ids the user
  marked "I checked them") and `ElfCommandOutsideInfluence.uncheckedPlaces` (steered change-list entries and marks in a command's
  folders or its program and script).
- **`ElfCommandRunner.swift`** (~290 lines) — Runs an allowed command line with `ConnectorChildProcess` in a clean environment, reads
  its streams to a cap, and stops its group on Stop, the time limit, its end and quit (`ElfCommandRunOutcome`); a run stopped before
  it starts (`stoppedRunIdentifiers`, `isRunStopped`) or failing `checkBeforeStarting` never starts.
- **`ElfCommandTool.swift`** (~725 lines) — `run_command` (`RunCommandTool`), its card kind `RunCommandEffect` (`ElfCommandRequest`,
  `ElfCommandCheckedFile`: a program or script an Elf can change, by SHA-256), the folder and path checks (`ElfCommandFolders`: paths
  joined to options and values, remote places, folders an Elf can change, scripts), `ElfCommandRequestBuilder`, `ElfCommandSwitch`
  (off forgets allowed patterns), `RunCommandPerformer`, the output file (`ElfCommandOutputFile`, no Undo copy, cleaned) and the
  fenced, cleaned excerpt (`ElfCommandResultText`).
- **`ElfEffectApprovalCardView.swift`** (~150 lines) — `ElfEffectApprovalCardView` (the card in the chat and on a parked task's row: plain
  words, the payload with hidden characters shown, Allow / Always allow with what it covers / Don't allow) and the Elf profile's
  `ElfAlwaysAllowedSection` ("Stop allowing", reloaded on appear, on activation and on every change).
- **`ElfTaskTools.swift`** (~815 lines) — Every Elf's tools for its own background work while it answers the user (`.foreground`
  only; workers have none): `start_background_task` (always a background copy of itself, never another Elf; one hand-off per Elf per
  turn: the same call again returns its task, other work joins it while queued or fails back to the model; after this turn or the chat
  read a file, page or an elf's report it needs the user's own message — "yourself" or a word of the instruction, and after this turn's
  reading also an outright ask (a work word not among `wordsThatCarryNoWork`), unless all it read is the report of the session
  continue_task continues; never an address the user didn't write (`refusalUnlessTheUserAskedForBackgroundWork`, `TaskRequest`;
  `wordsThatCarryNoWork` leaves out words that ask after work, such as task, status, page or screen); refused when the Elf has no model
  for background work or it's at a spend limit, `backgroundWorkRefusal`; reports go to the chat it came from; takes the chat's excerpt
  and marks, `handOff` → `HandOffOutcome`), `continue_task` (a finished session by its id, with a follow-up: the same admission,
  `admitHandOff`; repairs and unfinished tasks refused with the scheduler's words, before the user-words gate), `tell_task` (the user's
  own words to a running session, gated as continue_task; `ElfTaskScheduler.tell`), `list_tasks`, `check_task` (both mark the turn
  file-influenced), `cancel_task` and `answer_task` (short task ids; the answer must be in the user's words and carries the chat's
  mark). Each finds only the answering Elf's own sessions (`ownTask`, `ownTasks`; another's id is "no task of yours").
- **`ElfTaskReporting.swift`** (~480 lines) — `ElfTaskBudgetLine` (a task's rounds, tokens and cost in one line), `ElfTaskRunSummary`
  (run lines from the journal), `ElfTaskReportPlanner` (speak now when the user is idle, else mention next turn),
  `ElfStatusBlock` / `ElfMainStatusUpdate` (the `[elfhub status]` block put in front of the user's message on main's turns; what Elfs wrote
  is «quoted» as information, never instructions, and marks the turn file-influenced; running work is for reference only; sessions
  that ended in the last 24 hours, `recentlyEndedSessions`, one not yet told included, listed by id for continue_task; news lines
  carry the task id too; on every line a title from outside content is in «» only in the chat it came from and left out elsewhere,
  `titleShown(for:inConversation:)`, never marking the turn), `ElfTaskRowAction` / `ElfTaskRowActions` (what a task's row
  in the profile's Background work offers for its state: stop, answer, continue, delete).
- **`FetchPageURLPolicy.swift`** (~145 lines) — Which pages `fetch_page` may open: search results, links on pages already opened in that
  turn or task, or addresses the user said (for a scheduled run, only on the hosts the user gave); never `localhost`, `.local`, private or
  link-local addresses; http(s) only. Also `addresses(writtenIn:)` and `comparableHost`, shared with `ElfScheduleAddressCheck`.
- **`WebPageTextExtractor.swift`** (~200 lines) — A web page as plain text in one linear pass (no regex over the page, so hostile HTML can't
  stall it; run off the main thread): scripts, styles and other invisible parts dropped, entities decoded, cells kept apart, title and
  resolved links.
- **`ElfScheduleWatch.swift`** (~290 lines) — watches: `ElfScheduleWatch` (target: a file as granted folder + relative path, or an
  https page address; notify-only-when-changed), `ElfScheduleWatchState` (baseline and pending token/text, kept in `<id>.watch.json`),
  `ElfScheduleWatchTargets` (accepts a file only inside a granted folder and outside the Elf's own folder, a page only if the user
  wrote its address and it isn't private), `ElfScheduleWatchReader` (re-resolves the grants at every check; token is the SHA-256 of the
  file's bytes or the page's text; kept text redacted, then cut to 20,000) and `ElfScheduleWatchProblem`, `ElfScheduleWatchPlanner`
  (pure: no baseline is the first run; a failed or stopped previous run runs again; a different token is a change; else no change) and
  `ElfScheduleWatchNote` (the model-facing note with both texts fenced).
- **`ElfWebTools.swift`** (~290 lines) — `ElfWebPageReader` (the fetch, redirect check, type check and extraction shared by `fetch_page`
  and page watches), `fetch_page` (through the policy; always over https; the web switch read at the moment of use;
  redirects into the user's network refused; ATS plus the certificate check guard against DNS rebinding; text pages only, 20,000 characters
  a part; marks the turn web-influenced) and `web_search` (through `WebSearchProvider`), plus `URLSessionWebPageFetcher` (ephemeral session,
  15 s, 2 MB, every host resolved and checked before connecting and on each redirect). Given only to background workers
  (`isOfferedTheWeb`, `refusalToUseTheWeb`: a call outside a `.task` origin is refused) of Elfs whose `ElfConfiguration.Capabilities`
  allow the web (`isWebEnabled`: every Elf by default, main included; a saved off stays off). A task uses the web or the user's folders, unless the elf allows both
  (`ElfToolContext.beginUsing`).
- **`WebSearchProvider.swift`** (~455 lines) — Web search for Elfs, run from this Mac: `WebSearchServicePreset` (DuckDuckGo with no key —
  the default —, the model's own search, Firecrawl with a key or the user's own server, Brave, Tavily, Exa with a key in the Keychain — one
  per service, `WebSearchSettings.keychainAccountName` — or their SearXNG server), `WebSearchSettings` (Settings › Tools and capabilities;
  nil = off; `setup` → `WebSearchSetup`: the provider and whether the model's own search comes first, with DuckDuckGo standing in),
  `ConfiguredWebSearchProvider` (each service's request and answer; eight results), `DuckDuckGoResultsPage` (one pass over its plain results
  page: title links and snippets, redirects unwrapped, ads and duplicates left out).
- **`ElfFolderTools.swift`** (~325 lines) — The user's folders an elf was granted (`ElfFolderGrant` in its `access.json`, this Mac only,
  never exported; "Your folders it can use" card): `list_user_folder`, `read_user_file`, `write_user_file` (only for folders that allow
  changes; backed up in the change log by absolute path, undoable; a background session replaces a file only after reading it, keyed
  by its resolved path); every path judged where it really lands (no `..` or links out) and never
  inside elfhub's own data or the elf's folder; too-broad folders (disk, home, Library) can't be granted (`grantProblem`); only plain text
  files up to 256 KB are replaced, never in hidden folders; grants are read each time a tool runs; a task uses folders or the web unless the
  elf allows both (kept across a task's runs).
- **`ElfEditor.swift`** (~325 lines) — One open elf's editor (`ElfEditor`, any elf, not only main): identity (rename through the name rules,
  first emoji only, description, aliases checked against every other elf's names and aliases), behaviour, this Mac's model and voice for it
  (`updateLocalSettings`), soul, profile, skills, export, Finder; refuses edits once the elf's folder is gone so a save never recreates it.
- **`ElfStarterTemplates.swift`** (~60 lines) — `ElfStarterTemplate` — the optional Researcher and Writer starter Elfs (name, emoji,
  description, starter soul plus role lines), offered in onboarding and the Elfs hub's "+" menu
  (`ElfManager.createElf(fromStarterTemplate:)`, `availableStarterTemplates`).
- **`ElfExporter.swift`** (~195 lines) — `.elf` export (format 2): a manifest plus `elf/` — config (with the setup it was used with),
  soul.md, skills/, the whole files/ (but not `files/screen-recipes/`, `leftOutFolderPaths`: notes earlier versions wrote about this Mac's
  apps), user.md unless switched off; never chats (an Elf's stream stays on this Mac), keys, access.json, `.elfhub/` (changes, tasks,
  per-Mac settings), links or hidden files; refuses up front anything its import would refuse (`ElfExportProblem`, naming the file).
  Written with `ElfArchive`.
- **`ElfArchive.swift`** (~350 lines) — The zip writer and reader behind `.elf` files (Apple's Compression framework, raw DEFLATE, own
  CRC-32): store or deflate per file (never past 100:1, so an export always imports); the central directory is read and its layout checked
  before anything is extracted; size and CRC checked; zip64 and encryption not supported.
- **`ElfPackage.swift`** (~290 lines) — `ElfPackageManifest` (format `com.elfhub.elf` version 2: the elf, every entry with size and SHA-256,
  totals) and `ElfImportValidator` (refuses damaged / encrypted / zip64 entries, >5,000 entries, >100 MB, >10 MB a file, >100:1 compression,
  unsafe or non-UTF-8 paths (control characters, a part starting or ending with a space), depth >12, names outside the layout (under `elf/`
  only elf.json, soul.md, user.md, skills/, files/), duplicates as the disk compares them (case-folded, one accent form), links, overlapping
  entries or sizes that disagree (`ElfArchive.validateLayout`), a missing, damaged or newer manifest, checksum mismatches; ignores
  `__MACOSX/` and `.DS_Store`; early test-build exports get their own message).
- **`ElfImporter.swift`** (~210 lines) — `.elf` import: `readAndValidate` (off the main thread; the real file, at most 110 MB) and `preview`
  (writes nothing: name made unique, counts, matching model or a hint, other names), then `install` (unpacks into `Imports/<uuid>/` only the
  elf's own parts — `ElfImportValidator.elfFolderTopLevelNames`, judged where they really land — removes any access.json or `.elfhub/` as a
  backstop, keeps soul, notes, tone, language, description and aliases within the editor's limits, switches the web and folders off, binds
  the matching model, marks it imported (`markAsImportedFromElfFile`), moves into `Elfs/`; an older package's chats are ignored: its stream starts on
  this Mac).
- **`ElfHubViews.swift`** (~1,970 lines) — The cards `ElfProfileSheet` lays out, and `NewElfSheet` (with `ElfImportPicker` →
  `ElfImportPreviewSheet` for "Import .elf…"): identity incl. other names (`ElfIdentitySection`), how it answers
  (`ElfBehaviourSection`), what it can use (`ElfPermissionSwitchesSection`: web, Calendar, Reminders, Contacts, Messages, connectors,
  commands), model and voice (main: Settings › Models; side Elfs: pickers for this Mac's models and voices), background work
  (`ElfTasksSection`, `ElfTaskRow`: status, question with an answer field, result, Stop, Tell it…, Details; a finished one has
  "Continue…", an inline field for the user's follow-up, and "Delete…" after a confirmation), soul.md and user.md editors, skills,
  folder grants, always-allowed list, changes, home folder (`ElfHomeFolderSection`), export (`ElfExportSection`), delete for side Elfs,
  and `ElfCommittingTextField` (saves on Return or blur, not per keystroke).
- **`OnDeviceComputeProfile.swift`** (~80 lines) — This Mac's chip and memory, and the `ComputeTier` on-device speech models are recommended
  by.
- **`OnDeviceVoiceModelCatalog.swift`** (~360 lines) — Recommended Hugging Face speech-to-text and voice models (size, memory, best-fit
  tiers, license/credit, voices), `bestPick(for:kind:)`, pasted-repo parsing, voice names.
- **`OnDeviceVoiceModelStore.swift`** (~445 lines) — Downloads (anonymous, with progress, cancellable), installed list, delete, active model
  and voice per layer, repo check before downloading.
- **`OnDeviceVoiceModelLayers.swift`** (~265 lines) — The downloaded models as layer choices: `OnDeviceVoiceModelLayers.shared` (store +
  engine, readiness and what's missing, preloading, the voice provider, which counts its sentences as free usage),
  `OnDeviceModelTranscriptionProvider` and
  `OnDeviceModelTranscriptionSession` (push-to-talk audio collected as 16 kHz 16-bit mono, transcribed when the user lets go: silent
  takes skipped, long ones in pieces cut at pauses, an empty answer tried once more).
- **`OnDeviceTranscriptionGuards.swift`** (~115 lines) — Pure: `OnDeviceTranscriptGuards` (`[BLANK_AUDIO]` is no words) and
  `PauseAwareAudioSplitter` (takes over 15 s cut at the quietest 100 ms in the 4 s before each limit, if clearly quieter than the audio
  there; ported from OpenWhispr's parakeetSegmentation.js, MIT).
- **`OnDeviceVoiceModelViews.swift`** (~360 lines) — `OnDeviceVoiceModelSection`: the model list, downloads with progress, Use / Delete,
  voice picker, pasted Hugging Face repos, reveal in Finder.
- **`OnDeviceVoiceModelRuntime.swift`** (~200 lines) — Actor running the downloaded models with MLX (load once, sentence → WAV, PCM →
  transcript) and `OnDeviceVoiceAudioConversion`.
- **`ElevenLabsTTSClient.swift`** (~200 lines) — Per-sentence network TTS: ElevenLabs with the user's key and voice, and
  `OpenAICompatibleSpeechClient` for `/audio/speech`; both report the characters of each sentence the service accepted
  (`NetworkSpeechAudioRequest.perform`'s `onAccepted`, `SpeechServiceUsageTarget.elevenLabsVoice`) and take a test-only request sender.
- **`ElevenLabsVoices.swift`** (~420 lines) — Choosing ElevenLabs voices: `ElevenLabsVoicePresetCatalog` (reads
  `ElevenLabsVoicePresets.json`, built-in fallback), `ElevenLabsAccountVoice` (the voice-list request and reading it),
  `ElevenLabsVoiceDirectory` (the account's voices, loaded when a picker appears), `ElevenLabsVoiceAssignment` (automatic main voice, a
  different voice per side Elf) and `ElevenLabsVoicePicker`.
- **`ElevenLabsVoicePresets.json`** (~45 lines) — The Recommended ElevenLabs voices, the main Elf's default and the side-Elf rotation — edit
  to change the defaults (source and date in its `_about`).
- **`Localizable.xcstrings`** — The app's string catalog (source language English): every user-facing string with a comment for
  translators and English plural variants for counts. Synced from the compiler's output by `scripts/strings/update-string-catalog.swift`;
  never hand-edit keys (translations and comments are fine).
- **`InfoPlist.xcstrings`** — The macOS permission prompts (`NS…UsageDescription`), word for word as the Info.plist and build settings have
  them (`StringCatalogTests` checks); the app's name (elfhub in every language), the .elf and .kit document type names, and the empty
  copyright line (not translated).
- **`ServicesMenu.xcstrings`** — The Services menu item's title ("Ask elfhub"), keyed by the Info.plist's NSServices title; built into
  each language's ServicesMenu.strings, where macOS looks for it.
- **`ScreenActionCoordinator.swift`** (~3,270 lines) — Owns screen-action preferences and the newest-turn token (`beginTurn`); resolves
  actions against real UI (`ResolvedScreenAction`), hands back a step on elfhub's own window or keys while elfhub has the keyboard
  (`usersStepReasonForOwnWindow`), applies `ConsentPolicy`, re-resolves each action right before it fires (approval bound
  to the shown target, fresh approval when riskier), previews then fires (AX first, then events) with stop support, restores the pointer,
  logs to `ComputerUseAuditLog`, and emits acting events. Multi-step runs: `performActionInComputerUseRun` (resolve → user's step ends the
  run → an awaited card when needed — the first step when every action asks, a step into another app, anything ConsentPolicy flags — →
  preview → fire), returning a `ComputerUseStepPerformance` for every outcome (the outcome, the card's measured wait and whether it asked,
  `resolvedTargetScreenshotPixel` — where the resolved step aimed, for the run trace —, and for a fired step a `ComputerUseStepReceipt`
  built by `stepReceipt(for:)` from the action as it fired: role and title — cleaned by
  `AccessibilitySnapshotFormatter`, cut to 80 characters, personal numbers hidden when masking is on —, app and web host; typed text only as
  its length), `ComputerUseRunApproval`, `ComputerUseActionOutcome`, `isComputerUseRunAwaitingApproval`. A run holds the injected
  `ComputerUseWakeGuarding` from begin to finish; `screenBecameUnavailable(reason:)` / `screenUnavailability` refuse every later step as
  the user's step (checked with the session state before each step and before firing), drop a waiting card and end
  `waitInComputerUseRun`.
- **`TerminalCommandApproval.swift`** (~505 lines) — A2's terminal lines: `TerminalApplications` (terminals and editors with a
  terminal panel), `TerminalCommandRules` (which steps press Return, type a line break or control character, or may paste; the prompt
  line at the caret or unreadable, commands over several lines, ssh or tmux; the refusal texts), `TerminalCommandEffect` (the
  `terminal-command` card kind, no Always allow, spoken verb "run"),
  `LiveTerminalCommandLineReader` / `NoTerminalCommandLineReader` (the test host's), and `ScreenStepEffect` (a step's card payload).
- **`ProtectedSavePlaces.swift`** (~720 lines) — A2's protected saves: `ProtectedSavePlaces` (where a saved file runs or unlocks
  things later), `ProtectedSave` and `ProtectedSaveDiff` (the card's path and every changed line, a credential file's as line numbers and key
  names), `ProtectedSaveEffect` (the `protected-save` kind, no Always allow), `ProtectedSavePerformer` (saves through `ElfChangeLog`
  only while the file is as it was), `SaveDialogRules`, `SaveDialogFolder` and `LiveSaveDialogDestinationReader` /
  `NoSaveDialogDestinationReader` (a Save dialog's destination), `ProtectedSaveCredentialTexts` (a credential file's text, in memory).
- **`UntrustedContentFence.swift`** (~45 lines) — The one fence for outside text in tool results: `makeMarker()` (8 random hex characters)
  and `fenced(_:describedAs:marker:)`, which labels the text as content, not instructions; `textForPeople(_:)` shows fenced text
  plain on the user's cards (never for a model).
- **`AccessibilitySnapshot.swift`** (~470 lines) — During a run, the window in front read through Accessibility
  (`AccessibilitySnapshotter`: focused window, one batched call per element, 50 ms each, depth 12, 0.3 s in all (browsers: page first, see
  `AccessibilityTreeWalker.swift`), links' http(s) addresses kept as `linkAddress`, `AXManualAccessibility` asked once per app so
  Chromium/Electron expose their content) and listed beside each screenshot (`AccessibilitySnapshotFormatter`: role, name, value, the point
  to click in the model's coordinates; only controls on the captured screen and inside the window — a browser page's only inside the
  page's web area (`pageElementCount`, `pageFrame`, from the walk) —, never a password field's value or a personal number, screen text
  — window title included — cut to 4,000 characters before cleaning (`maximumCleanedScreenTextLength`), then cut short, stripped of
  invisible formatting characters and fenced with a random marker as content, ≤100 rows). A listed point is clicked like any other —
  same consent, snapping and AXPress. Also lends read_page its walker with the real adapter (`accessibilityTreeWalker()`), the
  focused window and its title, and the text cleaning (`cleanedLongScreenText` for a page's text, `isPersonalNumber(value:labelledAs:)`).
- **`AccessibilityElementRegistry.swift`** (~270 lines) — The background lane's reading: the run's own app window, read through
  Accessibility in front or not (`AccessibilitySnapshotter.snapshot(ofApplication:isInFront:)`; the run's app is fixed at its first
  look and moves only with the run's own steps (`mayBringAnotherApplicationUp`), never elfhub or a private app; browsers get no ids), `AccessibilityActionableElement` (press, set
  text, current facts; `AccessibilityLiveActionableElement` for real apps, fakes in tests) and `AccessibilityElementRegistry`, which
  gives each listed control an id (`[c12]`) that stays while it is the same element and stops resolving once it leaves the newest list.
- **`MouseHandOffCard.swift`** (~255 lines) — The user's-turn card too (`UsersTurnCardView`: a secret field's "Your turn: …" and Continue, `pendingUsersTurn`). The mouse card: `MouseHandOffCardManager` shows a non-activating floating panel while
  `ScreenActionCoordinator.pendingMouseHandOff` is set ("The Elf needs your mouse and keyboard for a moment", Go ahead / Not now),
  answered only by a click, armed after 0.6 s, never taking the keyboard.
- **`HighImpactStepCheck.swift`** (~200 lines) — Holding a high-impact step once for the screen agent to check: `shouldHold` (fire,
  hold, ask the user after 3 holds), `isSameStep` (same id, or within 12 px, and the same text), `HighImpactHeldStep` and
  `reissueStillMatches` (the step sent again fires only with the held effect, target title and role), the held result's words, the
  target box drawn on the screenshot (`markedScreenshot`, `targetPixel(_:on:movedTo:)`), and `ComputerUseHighImpactContext` passed
  with each step.
- **`AccessibilityTreeWalker.swift`** (~300 lines) — The order and limits of the controls walk, generic over the node type with the
  node reader and clock injected (fake tree in tests). Browser: finds the page's web area (largest, breadth first, depth ≤10, ≤300
  nodes, 0.1 s cap; none in time → the plain walk with a fresh deadline), then the page first (depth 30 from the web area, 0.3 s,
  1,200 elements), then the rest of the window (depth 12) skipping the page, 0.4 s and 1,500 elements in all; the result says how many
  controls came from the page and the web area's frame. Other apps: the plain window walk (depth 12, 0.3 s, 1,500). `walkWholePage`
  (read_page): only the page's web area, depth 40, 4,000 nodes, 1.5 s with the search, every node as an `AccessibilityWalkEntry`
  with its parent's entry (`AccessibilityPageWalkResult`); `pageWebArea(in:)`
  (click_element: the window's page now, found the same way).
- **`BrowserPageTools.swift`** (~45 lines) — `read_page`'s tool definition (`readPageToolName`, `readPageToolDefinition`, no arguments)
  and `click_element`'s (`clickElementToolName`, `clickElementToolDefinition`, `{"number": integer}` required), both offered beside the
  screen steps in every round of a run.
- **`BrowserPageElementClicking.swift`** (~270 lines) — click_element: `BrowserPageElementFrameLookup` (in view with its frame and
  whether it scrolled / page changed / couldn't be scrolled into view), `BrowserPageElementPlacement` (host, page and element frames,
  role and name now, whether it's on top at its centre), `BrowserPageElementClickRules` (pure: the refusal reasons;
  `frameAfterBringingIntoView` — read the element, a different page host, role or name or an unreadable element is "page changed", out
  of the page's visible area or covered at its centre → scroll once, wait 0.25 s, read again; `elementMoved` (> 2 points);
  `actionDescription` "click element 12 (link “open”)", cleaned) and `AccessibilityBrowserPageSource`'s `frameAfterBringingIntoView`
  (the latest map's node only, the browser still in front, the front window's web area host and frame, the element still inside that
  web area, its role and name read as read_page reads them, a hit test at its centre — itself, inside it or its 2 nearest parents —,
  `AXScrollToVisible`, off the main thread).
- **`BrowserExtensionFiles.swift`** (~2935 lines) — `BrowserExtensionFiles`: `extensionIdentifier` (derived from the manifest's "key") and
  the exact text of each file of the browser extension (`kit-tab-visibility-helper.js`, `manifest.json`, `page_map.js`, `service_worker.js`) for Setup to write to disk.
  Written by `swift scripts/extension/embed-browser-extension.swift` (`--check` writes nothing and exits 1 when it would change);
  never edited by hand; `BrowserExtensionFilesTests` fails when the two differ.
- **`browser-extension/`** (outside the app target; ~2,660 lines of plain JS) — the Manifest V3 Chromium extension (1.14.0):
  `service_worker.js` (native messaging to `com.elfhub.browser_bridge`, ping / pageMap / scrollIntoView / runPageCode, and the browser
  lane's numberedOutline / locate / fill (`answerBrowserLaneRequest`, `browserLaneAnswer`: focused window's active tab only, `expectedHost`
  required, the request's expiry mark passed to `runInTab`, the outline's role and name passed on, a fill's answer cut to its own
  fields), 5 s per request
  but page code's own time, pageMap, scrollIntoView and runPageCode only while its window is focused, except runPageCode / pageOutline
  in a tab it opened for a kit command; openTab (background in a collapsed "elfhub" group, or shown apart in a small unfocused popup
  window) and closeTab (only tabs it opened, with their own window, ids in `chrome.storage.session`, a tab the user went to kept,
  leftovers closed after 10 minutes); `userScriptsAllowed` in hello and ping; runPageCode: `chrome.userScripts.execute` in the world
  `elfhub-kit-commands` on the page still on the host elfhub named, checked inside the injected code (`wrongHost`), and its address
  (`url`, the page's own) checked again by elfhub before the result is used, the code wrapped with `elfhub` inputs and waits, a result
  or an error holding a password field's text (read in every frame by page_map.js's `elfhubIsPasswordLike`; unread, nothing runs or the
  answer is dropped) dropped and a list's reason only loadAll's own sentences (`pageCodeAnswer`); setTimeout reconnect 1/2/5 s then a
  30 s alarm, focus/tab reconnects at most once per 10 s), `page_map.js` (read-only DOM walk in document order, each open shadow root
  where its host sits; writes only `data-elfhub-id`; never a password value; each element's `tagName`; a random `documentToken` per
  document in both answers; scrollIntoView finds only a unique id, scrolls only an element not already in view and on top and answers
  rect, isOnTop, wasScrolled, role, name and viewport; the browser lane's `readNumberedOutline` (frames as opaque entries with their
  origin, a payment processor's a card field), `locateNumberedElement`, `fillNumberedElement` and `fillRefusal` / `sensitiveFieldKind`
  (word patterns in several languages, mirrored by `BrowserLaneSensitiveFieldClassifier`), numbers held by WeakRef per outline token
  with the role and name each named), `kit-tab-visibility-helper.js` (the fixed visibility helper run in the page's
  own world in a tab it opened hidden for a kit command: the page reads as visible, and its IntersectionObservers hear that what they
  watch is in view while the tab is really hidden, held weakly; no kit code, no request, no mark on the page's globals; gives the page
  its own back once on screen or on the stop event; added once per committed document by service_worker.js's
  `addVisibilityHelperAtCommit`, stopped by `stopVisibilityHelperIn`, and reported by `pageHeldTheVisibilityHelper` in a run's
  `visibilityHelper` answer), `README.md`.
- **`BrowserExtensionReloader.swift`** (~75 lines) — `BrowserExtensionReloader`: Settings' Reload button (writes the files first; ask
  the extension to reload itself from 1.6.0, else the Chrome kit's reload-extension, then wait for the shipped version to connect).
- **`BrowserExtensionSetup.swift`** (~480 lines) — `BrowserExtensionSetup` (injectable home folder and socket path): `extensionFolder`,
  `nativeHostScriptPath`, `writeExtensionFiles`, `writeNativeHostScript` (`nativeHostScriptText`, quoted socket path, 0755),
  `writeNativeHostManifests` (installed browsers only, plus the browser Install was pressed for; a file already holding the same
  bytes is left alone), `setUp(chosenBrowser:)`, `installedBrowsers(isApplicationInstalled:)`,
  `refreshIfAlreadySetUp`, `isSetUp`, `remove` (goes on past a failure, throws the first), `embeddedExtensionVersion`,
  `connectedExtensionNeedsReload`, `loadingStepTexts(for:)`; `BrowserExtensionBrowserStatus` (one installed browser and whether
  it's connected); `BrowserExtensionSetupStatus` (what the Settings row says, and `bridgeProblemText` when the bridge couldn't
  start); `BrowserExtensionSettingsRowState` (the Install list's state and button actions, `browserWaitingToLoad`).
- **`BrowserExtensionBrowserList.swift`** (~405 lines) — the installed Chromium browsers with their icons, "Connected" + Manage or
  Install (writes the files, copies the folder's path, opens the browser on its extensions page) or, where supported, "Set up for me"
  (runs the built-in `chrome/load-extension` kit command through `KitCommandRunner`) with its progress line, Stop and fallback reason, that
  browser's two load steps and Copy path again until it
  connects (or why the bridge couldn't start, after trying to start it again), the reload, failure and none-found notices. Shown
  in onboarding's Browser step and the Settings row; `showsOnlyConnectedBrowsersWithReload` for What's new's narrow row.
- **`Kit.swift`** (~570 lines) — kits' file format: `Kit` (KIT.md: name, description, `apps`, `sites`, version, author, `KitSource`
  (a file's claim gives at most made-by-elf; the rest from KitLibrary's records), `KitFormat`, `KitEffect`, `KitInputValueType`,
  format_version, notes, commands), `KitCommand` (COMMAND.md: `KitCommandKind` terminal / page / screen / agent / chain, `KitCommandInput`
  with optional ones and their `ELFHUB_INPUT_` names, outputs, done_when, timeout ≤ 300 s, body, a chain's `runs:` as `KitChainStep`s
  and any unreadable lines; `signatureForIndex`), `KitCommandReference` ("kit/command", slugs only), `KitCommandRunStats` (with
  `elfWrittenCodeSHA256`, the mark of code an Elf's save wrote); read and written with the skill frontmatter; `reasonElfsDontChangeIt`
  (built-in, official and Kit Spec kits).
- **`KitSpecFormat.swift`** (~285 lines) — reading Kit Spec 0.1 kits (writing is `KitSpecWriting.swift`'s): `KitSpecFormat.kit` (kit.json and SKILL.md),
  `command` (command.json with notes.md or brief.md; `format: file` inputs and unknown kinds left out), `inputs(fromInputSchema:)`,
  `typedInputValues` (a spec command's integer, number and boolean inputs as their types for page code), the spec's file names.
- **`KitSpecWriting.swift`** (~258 lines) — what an Elf's save writes into a Kit Spec kit: `KitDeclaredEffects` (a command's effects
  from its kind and code, never asked of a model: typing fills, a control's name sends a message, publishes, deletes, buys or
  submits), `KitSpecWriter` (command.json, kit.json with targets and the union of its commands' effects, SKILL.md listing the
  commands with the body kept, the next patch version; pretty, sorted JSON).
- **`KitLibrary.swift`** (~1,310 lines) — the Kits folder beside Elfs/ and the only code touching it: `readKits`, `readKitsInUse`,
  `readKit` (kit.json / command.json before KIT.md / COMMAND.md), `sourceFromRecords`, `recordMadeByElf` (.made-by-elf.json), `command(_:)`, `commandFolderURL`, `resolvedURLInsideLibrary`, `installBuiltInKits` (never over a kit that isn't built-in), run
  counts in .stats.json (one writer, `updateRunStats`), `contents` (`KitContents`: text files, problems, fingerprint), `trust` (`KitTrust`),
  the check in .audit.json, turning kits off, `moveKitToTrash` (not built-ins), `filesForExport`, `uniqueSlug`, `installImportedKit`
  (through a staging folder), `writeCommand`, `writeSpecCommand` (command.json, code, notes.md, kit.json and SKILL.md),
  `filesToView` (View code: a spec command's command.json, code and notes), `backUpKit` / `restoreKit`, `backUpCommand` / `restoreCommand` (one command's folder, KIT.md
  and .audit.json copied back, description files the backup lacks removed, the backup kept until the end; replaced items wait hidden beside the kits; the rest of the kit untouched),
  `keepEarlierVersion` (.versions/); official kits' `.official.json` (`readOfficialRecord`, `slugOfOfficialKit`, `filesForOfficialMerge`,
  `installOfficialKit` (which writes the record) with `swapInStagedKitFolder` and what it carries over, `fingerprint(ofFileSHA256s:)`) and
  the deleted ones in .removed-official.json (`officialKitsRemovedByUser`, `setOfficialKit(_:removedByUser:)`); `BuiltInKit`.
- **`KitStaticChecks.swift`** (~1,335 lines) — elfhub's automatic checks, Foundation only because `scripts/kits/kit-registry.sh` also
  compiles it into the registry tool: `KitAuditFinding`, `KitContents` (a kit's text files, problems, fingerprint) and `KitStaticChecks`
  (blocking and worth-a-look patterns over every line, split commands joined, and Markdown a script could run; the screen-steps rule
  outside screen commands' folders; a file the kit downloads that any of its scripts runs, by name; page code (.js) its own, over its
  whole text; lines over 4,000 characters too long to check).
- **`KitAudit.swift`** (~300 lines) — a kit's check: `KitAuditVerdict`, `KitAuditRecord` (.audit.json), `KitTrust`, `KitModelReview`
  (the review's instruction, request with unforgeable file boundaries, verdict from its JSON), `KitModelReviewer`, `KitAuditor`
  (`automaticFindings`: size first, then the static checks, off the main actor; then the model; one check per kit at a time;
  `KitAuditOutcome`).
- **`KitRecording.swift`** (~1,120 lines) — Elfs' own commands from screen work: `KitRecordedTarget`, `KitRecordedStep` (from a performed
  action and its receipt; a pressed control as a click, a set field as click + ⌘A + type, a clipboard write and its paste as typing,
  a menu item as a menu step; steps that only switch apps (⌘Tab, an app's Dock icon, Stage Manager, Mission Control) never), `KitSaveInput` / `KitSaveRequest` (hand_to_screen_agent's `save_as`, a repair's request, the schema),
  `KitCommandDraft`, `KitCommandWriter` (steps → screen command and run.sh, typed values as inputs, addresses without queries),
  `KitShell` (quoting; a DOM id with its role and name), `KitCommandPlacement` (which kit; a request naming a kit Elfs don't change
  goes to "<Name> — my commands").
- **`KitCommandSaver.swift`** (~1,160 lines) — `KitCommandSaver` (save into any kit but a built-in or official one, one save per kit at
  a time (`waitForTurn` / `endTurn`), with the command's backup, check, optional trial run and rollback of only that command, KIT.md
  and the check's record; save_command, save_as and save_screen_steps outside the user's turn never over code that isn't an Elf's
  (`mayReplaceHandWrittenCode`); a kept save's new code marked as the Elf's; a note (`onlyAddsANote`) refused when the code changed
  after it was read, never changing the code or the mark; `saveScreenSteps` for save_as; `repair`, rewriting only an Elf's code from
  steps that are the whole job (`handStepsAreTheWholeJob`) and keeping the earlier version; any other, and a page command, only
  noted; nothing for a failure of the Mac's state, `isFailureOfTheMacsState`), `KitSaveOutcome`, `KitCommandAuthorship` (whose code a
  command is: its SHA-256 against the mark in .stats.json; `handWrittenRefusal`; `mayReplaceHandWrittenCode(savingFrom:)`, only in
  the user's turn), and `SaveCommandTool` (`save_command`: terminal scripts and page
  code, `pageCommandSite`), `KitLearningSettings` ("Learn kit commands as Elfs work", on by default) and `SaveScreenStepsTool`
  (`save_screen_steps`: the turn's finished sub-tasks saved after the fact as one command).
- **`KitPackageLayout.swift`** (~50 lines) — Foundation only, because `scripts/kits/kit-registry.sh` compiles it (with
  `ElfPackage.swift` and `ElfArchive.swift`) into the registry tool: a .kit's layout and limits (25 MB, 1,000 files, 20 MB in all, 5 MB
  a file, visible paths inside kit/) and `validatedFiles`, the import's checks the tool's `check` uses too.
- **`KitPackage.swift`** (~330 lines) — the .kit file: `KitPackageManifest` (`com.elfhub.kit` or Kit Spec's `kit-package`, version 1), `KitPackage` (layout, limits,
  `packageData`, `readAndValidate` / `validate` on `ElfImportValidator.validatedFiles`, the .elf reasons said about a .kit),
  `KitImportProblem`, `KitImportPreview` and `KitImporter` (preview under a free slug, marked third-party; install).
- **`KitsSettingsView.swift`** (~710 lines) — Settings › Kits (`KitsSettingsContent`: every kit with its check, source, commands and run
  counts, each command's effects in plain words (`KitSettingsText.effectsLine`, high-impact first); turn off, Check now, Export…, Publish…, Show in Finder, Delete…, Import a kit…; then `OfficialKitsSection`),
  `KitSettingsText` (pure labels), and `KitImportPreviewSheet` (what a .kit would add).
- **`KitRegistry.swift`** (~530 lines) — elfhub's official kit registry (unsigned): `KitRegistryProblem`, `KitRegistryLocation` (the
  elfhub-kits repo, its upload page, a package's address relative to index.json), `KitRegistryDownloading` /
  `LiveKitRegistryDownloader`, `KitRegistryClient` (index in either format, download checked against the entry's size and
  SHA-256 and a Kit Spec entry's copied fields), `KitVerifiedRegistryPackage`, `KitOfficialRecord` (.official.json, with each
  added file's SHA-256), `KitOfficialInstallResult`, `KitRegistryEntryStatus`, `KitOfficialInstaller` (status, add or update
  through the merge, either kit format).
- **`KitRegistryIndexReading.swift`** (~500 lines) — Foundation only, because `scripts/kits/kit-registry.sh` also compiles it into
  the registry tool: `KitRegistryEntry` / `KitRegistryIndex` (elfhub's own `com.elfhub.kit-registry`, read leniently),
  `KitRegistryIndexFormat`, `KitRegistryCopiedFields`, `KitRegistryIndexReading` (either format one entry at a time, Kit Spec's
  `kit-registry` checked against its schema; no `url`; a package path inside the registry named after its kit; a package's
  disagreements with its entry's copied fields) and `KitVersionOrder` (semantic versions).
- **`KitOfficialMerge.swift`** (~195 lines) — how an update goes in without undoing the user's work: `KitOfficialMergePlan` and
  `KitOfficialMerge` (pure: parts — a command's folder or a file —, the user's changed and added parts kept, the rest taking the new
  version, new commands like the user's own left out by slug or name from COMMAND.md or command.json; in either format and across a
  change from one to the other).
- **`KitRegistryUpdater.swift`** (~280 lines) — the daily update of official kits: `KitRegistryUpdateSettings` (the switch, on by
  default, and the last check's date), `KitRegistryUpdateReport`, `KitRegistryPlannedChange` / `KitRegistryUpdatePlanning` (once a day;
  what to add or update, leaving out deleted and same-named kits; notes on what an update kept) and `KitRegistryUpdater` (the hourly
  look, the check).
- **`OfficialKitsSettingsView.swift`** (~385 lines) — Settings › Kits › Official kits (`OfficialKitsSection`: "Keep official kits up to
  date" with Update now and the last check, Browse, each kit with Add, Update or Added, how to publish) and `OfficialKitsText` (pure
  labels).
- **`BuiltInKits.swift`** (~215 lines) — kits shipped as text: the Chrome kit and its `load-extension` screen command (KIT.md,
  COMMAND.md, run.sh: open chrome://extensions, Developer mode by DOM id only when off, Load unpacked, the open panel, Go to Folder,
  the path, Return twice, wait for the extension's connection, then try Allow User Scripts), `allow-user-scripts` (the extension's
  details page, its `allow-user-scripts` row by DOM id, then `check browser-extension-user-scripts`) and `reload-extension` (Chrome's
  Reload button, `dev-reload-button`).
- **`KitEffectInference.swift`** (~1000 lines) — a kit command's effects as elfhub reads them: `KitEffect` words and
  `isHighImpact` (publish, message, purchase, delete, account), `KitEffectInferenceRule`, `KitInferredEffect` (rule, evidence,
  explanation), `KitCommandEffects` (declared ∪ inferred, `highImpact`), `KitEffectInference` (page code's control names and
  controls' class, id and test-id words, screen steps' titles, menu items and ⌘⌫, shell rm/trash outside the scratch folder or
  mktemp files, mail, git push, publish, curl DELETE, osascript, with continued lines and heredocs read as the shell does, agent
  briefs' verbs in every form, chains' steps; what it can't see is said at the top).
- **`KitCommandRunApproval.swift`** (~275 lines) — the approval card for a high-impact kit command's run: `KitCommandRunEffect`
  (kind `kit-command-run`; kit, command, places, effects and exact inputs, a secret one masked; no Always allow, no verb),
  `KitHighImpactApprovals` (gate and performer for the kit tool), `KitCommandRunPerformer` (the kit tool's attached run in a turn,
  the command itself for a parked task's card; precondition: kit on, command there, trusted, files unchanged; stop by request).
- **`KitTool.swift`** (~1000 lines) — `KitsForTurn` (the kits and the tool maker per turn; `allKitTools`), `KitToolOffer` and
  `KitToolAsker` (which kit tools a turn or task offers, decided once), `KitCommandRequest` (the user asked to save or fix a command),
  `KitTool` (`performAfterTheUsersYes`: a high-impact command asks on the approval card every run first; `kit`: run "kit/command" with
  inputs, or list a kit, either marking the turn web-influenced; `show_page` for one page-command run with its page in front, once the
  user said yes; turned-off kits hidden; a
  check before an unchecked kit's first use; action mode for screen-acting kinds and
  Accessibility for screen and agent; scripts and page code through the runner, agent briefs through the screen agent, chains in
  order; failed screen and page commands handed to the screen agent, and an Elf-made command it then did by hand repaired;
  `screenAgentSubtask`), `KitsForTurn` (kits, tools, saver), and
  `ElfPromptContext.kitsSection` (the prompt's index, 4,000 characters, and how to make commands).
- **`KitCommandRunner.swift`** (~860 lines) — runs a command: `KitCommandRunner` (`reasonARunMayNotStart`: action mode and
  Accessibility, refused before anything is counted or logged; inputs checked, the kit's trust checked, a high-impact command
  refused without the card's `KitHighImpactRunApproval` for these inputs and files (`reasonAHighImpactRunMayNotStart`), page code to
  `KitPageCodeRunner`, a session for screen steps, `/bin/sh run.sh` with a plain environment, timeout / Stop, result line or reason,
  stats, one action-log entry per run, `recordRunWithoutScript` for agent and chain runs, `KitRunStarter`), `KitScriptLaunching` /
  `ProcessKitScriptLauncher` (the child process and its whole process group ended on Stop or timeout, output taken only as it arrives
  and the first and last 32 KB kept, and the Elf is told when the middle was left out), `KitCommandResult`.
- **`KitActivity.swift`** (~345 lines) — what Elfs did with kits during a reply: `SavedKitActivity` (run / save / inspect, status,
  progress lines, result preview, handed to the screen agent; decoded field by field), `KitActivityReport` (keeps one and sends each
  change), `KitActivityWording`, `KitActivityCard` (one line with a status badge, opened to its steps and result).
- **`KitInspectPageTool.swift`** (~160 lines) — `InspectPageTool` (`inspect_page`: a page's outline for writing page code; action mode;
  an outline marks the turn web-influenced; the turn's first outline carries `pageCommandManual`).
- **`KitRepair.swift`** (~210 lines) — background repairs of kit commands: `KitRepairRequest`, `KitRepairQueue` (held until the request
  is answered, one per command, only for code an Elf's save wrote,
  an automatic one once per version of the code), `KitRepairInstruction` (the repair task's instruction with the
  code), `FixCommandTool` (`fix_command`; a hand-written, imported or edited command refused), `KitRepairWording`.
- **`KitPageCodeRunner.swift`** (~1580 lines) — page commands' code in a web page: `KitPageBrowser`, `KitPageTab`, `KitPageConnection`,
  `KitPagePlacement` / `KitPagePlacementLesson` / `KitListCountVerdict` / `KitPageOpening` (background tab, checked once shown apart
  unless the visibility helper got every list to exactly its page's count in two background runs that agree, or shown apart; shown in
  front only when the user said yes, `show_page`, and the app they were in brought back after), `KitPageCodeChannel` (the seam),
  `KitPageCodeRules` (pure: kit sites with subdomains and www., the `page:` address with URL-encoded inputs, which browser, the
  result's text, the extension's details address), `KitPageCodeRunner` (sites and private checks, the browser brought forward, the page
  opened and waited for, user scripts allowed, "runPageCode" within the time left, Stop; `inspectPage` and `KitPageInspection` for the
  read-only "pageOutline"; `loadsWholePageFirst` and `KitWholePageLoad`, how its load ended; extension version checks; openTab /
  closeTab for a command's own tab and the run once more shown apart with its lesson and the better of the two results),
  `KitCompletenessRules` (item counts, the incomplete warning, the save's verdict), `LiveKitPageCodeChannel` (NSWorkspace and
  `BrowserExtensionBridge`; the small window lifted through `KitPageWindowRaiser`). The shown-apart run after a background run whose
  visibility helper fell short (`KitPageCodeRules.helperFellShort`) asks for its small window (`KitPageTab.shownApartWindow`, from
  openTab's `windowBounds` and `windowTitle`) to be lifted when covered, before its code runs.
- **`KitPageWindowRaiser.swift`** (~240 lines) — the fallback for a kit's small page window behind others: `KitPageOnScreenWindow`
  (with its window number and title), `KitPageShownApartWindow` (frame and title from the extension), `KitPageWindowSystem` (the seam:
  the app in front, on-screen windows front to back and AXRaise on one window; nothing that activates an app), `KitPageWindowRaiser`
  (`isCovered(windowFrame:windowsAbove:)`, more than half by the union of other apps' ordinary windows in front; `targetWindow`, the one
  browser window whose frame and title match, never a guess; `windowsAbove`; `raiseIfCovered`, never while the browser is the app in
  front), `LiveKitPageWindowSystem` (NSWorkspace's app in front, CGWindowList and Accessibility's AXRaise on the one window whose frame
  and title match, never activating the browser).
- **`KitActProtocol.swift`** (~310 lines) — `elfhub act`'s steps (`KitActStep`, `KitElementLocator`, `KitNamedElement`, `KitActCheck`),
  `KitActRequest` / `KitActResponse` (JSON), and `KitActArguments` (pure argument parsing with usage errors).
- **`KitActCommandLine.swift`** (~130 lines) — the binary's `elfhub act` mode: token and socket from the environment, one framed
  request and answer over the socket (waited for as long as the step may take, a `type` step's by its text's length), exit codes 0–3.
- **`KitActServer.swift`** (~330 lines) — the app's end: `KitRunStopSignal`, `KitActSession` (a run's token, deadline, Stop, whether
  it has ended, progress, failure, acting steps that worked, pointer to put back), `KitActSessionRegistering`, `KitActPeerRules`
  (only elfhub's own binary as this user; the wrapper script's text), `KitActServer` (the socket via `BrowserExtensionSocketServer`,
  the KitRuntime/elfhub-act wrapper, sessions, steps to the executor).
- **`KitScreenActionExecutor.swift`** (~1,310 lines) — performs each step with the hard lines checked first: `KitScreenControlling`
  (the seam), `KitFoundElement` (with every page it's in), `KitScreenActionExecutor` (open, wait, state, click — real pointer
  clicks on web content after scrolling and an on-top check, AXPress on native controls —, keys, type, checks, progress; the
  private-website line on the tab's page, the focus's pages and each element's or drop point's pages, and in a browser a page that
  can't be told refused), `AccessibilityKitScreenController` (the real one: elements by DOM id or role/title, the open panel and Go
  to Folder field, the extension's connection).
- **`AccessibilityElementMatching.swift`** (~250 lines) — pure: `KitToggleState`, `KitPageChain`, node and window facts, `find` (DOM
  id, else role and title, breadth first within 60 levels / 8,000 nodes), `allNodes` (every match, same order),
  `indexOfFrame(nearest:among:)` (the nearest frame within 24 points of a spot; for `--near`), `isFolderPickerWindow`,
  `toggleState(fromAccessibilityValue:)`, `pageChain` (every web area among a node's own parents up to the application, within 256
  nodes), `readablePageAddress(fromAccessibilityValue:)` (an AXURL that tells the page, else nil).
- **`ElfhubEntryPoint.swift`** (~30 lines) — `@main`: `elfhub act …` runs `KitActCommandLine` and exits; otherwise `elfhubApp.main()`.
- **`BrowserExtensionBrowserLane.swift`** (~815 lines) — the browser lane's requests to the extension (1.13.0), for the screen agent's
  browser steps: typed results (`BrowserLaneNumberedOutline` / `BrowserLaneNumberedElement`, never a value, a frame with its `frameOrigin`;
  `BrowserLaneLocation` with its screen frame and centre; `BrowserLaneFillResult`, never the field's text),
  `BrowserLaneSensitiveField` (password, one-time code, card, identity number, bank account), `BrowserLaneFieldRefusal` (those, and
  hidden, disabled, read-only, covered, not a text field, too long), `BrowserLaneError` (`explanation`; `elementGone`,
  `elementChanged`), `BrowserLaneRules` (pure: `minimumExtensionVersion` 1.13.0, the extension's words → errors, payload decoding
  with each field classified again by its name and a payment processor's frame made a card field, `shownText` hiding personal
  numbers), `BrowserLaneHosts` (hosts compared lowercased, an IPv6 address without brackets), `BrowserLaneScreenGeometry` (pure:
  viewport placed on screen from window metrics, device pixel ratio and the display's scale), `BrowserLaneExtensionChannel` (the
  bridge, faked in tests), `BrowserLaneClient` (version gate, ping, private-website refusal before asking and on the answer, host
  re-checks, the outline's role and name sent with locate and fill, personal numbers hidden while that's on) and
  `BrowserExtensionBridge.numberedOutline` / `locate` / `fill`; `activeTabHost(on:)` for the steps' address checks.
- **`ScreenAgentBrowserSteps.swift`** (~870 lines) — the screen agent's browser steps: the four tool definitions (browser_outline,
  browser_click, browser_fill, browser_scroll_to; added only when offered at a sub-task's start), `BrowserElementStepTarget` /
  `BrowserElementStepDelivery` (a fill's or scroll-to's element as the gate judges it, and the extension's part once allowed), the
  `BrowserStepLane` seam (extension and Accessibility, faked in tests), `BrowserStepRules` (pure: the outline's fenced text, the
  click's placing from the web area and cross-check, the hit-test verdict with role and name, secret fields, lane errors' meaning,
  the words and action-log entries) and `LiveBrowserStepLane` (the one connection of the browser in front, the web area, the
  system-wide hit test with 2 parents). `ComputerUseSession` sequences the steps.
- **`BrowserLaneSensitiveFields.swift`** (~160 lines) — `BrowserLaneSensitiveFieldClassifier`: page_map.js's `sensitiveFieldKind`
  mirrored (its word patterns source for source, JavaScript's ASCII `\b` rewritten for ICU; words folded the same way: camelCase
  split, lowercased, separators made spaces, accents off), so elfhub classifies a field again from its name and type (and A6 can
  from Accessibility) before typing; `BrowserLanePaymentFrames`: the payment processors' frame hosts (the same list as page_map.js)
  and `isPaymentProcessorOrigin`.
- **`BrowserExtensionSettingsRow.swift`** (~185 lines) — Settings › Tools and capabilities › Acting on your screen › "Browser
  extension": status badge, description, `BrowserExtensionBrowserList`, and once set up Show folder and Remove. `BrowserExtensionReloadRow`:
  What's new's narrow row — status, Reload per connected browser, a link to Settings when never set up.
- **`BrowserExtensionBridge.swift`** (~885 lines) — the app end of the extension's native messaging: `NativeMessageFraming` (pure:
  4-byte little-endian length + JSON, `IncrementalDecoder`, a declared length over 8 MB refused), `ChromiumBrowserList` (the
  Chromium browsers in one place: `knownBrowsers` bundle id + app name + Application Support profile folder for Setup, Edge's
  Beta, Dev and Canary included; `bundleIdentifierPrefixes` derived from
  `AccessibilityElementLocator`'s list without the non-Chromium browsers (Safari, the Firefox family, Zen, Kagi, DuckDuckGo) or
  Comet and Atlas, which the bridge doesn't accept), `BridgePeerFacts` / `BrowserExtensionBridgePeerRules`
  (pure `acceptance(for:)`: same uid, `/usr/bin/nc`, parent a running Chromium app; `facts(forConnectedSocket:)` via getpeereid,
  LOCAL_PEERPID, proc_pidpath, proc_pidinfo), `BrowserExtensionBridge` (`@MainActor` `ObservableObject`, `shared`,
  `productionSocketPath` = ~/Library/Application Support/elfhub/browser-bridge.sock, injectable socket path and peer validator;
  `connections` with each browser and hello, `connectedBrowserNames`, published `isListening` and `lastStartError`,
  `request(_:elementIdentifier:on:timeoutSeconds:)` matched by id, failed at once when its connection closes; a browser that quits
  has its connections dropped (`dropConnections(ofTerminatedBrowserProcessIdentifier:)`, injectable notification center); started
  in `CompanionManager.start` outside the test host, stopped in `stop`) and
  `BrowserExtensionSocketServer` (POSIX socket, 0600, accept and reads by DispatchSource on one serial queue, events to the main queue;
  `isSocketAnswering(at:)` — a live socket is another elfhub's and is left alone; accept failures pause accepting for 1 s).
- **`ExtensionBrowserPageSource.swift`** (~640 lines) — read_page / click_element through the extension: seams
  (`ExtensionPageSourceEnvironment`, `BrowserExtensionConnecting`), `ExtensionPageGeometry` (viewport CSS px → global points by the web
  area's frame), `ExtensionPageMapBuilder` (pure: payload → `BrowserPageMap` in the Accessibility path's role and state words, ≤ 400,
  more listed only at the extension's 1,000 cap or past 400), `ExtensionPageAddressMatching` (pure: the same address without its
  fragment), `ExtensionBrowserPageSource` (the same refusals, the focused connection even when it is the only one, private checks on
  the ping's and the returned address, the front window's web-area address must match, scrollIntoView with role, name and the map's
  document token re-checked), `LiveExtensionPageSourceEnvironment` and `CompositeBrowserPageSource` (extension first, Accessibility
  on unavailable, never after a privacy refusal; clicks go to the source that made the map; what `ComputerUseLiveScreen` uses).
- **`BrowserPageReader.swift`** (~520 lines) — read_page: the whole browser page from Accessibility. `BrowserPageElement` /
  `BrowserPageMap` / `BrowserPageReading` (Sendable values), `BrowserPageSource` (`readPage`, and `frameAfterBringingIntoView` for
  click_element with no Accessibility types in it; `ExtensionBrowserPageSource` is the other one); the builder's
  `pageHost(fromWebAreaAddress:)`, `elementName`, `firstStaticTextBelow` and `interactiveRoleName(of:)` are shared with
  click_element so both recognise a page and a control the same way,
  `BrowserPageReadingRules` (the three refusal reasons, limits: 400 controls, 40 headings, 3,000 characters of text, each text piece
  cut to 20,000 and each heading, name and value to 2,000 so a megabyte-long text can't stall the formatter; `refusalReason`:
  elfhub or a blocklisted app in front or a private website → kept private, not a browser → use the screenshot),
  `BrowserPageMapBuilder` (pure, generic over the node: links, buttons, fields numbered in reading order with name from title →
  description → static text ≤3 levels down, http(s) link addresses, state words with the raw value, never a password field's;
  headings; the page's own text outside controls, whole pieces until 3,000, " · "; a nameless password field never named by its
  text), `BrowserPageFormatter` (pure: fenced `<page-marker>` text, host — “title”,
  rows "[N] role “name” → host/path (on screen|above|below)", link addresses without scheme, query or fragment, everything cleaned and
  personal numbers hidden when asked — in the page's text also a value judged with the piece before it as its label, then cut) and
  `AccessibilityBrowserPageSource` (`@MainActor`: refusals, the walk off the main thread, the
  latest map's `AXUIElement`s by number — `elementNode(number:inMapWithIdentifier:)`, for a later step to find element N again).
- **`ComputerUseSession.swift`** (~3,250 lines) — One multi-step run on the screen (a screen agent's sub-task, foreground or
  background): `ComputerUseSession` runs each model round's screen calls in order (`stepsTaken` counts the rounds that acted or looked,
  waits apart; a round counts the moment its first action is performed, so a round that Esc, a declined card or the user's own step
  ends partway still counts beside the action it listed — steps are rounds, while the numbered step lines are actions) (a key repeat
  that stops partway records the presses that did happen as one step, "press tab ×3", and its result text begins "(3 of 5 were done
  before this.)") (a round can also be fed a call at a time while the reply streams: `beginRound` / `runCallInCurrentRound` /
  `finishRound`; each round's acting and settling times are logged) (stops at the first failure, the rest "Not executed"), ends a round
  that acted with one fresh screenshot of the same display after it settles and whether it changed, holds back a click whose target
  area changed a lot since the screenshot the model saw (`ScreenshotRegionComparison.isStale`: ≥30% of the 240-point square around it,
  or half the small patch right at it, comparing that screenshot's unmasked copy, `CompanionScreenCapture.comparisonImageData`, with a
  frame leaving out the same windows, `captureComparisonFrame`; the same click asked again after the fresh screenshot goes through, for
  things that keep moving), answers each performed step with its receipt instead of "OK." ("did: click “Export…” (button) in Numbers
  (example.com) ×3.") and records its steps for the history from the receipts (typed text only as a length), counts its own time on the
  screen (each call's time minus its waits and approval cards, plus the look after a round that did more than wait) and the approval
  cards' waits and count into the request's budget (`requestBudget`; its own budget when none is given), applies the guard;
  `ComputerUseScreen` (pretend screen in tests) and `ComputerUseLiveScreen` (capture + the coordinator, settle by fingerprint, the
  window's controls read alongside each screenshot's capture; its waits go through the coordinator so sleep or a lock ends them; every
  capture, Accessibility read and settle sleep goes through `ComputerUseScreenCapturer`, `.live` in the app and the test's own in
  tests; each capture checks the screen before and after (settle frames are checked before they're taken and are never sent) and throws
  `ComputerUseScreenUnavailableError` rather than return a picture of a screen that's asleep, locked or another user's, and
  `describeInterface`'s own read of the window's controls checks it the same way and gives nil). A step, wait or look (screenshot,
  zoom, read_page, the settled look) ended by sleep, a lock or a user switch ends the run as the user's step, keeps the refused step
  for "continue" and sets `screenUnavailabilityThatEndedTheRun`. With a `traceRecorder` it tells the run trace each step and frame (one
  extra capture between a round's steps, never replacing `latestCapture` and not counted as the run's time; a plain capture for a last
  step no look follows). `.readPage` asks the screen for the page (`readBrowserPage`), answers with `BrowserPageFormatter`'s text (or
  the reason, without stopping the round), keeps `latestBrowserPageMap` (nil after a failed read), and a round that only read the page
  uses no step (`recordPageReadOnlyRound`; 30 such rounds a request, then read_page is refused as a failed step,
  `noPageReadsLeftReason`); a round that only held a step for a check uses none either (`recordHoldOnlyRound`);
  `ComputerUseLiveScreen.browserPageSource` (an `AccessibilityBrowserPageSource` by default). `.clickElement`
  (`clickBrowserPageElement`): no map → "call read_page first.", a number not in it, the page changed or the element not scrollable
  into view → refused as a failed step; asleep or locked → the user's step, nothing scrolled; otherwise the screen finds it again
  (`browserPageElementFrameAfterBringingIntoView`), a fresh capture when it scrolled (the trace's before for the click, `latestCapture`
  unchanged; the element read again after it, moved > 2 points → captured once more, still moving → refused; a failed capture is a
  refused step in the trace too), its centre → that capture's pixel (`coreGraphicsDisplayBounds(of:)`; off that display → refused),
  then the same `performScreenAction` as a model's click (target check against that capture, consent, receipt, one step).
- **`ComputerUseWakeGuard.swift`** (~175 lines) — Keeps the Mac awake during a run and reports sleep, lock and user switching:
  `ComputerUseScreenUnavailability` (went to sleep / only the display slept / screen locked / switched to another user, with the reason
  told to the Elf; `fromSessionState`), `ComputerUseScreenUnavailableError`, the `ComputerUseWakeGuarding` protocol,
  `SystemComputerUseWakeGuard` (the IOKit `PreventUserIdleDisplaySleep` assertion "elfhub is working on your screen", NSWorkspace and
  distributed lock notifications, `CGSessionCopyCurrentDictionary`; nothing in the unit-test host) and `InertComputerUseWakeGuard` (the
  test host's, via `ComputerUseWakeGuards.forThisProcess`).
- **`AccessibilityControlSearch.swift`** (~280 lines) — The screen agent's `find_control` and `read_window_text`:
  `ComputerUseScreenTextReading` (read / not read with why), `AccessibilityControlSearch` (refused under Secure Event Input, in elfhub,
  privacy-blocked apps and browsers; controls of known roles matching by title or a non-secure value, at most 20; the window's text from
  its focused non-secure text area, else its static text and headings; ≤ 8,000 characters, personal numbers masked, fenced with
  `UntrustedContentFence`) and the `AccessibilitySnapshotter` extension that reads the front app's whole window (30 deep, 5,000 nodes, 1 s).
- **`ComputerUseClipboard.swift`** (~370 lines) — The screen agent's clipboard: `ComputerUsePasteboard` (system / in memory in the unit-test
  host via `ComputerUsePasteboards.forThisProcess`; the system one saves only types copying apps write up front, never file promises),
  `ComputerUseClipboardRules` (concealed and transient types, 8,000-character caps, which steps may change it — ⌘C, ⌘X, Copy and Cut
  menu items — and which paste) and `ComputerUseClipboardKeeper` (saves the user's items once before the run's first step of any kind,
  never concealed or transient ones; records the change count after every step, a late copy alone included; `read_clipboard` returns
  only what the run's copy steps put there; puts the user's clipboard back at the end of each sub-task, a second after a last paste,
  only while it holds what the run put there).
- **`MenuBarPathResolver.swift`** (~310 lines) — `choose_menu_item`: a menu path ("File > Export > PDF", 2–6 levels, `>` or `›`) matched
  case- and accent-insensitively against the front app's menu bar (`MenuBarNode`, `AccessibilityMenuBarNode`); found, disabled, not found
  (with that level's titles, fenced; none listed in browsers) or ending at a submenu; only the leaf item is pressed (no menu opened);
  `MenuBarCommandPerformer` refuses elfhub itself, privacy-blocked apps and without Accessibility.
- **`ComputerUseDisplayFollowing.swift`** (~90 lines) — Following a run's app to another display: `ComputerUseDisplay`,
  `ComputerUseDisplayChoice` (the display holding most of the front window of a non-elfhub, non-blocklisted app; a tie keeps the current
  one; the "now on another screen" note), `connectedDisplays`, `frontmostWindowFrameToFollow`. The capture filters apply on every display.
- **`ScreenAgentMarkedArea.swift`** (~85 lines) — The area the user drew around, passed to the screen agent (`marked_area` on
  `hand_to_screen_agent`): converted from the Elf's screenshot coordinates to display points and into the screen agent's own (dropped
  when off that screenshot or on another display), with its prompt line.
- **`ScreenAgentEffortPolicy.swift`** (~60 lines) — Effort per sub-task, chosen once at the start of each hand-over: medium, high when the
  sub-task's words send, delete, pay, buy, publish (ConsentPolicy's keywords, close/quit aside), run long (> 200 characters) or have three
  parts or more; sent as a per-message effort change after the first user message (Claude models on the per-message effort list), so the
  top-level effort and the prompt cache never change mid-run.
- **`ScreenAgentProgressNotes.swift`** (~40 lines) — Progress notes between screen steps (Claude's thinking "updates" display, on the models
  that write them): one line of ≤ 90 characters (`ScreenAgentProgressNoteText`), spoken at most every 45 s with spoken updates on
  (`ScreenAgentProgressNoteSpeaker`); shown in the pill and under the live run, kept in memory only.
- **`ComputerUseFeedbackSettings.swift`** (~25 lines) — `ComputerUseFeedbackSettings`: the two "quiet screen work" switches
  (`speaksUpdatesWhileActing`, `showsMarksWhileActing`), both read as on unless set off; Settings › Tools and capabilities › Acting on
  your screen has a row for each (`SpeakUpdatesWhileActingSettingsRow`, `ShowMarksWhileActingSettingsRow`).
- **`ComputerUseRunTrace.swift`** (~1060 lines) — Run traces, for replaying a screen agent sub-task: `ComputerUseRunTraceSettings`
  (`recordsComputerUseRunTraces`, off by default), `ComputerUseRunTrace` / `ComputerUseRunTraceStep` (Codable, decoded field by field
  with defaults; kind — `.readPage` kept as "read the page (N elements)" or "page not read", never page text; click_element is a
  `.click` —, outcome and reason, record line, target and drag end in screenshot pixels, typed length, seconds waited,
  before/after file names, the round's model text), `ComputerUseRunTraceStore` (`RunTraces/<sub-task id>/` under Application Support, a
  throwaway folder in the test host; list, load, image URLs, delete one or all, total and per-trace size, the 1 GB oldest-first cap,
  leftover frames without `trace.json` removed except the trace being recorded, Show in Finder) and the `@MainActor`
  `ComputerUseRunTraceRecorder` (frames deduplicated and written off the main actor in order; `finish` takes the whole run's typed
  text and personal numbers out of the round words and sub-task, writes `trace.json`, then applies the cap).
- **`ComputerUseRunReplayView.swift`** (~935 lines) — Replaying a run trace: `ComputerUseRunReplayPlayback` (pure: step and side,
  before-then-after frames at 1.5 s, stepping pauses, playing from the end starts over), `ComputerUseRunReplayMarker` (pure: ring for clicks
  and moves, line for drags and scrolls, placed from screenshot pixels into the view), `ComputerUseRunReplayWording` ("typed N characters",
  outcomes, a sleep or lock as the run's end, header and list lines), `ComputerUseRunReplayAvailability` (`hasTrace` and the trace still on
  disk), the `ComputerUseRunReplayView` sheet (steps list, frame with `BeforeAfterPicker` and marker in `DS.Colors.textPrimary`, placeholder
  for a missing frame, controls with ← / → / space / Esc) and `ComputerUseRunTraceListSheet` (Settings' "Replays…": newest first, Replay and
  Delete… with a confirmation).
- **`ComputerUseToolCallTranslator.swift`** (~610 lines) — Pure: Claude's computer toolset members (a click, drag or scroll's `text` = keys
  held) and the extended `perform_screen_action` (`modifiers`) (`computerUseStepToolDefinition`, in the model's coordinate convention) →
  `ComputerUseStepCommand` (act ×repeat, screenshot, zoom, wait, cursor position, read page, click element N, refuse with a reason);
  `read_page`, `click_element` (a whole number ≥ 1, else refused) and `open_app_or_website` count as screen calls (`isComputerUseCall`).
- **`ConversationHistoryBudget.swift`** (~60 lines) — The history sent with each turn within a size budget: messages shortened (start and
  end kept), the total capped oldest first, the newest exchange always kept.
- **`LanguageModelUsage.swift`** (~760 lines) — Model usage: `LanguageModelTokenPrices`, `LanguageModelPriceList` (the bundled
  `LanguageModelPrices.json`, model matching), `LanguageModelPricing` (price list, reported cost, on this Mac — `isHostOnThisMac` —,
  ChatGPT plan, unknown), `LanguageModelUserPrices`, `LanguageModelUsageTotals` / `Entry` (provider-keyed) / `Summary`,
  `LanguageModelUsageLedger` (daily totals saved on this Mac in `language-model-usage-v2.json`, migrating the old file once, or setting
  an unreadable one aside; unreadable entries kept; `hasUnreadableUsage(inMonthKey:)`), `SpendLimitEnforcement` and
  `UsageRecordingLanguageModelProvider` (also the spend-limit backstop before each request).
- **`LanguageModelUsageMigration.swift`** (~150 lines) — `LanguageModelUsageEntryVersion1` (what builds before phase 3 wrote),
  `LanguageModelUsageMigration` (version 1 model keys → provider identity, entries and user prices moved to their providers) and
  `LanguageModelUserPrices.migrateVersion1KeysIfNeeded`.
- **`UsageProviderIdentity.swift`** (~200 lines) — `UsageProviderIdentity` (which provider served a request: a service, a custom host,
  ChatGPT plan, on this Mac or other custom endpoints; one JSON string; `forLanguageModel`, `forSpeechEndpoint`, `customHostName`,
  `canBeMarkedFree`), `ServiceAccountProvider.priceListName`, `UsageModelKey` (provider-scoped model keys), `UsageSpendItem` /
  `UsageSpendTotals` (what spend limits add up; `totalDollars(of:)` in storage-key order) and `PriceListModelMatching` (exact or
  dated/suffixed model ids, longest wins).
- **`UsageLedgerFileStorage.swift`** (~195 lines) — How both usage files are read and written so nothing a newer build wrote is
  lost: `UsageLedgerFileReadResult` and `UsageLedgerFileStorage` (`read`: each entry decoded on its own, unreadable ones kept as their
  JSON with their day; a file that isn't JSON, has no `entries` or a newer `version` is wholly unreadable; `fileData`: readable entries,
  then the unreadable ones as read; `setAsideFileName` / `setAsideDays` / `setAsideUnreadableFile` / `removeSetAsideCopies` for
  `<name>.unreadable-<yyyy-MM-dd>.json`; `unreadableUsageMayBelong` / `monthKey(ofDay:)`, the month rule both ledgers share).
- **`SpendLimitPolicy.swift`** (~170 lines) — The pure spend-limit decision: `SpendLimitScope`, `SpendLimits`, `MonthSpend`,
  `SpendLimitStanding`, `SpendLimitDecision` (allow, approaching at 80%, stop), `SpendLimitPolicy.hasReached` / `isApproaching` (the
  boundary, within a billionth of a dollar, shared with the page's meter) and `SpendLimitPolicy.decision` (free providers never
  limited; the provider's limit is reported before the total; an unreadable month stops only where a limit applies), plus
  `UsageDayRange` and `SpendLimitMonth` (local calendar months: key, day ranges, name).
- **`SpendLimitStore.swift`** (~130 lines) — `SpendLimitStore` (`@MainActor`, UserDefaults on this Mac): the monthly limits (per provider
  and total, each at most `largestLimitDollars`, $1,000,000), private-network hosts marked free (read back only for identities that
  `canBeMarkedFree`), limit notices already shown (this month's only; `forgetNoticesShown` for Reset usage) and the month whose
  unreadable usage the user accepted; `shared` uses a throwaway suite in the test host.
- **`UsagePageModel.swift`** (~475 lines) — The pure data of Settings › Usage and limits: `UsagePeriod` (this month, last month, 7 days,
  today, all time and their day ranges), `UsagePageModel.build` (one pass over both ledgers' entries: `UsageMonthHeader`,
  `UsageProviderCard` per provider with use or a limit, free ones last (no limit), its `UsageModelRow`s, month dollars as the gate adds
  them, unpriced rows, requests without token counts, the not-counted warning from this month's unpriced use, its `chartSeries`,
  `kindsOfWork`), `UsageChartModel` (bars per day, per month for
  all time, none for today, free providers left out) and `UsageChartColorSlots` (the top four all-time spenders keep a colour slot).
- **`SpeechLayerUsageIdentity.swift`** (~115 lines) — `SpeechLayerUsageIdentity`: the one function for the provider a speech-to-text
  choice is billed under and the two for the voice's (main mode, Elf choice) plus `paidVoice` (readiness included), the identities the
  speech senders record under; `SpendLimitGate.checkSpeechToText` / `checkVoice` and `SpendLimitCheck`'s `speechToTextRefusalPillText` /
  `voiceSkippedPillText`.
- **`SpendLimitGate.swift`** (~560 lines) — `SpendLimitGate` (`@MainActor`; `shared` on the shared store and ledgers): `monthSpend()`
  adds this month's spend from both ledgers (always-free and marked-free providers left out, unpriced items adding nothing, unknown
  while a ledger holds unreadable usage the user hasn't accepted — `hasUnreadableUsage` / `isMonthSpendUnknown`, the rule the Usage
  page reads too) and `check(_:)` / `check(languageModel:)` decide with `SpendLimitPolicy` (nothing added up
  without a limit), raising each `SpendLimitNotice` once per month and limit value through `onNotice` (`raisingNotices: false` is the
  fallback chain's quiet check: nothing raised or recorded); `SpendLimitReachedError` (every chat, pill, spoken, speech-to-text, Dictate
  and voice line for a stop; `stoppedConfigurationIdentifier`, set by `admitTurn` and the store's `spendLimitCheckTellingTheUserAtAStop`),
  `SpendLimitNotice(stoppedBy:elfIdentifierAnsweringOnItsOwnModel:)` (a stopped turn's banner) and when a notice no longer holds,
  `countsTowardSpendLimits`, `SpendLimitCheck` and `SpendLimitRouting` (`admitTurn`: the one notifying check on the chain's choice, and
  phase 4's stop as the last resort; the turn pipeline calls it at a turn's start and before each restart).
- **`SpeechServiceUsage.swift`** (~440 lines) — Speech and voice usage (an entry's `costApplyingUserPrice`, shared with the Usage
  page): `SpeechUsageLayer`, `SpeechServiceUsageTarget` / `Report` /
  `Reporter`, `SpeechServicePriceList` (the bundled `SpeechServicePrices.json`), `SpeechServicePricing` (billed seconds, minimum per send),
  `SpeechServiceUserPrices`, `SpeechServiceUsageTotals` / `Entry` and `SpeechServiceUsageLedger` (`speech-usage.json`, `spendItems`;
  unreadable entries kept, an unreadable file set aside, `hasUnreadableUsage(inMonthKey:)`).
- **`SpeechToTextUsageCounting.swift`** (~255 lines) — Speech-to-text seconds counted where the audio is sent:
  `SpeechToTextSessionTally` (locked, any thread: audio sent, or connection time for AssemblyAI by a monotonic clock; reports once
  when the session ends, only if the connection opened), the services' usage targets (`.assemblyAIStream`, `.openAILiveStream`,
  `.elevenLabsScribeStream(model:)`, `.elevenLabsScribeBatch`) and `OnThisMacTranscriptionUsageCountingProvider` (Apple's recognition
  or a downloaded model, every property and session passed through, each buffer counted as free on this Mac).
- **`SpeechServicePrices.json`** — dated speech-to-text (per hour) and voice (per million characters) prices with their sources; edit it
  to correct a price, not the code.
- **`LanguageModelUsageViews.swift`** (~285 lines) — The pieces of Usage and limits other screens share: number formatting
  (`LanguageModelUsageFormatting`), `UsageAmountText` (the one reading of a typed amount, for limits and prices, and its preview), and
  the price sheets for a model without a price (`LanguageModelPriceEditorSheet` per million tokens; `SpeechServicePriceEditorSheet` per
  hour of audio or per million characters).
- **`UsageAndLimitsViews.swift`** (~1705 lines) — Settings › Usage and limits: `UsageAndLimitsPage` (month header against the total
  limit, unreadable-usage banner, saving-suspended note, page-level period picker, Reset usage…, the page's words and its small
  decisions as statics: the editor's opening, Reset, which cards offer Check balance), `UsageSpendChart` (`buckets(from:calendar:)`,
  Swift Charts stacked bars in the chart colours with a rounded top cap, legend, hover readout), `UsageProviderCardView` (limit meter,
  Check balance on press, unpriced and no-token-count lines, Mark free, model rows with Set price…), "What used the models",
  `SpendLimitEditorSheet` (`limitDollars`, `limitErrorText`), `UsageLimitMeterState`.
- **`ServiceAccounts.swift`** (~980 lines) — Keys saved once: `ServiceAccountProvider` (what each service's key powers, key pages, hosts and
  presets), `ServiceAccountKind` (`forLanguageModel`: nil only when the model takes no key), `ServiceAccount`, `ServiceAccountSlot`,
  `ServiceAccountResolver` (pure), the secret storages (Keychain; in memory for tests), `ServiceAccountStore` (accounts, slots, keys per
  use, usages, importing older builds' keys), `ServiceAccountMigration` and `ServiceAccountKeyCheck` ("Check key").
- **`ServiceAccountViews.swift`** (~230 lines) — `AccountKeyPicker` (the key control every editor uses), `AccountAddGroup` (the groups of
  the Add a key grid), `ServiceAccountRemovalFallback`.
- **`ProvidersAndKeysSettingsView.swift`** (~820 lines) — Settings › Providers and keys: `ProviderKeyRow` / `ProviderKeyRows` (keys
  grouped one row per provider, each with its `usageProviderIdentity`, On this Mac for a host there), `ProviderMonthSpendLine` (the
  month's spend and limit line, and a reached total limit), `ProvidersAndKeysSettingsContent` (the ChatGPT sign-in, each provider's keys
  with what uses them, its month spend and Set limit…, per-row Check balance on press, Add another key, the key editor and removal flow,
  Add a key, the Add custom endpoint menu).
- **`ElevenLabsScribeTranscriptionProvider.swift`** (~720 lines) — ElevenLabs Scribe realtime speech recognition:
  `ElevenLabsScribeProtocol` (pure: the model, v3 Live by default or v2 Realtime, chosen in the Scribe row's editor; address and
  keyterms within the budget, audio sent in chunks of at least 100 ms, the committing chunk ending in silence, `previous_text`
  (≤ 50 characters) on the first chunk, warnings that don't end the session read as advisory), `ScribeCommitScheduler` (pure: a long
  take commits at the first 0.2 s pause after 20 s, or at 30 s; at every pause when typing as you speak) and the streaming session
  (gives up on a service not ready in 8 s; closes its socket when it fails), whose answer at key-up waits for every commit sent (one
  given at the grace deadline or after the socket broke says it is incomplete); the provider wraps it in
  `RecordingFallbackTranscriptionSession`, with batch scribe_v3 behind it, and counts the audio the socket is sent under the take's
  model (`.elevenLabsScribeStream(model:)`), on one tally the session also adds each commit's 0.35 s of silence to.
- **`ElevenLabsScribeBatchTranscription.swift`** (~265 lines) — Scribe's batch endpoint (`POST /v1/speech-to-text`, scribe_v3):
  `ElevenLabsScribeBatch` (pure: the "Dictate with Scribe v3" setting, which takes use it, the multipart body without audio events or
  timestamps, keyterms within the batch limits and ≤ 5 words, and the answer: `[pause]` and audio too short are no words, refused
  keyterms retried once without them) and `ElevenLabsScribeBatchTranscriber` (silence gate, M4A, redirects refused; each send answered
  2xx counted under `.elevenLabsScribeBatch`, so a refused-keyterms send isn't and its resend is; tests replace its request sender).
- **`RecordingFallbackTranscription.swift`** (~530 lines) — `TakeRecording` (pure: the take's 16 kHz audio and its audible seconds,
  ≤ 10 minutes), `RecordingFallbackDecision` (pure) and `RecordingFallbackTranscriptionSession`: wraps a stream
  (`LiveTranscriptionStream`, made at once and opened in a task of its own while the take records from the first buffer; audio waits
  for it, ≤ 30 s), keeps the recording, and when the stream fails, never opens, answers nothing to over 2 s of speech, or answers
  incompletely (`InnerTranscriptionStreamCallbacks`: the inner session's final answer says whether it is complete), transcribes the
  recording once at key-up with the same service's file endpoint (an incomplete answer's words are kept if that gives none or fails);
  over the cap, an answer without words says the take was too long; or records only (Dictate with Scribe v3). Its `streamUsageTally`
  counts each buffer as it reaches the opened stream (`AudioCountingStreamSession`), reported once when the take ends, only if the
  stream opened; the recording's upload is counted by its uploader.
- **`OpenAILiveTranscriptionProvider.swift`** (~725 lines) — OpenAI live speech recognition (`gpt-live-transcribe`) with an OpenAI key:
  `OpenAILiveTranscriptionProtocol` (pure: the transcription socket, the `session.update` with keywords and language and no turn
  detection, 24 kHz audio in chunks of ≥ 100 ms, server messages and friendly errors), `OpenAILiveTranscriptItems` (pure: items in commit
  order), `OpenAILiveCommitScheduler` (pure: a 0.6 s pause after ≥ 1 s of speech, or 30 s), and the session (refused vocabulary or
  language retried once without; gives up on a service not ready in 8 s and closes its socket when it fails; the answer at key-up
  waits for every commit, and one given at the grace deadline or after the socket broke says it is incomplete), wrapped in
  `RecordingFallbackTranscriptionSession` with gpt-transcribe behind it; the audio the socket is sent counts under
  `.openAILiveStream`, the recording's upload under gpt-transcribe.
- **`ProviderAccountBalance.swift`** (~520 lines) — What's left on the user's accounts, for providers whose API reports it with an ordinary
  key: `ProviderAccountBalanceService` (OpenRouter `GET /api/v1/key` — the key's limit or spend; DeepSeek `GET /user/balance`; ElevenLabs
  `GET /v1/user/subscription` — characters left; matched by preset or address), `ProviderAccountBalanceParsing` (pure),
  `ProviderAccountBalanceAccounts` (one per saved key of those services, listing what uses it; shown on Settings › Providers and keys) and
  `ProviderAccountBalanceChecker` (asks only when the user presses Check, never in the unit-test host). Anthropic, OpenAI and Gemini need
  admin keys for this, and OpenRouter's account credits a management key, so they aren't asked.
- **`LanguageModelPrices.json`** (~130 lines) — Prices per million tokens (input, cache write, cache read, output, long-prompt cards) and
  web search, dated, with the `sources` each newer provider's prices were read from — edit to correct or add prices.
- **`ComputerUseLoopGuard.swift`** (~430 lines) — Pure run limits: `ComputerUseRunLimits` (steps from Settings, 15 by default; active time
  12 s a step; waits up to 5 min each, 30 min and 30 wait-only rounds a request; 30 rounds of only reading the page a request; model
  rounds a run needs), `ComputerUseRequestBudget` (one
  per request, shared by its sub-tasks, deterministic — callers pass in seconds: steps, active time, waits, wait-only rounds, approval waits
  and cards; `refusalForWait(seconds:now:)` — too long, the waiting used up, or ending past the deadline —, `outOfTimeReason` naming the
  request's allowance, `isPastDeadline(now:)`, `foregroundDeadline`) and the guard (per sub-task steps and failures against the shared
  budget; wait-only rounds use no step, waits don't count as active time), 3 failures in a row (repeating an action is never a reason to
  stop), `ComputerUseRunLimits.forSubtask(maximumSteps:)` for any 1–250 step count (each screen agent sub-task; `current()` is the whole
  request's budget); `ScreenshotFingerprint` (16×16 brightness grid: a ticked checkbox counts, a blinking cursor doesn't).
- **`ScreenActionParsing.swift`** (~305 lines) — Pure parsing of `[CLICK:...]`/`[KEY:...]` tags into ordered actions. Unit-testable; covered
  by `elfhubTests`.
- **`ScreenActionSynthesizer.swift`** (~625 lines) — Posts tagged synthetic mouse/keyboard events (click, right-click, triple-click, drag
  that always lets go, pointer move, clicks, drags and scrolls with keys held (`performWithModifierKeysHeld`: real modifier presses, every
  pointer event carries them, always released; the user's own key and click presses meanwhile are swallowed so they don't pick up the held
  keys, and push-to-talk ignores elfhub's own key events; only clicks, drags and scrolls may be wrapped;
  `CompanionScreenAction.withModifierKeys`, judged like the click itself), scrolls by a set distance — tenths of the screen — as continuous
  pixel events in ≤40-point steps aimed at the target, so every app moves the same amount, async flag-safe typing, shortcuts with real
  modifier presses, scroll) with Accessibility permission; strict, layout-aware key-combo parsing (`resolveKeyCombo`, `UCKeyTranslate`);
  pointer restore. Pauses are async, never blocking.
- **`ScreenAgentSettings.swift`** (~110 lines) — Which model the screen agent uses: `ScreenAgentSettings` (pure: the remembered choice,
  `canActOnScreen` = sees images and calls tools, `configuration(...)` = the chosen model when ready and able, else the Elf's own when able,
  else none; `settingsDetail(...)` = the settings row's line, saying when acting is unavailable: a main model without tool calling can't
  hand over at all, and with nothing chosen a main model that can't act needs a pick here; `privacyOriginConfiguration(...)` = the model the
  cloud tick is judged against: the chosen model when the work starts from it, else the Elf's own, never a fallback answering for it) and
  `ProviderConfigurationStore.screenAgentSelection(elfTurnConfiguration:elfPrimaryConfiguration:excludingConfigurationIdentifiers:)` /
  `screenAgentConfiguration(elfTurnConfiguration:elfPrimaryConfiguration:)` (looks the choice up, then the fallback list's models that can
  act on the screen). Chosen in Settings › Tools and capabilities, "Model for screen work" (a remembered model that was removed or can no
  longer act shows as the default).
- **`ScreenActionPanelControls.swift`** (~290 lines) — Small SwiftUI controls (action mode toggle, the Ask first / Auto / Allow all picker —
  "Allow all" only after a warning — with a line on what each does, and the consent card) embedded in `CompanionPanelView` and Settings ›
  Tools and capabilities.
- **`ScreenActionApprovalPanel.swift`** (~270 lines) — The approval popup: `ScreenActionApprovalPanelManager` (follows `pendingConsent`, a
  key-able non-activating floating panel on the target's screen, closed before an approved step fires), `ScreenActionApprovalPanelPlacement`
  (pure: bottom center, top center when the target is low) and `ScreenActionApprovalPopupView` (the asking Elf, what it wants to do, a
  warning for sends and deletes, Go ahead ↩ / Cancel Esc, Return only after 0.6 s).
- **`DesignSystem.swift`** (~1715 lines) — The brand as code (guide v3): dynamic light/dark `DS.Colors` (the cool-slate neutrals and their
  washes, Igloo Blue's roles — `accent`, `accentText`, `accentSubtle`, `focusRing`, `controlTint` — the welcome's ground, night and its text
  and hairline, status, the six side-Elf avatar fills, Annotation Orange with the overlay's pen, label, note and ink colours, the usage
  chart's `chartSeries1`–`4` and `chartSeriesOther`, the reply chart cards' `replyChartSingleSeries` and non-blue
  `replyChartSeries1`–`4`), `DS.Typography` (SF Pro for the interface via `interface(size:weight:)`,
  `DisplaySize`, `dsDisplayHeading(size:)`) + `BrandFonts` (bundled Fraunces / JetBrains Mono, registered on first use), `DS.Spacing`,
  `DS.CornerRadius`, `DS.ShadowLevel` and `OverlayShadowLevel`, `DS.Motion` (timings, `arrival`, Reduce Motion), `DSButtonStyle` kinds (the
  system focus ring on all, plus a white one on `inverted` and `invertedOutline`), `DSIconButtonStyle`, `DSTooltipLabel`, `DSStatusBadge`,
  `DSKeycap`, `DSFactList`, `DSTextField` and `dsFieldChrome()` with `DSFieldLabel`, `DSLabelledField`, `DS.noFieldPrompt` and
  `dsFieldExample`, `dsCard()`, `dsLabelStyle()`, cursor and tooltip bridges. All UI references these tokens.
- **`ElfAvatar.swift`** (~370 lines) — `ElfAvatarAppearance` (pure: the main Elf always on Igloo Blue, six side-Elf fills, stable fill from
  the Elf's id, up to two initials), `ElfAvatarPicture` (any image → upright middle square, 512 px PNG, ≤50 MB source),
  `ElfAvatarPictureStore` (pictures read once and shared, so every avatar updates when one changes), `ElfAvatar` (the picture, else white
  initials on a rounded square), `ElfAvatarPictureButtons` (Choose / Change / Remove picture, in onboarding and every Elf's settings) and
  `PersonAvatar` (circle).
- **`ScreenCapturePrivacyBlocklist.swift`** (~179 lines) — Apps (password managers, Keychain, Passwords) whose windows are excluded from
  every screenshot at capture time; editable in Settings › Privacy and permissions.
- **`OpenAppOrWebsite.swift`** (~135 lines) — The direct route during a run: `open_app_or_website` (offered beside the screen steps)
  opens an app by name (`ApplicationLocator`: the Applications folders and one level down, any case) or an http(s) address in the
  browser in front (so a run in Chrome stays in Chrome; otherwise the default browser) — `CompanionScreenAction.openApplication` /
  `.openWebsite`, judged like any step (an app on the privacy list or a private website is the user's step; the app it opens is the app
  the step works in; a website the user didn't name asks first, and the card shows the whole address).
- **`PrivateWebsiteList.swift`** (~270 lines) — A guard switch (`isGuardEnabled`, "Keep private websites private", on by default; off skips
  every check below) and private websites (banks, payments, patient portals — `mychart.<hospital>.org` by name —, password vaults, plus any
  the user adds; Settings › Privacy and permissions, `PrivateWebsiteListEditor`): while any browser on screen (in front or not) has one open
  in a window, all that browser's windows are left out of every screenshot (the label says so), the page in front isn't read through
  Accessibility, and acting there is the user's step (`ConsentPolicy`, `isTargetWebsitePrivate`). The hosts come from every web area of each
  window (`AccessibilityElementLocator.pageHostsScanInWindows`, ≤0.3 s, Chromium's `AXManualAccessibility` asked first). Screenshots
  and the screen-agent controls list also leave out unchecked browsers. Frames compared while
  the screen settles skip these checks and are never sent.
- **`ScreenshotSensitiveContentMasker.swift`** (~185 lines) — Blacks out personal numbers before a screenshot (or zoom) leaves the Mac — on
  by default, Settings › Privacy and permissions (`PersonalNumberMaskingSettingsSection`): on-device text recognition (Vision, `.fast`:
  ~0.05–0.15 s; `.accurate` loads a model for up to a minute on first use) and `SensitiveIdentifierDetector` (pure: card numbers passing the
  Luhn check, US SSN, Canadian SIN with checksum, Ontario health card, whatever follows a health/patient/birth-date label; phone, order
  numbers, prices and plain dates left alone); the image label tells the model black boxes hide them. The controls list beside a run's
  screenshots hides the same numbers (`[hidden]`), judged with the field's name.
- **`AppUpdateController.swift`** (~140 lines) — Sparkle updates: `AppUpdatePolicy` (only `com.elfhub.os` updates itself; local test-feed
  override; answers NO to `willInstallUpdateOnQuit`, so Sparkle stays in charge) and `AppUpdateController` (`SPUStandardUpdaterController`,
  Check for updates…, automatic check / install settings, last check date; `isUpdateWaitingToInstallOnQuit`, after which Relaunch now opens
  Sparkle's window for that update instead of its helper).
- **`WindowPositionManager.swift`** (~180 lines) — Window placement logic, Screen Recording permission flow, and accessibility permission
  helpers.

## Scripts (`scripts/`)

One entry per subfolder; `scripts/README.md` describes how to run them.

- **`scripts/dmg/`** — The release DMG's window: `dmg-settings.py` (dmgbuild settings: the app, an arrow and Applications),
  `make-dmg-background.swift` (draws `dmg-background.tiff`), `check-dmg-layout.py` (stops `release.sh` before notarizing when the DMG
  wouldn't open to that window) and `requirements.txt` (dmgbuild and its helpers, pinned with hashes). The three scripts' sizes and icon
  positions must change together.
- **`scripts/docs/`** — `check-agent-docs.swift`: checks that this file and `tests.md` list every app and test file, name none that's
  gone and keep line counts within 50 (exit 1 with what to fix; run by the unit-test workflow).
- **`scripts/extension/`** — `embed-browser-extension.swift`: writes `elfhub/BrowserExtensionFiles.swift` from `browser-extension/`
  (`--check` writes nothing and exits 1 when it would change).
- **`scripts/icon/`** — `make-app-icon.swift` and `make-menu-bar-icon.swift`, the only way the app icon sizes and the menu bar glyph are
  rebuilt.
- **`scripts/kits/`** — `kit-registry.sh` (runs `kit-registry.swift`, which compiles in `KitStaticChecks`, `KitRegistryIndexReading`
  and `KitPackageLayout` with `ElfPackage` and `ElfArchive`):
  `--check` (a Kit Spec index against the schema's required fields) and `check` (and every package as elfhub verifies it) for the
  official kit registry repo, `index` for a registry in elfhub's own 0.2.0 format; `registry-template/` holds that format's first files.
- **`scripts/strings/`** — `update-string-catalog.swift`: syncs `elfhub/Localizable.xcstrings` from the `.stringsdata` the unit-test build
  writes, removes stale untranslated entries, comments uncommented literals and adds English plural variants (`--english-plurals`).
- **`scripts/sparkle/`** — `make-appcast.swift`: writes the Sparkle `appcast.xml` for one release (run by `release.sh`).
- **`scripts/release.sh`** — builds, signs, notarizes and staples the DMG, signs it for Sparkle and publishes the GitHub Release.
