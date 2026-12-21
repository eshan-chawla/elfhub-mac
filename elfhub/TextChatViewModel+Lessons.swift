//
//  TextChatViewModel+Lessons.swift
//  elfhub
//
//  Lessons in the chat (Show S5). After a reply that drew on the screen, the
//  masked screenshot its marks were placed on, the marks and the voice's
//  audio are held in memory for the last few replies that drew. While "Keep
//  drawn answers as lessons" is on (the default) the reply is kept as a
//  lesson as soon as it finishes speaking; off, the user's "Keep as lesson"
//  press keeps it. Either way it is kept beside the chat
//  (`ChatConversationStore`), following "Save chats", and the reply offers
//  Pin and Replay (`SavedLessonReplayCard`). Past the caps the oldest
//  unpinned lessons make room; pinned ones never do. A reply that replayed or
//  built on a lesson through the `lesson` tool shows its replay, or "Play the
//  original". Replay sends nothing.
//

import Combine
import Foundation
import os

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

/// Which lesson card under a reply: the lesson kept from the reply itself,
/// or the one it replayed or built on (a reply that built on a lesson and
/// drew has both).
enum ReplyLessonCard: Hashable {
    case ownLesson
    case linkedLesson
}

struct ReplyLessonCardKey: Hashable {
    let replyIdentifier: UUID
    let card: ReplyLessonCard
}

/// The window a lesson replay the user asked for plays in. A replay starts
/// only while its card is on screen, so when the Elf replays a lesson while
/// its chat isn't showing, the main window comes forward on that chat — as
/// opening a chat from a link does.
@MainActor
protocol LessonReplayWindowPresenting: AnyObject {
    /// Whether this chat is what a window on screen shows now: the compact
    /// chat window, or the main window on the chat (a side Elf's: its page's
    /// Chat tab) — not Settings, an Elf's Work tab or another chat.
    func isShowingConversation(withIdentifier conversationIdentifier: UUID) -> Bool
    /// The main window, in front, on the chat (a side Elf's: its page's Chat
    /// tab), switching to it from whatever page or chat it showed.
    func bringMainWindowForward(onConversationWithIdentifier conversationIdentifier: UUID, elfIdentifier: String?)
}

/// A reply that used a kept lesson through the `lesson` tool.
enum ReplyLessonLink: Equatable {
    /// It replayed the lesson: its card opens under the reply.
    case replaying(SavedLesson, conversationIdentifier: UUID, lessonReplyIdentifier: UUID)
    /// It built on the lesson: "Play the original" under the reply.
    case playTheOriginal(SavedLesson, conversationIdentifier: UUID, lessonReplyIdentifier: UUID)

    var lesson: SavedLesson {
        switch self {
        case let .replaying(lesson, _, _), let .playTheOriginal(lesson, _, _): return lesson
        }
    }

    var conversationIdentifier: UUID {
        switch self {
        case let .replaying(_, conversationIdentifier, _), let .playTheOriginal(_, conversationIdentifier, _): return conversationIdentifier
        }
    }

    /// The reply the lesson is kept on (its files are beside it).
    var lessonReplyIdentifier: UUID {
        switch self {
        case let .replaying(_, _, lessonReplyIdentifier), let .playTheOriginal(_, _, lessonReplyIdentifier): return lessonReplyIdentifier
        }
    }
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

    /// The user's press: keeps the reply's lesson, pinned (they chose it).
    /// Masks the screenshot again, compacts the audio, checks the caps
    /// (making room by dropping the oldest unpinned lessons), stores the
    /// files and saves the chat. Says why under the reply when it can't.
    func keepLesson(
        forReplyWithIdentifier replyIdentifier: UUID,
        screenshotMasker: ((Data) async -> Data)? = nil,
        audioCompressor injectedAudioCompressor: ((Data) async -> CompactLessonAudio?)? = nil,
        maximumTotalSizeInBytes: Int64? = nil
    ) async {
        guard lessonOffer(forReplyWithIdentifier: replyIdentifier) == .available,
              let lessonMaterial = lessonMaterialByReplyIdentifier[replyIdentifier] else { return }
        lessonNoticeByReplyIdentifier[replyIdentifier] = nil
        replyIdentifiersKeepingLesson.insert(replyIdentifier)
        defer { replyIdentifiersKeepingLesson.remove(replyIdentifier) }
        var caps = lessonCaps
        if let maximumTotalSizeInBytes {
            caps.maximumTotalSizeInBytes = maximumTotalSizeInBytes
        }
        let thisLessonKeep = enqueueLessonKeep(
            lessonMaterial,
            replyIdentifier: replyIdentifier,
            isAutomatic: false,
            screenshotMasker: screenshotMasker ?? lessonScreenshotMaskerForKeeping,
            injectedAudioCompressor: injectedAudioCompressor ?? lessonAudioCompressorForKeeping,
            caps: caps
        )
        await thisLessonKeep.value
    }

