//
//  ComputerUseSession.swift
//  elfhub
//
//  One multi-step run on the user's screen: a screen agent's sub-task
//  ("open settings and turn on dark mode"). The agent loop hands it each
//  model round's screen calls; it carries them out in order and answers
//  every call:
//   - a step that can't be done (refused, failed) stops the round there,
//     and the calls after it are answered "Not executed" (the toolset's rule);
//   - a round that acted or waited ends with one fresh screenshot of the
//     same display, taken once the screen has settled, plus whether
//     anything visibly changed;
//   - the user saying no, Esc, touching the mouse or keyboard, or a step
//     that's theirs to do (a password, or the Mac asleep or locked) ends
//     the run at once — no more model rounds;
//   - ComputerUseLoopGuard's stop (the step budget, time, failures in a
//     row, waiting too long) is written into the last step's result, which
//     tells the screen agent to take no more steps and call report_back;
//   - read_page answers with the whole browser page as text: it acts on
//     nothing, so it asks no consent, takes no screenshot, and a round that
//     only read the page uses no step;
//   - click_element finds element N of the latest read_page list again
//     (scrolled into view when needed) and is then an ordinary click on its
//     centre, through the same path as the model's own clicks — one step.
//  Consent, previews and the actual events are ScreenActionCoordinator's
//  (through ComputerUseLiveScreen); this type only sequences them, so it is
//  tested against a pretend screen.
//

import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os

/// How a run ended early.
enum ComputerUseRunEnding: Equatable {
    /// The model gets one more round to say what it did, with no more steps.
    case summarize(reason: String)
    /// Stop now, without asking the model again; the reason (when there is
    /// one) is said to the user.
    case stopNow(spokenReason: String?)
}

struct ComputerUseStepResult {
    /// One result per screen call, in the order they were made.
    var resultBlocks: [LanguageModelContentBlock]
    var ending: ComputerUseRunEnding?
    /// A step was held for a check: the round that checks it thinks at
    /// high effort (ElfAgentLoop appends the change).
    var heldAStepForCheck = false
}

/// What has the keyboard while a pointer step's password field is the
/// user's turn: the app, the web page's host in it, and whether the focused
/// field is a secure one — never what any field holds.
struct ComputerUseUsersTurnFocus: Equatable {
    var applicationBundleIdentifier: String?
    var applicationName: String?
    var webPageHost: String?
    var focusedFieldIsSecure: Bool
    /// Accessibility answered for the focused element (false: nothing can
    /// be told from it, so the turn keeps waiting).
    var focusedElementIsReadable = true
}

/// How a pointer step's password field becomes the user's turn (pure).
enum ComputerUseUsersTurnRules {
    /// The hand-over reasons that mean a password field (Accessibility's
    /// secure text field, or Secure Event Input).
    static func isAPasswordFieldsUsersStep(reason: String) -> Bool {
        reason.hasPrefix("that's a password field") || reason.hasPrefix("secure keyboard entry is on right now")
    }

    /// What the user's turn asks them to enter, when a pointer step's
    /// hand-over is a secret field's: a password field, or one the browser
    /// outline called secret (a one-time code, card, identity number, bank
    /// details). Nil for any other hand-over (the run ends there).
    static func secretFieldKindWords(forUsersStepReason reason: String) -> String? {
        secretField(forUsersStepReason: reason).map(BrowserStepRules.usersTurnKindWords)
    }

    /// The same, as the kind of secret field (the pill words it in the app's language).
    static func secretField(forUsersStepReason reason: String) -> BrowserLaneSensitiveField? {
        if isAPasswordFieldsUsersStep(reason: reason) { return .password }
        return [BrowserLaneSensitiveField.oneTimeCode, .card, .identityNumber, .bankAccount].first { sensitiveField in
            reason == BrowserStepRules.sensitiveFieldUsersStepReason(sensitiveField)
        }
    }

    /// Moved on: in the same app, another web page, or the user went into
    /// a secure field and has left it. Another app in front (a password
    /// manager) is still the user's turn, and so is a focus that tells
    /// nothing about the page: one Accessibility can't read, or one outside
    /// a web page while the turn began on one (the address bar, an
    /// extension's popup, a non-web page).
    static func hasMovedOn(start: ComputerUseUsersTurnFocus, now: ComputerUseUsersTurnFocus, secureFieldWasFocusedDuringTheTurn: Bool) -> Bool {
        guard now.focusedElementIsReadable else { return false }
        guard now.applicationBundleIdentifier == start.applicationBundleIdentifier else { return false }
        if start.webPageHost != nil && now.webPageHost == nil { return false }
        if now.webPageHost != start.webPageHost { return true }
        return secureFieldWasFocusedDuringTheTurn && !now.focusedFieldIsSecure
    }
}

/// One action done on the screen, told as it's performed.
struct PerformedComputerUseStep: Equatable {
    /// "click “Export”": for the Elf's report and the history.
    var historyDescription: String
    /// "click “Export” (button) in Numbers (example.com) ×2": for the
    /// screen agent's audit record.
    var recordLine: String
}

/// Runs a model round's screen calls (the agent loop's view of a run).
@MainActor
protocol ComputerUseStepExecutor: AnyObject {
    var hasEnded: Bool { get }
    func runStep(_ toolCalls: [LanguageModelToolCall]) async -> ComputerUseStepResult
    /// The same, a call at a time as the reply arrives.
    func beginRound()
    func runCallInCurrentRound(_ toolCall: LanguageModelToolCall) async
    /// `looksAtTheScreen` false skips the fresh screenshot after acting, for
    /// a round no model round follows (the run ended with a report).
    func finishRound(looksAtTheScreen: Bool) async -> ComputerUseStepResult
    /// The model was just asked again (its prompt cache used): waits from
    /// now send `keepAlive` every 270 s of waiting (nil: never).
    func modelRequestWasSent(keepingPromptCacheWarmWith keepAlive: (@MainActor () async -> Void)?)
}

/// The screen a run works on: capturing it and acting on it.
@MainActor
protocol ComputerUseScreen: AnyObject {
    /// Now, on the clock waits and the prompt cache's age are measured by.
    var now: Date { get }
    /// Throws ComputerUseScreenUnavailableError, and returns nothing, when
    /// the screen can't be used (asleep, locked, another user) before the
    /// capture or after it: a locked screen is never captured, and a picture
    /// taken as it went away is never sent or recorded.
    func captureScreen() async throws -> CompanionScreenCapture
    /// After acting: waits until the screen stops changing, then captures it
    /// (ComputerUseScreenUnavailableError as for captureScreen).
    func captureScreenAfterSettling(previousCapture: CompanionScreenCapture) async throws -> CompanionScreenCapture
    /// ComputerUseScreenUnavailableError as for captureScreen.
    func captureZoomedRegion(_ regionInScreenshotPixels: CGRect, of capture: CompanionScreenCapture) async throws -> Data
    /// Carries out one step: its outcome, its receipt when it fired, and how
    /// long an approval card waited for the user (for every outcome).
    func perform(_ action: CompanionScreenAction, on capture: CompanionScreenCapture, stepDescription: String) async -> ComputerUseStepPerformance
    /// The same, with what the high-impact check needs (a screen that
    /// doesn't hold steps forwards to `perform`).
    func perform(_ action: CompanionScreenAction, on capture: CompanionScreenCapture, stepDescription: String, highImpactContext: ComputerUseHighImpactContext) async -> ComputerUseStepPerformance
    func pointerLocationInScreenshotPixels(on capture: CompanionScreenCapture) -> CGPoint?
    func wait(seconds: Double) async throws
    /// The window in front's controls, as text to send beside this
    /// screenshot (AccessibilitySnapshotFormatter), or nil.
    func describeInterface(on capture: CompanionScreenCapture) async -> String?
    /// Whether the part of the screen around this point changed a lot since
    /// `capture` was taken (false when that can't be told).
    func targetRegionChanged(since capture: CompanionScreenCapture, aroundScreenshotPixel screenshotPixel: CGPoint) async -> Bool
    /// Why the screen can't be used right now (asleep, locked, another
    /// user), or nil — checked before read_page and before a capture only
    /// the trace wants.
    func currentScreenUnavailability() -> ComputerUseScreenUnavailability?
    /// The whole page in the browser in front (read_page), or why not.
    func readBrowserPage() async -> BrowserPageReading
    /// click_element: element `elementNumber` of `pageMap` found again on
    /// the page, scrolled into view first when it's outside it.
    func browserPageElementFrameAfterBringingIntoView(elementNumber: Int, in pageMap: BrowserPageMap) async -> BrowserPageElementFrameLookup
    /// The display `capture` shows, in Core Graphics global coordinates
    /// (top-left origin), to turn a page element's frame into its pixels.
    func coreGraphicsDisplayBounds(of capture: CompanionScreenCapture) -> CGRect
    /// The Elf's tool context the run works for, so a terminal line or a
    /// protected save can ask on the approval card in its name (A2). A
    /// screen that never acts for real ignores it.
    func useForApprovalCards(_ toolContext: ElfToolContext)
    /// The text of the window in front, for wait_until: the page's in a
    /// browser (through the extension), else the window's controls' titles
    /// and values (never a password field's); nil when it can't be read.
    /// Only checked against, never sent to the model.
    func currentWindowText() async -> String?
    /// find_control: the controls of the whole window in front matching
    /// `text`, as fenced text with the points to click on `capture`, or why
    /// the window isn't read (a browser, a private app, Secure Event Input).
    func findControls(matching text: String, on capture: CompanionScreenCapture) async -> ComputerUseScreenTextReading
    /// read_window_text: the window in front's text, fenced and masked, or why not.
    func readWindowText() async -> ComputerUseScreenTextReading
    /// choose_menu_item, before its step: why `path` can't be chosen in the
    /// front app's menu bar (with the titles that are there), or nil to go
    /// ahead (found, or the menu bar couldn't be read: the step then fails).
    func menuPathRefusal(for path: [String]) async -> (text: String, listsScreenText: Bool)?
    /// The display the latest screenshot is of (a run follows its app's
    /// window); nil when this screen doesn't follow.
    var currentDisplayIdentifier: CGDirectDisplayID? { get }
    /// The control an id names in the latest controls list (press_control,
    /// set_text), or nil when it isn't in that list.
    func registeredElement(for identifier: String) -> AccessibilityRegisteredElement?
    /// Why read_clipboard is refused right now (a browser, elfhub's window,
    /// a private app, Secure Event Input), or nil.
    func clipboardReadRefusal() -> String?
    /// While the user is speaking or typing to the run (ScreenAgentSteering),
    /// its next call waits for their words; returns how long it waited.
    func waitWhileTheUserAddressesTheRun() async -> TimeInterval
    /// The apps the user set below full, for the screen agent's first and
    /// resume messages (AppAccessLevelStore.screenAgentPromptLine); nil when
    /// none is.
    var appAccessLevelsLine: String? { get }
    /// The extension and Accessibility for browser steps; nil where there
    /// are none. Whether they're offered is decided at the sub-task's start.
    var browserStepLane: BrowserStepLane? { get }
    /// One action-log entry for a browser step that ended before the gate
    /// (and for browser_outline, which only reads).
    func recordBrowserStepInActionLog(_ entry: ComputerUseAuditEntry)
    /// Why browser_click can't be done in this browser at its level
    /// (Settings), asked before the extension scrolls anything; nil when it may.
    func appAccessLevelRefusalForBrowserClick(inBrowser browserBundleIdentifier: String?) -> String?
    /// A secret field is the user's turn: shows its words with a Continue
    /// button until `endUsersTurn`; `usersTurnWasContinued` is true once
    /// the user pressed it. `resumesTheRun` (moved on, Continue, "go on"):
    /// the user's own keys and clicks during it aren't a takeover.
    func beginUsersTurn(text: String) -> UUID
    func usersTurnWasContinued(_ turnIdentifier: UUID) -> Bool
    func endUsersTurn(_ turnIdentifier: UUID, resumesTheRun: Bool)
    /// A wait between looks during the user's turn, which leaves the pill
    /// saying whose turn it is (`wait` shows "waiting …").
    func waitDuringTheUsersTurn(seconds: Double) async throws
    /// The focused element's app, page and whether it's a secure field, for
    /// a pointer step's user's turn; nil when it can't be told.
    func usersTurnFocus() async -> ComputerUseUsersTurnFocus?
    /// The latest browser outline's controls, for the pointer steps' gate
    /// (WebPageControlFacts): kept until the next outline, past the user's turn.
    func noteWebPageControlFacts(_ webPageControlFacts: WebPageControlFacts)
    /// browser_click's pointer click through the gate, which runs
    /// `recheckAfterAsking` (the element found and hit-tested again) after
    /// any card it showed, and fires only when that returns nil.
    func performBrowserClick(
        _ action: CompanionScreenAction,
        on capture: CompanionScreenCapture,
        stepDescription: String,
        highImpactContext: ComputerUseHighImpactContext,
        recheckAfterAsking: @escaping @MainActor () async -> String?
    ) async -> ComputerUseStepPerformance
    /// browser_fill / browser_scroll_to through the gate
    /// (ScreenActionCoordinator), judged on the outline's element; the
    /// extension does it only once allowed.
    func performBrowserElementStep(
        _ action: CompanionScreenAction,
        target: BrowserElementStepTarget,
        on capture: CompanionScreenCapture,
        stepDescription: String,
        highImpactContext: ComputerUseHighImpactContext
    ) async -> ComputerUseStepPerformance
}

extension ComputerUseScreen {
    /// The clock waits are measured by (a test screen has its own).
    var now: Date { Date() }
    func useForApprovalCards(_ toolContext: ElfToolContext) {}
    func currentScreenUnavailability() -> ComputerUseScreenUnavailability? { nil }
    /// A screen whose text can't be read: wait_until is refused there.
    func currentWindowText() async -> String? { nil }
    func findControls(matching text: String, on capture: CompanionScreenCapture) async -> ComputerUseScreenTextReading {
        .notRead(reason: AccessibilityControlSearch.noWindowReason)
    }
    func readWindowText() async -> ComputerUseScreenTextReading {
        .notRead(reason: AccessibilityControlSearch.noWindowReason)
    }
    func menuPathRefusal(for path: [String]) async -> (text: String, listsScreenText: Bool)? { nil }
    var currentDisplayIdentifier: CGDirectDisplayID? { nil }
    func registeredElement(for identifier: String) -> AccessibilityRegisteredElement? { nil }
    func clipboardReadRefusal() -> String? { nil }
    func waitWhileTheUserAddressesTheRun() async -> TimeInterval { 0 }
    var appAccessLevelsLine: String? { nil }
    func perform(_ action: CompanionScreenAction, on capture: CompanionScreenCapture, stepDescription: String, highImpactContext: ComputerUseHighImpactContext) async -> ComputerUseStepPerformance {
        await perform(action, on: capture, stepDescription: stepDescription)
    }
    var browserStepLane: BrowserStepLane? { nil }
    func recordBrowserStepInActionLog(_ entry: ComputerUseAuditEntry) {}
    func appAccessLevelRefusalForBrowserClick(inBrowser browserBundleIdentifier: String?) -> String? { nil }
    func beginUsersTurn(text: String) -> UUID { UUID() }
    func usersTurnWasContinued(_ turnIdentifier: UUID) -> Bool { false }
    func endUsersTurn(_ turnIdentifier: UUID, resumesTheRun: Bool) {}
    func waitDuringTheUsersTurn(seconds: Double) async throws {
        try await wait(seconds: seconds)
    }
    func usersTurnFocus() async -> ComputerUseUsersTurnFocus? { nil }
    func noteWebPageControlFacts(_ webPageControlFacts: WebPageControlFacts) {}
    func performBrowserClick(
        _ action: CompanionScreenAction,
        on capture: CompanionScreenCapture,
        stepDescription: String,
        highImpactContext: ComputerUseHighImpactContext,
        recheckAfterAsking: @escaping @MainActor () async -> String?
    ) async -> ComputerUseStepPerformance {
        await perform(action, on: capture, stepDescription: stepDescription, highImpactContext: highImpactContext)
    }
    func performBrowserElementStep(
        _ action: CompanionScreenAction,
        target: BrowserElementStepTarget,
        on capture: CompanionScreenCapture,
        stepDescription: String,
        highImpactContext: ComputerUseHighImpactContext
    ) async -> ComputerUseStepPerformance {
        ComputerUseStepPerformance(
            outcome: .notPerformed(reason: BrowserStepRules.unavailableNowReason("this screen has no browser steps.")),
            approvalWaitSeconds: 0,
            askedForApproval: false
        )
    }
}

@MainActor
final class ComputerUseSession: ComputerUseStepExecutor {

    static let notExecutedAfterFailureText = "Not executed: an earlier computer action in this turn failed."
    static let notExecutedAfterHoldText = "Not executed: an earlier action in this turn was held for a check."
    /// A stop that landed while the step was being done: unlike "Not executed",
    /// the click may have landed or the text be half typed.
    static let stoppedWhileFiringResultText = "Stopped by the user while this step was being done: it may have happened. Look before doing it again."
    static let notExecutedAfterRunEndedText = "Not executed: this run on the screen has ended."
    /// The run trace's reason for a step that gave way to push-to-talk.
    static let gaveWayToTheUsersWordsTraceReason = "the user spoke to the run"
    /// Told to the model when the guard ends the run (in the last result and
    /// in the system prompt of its final round).
    static let runEndedInstruction = "this sub-task's steps are over: don't take any more. call report_back now with what you did, what's left, and what you found."

    private let screen: ComputerUseScreen
    private let coordinateConvention: ModelCoordinateConvention
    private var loopGuard: ComputerUseLoopGuard
    private(set) var latestCapture: CompanionScreenCapture
    private(set) var hasEnded = false
    /// How the run ended early, when it did.
    private(set) var ending: ComputerUseRunEnding?
    /// Whether any step tried to act on the screen (so the end of the run
    /// tidies up: the pointer goes back, the pill stops saying it's acting).
    private(set) var didTryToAct = false
    /// What it did on the screen, in order ("click “Export”"), for the
    /// conversation history — typed text only as its length.
    private(set) var performedStepDescriptions: [String] = []
    /// The same steps with the role, app and site each hit, for the audit
    /// record — typed text still only as its length.
    private(set) var performedStepRecordLines: [String] = []
    /// The step the run stopped at because the user said no or didn't
    /// answer the approval in time; nil when it ended any other way.
    private(set) var stepLeftWaitingForApproval: String?
    /// The step being done when the user's stop landed, so it may have
    /// happened (typed text only as its length); nil when no stop landed mid-step.
    private(set) var stepStoppedWhileFiring: String?
    /// Set when the run ended because the Mac slept, the screen locked or
    /// the user switched away (the ending is then the user's step).
    private(set) var screenUnavailabilityThatEndedTheRun: ComputerUseScreenUnavailability?
    /// The app each performed step worked in (nil when unknown), in order.
    /// The performed steps as a kit command could repeat them (KitRecording),
    /// typed text included — kept only in memory, for saving a command.
    private(set) var recordedKitSteps: [KitRecordedStep] = []
    /// The same, per performed step (`performedStepDescriptions`' order), so a save can name the steps that did the job.
    private(set) var recordedKitStepsByPerformedStep: [[KitRecordedStep]] = []
    /// Click targets held back as changed; the same click asked again after
    /// the fresh screenshot goes through (something there keeps moving —
    /// a video, a terminal — and the model has now seen it).
    private var clickTargetsHeldBackAsChanged: [CGPoint] = []
    /// Sends the latest round's request again with no output, to keep its
    /// prompt cache warm through a long wait; nil for providers that don't.
    private var promptCacheKeepAlive: (@MainActor () async -> Void)?
    /// When the cache was last used (the round's request or a keep-alive),
    /// on the screen's clock: steps and the model's reply count, not only
    /// waits. Nil once it has expired (a keep-alive would write it again).
    private var promptCacheLastUsedAt: Date?
    /// Why the run stopped without failing, so it can be carried on later
    /// (the user took over, an approval went unanswered); nil otherwise.
    private(set) var pauseReason: ScreenAgentPauseReason?
    /// The high-impact check's state for this sub-task (HighImpactStepCheck).
    struct HighImpactCheckState {
        var holdsSoFar = 0
        var heldAction: CompanionScreenAction?
        /// What the held step resolved to (its effect and target).
        var heldStep: HighImpactHeldStep?
        var agentFlaggedNextStep = false
    }
    private(set) var highImpactCheck = HighImpactCheckState()
    /// Whether the last finished round had a step that failed.
    private(set) var lastRoundHadFailure = false
    /// The page read_page read last, for a later step that names one of its
    /// elements; nil once a read fails (the page in front isn't that one).
    private(set) var latestBrowserPageMap: BrowserPageMap?
    /// Whether this sub-task offers browser steps: decided at its start
    /// (ScreenAgentRunner), never changed mid-run, so the tool list stays
    /// the same for the prompt cache.
    var offersBrowserSteps = false
    /// The latest browser_outline, for later browser steps that name its
    /// numbers; nil until one is read, and once its numbers are stale.
    private(set) var latestBrowserOutline: BrowserLaneNumberedOutline?
    /// Told about each step as it's performed, so the chat lists the run's
    /// steps live — and a run stopped with Esc still shows how far it got.
    var onStepPerformed: (PerformedComputerUseStep) -> Void = { _ in }
    /// Told the user's-turn words when a secret field waits for the user
    /// (the pill and the chat, under the live run).
    var onUsersTurn: (String) -> Void = { _ in }
    /// Told when screen text went back to the model (find_control,
    /// read_window_text, read_clipboard), so the turn counts as having read
    /// outside content.
    var onReadScreenText: () -> Void = {}
    /// The sub-task's clipboard: what the run put there (the only thing
    /// read_clipboard reads) and the user's, put back when it ends. Nil:
    /// read_clipboard is refused and nothing is saved.
    var clipboardKeeper: ComputerUseClipboardKeeper?
    /// The user's words to this run while it works (a foreground turn's;
    /// nil for background work). Words its model hasn't read yet hold the
    /// round's remaining calls for its next round.
    var steering: ScreenAgentSteering?
    /// Keeps the run's trace (Settings › "Record screen agent runs"); nil
    /// when recording is off, and then nothing extra is captured.
    private let traceRecorder: ComputerUseRunTraceRecorder?

