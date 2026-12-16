//
//  EmptyReplyHistoryTests.swift
//  elfhubTests
//
//  A reply with no words never enters the history as an empty message:
//  a turn that only pointed or drew is remembered as pointing without
//  speaking, a turn that left nothing at all is left out, and the request
//  after a point-only turn carries no empty text block (Claude refuses one).
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct EmptyReplyHistoryTests {

    private let screenFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)

    private func placedPointer() -> PlacedPointer {
        PlacedPointer(appKitGlobalPoint: CGPoint(x: 120, y: 340), displayFrame: screenFrame, label: "save", highlightedElementFrame: nil)
    }

    private func placedCircle() -> PlacedAnnotation {
        PlacedAnnotation(shape: .circle(center: CGPoint(x: 420, y: 320), radius: 40), label: nil, displayFrame: screenFrame)
    }

    private func pointOnlyAssistantTextForHistory() -> String {
        CompanionTurnPipeline.assistantTextForHistory(
            spokenText: "",
            notepad: nil,
            fileChanges: [],
            placedPointer: placedPointer()
        )
    }

    @Test func aTurnThatOnlyPointedIsRememberedAsPointingWithoutSpeaking() {
        #expect(pointOnlyAssistantTextForHistory() == "(pointed at the screen without speaking)")
    }

    @Test func aTurnThatOnlyAnnotatedIsRememberedAsPointingWithoutSpeaking() {
        let historyText = CompanionTurnPipeline.assistantTextForHistory(
            spokenText: "",
            notepad: nil,
            fileChanges: [],
            placedAnnotations: [placedCircle()]
        )
        #expect(historyText == "(pointed at the screen without speaking)")
    }

    @Test func aTurnThatPointedWhileSpeakingKeepsOnlyItsWords() {
        let historyText = CompanionTurnPipeline.assistantTextForHistory(
            spokenText: "that's the save button.",
            notepad: nil,
            fileChanges: [],
            placedPointer: placedPointer(),
            placedAnnotations: [placedCircle()]
        )
        #expect(historyText == "that's the save button.")
    }

    @Test func aTurnWithNoWordsAndNoPointingIsLeftOutOfTheHistory() {
        for spokenText in ["", " \n "] {
            let historyText = CompanionTurnPipeline.assistantTextForHistory(spokenText: spokenText, notepad: nil, fileChanges: [])
            #expect(historyText.isEmpty)
            // Left out whole, question and all, so the history stays in
            // user/assistant pairs (as a reopened chat leaves out an
            // unanswered question).
            let historyTurn = CompanionTurnPipeline.historyTurnToRecord(
                userText: "hello?",
                assistantTextForHistory: historyText,
                speakingElfName: nil
            )
            #expect(historyTurn == nil)
        }
    }

    @Test func aTurnWithoutWordsThatLeftANoteOrANotepadKeepsThem() throws {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let fileChange = try ElfChangeLog(home: home).recordWrite(path: "files/trip.md", newText: "x", origin: .hub, influencedBy: [])

        let notesOnlyText = CompanionTurnPipeline.assistantTextForHistory(spokenText: "", notepad: nil, fileChanges: [fileChange])
        #expect(notesOnlyText == "(you saved files/trip.md)")
        #expect(CompanionTurnPipeline.historyTurnToRecord(userText: "save my trip", assistantTextForHistory: notesOnlyText, speakingElfName: nil)?
            .assistantText == "(you saved files/trip.md)")

        let notepad = SavedNotepad(title: "Trip", markdownLines: ["- passport"])
        let notepadOnlyText = CompanionTurnPipeline.assistantTextForHistory(spokenText: "", notepad: notepad, fileChanges: [])
        #expect(notepadOnlyText == "[notepad shown on screen: Trip]\n- passport")

        // With pointing too, the sentence says so before the note.
        let pointedWithANoteText = CompanionTurnPipeline.assistantTextForHistory(
            spokenText: "",
            notepad: nil,
            fileChanges: [fileChange],
            placedPointer: placedPointer()
        )
        #expect(pointedWithANoteText == "(pointed at the screen without speaking)\n\n(you saved files/trip.md)")
    }

    @Test func aPointOnlyTurnFollowedByANormalOneSendsNoEmptyBlock() throws {
        let pointOnlyHistoryTurn = try #require(CompanionTurnPipeline.historyTurnToRecord(
            userText: "where's save?",
            assistantTextForHistory: pointOnlyAssistantTextForHistory(),
            speakingElfName: nil
        ))
        let silentHistoryTurn = CompanionTurnPipeline.historyTurnToRecord(
            userText: "hmm?",
            assistantTextForHistory: CompanionTurnPipeline.assistantTextForHistory(spokenText: "", notepad: nil, fileChanges: []),
            speakingElfName: nil
        )
        let storedHistoryTurns = [pointOnlyHistoryTurn] + [silentHistoryTurn].compactMap { $0 }
        let followingRequest = LanguageModelRequest(
            systemPrompt: "you are elfhub",
            history: CompanionTurnPipeline.historyTurns(forSpeakingElfName: nil, mainElfName: "Nod", from: storedHistoryTurns),
            userText: "and the export button?"
        )

        for isDirectToAnthropic in [false, true] {
            let body = ClaudeAPI.buildRequestBody(model: "claude-opus-5-5", request: followingRequest, isDirectToAnthropic: isDirectToAnthropic)
            let messages = try #require(body["messages"] as? [[String: Any]])
            #expect(messages.map { $0["role"] as? String } == ["user", "assistant", "user"])
            let contentBlocks = messages.flatMap { message in message["content"] as? [[String: Any]] ?? [] }
            let everyMessageHasContent = messages.allSatisfy { message in (message["content"] as? [[String: Any]])?.isEmpty == false }
            #expect(everyMessageHasContent)
            let textBlocks = contentBlocks.filter { $0["type"] as? String == "text" }
            let everyTextBlockHasWords = textBlocks.allSatisfy { textBlock in
                (textBlock["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            }
            #expect(everyTextBlockHasWords)
            let assistantContent = try #require(messages[1]["content"] as? [[String: Any]])
            #expect(assistantContent.first?["text"] as? String == "(pointed at the screen without speaking)")
            let bodyText = String(decoding: try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]), as: UTF8.self)
            #expect(!bodyText.contains(#""text":"""#))
        }
    }
}
