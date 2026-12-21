//
//  ScreenAgentHandover.swift
//  elfhub
//
//  How an Elf hands screen work to the screen agent: the
//  hand_to_screen_agent tool, and what one user request shares across all
//  the sub-tasks it hands over — one budget of steps, active time and
//  waits (ComputerUseRequestBudget) with a deadline, a cap on hand-overs, the
//  steps done, and whether screen work is over for the turn (the user
//  stopped it, or the next step is theirs). After a sub-task that acted or
//  waited, an Elf that can see images gets a fresh screenshot with the
//  report (or is told none came), and its earlier pointing no longer counts. Consent is only ever judged
//  against the user's own words, never the sub-task an Elf wrote. Every
//  sub-task is also kept in an audit record (SavedScreenAgentRun), sent
//  live as it runs so the reply or task that holds it never loses it.
//

import CoreGraphics
import Foundation

/// Why the screen agent can't start (no model that can act, no screen),
/// in words the Elf passes on to the user.
struct ScreenWorkUnavailable: Error, Equatable {
    var reasonForElf: String
    /// Set when the screen agent's model is at a spend limit, so a background task can pause on it instead of the
    /// worker trying again until it fails.
    var spendLimitReachedError: SpendLimitReachedError? = nil

    /// The screen agent's model couldn't be made (a missing key, say). The real reason goes to the Elf, so the user
    /// can fix it, in the words meant for a model (`LanguageModelFailureWordingForElfs`), as the screen agent's own
    /// failures are; a failure's `localizedDescription` speaks to the person instead.
    static func screenAgentModelCouldNotBeSetUp(_ setupError: Error) -> ScreenWorkUnavailable {
        ScreenWorkUnavailable(
            reasonForElf: "the screen agent's model couldn't be set up (\(LanguageModelFailureWordingForElfs.description(of: setupError)))."
        )
    }
}

/// What one user request shares across its sub-tasks. Made with the turn
/// (or a background task's run) and handed to the tool.
@MainActor
final class ScreenWorkForTurn {
    static let maximumStepsPerSubtask = 25

    static let screenWorkIsOverReason = "screen work is over for this turn. tell the user where things stand."
    static let noStepsLeftReason = "no steps left for this request. tell the user what's done and what's left."
    static let requestTimeUsedUpReason = "this request's time on the screen is used up. tell the user what's done and what's left."
    static let minimumHandoversPerRequest = 5
    /// Added to a report when the screen may have changed but no screenshot
    /// of it could be sent, so the Elf doesn't point from its old one. This
    /// one for an Elf that can't look (a background worker, a text-only
    /// model), or when the screen can't be looked at (asleep, locked).
    static let noFreshScreenshotNote = "no new screenshot came with this report, so don't point; describe what the report says instead."
    /// What the Elf is told instead of anything about pointing when the user
    /// has the pointer and marks switched off while acting.
    static let marksAreOffNote = "on-screen marks are off while acting: don't point or annotate; describe what the report says instead."
    /// The same for an Elf that can look at the screen itself.
    static let noFreshScreenshotLookFirstNote = "no new screenshot came with this report; call look_at_screen before pointing."

    /// A hand-over refused before its first screenshot because the screen
    /// agent's model is at a spend limit, so nothing is captured and no run
    /// on the screen begins; nil when the check let it through. Both prepare
    /// closures (the turn's and a background task's) ask this first. The
    /// reason tells the Elf not to try again this turn and to tell the user,
    /// since every hand-over would meet the same limit.
    static func unavailableAtSpendLimit(
        screenAgentConfiguration: ProviderConfiguration,
        spendLimitCheck: (ProviderConfiguration) -> SpendLimitCheck
    ) -> ScreenWorkUnavailable? {
        guard case .stopped(let spendLimitReachedError) = spendLimitCheck(screenAgentConfiguration) else { return nil }
        return ScreenWorkUnavailable(
            reasonForElf: ScreenAgentReport.reasonAsSentence(spendLimitReachedError.shortReason) + " don't hand over again this turn; tell the user.",
            spendLimitReachedError: spendLimitReachedError
        )
    }

    /// The model the next sub-task is prepared on after a sub-task's model
    /// failed — the failed sub-task run once more when it hadn't touched the
    /// screen, else the Elf's next hand-over: `nextSelection` (the screen
    /// agent's pick through the fallback list with the failed model left
    /// out) when its quiet spend-limit check allowed it, it can act on the
    /// screen, and it isn't cooling down after failing a moment ago itself —
    /// so after the ChatGPT plan's limit or sign-in problem, which cools
    /// every plan model, no other plan model is asked. Nil when none
    /// qualifies: the failure is reported, nothing runs again, and the next
    /// hand-over picks afresh (a stop at a spend limit is told then).
    static func selectionForNextSubtaskAfterModelFailure(
        _ nextSelection: LanguageModelSelection?,
        activeCooldown: (ProviderConfiguration) -> LanguageModelCooldown?
    ) -> LanguageModelSelection? {
        guard let nextSelection,
              let nextConfiguration = nextSelection.answering,
              nextSelection.answeringSpendLimitCheck == .allowed,
              ScreenAgentSettings.canActOnScreen(nextConfiguration),
              activeCooldown(nextConfiguration) == nil else {
            return nil
        }
        return nextSelection
    }

    /// A hand-over refused because the screen can't be worked on right now.
    static func screenUnavailableReason(_ screenUnavailability: ComputerUseScreenUnavailability) -> String {
        "the screen can't be used right now: \(screenUnavailability.reason) tell the user."
    }

    /// What the Elf says when the Mac went to sleep during screen work: no
    /// model round follows (the request would be cut off by the sleep).
    static var macWentToSleepReply: String {
        let resumeWord = ScreenAgentRunWording.resumeMessageText
        return String(
            localized: "The Mac went to sleep, so I stopped there. Say “\(resumeWord)” when you want me to pick it up.",
            comment: "Elf's fixed reply, shown and spoken, when the Mac slept during screen work. The argument is the English word that resumes the work (“continue”): it is matched in English, so the app fills it in and it is never translated."
        )
    }

    // Its own refusal, so the Elf doesn't read "no steps left" while the
    // report it just got said steps were left.
    static func handoverCapReachedReason(handoverCount: Int) -> String {
        "you've handed over \(handoverCount) times this request, the most allowed. tell the user what's done and what's left."
    }

    /// Enough hand-overs to use every step in full sub-tasks, plus two for
    /// sub-tasks that end early (a look around, a report straight away),
    /// so an Elf can't keep handing over tiny sub-tasks forever. Never fewer
    /// than five: a small step budget still leaves room for a look, a fix
    /// and a check.
    static func maximumHandovers(totalStepsForRequest: Int) -> Int {
        let fullSubtasks = (max(totalStepsForRequest, 0) + maximumStepsPerSubtask - 1) / maximumStepsPerSubtask
        return max(minimumHandoversPerRequest, fullSubtasks + 2)
    }

    struct ScreenAgentSetup {
        var languageModelProvider: LanguageModelProvider
        var screen: ComputerUseScreen
        var firstCapture: CompanionScreenCapture
        /// The screen agent's model as the user knows it, for the record.
        var modelName: String = ""
        /// The model's id and the configuration it's reached through, so a
        /// paused run resumes by appending only on the very same model.
        var modelIdentifier: String = ""
        var providerIdentifier: String = ""
    }

    /// Told to the Elf when a sub-task was paused rather than ended.
    static let pausedRunNote = "the sub-task is paused, not ended: when the user says to continue, call hand_to_screen_agent with resume: true and it carries on where it stopped."

    /// Where a sub-task that stopped without failing is kept for "continue";
    /// nil keeps none (a background task).
    var pausedRunStore: PausedScreenAgentRunStore?
    /// The user's words to the running sub-task (a foreground turn's; nil
    /// for background work, which the user steers through its task).
    var steering: ScreenAgentSteering?
    /// Whether this request's newest sub-task was kept paused, for the
    /// history line that tells the next turn's Elf it can resume.
    private(set) var newestSubtaskWasPaused = false