    /// How long this run may go (Settings › Tools and capabilities when it started).
    var limits: ComputerUseRunLimits { loopGuard.limits }
    /// Steps taken so far (waits don't count), from the loop guard.
    var stepsTaken: Int { loopGuard.stepsTaken }
    /// What the whole request may spend — active time, waits, approval
    /// cards — shared with its other sub-tasks.
    var requestBudget: ComputerUseRequestBudget { loopGuard.requestBudget }

    /// Without a request budget, the run gets one of its own sized by `limits`.
    init(
        screen: ComputerUseScreen,
        firstCapture: CompanionScreenCapture,
        coordinateConvention: ModelCoordinateConvention,
        requestBudget: ComputerUseRequestBudget? = nil,
        limits: ComputerUseRunLimits = .current(),
        traceRecorder: ComputerUseRunTraceRecorder? = nil
    ) {
        self.traceRecorder = traceRecorder
        self.screen = screen
        self.latestCapture = firstCapture
        self.coordinateConvention = coordinateConvention
        self.loopGuard = ComputerUseLoopGuard(limits: limits, requestBudget: requestBudget)
    }

    func modelRequestWasSent(keepingPromptCacheWarmWith keepAlive: (@MainActor () async -> Void)?) {
        promptCacheKeepAlive = keepAlive
        promptCacheLastUsedAt = screen.now
    }

    /// Waits `seconds`, sending the keep-alive 270 s after the cache was
    /// last used (by the clock, so the steps and the model's reply before the
    /// wait count), while that is before the wait ends and the cache hasn't
    /// expired. Without one, a single wait as before. Esc stops it before
    /// and after each keep-alive.
    private func waitKeepingPromptCacheWarm(seconds: Double) async throws {
        guard let promptCacheKeepAlive else {
            try await screen.wait(seconds: seconds)
            return
        }
        let waitEndsAt = screen.now.addingTimeInterval(seconds)
        while let cacheLastUsedAt = promptCacheLastUsedAt {
            let keepAliveAt = cacheLastUsedAt.addingTimeInterval(PromptCacheKeepAlivePlanner.secondsBetweenKeepAlives)
            guard keepAliveAt < waitEndsAt else { break }
            let secondsUntilKeepAlive = keepAliveAt.timeIntervalSince(screen.now)
            if secondsUntilKeepAlive > 0 {
                try await screen.wait(seconds: secondsUntilKeepAlive)
            }
            try Task.checkCancellation()
            let keepAliveSentAt = screen.now
            guard keepAliveSentAt.timeIntervalSince(cacheLastUsedAt) < PromptCacheKeepAlivePlanner.cacheLifetimeSeconds else {
                // Already expired: the next round writes it, a keep-alive
                // would only pay for that write sooner.
                promptCacheLastUsedAt = nil
                break
            }
            await promptCacheKeepAlive()
            promptCacheLastUsedAt = keepAliveSentAt
            try Task.checkCancellation()
        }
        let secondsLeftToWait = waitEndsAt.timeIntervalSince(screen.now)
        if secondsLeftToWait > 0 {
            try await screen.wait(seconds: secondsLeftToWait)
        }
    }

    /// One model round's screen calls, in order: begin, each call, finish.
    func runStep(_ toolCalls: [LanguageModelToolCall]) async -> ComputerUseStepResult {
        beginRound()
        for toolCall in toolCalls {
            await runCallInCurrentRound(toolCall)
        }
        return await finishRound()
    }

    /// What one round has done so far. A round can be fed its calls one at
    /// a time while the model's reply is still arriving (each starts as
    /// soon as its call is complete), then finished once the reply is in.
    private struct RoundInProgress {
        var results: [(toolCall: LanguageModelToolCall, text: String, image: LanguageModelImage?, isError: Bool)] = []
        var performedActions: [CompanionScreenAction] = []
        var aStepFailed = false
        var ending: ComputerUseRunEnding?
        var needsFreshScreenshot = false
        /// It waited, and did nothing else (no acting, looking or zooming):
        /// such a round uses no step.
        var waited = false
        /// It read the page (read_page), or searched or read the window
        /// (find_control, read_window_text), which use no step either.
        var readThePage = false
        /// Anything but waiting or reading the page.
        var didSomethingOtherThanWait = false
        /// Its first performed action counted it as a step, so a round the
        /// user ends partway (Esc, a declined card, their step) still counts.
        var countedAsStep = false
        /// A step of it was held for a check (HighImpactStepCheck): the
        /// round's later calls wait, and a round that only held uses no
        /// step and isn't a failure. Its result gets the fresh screenshot,
        /// with the target marked.
        /// The user spoke to the run before one of its calls: that call and
        /// the rest wait for the next round, where the model reads their
        /// words first. Not a failure, and not a step of its own.
        var yieldedToTheUsersWords = false
        var heldStepForCheck: (resultIndex: Int, partlyRepeatedNote: String, effect: ConsentSensitiveEffect?, targetScreenshotPixel: CGPoint?, captureBeforeStep: CompanionScreenCapture)?
        var heldAStepForCheck: Bool { heldStepForCheck != nil }
        let stepNumber: Int
        /// This step's number in the whole request (every sub-task's steps),
        /// which the pill shows against the request's steps.
        let requestStepNumber: Int
        let fingerprintBeforeRound: ScreenshotFingerprint?
        /// The run had already ended when this round began: nothing runs.
        let runWasOverAtStart: Bool
        let startedAt = Date()
        var timeSpentActing: TimeInterval = 0
        /// The part of `timeSpentActing` an approval card waited for the user.
        var approvalWaitSeconds: TimeInterval = 0
    }

    private var roundInProgress: RoundInProgress?
    /// The current call's waits for the user's turn at a secret field: the
    /// user's time, like an approval card's, so not the run's active time.
    private var usersTurnSecondsInCurrentCall: TimeInterval = 0

    func beginRound() {
        roundInProgress = RoundInProgress(
            stepNumber: loopGuard.stepsTaken + 1,
            requestStepNumber: requestBudget.stepsUsed + 1,
            fingerprintBeforeRound: ScreenshotFingerprint(jpegData: latestCapture.imageData),
            runWasOverAtStart: hasEnded
        )
        traceRecorder?.beginRound()
    }

    /// Runs one call of the current round (after the ones before it).
    func runCallInCurrentRound(_ toolCall: LanguageModelToolCall) async {
        if roundInProgress == nil { beginRound() }
        guard var round = roundInProgress else { return }
        // This call's own time on the screen is active time; the waits it
        // made and approval cards waiting for the user aren't. Calls run one
        // after another (streamed ones are chained), so none is counted
        // twice, and the model's thinking between them never is.
        let callStartedAt = Date()
        var secondsWaitedInThisCall: TimeInterval = 0
        var approvalWaitSecondsInThisCall: TimeInterval = 0
        // Recording's own captures aren't the run's time either, so a run
        // recorded spends its budget as one that isn't.
        var traceCaptureSecondsInThisCall: TimeInterval = 0
        usersTurnSecondsInCurrentCall = 0
        defer {
            roundInProgress = round
            let elapsedSeconds = Date().timeIntervalSince(callStartedAt)
            requestBudget.recordActiveTime(seconds: elapsedSeconds - secondsWaitedInThisCall - approvalWaitSecondsInThisCall
                - traceCaptureSecondsInThisCall - usersTurnSecondsInCurrentCall)
        }
        if round.runWasOverAtStart {
            round.results.append((toolCall, Self.notExecutedAfterRunEndedText, nil, true))
            return
        }
        if round.aStepFailed {
            round.results.append((toolCall, Self.notExecutedAfterFailureText, nil, true))
            return
        }
        if round.heldAStepForCheck {
            round.results.append((toolCall, Self.notExecutedAfterHoldText, nil, true))
            return
        }
        if round.ending != nil || Task.isCancelled {
            round.ending = round.ending ?? .stopNow(spokenReason: nil)
            round.results.append((toolCall, Self.notExecutedAfterRunEndedText, nil, true))
            return
        }
        // The request's time limit holds within a round too, and for a
        // sub-task that starts after another used it up.
        if requestBudget.hasRunOutOfActiveTime {
            let timeLimitReason = requestBudget.outOfTimeReason
            round.ending = .summarize(reason: timeLimitReason)
            round.results.append((toolCall, Self.notExecutedAfterRunEndedText + " the run stopped because \(timeLimitReason). " + Self.runEndedInstruction, nil, true))
            return
        }
        // The user is speaking or typing to the run: the call waits for
        // their words. That time is theirs, like an approval card's.
        let secondsHeldForTheUsersWords = await screen.waitWhileTheUserAddressesTheRun()
        if secondsHeldForTheUsersWords > 0 {
            approvalWaitSecondsInThisCall += secondsHeldForTheUsersWords
            round.approvalWaitSeconds += secondsHeldForTheUsersWords
            requestBudget.recordApprovalWait(seconds: secondsHeldForTheUsersWords, askedForApproval: false)
        }
        if Task.isCancelled {
            round.ending = .stopNow(spokenReason: nil)
            round.results.append((toolCall, Self.notExecutedAfterRunEndedText, nil, true))
            return
        }
        // Words the model hasn't read: nothing more runs this round, so a
        // "don't" or "use Safari instead" is read before the next step.
        if round.yieldedToTheUsersWords || steering?.hasWordsTheModelHasNotRead == true {
            round.yieldedToTheUsersWords = true
            round.results.append((toolCall, ScreenAgentSteering.stepNotDoneForTheUsersWordsText, nil, true))
            return
        }

        let stepCommand = ComputerUseToolCallTranslator.command(
            for: toolCall,
            convention: coordinateConvention,
            sentImageSize: latestCapture.sentImageSize
        )
        switch stepCommand {
        case .wait, .waitUntil, .readPage, .findControl, .readWindowText, .readClipboard, .markHighImpact, .browserOutline:
            break
        default:
            round.didSomethingOtherThanWait = true
        }
        switch stepCommand {
        case let .refuse(reason):
            round.aStepFailed = true
            round.results.append((toolCall, "Error: " + reason, nil, true))
            // The call as the model named it ("wait", "left_click"): the
            // toolset's member, or perform_screen_action's action.
            // Both come from the model's own words, so they're kept short.
            let refusedCallName = toolCall.toolsetName != nil
                ? toolCall.toolName
                : (ElfToolArguments(argumentsJSON: toolCall.argumentsJSON).string("action") ?? toolCall.toolName)
            traceRecorder?.recordStep(
                kind: ComputerUseRunTraceStep.kind(ofCallNamed: refusedCallName),
                recordLine: String(refusedCallName.prefix(Self.maximumRefusedCallTraceCharacters)),
                outcome: .refused,
                outcomeReason: String(reason.prefix(Self.maximumRefusedCallTraceCharacters)),
                screenshotTheModelSaw: latestCapture,
                hasBeforeFrame: false,
                awaitsAfterFrame: false
            )

        case .screenshot:
            do {
                let displayBeforeLook = latestCapture.displayID
                latestCapture = try await screen.captureScreen()
                traceRecorder?.recordScreenshot(newCapture: latestCapture)
                let interfaceDescription = await screen.describeInterface(on: latestCapture)
                let movedNote = latestCapture.displayID != displayBeforeLook ? " " + ComputerUseDisplayChoice.movedToAnotherDisplayNote : ""
                round.results.append((toolCall, "the screen now." + movedNote + (interfaceDescription.map { "\n\n" + $0 } ?? ""), screenshotImage(of: latestCapture), false))
                round.needsFreshScreenshot = false
            } catch let screenUnavailableError as ComputerUseScreenUnavailableError {
                endRoundBecauseScreenIsUnavailable(screenUnavailableError.unavailability, for: toolCall, traceKind: .screenshot, traceRecordLine: "take a screenshot", round: &round)
            } catch {
                round.aStepFailed = true
                round.results.append((toolCall, "Error: couldn't take a screenshot (\(error.localizedDescription)).", nil, true))
            }

        case let .zoom(regionInScreenshotPixels):
            do {
                let zoomedImageData = try await screen.captureZoomedRegion(regionInScreenshotPixels, of: latestCapture)
                round.results.append((
                    toolCall,
                    "zoomed in. coordinates still refer to the full screenshot, not this zoomed image.",
                    LanguageModelImage(data: zoomedImageData, label: "zoomed-in part of the screen; keep using the full screenshot's coordinates"),
                    false
                ))
            } catch let screenUnavailableError as ComputerUseScreenUnavailableError {
                endRoundBecauseScreenIsUnavailable(
                    screenUnavailableError.unavailability,
                    for: toolCall,
                    traceKind: ComputerUseRunTraceStep.kind(ofCallNamed: "zoom"),
                    traceRecordLine: "zoom in",
                    round: &round
                )
            } catch {
                round.aStepFailed = true
                round.results.append((toolCall, "Error: couldn't zoom (\(error.localizedDescription)).", nil, true))
            }

        case let .wait(seconds):
            let waitRecordLine = "wait \(seconds.formatted()) seconds"
            if let waitRefusal = requestBudget.refusalForWait(seconds: seconds, now: Date()) {
                round.aStepFailed = true
                round.results.append((toolCall, "Error: " + waitRefusal, nil, true))
                traceRecorder?.recordStep(
                    kind: .wait,
                    recordLine: waitRecordLine,
                    outcome: .refused,
                    outcomeReason: waitRefusal,
                    screenshotTheModelSaw: latestCapture,
                    hasBeforeFrame: false,
                    awaitsAfterFrame: false
                )
                break
            }
            traceCaptureSecondsInThisCall += await takeTraceFrameForEarlierStepIfNeeded()
            let waitStartedAt = Date()
            // Recorded once the wait is over, with the before as it was now.
            func recordWaitStep(outcome: ComputerUseRunTraceStep.Outcome, outcomeReason: String? = nil, secondsWaited: Double) {
                traceRecorder?.recordStep(
                    kind: .wait,
                    recordLine: waitRecordLine,
                    outcome: outcome,
                    outcomeReason: outcomeReason,
                    secondsWaited: secondsWaited,
                    screenshotTheModelSaw: latestCapture,
                    hasBeforeFrame: true,
                    awaitsAfterFrame: outcome == .performed,
                    time: waitStartedAt
                )
            }
            do {
                try await waitKeepingPromptCacheWarm(seconds: seconds)
                // A finished wait counts as the time asked for.
                requestBudget.recordWait(seconds: seconds)
                secondsWaitedInThisCall = seconds
                round.results.append((toolCall, "waited \(seconds.formatted()) seconds.", nil, false))
                round.needsFreshScreenshot = true
                round.waited = true
                recordWaitStep(outcome: .performed, secondsWaited: seconds)
            } catch let screenUnavailableError as ComputerUseScreenUnavailableError {
                // The Mac slept or locked mid-wait: the user's step, with why.
                let secondsWaitedBeforeStopping = Date().timeIntervalSince(waitStartedAt)
                requestBudget.recordWait(seconds: secondsWaitedBeforeStopping)
                secondsWaitedInThisCall = secondsWaitedBeforeStopping
                let reason = screenUnavailableError.unavailability.reason
                screenUnavailabilityThatEndedTheRun = screenUnavailableError.unavailability
                round.ending = .stopNow(spokenReason: reason)
                round.results.append((toolCall, "Not executed: " + reason, nil, true))
                recordWaitStep(outcome: .usersStep, outcomeReason: reason, secondsWaited: secondsWaitedBeforeStopping)
            } catch {
                // Stopped partway (Esc): only the time that passed.
                let secondsWaitedBeforeStopping = Date().timeIntervalSince(waitStartedAt)
                requestBudget.recordWait(seconds: secondsWaitedBeforeStopping)
                secondsWaitedInThisCall = secondsWaitedBeforeStopping
                round.ending = .stopNow(spokenReason: nil)
                round.results.append((toolCall, Self.notExecutedAfterRunEndedText, nil, true))
                recordWaitStep(outcome: .stoppedByUser, secondsWaited: secondsWaitedBeforeStopping)
            }

        case let .waitUntil(text, untilGone, timeoutSeconds):
            let waitRecordLine = untilGone ? "wait until text is gone" : "wait until text appears"
            func recordWaitUntilStep(outcome: ComputerUseRunTraceStep.Outcome, outcomeReason: String? = nil, secondsWaited: Double) {
                traceRecorder?.recordStep(
                    kind: .wait,
                    recordLine: waitRecordLine,
                    outcome: outcome,
                    outcomeReason: outcomeReason,
                    secondsWaited: secondsWaited,
                    screenshotTheModelSaw: latestCapture,
                    hasBeforeFrame: false,
                    awaitsAfterFrame: false
                )
            }
            // The whole timeout must fit the request's waiting and deadline,
            // as a wait of that length would.
            if let waitRefusal = requestBudget.refusalForWait(seconds: timeoutSeconds, now: screen.now) {
                round.aStepFailed = true
                round.results.append((toolCall, "Error: " + waitRefusal, nil, true))
                recordWaitUntilStep(outcome: .refused, outcomeReason: waitRefusal, secondsWaited: 0)
                break
            }
            let waitOutcome = await waitUntilWindowText(contains: text, untilGone: untilGone, timeoutSeconds: timeoutSeconds)
            requestBudget.recordWait(seconds: waitOutcome.secondsWaited)
            secondsWaitedInThisCall = waitOutcome.secondsWaited
            let secondsText = "\(Int(waitOutcome.secondsWaited)) s"
            switch waitOutcome.ending {
            case .conditionMet:
                round.results.append((toolCall, (untilGone ? "gone after " : "appeared after ") + secondsText + ".", nil, false))
                round.needsFreshScreenshot = true
                round.waited = true
                recordWaitUntilStep(outcome: .performed, secondsWaited: waitOutcome.secondsWaited)
            case .timedOut:
                round.results.append((toolCall, (untilGone ? "still there after " : "still not there after ") + secondsText + ".", nil, false))
                round.needsFreshScreenshot = true
                round.waited = true
                recordWaitUntilStep(outcome: .performed, secondsWaited: waitOutcome.secondsWaited)
            case .unreadable:
                round.aStepFailed = true
                let unreadableReason = "the text of the window in front can't be read here; use wait with a number of seconds instead."
                round.results.append((toolCall, "Error: " + unreadableReason, nil, true))
                recordWaitUntilStep(outcome: .refused, outcomeReason: unreadableReason, secondsWaited: waitOutcome.secondsWaited)
            case let .screenUnavailable(unavailability):
                screenUnavailabilityThatEndedTheRun = unavailability
                round.ending = .stopNow(spokenReason: unavailability.reason)
                round.results.append((toolCall, "Not executed: " + unavailability.reason, nil, true))
                recordWaitUntilStep(outcome: .usersStep, outcomeReason: unavailability.reason, secondsWaited: waitOutcome.secondsWaited)
            case .stoppedByUser:
                round.ending = .stopNow(spokenReason: nil)
                round.results.append((toolCall, Self.notExecutedAfterRunEndedText, nil, true))
                recordWaitUntilStep(outcome: .stoppedByUser, secondsWaited: waitOutcome.secondsWaited)
            }

        case .readPage:
            // Asleep, locked or another user's: the page isn't read (it's
            // on the screen too); the user's step, as for a screenshot.
            if let screenUnavailability = screen.currentScreenUnavailability() {
                endRoundBecauseScreenIsUnavailable(screenUnavailability, for: toolCall, traceKind: .readPage, traceRecordLine: "page not read", round: &round)
                break
            }
            // The request's rounds of only reading the page are used up:
            // refused like a wait over the limit, as a failed step.
            guard requestBudget.pageReadOnlyRoundsLeft > 0 else {
                round.aStepFailed = true
                round.results.append((toolCall, "Error: " + BrowserPageReadingRules.noPageReadsLeftReason, nil, true))
                traceRecorder?.recordStep(
                    kind: .readPage,
                    recordLine: "page not read",
                    outcome: .refused,
                    outcomeReason: BrowserPageReadingRules.noPageReadsLeftReason,
                    screenshotTheModelSaw: latestCapture,
                    hasBeforeFrame: false,
                    awaitsAfterFrame: false
                )
                break
            }
            round.readThePage = true
            await readBrowserPage(for: toolCall, round: &round)

        case .findControl, .readWindowText, .readClipboard:
            // Asleep, locked or another user's: nothing is read (it's on the
            // screen too); the user's step, as for read_page.
            let traceRecordLine: String
            switch stepCommand {
            case .readWindowText: traceRecordLine = "read the window's text"
            case .readClipboard: traceRecordLine = "read the clipboard"
            default: traceRecordLine = "search the window"
            }
            if let screenUnavailability = screen.currentScreenUnavailability() {
                endRoundBecauseScreenIsUnavailable(screenUnavailability, for: toolCall, traceKind: .readPage, traceRecordLine: traceRecordLine, round: &round)
                break
            }
            // Rounds of only reading share read_page's cap for the request.
            guard requestBudget.pageReadOnlyRoundsLeft > 0 else {
                round.aStepFailed = true
                round.results.append((toolCall, "Error: " + Self.noReadingRoundsLeftReason, nil, true))
                traceRecorder?.recordStep(
                    kind: .readPage,
                    recordLine: traceRecordLine,
                    outcome: .refused,
                    outcomeReason: Self.noReadingRoundsLeftReason,
                    screenshotTheModelSaw: latestCapture,
                    hasBeforeFrame: false,
                    awaitsAfterFrame: false
                )
                break
            }
            round.readThePage = true
            let reading: ComputerUseScreenTextReading
            if case let .findControl(searchedText) = stepCommand {
                reading = await screen.findControls(matching: searchedText, on: latestCapture)
            } else if stepCommand == .readClipboard {
                // Never in a browser, elfhub's window, a private app or
                // under Secure Event Input, like the window's text.
                if let clipboardReadRefusal = screen.clipboardReadRefusal() {
                    reading = .notRead(reason: clipboardReadRefusal)
                } else {
                    reading = clipboardKeeper?.read(hidesPersonalNumbers: ScreenshotSensitiveContentMasker.isEnabled)
                        ?? .notRead(reason: ComputerUseClipboardRules.notTheRunsReason)
                }
            } else {
                reading = await screen.readWindowText()
            }
            switch reading {
            case let .read(readText):
                // Screen text is now in the conversation: the turn counts as
                // having read outside content (memory, schedules).
                onReadScreenText()
                round.results.append((toolCall, readText, nil, false))
                // The trace keeps that it read, never what.
                traceRecorder?.recordStep(
                    kind: .readPage,
                    recordLine: traceRecordLine,
                    outcome: .performed,
                    screenshotTheModelSaw: latestCapture,
                    hasBeforeFrame: false,
                    awaitsAfterFrame: false
                )
            case let .notRead(reason):
                round.results.append((toolCall, "not read: " + reason, nil, true))
                traceRecorder?.recordStep(
                    kind: .readPage,
                    recordLine: traceRecordLine,
                    outcome: .refused,
                    outcomeReason: reason,
                    screenshotTheModelSaw: latestCapture,
                    hasBeforeFrame: false,
                    awaitsAfterFrame: false
                )
            }

        case .markHighImpact:
            highImpactCheck.agentFlaggedNextStep = true
            round.results.append((toolCall, HighImpactStepCheck.markedResultText, nil, false))

        case .cursorPosition:
            let pointerText = screen.pointerLocationInScreenshotPixels(on: latestCapture).map { pointerPixel in
                let modelPoint = ScreenshotGeometry.modelCoordinate(
                    fromScreenshotPixel: pointerPixel,
                    convention: coordinateConvention,
                    sentImageSize: latestCapture.sentImageSize
                )
                return "[\(Int(modelPoint.x.rounded())), \(Int(modelPoint.y.rounded()))]"
            } ?? "the pointer isn't on this screen."
            round.results.append((toolCall, pointerText, nil, false))

        case let .act(action, repeatCount):
            // A menu path that isn't there (or is greyed out) is answered
            // without a step, with what is there.
            // Never while the screen is locked, asleep or another user's:
            // its menu titles aren't read then (the gate hands it over).
            if case let .chooseMenuItem(path) = action,
               screen.currentScreenUnavailability() == nil,
               let menuRefusal = await screen.menuPathRefusal(for: path) {
                round.aStepFailed = true
                round.results.append((toolCall, "Error: " + menuRefusal.text, nil, true))
                if menuRefusal.listsScreenText { onReadScreenText() }
                traceRecorder?.recordStep(
                    kind: .menuCommand,
                    recordLine: action.humanReadableDescription,
                    outcome: .refused,
                    outcomeReason: "not in the menu bar, or greyed out",
                    screenshotTheModelSaw: latestCapture,
                    hasBeforeFrame: false,
                    awaitsAfterFrame: false
                )
                break
            }
            // An element step names a control of the latest list; an id
            // that isn't there is answered without a step. A press carries
            // the listed title, so a changed control is told apart.
            var actionToPerform = action
            if let elementIdentifier = actionToPerform.elementIdentifier {
                guard let registeredElement = screen.registeredElement(for: elementIdentifier) else {
                    round.aStepFailed = true
                    round.results.append((toolCall, "Error: " + ScreenActionCoordinator.elementNotListedReason, nil, true))
                    traceRecorder?.recordStep(
                        kind: ComputerUseRunTraceStep.kind(of: action),
                        recordLine: ComputerUseRunTraceStep.recordLineWithoutTypedText(of: action),
                        outcome: .refused,
                        outcomeReason: "not in the latest controls list",
                        screenshotTheModelSaw: latestCapture,
                        hasBeforeFrame: false,
                        awaitsAfterFrame: false
                    )
                    break
                }
                if case let .pressElement(identifier, _) = actionToPerform {
                    actionToPerform = .pressElement(identifier: identifier, title: registeredElement.element.title)
                }
            }
            await performScreenAction(
                actionToPerform,
                repeatCount: repeatCount,
                on: latestCapture,
                actionDescription: actionToPerform.humanReadableDescription,
                for: toolCall,
                round: &round,
                approvalWaitSeconds: &approvalWaitSecondsInThisCall,
                traceCaptureSeconds: &traceCaptureSecondsInThisCall
            )

        case let .clickElement(elementNumber):
            await clickBrowserPageElement(
                number: elementNumber,
                for: toolCall,
                round: &round,
                approvalWaitSeconds: &approvalWaitSecondsInThisCall,
                traceCaptureSeconds: &traceCaptureSecondsInThisCall
            )

        case .browserOutline:
            let traceRecordLine = "read the page's outline"
            // Not offered: said so, without using up a round of only reading.
            guard offersBrowserSteps else {
                await readBrowserOutline(for: toolCall, round: &round)
                break
            }
            if let screenUnavailability = screen.currentScreenUnavailability() {
                endRoundBecauseScreenIsUnavailable(screenUnavailability, for: toolCall, traceKind: .readPage, traceRecordLine: traceRecordLine, round: &round)
                break
            }
            // Shares read_page's rounds of only reading.
            guard requestBudget.pageReadOnlyRoundsLeft > 0 else {
                round.aStepFailed = true
                round.results.append((toolCall, "Error: " + Self.noReadingRoundsLeftReason, nil, true))
                traceRecorder?.recordStep(
                    kind: .readPage,
                    recordLine: traceRecordLine,
                    outcome: .refused,
                    outcomeReason: Self.noReadingRoundsLeftReason,
                    screenshotTheModelSaw: latestCapture,
                    hasBeforeFrame: false,
                    awaitsAfterFrame: false
                )
                break
            }
            round.readThePage = true
            await readBrowserOutline(for: toolCall, round: &round)

        case let .browserClick(elementNumber):
            await clickBrowserOutlineElement(
                number: elementNumber,
                for: toolCall,
                round: &round,
                approvalWaitSeconds: &approvalWaitSecondsInThisCall,
                traceCaptureSeconds: &traceCaptureSecondsInThisCall
            )

        case let .browserFill(elementNumber, fillText):
            await fillOrScrollToBrowserOutlineElement(
                number: elementNumber,
                fillText: fillText,
                for: toolCall,
                round: &round,
                approvalWaitSeconds: &approvalWaitSecondsInThisCall,
                traceCaptureSeconds: &traceCaptureSecondsInThisCall
            )

        case let .browserScrollTo(elementNumber):
            await fillOrScrollToBrowserOutlineElement(
                number: elementNumber,
                fillText: nil,
                for: toolCall,
                round: &round,
                approvalWaitSeconds: &approvalWaitSecondsInThisCall,
                traceCaptureSeconds: &traceCaptureSecondsInThisCall
            )
        }
    }

