//
//  TextChatView.swift
//  elfhub
//
//  The in-app text-chat surface — available anytime, and the primary
//  experience in text-only mode. Typing a message runs the exact same pipeline
//  as voice (screenshot → active provider → pointing/actions), just with the
//  reply streamed as text instead of spoken. Speaking still happens if the
//  voice-output mode isn't Off.
//
//  Every Elf has one stream of messages, saved only on this Mac
//  (`ElfStreamLibrary`, one store per Elf) and holding push-to-talk turns
//  too, so everything the user asked shows up here. The chat shows the loaded
//  part of the selected Elf's stream (`ChatConversation`) and writes each
//  question and reply into the stream of the Elf that answers.
//

import Combine
import SwiftUI
import os

// MARK: - View Model

@MainActor
final class TextChatViewModel: ObservableObject {
    /// The loaded part of the stream on screen: the selected Elf's (or the tour's). Filled in as its newest page is read.
    @Published private(set) var activeConversation = ChatConversation.stream(ofElf: ElfManager.mainElfIdentifier)
    private var streamNoticeCancellable: AnyCancellable?
    @Published private(set) var isResponding = false
    /// The chat the reply now streaming (or the last one) answers in.
    private(set) var respondingConversationIdentifier: UUID?
    /// An action on screen is waiting for a yes or no, which can be typed —
    /// even while a run is responding.
    @Published private(set) var isScreenActionWaitingForAnswer = false
    private var pendingScreenActionConsentCancellable: AnyCancellable?
    /// Approval cards waiting for the user: foreground turns' (the gate's)
    /// and parked tasks' (the scheduler's), oldest first.
    @Published private(set) var waitingEffectApprovalCards: [ElfEffectApprovalCard] = []
    private var waitingEffectApprovalCardsCancellable: AnyCancellable?
    /// Where each parked task's report goes, to show its card in that chat.
    private var originConversationIdentifierByWaitingTaskIdentifier: [UUID: UUID] = [:]
    /// The reply whose screen agent is working right now, typed or spoken:
    /// its open sub-task reads "running". Any other open one was cut off.
    @Published private(set) var replyIdentifierWithLiveScreenWork: UUID?
    /// The screen agent's newest progress note for the live run, in memory
    /// only (never saved with the chat).
    @Published private(set) var liveScreenAgentProgressNote: String?

    /// A run on the screen is going (published by the coordinator), so the
    /// composer can tell the turn's screen agent something.
    @Published private(set) var isComputerUseRunActive = false
    private var computerUseRunActiveCancellable: AnyCancellable?

    /// The composer can send while idle, to answer a waiting action or card,
    /// or to tell this chat's running screen agent something (ScreenAgentSteering).
    var canSendDraft: Bool {
        // A message carrying a Services quote answers no card and steers no
        // run, so while a reply runs it waits like any other (Send shows Stop).
        !isResponding || (!composerHoldsServicesQuote && (
            isScreenActionWaitingForAnswer
                || visibleEffectApprovalCards.contains { $0.waitingTaskIdentifier == nil }
                || (isComputerUseRunActive && companionManager.runningScreenAgentTakesTypedWords(inConversationIdentifier: activeConversation.id))
        ))
    }
    @Published var draft: String = "" {
        didSet {
            // Typing to the running screen agent: its next step waits for
            // the message, so the keys aren't read as taking over.
            guard draft != oldValue, !draft.isEmpty, isResponding, isComputerUseRunActive,
                  companionManager.runningScreenAgentTakesTypedWords(inConversationIdentifier: activeConversation.id) else { return }
            companionManager.screenActionCoordinator.noteUserIsTypingToTheRun()
        }
    }
    /// The composer got (or lost) the focus. Focusing it while this chat's
    /// screen agent works means the user is about to type to it: its next
    /// step waits, and their clicks and keys in the chat aren't taking over
    /// (not only once the draft changes).
    func composerFocusChanged(isFocused: Bool) {
        guard Self.focusingTheComposerAddressesTheRun(
            isFocused: isFocused,
            isResponding: isResponding,
            isComputerUseRunActive: isComputerUseRunActive,
            runTakesTypedWordsFromThisChat: companionManager.runningScreenAgentTakesTypedWords(inConversationIdentifier: activeConversation.id)
        ) else { return }
        companionManager.screenActionCoordinator.noteUserIsTypingToTheRun()
    }

    nonisolated static func focusingTheComposerAddressesTheRun(
        isFocused: Bool,
        isResponding: Bool,
        isComputerUseRunActive: Bool,
        runTakesTypedWordsFromThisChat: Bool
    ) -> Bool {
        isFocused && isResponding && isComputerUseRunActive && runTakesTypedWordsFromThisChat
    }

    /// Where each parked task's card shows, by the Elf's stream its work came from. An origin that names no Elf's stream
    /// — the tour's (discarded when the tour ends) or a chat from before streams (a task parked before the upgrade) — is
    /// left out, so the card shows in its Elf's own stream (`ElfEffectApprovalCard.isShown`).
    static func cardOriginConversationIdentifiers(
        ofParkedTasks parkedTasks: [ElfTask],
        streamIdentifierForConversation: (UUID) -> String?
    ) -> [UUID: UUID] {
        let parkedTasksFromAnElfsStream = parkedTasks.compactMap { parkedTask -> (UUID, UUID)? in
            guard let originConversationIdentifier = parkedTask.originConversationIdentifier,
                  let originStreamIdentifier = streamIdentifierForConversation(originConversationIdentifier),
                  originStreamIdentifier != ElfStreamLibrary.guidedTourStreamIdentifier else { return nil }
            return (parkedTask.id, originConversationIdentifier)
        }
        return Dictionary(parkedTasksFromAnElfsStream, uniquingKeysWith: { firstIdentifier, _ in firstIdentifier })
    }

    /// The approval cards that belong in the chat on screen.
    var visibleEffectApprovalCards: [ElfEffectApprovalCard] {
        waitingEffectApprovalCards.filter { approvalCard in
            approvalCard.isShown(
                inConversationWithIdentifier: activeConversation.id,
                conversationElfIdentifier: activeConversation.elfIdentifier,
                taskOriginConversationIdentifier: approvalCard.waitingTaskIdentifier.flatMap { originConversationIdentifierByWaitingTaskIdentifier[$0] }
            )
        }
    }

    /// A click on a card in the chat.
    func answerEffectApprovalCard(_ approvalCard: ElfEffectApprovalCard, with approvalAnswer: ElfEffectApprovalAnswer) {
        answerEffectApprovalCard(approvalCard, with: approvalAnswer, source: .click)
    }

    /// Why the last answer on a card didn't reach it (the card was gone), shown under the cards
    /// until the next answer — never swallowed.
    @Published private(set) var effectApprovalAnswerProblem: String?

    /// Cards answered from this chat: a second click on one is ignored.
    private var answeredEffectApprovalCards = ElfEffectApprovalAnsweredCards()

    private func answerEffectApprovalCard(
        _ approvalCard: ElfEffectApprovalCard,
        with approvalAnswer: ElfEffectApprovalAnswer,
        source: ElfEffectApprovalAnswerSource
    ) {
        guard answeredEffectApprovalCards.isFirstAnswer(toCardWithIdentifier: approvalCard.id) else { return }
        effectApprovalAnswerProblem = nil
        companionManager.answerEffectApprovalCard(approvalCard, with: approvalAnswer, source: source) { [weak self] problem in
            self?.answeredEffectApprovalCards.answerDidNotReach(cardWithIdentifier: approvalCard.id, problem: problem)
            self?.effectApprovalAnswerProblem = problem.plainSentence
        }
    }

    /// Every quote line Services › Ask elfhub put in this composer since
    /// launch (`ServicesQuote.ComposerText.quotedLines`). Kept, not cleared
    /// when the composer empties, so a quote brought back by Undo still counts.
    private var servicesQuotedLines: Set<String> = []
    /// The composer still carries a Services quote, judged on its text: the
    /// message sent counts as one that read outside content (see AskElfhubService.swift).
    var composerHoldsServicesQuote: Bool {
        ServicesQuote.messageCarriesServicesQuote(draft, servicesQuotedLines: servicesQuotedLines)
    }
    /// Raised when the composer should take the keyboard (a Services quote
    /// just arrived); TextChatView focuses its field.
    @Published private(set) var composerFocusRequestCount = 0
    /// A focus request no chat view has taken yet (the window's chat may be
    /// built after the request): the next one to appear takes it.
    private(set) var composerFocusIsPending = false

    /// A chat view took the keyboard for the composer, as asked.
    func takePendingComposerFocus() -> Bool {
        guard composerFocusIsPending else { return false }
        composerFocusIsPending = false
        return true
    }

    /// What a typed message's turn is asked with.
    struct TypedTurnRequest: Equatable {
        let text: String
        let chosenElfIdentifier: String
        let conversationIdentifier: UUID
        let quotesOutsideText: Bool
    }
    /// Answers a typed message instead of `CompanionManager.respondToChatMessage`.
    /// Only unit tests set it, so the send path runs without a model.
    var typedTurnResponderForTests: ((TypedTurnRequest) async throws -> CompanionTurnPipeline.TurnResult)?
    /// Files dropped, pasted or picked for the next message (at most
    /// `ChatAttachmentLimits.maximumAttachmentsPerMessage`), held in memory
    /// until it's sent.
    @Published private(set) var pendingAttachments: [PendingChatAttachment] = []
    /// What the composer couldn't take, and why ("“x.mov” can't be read here…").
    @Published private(set) var attachmentIntakeNotice: String?
    /// Files left waiting in the composer of streams not on screen: each
    /// stream keeps its own, so a file meant for one Elf never goes with
    /// another's message. Memory only, like the composer's.
    private var pendingAttachmentsWaitingByStreamIdentifier: [String: [PendingChatAttachment]] = [:]
    /// Shown above the chat whose turn moved to a fallback model (or back),
    /// until the user dismisses it or presses its button.
    @Published private(set) var languageModelSwitchChatNotice: LanguageModelSwitchChatNotice?
    /// Where the switch banner's button leads (CompanionManager opens the page that fixes the cause).
    var onLanguageModelSwitchNoticeAction: ((LanguageModelSwitchNoticeAction) -> Void)?
    /// A spend limit's notice (close to it, at it, or this month unreadable) or the limit that stopped a turn, shown
    /// above whichever chat is open until the user closes it or presses one of its buttons, or it no longer holds.
    @Published private(set) var spendLimitNotice: SpendLimitNotice?
    /// Where the spend-limit banner's buttons lead (CompanionManager opens the Settings page).
    var onSpendLimitNoticeAction: ((SpendLimitNotice.Action) -> Void)?
    /// The switch notice for the chat on screen, if it belongs to that chat.
    var visibleLanguageModelSwitchNotice: LanguageModelSwitchNotice? {
        guard let languageModelSwitchChatNotice,
              languageModelSwitchChatNotice.isShown(inConversationWithIdentifier: activeConversation.id) else { return nil }
        return languageModelSwitchChatNotice.switchNotice
    }

    let chatConversationStore: ChatConversationStore
    private let companionManager: CompanionManager
    private var currentTask: Task<Void, Never>?

    // Lessons (TextChatViewModel+Lessons.swift).
    /// What the last few replies that drew could be kept with, newest last:
    /// in memory only, let go when a newer reply takes its place or its chat
    /// is deleted.
    var lessonMaterialByReplyIdentifier: [UUID: ReplyLessonMaterial] = [:] {
        willSet { objectWillChange.send() }
    }
    var replyIdentifiersHoldingLessonMaterial: [UUID] = []
    /// Replies whose lesson is being kept right now.
    @Published var replyIdentifiersKeepingLesson: Set<UUID> = []
    /// Why a reply's lesson wasn't kept, shown under it.
    @Published var lessonNoticeByReplyIdentifier: [UUID: String] = [:]
    /// The last keep asked for; the next one waits for it.
    var lessonKeepingQueueTail: Task<Void, Never>?
    /// What keeping runs the screenshot and the voice's audio through: the
    /// personal-number masker and AVFoundation (stand-ins in tests).
    var lessonScreenshotMaskerForKeeping: (Data) async -> Data = SavedLessonKeeper.defaultScreenshotMasker
    /// Nil: `SavedLessonAudioCompressor`, writing a work file only while chats are saved.
    var lessonAudioCompressorForKeeping: ((Data) async -> CompactLessonAudio?)?
    var lessonCaps = SavedLessonCaps.standard
    /// Lesson replay cards open under their replies.
    @Published var lessonCardsShowingReplay: Set<ReplyLessonCardKey> = []
    /// Open replay cards that start playing as soon as they're on screen
    /// (Replay pressed, or the Elf replayed a lesson and finished speaking).
    @Published var lessonCardsWaitingToStartReplay: Set<ReplyLessonCardKey> = []
    /// Brings the main window forward on its chat when the Elf replays a
    /// lesson the user asked for and that chat isn't showing
    /// (CompanionManager; a fake in tests). Weak: the manager owns this view model.
    weak var lessonReplayWindowPresenter: LessonReplayWindowPresenting?
    /// Told the stream (its Elf's identifier) a reply was just completed in, after the reply's last write was asked
    /// for: CompanionManager folds what fell out of the window into the running summary (`ElfStreamSummarizer`).
    /// Set only outside the unit-test host.
    var onReplyCompletedInStream: ((_ streamIdentifier: String) -> Void)?
    /// Counts questions begun: a replay waiting for its reply's voice
    /// starts only if no newer question began meanwhile.
    var lessonReplayExchangeGeneration = 0

    /// Which Elf the user is talking to (`SelectedElfStore`): the chat shows its stream and it answers what is typed.
    let selectedElfStore: SelectedElfStore
    private var selectedElfCancellable: AnyCancellable?