    /// "Claude · claude-opus-5-5": the name the user gave the model and,
    /// when that doesn't already say it, which model it is.
    static func screenAgentModelName(for screenAgentConfiguration: ProviderConfiguration) -> String {
        let displayName = screenAgentConfiguration.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelIdentifier = screenAgentConfiguration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if modelIdentifier.isEmpty || displayName.localizedCaseInsensitiveContains(modelIdentifier) {
            return displayName
        }
        if displayName.isEmpty {
            return modelIdentifier
        }
        return displayName + " · " + modelIdentifier
    }

    let userWords: String
    /// Steps, active time, waits and approval cards for the whole request,
    /// shared by every sub-task.
    let requestBudget: ComputerUseRequestBudget
    var stepsLeftForRequest: Int { requestBudget.stepsLeft }
    private(set) var handoverCount = 0
    /// The user's "Show pointer and marks while acting" setting as it was at
    /// the start of the turn; off changes what a report tells the Elf about
    /// pointing.
    var showsMarksWhileActing = true
    private(set) var isClosedForThisTurn = false
    /// Set by a background task: a hand-over refused at a spend limit ends the worker's run, so the task pauses with
    /// the limit's question rather than failing when the worker tries again. A foreground turn leaves it off: its Elf
    /// tells the user in its next round.
    var endsTheElfsRunAtSpendLimit = false
    /// The limit that refused a hand-over, for the task to ask about; nil while none has.
    private(set) var spendLimitThatRefusedAHandover: SpendLimitReachedError?
    private(set) var performedStepDescriptions: [String] = []
    private(set) var stepLeftWaitingForApproval: String?
    /// The step a stop landed on while it was being done (it may have
    /// happened); the newest sub-task's, for the next turn's history.
    private(set) var stepStoppedWhileFiring: String?
    private(set) var didTryToAct = false
    private(set) var lastReport: ScreenAgentReport?
    /// Every sub-task's report, in order.
    private(set) var reports: [ScreenAgentReport] = []
    /// The latest sub-task's steps as a kit command could repeat them —
    /// set only when that sub-task reported itself done, else nil — for
    /// saving it as a command (save_as) or repairing one. Memory only.
    private(set) var lastFinishedSubtaskRecording: FinishedSubtaskRecording?
    /// Every sub-task of this turn that reported itself done, in order, so
    /// save_screen_steps can save a job after the fact (several sub-tasks
    /// as one command). Memory only.
    private(set) var finishedSubtaskRecordings: [FinishedSubtaskRecording] = []

    struct FinishedSubtaskRecording {
        /// Its place among the turn's sub-tasks, from 1.
        var subtaskNumber = 0
        let subtask: ScreenAgentSubtask
        let recordedKitSteps: [KitRecordedStep]
        /// The steps as the action log words them (typed text as a length).
        let stepRecordLines: [String]
        /// `recordedKitSteps` per step of the report's list (one performed step can be several kit steps, or none),
        /// so a save can name the steps that did the job; nil: one kit step each.
        var recordedKitStepsByPerformedStep: [[KitRecordedStep]]? = nil

        /// Only the steps with these numbers (from 1, as the report lists them), in the run's order, each once; a
        /// number that isn't one of its steps is refused with the numbers there are.
        func choosingSteps(_ stepNumbers: [Int]) -> Result<FinishedSubtaskRecording, SaveScreenStepsTool.RecordingChoiceProblem> {
            let kitStepsByPerformedStep = recordedKitStepsByPerformedStep ?? recordedKitSteps.map { [$0] }
            let stepCount = kitStepsByPerformedStep.count
            guard !stepNumbers.isEmpty, stepNumbers.allSatisfy({ (1...max(1, stepCount)).contains($0) }), stepCount > 0 else {
                return .failure(SaveScreenStepsTool.RecordingChoiceProblem(
                    reason: "steps must be numbers from 1 to \(stepCount), as the report's \"steps it took\" lists them."
                ))
            }
            let chosenIndexes = Set(stepNumbers.map { $0 - 1 }).sorted()
            // A paste kept without the step that put its text on the clipboard would paste something else next time.
            var latestClipboardChangeIndex: Int?
            for (performedIndex, performedKitSteps) in kitStepsByPerformedStep.enumerated() {
                for kitStep in performedKitSteps {
                    if kitStep.pastes, chosenIndexes.contains(performedIndex),
                       let clipboardChangeIndex = latestClipboardChangeIndex, !chosenIndexes.contains(clipboardChangeIndex) {
                        return .failure(SaveScreenStepsTool.RecordingChoiceProblem(
                            reason: "step \(performedIndex + 1) pastes what step \(clipboardChangeIndex + 1) put on the clipboard: keep step \(clipboardChangeIndex + 1) too, or leave both out."
                        ))
                    }
                    if kitStep.changesTheClipboard { latestClipboardChangeIndex = performedIndex }
                }
            }
            let chosenRecording = FinishedSubtaskRecording(
                subtaskNumber: subtaskNumber,
                subtask: subtask,
                recordedKitSteps: chosenIndexes.flatMap { kitStepsByPerformedStep[$0] },
                stepRecordLines: stepRecordLines.count == stepCount ? chosenIndexes.map { stepRecordLines[$0] } : stepRecordLines,
                recordedKitStepsByPerformedStep: chosenIndexes.map { kitStepsByPerformedStep[$0] }
            )
            return .success(chosenRecording)
        }
    }
    /// The Mac sleeping, the screen locking or the user switching away that
    /// ended a sub-task, so the Elf's history says why it stopped.
    private(set) var screenUnavailabilityThatStoppedTheWork: ComputerUseScreenUnavailability?

    /// The Mac itself went to sleep (not only its display): the turn ends
    /// with a fixed reply and no further model request.
    var stoppedBecauseTheMacWentToSleep: Bool {
        endsTheElfsRunWhenTheMacSleeps && screenUnavailabilityThatStoppedTheWork == .wentToSleep
    }

    /// The newest screenshot the Elf was sent with a report (the screen after
    /// the screen agent acted); the Elf's later pointing refers to it. Nil
    /// before any, and again when the screen changed and couldn't be captured.
    private(set) var captureShownToElf: CompanionScreenCapture?

    /// Why the sub-task started while the Elf's reply streamed was stopped
    /// (its call no longer exists), for its record; nil otherwise.
    /// Kept with the number of the hand-over it was given for, so a later
    /// hand-over (the fallback model's own) never wipes it before the
    /// stopped one has read it.
    private var stopReasonForStartedSubtask: (handOverNumber: Int, reason: String)?
    /// Counts handOver calls this request; the latest is the one running.
    private var latestHandOverNumber = 0

    /// The Elf's hand-over call that started this sub-task early no longer
    /// counts (the reply restarted on another model, or was declined): the
    /// record says so; the loop then cancels the sub-task.
    func stopStartedSubtask(reason: String) {
        stopReasonForStartedSubtask = (latestHandOverNumber, reason)
    }

    /// The request's audit record: every sub-task handed over, kept current
    /// as each one runs. Nil until the first sub-task starts.
    private(set) var savedRun: SavedScreenAgentRun?
    /// Each sub-task's tokens, cost and dropped reasoning, by its record's
    /// id, kept until the record's next change writes them in.
    private var usageTotalsBySubtaskRecordIdentifier: [UUID: ScreenAgentUsageTotals] = [:]
    /// Told whenever the record changes, besides `onScreenAgentProgress`;
    /// a background task sets it after its screen grant to keep the record.
    var onRunChanged: ((SavedScreenAgentRun) -> Void)?

    private let maximumHandoversForRequest: Int
    private let prepareScreenAgent: @MainActor (_ userWordsForConsent: String) async -> Result<ScreenAgentSetup, ScreenWorkUnavailable>
    private let onScreenAgentProgress: (ScreenAgentProgress) -> Void
    private let requestStartedAt = Date()
    private let captureScreenForElf: (@MainActor (_ displayID: CGDirectDisplayID) async -> CompanionScreenCapture?)?
    private let elfCoordinateConvention: ModelCoordinateConvention
    /// What the turn's Elf has seen of the screen; the screenshot it gets
    /// after a sub-task that acted becomes the newest one it saw.
    private let screenLook: ScreenLookForTurn?
    private let runTraceStore: ComputerUseRunTraceStore
    private let recordsRunTraces: () -> Bool
    /// How long a screen round waits before it's asked for again after its
    /// reply broke off mid-stream; shortened in tests.
    var midStreamRetryDelaysInSeconds = LanguageModelRetryPolicy.screenRoundMidStreamRetryDelaysInSeconds
    private let currentScreenUnavailability: () -> ComputerUseScreenUnavailability?
    private let endsTheElfsRunWhenTheMacSleeps: Bool
    private let switchToFallbackAfterModelFailure: @MainActor (LanguageModelFallbackReason) -> Bool