    private enum WaitUntilEnding {
        case conditionMet
        case timedOut
        case unreadable
        case screenUnavailable(ComputerUseScreenUnavailability)
        case stoppedByUser
    }

    /// Checks the window's text at once, then about every second, until the
    /// text is there (or gone) or the timeout — by the clock, so slow checks
    /// count, and never past the request's deadline. The seconds that passed
    /// are what the request's waiting pool is charged.
    private func waitUntilWindowText(contains searchedText: String, untilGone: Bool, timeoutSeconds: Double) async -> (ending: WaitUntilEnding, secondsWaited: Double) {
        let waitStartedAt = screen.now
        var waitEndsAt = waitStartedAt.addingTimeInterval(timeoutSeconds)
        if let requestDeadline = requestBudget.deadline, requestDeadline < waitEndsAt {
            waitEndsAt = requestDeadline
        }
        func secondsWaited() -> Double {
            min(timeoutSeconds, max(0, screen.now.timeIntervalSince(waitStartedAt)))
        }
        while true {
            if Task.isCancelled { return (.stoppedByUser, secondsWaited()) }
            if let screenUnavailability = screen.currentScreenUnavailability() {
                return (.screenUnavailable(screenUnavailability), secondsWaited())
            }
            guard let windowText = await screen.currentWindowText() else { return (.unreadable, secondsWaited()) }
            let textIsThere = windowText.range(of: searchedText, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            if textIsThere != untilGone { return (.conditionMet, secondsWaited()) }
            let secondsLeft = waitEndsAt.timeIntervalSince(screen.now)
            guard secondsLeft > 0 else { return (.timedOut, secondsWaited()) }
            do {
                try await waitKeepingPromptCacheWarm(seconds: min(1, secondsLeft))
            } catch let screenUnavailableError as ComputerUseScreenUnavailableError {
                return (.screenUnavailable(screenUnavailableError.unavailability), secondsWaited())
            } catch {
                return (.stoppedByUser, secondsWaited())
            }
        }
    }

    /// Told to the model in front of the result of a repeat that stopped
    /// after `performedRepetitionCount` of its `repeatCount` presses.
    static func partlyRepeatedNote(performedRepetitionCount: Int, repeatCount: Int) -> String {
        "(\(performedRepetitionCount) of \(repeatCount) were done before this.) "
    }

    /// Acts on the screen through `screen.perform` (ScreenActionCoordinator:
    /// consent, snapping, the action log), `repeatCount` times, and answers
    /// the call. `capture` is the screenshot the action's pixels belong to
    /// — the model's, or one taken after click_element scrolled — and what
    /// the click target is checked against. Adds the approval card's wait
    /// and the trace's own captures to the call's tallies.
    /// `browserElementTarget`: a browser fill or scroll-to's element and
    /// how the extension does it once the gate allows it. Returns the last
    /// press's outcome.
    @discardableResult
    private func performScreenAction(
        _ action: CompanionScreenAction,
        repeatCount: Int,
        on capture: CompanionScreenCapture,
        actionDescription: String,
        for toolCall: LanguageModelToolCall,
        round: inout RoundInProgress,
        approvalWaitSeconds approvalWaitSecondsInThisCall: inout TimeInterval,
        traceCaptureSeconds traceCaptureSecondsInThisCall: inout TimeInterval,
        browserElementTarget: BrowserElementStepTarget? = nil,
        browserClickRecheck: (@MainActor () async -> String?)? = nil
    ) async -> ComputerUseActionOutcome {
        // A click aimed at something that has since changed (a
        // dialog opened over it) would land on what the model never saw.
        if let targetPixel = Self.clickTargetPixel(of: action),
           !clickTargetsHeldBackAsChanged.contains(where: { hypot($0.x - targetPixel.x, $0.y - targetPixel.y) <= Self.sameClickTargetDistanceInPixels }),
           await screen.targetRegionChanged(since: capture, aroundScreenshotPixel: targetPixel) {
            clickTargetsHeldBackAsChanged.append(targetPixel)
            round.aStepFailed = true
            round.needsFreshScreenshot = true
            round.results.append((toolCall, "Error: that part of the screen changed since your screenshot (something opened or moved), so nothing was done. look at the fresh screenshot before trying again.", nil, true))
            traceRecorder?.recordStep(
                kind: ComputerUseRunTraceStep.kind(of: action),
                modifierKeys: ComputerUseRunTraceStep.modifierKeys(of: action),
                recordLine: ComputerUseRunTraceStep.recordLineWithoutTypedText(of: action),
                outcome: .refused,
                outcomeReason: Self.targetChangedTraceReason,
                targetScreenshotPixel: targetPixel,
                dragEndScreenshotPixel: ComputerUseRunTraceStep.dragEndScreenshotPixel(of: action),
                screenshotTheModelSaw: capture,
                hasBeforeFrame: true,
                awaitsAfterFrame: false,
                typedText: ComputerUseRunTraceStep.typedText(of: action)
            )
            return .notPerformed(reason: Self.targetChangedTraceReason)
        }
        traceCaptureSecondsInThisCall += await takeTraceFrameForEarlierStepIfNeeded()
        let traceStepStartedAt = Date()
        let captureBeforeStep = capture
        // Counted over the request, not the sub-task: "Step 8 of 40" once
        // earlier sub-tasks used 7, never "Step 1 of 33" again.
        let stepDescription = String(
            localized: "Step \(round.requestStepNumber) of \(requestBudget.totalSteps) · \(actionDescription)",
            comment: "Status pill and hand-off card during a screen run: step number, total, what it does."
        )
        var lastOutcome = ComputerUseActionOutcome.performed
        var lastReceipt: ComputerUseStepReceipt?
        // The last press that was really performed, and how many were: a
        // repeat that stops partway still owes the record the presses that
        // happened, which `lastReceipt` (the stopped press's) can't tell.
        var lastPerformedReceipt: ComputerUseStepReceipt?
        var performedRepetitionCount = 0
        var lastScreenUnavailability: ComputerUseScreenUnavailability?
        var lastResolvedTargetScreenshotPixel: CGPoint?
        var lastHeldStep: HighImpactHeldStep?
        didTryToAct = true
        let actingStartedAt = Date()
        // The user's clipboard is saved before the run's first step of any
        // kind (an app's own Copy button changes it too).
        let clipboardChangeCountBeforeStep = clipboardKeeper?.prepareForStep(action)
        for _ in 0..<repeatCount {
            let highImpactContext = ComputerUseHighImpactContext(
                agentFlaggedHighImpact: highImpactCheck.agentFlaggedNextStep,
                holdsSoFarThisSubtask: highImpactCheck.holdsSoFar,
                heldStepBeingReissued: highImpactCheck.heldAction.map { HighImpactStepCheck.isSameStep($0, action) } == true
                    ? highImpactCheck.heldStep ?? HighImpactHeldStep()
                    : nil
            )
            let stepPerformance: ComputerUseStepPerformance
            if let browserElementTarget {
                stepPerformance = await screen.performBrowserElementStep(
                    action,
                    target: browserElementTarget,
                    on: capture,
                    stepDescription: stepDescription,
                    highImpactContext: highImpactContext
                )
            } else if let browserClickRecheck {
                stepPerformance = await screen.performBrowserClick(
                    action,
                    on: capture,
                    stepDescription: stepDescription,
                    highImpactContext: highImpactContext,
                    recheckAfterAsking: browserClickRecheck
                )
            } else {
                stepPerformance = await screen.perform(action, on: capture, stepDescription: stepDescription, highImpactContext: highImpactContext)
            }
            requestBudget.recordApprovalWait(seconds: stepPerformance.approvalWaitSeconds, askedForApproval: stepPerformance.askedForApproval)
            approvalWaitSecondsInThisCall += stepPerformance.approvalWaitSeconds
            round.approvalWaitSeconds += stepPerformance.approvalWaitSeconds
            lastOutcome = stepPerformance.outcome
            lastReceipt = stepPerformance.receipt
            lastScreenUnavailability = stepPerformance.screenUnavailability
            lastResolvedTargetScreenshotPixel = stepPerformance.resolvedTargetScreenshotPixel ?? lastResolvedTargetScreenshotPixel
            lastHeldStep = stepPerformance.heldStep
            guard lastOutcome == .performed else { break }
            lastPerformedReceipt = stepPerformance.receipt
            performedRepetitionCount += 1
        }
        // A step that ran ends the hold and the agent's flag.
        if performedRepetitionCount > 0 {
            highImpactCheck.heldAction = nil
            highImpactCheck.heldStep = nil
            highImpactCheck.agentFlaggedNextStep = false
        }
        if performedRepetitionCount > 0, let clipboardChangeCountBeforeStep {
            await clipboardKeeper?.recordChange(after: action, changeCountBeforeStep: clipboardChangeCountBeforeStep)
        }
        round.timeSpentActing += Date().timeIntervalSince(actingStartedAt)
        // The step as the trace keeps it: where the click really
        // landed (snapped to the control), else the model's point.
        func recordActionStep(recordLine: String, outcome: ComputerUseRunTraceStep.Outcome, outcomeReason: String? = nil) {
            traceRecorder?.recordStep(
                kind: ComputerUseRunTraceStep.kind(of: action),
                modifierKeys: ComputerUseRunTraceStep.modifierKeys(of: action),
                recordLine: recordLine,
                outcome: outcome,
                outcomeReason: outcomeReason,
                targetScreenshotPixel: lastResolvedTargetScreenshotPixel ?? ComputerUseRunTraceStep.targetScreenshotPixel(of: action),
                dragEndScreenshotPixel: ComputerUseRunTraceStep.dragEndScreenshotPixel(of: action),
                typedCharacterCount: ComputerUseRunTraceStep.typedCharacterCount(of: action),
                screenshotTheModelSaw: captureBeforeStep,
                hasBeforeFrame: true,
                // A step that may have changed the screen gets the next look.
                awaitsAfterFrame: outcome == .performed || outcome == .failed,
                typedText: ComputerUseRunTraceStep.typedText(of: action),
                time: traceStepStartedAt
            )
        }
        let recordLineWithoutTypedText = repeatCount > 1
            ? ComputerUseRunTraceStep.recordLineWithoutTypedText(of: action) + " ×\(repeatCount)"
            : ComputerUseRunTraceStep.recordLineWithoutTypedText(of: action)
        /// Records `repetitionCount` presses of the action as performed:
        /// history, audit record, trace, kit steps. Returns the receipt's
        /// text for the model.
        func recordPerformedRepetitions(_ repetitionCount: Int, receiptOfLastPress: ComputerUseStepReceipt?) -> String {
            round.performedActions.append(action)
            // Without a receipt, the action's own description, typed or
            // clipboard text only as its length.
            let receipt = receiptOfLastPress
                ?? ComputerUseStepReceipt(actionDescription: ComputerUseRunTraceStep.recordLineWithoutTypedText(of: action))
            if !round.countedAsStep {
                loopGuard.countRoundAsStep()
                round.countedAsStep = true
            }
            let historyDescription = repetitionCount > 1 ? "\(receipt.actionDescription) ×\(repetitionCount)" : receipt.actionDescription
            let recordLine = receipt.recordLine(repeatCount: repetitionCount)
            performedStepDescriptions.append(historyDescription)
            performedStepRecordLines.append(recordLine)
            onStepPerformed(PerformedComputerUseStep(historyDescription: historyDescription, recordLine: recordLine))
            recordActionStep(recordLine: recordLine, outcome: .performed)
            let kitStepsOfThisStep = KitRecordedStep.steps(for: action, repeatCount: repetitionCount, receipt: receipt)
            recordedKitSteps.append(contentsOf: kitStepsOfThisStep)
            recordedKitStepsByPerformedStep.append(kitStepsOfThisStep)
            round.needsFreshScreenshot = true
            return receipt.textForModel(repeatCount: repetitionCount)
        }
        // A repeat that stopped partway: the presses that did happen are
        // recorded first, then the press that didn't, as below.
        var partlyRepeatedNote = ""
        if lastOutcome != .performed, performedRepetitionCount > 0 {
            _ = recordPerformedRepetitions(performedRepetitionCount, receiptOfLastPress: lastPerformedReceipt)
            partlyRepeatedNote = Self.partlyRepeatedNote(performedRepetitionCount: performedRepetitionCount, repeatCount: repeatCount)
        }
        switch lastOutcome {
        case .performed:
            let textForModel = recordPerformedRepetitions(repeatCount, receiptOfLastPress: lastReceipt)
            round.results.append((toolCall, textForModel, nil, false))
        case let .notPerformed(reason):
            round.aStepFailed = true
            round.needsFreshScreenshot = true
            round.results.append((toolCall, partlyRepeatedNote + "Error: " + reason, nil, true))
            recordActionStep(recordLine: recordLineWithoutTypedText, outcome: .failed, outcomeReason: reason)
        case let .heldForCheck(effect):
            // Nothing fired. The agent checks the target on the fresh
            // screenshot and sends the same step again to do it; the
            // round's later calls wait (they may depend on this one).
            highImpactCheck.holdsSoFar += 1
            highImpactCheck.heldAction = action
            highImpactCheck.heldStep = lastHeldStep ?? HighImpactHeldStep(consequentialEffect: effect)
            highImpactCheck.agentFlaggedNextStep = false
            // Not a failure, and not a step of its own: the check round
            // that follows is.
            round.heldStepForCheck = (
                resultIndex: round.results.count,
                partlyRepeatedNote: partlyRepeatedNote,
                effect: effect,
                targetScreenshotPixel: lastResolvedTargetScreenshotPixel ?? ComputerUseRunTraceStep.targetScreenshotPixel(of: action),
                captureBeforeStep: captureBeforeStep
            )
            round.needsFreshScreenshot = true
            round.results.append((toolCall, partlyRepeatedNote + HighImpactStepCheck.heldResultText(effect: effect), nil, false))
            recordActionStep(recordLine: recordLineWithoutTypedText, outcome: .heldForCheck, outcomeReason: "held for a check")
        case .declinedByUser, .approvalTimedOut:
            // Remembered for the history: a later "continue" then knows
            // which step was waiting for the user's okay.
            // Typed text only as its length, as for performed steps.
            // Typed or clipboard text only as its length.
            stepLeftWaitingForApproval = ComputerUseRunTraceStep.recordLineWithoutTypedText(of: action)
            round.ending = .stopNow(spokenReason: nil)
            if lastOutcome == .approvalTimedOut {
                // Not a no: the run pauses at this step.
                pauseReason = .approvalTimedOut
                round.results.append((toolCall, partlyRepeatedNote + "Not executed: the user didn't answer the approval card in time.", nil, true))
            } else {
                round.results.append((toolCall, partlyRepeatedNote + "Not executed: the user stopped this.", nil, true))
            }
            recordActionStep(recordLine: recordLineWithoutTypedText, outcome: .declined, outcomeReason: ComputerUseRunTraceStep.declinedReason)
        case .userTookOver:
            // Nothing fired: the user has the mouse or keyboard, and the
            // run pauses here for "continue".
            pauseReason = .userTookOver
            round.ending = .stopNow(spokenReason: nil)
            round.results.append((toolCall, partlyRepeatedNote + "Not executed: the user took over the mouse or keyboard.", nil, true))
            recordActionStep(recordLine: recordLineWithoutTypedText, outcome: .stoppedByUser)
        case .waitingForTheMouse:
            // Nothing fired: the user works alongside and kept the mouse and
            // keyboard; the run pauses here for "continue".
            pauseReason = .waitingForTheMouse
            // Typed or clipboard text only as its length: "continue" names it.
            stepLeftWaitingForApproval = ComputerUseRunTraceStep.recordLineWithoutTypedText(of: action)
            round.ending = .stopNow(spokenReason: nil)
            round.results.append((toolCall, partlyRepeatedNote + "Not executed: this step needs the mouse or keyboard, and the user is using them.", nil, true))
            recordActionStep(recordLine: recordLineWithoutTypedText, outcome: .stoppedByUser)
        case .stoppedByUser:
            round.ending = .stopNow(spokenReason: nil)
            round.results.append((toolCall, partlyRepeatedNote + "Not executed: the user stopped this.", nil, true))
            recordActionStep(recordLine: recordLineWithoutTypedText, outcome: .stoppedByUser)
        case let .gaveWayToTheUsersWords(mayHavePartlyHappened):
            // Not a failure and not a step: the round's later calls wait for
            // the user's words, which are read before the model goes on.
            round.yieldedToTheUsersWords = true
            if mayHavePartlyHappened {
                round.needsFreshScreenshot = true
            }
            let resultText = mayHavePartlyHappened
                ? ScreenAgentSteering.stepStoppedPartwayForTheUsersWordsText
                : ScreenAgentSteering.stepNotDoneBecauseTheUserSpokeText
            round.results.append((toolCall, partlyRepeatedNote + resultText, nil, true))
            recordActionStep(
                recordLine: recordLineWithoutTypedText,
                outcome: mayHavePartlyHappened ? .stoppedWhileFiring : .stoppedByUser,
                outcomeReason: Self.gaveWayToTheUsersWordsTraceReason
            )
        case .stoppedWhileFiring:
            // Typed or clipboard text only as its length.
            stepStoppedWhileFiring = ComputerUseRunTraceStep.recordLineWithoutTypedText(of: action)
            round.ending = .stopNow(spokenReason: nil)
            round.results.append((toolCall, partlyRepeatedNote + Self.stoppedWhileFiringResultText, nil, true))
            recordActionStep(recordLine: recordLineWithoutTypedText, outcome: .stoppedWhileFiring)
        case let .handedToUser(reason):
            if let lastScreenUnavailability {
                // Refused because the Mac slept or locked: once it's
                // back, "continue" picks up at this step.
                screenUnavailabilityThatEndedTheRun = lastScreenUnavailability
                // Typed or clipboard text only as its length.
                stepLeftWaitingForApproval = ComputerUseRunTraceStep.recordLineWithoutTypedText(of: action)
            }
            // A password field the user's turn, when what has the keyboard
            // can be told: the run waits for them instead of ending.
            if lastScreenUnavailability == nil, let secretField = ComputerUseUsersTurnRules.secretField(forUsersStepReason: reason),
               let startFocus = await screen.usersTurnFocus() {
                let kindWords = BrowserStepRules.usersTurnKindWords(secretField)
                recordActionStep(recordLine: recordLineWithoutTypedText, outcome: .usersStep, outcomeReason: "the user's turn to enter the " + kindWords)
                let focusWatch = UsersTurnFocusWatch(startFocus: startFocus)
                let usersTurnEnding = await waitForTheUsersTurn(
                    text: BrowserStepRules.usersTurnText(
                        for: secretField,
                        site: startFocus.webPageHost
                            ?? startFocus.applicationName
                            ?? String(localized: "this app", comment: "Status pill: the user's turn, when the app's name is unknown.")
                    ),
                    round: &round,
                    check: { [screen] in
                        guard let focusNow = await screen.usersTurnFocus() else { return .stillWaiting }
                        return focusWatch.hasMovedOn(focusNow: focusNow) ? .movedOn : .stillWaiting
                    }
                )
                finishUsersTurn(usersTurnEnding, kindWords: kindWords, recordLine: recordLineWithoutTypedText, resultPrefix: partlyRepeatedNote,
                                for: toolCall, round: &round)
                return lastOutcome
            }
            round.ending = .stopNow(spokenReason: reason)
            round.results.append((toolCall, partlyRepeatedNote + "Not executed: " + reason, nil, true))
            recordActionStep(recordLine: recordLineWithoutTypedText, outcome: .usersStep, outcomeReason: reason)
        }
        return lastOutcome
    }

    /// click_element: element N of the latest read_page list, found again
    /// on the page (scrolled into view when it's outside it), then clicked at
    /// its centre exactly as the model's own click would be. When the page
    /// scrolled, the screenshot the model saw no longer matches the screen,
    /// so a fresh one is taken and the click is made — and its target
    /// checked — on that. The model's own screenshot (`latestCapture`) stays
    /// as it was, so any later pixel step in the round is still checked
    /// against what the model saw. Anything uncertain is refused with what
    /// to do instead; another element is never guessed.
    private func clickBrowserPageElement(
        number elementNumber: Int,
        for toolCall: LanguageModelToolCall,
        round: inout RoundInProgress,
        approvalWaitSeconds approvalWaitSecondsInThisCall: inout TimeInterval,
        traceCaptureSeconds traceCaptureSecondsInThisCall: inout TimeInterval
    ) async {
        guard let pageMap = latestBrowserPageMap else {
            refuseBrowserPageElementClick(number: elementNumber, reason: BrowserPageElementClickRules.noPageReadYetReason, for: toolCall, round: &round)
            return
        }
        guard let pageElement = pageMap.elements.first(where: { $0.number == elementNumber }) else {
            refuseBrowserPageElementClick(number: elementNumber, reason: BrowserPageElementClickRules.noSuchElementReason(elementNumber: elementNumber), for: toolCall, round: &round)
            return
        }
        // Asleep or locked: nothing scrolls and nothing is captured; the
        // user's step, as a click refused for the same reason is.
        if let screenUnavailability = screen.currentScreenUnavailability() {
            screenUnavailabilityThatEndedTheRun = screenUnavailability
            stepLeftWaitingForApproval = "click element \(elementNumber)"
            round.ending = .stopNow(spokenReason: screenUnavailability.reason)
            round.results.append((toolCall, "Not executed: " + screenUnavailability.reason, nil, true))
            return
        }
        // An earlier step's after frame is taken before anything scrolls.
        traceCaptureSecondsInThisCall += await takeTraceFrameForEarlierStepIfNeeded()

        let elementFrame: CGRect
        let wasScrolledIntoView: Bool
        switch await screen.browserPageElementFrameAfterBringingIntoView(elementNumber: elementNumber, in: pageMap) {
        case let .inView(frameInCoreGraphicsGlobalCoordinates, scrolled):
            elementFrame = frameInCoreGraphicsGlobalCoordinates
            wasScrolledIntoView = scrolled
        case .pageChanged:
            // Finding it may have scrolled before the page was found changed.
            round.needsFreshScreenshot = true
            refuseBrowserPageElementClick(number: elementNumber, reason: BrowserPageElementClickRules.pageChangedReason, for: toolCall, round: &round)
            return
        case .couldNotBeScrolledIntoView:
            round.needsFreshScreenshot = true
            refuseBrowserPageElementClick(number: elementNumber, reason: BrowserPageElementClickRules.couldNotScrollIntoViewReason(elementNumber: elementNumber), for: toolCall, round: &round)
            return
        }

        var captureForClick = latestCapture
        var elementFrameForClick = elementFrame
        if wasScrolledIntoView {
            round.needsFreshScreenshot = true
            // A smooth scroll can still be moving at the capture: the element
            // is read again after it, and a capture it has moved away from
            // since is taken once more; still moving after that, it's refused.
            var hasCapturedAgain = false
            while true {
                do {
                    captureForClick = try await screen.captureScreen()
                } catch let screenUnavailableError as ComputerUseScreenUnavailableError {
                    // Locked while it scrolled: nothing clicked, and "continue"
                    // picks up at this click once the screen is back.
                    stepLeftWaitingForApproval = "click element \(elementNumber)"
                    endRoundBecauseScreenIsUnavailable(
                        screenUnavailableError.unavailability,
                        for: toolCall,
                        traceKind: .click,
                        traceRecordLine: "click element \(elementNumber)",
                        round: &round
                    )
                    return
                } catch {
                    refuseBrowserPageElementClick(number: elementNumber, reason: "couldn't take a screenshot (\(error.localizedDescription)).", for: toolCall, round: &round)
                    return
                }
                let frameAfterCapture: CGRect
                switch await screen.browserPageElementFrameAfterBringingIntoView(elementNumber: elementNumber, in: pageMap) {
                case let .inView(frameInCoreGraphicsGlobalCoordinates, _):
                    frameAfterCapture = frameInCoreGraphicsGlobalCoordinates
                case .pageChanged:
                    refuseBrowserPageElementClick(number: elementNumber, reason: BrowserPageElementClickRules.pageChangedReason, for: toolCall, round: &round)
                    return
                case .couldNotBeScrolledIntoView:
                    refuseBrowserPageElementClick(number: elementNumber, reason: BrowserPageElementClickRules.couldNotScrollIntoViewReason(elementNumber: elementNumber), for: toolCall, round: &round)
                    return
                }
                guard BrowserPageElementClickRules.elementMoved(from: elementFrameForClick, to: frameAfterCapture) else { break }
                guard !hasCapturedAgain else {
                    refuseBrowserPageElementClick(number: elementNumber, reason: BrowserPageElementClickRules.couldNotScrollIntoViewReason(elementNumber: elementNumber), for: toolCall, round: &round)
                    return
                }
                hasCapturedAgain = true
                elementFrameForClick = frameAfterCapture
            }
            // The click's before frame in the trace is the scrolled screen.
            traceRecorder?.recordFrameTakenBeforeNextStep(captureForClick)
        }
        let elementCentre = CGPoint(x: elementFrameForClick.midX, y: elementFrameForClick.midY)
        guard let targetPixel = captureForClick.screenshotPixel(
            fromCoreGraphicsGlobalPoint: elementCentre,
            coreGraphicsDisplayBounds: screen.coreGraphicsDisplayBounds(of: captureForClick)
        ) else {
            refuseBrowserPageElementClick(number: elementNumber, reason: BrowserPageElementClickRules.onAnotherScreenReason(elementNumber: elementNumber), for: toolCall, round: &round)
            return
        }
        let hidesPersonalNumbers = ScreenshotSensitiveContentMasker.isEnabled
        await performScreenAction(
            .click(
                screenshotPixel: targetPixel,
                label: BrowserPageElementClickRules.cleanedName(of: pageElement, hidesPersonalNumbers: hidesPersonalNumbers),
                screenNumber: nil
            ),
            repeatCount: 1,
            on: captureForClick,
            actionDescription: BrowserPageElementClickRules.actionDescription(for: pageElement, hidesPersonalNumbers: hidesPersonalNumbers),
            for: toolCall,
            round: &round,
            approvalWaitSeconds: &approvalWaitSecondsInThisCall,
            traceCaptureSeconds: &traceCaptureSecondsInThisCall
        )
    }

    // MARK: - Browser steps (browser_outline, browser_click, browser_fill, browser_scroll_to)

    /// What a browser step's extension work came to, filled in by its
    /// delivery while the gate runs it.
    private final class BrowserStepDeliveryNotes {
        var outlineIsStale = false
        var stopAndReportReason: String?
        var fieldHoldsTheText = true
    }

    /// The lane for a browser step, or nil once the call has been answered:
    /// a sub-task that didn't offer them, or a lane that's gone (the tool
    /// list never changes mid-run; the step says why instead).
    private func browserStepLaneForCall(
        actionKind: String,
        recordLine: String,
        traceKind: ComputerUseRunTraceStep.Kind,
        typedText: String? = nil,
        for toolCall: LanguageModelToolCall,
        round: inout RoundInProgress
    ) -> BrowserStepLane? {
        guard offersBrowserSteps else {
            refuseBrowserStep(reason: BrowserStepRules.notOfferedReason, actionKind: actionKind, recordLine: recordLine, traceKind: traceKind, logsTheStep: false,
                              typedText: typedText, for: toolCall, round: &round)
            return nil
        }
        guard let lane = screen.browserStepLane else {
            refuseBrowserStep(
                reason: BrowserStepRules.unavailableNowReason("elfhub's browser extension can't be reached."),
                actionKind: actionKind,
                recordLine: recordLine,
                traceKind: traceKind,
                typedText: typedText,
                for: toolCall,
                round: &round
            )
            return nil
        }
        return lane
    }

    /// A browser step that can't be done: a failed step with what to do
    /// instead, one action-log entry (unless it never was a step: not
    /// offered), and the trace.
    private func refuseBrowserStep(
        reason: String,
        actionKind: String,
        recordLine: String,
        traceKind: ComputerUseRunTraceStep.Kind,
        element: BrowserLaneNumberedElement? = nil,
        outline: BrowserLaneNumberedOutline? = nil,
        logsTheStep: Bool = true,
        typedText: String? = nil,
        for toolCall: LanguageModelToolCall,
        round: inout RoundInProgress
    ) {
        round.aStepFailed = true
        round.results.append((toolCall, "Error: " + reason, nil, true))
        if logsTheStep {
            recordBrowserStepInActionLog(actionKind: actionKind, summary: recordLine, element: element, outline: outline, consentDecision: "refused: " + reason, outcome: .notPerformed)
        }
        traceRecorder?.recordStep(
            kind: traceKind,
            recordLine: recordLine,
            outcome: .refused,
            outcomeReason: reason,
            screenshotTheModelSaw: latestCapture,
            hasBeforeFrame: false,
            awaitsAfterFrame: false,
            typedText: typedText
        )
    }

    /// A browser step that is the user's (a private website, a secret
    /// field): nothing is done, never typed instead, and the run ends.
    private func handBrowserStepToUser(
        reason: String,
        actionKind: String,
        recordLine: String,
        traceKind: ComputerUseRunTraceStep.Kind,
        element: BrowserLaneNumberedElement?,
        outline: BrowserLaneNumberedOutline?,
        typedText: String? = nil,
        for toolCall: LanguageModelToolCall,
        round: inout RoundInProgress
    ) {
        round.ending = .stopNow(spokenReason: reason)
        round.results.append((toolCall, "Not executed: " + reason, nil, true))
        recordBrowserStepInActionLog(actionKind: actionKind, summary: recordLine, element: element, outline: outline, consentDecision: "user's step: " + reason, outcome: .handedToUser)
        traceRecorder?.recordStep(
            kind: traceKind,
            recordLine: recordLine,
            outcome: .usersStep,
            outcomeReason: reason,
            screenshotTheModelSaw: latestCapture,
            hasBeforeFrame: false,
            awaitsAfterFrame: false,
            typedText: typedText
        )
    }

    /// A secret field (password, one-time code, card, identity number,
    /// bank details, a payment processor's frame) is the user's turn: the
    /// run waits, saying so in the pill and the chat (the kind and the
    /// site, never a value), and picks up when the page moves on (a new
    /// document, or the field filled and left; another tab in front keeps
    /// it waiting), the user
    /// presses Continue or says "go on". Ten minutes without that pauses the
    /// run like other paused work. Nothing is ever typed or clicked instead.
    private func waitForTheUsersTurnAtSecretField(
        _ sensitiveField: BrowserLaneSensitiveField,
        element: BrowserLaneNumberedElement,
        outline: BrowserLaneNumberedOutline,
        lane: BrowserStepLane,
        actionKind: String,
        recordLine: String,
        traceKind: ComputerUseRunTraceStep.Kind,
        typedText: String? = nil,
        for toolCall: LanguageModelToolCall,
        round: inout RoundInProgress
    ) async {
        let kindWords = BrowserStepRules.usersTurnKindWords(sensitiveField)
        let usersTurnText = BrowserStepRules.usersTurnText(for: sensitiveField, site: outline.pageHost)
        recordBrowserStepInActionLog(actionKind: actionKind, summary: recordLine, element: element, outline: outline,
                                     consentDecision: "user's step: their turn to enter the " + kindWords, outcome: .handedToUser)
        traceRecorder?.recordStep(
            kind: traceKind,
            recordLine: recordLine,
            outcome: .usersStep,
            outcomeReason: "the user's turn to enter the " + kindWords,
            screenshotTheModelSaw: latestCapture,
            hasBeforeFrame: false,
            awaitsAfterFrame: false,
            typedText: typedText
        )
        let usersTurnState = BrowserUsersTurnWatch()
        let usersTurnEnding = await waitForTheUsersTurn(text: usersTurnText, round: &round, check: {
            do {
                let stateNow = try await lane.usersTurnState(elementNumber: element.number, in: outline)
                // The user in another tab (looking up the code): still their turn.
                if stateNow.anotherTabIsActive { return .stillWaiting }
                return usersTurnState.hasMovedOn(stateNow: stateNow) ? .movedOn : .stillWaiting
            } catch BrowserLaneError.privateWebsite {
                return .wentToPrivateWebsite
            } catch BrowserLaneError.tabMovedToAnotherSite {
                return .movedOn
            } catch {
                // The browser not in front (the user is elsewhere) or no
                // answer: keep waiting.
                return .stillWaiting
            }
        })
        finishUsersTurn(usersTurnEnding, kindWords: kindWords, recordLine: recordLine, resultPrefix: "", for: toolCall, round: &round)
    }

    enum UsersTurnCheck { case stillWaiting, movedOn, wentToPrivateWebsite }
    enum UsersTurnEnding: Equatable {
        case movedOn, saidToGoOn, timedOut, stopped, wentToPrivateWebsite
        /// The Mac slept or the screen locked while waiting: paused for the screen.
        case screenUnavailable(ComputerUseScreenUnavailability)
    }

    /// The browser's user's turn: the first reading is the start; moved on
    /// by BrowserStepRules.usersTurnHasMovedOn.
    private final class BrowserUsersTurnWatch {
        private var startState: BrowserLaneUsersTurnState?
        private var fieldWasFocusedDuringTheTurn = false

        func hasMovedOn(stateNow: BrowserLaneUsersTurnState) -> Bool {
            guard let startState else {
                startState = stateNow
                // A value already there before the user went in doesn't count.
                fieldWasFocusedDuringTheTurn = stateNow.fieldHasFocus && !stateNow.fieldHasValue
                return false
            }
            if stateNow.fieldHasFocus { fieldWasFocusedDuringTheTurn = true }
            return BrowserStepRules.usersTurnHasMovedOn(start: startState, now: stateNow, fieldWasFocusedDuringTheTurn: fieldWasFocusedDuringTheTurn)
        }
    }

    /// A pointer step's user's turn (ComputerUseUsersTurnRules.hasMovedOn).
    private final class UsersTurnFocusWatch {
        private let startFocus: ComputerUseUsersTurnFocus
        private var secureFieldWasFocusedDuringTheTurn: Bool

        init(startFocus: ComputerUseUsersTurnFocus) {
            self.startFocus = startFocus
            secureFieldWasFocusedDuringTheTurn = startFocus.focusedFieldIsSecure
        }

        func hasMovedOn(focusNow: ComputerUseUsersTurnFocus) -> Bool {
            if focusNow.focusedFieldIsSecure && focusNow.applicationBundleIdentifier == startFocus.applicationBundleIdentifier {
                secureFieldWasFocusedDuringTheTurn = true
            }
            return ComputerUseUsersTurnRules.hasMovedOn(start: startFocus, now: focusNow, secureFieldWasFocusedDuringTheTurn: secureFieldWasFocusedDuringTheTurn)
        }
    }

    /// Says whose turn it is (the pill, the chat, the card with Continue)
    /// and looks every half second until `check` says the page moved on,
    /// the user pressed Continue or said "go on", the run was stopped, or
    /// ten minutes passed. The first look is right away.
    private func waitForTheUsersTurn(
        text usersTurnText: String,
        round: inout RoundInProgress,
        check: @MainActor () async -> UsersTurnCheck
    ) async -> UsersTurnEnding {
        onUsersTurn(usersTurnText)
        let turnIdentifier = screen.beginUsersTurn(text: usersTurnText)
        let usersTurnStartedAt = screen.now
        let usersTurnEnding = await lookUntilTheUsersTurnEnds(turnIdentifier, check: check)
        // The user's time, as an approval card's is: never the run's work.
        let usersTurnSeconds = max(0, screen.now.timeIntervalSince(usersTurnStartedAt))
        requestBudget.recordApprovalWait(seconds: usersTurnSeconds, askedForApproval: false)
        round.approvalWaitSeconds += usersTurnSeconds
        usersTurnSecondsInCurrentCall += usersTurnSeconds
        // Picked up: what the user typed and clicked in their turn is theirs.
        let resumesTheRun = usersTurnEnding == .movedOn || usersTurnEnding == .saidToGoOn
        screen.endUsersTurn(turnIdentifier, resumesTheRun: resumesTheRun)
        return usersTurnEnding
    }

    private func lookUntilTheUsersTurnEnds(_ turnIdentifier: UUID, check: @MainActor () async -> UsersTurnCheck) async -> UsersTurnEnding {
        let startedAt = screen.now
        let steeringWordCountAtStart = steering?.receivedWords.count ?? 0
        var isFirstLook = true
        while screen.now.timeIntervalSince(startedAt) < BrowserStepRules.usersTurnTimeoutSeconds {
            if !isFirstLook {
                do {
                    try await screen.waitDuringTheUsersTurn(seconds: BrowserStepRules.usersTurnCheckIntervalSeconds)
                } catch let screenUnavailableError as ComputerUseScreenUnavailableError {
                    return .screenUnavailable(screenUnavailableError.unavailability)
                } catch {
                    return .stopped
                }
            }
            isFirstLook = false
            if Task.isCancelled { return .stopped }
            if let screenUnavailability = screen.currentScreenUnavailability() {
                return .screenUnavailable(screenUnavailability)
            }
            if screen.usersTurnWasContinued(turnIdentifier) { return .saidToGoOn }
            if let steering, steering.receivedWords.count > steeringWordCountAtStart,
               steering.receivedWords[steeringWordCountAtStart...].contains(where: BrowserStepRules.saysToGoOn) {
                return .saidToGoOn
            }
            switch await check() {
            case .stillWaiting: continue
            case .movedOn: return .movedOn
            case .wentToPrivateWebsite: return .wentToPrivateWebsite
            }
        }
        return .timedOut
    }

    /// The call's result after the user's turn: picked up (the outline read
    /// again), paused after ten minutes, stopped, or a private website.
    private func finishUsersTurn(
        _ usersTurnEnding: UsersTurnEnding,
        kindWords: String,
        recordLine: String,
        resultPrefix: String,
        for toolCall: LanguageModelToolCall,
        round: inout RoundInProgress
    ) {
        let doneBecause: String
        switch usersTurnEnding {
        case .movedOn:
            doneBecause = "the page moved on"
        case .saidToGoOn:
            doneBecause = "the user said to go on"
        case .timedOut:
            pauseReason = .waitingForTheUsersTurn
            stepLeftWaitingForApproval = recordLine
            round.ending = .stopNow(spokenReason: nil)
            round.results.append((toolCall, resultPrefix + "Not executed: it's the user's turn to enter the \(kindWords) here, and they haven't yet. The run paused until they say continue.", nil, true))
            return
        case .stopped:
            round.ending = .stopNow(spokenReason: nil)
            round.results.append((toolCall, resultPrefix + "Not executed: the user stopped this.", nil, true))
            return
        case let .screenUnavailable(screenUnavailability):
            // Paused like any step the sleep or lock refused: once the screen
            // is back, "continue" picks up at this step.
            let pausedText = BrowserStepRules.usersTurnPausedForTheScreenText(screenUnavailability)
            screenUnavailabilityThatEndedTheRun = screenUnavailability
            stepLeftWaitingForApproval = recordLine
            latestBrowserOutline = nil
            round.ending = .stopNow(spokenReason: pausedText)
            round.results.append((toolCall, resultPrefix + "Not executed: " + pausedText + ".", nil, true))
            return
        case .wentToPrivateWebsite:
            latestBrowserOutline = nil
            round.ending = .stopNow(spokenReason: BrowserStepRules.privateWebsiteUsersStepReason)
            round.results.append((toolCall, resultPrefix + "Not executed: " + BrowserStepRules.privateWebsiteUsersStepReason, nil, true))
            return
        }
        // The page may be another one now: its outline is read again, and
        // the round's later calls (typing meant for that field, a Sign in)
        // wait for a fresh look.
        latestBrowserOutline = nil
        round.needsFreshScreenshot = true
        round.aStepFailed = true
        round.results.append((toolCall, resultPrefix + "Not executed: the \(kindWords) was the user's to enter, and \(doneBecause). Never fill, type or paste into such a field. Look again and carry on with the rest.", nil, false))
    }

    /// The tab moved to another site before the step: nothing is done and
    /// the run stops so the agent reports.
    private func stopBrowserStepAndReport(
        reason: String,
        actionKind: String,
        recordLine: String,
        traceKind: ComputerUseRunTraceStep.Kind,
        element: BrowserLaneNumberedElement?,
        outline: BrowserLaneNumberedOutline?,
        typedText: String? = nil,
        for toolCall: LanguageModelToolCall,
        round: inout RoundInProgress
    ) {
        latestBrowserOutline = nil
        round.ending = .summarize(reason: reason)
        round.results.append((toolCall, "Not executed: " + reason + " " + Self.runEndedInstruction, nil, true))
        recordBrowserStepInActionLog(actionKind: actionKind, summary: recordLine, element: element, outline: outline, consentDecision: "stopped: " + reason, outcome: .screenChanged)
        traceRecorder?.recordStep(
            kind: traceKind,
            recordLine: recordLine,
            outcome: .refused,
            outcomeReason: reason,
            screenshotTheModelSaw: latestCapture,
            hasBeforeFrame: false,
            awaitsAfterFrame: false,
            typedText: typedText
        )
    }

    private func recordBrowserStepInActionLog(
        actionKind: String,
        summary: String,
        element: BrowserLaneNumberedElement?,
        outline: BrowserLaneNumberedOutline?,
        consentDecision: String,
        outcome: ComputerUseAuditOutcome
    ) {
        screen.recordBrowserStepInActionLog(BrowserStepRules.actionLogEntry(
            actionKind: actionKind,
            actionSummary: summary,
            element: element,
            pageHost: outline?.pageHost,
            browserBundleIdentifier: outline.flatMap { screen.browserStepLane?.browserBundleIdentifier(of: $0) },
            consentDecision: consentDecision,
            outcome: outcome
        ))
    }

    /// An error from the lane before the gate, answered as it means:
    /// stale numbers drop the outline, a private website is the user's
    /// step, another site stops the run, anything else fails the step.
    private func answerBrowserStepError(
        _ error: Error,
        actionKind: String,
        recordLine: String,
        traceKind: ComputerUseRunTraceStep.Kind,
        element: BrowserLaneNumberedElement?,
        outline: BrowserLaneNumberedOutline?,
        typedText: String? = nil,
        for toolCall: LanguageModelToolCall,
        round: inout RoundInProgress
    ) {
        switch BrowserStepRules.verdict(for: error) {
        case let .usersStep(reason):
            handBrowserStepToUser(reason: reason, actionKind: actionKind, recordLine: recordLine, traceKind: traceKind, element: element, outline: outline,
                                  typedText: typedText, for: toolCall, round: &round)
        case let .stopAndReport(reason):
            stopBrowserStepAndReport(reason: reason, actionKind: actionKind, recordLine: recordLine, traceKind: traceKind, element: element, outline: outline,
                                     typedText: typedText, for: toolCall, round: &round)
        case let .readTheOutlineAgain(reason):
            latestBrowserOutline = nil
            refuseBrowserStep(reason: reason, actionKind: actionKind, recordLine: recordLine, traceKind: traceKind, element: element, outline: outline,
                              typedText: typedText, for: toolCall, round: &round)
        case let .failedStep(reason), let .unavailableNow(reason):
            refuseBrowserStep(reason: reason, actionKind: actionKind, recordLine: recordLine, traceKind: traceKind, element: element, outline: outline,
                              typedText: typedText, for: toolCall, round: &round)
        }
    }

    /// The page's address before a browser step: still the outline's site
    /// (another site stops the run, a private website is the user's step).
    /// A tab still loading, or with a navigation on its way, is waited for
    /// first (up to 2 s by the screen's clock), so the checks read where it
    /// is going. Returns whether the step may go on.
    private func browserPageIsStillTheOutlines(
        lane: BrowserStepLane,
        outline: BrowserLaneNumberedOutline,
        actionKind: String,
        recordLine: String,
        traceKind: ComputerUseRunTraceStep.Kind,
        element: BrowserLaneNumberedElement,
        typedText: String? = nil,
        for toolCall: LanguageModelToolCall,
        round: inout RoundInProgress
    ) async -> Bool {
        func stopBecauseTheTabChanged() {
            stopBrowserStepAndReport(reason: BrowserStepRules.tabChangedBeforeTheStepReason, actionKind: actionKind, recordLine: recordLine,
                                     traceKind: traceKind, element: element, outline: outline, typedText: typedText, for: toolCall, round: &round)
        }
        let loadingWaitEndsAt = screen.now.addingTimeInterval(BrowserStepRules.afterStepCheckSeconds)
        do {
            var readingBeforeStep = try await lane.activeTabReading(of: outline)
            while true {
                if let pendingHost = BrowserPageMapBuilder.pageHost(fromWebAreaAddress: readingBeforeStep.pendingAddress),
                   !BrowserLaneHosts.areTheSame(pendingHost, outline.pageHost) {
                    stopBecauseTheTabChanged()
                    return false
                }
                guard BrowserStepRules.isStillLoading(readingBeforeStep), screen.now < loadingWaitEndsAt, !Task.isCancelled else { break }
                do {
                    try await screen.wait(seconds: BrowserStepRules.afterStepCheckIntervalSeconds)
                } catch {
                    break
                }
                readingBeforeStep = try await lane.activeTabReading(of: outline)
            }
        } catch BrowserLaneError.privateWebsite {
            answerBrowserStepError(BrowserLaneError.privateWebsite, actionKind: actionKind, recordLine: recordLine, traceKind: traceKind, element: element,
                                   outline: outline, typedText: typedText, for: toolCall, round: &round)
            return false
        } catch {
            // Not readable now: the address check below decides.
        }
        do {
            let hostBeforeStep = try await lane.activeTabHost(of: outline)
            guard BrowserLaneHosts.areTheSame(hostBeforeStep, outline.pageHost) else {
                stopBecauseTheTabChanged()
                return false
            }
            return true
        } catch {
            answerBrowserStepError(error, actionKind: actionKind, recordLine: recordLine, traceKind: traceKind, element: element, outline: outline,
                                   typedText: typedText, for: toolCall, round: &round)
            return false
        }
    }

    /// The page after a browser step that went through, read until it
    /// settles (BrowserStepRules.afterStepVerdict, up to 2 s): a private
    /// website now is the user's step; another site, or a tab that never
    /// settled, stops the run so the agent reports what happened.
    /// `linkHostOnAnotherSite`: a clicked link's own host when it's another
    /// site than the outline's; the result says where it goes and the run
    /// stops after it, wherever the tab is.
    private func checkBrowserPageAfterStep(
        lane: BrowserStepLane,
        outline: BrowserLaneNumberedOutline,
        linkHostOnAnotherSite: String? = nil,
        for toolCall: LanguageModelToolCall,
        round: inout RoundInProgress
    ) async {
        let resultIndex = round.results.count - 1
        let afterStepVerdict = await settledBrowserPageAfterStep(lane: lane, outline: outline)
        let stopReason: String
        switch afterStepVerdict {
        case .wentToPrivateWebsite:
            latestBrowserOutline = nil
            round.ending = .stopNow(spokenReason: BrowserStepRules.wentToPrivateWebsiteUsersStepReason)
            if resultIndex >= 0 {
                round.results[resultIndex].text += "\n" + BrowserStepRules.wentToPrivateWebsiteUsersStepReason
            }
            return
        case let .movedToAnotherSite(host):
            stopReason = BrowserStepRules.movedToAnotherSiteReason(host: AccessibilitySnapshotFormatter.cleanedScreenText(host, hidesPersonalNumbers: false))
        case .checkAgain:
            stopReason = BrowserStepRules.unsettledAfterStepReason
        case .samePage:
            guard let linkHostOnAnotherSite else { return }
            stopReason = BrowserStepRules.opensAnotherSiteReason(host: AccessibilitySnapshotFormatter.cleanedScreenText(linkHostOnAnotherSite, hidesPersonalNumbers: false))
        }
        latestBrowserOutline = nil
        round.ending = .summarize(reason: stopReason)
        if resultIndex >= 0 {
            if let linkHostOnAnotherSite, !stopReason.hasPrefix("this opens") {
                round.results[resultIndex].text += "\nthis opens " + AccessibilitySnapshotFormatter.cleanedScreenText(linkHostOnAnotherSite, hidesPersonalNumbers: false) + "."
            }
            round.results[resultIndex].text += "\n" + stopReason + " " + Self.runEndedInstruction
        }
    }

    /// Reads the tab after a step until a verdict (`afterStepVerdict`) or
    /// 2 s by the screen's clock; still unknown then is `.checkAgain`.
    private func settledBrowserPageAfterStep(lane: BrowserStepLane, outline: BrowserLaneNumberedOutline) async -> BrowserStepRules.AfterStepVerdict {
        let checkEndsAt = screen.now.addingTimeInterval(BrowserStepRules.afterStepCheckSeconds)
        var previousReading: BrowserLaneActiveTabReading?
        while true {
            let reading: BrowserLaneActiveTabReading?
            do {
                reading = try await lane.activeTabReading(of: outline)
            } catch BrowserLaneError.privateWebsite {
                return .wentToPrivateWebsite
            } catch {
                // Not readable now (the window lost focus, no answer): read again.
                reading = nil
            }
            let verdict = BrowserStepRules.afterStepVerdict(
                reading: reading,
                previousReading: previousReading,
                outlineHost: outline.pageHost,
                isPrivateHost: { host in lane.isPrivateWebsite(host: host) }
            )
            if verdict != .checkAgain { return verdict }
            previousReading = reading
            guard !Task.isCancelled, screen.now < checkEndsAt else { return .checkAgain }
            do {
                try await screen.wait(seconds: BrowserStepRules.afterStepCheckIntervalSeconds)
            } catch {
                return .checkAgain
            }
        }
    }

    /// browser_outline: the page's numbered controls as fenced, masked
    /// text marked as the page's own content. Reads only; one action-log
    /// entry; the trace keeps how many elements, never their text.
    private func readBrowserOutline(for toolCall: LanguageModelToolCall, round: inout RoundInProgress) async {
        let actionKind = GuidanceToolDefinitions.browserOutlineToolName
        let traceRecordLine = "read the page's outline"
        guard offersBrowserSteps else {
            round.results.append((toolCall, "not read: " + BrowserStepRules.notOfferedReason, nil, true))
            traceRecorder?.recordStep(kind: .readPage, recordLine: traceRecordLine, outcome: .refused, outcomeReason: BrowserStepRules.notOfferedReason,
                                      screenshotTheModelSaw: latestCapture, hasBeforeFrame: false, awaitsAfterFrame: false)
            return
        }
        guard let lane = screen.browserStepLane else {
            let reason = BrowserStepRules.unavailableNowReason("elfhub's browser extension can't be reached.")
            latestBrowserOutline = nil
            round.results.append((toolCall, "not read: " + reason, nil, true))
            recordBrowserStepInActionLog(actionKind: actionKind, summary: traceRecordLine, element: nil, outline: nil, consentDecision: "refused: " + reason, outcome: .notPerformed)
            traceRecorder?.recordStep(kind: .readPage, recordLine: traceRecordLine, outcome: .refused, outcomeReason: reason,
                                      screenshotTheModelSaw: latestCapture, hasBeforeFrame: false, awaitsAfterFrame: false)
            return
        }
        do {
            let outline = try await lane.numberedOutline()
            latestBrowserOutline = outline
            // Kept for pointer steps (a secret field stays the user's to type
            // into, after their turn too), placed on screen when it can be.
            let webArea = await lane.pageWebArea(of: outline)
            let webAreaShowsThisPage = webArea?.pageHost.map { BrowserLaneHosts.areTheSame($0, outline.pageHost) } ?? true
            screen.noteWebPageControlFacts(WebPageControlFacts(
                outline: outline,
                webAreaFrameInCoreGraphicsGlobalCoordinates: webAreaShowsThisPage ? webArea?.frameInCoreGraphicsGlobalCoordinates : nil
            ))
            let outlineText = BrowserStepRules.outlinePromptText(
                for: outline,
                fenceMarker: AccessibilitySnapshotFormatter.makeFenceMarker(),
                hidesPersonalNumbers: ScreenshotSensitiveContentMasker.isEnabled
            )
            // The page's words are now in the conversation: the turn counts
            // as having read outside content (memory, schedules).
            onReadScreenText()
            round.results.append((toolCall, outlineText, nil, false))
            let recordLine = "read the page's outline (\(outline.elements.count) elements)"
            recordBrowserStepInActionLog(actionKind: actionKind, summary: recordLine, element: nil, outline: outline, consentDecision: "read only", outcome: .performed)
            traceRecorder?.recordStep(kind: .readPage, recordLine: recordLine, outcome: .performed,
                                      screenshotTheModelSaw: latestCapture, hasBeforeFrame: false, awaitsAfterFrame: false)
        } catch {
            latestBrowserOutline = nil
            if case let .usersStep(reason) = BrowserStepRules.verdict(for: error) {
                handBrowserStepToUser(reason: reason, actionKind: actionKind, recordLine: traceRecordLine, traceKind: .readPage, element: nil, outline: nil, for: toolCall, round: &round)
                return
            }
            let reason: String
            switch BrowserStepRules.verdict(for: error) {
            case let .failedStep(why), let .unavailableNow(why), let .readTheOutlineAgain(why), let .stopAndReport(why), let .usersStep(why):
                reason = why
            }
            // Not read, like read_page: said why, the round goes on.
            round.results.append((toolCall, "not read: " + reason, nil, true))
            recordBrowserStepInActionLog(actionKind: actionKind, summary: traceRecordLine, element: nil, outline: nil, consentDecision: "refused: " + reason, outcome: .notPerformed)
            traceRecorder?.recordStep(kind: .readPage, recordLine: traceRecordLine, outcome: .refused, outcomeReason: reason,
                                      screenshotTheModelSaw: latestCapture, hasBeforeFrame: false, awaitsAfterFrame: false)
        }
    }

    /// browser_click: element N of the latest outline, scrolled into view
    /// by the extension, placed on screen with the page's web area from
    /// Accessibility (the extension's own placing only cross-checks it),
    /// found by Accessibility's hit test right there (inside the page, the
    /// same role and name as the outline), then clicked with a real pointer
    /// click through the gate like any click (consent, the mouse card,
    /// app levels, the action log). Anything uncertain is refused.
    private func clickBrowserOutlineElement(
        number elementNumber: Int,
        for toolCall: LanguageModelToolCall,
        round: inout RoundInProgress,
        approvalWaitSeconds approvalWaitSecondsInThisCall: inout TimeInterval,
        traceCaptureSeconds traceCaptureSecondsInThisCall: inout TimeInterval
    ) async {
        let actionKind = GuidanceToolDefinitions.browserClickToolName
        let recordLine = "click element \(elementNumber)"
        guard let lane = browserStepLaneForCall(actionKind: actionKind, recordLine: recordLine, traceKind: .click, for: toolCall, round: &round) else { return }
        guard let outline = latestBrowserOutline else {
            refuseBrowserStep(reason: BrowserStepRules.noOutlineYetReason, actionKind: actionKind, recordLine: recordLine, traceKind: .click, for: toolCall, round: &round)
            return
        }
        guard let element = outline.elements.first(where: { $0.number == elementNumber }) else {
            refuseBrowserStep(reason: BrowserStepRules.noSuchElementReason(elementNumber: elementNumber), actionKind: actionKind, recordLine: recordLine,
                              traceKind: .click, outline: outline, for: toolCall, round: &round)
            return
        }
        func refuse(_ reason: String) {
            refuseBrowserStep(reason: reason, actionKind: actionKind, recordLine: recordLine, traceKind: .click, element: element, outline: outline, for: toolCall, round: &round)
        }
        // A frame from a private website is the user's, before anything is asked of the page.
        if BrowserStepRules.isFrameFromAPrivateWebsite(element, isPrivateHost: { lane.isPrivateWebsite(host: $0) }) {
            handBrowserStepToUser(reason: BrowserStepRules.privateWebsiteUsersStepReason, actionKind: actionKind, recordLine: recordLine,
                                  traceKind: .click, element: element, outline: outline, for: toolCall, round: &round)
            return
        }
        // A secret field is the user's turn, as a click on a password field is.
        if let sensitiveField = BrowserStepRules.sensitiveField(of: element) {
            await waitForTheUsersTurnAtSecretField(sensitiveField, element: element, outline: outline, lane: lane, actionKind: actionKind,
                                                   recordLine: recordLine, traceKind: .click, for: toolCall, round: &round)
            return
        }
        // A link's own address: a private website is the user's step before
        // anything scrolls; another site may be clicked, then the run stops.
        var linkHostOnAnotherSite: String?
        if let linkHost = BrowserStepRules.linkHost(of: element) {
            if lane.isPrivateWebsite(host: linkHost) {
                handBrowserStepToUser(reason: BrowserStepRules.linkToPrivateWebsiteUsersStepReason, actionKind: actionKind, recordLine: recordLine,
                                      traceKind: .click, element: element, outline: outline, for: toolCall, round: &round)
                return
            }
            if !BrowserLaneHosts.areTheSame(linkHost, outline.pageHost) {
                linkHostOnAnotherSite = linkHost
            }
        }
        // Asleep or locked: nothing scrolls and nothing is captured.
        if let screenUnavailability = screen.currentScreenUnavailability() {
            stepLeftWaitingForApproval = recordLine
            endRoundBecauseScreenIsUnavailable(screenUnavailability, for: toolCall, traceKind: .click, traceRecordLine: recordLine, round: &round)
            return
        }
        // The browser's level (Settings) before the extension scrolls
        // anything: at Look only, nothing on the page moves.
        if let levelRefusal = screen.appAccessLevelRefusalForBrowserClick(inBrowser: lane.browserBundleIdentifier(of: outline)) {
            refuse(levelRefusal)
            return
        }
        // An earlier step's after frame is taken before anything scrolls.
        traceCaptureSecondsInThisCall += await takeTraceFrameForEarlierStepIfNeeded()
        guard await browserPageIsStillTheOutlines(lane: lane, outline: outline, actionKind: actionKind, recordLine: recordLine,
                                                  traceKind: .click, element: element, for: toolCall, round: &round) else { return }

        let location: BrowserLaneLocation
        do {
            location = try await lane.locate(elementNumber: elementNumber, in: outline)
        } catch {
            round.needsFreshScreenshot = true
            answerBrowserStepError(error, actionKind: actionKind, recordLine: recordLine, traceKind: .click, element: element, outline: outline, for: toolCall, round: &round)
            return
        }
        // Locating may have scrolled the page: the model's screenshot is old.
        round.needsFreshScreenshot = true
        guard !location.isCovered else {
            refuse(BrowserStepRules.coveredReason(elementNumber: elementNumber))
            return
        }
        guard location.isInViewport else {
            refuse(BrowserStepRules.notInViewReason(elementNumber: elementNumber))
            return
        }
        let captureForClick: CompanionScreenCapture
        do {
            captureForClick = try await screen.captureScreen()
        } catch let screenUnavailableError as ComputerUseScreenUnavailableError {
            stepLeftWaitingForApproval = recordLine
            endRoundBecauseScreenIsUnavailable(screenUnavailableError.unavailability, for: toolCall, traceKind: .click, traceRecordLine: recordLine, round: &round)
            return
        } catch {
            refuse("couldn't take a screenshot (\(error.localizedDescription)).")
            return
        }
        // The click's before frame in the trace is the screen as it is now.
        traceRecorder?.recordFrameTakenBeforeNextStep(captureForClick)

        guard let webArea = await lane.pageWebArea(of: outline),
              webArea.pageHost.map({ BrowserLaneHosts.areTheSame($0, outline.pageHost) }) ?? true,
              let accessibilityFrame = BrowserStepRules.accessibilityFrame(of: location, webAreaFrame: webArea.frameInCoreGraphicsGlobalCoordinates),
              BrowserStepRules.placementsAgree(accessibilityFrame: accessibilityFrame, location: location) else {
            refuse(BrowserStepRules.placementUncertainReason(elementNumber: elementNumber))
            return
        }
        let clickPoint = CGPoint(x: accessibilityFrame.midX, y: accessibilityFrame.midY)
        guard BrowserStepRules.isInsideThePage(clickPoint, webAreaFrame: webArea.frameInCoreGraphicsGlobalCoordinates) else {
            refuse(BrowserStepRules.outsideThePageReason(elementNumber: elementNumber))
            return
        }
        // Right before the click: what Accessibility finds at that point.
        let hitElements = await lane.accessibilityElementsAtPoint(clickPoint, inBrowserOf: outline)
        switch BrowserStepRules.hitTestVerdict(
            hitElements: hitElements,
            locatedFrame: accessibilityFrame,
            browserBundleIdentifier: lane.browserBundleIdentifier(of: outline),
            outlineElement: element
        ) {
        case .matches:
            break
        case .outsideThePage:
            refuse(BrowserStepRules.outsideThePageReason(elementNumber: elementNumber))
            return
        case .somethingElseIsThere:
            refuse(BrowserStepRules.somethingElseIsThereReason(elementNumber: elementNumber))
            return
        case .elementChanged:
            // Like an element gone: the numbers are stale, never retried.
            latestBrowserOutline = nil
            refuse(BrowserLaneError.elementChanged.explanation)
            return
        }
        guard let targetPixel = captureForClick.screenshotPixel(
            fromCoreGraphicsGlobalPoint: clickPoint,
            coreGraphicsDisplayBounds: screen.coreGraphicsDisplayBounds(of: captureForClick)
        ) else {
            refuse(BrowserStepRules.onAnotherScreenReason(elementNumber: elementNumber))
            return
        }
        // After a card (the mouse card or the consent card) the user took
        // time: the element is found and hit-tested again, and must be the
        // one approved, where it was.
        let approvedLocation = location
        let approvedFrame = accessibilityFrame
        let browserBundleIdentifier = lane.browserBundleIdentifier(of: outline)
        let recheckAfterAsking: @MainActor () async -> String? = {
            do {
                let hostNow = try await lane.activeTabHost(of: outline)
                guard BrowserLaneHosts.areTheSame(hostNow, outline.pageHost) else { return BrowserStepRules.pageChangedWhileTheUserDecidedReason }
                let freshLocation = try await lane.locate(elementNumber: elementNumber, in: outline)
                guard let freshWebArea = await lane.pageWebArea(of: outline),
                      BrowserStepRules.elementIsAsApproved(
                        approvedLocation: approvedLocation,
                        approvedFrame: approvedFrame,
                        freshLocation: freshLocation,
                        freshWebAreaFrame: freshWebArea.frameInCoreGraphicsGlobalCoordinates
                      ) else { return BrowserStepRules.pageChangedWhileTheUserDecidedReason }
                let freshHitElements = await lane.accessibilityElementsAtPoint(clickPoint, inBrowserOf: outline)
                guard BrowserStepRules.hitTestVerdict(
                    hitElements: freshHitElements,
                    locatedFrame: approvedFrame,
                    browserBundleIdentifier: browserBundleIdentifier,
                    outlineElement: element
                ) == .matches else { return BrowserStepRules.pageChangedWhileTheUserDecidedReason }
                // A link goes where it went when the user decided: the page
                // may have pointed it elsewhere meanwhile.
                if let approvedLinkHost = BrowserStepRules.linkHost(of: element) {
                    guard let freshLinkHost = BrowserPageMapBuilder.pageHost(fromWebAreaAddress: freshLocation.linkAddress),
                          BrowserLaneHosts.areTheSame(freshLinkHost, approvedLinkHost) else {
                        return BrowserStepRules.pageChangedWhileTheUserDecidedReason
                    }
                }
                return nil
            } catch {
                return BrowserStepRules.pageChangedWhileTheUserDecidedReason
            }
        }
        let hidesPersonalNumbers = ScreenshotSensitiveContentMasker.isEnabled
        let elementWords = BrowserStepRules.elementWords(element, hidesPersonalNumbers: hidesPersonalNumbers)
        let outcome = await performScreenAction(
            .click(screenshotPixel: targetPixel, label: BrowserStepRules.clickLabel(of: element, hidesPersonalNumbers: hidesPersonalNumbers), screenNumber: nil),
            repeatCount: 1,
            on: captureForClick,
            actionDescription: "click " + elementWords,
            for: toolCall,
            round: &round,
            approvalWaitSeconds: &approvalWaitSecondsInThisCall,
            traceCaptureSeconds: &traceCaptureSecondsInThisCall,
            browserClickRecheck: recheckAfterAsking
        )
        if outcome == .performed {
            await checkBrowserPageAfterStep(lane: lane, outline: outline, linkHostOnAnotherSite: linkHostOnAnotherSite, for: toolCall, round: &round)
        }
    }

    /// browser_fill (`fillText` set) or browser_scroll_to: through the gate
    /// (ScreenActionCoordinator) judged on the outline's element — a fill
    /// exactly as typing its text would be — then done by the extension.
    /// A secret field is the user's step, never typed instead.
    private func fillOrScrollToBrowserOutlineElement(
        number elementNumber: Int,
        fillText: String?,
        for toolCall: LanguageModelToolCall,
        round: inout RoundInProgress,
        approvalWaitSeconds approvalWaitSecondsInThisCall: inout TimeInterval,
        traceCaptureSeconds traceCaptureSecondsInThisCall: inout TimeInterval
    ) async {
        let isFill = fillText != nil
        let actionKind = isFill ? GuidanceToolDefinitions.browserFillToolName : GuidanceToolDefinitions.browserScrollToToolName
        let traceKind: ComputerUseRunTraceStep.Kind = isFill ? .type : .scroll
        // Typed text only as its length.
        let recordLine = fillText.map { "fill element \(elementNumber) with \($0.count) characters" } ?? "scroll to element \(elementNumber)"
        guard let lane = browserStepLaneForCall(actionKind: actionKind, recordLine: recordLine, traceKind: traceKind, typedText: fillText, for: toolCall, round: &round) else { return }
        guard let outline = latestBrowserOutline else {
            refuseBrowserStep(reason: BrowserStepRules.noOutlineYetReason, actionKind: actionKind, recordLine: recordLine, traceKind: traceKind, typedText: fillText,
                              for: toolCall, round: &round)
            return
        }
        guard let element = outline.elements.first(where: { $0.number == elementNumber }) else {
            refuseBrowserStep(reason: BrowserStepRules.noSuchElementReason(elementNumber: elementNumber), actionKind: actionKind, recordLine: recordLine,
                              traceKind: traceKind, outline: outline, typedText: fillText, for: toolCall, round: &round)
            return
        }
        // A frame from a private website is the user's, before anything is asked of the page.
        if BrowserStepRules.isFrameFromAPrivateWebsite(element, isPrivateHost: { lane.isPrivateWebsite(host: $0) }) {
            handBrowserStepToUser(reason: BrowserStepRules.privateWebsiteUsersStepReason, actionKind: actionKind, recordLine: recordLine,
                                  traceKind: traceKind, element: element, outline: outline, typedText: fillText, for: toolCall, round: &round)
            return
        }
        if isFill {
            // Password, one-time code, card, identity number, bank account,
            // a payment processor's frame: the user's, and never typed instead.
            if let sensitiveField = BrowserStepRules.sensitiveField(of: element) {
                await waitForTheUsersTurnAtSecretField(sensitiveField, element: element, outline: outline, lane: lane, actionKind: actionKind,
                                                       recordLine: recordLine, traceKind: traceKind, typedText: fillText, for: toolCall, round: &round)
                return
            }
            guard element.isFillable else {
                refuseBrowserStep(reason: "element \(elementNumber) isn't a text field browser_fill can set. use browser_click for it.", actionKind: actionKind,
                                  recordLine: recordLine, traceKind: traceKind, element: element, outline: outline, typedText: fillText, for: toolCall, round: &round)
                return
            }
        }
        if let screenUnavailability = screen.currentScreenUnavailability() {
            stepLeftWaitingForApproval = recordLine
            endRoundBecauseScreenIsUnavailable(screenUnavailability, for: toolCall, traceKind: traceKind, traceRecordLine: recordLine, typedText: fillText, round: &round)
            return
        }
        guard await browserPageIsStillTheOutlines(lane: lane, outline: outline, actionKind: actionKind, recordLine: recordLine,
                                                  traceKind: traceKind, element: element, typedText: fillText, for: toolCall, round: &round) else { return }

        let action: CompanionScreenAction = fillText.map {
            .fillBrowserField(elementNumber: elementNumber, fieldName: element.name, text: $0)
        } ?? .scrollBrowserElementIntoView(elementNumber: elementNumber, elementName: element.name)
        let deliveryNotes = BrowserStepDeliveryNotes()
        let target = BrowserElementStepTarget(
            elementFacts: BrowserStepRules.elementFacts(of: element, outline: outline, browserBundleIdentifier: lane.browserBundleIdentifier(of: outline)),
            deliver: { @MainActor in
                do {
                    if let fillText {
                        let fillResult = try await lane.fill(elementNumber: elementNumber, in: outline, text: fillText)
                        deliveryNotes.fieldHoldsTheText = fillResult.fieldHoldsTheText
                    } else {
                        _ = try await lane.locate(elementNumber: elementNumber, in: outline)
                    }
                    return .done
                } catch {
                    switch BrowserStepRules.verdict(for: error) {
                    case let .usersStep(reason):
                        return .usersStep(reason: reason)
                    case let .stopAndReport(reason):
                        deliveryNotes.stopAndReportReason = reason
                        return .refused(reason: reason)
                    case let .readTheOutlineAgain(reason):
                        deliveryNotes.outlineIsStale = true
                        return .refused(reason: reason)
                    case let .failedStep(reason), let .unavailableNow(reason):
                        return .refused(reason: reason)
                    }
                }
            }
        )
        let hidesPersonalNumbers = ScreenshotSensitiveContentMasker.isEnabled
        let elementWords = BrowserStepRules.elementWords(element, hidesPersonalNumbers: hidesPersonalNumbers)
        let outcome = await performScreenAction(
            action,
            repeatCount: 1,
            on: latestCapture,
            actionDescription: fillText.map { "fill \(elementWords) with \($0.count) characters" } ?? "scroll to \(elementWords)",
            for: toolCall,
            round: &round,
            approvalWaitSeconds: &approvalWaitSecondsInThisCall,
            traceCaptureSeconds: &traceCaptureSecondsInThisCall,
            browserElementTarget: target
        )
        if deliveryNotes.outlineIsStale {
            latestBrowserOutline = nil
        }
        if let stopAndReportReason = deliveryNotes.stopAndReportReason {
            latestBrowserOutline = nil
            round.ending = .summarize(reason: stopAndReportReason)
            if let lastResultIndex = round.results.indices.last, round.results[lastResultIndex].toolCall.toolCallIdentifier == toolCall.toolCallIdentifier {
                round.results[lastResultIndex].text += " " + Self.runEndedInstruction
            }
        }
        guard outcome == .performed else { return }
        if isFill, !deliveryNotes.fieldHoldsTheText, let lastResultIndex = round.results.indices.last {
            round.results[lastResultIndex].text += "\nthe field doesn't hold exactly that text now (the page may have changed or cut it): look at the screenshot."
        }
        await checkBrowserPageAfterStep(lane: lane, outline: outline, for: toolCall, round: &round)
    }

    /// A click_element that can't be done: a failed step, as any refused
    /// call is (the rest of the round doesn't run), with what to do instead.
    private func refuseBrowserPageElementClick(number elementNumber: Int, reason: String, for toolCall: LanguageModelToolCall, round: inout RoundInProgress) {
        round.aStepFailed = true
        round.results.append((toolCall, "Error: " + reason, nil, true))
        traceRecorder?.recordStep(
            kind: .click,
            recordLine: "click element \(elementNumber)",
            outcome: .refused,
            outcomeReason: reason,
            screenshotTheModelSaw: latestCapture,
            hasBeforeFrame: false,
            awaitsAfterFrame: false
        )
    }

    /// A call that would have looked at the screen while it's asleep,
    /// locked or another user's: nothing is captured or read, and the run
    /// ends at once as the user's step with why, as a refused step does.
    private func endRoundBecauseScreenIsUnavailable(
        _ unavailability: ComputerUseScreenUnavailability,
        for toolCall: LanguageModelToolCall,
        traceKind: ComputerUseRunTraceStep.Kind,
        traceRecordLine: String,
        typedText: String? = nil,
        round: inout RoundInProgress
    ) {
        screenUnavailabilityThatEndedTheRun = unavailability
        round.ending = .stopNow(spokenReason: unavailability.reason)
        round.results.append((toolCall, "Not executed: " + unavailability.reason, nil, true))
        traceRecorder?.recordStep(
            kind: traceKind,
            recordLine: traceRecordLine,
            outcome: .usersStep,
            outcomeReason: unavailability.reason,
            screenshotTheModelSaw: latestCapture,
            hasBeforeFrame: false,
            awaitsAfterFrame: false,
            typedText: typedText
        )
    }

    /// read_page: the page as fenced text for the model. Nothing is acted
    /// on and no screenshot is taken; a page that isn't read is said why,
    /// without stopping the round. The trace keeps only how many controls
    /// the page had, never its text.
    private func readBrowserPage(for toolCall: LanguageModelToolCall, round: inout RoundInProgress) async {
        switch await screen.readBrowserPage() {
        case let .page(pageMap):
            latestBrowserPageMap = pageMap
            let pageText = BrowserPageFormatter.promptText(
                for: pageMap,
                visibleFrame: pageMap.pageFrameInCoreGraphicsGlobalCoordinates,
                fenceMarker: AccessibilitySnapshotFormatter.makeFenceMarker(),
                hidesPersonalNumbers: ScreenshotSensitiveContentMasker.isEnabled
            )
            round.results.append((toolCall, pageText, nil, false))
            traceRecorder?.recordStep(
                kind: .readPage,
                recordLine: "read the page (\(pageMap.elements.count) elements)",
                outcome: .performed,
                screenshotTheModelSaw: latestCapture,
                hasBeforeFrame: false,
                awaitsAfterFrame: false
            )
        case let .notRead(reason):
            latestBrowserPageMap = nil
            round.results.append((toolCall, reason, nil, true))
            traceRecorder?.recordStep(
                kind: .readPage,
                recordLine: "page not read",
                outcome: .refused,
                outcomeReason: reason,
                screenshotTheModelSaw: latestCapture,
                hasBeforeFrame: false,
                awaitsAfterFrame: false
            )
        }
    }

    /// find_control or read_window_text after the request's rounds of only
    /// reading are used up.
    static let noReadingRoundsLeftReason = "not read: this request has used its \(ComputerUseRunLimits.maximumPageReadOnlyRounds) rounds of only reading. use the screenshot and the controls list."

    /// A refused call's name and reason in the trace, at most this long.
    static let maximumRefusedCallTraceCharacters = 200

    /// Why the trace shows a click held back as changed.
    static let targetChangedTraceReason = "that part of the screen changed since the screenshot, so nothing was done."

    /// Only while recording, when an earlier step in this round still needs
    /// its after: one more privacy-checked capture, which is also the next
    /// step's before. The model's screenshot (`latestCapture`) stays as it
    /// was, so the run's checks still compare against what the model saw.
    /// Returns the seconds it took.
    private func takeTraceFrameForEarlierStepIfNeeded() async -> TimeInterval {
        guard let traceRecorder, traceRecorder.hasStepAwaitingAfterFrame else { return 0 }
        // Asleep or locked: no capture (it could be the lock screen); the
        // earlier step goes without its after.
        guard !Task.isCancelled, screen.currentScreenUnavailability() == nil else {
            traceRecorder.giveUpOnAfterFrame()
            return 0
        }
        let captureStartedAt = Date()
        if let frameAfterEarlierStep = try? await screen.captureScreen() {
            traceRecorder.recordFrameAfterEarlierStep(frameAfterEarlierStep)
        } else {
            traceRecorder.giveUpOnAfterFrame()
        }
        return Date().timeIntervalSince(captureStartedAt)
    }

    /// Ends the current round: one fresh look at the screen after acting
    /// (on the last result), the guard's verdict, and every call's result.
    func finishRound(looksAtTheScreen: Bool = true) async -> ComputerUseStepResult {
        guard var round = roundInProgress else {
            return ComputerUseStepResult(resultBlocks: [], ending: nil)
        }
        roundInProgress = nil
        guard !round.runWasOverAtStart else {
            return ComputerUseStepResult(
                resultBlocks: round.results.map { Self.resultBlock(for: $0.toolCall, text: $0.text, image: $0.image, isError: $0.isError) },
                ending: nil
            )
        }

        var screenChanged: Bool?
        var settledCaptureForTrace: CompanionScreenCapture?
        let lookingStartedAt = Date()
        if looksAtTheScreen, round.needsFreshScreenshot, round.ending == nil, !round.results.isEmpty {
            do {
                let displayBeforeLook = latestCapture.displayID
                latestCapture = try await screen.captureScreenAfterSettling(previousCapture: latestCapture)
                settledCaptureForTrace = latestCapture
                let movedDisplays = latestCapture.displayID != displayBeforeLook
                if let fingerprintBeforeRound = round.fingerprintBeforeRound,
                   let fingerprintAfterRound = ScreenshotFingerprint(jpegData: latestCapture.imageData) {
                    screenChanged = fingerprintAfterRound.differs(from: fingerprintBeforeRound)
                }
                let lastIndex = round.results.count - 1
                // Two displays' pictures can't be compared.
                if movedDisplays { screenChanged = true }
                let changeNote = movedDisplays
                    ? " " + ComputerUseDisplayChoice.movedToAnotherDisplayNote
                    : screenChanged.map { $0 ? " the screen changed." : " nothing visible changed on the screen." } ?? ""
                // A held step's result gets the screenshot (once per round),
                // its target marked on the picture the agent is sent.
                let screenshotResultIndex: Int
                if let heldStep = round.heldStepForCheck {
                    screenshotResultIndex = heldStep.resultIndex
                    let markedImageData = heldStep.targetScreenshotPixel
                        .flatMap { HighImpactStepCheck.targetPixel($0, on: heldStep.captureBeforeStep, movedTo: latestCapture) }
                        .flatMap { HighImpactStepCheck.markedScreenshot(jpegData: latestCapture.imageData, targetPixel: $0) }
                    round.results[screenshotResultIndex].text = heldStep.partlyRepeatedNote + HighImpactStepCheck.heldResultText(
                        effect: heldStep.effect,
                        attachment: markedImageData == nil ? .screenOnly : .targetMarked
                    )
                    round.results[screenshotResultIndex].image = LanguageModelImage(
                        data: markedImageData ?? latestCapture.imageData,
                        label: screenshotImage(of: latestCapture).label
                    )
                } else {
                    screenshotResultIndex = lastIndex
                    round.results[lastIndex].text += changeNote + " here's the screen now."
                    round.results[lastIndex].image = screenshotImage(of: latestCapture)
                }
                if let interfaceDescription = await screen.describeInterface(on: latestCapture) {
                    round.results[screenshotResultIndex].text += "\n\n" + interfaceDescription
                }
            } catch let screenUnavailableError as ComputerUseScreenUnavailableError {
                // The round's steps were done; the screen went away before
                // the look, so none is sent and the run ends as the user's step.
                let unavailability = screenUnavailableError.unavailability
                screenUnavailabilityThatEndedTheRun = unavailability
                round.ending = .stopNow(spokenReason: unavailability.reason)
                round.results[round.results.count - 1].text += " (no screenshot afterwards: \(unavailability.reason))"
            } catch {
                round.results[round.results.count - 1].text += " (couldn't take a screenshot afterwards: \(error.localizedDescription))"
            }
        }
        let timeSpentLooking = Date().timeIntervalSince(lookingStartedAt)
        await finishTraceRound(settledCapture: settledCaptureForTrace)
        let onlyWaited = round.waited && !round.didSomethingOtherThanWait && !round.aStepFailed
        // Reading the page acts on nothing, so a round that only read it
        // isn't a step (nor a failure in a row); the request's time still holds.
        let onlyReadThePage = round.readThePage && !round.waited && !round.didSomethingOtherThanWait && !round.aStepFailed
        // A round that only waited uses no active time, its look included.
        if !onlyWaited {
            requestBudget.recordActiveTime(seconds: timeSpentLooking)
        }

        // A round whose only acting step was held: no step used and no
        // failure in a row (the check round after it counts).
        // A round that only gave way to the user's words is the same: the
        // model's next round, with their words, counts.
        let onlyHeldAStep = (round.heldAStepForCheck || round.yieldedToTheUsersWords) && !round.countedAsStep && !round.aStepFailed
        if round.ending == nil {
            let guardVerdict = onlyReadThePage
                ? loopGuard.recordPageReadOnlyRound()
                : onlyHeldAStep
                ? loopGuard.recordHoldOnlyRound()
                : loopGuard.recordStep(
                    actions: round.performedActions,
                    anyStepFailed: round.aStepFailed,
                    screenChanged: screenChanged,
                    onlyWaited: onlyWaited,
                    alreadyCountedAsStep: round.countedAsStep
                )
            switch guardVerdict {
            case let .keepGoing(note):
                if let note, !round.results.isEmpty {
                    round.results[round.results.count - 1].text += "\n\n" + note
                }
            case let .stopAndSummarize(reason):
                round.ending = .summarize(reason: reason)
                if !round.results.isEmpty {
                    round.results[round.results.count - 1].text += "\n\nthe run stopped because \(reason). " + Self.runEndedInstruction
                }
            }
        }
        hasEnded = round.ending != nil
        ending = ending ?? round.ending
        lastRoundHadFailure = round.aStepFailed

        // Where a step's time goes, for tuning (never what's on screen).
        companionLogger.info("Computer use step \(round.stepNumber, privacy: .public): \(round.results.count, privacy: .public) calls, acting \(Int(round.timeSpentActing * 1000), privacy: .public) ms (approval cards \(Int(round.approvalWaitSeconds * 1000), privacy: .public) ms), settling and looking \(Int(timeSpentLooking * 1000), privacy: .public) ms, whole step \(Int(Date().timeIntervalSince(round.startedAt) * 1000), privacy: .public) ms")

        return ComputerUseStepResult(
            resultBlocks: round.results.map { Self.resultBlock(for: $0.toolCall, text: $0.text, image: $0.image, isError: $0.isError) },
            ending: round.ending,
            heldAStepForCheck: round.heldAStepForCheck
        )
    }

    /// A fresh look at the screen outside any step (the screen agent's check
    /// before "done"): the privacy-checked capture at the model's size, with
    /// the window's controls; nil when the screen can't be looked at now.
    func freshLookOutsideAStep() async -> (image: LanguageModelImage, interfaceDescription: String?)? {
        guard !hasEnded, screen.currentScreenUnavailability() == nil else { return nil }
        guard let freshCapture = try? await screen.captureScreen() else { return nil }
        latestCapture = freshCapture
        return (screenshotImage(of: freshCapture), await screen.describeInterface(on: freshCapture))
    }

    /// The round's settled look is the last step's after. With none (the
    /// run ended, or the report round, which looks no more), a plain
    /// capture — only while recording, and never once the user stopped it or
    /// the Mac slept or locked.
    private func finishTraceRound(settledCapture: CompanionScreenCapture?) async {
        guard let traceRecorder, traceRecorder.finishRound(settledCapture: settledCapture) else { return }
        guard !Task.isCancelled, screenUnavailabilityThatEndedTheRun == nil, screen.currentScreenUnavailability() == nil,
              let finalCapture = try? await screen.captureScreen() else {
            traceRecorder.giveUpOnAfterFrame()
            return
        }
        traceRecorder.recordFinalAfterFrame(finalCapture)
    }

    /// Clicks this close count as the same click (in screenshot pixels).
    static let sameClickTargetDistanceInPixels: CGFloat = 12

    /// Where a click-like action lands (a drag: where it picks up). Scrolls,
    /// pointer moves, typing, keys and opening things aren't checked.
    static func clickTargetPixel(of action: CompanionScreenAction) -> CGPoint? {
        switch action {
        case let .click(screenshotPixel, _, _), let .doubleClick(screenshotPixel, _, _),
             let .rightClick(screenshotPixel, _, _), let .tripleClick(screenshotPixel, _, _):
            return screenshotPixel
        case let .drag(startPixel, _, _):
            return startPixel
        case let .withModifierKeys(_, innerAction):
            return clickTargetPixel(of: innerAction)
        case .scroll, .moveMouse, .type, .key, .openApplication, .openWebsite, .writeClipboard, .chooseMenuItem,
             .pressElement, .setElementText, .fillBrowserField, .scrollBrowserElementIntoView:
            return nil
        }
    }

    private func screenshotImage(of capture: CompanionScreenCapture) -> LanguageModelImage {
        LanguageModelImage(
            data: capture.imageData,
            label: "the user's screen now" + coordinateConvention.screenshotLabelSuffix(
                sentImageWidthInPixels: capture.screenshotWidthInPixels,
                sentImageHeightInPixels: capture.screenshotHeightInPixels
            )
        )
    }

    private static func resultBlock(for toolCall: LanguageModelToolCall, text: String, image: LanguageModelImage?, isError: Bool) -> LanguageModelContentBlock {
        .computerToolResult(LanguageModelComputerToolResult(
            toolCallIdentifier: toolCall.toolCallIdentifier,
            toolName: toolCall.toolName,
            resultText: text,
            image: image,
            isError: isError,
            toolsetName: toolCall.toolsetName
        ))
    }
}

/// How a live screen takes its pictures and reads the window in front; replaced in tests, which never call
/// ScreenCaptureKit or Accessibility.
struct ComputerUseScreenCapturer {
    var captureDisplay: @MainActor (_ displayID: CGDirectDisplayID, _ visionProfile: ModelVisionProfile, _ appliesPrivacyChecks: Bool) async throws -> CompanionScreenCapture
    var captureComparisonFrame: @MainActor (_ capture: CompanionScreenCapture) async throws -> Data
    var captureZoomedRegion: @MainActor (_ capture: CompanionScreenCapture, _ regionInScreenshotPixels: CGRect) async throws -> Data
    var snapshotOfFrontmostWindow: @MainActor () async -> AccessibilitySnapshot?
    var sleepWhileSettling: @MainActor (_ seconds: TimeInterval) async throws -> Void
    /// The front window to follow to another display (nil: stay), and the
    /// displays connected now. A run never follows in tests unless told to.
    var frontmostWindowFrameToFollow: @MainActor () async -> CGRect? = { nil }
    var connectedDisplays: @MainActor () -> [ComputerUseDisplay] = { [] }
    /// The app in front, and the run's own app window read with a handle
    /// for each control (front or not). Tests read none.
    var frontmostRunApplication: @MainActor () -> ComputerUseRunApplication? = { nil }
    var snapshotOfApplicationWindow: @MainActor (_ application: ComputerUseRunApplication, _ isInFront: Bool) async -> AccessibilityApplicationWindowSnapshot? = { _, _ in nil }
    /// A running app by bundle id (the app open_application opened).
    var runningApplicationWithBundleIdentifier: @MainActor (_ bundleIdentifier: String) -> ComputerUseRunApplication? = { _ in nil }

