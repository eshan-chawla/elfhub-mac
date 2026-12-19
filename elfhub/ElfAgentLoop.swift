//
//  ElfAgentLoop.swift
//  elfhub
//
//  Lets the model use its tools within one turn. Each round streams the
//  model's reply; calls to the elf's own tools (hand_to_screen_agent among
//  them) are run and their results sent back for another round, and
//  guidance calls (point, annotate) are collected to be drawn once at the
//  end, answered with "shown" — until a tool sends back a newer screenshot
//  (look_at_screen, or a hand-over that acted): then the ones made so far
//  are dropped. Pointing made before the Elf saw any screenshot is answered
//  "not shown: look first" and never drawn. The screen agent's own run
//  uses the same loop with a ComputerUseStepExecutor, which carries out its
//  screen steps.
//  The loop stops when the model has answered and needs no result back, or
//  at the round cap, where it's told to answer with what it has — in a
//  foreground turn also a round after one tool failed three rounds in a
//  row, told the same way (other runs stop there with an error). The
//  conversation only ever grows between rounds — nothing sent once is
//  edited later — since Claude 5 models reject changed history. Every
//  round's text goes to the same reply; cancellation (Esc) is checked
//  before every round and every tool.
//
//  When the user picked "the model's own search" in Settings › Tools and capabilities, an
//  elf with the web on searches inside the model call (Claude's web search
//  tool, run by Anthropic) when its model has one, instead of the stand-in
//  web_search. That's decided once per run so every
//  round sends the same tools; a search it ran counts as using the web, and
//  a turn the server paused during its searches is sent back to continue.
//

import Foundation

/// Limits for a long run (a background task): stop when the time is up or
/// the model has written this many output tokens.
struct ElfAgentLoopBudget {
    var maximumOutputTokens: Int
    var deadline: Date
}

enum ElfAgentLoopError: LocalizedError, Equatable {
    case budgetExceeded
    /// One tool failed in several rounds in a row; the reason names the tool
    /// and says what its last failure was.
    case sameToolKeptFailing(reason: String)

    var errorDescription: String? {
        switch self {
        // Not localized: becomes the task's failure reason, which the main Elf also reads.
        case .budgetExceeded: return "it ran out of time or room for this task"
        case let .sameToolKeptFailing(reason): return reason
        }
    }
}

/// Counts, per tool, the rounds in a row in which it failed, so a model that
/// keeps sending a tool bad arguments can't use up every round of a run (the
/// screen agent has the same stop for its steps: ComputerUseLoopGuard).
/// Counted per round, not per call: a round that reads three candidate paths
/// in parallel and misses all three is one failure.
nonisolated struct ElfToolFailureStreak {
    static let maximumConsecutiveFailures = 3

    struct ToolResult {
        let toolName: String
        let failed: Bool
        let failureText: String
    }

    private var consecutiveFailedRoundsByToolName: [String: Int] = [:]

    /// Records one round's tool results. A tool scores a failure when it was
    /// called and every call to it failed; one success resets its count;
    /// tools not called keep theirs. Returns why the run should stop, or nil.
    mutating func recordRound(_ toolResults: [ToolResult]) -> String? {
        var stopReason: String?
        for toolName in Set(toolResults.map(\.toolName)).sorted() {
            let resultsOfThisTool = toolResults.filter { $0.toolName == toolName }
            guard resultsOfThisTool.allSatisfy(\.failed) else {
                consecutiveFailedRoundsByToolName[toolName] = 0
                continue
            }
            let failedRoundsInARow = (consecutiveFailedRoundsByToolName[toolName] ?? 0) + 1
            consecutiveFailedRoundsByToolName[toolName] = failedRoundsInARow
            if failedRoundsInARow >= Self.maximumConsecutiveFailures, stopReason == nil,
               let lastFailureText = resultsOfThisTool.last?.failureText {
                stopReason = "\(toolName) failed \(Self.maximumConsecutiveFailures) times in a row: \(lastFailureText)"
            }
        }
        return stopReason
    }
}

struct ElfAgentLoopResult {
    /// The text of every round, joined.
    var replyText: String
    /// Guidance calls from every round, in order, for the pipeline to draw.
    var guidanceToolCalls: [LanguageModelToolCall]
    var toolOutcomes: [ElfToolOutcome]
    var roundsUsed: Int
    var outputTokensUsed: Int = 0
    /// Screen calls of the round a tool ended the run in that never ran (they
    /// hadn't started when the run-ending call came).
    var screenCallsNotCarriedOut = 0
    /// Whether a screen step of that round failed; the model never saw its result.
    var screenStepFailedInEndingRound = false
    /// A tool sent back a newer screenshot (a look, or the screen agent
    /// acted): guidance from before it was dropped, and what's left refers
    /// to the newest screenshot a tool sent back.
    var guidanceWasInvalidated = false
    /// The run's whole conversation as it ended: every request's messages,
    /// then — when a step's stop ended it — the last round's reply and its
    /// results, so a paused screen run can carry on by appending to it.
    var conversation: [LanguageModelMessage] = []
    /// Whether the run's requests drop thinking whose history no longer
    /// matches (a round had one dropped): a resume of its conversation must too.
    var dropsThinkingThatNoLongerMatchesItsHistory = false
}

@MainActor
enum ElfAgentLoop {
    /// Added to the newest message of the last allowed round.
    static let answerNowInstruction = "you've used all your tool rounds for this reply. answer now with what you have."
    /// The note in a held step's turn, which makes it new input so the
    /// higher effort after it applies to the check round.
    static let heldStepCheckNote = "a step was held for a check: look closely at its target before you send it again."
    /// The note in the turn after the check, where the effort goes back.
    static let afterHeldStepCheckNote = "the check is over; carry on with the task."

    /// Added instead, in a foreground turn, to the round after one tool
    /// failed in three rounds in a row (see endsRunOnRepeatedToolFailure).
    static let repeatedToolFailureInstruction = "this tool failed three times; answer the user now with what you have"

    /// Said, shown and kept in history when that round still says nothing
    /// (it tried another tool instead), so the turn doesn't end in silence.
    /// Localized although the model reads it in later turns' history: it is
    /// the Elf's reply to the user, in the user's language (an exception the
    /// Strings rule names).
    static let repeatedToolFailureFallbackReply = String(
        localized: "A tool kept failing, so I couldn't finish that.",
        comment: "Elf reply when a tool kept failing and the Elf said nothing."
    )