    init(
        totalStepsForRequest: Int,
        userWords: String,
        /// When the request's time is up whatever was counted (the model's
        /// thinking isn't); nil for none.
        deadline: Date? = nil,
        /// Resolves the screen agent's model, captures the screen at that model's size, and builds the
        /// screen it acts through. `userWordsForConsent` is the only text that may be given to consent.
        /// A reason when it can't.
        prepareScreenAgent: @escaping @MainActor (_ userWordsForConsent: String) async -> Result<ScreenAgentSetup, ScreenWorkUnavailable>,
        /// Each step and each change to the record, as it happens, so a
        /// reply stopped with Esc (or elfhub quitting) still keeps them.
        onScreenAgentProgress: @escaping (ScreenAgentProgress) -> Void = { _ in },
        /// Captures the display the screen agent worked on, at the Elf's own
        /// image size and with the privacy checks, to send the Elf with the
        /// report. Nil when the Elf can't see images (a background worker,
        /// a text-only model): it gets the report alone.
        captureScreenForElf: (@MainActor (_ displayID: CGDirectDisplayID) async -> CompanionScreenCapture?)? = nil,
        /// How the Elf gives coordinates, for that screenshot's description.
        elfCoordinateConvention: ModelCoordinateConvention = .imagePixels,
        /// The turn's screen on request; nil for a background worker.
        screenLook: ScreenLookForTurn? = nil,
        /// Where sub-tasks' run traces go, and whether to record them —
        /// read at each hand-over (Settings › "Record screen agent runs").
        runTraceStore: ComputerUseRunTraceStore = .shared,
        recordsRunTraces: @escaping () -> Bool = { ComputerUseRunTraceSettings.recordsRunTraces() },
        /// The login session as it is now (locked, or another user's): no
        /// hand-over starts then, so nothing is captured.
        currentScreenUnavailability: @escaping () -> ComputerUseScreenUnavailability? = { nil },
        /// A foreground turn ends at once when the Mac goes to sleep; a
        /// background task asks its question after the report as before.
        endsTheElfsRunWhenTheMacSleeps: Bool = false,
        /// Told when the screen agent's model failed inside a sub-task for a
        /// reason another model could answer through
        /// (`ScreenAgentRunResult.fallbackReasonOfModelFailure`), whether or
        /// not the run had touched the screen: says whether the next
        /// `prepareScreenAgent` will hand out another model (the next on the
        /// fallback list). False where nothing moves (a background task).
        switchToFallbackAfterModelFailure: @escaping @MainActor (LanguageModelFallbackReason) -> Bool = { _ in false }
    ) {
        self.switchToFallbackAfterModelFailure = switchToFallbackAfterModelFailure
        self.runTraceStore = runTraceStore
        self.recordsRunTraces = recordsRunTraces
        self.currentScreenUnavailability = currentScreenUnavailability
        self.endsTheElfsRunWhenTheMacSleeps = endsTheElfsRunWhenTheMacSleeps
        self.userWords = userWords
        self.screenLook = screenLook
        self.requestBudget = ComputerUseRequestBudget(totalSteps: totalStepsForRequest, deadline: deadline)
        self.maximumHandoversForRequest = Self.maximumHandovers(totalStepsForRequest: totalStepsForRequest)
        self.prepareScreenAgent = prepareScreenAgent
        self.onScreenAgentProgress = onScreenAgentProgress
        self.captureScreenForElf = captureScreenForElf
        self.elfCoordinateConvention = elfCoordinateConvention
    }

    /// The chat a turn's tools run for; nil for background work and
    /// replies that aren't saved, which keep no paused run.
    static func chatIdentifier(of toolContext: ElfToolContext) -> UUID? {
        guard case let .turn(conversationIdentifier) = toolContext.origin else { return nil }
        return conversationIdentifier
    }

    /// "continue": carries on the chat's paused sub-task with this
    /// request's budget, or says there's none.
    func resumePausedRun(toolContext: ElfToolContext) async throws -> ElfToolOutcome {
        guard let pausedRunStore, let chatIdentifier = Self.chatIdentifier(of: toolContext),
              let pausedRun = pausedRunStore.latest(forChat: chatIdentifier) else {
            return .failure(HandToScreenAgentTool.nothingPausedReason)
        }
        // Taken out only once the hand-over is accepted (in handOver): a
        // refused one leaves it for a later "continue".
        return try await handOver(pausedRun.subtask, toolContext: toolContext, resuming: pausedRun)
    }

