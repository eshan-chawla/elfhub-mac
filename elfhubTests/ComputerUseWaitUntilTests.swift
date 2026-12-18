//
//  ComputerUseWaitUntilTests.swift
//  elfhubTests
//
//  wait_until: the screen agent waits for a word to appear in (or leave)
//  the window or page in front, checked once a second, instead of sleeping
//  blind. It is a wait: no step, counted in the request's waiting, stopped
//  by Esc, never past the deadline — and the window's text never goes back
//  to the model, only whether it appeared.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ComputerUseWaitUntilTests {

    private func waitUntilCall(_ identifier: String = "w", text: String = "Download complete", until: String = "appears", timeoutSeconds: Int = 30) -> LanguageModelToolCall {
        LanguageModelToolCall(
            toolCallIdentifier: identifier,
            toolName: GuidanceToolDefinitions.waitUntilToolName,
            argumentsJSON: #"{"text":"\#(text)","until":"\#(until)","timeout_seconds":\#(timeoutSeconds)}"#
        )
    }

    private func makeSession(screen: FakeComputerUseScreen, requestBudget: ComputerUseRequestBudget? = nil) -> ComputerUseSession {
        ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            requestBudget: requestBudget,
            limits: .standard
        )
    }

    private func onlyResult(_ stepResult: ComputerUseStepResult) throws -> LanguageModelComputerToolResult {
        let results: [LanguageModelComputerToolResult] = stepResult.resultBlocks.compactMap { resultBlock in
            if case let .computerToolResult(toolResult) = resultBlock { return toolResult }
            return nil
        }
        return try #require(results.first)
    }

    @Test func theToolIsReadFromItsArguments() {
        let command = ComputerUseToolCallTranslator.command(for: waitUntilCall(until: "gone", timeoutSeconds: 45), convention: .imagePixels, sentImageSize: CGSize(width: 1280, height: 800))
        #expect(command == .waitUntil(text: "Download complete", untilGone: true, timeoutSeconds: 45))
        #expect(ComputerUseToolCallTranslator.isComputerUseCall(waitUntilCall()))
        for badCall in [waitUntilCall(text: ""), waitUntilCall(until: "maybe"), waitUntilCall(timeoutSeconds: 0), waitUntilCall(timeoutSeconds: 301)] {
            guard case .refuse = ComputerUseToolCallTranslator.command(for: badCall, convention: .imagePixels, sentImageSize: CGSize(width: 1280, height: 800)) else {
                Issue.record("\(badCall.argumentsJSON) should be refused")
                continue
            }
        }
    }

    @Test func waitUntilEndsAsSoonAsTheTextAppears() async throws {
        let screen = FakeComputerUseScreen()
        // Checked at once, then once a second.
        screen.windowTextsByCheck = ["Downloading… 10%", "Downloading… 40%", "Downloading… 80%", "download COMPLETE — open file", "never read"]
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([waitUntilCall()])
        let result = try onlyResult(stepResult)
        #expect(result.resultText.hasPrefix("appeared after 3 s."))
        #expect(!result.isError)
        #expect(screen.windowTextCheckCount == 4)
        // The window's own words never go back to the model.
        #expect(!result.resultText.contains("open file"))
        // A wait, not a step; a fresh screenshot comes with it.
        #expect(session.stepsTaken == 0)
        #expect(result.image != nil)
        #expect(stepResult.ending == nil)
    }

    @Test func waitUntilGoneEndsWhenTheTextDisappears() async throws {
        let screen = FakeComputerUseScreen()
        screen.windowTextsByCheck = ["Exporting…", "Exporting…", "Exporting…", "Done"]
        let session = makeSession(screen: screen)
        let result = try onlyResult(await session.runStep([waitUntilCall(text: "exporting", until: "gone")]))
        #expect(result.resultText.hasPrefix("gone after 3 s."))
    }

    @Test func aTextThatNeverAppearsEndsAtTheTimeout() async throws {
        let screen = FakeComputerUseScreen()
        screen.windowTextsByCheck = Array(repeating: "Downloading…", count: 10)
        let session = makeSession(screen: screen)
        let result = try onlyResult(await session.runStep([waitUntilCall(timeoutSeconds: 5)]))
        #expect(result.resultText.hasPrefix("still not there after 5 s."))
        #expect(!result.isError)
        #expect(screen.windowTextCheckCount == 6)
    }

    /// Slow checks count: the wait ends at its timeout by the clock, not
    /// after as many one-second waits as the timeout has seconds.
    @Test func slowChecksStillEndAtTheTimeout() async throws {
        let screen = FakeComputerUseScreen()
        screen.windowTextsByCheck = Array(repeating: "Downloading…", count: 10)
        screen.secondsEachWindowTextCheckTakes = 2
        let requestBudget = ComputerUseRequestBudget(totalSteps: 15, deadline: nil)
        let waitingBefore = requestBudget.waitingSecondsLeft
        let session = makeSession(screen: screen, requestBudget: requestBudget)
        let result = try onlyResult(await session.runStep([waitUntilCall(timeoutSeconds: 5)]))
        #expect(result.resultText.hasPrefix("still not there after 5 s."))
        // Checked at 0 s and at 3 s (each check takes 2 s); by then it's 5 s.
        #expect(screen.windowTextCheckCount == 2)
        #expect(waitingBefore - requestBudget.waitingSecondsLeft == 5)
    }

    @Test func waitUntilCountsTowardTheRequestsWaitPool() async throws {
        let screen = FakeComputerUseScreen()
        screen.windowTextsByCheck = ["no", "no", "no", "no", "no", "yes Download complete"]
        let requestBudget = ComputerUseRequestBudget(totalSteps: 15, deadline: nil)
        let waitingBefore = requestBudget.waitingSecondsLeft
        let session = makeSession(screen: screen, requestBudget: requestBudget)
        _ = await session.runStep([waitUntilCall()])
        #expect(waitingBefore - requestBudget.waitingSecondsLeft == 5)
    }

    @Test func aWindowWhoseTextCantBeReadIsRefused() async throws {
        let screen = FakeComputerUseScreen()
        screen.windowTextsByCheck = []
        let session = makeSession(screen: screen)
        let result = try onlyResult(await session.runStep([waitUntilCall()]))
        #expect(result.isError)
        #expect(result.resultText.contains("use wait"))
    }

    @Test func waitUntilNeverRunsPastTheDeadline() async throws {
        let screen = FakeComputerUseScreen()
        screen.windowTextsByCheck = Array(repeating: "no", count: 100)
        let requestBudget = ComputerUseRequestBudget(totalSteps: 15, deadline: Date().addingTimeInterval(20))
        let session = makeSession(screen: screen, requestBudget: requestBudget)
        let result = try onlyResult(await session.runStep([waitUntilCall(timeoutSeconds: 60)]))
        #expect(result.isError)
        #expect(screen.windowTextCheckCount == 0)
    }

    @Test func waitUntilStopsOnEsc() async throws {
        let screen = FakeComputerUseScreen()
        screen.waitTakesRealTime = true
        screen.windowTextsByCheck = Array(repeating: "no", count: 100)
        let session = makeSession(screen: screen)
        let waitTask = Task { await session.runStep([waitUntilCall(timeoutSeconds: 60)]) }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        waitTask.cancel()
        let stepResult = await waitTask.value
        #expect(stepResult.ending == .stopNow(spokenReason: nil))
        #expect(screen.windowTextCheckCount <= 2)
    }
}