    /// Said when the last round asked for screen steps that can't run.
    /// Localized although it lands in history: part of the Elf's reply (an
    /// exception the Strings rule names).
    static let skippedFinalStepsNote = String(
        localized: "(i ran out of steps before doing the last part.)",
        comment: "Added to an Elf's reply when its last screen steps couldn't run."
    )

    /// What a hand-over asked for in the last round gets back instead of a report.
    /// Why a hand-over started while the reply streamed was stopped.
    static let handOverStoppedForFallbackReason = "the reply restarted on another model"
    static let handOverStoppedForRefusalReason = "the reply was declined"
    static let handOverStoppedForFailedReplyReason = "the reply broke off"

    static let handoverSkippedOnFinalRoundReason = "no room left to read a report this turn; tell the user what's left."

    /// What a guidance call "returns" to the model.
    static let guidanceToolResultText = "shown to the user on their screen"

    /// What a guidance call gets back when a tool in the same round changed
    /// the screen: it was made against the old screenshot.
    static let guidanceNotShownAfterScreenChangedText = "not shown: the screen changed; point again on the new screenshot"

    /// What a guidance call gets back after screen work, when the user has
    /// switched the pointer and marks off while acting.
    static let guidanceNotShownBecauseMarksAreOffText = "not shown: on-screen marks are off during screen work; describe it instead"

    /// What a guidance call gets back when the Elf hasn't seen the screen
    /// yet this turn: it would be pointing blind.
    static let guidanceNotShownBeforeLookingText = "not shown: look at the screen first (look_at_screen)"

    /// The look-first rule is for pointing and drawing: erasing, restyling
    /// or keeping a mark already up by its name isn't blind, so it goes
    /// through. Every other reason holds for every call.
    static func reasonGuidanceCallIsNotShown(
        _ toolCall: LanguageModelToolCall,
        reasonThisRoundsGuidanceIsNotShown: String?
    ) -> String? {
        if reasonThisRoundsGuidanceIsNotShown == guidanceNotShownBeforeLookingText,
           GuidanceToolDefinitions.onlyChangesMarksOnScreen(toolCall) {
            return nil
        }
        return reasonThisRoundsGuidanceIsNotShown
    }

    /// What a look in the last allowed round gets back: no round after it
    /// would see the screenshot, so none is taken.
    static let lookSkippedOnFinalRoundReason = "no room left to look at the screen this turn; answer with what you have."

    /// Searches the model may run itself within one request.
    static let providerWebSearchesPerRequest = 5

    /// The model's own web search for this run, or nil. Only in a background
    /// session (a task's run; a foreground turn never searches), when the user
    /// picked it in Settings › Tools and capabilities, the elf has the web on (its web tools
    /// are in the registry and the switch is still on), the model can
    /// search, and the run can't also reach the user's folders — unless the
    /// elf allows both: what the server searches can't be stopped halfway
    /// like our own tools.
    static func providerWebSearch(
        toolRegistry: ElfToolRegistry,
        toolContext: ElfToolContext?,
        languageModelProvider: LanguageModelProvider
    ) -> LanguageModelProviderWebSearch? {
        guard let toolContext,
              ElfWebTools.isBackgroundSession(toolContext),
              languageModelProvider.supportsProviderWebSearch,
              toolRegistry.prefersModelsOwnWebSearch,
              ElfWebTools.isWebStillOn(for: toolContext) else { return nil }
        let allowsWebAndUserFoldersTogether = toolContext.elf.configuration.capabilities.allowsWebAndUserFoldersTogether
        let mayReachUserFolders = toolRegistry.containsTool(inGroup: .userFolders) || toolContext.usedResources.contains(.userFolders)
        if mayReachUserFolders && !allowsWebAndUserFoldersTogether { return nil }
        return LanguageModelProviderWebSearch(maximumSearchesPerRequest: providerWebSearchesPerRequest)
    }

    /// The user's words to the screen agent as one text block, or none.
    private static func usersWordsBlocks(_ usersWords: [String]) -> [LanguageModelContentBlock] {
        usersWords.isEmpty ? [] : [.text(ScreenAgentSteering.messageTextForTheModel(usersWords))]
    }

    /// Adds the assistant's turn, continuing the previous assistant message
    /// when the server paused it (one turn, not two in a row). A turn with
    /// nothing but blank text (or nothing at all) said nothing and isn't
    /// added: providers refuse an empty reply. Anything else in it — a
    /// search Claude ran itself, thinking — is kept.
    private static func appendAssistantContent(_ assistantContent: [LanguageModelContentBlock], to messages: inout [LanguageModelMessage]) {
        guard !assistantContent.allSatisfy(\.isBlankText) else { return }
        if let lastMessage = messages.last, lastMessage.role == .assistant {
            messages[messages.count - 1] = LanguageModelMessage(role: .assistant, content: lastMessage.content + assistantContent)
        } else {
            messages.append(LanguageModelMessage(role: .assistant, content: assistantContent))
        }
    }

