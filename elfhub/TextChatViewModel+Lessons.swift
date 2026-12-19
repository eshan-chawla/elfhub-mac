//
//  TextChatViewModel+Lessons.swift
//  elfhub
//
//  "Keep as lesson" on a reply that drew on the screen (Show S5). After a
//  reply, the masked screenshot its marks were placed on, the marks and the
//  voice's audio are held in memory for the last few replies that drew; the
//  user's press keeps them beside the chat (`ChatConversationStore`), and the
//  reply then replays them in place (`SavedLessonReplayCard`). Nothing is
//  ever kept without that press, and replay sends nothing.
//

import Combine
import Foundation

/// What a reply offers about lessons.
enum ReplyLessonOffer: Equatable {
    /// It drew nothing this session, or was kept already, or was let go.
    case none
    /// It's still speaking: the rest of its audio isn't in yet.
    case waitingForSpeech
    case available
    /// The press is being handled.
    case keeping
}

extension TextChatViewModel {
    /// Replies holding a screenshot and audio in memory at once.
    static let maximumRepliesHoldingLessonMaterial = 5

    func lessonOffer(forReplyWithIdentifier replyIdentifier: UUID) -> ReplyLessonOffer {
        if replyIdentifiersKeepingLesson.contains(replyIdentifier) { return .keeping }
        guard let lessonMaterial = lessonMaterialByReplyIdentifier[replyIdentifier] else { return .none }
        return lessonMaterial.isReadyToKeep ? .available : .waitingForSpeech
    }

    func lessonNotice(forReplyWithIdentifier replyIdentifier: UUID) -> String? {
        lessonNoticeByReplyIdentifier[replyIdentifier]
    }

    /// Keeps the reply's lesson: masks the screenshot again, compacts the
    /// audio, checks both caps, stores the files and saves the chat. Says why
    /// under the reply when it can't. Keeps run one at a time, each after
    /// the one before has stored its files, so two can never both pass the
    /// total cap against the same free space.
    func keepLesson(
        forReplyWithIdentifier replyIdentifier: UUID,
        screenshotMasker: @escaping (Data) async -> Data = SavedLessonKeeper.defaultScreenshotMasker,
        audioCompressor injectedAudioCompressor: ((Data) async -> CompactLessonAudio?)? = nil,
        maximumTotalSizeInBytes: Int64 = SavedLessonLimits.maximumTotalSizeInBytes
    ) async {
        guard lessonOffer(forReplyWithIdentifier: replyIdentifier) == .available,
              let lessonMaterial = lessonMaterialByReplyIdentifier[replyIdentifier] else { return }
        lessonNoticeByReplyIdentifier[replyIdentifier] = nil
        replyIdentifiersKeepingLesson.insert(replyIdentifier)
        defer { replyIdentifiersKeepingLesson.remove(replyIdentifier) }

        let previousLessonKeep = lessonKeepingQueueTail
        let thisLessonKeep = Task { [weak self] in
            await previousLessonKeep?.value
            await self?.keepHeldLesson(
                lessonMaterial,
                replyIdentifier: replyIdentifier,
                screenshotMasker: screenshotMasker,
                injectedAudioCompressor: injectedAudioCompressor,
                maximumTotalSizeInBytes: maximumTotalSizeInBytes
            )
        }
        lessonKeepingQueueTail = thisLessonKeep
        await thisLessonKeep.value
    }

    private func keepHeldLesson(
        _ lessonMaterial: ReplyLessonMaterial,
        replyIdentifier: UUID,
        screenshotMasker: (Data) async -> Data,
        injectedAudioCompressor: ((Data) async -> CompactLessonAudio?)?,
        maximumTotalSizeInBytes: Int64
    ) async {
        // With "Save chats" off, no voice audio may touch the disk, not even
        // a work file to transcode it: it's kept in memory as it came.
        let mayWriteTemporaryFiles = chatConversationStore.isSavingChatsEnabled
        let audioCompressor = injectedAudioCompressor ?? { audioData in
            await SavedLessonAudioCompressor.compactAudio(from: audioData, mayWriteTemporaryFiles: mayWriteTemporaryFiles)
        }

        let keepResult = await SavedLessonKeeper.makeLesson(
            screen: lessonMaterial.screen,
            sentences: lessonMaterial.sentences,
            screenshotMasker: screenshotMasker,
            audioCompressor: audioCompressor
        )
        let keptLessonFiles: SavedLessonKeeper.KeptLessonFiles
        switch keepResult {
        case let .failure(keepFailure):
            lessonNoticeByReplyIdentifier[replyIdentifier] = keepFailure.explanation
            return
        case let .success(madeLessonFiles):
            keptLessonFiles = madeLessonFiles
        }

        // The chat may have been deleted (alone, or with Delete all chats)
        // before the press or while the lesson was made. Every chat with a
        // reply is in the store, Save chats on or off, so a chat that isn't
        // there is gone: keeping it would save it back.
        let conversationIdentifier = lessonMaterial.conversationIdentifier
        guard chatConversationStore.conversation(withIdentifier: conversationIdentifier)?
                .messages.contains(where: { $0.id == replyIdentifier }) == true else {
            forgetLessonMaterial(ofReplyWithIdentifier: replyIdentifier)
            lessonNoticeByReplyIdentifier[replyIdentifier] = SavedLessonKeeper.KeepFailure.chatDeleted.explanation
            return
        }
        guard SavedLessonLimits.fitsInTotal(
            newLessonSizeInBytes: keptLessonFiles.lesson.sizeInBytes,
            storedLessonsSizeInBytes: chatConversationStore.lessonStorageSizeInBytes(),
            maximumTotalSizeInBytes: maximumTotalSizeInBytes
        ) else {
            lessonNoticeByReplyIdentifier[replyIdentifier] = SavedLessonKeeper.KeepFailure
                .noRoomLeft(maximumTotalSizeInBytes: maximumTotalSizeInBytes)
                .explanation
            return
        }
        guard chatConversationStore.saveLessonFiles(keptLessonFiles, conversationIdentifier: conversationIdentifier) else {
            lessonNoticeByReplyIdentifier[replyIdentifier] = SavedLessonKeeper.KeepFailure.couldntSave.explanation
            return
        }
        updateConversation(withIdentifier: conversationIdentifier, savingToDisk: true) { conversation in
            conversation.recordKeptLesson(keptLessonFiles.lesson, assistantMessageIdentifier: replyIdentifier)
        }
        forgetLessonMaterial(ofReplyWithIdentifier: replyIdentifier)
    }