    /// CompanionScreenCaptureUtility, AccessibilitySnapshotter and Task.sleep.
    static let live = ComputerUseScreenCapturer(
        captureDisplay: { displayID, visionProfile, appliesPrivacyChecks in
            try await CompanionScreenCaptureUtility.captureDisplayAsJPEG(
                displayID: displayID,
                visionProfile: visionProfile,
                appliesPrivacyChecks: appliesPrivacyChecks
            )
        },
        captureComparisonFrame: { capture in
            try await CompanionScreenCaptureUtility.captureComparisonFrame(like: capture)
        },
        captureZoomedRegion: { capture, regionInScreenshotPixels in
            try await CompanionScreenCaptureUtility.captureZoomedRegionAsJPEG(of: capture, regionInScreenshotPixels: regionInScreenshotPixels)
        },
        snapshotOfFrontmostWindow: {
            await AccessibilitySnapshotter.snapshotOfFrontmostWindow()
        },
        sleepWhileSettling: { seconds in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        },
        frontmostWindowFrameToFollow: {
            await ComputerUseDisplayChoice.frontmostWindowFrameToFollow()
        },
        connectedDisplays: {
            ComputerUseDisplayChoice.connectedDisplays()
        },
        frontmostRunApplication: {
            AccessibilitySnapshotter.frontmostRunApplication()
        },
        snapshotOfApplicationWindow: { application, isInFront in
            await AccessibilitySnapshotter.snapshot(ofApplication: application, isInFront: isInFront)
        },
        runningApplicationWithBundleIdentifier: { bundleIdentifier in
            AccessibilitySnapshotter.runningRunApplication(bundleIdentifier: bundleIdentifier)
        }
    )
}

/// The real screen: captures the display the run started on and acts
/// through ScreenActionCoordinator (consent, preview, Esc, the action log).
@MainActor
final class ComputerUseLiveScreen: ComputerUseScreen {
    /// Wait this long after acting before the first look, then until two
    /// looks this far apart match (at most `maximumSettleSeconds`).
    static let firstSettleDelaySeconds = 0.25
    static let settleCheckIntervalSeconds = 0.15
    static let maximumSettleSeconds = 1.5

