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
    }

    private func makeAttention(_ inputs: Inputs) -> ElfAttention {
        ElfAttention(
            tasksPublisher: inputs.tasks.eraseToAnyPublisher(),
            selectedElfIdentifierPublisher: inputs.selectedElfIdentifier.eraseToAnyPublisher(),
            initiallySelectedElfIdentifier: inputs.selectedElfIdentifier.value,
            isOnTheRoster: { inputs.roster.contains($0) }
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

    // MARK: Reports

    @Test func anotherElfsReportCountsAsUnreadUntilItsStreamIsViewed() {
        let inputs = Inputs()
        let attention = makeAttention(inputs)
        #expect(attention.recordReport(of: finishedTask(of: ElfManager.mainElfIdentifier)) == .toTheSelectedElf)
        #expect(attention.counts(forElf: ElfManager.mainElfIdentifier).total == 0, "the selected Elf's own report isn't unread")
        #expect(!attention.anyOtherElfNeedsAttention)

        #expect(attention.recordReport(of: finishedTask(of: "juniper")) == .unreadForAnElfNotSelected)
        #expect(attention.recordReport(of: finishedTask(of: "juniper", .failed)) == .unreadForAnElfNotSelected)
        #expect(attention.counts(forElf: "juniper") == ElfAttentionCounts(waitingApprovals: 0, waitingQuestions: 0, unreadReports: 2))
        #expect(attention.counts(forElf: "juniper").total == 2)
        #expect(attention.anyOtherElfNeedsAttention)

        // Selecting Juniper reads its reports; the main Elf, now the other one, has nothing waiting.
        inputs.selectedElfIdentifier.send("juniper")
        #expect(attention.counts(forElf: "juniper").total == 0)
        #expect(!attention.anyOtherElfNeedsAttention)
        #expect(attention.recordReport(of: finishedTask(of: "juniper")) == .toTheSelectedElf)
        #expect(attention.counts(forElf: "juniper").total == 0)
    }

    @Test func cardsAndQuestionsCountFromTheTasksAndClearWhenAnswered() throws {
        let inputs = Inputs()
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
        inputs.tasks.send([relaunchedTask])
        let attentionAfterRelaunch = makeAttention(inputs)
        #expect(attentionAfterRelaunch.counts(forElf: "juniper").waitingApprovals == 1)
        #expect(attentionAfterRelaunch.anyOtherElfNeedsAttention)
    }

    @Test func aDeletedElfsBadgesGo() throws {
        let inputs = Inputs()
        let attention = makeAttention(inputs)
        inputs.tasks.send([try parkedTask(of: "fern")])
        _ = attention.recordReport(of: finishedTask(of: "fern"))
        #expect(attention.counts(forElf: "fern").total == 2)
        inputs.roster.remove("fern")
        attention.elfWasDeleted(withIdentifier: "fern")
        #expect(attention.counts(forElf: "fern").total == 0)
        #expect(attention.countsByElfIdentifier["fern"] == nil)
        #expect(!attention.anyOtherElfNeedsAttention)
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
        let attention = ElfAttention(
            tasksPublisher: Just([]).eraseToAnyPublisher(),
            selectedElfIdentifierPublisher: selectedElfStore.$selectedElfIdentifier.eraseToAnyPublisher(),
            initiallySelectedElfIdentifier: selectedElfStore.selectedElfIdentifier,
            isOnTheRoster: selectedElfStore.isOnTheRoster
        )
        #expect(selectedElfStore.selectedElfIdentifier == ElfManager.mainElfIdentifier)

        let juniperTask = finishedTask(of: juniper.id)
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
