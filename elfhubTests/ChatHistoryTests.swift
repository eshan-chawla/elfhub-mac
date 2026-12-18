//
//  ChatHistoryTests.swift
//  elfhubTests
//
//  Conversation history covers voice turns as well as typed ones, and —
//  only when the user turns it on — keeps the screenshot each turn sent.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ChatHistoryTests {

    /// A throwaway folder and settings domain, so tests never touch the
    /// user's real chats or preferences.
    @MainActor private struct IsolatedChatStorage {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-chat-history-tests-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "elfhub-chat-history-tests-\(UUID().uuidString)"

        var userDefaults: UserDefaults { UserDefaults(suiteName: userDefaultsSuiteName)! }

        func makeStore() -> ChatConversationStore {
            ChatConversationStore(storageDirectoryURL: storageDirectoryURL, userDefaults: userDefaults)
        }

        func removeEverything() {
            try? FileManager.default.removeItem(at: storageDirectoryURL)
            userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        }
    }

    private let sampleJPEGData = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0xFF, 0xD9])

    private func makeConversationWithOneExchange() -> (conversation: ChatConversation, userMessageIdentifier: UUID) {
        var conversation = ChatConversation()
        let exchangeIdentifiers = conversation.appendExchange(userText: "what's this?", inputSource: .spoken)
        conversation.messages[1].text = "a settings window"
        return (conversation, exchangeIdentifiers.userMessageIdentifier)
    }

    // MARK: - Messages

    @Test func messagesSavedBeforeVoiceAndScreenshotsStillLoad() throws {
        let legacyMessageJSON = """
        {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","role":"user","text":"hi","createdAt":"2026-10-31T10:00:00Z","isError":false}
        """
        let decodedMessage = try ChatConversationStore.makeJSONDecoder()
            .decode(StoredChatMessage.self, from: Data(legacyMessageJSON.utf8))
        #expect(decodedMessage.inputSource == .typed)
        #expect(decodedMessage.screenshotFileName == nil)
    }

    @Test func aChatThatReadOutsideContentKeepsSayingSoAcrossSavesAndRelaunches() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        // Chats saved before the mark existed read as clean.
        let savedChatJSON = #"{"id":"6B1C5A3E-0000-4000-8000-000000000002","title":"Hi","createdAt":0,"updatedAt":0,"messages":[]}"#
        #expect(!(try JSONDecoder().decode(ChatConversation.self, from: Data(savedChatJSON.utf8))).hasReadOutsideContent)

        let chatStore = isolatedChatStorage.makeStore()
        var (conversationThatReadAPage, _) = makeConversationWithOneExchange()
        let (otherConversation, _) = makeConversationWithOneExchange()
        chatStore.save(conversationThatReadAPage)
        chatStore.save(otherConversation)
        chatStore.markReadOutsideContent(conversationIdentifier: conversationThatReadAPage.id)
        chatStore.markReadOutsideContent(conversationIdentifier: UUID())
        #expect(chatStore.conversation(withIdentifier: conversationThatReadAPage.id)?.hasReadOutsideContent == true)

        // The chat window's copy from before the mark, saved again, keeps it.
        conversationThatReadAPage.appendExchange(userText: "and this?", inputSource: .typed)
        chatStore.save(conversationThatReadAPage)
        #expect(chatStore.conversation(withIdentifier: conversationThatReadAPage.id)?.hasReadOutsideContent == true)

        let reloadedChatStore = isolatedChatStorage.makeStore()
        #expect(reloadedChatStore.conversation(withIdentifier: conversationThatReadAPage.id)?.hasReadOutsideContent == true)
        #expect(reloadedChatStore.conversation(withIdentifier: conversationThatReadAPage.id)?.messages.count == 4)
        #expect(reloadedChatStore.conversation(withIdentifier: otherConversation.id)?.hasReadOutsideContent == false)
    }

    @Test func aChatKeepsWhichKindsOfOutsideContentItRead() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatStore = isolatedChatStorage.makeStore()
        var (conversationThatReadThePage, _) = makeConversationWithOneExchange()
        chatStore.save(conversationThatReadThePage)
        chatStore.markReadOutsideContent(conversationIdentifier: conversationThatReadThePage.id, kinds: [.web])
        chatStore.markReadOutsideContent(conversationIdentifier: conversationThatReadThePage.id, kinds: [.screen])
        #expect(chatStore.conversation(withIdentifier: conversationThatReadThePage.id)?.outsideContentKindsRead == [.web, .screen])
        // The chat window's older copy, saved again, keeps them.
        conversationThatReadThePage.appendExchange(userText: "and this?", inputSource: .typed)
        chatStore.save(conversationThatReadThePage)
        let reloadedChatStore = isolatedChatStorage.makeStore()
        let reloadedConversation = try #require(reloadedChatStore.conversation(withIdentifier: conversationThatReadThePage.id))
        #expect(reloadedConversation.hasReadOutsideContent)
        #expect(reloadedConversation.outsideContentKindsRead == [.web, .screen])
        // An unknown kind from a later build still counts, as a file.
        let laterChatJSON = #"{"id":"6B1C5A3E-0000-4000-8000-000000000003","title":"Hi","createdAt":0,"updatedAt":0,"messages":[],"hasReadOutsideContent":true,"outsideContentKindsRead":["web","somethingNewer"]}"#
        #expect(try JSONDecoder().decode(ChatConversation.self, from: Data(laterChatJSON.utf8)).outsideContentKindsRead == [.web, .file])
    }

    @Test func oldChatsDecodeWithoutFileChanges() throws {
        let savedMessageJSON = #"{"id":"6B1C5A3E-0000-4000-8000-000000000001","role":"assistant","text":"hi","createdAt":0}"#
        let decodedMessage = try JSONDecoder().decode(StoredChatMessage.self, from: Data(savedMessageJSON.utf8))
        #expect(decodedMessage.fileChanges.isEmpty)
    }

    @Test func fileChangesRoundTripAndCanBeMarkedUndone() throws {
        var conversation = ChatConversation()
        let exchangeIdentifiers = conversation.appendExchange(userText: "note that I prefer metric", inputSource: .typed)
        let savedFileChange = SavedElfFileChange(changeEntryIdentifier: UUID(), elfIdentifier: "main", note: "saved user.md")
        conversation.recordFileChanges([savedFileChange], assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier)
        conversation.markFileChangeUndone(changeEntryIdentifier: savedFileChange.changeEntryIdentifier)

        let decodedConversation = try JSONDecoder().decode(ChatConversation.self, from: JSONEncoder().encode(conversation))
        let replyFileChanges = decodedConversation.messages.last?.fileChanges
        #expect(replyFileChanges?.map(\.note) == ["saved user.md"])
        #expect(replyFileChanges?.first?.isUndone == true)
    }

    @Test func aFileChangeRecordedTwiceShowsOnce() {
        var conversation = ChatConversation()
        let exchangeIdentifiers = conversation.appendExchange(userText: "note it", inputSource: .typed)
        let savedFileChange = SavedElfFileChange(changeEntryIdentifier: UUID(), elfIdentifier: "main", note: "saved files/a.md")
        conversation.recordFileChanges([savedFileChange], assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier)
        conversation.recordFileChanges([savedFileChange], assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier)
        #expect(conversation.messages.last?.fileChanges.count == 1)
    }

    @Test func kitActivitiesAreKeptWithTheReplyUpdatedInPlaceAndClosedWhenItEnds() throws {
        var conversation = ChatConversation()
        let exchangeIdentifiers = conversation.appendExchange(userText: "what invitations are pending?", inputSource: .typed)
        var kitActivity = SavedKitActivity(purpose: .run, title: "linkedin/pending-invitations", kindName: "Web page")
        conversation.recordKitActivity(kitActivity, assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier)
        kitActivity.addProgressLine("opening the page")
        conversation.recordKitActivity(kitActivity, assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier)
        let stillRunning = SavedKitActivity(purpose: .inspect, title: "www.linkedin.com")
        conversation.recordKitActivity(stillRunning, assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier)
        kitActivity.finish(.done, result: "[\"Ada Lovelace\"]")
        conversation.recordKitActivity(kitActivity, assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier)
        conversation.closeRunningKitActivities(assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier, wasStoppedByUser: true, at: Date())

        let decodedConversation = try JSONDecoder().decode(ChatConversation.self, from: JSONEncoder().encode(conversation))
        let replyActivities = try #require(decodedConversation.messages.last?.kitActivities)
        #expect(replyActivities.map(\.title) == ["linkedin/pending-invitations", "www.linkedin.com"])
        #expect(replyActivities[0].status == .done)
        #expect(replyActivities[0].progressLines == ["opening the page"])
        #expect(replyActivities[0].resultPreview == "[\"Ada Lovelace\"]")
        #expect(replyActivities[1].status == .stopped)
        #expect(replyActivities[1].finishedAt != nil)

        let savedMessageJSON = #"{"id":"6B1C5A3E-0000-4000-8000-000000000001","role":"assistant","text":"hi","createdAt":0}"#
        #expect(try JSONDecoder().decode(StoredChatMessage.self, from: Data(savedMessageJSON.utf8)).kitActivities.isEmpty)
        // A damaged list is dropped, never the message.
        let damagedMessageJSON = #"{"id":"6B1C5A3E-0000-4000-8000-000000000001","role":"assistant","text":"hi","createdAt":0,"kitActivities":"oops"}"#
        #expect(try JSONDecoder().decode(StoredChatMessage.self, from: Data(damagedMessageJSON.utf8)).kitActivities.isEmpty)
    }

    @Test func aKitActivityKeepsItsLatestProgressLinesAndAShortResult() {
        var kitActivity = SavedKitActivity(purpose: .run, title: "tools/greet")
        for lineNumber in 1...20 { kitActivity.addProgressLine("step \(lineNumber)") }
        kitActivity.addProgressLine("step 20")
        #expect(kitActivity.progressLines.count == SavedKitActivity.maximumProgressLines)
        #expect(kitActivity.progressLines.last == "step 20")
        kitActivity.finish(.failed, result: String(repeating: "y", count: 2_000))
        #expect(kitActivity.resultPreview.count == SavedKitActivity.maximumResultPreviewCharacters)
        #expect(KitActivityWording.statusWords(for: kitActivity) == "Didn't work")
        kitActivity.wasHandedToScreenAgent = true
        kitActivity.status = .done
        #expect(KitActivityWording.statusWords(for: kitActivity) == "Done by the screen agent")
    }

    @Test func aTaskIsReportedByItsTitleOrTheFirstLineOfItsInstructionNeverItsCode() throws {
        let repairTask = ElfTask(
            elfIdentifier: "main",
            instruction: "Repair the kit command linkedin/list.\nIts run.js now:\n<<<\nawait elfhub.sleep(2500);\n>>>",
            kitRepairCommand: "linkedin/list",
            title: "fix the LinkedIn kit's “list pending invitations”"
        )
        let report = ElfTaskReportText.report(for: repairTask, elfName: "Alfred")
        #expect(report == "Alfred is working on “fix the LinkedIn kit's “list pending invitations””.")
        #expect(!report.contains("elfhub.sleep"))
        let untitledTask = ElfTask(elfIdentifier: "main", instruction: "Find flights\nwith these details: …")
        #expect(untitledTask.displayTitle == "Find flights")
        let roundTripped = try JSONDecoder().decode(ElfTask.self, from: JSONEncoder().encode(repairTask))
        #expect(roundTripped.title == repairTask.title)
        #expect(roundTripped.kitRepairCommand == "linkedin/list")
    }

    @Test func oldChatsDecodeAsMain() throws {
        let savedMessageJSON = #"{"id":"6B1C5A3E-0000-4000-8000-000000000002","role":"assistant","text":"hi","createdAt":0}"#
        let decodedMessage = try JSONDecoder().decode(StoredChatMessage.self, from: Data(savedMessageJSON.utf8))
        #expect(decodedMessage.speakingElfIdentifier == nil)
    }

    @Test func aRepliesSpeakerRoundTripsAndReachesTheModelsHistory() throws {
        var conversation = ChatConversation()
        let exchangeIdentifiers = conversation.appendExchange(userText: "Juniper, what's this?", inputSource: .typed)
        conversation.setText("a button.", ofMessageWithIdentifier: exchangeIdentifiers.assistantMessageIdentifier)
        conversation.recordSpeakingElf("juniper", assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier)
        let decodedConversation = try JSONDecoder().decode(ChatConversation.self, from: JSONEncoder().encode(conversation))
        #expect(decodedConversation.messages.last?.speakingElfIdentifier == "juniper")
        let historyTurns = decodedConversation.historyTurns(maximumTurnCount: 10, elfNameForIdentifier: { $0 == "juniper" ? "Juniper" : nil })
        #expect(historyTurns.first?.speakingElfName == "Juniper")
    }

    @Test func switchingChatsKeepsAStoppedTurnOutOfTheNewChatsHistory() {
        let firstConversationExchange = LanguageModelHistoryTurn(userText: "open Notes", assistantText: "open")
        let secondConversationExchange = LanguageModelHistoryTurn(userText: "open Mail", assistantText: "open")
        let stoppedScreenExchange = LanguageModelHistoryTurn(
            userText: "save the note", assistantText: "(on the screen you did: click Save)"
        )
        var mainHistory = CompanionTurnPipeline.MainConversationHistory()
        mainHistory.replace(with: [firstConversationExchange])
        let historyAtTurnStart = mainHistory

        mainHistory.replace(with: [secondConversationExchange])
        mainHistory.append(stoppedScreenExchange, matching: historyAtTurnStart.identifier)

        #expect(historyAtTurnStart.turns.map(\.userText) == ["open Notes"])
        #expect(mainHistory.turns.map(\.userText) == ["open Mail"])
        let activeHistoryIdentifier = mainHistory.identifier
        mainHistory.append(stoppedScreenExchange, matching: activeHistoryIdentifier)
        #expect(mainHistory.turns.map(\.userText) == ["open Mail", "save the note"])

        mainHistory.replace(with: [])
        mainHistory.append(stoppedScreenExchange, matching: activeHistoryIdentifier)
        #expect(mainHistory.turns.isEmpty)
    }

    @Test func aReopenedChatsHistoryKeepsWhatWasDoneOnTheScreen() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        var conversation = ChatConversation()

        let completedExchangeIdentifiers = conversation.appendExchange(userText: "save the page", inputSource: .typed)
        conversation.setText("done.", ofMessageWithIdentifier: completedExchangeIdentifiers.assistantMessageIdentifier)
        conversation.recordScreenStep("click “Save”", assistantMessageIdentifier: completedExchangeIdentifiers.assistantMessageIdentifier)

        let stoppedExchangeIdentifiers = conversation.appendExchange(userText: "delete the old page", inputSource: .typed)
        conversation.recordScreenStep("click “Delete”", assistantMessageIdentifier: stoppedExchangeIdentifiers.assistantMessageIdentifier)
        conversation.markStoppedByUser(assistantMessageIdentifier: stoppedExchangeIdentifiers.assistantMessageIdentifier)

        let unactedExchangeIdentifiers = conversation.appendExchange(userText: "find another page", inputSource: .typed)
        conversation.markStoppedByUser(assistantMessageIdentifier: unactedExchangeIdentifiers.assistantMessageIdentifier)
        isolatedChatStorage.makeStore().save(conversation)

        let reopened = try #require(isolatedChatStorage.makeStore().conversation(withIdentifier: conversation.id))
        let historyTurns = reopened.historyTurns(maximumTurnCount: 10)
        #expect(historyTurns.map(\.assistantText) == [
            "done.\n\n(on the screen you did: click “Save”)",
            "(the user stopped this before you answered.)\n\n(on the screen you did: click “Delete”)",
        ])
    }

    @Test func thePickerOverridesTheRouterAndResetsAfterSending() {
        var chatComposerElfSelection = ChatComposerElfSelection()
        #expect(chatComposerElfSelection.takeElfIdentifierForSending() == nil)
        chatComposerElfSelection.chosenElfIdentifier = "juniper"
        #expect(chatComposerElfSelection.takeElfIdentifierForSending() == "juniper")
        #expect(chatComposerElfSelection.chosenElfIdentifier == nil)
    }

    @Test func aSideElfsReplyIsMarkedFromTheStart() {
        var conversation = ChatConversation()
        let exchangeIdentifiers = conversation.appendExchange(userText: "Juniper, what's this?", inputSource: .typed, speakingElfIdentifier: "juniper")
        #expect(conversation.messages.first { $0.id == exchangeIdentifiers.assistantMessageIdentifier }?.speakingElfIdentifier == "juniper")
        let mainExchangeIdentifiers = conversation.appendExchange(userText: "thanks", inputSource: .typed, speakingElfIdentifier: ElfManager.mainElfIdentifier)
        #expect(conversation.messages.first { $0.id == mainExchangeIdentifiers.assistantMessageIdentifier }?.speakingElfIdentifier == nil)
    }

    @Test func appendingAnExchangeAddsTheQuestionAndAnEmptyReply() {
        var conversation = ChatConversation()
        let exchangeIdentifiers = conversation.appendExchange(userText: "open my downloads", inputSource: .spoken)

        #expect(conversation.title == "open my downloads")
        #expect(conversation.messages.map(\.role) == [.user, .assistant])
        #expect(conversation.messages[0].inputSource == .spoken)
        #expect(conversation.messages[0].id == exchangeIdentifiers.userMessageIdentifier)
        #expect(conversation.messages[1].id == exchangeIdentifiers.assistantMessageIdentifier)
        #expect(conversation.messages[1].text.isEmpty)

        // The title comes from the first question only.
        conversation.appendExchange(userText: "and sort by date", inputSource: .typed)
        #expect(conversation.title == "open my downloads")
        #expect(conversation.messages[2].inputSource == .typed)
    }

    @Test func settingReplyTextOnlyTouchesThatMessage() {
        var conversation = ChatConversation()
        let exchangeIdentifiers = conversation.appendExchange(userText: "hi", inputSource: .typed)
        conversation.setText("hello!", ofMessageWithIdentifier: exchangeIdentifiers.assistantMessageIdentifier)
        conversation.setText("ignored", ofMessageWithIdentifier: UUID())
        #expect(conversation.messages.map(\.text) == ["hi", "hello!"])
    }

    @Test func voiceTurnAfterAQuietHalfHourStartsANewConversation() {
        let emptyConversation = ChatConversation()
        #expect(!emptyConversation.shouldStartNewConversation(forVoiceTurnAt: Date()))

        let lastMessageDate = Date(timeIntervalSince1970: 1_000_000)
        let conversation = ChatConversation(messages: [
            StoredChatMessage(role: .user, text: "hi", createdAt: lastMessageDate),
        ])
        #expect(!conversation.shouldStartNewConversation(forVoiceTurnAt: lastMessageDate.addingTimeInterval(29 * 60)))
        #expect(conversation.shouldStartNewConversation(forVoiceTurnAt: lastMessageDate.addingTimeInterval(31 * 60)))
    }

    @Test func aTypedQuestionAfterAQuietHalfHourStartsANewChatUnlessTheUserReopenedIt() {
        let lastMessageDate = Date(timeIntervalSince1970: 1_000_000)
        let quietConversation = ChatConversation(messages: [
            StoredChatMessage(role: .user, text: "hi", createdAt: lastMessageDate),
        ])
        let anHourLater = lastMessageDate.addingTimeInterval(60 * 60)
        #expect(quietConversation.startsNewConversation(forQuestionAt: anHourLater, inputSource: .typed, wasReopenedByUser: false))
        #expect(!quietConversation.startsNewConversation(forQuestionAt: anHourLater, inputSource: .typed, wasReopenedByUser: true))
        // Spoken questions split as before, reopened or not.
        #expect(quietConversation.startsNewConversation(forQuestionAt: anHourLater, inputSource: .spoken, wasReopenedByUser: true))
        #expect(!quietConversation.startsNewConversation(forQuestionAt: lastMessageDate.addingTimeInterval(10 * 60), inputSource: .typed, wasReopenedByUser: false))
        // A side elf keeps its one ongoing chat.
        var elfThread = quietConversation
        elfThread.elfIdentifier = "juniper"
        #expect(!elfThread.startsNewConversation(forQuestionAt: anHourLater, inputSource: .typed, wasReopenedByUser: false))
    }

    @Test func theChatThatStartedAfterAQuietSpellSaysSoAndLeadsBack() {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        let twoHoursAgo = Date().addingTimeInterval(-2 * 60 * 60)
        let quietConversation = ChatConversation(messages: [
            StoredChatMessage(role: .user, text: "hi", createdAt: twoHoursAgo),
            StoredChatMessage(role: .assistant, text: "hello", createdAt: twoHoursAgo),
        ])
        chatConversationStore.save(quietConversation)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)

        // Left open (not picked from the list): the next question starts fresh.
        textChatViewModel.openConversation(withIdentifier: quietConversation.id, isChosenByUser: false)
        let recordedExchange = textChatViewModel.beginExchange(userText: "something new", inputSource: .typed)
        #expect(recordedExchange.conversationIdentifier != quietConversation.id)
        #expect(textChatViewModel.visibleQuietChatRestartNotice?.previousConversationIdentifier == quietConversation.id)
        #expect(textChatViewModel.visibleQuietChatRestartNotice?.message.contains("2 hours") == true)

        textChatViewModel.returnToChatBeforeQuietRestart()
        #expect(textChatViewModel.activeConversation.id == quietConversation.id)
        #expect(textChatViewModel.visibleQuietChatRestartNotice == nil)

        // Reopened on purpose: typing there continues it.
        let continuedExchange = textChatViewModel.beginExchange(userText: "back to this", inputSource: .typed)
        #expect(continuedExchange.conversationIdentifier == quietConversation.id)
    }

    // MARK: - Screenshots

    @Test func screenshotsAreOffByDefaultAndNotSaved() {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let (conversation, userMessageIdentifier) = makeConversationWithOneExchange()

        #expect(!chatConversationStore.isSavingScreenshotsEnabled)
        #expect(chatConversationStore.saveScreenshot(
            sampleJPEGData,
            forMessageWithIdentifier: userMessageIdentifier,
            inConversationWithIdentifier: conversation.id
        ) == nil)
        #expect(chatConversationStore.screenshotStorageSizeInBytes() == 0)
    }

    @Test func savedScreenshotIsFoundForItsMessageAndSurvivesReload() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingScreenshotsEnabled(true)
        var (conversation, userMessageIdentifier) = makeConversationWithOneExchange()

        let screenshotFileName = try #require(chatConversationStore.saveScreenshot(
            sampleJPEGData,
            forMessageWithIdentifier: userMessageIdentifier,
            inConversationWithIdentifier: conversation.id
        ))
        conversation.messages[0].screenshotFileName = screenshotFileName
        chatConversationStore.save(conversation)

        let reloadedStore = isolatedChatStorage.makeStore()
        #expect(reloadedStore.isSavingScreenshotsEnabled)
        let reloadedUserMessage = try #require(reloadedStore.conversation(withIdentifier: conversation.id)?.messages.first)
        let screenshotFileURL = try #require(reloadedStore.screenshotFileURL(for: reloadedUserMessage, inConversationWithIdentifier: conversation.id))
        #expect(try Data(contentsOf: screenshotFileURL) == sampleJPEGData)
        #expect(reloadedStore.screenshotStorageSizeInBytes() == Int64(sampleJPEGData.count))
    }

    @Test func screenshotsAreNotSavedWhileSavingChatsIsOff() {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingScreenshotsEnabled(true)
        chatConversationStore.setSavingChatsEnabled(false)
        let (conversation, userMessageIdentifier) = makeConversationWithOneExchange()

        #expect(!chatConversationStore.canSaveScreenshots)
        #expect(chatConversationStore.saveScreenshot(
            sampleJPEGData,
            forMessageWithIdentifier: userMessageIdentifier,
            inConversationWithIdentifier: conversation.id
        ) == nil)
    }

    @Test func deletingAChatDeletesItsScreenshots() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingScreenshotsEnabled(true)
        var (conversation, userMessageIdentifier) = makeConversationWithOneExchange()
        conversation.messages[0].screenshotFileName = try #require(chatConversationStore.saveScreenshot(
            sampleJPEGData,
            forMessageWithIdentifier: userMessageIdentifier,
            inConversationWithIdentifier: conversation.id
        ))
        chatConversationStore.save(conversation)

        chatConversationStore.deleteConversation(withIdentifier: conversation.id)
        #expect(chatConversationStore.screenshotFileURL(for: conversation.messages[0], inConversationWithIdentifier: conversation.id) == nil)
        #expect(chatConversationStore.screenshotStorageSizeInBytes() == 0)
    }

    @Test func deletingAllScreenshotsKeepsTheChats() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingScreenshotsEnabled(true)
        var (conversation, userMessageIdentifier) = makeConversationWithOneExchange()
        conversation.messages[0].screenshotFileName = try #require(chatConversationStore.saveScreenshot(
            sampleJPEGData,
            forMessageWithIdentifier: userMessageIdentifier,
            inConversationWithIdentifier: conversation.id
        ))
        chatConversationStore.save(conversation)

        chatConversationStore.deleteAllScreenshots()
        #expect(chatConversationStore.screenshotStorageSizeInBytes() == 0)
        #expect(chatConversationStore.screenshotFileURL(for: conversation.messages[0], inConversationWithIdentifier: conversation.id) == nil)
        #expect(isolatedChatStorage.makeStore().conversations.map(\.id) == [conversation.id])
    }

    // MARK: - Marks drawn by the AI (saved as data, never as a second image)

    private let capturedDisplayFrame = CGRect(x: 1440, y: -200, width: 1920, height: 1080)

    @Test func guidanceIsSavedRelativeToTheCapturedDisplay() throws {
        let otherDisplayFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let placedPointer = PlacedPointer(
            appKitGlobalPoint: CGPoint(x: 1540, y: 100),
            displayFrame: capturedDisplayFrame,
            label: "save",
            highlightedElementFrame: CGRect(x: 1500, y: 50, width: 80, height: 20)
        )
        let placedAnnotations = [
            PlacedAnnotation(shape: .highlight(frame: CGRect(x: 1640, y: 0, width: 100, height: 50)), label: "here", displayFrame: capturedDisplayFrame),
            PlacedAnnotation(shape: .circle(center: CGPoint(x: 1940, y: 300), radius: 30), label: nil, displayFrame: capturedDisplayFrame),
            PlacedAnnotation(shape: .note(anchor: CGPoint(x: 10, y: 10), text: "elsewhere"), label: nil, displayFrame: otherDisplayFrame),
        ]

        let savedScreenGuidance = try #require(SavedScreenGuidance(
            pointer: placedPointer,
            annotations: placedAnnotations,
            displayFrame: capturedDisplayFrame
        ))
        #expect(savedScreenGuidance.displaySizeInPoints == CGSize(width: 1920, height: 1080))
        #expect(savedScreenGuidance.pointer?.tipPoint == CGPoint(x: 100, y: 300))
        #expect(savedScreenGuidance.pointer?.highlightedElementFrame == CGRect(x: 60, y: 250, width: 80, height: 20))
        #expect(savedScreenGuidance.annotations.map(\.shape) == [
            .highlight(frame: CGRect(x: 200, y: 200, width: 100, height: 50)),
            .circle(center: CGPoint(x: 500, y: 500), radius: 30),
        ])

        // Rebuilt for drawing on a local frame at the origin.
        #expect(savedScreenGuidance.localScreenFrame == CGRect(x: 0, y: 0, width: 1920, height: 1080))
        #expect(savedScreenGuidance.placedPointer?.appKitGlobalPoint == CGPoint(x: 100, y: 300))
        #expect(savedScreenGuidance.placedAnnotations.first?.label == "here")

        #expect(SavedScreenGuidance(pointer: nil, annotations: [], displayFrame: capturedDisplayFrame) == nil)
        #expect(SavedScreenGuidance(pointer: nil, annotations: [placedAnnotations[2]], displayFrame: capturedDisplayFrame) == nil)
    }

    @Test func savedGuidanceRoundTripsEveryShape() throws {
        let everyShapeAnnotations: [PlacedAnnotation] = [
            .init(shape: .highlight(frame: CGRect(x: 1, y: 2, width: 3, height: 4)), label: "box", displayFrame: .zero),
            .init(shape: .circle(center: CGPoint(x: 5, y: 6), radius: 7), label: nil, displayFrame: .zero),
            .init(shape: .arrow(tail: CGPoint(x: 8, y: 9), head: CGPoint(x: 10, y: 11)), label: "look", displayFrame: .zero),
            .init(shape: .underline(start: CGPoint(x: 12, y: 13), end: CGPoint(x: 14, y: 15)), label: nil, displayFrame: .zero),
            .init(shape: .note(anchor: CGPoint(x: 16, y: 17), text: "off by one"), label: nil, displayFrame: .zero),
        ]
        let savedScreenGuidance = try #require(SavedScreenGuidance(
            pointer: PlacedPointer(appKitGlobalPoint: CGPoint(x: 20, y: 30), displayFrame: .zero, label: "tip", highlightedElementFrame: CGRect(x: 1, y: 1, width: 2, height: 2)),
            annotations: everyShapeAnnotations,
            displayFrame: .zero
        ))
        let encodedGuidance = try ChatConversationStore.makeJSONEncoder().encode(savedScreenGuidance)
        let decodedGuidance = try ChatConversationStore.makeJSONDecoder().decode(SavedScreenGuidance.self, from: encodedGuidance)
        #expect(decodedGuidance == savedScreenGuidance)
    }

    @Test func messagesWithoutGuidanceStillLoad() throws {
        let legacyMessageJSON = """
        {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","role":"assistant","text":"hi","createdAt":"2026-10-31T10:00:00Z","isError":false}
        """
        let decodedMessage = try ChatConversationStore.makeJSONDecoder()
            .decode(StoredChatMessage.self, from: Data(legacyMessageJSON.utf8))
        #expect(decodedMessage.screenGuidance == nil)
    }

    private var sampleGuidance: SavedScreenGuidance {
        SavedScreenGuidance(
            pointer: PlacedPointer(appKitGlobalPoint: CGPoint(x: 5, y: 5), displayFrame: .zero, label: nil, highlightedElementFrame: nil),
            annotations: [],
            displayFrame: .zero
        )!
    }

    @Test func marksAreOnlyKeptWithASavedScreenshot() {
        var conversation = ChatConversation()
        let exchangeIdentifiers = conversation.appendExchange(userText: "where?", inputSource: .typed)
        let conversationBeforeRecording = conversation

        conversation.recordScreenshot(
            fileName: nil,
            screenGuidance: sampleGuidance,
            userMessageIdentifier: exchangeIdentifiers.userMessageIdentifier,
            assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier
        )
        #expect(conversation == conversationBeforeRecording)

        conversation.recordScreenshot(
            fileName: "shot.jpg",
            screenGuidance: sampleGuidance,
            userMessageIdentifier: exchangeIdentifiers.userMessageIdentifier,
            assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier
        )
        #expect(conversation.messages[0].screenshotFileName == "shot.jpg")
        #expect(conversation.messages[0].screenGuidance == nil)
        #expect(conversation.messages[1].screenGuidance == sampleGuidance)
        #expect(conversation.messages[1].screenshotFileName == nil) // one image, referenced from the question
    }

    @Test func screenshotExchangeIsFoundFromEitherBubble() throws {
        var conversation = ChatConversation()
        let firstExchange = conversation.appendExchange(userText: "first", inputSource: .typed)
        let secondExchange = conversation.appendExchange(userText: "second", inputSource: .spoken)
        conversation.recordScreenshot(
            fileName: "second.jpg",
            screenGuidance: sampleGuidance,
            userMessageIdentifier: secondExchange.userMessageIdentifier,
            assistantMessageIdentifier: secondExchange.assistantMessageIdentifier
        )

        let fromQuestion = try #require(conversation.screenshotExchange(containingMessageWithIdentifier: secondExchange.userMessageIdentifier))
        #expect(fromQuestion.questionMessage.screenshotFileName == "second.jpg")
        #expect(fromQuestion.replyMessage?.screenGuidance == sampleGuidance)

        let fromReply = try #require(conversation.screenshotExchange(containingMessageWithIdentifier: secondExchange.assistantMessageIdentifier))
        #expect(fromReply.questionMessage.id == secondExchange.userMessageIdentifier)

        #expect(conversation.screenshotExchange(containingMessageWithIdentifier: firstExchange.userMessageIdentifier) == nil)
        #expect(conversation.screenshotExchange(containingMessageWithIdentifier: firstExchange.assistantMessageIdentifier) == nil)
        #expect(conversation.screenshotExchange(containingMessageWithIdentifier: UUID()) == nil)
    }

    @Test func theReplyKeepsItsOwnScreenshotForMarks() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        chatConversationStore.setSavingScreenshotsEnabled(true)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let questionScreenshotJPEGData = Data([0xFF, 0xD8, 0x01, 0xFF, 0xD9])
        let afterScreenshotJPEGData = Data([0xFF, 0xD8, 0x02, 0xFF, 0xD9])
        let savedUserInk = try #require(SavedUserInk(
            userInkStrokes: [UserInkStroke(startingAt: CGPoint(x: 5, y: 5))],
            displayFrame: CGRect(x: 0, y: 0, width: 100, height: 100)
        ))

        // The screen agent changed the screen, and the Elf pointed on the
        // screenshot it got after: the marks belong to that image.
        let recordedExchange = textChatViewModel.beginExchange(userText: "turn on dark mode and show me", inputSource: .typed)
        textChatViewModel.completeExchange(recordedExchange, with: CompanionTurnPipeline.TurnResult(
            spokenText: "it's on, here.",
            consentCardIsPending: false,
            originalScreenshotJPEGData: questionScreenshotJPEGData,
            shownUserInk: savedUserInk,
            shownScreenGuidance: sampleGuidance,
            shownNotepad: nil,
            guidanceScreenshotJPEGData: afterScreenshotJPEGData
        ))
        let savedConversation = try #require(chatConversationStore.conversation(withIdentifier: recordedExchange.conversationIdentifier))
        let questionMessage = try #require(savedConversation.messages.first { $0.id == recordedExchange.userMessageIdentifier })
        let replyMessage = try #require(savedConversation.messages.first { $0.id == recordedExchange.assistantMessageIdentifier })
        let questionScreenshotURL = try #require(chatConversationStore.screenshotFileURL(for: questionMessage, inConversationWithIdentifier: savedConversation.id))
        let replyScreenshotURL = try #require(chatConversationStore.screenshotFileURL(for: replyMessage, inConversationWithIdentifier: savedConversation.id))
        #expect(try Data(contentsOf: questionScreenshotURL) == questionScreenshotJPEGData)
        #expect(try Data(contentsOf: replyScreenshotURL) == afterScreenshotJPEGData)
        #expect(questionMessage.userInk == savedUserInk)
        #expect(replyMessage.screenGuidance == sampleGuidance)

        // The reply's row draws its marks over its own image, without the
        // user's drawing (that was on the earlier screen).
        let markedScreenshot = try #require(savedConversation.markedScreenshot(forReplyWithIdentifier: replyMessage.id))
        #expect(markedScreenshot.imageMessage.id == replyMessage.id)
        #expect(markedScreenshot.userInk == nil)
        #expect(markedScreenshot.screenGuidance == sampleGuidance)

        // An ordinary reply's marks are drawn over its question's image, with the user's drawing.
        let ordinaryExchange = textChatViewModel.beginExchange(userText: "where's Save?", inputSource: .typed)
        textChatViewModel.completeExchange(ordinaryExchange, with: CompanionTurnPipeline.TurnResult(
            spokenText: "there.",
            consentCardIsPending: false,
            originalScreenshotJPEGData: questionScreenshotJPEGData,
            shownUserInk: savedUserInk,
            shownScreenGuidance: sampleGuidance,
            shownNotepad: nil
        ))
        let ordinaryConversation = try #require(chatConversationStore.conversation(withIdentifier: ordinaryExchange.conversationIdentifier))
        let ordinaryReply = try #require(ordinaryConversation.messages.first { $0.id == ordinaryExchange.assistantMessageIdentifier })
        #expect(ordinaryReply.screenshotFileName == nil)
        let ordinaryMarkedScreenshot = try #require(ordinaryConversation.markedScreenshot(forReplyWithIdentifier: ordinaryReply.id))
        #expect(ordinaryMarkedScreenshot.imageMessage.id == ordinaryExchange.userMessageIdentifier)
        #expect(ordinaryMarkedScreenshot.userInk == savedUserInk)

        // Exports leave both images out.
        let exportedConversation = try #require(ElfExporter.conversationWithOnlyExchanges(of: ElfManager.mainElfIdentifier, from: savedConversation))
        #expect(exportedConversation.messages.allSatisfy { $0.screenshotFileName == nil && $0.screenGuidance == nil })

        // Screenshots off: nothing is saved, and marks never exist without an image.
        chatConversationStore.setSavingScreenshotsEnabled(false)
        let unsavedExchange = textChatViewModel.beginExchange(userText: "and the other one", inputSource: .typed)
        textChatViewModel.completeExchange(unsavedExchange, with: CompanionTurnPipeline.TurnResult(
            spokenText: "here.",
            consentCardIsPending: false,
            originalScreenshotJPEGData: questionScreenshotJPEGData,
            shownUserInk: nil,
            shownScreenGuidance: sampleGuidance,
            shownNotepad: nil,
            guidanceScreenshotJPEGData: afterScreenshotJPEGData
        ))
        let unsavedConversation = try #require(chatConversationStore.conversation(withIdentifier: unsavedExchange.conversationIdentifier))
        let unsavedReply = try #require(unsavedConversation.messages.first { $0.id == unsavedExchange.assistantMessageIdentifier })
        #expect(unsavedReply.screenshotFileName == nil)
        #expect(unsavedReply.screenGuidance == nil)
    }

    // MARK: - The user's own drawing (before / after, from one image)

    @Test func userInkIsSavedRelativeToTheCapturedDisplay() throws {
        var strokeOnCapturedDisplay = UserInkStroke(startingAt: CGPoint(x: 1540, y: 100))
        strokeOnCapturedDisplay.append(CGPoint(x: 1600, y: 100))
        let strokeOnOtherDisplay = UserInkStroke(startingAt: CGPoint(x: 10, y: 10))

        let savedUserInk = try #require(SavedUserInk(
            userInkStrokes: [strokeOnCapturedDisplay, strokeOnOtherDisplay],
            displayFrame: capturedDisplayFrame
        ))
        #expect(savedUserInk.displaySizeInPoints == CGSize(width: 1920, height: 1080))
        #expect(savedUserInk.strokes == [[CGPoint(x: 100, y: 300), CGPoint(x: 160, y: 300)]])
        #expect(savedUserInk.localScreenFrame == CGRect(x: 0, y: 0, width: 1920, height: 1080))
        #expect(savedUserInk.userInkStrokes.map(\.points) == savedUserInk.strokes)

        #expect(SavedUserInk(userInkStrokes: [strokeOnOtherDisplay], displayFrame: capturedDisplayFrame) == nil)
        #expect(SavedUserInk(userInkStrokes: [], displayFrame: capturedDisplayFrame) == nil)

        let encodedUserInk = try ChatConversationStore.makeJSONEncoder().encode(savedUserInk)
        #expect(try ChatConversationStore.makeJSONDecoder().decode(SavedUserInk.self, from: encodedUserInk) == savedUserInk)
    }

    @Test func messagesWithoutUserInkStillLoad() throws {
        let legacyMessageJSON = """
        {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","role":"user","text":"hi","createdAt":"2026-10-31T10:00:00Z","isError":false}
        """
        let decodedMessage = try ChatConversationStore.makeJSONDecoder()
            .decode(StoredChatMessage.self, from: Data(legacyMessageJSON.utf8))
        #expect(decodedMessage.userInk == nil)
    }

    @Test func userInkIsKeptOnTheQuestionOnlyWithASavedScreenshot() throws {
        let savedUserInk = try #require(SavedUserInk(
            userInkStrokes: [UserInkStroke(startingAt: CGPoint(x: 5, y: 5))],
            displayFrame: CGRect(x: 0, y: 0, width: 100, height: 100)
        ))
        var conversation = ChatConversation()
        let exchangeIdentifiers = conversation.appendExchange(userText: "this one", inputSource: .spoken)

        conversation.recordScreenshot(
            fileName: nil,
            screenGuidance: nil,
            userInk: savedUserInk,
            userMessageIdentifier: exchangeIdentifiers.userMessageIdentifier,
            assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier
        )
        #expect(conversation.messages[0].userInk == nil)

        conversation.recordScreenshot(
            fileName: "shot.jpg",
            screenGuidance: nil,
            userInk: savedUserInk,
            userMessageIdentifier: exchangeIdentifiers.userMessageIdentifier,
            assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier
        )
        #expect(conversation.messages[0].userInk == savedUserInk)
        #expect(conversation.messages[1].userInk == nil)
    }

    // MARK: - The test host never touches the real chats

    @Test func theTestHostNeverReadsOrWritesTheRealChatsOrActionLog() {
        let applicationSupportPath = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.path
        #expect(!ChatConversationStore.defaultStorageDirectoryURL.path.hasPrefix(applicationSupportPath))
        #expect(!ComputerUseAuditLog.defaultLogFileURL.path.hasPrefix(applicationSupportPath))
    }
}