    private let screenActionCoordinator: ScreenActionCoordinator
    private let visionProfile: ModelVisionProfile
    private var coordinateConvention: ModelCoordinateConvention { visionProfile.coordinateConvention }
    /// The display screenshots are taken of: the one the run started on,
    /// then whichever holds most of the front app's window.
    private(set) var displayID: CGDirectDisplayID
    var currentDisplayIdentifier: CGDirectDisplayID? { displayID }
    private let userUtterance: String
    /// The user's words to the run while it works, judged after
    /// `userUtterance` for every step (nil: none can come).
    private let steering: ScreenAgentSteering?
    /// The user's app levels, told to the screen agent up front.
    private let appAccessLevelStore: AppAccessLevelStore
    private let turnToken: ScreenActionTurnToken
    private let runApproval: ComputerUseRunApproval
    /// Where read_page reads the page (the browser extension when the
    /// browser in front is connected, else Accessibility); it keeps the
    /// latest map's elements.
    let browserPageSource: BrowserPageSource
    /// The only way this screen captures or reads the window in front.
    private let capturer: ComputerUseScreenCapturer
    /// The Elf's tool context a terminal line or a protected save asks on
    /// the approval card for (set by the screen agent as its run starts).
    private var approvalCardContext: ElfToolContext?

    func useForApprovalCards(_ toolContext: ElfToolContext) {
        approvalCardContext = toolContext
    }

