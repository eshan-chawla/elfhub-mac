//
//  ElfChangeLogTests.swift
//  elfhubTests
//
//  Every write an elf makes in its folder is recorded with a backup so it
//  can be undone — refused when the file changed since, unless forced —
//  and an undo can itself be undone. The log prunes itself and lives where
//  elf tools can't reach it.
//

import Foundation
import Testing
@testable import elfhub

struct ElfChangeLogTests {

    private func makeTemporaryHome() throws -> (home: ElfHome, changeLog: ElfChangeLog, cleanUp: () -> Void) {
        let homeDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true)
        let home = ElfHome(directory: homeDirectory)
        try home.createIfNeeded()
        return (home, ElfChangeLog(home: home), { try? FileManager.default.removeItem(at: homeDirectory) })
    }

    private func text(at relativePath: String, in home: ElfHome) -> String? {
        try? String(contentsOf: home.directory.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// The Elf page warns on a change made after reading anyone else's text,
    /// whatever kind it was; the user's own screen alone isn't such text.
    @Test func theWarningCoversEveryKindOfReadTextButTheScreen() throws {
        #expect(!ElfChangeLogEntry.wasSteeredByWhatItRead(influencedBy: []))
        #expect(!ElfChangeLogEntry.wasSteeredByWhatItRead(influencedBy: [.screen]))
        for readKind in [ElfChangeLogEntry.Influence.file, .web, .connector, .attachment, .sharedText, .macData, .command] {
            #expect(ElfChangeLogEntry.wasSteeredByWhatItRead(influencedBy: [readKind]), "\(readKind)")
            #expect(ElfChangeLogEntry.wasSteeredByWhatItRead(influencedBy: [.screen, readKind]), "\(readKind)")
        }
        // Older files keep their kinds, and new kinds read back.
        let decodedKinds = try JSONDecoder().decode(
            [ElfChangeLogEntry.Influence].self,
            from: Data(#"["file","web","shared-text","attachment"]"#.utf8)
        )
        #expect(decodedKinds == [.file, .web, .sharedText, .attachment])
    }

    @Test func undoingACreateDeletesTheFile() throws {
        let (home, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        let createEntry = try changeLog.recordWrite(path: "files/trip.md", newText: "lisbon", origin: .hub, influencedBy: [])
        #expect(createEntry.operation == .create)
        #expect(text(at: "files/trip.md", in: home) == "lisbon")
        try changeLog.undo(entryIdentifier: createEntry.id, force: false)
        #expect(text(at: "files/trip.md", in: home) == nil)
    }

    @Test func undoingAModifyRestoresThePreviousText() throws {
        let (home, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        try changeLog.recordWrite(path: "files/trip.md", newText: "lisbon", origin: .hub, influencedBy: [])
        let modifyEntry = try changeLog.recordWrite(path: "files/trip.md", newText: "porto", origin: .hub, influencedBy: [])
        #expect(modifyEntry.operation == .modify)
        try changeLog.undo(entryIdentifier: modifyEntry.id, force: false)
        #expect(text(at: "files/trip.md", in: home) == "lisbon")
    }

    @Test func undoingADeleteRestoresTheFile() throws {
        let (home, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        try changeLog.recordWrite(path: "user.md", newText: "# user\n\n- metric", origin: .hub, influencedBy: [])
        let deleteEntry = try changeLog.recordDelete(path: "user.md", origin: .hub, influencedBy: [])
        #expect(text(at: "user.md", in: home) == nil)
        try changeLog.undo(entryIdentifier: deleteEntry.id, force: false)
        #expect(text(at: "user.md", in: home) == "# user\n\n- metric")
    }

    @Test func undoingARenameMovesItBack() throws {
        let (home, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        try changeLog.recordWrite(path: "files/a.md", newText: "x", origin: .hub, influencedBy: [])
        let renameEntry = try changeLog.recordRename(from: "files/a.md", to: "files/old/b.md", origin: .hub, influencedBy: [])
        #expect(text(at: "files/old/b.md", in: home) == "x")
        try changeLog.undo(entryIdentifier: renameEntry.id, force: false)
        #expect(text(at: "files/a.md", in: home) == "x")
        #expect(text(at: "files/old/b.md", in: home) == nil)
    }

    @Test func undoIsRefusedWhenTheFileChangedSince() throws {
        let (home, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        let createEntry = try changeLog.recordWrite(path: "files/trip.md", newText: "lisbon", origin: .hub, influencedBy: [])
        try Data("edited by hand".utf8).write(to: home.directory.appendingPathComponent("files/trip.md"))
        #expect(throws: ElfChangeLogError.fileChangedSinceThisChange(path: "files/trip.md")) {
            try changeLog.undo(entryIdentifier: createEntry.id, force: false)
        }
        #expect(text(at: "files/trip.md", in: home) == "edited by hand")
    }

    @Test func forceUndoesAnyway() throws {
        let (home, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        try changeLog.recordWrite(path: "files/trip.md", newText: "lisbon", origin: .hub, influencedBy: [])
        let modifyEntry = try changeLog.recordWrite(path: "files/trip.md", newText: "porto", origin: .hub, influencedBy: [])
        try Data("edited by hand".utf8).write(to: home.directory.appendingPathComponent("files/trip.md"))
        try changeLog.undo(entryIdentifier: modifyEntry.id, force: true)
        #expect(text(at: "files/trip.md", in: home) == "lisbon")
    }

    @Test func anUndoneChangeCannotBeUndoneTwice() throws {
        let (_, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        let createEntry = try changeLog.recordWrite(path: "files/trip.md", newText: "lisbon", origin: .hub, influencedBy: [])
        try changeLog.undo(entryIdentifier: createEntry.id, force: false)
        #expect(throws: ElfChangeLogError.alreadyUndone) {
            try changeLog.undo(entryIdentifier: createEntry.id, force: false)
        }
        #expect(throws: ElfChangeLogError.unknownEntry) {
            try changeLog.undo(entryIdentifier: UUID(), force: false)
        }
    }

    @Test func undoingAnUndoRedoesTheChange() throws {
        let (home, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        try changeLog.recordWrite(path: "files/trip.md", newText: "lisbon", origin: .hub, influencedBy: [])
        let modifyEntry = try changeLog.recordWrite(path: "files/trip.md", newText: "porto", origin: .hub, influencedBy: [])
        let revertEntry = try changeLog.undo(entryIdentifier: modifyEntry.id, force: false)
        #expect(revertEntry.operation == .revert)
        #expect(revertEntry.revertsEntryIdentifier == modifyEntry.id)
        #expect(changeLog.entries().first { $0.id == modifyEntry.id }?.revertedByEntryIdentifier == revertEntry.id)
        try changeLog.undo(entryIdentifier: revertEntry.id, force: false)
        #expect(text(at: "files/trip.md", in: home) == "porto")
    }

    @Test func entriesAreNewestFirstAndKeepTheirOriginAndInfluence() throws {
        let (_, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        let conversationIdentifier = UUID()
        try changeLog.recordWrite(path: "files/a.md", newText: "a", origin: .turn(conversationIdentifier: conversationIdentifier), influencedBy: [])
        try changeLog.recordWrite(path: "files/b.md", newText: "b", origin: .hub, influencedBy: [.web, .file])
        let entries = changeLog.entries()
        #expect(entries.map(\.path) == ["files/b.md", "files/a.md"])
        #expect(entries.first?.influencedBy == [.web, .file])
        #expect(entries.last?.origin == .turn(conversationIdentifier: conversationIdentifier))
    }

    @Test func pruneKeeps500EntriesAnd30Days() throws {
        let (home, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        for writeNumber in 1...510 {
            try changeLog.recordWrite(path: "files/n.md", newText: "\(writeNumber)", origin: .hub, influencedBy: [])
        }
        try changeLog.prune(now: Date())
        #expect(changeLog.entries().count == 500)
        try changeLog.prune(now: Date(timeIntervalSinceNow: 31 * 24 * 3600))
        #expect(changeLog.entries().isEmpty)
        let backupFileNames = try FileManager.default.contentsOfDirectory(atPath: changeLog.backupsDirectory.path)
        #expect(backupFileNames.isEmpty)
        #expect(text(at: "files/n.md", in: home) == "510")
    }

    @Test func pruneKeepsBackupsUnder20MB() throws {
        let (_, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        let largeText = String(repeating: "x", count: 200_000)
        for writeNumber in 1...120 {
            try changeLog.recordWrite(path: "files/big-\(writeNumber).md", newText: largeText + "\(writeNumber)", origin: .hub, influencedBy: [])
        }
        try changeLog.prune(now: Date(timeIntervalSinceNow: 2 * 24 * 3600))
        #expect(changeLog.backupsByteCount() <= ElfChangeLog.maximumBackupsByteCount)
        #expect(!changeLog.entries().isEmpty)
    }

    @Test func backupsAreStoredOncePerContent() throws {
        let (_, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        try changeLog.recordWrite(path: "files/a.md", newText: "same", origin: .hub, influencedBy: [])
        try changeLog.recordWrite(path: "files/b.md", newText: "same", origin: .hub, influencedBy: [])
        let backupFileNames = try FileManager.default.contentsOfDirectory(atPath: changeLog.backupsDirectory.path)
        #expect(backupFileNames.count == 1)
    }

    @Test func theLogLivesWhereElfToolsCannotReachIt() throws {
        let (home, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        try changeLog.recordWrite(path: "files/a.md", newText: "a", origin: .hub, influencedBy: [])
        #expect(throws: ElfHomeError.self) { try home.resolvedURLForElfTool(".elfhub/changes.jsonl", access: .read) }
        #expect(throws: ElfHomeError.self) { try home.resolvedURLForElfTool(".elfhub/change-backups", access: .read) }
    }

    @Test func aWriteIntoAnElfWhoseFolderIsGoneIsRefused() throws {
        let (home, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        try FileManager.default.removeItem(at: home.directory)
        #expect(throws: (any Error).self) {
            try changeLog.recordWrite(path: "files/a.md", newText: "a", origin: .hub, influencedBy: [])
        }
        #expect(!FileManager.default.fileExists(atPath: home.directory.path))
    }

    @Test func todaysChangesAreNeverPrunedForSize() throws {
        let (_, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        let largeText = String(repeating: "x", count: 200_000)
        for writeNumber in 1...120 {
            try changeLog.recordWrite(path: "files/big-\(writeNumber).md", newText: largeText + "\(writeNumber)", origin: .hub, influencedBy: [])
        }
        try changeLog.prune(now: Date())
        #expect(changeLog.entries().count == 120)
    }

    @Test func undoNeverWritesIntoElfhubsOwnFolder() throws {
        #expect(ElfChangeLog.isInsideElfhubData("/Users/someone/Library/Application Support/elfhub/Elfs/main/access.json", elfhubDataFolderPath: "/Users/someone/Library/Application Support/elfhub"))
        #expect(!ElfChangeLog.isInsideElfhubData("/Users/someone/Documents/plan.md", elfhubDataFolderPath: "/Users/someone/Library/Application Support/elfhub"))
    }

    // MARK: - Credentials files keep no copy (A3 review nits)

    private func backupTexts(of changeLog: ElfChangeLog) -> [String] {
        let backupNames = (try? FileManager.default.contentsOfDirectory(atPath: changeLog.backupsDirectory.path)) ?? []
        return backupNames.compactMap { try? String(contentsOf: changeLog.backupsDirectory.appendingPathComponent($0), encoding: .utf8) }
    }

    /// A link to ~/.npmrc under another name is judged where it lands (a throwaway home stands in for ~).
    @Test func aLinkToACredentialsFileUnderAnotherNameKeepsNoCopy() throws {
        let (_, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        let throwawayUserHome = URL(fileURLWithPath: ElfHome.resolvedPath(of: FileManager.default.temporaryDirectory))
            .appendingPathComponent("user-home-\(UUID().uuidString)", isDirectory: true)
        let grantedFolder = throwawayUserHome.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: grantedFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: throwawayUserHome) }
        let npmrcPath = throwawayUserHome.appendingPathComponent(".npmrc").path
        try Data("//registry.npmjs.org/:_authToken=oldS3cretToken\n".utf8).write(to: URL(fileURLWithPath: npmrcPath))
        let linkPath = grantedFolder.appendingPathComponent("notes.txt").path
        try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: npmrcPath)

        #expect(ElfChangeLog.keepsNoUndoCopy(ofPath: linkPath))
        let entry = try changeLog.recordWrite(path: linkPath, newText: "//registry.npmjs.org/:_authToken=newS3cretToken\n", origin: .hub, influencedBy: [])
        #expect(!entry.isUndoable)
        #expect(entry.previousContentSHA256 == nil && entry.newContentSHA256 == nil)
        #expect(!backupTexts(of: changeLog).joined().contains("S3cretToken"))
    }

    /// Renaming a file to a credentials file's name drops the copies kept of its earlier contents.
    @Test func renamingAFileToACredentialsNameDropsItsEarlierCopies() throws {
        let (_, changeLog, cleanUp) = try makeTemporaryHome()
        defer { cleanUp() }
        let firstWrite = try changeLog.recordWrite(path: "files/draft.txt", newText: "token=firstS3cret", origin: .hub, influencedBy: [])
        try changeLog.recordWrite(path: "files/draft.txt", newText: "token=secondS3cret", origin: .hub, influencedBy: [])
        #expect(backupTexts(of: changeLog).joined().contains("S3cret"))
        let rename = try changeLog.recordRename(from: "files/draft.txt", to: "files/.netrc", origin: .hub, influencedBy: [])
        #expect(!rename.isUndoable)
        #expect(!backupTexts(of: changeLog).joined().contains("S3cret"), "no copy of its earlier text is left")
        let rewrittenFirstWrite = try #require(changeLog.entries().first { $0.id == firstWrite.id })
        #expect(!rewrittenFirstWrite.isUndoable)
        #expect(rewrittenFirstWrite.newContentSHA256 == nil)
    }

    /// At launch, copies an older build kept of a credentials file are purged, and its entries say they can't be undone.
    @Test func copiesOfCredentialsFilesAreRemovedOnceAtLaunch() throws {
        // An Elfs folder of its own, so the launch sweep reads only this test's Elf.
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: elfsDirectory) }
        let home = ElfHome(directory: elfsDirectory.appendingPathComponent("juniper", isDirectory: true))
        try home.createIfNeeded()
        let changeLog = ElfChangeLog(home: home)
        // An older build's entry: the credentials file's text was backed up.
        try FileManager.default.createDirectory(at: changeLog.backupsDirectory, withIntermediateDirectories: true)
        let oldText = Data("machine example.com password olderS3cret".utf8)
        let oldSHA256 = ElfChangeLog.sha256(of: oldText)
        try oldText.write(to: changeLog.backupsDirectory.appendingPathComponent(oldSHA256))
        let olderEntry = ElfChangeLogEntry(
            id: UUID(), date: Date(), path: "files/.netrc", renamedToPath: nil, operation: .create, previousContentSHA256: nil,
            newContentSHA256: oldSHA256, origin: .hub, influencedBy: [], revertsEntryIdentifier: nil
        )
        let jsonEncoder = JSONEncoder()
        jsonEncoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: home.appDataDirectory, withIntermediateDirectories: true)
        try (String(decoding: try jsonEncoder.encode(olderEntry), as: UTF8.self) + "\n").write(to: changeLog.logFileURL, atomically: true, encoding: .utf8)
        let ordinaryEntry = try changeLog.recordWrite(path: "files/notes.md", newText: "keep me", origin: .hub, influencedBy: [])

        ElfChangeLog.purgeUndoCopiesOfCredentialsFiles(inElfsDirectory: elfsDirectory)
        #expect(!backupTexts(of: changeLog).joined().contains("olderS3cret"))
        #expect(backupTexts(of: changeLog).contains("keep me"), "other files keep their Undo")
        let purgedEntry = try #require(changeLog.entries().first { $0.id == olderEntry.id })
        #expect(!purgedEntry.isUndoable)
        #expect(changeLog.entries().first { $0.id == ordinaryEntry.id }?.isUndoable == true)
    }
}
