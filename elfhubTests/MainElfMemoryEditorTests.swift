//
//  MainElfMemoryEditorTests.swift
//  elfhubTests
//
//  What the memory keeper writes into user.md: checked additions with their
//  source comment, removals only of lines it wrote and nobody changed, the
//  40-line cap on "What we've talked about" and the character limit.
//

import Foundation
import Testing
@testable import elfhub

struct MainElfMemoryEditorTests {

    private static let timeZone = TimeZone(identifier: "UTC")!
    private static let chatDate = Date(timeIntervalSince1970: 1_797_076_800) // 2026-12-12 in UTC
    private static let aboutYouHeading = "## About you"
    private static let talkedAboutHeading = "## What we've talked about"

    private func hash(of line: String) -> String {
        ElfChangeLog.sha256(of: Data(line.utf8))
    }

    private func addition(_ section: MainElfMemorySection, _ fact: String, quote: String = "i always want aisle seats") -> MainElfMemoryProposal {
        MainElfMemoryProposal(additions: [.init(section: section, fact: fact, quote: quote)], removals: [])
    }

    private func apply(
        _ proposal: MainElfMemoryProposal,
        to userNotes: String,
        records: [String: MainElfMemoryLineRecord] = [:],
        title: String? = "Trip plans",
        characterLimit: Int = 12_000
    ) -> (userNotes: String, keeperWrittenLines: [String: MainElfMemoryLineRecord])? {
        MainElfMemoryEditor.applying(
            proposal,
            to: userNotes,
            conversationTitle: title,
            date: Self.chatDate,
            keeperWrittenLines: records,
            characterLimit: characterLimit,
            timeZone: Self.timeZone
        ).changedNotes
    }

    private func record(_ quote: String = "q") -> MainElfMemoryLineRecord {
        MainElfMemoryLineRecord(conversationTitle: nil, date: Self.chatDate, quote: quote)
    }

    @Test func sourceCommentsAreLeftOutButTheUsersOwnCommentsStay() {
        let notes = "## About you\n- likes trains <!-- from \u{201C}Trip plans\u{201D}, 2026-12-11 -->\n- tea <!-- from a chat, 2026-12-12 -->\n- mine <!-- my own remark -->\n"
        #expect(MainElfMemoryEditor.textWithoutSourceComments(notes) == "## About you\n- likes trains\n- tea\n- mine <!-- my own remark -->\n")
    }

    @Test func anAdditionIsWrittenWithItsSourceComment() throws {
        let result = try #require(apply(addition(.aboutYou, "prefers aisle seats"), to: ElfHome.starterUserNotes))
        let expectedLine = "- prefers aisle seats <!-- from \u{201C}Trip plans\u{201D}, 2026-12-12 -->"
        #expect(result.userNotes.contains("## About you\n\(expectedLine)\n"))
        let record = try #require(result.keeperWrittenLines[hash(of: expectedLine)])
        #expect(record.conversationTitle == "Trip plans")
        #expect(record.quote == "i always want aisle seats")
    }

    @Test func theCommentSaysAChatWhenThereIsNoRealTitle() {
        #expect(MainElfMemoryEditor.sourceComment(conversationTitle: nil, date: Self.chatDate, timeZone: Self.timeZone) == "<!-- from a chat, 2026-12-12 -->")
        #expect(MainElfMemoryEditor.sourceComment(conversationTitle: ChatConversation.untitledConversationTitle, date: Self.chatDate, timeZone: Self.timeZone) == "<!-- from a chat, 2026-12-12 -->")
    }

    @Test func aTitleCannotBreakOutOfTheComment() throws {
        let comment = MainElfMemoryEditor.sourceComment(conversationTitle: "Trip --> <b>x</b>", date: Self.chatDate, timeZone: Self.timeZone)
        #expect(comment.hasPrefix("<!-- from "))
        #expect(comment.hasSuffix(", 2026-12-12 -->"))
        let inner = comment.dropFirst(4).dropLast(3)
        #expect(!inner.contains("--"))
        #expect(!inner.contains("<") && !inner.contains(">"))
        let result = try #require(apply(addition(.aboutYou, "likes trains"), to: ElfHome.starterUserNotes, title: "Trip --> <b>x</b>"))
        #expect(!result.userNotes.contains("<b>"))
    }