    static func run(
        initialRequest: LanguageModelRequest,
        languageModelProvider: LanguageModelProvider,
        toolRegistry: ElfToolRegistry,
        toolContext: ElfToolContext?,
        guidanceToolNames: Set<String>,
        maximumRounds: Int,
        budget: ElfAgentLoopBudget? = nil,
        textOnlyRoundNudge: String? = nil,
        maximumTextOnlyRoundNudges: Int = 2,
        computerUseExecutor: ComputerUseStepExecutor? = nil,
        /// Added to the newest message of the last allowed round (the
        /// screen agent is told to report instead of to answer).
        lastRoundInstruction: String = answerNowInstruction,
        /// Whether one tool failing in three rounds in a row ends the run
        /// with `sameToolKeptFailing` (tasks, schedules, the screen agent).
        /// A foreground turn passes false: the user still gets an answer.
        endsRunOnRepeatedToolFailure: Bool = true,
        /// Tools whose call ends the run (the screen agent's report_back):
        /// screen steps announced after one in the stream never start.
        runEndingToolNames: Set<String> = [],
        /// Why pointing and marks made now aren't drawn, or nil when they
        /// may be: the Elf hasn't seen a screenshot it can point on yet (see
        /// ScreenLookForTurn), or the user switched marks off for screen work.
        reasonGuidanceIsNotShown: @MainActor () -> String? = { nil },
        /// How long a screen round waits before it's asked for again after its
        /// reply broke off mid-stream, one entry per retry (shortened in tests).
        midStreamRetryDelaysInSeconds: [Double] = LanguageModelRetryPolicy.screenRoundMidStreamRetryDelaysInSeconds,
        onReplyTextDelta: @escaping @MainActor @Sendable (String) -> Void,
        /// Told each progress note the model writes between tool calls (the
        /// screen agent's, shown to the user; never part of the reply).
        onProgressNote: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        /// Told the names of the tools the round called (empty when it only
        /// talked), so speech can tell a round that handed screen work over.
        onModelRoundEnded: @MainActor (_ calledToolNames: [String]) -> Void,
        /// Told when a round whose reply broke off is asked for again, so the
        /// broken reply's words (already passed on) can be set aside.
        onRoundAskedAgain: @MainActor () -> Void = {},
        /// Told each round's token use (nil when the service gave none), its
        /// price, and the earlier thinking Claude dropped from it, so a
        /// background task's journal and a screen sub-task's record can keep
        /// them round by round.
        onModelRoundUsage: @MainActor (
            _ usage: LanguageModelUsage?,
            _ pricing: LanguageModelRequestPricing?,
            _ droppedThinkingBlocks: [LanguageModelDroppedThinkingBlock]
        ) -> Void = { _, _, _ in },
        /// Told, before a round's own tools run, how many screen calls the
        /// round has and whether it is the run's last, so a tool can tell a
        /// report sent alone from one sent with steps.
        onRoundToolsStarting: @MainActor (_ screenCallCount: Int, _ isFinalRound: Bool) -> Void = { _, _ in },
        /// Told each tool result recorded in a round, by tool name.
        onToolFinished: @MainActor (_ toolName: String, _ toolOutcome: ElfToolOutcome) -> Void = { _, _ in },
        /// The Elf's turn: a hand_to_screen_agent call that is the reply's
        /// first tool call starts as soon as it has fully arrived, while the
        /// rest of the reply streams (never on the last round, never in a
        /// screen run). Its outcome is used once the round ends.
        startsHandOverWhileStreaming: Bool = false,
        /// Stops a hand-over started that way whose call no longer counts
        /// (the reply restarted on a fallback model, was declined or failed),
        /// with why; then its task is cancelled.
        stopHandOverStartedWhileStreaming: @escaping @MainActor (_ reason: String) -> Void = { _ in },
        /// The screen agent's run: what the user said to it while it worked
        /// (ScreenAgentSteering), taken once per round and appended after
        /// that round's results, before the next round. Never edits what was sent.
        takeUsersWordsForNextRound: @MainActor () -> [String] = { [] },
        /// Asked before each round for words the user told a background
        /// task while it worked (each already framed for the model). They go
        /// at the end of the newest message, which hasn't been sent yet, so
        /// no message already sent ever changes.
        takeSteeringTexts: @MainActor () -> [String] = { [] }
    ) async throws -> ElfAgentLoopResult {
        var messages = initialRequest.messages
        // The last round's reply and results when the run ended on them.
        var endingRoundMessages: [LanguageModelMessage] = []
        // What the ending round itself sent (its last-round instruction
        // included), which the conversation returned must start with: a run
        // resumed by appending must send exactly what the model saw.
        var messagesTheEndingRoundSent: [LanguageModelMessage]?
        var roundReplyTexts: [String] = []
        var guidanceToolCalls: [LanguageModelToolCall] = []
        var toolOutcomes: [ElfToolOutcome] = []
        var roundsUsed = 0
        var outputTokensUsed = 0
        var textOnlyRoundNudgesUsed = 0
        var screenCallsNotCarriedOut = 0
        var screenStepFailedInEndingRound = false
        var guidanceWasInvalidated = false
        var toolFailureStreak = ElfToolFailureStreak()
        // The round the run ends with and what that round is told: the round
        // cap, or the round after a foreground turn's tool kept failing.
        var lastRoundNumber = maximumRounds
        var instructionForLastRound = lastRoundInstruction
        // Set when that last round is a foreground turn's answer after a
        // tool kept failing.
        var lastRoundAnswersAfterRepeatedToolFailure = false
        // Set when a run on the screen was stopped by its guard: from then on
        // the model only sums up, without acting.
        var isComputerUseSummaryRound = false
        // Set once Claude reports thinking it dropped because the history
        // before it changed: the rest of this conversation drops such
        // thinking instead of failing (the setting isn't kept between
        // requests, so every later round has to carry it).
        var dropsThinkingThatNoLongerMatchesItsHistory = initialRequest.dropsThinkingThatNoLongerMatchesItsHistory
        // The screen agent's check round after a held step thinks at high
        // effort; this is the effort to go back to after it (nil: none raised).
        var effortToRestoreAfterCheckRound: LanguageModelReasoningEffort?
        let providerWebSearch = providerWebSearch(
            toolRegistry: toolRegistry,
            toolContext: toolContext,
            languageModelProvider: languageModelProvider
        )

        // A loop run inside another's round (the screen agent's, sharing a
        // worker's context) mustn't promote the outer round's reads early.
        let isOutermostLoopOnTheLedger = toolContext?.turnEffectLedger.agentLoopStarted() ?? false
        defer { toolContext?.turnEffectLedger.agentLoopEnded() }

        for roundNumber in 1...max(1, maximumRounds) {
            try Task.checkCancellation()
            if let budget, Date() >= budget.deadline { throw ElfAgentLoopError.budgetExceeded }
            // Files read in the round before: the model has seen them now
            // (read before replace).
            if isOutermostLoopOnTheLedger { toolContext?.turnEffectLedger.promotePendingReads() }
            // The newest message is the user's and unsent (the task, or the last round's results): steering
            // words join it. After a turn the server paused the newest is the model's, so they wait a round.
            if let newestMessage = messages.last, newestMessage.role == .user {
                let steeringTexts = takeSteeringTexts()
                if !steeringTexts.isEmpty {
                    messages[messages.count - 1] = LanguageModelMessage(
                        role: .user,
                        content: newestMessage.content + steeringTexts.map { LanguageModelContentBlock.text($0) }
                    )
                }
            }
            // The tools stay defined on the last round (providers refuse a
            // conversation with tool calls but no tools); the model is told
            // to answer instead.
            let isLastAllowedRound = roundNumber == lastRoundNumber && roundNumber > 1
            // Told in the newest message rather than the system prompt, so
            // the system prompt (and Claude's prompt cache behind it) stays
            // the same every round. Only on the last allowed round, which no
            // round follows: a copy edited for one round and sent unedited
            // the next is changed history, which Claude 5 models refuse. A
            // run on the screen that its guard ended needs nothing added —
            // the last step's result already says to stop and report.
            var roundMessages = messages
            let finalRoundInstruction = isLastAllowedRound && !isComputerUseSummaryRound ? instructionForLastRound : nil
            if let finalRoundInstruction, let lastMessage = roundMessages.last {
                // An effort message is never edited: the instruction follows it.
                if lastMessage.role == .user, lastMessage.effortChange == nil {
                    roundMessages[roundMessages.count - 1] = LanguageModelMessage(
                        role: .user,
                        content: lastMessage.content + [.text(finalRoundInstruction)]
                    )
                } else {
                    // After a turn the server paused, the last message is the
                    // assistant's: the instruction comes as its own message.
                    roundMessages.append(LanguageModelMessage(role: .user, content: [.text(finalRoundInstruction)]))
                }
            }
            var roundRequest = LanguageModelRequest(
                systemPrompt: initialRequest.systemPrompt,
                messages: roundMessages,
                // The model's own search replaces the stand-in web_search
                // (the same name can't be two tools).
                tools: providerWebSearch == nil ? initialRequest.tools : initialRequest.tools.filter { $0.name != "web_search" },
                maxOutputTokens: initialRequest.maxOutputTokens,
                reasoningEffort: initialRequest.reasoningEffort
            )
            roundRequest.providerWebSearch = providerWebSearch
            roundRequest.usesAnthropicComputerToolset = initialRequest.usesAnthropicComputerToolset
            roundRequest.dropsThinkingThatNoLongerMatchesItsHistory = dropsThinkingThatNoLongerMatchesItsHistory
            // The screen agent names its own category (.screenWork).
            roundRequest.usageCategory = initialRequest.usageCategory
            roundRequest.wantsProgressNotes = initialRequest.wantsProgressNotes
            // Screen steps start as soon as each call is complete, while the
            // rest of the reply is still arriving (Claude's computer toolset
            // announces them) — not on the last round, whose steps never run.
            let mayStartStepsWhileStreaming = computerUseExecutor.map { !$0.hasEnded } == true && roundNumber < lastRoundNumber
            var roundResponseAndItsSteps: (response: LanguageModelResponse, streamedRound: StreamedComputerUseRound)?
            var midStreamRetriesUsed = 0
            let mayStartHandOverWhileStreaming = startsHandOverWhileStreaming && computerUseExecutor == nil
                && roundNumber < lastRoundNumber && toolContext != nil
            let handOverStartedWhileStreaming = HandOverStartedWhileStreaming()
            while roundResponseAndItsSteps == nil {
                let streamedRound = StreamedComputerUseRound()
                let cutOffRoundUsage = CutOffRoundUsageBox()
                // This request uses the prompt cache: the run's waits keep it
                // warm from here (Claude's own API only), with this request.
                if let computerUseExecutor {
                    var keepAlive: (@MainActor () async -> Void)?
                    if languageModelProvider.supportsPromptCacheKeepAlive {
                        let requestToKeepWarm = roundRequest
                        keepAlive = { @MainActor in
                            do {
                                try await languageModelProvider.keepPromptCacheWarm(for: requestToKeepWarm)
                            } catch {
                                // Only an optimization: a failed keep-alive
                                // means the next round writes the cache again.
                                print("⚠️ Couldn't keep the prompt cache warm: \(error.localizedDescription)")
                            }
                        }
                    }
                    computerUseExecutor.modelRequestWasSent(keepingPromptCacheWarmWith: keepAlive)
                }
                do {
                    let attemptResponse = try await withTaskCancellationHandler {
                        try await languageModelProvider.streamResponse(roundRequest) { streamEvent in
                            switch streamEvent {
                            case let .textDelta(textDelta):
                                onReplyTextDelta(textDelta)
                            case .usageReported:
                                // Not output: the usage-recording wrapper counts it.
                                return
                            case let .cutOffRoundUsage(usage, pricing):
                                cutOffRoundUsage.usage = usage
                                cutOffRoundUsage.pricing = pricing
                            case let .progressNote(noteText):
                                onProgressNote(noteText)
                            case .replyRestartedOnFallbackModel:
                                // The call that started it no longer exists
                                // (the fallback model writes its own reply).
                                handOverStartedWhileStreaming.stop(
                                    reason: Self.handOverStoppedForFallbackReason,
                                    stopHandOver: stopHandOverStartedWhileStreaming
                                )
                            case let .toolCallCompleted(completedToolCall):
                                handOverStartedWhileStreaming.completedCallCount += 1
                                if mayStartHandOverWhileStreaming,
                                   handOverStartedWhileStreaming.completedCallCount == 1,
                                   completedToolCall.toolName == HandToScreenAgentTool.toolName,
                                   let handOverTool = toolRegistry.tool(named: completedToolCall.toolName),
                                   let toolContext {
                                    // Counted before it runs, so the turn never
                                    // starts over on another model after it.
                                    toolContext.turnEffectLedger.recordToolCallStarting(
                                        toolName: completedToolCall.toolName,
                                        argumentsJSON: completedToolCall.argumentsJSON
                                    )
                                    toolContext.turnEffectLedger.didActOnScreen = true
                                    handOverStartedWhileStreaming.start(completedToolCall, tool: handOverTool, context: toolContext)
                                    return
                                }
                                // The run ends with this call (report_back): a
                                // step after it would act once the report is
                                // written, unseen by anyone.
                                if runEndingToolNames.contains(completedToolCall.toolName) {
                                    streamedRound.closeToNewSteps()
                                    return
                                }
                                guard mayStartStepsWhileStreaming,
                                      let computerUseExecutor,
                                      ComputerUseToolCallTranslator.isComputerUseCall(completedToolCall) else { return }
                                streamedRound.start(completedToolCall, on: computerUseExecutor)
                            }
                        }
                    } onCancel: {
                        streamedRound.cancelFromAnyThread()
                        handOverStartedWhileStreaming.cancelFromAnyThread()
                    }
                    roundResponseAndItsSteps = (attemptResponse, streamedRound)
                } catch {
                    // Esc or a failed reply: steps already started stop before
                    // their next event, and nothing more starts.
                    await streamedRound.stopStartedSteps()
                    // Esc is the user's stop, not a broken reply: no reason
                    // goes on the record, which then says the user stopped it.
                    let wasStoppedByUser = Task.isCancelled || error is CancellationError
                    await handOverStartedWhileStreaming.stopAndWait(
                        reason: wasStoppedByUser ? nil : Self.handOverStoppedForFailedReplyReason,
                        stopHandOver: stopHandOverStartedWhileStreaming
                    )
                    // A round cut off after the provider reported usage was
                    // billed all the same: counted once, here, as the ledger did.
                    if let usage = cutOffRoundUsage.usage {
                        onModelRoundUsage(usage, cutOffRoundUsage.pricing, [])
                    }
                    // A screen round whose reply broke off (the service busy,
                    // the connection dropped) is asked for again, unchanged,
                    // so a long run doesn't end on a blip — but only while
                    // none of its steps had started: one that had may have
                    // acted, and its result belongs to the reply that's gone.
                    let mayAskForTheRoundAgain = computerUseExecutor != nil
                        && streamedRound.startedStepCount == 0
                        && !Task.isCancelled
                        && midStreamRetriesUsed < midStreamRetryDelaysInSeconds.count
                        && LanguageModelRetryPolicy.isTransientStreamFailure(error)
                    guard mayAskForTheRoundAgain else { throw error }
                    let secondsBeforeAskingAgain = midStreamRetryDelaysInSeconds[midStreamRetriesUsed]
                    midStreamRetriesUsed += 1
                    onRoundAskedAgain()
                    print("⚠️ A screen round's reply broke off (\(error.localizedDescription)); asking again in \(secondsBeforeAskingAgain) s")
                    if secondsBeforeAskingAgain > 0 {
                        try await Task.sleep(nanoseconds: UInt64(secondsBeforeAskingAgain * 1_000_000_000))
                    }
                }
            }
            guard let (roundResponse, streamedRound) = roundResponseAndItsSteps else { throw CancellationError() }
            // The round was billed whatever happens next (a cancel, the budget).
            onModelRoundUsage(roundResponse.usage, roundResponse.pricedRequest, roundResponse.droppedThinkingBlocks)
            if roundResponse.droppedThinkingBlocks.contains(where: \.isFromChangedHistory) {
                dropsThinkingThatNoLongerMatchesItsHistory = true
            }
            // A hand-over started from a call the finished reply doesn't
            // hold (declined, or replaced by a fallback model's reply) stops.
            if handOverStartedWhileStreaming.isRunning,
               roundResponse.stopReason == .refusal
                || !roundResponse.toolCalls.contains(where: { $0.toolCallIdentifier == handOverStartedWhileStreaming.toolCallIdentifier }) {
                await handOverStartedWhileStreaming.stopAndWait(
                    reason: roundResponse.stopReason == .refusal ? Self.handOverStoppedForRefusalReason : Self.handOverStoppedForFallbackReason,
                    stopHandOver: stopHandOverStartedWhileStreaming
                )
            }
            // One stopped while the reply streamed (a fallback restart) is
            // awaited too, before any of the round's tools run: otherwise the
            // fallback model's own hand-over could run beside it.
            await handOverStartedWhileStreaming.waitUntilStoppedHandOverHasEnded()
            // From here on, any way out of the round first stops the steps
            // that started while the reply arrived (they run in their own
            // tasks, which the turn's cancellation doesn't reach by itself).
            if Task.isCancelled {
                await streamedRound.stopStartedSteps()
                await handOverStartedWhileStreaming.stopAndWait(reason: nil, stopHandOver: stopHandOverStartedWhileStreaming)
                throw CancellationError()
            }
            roundsUsed = roundNumber
            outputTokensUsed += roundResponse.usage?.outputTokens ?? 0
            if let budget, outputTokensUsed > budget.maximumOutputTokens {
                await streamedRound.stopStartedSteps()
                await handOverStartedWhileStreaming.stopAndWait(reason: nil, stopHandOver: stopHandOverStartedWhileStreaming)
                throw ElfAgentLoopError.budgetExceeded
            }
            onModelRoundEnded(roundResponse.toolCalls.map(\.toolName))

            // A search the model ran itself is using the web: its results
            // may be opened with fetch_page, what it writes next carries the
            // web warning, and the user's folders stay off.
            if roundResponse.providerWebSearchCount > 0, let toolContext {
                toolContext.usedResources.insert(.web)
                toolContext.influencedBy.insert(.web)
                toolContext.fetchPageURLPolicy.recordSearchResults(roundResponse.providerWebSearchResultURLs)
            }

            let trimmedRoundText = roundResponse.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedRoundText.isEmpty {
                roundReplyTexts.append(trimmedRoundText)
            }
            // Told to answer after a tool kept failing, the model said
            // nothing: the user hears why the turn ends instead of silence,
            // and the history keeps the same words.
            if lastRoundAnswersAfterRepeatedToolFailure, roundNumber == lastRoundNumber, trimmedRoundText.isEmpty {
                onReplyTextDelta((roundReplyTexts.isEmpty ? "" : " ") + repeatedToolFailureFallbackReply)
                roundReplyTexts.append(repeatedToolFailureFallbackReply)
            }
            // Steps on the screen (in a run) are carried out below, not drawn later.
            let computerUseToolCalls = computerUseExecutor == nil
                ? []
                : roundResponse.toolCalls.filter(ComputerUseToolCallTranslator.isComputerUseCall)
            // Steps asked for in the last round would run unseen (no round
            // after it shows the model what they did), so they don't run.
            let isFinalRound = roundNumber == lastRoundNumber
            let computerUseToolCallIdentifiers = Set(computerUseToolCalls.map(\.toolCallIdentifier))
            // This round's pointing was written against what the Elf had seen
            // before the round: with no screenshot yet, it was made blind; with
            // marks switched off after a hand-over, it isn't drawn at all.
            let reasonThisRoundsGuidanceIsNotShown = reasonGuidanceIsNotShown()
            guidanceToolCalls += roundResponse.toolCalls.filter { toolCall in
                guidanceToolNames.contains(toolCall.toolName)
                    && !computerUseToolCallIdentifiers.contains(toolCall.toolCallIdentifier)
                    && Self.reasonGuidanceCallIsNotShown(toolCall, reasonThisRoundsGuidanceIsNotShown: reasonThisRoundsGuidanceIsNotShown) == nil
            }
            // The server paused a long turn (its own searches): sending the
            // turn back as it is lets it carry on.
            if roundResponse.stopReason == .pausedByServer, roundResponse.toolCalls.isEmpty, roundNumber < lastRoundNumber {
                appendAssistantContent(roundResponse.assistantContent, to: &messages)
                continue
            }
            guard !roundResponse.toolCalls.isEmpty else {
                // A worker that only talked hasn't finished: remind it how to
                // (finish, ask, or keep working) a couple of times.
                if let textOnlyRoundNudge, textOnlyRoundNudgesUsed < maximumTextOnlyRoundNudges, roundNumber < lastRoundNumber {
                    textOnlyRoundNudgesUsed += 1
                    // A round that said nothing isn't sent back (an empty
                    // reply is refused): the reminder then follows the
                    // message before it, which Claude reads as one turn.
                    appendAssistantContent(roundResponse.assistantContent, to: &messages)
                    messages.append(LanguageModelMessage(role: .user, content: [.text(textOnlyRoundNudge)] + usersWordsBlocks(takeUsersWordsForNextRound())))
                    continue
                }
                break
            }

            var toolResultBlocks: [LanguageModelContentBlock] = []
            var needsAnotherRound = trimmedRoundText.isEmpty
            var aToolEndedTheRun = false
            var skippedFinalHandoverWasSaid = false
            var roundChangedTheScreen = false
            var roundToolResults: [ElfToolFailureStreak.ToolResult] = []
            onRoundToolsStarting(computerUseToolCalls.count, isFinalRound)
            for toolCall in roundResponse.toolCalls where !computerUseToolCallIdentifiers.contains(toolCall.toolCallIdentifier) {
                if guidanceToolNames.contains(toolCall.toolName) {
                    let reasonThisCallIsNotShown = Self.reasonGuidanceCallIsNotShown(
                        toolCall,
                        reasonThisRoundsGuidanceIsNotShown: reasonThisRoundsGuidanceIsNotShown
                    )
                    // Pointing made blind isn't drawn; the Elf gets a round
                    // to look and point again. With marks switched off there
                    // is nothing to look for, so no extra round.
                    if reasonThisCallIsNotShown == Self.guidanceNotShownBeforeLookingText {
                        needsAnotherRound = true
                    }
                    toolResultBlocks.append(.toolResult(
                        toolCallIdentifier: toolCall.toolCallIdentifier,
                        toolName: toolCall.toolName,
                        resultText: reasonThisCallIsNotShown ?? GuidanceToolDefinitions.shownResultText(for: toolCall)
                    ))
                    continue
                }
                if Task.isCancelled {
                    await streamedRound.stopStartedSteps()
                    throw CancellationError()
                }
                // Counted before it runs, so a tool that fails or throws still
                // keeps the turn from starting over on another model, which
                // would call it again.
                toolContext?.turnEffectLedger.recordToolCallStarting(
                    toolName: toolCall.toolName,
                    argumentsJSON: toolCall.argumentsJSON
                )
                let toolOutcome: ElfToolOutcome
                let calledTool = toolRegistry.tool(named: toolCall.toolName)
                if isFinalRound, calledTool != nil,
                   toolCall.toolName == HandToScreenAgentTool.toolName || toolCall.toolName == KitTool.toolName
                    || toolCall.toolName == SaveCommandTool.toolName || toolCall.toolName == SaveScreenStepsTool.toolName {
                    // Like screen steps in the last round: no round after it
                    // would read the report, so the screen agent doesn't start.
                    toolOutcome = .failure(handoverSkippedOnFinalRoundReason)
                    if !skippedFinalHandoverWasSaid {
                        skippedFinalHandoverWasSaid = true
                        onReplyTextDelta((roundReplyTexts.isEmpty ? "" : " ") + skippedFinalStepsNote)
                        roundReplyTexts.append(skippedFinalStepsNote)
                    }
                } else if isFinalRound, calledTool != nil, toolCall.toolName == LookAtScreenTool.toolName {
                    // Nobody would see the screenshot, so it isn't taken (and
                    // isn't saved as something the Elf saw).
                    toolOutcome = .failure(lookSkippedOnFinalRoundReason)
                } else if handOverStartedWhileStreaming.isRunning,
                          handOverStartedWhileStreaming.toolCallIdentifier == toolCall.toolCallIdentifier {
                    // Started while the reply streamed: its outcome, once.
                    // Stopping the turn while waiting stops it too.
                    toolOutcome = try await withTaskCancellationHandler {
                        try await handOverStartedWhileStreaming.outcome()
                    } onCancel: {
                        handOverStartedWhileStreaming.cancelFromAnyThread()
                    }
                } else if let calledTool, let toolContext {
                    do {
                        toolOutcome = try await calledTool.run(argumentsJSON: toolCall.argumentsJSON, context: toolContext)
                    } catch {
                        await streamedRound.stopStartedSteps()
                        throw error
                    }
                } else {
                    toolOutcome = .failure("there's no tool called \(toolCall.toolName).")
                }
                toolOutcomes.append(toolOutcome)
                onToolFinished(toolCall.toolName, toolOutcome)
                roundToolResults.append(ElfToolFailureStreak.ToolResult(
                    toolName: toolCall.toolName,
                    failed: toolOutcome.isFailure,
                    failureText: toolOutcome.resultText
                ))
                aToolEndedTheRun = aToolEndedTheRun || toolOutcome.endsTheRun
                roundChangedTheScreen = roundChangedTheScreen || toolOutcome.invalidatesEarlierGuidance
                if toolOutcome.isFailure || calledTool?.resultFeedsBackToModel == true {
                    needsAnotherRound = true
                }
                if let resultImage = toolOutcome.image {
                    // The one result form that carries an image; without a
                    // toolset name every provider sends it as a plain
                    // function result followed by the image.
                    toolResultBlocks.append(.computerToolResult(LanguageModelComputerToolResult(
                        toolCallIdentifier: toolCall.toolCallIdentifier,
                        toolName: toolCall.toolName,
                        resultText: toolOutcome.resultText,
                        image: resultImage,
                        isError: toolOutcome.isFailure,
                        toolsetName: nil
                    )))
                } else {
                    toolResultBlocks.append(.toolResult(
                        toolCallIdentifier: toolCall.toolCallIdentifier,
                        toolName: toolCall.toolName,
                        resultText: toolOutcome.resultText
                    ))
                }
            }
            // The same tool failing round after round: stop instead of using
            // every round. Not on the last round (it ends anyway, and its
            // skipped hand-overs are failures the model didn't cause) or when
            // a tool ended the run.
            if !aToolEndedTheRun, !isFinalRound,
               let toolKeptFailingReason = toolFailureStreak.recordRound(roundToolResults) {
                if endsRunOnRepeatedToolFailure {
                    await streamedRound.stopStartedSteps()
                    throw ElfAgentLoopError.sameToolKeptFailing(reason: toolKeptFailingReason)
                }
                // A foreground turn answers instead of failing: this round's
                // results go back as usual, and the next round is the last,
                // told why the way the round cap's is (added to that round's
                // newest message only, so nothing sent before changes).
                lastRoundNumber = roundNumber + 1
                instructionForLastRound = repeatedToolFailureInstruction
                lastRoundAnswersAfterRepeatedToolFailure = true
            }
            // The screen changed: every pointer and mark so far was made
            // against an old screenshot. Earlier rounds were already told
            // "shown" and stay as sent (the conversation only grows); this
            // round's answers aren't sent yet, so they say it wasn't shown —
            // also for calls written after the hand-over in the same reply,
            // which the model wrote before it saw the new screen.
            if roundChangedTheScreen {
                guidanceWasInvalidated = true
                guidanceToolCalls.removeAll()
                toolResultBlocks = toolResultBlocks.map { toolResultBlock in
                    guard case let .toolResult(toolCallIdentifier, toolName, _) = toolResultBlock,
                          guidanceToolNames.contains(toolName) else { return toolResultBlock }
                    return .toolResult(
                        toolCallIdentifier: toolCallIdentifier,
                        toolName: toolName,
                        resultText: guidanceNotShownAfterScreenChangedText
                    )
                }
            }
            // A tool ended the run (the screen agent's report_back): steps
            // that started while the reply arrived finish and count against
            // the budget, but nobody would see a look at the screen after
            // them, so none is taken; the round's other screen calls never
            // run. No request follows, so they need no results.
            // The caller hears what didn't run or failed, so a report
            // written as if it all worked can be corrected.
            if aToolEndedTheRun {
                if let computerUseExecutor, streamedRound.hasBegun {
                    await withTaskCancellationHandler {
                        await streamedRound.waitUntilStartedStepsAreDone()
                    } onCancel: {
                        streamedRound.cancelFromAnyThread()
                    }
                    let endingRoundResult = await computerUseExecutor.finishRound(looksAtTheScreen: false)
                    try Task.checkCancellation()
                    screenStepFailedInEndingRound = endingRoundResult.resultBlocks.contains { resultBlock in
                        if case let .computerToolResult(stepResult) = resultBlock { return stepResult.isError }
                        return false
                    }
                }
                screenCallsNotCarriedOut = computerUseToolCalls.filter { toolCall in
                    !streamedRound.startedCallIdentifiers.contains(toolCall.toolCallIdentifier)
                }.count
                break
            }
            // The round's steps on the screen, in order, each answered (with
            // a fresh screenshot after acting).
            // Say so rather than let "i clicked it" stand.
            if computerUseExecutor != nil, !computerUseToolCalls.isEmpty, isFinalRound {
                onReplyTextDelta((roundReplyTexts.isEmpty ? "" : " ") + skippedFinalStepsNote)
                roundReplyTexts.append(skippedFinalStepsNote)
            }
            var roundHeldAStepForCheck = false
            if let computerUseExecutor, !computerUseToolCalls.isEmpty, !isFinalRound {
                if Task.isCancelled {
                    await streamedRound.stopStartedSteps()
                    throw CancellationError()
                }
                let wasAlreadyOver = computerUseExecutor.hasEnded
                let computerUseStepResult: ComputerUseStepResult
                if streamedRound.hasBegun {
                    // Some steps already ran as the reply arrived: let them
                    // finish, run any not announced, then end the round.
                    // Stopping the turn (Esc, a task's Stop) while waiting
                    // stops these steps too.
                    await withTaskCancellationHandler {
                        await streamedRound.waitUntilStartedStepsAreDone()
                    } onCancel: {
                        streamedRound.cancelFromAnyThread()
                    }
                    for toolCall in computerUseToolCalls where !streamedRound.startedCallIdentifiers.contains(toolCall.toolCallIdentifier) {
                        await computerUseExecutor.runCallInCurrentRound(toolCall)
                    }
                    computerUseStepResult = await computerUseExecutor.finishRound(looksAtTheScreen: true)
                } else {
                    computerUseStepResult = await computerUseExecutor.runStep(computerUseToolCalls)
                }
                toolResultBlocks += computerUseStepResult.resultBlocks
                roundHeldAStepForCheck = computerUseStepResult.heldAStepForCheck
                try Task.checkCancellation()
                switch computerUseStepResult.ending {
                case let .stopNow(spokenReason):
                    // The user stopped it, said no, or it's their step: no
                    // more rounds. Their step's reason is said and kept.
                    if let spokenReason {
                        onReplyTextDelta((roundReplyTexts.isEmpty ? "" : " ") + spokenReason)
                        roundReplyTexts.append(spokenReason)
                    }
                    aToolEndedTheRun = true
                case .summarize:
                    isComputerUseSummaryRound = true
                    needsAnotherRound = true
                case nil:
                    // Calls after the run ended aren't carried out, and the
                    // model doesn't get another round.
                    if wasAlreadyOver {
                        aToolEndedTheRun = true
                    } else {
                        needsAnotherRound = true
                    }
                }
            }
            // Calls in the last round still run (a file the model says it
            // saved is saved); there's just no round after it. A tool that
            // ends the run (finishing a task, asking the user) ends it here.
            guard needsAnotherRound, roundNumber < lastRoundNumber, !aToolEndedTheRun else {
                // Kept with the result (never sent from here): a run paused
                // on the screen resumes after these.
                endingRoundMessages = []
                messagesTheEndingRoundSent = roundMessages
                appendAssistantContent(roundResponse.assistantContent, to: &endingRoundMessages)
                if !toolResultBlocks.isEmpty {
                    endingRoundMessages.append(LanguageModelMessage(role: .user, content: toolResultBlocks))
                }
                break
            }
            appendAssistantContent(roundResponse.assistantContent, to: &messages)
            // The user's words to the screen agent go after the results, in
            // the same new message (results must come first in it).
            let usersWords = usersWordsBlocks(takeUsersWordsForNextRound())
            // Effort for a held step's check (Claude's per-message effort,
            // left out by providers and models that don't take it): an
            // effort message applies after a user turn with new input, which
            // tool results alone aren't, so the turn gets a short note. Only
            // ever appended, never edited or moved.
            let effortBeforeThisTurn = messages.last(where: { $0.effortChange != nil })?.effortChange ?? initialRequest.reasoningEffort
            if roundHeldAStepForCheck, effortBeforeThisTurn != .high {
                messages.append(LanguageModelMessage(role: .user, content: toolResultBlocks + [.text(Self.heldStepCheckNote)] + usersWords))
                messages.append(.effortChange(.high))
                effortToRestoreAfterCheckRound = effortToRestoreAfterCheckRound ?? effortBeforeThisTurn
            } else if !roundHeldAStepForCheck, let effortToRestore = effortToRestoreAfterCheckRound {
                messages.append(LanguageModelMessage(role: .user, content: toolResultBlocks + [.text(Self.afterHeldStepCheckNote)] + usersWords))
                messages.append(.effortChange(effortToRestore))
                effortToRestoreAfterCheckRound = nil
            } else {
                messages.append(LanguageModelMessage(role: .user, content: toolResultBlocks + usersWords))
            }
        }

        return ElfAgentLoopResult(
            replyText: roundReplyTexts.joined(separator: " "),
            guidanceToolCalls: guidanceToolCalls,
            toolOutcomes: toolOutcomes,
            roundsUsed: roundsUsed,
            outputTokensUsed: outputTokensUsed,
            screenCallsNotCarriedOut: screenCallsNotCarriedOut,
            screenStepFailedInEndingRound: screenStepFailedInEndingRound,
            guidanceWasInvalidated: guidanceWasInvalidated,
            conversation: (messagesTheEndingRoundSent ?? messages) + endingRoundMessages,
            dropsThinkingThatNoLongerMatchesItsHistory: dropsThinkingThatNoLongerMatchesItsHistory
        )
    }
}

