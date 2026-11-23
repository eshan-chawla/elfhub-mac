//
//  ScreenAgentHandover.swift
//  elfhub
//
//  How an Elf hands screen work to the screen agent: the
//  hand_to_screen_agent tool, and what one user request shares across all
//  the sub-tasks it hands over — one budget of steps, active time and
//  waits (ComputerUseRequestBudget) with a deadline, a cap on hand-overs, the
//  steps done, and whether screen work is over for the turn (the user
//  stopped it, or the next step is theirs). After a sub-task that acted, an
//  Elf that can see images gets a fresh screenshot with the report, and its
//  earlier pointing no longer counts. Consent is only ever judged
//  against the user's own words, never the sub-task an Elf wrote.
//

import CoreGraphics
import Foundation

/// Why the screen agent can't start (no model that can act, no screen),
/// in words the Elf passes on to the user.
struct ScreenWorkUnavailable: Error, Equatable {
    var reasonForElf: String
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
    }

    let userWords: String
    /// Steps, active time, waits and approval cards for the whole request,
    /// shared by every sub-task.
    let requestBudget: ComputerUseRequestBudget
    var stepsLeftForRequest: Int { requestBudget.stepsLeft }
    private(set) var handoverCount = 0
    private(set) var isClosedForThisTurn = false
    private(set) var performedStepDescriptions: [String] = []
    private(set) var performedStepApplicationBundleIdentifiers: [String?] = []
    private(set) var stepLeftWaitingForApproval: String?
    private(set) var didTryToAct = false
    private(set) var lastReport: ScreenAgentReport?
    /// Every sub-task's report, in order.
    private(set) var reports: [ScreenAgentReport] = []

    /// Whether the request's screen work worked (what a recipe needs): every
    /// sub-task finished, said done and reported — not only the last one.
    var everySubtaskWasDoneAndReported: Bool {
        !reports.isEmpty && reports.allSatisfy { report in
            report.status == .done && report.ending == .reported
        }
    }

    /// The newest screenshot the Elf was sent with a report (the screen after
    /// the screen agent acted); the Elf's later pointing refers to it. Nil
    /// before any, and again when the screen changed and couldn't be captured.
    private(set) var captureShownToElf: CompanionScreenCapture?

    private let maximumHandoversForRequest: Int
    private let prepareScreenAgent: @MainActor (_ userWordsForConsent: String) async -> Result<ScreenAgentSetup, ScreenWorkUnavailable>
    private let onStepPerformed: (String) -> Void
    private let captureScreenForElf: (@MainActor (_ displayID: CGDirectDisplayID) async -> CompanionScreenCapture?)?
    private let elfCoordinateConvention: ModelCoordinateConvention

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
        onStepPerformed: @escaping (String) -> Void = { _ in },
        /// Captures the display the screen agent worked on, at the Elf's own
        /// image size and with the privacy checks, to send the Elf with the
        /// report. Nil when the Elf can't see images (a background worker,
        /// a text-only model): it gets the report alone.
        captureScreenForElf: (@MainActor (_ displayID: CGDirectDisplayID) async -> CompanionScreenCapture?)? = nil,
        /// How the Elf gives coordinates, for that screenshot's description.
        elfCoordinateConvention: ModelCoordinateConvention = .imagePixels
    ) {
        self.userWords = userWords
        self.requestBudget = ComputerUseRequestBudget(totalSteps: totalStepsForRequest, deadline: deadline)
        self.maximumHandoversForRequest = Self.maximumHandovers(totalStepsForRequest: totalStepsForRequest)
        self.prepareScreenAgent = prepareScreenAgent
        self.onStepPerformed = onStepPerformed
        self.captureScreenForElf = captureScreenForElf
        self.elfCoordinateConvention = elfCoordinateConvention
    }

    /// Runs one sub-task, or says why it can't. Throws only on cancellation.
    func handOver(_ subtask: ScreenAgentSubtask, toolContext: ElfToolContext) async throws -> ElfToolOutcome {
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
        // Only the user's own words go to consent: the sub-task is the
        // Elf's wording, and a model's words must never authorize a send,
        // delete or purchase.
        let screenAgentSetup: ScreenAgentSetup
        switch await prepareScreenAgent(userWords) {
        case let .success(preparedSetup):
            screenAgentSetup = preparedSetup
        case let .failure(screenWorkUnavailable):
            return .failure(screenWorkUnavailable.reasonForElf)
        }

        handoverCount += 1
        let runResult: ScreenAgentRunResult
        do {
            runResult = try await ScreenAgentRunner.runSubtask(
                subtask,
                userWords: userWords,
                languageModelProvider: screenAgentSetup.languageModelProvider,
                screen: screenAgentSetup.screen,
                firstCapture: screenAgentSetup.firstCapture,
                limits: .forSubtask(maximumSteps: min(Self.maximumStepsPerSubtask, stepsLeftForRequest)),
                requestBudget: requestBudget,
                toolContext: toolContext,
                onStepPerformed: onStepPerformed
            )
        } catch {
            // Esc throws before the run's result exists. A sub-task that
            // started may have acted, so the run's clean-up (pointer back,
            // the pill's "acting" cleared) must still happen; it's harmless
            // when nothing was done.
            didTryToAct = true
            throw error
        }

        var report = runResult.report
        report.handoversLeftForRequest = max(0, maximumHandoversForRequest - handoverCount)
        performedStepDescriptions.append(contentsOf: report.performedStepDescriptions)
        performedStepApplicationBundleIdentifiers.append(contentsOf: runResult.performedStepApplicationBundleIdentifiers)
        // The newest sub-task's waiting step is the one "continue" picks up.
        stepLeftWaitingForApproval = runResult.stepLeftWaitingForApproval
        didTryToAct = didTryToAct || runResult.didTryToAct
        if report.closesScreenWorkForThisTurn {
            isClosedForThisTurn = true
        }
        lastReport = report
        reports.append(report)
        toolContext.influencedBy.insert(.screen)
        // The user's step leaves the Elf one more round to tell them what's
        // theirs to do; only the user stopping it ends the Elf's turn.
        let endsTheElfsRun = report.ending == .stoppedByUser
        var outcome = ElfToolOutcome(resultText: report.textForElf, endsTheRun: endsTheElfsRun)
        // A sub-task that only looked left the screen as the Elf saw it.
        guard runResult.didTryToAct else { return outcome }
        // Whatever the Elf pointed at before may have moved, even when no
        // new screenshot can be sent.
        outcome.invalidatesEarlierGuidance = true
        captureShownToElf = nil
        // No round follows a run that ended, so nobody would see it.
        guard !endsTheElfsRun, let captureScreenForElf else { return outcome }
        let captureAfterWork = await captureScreenForElf(screenAgentSetup.firstCapture.displayID)
        try Task.checkCancellation()
        guard let captureAfterWork else { return outcome }
        captureShownToElf = captureAfterWork
        let coordinateDescription = elfCoordinateConvention.screenshotLabelSuffix(
            sentImageWidthInPixels: captureAfterWork.screenshotWidthInPixels,
            sentImageHeightInPixels: captureAfterWork.screenshotHeightInPixels
        )
        outcome.image = LanguageModelImage(
            data: captureAfterWork.imageData,
            label: captureAfterWork.label + coordinateDescription
        )
        // Said in the text too: Claude drops an image's label inside a tool result.
        outcome.resultText += "\n\nhere's the screen now, after the screen agent's work; point_at and annotate now refer to this screenshot" + coordinateDescription + "."
        return outcome
    }
}