    @Test func atTheLimitTheKeepersOldestTalkedAboutLineMakesRoom() throws {
        let oldestKeeperLine = "- chat one, about the trip to Lisbon in the spring <!-- from a chat, 2026-11-01 -->"
        let newerKeeperLine = "- chat two <!-- from a chat, 2026-11-02 -->"
        let aboutYouKeeperLine = "- likes trains <!-- from a chat, 2026-11-01 -->"
        let notes = "# user\n\n\(Self.aboutYouHeading)\n\(aboutYouKeeperLine)\n\n\(Self.talkedAboutHeading)\n\(newerKeeperLine)\n- the user's own line\n\(oldestKeeperLine)\n"
        let records = [hash(of: oldestKeeperLine): record(), hash(of: newerKeeperLine): record(), hash(of: aboutYouKeeperLine): record()]
        let result = try #require(apply(addition(.talkedAbout, "newest chat"), to: notes, records: records, characterLimit: notes.count + 10))
        #expect(result.userNotes.contains("newest chat"))
        #expect(!result.userNotes.contains(oldestKeeperLine))
        #expect(result.userNotes.contains(newerKeeperLine))
        #expect(result.userNotes.contains("- the user's own line"))
        #expect(result.userNotes.contains(aboutYouKeeperLine))
        #expect(result.keeperWrittenLines[hash(of: oldestKeeperLine)] == nil)
        #expect(result.userNotes.count <= notes.count + 10)
    }

    @Test func aLineIsNotRotatedOutWhenTheAdditionItMadeRoomForStillWouldNotFit() {
        let onlyKeeperLine = "- chat two <!-- from a chat, 2026-11-02 -->"
        let notes = "# user\n\n\(Self.aboutYouHeading)\n\n\(Self.talkedAboutHeading)\n\(onlyKeeperLine)\n"
        let longFact = String(repeating: "word ", count: 20)
        let result = apply(addition(.talkedAbout, longFact), to: notes, records: [hash(of: onlyKeeperLine): record()], characterLimit: notes.count + 20)
        #expect(result == nil)
    }

    @Test func severalAdditionsRotateOnlyWhatTheKeptOnesNeed() throws {
        let oldestKeeperLine = "- chat one, about the trip to Lisbon in the spring <!-- from a chat, 2026-11-01 -->"
        let newerKeeperLine = "- chat two, about the trip to Porto in the summer <!-- from a chat, 2026-11-02 -->"
        let notes = "# user\n\n\(Self.aboutYouHeading)\n\n\(Self.talkedAboutHeading)\n\(newerKeeperLine)\n\(oldestKeeperLine)\n"
        let records = [hash(of: oldestKeeperLine): record(), hash(of: newerKeeperLine): record()]
        let proposal = MainElfMemoryProposal(
            additions: [
                .init(section: .talkedAbout, fact: "short one", quote: "q1"),
                .init(section: .talkedAbout, fact: String(repeating: "word ", count: 60), quote: "q2"),
            ],
            removals: []
        )
        let result = try #require(apply(proposal, to: notes, records: records, characterLimit: notes.count + 20))
        #expect(result.userNotes.contains("short one"))
        #expect(!result.userNotes.contains("word word"))
        #expect(!result.userNotes.contains(oldestKeeperLine))
        #expect(result.userNotes.contains(newerKeeperLine))
        #expect(result.keeperWrittenLines.count == 2)
        #expect(result.userNotes.count <= notes.count + 20)
    }

    @Test func memoryIsFullOnlyWhenThereIsNoRoomAndNothingOfTheKeepersToRotate() {
        let keeperLine = "- chat one <!-- from a chat, 2026-11-01 -->"
        let notesWithoutKeeperLines = "# user\n\n\(Self.aboutYouHeading)\n- \(String(repeating: "x", count: 300))\n\n\(Self.talkedAboutHeading)\n- 2026-11-01: a line from an older version\n"
        let tightLimit = notesWithoutKeeperLines.count + 10
        #expect(apply(addition(.talkedAbout, "newest chat"), to: notesWithoutKeeperLines, characterLimit: tightLimit) == nil)
        #expect(MainElfMemoryEditor.isFull(userNotes: notesWithoutKeeperLines, keeperWrittenLines: [:], characterLimit: tightLimit))
        #expect(!MainElfMemoryEditor.isFull(userNotes: notesWithoutKeeperLines, keeperWrittenLines: [:], characterLimit: notesWithoutKeeperLines.count + 160))
        let notesWithAKeeperLine = notesWithoutKeeperLines + keeperLine + "\n"
        #expect(!MainElfMemoryEditor.isFull(userNotes: notesWithAKeeperLine, keeperWrittenLines: [hash(of: keeperLine): record()], characterLimit: notesWithAKeeperLine.count))
    }