/// A hand_to_screen_agent call started while the Elf's reply streamed: its
/// task, stopped when the call no longer counts, its outcome used once.
@MainActor
final class HandOverStartedWhileStreaming {
    private(set) var toolCallIdentifier: String?
    private(set) var wasStopped = false
    private var outcomeWasTaken = false
    /// Tool calls completed so far in the reply (only the first may start).
    var completedCallCount = 0
    nonisolated private let taskBox = CancellableHandOverTaskBox()

    /// Started and neither stopped nor used yet.
    var isRunning: Bool { toolCallIdentifier != nil && !wasStopped && !outcomeWasTaken }

    func start(_ toolCall: LanguageModelToolCall, tool: any ElfTool, context: ElfToolContext) {
        guard toolCallIdentifier == nil else { return }
        toolCallIdentifier = toolCall.toolCallIdentifier
        let argumentsJSON = toolCall.argumentsJSON
        taskBox.set(Task { @MainActor in
            do {
                return .success(try await tool.run(argumentsJSON: argumentsJSON, context: context))
            } catch {
                return .failure(error)
            }
        })
    }

    /// Stops it without waiting (from the stream's handler); the reason
    /// goes on its record.
    func stop(reason: String?, stopHandOver: (String) -> Void) {
        guard isRunning else { return }
        wasStopped = true
        if let reason { stopHandOver(reason) }
        taskBox.cancel()
    }