    /// `selectedElfStore` nil: a selection of the view model's own, kept in memory (tests); the app passes its own.
    init(companionManager: CompanionManager, chatConversationStore: ChatConversationStore, selectedElfStore: SelectedElfStore? = nil) {
        self.companionManager = companionManager
        self.chatConversationStore = chatConversationStore
        if let selectedElfStore {
            self.selectedElfStore = selectedElfStore
        } else {
            let ownSelectedElfStore = SelectedElfStore.keptInMemory()
            self.selectedElfStore = ownSelectedElfStore
            ownSelectedElfStore.isWorkRunning = { [weak self] in self?.isAnyTurnUnderWay ?? false }
        }
        activeConversation = ChatConversation.stream(ofElf: self.selectedElfStore.selectedElfIdentifier)
        // A deleted Elf's stream is never opened again unless an Elf of that identifier is back on the roster.
        chatConversationStore.streamLibrary.isElfOnTheRoster = { [weak selectedElfStore = self.selectedElfStore] elfIdentifier in
            selectedElfStore?.isOnTheRoster(elfIdentifier) ?? false
        }
        pendingScreenActionConsentCancellable = companionManager.screenActionCoordinator.$pendingConsent
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] isWaiting in self?.isScreenActionWaitingForAnswer = isWaiting }
        computerUseRunActiveCancellable = companionManager.screenActionCoordinator.$isComputerUseRunActive
            .removeDuplicates()
            .sink { [weak self] isActive in self?.isComputerUseRunActive = isActive }
        waitingEffectApprovalCardsCancellable = companionManager.effectApprovalGate.$waitingCards
            .combineLatest(companionManager.elfTaskScheduler.$tasks)
            .sink { [weak self] foregroundCards, elfTasks in
                guard let self else { return }
                let parkedTasks = elfTasks.filter { ElfEffectApprovalCard.parkedCard(for: $0) != nil }
                self.originConversationIdentifierByWaitingTaskIdentifier = Self.cardOriginConversationIdentifiers(
                    ofParkedTasks: parkedTasks,
                    streamIdentifierForConversation: { [weak self] conversationIdentifier in
                        self?.streamIdentifier(forConversationIdentifier: conversationIdentifier)
                    }
                )
                self.waitingEffectApprovalCards = parkedTasks.compactMap(ElfEffectApprovalCard.parkedCard(for:)) + foregroundCards
            }
        // A stream's notice (its file set aside, or kept in memory) shows above the chat.
        streamNoticeCancellable = chatConversationStore.streamLibrary.$noticeByElfIdentifier
            .sink { [weak self] _ in self?.objectWillChange.send() }
        loadNewestPage(ofStreamWithIdentifier: activeConversation.streamIdentifier)
        // The chat follows the selection, whoever changed it.
        selectedElfCancellable = self.selectedElfStore.$selectedElfIdentifier
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] newlySelectedElfIdentifier in self?.showStream(withIdentifier: newlySelectedElfIdentifier) }
    }

    var messages: [StoredChatMessage] {
        activeConversation.messages
    }

    /// What an empty chat says — the main window opens on chat, so this is
    /// also where people learn how to talk to elfhub.
    var emptyConversationHint: String {
        if let elfIdentifier = activeConversation.elfIdentifier {
            let elfName = elfName(forIdentifier: elfIdentifier)
            return String(
                localized: "This is your chat with \(elfName). Whatever you ask \(elfName), typed or spoken, lands here, and so do the tasks it works on.",
                comment: "Empty side Elf chat hint; the Elf's name."
            )
        }
        if companionManager.interactionInputMode.isVoiceInputEnabled {
            let pushToTalkShortcutText = companionManager.pushToTalkShortcutOption.displayText
            return String(
                localized: "Hold \(pushToTalkShortcutText) anywhere to talk, or type below — elfhub can see your screen when you ask.",
                comment: "Empty chat hint with voice on; the push-to-talk shortcut."
            )
        }
        return String(
            localized: "Type below to ask anything — elfhub can see your screen when you ask.",
            comment: "Empty chat hint in text-only mode."
        )
    }

    /// The serif heading on an empty chat, in the Elf's name.
    var emptyConversationHeading: String {
        let elfIdentifier = activeConversation.elfIdentifier ?? ElfManager.mainElfIdentifier
        let elfName = elfName(forIdentifier: elfIdentifier)
        return String(localized: "What can \(elfName) help with?", comment: "Heading of an empty chat; the Elf's name.")
    }

    /// The chat's title: "Chat with Tom" for a side Elf's stream, the main Elf's name for its own.
    /// The header band's title: the name of the Elf whose stream is on screen (the main Elf's for the tour's).
    var chatTitle: String {
        elfName(forIdentifier: activeConversation.elfIdentifier ?? ElfManager.mainElfIdentifier)
    }

    /// Every Elf on the roster, for the top band's search (an Elf that's gone is never searched).
    var rosterElfIdentifiers: [String] {
        companionManager.elfManager.elfs.map(\.id)
    }

    var composerPlaceholder: String {
        // The Elf answers, not the app: the empty chat already asks in its name.
        let elfName = elfName(forIdentifier: activeConversation.elfIdentifier ?? ElfManager.mainElfIdentifier)
        return String(localized: "Message \(elfName)…", comment: "Chat composer placeholder; the Elf's name.")
    }

    // MARK: Streams

    /// The Elf the user is talking to (`SelectedElfStore`); its stream is on screen, unless the tour's is.
    var selectedElfIdentifier: String { selectedElfStore.selectedElfIdentifier }

    /// The Elf that answers a message now: the selected Elf, or the main Elf in the tour's stream (which is no Elf's).
    var answeringElfIdentifier: String {
        activeConversation.streamIdentifier == ElfStreamLibrary.guidedTourStreamIdentifier
            ? ElfManager.mainElfIdentifier
            : selectedElfIdentifier
    }
    /// The streams loaded this launch other than the one on screen, by stream identifier (an Elf's, or the tour's).
    private var streamWindowsByStreamIdentifier: [String: ChatConversation] = [:]
    /// The question and replies of the turn under way in each stream (more than one after a restart on the fallback
    /// model), so the turn's safety mark lands on all of them.
    private var turnExchangesByConversationIdentifier: [UUID: [RecordedExchange]] = [:]
    /// Messages changed in memory only (a reply streaming, a screen step) and not yet written to their stream.
    private var unsavedMessageIdentifiers: Set<UUID> = []
    /// Marks asked of each stream and not written yet: until they are, a session read from the store can't lower the
    /// window's mark.
    private var unwrittenMarkCountByStreamIdentifier: [String: Int] = [:]
    /// An earlier page is on its way, so a second scroll to the top doesn't ask for the same one.
    private var isLoadingEarlierPage = false
    /// Each stream's newest page while it is being read and put in its window, so a reveal waits for it and never
    /// loads around a message before the window knows where its newest page starts.
    private var newestPageLoadingByStreamIdentifier: [String: Task<Void, Never>] = [:]
    /// A message the user asked to see (a search result): the chat scrolls to it.
    @Published private(set) var revealedMessageIdentifier: UUID?

    var streamLibrary: ElfStreamLibrary { chatConversationStore.streamLibrary }

    /// The loaded part of the stream on screen, as the store has it.
    var loadedRecords: [ElfStreamMessageRecord] { activeConversation.loadedRecords }

    /// The one-line notice about the stream on screen (its file was set aside, or a newer elfhub made it), if any.
    var streamNotice: String? {
        streamLibrary.noticeByElfIdentifier[activeConversation.streamIdentifier]?.message
    }

    /// A turn is under way in some stream (typed or spoken).
    var isAnyTurnUnderWay: Bool {
        isResponding || !turnExchangesByConversationIdentifier.isEmpty
    }

    /// The stream a conversation identifier stands for: a loaded one, an Elf's on the roster, or the tour's; nil when
    /// none matches.
    func streamIdentifier(forConversationIdentifier conversationIdentifier: UUID) -> String? {
        if activeConversation.id == conversationIdentifier { return activeConversation.streamIdentifier }
        if let loadedWindow = streamWindowsByStreamIdentifier.values.first(where: { $0.id == conversationIdentifier }) {
            return loadedWindow.streamIdentifier
        }
        let knownStreamIdentifiers = [ElfManager.mainElfIdentifier, ElfStreamLibrary.guidedTourStreamIdentifier]
            + companionManager.elfManager.elfs.map(\.id)
        return knownStreamIdentifiers.first { ElfStreamLibrary.conversationIdentifier(forElf: $0) == conversationIdentifier }
    }

    /// Every stream loaded this launch, the one on screen first.
    var loadedStreamWindows: [ChatConversation] {
        [activeConversation] + Array(streamWindowsByStreamIdentifier.values)
    }

    /// A stream's window when it is loaded (on screen or earlier this launch).
    func loadedStreamWindow(forStreamIdentifier streamIdentifier: String) -> ChatConversation? {
        activeConversation.streamIdentifier == streamIdentifier ? activeConversation : streamWindowsByStreamIdentifier[streamIdentifier]
    }

    /// A stream's window: loaded already, or new (and its newest page asked for).
    private func streamWindow(forStreamIdentifier streamIdentifier: String) -> ChatConversation {
        if let loadedWindow = loadedStreamWindow(forStreamIdentifier: streamIdentifier) { return loadedWindow }
        let newWindow = streamIdentifier == ElfStreamLibrary.guidedTourStreamIdentifier
            ? ChatConversation(streamIdentifier: streamIdentifier, elfIdentifier: nil)
            : ChatConversation.stream(ofElf: streamIdentifier)
        streamWindowsByStreamIdentifier[streamIdentifier] = newWindow
        loadNewestPage(ofStreamWithIdentifier: streamIdentifier)
        return streamWindowsByStreamIdentifier[streamIdentifier] ?? newWindow
    }

    /// Changes a loaded window without writing anything to its stream (what the store just said about it).
    private func changeWindow(ofStreamWithIdentifier streamIdentifier: String, change: (inout ChatConversation) -> Void) {
        if activeConversation.streamIdentifier == streamIdentifier {
            change(&activeConversation)
        } else if var loadedWindow = streamWindowsByStreamIdentifier[streamIdentifier] {
            change(&loadedWindow)
            streamWindowsByStreamIdentifier[streamIdentifier] = loadedWindow
        }
    }

    /// A kept lesson already dropped in its store: the loaded window (if any) forgets it too, writing nothing more.
    func forgetKeptLessonInLoadedWindow(ofReplyWithIdentifier replyIdentifier: UUID, inStream streamIdentifier: String) {
        changeWindow(ofStreamWithIdentifier: streamIdentifier) { window in
            window.recordKeptLesson(nil, assistantMessageIdentifier: replyIdentifier)
        }
    }

    /// Selects an Elf (`SelectedElfStore`): its stream comes on screen and what the user says or types goes to it.
    /// Refused while a turn or screen work runs. Already selected: its stream comes back on screen (after the tour's).
    @discardableResult
    func selectElf(withIdentifier elfIdentifier: String) -> SelectedElfStore.SelectionRefusal? {
        if let selectionRefusal = selectedElfStore.select(elfIdentifier) { return selectionRefusal }
        showStream(withIdentifier: selectedElfIdentifier)
        return nil
    }

    /// Back to the main Elf's stream.
    @discardableResult
    func showMainChat() -> SelectedElfStore.SelectionRefusal? {
        selectElf(withIdentifier: ElfManager.mainElfIdentifier)
    }

    private func showStream(withIdentifier streamIdentifier: String) {
        guard activeConversation.streamIdentifier != streamIdentifier else { return }
        let previousConversation = activeConversation
        let nextConversation = streamWindow(forStreamIdentifier: streamIdentifier)
        streamWindowsByStreamIdentifier[previousConversation.streamIdentifier] = previousConversation
        streamWindowsByStreamIdentifier[streamIdentifier] = nil
        activeConversation = nextConversation
        movePendingAttachments(from: previousConversation, to: nextConversation)
        revealedMessageIdentifier = nil
    }

    /// Elfs deleted or removed in Finder: their loaded streams are let go (their files stay until the Elf is deleted
    /// in elfhub, `removeStream(ofDeletedElfWithIdentifier:)`), and the main Elf's comes on screen in place of theirs.
    func forgetStreamsOfElfsThatAreGone(existingElfIdentifiers: Set<String>) {
        // A roster read while the folder is unreadable lists nobody: nothing is let go then.
        guard existingElfIdentifiers.contains(ElfManager.mainElfIdentifier) else { return }
        let streamStillHasItsElf: (String) -> Bool = { streamIdentifier in
            existingElfIdentifiers.contains(streamIdentifier) || streamIdentifier == ElfStreamLibrary.guidedTourStreamIdentifier
        }
        streamWindowsByStreamIdentifier = streamWindowsByStreamIdentifier.filter { streamStillHasItsElf($0.key) }
        pendingAttachmentsWaitingByStreamIdentifier = pendingAttachmentsWaitingByStreamIdentifier.filter { streamStillHasItsElf($0.key) }
        if !streamStillHasItsElf(activeConversation.streamIdentifier) {
            activeConversation = streamWindow(forStreamIdentifier: ElfManager.mainElfIdentifier)
            streamWindowsByStreamIdentifier[ElfManager.mainElfIdentifier] = nil
            pendingAttachments = pendingAttachmentsWaitingByStreamIdentifier.removeValue(forKey: ElfManager.mainElfIdentifier) ?? []
            attachmentIntakeNotice = nil
        }
        // The selection moves to the main Elf too (its stream is already on screen, so the gone one isn't kept).
        selectedElfStore.selectMainElfIfTheSelectedElfIsGone(existingElfIdentifiers: existingElfIdentifiers)
    }

    /// An Elf was deleted in elfhub: its stream and the files beside its messages go too.
    func removeStream(ofDeletedElfWithIdentifier elfIdentifier: String) async {
        guard elfIdentifier != ElfManager.mainElfIdentifier else { return }
        // The main Elf is selected (and its stream comes on screen) when the deleted Elf was the selected one.
        selectedElfStore.elfWasDeleted(withIdentifier: elfIdentifier)
        streamWindowsByStreamIdentifier[elfIdentifier] = nil
        pendingAttachmentsWaitingByStreamIdentifier[elfIdentifier] = nil
        dropLessonMaterial(ofConversationWithIdentifier: ElfStreamLibrary.conversationIdentifier(forElf: elfIdentifier))
        chatConversationStore.attachmentStore.forgetAttachments(ofMessagesWithIdentifiers: nil, inStream: elfIdentifier)
        chatConversationStore.forgetLessonFilesKeptInMemory(ofMessagesWithIdentifiers: nil, inStream: elfIdentifier)
        do {
            try await streamLibrary.removeStream(forElf: elfIdentifier)
        } catch {
            companionLogger.error("A deleted Elf's stream couldn't be removed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func elfName(forIdentifier elfIdentifier: String) -> String {
        companionManager.elfManager.elf(withIdentifier: elfIdentifier)?.configuration.identity.name ?? elfIdentifier
    }

    // MARK: Loading

    private func loadNewestPage(ofStreamWithIdentifier streamIdentifier: String) {
        changeWindow(ofStreamWithIdentifier: streamIdentifier) { window in window.hasAskedForNewestPage = true }
        let pageSize = ElfStreamLibrary.pageSize
        guard let pageReading = try? streamLibrary.schedule(onStreamOf: streamIdentifier, { store in
            (try await store.newestMessages(limit: pageSize), try await store.currentSession())
        }) else { return }
        newestPageLoadingByStreamIdentifier[streamIdentifier] = Task { [weak self] in
            do {
                let (pageRecords, currentSession) = try await pageReading.value
                self?.changeWindow(ofStreamWithIdentifier: streamIdentifier) { window in
                    window.mergeNewestPage(pageRecords, pageSize: pageSize)
                }
                self?.applyCurrentSession(currentSession, toStreamWithIdentifier: streamIdentifier)
            } catch {
                companionLogger.error("An Elf's stream couldn't be read: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Until the stream's newest page, once asked for, has been read and merged into its window, and the steps asked for
    /// before now have run.
    func waitForNewestPage(ofStreamWithIdentifier streamIdentifier: String) async {
        await newestPageLoadingByStreamIdentifier[streamIdentifier]?.value
        await streamLibrary.waitForQueuedSteps(ofElf: streamIdentifier)
    }

    /// The page before the first loaded message of the stream on screen (the user scrolled to the top).
    func loadOlderPage() async {
        let streamIdentifier = activeConversation.streamIdentifier
        guard !isLoadingEarlierPage,
              activeConversation.hasEarlierMessages,
              let firstLoadedSequence = activeConversation.firstLoadedSequence else { return }
        isLoadingEarlierPage = true
        defer { isLoadingEarlierPage = false }
        let pageSize = ElfStreamLibrary.pageSize
        guard let pageRecords = try? await streamLibrary.perform(onStreamOf: streamIdentifier, { store in
            try await store.messages(beforeSequence: firstLoadedSequence, limit: pageSize)
        }) else { return }
        changeWindow(ofStreamWithIdentifier: streamIdentifier) { window in
            window.mergeEarlierPage(pageRecords, pageSize: pageSize)
        }
    }

    /// Shows a message of an Elf's stream (a search result, a notification): that Elf is selected and its stream comes
    /// on screen, loaded back to the message so the window stays one unbroken stretch in the stream's order, and the
    /// chat scrolls to it. Refused, changing nothing, while a turn or screen work runs (the refusal says so).
    @discardableResult
    func reveal(messageIdentifier: UUID, inElf elfIdentifier: String) async -> SelectedElfStore.SelectionRefusal? {
        if let selectionRefusal = selectElf(withIdentifier: elfIdentifier) { return selectionRefusal }
        // The newest page is put in first, so the gap to the message is filled from where it starts.
        await waitForNewestPage(ofStreamWithIdentifier: elfIdentifier)
        if loadedStreamWindow(forStreamIdentifier: elfIdentifier)?.messages.contains(where: { $0.id == messageIdentifier }) == true {
            revealedMessageIdentifier = messageIdentifier
            return nil
        }
        let neighbourCount = 10
        guard let surroundingRecords = try? await streamLibrary.perform(onStreamOf: elfIdentifier, { store in
            try await store.messages(around: messageIdentifier, radius: neighbourCount)
        }), let firstSurroundingSequence = surroundingRecords.first?.sequence else { return nil }
        let firstLoadedSequence = loadedStreamWindow(forStreamIdentifier: elfIdentifier)?.firstLoadedSequence
        var recordsToLoad = surroundingRecords
        if let firstLoadedSequence, firstLoadedSequence > firstSurroundingSequence {
            // Sequences are never reused, so at most this many rows lie between: one read fills the gap.
            let rowCountBetween = Int(firstLoadedSequence - firstSurroundingSequence)
            recordsToLoad = (try? await streamLibrary.perform(onStreamOf: elfIdentifier, { store in
                try await store.messages(beforeSequence: firstLoadedSequence, limit: rowCountBetween)
            })) ?? surroundingRecords
        }
        changeWindow(ofStreamWithIdentifier: elfIdentifier) { window in
            window.mergeEarlierPage(recordsToLoad, pageSize: recordsToLoad.count)
            // Whether anything lies before is asked of the store again at the top.
            window.hasEarlierMessages = true
        }
        revealedMessageIdentifier = messageIdentifier
        return nil
    }

    /// The store's current session as just read: its mark replaces the window's, unless a mark asked for since hasn't
    /// been written yet (then the window keeps it).
    private func applyCurrentSession(_ currentSession: ElfStreamSession, toStreamWithIdentifier streamIdentifier: String) {
        // A mark that couldn't be written counts as unwritten for as long as it holds.
        let marksStillUnwritten = (unwrittenMarkCountByStreamIdentifier[streamIdentifier] ?? 0) > 0
            || unpersistedSafetyMarkStillHolds(inStreamWithIdentifier: streamIdentifier, currentSession: currentSession)
        changeWindow(ofStreamWithIdentifier: streamIdentifier) { window in
            window.currentSessionIdentifier = currentSession.identifier
            if marksStillUnwritten {
                window.hasReadOutsideContent = window.hasReadOutsideContent || currentSession.hasReadOutsideContent
                window.outsideContentKindsRead.formUnion(currentSession.outsideContentKindsRead)
            } else {
                window.hasReadOutsideContent = currentSession.hasReadOutsideContent
                window.outsideContentKindsRead = currentSession.outsideContentKindsRead
            }
        }
    }

    // MARK: The guided tour's stream

    /// The tour's own stream on screen (in memory only, never an Elf's). Nil while a reply streams (the chat can't be
    /// switched then).
    func openTourConversation() -> UUID? {
        guard !isResponding else { return nil }
        showStream(withIdentifier: ElfStreamLibrary.guidedTourStreamIdentifier)
        return activeConversation.id
    }

    /// After the tour: back to the stream from before (the selected Elf's when that one is unknown), once a reply still
    /// streaming has saved itself — and only while the tour's stream is still the one on screen, so a stream the user
    /// moved to meanwhile stays. Either way the tour's stream is then discarded.
    func returnFromTheTourConversation(_ tourConversationIdentifier: UUID?, to earlierConversationIdentifier: UUID?) async {
        for await isStillResponding in $isResponding.values where !isStillResponding {
            break
        }
        guard !Task.isCancelled else { return }
        if let tourConversationIdentifier, activeConversation.id == tourConversationIdentifier {
            let earlierStreamIdentifier = earlierConversationIdentifier
                .flatMap(streamIdentifier(forConversationIdentifier:))
                .flatMap { $0 == ElfStreamLibrary.guidedTourStreamIdentifier ? nil : $0 }
            showStream(withIdentifier: earlierStreamIdentifier ?? selectedElfIdentifier)
        }
        await discardTheToursStream()
    }

    /// The tour ended or was left: its stream goes — the window, the files waiting in its composer, its lesson material,
    /// the files kept in memory beside its messages and its store — so the next tour starts empty. Never while it is on
    /// screen (a new tour opened it again).
    private func discardTheToursStream() async {
        let tourStreamIdentifier = ElfStreamLibrary.guidedTourStreamIdentifier
        guard activeConversation.streamIdentifier != tourStreamIdentifier else { return }
        streamWindowsByStreamIdentifier[tourStreamIdentifier] = nil
        newestPageLoadingByStreamIdentifier[tourStreamIdentifier] = nil
        pendingAttachmentsWaitingByStreamIdentifier[tourStreamIdentifier] = nil
        dropLessonMaterial(ofConversationWithIdentifier: ElfStreamLibrary.conversationIdentifier(forElf: tourStreamIdentifier))
        chatConversationStore.attachmentStore.forgetAttachments(ofMessagesWithIdentifiers: nil, inStream: tourStreamIdentifier)
        chatConversationStore.forgetLessonFilesKeptInMemory(ofMessagesWithIdentifiers: nil, inStream: tourStreamIdentifier)
        await streamLibrary.discardTemporaryStore()
    }

    // MARK: Deleting and clearing

    /// Deletes one message of the stream on screen, with its files. Never one of a turn still under way. False when
    /// nothing was deleted.
    @discardableResult
    func deleteMessage(identifier messageIdentifier: UUID) async -> Bool {
        let streamIdentifier = activeConversation.streamIdentifier
        guard canDeleteMessage(identifier: messageIdentifier) else { return false }
        do {
            // From what an earlier launch saved too, while Save chats is off.
            try await streamLibrary.deleteMessage(identifier: messageIdentifier, inStreamOf: streamIdentifier)
        } catch {
            companionLogger.error("A message couldn't be deleted: \(error.localizedDescription, privacy: .public)")
            return false
        }
        changeWindow(ofStreamWithIdentifier: streamIdentifier) { window in
            window.messages.removeAll { $0.id == messageIdentifier }
            window.placeByMessageIdentifier[messageIdentifier] = nil
        }
        unsavedMessageIdentifiers.remove(messageIdentifier)
        dropLessonMaterial(ofReplyWithIdentifier: messageIdentifier)
        chatConversationStore.attachmentStore.forgetAttachments(ofMessagesWithIdentifiers: [messageIdentifier], inStream: streamIdentifier)
        chatConversationStore.forgetLessonFilesKeptInMemory(ofMessagesWithIdentifiers: [messageIdentifier], inStream: streamIdentifier)
        chatConversationStore.forgetScreenshotFileChecks()
        return true
    }

    /// Whether a message can be deleted now: never the question or reply of a turn still under way.
    func canDeleteMessage(identifier messageIdentifier: UUID) -> Bool {
        let messagesOfTurnsUnderWay = turnExchangesByConversationIdentifier.values.flatMap { turnExchanges in
            turnExchanges.flatMap { [$0.userMessageIdentifier, $0.assistantMessageIdentifier] }
        }
        return !messagesOfTurnsUnderWay.contains(messageIdentifier)
    }

    /// Clears an Elf's history: all of it, or what's older than a date. Refused while a turn is under way, which could
    /// still be writing files into the folders a clear empties. False when nothing was cleared.
    @discardableResult
    func clearHistory(ofElf elfIdentifier: String, olderThan cutoffDate: Date?) async -> Bool {
        guard !isAnyTurnUnderWay else { return false }
        do {
            // From what an earlier launch saved too, while Save chats is off.
            try await streamLibrary.clearHistory(ofElf: elfIdentifier, olderThan: cutoffDate)
        } catch {
            companionLogger.error("An Elf's history couldn't be cleared: \(error.localizedDescription, privacy: .public)")
            return false
        }
        let clearedMessageIdentifiers: Set<UUID>? = cutoffDate.map { cutoffDate in
            Set((loadedStreamWindow(forStreamIdentifier: elfIdentifier)?.messages ?? []).filter { $0.createdAt < cutoffDate }.map(\.id))
        }
        forgetClearedHistory(ofStream: elfIdentifier, clearedMessageIdentifiers: clearedMessageIdentifiers)
        return true
    }

    /// What the chat holds of a cleared history goes too: files and lessons kept in memory, lesson material, and the
    /// window, which is read again from the store. `clearedMessageIdentifiers` nil: the whole stream.
    private func forgetClearedHistory(ofStream streamIdentifier: String, clearedMessageIdentifiers: Set<UUID>?) {
        chatConversationStore.attachmentStore.forgetAttachments(ofMessagesWithIdentifiers: clearedMessageIdentifiers, inStream: streamIdentifier)
        chatConversationStore.forgetLessonFilesKeptInMemory(ofMessagesWithIdentifiers: clearedMessageIdentifiers, inStream: streamIdentifier)
        chatConversationStore.forgetScreenshotFileChecks()
        if let clearedMessageIdentifiers {
            for clearedMessageIdentifier in clearedMessageIdentifiers {
                dropLessonMaterial(ofReplyWithIdentifier: clearedMessageIdentifier)
            }
        } else {
            dropLessonMaterial(ofConversationWithIdentifier: ElfStreamLibrary.conversationIdentifier(forElf: streamIdentifier))
        }
        let streamIsLoaded = loadedStreamWindow(forStreamIdentifier: streamIdentifier) != nil
        changeWindow(ofStreamWithIdentifier: streamIdentifier) { window in
            window.messages = []
            window.placeByMessageIdentifier = [:]
            window.hasEarlierMessages = false
        }
        if streamIsLoaded {
            loadNewestPage(ofStreamWithIdentifier: streamIdentifier)
        }
    }

    /// Settings › Delete all chats: every stream on this Mac is emptied — on disk whatever "Save chats" says, an Elf
    /// off the roster's too, and the copies in memory (`ElfStreamLibrary.clearEveryStream`). Refused while a turn is
    /// under way, so no write of the turn lands after it (the button is disabled then:
    /// `ChatHistorySettingsSection.mayDeleteAllChats`).
    @discardableResult
    func clearEveryElfsHistory() async -> Bool {
        guard !isAnyTurnUnderWay else { return false }
        let streamIdentifiersToForget = Set(streamLibrary.everyStreamIdentifier() + loadedStreamWindows.map(\.streamIdentifier))
            .subtracting([ElfStreamLibrary.guidedTourStreamIdentifier])
        let everythingWasCleared = await streamLibrary.clearEveryStream()
        for streamIdentifier in streamIdentifiersToForget {
            forgetClearedHistory(ofStream: streamIdentifier, clearedMessageIdentifiers: nil)
        }
        return everythingWasCleared
    }

    // MARK: Services › Ask elfhub

    /// Puts text selected in another app into the composer as a quote,
    /// unsent, in the composer of the stream on screen (the selected Elf's),
    /// under anything the user had typed — the quoted text the composer
    /// holds never passes the cap, however often Services is used. Returns
    /// where the main window shows the composer: the chat.
    @discardableResult
    func placeServicesQuoteInComposer(selectedText: String) -> MainAppSection {
        let typedDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let composerText = ServicesQuote.composerText(
            forSelectedText: selectedText,
            quotedCharactersAlreadyInComposer: ServicesQuote.quotedCharacterCount(in: typedDraft)
        ) else { return sectionShowingTheComposer }
        if typedDraft.isEmpty {
            draft = composerText.text
        } else {
            draft = typedDraft + "\n\n" + composerText.text
        }
        servicesQuotedLines.formUnion(composerText.quotedLines)
        composerFocusIsPending = true
        composerFocusRequestCount += 1
        return sectionShowingTheComposer
    }

    // MARK: What's new › Try it in chat

    /// Puts a What's new example into the composer, unsent, as plain words
    /// the user may edit, send or delete (not a quote: sent, they are the
    /// user's own). Placed like a Services quote: in the composer of the
    /// stream on screen, under anything the user had typed. Returns where
    /// the main window shows the composer.
    @discardableResult
    func placeExampleInComposer(exampleWords: String) -> MainAppSection {
        let trimmedExampleWords = exampleWords.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedExampleWords.isEmpty else { return sectionShowingTheComposer }
        let typedDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if typedDraft.isEmpty {
            draft = trimmedExampleWords
        } else {
            draft = typedDraft + "\n\n" + trimmedExampleWords
        }
        composerFocusIsPending = true
        composerFocusRequestCount += 1
        return sectionShowingTheComposer
    }

    /// The main window's page with this composer: a side Elf's chat lives on its page.
    /// The chat section shows the composer of the stream on screen, whichever Elf's it is.
    private var sectionShowingTheComposer: MainAppSection {
        .chat
    }

    /// A message as it is sent: the whole text goes to the model and into
    /// the chat; only `usersOwnWords` count as what the user said.
    struct OutgoingChatMessage: Equatable {
        let text: String
        /// It carries a Services quote: the turn has read outside content.
        let quotesOutsideText: Bool
        /// The text without its quoted lines when it quotes outside text.
        let usersOwnWords: String

        init(text: String, quotesOutsideText: Bool) {
            self.text = text
            self.quotesOutsideText = quotesOutsideText
            self.usersOwnWords = quotesOutsideText ? ServicesQuote.usersOwnWords(in: text) : text
        }
    }

    // MARK: Attaching files

    /// Whether the composer's send button can send now: words or files, while
    /// idle (or words that answer an action that's waiting).
    var canSendComposedMessage: Bool {
        let hasWords = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isResponding { return canSendDraft && hasWords }
        return hasWords || !pendingAttachments.isEmpty
    }

    /// Dropped or picked files, within the limits; what's left out is said
    /// under the composer. They're read off the main thread, so typing never
    /// waits for a big file or a slow volume.
    func addAttachments(fromFileURLs fileURLs: [URL]) {
        Task { [weak self] in
            let candidates = await ChatAttachmentIntake.pendingAttachments(fromFilesAt: fileURLs)
            self?.addAttachmentCandidates(candidates)
        }
    }

    /// Everything one drop brought, taken together in the order dropped, so
    /// the notice names every file left out.
    func addDroppedItems(_ droppedItems: [ChatAttachmentDroppedItem]) {
        Task { [weak self] in
            let candidates = await ChatAttachmentIntake.pendingAttachments(fromDroppedItems: droppedItems)
            self?.addAttachmentCandidates(candidates)
        }
    }

    /// An image pasted from the clipboard (a copied screenshot, say), checked
    /// and turned into PNG off the main thread.
    func addPastedImage(_ pastedImageData: Data) {
        Task { [weak self] in
            let candidate = await ChatAttachmentIntake.pendingAttachment(fromPastedImageDataOffTheMainThread: pastedImageData)
            self?.addAttachmentCandidates([candidate])
        }
    }

    func addAttachmentCandidates(_ candidates: [Result<PendingChatAttachment, ChatAttachmentIntake.Rejection>]) {
        let intakeResult = ChatAttachmentIntake.adding(candidates, to: pendingAttachments)
        pendingAttachments = intakeResult.attachments
        attachmentIntakeNotice = ChatAttachmentIntake.noticeText(for: intakeResult.rejections)
    }

    /// The user moved to another stream: the composer's files wait with the
    /// stream they were added in, and that stream's own come back.
    private func movePendingAttachments(from previousConversation: ChatConversation, to nextConversation: ChatConversation) {
        guard previousConversation.streamIdentifier != nextConversation.streamIdentifier else { return }
        pendingAttachmentsWaitingByStreamIdentifier[previousConversation.streamIdentifier] = pendingAttachments.isEmpty ? nil : pendingAttachments
        pendingAttachments = pendingAttachmentsWaitingByStreamIdentifier.removeValue(forKey: nextConversation.streamIdentifier) ?? []
        attachmentIntakeNotice = nil
    }

    func removePendingAttachment(withIdentifier attachmentIdentifier: UUID) {
        pendingAttachments.removeAll { $0.id == attachmentIdentifier }
        attachmentIntakeNotice = nil
    }

    func dismissAttachmentIntakeNotice() {
        attachmentIntakeNotice = nil
    }

    // MARK: Sending

    func sendDraft() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachmentsToSend = pendingAttachments
        guard !trimmed.isEmpty || !attachmentsToSend.isEmpty else { return }
        let outgoingChatMessage = OutgoingChatMessage(text: trimmed, quotesOutsideText: composerHoldsServicesQuote)
        // Words to this chat's running screen agent go to its run ("stop"
        // stops it) — never a message carrying a quote from another app; a
        // yes or no to a card that's up is answered below. Files stay in the
        // composer for the next message.
        if isResponding, !trimmed.isEmpty, !outgoingChatMessage.quotesOutsideText,
           companionManager.takeUsersWordsForTheRunningScreenAgent(trimmed, from: .typed(inConversationIdentifier: activeConversation.id)) {
            draft = ""
            return
        }
        // "yes", "no" or "yes, send it" answers an action that's waiting —
        // never a message carrying a quote from another app.
        if isScreenActionWaitingForAnswer, !trimmed.isEmpty, !outgoingChatMessage.quotesOutsideText,
           companionManager.answerPendingScreenActionConfirmation(typedText: trimmed) {
            draft = ""
            return
        }
        // Exactly "allow", "yes", "don't allow", "no" or "always allow" answers the
        // foreground card waiting in this chat; anything else (and any text while
        // only a parked task's card is here) is a new message — never a message
        // carrying a quote from another app.
        if !outgoingChatMessage.quotesOutsideText,
           let (answeredCard, typedApprovalAnswer) = ElfEffectApprovalTypedAnswer.cardAnswered(
            byTypedText: trimmed,
            visibleCards: visibleEffectApprovalCards,
            messageQuotesOutsideText: outgoingChatMessage.quotesOutsideText
        ) {
            draft = ""
            answerEffectApprovalCard(answeredCard, with: typedApprovalAnswer, source: .typedText)
            return
        }
        guard !isResponding else { return }
        draft = ""
        pendingAttachments = []
        attachmentIntakeNotice = nil
        send(outgoingChatMessage, attachments: attachmentsToSend)
    }

    /// Sends a message: the composer's (`sendDraft`), or a question asked
    /// again ("Try again", which keeps whether it quoted outside text), which
    /// leaves the composer as it is.
    private func send(_ outgoingChatMessage: OutgoingChatMessage, attachments attachmentsToSend: [PendingChatAttachment]) {
        let trimmed = outgoingChatMessage.text
        guard !isResponding, !trimmed.isEmpty || !attachmentsToSend.isEmpty else { return }

        // Who answers is decided now, so the reply is theirs from the start: the selected Elf, whatever names the
        // message has in it ("Researcher, find hotels" to the main Elf is the main Elf's).
        let speakingElf = companionManager.answeringElf(forElfIdentifier: answeringElfIdentifier)
        let chosenElfIdentifier = speakingElf?.id ?? ElfManager.mainElfIdentifier
        var recordedExchange = beginExchange(
            userText: trimmed,
            inputSource: .typed,
            speakingElfIdentifier: speakingElf?.id,
            quotesOutsideText: outgoingChatMessage.quotesOutsideText,
            attachments: attachmentsToSend.map(\.attachment)
        )
        if outgoingChatMessage.quotesOutsideText {
            // Marked now, not only when the turn ends: the quote is in the
            // stream even if the turn never reaches the model (a spend limit,
            // no model), so every later turn of the session counts it.
            markTurnReadOutsideContent(inConversationWithIdentifier: recordedExchange.conversationIdentifier, kinds: [.sharedText])
        }
        // Kept beside the question (saved, or in memory while chats aren't).
        for pendingAttachment in attachmentsToSend {
            chatConversationStore.attachmentStore.keep(
                pendingAttachment,
                ownedBy: ChatAttachmentOwner(streamIdentifier: recordedExchange.streamIdentifier, messageIdentifier: recordedExchange.userMessageIdentifier)
            )
        }
        let attachmentPayloads = attachmentsToSend.map { ChatAttachmentPayload(attachment: $0.attachment, data: $0.data) }
        isResponding = true
        respondingConversationIdentifier = recordedExchange.conversationIdentifier

        currentTask = Task { [weak self] in
            guard let self else { return }
            var rawReplyText = ""
            do {
                if let typedTurnResponderForTests = self.typedTurnResponderForTests {
                    let turnResult = try await typedTurnResponderForTests(TypedTurnRequest(
                        text: trimmed,
                        chosenElfIdentifier: chosenElfIdentifier,
                        conversationIdentifier: recordedExchange.conversationIdentifier,
                        quotesOutsideText: outgoingChatMessage.quotesOutsideText
                    ))
                    self.completeExchange(recordedExchange, with: turnResult, wasStoppedByUser: Task.isCancelled)
                    self.isResponding = false
                    return
                }
                let turnResult = try await self.companionManager.respondToChatMessage(
                    trimmed,
                    chosenElfIdentifier: chosenElfIdentifier,
                    conversationIdentifier: recordedExchange.conversationIdentifier,
                    quotesOutsideText: outgoingChatMessage.quotesOutsideText,
                    attachments: attachmentPayloads,
                    onTextChunk: { chunk in
                        rawReplyText += chunk
                        self.showStreamingReply(rawReplyText: rawReplyText, for: recordedExchange)
                    },
                    onElfFileChanged: { fileChange, elfIdentifier in
                        self.recordFileChange(fileChange, elfIdentifier: elfIdentifier, for: recordedExchange)
                    },
                    onTaskHandedOff: { taskIdentifier in
                        self.recordStartedTask(taskIdentifier, for: recordedExchange)
                    },
                    onAttachmentDeliveryNotesDecided: { attachmentDeliveryNotes in
                        // Saved as soon as they're decided, so a turn that then
                        // fails or is stopped still shows what wasn't sent.
                        self.recordAttachmentDeliveryNotes(attachmentDeliveryNotes, for: recordedExchange)
                    },
                    onScreenAgentProgress: { screenAgentProgress in
                        self.recordScreenAgentProgress(screenAgentProgress, for: recordedExchange)
                    },
                    onLanguageModelSwitched: { switchNotice in
                        self.showLanguageModelSwitchNotice(
                            switchNotice,
                            inConversationWithIdentifier: recordedExchange.conversationIdentifier
                        )
                        guard switchNotice.restartsTheReply else { return }
                        recordedExchange = self.restartExchangeAfterLanguageModelSwitch(
                            recordedExchange,
                            userText: trimmed,
                            inputSource: .typed,
                            rawReplyTextSoFar: rawReplyText,
                            quotesOutsideText: outgoingChatMessage.quotesOutsideText
                        )
                        rawReplyText = ""
                    }
                )
                // Esc can land as a run ends on its own: the turn returns
                // instead of throwing, and is marked where it stopped.
                self.completeExchange(recordedExchange, with: turnResult, wasStoppedByUser: Task.isCancelled)
            } catch where ReplyStopDetection.isStoppedByUser(error, taskIsCancelled: Task.isCancelled) {
                // Esc: keep what arrived and mark where it stopped — not an
                // error (see ReplyStopDetection).
                self.saveInterruptedExchange(recordedExchange, rawReplyTextSoFar: rawReplyText)
            } catch {
                self.failExchange(recordedExchange, with: error)
                self.companionManager.errorReportPresenter.offerReport(for: error, origin: .typedChat)
            }
            self.isResponding = false
        }
    }

    /// Stops a typed reply that is still streaming (Esc). The send task's
    /// cancellation path saves what arrived so far as an interrupted reply.
    func stopCurrentReply() {
        guard isResponding else { return }
        currentTask?.cancel()
    }

    /// Stops the typed reply only when it answers in that chat (leaving the
    /// tour stops the tour chat's reply, never another chat's). True when
    /// one was stopped.
    @discardableResult
    func stopCurrentReply(inConversationWithIdentifier conversationIdentifier: UUID) -> Bool {
        guard isResponding, respondingConversationIdentifier == conversationIdentifier else { return false }
        currentTask?.cancel()
        return true
    }

    // MARK: Recording exchanges (typed and spoken)

    /// Where one question and its reply live, so the reply can be filled in
    /// even if the user switches to another stream while it streams.
    struct RecordedExchange {
        let conversationIdentifier: UUID
        /// The stream it's in: an Elf's, or the tour's.
        let streamIdentifier: String
        let userMessageIdentifier: UUID
        let assistantMessageIdentifier: UUID
        /// The side elf answering (nil: the main elf).
        var speakingElfIdentifier: String? = nil
    }

    /// Adds the question and an empty reply bubble to the stream of the Elf
    /// that answers — the stream on screen when its Elf answers (the tour's
    /// too), else that Elf's own — and writes them there.
    func beginExchange(
        userText: String,
        inputSource: StoredChatMessage.InputSource,
        speakingElfIdentifier: String? = nil,
        quotesOutsideText: Bool = false,
        attachments: [ChatAttachment] = [],
        wasHeardHandsFree: Bool = false
    ) -> RecordedExchange {
        // A replay asked for earlier and never seen doesn't start over a new
        // question, nor does one whose reply is still being said.
        lessonCardsWaitingToStartReplay.removeAll()
        lessonReplayExchangeGeneration += 1
        let streamIdentifier = streamIdentifierForTurn(answeredBy: speakingElfIdentifier)
        var exchangeIdentifiers: (userMessageIdentifier: UUID, assistantMessageIdentifier: UUID)?
        updateStream(withIdentifier: streamIdentifier, savingToDisk: true) { conversation in
            exchangeIdentifiers = conversation.appendExchange(
                userText: userText,
                inputSource: inputSource,
                speakingElfIdentifier: speakingElfIdentifier,
                quotesOutsideText: quotesOutsideText,
                attachments: attachments,
                wasHeardHandsFree: wasHeardHandsFree
            )
        }
        let recordedExchange = RecordedExchange(
            conversationIdentifier: ElfStreamLibrary.conversationIdentifier(forElf: streamIdentifier),
            streamIdentifier: streamIdentifier,
            userMessageIdentifier: exchangeIdentifiers?.userMessageIdentifier ?? UUID(),
            assistantMessageIdentifier: exchangeIdentifiers?.assistantMessageIdentifier ?? UUID(),
            speakingElfIdentifier: speakingElfIdentifier
        )
        turnExchangesByConversationIdentifier[recordedExchange.conversationIdentifier] = [recordedExchange]
        return recordedExchange
    }

    /// The stream a turn answered by this Elf goes in: the one on screen when its Elf is the one answering, else the
    /// answering Elf's own.
    private func streamIdentifierForTurn(answeredBy speakingElfIdentifier: String?) -> String {
        let answeringElfIdentifier = speakingElfIdentifier ?? ElfManager.mainElfIdentifier
        let elfOfTheStreamOnScreen = activeConversation.elfIdentifier ?? ElfManager.mainElfIdentifier
        return answeringElfIdentifier == elfOfTheStreamOnScreen ? activeConversation.streamIdentifier : answeringElfIdentifier
    }

    /// The turn ended (answered, failed or stopped): its messages are no longer under way.
    private func endTurn(of recordedExchange: RecordedExchange) {
        guard let turnExchanges = turnExchangesByConversationIdentifier[recordedExchange.conversationIdentifier],
              turnExchanges.contains(where: { $0.assistantMessageIdentifier == recordedExchange.assistantMessageIdentifier }) else { return }
        turnExchangesByConversationIdentifier[recordedExchange.conversationIdentifier] = nil
    }

    // MARK: The safety mark

    /// The turn under way in this stream read outside content (a page, a file, the screen, an attachment, shared
    /// text): its question and replies are marked, and the session with them, so every later turn of the session
    /// counts it and a later session gets only the question (`ElfStreamHistoryBuilder`).
    func markTurnReadOutsideContent(inConversationWithIdentifier conversationIdentifier: UUID, kinds: Set<ElfChangeLogEntry.Influence>) {
        guard !kinds.isEmpty, let streamIdentifier = streamIdentifier(forConversationIdentifier: conversationIdentifier) else { return }
        let markedMessageIdentifiers = (turnExchangesByConversationIdentifier[conversationIdentifier] ?? []).flatMap { turnExchange in
            [turnExchange.userMessageIdentifier, turnExchange.assistantMessageIdentifier]
        }
        markStream(withIdentifier: streamIdentifier, messageIdentifiers: markedMessageIdentifiers, kinds: kinds)
    }

    /// Writes a safety mark instead of the store itself. Only unit tests set it, to make a mark's write fail.
    var safetyMarkWriterForTests: (@Sendable (ElfStreamStore, [UUID], Set<ElfChangeLogEntry.Influence>) async throws -> Void)?

    private func markStream(withIdentifier streamIdentifier: String, messageIdentifiers: [UUID], kinds: Set<ElfChangeLogEntry.Influence>) {
        changeWindow(ofStreamWithIdentifier: streamIdentifier) { window in
            window.hasReadOutsideContent = true
            window.outsideContentKindsRead.formUnion(kinds)
            window.messageIdentifiersMarkedThisLaunch.formUnion(messageIdentifiers)
            for markedMessageIdentifier in messageIdentifiers {
                window.placeByMessageIdentifier[markedMessageIdentifier]?.turnReadOutsideContent = true
            }
        }
        unwrittenMarkCountByStreamIdentifier[streamIdentifier, default: 0] += 1
        let safetyMarkWriter = safetyMarkWriterForTests
        // Throws only when the store couldn't be opened (the mark wasn't written then either).
        let markWriting = try? streamLibrary.schedule(onStreamOf: streamIdentifier) { store -> SafetyMarkWriteOutcome in
            do {
                if let safetyMarkWriter {
                    try await safetyMarkWriter(store, messageIdentifiers, kinds)
                } else {
                    try await store.markTurnReadOutsideContent(messageIdentifiers: messageIdentifiers, kinds: kinds)
                }
            } catch {
                return SafetyMarkWriteOutcome(
                    markWasWritten: false,
                    currentSession: try? await store.currentSession(),
                    failureDescription: error.localizedDescription
                )
            }
            return SafetyMarkWriteOutcome(markWasWritten: true, currentSession: try? await store.currentSession(), failureDescription: nil)
        }
        Task { [weak self] in
            var writeOutcome = SafetyMarkWriteOutcome(markWasWritten: false, currentSession: nil, failureDescription: "the stream couldn't be opened")
            if let markWriting, let finishedWriteOutcome = try? await markWriting.value {
                writeOutcome = finishedWriteOutcome
            }
            guard let self else { return }
            self.unwrittenMarkCountByStreamIdentifier[streamIdentifier, default: 1] -= 1
            if let failureDescription = writeOutcome.failureDescription {
                companionLogger.error("A turn's safety mark couldn't be written: \(failureDescription, privacy: .public)")
            }
            if !writeOutcome.markWasWritten {
                self.rememberUnpersistedSafetyMark(inStreamWithIdentifier: streamIdentifier, sessionAtFailure: writeOutcome.currentSession)
            }
            if let currentSession = writeOutcome.currentSession {
                self.applyCurrentSession(currentSession, toStreamWithIdentifier: streamIdentifier)
            }
        }
    }

    /// How a safety mark's write went, and the store's current session right after (nil when it couldn't be read).
    private nonisolated struct SafetyMarkWriteOutcome: Sendable {
        let markWasWritten: Bool
        let currentSession: ElfStreamSession?
        /// Why the mark wasn't written, for the log.
        let failureDescription: String?
    }

    /// A safety mark that couldn't be written (a full disk, an I/O error): the session it was asked in, as the store
    /// said right after (nil when even that couldn't be read).
    private struct UnpersistedSafetyMark {
        let sessionAtFailure: ElfStreamSession?
    }

    /// Each stream's mark that couldn't be written, in memory only: the stream counts as marked until that session
    /// ends (or elfhub relaunches), never as clean because the store's session never got the mark. Fails closed.
    private var unpersistedSafetyMarkByStreamIdentifier: [String: UnpersistedSafetyMark] = [:]

    private func rememberUnpersistedSafetyMark(inStreamWithIdentifier streamIdentifier: String, sessionAtFailure: ElfStreamSession?) {
        // One already held with no known session holds until relaunch: never traded for a narrower one.
        if let heldMark = unpersistedSafetyMarkByStreamIdentifier[streamIdentifier], heldMark.sessionAtFailure == nil { return }
        unpersistedSafetyMarkByStreamIdentifier[streamIdentifier] = UnpersistedSafetyMark(sessionAtFailure: sessionAtFailure)
    }

    /// Whether a mark that couldn't be written still holds for the stream's current session: always when its session
    /// couldn't be read, else while it is the same session (the same identifier and start: an empty session started
    /// over keeps its identifier). A session that ended lets it go.
    private func unpersistedSafetyMarkStillHolds(inStreamWithIdentifier streamIdentifier: String, currentSession: ElfStreamSession) -> Bool {
        guard let unpersistedSafetyMark = unpersistedSafetyMarkByStreamIdentifier[streamIdentifier] else { return false }
        guard let sessionAtFailure = unpersistedSafetyMark.sessionAtFailure else { return true }
        if sessionAtFailure.identifier == currentSession.identifier && sessionAtFailure.startedAt == currentSession.startedAt {
            return true
        }
        unpersistedSafetyMarkByStreamIdentifier[streamIdentifier] = nil
        return false
    }

    /// Whether the current session of this stream has read outside content, as its store says (with any mark asked
    /// for and not written yet). A store that can't be read counts as marked, and so does a conversation no stream
    /// answers to (its Elf left the roster mid-turn, say): gone is never clean.
    func currentSessionHasReadOutsideContent(inConversationWithIdentifier conversationIdentifier: UUID) async -> Bool {
        guard let streamIdentifier = streamIdentifier(forConversationIdentifier: conversationIdentifier) else { return true }
        do {
            let currentSession = try await streamLibrary.perform(onStreamOf: streamIdentifier) { store in
                try await store.currentSession()
            }
            if unpersistedSafetyMarkStillHolds(inStreamWithIdentifier: streamIdentifier, currentSession: currentSession) { return true }
            let marksStillUnwritten = (unwrittenMarkCountByStreamIdentifier[streamIdentifier] ?? 0) > 0
            let windowIsMarked = loadedStreamWindow(forStreamIdentifier: streamIdentifier)?.hasReadOutsideContent ?? false
            return currentSession.hasReadOutsideContent || (marksStillUnwritten && windowIsMarked)
        } catch {
            return true
        }
    }

    /// What the model is given of this stream before a turn: read from the store, so the safety marks are the ones
    /// written (`ElfStreamHistoryBuilder`). Only the reply still being written is left out (it has no text yet).
    func historyTurns(forConversationWithIdentifier conversationIdentifier: UUID, taskTitles: [UUID: String]) async -> [LanguageModelHistoryTurn] {
        guard let streamIdentifier = streamIdentifier(forConversationIdentifier: conversationIdentifier) else { return [] }
        let recordCountRead = Self.historyRecordCountRead
        guard let streamReading = try? await streamLibrary.perform(onStreamOf: streamIdentifier, { store in
            (try await store.newestMessages(limit: recordCountRead), try await store.currentSession(), try await store.summary())
        }) else { return [] }
        let (newestRecords, currentSession, summary) = streamReading
        return ElfStreamHistoryBuilder.historyTurns(
            records: newestRecords,
            currentSessionIdentifier: currentSession.identifier,
            summary: summary,
            taskTitles: taskTitles
        )
    }

    /// How many of the newest messages a turn's history is built from: more than the budget can hold, so the budget
    /// (`ConversationHistoryBudget`), not this, decides what's carried.
    static let historyRecordCountRead = 200

    /// Streams the reply into its bubble with guidance tags hidden (even
    /// half-written ones). Not saved until the turn ends.
    func showStreamingReply(rawReplyText: String, for recordedExchange: RecordedExchange) {
        updateConversation(withIdentifier: recordedExchange.conversationIdentifier, savingToDisk: false) { conversation in
            conversation.setText(
                SpokenSentenceSegmenter.speakableText(fromPartialResponse: rawReplyText),
                ofMessageWithIdentifier: recordedExchange.assistantMessageIdentifier
            )
        }
    }

    /// The decoder's clean reply replaces the streamed text, and the first
    /// screenshot the Elf saw is kept with the question (with the marks drawn
    /// on it, as data) if the user turned that on — none when it never
    /// looked at the screen.
    func completeExchange(_ recordedExchange: RecordedExchange, with turnResult: CompanionTurnPipeline.TurnResult, wasStoppedByUser: Bool = false) {
        let screenshotFileName = turnResult.originalScreenshotJPEGData.flatMap { originalScreenshotJPEGData in
            chatConversationStore.saveScreenshot(
                originalScreenshotJPEGData,
                forMessageWithIdentifier: recordedExchange.userMessageIdentifier,
                inStream: recordedExchange.streamIdentifier
            )
        }
        // Marks placed on a later screenshot (a later look, or the screen
        // after the screen agent's work) are kept with that image, as the
        // reply's own.
        let replyScreenshotFileName = turnResult.guidanceScreenshotJPEGData.flatMap { guidanceScreenshotJPEGData in
            chatConversationStore.saveScreenshot(
                guidanceScreenshotJPEGData,
                forMessageWithIdentifier: recordedExchange.assistantMessageIdentifier,
                inStream: recordedExchange.streamIdentifier
            )
        }
        let marksAreOnTheirOwnScreenshot = turnResult.guidanceScreenshotJPEGData != nil
        updateConversation(withIdentifier: recordedExchange.conversationIdentifier, savingToDisk: true) { conversation in
            conversation.setText(
                // A stopped reply with no text says so in its bubble instead.
                turnResult.spokenText.isEmpty ? (wasStoppedByUser ? "" : "…") : turnResult.spokenText,
                ofMessageWithIdentifier: recordedExchange.assistantMessageIdentifier
            )
            conversation.recordScreenshot(
                fileName: screenshotFileName,
                // Never drawn over the question's image when they were placed on a later one.
                screenGuidance: marksAreOnTheirOwnScreenshot ? nil : turnResult.shownScreenGuidance,
                userInk: turnResult.shownUserInk,
                userMessageIdentifier: recordedExchange.userMessageIdentifier,
                assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier
            )
            conversation.recordReplyScreenshot(
                fileName: replyScreenshotFileName,
                screenGuidance: turnResult.shownScreenGuidance,
                assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier
            )
            conversation.recordNotepad(turnResult.shownNotepad, assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier)
            conversation.recordLessonUse(turnResult.lessonUse, assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier)
            conversation.setAttachmentDeliveryNotes(
                turnResult.attachmentDeliveryNotes,
                userMessageIdentifier: recordedExchange.userMessageIdentifier
            )
            conversation.recordSpeakingElf(turnResult.elfIdentifier, assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier)
            conversation.recordStartedTasks(turnResult.startedTaskIdentifiers, assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier)
            conversation.recordFileChanges(
                turnResult.elfFileChanges.map { fileChange in
                    SavedElfFileChange(
                        changeEntryIdentifier: fileChange.id,
                        elfIdentifier: turnResult.elfIdentifier ?? ElfManager.mainElfIdentifier,
                        note: ElfFileTools.chatNote(for: fileChange)
                    )
                },
                assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier
            )
            if wasStoppedByUser {
                conversation.markStoppedByUser(assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier)
            }
            // A finished turn closes its sub-tasks itself; one still open
            // here ended without saying how.
            conversation.closeOpenScreenAgentSubtasks(
                assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier,
                as: wasStoppedByUser ? .stoppedByUser : .interrupted,
                at: Date()
            )
            conversation.closeRunningKitActivities(
                assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier,
                wasStoppedByUser: wasStoppedByUser,
                at: Date()
            )
        }
        endLiveScreenWork(for: recordedExchange)
        endTurn(of: recordedExchange)
        holdLessonMaterial(of: turnResult, for: recordedExchange, wasStoppedByUser: wasStoppedByUser)
        openReplayedLesson(of: turnResult, for: recordedExchange, wasStoppedByUser: wasStoppedByUser)
        onReplyCompletedInStream?(recordedExchange.streamIdentifier)
    }


    /// "Juniper" above a reply a side Elf gave; nil for the main Elf's.
    func speakerLabel(for message: StoredChatMessage) -> String? {
        guard let speakingElfIdentifier = message.speakingElfIdentifier else { return nil }
        guard let speakingElf = companionManager.elfManager.elf(withIdentifier: speakingElfIdentifier) else {
            return speakingElfIdentifier
        }
        return speakingElf.configuration.identity.name
    }

    /// The avatar beside a reply: the Elf that gave it (the main Elf when
    /// none is recorded), with its picture or color, or just its name and a
    /// fill when that Elf is gone.
    func speakerAvatar(for message: StoredChatMessage, size: CGFloat) -> ElfAvatar {
        let speakingElfIdentifier = message.speakingElfIdentifier ?? ElfManager.mainElfIdentifier
        guard let speakingElf = companionManager.elfManager.elf(withIdentifier: speakingElfIdentifier) else {
            return ElfAvatar(
                name: speakingElfIdentifier,
                fillIndex: ElfAvatarAppearance.fillIndex(forElfIdentifier: speakingElfIdentifier, avatarColorIndex: nil),
                size: size
            )
        }
        return ElfAvatar(elf: speakingElf, size: size)
    }

    /// A reply's markdown and cards, parsed once per version of its text.
    private let replyCardSegmentsCache = ReplyCardSegmentsCache()

    func replyCardSegments(for message: StoredChatMessage) -> [IdentifiedReplyMarkdownSegment] {
        replyCardSegmentsCache.segments(forMessageIdentifier: message.id, replyMarkdown: message.text)
    }

    /// The background tasks, for the result pages under the replies that started them.
    var elfTaskScheduler: ElfTaskScheduler {
        companionManager.elfTaskScheduler
    }

    /// Where a reply's files card may open files: the folder of the Elf
    /// that wrote it, and the attachments of the reply's own session (named
    /// `attachment:<name>`).
    func replyCardFileLocator(for message: StoredChatMessage) -> ReplyCardFileLocator {
        let speakingElfIdentifier = message.speakingElfIdentifier ?? ElfManager.mainElfIdentifier
        let messagesWindow = ([activeConversation] + Array(streamWindowsByStreamIdentifier.values))
            .first { window in window.messages.contains { $0.id == message.id } }
        return ReplyCardFileLocator(
            elf: companionManager.elfManager.elf(withIdentifier: speakingElfIdentifier),
            chatAttachments: messagesWindow.map { window in
                chatConversationStore.attachmentStore.replyCardAttachments(
                    of: window.messagesInSession(ofMessageWithIdentifier: message.id),
                    inStream: window.streamIdentifier
                )
            } ?? []
        )
    }

    /// The attachments a reply card of this stream's current session may name.
    func replyCardChatAttachments(inConversationWithIdentifier conversationIdentifier: UUID) -> [ReplyCardChatAttachment] {
        guard let streamIdentifier = streamIdentifier(forConversationIdentifier: conversationIdentifier),
              let window = loadedStreamWindow(forStreamIdentifier: streamIdentifier) else { return [] }
        return chatConversationStore.attachmentStore.replyCardAttachments(of: window.messagesInCurrentSession, inStream: streamIdentifier)
    }

    /// Shows a file change under the reply as soon as the elf makes it, so
    /// a reply stopped with Esc still lists (and can undo) what it saved.
    func recordFileChange(_ fileChange: ElfChangeLogEntry, elfIdentifier: String, for recordedExchange: RecordedExchange) {
        updateConversation(withIdentifier: recordedExchange.conversationIdentifier, savingToDisk: true) { conversation in
            conversation.recordFileChanges(
                [SavedElfFileChange(changeEntryIdentifier: fileChange.id, elfIdentifier: elfIdentifier, note: ElfFileTools.chatNote(for: fileChange))],
                assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier
            )
        }
    }

    /// Shows a task's page under the reply as soon as the turn hands it off,
    /// so a reply stopped with Esc, or one that failed, still shows it.
    func recordStartedTask(_ taskIdentifier: UUID, for recordedExchange: RecordedExchange) {
        updateConversation(withIdentifier: recordedExchange.conversationIdentifier, savingToDisk: true) { conversation in
            conversation.recordStartedTasks([taskIdentifier], assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier)
        }
    }

    /// Whether the row under a reply offers "Open page": the path its note
    /// names (`SavedElfFileChange.notedPath`) is a page `ElfHome` would open
    /// now. A cheap look, without the change log, since every row asks it;
    /// the click judges the change itself (`elfPage(savedBy:)`).
    func savedFileMayBeElfPage(_ savedFileChange: SavedElfFileChange) -> Bool {
        guard !savedFileChange.isUndone,
              let notedPath = savedFileChange.notedPath,
              !notedPath.hasPrefix("/"),
              ElfHome.pageFileExtensions.contains(URL(fileURLWithPath: notedPath).pathExtension.lowercased()),
              let changedElf = companionManager.elfManager.elf(withIdentifier: savedFileChange.elfIdentifier) else { return false }
        return changedElf.home.elfPage(forPath: notedPath) != nil
    }

    /// The page a file change under a reply saved, when it is an .html page
    /// in that Elf's folder that may open inside elfhub (ElfPageWindow),
    /// judged by `ElfHome` now. Only a change whose note names a page reads
    /// the change log; asked at the click.
    func elfPage(savedBy savedFileChange: SavedElfFileChange) -> (page: ElfPageLocation, elfHome: ElfHome)? {
        let notedPathExtension = URL(fileURLWithPath: savedFileChange.note).pathExtension.lowercased()
        guard !savedFileChange.isUndone,
              ElfHome.pageFileExtensions.contains(notedPathExtension),
              let changedElf = companionManager.elfManager.elf(withIdentifier: savedFileChange.elfIdentifier),
              let changeEntry = ElfChangeLog(home: changedElf.home).entries().first(where: { $0.id == savedFileChange.changeEntryIdentifier }),
              changeEntry.newContentSHA256 != nil else { return nil }
        let savedPath = changeEntry.renamedToPath ?? changeEntry.path
        // A file in a folder the user granted is logged by its full path: not the Elf's page.
        guard !savedPath.hasPrefix("/"), let savedPage = changedElf.home.elfPage(forPath: savedPath) else { return nil }
        return (savedPage, changedElf.home)
    }

    /// Undoes a file change shown under a reply, through that elf's change
    /// log. Throws `ElfChangeLogError.fileChangedSinceThisChange` when the
    /// file changed since, so the user can choose to undo anyway (`force`).
    func undoFileChange(_ savedFileChange: SavedElfFileChange, force: Bool) throws {
        guard let changedElf = companionManager.elfManager.elf(withIdentifier: savedFileChange.elfIdentifier) else {
            throw ElfManagerError.unknownElf(savedFileChange.elfIdentifier)
        }
        do {
            try ElfChangeLog(home: changedElf.home).undo(entryIdentifier: savedFileChange.changeEntryIdentifier, force: force)
        } catch ElfChangeLogError.alreadyUndone {
            // Undone from the hub already: just show it as undone.
        }
        updateConversation(withIdentifier: activeConversation.id, savingToDisk: true) { conversation in
            conversation.markFileChangeUndone(changeEntryIdentifier: savedFileChange.changeEntryIdentifier)
        }
    }

    /// Interrupted (the user spoke again or stopped it): keep whatever
    /// streamed so far, including any notepad lines already written. An
    /// empty reply is left out of the model's history.
    /// A reply the user stopped (Esc, or speaking again): what streamed so
    /// far stays in its bubble, the screen steps already taken stay listed
    /// under it, and it's marked as stopped there — never shown as an error.
    /// A reply cut short because the ChatGPT plan handed the turn to the
    /// fallback model is kept the same way, without the stop mark.
    func saveInterruptedExchange(_ recordedExchange: RecordedExchange, rawReplyTextSoFar: String, wasStoppedByUser: Bool = true) {
        updateConversation(withIdentifier: recordedExchange.conversationIdentifier, savingToDisk: true) { conversation in
            conversation.setText(
                SpokenSentenceSegmenter.speakableText(fromPartialResponse: rawReplyTextSoFar)
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                ofMessageWithIdentifier: recordedExchange.assistantMessageIdentifier
            )
            conversation.recordNotepad(
                NotepadTagParser.notepad(fromResponseText: rawReplyTextSoFar),
                assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier
            )
            if wasStoppedByUser {
                conversation.markStoppedByUser(assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier)
            }
            conversation.closeOpenScreenAgentSubtasks(
                assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier,
                as: wasStoppedByUser ? .stoppedByUser : .interrupted,
                at: Date()
            )
            conversation.closeRunningKitActivities(
                assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier,
                wasStoppedByUser: wasStoppedByUser,
                at: Date()
            )
        }
        endLiveScreenWork(for: recordedExchange)
        // A reply cut short for a restart on the fallback model belongs to a turn that goes on.
        if wasStoppedByUser {
            endTurn(of: recordedExchange)
        }
    }

    /// A step a screen run just took, listed under the reply as it happens.
    /// In the open chat it's only kept in memory: the record's change that
    /// follows each step at once writes both (and so does Esc's). A chat
    /// that isn't open has no copy in memory to hold it, so it's written.
    func recordScreenStep(_ stepDescription: String, for recordedExchange: RecordedExchange) {
        let isInTheOpenChat = activeConversation.id == recordedExchange.conversationIdentifier
        updateConversation(withIdentifier: recordedExchange.conversationIdentifier, savingToDisk: !isInTheOpenChat) { conversation in
            conversation.recordScreenStep(stepDescription, assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier)
        }
    }

    /// The screen agent's record of the reply's screen work, saved to disk
    /// each time it changes so Esc or quitting keeps it.
    func recordScreenAgentRun(_ screenAgentRun: SavedScreenAgentRun, for recordedExchange: RecordedExchange) {
        updateConversation(withIdentifier: recordedExchange.conversationIdentifier, savingToDisk: true) { conversation in
            conversation.recordScreenAgentRun(screenAgentRun, assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier)
        }
        if screenAgentRun.hasOpenSubtask {
            replyIdentifierWithLiveScreenWork = recordedExchange.assistantMessageIdentifier
        } else {
            endLiveScreenWork(for: recordedExchange)
        }
    }

    private func endLiveScreenWork(for recordedExchange: RecordedExchange) {
        if replyIdentifierWithLiveScreenWork == recordedExchange.assistantMessageIdentifier {
            replyIdentifierWithLiveScreenWork = nil
            liveScreenAgentProgressNote = nil
        }
    }

    /// The flat step list is still written: older builds and the bubble's
    /// own text read it.
    func recordScreenAgentProgress(_ screenAgentProgress: ScreenAgentProgress, for recordedExchange: RecordedExchange) {
        switch screenAgentProgress {
        case let .stepPerformed(stepDescription):
            recordScreenStep(stepDescription, for: recordedExchange)
        case let .runChanged(screenAgentRun):
            recordScreenAgentRun(screenAgentRun, for: recordedExchange)
        case let .progressNote(noteText):
            liveScreenAgentProgressNote = noteText
        case let .kitActivityChanged(kitActivity):
            // Saved each time, so Esc or quitting keeps what ran.
            updateConversation(withIdentifier: recordedExchange.conversationIdentifier, savingToDisk: true) { conversation in
                conversation.recordKitActivity(kitActivity, assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier)
            }
        }
    }

    /// The ChatGPT plan stopped partway and the fallback model answers the
    /// same question from the start. A reply that had already begun is kept
    /// as interrupted and the new answer gets its own exchange in the same
    /// stream (even if the user has opened another one since); if nothing had
    /// streamed yet, the same reply bubble is reused.
    func restartExchangeAfterLanguageModelSwitch(
        _ recordedExchange: RecordedExchange,
        userText: String,
        inputSource: StoredChatMessage.InputSource,
        rawReplyTextSoFar: String,
        quotesOutsideText: Bool = false
    ) -> RecordedExchange {
        guard !rawReplyTextSoFar.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return recordedExchange
        }
        saveInterruptedExchange(recordedExchange, rawReplyTextSoFar: rawReplyTextSoFar, wasStoppedByUser: false)
        var restartedExchange = recordedExchange
        updateConversation(withIdentifier: recordedExchange.conversationIdentifier, savingToDisk: true) { conversation in
            // The same files go with the question again (they're kept with the chat already).
            let originalAttachments = conversation.messages.first { $0.id == recordedExchange.userMessageIdentifier }?.attachments ?? []
            // Heard hands-free the first time, still heard hands-free.
            let originalWasHeardHandsFree = conversation.messages.first { $0.id == recordedExchange.userMessageIdentifier }?.wasHeardHandsFree ?? false
            let exchangeIdentifiers = conversation.appendExchange(
                userText: userText,
                inputSource: inputSource,
                speakingElfIdentifier: recordedExchange.speakingElfIdentifier,
                quotesOutsideText: quotesOutsideText,
                attachments: originalAttachments.map { attachment in
                    var attachmentWithoutNote = attachment
                    attachmentWithoutNote.deliveryNote = nil
                    return attachmentWithoutNote
                },
                wasHeardHandsFree: originalWasHeardHandsFree
            )
            restartedExchange = RecordedExchange(
                conversationIdentifier: recordedExchange.conversationIdentifier,
                streamIdentifier: recordedExchange.streamIdentifier,
                userMessageIdentifier: exchangeIdentifiers.userMessageIdentifier,
                assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier,
                speakingElfIdentifier: recordedExchange.speakingElfIdentifier
            )
        }
        turnExchangesByConversationIdentifier[recordedExchange.conversationIdentifier, default: []].append(restartedExchange)
        return restartedExchange
    }

    /// A switch away from a model at its spend limit says the same as that limit's banner and offers its fix, so it
    /// takes the banner's place. Matched by the limit, not the whole error: the stop names the model it stopped.
    func showLanguageModelSwitchNotice(
        _ switchNotice: LanguageModelSwitchNotice,
        inConversationWithIdentifier conversationIdentifier: UUID
    ) {
        languageModelSwitchChatNotice = LanguageModelSwitchChatNotice(
            switchNotice: switchNotice,
            conversationIdentifier: conversationIdentifier
        )
        if case .switchedToFallback(let fallbackSwitch) = switchNotice,
           case .spendLimitReached(let spendLimitReachedError) = fallbackSwitch.reason,
           let spendLimitNotice,
           spendLimitNotice.scope == SpendLimitNotice(stoppedBy: spendLimitReachedError).scope {
            self.spendLimitNotice = nil
        }
    }

    func dismissLanguageModelSwitchNotice() {
        languageModelSwitchChatNotice = nil
    }

    /// The switch banner's button: the place that fixes the cause opens, and the banner closes because the user went
    /// to deal with it, as the spend-limit banner does.
    func takeLanguageModelSwitchNoticeAction() {
        guard let switchNoticeAction = visibleLanguageModelSwitchNotice?.action else { return }
        onLanguageModelSwitchNoticeAction?(switchNoticeAction)
        languageModelSwitchChatNotice = nil
    }

    /// The newest notice says where spend stands now, so it replaces the one shown — except that a heads-up never
    /// hides a stop, whose Raise limit the user needs first.
    func showSpendLimitNotice(_ notice: SpendLimitNotice) {
        if !notice.saysRequestsAreStopped, let spendLimitNotice, spendLimitNotice.saysRequestsAreStopped {
            return
        }
        spendLimitNotice = notice
    }

    /// A foreground turn on this provider was let through: a stop it shows no longer holds (the limit was raised
    /// elsewhere, the month turned, or the user switched model) is taken down.
    func takeDownSpendLimitNotice(outdatedByTurnAdmittedOn admittedProviderIdentity: UsageProviderIdentity, countsTowardTotal: Bool) {
        guard let spendLimitNotice,
              spendLimitNotice.isOutdated(byTurnAdmittedOn: admittedProviderIdentity, countsTowardTotal: countsTowardTotal) else { return }
        self.spendLimitNotice = nil
    }

    /// The limits changed: a notice about a limit that's no longer set at that value is taken down.
    func takeDownSpendLimitNotice(outdatedByLimits limits: SpendLimits) {
        guard let spendLimitNotice, !spendLimitNotice.stillHolds(underLimits: limits) else { return }
        self.spendLimitNotice = nil
    }

    func dismissSpendLimitNotice() {
        spendLimitNotice = nil
    }

    /// A banner button: the page that fixes it opens, and the banner closes because the user went to deal with it
    /// (a turn stopped again shows it again).
    func takeSpendLimitNoticeAction(_ action: SpendLimitNotice.Action) {
        onSpendLimitNoticeAction?(action)
        spendLimitNotice = nil
    }

    /// "Try again" under a failed reply: asks the same question again, as a
    /// new message, in the chat that's open, with its files while they're
    /// kept (in memory or beside the chat). The composer is left as it is.
    /// A file no longer kept (the chat wasn't saved, and elfhub quit since)
    /// is never dropped quietly: nothing is sent, the composer says so, and
    /// the question waits there to be sent again — only when the composer is
    /// empty, never over what the user is typing.
    func retryQuestion(beforeFailedReplyWithIdentifier failedReplyIdentifier: UUID) {
        guard !isResponding,
              let failedReplyIndex = activeConversation.messages.firstIndex(where: { $0.id == failedReplyIdentifier }),
              let questionMessage = activeConversation.messages[..<failedReplyIndex].last(where: { $0.role == .user }) else { return }
        // A question that quoted another app's text keeps that when tried
        // again, after a relaunch too (the flag is saved with the message).
        let retriedText = questionMessage.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let retriedMessageQuotesOutsideText = questionMessage.quotesOutsideText
            || ServicesQuote.messageCarriesServicesQuote(retriedText, servicesQuotedLines: servicesQuotedLines)
        let attachmentStore = chatConversationStore.attachmentStore
        var keptAttachments: [PendingChatAttachment] = []
        var namesOfAttachmentsNoLongerKept: [String] = []
        let questionsAttachmentOwner = ChatAttachmentOwner(streamIdentifier: activeConversation.streamIdentifier, messageIdentifier: questionMessage.id)
        for attachment in questionMessage.attachments {
            guard let attachmentData = attachmentStore.data(for: attachment, ownedBy: questionsAttachmentOwner) else {
                namesOfAttachmentsNoLongerKept.append(attachment.displayName)
                continue
            }
            keptAttachments.append(PendingChatAttachment(
                attachment: ChatAttachment(
                    displayName: attachment.displayName,
                    kind: attachment.kind,
                    byteCount: attachmentData.count,
                    fileExtension: (attachment.storedFileName as NSString).pathExtension
                ),
                data: attachmentData,
                originalFileURL: nil,
                thumbnail: attachmentStore.cachedThumbnail(for: attachment, ownedBy: questionsAttachmentOwner)
            ))
        }
        guard namesOfAttachmentsNoLongerKept.isEmpty else {
            let composerIsEmpty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pendingAttachments.isEmpty
            if composerIsEmpty {
                draft = questionMessage.text
                pendingAttachments = keptAttachments
            }
            attachmentIntakeNotice = Self.noticeForAttachmentsNoLongerKept(named: namesOfAttachmentsNoLongerKept)
            return
        }
        send(
            OutgoingChatMessage(text: retriedText, quotesOutsideText: retriedMessageQuotesOutsideText),
            attachments: keptAttachments
        )
    }

    /// Whether the open chat still has a paused sub-task to resume (kept
    /// in memory for an hour; none after a relaunch).
    var openChatHasPausedScreenWork: Bool {
        companionManager.companionTurnPipeline.pausedScreenAgentRunStore.hasPausedRun(forChat: activeConversation.id)
    }

    /// The screen agent card's Resume: sends "continue", as the user would,
    /// leaving whatever they were typing, and any files waiting, in the composer.
    func resumePausedScreenWork() {
        guard !isResponding else { return }
        send(OutgoingChatMessage(text: ScreenAgentRunWording.resumeMessageText, quotesOutsideText: false), attachments: [])
    }

    /// "“budget.txt” is no longer kept on this Mac…", for "Try again".
    static func noticeForAttachmentsNoLongerKept(named attachmentNames: [String]) -> String {
        let quotedNames = attachmentNames.map { attachmentName in
            String(localized: "“\(attachmentName)”", comment: "An attached file's name, quoted, in a chat notice.")
        }.joined(separator: ", ")
        if attachmentNames.count == 1 {
            return String(
                localized: "\(quotedNames) is no longer kept on this Mac (this chat wasn't saved), so the question wasn't sent again. Attach it again to send it.",
                comment: "Chat notice on Try again: one attached file is gone; its quoted name."
            )
        }
        return String(
            localized: "\(quotedNames) are no longer kept on this Mac (this chat wasn't saved), so the question wasn't sent again. Attach them again to send them.",
            comment: "Chat notice on Try again: attached files are gone; their quoted names."
        )
    }

    /// Where a failed reply's "Model settings" button leads.
    func openModelSettings() {
        companionManager.openProviderSettings()
    }

    /// How the question's files went in the attempt now running ("Not sent:
    /// this model can't see images"), saved on their chips straight away.
    func recordAttachmentDeliveryNotes(_ attachmentDeliveryNotes: [UUID: String], for recordedExchange: RecordedExchange) {
        updateConversation(withIdentifier: recordedExchange.conversationIdentifier, savingToDisk: true) { conversation in
            conversation.setAttachmentDeliveryNotes(attachmentDeliveryNotes, userMessageIdentifier: recordedExchange.userMessageIdentifier)
        }
    }

    func failExchange(_ recordedExchange: RecordedExchange, with error: Error) {
        updateConversation(withIdentifier: recordedExchange.conversationIdentifier, savingToDisk: true) { conversation in
            conversation.setText(error.localizedDescription, ofMessageWithIdentifier: recordedExchange.assistantMessageIdentifier)
            if let assistantMessageIndex = conversation.messages.firstIndex(where: { $0.id == recordedExchange.assistantMessageIdentifier }) {
                conversation.messages[assistantMessageIndex].isError = true
            }
            conversation.closeOpenScreenAgentSubtasks(
                assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier,
                as: .interrupted,
                at: Date()
            )
            conversation.closeRunningKitActivities(
                assistantMessageIdentifier: recordedExchange.assistantMessageIdentifier,
                wasStoppedByUser: false,
                at: Date()
            )
        }
        endLiveScreenWork(for: recordedExchange)
        endTurn(of: recordedExchange)
    }

    /// A background task's report, in the stream of the Elf whose work it was (the tour's own stream for work its demos
    /// started). A report from work that read outside content, or from a Shortcut's run, marks the session with it: its
    /// words then never pass for the user's, and never cross a quiet break. A report of an Elf no longer on the roster
    /// is dropped: deleting an Elf forgets its work, and writing the report would make its stream again. Returns where
    /// the report went (nil: dropped).
    @discardableResult
    func appendTaskReport(_ reportText: String, for reportedTask: ElfTask) -> (streamIdentifier: String, messageIdentifier: UUID?)? {
        guard let reportStreamIdentifier = reportStreamIdentifier(for: reportedTask) else {
            companionLogger.info("A background report of an Elf that was deleted was dropped.")
            return nil
        }
        var reportMessageIdentifier: UUID?
        updateStream(withIdentifier: reportStreamIdentifier, savingToDisk: true) { conversation in
            conversation.appendTaskReport(reportText, elfIdentifier: reportedTask.elfIdentifier, taskIdentifier: reportedTask.id)
            reportMessageIdentifier = conversation.messages.last?.id
        }
        var reportInfluence = reportedTask.influencedBy
        if reportedTask.instructionCameFromAShortcut {
            reportInfluence.insert(.sharedText)
        }
        if !reportInfluence.isEmpty {
            markStream(withIdentifier: reportStreamIdentifier, messageIdentifiers: reportMessageIdentifier.map { [$0] } ?? [], kinds: reportInfluence)
        }
        return (reportStreamIdentifier, reportMessageIdentifier)
    }

    /// The stream a task's report belongs in: its Elf's own (the tour's for a tour demo's, but only while the tour's
    /// stream is on screen: after the tour it would land in a hidden stream nobody sees, which the next tour would open
    /// with), or nil for an Elf that is no longer on the roster.
    func reportStreamIdentifier(for reportedTask: ElfTask) -> String? {
        let originStreamIdentifier = reportedTask.originConversationIdentifier.flatMap(streamIdentifier(forConversationIdentifier:))
        if originStreamIdentifier == ElfStreamLibrary.guidedTourStreamIdentifier,
           activeConversation.streamIdentifier == ElfStreamLibrary.guidedTourStreamIdentifier {
            return originStreamIdentifier
        }
        guard selectedElfStore.isOnTheRoster(reportedTask.elfIdentifier) else { return nil }
        return reportedTask.elfIdentifier
    }

    /// The stream a Shortcut's run reports in: the Elf's own.
    func conversationIdentifierForShortcutRun(elfIdentifier: String) -> UUID {
        ElfStreamLibrary.conversationIdentifier(forElf: elfIdentifier)
    }

    /// Shows that a Shortcut's run started, in its Elf's stream, and marks the session as having read outside content,
    /// so a later turn of it can't take the Shortcut's text as the user's.
    func recordShortcutRunStarted(_ startedBubble: ElfhubShortcutActions.ShortcutRunStartedBubble) {
        let streamIdentifier = streamIdentifier(forConversationIdentifier: startedBubble.conversationIdentifier) ?? startedBubble.elfIdentifier
        var bubbleMessageIdentifier: UUID?
        updateStream(withIdentifier: streamIdentifier, savingToDisk: true) { conversation in
            conversation.appendTaskReport(
                startedBubble.reportText, elfIdentifier: startedBubble.elfIdentifier, taskIdentifier: startedBubble.taskIdentifier
            )
            bubbleMessageIdentifier = conversation.messages.last?.id
        }
        markStream(withIdentifier: streamIdentifier, messageIdentifiers: bubbleMessageIdentifier.map { [$0] } ?? [], kinds: [.sharedText])
    }

    // MARK: Writing to streams

    /// Applies a change to a stream's loaded messages (on screen or not; a stream not loaded yet is loaded) and writes
    /// it to the stream: new messages are added at once, changed ones only with `savingToDisk` (a reply streaming is
    /// written when it ends, never word by word).
    func updateConversation(
        withIdentifier conversationIdentifier: UUID,
        savingToDisk: Bool,
        change: (inout ChatConversation) -> Void
    ) {
        guard let streamIdentifier = streamIdentifier(forConversationIdentifier: conversationIdentifier) else { return }
        updateStream(withIdentifier: streamIdentifier, savingToDisk: savingToDisk, change: change)
    }

    private func updateStream(withIdentifier streamIdentifier: String, savingToDisk: Bool, change: (inout ChatConversation) -> Void) {
        let windowBefore = streamWindow(forStreamIdentifier: streamIdentifier)
        var windowAfter = windowBefore
        change(&windowAfter)
        if activeConversation.streamIdentifier == streamIdentifier {
            activeConversation = windowAfter
        } else {
            streamWindowsByStreamIdentifier[streamIdentifier] = windowAfter
        }
        writeChanges(
            toStreamWithIdentifier: streamIdentifier,
            messagesBefore: windowBefore.messages,
            messagesAfter: windowAfter.messages,
            savingToDisk: savingToDisk
        )
    }

    private func writeChanges(
        toStreamWithIdentifier streamIdentifier: String,
        messagesBefore: [StoredChatMessage],
        messagesAfter: [StoredChatMessage],
        savingToDisk: Bool
    ) {
        let messageBeforeByIdentifier = Dictionary(messagesBefore.map { ($0.id, $0) }, uniquingKeysWith: { firstMessage, _ in firstMessage })
        var appendedMessages: [StoredChatMessage] = []
        var updatedMessages: [StoredChatMessage] = []
        for messageAfter in messagesAfter {
            guard let messageBefore = messageBeforeByIdentifier[messageAfter.id] else {
                appendedMessages.append(messageAfter)
                continue
            }
            if messageBefore != messageAfter {
                unsavedMessageIdentifiers.insert(messageAfter.id)
            }
            if savingToDisk, unsavedMessageIdentifiers.contains(messageAfter.id) {
                updatedMessages.append(messageAfter)
                unsavedMessageIdentifiers.remove(messageAfter.id)
            }
        }
        guard !appendedMessages.isEmpty || !updatedMessages.isEmpty else { return }
        let writing = try? streamLibrary.schedule(onStreamOf: streamIdentifier) { store in
            var appendedRecords: [ElfStreamMessageRecord] = []
            var writeFailures: [String] = []
            for appendedMessage in appendedMessages {
                do {
                    appendedRecords.append(try await store.append(appendedMessage))
                } catch {
                    writeFailures.append(error.localizedDescription)
                }
            }
            for updatedMessage in updatedMessages {
                do {
                    try await store.update(updatedMessage)
                } catch {
                    writeFailures.append(error.localizedDescription)
                }
            }
            return (appendedRecords, try await store.currentSession(), writeFailures)
        }
        Task { [weak self] in
            do {
                guard let writeResult = try await writing?.value else { return }
                let (appendedRecords, currentSession, writeFailures) = writeResult
                for writeFailure in writeFailures {
                    companionLogger.error("A message couldn't be written to its stream: \(writeFailure, privacy: .public)")
                }
                self?.changeWindow(ofStreamWithIdentifier: streamIdentifier) { window in
                    for appendedRecord in appendedRecords {
                        window.placeByMessageIdentifier[appendedRecord.message.id] = ElfStreamMessagePlace(
                            sequence: appendedRecord.sequence,
                            sessionIdentifier: appendedRecord.sessionIdentifier,
                            turnReadOutsideContent: appendedRecord.turnReadOutsideContent
                                || window.messageIdentifiersMarkedThisLaunch.contains(appendedRecord.message.id)
                        )
                    }
                }
                self?.applyCurrentSession(currentSession, toStreamWithIdentifier: streamIdentifier)
            } catch {
                companionLogger.error("An Elf's stream couldn't be written: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Waits until everything asked of this stream so far is written (tests, and a stream about to be cleared).
    func waitForStreamWrites(inConversationWithIdentifier conversationIdentifier: UUID) async {
        guard let streamIdentifier = streamIdentifier(forConversationIdentifier: conversationIdentifier) else { return }
        await streamLibrary.waitForQueuedSteps(ofElf: streamIdentifier)
        // The windows learn what was written on the main actor, after the steps.
        await Task.yield()
    }
}

// MARK: - View

struct TextChatView: View {
    @ObservedObject var viewModel: TextChatViewModel
    @ObservedObject var chatConversationStore: ChatConversationStore
    /// Set (main window only) while the language model still needs setup:
    /// shows a banner that opens Settings › Models.
    var onOpenModelSettings: (() -> Void)?
    /// In the main window the header is the title bar band: as tall as it,
    /// draggable, without the line under it.
    var headerIsInTitleBar = false
    /// The band's magnifier and ⌘F search every Elf's stream; off in the tour, whose stream is its own.
    var showsStreamSearch = true
    @StateObject private var streamSearchModel: StreamSearchModel
    /// The message whose right-click Delete… asks to confirm.
    @State private var messagePendingDeletion: StoredChatMessage?
    /// Why the last Delete… did nothing, shown above the composer until the next one.
    @State private var messageDeletionProblem: String?
    /// Set when the user clicks a saved screenshot; shows it in a sheet.
    @State private var screenshotViewerRequest: ScreenshotViewerRequest?
    /// Set when the user clicks an attachment's chip; Quick Look in a sheet.
    @State private var attachmentPreviewRequest: ChatAttachmentPreviewRequest?
    /// A file is being dragged over the composer.
    @State private var isAttachmentDropTargeted = false
    /// Whether the end of the chat is on screen (see the bottom anchor).
    @State private var isChatBottomVisible = true
    /// Whether the composer's field has the keyboard; its box shows it with a blue border.
    @FocusState private var isComposerFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        viewModel: TextChatViewModel,
        onOpenModelSettings: (() -> Void)? = nil,
        headerIsInTitleBar: Bool = false,
        showsStreamSearch: Bool = true
    ) {
        self.viewModel = viewModel
        self.chatConversationStore = viewModel.chatConversationStore
        self.onOpenModelSettings = onOpenModelSettings
        self.headerIsInTitleBar = headerIsInTitleBar
        self.showsStreamSearch = showsStreamSearch
        _streamSearchModel = StateObject(wrappedValue: StreamSearchModel.searchingEveryElf(for: viewModel))
    }

    var body: some View {
        VStack(spacing: 0) {
            chatHeader
            if !headerIsInTitleBar {
                Divider().background(DS.Colors.borderSubtle)
            }
            if let onOpenModelSettings {
                ModelSetupBanner(onOpenModelSettings: onOpenModelSettings)
            }
            if let streamNotice = viewModel.streamNotice {
                StreamNoticeBanner(message: streamNotice)
            }
            if let visibleLanguageModelSwitchNotice = viewModel.visibleLanguageModelSwitchNotice {
                LanguageModelSwitchNoticeBanner(
                    switchNotice: visibleLanguageModelSwitchNotice,
                    onAction: viewModel.takeLanguageModelSwitchNoticeAction,
                    onDismiss: viewModel.dismissLanguageModelSwitchNotice
                )
            }
            if let spendLimitNotice = viewModel.spendLimitNotice {
                SpendLimitNoticeBanner(
                    notice: spendLimitNotice,
                    onAction: viewModel.takeSpendLimitNoticeAction,
                    onDismiss: viewModel.dismissSpendLimitNotice
                )
            }
            // No rule above the composer: it's its own rounded box.
            messageList
                .overlay(alignment: .top) {
                    if streamSearchModel.isOpen, !streamSearchModel.words.isEmpty {
                        StreamSearchResultsList(searchModel: streamSearchModel, elfName: viewModel.elfName(forIdentifier:))
                            .frame(maxWidth: Self.readingColumnWidth)
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                    }
                }
                .sheet(item: $attachmentPreviewRequest) { attachmentPreviewRequest in
                    ChatAttachmentPreviewSheet(previewRequest: attachmentPreviewRequest)
                }
                .confirmationDialog(
                    Text("Delete this message?", comment: "Asks before a message is deleted from an Elf's stream."),
                    isPresented: Binding(
                        get: { messagePendingDeletion != nil },
                        set: { isPresented in if !isPresented { messagePendingDeletion = nil } }
                    ),
                    presenting: messagePendingDeletion
                ) { pendingMessage in
                    Button(role: .destructive) {
                        Task {
                            let wasDeleted = await viewModel.deleteMessage(identifier: pendingMessage.id)
                            messageDeletionProblem = wasDeleted ? nil : String(
                                localized: "That message couldn't be deleted. Try again once the reply ends.",
                                comment: "Shown above the composer when deleting a message did nothing."
                            )
                        }
                    } label: {
                        Text("Delete", comment: "Confirms deleting one message of an Elf's stream.")
                    }
                } message: { _ in
                    Text(
                        "It's removed from this Elf's history, with its files and lesson. This can't be undone.",
                        comment: "Explains what deleting one message of an Elf's stream removes."
                    )
                }
            // Cards waiting for the user's yes sit just above the box they can type the answer into.
            ForEach(viewModel.visibleEffectApprovalCards) { approvalCard in
                ElfEffectApprovalCardView(card: approvalCard) { approvalAnswer in
                    viewModel.answerEffectApprovalCard(approvalCard, with: approvalAnswer)
                }
                .frame(maxWidth: Self.readingColumnWidth)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
            if let messageDeletionProblem {
                Text(messageDeletionProblem)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.destructiveText)
                    .frame(maxWidth: Self.readingColumnWidth, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            if let effectApprovalAnswerProblem = viewModel.effectApprovalAnswerProblem {
                Text(effectApprovalAnswerProblem)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.destructiveText)
                    .frame(maxWidth: Self.readingColumnWidth, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            composer
        }
        .background(DS.Colors.background)
        .sheet(item: $screenshotViewerRequest) { screenshotViewerRequest in
            ScreenshotViewerSheet(screenshotViewerRequest: screenshotViewerRequest)
        }
    }

    // MARK: Header

    /// The Elf's name and the magnifier; while searching, the field in their place.
    private var chatHeader: some View {
        HStack(spacing: 8) {
            if showsStreamSearch, streamSearchModel.isOpen {
                StreamSearchField(searchModel: streamSearchModel)
            } else {
                Text(viewModel.chatTitle)
                    .font(DS.Typography.interface(size: 13, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(viewModel.chatTitle)

                Spacer()

                if showsStreamSearch {
                    Button {
                        streamSearchModel.open()
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .keyboardShortcut("f", modifiers: .command)
                    .dsIconButtonStyle(
                        size: 26,
                        tooltip: String(localized: "Search every Elf (⌘F)", comment: "Tooltip of the magnifier in the chat's top band."),
                        tooltipAlignment: .trailing
                    )
                }
            }
        }
        .padding(.horizontal, headerIsInTitleBar ? 20 : 16)
        .padding(.vertical, headerIsInTitleBar ? 0 : 10)
        .frame(height: headerIsInTitleBar ? MainWindowChrome.titleBarHeight : nil)
        .background {
            if headerIsInTitleBar {
                WindowDragArea()
            }
        }
    }

    // MARK: Messages

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if viewModel.messages.isEmpty {
                        // An empty chat: a serif question, then how to talk.
                        VStack(spacing: 12) {
                            Text(viewModel.emptyConversationHeading)
                                .dsDisplayHeading(size: DS.Typography.DisplaySize.emptyState)
                                .foregroundColor(DS.Colors.textPrimary)
                                .multilineTextAlignment(.center)
                            Text(viewModel.emptyConversationHint)
                                .font(DS.Typography.interface(size: 13))
                                .foregroundColor(DS.Colors.textTertiary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: 420)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 72)
                    }
                    // Seen when the user scrolls up to the first loaded message: the page before it is read.
                    if viewModel.activeConversation.hasEarlierMessages {
                        Color.clear
                            .frame(height: 1)
                            .onAppear { Task { await viewModel.loadOlderPage() } }
                    }
                    ForEach(Array(viewModel.messages.enumerated()), id: \.element.id) { messageIndex, message in
                        if let streamDivider = streamDivider(beforeMessageAt: messageIndex) {
                            StreamDividerView(divider: streamDivider)
                        }
                        messageBubble(message)
                            .padding(viewModel.revealedMessageIdentifier == message.id ? 6 : 0)
                            .background(
                                RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                                    .fill(viewModel.revealedMessageIdentifier == message.id ? DS.Colors.accentSubtle : Color.clear)
                            )
                            .contextMenu {
                                Button {
                                    messageDeletionProblem = nil
                                    messagePendingDeletion = message
                                } label: {
                                    Text("Delete…", comment: "Right-click menu item on a message in an Elf's stream; asks first.")
                                }
                                .disabled(!viewModel.canDeleteMessage(identifier: message.id))
                            }
                            .id(message.id)
                    }
                    // Seen only when the user is at the bottom of the chat:
                    // then a streaming reply is followed as it grows.
                    Color.clear
                        .frame(height: 1)
                        .id(Self.chatBottomAnchorIdentifier)
                        .onAppear { isChatBottomVisible = true }
                        .onDisappear { isChatBottomVisible = false }
                }
                // One reading column, centered, however wide the window.
                .frame(maxWidth: Self.readingColumnWidth)
                .frame(maxWidth: .infinity)
                .padding(16)
            }
            // A new message at the end (never an earlier page put before the first).
            .onChange(of: viewModel.messages.last?.id) { _ in
                if let lastID = viewModel.messages.last?.id {
                    withAnimation(DS.Motion.animation(DS.Motion.base, reduceMotion: reduceMotion)) { proxy.scrollTo(lastID, anchor: .bottom) }
                }
            }
            .onChange(of: viewModel.activeConversation.id) { _ in
                if let lastID = viewModel.messages.last?.id {
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
            }
            .onChange(of: viewModel.revealedMessageIdentifier) { revealedMessageIdentifier in
                if let revealedMessageIdentifier {
                    proxy.scrollTo(revealedMessageIdentifier, anchor: .center)
                }
            }
            // A long reply grows below the fold; keep it in view while the
            // user hasn't scrolled up to read something else.
            .onChange(of: viewModel.messages.last?.text.count ?? 0) { _ in
                // Spoken turns stream into the chat too, so any growth counts.
                guard isChatBottomVisible else { return }
                proxy.scrollTo(Self.chatBottomAnchorIdentifier, anchor: .bottom)
            }
        }
    }

    private static let chatBottomAnchorIdentifier = "chat-bottom"

    /// The day or session divider before the message at this place in the window, if one starts there.
    private func streamDivider(beforeMessageAt messageIndex: Int) -> StreamDivider? {
        let message = viewModel.messages[messageIndex]
        let placeByMessageIdentifier = viewModel.activeConversation.placeByMessageIdentifier
        let previousMessage = messageIndex > 0 ? viewModel.messages[messageIndex - 1] : nil
        return StreamDivider.divider(
            beforeMessageAt: message.createdAt,
            inSession: placeByMessageIdentifier[message.id]?.sessionIdentifier,
            previousMessageAt: previousMessage?.createdAt,
            previousSession: previousMessage.flatMap { placeByMessageIdentifier[$0.id]?.sessionIdentifier }
        )
    }

    private func messageBubble(_ message: StoredChatMessage) -> some View {
        let isFromUser = message.role == .user
        // The question's screenshot lives on the question, and its "after"
        // shows only what the user drew. A reply's row draws elfhub's marks
        // over that image (with the user's drawing) — or over the reply's
        // own image, when it pointed at the screen as the screen agent left it.
        let screenshotFileURLForThisRow: URL?
        let userInkForThisRow: SavedUserInk?
        let screenGuidanceForThisRow: SavedScreenGuidance?
        if isFromUser {
            let questionWithScreenshot = viewModel.activeConversation
                .screenshotExchange(containingMessageWithIdentifier: message.id)?.questionMessage
            screenshotFileURLForThisRow = questionWithScreenshot.flatMap { questionMessage in
                chatConversationStore.screenshotFileURL(for: questionMessage, inStream: viewModel.activeConversation.streamIdentifier)
            }
            userInkForThisRow = questionWithScreenshot?.userInk
            screenGuidanceForThisRow = nil
        } else {
            let markedScreenshot = viewModel.activeConversation.markedScreenshot(forReplyWithIdentifier: message.id)
            screenshotFileURLForThisRow = markedScreenshot.flatMap { markedScreenshot in
                chatConversationStore.screenshotFileURL(for: markedScreenshot.imageMessage, inStream: viewModel.activeConversation.streamIdentifier)
            }
            userInkForThisRow = markedScreenshot?.userInk
            screenGuidanceForThisRow = markedScreenshot?.screenGuidance
        }
        return HStack(alignment: .top, spacing: 10) {
            // An Elf is a rounded square, a person a circle (brand chapter 07).
            if isFromUser {
                Spacer(minLength: 40)
            } else {
                viewModel.speakerAvatar(for: message, size: 28)
            }

            VStack(alignment: isFromUser ? .trailing : .leading, spacing: 6) {
                if !isFromUser, message.kind == .taskReport || viewModel.speakerLabel(for: message) != nil {
                    HStack(spacing: 4) {
                        if message.kind == .taskReport {
                            // A background task's report, not a reply.
                            Image(systemName: "checklist")
                                .font(DS.Typography.interface(size: 10, weight: .medium))
                        }
                        Text([viewModel.speakerLabel(for: message), message.kind == .taskReport ? String(
                            localized: "Task",
                            comment: "Label above a background task's report in a chat."
                        ) : nil]
                            .compactMap { $0 }
                            .joined(separator: " · "))
                    }
                    .font(DS.Typography.interface(size: 11, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                }
                // A message that was only files shows just their chips.
                if !(isFromUser && message.text.isEmpty && !message.attachments.isEmpty) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        // Push-to-talk questions are marked so a mixed conversation
                        // reads clearly.
                        if isFromUser && message.inputSource == .spoken {
                            Image(systemName: "mic.fill")
                                .font(DS.Typography.interface(size: 10, weight: .semibold))
                                .foregroundColor(DS.Colors.textTertiary)
                                .help("Asked with push-to-talk")
                        }
                        if !isFromUser && message.isError {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(DS.Typography.interface(size: 12, weight: .semibold))
                                .foregroundColor(DS.Colors.destructiveText)
                                .accessibilityLabel("Error")
                        }
                        if Self.rendersAsMarkdown(message) {
                            // Markdown as before, with any reply cards in place;
                            // the saved text stays the raw markdown.
                            ReplyMarkdownWithCardsView(
                                replySegments: viewModel.replyCardSegments(for: message),
                                fileLocator: viewModel.replyCardFileLocator(for: message)
                            )
                        } else {
                            Text(Self.bubbleText(for: message))
                                .font(DS.Typography.body)
                                .foregroundColor(Self.bubbleTextColor(for: message))
                                .lineSpacing(3)
                                .textSelection(.enabled)
                        }
                    }
                    // Your messages sit in a quiet grey bubble; the Elf's reply
                    // is plain text on the page.
                    .padding(.horizontal, isFromUser ? 14 : 2)
                    .padding(.vertical, isFromUser ? 10 : 4)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                            .fill(isFromUser ? DS.Colors.surface2 : Color.clear)
                    )
                }

                if isFromUser, !message.attachments.isEmpty {
                    ChatMessageAttachmentList(
                        attachments: message.attachments,
                        attachmentOwner: ChatAttachmentOwner(
                            streamIdentifier: viewModel.activeConversation.streamIdentifier,
                            messageIdentifier: message.id
                        ),
                        attachmentStore: chatConversationStore.attachmentStore,
                        onOpenPreview: { attachmentPreviewRequest = $0 }
                    )
                }

                if !isFromUser && message.isError {
                    // A failed reply isn't a dead end: ask again, or fix the
                    // model (most failures are a key, a model name or a limit).
                    HStack(spacing: 8) {
                        Button("Try again") {
                            viewModel.retryQuestion(beforeFailedReplyWithIdentifier: message.id)
                        }
                        .buttonStyle(DSButtonStyle(kind: .secondary, size: .small))
                        .disabled(viewModel.isResponding)
                        .pointerCursor(isEnabled: !viewModel.isResponding)
                        Button("Model settings") {
                            viewModel.openModelSettings()
                        }
                        .buttonStyle(DSButtonStyle(kind: .ghost, size: .small))
                        .pointerCursor()
                    }
                }

                if !isFromUser, let savedNotepad = message.notepad {
                    SavedNotepadCard(notepad: savedNotepad)
                }

                if !isFromUser {
                    // The page of each task this reply handed off, filling in as it works.
                    ForEach(message.startedTaskIdentifiers, id: \.self) { startedTaskIdentifier in
                        ChatTaskResultPageCard(taskIdentifier: startedTaskIdentifier, elfTaskScheduler: viewModel.elfTaskScheduler)
                    }
                }

                // A scheduled run's report shows its schedule's page, which every run edits in place.
                if !isFromUser, message.kind == .taskReport, let reportedTaskIdentifier = message.taskIdentifier,
                   viewModel.elfTaskScheduler.task(withIdentifier: reportedTaskIdentifier)?.scheduleIdentifier != nil {
                    ChatTaskResultPageCard(taskIdentifier: reportedTaskIdentifier, elfTaskScheduler: viewModel.elfTaskScheduler)
                }

                if !isFromUser {
                    ForEach(message.fileChanges, id: \.changeEntryIdentifier) { savedFileChange in
                        ChatFileChangeRow(viewModel: viewModel, savedFileChange: savedFileChange)
                    }
                }

                if !isFromUser {
                    ForEach(message.kitActivities) { kitActivity in
                        KitActivityCard(activity: kitActivity)
                    }
                }

                if !isFromUser, let screenAgentRun = message.screenAgentRun {
                    // The card lists every step itself; only where the
                    // reply stopped is still said below it.
                    ScreenAgentRunCard(
                        run: screenAgentRun,
                        isLive: viewModel.replyIdentifierWithLiveScreenWork == message.id,
                        progressNote: viewModel.replyIdentifierWithLiveScreenWork == message.id ? viewModel.liveScreenAgentProgressNote : nil,
                        onResume: !viewModel.isResponding && ScreenAgentRunWording.showsResumeButton(
                            for: screenAgentRun,
                            isLatestReply: viewModel.messages.last?.id == message.id,
                            pausedRunIsStillKept: viewModel.openChatHasPausedScreenWork
                        ) ? { viewModel.resumePausedScreenWork() } : nil
                    )
                    if message.wasStoppedByUser {
                        ReplyScreenStepsAndStopView(screenSteps: [], wasStoppedByUser: true)
                    }
                } else if !isFromUser, !message.screenSteps.isEmpty || message.wasStoppedByUser {
                    // Replies saved before the screen agent's record.
                    ReplyScreenStepsAndStopView(
                        screenSteps: message.screenSteps,
                        wasStoppedByUser: message.wasStoppedByUser
                    )
                }

                if let screenshotFileURLForThisRow {
                    CollapsibleScreenshotRow(
                        title: isFromUser
                            ? String(localized: "Screenshot", comment: "Chat: collapsed row of a screenshot the user sent.")
                            : String(
                                localized: "Screenshot with marks",
                                comment: "Chat: collapsed row of a screenshot with the Elf's marks."
                            ),
                        screenshotFileURL: screenshotFileURLForThisRow,
                        userInk: userInkForThisRow,
                        screenGuidance: screenGuidanceForThisRow,
                        onOpenViewer: { showsMarks in
                            screenshotViewerRequest = ScreenshotViewerRequest(
                                screenshotFileURL: screenshotFileURLForThisRow,
                                userInk: userInkForThisRow,
                                screenGuidance: screenGuidanceForThisRow,
                                initiallyShowsMarks: showsMarks
                            )
                        }
                    )
                }

                if !isFromUser {
                    lessonSection(for: message)
                }
            }

            if isFromUser {
                PersonAvatar(size: 28)
            } else {
                Spacer(minLength: 40)
            }
        }
    }

    /// Under a reply: its kept lesson's Pin and Replay (and the replay card
    /// when open), "Keep as lesson" while lessons aren't kept automatically,
    /// and the lesson it replayed or built on (Show S5).
    @ViewBuilder
    private func lessonSection(for message: StoredChatMessage) -> some View {
        if let keptLesson = message.keptLesson {
            let isReplayShown = viewModel.isLessonReplayShown(forReplyWithIdentifier: message.id, card: .ownLesson)
            KeptLessonRow(
                isPinned: keptLesson.isPinned,
                isReplayShown: isReplayShown,
                onSetPinned: { isPinned in viewModel.setLessonPinned(isPinned, forReplyWithIdentifier: message.id) },
                onShowReplay: { viewModel.showLessonReplay(forReplyWithIdentifier: message.id, card: .ownLesson) },
                onHideReplay: { viewModel.hideLessonReplay(forReplyWithIdentifier: message.id, card: .ownLesson) }
            )
            if isReplayShown {
                SavedLessonReplayCard(
                    keptLesson: keptLesson,
                    lessonFileReader: viewModel.lessonFileReader(for: keptLesson, replyIdentifier: message.id),
                    shouldStartPlaying: viewModel.isLessonReplayWaitingToStart(forReplyWithIdentifier: message.id, card: .ownLesson),
                    onStartedPlayingOnRequest: {
                        _ = viewModel.takeLessonReplayStartRequest(forReplyWithIdentifier: message.id, card: .ownLesson)
                    },
                    onRemove: { viewModel.removeLesson(forReplyWithIdentifier: message.id) }
                )
                .id(keptLesson.id)
            }
        } else {
            let lessonOffer = viewModel.lessonOffer(forReplyWithIdentifier: message.id)
            let lessonNotice = viewModel.lessonNotice(forReplyWithIdentifier: message.id)
            // Kept automatically, the reply offers no press while it speaks or
            // is being kept; the press stays for one held from before the switch.
            let offersThePress = !chatConversationStore.isKeepingDrawnAnswersAsLessonsEnabled
                ? lessonOffer != .none
                : lessonOffer == .available
            if offersThePress || lessonNotice != nil {
                KeepLessonRow(
                    lessonOffer: offersThePress ? lessonOffer : .none,
                    lessonNotice: lessonNotice,
                    onKeep: {
                        Task { await viewModel.keepLesson(forReplyWithIdentifier: message.id) }
                    }
                )
            }
        }
        if let lessonLink = viewModel.lessonLink(forReplyWithIdentifier: message.id) {
            let isReplayShown = viewModel.isLessonReplayShown(forReplyWithIdentifier: message.id, card: .linkedLesson)
            // Also for a lesson the reply replayed: its card opens by itself,
            // and this closes it or opens it again (after a relaunch too).
            PlayTheOriginalLessonRow(
                isReplayShown: isReplayShown,
                onShowReplay: { viewModel.showLessonReplay(forReplyWithIdentifier: message.id, card: .linkedLesson) },
                onHideReplay: { viewModel.hideLessonReplay(forReplyWithIdentifier: message.id, card: .linkedLesson) }
            )
            if isReplayShown {
                SavedLessonReplayCard(
                    keptLesson: lessonLink.lesson,
                    lessonFileReader: viewModel.lessonFileReader(
                        for: lessonLink.lesson,
                        replyIdentifier: lessonLink.lessonReplyIdentifier,
                        inConversationWithIdentifier: lessonLink.conversationIdentifier
                    ),
                    shouldStartPlaying: viewModel.isLessonReplayWaitingToStart(forReplyWithIdentifier: message.id, card: .linkedLesson),
                    onStartedPlayingOnRequest: {
                        _ = viewModel.takeLessonReplayStartRequest(forReplyWithIdentifier: message.id, card: .linkedLesson)
                    },
                    onRemove: nil
                )
                .id(ReplyLessonCardKey(replyIdentifier: message.id, card: .linkedLesson))
            }
        }
    }

    /// What a bubble says: the text, "…" while a reply hasn't started, or
    /// that it was stopped before it said anything.
    static func bubbleText(for message: StoredChatMessage) -> String {
        // Older builds saved errors starting with a warning emoji.
        if message.isError, message.text.hasPrefix("⚠️ ") {
            return String(message.text.dropFirst("⚠️ ".count))
        }
        guard message.text.isEmpty else { return message.text }
        if message.wasStoppedByUser {
            return message.screenSteps.isEmpty
                ? String(localized: "Stopped before replying.", comment: "Chat bubble of a reply the user stopped before it began.")
                : String(localized: "Stopped before saying anything.", comment: "Chat bubble of a reply stopped after screen steps only.")
        }
        return "…"
    }

    /// An Elf's reply is drawn as markdown (headings, lists, code, bold…).
    /// Your own messages stay exactly as you typed them, and error replies
    /// and placeholders ("…", "Stopped…") stay plain so they keep their color.
    static func rendersAsMarkdown(_ message: StoredChatMessage) -> Bool {
        message.role == .assistant && !message.isError && !message.text.isEmpty
    }

    static func bubbleTextColor(for message: StoredChatMessage) -> Color {
        if message.role == .assistant && message.isError { return DS.Colors.destructiveText }
        if message.text.isEmpty && message.wasStoppedByUser { return DS.Colors.textTertiary }
        return DS.Colors.textPrimary
    }

    /// The chat's reading column: messages and the composer share it.
    static let readingColumnWidth: CGFloat = 760

    /// One rounded box: the message on top, the Elf picker and send below.
    private var composer: some View {
        let canSend = viewModel.canSendComposedMessage
        // A typed answer to an action that's waiting still goes through Send.
        let showsStopButton = viewModel.isResponding && !canSend
        return VStack(alignment: .leading, spacing: 10) {
            if !viewModel.pendingAttachments.isEmpty {
                ChatComposerAttachmentStrip(
                    pendingAttachments: viewModel.pendingAttachments,
                    onRemove: viewModel.removePendingAttachment(withIdentifier:),
                    onOpenPreview: { attachmentPreviewRequest = $0 }
                )
            }
            TextField("Message", text: $viewModel.draft, prompt: DS.noFieldPrompt, axis: .vertical)
                .dsFieldExample(viewModel.composerPlaceholder, isShown: viewModel.draft.isEmpty, isMultiline: true)
                .textFieldStyle(.plain)
                .font(DS.Typography.interface(size: 14))
                .foregroundColor(DS.Colors.textPrimary)
                .lineLimit(1...8)
                .focused($isComposerFocused)
                .onChange(of: isComposerFocused) { _, isFocused in
                    viewModel.composerFocusChanged(isFocused: isFocused)
                }
                // Back in elfhub's window with the composer still focused: the
                // same as focusing it again.
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                    viewModel.composerFocusChanged(isFocused: isComposerFocused)
                }
                // Return sends only what the Send button would: while a reply
                // runs, a quoted message waits like any other.
                .onSubmit {
                    guard viewModel.canSendDraft else { return }
                    viewModel.sendDraft()
                }
                // A Services quote just arrived: the user types their question
                // under it. A chat view built after the request takes it on appear.
                .onReceive(viewModel.$composerFocusRequestCount.dropFirst()) { _ in
                    if viewModel.takePendingComposerFocus() {
                        isComposerFocused = true
                    }
                }
                .onAppear {
                    if viewModel.takePendingComposerFocus() {
                        // After the field is in the window, or focus doesn't stick.
                        DispatchQueue.main.async { isComposerFocused = true }
                    }
                }

            if let attachmentIntakeNotice = viewModel.attachmentIntakeNotice {
                Text(attachmentIntakeNotice)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                ChatComposerAttachButton(
                    isEnabled: viewModel.pendingAttachments.count < ChatAttachmentLimits.maximumAttachmentsPerMessage,
                    onPickFiles: viewModel.addAttachments(fromFileURLs:)
                )
                Spacer()
                if showsStopButton {
                    // While a reply streams, the send button stops it (the
                    // same as Esc): what arrived is kept as interrupted.
                    Button(action: { viewModel.stopCurrentReply() }) {
                        Image(systemName: "stop.fill")
                            .font(DS.Typography.interface(size: 11, weight: .semibold))
                            .foregroundColor(DS.Colors.textOnAccent)
                            .frame(width: 30, height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                                    .fill(DS.Colors.accent)
                            )
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .help("Stop the reply (Esc)")
                    .accessibilityLabel("Stop")
                } else {
                    Button(action: { viewModel.sendDraft() }) {
                        Image(systemName: "arrow.up")
                            .font(DS.Typography.interface(size: 13, weight: .semibold))
                            .foregroundColor(canSend ? DS.Colors.textOnAccent : DS.Colors.textTertiary)
                            .frame(width: 30, height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                                    .fill(canSend ? DS.Colors.accent : DS.Colors.accent.opacity(DS.Colors.disabledOpacity))
                            )
                    }
                    .buttonStyle(.plain)
                    .pointerCursor(isEnabled: canSend)
                    .disabled(!canSend)
                    .help("Send")
                    .accessibilityLabel("Send")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.dialog, style: .continuous)
                .fill(DS.Colors.surface1)
        )
        .overlay(
            // A file dragged over the box shows the same blue edge as focus.
            RoundedRectangle(cornerRadius: DS.CornerRadius.dialog, style: .continuous)
                .strokeBorder(DSFieldChrome.borderColor(isFocused: isComposerFocused || isAttachmentDropTargeted, hasError: false), lineWidth: 1)
                .animation(DS.Motion.animation(DS.Motion.fast, reduceMotion: reduceMotion), value: isComposerFocused || isAttachmentDropTargeted)
        )
        .onDrop(of: ChatAttachmentDropReader.acceptedTypes, isTargeted: $isAttachmentDropTargeted) { droppedItemProviders in
            ChatAttachmentDropReader.readDroppedItems(
                droppedItemProviders,
                onDroppedItems: viewModel.addDroppedItems
            )
        }
        .modifier(ChatComposerPasteWatcher(
            isComposerFocused: isComposerFocused,
            onPasteFiles: viewModel.addAttachments(fromFileURLs:),
            onPasteImage: viewModel.addPastedImage
        ))
        .frame(maxWidth: Self.readingColumnWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .padding(.top, 4)
    }
}

// MARK: - Sidebar Chat List




// MARK: - Banner Edge

private extension View {
    /// The 1 pt line along a banner's bottom edge, which separates it from the
    /// chat below without a shadow.
    func bannerBottomEdgeLine(_ lineColor: Color) -> some View {
        overlay(alignment: .bottom) {
            Rectangle()
                .fill(lineColor)
                .frame(height: 1)
        }
    }
}

// MARK: - Model Setup Banner

/// Shown above the chat while no language model is ready, since the main
/// window opens straight on chat and there's nothing else to say what's missing.
private struct ModelSetupBanner: View {
    let onOpenModelSettings: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onOpenModelSettings) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(DS.Typography.interface(size: 11, weight: .semibold))
                Text("Your language model needs setup")
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                Spacer()
                Text("Settings › Models")
                    .font(DS.Typography.interface(size: 11, weight: .medium))
                Image(systemName: "arrow.right")
                    .font(DS.Typography.interface(size: 10, weight: .semibold))
            }
            .foregroundColor(DS.Colors.warning)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(
                // The pressed wash sits under the words so hovering darkens the
                // banner without tinting its text.
                ZStack {
                    DS.Colors.warningSoft
                    Rectangle().fill(isHovered ? DS.Colors.pressedWash : Color.clear)
                }
            )
            .bannerBottomEdgeLine(DS.Colors.warningBorder)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open Settings › Models")
        .onHover { isHovered = $0 }
        .pointerCursor()
    }
}

// MARK: - Language Model Switch Notice

/// Says why a turn moved to a fallback model (or is back on the user's own), so typed chats see what the status pill
/// said. Stays until closed or its button is pressed. When the user can fix the cause (Manage usage after the ChatGPT
/// plan's usage limit, as OpenAI's guidelines ask; Sign in; Fix key; Raise limit; Open Models), the click-through pill
/// can't hold that button, so this banner carries it, as a plain secondary button: a spend-limit banner's Raise limit
/// may be the view's one emphasized action.
private struct LanguageModelSwitchNoticeBanner: View {
    let switchNotice: LanguageModelSwitchNotice
    let onAction: () -> Void
    let onDismiss: () -> Void

    @State private var isCloseButtonHovered = false
    @State private var isActionButtonHovered = false

    private static func buttonHelpText(for action: LanguageModelSwitchNoticeAction) -> String {
        switch action {
        case .manageChatGPTUsage:
            return String(localized: "Open ChatGPT's usage settings in your browser", comment: "Model switch banner: button tooltip.")
        case .fixKey:
            return String(localized: "Open Settings › Providers and keys", comment: "Model switch banner: button tooltip.")
        case .signInToChatGPT:
            return String(localized: "Sign in to ChatGPT in Settings › Models", comment: "Model switch banner: button tooltip.")
        case .spendLimit(.raiseLimit):
            return String(localized: "Change this limit in Settings › Usage and limits", comment: "Spend limit button tooltip.")
        case .spendLimit(.openUsageAndLimits):
            return String(localized: "Open Settings › Usage and limits", comment: "Spend limit button tooltip.")
        case .spendLimit(.switchModel), .spendLimit(.switchElfModel):
            return String(localized: "Choose another model", comment: "Model switch banner: button tooltip.")
        case .openModelSettings:
            return String(localized: "Allow a cloud fallback in Settings › Models", comment: "Model switch banner: button tooltip.")
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "arrow.triangle.swap")
                .font(DS.Typography.interface(size: 11, weight: .semibold))
                .padding(.top, 1)
            Text(switchNotice.message)
                .font(DS.Typography.interface(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let action = switchNotice.action, let actionTitle = switchNotice.actionTitle {
                Button(action: onAction) {
                    Text(actionTitle)
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                        .foregroundColor(isActionButtonHovered ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(DS.Colors.textSecondary.opacity(isActionButtonHovered ? 0.1 : 0))
                        )
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .help(Self.buttonHelpText(for: action))
                .onHover { isActionButtonHovered = $0 }
                .pointerCursor()
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(DS.Typography.interface(size: 10, weight: .semibold))
                    .padding(4)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.small)
                            .fill(DS.Colors.textSecondary.opacity(isCloseButtonHovered ? 0.15 : 0))
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
            .onHover { isCloseButtonHovered = $0 }
            .pointerCursor()
        }
        .foregroundColor(DS.Colors.textSecondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(DS.Colors.surface2)
        .bannerBottomEdgeLine(DS.Colors.borderSubtle)
    }
}

// MARK: - Spend Limit Notice

/// A spend limit's notice, or the limit that stopped a turn: which limit, where spend stands, and the way out. The
/// first action ("Raise limit", or "Open Usage and limits" when this month couldn't be read) is the banner's one
/// emphasized button; at a limit a plain "Switch model" follows (a side Elf's own model when it answered on one). The
/// gauge is in the warning colour, and the words carry the meaning. Stays until closed, a button is pressed, or it no
/// longer holds.
private struct SpendLimitNoticeBanner: View {
    let notice: SpendLimitNotice
    let onAction: (SpendLimitNotice.Action) -> Void
    let onDismiss: () -> Void

    @State private var isPrimaryActionButtonHovered = false
    @State private var isSwitchModelButtonHovered = false
    @State private var isCloseButtonHovered = false

    private var primaryAction: SpendLimitNotice.Action? {
        notice.actions.first
    }

    /// "Switch model" at a limit: the main model's, or a side Elf's own.
    private var secondaryAction: SpendLimitNotice.Action? {
        notice.actions.dropFirst().first
    }

    private static func buttonTitle(for action: SpendLimitNotice.Action) -> String {
        switch action {
        case .raiseLimit: return String(localized: "Raise limit", comment: "Spend limit banner button.")
        case .switchModel, .switchElfModel: return String(localized: "Switch model", comment: "Spend limit banner button.")
        case .openUsageAndLimits: return String(localized: "Open Usage and limits", comment: "Spend limit banner button.")
        }
    }

    private static func buttonHelpText(for action: SpendLimitNotice.Action) -> String {
        switch action {
        case .raiseLimit:
            return String(
                localized: "Change this limit in Settings › Usage and limits",
                comment: "Spend limit button tooltip."
            )
        case .switchModel: return String(localized: "Choose another model in Settings › Models", comment: "Spend limit button tooltip.")
        case .switchElfModel:
            return String(
                localized: "Choose another model in this Elf's settings",
                comment: "Spend limit button tooltip."
            )
        case .openUsageAndLimits: return String(localized: "Open Settings › Usage and limits", comment: "Spend limit button tooltip.")
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: DS.Spacing.sm) {
            Image(systemName: "gauge.with.needle")
                .font(DS.Typography.interface(size: 11, weight: .semibold))
                .foregroundColor(DS.Colors.warning)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(notice.chatMessage)
                .font(DS.Typography.interface(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: DS.Spacing.sm)
            if let primaryAction {
                Button {
                    onAction(primaryAction)
                } label: {
                    Text(Self.buttonTitle(for: primaryAction))
                        .font(DS.Typography.interface(size: 11, weight: .semibold))
                        .foregroundColor(DS.Colors.textPrimary)
                        .padding(.horizontal, DS.Spacing.sm)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(DS.Colors.textSecondary.opacity(isPrimaryActionButtonHovered ? 0.25 : 0.15))
                        )
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .help(Self.buttonHelpText(for: primaryAction))
                .onHover { isPrimaryActionButtonHovered = $0 }
                .pointerCursor()
            }
            if let secondaryAction {
                Button {
                    onAction(secondaryAction)
                } label: {
                    Text(Self.buttonTitle(for: secondaryAction))
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                        .foregroundColor(isSwitchModelButtonHovered ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(DS.Colors.textSecondary.opacity(isSwitchModelButtonHovered ? 0.1 : 0))
                        )
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .help(Self.buttonHelpText(for: secondaryAction))
                .onHover { isSwitchModelButtonHovered = $0 }
                .pointerCursor()
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(DS.Typography.interface(size: 10, weight: .semibold))
                    .padding(DS.Spacing.xs)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                            .fill(DS.Colors.textSecondary.opacity(isCloseButtonHovered ? 0.15 : 0))
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
            .onHover { isCloseButtonHovered = $0 }
            .pointerCursor()
        }
        .foregroundColor(DS.Colors.textSecondary)
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, 9)
        .background(DS.Colors.surface2)
        .bannerBottomEdgeLine(DS.Colors.borderSubtle)
    }
}

/// "New chat — the last one had been quiet for 2 hours", with a way back.
/// One line above a stream that isn't kept as usual: its file was damaged and set aside, or a newer elfhub made it and
/// it lives in memory until quit.
private struct StreamNoticeBanner: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.bubble")
                .font(DS.Typography.interface(size: 11, weight: .semibold))
                .padding(.top, 1)
            Text(message)
                .font(DS.Typography.interface(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
        }
        .foregroundColor(DS.Colors.textSecondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(DS.Colors.surface2)
        .bannerBottomEdgeLine(DS.Colors.borderSubtle)
    }
}

// MARK: - Conversation Row


// MARK: - Screen steps and where a reply stopped

/// Under a reply: the steps it took on the screen, in order, and — when the
/// user stopped it with Esc (or by speaking again) — a marker at the point
/// it stopped: after its last step, or partway through its text. Folded to
/// a one-line summary once there are more than a few steps.
struct ReplyScreenStepsAndStopView: View {
    let screenSteps: [String]
    let wasStoppedByUser: Bool

    /// Up to this many steps show without folding.
    private static let stepsShownUnfolded = 4

    @State private var isExpanded = false

    private var showsEveryStep: Bool { isExpanded || screenSteps.count <= Self.stepsShownUnfolded }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !screenSteps.isEmpty {
                if screenSteps.count > Self.stepsShownUnfolded {
                    Button(action: { isExpanded.toggle() }) {
                        HStack(spacing: 4) {
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(DS.Typography.interface(size: 10, weight: .semibold))
                            Text("\(screenSteps.count) steps on screen")
                        }
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .help(isExpanded
                          ? String(localized: "Hide the steps", comment: "Chat: tooltip that folds a reply's screen steps.")
                          : String(localized: "Show every step", comment: "Chat: tooltip that unfolds a reply's screen steps."))
                }
                if showsEveryStep {
                    ForEach(Array(screenSteps.enumerated()), id: \.offset) { stepIndex, stepDescription in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(stepIndex + 1).")
                                .font(DS.Typography.interface(size: 11, weight: .medium))
                                .foregroundColor(DS.Colors.textTertiary)
                                .frame(minWidth: 16, alignment: .trailing)
                            Text(stepDescription)
                                .font(DS.Typography.interface(size: 11))
                                .foregroundColor(DS.Colors.textSecondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if wasStoppedByUser {
                HStack(spacing: 6) {
                    Image(systemName: "stop.circle")
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                    Text(Self.stopNote(stepCount: screenSteps.count))
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                }
                .foregroundColor(DS.Colors.textTertiary)
            }
        }
        .padding(.horizontal, 4)
    }

    /// Where the reply stopped, said plainly.
    static func stopNote(stepCount: Int) -> String {
        switch stepCount {
        case 0: return String(localized: "You stopped it here", comment: "Chat: where the user stopped a reply.")
        case 1:
            return String(
                localized: "You stopped it here, after 1 step on screen",
                comment: "Chat: where the user stopped a reply after one step."
            )
        default:
            return String(
                localized: "You stopped it here, after \(stepCount) steps on screen",
                comment: "Chat: where the user stopped a reply; how many screen steps."
            )
        }
    }
}

// MARK: - File changes under a reply

/// "saved files/trip.md · Undo" under a reply. When the file changed since,
/// the user is asked before the earlier version is put back.
private struct ChatFileChangeRow: View {
    @ObservedObject var viewModel: TextChatViewModel
    let savedFileChange: SavedElfFileChange

    @State private var isConfirmingForcedUndo = false
    @State private var undoErrorMessage: String?
    @State private var isUndoHovered = false
    /// Whether the saved file is a page that opens inside elfhub.
    @State private var savedFileIsElfPage = false
    @State private var isOpenPageHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: savedFileChange.isUndone ? "arrow.uturn.backward" : "doc.text")
                    .font(DS.Typography.interface(size: 10, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                Text(savedFileChange.note)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .strikethrough(savedFileChange.isUndone)
                if savedFileChange.isUndone {
                    Text("undone")
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                } else if savedFileChange.isUndoable {
                    Button("Undo") { undo(force: false) }
                        .buttonStyle(.plain)
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                        .foregroundColor(isUndoHovered ? DS.Colors.textPrimary : DS.Colors.accentText)
                        .onHover { isUndoHovered = $0 }
                        .pointerCursor()
                        .help("Put the file back the way it was")
                    if savedFileIsElfPage {
                        Button("Open page") { openSavedPage() }
                            .buttonStyle(.plain)
                            .font(DS.Typography.interface(size: 11, weight: .medium))
                            .foregroundColor(isOpenPageHovered ? DS.Colors.textPrimary : DS.Colors.accentText)
                            .onHover { isOpenPageHovered = $0 }
                            .pointerCursor()
                            .help("Opens inside elfhub, with no network")
                    }
                }
            }
            .task(id: savedFileChange.isUndone) {
                savedFileIsElfPage = viewModel.savedFileMayBeElfPage(savedFileChange)
            }
            if let undoErrorMessage {
                Text(undoErrorMessage)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.warning)
            }
        }
        .confirmationDialog("This file changed since then.", isPresented: $isConfirmingForcedUndo) {
            Button("Undo anyway", role: .destructive) { undo(force: true) }
        } message: {
            Text("Undoing puts back the earlier version. The newer one is kept in the Elf's changes, so you can undo this too.")
        }
    }

    /// Checked again at the click, so a page moved or swapped since is judged as it is now.
    private func openSavedPage() {
        guard let savedPage = viewModel.elfPage(savedBy: savedFileChange) else {
            savedFileIsElfPage = false
            return
        }
        ElfPageWindowPresenter.open(savedPage.page, elfHome: savedPage.elfHome)
    }

    private func undo(force: Bool) {
        do {
            try viewModel.undoFileChange(savedFileChange, force: force)
            undoErrorMessage = nil
        } catch ElfChangeLogError.fileChangedSinceThisChange {
            isConfirmingForcedUndo = true
        } catch {
            undoErrorMessage = error.localizedDescription
        }
    }
}

