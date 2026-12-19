//
//  ChatAttachmentStoreTests.swift
//  elfhubTests
//
//  Files the user attaches in the composer are kept beside the chat and
//  follow "Save chats": saved, they're under Conversations/Attachments/<chat>
//  and survive a relaunch; not saved, they live only in memory for the
//  session. Deleting a chat (or every chat) deletes its files. Everything
//  runs in throwaway folders and settings domains.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ChatAttachmentStoreTests {

    /// A throwaway folder and settings domain, so tests never touch the
    /// user's real chats or preferences.
    @MainActor private struct IsolatedChatStorage {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-chat-attachment-tests-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "elfhub-chat-attachment-tests-\(UUID().uuidString)"

        var userDefaults: UserDefaults { UserDefaults(suiteName: userDefaultsSuiteName)! }

        func makeStore() -> ChatConversationStore {
            ChatConversationStore(storageDirectoryURL: storageDirectoryURL, userDefaults: userDefaults)
        }

        var attachmentsRootDirectoryURL: URL {
            storageDirectoryURL.appendingPathComponent("Attachments", isDirectory: true)
        }

        func removeEverything() {
            try? FileManager.default.removeItem(at: storageDirectoryURL)
            userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        }
    }

    private func makePendingTextAttachment(named fileName: String = "notes.txt", text: String = "first line\nsecond line") -> PendingChatAttachment {
        let fileData = Data(text.utf8)
        return PendingChatAttachment(
            attachment: ChatAttachment(displayName: fileName, kind: .plainText, byteCount: fileData.count, fileExtension: "txt"),
            data: fileData,
            originalFileURL: nil
        )
    }

    private func sendExchange(
        withAttachment pendingAttachment: PendingChatAttachment,
        userText: String = "what does this say?",
        in chatConversationStore: ChatConversationStore
    ) -> (conversation: ChatConversation, userMessageIdentifier: UUID) {
        var conversation = ChatConversation()
        let exchangeIdentifiers = conversation.appendExchange(
            userText: userText,
            inputSource: .typed,
            attachments: [pendingAttachment.attachment]
        )
        conversation.messages[1].text = "it lists two lines"
        chatConversationStore.save(conversation)
        chatConversationStore.attachmentStore.keep(pendingAttachment, inConversationWithIdentifier: conversation.id)
        return (conversation, exchangeIdentifiers.userMessageIdentifier)
    }

    // MARK: - Saved chats

    // MARK: - Reply cards naming an attachment

    private func replyCardLocator(for conversation: ChatConversation, in chatConversationStore: ChatConversationStore) -> ReplyCardFileLocator {
        ReplyCardFileLocator(
            elfHome: nil,
            chatAttachments: chatConversationStore.attachmentStore.replyCardAttachments(of: conversation)
        )
    }

    @Test func aReplyCardNamesASavedAttachmentOnlyByItsExactNameWithThePrefix() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let pendingAttachment = makePendingTextAttachment()
        let (conversation, _) = sendExchange(withAttachment: pendingAttachment, in: chatConversationStore)
        let savedFileURL = try #require(chatConversationStore.attachmentStore.savedFileURL(for: pendingAttachment.attachment, inConversationWithIdentifier: conversation.id))
        let fileLocator = replyCardLocator(for: conversation, in: chatConversationStore)

        let reachableFile = try #require(fileLocator.reachableFile(forCardPath: "attachment:notes.txt"))
        #expect(reachableFile.fileURL.resolvingSymlinksInPath() == savedFileURL.resolvingSymlinksInPath())
        #expect(reachableFile.opensWithDefaultApp)
        #expect(fileLocator.reachableFile(forCardPath: "  attachment: notes.txt ") != nil)
        // Only by the explicit prefix and the exact name.
        #expect(fileLocator.reachableFile(forCardPath: "notes.txt") == nil)
        #expect(fileLocator.reachableFile(forCardPath: "attachment:Notes.txt") == nil)
        #expect(fileLocator.reachableFile(forCardPath: "attachment:notes") == nil)
        #expect(fileLocator.reachableFile(forCardPath: "attachment:missing.txt") == nil)
        // Never a path: not the stored copy's, not its folder, not a way out.
        #expect(fileLocator.reachableFile(forCardPath: "attachment:" + savedFileURL.path) == nil)
        #expect(fileLocator.reachableFile(forCardPath: "attachment:" + savedFileURL.deletingLastPathComponent().path) == nil)
        #expect(fileLocator.reachableFile(forCardPath: "attachment:" + savedFileURL.lastPathComponent) == nil)
        #expect(fileLocator.reachableFile(forCardPath: "attachment:../notes.txt") == nil)
        // An attachment is never an Elf's page.
        #expect(fileLocator.elfPage(forCardPath: "attachment:notes.txt") == nil)
    }

    @Test func twoAttachmentsWithTheSameNameShowAsPlainText() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let firstAttachment = makePendingTextAttachment(text: "first")
        let secondAttachment = makePendingTextAttachment(text: "second")
        var conversation = ChatConversation()
        _ = conversation.appendExchange(userText: "one", inputSource: .typed, attachments: [firstAttachment.attachment])
        _ = conversation.appendExchange(userText: "two", inputSource: .typed, attachments: [secondAttachment.attachment])
        chatConversationStore.save(conversation)
        chatConversationStore.attachmentStore.keep(firstAttachment, inConversationWithIdentifier: conversation.id)
        chatConversationStore.attachmentStore.keep(secondAttachment, inConversationWithIdentifier: conversation.id)

        #expect(replyCardLocator(for: conversation, in: chatConversationStore).reachableFile(forCardPath: "attachment:notes.txt") == nil)
    }

    @Test func onlyTheCardsOwnChatsAttachmentsResolve() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        _ = sendExchange(withAttachment: makePendingTextAttachment(named: "plan.txt"), in: chatConversationStore)
        let (otherConversation, _) = sendExchange(withAttachment: makePendingTextAttachment(), in: chatConversationStore)

        let otherChatsLocator = replyCardLocator(for: otherConversation, in: chatConversationStore)
        #expect(otherChatsLocator.reachableFile(forCardPath: "attachment:plan.txt") == nil)
        #expect(otherChatsLocator.reachableFile(forCardPath: "attachment:notes.txt") != nil)
    }

    @Test func anAttachmentKeptOnlyInMemoryResolvesFromMemory() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(false)
        let pendingImageAttachment = try makePendingImageAttachment()
        let (conversation, _) = sendExchange(withAttachment: pendingImageAttachment, in: chatConversationStore)
        let fileLocator = replyCardLocator(for: conversation, in: chatConversationStore)

        let reachableImage = try #require(fileLocator.reachableImage(forCardPath: "attachment:whiteboard.png"))
        #expect(reachableImage.imageData == pendingImageAttachment.data)
        #expect(reachableImage.origin == .chatAttachments)
        #expect(reachableImage.displayPath == "whiteboard.png")
        // A pasted picture has no file to open or show in Finder.
        #expect(fileLocator.reachableFile(forCardPath: "attachment:whiteboard.png") == nil)
        #expect(!FileManager.default.fileExists(atPath: isolatedChatStorage.attachmentsRootDirectoryURL.path), "nothing is written to show it")
    }

    @Test func aRunnableAttachmentIsOnlyShownInFinder() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let scriptData = Data("echo hi".utf8)
        let pendingScript = PendingChatAttachment(
            attachment: ChatAttachment(displayName: "run.command", kind: .plainText, byteCount: scriptData.count, fileExtension: "command"),
            data: scriptData,
            originalFileURL: nil
        )
        let (conversation, _) = sendExchange(withAttachment: pendingScript, in: chatConversationStore)

        let reachableFile = try #require(replyCardLocator(for: conversation, in: chatConversationStore).reachableFile(forCardPath: "attachment:run.command"))
        #expect(!reachableFile.opensWithDefaultApp)
    }

    @Test func aSavedChatsAttachmentIsKeptBesideItAndSurvivesARelaunch() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let pendingAttachment = makePendingTextAttachment()
        let (conversation, userMessageIdentifier) = sendExchange(withAttachment: pendingAttachment, in: chatConversationStore)

        let reloadedStore = isolatedChatStorage.makeStore()
        let reloadedConversation = try #require(reloadedStore.conversation(withIdentifier: conversation.id))
        let reloadedQuestion = try #require(reloadedConversation.messages.first { $0.id == userMessageIdentifier })
        #expect(reloadedQuestion.attachments == [pendingAttachment.attachment])
        let reloadedAttachment = try #require(reloadedQuestion.attachments.first)
        #expect(reloadedStore.attachmentStore.data(for: reloadedAttachment, inConversationWithIdentifier: conversation.id) == pendingAttachment.data)

        // Kept beside the chat, under the chat's own folder, by file name only.
        let savedFileURL = try #require(reloadedStore.attachmentStore.savedFileURL(for: reloadedAttachment, inConversationWithIdentifier: conversation.id))
        #expect(savedFileURL.deletingLastPathComponent().lastPathComponent == conversation.id.uuidString)
        #expect(savedFileURL.deletingLastPathComponent().deletingLastPathComponent() == isolatedChatStorage.attachmentsRootDirectoryURL)
        #expect(!reloadedAttachment.storedFileName.contains("/"))
        // The chat's JSON never holds a path, only the stored name.
        let conversationJSON = try String(contentsOf: isolatedChatStorage.storageDirectoryURL.appendingPathComponent("\(conversation.id.uuidString).json"), encoding: .utf8)
        #expect(!conversationJSON.contains(isolatedChatStorage.storageDirectoryURL.path))
    }

    @Test func aChatThatIsntSavedKeepsItsAttachmentOnlyInMemory() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(false)
        let pendingAttachment = makePendingTextAttachment()
        let (conversation, _) = sendExchange(withAttachment: pendingAttachment, in: chatConversationStore)

        #expect(chatConversationStore.attachmentStore.data(for: pendingAttachment.attachment, inConversationWithIdentifier: conversation.id) == pendingAttachment.data)
        #expect(chatConversationStore.attachmentStore.savedFileURL(for: pendingAttachment.attachment, inConversationWithIdentifier: conversation.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: isolatedChatStorage.attachmentsRootDirectoryURL.path), "nothing is written while chats aren't saved")

        // Gone after a relaunch, like the chat.
        let reloadedStore = isolatedChatStorage.makeStore()
        #expect(reloadedStore.attachmentStore.data(for: pendingAttachment.attachment, inConversationWithIdentifier: conversation.id) == nil)
    }

    @Test func turningSavingOnWritesTheSessionsAttachmentsToo() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(false)
        let pendingAttachment = makePendingTextAttachment()
        let (conversation, _) = sendExchange(withAttachment: pendingAttachment, in: chatConversationStore)

        chatConversationStore.setSavingChatsEnabled(true)

        let reloadedStore = isolatedChatStorage.makeStore()
        #expect(reloadedStore.attachmentStore.data(for: pendingAttachment.attachment, inConversationWithIdentifier: conversation.id) == pendingAttachment.data)
    }

    @Test func deletingAChatDeletesItsAttachments() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let pendingAttachment = makePendingTextAttachment()
        let (conversation, _) = sendExchange(withAttachment: pendingAttachment, in: chatConversationStore)
        let savedFileURL = try #require(chatConversationStore.attachmentStore.savedFileURL(for: pendingAttachment.attachment, inConversationWithIdentifier: conversation.id))

        chatConversationStore.deleteConversation(withIdentifier: conversation.id)

        #expect(!FileManager.default.fileExists(atPath: savedFileURL.path))
        #expect(chatConversationStore.attachmentStore.data(for: pendingAttachment.attachment, inConversationWithIdentifier: conversation.id) == nil)
    }

    @Test func deletingEveryChatDeletesEveryAttachment() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        _ = sendExchange(withAttachment: makePendingTextAttachment(), in: chatConversationStore)
        _ = sendExchange(withAttachment: makePendingTextAttachment(named: "other.txt"), in: chatConversationStore)

        chatConversationStore.deleteAllConversations()

        #expect(!FileManager.default.fileExists(atPath: isolatedChatStorage.attachmentsRootDirectoryURL.path))
    }

    // MARK: - The message record

    @Test func messagesSavedBeforeAttachmentsStillLoad() throws {
        let legacyMessageJSON = """
        {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","role":"user","text":"hi","createdAt":"2026-10-31T10:00:00Z","isError":false}
        """
        let decodedMessage = try ChatConversationStore.makeJSONDecoder()
            .decode(StoredChatMessage.self, from: Data(legacyMessageJSON.utf8))
        #expect(decodedMessage.attachments.isEmpty)
    }

    @Test func anUnreadableAttachmentListIsDroppedNeverTheMessage() throws {
        let messageJSON = """
        {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","role":"user","text":"hi","createdAt":"2026-10-31T10:00:00Z","attachments":[{"kind":"hologram"}]}
        """
        let decodedMessage = try ChatConversationStore.makeJSONDecoder()
            .decode(StoredChatMessage.self, from: Data(messageJSON.utf8))
        #expect(decodedMessage.text == "hi")
        #expect(decodedMessage.attachments.isEmpty)
    }

    @Test func aMessageWithOnlyAFileTitlesTheChatWithTheFilesName() {
        var conversation = ChatConversation()
        conversation.appendExchange(userText: "", inputSource: .typed, attachments: [makePendingTextAttachment(named: "Quarterly plan.pdf").attachment])
        #expect(conversation.title == "Quarterly plan.pdf")
    }

    @Test func theHistoryNamesAQuestionsAttachmentsButNeverCarriesTheirContent() {
        var conversation = ChatConversation()
        let pendingAttachment = makePendingTextAttachment(named: "notes.txt", text: "secret contents")
        conversation.appendExchange(userText: "summarize this", inputSource: .typed, attachments: [pendingAttachment.attachment])
        conversation.messages[1].text = "it's about lines"

        let historyTurns = conversation.historyTurns(maximumTurnCount: 10)
        let historyUserText = try? #require(historyTurns.first?.userText)
        #expect(historyUserText?.contains("summarize this") == true)
        #expect(historyUserText?.contains("notes.txt") == true)
        #expect(historyUserText?.contains("secret contents") == false)
    }

    @Test func aDeliveryNoteIsRecordedOnTheQuestionsAttachment() throws {
        var conversation = ChatConversation()
        let pendingAttachment = makePendingTextAttachment()
        let exchangeIdentifiers = conversation.appendExchange(userText: "read it", inputSource: .typed, attachments: [pendingAttachment.attachment])

        conversation.setAttachmentDeliveryNotes(
            [pendingAttachment.attachment.id: "Stopped at page 8 of 20"],
            userMessageIdentifier: exchangeIdentifiers.userMessageIdentifier
        )

        let question = try #require(conversation.messages.first { $0.id == exchangeIdentifiers.userMessageIdentifier })
        #expect(question.attachments.first?.deliveryNote == "Stopped at page 8 of 20")
    }

    @Test func anExportedElfsChatsLeaveTheUsersFilesBehind() throws {
        var conversation = ChatConversation()
        conversation.appendExchange(userText: "read it", inputSource: .typed, attachments: [makePendingTextAttachment().attachment])
        conversation.messages[1].text = "done"
        let exportedConversation = try #require(ElfExporter.conversationWithOnlyExchanges(of: ElfManager.mainElfIdentifier, from: conversation))
        #expect(exportedConversation.messages.allSatisfy { $0.attachments.isEmpty })
    }

    // MARK: - Thumbnails and the disk, once

    /// Counts how often the store asks the disk whether a file is there.
    private final class FileExistsCallCounter: @unchecked Sendable {
        private(set) var callCount = 0

        func fileExists(atPath filePath: String) -> Bool {
            callCount += 1
            return FileManager.default.fileExists(atPath: filePath)
        }
    }

    private func makePendingImageAttachment() throws -> PendingChatAttachment {
        let imageData = ChatAttachmentSafetyTests.makePNGData(widthInPixels: 1_600, heightInPixels: 1_200)
        guard case let .success(pendingAttachment) = ChatAttachmentIntake.pendingAttachment(
            fromData: imageData,
            fileName: "whiteboard.png",
            kind: .image,
            originalFileURL: nil
        ) else {
            throw CancellationError()
        }
        return pendingAttachment
    }

    @Test func aPendingImagesThumbnailIsMadeOnceAtIntake() throws {
        let pendingImageAttachment = try makePendingImageAttachment()
        let thumbnail = try #require(pendingImageAttachment.thumbnail)
        #expect(max(thumbnail.width, thumbnail.height) <= ChatAttachmentImageSafety.thumbnailMaximumPixelSize)
        #expect(makePendingTextAttachment().thumbnail == nil)
    }

    @Test func chipsDontAskTheDiskOnEveryRedraw() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let fileExistsCallCounter = FileExistsCallCounter()
        let attachmentStore = ChatAttachmentStore(
            rootDirectoryURL: isolatedChatStorage.attachmentsRootDirectoryURL,
            isSavingToDisk: true,
            fileExists: fileExistsCallCounter.fileExists(atPath:)
        )
        let pendingAttachment = makePendingTextAttachment()
        let conversationIdentifier = UUID()
        attachmentStore.keep(pendingAttachment, inConversationWithIdentifier: conversationIdentifier)

        for _ in 0..<20 {
            _ = attachmentStore.savedFileURL(for: pendingAttachment.attachment, inConversationWithIdentifier: conversationIdentifier)
            _ = attachmentStore.previewTarget(for: pendingAttachment.attachment, inConversationWithIdentifier: conversationIdentifier)
        }
        #expect(fileExistsCallCounter.callCount == 0, "it wrote the file itself, so it knows it's there")
        #expect(attachmentStore.savedFileURL(for: pendingAttachment.attachment, inConversationWithIdentifier: conversationIdentifier) != nil)

        // After a relaunch, each file is looked for once.
        let relaunchedFileExistsCallCounter = FileExistsCallCounter()
        let relaunchedAttachmentStore = ChatAttachmentStore(
            rootDirectoryURL: isolatedChatStorage.attachmentsRootDirectoryURL,
            isSavingToDisk: true,
            fileExists: relaunchedFileExistsCallCounter.fileExists(atPath:)
        )
        for _ in 0..<20 {
            _ = relaunchedAttachmentStore.previewTarget(for: pendingAttachment.attachment, inConversationWithIdentifier: conversationIdentifier)
        }
        #expect(relaunchedFileExistsCallCounter.callCount == 1)

        relaunchedAttachmentStore.deleteAttachments(ofConversationWithIdentifier: conversationIdentifier)
        #expect(relaunchedAttachmentStore.savedFileURL(for: pendingAttachment.attachment, inConversationWithIdentifier: conversationIdentifier) == nil)
    }

    @Test func aSentImagesThumbnailComesWithItAndAKeptOneIsMadeOffTheMainThread() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let pendingImageAttachment = try makePendingImageAttachment()
        let (conversation, _) = sendExchange(withAttachment: pendingImageAttachment, in: chatConversationStore)
        #expect(chatConversationStore.attachmentStore.cachedThumbnail(for: pendingImageAttachment.attachment, inConversationWithIdentifier: conversation.id) != nil)

        let reloadedStore = isolatedChatStorage.makeStore()
        #expect(reloadedStore.attachmentStore.cachedThumbnail(for: pendingImageAttachment.attachment, inConversationWithIdentifier: conversation.id) == nil)
        let loadedThumbnail = await reloadedStore.attachmentStore.loadThumbnail(for: pendingImageAttachment.attachment, inConversationWithIdentifier: conversation.id)
        #expect(loadedThumbnail != nil)
        #expect(reloadedStore.attachmentStore.cachedThumbnail(for: pendingImageAttachment.attachment, inConversationWithIdentifier: conversation.id) != nil)
    }

    @Test func deletingAChatForgetsItsThumbnails() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let pendingImageAttachment = try makePendingImageAttachment()
        let (conversation, _) = sendExchange(withAttachment: pendingImageAttachment, in: chatConversationStore)
        #expect(chatConversationStore.attachmentStore.cachedThumbnail(for: pendingImageAttachment.attachment, inConversationWithIdentifier: conversation.id) != nil)

        chatConversationStore.deleteConversation(withIdentifier: conversation.id)

        #expect(chatConversationStore.attachmentStore.cachedThumbnail(for: pendingImageAttachment.attachment, inConversationWithIdentifier: conversation.id) == nil)
    }

    // MARK: - Try again and failed turns

    private func savedQuestionWithAFailedReply(
        attachment: ChatAttachment,
        in chatConversationStore: ChatConversationStore
    ) -> (conversation: ChatConversation, failedReplyIdentifier: UUID) {
        var conversation = ChatConversation()
        let exchangeIdentifiers = conversation.appendExchange(userText: "what does this say?", inputSource: .typed, attachments: [attachment])
        conversation.messages[1].text = "The model couldn't be reached."
        conversation.messages[1].isError = true
        chatConversationStore.save(conversation)
        return (conversation, exchangeIdentifiers.assistantMessageIdentifier)
    }

    @Test func tryAgainSaysPlainlyWhenAFileIsNoLongerKeptAndLeavesTheComposersWords() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        // The question's file was never kept (the chat wasn't saved, and elfhub quit since).
        let lostAttachment = makePendingTextAttachment(named: "budget.txt").attachment
        let (conversation, failedReplyIdentifier) = savedQuestionWithAFailedReply(attachment: lostAttachment, in: chatConversationStore)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        textChatViewModel.openConversation(withIdentifier: conversation.id)
        textChatViewModel.draft = "something I was typing"

        textChatViewModel.retryQuestion(beforeFailedReplyWithIdentifier: failedReplyIdentifier)

        #expect(!textChatViewModel.isResponding, "nothing is sent without its file")
        #expect(textChatViewModel.draft == "something I was typing", "the composer's own words stay")
        #expect(textChatViewModel.attachmentIntakeNotice?.contains("budget.txt") == true)
        #expect(textChatViewModel.attachmentIntakeNotice?.contains("no longer kept") == true)

        // With an empty composer, the question waits there to be sent again.
        textChatViewModel.draft = ""
        textChatViewModel.retryQuestion(beforeFailedReplyWithIdentifier: failedReplyIdentifier)
        #expect(!textChatViewModel.isResponding)
        #expect(textChatViewModel.draft == "what does this say?")
    }

    @Test func deliveryNotesDecidedForATurnAreKeptWhenItFailsOrIsStopped() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let attachment = makePendingTextAttachment(named: "photo-notes.txt").attachment

        let failedExchange = textChatViewModel.beginExchange(userText: "read it", inputSource: .typed, attachments: [attachment])
        textChatViewModel.recordAttachmentDeliveryNotes([attachment.id: "Couldn't be read"], for: failedExchange)
        textChatViewModel.failExchange(failedExchange, with: URLError(.notConnectedToInternet))
        let failedConversation = try #require(chatConversationStore.conversation(withIdentifier: failedExchange.conversationIdentifier))
        let failedQuestion = try #require(failedConversation.messages.first { $0.id == failedExchange.userMessageIdentifier })
        #expect(failedQuestion.attachments.first?.deliveryNote == "Couldn't be read")

        let stoppedExchange = textChatViewModel.beginExchange(userText: "read it again", inputSource: .typed, attachments: [attachment])
        textChatViewModel.recordAttachmentDeliveryNotes([attachment.id: "Stopped at line 40 of 900"], for: stoppedExchange)
        textChatViewModel.saveInterruptedExchange(stoppedExchange, rawReplyTextSoFar: "It begins")
        let stoppedConversation = try #require(chatConversationStore.conversation(withIdentifier: stoppedExchange.conversationIdentifier))
        let stoppedQuestion = try #require(stoppedConversation.messages.first { $0.id == stoppedExchange.userMessageIdentifier })
        #expect(stoppedQuestion.attachments.first?.deliveryNote == "Stopped at line 40 of 900")
    }

    @Test func aLaterAttemptsNotesReplaceAnEarlierOnes() throws {
        var conversation = ChatConversation()
        let imageAttachment = ChatAttachment(displayName: "receipt.png", kind: .image, byteCount: 10, fileExtension: "png")
        let exchangeIdentifiers = conversation.appendExchange(userText: "what's this?", inputSource: .typed, attachments: [imageAttachment])

        // A model that can't see, then a fallback that can: the chip says it went.
        conversation.setAttachmentDeliveryNotes(
            [imageAttachment.id: ChatAttachmentTurnPreparation.imageNotSentForAModelThatCantSeeNote],
            userMessageIdentifier: exchangeIdentifiers.userMessageIdentifier
        )
        conversation.setAttachmentDeliveryNotes([:], userMessageIdentifier: exchangeIdentifiers.userMessageIdentifier)

        let question = try #require(conversation.messages.first { $0.id == exchangeIdentifiers.userMessageIdentifier })
        #expect(question.attachments.first?.deliveryNote == nil)
    }

    // MARK: - Previews never reach the network

    @Test func textMarkdownAndWordFilesPreviewAsPlainTextNeverRendered() async {
        // Quick Look renders HTML and Markdown with WebKit and Word through HTML: a page could fetch a picture from the web.
        for previewedAsText in [ChatAttachmentKind.plainText, .markdown, .wordDocument] {
            #expect(ChatAttachmentPreviewStyle.style(for: previewedAsText) == .plainText)
        }
        for previewedByQuickLook in [ChatAttachmentKind.image, .pdf, .commaSeparatedValues, .richText] {
            #expect(ChatAttachmentPreviewStyle.style(for: previewedByQuickLook) == .quickLook)
        }

        let pageWithARemotePicture = "<html><body><img src=\"https://example.com/pixel.png\">Hi</body></html>"
        let previewRows = await ChatAttachmentPlainTextPreview.rows(fromData: Data(pageWithARemotePicture.utf8), kind: .plainText)
        #expect(previewRows.joined(separator: "\n") == pageWithARemotePicture, "shown as its source, never rendered")

        // A long line is split into rows, never cut.
        let longLine = String(repeating: "a", count: 5_000)
        let longLineRows = await ChatAttachmentPlainTextPreview.rows(fromData: Data(longLine.utf8), kind: .plainText)
        #expect(longLineRows.joined() == longLine)
        #expect(longLineRows.allSatisfy { $0.count <= ChatAttachmentPlainTextPreview.maximumCharactersPerRow })
    }

    // MARK: - The composer's files belong to their chat

    @Test func filesWaitingInTheComposerStayWithTheirChat() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        var firstConversation = ChatConversation()
        firstConversation.appendExchange(userText: "first", inputSource: .typed)
        chatConversationStore.save(firstConversation)
        var secondConversation = ChatConversation()
        secondConversation.appendExchange(userText: "second", inputSource: .typed)
        chatConversationStore.save(secondConversation)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let fileForTheFirstChat = makePendingTextAttachment(named: "for-first.txt")
        let fileForANewChat = makePendingTextAttachment(named: "for-new.txt")

        textChatViewModel.openConversation(withIdentifier: firstConversation.id)
        textChatViewModel.addAttachmentCandidates([.success(fileForTheFirstChat)])
        textChatViewModel.openConversation(withIdentifier: secondConversation.id)
        #expect(textChatViewModel.pendingAttachments.isEmpty, "a file meant for one chat never goes with another's message")

        textChatViewModel.startNewConversation()
        textChatViewModel.addAttachmentCandidates([.success(fileForANewChat)])
        textChatViewModel.openConversation(withIdentifier: firstConversation.id)
        #expect(textChatViewModel.pendingAttachments == [fileForTheFirstChat])

        textChatViewModel.startNewConversation()
        #expect(textChatViewModel.pendingAttachments == [fileForANewChat])
    }
}
