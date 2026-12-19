//
//  CompanionEventBus.swift
//  elfhub
//
//  A typed, in-process event channel between the turn pipeline (which knows
//  what happened) and the on-screen surfaces (which decide how to show it).
//  CompanionManager and ScreenActionCoordinator emit events; the overlay model
//  below subscribes. Keeping the overlay off CompanionManager's internals means
//  a future multi-step agent loop can drive the same pointer, annotations and
//  status pill just by emitting the same events.
//

import AppKit
import Combine
import Foundation

enum CompanionEvent {
    /// A new push-to-talk or chat turn began. Clears the previous turn's
    /// pointer; the Elf's marks stay up (the user may be asking about them)
    /// until this turn's own marks replace them. The frame is the
    /// primary-focus screen.
    case turnStarted(primaryFocusScreenFrame: CGRect?)
    case listeningStarted
    case processingStarted
    /// Push-to-talk was let go and its words are still being transcribed (a
    /// long upload can take a while); `processingStarted` follows once
    /// they're in.
    case transcribingStarted
    /// Text shown without being spoken (the voice is off): the reply so far,
    /// tags stripped. Always captioned — nothing else says it.
    case unspokenCaptionAvailable(String)
    /// The voice is saying `sentence`, `revealedCharacterCount` characters in
    /// (on a word boundary). Only sent while live captions are on.
    case spokenCaptionAdvanced(sentence: String, revealedCharacterCount: Int)
    /// A reply's pointer and marks, with what it asked of the marks already
    /// on screen (`ScreenMarkBoard` applies them).
    case guidancePlaced(pointer: PlacedPointer?, annotations: [PlacedAnnotation], markEdits: ScreenMarkEdits = .none)
    /// The page or window these marks were drawn on is gone (another app came
    /// forward, or their element disappeared): they come down.
    case screenMarksLeftTheirPage(markIdentifiers: [String])
    /// Marks whose element moved (the page scrolled): where each is drawn
    /// now, clipped to its window (`ScreenMarkAnchorTracker`, Show S3).
    case screenMarksFollowedTheirElements(placements: [String: ScreenMarkAnchorPlacement])
    case speechStarted
    case speechFinished
    /// A spoken reply's utterance opened: its marks wait for their sentences
    /// (`ScreenMarkTimeline`). Not sent for a reply with the voice off.
    case replySpeechOpened
    /// The voice is saying `sentence` (as spoken), `spokenFraction` (0…1) of
    /// the way through. Sent always, unlike the captions' event.
    case replySentenceSpoken(sentence: String, spokenFraction: Double)
    /// The utterance ended on its own (whether or not anything was said).
    case replySpeechEnded
    /// Speech was cut off (the user pressed push-to-talk or the Dictate key,
    /// Esc, a new reply): the Elf's pen pauses where it is.
    case replySpeechInterrupted
    /// The pointer moved to where an action is about to land.
    case actionPreviewed(PlacedPointer)
    /// The pointer an approval card showed is no longer needed (the card was
    /// answered). Hides only an action preview, never the Elf's own pointing.
    case actionPreviewDismissed
    case actionsStarted(summary: String)
    /// The screen changed hands: a side elf (by name) holds it, or nil for
    /// the main elf.
    case screenHolderChanged(elfName: String?)
    case actionsFinished
    case turnFinished
    /// The user pressed Esc or otherwise dismissed elfhub's marks.
    case allGuidanceDismissed
    /// A short instruction shown in the status pill (e.g. during onboarding).
    case hintRequested(String)
    /// The user is drawing on the screen while holding push-to-talk; every
    /// stroke so far, for the live trailing line.
    case userInkChanged([UserInkStroke])
    /// The shortcut was released, so drawing is done. The ink stays while
    /// elfhub answers, then fades like annotations do.
    case userInkFinished
    /// A reply started writing a notepad: a new, empty one replaces any
    /// notepad on screen. It stays until the user closes it — turns, Esc
    /// and the overlay's timers never touch it.
    case notepadOpened(title: String)
    /// The next line (markdown) of the open notepad, shown as elfhub starts
    /// the sentence about it.
    case notepadLineWritten(String)
    /// A spoken reply's checklist, table, chart or picture card opens on
    /// screen (`ScreenCardsController`), as the voice mentions it. It stays
    /// until the user closes it or presses Esc (`allGuidanceDismissed`);
    /// turns never touch it.
    case replyCardShownOnScreen(ScreenReplyCard)
    /// The screen agent began a run on the screen: cards on screen step
    /// aside (hidden, kept) so they're not in its way.
    case computerUseRunStarted
    /// The run ended: hidden cards come back where they were.
    case computerUseRunFinished
    /// Esc while cards on screen were all there was to stop: only cards
    /// close (`ScreenCardStack.closeCardsOnEscape`), nothing else is touched.
    case screenCardsDismissedOnEscape
    /// Everything heard so far in this take (push-to-talk or Dictate), shown
    /// under the pill's words as it's heard.
    case heardTextUpdated(String)
    /// The Dictate key is recording. `handsFreeStopHint` ("Tap Fn to stop.")
    /// once a quick tap made it hands-free; sent again when that happens.
    case dictationListening(handsFreeStopHint: String?)
    /// The take is over and its words are on their way ("Transcribing…",
    /// "Cleaning up…", "Typing…").
    case dictationWorking(label: String)
    /// The take is done. A message ("Typed into Notes.", "That's a
    /// password field, so it wasn't typed.") stays briefly; nil hides the pill now.
    case dictationFinished(resultMessage: String?)
    /// A turn waits on an approval card (ElfEffectApprovalGate): who asks and
    /// what, never the payload. The card itself is in the chat.
    case effectApprovalWaiting(summary: String)
    /// No card waits any more (answered, or its turn stopped).
    case effectApprovalAnswered
    /// Hands-free mode went on or off. Sent only by `HandsFreeSession`'s
    /// state, so the pill and the menu bar glyph show it the whole time
    /// it's on.
    case handsFreeModeChanged(isOn: Bool)
}

