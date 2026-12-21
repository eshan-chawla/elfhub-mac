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
//  Conversations are saved only on this Mac (ChatConversationStore) and hold
//  push-to-talk turns too, so everything the user asked shows up here. The
//  main window lists them in its sidebar (ChatConversationSidebarList); the
//  compact chat window uses a recent-chats menu in its header.
//

import Combine
import SwiftUI

// MARK: - View Model

@MainActor
final class TextChatViewModel: ObservableObject {
    /// The conversation on screen. Starts empty; it's saved once it has a message.
    @Published private(set) var activeConversation = ChatConversation()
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
    /// Files left waiting in the composer of chats not on screen: each chat
    /// keeps its own, so a file meant for one never goes with another's
    /// message. Memory only, like the composer's.
    private var pendingAttachmentsWaitingByChat: [ComposerChatKey: [PendingChatAttachment]] = [:]

    /// Which chat a composer's waiting files belong to: a side Elf's one chat,
    /// the new (empty) main chat, or a saved chat.
    private enum ComposerChatKey: Hashable {
        case elfThread(String)
        case newMainChat
        case conversation(UUID)
    }
    /// The elf picked for the next message, if any (else: by name, or main).
    @Published var composerElfSelection = ChatComposerElfSelection()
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
    /// Set when a message typed in the main elf's chat went to a side elf:
    /// the main window opens that elf's page, where the reply is.
    @Published var elfThreadToShowForTypedMessage: String?
    /// The main elf's chat that was open before an elf's chat was shown, so
    /// going back to the chat (or talking to main) continues it.
    private var lastMainConversationIdentifier: UUID?
    /// A saved chat the user opened themselves from the list: typing in it
    /// continues it, however long it was quiet.
    private var conversationReopenedByUserIdentifier: UUID?

    /// Said at the top of a chat that started by itself because the last
    /// one had been quiet for a while, with a way back to it.
    struct QuietChatRestartNotice: Equatable {
        let conversationIdentifier: UUID
        let previousConversationIdentifier: UUID
        let quietDuration: TimeInterval

