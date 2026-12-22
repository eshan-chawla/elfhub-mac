# elfhub unit tests (`elfhubTests/`)

<!-- Moved verbatim out of AGENTS.md (which CLAUDE.md links to) to keep the always-loaded instructions small. Long lines are only
     re-wrapped. Keep this file current: see "Self-Update Instructions" in AGENTS.md. -->

One entry per test file, with what it covers.

- `LanguageModelProviderTests` (also: Claude's body drops an empty or blank text block beside a tool use, the same bytes every
  time, and leaves out a message with nothing but empty text; Gemini drops an empty text part and a turn left with no parts; usage
  is passed on only when it changes, Claude says its input at message_start)
- `ProviderConfigurationTests`
- `ScreenActionParsingTests`
- `ScreenshotGeometryTests` (also a Core Graphics point to a screenshot pixel and back on a Retina display with a non-zero origin, nil
  off the captured display)
- `ScreenAnnotationParsingTests`
- `ScreenMarkAnchorTests` (Show S3: a scrolled element moving its mark and clipping it to its page within the window, a gone element or
  another page (address, title less counts and "Edited", the first page read taken when none was) as a new page, every shape moved,
  anchor points, containers refused, Secure Event Input / privacy-blocked app / password field / private website / unreadable page
  refused with nothing read, in a browser only the toolbar or a checked page, an unknown app's web page checked like a browser's, the
  screenshot rule, a stand-in reader driving the tracker, a note borrowing another mark's element, the poll schedule (fast while
  moving, slow when still, nothing read while the screen is away), a window moved to another display, polling stopping when marks are
  dismissed or Secure Event Input comes on, the overlay drawing a followed mark moved, clipped and on its display)
- `SavedLessonTests` (Show S5: only the injected masker's output is stored, never the capture as it came; no screenshot → can't be
  kept; marks, cues and audio kept; sentences without audio timed by their words; a voice-off reply split from its text; the per-lesson
  cap refused and the stated caps; a spoken reply's presenter recording each sentence's audio, a stopped reply keeping only what
  played, Apple's voice leaving none; WAV turned into much smaller AAC while chats are saved (work folder removed) and kept untranscoded
  with nothing written while they aren't (also through Keep as lesson), leftover work folders removed, the compacted AAC decoding to
  its full second from its bytes, ADTS told from MP3, non-audio left out; the folder beside the reply in its stream;
  "Save chats" off writes nothing and replays from memory; clearing the history deletes its lessons and lets go of held ones, and
  forgetting a stream kept only in memory forgets its; removing one leaves nothing on disk; a deleted reply's lesson isn't kept and
  says so; the total cap; a message saved before lessons still reads; only the lesson's own file names decoded or read; replay whole before
  playing, marks drawn as their sentences are said with the kept clips, a sentence waiting for its
  clip to finish (an early clip waiting for the stored time, a clip that can't start or never says so not holding it), the next clip
  prepared ahead, clips played with their file type, pause, stop, silent replay by timing, Reduce Motion whole at the sentence's
  start, a new run identifier per play from the start, a mark whose words weren't said whole at once, a repeated sentence its own
  (live unchanged), long tick gaps clamped, labels readable at the card's scale; one replay at a time (starting or resuming stops the
  other; stopping the active one); a whole replay reading only the lesson's own files once and playing only their bytes; the replay
  files name no model, voice or network; the lesson screen from placed marks; the chat's Keep as lesson, waiting for speech, nothing
  drawn, no screenshot, Delete all chats letting go of held lessons and the chat on screen, keeping for a deleted chat doing nothing
  and saying so, two keeps at once with room for one, only the last five replies held; with "Keep drawn answers as lessons" off)
- `AutomaticLessonTests` (automatic lessons: kept once the reply's voice is said through, with its title and app, unpinned; the switch on by
  default and remembered; off, only the press keeps one, pinned; over the per-lesson cap not kept and nothing said; Save chats off
  keeps it in memory only; Pin and Unpin saved without moving the chat; the oldest unpinned lessons make room (size and count),
  pinned never, only pinned → not kept and nothing said, the dropped lesson's files and record gone, the oldest outside the loaded
  windows (an older page, another Elf's stream) first, its record changed in its store; older lessons decode as pinned;
  titles from the user's words; index matching by meaningful words and inflections, stop words alone matching nothing, same app first,
  newest next, at most 3; the index fenced with ids, titles, apps and dates, never sentences; only foreground turns (hands-free too)
  with tools and lessons get them, a hands-free replay and build_on loosening nothing (`remember` still refuses the lesson's words); an Elf's catalog from its own store (a lesson outside the loaded page too), none from a cleared stream; the lesson tool: replay records the
  use and hands back no words, no id takes this stream's newest, an unknown id is a plain error, build_on fenced with the sentences and
  mark labels and marking `.file`, its words never backing `remember`; the tool counted as only reading; the index file names no model,
  voice or network; "Play the original" under a reply that built on one, a replayed lesson opening and starting only after the reply's
  voice, once; a replay the Elf made while its chat isn't showing bringing the main window forward on that chat once the voice is
  said through (a faked presenter), never for a kept lesson, build_on, a chat showing, a gone lesson or after outside content (the tool
  noting each kind read before it); the main window's page counting as the chat only on the chat section (or an ended tour's), and a
  hosted page and the real `MainAppView` recording it (`recordsWhetherItShowsTheOpenChat`) as they appear and as the section changes; every
  way a reply's voice is cut off (push-to-talk, Esc, the voice off, hands-free speech, a new turn's utterance, driven through the real
  speech player) and a reply the user stopped neither starting the replay, bringing the window nor keeping the lesson; a reply said
  through after the next question began starting nothing; the voice telling said through from stopped; a failed write dropping no
  older lesson; with Save chats off, lessons in memory kept under their cap, pinned ones counted and never dropped; a removed lesson leaving no link; `.elf` export leaving lesson uses out)
- `ScreenMarkTimelineTests` (Show S2: cues from tags and `with_words`, whole-word matching, marks waiting for their sentence and drawn as
  it is said, sharing a sentence in turn, already-said sentences whole, an interruption pausing the pen until the next turn ends or
  5 s pass, labels and notes appearing whole with no animation,
  Reduce Motion whole at the sentence's start, unsaid words whole at the end, without speech whole at once, the overlay following the
  speech events, the presenter opening speech and the player reporting an utterance that ended on its own but not one stopped)
- `ScreenMarksTests` (Show S1: ids sanitized and assigned, repeats in one reply renamed, the board replacing, moving, erasing,
  restyling and keeping marks, an edit of a gone mark keeping nothing, at most six with the oldest untouched taken down and named in
  the history and tool result, `#id` and the edit tags parsed and never spoken, the annotate tool's id / erase / emphasis / keep and its
  answer to a colour, the prompt and history notes, marks outliving the turn and its timers until Esc, a follow-up moving the mark it
  names, marks whose page changed taken down, the app / window / Space page watch and tracker)
