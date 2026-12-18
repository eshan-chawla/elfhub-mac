//
//  ElfAgentLoopRetryTests.swift
//  elfhubTests
//
//  A screen round whose reply broke off mid-stream (the service busy, the
//  connection dropped) is sent again unchanged, at most twice, but only
//  while none of its steps had started; a bad request, a refusal or a stop
//  never is, and a chat turn never is.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfAgentLoopRetryTests {

    private static let overloadedMidStream = LanguageModelProviderError.streamFailed("overloaded_error: Overloaded")

    private func makeToolContext() throws -> (toolContext: ElfToolContext, home: ElfHome) {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "turn on dark mode",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        return (toolContext, home)
    }

    private func clickCall(_ identifier: String, x: Int) -> LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: identifier, toolName: "left_click", argumentsJSON: "{\"coordinate\":[\(x),200]}", toolsetName: "computer")
    }

    private func reportBack(_ status: String, _ update: String) -> LanguageModelResponse {
        ScriptedLanguageModelProvider.toolCalls([
            ScriptedLanguageModelProvider.toolCall("report_back", ["status": status, "update": update, "findings": ""]),
        ])
    }

    private func requestBytes(_ request: LanguageModelRequest) throws -> Data {
        try LanguageModelWireFormatSupport.requestBodyData(
            for: ClaudeAPI.buildRequestBody(model: "claude-sonnet-5-5", request: request, isDirectToAnthropic: true)
        )
    }

    private func makeSession(screen: FakeComputerUseScreen) -> ComputerUseSession {
        ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
    }

    private func runScreenLoop(
        provider: ScriptedLanguageModelProvider,
        session: ComputerUseSession?,
        toolContext: ElfToolContext
    ) async throws -> ElfAgentLoopResult {
        try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "you act on the screen", userText: "turn on dark mode"),
            languageModelProvider: provider,
            toolRegistry: ElfToolRegistry(tools: []),
            toolContext: toolContext,
            guidanceToolNames: [],
            maximumRounds: 4,
            computerUseExecutor: session,
            midStreamRetryDelaysInSeconds: [0, 0],
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
    }

    // MARK: - Which failures are transient

    @Test func onlyABusyServiceOrABrokenConnectionIsTransient() {
        #expect(LanguageModelRetryPolicy.isTransientStreamFailure(Self.overloadedMidStream))
        #expect(LanguageModelRetryPolicy.isTransientStreamFailure(LanguageModelProviderError.streamFailed("api_error: Internal server error")))
        #expect(LanguageModelRetryPolicy.isTransientStreamFailure(LanguageModelProviderError.streamFailed("timeout_error: took too long")))
        #expect(LanguageModelRetryPolicy.isTransientStreamFailure(URLError(.networkConnectionLost)))
        #expect(LanguageModelRetryPolicy.isTransientStreamFailure(URLError(.timedOut)))
        // A spend cap keeps failing; a bad request, a refusal or a stop never fixes itself.
        #expect(!LanguageModelRetryPolicy.isTransientStreamFailure(LanguageModelProviderError.streamFailed("rate_limit_error: spend cap")))
        #expect(!LanguageModelRetryPolicy.isTransientStreamFailure(LanguageModelProviderError.streamFailed("invalid_request_error: bad")))
        #expect(!LanguageModelRetryPolicy.isTransientStreamFailure(LanguageModelProviderError.httpError(statusCode: 400, body: "bad")))
        #expect(!LanguageModelRetryPolicy.isTransientStreamFailure(LanguageModelProviderError.httpError(statusCode: 529, body: "overloaded")))
        #expect(!LanguageModelRetryPolicy.isTransientStreamFailure(ClaudeAPIError.refused))
        #expect(!LanguageModelRetryPolicy.isTransientStreamFailure(CancellationError()))
        #expect(!LanguageModelRetryPolicy.isTransientStreamFailure(URLError(.cancelled)))
    }

    // MARK: - The screen agent

    @Test func aScreenRoundThatFailsMidStreamIsRetriedWhenNoStepStarted() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([clickCall("c1", x: 100)]),
            reportBack("done", "dark mode is on"),
        ])
        provider.errorToThrowOnRequestNumber = (requestNumber: 1, error: Self.overloadedMidStream)
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "turn on dark mode",
            prepareScreenAgent: { _ in
                .success(ScreenWorkForTurn.ScreenAgentSetup(
                    languageModelProvider: provider,
                    screen: FakeComputerUseScreen(),
                    firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
                ))
            }
        )
        screenWork.midStreamRetryDelaysInSeconds = [0, 0]
        _ = try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: #"{"task":"turn on dark mode"}"#, context: toolContext)

        let subtasks = try #require(screenWork.savedRun?.subtasks)
        #expect(subtasks.count == 1)
        #expect(subtasks.first?.ending == .reported)
        #expect(subtasks.first?.status == "done")
        // The failed request, its unchanged copy, the report's round, then
        // the check before "done" answered with the same report.
        #expect(provider.receivedRequests.count == 4)
        #expect(try requestBytes(provider.receivedRequests[0]) == requestBytes(provider.receivedRequests[1]))
    }

    /// The loop says when it asks a round again, so its broken reply's
    /// words can be set aside (the run trace keeps the round's words once).
    @Test func askingARoundAgainIsAnnounced() async throws {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply("done.")])
        provider.errorToThrowOnRequestNumber = (requestNumber: 1, error: Self.overloadedMidStream)
        let session = ComputerUseSession(
            screen: FakeComputerUseScreen(),
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
        var roundsAskedAgain = 0
        _ = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "system", userText: "turn on dark mode"),
            languageModelProvider: provider,
            toolRegistry: ElfToolRegistry(tools: []),
            toolContext: nil,
            guidanceToolNames: [],
            maximumRounds: 3,
            computerUseExecutor: session,
            midStreamRetryDelaysInSeconds: [0],
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in },
            onRoundAskedAgain: { roundsAskedAgain += 1 }
        )
        #expect(roundsAskedAgain == 1)
    }

    @Test func aRoundWhoseStepAlreadyStartedIsNotRetried() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [reportBack("done", "never asked")])
        // The click is announced (and starts) before the stream breaks.
        provider.streamEventsBeforeError = [.toolCallCompleted(clickCall("c1", x: 100))]
        provider.errorToThrowOnRequestNumber = (requestNumber: 1, error: Self.overloadedMidStream)
        let screen = FakeComputerUseScreen()
        await #expect(throws: LanguageModelProviderError.self) {
            _ = try await runScreenLoop(provider: provider, session: makeSession(screen: screen), toolContext: toolContext)
        }
        #expect(provider.receivedRequests.count == 1)
    }

    @Test func aBadRequestIsNeverRetried() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [reportBack("done", "never asked")])
        provider.errorToThrowOnRequestNumber = (requestNumber: 1, error: LanguageModelProviderError.httpError(statusCode: 400, body: "bad"))
        await #expect(throws: LanguageModelProviderError.self) {
            _ = try await runScreenLoop(provider: provider, session: makeSession(screen: FakeComputerUseScreen()), toolContext: toolContext)
        }
        #expect(provider.receivedRequests.count == 1)
    }

    @Test func retriesStopAfterTwo() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [reportBack("done", "never asked")])
        provider.errorToThrowOnRequestNumbers = [1, 2, 3, 4]
        provider.errorToThrowOnEveryListedRequest = Self.overloadedMidStream
        await #expect(throws: LanguageModelProviderError.self) {
            _ = try await runScreenLoop(provider: provider, session: makeSession(screen: FakeComputerUseScreen()), toolContext: toolContext)
        }
        // The first try and two retries.
        #expect(provider.receivedRequests.count == 3)
    }

    @Test func aChatRoundIsNeverRetriedHere() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply("hi")])
        provider.errorToThrowOnRequestNumber = (requestNumber: 1, error: Self.overloadedMidStream)
        await #expect(throws: LanguageModelProviderError.self) {
            _ = try await runScreenLoop(provider: provider, session: nil, toolContext: toolContext)
        }
        #expect(provider.receivedRequests.count == 1)
    }
}