@MainActor
final class CompanionEventBus {
    private let eventSubject = PassthroughSubject<CompanionEvent, Never>()

    var events: AnyPublisher<CompanionEvent, Never> {
        eventSubject.eraseToAnyPublisher()
    }

    func emit(_ event: CompanionEvent) {
        eventSubject.send(event)
    }
}

// MARK: - Overlay Model

/// What the status pill at the top of the screen is showing. A small status
/// only: what the Elf says goes in the caption panel (live captions), never
/// in the pill.
enum CompanionStatusPillPhase: Equatable {
    case hidden
    case listening
    case thinking
    /// Push-to-talk's words are still being transcribed.
    case transcribing
    case acting(summary: String)
    case hint(String)
    /// The Dictate key is recording, to type into the field the user is in.
    case dictating(handsFreeStopHint: String?)
    /// A Dictate take's words are being transcribed, cleaned up or typed.
    case dictationWorking(String)
    /// A turn waits for the user's answer on an approval card in elfhub.
    case waitingForApproval(String)
    /// Hands-free mode is on and nothing else is showing: the microphone is
    /// open, listening for a sentence.
    case handsFree
}

/// The heard text under the pill's label: the newest words may still change as
/// more audio arrives, so they're shown dimmer. Pure, so it can be tested.
enum HeardTextDisplay {
    static let unsettledWordCount = 6
    /// Only the end is shown; the pill is one or two lines.
    static let maximumShownCharacterCount = 160

    struct SplitText: Equatable {
        let settledText: String
        let unsettledText: String
    }

    static func split(_ heardText: String, unsettledWordCount: Int = HeardTextDisplay.unsettledWordCount) -> SplitText {
        var shownText = heardText.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if shownText.count > maximumShownCharacterCount {
            shownText = "…" + shownText.suffix(maximumShownCharacterCount)
        }
        let words = shownText.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard words.count > unsettledWordCount else {
            return SplitText(settledText: "", unsettledText: shownText)
        }
        let settledWords = words.dropLast(unsettledWordCount)
        let unsettledWords = words.suffix(unsettledWordCount)
        return SplitText(
            settledText: settledWords.joined(separator: " ") + " ",
            unsettledText: unsettledWords.joined(separator: " ")
        )
    }
}

/// State for every overlay window: the pointer, annotations and status pill.
/// Turns events into state and owns all the "how long does this stay on
/// screen" rules, so views stay declarative.
@MainActor
final class ScreenGuidanceOverlayModel: ObservableObject {
    /// What the turn, a dictation or a hint shows in the pill. The pill itself
    /// shows `statusPillPhase`, which is this — or hands-free's own line when
    /// this is hidden and the mode is on.
    @Published private var turnStatusPillPhase: CompanionStatusPillPhase = .hidden
    /// Hands-free mode is on (only `handsFreeModeChanged` sets it). While it
    /// is, the pill never hides: it shows the mode when nothing else, and its
    /// listening dot beside anything else (`CompanionStatusPillView`).
    @Published private(set) var isHandsFreeModeOn = false

