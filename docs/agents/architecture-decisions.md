# elfhub key architecture decisions

<!-- Moved verbatim out of AGENTS.md (which CLAUDE.md links to) to keep the always-loaded instructions small. Long lines are only re-wrapped. Keep this file current: see "Self-Update Instructions" in AGENTS.md. -->

**Desktop-first, no server**: Every request goes from the app straight to the user's chosen API (with their key from the Keychain, or their
ChatGPT sign-in: `auth.openai.com` for sign-in, renewal, signing keys and sign-out, `api.openai.com` for models and replies) or to a server
on their Mac. The ChatGPT sign-in's loopback listener binds only to `127.0.0.1` and runs only during a sign-in. Elfs with the web on (side
Elfs by default, main only if switched on) also send their search words to the web search picked in Settings › Tools & capabilities
(`WebSearchSettings`: DuckDuckGo with no key by default, Firecrawl, Brave, Tavily, Exa, the user's SearXNG or Firecrawl server, or off) —
or, when the user picked "the model's own search" and the elf runs on Claude with the user's key, search inside the model call with Claude's
web search tool (`web_search_20260209`, run by Anthropic, `ElfAgentLoop.providerWebSearch`; Elfs on other models use DuckDuckGo; the ChatGPT
plan's and Gemini's own search aren't wired yet) — and fetch the pages they were led to (`FetchPageURLPolicy`; hosts resolved and checked so
nothing on the user's network is reached). The main Elf's memory and chat titles send chat text to that same chosen model in the background
(both switchable in Settings › Privacy & permissions). Nothing else is contacted — no account or analytics — except the update check below,
the balance check the user presses in Settings › Accounts (OpenRouter, DeepSeek, ElevenLabs, with the key already saved for them), and
Hugging Face when the user presses Download on an on-device speech or voice model (anonymously: `OnDeviceVoiceModelStore` never sends a
Hugging Face token). "Get a key" / "Get Ollama" links open in the user's browser; the app never fetches them.

**Updates (Sparkle)**: only the published app (`com.elfhub.os`, `AppUpdatePolicy.isSelfUpdatingBuild`) runs the updater; Xcode and
contributor builds never update (a release would replace them with a different app). `Info.plist` sets `SUFeedURL`
(`https://github.com/eshan-chawla/elfhub-mac/releases/latest/download/appcast.xml` — the newest release's asset), `SUPublicEDKey`, daily
checks on without asking (`SUEnableAutomaticChecks`), automatic installs off (`SUAutomaticallyUpdate`; Sparkle's window shows the notes with
Install / Remind me later / Skip) and `SUVerifyUpdateBeforeExtraction`. Every update must match the EdDSA key and the same Developer ID.
`AppUpdateController` (owned by `CompanionManager`) wraps `SPUStandardUpdaterController` for the app menu's "Check for Updates…" and the
Updates card in Settings › General; the defaults key `ElfhubUpdateFeedURL` points it at a local test feed. `scripts/release.sh` signs the
stapled DMG with `sign_update` (private key in the maintainer's login Keychain; it stops if that key doesn't match `SUPublicEDKey`), writes
`appcast.xml` with `scripts/sparkle/make-appcast.swift` (one item, markdown notes from `ELFHUB_RELEASE_NOTES_FILE`) and uploads both; build
numbers come from the previous appcast so they only go up. The DMG window (app, arrow, Applications) is built with dmgbuild
(`scripts/dmg/dmg-settings.py`, pinned in `scripts/dmg/requirements.txt`), which writes Finder's window settings itself; create-dmg relied
on Finder through AppleScript, and Finder on macOS 26+ silently dropped the background. `scripts/dmg/check-dmg-layout.py` stops a release
whose DMG wouldn't open to that window. The app is Apple-silicon only, so each appcast item carries
`sparkle:hardwareRequirements arm64` and an Intel Mac is never offered it. "Get a key" / "Get Ollama" links open in the user's browser; the
app never fetches them.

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

**Global Push-To-Talk Shortcut**: Background push-to-talk uses a listen-only `CGEvent` tap instead of an AppKit global monitor so
modifier-based shortcuts like `ctrl + option` are detected more reliably while the app is running in the background. The chosen shortcut is
cached in memory (`BuddyPushToTalkShortcut.currentShortcutOption`) because the tap reads it on every key event.

**Shared URLSession for AssemblyAI**: A single long-lived `URLSession` is shared across all AssemblyAI streaming sessions (owned by the
provider, not the session). Creating and invalidating a URLSession per session corrupts the OS connection pool and causes "Socket is not
connected" errors after a few rapid reconnections.

**Guidance Lifetime**: `ScreenGuidanceOverlayModel` keeps the pointer up ≥3 s and until speech ends + 1 s; annotations linger 8 s after
speech; everything clears on the next turn or Esc. Esc stops everything, not just marks (`CompanionManager.stopEverythingOnEscape`): a
push-to-talk recording is dropped unsent, a voice or typed reply that is thinking or streaming is cancelled (saved as interrupted: the text
that streamed stays in its bubble, the screen steps already taken stay listed under it — `StoredChatMessage.screenSteps` and the screen
agent's record `StoredChatMessage.screenAgentRun`, reported live through `runTurn(onScreenAgentProgress:)` /
`ComputerUseSession.onStepPerformed`, its open sub-task closed as stopped by the user — and "You stopped it here, after N steps on screen"
marks the point, `wasStoppedByUser`, `ReplyScreenStepsAndStopView`; a request stopped mid-stream throws URLSession's "cancelled", so
`ReplyStopDetection` treats any error from a cancelled turn as a stop, never an error bubble, spoken error or error report), speech stops
and the pill clears; the listen-only Esc tap runs only while something can be stopped (`shouldListenForEscape`: guidance visible, voice
state not idle, or a typed reply streaming) (`UserInterruptionMonitor`, listen-only while only marks are visible).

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
everything through until events stop arriving (removing it at once dropped the click's mouse-up and left apps like Chrome thinking the
button was held). Approval is bound to what was shown: every action is re-resolved right before it fires; if the first target is no
longer the approved element nothing fires, and if a later action became riskier (`ConsentPolicy.requiresFreshApproval`) the chain pauses and
re-arms the card. Only the newest turn may act (`ScreenActionCoordinator.beginTurn` token, called by `CompanionTurnPipeline.runTurn`; a new
chain waits for a stopped one to unwind). A spoken answer to a card goes through `SpokenConfirmationParser` (any "no" wins; a consequential
action needs its verb said back, "yes, send it"). Most precise channel first: native buttons are pressed with `AXPress` and long plain text
is inserted with Accessibility (`AccessibilityElementActions`, never in web content), else tagged synthetic events; key combos are strict
(unknown keys refused), follow the current keyboard layout (`UCKeyTranslate`) and press real modifier keys; the pointer returns where the
user left it if they didn't move it. Every decision and outcome goes to the local action log (`ComputerUseAuditLog`, `ActionLog.jsonl`,
never typed text; Settings › Privacy & permissions). Typing clears modifier flags and yields between characters.

**Dual-Hosted UI, Shared Components**: The main window hosts `MainAppView` (chat first: the sidebar is the chat list, with a Tutorial row
while it runs, and the detail pane the active chat; a banner in the chat links to Settings › Models while no model is ready; Support and
Settings buttons at the bottom of the sidebar, Settings last; Settings — also ⌘, — swaps the sidebar to `SettingsCategory` pages with a
"Back to …" row (and Esc / ⌘[) to the chat, Elf page or tutorial via `MainAppNavigation`; every page except the chat uses `MainAppPage`, one
fixed reading column centered in the pane, so content never shifts; onboarding takes over the detail pane until setup completes), while the
menu bar panel hosts compact `CompanionPanelView` via `NSHostingView`. Both share row-level components from
`CompanionPanelComponents.swift`; the model-layer UI (`ModelLayerCard`, `SpeechToTextLayerSection`, `LanguageModelLayerSection`,
`TextToSpeechLayerSection`, `OnDeviceLanguageModelAssistantView`, `PushToTalkShortcutPicker`) lives in `ModelLayerComponents.swift` and is
shared by onboarding and the Models section. Other surfaces deep-link into the main window via `CompanionManager.showMainWindow(section:)`.

**Provider Configuration**: `LanguageModelProvider` protocol decouples `CompanionManager` from any specific LLM. `ProviderConfiguration`
models a user-editable endpoint (optionally tagged with its catalog `presetIdentifier`); its key is the service's account
(`ServiceAccountStore.key(forLanguageModel:)`, Keychain only — never in UserDefaults or the bundle). The ChatGPT plan configuration has no
key: its provider asks `ChatGPTPlanAccount` for a fresh token per request, and its readiness is the sign-in (`ProviderConfigurationStore`
re-publishes the account's changes). Saved choices from earlier builds keep loading (legacy raw values / ignored hosted fields).

**Screen Action Consent**: screen actions only execute through `ScreenActionCoordinator`'s per-turn consent gate — context alone is never
consent; the user's own words must ask elfhub to *do* something (the screen agent's steps are judged against them, never the sub-task an Elf
wrote; an Elf's own CLICK/KEY tags are dropped, and `handleParsedActions` is no longer reached from a turn). Parsing lives in pure,
unit-testable `ScreenActionParsing`; how much consent each action needs is decided only by `ConsentPolicy` from the real target.
`click_element` (click element N of the latest read_page list) resolves to an ordinary click at the element's centre, performed through
the same step path as the model's own clicks, so consent, snapping, the audit record and the trace are unchanged — it adds no way to act.

**Dictation**: the Dictate key (`FocusedFieldDictationController`, `FocusedFieldTextInserter`) is the one place elfhub types into another
app outside the consent gate, and it can be, because the words are the user's own, typed where the user already is, on the user's own
key: no Elf chooses what or where. So the gate's question ("did the user ask elfhub to do this?") is answered by the key press itself.
What stays: only the app in front when the take began (a different app in front at the end means nothing is typed and the words wait
in the menu bar panel for Copy); never a password field, Secure Event Input, a privacy-blocked app (password managers are where secrets
are typed) or a locked screen; never Return or Tab, so a dictated line break can never send a chat message (the Accessibility insert
and paste keep line breaks as text; the typing path turns them into spaces); the only other key is ⌘V when the user turned on Paste,
with the clipboard written as a current-host, transient, concealed promise and put back afterwards unless something else was copied
meanwhile; something that isn't a text field is only ever pasted into, never typed into, since typed letters can be an app's
single-key shortcuts. Private websites are allowed: no screenshot is taken and nothing on the screen is read but the field's role and
at most 50 characters before the caret (for spacing; never from a secure field). Each take is one action-log entry (`actionKind`
"dictate") with the length and how it went in, never the words; the words are kept only in memory (the last take, for Copy). An Elf's
turn and a Dictate take never run together (`BuddyDictationManager.isDictationInProgress` covers both), and a take never touches the
Elf's voice state, held screenshot or chat (`currentTakePurpose`). The pure `DictationInsertionPlanner` holds every one of these
decisions so they're tested without Accessibility.

Typing as you speak types only text the speech service committed, since a word still being heard can change and elfhub never takes
typed keys back: no Backspace ever, so a stray key can't delete the user's own text. Its one correction is at key-up, swapping its own
words for the cleaned text in a single Accessibility step, and only while the field still holds them exactly as typed. Spoken
snippets expand after cleanup rather than before it: the model sees only the phrase, so a saved address or sign-off is typed exactly as
saved and never leaves the Mac in a cleanup request. A stream that fails mid-take is caught by a recording of the take held in memory
rather than by reconnecting: a reconnect loses what was said while it happens, and the recording goes once, at key-up, to the same
service and key the user chose (no other endpoint). Learn from my corrections reads only the field it just typed into, briefly, and is
off by default, because reading what the user types next is a different thing from typing for them.

**Browser extension**: it only reads pages and scrolls an element into view; it never clicks, types or makes network requests, elfhub
never asks it for a private website, and it talks only to elfhub's bridge (native messaging over a local socket). Why this shape: an
extension that only reads keeps every click on the one path that has consent (`click_element` → an ordinary click through
`ScreenActionCoordinator`), so there is no second action path. It doesn't use `chrome.debugger`, which would show Chrome's "is debugging
this browser" bar and could itself click and type; the DevTools protocol on the user's own profile is refused since Chrome 136 (remote
debugging needs a separate data folder); and AppleScript's "execute JavaScript" needs a hidden per-browser "Allow JavaScript from Apple
Events" toggle and reaches every tab. Native messaging needs only a host manifest per browser naming elfhub's script, with
`allowed_origins` holding only elfhub's extension ID (pinned by the manifest's "key"), and the script is two lines that relay to the
socket, so nothing listens on the network. Setup writes files the user loads unpacked; elfhub never installs into or launches a browser.
The private-website rule lives in elfhub, not the extension: elfhub checks the ping's address before asking and the returned page's
after. The extension can't tell elfhub from another program of the same user: the bridge checks who connects to elfhub, but
nothing checks who answers on the socket, and any process of the user's can bind that path while elfhub isn't running (or replace
the host script or manifest, which are the user's files) and then ask for page maps of any http(s) page, private ones included.
A signed helper wouldn't close this, since the manifest and script it would be named in are user-writable too. The risk is
accepted because such a process already runs as the user and can read their files, cookies and browser profile directly; the
extension adds a narrower view of the same data. To keep it from reading in the background, the extension answers pageMap and
scrollIntoView only while its browser window is focused ("browser window not in front" otherwise).