    init(
        screenActionCoordinator: ScreenActionCoordinator,
        visionProfile: ModelVisionProfile,
        displayID: CGDirectDisplayID,
        userUtterance: String,
        turnToken: ScreenActionTurnToken,
        // Shared by every sub-task of one request, so "Ask first" asks once
        // per app for the request, not once per sub-task.
        runApproval: ComputerUseRunApproval,
        browserPageSource: BrowserPageSource? = nil,
        capturer: ComputerUseScreenCapturer = .live,
        steering: ScreenAgentSteering? = nil,
        appAccessLevelStore: AppAccessLevelStore = .shared
    ) {
        self.appAccessLevelStore = appAccessLevelStore
        self.steering = steering
        self.browserPageSource = browserPageSource ?? CompositeBrowserPageSource()
        self.runApproval = runApproval
        self.screenActionCoordinator = screenActionCoordinator
        self.visionProfile = visionProfile
        self.displayID = displayID
        self.userUtterance = userUtterance
        self.turnToken = turnToken
        self.capturer = capturer
        self.userUsedMouseOrKeyboardSinceRunsLastStep = { [weak screenActionCoordinator] in
            screenActionCoordinator?.userUsedMouseOrKeyboardSinceLastComputerUseStep() ?? false
        }
        // The unit-test host never talks to a real browser.
        self.browserStepLane = CompanionManager.isRunningUnitTests ? nil : LiveBrowserStepLane()
    }

