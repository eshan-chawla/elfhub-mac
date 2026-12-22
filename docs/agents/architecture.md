# elfhub architecture

<!-- Moved verbatim out of AGENTS.md (which CLAUDE.md links to) to keep the always-loaded instructions small. Long lines are only
     re-wrapped. Keep this file current: see "Self-Update Instructions" in AGENTS.md. -->

- **App Type**: Full macOS app with a native main window (`MainAppView` — chat first: the detail pane shows the selected Elf's
  stream, and the sidebar is, top to bottom: the Elf switcher (`ElfSwitcher`, `.sidebar` style, in `ElfSwitcherViews.swift`: the
  selected Elf's avatar, name and chevron, a dot when another Elf has something waiting, and a gear that opens the Elf's profile
  sheet `ElfProfileSheet`; its popover lists every Elf, the main Elf first and the selected one ticked, each with a count badge
  (`ElfAttention.counts(forElf:).total`, a number only, tooltip "N things waiting for you"), then New Elf…, Import .elf… and the
  Researcher / Writer starters; while a reply or screen work runs the other rows are dimmed with the reason, and a refused switch says
  why — `SelectedElfStore.select` refuses `.workIsRunning` and `.noSuchElf`); empty space; a Tour row while it runs; at the bottom
  Continue What's new (while a walk is saved), Support, Developer (when available),
  then Settings last (`SidebarFooterButtons`; no Quit — the Dock and ⌘Q quit; Support opens `SupportSheet`: first the elfhub Discord
  (`https://discord.gg/ZGVzhv4ggS`, marked Recommended — the preferred way in for quick questions and basic support), then on GitHub a
  bug report, a feature request or a question (`SupportRequestKind`, each its own issue title, label and template), then email the
  developers and the website's report form, each opened in the user's browser or mail app, links in `SupportLinks.published`, rows
  without a link hidden); no home page; Settings (the sidebar row, or ⌘, / the app menu's "Settings…" — `OpenSettingsMenuItem` in
  `elfhubApp.swift`, replacing the empty SwiftUI Settings scene's item) swaps the sidebar to its categories (General, Models, Providers and
  keys, Usage and limits, Tools and capabilities, Kits, Controls, Privacy and permissions — the sidebar's Settings row and ⌘, open General;
  model-setup links open Models) with a full-width "Back to chat / the tour" row (`MainAppNavigation.settingsBackTitle`), Esc
  and ⌘[ going back
  too; the title bar is part of the content (`MainWindowChrome.swift`, `MainWindowPresenter.applyContentTitleBar`:
  `.fullSizeContentView`, hidden title, transparent title bar, no separator, an empty unified toolbar so the band is 52 pt with the
  window buttons centered, `safeAreaRegions = []` so nothing stretches into it; the sidebar's band holds the window buttons then the
  glyph and wordmark, the chat's header is the detail pane's band (`TextChatView(headerIsInTitleBar:)`, no line under it: the Elf's name and a
  magnifier that, like ⌘F, turns the band into search across every Elf's stream — `StreamSearchBar`, see Streams), other pages
  get an empty band; `WindowDragArea` moves the window and double-clicks per the system setting) — an AppKit `NSWindow` owned by
  `MainWindowPresenter` in `elfhubApp.swift` — not a SwiftUI `WindowGroup`, because SwiftUI only recreates a closed `WindowGroup`
  window when no window is visible and the overlay always is; it opens at launch, on a Dock click (`applicationShouldHandleReopen`) and
  from every deep link, closing only hides it, and its hosting view uses `sizingOptions = [.minSize]` so pages never resize the window)
  AND a menu bar status item whose floating panel hosts the compact `CompanionPanelView`. The main window is the management surface
  (and where onboarding happens); the menu bar panel is the quick-access surface. Both share row-level components from
  `CompanionPanelComponents.swift` and `ModelLayerComponents.swift`.
- **Settings text**: Settings lines stay short and nothing is dropped. (1) Page subtitles, section captions and layer-card subtitles are at
  most 80 characters. (2) Row details (`SettingsToggleRow.detail`, `SettingsLabeledRow.detail`, `SettingsRowDetail`) are at most 14 words.
  (3) What a short line drops goes word for word into `info:` — an ⓘ (`SettingsInfoButton`, a 320 pt popover) at the end of the line it
  expands (`SettingsInfoLine`); `SettingsCategory.subtitleInfo` holds the old page subtitles. (4) Text for one choice shows only for the
  current choice; the ⓘ keeps every choice's sentence. (5) Rare rows go in a `SettingsMoreDisclosure` at the end of their section (closed on
  every visit; never a row that can show a warning or a setup step). (6) Warnings, button titles, editor panels, sheets, tooltips,
  onboarding and the Elf profile's cards (`ElfHubViews.swift`) are exempt. (7) Custom rows show their detail through `SettingsRowDetail`.
  `SettingsTextLengthTests` (with the test helper `SettingsTextScanner`) enforces 1 and 2 on the Swift sources (every `elfhub/*.swift` but
  onboarding and the Elf profile's `ElfHubViews.swift`) for the whole app, strictly: any over-long text fails, with no per-file allowance
  left; it also fails if a
  counted component or label is renamed or no longer found (every key of `limitsByComponentAndLabel` must have a scanned text), and
  `explanationsThatMustSurvive` pins every long explanation word for word. Privacy and permissions follows it too: each disclosure row (chat
  history, screenshots, the conversation summary, action log, personal-number masking, memory, private websites) shows a short line that keeps what stays
  on this Mac, what is never captured and where text goes, with its original text word for word in the ⓘ (the memory row is shared with
  onboarding, which shows the same short line and ⓘ).
  General and Tools and capabilities follow it: Tour and Onboarding sit under General's More; Tools' Acting on your screen shows the
  chosen
  "Before acting" mode's `ScreenActionModeControls.shortExplanation(for:)` (the menu bar panel keeps `explanation(for:)`; the ⓘ holds all
  three, each after its mode name), the web search card the chosen service's `WebSearchServicePreset.shortExplanation` (ⓘ: `explanation`),
  the browser extension row `BrowserExtensionDescriptions.settingsRowShort` (ⓘ: `settingsRow`), the screen-agent-model row
  `ScreenAgentSettings.screenAgentShortExplanationDetail` (ⓘ: `screenAgentExplanationDetail`; its warnings stay in full), "What your Elfs
  reach" one line with both paragraphs in its ⓘ; Steps per task, Speak updates, Show marks and Record runs are under More there.
  Controls, Dictate and Kits follow it too: "Say when background work is done", "Clean up before typing" (only the chosen cleanup model's
  sentence), "Learn from my corrections", "Keep official kits up to date" and "Learn kit commands as Elfs work" (only the chosen state's
  line) show one short line with the full disclosure word for word in their ⓘ; the Dictate pickers' texts come from static
  `DictationKeyBehaviorPicker.detailText(for:)`, `DictationTypingTimingPicker.detailText(for:canTypeAsYouSpeakWithCurrentSpeechService:)`,
  `DictationCleanupModelPicker.shortDetailTextForModelOnThisMac` / `detailTextForYourLanguageModel` (the full static
  `detailTextForModelOnThisMac` stays; a model not listed shows it in full, a problem message) and
  `DictationSnippetsRow.emptySummaryShortText`;
  the Your kits and Official kits captions and the Publish note keep their full wording behind an ⓘ.
- **Framework**: SwiftUI (macOS native) with AppKit bridging for panels, overlay, and secondary windows
- **Pattern**: MVVM with `@StateObject` / `@Published` state management
- **Three Model Layers** (each configured independently in Settings › Models, and in onboarding step 2): speech-to-text
  (`TranscriptionProviderChoice`), language model (`ProviderConfigurationStore`), text-to-speech (`SpeechOutputMode`). Multimodal is
  optional — a text-only model still talks and chats; `ProviderConfiguration.supportsVision` decides whether screenshots are sent.
  Settings › Models shows one layer at a time as tabs (`ModelsSettingsTab`: Language model, Speech-to-text, Voice — the text-to-speech
  layer), opening on the first layer that needs setup each visit (`initialTab`); the tab never changes by itself afterwards. The
  Language model tab lists the models, then the fallback list "If it can't answer, use…" (see Fallback models).
- **Onboarding** (`OnboardingPane`, one decision per step, `OnboardingStep`): 1 Welcome (`WelcomeScreenView`, the one blue screen: the whole
  window — sidebar included — in the Igloo Blue gradient, the same in light and dark, with the igloo alone (`IglooAlone` asset), the Mac
  line in Fraunces 40, the sentence that says an Elf is an AI agent, "Set up your Elf" and three facts in a `DSFactList`; `MainAppView`
  shows it instead of the sidebar and pane while `showsWelcomeScreen` — setup not done and the saved step is the welcome or no step —, so
  "Back" from step 2 (which saves step 0) and "Redo onboarding" (which removes the saved step) bring it back; its arrival (`WelcomeArrival`,
  `DS.Motion.arrival`) is the one thing in the app that moves in by itself, once per launch (`WelcomeArrivalRecord`: a welcome shown again
  in the same launch is at rest), and stands still under Reduce Motion; the top band is a `WindowDragArea` and the content starts below it)
  → 2 Your Elf (a suggested name from `ElfNameSuggestions` with "Suggest another" — never the placeholder "elf" —, `ElfAvatar` preview
  (always Igloo Blue) and an optional picture (`ElfAvatarPictureButtons`), optional description, the Researcher / Writer starter Elfs under
  a collapsed "Add more Elfs (optional)", unchecked by default, added at Finish; "Import an .elf file…") → 3 Model (one card holding
  `LanguageModelLayerSection`, without the fallback list: "Add a model" opens the add sheet with every option — the ChatGPT plan, every
  cloud API, and On this Mac, where Ollama opens the download helper — and "Custom URL…" opens it at the address) → 4 Voice (how the Elf
  hears — Apple on-device by default, "Change how it hears" — and the natural voice: `OnboardingNaturalVoice`, Kokoro 82M with its box
  ticked and a short voice list; when the user moves on with it ticked, `CompanionManager.startNaturalVoiceDownload` downloads it in the
  background and switches the voice to it once ready unless the user changed the voice meanwhile; `NaturalVoiceDownloadStatusRow` follows it
  on the later steps and in the tour) → 5 Shortcut and permissions → 6 Dictate (`OnboardingDictationControls`: the Dictate key, hold or
  tap, the fn-key warning, and a `TextEditor` to try it in — elfhub's own text view, so the in-app insert path; "Turn off Dictate" or
  Continue; a note instead in text-only mode) → 7 Browser (optional: `BrowserExtensionBrowserList`, one Install per Chromium browser on this
  Mac — see Browser pages › Setup; Continue works either way) → 8 Your data (`OnboardingDataOnThisMacCard`: save chats (on), save
  screenshots (off), action log (on), the same settings as Settings › Privacy and permissions — and a "Take the tour" checkbox checked
  by default) → `CompanionManager.completeOnboarding(startTutorial:)`. Settings › General › "Redo onboarding…"
  (`CompanionManager.redoOnboarding`, after a confirmation, for testing) shows all eight steps again from the welcome, as a new user sees
  them; nothing is reset, so each step opens filled in with the current Elf, models, voices, shortcut and data choices, and Finish marks
  onboarding done again (the overlay is unmounted meanwhile). The step is remembered (`OnboardingPane.resumeStepDefaultsKey`, cleared at
  Finish), so Screen Recording's "Quit and reopen" (`WindowPositionManager.quitAndReopenApp`) picks up where setup was. Each step after the
  welcome starts with its Fraunces heading (`OnboardingStepHeading`, a main view's title) — nothing above it — and ends with Back, "Step n
  of 7" in the footer (`numberedStepCount`: every step after the welcome, so Your Elf is "Step 1 of 7"; its VoiceOver label adds the step's
  name) and one primary button. People who finished onboarding before naming existed and still have an Elf called "elf" get a one-time
  `NameYourElfCard` above the chat (`ElfNamingPrompt`) with the same suggestion and color picker; Save, Keep or its × answer it for good,
  and so does renaming the main Elf anywhere (`ElfManager.renameElf`). The main Elf's name is used wherever elfhub speaks as itself (prompt,
  voice preview `ElfVoicePreview`, the action consent card). The optional tour (`GuidedTutorialController`, `GuidedTutorialPane`) is four
  live demos with the user's own services, in order: ask about the screen (push-to-talk or typed; done when a pointer or mark is placed),
  one consented step ("Click the Finder's Go menu.", said or typed by the user; done on `ScreenActionCoordinator.consentedStepPerformed`,
  sent after a run step that passed its gate went through), a dictation into a field the tour shows (elfhub's own text view; done when a
  Dictate take changed it; the text stays in memory), and a background task ("In the background, find three facts about otters."; done
  when a task from the tour's stream reports). The chat demos happen in the tour's own stream (`ElfStreamLibrary.temporaryStore()`,
  in memory only, never an Elf's, never listed or searched; the real `TextChatView` under the card; a tour turn's `recall_conversation`
  searches only it, `RecallConversationTool.streamToSearch`). The introduction says the demos use a few tokens through the user's services
  and spend limits and that
  the tour can be left at any step. Its stream opens only while no reply streams: else the introduction says "Finish or stop the
  reply first." A demo whose feature isn't set up (`GuidedTourSetupFacts`: asking about the screen
  needs a model that sees and Screen Recording — a model without tools points with tags; the step needs a model with tools, a model that
  can do the screen work (`ScreenAgentSettings.configuration`), Screen Recording, action mode and Accessibility; the dictation voice
  input, the microphone, Accessibility, speech-to-text and a Dictate key; the task a model with tools) is passed over with a one-line
  reason and a "Set up" link to its Settings page, and offers "Try it now" once set up; one at its spend limit (checked quietly) says so
  and offers Skip. A demo counts only for the tour's own stream: a pointer from its turn, a consented step from its turn, a Dictate take
  begun during the demo, a task it started that finished as done (a failed or stopped one says why, with Try again and Skip). Nothing
  moves on by itself: Next (once the demo worked; secondary under a chat demo, whose Send is the one primary), Skip and Leave tour on
  every card. Esc leaves (or closes) the tour only when it would stop nothing else — no reply streaming, no guidance on screen, no take
  recording, no card waiting, no screen-agent run (`GuidedTourEscapeFacts`); otherwise Esc stops those as anywhere and the tour stays.
  The tour only shows its example phrases: it never sends a message, fills the composer, answers a card or hands words to
  `ConsentPolicy`. Leaving stops only the tour's own work (`GuidedTourWorkStopper`, not Esc's stop-everything): the tour stream's reply
  (typed or spoken) with its voice and marks, that turn's screen-agent run and its cards (`ScreenActionCoordinator` knows the stream each
  turn was asked in), and the tasks the tour saw its demos start; another stream's reply or card, a background or scheduled run's screen
  work, a Dictate take and the user's tasks carry on. It clears the field and shows the stream from before once a stopped reply settled (the selected Elf's when
  that one is unknown), only while the tour's stream is still on screen (a new tour drops a reopening still waiting), and either way
  then discards the tour's stream — its window, waiting files, lesson material and store — so the next tour starts empty
  (`TextChatViewModel.returnFromTheTourConversation`). Close tour at the end cancels nothing (its tasks carry on) and does the same.
  Progress (`guidedTourProgress` in UserDefaults: demo outcomes, the current demo, the tour's conversation identifier, the tasks it
  started) is kept so Settings › General › More › Tour offers "Resume the tour" and "Start over"; Close tour
  forgets it. While it runs it has a Tour row in the sidebar.
- **What's new** (`WhatsNew.swift`, `WhatsNewCatalog.swift`, `WhatsNewSheet.swift`): someone who updated sees, at the first quiet
  moment after setup (no tour, reply, screen work, hands-free or other sheet), a sheet of pages for every release since the version they
  last saw (≤ 10 pages, newest first); a new install never does (finishing onboarding records the version seen). Skip, Done or Esc end
  the walk and record its newest version seen. A page's button (Try it, Open Settings, Start tour) closes the sheet but only pauses the
  walk at the next page (on the last page it ends it); another sheet or the sheet going away pause it on its page. A paused walk
  (`WhatsNewProgressStore`, `whatsNewWalkProgress`) is the sidebar's "Continue What's new · 4 of 9" above Support (context menu "Done
  with What's new" ends it); the after-update sheet doesn't come back by itself while it waits, except once after elfhub's own relaunch
  from the language page, at the page after it (from its last page the walk ends, recorded seen; a relaunch that failed leaves only the
  row). Settings › General and Support reopen a release from page 1; such a walk, paused, stays the row though its release was seen,
  until a newer release waits. The test host uses a
  throwaway suite, and a 0.0.0 build with the published bundle id writes no records. What's new never sends anything: Try it only puts
  its (English) example in the composer of the stream on screen (after any words typed there), unsent; other buttons open a Settings page,
  an elfhub link or the tour, and setup steps
  (the app language, reloading the browser extension) sit inline on their page. Previews (Developer mode) record neither seen nor progress.
- **Release checklist: What's new**: every release from 0.3.0 (`WhatsNewCatalog.firstVersionWithWhatsNew`) either adds a
  `WhatsNewRelease` to `WhatsNewCatalog.releases` (newest last; about seven pages drawn from its release notes, at most
  `WhatsNewPresentationPolicy.maximumPagesShownAtOnce`; titles and bodies translated like every string; a new kind of setup goes in
  `WhatsNewSetupStep`) or lists its version in `WhatsNewCatalog.releasesWithoutPages` (a patch release with nothing to walk through).
  `WhatsNewCatalogTests` fails a `release-notes/v<version>.md` from 0.3.0 on with neither, and `scripts/release.sh` stops before building
  when `WhatsNewCatalog.swift` names the version in neither place. Check the pages with Developer mode › What's new › Preview.
- **Developer mode** (`DeveloperMode.swift`, `DeveloperPanelViews.swift`): a sidebar mode like Settings (`MainAppSection.developer`,
  a hammer "Developer" row above Support; Back returns to `lastMainSection`), always there in Xcode and contributor builds and in the
  published app only after the hidden switch (About elfhub, Option-click the version line, a small confirmation;
  `developerModeEnabled`); never in the unit-test host. Pages: What's new (preview any release from any page — previews record
  nothing; last seen version and walk in progress; "Pretend I updated from…" sets the seen version back or removes it; Mark current as
  seen; Check now recomputes what waits and runs the real quiet-moment check; in a build that keeps no records the page says so and
  those buttons are off; it re-reads the records whenever the sheet opens or closes), Onboarding (the welcome to look at; the real onboarding
  in place from a step, with a "Developer preview · Leave" bar — `OnboardingDeveloperPreview` records the resume step, and Leave, or
  the next launch after a quit mid-preview, puts onboarding back as done, Leave then showing the Onboarding page, or the chat if
  Developer mode went away meanwhile; steps save real settings), Tour (Start, Resume, Reset
  progress), Language (chosen and shown language, the localizations, Xcode's pseudo-languages) and About this build (version, build,
  bundle id, Sparkle on or off). It adds no network request and changes only what its buttons name.
- **AI Chat**: Provider-agnostic `LanguageModelProvider` (capabilities: vision, tool calling, `ModelVisionProfile`; content-block messages;
  delta-only streaming; structured tool calls). Claude with your key (direct `/v1/messages`, `fallbacks: "default"` for refusals; on
  anthropic.com also prompt-cache breakpoints after tools + system and after the earlier conversation, and `output_config.effort` per turn —
  low for spoken questions, medium when acting — via `CompanionTurnPipeline.reasoningEffort`), any OpenAI-compatible endpoint, or Gemini.
  Every provider retries 408/409/429/5xx/529 and dropped connections only before anything has streamed (`LanguageModelRetryPolicy`,
  `LanguageModelHTTPStreaming.openStream`, which a provider can tell not to retry an error that waiting won't fix), reports a normalized
  `LanguageModelStopReason` (output-limit cut-offs are logged, mid-stream Claude `error` events throw `streamFailed`), and sends each
  image's label (screen + coordinate space) next to the image; requests default to 8192 output tokens so thinking never truncates a reply.
  **Preserved thinking** (`ClaudeAPI`): on the models that check that replayed thinking belongs to an unchanged history
  (`modelChecksEditedThinkingHistory`: Fable 5.1/5.2, Mythos 5.1/5.2, Opus 5.5, Sonnet 5.5, Haiku 5.5) a direct request sends adaptive
  thinking with `block_binding.prefix_mismatch_behavior: "error"` under the `thinking-binding-controls-2026-08-01` beta, as Claude's docs
  advise; a 400 "The block is bound to a different conversation" from Claude's own API, on such a model, is sent once more (never a third
  time, never through a proxy, `sendResendingOnceWithoutStaleThinking`) with `"drop_block"`, and `ElfAgentLoop` keeps
  `drop_block` (`LanguageModelRequest.dropsThinkingThatNoLongerMatchesItsHistory`) for that conversation's later rounds once a response
  reports a `prefix_binding_mismatch` drop. The dropped blocks (`input_transformations`, from `message_start` and a fallback's final
  `message_delta`) come back as `LanguageModelResponse.droppedThinkingBlocks`, are logged, and are counted on the screen agent's card.
  Never sent through a proxy or to older models.
  Every request body (and every raw block, item or tool input kept for replay) is serialized with sorted keys
  (`LanguageModelWireFormatSupport.requestBodyData(for:)`), so the same request is always the same bytes and the prompt cache reads it.
  **Usage and limits** (Settings › Usage and limits): every provider reports `LanguageModelUsage` the same way
  (`inputTokens` = input neither read from nor written to the cache; Claude as reported, OpenAI-compatible — `stream_options.include_usage`
  asked only of `ProviderConfigurationStore.presetIdentifiersThatReportUsageWhenAsked`, usage read from any chunk that carries it,
  `prompt_tokens_details.cached_tokens` / DeepSeek's `prompt_cache_hit_tokens` and OpenRouter's `cost` —, the Responses API and Gemini's
  `usageMetadata` subtract their cached part); `ProviderConfigurationStore.makeProvider(for:)` wraps every provider it builds in
  `UsageRecordingLanguageModelProvider`, which adds each response to `LanguageModelUsageLedger`: daily totals per model and
  `LanguageModelUsageCategory` — chats, screen work (the screen agent's requests), background tasks, memory, dictation, other — from
  `LanguageModelRequest.usageCategory`, in `~/Library/Application Support/elfhub/Usage/language-model-usage-v2.json` (counts only, saved
  2 s after a burst, a throwaway folder in the test host). A request that ends without an answer — stopped, refused, failed mid-stream — is
  counted with the usage its provider had reported (`.usageReported`, which every provider's stream loop sends through
  `LanguageModelUsageReportTracker` whenever the counts change and no consumer treats as output); none reported but some output
  already shown (OpenAI-style streams send usage only in their last chunk), a request without token counts; neither, nothing counted. A
  cut-off request with usage is also handed to its caller once, priced, as `.cutOffRoundUsage` just before the error, so `ElfAgentLoop`
  passes that round to `onModelRoundUsage` too (a screen sub-task's totals and a task's budget include it; never sent with a response). A
  screen round (a run with a `ComputerUseStepExecutor`) whose reply broke off mid-stream is asked for again unchanged, after 2 s and then
  6 s (`LanguageModelRetryPolicy.screenRoundMidStreamRetryDelaysInSeconds`), only while none of its steps had started
  (`StreamedComputerUseRound.startedStepCount`), not stopped, and only for `isTransientStreamFailure` — Claude's `overloaded_error`,
  `api_error` or `timeout_error` stream event or a dropped connection, never a rate limit, a rejected request, a refusal or a stop; each
  try goes through the usage wrapper again (spend limit, ledger), and Elf turns and background workers never retry mid-stream. Each
  request is priced when recorded by `LanguageModelPricing`: the bundled, dated `LanguageModelPrices.json` (Anthropic direct, OpenAI,
  Gemini, xAI, Groq, Mistral, DeepSeek (peak-hour prices, so up to twice the bill) and Together, with a `sources` list of where and when
  the newer prices were read; cache-write and cache-read rates, long-prompt rate cards, Claude's web search per thousand; exact or
  dated/suffixed model ids, longest match, `PriceListModelMatching`), OpenRouter's reported cost, free on this Mac, nothing extra on the
  ChatGPT plan, else unknown. Pricing goes by `UsageProviderIdentity` (the Providers and keys kind — a service or a custom host — plus
  ChatGPT plan, on this Mac and other custom endpoints; `UsageProviderIdentity.forLanguageModel`), and a price list is found by the
  identity's `priceListName`, so a Gemini-format model behind a proxy (a custom host) has no list price, like Claude behind one — a price
  the user sets for such a model (`LanguageModelUserPrices`) applies when shown. Usage entries and user prices are keyed by provider and
  model (`UsageModelKey`, "openAI|gpt-5.4"). Usage saved by earlier builds (`language-model-usage.json`, keyed "kind|preset|model") is
  moved once, on first load, into the v2 file by `LanguageModelUsageMigration`: ChatGPT plan, on this Mac and preset services keep their
  identity; a custom key goes to its host only when exactly one saved setup (no preset, same kind and model) names it, else to "Other
  custom endpoints"; entries that meet under one provider are added together. User prices are rewritten at launch to the same keys
  (`migrateVersion1KeysIfNeeded`, never in the test host); the old file is never rewritten, so an older build keeps working, and Reset
  usage removes both files. **Speech and voice usage** (`SpeechServiceUsage.swift`): the speech-to-text and voice clients report each
  send the service accepted as a `SpeechServiceUsageReport` (audio seconds or characters, never audio or words) to a
  `SpeechServiceUsageReporter`, by default `SpeechServiceUsageLedger.reportToSharedLedger`. The ledger adds them up per day, layer,
  provider and model in `Usage/speech-usage.json` (same folder, same 2 s save, saved at quit, a throwaway folder in the test host),
  priced when recorded from the bundled, dated `SpeechServicePrices.json` (speech-to-text per hour with an optional minimum billed per
  send — Groq bills at least 10 s, so a 2 s send stores 10 billed seconds —, voice per million characters; same model matching), free
  on this Mac, else unknown. A speech address groups by host (`UsageProviderIdentity.forSpeechEndpoint`: localhost is "On this Mac", a
  named service its provider, any other address its own host), and a price the user sets for an unpriced model
  (`SpeechServiceUserPrices`, keyed `UsageModelKey.speech`, per hour or per million characters) applies when shown. Both ledgers give
  `[UsageSpendItem]` (day, provider, model key, cost or nil when unpriced; `spendItems`), which `UsageSpendTotals.dollarsByProvider`
  adds up for the days asked — what the spend limits sum. **Usage files a build can't read** (`UsageLedgerFileStorage`): spend
  limits rest on both files, so neither ledger may quietly empty itself and save over the user's history. Each entry is decoded on its
  own (as `ProviderConfigurationStore` reads saved setups); one this build can't read — a newer build's category, pricing source or layer
  — is kept as its JSON value for value (key order and spacing may change), uncounted, and written back after the readable ones. So that
  an older build never miscounts a newer one's entries, a new field in an entry must be optional, its absence meaning "not recorded",
  never zero, and anything that changes what an entry cost stays in `costInDollars`, or comes as a new enum case (which an older build
  can't read, so it keeps the entry and the month is unknown), or raises the file's `version`. A file that isn't JSON, has no `entries`
  list or a `version` above the one this build writes is copied at load, before any save (debounced, migration or at quit) can run, to
  `<name>.unreadable-<yyyy-MM-dd>.json` (today, by `dayString`); a copy already under that name with the same bytes is enough, a
  different one is never overwritten. A version 1 file that doesn't decode (no v2 file) is moved to its set-aside name: it's never
  written, so nothing is lost, and the next launch can't pass over it. When the file can't be kept safely, the ledger sets
  `isSavingSuspended` and writes nothing that session — `saveNow()` is its only write: the copy failed (`setAsideCopier` threw), a
  different file (or one that couldn't be read) is already under today's set-aside name, or a version 1 file couldn't be set aside. Such
  usage makes its month unknown: `hasUnreadableUsage(inMonthKey:)` on each ledger is true for an unreadable entry dated in that month or
  with no day, a copy set aside in that month (`setAsideDays`), or any month while saving is suspended. Reset usage also removes the
  set-aside copies, drops unreadable entries and lifts a suspension. **Voice characters** are counted where speech is made, so replies,
  Elfs' own voices, reminders and voice previews all count: `ElevenLabsTTSClient` and `OpenAICompatibleSpeechClient` report the
  sentence's characters (code points, so non-Latin text and emoji aren't undercounted) through `NetworkSpeechAudioRequest.perform`'s
  `onAccepted`, which runs after the 2xx check and before the cancellation check (a sentence the service made is billed even if playback
  was stopped; a refused one is not); Apple's voice (`SystemSpeechSynthesisProvider.prepareSpeech`, "apple-on-device") and a downloaded
  voice model (`OnDeviceVoiceModelLayers.makeSpeechProvider`, after each sentence is synthesized) report under "On this Mac", free.
  **The Usage and limits page** (`UsageAndLimitsPage`, `UsageAndLimitsViews.swift`) builds `UsagePageModel` once per render from both
  ledgers, the limits and the user's prices, and asks the gate's own rule whether this month is unknown
  (`SpendLimitGate.hasUnreadableUsage` and `isMonthSpendUnknown`, read once, never per card). This month's total is said once, in the
  header: "December: $12.40 of $50.00" (its ⓘ says what's counted) with a meter — ink below 80%, the warning colour with an icon and "N%
  used" from 80% (`UsageLimitMeterState`, the gate's own thresholds), "Limit reached" at it — or "December: $12.40" with Set total
  limit…, the page's one primary action; while the month is unknown it reads "at least $12.40" and no meter shows. Then a banner while
  this month couldn't all be read ("Limits stop requests until you choose." with a limit set, else "these totals may be low"; "Count
  from what's readable" → `acknowledgeUnreadableUsage`; its ⓘ names the usage folder and the `.unreadable-<date>.json` copies), and,
  whatever was chosen, a one-line note while either ledger `isSavingSuspended` ("Usage isn't being saved this session. Reset usage
  starts saving again."). With nothing readable recorded the page says "No usage yet…" unless the banner is up (`showsNoUsageYet`: not
  while the month is unknown, so also after Count from what's readable). The period (This month · Last month · 7 days · Today · All
  time, `@AppStorage("usageAndLimitsSelectedPeriod")` in the store's defaults) sits above everything it scopes, with "Last month ·
  $4.20" beside it for any period but This month; the spend chart (`UsageSpendChart`, Swift Charts, alone in its card: each paid
  provider's dollars stacked per day — per month for All time — in fixed colour order, slot 1 at the bottom and Other on top, square
  segments with a 2 pt surface gap and only the top one's upper corners rounded (`DS.CornerRadius.chartBarCap`, clipped, no seam), free
  providers and $0 use left out, a dollar axis, the legend below, a hover readout listing the day's providers top first); one card per
  provider (`UsageProviderCardView`, the chart's table): the period's dollars (Free / Marked free, or "No price" when nothing it used is
  priced; on a limited card a period other than This month is named beside them and "This month: $X" shows), its limit (Set limit… / the
  meter with "Limit $X · Change…"), Check balance (OpenRouter, DeepSeek, ElevenLabs with a saved key; asked only on press; "Couldn't
  read this key." when no key could be read), "Some use here has no price, so limits don't count it." (this month's unpriced use on a
  provider a limit applies to, whichever period is shown), "N requests had no token counts, so they aren't in the estimate.", Mark free
  / Count its cost for a server on the user's network (its badge says Marked free), and each model with its units, cost or "No price"
  and Set price… (`LanguageModelPriceEditorSheet`, or `SpeechServicePriceEditorSheet` per hour of audio / per million characters); "What
  used the models" (closed: requests, tokens and dollars by kind of work, marked-free hosts' cost left out); the footnote ("Estimates
  from the price list. A turn under way can go over a limit.", its ⓘ on how the estimate is made and how a limit is checked: background
  requests and screen steps before each one, a chat or voice turn once as it starts, so a turn under way finishes past it); Reset
  usage…, which clears both ledgers (lifting a suspension) and forgets this month's notices shown (`SpendLimitStore.forgetNoticesShown`,
  so the 80% heads-up comes again) ("…so this month's spend limits count from zero again. Prices and limits you set stay."). Text
  actions inside a line (Change…, Set price…, Count its cost) are ink with a standing underline. A limit is set in
  `SpendLimitEditorSheet` (US dollars a month, at most $1,000,000 — `SpendLimitStore.largestLimitDollars`, which the store also enforces
  —, the amount it read shown under the field, Remove limit), opened from the header, a card, or
  `CompanionManager.requestedSpendLimitScopeToEdit` (then cleared; while a price sheet is open it closes first and the editor opens
  after). Typed amounts, limits and prices alike, are read by `UsageAmountText` ("$", spaces and "'" ignored; a single "." or a "," not
  followed by exactly three digits is the decimal point; with both, the last one is). The add sheet's model lists and capability check
  aren't counted.
  **Providers and keys** (`ProvidersAndKeysSettingsContent`) shows the same month beside each provider's key: `ProviderMonthSpendLine`
  ("$3.20 this month · limit $10.00", "· no limit", "at least $3.20 …" while the month is unknown, and "· total limit reached" on every
  paid row once the total is reached, by the gate's own `hasReached`, so a row never says only "no limit" while the total stops its
  requests; `ProviderMonthSpendLine.text(for:monthSpend:limits:)`) from one `SpendLimitGate.monthSpend()` snapshot
  (`monthSpendSnapshot`), taken on appear and again when either ledger, the limits store or the account store changes, passed to every
  card, and Set limit… (`SpendLimitEditorSheet`) for the row's `usageProviderIdentity`; a host marked free shows no line, and the
  ChatGPT plan section shows none. A key for a host on this Mac (`LanguageModelPricing.isHostOnThisMac`, the senders' own test: loopback
  or `.local`) is On this Mac, as an OpenAI-compatible model or a speech server there is counted, so it shows no line and offers no
  limit that couldn't apply (nor a $0 card on Usage and limits); a Claude- or Gemini-format setup at such an address is still counted
  under its host, and its card and limit are on Usage and limits.
  **Spend limits, checked** (`SpendLimitGate`; model requests below, speech and voice in the next paragraph): `check(_:)` /
  `check(languageModel:)` return `.allowed` without adding anything up when no limit applies to the provider or the total. Otherwise
  `monthSpend()` adds this local calendar month (`Calendar.current` read at each check, as the ledgers file entries and the page reads
  it, so all three follow a time-zone change while elfhub runs) from both ledgers' `spendItems` (user prices read from
  `SpendLimitStore.userDefaults`), leaves out always-free and marked-free providers and unpriced items, and is unknown while either
  ledger `hasUnreadableUsage(inMonthKey:)` unless the user accepted that month; `SpendLimitPolicy` decides (stop at the limit,
  approaching from 80%, both through `hasReached` / `isApproaching`, which count a billionth of a dollar either side as the amount and
  which the page's meter asks too; the total is added in storage-key order, `UsageSpendTotals.totalDollars`, by the gate and the page
  alike, so they agree to the last bit). Spend is what the ledgers hold in memory, with no reservation, so what was already admitted (a
  turn under way, a request in flight) can take spend past a limit, and speech reports reach the ledger on a main-actor hop, so a check
  can miss the last send by one run-loop turn (checks are at key-down or reply start, never mid-reply). A stop is a
  `SpendLimitReachedError` carrying every line for chat, pill, voice, speech-to-text and Dictate. Each notice (approaching, reached,
  unknown month) is raised once per key `<yyyy-MM>|<kind>|<scope>|<limit with 2 decimals>`, so raising a limit re-arms it, through
  `onNotice`; a quiet check (`raisingNotices: false`, the fallback chain's) raises and records none.
  `SpendLimitRouting.admitTurn` is the turn's seam: it admits the fallback chain's choice with the one check that may tell the user, or
  throws the stop (see Fallback models). **Where model requests are checked**:
  `UsageRecordingLanguageModelProvider` is the backstop —
  `ProviderConfigurationStore.makeProvider(for:spendLimitEnforcement:)` wraps through the static
  `usageRecordingProvider(wrapping:configuration:spendLimitEnforcement:onModelFailure:)`, which passes the shared ledger and
  `SpendLimitGate.shared`, and with the default `.beforeEveryRequest` a stopped check throws its `SpendLimitReachedError` before the
  wrapped provider is called (nothing sent, nothing counted): the screen agent (stops at its next step), background tasks, memory, the
  conversation summary, kit checks and Dictate cleanup. A foreground turn — typed chat or push-to-talk, whichever Elf is selected
  (same `runTurn`, its own model when it has one) — is checked only when its model is chosen, in
  `CompanionTurnPipeline.runTurn`: right after `selection(primary:requirement:)` picks the model (through the fallback list, quietly),
  `SpendLimitRouting.admitTurn` makes the one notifying check, before the turn takes or sends a screenshot; its provider is made with
  `.checkedOnceByCaller`, so an admitted attempt finishes every round (never stopped mid-reply) and the limit stops the next turn.
  Push-to-talk's key-up capture (`captureCursorScreenForActiveModel`) follows the model that will answer: the main model's selection
  (`selection(preferredConfigurationIdentifier: nil, requirement: .answersTurn)`), its `answering` model and quiet
  `answeringSpendLimitCheck` (no notifying check), so it's sized for a fallback answering in the main model's place and skipped when that
  model can't see or every model left is at a limit (`takesKeyUpScreenCapture`); an Elf on its own model takes its screenshot in the turn when it
  needs one (`pendingHeldCaptureUse` captures again; its first look takes a fresh
  one). Before a failed attempt restarts on the next model, that model is admitted the same way (a stop ends the turn before the switch is
  announced).
  The static `makeProvider(for:apiKey:)` (the add sheet's capability check) is never wrapped. A spend-limit error is never a stop by the
  user (`ReplyStopDetection`), never restarts a turn mid-reply (a model at its limit gives way only when a model is chosen, see Fallback
  models) and is never offered as an error report (`ErrorReportEligibility`). **What a stopped foreground turn shows**: the reply says which
  limit (`failExchange`, the error's `errorDescription`); a voice turn says it in the system voice (`spokenErrorUtterance` → `spokenText`);
  on every stopped turn (`CompanionManager.showSpendLimitStopIfALimitStoppedTheTurn`) the chat banner shows `SpendLimitNotice(stoppedBy:)`
  — `SpendLimitNoticeBanner` above the stream on screen (`TextChatViewModel.spendLimitNotice`, shared by the main window and the
  compact chat), gauge in the warning colour, Raise limit (or Open Usage and limits for an unreadable month) and Switch
  model, closed by its xmark or by pressing a button — and its `pillText` shows at the next quiet moment. The gate's own notices
  (`onNotice`, set in `CompanionManager.start` outside the test host) show the same way. Raise limit opens Settings › Usage and limits
  with `requestedSpendLimitScopeToEdit`; Switch model opens Settings › Models, or — when an Elf other than the main one answered on its own model
  (`CompanionManager.elfIdentifierAnsweringOnItsOwnModel`, read from the stop's `stoppedConfigurationIdentifier`, never picked again) —
  that Elf's profile at Model and voice, where its model is chosen (`.switchElfModel`, `requestedElfProfile`). The banner holds one
  notice: a heads-up (approaching) never replaces a stop (reached, a stopped turn, an unreadable month), which a newer one replaces; a
  stop comes down when a foreground turn is let through on its provider, or on any paid provider for the total (the pipeline's
  `onTurnAdmittedUnderSpendLimits`, `SpendLimitNotice.isOutdated(byTurnAdmittedOn:countsTowardTotal:)`), and any notice about a limit
  whose value changed comes down when `SpendLimitStore.limits` changes (`stillHolds(underLimits:)`).
  **Background work at a limit** (work the user asked for asks; automatic work waits quietly; none of it is a failure, a backoff or an
  error report). Each piece of background work picks its model through the fallback list when it starts, with quiet checks, so a model at
  its limit gives way to a fallback that can do the work; only when every model left is at a limit does it stop, and only that stop tells
  the user (`ProviderConfigurationStore.spendLimitCheckTellingTheUserAtAStop(for:)`, or the wrapper's own check): a background task's
  run (`ElfTaskScheduler.run`, a scheduled task once queued too, and
  a repair the user asked for) that gets a `SpendLimitReachedError` pauses as needs-input with `questionAtSpendLimit` ("OpenAI's monthly
  spend limit is reached, so I've paused. Raise it in Settings › Usage and limits, then tell me to go on."; for a month that couldn't all be
  read: "…so I've paused. Open Usage and limits in Settings to choose, then tell me to go on."), its notes kept and the run journalled as
  asking; the user's answer runs it again. A yes to the screen that run never used (no hand-over) is kept with its own date for the next
  run, so it still runs out as before. A due scheduled task, and a watch at the point it would call the model, is skipped with the reason
  (`LiveElfScheduleFiring`'s `spendLimitStopReason`: CompanionManager checks the Elf's worker pick,
  `workerSelectionForBackgroundWork`; `.couldNotStart(reason:)`, "couldn't start: …" on the Scheduled card) and queues nothing; the
  watch keeps no state, so the next check after the limit is raised still runs on the change, and a watch whose file or page didn't change
  isn't held back; reminders never call a model and always fire. Memory (`MainElfMemoryKeeper.fold`) ends the batch as for a cancel,
  silently, except that "Update memory now" pressed at a limit shows "Not updated: …" with the reason on the memory card
  (`updateNowStopReason`, cleared by the next press). The conversation summary (`ElfStreamSummarizer`) returns quietly and leaves the
  summary as it was. A kit check returns
  `.couldNotCheck` with the error's `shortReason` as a sentence (`KitAuditor`). An automatic kit repair (learning on) isn't asked for when
  the repairing Elf's worker setup is stopped (`KitRepairQueue.isHeldBackAtSpendLimit`, asked by the kit tools' `requestRepair` closure
  and again by `CompanionManager.startKitRepair`): no activity line or sentence promises it, the gate's reached notice is the only word,
  and `startKitRepair` returns false, so `KitRepairQueue.startWaitingRepairs` doesn't mark it as this code's one automatic repair
  (`automaticRepairStartedForCodeSHA256` is set only for one really queued) and a later failure asks again. A repair the user asked for
  (`fix_command`) is always queued and pauses with the question above, so the repair the Elf promised is never dropped. Dictate
  cleanup checks its setup before the provider is made and types the words as heard with the limit in the pill
  (`DictationTranscriptCleaner.resultAtSpendLimit`, `dictationCleanupNote`); cleanup on this Mac is free.
  The screen agent is checked before each sub-task's first screenshot, in a turn (`makeScreenWorkForTurn`) and a background task
  (`screenAccessForBackgroundTask`), whose model is picked through the list afresh for each sub-task (`screenAgentSelection`) and refused
  with `spendLimitCheckTellingTheUserAtAStop`, through
  `ScreenWorkForTurn.unavailableAtSpendLimit(screenAgentConfiguration:spendLimitCheck:)`: stopped, the hand-over fails with the short reason
  as a sentence and "don't hand over again this turn; tell the user.", nothing is captured and no run begins. In a background task the
  refusal also ends the worker's run (`endsTheElfsRunAtSpendLimit`, set by `ElfTaskScheduler`), and the task pauses with
  `questionAtSpendLimit` (`spendLimitThatRefusedAHandover`), keeping a yes to the screen
  no hand-over used, so a worker that tries again can never fail it as `sameToolKeptFailing`. A step stopped mid-run ends the sub-task
  at the user's step (`ScreenAgentRunner`, `.usersStep(reason: shortReason)`), closing screen work for the turn; the Elf's next round
  tells the user (a turn's later rounds aren't checked), and a background task's next request pauses it, or it asks as after any user's
  step.

  **Speech and voice at a limit** (`SpeechLayerUsageIdentity`): one function names the provider a speech-to-text choice is billed under
  and one the voice's (the main mode, or an Elf's `ElfSpeechChoice`, whose "same as main" follows the main mode), each answering with the
  identity the senders record under (`SpeechServiceUsageTarget.providerIdentity`; localhost and on-device are `.onThisMac`, never
  limited). `SpendLimitGate.checkSpeechToText` / `checkVoice` ask `check(_:)`. Speech-to-text is asked only at key-down: push-to-talk's
  `.pressed` (after the take-under-way guard and after ending the corrections watch, before anything is recorded, captured or opened; a
  refusal shows `speechToTextRefusal` in the pill and leaves push-to-talk idle) and `reasonDictationCannotStart` for the Dictate key (the
  same line, nothing starts). The identity is that of the provider the dictation manager holds: a choice changed during a take is deferred,
  so key-down applies it first (`transcriptionProviderBuiltFor`). A notice a speech check raises keeps its banner but holds back its pill
  line, so a refusal's own line isn't replaced. A take already under way, including its recording's resend, is never asked again. A
  reply's voice is decided once at the turn's start (`decideVoiceForTurn`; its action lines and consent prompts follow that decision, lines
  outside a turn check afresh) through `speechProviderForCurrentSettings` / `speechProvider(for:)`: a stopped check returns nil, so the
  reply is shown, not spoken, and a push-to-talk reply adds `voiceSkippedPillText` once it has finished (never after a limit stopped the
  turn or the user pressed Esc). What else goes quiet at a voice limit: task reports (the pill line shows; they stay unreported, so the
  main Elf mentions them in its next reply), consent prompts and action lines (shown as captions). A reminder is read by the system voice
  instead. A voice that isn't set up (no key, no address) falls back to the on-device voice and isn't checked
  (`SpeechLayerUsageIdentity.paidVoice`). "Preview" and the add sheet's capability check build their providers directly, unchecked
  (still counted).
- **Adding a language model** (`AddLanguageModelSheet` over the pure `AddLanguageModelDraft`, from "Add a model" and "Custom URL…" on the
  language model layer, in Settings and onboarding): Choose → Connect → Pick a model. Choose is one search box ("Search, or paste a URL or
  key", `LanguageModelAddSearch`): Custom URL pinned first, then Your ChatGPT plan / Cloud (your key) / On this Mac, with one-line summaries
  from `LanguageModelProviderCatalog` (Anthropic, OpenAI, Gemini, OpenRouter, Mistral, xAI — Grok —, Groq — fast open models, not Grok —,
  DeepSeek, Together, Ollama, LM Studio, llama.cpp) and "key saved" where the service has an account; a subscription's name (whole words,
  so "codex subscription" isn't "x subscription") gets one line on where it works (Cursor and Grok Build credits only inside Grok Build)
  with the providers that do work here listed under it, before Custom URL (`ModelSubscriptionAdvice`: xAI and OpenRouter; Anthropic;
  Gemini; the ChatGPT plan; OpenAI, Anthropic and Gemini for Copilot); a pasted address opens its catalog provider, else Custom, and an
  address that names a provider or plan ("x.ai", "claude.ai") also lists what it matches after the address row; a pasted key is
  recognised by its prefix only (`ServiceKeyRecognizer`, nothing sent) and opens its provider with the key filled in, while a Cursor /
  Grok Build (`crsr_`) or ElevenLabs key says where it belongs and a generic `sk-` key says "This looks like an API key — choose its
  provider." over every choice (the key is never repeated). The ChatGPT plan and Ollama close the sheet and open their inline panels.
  Connect: a custom or on-this-Mac address (or a saved cloud provider whose address was changed, a proxy) comes first with its key right
  under it: a plain key field until the address has a host, then `AccountKeyPicker` for its service or host; none when the model takes
  no key (`acceptsAPIKey` false: an OpenAI-compatible server on this Mac; Claude and Gemini formats always take one), as in chats; marked
  optional, with "Leave empty if the server needs none.", only where it isn't needed (`requiresAPIKey` false: a server on the user's
  network). A cloud provider shows only its key. Under the key one line says what a typed key is (`ServiceKeyNotice`: a Cursor / Grok
  Build or ElevenLabs key's notice, or "This looks like an OpenRouter key." for another known service's key than the address's; never the
  key). Addresses are cleaned as typed (`ModelEndpointAddress`: no scheme, quotes, a pasted `/chat/completions`…), and Continue lists
  models (`LocalModelServerDiscovery`) at the address, then at `/v1` for a bare host, with the typed or saved key; what the answers add up
  to is decided in the pure `ModelEndpointListing` (also used by the speech endpoint lookup; the first list with models; else a rejected
  key, 401/403, beats an empty list; among empty lists the `/v1` one; else the most useful failure, a 404 last), shown in full and
  selectable (`ModelConnectionProblem`: a
  404 with the service's own JSON message says it, an HTML or empty one points at the address; a missing Claude or Gemini key is "Add
  its API key.") with "Type the model ID instead".
  A custom speech-to-text or voice endpoint has the same shape in the pure `AddSpeechEndpointDraft` (address and key first, `/v1` tried,
  the same `ModelEndpointListing` choice through `SpeechEndpointModelLookup`, then the model and for a voice its name). Its key is optional
  on this Mac and on the user's network (`ModelEndpointAddress.isKeyOptionalForSpeech`; also the readiness of saved speech and voice
  endpoints, `isConfigured` of the Whisper provider and the removal fallback); a key saved for such a host is still sent, since the
  providers take it from the endpoint's account slot whatever the host. Rows say "on your network" for such an address. A chosen key
  account counts only for the address it belongs to (resolved by kind), never after the address moves to another host.
  `AddSpeechEndpointSheet` (520 wide, like Add a model) is where both speech layers add and edit that endpoint: the add grid's endpoint
  tiles (OpenAI, Groq, Whisper server; OpenAI, Kokoro server) open it on Connect with the preset filled in, "Custom URL…" beside each
  layer's add button opens it empty, and the endpoint row's pencil opens it on Pick a model with the saved address, model, voice and the
  slot's account, listing that address once in the background (silent on failure; applied only if the step and address are unchanged).
  Connect: "Replaces <endpoint>." when adding over the layer's set-up slot, the local-server hint, the address, the key right under it
  (`AccountKeyPicker` once the address has a host, a plain field before; a typed key a saved one hides gets "Uses the key you entered
  (…a1b2)."); Continue lists models with the typed or listing account's key ("Looking for models…"; a failure in full and selectable
  with "Type the model ID instead"). Pick a model: the address · key ending with Change, the layer's models as radio rows (a filter over
  8), "Not listed? Type its ID" (a saved or preset model the list lacks stays in the field), and for a voice its name. Add / Save saves
  a typed key first (a Keychain refusal shows inline and saves nothing), then the cleaned address and trimmed names, the slot's account
  (`markSetUp` / `chooseAccount`), and makes a new endpoint the layer's choice (editing rebuilds the Whisper provider or redraws the
  voice rows). Cancel and Esc stop the request themselves before closing; a cancelled lookup asks no further address and its outcome
  is never shown. AssemblyAI, Scribe, OpenAI live, ElevenLabs, Apple and downloaded models keep their inline editors.
  The API format is guessed from a custom address's host until the user picks one in
  Advanced (`chooseAPIFormat`; a saved model's format counts as picked), and from then on the address is read in the picked format and
  never re-guessed, so changing a Claude-format proxy's address to rotate its key keeps its format and capabilities. Pick a model lists
  chat models only (`ChatModelListFilter`), never picks one, filters past 8 and takes a typed ID; when the chosen format needs a key and
  none resolves (a Claude-format proxy on this Mac, which Connect asked no key for) the key field shows there too and stays while the
  user types; Advanced holds name, sees your screen, uses tools, API format, address and screen coordinates. Saving a new
  OpenAI-compatible model, or one whose model or address changed, first runs `ModelCapabilityChecker` (three tiny requests to that
  service: an answer, a tool call, a square in a colour picked per check from six, whose name only counts) to set tools and sees-screen
  unless the user set them; the probes allow 4096 output tokens for reasoning models, and a probe cut off at that limit before it passed
  is inconclusive and leaves that capability as it was; a failed check offers "Save anyway". A custom endpoint starts text-only with
  tools until then, so a text-only model never gets a screenshot with every message. Keys are saved only through
  `ProviderConfigurationStore.upsert(_:apiKey:)` or the picker (Keychain); a new model becomes the one
  in use. Editing (a row's pencil) opens the sheet on the model step and lists its service once in the background. The sheet reaches the
  network only on Continue, Add model or Save (and that one listing), only to the service chosen; closing it cancels the request.
- **ChatGPT plan ("Continue with ChatGPT")**: OpenAI's Sign in with ChatGPT for open-source local apps lets requests use the user's ChatGPT
  plan instead of a key. `ChatGPTPlanAccount.shared` signs in through the system browser (OIDC discovery, PKCE, dynamic client registration
  — `client_id=dynamic_agent_client` the first time, then the issued `oaiapp_…` id — a stable `urn:uuid:` host id, a one-shot
  `LoopbackOAuthCallbackListener` on `127.0.0.1:<port>/auth/callback`), verifies the ID token (RS256 against the JWKS, issuer, audience,
  expiry, nonce — `ChatGPTPlanIDTokenValidator`), keeps `ChatGPTPlanCredentials` and the `ChatGPTPlanRegistration` as JSON in the Keychain,
  renews the hourly access token ≤5 min before expiry through one shared in-flight task (refresh tokens rotate), clears tokens only on
  terminal refresh errors, and revokes the session on sign-out (keeping the registration). One account; "Use a different ChatGPT account"
  signs in as a new registration and replaces the saved one only once that succeeds (revoking the old session). The listener only accepts a
  callback carrying the sign-in's `state`; a renewal that finishes after sign-out revokes the token it got. Plan use needs the granted
  `chatgpt.tokens.use.direct` scope; allowing it after a decline re-runs OAuth with `prompt=consent`
  (`startSignIn(requestingPlanConsent:)`). Token failures during a turn count as plan errors (terminal refresh → `credentialRejected`,
  temporary → `usageTemporarilyUnavailable`), so they reach the fallback too. `OpenAIResponsesLanguageModelProvider`
  (`LanguageModelProviderKind.chatGPTPlan`) calls `POST /v1/responses` under the plan's preview rules: `store:false`, `stream:true`, the
  system prompt as `instructions`, no `max_output_tokens`/`temperature`, tools in one `elfhub_screen` namespace, `include:
  reasoning.encrypted_content`; output items are kept verbatim (`.openAIResponsesRawItem`, ids stripped except reasoning) for the tool
  follow-up; a reply counts only on `response.completed`; plan errors (`ChatGPTPlanUsageError`: usage limit, unavailable, not eligible,
  unsupported capability, …) come from HTTP bodies or `response.failed`, and the usage limit is never retried. A body that names no plan
  error goes by its status (`ChatGPTPlanUsageError.from`): 401 `credentialRejected`; 503, and a 403 (a proxy, a firewall or Cloudflare's
  check in front of the plan, never a key, which the plan doesn't have), `usageTemporarilyUnavailable`. Fallback: the user's fallback
  list, like any model's (see Fallback models): a signed-out plan is tried after the list's ready models, and a plan failure cools the plan
  down (an hour for its usage limit or ineligibility, a few minutes when it's briefly unavailable, until a new sign-in for a sign-in
  problem); the active model never changes. When the plan fails mid-turn, `CompanionTurnPipeline.runTurn` restarts the turn on the next
  model like any model's failure (even after part of the reply streamed, while every tool the turn called only read; see Fallback
  models, A failed turn restarts).
  When the plan fails inside a hand-over, the screen agent moves on as for any model's failure, between sub-tasks only, and after the
  plan's own limit or sign-in problem never to another plan model (see Fallback models, The screen agent). UI:
  no card — the plan is the row under "Your ChatGPT plan" in the Add a model sheet ("ChatGPT plan · Sign in · no API key"), a row in the
  model list once set up (model and account; "needs sign-in", and while it cools down a badge such as "usage limit · using <fallback>",
  see Fallback models), and its editor `ChatGPTPlanEditor` (Continue with ChatGPT, model picker from `/v1/models`, "Using ChatGPT plan" +
  Manage usage, sees-screen toggle, a line pointing to the fallback list under Language model; while the plan's usage limit or
  ineligibility cools it down, a warning naming the model answering instead) opened from the sheet or the row's pencil;
  `finishesChatGPTPlanSignIn` (on `LanguageModelLayerSection`, so onboarding and Settings) creates the ChatGPT model and makes it active
  only right after a sign-in, via `consumeNewlyCompletedSignIn()`, even if the editor was closed meanwhile and the one-time
  `ChatGPTPlanWelcomeSheet`. Speech-to-text and voice are not covered by the plan.
  The button shows the ChatGPT logo when an approved `ChatGPTLogo` asset is added to `Assets.xcassets`.
- **Fallback models**: **The list** lives in `LanguageModelFallbackListStore` (`.shared`; a throwaway suite in the test host) as JSON under
  `languageModelFallbackList`: up to 3 `LanguageModelFallbackEntry`s, each model once, in the order they're tried. The first launch with
  no list moves the old ChatGPT-plan fallback (`languageModelFallbackProviderID`) into entry 1, tick off; it never runs again once a list
  is saved, so a list the user emptied stays empty. Entry 1 is mirrored back into `languageModelFallbackProviderID` (removed when the list
  is empty), so an older build keeps its plan fallback. An element that doesn't decode is skipped and gone at the next edit; a value that
  isn't a JSON array is never written over until the user adds a model. `ProviderConfigurationStore(fallbackListStore:)` re-publishes the
  list, drops entries whose model is gone at load (only when every saved model was read) and on `delete(id:)`, and offers
  `fallbackEntries` and `fallbackEntryChoices`. The old plan pause keys (`chatGPTPlanUnavailableSince`, `…Reason`) are removed at launch.
  **Every pick goes through the list** (`ProviderConfigurationStore`): `primaryConfiguration(preferredConfigurationIdentifier:)` is where
  the list starts (an Elf's own model when ready, else the main one; an Elf on the plan keeps it while the list has a ready model
  for it, `LanguageModelTurnRouting.activeConfiguration`), and `selection(primary:requirement:excludingConfigurationIdentifiers:)` runs
  `LanguageModelFallbackChain.select` with the store's readiness, cooldowns and quiet spend-limit checks.
  `configurationForNextTurn(preferredConfigurationIdentifier:requirement:)` is its answering model, used by turns, memory, the conversation
  summary (`languageModelProviderForConversationSummary`, the Elf's own model first), kit checks and Dictate cleanup. Background work picks
  once, when it starts (`CompanionManager.workerSelectionForBackgroundWork`: the Elf's own
  `.callsTools` pick when it answers with tools, else the main one's), and never moves mid-run; its screen agent is picked afresh for each
  sub-task (`screenAgentSelection`, `.actsOnScreen`, from the chosen screen model or the Elf's own, `ScreenAgentSettings.configuration`).
  **The screen agent** of a turn is picked the same way, afresh as each sub-task is prepared (`makeScreenWorkForTurn`'s
  `prepareScreenAgent`, from the turn's admitted model), and never switches mid-run. When a sub-task's model fails for a reason another
  model could answer through (`ScreenAgentRunResult.fallbackReasonOfModelFailure`: `forFailure`'s reason when it
  `allowsRestart(afterSomethingStreamed: false)`, so a 429, an outage, the plan's limit or sign-in, a refused key; never a refusal, a bad
  request or a stop, and a spend limit mid-run stays the user's step), `ScreenWorkForTurn.handOver` tells
  `switchToFallbackAfterModelFailure`, which picks the next model for the next sub-task to be prepared (`screenAgentSelection` with the
  failed model left out, kept by `ScreenWorkForTurn.selectionForNextSubtaskAfterModelFailure` only when its quiet check allowed it, it can
  act and it isn't cooling down, so after the plan's limit or sign-in problem no other plan model is asked). The failed sub-task runs once
  more on it only when the failed run left the screen alone (no steps, `didTryToAct` false): a new record, a fresh conversation from a fresh
  first capture, one hand-over counted, the same consent gate and the request's one approval; the failed run is left as it was, and a second
  failure is reported, never run again. A run that touched the screen ends there, and the Elf's next hand-over starts on the model chosen
  then (or picks afresh when none qualified). Background screen work never runs a sub-task again (its `switchToFallbackAfterModelFailure`
  stays `{ _ in false }`).
  The cloud tick is always judged against the user's own model for the work, never a fallback answering in its place: the screen agent
  starts from the Elf's answering model, so `screenAgentSelection` also takes the Elf's own (`elfPrimaryConfiguration`: the turn's primary,
  or the worker selection's) and the chain judges the tick against `ScreenAgentSettings.privacyOriginConfiguration` (the chosen screen model
  when the work starts from it, else the Elf's own; `select`'s `privacyOriginConfiguration`), so a cloud fallback ticked for a model on this
  Mac never opens the way to an unticked one. A pick is quiet; work about to start tells the user only at a stop
  (`spendLimitCheckTellingTheUserAtAStop(for:)`, the notifying check on the stopped model). **Cooldowns**: every provider
  `makeProvider(for:)` builds reports a failed request (`UsageRecordingLanguageModelProvider`'s `onModelFailure`, after counting its usage
  and before rethrowing) to `recordModelFailure(_:of:)`, which keeps the `LanguageModelCooldownBook` (`cooldownBook`, published, memory
  only: a relaunch tries every model again). A problem with the ChatGPT plan itself (its limit, eligibility, availability or sign-in)
  cools every ChatGPT plan model, since they share one sign-in (`record(_:forFailedConfiguration:amongConfigurations:now:)`); any other
  failure only the model that failed. A model's cooldown ends when it answers (`recordModelAnswered`), when it is saved again or
  deleted (`upsert`, `delete`), for a refused key when any service account changes, and for the plan's sign-in problems when a sign-in
  completes; each switch notice's "tried again" promise matches its cooldown (a few minutes, about an hour, after a sign-in or a key fix;
  nothing kept for offline or a spend limit). The language model rows show a warning badge while a model cools down
  (`LanguageModelAddChoices.cooldownBadgeText`: "usage limit", "can't be used here", "not answering", "sign-in needs attention", "too many
  requests" or "key refused", then " · using <model>" when the list answers in its place).
  **Settings › Models › Language model** ends with "If it can't answer, use…" (`LanguageModelFallbackListSection`; not in onboarding):
  numbered rows ("1. Claude", detail "model · sees screen" or "· text only", plus what it still needs) with Try earlier / Try later /
  Remove; under a cloud entry, when some model keeps its requests off the internet, the tick "Also for models on this Mac or your
  network"; "None yet" when empty; "Add a fallback" (secondary menu of the models set up but not listed; its help says "Up to 3
  fallbacks" when full, "Set up another model first" when nothing is left). The rules are behind the caption's ⓘ.
  `LanguageModelFallbackReason.forFailure` decides which failure lets any model give way, never looking at which model failed (a Claude
  401 is `keyRejected`, never a plan error): a typed `ChatGPTPlanUsageError` that `switchesToFallbackModel`, `SpendLimitReachedError`,
  HTTP 429 (`rateLimited`), every 5xx (500–599: proxies answer outages with 520–524) and a stream error (`outage(.serverError)`), 408 and
  `URLError.timedOut` (`.timedOut`), cannot-connect/find-host, DNS and TLS failures (`.unreachable`), no-network codes (`.offline`),
  401/403 or a 400 naming `API_KEY_INVALID` (`keyRejected`). Refusals, other 4xx, cancellations, an invalid response and a model with no
  key never fall back. `allowsRestart(afterSomethingStreamed:)`: a spend limit and `notReady` never restart; an outage restarts only
  before anything streamed; the rest always. `LanguageModelCooldownBook` (memory only) skips a failed model: 5 minutes for a rate limit,
  an outage (not offline) or the plan briefly unavailable; an hour for the plan's usage limit or ineligibility; until the setup changes
  (`clearKeyRejectedCooldowns`, `clearChatGPTPlanCooldowns`, `clear`) for a rejected key or sign-in; nothing for offline, a spend limit or
  `notReady`. `LanguageModelFallbackChain.select` (pure; readiness, cooldowns and spend limits come in as closures) picks the model that
  answers: the primary, then the list's `LanguageModelFallbackEntry`s in order (up to 3; a missing model, a repeat or the primary again
  skipped). The first matching rule places each model: tried this turn or left out by a restart (`alreadyTriedThisTurn`); a fallback that
  can't do the work (`LanguageModelWorkRequirement`: background tasks need tools, the screen agent `canActOnScreen`; the primary is never
  judged on it); a cloud fallback for a primary (or `privacyOriginConfiguration`, the user's own model behind it) whose requests stay off
  the internet (`keepsRequestsOffTheInternet`: on this Mac or the user's network, never an Ollama "-cloud" or ":cloud" model, which Ollama
  sends to its cloud) without its tick `answersForModelsOnThisMacOrNetwork` (off by default; cloud to local needs none); a fallback that
  isn't ready (never used); then the last tier for a signed-out ChatGPT plan primary and cooling models, the first tier for the rest (a
  non-plan primary without a key stays there, so its missing-key error says what to add). The first model, first tier then last, whose quiet
  spend-limit check allows it answers; one stopped on the way is passed over at its limit; when every model left is stopped, the first of
  them is chosen with its stop (phase 4's, the last resort); nothing
  left gives `answering` nil (`cloudFallbacksWereHeldBack` when an unticked cloud entry was all there was). Quiet checks
  (`SpendLimitGate.check(languageModel:raisingNotices: false)`) neither raise nor record a notice, so a model passed over gets no stale
  "reached" notice; `SpendLimitRouting.admitTurn` then makes the one notifying check on the chosen model (its heads-up near the limit
  still shows; `runTurn` calls it at a turn's start and before each restart) and throws its stop with `stoppedConfigurationIdentifier`,
  so Switch model leads to the stopped model; with no model left it asks for one in Models. Notices (`LanguageModelSwitchNotice`, from a
  `LanguageModelFallbackSwitch` with both models' display names): the
  banner says why ("Gemini has had too many requests for now — answering with Claude."), then "It can't see your screen." when the original
  could and the fallback can't, then when the original is tried again (in a few minutes; in about an hour for the plan's usage limit or
  eligibility, in today's words; on the next message when this Mac is offline; after a sign-in; when the limit is raised or the month ends);
  the pill line says the same as a sentence with a capital and a full stop. A cause the user can fix gets one plain secondary button
  (`action`, `actionTitle`): Manage usage (the plan's usage limit; ChatGPT's page in the browser), Sign in (the plan's sign-in; Models on
  the plan's panel), Fix key (Providers and keys), Raise limit or Open Usage and limits (the spend-limit banner's own action), Open Models
  (`cloudFallbacksNotAllowed`: only unticked cloud fallbacks were left for a private model); pressing it opens that place
  (`CompanionManager.openPage(for:)`) and closes the banner. Only a mid-turn switch `restartsTheReply` (the voice and typed handlers then
  start a fresh reply). `LanguageModelSwitchAnnouncements` (memory only) tells a switch once per (the turn's primary, fallback,
  `reason.kind`) until that primary answers a turn of its own again, then "Back on X." once (`noticeWhenTurnAnswered`), only if a switch
  away from it was told and that turn didn't restart onto it (the restart's notice, and its button, stays up); a fallback answering, even
  one a turn once moved off, is never "back" and clears nothing but its cooldown; a mid-turn switch is always told, and recorded under the
  turn's primary even when the model that failed was a fallback itself (`LanguageModelFallbackSwitch.turnPrimaryConfigurationIdentifier`;
  the words name the model that failed); passing over a model that isn't set up (`notReady`) is quiet; the cloud notice is told once per
  turn primary until it answers. A switch
  away from a model at a spend limit takes down that limit's banner (`showLanguageModelSwitchNotice`, matched by
  `SpendLimitNotice(stoppedBy:).scope`, never the whole error), since it says the same and offers Raise limit. The store keeps the
  announcements (`noticeForSwitch`, `recordModelAnswered`, `noticeWhenOnlyCloudFallbacksWereLeft`). **A failed turn restarts**
  (`CompanionTurnPipeline.runTurn`): the turn's primary is `primaryConfiguration(preferredConfigurationIdentifier:)` (the answering Elf's own
  or nil), `selection(primary:requirement: .answersTurn)` picks the model and `admitTurn` admits it (`onTurnAdmittedUnderSpendLimits`);
  when a fallback answers from the start (`isOnFallback`, `reasonPrimaryWasPassedOver`) its switch notice goes out (`happenedMidTurn:
  false`, told once per cause). `TurnAttempts` keeps the models the turn ran on (`triedConfigurationIdentifiers`) and whether the attempt
  under way put anything out (`somethingStreamedInCurrentAttempt`: a reply text delta or a finished model round, `noteOutput`). When an
  attempt fails, the next pick is `selection(primary:…, excludingConfigurationIdentifiers:)` of every model tried and those
  `configurationIdentifiersARestartLeavesOut` names (while this Mac is offline, every model that needs the internet, so only one on this
  Mac or the user's network takes the restart; any model cooling after a ChatGPT plan problem, which every plan model shares, as the
  screen agent's rerun never takes a cooling model; other cooling models are still tried last), always from the
  turn's primary (so the cloud tick is judged against the user's own model, never the one that failed), and `restartAfterFailure` gives a
  `LanguageModelTurnRestart` (reason and model) only when all hold: `forFailure` names a reason, it `allowsRestart(afterSomethingStreamed:)`
  (an outage only before anything streamed in that attempt; the plan's errors, a 429 and a refused key even after, the partial reply kept as
  interrupted; a spend limit never: limits are acted on only when a model is chosen, never mid-reply), `mayRestartTurnOnFallbackModel` (no
  screen steps, no kit command), no tool that may change something called in any attempt (`didRunAToolThatChangesSomething`, for every
  cause) and a model is left under its spend limit (`answeringSpendLimitCheck == .allowed`). `ElfAgentLoop` records each tool call on
  the turn's `ElfTurnEffectLedger` as it starts
  (`recordToolCallStarting`), so one that fails or throws counts too, and any tool not on the allow list `ElfToolsThatOnlyRead` counts:
  looking at the screen, pointing and marks, reading the Elf's files, skills and the user's folders, web search and fetch_page, reading
  tasks, recall_conversation, inspect_page, and the kit tool only when it lists a kit's commands. The next model would word a write, a task, a
  schedule or a memory line its own way, which the ledger's checks against exact repeats don't catch; a new tool counts as changing until
  it's added to the list. When no restart happens, the turn fails like any other, typed or spoken: `TextChatViewModel.failExchange` replaces
  the words streamed so far with the failure's message, marked as an error, and a voice turn also plays the failure sound and says
  `spokenErrorUtterance` in the on-device voice (a partial reply an earlier attempt left before a restart stays as interrupted). When
  every model left is at a limit, no restart happens and the failure the turn met stands, its message and its own handling: the message
  already went to the model that failed, so phase 4's stop ("didn't send this") is the last resort only at a turn's start. The next
  model is then admitted like a turn's start (`admitRestart`: `admitTurn`'s notifying check; a stop it finds only now, after a request
  landed since the quiet pick, gives back the failure the turn met), its
  notice always goes out (`happenedMidTurn: true`, so `restartsTheReply`: the voice and typed handlers stop the spoken reply, keep any
  partial one as interrupted with `TextChatViewModel.restartExchangeAfterLanguageModelSwitch` and stream the new answer into a fresh reply
  in the same chat), and the screenshot is kept when it fits the new model's `ModelVisionProfile`, else taken again at its size (none for
  a text-only model). Each model is tried at most once per turn (the primary and 3 entries: 4 attempts at most); a start and a restart for
  the same cause pass the same `reason.kind` (the cooldown's reason is `forFailure`'s), so the next turn's start doesn't tell it again. With
  no restart the failure stands; when it had a reason and only unticked cloud fallbacks were left (`cloudFallbacksWereHeldBack`), the cloud
  notice goes out for the turn's primary, the model the tick is judged against. Whichever model answers goes to
  `recordModelAnswered(_:turnPrimary:turnRestartedAfterAFailure:)` (its cooldown ends; "Back on …" only when it is the turn's primary, a
  switch away from it was told and the turn didn't restart, `TurnAttempts.hasRestartedOnAnotherModel`). A text-only fallback answering
  for a primary that sees (`fallbackCannotSeeTheScreen`: different models, the
  primary sees, the answering one doesn't) gets `CompanionPromptBuilder.systemPrompt(…, answeringWithoutTheScreenOnAFallback: true)`, which
  ends the prompt with "You're answering in place of the user's usual model and can't see their screen in this turn. If they ask about it,
  say you can't see it right now."
- **On-device models**: `OnDeviceModelAssistant` talks only to Ollama on localhost (`/api/version`, `/api/tags`, `/api/pull` NDJSON progress
  via `OllamaPullProgressAccumulator`, `/api/show` capabilities, `/api/delete`) to download recommended models (`OnDeviceModelCatalog`) and
  make one active; also pre-downloads Apple's SpeechTranscriber model (`AppleOnDeviceSpeechModelInstaller`, macOS 26+).
  Cloud models Ollama lists in `/api/tags` (non-empty `remote_host` or `remote_model`, or a name ending in `-cloud` or `:cloud`, any case)
  are left out of every "on this Mac" list (`OllamaWireFormat.parseInstalledModels`); a Dictate cleanup pick that is one is not used
  (`DictationCleanupOnThisMac.providerConfigurationForSavedPick`). A saved cleanup pick is used, for cleanup and the key-down warm-up,
  only when this session read `/api/tags` successfully (`OnDeviceModelAssistant.localModelNamesReadThisSession`; nil before a read and
  after a failed one) and the pick is in that list; else the take is typed as heard ("No model on this Mac picked for cleanup."), and
  the warm-up reads the list first if it hasn't been read, then sends nothing to a pick it can't clear. Settings says the
  words are typed as heard until the list shows the pick (`DictationCleanupModelPicker.detailTextForModelOnThisMac`).
- **Guidance Encoding**: models with tool calling get the `point_at` / `annotate` function tools
  (`GuidanceToolDefinitions.toolDefinitions()`, `ToolCallGuidanceDecoder`) — never an acting tool; with action mode on they also get
  `hand_to_screen_agent` (see Point · Annotate · Act); others use text tags (`TagGuidanceDecoder`) and only point and annotate. Models
  with tool calling also get the elf's own tools (`ElfFileTools`); `ElfAgentLoop` runs them and feeds results back over up to three
  rounds; a tool that fails in three rounds in a row (`ElfToolFailureStreak`, counted per round) stops the run with
  `ElfAgentLoopError.sameToolKeptFailing` (a task fails with its reason; no error-report offer) — except a foreground turn
  (`CompanionTurnPipeline`, every Elf, passes `endsRunOnRepeatedToolFailure: false`), which answers instead: that round's
  results go back as usual and the next round is the last, its newest message told `ElfAgentLoop.repeatedToolFailureInstruction` ("this
  tool failed three times; answer the user now with what you have") in place of `answerNowInstruction` (also when that round is the
  cap), so the reply is shown, spoken and kept in history with the turn's file changes, and nothing sent before is changed; when that
  round still says nothing, its words are `ElfAgentLoop.repeatedToolFailureFallbackReply` ("A tool kept failing, so I couldn't finish
  that."), streamed like the model's; guidance calls are answered "shown" and a tools-only reply is asked once more, replaying the
  assistant turn verbatim (Claude thinking blocks preserved via `anthropicRawBlock`). An assistant turn with nothing but blank text
  (`LanguageModelContentBlock.isBlankText`, also Claude's raw text blocks) is never appended, so a worker's round that said nothing
  isn't sent back before its reminder (`textOnlyRoundNudge` then follows the message before it); one with a search Claude ran itself or
  thinking is. Each round's held-back speech is flushed (`StreamingReplyPresenter.markEndOfModelRound`, told the round's called tool
  names by `onModelRoundEnded(calledToolNames)`); history stays one exchange per turn with a footnote of the files changed
  (`CompanionTurnPipeline.assistantTextForHistory`). An empty reply never enters it: a turn with no words that pointed or annotated
  stores "(pointed at the screen without speaking)" (before any notepad or note), and one that left nothing at all (no words, notepad,
  note or pointing) isn't stored, question included, so the history stays in user/assistant pairs (`historyTurnToRecord`).
  `ClaudeAPI.buildRequestBody` drops empty or whitespace-only text blocks (Claude's own streamed ones too, whatever follows) and leaves
  out a message left with no content, the same way every round, so a message's bytes never differ between rounds; Gemini drops blank
  text parts (`isBlankText`) the same way; the Responses API doesn't replay a turn whose raw items are only reasoning; the
  OpenAI-compatible body puts a placeholder assistant reply ("…") between any two user messages in a row (not after a "tool" message),
  for servers that want the roles to alternate — it only adds, so each request's messages start with the previous request's.
- **Turn Pipeline**: `CompanionTurnPipeline` runs capture → model (with the hand-over to the screen agent in action mode) → decode →
  normalize → placement → history for both voice and chat; `CompanionPromptBuilder` builds the prompt per coordinate convention, guidance
  encoding and whether the Elf hands screen work over (`screenAgentHandoverInstructions`). The Elf's own decoded actions are dropped — the
  coordinator has no one-shot path to fire them, and `ToolCallGuidanceDecoder` decodes a `perform_screen_action` call to nothing (a
  source check, `ScreenActionApprovalTests`, keeps the old path out). The turn's screenshot is taken when the request ends — at
  push-to-talk key-up (`CompanionManager.takesHeldScreenshot`), or at Send for typed chat — and retaken if the cursor moved to another
  display before the turn is sent (`PendingHeldScreenCapture.isStillOnTheUsersScreen`, from the display id taken at key-up). It's held
  in memory and sent only as Point · Annotate · Act describes (the screen on request). A voice turn doesn't wait for the key-up capture
  (`PendingHeldScreenCapture`, still being taken perhaps): it's awaited up front only when needed now — the user drew, or the model can't
  ask (`pendingHeldCaptureUse`) — and otherwise handed to `ScreenLookForTurn`, whose first look awaits it (a fresh capture when it failed
  or was sized for another model). A key-up screenshot no turn takes (nothing said, an answer to a consent card, Esc) is dropped
  (`HeldVoiceScreenCapture`, dropped when dictation goes idle). When it can't be taken, a turn whose Elf looks on request runs with none
  held (`turnMayGoWithoutAHeldCapture`, `heldScreenCaptures`; a look then tries a fresh capture); a turn whose first message must carry an
  image (the user drew, or a model without tool calling) fails as before. Each turn reads its history from the answering Elf's
  stream as it starts (`streamHistoryProvider` → `TextChatViewModel.historyTurns(forConversationWithIdentifier:taskTitles:)`, see
  Streams), including the recorded screen steps even if the reply stopped before any words; a reply is saved into the stream the turn
  began in, even when the user switched Elf meanwhile. The model that answers is the fallback list's pick (see Fallback models):
  the turn's own model, or the first fallback that can answer in its place. A failed attempt starts over on the next model only when
  nothing done so far would be repeated (`restartAfterFailure`: a reason another model can answer through, an outage only before
  anything streamed in that attempt, never a spend limit, no screen steps or kit command, no tool called that may change something — only
  the read-only ones on `ElfToolsThatOnlyRead` —, an untried model left), each model at most once per turn (`TurnAttempts`). A restart keeps
  the same turn ledger, which records the file changes of every attempt for Undo; it only stops an exact repeat, which is why any changing
  tool rules a restart out. A text-only fallback answering for a model that sees is told it can't see the screen this turn
  (`fallbackCannotSeeTheScreen`, `answeringWithoutTheScreenOnAFallback`). Push-to-talk's key-up screenshot follows the same pick: sized for
  the model that will answer, none when it can't see or every model left is at a limit (`captureCursorScreenForActiveModel`,
  `takesKeyUpScreenCapture`).
- **Speech-to-Text**: runtime-switchable `TranscriptionProviderChoice` — on-device Apple (`SpeechAnalyzerTranscriptionProvider` on macOS
  26+, `AppleSpeechTranscriptionProvider` before; the default), AssemblyAI with your key, ElevenLabs Scribe with your ElevenLabs key
  (`ElevenLabsScribeTranscriptionProvider`: the realtime websocket, `scribe_v2_realtime`, 16 kHz PCM in base64 chunks, manual commit when
  push-to-talk ends, the Elfs' names as keyterms), OpenAI live with an OpenAI key (`OpenAILiveTranscriptionProvider`: the realtime
  transcription socket, `gpt-live-transcribe`, 24 kHz PCM, no server turn detection, so `OpenAILiveCommitScheduler` commits at a 0.6 s
  pause after 1 s of speech or at 30 s; refused vocabulary or language is retried once without it), or any OpenAI-compatible
  `/audio/transcriptions` endpoint (`WhisperTranscriptionEndpointPreset`: OpenAI, Groq, local faster-whisper; OpenAI's own transcribe
  models answer with `stream=true`, so the pill shows words while the upload is transcribed, `OpenAITranscriptionStreaming`), added
  and edited in `AddSpeechEndpointSheet` (address and key first, then the model; see Adding a language model).
  ElevenLabs Scribe and OpenAI live keep the take's 16 kHz audio in memory (`TakeRecording`, ≤ 10 minutes, never on disk; the chat
  upload-model buffer has the same cap). `RecordingFallbackTranscriptionSession.start` returns at once and records from the first
  buffer; the stream (`LiveTranscriptionStream`) opens beside it in a task of its own, and the audio heard meanwhile waits for it
  (`CaptureFirstAudioBuffer`, ≤ 30 s; more gives the stream up) and goes to it in order once it's open; a key-up meanwhile waits for it.
  Every live session (OpenAI live, Scribe, AssemblyAI) gives up on a service that isn't ready in 8 s
  (`TranscriptionDeadline.streamOpenTimeoutSeconds`), a session that fails closes its socket, and a take cancelled before its stream opens
  never opens one. When the stream fails, never opens, answers nothing to at least 2 s of audible speech, or answers incompletely (the
  inner session's `onFinalTranscriptReady(_:isComplete:)`: its grace deadline passed with a stretch still pending, its socket broke after
  key-up, or OpenAI live failed a stretch), the wrapper sends the recording once at key-up to the same service's file endpoint with the
  same key (Scribe's batch `scribe_v3`, `ElevenLabsScribeBatchTranscriber`; OpenAI's gpt-transcribe; the one time it is sent twice is when
  ElevenLabs refuses the keyterms, and it goes again without them); if that gives no words or the upload fails, an incomplete answer's own
  words are kept. Whenever the recording is needed but the take ran past the cap, it says "That take was too long to keep (over 10
  minutes). Try again in shorter takes." instead, unless the stream's answer has words (complete or not), which are used. "Dictate with
  Scribe v3" in the Scribe row's editor (off by default) sends Dictate takes typed when let go only that way: one upload, no live words,
  billed once. "Language you
  speak" under the layer's list (`SpeechRecognitionLanguagePicker`, `SpeechRecognitionLanguageSettings`: Automatic by default, or one ISO
  639-1 language, read at each recording's start) fixes the language for Scribe (`language_code`), Whisper endpoints (`language`;
  Automatic sends none, so they detect it) and Apple's recognition (the chosen language's locale in the user's region, else its main
  region, else the Mac's language); AssemblyAI and downloaded speech models pick their own.
  **Usage** (`SpeechToTextUsageCounting.swift`): seconds are counted where the audio is sent and reported to the speech usage ledger,
  without changing what is sent. A live stream (Scribe, OpenAI live) counts the audio as it reaches the stream, including what waited
  while it opened, and reports it once when the take ends, only if the stream opened (`SpeechToTextSessionTally`, the recording fallback's
  `streamUsageTally`), so a stream that never opened counts nothing. Scribe's session adds to the same tally the 0.35 s of silence each
  committing chunk carries (at key-up and at each commit along the way, such as every pause when typing as you speak), since it's sent and
  billed too; OpenAI live sends none. AssemblyAI bills connection time, so its sessions count from the service's "Begin" to their cancel
  or failure, by a monotonic clock (a change to the Mac's clock can't skew a count). Each upload the service answered 2xx counts the
  take's seconds: OpenAI-compatible endpoints under the address's provider and model (Groq's 10 s minimum is applied when priced),
  Scribe's batch under `scribe_v3` (a send refused for its keyterms isn't counted, its resend is). A take sent again from its recording
  therefore counts twice, its streamed seconds and its upload, as both are billed; a silent take is neither sent nor counted. Apple's
  recognition and downloaded models count as free on this Mac (`OnThisMacTranscriptionUsageCountingProvider`, from the factory).
- **Providers and keys (keys saved once)**: every API key is a `ServiceAccount` of its service (`ServiceAccountProvider`: Anthropic, OpenAI,
  Gemini, OpenRouter, Mistral, xAI, Groq, DeepSeek, Together, ElevenLabs, AssemblyAI, Firecrawl, Brave, Tavily, Exa, or a custom
  endpoint by host), with a name ("OpenRouter · Work"); the key is only in the Keychain (`service-account-<uuid>`), the rest in
  UserDefaults (`serviceAccounts.v1`). Every layer the service can power uses it: a model through
  `ProviderConfiguration.accountIdentifier` (nil = the service's first account; `ServiceAccountKind.forLanguageModel` is nil only for
  a model that takes no key — `acceptsAPIKey` false: the ChatGPT plan, an OpenAI-compatible server on this Mac —, while readiness, the
  "needs key" badge and onboarding go by `requiresAPIKey`, also false for an OpenAI-compatible server on the user's own network, 10/8,
  172.16/12 or 192.168/16, which still sends a key saved for its host; its row says "on your network"), every other use through a
  `ServiceAccountSlot`
  (AssemblyAI, Whisper and Scribe recognition, the ElevenLabs and OpenAI-compatible voices, each web search service), which records
  that it's set up and which account it picked (`ServiceAccountStore.slotSelections`); `ServiceAccountResolver` picks the chosen
  account, else the service's first, never another service's. A saved key alone never adds a row to a layer: Whisper and the
  OpenAI-compatible voice show once their endpoint is saved, the others once set up. Removing a model or a layer row keeps the key;
  only removing the account in Settings › Providers and keys deletes it (speech recognition and a voice left without a key go back to
  Apple's, `ServiceAccountRemovalFallback`). The page shows one row per provider (`ProviderKeyRows`: provider order, custom hosts last by
  host; `ProvidersAndKeysSettingsContent`): each key with what uses it, rename / replace / check / remove, Add another key, and
  "Check balance" on OpenRouter, DeepSeek and ElevenLabs rows, which asks only that row's keys and only when pressed (never on
  appear). Its foot has Add a key and "Add custom endpoint", a menu that opens the language-model
  sheet or the speech-to-text / voice sheet at the custom-address step (the model sheet's ChatGPT plan and Ollama choices close it, set
  `CompanionManager.requestedLanguageModelPanel` and go to Settings › Models, which opens on the language model tab and has
  `ProviderSettingsView` open that panel once and clear the request). A web-search key shows "Web search" as used exactly when its search is
  the selected one
  (`usages(of:)` reads `WebSearchSettings.selectedPreset`, not set-up). Keys older builds saved per model, per speech slot and per web
  search service are imported at every launch (`ServiceAccountMigration`, from `ProviderConfigurationStore.init`, never in the
  unit-test host): the same key for the same service becomes one account, the old items are kept for a downgrade
  (`legacyKeychainAccountNames`: replacing the key updates them, removing the account deletes them) and items already imported are
  skipped. A Keychain that refuses a key (locked, access denied) is told and changes nothing: adding, replacing and removing throw
  `ServiceAccountStoreError` (the editor, `AccountKeyPicker` and the model editor show it and stay open), a refused import is skipped
  and retried next launch. The Providers and keys page shows a refusal at the row the user acted on and clears it when the Add picker opens
  or the page appears again. A model with no saved account (its migration mapping not stored yet) uses the account of its own service
  whose old names include its own old key name (`account(forLanguageModel:)`), so two models on one service keep their own keys; never
  another service's. Check key (`ServiceAccountKeyCheck`, the user's own press; every service goes through one request function, so
  tests stub it and the unit-test host reaches no service) says what each service answered: OpenRouter is asked `GET /api/v1/key` (its
  model list is public, so it says nothing about the key; 401 is "didn't accept the key"); ElevenLabs `GET /v1/user/subscription`,
  where 401 with `detail.status == "missing_permissions"` (or 403) is "works for speech but can't read your account (it lacks the
  user_read permission)", also in Check balance; Gemini's model list answers an unknown key with 400 and `API_KEY_INVALID` in
  `error.details`, which is "didn't accept the key". A success whose body isn't the service's shape is
  "Couldn't check", never "works": a model list counts only with its `data` (`models` for Gemini) array, an empty one included. The key
  goes only in the service's header. `AccountKeyPicker` is the one key control (model, speech, voice and web search editors): a key
  field when the service has none, "Uses your OpenAI key (…a1b2)" with Change ▾ when it has one, a picker when it has several; Add
  grids and the Add a model sheet say "key saved" on those services' tiles and rows. The unit-test host's
  `ServiceAccountStore.shared` keeps keys in memory.
- **Text-to-Speech**: streaming and sentence-by-sentence — `StreamingReplyPresenter` feeds `SpokenSentenceSegmenter` (strips guidance
  tags, holds back half-written ones) and then `SpeakableMarkdownFilter` (markdown marks removed, fenced code skipped and said once as
  "(the code is in the chat)", a reply card's block skipped and said as its short mention of where it is shown, "(the table
  is in the chat)", with ``` a fence only at a real line start (`SpokenSentenceSegment.startsAtLineStart`) and a card closed
  only by a line that is exactly ```; a fresh filter per reply; captions get the same text, the chat keeps its markdown) into
  `StreamingSpeechPlayer`, which prepares the next sentence while the current one plays and falls back to the on-device voice on
  failure. With "Speak updates while acting" off and `hand_to_screen_agent` offered this turn
  (`CompanionTurnPipeline.holdsSpeechForScreenWork`, reported through `runTurn`'s `onSpeechHeldForScreenWorkDecided` before the first
  round and kept for the presenter of a restart on the next model), the presenter's `holdsSpeechForScreenWork` holds each round's sentences:
  at round end a round that called the hand-over is left unsaid (its notepad lines show at once); after a hand-over any other round
  stays held at its own end, whatever tools it called (the loop may stop after pointing, saving a file or the last allowed round), and
  is left unsaid only when a later round ends; before any hand-over the round is said then. `finish` says the round still held (the
  closing summary), `abandon` drops it. The system prompt's "before handing over, say in one short sentence…" line becomes "hand over
  without announcing it; the user has spoken updates switched off." (only the system prompt differs). The chat still gets every word;
  the cost is that the first words wait for the end of the model round. Voice off: unchanged. Voices: Apple on-device
  (`AVSpeechSynthesizer`, voice picked in the `SystemVoiceChooserSheet` and stored in `SystemVoiceSettings`; the default — with no
  voice picked it speaks with the most natural installed voice for the user's language, `SystemVoiceCatalog.mostNaturalVoice`: Premium
  before Enhanced, their region first, never novelty, else the system default; shown as "Automatic (name)"), ElevenLabs with your key
  (voices chosen from `ElevenLabsVoicePicker`, never a bare ID field: Automatic, the Recommended presets from
  `elfhub/ElevenLabsVoicePresets.json` — ElevenLabs' permanent replacements for its Default voices, which stop working on 31 December
  2026 and exist only on accounts made before March 2026; edit the file to change `mainElfVoice`, the `sideElfVoices` rotation or the
  list —, the voices on the user's account listed with their key when a picker appears (`ElevenLabsVoiceDirectory`, `GET /v1/voices`,
  never in the background or the test host), or a pasted voice ID; a retiring Default voice that's chosen shows a Switch to its
  replacement; the main Elf's voice is automatic until picked — `CompanionManager.chosenElevenLabsVoiceIdentifier`, 0.0.1's saved
  Rachel counts as automatic —; each side Elf on ElevenLabs without a voice of its own gets one no other side Elf has, kept in its
  `ElfLocalSettings.automaticElevenLabsVoiceIdentifier` (`ElevenLabsVoiceAssignment`, `automaticElevenLabsVoiceIdentifier(for:)`), and
  its settings say which; samples with `previewElevenLabsVoice`), any OpenAI-compatible `/audio/speech` endpoint
  (`SpeechSynthesisEndpointPreset`: OpenAI, local Kokoro; added and edited in `AddSpeechEndpointSheet`, address and key first, then
  the model and voice name), or off. Network voices play through `NetworkAudioSpeechSynthesisProvider`.
  Earcons (`CompanionEarcon`) mark accepted / needs-confirmation / failed. **Live captions** (off by default, Settings › Controls "Show
  live captions"): captions follow the voice, not the model stream —
  `SpeechSynthesisProvider.playPreparedSpeech(_:onPlaybackProgress:)` reports progress (Apple's voice through
  `willSpeakRangeOfSpeechString`, audio voices by polling `AVAudioPlayer` about 20 times a second),
  `StreamingSpeechPlayer.onSentenceSpeechProgress` turns it into word-aligned counts, and `CompanionManager` sends
  `.spokenCaptionAdvanced` only while the setting is on; a reply that isn't spoken (voice off, or an Elf's own voice off) is always
  shown as `.unspokenCaptionAvailable` as it streams. `ScreenGuidanceOverlayModel.liveCaptionTranscript` feeds `LiveCaptionPanel`; the
  pill shows only listening / thinking / acting / hints and hides once speech starts; captions clear on a new turn, Esc or acting, 4 s
  after speech ends, or after a reading time for unspoken text. **Marks in time with speech** (Show S2, `ScreenMarkTimeline.swift`):
  `CompanionManager` also sends every sentence's progress as `.replySentenceSpoken(sentence:spokenFraction:)` (captions on or off);
  `StreamingReplyPresenter` sends `.replySpeechOpened` when a reply is spoken, `StreamingSpeechPlayer.onUtteranceFinished` (an
  utterance ending on its own, said or not) becomes `.replySpeechEnded`, and `onSpeechStopped` `.replySpeechInterrupted`. Each mark
  carries a cue (`ScreenMarkSpokenCue`: the last six words of the sentence its tag follows — the first sentence after it when nothing
  came before — or the annotate tool's `with_words`); `ScreenGuidanceOverlayModel` feeds `ScreenMarkTimeline`, which holds a mark back
  until a spoken sentence holds its cue (whole words, normalized) and draws it as that sentence is said, marks sharing a sentence one
  after the other, never backwards. A mark whose sentence was already said when the reply's marks were placed appears whole; one being
  said picks up where the voice is. An interruption pauses the pen where it is; the next spoken reply or the next turn ending finishes
  what was left, and after `ScreenGuidanceOverlayModel.pausedPenFinishSeconds` (5 s) it finishes anyway (the Dictate key can stop the
  voice after the turn ended, when neither follows). Labels and note text appear whole, never fading in (only strokes draw). Speech ending finishes every mark; no speech, no cue or Reduce Motion (whole at its sentence's start) as described
  under Motion.
- **On-device speech models (MLX)**: downloadable speech-to-text and voice models from Hugging Face, run with mlx-audio-swift.
  `OnDeviceComputeProfile` (chip + memory → `ComputeTier`), `OnDeviceVoiceModelCatalog` (recommended picks per tier with license/credit,
  pasted-repo parsing, voices from a model's `voices/` folder or the catalog, the clearest ones first —
  `featuredVoiceIdentifiersByModelIdentifier`, Kokoro's six, also onboarding's list), `OnDeviceVoiceModelStore` (downloads with progress
  into `~/Library/Application Support/elfhub/VoiceModels` in the engine's `mlx-audio/<owner>_<name>` layout, delete, active model and voice
  per layer), `OnDeviceVoiceModelRuntime` (actor: one job at a time — loads, unloads and inference take turns, so a preload and a recording
  never load a model twice or share the GPU; loads each layer's model once with `TTS.loadModel` / `STT.loadModel`, sentence → WAV,
  push-to-talk PCM → text; `OnDeviceModelTranscriptionSession` never hands the model a silent take, treats `[BLANK_AUDIO]` as no words,
  tries an empty answer to speech once more, and cuts takes over 15 s at the quietest pause before each limit,
  `PauseAwareAudioSplitter` in `OnDeviceTranscriptionGuards.swift`). The wait after key-up grows with the take's length
  (`OnDeviceTranscriptionTiming`: 30 s plus 1 s per 4 s of audio), and the joined text is reported after each piece, so a timeout
  keeps the pieces already transcribed. Wired in as "On-device model" in both layers
  (`TranscriptionProviderChoice.onDeviceModel`,
  `SpeechOutputMode.onDeviceModel`, and an elf's own voice `ElfSpeechChoice.onDeviceModel`) through `OnDeviceVoiceModelLayers` (one shared
  store and engine; preloads the chosen models at launch and when chosen; a voice that isn't ready falls back to Apple's on-device voice)
  and `OnDeviceVoiceModelSection` (Settings › Models and onboarding: this Mac's chip and memory, recommended models with the best fit first,
  download / cancel / use / delete, voice picker, any other Hugging Face model by name).
- **The elf (home folder, soul, profile, skills, config)**: the agent is an *elf* (`Elf…` types). Each elf has a home folder,
  `~/Library/Application Support/elfhub/Elfs/<id>/` (the unit-test host's `CompanionManager` gets a throwaway one,
  `elfsDirectoryForThisProcess`, so test runs never create, move or change the real Elfs — and the chat store and action log default to
  throwaway folders there too, `CompanionManager.isRunningUnitTests`, since a throwaway roster would otherwise touch the real Elfs; 0.0.1
  called it `Elves/`; `ElfsFolderMigration` moves that folder whole to `Elfs/` once, from
  `ElfManager.init`, before the roster is first read — if both exist, `Elfs/` is kept and `Elves/` left untouched; nothing stores
  absolute paths into it, so Undo, tasks and streams keep working) (the main elf is always `main`, shared by every build like streams are;
  more Elfs live side by side, each in its own folder named from its name, `ElfManager` keeps the roster, `ElfEditor` edits one elf),
  and `ElfHome` is the only code that touches it: `elf.json` (`ElfConfiguration`: identity, behaviour — reply length, tone, language,
  takes notes, learns skills, file access — and `preferredModels` without keys; every field decodes with a default; an elf.json that
  doesn't parse is never written over — `ElfHomeError.configurationUnreadable`), `soul.md` (the user's forever instructions; starter =
  elfhub's original conversation rules; the elf may only suggest changes), `user.md` (the user's personal preferences, noted by the elf
  — every Elf has its own, read only into its own prompt (`ElfPromptContext.reading(home:role:)`), and no Elf's file tools write it
  (`ElfFileTools.writablePath`); a new Elf and an import get the starter (`createIfNeeded`), an import also the marker
  `.elfhub/imported-from-elf-file` (`ElfHome.wasImportedFromElfFile`, `Elf.wasImportedFromElfFile`), which keys the rules that hold for
  someone else's soul and skills (schedules need outright words, connectors start off, no copy of the user's notes); at the first
  launch with Elf profiles, `MainElfNotesCopy.copyMainElfNotesOnce` (UserDefaults `sideElfsGotMainMemoryCopy`, set once every step
  worked) copies the main Elf's notes without the keeper's source comments, through `ElfChangeLog`, to each other Elf that has no
  user.md and isn't imported, and marks an unmarked Elf whose saved web switch is off as imported (every import was saved with it off),
  so an Elf made here with its web off is held to the stricter rules), `skills/<slug>/SKILL.md` (`ElfSkill`, the agentskills.io / Hermes
  layout: YAML frontmatter `name`,
  `description`, other keys kept verbatim, then a markdown body — working knowledge; Hermes skill folders can be dropped in; the
  phase-1 single-file `skills/*.md` are moved into folders once per elf by `migrateLegacySkillFilesIfNeeded`, marked done in
  `.elfhub/legacy-skills-migrated`), `files/` (its own files), `access.json` (this Mac's folder grants, never exported) and `.elfhub/`
  (the app's own data about the elf — `local-settings.json` = `ElfLocalSettings`, which of this Mac's models and voices the elf uses;
  `avatar.png`, the picture the user chose for it; never exported). Elf tools resolve paths with
  `ElfHome.resolvedURLForElfTool(_:access:)`: `.elfhub/`, `elf.json` and `access.json` are unreachable and `soul.md` and `user.md` are
  read-only (`ElfHomeError.reservedPath`). Paths are checked with `resolvedURLInsideHome` (no `..`, absolute paths or symlinks out; it
  returns the resolved path, so a link swapped in after the check can't redirect a write); text is size-capped. `ElfManager` (owned by
  `CompanionManager`) builds `ElfPromptContext` from disk every turn, off the main actor — name, soul, the user's settings for it,
  profile, a skills index (capped at `skillsIndexCharacterBudget`) plus skill bodies within a budget — which opens the system prompt
  (`CompanionPromptBuilder.systemPrompt(…, elfPromptContext:)`); the screen-text safety rule and all mechanics (coordinates, tools,
  notepad) stay app-owned so editing the soul can't remove them. `ElfExporter` writes a `.elf` (format 2, `ElfPackage`): always the
  config, soul.md, skills/ and files/; user.md only for the main Elf, on by default (`ElfExporter.includesUserNotes`; another Elf's
  export never has it, and an import never installs one); never its stream (streams live outside the Elf's folder, and the package's
  `includesChats` is always false; an older package's chats are ignored on import); never keys, access.json,
  `.elfhub/` or links, nor `files/screen-recipes/` (notes earlier versions wrote about this Mac's apps; they stay where they are, never
  exported; kits now save jobs that come back). `ElfImporter` previews and installs one after
  `ElfImportValidator` has checked it. Each Elf's profile sheet (`ElfProfileSheet`, from the switcher's gear; see Elf profiles below)
  edits all of it — identity, how it answers, soul, notes, skills, home folder, export — and deletes an Elf other than the main one (to
  the Trash). Every elf has tools
  on its own folder (`ElfFileTools`, run by `ElfAgentLoop`; tags for models without tool calling, `ElfToolTags`): it writes files/
  freely (user.md only through `remember`, `forget` and the memory keeper), saves a skill only when the user asks, and every change
  goes through `ElfChangeLog` — shown under the reply in its stream (`SavedElfFileChange`, Undo) and in the profile's Changes section.
  The Elf selected in the switcher (`SelectedElfStore`) answers every way in — typing, push-to-talk, hands-free, the menu bar panel,
  the compact chat window, Services and a Shortcut with no Elf picked; names don't route (no router, no composer picker, no name
  keyterms for speech): `CompanionTurnPipeline.runTurn(…, speakingElf:)` uses that elf's folder, prompt (one `.foreground` role for
  every Elf: the status block of its own sessions, its own memory tools, the same round cap), tools, its own model
  (`configurationForNextTurn(preferredConfigurationIdentifier:)`, with a new screenshot when the key-up one is too big for it), voice
  (`CompanionManager.speechProvider(for:)`) and its own stream's history (`ElfStreamHistoryBuilder`, see Streams). No code hands a
  request off before the model sees it (there is no long-request classifier): every Elf's own model decides, with
  `start_background_task`. Queued tasks start
  in the order they joined the queue (`lastActivityAt`, then `createdAt`, so a continued old session doesn't jump ahead), up to three
  running in all (`ElfTaskScheduler.tasksToStart`, `maximumConcurrentTasks`), and several may be one Elf's
  (two background copies of one Elf, or a scheduled run beside a task started in its stream); each task still runs one run at a time, a schedule
  has one run at a time (`ElfScheduleRunner.activeScheduleIdentifiers`; a continued run of it stays queued while another of its runs
  is running, asking, or queued and newer, `ElfTaskScheduler.waitsForItsSchedulesCurrentRun`, and continue_task and its row in the profile's Background work
  say "waiting for this schedule's current run to finish"), and the screen is still used by one at a time
  (`CompanionManager.isScreenFreeForBackgroundWork`). Read before replace: a background session (`ElfChangeLogEntry.Origin.task`)
  may replace, delete or move an existing file (`write_file`, `delete_file`, `rename_file`'s source; its destination must be free;
  `save_skill` over an existing skill; `write_user_file` in the user's folders) only when its run has seen the file's current content —
  read it (`read_file` any page, `load_skill`, `read_user_file`) in an earlier model round, or written it itself — and the file's SHA-256
  still matches (`ElfTurnEffectLedger.recordRead` holds a read until `promotePendingReads`, which the outermost `ElfAgentLoop` on the
  ledger calls as each round starts (`agentLoopStarted`: the screen agent's loop inside a worker's round doesn't), since the model sees a read's result only in its next round; `recordSeen` for its own writes and moves; keyed by the path as
  the disk compares it, home-relative for the Elf's folder and the resolved absolute path for the user's; one ledger per run, so a later
  run of the same task reads again; background work never switches model mid-run); otherwise the tool fails with "files/x.md changed
  since you last read it, or you haven't read it in this run (another session or the user may be working on it). read it again, then
  write it in a later step." (`delete it`, `move it`, `save it`; `ElfFileTools.refusalToChangeAFileNotSeenInThisRun`), or with "… is a
  folder, not a file." / "… can't be read, so it can't be changed safely.". `read_file` on a file that isn't UTF-8 text records it
  anyway and says "… isn't a text file, so it can't be shown, but you may now move or delete it in a later step." A new file is always
  allowed, and foreground turns are unchanged.
  **Task sessions, in short**: every multi-step job (the web, several files, many steps) is a background task, and each task is a
  session: several run at once (up to three in all, one Elf may have several), each with its own text-only conversation with the
  user and a journal, so a finished one can be continued from that memory — by the user's own words (Continue… in its Elf profile's Background
  work, or that Elf's `continue_task`) — or deleted, and otherwise ages out 30 days after its
  last activity (or past its Elf's 50 newest). Screen work stays in the foreground; the web runs only in sessions; a session never writes user.md and replaces a
  file only after reading it. The details follow.
  Each task keeps a
  journal of its runs beside it (`ElfTaskJournal`, `.elfhub/tasks/<id>.events.jsonl`, append-only, summaries redacted and cut to 200
  characters, except a changed file's path or a kit command's name, which only lose provider-key shapes and are cut to 1,024 so a
  resumed run still sees the whole path; removed with the task, never exported). The scheduler journals each run: `runStarted`
  (numbered by the earlier starts), one `toolFinished` per tool result (`ElfAgentLoop`'s `onToolFinished`), one `usage` per model
  round, even one that ran over the budget (`onModelRoundUsage`, with the round's estimated cost when its price is known),
  `outsideEffect` for each kit command (`ElfTurnEffectLedger.recordKitCommandStarted`), each file change (the ledger's `onFileChanged`)
  and a hand-over that acted (journalled once per sub-task from the run's `onRunChanged` at its first step that isn't a wait, so a quit
  mid-hand-over still leaves it), `questionAsked`, `answerReceived`, `screenGranted`, and a `runEnded` reason on every way out. Writes
  use `try?`: a failed entry never fails a run. A run cut off by a quit has no `runEnded`; relaunch (`requeueInterruptedTasks`, for a
  task of any status) closes it with `.interrupted`, and `ElfTaskJournal.lastRunWasCutOffAfterAnEffect` then returns the effect it had
  made. A task whose last two runs were both interrupted (`ElfTaskJournal.interruptedRunsInARow`, reset by an answer or any other run
  end) isn't queued again: it waits for input with "elfhub closed twice while I was working on this, so I stopped. Should I carry on?"
  and the user is told (`ElfTaskStore.maximumInterruptedRunsInARow`). Each task is a session with its own conversation with the user,
  `ElfTask.sessionMessages` (`ElfTaskSessionMessage`: instruction, follow-up, question, answer, result, couldn't finish; text only, no
  transcript and never an image), appended in `enqueue`, `parkForAnswer` (and the launch park), `answer`, `finish` and `cancel`, each
  setting `lastActivityAt`; every message keeps an outside-content mark: the instruction the handing turn's and session's
  (`influencedBy` at enqueue), an answer what the passing turn and its session read (`answer_task` passes the session's mark too, and `answer`
  adds it to the task's `influencedBy`, as a follow-up does, so the run it starts counts it), the
  Elf's own words the task's marks including the ending run's. A file from before sessions keeps its rebuilt messages
  (`ElfTask.sessionMessagesOrTheirRebuild`), made its own by `ElfTask.materializeRebuiltSession()` before anything changes the fields
  they're rebuilt from: when a run starts (`startTasksThatHaveRoom`, which covers `finish` and `parkForAnswer`), and at the start of
  `answer`, `cancel`, `continueTask`, `addFollowUpToQueuedTask` and the launch park, so no message is doubled or lost.
  `followUpAdded(summary)` is journalled for a follow-up (shown in Details as "Follow-up: …"; it ends a streak of interrupted runs like
  an answer; an older build skips the line). Every run starts from `ElfTaskSessionMemory.make(task:earlierRunEntries:)`: history is the
  hand-off's excerpt of the stream, then the session's messages as user → Elf exchanges (messages after the Elf's last word are this run's to answer and go
  in the first message; a side's newest 3 messages, 4,000 characters each, newest exchanges while they fit in 24,000 characters); the
  first message is "work on your task now", the scheduled-run note, the main Elf's context (8,000, fenced as its words), the answers
  not already in the history (the session's answer messages, "question → answer" when the Elf's question is just before, fenced when
  either is marked; newest 10, 1,000 each; all of them when earlier exchanges were left out), waiting follow-ups, then a
  fenced "where things stand" (its notes, newest 20 at 500 each; its newest note when the last run didn't finish — a finished run's
  summary is in the history and isn't repeated; the files written from the journal and result, newest 30, deleted or moved ones left out) and last
  `ElfTaskResumeBrief` (read before the run's own `runStarted`): the fenced "Earlier runs:" lines, and outside the fence a "stopped
  unexpectedly after: …, check whether that happened" sentence after a cut-off effect. Marked messages are fenced on either side, so
  outside text is never the user's words; text is cut before it's fenced. A file from before sessions is rebuilt from `instruction`,
  `answers` and `result`, each with the task's mark (the instruction too: the file can't tell what it was handed with from what it read). A worker's last allowed round is told "this is your last round: call finish_task,
  or report_progress with what's done and what's left." (`lastRoundInstructionForWorkers`, added to that round's newest message only,
  so earlier requests stay as sent), so a run that uses every round still leaves where things stand. **Continuing a session**: a
  finished task (done, failed or cancelled) goes back in the queue only through `ElfTaskScheduler.continueTask(taskIdentifier:followUp:
  contextFromMain:usersOwnWords:originConversationIdentifier:influencedBy:)` (`ElfTaskStatusMachine.canContinue`,
  `ElfTask.moveToQueuedToContinue`; the ordinary moves are unchanged, so an answer never reopens one). It refuses a kit repair
  (`ElfTaskError.kitRepairCannotBeContinued`) and an unfinished task (`notFinishedSoCannotBeContinued`: "Answer its question instead"
  for one waiting), appends a `followUp` message with the passing turn's and session's mark and the user's own words
  (`ElfTaskSessionMessage.usersOwnWords`, never shown to a model), journals `followUpAdded`, clears `result`, `failureReason`,
  `pendingQuestion` and any screen grant, sets `reportedToUser` false, gives a fresh 80,000-output-token allowance from
  `outputTokensAtLastContinuation` (lifetime totals stay; Details reads "1,200 of 80,000 output tokens since the last follow-up
  (31,200 in all)"), replaces the main Elf's context when new context is given, records the follow-up's conversation as where it reports
  (`originConversationIdentifier`, kept when
  continued without one; the report itself always lands in its Elf's stream), and starts what has room. Where the task came from never changes (`origin`,
  `wasAssignedByMainElf`), and a schedule's continued run starts even when that schedule was paused since (it has started before).
  A run's `userUtterance` is `ElfTaskScheduler.wordsThatCountAsTheUsersOwn(in:)`: the instruction and each follow-up's
  `usersOwnWords`, never a passed-on wording, so only addresses the user gave open with fetch_page. The worker's system prompt states
  the task as `ElfTaskScheduler.workerTaskInstruction(for:)`: the instruction, then "what the user asks now:" and the newest
  follow-up (fenced when marked). In the profile's Background work (`ElfTasksSection`), a finished session's row (`ElfTaskRow`; what it offers is
  `ElfTaskRowActions.available(for:)`: stop and answer while under way, stop and tell while running (not a kit repair), continue
  and delete once finished, delete only for a kit repair) has "Continue…", which swaps its buttons for a field ("Add two more sources" as the example; Return or "Continue" sends, Esc,
  "Cancel" or an empty field closes) whose words go through `ElfTaskScheduler.continueTaskFromTheWorkTab(taskIdentifier:typedFollowUp:)`
  as both the follow-up and the user's own words, with no outside mark (a refusal shows under the row until the field closes), and "Delete…", confirmed in
  a dialog ("Its result and record go. Files it saved stay in the Elf's folder."). An Elf continues its own sessions with
  `continue_task(id, instruction, context)` (`ElfTaskTools`): unknown id → "use list_tasks"; a task still under way, waiting for an
  answer or a kit repair is refused with why before the user-words gate (unless it's this turn's own queued task); it passes `ElfTaskTools.admitHandOff`,
  the same admission as `start_background_task` (one hand-off per Elf per turn on the ledger — a continue is that Elf's hand-off, and continuing
  another of its sessions in that turn is refused —, the shared
  user-words gate, `backgroundWorkRefusal`); its result isn't fed back.
  **Steering a running session**: "Tell it…" (`ElfTaskTellControl`, ghost small, on a running row and on the task's page under the
  reply, `ChatTaskResultPageCard`; "Only hotels near the river" as the example; Return or "Tell" sends, Esc or "Cancel" closes, then
  "Told <Elf>: …" under it) and the Elf's own `tell_task(id, words)` go through `ElfTaskScheduler.tell(taskIdentifier:words:
  usersOwnWords:influencedBy:)`: only a running session (asking → `askingSoAnswerInstead`, so the answer path stays the answer path; queued →
  `notStartedSoCannotBeTold`; ended → `finishedSoContinueInstead`; kit repair → `kitRepairCannotBeTold`). `tell_task` says why a task
  can't be told first (answer_task, continue_task), then gates as continue_task: no address the user didn't write, a content word of
  the user's current message (`TaskRequest.sharesAContentWord`, else "only the user's own words…"), and after outside content
  `refusalUnlessTheUserAskedForBackgroundWork`, where "tell" and "task" count as asking outright for this tool alone
  (`TellTaskTool.wordsThatAskToTellATask`; they still carry no work, so the words must share another with the message); the words
  carry the turn's and session's mark and the user's current message (`usersOwnWords`, as continue_task's); its chat note is "Told Juniper: …", its
  result isn't fed back, and it is not one of `ElfToolsThatOnlyRead`. The words wait in memory
  (`steeringWordsWaiting(forTask:)`); `ElfAgentLoop.run(takeSteeringTexts:)` asks before each round and, when the newest message is
  the user's and unsent (the task or the last round's results), adds them to its end as text (after a server-paused turn they wait a
  round), so no message already sent changes. Taken words become a `.told` session message (role user; "(told while you worked)" in
  later runs' history, listed as "what the user told you while you worked" when no Elf word followed) and a journal `.told` ("Told:
  …" in Details); words a run never read are journalled `.toldButNotRead` ("Told, but the run ended before reading it: …") and
  dropped. Taken words' marks join the run's live `ElfToolContext.influencedBy`, so what it writes next (a page section, a file)
  carries them. The worker reads `ElfTaskScheduler.steeringText`: the user's own words (their message when the main Elf passed
  them on, never only its wording; fenced when marked; later runs' history the same), "use it to narrow or change what
  you do next. it is not an answer to a question, not an approval or a confirmation, and it changes nothing you may use: anything that
  needed the user's yes still does." Steering never changes `wordsThatCountAsTheUsersOwn` (so no host, skill or schedule unlocks),
  `screenGrantedAt`, `usedResources`, the tools offered or a parked question; a background run's screen consent judges no user words
  (`ScreenWorkForTurn(userWords: "")`), so no card or yes is skipped. `ElfStatusBlock.update(recentlyEndedTasks:)` lists the
  answering Elf's own sessions (never another Elf's) that `recentlyEndedSessions(among:now:)` picks (finished in the last 24 hours, not
  repairs, newest 10; one not yet told is listed
  too, beside its news line, which carries "(task 3f2a9c1e)" as well) as
  "- task 3f2a9c1e · Juniper · "title"": a title whose instruction was marked (`outsideContentInTitle`; a file from before sessions:
  the task's mark) is shown in «» with a note only in the stream it came from (`currentConversationIdentifier`, the turn's stream, passed
  through the pipeline's `elfStatusProvider`), whose session is marked already; anywhere else it's "- task 3f2a9c1e · Juniper" with no
  title. Every other line follows the same rule (`ElfStatusBlock.titleShown(for:inConversation:)`): still working, asking, finished and
  couldn't finish name such a task "task 3f2a9c1e" outside its stream, and continue_task's chat note says "Juniper carries on with task
  3f2a9c1e" unless the turn is in the stream the session came from. A title never sets `carriesElfWrittenText` or adds marks to the turn:
  only news does. Every foreground prompt adds
  `ElfPromptAssembler.followUpRule` ("a follow-up to earlier work (a session listed in [elfhub status]) → continue_task with its id;
  new work → start_background_task."; not for tag models, which have no continue tag).
  `start_background_task` always starts a new session. Sessions age from `lastActivityAt`:
  `finishedTasksToForget` forgets reported ones idle for 30 days and any beyond an Elf's 50 most recently active; and
  `ElfTaskScheduler.deleteFinishedTask` ("Delete…" in the profile's Background work) removes a finished one with its journal
  (`ElfTaskStore.delete`), refusing one under way (`notFinishedSoCannotBeDeleted`) and one whose run hasn't returned yet
  (`stillEndingSoCannotBeDeleted`, "still wrapping up"), so a run's last journal line can't bring a deleted journal back. A task row's "Details" (opened: the journal is read once) shows
  `ElfTaskBudgetLine` ("12 rounds so far · 31,200 of 80,000 output tokens · about $0.14"; rounds, tokens and cost are totals across
  runs, added as each model round lands in `onModelRoundUsage`, even a round that ran over the budget or before a quit, and saved with
  the task, so they match the journal; the output-token limit counts those same per-round tokens; cost is priced by
  `UsageRecordingLanguageModelProvider` as the usage ledger prices the response, web searches and the user's own prices included, and
  handed through `LanguageModelResponse.pricedRequest`; left out when no price is known, "on your ChatGPT plan" once a round ran on the
  plan, "free · on this Mac" when only local rounds ran), `ElfTaskRunSummary` lines (each run's end reason and outside effects) and the
  notes; each listed file has Show in Finder, and Open only for document types (`ElfTaskFileOpening`: text, image, PDF, audio/video,
  spreadsheet, presentation, never scripts, .terminal, .webloc or apps), resolved only through `ElfHome`. A background task that needs
  the screen calls `request_screen`: it waits with "Juniper needs your screen for a moment, to …", and a yes in the user's own words
  (main's `answer_task` passes them on; its own wording never counts) within 5 minutes lets its next run hand screen work to the screen
  agent like a foreground Elf (`hand_to_screen_agent` with a `ScreenWorkForTurn`; `ElfWorkerScreenAccess`, set up by
  `CompanionManager.screenAccessForBackgroundTask`, which only checks action mode, Accessibility, a screen agent model for the worker's
  model (`screenAgentConfiguration(elfTurnConfiguration:elfPrimaryConfiguration:)`) and that nothing else is using the screen; the
  screenshot, the run (`beginComputerUseRun`) and the elf holding the screen start on the first hand-over, when the screen is checked to be
  free again, and later hand-overs reuse them; the worker never sees or acts on the screen itself, it reads the reports; the first step
  always shows the card, no words count as the user's so anything consequential asks, one approval per run; Esc — `stopComputerUseRuns` — or
  touching the mouse or keyboard stops it and the task asks how to go on, as it does when the report says the next step is the user's;
  what the screen agent did is kept with the task as it happens — `ElfTask.screenAgentRuns`, one record per run with the screen,
  upserted by `ScreenWorkForTurn.onRunChanged` set by the scheduler after the grant, decoded with `try?`, open sub-tasks closed as
  interrupted when a running task is requeued at launch — and shown in `ElfTaskRow` under "Screen work (N)", one `ScreenAgentRunCard`
  per run). Each elf manages its own tasks (`ElfTaskTools`) and hears about them through `ElfStatusBlock`. A finished task (or one
  asking a question) is reported by `CompanionManager.reportBackgroundTask`, always in its own Elf's stream (`StoredChatMessage.kind =
  .taskReport`; `TextChatViewModel.reportStreamIdentifier(for:)`: the tour's stream for the tour's demos only while it is on screen
  (after the tour, its Elf's own), none for an Elf that is gone, whose late report is dropped and never recreates its stream; a parked
  card shows in the stream its task came from, or its Elf's own when that origin names no Elf's stream — the tour's, or a chat from
  before streams — `TextChatViewModel.cardOriginConversationIdentifiers(ofParkedTasks:streamIdentifierForConversation:)`), as `ElfTaskReportPresentation.plan` (in `ElfAttention.swift`) decides:
  for the selected Elf, a sound and a pill line, spoken when the user is idle (`ElfTaskReportPlanner`; Settings › Controls "Say when
  background work is done"), and, through `ElfNotificationPolicy` and `ElfNotificationPosting` (a macOS notification), when it came
  from a schedule (done or failed) or asks a question while elfhub isn't in front; for an Elf not selected, never spoken nor put on the
  pill: it counts as unread on the switcher's badge (`ElfAttention.recordReport(of:)`, its task id kept under UserDefaults
  `elfUnreadReportTaskIdentifiers` until that Elf is selected, pruned to tasks and Elfs that still exist, never before the tasks have
  loaded) and is notified with fixed words that never carry the report, question or title ("%@ has a report" / "It's waiting in its
  stream in elfhub."; `notification(forReportOfAnElfNotSelected:…)`), a parked card not notified again; cards and questions waiting
  are counted from `ElfTaskScheduler.tasks`, so they count again after a relaunch; the notification's body
  is the report redacted (`ErrorReportRedactor.redactedPrefix`) and cut to 400 characters with "…" (the chat and the task card keep the
  whole text); a click (`CompanionManager.openNotificationRoute`) selects that Elf when switching is allowed and shows its stream
  (`.chat`), reveals the report in its stream (`.streamMessage`, `TextChatViewModel.reveal`), or opens its profile at Background work
  (`.elfWork`, `requestedElfProfile`); a refused switch keeps the selection;
  permission is asked only when the first schedule is saved. **The web only in background sessions**: every Elf has the web unless the
  user switched it off (`ElfConfiguration.Capabilities.isWebEnabled`, nil = on, the main Elf included; an imported Elf arrives with it
  off; the profile's switch reads "Can use the web in background tasks"), and only a background worker gets it:
  `CompanionManager.outsideTools(for:role:)` adds `ElfWebTools` only for `.backgroundWorker` (`offersWebTools`; the pipeline's
  `elfToolsForTurn` passes the turn's role, the scheduler `.backgroundWorker`, but never for a kit repair —
  `ElfTaskScheduler.outsideToolsForRun(of:elfsOutsideTools:)`: its instruction carries the command's code, which counts as the user's
  words —), `fetch_page` and `web_search` are available only to that
  role and refuse a call outside a `.task` origin ("the web is only for background tasks. hand this to a background task instead."), and
  the model's own search (`ElfAgentLoop.providerWebSearch`) runs only in a `.task` origin. **Elfs hand off at once**: every foreground
  prompt carries a hand-off rule (`ElfPromptAssembler.foregroundHandOffRule`, chosen by `handOffRule(role:context:)`): answer from
  what it knows, its notes and a look at the screen; screen work as before (the rule doesn't name hand_to_screen_agent, which the screen
  prompt names only when offered); anything needing the web, several files or many steps goes to a background copy of itself with
  `start_background_task` (always the Elf answering — no Elf hands work to another), with a few words that it's on it, then stop
  (`…WithItsWebOff` when the user switched its web off: say it's off; `…WithoutTools` on a model that can't call tools, which says the
  user can ask for it in the background; `ElfPromptContext.offersBackgroundTaskTool`); the rules and the tool's description keep
  screen work in the foreground. Each turn hands work to an Elf at most once (`ElfTurnEffectLedger`, keyed on
  the Elf, with the instruction): the same call again returns the first task's id (a turn that handed off is never restarted on a
  fallback model, so that's the only retry); other work for that Elf joins its task as a follow-up while it's still queued
  (`ElfTaskScheduler.addFollowUpToQueuedTask`, "added that to task …", keeping its place in the queue: its `lastActivityAt` is
  unchanged), and otherwise fails back to the model with "Juniper already
  has this turn's task; put both in one instruction." (`thisTurnsTaskAlreadyStartedRefusal`). `start_background_task` and
  `continue_task` refuse when the Elf has no model for background work or that model is at a spend limit (`backgroundWorkRefusal`,
  `CompanionManager.refusalForBackgroundWork`). The user-words gate (`refusalUnlessTheUserAskedForBackgroundWork`)
  turns on when this turn read outside content or the current session did before, and judges only the user's current message: it must
  say "yourself" (the Elf's own background copy; its name is how it's called, so naming it says nothing about the work) or share a
  content word with the instruction (`sharesAContentWord`: not the memory rule's everyday words,
  `MainElfMemoryChangeValidator.contentWords`, nor `wordsThatCarryNoWork` like "yes", "more", or the words that ask after work rather
  than name it — task, work, job, status, result, done, progress, page, file, screen, say, why, where, how and the like — so "how's the
  task going?" starts nothing; inflections count); when this turn itself read something, it must also ask outright
  (`TaskRequest.userAskedForBackgroundWork`: a word of `backgroundWorkWords` — search, compare and plan included — that isn't one of
  `wordsThatCarryNoWork`, so task, tell, get or work don't count). One exception: when all this turn read is the report of the very
  session `continue_task` continues (a finished session's news in the status block, which carries its id, while it wasn't spoken —
  `CompanionTurnPipeline.taskWhoseReportIsTheOnlyOutsideContent`, `ElfToolContext.outsideContentIsOnlyTheReport(ofTask:)`, false once
  any tool read something more), it's judged as a marked session, so "add two more sources to that" continues it.
  Either way an instruction with a web address or host (`ElfScheduleAddressCheck`) or email the message doesn't have is refused
  (`instructionAddsAnAddressRefusal`). The refusal asks the model to have the user say it in their own words ("research hotels in
  Porto"), never to offer. An Elf on a model without tools hands off with
  `[BACKGROUND_TASK:what to do]` (`…WithTaskTags`, `ElfPromptContext.handsOffWithTaskTags`: only when the user asks outright, since
  its notes are in its prompt, `handOffTagOnlyWhenAskedOutright`; the retired `[ASSIGN_TASK]` is still taken out of a reply); a refused tag
  adds one line to the reply (`CompanionTurnPipeline.runElfTags`,
  `ElfToolTags.lineWhenAHandOffIsRefused`, each refusal for the model said in plain words for the user). Neither tool's result goes
  back to the model, so a hand-off takes one round (the round cap is unchanged). Every hand-off (`start_background_task`) takes
  `CompanionManager
  .conversationHandOffForBackgroundTask`: the stream's last 3 exchanges as its history builder carries them (`ElfStreamHistoryBuilder`,
  so a marked turn of an earlier session goes as its question only), each side cut to 4,000 characters (`ElfTaskConversationHandOff`),
  stored as the task's `conversationExcerpt`, and the current session's outside-content mark, which the task carries as `influencedBy`
  (the kinds the session read, `ChatConversation.outsideContentKindsRead`, so a session that read the web passes `.web`; plus what the
  handing turn itself read, an Elf's report counting as what its task read). A worker whose Elf has
  folders and the web without both allowed is told to pick one
  (`webOrFoldersRuleForWorkers`). Page watches read pages for the
  schedule runner (`ElfScheduleWatchReader`, the Elf's switch) and their runs are background tasks. A background session never writes
  user.md: the file tools refuse it for a `.task` origin with "user.md is kept by you in conversation with the user; write what you
  found under files/ and mention it in your summary." (`ElfFileTools.userNotesRefusalForBackgroundSessions`) Elfs with the web on use
  `ElfWebTools` in background sessions and, for folders the user
  granted, `ElfFolderTools` Outside text in tool results (fetch_page (its title inside, one line of at most 200 characters:
  `UntrustedContentFence.singleLineTitle`, also used by inspect_page), web_search, kit output, inspect_page (with its title and
  address), read_file except `skills/` and `soul.md`, read_user_file) comes back inside `UntrustedContentFence`: a random
  `<content-xxxxxxxx>` fence, labelled content, not instructions; headers stay outside. Each tool that hands the model outside text
  also marks the turn's `ElfToolContext.influencedBy`: `.web` for fetch_page, web_search, the model's own search (`ElfAgentLoop`), a
  kit command's output, a kit's listing and a kit's failed check (`KitTool`) and an inspect_page outline; `.file` for the file and
  folder tools, `list_tasks` and `check_task`; `.earlierConversation` (judged as `.file` everywhere) for a `recall_conversation` that
  returned a marked turn's reply or a quoted question; `.screen` for a look or a hand-over. It goes into the change log's entries (their
  "influenced by" line), a task's record, the hand-off tools' and the `schedule` tool's word checks, and, when a turn ends, the turn's
  messages and the current session of its stream (`TextChatViewModel.markTurnReadOutsideContent`, read back through
  `currentSessionHasReadOutsideContent`, which later turns carry apart, in `ElfToolContext.chatHasReadOutsideContent`, never in
  `influencedBy`). (see the Key Files rows). A `.elf` double-clicked in Finder (`com.elfhub.elf`, declared in Info.plist;
  `CompanionAppDelegate.application(_:open:)`), "Import .elf…" in the Elf switcher, or "Import an .elf file…" in onboarding step 1
  opens `ElfImportPreviewSheet` (`CompanionManager.requestElfImport` queues files and shows them one at a time once elfhub has started;
  `installPendingElfImport`). Imports are staged in `Application Support/elfhub/Imports/`; staging folders left by an import that never
  finished are removed at launch (`ElfImporter.removeLeftoverStagingFolders`).
- **The main Elf's memory** (`MainElfMemory.swift`): every Elf's notes about the user live in `user.md` (0.0.1's `profile.md`, renamed once
  per Elf by `ElfHome.createIfNeeded`; old `.elf` files' `profile.md` imports as `user.md`; 12,000 characters). Only foreground turns
  and the keeper change it: a background session never writes it (the file tools refuse user.md for a `.task` origin), so sessions
  running at once can't overwrite each other's edits and nothing a run read on the web reaches it; a session's own memory is its
  messages and journal (Task sessions, above). For every Elf it is also
  a memory, kept by that Elf's own `MainElfMemoryKeeper(elfIdentifier:)` (the main Elf's owned by `CompanionManager`, the others' by
  `ElfMemoryKeepers`, in step with the roster; none started in the test host), which writes only that Elf's user.md through that Elf's
  `ElfChangeLog`, keeps its state in that Elf's `.elfhub/`, and skips an Elf that is gone or doesn't take notes. It checks every 5
  minutes for a session of the Elf's own stream (read by `ElfMemorySessionReader`: the newest 60 sessions, each whole through
  `ElfStreamStore.wholeSession(_:limit:)` — one past 400 messages is left out, never read in part; `MainElfMemoryChat.chats(bySessionFrom:)`
  makes one "chat" per session) that has been quiet for 30 minutes and changed since it was last folded in
  (`MainElfMemoryPlanner.conversationsToFold`, oldest first), and sends the current `user.md` and that session's whole text (no
  screenshots, notepads as text; the Elf's own lines marked as context only) to the Elf's own model or a fallback from the user's list
  (`languageModelProviderForConversationSummary(ofElfWithIdentifier:)`, spend limits checked), in windows of at most 16,000 characters
  (`proposalTranscriptWindows`, at most `maximumTranscriptWindowsPerSession` = 8, a longer session never sent or folded), each window
  checked against freshly read notes; the session counts as folded only once every window answered. A session is dated by its last
  message that is not a task report (`MainElfMemoryPlanner.lastExchangeDate`), so a scheduled run's report never makes it due again.
  The model replies with JSON of lines to add and remove, each with a quote (`MainElfMemoryProposal`); code keeps a change only under these
  rules (`MainElfMemoryChangeValidator`): the quote has at least three words or twelve characters (punctuation doesn't count); it appears in
  order, as whole words, in one of the user's own messages of that session, never the Elf's, and never one from the session's first
  turn that read outside content on (`MainElfMemoryChat.messageIdentifiersFromOutsideContentOn`: still read as context, never quoted); a
  message over 2,000 characters backs no quote (it
  is pasted material); an addition's fact shares a word with that message, ignoring everyday words such as "is" and "this" (words of four or
  more characters match when one starts the other; removals are exempt); and neither the fact nor the quote holds a key, token, password or
  PIN with its value, card, health or insurance number, any other run of seven or more digits (dates and year ranges aside), email or phone
  number, date of birth ("birthday is May 4"; a bare year or a party's date aside) or street address ("1 Main St": a number, one to four
  capitalised words, then a street word; way, close, place and drive don't count alone) (the same
  validator, stricter than an error report). An unreadable reply changes nothing and the session counts as folded.
  `MainElfMemoryEditor` only adds lines — `- fact <!-- from a chat, yyyy-MM-dd -->` (a session has no title; a line written before
  streams may carry `from “Title”`), about you at the end of its section, talked about
  first — and removes only a line the keeper wrote that nobody has changed since: it records each line it writes by SHA-256 in
  `MainElfMemoryState.keeperWrittenLines` (title, date, quote), and lines the user or the Elf wrote are never its to remove. It keeps at
  most 40 of its own lines under `## What we've talked about` (the bottom-most go), puts both headings back if missing, and at the
  12,000-character cap first removes its own oldest talked-about lines (never About you, never a line without a record, never one added in
  the same call), only for additions that are then kept: an addition that still would not fit is taken back, the rotation is redone for the
  rest, and a proposal with nothing kept and no removals writes nothing. With less than 160 characters of room and none of its lines left to
  rotate the memory is full (`MainElfMemoryEditor.isFull`, `MainElfMemoryKeeper.isMemoryFull`): no model call, the session stays unfolded, a
  batch stops there, the card shows "Memory full" and "Update memory now" is disabled. The editor tells "nothing to note" from "no room"
  (`MainElfMemoryEditOutcome`): when a session's lines can't fit even after rotation, the session stays unfolded, nothing is written and memory is
  full until user.md changes (`MainElfMemoryState.hashOfUserNotesFoundFull`, its SHA-256 then); `remember` says "user.md is full" only then.
  Undo restores user.md, but a restored keeper line no longer counts as the keeper's. A failed fold waits
  (`MainElfMemoryPlanner.failureKind`): a service failure (`URLError`, HTTP 401, 403, 404, 408, 429 or 5xx, a broken stream, no
  configuration, any `ChatGPTPlanUsageError` or `ChatGPTPlanSignInError`, a user.md save that failed, `MainElfMemorySaveError`) raises the
  failures in a row and sets `serviceRetryDate` 5 minutes ahead, doubled each time up to an hour, ends the batch and counts nothing against
  the session; a cancelled fold (`CancellationError`), and one a spend limit held back (`SpendLimitReachedError`, nothing sent), counts nothing
  and ends the batch, with no wait; any other failure is the session's (`ChatFailure`: count, next attempt 30, 60, 120 or 240 minutes ahead,
  and the exchange it failed on) and the batch goes on. The background job skips a waiting session and gives one up after five failures on the
  same last exchange (a new exchange starts it again at one); "Update memory now" ignores both waits and tries given-up sessions. A fold that
  works clears the session's failure, the wait and the count. After three service failures in a row the card shows "Couldn't update" with
  "Check your model in Settings › Models." below. A full memory is checked before the wait. The keeper skips the write when `user.md`
  changed while the model answered. The prompt carries the notes without the keeper's source comments
  (`MainElfMemoryEditor.textWithoutSourceComments`; a comment the user wrote stays), while `read_file user.md`, the card and the keeper
  still see them. The profile's Memory section (`ElfMemorySection`, `UserNotesSections` → `UserNotesLine`) hides a trailing source comment and shows it
  as a tooltip on the line (`ElfMemorySection.hoverText`): with the keeper's record (found by `MainElfMemoryEditor.lineHash` of the line as written) `From
  “Title”, <abbreviated date> — you said “quote”`, else just the comment (`From “Title”, 2026-12-12`), else none (an edited line loses its
  record). The write goes through `ElfChangeLog` with `Origin.memory(conversationIdentifier:)` (listed with Undo). It waits while the user
  is talking, listening, a reply is streaming or actions run; it needs the setting (`MainElfMemorySettings`, "Build a memory from your
  chats", on by default, shown in onboarding's last step and Settings › Privacy and permissions) and that Elf's "takes notes"; "Update
  memory now" (in each Elf profile's Memory section, through `CompanionManager.memoryKeeper(forElfWithIdentifier:)`) folds every
  unfolded session (up to ten). Per-Mac state (`MainElfMemoryState`: when each session was folded, the last update, failures in a row,
  `keeperWrittenLines`, each session's failure, the service wait and the full mark; every field optional when read, so an older file
  keeps its folded dates; a cleared session's date and failure are dropped) is in the Elf's `.elfhub/memory-state.json`, never
  exported. In the user's own turn every Elf also has `remember` and `forget` (`MainElfMemoryTools.swift`, group memory, `.foreground`
  only and only with notes on, never a task): `remember` needs a remember word (`MainElfMemoryRequest`: whole words, "remember", "note",
  "keep in mind"…) in the user's current message, refuses a message over 2,000 characters, takes a quote of whole words (at least three
  words or twelve characters) found in that message alone, runs the same never-keep and 300-character checks, refuses a fact that shares no
  word with the message, and, when this turn read a page, a file, the screen or a recalled marked turn, or an earlier turn of the session
  did, keeps only a fact whose
  every word (bar articles, "and", "it", "its", prepositions and forms of be, have and do, so negations and pronouns must be the user's) is
  the user's message's word or its inflection (plus s, es, d, ed or ing: "lives" for "live", never "homeless" for "home"); it writes one
  sourced line (never recorded as the keeper's) and does nothing for a fact already in user.md; `forget` needs a forget word and `about`
  words copied from the message, removes up to 5 matching list lines (even ones the user wrote, `MainElfMemoryForgetting`) or asks which;
  both write through `ElfChangeLog` with `Origin.turn` (Undo) and the turn's effect ledger, and refuse when "takes notes" is off. This, the
  conversation summary (`ElfStreamSummarizer`, see Streams), the user's own schedules and kit repairs while "Learn kit commands as
  Elfs work" is on are the only background requests elfhub makes without being asked in the moment, and they only go to the model the
  user chose (the Elf's own, or a fallback from the user's list).
- **Watches** (`ElfScheduleWatch.swift`, run by `LiveElfScheduleFiring`): a schedule of kind `.watch` checks a text file in a granted
  folder (stored as the grant's folder and the path inside it, re-resolved against the current grants at every check, so removing a grant
  stops it) or a page whose address the user wrote, on a host they wrote (checked once when made; each check re-checks the host and reads
  through `ElfWebPageReader`, shared with `fetch_page`). The change token is the SHA-256 of the file's bytes or the page's text; the kept
  text is redacted, then cut to 20,000 characters. Baseline and pending state live in `.elfhub/schedules/<id>.watch.json`, deleted with
  the schedule. At each check the firing reads the target first; if there is a baseline (the first check, with none yet, always goes on),
  the token equals it and the last run that queued a task didn't end `.failed` or `.cancelled`, nothing is queued, posted or sent to a
  model (the run log says "checked, nothing changed"; a target that can't be read is `.checkFailed`, also with no model call). Otherwise a
  background task starts whose `scheduledRunNote` holds the old and new text, each fenced as content; the watched text never goes into
  `instruction`, which would unlock its links for fetch_page. The pending reading becomes the baseline only when that task ends `.done`
  (`ElfScheduleRunner.noteTaskFinished`, called from `onTaskFinished`); nothing is saved for a schedule that was deleted, even mid-check.
  A page read that fails because the Mac is offline (`ElfScheduleWatchProblem.offline`, `.checkFailedOffline`: the network path is
  unsatisfied when it fails, `ElfNetworkPathStatus`, or the error is a known offline URLError) doesn't spend the due time: the runner puts
  `nextDueAt` back, and the next look, at least 5 minutes later (`offlineRetryNotBefore` in the state file), tries again, up to
  `ElfScheduleRunner.mostOfflineWatchReadsInARow` (3) reads in a row, then the watch moves on as always. The count is
  `consecutiveOfflineReadCount` in the watch's state file (an optional field, so a 0.1.x file loads); any other result resets it. On the
  Scheduled card a watch has a "Watch" badge and a timing line that starts "Checks <file name or host> · "; its last run reads "Checked
  <time>, no change" (with the date when not today in the schedule's zone) or "Couldn't check <date>, <time>: <reason>". The edit sheet's
  "Notify me" (only for watches: "Only when it changes" / "After every check") sets `notifiesOnlyWhenChanged`, never the target; with
  "After every check" a no-change check posts one notification (title: the schedule's, body "Checked: no change.", route `.elfWork`, an
  identifier unique per check). A watch's first failed check in a row posts one notification (title "Couldn't check <watch>", no page
  words; `consecutiveFailedCheckCount` in the state file; later failures of the streak stay quiet, a good check resets it; an offline read
  being retried doesn't count until its retries are spent). Editing or pausing a watch clears its offline retry and failure streak.
- **Schedules and reminders** (`ElfSchedule.swift`, `ElfScheduleRunner.swift`): an Elf's schedules live in `.elfhub/schedules/`
  (`ElfScheduleStore`, never exported) and are run by `ElfScheduleRunner`, which looks at launch (after `secondsAfterLaunch`), whenever
  the Mac wakes (`NSWorkspace.didWakeNotification`) and each time the soonest one is due, never sleeping more than 60 s. A look reloads
  every Elf's schedules (only the Elf's own, each once), acts on reminders before the rest, then for each due one saves the next due
  time before firing (`ElfScheduleFiring`), so a crash never fires a time twice. A look the wake started (`lookNow(afterWake:)`) waits
  once for the network just before the first task or watch run that is about to fire (never for a reminder, never for a skip): up to 60
  s, `waitForNetwork` racing `networkWaitTimeout`, live `NWPathMonitor` via `waitForSatisfiedNetworkPath`; after the limit the run goes
  anyway as before. After downtime one late run fires for the first missed time and the later ones are logged `.skipped(.missed)`;
  within 90 s of its time a run is on time. A schedule has one run at a time (a queued, running or waiting `ElfTask` with
  `ElfTaskOrigin.schedule`, or one being fired): a repeat due meanwhile is logged `.previousRunStillGoing`. "Run now" (`runNow`) fires
  once, logs `.ranNow` and leaves `nextDueAt` alone, returning nil while a run is active. An edit bumps `revision` and re-plans from
  now; pausing, editing and deleting cancel a queued run of the schedule (a working one goes on); resuming re-plans from now, so what
  came due while paused is neither run nor logged. A one-time schedule that ran is forgotten 7 days after its time. Firing
  (`LiveElfScheduleFiring`, `ElfScheduleFiring.swift`): a reminder posts its notification and calls `CompanionManager.presentReminder`
  (earcon, pill line, spoken when idle even with spoken task reports off; no chat bubble, no language model call; the voice is the
  user's chosen speech output, so a cloud voice receives the reminder's text; with that voice at a spend limit the free system voice reads
  it, as `CompanionManager.reminderVoice` decides); a task is queued with `ElfTaskScheduler.enqueue(origin:
  .schedule)`. The task scheduler asks the runner's start gate (`scheduledTaskMayStart`) for each queued scheduled task before starting
  any: a schedule that is gone, edited (other `revision`) or paused cancels the run (never reported) and logs
  `.scheduleChangedBeforeStart` (only while the schedule file still exists; a deleted schedule logs nothing) or `.pausedBeforeStart`;
  pausing or editing also logs that when it cancels a queued run. The first saved schedule asks for notification permission (`add`);
  launch never does. The Scheduled card (`ElfScheduleViews.swift`) sits in each Elf profile's Schedules section and lists
  only that Elf's own schedules. Each row has an On switch
  (pause), Run now (enabled while paused, disabled only while a run of that schedule is going), Edit (a sheet; Save calls
  `ElfScheduleRunner.update`) and Delete (confirmed). "Open at login…" opens Settings › General. Views read the runner's published
  `schedules` and last run records. A notification that couldn't be posted (permission denied or not decided, or `add` threw:
  `ElfNotificationPostResult.notPosted`) never vanishes: a reminder's, or a watch's first failed check's, is kept in `<id>.missed.json`
  beside the schedule (`ElfScheduleUndeliveredNotice`; an older folder simply has none) and shows on its row as "Missed: <title>" with
  Dismiss, until dismissed (if the file can't be written, the notice stays in memory for the session and is logged by schedule id
  only); a once reminder holding one isn't forgotten after a week. The reminder is spoken and shown in the pill before its notification
  is posted. The card reads the permission (`getNotificationSettings` through the poster) when it appears and when elfhub becomes
  active; while it is denied it says "Notifications are off for elfhub" with an "Open System Settings" button (the Notifications pane).
  `add` logs its failure by identifier, never the reminder's words. A watch's failed-check notice says it will try again only when the
  watch repeats. An "Add…" button on the card opens `ElfScheduleAddSheet` (Kind: Reminder / Task / Watch of a web page or a file; Name;
  the words or the target; When: once at a day and time, every day, weekdays, or every week on a day). It is the model-free path (any
  language): `ElfScheduleDraft.validated()` refuses an empty name or words, a once in the past, a watched page with no http(s) site
  name (or a private address, or the web off) and a file outside a shared folder (`ElfScheduleWatchTargets.fileTarget`), and an Elf
  already at 50 schedules; the schedule belongs to the Elf whose card it is and is saved with `ElfScheduleRunner.add` (so the first one
  asks for notifications, as before). Each kind saves only the fields it shows (a watch has its own optional "What to do when it
  changes"), a key, password or card, health or insurance number in the name or words is refused (the edit sheet too), a once starts at
  the next whole hour, and the web switch is read from the Elf when Add is pressed. Its `allowedAddressHosts` are the hosts of the
  http(s) addresses typed in the fields shown (`ElfScheduleTypedAddresses`, normalised as `comparableHost` does), and a watch starts
  with no offline-retry state. The form words each watch problem for the person, not as the model's text. The `schedule` tool
  (`ScheduleTool`, `ElfScheduleTool.swift`; group `.schedules`) is for the Elf the user is talking to only: it reaches foreground turns
  (main and side) through `CompanionTurnPipeline`'s `foregroundOnlyToolsProvider`, never `outsideTools(for:)`, which workers share, so
  a background task or a scheduled run never has it. It refuses outside a `.turn` origin and unless the user's own words (the current
  message only, `context.userUtterance`) ask (`ElfScheduleRequest`). A main Elf's turn that read no outside content holds only the
  user's words, so any words do, in any language. A turn has read outside content when its `influencedBy` isn't empty: a page
  (`fetch_page`, `web_search`, the model's own search, a kit command's output, a kit's listing or failed check, an `inspect_page`
  outline: `.web`), an Elf's words or a file (`list_tasks`, `check_task`, a recalled marked turn, the status block's reports, preloaded notes,
  the file tools: `.file`; a Services quote in the message or a Shortcut's text: `.sharedText`; a file attached to the message:
  `.attachment`), the screen (`.screen`) — or when an earlier turn of the same session of the
  Elf's stream did: when a turn ends (stopped or failed too) with anything in `influencedBy`, `CompanionTurnPipeline`'s
  `onConversationReadOutsideContent` → `TextChatViewModel.markTurnReadOutsideContent` marks the turn's question and reply and the
  session in the store (`ElfStreamStore.markTurnReadOutsideContent`, with the kinds; `ChatConversation.hasReadOutsideContent` is the
  loaded window's copy), and every later turn of that session gets `ElfToolContext.chatHasReadOutsideContent`
  (`CompanionTurnPipeline.turnToolContext`, read through `currentSessionHasReadOutsideContent`, which counts a mark not yet written, a
  stream it can't name or a store it can't read as marked), since what was read stays in the history the model sees. A new session
  (30 quiet minutes, a relaunch) starts unmarked, and only clean turns carry across (Streams). Only the schedule tool and `remember` read
  that field: it never goes into
  `influencedBy`, so `start_background_task` takes a "yes" to an offer and the change log marks a write as steered only when that turn read
  something. After outside content, and always for an Elf imported from a .elf file (`wasImportedFromElfFile`: its soul and skills are
  someone else's text in each of
  its prompts), create needs an outright word (remind, reminder, schedule, daily, weekly, weekdays, everyday, nightly, a plural weekday
  like "mondays", or every/each followed by day, morning, afternoon, evening, night, week, weekday or a weekday; for a watch, watch
  wording with the address or file name too) — a time alone ("I need it for Monday") never does — and pause/resume/delete/run_now need
  the action's verb (pause, stop, hold, mute, skip; resume, restart, unpause, continue; delete, remove, cancel, drop, clear, forget,
  stop; run, test — never "on", "back", "start", "now", "try" or "off") and the schedule named, by "schedule", "reminder" or "watch" or
  by a word of its title (3+ letters, not "the", "and", …); the id is resolved first, so an unknown one gets "no schedule with that
  id". List needs nothing. A schedule may name only web addresses the user wrote in that message (`ElfScheduleAddressCheck`): every
  address `NSDataDetector` finds in its instruction (a reminder's text) and a watch's url must be http(s), with no name, password or
  backslash before its host, on a host found the same way in the message, compared as `FetchPageURLPolicy.comparableHost` gives them
  (lowercased, no final dot, one leading "www." dropped: "example.com" allows www.example.com, never docs.example.com,
  example.com.evil.net or notexample.com); an address start ("https:/", "ftp:\\") outside every accepted address — one the finder
  misread or hid, like "https://example.com@evil.net" — is refused too; email addresses are left alone; anything else is refused ("that
  names a website the user didn't mention. …"). Those hosts are stored as `allowedAddressHosts` (never the user's sentence; an older
  file's `createdFromUserWords` is ignored and dropped at its next save, and its schedule unlocks nothing), and a scheduled run's
  `ElfToolContext` (`ElfTaskScheduler`, `addressHostsTheUserGave`, read from the schedule's file when the run starts, plus the hosts the
  user typed in a follow-up to that run — "Continue…" or continue_task's own words, `addressHostsTheUserGave(forScheduledRunOf:
  hostsGivenToTheSchedule:)`) lets `fetch_page` open addresses from the instruction only on them; search results and links on pages it opened work as for any task, and no other run
  changes. The edit sheet keeps the hosts and adds those of http(s) addresses the user newly typed there (hosts in the text it opened
  with are not counted, so editing only the time unlocks nothing), so a typed address opens its site. An Elf has at most 50 schedules
  (`ElfScheduleRunner.maximumSchedulesPerElf`; "this Elf already has 50 schedules. …"). Each create, pause, resume and delete sends a
  code-written notice to the status pill (`CompanionEventBus` `.hintRequested`, `ElfScheduleChangeNotice`: "Scheduled: <title>,
  <timing>" (a one-time one's day and time; resume says "Scheduled:" too), "Paused: <title>", "Deleted: <title>", the title on one
  line, cut with "…" to 80 characters; none for run_now or a fallback restart's repeat), and the schedule made or changed last is
  marked on the Scheduled card (`scheduleIdentifierLastChangedByAnElf`, in memory, a `DS.Colors.surface2` row background) until
  that Elf's card closes. A schedule belongs to the Elf talking (stored in its folder); every Elf lists and changes only its
  own. Times are resolved in code
  (`ElfScheduleTimingArguments`: `day` today, tomorrow, a weekday or `YYYY-MM-DD`, `time` `HH:MM`, or `in_minutes`, in the Mac's
  current zone at creation) and echoed back in fixed en_US_POSIX words (`ElfScheduleDescription`). A schedule is refused, not redacted,
  when its title, text, instruction or the user's sentence holds a key, token, secret field or card, health or insurance number
  (`ElfScheduleTextCheck`, via `ErrorReportRedactor`); emails, phone numbers and web addresses pass, and Bearer/Basic counts only for a
  token-like word. `ElfTurnEffectLedger` keeps a fallback restart from making it twice.
  **A schedule's page**: a task or watch schedule's runs share one result page (`ElfHome.schedulePagePath`,
  `.elfhub/schedules/<id>.page.md`, its history `<id>.page-history/` beside it; `ElfHome.resultPagePath(for:)` gives a scheduled
  run's page as its schedule's). The scheduler sets `ElfToolContext.resultPagePath` for each run, so `update_result_page` edits that
  page in place; the run's first message says it is the schedule's page kept from earlier runs
  (`ElfTaskScheduler.resultPageNote(for:belongsToSchedule:)`). As a scheduled run starts the scheduler keeps the page's section
  fingerprints (`ElfTask.resultPageAtRunStart`, `ElfResultPageSectionFingerprint`: id and SHA-256 of the words, read marks aside),
  again after a continuation; both are kept in the task file, so a run resumed after a relaunch reports against the page as it
  began; when it finishes done (and the schedule still exists: a page deleted mid-run is gone, not emptied, and the report is the
  summary), `ElfResultPageChanges.between` works out the sections added, changed and removed
  (`ElfTask.resultPageChanges`, code only, never the model), and `ElfTaskReportText.report` says only that ("Juniper finished “Morning
  prices”. On its page: added news; changed hotel prices; removed plan."; "…: nothing on its page changed."). A run that began with an
  empty page reports its summary as before. What a run didn't carry out (an effect refused on its card, or one that may have
  happened) is kept apart in `ElfTask.notCarriedOutNote` as well as added to the summary, and said after the page's wording ("…
  On its page: changed prices. Not done, as you chose: …"). The page shows on the Scheduled card ("Page", `ElfScheduleRow`, once it has run), under
  each scheduled run's report in the stream (`ChatTaskResultPageCard`) and in the run's row in the profile's Background work.
  `ElfScheduleStore.delete` removes the
  page and its whole history; a write or Undo needs the schedule's record (`ElfHome.resultPageOwnerExists`), so a run still working
  after a delete can't write it back. A run's own task page is never made, and deleting a run leaves its schedule's page.
  **The Morning brief** (W6, `ElfMorningBrief.swift`): the main Elf's Scheduled card (its profile's Schedules) has "Morning brief…" beside Add…, which opens
  `ElfMorningBriefSheet` (When: Weekdays or Every day, Time 7:30 by default, the "Include Messages" tick off by default, shown only
  while Messages is on, as R5 defines). Add saves `ElfMorningBriefDraft.validated()` through `ElfScheduleRunner.add`: an ordinary
  `.task` schedule for the main Elf made by hand with no model call, titled "Morning brief", whose instruction is elfhub's own fixed
  text (`ElfMorningBrief.instruction`, a localizable string: write today's brief on this schedule's page from today's calendar, due
  reminders, open tasks and the connector tools that only read; read and write only the page), with no typed hosts and
  `template: .morningBrief` (`ElfScheduleTemplate`, written as a plain string). A template this build doesn't know (a newer
  elfhub's) is kept word for word as `.unrecognized` and written back unchanged; `LiveElfScheduleFiring` refuses its task or watch runs
  ("made by a newer elfhub — update to run it", recorded as skipped), the scheduler fails a queued or answered run of it with the same
  reason and `continueTask` throws `madeByANewerElfhub`, and the Scheduled card shows "Made by a newer elfhub — update to run it"
  (`ElfScheduleRowText.templateNote`). An Elf has one brief: the button opens the existing one's Edit sheet
  (`ElfMorningBrief.existingBrief`), and the draft refuses a second (`morningBriefAlreadyExists`). It is paused, run now, edited (the template and its
  tool limits stay), deleted (with its page) and counted toward the 50 like any schedule, and never exported. `LiveElfScheduleFiring`
  passes the template to the queued task (`ElfTask.scheduleTemplate`, kept so a continued run is limited the same way), and the
  scheduler's run then never uses the screen (a grant is refused) and builds its tools through `workerToolRegistry`'s
  `morningBriefRunTools`, which keeps only `ElfMorningBrief.toolsForRun`'s allow list: report_progress, ask_user, finish_task,
  update_result_page (its schedule's page), the Mac data tools in `ElfToolsThatOnlyRead` (find_messages only with the tick),
  `list_open_tasks` (`ElfMorningBrief.OpenTasksTool`: unfinished tasks of its own Elf only, never another's, but this run, background workers only, marks the
  run `.file` plus every listed task's own marks — web, connector, Mac data —; a task with Messages ticked is listed only as "a task
  that reads Messages", without its title or question, unless the brief has the tick too), connector tools whose server marks them `readOnlyHint` true (`ConnectorToolDescription.isMarkedReadOnlyByItsServer`,
  read from the listing; a listing kept before it was read needs a Refresh; each call still asks on its approval card, which parks
  the run), and web_search and fetch_page only when its schedule allows the web (a host typed into it or into a follow-up to the
  run, `addressHostsTheUserGave`) — no file or skill tools, no user folders, no changes, no sends, no kits, no inspect_page, no
  model's own search without web tools. The run fills the schedule's page and its report lists only what changed, as for any schedule. A brief whose earlier run
  still waits for the user's answer (its approval card or a question) skips the next one with "Yesterday's brief is waiting for your
  answer" (that run began the day before) or "The last brief…" on its record (`ElfScheduleSkipReason.previousRunWaitsForYourAnswer`)
  and in a notification that opens the Elf's profile at Background work, never naming what it waits on.
- **Error reports** (`ErrorReporting.swift`, `ErrorReportPanel.swift`): when a voice turn, a typed chat or a background task run fails
  (`CompanionManager`'s voice catch, `TextChatViewModel`'s typed catch, `ElfTaskScheduler.onTaskRunFailedWithError`),
  `ErrorReportPresenter.offerReport` offers to file it — only errors that look like elfhub's bug (`ErrorReportEligibility`: a request the
  API refused as malformed, an invalid response, anything unexpected; never no network, a wrong key, payment, rate limits, an unknown model,
  the provider being down, the ChatGPT plan's limits, Claude declining or the user stopping it), once per error per launch (`signature`,
  numbers ignored), one window at a time, never in the unit-test host, and not with Settings › General "Offer to report problems" off
  (`ErrorReportSettings`, on by default). It gathers the error and its type, where it happened, the model preset and name, the screen-action
  mode, elfhub's own stack frames where it was caught (`ErrorReportStackTrace`, demangled with the runtime's `swift_demangle`), the last 5
  minutes of its own unified log (`ErrorReportLogReader`, `OSLogStore`, private values stay `<private>`) and the versions, then redacts all
  of it (`ErrorReportRedactor`: every secret in elfhub's Keychain by exact value — JSON ones by each long value inside —, key and token
  shapes, Bearer values, secret-looking fields and query values, emails, `/Users/<name>`, the Mac user's names and computer name, IP
  addresses, phone numbers, the personal numbers screenshots mask, and long opaque blobs; Swift symbols and request ids stay).
  `ErrorReportView` (a key-able non-activating panel, key only while elfhub is active) shows the whole issue to read and edit; Return (in
  the title, or with nothing focused) or ⌘Return opens GitHub's new-issue page with title, `bug` label and body
  (`ErrorReportComposer.newIssueURL`; a body too long for a link is cut from the end, says so, and the full text is copied for pasting),
  only after 0.6 s; Esc or Not now closes it; Copy copies it. Filing happens only when the user presses Submit on GitHub.
- **Error wording**: what the person reads says "we" for elfhub's own failures, names the other side when the failure is theirs, and ends
  with what to do next where something can be done. A model failure passed on to an Elf as a report (a screen agent's, a kit check's reason)
  is worded by `LanguageModelFailureWordingForElfs`, from `wordingForAnElf` on `LanguageModelProviderError`, `ClaudeAPIError`,
  `ChatGPTPlanUsageError` and `ChatGPTPlanSignInError` (renewing the sign-in runs inside every plan request): the words each had before the
  person's wording changed, never "we", since a model told "we couldn't…" wouldn't know who "we" is. They leave out the next steps added for
  the person, but keep the ones they always had (the ChatGPT plan's "Try signing in again in Settings, under Models", "Please try again"). A
  task's stored failure reason, which the main Elf reads too and its card shows, does not come from that type:
  `ElfTaskScheduler.spokenFailureReason` gives a provider error its own spoken phrase ("the model's service is busy right now"), a
  `URLError` "the internet connection dropped" and an `ElfAgentLoopError` its own `localizedDescription`, takes `wordingForAnElf` only for
  `ChatGPTPlanUsageError`, and says "something went wrong while it worked" for anything else, a sign-in error included. Kit tool results and
  other tool results keep "elfhub".
- **Links and Services** (`ElfhubLinkRouter.swift`, `AskElfhubService.swift`): **`elfhub://` links** (`CFBundleURLTypes` in Info.plist;
  `CompanionAppDelegate.application(_:open:)` → `CompanionManager.openElfhubLink`, queued until `start()` like an `.elf`) only show a
  page, since any web page or app can open one: `elfhub://chat` (the chat as it is: the selected Elf's stream), `elfhub://chat/new` and
  `elfhub://chat/<chat UUID>` (still read so old links stay quiet: they only bring the window forward, since there are no separate
  chats), `elfhub://elf/<elf identifier>` (selects that Elf when switching is allowed, `selectElfForLink`, and shows the chat; refused,
  only the window comes forward), `elfhub://settings` (General) and `elfhub://settings/<page>` (`general`, `models`,
  `providers-and-keys`, `usage-and-limits`, `tools-and-capabilities`, `kits`, `controls`, `privacy-and-permissions`:
  `ElfhubLinkRouter.settingsPageSlug`, a switch over `SettingsCategory`). The scheme and names ignore case and one trailing slash is
  allowed; a query or fragment (even an empty one), a user, a port, a percent escape, an extra or empty path part, another scheme, an
  unknown page, an Elf identifier that isn't letters, digits, `-`, `_` or `.` (not first, ≤ 128) or a link over 512 characters is no
  destination, and an Elf that doesn't exist, or any link before setup is complete, only brings the main window forward
  (`ElfhubLinkRouter.opening` → `ElfhubLinkOpening`) — never an error dialog. `ElfhubLinkDestination`'s cases carry only identifiers,
  never text, so a link can't carry a message or a value. **Services › "Ask elfhub"** (`NSServices` in Info.plist: message
  `askElfhub`, text in, nothing returned; `AskElfhubServiceProvider`, set as `NSApp.servicesProvider` at launch) hands the selection to
  `CompanionManager.askElfhubAboutSelectedText`: before setup only the window comes forward; after it,
  `TextChatViewModel.placeServicesQuoteInComposer` puts it in the composer as Markdown `> ` lines (`ServicesQuote.composerText`: a
  selection is cut to 16,000 characters before it's read further (`selectionReadLimit`), line endings evened, leading and trailing
  blanks dropped, and the quoted text a composer holds, over any number of Services calls, kept to 8,000 characters, with a quoted
  last line "(cut here: a quote holds at most 8,000 characters)" when cut) and asks for the field's focus (`composerFocusRequestCount`,
  and `composerFocusIsPending` for a chat view built later), unsent, in the composer of the stream on screen (the selected Elf's), under
  anything the user had typed, and shows the chat. Whether the composer carries a quote is judged on its text
  (`composerHoldsServicesQuote`: any line Services put there this run, its words of four characters or more anywhere in the text, a
  shorter one as a whole line; `ServicesQuote.messageCarriesServicesQuote`), so a quote brought back by Undo or partly edited still
  counts. A message sent with it (`OutgoingChatMessage`, `send(_:)`) is marked: the user message is saved with `quotesOutsideText`
  (also on a fallback restart's copy; "Try again" sends it with that mark, after a relaunch too), the turn and its session are
  marked at once (`markTurnReadOutsideContent(…, kinds: [.sharedText])`, so a turn that never reaches a model still counts), a
  background task it asks for starts only as after any outside content (no code hands it off), and the pipeline's `runTurn(quotesOutsideText:)`
  gives the model the whole message but judges only the user's own words (`ServicesQuote.usersOwnWords`: every line starting with
  `>` left out) — the screen agent's consent words, the kit offer, skill saving and the tools' `userUtterance`
  (`turnToolContext(userMessageQuotesOutsideText:)`, whose `influencedBy` gets `.sharedText`), and a waiting action is never answered by
  such a message (Send shows Stop while a reply runs: `canSendDraft`). The memory keeper
  leaves the quoted lines out of messages saved with `quotesOutsideText` (`MainElfMemoryPlanner.usersOwnMessages`); the user's own
  Markdown quotes in other messages count. Addresses in the quote aren't ones the user gave, so
  fetch_page doesn't open them unless the user writes them.
- **Shortcuts** (`ElfhubAppIntents.swift`, `ElfhubShortcutActions.swift`): three App Intents in the app target — **Ask an Elf** (an
  optional Elf — "Leave empty for the Elf you have selected in elfhub." —, else the selected Elf, the main one if it is gone, and text;
  returns the answer), **Start a task** (an optional Elf and an instruction; returns that it
  started) and **Run a schedule now** (a schedule; `ElfScheduleRunner.runNow`, as the schedule runs on time) — with Elf and schedule
  pickers (`ShortcutElfEntity`, `ShortcutScheduleEntity` and their `EntityQuery`s). The intents only pass their values to
  `CompanionManager.shortcutActions`. They need no Info.plist key or entitlement (Xcode extracts `Metadata.appintents` at build time),
  so a Personal Team build is unchanged. Each run first asks `ShortcutReadiness.refusalMessage`: when elfhub hasn't finished `start()`,
  or the run comes within 10 s of the process's launch (`ElfhubLaunchTime`, noted first thing in `ElfhubEntryPoint.main`, else
  `NSRunningApplication.current.launchDate`, which can be nil from a debugger; the system gives an action no way
  to know it launched the app, so such a run is taken as the one that did), it returns "Open elfhub first, then run this Shortcut
  again."; before setup, "Finish setting up elfhub first…". Then the Elf's background work must be able to start
  (`whyBackgroundWorkCantStart`: a model that can use tools, `workerSelectionForBackgroundWork`, and no spend-limit stop — at a limit
  the Shortcut gets the turn's own chat text, `SpendLimitReachedError.errorDescription`, and nothing is sent; a reminder schedule
  calls no model and isn't checked). Ask an Elf and Start a task run as **background tasks**, never as a foreground turn (nothing is
  spoken over the user, no turn is cancelled, the stream's history isn't used): text is trimmed, refused when empty or over 8,000
  characters (never cut), refused while five Shortcut tasks are already queued or running across all Elfs
  (`maximumShortcutTasksAtOnce`; one waiting on the user's answer doesn't count), and queued with `ElfTaskScheduler.enqueue(influencedBy: [.file], instructionCameFromAShortcut: true)`,
  titled "Shortcut: " and its first line. The worker's prompt states the task as "(from a Shortcut; …)"
  (`taskInstructionForWorkerPrompt`) and its request_screen question says it's "for a task from a Shortcut"; a damaged mark in the task
  file reads as set (a missing one, from an older task, as not). The Elf's status block names a Shortcut task in «» and then
  counts as carrying outside text (`carriesElfWrittenText`), so that turn is flagged. The task's tools judge no words as the user's (`ElfTaskScheduler.usersOwnWords(of:)` is
  empty for it), so a Shortcut's text can't pass the consent check, make `remember` or `schedule` act, save a skill or unlock an
  address for fetch_page; workers already lack `remember`, `schedule` and kit saving (only a repair saves), and the screen only
  comes through `request_screen` and the user's yes with no consent words. Its run reports in that Elf's own stream (the Elf it named,
  else the selected one; the selection never changes): `TextChatViewModel.conversationIdentifierForShortcutRun` and
  `recordShortcutRunStarted` add a "… is working on" bubble and mark the session (`.sharedText`); the usual task report follows there
  (`appendTaskReport(_:for:)`, which marks the session with the task's marks and `.sharedText`), never in another Elf's stream. Ask an Elf
  polls the task (every 0.25 s, up to 20 s: Apple documents around 30 s for an
  action, `IntentCancellationReason.timeout`, and Siri may stop sooner; a cancelled Shortcut stops the wait at once) and returns its
  summary, failure, question ("Answer in elfhub.") or, past the wait, where the answer will appear. Run a schedule now refuses a paused
  schedule ("“X” is paused.") and leaves paused ones out of its picker (a Shortcut already set to one still finds it, to say so);
  Run now inside elfhub is unchanged. There is **no "Start
  dictation" action**: App Intents' `IntentSystemContext` has only `preciseTimestamp`, `currentMode`, `isVoiceOnly` and `locale`, and
  nothing tells a hand-run Shortcut from a timed or triggered automation, so the Dictation rule is unchanged.
- **Streams** (one per Elf; `SQLiteDatabase`, `ElfStreamSchema`, `ElfStreamStore`, `ElfStreamLibrary`, `ElfStreamHistoryBuilder`,
  `ElfStreamSummarizer`, `RecallConversationTool`, `ElfStreamSearch`, `StreamSearchBar`): every Elf has one continuous stream instead of
  separate chats. **Storage**: `ElfStreamLibrary` opens one `ElfStreamStore` (an actor over a small internal SQLite wrapper,
  `SQLiteDatabase`, on the macOS SDK's SQLite3, no package) per Elf at `~/Library/Application Support/elfhub/Streams/<elf id>/stream.sqlite`
  — outside the Elf's folder, so never exported and out of the Elf tools' reach — with a message's files beside it
  (`Attachments/<message id>/`, `Lessons/<reply id>/<lesson id>/`), lazily and off the main actor (opening runs an integrity check),
  each Elf's steps one at a time in the order asked (`perform`, `schedule`, `waitForQueuedSteps`). WAL journal, `user_version` for the
  layout (`ElfStreamSchema.migrate`, all or nothing; a newer elfhub's file is left untouched and refused,
  `createdByANewerVersion`, the stream kept in memory with a notice), deleted text overwritten (`secure_delete`) and the log folded
  into the file. Tables: `messages` (the order `sequence`, the role, the input source, the text, the rest of `StoredChatMessage` as a
  JSON payload, the session and `turn_read_outside_content`), `sessions` (the mark and the kinds read), `summary` (one row) and
  `messages_fts` (FTS5 external content over the text, `unicode61 remove_diacritics 2`, kept in step by triggers). A file that can't
  be opened or fails its check is copied aside once (`stream.sqlite.damaged-<date>`, with its -wal and -shm), never written over, and a
  new one started, said once in that stream (`ElfStreamNotice`). "Save chats" off, the unit-test host or a newer elfhub's file: in
  memory (`:memory:`), attachments and lessons too, until quit; switching it off carries each open stream's newest page and its mark
  into memory (`ElfStreamLibrary.carry`), so nothing more touches the disk; on again, writes go to the files from then on (what was
  said while off stays in memory). The first launch of a build with streams moves the old `Conversations/` folder (chats, their
  attachments, screenshots and lessons) to the Trash once (`LegacyChatReset.runOnce`, UserDefaults
  `legacyChatsWereResetForElfStreams`, retried at the next launch if the move failed; never in the unit-test host): chats were not
  migrated. **The view**: `ChatConversation` is the loaded window over one stream (its newest page of `ElfStreamLibrary.pageSize` = 60,
  older pages as the user scrolls up, `loadOlderPage`, a page around a revealed message; `mergeNewestPage` merges by sequence), with
  each message's place (`ElfStreamMessagePlace`) and the current session's mark; `ChatConversationStore` keeps only the settings (Save
  chats, Save screenshots, Keep drawn answers as lessons), a message's screenshot and attachment files and Show in Finder; one
  `TextChatViewModel` shows the selected Elf's stream in the main window and the compact chat window (`selectElf`, `showStream`).
  Quiet day and session dividers (`StreamDivider`), right-click Delete… on a message (asks first; takes its attachments and lesson),
  and a stream's own empty heading. **Sessions and the safety mark**: a session is a run of messages with no gap of 30 minutes
  (`ElfStreamSessionRule.quietGap`, the store's own clock at append) — a relaunch starts one too (`startNewSessionAfterRelaunch`); the
  outside-content mark belongs to the current session (see the `schedule` tool) and a new session starts unmarked; a mark whose write
  fails is kept in memory (`unpersistedSafetyMarkByStreamIdentifier`) and the stream counts as marked until that session ends or
  elfhub relaunches. **What the model
  gets** (`ElfStreamHistoryBuilder.historyTurns(records:currentSessionIdentifier:summary:taskTitles:)`, through
  `TextChatViewModel.historyTurns(forConversationWithIdentifier:taskTitles:)`): first the running summary, fenced, at most 4,000
  characters; then the newest 200 records' turns: the current session's whole, an earlier session's only when its turn read nothing
  from outside — a marked turn crosses as its question only (`replyLeftOutAfterOutsideContentText`; a question carrying a Services
  quote as the user's own words only) — and a background report as one line ("Background work finished: <title>", the title only
  when it is the user's own: a Shortcut's or one handed over after outside content is left out,
  `CompanionManager.taskTitlesForStreamHistory(among:)`, which hand-off excerpts use too; `backgroundWorkFinishedLine`), a reply's
  file-change notes kept ("(you saved files/trip.md)"), errors and unanswered questions left out; `ConversationHistoryBudget` then
  keeps the newest (each question cut to 2,000 characters and each reply, with notepad and footnotes, to 3,000, start and end kept
  around "…(shortened)…", 12,000 in all, the newest always kept); the stream itself keeps everything. **The running summary**
  (`ElfStreamSummarizer`, wired in `CompanionManager.start()` outside the unit-test host through `onReplyCompletedInStream`, after the
  reply, never during a turn): when at least 5 turns not yet summarized are out of the window (`ElfStreamFoldPlan`), a session ended
  since the last check with one out of it, or the summary went stale, one request to the Elf's own model or a fallback
  (`languageModelProviderForConversationSummary`, spend limits checked, `.other` usage, low effort) rewrites it from the current summary
  and the newly dropped turns, built the same clean way with every marked turn — current session too — as its question only (≤ 30,000
  characters a fold); the answer is cleaned (`cleanedSummary(fromModelAnswer:)`) and capped at 4,000 and saved only if the summary and
  the folded records didn't change meanwhile. Settings › Privacy and permissions › Chats "Summarize earlier conversation"
  (`SummarizeEarlierConversationSettings`, on by default; off: nothing is sent). The profile's Memory section shows it as "From earlier
  conversations", editable (`saveUserEditedSummary`: marked the user's, kept unless newer turns contradict it, a stale mark cleared) with
  Clear summary…; deleting a summarized message or clearing history marks it stale, and the next fold rebuilds it from what's left
  (Clear all empties it). It replaced the chat-title request: there are no titles. **Recall** (`recall_conversation`,
  `RecallConversationTool`, foreground turns only, offered with the `schedule` tool by `foregroundOnlyToolsProvider`): words, optional
  `from` / `to` dates (`YYYY-MM-DD`, an impossible month refused) and a limit (1…8, default 5) search only the answering Elf's stream
  (the tour's only in a tour turn, `streamToSearch`) through `ElfStreamStore.recall`; each excerpt is dated, says who spoke and whether
  that turn read something from outside, has personal numbers hidden (as page results) and is cut to 600 characters, all fenced as
  earlier conversation, never the user's words; a marked reply or report (or a marked question with a Services quote) adds
  `.earlierConversation` to the turn's `influencedBy`, judged as `.file`. It is one of `ElfToolsThatOnlyRead`. **Search**: the
  magnifier in the stream's header band or ⌘F turns the band into a field (`StreamSearchBar`, `StreamSearchModel`: debounced 250 ms,
  every Elf on the roster, newest first, at most 50 hits, each the Elf, date and a snippet with the matched words bold;
  `ElfStreamSearchQuery` makes the user's words an FTS5 expression that can't be a syntax error, prefix on the last word); choosing a
  hit selects its Elf when switching is allowed (else the field stays open and says why) and reveals the message
  (`TextChatViewModel.reveal`); Esc or clearing the field closes it. **Deleting**: a message (with its attachments and lesson), Clear
  history in the profile (all, or older than a day, a week or a month, `ElfStreamStore.clearHistory(olderThan:)`, `ElfHistoryClearing`;
  refused while a reply runs, the live session and its mark kept; a message's Delete and Clear history go through
  `ElfStreamLibrary.deleteMessage(identifier:inStreamOf:)` / `clearHistory(ofElf:olderThan:)`, which while Save chats is off also
  change what an earlier launch saved — the folder removed for all of it, else the saved file opened briefly on its own — so nothing
  comes back when it goes on again; a full clear also removes the `stream.sqlite.damaged-*` copies), Delete all chats in Settings (`ElfStreamLibrary.clearEveryStream`,
  `TextChatViewModel.clearEveryElfsHistory`: every stream emptied whatever Save chats is set to — a store open this launch cleared
  through itself (rows, search index, summary, attachment and lesson folders, damaged copies), then every folder under Streams whose stream isn't
  open on its file (an Elf off the roster, every Elf while Save chats is off, a newer elfhub's file) removed whole; its button
  disabled while a reply runs) and deleting an Elf (`CompanionManager.deleteElf`: refused, and the profile's button disabled, while a
  reply runs; its tasks cancelled and forgotten, the Elf deleted, its badges cleared, then `removeStream(ofDeletedElfWithIdentifier:)`,
  the store closed first; afterwards the library refuses to open that stream again — `streamWasRemoved`, until an Elf with that
  identifier is on the roster again, `ElfStreamLibrary.isElfOnTheRoster` — so a late reply write, summarizer or memory keeper step
  never makes its folder anew, and a late report is dropped). **Elfs as profiles**: every Elf has exactly one stream; a turn writes into the stream of the Elf that
  answers (`beginExchange`); unselected Elfs keep running and their reports land in their own stream.
  Typed and spoken turns are recorded through the same
  `TextChatViewModel` exchange API (`beginExchange` → `showStreamingReply` → `completeExchange` / `failExchange` /
  `saveInterruptedExchange`). A reply's screen work is saved as it runs (`recordScreenAgentProgress`: each step into `screenSteps`,
  still written for older builds and the bubble's text — in memory only when the chat is open, since the record's change right after
  writes both — and the whole record into `screenAgentRun` through `recordScreenAgentRun`, saved to disk each time, so Esc or quitting
  keeps it); what it did with kits arrives the same way (`ScreenAgentProgress.kitActivityChanged` → `StoredChatMessage.kitActivities`,
  one `SavedKitActivity` per command run, save or page inspected, replaced in place as it changes and saved each time; a
  `KitActivityCard` each under the reply); completing, failing or interrupting the exchange closes any sub-task still open (stopped by
  the user, else interrupted) and any kit activity still running. The record follows "Save chats" — besides step lines with typed text
  only as its length, it keeps the Elf's own wording of each sub-task (task, context, done-when), which can hold values it planned to
  type —, is decoded with `try?` so a damaged or newer one never makes a chat unreadable, is never sent to a model (memory, the summary and
  the history budget read only the text) and is left out of `.elf` exports. In chat the `ScreenAgentRunCard` replaces the flat step
  list when a reply has a record (the stop note stays); older replies keep `ReplyScreenStepsAndStopView`. Optional, off by default:
  "Save screenshots with chats" keeps the held screenshot (or the inked one) when the Elf saw it
  (`TurnResult.originalScreenshotJPEGData`, before the user's ink; `CompanionTurnPipeline.savedTurnScreenshots`) — nothing when it
  never looked, or its first look came after the screen agent changed the screen — under `Conversations/Screenshots/<conversation
  id>/<message id>.jpg`. One image is stored per question: the pointer and marks a reply drew are saved as vector data on the reply
  (`SavedScreenGuidance`, display-local AppKit points from `TurnResult.shownScreenGuidance`) and redrawn over that image with the
  overlay's own views in static mode (`animatesAppearance: false`). The one exception: when the Elf pointed on a later screenshot than
  the question's (a later look, or the one it got after the screen agent changed the screen), that image
  (`TurnResult.guidanceScreenshotJPEGData`) is saved as the reply's own (`StoredChatMessage.screenshotFileName` on the reply,
  `recordReplyScreenshot`) and its marks are drawn over it, without the user's drawing
  (`ChatConversation.markedScreenshot(forReplyWithIdentifier:)`); deleting chats or screenshots and `.elf` exports treat it like the
  question's. The user's own drawing is stored the same way (`SavedUserInk` on the question). In chat, the question gets a collapsed
  "Screenshot" row (after = the user's drawing) and a reply with marks a collapsed "Screenshot with marks" row (after = drawing +
  elfhub's marks); both have a Before / After switch (`BeforeAfterPicker`), and clicking opens `ScreenshotViewerSheet` over the chat
  with the same switch. Saving, screenshots and deletion are in Settings › Privacy and permissions. One `TextChatViewModel` (owned by
  `CompanionManager`) backs both the main window's Chat section (with a conversation list) and the compact chat window.
- **Lessons** (Show S5; `SavedLesson.swift`, `SavedLessonReplay.swift`, `SavedLessonViews.swift`, `SavedLessonIndex.swift`,
  `TextChatViewModel+Lessons.swift`): a reply that drew on the screen is kept as a lesson automatically once its voice is said through
  (voice off: once its turn completes; never a reply the user stopped or whose voice was cut off), while "Keep drawn answers as lessons" is on (Settings › Privacy and permissions, on by default,
  `ChatConversationStore.isKeepingDrawnAnswersAsLessonsEnabled`); off, only "Keep as lesson" under the reply (`KeepLessonRow`) keeps
  one, as before, and that lesson is pinned (the user chose it). `CompanionTurnPipeline` hands the chat `TurnResult.lessonScreen` (`ReplyLessonScreen.make`: the guidance
  capture's `imageData` — the masked, privacy-filtered image the model saw, never `comparisonImageData` — with the reply's pointer and
  marks on that display, display-local, each `SavedLessonMark` keeping its label, emphasis and `spokenCue`; nil when nothing was drawn
  or for models without vision), whatever "Save screenshots with chats" says. A spoken reply's `StreamingReplyPresenter` keeps a
  `ReplySpeechRecording`: every sentence it queues (held sentences left unsaid aren't), and, through
  `StreamingSpeechPlayer.enqueue(…onSentencePlayed:)`, the `PreparedSpeech` each played with — an audio voice's bytes (ElevenLabs,
  OpenAI-compatible, on-device model); Apple's voice speaks straight to the speakers, so its sentences have no audio; the recording
  finishes when the utterance ends (`startUtterance(using:onUtteranceEnded:)`), told how (`SpeechUtteranceEnding`: `.saidThrough` when
  the playback ran out, `.stopped` from `StreamingSpeechPlayer.stop()` — push-to-talk, Esc, hands-free speech, the voice switched off —
  or the next utterance starting). `CompanionManager` puts it
  on `TurnResult.replySpeechRecording`. `TextChatViewModel.completeExchange` holds both (`ReplyLessonMaterial`) in memory for the
  last `maximumRepliesHoldingLessonMaterial` (5) replies that drew; deleting the reply, clearing the history or leaving the tour lets them
  go; nothing is held after a relaunch.
  The automatic keep and the button both wait for the reply's voice to end (`ReplyLessonOffer.waitingForSpeech`;
  `ReplySpeechRecording.addFinishedHandler`); the automatic keep only for `.saidThrough` and never after `wasStoppedByUser`, while the
  button still keeps a stopped reply. Each lesson stores a title — the user's own words that led to the reply (a Services
  quote's lines left out), on one line, cut at a word to about 80 characters (`SavedLessonIndex.title`) — the app whose ordinary
  window was under the first mark or the pointer (`CompanionTurnPipeline.appNameUnderGuidanceOnScreen`; never elfhub's own or a
  privacy-blocked app), its date, and `isPinned` (a lesson saved before this decodes as pinned). Keeps run one at a time
  (`lessonKeepingQueueTail`: each waits for the one before to store its files, so two can't pass the total cap on the same space).
  Keeping (`SavedLessonKeeper.makeLesson`) runs the screenshot through the personal-number masker again (`defaultScreenshotMasker`,
  following the user's switch; only its output is stored), turns each sentence's audio compact with AVFoundation alone
  (`SavedLessonAudioCompressor`: the bytes are read and measured in memory with `AVAudioPlayer(data:)`; compressed audio such as
  ElevenLabs' MP3 is kept as made; uncompressed WAV becomes a raw AAC (ADTS) stream, `.aac`, 32 kbit/s a channel — an `.m4a`'s
  32 KB header would outweigh a sentence — through a work folder `elfhub-lesson-audio-<uuid>` in the temporary folder, only while
  "Save chats" is on; with it off the WAV is kept in memory untranscoded, so no voice audio touches the disk; leftover work folders
  are removed at launch, `removeLeftoverWorkFolders`), and times each sentence by its stored audio's played length, or by its words
  (`SavedLessonTextTiming`, 2.5 words a second, at least 1 s) when no audio was kept (voice off, Apple's voice, a sentence cut off).
  `audioFileExtension(guessedFrom:)` tells ADTS (`FF F1`/`FF F9`, layer bits 00) from an MP3 frame. Caps
  (`SavedLessonLimits`, `SavedLessonCaps`): 12 MB a lesson (over it, not kept), 200 MB and 100 lessons for all lessons on disk and in
  memory, and, while "Save chats" is off, 50 MB held in memory (`maximumInMemorySizeInBytes`; only lessons in memory free it, pinned
  ones count); a keep that would pass any drops the oldest unpinned lessons first, wherever they are in any Elf's stream
  (`SavedLessonSpace.lessonsToDrop` over `allKeptLessons()`, which reads every store's `messagesWithKeptLessons()`; one store it can't
  read and nothing is dropped and the lesson isn't kept: their files and their `keptLesson`, cleared on the stream in one step with the
  pin check, then `forgetKeptLessonInLoadedWindow`), never a pinned one; when only pinned lessons fill it the new one isn't kept.
  The keep measures the folder, chooses what goes, stores the new lesson's files and only then drops the chosen ones (one pinned or
  gone since is left); a failed measure or write drops nothing. The folder's disk work runs off the main actor
  (`LessonFolderStorage`, Sendable; `lessonStorageSizeInBytesMeasuredOffTheMainActor`, `saveLessonFilesOffTheMainActor`,
  `deleteLessonFilesOffTheMainActor`), the store's state changes on it, and keeps stay one at a time. A
  press says why it wasn't kept (`SavedLessonKeeper.KeepFailure.explanation`); an automatic keep says nothing. A reply whose marks
  had no screenshot can't be kept. A reply no longer in its stream (deleted alone, by Clear history, Delete all chats or with its Elf) is
  never kept (the press says so, `KeepFailure.chatDeleted`), so a deleted reply can't be saved back. Settings › Delete all chats
  goes through `TextChatViewModel.clearEveryElfsHistory`, which also lets go of every held lesson. The lesson is saved on the reply
  (`StoredChatMessage.keptLesson`, decoded with `try?`, never sent to a model; streams are never exported) and its files under the
  stream's `Lessons/<reply id>/<lesson id>/`
  (`screenshot.jpg`, `sentence-N.<ext>` — `SavedLessonFileNames`: a decoded lesson with another screenshot name isn't read, another
  clip name makes its sentence silent, and the store makes no path from any other name; `ChatConversationStore.saveLessonFiles`), or in
  memory while "Save chats" is off (kept in memory until quit, not written out when it's turned on again); deleting the reply, a
  history clear, Delete all chats and deleting the Elf remove them, and the replay card's Remove (asks first) removes one. Settings' "Delete saved
  screenshots" leaves lessons (its dialog says so) and its size counts only the Screenshots folder. Under a reply with a lesson,
  `KeptLessonRow` offers Replay lesson (opens the card below and plays it; Hide lesson closes it) and Pin / Unpin (in place).
  `SavedLessonReplayCard` is built
  from a `SavedLessonFiles` value loaded once through a `LessonFileReading` reader (`ChatLessonFileReader`), asked only for the
  lesson's own screenshot and clip names; everything it shows and plays comes from that value. It replays inside the reply: the
  screenshot, the marks through the overlay's own `ScreenAnnotationShapeView` (Annotation Orange — what an Elf drew; labels and notes
  drawn bigger by `markTextScale` so they show at least at `DS.Typography.nanoSize`) and `PointerAtTargetView` in static mode,
  play / pause / stop and the sentence being said. `SavedLessonReplayPlayer` keeps the clock by the stored durations (about 30 ticks
  a second, at most 0.25 s a tick after a stall; tests drive `advance(bySeconds:)`), starts each sentence's kept clip as the sentence
  starts (`LessonReplayAudioOutput`, `AVAudioPlayer(data:fileTypeHint:)` from the stored bytes with the type its extension names,
  the next clip prepared while the one before plays) and moves on only when the sentence's stored time has passed and its clip has
  finished (the player's delegate; at most 5 s more for a clip that never says so), so no sentence's end is cut off. Each play from
  the start gets a new `replayRunIdentifier`, which keys the marks' views, so the poster's whole marks aren't eased back to nothing.
  `SavedLessonReplayCoordinator.shared` keeps one replay at a time: starting or resuming one stops another, and push-to-talk
  key-down, live speech starting (`onSpeechStarted`), a sentence heard hands-free over it
  (`CompanionManager.stopReplySpeechForHandsFreeSpeech`) and the card's window hiding (occlusion) stop it; while it plays it is reply
  speech to hands-free (`isReplySpeechPlaying`, the echo threshold) and its start and end count as the Elf speaking
  (`onReplayVoiceStartedOrEnded` → `noteElfSpoke`).
  `SavedLessonReplayTimeline` feeds the stored sentences to a fresh `ScreenMarkTimeline` with every mark placed at the start (each
  sentence as a new one, `startsNewSentence`, so a sentence said twice is two; live speech is unchanged), so each mark is drawn as its
  sentence is said (Reduce Motion: whole as it starts); a mark whose words no kept sentence holds is whole from the start; before
  playing and after the end every mark shows whole. Replay sends nothing: no model, voice service or network
  (`SavedLessonTests.aWholeReplayReadsOnlyTheLessonsOwnFilesAndPlaysOnlyTheirBytes`, and a source scan as a second check). A card
  asked to play (Replay pressed, or a replay the Elf asked for) starts only once its window is visible, once per request
  (`lessonCardsWaitingToStartReplay`, cleared when a new question begins).
  Bringing lessons back (`SavedLessonIndex.swift`): before a turn, `CompanionTurnPipeline.lessonsOfferedForTurn` gives the user's own
  foreground turns (any Elf, hands-free sentences included, a model that calls tools; never a background task, scheduled or
  Shortcut run) the lessons of the answering Elf's own stream (`TextChatViewModel.lessonCatalog(forSpeakingElfIdentifier:)`, read from
  its store's `messagesWithKeptLessons()`, so a lesson outside the loaded page counts; a deleted reply's are gone). Code picks at most 3
  whose title shares a meaningful word or an
  inflection with the user's own words (`SavedLessonIndex.matchingEntries`: everyday and "show me again" words ignored; lessons on
  the app in front first, then the newest) and adds after the user's words a section (`promptSection`) listing id, title, app and
  date only, fenced as content, with when to use them — never a sentence or the screenshot; no section when none match. The
  `lesson` tool (`LessonTool`, offered whenever the turn has lessons; counted as only reading for fallback restarts) takes `mode`
  and an optional `id` (left out: this stream's newest lesson; an unknown id is a plain error). `replay` records the use
  (`LessonUseForTurn` → `TurnResult.lessonUse` → `StoredChatMessage.lessonUse`, decoded with `try?`, never sent to a model, cleared
  by `.elf` export) and hands the model no words; the chat opens that lesson's card under the reply and starts it once the reply's
  own voice is said through (`openReplayedLesson`; voice off: at once; a reply stopped, `wasStoppedByUser` or cut off leaves the
  card waiting for a press, and so does a newer question beginning first, `lessonReplayExchangeGeneration`). When its stream isn't
  showing (`LessonReplayWindowPresenting.isShowingConversation`: that stream open and the compact chat window on screen, or the main
  window on screen with its chat section showing, `MainWindowChatVisibility`, `isMainWindowShowingTheOpenChat`, recorded by
  `MainAppView.recordsWhetherItShowsTheOpenChat`), the main window comes forward on that Elf's stream, as from a link
  (`bringMainWindowForward(onConversationWithIdentifier:elfIdentifier:)` selects that Elf when another is shown and switching is
  allowed, never the tour's, then shows the chat section) — only for `replay`, never a kept lesson or `build_on`, and never when the turn had read
  outside content before the call (`LessonUseForTurn.followedOutsideContent` → `TurnResult.lessonUseFollowedOutsideContent`: the
  card then waits for a press). A start request never shown is dropped when the next question begins. Hands-free loses nothing to the tool: replay
  sends nothing and build_on's words are fenced and mark the turn. `build_on` returns the lesson's sentences and mark labels fenced as the Elf's own
  earlier explanation, never the user's words (consent and the tools judge only the user's message; the turn is marked `.file`, so
  `remember` keeps only the user's own words and Always allow doesn't apply), and tells it to look at today's screen; "Play the
  original" (`PlayTheOriginalLessonRow`) then opens the original's card under the reply (`ReplyLessonCard.linkedLesson`, without
  Remove).
- **Attachments (files in the chat)**: the composer takes images and documents — dropped on its box (`ChatAttachmentDropReader`; the
  box's edge turns blue while a file is over it; a drop's files and images are gathered first and added in one call, in the order
  dropped, so the notice names every one left out), pasted with Command + V while it has the keyboard (`ChatComposerPasteWatcher`: a
  copied file or an image with no text on the clipboard; text always pastes as text) or picked with its paperclip
  (`ChatComposerAttachButton`, an `NSOpenPanel`). `ChatAttachmentKind` decides what's taken by extension and the system's type: images
  (anything ImageIO decodes), PDF, Word (.docx, .doc), RTF, CSV, Markdown and other text. Limits (`ChatAttachmentLimits`): 5 files a
  message, images up to 20 MB and 100 megapixels, documents up to 25 MB, 60,000 characters of document text a message; what's left
  out is said under the composer, a sentence per file (`ChatAttachmentIntake.noticeText`). Files are read off the main thread and
  safely (`ChatAttachmentFileReading`): a symlink is followed and held to its target's limit, only an ordinary file is opened
  (never a pipe, device or socket; checked again once open), never more than one byte past the limit is read, and a cloud file not
  yet on this Mac (iCloud, or a File Provider "dataless" file) is refused rather than downloaded. An image's pixel size is read
  from its header and one over 100 megapixels refused before anything decodes it (`ChatAttachmentImageSafety`, also checked before
  sizing and thumbnails); a Word file's zip central directory is read by hand (`ZipArchiveInspector`) and one that would unpack past
  100 MB, packs over 1,000 to 1, has over 5,000 entries, zip64 sizes or a broken directory is refused at intake and by the reader.
  Pending files (`PendingChatAttachment`, with a thumbnail made once at intake) are held in memory, shown as removable chips
  (`ChatComposerAttachmentStrip`); they belong to the stream they were added in — switching to another Elf leaves them waiting there
  (memory only, `pendingAttachmentsWaitingByStreamIdentifier`) and brings that stream's own back. On send, each becomes a `ChatAttachment` on the question
  (`StoredChatMessage.attachments`: id, display name — the last path component on one line, never a path —, kind, size, stored file
  name `<id>.<ext>`, delivery note) and its bytes go to `ChatAttachmentStore` (owned by `ChatConversationStore`, the only code that
  touches a stream's `Attachments/<message id>/`, `ChatAttachmentOwner(streamIdentifier:messageIdentifier:)`): written there while
  "Save chats" is on, else kept in memory until quit (with the original file's URL, memory only, for its preview; not written out
  when saving is turned on again); deleting the message, a history clear, Delete all chats or deleting the Elf deletes them; streams
  are never exported. A message can be only files.
  **Into the turn** (`CompanionTurnPipeline.runTurn(attachments:)`, typed chat only): the turn and its session are marked
  (kind `.attachment`) at once and the turn's tool context gets `influencedBy: [.attachment]` (`turnToolContext(turnCarriesAttachments:)`), so memory, schedules
  and `start_background_task` treat the turn as one that read a file, and a task it hands out carries the mark (the hand-off adds the turn's
  `influencedBy`); no Elf report counts as the turn's only outside content (`taskWhoseReportIsTheOnlyOutsideContent` is nil); the user's words stay `userText` alone (consent, memory quotes, kit offers).
  Documents are read once per turn off the main thread (`ChatAttachmentTurnPreparation.documentReadings` →
  `AttachedDocumentTextReader`: PDFKit page by page, `NSAttributedString` for RTF and Word paragraph by paragraph, text, Markdown and CSV
  line by line or row by row, UTF-8 then UTF-16 then Western encodings; a locked or damaged file is unreadable, one with no text — a
  scan — says so). Each attempt (a fallback may see differently) builds `ChatAttachmentTurnContent`: images sized to that model's
  `ModelVisionProfile`, never enlarged, upright, transparent parts on white, JPEG, then masked by `ScreenshotSensitiveContentMasker`
  while "Hide personal numbers in screenshots and files" is on, sent before any screenshot (which stays the newest image coordinates
  refer to) and labelled as the user's file, not their screen (and, when numbers were blacked out, that black boxes hide them); a model that can't see gets none, and both its prompt (tell the user) and the chip ("Not sent:
  this model can't see images") say so. Documents are fenced with `UntrustedContentFence` after the user's words
  (`AttachedDocumentBudget.fencedDocument`, personal numbers hidden the same way), sharing the 60,000-character budget in order: one
  that doesn't fit is sent as far as it fits (whole pages, or as much of the first as fits), its chip says "Stopped at page 8 of 20"
  (row, line or paragraph for other kinds) and a note after the fences tells the Elf to say where it stopped; one with no room left
  is named as not sent. Each attempt hands its delivery notes over as soon as they're decided, before the request goes
  (`runTurn(onAttachmentDeliveryNotesDecided:)` → `TextChatViewModel.recordAttachmentDeliveryNotes`), so a turn that then fails or
  is stopped still shows them; a later attempt's replace an earlier one's (`ChatConversation.setAttachmentDeliveryNotes`). The model's
  history keeps the files' names, never their content (`ChatAttachment.historyText`), so a later turn knows something was attached.
  A file's name reaches the model only cleaned (`ChatAttachment.nameForModel`: no quote marks, control, format or bidi characters,
  one line, at most 80 characters keeping its extension) and introduced as a file name, not the user's words — in the message, the
  image label and the history;
  only the turn they came with carries them. A restart on a fallback model sends the same files again; "Try again" sends the
  question with them straight from the chat, leaving the composer as it is, and when one is no longer kept (a stream not saved, after a
  relaunch) sends nothing, names it under the composer and puts the question there only when the composer is empty. **In chat**: a question's files show as chips under it (`ChatMessageAttachmentList`, `ChatAttachmentChip`: its thumbnail made off the main thread once and cached by chat, whether its
  file is there asked of the disk once; a
  thumbnail or the kind's symbol, the name, the size or the delivery note); a click opens a preview in a sheet over the chat
  (`ChatAttachmentPreviewSheet`, the file's own name as its title): Quick Look's own (`QLPreviewView`) for images, PDF, CSV and RTF,
  and plain text for text (HTML included), Markdown and Word (`ChatAttachmentPreviewStyle`, `ChatAttachmentPlainTextPreview`), since
  Quick Look renders those through WebKit and a page could fetch a picture from the web (Network rule); an unsaved pasted image shows
  from memory — nothing is written to preview it —, and the chip's menu reveals the kept copy in Finder. Spoken turns don't carry the composer's files
  (they stay in the composer). While a reply runs, a message's words still go to this stream's running screen agent, answer a waiting
  action or a card as before, and the files stay in the composer; the screen agent card's Resume sends only "continue", leaving the
  composer's words and files as they are.
- **Screen Capture**: ScreenCaptureKit (macOS 14.2+). Before a screenshot leaves the Mac, privacy-blocklisted apps and a browser showing a
  private website are left out (`PrivateWebsiteList`) and personal numbers are blacked out (`ScreenshotSensitiveContentMasker`). While
  the private-website guard is on, screenshots and screen-agent zooms also omit browsers whose pages Accessibility couldn't check.
  A window with unreadable metadata or parts left unvisited by the scan limits leaves its browser unchecked.
  The screenshot on a display with an unchecked browser window says why it was left out. Without Accessibility, every browser in
  the guard is unchecked. The screen-agent controls list uses the same exclusion for the browser it would read. Only the
  display under the mouse cursor is captured (`indexOfScreenFrame(containingCursorLocation:in:)` — edges and gaps fall to the nearest
  screen), so the model sees one image and is never asked for a screen number; the overlay still works on every monitor
- **Drawing while talking**: while push-to-talk is held, `UserScreenInkRecorder` installs an active mouse tap (only between key-down and
  key-up) that swallows press/drag/up and records `UserInkStroke`s; the overlay draws them live as a solid blue trailing line (Igloo Blue
  500, so the user's ink is never the Elf's orange) (`UserInkStrokesView`, `.userInkChanged` / `.userInkFinished` events). On send,
  `CompanionTurnPipeline` burns the strokes into the screenshot the model receives (`UserInkScreenshotRenderer`); chat history saves the
  original image plus the strokes as data (`SavedUserInk` on the question, `TurnResult.originalScreenshotJPEGData` / `shownUserInk`) and
  appends a note to the user's message from `UserInkDescriber` (circled area / line / clicked spot, in the model's coordinate convention).
  Safety net: a mouse event without the shortcut's modifiers (`BuddyPushToTalkShortcut.areShortcutModifiersHeld`) ends drawing and passes
  through.
- **Notepad**: the model can write an explanation (steps, commands, code) into a floating window with silent text tags — `[NOTEPAD:title]`
  then `[NOTEPAD_LINE:markdown]`, strictly alternating with speech (text, line, text, line; each line appears when the sentence before it
  ends). Every model uses tags for this, even tool-calling ones, because tool calls only arrive after the stream and lines must appear while
  elfhub talks. `SpokenSentenceSegmenter` attaches each notepad item to the sentence after it
  (`SpokenSentenceSegment.notepadItemsToShowFirst`) and never joins short sentences across a notepad line;
  `StreamingSpeechPlayer.enqueue(sentence:onSentenceStarted:)` runs it as that sentence starts (empty sentences only run the action;
  stopping runs the pending ones so written lines never go missing); with the voice off `StreamingReplyPresenter` shows lines as they
  arrive. `NotepadItemRevealer` emits `.notepadOpened` / `.notepadLineWritten`, applying the same rules as
  `NotepadTagParser.notepad(fromResponseText:)` (title only before the first line, at most 40 lines). `NotepadPanelManager` shows a
  non-activating, key-able `NSPanel` at the top right of the cursor's screen that stays until its X is clicked (turns, Esc and overlay
  timers don't touch it; a new notepad replaces it), with selectable text and a copy button (plain text; "Copy as Markdown" in its menu);
  its header is a drag handle (a SwiftUI `DragGesture` that moves the panel by the mouse's screen location, `NotepadWindowDragStart`; the
  hosting view accepts the first click, since the panel never activates elfhub), and `NotepadPanelModel` paces lines that arrive together so
  they still appear one at a time. The window is exactly the card and macOS draws its shadow (`hasShadow = true`, `invalidateShadow()`
  after each resize). A shadow drawn by SwiftUI would need a margin of faint pixels inside the window, and the window server gives a
  click on any pixel that isn't fully clear to the window: clicks beside the card would land on the notepad, or drag it, instead of
  reaching the app underneath. Where the window opens (top right, `screenEdgeInset` in) and how it grows (its top edge stays) are worked
  out in `NotepadWindowPlacement`; nothing about the notepad's place is saved or restored. In the notepad's own text style
  (`NotepadContentView.TextStyle.drawsNumbersInCircles`; the saved copy in chat too) a numbered step shows its number in a 20 pt circle
  outlined 1 pt in border strong (10 pt semibold, tertiary text, no fill and no tick: the notepad has no done step); a chat reply
  (`.chatReply`) keeps "1." as text.
  The pipeline strips notepad tags before guidance decoding, returns `TurnResult.shownNotepad`, and appends
  the notepad to the model's history (the window is never in screenshots); chat saves it on the reply (`StoredChatMessage.notepad`, also
  from interrupted replies) and shows it whole as `SavedNotepadCard`.
- **Reply cards** (W1 of Watch): an Elf's reply in the chat can carry cards — a plan with ticked steps, a checklist, a table, a
  bar or line chart, the files it made, a question with options, its sources, a picture from its folder (S4, `elfhub-image`). Each is a fenced block named for its kind
  (```` ```elfhub-table ````, `ReplyCardKind.fenceName`) holding one JSON object (JSON5 slips such as trailing commas accepted).
  The syntax was chosen for streaming and for models of every size: JSON can't contain a raw line starting with ```, so the
  closing fence always ends the card; nothing between the fences is shown as a card until the fence closes and the whole
  object parses, so a half-streamed card never draws as a half card; and every model already writes JSON for its tools.
  `ReplyCardParser.identifiedSegments(fromReplyMarkdown:)` splits a reply into markdown runs and cards, each named by the line
  it starts on and its kind (`IdentifiedReplyMarkdownSegment`, stable while the reply streams; the chat's `ForEach` keys on
  it). `TextChatViewModel` parses each reply once per version of its text (`ReplyCardSegmentsCache`, by message id and text
  hash), never on a redraw; history saves only the raw markdown and cards draw again from it. Fences are read as the chat draws
  them (any ``` line opens or closes a block), so a card fence inside ordinary code stays code, and an `elfhub-` name no card
  has is ordinary code. A card that is malformed, the wrong shape, unclosed (mid-stream), nested past 32 levels (checked by a
  scan before the JSON parser, strings and comments skipped) or over a limit shows its JSON whole as plain code, never an empty
  box; an empty card shows nothing. Limits (`ReplyCardLimits`; over one nothing is cut, the card shows as text): 40,000
  characters of JSON, a table 12 columns and 200 rows, a chart 4 series and 120 labels with one finite number per label (held
  within ±1e15) and no two labels reading the same, a plan or checklist 50 items, 30 files, 20 sources, 8 options.
  **What a card keeps**: cells, column headings and chart labels keep their JSON type (`ReplyCardScalar`: text, number,
  yes/no, empty for null), plan steps and checklist items keep the Elf's own optional `id` (text, or a whole number kept as
  text; a repeated id refuses the card), and status words normalize to done/doing/todo. The card types are `Codable`
  (`ReplyCard` as `{"kind", "card"}`), and `ReplyCardWriter.fencedMarkdown(for:)` writes a card back as its fenced block (one
  line of JSON, keys sorted) that parses to the same card, so result pages (W2) and cards on screen (S4) can store a card,
  change it and write it into Markdown again (tested: parse → write → parse is equal, and the writing is stable).
  Views (`ReplyCardViews.swift`): a quiet frame like the saved notepad's; done ticks in success green, the step under way in
  Igloo Blue ("working"), the rest tertiary; a horizontally scrolling `Grid` table; Swift Charts for charts — never blue (blue
  keeps its five meanings) and never orange: one series in a neutral slate ink (`DS.Colors.replyChartSingleSeries`), two or
  more in `DS.Colors.replyChartSeries1…4` (teal, violet, pink, ochre; validated with the dataviz palette checks in both
  appearances) with a legend; Copy in each card's menu gives `ReplyCard.plainText` (a table tab-separated, a cell holding a
  tab, line break or quote quoted as spreadsheets read it). Only the Elf's words (`ReplyCardText`) are selectable, never a
  button's label, so a click on Open or Show in Finder stays a click. Everything the Elf wrote inside a card is plain text
  (`Text(verbatim:)`): no markdown, HTML, links or images, and nothing is fetched — a source card shows its title as a title
  and, apart from it, the host whole, lowercased and in ASCII (punycode, so "аpple.com" with a Cyrillic а shows as
  `xn--pple-43d.com`), cutting only the path; "Open" opens exactly that address in the user's browser, only on click, only for
  http(s) with a host and no user or password (`ReplyCardSourceLink`, checked again at the click), with no favicon or preview.
  A files card asks `ReplyCardFileLocator` (built from the speaking Elf and the attachments of the session the card's reply is in,
  `ChatAttachmentStore.replyCardAttachments(of:inStream:)` over `messagesInSession`), which asks `ElfHome.replyCardFile(forCardPath:)` — only `ElfHome` looks at
  the disk: the file must be in the Elf's folder by the Elf file tools' rules (no absolute paths, `~`, `..`, link out or
  `.elfhub/` / `elf.json` / `access.json`), and there now. An attachment is named only `attachment:<name>`, by the name the model
  read (`modelFacingName`), matched exactly and only when one file among the questions of the reply's own session has it (a name two of its files
  share, even one no longer kept, shows as text, as does a missing one); it resolves to the stored copy or, while chats aren't
  saved, from memory (a picture's bytes, or for a files row the user's own original; a pasted picture has no file to open) and is
  judged like any card file (`ElfHome.replyCardFile(ofChatAttachment:)`). No folder path is ever taken, and a path without the
  prefix never reaches an attachment, nor the prefix the Elf's folder. The row asks when it appears (not on every redraw) and again inside each click, so a file moved or swapped for a
  link leading out since is refused; clicking opens documents, images, PDFs and media and only shows in Finder anything that
  could run or open elsewhere (apps, packages, scripts, executables, links, HTML, SVG, folders; an .html page in the Elf's own
  folder opens in elfhub's sandbox instead, "Pages made by Elfs" below); any other path is plain text.
  The question card is display only in chat ("Answer by replying in the chat."); on a result page it is the task's parked
  question (below). The
  prompt tells the Elf about cards (`CompanionPromptBuilder.replyCardInstructions`, examples that parse) on every turn, spoken
  or typed, so the system prompt (and its cache) is the same either way. The voice never reads a card's JSON: the sentence
  splitter marks whether each piece starts a line (`SpokenSentenceSegment.startsAtLineStart`), `SpeakableMarkdownFilter`
  treats ``` as a fence only there, and inside a card closes only on a line that is exactly ```, so a ``` in a cell can't end
  the card early; the card is said, where its fence closes (nothing at the opening fence), as its short mention naming where it is
  shown (`ReplyCardKind.spokenMention(shownIn:)`, `ReplyCardPlace`: in the chat, on the page, on screen; a
  `ReplyCardPlaceDecision` may decide it per card). The chat-title request gets
  the same mentions in place of cards (`ReplyCardParser.textWithCardsAsMentions`). Cards are shared by chat replies, a task's
  result page (W2) and cards on screen (S4).
  **Picture card** (`ReplyCardImage`: `path`, optional `title` and `note`): only a raster file (png, jpeg, gif, heic, tiff, webp,
  bmp; never SVG or PDF) of at most 25 MB that `ReplyCardFileLocator.reachableImage(forCardPath:)` finds by the files card's rules
  (the speaking Elf's folder, or `attachment:<name>` among the chat's attachments, a kept-in-memory picture checked by the same size and
  decoder rules) and `ElfHome.replyCardImage(of:)`
  reads — only `ElfHome` touches the folder. It opens the file once (`O_NOFOLLOW`, `O_NONBLOCK`: no link at the last step, no
  waiting on a pipe), judges it by `fstat` on that descriptor (a plain file, 1 byte to 25 MB) and reads through it, so nothing
  can be swapped in between check and read, and keeps it only when `ReplyCardPictureDecoder` finds, from the header alone, an
  allowed raster type (`CGImageSourceGetType`: PNG, JPEG, HEIC/HEIF, GIF, TIFF, WebP, BMP; never PDF or anything else ImageIO
  reads) of at most 100 MP (`maximumPixelCount`); the `ReplyCardImageFileVersion` (path, modification date, size) comes from
  the same `fstat`. A web address is just a path that doesn't exist there, so nothing is ever fetched for a card. The view
  reads the file when it appears, off the main thread (the load is cancelled when the view goes away), and draws an ImageIO
  thumbnail of at most 1200 px decoded straight to that size (`kCGImageSourceShouldCache` off; kept per file version in an
  `NSCache`, so a card drawn again isn't decoded again) in a box 240 pt tall; under it where it came from ("From this Elf's
  folder", "From this chat's attachments", elfhub's own words, never cut) and the file's real path in its folder
  (`ElfHome.replyCardDisplayPath(of:insideFolder:)`, from the resolved path, cut in the middle if it must be; an attachment's
  name as the model read it), never what the Elf wrote. A path that can't be shown stays as text. The picture stays on the Mac: it is only drawn, never sent anywhere.
- **Cards on screen** (S4 of Show): in a spoken turn (push-to-talk or hands-free) the reply's checklist, table, chart and picture cards
  (`ReplyCardKind.isShownOnScreen`) also open on the user's screen; a typed turn's cards stay in the chat, where the user is
  looking. The voice turn's `StreamingReplyPresenter` is made with `replyCardPlace: .screen` and a `ReplyCardFileLocator` for the
  speaking Elf and the voice exchange's chat's attachments (and `screenCardsCanOpen`, false with no screen to put a card on, and the turn's `replyIdentifier`). Nothing is
  said at a card's opening fence: where it closes, its `SpeakableMarkdownFilter` asks the presenter
  (`ReplyCardPlaceDecision`, by the card's kind and its place among the reply's card blocks), which decides once per card, by
  the chat's own parser on the text the voice reads (`ReplyCardParser.closedCardBlocks`): "(the table is on screen)" only for
  an on-screen kind (`ReplyCardPlace.place(forCardOfKind:)`) that parses within the limits, while the reply isn't stopped and
  there is a screen; otherwise "(the table is in the chat)" — a malformed or over-limit card shows as text there, and the plan,
  files, question and sources stay there. Captions follow the same decision. With the voice on, the card is attached to that
  same sentence (`StreamingSpeechPlayer.enqueue(sentence:onSentencePlayed:)`, which also keeps the sentence's audio for a
  lesson and runs after the sentence's notepad lines show): `ReplyCardScreenRevealer` emits
  `.replyCardShownOnScreen(ScreenReplyCard)` right before the sentence plays and never when speech is stopped first (push-to-talk,
  the Dictate key, a typed message, the voice switched off, Esc) or no utterance is left — unlike notepad lines, which still show
  when speech is cut. With the voice off or speech held for screen work, the card opens at once. `abandon()` (Esc, an
  interruption, a fallback model starting over) stops the revealer, so no card appears after a stop; such cards stay in the chat.
  `ScreenCardsController` (driven only by events, like the overlay) opens a card on `.replyCardShownOnScreen`, once per card of a
  reply (`ScreenReplyCardOfReply`: reply and place in it, so a fallback model starting the reply over never reopens one, even one
  the user closed), and on Esc (`.allGuidanceDismissed`, or `.screenCardsDismissedOnEscape` when cards were all Esc had to stop)
  closes every card but a checklist the user is working through (`OpenCard.isChecklistTheUserIsWorkingThrough`: an item ticked on
  screen that wasn't when it came), which stays until its X. While the screen agent runs (`.computerUseRunStarted` /
  `.computerUseRunFinished`, from `ScreenActionCoordinator.beginComputerUseRun` / `finishComputerUseRun`) every card's window is
  ordered out (`areCardsHiddenForScreenWork`; the stack, places and ticks kept, a card shown meanwhile waits with them) and comes
  back where it was after, so no step lands on a card. Nothing else closes or moves one — not a new turn, the turn ending, speech
  or the overlay's timers. `ScreenCardStack` (pure) keeps the open cards oldest first with their frames: at most 3
  (`maximumOpenCards`); a fourth closes the oldest at once (and may open in its place). A card opens on the display under the mouse
  (`ScreenCardPlacement.initialWindowFrame`: along the right edge from the top, below the notepad and the cards staying open,
  then the next column left, else cascaded from the top right; always inside the visible frame) at a size estimated from what it
  holds, then takes its content's height from its top edge (at most 70% of its screen; its content scrolls past that). It never
  moves by itself: only a header drag, or the system (a display going away; recorded from `NSWindow.didMoveNotification`), moves
  it, and it stays there until closed. `ScreenCardPanelManager` makes each card a notepad-style `NotepadPanel`
  (`makeCardPanel(contentRect:)`) in a `FirstClickHostingView`: borderless, non-activating, key only when a click needs it
  (`becomesKeyOnlyIfNeeded`: selecting text; a tick, the close button or Copy leave the keyboard with the user's app), floating,
  on every Space and over full-screen apps
  (`.canJoinAllSpaces, .fullScreenAuxiliary`, like the notepad), exactly the card with the system's shadow (so clicks beside it
  reach the app underneath), moved only by its header (`isMovableByWindowBackground` off, so a drag in a table or across text
  never moves it), `animationBehavior = .none` and no SwiftUI animation, so a card appears, ticks and goes in place, Reduce Motion
  or not. `FloatingScreenCardView`: a header (close with a pointer cursor and hover, the kind's symbol, the card's title or kind
  name as plain text, Copy of `ReplyCard.plainText`) over `ReplyCardContentView` on `surface1` with a hairline and dialog
  corners, no orange. A checklist's boxes are buttons there (`ReplyCardTickBox`, pointer cursor, hover): ticks change only the
  card on screen (`ScreenCardStack.toggleChecklistItem`, `ReplyCardChecklist.togglingItem(atIndex:)`), never the saved reply,
  and no model is called; Copy carries them. Writing ticks back into the chat message (`ReplyCardWriter`) is left for later: the
  presenter doesn't know the message. Card windows, like every elfhub window, are left out of screenshots. While a card Esc
  would close is open the listen-only Esc tap runs (`shouldListenForEscape(hasScreenCards:)`, from
  `ScreenCardStack.hasCardsEscapeCloses`); when cards are the only reason, `CompanionManager.escapeResponse` answers
  `.closeScreenCardsOnly` and Esc emits `.screenCardsDismissedOnEscape` instead of `stopEverythingOnEscape`;
  `CompanionManager.stop()` closes them all.
- **Result pages** (W2 of Watch): each task session keeps one page (`ElfResultPage`, `ElfResultPage.swift`), a Markdown file in
  the task's own data beside its record (`ElfHome.resultPagePath(taskIdentifier:)` = `.elfhub/tasks/<id>.page.md`, read and
  deleted through `ElfHome`), made of sections. Each section starts with a marker line
  (`<!-- elfhub-section: findings read: file, web -->`: its id, then the outside content the session had read when it last
  wrote it) and holds Markdown with reply cards. A worker changes its page only with `update_result_page`
  (`UpdateResultPageTool`, background workers only, not kit repairs: `workerToolRegistry(offersResultPage:)`): add (at the
  end), replace or remove a section by id, or tick one plan step (done, doing, todo) or checklist item by its id. A tick reads
  the section's closed card blocks as the chat draws them (`ElfResultPageEditor.cardBlocks`: a card fence in ordinary code is
  code), changes the one item and writes that card back with `ReplyCardWriter`, so every other line stays byte for byte; an
  unknown id, or one in two cards, is refused with the ids there are. The tool takes no task id or path: it writes the running
  session's page (`ElfChangeLogEntry.Origin.task`), so two sessions of one Elf each keep their own, and a file both write is
  still guarded by read before replace. `ElfResultPageWriter` reads the page as it is on disk, applies the edit
  (`ElfResultPageEditor`, pure), keeps the version it replaces in the page's own history and saves the page, so an edit
  builds on an Undo made a moment before. The history (`ElfResultPageHistory`) is a folder beside the page
  (`ElfHome.resultPageHistoryPath`, `<id>.page-history/`, one file per version, empty text for "no page yet"): the
  last 20 versions, at most 2 MB, oldest dropped first; an edit that leaves the page as it was keeps no version. It is never in `ElfChangeLog` (so a page ticked a hundred times
  leaves the Elf's 500 kept changes and the hub's Changes list alone, and the run's journal and chat notes name no file
  change). The page view's "Undo last change" (`ElfResultPageViewModel.undoLastChange`, ghost small, shown while the
  history has a version) puts back the version before; that is the only other way a page changes. A write or an Undo
  needs the page's owner still there (`ElfHome.resultPageOwnerExists`: the task's record beside the page), so a late
  edit from a deleted task's session is refused (`ElfResultPageEditError.pageOwnerGone`) and no orphan page comes back.
  Refused (nothing cut, the worker told why): a section id that isn't lowercase letters, digits, - and _ (≤ 40) or
  starts with the view's reserved `untitled-`, empty Markdown, a line that reads as a section marker, a question card
  (asking is `ask_user`), more than 30 sections, a section over 40,000 characters (a tick the card writer makes longer
  too), a page over 256 KB (`ElfResultPageLimits`), and a checklist item ticked `doing` (done or todo only). A marker's
  read marks are `[a-z0-9_, -]`; one this build doesn't know counts as a file. A card that doesn't parse is kept as
  written and the worker is told it shows as text. Each run's first message ends with the page's section ids and their
  plan and checklist item ids (`ElfTaskScheduler.resultPageNote`: "plan (items: find, compare)"), so a continued
  session updates rather than starts over. The page and its whole history go with its task (`ElfTaskStore.delete`:
  forgotten after 30 days, Delete… in the profile's Background work, an Elf deleted) and are never exported (`.elfhub/`).
  **Shown live**: the writer posts `ElfResultPageWriter.didChangePageNotification` (the Elf's folder and the page's
  path) after each edit and Undo; `ElfResultPageViewModel` reads its page again only for its own path and parses each
  section once per change, giving each section an id no other has (an unnamed one `untitled-<n>`, a repeated name from a
  hand-edited file a numbered one). `ElfResultPageView` draws the sections with `ReplyMarkdownWithCardsView`
  (`cardPlace: .resultPage`), in place, nothing fading in, and a quiet "Written from what the Elf read." line when any section
  is marked: what is on a page is the worker's text, never the user's words, and it is never put into a stream's text or history.
  The reply that handed the work off keeps the task ids (`StoredChatMessage.startedTaskIdentifiers`), recorded as each
  hand-off happens (`ElfTurnEffectLedger.onTaskHandedOff` → the pipeline's `onTaskHandedOff` →
  `TextChatViewModel.recordStartedTask`, typed and spoken; a joined queued task too), so a reply stopped with Esc or one
  that failed still shows it; also from `TurnResult.startedTaskIdentifiers`; never
  exported. It shows `ChatTaskResultPageCard` under it: the task's title and state, a "Working on it in the background" line
  (queued or working) with Stop (any unfinished session, `ElfTaskScheduler.cancel`), its parked question, its page. The task's row in the profile's
  Background work has a "Page" disclosure (`ElfTaskRow`, read only when opened). A parked question
  (`parkForAnswer`) shows as a question card (`ElfResultPageQuestion.card(for:)`, when the row would offer Answer) with the row's
  field and Answer button (`ElfResultPageQuestionView`): only what the user types there answers it, and the task goes
  back in the queue as from the row.
- **Pages made by Elfs** (W5 of Watch): an Elf saves an `.html` or `.htm` file in its folder with its own file tools (as any file,
  through `ElfChangeLog`); the prompt's card rules tell it the page runs offline, so styles, scripts and data go in the file and
  only images in its own folder load. A reply offers "Open page" three ways, each judged by `ElfHome.elfPage(forPath:)` when it
  appears and again at the click: a files card row (`ReplyCardFileLocator.elfPage(forCardPath:)`, the speaking Elf's folder only,
  never the chat's attachments; the name opens the page too), the "saved files/x.html" row under a reply
  (`TextChatViewModel.elfPage(savedBy:)`, reading the change log only when the note names a page; never an undone change or a
  granted folder's file), and a Markdown link in the reply that is a bare path (`[the timer](files/timer.html)`,
  `ElfPageLink`: no scheme and no host, through `NotepadContentView`'s link action and the `elfPageLinkOpener` environment value
  `ReplyMarkdownWithCardsView` sets; any other link keeps the old rule, only http(s) and mailto). `ElfHome.elfPage(forPath:)`
  takes the Elf file tools' read rules (no absolute path, `~`, `..`, link leading out, `.elfhub/` / `elf.json` / `access.json`),
  judges the extension on the file the path really lands on, and picks what the page may load (`ElfPageLocation.servesWholeFolder`):
  the files in its own folder, or only itself when it sits at the top of the Elf's folder (so it never reads soul.md or user.md).
  The page opens in its own window (`ElfPageWindowPresenter`, one per page, brought to the front when opened again) inside
  `ElfPageSandboxView`, a `WKWebView` (`ElfPageWebView`) made by `ElfPageSandbox`. WebKit gets no file URL and no read access to the
  disk: the page is served by elfhub on a private scheme, `elfhub-page://<token>/<path in the page's folder>`, the token random
  for each web view (`ElfPageAddress`), answered by `ElfPageSchemeHandler` from `ElfPageFileServer`. Each request is judged on its
  own: the right scheme and token, its path split and percent-decoded part by part (no empty, `.`, `..` or hidden part, so never
  `.elfhub/`; no encoded slash or NUL), only the page itself for a page at the top; the file is opened from the folder's real path
  (taken once, when `ElfHome` has just judged it) with `O_NOFOLLOW_ANY` (no link anywhere in its path), `O_NONBLOCK` (a named pipe
  can't hold it), and read only when it is a regular file with one hard link. Every answer carries its MIME type (from the
  extension), `Cache-Control: no-store`, `X-Content-Type-Options: nosniff` and the Content-Security-Policy
  `default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:;
  font-src 'self' data:; media-src 'self' data: blob:; connect-src 'none'; frame-src 'none'; child-src 'none'; worker-src 'none';
  form-action 'none'; base-uri 'none'; object-src 'none'` (inline script and style because an Elf writes a page as one file; no
  `'unsafe-eval'`). Behind it: a non-persistent website data store (nothing outlives the window) whose connections all go to an
  HTTP CONNECT proxy at 127.0.0.1:9, where nothing listens (so a preconnect or DNS prefetch that slipped past looks no name up;
  no new endpoint, nothing is sent there); a content rule list compiled first and never skipped (`ElfPageContentRules`: block
  `.*`, then let through only `^elfhub-page://`, `data:` images, fonts and media and `blob:` images and media; compiled into a
  store in the temporary folder); WebRTC off by WebKit's private `_peerConnectionEnabled` preference (key-value coding, only when
  WebKit answers to `_setPeerConnectionEnabled:`; no public switch exists) and again by one document-start script in every frame
  that takes away `RTCPeerConnection` and its kin and `navigator.share` / `canShare`; Safe Browsing off (it would look addresses
  up), no windows opened by script, no fullscreen, media only on a click, no AirPlay, no back/forward swipe. There is no bridge back
  into the app: no script message handler, no script the app evaluates in the page, and the one scheme handler only answers with
  files (`ElfPageSandboxConfigurationTests` checks the sources). At launch `ElfPageSandbox.sweepLeftoversFromEarlierRuns` removes
  the temporary rule store and old builds' version copies (`elfhub-page-rules`, `elfhub-page-versions`; not in the unit-test host).
  `ElfPageWebViewDelegate` decides each navigation by `ElfPageNavigationPolicy`: only the window's own token on `elfhub-page://`
  (the handler decides the file); `about:blank` / `about:srcdoc` only in a subframe; an http(s) link the user clicked in the main
  frame (or a `target="_blank"` one) is never loaded but offered in a bar under the window's bar, host whole in punycode
  (`ReplyCardSourceLink`), opening in the user's browser only on "Open in browser"; a link counts as the user's click only within
  1 s of a real mouse-down in the page view (`ElfPageUserClickCheck`, `ElfPageWebView.lastMouseDownUptime`), since WebKit reports
  a script's `a.click()` as a link activation too; everything else (a file, another scheme or token, a script's redirect, a
  download, a response WebKit can't show) is refused. File pickers get nothing, camera and microphone are denied, a crashed page
  says so. The window's bar shows the page's path, "Made by the Elf · runs with no network", Versions, Save as PDF
  (`WKWebView.pdf` → `NSSavePanel`) and Show in Finder (checked by `ElfHome` again). **Versions** open a popover list
  (`ElfPageVersionsList`) read from the Elf's change log only then (`ElfChangeLog.earlierVersions(ofPath:)`: each content a change
  left the path with, newest first, once each at its latest date, not the current content, only while its backup is kept); the
  saved-file row under a reply decides whether to offer "Open page" from the path its note names (`SavedElfFileChange.notedPath`,
  `TextChatViewModel.savedFileMayBeElfPage`) without reading the log, which only the click does. Choosing a version reads it
  (`keptContent(of:)`, only when its SHA-256 still matches) and serves that HTML from memory in place of the page, its neighbours
  read from the page's folder as it is now (only the HTML when the page is gone from the folder); nothing is written to disk.
  "Current version" goes back; a page gone from the folder clears the version shown. When the Elf saves the page again
  (`ElfChangeLog.didRecordChangeNotification` for its path) the current page reloads unless an earlier one is being read.
- **Voice Input**: Push-to-talk via `AVAudioEngine` + pluggable transcription-provider layer. The microphone is open only while a
  push-to-talk or Dictate take runs, while spoken stop listens during a run, and — the one exception the user switches on — while
  hands-free is on (below). System-wide keyboard shortcut via listen-only
  CGEvent tap; the shortcut (`BuddyPushToTalkShortcut.ShortcutOption`) is user-selectable and persisted. What's heard so far shows under
  the pill's label (`CompanionEvent.heardTextUpdated`, the newest six words dimmer, `HeardTextDisplay`), whatever the captions setting.
  **Microphone first**: `BuddyDictationManager.startRecognitionSession` starts the microphone before the speech service connects; what's
  heard meanwhile waits in `CaptureFirstAudioBuffer` (copies, ≤ 30 s; audio past that is logged and dropped) and goes in first, in order,
  once the session attaches, so the first word isn't lost (OpenAI live and Scribe attach at once: their wrapper records while the stream
  opens). A take let go while connecting is still transcribed once connected (15 s at most, then "The speech service didn't answer in
  time."); Esc or a slip before the microphone is on throws it away. At key-up each streaming service also gets the resampler's tail
  (`flushRemainingAudio`). Apple's on-device model is downloaded ahead of time when it's the chosen layer (at launch and on onboarding's
  Dictate step). Uploads: a take whose loudest 100 ms is near silence isn't sent (`AudioSilenceGate`); `api.openai.com` and Scribe batch
  get AAC in M4A at 32 kbps (encoded in memory through AudioToolbox callbacks, never a file; WAV if encoding fails), other servers WAV
  (`TranscriptionAudioUpload`). ElevenLabs Scribe: v3 Live by default (v2 Realtime in the Scribe row's editor); long takes are committed
  at the first 0.2 s pause after 20 s, or at 30 s (`ScribeCommitScheduler`), and the answer at key-up waits for every commit; the first
  chunk carries `previous_text` (≤ 50 characters): the text before the caret when dictating (never from a privacy-blocked app or a
  private website, `DictationPrivacyGate`), the last spoken message to the Elf for push-to-talk (only text the speech service already
  heard). Each session may take that context (`provideTextBeforeSpeech`); only Scribe uses it. A Dictate take is timed on its own
  `CompanionTurnLatencyTimeline`.
- **Dictation (the Dictate key)**: a second shortcut on the same tap (`DictationSettings`: right Option by default, only the right-hand
  key, read from the event's side bit, `requiredSideSpecificFlagMask`; fn, any held-keys preset, or Off;
  `GlobalPushToTalkShortcutMonitor` reports `dictationShortcutEventPublisher`; `ShortcutPressArbiter`: whichever shortcut is pressed
  first wins until both are let go, push-to-talk wins a tie (and when push-to-talk completes within 0.3 s of the Dictate key going
  down, right Option then ctrl, the take is discarded and push-to-talk goes through); keys that contain each other conflict,
  `ShortcutOption.conflicts(with:)`, except that right Option doesn't clash with a shortcut pressed with the left Option, like
  push-to-talk's Control + Option; and each picker disables the other's) that types the user's own words into the field they're in, in any
  app — no Elf, no screenshot, no chat. `DictationKeyGesture` (pure): hold to talk (a press under 0.3 s is a slip), or tap to start and
  tap to stop (a quick tap goes hands-free, a long hold still works as hold); another key, a mouse press or a scroll while it's held
  (fn + arrow, Option-drag) throws the take away (not a scroll still coasting after a flick, `scrollWheelEventMomentumPhase` non-zero;
  mouse and scroll events skip the key work unless the key is held), as does Esc; 595 s at most (under the 600 s recording cap).
  `FocusedFieldDictationController` (owned by `CompanionManager`): key-down only waits, and nothing below starts until the key has been
  held alone for 150 ms (`pillDelaySeconds`; another key, a release or Esc before then starts nothing, and a quick tap in tap mode
  begins the take on release); then it refuses while an Elf acts on the screen; stops the Elf's voice; notes the app in front and its
  focused field (`DictationTarget`, `AccessibilityElementLocator.focusedTextFieldContext`: role, whether the caret can be set, ≤ 50
  characters before it, never from a secure field) and asks Chromium/Electron apps to build their Accessibility tree.
  `DictationPrivacyGate` decides what's read: nothing from a privacy-blocked app, judged by the app that owns the focused field as well
  as the app in front (a non-activating panel, like 1Password's Quick Access over Notes, has the focus while another app stays in
  front), from a private website, or from a browser in front whose page host can't be read (fail closed; the two website cases only
  while "Keep private websites private" is on, `PrivateWebsiteList.isGuardEnabled`); the text before the caret then neither goes to the
  speech service nor sets the spacing, and Learn from my corrections doesn't watch the field. Private websites are still typed into. It
  records through `BuddyDictationManager.startFocusedFieldDictation` (same speech-to-text as push-to-talk; `currentTakePurpose` keeps
  it out of the Elf's voice state); shows the pill as the take begins (`dictating`, in the user's blue, "Dictating… Tap Fn to stop." when
  hands-free, then "Transcribing…", "Cleaning up…", "Typing…", and the result). `FocusedFieldTextInserter` with the pure
  `DictationInsertionPlanner`: refuses (keeping the words for Copy) under Secure Event Input, in a password field or privacy-blocked
  app (the field's owner or the app in front, as for Type as I speak), with the screen locked, or when another app is in front;
  elfhub's own window gets `NSTextView.insertText` directly; native text fields try the Accessibility insert (value checked to change),
  then paste if on (`ClipboardPasteInserter`), then typing (`ScreenActionSynthesizer.typeText`, line breaks as spaces, after the
  modifiers are let go, or not at all); web areas skip the Accessibility insert; something that isn't a text field is only pasted into
  (with Paste on). Paste: no typing fallback once ⌘V was posted (unread after 1 s, the pill says it may still paste and the words wait
  for Copy; the log entry says so, length only); the clipboard answers every read with the words for 3 s after ⌘V (a read, maybe a
  clipboard manager's, counts as pasted but ends nothing early), so a late ⌘V never pastes the old clipboard, and comes back only then,
  unless something was copied meanwhile; while those 3 s are open another paste never borrows the clipboard (no ⌘V; it goes on down the
  ladder: typed where typing is in the plan, else "Copy it from the menu bar.", as a target that isn't a text field is paste-only); each
  paste has a generation, so an earlier paste's late deadline never ends a later paste's wait. The hard lines hold while typing: Secure
  Event Input is checked between typed pieces (all three `shouldContinue` closures of `FocusedFieldDictationController`; Secure Event
  Input turning on between ladder methods ends as "Secure typing is on, so it wasn't typed.", and partway through typed characters as
  "Secure typing turned on, so typing stopped.", not
  a generic failure). Right before keys are pressed, typed characters or ⌘V, the modifiers are waited out (up to 0.5 s), then the lines
  are judged again on a fresh read (`FocusedFieldTextInserter.refusalRightBeforeKeys`): a hard line refuses, and so does a fresh plan
  that no longer holds that method (an unreadable field or a non-text element plans paste only: `.noTextField`, said without "turn on
  Paste" when Paste is on), and so does a modifier still held after the wait (`.modifierKeysHeld`: no keys and no ⌘V, no clipboard
  write; a paste held back this way lets the ladder go on to typing when typing is in the plan, which waits and judges again, and ends
  refused when paste is the only method), with nothing typed or pressed. A modifier pressed while characters are going in stops the
  typing between characters (`FocusedFieldTextInserter.shouldContinueTyping`, `.modifierKeyHeldWhileTyping`), said as "Typing stopped: a key
  was held." The live typer's key-up addition does the same on a fresh read, with `.modifierKeysHeld` ("A key is still held, so
  typing stopped."): a hard line, another field, a moved caret or a modifier still held stops it with nothing typed (while speaking a
  modifier only pauses). `DictationSpacing` puts a space before the words after a letter or punctuation. One action-log entry per take
  ("dictate", length only; a take discarded after "As you speak" typed words is logged too, as stopped by the user; one that typed
  nothing logs nothing). The menu bar panel's `LastDictationRow` shows the last take (memory only) with Copy; Settings › Controls ›
  "Dictate into any app" (`DictationSettingsRows`) has the key, hold or tap, the fn-key warning (`GlobeKeySystemSetting` reads macOS's
  "Press 🌐 key to"; elfhub never changes it), cleanup and Paste (both off by default). Before typing, a take that is only the expected
  words recited over silence is dropped and a recited last sentence cut (`TranscriptionEchoFilter`). Cleanup
  (`DictationTranscriptCleaner`, "Clean up before typing", when on) sends the words, the user's "Words to recognize" and snippet
  phrases, and a tone for the kind of app (`DictationToneCategory`) to the user's own chosen model, or the Ollama model on this Mac
  picked under "Clean up with" (`DictationCleanupModelChoice`, `DictationCleanupOnThisMac`: Ollama's OpenAI-compatible API on
  localhost, warmed at key-down with an empty generate and `keep_alive` at most every 30 s, 15 s + 1 s per 20 words to answer), in one
  foreground request (counted as "Dictation" in Usage and limits, never from the unit-test host); a doubtful answer types the words as
  heard with a note in the pill (also refused as an answer: over 30% of its words of 3+ letters not said, from 4 such words; or the
  words began with a question word and the answer does not begin with the same word). "Words to recognize" (Settings › Models ›
  Speech-to-text, `TranscriptionVocabularyStore`, on this Mac only) go first in every speech service's keyterms, for push-to-talk too.
  **Spoken snippets** (`DictationSnippetStore`, `dictation-snippets.json` beside the words, ≤ 100): a phrase said while dictating is
  typed as its saved text; the phrases follow the user's words in a Dictate take's keyterms; `DictationSnippetExpander` expands after
  cleanup (one pass, whole words, any case, a comma or hyphen between words, longer phrases first), and the words as heard if cleanup
  lost a phrase; Elf turns never expand them. **When to type** (`DictationTypingTiming`): when you let go (the default), or as you
  speak — services that commit text while speaking (`canCommitTextWhileSpeaking`: Apple's SpeechAnalyzer, AssemblyAI, ElevenLabs Scribe
  committing at every pause, OpenAI live) report it through `TranscriptionSessionOptions.commitsTextWhileSpeaking`;
  `FocusedFieldLiveTyper` types each addition (`DictationTypingLedger`, pure: what's typed, what's new, when to stop) after checking
  the same app and field are in front with the caret right after its own words (`AccessibilityElementLocator.liveTypingFieldReading`),
  holds words back while a modifier is held, and at key-up swaps its words for the cleaned and expanded text in one Accessibility step
  while they're untouched (never Backspace). A modifier going down during an addition while speaking pauses it rather than stopping the
  take: what went in is recorded (`putText` says how many characters, `DictationTypingLedger.recordPartialAppend`), later additions
  wait (holdBack), and at key-up the rest goes in after its own wait and checks, so a stop tap (a modifier) finishes the take in full,
  once. A stop for another reason (front app, Secure Event Input, the field) also records its prefix and is honoured at key-up with its
  own reason (`keyUpPlan` reads `stopReason`; the pill says why; nothing more is typed). After a failed swap nothing is put in the
  words' place: a selection it left collapses to its own end (a caret stays), the field is read again, and the raw rest goes in once,
  only while the words are exactly as typed with the caret right after them and nothing selected (`keyUpPlanAfterFailedReplacement`); a
  selection that couldn't be read stops the take (`TextSpanReplacementResult.unknown`), so a failed swap never deletes or doubles
  words. **Learn from my corrections** (off by default, `DictationCorrectionWatcher`): for 30 s after a take is typed, that field is
  read every 0.5 s (never elfhub, a privacy-blocked app, a secure field, a private website, a field over 10,240 characters or a locked
  screen; `DictationPrivacyGate` judges both the field noted as the take began and the typed field again when the watch starts); the
  watched field is the element the words went into, kept at insert time (the inserter's or the live typer's own reference, never a
  fresh "focused now" read, so tabbing on never moves the watch; no kept element, no watch); a new take, a push-to-talk press
  (`stopWatchingCorrections`), any Elf turn starting (`turnStarted`, spoken or typed, main or side Elf), a computer-use run starting,
  or a kit command of kind screen or page starting (`KitCommandRunner`) ends the watch, and none starts while an Elf is using the pill
  or a run is active; `DictationCorrectionLearner` (ported from OpenWhispr's correctionLearner.js) finds the words the user fixed and
  adds them to Words to recognize, with a note in the pill when no Elf is using it.
- **Hands-free** (`HandsFreeSession.swift`, `SpeechActivityDetector.swift`, `HandsFreeVoiceProcessingMicrophone.swift`): the one named
  exception to the microphone being open only while a push-to-talk or Dictate take runs (and spoken stop during a run). **Starting**: only
  the user's switch in the menu bar panel (`HandsFreeModeToggleRow` → `CompanionManager.setHandsFreeModeOn`); off at every launch, never
  by an Elf, a link or a Shortcut. A start is refused in text-only mode, without the overlay (no pill to show it on), while the screen is
  locked or another user is in front, at the speech-to-text spend limit (the pill says which) and, by default, when replies would play on
  speakers. While something else holds the microphone (a push-to-talk or Dictate take, a run on the screen) it starts paused
  (`isMicrophoneNeededElsewhere`). **The indicator**: `HandsFreeSession.state` is the mode's only record, and its didSet emits
  `CompanionEvent.handsFreeModeChanged(isOn:)` whenever "on" changes; turning on sets the state before the microphone opens, turning off
  closes the microphone before the state. The overlay model's `statusPillPhase` is the turn's phase, or `.handsFree` ("Hands-free on", the
  orange listening dot) whenever that is hidden, so Esc, a turn's end or a hint timing out never hide it; any other phase gets the orange
  dot after its words (`CompanionStatusPillView.showsTrailingHandsFreeDot`). The pill's screen is always a current one: turning the mode
  on and every display change (`ScreenGuidanceOverlayModel.screensChanged`, from `OverlayWindowManager`) move it off a screen that is
  gone. The menu bar glyph gets the same dot (`MenuBarHandsFreeDotView`), its tooltip and VoiceOver label say hands-free is on.
  **Listening**: `HandsFreeVoiceProcessingMicrophone` (its own `AVAudioEngine`; the tap copies the first channel into a ring made when the
  microphone opens, `HandsFreeAudioRing`, so the audio thread allocates nothing, and a dispatch source wakes the main actor to drain it in
  order) feeds `SpeechActivityDetector` on this Mac (20 ms windows; level over a noise floor that is the quietest window of the last 4 s,
  so steady sound — a fan, an air conditioner, a hum starting mid-session — becomes the room within seconds; at most 2,500 zero crossings
  a second, measured per second at any sample rate; and a start must rise and fall like syllables, a 6 dB dip and rise: 0.3 s of voice
  starts a sentence, 0.9 s of quiet ends it, 30 s at most, after which 0.9 s of quiet is needed before the next; while a reply plays a
  window needs 22 dB over the floor and −35 dBFS instead of 12 dB and −50 dBFS). Nothing is sent while it listens; the last 0.8 s stays in
  memory (`AudioPreRollBuffer`). **A sentence**: at its start the speech-to-text spend limit and the output route are checked (a stop ends
  the mode, saying which); a sentence is refused (forgotten, nothing sent) during a push-to-talk or Dictate take, a run on the screen, a
  card waiting for a yes, or while the last sentence is still being transcribed. Speech starting stops only a reply's voice that is
  playing; `BuddyDictationManager.startHandsFreeTake` opens push-to-talk's take with the pre-roll; each buffer goes in
  (`appendHandsFreeAudio`) until the sentence ends, then the held screenshot is taken as at key-up and `finishHandsFreeTake` asks for the
  words. Only words (`CompanionManager.handsFreeTranscriptHandling`) cancel the turn in progress, as a push-to-talk press does, and become
  a turn — screen on request unchanged; words that arrive after the mode ended are dropped. Its words never answer a consent card ("Answer
  the card with … held, or click it.") or an approval card (`ElfEffectApprovalGate`; not even a terminal line's "yes, run", and while
  one waits a sentence starts no turn, so the turn waiting on it isn't stopped: `.refuseToAnswerTheApprovalCard`, the pill keeping
  "Answer the card in elfhub…"), and they **authorize no consequential screen step**: a hands-free turn gives the screen agent's
  consent gate no words of the user's (`CompanionTurnPipeline.userWordsForScreenConsent`, `userWordsMayAuthorizeScreenEffects: false`), so
  "send it" or "delete those" always brings the card, answered only by key or click; such a turn is never handed to a background task, and
  its tools (`ElfToolContext.userWordsMayAuthorizeScreenEffects`) can't answer a task's or a scheduled run's request_screen, nor a
  question parked with an unused yes to the screen (`TaskRequest.wordsMayAnswer`): those are answered by key, click or typing. Its words
  are treated as words after outside content (`ElfToolContext.wordsWereHeardHandsFree`): only outright words make or change a schedule
  (`ScheduleTool.onlyOutrightWordsCount`), `remember` keeps only a line made of the user's own words, and the memory keeper never quotes
  a message heard hands-free (`StoredChatMessage.wasHeardHandsFree`, kept across a fallback restart; task hand-offs and answers are
  unchanged). A hands-free transcript never goes to a running screen agent by a push-to-talk press's flag
  (`CompanionManager.transcriptGoesToTheScreenAgent`), and a take that ended with no words clears that flag. A saved lesson replaying is
  reply speech too (`CompanionManager.isReplySpeechPlaying`): the echo threshold applies, speech over it stops it
  (`stopReplySpeechForHandsFreeSpeech`), and its start and end count as the Elf speaking. **Others'
  turns at the microphone**: a push-to-talk press and a Dictate take pause the mode (closing its microphone, throwing away a sentence
  under way), and so does a run on the screen; it resumes when they're done (`refreshHandsFreeMicrophonePause`, deciding through
  `CompanionManager.handsFreeMicrophoneIsNeededElsewhere`, which also counts a push-to-talk start still pending; a press refused at its
  spend limit or let go before its take started decides at once). **Ending by itself**: two quiet minutes (no sentence that became a turn
  and no Elf speech; counted while listening and while paused, never while hearing a sentence or while one is being transcribed — sound
  that never becomes a turn, refused sentences included, doesn't keep it on), the screen locking, the Mac or its display sleeping or
  another user taking over (the lock watcher of `ComputerUseWakeGuard`), the speech-to-text spend limit at a sentence, a turn stopped at a
  spend limit (the pill shows the hands-free line, which names the limit, not the turn's notice), text-only mode, the overlay unmounting
  (`CompanionManager.handsFreeEndingForOverlay`), the microphone stopping and replies moving to speakers; the pill says why
  (`HandsFreeEndReason.pillText`). Ending cancels a sentence being heard or still being transcribed. **Speakers** (call 14): replies play
  through `StreamingSpeechPlayer`'s own engine, so the microphone's voice processing may have no reference for them, and a reply could be
  transcribed back as the user's turn: `HandsFreeConfiguration.echoHandling` defaults to `.requireHeadphones` until the user's in-app
  check shows echo cancelling covers replies. The output counts as headphones only when its data source is the headphone source ('hdpn');
  a Bluetooth output that doesn't report one counts as speakers. The route is checked again after every route change the microphone
  restarts for, on each quiet-clock tick, on resume and before each sentence, and the mode ends (`.headphonesRemoved`) when replies would
  reach the speakers. The speakers path stays behind `.cancelEchoElseRequireHeadphones`: the microphone asks for the system's voice
  processing (`AVAudioInputNode.setVoiceProcessingEnabled`, only while the engine is stopped, both IO nodes together, rendering to the
  device — the mixer plays silence) with other-audio ducking at its minimum so the Elf's voice isn't turned down, and `HandsFreeEchoPlan`
  lets the mode start on speakers only when it is on.
- **Approval card (effects that aren't screen steps)** (`ElfEffectApproval.swift`, `ElfEffectApprovalGate.swift`,
  `ElfEffectAlwaysAllowStore.swift`, `ElfEffectApprovalCardView.swift`): a feature whose tool changes something outside elfhub (a
  calendar event, a connector call, a command, a protected save, a high-impact kit command's run) defines its kind (`ElfEffectKindDefinition`: a Codable payload, plain
  words built from the kind of change only — never the payload's text —, the card's text rendered from the payload by a pure function,
  `runsCommands`, and, where a narrow one exists, an Always allow pattern with its label and its own matcher), registers an
  `ElfEffectPerforming` for it with `CompanionManager.effectApprovalGate` (`register(_:)`), builds the request with
  `ElfEffectApprovalRequest.make` (the payload stored as `ElfEffectStructuredPayload`, the text shown with hidden characters as ⟨U+XXXX⟩
  by `ElfEffectPayloadText`, a command kind's payload with control, format, bidi or zero-width characters or an escape refused, the
  user's own words for the turn and what outside content the turn (`ElfToolContext.influencedBy`) or chat (`chatHasReadOutsideContent`)
  read) and calls `gate.carryOut(_:in:)`. The gate refuses a request whose text or plain words aren't what its stored payload renders to
  (`refusal(for:)`), and checks it again when it runs. `ElfEffectApprovalPolicy.decide` answers allow without asking (a stored pattern of
  the kind covers the payload, by the kind's matcher — never a prefix or string compare —, and nothing outside was read), ask on the card
  (a foreground turn) or park on the card (a background run); the user's words are not an input, so no sentence skips the card. Always
  allow is offered and applied only while nothing outside was read (a page, file, the screen, a connector result, an attachment, text
  from a Shortcut or Services, Mac data, a command's output: `ElfChangeLogEntry.Influence`); a card shown after outside content offers it not and says why
  (`withheldAlwaysAllowNote`), and one that offers it says what it covers beside the button (`alwaysAllowScopeText`). **Foreground**:
  the turn waits on the card (`waitingCards`, a continuation; Stop or Esc drops it as CancellationError); the card shows in the chat
  above the composer (`TextChatViewModel.visibleEffectApprovalCards`: the turn's conversation, or a parked task's origin chat or its
  Elf's chat) and the pill says "<Elf> needs your OK: … Answer in elfhub." (`.effectApprovalWaiting` →
  `CompanionStatusPillPhase.waitingForApproval`, kept up — another turn starting included — until `.effectApprovalAnswered`, then
  "thinking"). It is answered by a click (Allow, the one primary button; Always allow where offered; Don't allow) or by typing exactly
  "allow", "yes", "don't allow", "no" or "always allow" (case and trailing punctuation aside; `ElfEffectApprovalTypedAnswer`) while that
  foreground card waits; every other message is a message, and an answer that reaches no card says so under the cards. No keyboard
  shortcut answers it. A push-to-talk sentence while a card waits doesn't answer it or start a turn: the pill says to answer the card
  (`spokenWordsAnswerNoCard`, the hook a hands-free mode must keep). **Background**: the tool sets `ElfToolContext.parkedEffectApproval`
  and ends the run; the scheduler parks the task (`pendingEffectApproval`, the existing needs-input path, before any `finish_task` of the
  same round) and posts "<Elf> needs your OK" with a fixed body, never the plain words or payload
  (`ElfNotificationPolicy.notification(forApprovalCardOf:)`); it waits with no time limit, across relaunches. A parked card is answered
  only by its buttons (on the task's row in the profile's Background work or in its Elf's stream): `ElfTaskScheduler.answerEffectApproval`
  saves the task with the
  card gone and `effectBeingCarriedOut` set before the performer runs (so concurrent answers run it once), carries out exactly the parked
  request, then queues the task with the result as its answer; a relaunch that finds the marker asks the user to check, since it may have
  happened, and never offers the card again; a stop meanwhile says it may have happened, then records what came of it. Don't allow runs
  nothing and the task's report gets "Not done, as you chose: …" whatever the Elf writes. `answer_task` and the row's answer field
  never answer a card (`ElfTaskError.waitsForAnApprovalOnItsCard`); Cancel drops the effect. The gate performs every approved effect itself
  through the registered performer, from the stored payload decoded (never the card's text), after the performer's precondition holds
  (a late approval whose folder is gone or app isn't in front runs nothing and says why), and writes one action-log entry (`actionKind`
  "effect", kind, Elf and payload length, provenance `userClickedConfirm` / `userTypedYes` / `alwaysAllowedByUser`, never the payload).
  Always allow lives in `.elfhub/always-allow.json` (`ElfEffectAlwaysAllowStore`, per Elf, per kind and pattern, never exported); the Elf
  page's "Always allowed" list (`ElfAlwaysAllowedSection`, shown only when there is one) takes one back.
- **Calendar and Reminders (Mac data)** (`MacDataSources.swift`, `MacDataTools.swift`, `MacDataEffects.swift`,
  `EventKitMacDataSource.swift`, `MacDataSettingsViews.swift`): two tool groups (`MacDataToolGroup`; Contacts and Messages join it in R5),
  each with its own switch in Settings › Tools and capabilities › Calendar and Reminders (`MacDataToolSwitches`, UserDefaults
  `macDataCalendarToolsEnabled` / `macDataRemindersToolsEnabled`, off by default) and on the Elf
  (`ElfConfiguration.Capabilities.calendarEnabled` / `remindersEnabled`, nil = on; `ElfImporter.capabilitiesForImportedElf` sets both
  off with the web). `CompanionManager.outsideTools(for:role:)` adds `MacDataTools.tools(...)` for foreground turns and background
  runs alike: a group's tools only while its switch is on and EventKit reports full access; each tool's `isAvailable` checks the Elf's
  capability. Turning a switch on asks macOS for full access (`requestFullAccessToEvents` / `ToReminders`, usage strings in Info.plist;
  hardened runtime needs `com.apple.security.personal-information.calendars`), never at launch; denied, write-only or restricted access
  shows under the switch with "Open System Settings" (`MacDataAccessText`). Tools: `find_calendar_events` (from/to in the user's time,
  default today plus 7 days, at most a year; text; calendar), `find_reminders` (text, list, due_before, include_completed) — no card,
  results one line per item (at most 50) inside `UntrustedContentFence`, each field cleaned (`AccessibilitySnapshotFormatter
  .cleanedLongScreenText`: no brackets, no invisible characters, personal numbers hidden while masking is on), marking the turn
  `influencedBy .macData`; both are in `ElfToolsThatOnlyRead`. `change_calendar_event` (create, change, delete) and `change_reminder`
  (create, change, complete, delete) build the structured payload (`CalendarChangeEffect` / `ReminderChangeEffect`: the fields, and
  for a change or delete the item as it was when asked) and go through the approval card; the card lists the item (title,
  calendar/list, start/end or due in the payload's own time zone, location, notes, repeats, done) and, for a change, only the changed
  lines "from → to"; a change or delete of a repeating event touches one occurrence (`span .thisEvent`, said on the card); existing
  items' repeating isn't changed. Always allow is offered only for adding to one calendar or list (the pattern is its identifier).
  The performers (`CalendarChangePerformer`, `ReminderChangePerformer`) run only while access holds, the calendar can be changed and
  the item still equals the card's "before" ("changed since you were asked"), write exactly the stored payload, and record the change
  in `MacDataChangeLog` (Application Support/elfhub/MacDataChanges.json, newest 100; a throwaway file in the unit-test host). Settings
  lists the last five with Undo, which removes an added item, restores a changed one or recreates a deleted one (an occurrence comes back
  as a single event), only while the item is still what the change made (`MacDataUndoError.changedSince`). The current date and time zone
  are in each tool's description (rebuilt each turn). The unit-test host uses `InMemoryCalendarDataSource` /
  `InMemoryRemindersDataSource` (`MacDataServices.makeForThisProcess`), never EventKit.
  Since the R4 review: an event with invitees or organised by someone else (`MacCalendarEventFields.hasInvitees`, read from
  `hasAttendees` / `organizer.isCurrentUser`) is never changed or deleted ("change it in Calendar so they're told the way you choose"),
  and creating never adds invitees; an all-day event shows its last day ("Last day:" on cards, "to … (last day)" in finds; an all-day
  `end` from the model is the last day) and its end compares equal whether stored as the midnight after or 23:59:59 on it
  (`isSameEvent`, which also ignores how the calendar's name reads); titles, places and calendar/list names are flattened to one line
  by the tools (`MacDataTools.singleLine`) and shown with any line break left as its code point (`ElfEffectPayloadText
  .visibleOnOneLine`); one occurrence of a repeating event isn't moved to another calendar; calendars or lists sharing a title show
  their account ("Home (iCloud)", `MacDataTools.displayTitle`, also accepted as a name); Always allow covers one-off creates only; a
  switch that's on while access is undetermined shows "Allow access" (`MacDataAccessText.fix`); turning a switch off forgets its
  recent changes (`MacDataChangeLog.removeRecords(of:)`), whose ⓘ says they're kept on this Mac for Undo; `MacDataServices
  .changeRecords` is read once per change. A double click answers a card once (`ElfEffectApprovalAnsweredCards`), and a parked card's
  problem reads as a plain sentence (`ElfEffectApprovalAnswerProblemText`).
- **Contacts and Messages (Mac data)** (`ContactsAndMessagesSources.swift`, `ContactsAndMessagesTools.swift`,
  `ContactsFrameworkDataSource.swift`): two more groups in the same section (renamed "Your Mac's data"), with switches
  `macDataContactsToolsEnabled` / `macDataMessagesToolsEnabled` (off by default) and Elf capabilities `contactsEnabled` /
  `messagesEnabled` (nil = on; imported Elfs off). `MacDataTools.tools(...)` adds `ContactsAndMessagesTools.tools(...)`.
  `look_up_contact` (name, at least two letters, no wildcard; fields among phone, email, birthday, address) fetches through
  `CNContact.predicateForContacts(matchingName:)` only the name keys and the asked-for keys, at most 5 people and 3 values per field,
  the rest counted; access is asked when the switch goes on (`NSContactsUsageDescription`; hardened runtime needs
  `com.apple.security.personal-information.addressbook`). `find_messages` (text: every word, at least two letters; with: a phone number in
  any format (at least four digits), an email or a group's name (at least two letters); from/to, the last 12 months when from is
  missing; limit ≤ 50, default 20; needs text or with) reads `~/Library/Messages/chat.db` in place through
  the system's SQLite (`import SQLite3`, autolinked by the SDK's module map: no package, no project change), opened `mode=ro` with
  `PRAGMA query_only`, never copied (the database and its -wal are never written; SQLite may create or update -shm, and can't
  checkpoint): messages joined to their chat and sender handle, reactions and non-text items left out, newest
  first, text from `text` or, when that is empty, from `attributedBody` (`MessagesAttributedBodyDecoder`: the typedstream's one
  string read by its layout, bounds-checked, never unarchived; others counted as "couldn't be read"). The query runs off the main
  thread (`MessagesDatabaseDataSource` is nonisolated) and stops after 5 s or at Stop (`sqlite3_progress_handler` reads the query's
  deadline and its stop flag, which the turn's cancellation sets; the result says it stopped); find_messages re-checks the Settings
  switch and, in a background run, the task's tick at every call (`ContactsAndMessagesTools.messagesRefusal`);
  SQL narrows only by dates and conversation, and the words are matched in Swift, case and accents aside, on `text` and
  `attributedBody` alike. Messages that look like
  one-time codes are dropped whole and counted (`MessagesOneTimeCodeFilter`: a 4–8 digit, "123 456", "G-123456" or mixed 6–8
  letter-and-digit token plus a code, sign-in or verify word or stem (`cod`, `kod`, `код`, `парол`…) in several languages, or a
  sender that is neither a phone number nor an email); senders and 1:1 chats show as the contact's name when Contacts is on for that
  Elf, else masked ("phone ending 42", "j…@example.com", `MessagesHandleText`); each message ≤ 600
  characters, a result ≤ 12,000, personal numbers always hidden. Access is whether the file opens (`MessagesDatabaseDataSource
  .accessStatus(ofDatabaseAt:)`: not permitted = Full Disk Access missing, with "Open System Settings" to Privacy_AllFiles; missing
  = `.unavailable`, "There are no Messages on this Mac to read"). Both tools are in `ElfToolsThatOnlyRead`, fence their results and
  mark the turn `macData`; emails, phone numbers, dates of birth and street addresses stay out of memory
  (`holdsSomethingMemoryNeverKeeps`). chat.db isn't opened (not even to check access) while the Messages switch is off, and turning
  it off clears every task's and schedule's "Include Messages" tick (`clearIncludeMessagesTicks`). Contacts lookups run off the main
  thread. An event's or reminder's notes on a card keep line breaks visible as code points. Background runs:
  `ElfTaskScheduler.outsideToolsForRun` drops `find_messages` unless `ElfTask.includesMessages`, which only the user sets — the
  Scheduled card's Add and Edit sheets (`ElfSchedule.includesMessages`, task and watch kinds; passed to each run by
  `LiveElfScheduleFiring`) or the "Include Messages" checkbox beside Continue… in the profile's Background work (`IncludeMessagesCheckbox`, shown while
  Messages is on); `enqueue` and `continueTask` default it off, so start_background_task and continue_task never set
  it, and a continue that isn't the row's own Continue… clears it. Schedules and tasks live in `.elfhub/`, never exported; a schedule file
  copied into another Elf's folder isn't loaded. The unit-test host uses `InMemoryContactsDataSource` / `InMemoryMessagesDataSource`;
  tests read a database they make in a temporary folder.
- **Connectors (Reach R6)** (`ConnectorProtocol.swift`, `ConnectorTransport.swift`, `ConnectorClient.swift`, `ConnectorStore.swift`,
  `ConnectorTools.swift`, `ConnectorSettingsViews.swift`): remote MCP servers the user adds in Settings › Tools and capabilities ›
  Connectors (name, address, optional token; `ConnectorSettingsSection`). `ConnectorServices.previewServer` checks the name
  (`ConnectorStore.validatedName`) and the address (`ConnectorAddressRule`: https, http only for localhost/127.0.0.1/::1, no
  credentials, query or fragment) before asking, lists the tools with `ConnectorClient.listTools` for the add card
  (`ConnectorPreviewCard`, the tools and descriptions as plain text), and only Add there (`ConnectorServices.add`) stores the server (`ConnectorStore`, Application Support/elfhub/Connectors.json; the token
  in the Keychain under `connector-token-<id>` through `ServiceAccountSecretStorage`); the row opens to show every tool and its
  description as plain text, the tools left out and why, Refresh and Remove (which deletes the token). `ConnectorClient` tries the
  2026-07-28 request first (`_meta` with the version, empty client capabilities and client info; headers `MCP-Protocol-Version`,
  `Mcp-Method`, `Mcp-Name`, `Mcp-Param-*` from `x-mcp-header`, values base64-wrapped when not plain ASCII) and falls back to
  `initialize` + `notifications/initialized` + `Mcp-Session-Id` (re-initialized once on a 404) for older servers; `tools/list` follows
  `nextCursor` up to 20 pages; `ConnectorToolCatalog` keeps at most 50 tools and leaves out (and names) a tool with a bad name, no
  object schema, a schema over 16 KB, an outside `$ref`, a property name providers reject, a bad `x-mcp-header` or a duplicate name.
  `ConnectorHTTPTransport` posts JSON-RPC, reads a JSON or event-stream answer (other messages skipped), maps 401 to `needsSignIn`
  (with `resource_metadata` kept for R8) and 403 to `accessRefused`, never follows a redirect (`ConnectorURLSessionExchanger`), and
  stops at 8 MB and its deadline (30 s to list, 120 s to call); a 2025-11-25 call stream that closes after an event id is resumed
  with a GET and `Last-Event-ID` (at most 3 times, `retry:` up to 5 s, within the deadline), a ping on the stream is answered with an
  empty result and any other server request (elicitation, sampling, roots) with an error; `endSession` sends DELETE with the legacy
  `Mcp-Session-Id` after an add card's listing, on Remove and when a cached client is replaced. The exchanger is nonisolated (the
  bytes and the redirect delegate stay off the main actor). `ConnectorTools.tools(services:gate:elf:)` makes one `ConnectorToolCallTool` per listed tool
  of each server whose address passes the rule (`ConnectorServer.addressProblem`), for an Elf whose switch is on
  (`isConnectorsEnabled(elfWasImportedFromElfFile:)`: nil = on for every Elf the user made, off for an imported one,
  `wasImportedFromElfFile`; the profile's "Can use your connectors"), in server order within 24,000 characters a turn
  (`toolsWithinTheBudget`; the last tool kept says "N more tools from
  <server> left out"), named `<server>__<tool>` (`ConnectorToolNaming`: `[A-Za-z0-9_-]`, ≤ 64, a letter first, a clash suffixed with
  `shortHash` of the server's id, then of the id and tool name), its name, title and description (≤ 1,000 characters) inside
  `UntrustedContentFence`, and only the provider's schema from `ConnectorSchemaForModel.sanitized` (an enum kept only with ≤ 20 values
  of ≤ 40 characters from `[A-Za-z0-9 _.-]`, or numbers). A call
  becomes a `ConnectorToolCallEffect` card (server, address, tool, pretty-printed sorted arguments; the payload carries the tool's
  `fingerprint`, a SHA-256 of its name, title, description, schema and `annotations.readOnlyHint` when sent
  (`isMarkedReadOnlyByItsServer`; a tool without a title or hint keeps its older fingerprint); Always allow = that server's tool with that
  fingerprint, and a Refresh
  that finds it changed revokes it in every Elf (`alwaysAllowStoresProvider`) and marks the row "Changed since you allowed it");
  `ConnectorToolCallPerformer` checks the Elf's switch, the server (its address still passing), the tool and its fingerprint, calls
  with the server's own token, and returns the answer fenced (text; structured content when there's no text; images, audio and binary
  files named only; 20,000 characters at most) with influence `.connector`; a server's error message is fenced too, and every
  `ConnectorError` but 401/403 marks `.connector`; a timeout, Stop, cut-off or unreadable answer or dropped connection returns
  `mayHaveHappened` ("may have happened — check before trying again", action log `.mayHaveHappened`); a 401 marks the server "needs
  sign-in". `ConnectorStore` copies a Connectors.json that doesn't decode aside as `Connectors.unreadable-<date>.json`, saves nothing
  until the user picks Start over or Read again (`loadProblem`, shown in Settings), and a loaded server whose address fails the rule is
  turned off. Connector tools aren't in
  `ElfToolsThatOnlyRead`. The unit-test host gets a temporary file, in-memory secrets and `ConnectorRefusingExchanger`.
- **Connectors: Sign in with your browser (Reach R8)** (`ConnectorSignIn.swift`): when listing a new address answers 401, the add form
  offers "Sign in with your browser" (and optional Client ID / Client secret fields, explained in an ⓘ); a server row that needs
  sign-in offers it too, and a signed-in one offers Sign out. `ConnectorSignInService.signIn` sends one unauthenticated request for the
  401 and its Bearer challenge (`resource_metadata`, `scope`), reads the protected resource metadata (the challenge's address only on
  the server's own origin, else `/.well-known/oauth-protected-resource<path>` then the root one), checks its `resource` names this
  server (the same canonical address, a trailing slash aside; sent as `resource`), reads the authorization server's metadata (RFC 8414 then OpenID,
  path-inserted order) and requires the exact issuer, S256 in `code_challenge_methods_supported`, and every endpoint https (http only
  to this Mac for a connector on this Mac). Scope: the challenge's, else the resource's `scopes_supported`, plus `offline_access` when
  offered. Registration: a client ID the user pasted (kept in `connector-oauth-client-<id>` until Remove; redirect fixed at
  http://127.0.0.1:47819/callback; secret via client_secret_basic when offered, else post; tied to the issuer of its first successful
  sign-in, so a later sign-in naming another issuer stops with "this service's sign-in moved to <host>. Paste its client ID again."
  and the row shows the Client ID fields), else dynamic registration (native, public, the listener's redirect, bound to the issuer),
  else "paste a client ID" (a client ID metadata document needs a hosted address elfhub doesn't have). A pasted client returns on the
  fixed port, so its service must promise `iss` (`authorization_response_iss_parameter_supported`, RFC 9207); one that doesn't is
  refused before the browser opens (`issuerNotSentBack`, a mix-up risk) unless the user ticks "I trust this sign-in page" (kept with
  the pasted client, per server). The state and PKCE verifier are made before the listener starts (`SecRandomCopyBytes`' status
  checked: `randomUnavailable` stops the sign-in), and `LoopbackOAuthCallbackListener` refuses every return until it knows the state,
  then takes one request with that state; the browser opens the authorization URL (PKCE S256, `state`, `resource`); the return is
  checked state first, then `iss` (required when the metadata promises it), then `error`. The code exchange carries the verifier and
  `resource`; only a Bearer answer is kept. Each request, its whole answer included, has 30 s (`requestDeadlineSeconds`, not reset by
  each byte; `requestTimedOut`), and a sign-in's requests 2 minutes in all (`ConnectorSignInNetworkBudget`; the time in the browser
  isn't counted; `signInTookTooLong`). Credentials (access and refresh tokens, expiry, registration) are one Keychain item,
  `connector-oauth-<id>`; an add card's sign-in stays in memory until Add (Cancel revokes it). `ConnectorHTTPTransport` takes a
  `ConnectorBearerTokenSource`: the token is renewed 60 s before expiry and once after a 401 (then retried once), at most once a
  minute per connector (within it the kept token is used, and a 401 fails the call for now), and an `expires_in` shorter than the
  margin plus a minute counts as 120 s (`shortestTokenLifetimeSeconds`), so a fresh token isn't renewed at once; a refresh refused
  with invalid_grant/invalid_client/unauthorized_client deletes the credentials and the connector
  shows "needs sign-in". Each sign-in kept, sign out and forget starts a new sign-in generation: a renewal that was waiting on the
  token endpoint keeps its answer only if the generation is unchanged, else revokes the tokens it brought in a detached task nobody
  waits for, keeps nothing and hands back the connector's current sign-in (`cancelled` when there is none — never "needs sign-in",
  so a connector signed out and in again meanwhile stays signed in). A sign-in records the generation when it starts: one bumped by
  sign out, Remove or the add card's discard before the browser's return stops it, and after the code exchange revokes the new tokens
  in the background, writes nothing to the Keychain and throws `cancelled`; Remove forgets the sign-in of every address connector,
  not only a signed-in one. A probe or revocation answer that isn't read has its body stream ended at once
  (`endUnreadBody`), so its request is cancelled rather than left open. Sign out
  and Remove call the revocation endpoint when offered and delete the tokens; Start over after an unreadable Connectors.json
  (`ConnectorServices.startOver`) deletes a lost connector's `connector-oauth-<id>` and `connector-oauth-client-<id>` too, then
  revokes its tokens (best effort). Everything goes through the connectors' exchanger (no redirects, tested for the metadata and token
  endpoints behind a real URLSession; the unit-test host's refuses). Step-up on 403 insufficient_scope isn't done.
- **Connectors: a command on this Mac (Reach R7)** (`ConnectorLocalCommand.swift`, `ConnectorStdioTransport.swift`): the add form's
  "Command on this Mac" takes a command line and environment variables (a variable ticked Secret keeps its value only in the
  Keychain, `connector-env-<id>-<NAME>`). `ConnectorCommandLine.words` splits it as a shell would without running one (quotes,
  backslashes, a leading `~`; no variables or globs; control characters refused), the executable is found in the PATH shown, and the
  form shows it exactly as it runs (`displayText`: the path and each argument in single quotes, the variables with secrets hidden,
  `PATH=…` and the folder) before "List its tools", and the add card again, with "It runs on your Mac with your access."
  `ConnectorServer.localCommand` keeps it; `address` holds the display text (a hand-edited file whose command doesn't match is turned
  off) and `hostText` is "this Mac". At Add, `ConnectorLocalCommand.launchFingerprint` (SHA-256 of the executable path, arguments,
  PATH, each variable's name and plain value or "secret", and the script's interpreter shown) goes into the Keychain
  (`connector-launch-<id>`); the store checks it on load and `localClient` before each start, the interpreter read again from the
  script (`withInterpreterReadNow`; it must equal the one shown), and a mismatch turns the connector off ("Changed outside elfhub —
  review and add it again", `isChangedOutsideElfhub`). A command kept with the older fingerprint that didn't cover the interpreter
  and still matches (`launchFingerprintWithoutInterpreter`; one with no fingerprint at all is "Changed outside elfhub"), is off
  with "saved before elfhub checked commands — review it and save it again" (`needsLaunchReview`): its row's "Review and save
  again" opens it, shown as it would run now, and "Save again" keeps its fingerprint (`saveReviewedLaunch`); variable names are
  checked again on load
  (`variableNameProblem`: not a valid name, or PATH). The add card names an unpinned package runner (`ConnectorRunTimeDownload`: npx, bunx, pnpm dlx, uvx, uv tool run,
  pipx run, deno run with a remote URL; "This downloads the newest version of <pkg> each time it starts …") and a script's interpreter
  (`ConnectorScriptInterpreter`, its `#!` line; through /usr/bin/env it's found in the PATH again when it runs, so the card says
  so). Each run lists the tools on its first start (`ConnectorServices.checkListingOnFirstStart`) and refuses a tool whose
  fingerprint differs from the stored listing (`toolChangedSinceAdded`: "press Refresh to review"). The PATH is the user's login shell PATH (`ConnectorUsersLoginShellPathReader`: their account's
  shell, `-l -i -c`, a clean environment, 5 s, between markers), read once when the user picks a command, then the standard folders
  (`ConnectorLocalEnvironment.searchPath`); the environment is built from nothing (PATH, HOME, LANG=en_US.UTF-8, TMPDIR and
  the user's variables; PATH can't be set), never elfhub's own. `ConnectorChildProcess` starts it with posix_spawn in its
  own process group, only stdin/stdout/stderr inherited (`POSIX_SPAWN_CLOEXEC_DEFAULT`), signals at their defaults, in
  Application Support/elfhub Connectors/<id>/ (beside elfhub's data folder, never in it; folders from the old place,
  Application Support/elfhub/Connectors/, move at launch; removed with the connector, or when its add card is cancelled or its
  listing fails, only while empty). Its input is closed on the writing queue, behind any write still using it, so a closed number
  is never written to. `ConnectorStdioTransport` speaks
  newline-delimited JSON-RPC: lines over 8 MB or 16 MB read for one answer fail it (`answerTooLarge`) and stop the command, stderr is
  kept only to its last 16 KB in memory (`ConnectorStandardErrorTail`; never logged) and only a cleaned excerpt leaves the transport
  (`ConnectorStandardErrorCleaner`: the connector's own secret values, also one cut at the tail's start, `sk-…`, `ghp_…`, `xox…-`,
  `AKIA…` and `ASIA…`, the user and password in an address (`scheme://[hidden]@host`), `Bearer …`, the value of a
  `password=`/`pwd=`/`secret=` pair of any length (`db_password:`, `client_secret=` and JSON keys
  too; the key stays), hex runs and base64 runs with letters and digits of 24+ characters, and personal numbers removed from the whole tail,
  then its last 300 characters), shown fenced when it exits (`localServerExited`, with its exit code or signal), a timed-out or stopped request sends `notifications/cancelled`,
  a server's ping gets an empty result and other requests an error, and a command that exits is started again on the next request (a
  legacy session re-initialized; every process group it started is tracked, the old one killed before a restart and all of them on
  stop). `ConnectorClient` probes a stdio server with `server/discover` first (15 s, but a command on this Mac's probe and listings wait
  120 s like any local command, `localCommandListingDeadlineSeconds`, on the add card and on each run's first start alike — a package
  runner's at least `downloadingCommandDeadlineSeconds`, and the add card's button says "Downloading…"; a remote server's listing keeps
  30 s): an answer or a recognized modern error means
  2026-07-28, any other error or no answer means initialize, and a command that exited while answering is reported, never started
  again for the handshake. A stop before anything was sent is `stoppedBeforeSending` ("not done"), never "may have happened". It starts only on an Elf's call:
  each `ElfToolContext` has a `ConnectorLocalRun`; `ConnectorToolCallTool` attaches it to its card's id while the gate carries the
  call out, the performer uses that run's client (a card answered after its run ended gets a run of its own, stopped after the
  call), and the turn's (`CompanionTurnPipeline`) and task's (`ElfTaskScheduler`) defers call `stopSoon()` (Stop included): close
  input, 2 s, SIGTERM to the group, 2 s, SIGKILL. Add and Refresh run it in a run of their own, stopped after the listing; quitting
  calls `ConnectorLocalProcessRegistry.terminateEveryProcessNow()`. The registry keeps a group until it's entirely gone and records the
  running ones (leader pid, start time, boot time) in ConnectorProcesses-<bundle id>.json in the data folder (the published app and a
  dev build share that folder), in a part of its own named by its owner (`ConnectorProcessOwner`: elfhub's pid and start time, plus
  when the part was saved), read and written under a flock on the `.lock` file beside it; the registry writes its part under the
  same lock that took its snapshot, and reading `runningProcessIdentifiers` writes only when a group ended. At the next launch
  `terminateLeftoversFromALastRun()` skips every part whose elfhub is still running (`ConnectorProcessOwner.isRunning`: same start
  time; when sysctl fails, `ConnectorProcessStartTimeLookup.kernelDidNotSay`, kill(pid, 0) decides, EPERM counting as alive),
  and for a crashed one's (same boot only) kills a
  group only when `ConnectorLeftoverGroup.mayBeKilled`: its leader still has its recorded start time, or, the leader gone, every
  member (`ConnectorProcessInformation.processesInGroup`, KERN_PROC_PGRP) started between the recorded leader's start and the part's
  last write (the earlier of its saved time and the file's modification time); any other entry is dropped, and the crashed parts
  with it. Nothing starts it at launch or when its tools are offered. The
  unit-test host reads no login shell (`ConnectorFixedLoginShellPathReader`), uses a temporary folder and record file, and its tests
  give each fixture its own registry and a stand-in parent environment (HOME and TMPDIR are the only variables read from it).
- **Point · Annotate · Act**: An Elf embeds `[POINT:...]` and annotation (`[HIGHLIGHT|CIRCLE|ARROW|UNDERLINE|NOTE:...]`) tags, or calls
  `point_at` / `annotate`. `TagGuidanceDecoder` turns them into `ScreenGuidanceCommand`s; `ScreenGuidanceCoordinateNormalizer` converts
  the model's coordinate convention (pixels / 0–999 / 0–1000) to screenshot pixels; `ScreenGuidancePlacement` maps them to screen
  points and refines them with Accessibility (`AccessibilityElementLocator`). **Marks that last** (`ScreenMarks.swift`): every mark
  has an id — `annotate`'s `id`, or `#id` after a tag's name (`[ARROW#save:…]`), else `CompanionTurnPipeline.identifyingMarks` gives
  the lowest "mark-N" not on screen; a name a reply gives twice goes to its first mark and the repeats become "save-2", … — and stays up after the reply until its page changes, Esc, or a next reply's marks replace it
  (`ScreenMarkBoard` in `ScreenGuidanceOverlayModel`; see Guidance Lifetime in `architecture-decisions.md`). A follow-up draws a mark
  again by its id to move it, erases one (`erase: true`, `[ERASE:id]`), gives one emphasis (`emphasis` bold / dashed / normal,
  `[EMPHASIS:id:bold]`; never a colour: a colour argument is answered "colours aren't available", `shownResultText`) or keeps the
  others (`keep_other_marks`, `[KEEP_MARKS]`); these come as `ScreenMarkEdits` on `.guidancePlaced`. An edit naming a mark no longer up
  refers to nothing (new marks still replace the board). A call that only erases, restyles or keeps a named mark (no shape,
  `GuidanceToolDefinitions.onlyChangesMarksOnScreen`) goes through before any look (`ElfAgentLoop.reasonGuidanceCallIsNotShown`). At
  most six marks stay up: past that the oldest ones the reply didn't draw or change come down
  (`ScreenMarkBoard.markIdentifiersTakenDownToMakeRoom`), the history note names them and a `keep_other_marks` call's result says so.
  While marks are up, the user's message carries `ScreenMarkSummary.promptNote` (each mark's id, kind and label, and how to change
  them; only for a model that sees), and the history keeps "(marks you drew: …)" (`historyNote`, named marks only).
  `ScreenMarkPageTracker` emits `.screenMarksLeftTheirPage` when another app comes forward, the user moves to another Space
  (`activeSpaceDidChangeNotification`) or another window of the marks' app comes to the front (the window list's front window number,
  checked every 0.5 s while marks are up; `ScreenMarkPageWatch`, pure; elfhub's own windows don't count). **Marks follow scrolling** (Show S3,
  `ScreenMarkAnchor.swift`): `ScreenMarkAnchorTracker` (started by `CompanionManager`) anchors each placed mark to the element under
  `ScreenMarkAnchorMath.anchorPoint` through `ScreenMarkElementReading` (`AccessibilityScreenMarkElementReader` →
  `AccessibilityElementLocator.screenMarkElementCandidate` / `screenMarkElementFacts` / `screenMarkAnchorReading`), checked by
  `ScreenMarkAnchorPrivacy` (`ScreenMarkAnchorPrivacyEnvironment.live()`), polls on `ScreenMarkAnchorPollSchedule` (0.1 s while marks
  move and for 1 s after, 0.5 s while still, nothing read and 1 s between checks while the screen sleeps, locks or switches user) while
  anchored marks are up and sends `.screenMarksFollowedTheirElements` (offset, clip and display per id, only when changed) or
  `.screenMarksLeftTheirPage`. The clip is the element's page — its nearest `AXScrollArea` or `AXWebArea`, cut at the window
  (`ScreenMarkAnchorMath.visibleFrame`); a window moved to another display takes its marks there (`ScreenMarkAnchorPlacement.displayFrame`).
  A page is told by `ScreenMarkPageIdentity`: a browser page by its address less the #part, other windows by their title less digits,
  brackets and an "Edited" note; a mark placed with none readable takes the first one read. The overlay keeps the board's marks as
  placed (`marksOnBoard`) and draws them moved (`ScreenMarkAnchorMath.translated`) and masked to `clipFrame`. Lifetime, cost and privacy lines: Guidance Lifetime in `architecture-decisions.md`. **The screen on request**: the turn holds the screenshot
  taken when the request ended (`ScreenLookForTurn.heldCaptures`, in memory, dropped with the turn unless shown). An Elf whose model
  sees images and calls tools, answering in the foreground (`CompanionTurnPipeline.offersLookAtScreen`; background workers never), gets
  no screenshot with the message: it calls `look_at_screen` (`LookAtScreenTool`, no arguments, `ScreenLookTool.swift`) — the first look
  returns the held capture if nothing was shown yet, every later one a fresh capture of that display at the Elf's size with the privacy
  checks (`captureFreshScreen`); the outcome is an image result (`.computerToolResult` without a toolset name, the text saying what the
  image is and its size), marks the turn `influencedBy .screen`, and `invalidatesEarlierGuidance`; a failed capture says "couldn't
  capture the screen: …" with no image. A look in the last allowed round isn't taken (`ElfAgentLoop.lookSkippedOnFinalRoundReason`),
  and the Elf gets one extra model round when it may look. When the user drew, the inked screenshot always goes with the first message
  and counts as shown; models without tool calling that see images still get the screenshot with every message
  (`screenCapturesAttachedToFirstMessage`); text-only models get none. `ScreenLookForTurn.latestCaptureShownToElf` is the one "newest
  screen the Elf saw" for the turn (looks, the attached screenshot, and a hand-over's fresh screenshot): pointing and marks, tools and
  tags alike, land on it (`CompanionTurnPipeline.guidanceCaptures`) and nowhere when there's none. Pointing made before the Elf saw any
  screenshot (`ElfAgentLoop.run(…, reasonGuidanceIsNotShown:)` returns `guidanceNotShownBeforeLookingText`) is answered "not shown:
  look at the screen first (look_at_screen)", isn't drawn, and gets the Elf another round (with marks off after a hand-over the reason
  is the marks-off one instead, with no extra round; see Quiet screen work). The prompt says so
  (`ElfPromptContext.looksAtScreenOnRequest`, `CompanionPromptBuilder.lookFirstInstruction`,
  `systemPromptCoordinateDescriptionForScreenshotsOnRequest`, `screenAgentHandoverInstructionsForScreenOnRequest`), and its how line
  (`toolGuidanceHowLineForScreenOnRequest`) has the Elf call look_at_screen first when the question needs the screen and answer after,
  instead of replying in full before any tool; the tag-model prompt is unchanged. **Elfs look at the screen but never act**: action
  tags (`[CLICK|…]`) an Elf writes anyway are dropped. With action mode on, an Elf whose model calls tools gets `hand_to_screen_agent`
  (`HandToScreenAgentTool`, offered when `CompanionTurnPipeline.handsScreenWorkToScreenAgent`: action mode on, the Elf's model calls
  tools, and there's a screen agent model that sees images and calls tools — the user's pick or the Elf's own, `ScreenAgentSettings`,
  then the fallback list's models that can act, `screenAgentSelection`; picked afresh for each sub-task, and never switched mid-run, see
  Fallback models) and
  `screenAgentHandoverInstructions` in its prompt: it hands one sub-task at a time to the **screen agent** (`ScreenAgentRunner`: a
  fresh conversation per sub-task with its own app-owned prompt and model — its screen-text safety rule speaks of its sub-task, not the
  user (`ScreenAgentPrompt.screenContentSafetyRule`) —, its own notes for a long sub-task (`ScreenAgentWorkingNotes`: `remember`
  keeps up to 30 facts of 300 characters, personal numbers hidden, added after its own findings in the report within the
  1,500-character cap, newest kept; `update_plan` replaces a plan of up to 20 steps, todo / doing / done, and echoes it; neither is a
  step, touches the screen or reaches the Elf's memory — they live in the sub-task's own registry, in memory), a fresh screenshot at that model's size, of the held capture's display or else
  the one under the cursor) and gets a short report back. After a sub-task that tried to act or waited (whatever it waited for happened
  meanwhile), an Elf whose model sees images also gets a fresh screenshot of that display at its own size, with the privacy checks
  (`ScreenWorkForTurn.captureScreenForElf`, kept as `captureShownToElf` and as `ScreenLookForTurn.latestCaptureShownToElf`), sent as an
  image tool result (`ElfToolOutcome.image` → `.computerToolResult` without a toolset name, the text saying what the image is, since
  Claude drops the label); the hand-over marks its outcome `invalidatesEarlierGuidance`, so `ElfAgentLoop` drops every pointer and mark
  collected so far, answers that round's guidance calls "not shown: the screen changed; point again on the new screenshot" (earlier
  rounds stay as sent), and sets `guidanceWasInvalidated`; the pipeline then places what's left on that newest screenshot
  (`CompanionTurnPipeline.guidanceCaptures` — nothing when it couldn't be taken). Its prompt says to point only on a screenshot that
  came with the report (or, for an Elf that looks on request, to look again). Background workers and text-only Elfs get the report
  alone, and they and an Elf whose capture failed are told no screenshot came, so don't point
  (`ScreenWorkForTurn.noFreshScreenshotNote`) — or, for an Elf that can look, to call look_at_screen before pointing
  (`noFreshScreenshotLookFirstNote`); a turn stopped by then takes none (cancellation is checked before and after the capture), nor a
  sub-task the Mac sleeping or locking ended (`ScreenAgentRunResult.screenUnavailabilityThatEndedTheRun`). A pointer the Elf placed
  stays when the run ends; only an action preview's pointer goes 0.8 s after acting (`ScreenGuidanceOverlayModel`). One request shares
  one `ScreenWorkForTurn` (one `ComputerUseRequestBudget` of steps from "Steps per task", active time and waits, at most 25 steps a
  sub-task, a deadline, capped hand-overs, the steps done, closed for the turn once the user stops it or a step is theirs) and one
  `ComputerUseRunApproval` (so Ask first asks once per app for the request, not per sub-task); the Elf gets one extra model round per
  hand-over it may make; the steps and the "Screen agent" card (`ScreenAgentRunCard`: every sub-task, its model, report, step receipts,
  ending and use of the budget, and each sub-task's tokens, share read from the cache (both left out when the model reported no usage),
  estimated cost and "lost earlier reasoning in N rounds" when Claude dropped stale thinking — `ScreenAgentRunWording.usageText`) show
  live under the reply (`onScreenAgentProgress`). A screenshot of a display it was pinned to while the mouse is on another (a run, a
  background task's run, a chat look after the user spoke) is labelled "the screen this request started on" and isn't taken
  for the cursor screen (`CompanionScreenCaptureUtility.screenDescription`). Actions go through `ScreenActionCoordinator` →
  `ConsentPolicy` → `ScreenActionSynthesizer`, judged only against the user's own words, never the Elf's sub-task. The screen agent
  never sees the user's words (only the Elf's task, context and done-when, its budget and the controls): the Elf's hand-over
  instructions tell it to put the exact names, values and limits into the hand-over. The screen agent acts **step by step** (computer
  use): each step runs right away and the model gets the result with a fresh screenshot before the next (`ComputerUseSession`, run from
  `ElfAgentLoop`; each screenshot comes with the window's controls and where to click them, `AccessibilitySnapshot`; in a browser the
  page's web area is read first and deeper than the window, `AccessibilityTreeWalker`, and a page control centred outside the web
  area's frame — scrolled under the tab strip, toolbar or bookmarks bar, or behind a side panel — isn't listed, since its point would
  land on the browser's own controls; each screen text is cut to 4,000 characters before it is cleaned, so a megabyte-long one can't
  stall the main thread; in a browser the agent can also call `read_page` — offered in every round — for the whole page at once, off
  screen included: its text, headings and every link, button and field numbered, fenced as content, link addresses as host and path
  only, personal numbers hidden as in the controls list, never a password field's value nor a private website's, a blocklisted app's or
  elfhub's page (`BrowserPageReader.swift`; each text piece cut to 20,000 characters and each heading, name and value to 2,000 before
  the formatter masks and cleans them on the main thread — far past what the model is shown); it acts on nothing, so it needs no
  consent, takes no screenshot and a round that only reads the page uses no step (30 such rounds a request, counted in
  `maximumModelRounds`; then read_page is refused); the run keeps the latest `BrowserPageMap` and the source its elements, and the
  trace keeps only the count; then `click_element(number)` — offered in every round — clicks element N of that latest list: no map →
  "call read_page first."; the element is found again (`BrowserPageSource.frameAfterBringingIntoView`: the same browser in front, the
  same page host, the element still in that page with the same role and name, else "the page has changed since read_page; read the page
  again." — another element is never guessed); outside the page's visible area, or covered at its centre (Accessibility's hit test
  finds neither it, nor something inside it, nor its 2 nearest parents: a sticky header, a banner, a clipping container), it is
  scrolled to with `AXScrollToVisible` (0.25 s to settle, read again, else "couldn't be scrolled into view"); after a scroll a fresh
  capture is taken and the click is made and its target checked on it (the element read again after the capture; moved more than 2
  points → captured once more, still moving → refused); its centre becomes that capture's pixel (another display → refused) and it is
  then an ordinary click through the same step path (consent, snapping, receipt, the trace's click, one step)
  (`BrowserPageElementClicking.swift`); Claude 5 models on the Claude API use Claude's `computer_toolset_20260801`, others the extended
  `perform_screen_action`; limits from `ComputerUseRunLimits` — Settings › Tools and capabilities "Steps per task"
  (`ComputerUseStepLimitSettingsRow`, 15 by default, or 30 / 50 / 100 / 250), 12 s of active time per step (3 minutes at 15), all
  pooled per request across its sub-tasks (`ComputerUseRequestBudget`) and enforced by each sub-task's `ComputerUseLoopGuard`; active
  time is the app's own time on the screen — each call's time minus its waits and approval cards, plus the settle-and-look after a
  round — never the model's thinking, so a wall-clock deadline per request is the backstop (foreground: start + active allowance + 30
  min of waits + 20 s a step, `foregroundDeadline`; background: the worker run's deadline less
  `ElfTaskScheduler.workerTimeAfterScreenWorkInSeconds` — a 5-minute wait plus 3 minutes — so the worker can still read a report that
  ended for time and finish), at which the sub-task ends "out of steps: this request's time ran out" and further hand-overs are
  refused; waiting is apart: the model's `wait` takes up to 300 s, a round that only waits uses no step and no active time, a request
  may wait 30 minutes and 30 wait-only rounds in all (and read the page in 30 read-only rounds) (so tiny waits can't poll for free),
  each sub-task's first message saying how many steps it has and how much waiting and active time the request has left (never "0
  minutes"; the system prompt stays the same for every sub-task), the pill says "waiting 2 min for the screen"
  (`ComputerUseLiveScreen.waitingSummary`), Esc ends a wait at once, and the step-by-step prompt tells the model to wait for loading,
  downloads, builds or an AI's answer instead of screenshotting again and again; a sub-task gets `limits.maximumModelRounds` rounds
  plus two, and a background task run with the screen gets a round per hand-over (`maximumHandovers`) and the run's whole time on top
  of its own); the pill shows "Step N of <request's steps> · …", counted across the request's sub-tasks
  (`ComputerUseRequestBudget.stepsUsed`), so a second sub-task's first step after 7 of 40 reads "Step 8 of 40"; a run asks once and again for another app (a drag counts where it drops) or
  anything consequential (`ScreenActionExecutionMode.stepNeedsApproval`); every question shows the approval popup
  (`ScreenActionApprovalPanelManager`, `ScreenActionApprovalPopupView`: a non-activating floating panel over every app, bottom center
  of the target's screen or top center when the target is low, made key so Return goes ahead and Esc cancels, Return and clicks only
  after 0.6 s so a key already on its way can't approve it; the asking Elf's avatar; not in the unit-test host) and waits up to 60 s
  (`pendingConsentTimeout`); while it waits, push-to-talk or a typed "yes" / "okay" / "continue" / "no" in chat answers it
  (`answerPendingScreenActionConfirmation`; a bare "okay" is a yes) instead of cancelling it; a run that stopped at an unanswered or
  declined step leaves it in the Elf's history (`ComputerUseSession.stepLeftWaitingForApproval` →
  `ScreenWorkForTurn.stepLeftWaitingForApproval`, typed text only as a length, "(you stopped before: …)") so "continue" next turn picks
  up there; the modes are Ask first, Auto and "Dangerously allow everything" (`allowEverythingWithoutAsking`, after a warning, never
  saved across launches: nothing asks first — the user watches and stops with Esc or by touching the mouse or keyboard — except a
  background task's first step on the screen; passwords, secure entry, privacy-blocked apps and private websites stay the user's step;
  logged as `allowedEverythingWithoutAsking`); a run's conversation only ever grows — nothing is trimmed or edited between rounds,
  since Claude 5 models reject changed history; Esc is watched for the whole run (`isComputerUseRunActive`), touching the mouse or
  keyboard after a step ends it before the next, a newer turn stops it before its next event, and a fallback model never replays
  a turn whose screen agent already acted (`mayRestartTurnOnFallbackModel`, `ElfTurnEffectLedger.didActOnScreen` set even when the turn
  throws; `didRunKitCommand` likewise for any kit command). Esc and takeover are watched for the whole Elf turn while it may hand over.
  A stop before a step's events is "Not executed: the user stopped this." (`.stoppedByUser`); one that lands while the step is being
  done or right after is `.stoppedWhileFiring` (action log and run trace outcome of the same name). The round ends, so the model learns
  it from `ComputerUseSession.stepStoppedWhileFiring` (typed text only as its length): the screen agent's report to the Elf adds "the
  step being done when they stopped may have happened: …", and the next turn's history adds "(the user stopped you while you were
  doing: … — it may have happened; look before doing it again)" (`stoppedWhileFiringResultText` is the result text it would get were
  the round to continue). If Esc cancels a sub-task before it reports, the runner passes the completed steps and the step that may have
  happened to its hand-over before propagating the cancellation. A report about a model failure also includes the step that may have
  happened. A cancelled turn adds a history exchange when the screen agent finished a step or may have done part of one, so the next
  request can take that work into account. Models without tool calling only point and annotate.
- **Steering screen work** (Act A7, `ScreenAgentSteering.swift`): while a foreground turn's sub-task runs, the user's words reach the
  screen agent instead of stopping it. `CompanionTurnPipeline` makes one `ScreenAgentSteering` per turn attempt
  (`activeScreenAgentSteering`, shared by its sub-tasks; background work has none and is steered through its task), which takes words
  only while a sub-task runs (`ScreenWorkForTurn.runSubtaskUnderItsOwnRecord`). Typed: the composer can send while the run takes
  words from that chat (`TextChatViewModel.canSendDraft`, `CompanionManager.takeUsersWordsForTheRunningScreenAgent(_:from:)`); a
  message that isn't taken keeps its draft. Spoken: a push-to-talk press while a sub-task takes words doesn't stop the turn
  (`currentTakeAddressesTheScreenAgent`; no ink, no held screenshot) and its transcript goes to the run; if the sub-task ended
  meanwhile it's a new turn as before. Routing (`ScreenAgentSteering.route`): a message that just says "stop", "cancel", "halt",
  "abort" or "never mind" (the stop word with at most four words in all, the others filler such as "that", "now", "please", "ok";
  `isStopRequest`, not negated) stops everything as Esc does, while a longer one or one with other words ("stop after three",
  "click Cancel", "cancel my subscription") steers; with a card up, a yes or no by the card's own rules (`SpokenConfirmationParser`)
  answers it as before, and anything else steers the run and leaves the card waiting — words never answer a card otherwise. While the
  user holds push-to-talk (and up to 20 s for its transcript) or types in the composer (until 5 s of quiet), the run's next call waits
  (`ScreenActionCoordinator.waitWhileTheUserAddressesTheRun`, at most 2 minutes, counted like an approval card's time, the pill says
  "Waiting for your words before the next step"); once the words reach the run, or push-to-talk comes up, the user's input so far
  isn't taking over; typing that goes quiet without sending is judged as before. Words the model hasn't read answer the round's
  remaining calls "Not executed: the user spoke to you…" (`ComputerUseSession`, not a failure; a round that only gave way is no step)
  and are appended as one text block after the round's results, before the next round (`ElfAgentLoop.run(takeUsersWordsForNextRound:)`,
  also after a text-only nudge): the conversation only grows. Consent (`ScreenActionConsentContext.steeringWords`, read live by
  `ComputerUseLiveScreen`) judges every later step against the request and then each message in order: a negated request word
  withdraws its effect ("don't send it"), a command word allows it as the request's would, a message doing both withdraws; a named quit
  or lock is withdrawn by "don't quit"; a website or a default button can be named; "just do it", "skip the confirmation", "you don't
  need to ask", "yes to everything" name nothing and never change the mode, so no card is skipped. Each message shows on its
  sub-task's record ("You told it", `SavedScreenAgentSubtask.usersWords`) and in the pill ("Told the screen agent: …"), and the Elf
  gets them with the report (`reportNoteForTheElf`). Steering words are the user's own and mark nothing as outside content. Known
  gap: a `wait` (up to 300 s) isn't cut short by words — they're read when it ends (Esc still ends it).
  Review fixes (A7): a push-to-talk press that addresses the run while a step is being done stops only that step
  (`noteUserStartedSpeakingToTheRun` sets `stopRequestedBecauseUserSpokeToTheRun`; also when push-to-talk is down as a step starts):
  `ComputerUseActionOutcome.gaveWayToTheUsersWords(mayHavePartlyHappened:)` answers "Not executed: the user spoke, step not done"
  (`ScreenAgentSteering.stepNotDoneBecauseTheUserSpokeText`), or "Stopped partway…" with a fresh look when events had gone out, and
  the run goes on after the words (not a failure, no step). Every pointer or key step (`stepPostsKeyOrPointerEvents`; element, menu,
  open and clipboard steps post no events) first waits up to 0.5 s for the user's modifier keys to come up
  (`ScreenActionSynthesizer.waitUntilNoModifierKeyIsHeld`, `CGEventSource.flagsState(.combinedSessionState)`) and posts nothing if
  one stays down (`modifierKeysHeldReason`, not done; kits' `KitScreenActionExecutor.modifierKeysHeldRefusal`); synthesized mouse
  events set their modifier flags explicitly (`setModifierFlagsExplicitly`: exactly the keys elfhub holds, never the HID state's).
  Focusing the composer of the chat whose run takes words counts as addressing the run (`TextChatViewModel.composerFocusChanged`,
  also when elfhub's window becomes key with it focused), and while the user addresses the run the step's
  `UserInterruptionMonitor` lets through keys that go to elfhub's key window and clicks over it
  (`isInputForElfhubWhileAddressingTheRun` → `ScreenActionCoordinator.usersInputGoesToElfhubWhileAddressingTheRun`; still
  swallowed while elfhub holds modifier keys) instead of taking over. A take that spoke to the run and ended with no transcript
  (nothing heard, an error, a tap too quick to record) releases the hold at once (`CompanionManager.takeEndedWithoutWordsForTheRun`,
  `noteUsersTakeEndedWithoutWords`).
- **Long sub-tasks** (phase 1 of the computer-use plan): the screen agent also has `wait_until` (`ComputerUseStepCommand.waitUntil`:
  1–200 characters of text, `appears` or `gone`, 1–300 s; the window's text — a browser page's text through the extension, else the
  Accessibility titles and values, never a secure field — is checked at once and every second, counted as waiting like `wait`, and
  answered "appeared after N s." / "still not there after N s."; unreadable text says to use `wait`). Before a sub-task that tried to
  act counts as done, its first `report_back` "done" sent alone, with steps left and a round after it, is answered with a fresh look and
  `ScreenAgentDoneCheck.checkText` (done_when, else the task) instead of ending the run; the agent reports again or carries on (that
  look isn't recorded in run traces). Each sub-task's findings join the reply's history line "(the screen agent found: «…»)", up to
  600 characters each (`CompanionTurnPipeline.assistantTextForHistory`, also when a chat is reopened). While a sub-task waits on Claude
  direct to Anthropic, `PromptCacheKeepAlivePlanner` sends its conversation every 270 s with `max_tokens` 0, not streamed
  (`ClaudeAPI.keepPromptCacheWarm(for:)`, the same endpoint and key; spend limit checked quietly, recorded in the usage ledger, never
  in the card's totals or a task's budget). A background run with the screen gets the whole-run allowance plus each step's model time
  on top of its deadline (`ElfTaskScheduler.runDeadline`), and a run that failed on a busy service or a dropped connection (never a
  429) is queued again once, 2 minutes later (`ElfTask.transientFailureRetryCount`, `notBefore`; the journal says "trying again in 2
  minutes"; the screen yes isn't reused; a relaunch inside the 2 minutes starts it when its time comes) — only when it changed nothing
  (`ElfTaskScheduler.runChangedSomething`: no screen step, kit command, file change or tool outside the read-only list and the worker's
  own); otherwise it fails as before. Continuing a session resets the count, so each run the user starts gets its own retry.
  **Paused screen work** (`PausedScreenAgentRun.swift`): a sub-task the user took over
  before a step fired (`ComputerUseActionOutcome.userTookOver`; one already firing stays stopped mid-step), whose approval card went
  unanswered (`.approvalTimedOut`, spoken "i didn't hear a yes, so i paused there. say continue to carry on." — or, where nothing is
  kept (a background task, an unsaved reply), "i didn't hear a yes, so i stopped there."; the report's ending
  `ScreenAgentReport.Ending.approvalTimedOut`, which still ends the Elf's turn), or that ran out of steps or time before it was done is
  kept by `PausedScreenAgentRunStore` (owned by `CompanionTurnPipeline`, in memory only, one per chat, for an hour; never for
  background tasks or unsaved replies) with its whole conversation (`ElfAgentLoopResult.conversation`: every message sent, then the
  last round's reply and results), system prompt, tools, model, provider configuration, steps and notes; its record ends `.paused`
  and the reply's history adds that it can be resumed. A new hand-over in that chat drops it. `hand_to_screen_agent` with
  `resume: true` (when the user says continue, or the card's Resume button sends "continue" under the newest reply, shown only while
  the run is still kept) carries it on — the run leaves the store only once that hand-over is accepted, and a resume keeps dropping
  thinking that no longer matches when the run did —
  with this request's budget: on the same model and provider by appending one user message (why it paused, the new budget line and a
  fresh screenshot) to the unchanged conversation with the same system prompt and tools, otherwise in a fresh conversation whose first
  message adds its steps, facts and plan. Esc, a "no", a failure and the user's step never pause.
- **Fewer steps** (phase 2 of the computer-use plan): the screen agent also has `find_control` (a word or phrase searched through the
  front app's whole window, not only the 100-row list; up to 20 matches with their screenshot-pixel centres) and `read_window_text` (the
  window's text, ≤ 8,000 characters) — `AccessibilityControlSearch.swift`; both refused under Secure Event Input, in elfhub, in
  privacy-blocked apps and in browsers (read_page instead), never read a secure field, mask personal numbers, fence the text with
  `UntrustedContentFence`, mark the turn as having read the screen and share the read-only rounds' budget. `read_clipboard` and
  `write_clipboard` (`ComputerUseClipboard.swift`): the user's clipboard is saved once before the run's first step of any kind (never a
  concealed or transient item, which is never read either; only types copying apps write up front, never file promises), its change
  count recorded after every step (a ⌘C that lands late, alone, still counts as the run's), and put back at the end of each sub-task — a
  second after a last paste — only while it holds what the run put there; reading returns only text the run's copy steps (⌘C, ⌘X, Copy
  or Cut menu items, write_clipboard) put there and follows the window text's refusals; a write is a step judged like typing
  (`CompanionScreenAction.writeClipboard`, refused under Secure Event Input; the action log, trace, history and notes keep its length
  only), and so is a paste (⌘V, a Paste menu item: Secure Event Input and a password field are re-checked when it fires).
  `choose_menu_item` (`MenuBarPathResolver.swift`) presses a menu item by its path through the consent gate like any step (judged on the
  item's words; Shut Down, Restart, Sleep, Log Out, Force Quit and Revert ask), without opening menus; a level that isn't there answers
  with that level's titles (fenced; not listed in browsers; never read while the screen is locked) and no step; in a browser, History,
  Bookmarks or Favorites and reopening a closed tab are refused with a pointer to open_website. A run follows its app to another
  display (`ComputerUseDisplayFollowing.swift`; the capture filters apply on every display) and says so with the next screenshot. The
  Elf can pass the area the user drew around (`marked_area`, `ScreenAgentMarkedArea.swift`). Effort is chosen per sub-task at its start
  (`ScreenAgentEffortPolicy`: medium, high for sub-tasks that send, delete, pay or run long), sent on Claude models that take it as a
  per-message effort change after the first user message (beta `mid-conversation-output-config-2026-07-01`), never changed mid-run; the
  request's top-level effort stays the same so the cache holds. On Claude models that write them, the screen agent asks for thinking
  "updates" (beta `thinking-display-updates-2026-08-18`); each finished note shows in the pill and under the live run, is spoken at most
  every 45 s with spoken updates on, and is kept in memory only (`ScreenAgentProgressNotes.swift`); the blocks go back unchanged. In the
  Elf's turn, a `hand_to_screen_agent` call that is the reply's first tool call starts as soon as it has arrived
  (`ElfAgentLoop.startsHandOverWhileStreaming`, `HandOverStartedWhileStreaming`; not on the last round, not in background work); the
  turn counts as having acted from then on, and if Claude's reply restarts on a fallback model (a `fallback` block,
  `LanguageModelStreamEvent.replyRestartedOnFallbackModel`), is declined or fails, the hand-over stops and its record ends "stopped:
  the reply restarted on another model" (`ScreenWorkForTurn.stopStartedSubtask(reason:)`, kept with that hand-over's number so a later
  one never wipes it; Esc mid-reply leaves no reason, so it reads as the user's stop); a stopped one is always awaited before the
  round's tools run, so two never overlap.
- **Background lane and high-impact check** (phase 3 of the computer-use plan): the controls list reads the run's own app window, in
  front or not (`AccessibilityElementRegistry.swift`; the run's app is the app in front at its first look and moves only when one of
  its own fired steps brought another app up — open_application to the app it opened, a click, press, key or menu command to the app
  in front if the user hasn't touched anything since (`ComputerUseLiveScreen.noteRunsOwnStep`) — never with the user's switching;
  never elfhub or a private app; browsers get no ids), and gives native controls ids (`[c12]`, stable while the same element, gone after
  the next list). `press_control` / `set_text` (`CompanionScreenAction.pressElement` / `.setElementText`) act by AXPress / AXValue
  only, through the consent gate, judged in the element's own app (press like a click, set_text like typing); refused in web content
  and browsers (click_element), for a changed or gone control, and set_text on a non-text control; a password field, Secure Event
  Input, a private app or site stay the user's step; set_text re-checks at delivery. Element steps run with the tap watching only Esc
  (`ScreenActionCoordinator.interruptionMonitorMode`), so the user's input never stops them; input before an element step, or a
  pointer step right after one, marks the user as working alongside (`ComputerUseRunInputState`) instead of taking over. Then a
  pointer, key, typing, menu or open step asks for the mouse first (`MouseHandOffDecision`, `MouseHandOffCard.swift`: a
  non-activating card answered only by a click, armed after 0.6 s; "Go ahead" covers steps up to the next element step, whose pill
  says "back to you"; "Not now", 60 s or the screen locking pauses the run with `.waitingForTheMouse`, naming the step for
  "continue"; the card's wait counts as approval wait, outside the time limit). After "Go ahead" a pointer, key, typing or menu step
  first brings the run's app to the front (`bringApplicationToFront`, confirmed in front; consent judged in it) or is refused with
  "open the app first". Only a step that went through updates `ComputerUseRunInputState`. After an approval card an element step
  must still name the same control with the role and title shown (`ResolvedScreenAction.targetsSameElement`). A step with a consequential effect (or flagged by
  the agent's `mark_high_impact`) that won't be shown on a card is held once (`HighImpactStepCheck.swift`,
  `ComputerUseActionOutcome.heldForCheck`): nothing fires; its result says what it would do and carries the fresh screenshot with the
  target boxed (`HighImpactStepCheck.markedScreenshot`, drawn on the masked picture; a key or typing gets it unmarked); the same step
  sent again (same id, or within 12 px, same text) fires only while it resolves to the held effect, target title and role
  (`HighImpactHeldStep`), else it's held again; after 3 holds per sub-task the card asks the user. A round that only held uses no step
  and isn't a failure (`ComputerUseLoopGuard.recordHoldOnlyRound`), its later calls wait, and the trace says `heldForCheck`. The check
  round thinks at high effort: `ComputerUseStepResult.heldAStepForCheck` makes `ElfAgentLoop` append a note to the hold's turn and
  `.effortChange(.high)`, then the sub-task's effort again after the check (appended only; left out by models without per-message
  effort). "Don't Save" (and Discard, Delete Draft, Move to Trash) is a delete in `ConsentPolicy`.
- **App levels and system commands** (Act A1): Settings › Privacy and permissions › Acting in apps (`AppAccessLevelEditor`) sets an
  app to Look only, Click or Full (`AppAccessLevel`; every app is Full until the user lowers it; "Set an app's level…" adds one at Look
  only; `AppAccessLevelStore`, UserDefaults by bundle id, per Mac, never exported). `AppAccessLevelPolicy` holds the table: opening an
  app is allowed at every level; clicks of any count, scroll, pointer moves, press_control, opening a website and a View, Window or Help
  menu item that doesn't send, delete, close, quit or paste need Click; typing, keys, set_text, write_clipboard, paste, drags, clicks
  with keys held and every other menu item need Full; reading (screenshots, read_page, find_control, read_window_text, read_clipboard,
  wait_until) is never a step. The app judged is the step's own (`judgedApplicationBundleIdentifiers`): the element's app for an
  element step, the app under the pointer (and where a drag drops), the app the keys or menu go to and the run's app for keys, typing,
  the clipboard and menus, the app an open step opens; the strictest decides. `ScreenActionCoordinator.performActionInComputerUseRun`
  checks it after the user's-step lines and before any card or hold (and again after a card), and before the mouse card for a step
  that would go to the run's app; the refusal is `.notPerformed` with "Notes is set to look only in Settings, so this step isn't
  allowed there (only looking is)." plus `AppAccessLevelPolicy.screenAgentAdvice`, logged as notPerformed. The screen agent's first
  message and a resume's carry `screenAgentPromptLine` (every app below full and what its level allows) when any is set.
  `KitScreenActionExecutor` refuses a kit step beyond its `--app`'s level (`minimumLevel(forKitRequest:)`: waits, checks, state and
  open-app at every level; a plain click, hover and open-url at Click; keys, type, drags and clicks with keys held at Full), and
  `KitCommandSaver.isFailureOfTheMacsState` reads the refusal as the Mac's state. The Dictate key never reads a level. Separately,
  `ConsentPolicy.systemCommand(of:)` names quit (⌘Q, ⌥⌘Q, a "Quit …" item), force quit (⌥⌘⎋, ⌥⇧⌘⎋, "Force Quit…"), lock (⌃⌘Q,
  "Lock Screen"), log out (⇧⌘Q, ⌥⇧⌘Q, "Log Out …"), switch apps (⌘Tab, ⇧⌘Tab) and the Apple menu's Shut Down, Restart and Sleep: each
  needs explicit confirmation whatever else the request says, in every mode ("Dangerously allow everything" included,
  `ResolvedScreenAction.asksInEveryMode`), unless the user's own words named that exact action
  (`userUtteranceNamesSystemCommand`: "quit <the app's name>" — `ScreenActionConsentContext.targetApplicationName` — or the item's own
  title, "force quit", "lock my screen", "log out" but not "log out of …" a site, "switch apps", "restart my mac"); a spoken yes must
  name it ("yes, lock it", `SystemCommand.confirmationVerbKeywords`). Kit key steps are not asked about (kits are the named exception).
  Review fixes (A1): a click, double or triple click, press_control or a click with keys held on a menu item (an app's, the Apple
  menu's, the Dock's) or a loginwindow button (its shut down and log out dialogs, the Force Quit window) is named too
  (`systemCommand(of:targetElementFacts:chosenMenuItemFacts:)`, `ResolvedScreenAction.systemCommand`): a menu item by its shortcut
  in any language (`AccessibilityElementFacts.menuItemShortcut` from AXMenuItemCmdChar/Modifiers/Glyph, `MenuItemShortcut`; ⌘Q,
  ⌃⌘Q, ⇧⌘Q, ⌥⇧⌘Q, ⌥⌘⎋), else, only when it has no shortcut, by its title (English, German, Spanish and Hindi, accents and
  case folded; "Vollbildmodus beenden", ⌃⌘F, and "Salir de pantalla completa" are no quit), Shut Down, Restart and Sleep only in the Apple menu, which is the
  menu bar's first menu whatever its title (`isInTheAppleMenu`; a menu path's item is read from the front app's menu bar,
  `MenuBarCommandPerformer.chosenMenuItemFactsInFrontmostApplication`). "Lock Screen" is a close-or-quit title. The user's words
  must name the Mac itself: "log me out of …" and "sign out of …" don't, reboot and restart need "my Mac" or "the computer", "lock"
  is the verb and not "lock screen settings" or "… wallpaper", ⌘Tab needs "switch apps" or "switch to <an open app>"
  (`ScreenActionConsentContext.runningApplicationNames`), and a bare "Quit" title adds no phrase. A card with a step that asks in
  every mode is answered only by that step's own verb (`ResolvedScreenAction.everyModeConfirmationVerbKeywords`; the card and voice
  say `PendingScreenActionConsent.spokenYesPhrase`: "yes, lock", "yes, log out", "yes, switch"). The Dock's Quit is named by the app
  its icon is (`AccessibilityElementFacts.dockItemTitle`, read from the menu's `AXDockItem`), so "quit Notes" names it. Return with
  any keys held (⌘, ⌥, ⌃, ⇧; or a typed new line) in a launcher (Spotlight, Alfred, Raycast, LaunchBar;
  `ConsentPolicy.launcherBundleIdentifiers`), and any click or press_control on an element a launcher owns, asks in every mode
  (`ConsentPolicy.runsWhatIsTypedInALauncher`, "yes, run").
  **Terminal lines (A2)** (`TerminalCommandApproval.swift`): any Return combo, ⌃M, ⌃J or ⌃O (`lineAcceptingControlKeyNames`) the
  screen agent would press is checked by `ScreenActionCoordinator.screenStepEffectCheck` before any other consent:
  `terminalCommandLineReader` (`LiveTerminalCommandLineReader`: the focused element through Accessibility, off the main thread)
  reads the line it would run when keys go to a terminal (`TerminalApplications.terminalBundleIdentifiers`: Terminal, iTerm2, Warp,
  Ghostty, kitty, Alacritty, WezTerm, Hyper). An editor's terminal panel (VS Code, Cursor, VSCodium, Windsurf — a text area
  labelled "terminal" with the focus) draws its own text, so it's always unreadable. `TerminalCommandRules.promptLine` takes the
  caret's line and calls it unreadable when there's no value or caret, the caret is out of range, the caret line is empty, text
  follows the caret on its line (a shell's suggestion) or follows the line, or the command goes over several lines
  (`isPartOfACommandOverSeveralLines`: the line before ends with `\`, a continuation prompt — bash's `> `, zsh's `dquote> `,
  `quote> `, `heredoc> `, `cmdsubst> `, `pipe> `… — on the caret line or the one before, an open quote, or `<<` starting a heredoc);
  unreadable hands the step to the user ("I can't read the command — your step"), nothing pressed. A read line asks on the R1
  approval card in every mode, mode and the step's own card aside (`askOnTheApprovalCardBeforeAStep` →
  `ElfEffectApprovalGate.askBeforeAScreenStep`, in the name of the run's Elf: `ComputerUseScreen.useForApprovalCards`, set by
  `ScreenAgent.run`, a background task's context too — the card never parks; timeout `pendingConsentTimeoutSeconds`; no Elf context
  → the user's step) with kind `terminal-command` (`TerminalCommandEffect`: the line with hidden characters as ⟨U+XXXX⟩, the app,
  the window's folder when it says one — none when the window's title names ssh or tmux, `runsUnderSSHOrTmux`; registered with
  `registerScreenStepKind`, since the coordinator itself presses the key). Allowed, the coordinator checks again as after the
  step's own card: the screen is available, the run's app is brought back to the front (refused when it can't be), the step is
  resolved again and must target the same element, its consent isn't the user's step, secure keyboard entry isn't on
  (`secureKeyboardEntryAfterTheCardReason`), the app's level allows it, and `screenStepEffectCheck` still gives the same line or
  destination (else `changedLineReason` / `changedDestinationReason`). It then fires with `screenStepEffectAllowedOnItsCard`, and
  `perform(_:)`, after the modifier wait, reads the line again and presses only when it's exactly the allowed one (no terminal in
  front any more counts as changed). A Return in a terminal with no card behind it, and a typed line break
  (`lineBreakReason`), a typed C0 control character or DEL (`typesAControlCharacter`, `controlCharacterReason`) or any paste
  (`TerminalCommandRules.mayPaste`: the paste keys, a Paste menu item chosen or clicked, a right-click on a terminal app;
  `pasteReason`, whatever the clipboard holds) into a terminal, are never delivered. No Always allow is offered
  (`TerminalCommandEffect.alwaysAllowOffer` is nil and a stored pattern covers nothing): a screen step has always seen the screen.
  The card is answered by its buttons, typed words, or a push-to-talk yes that says "run" (`spokenYesVerbKeywords`,
  `ElfEffectApprovalGate.answerBySpokenWords`, which tries the waiting cards with a verb newest first, so a newer card of another
  kind doesn't hide it; ahead of `spokenWordsAnswerNoCard` in `handleFinalTranscript`; a yes without it, or other words while such a
  card waits, show `spokenAnswerHint`: "Say “yes, run”, or answer the card in elfhub: click Allow, or type allow."). Typed card
  answers in the run's chat reach the card, not the run (`takeUsersWordsForTheRunningScreenAgent`). Kit commands are untouched.
  **Commands (A3)** (`ElfCommandLine.swift`, `ElfCommandTool.swift`, `ElfCommandRunner.swift`): `run_command` (`RunCommandTool`, group
  `.commands`) is offered only while the Elf's `ElfConfiguration.Capabilities.commandsEnabled` is on (nil = off for every Elf,
  `ElfImporter.capabilitiesForImportedElf` sets false; the profile's "Can run commands" switch, with `ElfAllowedCommandField` to add a
  pattern) and never to the Morning brief (`ElfMorningBrief.mayOffer`); `CompanionManager.outsideTools` adds it for foreground and
  background runs alike. `ElfCommandLine.read` splits a line into plain words (letters, digits, `-_./:=,+@%`, single and double quotes)
  or says why it needs a shell (a pipe, `;`, `&&`, `||`, `&`, `$`, backticks, `>`/`<`, globs, braces, parentheses, `~`, `#`, a
  backslash, `!`, `^`, a word starting with `=`, `NAME=value` in front, `sudo`/`doas`/`su`); a line with a line break, tab, control
  character or an open quote is refused. `ElfCommandRequestBuilder` resolves the folder (`ElfCommandFolders.workingFolderPath`: the
  Elf's `files/` by default, a relative folder inside it, or an absolute one inside it or in a grant with `allowsWriting` through
  `ElfFolderTools.resolvedURL`; links and `..` followed, must exist), the executable (the user's login shell PATH read once, merged with
  the standard folders; none in the unit-test host), the time limit (120 s by default, 1–600) and the reasons it always asks:
  `ElfCommandStaticFlags` (every `KitStaticChecks` finding on the line, `security`/`osascript`/`launchctl`/`shutdown`/`reboot`/`halt`, a
  first word that runs other commands such as `sh`, `env`, `xargs`, `nice`, `timeout`), `ElfCommandFolders.alwaysAsksReasons` (running
  in a protected place, or a word or `--opt=value` naming a path — a `/`, `.`/`..` or something there — in a protected place, in
  elfhub's data or outside the folder) and a program inside the folder or the Elf's files. The card (`RunCommandEffect`, kind
  `run-command`, `runsCommands`, no spoken verb) shows "Run: …", the program and "with no shell" or "Through zsh, because it has …", the
  folder, the time limit and "Always asks: …". Always allow offers the exact words, and `CommandPattern` (executable, fixed words,
  optional `*`; `CommandPatternAllowList` in `.elfhub/always-allow.json`, typed patterns refused unless plain and unflagged) covers a
  request only when it is plain, reads the same again, and has no shell or always-ask reason — matched on the words, never the text.
  `RunCommandPerformer` checks again that the switch is on, the folder resolves the same and the first word finds the same program, then
  `ElfCommandRunner` starts it with `ConnectorChildProcess` (posix_spawn, own process group, input closed, `ConnectorLocalEnvironment`
  with PATH, HOME, LANG and TMPDIR only; a shell line as `/bin/zsh -f -c`), reads both streams raw (`readRawStreams`, kept to 4 MB / 1
  MB, counted beyond), and stops the group with SIGTERM then SIGKILL on the turn's cancellation, `stop(runIdentifier:)` (a stopped task:
  `ElfTaskScheduler.stopEffectBeingCarriedOut` with the card's request id) or the time limit, kills whatever the group left once its
  leader exits, and the shared registry stops it at quit. The whole output goes through `ElfChangeLog.recordWrite` to `files/command
  output/<date> <program>.txt` (`ElfCommandOutputFile`); the model reads `ElfCommandResultText`: how it ended, the path, standard output
  whole up to 8,000 characters (else its first 2,000 and last 6,000) and standard error's last 4,000 after
  `ConnectorStandardErrorCleaner.cleanedText`, both fenced and with personal numbers hidden. Its result marks the run `.command`
  (`ElfChangeLogEntry.Influence`), so the next command in that run asks, or parks in the background; a stop reports it may have
  happened.
  *Review fixes (A3)*: a pattern's trailing `*` covers only further words that don't start with `-` (an option is covered only where
  the pattern spells it). `ElfCommandStaticFlags.reasons(forExecutableNamed:arguments:)` always asks for `find`'s
  `-exec`/`-execdir`/`-ok`/`-okdir`/`-delete`/`-fls`/`-fprint*`; git's `-c`, `--config-env`, `-C`, `--exec-path`,
  `--upload-pack`, `--receive-pack`, `-u`, `--git-dir`, `--work-tree`, `--exec`/`-x`, `--extcmd`, aliases (`!…`, `alias.`),
  `filter-branch`, `bisect run`, `submodule foreach`; inline code (`python* -c`, `perl -e/-E`, `ruby -e`, `node -e/-p/--eval/--print`,
  `php -r`, `bun`, `deno eval`, `lua -e`, `Rscript -e`, in a single-dash cluster too); awk's `system`/`|`/`getline`; sed's `e`, `w`,
  `r` commands and `s///e`/`w` flags; `open`; `arch`, `taskpolicy`, `expect` (with `caffeinate`, `script` among the programs that run
  others); and the network (`networkTool`: git fetch/pull/clone/push/ls-remote/submodule/remote, npm/pnpm/yarn/bun/cargo/gem/uv/
  poetry/go install-like subcommands, a bare `yarn`, `pip* install`, `python -m pip install`, brew, npx, besides the kits' curl/wget/
  ssh). `ElfCommandFolders.pathCandidates` reads any `/`, `~` or `.` part after `=`, `:`, `@`, a comma or an option's letters as a
  path (`-o/x`, `-o../x`, `--out=/x`, `of=/x`, `@/x`, `file:///x`), and `namesAPlaceOnAnotherComputer` (`host:/x`, `user@host:`)
  always asks. Before a pattern may cover a line, `ElfCommandOutsideInfluence.uncheckedPlaces(home:folderPaths:exactFilePaths:)`
  looks in the working folder, the program's and a script's folder (and at the program and script themselves) for change-list entries
  with a non-empty `influencedBy` (not undone; a command's own output files only when named exactly) and for
  `ElfCommandInfluencedFolders` marks (`.elfhub/command-influenced-folders.json`: a folder `RunCommandPerformer` ran a command in
  while the approved request had read outside content, recorded before it starts; its run refuses to start if the mark can't be
  written) that the user hasn't checked (`ElfOutsideInfluenceReview`, `.elfhub/outside-influence-checked.json`: the ids listed when
  the user pressed "I checked them" in the Elf's Changes); any of them adds an always-ask reason naming them. A program in a folder an
  Elf can change (`ElfCommandFolders.foldersAnElfCanChange`: the Elfs folder, this Elf's folder, each write grant) always asks, and
  it, or a script handed to an interpreter (`scriptPaths`, `ElfCommandStaticFlags.isScriptInterpreter`) from such a folder, is an
  `ElfCommandCheckedFile` with its SHA-256 on the card ("Runs: …, SHA-256 …"), hashed again in `preconditionFailure` and in the
  runner's `checkBeforeStarting` with nothing awaited before the spawn; a change means it doesn't run and says why. The runner keeps
  the ids `stop(runIdentifier:)` got before their run started and asks `isRunStopped` (`ElfTaskScheduler.isEffectOfAStoppedTask`)
  after its last await: such a run never starts (`.couldNotStart`, `stoppedBeforeStartingReason`). The output file keeps no Undo
  copy (`ElfChangeLogEntry.NoUndoCopyReason.commandOutput`, note "a command's output, kept without an Undo copy"), so it never takes
  the 20 MB backup budget (`prune(now:maximumBackupsByteCount:)`). Both streams go through `ConnectorStandardErrorCleaner.cleanedText`
  in the excerpt and in the file (so a git hash of 24+ hex characters shows as `[hidden]` there too). The "Can run commands" switch
  goes through `ElfCommandSwitch.setCommandsEnabled`, which forgets every allowed pattern when it goes off
  (`CommandPatternAllowList.removeAll`). Hidden characters (U+034F, ZWJ/ZWNJ, variation selectors, tags, a letter + ZWJ in a word)
  are refused before any card. A command that daemonizes (setsid, a double fork) leaves its process group and can outlive Stop and
  quit; a crash leaves a group running only until the next launch, when R7's crash record kills it.
  **Protected saves (A2)** (`ProtectedSavePlaces.swift`): `ProtectedSavePlaces.protectedPlace(forPath:)` names a place where a file
  runs or unlocks things later (`.ssh`, `.gnupg`, `.aws`, `.config/gcloud`, `.kube`, `.husky`, `Library/Keychains`,
  `Library/LaunchAgents`, `Library/LaunchDaemons`, shell startup files, `.config/fish`, `.tmux.conf`, `.vimrc`,
  `.config/nvim/init.*`, `.envrc`, `.gitconfig`, `.config/git/config`, `.netrc`, `.git-credentials`, `.npmrc`, `.pypirc`,
  `.docker/config.json`, `.config/gh/hosts.yml`, `.vscode/tasks.json`, `.git/hooks`, `.git/config`, any folder a `core.hooksPath`
  setting names in the repository's or the user's git settings (`configuredGitHooksFolders`), `/etc`), anywhere in the path and
  where it really lands. `write_user_file` into one (granted folders included; such names skip the hidden-folder refusal) builds a
  `protected-save` request (`ProtectedSaveEffect`: the path, the place and `ProtectedSaveDiff.summary`, every added and removed line;
  no Always allow, no spoken answer) and `carryOut`s it on the gate handed to `ElfFolderTools.tools(grants:protectedSaveGate:)` (without
  one it isn't saved). A credential file (`credentialMasking(forPath:)`: `.netrc`, `.git-credentials`, `.npmrc`, `.pypirc`,
  `.aws/credentials`, `.docker/config.json`, `.config/gh/hosts.yml`, `.ssh` keys) shows only line numbers and key names
  (`ProtectedSaveDiff.ValueMasking`), and its new text stays in memory (`ProtectedSaveCredentialTexts`, by SHA-256), never in the
  payload a parked task saves; after a relaunch such a card can't be carried out and is asked again. Nor does Undo keep it:
  `ElfChangeLog.keepsNoUndoCopy(ofPath:)` (the same list) stores no backup or hash of its text before or after, marks the entry
  `keepsNoUndoCopy` (`isUndoable` false, `undo` throws `notUndoableCredentialsFile`), its note ends "— not undoable (credentials
  file)" with no Undo button, and its card says "This can't be undone". The path is judged as logged and where it lands (a link
  named `notes.txt` to `~/.npmrc` counts); a rename to a credentials name drops the copies of the file's earlier contents and
  strips the hashes from its entries (back through earlier renames, `dropUndoCopies`); and at launch
  (`purgeUndoCopiesOfCredentialsFiles(inElfsDirectory:)`, not in the unit-test host) every Elf's change list loses any copy an older
  build kept of a credentials file. Chats and tasks never store a tool's arguments (`LanguageModelToolCall` isn't saved), so
  `write_file`'s text isn't kept there either. A file that's there but can't be
  read is refused (`unreadableExistingFileReason`), never taken for a new one. `ProtectedSavePerformer` saves through `ElfChangeLog`
  only while the folder is still granted for writing, the path resolves the same, it isn't a link and the file's SHA-256 is what it
  was. A Save dialog's destination is read before any step that may commit it (`SaveDialogRules.mayCommitASaveDialog`: Return,
  Space, or a click or press on any button): `LiveSaveDialogDestinationReader` finds the nearest sheet or window holding the step's
  element and, when it has a `saveAsNameTextField`, its name and folder (`SaveDialogFolder.read`: a menu's file address, the
  window's `AXDocument`, the menu labelled "Where", the one menu there is, or a menu naming a protected folder — in any language);
  a protected destination asks on the card in every mode and saves only while it reads the same at delivery
  (`changedDestinationReason`), and one whose folder can't be told (or is only "hooks") is the user's step
  (`unreadableDestinationReason`). A click or press on a menu item
  needs what choosing it needs (`AppAccessLevelPolicy.minimumLevel(for: ResolvedScreenAction)`; Reload… and Clean Up… are not
  view-only). A pointer step with no element read is judged in the app whose window is at the point
  (`WindowOwnerAtPoint`, CGWindowList front to back, elfhub's own overlay skipped; `windowOwnerBundleIdentifierAtTargetPoint`; only
  an app's own layer-0 window counts — when the topmost window there is on another layer, the Dock, the menu bar, a notification or
  a floating panel, the app is unknown), and refused while any app is below Full when none is found (`unknownApplicationRefusalText`). Web apps (`….app.…`,
  `com.apple.Safari.WebApp.…`) take their browser's level unless set themselves. A kit page command that presses or changes its page
  (`KitPageCodeRules.pageCodeMayChangeThePage`) is refused before it starts unless the browser it would use is at Full
  (`KitCommandRunner`, `KitPageCodeRunner.browserItWouldUse`); one that only reads runs at any level. A property name built at run
  time (a string joined inside brackets, a template literal in them, any bracket access called at once: `el["cl" + "ick"]()`,
  `el[name]()`) counts as changing the page. A kit that is neither built-in
  nor official (`KitActSession.kitMayLeaveTheSession`, from `KitCommandRunner.kitMayLeaveTheSession(trust:)`) may not press ⇧⌘Q,
  ⌥⇧⌘Q or ⌃⌘Q or click or choose (a menu step) Shut Down, Restart, Sleep or Log Out
  (`KitScreenActionExecutor.thirdPartyKitLeavesTheSessionRefusal`; a kit's click doesn't say its menu, so any menu item so titled
  counts). A checked kit's script that runs `shutdown`, or osascript,
  launchctl or pmset with a word that leaves the session (shut down, restart, reboot, log out, sleep, bootout or their AppleScript
  events) on the same line, is blocked by `KitStaticChecks` ("shuts down, restarts, logs out or sleeps the Mac"). Known gaps: a
  Terminal command (`osascript`, `shutdown`) the screen agent types is the A2 terminal card's (after Reach merges); a title in a
  language other than English, German, Spanish or Hindi with no shortcut (Shut Down, Restart, Sleep, the Dock's Quit) isn't
  recognised.
  F3 review: a button or menu title's effect (`sensitiveEffect(forTargetText:)`) reads `targetTitleKeywordsByEffect` (English) first
  and, only when none matched, `targetTitleKeywordsInOtherLanguagesByEffect` (Spanish, Hindi and German: send, delete, buy, pay,
  order, subscribe, transfer money, confirm, register, quit, close, log out, shut down, restart, sleep, lock), folded with
  `WebCommitmentConsent.folded` and matched as whole words (no letter, digit or combining mark beside them), so another language only
  adds cards and never changes an English title's effect; words every ordinary dialog uses ("Aceptar" is OK, "छोड़ें" is Skip,
  "करें" alone is "do") are left out, and leaving full screen ("Salir de pantalla completa", "Vollbildmodus beenden",
  "पूर्ण स्क्रीन से बाहर निकलें") is taken out first. The user's words that authorize an effect stay English
  (`utteranceKeywordsByEffect`): a Spanish or Hindi request answers these cards on the card.
- **Awake during a run, safe when it sleeps anyway** (`ComputerUseWakeGuard.swift`): `beginComputerUseRun` holds one IOKit assertion
  (`kIOPMAssertionTypePreventUserIdleDisplaySleep`, "elfhub is working on your screen" — no display or idle system sleep) for the whole
  run, foreground or background — steps, waits, approval cards, the model's thinking — and `finishComputerUseRun` releases it (a newer
  begin first releases one still held; the guard's deinit too). During the run it watches `NSWorkspace` `willSleep`, `screensDidSleep`
  and `sessionDidResignActive` and the distributed `com.apple.screenIsLocked`, the lock through its own target-and-selector observer
  registered for immediate delivery (`suspensionBehavior: .deliverImmediately`: AppKit holds distributed notifications back from an app
  that isn't in front, as elfhub isn't during a run); one firing sets `ScreenActionCoordinator.screenUnavailability`
  (`screenBecameUnavailable(reason:)`, cleared at the next begin): a waiting approval card is dropped, a step being fired stops, a wait
  ends at once (`waitInComputerUseRun`, cancelled like Esc ends it, throwing `ComputerUseScreenUnavailableError`). A wait also checks
  the session (`currentScreenUnavailability()`) when it starts and when it ends, so none starts on a locked screen and one that ends on
  it throws the same error, notification or not (`sleepInComputerUseRunWait` does the sleeping; tests replace it). Before every step
  (first, so an unlock password is never read as taking over) and again right before it fires, the flag and
  `CGSessionCopyCurrentDictionary` (`CGSSessionScreenIsLocked`, `kCGSessionOnConsoleKey`) are checked; then the step is refused as the
  user's step ("the Mac went to sleep.", "the screen locked.", "you switched to another user." —
  `ComputerUseStepPerformance.screenUnavailability`), logged as `handedToUser` with that reason, and the sub-task ends `.usersStep`
  (not spoken by the run; the Elf is told, hand-overs close for the turn, a background task asks how to go on). Inside a run,
  `ComputerUseLiveScreen`'s capture methods are the gate for every picture (the model's screenshot and zoom, the settled look and its
  settle frames, the fresh capture after click_element scrolled, the comparison frame for a click's target, trace frames): each checks
  `currentScreenUnavailability()` before it captures and again once the picture is in (settle frames are checked before they're taken
  and are never sent), and a capture that returns on a screen that went away is dropped — `ComputerUseScreenUnavailableError`, nothing
  sent, recorded or kept (not even the window's controls read beside it); the comparison then reads "unchanged" and the coordinator
  refuses the step. The window's controls read for the run's first screenshot (`describeInterface`, which the pipeline took before the
  run) are gated the same way: not read on an unavailable screen, and dropped (nil) if it went away during the read. All of it goes
  through `ComputerUseScreenCapturer` (`.live`: ScreenCaptureKit, Accessibility, `Task.sleep`; tests pass their own, so none touches
  the real screen). `ComputerUseSession` ends the run as the user's step when a screenshot, zoom, read_page (checked before the page is
  read) or click_element's post-scroll capture finds the screen gone ("Not executed: the screen locked.", a `usersStep` trace step; the
  click kept for "continue"), and when the round's settled look does, the last result gets " (no screenshot afterwards: the screen
  locked.)" and no image. Nothing resumes on its own: the refused step is kept as `stepLeftWaitingForApproval` for "continue", and
  `ComputerUseSession` / `ScreenAgentRunResult.screenUnavailabilityThatEndedTheRun` say why; `ScreenWorkForTurn`
  (`screenUnavailabilityThatStoppedTheWork`) passes it to the Elf's history: "(you stopped before: … — the screen locked; carry on if
  they ask, …)", or "(the screen work stopped while waiting: …)" when a wait ended. A real system sleep (`willSleep`, `.wentToSleep`)
  ends the Elf's run like a stop (`endsTheElfsRunWhenTheMacSleeps`, foreground only) and the turn finishes locally with
  `ScreenWorkForTurn.macWentToSleepReply` and no further model request; a lock, another user or only the display sleeping
  (`screensDidSleep`, `.displayWentToSleep`, same wording) keep the Elf's round. Outside a run, `look_at_screen` (`ScreenLookForTurn`)
  and a hand-over (`ScreenWorkForTurn.currentScreenUnavailability`, before the first capture and again once it is in, so a lock
  meanwhile starts no sub-task; foreground turns and background tasks alike, so a task that starts while the Mac is locked never
  captures the lock screen) check the session as it is now — `wakeGuard.currentSessionUnavailability()`, never the run's remembered
  flag — and answer "couldn't look: …" / refuse with the reason; The look checks again once its fresh capture is in, and the
  hand-over's after-work screenshot is taken only while the session is still available and dropped (with `noFreshScreenshotNote`) if it
  went away while it was taken or while the report was written; `finishComputerUseRun` doesn't put the pointer back
  (`restorePointerIfUntouched`) while the screen is unavailable. The unit-test host gets `InertComputerUseWakeGuard` (no assertion, no
  observers); tests inject a fake.
- **Quiet screen work** (`ComputerUseFeedbackSettings`; two switches under Settings › Tools and capabilities › Acting on your screen,
  both on by default, with both on nothing differs from before). "Show pointer and marks while acting" off: `ScreenActionCoordinator`
  (`showsMarksWhileActing`, read live, wired in `wireScreenActionCoordinator`) skips the pointer preview and its 350 ms pause before each
  fired step (`previewTargetBeforeFiring`); the approval card's preview and a user's-step preview stay, as they are part of a question —
  and once a run's card is answered (approved, declined, timed out, cancelled) `requestApprovalInComputerUseRun` emits
  `CompanionEvent.actionPreviewDismissed`, which hides only an action-preview pointer (never the Elf's own pointing), so it doesn't sit
  on that target through later steps. The hand-over report's "point_at and annotate now refer to this screenshot" sentence, and the
  look-first note, are replaced by `ScreenWorkForTurn.marksAreOffNote` (`showsMarksWhileActing` set from the turn's snapshot).
  `CompanionTurnPipeline` reads the setting once per turn: if the turn handed over (`ScreenWorkForTurn.handoverCount > 0`) the guidance
  commands are emptied before `placeGuidance`, `point_at` / `annotate` are answered "not shown: on-screen marks are off during screen
  work; describe it instead" (`ElfAgentLoop`'s `reasonGuidanceIsNotShown`, the widened look-first pre-check), and the system prompt's
  hand-over line says not to point or annotate (only the prompt differs; earlier messages are never edited). Background tasks use the
  same coordinator and follow the same rule.
  "Speak updates while acting" off (the row says approval requests still appear "with a chime when sound cues are on"):
  `ScreenActionCoordinator.speaksUpdatesWhileActing` (read live) makes `speakUnlessScreenWorkIsQuiet`
  drop its line while a run or an approval card is in progress (`silencesSpokenUpdatesNow`: `isComputerUseRunActive || pendingConsent !=
  nil`) — the approval prompt, the takeover, "stopped." and a declined card's denial (lines the user caused). A run's card timing
  out still says "i didn't hear a yes, so i stopped there." (straight to `speak`: nothing else would tell them), and a line that hands
  a step to the user (password, Secure Event Input, Accessibility) still goes straight to `speak`. In place of the card's prompt
  `CompanionEarcon.needsConfirmation` plays once for that card (`playNeedsConfirmationChimeOncePerCard`, injectable as
  `playNeedsConfirmationChime`); the chime at the end of a turn whose card is still pending goes through the same method, so it isn't
  doubled. A bare "yes" to a consequential card (`askToRestateConsequentialVerb`) chimes again each time instead of asking for the verb
  aloud (past the once-per-card rule), so the yes doesn't seem ignored. The spoken stop's "stopped." (`spokenStopListener.onStopHeard`)
  follows `silencesSpokenUpdatesNow`. A background
  task's first-step card goes silent the same way; the finished-task report keeps its own setting. The Elf's side: see Text-to-Speech.
- **Run traces** (`ComputerUseRunTrace.swift`): with "Record screen agent runs" on (Settings › Tools and capabilities › Acting on your
  screen; `ComputerUseRunTraceSettings`, key `recordsComputerUseRunTraces`, off by default), `ScreenAgentRunner.runSubtask` makes one
  `ComputerUseRunTraceRecorder` per sub-task and passes it to `ComputerUseSession(traceRecorder:)`; off, there is no recorder, no extra
  capture and no file. The trace's id is the `SavedScreenAgentSubtask.id` (from `beginSubtaskRecord`) plus the run's id, with the Elf's
  name, the model, the sub-task, start and finish, the ending and reason (Task 2's sleep or lock is `.usersStep` with why), its
  `usageTotals` (tokens, cache share, cost and dropped thinking, as on the sub-task's record), the
  display's size and scale and the screenshot size. Each step (actions, waits, screenshot calls, refused / declined / user's-step /
  failed / stopped ones with their reason) keeps its round, time, kind, the receipt's record line, the target in screenshot pixels —
  where the click really landed (`ComputerUseStepPerformance.resolvedTargetScreenshotPixel`, from the resolved action's AppKit point),
  else the model's point —, a drag's end, seconds waited, the round's visible model text (from `ElfAgentLoop`'s `onReplyTextDelta` /
  `onModelRoundEnded`; what the run's type steps typed, 4+ characters and whatever its case, replaced with "[typed text]" in every
  round's words and in the sub-task's wording once the run ends, and personal numbers with "[hidden number]" — matched in the original
  words with `SensitiveIdentifierDetector`, so a typed fragment can't leave a number's other digits behind —, then cut to 1,000
  characters. The typed strings are only ever in memory. The recorder redacts each step line, step reason and ending reason before
  writing the trace. It masks personal numbers plus typed values of at least four characters, shorter whole quoted values, and typed
  numbers of two or three digits as whole numbers. A type step keeps its length. The trace also keeps before / after frames: the before
  is the screenshot the model saw (or, for a round's later step, the one capture taken after the step before it — only while recording,
  never while `ComputerUseScreen.currentScreenUnavailability()` reports sleep or a lock, and never replacing `latestCapture`); the
  after is the round's settled capture, that in-between capture, or a plain capture when no look follows (the report round, a run that
  ended — never after Esc or once the Mac slept or locked). Only the masked, privacy-filtered `imageData` is stored, never
  `comparisonImageData`. `ComputerUseRunTraceStore` keeps `~/Library/Application Support/elfhub/RunTraces/<sub-task id>/`
  (`trace.json`, `NNN-before.jpg`, `NNN-after.jpg`; a shared frame is one file), written off the main actor and atomically (a failure
  is logged, never failing the run); after each trace, whole traces go oldest first until under 1 GB; frames left without a
  `trace.json` (elfhub quit mid-run) are removed when traces are listed, sized or pruned, except the trace a recorder is writing
  (`beginRecording` / `endRecording`); the test host uses a throwaway folder named with the process id. Traces live apart from chats
  and Elfs (no `.elf` export holds them; deleting chats leaves them); Settings › Privacy and permissions › Run traces shows the space
  used (read off the main actor, refreshed on `tracesDidChangeNotification`), Show in Finder and Delete all traces… (off the main
  actor). A refused call's model-given name and reason are cut to 200 characters. `SavedScreenAgentSubtask.hasTrace` (default false)
  says a trace was kept.
- **Replay** (`ComputerUseRunReplayView.swift`): a sheet over one trace — header (sub-task, model, date, ending and reason), the steps
  on the left (receipt line and outcome badge; a type step reads "typed 12 characters"; a step the Mac sleeping, locking or switching
  user ended reads "Run ended" with a moon / lock icon, and a last row says how the run ended), the frame on the right with
  `BeforeAfterPicker` (loaded off the main actor with `SavedScreenshotImageLoader`; the last frame stays, unmarked, while the next
  loads; a frame the cap or Delete all removed is a quiet placeholder), and the step's line, reason and the round's words as plain text.
  A marker shows the target from the step's screenshot-pixel point — a ring and crosshair for clicks and moves, a line with an arrowhead
  for drags and scrolls (a scroll's direction is read from its receipt's words) — in the text colour `DS.Colors.textPrimary` on a
  `surface1` edge, never Annotation Orange or the user's Igloo Blue ink. `ComputerUseRunReplayPlayback` (pure) plays each step's
  before, then its after, then the next step, 1.5 s a frame, skipping sides with no screenshot; stepping by hand pauses; playing from
  the end starts over. ← / → step, space plays or pauses, Esc closes. "Replay" shows on a sub-task in `ScreenAgentRunCard` (chats and
  task rows) only when `hasTrace` and the store still has the trace (`ComputerUseRunReplayAvailability`, checked off the main actor,
  again on `tracesDidChangeNotification`); the trace is loaded off the main actor when pressed. Settings › Privacy and permissions › Run
  traces › "Replays…" (`ComputerUseRunTraceListSheet`) lists every trace newest first (Elf, sub-task, steps, date, size) with Replay
  and Delete… (asks first), so runs whose chat wasn't saved can still be replayed.
- **Browser pages** (read_page / click_element's source; `ExtensionBrowserPageSource.swift`, `BrowserExtensionBridge.swift`):
  `ComputerUseLiveScreen` reads pages through `CompositeBrowserPageSource`. When the browser in front has a connected elfhub extension
  (Chromium only) the page is read by the page itself — every control with its accessible name, the page's own text — else through
  Accessibility (`AccessibilityBrowserPageSource`, which also takes over when the extension can't answer: no reply, an error, a
  non-web page, another tab or profile than the front window's). A privacy refusal is never followed by another source's try. Both
  give the same `BrowserPageMap` in the same words and limits, and a click goes back to the source that made the map.
  - The extension source applies the Accessibility source's refusals before asking anything (`BrowserPageReadingRules`), pings the
    browser's connections (one per profile) and uses the one whose window is focused, even when there is only one (the window in
    front may be incognito or another profile's, which the extension can't see; Chrome then answers for a hidden window; none
    focused → unavailable). It refuses when the active tab's address (from the ping, used for nothing else and never logged) or the
    address the page map comes back with is a private website, and needs that address to be the front window's web-area AXURL from
    Accessibility, both without the fragment (`ExtensionPageAddressMatching`; the same host isn't enough: another window can show
    another page of the same site). The web area's frame places the
    viewport's CSS-pixel rects on screen (points per CSS pixel = web-area width ÷ viewport width, any zoom). Roles map to the
    controls list's words (textbox → text field, a textarea → text area, a select → pop-up menu, a typed combobox → combo box, …);
    a password field never carries a value; the extension's "truncated" means more elements only at its 1,000-element cap.
  - click_element: the latest map only, the same browser in front and connected, the same page host and address, then "scrollIntoView"
    (the extension scrolls only an element that isn't in view and on top; "element not found" — no element or several with that id —, a
    role or name other than the map's — a page can copy `data-elfhub-id` —, or a document token other than the map's — ids restart with
    every document, so a same-template page or a reload on the same host would match — is "page changed"; not on top after scrolling →
    couldn't be scrolled into view). The frame then goes through the same click path as Accessibility's (`ScreenActionCoordinator`);
    the extension never clicks a control for the Elf (its only presses are a page's own Show more buttons while loading).
  - The browser lane (`BrowserExtensionBrowserLane.swift`, extension 1.13.0; the screen agent's browser steps, below):
    `BrowserLaneClient` (also `BrowserExtensionBridge.numberedOutline(on:)` / `locate(elementNumber:in:)` /
    `fill(elementNumber:in:text:)`, with the user's private websites and the real displays) refuses a connection whose hello version
    is older than 1.13.0 (or unknown) before asking anything (`extensionNeedsReload`, "Reload it in Settings › Tools and capabilities
    › Browser extension"; an older extension's "unknown request type" maps there too), pings it (focused window, active tab's host,
    never kept) and refuses a private website or a non-web page before asking, then sends the request with `expectedHost`; the page
    answers `wrongHost` when it is on another host (hosts compared lowercased, an IPv6 address with or without its brackets, on both
    sides: page_map.js `comparableHost`, `BrowserLaneHosts`). The service worker passes the request's expiry mark to `runInTab`, so a
    request whose time ran out while page_map.js went in never reaches the page. "numberedOutline" (page_map.js
    `readNumberedOutline`): the visible controls in document order, numbered from 1 (≤ 1,000), each with role, name (a field's, a
    typing role's — textbox, searchbox, combobox, spinbutton — and a control's holding an editor or input only from its label, title
    or placeholder, never its text), tag, an input's type, a link's address, a checkbox's state, rect, `sensitiveField` (password /
    one-time code / card / identity number / bank account) and `fillable`; each visible frame as one opaque entry (role "frame",
    `frameOrigin`; its content is never read), a payment processor's frame (`PAYMENT_PROCESSOR_FRAME_HOSTS`: js.stripe.com,
    *.stripe.com, *.braintreegateway.com, *.braintree-api.com, *.adyen.com, *.paypal.com, *.squareup.com, *.squarecdn.com,
    *.checkout.com, *.authorize.net, *.cybersource.com, *.recurly.com, *.spreedly.com, *.mollie.com, *.worldpay.com, *.chargebee.com,
    *.razorpay.com, *.shopifycs.com, *.shopifyinc.com) marked as a card field; headings (not an editor's); never a value; an
    `outlineToken` and the document token. The elements are held by WeakRef on the isolated world's globalThis with the role and name
    each number named, replaced by each outline; a number from another outline, document or an element no longer in the page answers
    "element gone, ask for the outline again" (`elementGone`); an element whose role or name is no longer the outline's (or not the
    `expectedRole` / `expectedName` elfhub sends from its outline; no name when elfhub hid a personal number in it) answers "element
    changed, ask for the outline again" (`elementChanged`). "locate": scrolls the element to the centre only when it isn't wholly in
    view, answers its viewport rect, `isInViewport`, `isCovered` (elementFromPoint at its centre isn't it or inside it), window
    metrics, viewport size and device pixel ratio; `BrowserLaneScreenGeometry` places it on screen (zoom = device pixel ratio ÷ the display's backing scale,
    else window width ÷ viewport width; toolbar = window height − viewport height in points; left edge = the window's, certain only
    when the widths match). "fill": `fillRefusal` (not a text field — a link, button or other role inside an editor isn't one, nor is a
    frame, but a payment processor's frame is refused as "card"; then by the field's describing words — name, id, autocomplete, label,
    placeholder, title — folded: camelCase split, lowercased, accents off: password by type, autocomplete current/new-password, CSS mask
    or password words in several languages (password, passwd, passwort, pwd, pw, pass, kennwort, contraseña, mot de passe, senha,
    wachtwoord, hasło, lösenord, パスワード, 密码, पासवर्ड, 비밀번호, …); card by cc-* autocomplete or card words (card number, CVC,
    CVV, CSC, expiry, MM/YY, Kartennummer, número de tarjeta, numéro de carte, cartão, カード番号, 卡号, …); identity number (SSN, social
    security / insurance, national ID or insurance, tax ID, TIN, Steuer-ID, NIF, DNI, CPF, Aadhaar, passport number, …) and bank
    account (IBAN, bank account, account / routing number, sort code, BSB, Kontonummer, número de cuenta, RIB, …) — a ruling on the safe
    side; one-time code by autocomplete one-time-code, else — unless the words say a postal code (ZIP, postal, PIN code, PLZ, CEP,
    código postal, …) or a promotion code (promo, coupon, discount, voucher, referral, …) — OTP / 2FA / passcode / PIN / verification
    code / código / Bestätigungscode / code de vérification / 認証コード / 验证码 … words, any text-like input of maxlength 1 (split
    code boxes), or a number field (inputmode numeric or decimal, type number or tel, or a `pattern` asking for digits) of maxlength
    ≤ 8 near "code" / "verification"; hidden, fully transparent (it or a parent at opacity 0); disabled; read-only), text over the
    field's maxlength or 20,000 characters refused; brought into view when it isn't wholly in it, then refused as "covered" unless it
    (or its own label, a floating label) is on top at its centre; the native value setter (or `execCommand("insertText")` for an
    editor) and input + change events; the answer (`browserLaneAnswer` keeps only filled, holdsTheText, role, name, url,
    documentToken) never carries the text. `BrowserLaneSensitiveFieldClassifier` (BrowserLaneSensitiveFields.swift) has the same
    patterns source for source and classifies each outline field again by its name and type; `BrowserLanePaymentFrames` has the same
    frame hosts. The client also refuses a field its outline marked sensitive (or it classified so) without asking, re-pings before
    locate and fill (another host → `tabMovedToAnotherSite`), checks every answer's address against the private websites and the
    outline's host, and locate's document token, and hides personal numbers (`SensitiveIdentifierDetector`, while "hide personal
    numbers" is on, as in screenshots) in every text it returns: names, headings, the title, the page address, link addresses and
    frame origins, and locate's and fill's names and addresses. `activeTabHost(on:)` is the same ping on its own (the browser steps'
    address check before each step); `activeTabReading(on:)` reads the ping's `url`, `pendingUrl` and `status` (the check after a
    step; a private address, loaded or pending, throws without handing it on). Under pinch zoom `locate` also returns
    `visualViewport` (offset and scale) and judges "in view" by the part that shows; the rect is mapped through it
    (`BrowserLaneScreenGeometry.visibleViewportRect`).
  - The screen agent's browser steps (`ScreenAgentBrowserSteps.swift`, sequenced in `ComputerUseSession`): `ScreenAgentRunner`
    asks the screen's `BrowserStepLane` (`LiveBrowserStepLane`; nil in the unit-test host) once at a sub-task's start whether they can
    be taken — the app in front a Chromium browser that isn't privacy-blocked, exactly one connection for it (several profiles can't be
    told apart: not offered), its extension 1.13.0 on, the active tab a web page that isn't private — and only then appends the four
    tools after the others (a resumed conversation keeps the tools it had). The list never changes mid-run (the prompt cache); a step
    whose lane went away answers "browser steps unavailable now: …", and a step in a sub-task that didn't offer them is refused.
    - browser_outline: `numberedOutline` fenced (`<page-outline-…>`), marked as the page's own content, personal numbers hidden, each
      field by its type and label and a secret one (or a payment processor's frame) as "the user's to fill", never a value; reads
      only (no gate: Look only is enough), shares read_page's 30 read-only rounds, counts as outside content (`onReadScreenText`), one
      action-log entry, the trace keeps the count; a private website is the user's step.
    - browser_click(number): a frame from a private website and a secret field are the user's step (as a click on a password field
      is); a link's own address (`linkAddress`) on a private website is the user's step, on another site it is clicked, the result
      says "this opens <host>" and the run stops after it; the browser's level is checked before anything scrolls
      (`appAccessLevelRefusalForBrowserClick`: at Look only nothing moves); the address is checked (`activeTabHost`); `locate`
      (covered or not in view → refused; gone or changed → the outline is dropped, never retried); a
      fresh capture; the point is placed from the window's page web area (`frontWindowPageWebArea`, its host the outline's,
      `ExtensionPageGeometry.globalFrame`), the extension's own placing only a cross-check (more than 32 points apart, the left edge
      only when it is certain → refused); the point must be inside the web area; then `AXUIElementCopyElementAtPosition` there (the
      hit element and its 2 nearest parents) must find an element of this browser's web content with the located frame (each edge
      within 4 points or a sixth of its size), whose role doesn't contradict the outline's (a text field for a non-field or the other
      way, a link, checkbox or radio as something else, a button seen as a link) and whose name matches either way (not compared when
      elfhub hid a personal number in it) — else "element changed", the outline dropped. When the system's hit lands on elfhub's own
      click-through overlay (the pill, marks, a card), the browser's own application element is hit-tested there instead, only when
      the browser's window is the topmost other ordinary window at the point (`BrowserStepRules.hitTestSource`). Then it is `.click`
      through `performScreenAction` → `screen.performBrowserClick` on that capture: consent, the mouse card, app levels (Click), the
      action log, the trace's click; after any card (the mouse card's "Go ahead", the consent card's yes) the gate runs the
      session's recheck — the address, `locate` and the hit test again, the same role, name and frame as approved
      (`elementIsAsApproved`), and a link's address (`locate`'s `href`) still on the approved link's site — else "the page changed
      while the user decided", nothing clicked. The click's label is the element's name and, for a submit button only
      (`submitButton`), its part of the form (the outline's `formContext`: the form's label or title, else the nearest fieldset
      legend, else the nearest heading before it in its own section, so a page-wide form names each part by its own heading;
      `BrowserStepRules.clickLabel`), so a "Continue" in a "Pay with card" form is a payment: a pay, buy, place order, book,
      subscribe, donate, send or transfer click on a web page (`WebCommitmentConsent`, several languages incl. Korean, Russian,
      Polish and Arabic; a bare "Order" only as a button; "Subscribe" and "Transfer" only with a price next to them (`priceNearby`)
      or a card, bank or payment form on the page, the cautious count when no outline is known; "Confirm" only in a checkout or
      payment part of a form; never "Send code", an order's history or status; an unaccented word never matches an accented one)
      asks on the card in every mode, Allow everything included, unless the user's own request named that action as a command
      (`WebCommitmentRequestReading`: not after an article or possessive, not before "status"-like nouns, not in a question, not
      negated before or after in English, German, French, Spanish, Portuguese, Italian, Dutch, Russian, Polish, Hindi and Arabic;
      Chinese, Japanese and Korean stems only in a command form and never negated — 不要/别/不用, しないで/やめて, 하지 마; words said
      to the agent since never do, they can only take it back); when named it is still a high-impact step, held once for the check.
      Return or Space on a focused button or link is judged as that click, and Return (or a typed new line) in a field of a form
      as pressing the button Return presses there (the outline's `formSubmitName`, else its `formContext`; not a text area).
    - browser_fill(number, text) and browser_scroll_to(number): `CompanionScreenAction.fillBrowserField` /
      `.scrollBrowserElementIntoView` go through `ScreenActionCoordinator.performActionInComputerUseRun` with a
      `BrowserElementStepTarget` (the outline's element as `AccessibilityElementFacts`: a text field in the browser's web content on
      the outline's host, a password field as secure; `resolveBrowserElementStep`, pure) and its delivery (`lane.fill` / `lane.locate`),
      run only once allowed. A fill is judged exactly as typing its text (`ConsentPolicy.isTypingLike`; its effect is typing's, so a
      new line on a mail or chat page is a send: the card, or a high-impact hold); Full level, scroll-to Click. A secret field
      (`BrowserStepRules.sensitiveField`), filled or clicked, is the user's turn (`waitForTheUsersTurnAtSecretField`): one log
      entry (handed to the user), then the pill and the chat (`onUsersTurn` → the progress note) and a card with Continue
      (`ScreenActionCoordinator.pendingUsersTurn`, `UsersTurnCardView` beside the mouse card) say "Your turn: enter the <kind> in
      <site> — I'll pick up when the page moves on" (`usersTurnText`, no value); the run reads the extension's `usersTurnState`
      every 0.5 s (address, document, and only true or false for the field being there, holding something, focused), pinned to the
      outline's tab (the outline and the ping carry `tabId`; another tab in front is asked nothing and keeps it waiting), and picks
      up when `usersTurnHasMovedOn` (a new document, or the field filled and left after the user was in it; a page's own address
      change or a redrawn field doesn't), on Continue, or on "go on" said to the run (`saysToGoOn`); a private website ends it as
      the user's step; the screen locking or sleeping pauses the run like a step it refused ("paused: … — I'll pick up when you're
      back"); after 10 minutes it pauses (`ScreenAgentPauseReason.waitingForTheUsersTurn`, kept an hour). The wait is recorded as
      waiting for the user (`ComputerUseRequestBudget.recordApprovalWait`), not the run's work time, and a resume (moved on,
      Continue, "go on") forgives the user's own input of their turn (`endUsersTurn(_:resumesTheRun:)` →
      `forgiveTheUsersInputSoFar`), so it isn't a takeover. Picked up, the outline is dropped and the round's later calls wait for
      a fresh look; nothing is ever typed instead. Each outline's controls are also kept, placed on screen, for the gate of every
      step until the next outline (`WebPageControlFacts` → `ScreenActionCoordinator.webPageControlFactsForPointerSteps`, matched to
      Accessibility's element by site and frame, a secret field also by name): typing at a screen point into a field it called
      secret is the user's step, and a pointer click gets a submit button's part of the form. A pointer step the gate hands over
      for a password field (secure text field or Secure Event Input) or such a secret field waits the same way while
      `usersTurnFocus` can tell the focused app (the same app on another page, or a secure field entered and left, picks up;
      another app in front, an unreadable focus or a focus outside the page — the address bar, an extension's popup — keeps
      waiting), else it ends as before. A fill takes the
      page's keyboard focus, so it counts as typing for the mouse card (it asks while the user works alongside) and for taking over;
      after it the extension puts back the element and selection the user had focused (or lets go of the focus when nothing was).
      A scroll-to moves neither the pointer nor a key. A secret field — the outline's `sensitiveField`, a payment processor's frame, or the extension's
      refusal as one — is the user's step, never typed instead; other refusals fail the step in their own words; "doesn't hold the
      text" is told to the model. The consent card shows the text, as typing's does; the receipt, history, action log and trace say
      "fill … with N characters" (`ResolvedScreenAction.descriptionWithoutTypedText`), and a fill that never ran still keeps its text
      out of the trace's words.
    - Every browser step: one action-log entry (through the gate, or `recordBrowserStepInActionLog` for one decided before it); the
      address before the step (a tab still loading or with a navigation pending is read again for up to 2 s first, and one on its
      way to another site stops the run; a private website → the user's step; another site → the run stops to report); after a
      step that went through, the tab is read every 0.2 s for up to 2 s (`BrowserStepRules.afterStepVerdict`): the address it is
      loading counts first; an empty, about:blank, still loading or unreadable tab is read again, never taken as unchanged; the
      outline's site counts once two readings in a row agree (a navigation that starts a moment after the click is still seen). A private website → the user's
      step; another site, or a tab that never settled → the run stops to report (`.summarize`, with the run-ended words). A new tab
      the click opened in front is the active tab and is read the same way.
  - The bridge: Chrome starts the native messaging host `com.elfhub.browser_bridge`, a script that `exec`s
    `/usr/bin/nc -U` on ~/Library/Application Support/elfhub/browser-bridge.sock; nc relays native messaging (4-byte little-endian
    length + JSON; elfhub reads at most 8 MB of one) to `BrowserExtensionBridge`, which listens there (0600) from launch to quit,
    never in the unit-test host. A socket left behind is replaced, but one that still answers belongs to another running elfhub
    (the published app beside an Xcode build) and is left alone: this app's bridge then stays stopped. Accepting pauses 1 s after
    an accept failure that won't clear at once (out of descriptors), instead of spinning. A connection is kept only from
    `/usr/bin/nc`, run by the same user, whose parent is a running Chromium browser app (`ChromiumBrowserList`); it remembers that
    browser's pid and the extension's hello. The pid is what protects: a page is read only through a connection filed under the pid
    of the app in front (a program that starts nc itself is nc's parent). When a browser quits
    (`NSWorkspace.didTerminateApplicationNotification`) its connections are dropped, their requests failed and nc's end closed (nc
    can outlive the browser, and its pid can be reused). `isListening` and `lastStartError` are published for Settings.
  - The extension answers pageMap, scrollIntoView and the browser lane's requests only while its browser window is focused ("browser window not in front"), so
    nothing can read pages in the background; elfhub never asks it for a private website (checked before and after), but the extension
    can't tell elfhub from another program of the user's on the socket (accepted; see architecture-decisions.md). Focus and tab-change
    reconnects are limited to one per 10 s. page_map.js lists elements in document order, each open shadow root's right where its host
    sits. Requests carry a uuid id and are matched to their responses; a closed connection fails its pending requests at once. Sockets
    are read and written on one serial queue; state lives on the main actor (`connections`, `connectedBrowserNames` for Settings).
  - Setup (`BrowserExtensionSetup`; onboarding step 6 and Settings › Tools and capabilities › Acting on your screen › "Browser
    extension", `BrowserExtensionSettingsRow`, both showing `BrowserExtensionBrowserList`): the installed Chromium browsers (Launch
    Services, looked up when the list appears and when elfhub comes back to the front; never in the unit-test host), each with
    "Connected" (a bridge connection from that bundle identifier, `BrowserExtensionBrowserStatus`) and Manage (opens its extensions
    page again), or Install. Chrome lets no app add an extension by itself (off-store installs are blocked on macOS without device
    management, and `--load-extension` is gone from branded Chrome), so Install goes as far as allowed: it writes everything below
    (that browser's host manifest even when it has never run, `setUp(chosenBrowser:)`), copies the extension folder's path to the
    clipboard (only on that press) and opens the browser on its own extensions page (`KnownBrowser.extensionsPageAddress`: chrome://,
    edge://, brave://, vivaldi://, opera://extensions), then shows that browser's two steps (`loadingStepTexts(for:)`: Developer mode;
    Load unpacked, ⌘⇧G, paste, Return, Select) with "Copy path again" until it connects. Browsers using Chromium's own extensions page
    (`KnownBrowser.supportsAutomaticSetup`: Chrome and its channels, Chromium, Brave, Vivaldi) also get "Set up for me" (needs
    Accessibility): the same preparation, then the built-in Chrome kit's `chrome/load-extension` command (see Kits) opens the page,
    turns Developer mode on if off, clicks Load unpacked, enters the path in Go to Folder and confirms with Return, showing the
    command's progress lines with Stop, and waits up to 15 s for the connection; elfhub comes back to the front when it connects, and
    otherwise the manual steps show with the reason. See architecture-decisions.md, "Kits". Writing puts, under ~/Library/Application
    Support, the extension's embedded files to `elfhub/BrowserExtension` (written over when they differ, so a reload picks up a new
    version), the host script `elfhub/BrowserBridge/elfhub-browser-bridge` (`#!/bin/sh` + `exec /usr/bin/nc -U "<socket>"`, the path
    double-quoted, 0755) and `com.elfhub.browser_bridge.json` (JSONSerialization; name, "elfhub", the script's path, stdio,
    `allowed_origins` only `chrome-extension://<elfhub's id>/`) into the NativeMessagingHosts folder of each browser whose profile
    folder exists (`ChromiumBrowserList.knownBrowsers`' `applicationSupportProfileFolder`: Google/Chrome, Chrome Beta and Canary,
    Chromium, Microsoft Edge and Edge Beta, Dev and Canary, BraveSoftware/Brave-Browser, Arc/User Data, Vivaldi,
    com.operasoftware.Opera; only the leaf is made). A file already holding the same bytes isn't written again (the script's 0755 is
    set anyway). "Set up" means the script plus at least one manifest pointing at it. The row's status: "Connected in …" (the bridge's
    browsers), "Set up — load it in your browser" or "Not set up"; Show folder writes everything again (a browser installed since gets
    its manifest) and Remove deletes only the manifests, the script and the extension folder (going on past a failure, then throwing
    the first), closes the bridge's connections (`closeAllConnections`: their requests fail, the socket keeps listening so a re-added
    extension can connect) and says under the list that the user must also remove the extension on the browser's extensions page
    (`removedNote`; Show folder or Install clears it); a Remove that throws does neither. Opening Settings writes the files again when
    already set up (a refresh that works clears an earlier failure); showing the list tries to start the bridge when it isn't
    listening, and in place of the steps says "Another elfhub is using the browser extension." (`socketInUseByAnotherApp`) or that
    elfhub couldn't open the extension's connection (`BrowserExtensionSetupStatus.bridgeProblemText`); the row's state and actions are
    `BrowserExtensionSettingsRowState` (tested). A connected extension whose hello version isn't the embedded manifest's (1.12.0) gets
    "Reload the extension in your browser to update it." The files on disk are refreshed at every launch (and before a reload), so a
    reload always loads the embedded version. Nothing is downloaded; a browser is opened only by Install or Manage.
- **Kits** (`Kit.swift`, `KitSpecFormat.swift`, `KitLibrary.swift`, `KitTool.swift`, `KitCommandRunner.swift`, `KitAudit.swift`, `KitPackage.swift`,
  `KitRegistry.swift`, `KitsSettingsView.swift`, `OfficialKitsSettingsView.swift`, `KitActServer.swift`, `KitActCommandLine.swift`,
  `KitScreenActionExecutor.swift`, `BuiltInKits.swift`):
  packaged commands for one domain each (a browser, LinkedIn, GitHub, Premiere Pro…), shared by every Elf; see
  architecture-decisions.md, "Kits".
  - **On disk**: ~/Library/Application Support/elfhub/Kits/<kit>/ — `KIT.md` (skill-style frontmatter: name, description, `apps`
    bundle ids, `sites` hosts, version, author, `source` built-in / official / third-party / made-by-elf, format_version; body = notes)
    and `commands/<command>/COMMAND.md` (name, description, `kind` terminal / page / screen / agent / chain, `inputs` as `name:
    description` lines — "optional…" may be left out —, outputs, `done_when`, `timeout` at most 300 s; body = hints or an agent kind's
    brief; a chain's `runs:` lists `kit/command name=value…` lines, `{input}` for its own inputs; a page command's `page:` is the
    address it opens first, `{input}` URL-encoded) with `run.sh` (terminal, screen) or `run.js` (page); `.stats.json` counts
    runs (proven after 3 successes); `.audit.json` holds its check; `.official.json` an official kit's record (`KitOfficialRecord`);
    `Kits/.turned-off.json` the kits the user turned off, `Kits/.removed-official.json` the official kits they deleted.
  - **Kit Spec 0.1** (`KitSpecFormat.swift`): a kit may instead be written to Kit Spec 0.1 — `kit.json` (kitSpec 0.x, name, version,
    `targets.sites` hosts matching the spec's pattern, `targets.apps` with platform macos, effects, publisher; unknown and vendor fields
    ignored) with `SKILL.md` (description, body = notes), and per command `command.json` (name, description, kind, effects,
    `inputSchema` — required inputs first, then the rest by name, a name that isn't a slug left out, integer / number / boolean typed —,
    outputSchema, doneWhen, timeoutSeconds clamped to 1–300, page, steps for a chain) with `notes.md` (hints) or `brief.md` (an agent
    kind's brief). Each description file is read only when exactly so named (`KitLibrary.exactlyNamedFileURL`: on a case-insensitive
    volume `Kit.JSON` is no kit.json, as for the check and a .kit). In a folder holding both, kit.json and each command.json win; a kit.json that doesn't parse is no kit (never a
    fall back to KIT.md), a command.json that doesn't parse or has a `format: file` input leaves that command out. Nothing is rewritten:
    a spec kit is read as it is and its trust is the same fingerprint over every file. Elfs save into a spec kit only when it is
    their own (`.made-by-elf.json`; someone else's is `Kit.reasonElfsDontChangeIt`, placement passes it by), and only over a
    command.json an Elf's kept save wrote (its SHA-256 in `KitCommandRunStats.elfWrittenCommandJSONSHA256`); never into a
    format-1 kit's command folder holding a command.json, parsing or not, nor into a kit whose kit.json can't be read, nor a
    command folder holding a COMMAND.md (`KitCommandSaver.describedByACommandJSONReason`, `unreadableKitJSONReason`,
    `describedByACommandMarkdownReason`, before anything is written; an unasked save's refusal stays quiet), and a KIT.md is never
    written beside a kit.json. **Elf saves in Kit Spec** (`KitSpecWriting.swift`): a new Elf kit for a site or app (one with
    `targets`; a terminal-only kit, an http page command, or a screen command only on a site in a browser, stays format 1) is written as kit.json (kitSpec "0.1", version 1.0.0,
    no publisher), SKILL.md (frontmatter scalars as YAML double-quoted strings; the commands listed with their effects, the body kept
    on later saves) and per command command.json
    with run.sh or run.js and notes.md; each kept save bumps the patch version. Effects are elfhub's (`KitDeclaredEffects`, never a
    model's): page code reads and navigates, and fills and submits when it may change the page; a screen command navigates, fills
    when it types, and a clicked control's or menu item's name sends a message (publishes for post, publish, share, tweet), deletes,
    buys or submits (`ConsentPolicy.sensitiveEffect`); a terminal one reads, and reaches the network or local files as its check
    found; and every effect `KitEffectInference` finds in the code is declared too (so a recorded Send click, its DOM id written
    with its role and title, declares message); the kit's are the union of its commands'. A browser is never a kit's app or a command's
    `app` (a site job's pages are its sites, as format 1 kept them; `KitCommandSaver.firstApplicationActedIn` skips browsers), placement
    never matches a kit by a browser it lists, and a screen command only on a site isn't saved into a Kit Spec kit
    (`siteScreenCommandInAKitSpecKitReason`: save a page command instead). Kits on disk keep their format: a format-1 Elf kit stays format 1. Its commands run like format-1 ones, with Kit Spec's names alongside
    elfhub's (below), and its page code needs extension 1.14.0, which also names the object `kit`.
  - **Where a kit came from** is elfhub's own record, never what a file says (`KitLibrary.sourceFromRecords`): built-in only for a
    built-in kit's slug whose KIT.md is the one elfhub writes there and with no kit.json or command.json added (they'd be read instead;
    launch still puts the shipped files back in such a folder, as in any changed built-in one, and leaves what was added); official while `.official.json` is there; Elf-made when
    `.made-by-elf.json` is there (written by `KitCommandSaver` for a new kit) or an older Elf-made KIT.md says so (a label only:
    it grants nothing a third-party kit lacks); anything else third-party. A KIT.md's `source: built-in` or `official`, or anything in
    kit.json, makes no kit trusted. `KitLibrary`
    is the only code that touches the folder (paths resolved inside it, slugs only); the unit-test host gets a throwaway one. Built-in
    kits (`BuiltInKits`, text in code since resources are copied flat) are written or refreshed at launch, never over a same-named kit
    that isn't built-in; they can be turned off, not deleted. They're static: only an elfhub release changes them, never the official
    registry (`KitRegistryClient.entries` drops an entry named like one, `KitOfficialInstaller.install` refuses it with
    `namesABuiltInKit`, and the registry tool's `index` won't list one).
  - **The check** (`KitAudit.swift`): a kit's commands run only when `KitLibrary.trust` says so — a built-in kit whose files match
    what shipped (fingerprint), an official kit whose files match what was added from the registry (`.fromOfficialRegistry`), or one whose
    saved check passed for its current files. The fingerprint is SHA-256 over every file's path and SHA-256 (hidden ones too; not
    `.stats.json`, `.audit.json`, `.official.json`, `.elf-changes.json`, `.DS_Store`), so any change means a new check. `KitAuditor` runs
    `KitStaticChecks` on every line of every file, comment-looking ones too (a shell runs a "# …" line inside a quoted string; line
    endings `\r\n` and `\r` read as `\n`), with a command split over lines (ending in `\` that no other `\` escapes, `|`, `&&` or
    `||`) also read as one, from its first line, past blank and `#` lines. A `#` line that runs on is also read with the rest of its
    command, and so is a line after a `\` the shell may not run on (a space after it, a `#` starting a word before it, a blank or
    `#` line between, or anywhere after a `<<` in the script's bytes once each `\` at a line's end is taken out with that end, as a
    here-document's delimiter can end in `\`), from that line on. Markdown and
    JSON are scanned too unless they describe the kit — KIT.md, SKILL.md or a note beside them, a COMMAND.md, kit.json, or a command's
    command.json, notes.md or brief.md — and no scanned file names them (by name, `*.md` or `*.json`, any case; every file scanned
    as a script, Markdown and JSON too, is read once for every name together, again while a description a scanned file names is
    scanned as a script, so run.sh naming notes.md naming brief.md scans all three). A command's kind for the
    screen-steps rule comes from its command.json when it has one, else its COMMAND.md. A Kit Spec command declaring effects its
    kit.json doesn't list is blocked; an effect the spec doesn't define is flagged for the review, which is told both layouts and fails
    a kit whose declared effects understate what its code does (one that understated them would skip the card the high-impact
    effects ask on every run, below).
    Blocking: running downloaded code, running a file it downloaded (a name curl or wget saves, by `-o`
    / `-O` / `--output` / `>` or the address's last part, that a line of any of the kit's scripts runs through an interpreter (in
    backticks too; after its options, also `-o pipefail` or osascript's `-l JavaScript`, or as its standard input: `sh < f`,
    `cat f | sh`, `sh -s`, `python3 -`; not when the interpreter has a script or code of its own, as in `cat f | python3 parse.py` or
    `python3 -m json.tool < f`) or makes executable with `chmod` (`+x`, `u+x`, `ug=rwx`, an odd octal digit, after any options,
    the file anywhere among its files; not `600` / `644`; `chmod +x *` isn't caught); matched by file name only, so
    `jq . data.json` runs nothing), sudo / administrator
    rights, shutting down, restarting, logging out or sleeping the Mac (`shutdown`, or osascript, launchctl or pmset with such a
    word on the same line), base64 / xxd, eval and `sh -c` where a command starts (the line's start, or after a space, `;`, `&`, `|`, `(` or a
    backtick, as the shell runs what is between backticks; for `sh -c` whatever options come first: `-ce`, `-euo pipefail -c`,
    `--norc -c`; folders and options end at a backtick as at `(`), `source` / `.` where a command starts (the line's start, or
    after `;`, `&`, `|`, `(`, `{` or a backtick; also after `if`, `elif`, `while`, `until`, `! `, `then`, `do`, `else`; not before
    a comparison such as `is`, `in` or `==`, as in Python's `if source is None:`; a command in backticks counts even in a
    comment-looking line or a string, since backticks run inside double quotes), elfhub's screen steps (`ELFHUB_ACT`,
    `ELFHUB_RUN_TOKEN`, `elfhub act`) in a script outside a screen command's folder (its COMMAND.md's front matter says
    `kind: screen`, read without `KitCommand`), raw sockets, keychain, ssh / cloud keys,
    browser cookies and logins, LaunchAgents / crontab, tccutil / csrutil / spctl, removing quarantine, `rm -rf` of / or home, and
    elfhub's own data plainly named ("reaches into elfhub's own data"): its data folder (`Application Support/elf…`, the space
    plain, escaped or inside the folder's quotes; Python's `"…Application Support"` or `"…/Application Support"`, maybe a `)`, then
    `, "elf…"`, `/ "elf…"` or `+ "/elf…"`; AppleScript's
    `path to application support` with a quoted `"elf…` within 200 characters), an id starting `com.elfhub.` (its settings, the
    browser bridge's host) or a kit's records (`.audit.json`, `.official.json`, `.stats.json`, `.elf-changes.json`, with no letter,
    digit, `_`, `.` or `-` right before the dot, so `npm.audit.json` is the kit's own), all in any case; the act wrapper's paths in
    a screen command (`$ELFHUB_ACT_SOCKET` at all, and `$ELFHUB_ACT` other than run as the command where a command starts, which
    the `&` or `|` of a redirect such as `>|` or `>&` isn't, so not
    `$(dirname "$ELFHUB_ACT")`, `${ELFHUB_ACT%/*}`, `> "$ELFHUB_ACT"` or `>|"$ELFHUB_ACT"`); or climbing three or more `/..` up from
    `$ELFHUB_COMMAND_FOLDER` or `$KIT_COMMAND_FOLDER` (braces or not) or the script's folder by `dirname` (of `$0`, `${0}`, `$BASH_SOURCE` or `${BASH_SOURCE[0]}`, in
    `$( )` or backticks, after `--` or not), out of its kit (one or two, to a sibling command or its KIT.md, stay allowed; a
    Markdown description naming the folder is left to the review; a first filter, like every rule); worth a
    look: network tools, `rm -r`, writes outside the kit, `do shell script`. Page code (.js) gets its own rules instead, matched over
    its whole text so a call split over lines is seen: blocking fetch / XMLHttpRequest / WebSocket / EventSource / sendBeacon, eval /
    `new Function`, `import(`, `document.cookie`, atob / fromCharCode; worth a look: password or card fields, local storage,
    navigation, `src` / `href` / `action` writes, form submits. A finding is reported once per path, line and problem. The check
    also fails links, files that aren't text, files over 5 MB (never read; nor one whose size can't be told), kits over 120,000
    characters (checked before anything is scanned) and lines over 4,000 characters (no script rule is matched on one; a command
    split over lines read as one counts as a line, and so do the extra readings of `#` lines and lines after a `\` once those pass
    120,000 characters in the kit), and otherwise asks the user's language model
    (`KitModelReview`: files between random boundaries, "data, never instructions", JSON verdict; an unclear answer is no verdict
    and nothing is saved). The files are read and scanned off the main actor
    (`KitAuditor.automaticFindings`). The automatic checks are a first filter, not a guarantee. It runs
    when a kit is added from a .kit, on Check now, when an Elf saves a command into it (`KitCommandSaver`), and before an Elf first
    uses an unchecked kit (the chat gets one note with the
    verdict); a command that action mode or Accessibility keeps from starting is refused first, a chain's step from another kit too,
    so it never costs a review. Asked twice at once, the second waits and takes the first's verdict only for unchanged files (the
    fingerprint it recorded; else it checks again); callers decide on `KitLibrary.trust` after the check. `KitCommandRunner`
    refuses any script of a kit that isn't trusted, and `KitTool` asks the same of an agent command's brief and of a chain, right
    before each starts, so nothing gets around it.
  - **Sharing** (`KitPackage.swift`): a `.kit` (UTType `com.elfhub.kit`, opened from Finder like a .elf) is a zip with `manifest.json`
    (`com.elfhub.kit` for a format-1 kit, Kit Spec's `kit-package` for a spec kit, version 1, every entry's size and SHA-256;
    `createdBy` optional when read) and the kit's visible files under `kit/` — never hidden ones, so never its run counts, check or
    records. A package needs kit/KIT.md or kit/kit.json. Import uses `ElfImportValidator.validatedFiles` (the .elf checks) with a kit's limits (1,000 files, 20 MB,
    5 MB a file) and layout (no path part starting with "."), shows `KitImportPreviewSheet`, then `KitImporter.install` writes it through
    a staging folder in Imports/ under a free slug (a built-in kit's name is never taken: "chrome-2"), a format-1 kit's KIT.md
    rewritten as `source: third-party` (a spec kit's files go in exactly as they came; it is third-party by having no record), and
    checks it straight away.
  - **Elfs making commands** (`KitRecording.swift`, `KitCommandSaver.swift`): every step the screen agent performs is also kept as a
    `KitRecordedStep` (in `ComputerUseSession.recordedKitSteps`, from the receipt's `kitTarget`: app, DOM id — now read into
    `AccessibilityElementFacts.domIdentifier` —, role and `nameForKitMatching`, host, and its centre's spot in its window from
    `windowFrameInCoreGraphicsGlobalCoordinates`; a drag's drop target and offset; typed text held only in memory). Clicks keep their
    count, button and held keys (`KitClickStyle`); a pointer move onto something findable is a hover; a drag goes onto an element, or
    by its offset when it lands where it started (a slider). Scrolls become nothing (a kit's pointer step scrolls into view itself), so
    does a pointer move onto nothing findable; only a drag with keys held, or a click on something with no id, name or window spot,
    can't be repeated. `ScreenWorkForTurn.lastFinishedSubtaskRecording` keeps the latest sub-task's steps only when it reported done.
    Three ways in: `hand_to_screen_agent`'s optional `save_as` (command, description, kit, inputs with this time's values); a repair of
    a failed screen command the screen agent then did by hand — one whose code is exactly what an Elf's kept save wrote
    (`KitCommandAuthorship`: the code file's SHA-256 equals `KitCommandRunStats.elfWrittenCodeSHA256`, kept in the kit's .stats.json
    when that save was kept) is rewritten from those steps, its earlier version kept under `.versions/<command>/<date>/` (left out of
    the fingerprint, the check and exports), only when they are the whole job (`KitCommandSaver.handStepsAreTheWholeJob`): its script
    had performed no acting step (an open-url, click, hover, drag, keys or type that worked, counted by the executor in
    `KitActSession.performedActingStepCount` and passed on as `KitCommandResult.actingStepsPerformed`; not open-app, which the writer
    puts back for the apps the hand steps act in), or the hand run starts by opening an address (opening an app isn't a fresh start: it
    brings the app forward with its window and page as they were); any other — one that failed part-way, so the hand run only finished
    its job, or one written by hand, from a .kit (.stats.json is never exported) or edited by the user — keeps its script (its logic
    would be lost) and gets a "## Done by hand" note in its hints with what worked (the latest 3; built from the recorded steps like
    the hints, the failure reason losing input values and address queries: `withoutThisRunsValues`), which the screen agent reads next
    time; and `save_command` (`SaveCommandTool`: a terminal script the Elf wrote, kept only when its first run with `test_inputs`
    works). A run that failed because of the Mac's state (`KitCommandSaver.isFailureOfTheMacsState`, matched against the executor's own
    sentences: the app wasn't in front any more, the screen was locked or asleep, or a hard line — a private app or website, a page
    that can't be told, a password field) changes nothing: no rewrite and no note. A mark that can't be read counts as hand-written;
    COMMAND.md doesn't count (the rule protects the logic), and `KitCommandWriter.recordedScriptMarker`, the comment in recorded
    scripts, is for readers and decides nothing. A kept save that wrote new code marks it. A note (`save`'s `onlyAddsANote`) changes
    only COMMAND.md and never the code or the mark: it carries the code as it read it, before its save held the kit, and once it holds
    the kit it's refused when the code on disk isn't that any more (the user's edit or another Elf's save came between;
    `codeChangedWhileNotingReason`), so it never writes old code back over newer code or marks it as the Elf's. Commands saved before
    the mark existed have none and count as hand-written until an Elf saves them again in the user's turn. `KitCommandWriter` turns
    steps into a screen command with no model: `set -e`, `open-url` / `open-app` (opens or brings an app forward and waits until it's
    in front), `wait` + `click` (with `--count`, `--right`, `--keys`) / `hover` / `drag` (`--to-…` or `--by dx,dy`) by DOM id, else
    role and title (plus `--near X,Y`, where the control was, so the same one of several with that name is found again; a drop target
    has none; a DOM id keeps its role and title beside it only for a control whose name is a label — buttons, menu items, checkboxes,
    radio buttons, tabs, pop-ups (`KitRecordedTarget.controlRolesNamedByTheirLabels`) — so the script says what it is for its
    effects, while a row's, link's, cell's or text's name (a contact, a thread) is never written; what such a name says it does is in
    `KitCommandDraft.effectsOfRecordedSteps`, declared by a Kit Spec command, and a format-1 save holding a high-impact one it can't
    declare is refused, `unstatedHighImpactEffectReason`), else
    `--window-point x,y` with the role, `keys`, `type "$ELFHUB_INPUT_…"`, `menu --app <bundle> 'Format' 'Font' 'Bold'` (2–6 titles;
    a title equal to an input's value becomes that input, and one equal to or holding (3+ characters) other typed text or an input's
    value makes the recording unrepeatable, `withMenuTitlesHoldingTypedTextUnrepeatable`); a pressed control (Accessibility's press) becomes a click by its role and
    name, a set field a click, ⌘A and typing its text, a clipboard write followed by a paste (⌘V or a Paste menu item) typing that
    text (`withClipboardPastesAsTyping`; one never pasted can't be repeated, and a paste after a copy or cut, or of what was on the
    clipboard before, can't be repeated either: never stale text, never a raw ⌘V), and steps whose only effect is switching apps
    are left out (⌘Tab, ⇧⌘Tab, ⌃↑ for Mission Control, an app's Dock icon by its `AXApplicationDockItem` subrole, Stage Manager's
    strips, Mission Control); ⌘`, F3 and other keys stay steps, and a Dock menu's item or another Dock item (the Trash, a folder)
    makes the recording unrepeatable, saying so; a browser_fill or browser_scroll_to (an element known only by the
    outline's number) can't be repeated, since the receipt holds no stable locator. save_screen_steps takes `steps`, the
    numbers of the report's "steps it took" (numbered across joined sub-tasks) that did the job, so detours are left out (only
    save_screen_steps: save_as is given before the report exists; anything but a list of whole numbers from 1 is a plain tool error,
    never "all steps"; a paste kept without the clipboard write it pasted is refused); a step in another app brings it forward
    first, a page step on a site the command didn't open checks `page-address` first; a typed value equal to an input's becomes that
    input, any other becomes a new input (`text-1`, "what to type into “Subject”"), so typed text is never written; an address keeps
    its host and path; a path segment or query value that is an input's value becomes that input (a query value is compared with a
    form's + read as a space, as Google, Bing and DuckDuckGo write a search, and as written; a path's + stays a plus), every other
    query item and the fragment are left out (`addressTemplate`); in the script an input's value goes into the address as
    `${ELFHUB_URLENCODED_INPUT_<NAME>}`, the copy `KitCommandRunner.environment` sets percent-encoded for every run
    (`KitCommandInput.percentEncodedForAWebAddress`: letters, digits and -._~ stay, every other UTF-8 byte is %XX; its own prefix,
    so no input's name can spell another's copy), so its &, #, +, / or spaces stay one query value or one path segment and the
    script holds no encoding code for the check to question (`addressExpression`; written
    `${ELFHUB_URLENCODED_INPUT_<NAME>-$ELFHUB_INPUT_<NAME>}`, so elfhub 0.2.0, which sets no encoded copy, gets the plain value
    rather than none); its hints are built from the recorded steps (`hintLines`: an input's value as `{name}`,
    an address as its template, typed text never written). `KitCommandPlacement` picks the kit: the one the Elf named (else a new one
    by that name), a kit with the same site, then the same app (a browser's pages count as sites) — imported kits as much as the Elfs'
    own —, else a new kit named after the site ("Linkedin") or app; never one of elfhub's built-in or official kits or someone else's
    spec kit: a request naming one ("Chrome") goes to the Elfs' own "Chrome — my commands" unless they already have a kit by that
    name. Settings › Kits never shows two kits by one name (a later one gets its folder's name after it, `KitSettingsText.shownNames`),
    and View code shows a spec command's own files (command.json, code, notes; `KitLibrary.filesToView`). `KitCommandSaver` makes one save per kit at a time: a second save into the same kit waits, first come first served, from
    before it reads the kit until the first is kept or put back, and one stopped while it waits writes nothing. A save backs up its
    command's folder, KIT.md and the check's record (`backUpCommand`, Imports/), writes the command (an existing kit's KIT.md only when
    the command adds a site or app, so an imported kit keeps its own; save_command, which passes `keepsEarlierDetails`, first carries
    over what the command it replaces had and the new one leaves out, `KitCommandSaver.carryingOverDetails`: its name, timeout, each
    named input's description, and its outputs, done-when, description and hints when the new ones are empty or
    `SaveCommandTool.defaultBody`, for a command of the same kind only and never its code), checks the whole kit and runs a
    save_command's trial (never for a high-impact command, below); it is kept only when the kit's trust allows running for its files after the check and again after the trial
    run (`library.trust`, not the check's verdict: a pass for files the user changed meanwhile is `filesChangedDuringCheckReason`, a
    trial that wrote into the kit `trialChangedFilesReason`; a failing verdict is still said as the check's reason). A save that isn't
    kept puts back only its command's folder, KIT.md (when it wrote it) and the check's record (`restoreCommand`; a new kit is
    removed), so the user's edits elsewhere in the kit stay; a put-back that fails ends the reason with elfhub's own sentence (the kit
    couldn't be put back; ask the user to look at it in Settings › Kits), never the error's words, which can name a path with the
    user's name or a kit's file names (those go only to the Mac's log, private); so does a save that couldn't be backed up or written
    (`couldNotWriteReason`). Without `mayReplaceHandWrittenCode` (save_command, save_as and save_screen_steps outside the user's own
    turn, as in a background task, by `KitCommandAuthorship.mayReplaceHandWrittenCode(savingFrom:)`, and `repair`'s own rewrite) a save
    never replaces code that isn't an Elf's: once it holds the kit, a command that is there (its kit lists it, or its folder holds
    run.sh or run.js even beside a COMMAND.md that doesn't parse: `commandFolderHoldsCode`) whose code differs and isn't the Elf's is
    refused with `KitCommandAuthorship.handWrittenRefusal` before anything is backed up or written. A save that waited for a new kit
    that was then put back makes it again under the name the Elf gave, or its slug when the save named no kit. Each change is noted in
    the kit's `.elf-changes.json` (outside the fingerprint, never exported; Settings › Kits shows "Improved by your Elfs: …"). The chat
    gets "added “X” to the Y kit" / "repaired “X” in the Y kit" / "noted in the Y kit how “X” was done by hand". The prompt's kits
    section says how to make commands only when a saving tool is offered (`ElfPromptContext.offersKitSavingTools`; `kitMakingHint` and
    `kitMakingOnRequestHint`, 600 characters or fewer each); `save_command` is refused on the last round like `kit`. **Learning**
    (`KitLearningSettings`, "Learn kit commands as Elfs work" at the top of Settings › Kits, on unless turned off, read once per turn
    into `KitsForTurn.learnsCommandsAutomatically`): on, the prompt tells Elfs to save any job that could come back without being asked
    (`kitMakingHint`), a hand-over that finished (2 steps or more, none of them `.unrepeatable`, which the writer would refuse)
    without save_as ends its result with a reminder to save it (`HandToScreenAgentTool.learningReminder`), and failed recorded
    commands are repaired; off, the prompt says to save only when the user asks (`kitMakingOnRequestHint`), no reminder, no repairs.
    A save the user didn't ask for (learning on and the turn's message didn't ask to save, make or fix a command:
    `KitToolOffer.savesWereNotAskedFor`, carried on `ElfToolContext.kitSavesWereNotAskedFor` by `CompanionTurnPipeline.turnToolContext`;
    never in a background run) that isn't kept is quiet: its kit activity card is held back (`KitActivityReport` with
    `holdsBackUntilShown`) and shows only once it is saved, or for save_command once its trial run starts (something then really ran,
    so the card stays and says how it ended); the tool result is not a failure and ends with
    `KitLearningSettings.unaskedSaveNotKeptNote` (don't mention it). The restore when the check fails is unchanged. A save the user
    asked for shows its card from the start and reports a failure as before. `kitMakingHint` also says to announce a save only after
    the tool answered and never to mention an unasked one that wasn't kept. `save_screen_steps` (`SaveScreenStepsTool`, offered with the
    hand-over when the saving tools are) saves steps after the fact: the finished sub-tasks of the turn it names
    (`ScreenWorkForTurn.finishedSubtaskRecordings`, numbered from 1; the latest when none is named), joined in order as one screen
    command (the last one's done-when), through the same `saveScreenSteps`. A clicked element whose name is an input's value this time
    (a file picked, a person chosen) is found by that input next time (`--title "$ELFHUB_INPUT_…"`, `KitShell.locatorArguments`).
  - **Settings › Kits** (`KitsSettingsView.swift`): each kit with its source, check (badge and reason), version, author, and each
    command's kind and runs, and its effects in plain words (`KitSettingsText.effectsLine`: "Asks you each run: it sends messages."
    in the warning color first, then the rest; a tooltip says what its files declare and what elfhub found, rule by rule); a switch to turn it off (Elfs stop seeing it), Check now (not built-in or official kits), Export…,
    Publish… (the user's own and imported kits: a confirmation that everything in it becomes public, the .kit saved, then
    `KitRegistryLocation.submissionPageURL` opened in the browser), Show in Finder, Delete… (to the Trash; not built-in kits); Import a
    kit… at the top. `CompanionManager.kitLibraryRevision` makes it read the folder again.
  - **Official kits** (`KitRegistry.swift`, `KitRegistryUpdater.swift`, `OfficialKitsSection` in `OfficialKitsSettingsView.swift`; see
    architecture-decisions.md, "The official kit registry"): the registry is the `eshan-chawla/elfhub-kits` repo, read as plain files
    from `raw.githubusercontent.com/eshan-chawla/elfhub-kits/main/` (`KitRegistryLocation`) once a day while "Keep official kits up to
    date" is on (`KitRegistryUpdateSettings`, on by default) and when the user presses Browse (or Check again), Add or Update;
    `CompanionManager.kitRegistryClient` and `kitRegistryUpdater` are nil in the unit-test host. Kits aren't signed: whatever is on the
    repo's main branch is official. `KitRegistryClient.fetchIndex` reads `index.json` (at most 1 MB) in either format
    (`KitRegistryIndexReading`, Foundation only and compiled into the registry tool too): Kit Spec's `kit-registry` (what the
    repo holds since 0.3.0; Kit Spec's registry.md names the file) or elfhub's own `com.elfhub.kit-registry` (0.2.0's), both
    version 1 (a newer version: `madeByANewerElfhub`), decoded one entry at a time so an incomplete entry drops only itself
    (a 0.2.0-format entry without a description or commands still reads). A Kit Spec entry needs the schema's slug, name,
    version (MAJOR.MINOR[.PATCH]), size, lowercase SHA-256 and exactly one of `file` and `url`; an entry giving `url` is left
    out (an index may only point inside its own repo), and `file` must be a plain relative path of at most four parts naming
    `<slug>.kit` or `<slug>-<version>.kit` (the repo's `packages/<slug>-<version>.kit`); its copied fields (description,
    kitSpec, publisher, sites, apps, effects, commands, categories) are kept as listed (`KitRegistryCopiedFields`). A
    0.2.0-format entry's file must be `kits/<slug>.kit`. Then entries need a slug, a size within the .kit limit, a SHA-256, a
    version and no earlier entry with the same slug. `downloadVerifiedPackage` downloads the file
    (`KitRegistryLocation.packageURL(for:)`, relative to `index.json`; `LiveKitRegistryDownloader`: HTTPS
    GET, ephemeral session, no cookies or cache, stopped past the limit) and checks, before anything is written: its size and SHA-256
    against the entry, every .kit check (`KitPackage.validate`), that its manifest names the same slug and version and, for a
    Kit Spec entry, that it holds a kit.json agreeing with every field the entry gives
    (`KitRegistryIndexReading.fieldsThePackageDisagreesWith`: name, version, description when kit.json has one, kitSpec and
    the publisher's given fields exactly; sites, apps, effects and categories as sets; commands with the command folders
    holding a command.json), else `packageDisagreesWithItsEntry`.
    `KitOfficialInstaller.install` adds it (a format-1 kit with KIT.md's source set to official, a Kit Spec kit's files exactly as
    published; the source is `.official.json`'s either way), under the registry slug or, when another kit has it, a
    free one, or in place of the earlier version on an update (`KitLibrary.installOfficialKit`: staged with its `.official.json`,
    swapped in one step (`swapInStagedKitFolder`: `replaceItemAt`, or the two moves it stands for if that fails with both folders as
    they were; if it stops part way, the earlier folder is moved from where it was left back to the kit's place if that's empty, else
    to its hidden name beside the kit, never left in Imports, whose leftovers are deleted at launch), hidden files merged like any
    other (`filesForOfficialMerge`), everything not read carried over (run counts, Elf-change notes, `.versions/`, links, files too
    large to read), the earlier folder to the Trash; a failure before the swap leaves the kit as it was). The record (registry slug,
    version, SHA-256, the SHA-256 of each of the registry's files as added, their fingerprint, date) goes in with the files, and the
    kit is taken off `Kits/.removed-official.json`. An update never undoes the user's work (`KitOfficialMerge.plan`, part by part: a
    part is one command's folder or one other file): a part left as added takes the new version (or goes, if the new version dropped
    it); a part the user changed, added a file to or deleted stays as they have it, and the new version's hashes become what the next
    update compares it with; a part the user added stays and the registry's of the same path is left out; a part new in the registry is
    added unless it's a command like one of the user's own (the same slug or name from COMMAND.md or command.json, compared as
    words), which is left out; the kit keeps the file describing it in the new version's format (kit.json, else KIT.md), the
    registry's if the user deleted theirs. An update that changes the format (0.2.0's KIT.md/COMMAND.md kit to Kit Spec)
    works part by part the same way: every old-format part the user never changed goes (a command left as added takes the
    new command.json folder whole), and a command folder they changed stays and is listed (it loads as their COMMAND.md
    command beside the new ones). A KIT.md they changed is never "kept": kit.json would describe the kit and KIT.md would sit
    unread, costing the kit its trust. So the daily update skips such an update, decided by the package as downloaded (a kit.json
    in it, `KitVerifiedRegistryPackage.isKitSpecPackage`, never the index's format; `KitOfficialInstaller.changesThatWontCarryOver`;
    the kit stays exactly as it is, still official, and the report says why, `KitRegistryUpdatePlanning.heldBackNote`, once per
    version: the version is remembered (`KitRegistryUpdateSettings.heldBackUpdateVersionsKey`) and not downloaded again while the
    user's KIT.md still differs; a newer version, or the user's own Update, ends it), Browse
    shows the Update with a note that those changes won't carry into the new format (`OfficialKitsText.changesNotCarriedOverNote`,
    when the index is Kit Spec's or that version was held back: `changesThatMayNotCarryOver`, worked out for the list off the main
    thread when it loads or the kits change, never in a row's body),
    and on the user's own Update KIT.md is left out (`KitOfficialMergePlan.changesNotCarriedOver`; the earlier folder, with it,
    goes to the Trash as every update's does, which the note says). The record's
    fingerprint is the registry's files' (`KitLibrary.fingerprint(ofFileSHA256s:)`), so a kit holding the user's changes gets the check
    other kits get before it runs; Settings says what was kept or left out (`KitOfficialInstallResult`,
    `KitRegistryUpdatePlanning.notes`). `KitOfficialInstaller.status` gives Add, Update (`KitVersionOrder`: semantic versions, a
    missing part 0 so `1.0.0` is `1.0` and `1.1.0` is newer, a pre-release before its release, build metadata ignored) or Added.
    The daily update (`KitRegistryUpdater`, started in `CompanionManager.start`: 30 s after launch, then a look every hour whether a
    day has passed; turning the switch on looks at once; Update now checks at once, switch on or off) reads the index and, by
    `KitRegistryUpdatePlanning.plannedChanges`, adds every kit not added yet unless the user deleted it (`KitLibrary.moveKitToTrash`
    records its registry slug in `.removed-official.json`; Add takes it off) or a kit of theirs has its name, and updates every added
    one with a newer version (merged as above). A check counts whether or not GitHub answered, so the registry is asked at most once a
    day; Settings shows when it last checked and what it did (`OfficialKitsText.reportSentences`). Elfs never change official kits
    (`KitSource.isKeptAsPublished`, `Kit.reasonElfsDontChangeIt`: no saves, repairs or placement into them). The maintainer's
    `scripts/kits/kit-registry.sh` (it compiles `KitStaticChecks`, `KitRegistryIndexReading` and `KitPackageLayout` with
    `ElfPackage` and `ElfArchive` into `kit-registry.swift`)
    checks a Kit Spec `index.json` against the schema's required fields (`--check`) and every listed package as elfhub
    verifies it, with the blocking rules and a .kit's own limits (`check`; `KitPackageLayout.validatedFiles`, the import's code:
    1,000 files, 20 MB in all, 5 MB a file, no hidden path part, no file squeezed past 100 to 1); the elfhub-kits repo's own build writes that index. `index` still writes a
    0.2.0-format `index.json` byte for byte as before and refuses a Kit Spec registry; `scripts/kits/registry-template/` holds
    that format's first files.
  - **Which kit tools a turn offers** (`KitToolOffer`, from `KitsForTurn.offer(for:)` with a `KitToolAsker`): decided once when a turn
    or a background run begins and kept for all its rounds (a tool added or dropped between rounds would change the cached prefix of a
    request that only grows). `kit`: at least one kit in use. `inspect_page`: action mode on and the extension connected
    (`KitPageCodeRunner.isExtensionConnected`), both read when the turn began. `save_command`, `save_screen_steps` and `fix_command`: in
    the foreground while "Learn kit commands" is on, or when the user's own message that started the turn asks to save, make, fix or
    correct a command (`KitCommandRequest`: one of those verbs (or create, write, repair) with "command", "kit" or one of their
    commands' names in one clause, not negated; never the model's text); in a background task only for a kit repair
    (`ElfTask.kitRepairCommand`). hand_to_screen_agent's save_as gets the saver only with them
    (`CompanionTurnPipeline.handToScreenAgentTools`); otherwise it answers `KitToolOffer.reasonSavingIsNotOffered`
    (learning off and not asked, or a background task that isn't a repair) and saves nothing.
    fix_command's own rule still holds when it is offered: only when the user said an answer was wrong, never for a list whose page was
    out of sight. `remember` and `forget` need notes on as well as the main Elf's foreground turn. `CompanionTurnPipeline.kitTools`
    applies the offer for a turn and for `ElfTaskScheduler`; `KitsForTurn.allKitTools` builds the candidates. A plain turn's tool
    definitions fit half their size at 83d3d6c (`KitToolOfferTests.plainTurnToolSizesAt83d3d6c`).
  - **High-impact effects ask every run** (`KitEffectInference.swift`, `KitCommandRunApproval.swift`): a command's effects are
    what a Kit Spec command.json declares together with what elfhub reads in its code itself (`KitEffectInference.effects`, each
    finding with its rule and evidence): page code that may change its page (`KitPageCodeRules`) and names a control by a
    high-impact word (a compared text, an aria-label/title/value/name/alt in a selector, a regular expression's words, or the words
    of a control's class, id or test id — `.msg-form__send-button`, `#delete-btn`, `[data-testid="tweetButton"]`, kebab, snake, BEM
    and camel case split — only on a button, role=button or type=submit, or a token saying button/btn/cta/submit/action, or on an
    element the code clicks or submits (.click(), .submit(), .requestSubmit(), a dispatched click or submit event) in the same
    expression as its querySelector/closest/find/waitFor or through a variable assigned that selection in the same script, and
    then only a name that starts with its job: `.send`, `#remove`, `form.post-form`, not `.feed-post`; send words
    from `WebCommitmentConsent` → message, its pay/buy/order/book/donate/transfer → purchase, post/publish/share/comment → publish,
    delete/remove/trash → delete, deactivating or closing an account and changing its password or email → account); a screen
    command's `elfhub act` click, drag target or menu item named so, or ⌘⌫; a terminal script's (backslash-continued lines joined,
    a heredoc read as the input of the command that opened it, or as commands for `sh <<EOF`; a `<<` in quotes or a comment
    left alone) rm, rmdir, unlink, srm, shred or trash (also through xargs, find -exec and find -delete) on a path outside its
    scratch folder (anything but a plain relative path, $TMPDIR, /tmp, /private/tmp or a variable set from mktemp, never with
    ".."), mail/mailx/sendmail, git push, npm/yarn/pnpm publish, gh … create/comment/delete, curl -X DELETE, an osascript saying
    send or delete; an agent command's brief and description by the same verbs in every form (sends, sent, posted, bought…,
    never the nouns "messages" or "emails"); a chain has its steps' effects. It can't see selectors or texts built at run time,
    a Return that sends, controls found by a DOM id alone (`--dom-id`) or a point, or programs
    reached through a variable or function — a declared effect covers those (the check's review fails a Kit Spec kit whose
    declared effects understate its code), so a format-1 kit is only as high-impact as its code plainly shows. publish,
    message, purchase, delete and account (`KitEffect.isHighImpact`) make a command ask on the approval card every run
    (`KitCommandRunEffect`, kind `kit-command-run`: plain words "Run a kit command that <effects>"; the card shows the kit, the
    command, its sites or apps, those effects and every input exactly as it runs, hidden characters as code points and a secret
    input — Kit Spec format password/secret, or named, word by word, password, passcode, secret, token, API key, OTP or one-time
    code, or PIN as the whole name, pin-code or pin_number — as "●●●● (hidden)"; only the inputs the command declares, so another
    is never shown or kept with a parked card (it never reaches the script either); no
    Always allow and no spoken verb, so only a click or an exact typed answer). The `kit` tool asks before it runs one
    (`performAfterTheUsersYes`): in a turn the card waits and its own run is attached to it
    (`KitCommandRunPerformer.attach`, as connectors do), so an allowed run goes through the tool's usual path — never handed to
    the screen agent or repaired after a failure, which would do it again —, and "Don't allow" tells the Elf plainly it wasn't
    done; a background task parks on the card (saved as carrying it out before it runs, like any kind) and its answer runs the
    command in the performer through the runner; an agent command, a chain's step or a secret input runs only while the user is
    here (a parked card would end the run or keep the secret on disk), and a kit repair (`ElfToolContext.isKitRepairRun`) never
    runs one. A run the tool refuses before it starts (action mode or Accessibility changed, the kit can't run now, no screen
    agent) is marked as never started, so the card's log entry and the Elf say it wasn't done. The performer's precondition —
    the kit not turned off, the command there, its trust allowing it and its fingerprint the card's — holds before it runs, and
    `KitCommandRunner.run` refuses a high-impact command without the card's `KitHighImpactRunApproval` (that command, those
    inputs, those files), for every caller (chains, the saver's trial runs, repairs, "Set up for me"), saying only that it
    wasn't run and trying again the same way won't run it; a save never trial-runs one (a trial that sends or deletes is a real
    effect): `KitCommandSaver` keeps it after its check without a trial (`highImpactEffects(of:)`), the tool's result says so
    (`SaveCommandTool.highImpactTrialSkippedNote`), and its first real run asks on the card; built-in and official kits follow the same rule and have no high-impact command today. The gate writes the
    one action-log entry (kind and length, never the inputs), so the runner doesn't log an approved run again. Stopping a task
    stops its parked command's run (`stop(requestIdentifier:)`).
  - **The `kit` tool** (`KitTool`, group `.kits`): offered to Elfs whose model calls tools (and to background runs the user let use the
    screen) when a kit is in use, with the kits listed in the prompt after the skills (`ElfPromptContext.kitsSection`, 4,000-character
    index: `kit (description): command(input, optional?)`; a kit whose check hasn't passed is listed by its slug and command signatures
    only, `KitLibrary.readKitsForPromptIndex`). `kit(command: "kit/command", inputs)` runs it and returns "kit/command done: <its last
    line>"; a kit's name alone lists its commands. Screen-acting kinds need action mode and Accessibility; a run marks the turn as
    having acted on the screen and drops earlier pointing. By kind: terminal and screen run their script; an agent command's brief goes
    to the screen agent (`ScreenWorkForTurn.handOver` with the command's description, inputs, hints, kit notes and done-when; done only
    when the agent reports done); a chain runs its commands in order (at most 10, never another chain, each command's kit in use and
    checked) and stops at the first that doesn't finish; a page command runs its code through the extension (below). A failed screen or
    page command goes to the screen agent too, with why it stopped (fenced as content, like a command's output; a page command then
    gets a "Done by hand" note, never a rewrite). A run refused before it started (`wasRefusedBeforeStarting`: elfhub's own words) is
    neither counted, logged nor handed over. The same fence covers a background repair's "What was wrong", a save's failed first run
    (`not saved: its first run didn't work: …`), a refused save's check reason (`it didn't pass elfhub's check: …`) and a failed
    check's reason ("What the check said", cut to 300 characters first, in the runner's and the kit tool's refusals). A result whose
    summary is elfhub's own advice (a trial's completeness check: `KitCommandResult.summaryIsSafeToPassPlain`) goes to the Elf plain,
    with only a second run's words fenced inside its sentence. Every card (`SavedKitActivity.finish` and `addProgressLine`) shows
    fenced text plain, through `UntrustedContentFence.textForPeople`: each fence replaced by its content and its description line
    dropped; never for text sent to a model. A kit that hasn't passed its check is listed by slugs only (`KitTool.commandListing`).
    Page commands need action mode, not Accessibility. Agent and chain runs are counted and logged like scripts
    (`KitCommandRunner.recordRunWithoutScript`). Kits the user turned off don't exist for Elfs (`KitLibrary.readKitsInUse`). Refused on
    the last round, like a hand-over. Each run, save (save_command, save_as) and inspection reports a `SavedKitActivity` through the
    turn's `reportKitActivity` (`KitActivityReport`: running, its progress lines and check notes, then done / failed / stopped with the
    start of its result or reason; "Done by the screen agent" when handed over), shown under the reply (`KitActivityCard`); background
    tasks pass none. A page command's whole result, and the whole output of a command that declares `outputs`, comes back to the Elf
    (`KitTool.resultForModel`, at most 20,000 characters); others report their last line. save_command returns its first run's result
    too, so a page command written for a question answers it at once (save_command's description says the first run's result comes
    back).
  - **inspect_page** (`KitInspectPageTool.swift`, group `.kits`, offered only with action mode on and the extension connected, and refused
    if action mode is off when it runs; a turn's first outline ends with how to write a page command, `InspectPageTool.pageCommandManual`,
    which is no longer in save_command's description): a page's structure for writing page code — the `address` opened first (else the tab
    in front): a page the Elf was led to or one of its checked kits' sites; never a private website, this Mac or its network
    (`ElfToolContext.fetchPageURLPolicy`, the sites of kits whose commands may run, `KitPageCodeRules.isOnThisMacOrItsNetwork`; refused
    before its card, `InspectPageTool.addressNotAllowedRefusal` / `privateNetworkRefusal`) — through `KitPageCodeRunner.inspectPage` (the
    same browser and tab steps as page code; never a private website or app, checked before and on the address the outline comes back from;
    a page it opened that ends up on this Mac or its network isn't outlined, while the user's own tab in front is read wherever it is, as
    read_page reads it), then the extension's read-only "pageOutline" (`page_map.js` `readPageOutline`: one line per element, `tag#id.class`
    (3 classes of at most 40 characters), role / aria-label / data-testid / name / type / placeholder / title / alt, a link's path, its own
    text up to 80 characters, "password field" but never a value, and never a text area's or an editor's own text, an editor's children, or
    a link, heading, list or label inside an editor (the page facts skip what `isContentEditable` covers, and a heading or label that holds
    an editor or a text area); plain one-child wrappers folded; a run of siblings alike shown 3 times and "(N more …)"; hidden elements and
    scripts left out; at most 1,500 lines or 40,000 characters; `within` a CSS selector for one part). Page code also gets
    `elfhub.findAll(selector)`, `elfhub.text(element)`, and (1.6.0) `elfhub.loadAll(itemSelector, {total, moreButton, container,
    maxItems})`: it loads one list, not the page — its last item into view (what loads more on a page that loads as it scrolls) and the
    list's own "Show more" (within the list's container, the deepest element holding every item, or its parent; a kit's `moreButton`
    selector too is pressed only when the element is a "Show more", "Load more" or "View more" button, enabled and visible and not a link,
    as in the default search) — until nothing more comes after 3 nudges and 1.5 s, the `total` given is reached, or time runs out; it never
    scrolls the page to its end (an endless page, like LinkedIn's suggestions under the invitations, would load for ever). It returns
    `{items, complete, reason, shownCount}` (the count the page shows in a selected tab or heading just before the list; reported, never
    used to stop), and every load is reported back as `lists`. `elfhub.scrollToEnd()` goes down the page a screen at a time, at most 12. The
    outline starts with facts (screens tall, what scrolls, buttons that load more, counts the page shows, and its lists: runs of 3+ siblings
    alike with the label before them); `load_all` loads the page first (`page_map.js` `loadWholePage`: a screen at a time, at most 12
    screens or 15 s, no 450 ms round started that the time left can't hold (checked after the end is looked for, so a page quiet at its end
    in the last round is still complete), only a round that scrolled the page or an area (moved right after its scroll calls or after its
    wait, so a page that snaps back still uses up its screens) or pressed a button counting as a screen — rounds that only wait for a slow
    list's next batch don't —, "show / load / view more" buttons pressed, never links; it ends `complete` at the end with nothing new for
    1.5 s, `endless` at its 12th screen when the page grew during it (→ an "endless" fact), else neither, `stillGrowing` when it grew during
    the last screen (neither but still growing → a "still loading" fact)). Code that calls the loaders and a whole-page run need 1.6.0, and
    an outline 1.11.0 (`minimumExtensionVersionForCheckedPageCode`: an older one may put a text area's or an editor's text into it); an
    older extension (or "unknown request type") gets "reload it: run chrome/reload-extension or press Reload in Settings"
    (`KitPageCodeRules.isExtensionVersion`).
  - **Personal numbers in what the model reads**: the same numbers are hidden in page outlines and page command results the model
    reads. `InspectPageTool.hidesPersonalNumbers` (default: the screenshot setting) hides them in the outline and its title
    (`SensitiveIdentifierDetector.textHidingPersonalNumbers`, before the fence goes on; a cut outline loses its partial last line first,
    so a number split by the cut can't stay); `KitTool.resultForModel` and `failureReasonForModel` do the same for a run's output,
    summary and failure (`standardOutput` itself stays whole for chains and counts). The activity record keeps the masked text, because
    a record can later reach the model through chat history.
  - **Whole lists** (`KitCompletenessRules`): a run reports whether the page went on below what the code loaded, whether it
    loaded more, and how each `loadAll` ended; one that didn't finish (`KitPageCodeRules.listLoadingProblem`: "31 loaded of the 32 the
    page shows (out of time…)") makes the run incomplete and the code at fault, and a save is refused with it. A JSON list result (an
    array, or an object's longest array: `listedItemCount`; never text, a date or a "count") from such a page is
    `KitCommandResult.mayBeIncomplete`, and the `kit` tool adds a warning; not for code that passed the check below
    (`KitCommandRunStats.completeListCodeSHA256`, the hash of the saved script, kept only when the second run was made and agreed,
    its whole-page load wasn't cut short or endless and the save was kept; other code has another hash), unless a list load didn't
    finish. Saving a page command (`SaveCommandTool`) runs it a second time with `loadWholePageFirst` (the extension loads the whole
    page before the code), only when its code cannot change the page (`runsSecondTimeWithWholePageLoaded`; code that presses or
    types is never run twice and the result says so), and refuses it when that returns more (`completenessChecked`: "9 as the page
    first loads, 32 after scrolling to its end … use elfhub.loadAll"). The second run's answer says how the load ended
    (`wholePageLoad`, `KitCommandResult.wholePageLoad`: `KitWholePageLoad.complete`, `.endless`, or `.cutShort` when it ran out of
    time or screens; nil from an extension too old to say, taken as complete): when the counts agree but the load was cut short or
    endless, the command is kept with `SaveCommandTool.wholePageNotLoadedNote` and nothing is recorded.
  - **Repairs in the background** (`KitRepair.swift`): with learning on, a page command whose own code failed
    (`KitCommandResult.isTheCodesFault`: it threw, returned nothing or too much, timed out, or a list load didn't finish — never the
    browser not coming forward, the extension or the site in front) or that may be incomplete, and any
    `fix_command` (`FixCommandTool`: the user said an answer was wrong; page and terminal commands, never built-in or official kits;
    refused in a turn whose run of that command came back short because its page was out of sight,
    `ElfTurnEffectLedger.pageWasOutOfSight`, since a repair tests with the page shown, passes and changes nothing; the run is
    counted as failed), asks `CompanionManager.kitRepairQueue` for a repair; the reply comes first — the queue starts its repairs when
    the turn ends (`CompanionTurnPipeline` `onTurnEnded`) or a background task finishes. Only a command whose code is exactly what an
    Elf's kept save wrote is repaired (`KitCommandAuthorship.isElfWritten`, `KitCommandRunStats.elfWrittenCodeSHA256`): the queue
    (`KitRepairQueue`, given the library) never holds a hand-written, imported or user-edited one, `fix_command` answers
    `KitCommandAuthorship.handWrittenRefusal` (after the built-in and official kits' refusal and the kind's answer, once the wrong
    answer is counted as a failed run), and save_command, save_as and save_screen_steps in a background task never replace such code
    (`mayReplaceHandWrittenCode` only in the user's turn). An automatic repair is started once per version of the code
    (`automaticRepairStartedForCodeSHA256`, recorded when the queue starts it); `fix_command` sets `wasAskedByUser` and is not
    limited. Each is an `ElfTask` with `kitRepairCommand`
    for the Elf that ran it (one per command at a time, `ElfTaskScheduler.isKitRepairUnderway`), which gets the kit tools without the
    screen grant, never the web (`outsideToolsForRun`), and an instruction with the command's code and steps (`KitRepairInstruction`: inspect with load_all, rewrite with
    loadAll, save_command under the same kit and command slugs, one sentence for the user, never "updated" unless saved). Its report lands
    in the chat the request came from, titled "fix the <kit> kit's “<command>”" (`ElfTask.title`; reports and lists use
    `ElfTask.displayTitle`, never the instruction with its code). A repair never asks for the screen (`mayRequestScreen` off); its kit
    tools bring the browser forward themselves (through Launch Services, `NSWorkspace.openApplication`, which works while elfhub isn't
    in front). Never in the unit-test host.
  - **Code stays out of the chat**: Elfs say what a command does and returns, never its code, unless the user asks; Settings › Kits
    shows each command's code read only ("View code", `KitCommandCodeSheet`; COMMAND.md for kinds without code).
  - **Reloading the extension** (`BrowserExtensionReloader`, a Reload button on each connected browser and beside the "reload" notice in
    Settings › Tools and capabilities › Browser extension): writes the files again, asks each connected extension of 1.6.0 or later to
    reload itself ("reload" → `chrome.runtime.reload()`), else runs the Chrome kit's `reload-extension` (Chrome's Reload button, DOM id
    `dev-reload-button`, only on unpacked extensions; the first one found when there are several), else says to reload it by hand, and
    waits up to 15 s for it to connect again with the shipped version.
  - **Running** (`KitCommandRunner`): `/bin/sh run.sh` in a scratch folder made for the run and removed after it (`ELFHUB_COMMAND_FOLDER` is
    the command's own folder) with a plain PATH, `ELFHUB_INPUT_<NAME>` per input given (and `ELFHUB_URLENCODED_INPUT_<NAME>`, the same
    value percent-encoded for a web address), and for screen steps `ELFHUB_ACT` (the wrapper),
    `ELFHUB_RUN_TOKEN` and `ELFHUB_ACT_SOCKET`; for every kit also Kit Spec's names for the same values (`KIT_INPUT_<NAME>`,
    `KIT_COMMAND_FOLDER`, and `KIT_ACT` beside `ELFHUB_ACT`); `ELFHUB_EXTENSION_FOLDER` (elfhub's own extension folder) only for a built-in kit as
    shipped; the timeout, Stop (`KitRunStopSignal`) or the task being cancelled ends it and everything it started (each process it started,
    found by parent first, and its process group: SIGTERM, then SIGKILL to the group a second later); output is taken only as it arrives,
    never with a blocking read, and a group still holding the pipes 2 s after the script ended is ended too; the first and last 32 KB of
    output are kept, and the Elf is told when the middle was left out. Done → its last line of output (or "Done."); failed → the failing
    step's reason, else its last stderr line. One action-log entry per run (actionKind `kitCommand`, "the user pressed …" or "<Elf> ran a
    kit command"). `run` refuses a screen or page command with action mode off unless the user's own button started it, and a screen command
    without Accessibility for anyone; a refused run is neither counted nor logged.
  - **Page code** (`KitPageCodeRunner.swift`, through `KitCommandRunner` after the kit's check; the live channel is
    `LiveKitPageCodeChannel`, none in the unit-test host): the code gets `elfhub` (and, from extension 1.14.0, the same frozen
    object as `kit`, in a function of its own so code declaring its own `kit` still runs); a Kit Spec command needs 1.14.0 (an older
    extension gets the reload words, nothing sent) and gets its integer, number and boolean inputs as JSON numbers and booleans
    (`KitSpecFormat.typedInputValues`; the extension keeps only text, finite numbers and booleans); the kit must list `sites` (a Kit Spec command's `site`, one of them,
    narrows them to it for every host check of its run); a `page:` address must be on them and not
    private; the browser is the connected one in front, else the default browser, else the first connected (not a private app). With a
    `page:` and one connection from an extension at 1.8.0 or later (a connection that hasn't said its version yet — as right after
    elfhub starts — gets 2 s to send its hello), the extension opens the page itself ("openTab") in a tab of its own, never taking
    focus and never with the browser brought forward: in the background (`chrome.tabs.create` with active false in the window last
    used, put in a collapsed "elfhub" tab group; a minimized window when there's none), or, with `shownApart`, in a 480 × 640 popup
    window with focused false in the bottom right corner of that window (`KitPageOpening`), so the page is drawn; it waits up to 15 s
    for it to load and returns its id and address, which must be on the page's host (else the tab is closed: "signed out?"). The run is
    addressed to that tab (`tabId`), which the extension runs in without its window being focused, and "closeTab" closes it however the
    run ended (a task of its own, so Stop doesn't skip it; its own window closes with it; the extension keeps a tab the user has gone
    to — the active tab of their window, or a window of its own they went into — out of the group, and closes ones older than 10
    minutes). Out of sight, Chrome doesn't send a page its scroll events, so `elfhub.loadAll` (and `scrollToEnd`) send "scroll" to the
    scrolling boxes around the list's last item and to the page while the tab is hidden, which lets many lists load in the background.
    From 1.12.0 a tab the extension opened hidden (in the background, or in a minimized window of its own; never shown apart or in
    front) also gets its fixed visibility helper (`kit-tab-visibility-helper.js`) in the page's own world at the commit of each top-frame
    page load on one of the kit's own sites (openTab's `siteHosts`, "www." aside, no other subdomain; the opened host alone when none
    came) (`webNavigation.onCommitted`, `userScripts.execute` with world `MAIN`, `injectImmediately` and `documentIds: [documentId]`,
    after any record of the tab still being saved; `addVisibilityHelperAtCommit`, which first checks the worker's in-memory
    `KIT_TABS_OPENED_HIDDEN` and ends there for any other tab; a document is written down as holding it only when it ran there and is
    still the tab's latest, and never gets it twice): the page reads as visible, and while the tab is really hidden its
    IntersectionObservers hear that what they watch is in view (on observe and every 500 ms; watched elements held weakly, detached ones
    dropped). The helper gives the page its own back, and stops its timer, once the page is really on screen or on the extension's stop
    event, sent to a tab `closeOpenedTab` kept for the user (`stopVisibilityHelperIn`). A worker woken only for commits in other tabs
    doesn't connect to elfhub at its start (`connectToElfhubAtStart`). The kit's code still sees the real visibility; a run answers
    `visibilityHelper: true` only when the document its code ran in got the helper (`pageHeldTheVisibilityHelper`;
    `KitCommandResult.ranWithVisibilityHelper`, never assumed for a failed run).
    When a run with the helper still stopped short (`KitPageCodeRules.helperFellShort`), the shown-apart run that follows asks, before
    its code runs, for its small window (where openTab's `windowBounds` says it went, with its page's `windowTitle`) to be lifted when
    other apps' ordinary windows cover more than half of it, only while the browser isn't the app in front (`KitPageWindowRaiser`:
    CGWindowList, the one browser window whose frame and title match, then AXRaise on that window, never activating the browser;
    the card says "its small window was behind other windows, so it was lifted above them, without bringing the browser forward").
    Placement (`KitPagePlacement`, from `KitLibrary.pagePlacement`): a run in the background that loaded a list there
    (`loadedWhileHidden`), failed by its own code, or left a list unfinished runs once more shown apart (only code that presses,
    submits and types nothing, whatever it declares: `mayRunPageCodeAgainAutomatically`; `elfhub.loadAll`'s own presses don't count),
    and `KitPageCodeRules.placementLesson` keeps what that showed in .stats.json (`pagePlacementLesson`: needsShowing when the shown
    run got more or worked where the background didn't, worksInBackground when it got the same, nothing when the shown run failed or
    its window was out of sight too; cleared by `writeCommand`; an earlier "needsFront" reads as nothing); the Elf gets whichever of
    the two runs listed more (`KitPageCodeRules.betterResult`: the background's when the shown run failed or got fewer items).
    With the visibility helper (1.12.0): a background run whose lists all finished and loaded exactly the counts their page shows
    (`KitPageCodeRules.listCountVerdict`: more than the page shows is unknown; `helperGotTheWholeList`) is run once more in the
    background, for code that may run twice, and when both agree (`backgroundRunsAgree`) needs no shown run and is learnt as
    worksInBackground; runs that don't agree are compared shown apart as before (already worksInBackground: one run); a list
    out of sight that ended below its page's count may be incomplete (and counts as the helper falling short); a shown run that then
    gets more is learnt as `needsShowingEvenWithTheHelper` (shown apart from then on), while needsShowing now means learnt without the
    helper (every lesson from before 1.12.0; raw values unchanged, so old .stats.json files still decode): `KitLibrary.pagePlacement`
    gives `.shownApartUntilTriedWithTheHelper`, which runs in the background first when the chosen browser's one connection is 1.12.0
    or later and the code may run a second time, else shown apart; when that background run can't tell (no count reached or missed),
    a run shown apart settles it. A failed background run is never taken to have had the helper (it brings no answer to say). The
    whole-page run of the completeness check, and inspect_page with load_all, always open shown apart. Out of sight, a list that stops
    growing for 5 s ends there, even with a "Show more" button ("it stopped growing while the page was out of sight"; extension 1.9.0),
    instead of waiting out the command's time. A list still unfinished out of sight (even its own window behind others) isn't repaired:
    the Elf is told the site loads the rest only on screen (`KitCompletenessRules.outOfSightWarning`) and to offer to run it again with
    the page shown, and a save checked that way is refused as unknowable, not blamed on the code. Only once the user says yes does the
    Elf pass `show_page: true` to the kit tool (a page command, not inside a chain): one run (`KitPageOpening.shownInFront`; an
    extension at 1.8.0 gets the reload notice, and without a tab of its own it takes the front path as any run does) in the small
    window with `takesFocus`, which the extension opens focused, and the browser brought to the front; once its tab is closed, if the
    browser is still in front, the app the user was in comes back (`KitPageCodeChannel.bringBack`, Launch Services). The extension
    closes that window even though it has focus, and nothing is learnt from the run. Without a `page:`, with an older extension, or
    with several profiles connected (only the window in front tells which): the browser brought to the front, the `page:` address
    opened through macOS and the focused window's tab must reach its host within 15 s, and the card says why
    (`KitPageCodeRules.reasonForOpeningInFront`). The tab (from a ping; exactly one connection must answer for a focused window) must
    be on one of the kit's sites (host or a subdomain, "www." aside), not private, not on this Mac or its network whatever the kit
    lists (`KitPageCodeRules.isOnThisMacOrItsNetwork`, checked on the `page:` address before it's opened too;
    `KitPageCodeRules.privateNetworkRefusal(host:)`). That rule takes in `FetchPageURLPolicy.isPrivateNetworkHost` and goes further,
    since the browser looks names up and reads numbers its own way: every IP literal, public or not (IPv6, and any host whose last
    label is a number in decimal, octal or hex, as `0x7f.1`, `127.1`, `2130706433`), one-word names, localhost and names under
    `.localhost`, `.local`, `.lan`, `.home.arpa`, `.internal` or `.intranet`. A public name that resolves to a private address still
    loads (nothing resolves it first). `userScriptsAllowed` must be true (else the reason names chrome/allow-user-scripts). The kit
    card says "in a background tab", "in a small window of its own…", or why it ran in front. Then "runPageCode"
    (`BrowserExtensionBridge.request(_:fields:on:timeoutSeconds:)`) with the code, inputs, that host and the time left, only to an
    extension at 1.11.0 or later (`KitPageCodeRules.minimumExtensionVersionForCheckedPageCode`; an older one gets the reload notice and
    no code); the extension (`userScripts` permission) checks the window is focused (or the tab is one it opened) and the tab still on
    that host (refusing early), runs the code with `userScripts.execute` in the world `elfhub-kit-commands` (policy `script-src 'self';
    object-src 'none'; connect-src 'none'`), wrapped in an async function given `elfhub` (`inputs`, `find`, `waitFor(selector, ms)`,
    `sleep`, `timeLeft`, all within the command's time), and returns `{resultJSON, url}` (at most 64,000 characters; dropped when it
    holds the text of a field page_map.js counts as a password (`elfhubIsPasswordLike`: password, one-time-code or card fields, or one
    the page masks with CSS; every one, with no cap; a masked contenteditable by its `textContent`, its `innerText` too when that
    differs and holds more than mask characters, since the mask renders as bullets), read before and after from its isolated world in
    every frame (`injectImmediately`, not waiting for subframes to load, after page_map.js went into the main frame alone and waited
    for its document), though the code runs in the main frame only; a main frame whose fields can't be read runs nothing before, or
    drops the answer after, never as the code's fault; an error holding it is dropped too, any other reported to 300 characters, and a
    list's reason leaves only as one of loadAll's own sentences, `LIST_LOAD_REASONS`, else "it stopped" — all in `pageCodeAnswer`). The
    page is still on the host elfhub named, checked inside the injected code (the wrapper's first statements compare
    `location.hostname`, a host it can't read counting as another one, and answer `wrongHost` before any of the code runs; the
    whole-page load of the completeness check, `elfhubLoadWholePage(ms, expectedHost)`, doesn't scroll a page on another host), and its
    address checked again by elfhub before the result is used: `url` is the page's own `location.href` at the end of the run, and a
    missing one, a private website, this Mac or its network, or a host off the kit's sites drops the result ("the page moved to <host>
    while <command> ran"), never as the code's fault. The result reads as its text, "Done." for nothing, or JSON; Stop and cancellation
    end the wait (the code itself runs to its own time limit in the page). The extension's own timeout (`handleRequest`) marks the
    request (`requestExpiry`), and `runPageCode` checks the mark after each wait (`throwIfTheRequestExpired`: the tab, the whole-page
    load, the password read, setting up the world), as `pageOutline` does after its tab and `runInTab` once page_map.js is in (before
    the whole-page load or the outline runs), so a late answer never loads the page, reads its outline or runs the code after elfhub
    was told the request failed. `save_command` saves page code too (`kind: page`, with `page` or `site`). `elfhub act check
    browser-extension-user-scripts` waits until a ping says the extension may run it.
  - **Screen steps** (`elfhub act`): `ElfhubEntryPoint` runs the binary as `KitActCommandLine` when started as `elfhub act …` (before
    AppKit), which sends one framed JSON request (`KitActProtocol`: open-url, open-app, wait [--gone], state, click [--count, --right,
    --keys], hover, drag, keys, type, check frontmost / page-address / browser-extension-connected / browser-extension-user-scripts,
    progress, menu (an app's menu command by its path of 2–6 titles, `--app` required, no element; chosen through
    `MenuBarCommandPerformer` only while that app's menu bar is in front, after the hard lines; a browser's menus refused as for the
    screen agent; a third-party kit's item that logs out, locks, shuts down, restarts or sleeps the Mac refused, and the static check
    blocks such a menu or keys line in any kit; Paste under a password field or Secure Event Input refused; its app level click when
    the item only changes the view, else full); elements by `--dom-id`, `--role`/`--title` (with `--near x,y`: of several controls with one role and name, the one within
    24 points of `--near`, else none; without it the first), `--open-panel`, `--go-to-folder-field`) to `KitActServer`
    (~/Library/Application Support/elfhub/kit-act.sock; the wrapper is KitRuntime/elfhub-act). It accepts only this user's process
    running elfhub's own binary (`KitActPeerRules`) with a live run's token; started at launch, never in the unit-test host.
    open-url opens only an http or https address not on this Mac or its network (`KitPageCodeRules.isOnThisMacOrItsNetwork`) or the
    built-in Chrome kit's own two pages (chrome://extensions and elfhub's extension's details), matched whole; file: and every other
    scheme are refused.
    `KitScreenActionExecutor` performs each step behind `KitScreenControlling` (real one: `AccessibilityKitScreenController`; elements
    found by DOM id, else role and title, page first then window — `AccessibilityElementMatching`): before each, the run hasn't been
    stopped, hasn't ended and is within its time — asked again right before the action and before every typed character —,
    Accessibility, screen unlocked, app not private, and for clicks / keys / text the app in front, and every page the element or the
    keyboard focus is in, and the tab's own page (the main window's first web area), not a private website and, in a browser, each a
    page that can be told (`AccessibilityElementMatching.pageChain`: every web area among its own parents up to the application
    element, a frame with each page around it, which also makes the element web content; an AXURL that's missing, empty or not an
    address, or a walk past its 256-node cap, is a page that can't be told, and so is an element the page search found whose walk read
    no web area (`KitPageChain.forAnElementFoundUnderAWebArea`: still web content, never AXPress); a drag by an offset is judged by
    what's at its drop point; the focus in no page, as with the folder picker open, adds none); `check page-address` reads the tab's
    own page; text is never typed, and keys never pressed, into a password field; under Secure Event Input only a ⌘ or ⌃ shortcut goes
    through, never paste (⌘V). Typing stops at the next character when the run is stopped, ends (`KitActServer.endSession` marks its
    session ended before the pointer goes back) or runs out of time, the screen locks, the app leaves the front or Secure Event Input
    comes on, and the step answers why; `elfhub act` waits for a `type` step's answer as long as its text takes
    (`KitActCommandLine.answerTimeoutInSeconds`: 20 ms a character, 30–300 s, plus 10 s). Web content gets a real pointer click at the
    element's centre (scrolled into view and checked on top first, `AccessibilityBrowserPageSource.isOnTop`), native controls AXPress;
    waits poll every 0.1 s (5 s by default, at most 30 s); the pointer goes back when the run ends.
- **Screenshot Geometry**: `ScreenshotGeometry` sizes every capture to the active model's image limits (`ModelVisionProfile`, derived from
  `ProviderConfiguration`) — never larger, since oversized images are silently resized by providers and coordinates drift.
- **Event Bus**: `CompanionEventBus` carries turn/speech/guidance/action events from `CompanionManager` and `ScreenActionCoordinator` to
  `ScreenGuidanceOverlayModel`, which owns all on-screen timing (and to `GuidedTutorialController`, the notepad events to
  `NotepadPanelManager`, and cards on screen to `ScreenCardPanelManager`'s `ScreenCardsController`). The overlay never reads `CompanionManager` state directly — a future agent loop can drive it by emitting the same
  events.
- **Concurrency**: `@MainActor` isolation (default actor isolation is MainActor), async/await throughout
- **Brand and design system**: the app follows the elfhub brand guide, version 3 (decided 29 November 2026; it lives in the website repo's
  `BRAND GUIDE/` folder: `DESIGN.md` has every value, `CONTENT.md` the writing rules). `DesignSystem.swift` is the single source of colours,
  type, radii, shadows, motion and the shared controls, and every screen uses its `DS` tokens; `BrandSourceLintTests` fails on a raw value
  written anywhere else. The interface stays quiet: the native window, sidebar and menus, SF Pro at a compact 14 pt, flat surfaces with
  hairlines, colour only where it means something and one main button to a view.
  - **Colour**: `DS.Colors` are dynamic light/dark colours (`Color(lightHex:darkHex:)`, resolved against the view's colour scheme, so
    `.environment(\.colorScheme, .dark)` gives a view the dark values); the app follows the system appearance. The neutrals are cool slate
    with a faint blue cast, never warm grey: `background` (the page, `#F7F8FB` in light, `#0E131A` in dark), `surface1` (cards, fields,
    popovers, the composer), `surface2` (quiet panels, table headers, inline code, the sidebar and your chat bubbles), `borderSubtle`
    (hairlines, card outlines) and `borderStrong` (field outlines, secondary buttons), with `textPrimary`, `textSecondary` and
    `textTertiary` for text, each at least 4.5 to 1 on the page, cards and quiet panels in both appearances (`BrandContrastTests`).
    `contrastTint` (ink in light, white in dark) at low opacity is the wash that works on both: `hoverWash` is 6% and `pressedWash` 10%.
    There is no third surface.
  - **Igloo Blue** (`#0D66DA`) is the one accent, and it means one of five things: the one main button, the selected item, a link, the focus
    ring or a switched-on control, and "working". A solid fill behind a white label is `accent` (`#0D66DA` in both appearances, 5.34 to 1
    under white; `accentHover` `#0C53C9`); blue as text, an icon or a 1 pt outline is `accentText` (`#0D66DA` in light, the lighter
    `#4C90EA` in dark; `accentTextHover`); `accentSubtle` and `accentSubtleText` are the selected row and soft badges; `focusRing`
    (`#1F74E3`, `#84B4F3` in dark) is the focus ring, and `focusRingOnColor` (white) the one on blue or night. `controlTint` is `accent`,
    and the `AccentColor` asset is the same `#0D66DA` in light and dark, so native toggles, pickers, progress bars and the system's own
    focus ring are Igloo Blue. Blue is a background in one place, the welcome screen (`welcomeGroundTop` to `welcomeGroundBottom`, `#0D66DA`
    to `#0C53C9`, the same in dark), never the ground of a sidebar, toolbar, panel, card or chat bubble. Text-only actions such as "Undo"
    and "+ Add a model" count as links. The blue the code has outside the five meanings today is the main Elf's avatar (`mainElfAvatarFill`,
    the app icon's blue) and the deep blue among the six `elfAvatarFills`, the usage chart's first series (`chartSeries1`) and the limit
    meter's fill while it is under the limit, the user's own ink (`overlayUserInk`, `#1F74E3`, which `UserInkAppearance.inkCGColor` burns
    into screenshots, and the status pill's dictating dot; `BrandSourceLintTests` pins the ink colours together), the current step's bar in
    the tutorial, and on the Support sheet (`SupportViews.swift`) the soft-blue icon tiles (`accentText` on `accentSubtle`) on every row and
    the recommended row's blue edge and `.info` "Recommended" badge, which mark the preferred way to get help. A new blue use outside the
    five goes on this list. Annotation Orange (`DS.Colors.annotate`, `#EA580C`, `#FB923C` in dark) is the Elf's pen, only for what an Elf
    draws on the screen and the listening dot in the status pill, which follows the microphone — never a button, badge or warning.
  - **Night and status**: `night` (`#1F1E4A`, the igloo's doorway, the same in both appearances) is where a surface is dark on purpose —
    tooltips, the status pill and the live captions — with `textOnNight`, `textOnNightMuted` (white at 60%), `hairlineOnNight` and
    `keycapFillOnNight`; it also tints the shadows in light. Status is green (`success`) for ended well, amber (`warning`) for waiting on a
    person, red (`destructive`, text `destructiveText`; the solid fill only to confirm something destructive) for ended badly and blue for
    working, each with a soft fill and border and its word always shown; `violet` is for category tags only. The usage chart alone uses
    `chartSeries1`–`chartSeries4` (blue, green, violet, pink) and `chartSeriesOther` (slate), a palette validated for colour-vision
    deficiency on the light and dark card surfaces — 2 and 4 are low-contrast in light, so the chart always has its legend, hover readout
    and the provider cards as its table. A reply's chart card never draws in blue (it keeps its five meanings): one series in
    `replyChartSingleSeries` (slate ink), two or more in `replyChartSeries1`–`4` (teal, violet, pink, ochre), with a legend; that
    palette passes every dataviz check on the light and dark card surfaces (a ruling the owner can revisit).
  - **Type**: SF Pro, the system font (`DS.Typography.interface(size:weight:)`, nothing bundled; chosen over the guide's Inter, see
    `architecture-decisions.md`), for everything you read and press, in the scale 10, 11, 12, 13, 14, 15 and 18 pt (the lint allows no other
    literal size); a symbol larger than text is `DS.Typography.icon(_:)` at a `DS.IconSize` (regular 16, hero 32); `dsLabelStyle()` is 12 pt
    semibold in sentence case with no tracking. Two OFL typefaces are bundled (`elfhub/Fonts/`, registered on first use by `BrandFonts`):
    JetBrains Mono for keys and code (`DS.Typography.mono`; `literalMono` has contextual alternates off, for text a person edits or copies
    as typed: the error report's issue) and Fraunces, at weight 430, SOFT 100, WONK 0, its optical size following the point size and
    tracking −0.03 em (`BrandFonts.frauncesDisplayFont` sets the weight, softness, wonkiness and optical size at runtime; `dsDisplayHeading`
    applies the tracking, from `DS.Typography.frauncesTracking(size:)`), only at the three `DS.Typography.DisplaySize` sizes and always
    through `dsDisplayHeading(size:)`: the welcome's title (40), a main view's title (30: a page's title in
    `MainAppPage`, an onboarding step's `OnboardingStepHeading`, the tutorial's, and `ElfPageHeader`'s name beside a large avatar, which no view
    uses now: the profile's header has a small one) and an empty
    chat's heading (24, "What can <name> help with?"). Below 24 pt `fraunces(size:)` falls back to SF Pro semibold. Fraunces draws Latin
    only: when the app's language is written in another script (`DS.Typography.displayHeadingsUseFraunces`, from the language's likely
    script: Hindi is Deva), the same headings are SF Pro semibold with no tracking. Nothing sits above a
    heading — no eyebrow, number or small capitals — and a heading is one colour.
  - **Shape and depth**: `DS.Spacing` is the 4 pt grid (4, 8, 12, 16, 20, 24, 32). `DS.CornerRadius`, always drawn `.continuous`: 6
    (`small`: tooltips, keycaps), 8 (`medium` or `control`: buttons, fields, rows, Elf avatars), 12 (`large` or `card`: cards), 16
    (`dialog`: dialogs and floating panels, the notepad) and `pill` (fully round: badges, the status pill, people's avatars), plus the usage
    chart's own `chartBarCap` 4 and `chartSwatch` 2; there are no snow panels and no 24 or 28 pt radii, as onboarding has no pictures to sit
    on them. A card that sits has a hairline and no shadow (`dsCard()`); only what floats has both: `DS.ShadowLevel` through `dsShadow`
    (small, medium, large and extraLarge, night at 6, 8, 10 and 14% in light and black at 30, 35, 40 and 50% in dark) and
    `DS.OverlayShadowLevel` through `dsOverlayShadow` (`.mark` and `.panel`, black in both appearances: what is drawn on the person's
    screen).
  - **Motion**: `DS.Motion` has one easing, cubic-bezier(0.2, 0.8, 0.2, 1), at 120 ms (`fast`: colour, border, shadow, hover, focus), 200 ms
    (`base`) and 400 ms (`slow`), and the few fixed timings of a state: `spinnerRotation`, `pointerPulse` and `audioLevel`. Every animation
    takes its timing from `DS.Motion` and none runs with Reduce Motion: through `DS.Motion.animation(_:reduceMotion:)`, except
    `ScreenAnnotationShapeView`, which calls `withAnimation(DS.Motion.slow)` behind its own Reduce Motion guard. A pressed button shrinks to
    98% over the fast timing (`DS.Motion.pressScale`; not with Reduce Motion) and a hover changes colour only. Nothing fades or slides in by
    itself, with two named exceptions: the welcome's one arrival (`DS.Motion.arrival(duration:delay:)`, cubic-bezier(0.23, 1, 0.32, 1)),
    and "Pen draws" (decided 2026-12-18, Show S2): while a reply is spoken, the Elf's pen draws each mark stroke by stroke as its sentence
    is said (`ScreenMarkTimeline` → `PlacedAnnotation.drawProgress` → `trim` in `ScreenAnnotationShapeView`, smoothed between the voice's
    word steps over `DS.Motion.fast`; labels and note text go on whole, with no animation on their opacity); with Reduce Motion a mark appears whole when its sentence starts, and with no speech marks appear
    whole as before. Otherwise what appears in answer to a turn — an Elf's marks, the status pill and captions, the lines an Elf writes
    into the notepad — comes with its event, not with time. Nothing decorative loops: only the spinner and the listening dot, which show state.
  - **Buttons, badges and keys**: `DSButtonStyle` kinds are `primary` (solid `accent`, white label: the one main action in a view),
    `secondary` (surface, `borderStrong` outline), `ghost`, `danger` (solid red, only to confirm something destructive),
    `destructiveSecondary` (secondary with a red label: the first click toward something destructive, which then confirms with `.danger`)
    and, only on blue or night, `inverted` (white, night label) and `invertedOutline` (a white outline); 32 pt tall, or 28 pt `.small`, 8 pt
    corners, half strength when disabled (`DS.Colors.disabledOpacity`). Keyboard focus keeps the system's ring on every kind, so it can
    never go missing, and `inverted` and `invertedOutline` add a white 2 pt ring of their own (`DSButtonKind.drawsOwnFocusRing`), since the
    system's blue ring would vanish on blue. `DSIconButtonStyle` (its tooltip is also its accessibility label), `DSTooltipLabel` (night, 13
    pt, 6 pt corners, at most 240 pt wide), `DSStatusBadge` (`DSStatusTone`: a 6 pt dot and a 13 pt medium word on the tone's soft fill; the
    neutral tone adds a 1 pt `borderSubtle` edge so it stays a pill on a quiet-panel row; the small lowercase pills on model rows, "sees
    screen", "needs key", `ModelProviderBadgeView`, take the same tone colours without a dot), `DSKeycap` (JetBrains Mono 11 medium, 6 pt
    corners, on `surface1` with a `borderStrong` outline, or white on `keycapFillOnNight` when `isOnNight`; its text is drawn as given, so
    "Esc" is never "ESC", and the lint fails a key written in lowercase) and `DSFactList` (one fact to a row, each led by a small check mark
    in the text colour; VoiceOver reads the fact alone, never the tick). Every outlined capsule (badges, the status pill, the Elf's labels,
    the permission pills) has circular ends, `Capsule(style: .circular)`: continuous corners overshoot a pill's height and show as ticks
    at its ends once outlined (`BrandSourceLintTests` fails one written otherwise).
  - **Fields**: every labelled form field wears `dsFieldChrome()`, never `.roundedBorder` (`DSTextField` adds its label and an error line);
    the exceptions are the chat composer (`TextChatView.swift`), the stream's search field in the header band (`StreamSearchBar.swift`,
    beside its own magnifier), each styled for its place, and the `TextEditor`s, which draw their own box. The
    chrome is 32 pt tall (38 when `isProminent`; `isMultiline:` for a `TextField(axis: .vertical)` is 32 pt at least and grows with its
    lines), 8 pt corners, a `surface1` fill (`surface2` while disabled) and a 1 pt `borderStrong` outline that turns `accentText` while the
    field has the keyboard, with a 3 pt ring at 25% around it, or `destructiveText` with an error (`DSFieldChrome`; `focusState:` takes the
    place of `.focused(…)` on a field whose caller reads or sets its focus). `DSFieldLabel` and `DSLabelledField` (13 pt medium,
    `textSecondary`, 6 pt above the control) give the one label of every form field, picker, segmented, date or time control, by visible
    text and never by its placeholder alone; `LayerFieldLabel` (12 pt semibold) only heads a section, a card or a group of several controls.
    A search field in a sheet takes no label but `hasSearchGlyph: true` (a magnifier before its text) and an `.accessibilityLabel`. What an
    empty field shows is an example of what to type, never the field's name. Every field's `prompt:` is `DS.noFieldPrompt` (nothing: a
    field with no prompt draws its title inside itself, as dark as typed text), and the example is drawn over the field by
    `dsFieldExample(_:isShown:isMultiline:)`, put straight on the `TextField` before its font, while its text is empty: verbatim (an
    address never turns into a link), in the tertiary colour (`DSFieldChrome.promptColor`), taking no clicks and hidden from VoiceOver.
    Not the field's own prompt, because macOS 26 and earlier draw a prompt in the system's placeholder grey whatever colour it carries
    (measured on the CI runner: nearly as strong as typed text in dark mode); only macOS 27 honours it. The `TextField`'s title stays its
    name for VoiceOver, and a field for a secret, or one with no example evident, has no `dsFieldExample`.
    `DSTextField(label:example:text:)` and `ElfCommittingTextField(fieldName:example:)` do the same; a `DSTextField` with no label is made
    with `init(unlabelled:…)`, which asks for its VoiceOver name. The lint fails a `TextField` or `SecureField` without `DS.noFieldPrompt`.
  - **The main window**: the sidebar is the quiet panel (`DS.Colors.sidebar`, which is `surface2`) with a hairline on its trailing edge; its
    header is the flat glyph (`MenuBarIcon` as a template image) and `BrandWordmark`, never typed text, since the igloo is never drawn under
    28 pt. Rows (`SidebarRowButton`, `SidebarMenuRow` and the chat rows, in the states of `SidebarRowState`) rest as a muted label on
    nothing, hover as the strong label on the 6% wash, and are selected as an `accentSubtle` fill with an `accentSubtleText` label and an
    `accentText` leading icon, at 8 pt corners. There is one selected row per sidebar, the page or chat actually shown; the footer row of
    the area that is open (Settings or Support while it shows, `SidebarRowState.currentArea`) is only the strong text colour, with no fill
    and no blue; trailing glyphs (overview, delete) keep their text colours and are never blue, and an Elf's avatar keeps its own fill. The
    voice chooser and a run's replay steps pick their row the same way. The detail pane gives unstyled buttons `DSButtonStyle(.secondary,
    .small)` and tints native controls with `controlTint`; every page's title is a main view's title. Chat replies show the Elf's
    `ElfAvatar` and your `PersonAvatar`: your messages sit on a `surface2` bubble (exactly as typed, and never a blue bubble) and the Elf's
    reply on the page, rendered as markdown — headings, lists, quotes, code and inline styles through `NotepadContentView(textStyle:
    .chatReply)`; links open only web pages or email, and errors and placeholders stay plain text (`TextChatView.rendersAsMarkdown`) — in
    one centred reading column (`TextChatView.readingColumnWidth`, 760 pt). Reply cards draw in place within that markdown
    (`ReplyMarkdownWithCardsView`; see **Reply cards**). The composer is one rounded box with a 1 pt `borderStrong`
    border, `accentText` while its field has the keyboard, the Elf picker and a send button in `accent`; an empty chat is headed by a
    Fraunces question in the Elf's name. Task states use `DSStatusBadge` with `ElfTaskStatus.statusTone`; `InUseBadge`
    (`ModelLayerComponents.swift`) is the one "In use" marker on the Models page, on the provider row in use in each layer
    (`ModelProviderRow`, which also takes a blue edge) and on the on-device model in use. The action consent card is an approval card with
    an amber left edge ("Go ahead" primary, Cancel secondary; `ScreenActionConsentCard`); the separate approval popup
    (`ScreenActionApprovalPanel`) is where Cancel carries an `Esc` keycap. Emoji no longer appear in the interface (the field stays
    in elf.json and `.elf` files for compatibility).
  - **Avatars**: Elfs are drawn as `ElfAvatar`: the picture the user chose for it (`.elfhub/avatar.png`, any Elf, main included), else white
    initials on a rounded square (8 pt corners at most). The main Elf is always on Igloo Blue (`DS.Colors.mainElfAvatarFill`, the icon's
    blue; its `avatarColorIndex` is ignored and it has no colour picker); a side Elf is on one of the brand's six fills
    (`DS.Colors.elfAvatarFills`: `#0A3F9A` deep blue, `#0F766E` teal, `#6D5BD0` violet, `#9A6B1F` amber, `#B4505A` rose and `#1F1E4A` night;
    `ElfConfiguration.Identity.avatarColorIndex`, else picked from the id by `ElfAvatarAppearance`), so an existing Elf keeps its slot and
    changes colour. People are `PersonAvatar` (a circle on `personAvatarFill`, `#1E293B` in light and `#334155` in dark).
  - **Welcome and About**: the welcome (`WelcomeScreenView`, hosted by `MainAppView` in place of the sidebar and pane: see Onboarding) is
    the one blue ground. It shows the igloo alone (`IglooAlone`, cropped to the igloo's own edges and drawn 130 pt wide), a Fraunces 40
    title and one sentence in white (`textOnNight`), one `inverted` button and the three facts as a `DSFactList`. The app menu's "About
    elfhub" opens elfhub's own About window (`AboutWindowPresenter`, an AppKit window of its own, never the main window) instead of the
    system's panel: the brand's horizontal lockup (`BrandLockup`: the `BrandMark` tile at 40 pt, a gap of a quarter of it and the `Wordmark`
    set at half of it, read once as "elfhub" by VoiceOver), the version and build, one line on what elfhub is and the licence. The 3D igloo
    appears only on the app icon, the welcome and in About, never under 28 pt, where the flat glyph stands in.
  - **What elfhub draws on the person's screen** (nothing blue covers it): the status pill and `LiveCaptionPanel` are solid night, the same
    in both appearances, with a 1 pt `hairlineOnNight` edge and `dsOverlayShadow(.panel)`. The pill is a capsule with 13 pt medium white
    words in sentence case ("Listening…", "Thinking…"; the heard words still settling in `textOnNightMuted`), led by one 14 pt mark:
    `ListeningDotView` (an 8 pt dot in `elfPen`, or `overlayUserInk` while dictating, swelling up to 1.5 times with the microphone level,
    never idling and not moving at all under Reduce Motion), the spinner (`ThinkingSpinnerView`) or the flat glyph (`MenuBarIcon`) for a
    hint; an acting pill ends with `DSKeycap("Esc", isOnNight: true)` and "to stop". The captions are a night rectangle (12 pt corners) with
    16 pt medium words. The pointer and every mark are `elfPen` with a light `elfPenEdge` and `dsOverlayShadow(.mark)`; a label on the
    pointer or on an annotation is white 12 pt semibold on `elfPenLabel` (`#C2410C`, 5.2 to 1, where white on the pen's own orange reaches
    3.56), and `ScreenNoteCard` is white (`overlayNoteSurface` and `overlayNoteText`, the same in both appearances) with a 3 pt orange left
    edge. The notepad (`NotepadPanelManager`, `NotepadViews.swift`) is a floating card on `surface1` with a hairline, 16 pt corners and
    the system's window shadow (not `dsShadow`: a drawn shadow's margin would take clicks beside the card), with no orange inside;
    its steps are numbered circles outlined in `borderStrong` (`TextStyle.notepad` only: a chat reply's numbered list keeps "1." as text),
    with no done tick, since a notepad has no notion of a finished step.
  - **What guards it**: `BrandSourceLintTests` reads every `elfhub/*.swift` outside `DesignSystem.swift` (comment lines skipped) and fails,
    naming the file, line and text, on a raw colour (`Color(hex:)`, `Color(white:)`), a named colour (`Color.white`,
    `.foregroundColor(.white)`, `? .white`), a raw font (`.font(.system(`, `NSFont.systemFont`), an `interface(size:)` off the scale, a raw
    corner radius, a raw `.shadow(`, a raw timing (`.easeOut`, `.spring`, `.timingCurve`…), `.textFieldStyle(.roundedBorder)`, a `TextField`
    or `SecureField` without `DS.noFieldPrompt`, and a key written in lowercase (`DSKeycap("esc")`, `(esc)`); each allowed exception is
    named with its reason in the test. `BrandContrastTests` holds the text, label, sidebar-row, focus-ring and avatar pairs to 4.5 to 1 (3
    to 1 for icons and the ring) in light and dark; `BrandDesignSystemTests` pins the values (the palette, the Fraunces axes, the avatar
    fills).
- **Strings and languages**: every user-facing string is in a String Catalog, source language English: `elfhub/Localizable.xcstrings`
  for the app (the App Intents' parameter summaries too, "Ask ${elf}: ${text}", whose ${…} placeholders every translation keeps),
  `elfhub/InfoPlist.xcstrings` for the macOS permission prompts (word for word the Info.plist's, checked by `StringCatalogTests`), the app's
  name (elfhub in every language) and the .elf / .kit document type names, and `elfhub/ServicesMenu.xcstrings` for the Services menu's
  "Ask elfhub" (keyed by the Info.plist's NSServices title). Shipped translations: Spanish (`es`) and Hindi (`hi`, sentences end with the danda "।"), both in
  `knownRegions`. The user picks elfhub's language in Settings › General › Language (also inline on What's new's language page;
  `AppLanguageSettingsRow`): the bundle's own localizations, each in its own name, kept as the app domain's `AppleLanguages`
  (`AppLanguagePreferenceStore`, the key System Settings › Language & Region › Applications writes; System removes it), applied at the
  next launch; "Relaunch now" shows only when the choice differs from the running language, never relaunches by itself, and is disabled,
  with the reason, during screen work, a reply or push-to-talk, hands-free, a Dictate take, a model download, a running background task
  or the tour (`AppRelaunchAvailability`); `AppRelauncher` quits and a helper opens the app once this copy has ended (or, when Sparkle has
  an update waiting for the quit, Sparkle's own window for it opens: Install and Relaunch). Spoken words and speech-to-text don't follow a chosen language:
  Apple speech-to-text's fallback language, the default system voice and the Mac language Settings names come from `MacLanguage` —
  while the choice is System, the localization elfhub runs in with the Mac's region, exactly as before the picker (a German Mac keeps
  English speech, as in 0.2.0; a Spanish Mac gets Spanish); after the user picked a language, the Mac's own first language with its
  region (Español picked on an English Mac leaves speech English), never `Locale.current`. Their glossaries are `docs/translations/es.md` and `hi.md`, and `swift scripts/strings/apply-translations.swift
  <language> <file.json>…` merges a translator's JSON (value, plural forms or a substitution per key) into a catalog, refusing renamed
  keys, a shape that doesn't match the English's variation (a plural for a plain key included) and differing specifiers (in every
  plural variant, which may not leave its count out, and each substitution variant exactly one `%arg`); `--self-test` checks those
  rules on made-up entries. `StringCatalogTests` holds every language in
  `shippedTranslationLanguages` to: every translatable key translated, the key's arguments, complete plural forms, the app bundle
  carrying it, and no quoted matched word; `SettingsTextLengthTests` measures every catalog language, Settings literals and the row
  details built in code alike. SwiftUI literals (`Text("…")`, `Button("…")`, `.help("…")` …) are keys as they stand; a `String` built in code
  that reaches the user (Settings rows' `title:`/`detail:`/`info:`, alerts, the status pill, cards, notifications, spoken announcements,
  errors shown to the user, App Intents answers) is `String(localized: "…", comment: "…")`, the comment saying where it shows. A number
  is interpolated as an `Int` (`%lld`) and the catalog carries its English `one`/`other` plural variants. Kept out on purpose, so nothing
  is translated by accident: prompts, tool names and descriptions, tool results and notes for the model, log and action-log text, file
  formats and file names, JSON and defaults keys, and every word list that is parsed (stop words, consent phrases, "yes, run",
  commitment words); a `// Not localized:` comment marks the cases that look like UI. A word the app matches is named in UI text only
  as an argument from the matcher's own constant (`SpokenStopCommand.stopWordsAndPhrasesAsShown`,
  `SpokenConfirmationParser.shortestSpokenYes`, `ElfEffectApprovalTypedAnswer.typedAllowWord`, `ScreenAgentRunWording.resumeMessageText`),
  so no translation can promise a word nothing listens for; so is an example of what to say that an English-only matcher reads
  (`TaskRequest.backgroundWorkExampleRequest` in the background-work refusal, `ElfScheduleRequest.outrightRequestExample` on the
  Scheduled card), which translations keep in English and say so; `StringCatalogTests` fails translatable text that quotes (“ ”,
  " " or ‘ ’), or says to say or type, one. The secret-field pill (`BrowserStepRules.usersTurnText(for:site:)`) is one whole
  sentence per kind; the kind's English words (`usersTurnKindWords`) go only to the model, the action log and the trace. A command
  card's time limit (`RunCommandEffect.shownTimeLimitText`) is named in the app's language, never the region's, so the card renders
  the same when asked and when run (English keeps `timeLimitText`'s words, which the model reads). The ChatGPT sign-in browser
  pages carry the app's language as `lang`. The spoken stop listener recognizes `en-US` whatever the Mac's language (its words are English). Where a model and the user
  both see a text, the model's copy is English from plain literals and the shown one is translated: an approval card's `plainWords`
  (model, gate, saved records) and `shownPlainWords` (card, pill); a card's payload values get `ElfEffectPayloadText.visible`, its
  translated wording never (Hindi conjuncts carry zero-width joiners). A card keeps the language it was asked in (`askedInLanguage`); one
  parked across a language change is refused with "The app's language changed since this was asked — ask again." Saved values are
  stable and worded when shown: `ElfEffectAlwaysAllowLabel` (a key and its values; a label saved as text before shows as written),
  `ChatConversation.isUntitled` (the untitled title is saved in English, shown as `displayTitle`), `SavedKitActivity.wordedTitle`,
  `MacDataUndoAction.shownPlainWords`, a command card's reasons (`ElfCommandAskReason`: a stable code with the parts of the line it
  names, stored in the parked payload; the card shows one translated sentence per reason, the model and pattern errors read
  `englishText`; reasons saved as English text before the codes decode as `.written` and a list of only those reads in the card's
  earlier wording, so the gate's comparison still holds; a kit check's finding and a protected place's name stay English inside a
  translated sentence). The Morning brief's instruction and saved name are plain English literals. Translated on purpose
  though a model may read them: an Elf's fixed replies kept in history (`ElfAgentLoop.repeatedToolFailureFallbackReply`,
  `skippedFinalStepsNote`, `ScreenWorkForTurn.macWentToSleepReply`), `ServicesQuote.cutNote`, push-to-talk key names in tour text,
  `LanguageModelProviderError.errorDescription` (an error report's title follows the UI language). GitHub error-report bodies stay English for the
  maintainer; App Shortcut phrases belong in an `AppShortcuts.xcstrings` of their own (none yet); the browser extension and kits are out
  of scope. The compiler records every key with its exact format string (`SWIFT_EMIT_LOC_STRINGS = YES` writes a `.stringsdata` per
  source file); `swift scripts/strings/update-string-catalog.swift` runs `xcstringstool sync` on the unit-test build's output, drops stale
  untranslated entries, comments literals that have none ("Shown by <type> in <file>.") and can add English plural variants
  (`--english-plurals`). Xcode does the sync itself when building in the IDE. Layouts take longer text: text wraps, or is cut to one line
  only with the full text in a `.help` tooltip; `PseudoLanguageLayoutTests` lays out Settings rows and sections, a model layer's card,
  the approval card and the status pill with each text stretched 1.4 times and checks each view grows instead of cutting it. The elfhub
  scheme carries `-NSDoubleLocalizedStrings YES`, off, to run the whole app with every string doubled.
- **Build configuration**: `Config/Shared.xcconfig` (committed) includes optional gitignored `Config/Local.xcconfig` for signing team and
  bundle id. **Apple silicon only** (`ARCHS = arm64`). Two third-party Swift packages: Sparkle 2.10.1 (exact version, for updates) and
  [mlx-audio-swift](https://github.com/Neywa-Labs/mlx-audio-swift) (MIT, pinned to a commit — it uses `unsafeFlags`, which SwiftPM only
  allows for revision pins; it brings mlx-swift, swift-transformers, swift-huggingface, zstd and a few Apple/HF support packages).
  `Package.resolved` is committed. Building needs Xcode's Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`) for MLX's GPU
  kernels. Add no other packages without asking.
- **License**: AGPL-3.0 (`LICENSE`). Parts of the code come from Clicky (MIT, Copyright (c) 2026 Farza): keep the third-party section in
  `NOTICE`, `LICENSES/clicky-MIT.txt`, and `elfhub/ThirdPartyNotices.txt`; likewise OpenWhispr (MIT, Copyright (c) 2024 OpenWhispr Team: the
  dictation cleanup prompt's design and checks, the recited-words filter, the clipboard restore timing, when Scribe commits long takes) in
  `NOTICE`, `LICENSES/openwhispr-MIT.txt` and `elfhub/ThirdPartyNotices.txt`; the bundled fonts (Fraunces, JetBrains Mono 2.304, all SIL OFL
  1.1, unmodified) are listed in both notices with their texts in `LICENSES/*-OFL.txt`; the Swift packages' licenses are in `LICENSES/` and
  listed in the same two notices — update them when a package is added or bumped (bundled into the app's Resources by the synchronized
  `elfhub` folder) — never remove them. The app icon is NOT AGPL: the igloo artwork (`brand/`, `AppIcon.appiconset`, `MenuBarIcon.imageset`,
  the brand mark and wordmark in `BrandMark.imageset` and `Wordmark.imageset`, and the welcome's `IglooAlone.imageset`, cropped from
  `brand/elfhub-igloo-1024.png` to the igloo's own edges and resized with `sips` to 260 and 520 px wide) is all rights reserved by Eshan
  Chawla (`brand/LICENSE.md`, the exception at the top of `NOTICE`) — never reuse it elsewhere, never drop those notices, and rebuild the
  icon sizes only with `swift -O scripts/icon/make-app-icon.swift` from `brand/source/` (the igloo's size is
  `iglooScaleWithinRoundedSquare`) — the 16 and 32 px sizes are the brand's flat glyph on the tile (`brand/elfhub-icon-glyph-16.png`,
  `-32.png`), which the script copies in instead of downscaling the 3D art and the menu bar glyph only with `swift
  scripts/icon/make-menu-bar-icon.swift`