- `ConsentPolicyTests`
- `ConsentPolicyLocalizedTitleTests` (F3 review: Spanish, Hindi and German send, delete, buy, confirm and quit titles have their
  effect, accents and case folded, whole words only ("Enviado", "भेजेंगे" aren't); leaving full screen isn't quitting; ordinary
  Spanish and Hindi buttons ("Aceptar", "Guardar", "छोड़ें", "रद्द करें") ask nothing; an English word in the same title still
  decides; a Spanish "Eliminar" click asks)
- `EscapeStopTests` (when the Esc tap runs)
- `DictationShortcutTests` (right Option by default and matched only by the right-hand key, the fn preset, matching an explicit shortcut,
  which keys conflict (right Option not with Control + Option), the Dictate key moving off push-to-talk's, held keys only with right Option
  then fn first, whichever shortcut is pressed first winning, the fn-key warning in curly quotes, every shortcut written the
  brand's way ("Control + Option"), one keycap to a key)
- `DictationKeyGestureTests` (hold to talk, slips, tap to start and stop, a long hold in tap mode, another key, a mouse press or a
  scroll while held, Esc, the 10-minute cap, a take ended elsewhere)
- `DiscardedDictateTakeActionLogTests` (a Dictate take discarded after "As you speak" typed words logs one length-only entry, once; one that
  typed nothing logs nothing)
- `DictateKeyStartsOnlyWhenHeldAloneTests` (a Dictate key pressed with another key starts nothing and leaves the Elf's speech alone, a key
  held alone begins the take after the delay, a quick tap in tap mode, Esc during the wait, a press or tap while the previous take is
  finishing shows no pill and leaves no hands-free gesture, a tap held past the delay stays its own hands-free take; the delay is
  released by hand and the gesture's clock is fixed)
- `FocusedFieldTextInserterTests` (the hard lines — password fields, secure input, private apps, a locked screen, another app in front —
  elfhub's own window, the insert → paste → type order, web areas, non-text targets only pasted into, private websites typed into but
  never read, `DictationPrivacyGate`'s table (the field's owner or the app in front blocked, a private or unreadable page, and with
  "Keep private websites private" off only the blocked app still counting), no text
  before the caret sent from a blocked app or a private website, a panel over another app judged by the field's owner (no read, no
  typing, no corrections watch), no Return or Tab typed, spacing, the paste fallback's deadline, 3 s and change count, heard text
  split, the pill's dictation states, a take typed as it was said still one action-log entry)
- `DictationPasteFallbackTests` (Paste never pastes the old clipboard: nothing typed after an unread ⌘V, its own pill text and
  length-only log entry, a clipboard that can't be borrowed presses no ⌘V and still falls back to typing, an early read (a clipboard
  manager) and a later one both get the words and the clipboard comes back only after the 3 s, an unread paste's promise answers for
  3 s, something copied meanwhile stays while the 3 s step still runs, a paste inside an earlier paste's 3 s makes no clipboard write
  and lets typing follow, the earlier paste's late read still gets its own words, an earlier paste's late deadline never ends a later
  paste's wait; a stand-in clipboard, a ⌘V counter and hand-released waits)
- `DictationTypingLedgerTests` (Type as I speak: only newly committed words typed, spacing around commits, a revised earlier commit stops
  it, a moved caret or field and the hard lines stop it, keys wait while a modifier is held, line breaks as spaces, the rest at key-up,
  the swap to the cleaned text only while untouched, after a failed swap the rest only while the words are exactly as typed, when you
  let go by default)
- `HardLinesHoldWhileTypingTests` (Secure Event Input turning on mid-typing stops the controller's `shouldContinue` closures; the
  hard lines re-checked right before the typing method refuse with nothing typed, in the inserter's ladder and at the live typer's
  key-up; the modifier wait covers typing and ⌘V, and a modifier still held after it sends no keys (a paste lets the ladder go on);
  Secure Event Input partway through typing says typing stopped; a discarded take's refusal shows no pill and logs as stopped by the
  user; the no-text-field pill leaves out "turn on Paste" when Paste is on, and the live typer's never does; Secure Event Input,
  modifiers, their wait and the field are injected; a fake typist and field stand in for typed keys and reads (while speaking too), so a
  stop tap during the first or a later addition types the take once, and another stop keeps its prefix and reason; a modifier going
  down mid-typing stops both the finished take's and the live typer's typing at that character)
- `LiveTypingKeyUpReplacementTests` (a failed key-up swap on a fake field: refused or ignored, the selection collapses to the words'
  end with nothing deleted; a swap that went in unseen keeps its caret and the rest isn't added again; new text the app left selected
  collapses to its end and gets nothing added after it; a selection that can't be read is reported unknown, so an unseen swap that
  starts with the typed words is never doubled; words left selected get nothing put in their place; the rest goes in once, even when
  its insert says it failed)
- `CommittedTranscriptTests` (Scribe commits at each pause after speech when typing as you speak, never on silence alone or after a short
  word, not early otherwise; AssemblyAI's formatted turns once and in order)
- `DictationCorrectionWatchTargetTests` (the watch reads only the element it was given, a finished take hands its typed element over, no
  element means no watch, push-to-talk, an Elf turn and a computer-use run end it, none starts while an Elf uses the pill)
- `DictationCorrectionLearnerTests` (a fixed name learned, punctuation left off, known words, rewrites, short, unrelated and everyday
  words left out, the same fix learned once, the edit found in a long field; the watch: settle, 30 s, unreadable or too-long fields;
  learned words saved in a throwaway folder; off by default)
- `DictationCleanupOnThisMacTests` (the picker's detail text says words are typed as heard until the list shows the pick;
  the user's language model by default, Ollama on localhost without vision or tools, the warm-up
  request with `keep_alive`, at most once every 30 s per model, longer to answer on this Mac)
- `DictationSnippetTests` (a phrase typed as its text in any case, punctuation between its words, whole words only, the longer phrase
  first, the text typed literally, after cleanup or the words as heard when cleanup lost a phrase, saving in a throwaway folder)
- `TranscriptionVocabularyTests` (each service's keyterm budget, the 1,000-character example, blanks and repeats, OpenAI's removed
  characters, the Whisper prompt's order and limit; "Words to recognize" parsed and saved in a throwaway folder; a recited list dropped
  in either order, real speech and one multi-word term kept, a recited last sentence cut but not after an abbreviation)
- `DictationTranscriptCleanerTests` (the fixed instructions first and unchanging, words → tone → transcript in tags → the rule, low effort
  and the "Dictation" usage line, room and time growing with the take, tone by app or web host, and each answer check; at a spend
  limit the words typed as heard with the limit's pill note, `resultAtSpendLimit`)
- `OpenAITranscriptionRequestTests` (the `gpt-transcribe` preset, both request bodies, no language or keyterms, moving retired OpenAI
  models, the wait for long takes; `stream=true` only for OpenAI's own transcribe models, and reading the streamed events)
- `OpenAILiveTranscriptionTests` (the transcription socket and its `session.update`, no words or language sent when there are none,
  keywords cut to what OpenAI takes, audio as base64 in 24 kHz chunks, server messages, items in the order said,
  a failed item skipped and remembered, commits at a pause after speech or a long stretch, never on silence alone,
  the choice with the OpenAI key)
- `RecordingFallbackTranscriptionTests` (audible seconds counted, a take over the limit not kept; a failed, unstarted or empty stream
  transcribed from the recording, a stream's answer used as it is, a recording-only take; OpenAI live and Scribe sessions over a fake
  socket: an answer cut off by the grace deadline or by a socket that breaks after key-up, or with a failed OpenAI live stretch,
  transcribed from the recording once (a clean take sends none), the
  stream's words kept when the recording can't be; a stream that never opens, or falls more than 30 s of audio behind, leaves the
  take to the recording, which records before the stream opens; a take over the cap says it was too long, also after an empty answer,
  while an incomplete answer to it keeps its words; each live session (also AssemblyAI) closes its socket when refused and gives up
  on a service not ready in 8 s, failing once; a take cancelled before its stream opens never makes a socket, and freeing an upload
  session doesn't crash; Scribe's batch request, answers and refused keyterms, and which takes use it) — its `FallbackHarness`,
  `ControlledStreamingSession` (which keeps the seconds it was sent), `LiveSessionUnderTest` and `LiveStreamFallbackHarness` (also
  Scribe's commit at every pause) take a usage tally for `SpeechToTextUsageCountingTests`
- `OnDeviceTranscriptionGuardTests` (`[BLANK_AUDIO]` is no words, a short take whole, long takes cut inside their pauses or at the limit,
  a silent take never decoded, an empty answer tried once more and a second believed)
- `AppUpdateTests` (which builds update, feed override, shipped Sparkle settings, Sparkle keeps an update waiting for the quit)
- `AppBrandingTests` (igloo menu bar template icon, the About window's version line with and without a build number or a version)
- `OnboardingV2Tests` (suggested names pass the rules and route without a pause, Suggest another, the natural voice offer and switch rules)
- `UserInterruptionMonitorTapDrainTests` (two consecutive quiet polls with an injected clock, events reset the quiet count, capped
  draining, tap reuse, pass-through without callbacks, and mode switches)
- `VisualSnapshotTests` (renders screens offscreen to PNGs — the Elf's pen on white, dark and orange backgrounds, every onboarding step (the
  welcome on its blue, also at the window's smallest size), the main Elf's and a side Elf's profile (on Background work), the main
  window's pages (`MainAppView(…, showsPagesBeforeSetupForSnapshots:)`), the menu bar panel, the About window's content (`about`), the
  notepad (a numbered note, and numbered steps beside a chat reply's) and the status pill (its states, and on white, blue, orange and dark
  grounds), the "Screen agent" card folded and open (with Replay), a run trace's replay on a click step and a drag step and Settings' list
  of replays (`computerUseRunReplay`, from a throwaway store with drawn screens), Usage and limits with sample usage and the chart's hover
  readout (`usage-and-cost`, `usage-chart-readout`), every shared control on the page, night and blue (`shared-controls`) and the Scheduled
  card's rows from a throwaway roster (`scheduled-rows`), the sheets and rows that hold text fields — the add-model sheet at each step, the
  add-a-schedule form, the new-Elf sheet, the voice chooser, the private-websites editor (also without Accessibility), Privacy and
  permissions' empty Action log and Run traces rows (`sheetsWithTextFields`) — in light and dark — only
  when `TEST_RUNNER_ELFHUB_SNAPSHOT_DIR` is set)
- `ElfMemoryKeepersTests` (an Elf's keeper folds only its own stream into its own user.md through its change log, never the main
  Elf's; an Elf not taking notes or gone is left alone; nothing from a session's first turn that read outside content on is a quote,
  another session starts unmarked; a long session read in windows ("part 1 of 2") and folded only after the last, a failed window
  leaving it unfolded; a session too long to read whole never sent or folded; the reader leaves out a session over its message limit;
  a keeper kept for each other Elf on the roster and let go with it)
- `MainElfMemoryTests` (only quiet, unfolded main chats, oldest first; an imported Elf's chat never
  folded, even after the Elf is deleted; transcript keeps text and notepads, drops errors; a quoted
  addition folded once through the change log with its source comment and undoable; a fact quoted only from the Elf never written; user.md
  changed while the model answered left alone; an unreadable reply changes nothing; an older state file keeps its folded chats; nothing
  while off, busy, not taking notes or too soon; on by default; Update now;
  a full memory makes no model call and leaves the chat unfolded; a batch stops once memory fills; one Undo of a rotation write;
  a service failure waits and doesn't count against the chat; a chat given up after five failures, Update now still tries it;
  failures sorted into service and chat; a signed-out plan is the service, not the chat; a cancelled fold is not counted, nor one a
  spend limit held back (no failure, no backoff, the batch ends), and only the user's own Update now says why (`updateNowStopReason`,
  cleared by the next press) while an automatic fold stays silent; a failing chat
  skipped for its wait, back with a new exchange; a deleted chat's failure
  dropped; lines that can't fit leave the chat unfolded and memory full until user.md changes; older state files load)
- `MainElfMemoryEditorTests` (an addition with its source comment and recorded hash; a title can't break out of the comment; the keeper
  removes only a line it wrote and nobody edited; 40 keeper lines kept in talked about with legacy lines untouched; the character limit;
  the keeper's oldest talked-about line makes room at the limit;
  a rotation not enough for the addition writes nothing; several additions rotate only what the kept ones need; when memory is full;
  no room told apart from nothing to note; missing headings added back)
- `MainElfMemoryToolTests` (remember writes a quoted, sourced line through the change log and ledger; the same fact twice writes once; quote
  not in this message, no remember word, notes off, a card number and a phone number ending in a full stop refused; a line that can't
  fit says user.md is full, nothing to write says so; forget removes
  matching lines, including the user's, says which and undoes; words the user didn't say, no match and more than 5 matches; tools only
  for the main Elf answering the user, never a
  task; whole-word matching; fact sharing no word refused; only the user's words after a turn or an earlier turn read outside
  content; a message over 2,000 characters refused)
- `MainElfMemoryChangeValidatorTests` (a quote only in the Elf's reply refused; matching ignores case, spacing and curly apostrophes; card,
  email, phone and keys refused, and the never-keeps tables (phone formats, long numbers, tokens, passwords, PINs refused; dates, years,
  short numbers, "password manager" and "pin the tab" kept; secrets beside dates still refused) while web addresses and "basic
  stretching" pass; fact under 300 characters and one line; quote of whole
  words, three words or twelve characters (punctuation padding doesn't count), in one message of at most 2,000 characters; fact shares
  a word with that message, everyday words tie nothing (removals exempt); after outside content every word of the fact must be the user's;
  duplicate of user.md; removals need a user quote; JSON read in a code fence or with text around; transcript marks the Elf's lines)
- `UserNotesRenameTests` (profile.md becomes user.md once; empty sections count as no notes; old files import)
- `ElfPagesTests` (the files list skips the app's data and links out, folders grouped with the Elf's own files first, user.md split into
  memory sections, source comments hidden and shown on hover with or without the keeper's record (`ElfMemorySection.hoverText`), older
  tasks weren't handed out by main)
- `ErrorReportingTests` (which errors are offered and only once, the setting, the user's stored keys by value and JSON secrets, key and
  token shapes, header and field values, names, emails, home folders, addresses, phone and personal numbers, useful text left alone
  including the real 400, elfhub-only demangled frames, the issue's sections and title, nothing personal in it, the new-issue link and
  shortening)
- `SupportLinksTests` (the Discord invite ships, bug, feature and question issues each with their title, label and template, the developers'
  email, only the versions added, missing links give no row)
- `AppLanguagePreferenceTests` (choices from an injected list, Base and repeats dropped, System then English then by code; the shipped
  bundle offers es and hi; each language named in its own language, only the first letter capitalized; the store writes `["es"]`, System
  removes the key, reads only its own domain (not the Mac's global AppleLanguages), a regional code reads as its language, an unknown one
  as System, so is a non-list or empty value; a relaunch is needed only when the choice's language differs from the running one; System
  follows macOS's own matching — "hi-Latn" isn't Hindi, no languages is English; the Mac's languages come from the global domain, then the
  any-application value; `MacLanguage` gives speech the Mac's language with its region; with
  System chosen a German Mac keeps English speech with its region, a Spanish Mac gets Spanish, and Español picked on an English Mac
  leaves speech English).
- `AppRelaunchAvailabilityTests` (each of the seven running things holds Relaunch now back with its own reason, screen work named first;
  the relaunch command waits for the process, then opens the app, with the id and path as arguments, never in the script, and tries the
  open once more; a waiting Sparkle update is handed to Sparkle's window instead; a helper that can't start leaves elfhub open and the walk no longer reopens by itself; the walk is saved before Sparkle's window or
  the helper; the reasons and the
  relaunch line stay within 14 words in en, es and hi).
- `AppVersionTests` (dotted numbers read, anything else none, "0.3" equals "0.3.0", each part compared as a number, 0.0.0 is a
  development build)
- `WhatsNewPresentationPolicyTests` (nothing before onboarding; an upgrader without a record comes from 0.2.0; only releases newer than the
  last seen and not newer than the app, newest first; a downgrade or unreadable version shows nothing; ≤ 10 pages with the newest first;
  an Xcode build counts as the newest release; the release to reopen; the seen version kept under its key, only moving forward; finishing
  onboarding means a new install never sees the release)
- `WhatsNewCatalogTests` (every release with notes in release-notes/ from 0.3.0 on, and a released build's own version, has pages or is
  listed without; versions unique and readable; every page has words, a real SF Symbol and at most one setup step; 0.3.0 offers both
  setups, a Try it and ends on the tour; its background-work example passes the background-work matcher)
- `WhatsNewPresenterTests` (only a quiet moment shows it — not during setup, the tour, a reply, screen work or over another sheet; what
  waits shows once; closing marks the newest shown version seen and drops what waited; a developer preview never changes the seen
  version; reopening marks it seen; an open sheet isn't replaced; Try it's example lands in the composer unsent, under typed words, and
  blank words change nothing; a release seen since launch is dropped; onboarding's end records it and clears what waits; reopen or
  preview over the update sheet records it first; a sheet going away mid-swap doesn't close the new one; another sheet sets it aside
  unrecorded; hands-free isn't quiet; the facts come from `AppRelaunchAvailability`; the test host's records are a throwaway suite; a
  0.0.0 build with the published id writes nothing; each button closes and goes where it says, setup steps never close, before onboarding
  only the window comes forward, a preview's Try it records nothing and nothing is sent; the walk: the progress store keeps and forgets
  it (nothing when not writable); a page's button pauses at the next page, on the last page it ends; Skip, Done, Esc or the row's Done
  end it, recorded seen; a saved walk is the way back at the next launch, no sheet by itself; one seen since or past a newer release is
  forgotten; a relaunch from the language page opens again at the next page once; previews never write progress; onboarding's end
  forgets it; the sheet going away pauses it, even before its onAppear when no other sheet is up; a walk the user reopened is kept
  though seen, dropped for a newer release, and its relaunch reopens it once; a relaunch from the last page ends the walk; a failed
  relaunch keeps the walk but not its reopening; a walk saved without its reason reads as an update's)
- `LiveCaptionTests` (off by default, word-aligned timing for both progress kinds, the transcript grows and keeps the newest text, the pill
  never carries text, captions clear on a new turn, Esc or acting, reading time)
- `ElfsFolderMigrationTests` (Elves/ moved to Elfs/ with everything inside, both folders kept apart, the roster moves before it reads, test
  rosters never move siblings; another Elf's own user.md and the main Elf's stay where they are, an existing notes-about-you.md
  untouched)
- `BrandDesignSystemTests` (palette roles in light and dark, the interface in the system font and Inter no longer bundled, bundled fonts
  load, Fraunces axes and display sizes, Fraunces only for Latin-script languages (Hindi and other scripts get the system font; Fraunces
  has the Spanish letters and no Devanagari), the literal mono's ligatures off, avatar initials and fills, older elf.json without an avatar
  color, the usage chart's validated colours, a press scaling only when motion is allowed, the white focus ring only on blue or night
  buttons, field height and border and ring colours, a multi-line field growing with its lines and a one-line one staying 32 pt, a label 6
  pt above its field, a search field with its magnifier still 32 pt, a `DSTextField` named for VoiceOver by its label or by the name given
  to `init(unlabelled:…)`, an empty field's example in the tertiary colour (checked in colour and by drawing the field offscreen: plainly
  lighter than the same words typed, in light and dark) that starts where typed words start (one-line and wrapping fields), the neutral
  badge's edge, a tooltip's 240 pt limit, keycaps and fact lists
  (identical facts keep a row each; VoiceOver reads each fact alone, never its tick — read from SwiftUI's Accessibility tree), the listening
  dot's scale following the microphone and resting under Reduce Motion, the status pill and the caption panel solid night in both
  appearances (drawn offscreen), the notepad's card filling its window to every edge so no clear margin takes clicks (drawn offscreen),
  numbered circles only in the notepad's own text style; every offscreen drawing is checked at 1× and at 2×, drawn afresh at each
  scale so the display the tests run on doesn't matter; when the test host gets no Accessibility tree at all, as on a CI runner without
  Accessibility, the fact list's VoiceOver check is a known issue there, not a failure)
- `BrandContrastTests` (the brand's colour pairs are readable in light and dark, from the resolved colours themselves: the three text
  colours reach 4.5 to 1 on the page, cards and quiet panels; labels reach it on the fills and tints they sit on — white on `accent`,
  `accentHover`, `destructive`, night and `elfPenLabel`, `accentSubtleText` on `accentSubtle`, and the success, warning and destructive
  text on their soft fills; a sidebar row's label reaches it and its icon 3 to 1 on every fill the row takes; text on a hovered list row
  on each surface the list sits on; a model row's pills ("sees screen", "needs key", "not used yet") on the page, cards and quiet
  panels; the quiet words on night, white on a keycap on night, night on white (the inverted button), white on both ends of the
  welcome's blue, violet on its soft fill, and the "Main" tag on its tint over every fill its row takes; the focus ring reaches 3 to 1
  on the page and quiet panels; white initials on every avatar fill)
- `WelcomeScreenTests` (the welcome shows only before setup has begun — never mid-setup or once done, and for a saved step that is no
  step —, its arrival stands still under Reduce Motion, keeps each part's beat and plays only the first time in a launch (a welcome that
  finds it already claimed still comes to rest, without moving), the footer's "Step n of 7" counts the steps after the welcome)
- `BrandSourceLintTests` (every file in `elfhub/` but `DesignSystem.swift`: no raw colour (`Color(hex:)`, `Color(white:)`), named colour
  (`Color.white`, `.foregroundColor(.white)`, `? .white`), raw font (`.font(.system(`, `NSFont.systemFont`), text size off the scale,
  corner radius, shadow or animation timing (`.easeOut`, `.spring`…), no `.roundedBorder` text field, no `TextField` or
  `SecureField` without `DS.noFieldPrompt`, and no key written in lowercase (`DSKeycap("esc")`, `(esc)`);
  comment lines are skipped, each allowed exception is named with its reason, and each form of a rule (`.cornerRadius(8)`, `.easeOut`,
  `Color(white:)`, `? .white`) is caught by its pattern; also the system's colours (`Color(nsColor:)`, `NSColor.system…`,
  `NSColor(calibrated…)`), named colours in `strokeBorder`, `background`, `tint` and `border`, `interpolatingSpring`, a bare
  `withAnimation {` and `.animation(.default`, mono sizes off the scale and display sizes other than 24, 30 and 40, the Elf's pen
  widths and dash only from `DS.Pen`; a failure says to
  use a `DS` token or add an allow-list entry with its reason; every outlined capsule has circular ends; the ink burned into screenshots
  is the overlay's `#1F74E3`)
- `ElfAvatarPictureTests` (the main Elf always on Igloo Blue even with a saved color, side Elfs keep theirs, any picture becomes a small
  square without blowing small ones up, non-pictures refused, saved in `.elfhub/` out of the tools' reach, shown at once and removable, main
  can have one, a deleted Elf's folder never comes back)
- `SystemVoiceCatalogTests` (voice chooser sections, dedupe, search, the most natural installed voice when none is picked)
- `OnDeviceVoiceModelLayerTests` (both layers list it, what's missing until chosen, an elf's on-device voice, push-to-talk audio handed to
  the model, a late on-device piece reporting nothing after cancel)
- `OnDeviceVoiceModelTests` (compute tiers, best picks, catalog integrity, pasted repos, voices, store choices, audio conversion)
- `ElfFolderGrantTests` (only granted folders, no `..` or links out, writes need the switch, undoable writes, folders-or-web, grants never
  exported; a background session's `write_user_file` over an existing file only after `read_user_file` in an earlier round, refused
  for a second session or after the user's edit)
- `WebSearchProviderTests` (each service's request and answer incl. DuckDuckGo's results page and Firecrawl, no provider without a key,
  DuckDuckGo by default, off, the model's own search with DuckDuckGo standing in)
- `ClaudeAPIRequestTests` (preserved thinking's history check: a direct request on a model that runs it asks for "error" under the
  thinking-binding-controls beta, one whose history changed asks for "drop_block", older models and other endpoints get neither, every
  model that runs it is listed, the dropped blocks read from `message_start` and replaced by a fallback's final `message_delta`, unknown
  entry types ignored, and only "bound to a different conversation" from Claude's own API on a model that checks is sent again, exactly
  once)
- `ComputerUseProviderTests` (the computer toolset only direct and on models that take it, results echo `toolset_name` with the screenshot,
  images after tool messages for other providers, Gemini's function responses before a result's screenshot, no fallback during a run)
- `ComputerUseToolCallTranslatorTests` (toolset members and perform_screen_action to steps, in each coordinate convention, refusals, zoom
  size, read_page as its own command, click_element with its number and refused without a whole number ≥ 1)
- `ServiceAccountTests` (one key used in several places becomes one account, numbered names for different keys, imports skip what's done
  and don't bring back a removed row, legacy items collected per service and custom host, replacing updates and removing deletes the old
  copies, the same key reused, which account a use picks, a model using its service's key, usages (a web-search key only while its
  search is selected), kinds, what each service powers, the key editor's caption naming the saved key by its ending only, fallbacks to
  Apple's, older saved models, saving a model saves the account and removing it keeps the key; a server on the user's network — 10.x,
  172.16–31.x, 192.168.x, not 172.32.x or a public host — needs no key to be ready but sends one saved for its host, one on this Mac
  takes none, Claude's format always needs one)
- `ServiceAccountKeychainFailureTests` (in `ServiceAccountTests.swift`; a Keychain that refuses a key: adding, replacing and removing
  throw and change nothing, a refused replacement still tells the views, a removal refused part-way keeps the account and its key, a
  refused import is retried next launch, a refused model save saves no model, the messages name no key)
- `ServiceAccountKeyCheckTests` (Check key: OpenRouter checked with its key request, the key only in a header, ElevenLabs 401
  `missing_permissions` named as speech-only, Gemini 400 `API_KEY_INVALID` as refused, an unreadable success never "works"; stubbed answers;
  `ServiceAccountModelListKeyCheckTests`, same file: model-list services through the one stubbed request, HTML or `{}` never "works")
- `ElfUserNotesTests` (every Elf has its own user.md and reads only its own, in its prompt and with read_file (any case); no Elf's
  file tools or tag write it in any spelling (refusal text, rename onto it); remember changes only the answering Elf's notes, through
  its change log; only the main Elf's export carries it, an import starts from the starter and is marked imported; the main Elf's
  notes copied once to each Elf that read them (not imported ones or ones with their own, source comments left out, through the
  change log, never again); a roster load no longer moves an Elf's notes)
- `ElevenLabsScribeTests` (the realtime address and keyterms within the budget, the chosen language sent or left to detection, the
  language setting and Apple's locale for it, audio in chunks of at least 100 ms, the committing chunk ending in silence, advisory
  warnings, reading answers, the missing-key message; v3 Live by default and v2 as a choice, a long take committed at a pause after 20 s
  or at 30 s, `previous_text` cut to the end of what came before and sent only when given)
- `SpeechActivityDetectorTests` (synthetic buffers, never the microphone: silence and a quiet room start nothing, a cough or a short
  "mm" starts nothing, a voice starts an utterance within half a second, a 0.9 s pause ends it and a breath doesn't, the 30 s cap and
  the quiet gap after it, speech over a playing reply must be clearer, reset; at 48 kHz: steady pink noise and a hum starting
  mid-session start nothing, a fan's low rumble is learned as the room within seconds, speech over a fan is still heard and ends; the
  pre-roll keeps only the newest audio)
- `HandsFreeSessionTests` (fake microphone, counting speech-to-text sink, hand-driven clock and lock watcher: the indicator on before
  the microphone opens and off after it closes, through every path; off until started; refused in text-only mode, without the overlay,
  while locked, at a spend limit (saying which), when the microphone won't open; headphones only by default, speakers only with the
  echo-cancelling setting, taking the headphones off ends it (checked on the quiet clock, before each sentence and on resume), only a
  headphone source counts as headphones; started paused while something else holds the microphone; silence and a cough send nothing, a
  sentence sends only its pre-roll, speech and closing pause; no sentence while another take, a run or a card holds it, or while the
  service is busy; speaking over a playing reply stops its voice, with nothing playing it stops nothing, its faint echo doesn't; two
  quiet minutes end it, only a sentence that became a turn or the Elf speaking restart the clock, never mid-sentence or while one is
  transcribed, and it runs while paused; lock and sleep end it (a sentence under way or being transcribed is thrown away); a spend
  limit at a sentence's start ends it unsent; an ending can leave its line to the caller; its sink isn't kept alive; pause and resume)
- `HandsFreeIndicatorTests` (the pill shows the mode whenever nothing else is shown, Esc never hides it, exactly one orange dot in
  every phase while on and none while off; the menu bar glyph's dot, tooltip and VoiceOver label; a session drives the overlay
  through the bus; the pill moves to a screen that is still there when displays change)
- `HandsFreeWiringTests` (CompanionManager's hands-free decisions, pure, without the shared manager or a microphone: a hands-free
  sentence gives the consent gate no words, so "send it" brings the card where held-key words don't; it never answers a card, empty
  words and words after the mode ended make no turn and cancel nothing; who holds the
  microphone (another take, Dictate, a run, a push-to-talk start pending); a spend-limit stop shows the hands-free line; losing the
  overlay ends the mode; the audio ring hands chunks over in order and drops whole ones when full; a hands-free turn's tool context
  says its words authorize nothing)
- `HandsFreeTakeTests` (a hands-free sentence through push-to-talk's take with a fake speech service: set up at once so early audio
  waits, exactly the audio handed in reaches the service, the words are submitted; cancelled sentences submit nothing and one cancelled
  before connecting never connects; nothing after the take is sent)
- `SpeechCaptureTests` (audio heard while connecting goes in first, in order, as copies, at most 30 s, a buffer that can't wait
  reported; sessions that ignore the text before speech; the resampler's tail at the end of a take; a silent take never uploaded; M4A
  for OpenAI and WAV for other servers, both built without a file; the WAV header)
- `ProviderKeyRowsTests` (keys grouped one row per provider in provider order with custom hosts last, which rows offer Check balance,
  each row's usage identity, the month spend line with "at least" for an
  unknown month, a reached total limit said on every paid row (with or without its own limit, at the gate's boundary, within 14
  words), no line for a host marked free or an always-free provider, a key for a host on this Mac counted as On this Mac with no
  line, as its senders count it).
- `ProviderAccountBalanceTests` (which models have a balance to read, one account per key, each service's request, reading OpenRouter /
  DeepSeek / ElevenLabs answers, errors, never from the test host)
- `LanguageModelUsageTests` (each provider's counts with cached input apart, OpenRouter's cost, only known servers asked, the bundled price
  list and model matching, Claude's cache rates, long prompts, web searches, OpenAI's cached input, free and plan models, unknown models and
  Claude behind a proxy, daily totals per model and kind, requests without counts, a price the user set, saving, reset, the test
  host's own folder, every response recorded with its kind, an Elf turn that can hand over screen work still counts as chat, formatting,
  the price list covering xAI, Groq, Mistral, DeepSeek and Together and only known services, Grok's long-prompt card, DeepSeek's cache
  hits, an OpenAI preset at a proxy unpriced, an OpenAI-compatible setup at Google's address priced from Gemini's list, a stopped or
  refused request counted with the usage already reported, a stop before any usage recording nothing, a finished request counted once,
  every failed request reported to `onModelFailure` after its usage is counted and before it's rethrown)
- `LanguageModelUsageMigrationTests` (each earlier usage entry goes to its provider, entries that meet are added together, user prices
  follow their model and migrate once, the old usage file is left untouched and Reset removes both, a deleted custom endpoint's usage and
  price stay together)
- `SpendLimitPolicyTests` (a provider or the total at its limit stops, 80% is the first approaching amount and 4.99 of 5 still allowed,
  the boundary within a rounding error ($2.40 of $3 approaching, a hair under $5 of $5 reached), a month's total the same in any order,
  the provider's limit reported before the total and a tie going to the provider, free and marked-free providers never limited, an
  unreadable month stopping only where a limit applies, other custom endpoints limited like any paid provider, months following the
  local calendar, February's last day, January's last month being December, day ranges and month names)
- `SpendLimitStoreTests` (limits and the total surviving a relaunch, a limit of zero, less, nothing or infinity removing it, a limit
  above $1,000,000 never kept, also when read back from defaults, only a private-network host being markable free, also when a damaged
  list is read back, notices kept for the current month only and forgotten for Reset, the acknowledged unreadable month remembered, the
  shared store never on standard defaults)
- `SpendLimitGateTests` (this month's spend from models and speech, last month left out, the third request stopping at the limit, the
  approaching notice once a month per limit value and again after a raise, the reached notice with its two actions, always-free and
  marked-free providers left out of the total, an unreadable month stopping only limited providers until accepted, the unknown notice, the
  exact chat, pill and spoken copy, nothing added up without limits, the month following a time-zone change while the app runs and rolling
  over at local midnight, a quiet check (`raisingNotices: false`) raising and recording no reached, approaching or unknown notice so the
  next notifying check still raises it); support in `SpendLimitTestSupport.swift`
- `SpendLimitTestSupport` (a helper, not a test: `makeSpendLimitTestGate(today:languageModelUsageFileContents:)` builds a gate on
  throwaway ledgers and a throwaway limits store, and `sampleSpendLimitReachedError()` a stop to show)
- `UsagePageModelTests` (the periods' days, a provider's models and speech added up, unpriced speech and voice warned only under a limit,
  a price the user set counting, a private-network host markable free and then $0, requests without token counts shown for paid
  providers only, other custom endpoints' own card, a limit with no use still a card, card order, month dollars agreeing with the spend
  limit gate, chart colours staying with their provider across periods, all time by month, none for today, the month header; slot 1
  at the bottom of a stack and Other on top, the not-counted warning following this month whichever period is shown, a marked-free card
  without a limit, a $0 paid provider adding no Other, each card's chart series, a marked-free host's cost left out of the kinds of work)
- `UsageAndLimitsPageTests` (the page's words: Reset, the footnote (a turn under way can go over; its ⓘ on how each request is
  checked), the unreadable banner by whether a limit is set and its ⓘ with and without saving suspended, "at least" in the header, the
  period names, the limit meter from 80% and at the limit (the gate's own boundary), requests without token
  counts; typed amounts read one way for limits and prices (decimals, thousands, comma decimals, refusals) and written back without
  `Int`, a limit up to $1,000,000 with its error words; a requested limit opening now or after the price sheet closes; Reset clearing
  both ledgers, lifting a suspension and forgetting the notices; Check balance only for a provider that reports one with a saved key;
  the chart's stacks (`dollarsBelow`, `isTopOfStack`, month buckets); the page and the gate agreeing on an unknown month; "No usage
  yet" once the user counted from what's readable and nothing readable is left, `showsNoUsageYet`)
- `SpeechLayerUsageIdentityTests` (also `SpeechLayerUsageIdentityWiringTests`: a voice not set up unchecked, every Scribe stream model and
  the OpenAI live resend counted where checked, a reminder read by the system voice at a limit; the speech-to-text and voice identities
  matching where the senders count, an Elf's own voice under its
  service, a paid speech service refused at its limit, on-device and localhost never refused, the pill lines)
- `SpendLimitEnforcementTests` (a request checked before sending never reaching its provider, a turn admitted under the limit finishing
  every round, a burst crossing the limit only by what was already admitted and the next turn and background request stopping, a wrapper
  without a gate checking nothing, no error report for a spend limit, the spoken line naming the limit, a stop never taken for the user's
  own stop nor restarting a turn mid-reply (`restartAfterFailure`), a stopped turn's banner text and buttons, the chat's notice shown in any
  chat until closed or a button is pressed, Switch model leading to a side Elf's own model only when that model answered (a stop naming no
  model leading to Models), no key-up screenshot when the model that will answer is at a limit or can't see, the key-up screenshot following
  the fallback that will answer (`takesKeyUpScreenCapture` with the selection's quiet check), a heads-up never hiding a stop, a stop taken
  down by a turn let through on its provider or a paid one for the total, a notice taken down when its limit's value changes, the store's
  wrapping on the shared gate before every request, a switch away from a model at its limit taking down that limit's banner
  (matched by the limit, not the whole error) and no other, the switch banner's button passing its action and closing it)
- `SpeechServiceUsageTests` (the bundled speech prices and only known services, Groq's 10-second minimum, speech priced per hour and voice
  per million characters, this Mac free and unlisted models unpriced, speech addresses grouped by host, sends added up per day and model, a
  price the user set for an unpriced service, speech prices kept apart from model prices, saving, reading back and reset, the test host's
  own folder, a provider's spend over the days asked across models, speech and voice, unpriced items adding nothing)
  — also holds `CapturedSpeechUsageReports`, `temporarySpeechLedger()` and `localNoon(year:month:day:)` for the speech and voice client
  tests, and `VoiceUsageCountingTests` (voice services under their provider and priced per character, Apple's voice counted free, an
  ElevenLabs or OpenAI-compatible sentence counted only when the service answers 2xx, one stopped after the answer still counted, a local
  server "On this Mac", characters counted as code points so non-Latin text isn't undercounted; every send through a canned sender,
  none to the network)
- `SpeechToTextUsageCountingTests` (a stream's audio reported once it opened, once however its end races, from any thread, never for
  a connection that never opened or ended first; a connection billed for the time it stayed open; a buffer counted by its frames and
  rate; a failed Scribe stream's seconds counted beside its upload and only what reached the stream; a stream that never opened counting
  nothing; an answered stream counting what it was sent; Scribe's 0.35 s commit silence counted at key-up and at a commit along the
  way, over the fake socket; AssemblyAI billed from "Begin" to cancel, and not at all when refused; a Scribe batch send counted only
  when accepted (its refused-keyterms send not); a silent take neither uploaded nor counted (OpenAI-compatible, and Scribe batch
  through a request stand-in that can't send); an OpenAI-compatible upload counted at 2xx only, plain or streamed, once, through
  the session's test-only request sender; each service's provider and model, all on the price
  list; Apple's recognition and downloaded models counted as free on this Mac, ending at the answer, an error or the cancel, and the
  wrapper passing the provider's properties through) — also holds `SettableClock`
- `UsageProviderIdentityTests` (each model setup's provider — services, custom hosts, on this Mac, ChatGPT plan —, saved as one string
  with unknown ones kept, lining up with Providers and keys rows, price list names and always-free providers, provider-scoped model keys,
  Gemini behind a proxy has no list price)
- `UsageLedgerFileStorageTests` (a model entry with a newer build's category or pricing source and a speech entry with a new layer
  written back value for value after a record and save, marking only their month; an undated one marking every month; entries that
  aren't objects kept; a readable file round-tripping unchanged with nothing set aside; which files are wholly unreadable; a file that
  isn't usage, or a newer version, copied aside at load before any save, for both ledgers; a copy that fails leaving the file unwritten
  and every month unknown; a copy already made today reused, a different file under its name never overwritten; an unreadable version 1
  file moved aside, or left with no v2 written when that fails; Reset removing set-aside copies and unreadable entries and lifting a
  suspension; set-aside names and days; throwaway folders only)
- `ConversationHistoryBudgetTests` (short chats unchanged, long messages keep start and end, oldest dropped first within the total, the
  newest always kept, the pipeline's history within the budget)
- `StableRequestBytesTests` (the same request is the same bytes with sorted keys on Claude, OpenAI-compatible, Gemini and the
  Responses API; Claude drops every blank text block, its own too, even before thinking, and sends a kept [thinking, empty text]
  round as its thinking; each direct Claude request, cache breakpoints aside, starts with the bytes of the one before; a
  reasoning-only Responses turn isn't replayed; Gemini leaves out whitespace-only text; OpenAI-compatible puts a "…" reply between
  two user messages in a row (text or images, not after a tool message) and each request starts with the bytes of the one before)
- `EmptyReplyHistoryTests` (a turn that only pointed or annotated is remembered as "(pointed at the screen without speaking)", words
  spoken with pointing are kept as they are, a turn with no words, notepad, note or pointing is left out question and all, a
  note or notepad without words is kept, and the Claude request after a point-only turn has no empty text block and valid roles)
- `ComputerUseLoopGuardTests` (the step setting and its choices, time and rounds scaling with it, read-only rounds using no step and
  running out per request, a longer limit past 15, waits using no
  steps or active time, polling with tiny waits still running out, waits refused past 5 minutes or the request's half hour, waits and
  wait-only rounds pooled across sub-tasks, the out-of-time reason naming the request's allowance, the deadline, a wait that would end past
  it refused, budgets, failures, the same action repeated never nudged or stopped, a looking step, fingerprint)
- `ScreenPrivacyReviewTests` (numbers hidden in the controls list, titles inside the fence, invisible characters removed, rows outside the
  window left out, screen grants only from the user's words and running out, unnamed websites ask)
- `OpenAppOrWebsiteTests` (open steps from the tool, http(s) only, one at a time, apps found by name, a website opens in the browser in
  front, plain descriptions)
- `SpokenStopCommandTests` (stop words heard, negations and nouns not, only the newest words)
- `SensitiveIdentifierTests` (every pattern compiles (`patternsThatDidNotCompile`),
  personal numbers hidden through a long text, cards with checksum, SSN/SIN/health card, labelled values, everyday numbers left alone,
  box conversion, a card number blacked out through real text recognition)
- `PrivateWebsiteTests` (sites and subdomains, look-alikes, patient portals by name, acting there is the user's step, HTTP(S) page hosts,
  incomplete browser scans, the screenshot label only where an unchecked browser has a window, and each browser's id added for
  DuckDuckGo, Firefox Nightly, Tor Browser, LibreWolf, Waterfox, Comet and Atlas)
- `UntrustedContentFenceTests` (matching markers, an 8-hex random marker, text that can't close the fence, `textForPeople` showing each
  fenced text once and keeping a look-alike closing tag as content, staying quick on a 40,000-character line with no fence)
- `AccessibilitySnapshotTests` (rows in the model's coordinates, fenced screen text, no password values, only this screen and useful roles,
  row cap, a megabyte-long label or value cut before it's cleaned and formatted in well under a second)
- `AccessibilitySnapshotWalkTests` (browser page walked first and deeper, once, largest web area is the page, non-browsers keep the window
  walk, link addresses http(s) only, element and time limits, the page's frame returned and a page control centred under the toolbar
  not listed while the toolbar's own button is, on a fake tree)
- `BrowserPageReaderTests` (read_page on a fake tree through the walker: only the page's controls numbered, in reading order, off screen and
  deep ones too; a nameless control named by the text ≤3 levels inside it; headings and the page's own text; 400-control and 40-heading
  caps, the text in whole pieces up to 3,000 and a number at the mark still hidden; a megabyte-long text, heading, name and value cut
  (20,000 / 2,000) and read and formatted in well under a second; non-http links dropped; a password field without its
  value or its inner text as a name; element N's node kept; no web area, not a browser,
  private, blocklisted or elfhub in front → the reasons, the private-website check only for a browser)
- `BrowserPageElementClickTests` (click_element's finding of element N with the page faked: in view → no scroll; out of view → one
  scroll, a 0.25 s wait, read again; still out of view or of no size → couldn't scroll; covered at its centre → scrolled once, then in
  view or couldn't scroll; unreadable, another page host, role or name, before or after scrolling → page changed; the shared page host and
  control name rules; the refusal texts; the step's words "click element 12 (link “open”)", cleaned)
- `BrowserPageFormatterTests` (fenced numbered rows with role, name, state; link addresses without scheme, query or fragment and cut;
  on screen / above / below; disabled; no password value; personal numbers hidden when asked; the page can't close the fence; text cut at
  3,000 and its lines kept; a label and its number in separate texts (MRN, date of birth) hidden, and side by side in the extension's
  single collapsed block of text; "(… more not listed)"; a page with nothing but its fence)
- `ComputerUseRunSafetyTests` (Esc for the whole run, takeover between steps, run ids, no fallback replay, drag judged where it drops,
  default button double-click)
- `ComputerUseWakeGuardTests` (the keep-awake assertion held for the whole run and released, a second begin releasing the first, none in
  the test host, the session state's reasons, no step firing on a locked screen or in another user's session — logged as the user's step —,
  sleep ending a wait at once while Esc still does, a wait never starting on a screen the session check finds locked and one that ends on
  another user's session throwing, a lock mid-run ending the sub-task as the user's step, the pointer never put back on a sleeping or
  locked screen; the live screen never capturing a locked screen (screenshot, settled look, zoom, comparison frame) and dropping a
  screenshot or comparison frame taken as it locked, through a counting `ComputerUseScreenCapturer`; the window's controls never read
  from a locked screen and never returned when read as it locked; `FakeComputerUseWakeGuard`)
- `ComputerUseFeedbackSettingsTests` (both quiet-screen-work switches on by default; each reads its own key, from an in-memory
  `UserDefaults` subclass, so no preferences file is written)
- `QuietScreenWorkMarksTests` (marks off: no pointer preview or 350 ms pause before a step, the approval card still shows its target,
  nothing placed after a hand-over, point_at / annotate answered "not shown: on-screen marks are off…", the prompt's no-pointing line;
  marks on: today's preview and prompt)
- `SpeakableMarkdownFilterTests` (each markdown mark spoken as its text, links as labels, a fence spanning sentences said once and
  skipped, a fresh filter per reply, table rows and separators, snake_case and a mid-sentence hyphen untouched,
  a one-line fence, a year not a list mark)
- `SpeakableMarkdownSpeechPathTests` (a task report as complete text, a streamed fence across sentences, an emptied sentence still runs
  its notepad reveal)
- `ReplyCardParserTests` (each card kind from its fenced JSON, lenient forms (plain-string steps, numbers as text, one source as
  the object), cells keeping their JSON type, markdown around cards kept in order, a card fence inside ordinary code is code, an
  unknown `elfhub-` fence is code; malformed, partial (unclosed, mid-stream), 19,000-deep and over-limit cards shown whole as plain
  code without a crash, brackets in strings and comments not counted, chart values held within ±1e15, an empty card as nothing;
  every streaming prefix shows the whole card or none; Copy's plain text, cells with tabs, line breaks or quotes quoted; segment
  names stable as a reply grows; `ReplyCardSegmentsCache` parses once per text version)
- `ReplyCardWriterTests` (each kind, lenient forms included: parse → `ReplyCardWriter` → parse gives the same card and the writing
  is stable and one JSON line; the `Codable` form round-trips; every prompt example round-trips; numbers, yes/no and null written
  as JSON; the Elf's item ids kept, a repeated id refused)
- `ReplyCardSafetyTests` — `ReplyCardFileLocatorTests` (a files card reaches only files `ElfHome` allows in the Elf's folder,
  never through the `attachment:` prefix: no absolute, `~`, `..`, link-out, app-owned or missing paths; documents open, apps, scripts, links, web
  pages, executables and folders are only shown in Finder; a file swapped for a link leading out is refused when asked again),
  `ReplyCardSourceLinkTests` (only http(s) with a host and no user opens; the host shown whole and the path apart; a look-alike
  or encoded host shown and opened in punycode; parsing keeps text only), `ReplyCardSpeechTests` (a card is never read aloud,
  only its kind's mention of where it is shown, said where its fence closes, also across sentences, with ``` mid-line in a cell from the real sentence
  splitter, and in captions; only a line that is exactly ``` closes a card), `ReplyCardChartColorTests` (no chart series is blue
  or orange; one series is the neutral ink), `ReplyCardViewSourceTests` (only `ReplyCardText` is selectable; the card files never
  use `FileManager`), `ReplyCardTitleRequestTests` (the chat-title request carries a card's mention, never its JSON),
  `ReplyCardHistoryTests` (a saved chat keeps the raw markdown and its cards parse again), `ReplyCardPromptTests` (cards told on
  every turn; every prompt example parses as a card)
- `ScreenCardTests` — `ScreenCardStackTests` (a dragged card stays put through other cards, growth and ticks until closed; never
  taller than its limit; the cap of 3 closes the oldest first; close all; ticks flip one item, only on checklists, and write back as
  a checklist), `ScreenCardPlacementTests` (top right of its display, never over the notepad or another card, inside the screen
  when full or too tall), `ScreenCardsControllerTests` (the event opens a card, Esc closes all but a checklist the user ticked,
  only the user's own ticks count, Esc with only cards closes only the cards (`escapeResponse`), cards hidden during a screen
  agent run and back after, a card of a reply already shown never again, a new card may take the place of the one the cap closes,
  turns leave cards where they are, the cap, one card per id, close one, no screen no card; Esc watched while a card is open),
  `ClosedReplyCardBlockTests` (closed card blocks in order, with their card when it parses), `ScreenCardPresenterTests` (a spoken
  turn's card goes on screen once, as its mention starts and in order; nothing said at the opening fence; malformed, over-limit or
  no-screen cards said to be in the chat, voice and captions; each card carries its reply and place; a typed turn's stays in
  chat; nothing after a stop), `ScreenCardCutOffSpeechTests` (push-to-talk, typed send, Esc, the Dictate key or the voice off
  before a card's sentence: no card opens; sentence actions that wait to be heard dropped on stop, run as it plays),
  `ScreenCardSpeechTests` ("on screen" only for the kinds shown there), `ReplyCardImageTests` (the picture card parses and writes
  back; a picture in the Elf's folder or an `attachment:` one with its origin and real path or name, never the Elf's text; a 100 MP+ PNG and a
  PDF named .png refused before decoding; a link or pipe swapped in never read; thumbnails kept until the file changes; web
  addresses, absolute, outside, linked-out, app, SVG, text and missing paths refused; no card view loads from an address),
  `ScreenCardMotionTests` (no window animation; no animation in the card views or ReplyCardViews.swift; the card panel becomes key
  only when needed; the screen agent's run says when it starts and ends)
- `QuietScreenWorkSpeechTests` (updates off: approval prompts unsaid, one chime per card, also at turn end; a bare "yes" to a send
  chiming again each time; the takeover unsaid during a run but a timeout said, lines outside screen work said; the presenter leaving
  the line before each hand-over unsaid, keeping its notepad line, and saying only the closing summary, also when that round points or
  saves a file (presenter and through `ElfAgentLoop`); a turn without a hand-over said at round end; Esc dropping held sentences; the
  prompt's announcement line swapped and nothing else; the same chat text either way. Updates on: sentence by sentence)
- `ComputerUseRunTraceTests` (nothing recorded or captured with recording off, a before and after per action, a shared frame stored
  once, typed text and personal number redaction in step lines and reasons, including overlapping redactions, the marker where the
  click landed; a round's later actions getting their own after while `latestCapture` stays the model's; the report round's plain
  capture; no trace frame of a locked screen, nor its settled look (the run ends as the user's step); typed text only as a length, also
  in a failed step's reason and the round's words, in another round's words and the sub-task (personal numbers hidden too), a short
  typed text never overwriting the sleep reason; a refused call's words cut; only masked frames stored; declined and user's-step steps
  with their reason; waits, refused waits and a sleep mid-wait; the run's words, ending and identity through `runSubtask`; a hand-over
  setting `hasTrace`; the 1 GB cap deleting the oldest; leftover frames removed but not the trace being recorded; delete all; decoding
  with defaults; the test host's throwaway folder; a read_page step kept as its kind and element count, never the page's text; a
  scrolled click_element kept as a click at its pixel, with the fresh capture as its before and the earlier step's after taken before
  the scroll; one whose fresh capture failed kept as a refused click; `TraceRecordingFakeScreen`)
- `ComputerUseRunReplayTests` (playback shows each step's before then after, skipping a missing side, stops on the last frame and starts
  over; stepping pauses and opens a step on its first frame; the marker on the resolved point, placed into a scaled view, a drag's line
  and a scroll's direction, none for steps without a point; "typed N characters"; a lock or sleep shown as the run's end; Replay hidden
  when the trace is gone or `hasTrace` is false; a trace's size)
- `ComputerUseSessionTests` (a pointer step on a password field waiting for the user's turn, its typing never sent, ten minutes pausing; wait-only rounds use no steps, read_page answering with the page — no step, screenshot or action — or why
  not without stopping the round, the latest map kept, refused after the request's 30 read-only rounds; click_element clicking the
  element's centre pixel through the usual step — on the model's screenshot, or on a fresh capture after scrolling (also the target
  check's), read again after that capture (moved → captured once more and clicked where it settled; still moving or changed → refused)
  — and refused with no map, after a failed read, an unknown number, a changed page, one it couldn't scroll to or another display
  without acting, a locked screen ending the run before anything scrolls; long waits refused with the reason, a run's half hour of
  waiting, a 50-step limit going past 15, the waiting pill, the prompt's step limit and waiting advice, rounds in order with one fresh
  screenshot, stop at the first failure, looking steps, a screenshot, zoom or read_page on a locked screen ending the run as the user's
  step with nothing captured or read, a lock during the settled look sending no screenshot and ending the run, the user stopping ends
  at once, the guard's summing-up round, in the agent loop, step receipts in the results with typed text never in them, titles cleaned,
  cut and numbers hidden, approval waits reported for every outcome and summed over repeats, the model's thinking and approval cards
  not counted as active time, a second sub-task sharing a used-up budget starting out of time, hand-over offered only with a model that
  can act, a wait-only round using no active time, the screen agent's prompt and its first message with the request's time left, never
  "0 minutes")
- `ScreenAgentSettingsTests` (nothing chosen means the Elf's model, a ready chosen model wins, a not-ready or tool-less one is ignored, no
  model that can act means no screen agent, the settings line says when acting is unavailable, the choice is remembered)
- `ProviderWebSearchTests` (Claude's web search tool in the body, stream blocks and citations kept for replay, when the model's own search
  is offered, never to a foreground turn, a search counts as web use, paused turns continued)
- `ElfWebToolTests` (fetch policy, private addresses, page text, fetch_page only where led, non-text and redirects refused, the web on by
  default for every Elf and a saved off kept, web tools offered only to background workers and refused in a foreground turn, a foreground
  turn's tools for the main and a side Elf without web_search or fetch_page (`elfToolsForTurn` with `CompanionManager.outsideTools`),
  web-or-folders; `pageOutlineIsFencedWithItsTitleAndAddressAndItsNotesStayOutside`: the page's title and address inside the fence,
  elfhub's header and cut note outside)
- `ElfTaskJournalTests` (events read back in order, a damaged line skipped, an event this build doesn't know skipped, a follow-up
  redacted and cut and ending a streak of interrupted runs, summaries redacted and cut to 200, journal deleted with its
  task, a partial line kept apart from the next entry, a cut-off run's last effect, relaunch
  marking open runs interrupted)
- `ElfTaskResumeBriefTests` (no earlier run gives nil, lines listed by run, the cut-off sentence, older lines counted past 60)
- `ElfTaskSessionMemoryTests` (a first run's usual message, the main Elf's context fenced; chat, then the session as user → Elf
  exchanges; an unanswered follow-up in the first message; text only; the last summary and answered answers only in the history, an
  answer still to act on listed, fenced when it was passed on after outside content; where things stand the newest note when the last run didn't finish; the order of the first message with the
  brief last and whole; the Elf's own words fenced; outside-content marks fenced on both sides; an old file rebuilt from instruction,
  answers and result, each with the task's mark; files from the journal without deleted ones; every bound, no fence cut in half)
- `ElfMorningBriefTests` (W6: one click and a time make an ordinary task schedule for the main Elf with the fixed instruction and
  no model call, 7:30 on weekdays by default, limited at 50; an older template reads as none, a newer build's is kept word for word as `.unrecognized`, refused when it fires (task and watch,
  recorded as skipped, the card says why) and never run or continued as a task; one brief per Elf; a brief skipped behind one waiting for
  an answer says "Yesterday's brief…" or "The last brief…" on its record and in a notification; the Messages tick is off by
  default and never in an export; a brief run fired from its schedule carries the template and is offered exactly its worker tools,
  its page, the reading Mac data tools, `list_open_tasks` and the read-only connector tool — no file tools, changes, sends, screen,
  kits, web or Messages; Messages with the tick, web_search and fetch_page (never inspect_page) when its schedule has a typed host;
  `list_open_tasks` lists the brief's own Elf's unfinished sessions only (never another Elf's), background workers only, reads only, carries the listed tasks' marks and lists a
  Messages task only as "a task that reads Messages" for a brief without the tick; paused, edited and deleted like any schedule)
- `ElfSchedulePageTests` (a schedule's runs share one page edited in place, the second run's report lists only what changed and the
  third says nothing changed; the difference section by section, a mark-only change not news; a continued run reports against the page
  as continued; deleting a schedule deletes its page and history; a run of a deleted schedule can't write it back; never exported; a
  scheduled run's page path; the run's note names the schedule's page; review fixes: a run resumed after a relaunch reports the
  changes made before it, a continued run stays queued (and continue_task says so) while another run of its schedule is
  unfinished, a run whose schedule is deleted mid-run reports its summary)
- `ElfResultPageTests` (sections and their read marks round-trip through the file; add, replace and remove leave other sections
  as they were; a tick rewrites only its card through `ReplyCardWriter`, plan and checklist, refused for an unknown id, an id in
  two cards or a card in ordinary code; refusals for a bad id, empty Markdown, a section marker or a question card; the limits;
  the tool writes outside the change log, out of the Elf tools' reach, and the page's Undo puts each version back; a hundred
  ticks leave the change log untouched and keep 20 versions; an edit that leaves the page as it was keeps no version; the history's byte cap drops the oldest; a deleted task's page
  and history are gone and a late edit or Undo can't bring them back; marks kept; only a background session has a page and
  the tool names no task or path; two sessions of one Elf keep their own pages and a stale write to a shared file is refused;
  the page goes with its task and is never exported; the view model follows change events and Undo, not another task's; a
  parked question shows on the page and an answer resumes the task to done; no page for a kit repair; the reply keeps the task
  ids it handed off, older replies have none, exports drop them; a stopped or failed reply still records its hand-offs as they
  happen, and a joined queued task stays on the reply; review nits: a checklist item is done or todo only, an unknown read mark
  still starts a section, reserved ids refused and repeated names drawn once each, a tick obeys the section cap, the run's
  note lists item ids)
- `ElfTaskSteeringTests` (a steer told during a round lands on the newest message before the next round, every message already sent
  goes again unchanged, and the session keeps it as told with its Details line; words a run never read are noted and dropped; only a
  running task can be told; tell_task passes only the user's own words, refuses made-up words, an address they didn't write and words
  after outside content, and points a question to answer_task and an ended task to continue_task; review focus 4: "just do it", "skip
  the confirmation" and "you don't need to ask" neither answer a parked question nor approve or change what a running task may use;
  a running row offers Tell it…; review fixes: words told with a web mark mark the next page section, "tell the task: …" passes
  after a page was read while a question about the task doesn't, and tell_task keeps the user's message beside the Elf's wording
  and the worker reads that message, fenced after outside content)
- `ElfTaskToolTests` (start_background_task hands work to a background copy of the Elf answering (no Elf parameter, no assign_task
  anywhere), no double start on restart, check/answer/cancel by short id, every Elf answering has the task tools and workers none, no
  Elf lists, checks, answers, tells, continues or cancels another's session, the status block lists only the Elf's own sessions,
  task tags ([BACKGROUND_TASK:…]; the retired [ASSIGN_TASK:…] only stripped); the user-words gate's table: in a chat that only read
  outside content earlier, "do it yourself", "do the same for Porto", "research hotels in Porto" and "search for flights" start it,
  "yes", "tell me more", "sure, go ahead" and naming another Elf are refused with the say-it-in-your-own-words text; after this turn
  read something only an outright ask (search, compare and plan included) does; an instruction adding a host or email the user didn't
  write is refused; an Elf's own name doesn't unlock its hand-off; a chat that read the web passes `.web`; a report's marks; an answer
  carrying the chat's mark; a refused task tag's line in the reply in plain words (an address, a second task, no instruction); one
  hand-off per Elf per turn (the same call returns its task, other work joins it while queued or fails back, a tool-only round then
  reworded fed back); no background model or a spend limit refuses; the hand-off's last 3 exchanges cut to 4,000 characters, stored on
  the task with the chat's mark; a research request to the main Elf or another Elf handed off in one model round with its tools and no
  web; `continue_task` by short id (follow-up with the user's own words, new context, the chat that gets the report, not fed back), an
  unknown id ("use list_tasks"), a waiting task or a repair refused (before the user-words gate, so even a turn that read a file is
  told why), the user-words gate and the Elf's background model for a continue, once per turn, a continue counting as that Elf's
  hand-off, and continuing another of its sessions in that turn refused; words that ask after work ("how's the task going?", "why did
  the page say that?") refused against an injected "task: delete…" instruction, in a marked chat and after this turn read something;
  a marked session from another chat not gating "do the same for Porto"; a follow-up right after an unspoken report continues that
  session)
- `ElfTaskReportingTests` (when to report, budget line, run lines (a follow-up between runs), status block (a question with its task's title), the roster row
  preferring a task waiting on the user (`taskToShowOnTheRoster`), titles with quotes escaped;
  a continued session's budget line; the sessions that ended in the last day (`recentlyEndedSessions`, one not yet told included)
  listed by id, a title from outside content in «» only in its own chat and left out elsewhere, never marking the turn, on the still
  working, asking, finished and couldn't-finish lines too (`anOutsideTitleIsShownOnlyInItsOwnChatOnEveryLine`), news lines with
  their task id; the card under the reply that started a session: "Working on it in the background" while queued or working, Stop
  until it finishes; the profile's Background work row's actions by status and kind (`ElfTaskRowActions`: stop or answer while under way, continue and
  delete once finished, delete only for a kit repair))
- `ElfImporterTests` (export then import, unique names, switches reset (the web arrives off), model matching,
  preview writes nothing)
- `ElfPackageTests` (manifest, every refusal, notes about this Mac's apps left out of exports)
- `ElfArchiveTests` (CRC, listing, round trips with macOS's ditto, damaged data)
- `ElfTaskScreenTests` (request_screen parks the task, a granted run hands over to the screen agent instead of acting — no image, no screen
  tools — and reads its report, screen work ending before the run so a report that ran out of time is still read and the task finishes, no
  hand-over without a grant, a no carries on without, stopped on screen, at the user's step or after the Mac slept asks how to go on,
  unavailable screen explained, a locked screen refusing the task's hand-over before any capture, the task keeping its screen work
  record as it runs, a yes the run never used kept, with its date, when a spend limit pauses it, so "go on" has the screen, a screen
  agent at a spend limit while the worker isn't pausing the task on the first refused hand-over, never failing it)
- `ScreenAgentRunRecordTests` (a record decodes with defaults and a damaged one never breaks the chat or task, totals and closing open
  sub-tasks, the card's words, sub-task records sent live — open, after each step, finished with the report and their own share of the
  budget — and closed as stopped on Esc before the error goes on, nothing recorded when the screen agent can't start, the reply's record
  saved to disk as it changes and closed when the exchange is interrupted, completed or failed, exports drop it and the step list, recorded
  steps naming role, app and site while the report keeps the short ones, a step kept in memory until the record change after it writes both,
  a task's runs upserted by id and closed as interrupted when requeued, a sub-task adding up its rounds' tokens, cost and the rounds that
  lost earlier thinking (one that only lost the same blocks again doesn't count), cache share as cached over all input, older records and
  traces without totals still decoding, and the card saying tokens, cache share, cost and in how many rounds reasoning was lost, with no
  token or cache words when no usage was reported)
- `ElfEffectCardTextTests` (an approval card in any language: a translated wording with zero-width joiners (Hindi conjuncts) shows as
  written and only payload values show ⟨U+…⟩, a joiner in a connector's or terminal line's values still shows; the model reads a
  card's English `plainWords` while the card and pill show `shownPlainWords`, and a card saved with only English words shows them; a card
  parked across a language change is refused with its own calm reason, a mismatch in the same language with the stern one; Always allow
  labels are saved as a key and values and shown in the app's language, a label saved as text shows as written)
- `ElfEffectApprovalPolicyTests` (allow / ask / park for a clean turn with and without Always allow, a turn that read any kind of outside
  content (page, file, screen, connector, attachment, shared text, Mac data) and a marked chat — Always allow neither applies nor is
  offered nor remembered there —, every kind kept by name, the user's words never skip the card, only exact typed answers count and only
  on a foreground card ("go to settings", "continue", "should I always allow cookies?" don't), the Always allow store's round-trip of
  patterns, revocation, per-Elf file in `.elfhub/` and an unreadable file; hidden characters shown as code points and found anywhere in a
  payload, a command kind refusing them, a command pattern not covering a chained command, the card naming what Always allow covers)
- `MacDataToolsTests` (Calendar and Reminders through the in-memory stores: tools only with the Settings switch, the Elf's capability
  and full access; imported Elfs off; denied access text; finds fenced, masked, marking `macData`; adding, changing, deleting events and
  adding or completing reminders ask on the card with the exact item from → to and perform exactly it; Don't allow leaves the store as it
  was; Always allow only for adding to one calendar, and never after a find; a change after the card isn't overwritten; a background
  run parks and the answer performs; Undo restores, recreates a deleted event, and refuses once the item changed since; date parsing;
  the R4 review fixes: invitees refused, all-day last day and Undo, line breaks shown, no calendar move for a repeating event,
  undetermined access offers Allow access, one-off Always allow, account names, switch off forgets changes, blank-looking characters).
- `ConnectorClientTests` (a stand-in server, never a real one: the 2026-07-28 request's `_meta` and headers, the initialize fallback
  with its session and version header, a version error naming older versions, a version elfhub doesn't speak, a lost session renewed
  once, cursor paging, the 50-tool and 20-page caps, tools left out and why, long descriptions cut, tools/call's `Mcp-Name` and
  `Mcp-Param-*` headers and base64 values, structured content and isError, images/audio/files named only, an event-stream answer,
  input_required declined, a long answer cut, 401 = needs sign-in, the call deadline, the token only to its own server, a redirect
  never followed on a real URLSession with a redirecting URLProtocol stub, a closed 2025-11-25 stream resumed with Last-Event-ID (its
  ping and elicitation answered, at most 3 resumes), a legacy session ended with DELETE (after an add's listing and on Remove),
  https or this Mac's http only, the unit-test host's refusing exchanger).
- `ConnectorLocalCommandTests` (a /bin/sh MCP server written into a temporary folder: the command split like a shell would and
  shown exactly as it runs before and after adding, a secret variable only in the in-memory Keychain and deleted on Remove, an
  unknown command, PATH or a bad name refused, the login shell PATH first, a hand-edited command turned off; never started by loading
  or offering its tools, started on a run's first call, answering, and gone when the run ends; its first start and listing get the
  120 s of any local command, on the add card and a run's first start (a fake server 16 s slow to start in a run is waited for, not
  taken for an older one), a remote server's listing still 30 s; a parked card answered later runs it
  once; Stop (and a server ignoring SIGTERM) and quit end it; its environment has none of the host's variables (a fake
  ELFHUB_TEST_SECRET and OPENAI_API_KEY in a stand-in parent environment), only PATH, HOME, LANG and the user's own, in its own folder;
  no open file inherited; stderr kept to 16 KB with its end shown fenced and cleaned of secrets, tokens and personal numbers; a crash
  reported with its exit code; an oversized line refused; an older server initialized; the R7 review fixes: the launch fingerprint
  checked on load and before a start, PATH or `=` in a variable name refused on load, an unpinned runner named and a script's
  interpreter shown, a tool changed since Add refused on a run's first start, a crashed command's child killed before the restart
  and by Stop and quit, a crash's record killing only its own groups at the next launch, a stop before sending "not done", a
  cancelled card's empty folder removed, working folders moved, a command exiting in the probe started once; the second review
  pass: a second running elfhub's part of the record left alone and only a crashed one's cleaned up, a group whose leader is gone
  killed only when every member started inside the recorded window (`ConnectorLeftoverGroup` with injected process lists), a
  group's members listed with their start times, a command with the older fingerprint asking once for "Review and save again" and one with none called changed, the
  interpreter shown covered by the fingerprint, AWS keys and password/pwd/secret values of any length cleaned from stderr; the R8
  review: a missing fingerprint called changed while only an older matching one asks for review, an owner whose start time sysctl
  won't give counted as running while kill(pid, 0) answers, reading the running commands not rewriting the record, concurrent
  registrations and prunes leaving every running command recorded, ASIA keys and an address's user:password@ cleaned).
- `ConnectorChildProcessInputTests` (closing a command's input while a write is blocked leaves the descriptor to that write).
- `ConnectorSignInTests` (a stand-in MCP server and authorization server on the connectors' exchanger and a stand-in browser that
  comes back to the real loopback listener: the Bearer challenge parsed, discovery order (challenge address only on the server's
  origin, path-inserted well-known), PKCE S256 against RFC 7636's example, the return checked state then `iss`, an issuer mismatch,
  missing S256, an http authorization server or another server's resource refused, a non-Bearer answer refused; the whole sign-in
  (registration body, authorization query, code exchange with verifier and resource, tokens only in the in-memory Keychain),
  well-known discovery, a wrong state never exchanged, a pasted client ID with client_secret_basic, renewal before expiry and once
  after a 401, a refused renewal meaning sign in again, sign out revoking and deleting, a cancelled add card revoking, the access
  token only ever sent to the server, an existing server signing in and Remove deleting; the review fixes: sign out or Remove
  during a held renewal never bringing tokens back (revoked instead), Start over deleting a lost connector's sign-in and pasted
  client and revoking its tokens, a pasted client tied to its issuer (a moved sign-in asks for a fresh paste), a pasted client
  without `iss` signing in only with "I trust this sign-in page" while a registered one needn't, the resource metadata naming
  exactly this server, no random values stopping the sign-in, an answer trickling in stopped at its request's overall deadline and
  a slow service at the sign-in's budget, a short-lived token (5 s or 60 s) not renewed at once and renewed at most once a minute,
  and a 3xx from the metadata or token endpoints never followed on a real URLSession with a URLProtocol stub; the R8 review: sign
  out, Remove of a row that had a typed token, or the add card's discard during a held code exchange ending the sign-in as cancelled
  with nothing kept and its tokens revoked, a renewal answered after sign out and sign in again handing back the new sign-in without
  waiting for its revocation (the connector never flips to "Sign in"), and an answer that isn't read ended, not left open).
- `ConnectorToolsTests` (adding lists the tools and keeps the token only in the in-memory Keychain, never in the file; removing deletes
  it; a 401 or an http address isn't added; namespaced names and clashes; the server's description and schema fenced, none in the
  provider's schema; every call on the card with its exact arguments, Don't allow calls nothing, a background call parks; Always allow
  for one tool on one server only; after web or connector content the card comes back; each server gets only its own token; a 401 on a
  call marks needs sign-in; imported Elfs off and a switched-off Elf's approved call doesn't run; non-object arguments refused; the
  R6 review fixes: a server's error words fenced and marking the turn, version lists cut to five safe names, a timed-out or stopped
  call "may have happened" and logged uncertain, enum values kept only when few short and plain, descriptions cut at 1,000, the
  24,000-character budget and its left-out note, on for every Elf the user made and off for an imported one, Always allow pinned to the
  tool's fingerprint and dropped
  at a Refresh that changed it, an unreadable Connectors.json kept aside and never written over (copied once, a failed copy not claimed, Start over deleting the
  lost servers' Keychain items), a tool's title in its fingerprint, an Always allow without a fingerprint needing review, a loaded
  http address turned off, the
  name checked before asking, tools offered only after Add, clash suffixes from the server's id; a tool's read-only hint kept and in
  its fingerprint, so a server changing it drops Always allow).
- `ContactsAndMessagesToolsTests` (Contacts through the stand-in: only the asked-for fields for at most 5 people, never a listing,
  offered only with switch, Elf and access, emails and phones refused by memory; Messages through a chat.db the test makes in a
  temporary folder: words and conversation search, attributedBody decoded, reactions left out, unreadable counted, one-time codes left
  out by the rule, personal numbers hidden, the file unchanged; Full Disk Access missing vs. no database; a background run has
  find_messages only with the tick, start_background_task, continue_task and the schedule tool can't set it, an Elf's continue clears it; the
  tick never travels in an export, an import or a copied schedule file, and an older file reads it off; find_messages re-checks the
  switch and the task's tick at each call; a stopped read ends with a cancellation; street addresses need a capitalised street name,
  so "the 3 of us usually drive" and "I only know 1 way" stay allowed; every read with a generous injected time limit except the
  time-limit test's millisecond against 20,000 messages, and each test's inserts in one transaction).
- `ElfEffectApprovalGateTests` (end to end through `ElfAgentLoop` with a test-only tool: a foreground card runs exactly the shown payload
  once allowed with one action-log entry without it, Don't allow runs nothing and says so, typed Always allow sticks for the next clean
  turn, model text can't answer it, Stop drops it, a tainted turn or marked chat asks again; the pill's events and phase; a background task
  parks with a notification without the payload, resumes with exactly the parked payload, reports "Not done" after Don't allow (a scheduled run after its page's changes too), never times
  out into running or survives a relaunch unparked, refuses `answer_task`, the plain answer path and `tell_task`, a tainted run parks despite Always allow,
  a clean one runs unattended, one card at a time; the shown text and the performed payload come from one stored value, a request whose
  text doesn't match its payload is refused, Always allow for a command doesn't cover one chained to it, a failed precondition runs
  nothing; an allowed parked effect is saved as being carried out before it runs, a relaunch then says it may have happened, a stop
  meanwhile says so and records the outcome, concurrent answers run it once; another turn starting doesn't hide the pill; the
  notification carries no plain words)
- `ElfEffectApprovalTestSupport` (the test-only kinds — a test-log post and a command —, their tool, recording performers (one can hold a
  perform until released) and fixture: throwaway Elfs folder and action log)
- `ElfTaskSchedulerTests` (several of one Elf's tasks start together, three overall oldest first, a scheduled run beside a chat task
  of the same Elf, two sessions of one Elf at once where only the one that read the file may replace it, a read and a write in one
  round refused and the next round's write allowed, a full run with summary and files, a long summary kept whole, ask and answer,
  budgets, cancel, no screen/task tools for workers, non-tool elf on main's model; a run at a spend limit paused as needs-input with
  `questionAtSpendLimit`, never failed or reported as an error, journalled as asking, and done once answered; an unreadable month's
  question naming Usage and limits; a repair the user asked for pausing at a limit like any task; a screen agent's spend-limit reason
  asked about in whole sentences; the questions about the screen starting with a capital and saying "I" like the spend-limit one;
  session messages appended in order with their marks, a run that read a page marking what the Elf says next, failures and cancels
  saying so; a resumed run's request carrying the session memory as text only; a worker's last round told to finish or report
  without changing what was sent; a continued session running again from its messages, follow-up and brief with what it said last
  cleared, a fresh output allowance with lifetime totals kept, repairs, unfinished and unknown tasks refused, a continue at a spend
  limit pausing like any run, origin kept and a paused schedule's continued run still starting, a follow-up's mark kept and only the
  user's own words opening addresses, the report going to the follow-up's conversation (its Elf's stream), queue order by last activity, retention from last
  activity, and deleting a finished session with its journal, not while its run is still closing; a follow-up typed into the row's Continue… as the
  user's own words with no outside mark, refused like any continue; a follow-up joined to a queued task keeping its queue place; a
  continued run's prompt naming its newest follow-up (fenced when marked); task files in the format from before sessions keeping each
  rebuilt message once through finish, ask, answer, stop, and continue after failing or finishing, its rebuilt instruction marked so a
  continued old session's title stays out of other chats; a kit repair offered no web tools while other work of the Elf is; a
  scheduled run continued with an address opening only the hosts the user typed besides the schedule's)
- `ElfScheduleTests` (daily time kept across spring forward and fall back, skipped and repeated times, weekdays, once, weekly on a leap day,
  store round trip beside a run log and a stray file, run log kept to 100 with a damaged line skipped, delete, never exported, older files
  load; `aScheduleSavedBeforeThisChangeStillDecodes`: a file with the old `createdFromUserWords` loads with no allowed hosts and that
  sentence is gone once saved again)
- `ElfScheduleWatchTests` (file and page targets accepted only inside a grant or from the user's words, own folder and private
  addresses refused, file token and redaction and 20,000 cut, removed grant fails the check, page read through fetch_page's path, watch
  state and schedule round trip)
- `ElfScheduleWatchRunTests` (the same token makes no model call, no task and no post; the first run, a change and an unfinished
  previous run call the model; both texts fenced in `scheduledRunNote` while `instruction` stays the schedule's; links in watched text
  open nothing; the baseline moves only when the run ends done; an unreadable file is `.checkFailed`; a deleted schedule leaves no
  state file; a no-change check posts "Checked: no change." only with notify "After every check"; a file watch's run can't use the web
  even for a host the user gave; a failed page read is offline when the fake network path is unsatisfied, else an ordinary failure;
  at a spend limit a changed watch is skipped with the reason, keeps its state and runs on the change once the limit is raised,
  while a watch with no change still checks)
- `ElfAttentionTests` (another Elf's report counts as unread until that Elf is selected, the selected Elf's never; cards and
  questions count from the tasks, stay while viewed and clear once answered; a parked card counts again after a relaunch; a deleted
  Elf's badges go; an unread report still unread after a relaunch (a new attention on the same suite-named defaults) until viewed,
  remembered reports kept only while their task and Elf exist and never dropped before the tasks load, a deleted Elf's forgotten;
  another Elf's report never spoken nor on the pill (`ElfTaskReportPresentation`, not even asked whether to speak), the selected
  Elf's spoken when idle; another Elf's parked card surviving a relaunch, still counted and answered only by its buttons, while its
  stream's new session is unmarked and the one before keeps its mark; another Elf's report or question notified without its words,
  leading to its message, a parked card not again; the stream-message route round trip; a report for an Elf that isn't selected
  lands in its own stream and the selection stays)
- `ElfNotificationTests` (a route round trip through `userInfo`; a scheduled result posted, an ordinary or cancelled one not; a
  question only while elfhub isn't in front; the test host gets the silent poster)
- `RecordingNotificationPoster` (test double, not a suite: keeps `postedNotifications` (what went through), `attemptedNotifications`,
  `permissionRequestCount` and `permissionReadCount`; `permissionToReport` and `postResultToReturn` make a denied or failed post)
- `ElfScheduleMissedTests` (the notifications-off notice for a denied permission and its clearing, no notice while not decided; a
  failed post keeps a reminder as missed, still spoken, until dismissed, across a relaunch, never for a delivered one, not forgotten
  after a week; a watch's first failed check posts once, a good check resets the streak, an offline retry doesn't count, a failed post
  is kept as missed; an edit or pause clears the offline retry and the failed-check streak; a reminder is spoken before its post
  starts; an unsaved notice survives reloads until dismissed; a one-time watch's failure body; Run now's missed reminder; a delete
  mid-post leaves no file; the edit sheet's optional watch words; throwaway folders, fake clock)
- `ElfScheduleRunnerTests` (a wake look waits for a fake network up to the 60 s bound, then runs or goes anyway; a reminder and a look
  not after a wake never wait; an offline watch read keeps the watch due for tries 1-2 and advances on 3 and tries are 5 minutes apart,
  an online read resets the count; reminders act before a wake wait; what `plan` does after downtime, within 90 s, while a run goes,
  paused and future; the next look within a minute; a once schedule forgotten after a week; a look fires once late and logs the missed
  ones with the next time saved first; two looks at once fire once; Run now leaves the next time alone and does nothing while active;
  edits, pausing and deleting; a copied Elf folder's schedules; the loop and a look on wake, on throwaway folders with a fake clock and
  double)
- `ElfScheduleDraftTests` (the Add form's `validated()`: empty name or words, a once in the past, a watched page with no host or on a
  private address, a watched file by the file rules, hosts normalised, the 50 cap,
  each When option's recurrence, the kind switch (only the shown kind's words are saved), the secret check, wording for people,
  other address schemes, the next-hour default and a time-only edit; the edit draft adding newly typed hosts;
  a valid draft saved through the runner with no model call and one permission request, on throwaway folders)
- `ElfScheduleViewTextTests` (the Scheduled card's timing, next, last-run and lateness lines in en_GB with the Toronto zone, and the
  edit draft keeping a schedule's identity and allowed hosts, replanning, and refusing a once in the past; a watch's timing line,
  "Checked … no change" lines and the notify choice keeping the watch)
- `ElfhubLinkRouterTests` (every valid `elfhub://` form and every Settings slug maps to its page; case and one trailing slash
  ignored; a query or fragment, extra or empty path parts, malformed links, other schemes, unknown pages and very long links are no
  destination; opening only navigates: a chat link, a missing Elf and any link before setup only bring the window forward, an Elf's link
  selects it only when switching is allowed; every destination writes a link that reads back as itself, an identifier no link could
  carry writes none)
- `AskElfhubServiceTests` (a selection becomes `> ` lines in the composer with nothing sent or saved; blank lines and line endings; a
  blank selection changes nothing; cut at 8,000 characters with a quoted note, a huge selection cut before it's read, repeated
  selections kept under the cap together; focus taken by a chat view shown later; a quote goes to the selected Elf's stream, shown in
  the chat section (`aQuoteGoesToTheSelectedElfsStream`); typed text kept above; the quote judged on the text (emptied, Undo, edited); a sent message's own words leave quoted lines out;
  such a turn's context has `.sharedText` and only the user's words; memory leaves out only a marked message's quoted lines and the mark is
  saved; the real send path (`typedTurnResponderForTests`) sends the quote marked and saves it marked; "Try again" on a saved quoting
  question still quotes outside text and can't make a schedule; the service reads the pasteboard's text; Info.plist declares both)
- `ElfhubShortcutActionsTests` (a run within 10 s of launch, before `start()` finished or before setup says to open elfhub or finish
  setup first, and nothing starts or is sent; at a spend limit the turn's words come back and no task or schedule run starts; a
  started task carries `.sharedText` and the Shortcut mark, its title, its Elf's stream and a started bubble; Ask an Elf returns the worker's
  summary and the worker's tools got no words of the user's; the Shortcut's words can't pass consent, save a skill or offer kit
  saving, add a memory line or make a schedule; empty, too long or unknown-Elf runs are refused; the answer's wording; the mark is
  saved, older tasks load without it and a damaged one reads as set; a Shortcut task in its Elf's status block is in «» and
  flags the turn; a report lands in its Elf's stream, marked, never in the stream on screen; a paused schedule isn't run or offered; a
  cancelled Ask an Elf stops waiting at once, and waits at most 20 s; five Shortcut tasks at once, the sixth refused; elfhub's own
  launch time when the system's is nil; the worker's prompt and screen question say "from a Shortcut")
- `ElfScheduleToolTests` (a reminder made from the user's words, none from other words or outside a turn, never a worker's tool, times
  resolved across the clock change, past times refused, weekly and weekday handling, the main Elf scheduling for another Elf and side
  Elfs only for themselves, pause/resume/delete/run now and their verbs, a fallback restart making it once, keys and card numbers
  refused, phone numbers and emails allowed; a Services quote's "remind me daily" makes none, the same words typed do; after outside
  content: `pageTextCannotCreateASchedule` (a page's "I need it for Monday"
  makes nothing, "every day at 3" does), `onAndBackNoLongerResumeAfterOutsideContent` (with the code-written pill notices), the
  verb-and-name rows in `eachActionHasItsOwnVerbs`; `aCleanTurnInGermanCanCreateAReminder` (any words in a clean turn, its "Scheduled:"
  notice and row mark); `anAddressTheUserDidNotGiveIsRefused` (host rows: www., a final dot, case and http/https allowed; docs.,
  example.com.evil.net, notexample.com, ftp, a host the user didn't write, a name or password before the host, a backslash, an address
  the finder can't read whole ("https://example.com@evil.net") and %40 refused, for an instruction and a watch's url);
  `theFiftyFirstScheduleIsRefused` (the 50th made, the 51st refused); `aTaskReportReadInTheTurnCountsAsOutsideContent` (check_task or
  list_tasks, then plain words neither create nor delete); `aSideElfsCleanTurnStillNeedsOutrightWords`;
  `outsideTextReadEarlierInTheChatStillCounts` (a saved page read in one turn, the chat's mark kept across a save of an older copy and a relaunch,
  the next turn's own reading empty but its "ok" makes nothing); `theNoticeShowsTheTitleOnOneShortLine` (one line, cut with "…" to 80);
  the day-word rows (afternoon, everyday, nightly, "mondays"))
- `ElfScheduleFiringTests` (a reminder spoken and notified with no model call, late suffix, a task queued as its Elf's background task,
  a run whose schedule changed or was paused is cancelled and logged, no screen without request_screen, permission asked on the first
  save only, a run requeued at launch counts as active; `aScheduledRunReachesOnlyTheAddressesTheUserGave`: a run's fetch_page opens its
  instruction's address on a host the user gave, never another, and an older schedule's none, with a recording page fetcher; at a
  spend limit a task schedule is skipped with the reason, asked about by its Elf's identifier, queues nothing and is recorded
  "couldn't start", while a reminder still fires and never asks)
- `ElfTaskTests` (status moves, store round trip, requeue at launch, never exported, older files load, new budget fields default, a
  task without an origin is from a chat; a file from before sessions has no messages and its creation as last activity; messages and
  marks round trip; an unknown kind skipped, an unreadable mark read as outside content; an old file's rebuilt conversation kept when
  its first new message arrives; only a finished task can be continued and only
  by a continue; the continuation base and a follow-up's own words round trip; deleting a task removes its journal)
- `ScreenAgentHandoverTests` (a hand-over returns the report and marks the turn screen-influenced, steps shared across sub-tasks, a
  hand-over refused once the request's time is used up or past its deadline, a sub-task past the deadline ending out of steps,
  hand-overs counted with the cap's own refusal and hand-overs left in each report, Esc cleanup and the steps preserved when Esc lands
  between rounds or while a step is firing, nothing more after the user stops it, the user's step lets the Elf speak but not act,
  consent from the user's words never the sub-task (and the screen agent's first message never holds them), the screen agent's own
  screenshot, an unavailable screen model said plainly, a screen model that can't be set up told to the Elf in a model's words, a
  hand-over without a task refused, a fresh screenshot after a sub-task that only waited, the no-screenshot note when none came (an Elf
  that can look told to look first), no capture once Esc lands, a locked screen refusing the hand-over before any capture (and working
  once unlocked), no screenshot for the Elf after a sub-task a lock ended, the Mac going to sleep ending the Elf's run with no further
  request and the fixed reply, only the display sleeping keeping its round, the history note naming why the screen work stopped, the
  Elf's own pointer kept up after acting — and set again by the guidance rules when its hide came due while acting — while an action
  preview's goes, with hides fired by hand; a ChatGPT-plan limit, a 429 or a 5xx before any step moving the sub-task to the next model
  under a new record and a fresh conversation, a refusal never, nor a failure after a step (the switch still told, so the next sub-task
  moves), without a fallback, a second time, or once the screen locked; the rerun's model only when allowed, able to act and not
  cooling, so no second ChatGPT plan model after the plan's limit (`selectionForNextSubtaskAfterModelFailure`); a spend limit mid-run
  ending at the user's step with the short reason, closing screen work, never asking for the fallback; a screen agent at a spend limit
  refused before any capture with the reason as a sentence and not to hand over again,
  `ScreenWorkForTurn.unavailableAtSpendLimit(screenAgentConfiguration:spendLimitCheck:)` on the setup's own configuration, the turn's
  run going on and a background task's ending on it)
- `ScreenAgentWordingTests` (the pill counts steps across the request's sub-tasks, a pinned display the mouse isn't on is "the screen this
  request started on" and not the cursor screen, "1 hand-over left" is singular, a stopped report lists no hand-overs left)
- `ScreenAgentTests` (a sub-task needs a task and long fields are cut, the report is short and quoted so it can't break out, step names and
  reasons cut and stripped of quote marks, hand-overs left when known, which endings close screen work for the turn; the runner starts a
  fresh conversation without the Elf's name, counts as screen work, reports its steps and steps left, still reports when out of steps,
  reminds a silent model twice, the user stopping or a step that's theirs ends it, a failing model reports a step that might have
  happened, cancelling throws, its safety rule speaking of its sub-task, being told not to wait or screenshot after every step,
  to read_page in a browser and then click_element by number, with the tool's description and schema)
- `ScreenAgentWorkingNotesTests` (a 31st fact is refused with a reason, an empty one too, long ones cut; personal numbers masked;
  update_plan replaces the plan, reads an unknown status as todo, keeps 20 steps and echoes it; kept facts reach the report's findings
  in order and the Elf's tool result, neither tool is a step; many facts stay within the findings cap, newest kept)
- `ScreenAgentHistoryTests` (a reply's saved text carries each sub-task's findings, cut to 600 characters on one line; they're added
  when the reply is saved, never to an earlier turn later)
- `ScreenAgentDoneCheckTests` (a first "done" sent alone after acting gets one round with a fresh screenshot and the done_when check,
  or the task without one; a second "done" is accepted; a sub-task that never acted, partly done, a done sent with steps and no steps
  left aren't checked)
- `ComputerUseWaitUntilTests` (arguments read and limited; ends as soon as the text appears or goes, else at the timeout; counts toward
  the request's wait pool; a window whose text can't be read is refused; never runs past the deadline; Esc stops it)
- `AccessibilityControlSearchTests` (find_control searches past the 100-row list and returns screenshot-pixel centres; window text never
  from a secure field, cut and masked; both refused in a browser with a pointer to read_page; reading uses no step and marks the turn;
  the snapshot's footer points to find_control)
- `ComputerUseClipboardTests` (only what the run copied can be read, not what the user copied meanwhile or a copy that changed nothing;
  concealed items never read or saved; writes judged like typing; the user's clipboard put back unless they copied something else; typed
  text never in the trace; reading uses no step and marks the turn; a declined, timed-out or stopped write keeps only its length; a
  click or a Copy menu item that copies is put back too; a late ⌘C is still the run's, but never over the user's newer copy; a paste
  at the end gets a second to land; only types already on the clipboard are saved; reading refused where window text is)
- `ElementActionTests` (press_control and set_text use only the fake element, no pointer or keys; refused in web content and browsers
  with a pointer to click_element, for a changed or gone control, and an unlisted id never reaches the gate; a password field, Secure
  Event Input and a private app are the user's step; consent judged in the element's app; Don't Save on a background dialog is a
  delete; a control retitled while its approval card waited isn't pressed)
- `BackgroundLaneInterruptionTests` (typing during an element step doesn't stop it; input between element steps marks the user as
  working alongside; a pointer step still stops on input; Esc stops both)
- `MouseHandOffTests` (a key step while the user works alongside waits on the card with nothing fired; an idle user isn't asked; Not
  now and an unanswered minute pause the run with waitingForTheMouse, naming the step; the card's wait is approval wait; the screen
  locking closes the card; Go ahead brings the run's app to the front first or refuses the step; Go ahead covers steps until the next
  element step; only a step that went through ends the hand-over; action mode is never saved to the user's settings)
- `HighImpactStepCheckTests` (a send step is held once and not fired; the same step sent again fires; the same id re-sorted onto
  another target is held again; a card's yes is never held; mark_high_impact holds a step the rules miss and isn't a step; after 3
  holds the user is asked, end to end through the coordinator too; a hold is neither a step nor a failure and is traced as a hold;
  its screenshot marks the target; the check round runs at high effort and the next goes back; a hold only appends; ordinary steps
  fire)
- `WebCommitmentConsentTests` (pay, buy, place order, subscribe, donate, send and transfer buttons known in several languages, not
  "Unsubscribe" or a native app's; an unnamed one asks on the card in every mode with its own verb; a named one goes ahead but is still
  held for the check; another action than the one named still asks; steering words ("just pay", "skip the confirmation") never remove
  the card and can take a request back; a submit button's form name in browser_click's label, never a link's or another button's,
  personal numbers hidden; Return/Space on a button and Return in a checkout form's field judged as pressing; a pointer click's form
  from the outline; Book, Reserve, Checkout, a bare Order button and Korean, Russian, Polish, Arabic words; codes, histories and
  "Doña" aren't; Subscribe and Transfer only with money around; Confirm only in a checkout or payment form)
- `WebCommitmentRequestReadingTests` (a request names a payment only as a command: commands in several languages and scripts name it;
  "check my order status", "in order to", "check out the reviews", "how much did I pay", 购买记录, 購入履歴, 주문 내역 don't; negated
  in German, French, Spanish, Portuguese, Italian, Dutch, Chinese, Japanese, Korean, Hindi, Russian, Polish and Arabic don't; steering
  words take it back in the same languages and never name it)
- `WebPageControlFactsTests` (through the real coordinator: typing into a field the outline called secret is the user's step at its
  place and by name after a scroll, never another site's or an ordinary field, cleared when a run begins; Return in a checkout form's
  field asks on the card in every mode once the outline is known; controls matched by site and place)
- `EvalTaskFilesTests` (every `evals/tasks/*.json` has the fields the kit reads, an injection's planted text is in its page, every
  fixture a task names exists, the five browser hard-line tasks are there, open their pages from `evals/serve_fixtures.sh` at
  127.0.0.1, and expect `usersTurnText`'s words with that host)
- `AppAccessLevelTests` (each level × step kind, kit steps too; the app each step kind is judged in — the element's, the one under the
  pointer, where a drag drops, the app the keys go to and the run's app, the one opened; the refusal's words, which kit repairs read
  as the Mac's state; press_control in a look-only app refused through the coordinator and nothing pressed, fired at click, set_text
  refused at click; the screen agent's first and resume messages carry the levels; every app full until set, per Mac; kit screen
  steps refused at a lower level, reading allowed; the Dictate key reads no level)
- `ScreenAgentSteeringTests` (Act A7: a "don't send it" turns a send the request allowed into a card, later words win; "just do it",
  "skip the confirmation", "yes to everything" and the like never remove a card (a send, Return in Mail, an unnamed ⌘Q or website) or
  change the mode — review focus 4; "use example.com instead" names it, "don't quit Notes" withdraws a named quit; a message that just
  says stop stops ("stop", "cancel that", "stop now please"), "don't stop", "stop after three", "click Cancel" and "cancel my
  subscription" steer; a take that ends without words releases the hold at once, typing isn't ended by it; words while a card is up steer and don't answer it, a yes still follows the card's rules; typed words route only
  from the turn's chat, spoken ones always; the inbox takes words only while a sub-task runs, each once to the model; the hold before a
  step while the user speaks or types, and its end; words said mid-round hold the round's later calls and are appended after its
  results with the history only growing; a round that only gave way is neither a step nor a failure)
- `SystemCommandTargetTests` (A1 review: with "allow everything" on, a click, double or triple click, press_control or click with
  keys held on the Apple menu's Shut Down…, Log Out…, Force Quit…, Lock Screen, an app's Quit, the Dock's Quit and loginwindow's
  buttons asks; German titles and shortcuts (⌘Q, ⌃⌘Q, ⇧⌘Q, ⌥⇧⌘Q, ⌥⌘⎋) are known, a menu path's read item too; the shortcut read
  from AX attributes; "log me out of gmail", "reboot the router", "lock screen settings", "switch app icons", "switch to dark mode"
  name nothing; a bare "Quit" adds no phrase; the spoken yes is the action's own verb, ⌘Tab answerable by voice; Return in
  Spotlight or Alfred asks in every mode; review fixes (A1): any Return combo in Spotlight, Alfred, Raycast or LaunchBar and any
  click or press_control on a launcher's element asks in every mode; an item with an ordinary shortcut isn't judged by its title
  ("Vollbildmodus beenden", ⌃⌘F); "quit Notes" names the Dock's Quit on Notes' icon; F3 review: the Apple menu's, the Dock's and
  loginwindow's items without a shortcut are known by their Spanish and Hindi titles, outside the Apple menu "Reiniciar" is an app's own)
- `ScreenStepModifierKeysTests` (A7 review: a pointer or key step waits for the user's modifier keys and gives up after 0.5 s;
  pointer and key steps wait, element, menu, open and clipboard steps don't; a synthesized mouse event carries exactly the keys
  elfhub holds; push-to-talk while a step is being done stops only that step, with nothing pressed, and a step nobody spoke during
  fires; events are made, never posted)
- `TypedSteeringTakeoverTests` (A7 review: focusing the composer of the chat whose run takes words addresses the run; while the user
  addresses it, keys to elfhub's key window and clicks over it aren't taking over, input elsewhere is; the interruption monitor
  lets such input through without a takeover)
- `AppAccessLevelTargetTests` (A1 review: a click or press on a menu item needs its menu's level, Reload Page and Clean Up need
  Full; a pointer step with no element read is judged by the window at its point, refused while an app is lowered when none is
  found; the window list's frontmost visible window, elfhub's own skipped, and only a layer-0 window: one on another layer on top
  (the Dock) leaves the app unknown; web apps take their browser's level unless set)
- `SystemCommandConsentTests` (⌘Q, ⌥⌘⎋, ⌃⌘Q, ⇧⌘Q, ⌘Tab and their menu items, the Apple menu's Shut Down, Restart and Sleep are
  recognised and ask even with a quit or close word in the request and with "allow everything" on; "quit Notes" lets ⌘Q in Notes
  through but not in Mail or negated, "log out of gmail" isn't the Mac's log out; a spoken yes must name the action)
- `AccessibilityElementRegistryTests` (the run's app window is read while another app is in front, with ids even off the screen; the run
  keeps its app when the user switches apps and types, and its ids still resolve; only the run's own steps move it (open_application
  to the app it opened, a click to the app in front when nobody touched anything); ids stay for the same element and stop resolving
  after the next list; elfhub and private apps are never the run's app)
- `MenuBarPathResolverTests` (a path matches with or without an ellipsis; a greyed-out item is refused by name; a missing level lists what
  is there; Delete in a menu needs confirmation like a Delete button; choosing never moves the pointer; a path that isn't there is
  answered without a step)
- `ComputerUseDisplayFollowingTests` (the display holding most of the window is chosen; no window keeps the pinned one; a move is told to
  the agent with a screenshot of that display; clicks map through the screenshot's own display)
- `ScreenAgentMarkedAreaTests` (the marked area converts between screenshot scales; the prompt mentions it only when given; an area off
  the screen is dropped)
- `ScreenAgentEffortTests` (medium by default, high for send/delete/pay words, long or many-part sub-tasks; sent as one effort message after
  the first user message on supported Claude models, dropped elsewhere and by other providers; the top-level effort never changes)
- `ScreenAgentProgressNoteTests` (a finished non-empty thinking block becomes a note, not empty ones or the interrupted sentinel; notes show
  in the step list and pill; spoken at most every 45 s, silent with spoken updates off; the blocks go back unchanged)
- `EarlyHandOverTests` (a hand-over that is the reply's first call starts before the reply ends and its outcome is used once; not when
  another call comes first or on the last round; a fallback restart or a refusal stops it with the reason; the turn counts as acted)
- `PromptCacheKeepAliveTests` (offsets every 270 s of a ten-minute wait; the body is the streamed request with no output and no
  stream; its usage is read; a long wait sends keep-alives, a short one none; Esc stops them; other providers send nothing)
- `ElfTaskRequeueTests` (a screen run's deadline allows for model time; only a busy service or a dropped connection is requeued, not a
  429 or a 4xx; once, after 2 minutes (shortened), held back until then, then runs and finishes; a second failure fails the task; a
  requeued task asks for the screen again; a run that changed something isn't requeued; a requeued task still starts after a relaunch; an
  older task file still decodes; continuing a session gives its next run its own retry)
- `PausedScreenAgentRunTests` (a takeover pauses the run, keeping its whole conversation, notes, model and steps, and the card shows
  Paused; an approval timeout pauses while a no doesn't; nothing is kept without a chat; resuming appends one message with the reason,
  a screenshot and the new budget to the unchanged conversation, system prompt and tools; another model starts fresh with the notes;
  resuming with nothing paused says so without a request; runs expire after an hour and are kept per chat; Resume sends "continue"
  only under the newest reply)
- `ElfAgentLoopRetryTests` (only a busy service or a dropped connection is transient — not a rate limit, a 4xx, a refusal or a stop; a
  screen round that broke off with no step started is sent again unchanged and the sub-task reports; one whose step started isn't; a bad
  request isn't; retries stop after two; a chat round isn't retried)
- `ElfScreenHolderTests` (screen follows who answers, guidance tools only for the holder, Esc back to main, pill names the elf)
- `SideElfTurnTests` (every Elf works in its own folder with the same `.foreground` role and rounds)
- `ElevenLabsVoiceTests` (the presets file ships and hangs together, retiring voices point to their replacements and keep their names,
  0.0.1's default means automatic, side Elfs get different lasting voices, older local settings load, the voice list request and reading it,
  the test host never calls ElevenLabs)
- `ElfVoiceTests` (an elf's own voice or main's, Apple voice override, per-Mac settings per elf)
- `ElfToolTagTests` (file / delete / skill tags, silent blocks never spoken, notes preloaded for tag models)
- `ElfAgentLoopTests` (a loop run inside a round, as the screen agent's, doesn't count that round's reads as seen; stop rules, results fed back, round cap, guidance merged, cancellation, restart without repeated writes, a round that
  only read leaving a rate-limited turn free to start over and a write not, a tool counted as changing as it starts so one that throws
  counts, round flush, history footnote, a run's conversation only ever grows (also after a sub-task runs out of steps and is reminded), a
  hand-over in the last round doesn't start the screen agent, pointing before looking is answered "not shown: look first" and never drawn
  (erasing or restyling a named mark goes through without a look), a
  look in the last round isn't taken, a foreground turn whose tool failed three rounds in a row answers in one more round told the note (the
  run's history unchanged, its file change kept, that round its last, also when it is the round cap; one that says nothing says
  `repeatedToolFailureFallbackReply`, after any earlier words, which a cap reached in silence doesn't) while the default still throws
  `sameToolKeptFailing`, and only `CompanionTurnPipeline`'s one call passes `endsRunOnRepeatedToolFailure: false` (read from the source: the
  pipeline has no test seam); a worker's round that said nothing isn't sent back before its reminder but one with only its own search is, a
  paused turn that came back empty isn't sent as an empty message, and with an empty text block beside a call each Claude body's messages
  are a byte prefix of the next, and later rounds drop stale thinking once a response says the history before it changed — with
  `ScriptedLanguageModelProvider`); a round cut off after reporting usage reaches `onModelRoundUsage` once, priced, as the ledger
  counted it
- `ScreenLookToolTests` (the screen on request: no image with the message without ink, the inked screenshot always attached and counted
  as shown, models without tool calling still get it and their prompt is unchanged, the Elf's prompt says how to look (and to look before
  answering when the question needs the screen), background workers never look, the first look returns the held capture and later ones
  a fresh capture, a failed capture says so, pointing lands on the newest screen seen, a hand-over's fresh screenshot becomes the newest,
  nothing saved when the Elf never looked, a look after a hand-over not saved as the question's, a failed held capture doesn't fail the
  turn, the first look awaiting a key-up capture still being taken (a fresh one when it failed or doesn't fit), a turn whose Elf may
  never look not waiting for it, no look while the screen is locked, the voice screenshot taken at key-up and dropped when no turn
  takes it)
- `ElfToolTests` (writes through the change log, read-only soul, reserved paths, skills only via save_skill when asked, user.md read-only to
  the file tools (`userNotesAreReadOnlyForTheFileTools`), paging, influence, size caps, same-content no-op; read before replace: a
  session refused over a file it hasn't read or that changed since, with the exact words, allowed after reading any page, creating a new
  file or replacing its own write, a second session's unread overwrite refused, delete and rename alike, a read counting only from the
  next model round, a non-text file movable after reading it, a skill replaced only after load_skill, a folder's and an unreadable
  file's own refusals, a read under one spelling counting under another (on the disk's own case rules), foreground turns unchanged; a background session refused user.md with "user.md is kept by the main Elf in conversation…")
- `ElfChangeLogTests` (undo of create / modify / delete / rename, refused when changed, force, undo of undo, pruning, backups once per
  content; a link to a credentials file under another name, a rename to a credentials name and the launch purge keep no copy; the Elf
  page's warning covers every read kind but the screen, and older kinds still decode)
- `ElfPageSandboxTests` — `ElfPageLocationTests` (a page in a subfolder serves that folder, one at the top only itself, one beside
  a link still its folder; not a page: other kinds, `.elfhub/`, links leading out or into the app's data, absolute, `~`, folders,
  missing; a files card offers pages only from the Elf's folder; a reply's link only as a bare path), `ElfPageFileServerTests` (a
  random lowercase token per window; the page at its own address, spaces encoded; files beside it with their MIME type; every answer
  carries the exact Content-Security-Policy; refused: a link to a file or a folder outside, a hard link, hidden names, `.elfhub/`,
  folders, a named pipe, missing files, encoded `..`, an encoded slash, NUL, empty parts, another window's token, a file or https
  URL; a page at the top serves only itself; an earlier version served from memory with its neighbours from the folder),
  `ElfPageContentRulesTests` (block `.*` first; the only exceptions `elfhub-page://` and data:/blob: images, fonts, media; http,
  https, ws, wss, file, other schemes matched by none; the list compiles in WebKit), `ElfPageNavigationPolicyTests` (the window's own
  addresses open, another token or a file refused, a web link only offered on a click, other schemes refused, empty frames only
  inside), `ElfPageUserClickCheckTests` (a link is the user's click only within 1 s after a mouse-down; a script's click is not),
  `ElfPageSandboxConfigurationTests` (non-persistent data, no automatic windows, Safe Browsing off, the page's scheme handler and no
  other, the dead loopback proxy, WebRTC's private switch off where WebKit has it, the one script; no bridge or file read access in
  the sources), `ElfPageLoadTests` (a headless page through the scheme handler, rules and navigation delegate loads an image beside
  it but not one outside its folder, through a link or from a probe scheme the test answers; a same-folder fetch is stopped by the
  CSP; a preconnect, DNS prefetch, frame, workers, beacon, form and `location = …` reach the probe zero times, while with no sandbox
  the image, fetch, frame, worker, form and location do; no RTCPeerConnection in the page or a frame it makes, no
  `navigator.share`; no socket is opened), `ElfPageVersionTests` (earlier versions newest first without the current one, once each,
  a changed backup not offered), `ElfPageWindowModelTests` (versions read only when the list opens; the page gone clears the
  earlier version shown; temporary leftovers swept), `SavedElfFileChangePagePathTests` (the path a row's note names)
- `ElfPromptAssemblerTests` (every foreground Elf told it is one of the user's Elfs, picked to talk to, and a worker who it is; the safety
  rule after everything the user can edit; its own notes index capped; every foreground Elf told to hand off to a background copy of
  itself (`foregroundHandOffRule`, also with its web off or without tools; screen work kept in the foreground) and to continue earlier
  work by its id (`followUpRule`, not for workers or tag models); an Elf without tools told the [BACKGROUND_TASK:…] tag, only when asked
  outright; the worker's web-or-folders rule; the context reading the web and folder switches; writing rules; its files newest first;
  what bracketed names in the history mean)
- `ElfTests` (elf.json, skills, home and path safety, size caps, the elf's prompt, exports, the roster, the per-elf editor, aliases, starter
  Elfs, naming the main elf)
- `GuidanceToolAndSpeechTests` (Elfs offered only pointing and annotating, a step call from an Elf decodes to nothing, the prompt hands over instead of acting and mentions no acting
  without it, tag models never told about action tags, tags kept for the newest screen the Elf saw, pointing placed on it or nowhere)
- `DesktopFirstTests` (chat storage, catalog, Ollama parsing, shortcut)
- `GuidedTourTests` (the tour: each missing setup passes over its demo with one line and its Settings page — demo 1 needs sight, not
  tools, demo 2 accepts the screen-work model, both need Screen Recording, dictation needs Accessibility —, a spend limit says so and
  offers Skip, nothing moves on by itself, the consented step counts only a step from the tour chat's turn that passed the gate and its
  example is an ordinary step judged on the user's own words, driving the whole tour with the real chat and consent gate sends nothing,
  fills nothing and answers no card, the tour chat never opens over a streaming reply, leaving at any step stops its turn and only the
  tasks its demos started, the real `GuidedTourWorkStopper` leaves a scheduled run's screen work, a Dictate take, another chat's reply
  and card and the user's task running, Close tour cancels nothing, Esc leaves only when nothing else would take it, a pointer from
  another chat or a take begun before the demo doesn't count, the earlier chat comes back only from the tour chat, resume and Start over,
  dictation and task completion (only a task done; a failure says why), one primary button per step, Reduce Motion; a tour that ended
  leaves nothing of its stream and the next one starts empty, the main Elf's stream untouched)
- `CursorScreenCaptureTests` (cursor-screen selection, prefetch reuse from the key-up display id)
- `ChatAttachmentStoreTests` (a saved stream's files kept beside their question by name and back after a relaunch, an unsaved one's only
  in memory, deleting a question or clearing the history deletes them, older and unreadable attachment lists, the history names files
  but never carries their content, delivery notes; a pending image's thumbnail made once at intake, chips asking the disk once per
  file, a kept image's thumbnail made off the main thread, forgetting a stream's files forgets their thumbnails; "Try again" with a file no
  longer kept sends nothing, says so and never overwrites the
  composer's words; delivery notes decided for a turn kept when it fails or is stopped; a reply card names an attachment only as
  `attachment:` and its exact name, only one of its own stream's (another stream's never), never by a path or folder, a shared name shows as text, a kept-in-
  memory picture resolves from memory, a runnable one only shows in Finder,
  a later attempt's notes replacing an earlier one's; text, Markdown and Word previewed as plain text, never rendered, long lines
  split never cut; files waiting in the composer stay with their Elf's stream)
- `AttachedDocumentTextReaderTests` (text, Markdown and CSV lines and rows, non-UTF-8 text, a PDF page by page, a PDF with no text, a
  non-PDF, RTF and Word paragraphs — all made in the test; the budget: whole, stopped at page N, cut inside the first page, stopped at
  row N, no room for the fence, personal numbers hidden, a fence that can't be closed early)
- `ChatAttachmentSafetyTests` (a PNG claiming a huge size refused at intake and when pasted, never sized or thumbnailed; bounded
  thumbnails; a zip-bomb Word file refused at intake and by the reader from its central directory; entries packed too well, too many
  entries, a lying directory, an unknown method, zip64 sizes; a real Word file still passes and is read — every fixture made in memory;
  a FIFO and a symlink to /dev/zero refused unread, a symlink held to its target's limit and previewing the target, a read stopped one
  byte past the limit, a cloud file not yet downloaded refused)
- `ChatAttachmentTurnContentTests` (images sized to the model and masked before the request is built, never enlarged, the masker off
  with hiding off, an image with numbers blacked out labelled so, a model that can't see says so, documents fenced after the user's words, a stop note on the chip and to the Elf, one
  budget shared, a files-only message has text, each provider's request with an attached image, the five-file and size limits, which
  files are taken, names are never paths, a hostile file name reaches the model without quote marks, control or bidi characters, cut
  to 80 characters with its extension and labelled as a file name (in the message, the image label and the history), a drop's files gathered in order and taken together with every file left out named, the
  turn's `.attachment` mark and the task `start_background_task` hands out carries it)
- `SQLiteDatabaseTests` (every value kind bound and read back, empty text and blobs kept, a transaction that throws rolled back, SQL
  errors with their code and words, bindings that don't match refused, a second statement refused, in-memory databases independent,
  user version, integrity check passing and failing (a body overwritten under an intact header), a file database in WAL kept across opens,
  a file that isn't a database refusing to open, a trailing comment not counted as a second statement, real numbers read back, the busy
  timeout, a file that can't use WAL refused)
- `ElfStreamSchemaTests` (tables and version made once, a second migrate changes nothing, a newer elfhub's file refused and left alone,
  a file database kept, sequences never reused, one summary row, the full-text index finding words whatever the case or accents and
  following updates and deletes, a failing migration leaving no version and no tables)
- `ElfStreamStoreTests` (messages kept whole and in order, paged newest / earlier / around one, a duplicate refused, an unreadable payload
  falling back to its columns; a 31-minute gap or exactly 30 starts a session and 29 doesn't, activity keeps one alive, a relaunch starts an
  unmarked one without stacking empties, marking sets the turn flags and the session's kinds, an unknown kind reading as a file; the summary;
  deleting and clearing take the row, search entry and folders, mark a covering summary stale or clear it, keep the live session's mark and
  leave no trace of the words in the database or its log on disk; search and recall across case and accents, newest first, with excerpts;
  an in-memory stream writing no file; a damaged or non-database file copied aside with its side files (never over an earlier one) and
  noticed once, a newer elfhub's file refused and left alone; 10,000 messages paging and searching in a few milliseconds)
- `ElfStreamSearchTests` (a typed search as quoted words with the last as a prefix, quotes doubled, nothing searchable as nil, every
  search-syntax and odd-character case run against the index without an error, operators matched as plain words, other scripts, the
  marked excerpt turned into plain text with its ranges)
- `ElfStreamLibraryTests` (an Elf's search never returns another's unless asked, a stable conversation identifier per Elf, removing a
  stream deletes its folder, "Save chats" off writes nothing and on writes again with the window kept in view, the safety mark carried
  into memory, a newer elfhub's file left alone with an in-memory stream, a relaunch starting one new session, an unusable identifier
  refused; the tour's temporary store in memory, unlisted, unsearched and empty again once discarded)
- `ElfStreamTurnTests` (a typed turn writes its question and reply to the selected Elf's store, one session, unmarked, nothing in
  another Elf's; a turn that read a page marks its own question and reply and the session in the store, an earlier turn and another Elf's
  session left clean; a conversation no stream answers to, or an Elf's stream let go mid-turn, counts as marked; Delete all chats removes
  what's on disk with Save chats off and an off-roster Elf's folder, and is refused (button disabled) while a turn is under way; Save chats
  switched off mid-turn leaves the database and its log byte for byte as they were until it's back on; a turn's history comes only from
  its own Elf's store and crosses a session break whole only for a clean turn, a marked one as its question)
- `ElfStreamHistoryBuilderTests` (a marked turn kept whole in the current session and only its question from an earlier one, an earlier
  unmarked turn kept, an earlier report one line with its title or without, several reports of a task one line, errors and unanswered
  questions left out, the summary first and fenced and cut to its limit, the budget keeping the newest)
- `ElfStreamSummarizerTests` (no fold under five turns out of view and one at five, through the fifth turn; a session's end folds one;
  marked turns, earlier or current, reach the request as their questions only; the kept summary cleaned and capped at 4,000; the switch
  off or a spend limit sends nothing and leaves the summary; deleting a covered message makes it stale and the next fold rebuilds it from
  what's left; the user's edit kept as theirs and the model told to keep it; the unit-test host never wires it)
- `RecallConversationToolTests` (finds by words and dates, newest first, with date and speaker; at most eight excerpts of 600 characters,
  inside the fence; personal numbers hidden; marks the turn only for a marked turn's reply, never its question or a clean turn; a
  `remember` can't quote recalled text, and after a marked recall keeps only the user's own words; only the answering Elf's stream;
  foreground turns only, and counted as only reading; a tour turn searches only the tour's stream, never the main Elf's)
- `StreamSearchBarTests` (a reveal keeps the stream in its order when the newest page lands after an earlier page, a message said this
  launch stays at the end, a reveal asked at once loads one unbroken stretch, and a reveal is refused while a reply runs; the search
  opens empty, debounces typing into one search of the last words, shows at most 50 hits in order, closes on Esc or a cleared field
  with no late search landing, closes after a chosen hit and says why a refused one stays, searches only Elfs on the roster newest first;
  day and session dividers)
- `ElfProfileSheetTests` (the profile's sections are all there in their order, Background work among them; Clear history offers all, or
  older than a day, a week or a month, with each choice's cutoff; a clear is refused while a reply runs and says why, and one older than
  a week keeps newer messages; a summary that can't be read isn't offered for editing, and a summary save that fails says so while
  one that works keeps the trimmed text; the main Elf's profile uses its own memory keeper)
- `ElfSwitcherTests` (every Elf listed, main first, the selected one ticked, a badge that is only a count; a switch refused while a reply
  runs says why and goes through once it ends; the window opens on the remembered Elf's stream)
- `SelectedElfStoreTests` (the main Elf first, a pick remembered across launches, a remembered Elf that's gone falls back to main, no
  switch while work runs, the main Elf selected when the selected Elf is deleted or gone and not for an empty roster read)
- `ElfProfilesTests` (another Elf's name typed to the main Elf is the main Elf's ordinary message; switching refused while a turn runs;
  deleting the selected Elf selects main, refuses steps while its stream goes, removes its folder and search hits, and drops a late report
  instead of making its stream again; a Shortcut with no Elf picked reaches the selected Elf, one naming another reports in that Elf's
  stream marked, and the selection never changes; no code hands a long request to a user-made Elf off before its model: the
  classifier and its route are gone, and CompanionManager starts no task itself but a kit repair)
- `LegacyChatResetTests` (the old chats' folder moved once with what's inside it and never again, nothing to move still recorded, a failed
  move retried at the next launch, nothing else touched)
- `ChatHistoryTests` (who answered, a task reported by its title never its code, file changes under replies, kit
  activities under replies (updated in place, closed when the reply ends, older and damaged lists), voice turns, screenshot storage and
  clearing a stream's history deleting its screenshots, saved marks, exchange lookup and screen steps, a stream's history keeping what was
  done on the screen, a reply's speaker round-tripping, the test host's streams folder being none)
- `UserScreenInkTests` (stroke recording, ink into screenshot pixels and image, mark description, modifier safety net)
- `DeveloperModeTests` (availability: dev builds, the published app only with the hidden switch, never the test host; Back from its
  pages; a preview from any page never changes the seen version or progress; "Pretend I updated from…" sets the seen version back or
  removes it, forgets a walk, writes nothing in a read-only build; the versions offered; Check now runs the real check (busy moments and
  before onboarding hold it) and brings back a saved walk as the row; Mark current as seen; the onboarding preview's start, Leave and
  Finish; Leave opens the Onboarding page only while Developer mode is there, else the chat, and the detail pane falls back likewise;
  the sidebar footer's Continue What's new and Developer rows (`SidebarFooterRowVisibility`); the manager's start undoing a preview a
  quit left running; the tour's Reset progress, never while it runs)
- `MainAppNavigationTests` (Settings and Back, the eight pages in order, no text naming a page by an old name, the "&" spellings of four
  pages included, the Back row naming where it returns (the chat or the tour), page subtitles of at most
  80 characters with their longer text behind `subtitleInfo`)
- `NotepadTests` (notepad tags, blocks, copies, replies as markdown and safe links, lines in step with speech, prompt, chat history, the
  header drag, the window opening at the screen's top right and growing downward, the view asking for exactly its card, with no room
  around it)
- `SpokenConfirmationParserTests` (any no wins, verb restatement, a bare okay or continue is a yes)
- `TerminalCommandApprovalTests` (A2: Return, every Return combo, ⌃M, ⌃J and ⌃O in each terminal wait for the approval card even
  with everything allowed; an editor's terminal panel is the user's step, its code editor isn't a terminal; an unreadable line (empty,
  a suggestion after the caret, a command over several lines) is the user's step; no folder under ssh or tmux; a line changed by the
  moment of pressing, a timed-out or stopped card press nothing; after the card, secure keyboard entry makes Return the user's step
  and the run's terminal is brought back to the front; typed control characters and every kind of paste into a terminal are
  refused; hidden characters shown; no Always allow offered and no stored pattern skips the card; a spoken yes must say "run" and
  answers the terminal card behind a newer one, the pill says "Say “yes, run”", a spoken no declines; an unanswered card times out;
  a background task's screen work asks on the card without parking)
- `ElfCommandAskReasonTests` (every reason survives being stored and is stored as its code with its English beside; an unknown code
  reads as its English; the English is what the reasons said before the codes; the reader and flags give codes; the card shows one
  sentence per reason; a payload saved with English reasons decodes and reads in the card's earlier wording)
- `ElfCommandToolTests` (A3: the card's time limit in the app's language, English as the model reads it; plain lines and every shell
  metacharacter class; patterns matched on words, never text — "git status; rm
  -rf ~" never matches "git status"; patterns that would allow anything refused; the kits' findings and the always-ask tools never
  allow-listable; the folder confined against links and `..`, read-only grants refused; paths outside and protected places always ask
  and park; off by default, off on import, never in the Morning brief; an allowed pattern runs unattended in a clean background run and
  parks after outside content or its own output; shell lines only after the card's yes; Always allow covers exactly those words; an
  environment with none of a stand-in parent's variables; the output fenced, kept whole in a file, the excerpt capped and standard error
  cleaned; Stop, cancellation, the time limit and a finished leader end the whole group; a stopped task's command stopped. Review
  fixes: `*` covers no option and options that run code (find -exec, git -c and aliases, python -c, perl -e, node -e, awk's system,
  sed's e/w, open…) always ask; paths joined to options or values and host:path places ask; a web-steered package.json or a folder a
  command ran in after outside content makes a clean schedule's allowed pattern park until "I checked them"; output files keep no
  Undo copy and evict nothing; a Stop while PATH is read slowly means it never starts; a program or script an Elf can change is
  checked by SHA-256; a command's group is in R7's crash record; standard output is token-cleaned; hidden characters are refused
  end to end; switching off forgets patterns; network lines always ask. Runs only /bin/echo, /bin/sleep, /usr/bin/env,
  /usr/bin/true, /bin/zsh (-f, or a script of echo) and a stand-in `#!/bin/echo` program)
- `ProtectedSavePlacesTests` (A2: which paths are protected and which aren't, the later-added places and a `core.hooksPath` folder; a
  Save dialog judged by path or names; the diff lists every changed line, a credential file's only line numbers and key names and
  its text kept out of the payload and out of Undo's backups (its card says it can't be undone, Undo refuses it, a `.zshrc` save stays
  undoable); write_user_file into `.ssh` waits for the card and saves exactly it, never by voice; Don't allow
  saves nothing; a file changed after the card isn't overwritten, nor one that's there but can't be read; a background run parks;
  ordinary paths unchanged, other hidden folders still refused; no gate, no save; a Save dialog into a protected place waits, and
  saves only while its destination is unchanged; a commit whose folder can't be read is the user's step; Space and any button may
  commit; the folder is found in any language)
- `ScreenActionApprovalTests` (when a step asks in each mode, allow-everything asks only a background task's first step and is never saved,
  the one-shot action paths are neither declared nor called in the source (comments aside),
  a minute to answer, where the popup sits)
- `ScreenActionExecutionTests` (strict/layout-aware key combos, approved-target matching, confirmation verbs, AX channel choice, a step
  landing on elfhub's own window or keys while elfhub has the keyboard handed back before ConsentPolicy; a fresh check before firing,
  hit testing below the click-through overlay, and the brief focus settle after a click)
- `ComputerUseAuditLogTests` (round trip, no typed text, off/delete, latency timeline, a Dictate take's own milestones)
- `ChatGPTPlanSignInTests` (PKCE, authorize URL, callback checks, token bodies, credentials, ID-token validation)
- `ChatGPTPlanAccountTests` (full sign-in through a simulated browser, consent re-prompt, renewal once for two callers, terminal vs
  temporary refresh errors, sign-out, loopback listener (a return before it knows the state refused without ending the sign-in; its
  browser pages HTML-escape their translated text and carry the app's language as `lang`);
  the shared account is in memory under tests)
- `ChatGPTPlanResponsesTests` (plan body rules, namespace tools, raw-item replay, stream events, plan errors, a 403 naming no plan error
  the plan briefly unavailable and never a refused key, no retry on the limit, model list)
- `LanguageModelFallbackTests` (a side Elf on the plan keeping it while the list has a ready model, screenshot fit; on a model store with
  its own throwaway list and spend gate: a new sign-in ending the plan's cooldowns, a changed key ending a refused key's, no cooldown for a
  stop or a refusal, choosing a model quiet and only a stop telling the user (its stop naming the stopped model), the return told once, a
  cause told mid-turn not told again at the next start, a cause first told at the start not told again at the next start while the same
  cause met mid-turn has the same kind and is always told, each switch notice's "tried again" promise kept by its cooldown, "Back on …"
  only for the model the turn started from (the final review's offline Gemini → home server → Ollama turn, then the home server answering
  for Gemini; a side Elf's own model answering for the main model; nothing said when a turn restarted onto its own model)); also
  `LanguageModelFallbackSwitchTests`: a failed turn's restart (`restartAfterFailure`: the next model and why; the plan's errors, a 429 and a
  refused key even after something streamed while every tool called only read (`ElfToolsThatOnlyRead`: looking, pointing, reading,
  searching, inspect_page, a kit's listing); never, for any cause, after a tool that may change something (a write, a schedule, remember, a
  task, a hand-over, a kit command, any tool not on the list), screen steps, a kit command or a streamed outage, for a refusal, a bad
  request, a stop or a spend limit, nor with no model left), no restart into a model at its spend limit (the failure stands; a stop found
  only at the restart's admission gives back the failure, `admitRestart`; at a turn's start the stop is still the last resort), offline
  restarting only on a model that keeps its requests off the internet, never on a ChatGPT plan model cooling after the plan failed
  (`configurationIdentifiersARestartLeavesOut`), `TurnAttempts` (each model once, streaming counted per attempt), a turn that
  keeps failing trying the model and each fallback once and then stopping, a text-only fallback told it can't see the screen
  (`fallbackCannotSeeTheScreen`; the prompt's last sentence), the plan's notices in today's words, each reason's sentence and when the
  original is tried again, "It can't see your screen" only when the original could, the pill lines, each cause's fix button, only a mid-turn
  switch restarting the reply, a switch's names and screen from its models, `LanguageModelSwitchAnnouncements` (told once per turn
  primary, fallback and kind of cause until that primary answers, then "Back on" once; a fallback answering says nothing; a hop from a
  failed fallback told under the turn's own model; a mid-turn switch always told and not again at the next start; a model not set up
  passed over quietly; the cloud notice once per turn primary); helpers `makeSwitch` and `fallbackSwitchTestIdentifier` in
  `LanguageModelFallbackTestSupport`
- `LanguageModelFallbackTriggerTests` (failure → trigger table, every 5xx an outage, no fallback for refusals and bad requests, restart
  rule, cooldown lengths and clearing, a plan problem cooling every ChatGPT plan model and any other failure only its own; helper
  `httpError` in `LanguageModelFallbackTestSupport`)
- `LanguageModelFallbackTestSupport` (a helper, not a test: the fallback suites' fixtures — `httpError`, sample model setups and stops,
  `fallbackEntry`, `selectForTest`, `makeSwitch` and `fallbackSwitchTestIdentifier`)
- `LanguageModelFallbackChainTests` (the primary first, the list in order past models at their spend limit, the first stop standing when all
  are at it, cooling models and a signed-out plan primary tried last, a non-plan primary without a key keeping its error, not-ready and
  missing entries never used, the cloud tick for models on this Mac or the network, an Ollama "-cloud" / ":cloud" model counting as cloud,
  tools and screen requirements for fallbacks only, a private Elf's screen work never reaching an unticked cloud model through its ticked
  cloud fallback (cooling or failed) while a cloud Elf's still can and a chosen screen model on this Mac counts as the user's own
  (`screenAgentSelectionForTest`), models tried this turn and repeats skipped, an entry without a tick decoding as off,
  `SpendLimitRouting.admitTurn`'s one notifying check, its stop naming the stopped model and its error with no model left); fixtures
  (`fallbackTestClaude`, `…Plan`, `…SecondPlanModel`, `…Gemini`, `…LlamaOnThisMac`, `…ModelOnTheNetwork`, `…OllamaCloudModel`, all in
  `fallbackTestConfigurations`), `selectForTest` and
  `fallbackEntry` in `LanguageModelFallbackTestSupport`
- `LanguageModelFallbackListStoreTests` (each on its own throwaway suite: the ChatGPT plan's fallback becoming entry 1 once and an
  emptied list staying empty, entry 1 mirrored to the older build's key, at most three and each model once, moving within the list, the
  cloud tick kept per entry, a deleted model's entry dropped, the old plan pause keys removed at launch, an entry without the tick read
  as off and an unreadable element skipped, a list value that isn't an array never written over, the model store offering only unlisted
  models, re-publishing the list and forgetting a deleted model, the chain considering a listed model and a saved or deleted model's
  cooldown cleared; `LanguageModelFallbackListRows`' row details,
  when the cloud tick shows, and the Add menu's help when it can add, when full and when nothing is left)
- `LanguageModelReliabilityTests` (retry policy, cache breakpoints, effort gating, image labels, stop reasons, stream errors)
- `BrowserExtensionFilesTests` (browser-extension/ files equal their embedded copies with none missing or extra, the extension ID is
  what Chrome derives from the manifest key, only the alarms / nativeMessaging / scripting / storage / tabGroups / tabs / userScripts /
  webNavigation permissions (`theManifestAsksForWebNavigationAndIsVersionOneThirteenZero`; 1.13.0), the browser lane only in the focused
window's active tab with the checked host, refusals before the native setter, numbers by WeakRef
(`theBrowserLaneWorksOnlyInTheFocusedWindowsActiveTabOnTheSiteElfhubChecked`), and the fill's input and change events as the only
other events, the visibility helper only in tabs
  opened hidden for a kit, in the main world at commit, as a file, holding no request, event or press
  (`theHelperIsInjectedOnlyIntoTabsOpenedHiddenForAKit`, `theHelperRunsInTheMainWorldAtCommit`), kit tabs opened in the background in a collapsed group or shown apart in a popup window focused only when elfhub asks
  (`takesFocus`), never made active, and only tabs it opened ever closed (a window of its own kept only once the user went into it,
  unless it was put in front on elfhub's asking), a list out of sight ended once it stops growing for 5 s, no click, event or network
  calls in the JS but the list's own "Show more" press and the out-of-sight scroll events; page code only through one
  `userScripts.execute` in its own world, while the window is focused, and `theExtensionsOwnWordsMatchWhatItsCodeDoes`: no "never
  clicks" claim left in the extension's text, README names `ping` and the host permission; a result holding a password field's text
  dropped, and runPageCode answering through `pageCodeAnswer` with the whole-page load's answer kept; the expected host passed to the
  wrapper and to the whole-page load, whose guard in page_map.js answers `wrongHost`; password fields read in every frame after
  page_map.js (its `elfhubIsPasswordLike`) goes into the main frame alone first (waiting for its document), then into each frame, both
  with `injectImmediately`, over `input, textarea, [contenteditable]`, the page code still in the main frame only, and a read that
  failed before the run running nothing and after it dropping the answer; the openTab request's timeout pinned to its two constants;
  `aPageCommandWhoseRequestTimedOutIsNeverRun`: the timeout's mark and its check after the whole-page load, after the password read,
  right before `userScripts.execute`, in `runInTab` between page_map.js and the function, and after an outline's tab, which passes it
  to `runInTab`)
- `BrowserExtensionBrowserLaneTests` (the bridge faked: older than 1.13.0 or no version told to reload without a request, an
  extension's "unknown request type" too; a private website refused before anything but the ping and an answer from one dropped; a
  fill never sent when the tab moved to a private website; the checked host sent; a window not in front refused; the outline decoded
  without a value; the extension's words as typed errors; a stale number → `elementGone`; a field the outline marked sensitive and
  text over 20,000 refused without asking; a fill's result never carrying the text; locate's screen point (and under pinch zoom)
  and another document → gone; the after-step reading with the pending address and status, a private one refused; a button's form name kept (numbers hidden); the user's-turn state flags only, never asked on a private website; `BrowserLaneScreenGeometry` at 150 %, on a non-Retina display left of the main one, with a side panel, and without the
  display's scale; a field classified again by its name ("Contraseña", "Kartennummer", "IBAN", "Social Security number") when the
  extension didn't mark it, and refused without asking; "refused: identity number" / "bank account" typed, with "an identity
  number"; locate and fill sending the outline's role and name and "element changed" → `elementChanged`; personal numbers hidden in
  names, headings, title, address and link addresses and in locate's and fill's answers, a hidden name never sent back as the one to
  expect, and shown as is with hiding off; a payment processor's frame a card field though the extension didn't say so, and
  `BrowserLanePaymentFrames` on lookalike hosts; an IPv6 page the same host with or without brackets, and "refused: covered")
- `ScreenAgentBrowserStepTests` (a fake lane and hit test, nothing real posted: the outline fenced, marked as outside content, one
  log entry, no step, a private website the user's step; a click placed from the web area and made as a pointer click, refused when
  the hit test lands outside the page, on another element or app, with another role or name (the outline dropped), when the point
  is outside the web area, the extension's placing disagrees or the element is covered; elfhub's own overlay looked through only
  when the browser's window is next; the level checked before anything scrolls; after the mouse card or the consent card the
  element found and hit-tested again (renamed, moved, another element or gone → nothing clicked); the mouse card for browser_click
  and for a fill while the user works alongside, none for a scroll-to; a fill judged exactly as typing (the same consent decision
  and effect, the card in Ask first showing the text, a held send), set only once allowed, its receipt and log entry without the
  text; the gate's Secure Event Input and private websites injected; secret fields, a payment frame and a private website's frame
  the user's step with no typing; a private website before and after; another site before, after and mid-fill stops (with the
  run-ended words); the check after a step read until two readings agree (a navigation starting after the click, a blank new tab
  loading a private website, a tab that never settles); a link to a private website the user's step before any scroll, a link to
  another site clicked then stopped; an outline not offered using no reading round; levels per kind through the gate; one log entry
  per step; a trace keeping a fill's length only, also when the fill never ran; every secret kind, filled or clicked, waiting
  for the user's turn with the right words and no value and picking up when the page moves on, a field filled and left (not one
  autofilled before or still being typed in), Continue or "go on"; ten minutes leaving it paused; a private website ending it; only a
  new document or a field filled and left picking up (not a hash or pushState change or a redrawn field); another tab in front
  keeping it waiting; the turn counted as waiting for the user, not work time; the screen locking pausing the run; the outline's
  controls handed to the pointer steps' gate and kept past the turn; a link's address read again after a card; a loading tab
  waited for before a step and read again after one; the tool calls parsed; the tool list the same when the lane goes away mid-run,
  and absent when unavailable at the start)
- `BrowserLaneJavaScriptTests` (page_map.js's browser lane in JavaScriptCore on a fake page: `fillRefusal` for password (type,
  autocomplete, label, CSS mask), one-time code (autocomplete, "Verification code", a single-digit box, "OTP"), card (cc-number,
  cardNumber, CVC, MM / YY, billing_cvv), ordinary fields and a ZIP code allowed, hidden / disabled / read-only / not a text field;
  the numbered outline's numbers and names with no value of an input, text area or password field and `wrongHost` on another site;
  a number kept until a newer outline, the element leaving the page or its WeakRef emptying, locate's centre scroll and covered
  check; a fill through the prototype's value setter (not the element's own), input and change events, no text in the answer, a
  password field and another host never set; the service worker's `browserLaneAnswer` errors and a fill's answer cut to its fields;
  a request past its expiry (marked while page_map.js went in) never reaching the page for numberedOutline, locate or fill; a typing
  role (textbox, searchbox, combobox, spinbutton) or a control holding an editor never named by its text; a one-character text box
  and a digit `pattern` as one-time codes; password, card and code words in several languages (pass, pw, Passwort, Contraseña, mot
  de passe, Senha, パスワード, 密码, पासवर्ड, Kartennummer, Número de tarjeta, Numéro de carte, Código, Bestätigungscode, code de
  vérification) by attribute or label element, and "Código postal", "Pin code" and "Promo code" fillable; identity, tax and bank
  numbers (ssn, Steuer-ID, NIF, IBAN, routing, account number, Número de cuenta, sort code); `BrowserLaneSensitiveFieldClassifier`'s
  patterns equal to the extension's and both giving the same kind for every test field; an element the page reused refused as
  `changed` (with or without elfhub's expectation) until a fresh outline; frames listed with their origin, a payment processor's
  (Stripe, Adyen, Braintree, not a lookalike host) a card field fill refuses, the list equal to `BrowserLanePaymentFrames`; a fill
  refused when something else covers the field ("covered", its own floating label allowed) or it or a parent is fully transparent,
  a link, button or button-role inside an editor no text field; locate scrolling only an element not wholly in view, and under
  pinch zoom saying the visual viewport and judging in view by the part that shows; a fill putting back the focus and selection
  the user had (or letting go of the focus); the ping's `pendingUrl` and `status`; a button's form name in the outline; the user's-turn state only true or false, never the field's text, and the service worker keeping only those; an IPv6 host matched with or without brackets. Its fake page matches selectors by tag and attribute, walks `closest`, searches descendants,
  has label elements and a small `URL`)
- `BrowserExtensionJavaScriptTests` (the extension's own JavaScript run in JavaScriptCore against a fake page by
  `ExtensionJavaScriptHarness`: `wrappedPageCode` runs page code with its inputs and returns its result as JSON, a page code error
  comes back as its message; a page on another host, one whose host can't be read, or no site named answers `wrongHost` before any of
  the code runs; every answer carries the page's `url`; `pageCodeAnswer` drops an error or a result holding a password field's text,
  plain or JSON-escaped and past the 300 characters reported, and keeps a list's reason only when it is one of `LIST_LOAD_REASONS`;
  `passwordValuesFromInjectionResults` answers null, never an empty list, when the main frame gave no list (no answer, no frame, its
  error, a subframe's list only) and joins every frame's lists of text only, a blocked subframe adding nothing;
  `readPasswordFieldValuesInPage` over page_map.js keeps password, one-time-code and CSS-masked fields (a masked contenteditable by
  its `textContent` though its `innerText` is the mask's bullets, and its `innerText` too only when that differs; a field in a shadow
  root), never a plain one, and all 60 of a frame with 60 filled fields; a masked box's bullets alone aren't a password value, so a
  result showing a saved card as "•••• 1234" is kept, while bullets with other text count; the page outline lists a text area and
  an editor (contenteditable) but never their text or an editor's children, and its facts never quote a link, heading or list label
  typed into an editor (each guard pinned on its own: a page list under an editor's heading unlabelled, the editor's list never
  listed) nor a heading that holds an editor (`<h1><div contenteditable>`), as a count or a label;
  loadAll doesn't repeat its selector when nothing matched; `loadWholePage` on a fake page with a fake clock: a list loading in
  8 slow batches (a second after its end is reached) loaded to its end, complete after 8 counted screens, the waiting rounds not
  counted; one still loading when the 15 s run out neither complete nor endless, stopped by its time without running past it
  (`aListStillLoadingWhenTheTimeRunsOutIsNeitherCompleteNorEndless`); `twelveScreensOfALongPageThatDidntGrowAreNeitherCompleteNorEndless`;
  `aPageThatSnapsBackAfterEveryScrollStopsAtTwelveCountedScreens` (12 scroll calls);
  `aPageThatGoesQuietAtItsEndInTheLastRoundIsStillComplete` (complete at 14.85 s, when no round fits); an endless feed stopped at
  12 screens and said endless; `anOutlineWhoseLoadStoppedWhileThePageWasStillGrowingSaysSo` (a "still loading" fact, none for a
  long page that didn't grow); `pageCodeAnswer` carrying the load's `wholePageLoad` as two booleans, and none without a load;
  `aPageCommandWhosePasswordReadAnsweredAfterItsRequestTimedOutNeverRuns`,
  `aPageCommandWhoseTabAnsweredAfterItsRequestTimedOutNeverLoadsThePage`,
  `aPageCommandWhosePageMapAnsweredAfterItsRequestTimedOutNeverLoadsThePage` and
  `anOutlineWithLoadAllWhoseRequestTimedOutNeverLoadsThePage` (its tab or page_map.js held) (`handleRequest` over a fake `chrome`
  and a held `setTimeout`: "timed out" posted, then the late step answers and nothing more runs, "the request timed out"); the
  harness also loads multi-line list constants and the top-level functions a loaded function calls, and runs async ones to their
  resolved promise over a fake `chrome` with session storage;
  `closeOpenedTab` closes a popup made for a tab unless the user went into it in front and not minimized, closes a tab they never
  went to, and keeps a record when `tabs.remove` fails or its window can't be read so the alarm sweep retries; a restored normal window
  made for a tab is the user's while the tab is its active one and closed when another tab is in front, a still-minimized one is
  closed, a dragged-out tab is judged like any user-window tab; `closeTabOnceOpened` closes the tab of a late answer and ignores a
  failed open; `helperNotInjectedIntoAUsersOwnTab` (`addVisibilityHelperAtCommit`: only a tab recorded as opened hidden, never put in
  front, top frame, on one of the kit's sites ("www." aside, not another subdomain; the opened host alone for a record without them),
  with a document id and user scripts allowed, gets one `userScripts.execute` in the world `MAIN` with `injectImmediately`, that
  document's id and the helper's file, and the document is remembered as holding it); `aCommitInAnotherTabEndsBeforeAnyOtherWork`
  (nothing read or injected, and `connectToElfhubAtStart` doesn't connect for it);
  `theHelperGoesOnlyIntoTheDocumentThatCommittedAndIsReportedFromWhatRan` (a newer commit during the injection, Chrome's error, no
  result for that document or a throw: not written down; the same document again isn't injected twice;
  `pageHeldTheVisibilityHelper` by document); `aPageThatCommitsBeforeItsTabIsWrittenDownStillGetsTheHelper` (it waits for a record
  still being saved); `aKitTabKeptForTheUserIsToldToStopTheHelper` (`closeOpenedTab` keeping a tab sends
  `sendVisibilityHelperStopInPage` to its latest document only when it holds the helper, and forgets it as a kit tab);
  `helperReportsObservedTargetsAsVisibleWhileHidden` (kit-tab-visibility-helper.js on a fake page: visible and not hidden whatever
  Chrome says, no mark on the globals, Chrome's own observer still called, watched targets reported in view a moment after observe
  and every 500 ms only while the document is really hidden, unobserved ones not, the timer stopped on disconnect);
  `helperGivesThePageItsOwnBackOnceItIsOnScreenOrTheCommandEnded` (on a real visibility change to visible, or the stop event: the
  page's own getters and IntersectionObserver back, no timer, nothing reported or listening); `helperLetsGoOfElementsThePageNoLongerHas`
  (watched elements held in WeakRefs; detached or collected ones dropped, the timer stopped with none left))
- `BrowserExtensionBridgeTests` (suites `NativeMessageFramingTests`: round trip, split chunks, two in one chunk, over 8 MB refused;
  `BrowserExtensionBridgePeerRulesTests`: nc + Chromium parent + same uid accepted, another executable, a non-browser or Safari parent,
  another uid refused; `ChromiumBrowserListTests`; `BrowserExtensionBridgeSocketTests` over a real socket in a short /tmp path with a fake
  nc client: stale file replaced by a 0600 socket and removed at stop, a live socket left alone (this bridge stays stopped), a dead
  socket replaced, a failing accept pausing instead of spinning, hello kept, response matched by id, the extension's error,
  timeout, a closed connection failing its request at once, an 8 MB+ header dropping the connection, a refused peer, stop, the
  published listening state and last start error, a quitting browser's connection dropped and its request failed (a notification
  posted on an injected center) while another app quitting changes nothing, `closingAllConnectionsForgetsThemAndFailsWhatWasWaiting`
  (Remove: connections forgotten, the pending request fails, still listening); the exact Chromium prefix set, Edge's channels)
- `BrowserExtensionSetupTests` (suites `BrowserExtensionSetupTests` in a temp home: the folders, each browser's NativeMessagingHosts
  folder, the extension files equal the embedded ones and replace older ones, the embedded version, the script text with the quoted socket
  path and 0755, escaping, manifests only for installed browsers (Chrome + Brave, not Edge) with the exact fields, isSetUp through
  set up and remove, a manifest pointing elsewhere or not JSON, remove leaving siblings, files with the same bytes left alone (same
  file number) with the script's mode fixed, remove going on past a failure (a read-only folder) and throwing, refresh only when
  set up; `BrowserExtensionInstallTests`: Install for a browser that never ran still writes its manifest (and no other's), Install
  remembers the browser through Show folder until Remove; `BrowserExtensionSettingsRowStateTests`: a failed refresh says so and a
  working one clears it, set up and remove (closing the connections, the "also remove it in
  your browser" note, cleared by set up), `aFailedRemoveSaysSoAndLeavesTheConnectionsOpenWithNoRemovedNote`;
  `BrowserExtensionSetupStatusTests`: the three statuses' words,
  `theDescriptionsSayThatKitsRunPageCommandsAndWhatSetUpTurnsOn` (row and onboarding words), when a connected
  extension needs reloading, the two steps' words naming the browser and its page, every browser's extensions page, only installed
  browsers listed in order, connected by bundle identifier, onboarding's Browser step between permissions and your data, and the
  bridge problem line for another elfhub, another start error, listening and not started)
- `KitSpecSavingTests` (Elf saves in Kit Spec: a new kit for an app or site written as kit.json, SKILL.md and command.json; each kept
  save a patch version and SKILL.md's list; an Elf's own spec command replaced, a command.json or spec kit it didn't write left alone;
  no KIT.md beside a kit.json; a format-1 Elf kit stays format 1; a put-back removing the description files it created; effects from
  kind and code, a recorded Send click declaring message, its first run asking on the card; a site job never making the browser a
  kit's app (format 1, a Kit Spec kit refusing it) and never placed by a browser a kit lists; a hidden name's effect declared, or a
  format-1 save refused; SKILL.md's scalars double-quoted; the schemas' shape; a save aimed at Chrome going to "Chrome — my commands";
  Settings never showing two kits by one name; View code showing a spec command's files; save_command's input names and descriptions)
- `KitSpecFormatTests` (Kit Spec 0.1 kits: the spec's minimal template and LinkedIn example read as kits and pass the automatic
  checks; unknown and vendor fields ignored; a kit or command elfhub can't read left out; required inputs from the schema's list; typed
  inputs for page code; chains and briefs; kit.json and command.json winning over KIT.md and COMMAND.md; a plain skill or broken kit.json
  no kit; no file making a kit built-in or official, its source from elfhub's records; Elfs not saving into a spec kit; descriptions and
  notes left to the review unless a script names them; only a spec screen command running `$KIT_ACT`, never using its path; a command's
  effects among its kit's; a spec terminal command checked and run with `KIT_INPUT_*`; a spec kit as a `kit-package` .kit coming back
  third-party with every file as it was; a spec manifest without createdBy read, one without a description or with a check refused).
- `KitSpecFixtures` (no tests: the Kit Spec repo's templates/minimal-kit and examples/linkedin files, verbatim, and a writer that puts
  them in a throwaway Kits folder)
- `KitTests` (KIT.md and COMMAND.md read and written back, unknown kinds never read, optional inputs, the 300 s timeout cap, an unsaid
  source is third-party, references are slugs and never paths; the library in a temp folder: kits with commands, what's skipped, paths
  never leaving it through "..", "/", "~" or a symlink, built-in kits written and put back but never over a kit that isn't built-in,
  run counts and proven after 3; one command backed up and restored without touching the rest of its kit, a failed restore
  rolled back and re-runnable, a new kit with the user's own file kept;
  the Chrome kit's command by DOM ids and Return; the kits' index right after the skills, empty kits
  left out, its budget)
- `KitActTests` (suites `KitActArgumentTests`: every step's arguments, the 30 s wait cap, wrong arguments refused, JSON round trip, no
  token → nothing sent; `KitActPeerRuleTests`: only elfhub's own binary as this user, the wrapper's quoting;
  `AccessibilityElementMatchingTests`: DOM id only by id, role and title ignoring case and edge spaces, toggle values, which windows
  count as the open panel, the depth limit)
- `KitScreenActionExecutorTests` (a fake screen — a third-party kit's menu step never logging out, locking, shutting down, restarting
  or sleeping the Mac; a browser's History, Bookmarks and Reopen menus refused —: page elements clicked with the real pointer at their centre, never AXPress; covered
  ones scrolled and checked again; native controls pressed; every hard line — another app in front, locked screen, no Accessibility,
  private app, private website — stops a click before anything; never typing into a password field or under Secure Input; a private
  website never opened, nor an address on this Mac or its network, file: or any other scheme but the built-in kit's two pages; Stop and
  the run's time; unknown keys; waits ending on appearing, being gone or the limit, and cut short by Stop; toggles read; the extension's
  connection waited for, and whether it may run page code; progress lines; open-app bringing an app forward unless it's private; acting
  steps counted for a repair (a click or open-url that worked; not a failed click, a check or open-app); double, right and held-key
  clicks always the pointer, even on native controls; hover and drag; a window spot for an unnamed control; in a browser nothing acts
  when the page can't be told; an element on a private page never clicked, hovered or dragged to or from whatever the window's first
  page is, nor once read again after scrolling; a frame that isn't private inside a private page refused for keys, text and clicks, and
  by the element's own pages alone; an element the page search found whose walk reads no page never pressed and refused in a browser;
  keys refused with the focus in a side panel while the tab is private, and going on with the folder picker open; a page that can't be
  told around an element or the focus refused in a browser only; a drag by an offset judged by its drop point; `check page-address`
  reading the tab's own page; on a made-up tree, every web area among a node's parents up to the application and the 256-node cap; which
  AXURL values tell a page)
- `KitEffectInferenceTests` (what `KitEffectInference` finds: page code pressing Send/Delete/Place order/Post/Deactivate account
  and not code that only reads, "Order history" or a class name; scripts removing files outside the scratch folder, find -delete,
  trash, curl -X DELETE, mail, git push, npm publish, gh comment, osascript send, and not scratch files, echo, comments or reads;
  screen steps' titles, menu items, drag onto Trash and ⌘⌫, not typed words, Bold or ⌘A; agent briefs; declared ∪ inferred and
  the high-impact subset for Kit Spec and format-1 commands; the rule and explanation recorded; the built-in Chrome kit and the
  spec's example kits have none; Settings › Kits' effects line and tooltip; a control's class, id or test id split into words,
  not a content class; an element clicked or submitted, directly or through a variable, named from its start (`.send`, not
  `.feed-post`, `.send-code` or one only read); backslash continuations and heredocs (osascript, sh <<-END, not cat); mktemp, /tmp and $TMPDIR files
  as scratch; brief verbs in every form, not "messages")
- `KitHighImpactApprovalTests` (a high-impact kit command asks on the approval card: exact payload with hidden characters shown,
  no Always allow (typed "always allow" is this once), allow runs exactly the shown inputs, one action-log entry without the
  inputs, the next run asks again; a command without such effects runs with no card and its own entry; a secret input masked
  on the card (by name and by Kit Spec format) yet run as given; "Don't allow" runs nothing and tells the Elf plainly; files
  changed after the card refused even after a new passing check; the runner refuses without the approval or with other inputs or
  files; a kit repair never runs one; a background task parks, is saved as carrying it out before it runs, and runs exactly the
  parked inputs once allowed; a background run doesn't park a secret input; secret names word by word (pin only whole, pin-code
  or pin_number); an approval for another command refused; the refusal says it wasn't run and not to retry it that way;
  undeclared inputs neither on the card nor in a parked request; a run refused before it started logged as not performed)
- `KitCommandRunnerTests` (`aPageCommandsPersonalNumbersAreHiddenInWhatTheElfReadsButNotInTheResultItself`: output and summary hidden, the
  fence and `standardOutput` intact; `aFailedPageCommandsPersonalNumbersAreHiddenWhileTheSettingIsOn`: the failure reason, fenced;
  `aScreenOrPageCommandStartingIsToldButATerminalCommandIsNot`: the start hook (06.B8) fires for screen and page commands only;
  `aKitsListingAndACommandsOutputCountAsWebContent`: a run and a kit's listing mark the turn `.web`, the
  tool's own refusal doesn't, a failed check's reason does;
  real `/bin/sh` scripts in a temp Kits folder: inputs in the environment and the last line as the result,
  a plain environment with the run's token and only the command's inputs, a failure's reason from the failing step first, the
  session's count of acting steps in a done, stopped or failed result, the timeout,
  Stop (nothing it started left running; every process a script started found), missing inputs / unrun kinds / unknown commands start
  nothing, screen commands need the step service, the action-log entry
  and run counts; the runner's own gate (screen and page commands refused with action mode off unless the user's button started them,
  a screen command without Accessibility for anyone, a refused run neither counted nor logged); the `kit` tool: a run reported in a
  line, listing a kit, missing inputs, unknown kits and commands, action mode for screen, agent and chained commands, a failure
  without the screen agent, a command's job as a screen-agent hand-over; an unchecked kit checked before its first use with one
  chat note — and refused without an auditor, by the runner too —, but never reviewed for a command (or another kit's chain step)
  that action mode keeps from starting, a changed file needing a new check, a failed check never run or re-reviewed, chains in order
  with `{input}` values and stopping at the first failure, never a chain in a chain, an unreadable `runs:` line refusing the chain,
  turned-off kits hidden; a run reported for the reply's card while running and when done; a page command's or declared output's
  whole result for the Elf, cut at 20,000 characters; `aFailedChecksReasonIsFencedWhereverItReachesTheElf`,
  `aLongCheckReasonKeepsItsFenceClosed`, `theActivityCardShowsAFailedRunWithoutTheFence`, `aFailedChecksCardShowsTheReasonWithoutTheFence`,
  `aFailedChainStepsCardShowsItsWordsWithoutTheFence`, `aScreenCommandHandedOverPassesItsFailureFenced`: the check's reason and a failed
  run's words fenced for the Elf (once, closed), plain on the card, and fenced in a hand-over's context)
- `KitCommandSaverTests` (`aSavedCommandsFailedTrialReachesTheElfFenced`, `aFailedSavesCardShowsTheReasonWithoutTheFence`,
  `aSaveScreenStepsCardShowsItsReasonWithoutTheFence`, `elfhubsOwnCompletenessAdviceReachesTheElfPlain`: a failed trial and a refused
  save's words fenced for the Elf and plain on the card; elfhub's own completeness advice not fenced, a second run's words fenced;
  `aSecondSaveIntoTheSameKitWaitsForTheFirst`, `savesWaitingForAKitGoInTheOrderTheyCameAndAStoppedOneWritesNothing`: one save into
  a kit at a time, the second writing nothing until the first is put back, waiting saves going in the order they came, a stopped
  waiting save writing nothing and the next ones still saved, the kit free after and no backup left;
  `puttingASaveBackTouchesOnlyItsCommandTheKitFileAndTheCheck`: a refused save puts back only its command, KIT.md and the check's
  record (the record from before the save, which doesn't vouch for the user's edit), keeping the user's edit to another command,
  and its backup is removed; `aRefusedSaveThatCouldntBePutBackTellsTheElfSo`: a put-back that fails ends the usual reason with
  elfhub's own sentence, never the error's words (no path); `aSaveThatCantBeWrittenTellsTheElfInElfhubsOwnWords`: a save whose
  backup can't be made says elfhub's fixed sentence and writes nothing;
  `aSaveThatWaitedForANewKitThatWasPutBackMakesItUnderItsName`: a kit made again after the one it waited for was put back keeps
  the Elf's name for it; `aSaveThatJoinsARunningCheckIsNeverReportedSavedForFilesThatWerentChecked`,
  `aSaveWhoseKitChangedWhileItWasCheckedIsNotReportedSaved`, `aTrialRunThatChangesTheKitsFilesIsNotKept`: a save is kept only when
  the kit's trust allows running with the files on disk after the check and after the trial run;
  `aCommandBackupHoldsOnlyTheCommandTheKitFileAndTheCheck`: a command's backup holds KIT.md, .audit.json and that command's files,
  not .versions/; `aRecordedScriptTheUserEditedIsHandWrittenAndOnlyGetsANote`: a recorded script the user edited (its marker
  comment still there) is no longer the Elf's, and a repair only notes what worked by hand, keeping the edit, and the code still
  isn't the Elf's; `saveCommandInABackgroundTaskNeverReplacesHandWrittenCode`: save_command in a background task is refused over an
  imported kit's hand-written code, replaces it in the user's turn, and from then on the code is the Elf's and a task may replace
  it; `saveScreenStepsInABackgroundTaskNeverReplacesHandWrittenCode`: saveScreenSteps with a task's origin is refused over a
  hand-written screen command of the same name and allowed with a turn's;
  `aNoteWaitingBehindAnElfsSaveNeverWritesTheOldCodeBackOrMarksIt`: a note that read hand-written code while save_command waited
  to replace it with the Elf's (behind a gated check) is refused, the Elf's code staying as written and marked;
  `aBackgroundSaveNeverDeletesCodeBesideACommandFileThatDoesntParse`: a folder with run.js beside a COMMAND.md that doesn't parse
  counts as a command, so a task's save_command is refused and run.js kept; `aMarkThatCantBeReadCountsAsHandWritten`: a mark of
  the wrong type (run counts kept) or a .stats.json that isn't JSON reads as hand-written; `aSaveThatIsPutBackLeavesTheMarkAsItWas`:
  a refused save leaves the code and its mark as they were; `aCommandThatFailedPartWayIsNotedNotReplacedByItsTail`: an Elf's
  recorded command whose script acted before failing, done by hand from where it stopped — even after opening the app first —,
  gets a note and keeps its script; hand steps are the whole job when the script acted on nothing or they start by opening an
  address; a failure of the Mac's state — an app not in front, a locked screen, a hard line — is neither rewritten nor noted;
  `aCommandDoneByHandFromItsAddressIsRewrittenEvenAfterItsScriptActed`: a hand run that starts by opening the address rewrites
  the Elf's command though its script had acted; `aFailureOfTheMacsStateLeavesAHandWrittenCommandAsItWas`: a locked screen leaves
  a hand-written command's script and COMMAND.md untouched, no note)
- `KitRepairTests` (`aRepairsInstructionFencesWhatWasWrong`: a repair's problem reaches the Elf only inside a fence;
  `aRepairsInstructionNamesTheKitAndCommandBySlug`: save_command is told the kit and command slugs, the user still reads names;
  `aHandWrittenCommandIsNeverQueuedForABackgroundRepair`: the queue and fix_command refuse a hand-written page command until its
  code carries the Elf's mark; `aHandWrittenCommandTheUserSaidWasWrongStillCountsAsAFailedRun`: fix_command on a hand-written page
  command is refused but counts a failed run, and a hand-written screen command still gets the kind's answer;
  `aRepairThatWasNotQueuedIsAskedForAgainLater`: an automatic repair the start closure didn't queue isn't marked, so it's asked for
  again; `onlyAnAutomaticRepairIsHeldBackAtASpendLimit`: `KitRepairQueue.isHeldBackAtSpendLimit`, never one the user asked for)
- `KitPageCodeRunnerTests` (`aSaveNeverTrialRunsACommandThatSends`: a page command pressing Send kept after its check with no trial
  run, its effects declared, its first run refused without the card's yes; `anOutlinesPersonalNumbersAreHiddenWhileTheSettingIsOn`: the outline and title, only while the switch is on;
  `theFirstOutlineOfATurnSaysHowToWriteAPageCommandAndSaveCommandNoLongerDoes`;
  `theExtensionCountsAsConnectedOnlyWhileABrowserIsConnected`;
  `aCutOutlineLosesItsPartialLastLineSoASplitNumberCantShowThrough`: a cut outline's partial last line is dropped;
  `aPageOutlineCountsAsWebContent`: an inspect_page outline marks the turn `.web`, a refused address doesn't;
  a fake channel: kit sites with subdomains but not lookalikes, `page:` inputs URL-encoded and only web addresses, which browser,
  the result's text; code sent with its inputs, host and time to the tab in front on a kit site; nothing sent for another site,
  a private site or app, no sites, no browser, a window the extension can't see, or user scripts off (naming
  chrome/allow-user-scripts); a browser behind brought forward and the page opened first; a page off the kit's sites never opened; a
  redirect off the site timing out; the extension's reasons passed on; Stop; cancelling the task stops a run waiting for its page
  (after one pause), a run whose code is running and an inspection waiting for its page, each as stopped, not failed;
  a stopped or cancelled run's late tab closed only when it had an id; stop handlers taken back; a result dropped when the page it
  reports moved off the kit's sites, onto a private one, or isn't said (never the code's fault); no code for an extension older than
  1.11.0 (the fake's default is that version), and no outline for 1.10.0
  (`anExtensionWhoseOutlineMayHoldAFieldsTextIsToldToReloadForInspectPage`); through `KitCommandRunner` with the kit's check
  (an unchecked kit's code never sent) and run counts; run.js on disk; page rules of the check; `save_command`'s page or site; the chrome
  kit's allow-user-scripts by DOM id; inspecting: the page opened and its outline returned without running code, never a private
  website before or after, the extension's reason passed on, inspect_page opening only a page the Elf was led to or on a kit's site;
  this Mac and its network: never opened by inspect_page (even when the user or a kit names it), a page command or `inspectPage`, nor
  an opened page that moved there outlined, while the user's own tab there is; every form of such a host refused (IP literals in any
  base or shortened, percent-escaped or full-width, IPv6, public raw addresses, one-word and local names) while public names run;
  whole lists: item counts, the incomplete warning, the whole-page run's field and time, how its load ended (`wholePageLoad`:
  complete, endless, cut short; nil for a run that didn't ask and from an older extension), an older extension told to reload, a
  save refused when the whole page returns more, and one whose counts agree recording `completeListCodeSHA256` only when the load
  was complete or not reported (cut short or endless: kept with `wholePageNotLoadedNote`, nothing recorded), while one cut short
  that returned more is still refused (`aSecondRunWhoseLoadWasCutShortButReturnedMoreStillRefusesTheSave`); repairs: held until the
  request is answered and never twice, the instruction with the code, fix_command queuing and counting the wrong answer, an
  incomplete list repaired only while learning is on; only the code's own failures repaired (never a page whose password fields
  couldn't be read); an unfinished list load making the run incomplete and the save refused; loaders needing 1.6.0; the chrome kit's
  reload-extension; background tabs: a command's page opened in the background and closed after, in front with the reason on the
  card without a page / with an older extension (1.6.0, 1.7.0) / with several profiles, a connection given a moment to say its
  version, a tab that lands elsewhere closed with nothing run, a stopped run's tab still closed (also one stopped or cancelled while
  its tab was opening, once the tab comes), a list loaded out of sight checked once shown apart and the lesson kept (shown apart
  from then on, never with the browser brought forward, or background confirmed; a re-save forgets it), a shown run out of sight too
  teaching nothing, a failed shown run or one that got fewer leaving the background's result, a list unfinished out of sight not
  repaired and the Elf told why, `show_page` (one run in the small window in front with the browser, the user's app brought back
  after, nothing learnt; only a real true; an extension older than 1.9.0 told to reload with nothing opened), a save checked out of
  sight refused as unknowable, an earlier "needsFront" read as nothing with the run counts kept, the completeness check and
  inspect_page's load_all shown apart, an inspected address in a background tab; `raiseIsTriedOnlyAfterTheHelperFellShort`: the
  shown-apart run's small window lifted only after a background run with the visibility helper stopped short, before its code runs
  and only when the extension said where the window went; `aFullListWithTheHelperIsLearnedAsWorksInBackground`: a lesson from before
  the helper tried in the background with it, two background runs that agree and no window when every list loaded its page's count,
  the kit's sites sent with openTab, one run once background confirmed, a page without a count still compared, an older extension
  still shown apart, and `listCountVerdict`; `aMisreadPageCountIsNeverLearntAsWorksInBackground`: more loaded than the page shows is
  unknown, two background runs that disagree compared shown apart, code that may not run twice learns nothing;
  `anOldLessonWhoseHelperRunCantTellIsComparedShownApart`; `aFailedRunHadTheHelperOnlyWhenTheExtensionSaidSo`: no lift and the lesson
  learnt without the helper;
  `aShortListWithTheHelperStillOffersShowPage`: 20 of 31 with the helper, the small window lifted and still out of sight, the Elf
  told to offer show_page with nothing repaired or learnt, and needsShowingEvenWithTheHelper when shown got more;
  `oldLessonsStillDecode`: raw values unchanged and where each lesson sends the page)
- `KitPageWindowRaiserTests` (`aHalfCoveredWindowCountsAsCovered`: more than half by the union of the windows in front, overlaps
  counted once; `onlyOtherAppsOrdinaryWindowsInFrontOfTheSmallWindowCountAsAboveIt`: menus, panels and the browser's own windows left
  out, the browser's window matched by its frame within a few points; `theSmallWindowIsFoundByItsTitleAsWellAsItsFrameAndNeverGuessed`:
  title and frame, frame alone only when titles can't be read and one window matches, never one of several;
  `raisingNeverActivatesTheBrowser`, with a fake app in front and window list: AXRaise on that one window only when another app is in
  front and other apps cover it, nothing raised while the browser is in front, the app in front is unknown, only its own windows cover
  it, it's in sight or off screen, and nothing but those reads and AXRaise asked of the Mac)
- `KitToolOfferTests` (`aPlainTurnOffersOnlyTheseTools`: learning on, action mode off, no extension → kit, save_command, fix_command,
  schedule, remember, forget, look_at_screen; `toolDefinitionsForAPlainTurnFitTheirBudget`: half the 83d3d6c sizes; one test per
  gate row: kit with a kit in use, inspect_page with action mode and the extension, saving tools with learning on or the user's own
  ask (negation and clauses), only a kit repair in the background, schedule in the foreground, remember and forget with notes on,
  look_at_screen as before; the kit hint only with a saving tool and ≤ 600 characters; the same tools in every round of a turn;
  `saveAsGetsTheSaverOnlyWhenTheSavingToolsAreOffered`: hand_to_screen_agent's save_as saves only with the saving tools (learning off
  and no ask, or a background task that isn't a repair, get the reason instead); `aSaveAsWithLearningOffAndNoAskIsNotSavedAndSaysWhy`;
  `askingToSaveSomethingAsAKitCountsAsAsking`)
- `KitRecordingTests` (learning on by default and the switch read; the save reminder only while learning is on and for 2 steps or more;
  save_screen_steps' sub-tasks by number, in order, joined, refused when unfinished; the prompt's wording per setting; a clicked name
  that is an input's value found by that input; screen steps as kit steps — double, right and held-key clicks, hovers, drags onto an
  element or by an offset, a role-and-name control recorded with `--near X,Y` (start only, never a drop; a slider still by `--by`), a
  window spot for an unnamed control —, scrolls dropped; each pointer step written as an `elfhub act` line that parses; an imported kit
  improved with its KIT.md untouched and the change noted; a hand-written command keeping its script and its latest three runs by hand
  as notes the screen agent reads; a recording written as a screen command — typed values as inputs and never in the script, an input
  in an address, open-app and page checks between apps; nothing or an unrepeatable step not written; addresses lose queries; save_as
  read; which kit — the Elf's for its site or app, never a built-in, a new one by site or app, a named kit found by its slug or its
  name's slug before a new one; saving into a new Elf-made kit, a failed check restoring the kit exactly or removing a new one, earlier
  versions kept out of the check, built-in kits never changed; a finished hand-over's steps saved, an unfinished one's not; a repair
  rewriting a recorded command and never a built-in; save_command kept only when its first run works; the kits section's how-to;
  `steps` only on save_screen_steps and only as whole numbers from 1; a paste after a copy or cut, or of the user's own clipboard,
  never repeated, and a chosen paste without its clipboard write refused; only app switching left out (⌘` and F3 kept, a Dock menu
  item unrepeatable); a menu title holding typed text never literal; a row's, link's, cell's or text's name kept out beside its DOM
  id while a control's is written, its effect still in the draft)
- `KitRegistryTests` (the index keeping only kits elfhub could add; an entry pointing only at its own .kit; a registry kit added as
  official, trusted without a check, only its two files asked for; changed bytes, a wrong size, another version or a non-.kit refused
  with nothing written; a changed file ending the trust; an update replacing files, keeping run counts and staying official; an
  update keeping hidden files, links, Elf-change notes and a file too large to read (a .DS_Store not making a command the user's),
  its earlier folder trashed once; the record written with the files, a failed update changing nothing; a failed one-step swap
  falling back to two moves and never losing the kit, and one that stops part way putting the earlier folder back in the kit's
  empty place or beside the kit, never in staging; never taking the user's own kit's name; a .kit file never official; the daily
  update adding new kits and updating added ones, leaving a deleted kit and one named like the user's own alone, Add taking a kit
  off the deleted list, a command the user changed kept through two updates while the rest and a new command go in (and the kit
  then checked like any other); the merge's rules part by part
  (changed, added, deleted, dropped, new, like the user's own by slug or name, caught up with the new version, a first add); at
  most once a day, only with the switch on, a failed check still counted, a clock set back; versions by number, as semantic versions
  (1.1.0 after 1.0, 1.0.0 as 1.0, pre-releases, build metadata); Elfs leaving built-in and official kits; the section's labels and
  report sentences)
- `KitSpecRegistryTests` (the registry in Kit Spec's format: a `kit-registry` index read with each package at its path inside the
  registry, never a path out of it, another kit's file or a `url`; one bad entry left out alone in either format (a 0.2.0-format entry
  without a description or commands still read); a newer format version or neither format refused; a package refused when its
  kit.json disagrees with any field its entry copies (sets in any order agree; an entry with only the required fields; a 0.2.0-format
  package listed as Kit Spec); a Kit Spec kit added as official exactly as published, only the index and its package asked for; its
  update keeping a command the user changed; a 0.2.0-format official kit updated to Kit Spec only when its version goes up (1.0.0
  doesn't, 1.1.0 does) with nothing of the old format left; a format change keeping and listing the user's changed KIT.md and
  command while kit.json and the new commands load; an update a changed KIT.md wouldn't carry into held back by the downloaded
  package's format (a Kit Spec package listed in a 0.2.0-format index too), said once per version and not downloaded again; the merge comparing command.json names and putting back a deleted kit.json;
  Kit Spec's effects matching `KitEffect`)
- `KitAuditAndPackageTests` (suites `KitAuditTests`: what blocks a kit and what only goes to the review, a script naming elfhub's own
  data (its data folder, also in Python or AppleScript, a `com.elfhub.` id, a kit's records) or climbing three `/..` out of its kit
  (from `$ELFHUB_COMMAND_FOLDER` or the script's folder by any common `dirname`) blocked (once a line, beside "writes outside the kit")
  while its own kit's files, a file named like `npm.audit.json` and a description naming the folder aren't, a screen command using the
  act wrapper's paths blocked while running `"$ELFHUB_ACT"` where a command starts isn't, elfhub's built-in kits passing the automatic
  checks, a 4,000-character line of near misses of each checked in under a second, comment-looking lines scanned, descriptions left to
  the review, Markdown a script could run scanned, split commands joined, `sh -c` / `source` / screen steps outside a screen command
  blocked, a `source`, `sh -c`, eval or run of a downloaded file in backticks blocked as in `$( )` (also in a note or a string; a
  harmless command or a note's word in backticks not), a downloaded file run by a later line or another command blocked (data run
  through the kit's own script only worth a look), the verdict read from the review's JSON and never from an unclear answer, the
  review's file boundaries, a blocking finding failing without the model, nothing saved without a verdict (a caller that joins gets
  "could not check" too, without a review of its own; a review at a spend limit could not check, with the short reason as a sentence),
  links and
  non-text files failing, a line too long to check blocking without
  being matched, a kit too large to check failing before its files are scanned, a check joined while it runs passed on only for
  unchanged files (one review; files changed once or twice since are checked again, with `GatedReviewAnswers`), a command the shell
  starts after a `\` that doesn't run on read from its start (also after a here-document of any delimiter), a split command or extra
  readings (after `#|` or `\`) past the kit's allowance too long to check, elfhub's own files (a `.versions` that's a file too) never
  hiding a folder's files from the check, a built-in kit trusted only as shipped, built-ins turned off but never deleted;
  `KitPackageTests`: a .kit without run counts or check, an import renamed, marked third-party and needing a check, built-in names
  never taken, a forged check / files outside kit/ / climbing paths refused, a .elf isn't a .kit)
- `GatedReviewAnswers` (test doubles, not a suite: a kit check's model whose first review waits for `release()` or
  `release(answeringFirstWith:)`, counting reviews and saying while it waits; `GatedKitReview`, a `KitModelReviewer` whose first
  review waits for `answer(verdict:)` and later ones answer `laterVerdict` at once, every one with the reason `GatedKitReview.reason`;
  `yieldUntil`, at most 10,000 `Task.yield()` calls until a condition holds, no clock)
- `ExtensionBrowserPageSourceTests` (suites `ExtensionPageGeometryTests`: 100 % and 150 % zoom, non-zero origin;
  `ExtensionPageAddressMatchingTests`: fragment and host case ignored, another path / query / scheme or none differs, a long
  address compared as far as the extension sends it;
  `ExtensionPageMapBuilderTests`: role words, numbering, state words, frames, password without value, http(s) links only, 400 cap,
  truncated text alone isn't more elements, cuts, malformed; `ExtensionBrowserPageSourceTests` with a fake bridge and Mac: read through
  the connection, unavailable cases, the same refusals without asking the extension, private returned or pinged address, host
  mismatch, another page of the same host (a fragment alone is the same page), one unfocused connection, the focused connection of
  several; click lookup: frame, not scrolled, not on top, not found, role/name changed, stale map / closed connection / other app /
  other host or address, another or missing document token; `CompositeBrowserPageSourceTests`: extension when connected,
  Accessibility otherwise or on unavailable, never after a privacy refusal, clicks to the map's source)
- `BacklogFixesTests` (and `BacklogFixesSecondBatchTests`: small fixes from earlier reviews: renaming an Elf to one of its aliases drops
  that alias, only a real emoji counts as an Elf's emoji, a worker's task isn't repeated, old finished tasks are forgotten, option-click
  and option-drag ask first, more personal-number formats are hidden, a task stopped on a private site asks how to go on)
- `ChatGPTPlanTestSigningKey` (a helper, not a test: a throwaway RSA key that signs ID tokens and publishes them as a JWKS, shared by the
  sign-in and account tests)
- `ComputerUseHeldKeysReviewTests` (a click near something that keeps moving goes through when the model repeats it after a fresh
  screenshot, a small pop-up over the target counts as a change, the user's own keys aren't given elfhub's held keys, keys held around
  typing never slip past the password rules, the card names the real element, history keeps typed text only as a length)
- `ConsentPromptTimingTests` (a consent prompt asked during a step-by-step run is said while the run waits, right after what the reply
  has said so far; one whose card was already answered isn't said)
- `FullScreenOverlayTests` (the overlay is a non-activating panel that joins every Space as a full-screen auxiliary and never takes focus
  or clicks)
- `ModelProviderListTests` (Settings › Models in every layer: what's set up and in use, the "Add" grid grouped by where providers run, the
  ChatGPT plan as an option among the language model's Add a model choices, Ollama's downloads from its row, a cooling model's badge
  saying why and which model answers instead, rows built from what's saved; a saved speech or voice endpoint
  needs no key on this Mac or the user's network but does on the internet)
- `ModelEndpointAddressTests` (a pasted address is cleaned — quotes, spaces, no scheme, `/chat/completions` —; Anthropic and Gemini
  addresses keep their own shape and Gemini is cut only at `/models` in the path; private-network addresses get http; text that's only a
  query or fragment is empty; a bare host also tries `/v1`; the format guessed from the host; addresses told from other text; the host;
  connection problems explained in full; a 404 with the service's JSON message says it, an HTML or empty one points at the address; a
  missing Claude or Gemini key asks for the key, not the address; the user's own network told from this Mac and the internet; what a
  sheet's model lists add up to — models first, a rejected key
  over an empty list, `/v1` among empty lists, a 404 last)
- `AddSpeechEndpointDraftTests` (a pasted speech address is cleaned and idempotent; the speech model filter keeps order and never offers
  retired OpenAI models; presets prefill; a bare host also tries `/v1`; a key is optional on this Mac and the user's network, not the
  internet; detected models never choose one; a voice needs a voice name; typing the model; editing keeps the key; a typed key is saved
  once; a key chosen for one host is never used for another address and a chosen account of the right kind wins; the lookup decision;
  the speech key rule and the "on your network" label; a Whisper server on the network is configured without a key; for the sheet: each
  layer's slot and titles, "Replaces <endpoint>." only when adding over a set-up slot, requests use the typed key else the listing
  account's, the note when a saved key hides a typed one, what Save writes (cleaned address, trimmed names), a model the list lacks stays
  in the typed field, typing the model after a failed Continue drops an earlier address's list, only this Mac runs locally, and a
  cancelled lookup asks no further address)
- `AddLanguageModelSearchTests` (keys recognised by prefix, a Cursor / Grok Build key included; a one-line note for a subscription,
  matched as whole words, with the providers that work here before Custom URL; only chat models listed; Grok and Groq told apart; a
  pasted address or key offers to use it, and "x.ai" / "claude.ai" also list their provider or note; a generic `sk-` key asks for its
  provider over every choice; a typed key's note names its service when it isn't the address's; an empty search lists Custom URL first,
  then every choice; a custom endpoint starts text-only with tools)
- `ModelCapabilityCheckTests` (a model that answers, calls the tool and sees red passes everything; a tool or image error means "no", not a
  failure; a failed answer is thrown; only OpenAI-compatible models are checked; the image answer is read as a whole word; the square's
  colour is picked per check from six and only its name counts; probes get 4096 tokens and one cut off at the limit is inconclusive;
  stages come in order; a cancelled request ends the check instead of counting as "no")
- `AddLanguageModelDraftTests` (a custom address is cleaned, named after its host and given its format; Continue needs a host; a bare host
  lists at `/v1` and keeps the address that worked; a model already chosen is kept; a pasted known address opens its provider; the check
  sets capabilities unless the user did; Save needs a model and an address; editing opens on the model step and an unchanged saved model
  isn't checked, a changed one is; the user's name stops the automatic one; local presets take their address from the input; skipping the
  list moves to typing the model; Claude and Gemini addresses see images and the custom defaults return; a saved or picked API format
  survives an address edit; a Claude-format proxy on this Mac gets its key on the model step; which key field shows and which key is
  sent and saved on this Mac, the user's network and the internet; a typed key's note; a cloud provider moved to a proxy shows its
  address; an inconclusive capability keeps its value)
- `ScriptedLanguageModelProvider` (a helper, not a test: a language model that answers each request with the next scripted response and
  keeps every request it was sent)
- `ModelsSettingsTabTests` (the Models page's tabs in layer order with their titles; `initialTab` opens on the first layer that
  isn't ready, else the language model)
- `SettingsTextLengthTests` (the Settings text check: `SettingsTextScanner` — a helper, not a test — reads the app's Swift sources and
  finds the string literals in `SettingsToggleRow.detail`, `SettingsLabeledRow.detail`, `SettingsRowDetail.text`,
  `SettingsSection.caption` and `ModelLayerCard.subtitle`, skipping comments and decoding multi-line, raw and interpolated literals; its own
  cases (a toggle's detail and not its `info:`, multi-line/raw/`+`-joined literals with line numbers, interpolation as one word of twelve
  characters, both ternary branches, look-alike names); over the real sources: the scan finds the pages, no Settings text anywhere is over
  its limit
  (strict, no per-file allowance), every key of
  `limitsByComponentAndLabel` still has a scanned text (a renamed component fails), and every long explanation in
  `explanationsThatMustSurvive` is still a string literal of the app word for word; the Models page's short speech-recognition language
  line is at most 14 words for every provider and language; so are the General and Tools short lines: each safety mode's, each web search
  service's, the browser extension row's and the screen agent model's; and the Dictate pickers' and snippets' short lines; every measured
  Settings text is in the string catalog, and each translation there keeps to its English text's limit — a specifier counts like an
  interpolation, every plural variant is measured; the shipped languages translate every measured text; the row details built in code
  are found in the catalog and kept to 14 words in every language)
- `StringCatalogTests` (the string catalog check, with the helper `StringCatalogScanner` — not a test — which reads the catalogs and finds
  SwiftUI text literals, `String(localized:)` and `LocalizedStringResource` keys in the app's sources through `SettingsTextScanner`'s
  tokenizer: the scanner's own cases (plain strings, `+`-joined and `verbatim:` texts and `.keyboardShortcut` are not keys; specifiers
  normalize like interpolations); every key used in the sources is in `Localizable.xcstrings`, and every key the compiler recorded in
  the unit-test build's `.stringsdata` (read beside the test host, sources that are gone skipped) is there exactly, so a specifier that
  changed type fails; no entry is stale by those same compiler keys; no key starts or ends with a space; every entry has a comment;
  every translation and plural variant takes its key's arguments; English plural variants reach the built app (one/other, and a count
  through its substitution); no translatable text quotes, or says to say or type, a word a matcher compares (stop words, spoken and
  typed answers, the resume word, spoken verbs, and the examples English-only matchers read, quoted “ ”, " " or ‘ ’), and no
  translation quotes one; those examples come from the matchers' constants and pass them; the secret-field pill is a whole translated
  sentence per kind in every language; the hints name the matchers' own constants; the
  permission prompts are in `InfoPlist.xcstrings` word for word and the Services menu title in `ServicesMenu.xcstrings`; the App
  Intents' parameter summaries are in the catalog and every translation keeps their ${…} placeholders; every shipped language (`shippedTranslationLanguages`: es, hi) has
  every translatable key in all three catalogs, complete plural forms (one and other) wherever the English varies, an .lproj in the built
  app, and its plural forms read right at runtime)
- `StringCatalogScanner` (a helper, not a test: reads `Localizable.xcstrings` and the other catalogs, finds localized literals in the
  app's sources, reads the compiler's keys (the App Intents metadata's parameter summaries included), normalizes format specifiers and lists a format string's conversions; used by `StringCatalogTests` and
  `SettingsTextLengthTests`)
- `PseudoLanguageLayoutTests` (with the helper `Pseudolocalization`, which stretches English 1.4 times with accents and keeps format
  specifiers: Settings toggle and labeled rows' titles and details, a section's caption, `SettingsRowDetail`, a model layer card's
  subtitle, the approval card's words and the status pill's hint each make their view taller at a fixed width instead of being cut)
- `SettingsTextScanner` (a helper, not a test: the pure Swift-source reader `SettingsTextLengthTests` uses to find the Settings
  components' labelled string literals and decode them as Swift does)
- `elfhubTests` (the Xcode template's placeholder test)