    /// What the status pill shows.
    var statusPillPhase: CompanionStatusPillPhase {
        Self.shownStatusPillPhase(turnStatusPillPhase: turnStatusPillPhase, isHandsFreeModeOn: isHandsFreeModeOn)
    }

    /// Pure: hands-free fills the pill whenever the turn leaves it empty.
    static func shownStatusPillPhase(turnStatusPillPhase: CompanionStatusPillPhase, isHandsFreeModeOn: Bool) -> CompanionStatusPillPhase {
        guard turnStatusPillPhase == .hidden, isHandsFreeModeOn else { return turnStatusPillPhase }
        return .handsFree
    }
    /// The screen the pill appears on (AppKit global frame).
    @Published private(set) var statusPillScreenFrame: CGRect?
    @Published private(set) var activePointer: PlacedPointer?
    /// The Elf's marks as drawn now. They last until their page changes,
    /// Esc, or a next reply's marks replace them (`markBoard`).
    @Published private(set) var activeAnnotations: [PlacedAnnotation] = []
    /// The marks on screen, by name, as placed.
    private var markBoard = ScreenMarkBoard()
    /// How far each mark of a spoken reply is drawn (Show S2).
    private var markTimeline = ScreenMarkTimeline()
    /// Where marks that follow their element are drawn now, by name (Show S3).
    private var markPlacements: [String: ScreenMarkAnchorPlacement] = [:]
    /// Finishes a paused pen if nothing else does first.
    private var pausedPenFinishTask: Task<Void, Never>?
    /// Reduce Motion, read when the pen would move.
    private let isReduceMotionEnabled: () -> Bool
    /// The marks as placed (before following their element), for whoever
    /// names them to the Elf or watches their page.
    var marksOnBoard: [PlacedAnnotation] { markBoard.marks }
    /// What the user drew while holding push-to-talk.
    @Published private(set) var activeUserInkStrokes: [UserInkStroke] = []
    /// Live microphone level for the listening dot.
    @Published private(set) var audioPowerLevel: CGFloat = 0
    /// What the caption panel shows; nil hides it. Shown on the pill's screen.
    @Published private(set) var liveCaptionTranscript: LiveCaptionTranscript?
    /// What's been heard in this take, shown in the pill while listening or
    /// dictating; empty otherwise.
    @Published private(set) var heardText: String = ""

    /// True while the pointer or any annotation is on screen. Drives whether
    /// Esc is watched for dismissing them.
    var hasVisibleGuidance: Bool {
        activePointer != nil || !activeAnnotations.isEmpty || !activeUserInkStrokes.isEmpty
    }

    // MARK: Timing rules

    /// The pointer stays at least this long so the user can find it.
    private static let minimumPointerDisplaySeconds: TimeInterval = 3
    /// After speech ends, the pointer lingers this long.
    private static let pointerLingerAfterSpeechSeconds: TimeInterval = 1
    /// "Juniper is acting: clicking Save" when a side elf holds the screen.
    static func actingSummary(_ summary: String, screenHolderElfName: String?) -> String {
        guard let screenHolderElfName else { return summary }
        return String(localized: "\(screenHolderElfName) is acting: \(summary)", comment: "Status pill while a side Elf acts on screen.")
    }

    /// The user's ink stays this long after the reply, so it can be read
    /// beside the answer. (The Elf's own marks have no timer: they last.)
    private static let userInkLingerAfterSpeechSeconds: TimeInterval = 8
    /// How long a pen paused by an interruption waits for the next reply
    /// before finishing its marks. The Dictate key can stop the voice after
    /// the turn has ended, when no reply or turn end would follow.
    static let pausedPenFinishSeconds: TimeInterval = 5
    private static let pillLingerAfterTurnSeconds: TimeInterval = 2.5
    /// Captions of a spoken reply stay this long after the voice stops.
    private static let spokenCaptionLingerSeconds: TimeInterval = 4
    /// An unspoken reply stays long enough to read: a base plus time per
    /// character, capped.
    static func unspokenCaptionLingerSeconds(forCharacterCount characterCount: Int) -> TimeInterval {
        min(5 + Double(characterCount) * 0.05, 20)
    }
    private static let hintDisplaySeconds: TimeInterval = 8
    /// A dictation's result ("typed into Notes") stays this long.
    private static let dictationResultDisplaySeconds: TimeInterval = 3
    /// Heard text is shown at most this often, so a fast stream of partial
    /// transcripts doesn't redraw the pill on every one.
    static let heardTextMinimumUpdateSeconds: TimeInterval = 0.05
    /// Upper bound for the user's ink when no reply follows (e.g. nothing
    /// was heard); a normal reply hides it with the annotations instead.
    private static let userInkMaximumSecondsWithoutReply: TimeInterval = 20