    /// marked_area from the hand-over's arguments, in display points of the
    /// screenshot the Elf saw last; nil without one, or when it isn't on it.
    func markedArea(fromArgumentsJSON argumentsJSON: String) -> ScreenAgentMarkedArea? {
        let parsedArguments = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any]
        guard let markedAreaObject = parsedArguments?["marked_area"] as? [String: Any],
              let areaX = (markedAreaObject["x"] as? NSNumber)?.doubleValue,
              let areaY = (markedAreaObject["y"] as? NSNumber)?.doubleValue,
              let areaWidth = (markedAreaObject["width"] as? NSNumber)?.doubleValue,
              let areaHeight = (markedAreaObject["height"] as? NSNumber)?.doubleValue,
              let elfCapture = captureShownToElf ?? screenLook?.latestCaptureShownToElf else { return nil }
        return ScreenAgentMarkedAreaConversion.markedArea(
            fromModelRect: CGRect(x: areaX, y: areaY, width: areaWidth, height: areaHeight),
            elfCapture: elfCapture,
            elfConvention: elfCoordinateConvention
        )
    }

    /// Runs one sub-task, or says why it can't. Throws only on cancellation.
    func handOver(_ subtask: ScreenAgentSubtask, toolContext: ElfToolContext, resuming pausedRun: PausedScreenAgentRun? = nil) async throws -> ElfToolOutcome {
        lastFinishedSubtaskRecording = nil
        latestHandOverNumber += 1
        let thisHandOverNumber = latestHandOverNumber
        // Refusals come before anything is prepared or counted, so a
        // refused hand-over costs nothing.
        if isClosedForThisTurn {
            return .failure(Self.screenWorkIsOverReason)
        }
        if stepsLeftForRequest == 0 {
            return .failure(Self.noStepsLeftReason)
        }
        if requestBudget.hasRunOutOfActiveTime || requestBudget.isPastDeadline(now: Date()) {
            return .failure(Self.requestTimeUsedUpReason)
        }
        if handoverCount >= maximumHandoversForRequest {
            return .failure(Self.handoverCapReachedReason(handoverCount: handoverCount))
        }
        // Before the first capture: a locked screen or another user's
        // session is never captured or acted on.
        if let screenUnavailability = currentScreenUnavailability() {
            return .failure(Self.screenUnavailableReason(screenUnavailability))
        }
        // Only the user's own words go to consent: the sub-task is the
        // Elf's wording, and a model's words must never authorize a send,
        // delete or purchase.
        var screenAgentSetup: ScreenAgentSetup
        switch await prepareScreenAgent(userWords) {
        case let .success(preparedSetup):
            screenAgentSetup = preparedSetup
        case let .failure(screenWorkUnavailable):
            guard let spendLimitReachedError = screenWorkUnavailable.spendLimitReachedError else {
                return .failure(screenWorkUnavailable.reasonForElf)
            }
            // Every later hand-over would meet the same limit.
            spendLimitThatRefusedAHandover = spendLimitReachedError
            var spendLimitRefusal = ElfToolOutcome.failure(screenWorkUnavailable.reasonForElf)
            spendLimitRefusal.endsTheRun = endsTheElfsRunAtSpendLimit
            return spendLimitRefusal
        }

        // The first screenshot took a moment: a screen that locked meanwhile
        // starts no sub-task, and the picture is dropped with the setup.
        if let screenUnavailability = currentScreenUnavailability() {
            return .failure(Self.screenUnavailableReason(screenUnavailability))
        }

        handoverCount += 1
        // Only an accepted hand-over replaces the newest sub-task: after a
        // refused one the history still says the last one is paused, as
        // the saved record does when the chat is reopened.
        newestSubtaskWasPaused = false
        if let pausedRun {
            // Taken out as it resumes; kept again only if it pauses again.
            pausedRunStore?.remove(pausedRun.id)
        } else if let chatIdentifier = Self.chatIdentifier(of: toolContext) {
            // New work replaces whatever was paused in this chat, so a later
            // "continue" can't pick up a sub-task the Elf has moved on from.
            pausedRunStore?.removeAll(forChat: chatIdentifier)
        }
        let budgetAtHandoverStart = RequestBudgetReading(requestBudget)
        let steeringWordCountAtHandOverStart = steering?.receivedWords.count ?? 0
        var runResult = try await runSubtaskUnderItsOwnRecord(subtask, screenAgentSetup: screenAgentSetup, toolContext: toolContext, resuming: pausedRun, handOverNumber: thisHandOverNumber)

        // The model failing (a 429, an outage, the ChatGPT plan's limit or
        // sign-in, a refused key) is the model's problem, not the
        // sub-task's: the switch is told so the next sub-task starts on
        // another model (its provider recorded the failure, so it cools
        // down), and a sub-task that hasn't touched the screen yet runs once
        // more on that model, under its own record, in a fresh conversation
        // from a fresh first capture. One that did is never moved mid-run:
        // another model would start its steps over. The failed run's
        // conversation is finished and stays as it was. A second failure is
        // reported, never run again.
        if let fallbackReasonOfModelFailure = runResult.fallbackReasonOfModelFailure {
            let nextSetupUsesAnotherModel = switchToFallbackAfterModelFailure(fallbackReasonOfModelFailure)
            let failedRunLeftTheScreenAlone = runResult.report.performedStepDescriptions.isEmpty && !runResult.didTryToAct
            if nextSetupUsesAnotherModel, failedRunLeftTheScreenAlone,
               let fallbackSetup = try await screenAgentSetupForRunningTheSubtaskAgain() {
                screenAgentSetup = fallbackSetup
                runResult = try await runSubtaskUnderItsOwnRecord(subtask, screenAgentSetup: fallbackSetup, toolContext: toolContext, resuming: pausedRun, handOverNumber: thisHandOverNumber)
            }
        }

        var report = runResult.report
        report.handoversLeftForRequest = max(0, maximumHandoversForRequest - handoverCount)
        let usersWordsDuringThisHandOver = steering.map { Array($0.receivedWords.dropFirst(steeringWordCountAtHandOverStart)) } ?? []
        performedStepDescriptions.append(contentsOf: report.performedStepDescriptions)
        // The newest sub-task's waiting step is the one "continue" picks up.
        stepLeftWaitingForApproval = runResult.stepLeftWaitingForApproval
        stepStoppedWhileFiring = runResult.stepStoppedWhileFiring
        didTryToAct = didTryToAct || runResult.didTryToAct
        if report.closesScreenWorkForThisTurn {
            isClosedForThisTurn = true
        }
        if let screenUnavailabilityThatEndedTheRun = runResult.screenUnavailabilityThatEndedTheRun {
            screenUnavailabilityThatStoppedTheWork = screenUnavailabilityThatEndedTheRun
        }
        lastReport = report
        reports.append(report)
        if report.ending == .reported, report.status == .done {
            let finishedRecording = FinishedSubtaskRecording(
                subtaskNumber: reports.count,
                subtask: subtask,
                recordedKitSteps: runResult.recordedKitSteps,
                stepRecordLines: runResult.performedStepRecordLines,
                recordedKitStepsByPerformedStep: runResult.recordedKitStepsByPerformedStep
            )
            lastFinishedSubtaskRecording = finishedRecording
            finishedSubtaskRecordings.append(finishedRecording)
        }
        toolContext.influencedBy.insert(.screen)
        // The user's step leaves the Elf one more round to tell them what's
        // theirs to do; only the user stopping it ends the Elf's turn — and
        // the Mac going to sleep, since that round's request would be cut
        // off by the sleep (the turn ends with a fixed reply instead).
        let endsTheElfsRun = report.ending == .stoppedByUser || report.ending == .approvalTimedOut || stoppedBecauseTheMacWentToSleep
        var outcome = ElfToolOutcome(resultText: report.textForElf, endsTheRun: endsTheElfsRun)
        // The Elf answers the user next: it hears what they told the run.
        if !usersWordsDuringThisHandOver.isEmpty {
            outcome.resultText += "\n\n" + ScreenAgentSteering.reportNoteForTheElf(usersWordsDuringThisHandOver)
        }
        if newestSubtaskWasPaused {
            outcome.resultText += "\n\n" + Self.pausedRunNote
        }
        // A sub-task that only looked can't have changed the screen through
        // its own doing. One that waited may have: whatever it waited for
        // (a page loading, a download) happened meanwhile.
        let subtaskWaited = requestBudget.waitedSeconds > budgetAtHandoverStart.waitedSeconds
        guard runResult.didTryToAct || subtaskWaited else { return outcome }
        // Whatever the Elf pointed at before may have moved, even when no
        // new screenshot can be sent.
        outcome.invalidatesEarlierGuidance = true
        recordCaptureShownToElf(nil)
        // No round follows a run that ended, so nobody would see it.
        guard !endsTheElfsRun else { return outcome }
        // A sleeping or locked screen, or another user's, is never captured;
        // looking won't work either until the user is back.
        // The report took a while to write: a lock then is not seen by the run.
        guard runResult.screenUnavailabilityThatEndedTheRun == nil, currentScreenUnavailability() == nil else {
            outcome.resultText += "\n\n" + Self.noFreshScreenshotNote
            return outcome
        }
        guard let captureScreenForElf else {
            outcome.resultText += "\n\n" + noFreshScreenshotNoteForThisElf
            return outcome
        }
        try Task.checkCancellation()
        // The display the run ended on: it follows its app's window.
        let captureAfterWork = await captureScreenForElf(screenAgentSetup.screen.currentDisplayIdentifier ?? screenAgentSetup.firstCapture.displayID)
        try Task.checkCancellation()
        guard let captureAfterWork else {
            outcome.resultText += "\n\n" + noFreshScreenshotNoteForThisElf
            return outcome
        }
        // Locked while the picture was taken: it may show the lock screen,
        // so it is dropped, and looking won't work either.
        guard currentScreenUnavailability() == nil else {
            outcome.resultText += "\n\n" + Self.noFreshScreenshotNote
            return outcome
        }
        recordCaptureShownToElf(captureAfterWork)
        let coordinateDescription = elfCoordinateConvention.screenshotLabelSuffix(
            sentImageWidthInPixels: captureAfterWork.screenshotWidthInPixels,
            sentImageHeightInPixels: captureAfterWork.screenshotHeightInPixels
        )
        outcome.image = LanguageModelImage(
            data: captureAfterWork.imageData,
            label: captureAfterWork.label + coordinateDescription
        )
        // Said in the text too: Claude drops an image's label inside a tool result.
        if showsMarksWhileActing {
            outcome.resultText += "\n\nhere's the screen now, after the screen agent's work; point_at and annotate now refer to this screenshot" + coordinateDescription + "."
        } else {
            outcome.resultText += "\n\nhere's the screen now, after the screen agent's work. " + Self.marksAreOffNote
        }
        return outcome
    }

    /// Starts the sub-task's record, runs the sub-task, and closes the
    /// record with how it ended. Throws only on cancellation, with the
    /// record saying where it stopped.
    private func runSubtaskUnderItsOwnRecord(
        _ subtask: ScreenAgentSubtask,
        screenAgentSetup: ScreenAgentSetup,
        toolContext: ElfToolContext,
        resuming pausedRun: PausedScreenAgentRun?,
        handOverNumber thisHandOverNumber: Int
    ) async throws -> ScreenAgentRunResult {
        let budgetAtSubtaskStart = RequestBudgetReading(requestBudget)
        let subtaskRecordIdentifier = beginSubtaskRecord(for: subtask, modelName: screenAgentSetup.modelName)
        // The user's words reach this sub-task while it runs, and show on
        // its record ("Told the screen agent: …").
        steering?.onWordsReceived = { [weak self] usersWords in
            self?.updateSubtaskRecord(withIdentifier: subtaskRecordIdentifier, budgetAtSubtaskStart: budgetAtSubtaskStart) { subtaskRecord in
                subtaskRecord.usersWords.append(usersWords)
            }
        }
        steering?.beginAcceptingWords()
        defer {
            steering?.stopAcceptingWords()
            steering?.onWordsReceived = { _ in }
        }
        let runResult: ScreenAgentRunResult
        do {
            runResult = try await ScreenAgentRunner.runSubtask(
                subtask,
                languageModelProvider: screenAgentSetup.languageModelProvider,
                screen: screenAgentSetup.screen,
                firstCapture: screenAgentSetup.firstCapture,
                limits: .forSubtask(maximumSteps: min(Self.maximumStepsPerSubtask, stepsLeftForRequest)),
                requestBudget: requestBudget,
                toolContext: toolContext,
                traceIdentity: ComputerUseRunTraceIdentity(
                    traceIdentifier: subtaskRecordIdentifier,
                    runIdentifier: savedRun?.id,
                    modelName: screenAgentSetup.modelName
                ),
                runTraceStore: runTraceStore,
                recordsRunTraces: recordsRunTraces(),
                midStreamRetryDelaysInSeconds: midStreamRetryDelaysInSeconds,
                onProgressNote: { [weak self] noteText in
                    self?.onScreenAgentProgress(.progressNote(ScreenAgentProgressNoteText.shortLine(noteText)))
                },
                onStepPerformed: { [weak self] performedStep in
                    guard let self else { return }
                    self.onScreenAgentProgress(.stepPerformed(performedStep.historyDescription))
                    self.updateSubtaskRecord(withIdentifier: subtaskRecordIdentifier, budgetAtSubtaskStart: budgetAtSubtaskStart) { subtaskRecord in
                        subtaskRecord.steps.append(performedStep.recordLine)
                    }
                },
                onUsageTotalsChanged: { [weak self] subtaskUsageTotals in
                    // Written with the record's next change (a step, the
                    // end), so a round doesn't send the record by itself.
                    self?.usageTotalsBySubtaskRecordIdentifier[subtaskRecordIdentifier] = subtaskUsageTotals
                },
                onStoppedBeforeReporting: { [weak self] stoppedRunResult in
                    self?.keepWhatAStoppedSubtaskDid(
                        stoppedRunResult,
                        subtaskRecordIdentifier: subtaskRecordIdentifier,
                        budgetAtSubtaskStart: budgetAtSubtaskStart
                    )
                },
                resumingFrom: pausedRun,
                resumesByAppending: pausedRun?.mayResumeByAppending(
                    modelIdentifier: screenAgentSetup.modelIdentifier,
                    providerIdentifier: screenAgentSetup.providerIdentifier
                ) ?? false,
                steering: steering
            )
        } catch {
            // Esc throws before the run's result exists. A sub-task that
            // started may have acted, so the run's clean-up (pointer back,
            // the pill's "acting" cleared) must still happen; it's harmless
            // when nothing was done.
            didTryToAct = true
            // The record says where it stopped before the error goes on,
            // so the reply saved as stopped carries it.
            var stopReason: String?
            if let stopReasonForStartedSubtask, stopReasonForStartedSubtask.handOverNumber == thisHandOverNumber {
                stopReason = stopReasonForStartedSubtask.reason
                self.stopReasonForStartedSubtask = nil
            }
            let wasStoppedByUser = stopReason == nil && (error is CancellationError || Task.isCancelled)
            let subtaskHasTrace = runTraceStore.containsTrace(withIdentifier: subtaskRecordIdentifier)
            updateSubtaskRecord(withIdentifier: subtaskRecordIdentifier, budgetAtSubtaskStart: budgetAtSubtaskStart) { subtaskRecord in
                subtaskRecord.ending = wasStoppedByUser ? .stoppedByUser : .interrupted
                if let stopReason {
                    subtaskRecord.endingReason = "stopped: " + stopReason
                }
                subtaskRecord.finishedAt = Date()
                subtaskRecord.hasTrace = subtaskHasTrace
            }
            throw error
        }

        let wasKeptPaused = keepPausedIfItCanBeCarriedOn(runResult, subtask: subtask, screenAgentSetup: screenAgentSetup, toolContext: toolContext, resumedRun: pausedRun)
        newestSubtaskWasPaused = wasKeptPaused
        let subtaskHasTrace = runTraceStore.containsTrace(withIdentifier: subtaskRecordIdentifier)
        updateSubtaskRecord(withIdentifier: subtaskRecordIdentifier, budgetAtSubtaskStart: budgetAtSubtaskStart) { subtaskRecord in
            Self.fill(subtaskRecord: &subtaskRecord, from: runResult.report)
            if wasKeptPaused {
                subtaskRecord.ending = .paused
            }
            subtaskRecord.steps = runResult.performedStepRecordLines
            subtaskRecord.finishedAt = Date()
            subtaskRecord.hasTrace = subtaskHasTrace
        }
        return runResult
    }

    /// Keeps a run that stopped without failing as the chat's paused run, in
    /// memory, so "continue" carries it on. Never for background work or an
    /// unsaved reply (no chat), and never after Esc (that throws before here).
    private func keepPausedIfItCanBeCarriedOn(
        _ runResult: ScreenAgentRunResult,
        subtask: ScreenAgentSubtask,
        screenAgentSetup: ScreenAgentSetup,
        toolContext: ElfToolContext,
        resumedRun: PausedScreenAgentRun?
    ) -> Bool {
        guard let pauseReason = runResult.pauseReason, let pausedRunStore,
              let chatIdentifier = Self.chatIdentifier(of: toolContext) else { return false }
        // A run resumed on another model started a new conversation; only
        // that one can be appended to from here.
        let performedStepDescriptions = (resumedRun?.performedStepDescriptions ?? []) + runResult.report.performedStepDescriptions
        pausedRunStore.keep(PausedScreenAgentRun(
            id: UUID(),
            subtask: subtask,
            conversation: runResult.conversation,
            systemPrompt: runResult.systemPrompt,
            tools: runResult.tools,
            usesAnthropicComputerToolset: runResult.usesAnthropicComputerToolset,
            modelIdentifier: screenAgentSetup.modelIdentifier,
            providerIdentifier: screenAgentSetup.providerIdentifier,
            pauseReason: pauseReason,
            pausedAt: Date(),
            stepsTaken: performedStepDescriptions.count,
            performedStepDescriptions: performedStepDescriptions,
            workingNotes: runResult.workingNotes,
            dropsThinkingThatNoLongerMatchesItsHistory: runResult.dropsThinkingThatNoLongerMatchesItsHistory
        ), forChat: chatIdentifier)
        return true
    }

    /// The setup for running a sub-task again after its model failed (the
    /// next model on the fallback list and a fresh first capture), or nil
    /// when it can't start: the request's time is up, the screen is locked,
    /// asleep or another user's (it is never captured then), or the setup
    /// failed. Throws only on cancellation, before anything is captured.
    private func screenAgentSetupForRunningTheSubtaskAgain() async throws -> ScreenAgentSetup? {
        try Task.checkCancellation()
        if requestBudget.hasRunOutOfActiveTime || requestBudget.isPastDeadline(now: Date()) {
            return nil
        }
        if currentScreenUnavailability() != nil {
            return nil
        }
        guard case let .success(fallbackSetup) = await prepareScreenAgent(userWords) else {
            return nil
        }
        // The first screenshot took a moment: a screen that locked meanwhile
        // starts no run, and the picture is dropped with the setup.
        if currentScreenUnavailability() != nil {
            return nil
        }
        return fallbackSetup
    }

    /// An Elf that can look is told to look; one that can't, not to point.
    private var noFreshScreenshotNoteForThisElf: String {
        if !showsMarksWhileActing { return Self.marksAreOffNote }
        return screenLook == nil ? Self.noFreshScreenshotNote : Self.noFreshScreenshotLookFirstNote
    }

    /// One "newest screen the Elf saw" for the whole turn: a later
    /// look_at_screen takes a fresh capture, and pointing lands on this one.
    private func recordCaptureShownToElf(_ shownCapture: CompanionScreenCapture?) {
        captureShownToElf = shownCapture
        screenLook?.recordScreenAfterScreenAgentWork(shownCapture)
    }

    // MARK: Keeping the record

    /// The request budget's counters at one moment. A sub-task's own use is
    /// the difference from the reading taken when it started, so it's right
    /// whenever the record is updated, even when Esc ends it partway.
    private struct RequestBudgetReading {
        let stepsUsed: Int
        let activeSecondsUsed: TimeInterval
        let waitedSeconds: TimeInterval
        let approvalsAsked: Int

        init(_ requestBudget: ComputerUseRequestBudget) {
            stepsUsed = requestBudget.stepsUsed
            activeSecondsUsed = requestBudget.activeSecondsUsed
            waitedSeconds = requestBudget.waitedSeconds
            approvalsAsked = requestBudget.approvalsAsked
        }
    }

    private func keepWhatAStoppedSubtaskDid(
        _ stoppedRunResult: ScreenAgentRunResult,
        subtaskRecordIdentifier: UUID,
        budgetAtSubtaskStart: RequestBudgetReading
    ) {
        performedStepDescriptions.append(contentsOf: stoppedRunResult.report.performedStepDescriptions)
        stepStoppedWhileFiring = stoppedRunResult.stepStoppedWhileFiring
        stepLeftWaitingForApproval = stoppedRunResult.stepLeftWaitingForApproval
        updateSubtaskRecord(withIdentifier: subtaskRecordIdentifier, budgetAtSubtaskStart: budgetAtSubtaskStart) { subtaskRecord in
            subtaskRecord.steps = stoppedRunResult.performedStepRecordLines
        }
    }

    /// Adds the sub-task to the record, open, and sends the record.
    private func beginSubtaskRecord(for subtask: ScreenAgentSubtask, modelName: String) -> UUID {
        var run = savedRun ?? SavedScreenAgentRun(
            stepsAllowed: requestBudget.totalSteps,
            activeSecondsAllowed: requestBudget.activeSecondsAllowed,
            waitSecondsAllowed: ComputerUseRunLimits.maximumTotalWaitInSeconds,
            startedAt: requestStartedAt
        )
        let subtaskRecord = SavedScreenAgentSubtask(
            task: subtask.task,
            contextFromElf: subtask.contextFromElf.isEmpty ? nil : subtask.contextFromElf,
            doneWhen: subtask.doneWhen.isEmpty ? nil : subtask.doneWhen,
            modelName: modelName,
            startedAt: Date()
        )
        run.subtasks.append(subtaskRecord)
        savedRun = run
        sendRecord(run)
        return subtaskRecord.id
    }

    /// Changes one sub-task's record, brings its use of the budget up to
    /// date, and sends the record.
    private func updateSubtaskRecord(
        withIdentifier subtaskRecordIdentifier: UUID,
        budgetAtSubtaskStart: RequestBudgetReading,
        _ change: (inout SavedScreenAgentSubtask) -> Void
    ) {
        guard var run = savedRun,
              let subtaskIndex = run.subtasks.firstIndex(where: { $0.id == subtaskRecordIdentifier }) else { return }
        change(&run.subtasks[subtaskIndex])
        if let subtaskUsageTotals = usageTotalsBySubtaskRecordIdentifier[subtaskRecordIdentifier] {
            run.subtasks[subtaskIndex].usageTotals = subtaskUsageTotals
        }
        let budgetNow = RequestBudgetReading(requestBudget)
        run.subtasks[subtaskIndex].stepsTaken = max(0, budgetNow.stepsUsed - budgetAtSubtaskStart.stepsUsed)
        run.subtasks[subtaskIndex].activeSeconds = max(0, budgetNow.activeSecondsUsed - budgetAtSubtaskStart.activeSecondsUsed)
        run.subtasks[subtaskIndex].waitedSeconds = max(0, budgetNow.waitedSeconds - budgetAtSubtaskStart.waitedSeconds)
        run.subtasks[subtaskIndex].approvalsAsked = max(0, budgetNow.approvalsAsked - budgetAtSubtaskStart.approvalsAsked)
        savedRun = run
        sendRecord(run)
    }

    private func sendRecord(_ run: SavedScreenAgentRun) {
        onScreenAgentProgress(.runChanged(run))
        onRunChanged?(run)
    }

    /// The report as the record keeps it: the same cut-short words the Elf
    /// read, and how it ended. Its steps are the record's own fuller lines,
    /// kept as each step ran.
    private static func fill(subtaskRecord: inout SavedScreenAgentSubtask, from report: ScreenAgentReport) {
        subtaskRecord.status = report.status.rawValue
        subtaskRecord.update = report.update
        subtaskRecord.findings = report.findings
        let recordedEnding = SavedScreenAgentSubtask.Ending.recordedEnding(for: report.ending)
        subtaskRecord.ending = recordedEnding.ending
        subtaskRecord.endingReason = recordedEnding.reason.map { String($0.prefix(ScreenAgentReport.maximumEndingReasonCharacters)) }
    }
}

