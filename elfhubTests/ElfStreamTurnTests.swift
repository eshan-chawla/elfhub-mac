//
//  ElfStreamTurnTests.swift
//  elfhubTests
//
//  A typed turn through the chat view model lands in the selected Elf's own
//  stream (question and reply, written to its store, nothing in another
//  Elf's), and a turn that read a page marks both its own messages and the
//  session in that store, so later turns of the session count it. A stream the
//  chat can't name counts as marked; Delete all chats empties every stream on
//  disk and in memory; Save chats switched off mid-turn writes nothing more;
//  and a turn's history comes from its own Elf's store, crossing a session
//  break only clean.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfStreamTurnTests {
    @MainActor private struct IsolatedChatStorage {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-stream-turn-tests-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "elfhub-stream-turn-tests-\(UUID().uuidString)"

        var userDefaults: UserDefaults { UserDefaults(suiteName: userDefaultsSuiteName)! }

        func makeStore() -> ChatConversationStore {
            ChatConversationStore(storageDirectoryURL: storageDirectoryURL, userDefaults: userDefaults)
        }

        func removeEverything() {
            try? FileManager.default.removeItem(at: storageDirectoryURL)
            userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        }
    }

    private static func answer(_ spokenText: String) -> CompanionTurnPipeline.TurnResult {
        CompanionTurnPipeline.TurnResult(
            spokenText: spokenText,
            consentCardIsPending: false,
            originalScreenshotJPEGData: nil,
            shownUserInk: nil,
            shownScreenGuidance: nil,
            shownNotepad: nil
        )
    }

    private static func waitUntilNotResponding(_ textChatViewModel: TextChatViewModel) async {
        for _ in 0..<300 where textChatViewModel.isResponding {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func storedRecords(
        ofElf elfIdentifier: String,
        in chatConversationStore: ChatConversationStore
    ) async throws -> [ElfStreamMessageRecord] {
        try await chatConversationStore.streamLibrary.perform(onStreamOf: elfIdentifier) { store in
            try await store.newestMessages(limit: 50)
        }
    }

    @Test func aTurnWritesItsQuestionAndReplyToTheSelectedElfsStream() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        textChatViewModel.typedTurnResponderForTests = { _ in Self.answer("TAP leaves at nine.") }

        // Typed with the main Elf selected: the whole send path, into the main Elf's store.
        textChatViewModel.draft = "find me a flight to Porto"
        textChatViewModel.sendDraft()
        await Self.waitUntilNotResponding(textChatViewModel)
        let mainConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: ElfManager.mainElfIdentifier)
        #expect(textChatViewModel.activeConversation.id == mainConversationIdentifier)
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: mainConversationIdentifier)

        let mainRecords = try await Self.storedRecords(ofElf: ElfManager.mainElfIdentifier, in: chatConversationStore)
        #expect(mainRecords.map(\.message.role) == [.user, .assistant])
        #expect(mainRecords.first?.message.text == "find me a flight to Porto")
        #expect(mainRecords.last?.message.text.contains("TAP leaves at nine.") == true)
        // Both in one session, and a plain turn is not marked.
        #expect(Set(mainRecords.map(\.sessionIdentifier)).count == 1)
        #expect(mainRecords.allSatisfy { !$0.turnReadOutsideContent })
        #expect(!(await textChatViewModel.currentSessionHasReadOutsideContent(inConversationWithIdentifier: mainConversationIdentifier)))
        #expect(try await Self.storedRecords(ofElf: "juniper", in: chatConversationStore).isEmpty)

        // A side Elf selected and answering: its own store, and the main Elf's gets nothing more.
        textChatViewModel.selectElf(withIdentifier: "juniper")
        let juniperExchange = textChatViewModel.beginExchange(userText: "and back on Sunday?", inputSource: .typed, speakingElfIdentifier: "juniper")
        textChatViewModel.completeExchange(juniperExchange, with: Self.answer("The 18:05 has seats."))
        let juniperConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: "juniper")
        #expect(juniperExchange.conversationIdentifier == juniperConversationIdentifier)
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: juniperConversationIdentifier)
        let juniperRecords = try await Self.storedRecords(ofElf: "juniper", in: chatConversationStore)
        #expect(juniperRecords.map(\.message.text.isEmpty) == [false, false])
        #expect(juniperRecords.first?.message.text == "and back on Sunday?")
        #expect(try await Self.storedRecords(ofElf: ElfManager.mainElfIdentifier, in: chatConversationStore).count == 2)
    }

    @Test func aTurnThatReadAPageMarksItsMessagesAndTheSession() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)

        // An earlier plain turn of the same session stays unmarked itself.
        textChatViewModel.typedTurnResponderForTests = { _ in Self.answer("Hello.") }
        textChatViewModel.draft = "hi"
        textChatViewModel.sendDraft()
        await Self.waitUntilNotResponding(textChatViewModel)

        // The turn reads a page while it runs, as the pipeline tells the chat when a tool reads outside content.
        textChatViewModel.typedTurnResponderForTests = { typedTurnRequest in
            textChatViewModel.markTurnReadOutsideContent(inConversationWithIdentifier: typedTurnRequest.conversationIdentifier, kinds: [.web])
            return Self.answer("The page says the museum opens at ten.")
        }
        textChatViewModel.draft = "when does the museum open?"
        textChatViewModel.sendDraft()
        await Self.waitUntilNotResponding(textChatViewModel)
        let mainConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: ElfManager.mainElfIdentifier)
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: mainConversationIdentifier)

        let mainRecords = try await Self.storedRecords(ofElf: ElfManager.mainElfIdentifier, in: chatConversationStore)
        #expect(mainRecords.map(\.message.text.isEmpty) == [false, false, false, false])
        let markedTexts = mainRecords.filter(\.turnReadOutsideContent).map(\.message.text)
        #expect(markedTexts.count == 2)
        #expect(markedTexts.first == "when does the museum open?")
        #expect(mainRecords.prefix(2).allSatisfy { !$0.turnReadOutsideContent })

        // The session is marked in the store itself, not only in the window on screen.
        let currentSession = try await chatConversationStore.streamLibrary.perform(onStreamOf: ElfManager.mainElfIdentifier) { store in
            try await store.currentSession()
        }
        #expect(currentSession.hasReadOutsideContent)
        #expect(currentSession.outsideContentKindsRead == [.web])
        #expect(await textChatViewModel.currentSessionHasReadOutsideContent(inConversationWithIdentifier: mainConversationIdentifier))
        // Only that Elf's session: another Elf's stays clean.
        textChatViewModel.selectElf(withIdentifier: "juniper")
        textChatViewModel.showMainChat()
        let juniperConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: "juniper")
        #expect(!(await textChatViewModel.currentSessionHasReadOutsideContent(inConversationWithIdentifier: juniperConversationIdentifier)))
    }

    private struct SafetyMarkWriteFailed: Error {}

    /// A mark whose write fails (a full disk, an I/O error) is never forgotten: the session stays marked until it
    /// changes, so a later turn can't read it as clean.
    @Test func aSafetyMarkThatFailsToWriteStillCountsUntilTheSessionChanges() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let mainConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: ElfManager.mainElfIdentifier)
        await textChatViewModel.waitForNewestPage(ofStreamWithIdentifier: ElfManager.mainElfIdentifier)
        #expect(!(await textChatViewModel.currentSessionHasReadOutsideContent(inConversationWithIdentifier: mainConversationIdentifier)))

        textChatViewModel.safetyMarkWriterForTests = { _, _, _ in throw SafetyMarkWriteFailed() }
        textChatViewModel.markTurnReadOutsideContent(inConversationWithIdentifier: mainConversationIdentifier, kinds: [.web])
        await chatConversationStore.streamLibrary.waitForQueuedSteps(ofElf: ElfManager.mainElfIdentifier)
        for _ in 0..<20 { await Task.yield() }

        let sessionInTheStore = try await chatConversationStore.streamLibrary.perform(onStreamOf: ElfManager.mainElfIdentifier) { store in
            try await store.currentSession()
        }
        #expect(!sessionInTheStore.hasReadOutsideContent, "the write failed")
        #expect(await textChatViewModel.currentSessionHasReadOutsideContent(inConversationWithIdentifier: mainConversationIdentifier))
        // Read again later (the newest page loaded anew), it still counts.
        await textChatViewModel.waitForNewestPage(ofStreamWithIdentifier: ElfManager.mainElfIdentifier)
        #expect(await textChatViewModel.currentSessionHasReadOutsideContent(inConversationWithIdentifier: mainConversationIdentifier))

        // A new session (a quiet break, a relaunch) starts clean.
        _ = try await chatConversationStore.streamLibrary.perform(onStreamOf: ElfManager.mainElfIdentifier) { store in
            try await store.startNewSessionAfterRelaunch()
        }
        #expect(!(await textChatViewModel.currentSessionHasReadOutsideContent(inConversationWithIdentifier: mainConversationIdentifier)))
    }

    // MARK: - A stream the chat can't name

    /// Gone counts as marked, never as clean: a conversation no stream answers to, or an Elf's stream let go mid-turn
    /// because the Elf left the roster.
    @Test func aStreamTheChatCantNameCountsAsMarked() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: isolatedChatStorage.makeStore())

        #expect(await textChatViewModel.currentSessionHasReadOutsideContent(inConversationWithIdentifier: UUID()))

        textChatViewModel.selectElf(withIdentifier: "juniper")
        let juniperConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: "juniper")
        #expect(!(await textChatViewModel.currentSessionHasReadOutsideContent(inConversationWithIdentifier: juniperConversationIdentifier)))
        textChatViewModel.forgetStreamsOfElfsThatAreGone(existingElfIdentifiers: [ElfManager.mainElfIdentifier])
        #expect(await textChatViewModel.currentSessionHasReadOutsideContent(inConversationWithIdentifier: juniperConversationIdentifier))
    }

    // MARK: - Delete all chats

    private static func writeFile(named fileName: String, inFolder folderURL: URL) throws {
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        try Data("kept on disk".utf8).write(to: folderURL.appendingPathComponent(fileName))
    }

    /// With "Save chats" off every store is an in-memory copy, but what an earlier launch saved is still on disk:
    /// Delete all removes it too, with the in-memory copies.
    @Test func deleteAllRemovesWhatsOnDiskWithSaveChatsOff() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        let savedQuestion = StoredChatMessage(role: .user, text: "saved before saving was turned off")
        _ = try await chatConversationStore.streamLibrary.perform(onStreamOf: ElfManager.mainElfIdentifier) { store in
            try await store.append(savedQuestion)
        }
        let mainStreamFolderURL = isolatedChatStorage.storageDirectoryURL.appendingPathComponent(ElfManager.mainElfIdentifier, isDirectory: true)
        try Self.writeFile(
            named: "photo.jpg",
            inFolder: mainStreamFolderURL.appendingPathComponent("Attachments/\(savedQuestion.id.uuidString)", isDirectory: true)
        )
        try Self.writeFile(
            named: "screenshot.jpg",
            inFolder: mainStreamFolderURL.appendingPathComponent("Lessons/\(UUID().uuidString)/\(UUID().uuidString)", isDirectory: true)
        )

        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        chatConversationStore.setSavingChatsEnabled(false)
        let offRecordedExchange = textChatViewModel.beginExchange(userText: "said while saving is off", inputSource: .typed)
        textChatViewModel.completeExchange(offRecordedExchange, with: Self.answer("Noted."))
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: offRecordedExchange.conversationIdentifier)
        #expect(FileManager.default.fileExists(atPath: mainStreamFolderURL.path))

        #expect(await textChatViewModel.clearEveryElfsHistory())

        #expect(!FileManager.default.fileExists(atPath: mainStreamFolderURL.path), "the saved stream, its files and lessons are gone")
        #expect(try await Self.storedRecords(ofElf: ElfManager.mainElfIdentifier, in: chatConversationStore).isEmpty, "and the copy in memory")
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: offRecordedExchange.conversationIdentifier)
        #expect(textChatViewModel.activeConversation.messages.isEmpty)
    }

    /// With "Save chats" off the stream is a copy in memory, but what an earlier launch saved is still on disk: a clear
    /// of older messages and a deleted message reach it too, so turning Save chats back on brings neither back.
    @Test func clearingOlderAndDeletingWithSaveChatsOffReachTheSavedStream() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        let oldQuestion = StoredChatMessage(role: .user, text: "an old saved question", createdAt: Date(timeIntervalSinceNow: -10 * 86_400))
        let questionToDelete = StoredChatMessage(role: .user, text: "a saved question to delete")
        let keptQuestion = StoredChatMessage(role: .user, text: "a kept question")
        _ = try await chatConversationStore.streamLibrary.perform(onStreamOf: ElfManager.mainElfIdentifier) { store in
            try await store.append(oldQuestion)
            try await store.append(questionToDelete)
            try await store.append(keptQuestion)
        }
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        await textChatViewModel.waitForNewestPage(ofStreamWithIdentifier: ElfManager.mainElfIdentifier)
        chatConversationStore.setSavingChatsEnabled(false)
        await chatConversationStore.streamLibrary.waitForQueuedSteps(ofElf: ElfManager.mainElfIdentifier)

        #expect(await textChatViewModel.clearHistory(ofElf: ElfManager.mainElfIdentifier, olderThan: Date(timeIntervalSinceNow: -86_400)))
        #expect(await textChatViewModel.deleteMessage(identifier: questionToDelete.id))

        chatConversationStore.setSavingChatsEnabled(true)
        let textsAfterSavingAgain = try await Self.storedRecords(ofElf: ElfManager.mainElfIdentifier, in: chatConversationStore).map(\.message.text)
        #expect(textsAfterSavingAgain == ["a kept question"])
        let nextLaunch = ElfStreamLibrary(streamsDirectoryURL: isolatedChatStorage.storageDirectoryURL, savesChats: true)
        let textsAtTheNextLaunch = try await nextLaunch.store(forElf: ElfManager.mainElfIdentifier).newestMessages(limit: 10).map(\.message.text)
        #expect(textsAtTheNextLaunch == ["a kept question"])
    }

    /// Clear all with "Save chats" off removes the Elf's saved stream on disk, with its files.
    @Test func clearingAllWithSaveChatsOffRemovesTheSavedStream() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        let savedQuestion = StoredChatMessage(role: .user, text: "saved before saving was turned off")
        _ = try await chatConversationStore.streamLibrary.perform(onStreamOf: ElfManager.mainElfIdentifier) { store in
            try await store.append(savedQuestion)
        }
        let mainStreamFolderURL = isolatedChatStorage.storageDirectoryURL.appendingPathComponent(ElfManager.mainElfIdentifier, isDirectory: true)
        try Self.writeFile(
            named: "photo.jpg",
            inFolder: mainStreamFolderURL.appendingPathComponent("Attachments/\(savedQuestion.id.uuidString)", isDirectory: true)
        )
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        await textChatViewModel.waitForNewestPage(ofStreamWithIdentifier: ElfManager.mainElfIdentifier)
        chatConversationStore.setSavingChatsEnabled(false)
        await chatConversationStore.streamLibrary.waitForQueuedSteps(ofElf: ElfManager.mainElfIdentifier)

        #expect(await textChatViewModel.clearHistory(ofElf: ElfManager.mainElfIdentifier, olderThan: nil))

        #expect(!FileManager.default.fileExists(atPath: mainStreamFolderURL.path), "the saved stream and its files are gone")
        chatConversationStore.setSavingChatsEnabled(true)
        #expect(try await Self.storedRecords(ofElf: ElfManager.mainElfIdentifier, in: chatConversationStore).isEmpty)
    }

    /// A folder under Streams whose Elf isn't on the roster (deleted in Finder, or an import gone wrong) is deleted
    /// too: Delete all leaves no chat behind.
    @Test func deleteAllRemovesStreamsOfElfsNotOnTheRoster() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let earlierLaunchStore = isolatedChatStorage.makeStore()
        earlierLaunchStore.setSavingChatsEnabled(true)
        let ghostQuestion = StoredChatMessage(role: .user, text: "asked an Elf that's gone")
        _ = try await earlierLaunchStore.streamLibrary.perform(onStreamOf: "ghost") { store in
            try await store.append(ghostQuestion)
        }
        let mainQuestion = StoredChatMessage(role: .user, text: "asked the main Elf")
        _ = try await earlierLaunchStore.streamLibrary.perform(onStreamOf: ElfManager.mainElfIdentifier) { store in
            try await store.append(mainQuestion)
        }
        let ghostStreamFolderURL = isolatedChatStorage.storageDirectoryURL.appendingPathComponent("ghost", isDirectory: true)
        try Self.writeFile(
            named: "notes.txt",
            inFolder: ghostStreamFolderURL.appendingPathComponent("Attachments/\(ghostQuestion.id.uuidString)", isDirectory: true)
        )
        #expect(!CompanionManager.shared.elfManager.elfs.contains { $0.id == "ghost" })

        // The next launch: "ghost" is no Elf of the roster and its stream isn't open.
        let chatConversationStore = isolatedChatStorage.makeStore()
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: textChatViewModel.activeConversation.id)

        #expect(await textChatViewModel.clearEveryElfsHistory())

        let ghostLeftovers = (try? FileManager.default.contentsOfDirectory(atPath: ghostStreamFolderURL.path)) ?? []
        #expect(ghostLeftovers.isEmpty, "nothing of the gone Elf's stream is left: \(ghostLeftovers)")
        #expect(try await Self.storedRecords(ofElf: ElfManager.mainElfIdentifier, in: chatConversationStore).isEmpty)
    }

    /// While a turn is under way, Delete all is refused (and its button disabled) rather than racing the turn's writes.
    @Test func deleteAllIsRefusedWhileATurnIsUnderWay() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let recordedExchange = textChatViewModel.beginExchange(userText: "still answering", inputSource: .typed)
        #expect(textChatViewModel.isAnyTurnUnderWay)
        #expect(!ChatHistorySettingsSection.mayDeleteAllChats(isAnyTurnUnderWay: textChatViewModel.isAnyTurnUnderWay))

        #expect(!(await textChatViewModel.clearEveryElfsHistory()))
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: recordedExchange.conversationIdentifier)
        #expect(try await Self.storedRecords(ofElf: ElfManager.mainElfIdentifier, in: chatConversationStore).count == 2)

        textChatViewModel.completeExchange(recordedExchange, with: Self.answer("Done."))
        #expect(!textChatViewModel.isAnyTurnUnderWay)
        #expect(ChatHistorySettingsSection.mayDeleteAllChats(isAnyTurnUnderWay: textChatViewModel.isAnyTurnUnderWay))
    }

    // MARK: - Save chats switched mid-turn

    /// The stream's database file and its write-ahead log, by name, with their bytes (a log that isn't there is empty:
    /// SQLite deletes an empty one when its connection closes, which writes nothing).
    private static func databaseFiles(inStreamFolder streamFolderURL: URL) throws -> [String: Data] {
        var dataByFileName: [String: Data] = [:]
        for fileName in ["stream.sqlite", "stream.sqlite-wal"] {
            let fileURL = streamFolderURL.appendingPathComponent(fileName)
            dataByFileName[fileName] = FileManager.default.fileExists(atPath: fileURL.path) ? try Data(contentsOf: fileURL) : Data()
        }
        return dataByFileName
    }

    private static func databaseFiles(_ dataByFileName: [String: Data], contain words: String) -> Bool {
        dataByFileName.values.contains { $0.range(of: Data(words.utf8)) != nil }
    }

    @Test func saveChatsSwitchedOffMidTurnWritesNothingMoreUntilItsBackOn() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let mainStreamFolderURL = isolatedChatStorage.storageDirectoryURL.appendingPathComponent(ElfManager.mainElfIdentifier, isDirectory: true)

        // The question is written; then saving goes off before the reply comes. Switching off settles the file (its
        // log folded in), so the comparison starts once the switch is done.
        let recordedExchange = textChatViewModel.beginExchange(userText: "what's the capital of Portugal?", inputSource: .typed)
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: recordedExchange.conversationIdentifier)
        chatConversationStore.setSavingChatsEnabled(false)
        await chatConversationStore.streamLibrary.waitForQueuedSteps(ofElf: ElfManager.mainElfIdentifier)
        let filesBeforeSwitchingOff = try Self.databaseFiles(inStreamFolder: mainStreamFolderURL)
        #expect(Self.databaseFiles(filesBeforeSwitchingOff, contain: "capital of Portugal"), "the question was written")

        let replyWhileOff = "Lisbon, said while saving is off"
        textChatViewModel.completeExchange(recordedExchange, with: Self.answer(replyWhileOff))
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: recordedExchange.conversationIdentifier)
        let filesWhileOff = try Self.databaseFiles(inStreamFolder: mainStreamFolderURL)
        #expect(filesWhileOff == filesBeforeSwitchingOff, "nothing more reached the database or its log while off")
        #expect(!Self.databaseFiles(filesWhileOff, contain: "Lisbon"))
        #expect(textChatViewModel.activeConversation.messages.last?.text.contains("Lisbon") == true, "the turn still ended on screen")

        // Back on: writing resumes on disk from then on (what was said while off isn't written).
        chatConversationStore.setSavingChatsEnabled(true)
        let laterExchange = textChatViewModel.beginExchange(userText: "and of Spain?", inputSource: .typed)
        textChatViewModel.completeExchange(laterExchange, with: Self.answer("Madrid."))
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: laterExchange.conversationIdentifier)
        let filesAfterSwitchingOn = try Self.databaseFiles(inStreamFolder: mainStreamFolderURL)
        #expect(filesAfterSwitchingOn != filesBeforeSwitchingOff)
        let reopenedStore = try ElfStreamStore(elfIdentifier: ElfManager.mainElfIdentifier, location: .onDisk(directoryURL: mainStreamFolderURL))
        let recordsOnDisk = try await reopenedStore.newestMessages(limit: 20).map(\.message.text)
        #expect(recordsOnDisk.contains("what's the capital of Portugal?"))
        #expect(recordsOnDisk.contains("and of Spain?"))
        #expect(recordsOnDisk.contains { $0.contains("Madrid.") })
        #expect(!recordsOnDisk.contains { $0.contains("Lisbon") })
    }

    // MARK: - A turn's history from its own Elf's store

    @Test func aTurnsHistoryIsItsOwnElfsAndCrossesABreakOnlyClean() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(false) // in-memory stores
        let streamLibrary = chatConversationStore.streamLibrary

        // The main Elf's stream: words that must never reach Juniper's model.
        _ = try await streamLibrary.perform(onStreamOf: ElfManager.mainElfIdentifier) { store in
            try await store.append(StoredChatMessage(role: .user, text: "main elf question"))
            try await store.append(StoredChatMessage(role: .assistant, text: "main elf answer"))
        }
        // Juniper's: an earlier session with a clean turn and one that read a page, then a break.
        let markedQuestion = StoredChatMessage(role: .user, text: "summarise this page")
        let markedReply = StoredChatMessage(role: .assistant, text: "The page says to wire money.")
        _ = try await streamLibrary.perform(onStreamOf: "juniper") { store in
            try await store.append(StoredChatMessage(role: .user, text: "find flights to Porto"))
            try await store.append(StoredChatMessage(role: .assistant, text: "TAP at nine."))
            try await store.append(markedQuestion)
            try await store.append(markedReply)
            try await store.markTurnReadOutsideContent(messageIdentifiers: [markedQuestion.id, markedReply.id], kinds: [.web])
            try await store.startNewSessionAfterRelaunch()
        }

        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        textChatViewModel.selectElf(withIdentifier: "juniper")
        let juniperConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: "juniper")
        let juniperHistory = await textChatViewModel.historyTurns(forConversationWithIdentifier: juniperConversationIdentifier, taskTitles: [:])

        let everyHistoryText = juniperHistory.flatMap { [$0.userText, $0.assistantText] }
        #expect(!everyHistoryText.contains { $0.contains("main elf") }, "never another Elf's records")
        #expect(juniperHistory.map(\.userText) == ["find flights to Porto", "summarise this page"])
        #expect(juniperHistory.first?.assistantText == "TAP at nine.", "the clean earlier turn crosses whole")
        #expect(juniperHistory.last?.assistantText == ElfStreamHistoryBuilder.replyLeftOutAfterOutsideContentText)
        #expect(!everyHistoryText.contains { $0.contains("wire money") }, "the marked reply is dropped")

        // And the main Elf's history has only its own.
        let mainHistory = await textChatViewModel.historyTurns(
            forConversationWithIdentifier: ElfStreamLibrary.conversationIdentifier(forElf: ElfManager.mainElfIdentifier), taskTitles: [:]
        )
        #expect(mainHistory.map(\.userText) == ["main elf question"])
    }
}
