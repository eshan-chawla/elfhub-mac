//
//  ElfStreamLibraryTests.swift
//  elfhubTests
//
//  The streams of every Elf: each Elf's own store (its search never returns another's
//  unless asked), removing a stream with its folder, "Save chats" off writing nothing
//  and on writing again, a file from a newer elfhub kept as it is, and the safety mark
//  carried when a stream moves between disk and memory. Throwaway folders only.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfStreamLibraryTests {
    private func makeThrowawayFolder() throws -> URL {
        let throwawayFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ElfStreamLibraryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: throwawayFolderURL, withIntermediateDirectories: true)
        return throwawayFolderURL
    }

    private func filesInside(_ folderURL: URL) -> [String] {
        let enumerator = FileManager.default.enumerator(atPath: folderURL.path)
        var relativePaths: [String] = []
        while let relativePath = enumerator?.nextObject() as? String {
            relativePaths.append(relativePath)
        }
        return relativePaths
    }

    @Test func eachElfsSearchFindsOnlyItsOwnStreamUnlessAnotherIsAskedFor() async throws {
        let library = ElfStreamLibrary(streamsDirectoryURL: nil, savesChats: true)
        let researcherStore = try await library.store(forElf: "researcher")
        let mainStore = try await library.store(forElf: "main")
        try await researcherStore.append(StoredChatMessage(role: .user, text: "hotels in Porto", createdAt: Date(timeIntervalSince1970: 100)))
        try await mainStore.append(StoredChatMessage(role: .user, text: "hotels in Lisbon", createdAt: Date(timeIntervalSince1970: 200)))

        let researcherHits = await library.search(words: "hotels", elfIdentifiers: ["researcher"], limit: 10)
        #expect(researcherHits.map(\.elfIdentifier) == ["researcher"])

        let everyonesHits = await library.search(words: "hotels", elfIdentifiers: ["researcher", "main"], limit: 10)
        #expect(everyonesHits.map(\.elfIdentifier) == ["main", "researcher"], "newest first")
    }

    @Test func eachElfHasItsOwnStableConversationIdentifier() {
        #expect(ElfStreamLibrary.conversationIdentifier(forElf: "main") == ElfStreamLibrary.conversationIdentifier(forElf: "main"))
        #expect(ElfStreamLibrary.conversationIdentifier(forElf: "main") != ElfStreamLibrary.conversationIdentifier(forElf: "researcher"))
    }

    @Test func removingAStreamDeletesItsFolderAndALateStepNeverMakesItAgain() async throws {
        let streamsFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: streamsFolderURL) }
        let library = ElfStreamLibrary(streamsDirectoryURL: streamsFolderURL, savesChats: true)
        var roster: Set<String> = [ElfManager.mainElfIdentifier, "researcher"]
        library.isElfOnTheRoster = { roster.contains($0) }
        try await library.store(forElf: "researcher").append(StoredChatMessage(role: .user, text: "remember this"))
        let researcherFolderURL = streamsFolderURL.appendingPathComponent("researcher", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: researcherFolderURL.path))

        roster.remove("researcher")
        try await library.removeStream(forElf: "researcher")
        #expect(!FileManager.default.fileExists(atPath: researcherFolderURL.path))

        // A late step (the summarizer, the memory keeper, a reply's last write) is refused and makes no folder.
        await #expect(throws: ElfStreamLibraryError.self) {
            try await library.perform(onStreamOf: "researcher") { store in
                try await store.append(StoredChatMessage(role: .assistant, text: "a late summary read"))
            }
        }
        await #expect(throws: ElfStreamLibraryError.self) {
            _ = try await library.store(forElf: "researcher")
        }
        #expect(!FileManager.default.fileExists(atPath: researcherFolderURL.path))

        // A new Elf made later with the same identifier gets a stream of its own, empty.
        roster.insert("researcher")
        let newElfsStore = try await library.store(forElf: "researcher")
        #expect(try await newElfsStore.newestMessages(limit: 10).isEmpty)
    }

    /// Delete all clears a stream open on its file through its store, damaged copies set aside beside it included.
    @Test func deleteAllRemovesTheDamagedCopiesBesideAnOpenStream() async throws {
        let streamsFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: streamsFolderURL) }
        let library = ElfStreamLibrary(streamsDirectoryURL: streamsFolderURL, savesChats: true)
        try await library.store(forElf: "main").append(StoredChatMessage(role: .user, text: "hello"))
        let mainFolderURL = streamsFolderURL.appendingPathComponent("main", isDirectory: true)
        let damagedCopyURL = mainFolderURL.appendingPathComponent("stream.sqlite.damaged-2026-12-01-101010")
        try Data("an old history".utf8).write(to: damagedCopyURL)

        #expect(await library.clearEveryStream())

        #expect(!FileManager.default.fileExists(atPath: damagedCopyURL.path))
    }

    @Test func withSaveChatsOffNothingIsWritten() async throws {
        let streamsFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: streamsFolderURL) }
        let library = ElfStreamLibrary(streamsDirectoryURL: streamsFolderURL, savesChats: false)

        try await library.store(forElf: "main").append(StoredChatMessage(role: .user, text: "private words"))

        #expect(filesInside(streamsFolderURL).isEmpty)
        #expect(library.attachmentsDirectoryURL(forElf: "main") == nil)
        #expect(library.lessonsDirectoryURL(forElf: "main") == nil)
    }

    @Test func turningSaveChatsOffKeepsTheLoadedWindowInMemoryAndOnWritesToDiskAgain() async throws {
        let streamsFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: streamsFolderURL) }
        let library = ElfStreamLibrary(streamsDirectoryURL: streamsFolderURL, savesChats: true)
        try await library.store(forElf: "main").append(StoredChatMessage(role: .user, text: "before"))

        library.setSavesChats(false)
        let memoryStore = try await library.store(forElf: "main")
        #expect(try await memoryStore.newestMessages(limit: 10).map(\.message.text) == ["before"], "the window stays in view")
        try await memoryStore.append(StoredChatMessage(role: .user, text: "while off"))

        library.setSavesChats(true)
        try await library.store(forElf: "main").append(StoredChatMessage(role: .user, text: "after"))

        let laterLaunch = ElfStreamLibrary(streamsDirectoryURL: streamsFolderURL, savesChats: true)
        let textsOnDisk = try await laterLaunch.store(forElf: "main").newestMessages(limit: 10).map(\.message.text)
        #expect(textsOnDisk == ["before", "after"])
    }

    @Test func theSafetyMarkIsCarriedWhenAStreamMovesIntoMemory() async throws {
        let streamsFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: streamsFolderURL) }
        let library = ElfStreamLibrary(streamsDirectoryURL: streamsFolderURL, savesChats: true)
        let diskStore = try await library.store(forElf: "main")
        let question = try await diskStore.append(StoredChatMessage(role: .user, text: "read this page"))
        try await diskStore.markTurnReadOutsideContent(messageIdentifiers: [question.message.id], kinds: [.web])

        library.setSavesChats(false)
        let currentSession = try await library.store(forElf: "main").currentSession()

        #expect(currentSession.hasReadOutsideContent)
        #expect(currentSession.outsideContentKindsRead.contains(.web))
    }

    @Test func aStreamFromANewerElfhubIsLeftAsItIsAndKeptInMemory() async throws {
        let streamsFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: streamsFolderURL) }
        let mainFolderURL = streamsFolderURL.appendingPathComponent("main", isDirectory: true)
        try FileManager.default.createDirectory(at: mainFolderURL, withIntermediateDirectories: true)
        let databaseFileURL = mainFolderURL.appendingPathComponent("stream.sqlite")
        do {
            let database = try SQLiteDatabase(location: .file(databaseFileURL))
            try database.setUserVersion(ElfStreamSchema.currentVersion + 1)
        }
        let bytesBefore = try Data(contentsOf: databaseFileURL)
        let library = ElfStreamLibrary(streamsDirectoryURL: streamsFolderURL, savesChats: true)

        try await library.store(forElf: "main").append(StoredChatMessage(role: .user, text: "hello"))

        #expect(try Data(contentsOf: databaseFileURL) == bytesBefore)
        #expect(library.noticeByElfIdentifier["main"] == .keptInMemoryBecauseANewerElfhubMadeIt)
        #expect(library.attachmentsDirectoryURL(forElf: "main") == nil, "its files stay in memory too")
    }

    @Test func aRelaunchStartsANewSessionOnceWhenTheStreamOpens() async throws {
        let streamsFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: streamsFolderURL) }
        let firstLaunch = ElfStreamLibrary(streamsDirectoryURL: streamsFolderURL, savesChats: true)
        let firstStore = try await firstLaunch.store(forElf: "main")
        let question = try await firstStore.append(StoredChatMessage(role: .user, text: "read this page"))
        try await firstStore.markTurnReadOutsideContent(messageIdentifiers: [question.message.id], kinds: [.web])
        let firstSessionIdentifier = try await firstStore.currentSession().identifier

        let secondLaunch = ElfStreamLibrary(streamsDirectoryURL: streamsFolderURL, savesChats: true)
        let secondSession = try await secondLaunch.store(forElf: "main").currentSession()

        #expect(secondSession.identifier != firstSessionIdentifier)
        #expect(!secondSession.hasReadOutsideContent)
    }

    @Test func theToursTemporaryStoreIsInMemoryUnlistedAndStartsEmptyOnceDiscarded() async throws {
        let streamsFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: streamsFolderURL) }
        let library = ElfStreamLibrary(streamsDirectoryURL: streamsFolderURL, savesChats: true)

        let firstTourStore = try await library.temporaryStore()
        try await firstTourStore.append(StoredChatMessage(role: .user, text: "tulips on the tour"))
        try await library.perform(onStreamOf: ElfStreamLibrary.guidedTourStreamIdentifier) { store in
            try await store.append(StoredChatMessage(role: .assistant, text: "tulips are spring flowers"))
        }
        #expect(try await firstTourStore.newestMessages(limit: 10).count == 2)

        // Never on disk, never listed among the Elfs' streams, never found by a search of theirs.
        #expect(library.streamDirectoryURL(forElf: ElfStreamLibrary.guidedTourStreamIdentifier) == nil)
        let folderNames = (try? FileManager.default.contentsOfDirectory(atPath: streamsFolderURL.path)) ?? []
        #expect(folderNames.isEmpty)
        #expect(!library.everyStreamIdentifier().contains(ElfStreamLibrary.guidedTourStreamIdentifier))
        #expect(await library.search(words: "tulips", elfIdentifiers: [ElfManager.mainElfIdentifier], limit: 10).isEmpty)

        // Discarded (the tour ended or was left): the next tour's stream is a new, empty one.
        await library.discardTemporaryStore()
        let secondTourStore = try await library.temporaryStore()
        #expect(try await secondTourStore.newestMessages(limit: 10).isEmpty)
        #expect(try await library.perform(onStreamOf: ElfStreamLibrary.guidedTourStreamIdentifier) { store in
            try await store.newestMessages(limit: 10)
        }.isEmpty)
    }

    @Test func anElfIdentifierThatIsNotAPlainNameIsRefused() async {
        let library = ElfStreamLibrary(streamsDirectoryURL: nil, savesChats: true)
        await #expect(throws: ElfStreamLibraryError.self) {
            _ = try await library.store(forElf: "../escape")
        }
    }
}
