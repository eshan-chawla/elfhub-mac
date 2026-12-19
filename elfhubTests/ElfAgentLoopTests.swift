//
//  ElfAgentLoopTests.swift
//  elfhubTests
//
//  The loop that lets a model use its tools within one turn: results fed
//  back, stopping when it has answered, a round cap that forces an answer,
//  guidance from every round kept, cancellation between tools, a turn
//  restarted on the fallback model that doesn't repeat its writes, and
//  tools that may change something counted before they run.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfAgentLoopTests {

    private func makeToolContext(
        userUtterance: String = "note that I prefer metric",
        turnEffectLedger: ElfTurnEffectLedger? = nil,
        home existingHome: ElfHome? = nil
    ) throws -> (toolContext: ElfToolContext, home: ElfHome) {
        let home = existingHome ?? ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: userUtterance,
            turnEffectLedger: turnEffectLedger ?? ElfTurnEffectLedger()
        )
        return (toolContext, home)
    }

    private func describe(_ message: LanguageModelMessage) -> String {
        let roleName = message.role == .user ? "user" : "assistant"
        let blockDescriptions = message.content.map { block -> String in
            switch block {
            case let .text(text): return "text:\(text)"
            case .image: return "image"
            case let .toolCall(toolCall): return "call:\(toolCall.toolCallIdentifier):\(toolCall.toolName):\(toolCall.argumentsJSON)"
            case let .toolResult(toolCallIdentifier, toolName, resultText): return "toolResult:\(toolCallIdentifier):\(toolName):\(resultText)"
            case let .computerToolResult(result): return "result:\(result.toolCallIdentifier):\(result.image != nil):\(result.resultText)"
            case let .anthropicRawBlock(rawBlock): return "anthropicRaw:\(rawBlock)"
            case let .openAIResponsesRawItem(rawItem): return "responsesRaw:\(rawItem)"
            }
        }
        return roleName + "|" + blockDescriptions.joined(separator: "|")
    }

    private func screenshotCount(in messages: [LanguageModelMessage]) -> Int {
        messages.flatMap(\.content).filter { block in
            switch block {
            case .image: return true
            case let .computerToolResult(result): return result.image != nil
            default: return false
            }
        }.count
    }

    @Test func aRunsConversationOnlyEverGrows() async throws {
        let screen = FakeComputerUseScreen()
        let session = ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .forSubtask(maximumSteps: 25)
        )
        let stepCount = 20
        var scriptedResponses: [LanguageModelResponse] = (1...stepCount).map { stepNumber in
            ScriptedLanguageModelProvider.toolCalls([LanguageModelToolCall(
                toolCallIdentifier: "step-\(stepNumber)",
                toolName: "left_click",
                argumentsJSON: #"{"coordinate":[\#(100 + stepNumber * 10),200]}"#,
                toolsetName: "computer"
            )])
        }
        scriptedResponses.append(ScriptedLanguageModelProvider.reply("all done."))
        let languageModelProvider = ScriptedLanguageModelProvider(scriptedResponses: scriptedResponses)
        let screenshotImage = LanguageModelImage(data: FakeComputerUseScreen.jpegData(withBoxAt: nil), label: "screen")

        let loopResult = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "system", userText: "do a long job", images: [screenshotImage]),
            languageModelProvider: languageModelProvider,
            toolRegistry: ElfToolRegistry(tools: []),
            toolContext: nil,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: stepCount + 5,
            computerUseExecutor: session,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )

        #expect(loopResult.replyText.contains("all done."))
        #expect(screen.performedActions.count == stepCount)
        let requests = languageModelProvider.receivedRequests
        #expect(requests.count == stepCount + 1)
        for (earlierRequest, laterRequest) in zip(requests, requests.dropFirst()) {
            // Every message of the earlier request is still there, unchanged,
            // at the same place: Claude 5 models reject edited history.
            #expect(laterRequest.messages.count > earlierRequest.messages.count)
            for (messageIndex, earlierMessage) in earlierRequest.messages.enumerated() {
                #expect(describe(laterRequest.messages[messageIndex]) == describe(earlierMessage))
            }
        }
        // The first screenshot and one per step are all still in the last request.
        #expect(screenshotCount(in: requests.last!.messages) == stepCount + 1)
    }

    @Test func aSubtaskThatRanOutOfStepsAndRepliedInWordsStillOnlyGrows() async throws {
        let (toolContext, home) = try makeToolContext(userUtterance: "turn on dark mode")
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let limits = ComputerUseRunLimits.forSubtask(maximumSteps: 2)
        let session = ComputerUseSession(
            screen: FakeComputerUseScreen(),
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: limits
        )
        let clickResponses = (1...2).map { stepNumber in
            ScriptedLanguageModelProvider.toolCalls([LanguageModelToolCall(
                toolCallIdentifier: "step-\(stepNumber)",
                toolName: "left_click",
                argumentsJSON: #"{"coordinate":[\#(100 + stepNumber * 40),200]}"#,
                toolsetName: "computer"
            )])
        }
        let languageModelProvider = ScriptedLanguageModelProvider(scriptedResponses: clickResponses + [
            // The guard ended the run; the model talks instead of reporting,
            // so it's reminded, and then it reports.
            ScriptedLanguageModelProvider.reply("i think it's on."),
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("end_run", [:])]),
        ])
        let screenshotImage = LanguageModelImage(data: FakeComputerUseScreen.jpegData(withBoxAt: nil), label: "screen")

        _ = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "system", userText: "turn on dark mode", images: [screenshotImage]),
            languageModelProvider: languageModelProvider,
            toolRegistry: ElfToolRegistry(tools: [RunEndingTestTool()]),
            toolContext: toolContext,
            guidanceToolNames: [],
            maximumRounds: limits.maximumModelRounds + 2,
            textOnlyRoundNudge: "call end_run.",
            computerUseExecutor: session,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )

        let requests = languageModelProvider.receivedRequests
        #expect(requests.count == 4)
        for (earlierRequest, laterRequest) in zip(requests, requests.dropFirst()) {
            #expect(laterRequest.messages.count > earlierRequest.messages.count)
            for (messageIndex, earlierMessage) in earlierRequest.messages.enumerated() {
                #expect(describe(laterRequest.messages[messageIndex]) == describe(earlierMessage))
            }
        }
        // The summing-up round is told to stop by the last step's own result.
        let summaryRoundLastMessage = try #require(requests[2].messages.last)
        #expect(describe(summaryRoundLastMessage).contains(ComputerUseSession.runEndedInstruction))
    }

    @Test func aHandOverInTheLastRoundDoesNotStartTheScreenAgent() async throws {
        let (toolContext, home) = try makeToolContext(userUtterance: "open Mail")
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "open Mail",
            prepareScreenAgent: { _ in .failure(ScreenWorkUnavailable(reasonForElf: "the screen agent was asked to start.")) }
        )
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("list_files", [:])]),
            ScriptedLanguageModelProvider.toolCalls(
                [ScriptedLanguageModelProvider.toolCall(HandToScreenAgentTool.toolName, ["task": "open Mail"])],
                text: "handing that over."
            ),
        ])
        let loopResult = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "you're an elf", userText: "open Mail"),
            languageModelProvider: provider,
            toolRegistry: ElfToolRegistry(tools: ElfFileTools.allTools + [HandToScreenAgentTool(screenWork: screenWork)]),
            toolContext: toolContext,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: 2,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
        #expect(provider.receivedRequests.count == 2)
        let handoverOutcome = try #require(loopResult.toolOutcomes.last)
        #expect(handoverOutcome.isFailure)
        #expect(handoverOutcome.resultText == "no room left to read a report this turn; tell the user what's left.")
        #expect(screenWork.handoverCount == 0)
        #expect(loopResult.replyText == "handing that over. " + ElfAgentLoop.skippedFinalStepsNote)
    }

    private func runLoop(
        provider: ScriptedLanguageModelProvider,
        toolContext: ElfToolContext,
        maximumRounds: Int = 3,
        endsRunOnRepeatedToolFailure: Bool = true,
        textOnlyRoundNudge: String? = nil,
        onReplyTextDelta: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        onModelRoundEnded: @escaping @MainActor (_ calledToolNames: [String]) -> Void = { _ in }
    ) async throws -> ElfAgentLoopResult {
        let initialRequest = LanguageModelRequest(
            systemPrompt: "you're an elf",
            userText: "note that I prefer metric",
            tools: GuidanceToolDefinitions.toolDefinitions()
                + ElfToolRegistry.standard().toolDefinitions(for: .mainForeground, configuration: toolContext.elf.configuration)
        )
        return try await ElfAgentLoop.run(
            initialRequest: initialRequest,
            languageModelProvider: provider,
            toolRegistry: ElfToolRegistry.standard(),
            toolContext: toolContext,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: maximumRounds,
            textOnlyRoundNudge: textOnlyRoundNudge,
            endsRunOnRepeatedToolFailure: endsRunOnRepeatedToolFailure,
            onReplyTextDelta: onReplyTextDelta,
            onModelRoundEnded: onModelRoundEnded
        )
    }

    @Test func laterRoundsDropStaleThinkingOnceTheAPIFindsTheHistoryChanged() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        // Another model's blocks dropped (a switch) isn't a changed history.
        var roundAfterAModelSwitch = ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("list_files", [:])])
        roundAfterAModelSwitch.droppedThinkingBlocks = [
            LanguageModelDroppedThinkingBlock(messagePath: "messages.1.content.0", reason: "model_binding_mismatch"),
        ]
        var roundWithAChangedHistory = ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("list_files", [:])])
        roundWithAChangedHistory.droppedThinkingBlocks = [
            LanguageModelDroppedThinkingBlock(messagePath: "messages.1.content.0", reason: "prefix_binding_mismatch"),
        ]
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            roundAfterAModelSwitch,
            roundWithAChangedHistory,
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("list_files", [:])]),
            ScriptedLanguageModelProvider.reply("metric it is."),
        ])
        _ = try await runLoop(provider: provider, toolContext: toolContext, maximumRounds: 5)
        #expect(provider.receivedRequests.map(\.dropsThinkingThatNoLongerMatchesItsHistory) == [false, false, true, true])
    }

    @Test func aRoundCutOffAfterReportingUsageIsCountedOnceWithItsPrice() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let ledgerFolder = FileManager.default.temporaryDirectory.appendingPathComponent("elfhub-loop-usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: ledgerFolder) }
        let usageLedger = LanguageModelUsageLedger(storageDirectoryURL: ledgerFolder, priceList: .bundled)
        let claudeConfiguration = ProviderConfiguration(kind: .anthropic, displayName: "claude-opus-5-5", baseURL: "https://api.anthropic.com",
                                                        model: "claude-opus-5-5", supportsVision: true, presetIdentifier: "anthropic")
        var firstRound = ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("list_files", [:])])
        firstRound.usage = LanguageModelUsage(inputTokens: 1_000, outputTokens: 50)
        let scriptedProvider = ScriptedLanguageModelProvider(scriptedResponses: [firstRound])
        scriptedProvider.reportsUsageWhileStreaming = true
        // The second round reports its usage so far, then is stopped.
        let cutOffUsage = LanguageModelUsage(inputTokens: 1_200, outputTokens: 30, cacheReadInputTokens: 900)
        scriptedProvider.streamEventsBeforeError = [.usageReported(cutOffUsage, providerWebSearchCount: 0)]
        scriptedProvider.errorToThrowOnRequestNumber = (requestNumber: 2, error: CancellationError())
        let recordingProvider = UsageRecordingLanguageModelProvider(wrapping: scriptedProvider, configuration: claudeConfiguration, usageLedger: usageLedger)

        var reportedRounds: [(usage: LanguageModelUsage?, pricing: LanguageModelRequestPricing?)] = []
        await #expect(throws: CancellationError.self) {
            _ = try await ElfAgentLoop.run(
                initialRequest: LanguageModelRequest(
                    systemPrompt: "you're an elf",
                    userText: "list my files",
                    tools: ElfToolRegistry.standard().toolDefinitions(for: .mainForeground, configuration: toolContext.elf.configuration)
                ),
                languageModelProvider: recordingProvider,
                toolRegistry: ElfToolRegistry.standard(),
                toolContext: toolContext,
                guidanceToolNames: [],
                maximumRounds: 3,
                onReplyTextDelta: { _ in },
                onModelRoundEnded: { _ in },
                onModelRoundUsage: { roundUsage, roundPricing, _ in
                    reportedRounds.append((roundUsage, roundPricing))
                }
            )
        }
        #expect(reportedRounds.map(\.usage) == [firstRound.usage, cutOffUsage])
        #expect(reportedRounds.allSatisfy { ($0.pricing?.costInDollars ?? 0) > 0 })
        // The ledger kept each round once, as the loop did.
        let ledgerTotals = LanguageModelUsageSummary.summarizing(usageLedger.entries, userPricesByModelKey: [:]).totals
        #expect(ledgerTotals.requests == 2)
        #expect(ledgerTotals.inputTokens == 2_200)
    }

    @Test func stopsWhenTheModelAnswersWithoutTools() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply("metric it is.")])
        let loopResult = try await runLoop(provider: provider, toolContext: toolContext)
        #expect(loopResult.replyText == "metric it is.")
        #expect(loopResult.roundsUsed == 1)
        #expect(provider.receivedRequests.count == 1)
    }

    @Test func toolResultsAreFedBack() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let readCall = ScriptedLanguageModelProvider.toolCall("read_file", ["path": "user.md"])
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([readCall], text: "let me check."),
            ScriptedLanguageModelProvider.reply("you haven't told me yet."),
        ])
        let loopResult = try await runLoop(provider: provider, toolContext: toolContext)
        #expect(loopResult.roundsUsed == 2)
        let followUpMessages = try #require(provider.receivedRequests.last?.messages)
        let toolResultTexts = followUpMessages.last?.content.compactMap { contentBlock -> String? in
            if case let .toolResult(toolCallIdentifier, _, resultText) = contentBlock, toolCallIdentifier == readCall.toolCallIdentifier {
                return resultText
            }
            return nil
        }
        #expect(toolResultTexts?.first?.contains("# user") == true)
        #expect(loopResult.replyText == "let me check. you haven't told me yet.")
    }

    @Test func aWriteWithASpokenReplyEndsTheTurn() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls(
                [ScriptedLanguageModelProvider.toolCall("write_file", ["path": "files/units.md", "content": "# units\n\n- metric"])],
                text: "noted, metric from now on."
            ),
        ])
        let loopResult = try await runLoop(provider: provider, toolContext: toolContext)
        #expect(loopResult.roundsUsed == 1)
        #expect(loopResult.toolOutcomes.flatMap(\.fileChanges).map(\.path) == ["files/units.md"])
    }

    @Test func roundCapForcesAnAnswer() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let listCall = { ScriptedLanguageModelProvider.toolCall("list_files", [:]) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([listCall()]),
            ScriptedLanguageModelProvider.toolCalls([listCall()]),
            ScriptedLanguageModelProvider.toolCalls([listCall()], text: "here's what I have."),
            ScriptedLanguageModelProvider.reply("never asked"),
        ])
        let loopResult = try await runLoop(provider: provider, toolContext: toolContext, maximumRounds: 3)
        #expect(loopResult.roundsUsed == 3)
        #expect(provider.receivedRequests.count == 3)
        // Told in the newest message, so the system prompt — and the prompt
        // cache behind it — stays the same every round.
        let lastRoundMessageText = provider.receivedRequests.last?.messages.last?.content.compactMap { block -> String? in
            if case let .text(text) = block { return text }
            return nil
        }.joined() ?? ""
        #expect(lastRoundMessageText.contains(ElfAgentLoop.answerNowInstruction))
        let everyRoundHasTheSameSystemPrompt = Set(provider.receivedRequests.map(\.systemPrompt)).count == 1
        #expect(everyRoundHasTheSameSystemPrompt)
        #expect(loopResult.replyText == "here's what I have.")
    }

    @Test func theLastRoundUsesTheGivenInstruction() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let listCall = { ScriptedLanguageModelProvider.toolCall("list_files", [:]) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([listCall()]),
            ScriptedLanguageModelProvider.toolCalls([listCall()], text: "here's what I have."),
        ])
        let lastRoundInstruction = "report what you have now."
        _ = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "system", userText: "what's in my folder?"),
            languageModelProvider: provider,
            toolRegistry: ElfToolRegistry.standard(),
            toolContext: toolContext,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: 2,
            lastRoundInstruction: lastRoundInstruction,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
        let lastRoundMessageTexts = provider.receivedRequests.last?.messages.last?.content.compactMap { block -> String? in
            if case let .text(text) = block { return text }
            return nil
        } ?? []
        #expect(lastRoundMessageTexts.contains(lastRoundInstruction))
        #expect(!lastRoundMessageTexts.contains(ElfAgentLoop.answerNowInstruction))
        // Added to a copy for that round only: the first round's request
        // didn't carry it, and the conversation kept nothing edited.
        let firstRoundCarriedIt = provider.receivedRequests[0].messages.contains { message in
            message.content.contains { block in
                if case let .text(text) = block { return text == lastRoundInstruction }
                return false
            }
        }
        #expect(!firstRoundCarriedIt)
    }

    @Test func guidanceFromEveryRoundIsMergedAndAToolsOnlyReplyIsAskedOnceMore() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let pointCall = ScriptedLanguageModelProvider.toolCall(GuidanceToolDefinitions.pointToolName, ["x": 10, "y": 20, "label": "save"])
        let annotateCall = ScriptedLanguageModelProvider.toolCall(GuidanceToolDefinitions.annotateToolName, ["shape": "circle", "x": 5, "y": 5])
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([pointCall, ScriptedLanguageModelProvider.toolCall("list_files", [:])]),
            ScriptedLanguageModelProvider.toolCalls([annotateCall], text: "that's the save button."),
        ])
        let loopResult = try await runLoop(provider: provider, toolContext: toolContext)
        #expect(loopResult.guidanceToolCalls.map(\.toolName) == [GuidanceToolDefinitions.pointToolName, GuidanceToolDefinitions.annotateToolName])
        #expect(loopResult.replyText == "that's the save button.")
    }

    @Test func cancellationStopsBeforeTheNextTool() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([
                ScriptedLanguageModelProvider.toolCall("write_file", ["path": "files/a.md", "content": "a"]),
            ], text: "saving."),
        ])
        let loopTask = Task { @MainActor in
            try await runLoop(provider: provider, toolContext: toolContext)
        }
        provider.beforeEachResponse = { loopTask.cancel() }
        await #expect(throws: CancellationError.self) { try await loopTask.value }
        #expect(!FileManager.default.fileExists(atPath: home.filesDirectory.appendingPathComponent("a.md").path))
    }

    @Test func aRestartedTurnDoesNotRepeatItsEffects() async throws {
        let turnEffectLedger = ElfTurnEffectLedger()
        let (firstToolContext, home) = try makeToolContext(turnEffectLedger: turnEffectLedger)
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let writeResponse = {
            ScriptedLanguageModelProvider.toolCalls(
                [ScriptedLanguageModelProvider.toolCall("write_file", ["path": "files/trip.md", "content": "lisbon"])],
                text: "saved your trip."
            )
        }
        _ = try await runLoop(provider: ScriptedLanguageModelProvider(scriptedResponses: [writeResponse()]), toolContext: firstToolContext)
        let (restartedToolContext, _) = try makeToolContext(turnEffectLedger: turnEffectLedger, home: home)
        let restartedResult = try await runLoop(provider: ScriptedLanguageModelProvider(scriptedResponses: [writeResponse()]), toolContext: restartedToolContext)
        #expect(ElfChangeLog(home: home).entries().count == 1)
        #expect(restartedResult.toolOutcomes.flatMap(\.fileChanges).isEmpty)
        // The change the first try made is still the turn's, for chat's Undo.
        #expect(turnEffectLedger.recordedFileChanges.map(\.path) == ["files/trip.md"])
    }

    @Test func aRoundThatOnlyReadLeavesARateLimitedTurnFreeToStartOverButAWriteDoesNot() async throws {
        let nextSelection = selectForTest(
            primary: fallbackTestGemini, entries: [fallbackEntry(fallbackTestClaude)], excluding: [fallbackTestGemini.id]
        )
        for (toolCall, changesSomething) in [
            (ScriptedLanguageModelProvider.toolCall("read_file", ["path": "files/trip.md"]), false),
            (ScriptedLanguageModelProvider.toolCall("write_file", ["path": "files/trip.md", "content": "lisbon"]), true),
        ] {
            let turnEffectLedger = ElfTurnEffectLedger()
            let (toolContext, home) = try makeToolContext(turnEffectLedger: turnEffectLedger)
            defer { try? FileManager.default.removeItem(at: home.directory) }
            // The round's tool runs, then the round that would read its result meets a rate limit.
            let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.toolCalls([toolCall])])
            provider.errorToThrowOnRequestNumber = (2, httpError(429))
            await #expect(throws: LanguageModelProviderError.self) {
                _ = try await runLoop(provider: provider, toolContext: toolContext)
            }
            #expect(turnEffectLedger.didRunAToolThatChangesSomething == changesSomething, "\(toolCall.toolName)")
            let turnRestart = CompanionTurnPipeline.restartAfterFailure(
                httpError(429),
                somethingStreamedInAttempt: true,
                didActOnScreen: turnEffectLedger.didActOnScreen,
                didRunKitCommand: turnEffectLedger.didRunKitCommand,
                didRunAToolThatChangesSomething: turnEffectLedger.didRunAToolThatChangesSomething,
                nextSelection: nextSelection
            )
            #expect((turnRestart == nil) == changesSomething, "\(toolCall.toolName)")
        }
    }

    @Test func aToolCountsAsChangingFromTheMomentItStartsSoOneThatThrowsStillCounts() async throws {
        let turnEffectLedger = ElfTurnEffectLedger()
        let (toolContext, home) = try makeToolContext(turnEffectLedger: turnEffectLedger)
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall(ThrowingTestTool.toolName, [:])]),
        ])
        await #expect(throws: URLError.self) {
            _ = try await ElfAgentLoop.run(
                initialRequest: LanguageModelRequest(systemPrompt: "s", userText: "send it"),
                languageModelProvider: provider,
                toolRegistry: ElfToolRegistry(tools: [ThrowingTestTool()]),
                toolContext: toolContext,
                guidanceToolNames: [],
                maximumRounds: 3,
                onReplyTextDelta: { _ in },
                onModelRoundEnded: { _ in }
            )
        }
        #expect(turnEffectLedger.didRunAToolThatChangesSomething)
    }

    @Test func eachFileChangeIsReportedAsItHappens() async throws {
        var reportedPaths: [String] = []
        let turnEffectLedger = ElfTurnEffectLedger(onFileChanged: { fileChange in reportedPaths.append(fileChange.path) })
        let (toolContext, home) = try makeToolContext(turnEffectLedger: turnEffectLedger)
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([
                ScriptedLanguageModelProvider.toolCall("write_file", ["path": "files/a.md", "content": "a"]),
                ScriptedLanguageModelProvider.toolCall("list_files", [:]),
            ], text: "saved."),
        ])
        let loopTask = Task { @MainActor in try await runLoop(provider: provider, toolContext: toolContext) }
        // Esc while the second round is streaming: the first round's file
        // change was reported already.
        provider.beforeEachResponse = { if provider.receivedRequests.count == 2 { loopTask.cancel() } }
        await #expect(throws: CancellationError.self) { try await loopTask.value }
        #expect(reportedPaths == ["files/a.md"])
    }

    @Test func aWriteRepeatedAfterADeleteInTheSameTurnIsWrittenAgain() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([
                ScriptedLanguageModelProvider.toolCall("write_file", ["path": "files/a.md", "content": "a"]),
                ScriptedLanguageModelProvider.toolCall("delete_file", ["path": "files/a.md"]),
                ScriptedLanguageModelProvider.toolCall("write_file", ["path": "files/a.md", "content": "a"]),
            ], text: "done."),
        ])
        _ = try await runLoop(provider: provider, toolContext: toolContext)
        #expect(FileManager.default.fileExists(atPath: home.filesDirectory.appendingPathComponent("a.md").path))
    }

    @Test func eachModelRoundIsMarkedSoHeldBackSpeechIsFlushed() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        var calledToolNamesOfEachEndedRound: [[String]] = []
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("list_files", [:])], text: "let me look"),
            ScriptedLanguageModelProvider.reply("nothing there yet."),
        ])
        _ = try await runLoop(provider: provider, toolContext: toolContext, onModelRoundEnded: { calledToolNames in
            calledToolNamesOfEachEndedRound.append(calledToolNames)
        })
        // Each round is marked with the tools it called, so speech can tell
        // a round that handed screen work over.
        #expect(calledToolNamesOfEachEndedRound == [["list_files"], []])

        var sentenceSegmenter = SpokenSentenceSegmenter()
        #expect(sentenceSegmenter.append("let me look").isEmpty)
        #expect(sentenceSegmenter.endOfModelRound().map(\.text) == ["let me look"])
        _ = sentenceSegmenter.append("nothing there yet.")
        #expect(sentenceSegmenter.finish().map(\.text) == ["nothing there yet."])
    }

    @Test func historyGetsAFootnoteOfWhatTheTurnChanged() throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let fileChange = try toolContext.changeLog.recordWrite(path: "files/trip.md", newText: "x", origin: .hub, influencedBy: [])
        let historyText = CompanionTurnPipeline.assistantTextForHistory(
            spokenText: "saved it.",
            notepad: nil,
            fileChanges: [fileChange]
        )
        #expect(historyText == "saved it.\n\n(you saved files/trip.md)")
        #expect(CompanionTurnPipeline.assistantTextForHistory(spokenText: "hi.", notepad: nil, fileChanges: []) == "hi.")
    }

    @Test func anOutputTokenBudgetStopsTheRun() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        var expensiveResponse = ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("list_files", [:])])
        expensiveResponse.usage = LanguageModelUsage(outputTokens: 900)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [expensiveResponse, expensiveResponse, expensiveResponse])
        await #expect(throws: ElfAgentLoopError.budgetExceeded) {
            _ = try await ElfAgentLoop.run(
                initialRequest: LanguageModelRequest(systemPrompt: "s", userText: "work"),
                languageModelProvider: provider,
                toolRegistry: ElfToolRegistry.standard(),
                toolContext: toolContext,
                guidanceToolNames: [],
                maximumRounds: 25,
                budget: ElfAgentLoopBudget(maximumOutputTokens: 1_500, deadline: Date(timeIntervalSinceNow: 60)),
                onReplyTextDelta: { _ in },
                onModelRoundEnded: { _ in }
            )
        }
        #expect(provider.receivedRequests.count == 2)
    }

    @Test func aTimeBudgetStopsTheRunBeforeTheNextRound() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply("x")])
        await #expect(throws: ElfAgentLoopError.budgetExceeded) {
            _ = try await ElfAgentLoop.run(
                initialRequest: LanguageModelRequest(systemPrompt: "s", userText: "work"),
                languageModelProvider: provider,
                toolRegistry: ElfToolRegistry.standard(),
                toolContext: toolContext,
                guidanceToolNames: [],
                maximumRounds: 25,
                budget: ElfAgentLoopBudget(maximumOutputTokens: 1_000, deadline: Date(timeIntervalSinceNow: -1)),
                onReplyTextDelta: { _ in },
                onModelRoundEnded: { _ in }
            )
        }
        #expect(provider.receivedRequests.isEmpty)
    }

    // MARK: - The same tool failing round after round

    private func failedResult(_ toolName: String, _ failureText: String = "nope") -> ElfToolFailureStreak.ToolResult {
        ElfToolFailureStreak.ToolResult(toolName: toolName, failed: true, failureText: failureText)
    }

    private func succeededResult(_ toolName: String) -> ElfToolFailureStreak.ToolResult {
        ElfToolFailureStreak.ToolResult(toolName: toolName, failed: false, failureText: "")
    }

    @Test func thirdFailureInARowOfOneToolStops() {
        var streak = ElfToolFailureStreak()
        #expect(streak.recordRound([failedResult("read_file", "first")]) == nil)
        #expect(streak.recordRound([failedResult("read_file", "second")]) == nil)
        let stopReason = streak.recordRound([failedResult("read_file", "third")])
        #expect(stopReason == "read_file failed \(ElfToolFailureStreak.maximumConsecutiveFailures) times in a row: third")
    }

    @Test func successResetsTheStreak() {
        var streak = ElfToolFailureStreak()
        #expect(streak.recordRound([failedResult("read_file")]) == nil)
        #expect(streak.recordRound([failedResult("read_file")]) == nil)
        #expect(streak.recordRound([succeededResult("read_file")]) == nil)
        #expect(streak.recordRound([failedResult("read_file")]) == nil)
        #expect(streak.recordRound([failedResult("read_file")]) == nil)
    }

    @Test func failuresOfDifferentToolsDontAddUp() {
        var streak = ElfToolFailureStreak()
        #expect(streak.recordRound([failedResult("read_file")]) == nil)
        #expect(streak.recordRound([failedResult("write_file")]) == nil)
        #expect(streak.recordRound([failedResult("list_files")]) == nil)
        #expect(streak.recordRound([failedResult("read_file")]) == nil)
    }

    @Test func severalFailuresInOneRoundCountOnce() {
        var streak = ElfToolFailureStreak()
        let threeFailedReadsInOneRound = [failedResult("read_file"), failedResult("read_file"), failedResult("read_file")]
        #expect(streak.recordRound(threeFailedReadsInOneRound) == nil)
        #expect(streak.recordRound([succeededResult("read_file")]) == nil)
    }

    @Test func oneSuccessAmongFailuresInARoundResetsThatTool() {
        var streak = ElfToolFailureStreak()
        #expect(streak.recordRound([failedResult("read_file")]) == nil)
        #expect(streak.recordRound([failedResult("read_file")]) == nil)
        #expect(streak.recordRound([failedResult("read_file"), succeededResult("read_file")]) == nil)
        #expect(streak.recordRound([failedResult("read_file")]) == nil)
    }

    @Test func aToolNotCalledInARoundKeepsItsCount() {
        var streak = ElfToolFailureStreak()
        #expect(streak.recordRound([failedResult("read_file")]) == nil)
        #expect(streak.recordRound([failedResult("list_files")]) == nil)
        #expect(streak.recordRound([failedResult("read_file")]) == nil)
        #expect(streak.recordRound([failedResult("read_file")]) != nil)
    }

    @Test func aToolFailingInThreeRoundsInARowStopsTheRunLongBeforeTheRoundCap() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let badReadCall = { ScriptedLanguageModelProvider.toolCall("read_file", ["path": "no-such-file.md"]) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: (0..<10).map { _ in
            ScriptedLanguageModelProvider.toolCalls([badReadCall()])
        })
        var thrownError: ElfAgentLoopError?
        do {
            _ = try await runLoop(provider: provider, toolContext: toolContext, maximumRounds: 25)
        } catch let loopError as ElfAgentLoopError {
            thrownError = loopError
        }
        guard case let .sameToolKeptFailing(reason)? = thrownError else {
            Issue.record("expected sameToolKeptFailing, got \(String(describing: thrownError))")
            return
        }
        #expect(reason.hasPrefix("read_file failed \(ElfToolFailureStreak.maximumConsecutiveFailures) times in a row: "))
        #expect(thrownError?.errorDescription == reason)
        #expect(provider.receivedRequests.count == ElfToolFailureStreak.maximumConsecutiveFailures)
    }

    private func missingFileRead() -> LanguageModelToolCall {
        ScriptedLanguageModelProvider.toolCall("read_file", ["path": "files/no-such-file.md"])
    }

    private func textBlocks(of message: LanguageModelMessage) -> [String] {
        message.content.compactMap { block -> String? in
            if case let .text(text) = block { return text }
            return nil
        }
    }

    @Test func aForegroundTurnWhoseToolFailedThreeRoundsInARowAnswersInsteadOfFailing() async throws {
        let turnEffectLedger = ElfTurnEffectLedger()
        let (toolContext, home) = try makeToolContext(turnEffectLedger: turnEffectLedger)
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let thirdRoundRead = missingFileRead()
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            // The first round also saves a file, which the turn keeps.
            ScriptedLanguageModelProvider.toolCalls([
                ScriptedLanguageModelProvider.toolCall("write_file", ["path": "files/units.md", "content": "# units\n\n- metric"]),
                missingFileRead(),
            ]),
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()]),
            ScriptedLanguageModelProvider.toolCalls([thirdRoundRead]),
            ScriptedLanguageModelProvider.reply("i couldn't find that file, but metric is saved."),
            ScriptedLanguageModelProvider.reply("never asked"),
        ])

        let loopResult = try await runLoop(provider: provider, toolContext: toolContext, maximumRounds: 25, endsRunOnRepeatedToolFailure: false)

        #expect(loopResult.replyText == "i couldn't find that file, but metric is saved.")
        let requests = provider.receivedRequests
        #expect(requests.count == ElfToolFailureStreak.maximumConsecutiveFailures + 1)
        // The fourth request answers the third round's failed read as usual,
        // and its last instruction is the note.
        let fourthRequestLastMessage = try #require(requests.last?.messages.last)
        #expect(fourthRequestLastMessage.role == .user)
        let thirdRoundReadWasAnswered = fourthRequestLastMessage.content.contains { block in
            if case let .toolResult(toolCallIdentifier, toolName, _) = block {
                return toolCallIdentifier == thirdRoundRead.toolCallIdentifier && toolName == "read_file"
            }
            return false
        }
        #expect(thirdRoundReadWasAnswered)
        guard case let .text(lastInstruction)? = fourthRequestLastMessage.content.last else {
            Issue.record("expected the note as the fourth request's last block, got \(describe(fourthRequestLastMessage))")
            return
        }
        #expect(lastInstruction == "this tool failed three times; answer the user now with what you have")
        #expect(lastInstruction == ElfAgentLoop.repeatedToolFailureInstruction)
        #expect(!textBlocks(of: fourthRequestLastMessage).contains(ElfAgentLoop.answerNowInstruction))
        // Nothing sent before is changed: every message of each request is
        // still there, as it was, in the next one (Claude 5 models reject
        // edited history), and only the fourth request carries the note.
        for (earlierRequest, laterRequest) in zip(requests, requests.dropFirst()) {
            #expect(laterRequest.messages.count > earlierRequest.messages.count)
            for (messageIndex, earlierMessage) in earlierRequest.messages.enumerated() {
                #expect(describe(laterRequest.messages[messageIndex]) == describe(earlierMessage))
            }
        }
        let anEarlierRequestCarriedTheNote = requests.dropLast().contains { request in
            request.messages.contains { message in textBlocks(of: message).contains(ElfAgentLoop.repeatedToolFailureInstruction) }
        }
        #expect(!anEarlierRequestCarriedTheNote)
        #expect(Set(requests.map(\.systemPrompt)).count == 1)
        // The turn's file change stands, for its history footnote and Undo.
        #expect(loopResult.toolOutcomes.flatMap(\.fileChanges).map(\.path) == ["files/units.md"])
        #expect(turnEffectLedger.recordedFileChanges.map(\.path) == ["files/units.md"])
        #expect(ElfChangeLog(home: home).entries().count == 1)
    }

    @Test func theAnswerRoundAfterAToolFailedThreeRoundsInARowIsTheRunsLast() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()]),
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()]),
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()]),
            // Told to answer, it tries once more anyway: the run still ends here.
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()], text: "i couldn't find it."),
            ScriptedLanguageModelProvider.reply("never asked"),
        ])

        let loopResult = try await runLoop(provider: provider, toolContext: toolContext, maximumRounds: 25, endsRunOnRepeatedToolFailure: false)

        #expect(loopResult.replyText == "i couldn't find it.")
        #expect(loopResult.roundsUsed == ElfToolFailureStreak.maximumConsecutiveFailures + 1)
        #expect(provider.receivedRequests.count == ElfToolFailureStreak.maximumConsecutiveFailures + 1)
    }

    @Test func theAnswerRoundAfterAToolKeptFailingCanBeTheRoundCap() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()]),
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()]),
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()]),
            ScriptedLanguageModelProvider.reply("i couldn't find it."),
            ScriptedLanguageModelProvider.reply("never asked"),
        ])

        // The streak trips on round 3; round 4, the answer round, is also the cap.
        let loopResult = try await runLoop(provider: provider, toolContext: toolContext, maximumRounds: 4, endsRunOnRepeatedToolFailure: false)

        #expect(loopResult.replyText == "i couldn't find it.")
        #expect(loopResult.roundsUsed == 4)
        #expect(provider.receivedRequests.count == 4)
        let lastRequestLastMessage = try #require(provider.receivedRequests.last?.messages.last)
        guard case let .text(lastInstruction)? = lastRequestLastMessage.content.last else {
            Issue.record("expected the note as the last request's last block, got \(describe(lastRequestLastMessage))")
            return
        }
        #expect(lastInstruction == ElfAgentLoop.repeatedToolFailureInstruction)
        #expect(!textBlocks(of: lastRequestLastMessage).contains(ElfAgentLoop.answerNowInstruction))
    }

    @Test func anAnswerRoundAfterAToolKeptFailingThatSaysNothingSaysTheToolKeptFailing() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()]),
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()]),
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()]),
            // Told to answer, it only tries the tool again, without a word.
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()]),
            ScriptedLanguageModelProvider.reply("never asked"),
        ])
        var streamedReplyText = ""

        let loopResult = try await runLoop(
            provider: provider,
            toolContext: toolContext,
            maximumRounds: 25,
            endsRunOnRepeatedToolFailure: false,
            onReplyTextDelta: { replyTextDelta in streamedReplyText += replyTextDelta }
        )

        // What the user sees and hears, and what the history keeps.
        #expect(loopResult.replyText == "A tool kept failing, so I couldn't finish that.")
        #expect(loopResult.replyText == ElfAgentLoop.repeatedToolFailureFallbackReply)
        #expect(streamedReplyText == ElfAgentLoop.repeatedToolFailureFallbackReply)
        #expect(loopResult.roundsUsed == ElfToolFailureStreak.maximumConsecutiveFailures + 1)
    }

    @Test func aSilentAnswerRoundAfterEarlierWordsAddsTheToolFailureSentenceAfterThem() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()], text: "let me look."),
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()]),
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()]),
            ScriptedLanguageModelProvider.toolCalls([missingFileRead()]),
            ScriptedLanguageModelProvider.reply("never asked"),
        ])
        var streamedReplyText = ""

        let loopResult = try await runLoop(
            provider: provider,
            toolContext: toolContext,
            maximumRounds: 25,
            endsRunOnRepeatedToolFailure: false,
            onReplyTextDelta: { replyTextDelta in streamedReplyText += replyTextDelta }
        )

        #expect(loopResult.replyText == "let me look. A tool kept failing, so I couldn't finish that.")
        #expect(streamedReplyText == loopResult.replyText)
    }

    @Test func aRunThatReachesItsRoundCapWithoutAWordGetsNoToolFailureSentence() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let listCall = { ScriptedLanguageModelProvider.toolCall("list_files", [:]) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([listCall()]),
            ScriptedLanguageModelProvider.toolCalls([listCall()]),
        ])

        let loopResult = try await runLoop(provider: provider, toolContext: toolContext, maximumRounds: 2, endsRunOnRepeatedToolFailure: false)

        #expect(loopResult.replyText.isEmpty)
    }

    @Test func aWorkerRoundThatSaidNothingIsNotSentBackBeforeItsReminder() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let keepWorkingReminder = "finish the task, ask the user, or keep working."
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.reply(""),
            ScriptedLanguageModelProvider.reply("still working on it."),
            ScriptedLanguageModelProvider.reply("never asked"),
        ])

        let loopResult = try await runLoop(provider: provider, toolContext: toolContext, maximumRounds: 2, textOnlyRoundNudge: keepWorkingReminder)

        #expect(loopResult.replyText == "still working on it.")
        let requests = provider.receivedRequests
        #expect(requests.count == 2)
        // The empty round left no assistant message: the reminder follows
        // the question (Claude reads two user messages in a row as one turn).
        let secondRequestMessages = try #require(requests.last?.messages)
        #expect(secondRequestMessages.map(\.role) == [.user, .user])
        #expect(secondRequestMessages.last.map(textBlocks(of:))?.first == keepWorkingReminder)
        let anyRequestHasAnEmptyAssistantMessage = requests.contains { request in
            request.messages.contains { message in
                message.role == .assistant && message.content.allSatisfy { block in
                    if case let .text(text) = block { return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    return false
                }
            }
        }
        #expect(!anyRequestHasAnEmptyAssistantMessage)
        assertEachRequestOnlyGrows(requests)
    }

    @Test func aWorkerRoundWithOnlyItsOwnSearchIsSentBackBeforeItsReminder() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let keepWorkingReminder = "finish the task, ask the user, or keep working."
        // Claude searched on its own servers and ended without a word.
        let searchBlocks: [LanguageModelContentBlock] = [
            .anthropicRawBlock(#"{"type":"server_tool_use","id":"srvtoolu_1","name":"web_search","input":{"query":"metric units"}}"#),
            .anthropicRawBlock(#"{"type":"web_search_tool_result","tool_use_id":"srvtoolu_1","content":[]}"#),
            .anthropicRawBlock(#"{"type":"text","text":""}"#),
        ]
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            LanguageModelResponse(text: "", toolCalls: [], assistantContent: searchBlocks, duration: 0, stopReason: .endOfTurn),
            ScriptedLanguageModelProvider.reply("still working on it."),
        ])

        _ = try await runLoop(provider: provider, toolContext: toolContext, maximumRounds: 2, textOnlyRoundNudge: keepWorkingReminder)

        let secondRequestMessages = try #require(provider.receivedRequests.last?.messages)
        try #require(secondRequestMessages.map(\.role) == [.user, .assistant, .user])
        #expect(describe(secondRequestMessages[1]) == describe(LanguageModelMessage(role: .assistant, content: searchBlocks)))
        #expect(textBlocks(of: secondRequestMessages[2]).first == keepWorkingReminder)
    }

    @Test func anEmptyTextBlockBesideAToolCallLeavesEachClaudeRequestAPrefixOfTheNext() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let firstListCall = ScriptedLanguageModelProvider.toolCall("list_files", [:])
        let secondListCall = ScriptedLanguageModelProvider.toolCall("list_files", [:])
        func claudeRoundCallingTool(_ toolCall: LanguageModelToolCall) -> LanguageModelResponse {
            // As Claude streams it: an empty text block, then the call.
            LanguageModelResponse(
                text: "",
                toolCalls: [toolCall],
                assistantContent: [
                    .anthropicRawBlock(#"{"type":"text","text":""}"#),
                    .anthropicRawBlock(#"{"type":"tool_use","id":"\#(toolCall.toolCallIdentifier)","name":"list_files","input":{}}"#),
                ],
                duration: 0,
                stopReason: .toolUse
            )
        }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            claudeRoundCallingTool(firstListCall),
            claudeRoundCallingTool(secondListCall),
            ScriptedLanguageModelProvider.reply("you have no files yet."),
        ])

        _ = try await runLoop(provider: provider, toolContext: toolContext, maximumRounds: 4)

        let requests = provider.receivedRequests
        #expect(requests.count == 3)
        func claudeMessagesJSONData(_ request: LanguageModelRequest) throws -> [Data] {
            let messagesJSON = try #require(ClaudeAPI.buildRequestBody(model: "claude-opus-5-5", request: request)["messages"] as? [[String: Any]])
            return try messagesJSON.map { messageJSON in try JSONSerialization.data(withJSONObject: messageJSON, options: [.sortedKeys]) }
        }
        let secondRequestMessages = try claudeMessagesJSONData(requests[1])
        let thirdRequestMessages = try claudeMessagesJSONData(requests[2])
        // Every message the second request sent is sent again, byte for
        // byte, at the same place (Claude 5 models reject changed history).
        #expect(thirdRequestMessages.count > secondRequestMessages.count)
        #expect(Array(thirdRequestMessages.prefix(secondRequestMessages.count)) == secondRequestMessages)
        // The empty text block never reaches Claude.
        let firstAssistantMessage = try #require(ClaudeAPI.buildRequestBody(model: "claude-opus-5-5", request: requests[1])["messages"] as? [[String: Any]])[1]
        let firstAssistantContent = try #require(firstAssistantMessage["content"] as? [[String: Any]])
        #expect(firstAssistantContent.map { $0["type"] as? String } == ["tool_use"])
    }

    @Test func aServerPausedTurnThatCameBackEmptyIsNotSentBackAsAnEmptyMessage() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            LanguageModelResponse(text: "", toolCalls: [], assistantContent: [], duration: 0, stopReason: .pausedByServer),
            ScriptedLanguageModelProvider.reply("found it."),
        ])

        let loopResult = try await runLoop(provider: provider, toolContext: toolContext)

        #expect(loopResult.replyText == "found it.")
        let requests = provider.receivedRequests
        #expect(requests.count == 2)
        let anyRequestHasAMessageWithoutContent = requests.contains { request in
            request.messages.contains { message in message.content.isEmpty }
        }
        #expect(!anyRequestHasAMessageWithoutContent)
    }

    /// There's no seam to run a whole turn through the pipeline with a
    /// scripted model (it builds its provider from the Keychain's key), so
    /// its call is pinned here: only the foreground turn answers after a
    /// tool kept failing; tasks, schedules and the screen agent still stop.
    @Test func onlyTheForegroundTurnAsksTheLoopToAnswerAfterAToolKeptFailing() throws {
        let sourceFolderURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("elfhub", isDirectory: true)
        let sourceFileNames = try FileManager.default.contentsOfDirectory(atPath: sourceFolderURL.path)
            .filter { $0.hasSuffix(".swift") }
        #expect(sourceFileNames.contains("CompanionTurnPipeline.swift"))
        var sourceFileNamesThatAnswerAfterRepeatedToolFailure: [String] = []
        for sourceFileName in sourceFileNames {
            let sourceText = try String(contentsOf: sourceFolderURL.appendingPathComponent(sourceFileName), encoding: .utf8)
            if sourceText.contains("endsRunOnRepeatedToolFailure: false") {
                sourceFileNamesThatAnswerAfterRepeatedToolFailure.append(sourceFileName)
            }
        }
        #expect(sourceFileNamesThatAnswerAfterRepeatedToolFailure == ["CompanionTurnPipeline.swift"])

        let pipelineSourceText = try String(contentsOf: sourceFolderURL.appendingPathComponent("CompanionTurnPipeline.swift"), encoding: .utf8)
        let agentLoopCallParts = pipelineSourceText.components(separatedBy: "ElfAgentLoop.run(")
        // One call, for the main Elf and a side Elf called by name alike.
        #expect(agentLoopCallParts.count == 2)
        let agentLoopCallArguments = try #require(agentLoopCallParts.last?.components(separatedBy: "onModelRoundEnded:").first)
        #expect(agentLoopCallArguments.contains("endsRunOnRepeatedToolFailure: false"))
    }

    @Test func aToolThatEndsTheRunStopsTheLoop() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let endingTool = RunEndingTestTool()
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("end_run", [:])]),
            ScriptedLanguageModelProvider.reply("never asked"),
        ])
        let loopResult = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "s", userText: "work"),
            languageModelProvider: provider,
            toolRegistry: ElfToolRegistry(tools: [endingTool]),
            toolContext: toolContext,
            guidanceToolNames: [],
            maximumRounds: 25,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
        #expect(loopResult.roundsUsed == 1)
        #expect(provider.receivedRequests.count == 1)
    }

    // MARK: - A fresh screenshot after a hand-over

    private func runLoopWithScreenshotTool(
        provider: ScriptedLanguageModelProvider,
        toolContext: ElfToolContext,
        screenshotTool: ScreenshotReturningTestTool
    ) async throws -> ElfAgentLoopResult {
        try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(
                systemPrompt: "you're an elf",
                userText: "open Settings and show me dark mode",
                tools: GuidanceToolDefinitions.toolDefinitions() + [screenshotTool.definition]
            ),
            languageModelProvider: provider,
            toolRegistry: ElfToolRegistry(tools: ElfFileTools.allTools + [screenshotTool]),
            toolContext: toolContext,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: 5,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
    }

    private func pointCall(_ label: String) -> LanguageModelToolCall {
        ScriptedLanguageModelProvider.toolCall(GuidanceToolDefinitions.pointToolName, ["x": 10, "y": 20, "label": label])
    }

    private func guidanceResultTexts(in message: LanguageModelMessage?) -> [String] {
        message?.content.compactMap { block -> String? in
            if case let .toolResult(_, toolName, resultText) = block, GuidanceToolDefinitions.toolNames.contains(toolName) {
                return resultText
            }
            return nil
        } ?? []
    }

    @Test func anImageOutcomeIsSentAsAComputerToolResultWithoutToolset() async throws {
        let (toolContext, home) = try makeToolContext(userUtterance: "open Settings")
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let screenshotTool = ScreenshotReturningTestTool(invalidatesEarlierGuidance: false)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall(ScreenshotReturningTestTool.toolName, [:])]),
            ScriptedLanguageModelProvider.reply("it's open."),
        ])
        _ = try await runLoopWithScreenshotTool(provider: provider, toolContext: toolContext, screenshotTool: screenshotTool)
        let resultBlocks = try #require(provider.receivedRequests.last?.messages.last?.content)
        guard case let .computerToolResult(handoverResult) = resultBlocks.first else {
            Issue.record("expected a result with an image, got \(resultBlocks)")
            return
        }
        #expect(handoverResult.toolName == ScreenshotReturningTestTool.toolName)
        #expect(handoverResult.toolsetName == nil)
        #expect(!handoverResult.isError)
        #expect(handoverResult.image?.data == ScreenshotReturningTestTool.screenshotJPEGData)
        #expect(handoverResult.resultText == ScreenshotReturningTestTool.resultText)
    }

    @Test func everyToolResultOfARoundIsReportedToOnToolFinished() async throws {
        let (toolContext, home) = try makeToolContext(userUtterance: "open Settings")
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let screenshotTool = ScreenshotReturningTestTool(invalidatesEarlierGuidance: false)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([
                pointCall("not a tool result"),
                ScriptedLanguageModelProvider.toolCall("list_files", [:]),
                ScriptedLanguageModelProvider.toolCall(ScreenshotReturningTestTool.toolName, [:]),
                ScriptedLanguageModelProvider.toolCall("no_such_tool", [:]),
            ]),
            ScriptedLanguageModelProvider.reply("done."),
        ])
        var finishedTools: [(toolName: String, isFailure: Bool)] = []
        _ = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "you're an elf", userText: "go", tools: []),
            languageModelProvider: provider,
            toolRegistry: ElfToolRegistry(tools: ElfFileTools.allTools + [screenshotTool]),
            toolContext: toolContext,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: 5,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in },
            onToolFinished: { toolName, toolOutcome in finishedTools.append((toolName, toolOutcome.isFailure)) }
        )
        #expect(finishedTools.map(\.toolName) == ["list_files", ScreenshotReturningTestTool.toolName, "no_such_tool"])
        #expect(finishedTools.map(\.isFailure) == [false, false, true])
    }

    @Test func anInvalidatingOutcomeClearsEarlierAndSameRoundGuidance() async throws {
        let (toolContext, home) = try makeToolContext(userUtterance: "open Settings")
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let screenshotTool = ScreenshotReturningTestTool(invalidatesEarlierGuidance: true)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([pointCall("before"), ScriptedLanguageModelProvider.toolCall("list_files", [:])]),
            ScriptedLanguageModelProvider.toolCalls([
                pointCall("same round, before the hand-over"),
                ScriptedLanguageModelProvider.toolCall(ScreenshotReturningTestTool.toolName, [:]),
                pointCall("same round, after the hand-over"),
            ]),
            ScriptedLanguageModelProvider.toolCalls([pointCall("on the new screen")], text: "there's dark mode."),
        ])
        let loopResult = try await runLoopWithScreenshotTool(provider: provider, toolContext: toolContext, screenshotTool: screenshotTool)
        #expect(loopResult.guidanceWasInvalidated)
        #expect(loopResult.guidanceToolCalls.map(\.argumentsDictionary).compactMap { $0["label"] as? String } == ["on the new screen"])
        // The round that handed over is told its pointing wasn't shown.
        let invalidatingRoundResults = guidanceResultTexts(in: provider.receivedRequests[2].messages.last)
        #expect(invalidatingRoundResults == [ElfAgentLoop.guidanceNotShownAfterScreenChangedText, ElfAgentLoop.guidanceNotShownAfterScreenChangedText])
        // The round before it was already answered "shown"; that stays as sent.
        #expect(guidanceResultTexts(in: provider.receivedRequests[1].messages.last) == [ElfAgentLoop.guidanceToolResultText])

        // Without invalidation nothing changes.
        let (otherToolContext, otherHome) = try makeToolContext(userUtterance: "open Settings")
        defer { try? FileManager.default.removeItem(at: otherHome.directory) }
        let keepingProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([pointCall("before"), ScriptedLanguageModelProvider.toolCall(ScreenshotReturningTestTool.toolName, [:])]),
            ScriptedLanguageModelProvider.reply("there."),
        ])
        let keepingResult = try await runLoopWithScreenshotTool(
            provider: keepingProvider,
            toolContext: otherToolContext,
            screenshotTool: ScreenshotReturningTestTool(invalidatesEarlierGuidance: false)
        )
        #expect(!keepingResult.guidanceWasInvalidated)
        #expect(keepingResult.guidanceToolCalls.count == 1)
    }

    @Test func theConversationStillOnlyGrowsAfterInvalidation() async throws {
        let (toolContext, home) = try makeToolContext(userUtterance: "open Settings")
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let screenshotTool = ScreenshotReturningTestTool(invalidatesEarlierGuidance: true)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([pointCall("first"), ScriptedLanguageModelProvider.toolCall("list_files", [:])]),
            ScriptedLanguageModelProvider.toolCalls([pointCall("second"), ScriptedLanguageModelProvider.toolCall(ScreenshotReturningTestTool.toolName, [:])]),
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall(ScreenshotReturningTestTool.toolName, [:])]),
            ScriptedLanguageModelProvider.toolCalls([pointCall("third")], text: "done."),
        ])
        _ = try await runLoopWithScreenshotTool(provider: provider, toolContext: toolContext, screenshotTool: screenshotTool)
        let requests = provider.receivedRequests
        #expect(requests.count == 4)
        assertEachRequestOnlyGrows(requests)
    }

    private func assertEachRequestOnlyGrows(_ requests: [LanguageModelRequest]) {
        for (earlierRequest, laterRequest) in zip(requests, requests.dropFirst()) {
            #expect(laterRequest.messages.count > earlierRequest.messages.count)
            for (messageIndex, earlierMessage) in earlierRequest.messages.enumerated() {
                #expect(describe(laterRequest.messages[messageIndex]) == describe(earlierMessage))
            }
        }
    }

    // MARK: - Looking at the screen on request

    private func runLoopWithLookTool(
        provider: ScriptedLanguageModelProvider,
        toolContext: ElfToolContext,
        screenLook: ScreenLookForTurn,
        maximumRounds: Int = 5
    ) async throws -> ElfAgentLoopResult {
        let lookTool = LookAtScreenTool(screenLook: screenLook)
        return try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(
                systemPrompt: "you're an elf",
                userText: "what's this button?",
                tools: GuidanceToolDefinitions.toolDefinitions() + [lookTool.definition]
            ),
            languageModelProvider: provider,
            toolRegistry: ElfToolRegistry(tools: ElfFileTools.allTools + [lookTool]),
            toolContext: toolContext,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: maximumRounds,
            reasonGuidanceIsNotShown: { screenLook.hasShownTheElfTheScreen ? nil : ElfAgentLoop.guidanceNotShownBeforeLookingText },
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
    }

    @Test func pointingBeforeLookingIsNotShown() async throws {
        let (toolContext, home) = try makeToolContext(userUtterance: "what's this button?")
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let heldImageData = Data([0xFF, 0xD8, 0x01])
        let screenLook = ScreenLookForTurn(
            heldCaptures: [FakeComputerUseScreen.capture(imageData: heldImageData)],
            coordinateConvention: .imagePixels,
            captureFreshScreen: { FakeComputerUseScreen.capture(imageData: Data([0xFF, 0xD8, 0x02])) }
        )
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([pointCall("blind")], text: "it's the save button."),
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall(LookAtScreenTool.toolName, [:])]),
            ScriptedLanguageModelProvider.toolCalls([pointCall("seen")], text: "that one."),
        ])
        // Even with an answer written, blind pointing gets another round to look.
        let loopResult = try await runLoopWithLookTool(provider: provider, toolContext: toolContext, screenLook: screenLook)

        // Only the pointing made after looking is drawn.
        #expect(loopResult.guidanceToolCalls.map(\.argumentsDictionary).compactMap { $0["label"] as? String } == ["seen"])
        // Pointing before looking was told so.
        #expect(guidanceResultTexts(in: provider.receivedRequests[1].messages.last) == [ElfAgentLoop.guidanceNotShownBeforeLookingText])
        #expect(ElfAgentLoop.guidanceNotShownBeforeLookingText == "not shown: look at the screen first (look_at_screen)")
        // The look came back as a result with the held screenshot.
        let lookResultBlocks = try #require(provider.receivedRequests[2].messages.last?.content)
        guard case let .computerToolResult(lookResult) = lookResultBlocks.first else {
            Issue.record("expected a result with an image, got \(lookResultBlocks)")
            return
        }
        #expect(lookResult.toolName == LookAtScreenTool.toolName)
        #expect(lookResult.toolsetName == nil)
        #expect(lookResult.image?.data == heldImageData)
        // The first message carried no screenshot, and the conversation only grew.
        #expect(screenshotCount(in: provider.receivedRequests[0].messages) == 0)
        assertEachRequestOnlyGrows(provider.receivedRequests)
    }

    @Test func erasingOrRestylingAMarkByItsNameNeedsNoLook() async throws {
        let (toolContext, home) = try makeToolContext(userUtterance: "remove that arrow and make the box bold")
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let screenLook = ScreenLookForTurn(
            heldCaptures: [FakeComputerUseScreen.capture(imageData: Data([0xFF, 0xD8, 0x01]))],
            coordinateConvention: .imagePixels,
            captureFreshScreen: { FakeComputerUseScreen.capture(imageData: Data([0xFF, 0xD8, 0x02])) }
        )
        let annotateToolName = GuidanceToolDefinitions.annotateToolName
        let eraseCall = ScriptedLanguageModelProvider.toolCall(annotateToolName, ["id": "save-arrow", "erase": true])
        let emphasisCall = ScriptedLanguageModelProvider.toolCall(annotateToolName, ["id": "total", "emphasis": "bold"])
        // Drawing something new is still pointing made blind.
        let newMarkCall = ScriptedLanguageModelProvider.toolCall(
            annotateToolName, ["id": "total", "shape": "circle", "x": 5, "y": 5, "radius": 3]
        )
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([eraseCall, emphasisCall, newMarkCall], text: "done."),
            ScriptedLanguageModelProvider.toolCalls([], text: "done."),
        ])
        let loopResult = try await runLoopWithLookTool(provider: provider, toolContext: toolContext, screenLook: screenLook)

        #expect(loopResult.guidanceToolCalls.map(\.toolCallIdentifier) == [eraseCall.toolCallIdentifier, emphasisCall.toolCallIdentifier])
        #expect(guidanceResultTexts(in: provider.receivedRequests[1].messages.last) == [
            ElfAgentLoop.guidanceToolResultText,
            ElfAgentLoop.guidanceToolResultText,
            ElfAgentLoop.guidanceNotShownBeforeLookingText,
        ])
        #expect(GuidanceToolDefinitions.onlyChangesMarksOnScreen(eraseCall))
        #expect(GuidanceToolDefinitions.onlyChangesMarksOnScreen(emphasisCall))
        #expect(!GuidanceToolDefinitions.onlyChangesMarksOnScreen(newMarkCall))
        #expect(!GuidanceToolDefinitions.onlyChangesMarksOnScreen(
            ScriptedLanguageModelProvider.toolCall(annotateToolName, ["erase": true])
        ))
        #expect(!GuidanceToolDefinitions.onlyChangesMarksOnScreen(pointCall("save")))
    }

    @Test func aLookInTheLastRoundIsNotTaken() async throws {
        let (toolContext, home) = try makeToolContext(userUtterance: "what's this button?")
        defer { try? FileManager.default.removeItem(at: home.directory) }
        var freshCaptureCount = 0
        let screenLook = ScreenLookForTurn(
            heldCaptures: [FakeComputerUseScreen.capture(imageData: Data([0xFF, 0xD8, 0x01]))],
            coordinateConvention: .imagePixels,
            captureFreshScreen: {
                freshCaptureCount += 1
                return FakeComputerUseScreen.capture(imageData: Data([0xFF, 0xD8, 0x02]))
            }
        )
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("list_files", [:])]),
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall(LookAtScreenTool.toolName, [:])], text: "let me look."),
        ])
        let loopResult = try await runLoopWithLookTool(provider: provider, toolContext: toolContext, screenLook: screenLook, maximumRounds: 2)
        #expect(loopResult.roundsUsed == 2)
        // Nobody would see it, so it isn't shown (or saved as seen).
        #expect(!screenLook.hasShownTheElfTheScreen)
        #expect(screenLook.firstCaptureShownToElf == nil)
        #expect(freshCaptureCount == 0)
        #expect(loopResult.toolOutcomes.last?.resultText == ElfAgentLoop.lookSkippedOnFinalRoundReason)
    }

    @Test func aLoopRunInsideARoundDoesNotCountTheRoundsReadsAsSeen() async throws {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        try Data("the user's plan".utf8).write(to: home.filesDirectory.appendingPathComponent("plan.md"))
        let sessionToolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .task(taskIdentifier: UUID()),
            userUtterance: "update my plan",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        // One round: read, a nested loop (two rounds of its own), then the write.
        let outerProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([
                ScriptedLanguageModelProvider.toolCall("read_file", ["path": "files/plan.md"]),
                ScriptedLanguageModelProvider.toolCall("nested_loop", [:]),
                ScriptedLanguageModelProvider.toolCall("write_file", ["path": "files/plan.md", "content": "written unseen"]),
            ]),
            ScriptedLanguageModelProvider.reply("ok."),
        ])
        var writeSucceeded: [Bool] = []
        _ = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "worker", userText: "update my plan"),
            languageModelProvider: outerProvider,
            toolRegistry: ElfToolRegistry(tools: ElfFileTools.allTools + [NestedAgentLoopTool()]),
            toolContext: sessionToolContext,
            guidanceToolNames: [],
            maximumRounds: 3,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in },
            onToolFinished: { toolName, toolOutcome in
                if toolName == "write_file" { writeSucceeded.append(!toolOutcome.isFailure) }
            }
        )
        #expect(writeSucceeded == [false])
        #expect(try String(contentsOf: home.filesDirectory.appendingPathComponent("plan.md"), encoding: .utf8) == "the user's plan")
    }

}