    /// Stops it and waits until its task has finished (nothing acts after).
    func stopAndWait(reason: String?, stopHandOver: (String) -> Void) async {
        stop(reason: reason, stopHandOver: stopHandOver)
        guard wasStopped else { return }
        _ = await taskBox.task?.value
    }

    /// Waits for a stopped hand-over's task to finish; returns at once when
    /// none was stopped.
    func waitUntilStoppedHandOverHasEnded() async {
        guard wasStopped else { return }
        _ = await taskBox.task?.value
    }

    nonisolated func cancelFromAnyThread() {
        taskBox.cancel()
    }

    func outcome() async throws -> ElfToolOutcome {
        outcomeWasTaken = true
        guard let task = taskBox.task else { throw CancellationError() }
        return try await task.value.get()
    }
}

final class CancellableHandOverTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedTask: Task<Result<ElfToolOutcome, Error>, Never>?
    private var wasCancelled = false

    var task: Task<Result<ElfToolOutcome, Error>, Never>? {
        lock.lock(); defer { lock.unlock() }
        return storedTask
    }

    func set(_ task: Task<Result<ElfToolOutcome, Error>, Never>) {
        lock.lock()
        storedTask = task
        let shouldCancel = wasCancelled
        lock.unlock()
        if shouldCancel { task.cancel() }
    }

    func cancel() {
        lock.lock()
        wasCancelled = true
        let taskToCancel = storedTask
        lock.unlock()
        taskToCancel?.cancel()
    }
}