/// The Elf's way onto the screen: it sees the screen but can't act on it
/// itself, so it hands one sub-task at a time to the screen agent. Only put
/// in a registry when screen work is allowed for the turn.
struct HandToScreenAgentTool: ElfTool {
    static let toolName = "hand_to_screen_agent"
    static let missingTaskReason = "say what to do in task."
    static let nothingPausedReason = "there's no paused sub-task in this chat to resume (it may have been over an hour): hand over the sub-task afresh with task."

    static let toolDefinition = LanguageModelToolDefinition(
        name: toolName,
        description: "Have the screen agent do something on the user's screen: click, type, scroll, open apps and websites. You can look at the screen but can't act on it yourself. Give one clear sub-task; you get a short report back with what it did and what it found. For a long job, hand over one part at a time.",
        inputSchema: [
            "type": "object",
            "properties": [
                "task": ["type": "string", "description": "what to do, concretely"],
                "context": ["type": "string", "description": "what you already know that helps: what the user wants, where things are, values to type"],
                "done_when": ["type": "string", "description": "how it will know the sub-task is finished"],
                "marked_area": [
                    "type": "object",
                    "description": "when the user drew around something on the screen and the sub-task is about it: that area, in your screenshot's coordinates",
                    "properties": [
                        "x": ["type": "number"], "y": ["type": "number"],
                        "width": ["type": "number"], "height": ["type": "number"],
                    ],
                    "required": ["x", "y", "width", "height"],
                ],
                "save_as": KitSaveRequest.saveAsSchema,
                "resume": ["type": "boolean", "description": "true to carry on the sub-task paused in this chat (the user took over, didn't answer an approval, or steps or time ran out), when the user says continue; task is then just continue"],
            ],
            "required": ["task"],
        ]
    )