/// Stands in for hand_to_screen_agent: answers with a screenshot, and may
/// say the screen changed.
@MainActor
private struct ScreenshotReturningTestTool: ElfTool {
    static let toolName = "screenshot_returning_tool"
    static let screenshotJPEGData = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x07, 0x07])
    static let resultText = "screen agent report: done. here's the screen now."
    let invalidatesEarlierGuidance: Bool
    let definition = LanguageModelToolDefinition(name: toolName, description: "hands over", inputSchema: ["type": "object"])
    let group = ElfToolGroup.screen
    let resultFeedsBackToModel = true
    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }
    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        ElfToolOutcome(
            resultText: Self.resultText,
            image: LanguageModelImage(data: Self.screenshotJPEGData, label: "screen now"),
            invalidatesEarlierGuidance: invalidatesEarlierGuidance
        )
    }
}

/// A tool whose outcome ends the run (like finish_task or ask_user).
@MainActor
/// A tool that may have changed something before it threw (like a send that
/// lost its connection partway).
private struct ThrowingTestTool: ElfTool {
    static let toolName = "send_and_throw"
    let definition = LanguageModelToolDefinition(name: toolName, description: "sends, then throws", inputSchema: ["type": "object"])
    let group = ElfToolGroup.worker
    let resultFeedsBackToModel = true
    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }
    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        throw URLError(.networkConnectionLost)
    }
}