/// The Elf's way onto the screen: it sees the screen but can't act on it
/// itself, so it hands one sub-task at a time to the screen agent. Only put
/// in a registry when screen work is allowed for the turn.
struct HandToScreenAgentTool: ElfTool {
    static let toolName = "hand_to_screen_agent"
    static let missingTaskReason = "say what to do in task."

    static let toolDefinition = LanguageModelToolDefinition(
        name: toolName,
        description: "Have the screen agent do something on the user's screen: click, type, scroll, open apps and websites. You can see the screen but can't act on it yourself. Give one clear sub-task; you get a short report back with what it did and what it found. For a long job, hand over one part at a time.",
        inputSchema: [
            "type": "object",
            "properties": [
                "task": ["type": "string", "description": "what to do, concretely"],
                "context": ["type": "string", "description": "what you already know that helps: what the user wants, where things are, values to type"],
                "done_when": ["type": "string", "description": "how it will know the sub-task is finished"],
            ],
            "required": ["task"],
        ]
    )

    let screenWork: ScreenWorkForTurn
    let group = ElfToolGroup.screen
    let resultFeedsBackToModel = true
    var definition: LanguageModelToolDefinition { Self.toolDefinition }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        guard let subtask = ScreenAgentSubtask(argumentsJSON: argumentsJSON) else {
            return .failure(Self.missingTaskReason)
        }
        return try await screenWork.handOver(subtask, toolContext: context)
    }
}