    let screenWork: ScreenWorkForTurn
    /// Saves the steps as a kit command when the Elf asks (save_as); nil
    /// where kits aren't offered.
    var commandSaver: KitCommandSaver? = nil
    /// What save_as answers when there's no saver because the turn doesn't
    /// offer the saving tools (nil: kits aren't offered at all).
    var reasonSaveAsIsNotSaved: String? = nil
    /// Where save_as's record goes, for the reply's card (nil: nowhere).
    var reportKitActivity: ((SavedKitActivity) -> Void)? = nil
    /// "Learn kit commands as Elfs work" (on by default): a finished job
    /// that wasn't saved ends with a reminder to save it.
    var learnsCommandsAutomatically = false
    let group = ElfToolGroup.screen
    let resultFeedsBackToModel = true
    var definition: LanguageModelToolDefinition { Self.toolDefinition }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let parsedArgumentsForResume = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any]
        if parsedArgumentsForResume?["resume"] as? Bool == true {
            return try await screenWork.resumePausedRun(toolContext: context)
        }
        guard var subtask = ScreenAgentSubtask(argumentsJSON: argumentsJSON) else {
            return .failure(Self.missingTaskReason)
        }
        subtask.markedArea = screenWork.markedArea(fromArgumentsJSON: argumentsJSON)
        var handoverOutcome = try await screenWork.handOver(subtask, toolContext: context)
        // save_as: the steps that did it become a kit command, once the
        // agent reported it done and the kit passes its check.
        let parsedArguments = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any]
        guard let saveAsObject = parsedArguments?["save_as"] as? [String: Any],
              let saveRequest = KitSaveRequest(saveAsObject: saveAsObject),
              !handoverOutcome.endsTheRun else {
            if let learningReminder = Self.learningReminder(
                learnsCommandsAutomatically: learnsCommandsAutomatically && commandSaver != nil && !handoverOutcome.endsTheRun,
                finishedRecording: screenWork.lastFinishedSubtaskRecording
            ) {
                handoverOutcome.resultText += "\n\n" + learningReminder
            }
            return handoverOutcome
        }
        guard let commandSaver else {
            handoverOutcome.resultText += "\n\n" + (reasonSaveAsIsNotSaved ?? "Not saved as a kit command: kits aren't available here.")
            return handoverOutcome
        }
        // A save the user didn't ask for shows its card only once it is kept.
        let activityReport = KitActivityReport(
            SavedKitActivity(purpose: .save, title: "“\(saveRequest.commandName)”", kindName: KitCommandKind.screen.displayName),
            send: reportKitActivity,
            holdsBackUntilShown: context.kitSavesWereNotAskedFor
        )
        let saving = await commandSaver.saveScreenSteps(screenWork.lastFinishedSubtaskRecording, as: saveRequest, mayReplaceHandWrittenCode: KitCommandAuthorship.mayReplaceHandWrittenCode(savingFrom: context.origin))
        try Task.checkCancellation()
        // A chat note comes only with a saved command.
        activityReport.finish(saving.chatNote == nil ? .failed : .done, result: saving.chatNote ?? saving.resultSentence)
        handoverOutcome.resultText += "\n\n" + saving.resultSentence
        if saving.chatNote == nil, context.kitSavesWereNotAskedFor {
            handoverOutcome.resultText += " " + KitLearningSettings.unaskedSaveNotKeptNote
        }
        if let chatNote = saving.chatNote { handoverOutcome.chatNotes.append(chatNote) }
        return handoverOutcome
    }
}