    @Test func aFileAlreadyOverTheLimitStillLetsARemovalThroughButNotAnAddition() throws {
        let writtenLine = "- likes trains <!-- from \u{201C}Trip plans\u{201D}, 2026-12-11 -->"
        let filler = String(repeating: "x", count: 300)
        let notes = "# user\n\n\(Self.aboutYouHeading)\n\(writtenLine)\n\n\(Self.talkedAboutHeading)\n- \(filler)\n"
        let limitBelowTheFile = notes.count - 100
        let records = [hash(of: writtenLine): record()]

        let removal = MainElfMemoryProposal(additions: [], removals: [.init(fact: "likes trains", quote: "i do not like trains")])
        let afterRemoval = try #require(apply(removal, to: notes, records: records, characterLimit: limitBelowTheFile))
        #expect(!afterRemoval.userNotes.contains("likes trains"))

        #expect(apply(addition(.aboutYou, "prefers aisle seats"), to: notes, records: records, characterLimit: limitBelowTheFile) == nil)
    }

    @Test func aFileWithWindowsLineEndingsKeepsItsHeadingsAndGetsNoDuplicates() throws {
        let notes = "# user\r\n\r\n\(Self.aboutYouHeading)\r\n- works on elfhub\r\n\r\n\(Self.talkedAboutHeading)\r\n"
        let result = try #require(apply(addition(.aboutYou, "prefers aisle seats"), to: notes))
        #expect(result.userNotes.components(separatedBy: Self.aboutYouHeading).count == 2)
        #expect(result.userNotes.components(separatedBy: Self.talkedAboutHeading).count == 2)
        #expect(!result.userNotes.contains("\r"))
        #expect(result.userNotes.contains("- prefers aisle seats"))
    }

    @Test func theKeeperNeverRemovesALineItDidNotWrite() {
        let notes = "# user\n\n\(Self.aboutYouHeading)\n- prefers aisle seats\n\n\(Self.talkedAboutHeading)\n"
        let removal = MainElfMemoryProposal(additions: [], removals: [.init(fact: "prefers aisle seats", quote: "i like window seats")])
        #expect(apply(removal, to: notes) == nil)
    }

    @Test func aKeeperLineItWroteIsRemovedWhenItsFactMatches() throws {
        let keeperLine = "- prefers aisle seats <!-- from a chat, 2026-12-01 -->"
        let notes = "# user\n\n\(Self.aboutYouHeading)\n\(keeperLine)\n\n\(Self.talkedAboutHeading)\n"
        let removal = MainElfMemoryProposal(additions: [], removals: [.init(fact: "prefers aisle seats", quote: "i like window seats")])
        let result = try #require(apply(removal, to: notes, records: [hash(of: keeperLine): record()]))
        #expect(!result.userNotes.contains("aisle"))
        #expect(result.keeperWrittenLines.isEmpty)
    }

    @Test func aRemovalCopiedAsTheFullLineWithItsMarkerAndCommentStillMatches() throws {
        let keeperLine = "- prefers aisle seats <!-- from \u{201C}Trip plans\u{201D}, 2026-12-01 -->"
        let notes = "# user\n\n\(Self.aboutYouHeading)\n\(keeperLine)\n\n\(Self.talkedAboutHeading)\n"
        let removal = MainElfMemoryProposal(additions: [], removals: [.init(fact: keeperLine, quote: "i like window seats")])
        let result = try #require(apply(removal, to: notes, records: [hash(of: keeperLine): record()]))
        #expect(!result.userNotes.contains("aisle"))
        #expect(result.keeperWrittenLines.isEmpty)
    }

    @Test func aRemovalMatchesAcrossCurlyAndStraightApostrophes() throws {
        let keeperLine = "- doesn't like window seats <!-- from a chat, 2026-12-01 -->"
        let notes = "# user\n\n\(Self.aboutYouHeading)\n\(keeperLine)\n\n\(Self.talkedAboutHeading)\n"
        let curlyRemoval = MainElfMemoryProposal(additions: [], removals: [.init(fact: "- doesn\u{2019}t like window seats", quote: "i like window seats")])
        #expect(apply(curlyRemoval, to: notes, records: [hash(of: keeperLine): record()]) != nil)

        let curlyLine = "- doesn\u{2019}t like window seats <!-- from a chat, 2026-12-01 -->"
        let curlyNotes = "# user\n\n\(Self.aboutYouHeading)\n\(curlyLine)\n\n\(Self.talkedAboutHeading)\n"
        let straightRemoval = MainElfMemoryProposal(additions: [], removals: [.init(fact: "doesn't like window seats", quote: "i like window seats")])
        #expect(apply(straightRemoval, to: curlyNotes, records: [hash(of: curlyLine): record()]) != nil)
    }

