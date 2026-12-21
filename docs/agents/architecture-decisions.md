# elfhub key architecture decisions

<!-- Moved verbatim out of AGENTS.md (which CLAUDE.md links to) to keep the always-loaded instructions small. Long lines are only
     re-wrapped. Keep this file current: see "Self-Update Instructions" in AGENTS.md. -->

**Desktop-first, no server**: Every request goes from the app straight to the user's chosen API (with their key from the Keychain, or their
ChatGPT sign-in: `auth.openai.com` for sign-in, renewal, signing keys and sign-out, `api.openai.com` for models and replies) or to a server
on their Mac. The ChatGPT sign-in's loopback listener binds only to `127.0.0.1` and runs only during a sign-in. Elfs with the web on (every Elf
by default, the main Elf included, unless the user switched it off; only in background sessions) also send their search words to the web search picked in Settings › Tools and capabilities
(`WebSearchSettings`: DuckDuckGo with no key by default, Firecrawl, Brave, Tavily, Exa, the user's SearXNG or Firecrawl server, or off) —
or, when the user picked "the model's own search" and the elf runs on Claude with the user's key, search inside the model call with Claude's
web search tool (`web_search_20260209`, run by Anthropic, `ElfAgentLoop.providerWebSearch`; Elfs on other models use DuckDuckGo; the ChatGPT
plan's and Gemini's own search aren't wired yet) — and fetch the pages they were led to (`FetchPageURLPolicy`; hosts resolved and checked so
nothing on the user's network is reached). Each Elf's memory and the summary of its earlier conversation send its stream's text to that Elf's own model (or a fallback from
the user's list) in the background (both switchable in Settings › Privacy and permissions). Nothing else is contacted — no account or analytics — except the update check
below, the balance check the user presses in Settings › Providers and keys (OpenRouter, DeepSeek, ElevenLabs, with the key already saved for
them), Hugging Face when the user presses Download on an on-device speech or voice model (anonymously: `OnDeviceVoiceModelStore` never sends
a Hugging Face token), and the official kit registry on GitHub (once a day while "Keep official kits up to date" is on, the default, and
when the user presses Browse, Add or Update in Settings › Kits). "Get a key" / "Get Ollama" links open in the user's browser; the app never
fetches them. Scheduled tasks the user made send their work to that same model in the background; reminders never call a language model
(a reminder's text goes only to the voice the user chose, which may be a cloud voice).

**Links and Services only show, never act**: any web page, document or app can open an `elfhub://` link without the user
choosing to, so a link may only show what's already there (the chat, an Elf's stream by selecting it, a Settings page). A link that could send a message,
prefill one, change a setting or start a task would let any page drive elfhub, so the grammar is fixed and small, no query is read, and
`ElfhubLinkDestination` has no case that carries text. Services › Ask elfhub is the user's own choice, but the text is someone else's:
it only fills the composer, unsent, and counts as outside content, and its quoted lines are kept apart from the user's own words so a
selection that says "remind me daily" or "click Delete" can't be taken as the user asking (the same reason a page an Elf reads can't).

**Shortcuts run as background work, and their text is never the user's**: a Shortcut can run while the user is away (an
automation, a message that triggers one), and its text can come from anywhere. So Ask an Elf, Start a task and Run a schedule now run
only while elfhub was already open and set up — a run that launched elfhub only says to open it first, since nothing set up the
Elf's models yet and the user may not know elfhub woke — under spend limits, as background tasks that never take over the foreground
turn; their report lands in their Elf's own stream, never another Elf's. Their text starts the task as outside content with no words of the user's, so it can't cause a
screen step, kit command save, memory line or schedule without the in-app card. "Start dictation" was dropped instead of loosened:
the Dictation rule allows only the user's own key, and App Intents can't tell an action whether its Shortcut was run by hand.

**Schedules run inside the app, not in launchd**: they run only while elfhub is open and the Mac awake (the Scheduled card says so and
links to Open at login). A launch agent would mean a second process holding keys and Elf data. After downtime there is one late run,
not a catch-up of every missed time.

**Updates (Sparkle)**: only the published app (`com.elfhub.os`, `AppUpdatePolicy.isSelfUpdatingBuild`) runs the updater; Xcode and
contributor builds never update (a release would replace them with a different app). `Info.plist` sets `SUFeedURL`
(`https://github.com/eshan-chawla/elfhub-mac/releases/latest/download/appcast.xml` — the newest release's asset), `SUPublicEDKey`, daily
checks on without asking (`SUEnableAutomaticChecks`), automatic installs off (`SUAutomaticallyUpdate`; Sparkle's window shows the notes with
Install / Remind me later / Skip) and `SUVerifyUpdateBeforeExtraction`. Every update must match the EdDSA key and the same Developer ID.
`AppUpdateController` (owned by `CompanionManager`) wraps `SPUStandardUpdaterController` for the app menu's "Check for updates…" and the
Updates card in Settings › General; the defaults key `ElfhubUpdateFeedURL` points it at a local test feed. `scripts/release.sh` signs the
stapled DMG with `sign_update` (private key in the maintainer's login Keychain; it stops if that key doesn't match `SUPublicEDKey`), writes
`appcast.xml` with `scripts/sparkle/make-appcast.swift` (one item, markdown notes from `release-notes/v<version>.md` or
`ELFHUB_RELEASE_NOTES_FILE`; it stops without them) and uploads both; build numbers come from the previous appcast so they only go up. The
DMG window (app, arrow, Applications) is built with dmgbuild (`scripts/dmg/dmg-settings.py`, pinned in `scripts/dmg/requirements.txt`),
which writes Finder's window settings itself; create-dmg relied on Finder through AppleScript, and Finder on macOS 26+ silently dropped the
background. `scripts/dmg/check-dmg-layout.py` stops a release whose DMG wouldn't open to that window. The app is Apple-silicon only, so
each appcast item carries `sparkle:hardwareRequirements arm64` and an Intel Mac is never offered it. An update Sparkle downloaded by
itself and will install at the quit stays Sparkle's: `willInstallUpdateOnQuit` answers NO (YES would stall later checks until relaunch,
and Sparkle's install-now block works only after YES), so Sparkle keeps checking, can remind the user and presents a critical update at
once; "Relaunch now" (a new app language) then opens Sparkle's own window for that update (a user check resumes the waiting install, no
request) instead of its helper, which would race the installer. "Get a key" / "Get Ollama" links open
in the user's browser; the app never fetches them.

**Menu Bar Panel Pattern**: The companion panel uses `NSStatusItem` for the menu bar icon (the igloo glyph, `MenuBarIcon` in the asset
catalog — a vector SVG template image built by `scripts/icon/make-menu-bar-icon.swift`, matching the app icon) and a custom borderless
`NSPanel` for the floating control panel. This gives full control over appearance (dark, rounded corners, custom shadow) and avoids the
standard macOS menu/popover chrome. The panel is non-activating so it doesn't steal focus. A global event monitor auto-dismisses it on
outside clicks. Until setup is complete it only offers "Finish setup", which opens the main window (`MainWindowPresenter`, which creates the
window again if needed).

**Guidance Overlay**: One full-screen, transparent, click-through `OverlayWindow` per screen hosts `ScreenGuidanceOverlayView` (pointer at
target, annotations, status pill). It's non-activating, joins all Spaces, is hidden from Accessibility, never steals focus, and is mounted
whenever the app is ready (onboarded + required permissions) so pointing works from voice and text chat alike. It draws nothing when there
is no guidance. Windows rebuild on display changes.

**Hands-free: listening on the Mac, sending only speech, never unshown**: hands-free keeps the microphone open, which breaks the
promise that it is open only while a key is held, so it is the one named exception and is built so it can't drift. Speech is detected
on this Mac (`SpeechActivityDetector`, energy and zero-crossing rate, no model and no network) rather than by the speech service's
own turn detection, because streaming the whole time would send everything the room says; only a detected sentence (and 0.8 s
before it, held in memory) goes out, checked against the spend limit first. The indicator is tied to the state itself (the didSet
emits the event the pill and the glyph follow; the pill can't hide while the mode is on) instead of each caller remembering to show
it. Echo: replies play through `StreamingSpeechPlayer`'s own engine, so the system's voice processing on the microphone may have no
reference for them and a reply on the speakers could come back as the user's turn; headphones are required by default
(`HandsFreeEchoHandling.requireHeadphones`) until the user's in-app check shows otherwise, and Bluetooth counts as speakers unless it
reports a headphone source (the conservative reading). The speakers path (voice processing, ducking at its minimum) stays in code
behind that one setting. A hands-free sentence never answers a consent card or a task's request for the screen, and authorizes no consequential screen step: words heard
without a key held may be the room or a television, so a stray "yes" or "send it" mustn't approve one; the card always shows and only
a key or a click answers it. The noise floor is the quietest moment of the last few seconds, not a slow drift, so a steady fan is
learned as the room instead of reading as speech forever. It can't start from an Elf, a link or a Shortcut, and is
off at every launch.

**Global Push-To-Talk Shortcut**: Background push-to-talk uses a listen-only `CGEvent` tap instead of an AppKit global monitor so
modifier-based shortcuts like `Control + Option` are detected more reliably while the app is running in the background. The chosen shortcut
is cached in memory (`BuddyPushToTalkShortcut.currentShortcutOption`) because the tap reads it on every key event.

**Shared URLSession for AssemblyAI**: A single long-lived `URLSession` is shared across all AssemblyAI streaming sessions (owned by the
provider, not the session). Creating and invalidating a URLSession per session corrupts the OS connection pool and causes "Socket is not
connected" errors after a few rapid reconnections.

**Guidance Lifetime**: `ScreenGuidanceOverlayModel` keeps the pointer up ≥3 s and until speech ends + 1 s; the pointer clears on the next
turn or Esc. An Elf's marks last (Show S1, `ScreenMarks.swift`): they have no timer and outlive the turn until their page changes, Esc, or
a next reply's marks replace them. Why: a drawn explanation is read after it's said, and a follow-up ("make that arrow point at the other
button") needs the mark still there, so the next turn starting leaves them up. Every mark has an id (`ScreenMarkIdentifiers`: the
model's, sanitized, or the lowest free "mark-N"), and `ScreenMarkBoard` applies a reply's marks: new marks replace the ones up unless the
reply refers to them — draws one again by its id (moved in place), erases or restyles one, or keeps the others (`keep_other_marks`,
`[KEEP_MARKS]`), when they merge, at most six on screen — past that the oldest marks the reply didn't draw or change come down, never
the reply's own, and the Elf is told which. A reply with no marks leaves them alone. Their page changes when another app or another
window of the same app comes forward, or the user moves to another Space (`ScreenMarkPageTracker`, from the system's app activations
and Space changes and the window list's front window number every 0.5 s while marks are up — numbers only, no titles or pixels, no
permission needed; elfhub itself coming forward to type a follow-up doesn't count). With Accessibility a mark also follows its element (Show S3, `ScreenMarkAnchor.swift`): when it's placed,
`ScreenMarkAnchorTracker` notes the element under what it points at (an arrow's head, a highlight's or circle's centre, the words above
an underline; a note in empty space borrows another mark of its reply; a page, pane or window is no anchor) and its window's title, then
reads its frame every 0.1 s while marks move and for a second after, every 0.5 s while they're still, and not at all while the screen
sleeps, locks or switches user (`ScreenMarkAnchorPollSchedule`; one poll at a time, each distinct element once, ≤ six, off the main
thread with the 50 ms Accessibility timeout) only while anchored marks are up, stopping when none remain. The mark moves by as much as
its element moved, cut off at its page's edge — the nearest scroll area or web area, within the window (`PlacedAnnotation.clipFrame`,
a mask, never a fade) — and goes with its window to another display; the element gone or its page changed is a new page
(`.screenMarksLeftTheirPage`). Ruling on page changes (2026-12-18): a browser page is told by its address (less the #part), any other
window by its title less digits, brackets and an "Edited" note, so an unread count ticking or a document being edited isn't a new
page; a mark placed while neither could be read takes the first one read after. Why polling: Accessibility notifications for scrolling aren't sent by every app (web areas least), and a
bounded poll that slows down when nothing moves and stops by itself costs little when no mark is up. Privacy: nothing is looked for
under Secure Event Input or with a privacy-blocked app in front; an element of a privacy-blocked app is never read past its owner; a
password field is refused on its subrole with nothing more of it read; while the guard is on, in a known browser only what is clearly
outside the page (the search up reached the window) or on a page whose address was read and isn't private is anchored — a search that
failed, timed out or ran past its depth refuses — an app that isn't a known browser but shows an http(s) page is checked the same way,
and an app the screenshot rule leaves out (a private site or a window it couldn't check) is never anchored; Secure Event Input coming
on stops all following. Without Accessibility, or when refused, a mark stays where it was drawn and
comes down as above. Erasing, restyling or keeping a mark by its name needs no look at the screen first (it draws nothing blind);
drawing anything new still does. A pen paused by an interruption finishes after 5 s if no reply or turn end does first. A follow-up can't recolour a mark — what an Elf draws is Annotation Orange only — so it offers emphasis (bold
or dashed) and the tool answers that colours aren't available (`GuidanceToolDefinitions.shownResultText`). Marks stay declarative: no
model-written drawing code runs. The user's ink still goes 8 s after the reply. Esc stops everything, not just marks (`CompanionManager.stopEverythingOnEscape`): a
push-to-talk recording is dropped unsent, a voice or typed reply that is thinking or streaming is cancelled (saved as interrupted: the text
that streamed stays in its bubble, the screen steps already taken stay listed under it — `StoredChatMessage.screenSteps` and the screen
agent's record `StoredChatMessage.screenAgentRun`, reported live through `runTurn(onScreenAgentProgress:)` /
`ComputerUseSession.onStepPerformed`, its open sub-task closed as stopped by the user — and "You stopped it here, after N steps on screen"
marks the point, `wasStoppedByUser`, `ReplyScreenStepsAndStopView`; a request stopped mid-stream throws URLSession's "cancelled", so
`ReplyStopDetection` treats any error from a cancelled turn as a stop, never an error bubble, spoken error or error report), speech stops
and the pill clears; the listen-only Esc tap runs only while something can be stopped (`shouldListenForEscape`: guidance visible, voice
state not idle, a typed reply streaming, or a card on screen Esc would close — and when such cards are all there is, Esc closes only
them, `escapeResponse`) (`UserInterruptionMonitor`, listen-only while only marks are visible).

**Cards on screen outlive the turn** (S4): a spoken reply's checklist, table, chart or picture card stays where it opened, or
where the user dragged it, until they close it or press Esc — unlike the pointer and marks, a turn starting or ending never clears
it, because a card is something to keep beside the work (a list to tick, numbers to copy). Unlike the notepad, which Esc leaves
alone, Esc closes the cards: cards come several at a time, and Esc is the one way to clear the screen at once; so the
listen-only Esc tap also runs while a card Esc would close is open. When cards are the only reason the tap runs, Esc closes just
the cards (`escapeResponse` → `.screenCardsDismissedOnEscape`), not the whole Esc stop, since the user may be pressing Esc for
their own app; with a turn, speech or marks going on, Esc does what it always does and closes the cards too. A checklist the user
has ticked an item on is something they are working through (the owner's ruling): Esc leaves it, and only its X closes it.
A new turn doesn't replace cards (the conservative choice: nothing the user may still be using disappears by itself);
instead at most three are open and the oldest closes first, in place, with no animation. Ticks stay on the card on screen.
While the screen agent runs, the cards are hidden and come back after, so they are never in its way; a card is announced
"on screen" only once it is whole and will open, and opens only as that sentence is really said, so a reply cut off never
flashes one.

**Awake while acting**: a run on the screen holds a display-sleep assertion from begin to finish, so a long wait or a slow model doesn't
let the Mac doze off mid-task. Sleep or a lock can still happen (lid, menu, battery, ⌃⌘Q, another user); acting then would type into the
lock screen or someone else's session, so the run refuses every step from then on (notifications plus a session check before each step)
and ends as the user's step (the existing handed-to-user outcome, so the Elf is told and tells the user, and hand-overs close for the
turn) — and nothing resumes by itself after waking.

**Action Safety**: Actions are resolved against the real UI before firing (Accessibility title/role, password fields, default buttons, the
web page host inside browsers; keystrokes are judged by the focused element), judged by pure `ConsentPolicy` (scoped to the user's words —
negated ("don't send it") and noun ("draft a reply") uses don't authorize; a typed newline counts as Return; the model's label can only add
caution; secrets, Secure Event Input and privacy-blocked apps are always the user's step), previewed with the pointer for ~350 ms, and
stoppable instantly: while acting, `UserInterruptionMonitor` runs an active tap that consumes Esc and treats any untagged physical input as
the user taking over. That tap holds each event until its callback runs, so it is never removed the instant a step returns: it passes
everything through until two polls in a row see no new event, with a 400-poll limit for a continuously busy tap (30 seconds at the
default interval). Removing it at once dropped the click's mouse-up and left apps like Chrome thinking the button was held.
Approval is bound to what was shown: every action is re-resolved right before it fires; if the first target is no
longer the approved element nothing fires, and if a later action became riskier (`ConsentPolicy.requiresFreshApproval`) the chain pauses and
re-arms the card. Only the newest turn may act (`ScreenActionCoordinator.beginTurn` token, called by `CompanionTurnPipeline.runTurn`; a new
chain waits for a stopped one to unwind). A spoken answer to a card goes through `SpokenConfirmationParser` (any "no" wins; a consequential
action needs its verb said back, "yes, send it"). Most precise channel first: native buttons are pressed with `AXPress` and long plain text
is inserted with Accessibility (`AccessibilityElementActions`, never in web content), else tagged synthetic events; key combos are strict
(unknown keys refused), follow the current keyboard layout (`UCKeyTranslate`) and press real modifier keys; the pointer returns where the
user left it if they didn't move it. Every decision and outcome goes to the local action log (`ComputerUseAuditLog`, `ActionLog.jsonl`,
never typed text; Settings › Privacy and permissions). Typing clears modifier flags and yields between characters.
Accessibility omits elfhub's own windows, so a pointer step that would land on one is the user's step.
Typing and key presses are also the user's step while elfhub has the keyboard.
The overlay passes clicks through and cannot become the key window. Hit testing skips a click-through window if AppKit returns it.
The coordinator checks again after the pointer preview, before a synthetic click following an unsuccessful AX press, and before each typed
character. The Accessibility insertion checks the process that owns the selected field. If a keyboard step follows a click or app open
within one round and elfhub still has focus, it waits out the first 250 ms after that step before resolving the keyboard target again.

**Dual-Hosted UI, Shared Components**: The main window hosts `MainAppView` (chat first: the sidebar holds the Elf switcher, with a Tour row
while it runs, and the detail pane the selected Elf's stream; a banner in the chat links to Settings › Models while no model is ready; Support and
Settings buttons at the bottom of the sidebar, Settings last; Settings — also ⌘, — swaps the sidebar to `SettingsCategory` pages with a
"Back to …" row (and Esc / ⌘[) to the chat or the tour via `MainAppNavigation`; every page except the chat uses `MainAppPage`, one
fixed reading column centered in the pane, so content never shifts; before setup has begun the whole window is the blue welcome, then
onboarding takes over the detail pane until setup completes), while the menu bar panel hosts compact `CompanionPanelView` via
`NSHostingView`. Both share row-level components from `CompanionPanelComponents.swift`; the model-layer UI (`ModelLayerCard`,
`SpeechToTextLayerSection`, `LanguageModelLayerSection`, `TextToSpeechLayerSection`, `OnDeviceLanguageModelAssistantView`,
`PushToTalkShortcutPicker`) lives in `ModelLayerComponents.swift` and is shared by onboarding and the Models section. Other surfaces
deep-link into the main window via `CompanionManager.showMainWindow(section:)`.

**Blue means five things, and the few exceptions are listed**: Igloo Blue (`#0D66DA`) is the one accent, and it is the main button, the
selected item, a link, the focus ring or a switched-on control, and "working" — and no second accent colour is added. Text-only actions such
as "Undo" and "+ Add a model" count as links. The blue the code has outside those five meanings today is: the main Elf's avatar (and the
deep blue among the six fills side Elfs choose from), the usage chart's first series and the limit meter's fill while it is under the limit,
the user's own ink (`overlayUserInk`, `#1F74E3`, as it is burned into screenshots, and the status pill's dictating dot), the current step's
bar in the tutorial, and on the Support sheet the soft-blue icon tiles on every row and the recommended row's blue edge and "Recommended"
badge, which mark the preferred way to get help. A new blue use outside the five goes on this list. The person's words are told from the
Elf's by surface, never by colour: your messages sit on a `surface2` bubble and never a blue one, because blue means "press this". Text
takes the accent and solid fills take the accent fill (`DS.Colors.accentText` and `DS.Colors.accent`), which is why there are two tokens: in
dark the accent text gets lighter (`#4C90EA`), but the fill must not, so white on it stays 5.34 to 1 in both appearances
(`BrandContrastTests`).

**The welcome is the one blue ground**: the brand guide allows a blue background in three places (decision 34) and the Mac app adds a
fourth, the welcome screen (`WelcomeScreenView`), which echoes the first screen of elfhub.ai and is the app's one blue moment. Nowhere else
is blue a ground: not a sidebar, toolbar, panel, card or chat bubble, and the steps after the welcome go back to the page tone.
`MainAppView` shows the welcome in place of the sidebar and the pane, so the whole window is blue; it stays blue in dark mode
(`welcomeGroundTop` and `welcomeGroundBottom` have one value for both appearances), its words are white and its buttons are white with a
night label (`DSButtonKind.inverted`, or `invertedOutline` for a second choice) with a white focus ring, since the system's blue ring would
vanish on blue. It also gets the app's one arrival, once per launch, on the website's own curve (`DS.Motion.arrival`); no other view fades
or slides in by itself.

**Selected rows are soft blue, not solid blue**, so that the main button stays the strongest blue in a view: a selected row is the
`accentSubtle` fill with `accentSubtleText` and an `accentText` icon, at the buttons' 8 pt radius (`SidebarRowState.selected`). A sidebar
has one selected row, the page or chat actually shown: the footer row of the area that is open (Settings or Support) is only marked in the
strong text colour (`SidebarRowState.currentArea`), because the selected row is the page inside that area, and a trailing glyph (overview,
delete) is never blue, because a blue one would read as a link.

**Fraunces is for big moments only**: the soft serif is used only at 24 pt and up, in three places — the welcome's title (40), a main view's
title (30) and an empty chat's heading (24), the `DS.Typography.DisplaySize` sizes — and never in sidebars, toolbars, buttons, labels,
fields or dialogs; below 24 pt the soft serifs clog, so `DS.Typography.fraunces(size:)` falls back to SF Pro semibold. It is set the way
version 3 of the guide says: weight 430, SOFT 100 (the app had 400 and SOFT 0 from version 2), WONK 0, tracking −0.03 em, and
`dsDisplayHeading(size:)` is the one way to draw it, so the tracking always comes with it. Nothing sits above a heading — no eyebrow, number
or small capitals — which is why onboarding's "Step n of 7" sits in the footer beside Back.

**SF Pro stays the interface font**: decision 25 in the brand guide says the Mac app uses Inter, but SF Pro is the Mac's own font, it reads
almost the same as Inter at 14 pt, and the website's own font list falls back to it. Nothing is bundled for it: Fraunces and JetBrains Mono
are the only bundled typefaces. To use Inter strictly, bundle it and change `DS.Typography.interface(size:weight:)`.

**Dates follow the Mac, and native sheets, menus and tooltips stay native**: dates elfhub formats through the system (`Date.formatted`, "Dec
10, 2026" on a US Mac) keep the Mac's own format: the brand's "10 December 2026" is for text elfhub writes itself, and a native app that
ignores the system's date format looks wrong. The brief keeps what makes the app look professional — the native window, sidebar, toolbar,
menus and keyboard shortcuts — so sheets, menus, `.help()` tooltips, toggles and pickers stay the system's, tinted blue through the
`AccentColor` asset and `DS.Colors.controlTint`; the night tooltip (`DSTooltipLabel`) stays only on icon buttons, where it already was.

**The page is `#F7F8FB` in light, and side Elfs wear the brand's six colours**: the page is the web app's `#F7F8FB`, not the website's pure
white, so that white cards and fields stand out in a dense window. Side Elfs' avatar fills move to the brand's six
(`DS.Colors.elfAvatarFills`, which replace the graphite and the warm night), and an existing Elf keeps its slot (`avatarColorIndex`), so its
colour changes; the main Elf is always Igloo Blue.

**Provider Configuration**: `LanguageModelProvider` protocol decouples `CompanionManager` from any specific LLM. `ProviderConfiguration`
models a user-editable endpoint (optionally tagged with its catalog `presetIdentifier`); its key is the service's account
(`ServiceAccountStore.key(forLanguageModel:)`, Keychain only — never in UserDefaults or the bundle). The ChatGPT plan configuration has no
key: its provider asks `ChatGPTPlanAccount` for a fresh token per request, and its readiness is the sign-in (`ProviderConfigurationStore`
re-publishes the account's changes). Saved choices from earlier builds keep loading (legacy raw values / ignored hosted fields).

**Spend limits are checked before sending, from recorded spend**: a check reads what the usage ledgers have recorded in memory (a
model request is recorded when its response or error returns, before the next request; the disk save comes later and doesn't matter),
with no reservations. Reserving would need a reply's cost before it exists — output tokens, tool rounds and web searches are only known
afterwards — so any reservation would be a guess that either stops requests the user could afford or still lets the limit be crossed.
The cost is that a limit can be crossed by what was already admitted (the Usage and limits page says so: "A turn under way can go over a
limit.", and its ⓘ says how each kind of request is checked): each running background task's current request, one screen-agent step, one
memory request, and an admitted turn's remaining rounds. A turn's rounds are bounded the way `CompanionTurnPipeline` sets its
`maximumRounds`: the Elf's own rounds (`CompanionTurnPipeline.mainElfMaximumModelRounds`, 3, or `sideElfMaximumModelRounds`, 4), plus
one per hand-over it may make with action mode on (`ScreenWorkForTurn.maximumHandovers(totalStepsForRequest:)`: the request's steps in
sub-tasks of `ScreenWorkForTurn.maximumStepsPerSubtask` plus 2, at least `minimumHandoversPerRequest`, 5), plus one when it may look at
the screen (`offersLookAtScreen`); a model without tool calling gets one round. The screen agent's own steps are not among them: each is
checked before it is sent. A foreground turn (typed chat or push-to-talk, whichever Elf answers) is checked once, at its start, before the
turn takes or sends a screenshot (push-to-talk's key-up capture is skipped when every model that could answer is at a limit), and never
again mid-reply: stopping between rounds would leave a half-done answer — a tool already run, files already saved, screen work half handed
over — with no reply to say what happened, which is worse than a bounded overrun. Everything else is checked before every request (the
backstop in `UsageRecordingLanguageModelProvider`), so the next turn, every background request and the screen agent's next step stop
once the limit is reached. A stopped foreground turn shows its banner and pill line every time, not only when the once-a-month notice
fires, so the way to raise the limit is always beside the reply that says nothing was sent; its Switch model leads to where the stopped
model is chosen (Settings › Models, or the Elf's profile at Model and voice when another Elf than the main one answered on its
own model), and the banner comes down once it no longer holds.

Around that: at a limit the turn goes to the user's next fallback; with none allowed, the limit stops it (`SpendLimitRouting.admitTurn`, see
Fallback models below), and free is never limited — the ChatGPT plan, On this Mac and a private-network host the user marked free pass every
check, even with the total reached. Speech-to-text is refused at key-down and a reply's voice is decided once at its turn's start (shown,
not spoken), for the same reason as turns: a take or a reply under way is never cut off. A voice turn whose model is at its limit still
sends its audio to speech-to-text (the transcript is shown and kept with the turn); the turn then stops before the model. Background work asks or waits quietly instead of failing: a task pauses as needs-input, a scheduled run is skipped with its reason,
memory, the summary and automatic kit repairs skip (a repair the user asked for is queued and pauses like a task, so the repair an Elf promised
is never dropped), and reminders (which never call a model) fall back to the system voice. Notices (80%, reached, unknown month) show once a
month per limit and limit value, so raising a limit re-arms them, in the chat and the pill, never as a macOS notification, which would need
a new permission. A usage file this build can't read is never written over: unreadable entries are kept value for value, an unreadable file
is copied aside first, and that month is unknown, which stops limited requests until the user counts what's readable or resets — a guess
either way would be wrong. Providers and keys shows each provider's month spend beside its key (and "at least" while the month is unknown)
so a limit is found where the key is, but the page that explains and edits limits is Usage and limits.

**Fallback models**: when a model can't answer, the turn (or background work) goes to the user's own list in Settings › Models, in its
order (`LanguageModelFallbackChain`); a fallback is only ever a model the user already set up, making the requests it already makes.
Cooldowns are kept in memory only (`ProviderConfigurationStore.cooldownBook`), never persisted: a saved cooldown would need expiry and
migration rules, and a wrong one strands the user on a fallback with nothing on screen to undo it. The cost is that after a relaunch
within the hour the ChatGPT plan is asked once more and fails fast. Choosing is quiet and only the stop notifies: the chain checks spend
limits with `raisingNotices: false`, so a model it passes over gets no stale "reached" notice (the switch notice says the same and offers
Raise limit), and `SpendLimitRouting.admitTurn` (`spendLimitCheckTellingTheUserAtAStop` for background work) makes the one notifying
check on the model chosen, so its 80% heads-up still shows, or on the first stopped model when none is allowed, phase 4's stop and the
last resort. The cost is that a passed-over model's once-a-month "reached" notice becomes the switch notice. A failed turn restarts on
the next model only when nothing done so far would be repeated (`CompanionTurnPipeline.restartAfterFailure`): a restart replays the turn
from the user's message and its first screenshot, so a screen step already taken would be taken again (typing twice, flipping a switch
back) and a kit command may already have sent or posted something — those turns never restart. An outage after part of the reply
streamed (text, or a round whose tools ran) means the model was answering, and a second model starting over would contradict or redo
what the user already saw; before anything streamed it costs nothing. A rate limit, a refused key and the plan's errors refuse a request
before it is answered, so those restart even after something streamed, the partial reply kept as interrupted — but only while every tool the
turn has called is read-only (`ElfToolsThatOnlyRead`), whatever the cause. The next model replays the turn and words its tool calls its own
way, and the turn's ledger only catches an exact repeat (the same text to the same file, the same task instruction), so after a write, a
task, a schedule or reminder, a memory line or a hand-over a restart would do it twice; the turn then fails as any turn does, the failure's
message replacing the words streamed so far (`failExchange`) and, in a voice turn, spoken in the on-device voice. The list is an allow list
so that a new tool counts as changing something until someone adds it, and a call counts from the moment it starts, so one that threw still
counts. Each model is tried at most once per turn (the primary and 3 entries), so a turn ends. A spend limit is acted on only when a model
is chosen — at a turn's start and when a restart is admitted — never as a restart mid-reply: phase 4 checks a foreground turn once and lets
an admitted turn finish (a half-done answer is worse than a bounded overrun), so `allowsRestart` is false for a spend limit and the limit
moves only the next turn or the next restart. A restart never goes to a model at its limit, though: the message already went to the model
that failed, so phase 4's stop, which says nothing was sent, would be wrong there and would hide the real failure (a refused key, on every
turn while the only fallback is at its limit). The failure the turn met stands, and that stop stays the last resort only at a turn's start.
A restart also leaves out a model that could only fail the same way: one that needs the internet while this Mac is offline, and another
ChatGPT plan model while the plan cools (one plan, one sign-in), as the screen agent's rerun does; other cooling models stay last, not
never, since their cause may be theirs alone. Switches are told under the model the turn started from, so "Back on …" only ever names the
user's own model: a fallback answering is the switch itself, not a return, and announcing it would replace the notice that explains the
switch, with its fix button, while that switch still holds.

**Screen Action Consent**: screen actions only execute through `ScreenActionCoordinator`'s per-turn consent gate — context alone is never
consent; the user's own words must ask elfhub to *do* something (the screen agent's steps are judged against them, never the sub-task an Elf
wrote; an Elf's own CLICK/KEY tags and step calls are dropped, and the one-shot batch path that fired them was removed: every step
goes through a run, `performActionInComputerUseRun`). Parsing lives in pure,
unit-testable `ScreenActionParsing`; how much consent each action needs is decided only by `ConsentPolicy` from the real target.
`click_element` (click element N of the latest read_page list) resolves to an ordinary click at the element's centre, performed through
the same step path as the model's own clicks, so consent, snapping, the audit record and the trace are unchanged — it adds no way to act.

**Effect approval is its own policy, beside ConsentPolicy**: effects that aren't screen steps (calendar, connectors, commands, protected
saves) ask on one approval card judged by `ElfEffectApprovalPolicy`, not by `ConsentPolicy`. ConsentPolicy decides from a real on-screen
target (role, app, website, password field) and from the user's words authorizing a verb; these effects have no screen target, and their
risk is in the payload, which the user must see verbatim. So the user's words never skip the card (only Always allow does, and only while
nothing outside was read — a page, file, connector result or screenshot could have steered the payload), and ConsentPolicy's screen
behaviour is untouched. The gate carries out the approved request itself, through a performer each feature registers for its kind, so
what runs is exactly what the card showed in a foreground turn and in a parked background task alike, and a parked task's effect runs when
the user answers, before the task is queued again — it can't be dropped while the task reports done, and a task never times out into
running it. Each kind owns a Codable payload, the pure function that renders the card's text from it and its own Always allow matcher, so
the performer gets the stored payload (never parsed display text), the gate can refuse a request whose text isn't what its payload renders
to, and Always allow for "git status" can't cover "git status && …"; hidden characters are shown as code points, and kinds that run
commands refuse them outright. A parked effect is saved as being carried out before it runs, so a relaunch or a stop can say it may have
happened instead of offering the card again. Conservative calls: no keyboard shortcut on the card (an accidental Return must not approve), typed text answers only a foreground card and only as an exact short answer, a spoken sentence never answers
it (a hands-free mode must keep the `spokenWordsAnswerNoCard` check), no time limit (Esc or Stop drops a foreground card), Always allow
hidden rather than greyed after outside content, "always allow" typed where it isn't offered counts as Allow once, only approved effects
are logged, and payloads never go in the action log or a notification.

**Calendar and Reminders go through tool groups and the approval card**: the user's calendar holds other people's words (an
invitation's title and notes), so a find's result is outside content like a page: fenced, marking the turn, which also withholds Always
allow. Two switches (Settings and the Elf) because the Settings switch is where macOS's full-access prompt belongs (asked only then, never
at launch), while the Elf's own lets the user keep a side Elf or an imported one away from their data. A change carries the item as it
was when asked and runs only while it still is, so a late approval (a parked background card) can't overwrite an edit made meanwhile;
undo has the same rule. Always allow exists only for adding to one named calendar or list: adding is the one change that can't destroy
anything, and a calendar's identifier is a narrow, exact matcher; changing, completing and deleting always ask. Repeating events change
one occurrence at a time, and the tools don't change an existing item's repeating, because a series-wide change is easy to misjudge on
a card. EventKit full access is the only access level used (write-only can't check "unchanged since").

**Contacts and Messages only read, and Messages is narrower still**: Contacts are looked up by name for the few fields the user asked
about, never listed, so a stray "list everyone" (or a page asking for it) can't move the address book into a model. Messages hold the
most sensitive outside text on the Mac (codes, other people's words), so the group only reads, leaves out whatever looks like a
one-time code (dropping a harmless "code review at 1530" costs less than reading a code to a model), hides personal numbers always,
and caps what it returns. Reading it needs Full Disk Access, which covers nearly every file, so the switch says so in its ⓘ rather than
hiding it. The database is opened read-only in place (`mode=ro`, `query_only`), not copied (a copy is a second place the messages live)
and not `immutable` (which would miss messages still in the write-ahead log). "Read only" means the database file and its -wal are
never written; SQLite may still create or update the -shm index beside them, as any reader does, and a read-only connection can't
checkpoint (a WAL-mode fixture test checks both files' bytes). Text kept only in `attributedBody` is read by the
typedstream's layout instead of unarchiving, so a file another app writes never runs Foundation's decoder. Background runs get
Messages only with the user's per-task or per-schedule tick, set only by the user's click and never carried by an export, an import or
an Elf's continue, so a task an Elf hands out can't decide on its own to read the user's messages.


**Connectors: a hand-written client that only lists and calls tools (Reach R6)**: a connector is a Model Context Protocol server the
user adds (Settings › Tools and capabilities › Connectors). The client is written by hand on URLSession (no SDK package) and does two
things, `tools/list` and `tools/call`; it declares no client capabilities, so a server can't ask for sampling, roots or elicitation,
and a result asking for more input (`resultType: "input_required"`) is declined with nothing more sent. Resources and prompts would be
more outside text reaching a model with no card in front of it, so they're left out. It speaks the current revision, 2026-07-28
(stateless: the version, `clientCapabilities: {}` and client info in each request's `_meta`, and `MCP-Protocol-Version`, `Mcp-Method`,
`Mcp-Name` and `Mcp-Param-*` headers), and falls back, as the spec's backward-compatibility section says, to the initialize handshake
and a session id (2025-11-25, 2025-06-18, 2025-03-26) when the modern request gets a plain 400/404/405 or a version error naming only
those; the pre-2025 HTTP+SSE transport isn't spoken. A tool list is fetched only when the user adds a server or presses Refresh, and
the stored list — what the user read — is what Elfs get, so a server can't swap a tool's description in later. Its descriptions and
schemas are someone else's words: they reach the model only inside the outside-content fence, and the schema the provider gets is cut
to structural keywords (type, properties, required, items, enum, bounds, anyOf; an outside `$ref` or a property name a provider
rejects leaves the tool out). A tool with an invalid `x-mcp-header` is left out, as the spec says. Every call is an effect on the R1
approval card with its exact arguments; "Always allow" covers one tool on one server (any arguments) and, as for every card, never
applies after the turn, its chat or the run read outside content — a connector's own answer marks the turn `.connector`, so a second
call in that turn asks again. Tokens live in the Keychain (`connector-token-<id>`, not a `ServiceAccount`, since it isn't a model
provider's key) and go only in the Authorization header to their own server; redirects are refused, so a request never carries it
elsewhere, and an address can't hold a query, a fragment or credentials (a key there would end up in Connectors.json). https only, and
http only on this Mac (localhost, 127.0.0.1, ::1): a plain-http server elsewhere would expose the token and the arguments on the
network. A 401 reads "needs sign-in" (browser sign-in is R8's), and an imported Elf arrives with connectors off. Limits: 20 servers, 50
tools each (20 pages), 16 KB a schema, 2,000 characters a description, 32 KB of arguments, 20,000 characters of answer (cut with a
note), 8 MB read, 30 s to list and 120 s to call. A local command (R7) is meant to be a second `ConnectorTransport`.
The R6 review tightened this: only the sanitized schema reaches the model (the raw one carried the server's words twice), enum values
pass only when few, short and plain, descriptions stop at 1,000 characters and all connector tools share 24,000 characters a turn (so
connectors can't crowd out the Elf's own tools); connectors are on by default for the main Elf only. Any words a server sends back —
an error's too — are fenced and mark the turn, and a call that went out without a full answer is reported as "may have happened",
since the server may have acted. Always allow is pinned to a hash of the tool as listed, so a server can't keep an allowance while
changing what the tool does. A server's tools are offered only after the user pressed Add on the card that lists them, and an
unreadable Connectors.json is never written over (the user's connectors aren't silently lost).
A local command (R7) runs as the user with no sandbox, so what runs is exactly what the user read: the line is split without a
shell (no expansion that could differ from what's shown) and shown with its resolved path and every argument quoted, before listing
and on the add card, and a stored command that no longer matches its shown text is turned off. It runs only while an Elf that uses it
works and stops with that turn or task, so a server isn't a background process the user forgot about, and its environment is built
from nothing because elfhub's own environment can carry keys (and a child would inherit every variable). The login shell PATH is read
once at add time and shown rather than at each start, so a later change to the user's shell files can't change what runs unseen. Its
stderr may hold anything (a command may print its own key), so only its end is kept, in memory, and only a cleaned excerpt is shown.
Its launch is fingerprinted into the Keychain, not the file, because the file is user-writable: a change made outside elfhub can't
also update the fingerprint, so a hand edit can't swap what runs. A package runner without a pinned version runs whatever the
registry serves that day, so its tools are listed again on each run's first start and a changed one is refused until the user
reviews it; the card says so plainly. A script's interpreter is in the fingerprint and read again before each start, since it is
part of what runs. A command saved before fingerprints can't be told from an edited one, so it isn't called "changed": it asks once
to be reviewed (shown as it would run now) and saved again. Every process group is tracked until empty and a crash's leftovers are
killed at the next launch only when they are provably elfhub's (pids are reused): the leader's recorded start time, or, with the
leader gone, every member having started while the crashed elfhub still recorded it; anything else is left alone. The record is one
file per bundle id with a part per running elfhub, written under a lock, because a dev build and the published app share the data
folder and may run at once: a launch never touches a running elfhub's part. The stdio spec's `server/discover` probe is used
instead of the HTTP status fallback, since stdio has no status codes.
A connector's browser sign-in (R8) is MCP's own authorization (OAuth 2.1, PKCE) as a native public client, because elfhub has no
server to hold a client secret or host a client ID metadata document: it registers itself where the service allows (dynamic
registration) and otherwise asks the user to paste a client ID registered with a fixed loopback redirect. Every address it learns
comes from the server the user added and is checked (its own origin for the resource metadata, the exact issuer, https), so a
server can't send the sign-in, or the tokens, somewhere else; the `iss` check stops a mix-up between services. A pasted client ID
comes back on the same fixed port for every service it is registered with, so it is tied to the issuer it first signed in with and
used only where its service promises `iss`, unless the user says they trust that sign-in page. Every request has an overall
deadline and a sign-in its 2 minutes, since a URLRequest timeout restarts with each byte a slow service sends; tokens said to last less
than the renewal margin plus a minute count as that long and are renewed at most once a minute, so a service can't make elfhub ask
before every request (and a fresh token isn't renewed the moment it arrives); a sign out or removal starts a new sign-in generation,
so neither a renewal nor a sign-in answered afterwards can bring tokens back — they're revoked in the background, and a stale
renewal hands back whatever sign-in the connector has now rather than marking it "needs sign-in". Tokens are the
user's credentials, so they live only in the Keychain, are sent only to the connector's address (the refresh token only to its
token and revocation endpoints) and are revoked on sign out. Requests happen only when the user presses Sign in, a token needs
renewing, or the user signs out or removes the connector.
**Dictation**: the Dictate key (`FocusedFieldDictationController`, `FocusedFieldTextInserter`) is, with kit commands (below), one of the
two ways elfhub types into another app outside the consent gate, and it can be, because the words are the user's own, typed where the user
already is, on the user's own key: no Elf chooses what or where. So the gate's question ("did the user ask elfhub to do this?") is
answered by the key press itself. What stays: only the app in front when the take began (a different app in front at the end means nothing
is typed and the words wait in the menu bar panel for Copy); never a password field, Secure Event Input, a privacy-blocked app (password
managers are where secrets are typed; judged by the app that owns the focused field as well as the app in front, since a non-activating
panel such as 1Password's Quick Access has the focus while another app stays in front) or a locked screen; never Return or Tab, so a
dictated line break can never send a chat message (the
Accessibility insert and paste keep line breaks as text; the typing path turns them into spaces); the only other key is ⌘V when the user
turned on Paste, with the clipboard written as a current-host, transient, concealed promise and put back afterwards unless something else
was copied meanwhile; something that isn't a text field is only ever pasted into, never typed into, since typed letters can be an app's
single-key shortcuts. No screenshot is taken, and nothing on the screen is read but the field's role, its owner, its page's host and at
most 50 characters before the caret, which set the spacing and go only with the take's audio to the speech service as context; those
characters are never read from a secure field, a privacy-blocked app or a private website, nor from a browser in front whose page host
can't be read, which may be a private one (`DictationPrivacyGate`; with "Keep private websites private" off no website is private, so
such a page is read like any other field). Private websites are still typed into: the words are the user's own,
typed where the user is. Each take is one action-log entry (`actionKind` "dictate")
with the length and how it went in, never the words; the words are kept only in memory (the last take, for Copy). An Elf's turn and a
Dictate take never run together (`BuddyDictationManager.isDictationInProgress` covers both), and a take never touches the Elf's voice
state, held screenshot or chat (`currentTakePurpose`). The pure `DictationInsertionPlanner` holds every one of these decisions so they're
tested without Accessibility.

Typing as you speak types only text the speech service committed, since a word still being heard can change and elfhub never takes
typed keys back: no Backspace ever, so a stray key can't delete the user's own text. Its one correction is at key-up, swapping its own
words for the cleaned text in a single Accessibility step, and only while the field still holds them exactly as typed. Spoken
snippets expand after cleanup rather than before it: the model sees only the phrase, so a saved address or sign-off is typed exactly as
saved and never leaves the Mac in a cleanup request. A stream that fails mid-take is caught by a recording of the take held in memory
rather than by reconnecting: a reconnect loses what was said while it happens, and the recording goes once, at key-up, to the same
service and key the user chose (no other endpoint). Learn from my corrections reads only the field it just typed into, briefly, and is
off by default, because reading what the user types next is a different thing from typing for them.

**Browser extension**: on its own it only reads pages and scrolls an element into view; it never clicks, types or makes network requests
itself, elfhub never asks it for a private website, and it talks only to elfhub's bridge (native messaging over a local socket). The
exceptions are a kit's page command ("Page commands" below) and the browser lane's fill (below). Why this shape: an
extension that only reads keeps every click on the one path that has consent (`click_element` → an ordinary click through
`ScreenActionCoordinator`), so there is no second action path. It doesn't use `chrome.debugger`, which would show Chrome's "is debugging
this browser" bar and could itself click and type; the DevTools protocol on the user's own profile is refused since Chrome 136 (remote
debugging needs a separate data folder); and AppleScript's "execute JavaScript" needs a hidden per-browser "Allow JavaScript from Apple
Events" toggle and reaches every tab. Native messaging needs only a host manifest per browser naming elfhub's script, with
`allowed_origins` holding only elfhub's extension ID (pinned by the manifest's "key"), and the script is two lines that relay to the
socket, so nothing listens on the network. Setup writes files the user loads unpacked; Install only opens the browser on its extensions
page, and "Set up for me" loads the folder the way the user would (the Chrome kit; "Kits" below).
The private-website rule lives in elfhub, not the extension: elfhub checks the ping's address before asking and the returned page's
after. The extension can't tell elfhub from another program of the same user: the bridge checks who connects to elfhub, but
nothing checks who answers on the socket, and any process of the user's can bind that path while elfhub isn't running (or replace
the host script or manifest, which are the user's files) and then ask for page maps of any http(s) page, private ones included.
A signed helper wouldn't close this, since the manifest and script it would be named in are user-writable too. The risk is
accepted because such a process already runs as the user and can read their files, cookies and browser profile directly; the
extension adds a narrower view of the same data. To keep it from reading in the background, the extension answers pageMap and
scrollIntoView only while its browser window is focused ("browser window not in front" otherwise).

**The browser lane (1.13.0: numbered outline, locate, fill)**: the owner's decision for browser steps is "real pointer click":
the extension reads, scrolls, locates and fills text, and every click stays a real pointer click elfhub makes through
`ScreenActionCoordinator`, so the screen agent's web steps keep the one consented click path and need no debugging permission.
Filling a text field is the one new page change, because typing key by key into a web field is slow and lands wherever focus
moved; the extension sets the value through the browser's own setter (passing a framework's own setter on the element, so React
and the like see the change in the input and change events it sends) and answers only whether the field now holds the text, never
what it holds. It refuses password, one-time-code and card fields by type, autocomplete, mask and words in several languages (the
user's step, A6), and hidden, transparent, covered, disabled or read-only ones. Identity and tax numbers and bank account details
are refused the same way: a ruling taken on the safe side and flagged for the owner, since a wrong fill there costs more than a
step the user takes. elfhub keeps its own copy of the classification (`BrowserLaneSensitiveFieldClassifier`, the patterns source
for source, checked against the extension's by a test) so it can classify again from what it knows of a field rather than trust
the page's answer alone. Frames are listed as opaque entries with their origin, never read: a payment processor's card fields sit
in its own frame, which neither the page nor the extension can see into, so a frame from a known processor's host is a card field
and A5/A6 never type into it. Each number also remembers the role and name it named: a page that reuses an element (recycled list
rows, a form that swaps its fields) answers "element changed" instead of letting a click or fill land on a control the model never
chose. Numbers instead of the page map's `data-elfhub-id`: they write nothing to the page and are
held by WeakRef in the isolated world, which dies with the document, and each outline gets a random token that locate and fill
must name, so a number from an older outline or another page can never reach a new element. The private-website rule stays in
elfhub (`BrowserLaneClient` pings and refuses before asking, and drops an answer whose address is private); every request also
names the host elfhub checked and the page checks it before acting. Placing the element on screen uses the window's position
and size with the device pixel ratio over the display's backing scale for the zoom; a side panel makes the left edge uncertain
(`isHorizontalPlacementCertain`), so the screen agent's browser_click always places the click with the page's web area from
Accessibility and uses the extension's placing only as a cross-check (refused when they disagree by more than 32 points): the web
area is what the pointer really lands in, and DevTools docked below or a bar the window metrics can't see would shift the extension's
own placing. Right before the click, Accessibility's hit test at that point must find the located element (inside the page, the same
role and name), so a banner that slid over it or another window is never clicked; the click itself stays a real pointer click
through the gate, with the mouse card and every rule a pixel click has. browser_fill is judged as typing its text, because what it
puts in the field is the same as typing would, though the extension presses no key; a secret field stays the user's step and is
never typed instead, since a typing fallback would reach exactly the field the extension refused. The tool list is decided once at a
sub-task's start: changing it mid-run would throw away the prompt cache, so a lane that goes away answers with an error instead.
The check after a step reads the tab until two readings agree (up to 2 s), with Chrome's `pendingUrl` and `status`: a single read
right after a click raced the navigation (the old page, or a blank new tab, looked like nothing happened). Past 2 s the run stops
rather than guessing. A link's own address is checked before the click, since the page may navigate before any check after. A fill
counts as typing for the mouse card because it moves the page's keyboard focus (the extension puts it back after), and its card
shows the text the user is approving, while everything kept says only the length. After a card, the click's element is found and
hit-tested again: the user may take a minute, and the click must go to what they approved, where it was.

**Page commands (kit code inside a web page)**: a kit's page command is JavaScript (`run.js`) that does a job on one site from inside
the page — reading a list, pressing the site's own buttons — which is faster and steadier than screen steps for sites the user works in
every day. It runs through the extension with `chrome.userScripts.execute`, the API Chrome made for running code an extension didn't
ship: `chrome.scripting` with a function string would need eval, which an MV3 extension may not use, and `chrome.debugger` shows
Chrome's debugging bar. The code runs in a user-script world of its own (`elfhub-kit-commands`), so the page's scripts can't see or
change it and it can't see page_map.js; the world's policy forbids eval (and asks for no requests where Chrome applies it — not relied
on). What keeps it in bounds is elfhub's, as for screen commands: the kit's check (page rules block fetch / XMLHttpRequest / WebSocket /
sendBeacon, eval and `new Function`, dynamic import, `document.cookie` and decoding; password fields, stored data, navigation, `src` /
`action` writes and form submits are worth a look; the review fails page code that takes the page's data anywhere but its result or
does what its description doesn't say), the site rule (only the kit's `sites`, never a private website; the page still on the host
elfhub chose, checked inside the injected code, and its address checked again by elfhub before the result is used), and action mode.
The extension compares the result with what password and one-time-code fields hold (before and after, from its own isolated world)
and drops a result that contains one. Chrome 138 and later need the extension's "Allow User Scripts" switch (before 138, Developer
mode, which loading unpacked turns on); the chrome kit's `allow-user-scripts` command turns it on, and `load-extension` tries it at the
end. A page command is never rewritten from the screen agent's steps (those are screen steps, not page code); when it fails, the
screen agent does the job and what worked is noted with it.

**Page commands in background tabs, not headless Chrome**: a command with a `page:` used to open it through macOS, which brought the
browser forward (or opened a new window) and left the tab behind. It now asks the extension (1.7.0) to open the page in a tab of its
own in the background (a collapsed "elfhub" tab group in the window last used) and closes it when the run ends; the user approved this
for every page command, so code may now run where the user isn't looking, in a tab only elfhub opened, on the kit's sites. Headless
Chrome on the user's profile was ruled out: Chrome 136 and later refuse remote debugging of the default profile (to stop cookie
theft), a running Chrome locks the profile, copying the profile copies session cookies (what infostealers do), sites like LinkedIn
flag headless browsers, and it would be a second way to drive the browser beside the extension. The catch is that Chrome barely draws
a tab out of sight, so a list that loads as it scrolls may not grow there and can look complete when it isn't. First the list loader
sends the page the scroll events Chrome holds back from a hidden tab, which is what many lists wait for. Then a run that loaded a list
in the background (or failed, or left one unfinished) runs once more with its page shown, and what that shows is kept per command in
.stats.json (outside the check's fingerprint): shown got more → that command's page is shown from then on; the same → it stays in the
background without the second run. A re-save forgets it. The completeness check (whole page loaded first) is always shown, since
loading a page by scrolling needs it drawn. The extension only closes tabs it opened, never one the user has gone to, and closes ones
left over (elfhub quit mid-run) after 10 minutes.

**"Shown" means a small window of its own, never the user's window (1.8.0)**: in 1.7.0, "shown" meant the active tab of the user's
window with Chrome brought forward, and the user found that it still took their attention, the thing background tabs were for (a
LinkedIn invitations list stopped at 20 of 31 in the background each time, so the command was marked for the front). A page is drawn
only when it's on screen, so it can't be both drawn and invisible; the least intrusive way is a 480 × 640 popup window the extension
opens with focused false, in the bottom right corner of the window last used, closed with its tab: the user's window, tabs and focus
are untouched and Chrome isn't activated. If even that window ends up behind other windows, the run says it loaded while hidden; the
lesson isn't kept, the command isn't "repaired" (nothing in its code is wrong), and the Elf says how many loaded and that the rest show
on the page itself, rather than taking over the screen. The old front path remains only where elfhub can't open a tab of its own
(no page, an extension older than 1.8.0, several profiles), and the card says why; a connection that just opened gets 2 s to say its
version first, since right after elfhub starts that gap sent a run to the front.

**A visibility helper in the hidden tab first (1.12.0)**: the shown-apart window still pops up on the user's screen, and it can end up
behind their windows anyway. Asked how to fix lists that don't load in a hidden tab, the user chose "both, helper first": the
extension runs one fixed script of its own, `kit-tab-visibility-helper.js`, in the page's own world (`chrome.userScripts.execute`,
world `MAIN`, `injectImmediately`, at `webNavigation.onCommitted` of each top-frame page load, targeted at that commit's `documentId`),
only in a tab it opened hidden for a kit command and only while that page is on one of the kit's own sites ("www." aside, no other
subdomain). The page then reads as visible, and while the tab is really
hidden its own IntersectionObservers hear that what they watch is in view (when they start watching and every 500 ms), which is what
most lists that load as you scroll wait for. It must be the main world, because those are the page's own `document` and
`IntersectionObserver`; it is a shipped file, not a code string, so no kit code and nothing from elfhub ever runs there, and it makes
no request. The kit's own code and page_map.js stay in their worlds and still see the real visibility, so `loadedWhileHidden` stays
true. A run in such a tab says so (`visibilityHelper`, only when the document its code ran in is one the helper ran in); when its lists
loaded exactly the count the page shows twice over (two background runs that agree, for code that may run twice: a number near a list
isn't always its count), the command is learnt as working in the background with no window shown; when it still fell short, the shown-apart run follows, and its small window is lifted above
other apps' windows (AXRaise on that one window, never activating the browser; `KitPageWindowRaiser`) only when they cover more than
half of it and only while the browser isn't the app in front: AXRaise on a window of the app in front makes it that app's key window,
which would take the keyboard from the browser window the user types in. The browser's own windows never count as covering it, and the
window is the one browser window whose frame and title (openTab's `windowBounds` and `windowTitle`) match, never a guess among several. Lessons
learnt before the helper ("needsShowing") are tried once more in the background with it, and settled shown apart when that run can't tell.
The helper doesn't outlive its command: it gives the page its own visibility and IntersectionObserver back, and stops its timer, once the
page is really on screen (the user went to the tab) or when the extension sends its stop event (a page event from the extension's own
world, `sendVisibilityHelperStopInPage`) to a tab kept for the user; it holds watched elements weakly and drops detached ones, and it
leaves no mark on the page's globals (the service worker never injects twice into one document instead, so no `Symbol.for` entry).
Because nearly every page load wakes the service worker for `webNavigation.onCommitted` (the listener must stay registered at the top
level, which MV3 requires for a woken worker to hear the event), a commit in any tab the worker didn't open hidden ends at the first,
synchronous check, and a worker woken only for such commits doesn't connect to elfhub at its start (which would start elfhub's bridge
program); its other listeners and the alarm still connect.
A side effect to know: a hidden read with the helper looks like a read on screen to the site, so a site that records what was seen (an
invitation or message marked as seen, a feed's view counts) may record the items the list loaded as seen, as it would if the user had
scrolled through them. The helper doesn't send anything itself; it only tells the page's own observers what they'd hear on screen.

**When the page is out of sight anyway (1.9.0)**: testing 1.8.0, LinkedIn's list got 10 of 31 in the background and the same in the
small window, which had gone behind the active app's windows (an unfocused window of a Chrome that isn't the active app does), and each
pass waited out its whole time because the list's "Show more" button kept the loader from calling it done. The list likely loads through
IntersectionObserver, which Chrome doesn't run for a page out of sight, so no scroll event helps. Three small changes, not a new path:
out of sight a list that stopped growing for 5 s ends there (it won't grow); the Elf gets whichever run listed more, not always the
shown one; and the Elf may offer to run the command once with the page in front for its few seconds, which happens only after the user
says yes (`show_page`), after which elfhub brings back the app they were in. Taking focus without being asked stays out: it is what
background tabs were made to avoid. Two harder ways were left for later, both uncertain: a hook on IntersectionObserver in the kit tab
so lists load while hidden, and elfhub placing the small window where nothing covers it.

**The official kit registry (unsigned, kept up to date daily)**: official kits live in their own GitHub repo
(`eshan-chawla/elfhub-kits`: `index.json` and one `kits/<slug>.kit` each), so publishing a kit is a pull request and the review history
is public, with no server of elfhub's own. Being on the repo's main branch is what makes a kit official: the maintainer chose not to
sign kits (2026-12-11), trading a second lock for a simpler publishing step. The first build signed each kit with an Ed25519 key kept in
the maintainer's keychain so that someone with write access to the repo (a stolen token, a pull request merged by mistake) couldn't get
a kit onto users' Macs; without it, the security of that GitHub account and the maintainer's review are the whole trust chain, and the
registry template's README says so. The registry tool refuses a kit that trips the app's blocking rules (`KitStaticChecks`, compiled
into it); signing stays undone (design in 03.C7). elfhub still checks each downloaded .kit against the size and SHA-256 its entry lists
(a file cut short or changed after the index was written) and like any .kit before anything is written. Official kits are kept current
without the user pressing anything: once a day, while "Keep official kits up to date" is on (on by default, so everyone gets the
standard kits; a switch in Settings › Kits), elfhub reads the index, adds the kits the user doesn't have and updates the ones whose
version went up ("Update now" does the same at once). It doesn't add back a kit the user deleted (remembered in the Kits folder) or add
one beside a kit of the user's own with the same name (two kits for one site would leave Elfs guessing; Add still adds it as
"linkedin-2"). An update never undoes what the user did, which the user asked for (2026-12-11): it goes command by command, so a command
or file the user changed, added or deleted stays as they have it, every part they left alone takes the new version, and a new command is
added only when it isn't like one of theirs (same slug or name), so a kit never ends up with two commands for one job. A kit holding the
user's changes is no longer exactly what the maintainer reviewed, so it gets the usual check before it runs. A check counts whether or
not GitHub answered, so the registry is asked at most once a day, like Sparkle's check. An official kit skips the review other kits get
because a person already reviewed it, and it keeps that trust only while its files are exactly as added (`.official.json` holds their
fingerprint, like `.audit.json`). Elfs don't change official kits, like built-in ones: an Elf's repair would end that trust, and the
next update would replace it anyway. Updates go by version (the maintainer's tool refuses a changed .kit with an unchanged version).
Requests use an ephemeral session (no cookies, no cache). Publishing opens GitHub's upload page in the user's browser after saving the
.kit; elfhub sends nothing itself.

**Kits (packaged commands, outside the consent gate)**: a kit is a folder of commands for one domain (`Kit.swift`), shared by every
Elf; an Elf finds them in its prompt and calls one with the `kit` tool, and the command runs outside the conversation and reports in a
line, so the main context stays small (skills are what an Elf knows, kits what it can just do). Commands run without a per-run prompt
— except those whose effects publish, message, purchase, delete or change an account (Kit Spec §5's "yes, every run"; the owner's 0.3.0
choice), which ask on the approval card every run with no Always allow, because a packaged job that sends or deletes is exactly what
the consent gate exists for and a kit's own word about its effects can't be the only judge (elfhub reads the code too):
the consent gate judges a model's single steps against the user's words, while a kit command is a fixed, packaged job an Elf picks as
part of the request it is working on — or, for a built-in command, the user's own button ("Set up for me"). What can't be waived stays,
checked by elfhub before every step of a screen command (`KitScreenActionExecutor`): the app in front, the screen unlocked, Stop and
the run's time, no private app or website, never typing into a password field or under Secure Event Input; an Elf runs commands that
act on the screen only with action mode on. Screen code drives apps only through `elfhub act` — the app's own binary in a command line
mode (`ElfhubEntryPoint`), so no helper has to be built and signed, and the socket (`KitActServer`) can accept exactly that binary, run
by this user, carrying the token of a run that is going now. No sandbox: kits are trusted like any code the user installs, so trust is
decided before a kit's first run instead of per step. A built-in kit is trusted while its files match what shipped; any other kit
(imported, or later written by an Elf) runs only after a check of its current files passes — automatic checks for what no kit may do,
then a review by the user's own model asking whether the code and briefs do what the descriptions say — saved with a fingerprint of
every file, so editing any file means a new check. The check is enforced where scripts start (`KitCommandRunner`), not only in the
tool. A .kit never carries its check or run counts, and an import is always marked third-party whatever its KIT.md claims; the official
registry is the one source that skips the review (below). Elfs improve their kits as they work: the screen agent's steps are recorded
as a kit would find them (DOM id, else role and name) and turned into a command's script by a fixed conversion, not a model, so what
gets saved is exactly what was done; typed values become inputs and are never written. Every pointer action the screen agent uses has
an `elfhub act` step, and a control with no id or name is found by its spot in its window (checked against its role), so nearly any run
can become a command. Elfs improve imported kits as well as their own — the point is better runs whatever a kit's origin — but never
elfhub's built-in ones, which elfhub keeps as shipped and refreshes at launch, or official ones, which stay as published. A command is
kept only if the whole kit then passes its check — otherwise the kit is restored from a backup — so no unchecked code slips in, and an
imported kit's own description stays as written. A recorded command that later fails is handed to the screen agent, and when that works
its steps become the next version (the old one kept) when they are the whole job: steps that took over where its script stopped are
only the job's end, and a script of them would drop its start, so they are noted instead (opening the app first doesn't make a fresh
start: it comes forward as it was), and a failure of the Mac's state (an app not in front, a locked screen, a hard line) changes
nothing. A command someone wrote by hand isn't rewritten from one run's steps, which would flatten its logic into one path, but learns
what worked by hand as a note the screen agent reads next time. Whose code it is is told by the code itself: an Elf's only while its
SHA-256 equals the one kept when an Elf's save of it was kept (`KitCommandAuthorship`). A comment in recorded scripts survives the
user's edit, and a kit's source says nothing about one command, so neither can decide; with the hash an edited, imported or
hand-written command is never rewritten, nor repaired in the background, without any rule about each case, and a mark that can't be
read fails towards "hand-written". Nothing in the main conversation is rewritten: the hand-over's result simply says it was saved.
Clicks on web content are real pointer clicks at the element's centre after checking nothing covers it: `AXPress` on Chromium web
content can report success without running the page's handlers, which is why the first "Set up for me" (an AXPress script) turned
nothing on. Chrome lets no app add an extension silently (off-store installs are blocked on macOS without device management;
`--load-extension` is gone from branded Chrome), so the built-in Chrome kit's `load-extension` does the user's own clicks: the page's
controls by DOM id (`devMode`, `loadUnpacked`), which no language changes; the open panel by role (a sheet, dialog or modal window of
the browser's other than the page's own — macOS draws the panel in its own service process, so its window may show neither buttons nor
a nesting); Go to Folder (⌘⇧G), the path, Return, Return.

**Task sessions: multi-step work runs in the background, and side Elfs stay as profiles** (decided 2026-12-12; since 2026-12-21 every
Elf is a profile the user switches to, and each runs its own sessions): the user compared handing work to side Elfs with the main Elf
running its own sessions, and kept both. Side Elfs are shareable profiles — persona, soul,
skills, preset knowledge in `files/`, model and voice — that people build, export and publish (a tutor Elf for 10th graders), and they
adapt to their user, so a session simply runs as its Elf and the profile needs no change. What changed is how work runs. A foreground
turn answers or hands off within one model round, so the voice reply stays fast; anything needing the web, several files or many steps
runs as a task session that reports back when done. Sessions are the existing `ElfTask` and `.elfhub/tasks/` (no rename, so old files
keep loading; the UI says "background work" or "task"). Several run at once, even for one Elf, because a background copy of an Elf and a
scheduled run shouldn't wait behind each other; each task still has one run at a time, which its journal assumes. A finished session
can be continued rather than started over because research is usually followed up ("add two more sources"), and starting over would
redo the work. It continues from compact state — its own text-only messages, the journal's brief and where things stand — never a
full transcript or a screenshot, so a continue costs little and carries no image of the user's screen forward. Only the user's own
words continue one (Continue… in the Elf profile's Background work, or the Elf's `continue_task` through the same gate as a
hand-off), since a continue starts paid background work. Kit repairs are app-made, so they are never continued. Sessions age out from
their last activity, and the user can delete a finished one; one whose run is still closing waits, so its journal can't come back.

**The web runs only in background sessions, and screen work only in the foreground**: a web search or a page read takes seconds and
often several rounds, which a spoken turn can't wait for, and what a page says is the most likely place for an injected instruction;
in a session it lands in a run nobody is waiting on, is fenced, marks the task, and can only reach the user through a report. So no
foreground turn — of any Elf — gets web_search, fetch_page or the model's own search, and both tools also refuse outside a
`.task` origin. Every Elf, the main Elf included, may use the web there unless the user switches it off (imported Elfs arrive with it
off) — except in a kit repair, whose instruction holds the command's code and counts as the user's words, so addresses written in
that code would open; it reaches its kit's pages through the kit tools instead. Screen work is the opposite: the user should watch it and its approval cards are live, so it stays in the foreground (a session
gets the screen only through `request_screen` and the user's yes). Background runs never write `user.md`: several sessions of one Elf
can run at once, and whole-file writes would overwrite each other, and a run that read the web shouldn't edit what every Elf knows
about the user. It stays with each Elf's foreground turn (`remember`, `forget`) and its memory keeper; a session writes under `files/`
and says what it found in its summary.

**Read before replace**: with several sessions running at once, and the user editing the same files, a run that replaced a file it had
never seen (or had seen before someone else changed it) would silently throw away their work. So a background session may replace,
delete or move an existing file only when its run has seen the file's current content — read it in an earlier model round, or written
it itself — and the file's SHA-256 still matches; otherwise the tool says to read it again. A read counts only from the next round,
because the model sees a result only then. New files are always allowed, and foreground turns are unchanged: the user is there, and
every change has Undo.

**One continuous stream per Elf, in a SQLite file of its own** (decided 2026-12-21): separate chats made the user choose a chat before
talking, split what an Elf knew about one piece of work across several of them, and needed titles (a background request per chat) to
find anything. So each Elf has one stream, like a person you keep talking to, and the user switches Elfs instead of chats. The owner
chose SQLite as the long-term fix over the monthly JSON files considered first: one file per Elf (`Streams/<elf id>/stream.sqlite`,
outside the Elf's folder so it is never exported and the Elf tools can't reach it), full-text search over every message with FTS5
instead of reading every file, and paging, so a stream of years opens at its newest 60 messages without loading the rest. It is the
macOS SDK's own SQLite3 behind a small wrapper (`SQLiteDatabase`), so no package was added. There was no migration: 0.2.0's chats are
moved to the Trash once at the first launch (`LegacyChatReset`), which the release notes and What's new say, because turning chats with
their own titles and marks into one stream would have had to guess which of them belonged together and where their safety marks went.
A file that is damaged is copied aside, never written over, and a newer elfhub's file is left untouched, so nothing is lost by guessing.
With no titles, what the Elf remembers of older turns is a running summary in the Elf's own model's words, and exact old turns come
back through `recall_conversation`, fenced, on request.

**A session carries only clean turns**: the outside-content mark (a page, a file, the screen, a connector, shared text read) used to
belong to a chat, and a chat ended when the user started a new one. A stream never ends, so the mark belongs to a session — a run of
messages with no 30-minute gap, a relaunch starting one too — and a new session starts unmarked. If the mark simply ended with the
session, what a page said yesterday would still reach today's turns through the history and be read as if it were clean; if the
whole stream kept it, one page read once would weaken every later turn's Always allow, memory and schedules for good. So only clean
turns cross a session break: an earlier session's turn that read outside content goes to the model as the user's question only (its
reply left out, `replyLeftOutAfterOutsideContentText`), a report as one line with its title, the summary folds every marked turn as its
question only, and a recalled excerpt that comes from a marked turn marks the current one (`.earlierConversation`). Within a session the
mark holds for every turn after it, as a chat's did, and anything that can't be told — an unwritten mark, an unknown stream, a store
that can't be read — counts as marked, so a failure is never taken as clean.