        var message: String {
            let quietText = Duration.seconds(quietDuration).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 1))
            return String(
                localized: "New chat — the last one had been quiet for \(quietText).",
                comment: "Top of a chat that started after a quiet spell; how long."
            )
        }
    }
    @Published private(set) var quietChatRestartNotice: QuietChatRestartNotice?

    var visibleQuietChatRestartNotice: QuietChatRestartNotice? {
        guard let quietChatRestartNotice, quietChatRestartNotice.conversationIdentifier == activeConversation.id else { return nil }
        return quietChatRestartNotice
    }

    func dismissQuietChatRestartNotice() {
        quietChatRestartNotice = nil
    }

    /// Back to the chat that went quiet, to carry on there.
    func returnToChatBeforeQuietRestart() {
        guard let quietChatRestartNotice else { return }
        self.quietChatRestartNotice = nil
        openConversation(withIdentifier: quietChatRestartNotice.previousConversationIdentifier)
    }

    /// Whether the chat on screen is a side elf's own ongoing chat.
    var isShowingElfThread: Bool {
        activeConversation.elfIdentifier != nil
    }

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
    /// Counts questions begun: a replay waiting for its reply's voice
    /// starts only if no newer question began meanwhile.
    var lessonReplayExchangeGeneration = 0

    init(companionManager: CompanionManager, chatConversationStore: ChatConversationStore) {
        self.companionManager = companionManager
        self.chatConversationStore = chatConversationStore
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
                let parkedTasks = elfTasks.filter { ElfEffectApprovalCard.parkedCard(for: $0) != nil }
                self?.originConversationIdentifierByWaitingTaskIdentifier = Dictionary(
                    parkedTasks.compactMap { parkedTask in parkedTask.originConversationIdentifier.map { (parkedTask.id, $0) } },
                    uniquingKeysWith: { firstIdentifier, _ in firstIdentifier }
                )
                self?.waitingEffectApprovalCards = parkedTasks.compactMap(ElfEffectApprovalCard.parkedCard(for:)) + foregroundCards
            }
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
                localized: "This is your chat with \(elfName). Type below, or say “\(elfName), …” anywhere — whatever you ask \(elfName) lands here, and so do the tasks you give it.",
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

    /// The chat's title: "Chat with Tom" for an elf's own chat.
    var chatTitle: String {
        guard let elfIdentifier = activeConversation.elfIdentifier else { return activeConversation.displayTitle }
        let elfName = elfName(forIdentifier: elfIdentifier)
        return String(localized: "Chat with \(elfName)", comment: "Title of a side Elf's own chat; the Elf's name.")
    }

    var composerPlaceholder: String {
        // The Elf answers, not the app: the empty chat already asks in its name.
        let elfName = elfName(forIdentifier: activeConversation.elfIdentifier ?? ElfManager.mainElfIdentifier)
        return String(localized: "Message \(elfName)…", comment: "Chat composer placeholder; the Elf's name.")
    }

    /// The main elf's chats (and those of elfs since deleted) — the
    /// sidebar's list and the compact window's menu.
    var mainConversations: [ChatConversation] {
        chatConversationStore.mainConversations(existingElfIdentifiers: Set(companionManager.elfManager.elfs.map(\.id)))
    }

    // MARK: Conversations

    /// Starts a fresh conversation; the model forgets the previous one.
    func startNewConversation() {
        guard !isResponding else { return }
        let previousConversation = activeConversation
        activeConversation = ChatConversation()
        movePendingAttachments(from: previousConversation, to: activeConversation)
        lastMainConversationIdentifier = nil
        conversationReopenedByUserIdentifier = nil
        companionManager.companionTurnPipeline.clearConversationHistory()
    }

    /// Shows a side elf's one ongoing chat (empty until the first message).
    /// The main elf's history stays as it is: its chat is still where
    /// talking to main goes.
    func openElfThread(forElfIdentifier elfIdentifier: String) {
        guard activeConversation.elfIdentifier != elfIdentifier else { return }
        if activeConversation.elfIdentifier == nil, !activeConversation.messages.isEmpty {
            lastMainConversationIdentifier = activeConversation.id
        }
        let previousConversation = activeConversation
        activeConversation = chatConversationStore.elfThread(forElfIdentifier: elfIdentifier)
            ?? ChatConversation.elfThread(elfIdentifier: elfIdentifier, title: elfName(forIdentifier: elfIdentifier))
        movePendingAttachments(from: previousConversation, to: activeConversation)
        composerElfSelection = ChatComposerElfSelection()
    }

    /// An elf was deleted (or its folder removed): its chat becomes an
    /// ordinary chat of the main elf's, also when it's on screen.
    func detachChatsOfElfsThatAreGone(existingElfIdentifiers: Set<String>) {
        chatConversationStore.detachElfThreads(ofElfsNotIn: existingElfIdentifiers)
        if let activeElfIdentifier = activeConversation.elfIdentifier,
           existingElfIdentifiers.contains(ElfManager.mainElfIdentifier),
           !existingElfIdentifiers.contains(activeElfIdentifier) {
            activeConversation.elfIdentifier = nil
        }
    }

    /// Back to the main elf's chat after an elf's page: the one that was
    /// open, else a new one.
    func showMainChat() {
        guard isShowingElfThread else { return }
        // The main elf's history wasn't touched while the elf's chat was
        // on screen, so it still matches this chat.
        let previousConversation = activeConversation
        activeConversation = lastMainConversationIdentifier.flatMap { chatConversationStore.conversation(withIdentifier: $0) }
            ?? ChatConversation()
        movePendingAttachments(from: previousConversation, to: activeConversation)
    }

    /// Clicking the main Elf: the chat you had with it most recently. The
    /// chat already open stays if it's one of main's with messages; else the
    /// newest saved one; else a new chat.
    func showMostRecentMainChat() {
        guard !isResponding else { return }
        if activeConversation.elfIdentifier == nil, !activeConversation.messages.isEmpty { return }
        if let mostRecentMainConversation = mainConversations.max(by: { $0.updatedAt < $1.updatedAt }) {
            // Not picked from the list: after a quiet spell, the next
            // question still starts a new chat.
            openConversation(withIdentifier: mostRecentMainConversation.id, isChosenByUser: false)
        } else {
            showMainChat()
        }
    }

    private func elfName(forIdentifier elfIdentifier: String) -> String {
        companionManager.elfManager.elf(withIdentifier: elfIdentifier)?.configuration.identity.name ?? elfIdentifier
    }

    /// Reopens a saved conversation and gives the model its recent exchanges.
    /// `isChosenByUser`: picked from the chat list, so typing there
    /// continues it even after a long quiet spell.
    func openConversation(withIdentifier conversationIdentifier: UUID, isChosenByUser: Bool = true) {
        guard !isResponding,
              let savedConversation = chatConversationStore.conversation(withIdentifier: conversationIdentifier) else { return }
        // An elf's chat opens on its page instead.
        if let elfIdentifier = savedConversation.elfIdentifier, companionManager.elfManager.elf(withIdentifier: elfIdentifier) != nil {
            openElfThread(forElfIdentifier: elfIdentifier)
            return
        }
        let previousConversation = activeConversation
        activeConversation = savedConversation
        movePendingAttachments(from: previousConversation, to: activeConversation)
        lastMainConversationIdentifier = savedConversation.id
        conversationReopenedByUserIdentifier = isChosenByUser ? savedConversation.id : nil
        companionManager.companionTurnPipeline.replaceConversationHistory(
            with: savedConversation.historyTurns(
                maximumTurnCount: CompanionTurnPipeline.maximumHistoryTurns,
                elfNameForIdentifier: { [companionManager] elfIdentifier in
                    companionManager.elfManager.elf(withIdentifier: elfIdentifier)?.configuration.identity.name
                }
            )
        )
    }

    /// The tour's own chat on screen: the saved one while it still exists,
    /// else a new, empty chat. Nil while a reply streams (a chat can't be
    /// switched then), or when the chat on screen afterwards isn't a new,
    /// empty one — so the tour never takes the user's chat for its own.
    func openTourConversation(savedTourConversationIdentifier: UUID?) -> UUID? {
        guard !isResponding else { return nil }
        if let savedTourConversationIdentifier,
           chatConversationStore.conversation(withIdentifier: savedTourConversationIdentifier) != nil {
            openConversation(withIdentifier: savedTourConversationIdentifier, isChosenByUser: true)
            if activeConversation.id == savedTourConversationIdentifier {
                return savedTourConversationIdentifier
            }
        }
        let conversationIdentifierBeforeOpening = activeConversation.id
        startNewConversation()
        guard activeConversation.id != conversationIdentifierBeforeOpening,
              activeConversation.messages.isEmpty else { return nil }
        return activeConversation.id
    }

    /// After the tour: back to the chat from before (a new one when it was
    /// never saved or is gone), once a reply still streaming has saved
    /// itself — and only while the tour's chat is still the one on screen,
    /// so a chat the user moved to meanwhile stays.
    func returnFromTheTourConversation(_ tourConversationIdentifier: UUID?, to earlierConversationIdentifier: UUID?) async {
        for await isStillResponding in $isResponding.values where !isStillResponding {
            break
        }
        guard !Task.isCancelled,
              let tourConversationIdentifier,
              activeConversation.id == tourConversationIdentifier else { return }
        if let earlierConversationIdentifier,
           chatConversationStore.conversation(withIdentifier: earlierConversationIdentifier) != nil {
            openConversation(withIdentifier: earlierConversationIdentifier, isChosenByUser: false)
        } else {
            startNewConversation()
        }
    }

    func deleteConversation(withIdentifier conversationIdentifier: UUID) {
        guard !(isResponding && activeConversation.id == conversationIdentifier) else { return }
        chatConversationStore.deleteConversation(withIdentifier: conversationIdentifier)
        dropLessonMaterial(ofConversationWithIdentifier: conversationIdentifier)
        pendingAttachmentsWaitingByChat[.conversation(conversationIdentifier)] = nil
        if activeConversation.id == conversationIdentifier {
            startNewConversation()
        }
    }

    /// Settings › Delete all chats: every chat goes, the held lesson
    /// material with them, and the chat on screen starts afresh, so nothing
    /// from a deleted chat can save it back.
    func deleteAllConversations() {
        chatConversationStore.deleteAllConversations()
        dropAllLessonMaterial()
        // Files waiting in the composers of deleted chats go with them.
        pendingAttachmentsWaitingByChat = pendingAttachmentsWaitingByChat.filter { composerChatKey, _ in
            if case .conversation = composerChatKey { return false }
            return true
        }
        // Also while a reply is streaming: its writes then go to a chat that
        // no longer exists, and are dropped (`updateConversation`).
        if let elfIdentifier = activeConversation.elfIdentifier {
            activeConversation = ChatConversation.elfThread(elfIdentifier: elfIdentifier, title: elfName(forIdentifier: elfIdentifier))
        } else {
            activeConversation = ChatConversation()
        }
        lastMainConversationIdentifier = nil
        conversationReopenedByUserIdentifier = nil
        quietChatRestartNotice = nil
        companionManager.companionTurnPipeline.clearConversationHistory()
    }

    // MARK: Services › Ask elfhub

    /// Puts text selected in another app into the composer as a quote,
    /// unsent. With nothing typed yet it starts a new chat with the main Elf
    /// (an empty main chat already open is used as it is); while a reply is
    /// on its way, or when the user had started typing, it stays in the chat
    /// that's open and goes under what they typed — the quoted text the
    /// composer holds never passes the cap, however often Services is used.
    /// Returns where the main window shows the composer: the chat, or the
    /// open side Elf's page when the quote stayed in that Elf's chat.
    @discardableResult
    func placeServicesQuoteInComposer(selectedText: String) -> MainAppSection {
        let typedDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let composerText = ServicesQuote.composerText(
            forSelectedText: selectedText,
            quotedCharactersAlreadyInComposer: ServicesQuote.quotedCharacterCount(in: typedDraft)
        ) else { return sectionShowingTheComposer }
        if typedDraft.isEmpty {
            if !isResponding, isShowingElfThread || !activeConversation.messages.isEmpty {
                startNewConversation()
            }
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
    /// user's own). Placed like a Services quote: with nothing typed it
    /// starts a new chat with the main Elf (an empty main chat already open
    /// is used as it is); while a reply is on its way, or when the user had
    /// started typing, it goes under what they typed in the chat that's
    /// open. Returns where the main window shows the composer.
    @discardableResult
    func placeExampleInComposer(exampleWords: String) -> MainAppSection {
        let trimmedExampleWords = exampleWords.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedExampleWords.isEmpty else { return sectionShowingTheComposer }
        let typedDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if typedDraft.isEmpty {
            if !isResponding, isShowingElfThread || !activeConversation.messages.isEmpty {
                startNewConversation()
            }
            draft = trimmedExampleWords
        } else {
            draft = typedDraft + "\n\n" + trimmedExampleWords
        }
        composerFocusIsPending = true
        composerFocusRequestCount += 1
        return sectionShowingTheComposer
    }

    /// The main window's page with this composer: a side Elf's chat lives on its page.
    private var sectionShowingTheComposer: MainAppSection {
        activeConversation.elfIdentifier.map { MainAppSection.elf($0) } ?? .chat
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

    /// The user moved to another chat: the composer's files wait with the
    /// chat they were added in, and that chat's own come back.
    private func movePendingAttachments(from previousConversation: ChatConversation, to nextConversation: ChatConversation) {
        let previousChatKey = Self.composerChatKey(for: previousConversation)
        let nextChatKey = Self.composerChatKey(for: nextConversation)
        guard previousChatKey != nextChatKey else { return }
        pendingAttachmentsWaitingByChat[previousChatKey] = pendingAttachments.isEmpty ? nil : pendingAttachments
        pendingAttachments = pendingAttachmentsWaitingByChat.removeValue(forKey: nextChatKey) ?? []
        attachmentIntakeNotice = nil
    }

    private static func composerChatKey(for conversation: ChatConversation) -> ComposerChatKey {
        if let elfIdentifier = conversation.elfIdentifier { return .elfThread(elfIdentifier) }
        return conversation.messages.isEmpty ? .newMainChat : .conversation(conversation.id)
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

        // Who answers is decided now, so the reply is theirs from the start.
        // In an elf's own chat, that elf answers. A quoted name ("> Tom, …")
        // never picks an Elf: only the user's own words do.
        let pickedElfIdentifier = composerElfSelection.takeElfIdentifierForSending()
        let speakingElf = companionManager.addressedElf(
            for: outgoingChatMessage.usersOwnWords,
            chosenElfIdentifier: activeConversation.elfIdentifier ?? pickedElfIdentifier
        )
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
            // chat's history even if the turn never reaches the model (a
            // spend limit, no model), so every later turn counts it.
            chatConversationStore.markReadOutsideContent(conversationIdentifier: recordedExchange.conversationIdentifier, kinds: [.sharedText])
        }
        // Kept beside the chat the question landed in (saved, or in memory
        // while chats aren't).
        for pendingAttachment in attachmentsToSend {
            chatConversationStore.attachmentStore.keep(pendingAttachment, inConversationWithIdentifier: recordedExchange.conversationIdentifier)
        }
        let attachmentPayloads = attachmentsToSend.map { ChatAttachmentPayload(attachment: $0.attachment, data: $0.data) }
        isResponding = true
        respondingConversationIdentifier = recordedExchange.conversationIdentifier
        // Typed in main's chat to a side elf: show its chat, where the
        // question and the reply now are.
        if recordedExchange.conversationIdentifier != activeConversation.id, let sideElfIdentifier = recordedExchange.speakingElfIdentifier {
            elfThreadToShowForTypedMessage = sideElfIdentifier
            openElfThread(forElfIdentifier: sideElfIdentifier)
        }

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
    /// even if the user switches to another chat while it streams.
    struct RecordedExchange {
        let conversationIdentifier: UUID
        let userMessageIdentifier: UUID
        let assistantMessageIdentifier: UUID
        /// The side elf answering (nil: the main elf).
        var speakingElfIdentifier: String? = nil
    }

    /// Adds the question and an empty reply bubble and saves it — in the
    /// side elf's own chat when one answers, else in the main elf's chat
    /// (see ChatThreadRouting). A question to main after a long quiet
    /// spell starts a new chat instead, spoken or typed — unless it's typed
    /// in a chat the user reopened themselves
    /// (see `ChatConversation.startsNewConversation(forQuestionAt:…)`).
    func beginExchange(
        userText: String,
        inputSource: StoredChatMessage.InputSource,
        speakingElfIdentifier: String? = nil,
        questionDate: Date = Date(),
        quotesOutsideText: Bool = false,
        attachments: [ChatAttachment] = [],
        wasHeardHandsFree: Bool = false
    ) -> RecordedExchange {
        // A replay asked for earlier and never seen doesn't start over a new
        // question, nor does one whose reply is still being said.
        lessonCardsWaitingToStartReplay.removeAll()
        lessonReplayExchangeGeneration += 1
        switch ChatThreadRouting.destination(speakingElfIdentifier: speakingElfIdentifier, activeConversation: activeConversation) {
        case .activeConversation:
            if !isResponding, activeConversation.startsNewConversation(
                forQuestionAt: questionDate,
                inputSource: inputSource,
                wasReopenedByUser: conversationReopenedByUserIdentifier == activeConversation.id
            ) {
                let quietConversation = activeConversation
                startNewConversation()
                quietChatRestartNotice = QuietChatRestartNotice(
                    conversationIdentifier: activeConversation.id,
                    previousConversationIdentifier: quietConversation.id,
                    quietDuration: quietConversation.quietDuration(at: questionDate) ?? 0
                )
            }
            return appendExchange(
                userText: userText,
                inputSource: inputSource,
                speakingElfIdentifier: speakingElfIdentifier,
                quotesOutsideText: quotesOutsideText,
                attachments: attachments,
                wasHeardHandsFree: wasHeardHandsFree,
                to: &activeConversation
            )
        case let .elfThread(elfIdentifier):
            var elfThread = chatConversationStore.elfThread(forElfIdentifier: elfIdentifier)
                ?? ChatConversation.elfThread(elfIdentifier: elfIdentifier, title: elfName(forIdentifier: elfIdentifier))
            return appendExchange(
                userText: userText,
                inputSource: inputSource,
                speakingElfIdentifier: speakingElfIdentifier,
                quotesOutsideText: quotesOutsideText,
                attachments: attachments,
                wasHeardHandsFree: wasHeardHandsFree,
                to: &elfThread
            )
        case .mainChat:
            var mainChat = lastMainConversationIdentifier.flatMap { chatConversationStore.conversation(withIdentifier: $0) }
                ?? ChatConversation()
            // Talking to main from an elf's page: main's last chat, or a new
            // one after a quiet spell (it wasn't reopened on purpose).
            if mainChat.startsNewConversation(forQuestionAt: questionDate, inputSource: inputSource, wasReopenedByUser: false) {
                mainChat = ChatConversation()
                companionManager.companionTurnPipeline.clearConversationHistory()
            }
            let recordedExchange = appendExchange(
                userText: userText,
                inputSource: inputSource,
                speakingElfIdentifier: nil,
                quotesOutsideText: quotesOutsideText,
                attachments: attachments,
                wasHeardHandsFree: wasHeardHandsFree,
                to: &mainChat
            )
            lastMainConversationIdentifier = mainChat.id
            return recordedExchange
        }
    }

    private func appendExchange(
        userText: String,
        inputSource: StoredChatMessage.InputSource,
        speakingElfIdentifier: String?,
        quotesOutsideText: Bool,
        attachments: [ChatAttachment],
        wasHeardHandsFree: Bool,
        to conversation: inout ChatConversation
    ) -> RecordedExchange {
        let exchangeIdentifiers = conversation.appendExchange(
            userText: userText,
            inputSource: inputSource,
            speakingElfIdentifier: speakingElfIdentifier,
            quotesOutsideText: quotesOutsideText,
            attachments: attachments,
            wasHeardHandsFree: wasHeardHandsFree
        )
        chatConversationStore.save(conversation)
        return RecordedExchange(
            conversationIdentifier: conversation.id,
            userMessageIdentifier: exchangeIdentifiers.userMessageIdentifier,
            assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier,
            speakingElfIdentifier: speakingElfIdentifier
        )
    }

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
                inConversationWithIdentifier: recordedExchange.conversationIdentifier
            )
        }
        // Marks placed on a later screenshot (a later look, or the screen
        // after the screen agent's work) are kept with that image, as the
        // reply's own.
        let replyScreenshotFileName = turnResult.guidanceScreenshotJPEGData.flatMap { guidanceScreenshotJPEGData in
            chatConversationStore.saveScreenshot(
                guidanceScreenshotJPEGData,
                forMessageWithIdentifier: recordedExchange.assistantMessageIdentifier,
                inConversationWithIdentifier: recordedExchange.conversationIdentifier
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
        holdLessonMaterial(of: turnResult, for: recordedExchange, wasStoppedByUser: wasStoppedByUser)
        openReplayedLesson(of: turnResult, for: recordedExchange, wasStoppedByUser: wasStoppedByUser)
        generateTitleIfNeeded(forConversationWithIdentifier: recordedExchange.conversationIdentifier)
    }

    // MARK: Titles

    /// The user's own title for a saved chat, from the chat list. A
    /// generated title never replaces it.
    func renameConversation(withIdentifier conversationIdentifier: UUID, to newTitle: String) {
        applyTitle(newTitle, source: .userRenamed, toConversationWithIdentifier: conversationIdentifier)
    }

    /// After a main chat's first reply, one small request to the user's
    /// model for a short title (see ChatTitleGenerator). Never in the
    /// unit-test host, never blocks the turn; a failure keeps the
    /// first-message title.
    private func generateTitleIfNeeded(forConversationWithIdentifier conversationIdentifier: UUID) {
        guard !CompanionManager.isRunningUnitTests else { return }
        let conversation = activeConversation.id == conversationIdentifier
            ? activeConversation
            : chatConversationStore.conversation(withIdentifier: conversationIdentifier)
        guard let conversation,
              ChatTitleGenerator.shouldGenerateTitle(for: conversation, isEnabled: ChatTitleSettings.isEnabled()),
              // A question that was only files is named by them (never their content).
              let firstUserText = conversation.messages.first.map({ ChatAttachment.historyText(userText: $0.text, attachments: $0.attachments) }),
              let firstReplyText = conversation.messages.last?.text else { return }
        let providerConfigurationStore = companionManager.providerConfigurationStore
        guard let titleConfiguration = providerConfigurationStore.configurationForNextTurn(),
              let titleLanguageModelProvider = try? providerConfigurationStore.makeProvider(for: titleConfiguration) else { return }
        Task { [weak self] in
            guard let generatedTitle = await ChatTitleGenerator.generateTitle(
                firstUserText: firstUserText,
                firstReplyText: firstReplyText,
                languageModelProvider: titleLanguageModelProvider
            ) else { return }
            self?.applyGeneratedTitle(generatedTitle, toConversationWithIdentifier: conversationIdentifier)
        }
    }

    /// Only while the chat still carries its first-message title: the user
    /// may have renamed it while the request was out.
    private func applyGeneratedTitle(_ generatedTitle: String, toConversationWithIdentifier conversationIdentifier: UUID) {
        let currentTitleSource = activeConversation.id == conversationIdentifier
            ? activeConversation.titleSource
            : chatConversationStore.conversation(withIdentifier: conversationIdentifier)?.titleSource
        guard (currentTitleSource ?? .firstMessage) == .firstMessage else { return }
        applyTitle(generatedTitle, source: .generated, toConversationWithIdentifier: conversationIdentifier)
    }

    /// Sets the title on the saved chat and, when it's on screen, on the
    /// copy shown here — the next save of the open chat writes this copy,
    /// so both must agree.
    private func applyTitle(_ newTitle: String, source: ChatTitleSource, toConversationWithIdentifier conversationIdentifier: UUID) {
        let trimmedTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }
        chatConversationStore.renameConversation(withIdentifier: conversationIdentifier, to: trimmedTitle, source: source)
        if activeConversation.id == conversationIdentifier {
            activeConversation.title = trimmedTitle
            activeConversation.titleSource = source
        }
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
    /// that wrote it, and the attachments of the reply's own chat (named
    /// `attachment:<name>`).
    func replyCardFileLocator(for message: StoredChatMessage) -> ReplyCardFileLocator {
        let speakingElfIdentifier = message.speakingElfIdentifier ?? ElfManager.mainElfIdentifier
        let messagesConversation = activeConversation.messages.contains { $0.id == message.id }
            ? activeConversation
            : chatConversationStore.conversations.first { $0.messages.contains { $0.id == message.id } }
        return ReplyCardFileLocator(
            elf: companionManager.elfManager.elf(withIdentifier: speakingElfIdentifier),
            chatAttachments: messagesConversation.map { chatConversationStore.attachmentStore.replyCardAttachments(of: $0) } ?? []
        )
    }

    /// The attachments a reply card in this chat may name.
    func replyCardChatAttachments(inConversationWithIdentifier conversationIdentifier: UUID) -> [ReplyCardChatAttachment] {
        let conversation = activeConversation.id == conversationIdentifier
            ? activeConversation
            : chatConversationStore.conversation(withIdentifier: conversationIdentifier)
        return conversation.map { chatConversationStore.attachmentStore.replyCardAttachments(of: $0) } ?? []
    }

    /// Every elf, main first, for the composer's picker.
    var elfsForComposer: [Elf] {
        companionManager.elfManager.elfs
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
    /// chat (even if the user has opened another one since); if nothing had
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
                userMessageIdentifier: exchangeIdentifiers.userMessageIdentifier,
                assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier,
                speakingElfIdentifier: recordedExchange.speakingElfIdentifier
            )
        }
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
        for attachment in questionMessage.attachments {
            guard let attachmentData = attachmentStore.data(for: attachment, inConversationWithIdentifier: activeConversation.id) else {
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
                thumbnail: attachmentStore.cachedThumbnail(for: attachment, inConversationWithIdentifier: activeConversation.id)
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
    }

    /// A background task's report, in the chat it came from (or the open
    /// one when that chat is gone or wasn't saved). A Shortcut task's report
    /// never falls back to the open chat, which would then carry text the
    /// user didn't write unmarked: its chat is made again, and marked.
    func appendTaskReport(_ reportText: String, for reportedTask: ElfTask) {
        let originChatStillExists = reportedTask.originConversationIdentifier.map { originConversationIdentifier in
            originConversationIdentifier == activeConversation.id
                || chatConversationStore.conversation(withIdentifier: originConversationIdentifier) != nil
        } ?? false
        guard reportedTask.instructionCameFromAShortcut else {
            let reportConversationIdentifier = originChatStillExists
                ? (reportedTask.originConversationIdentifier ?? activeConversation.id)
                : activeConversation.id
            updateConversation(withIdentifier: reportConversationIdentifier, savingToDisk: true) { conversation in
                conversation.appendTaskReport(reportText, elfIdentifier: reportedTask.elfIdentifier, taskIdentifier: reportedTask.id)
            }
            return
        }
        // A side Elf that has started a new ongoing chat since keeps that one.
        let sideElfCurrentThreadIdentifier = reportedTask.elfIdentifier == ElfManager.mainElfIdentifier || originChatStillExists
            ? nil
            : chatConversationStore.elfThread(forElfIdentifier: reportedTask.elfIdentifier)?.id
        let shortcutConversationIdentifier = sideElfCurrentThreadIdentifier ?? reportedTask.originConversationIdentifier ?? UUID()
        if originChatStillExists || sideElfCurrentThreadIdentifier != nil {
            updateConversation(withIdentifier: shortcutConversationIdentifier, savingToDisk: true) { conversation in
                conversation.appendTaskReport(reportText, elfIdentifier: reportedTask.elfIdentifier, taskIdentifier: reportedTask.id)
            }
        } else {
            var recreatedConversation = newShortcutRunConversation(
                identifier: shortcutConversationIdentifier,
                elfIdentifier: reportedTask.elfIdentifier,
                title: reportedTask.displayTitle
            )
            recreatedConversation.appendTaskReport(reportText, elfIdentifier: reportedTask.elfIdentifier, taskIdentifier: reportedTask.id)
            chatConversationStore.save(recreatedConversation)
        }
        markShortcutRunConversationAsHavingReadOutsideContent(shortcutConversationIdentifier)
    }

    /// The chat a Shortcut's run reports in: a side Elf's ongoing chat (its
    /// one chat, even when it is the one on screen), else a new chat of the
    /// main Elf's — never the main Elf chat the user is in, which would then
    /// carry the Shortcut's text.
    func conversationIdentifierForShortcutRun(elfIdentifier: String) -> UUID {
        guard elfIdentifier != ElfManager.mainElfIdentifier else { return UUID() }
        if activeConversation.elfIdentifier == elfIdentifier { return activeConversation.id }
        return chatConversationStore.elfThread(forElfIdentifier: elfIdentifier)?.id ?? UUID()
    }

    /// Shows that a Shortcut's run started, in its chat (made when new), and
    /// marks that chat as having read outside content, so a later turn in it
    /// can't take the Shortcut's text as the user's.
    func recordShortcutRunStarted(_ startedBubble: ElfhubShortcutActions.ShortcutRunStartedBubble) {
        let conversationIdentifier = startedBubble.conversationIdentifier
        if activeConversation.id == conversationIdentifier
            || chatConversationStore.conversation(withIdentifier: conversationIdentifier) != nil {
            updateConversation(withIdentifier: conversationIdentifier, savingToDisk: true) { conversation in
                conversation.appendTaskReport(
                    startedBubble.reportText, elfIdentifier: startedBubble.elfIdentifier, taskIdentifier: startedBubble.taskIdentifier
                )
            }
        } else {
            var newConversation = newShortcutRunConversation(
                identifier: conversationIdentifier,
                elfIdentifier: startedBubble.elfIdentifier,
                title: startedBubble.conversationTitle
            )
            newConversation.appendTaskReport(
                startedBubble.reportText, elfIdentifier: startedBubble.elfIdentifier, taskIdentifier: startedBubble.taskIdentifier
            )
            chatConversationStore.save(newConversation)
        }
        markShortcutRunConversationAsHavingReadOutsideContent(conversationIdentifier)
    }

    /// A Shortcut run's chat, before its first bubble: a new main Elf chat
    /// titled after the run, or a side Elf's ongoing chat.
    private func newShortcutRunConversation(identifier: UUID, elfIdentifier: String, title: String) -> ChatConversation {
        guard elfIdentifier != ElfManager.mainElfIdentifier else {
            return ChatConversation(id: identifier, title: title)
        }
        var sideElfConversation = ChatConversation(id: identifier, title: elfName(forIdentifier: elfIdentifier))
        sideElfConversation.elfIdentifier = elfIdentifier
        return sideElfConversation
    }

    private func markShortcutRunConversationAsHavingReadOutsideContent(_ conversationIdentifier: UUID) {
        chatConversationStore.markReadOutsideContent(conversationIdentifier: conversationIdentifier, kinds: [.sharedText])
        if activeConversation.id == conversationIdentifier {
            activeConversation.hasReadOutsideContent = true
        }
    }

    /// Like `updateConversation`, but the chat keeps its place in the list
    /// and its "updated" time: for a lesson pinned, unpinned or dropped.
    func changeConversationInPlace(withIdentifier conversationIdentifier: UUID, change: (inout ChatConversation) -> Void) {
        if activeConversation.id == conversationIdentifier {
            change(&activeConversation)
            chatConversationStore.replaceConversationInPlace(activeConversation)
        } else if var savedConversation = chatConversationStore.conversation(withIdentifier: conversationIdentifier) {
            change(&savedConversation)
            chatConversationStore.replaceConversationInPlace(savedConversation)
        }
    }

    /// Applies a change to the conversation on screen, or — if the user has
    /// since opened another chat — to its saved copy.
    func updateConversation(
        withIdentifier conversationIdentifier: UUID,
        savingToDisk: Bool,
        change: (inout ChatConversation) -> Void
    ) {
        if activeConversation.id == conversationIdentifier {
            change(&activeConversation)
            if savingToDisk {
                chatConversationStore.save(activeConversation)
            }
        } else if var savedConversation = chatConversationStore.conversation(withIdentifier: conversationIdentifier) {
            change(&savedConversation)
            if savingToDisk {
                chatConversationStore.save(savedConversation)
            }
        }
    }
}

// MARK: - View

struct TextChatView: View {
    @ObservedObject var viewModel: TextChatViewModel
    @ObservedObject var chatConversationStore: ChatConversationStore
    /// The compact chat window switches chats from a menu in its header; the
    /// main window lists every chat in its sidebar instead.
    var showsRecentChatsMenu: Bool
    /// Set (main window only) while the language model still needs setup:
    /// shows a banner that opens Settings › Models.
    var onOpenModelSettings: (() -> Void)?
    /// In the main window the header is the title bar band: as tall as it,
    /// draggable, without the line under it.
    var headerIsInTitleBar = false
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
        showsRecentChatsMenu: Bool,
        onOpenModelSettings: (() -> Void)? = nil,
        headerIsInTitleBar: Bool = false
    ) {
        self.viewModel = viewModel
        self.chatConversationStore = viewModel.chatConversationStore
        self.showsRecentChatsMenu = showsRecentChatsMenu
        self.onOpenModelSettings = onOpenModelSettings
        self.headerIsInTitleBar = headerIsInTitleBar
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
            if let visibleQuietChatRestartNotice = viewModel.visibleQuietChatRestartNotice {
                QuietChatRestartNoticeBanner(
                    notice: visibleQuietChatRestartNotice,
                    onReturnToPreviousChat: viewModel.returnToChatBeforeQuietRestart,
                    onDismiss: viewModel.dismissQuietChatRestartNotice
                )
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
                .sheet(item: $attachmentPreviewRequest) { attachmentPreviewRequest in
                    ChatAttachmentPreviewSheet(previewRequest: attachmentPreviewRequest)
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

    private var chatHeader: some View {
        HStack(spacing: 8) {
            Text(viewModel.chatTitle)
                .font(DS.Typography.interface(size: 13, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer()

            if showsRecentChatsMenu {
                Menu {
                    if viewModel.mainConversations.isEmpty {
                        Text("No saved chats yet. Chats you type or speak are saved here.")
                    }
                    ForEach(viewModel.mainConversations.prefix(20)) { conversation in
                        Button(conversation.displayTitle) {
                            viewModel.openConversation(withIdentifier: conversation.id)
                        }
                    }
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(DS.Typography.interface(size: 12, weight: .medium))
                        .foregroundColor(DS.Colors.textTertiary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Recent chats")
                .accessibilityLabel("Recent chats")
                .pointerCursor()

                Button(action: { viewModel.startNewConversation() }) {
                    Image(systemName: "square.and.pencil")
                        .font(DS.Typography.interface(size: 12, weight: .medium))
                        .foregroundColor(DS.Colors.textTertiary)
                }
                .buttonStyle(.plain)
                .help("New chat")
                .accessibilityLabel("New chat")
                .pointerCursor(isEnabled: !viewModel.isResponding)
                .disabled(viewModel.isResponding)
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
                    ForEach(viewModel.messages) { message in
                        messageBubble(message)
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
            .onChange(of: viewModel.messages.count) { _ in
                if let lastID = viewModel.messages.last?.id {
                    withAnimation(DS.Motion.animation(DS.Motion.base, reduceMotion: reduceMotion)) { proxy.scrollTo(lastID, anchor: .bottom) }
                }
            }
            .onChange(of: viewModel.activeConversation.id) { _ in
                if let lastID = viewModel.messages.last?.id {
                    proxy.scrollTo(lastID, anchor: .bottom)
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
                chatConversationStore.screenshotFileURL(for: questionMessage, inConversationWithIdentifier: viewModel.activeConversation.id)
            }
            userInkForThisRow = questionWithScreenshot?.userInk
            screenGuidanceForThisRow = nil
        } else {
            let markedScreenshot = viewModel.activeConversation.markedScreenshot(forReplyWithIdentifier: message.id)
            screenshotFileURLForThisRow = markedScreenshot.flatMap { markedScreenshot in
                chatConversationStore.screenshotFileURL(for: markedScreenshot.imageMessage, inConversationWithIdentifier: viewModel.activeConversation.id)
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
                        conversationIdentifier: viewModel.activeConversation.id,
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
                    lessonFileReader: viewModel.lessonFileReader(for: keptLesson),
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
                // In an elf's own chat, that elf answers: no picker.
                if !viewModel.isShowingElfThread {
                    ChatComposerElfPicker(viewModel: viewModel)
                }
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

/// The main Elf's chats in the main window's sidebar. Two sizes:
/// - Recents (the default, every launch): the newest few chats, one line
///   each, and "All chats" when there are more — so the sidebar stays calm.
/// - All chats: every chat with a search field, grouped Today / Yesterday /
///   Previous 7 days / Earlier, and a Close button (or Esc) to go back.
/// The "Chats" header folds the whole list away, like the Elfs section;
/// folding is remembered. Right-click a chat to rename or delete it
/// (delete asks first).
struct ChatConversationSidebarList: View {
    @ObservedObject var viewModel: TextChatViewModel
    @ObservedObject var chatConversationStore: ChatConversationStore
    /// Called after a chat is opened or started, so the window shows it.
    var onShowChat: () -> Void
    /// False when the "Chats" header is folded: only the header shows.
    @Binding var isExpanded: Bool
    /// Whether the chat is the page showing; the open chat is only marked
    /// selected then, so an Elf's page or Settings has one selection.
    var isChatShowing: Bool
    /// False: only the newest `recentChatCount` chats. True: every chat,
    /// searchable and grouped by day.
    var isShowingAllChats: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The search field takes the keyboard when the full list opens from
    /// the sidebar's "Search chats" row.
    var focusesSearchField: Bool
    var onShowAllChats: () -> Void
    var onShowFewerChats: () -> Void

    /// Filters the full list by title and message text.
    @State private var searchQuery = ""
    /// The chat whose title is being edited in place.
    @State private var conversationBeingRenamedIdentifier: UUID?
    /// The chat waiting for "Delete chat?" to be answered.
    @State private var conversationPendingDeletion: ChatConversation?
    @State private var isSectionHeaderHovered = false
    @State private var isCloseAllChatsButtonHovered = false

    /// How many chats Recents shows.
    static let recentChatCount = 5

    init(
        viewModel: TextChatViewModel,
        isExpanded: Binding<Bool>,
        isChatShowing: Bool = true,
        isShowingAllChats: Bool,
        focusesSearchField: Bool = false,
        onShowAllChats: @escaping () -> Void,
        onShowFewerChats: @escaping () -> Void,
        onShowChat: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.chatConversationStore = viewModel.chatConversationStore
        self._isExpanded = isExpanded
        self.isChatShowing = isChatShowing
        self.isShowingAllChats = isShowingAllChats
        self.focusesSearchField = focusesSearchField
        self.onShowAllChats = onShowAllChats
        self.onShowFewerChats = onShowFewerChats
        self.onShowChat = onShowChat
    }

    /// The chats Recents lists: the newest few.
    static func recentConversations(_ mainConversations: [ChatConversation]) -> [ChatConversation] {
        Array(mainConversations.prefix(recentChatCount))
    }

    /// The chats that have a row in the sidebar right now: none while the
    /// section is folded, the newest few in Recents, every chat in All chats.
    static func listedConversations(
        _ mainConversations: [ChatConversation],
        isExpanded: Bool,
        isShowingAllChats: Bool
    ) -> [ChatConversation] {
        guard isExpanded else { return [] }
        return isShowingAllChats ? mainConversations : recentConversations(mainConversations)
    }

    /// Back to Recents, with the search emptied.
    private func closeAllChats() {
        searchQuery = ""
        onShowFewerChats()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader
                .padding(.horizontal, 20)
                .padding(.bottom, 4)

            if isExpanded {
                chatList
            }
        }
        .confirmationDialog(
            "Delete this chat?",
            isPresented: Binding(
                get: { conversationPendingDeletion != nil },
                set: { isPresented in if !isPresented { conversationPendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: conversationPendingDeletion
        ) { conversationToDelete in
            Button("Delete chat", role: .destructive) {
                viewModel.deleteConversation(withIdentifier: conversationToDelete.id)
                conversationPendingDeletion = nil
            }
        } message: { conversationToDelete in
            Text("“\(conversationToDelete.displayTitle)”, its saved screenshots and its lessons are removed from this Mac. It can't be undone.")
        }
    }

    /// "› Chats" folds the list away (and leaves All chats, so it opens on
    /// Recents again); while All chats is open, a Close button sits beside it.
    private var sectionHeader: some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(DS.Motion.animation(DS.Motion.fast, reduceMotion: reduceMotion)) {
                    if isExpanded && isShowingAllChats {
                        closeAllChats()
                    }
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(DS.Typography.interface(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 10)
                    Text(isExpanded && isShowingAllChats
                         ? String(localized: "All chats", comment: "Sidebar section header while every chat is shown.")
                         : String(localized: "Chats", comment: "Sidebar section header."))
                        .dsLabelStyle()
                    Spacer()
                }
                .foregroundColor(isSectionHeaderHovered ? DS.Colors.sidebarText : DS.Colors.sidebarTextMuted)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isSectionHeaderHovered = $0 }
            .pointerCursor()
            .help(isExpanded
                  ? String(localized: "Hide your chats", comment: "Sidebar Chats header tooltip while open.")
                  : String(localized: "Show your chats", comment: "Sidebar Chats header tooltip while closed."))

            if isExpanded && isShowingAllChats {
                // Styled like the sidebar's other text buttons ("All chats (N)"):
                // muted text, ink and the rows' hover highlight on hover.
                Button(action: closeAllChats) {
                    Text("Close")
                        .font(DS.Typography.interface(size: 12, weight: .medium))
                        .foregroundColor(isCloseAllChatsButtonHovered ? DS.Colors.sidebarText : DS.Colors.sidebarTextMuted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                                .fill(isCloseAllChatsButtonHovered ? DS.Colors.sidebarHover : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // The hover highlight reaches past the text, so the text
                // itself lines up with the header's edge.
                .padding(.trailing, -6)
                .onHover { isCloseAllChatsButtonHovered = $0 }
                .pointerCursor()
                .help("Back to recent chats (Esc)")
            }
        }
    }

    /// Recents, or every chat with the search field above it.
    private var chatList: some View {
        let mainConversations = viewModel.mainConversations
        return VStack(alignment: .leading, spacing: 0) {
            if isShowingAllChats {
                ChatListSearchField(
                    searchQuery: $searchQuery,
                    focusesOnAppear: focusesSearchField,
                    onEscapeWithEmptyQuery: closeAllChats
                )
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if mainConversations.isEmpty {
                        Text(chatConversationStore.isSavingChatsEnabled
                             ? String(
                                 localized: "Your chats — typed or spoken — show up here.",
                                 comment: "Sidebar while there are no chats yet."
                             )
                             : String(
                                localized: "Saving chats is off (Settings › Privacy and permissions).",
                                comment: "Sidebar while saving chats is switched off."
                             ))
                            .font(DS.Typography.interface(size: 11))
                            .foregroundColor(DS.Colors.sidebarTextMuted)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10)
                            .padding(.top, 2)
                    }
                    if isShowingAllChats {
                        let matchingConversations = ChatListSearch.conversations(mainConversations, matching: searchQuery)
                        if !mainConversations.isEmpty && matchingConversations.isEmpty {
                            Text("No chats match “\(searchQuery.trimmingCharacters(in: .whitespaces))”.")
                                .font(DS.Typography.interface(size: 11))
                                .foregroundColor(DS.Colors.sidebarTextMuted)
                                .padding(.horizontal, 10)
                                .padding(.top, 2)
                        }
                        ForEach(ChatListDateGroup.groupedConversations(matchingConversations), id: \.group) { dateGroupWithConversations in
                            Text(dateGroupWithConversations.group.displayTitle)
                                .font(DS.Typography.interface(size: 11, weight: .medium))
                                .foregroundColor(DS.Colors.sidebarTextMuted.opacity(0.8))
                                .padding(.horizontal, 10)
                                .padding(.top, 8)
                                .padding(.bottom, 2)
                            ForEach(dateGroupWithConversations.conversations) { conversation in
                                conversationRow(conversation)
                            }
                        }
                    } else {
                        ForEach(Self.recentConversations(mainConversations)) { conversation in
                            conversationRow(conversation)
                        }
                        if mainConversations.count > Self.recentChatCount {
                            SidebarTextButton(
                                title: String(
                                    localized: "All chats (\(mainConversations.count))",
                                    comment: "Sidebar button that shows every chat; how many."
                                ),
                                action: onShowAllChats
                            )
                                .padding(.horizontal, 10)
                                .padding(.top, 4)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
        }
    }

    private func conversationRow(_ conversation: ChatConversation) -> some View {
        ConversationListRow(
            conversation: conversation,
            isSelected: isChatShowing && conversation.id == viewModel.activeConversation.id,
            isStreaming: viewModel.isResponding && conversation.id == viewModel.activeConversation.id,
            isRenaming: conversationBeingRenamedIdentifier == conversation.id,
            onSelect: {
                viewModel.openConversation(withIdentifier: conversation.id)
                onShowChat()
            },
            onStartRenaming: { conversationBeingRenamedIdentifier = conversation.id },
            onFinishRenaming: { newTitle in
                if let newTitle {
                    viewModel.renameConversation(withIdentifier: conversation.id, to: newTitle)
                }
                conversationBeingRenamedIdentifier = nil
            },
            onDelete: { conversationPendingDeletion = conversation }
        )
    }
}

/// A small text-only button in the sidebar ("All chats (N)"):
/// muted, ink on hover.
private struct SidebarTextButton: View {
    let title: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(DS.Typography.interface(size: 12, weight: .medium))
                .foregroundColor(isHovered ? DS.Colors.sidebarText : DS.Colors.sidebarTextMuted)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerCursor()
    }
}

/// The search field above the full chat list. Esc clears it; Esc on an
/// empty field closes the full list.
private struct ChatListSearchField: View {
    @Binding var searchQuery: String
    var focusesOnAppear: Bool = false
    var onEscapeWithEmptyQuery: () -> Void = {}

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(DS.Typography.interface(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.sidebarTextMuted)
            TextField("Search chats", text: $searchQuery, prompt: DS.noFieldPrompt)
                .dsFieldExample(String(
                    localized: "Search chats",
                    comment: "Placeholder of the chat search field."
                ), isShown: searchQuery.isEmpty)
                .textFieldStyle(.plain)
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.sidebarText)
                .focused($isFocused)
                .onExitCommand {
                    if searchQuery.isEmpty {
                        onEscapeWithEmptyQuery()
                    } else {
                        searchQuery = ""
                    }
                }
                .onAppear { if focusesOnAppear { isFocused = true } }
            if !searchQuery.isEmpty {
                Button(action: { searchQuery = "" }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.sidebarTextMuted)
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .accessibilityLabel("Clear search")
                .pointerCursor()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                .fill(DS.Colors.surface1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
        )
    }
}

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
private struct QuietChatRestartNoticeBanner: View {
    let notice: TextChatViewModel.QuietChatRestartNotice
    let onReturnToPreviousChat: () -> Void
    let onDismiss: () -> Void

    @State private var isReturnButtonHovered = false
    @State private var isCloseButtonHovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "text.bubble")
                .font(DS.Typography.interface(size: 11, weight: .semibold))
                .padding(.top, 1)
            Text(notice.message)
                .font(DS.Typography.interface(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action: onReturnToPreviousChat) {
                Text("Back to that chat")
                    .font(DS.Typography.interface(size: 11, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.small)
                            .fill(DS.Colors.textSecondary.opacity(isReturnButtonHovered ? 0.25 : 0.15))
                    )
            }
            .buttonStyle(.plain)
            .help("Open the chat that went quiet, to carry on there")
            .onHover { isReturnButtonHovered = $0 }
            .pointerCursor()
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

// MARK: - Conversation Row

/// One saved chat in the list: its title (when it was last used is in the
/// tooltip), in the same three looks as the other sidebar rows
/// (`SidebarRowState`). The delete button appears on hover so the list stays calm.
private struct ConversationListRow: View {
    let conversation: ChatConversation
    let isSelected: Bool
    /// A reply is streaming into this chat right now.
    let isStreaming: Bool
    /// The title is an editable field (Rename… from the context menu).
    let isRenaming: Bool
    let onSelect: () -> Void
    let onStartRenaming: () -> Void
    /// The new title on Return or when the field loses focus; nil on Esc.
    let onFinishRenaming: (String?) -> Void
    /// Asks first (the list shows the confirmation).
    let onDelete: () -> Void

    @State private var isHovered = false
    @State private var isDeleteButtonHovered = false
    @State private var titleDraft = ""
    @FocusState private var isTitleFieldFocused: Bool
    /// Return, Esc and losing focus can all end one rename (Esc also takes
    /// the focus away); only the first one counts.
    @State private var hasFinishedRenaming = false

    private var rowState: SidebarRowState {
        SidebarRowState(isSelected: isSelected, isHovered: isHovered)
    }

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                if isRenaming {
                    TextField("Chat title", text: $titleDraft, prompt: DS.noFieldPrompt)
                        .textFieldStyle(.plain)
                        .font(DS.Typography.interface(size: 12, weight: .medium))
                        .foregroundColor(DS.Colors.sidebarText)
                        .focused($isTitleFieldFocused)
                        .onSubmit { finishRenaming(withTitle: titleDraft) }
                        .onExitCommand { finishRenaming(withTitle: nil) }
                        .onAppear {
                            titleDraft = conversation.displayTitle
                            hasFinishedRenaming = false
                            isTitleFieldFocused = true
                        }
                        .onChange(of: isTitleFieldFocused) { _, isFocused in
                            // Clicking elsewhere saves, like Return.
                            if !isFocused { finishRenaming(withTitle: titleDraft) }
                        }
                } else {
                    Text(conversation.displayTitle)
                        .font(DS.Typography.interface(size: 13))
                        .foregroundColor(rowState.labelColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 0)
            if isStreaming {
                // Working is one of the things blue means, so the dot is blue in every state.
                Circle()
                    .fill(DS.Colors.accentText)
                    .frame(width: 6, height: 6)
                    .help("Replying…")
            }
            if isHovered && !isRenaming {
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(DS.Typography.interface(size: 10, weight: .medium))
                        // A trailing action keeps its own text colors in every row state; a blue one would read as a link.
                        .foregroundColor(isDeleteButtonHovered ? DS.Colors.sidebarText : DS.Colors.sidebarTextMuted)
                }
                .buttonStyle(.plain)
                .help("Delete chat…")
                .accessibilityLabel("Delete chat…")
                .onHover { isDeleteButtonHovered = $0 }
                .pointerCursor()
            }
        }
        // One line per chat; when it was last used is in the tooltip.
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                .fill(rowState.fillColor)
        )
        .contentShape(Rectangle())
        .help(conversation.updatedAt.formatted(.relative(presentation: .named)))
        .onTapGesture { if !isRenaming { onSelect() } }
        // A tap gesture isn't a button to VoiceOver: say what the row does.
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { if !isRenaming { onSelect() } }
        .accessibilityAction(named: "Rename", onStartRenaming)
        .accessibilityAction(named: "Delete chat", onDelete)
        .onHover { isHoveringRow in
            isHovered = isHoveringRow
            // The delete button goes away with the pointer, which may not report leaving it first.
            if !isHoveringRow { isDeleteButtonHovered = false }
        }
        .pointerCursor()
        .contextMenu {
            Button("Rename…", action: onStartRenaming)
            Divider()
            Button("Delete chat…", role: .destructive, action: onDelete)
        }
    }

    private func finishRenaming(withTitle newTitle: String?) {
        guard !hasFinishedRenaming else { return }
        hasFinishedRenaming = true
        onFinishRenaming(newTitle)
    }
}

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

// MARK: - Choosing the elf in chat

/// The elf picked in the chat's composer for the next message. It wins
/// over a name in the message, and goes back to "by name" after sending.
struct ChatComposerElfSelection: Equatable {
    var chosenElfIdentifier: String?

    mutating func takeElfIdentifierForSending() -> String? {
        defer { chosenElfIdentifier = nil }
        return chosenElfIdentifier
    }
}

/// The composer's elf picker: who the next message goes to. "By name" lets
/// a name in the message decide ("Juniper, …"), otherwise the main elf.
private struct ChatComposerElfPicker: View {
    @ObservedObject var viewModel: TextChatViewModel

    private var chosenElf: Elf? {
        viewModel.composerElfSelection.chosenElfIdentifier.flatMap { chosenElfIdentifier in
            viewModel.elfsForComposer.first { $0.id == chosenElfIdentifier }
        }
    }

    /// Who the next message goes to, as the picker's tooltip and its name for VoiceOver.
    private var pickerHelp: String {
        chosenElf.map { (chosenElf: Elf) -> String in
            let chosenElfName = chosenElf.configuration.identity.name
            return String(localized: "Sending to \(chosenElfName)", comment: "Composer Elf picker tooltip; the chosen Elf's name.")
        } ?? String(localized: "Who answers: by name, or the main Elf", comment: "Composer Elf picker tooltip when no Elf is chosen.")
    }

    var body: some View {
        Menu {
            Button("By name (or the main Elf)") { viewModel.composerElfSelection.chosenElfIdentifier = nil }
            Divider()
            ForEach(viewModel.elfsForComposer) { elf in
                Button(elf.configuration.identity.name) {
                    viewModel.composerElfSelection.chosenElfIdentifier = elf.id
                }
            }
        } label: {
            if let chosenElf {
                ElfAvatar(elf: chosenElf, size: 22)
            } else {
                Image(systemName: "person.2")
                    .font(DS.Typography.interface(size: 12))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        // The detail pane tints its controls blue; this picker is neither a
        // switch nor a link, so it takes the quiet text color instead.
        .tint(DS.Colors.textSecondary)
        .fixedSize()
        .pointerCursor()
        .help(pickerHelp)
        .accessibilityLabel(pickerHelp)
    }
}