    /// Keeps run one at a time, each after the one before has stored its
    /// files, so two can never both pass the caps against the same space.
    /// The queue's tail is set at once, so a test can wait for it.
    private func enqueueLessonKeep(
        _ lessonMaterial: ReplyLessonMaterial,
        replyIdentifier: UUID,
        isAutomatic: Bool,
        screenshotMasker: @escaping (Data) async -> Data,
        injectedAudioCompressor: ((Data) async -> CompactLessonAudio?)?,
        caps: SavedLessonCaps
    ) -> Task<Void, Never> {
        let previousLessonKeep = lessonKeepingQueueTail
        let thisLessonKeep = Task { [weak self] in
            await previousLessonKeep?.value
            await self?.keepHeldLesson(
                lessonMaterial,
                replyIdentifier: replyIdentifier,
                isAutomatic: isAutomatic,
                screenshotMasker: screenshotMasker,
                injectedAudioCompressor: injectedAudioCompressor,
                caps: caps
            )
            // The press clears its own mark when it's done waiting.
            if isAutomatic {
                self?.replyIdentifiersKeepingLesson.remove(replyIdentifier)
            }
        }
        lessonKeepingQueueTail = thisLessonKeep
        return thisLessonKeep
    }

    /// A reply that drew finished speaking: kept without a press while the
    /// switch is on. Nothing is said when it can't be kept (too long, no
    /// screenshot, only pinned lessons fill the space, its chat is gone).
    private func keepLessonAutomatically(forReplyWithIdentifier replyIdentifier: UUID) {
        guard chatConversationStore.isKeepingDrawnAnswersAsLessonsEnabled,
              lessonOffer(forReplyWithIdentifier: replyIdentifier) == .available,
              let lessonMaterial = lessonMaterialByReplyIdentifier[replyIdentifier] else { return }
        // Held from here, so neither a second finish nor a press keeps it twice.
        replyIdentifiersKeepingLesson.insert(replyIdentifier)
        _ = enqueueLessonKeep(
            lessonMaterial,
            replyIdentifier: replyIdentifier,
            isAutomatic: true,
            screenshotMasker: lessonScreenshotMaskerForKeeping,
            injectedAudioCompressor: lessonAudioCompressorForKeeping,
            caps: lessonCaps
        )
    }

    private func keepHeldLesson(
        _ lessonMaterial: ReplyLessonMaterial,
        replyIdentifier: UUID,
        isAutomatic: Bool,
        screenshotMasker: (Data) async -> Data,
        injectedAudioCompressor: ((Data) async -> CompactLessonAudio?)?,
        caps: SavedLessonCaps
    ) async {
        // A lesson kept automatically says nothing when it isn't kept.
        func tellWhyItWasntKept(_ keepFailure: SavedLessonKeeper.KeepFailure) {
            guard !isAutomatic else { return }
            lessonNoticeByReplyIdentifier[replyIdentifier] = keepFailure.explanation
        }
        func letItGo(_ keepFailure: SavedLessonKeeper.KeepFailure) {
            if isAutomatic { forgetLessonMaterial(ofReplyWithIdentifier: replyIdentifier) }
            tellWhyItWasntKept(keepFailure)
        }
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
            audioCompressor: audioCompressor,
            maximumLessonSizeInBytes: caps.maximumLessonSizeInBytes
        )
        var keptLessonFiles: SavedLessonKeeper.KeptLessonFiles
        switch keepResult {
        case let .failure(keepFailure):
            letItGo(keepFailure)
            return
        case let .success(madeLessonFiles):
            keptLessonFiles = madeLessonFiles
        }
        let lessonToKeep: SavedLesson = {
            var lesson = keptLessonFiles.lesson
            lesson.title = lessonMaterial.title
            // The user's press pins it; one kept automatically may make room later.
            lesson.isPinned = !isAutomatic
            return lesson
        }()
        keptLessonFiles = SavedLessonKeeper.KeptLessonFiles(lesson: lessonToKeep, fileDataByName: keptLessonFiles.fileDataByName)