extension HandToScreenAgentTool {
    /// The fewest steps a finished job takes to be worth saving.
    static let minimumStepsWorthSaving = 2

    /// With learning on, what the Elf reads after a job the screen agent
    /// finished that wasn't saved: save it now, unless it's a one-off. None
    /// for a job with a step a kit command can't repeat: the writer would
    /// refuse it (`KitCommandWriter.screenCommand`), so the Elf isn't asked.
    static func learningReminder(learnsCommandsAutomatically: Bool, finishedRecording: ScreenWorkForTurn.FinishedSubtaskRecording?) -> String? {
        guard learnsCommandsAutomatically, let finishedRecording,
              finishedRecording.recordedKitSteps.count >= minimumStepsWorthSaving else { return nil }
        // As the writer reads them: text put on the clipboard counts only when it was pasted.
        let holdsAStepAKitCannotRepeat = KitCommandWriter.withClipboardPastesAsTyping(finishedRecording.recordedKitSteps).contains { recordedStep in
            if case .unrepeatable = recordedStep { return true }
            return false
        }
        guard !holdsAStepAKitCannotRepeat else { return nil }
        return "Learning is on, so you save jobs without being asked: if this one could come back (other values are fine — another file, person or text), save it now with \(SaveScreenStepsTool.toolName) (subtasks [\(finishedRecording.subtaskNumber)], with the numbers of earlier sub-tasks of the same job before it), a short name, a description and its inputs; if the screen agent took detours (looking around, mistakes it undid, checks), add steps with only the numbers of the steps that did the job. Skip it only for a one-off fragment."
    }
}

// MARK: - The audit record

/// What the request's screen work tells whoever keeps its record (the
/// reply in chat, or the background task), as it happens.
enum ScreenAgentProgress: Equatable {
    /// One step done on the screen (its receipt's description, typed text
    /// only as its length), for the reply's flat step list.
    case stepPerformed(String)
    /// The whole record, after a sub-task started, after each step, and
    /// when a sub-task ended (or was stopped).
    case runChanged(SavedScreenAgentRun)
    /// One kit activity's whole record (a command run, saved or a page
    /// inspected), each time it changes. It rides the same channel since
    /// it's kept with the same reply.
    case kitActivityChanged(SavedKitActivity)
    /// A progress note from the screen agent, shown while it works (pill,
    /// under the live run); never saved with the record.
    case progressNote(String)
}

/// One request's screen work, kept with the reply (or the background task)
/// so the user can see what the screen agent did for it. Never sent to a
/// model and never exported. Decoded field by field with defaults, so an
/// older or newer record still opens.
nonisolated struct SavedScreenAgentRun: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    var stepsAllowed: Int
    var activeSecondsAllowed: TimeInterval
    var waitSecondsAllowed: TimeInterval
    var startedAt: Date
    var subtasks: [SavedScreenAgentSubtask]

    init(
        id: UUID = UUID(),
        stepsAllowed: Int,
        activeSecondsAllowed: TimeInterval,
        waitSecondsAllowed: TimeInterval,
        startedAt: Date,
        subtasks: [SavedScreenAgentSubtask] = []
    ) {
        self.id = id
        self.stepsAllowed = stepsAllowed
        self.activeSecondsAllowed = activeSecondsAllowed
        self.waitSecondsAllowed = waitSecondsAllowed
        self.startedAt = startedAt
        self.subtasks = subtasks
    }

    var stepsTaken: Int { subtasks.reduce(0) { $0 + $1.stepsTaken } }
    var activeSeconds: TimeInterval { subtasks.reduce(0) { $0 + $1.activeSeconds } }
    var waitedSeconds: TimeInterval { subtasks.reduce(0) { $0 + $1.waitedSeconds } }
    var approvalsAsked: Int { subtasks.reduce(0) { $0 + $1.approvalsAsked } }
    var hasOpenSubtask: Bool { subtasks.contains { $0.ending == nil } }

    /// Ends every sub-task still open — the reply or task ended without it
    /// saying how (Esc, an error, elfhub quitting) — so it never reads as
    /// still running.
    mutating func closeOpenSubtasks(as ending: SavedScreenAgentSubtask.Ending, at finishedAt: Date) {
        for subtaskIndex in subtasks.indices where subtasks[subtaskIndex].ending == nil {
            subtasks[subtaskIndex].ending = ending
            subtasks[subtaskIndex].finishedAt = finishedAt
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, stepsAllowed, activeSecondsAllowed, waitSecondsAllowed, startedAt, subtasks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        stepsAllowed = (try? container.decodeIfPresent(Int.self, forKey: .stepsAllowed)) ?? 0
        activeSecondsAllowed = (try? container.decodeIfPresent(TimeInterval.self, forKey: .activeSecondsAllowed)) ?? 0
        waitSecondsAllowed = (try? container.decodeIfPresent(TimeInterval.self, forKey: .waitSecondsAllowed)) ?? 0
        startedAt = (try? container.decodeIfPresent(Date.self, forKey: .startedAt)) ?? Date(timeIntervalSince1970: 0)
        // Not try?: sub-tasks that aren't a list mean the record is damaged,
        // and the reply or task holding it drops it whole.
        subtasks = try container.decodeIfPresent([SavedScreenAgentSubtask].self, forKey: .subtasks) ?? []
    }
}