/// Screen steps of one round started while the model's reply is still
/// arriving: each runs after the one before it (the round's order and its
/// stop-at-the-first-failure rule hold), and all of them can be stopped —
/// from any thread, since a task's cancellation handler isn't on the main
/// actor.
@MainActor
final class StreamedComputerUseRound {
    private(set) var hasBegun = false
    private(set) var startedCallIdentifiers: [String] = []
    /// Steps of this round that started while its reply arrived.
    var startedStepCount: Int { startedCallIdentifiers.count }
    private var isClosedToNewSteps = false
    nonisolated private let stepTaskList = CancellableStepTaskList()

    func start(_ toolCall: LanguageModelToolCall, on computerUseExecutor: ComputerUseStepExecutor) {
        guard !stepTaskList.isCancelled, !isClosedToNewSteps else { return }
        if !hasBegun {
            computerUseExecutor.beginRound()
            hasBegun = true
        }
        startedCallIdentifiers.append(toolCall.toolCallIdentifier)
        let stepBeforeThisOne = stepTaskList.lastTask
        stepTaskList.append(Task { @MainActor in
            await stepBeforeThisOne?.value
            await computerUseExecutor.runCallInCurrentRound(toolCall)
        })
    }

    /// Steps already started go on; no later call starts.
    func closeToNewSteps() {
        isClosedToNewSteps = true
    }