        // The reply may have been deleted (alone, or with its Elf's history)
        // before the press or while the lesson was made: keeping it would
        // save it back. A reply is in its stream's loaded window for as long
        // as it exists this launch.
        let conversationIdentifier = lessonMaterial.conversationIdentifier
        guard let streamIdentifier = streamIdentifier(forConversationIdentifier: conversationIdentifier) else {
            forgetLessonMaterial(ofReplyWithIdentifier: replyIdentifier)
            tellWhyItWasntKept(.chatDeleted)
            return
        }
        func replyStillExists() -> Bool {
            loadedStreamWindow(forStreamIdentifier: streamIdentifier)?
                .messages.contains(where: { $0.id == replyIdentifier }) == true
        }
        guard replyStillExists() else {
            forgetLessonMaterial(ofReplyWithIdentifier: replyIdentifier)
            tellWhyItWasntKept(.chatDeleted)
            return
        }

        // Room is made only for a lesson that will be kept: measure, choose
        // what goes, store the new lesson's files, and only then drop the
        // chosen ones. A failed measure or write drops nothing.
        let isKeptInMemory = !chatConversationStore.isSavingChatsEnabled
        guard let storedLessonsSizeInBytes = await chatConversationStore.lessonStorageSizeInBytesMeasuredOffTheMainActor(),
              let keptLessonsOnThisMac = await allKeptLessons() else {
            letItGo(.couldntSave)
            return
        }
        guard let lessonsToDrop = lessonsToDrop(
            makingRoomForLessonOfSizeInBytes: lessonToKeep.sizeInBytes,
            storedLessonsSizeInBytes: storedLessonsSizeInBytes,
            keptLessonsOnThisMac: keptLessonsOnThisMac,
            isKeptInMemory: isKeptInMemory,
            caps: caps
        ) else {
            letItGo(.noRoomLeft(maximumTotalSizeInBytes: isKeptInMemory
                ? min(caps.maximumTotalSizeInBytes, caps.maximumInMemorySizeInBytes)
                : caps.maximumTotalSizeInBytes))
            return
        }
        guard await chatConversationStore.saveLessonFilesOffTheMainActor(
            keptLessonFiles,
            replyIdentifier: replyIdentifier,
            streamIdentifier: streamIdentifier
        ) else {
            letItGo(.couldntSave)
            return
        }
        // The chat may have gone while the files were written.
        guard replyStillExists() else {
            await chatConversationStore.deleteLessonFilesOffTheMainActor(
                lessonIdentifier: lessonToKeep.id,
                replyIdentifier: replyIdentifier,
                streamIdentifier: streamIdentifier
            )
            forgetLessonMaterial(ofReplyWithIdentifier: replyIdentifier)
            tellWhyItWasntKept(.chatDeleted)
            return
        }
        await drop(lessonsToDrop, keptLessonsOnThisMac: keptLessonsOnThisMac)
        updateConversation(withIdentifier: conversationIdentifier, savingToDisk: true) { conversation in
            conversation.recordKeptLesson(lessonToKeep, assistantMessageIdentifier: replyIdentifier)
        }
        forgetLessonMaterial(ofReplyWithIdentifier: replyIdentifier)
    }

    /// The oldest unpinned lessons to drop so a lesson of this size fits the
    /// total size and the count — and, held in memory while "Save chats" is
    /// off, the memory cap, which only lessons in memory free (pinned ones
    /// count there and are never dropped). Nil when it can't fit.
    private func lessonsToDrop(
        makingRoomForLessonOfSizeInBytes newLessonSizeInBytes: Int64,
        storedLessonsSizeInBytes: Int64,
        keptLessonsOnThisMac: KeptLessonsOnThisMac,
        isKeptInMemory: Bool,
        caps: SavedLessonCaps
    ) -> [SavedLessonCatalogEntry]? {
        let storedLessons = keptLessonsOnThisMac.lessons
        guard let lessonsToDropForTheTotal = SavedLessonSpace.lessonsToDrop(
            makingRoomForLessonOfSizeInBytes: newLessonSizeInBytes,
            storedLessons: storedLessons,
            storedLessonsSizeInBytes: storedLessonsSizeInBytes,
            caps: caps
        ) else { return nil }
        guard isKeptInMemory else { return lessonsToDropForTheTotal }
        let lessonIdentifiersDroppedForTheTotal = Set(lessonsToDropForTheTotal.map(\.lesson.id))
        let remainingLessonsInMemory = storedLessons.filter { storedLesson in
            !lessonIdentifiersDroppedForTheTotal.contains(storedLesson.lesson.id)
                && lessonIsKeptInMemory(storedLesson, keptLessonsOnThisMac: keptLessonsOnThisMac)
        }
        let sizeFreedInMemoryForTheTotal = lessonsToDropForTheTotal
            .filter { droppedLesson in
                lessonIsKeptInMemory(droppedLesson, keptLessonsOnThisMac: keptLessonsOnThisMac)
            }
            .reduce(Int64(0)) { $0 + $1.lesson.sizeInBytes }
        var memoryCaps = caps
        memoryCaps.maximumTotalSizeInBytes = caps.maximumInMemorySizeInBytes
        memoryCaps.maximumLessonCount = Int.max
        guard let lessonsToDropForMemory = SavedLessonSpace.lessonsToDrop(
            makingRoomForLessonOfSizeInBytes: newLessonSizeInBytes,
            storedLessons: remainingLessonsInMemory,
            storedLessonsSizeInBytes: chatConversationStore.lessonFilesKeptInMemorySizeInBytes - sizeFreedInMemoryForTheTotal,
            caps: memoryCaps
        ) else { return nil }
        return lessonsToDropForTheTotal + lessonsToDropForMemory
    }

    /// Drops lessons chosen to make room: their record on the reply, in its store (loaded or not), then their files.
    /// One pinned since it was chosen, or already gone, stays. The check and the change are one step on the stream,
    /// after every write asked of it before, so a pin still on its way is seen.
    private func drop(_ lessonsToDrop: [SavedLessonCatalogEntry], keptLessonsOnThisMac: KeptLessonsOnThisMac) async {
        for lessonToDrop in lessonsToDrop {
            guard let streamIdentifier = keptLessonsOnThisMac.streamIdentifier(of: lessonToDrop) else { continue }
            let replyIdentifier = lessonToDrop.replyIdentifier
            let lessonIdentifier = lessonToDrop.lesson.id
            let recordWasCleared = (try? await streamLibrary.perform(onStreamOf: streamIdentifier) { store -> Bool in
                let replyRecords = try await store.messages(around: replyIdentifier, radius: 0)
                guard var reply = replyRecords.first(where: { $0.message.id == replyIdentifier })?.message,
                      let currentLesson = reply.keptLesson,
                      currentLesson.id == lessonIdentifier,
                      !currentLesson.isPinned else { return false }
                reply.keptLesson = nil
                try await store.update(reply)
                return true
            }) ?? false
            guard recordWasCleared else { continue }
            forgetKeptLessonInLoadedWindow(ofReplyWithIdentifier: replyIdentifier, inStream: streamIdentifier)
            await chatConversationStore.deleteLessonFilesOffTheMainActor(
                lessonIdentifier: lessonIdentifier,
                replyIdentifier: replyIdentifier,
                streamIdentifier: streamIdentifier
            )
        }
    }

    private func lessonIsKeptInMemory(_ storedLesson: SavedLessonCatalogEntry, keptLessonsOnThisMac: KeptLessonsOnThisMac) -> Bool {
        guard let streamIdentifier = keptLessonsOnThisMac.streamIdentifier(of: storedLesson) else { return false }
        return chatConversationStore.lessonIsKeptInMemory(
            lessonIdentifier: storedLesson.lesson.id,
            replyIdentifier: storedLesson.replyIdentifier,
            streamIdentifier: streamIdentifier
        )
    }

    /// Every kept lesson, read from every stream's store (`ElfStreamLibrary.everyStreamIdentifier`: each Elf's folder,
    /// on the roster or not, and the stores open in memory), not only the pages loaded this launch: the count and the
    /// size caps cover lessons on replies no window shows. Nil when a store couldn't be read, so nothing is dropped
    /// on a partial list.
    private func allKeptLessons() async -> KeptLessonsOnThisMac? {
        var keptLessonsOnThisMac = KeptLessonsOnThisMac()
        for streamIdentifier in streamLibrary.everyStreamIdentifier() {
            guard let lessonRecords = try? await streamLibrary.perform(onStreamOf: streamIdentifier, { store in
                try await store.messagesWithKeptLessons()
            }) else {
                companionLogger.error("A stream's kept lessons couldn't be read, so no lesson was dropped to make room")
                return nil
            }
            let conversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: streamIdentifier)
            keptLessonsOnThisMac.streamIdentifierByConversationIdentifier[conversationIdentifier] = streamIdentifier
            for lessonRecord in lessonRecords {
                guard let keptLesson = lessonRecord.message.keptLesson else { continue }
                keptLessonsOnThisMac.lessons.append(SavedLessonCatalogEntry(
                    conversationIdentifier: conversationIdentifier,
                    replyIdentifier: lessonRecord.message.id,
                    lesson: keptLesson
                ))
            }
        }
        return keptLessonsOnThisMac
    }

    /// The lessons kept in the stream of the Elf answering a turn, read from its store after every write asked of it
    /// (so a lesson on a reply no page shows is listed too, and a deleted reply's is gone). The index a turn gets
    /// picks at most three of these by the words they share with the request (`SavedLessonIndex`). Empty when the
    /// store can't be read.
    func lessonCatalog(forSpeakingElfIdentifier speakingElfIdentifier: String) async -> [SavedLessonCatalogEntry] {
        guard let lessonRecords = try? await streamLibrary.perform(onStreamOf: speakingElfIdentifier, { store in
            try await store.messagesWithKeptLessons()
        }) else { return [] }
        let streamConversationIdentifier = ElfStreamLibrary.conversationIdentifier(forElf: speakingElfIdentifier)
        return lessonRecords.compactMap { lessonRecord in
            lessonRecord.message.keptLesson.map { keptLesson in
                SavedLessonCatalogEntry(
                    conversationIdentifier: streamConversationIdentifier,
                    replyIdentifier: lessonRecord.message.id,
                    lesson: keptLesson
                )
            }
        }
    }

    /// Pin or unpin the lesson kept on a reply of the stream on screen.
    func setLessonPinned(_ isPinned: Bool, forReplyWithIdentifier replyIdentifier: UUID) {
        guard var keptLesson = activeConversation.messages.first(where: { $0.id == replyIdentifier })?.keptLesson,
              keptLesson.isPinned != isPinned else { return }
        keptLesson.isPinned = isPinned
        updateConversation(withIdentifier: activeConversation.id, savingToDisk: true) { conversation in
            conversation.recordKeptLesson(keptLesson, assistantMessageIdentifier: replyIdentifier)
        }
    }

    /// Removes a kept lesson from its reply and this Mac; the reply stays.
    func removeLesson(forReplyWithIdentifier replyIdentifier: UUID) {
        guard let keptLesson = activeConversation.messages.first(where: { $0.id == replyIdentifier })?.keptLesson else { return }
        chatConversationStore.deleteLessonFiles(
            lessonIdentifier: keptLesson.id,
            replyIdentifier: replyIdentifier,
            streamIdentifier: activeConversation.streamIdentifier
        )
        updateConversation(withIdentifier: activeConversation.id, savingToDisk: true) { conversation in
            conversation.recordKeptLesson(nil, assistantMessageIdentifier: replyIdentifier)
        }
        hideLessonReplay(forReplyWithIdentifier: replyIdentifier, card: .ownLesson)
    }

    /// One of the files of the lesson kept on a reply of the stream on screen.
    func lessonFileData(named fileName: String, of keptLesson: SavedLesson, replyIdentifier: UUID) -> Data? {
        chatConversationStore.lessonFileData(
            named: fileName,
            lessonIdentifier: keptLesson.id,
            replyIdentifier: replyIdentifier,
            streamIdentifier: activeConversation.streamIdentifier
        )
    }

    /// What a replay card reads its lesson's files with: the lesson on one of the stream on screen's replies, or one
    /// on another stream's reply for a lesson a reply replayed or built on.
    func lessonFileReader(
        for keptLesson: SavedLesson,
        replyIdentifier: UUID,
        inConversationWithIdentifier conversationIdentifier: UUID? = nil
    ) -> LessonFileReading {
        let streamIdentifier = conversationIdentifier.flatMap(streamIdentifier(forConversationIdentifier:))
            ?? activeConversation.streamIdentifier
        return ChatLessonFileReader(
            chatConversationStore: chatConversationStore,
            lessonIdentifier: keptLesson.id,
            replyIdentifier: replyIdentifier,
            streamIdentifier: streamIdentifier
        )
    }

    // MARK: Replay under a reply

    func isLessonReplayShown(forReplyWithIdentifier replyIdentifier: UUID, card: ReplyLessonCard) -> Bool {
        lessonCardsShowingReplay.contains(ReplyLessonCardKey(replyIdentifier: replyIdentifier, card: card))
    }

    /// Replay (or "Play the original") pressed: the card opens and plays.
    func showLessonReplay(forReplyWithIdentifier replyIdentifier: UUID, card: ReplyLessonCard) {
        let lessonCardKey = ReplyLessonCardKey(replyIdentifier: replyIdentifier, card: card)
        lessonCardsShowingReplay.insert(lessonCardKey)
        lessonCardsWaitingToStartReplay.insert(lessonCardKey)
    }

    func hideLessonReplay(forReplyWithIdentifier replyIdentifier: UUID, card: ReplyLessonCard) {
        let lessonCardKey = ReplyLessonCardKey(replyIdentifier: replyIdentifier, card: card)
        lessonCardsShowingReplay.remove(lessonCardKey)
        lessonCardsWaitingToStartReplay.remove(lessonCardKey)
    }

    func isLessonReplayWaitingToStart(forReplyWithIdentifier replyIdentifier: UUID, card: ReplyLessonCard) -> Bool {
        lessonCardsWaitingToStartReplay.contains(ReplyLessonCardKey(replyIdentifier: replyIdentifier, card: card))
    }

    /// Whether the reply's open card should start playing now; answers yes
    /// once per request.
    func takeLessonReplayStartRequest(forReplyWithIdentifier replyIdentifier: UUID, card: ReplyLessonCard) -> Bool {
        lessonCardsWaitingToStartReplay.remove(ReplyLessonCardKey(replyIdentifier: replyIdentifier, card: card)) != nil
    }

    /// The kept lesson a reply replayed or built on, while it is still kept.
    func lessonLink(forReplyWithIdentifier replyIdentifier: UUID) -> ReplyLessonLink? {
        lessonLink(forReplyWithIdentifier: replyIdentifier, inConversationWithIdentifier: activeConversation.id)
    }

    /// The same for a reply of any chat (the user may have opened another
    /// while the reply was being said).
    func lessonLink(forReplyWithIdentifier replyIdentifier: UUID, inConversationWithIdentifier replyConversationIdentifier: UUID) -> ReplyLessonLink? {
        let replyConversation = loadedWindow(forConversationIdentifier: replyConversationIdentifier)
        guard let lessonUse = replyConversation?.messages.first(where: { $0.id == replyIdentifier })?.lessonUse else { return nil }
        let lessonConversation = loadedWindow(forConversationIdentifier: lessonUse.conversationIdentifier)
        guard let lessonReply = lessonConversation?.messages.first(where: { $0.keptLesson?.id == lessonUse.lessonIdentifier }),
              let keptLesson = lessonReply.keptLesson else { return nil }
        switch lessonUse.mode {
        case .replay:
            return .replaying(keptLesson, conversationIdentifier: lessonUse.conversationIdentifier, lessonReplyIdentifier: lessonReply.id)
        case .buildOn:
            return .playTheOriginal(keptLesson, conversationIdentifier: lessonUse.conversationIdentifier, lessonReplyIdentifier: lessonReply.id)
        }
    }

    /// The Elf replayed a lesson: its card opens under the reply and starts
    /// once the reply's own voice is said through, so the two never talk at
    /// once. A reply the user stopped (or whose voice was cut off: Esc,
    /// push-to-talk, hands-free speech, the next turn) leaves the card
    /// waiting for a press; so does the next question beginning first.
    func openReplayedLesson(of turnResult: CompanionTurnPipeline.TurnResult, for recordedExchange: RecordedExchange, wasStoppedByUser: Bool) {
        guard turnResult.lessonUse?.mode == .replay else { return }
        let lessonCardKey = ReplyLessonCardKey(replyIdentifier: recordedExchange.assistantMessageIdentifier, card: .linkedLesson)
        lessonCardsShowingReplay.insert(lessonCardKey)
        guard !wasStoppedByUser else { return }
        let exchangeGenerationOfTheReply = lessonReplayExchangeGeneration
        let followedOutsideContent = turnResult.lessonUseFollowedOutsideContent
        let startWhenSaidThrough: (SpeechUtteranceEnding) -> Void = { [weak self] utteranceEnding in
            guard let self,
                  utteranceEnding == .saidThrough,
                  // A newer question began: this reply's replay never starts by itself.
                  exchangeGenerationOfTheReply == self.lessonReplayExchangeGeneration else { return }
            self.startRequestedReplay(lessonCardKey, of: recordedExchange, followedOutsideContent: followedOutsideContent)
        }
        guard let speechRecording = turnResult.replySpeechRecording else {
            // Voice off: the reply was complete when its turn was.
            startWhenSaidThrough(.saidThrough)
            return
        }
        if let utteranceEnding = speechRecording.ending {
            startWhenSaidThrough(utteranceEnding)
        } else {
            speechRecording.addFinishedHandler(startWhenSaidThrough)
        }
    }

    /// The replay starts as soon as its card is on screen: at once when its
    /// chat shows; else the main window comes forward on that chat — unless
    /// the turn had read outside content before the lesson call, when the
    /// card waits for the user's press instead. Never for a gone lesson.
    private func startRequestedReplay(_ lessonCardKey: ReplyLessonCardKey, of recordedExchange: RecordedExchange, followedOutsideContent: Bool) {
        let conversationIdentifier = recordedExchange.conversationIdentifier
        guard case .replaying = lessonLink(
            forReplyWithIdentifier: recordedExchange.assistantMessageIdentifier,
            inConversationWithIdentifier: conversationIdentifier
        ) else { return }
        if let lessonReplayWindowPresenter, !lessonReplayWindowPresenter.isShowingConversation(withIdentifier: conversationIdentifier) {
            guard !followedOutsideContent else { return }
            let elfIdentifier = loadedWindow(forConversationIdentifier: conversationIdentifier)?.elfIdentifier
            lessonReplayWindowPresenter.bringMainWindowForward(onConversationWithIdentifier: conversationIdentifier, elfIdentifier: elfIdentifier)
        }
        lessonCardsWaitingToStartReplay.insert(lessonCardKey)
    }

    // MARK: Holding material

    /// After a reply that drew: holds what it could be kept with, and keeps
    /// it once it has been said through while the switch is on — never one
    /// the user stopped or whose voice was cut off (the press still can).
    /// Only the newest few are held; older ones are let go.
    func holdLessonMaterial(of turnResult: CompanionTurnPipeline.TurnResult, for recordedExchange: RecordedExchange, wasStoppedByUser: Bool) {
        guard let lessonScreen = turnResult.lessonScreen else { return }
        let replyIdentifier = recordedExchange.assistantMessageIdentifier
        let lessonMaterial = ReplyLessonMaterial(
            conversationIdentifier: recordedExchange.conversationIdentifier,
            replyMessageIdentifier: replyIdentifier,
            screen: lessonScreen,
            spokenText: turnResult.spokenText,
            speechRecording: turnResult.replySpeechRecording,
            title: lessonTitle(forQuestionWithIdentifier: recordedExchange.userMessageIdentifier, in: recordedExchange.conversationIdentifier)
        )
        lessonMaterialByReplyIdentifier[replyIdentifier] = lessonMaterial
        replyIdentifiersHoldingLessonMaterial.removeAll { $0 == replyIdentifier }
        replyIdentifiersHoldingLessonMaterial.append(replyIdentifier)
        while replyIdentifiersHoldingLessonMaterial.count > Self.maximumRepliesHoldingLessonMaterial {
            let oldestReplyIdentifier = replyIdentifiersHoldingLessonMaterial.removeFirst()
            lessonMaterialByReplyIdentifier[oldestReplyIdentifier] = nil
        }
        guard !wasStoppedByUser else { return }
        guard let speechRecording = turnResult.replySpeechRecording else {
            // Voice off: the reply was complete when its turn was.
            keepLessonAutomatically(forReplyWithIdentifier: replyIdentifier)
            return
        }
        if let utteranceEnding = speechRecording.ending {
            if utteranceEnding == .saidThrough {
                keepLessonAutomatically(forReplyWithIdentifier: replyIdentifier)
            }
        } else {
            // Kept, or "Keep as lesson" turns on, once the reply's voice ends.
            speechRecording.addFinishedHandler { [weak self] utteranceEnding in
                self?.objectWillChange.send()
                if utteranceEnding == .saidThrough {
                    self?.keepLessonAutomatically(forReplyWithIdentifier: replyIdentifier)
                }
            }
        }
    }

    /// The user's own words that led to the reply (a Services quote's lines
    /// left out), as the lesson's title.
    private func lessonTitle(forQuestionWithIdentifier questionIdentifier: UUID, in conversationIdentifier: UUID) -> String? {
        guard let question = loadedWindow(forConversationIdentifier: conversationIdentifier)?.messages.first(where: { $0.id == questionIdentifier }) else { return nil }
        let usersOwnWords = question.quotesOutsideText ? ServicesQuote.usersOwnWords(in: question.text) : question.text
        return SavedLessonIndex.title(fromUsersOwnWords: usersOwnWords)
    }

    func dropLessonMaterial(ofConversationWithIdentifier conversationIdentifier: UUID) {
        let droppedReplyIdentifiers = lessonMaterialByReplyIdentifier.values
            .filter { $0.conversationIdentifier == conversationIdentifier }
            .map(\.replyMessageIdentifier)
        for droppedReplyIdentifier in droppedReplyIdentifiers {
            forgetLessonMaterial(ofReplyWithIdentifier: droppedReplyIdentifier)
        }
    }

    /// A reply was deleted: what it could have been kept with goes too.
    func dropLessonMaterial(ofReplyWithIdentifier replyIdentifier: UUID) {
        forgetLessonMaterial(ofReplyWithIdentifier: replyIdentifier)
    }

    /// A stream's loaded window by its conversation identifier.
    private func loadedWindow(forConversationIdentifier conversationIdentifier: UUID) -> ChatConversation? {
        streamIdentifier(forConversationIdentifier: conversationIdentifier).flatMap(loadedStreamWindow(forStreamIdentifier:))
    }

    private func forgetLessonMaterial(ofReplyWithIdentifier replyIdentifier: UUID) {
        lessonMaterialByReplyIdentifier[replyIdentifier] = nil
        replyIdentifiersHoldingLessonMaterial.removeAll { $0 == replyIdentifier }
    }
}

/// A kept lesson's files beside its reply in its stream's folder (or in
/// memory while "Save chats" is off), through the chat store.
struct ChatLessonFileReader: LessonFileReading {
    let chatConversationStore: ChatConversationStore
    let lessonIdentifier: UUID
    let replyIdentifier: UUID
    let streamIdentifier: String

    func lessonFileData(named fileName: String) -> Data? {
        chatConversationStore.lessonFileData(
            named: fileName,
            lessonIdentifier: lessonIdentifier,
            replyIdentifier: replyIdentifier,
            streamIdentifier: streamIdentifier
        )
    }
}

/// The kept lessons of every stream on this Mac, with the stream each is in (a stream not loaded, or of an Elf no longer
/// on the roster, can't be told from its conversation identifier by the chat).
struct KeptLessonsOnThisMac {
    var lessons: [SavedLessonCatalogEntry] = []
    var streamIdentifierByConversationIdentifier: [UUID: String] = [:]

    func streamIdentifier(of keptLesson: SavedLessonCatalogEntry) -> String? {
        streamIdentifierByConversationIdentifier[keptLesson.conversationIdentifier]
    }
}