    private var pointerPlacedDate: Date?
    /// Whether the pointer up now previews an action (it goes 0.8 s after
    /// acting ends) rather than pointing at something the Elf is talking
    /// about (that one follows the guidance rules, speech included).
    private var activePointerIsActionPreview = false
    private var isSpeaking = false
    private var isActing = false
    /// The side elf holding the screen, named in the pill while it acts.
    private var screenHolderElfName: String?
    private var isListening = false
    /// A Dictate take is recording or its words are on their way.
    private var isDictating = false
    /// A turn waits on an approval card: the pill stays until it's answered.
    private var isWaitingForApproval = false
    private var heardTextLastShownDate: Date?
    private var pendingHeardText: String?
    private var pendingHeardTextTask: Task<Void, Never>?
    private var pointerHideTask: Task<Void, Never>?
    private var userInkHideTask: Task<Void, Never>?
    private var statusPillHideTask: Task<Void, Never>?
    private var liveCaptionHideTask: Task<Void, Never>?
    private var eventSubscription: AnyCancellable?
    private var audioPowerLevelSubscription: AnyCancellable?

    /// Runs an action after a delay unless the returned task is cancelled
    /// first. Every hide goes through it.
    typealias DelayedActionScheduler = @MainActor (_ delaySeconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Task<Void, Never>
    private let scheduleDelayedAction: DelayedActionScheduler

    /// The real clock: sleep, then act unless cancelled meanwhile.
    static let sleepingScheduler: DelayedActionScheduler = { delaySeconds, action in
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            action()
        }
    }