    nonisolated func cancelFromAnyThread() {
        stepTaskList.cancelAll()
    }

    /// Stops the started steps before their next event and waits for them.
    func stopStartedSteps() async {
        stepTaskList.cancelAll()
        await waitUntilStartedStepsAreDone()
    }

    func waitUntilStartedStepsAreDone() async {
        await stepTaskList.lastTask?.value
    }
}

/// The step tasks, behind a lock so they can be cancelled from any thread.
final class CancellableStepTaskList: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [Task<Void, Never>] = []
    private var wasCancelled = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return wasCancelled
    }

    var lastTask: Task<Void, Never>? {
        lock.lock(); defer { lock.unlock() }
        return tasks.last
    }

    /// A task added after cancelling is cancelled straight away.
    func append(_ task: Task<Void, Never>) {
        lock.lock()
        tasks.append(task)
        let shouldCancel = wasCancelled
        lock.unlock()
        if shouldCancel { task.cancel() }
    }

    func cancelAll() {
        lock.lock()
        wasCancelled = true
        let tasksToCancel = tasks
        lock.unlock()
        for task in tasksToCancel { task.cancel() }
    }
}

/// What the usage-recording wrapper said a cut-off round used, kept until
/// the round's error is caught. The stream closure runs on the main actor.
@MainActor
private final class CutOffRoundUsageBox {
    var usage: LanguageModelUsage?
    var pricing: LanguageModelRequestPricing?
}