    /// The gate every capture of this screen passes, before it starts and
    /// again once its picture is in: a screen that's asleep, locked or
    /// another user's is never captured, and a picture taken while it went
    /// away (it could be the lock screen) is dropped, never sent or recorded.
    private func throwIfScreenIsUnavailable() throws {
        if let unavailability = screenActionCoordinator.currentScreenUnavailability() {
            throw ComputerUseScreenUnavailableError(unavailability: unavailability)
        }
    }

    private func uncheckedFrame() async throws -> CompanionScreenCapture {
        try throwIfScreenIsUnavailable()
        return try await capturer.captureDisplay(displayID, visionProfile, false)
    }

    /// The window's controls read at the same moment as a screenshot, for
    /// that screenshot — reading them alongside the capture (its privacy
    /// checks take a moment) instead of after it saves up to 0.3 s a step.
    private var interfaceSnapshotForCapture: (capturedImageData: Data, snapshot: AccessibilityApplicationWindowSnapshot?)?

    /// The controls of the latest list the model was shown, by id, for
    /// press_control and set_text.
    let elementRegistry = AccessibilityElementRegistry()
    /// The app this run works in (AccessibilityRunApplicationWindow).
    private(set) var runApplication: ComputerUseRunApplication?

    /// A step of the run's own that fired since the last look and may have
    /// brought another app up; the next look moves the run's app to it.
    private enum RunsOwnFrontChange {
        /// open_application or open_website: the app it opened.
        case openedApplication(bundleIdentifier: String?)
        /// A click, press, key or menu command: the app in front, unless
        /// the user used the mouse or keyboard since (it may be theirs).
        case mayHaveActivatedAnApplication
    }
    private var runsOwnFrontChangeSinceLastLook: RunsOwnFrontChange?
    /// Whether the user used the mouse or keyboard since the run's last
    /// step ended (tests set their own).
    var userUsedMouseOrKeyboardSinceRunsLastStep: @MainActor () -> Bool

