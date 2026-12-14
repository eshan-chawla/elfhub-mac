//
//  ElfPagesTests.swift
//  elfhubTests
//
//  The Elf pages' data: the files an Elf's Work view lists (never the app's
//  own data, never outside its folder), how user.md is split into the
//  memory sections, and which tasks the main Elf handed out.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfPagesTests {

    private func makeHome() throws -> (ElfHome, () -> Void) {
        let homeDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elf-pages-\(UUID().uuidString)", isDirectory: true)
        let home = ElfHome(directory: homeDirectory)
        try home.createIfNeeded()
        return (home, { try? FileManager.default.removeItem(at: homeDirectory) })
    }

    @Test func theFilesListShowsTheElfsFilesButNeverTheAppsDataOrLinksOut() throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let outsideDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: outsideDirectory) }
        try FileManager.default.createDirectory(at: outsideDirectory, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outsideDirectory.appendingPathComponent("secret.txt"))

        try FileManager.default.createDirectory(at: home.filesDirectory.appendingPathComponent("trips"), withIntermediateDirectories: true)
        try Data("rome".utf8).write(to: home.filesDirectory.appendingPathComponent("trips/rome.md"))
        try Data("notes".utf8).write(to: home.filesDirectory.appendingPathComponent("notes.md"))
        try Data("{}".utf8).write(to: home.appDataDirectory.appendingPathComponent("changes.jsonl"))
        try FileManager.default.createSymbolicLink(at: home.filesDirectory.appendingPathComponent("outside"), withDestinationURL: outsideDirectory)

        let listedPaths = home.fileEntries().map(\.path)
        #expect(listedPaths.contains("user.md"))
        #expect(listedPaths.contains("soul.md"))
        #expect(listedPaths.contains("files/notes.md"))
        #expect(listedPaths.contains("files/trips/rome.md"))
        #expect(!listedPaths.contains { $0.hasPrefix(".elfhub") || $0 == "elf.json" || $0 == "access.json" })
        #expect(!listedPaths.contains { $0.contains("secret") })

        let folderGroups = ElfFileEntry.groupedByFolder(home.fileEntries())
        #expect(folderGroups.first?.folderPath == "", "the Elf's own top-level files come first")
        #expect(folderGroups.map(\.folderPath).contains("files/trips"))
    }

    @Test func userMdWithWindowsLineEndingsSplitsIntoItsLines() {
        let sections = UserNotesSections(userNotesText: "# user\r\n## About you\r\n- works on elfhub\r\n- likes short answers\r\n## What we've talked about\r\n- renaming files\r\n")
        #expect(sections.aboutYouLines.map(\.text) == ["works on elfhub", "likes short answers"])
        #expect(sections.talkedAboutLines.map(\.text) == ["renaming files"])
    }

    @Test func userMdSplitsIntoTheMemorySections() {
        let sections = UserNotesSections(userNotesText: """
        # user
        ## About you
        - works on elfhub
        - likes short answers
        ## What we've talked about
        - 2026-11-16: renaming files
        ## Projects
        - the Mac app
        """)
        #expect(sections.aboutYouLines.map(\.text) == ["works on elfhub", "likes short answers"])
        #expect(sections.talkedAboutLines.map(\.text) == ["2026-11-16: renaming files"])
        #expect(sections.otherLines.map(\.text) == ["the Mac app"])
        #expect(UserNotesSections(userNotesText: ElfHome.starterUserNotes) == UserNotesSections(userNotesText: ""))
    }

    @Test func aTrailingSourceCommentIsHiddenAndBecomesTheSource() {
        let sections = UserNotesSections(userNotesText: """
        ## About you
        - is vegetarian <!-- from \u{201C}Trip plans\u{201D}, 2026-12-12 -->
        - lives in Oslo <!-- from a chat, 2026-12-11 -->
        - keeps <!-- a note --> inside
        """)
        let titledLine = sections.aboutYouLines[0]
        #expect(titledLine.text == "is vegetarian")
        #expect(titledLine.rawLine == "- is vegetarian <!-- from \u{201C}Trip plans\u{201D}, 2026-12-12 -->")
        #expect(titledLine.source == UserNotesLineSource(conversationTitle: "Trip plans", dateText: "2026-12-12"))
        #expect(sections.aboutYouLines[1].text == "lives in Oslo")
        #expect(sections.aboutYouLines[1].source == UserNotesLineSource(conversationTitle: nil, dateText: "2026-12-11"))
        #expect(sections.aboutYouLines[2].text == "keeps <!-- a note --> inside")
        #expect(sections.aboutYouLines[2].source == nil)
    }

    @Test func aLineWithoutACommentHasNoSource() {
        let sections = UserNotesSections(userNotesText: "## About you\n- works on elfhub\n")
        let line = sections.aboutYouLines[0]
        #expect(line.source == nil)
        #expect(MainElfCaptainPage.hoverText(for: line, keeperWrittenLines: [:], locale: Locale(identifier: "en_US")) == nil)
    }

    @Test func theHoverShowsTheQuoteWhenTheKeeperWroteTheLine() {
        let locale = Locale(identifier: "en_US")
        let writtenDate = Date(timeIntervalSince1970: 1_796_000_000)
        let comment = MainElfMemoryEditor.sourceComment(conversationTitle: "Trip plans", date: writtenDate)
        let sections = UserNotesSections(userNotesText: "## About you\n- is vegetarian \(comment)\n")
        let line = sections.aboutYouLines[0]
        let records = [MainElfMemoryEditor.lineHash(line.rawLine): MainElfMemoryLineRecord(
            conversationTitle: "Trip plans", date: writtenDate, quote: "i'm vegetarian")]
        let hover = MainElfCaptainPage.hoverText(for: line, keeperWrittenLines: records, locale: locale)
        let expectedDate = writtenDate.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale))
        #expect(hover == "From \u{201C}Trip plans\u{201D}, \(expectedDate) \u{2014} you said \u{201C}i'm vegetarian\u{201D}")
        #expect(hover?.hasPrefix("From \u{201C}Trip plans\u{201D}, ") == true)
        #expect(hover?.hasSuffix(" \u{2014} you said \u{201C}i'm vegetarian\u{201D}") == true)

        let untitledRecord = [MainElfMemoryEditor.lineHash(line.rawLine): MainElfMemoryLineRecord(
            conversationTitle: nil, date: writtenDate, quote: "i'm vegetarian")]
        let untitledLine = UserNotesLine(text: line.text, rawLine: line.rawLine, source: UserNotesLineSource(conversationTitle: nil, dateText: "2026-12-12"))
        #expect(MainElfCaptainPage.hoverText(for: untitledLine, keeperWrittenLines: untitledRecord, locale: locale)
            == "From a chat, \(expectedDate) \u{2014} you said \u{201C}i'm vegetarian\u{201D}")
    }

    @Test func theHoverWithoutARecordShowsTheComment() {
        let locale = Locale(identifier: "en_US")
        let titled = UserNotesSections(userNotesText: "## About you\n- is vegetarian <!-- from \u{201C}Trip plans\u{201D}, 2026-12-12 -->\n").aboutYouLines[0]
        #expect(MainElfCaptainPage.hoverText(for: titled, keeperWrittenLines: [:], locale: locale) == "From \u{201C}Trip plans\u{201D}, 2026-12-12")
        let untitled = UserNotesSections(userNotesText: "## About you\n- is vegetarian <!-- from a chat, 2026-12-12 -->\n").aboutYouLines[0]
        #expect(MainElfCaptainPage.hoverText(for: untitled, keeperWrittenLines: [:], locale: locale) == "From a chat, 2026-12-12")
    }

    @Test func olderTaskFilesWereNotHandedOutByTheMainElf() throws {
        let olderTaskJSON = #"{"id":"6E3E3C8A-6D0B-4C8B-9D2C-6A0D1D7A9F10","elfIdentifier":"wren","instruction":"research"}"#
        let olderTask = try JSONDecoder().decode(ElfTask.self, from: Data(olderTaskJSON.utf8))
        #expect(!olderTask.wasAssignedByMainElf)
        let roundTripped = try JSONDecoder().decode(ElfTask.self, from: JSONEncoder().encode(ElfTask(elfIdentifier: "wren", instruction: "x", wasAssignedByMainElf: true)))
        #expect(roundTripped.wasAssignedByMainElf)
    }
}