    /// Removes a kept lesson from its reply and this Mac; the reply stays.
    func removeLesson(forReplyWithIdentifier replyIdentifier: UUID) {
        guard let keptLesson = activeConversation.messages.first(where: { $0.id == replyIdentifier })?.keptLesson else { return }
        chatConversationStore.deleteLessonFiles(lessonIdentifier: keptLesson.id, conversationIdentifier: activeConversation.id)
        updateConversation(withIdentifier: activeConversation.id, savingToDisk: true) { conversation in
            conversation.recordKeptLesson(nil, assistantMessageIdentifier: replyIdentifier)
        }
    }

    /// One of a kept lesson's files in the chat on screen.
    func lessonFileData(named fileName: String, of keptLesson: SavedLesson) -> Data? {
        chatConversationStore.lessonFileData(
            named: fileName,
            lessonIdentifier: keptLesson.id,
            conversationIdentifier: activeConversation.id
        )
    }

    /// What the chat on screen's replay card reads its lesson's files with.
    func lessonFileReader(for keptLesson: SavedLesson) -> LessonFileReading {
        ChatLessonFileReader(
            chatConversationStore: chatConversationStore,
            lessonIdentifier: keptLesson.id,
            conversationIdentifier: activeConversation.id
        )
    }

    // MARK: Holding material

    /// After a reply that drew: holds what it could be kept with. Only the
    /// newest few are held; older ones are let go.
    func holdLessonMaterial(of turnResult: CompanionTurnPipeline.TurnResult, for recordedExchange: RecordedExchange) {
        guard let lessonScreen = turnResult.lessonScreen else { return }
        let replyIdentifier = recordedExchange.assistantMessageIdentifier
        let lessonMaterial = ReplyLessonMaterial(
            conversationIdentifier: recordedExchange.conversationIdentifier,
            replyMessageIdentifier: replyIdentifier,
            screen: lessonScreen,
            spokenText: turnResult.spokenText,
            speechRecording: turnResult.replySpeechRecording
        )
        if let speechRecording = turnResult.replySpeechRecording, !speechRecording.isFinished {
            // "Keep as lesson" turns on once the reply finishes speaking.
            speechRecording.onFinished = { [weak self] in
                self?.objectWillChange.send()
            }
        }
        lessonMaterialByReplyIdentifier[replyIdentifier] = lessonMaterial
        replyIdentifiersHoldingLessonMaterial.removeAll { $0 == replyIdentifier }
        replyIdentifiersHoldingLessonMaterial.append(replyIdentifier)
        while replyIdentifiersHoldingLessonMaterial.count > Self.maximumRepliesHoldingLessonMaterial {
            let oldestReplyIdentifier = replyIdentifiersHoldingLessonMaterial.removeFirst()
            lessonMaterialByReplyIdentifier[oldestReplyIdentifier] = nil
        }
    }

    func dropLessonMaterial(ofConversationWithIdentifier conversationIdentifier: UUID) {
        let droppedReplyIdentifiers = lessonMaterialByReplyIdentifier.values
            .filter { $0.conversationIdentifier == conversationIdentifier }
            .map(\.replyMessageIdentifier)
        for droppedReplyIdentifier in droppedReplyIdentifiers {
            forgetLessonMaterial(ofReplyWithIdentifier: droppedReplyIdentifier)
        }
    }

    /// Every chat was deleted: nothing held is kept for any of them.
    func dropAllLessonMaterial() {
        lessonMaterialByReplyIdentifier = [:]
        replyIdentifiersHoldingLessonMaterial = []
    }

    private func forgetLessonMaterial(ofReplyWithIdentifier replyIdentifier: UUID) {
        lessonMaterialByReplyIdentifier[replyIdentifier] = nil
        replyIdentifiersHoldingLessonMaterial.removeAll { $0 == replyIdentifier }
    }
}

/// A kept lesson's files in its chat's lesson folder (or in memory while
/// "Save chats" is off), through the chat store.
struct ChatLessonFileReader: LessonFileReading {
    let chatConversationStore: ChatConversationStore
    let lessonIdentifier: UUID
    let conversationIdentifier: UUID

    func lessonFileData(named fileName: String) -> Data? {
        chatConversationStore.lessonFileData(
            named: fileName,
            lessonIdentifier: lessonIdentifier,
            conversationIdentifier: conversationIdentifier
        )
    }
}
