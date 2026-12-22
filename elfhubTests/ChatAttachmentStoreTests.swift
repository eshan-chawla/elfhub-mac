//
//  ChatAttachmentStoreTests.swift
//  elfhubTests
//
//  Files the user attaches in the composer are kept beside their question in
//  the Elf's stream and follow "Save chats": saved, they're under
//  Streams/<elf>/Attachments/<message> and survive a relaunch; not saved, they
//  live only in memory for the session. Deleting the question (or clearing the
//  history) deletes its files. Everything runs in throwaway folders and
//  settings domains.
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

        /// The main Elf's attachments folder.
        var attachmentsRootDirectoryURL: URL {
            storageDirectoryURL
                .appendingPathComponent(ElfManager.mainElfIdentifier, isDirectory: true)
                .appendingPathComponent("Attachments", isDirectory: true)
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
        streamIdentifier: String = ElfManager.mainElfIdentifier,
        in chatConversationStore: ChatConversationStore
    ) -> (conversation: ChatConversation, userMessageIdentifier: UUID) {
        var conversation = ChatConversation(streamIdentifier: streamIdentifier, elfIdentifier: nil)
        let exchangeIdentifiers = conversation.appendExchange(
            userText: userText,
            inputSource: .typed,
            attachments: [pendingAttachment.attachment]
        )
        conversation.messages[1].text = "it lists two lines"
        chatConversationStore.attachmentStore.keep(
            pendingAttachment,
            ownedBy: owner(of: exchangeIdentifiers.userMessageIdentifier, in: conversation)
        )
        return (conversation, exchangeIdentifiers.userMessageIdentifier)
    }

    private func owner(of messageIdentifier: UUID, in conversation: ChatConversation) -> ChatAttachmentOwner {
        ChatAttachmentOwner(streamIdentifier: conversation.streamIdentifier, messageIdentifier: messageIdentifier)
    }

    // MARK: - Saved chats

    // MARK: - Reply cards naming an attachment

    private func replyCardLocator(for conversation: ChatConversation, in chatConversationStore: ChatConversationStore) -> ReplyCardFileLocator {
        ReplyCardFileLocator(
            elfHome: nil,
            chatAttachments: chatConversationStore.attachmentStore.replyCardAttachments(
                of: conversation.messages,
                inStream: conversation.streamIdentifier
            )
        )
    }

    @Test func aReplyCardNamesASavedAttachmentOnlyByItsExactNameWithThePrefix() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let pendingAttachment = makePendingTextAttachment()
        let (conversation, userMessageIdentifier) = sendExchange(withAttachment: pendingAttachment, in: chatConversationStore)
        let savedFileURL = try #require(chatConversationStore.attachmentStore.savedFileURL(
            for: pendingAttachment.attachment,
            ownedBy: owner(of: userMessageIdentifier, in: conversation)
        ))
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
        let firstExchange = conversation.appendExchange(userText: "one", inputSource: .typed, attachments: [firstAttachment.attachment])
        let secondExchange = conversation.appendExchange(userText: "two", inputSource: .typed, attachments: [secondAttachment.attachment])
        chatConversationStore.attachmentStore.keep(firstAttachment, ownedBy: owner(of: firstExchange.userMessageIdentifier, in: conversation))
        chatConversationStore.attachmentStore.keep(secondAttachment, ownedBy: owner(of: secondExchange.userMessageIdentifier, in: conversation))

        #expect(replyCardLocator(for: conversation, in: chatConversationStore).reachableFile(forCardPath: "attachment:notes.txt") == nil)
    }

    @Test func onlyTheCardsOwnStreamsAttachmentsResolve() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        _ = sendExchange(withAttachment: makePendingTextAttachment(named: "plan.txt"), in: chatConversationStore)
        let (otherConversation, _) = sendExchange(withAttachment: makePendingTextAttachment(), streamIdentifier: "juniper", in: chatConversationStore)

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

    @Test func aSavedStreamsAttachmentIsKeptBesideItsQuestionAndSurvivesARelaunch() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let pendingAttachment = makePendingTextAttachment()
        let (conversation, userMessageIdentifier) = sendExchange(withAttachment: pendingAttachment, in: chatConversationStore)
        let questionOwner = owner(of: userMessageIdentifier, in: conversation)

        let reloadedStore = isolatedChatStorage.makeStore()
        #expect(reloadedStore.attachmentStore.data(for: pendingAttachment.attachment, ownedBy: questionOwner) == pendingAttachment.data)

        // Kept beside the question, under its message's own folder in the Elf's stream, by file name only.
        let savedFileURL = try #require(reloadedStore.attachmentStore.savedFileURL(for: pendingAttachment.attachment, ownedBy: questionOwner))
        #expect(savedFileURL.deletingLastPathComponent().lastPathComponent == userMessageIdentifier.uuidString)
        #expect(savedFileURL.deletingLastPathComponent().deletingLastPathComponent() == isolatedChatStorage.attachmentsRootDirectoryURL)
        #expect(!pendingAttachment.attachment.storedFileName.contains("/"))
    }

    @Test func aChatThatIsntSavedKeepsItsAttachmentOnlyInMemory() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(false)
        let pendingAttachment = makePendingTextAttachment()
        let (conversation, userMessageIdentifier) = sendExchange(withAttachment: pendingAttachment, in: chatConversationStore)
        let questionOwner = owner(of: userMessageIdentifier, in: conversation)

        #expect(chatConversationStore.attachmentStore.data(for: pendingAttachment.attachment, ownedBy: questionOwner) == pendingAttachment.data)
        #expect(chatConversationStore.attachmentStore.savedFileURL(for: pendingAttachment.attachment, ownedBy: questionOwner) == nil)
        #expect(!FileManager.default.fileExists(atPath: isolatedChatStorage.attachmentsRootDirectoryURL.path), "nothing is written while chats aren't saved")

        // Gone after a relaunch, like the stream.
        let reloadedStore = isolatedChatStorage.makeStore()
        #expect(reloadedStore.attachmentStore.data(for: pendingAttachment.attachment, ownedBy: questionOwner) == nil)
    }

    /// A question with a file, answered, written to the main Elf's stream through the chat.
    private func sentQuestionWithAFile(
        _ pendingAttachment: PendingChatAttachment,
        textChatViewModel: TextChatViewModel,
        chatConversationStore: ChatConversationStore
    ) async -> TextChatViewModel.RecordedExchange {
        let recordedExchange = textChatViewModel.beginExchange(
            userText: "read it",
            inputSource: .typed,
            attachments: [pendingAttachment.attachment]
        )
        chatConversationStore.attachmentStore.keep(
            pendingAttachment,
            ownedBy: ChatAttachmentOwner(streamIdentifier: ElfManager.mainElfIdentifier, messageIdentifier: recordedExchange.userMessageIdentifier)
        )
        textChatViewModel.completeExchange(recordedExchange, with: CompanionTurnPipeline.TurnResult(
            spokenText: "it lists two lines",
            consentCardIsPending: false,
            originalScreenshotJPEGData: nil,
            shownUserInk: nil,
            shownScreenGuidance: nil,
            shownNotepad: nil
        ))
        await textChatViewModel.waitForStreamWrites(inConversationWithIdentifier: recordedExchange.conversationIdentifier)
        return recordedExchange
    }

    @Test func deletingAQuestionDeletesItsAttachments() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let pendingAttachment = makePendingTextAttachment()
        let recordedExchange = await sentQuestionWithAFile(pendingAttachment, textChatViewModel: textChatViewModel, chatConversationStore: chatConversationStore)
        let questionOwner = ChatAttachmentOwner(streamIdentifier: ElfManager.mainElfIdentifier, messageIdentifier: recordedExchange.userMessageIdentifier)
        let savedFileURL = try #require(chatConversationStore.attachmentStore.savedFileURL(for: pendingAttachment.attachment, ownedBy: questionOwner))

        #expect(await textChatViewModel.deleteMessage(identifier: recordedExchange.userMessageIdentifier))

        #expect(!FileManager.default.fileExists(atPath: savedFileURL.path))
        #expect(chatConversationStore.attachmentStore.data(for: pendingAttachment.attachment, ownedBy: questionOwner) == nil)
    }

    @Test func clearingTheHistoryDeletesEveryAttachment() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        _ = await sentQuestionWithAFile(makePendingTextAttachment(), textChatViewModel: textChatViewModel, chatConversationStore: chatConversationStore)
        _ = await sentQuestionWithAFile(makePendingTextAttachment(named: "other.txt"), textChatViewModel: textChatViewModel, chatConversationStore: chatConversationStore)

        #expect(await textChatViewModel.clearHistory(ofElf: ElfManager.mainElfIdentifier, olderThan: nil))

        let attachmentFolders = (try? FileManager.default.contentsOfDirectory(atPath: isolatedChatStorage.attachmentsRootDirectoryURL.path)) ?? []
        #expect(attachmentFolders.isEmpty)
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

    @Test func theHistoryNamesAQuestionsAttachmentsButNeverCarriesTheirContent() {
        var conversation = ChatConversation()
        let pendingAttachment = makePendingTextAttachment(named: "notes.txt", text: "secret contents")
        conversation.appendExchange(userText: "summarize this", inputSource: .typed, attachments: [pendingAttachment.attachment])
        conversation.messages[1].text = "it's about lines"

        let sessionIdentifier = UUID()
        let records = conversation.messages.enumerated().map { messageIndex, message in
            ElfStreamMessageRecord(sequence: Int64(messageIndex + 1), sessionIdentifier: sessionIdentifier, turnReadOutsideContent: false, message: message)
        }
        let historyTurns = ElfStreamHistoryBuilder.carriedTurns(records: records, currentSessionIdentifier: sessionIdentifier, taskTitles: [:])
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
        let attachmentsRootDirectoryURL = isolatedChatStorage.attachmentsRootDirectoryURL
        let attachmentStore = ChatAttachmentStore(
            attachmentsDirectoryURL: { _ in attachmentsRootDirectoryURL },
            fileExists: fileExistsCallCounter.fileExists(atPath:)
        )
        let pendingAttachment = makePendingTextAttachment()
        let questionOwner = ChatAttachmentOwner(streamIdentifier: ElfManager.mainElfIdentifier, messageIdentifier: UUID())
        attachmentStore.keep(pendingAttachment, ownedBy: questionOwner)

        for _ in 0..<20 {
            _ = attachmentStore.savedFileURL(for: pendingAttachment.attachment, ownedBy: questionOwner)
            _ = attachmentStore.previewTarget(for: pendingAttachment.attachment, ownedBy: questionOwner)
        }
        #expect(fileExistsCallCounter.callCount == 0, "it wrote the file itself, so it knows it's there")
        #expect(attachmentStore.savedFileURL(for: pendingAttachment.attachment, ownedBy: questionOwner) != nil)

        // After a relaunch, each file is looked for once.
        let relaunchedFileExistsCallCounter = FileExistsCallCounter()
        let relaunchedAttachmentStore = ChatAttachmentStore(
            attachmentsDirectoryURL: { _ in attachmentsRootDirectoryURL },
            fileExists: relaunchedFileExistsCallCounter.fileExists(atPath:)
        )
        for _ in 0..<20 {
            _ = relaunchedAttachmentStore.previewTarget(for: pendingAttachment.attachment, ownedBy: questionOwner)
        }
        #expect(relaunchedFileExistsCallCounter.callCount == 1)

        // The stream store deleted the folder with the message; the attachment store forgets what it knew.
        try FileManager.default.removeItem(at: attachmentsRootDirectoryURL.appendingPathComponent(questionOwner.messageIdentifier.uuidString))
        relaunchedAttachmentStore.forgetAttachments(ofMessagesWithIdentifiers: [questionOwner.messageIdentifier], inStream: questionOwner.streamIdentifier)
        #expect(relaunchedAttachmentStore.savedFileURL(for: pendingAttachment.attachment, ownedBy: questionOwner) == nil)
    }

    @Test func aSentImagesThumbnailComesWithItAndAKeptOneIsMadeOffTheMainThread() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let pendingImageAttachment = try makePendingImageAttachment()
        let (conversation, userMessageIdentifier) = sendExchange(withAttachment: pendingImageAttachment, in: chatConversationStore)
        let questionOwner = owner(of: userMessageIdentifier, in: conversation)
        #expect(chatConversationStore.attachmentStore.cachedThumbnail(for: pendingImageAttachment.attachment, ownedBy: questionOwner) != nil)

        let reloadedStore = isolatedChatStorage.makeStore()
        #expect(reloadedStore.attachmentStore.cachedThumbnail(for: pendingImageAttachment.attachment, ownedBy: questionOwner) == nil)
        let loadedThumbnail = await reloadedStore.attachmentStore.loadThumbnail(for: pendingImageAttachment.attachment, ownedBy: questionOwner)
        #expect(loadedThumbnail != nil)
        #expect(reloadedStore.attachmentStore.cachedThumbnail(for: pendingImageAttachment.attachment, ownedBy: questionOwner) != nil)
    }

    @Test func forgettingAStreamsFilesForgetsTheirThumbnails() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let pendingImageAttachment = try makePendingImageAttachment()
        let (conversation, userMessageIdentifier) = sendExchange(withAttachment: pendingImageAttachment, in: chatConversationStore)
        let questionOwner = owner(of: userMessageIdentifier, in: conversation)
        #expect(chatConversationStore.attachmentStore.cachedThumbnail(for: pendingImageAttachment.attachment, ownedBy: questionOwner) != nil)

        chatConversationStore.attachmentStore.forgetAttachments(ofMessagesWithIdentifiers: nil, inStream: conversation.streamIdentifier)

        #expect(chatConversationStore.attachmentStore.cachedThumbnail(for: pendingImageAttachment.attachment, ownedBy: questionOwner) == nil)
    }

    // MARK: - Try again and failed turns


    @Test func tryAgainSaysPlainlyWhenAFileIsNoLongerKeptAndLeavesTheComposersWords() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        // The question's file was never kept (the chat wasn't saved, and elfhub quit since).
        let lostAttachment = makePendingTextAttachment(named: "budget.txt").attachment
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let failedExchange = textChatViewModel.beginExchange(userText: "what does this say?", inputSource: .typed, attachments: [lostAttachment])
        textChatViewModel.failExchange(failedExchange, with: URLError(.notConnectedToInternet))
        let failedReplyIdentifier = failedExchange.assistantMessageIdentifier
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
        let failedConversation = textChatViewModel.activeConversation
        let failedQuestion = try #require(failedConversation.messages.first { $0.id == failedExchange.userMessageIdentifier })
        #expect(failedQuestion.attachments.first?.deliveryNote == "Couldn't be read")

        let stoppedExchange = textChatViewModel.beginExchange(userText: "read it again", inputSource: .typed, attachments: [attachment])
        textChatViewModel.recordAttachmentDeliveryNotes([attachment.id: "Stopped at line 40 of 900"], for: stoppedExchange)
        textChatViewModel.saveInterruptedExchange(stoppedExchange, rawReplyTextSoFar: "It begins")
        let stoppedConversation = textChatViewModel.activeConversation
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

    // MARK: - The composer's files belong to their Elf's stream

    @Test func filesWaitingInTheComposerStayWithTheirElfsStream() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let fileForTheMainElf = makePendingTextAttachment(named: "for-main.txt")
        let fileForJuniper = makePendingTextAttachment(named: "for-juniper.txt")

        textChatViewModel.addAttachmentCandidates([.success(fileForTheMainElf)])
        textChatViewModel.selectElf(withIdentifier: "juniper")
        #expect(textChatViewModel.pendingAttachments.isEmpty, "a file meant for one Elf never goes with another's message")

        textChatViewModel.addAttachmentCandidates([.success(fileForJuniper)])
        textChatViewModel.showMainChat()
        #expect(textChatViewModel.pendingAttachments == [fileForTheMainElf])

        textChatViewModel.selectElf(withIdentifier: "juniper")
        #expect(textChatViewModel.pendingAttachments == [fileForJuniper])
    }
}
