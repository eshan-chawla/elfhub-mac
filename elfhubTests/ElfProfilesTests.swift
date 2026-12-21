//
//  ElfProfilesTests.swift
//  elfhubTests
//
//  Every Elf is a profile the user picks by hand: names in a message never
//  route it to another Elf, switching waits while a turn runs, and deleting
//  the selected Elf selects the main Elf and removes its stream (closed first,
//  with no step let in meanwhile), and a late report of it is dropped rather
//  than making its stream again. A Shortcut with no Elf picked reaches the
//  selected Elf; one naming another Elf reports in that Elf's stream and
//  leaves the selection as it was.
//

import Combine
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfProfilesTests {
    @MainActor private struct IsolatedChatStorage {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-elf-profiles-tests-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "elfhub-elf-profiles-tests-\(UUID().uuidString)"

        var userDefaults: UserDefaults { UserDefaults(suiteName: userDefaultsSuiteName)! }

        func makeStore() -> ChatConversationStore {
            let chatConversationStore = ChatConversationStore(storageDirectoryURL: storageDirectoryURL, userDefaults: userDefaults)
            chatConversationStore.setSavingChatsEnabled(true)
            return chatConversationStore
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

    private static func storedRecords(ofElf elfIdentifier: String, in chatConversationStore: ChatConversationStore) async throws -> [ElfStreamMessageRecord] {
        try await chatConversationStore.streamLibrary.perform(onStreamOf: elfIdentifier) { store in
            try await store.newestMessages(limit: 50)
        }
    }

    // MARK: Names don't route

    @Test func anotherElfsNameTypedToTheMainElfIsTheMainElfsMessage() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        var typedTurnRequests: [TextChatViewModel.TypedTurnRequest] = []
        textChatViewModel.typedTurnResponderForTests = { typedTurnRequest in
            typedTurnRequests.append(typedTurnRequest)
            return Self.answer("Here are three hotels.")
        }
        #expect(textChatViewModel.selectedElfIdentifier == ElfManager.mainElfIdentifier)

        textChatViewModel.draft = "Researcher, find hotels"
        textChatViewModel.sendDraft()
        await Self.waitUntilNotResponding(textChatViewModel)

        #expect(typedTurnRequests.map(\.chosenElfIdentifier) == [ElfManager.mainElfIdentifier])
        #expect(typedTurnRequests.first?.text == "Researcher, find hotels", "the whole message, its name included, as ordinary text")
        #expect(textChatViewModel.selectedElfIdentifier == ElfManager.mainElfIdentifier)
        let mainConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: ElfManager.mainElfIdentifier)
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: mainConversationIdentifier)
        let mainRecords = try await Self.storedRecords(ofElf: ElfManager.mainElfIdentifier, in: chatConversationStore)
        #expect(mainRecords.first?.message.text == "Researcher, find hotels")
        #expect(CompanionManager.shared.answeringElf(forElfIdentifier: ElfManager.mainElfIdentifier) == nil, "the main Elf answers")
    }

    // MARK: Switching

    @Test func switchingIsRefusedWhileATurnRuns() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: isolatedChatStorage.makeStore())
        var releaseTheReply: CheckedContinuation<Void, Never>?
        textChatViewModel.typedTurnResponderForTests = { _ in
            await withCheckedContinuation { continuation in releaseTheReply = continuation }
            return Self.answer("Done.")
        }
        textChatViewModel.draft = "what's on my calendar?"
        textChatViewModel.sendDraft()
        for _ in 0..<300 where releaseTheReply == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(textChatViewModel.isResponding)

        #expect(textChatViewModel.selectElf(withIdentifier: "juniper") == .workIsRunning)
        #expect(textChatViewModel.selectedElfIdentifier == ElfManager.mainElfIdentifier)
        #expect(textChatViewModel.activeConversation.streamIdentifier == ElfManager.mainElfIdentifier)

        releaseTheReply?.resume()
        await Self.waitUntilNotResponding(textChatViewModel)
        #expect(textChatViewModel.selectElf(withIdentifier: "juniper") == nil)
        #expect(textChatViewModel.selectedElfIdentifier == "juniper")
        #expect(textChatViewModel.activeConversation.streamIdentifier == "juniper")
    }

    // MARK: Deleting the selected Elf

    @Test func deletingTheSelectedElfSelectsTheMainElfAndRemovesItsStream() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let elfsDirectory = isolatedChatStorage.storageDirectoryURL.appendingPathComponent("Elfs", isDirectory: true)
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        let juniper = try elfManager.createElf(identity: .init(name: "Juniper"))
        let selectedElfStore = SelectedElfStore(
            userDefaults: nil,
            elfExists: { elfIdentifier in elfManager.elf(withIdentifier: elfIdentifier) != nil }
        )
        let chatConversationStore = isolatedChatStorage.makeStore()
        let streamsDirectory = isolatedChatStorage.storageDirectoryURL
        let textChatViewModel = TextChatViewModel(
            companionManager: CompanionManager.shared,
            chatConversationStore: chatConversationStore,
            selectedElfStore: selectedElfStore
        )
        selectedElfStore.isWorkRunning = { textChatViewModel.isAnyTurnUnderWay }
        #expect(textChatViewModel.selectElf(withIdentifier: juniper.id) == nil)
        #expect(textChatViewModel.activeConversation.streamIdentifier == juniper.id)
        let juniperExchange = textChatViewModel.beginExchange(userText: "find hotels in Porto", inputSource: .typed, speakingElfIdentifier: juniper.id)
        textChatViewModel.completeExchange(juniperExchange, with: Self.answer("The Porto hotel list is ready."))
        let juniperConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: juniper.id)
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: juniperConversationIdentifier)
        let juniperStreamFolder = streamsDirectory.appendingPathComponent(juniper.id, isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: juniperStreamFolder.path))

        try elfManager.deleteElf(withIdentifier: juniper.id)
        let removal = Task { await textChatViewModel.removeStream(ofDeletedElfWithIdentifier: juniper.id) }
        // A step asked for while the stream is going is refused, never let in to open the store again.
        await Task.yield()
        let lateStepWasRefused: Bool
        do {
            try await chatConversationStore.streamLibrary.perform(onStreamOf: juniper.id) { _ in () }
            lateStepWasRefused = false
        } catch {
            lateStepWasRefused = (error as? ElfStreamLibraryError) == .streamIsBeingRemoved(juniper.id)
        }
        await removal.value

        #expect(lateStepWasRefused)
        #expect(selectedElfStore.selectedElfIdentifier == ElfManager.mainElfIdentifier)
        #expect(textChatViewModel.activeConversation.streamIdentifier == ElfManager.mainElfIdentifier)
        #expect(!FileManager.default.fileExists(atPath: juniperStreamFolder.path), "its database, attachments and lessons are gone")
        #expect(!chatConversationStore.streamLibrary.everyStreamIdentifier().contains(juniper.id))
        let searchHits = await chatConversationStore.streamLibrary.search(
            words: "Porto", elfIdentifiers: elfManager.elfs.map(\.id), limit: 10
        )
        #expect(searchHits.isEmpty, "search finds none of its messages")

        // A report of the deleted Elf arriving late is dropped: its stream isn't made again.
        var lateTask = ElfTask(elfIdentifier: juniper.id, instruction: "find hotels", originConversationIdentifier: juniperConversationIdentifier)
        lateTask.status = .done
        #expect(textChatViewModel.appendTaskReport("Juniper finished it.", for: lateTask) == nil)
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: juniperConversationIdentifier)
        #expect(!FileManager.default.fileExists(atPath: juniperStreamFolder.path))
    }

    /// Deleting an Elf with work running, end to end in CompanionManager's order: its background task is cancelled and
    /// forgotten, its badges and stream go, search finds nothing of it, the main Elf is selected, and a late step (the
    /// summarizer after a reply, the memory keeper's read) is refused rather than making its stream's folder again.
    @Test func deletingAnElfWithWorkRunningLeavesNothingALateStepCouldBringBack() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let elfsDirectory = isolatedChatStorage.storageDirectoryURL.appendingPathComponent("Elfs", isDirectory: true)
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        let juniper = try elfManager.createElf(identity: .init(name: "Juniper"))
        // The worker asks a question at once, so the task waits for an answer (work under way, with a badge).
        let workerProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("ask_user", ["question": "which month?"])]),
        ])
        let elfTaskScheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in workerProvider })
        let selectedElfStore = SelectedElfStore(
            userDefaults: nil,
            elfExists: { elfIdentifier in elfManager.elf(withIdentifier: elfIdentifier) != nil }
        )
        let elfAttention = ElfAttention(
            tasksPublisher: elfTaskScheduler.$tasks.eraseToAnyPublisher(),
            selectedElfIdentifierPublisher: selectedElfStore.$selectedElfIdentifier.eraseToAnyPublisher(),
            initiallySelectedElfIdentifier: selectedElfStore.selectedElfIdentifier,
            isOnTheRoster: { selectedElfStore.isOnTheRoster($0) },
            userDefaults: nil
        )
        let chatConversationStore = isolatedChatStorage.makeStore()
        let textChatViewModel = TextChatViewModel(
            companionManager: CompanionManager.shared,
            chatConversationStore: chatConversationStore,
            selectedElfStore: selectedElfStore
        )
        selectedElfStore.isWorkRunning = { textChatViewModel.isAnyTurnUnderWay }
        #expect(textChatViewModel.selectElf(withIdentifier: juniper.id) == nil)
        let juniperExchange = textChatViewModel.beginExchange(userText: "find hotels in Porto", inputSource: .typed, speakingElfIdentifier: juniper.id)
        textChatViewModel.completeExchange(juniperExchange, with: Self.answer("The Porto hotel list is ready."))
        let juniperConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: juniper.id)
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: juniperConversationIdentifier)
        let juniperTask = try elfTaskScheduler.enqueue(
            elfIdentifier: juniper.id,
            instruction: "compare the Porto hotels",
            originConversationIdentifier: juniperConversationIdentifier
        )
        for _ in 0..<300 where elfTaskScheduler.task(withIdentifier: juniperTask.id)?.status != .needsInput {
            try? await Task.sleep(for: .milliseconds(10))
        }
        selectedElfStore.select(ElfManager.mainElfIdentifier)
        #expect(elfAttention.counts(forElf: juniper.id).waitingQuestions == 1)
        selectedElfStore.select(juniper.id)

        // While a reply runs, deleting is refused (and its button disabled).
        let runningExchange = textChatViewModel.beginExchange(userText: "one more thing", inputSource: .typed, speakingElfIdentifier: juniper.id)
        await #expect(throws: (any Error).self) {
            try await CompanionManager.deleteElf(
                withIdentifier: juniper.id, elfTaskScheduler: elfTaskScheduler, elfManager: elfManager,
                selectedElfStore: selectedElfStore, elfAttention: elfAttention, textChatViewModel: textChatViewModel
            )
        }
        #expect(elfManager.elf(withIdentifier: juniper.id) != nil)
        textChatViewModel.completeExchange(runningExchange, with: Self.answer("Done."))
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: juniperConversationIdentifier)

        try await CompanionManager.deleteElf(
            withIdentifier: juniper.id, elfTaskScheduler: elfTaskScheduler, elfManager: elfManager,
            selectedElfStore: selectedElfStore, elfAttention: elfAttention, textChatViewModel: textChatViewModel
        )

        #expect(elfTaskScheduler.tasks.isEmpty, "its task was cancelled and forgotten")
        #expect(elfAttention.counts(forElf: juniper.id) == ElfAttentionCounts())
        #expect(selectedElfStore.selectedElfIdentifier == ElfManager.mainElfIdentifier)
        #expect(textChatViewModel.activeConversation.streamIdentifier == ElfManager.mainElfIdentifier)
        let juniperStreamFolder = isolatedChatStorage.storageDirectoryURL.appendingPathComponent(juniper.id, isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: juniperStreamFolder.path))
        let searchHits = await chatConversationStore.streamLibrary.search(words: "Porto", elfIdentifiers: [juniper.id], limit: 10)
        #expect(searchHits.isEmpty)

        // Late steps: a summarizer's read after the reply, the memory keeper's read, a history read.
        var lateSummarizerReadWasRefused = false
        do {
            _ = try await chatConversationStore.streamLibrary.perform(onStreamOf: juniper.id) { store in
                try await store.summary()
            }
        } catch {
            lateSummarizerReadWasRefused = true
        }
        #expect(lateSummarizerReadWasRefused)
        _ = await textChatViewModel.historyTurns(forConversationWithIdentifier: juniperConversationIdentifier, taskTitles: [:])
        #expect(!FileManager.default.fileExists(atPath: juniperStreamFolder.path), "no late step made its folder again")
    }

    // MARK: One role

    /// A long request to an Elf the user made goes to its model like the main Elf's, which decides with
    /// start_background_task; no code classifies the request and hands it off before the model sees it. (A turn
    /// can't run here without a model, so this reads the source: the classifier and its route are gone, and the
    /// only task CompanionManager starts itself is a kit repair.)
    @Test func aLongRequestToAUserMadeElfIsLeftToItsModel() throws {
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let appSourceDirectoryURL = repositoryRootURL.appendingPathComponent("elfhub", isDirectory: true)
        let appSourceFileURLs = try FileManager.default.contentsOfDirectory(at: appSourceDirectoryURL, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(!appSourceFileURLs.isEmpty)
        for appSourceFileURL in appSourceFileURLs {
            let sourceText = try String(contentsOf: appSourceFileURL, encoding: .utf8)
            #expect(!sourceText.contains("ElfTaskClassifier"), "\(appSourceFileURL.lastPathComponent)")
        }
        let companionManagerSource = try String(
            contentsOf: appSourceDirectoryURL.appendingPathComponent("CompanionManager.swift"), encoding: .utf8
        )
        #expect(!companionManagerSource.contains("turnResultIfHandedToBackgroundTask"))
        let tasksCompanionManagerStartsItself = companionManagerSource.components(separatedBy: "elfTaskScheduler.enqueue(").count - 1
        #expect(tasksCompanionManagerStartsItself == 1, "only the kit repair")
        #expect(companionManagerSource.contains("let repairTask = try? elfTaskScheduler.enqueue("))
    }

    // MARK: Shortcuts

    @Test func aShortcutReachesTheSelectedElfOrTheOneItNamesAndNeverChangesTheSelection() async throws {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: elfsDirectory) }
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        let juniper = try elfManager.createElf(identity: .init(name: "Juniper"))
        let researcher = try elfManager.createElf(identity: .init(name: "Researcher"))
        let selectedElfStore = SelectedElfStore(userDefaults: nil, elfExists: { elfManager.elf(withIdentifier: $0) != nil })
        selectedElfStore.select(juniper.id)
        let elfTaskScheduler = ElfTaskScheduler(
            elfManager: elfManager,
            languageModelProviderForWorker: { _ in ScriptedLanguageModelProvider(scriptedResponses: []) }
        )
        let elfScheduleRunner = ElfScheduleRunner(
            elfManager: elfManager,
            elfTaskScheduler: elfTaskScheduler,
            firing: NoScheduleFiring(),
            notificationPoster: RecordingNotificationPoster(),
            sleeper: { _ in }
        )
        var recordedBubbles: [ElfhubShortcutActions.ShortcutRunStartedBubble] = []
        let shortcutActions = ElfhubShortcutActions(
            elfManager: elfManager,
            elfTaskScheduler: elfTaskScheduler,
            elfScheduleRunner: elfScheduleRunner,
            readinessRefusal: { nil },
            whyBackgroundWorkCantStart: { _ in nil },
            selectedElfIdentifier: { selectedElfStore.selectedElfIdentifier },
            conversationIdentifierForShortcutRun: { workingElf in ElfStreamLibrary.conversationIdentifier(forElf: workingElf.id) },
            recordShortcutRunStarted: { startedBubble in recordedBubbles.append(startedBubble) }
        )

        _ = shortcutActions.startTask(elfIdentifier: nil, instruction: "tidy my notes")
        _ = shortcutActions.startTask(elfIdentifier: researcher.id, instruction: "find hotels in Porto")

        #expect(recordedBubbles.map(\.elfIdentifier) == [juniper.id, researcher.id])
        #expect(recordedBubbles.last?.conversationIdentifier == ElfStreamLibrary.conversationIdentifier(forElf: researcher.id))
        let researcherTask = try #require(elfTaskScheduler.tasks.first { $0.elfIdentifier == researcher.id })
        #expect(researcherTask.instructionCameFromAShortcut)
        #expect(researcherTask.influencedBy.contains(.sharedText))
        #expect(selectedElfStore.selectedElfIdentifier == juniper.id, "a Shortcut never changes the selection")
        await elfTaskScheduler.cancelAndForgetTasks(forElfIdentifier: juniper.id)
        await elfTaskScheduler.cancelAndForgetTasks(forElfIdentifier: researcher.id)
    }
}

@MainActor
private final class NoScheduleFiring: ElfScheduleFiring {
    func fire(_ schedule: ElfSchedule, dueAt: Date?, secondsLate: TimeInterval?) async -> ElfScheduleFiringResult {
        .taskStarted(taskIdentifier: UUID())
    }
}