    func registeredElement(for identifier: String) -> AccessibilityRegisteredElement? {
        elementRegistry.element(for: identifier)
    }

    /// After each of the run's steps: one that fired and may have brought
    /// another app up moves the run's app at the next look. The user's own
    /// switching never does.
    func noteRunsOwnStep(_ action: CompanionScreenAction, performance: ComputerUseStepPerformance) {
        guard performance.outcome == .performed,
              AccessibilityRunApplicationWindow.mayBringAnotherApplicationUp(action) else { return }
        switch action.withoutModifierKeys {
        case .openApplication, .openWebsite:
            runsOwnFrontChangeSinceLastLook = .openedApplication(bundleIdentifier: performance.receipt?.applicationBundleIdentifier)
        default:
            runsOwnFrontChangeSinceLastLook = .mayHaveActivatedAnApplication
        }
    }

    /// The app a step of the run's own brought up since the last look, or nil.
    private func applicationBroughtUpByRunsOwnStep(frontmost frontmostApplication: ComputerUseRunApplication?) -> ComputerUseRunApplication? {
        defer { runsOwnFrontChangeSinceLastLook = nil }
        switch runsOwnFrontChangeSinceLastLook {
        case nil:
            return nil
        case let .openedApplication(bundleIdentifier):
            guard let bundleIdentifier else {
                return userUsedMouseOrKeyboardSinceRunsLastStep() ? nil : frontmostApplication
            }
            if frontmostApplication?.bundleIdentifier == bundleIdentifier { return frontmostApplication }
            return capturer.runningApplicationWithBundleIdentifier(bundleIdentifier)
        case .mayHaveActivatedAnApplication:
            return userUsedMouseOrKeyboardSinceRunsLastStep() ? nil : frontmostApplication
        }
    }

    /// The controls to list beside a screenshot: the run's own app window
    /// with ids (front or not), or — for a browser, or when it can't be read
    /// that way — the window in front as before, without ids.
    private func readInterfaceSnapshot() async -> AccessibilityApplicationWindowSnapshot? {
        let frontmostApplication = capturer.frontmostRunApplication()
        runApplication = AccessibilityRunApplicationWindow.runApplication(
            current: runApplication,
            frontmost: frontmostApplication,
            broughtUpByRunsOwnStep: applicationBroughtUpByRunsOwnStep(frontmost: frontmostApplication),
            mayRead: { application in
                AccessibilityRunApplicationWindow.refusalReason(
                    for: application,
                    ownProcessIdentifier: ProcessInfo.processInfo.processIdentifier,
                    isPrivacyBlocked: ScreenCapturePrivacyBlocklist.shared.isBlocked(bundleIdentifier: application.bundleIdentifier)
                ) == nil
            }
        )
        if let runApplication, !AccessibilityElementLocator.isBrowser(bundleIdentifier: runApplication.bundleIdentifier),
           let windowSnapshot = await capturer.snapshotOfApplicationWindow(runApplication, runApplication == frontmostApplication) {
            return windowSnapshot
        }
        return await capturer.snapshotOfFrontmostWindow().map { snapshot in
            AccessibilityApplicationWindowSnapshot(snapshot: snapshot, controls: [], isInFront: true)
        }
    }

    func captureScreen() async throws -> CompanionScreenCapture {
        try throwIfScreenIsUnavailable()
        // Follow the app's window to the display it's on now.
        displayID = ComputerUseDisplayChoice.displayIdentifier(
            forWindowFrame: await capturer.frontmostWindowFrameToFollow(),
            displays: capturer.connectedDisplays(),
            pinnedDisplayIdentifier: displayID
        )
        async let interfaceSnapshot = readInterfaceSnapshot()
        let sentCapture = try await capturer.captureDisplay(displayID, visionProfile, true)
        let snapshotForSentCapture = await interfaceSnapshot
        // Checked again once both are in, so a dropped capture's controls
        // are never kept for describeInterface either.
        try throwIfScreenIsUnavailable()
        interfaceSnapshotForCapture = (sentCapture.imageData, snapshotForSentCapture)
        return sentCapture
    }

    func targetRegionChanged(since capture: CompanionScreenCapture, aroundScreenshotPixel screenshotPixel: CGPoint) async -> Bool {
        // Nothing is captured while the screen is away, nor compared with a
        // frame taken as it went away: the step that follows is refused by
        // the coordinator for the same reason.
        guard screenActionCoordinator.currentScreenUnavailability() == nil else { return false }
        // The screenshot the model saw, before masking, against the screen now
        // with the same windows left out.
        guard let comparisonImageData = capture.comparisonImageData,
              let currentFrameData = try? await capturer.captureComparisonFrame(capture),
              screenActionCoordinator.currentScreenUnavailability() == nil else { return false }
        let pixelsPerPoint = CGFloat(capture.screenshotWidthInPixels) / CGFloat(max(capture.displayWidthInPoints, 1))
        return ScreenshotRegionComparison.isStale(
            beforeJPEG: comparisonImageData,
            afterJPEG: currentFrameData,
            aroundScreenshotPixel: screenshotPixel,
            regionRadiusInPixels: ScreenshotRegionComparison.regionRadiusInPoints * pixelsPerPoint
        )
    }

    func captureScreenAfterSettling(previousCapture: CompanionScreenCapture) async throws -> CompanionScreenCapture {
        // Frames compared while waiting skip the privacy checks (they're
        // only compared, never sent); the one that's sent is taken after,
        // by captureScreen, so it's checked before and after like any other.
        func settleCheckFrame() async throws -> CompanionScreenCapture {
            try await uncheckedFrame()
        }
        try await capturer.sleepWhileSettling(Self.firstSettleDelaySeconds)
        var latestFrame = try await settleCheckFrame()
        let settleDeadline = Date().addingTimeInterval(Self.maximumSettleSeconds - Self.firstSettleDelaySeconds)
        while Date() < settleDeadline {
            try await capturer.sleepWhileSettling(Self.settleCheckIntervalSeconds)
            let nextFrame = try await settleCheckFrame()
            defer { latestFrame = nextFrame }
            guard let latestFingerprint = ScreenshotFingerprint(jpegData: latestFrame.imageData),
                  let nextFingerprint = ScreenshotFingerprint(jpegData: nextFrame.imageData),
                  latestFingerprint.differs(from: nextFingerprint) else { break }
        }
        return try await captureScreen()
    }

    func captureZoomedRegion(_ regionInScreenshotPixels: CGRect, of capture: CompanionScreenCapture) async throws -> Data {
        try throwIfScreenIsUnavailable()
        let zoomedImageData = try await capturer.captureZoomedRegion(capture, regionInScreenshotPixels)
        try throwIfScreenIsUnavailable()
        return zoomedImageData
    }

    func perform(_ action: CompanionScreenAction, on capture: CompanionScreenCapture, stepDescription: String) async -> ComputerUseStepPerformance {
        await perform(action, on: capture, stepDescription: stepDescription, highImpactContext: ComputerUseHighImpactContext())
    }

    func perform(_ action: CompanionScreenAction, on capture: CompanionScreenCapture, stepDescription: String, highImpactContext: ComputerUseHighImpactContext) async -> ComputerUseStepPerformance {
        let stepPerformance = await screenActionCoordinator.performActionInComputerUseRun(
            action,
            screenCapture: capture,
            userUtterance: userUtterance,
            steeringWords: steering?.receivedWords ?? [],
            turnToken: turnToken,
            runApproval: runApproval,
            stepDescription: stepDescription,
            registeredElement: action.elementIdentifier.flatMap { elementRegistry.element(for: $0) },
            highImpactContext: highImpactContext,
            runApplication: runApplication,
            approvalCardContext: approvalCardContext
        )
        noteRunsOwnStep(action, performance: stepPerformance)
        return stepPerformance
    }

    var appAccessLevelsLine: String? {
        appAccessLevelStore.screenAgentPromptLine()
    }

    /// The browser in front's extension, for browser steps (nil in the unit-test host).
    var browserStepLane: BrowserStepLane?

    func recordBrowserStepInActionLog(_ entry: ComputerUseAuditEntry) {
        screenActionCoordinator.recordComputerUseAuditEntry(entry)
    }

    func beginUsersTurn(text: String) -> UUID {
        screenActionCoordinator.beginUsersTurn(text: text)
    }

    func usersTurnWasContinued(_ turnIdentifier: UUID) -> Bool {
        screenActionCoordinator.usersTurnWasContinued(turnIdentifier)
    }

    func endUsersTurn(_ turnIdentifier: UUID, resumesTheRun: Bool) {
        screenActionCoordinator.endUsersTurn(turnIdentifier, resumesTheRun: resumesTheRun)
    }

    func noteWebPageControlFacts(_ webPageControlFacts: WebPageControlFacts) {
        screenActionCoordinator.webPageControlFactsForPointerSteps = webPageControlFacts
    }

    func waitDuringTheUsersTurn(seconds: Double) async throws {
        try await screenActionCoordinator.waitInComputerUseRun(seconds: seconds)
    }

    func usersTurnFocus() async -> ComputerUseUsersTurnFocus? {
        guard let frontmostApplication = NSWorkspace.shared.frontmostApplication else { return nil }
        let focusedFacts = await AccessibilityElementLocator.focusedElementFacts()
        return ComputerUseUsersTurnFocus(
            applicationBundleIdentifier: frontmostApplication.bundleIdentifier,
            applicationName: frontmostApplication.localizedName,
            webPageHost: focusedFacts?.webPageHost,
            focusedFieldIsSecure: focusedFacts?.isSecureTextField == true,
            focusedElementIsReadable: focusedFacts != nil
        )
    }

    func appAccessLevelRefusalForBrowserClick(inBrowser browserBundleIdentifier: String?) -> String? {
        guard let browserBundleIdentifier else { return nil }
        let browserLevel = screenActionCoordinator.appAccessLevelOfApplication(browserBundleIdentifier)
        let anyClick = CompanionScreenAction.click(screenshotPixel: .zero, label: nil, screenNumber: nil)
        guard !AppAccessLevelPolicy.allows(browserLevel, anyClick) else { return nil }
        return ScreenActionCoordinator.appAccessLevelRefusalForTheScreenAgent(AppAccessLevelPolicy.refusalText(
            applicationName: screenActionCoordinator.applicationDisplayName(browserBundleIdentifier),
            level: browserLevel
        ))
    }

    func performBrowserClick(
        _ action: CompanionScreenAction,
        on capture: CompanionScreenCapture,
        stepDescription: String,
        highImpactContext: ComputerUseHighImpactContext,
        recheckAfterAsking: @escaping @MainActor () async -> String?
    ) async -> ComputerUseStepPerformance {
        let stepPerformance = await screenActionCoordinator.performActionInComputerUseRun(
            action,
            screenCapture: capture,
            userUtterance: userUtterance,
            steeringWords: steering?.receivedWords ?? [],
            turnToken: turnToken,
            runApproval: runApproval,
            stepDescription: stepDescription,
            highImpactContext: highImpactContext,
            runApplication: runApplication,
            recheckBrowserClickAfterAsking: recheckAfterAsking,
            approvalCardContext: approvalCardContext
        )
        noteRunsOwnStep(action, performance: stepPerformance)
        return stepPerformance
    }

    func performBrowserElementStep(
        _ action: CompanionScreenAction,
        target: BrowserElementStepTarget,
        on capture: CompanionScreenCapture,
        stepDescription: String,
        highImpactContext: ComputerUseHighImpactContext
    ) async -> ComputerUseStepPerformance {
        await screenActionCoordinator.performActionInComputerUseRun(
            action,
            screenCapture: capture,
            userUtterance: userUtterance,
            steeringWords: steering?.receivedWords ?? [],
            turnToken: turnToken,
            runApproval: runApproval,
            stepDescription: stepDescription,
            highImpactContext: highImpactContext,
            runApplication: runApplication,
            browserElementTarget: target,
            approvalCardContext: approvalCardContext
        )
    }

    func waitWhileTheUserAddressesTheRun() async -> TimeInterval {
        await screenActionCoordinator.waitWhileTheUserAddressesTheRun()
    }

    func pointerLocationInScreenshotPixels(on capture: CompanionScreenCapture) -> CGPoint? {
        let pointerLocation = NSEvent.mouseLocation
        guard capture.displayFrame.contains(pointerLocation) else { return nil }
        return capture.screenshotPixel(fromAppKitGlobalPoint: pointerLocation)
    }

    /// Waits as long as the model asked, with the pill saying so; Esc (the
    /// turn's cancellation) ends it at once.
    /// The Mac sleeping or locking ends it at once too.
    func wait(seconds: Double) async throws {
        screenActionCoordinator.showComputerUseRunWaiting(summary: Self.waitingSummary(seconds: seconds))
        try await screenActionCoordinator.waitInComputerUseRun(seconds: seconds)
    }

    /// "waiting 45 s for the screen", "waiting 2 min for the screen".
    nonisolated static func waitingSummary(seconds: Double) -> String {
        let roundedSeconds = Int(seconds.rounded())
        if roundedSeconds >= 60 {
            let minutes = Double(roundedSeconds) / 60
            let minutesText = minutes == minutes.rounded() ? "\(Int(minutes))" : String(format: "%.1f", minutes)
            return String(
                localized: "waiting \(minutesText) min for the screen",
                comment: "Status pill while the screen agent waits. The argument is minutes, e.g. 2 or 1.5."
            )
        }
        return String(
            localized: "waiting \(roundedSeconds) s for the screen",
            comment: "Status pill while the screen agent waits. The argument is seconds."
        )
    }

    func currentScreenUnavailability() -> ComputerUseScreenUnavailability? {
        screenActionCoordinator.currentScreenUnavailability()
    }

    func readBrowserPage() async -> BrowserPageReading {
        await browserPageSource.readPage()
    }

    func findControls(matching text: String, on capture: CompanionScreenCapture) async -> ComputerUseScreenTextReading {
        let frontmost = AccessibilitySnapshotter.frontmostApplicationForReading()
        if let refusalReason = frontmost.refusalReason { return .notRead(reason: refusalReason) }
        guard let frontmostApplication = frontmost.application,
              let wholeWindow = await AccessibilitySnapshotter.wholeWindowSnapshot(
                ofApplicationWithProcessIdentifier: frontmostApplication.processIdentifier,
                applicationName: frontmostApplication.localizedName
              ),
              // Gated like a capture: dropped if the screen went away meanwhile.
              screenActionCoordinator.currentScreenUnavailability() == nil else {
            return .notRead(reason: AccessibilityControlSearch.noWindowReason)
        }
        return .read(AccessibilityControlSearch.findControlResultText(
            matching: text,
            in: wholeWindow.snapshot,
            screenCapture: capture,
            convention: coordinateConvention,
            hidesPersonalNumbers: ScreenshotSensitiveContentMasker.isEnabled
        ))
    }

    func clipboardReadRefusal() -> String? {
        AccessibilitySnapshotter.frontmostApplicationForReading().refusalReason
    }

    func menuPathRefusal(for path: [String]) async -> (text: String, listsScreenText: Bool)? {
        // Nothing is read while the screen is locked, asleep or another user's.
        guard screenActionCoordinator.currentScreenUnavailability() == nil else { return nil }
        if let browserMenuRefusal = MenuBarPathResolver.browserMenuRefusal(
            for: path,
            isBrowser: AccessibilityElementLocator.isBrowser(bundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        ) {
            return (browserMenuRefusal, false)
        }
        guard let resolved = await MenuBarCommandPerformer.resolveInFrontmostApplication(path: path) else { return nil }
        let listsAvailableTitles = !resolved.isBrowser
        guard let refusalText = MenuBarPathResolver.refusalText(
            for: resolved.resolution,
            listsAvailableTitles: listsAvailableTitles,
            hidesPersonalNumbers: ScreenshotSensitiveContentMasker.isEnabled
        ) else { return nil }
        return (refusalText, listsAvailableTitles)
    }

    func readWindowText() async -> ComputerUseScreenTextReading {
        let frontmost = AccessibilitySnapshotter.frontmostApplicationForReading()
        if let refusalReason = frontmost.refusalReason { return .notRead(reason: refusalReason) }
        guard let frontmostApplication = frontmost.application,
              let windowText = await AccessibilitySnapshotter.windowText(
                ofApplicationWithProcessIdentifier: frontmostApplication.processIdentifier,
                applicationName: frontmostApplication.localizedName
              ),
              screenActionCoordinator.currentScreenUnavailability() == nil else {
            return .notRead(reason: "the window in front has no text Accessibility can read; use the screenshot.")
        }
        // Secure Event Input may have come on during the read.
        if IsSecureEventInputEnabled() { return .notRead(reason: AccessibilityControlSearch.secureEventInputReason) }
        return .read(AccessibilityControlSearch.readWindowTextResultText(
            windowText: windowText.text,
            applicationName: frontmostApplication.localizedName,
            windowTitle: windowText.windowTitle,
            hidesPersonalNumbers: ScreenshotSensitiveContentMasker.isEnabled
        ))
    }

    func browserPageElementFrameAfterBringingIntoView(elementNumber: Int, in pageMap: BrowserPageMap) async -> BrowserPageElementFrameLookup {
        await browserPageSource.frameAfterBringingIntoView(elementNumber: elementNumber, in: pageMap)
    }

    func coreGraphicsDisplayBounds(of capture: CompanionScreenCapture) -> CGRect {
        CGDisplayBounds(capture.displayID)
    }

    func currentWindowText() async -> String? {
        guard currentScreenUnavailability() == nil else { return nil }
        // A browser's page through the extension (never a private website's).
        if case let .page(pageMap) = await readBrowserPage() {
            let pageTexts = [pageMap.pageTitle ?? "", pageMap.mainText] + pageMap.headings + pageMap.elements.compactMap(\.name)
            return pageTexts.joined(separator: "\n")
        }
        // Any other window: its controls' titles and values, never a
        // password field's (the snapshot leaves blocked apps and private
        // websites out).
        guard let snapshot = await capturer.snapshotOfFrontmostWindow() else { return nil }
        let windowTexts = [snapshot.windowTitle ?? ""] + snapshot.elements.flatMap { element in
            [element.title, element.isSecureTextField ? nil : element.value].compactMap { $0 }
        }
        return windowTexts.joined(separator: "\n")
    }

    func describeInterface(on capture: CompanionScreenCapture) async -> String? {
        if let interfaceSnapshotForCapture, interfaceSnapshotForCapture.capturedImageData == capture.imageData {
            return interfaceSnapshotForCapture.snapshot.flatMap { promptTextRegisteringIdentifiers(for: $0, on: capture) }
        }
        // A capture this screen didn't take (the run's first): its controls
        // are read now, or nil when they can't be (or none are on this screen).
        // Gated like a capture: never read while the screen is asleep, locked
        // or another user's, and dropped if it went away during the read
        // (they could be the lock screen's).
        guard screenActionCoordinator.currentScreenUnavailability() == nil,
              let windowSnapshot = await readInterfaceSnapshot(),
              screenActionCoordinator.currentScreenUnavailability() == nil else { return nil }
        return promptTextRegisteringIdentifiers(for: windowSnapshot, on: capture)
    }

    /// The list the model is shown; its controls become the ones the ids
    /// name (none resolve after a list without ids).
    private func promptTextRegisteringIdentifiers(for windowSnapshot: AccessibilityApplicationWindowSnapshot, on capture: CompanionScreenCapture) -> String? {
        var snapshot = windowSnapshot.snapshot
        if windowSnapshot.controls.isEmpty {
            elementRegistry.clear()
        } else {
            snapshot.elementIdentifiers = elementRegistry.register(windowSnapshot.controls)
        }
        let promptText = AccessibilitySnapshotFormatter.promptText(
            for: snapshot,
            screenCapture: capture,
            convention: coordinateConvention,
            fenceMarker: AccessibilitySnapshotFormatter.makeFenceMarker(),
            hidesPersonalNumbers: ScreenshotSensitiveContentMasker.isEnabled,
            introduction: windowSnapshot.isInFront ? nil : AccessibilityRunApplicationWindow.notInFrontIntroduction
        )
        return promptText.isEmpty ? nil : promptText
    }
}
