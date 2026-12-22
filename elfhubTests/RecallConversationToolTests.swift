//
//  RecallConversationToolTests.swift
//  elfhubTests
//
//  recall_conversation: finds the Elf's own earlier messages by words and dates, at
//  most eight excerpts of at most 600 characters, fenced, personal numbers hidden; marks
//  the turn only when it brings back a reply of a turn that had read outside content;
//  never another Elf's stream, never a background run's; and its text is never the
//  user's words (a `remember` in the same turn can't quote it). In-memory streams and
//  throwaway Elf folders only.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct RecallConversationToolTests {
    @MainActor
    private final class Fixture {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        let elfManager: ElfManager
        let streamLibrary: ElfStreamLibrary
        let conversationIdentifier = UUID()

        init() {
            elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
            streamLibrary = ElfStreamLibrary(streamsDirectoryURL: nil, savesChats: false)
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: elfsDirectory)
        }

        var recallTool: RecallConversationTool {
            RecallConversationTool(
                elfIdentifier: ElfManager.mainElfIdentifier,
                streamLibrary: streamLibrary,
                hidesPersonalNumbers: { true }
            )
        }

        func context(userUtterance: String = "what did we say before?") -> ElfToolContext {
            ElfToolContext(
                elf: elfManager.mainElf,
                changeLog: ElfChangeLog(home: elfManager.mainElf.home),
                origin: .turn(conversationIdentifier: conversationIdentifier),
                userUtterance: userUtterance,
                turnEffectLedger: ElfTurnEffectLedger()
            )
        }

        func append(_ messages: [StoredChatMessage], toStreamOf elfIdentifier: String = ElfManager.mainElfIdentifier, marked: Bool = false) async throws {
            try await streamLibrary.perform(onStreamOf: elfIdentifier) { store in
                for message in messages {
                    try await store.append(message)
                }
                if marked {
                    try await store.markTurnReadOutsideContent(messageIdentifiers: messages.map(\.id), kinds: [.web])
                }
            }
        }

        func recall(_ arguments: [String: Any], context: ElfToolContext) async throws -> ElfToolOutcome {
            let argumentsJSON = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
            return try await recallTool.run(argumentsJSON: argumentsJSON, context: context)
        }
    }

    private static func excerptLines(in resultText: String) -> [String] {
        resultText.components(separatedBy: "\n").filter { $0.hasPrefix("[") }
    }

    // MARK: Finding

    @Test func findsByWordsAndByDatesNewestFirst() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        try await fixture.append([
            StoredChatMessage(role: .user, text: "We booked the Porto hotel", createdAt: localNoon(year: 2026, month: 12, day: 1)),
            StoredChatMessage(role: .user, text: "A Lisbon day trip", createdAt: localNoon(year: 2026, month: 12, day: 5)),
            StoredChatMessage(role: .assistant, text: "Porto flights leave on the 9th", createdAt: localNoon(year: 2026, month: 12, day: 10)),
        ])
        let context = fixture.context()

        let everyPorto = try await fixture.recall(["words": "porto"], context: context)
        #expect(!everyPorto.isFailure)
        let everyPortoLines = Self.excerptLines(in: everyPorto.resultText)
        #expect(everyPortoLines.count == 2)
        #expect(everyPortoLines.first?.contains("You: Porto flights leave on the 9th") == true, "newest first, the Elf's own words as its own")
        #expect(everyPortoLines.last?.contains("The user: We booked the Porto hotel") == true)
        #expect(everyPortoLines.last?.hasPrefix("[2026-12-01 ") == true, "with the date")
        #expect(!everyPorto.resultText.contains("Lisbon"))

        let fromTheFifth = try await fixture.recall(["words": "porto", "from": "2026-12-05"], context: context)
        #expect(Self.excerptLines(in: fromTheFifth.resultText).map { $0.contains("flights") } == [true])
        let throughTheFifth = try await fixture.recall(["words": "porto", "to": "2026-12-05"], context: context)
        #expect(Self.excerptLines(in: throughTheFifth.resultText).map { $0.contains("hotel") } == [true])
        let throughTheFirst = try await fixture.recall(["words": "porto", "to": "2026-12-01"], context: context)
        #expect(Self.excerptLines(in: throughTheFirst.resultText).count == 1, "a date-only end includes that whole day")

        let badDate = try await fixture.recall(["words": "porto", "from": "last week"], context: context)
        #expect(badDate.isFailure)
        let impossibleMonth = try await fixture.recall(["words": "porto", "from": "2026-13-01"], context: context)
        #expect(impossibleMonth.isFailure, "month 13 is refused, not read as January of the next year")
        let impossibleDay = try await fixture.recall(["words": "porto", "to": "2026-02-30"], context: context)
        #expect(impossibleDay.isFailure)
        let noWords = try await fixture.recall(["words": "  "], context: context)
        #expect(noWords.isFailure)
        let nothingFound = try await fixture.recall(["words": "madrid"], context: context)
        #expect(!nothingFound.isFailure)
        #expect(Self.excerptLines(in: nothingFound.resultText).isEmpty)
        #expect(context.influencedBy.isEmpty, "nothing marked: no reply of a marked turn came back")
    }

    @Test func returnsAtMostEightExcerptsOfAtMost600CharactersFenced() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let longText = "porto " + String(repeating: "x", count: 1_000)
        try await fixture.append((0..<12).map { _ in StoredChatMessage(role: .user, text: longText) })
        let context = fixture.context()

        let overAsked = try await fixture.recall(["words": "porto", "limit": 20], context: context)
        let overAskedLines = Self.excerptLines(in: overAsked.resultText)
        #expect(overAskedLines.count == RecallConversationTool.maximumResultCount)
        #expect(!overAsked.resultText.contains(String(repeating: "x", count: RecallConversationTool.maximumExcerptCharacters)))
        #expect(overAsked.resultText.contains(String(repeating: "x", count: 590) + "…"))
        #expect(overAsked.resultText.contains("<content-"))
        #expect(overAsked.resultText.contains(RecallConversationTool.fenceDescription))
        let fenceOpening = try #require(overAsked.resultText.range(of: "<content-"))
        let fenceClosing = try #require(overAsked.resultText.range(of: "</content-"))
        for excerptLine in overAskedLines {
            let excerptRange = try #require(overAsked.resultText.range(of: excerptLine))
            #expect(excerptRange.lowerBound > fenceOpening.upperBound && excerptRange.upperBound < fenceClosing.lowerBound, "inside the fence")
        }

        let byDefault = try await fixture.recall(["words": "porto"], context: context)
        #expect(Self.excerptLines(in: byDefault.resultText).count == RecallConversationTool.defaultResultCount)
        let atLeastOne = try await fixture.recall(["words": "porto", "limit": 0], context: context)
        #expect(Self.excerptLines(in: atLeastOne.resultText).count == 1)
    }

    @Test func hidesPersonalNumbers() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        try await fixture.append([StoredChatMessage(role: .user, text: "pay the porto hotel with 4111 1111 1111 1111 please")])
        let outcome = try await fixture.recall(["words": "porto hotel"], context: fixture.context())
        #expect(outcome.resultText.contains(AccessibilitySnapshotFormatter.hiddenText))
        #expect(!outcome.resultText.contains("4111 1111"))
    }

    // MARK: The safety mark

    @Test func marksTheTurnOnlyWhenAMarkedTurnsReplyComesBack() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        try await fixture.append([
            StoredChatMessage(role: .user, text: "what did the ferry website tell us"),
            StoredChatMessage(role: .assistant, text: "the ferry leaves at nine from the river dock"),
        ], marked: true)
        try await fixture.append([
            StoredChatMessage(role: .user, text: "dinner ideas near the dock?"),
            StoredChatMessage(role: .assistant, text: "try the fish place by the dock"),
        ])

        let cleanContext = fixture.context()
        _ = try await fixture.recall(["words": "dinner"], context: cleanContext)
        _ = try await fixture.recall(["words": "fish place"], context: cleanContext)
        #expect(cleanContext.influencedBy.isEmpty, "a clean turn's words mark nothing")

        let markedQuestionContext = fixture.context()
        let questionOnly = try await fixture.recall(["words": "what did website"], context: markedQuestionContext)
        #expect(Self.excerptLines(in: questionOnly.resultText).count == 1)
        #expect(markedQuestionContext.influencedBy.isEmpty, "a marked turn's question is the user's own words")

        let markedReplyContext = fixture.context()
        let withTheReply = try await fixture.recall(["words": "dock"], context: markedReplyContext)
        #expect(Self.excerptLines(in: withTheReply.resultText).count == 3)
        #expect(markedReplyContext.influencedBy == [.earlierConversation])
        #expect(withTheReply.resultText.contains("You (that turn had read something from outside): the ferry leaves at nine"))
        #expect(ElfChangeLogEntry.wasSteeredByWhatItRead(influencedBy: [.earlierConversation]), "judged as a file is")
        #expect(ElfChangeLogEntry.Influence(rawValue: "earlier-conversation") == .earlierConversation)
    }

    @Test func recalledTextIsNeverTheUsersWordsForRemember() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        try await fixture.append([
            StoredChatMessage(role: .user, text: "my sister's birthday is in early May"),
            StoredChatMessage(role: .assistant, text: "noted, early May"),
        ])
        try await fixture.append([
            StoredChatMessage(role: .user, text: "what time is the ferry"),
            StoredChatMessage(role: .assistant, text: "the ferry to Porto leaves at nine sharp"),
        ], marked: true)
        let rememberTool = try #require(MainElfMemoryTools.tools().first { $0.definition.name == "remember" })

        // A quote only the recalled text holds is refused: the user didn't say it in this message.
        let birthdayContext = fixture.context(userUtterance: "remember what I told you about my sister")
        let birthdayRecall = try await fixture.recall(["words": "sister birthday"], context: birthdayContext)
        #expect(birthdayRecall.resultText.contains("my sister's birthday is in early May"))
        let quotedFromRecall = try await rememberTool.run(
            argumentsJSON: #"{"fact": "sister's birthday is in early May", "quote": "my sister's birthday is in early May"}"#,
            context: birthdayContext
        )
        #expect(quotedFromRecall.isFailure)
        #expect(quotedFromRecall.resultText.hasPrefix("that quote isn't in the user's message"))
        #expect(!fixture.elfManager.mainElf.home.readUserNotes().contains("early May"))

        // After recalling a marked reply, a fact may use only the user's own words of this message.
        let ferryContext = fixture.context(userUtterance: "remember that I like the ferry to Porto")
        _ = try await fixture.recall(["words": "ferry porto nine"], context: ferryContext)
        #expect(ferryContext.influencedBy.contains(.earlierConversation))
        let factFromRecall = try await rememberTool.run(
            argumentsJSON: #"{"fact": "likes the ferry to Porto at nine sharp", "quote": "I like the ferry to Porto"}"#,
            context: ferryContext
        )
        #expect(factFromRecall.isFailure)
        #expect(factFromRecall.resultText.hasPrefix("you read a page, a file or the screen in this turn"))
        #expect(!fixture.elfManager.mainElf.home.readUserNotes().contains("nine sharp"))

        // The same call with nothing recalled is kept: the recall's mark is what refused it.
        let uninfluencedContext = fixture.context(userUtterance: "remember that I like the ferry to Porto")
        let factWithoutRecall = try await rememberTool.run(
            argumentsJSON: #"{"fact": "likes the ferry to Porto at nine sharp", "quote": "I like the ferry to Porto"}"#,
            context: uninfluencedContext
        )
        #expect(!factWithoutRecall.isFailure)
    }

    // MARK: Whose stream, and which turns

    @Test func searchesOnlyTheAnsweringElfsOwnStream() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        try await fixture.append([StoredChatMessage(role: .user, text: "porto for the main Elf")])
        try await fixture.append([StoredChatMessage(role: .user, text: "porto for juniper only")], toStreamOf: "juniper")

        let outcome = try await fixture.recall(["words": "porto"], context: fixture.context())
        #expect(outcome.resultText.contains("porto for the main Elf"))
        #expect(!outcome.resultText.contains("juniper"))

        let juniperTool = RecallConversationTool(elfIdentifier: "juniper", streamLibrary: fixture.streamLibrary, hidesPersonalNumbers: { true })
        let refused = try await juniperTool.run(argumentsJSON: #"{"words": "porto"}"#, context: fixture.context())
        #expect(refused.isFailure, "a tool made for another Elf answers only that Elf")
        #expect(!refused.resultText.contains("juniper only"))
    }

    @Test func inTheToursStreamRecallSearchesOnlyTheToursStreamNeverTheMainElfs() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        try await fixture.append([StoredChatMessage(role: .user, text: "porto in the main Elf's real stream")])
        try await fixture.append(
            [StoredChatMessage(role: .user, text: "porto said on the tour")],
            toStreamOf: ElfStreamLibrary.guidedTourStreamIdentifier
        )

        // A tour turn is the main Elf answering in the tour's stream: only that stream is searched.
        let tourStreamToSearch = RecallConversationTool.streamToSearch(turnStreamIdentifier: ElfStreamLibrary.guidedTourStreamIdentifier)
        #expect(tourStreamToSearch == ElfStreamLibrary.guidedTourStreamIdentifier)
        let tourRecallTool = RecallConversationTool(
            elfIdentifier: ElfManager.mainElfIdentifier,
            streamLibrary: fixture.streamLibrary,
            streamIdentifier: tourStreamToSearch,
            hidesPersonalNumbers: { true }
        )
        let tourOutcome = try await tourRecallTool.run(argumentsJSON: #"{"words": "porto"}"#, context: fixture.context())
        #expect(tourOutcome.resultText.contains("porto said on the tour"))
        #expect(!tourOutcome.resultText.contains("real stream"))

        // Any other turn searches the answering Elf's own stream, whatever stream the turn names.
        #expect(RecallConversationTool.streamToSearch(turnStreamIdentifier: ElfManager.mainElfIdentifier) == nil)
        #expect(RecallConversationTool.streamToSearch(turnStreamIdentifier: "juniper") == nil)
        #expect(RecallConversationTool.streamToSearch(turnStreamIdentifier: nil) == nil)
        let mainOutcome = try await fixture.recall(["words": "porto"], context: fixture.context())
        #expect(mainOutcome.resultText.contains("real stream"))
        #expect(!mainOutcome.resultText.contains("on the tour"))
    }

    @Test func offeredOnlyToForegroundTurns() {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let configuration = fixture.elfManager.mainElf.configuration
        let recallTool = fixture.recallTool
        #expect(recallTool.isAvailable(for: .foreground, configuration: configuration))
        #expect(!recallTool.isAvailable(for: .backgroundWorker(taskInstruction: "look up porto"), configuration: configuration))
        #expect(!ElfToolsThatOnlyRead.mayChangeSomething(toolName: RecallConversationTool.toolName, argumentsJSON: #"{"words": "porto"}"#))
    }
}