/// One sub-task an Elf handed over, and how it went.
nonisolated struct SavedScreenAgentSubtask: Codable, Equatable, Sendable, Identifiable {
    /// How a sub-task ended; nil on the record while it runs.
    enum Ending: String, Codable, Sendable {
        case reported
        case didNotReport
        case outOfSteps
        case stoppedByUser
        case usersStep
        case modelFailed
        /// The reply or task ended (an error, elfhub quitting) before it said how.
        case interrupted
        /// It stopped without failing (the user took over, an approval card
        /// went unanswered, the request ran out of steps or time) and is
        /// kept for an hour, so "continue" carries it on.
        case paused

        /// How a report's ending is kept (the record and the run trace),
        /// with its reason when it has one.
        static func recordedEnding(for reportEnding: ScreenAgentReport.Ending) -> (ending: Ending, reason: String?) {
            switch reportEnding {
            case .reported: return (.reported, nil)
            case .didNotReport: return (.didNotReport, nil)
            case let .outOfSteps(reason): return (.outOfSteps, reason)
            case .stoppedByUser: return (.stoppedByUser, nil)
            case .approvalTimedOut: return (.stoppedByUser, "the approval card went unanswered")
            case let .usersStep(reason): return (.usersStep, reason)
            case let .modelFailed(reason): return (.modelFailed, reason)
            }
        }
    }

    let id: UUID
    /// The Elf's wording of the sub-task.
    var task: String
    var contextFromElf: String?
    var doneWhen: String?
    /// The screen agent's model, as Settings › Models names it.
    var modelName: String
    /// The report's status ("done", "partly_done", "could_not"); nil until it reports.
    var status: String?
    var update: String
    var findings: String
    /// Each step's receipt ("click “Export…” (button) in Numbers"), typed
    /// text only as its length.
    var steps: [String]
    /// What the user told the screen agent while this sub-task ran
    /// (ScreenAgentSteering), in order: their own words.
    var usersWords: [String] = []
    var ending: Ending?
    var endingReason: String?
    /// What this sub-task used of the request's budget.
    var stepsTaken: Int
    var activeSeconds: TimeInterval
    var waitedSeconds: TimeInterval
    var approvalsAsked: Int
    var startedAt: Date
    var finishedAt: Date?
    /// A run trace of this sub-task was kept (Settings › "Record screen
    /// agent runs"), so its card can offer the replay.
    var hasTrace: Bool
    /// The tokens, estimated cost and dropped reasoning of its model's
    /// rounds; nil on records saved before these were kept.
    var usageTotals: ScreenAgentUsageTotals?

    init(
        id: UUID = UUID(),
        task: String,
        contextFromElf: String? = nil,
        doneWhen: String? = nil,
        modelName: String,
        startedAt: Date
    ) {
        self.id = id
        self.task = task
        self.contextFromElf = contextFromElf
        self.doneWhen = doneWhen
        self.modelName = modelName
        self.status = nil
        self.update = ""
        self.findings = ""
        self.steps = []
        self.ending = nil
        self.endingReason = nil
        self.stepsTaken = 0
        self.activeSeconds = 0
        self.waitedSeconds = 0
        self.approvalsAsked = 0
        self.startedAt = startedAt
        self.finishedAt = nil
        self.hasTrace = false
        self.usageTotals = nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, task, contextFromElf, doneWhen, modelName, status, update, findings, steps, ending, endingReason
        case stepsTaken, activeSeconds, waitedSeconds, approvalsAsked, startedAt, finishedAt, hasTrace, usageTotals, usersWords
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        task = (try? container.decodeIfPresent(String.self, forKey: .task)) ?? ""
        contextFromElf = try? container.decodeIfPresent(String.self, forKey: .contextFromElf)
        doneWhen = try? container.decodeIfPresent(String.self, forKey: .doneWhen)
        modelName = (try? container.decodeIfPresent(String.self, forKey: .modelName)) ?? ""
        status = try? container.decodeIfPresent(String.self, forKey: .status)
        update = (try? container.decodeIfPresent(String.self, forKey: .update)) ?? ""
        findings = (try? container.decodeIfPresent(String.self, forKey: .findings)) ?? ""
        steps = (try? container.decodeIfPresent([String].self, forKey: .steps)) ?? []
        usersWords = (try? container.decodeIfPresent([String].self, forKey: .usersWords)) ?? []
        // An ending a newer build wrote still ended: it must not read as running.
        if let endingRawValue = try? container.decodeIfPresent(String.self, forKey: .ending) {
            ending = Ending(rawValue: endingRawValue) ?? .interrupted
        } else {
            ending = nil
        }
        endingReason = try? container.decodeIfPresent(String.self, forKey: .endingReason)
        stepsTaken = (try? container.decodeIfPresent(Int.self, forKey: .stepsTaken)) ?? 0
        activeSeconds = (try? container.decodeIfPresent(TimeInterval.self, forKey: .activeSeconds)) ?? 0
        waitedSeconds = (try? container.decodeIfPresent(TimeInterval.self, forKey: .waitedSeconds)) ?? 0
        approvalsAsked = (try? container.decodeIfPresent(Int.self, forKey: .approvalsAsked)) ?? 0
        startedAt = (try? container.decodeIfPresent(Date.self, forKey: .startedAt)) ?? Date(timeIntervalSince1970: 0)
        finishedAt = try? container.decodeIfPresent(Date.self, forKey: .finishedAt)
        hasTrace = (try? container.decodeIfPresent(Bool.self, forKey: .hasTrace)) ?? false
        usageTotals = try? container.decodeIfPresent(ScreenAgentUsageTotals.self, forKey: .usageTotals)
    }
}

/// What one sub-task's model rounds used: tokens as the provider reported
/// them, the cost the usage ledger's prices give them, and in how many rounds
/// Claude dropped earlier thinking because the history before it changed (a
/// round counts only when it dropped a block no earlier round had: Claude
/// drops the same blocks again on every later round).
/// Kept on the sub-task's record and its run trace; never sent to a model.
nonisolated struct ScreenAgentUsageTotals: Codable, Equatable, Sendable {
    /// Input neither read from nor written to the cache.
    var inputTokens = 0
    var outputTokens = 0
    var cacheReadInputTokens = 0
    var cacheCreationInputTokens = 0
    /// The rounds' priced cost added up; nil while no round had a price
    /// (an unknown model, or one on this Mac or the ChatGPT plan).
    var estimatedCostInDollars: Double?
    var roundsThatLostEarlierThinking = 0

    var totalInputTokens: Int { inputTokens + cacheReadInputTokens + cacheCreationInputTokens }

    /// The share of all input that was read back from the prompt cache.
    var cacheReadShare: Double {
        guard totalInputTokens > 0 else { return 0 }
        return Double(cacheReadInputTokens) / Double(totalInputTokens)
    }

    /// Adds one round's usage and price (as the task journal prices rounds:
    /// `LanguageModelResponse.pricedRequest`).
    mutating func addRound(usage roundUsage: LanguageModelUsage?, pricing roundPricing: LanguageModelRequestPricing?) {
        if let roundUsage {
            inputTokens += roundUsage.inputTokens
            outputTokens += roundUsage.outputTokens
            cacheReadInputTokens += roundUsage.cacheReadInputTokens
            cacheCreationInputTokens += roundUsage.cacheCreationInputTokens
        }
        if let roundCostInDollars = roundPricing?.costInDollars {
            estimatedCostInDollars = (estimatedCostInDollars ?? 0) + roundCostInDollars
        }
    }

    private enum CodingKeys: String, CodingKey {
        case inputTokens, outputTokens, cacheReadInputTokens, cacheCreationInputTokens, estimatedCostInDollars, roundsThatLostEarlierThinking
    }

    init(
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheReadInputTokens: Int = 0,
        cacheCreationInputTokens: Int = 0,
        estimatedCostInDollars: Double? = nil,
        roundsThatLostEarlierThinking: Int = 0
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadInputTokens = cacheReadInputTokens
        self.cacheCreationInputTokens = cacheCreationInputTokens
        self.estimatedCostInDollars = estimatedCostInDollars
        self.roundsThatLostEarlierThinking = roundsThatLostEarlierThinking
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        inputTokens = (try? container.decodeIfPresent(Int.self, forKey: .inputTokens)) ?? 0
        outputTokens = (try? container.decodeIfPresent(Int.self, forKey: .outputTokens)) ?? 0
        cacheReadInputTokens = (try? container.decodeIfPresent(Int.self, forKey: .cacheReadInputTokens)) ?? 0
        cacheCreationInputTokens = (try? container.decodeIfPresent(Int.self, forKey: .cacheCreationInputTokens)) ?? 0
        estimatedCostInDollars = try? container.decodeIfPresent(Double.self, forKey: .estimatedCostInDollars)
        roundsThatLostEarlierThinking = (try? container.decodeIfPresent(Int.self, forKey: .roundsThatLostEarlierThinking)) ?? 0
    }
}
