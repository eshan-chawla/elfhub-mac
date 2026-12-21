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
    case replaying(SavedLesson, conversationIdentifier: UUID)
    /// It built on the lesson: "Play the original" under the reply.
    case playTheOriginal(SavedLesson, conversationIdentifier: UUID)

    var lesson: SavedLesson {
        switch self {
        case let .replaying(lesson, _), let .playTheOriginal(lesson, _): return lesson
        }
    }

    var conversationIdentifier: UUID {
        switch self {
        case let .replaying(_, conversationIdentifier), let .playTheOriginal(_, conversationIdentifier): return conversationIdentifier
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

        // The chat may have been deleted (alone, or with Delete all chats)
        // before the press or while the lesson was made. Every chat with a
        // reply is in the store, Save chats on or off, so a chat that isn't
        // there is gone: keeping it would save it back.
        let conversationIdentifier = lessonMaterial.conversationIdentifier
        func replyStillExists() -> Bool {
            chatConversationStore.conversation(withIdentifier: conversationIdentifier)?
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
        guard let storedLessonsSizeInBytes = await chatConversationStore.lessonStorageSizeInBytesMeasuredOffTheMainActor() else {
            letItGo(.couldntSave)
            return
        }
        guard let lessonsToDrop = lessonsToDrop(
            makingRoomForLessonOfSizeInBytes: lessonToKeep.sizeInBytes,
            storedLessonsSizeInBytes: storedLessonsSizeInBytes,
            isKeptInMemory: isKeptInMemory,
            caps: caps
        ) else {
            letItGo(.noRoomLeft(maximumTotalSizeInBytes: isKeptInMemory
                ? min(caps.maximumTotalSizeInBytes, caps.maximumInMemorySizeInBytes)
                : caps.maximumTotalSizeInBytes))
            return
        }
        guard await chatConversationStore.saveLessonFilesOffTheMainActor(keptLessonFiles, conversationIdentifier: conversationIdentifier) else {
            letItGo(.couldntSave)
            return
        }
        // The chat may have gone while the files were written.
        guard replyStillExists() else {
            await chatConversationStore.deleteLessonFilesOffTheMainActor(lessonIdentifier: lessonToKeep.id, conversationIdentifier: conversationIdentifier)
            forgetLessonMaterial(ofReplyWithIdentifier: replyIdentifier)
            tellWhyItWasntKept(.chatDeleted)
            return
        }
        await drop(lessonsToDrop)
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
        isKeptInMemory: Bool,
        caps: SavedLessonCaps
    ) -> [SavedLessonCatalogEntry]? {
        let storedLessons = allKeptLessons()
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
                && chatConversationStore.lessonIsKeptInMemory(
                    lessonIdentifier: storedLesson.lesson.id,
                    conversationIdentifier: storedLesson.conversationIdentifier
                )
        }
        let sizeFreedInMemoryForTheTotal = lessonsToDropForTheTotal
            .filter { droppedLesson in
                chatConversationStore.lessonIsKeptInMemory(
                    lessonIdentifier: droppedLesson.lesson.id,
                    conversationIdentifier: droppedLesson.conversationIdentifier
                )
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

    /// Drops lessons chosen to make room: their files and their record on
    /// the reply. One pinned since it was chosen, or already gone, stays.
    private func drop(_ lessonsToDrop: [SavedLessonCatalogEntry]) async {
        for lessonToDrop in lessonsToDrop {
            let currentLesson = allKeptLessons().first { $0.replyIdentifier == lessonToDrop.replyIdentifier }?.lesson
            guard currentLesson?.id == lessonToDrop.lesson.id, currentLesson?.isPinned == false else { continue }
            await chatConversationStore.deleteLessonFilesOffTheMainActor(
                lessonIdentifier: lessonToDrop.lesson.id,
                conversationIdentifier: lessonToDrop.conversationIdentifier
            )
            changeConversationInPlace(withIdentifier: lessonToDrop.conversationIdentifier) { conversation in
                conversation.recordKeptLesson(nil, assistantMessageIdentifier: lessonToDrop.replyIdentifier)
            }
        }
    }

    /// Every kept lesson in every chat, the chat on screen as it is now.
    private func allKeptLessons() -> [SavedLessonCatalogEntry] {
        var conversations = chatConversationStore.conversations.filter { $0.id != activeConversation.id }
        conversations.append(activeConversation)
        return conversations.flatMap { conversation in
            conversation.messages.compactMap { message in
                message.keptLesson.map { keptLesson in
                    SavedLessonCatalogEntry(conversationIdentifier: conversation.id, replyIdentifier: message.id, lesson: keptLesson)
                }
            }
        }
    }

    /// The lessons kept in the chats of the Elf answering a turn: a side
    /// Elf's own chat, or the main Elf's chats. A deleted chat's are gone.
    func lessonCatalog(forSpeakingElfIdentifier speakingElfIdentifier: String) -> [SavedLessonCatalogEntry] {
        let conversationIdentifiersOfTheElf = Set(chatConversationStore.conversations.filter { conversation in
            (conversation.elfIdentifier ?? ElfManager.mainElfIdentifier) == speakingElfIdentifier
        }.map(\.id))
        return allKeptLessons().filter { conversationIdentifiersOfTheElf.contains($0.conversationIdentifier) }
    }

    /// Pin or unpin the lesson kept on a reply of the chat on screen; the
    /// chat keeps its place in the list.
    func setLessonPinned(_ isPinned: Bool, forReplyWithIdentifier replyIdentifier: UUID) {
        guard var keptLesson = activeConversation.messages.first(where: { $0.id == replyIdentifier })?.keptLesson,
              keptLesson.isPinned != isPinned else { return }
        keptLesson.isPinned = isPinned
        changeConversationInPlace(withIdentifier: activeConversation.id) { conversation in
            conversation.recordKeptLesson(keptLesson, assistantMessageIdentifier: replyIdentifier)
        }
    }

    /// Removes a kept lesson from its reply and this Mac; the reply stays.
    func removeLesson(forReplyWithIdentifier replyIdentifier: UUID) {
        guard let keptLesson = activeConversation.messages.first(where: { $0.id == replyIdentifier })?.keptLesson else { return }
        chatConversationStore.deleteLessonFiles(lessonIdentifier: keptLesson.id, conversationIdentifier: activeConversation.id)
        updateConversation(withIdentifier: activeConversation.id, savingToDisk: true) { conversation in
            conversation.recordKeptLesson(nil, assistantMessageIdentifier: replyIdentifier)
        }
        hideLessonReplay(forReplyWithIdentifier: replyIdentifier, card: .ownLesson)
    }

    /// One of a kept lesson's files in the chat on screen.
    func lessonFileData(named fileName: String, of keptLesson: SavedLesson) -> Data? {
        chatConversationStore.lessonFileData(
            named: fileName,
            lessonIdentifier: keptLesson.id,
            conversationIdentifier: activeConversation.id
        )
    }

    /// What a replay card reads its lesson's files with: the chat on
    /// screen's, or another chat's for a lesson a reply replayed or built on.
    func lessonFileReader(for keptLesson: SavedLesson, inConversationWithIdentifier conversationIdentifier: UUID? = nil) -> LessonFileReading {
        ChatLessonFileReader(
            chatConversationStore: chatConversationStore,
            lessonIdentifier: keptLesson.id,
            conversationIdentifier: conversationIdentifier ?? activeConversation.id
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
        let replyConversation = replyConversationIdentifier == activeConversation.id
            ? activeConversation
            : chatConversationStore.conversation(withIdentifier: replyConversationIdentifier)
        guard let lessonUse = replyConversation?.messages.first(where: { $0.id == replyIdentifier })?.lessonUse else { return nil }
        let lessonConversation = lessonUse.conversationIdentifier == activeConversation.id
            ? activeConversation
            : chatConversationStore.conversation(withIdentifier: lessonUse.conversationIdentifier)
        guard let keptLesson = lessonConversation?.messages
                .compactMap(\.keptLesson)
                .first(where: { $0.id == lessonUse.lessonIdentifier }) else { return nil }
        switch lessonUse.mode {
        case .replay: return .replaying(keptLesson, conversationIdentifier: lessonUse.conversationIdentifier)
        case .buildOn: return .playTheOriginal(keptLesson, conversationIdentifier: lessonUse.conversationIdentifier)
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
            let elfIdentifier = (activeConversation.id == conversationIdentifier
                ? activeConversation
                : chatConversationStore.conversation(withIdentifier: conversationIdentifier))?.elfIdentifier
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
        let conversation = activeConversation.id == conversationIdentifier
            ? activeConversation
            : chatConversationStore.conversation(withIdentifier: conversationIdentifier)
        guard let question = conversation?.messages.first(where: { $0.id == questionIdentifier }) else { return nil }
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
