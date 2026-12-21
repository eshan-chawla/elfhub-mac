//
//  ElfAttentionTests.swift
//  elfhubTests
//
//  What each Elf has waiting: its parked cards and questions count from its
//  tasks (again after a relaunch, and no longer once answered); a report that
//  comes while another Elf is selected lands in its own Elf's stream, counts
//  as unread there, isn't spoken and is notified without its words; selecting
//  that Elf reads it; deleting an Elf takes its badges away.
//

import Combine
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfAttentionTests {

    private final class Inputs {
        let tasks = CurrentValueSubject<[ElfTask], Never>([])
        let selectedElfIdentifier = CurrentValueSubject<String, Never>(ElfManager.mainElfIdentifier)
        var roster: Set<String> = [ElfManager.mainElfIdentifier, "juniper", "fern"]
        /// Suite-named defaults of their own, shared by an attention made again for a "relaunch".
        let userDefaultsSuiteName = "elfhub-elf-attention-tests-\(UUID().uuidString)"
        var userDefaults: UserDefaults { UserDefaults(suiteName: userDefaultsSuiteName)! }
        func removeDefaults() { UserDefaults(suiteName: userDefaultsSuiteName)?.removePersistentDomain(forName: userDefaultsSuiteName) }
    }

    private func makeAttention(_ inputs: Inputs) -> ElfAttention {
        ElfAttention(
            tasksPublisher: inputs.tasks.eraseToAnyPublisher(),
            selectedElfIdentifierPublisher: inputs.selectedElfIdentifier.eraseToAnyPublisher(),
            initiallySelectedElfIdentifier: inputs.selectedElfIdentifier.value,
            isOnTheRoster: { inputs.roster.contains($0) },
            userDefaults: inputs.userDefaults
        )
    }

    private func finishedTask(of elfIdentifier: String, _ status: ElfTaskStatus = .done) -> ElfTask {
        var finishedTask = ElfTask(elfIdentifier: elfIdentifier, instruction: "send the invoice to Sam")
        finishedTask.status = status
        finishedTask.result = ElfTaskResult(summary: "Sent the invoice to Sam.", filePaths: [])
        finishedTask.failureReason = "the mail server refused the invoice"
        return finishedTask
    }

    private func askingTask(of elfIdentifier: String) -> ElfTask {
        var askingTask = ElfTask(elfIdentifier: elfIdentifier, instruction: "book the Porto hotel")
        askingTask.status = .needsInput
        askingTask.pendingQuestion = "Delete the old booking first?"
        return askingTask
    }

    private func parkedTask(of elfIdentifier: String) throws -> ElfTask {
        var parkedTask = ElfTask(elfIdentifier: elfIdentifier, instruction: "post hello")
        parkedTask.status = .needsInput
        parkedTask.pendingEffectApproval = ElfEffectApprovalRequest(
            kind: TestLogEffect.kind,
            elfIdentifier: elfIdentifier,
            elfName: "Juniper",
            plainWords: "Post hello",
            exactPayload: "hello",
            structuredPayload: try ElfEffectStructuredPayload(encoding: TestLogEffect.Payload(message: "hello"), kind: TestLogEffect.kind),
            alwaysAllowOffer: nil,
            usersOwnWords: "post hello",
            outsideContentReadThisTurn: [],
            chatHasReadOutsideContent: false,
            conversationIdentifier: nil
        )
        return parkedTask
    }

    // MARK: Where a parked card shows

    /// A card parked by a task from before the upgrade (an old chat's identifier, which names no stream) or from the
    /// tour's stream shows in its Elf's own stream; one from an Elf's stream shows there.
    @Test func aParkedCardWhoseOriginNamesNoElfsStreamShowsInItsElfsStream() throws {
        let mainConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: ElfManager.mainElfIdentifier)
        let juniperConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: "juniper")
        let tourConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: ElfStreamLibrary.guidedTourStreamIdentifier)
        let streamIdentifierByConversationIdentifier = [
            mainConversationIdentifier: ElfManager.mainElfIdentifier,
            juniperConversationIdentifier: "juniper",
            tourConversationIdentifier: ElfStreamLibrary.guidedTourStreamIdentifier,
        ]
        var taskFromBeforeTheUpgrade = try parkedTask(of: "juniper")
        taskFromBeforeTheUpgrade.originConversationIdentifier = UUID()
        var taskFromTheTour = try parkedTask(of: ElfManager.mainElfIdentifier)
        taskFromTheTour.originConversationIdentifier = tourConversationIdentifier
        var taskFromJunipersStream = try parkedTask(of: "juniper")
        taskFromJunipersStream.originConversationIdentifier = juniperConversationIdentifier

        let cardOrigins = TextChatViewModel.cardOriginConversationIdentifiers(
            ofParkedTasks: [taskFromBeforeTheUpgrade, taskFromTheTour, taskFromJunipersStream],
            streamIdentifierForConversation: { streamIdentifierByConversationIdentifier[$0] }
        )
        #expect(cardOrigins[taskFromBeforeTheUpgrade.id] == nil)
        #expect(cardOrigins[taskFromTheTour.id] == nil)
        #expect(cardOrigins[taskFromJunipersStream.id] == juniperConversationIdentifier)

        let cardFromBeforeTheUpgrade = try #require(ElfEffectApprovalCard.parkedCard(for: taskFromBeforeTheUpgrade))
        #expect(cardFromBeforeTheUpgrade.isShown(
            inConversationWithIdentifier: juniperConversationIdentifier,
            conversationElfIdentifier: "juniper",
            taskOriginConversationIdentifier: cardOrigins[taskFromBeforeTheUpgrade.id]
        ))
        let cardFromTheTour = try #require(ElfEffectApprovalCard.parkedCard(for: taskFromTheTour))
        #expect(cardFromTheTour.isShown(
            inConversationWithIdentifier: mainConversationIdentifier,
            conversationElfIdentifier: nil,
            taskOriginConversationIdentifier: cardOrigins[taskFromTheTour.id]
        ))
    }

    // MARK: Reports

    @Test func anotherElfsReportCountsAsUnreadUntilItsStreamIsViewed() {
        let inputs = Inputs()
        defer { inputs.removeDefaults() }
        let attention = makeAttention(inputs)
        let mainReport = finishedTask(of: ElfManager.mainElfIdentifier)
        let juniperReport = finishedTask(of: "juniper")
        let juniperFailure = finishedTask(of: "juniper", .failed)
        let laterJuniperReport = finishedTask(of: "juniper")
        inputs.tasks.send([mainReport, juniperReport, juniperFailure, laterJuniperReport])
        #expect(attention.recordReport(of: mainReport) == .toTheSelectedElf)
        #expect(attention.counts(forElf: ElfManager.mainElfIdentifier).total == 0, "the selected Elf's own report isn't unread")
        #expect(!attention.anyOtherElfNeedsAttention)

        #expect(attention.recordReport(of: juniperReport) == .unreadForAnElfNotSelected)
        #expect(attention.recordReport(of: juniperFailure) == .unreadForAnElfNotSelected)
        #expect(attention.counts(forElf: "juniper") == ElfAttentionCounts(waitingApprovals: 0, waitingQuestions: 0, unreadReports: 2))
        #expect(attention.counts(forElf: "juniper").total == 2)
        #expect(attention.anyOtherElfNeedsAttention)

        // Selecting Juniper reads its reports; the main Elf, now the other one, has nothing waiting.
        inputs.selectedElfIdentifier.send("juniper")
        #expect(attention.counts(forElf: "juniper").total == 0)
        #expect(!attention.anyOtherElfNeedsAttention)
        #expect(attention.recordReport(of: laterJuniperReport) == .toTheSelectedElf)
        #expect(attention.counts(forElf: "juniper").total == 0)
    }

    @Test func cardsAndQuestionsCountFromTheTasksAndClearWhenAnswered() throws {
        let inputs = Inputs()
        defer { inputs.removeDefaults() }
        let attention = makeAttention(inputs)
        var juniperQuestion = askingTask(of: "juniper")
        let juniperCard = try parkedTask(of: "juniper")
        inputs.tasks.send([juniperQuestion, juniperCard, finishedTask(of: "fern")])
        #expect(attention.counts(forElf: "juniper") == ElfAttentionCounts(waitingApprovals: 1, waitingQuestions: 1, unreadReports: 0))
        #expect(attention.counts(forElf: "fern").total == 0, "a finished task isn't waiting")
        #expect(attention.anyOtherElfNeedsAttention)

        // Selecting Juniper doesn't answer them: they wait until answered.
        inputs.selectedElfIdentifier.send("juniper")
        #expect(attention.counts(forElf: "juniper").total == 2)
        #expect(!attention.anyOtherElfNeedsAttention, "the selected Elf's own waiting items aren't another's")

        juniperQuestion.status = .queued
        juniperQuestion.pendingQuestion = nil
        var answeredCard = juniperCard
        answeredCard.pendingEffectApproval = nil
        answeredCard.status = .queued
        inputs.tasks.send([juniperQuestion, answeredCard])
        #expect(attention.counts(forElf: "juniper").total == 0)
    }

    @Test func aParkedCardStillCountsAfterARelaunch() throws {
        let storedTaskData = try JSONEncoder().encode(try parkedTask(of: "juniper"))
        let relaunchedTask = try JSONDecoder().decode(ElfTask.self, from: storedTaskData)
        let inputs = Inputs()
        defer { inputs.removeDefaults() }
        inputs.tasks.send([relaunchedTask])
        let attentionAfterRelaunch = makeAttention(inputs)
        #expect(attentionAfterRelaunch.counts(forElf: "juniper").waitingApprovals == 1)
        #expect(attentionAfterRelaunch.anyOtherElfNeedsAttention)
    }

    @Test func aDeletedElfsBadgesGo() throws {
        let inputs = Inputs()
        defer { inputs.removeDefaults() }
        let attention = makeAttention(inputs)
        let fernReport = finishedTask(of: "fern")
        inputs.tasks.send([try parkedTask(of: "fern"), fernReport])
        _ = attention.recordReport(of: fernReport)
        #expect(attention.counts(forElf: "fern").total == 2)
        inputs.roster.remove("fern")
        attention.elfWasDeleted(withIdentifier: "fern")
        #expect(attention.counts(forElf: "fern").total == 0)
        #expect(attention.countsByElfIdentifier["fern"] == nil)
        #expect(!attention.anyOtherElfNeedsAttention)
    }

    @Test func anUnreadReportIsStillUnreadAfterARelaunchUntilViewed() {
        let inputs = Inputs()
        defer { inputs.removeDefaults() }
        let juniperReport = finishedTask(of: "juniper")
        inputs.tasks.send([juniperReport])
        let attentionBeforeRelaunch = makeAttention(inputs)
        #expect(attentionBeforeRelaunch.recordReport(of: juniperReport) == .unreadForAnElfNotSelected)
        #expect(juniperReport.reportedToUser == false, "the status block's own record is left as it was")

        // A relaunch: a new attention on the same defaults, the same tasks loaded.
        let attentionAfterRelaunch = makeAttention(inputs)
        #expect(attentionAfterRelaunch.counts(forElf: "juniper").unreadReports == 1)
        #expect(attentionAfterRelaunch.anyOtherElfNeedsAttention)

        // Viewing it reads it, for good.
        inputs.selectedElfIdentifier.send("juniper")
        #expect(attentionAfterRelaunch.counts(forElf: "juniper").total == 0)
        inputs.selectedElfIdentifier.send(ElfManager.mainElfIdentifier)
        #expect(makeAttention(inputs).counts(forElf: "juniper").total == 0)
        #expect(inputs.userDefaults.object(forKey: ElfAttention.unreadReportsUserDefaultsKey) == nil)
    }

    @Test func rememberedReportsAreKeptOnlyWhileTheirTaskAndTheirElfExist() {
        let inputs = Inputs()
        defer { inputs.removeDefaults() }
        let juniperReport = finishedTask(of: "juniper")
        let forgottenJuniperReport = finishedTask(of: "juniper")
        let fernReport = finishedTask(of: "fern")
        inputs.tasks.send([juniperReport, forgottenJuniperReport, fernReport])
        let attention = makeAttention(inputs)
        for reportedTask in [juniperReport, forgottenJuniperReport, fernReport] {
            _ = attention.recordReport(of: reportedTask)
        }
        #expect(attention.counts(forElf: "juniper").unreadReports == 2)

        // An old finished task is forgotten, and Fern goes off the roster (its folder removed by hand).
        inputs.roster.remove("fern")
        inputs.tasks.send([juniperReport, fernReport])
        let attentionAfterRelaunch = makeAttention(inputs)
        #expect(attentionAfterRelaunch.counts(forElf: "juniper").unreadReports == 1)
        #expect(attentionAfterRelaunch.counts(forElf: "fern").total == 0)
        let storedUnreadReports = inputs.userDefaults.dictionary(forKey: ElfAttention.unreadReportsUserDefaultsKey) as? [String: [String]]
        #expect(storedUnreadReports == ["juniper": [juniperReport.id.uuidString]])

        // Before the tasks load, nothing remembered is dropped.
        inputs.tasks.send([])
        _ = makeAttention(inputs)
        #expect((inputs.userDefaults.dictionary(forKey: ElfAttention.unreadReportsUserDefaultsKey) as? [String: [String]]) == storedUnreadReports)
    }

    @Test func deletingAnElfForgetsItsRememberedReports() {
        let inputs = Inputs()
        defer { inputs.removeDefaults() }
        let fernReport = finishedTask(of: "fern")
        inputs.tasks.send([fernReport])
        let attention = makeAttention(inputs)
        _ = attention.recordReport(of: fernReport)
        attention.elfWasDeleted(withIdentifier: "fern")
        #expect(inputs.userDefaults.object(forKey: ElfAttention.unreadReportsUserDefaultsKey) == nil)
    }

    // MARK: Notifications

    @Test func anotherElfsReportIsNotifiedWithoutItsWordsAndLeadsToItsMessage() throws {
        let reportMessageIdentifier = UUID()
        for reportStatus in [ElfTaskStatus.done, ElfTaskStatus.failed] {
            let reportedTask = finishedTask(of: "juniper", reportStatus)
            let notification = try #require(ElfNotificationPolicy.notification(
                forReportOfAnElfNotSelected: reportedTask, elfName: "Juniper", reportMessageIdentifier: reportMessageIdentifier
            ))
            #expect(notification.title.contains("Juniper"))
            for wordsThatCouldNameAnEffect in ["invoice", "Sam", "Sent", "mail server"] {
                #expect(!notification.title.contains(wordsThatCouldNameAnEffect))
                #expect(!notification.body.contains(wordsThatCouldNameAnEffect))
            }
            #expect(notification.route == .streamMessage(elfIdentifier: "juniper", messageIdentifier: reportMessageIdentifier))
        }

        let question = try #require(ElfNotificationPolicy.notification(
            forReportOfAnElfNotSelected: askingTask(of: "juniper"), elfName: "Juniper", reportMessageIdentifier: nil
        ))
        #expect(!question.body.contains("Delete"))
        #expect(!question.body.contains("booking"))
        #expect(question.route == .elfWork(elfIdentifier: "juniper"))
        // A parked card was notified when it parked.
        #expect(ElfNotificationPolicy.notification(
            forReportOfAnElfNotSelected: try parkedTask(of: "juniper"), elfName: "Juniper", reportMessageIdentifier: nil
        ) == nil)
    }

    @Test func aStreamMessageRouteSurvivesTheNotificationsUserInfo() {
        let streamMessageRoute = ElfNotificationRoute.streamMessage(elfIdentifier: "juniper", messageIdentifier: UUID())
        #expect(ElfNotificationRoute(userInfo: streamMessageRoute.userInfo) == streamMessageRoute)
        #expect(ElfNotificationRoute(userInfo: ["route": "streamMessage", "elfIdentifier": "juniper"]) == nil)
    }

    // MARK: Spoken only by the selected Elf

    @Test func aReportForAnElfNotSelectedIsNeverSpokenNorPutOnThePill() throws {
        let inputs = Inputs()
        defer { inputs.removeDefaults() }
        inputs.selectedElfIdentifier.send("fern")
        let attention = makeAttention(inputs)
        let juniperReport = finishedTask(of: "juniper")
        inputs.tasks.send([juniperReport])
        var askedWhetherToSpeak = false
        let presentation = ElfTaskReportPresentation.plan(
            for: juniperReport,
            elfName: "Juniper",
            attentionDelivery: attention.recordReport(of: juniperReport),
            reportMessageIdentifier: UUID(),
            isAppActive: true,
            selectedElfsDelivery: { askedWhetherToSpeak = true; return .speakNow }
        )
        #expect(!presentation.speaksNow)
        #expect(!presentation.showsPillLine)
        #expect(!askedWhetherToSpeak, "even with the user idle and spoken reports on")
        #expect(try #require(presentation.notification).body == ElfNotificationPolicy.reportOfAnElfNotSelectedNotificationBody)
        #expect(attention.counts(forElf: "juniper").unreadReports == 1)

        // The selected Elf's own report is spoken when the user is idle, as before.
        let fernReport = finishedTask(of: "fern")
        let fernPresentation = ElfTaskReportPresentation.plan(
            for: fernReport,
            elfName: "Fern",
            attentionDelivery: attention.recordReport(of: fernReport),
            reportMessageIdentifier: UUID(),
            isAppActive: true,
            selectedElfsDelivery: { .speakNow }
        )
        #expect(fernPresentation.speaksNow)
        #expect(fernPresentation.showsPillLine)
        #expect(fernPresentation.notification == nil, "an ordinary task's result isn't notified while elfhub is in front")
    }

    // MARK: After a relaunch

    /// Juniper's background card parked, and its stream's session had read a page; elfhub quits and opens again. The
    /// card still waits, still counts, and is still answered only by its buttons; Juniper's stream starts a new
    /// session with no mark, while the session before keeps its own.
    @Test func aParkedCardOfAnElfNotSelectedSurvivesARelaunchAndItsNewSessionIsUnmarked() async throws {
        let rootDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-elf-attention-relaunch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootDirectory) }
        let elfManager = ElfManager(elfsDirectory: rootDirectory.appendingPathComponent("Elfs", isDirectory: true), deletedFolderDisposal: .removePermanently)
        let juniper = try elfManager.createElf(identity: .init(name: "Juniper"))
        var juniperParkedTask = try parkedTask(of: juniper.id)
        juniperParkedTask.pendingQuestion = nil
        try ElfTaskStore(home: juniper.home).save(juniperParkedTask)
        let streamsDirectoryURL = rootDirectory.appendingPathComponent("Streams", isDirectory: true)

        // Before the quit: Juniper's session read a page.
        let streamLibraryBeforeQuit = ElfStreamLibrary(streamsDirectoryURL: streamsDirectoryURL, savesChats: true)
        let sessionBeforeQuit = try await streamLibraryBeforeQuit.perform(onStreamOf: juniper.id) { store in
            let pageQuestion = try await store.append(StoredChatMessage(role: .user, text: "what does this page say?"))
            try await store.markTurnReadOutsideContent(messageIdentifiers: [pageQuestion.message.id], kinds: [.web])
            let markedSession = try await store.currentSession()
            await store.close()
            return markedSession
        }
        #expect(sessionBeforeQuit.hasReadOutsideContent)

        // The relaunch.
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in nil })
        scheduler.loadTasksAndResumeInterruptedOnes()
        let reloadedTask = try #require(scheduler.task(withIdentifier: juniperParkedTask.id))
        #expect(reloadedTask.status == .needsInput)
        let reloadedRequest = try #require(reloadedTask.pendingEffectApproval)
        let parkedCard = ElfEffectApprovalCard(request: reloadedRequest, waitingTaskIdentifier: reloadedTask.id)
        for typedAnswer in ["yes", "allow", "always allow"] {
            #expect(ElfEffectApprovalTypedAnswer.cardAnswered(byTypedText: typedAnswer, visibleCards: [parkedCard]) == nil)
        }
        let selectedElfStore = SelectedElfStore(userDefaults: nil, elfExists: { elfManager.elf(withIdentifier: $0) != nil })
        let attention = ElfAttention(
            tasksPublisher: scheduler.$tasks.eraseToAnyPublisher(),
            selectedElfIdentifierPublisher: selectedElfStore.$selectedElfIdentifier.eraseToAnyPublisher(),
            initiallySelectedElfIdentifier: selectedElfStore.selectedElfIdentifier,
            isOnTheRoster: selectedElfStore.isOnTheRoster,
            userDefaults: nil
        )
        #expect(attention.counts(forElf: juniper.id).waitingApprovals == 1)
        #expect(attention.anyOtherElfNeedsAttention)

        let streamLibraryAfterRelaunch = ElfStreamLibrary(streamsDirectoryURL: streamsDirectoryURL, savesChats: true)
        let (sessionAfterRelaunch, earlierSessions) = try await streamLibraryAfterRelaunch.perform(onStreamOf: juniper.id) { store in
            (try await store.currentSession(), try await store.sessions(fromSequence: 0))
        }
        #expect(sessionAfterRelaunch.identifier != sessionBeforeQuit.identifier)
        #expect(!sessionAfterRelaunch.hasReadOutsideContent)
        #expect(sessionAfterRelaunch.outsideContentKindsRead.isEmpty)
        #expect(earlierSessions.first { $0.identifier == sessionBeforeQuit.identifier }?.hasReadOutsideContent == true)
        scheduler.cancel(taskIdentifier: juniperParkedTask.id)
    }

    // MARK: Its own stream

    @Test func aReportForAnElfNotSelectedLandsInItsOwnStream() async throws {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-elf-attention-tests-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "elfhub-elf-attention-tests-\(UUID().uuidString)"
        defer {
            try? FileManager.default.removeItem(at: storageDirectoryURL)
            UserDefaults(suiteName: userDefaultsSuiteName)?.removePersistentDomain(forName: userDefaultsSuiteName)
        }
        let elfManager = ElfManager(
            elfsDirectory: storageDirectoryURL.appendingPathComponent("Elfs", isDirectory: true), deletedFolderDisposal: .removePermanently
        )
        let juniper = try elfManager.createElf(identity: .init(name: "Juniper"))
        let selectedElfStore = SelectedElfStore(userDefaults: nil, elfExists: { elfManager.elf(withIdentifier: $0) != nil })
        let chatConversationStore = ChatConversationStore(
            storageDirectoryURL: storageDirectoryURL, userDefaults: UserDefaults(suiteName: userDefaultsSuiteName)!
        )
        chatConversationStore.setSavingChatsEnabled(true)
        let textChatViewModel = TextChatViewModel(
            companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore, selectedElfStore: selectedElfStore
        )
        let juniperTask = finishedTask(of: juniper.id)
        let attention = ElfAttention(
            tasksPublisher: Just([juniperTask]).eraseToAnyPublisher(),
            selectedElfIdentifierPublisher: selectedElfStore.$selectedElfIdentifier.eraseToAnyPublisher(),
            initiallySelectedElfIdentifier: selectedElfStore.selectedElfIdentifier,
            isOnTheRoster: selectedElfStore.isOnTheRoster,
            userDefaults: nil
        )
        #expect(selectedElfStore.selectedElfIdentifier == ElfManager.mainElfIdentifier)

        let appendedReport = try #require(textChatViewModel.appendTaskReport("Juniper finished it.", for: juniperTask))
        #expect(attention.recordReport(of: juniperTask) == .unreadForAnElfNotSelected)
        #expect(appendedReport.streamIdentifier == juniper.id)
        #expect(textChatViewModel.activeConversation.streamIdentifier == ElfManager.mainElfIdentifier, "the selection stays")
        #expect(!textChatViewModel.activeConversation.messages.contains { $0.text == "Juniper finished it." })
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: ElfStreamLibrary.conversationIdentifier(forElf: juniper.id))
        let juniperRecords = try await chatConversationStore.streamLibrary.perform(onStreamOf: juniper.id) { store in
            try await store.newestMessages(limit: 10)
        }
        #expect(juniperRecords.contains { $0.message.id == appendedReport.messageIdentifier })
        #expect(attention.counts(forElf: juniper.id).unreadReports == 1)

        // Selecting Juniper shows the report and reads it.
        #expect(textChatViewModel.selectElf(withIdentifier: juniper.id) == nil)
        #expect(attention.counts(forElf: juniper.id).total == 0)
    }
}
