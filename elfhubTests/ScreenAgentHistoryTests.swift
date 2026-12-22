//
//  ScreenAgentHistoryTests.swift
//  elfhubTests
//
//  What the screen agent found reaches the next turn: the reply's saved
//  history text carries each sub-task's findings as a footnote, cut short
//  and quoted, written once when the reply is saved and read back the same
//  way from a saved chat, so an earlier turn's history never changes.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ScreenAgentHistoryTests {

    private func savedRun(findingsPerSubtask: [String]) -> SavedScreenAgentRun {
        let subtasks = findingsPerSubtask.map { findings in
            var subtask = SavedScreenAgentSubtask(task: "read the invoice", modelName: "claude-sonnet-5-5", startedAt: Date(timeIntervalSince1970: 1_000))
            subtask.findings = findings
            return subtask
        }
        return SavedScreenAgentRun(stepsAllowed: 40, activeSecondsAllowed: 600, waitSecondsAllowed: 600, startedAt: Date(timeIntervalSince1970: 1_000), subtasks: subtasks)
    }

    @Test func aRepliesSavedTextCarriesItsSubtasksFindings() throws {
        let longFindings = String(repeating: "row value 7; ", count: 100)
        let historyText = CompanionTurnPipeline.assistantTextForHistory(
            spokenText: "the invoice total is 42.",
            notepad: nil,
            fileChanges: [],
            screenStepDescriptions: ["clicked Invoices"],
            screenAgentFindings: ["the total is 42 «EUR»", "", longFindings]
        )
        #expect(historyText.hasPrefix("the invoice total is 42."))
        // Read from the screen, so fenced like any outside text.
        let firstFindings = "the total is 42 \"EUR\""
        #expect(historyText.contains(UntrustedContentFence.fenced(
            firstFindings,
            describedAs: CompanionTurnPipeline.screenAgentFindingsHistoryDescription,
            marker: UntrustedContentFence.stableMarker(for: firstFindings)
        )))
        // An empty finding adds nothing; a long one is cut to 600 characters.
        #expect(historyText.components(separatedBy: CompanionTurnPipeline.screenAgentFindingsHistoryDescription).count == 3)
        let lastFencedText = try #require(historyText.components(separatedBy: "\n").dropLast().last)
        #expect(lastFencedText.count <= CompanionTurnPipeline.maximumScreenAgentFindingsCharactersInHistory)
        #expect(lastFencedText.hasSuffix("…"))
        // Nothing found, no footnote.
        #expect(CompanionTurnPipeline.assistantTextForHistory(spokenText: "done.", notepad: nil, fileChanges: [], screenAgentFindings: []) == "done.")
    }

    /// The stream's history as the model reads it, all in one session.
    private func streamHistory(of conversation: ChatConversation) -> [LanguageModelHistoryTurn] {
        let sessionIdentifier = UUID()
        let records = conversation.messages.enumerated().map { messageIndex, message in
            ElfStreamMessageRecord(sequence: Int64(messageIndex + 1), sessionIdentifier: sessionIdentifier, turnReadOutsideContent: false, message: message)
        }
        return ElfStreamHistoryBuilder.carriedTurns(records: records, currentSessionIdentifier: sessionIdentifier, taskTitles: [:])
    }

    @Test func findingsAreAddedWhenSavedNeverLater() {
        var conversation = ChatConversation(messages: [
            StoredChatMessage(role: .user, text: "what's the invoice total?"),
            StoredChatMessage(role: .assistant, text: "it's 42.", screenAgentRun: savedRun(findingsPerSubtask: ["the total is 42"])),
        ])
        let historyAfterFirstTurn = streamHistory(of: conversation)
        #expect(historyAfterFirstTurn.first?.assistantText.contains("<content-" + UntrustedContentFence.stableMarker(for: "the total is 42") + ">\nthe total is 42\n") == true)

        conversation.messages.append(StoredChatMessage(role: .user, text: "and the date?"))
        conversation.messages.append(StoredChatMessage(role: .assistant, text: "march 3.", screenAgentRun: savedRun(findingsPerSubtask: ["dated 3 march"])))
        let historyAfterSecondTurn = streamHistory(of: conversation)
        conversation.messages.append(StoredChatMessage(role: .user, text: "thanks"))
        conversation.messages.append(StoredChatMessage(role: .assistant, text: "you're welcome."))
        let historyAfterThirdTurn = streamHistory(of: conversation)

        #expect(Data(historyAfterSecondTurn[0].assistantText.utf8) == Data(historyAfterFirstTurn[0].assistantText.utf8))
        #expect(Data(historyAfterThirdTurn[0].assistantText.utf8) == Data(historyAfterFirstTurn[0].assistantText.utf8))
        #expect(Data(historyAfterThirdTurn[1].assistantText.utf8) == Data(historyAfterSecondTurn[1].assistantText.utf8))
    }
}
