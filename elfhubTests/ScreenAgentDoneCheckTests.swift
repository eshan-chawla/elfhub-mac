//
//  ScreenAgentDoneCheckTests.swift
//  elfhubTests
//
//  Before a sub-task that acted counts as done, the screen agent looks once
//  more: its first "done" is answered with a fresh screenshot and what to
//  check (done_when, or the task), and only its next report stands. A
//  sub-task that never acted, a partly-done report, or one with no steps
//  left is taken as it is.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ScreenAgentDoneCheckTests {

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

    private func clickRound(_ identifier: String) -> LanguageModelResponse {
        ScriptedLanguageModelProvider.toolCalls([
            LanguageModelToolCall(toolCallIdentifier: identifier, toolName: "left_click", argumentsJSON: "{\"coordinate\":[100,200]}", toolsetName: "computer"),
        ])
    }

    private func reportBack(_ status: String, _ update: String) -> LanguageModelResponse {
        ScriptedLanguageModelProvider.toolCalls([
            ScriptedLanguageModelProvider.toolCall("report_back", ["status": status, "update": update, "findings": ""]),
        ])
    }

    private func handOver(
        _ argumentsJSON: String = #"{"task":"turn on dark mode","done_when":"the window is dark"}"#,
        scriptedRounds: [LanguageModelResponse],
        toolContext: ElfToolContext
    ) async throws -> (ScreenWorkForTurn, ScriptedLanguageModelProvider) {
        let provider = ScriptedLanguageModelProvider(scriptedResponses: scriptedRounds)
        provider.confirmsDoneChecksByRepeatingTheReport = false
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
        _ = try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: argumentsJSON, context: toolContext)
        return (screenWork, provider)
    }

    /// The report_back result the check sent, from the request after it.
    private func doneCheckResult(in request: LanguageModelRequest) -> LanguageModelComputerToolResult? {
        for message in request.messages.reversed() {
            for block in message.content {
                if case let .computerToolResult(toolResult) = block, toolResult.toolName == "report_back" {
                    return toolResult
                }
            }
        }
        return nil
    }

    @Test func theCheckIsOnlyForAFirstDoneAfterActingWithStepsLeft() {
        #expect(ScreenAgentDoneCheck.needsCheck(status: .done, didTryToAct: true, alreadyChecked: false, stepsLeft: 3))
        #expect(!ScreenAgentDoneCheck.needsCheck(status: .done, didTryToAct: true, alreadyChecked: true, stepsLeft: 3))
        #expect(!ScreenAgentDoneCheck.needsCheck(status: .done, didTryToAct: false, alreadyChecked: false, stepsLeft: 3))
        #expect(!ScreenAgentDoneCheck.needsCheck(status: .partlyDone, didTryToAct: true, alreadyChecked: false, stepsLeft: 3))
        #expect(!ScreenAgentDoneCheck.needsCheck(status: .couldNot, didTryToAct: true, alreadyChecked: false, stepsLeft: 3))
    }

    @Test func noCheckWhenNoStepsAreLeft() {
        #expect(!ScreenAgentDoneCheck.needsCheck(status: .done, didTryToAct: true, alreadyChecked: false, stepsLeft: 0))
    }

    @Test func aDoneReportGetsOneCheckRoundWithAFreshScreenshot() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let (screenWork, provider) = try await handOver(scriptedRounds: [
            clickRound("c1"),
            reportBack("done", "dark mode is on"),
            reportBack("done", "checked: dark mode is on"),
        ], toolContext: toolContext)
        #expect(provider.receivedRequests.count == 3)
        let checkResult = try #require(doneCheckResult(in: provider.receivedRequests[2]))
        #expect(checkResult.resultText.hasPrefix("before this counts as done, look at the screen now and check: the window is dark"))
        #expect(checkResult.image != nil)
        #expect(!checkResult.isError)
        // The conversation only grew: the check came after everything sent before.
        #expect(provider.receivedRequests[2].messages.count > provider.receivedRequests[1].messages.count)
        let report = try #require(screenWork.reports.last)
        #expect(report.status == .done)
        #expect(report.update == "checked: dark mode is on")
        #expect(report.ending == .reported)
    }

    @Test func theCheckNamesTheTaskWhenThereIsNoDoneWhen() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let (_, provider) = try await handOver(#"{"task":"turn on dark mode"}"#, scriptedRounds: [
            clickRound("c1"),
            reportBack("done", "dark mode is on"),
            reportBack("done", "checked"),
        ], toolContext: toolContext)
        let checkResult = try #require(doneCheckResult(in: provider.receivedRequests[2]))
        #expect(checkResult.resultText.hasPrefix("before this counts as done, look at the screen now and check: turn on dark mode"))
    }

    @Test func theSecondDoneReportIsAccepted() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        // After the check it acts again and reports done again: no second check.
        let (screenWork, provider) = try await handOver(scriptedRounds: [
            clickRound("c1"),
            reportBack("done", "first"),
            clickRound("c2"),
            reportBack("done", "second"),
        ], toolContext: toolContext)
        #expect(provider.receivedRequests.count == 4)
        #expect(screenWork.reports.last?.update == "second")
        #expect(screenWork.reports.last?.status == .done)
    }

    @Test func aSubtaskThatNeverActedIsNotChecked() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let (screenWork, provider) = try await handOver(scriptedRounds: [reportBack("done", "it was already dark")], toolContext: toolContext)
        #expect(provider.receivedRequests.count == 1)
        #expect(screenWork.reports.last?.status == .done)
    }

    @Test func aPartlyDoneReportIsNotChecked() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let (screenWork, provider) = try await handOver(scriptedRounds: [
            clickRound("c1"),
            reportBack("partly_done", "half way"),
        ], toolContext: toolContext)
        #expect(provider.receivedRequests.count == 2)
        #expect(screenWork.reports.last?.status == .partlyDone)
    }

    @Test func aDoneSentWithStepsIsNotChecked() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        // report_back with a step in the same reply: the existing rule lowers
        // it to partly done, and no check round runs a step after the report.
        let (screenWork, provider) = try await handOver(scriptedRounds: [
            clickRound("c1"),
            ScriptedLanguageModelProvider.toolCalls([
                LanguageModelToolCall(toolCallIdentifier: "c2", toolName: "left_click", argumentsJSON: "{\"coordinate\":[100,200]}", toolsetName: "computer"),
                ScriptedLanguageModelProvider.toolCall("report_back", ["status": "done", "update": "done", "findings": ""]),
            ]),
        ], toolContext: toolContext)
        #expect(provider.receivedRequests.count == 2)
        #expect(screenWork.reports.last?.status == .partlyDone)
    }
}