/// The conversation a run returns (what a paused run resumes after) is
/// what its rounds really sent: the last round's added instruction too.
@MainActor
struct ElfAgentLoopConversationTests {
    @Test func theConversationIsWhatTheLastRoundSent() async throws {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("no_such_tool", [:])]),
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("no_such_tool", [:])]),
        ])
        let loopResult = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "system", userText: "do it"),
            languageModelProvider: provider,
            toolRegistry: ElfToolRegistry(tools: []),
            toolContext: nil,
            guidanceToolNames: [],
            maximumRounds: 2,
            computerUseExecutor: nil,
            lastRoundInstruction: "this is your last round: answer now.",
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
        let lastSentMessages = try #require(provider.receivedRequests.last).messages
        #expect(lastSentMessages.last.map { message in
            message.content.contains { block in
                if case let .text(text) = block { return text.contains("your last round") }
                return false
            }
        } == true)
        let conversationPrefix = Array(loopResult.conversation.prefix(lastSentMessages.count))
        let request = { (messages: [LanguageModelMessage]) in LanguageModelRequest(systemPrompt: "system", messages: messages) }
        #expect(try LanguageModelWireFormatSupport.requestBodyData(for: ClaudeAPI.buildRequestBody(model: "claude-sonnet-5-5", request: request(conversationPrefix), isDirectToAnthropic: true))
            == LanguageModelWireFormatSupport.requestBodyData(for: ClaudeAPI.buildRequestBody(model: "claude-sonnet-5-5", request: request(lastSentMessages), isDirectToAnthropic: true)))
        #expect(loopResult.conversation.count == lastSentMessages.count + 2)
    }
    @Test func theResultSaysWhenThinkingThatNoLongerMatchedWasDropped() async throws {
        var droppingResponse = ScriptedLanguageModelProvider.reply("done.")
        droppingResponse.droppedThinkingBlocks = [LanguageModelDroppedThinkingBlock(messagePath: "messages.1.content.0", reason: LanguageModelDroppedThinkingBlock.changedHistoryReason)]
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [droppingResponse])
        let loopResult = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "system", userText: "do it"),
            languageModelProvider: provider,
            toolRegistry: ElfToolRegistry(tools: []),
            toolContext: nil,
            guidanceToolNames: [],
            maximumRounds: 2,
            computerUseExecutor: nil,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
        #expect(loopResult.dropsThinkingThatNoLongerMatchesItsHistory)
    }
}

private struct RunEndingTestTool: ElfTool {
    let definition = LanguageModelToolDefinition(name: "end_run", description: "ends the run", inputSchema: ["type": "object"])
    let group = ElfToolGroup.worker
    let resultFeedsBackToModel = true
    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }
    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        ElfToolOutcome(resultText: "done", endsTheRun: true)
    }
}

/// Runs a whole agent loop of its own with the context it's handed, as
/// hand_to_screen_agent does with a worker's context.
private struct NestedAgentLoopTool: ElfTool {
    let group = ElfToolGroup.screen
    let resultFeedsBackToModel = true
    let definition = LanguageModelToolDefinition(name: "nested_loop", description: "runs a loop inside this round", inputSchema: ["type": "object"])
    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }
    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let nestedProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("list_files", [:])]),
            ScriptedLanguageModelProvider.reply("done on the screen."),
        ])
        _ = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "screen agent", userText: "do it"),
            languageModelProvider: nestedProvider,
            toolRegistry: ElfToolRegistry.standard(),
            toolContext: context,
            guidanceToolNames: [],
            maximumRounds: 3,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
        return ElfToolOutcome(resultText: "the screen agent finished.")
    }
}
