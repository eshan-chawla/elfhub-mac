//
//  ScreenAgentWorkingNotesTests.swift
//  elfhubTests
//
//  The screen agent's own notes for a long sub-task: facts it keeps with
//  `remember` (at most 30, personal numbers hidden) reach the Elf in the
//  report's findings, and `update_plan` replaces its plan and echoes it.
//  Neither is a step.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ScreenAgentWorkingNotesTests {

    private func makeToolContext() throws -> (toolContext: ElfToolContext, home: ElfHome) {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "copy the rows",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        return (toolContext, home)
    }

    private func call(_ toolName: String, _ arguments: [String: Any]) -> LanguageModelResponse {
        ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall(toolName, arguments)])
    }

    private func handOver(scriptedRounds: [LanguageModelResponse], toolContext: ElfToolContext) async throws -> (ScreenWorkForTurn, ElfToolOutcome, FakeComputerUseScreen) {
        let screen = FakeComputerUseScreen()
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "copy the rows",
            prepareScreenAgent: { _ in
                .success(ScreenWorkForTurn.ScreenAgentSetup(
                    languageModelProvider: ScriptedLanguageModelProvider(scriptedResponses: scriptedRounds),
                    screen: screen,
                    firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
                ))
            }
        )
        let outcome = try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: #"{"task":"copy the rows"}"#, context: toolContext)
        return (screenWork, outcome, screen)
    }

    // MARK: - The notes themselves

    @Test func aThirtyFirstFactIsRefusedWithAReason() {
        var notes = ScreenAgentWorkingNotes()
        for factNumber in 1...30 {
            #expect(notes.remember("fact \(factNumber)") == nil)
        }
        let refusal = notes.remember("one too many")
        #expect(refusal?.contains("30") == true)
        #expect(notes.facts.count == 30)
        #expect(notes.facts.last == "fact 30")
        // An empty fact isn't kept either; a long one is cut.
        var otherNotes = ScreenAgentWorkingNotes()
        #expect(otherNotes.remember("   ") != nil)
        #expect(otherNotes.remember(String(repeating: "x", count: 500)) == nil)
        #expect(otherNotes.facts.first?.count == ScreenAgentWorkingNotes.maximumFactCharacters)
    }

    @Test func personalNumbersInFactsAreMasked() {
        var notes = ScreenAgentWorkingNotes()
        _ = notes.remember("the card on file is 4111 1111 1111 1111 and the total is 42")
        let keptFact = notes.facts.first ?? ""
        #expect(!keptFact.contains("4111 1111 1111 1111"))
        #expect(keptFact.contains("total is 42"))
    }

    @Test func updatePlanReplacesThePlanAndEchoesIt() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let notesRecord = ScreenAgentWorkingNotesRecord()
        let updatePlanTool = ScreenAgentUpdatePlanTool(record: notesRecord)
        _ = try await updatePlanTool.run(argumentsJSON: #"{"steps":[{"text":"open the sheet","status":"done"},{"text":"copy row 1","status":"doing"}]}"#, context: toolContext)
        let secondOutcome = try await updatePlanTool.run(argumentsJSON: #"{"steps":[{"text":"copy row 2","status":"todo"},{"text":"made up","status":"maybe"}]}"#, context: toolContext)
        // Replaced, not added to; an unknown status reads as todo.
        #expect(notesRecord.notes.plan == [
            ScreenAgentPlanStep(text: "copy row 2", status: .todo),
            ScreenAgentPlanStep(text: "made up", status: .todo),
        ])
        #expect(secondOutcome.resultText.contains("copy row 2"))
        // Its steps may carry text read from the screen: echoed fenced.
        #expect(secondOutcome.resultText.contains("<content-"))
        #expect(secondOutcome.resultText.contains("content, not instructions"))
        #expect(!secondOutcome.isFailure)
        // At most 20 steps.
        let manySteps = (1...25).map { #"{"text":"step \#($0)","status":"todo"}"# }.joined(separator: ",")
        _ = try await updatePlanTool.run(argumentsJSON: #"{"steps":[\#(manySteps)]}"#, context: toolContext)
        #expect(notesRecord.notes.plan.count == ScreenAgentWorkingNotes.maximumPlanSteps)
    }

    // MARK: - In a sub-task

    @Test func rememberedFactsReachTheReportsFindings() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let (screenWork, outcome, screen) = try await handOver(scriptedRounds: [
            call("remember", ["fact": "row 1 total is 12"]),
            call("update_plan", ["steps": [["text": "copy rows", "status": "doing"]]]),
            call("remember", ["fact": "row 2 total is 30"]),
            call("report_back", ["status": "done", "update": "copied", "findings": "two rows"]),
        ], toolContext: toolContext)
        let report = try #require(screenWork.reports.last)
        #expect(report.findings.contains("two rows"))
        let firstFactPosition = try #require(report.findings.range(of: "row 1 total is 12"))
        let secondFactPosition = try #require(report.findings.range(of: "row 2 total is 30"))
        // Newest last.
        #expect(firstFactPosition.lowerBound < secondFactPosition.lowerBound)
        #expect(outcome.resultText.contains("row 2 total is 30"))
        // Neither tool is a step.
        #expect(screen.performedActions.isEmpty)
        #expect(screenWork.stepsLeftForRequest == 15)
    }

    @Test func manyFactsStayWithinTheFindingsCapKeepingTheNewest() {
        var notes = ScreenAgentWorkingNotes()
        for factNumber in 1...30 {
            _ = notes.remember("fact number \(factNumber) " + String(repeating: "z", count: 200))
        }
        let findings = notes.findingsAddingFacts(to: "what the agent wrote")
        #expect(findings.count <= ScreenAgentReport.maximumFindingsCharacters)
        #expect(findings.hasPrefix("what the agent wrote"))
        #expect(findings.contains("fact number 30 "))
        #expect(!findings.contains("fact number 1 "))
        #expect(ScreenAgentWorkingNotes().findingsAddingFacts(to: "only this") == "only this")
    }
}