    init(
        eventBus: CompanionEventBus,
        audioPowerLevelPublisher: AnyPublisher<CGFloat, Never>,
        // Tests pass one they fire by hand, so the timing rules are checked
        // without racing real timers.
        scheduleDelayedAction: @escaping DelayedActionScheduler = ScreenGuidanceOverlayModel.sleepingScheduler,
        isReduceMotionEnabled: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    ) {
        self.scheduleDelayedAction = scheduleDelayedAction
        self.isReduceMotionEnabled = isReduceMotionEnabled
        eventSubscription = eventBus.events
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                self?.handle(event)
            }
        audioPowerLevelSubscription = audioPowerLevelPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] powerLevel in
                self?.audioPowerLevel = powerLevel
            }
    }

    // MARK: Event handling

    private func handle(_ event: CompanionEvent) {
        switch event {
        case let .turnStarted(primaryFocusScreenFrame):
            cancelAllHideTasks()
            activePointer = nil
            activePointerIsActionPreview = false
            activeUserInkStrokes = []
            liveCaptionTranscript = nil
            isSpeaking = false
            isActing = false
            // A card still waiting keeps the pill: only its answer (or its turn
            // stopping) ends that, never another turn starting.
            statusPillScreenFrame = primaryFocusScreenFrame ?? Self.screenFrameContainingMouse()

        case .listeningStarted:
            isListening = true
            clearHeardText()
            statusPillHideTask?.cancel()
            turnStatusPillPhase = .listening

        case .processingStarted:
            isListening = false
            clearHeardText()
            // A chat turn sent while dictating doesn't take the pill.
            guard !isDictating else { return }
            statusPillHideTask?.cancel()
            if statusPillScreenFrame == nil {
                statusPillScreenFrame = Self.screenFrameContainingMouse()
            }
            turnStatusPillPhase = .thinking

        case .transcribingStarted:
            isListening = false
            clearHeardText()
            // A take being dictated keeps the pill; screen work keeps its own.
            guard !isDictating, !isActing else { return }
            statusPillHideTask?.cancel()
            if statusPillScreenFrame == nil {
                statusPillScreenFrame = Self.screenFrameContainingMouse()
            }
            turnStatusPillPhase = .transcribing

        case let .unspokenCaptionAvailable(caption):
            let trimmedCaption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedCaption.isEmpty, !isActing else { return }
            liveCaptionHideTask?.cancel()
            var transcript = liveCaptionTranscript ?? LiveCaptionTranscript()
            transcript.showUnspokenText(trimmedCaption)
            liveCaptionTranscript = transcript
            hideThinkingPill()
            if statusPillScreenFrame == nil {
                statusPillScreenFrame = Self.screenFrameContainingMouse()
            }

        case let .spokenCaptionAdvanced(sentence, revealedCharacterCount):
            guard !isActing else { return }
            liveCaptionHideTask?.cancel()
            var transcript = liveCaptionTranscript ?? LiveCaptionTranscript()
            transcript.advance(sentence: sentence, revealedCharacterCount: revealedCharacterCount)
            liveCaptionTranscript = transcript.isEmpty ? nil : transcript
            if statusPillScreenFrame == nil {
                statusPillScreenFrame = Self.screenFrameContainingMouse()
            }

        case let .guidancePlaced(pointer, annotations, markEdits):
            if let pointer {
                activePointer = pointer
                activePointerIsActionPreview = false
                pointerPlacedDate = Date()
            }
            let marksBefore = markBoard.marks
            if markBoard.apply(newMarks: annotations, edits: markEdits) {
                // Marks drawn now (new, or drawn again by name) follow the
                // reply's speech; restyled ones stay as drawn.
                let newlyDrawnMarks = markBoard.marks.filter { mark in !marksBefore.contains { $0.id == mark.id } }
                // A mark drawn again is where it was drawn, until its element moves.
                for newlyDrawnMark in newlyDrawnMarks {
                    markPlacements[newlyDrawnMark.markIdentifier ?? ""] = nil
                }
                markTimeline.marksPlaced(
                    newlyDrawnMarks.map { ($0.markIdentifier ?? "", $0.spokenCue) },
                    reduceMotion: isReduceMotionEnabled()
                )
                publishMarks()
            }
            if !isSpeaking {
                scheduleGuidanceHides()
            }

        case let .screenMarksLeftTheirPage(markIdentifiers):
            for markIdentifier in markIdentifiers {
                markTimeline.forget(markIdentifier: markIdentifier)
                markPlacements[markIdentifier] = nil
            }
            if markBoard.removeMarks(withIdentifiers: Set(markIdentifiers)) {
                publishMarks()
            }

        case let .screenMarksFollowedTheirElements(placements):
            let markIdentifiersOnBoard = Set(markBoard.marks.compactMap(\.markIdentifier))
            for (markIdentifier, placement) in placements where markIdentifiersOnBoard.contains(markIdentifier) {
                markPlacements[markIdentifier] = placement
            }
            publishMarks()

        case .replySpeechOpened:
            markTimeline.replySpeechOpened()
            publishMarks()

        case let .replySentenceSpoken(sentence, spokenFraction):
            markTimeline.sentenceSpoken(sentence, spokenFraction: spokenFraction, reduceMotion: isReduceMotionEnabled())
            publishMarks()

        case .replySpeechEnded:
            markTimeline.replySpeechEnded()
            publishMarks()

        case .replySpeechInterrupted:
            markTimeline.replySpeechInterrupted()
            if markTimeline.isPaused {
                pausedPenFinishTask?.cancel()
                pausedPenFinishTask = delayedTask(seconds: Self.pausedPenFinishSeconds) { [weak self] in
                    guard let self else { return }
                    self.markTimeline.finishPausedMarks()
                    self.publishMarks()
                }
            }

        case .speechStarted:
            isSpeaking = true
            pointerHideTask?.cancel()
            userInkHideTask?.cancel()
            statusPillHideTask?.cancel()
            liveCaptionHideTask?.cancel()
            // The Elf is talking: "thinking" is over. Its words go in the
            // caption panel (when captions are on), not the pill.
            hideThinkingPill()

        case .speechFinished:
            isSpeaking = false
            scheduleGuidanceHides()
            scheduleStatusPillHideIfIdle()
            scheduleLiveCaptionHide(afterSeconds: Self.spokenCaptionLingerSeconds)

        case let .actionPreviewed(pointer):
            pointerHideTask?.cancel()
            activePointer = pointer
            activePointerIsActionPreview = true
            pointerPlacedDate = Date()

        case let .actionsStarted(summary):
            isActing = true
            statusPillHideTask?.cancel()
            // While an Elf acts, the pill (with Esc to stop) is what matters.
            liveCaptionHideTask?.cancel()
            liveCaptionTranscript = nil
            if statusPillScreenFrame == nil {
                statusPillScreenFrame = Self.screenFrameContainingMouse()
            }
            turnStatusPillPhase = .acting(summary: Self.actingSummary(summary, screenHolderElfName: screenHolderElfName))

        case .actionPreviewDismissed:
            if activePointerIsActionPreview {
                pointerHideTask?.cancel()
                activePointer = nil
                activePointerIsActionPreview = false
            }

        case let .screenHolderChanged(elfName):
            screenHolderElfName = elfName

        case .actionsFinished:
            isActing = false
            if activePointerIsActionPreview {
                schedulePointerHide(afterSeconds: 0.8)
            } else if !isSpeaking {
                // The Elf pointed after the screen agent acted (the run ends
                // after its reply's guidance is placed). A hide that came due
                // while acting was skipped, so it's set again by the usual
                // rules; while the Elf speaks, speech ending sets it.
                schedulePointerHideByGuidanceRules()
            }
            scheduleStatusPillHideIfIdle()

        case .turnFinished:
            // A pen paused by an interruption finishes once the next turn ends.
            markTimeline.finishPausedMarks()
            publishMarks()
            isListening = false
            if !isSpeaking {
                scheduleGuidanceHides()
                // Nothing was spoken: leave the text up long enough to read.
                if let liveCaptionTranscript {
                    scheduleLiveCaptionHide(
                        afterSeconds: Self.unspokenCaptionLingerSeconds(forCharacterCount: liveCaptionTranscript.visibleText.count)
                    )
                }
            }
            scheduleStatusPillHideIfIdle()

        case .allGuidanceDismissed:
            cancelAllHideTasks()
            activePointer = nil
            activePointerIsActionPreview = false
            markBoard.removeAll()
            markTimeline.forgetEveryMark()
            markPlacements = [:]
            publishMarks()
            activeUserInkStrokes = []
            liveCaptionTranscript = nil
            if !isListening && !isDictating {
                turnStatusPillPhase = .hidden
            }

        case let .hintRequested(hintText):
            statusPillHideTask?.cancel()
            statusPillScreenFrame = Self.screenFrameContainingMouse()
            turnStatusPillPhase = .hint(hintText)
            statusPillHideTask = delayedTask(seconds: Self.hintDisplaySeconds) { [weak self] in
                guard let self, case .hint = self.turnStatusPillPhase else { return }
                self.turnStatusPillPhase = .hidden
            }

        case let .userInkChanged(userInkStrokes):
            userInkHideTask?.cancel()
            activeUserInkStrokes = userInkStrokes

        case .userInkFinished:
            userInkHideTask?.cancel()
            guard !activeUserInkStrokes.isEmpty else { return }
            userInkHideTask = delayedTask(seconds: Self.userInkMaximumSecondsWithoutReply) { [weak self] in
                self?.activeUserInkStrokes = []
            }

        case .notepadOpened, .notepadLineWritten:
            // The notepad has its own window (NotepadPanelManager).
            break

        case .replyCardShownOnScreen, .computerUseRunStarted, .computerUseRunFinished, .screenCardsDismissedOnEscape:
            // Cards on screen have their own windows (ScreenCardPanelManager).
            break

        case let .heardTextUpdated(text):
            guard isListening || isDictating else { return }
            showHeardTextThrottled(text)

        case let .dictationListening(handsFreeStopHint):
            if case .dictating = turnStatusPillPhase {
                // Became hands-free: same take, same heard text.
            } else {
                clearHeardText()
                if !isSpeaking && !isActing {
                    statusPillScreenFrame = Self.screenFrameContainingMouse()
                }
            }
            isDictating = true
            statusPillHideTask?.cancel()
            guard !isActing else { return }
            turnStatusPillPhase = .dictating(handsFreeStopHint: handsFreeStopHint)

        case let .dictationWorking(label):
            isDictating = true
            clearHeardText()
            statusPillHideTask?.cancel()
            guard !isActing else { return }
            turnStatusPillPhase = .dictationWorking(label)

        case let .dictationFinished(resultMessage):
            isDictating = false
            clearHeardText()
            statusPillHideTask?.cancel()
            guard !isActing, !isListening else { return }
            guard let resultMessage else {
                if !isSpeaking { turnStatusPillPhase = .hidden }
                return
            }
            turnStatusPillPhase = .hint(resultMessage)
            statusPillHideTask = delayedTask(seconds: Self.dictationResultDisplaySeconds) { [weak self] in
                guard let self, case .hint = self.turnStatusPillPhase else { return }
                self.turnStatusPillPhase = .hidden
            }

        case let .handsFreeModeChanged(isOn):
            isHandsFreeModeOn = isOn
            if isOn {
                // On a screen that exists now, whatever the last turn left.
                statusPillScreenFrame = Self.pillScreenFrame(
                    statusPillScreenFrame,
                    onCurrentScreens: NSScreen.screens.map(\.frame),
                    preferredScreenFrame: Self.screenFrameContainingMouse()
                )
            }

        case let .effectApprovalWaiting(summary):
            isWaitingForApproval = true
            statusPillHideTask?.cancel()
            // Screen work and a Dictate take keep their own pill; the card is still in the chat.
            guard !isActing, !isDictating else { return }
            if statusPillScreenFrame == nil {
                statusPillScreenFrame = Self.screenFrameContainingMouse()
            }
            turnStatusPillPhase = .waitingForApproval(summary)

        case .effectApprovalAnswered:
            isWaitingForApproval = false
            // The turn goes on (carrying it out, or saying it wasn't done).
            if case .waitingForApproval = turnStatusPillPhase {
                turnStatusPillPhase = .thinking
            }
        }
    }

    /// The displays changed (OverlayWindowManager): a pill on a screen that
    /// is gone moves to one that is there, so a pill that must show (while
    /// hands-free is on, always) is never drawn on no screen at all.
    func screensChanged(currentScreenFrames: [CGRect], preferredScreenFrame: CGRect?) {
        guard statusPillScreenFrame != nil || isHandsFreeModeOn else { return }
        statusPillScreenFrame = Self.pillScreenFrame(
            statusPillScreenFrame,
            onCurrentScreens: currentScreenFrames,
            preferredScreenFrame: preferredScreenFrame
        )
    }

    /// Pure: the current screen the pill's frame lies on (its frame now), or
    /// else the preferred screen (the one under the mouse), else the first.
    static func pillScreenFrame(_ pillScreenFrame: CGRect?, onCurrentScreens currentScreenFrames: [CGRect], preferredScreenFrame: CGRect?) -> CGRect? {
        if let pillScreenFrame,
           let screenStillThere = currentScreenFrames.first(where: { currentScreenFrame in
               currentScreenFrame == pillScreenFrame
                   || currentScreenFrame.contains(CGPoint(x: pillScreenFrame.midX, y: pillScreenFrame.midY))
                   || currentScreenFrame.origin == pillScreenFrame.origin
           }) {
            return screenStillThere
        }
        if let preferredScreenFrame, currentScreenFrames.contains(preferredScreenFrame) {
            return preferredScreenFrame
        }
        return currentScreenFrames.first ?? preferredScreenFrame
    }

    // MARK: Heard text

    private func showHeardTextThrottled(_ text: String) {
        let now = Date()
        let secondsSinceLastShown = heardTextLastShownDate.map { now.timeIntervalSince($0) } ?? .infinity
        if secondsSinceLastShown >= Self.heardTextMinimumUpdateSeconds && pendingHeardTextTask == nil {
            heardText = text
            heardTextLastShownDate = now
            return
        }
        // Too soon: show the newest text when the interval is up.
        pendingHeardText = text
        guard pendingHeardTextTask == nil else { return }
        let remainingSeconds = max(0, Self.heardTextMinimumUpdateSeconds - secondsSinceLastShown)
        pendingHeardTextTask = delayedTask(seconds: remainingSeconds) { [weak self] in
            guard let self else { return }
            self.pendingHeardTextTask = nil
            guard let pendingHeardText = self.pendingHeardText else { return }
            self.pendingHeardText = nil
            guard self.isListening || self.isDictating else { return }
            self.heardText = pendingHeardText
            self.heardTextLastShownDate = Date()
        }
    }

    private func clearHeardText() {
        pendingHeardTextTask?.cancel()
        pendingHeardTextTask = nil
        pendingHeardText = nil
        heardTextLastShownDate = nil
        heardText = ""
    }

    // MARK: Hide scheduling

    private func scheduleGuidanceHides() {
        schedulePointerHideByGuidanceRules()

        // The user's ink goes a while after the reply is done. The Elf's
        // marks have no timer: they last until their page changes, Esc,
        // or the next reply's marks replace them.
        if !activeUserInkStrokes.isEmpty {
            userInkHideTask?.cancel()
            userInkHideTask = delayedTask(seconds: Self.userInkLingerAfterSpeechSeconds) { [weak self] in
                self?.activeUserInkStrokes = []
            }
        }
    }

    // MARK: Marks

    /// The board's marks as they're drawn now: how far the pen has drawn
    /// each one. Published only when something changed.
    private func publishMarks() {
        let marksAsDrawn = markBoard.marks.map { mark in
            var markAsDrawn = mark
            markAsDrawn.drawProgress = markTimeline.drawProgress(ofMarkIdentifier: mark.markIdentifier ?? "")
            // A mark that follows its element is drawn where the element is
            // now, and only inside its window.
            if let markIdentifier = mark.markIdentifier, let placement = markPlacements[markIdentifier] {
                markAsDrawn.shape = ScreenMarkAnchorMath.translated(mark.shape, by: placement.offset)
                markAsDrawn.clipFrame = placement.clipFrame
                if let followedDisplayFrame = placement.displayFrame {
                    markAsDrawn.displayFrame = followedDisplayFrame
                }
            }
            return markAsDrawn
        }
        guard marksAsDrawn != activeAnnotations else { return }
        activeAnnotations = marksAsDrawn
    }

    /// At least the minimum display time since it was placed, and a moment after speech.
    private func schedulePointerHideByGuidanceRules() {
        let secondsSincePointerPlaced = pointerPlacedDate.map { Date().timeIntervalSince($0) } ?? 0
        let remainingMinimumDisplaySeconds = max(0, Self.minimumPointerDisplaySeconds - secondsSincePointerPlaced)
        schedulePointerHide(afterSeconds: max(remainingMinimumDisplaySeconds, Self.pointerLingerAfterSpeechSeconds))
    }

    private func schedulePointerHide(afterSeconds delaySeconds: TimeInterval) {
        pointerHideTask?.cancel()
        guard activePointer != nil else { return }
        pointerHideTask = delayedTask(seconds: delaySeconds) { [weak self] in
            guard let self, !self.isActing else { return }
            self.activePointer = nil
        }
    }

    private func scheduleStatusPillHideIfIdle() {
        guard !isSpeaking, !isActing, !isListening, !isDictating, !isWaitingForApproval else { return }
        statusPillHideTask?.cancel()
        statusPillHideTask = delayedTask(seconds: Self.pillLingerAfterTurnSeconds) { [weak self] in
            guard let self, !self.isSpeaking, !self.isActing, !self.isListening, !self.isDictating, !self.isWaitingForApproval else { return }
            self.turnStatusPillPhase = .hidden
        }
    }

    private func cancelAllHideTasks() {
        pointerHideTask?.cancel()
        userInkHideTask?.cancel()
        statusPillHideTask?.cancel()
        liveCaptionHideTask?.cancel()
    }

    /// Thinking ends when the Elf starts answering; listening and acting
    /// keep their pill.
    private func hideThinkingPill() {
        if turnStatusPillPhase == .thinking || turnStatusPillPhase == .transcribing {
            statusPillHideTask?.cancel()
            turnStatusPillPhase = .hidden
        }
    }

    private func scheduleLiveCaptionHide(afterSeconds delaySeconds: TimeInterval) {
        liveCaptionHideTask?.cancel()
        guard liveCaptionTranscript != nil else { return }
        liveCaptionHideTask = delayedTask(seconds: delaySeconds) { [weak self] in
            guard let self, !self.isSpeaking else { return }
            self.liveCaptionTranscript = nil
        }
    }

    private func delayedTask(seconds: TimeInterval, perform action: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        scheduleDelayedAction(seconds, action)
    }

    /// The screen under the mouse right now. Read once when a turn starts to
    /// pick where the pill appears — never tracked continuously.
    private static func screenFrameContainingMouse() -> CGRect? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouseLocation) }?.frame ?? NSScreen.main?.frame
    }
}