    @Test func aFullLineCopyOfALineTheKeeperDidNotWriteStillSurvives() {
        let userLine = "- prefers aisle seats <!-- from a chat, 2026-12-01 -->"
        let notes = "# user\n\n\(Self.aboutYouHeading)\n\(userLine)\n\n\(Self.talkedAboutHeading)\n"
        let removal = MainElfMemoryProposal(additions: [], removals: [.init(fact: userLine, quote: "i like window seats")])
        #expect(apply(removal, to: notes) == nil)
    }

    @Test func aKeeperLineTheUserEditedIsNoLongerTheKeepers() {
        let originalLine = "- prefers aisle seats <!-- from a chat, 2026-12-01 -->"
        let editedLine = "- prefers aisle seats on long flights <!-- from a chat, 2026-12-01 -->"
        let notes = "# user\n\n\(Self.aboutYouHeading)\n\(editedLine)\n\n\(Self.talkedAboutHeading)\n"
        let removal = MainElfMemoryProposal(additions: [], removals: [.init(fact: "prefers aisle seats on long flights", quote: "i like window seats")])
        #expect(apply(removal, to: notes, records: [hash(of: originalLine): record()]) == nil)
    }

    @Test func talkedAboutKeepsTheNewest40OfTheKeepersLines() throws {
        var records: [String: MainElfMemoryLineRecord] = [:]
        var talkedAboutLines: [String] = ["- legacy one", "- legacy two"]
        for index in 1...41 {
            let keeperLine = "- chat \(index) <!-- from a chat, 2026-11-01 -->"
            records[hash(of: keeperLine)] = record()
            talkedAboutLines.append(keeperLine)
        }
        let notes = "# user\n\n\(Self.aboutYouHeading)\n\n\(Self.talkedAboutHeading)\n" + talkedAboutLines.joined(separator: "\n") + "\n"
        let result = try #require(apply(addition(.talkedAbout, "newest chat"), to: notes, records: records))
        let talkedAboutPart = try #require(result.userNotes.components(separatedBy: Self.talkedAboutHeading).last)
        let keeperLineCount = talkedAboutPart.components(separatedBy: "\n").filter { $0.contains("<!-- from") }.count
        #expect(keeperLineCount == 40)
        #expect(talkedAboutPart.contains("- legacy one") && talkedAboutPart.contains("- legacy two"))
        #expect(talkedAboutPart.contains("newest chat"))
        #expect(!talkedAboutPart.contains("- chat 41 "), "the bottom-most (oldest) keeper lines go")
        #expect(result.keeperWrittenLines.count == 40)
    }

    @Test func noRoomIsToldApartFromNothingToNote() {
        let limit = ElfHome.starterUserNotes.count + 10
        let outcomeWithoutRoom = MainElfMemoryEditor.applying(
            addition(.aboutYou, "prefers aisle seats"), to: ElfHome.starterUserNotes, conversationTitle: nil, date: Self.chatDate,
            keeperWrittenLines: [:], characterLimit: limit, timeZone: Self.timeZone
        )
        #expect(outcomeWithoutRoom == .noRoom)
        let outcomeWithNothingToNote = MainElfMemoryEditor.applying(
            MainElfMemoryProposal(additions: [], removals: []), to: ElfHome.starterUserNotes, conversationTitle: nil, date: Self.chatDate,
            keeperWrittenLines: [:], characterLimit: limit, timeZone: Self.timeZone
        )
        #expect(outcomeWithNothingToNote == .nothingToChange)
    }

    @Test func anAdditionThatWouldPassTheLimitIsLeftOut() {
        let limit = ElfHome.starterUserNotes.count + 10
        #expect(apply(addition(.aboutYou, "prefers aisle seats"), to: ElfHome.starterUserNotes, characterLimit: limit) == nil)
    }

    @Test func missingHeadingsAreAddedBack() throws {
        let result = try #require(apply(addition(.talkedAbout, "planned a trip"), to: "# user\n\nloose text\n"))
        #expect(result.userNotes.contains(Self.aboutYouHeading))
        #expect(result.userNotes.contains(Self.talkedAboutHeading))
        #expect(result.userNotes.contains("loose text"))
        #expect(result.userNotes.contains("- planned a trip"))
        let aboutYouPosition = try #require(result.userNotes.range(of: Self.aboutYouHeading))
        let talkedAboutPosition = try #require(result.userNotes.range(of: Self.talkedAboutHeading))
        #expect(aboutYouPosition.lowerBound < talkedAboutPosition.lowerBound)
    }
}
