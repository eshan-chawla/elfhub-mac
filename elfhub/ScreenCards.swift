//
//  ScreenCards.swift
//  elfhub
//
//  Cards on screen (S4 of Show). When a spoken reply carries a checklist,
//  table, chart or picture card (ReplyCard.swift), the card also opens on the
//  user's screen as a small floating window grown from the notepad, as the
//  voice says "(the table is on screen)". A card stays where it opened, or
//  where the user dragged it, until they close it or press Esc; turns coming
//  and going never move or close it. At most `ScreenCardStack.maximumOpenCards`
//  are open; another closes the oldest first, at once.
//
//  This file has no AppKit windows: the presenter's helper that hands a
//  reply's cards out in time with speech (`ReplyCardScreenRevealer`), the open cards and their
//  frames (`ScreenCardStack`), where a new one opens (`ScreenCardPlacement`),
//  and the controller that applies CompanionEventBus events to them
//  (`ScreenCardsController`). The windows are in ScreenCardPanelManager.swift.
//  Like the overlay, the cards are driven only by events, never by
//  CompanionManager's state.
//

import Combine
import CoreGraphics
import Foundation

/// A card on its way to the screen: the card, a name of its own, where its
/// files may be found (the speaking Elf's folder; the chat's attachments
/// once chats keep them), for a picture card, and which card of which reply
/// it is, so a reply started over (a fallback model) never shows it twice.
nonisolated struct ScreenReplyCard: Equatable, Sendable, Identifiable {
    let id: UUID
    /// As shown now: a checklist carries the user's own ticks.
    var replyCard: ReplyCard
    let fileLocator: ReplyCardFileLocator
    /// The turn's reply (the same for a fallback model's answer to it).
    let replyIdentifier: UUID
    /// Its place among the reply's cards: 0 for the first card block.
    let cardIndexInReply: Int

    init(
        id: UUID,
        replyCard: ReplyCard,
        fileLocator: ReplyCardFileLocator,
        replyIdentifier: UUID = UUID(),
        cardIndexInReply: Int = 0
    ) {
        self.id = id
        self.replyCard = replyCard
        self.fileLocator = fileLocator
        self.replyIdentifier = replyIdentifier
        self.cardIndexInReply = cardIndexInReply
    }

    /// Which card of which reply this is.
    var cardOfReply: ScreenReplyCardOfReply {
        ScreenReplyCardOfReply(replyIdentifier: replyIdentifier, cardIndexInReply: cardIndexInReply)
    }
}

nonisolated struct ScreenReplyCardOfReply: Hashable, Sendable {
    let replyIdentifier: UUID
    let cardIndexInReply: Int
}

// MARK: - Handing cards out

/// Used by `StreamingReplyPresenter` for one spoken reply: turns the reply's
/// whole cards into `.replyCardShownOnScreen` events. Once the reply is
/// stopped (Esc, an interruption, a fallback model starting over), nothing
/// more is shown.
@MainActor
final class ReplyCardScreenRevealer {
    private let companionEventBus: CompanionEventBus
    private let replyCardFileLocator: ReplyCardFileLocator
    private let replyIdentifier: UUID
    private(set) var hasStopped = false

    init(companionEventBus: CompanionEventBus, replyCardFileLocator: ReplyCardFileLocator, replyIdentifier: UUID) {
        self.companionEventBus = companionEventBus
        self.replyCardFileLocator = replyCardFileLocator
        self.replyIdentifier = replyIdentifier
    }

    /// A card of this reply, ready to be shown on screen.
    func screenReplyCard(for replyCard: ReplyCard, cardIndexInReply: Int) -> ScreenReplyCard {
        ScreenReplyCard(
            id: UUID(),
            replyCard: replyCard,
            fileLocator: replyCardFileLocator,
            replyIdentifier: replyIdentifier,
            cardIndexInReply: cardIndexInReply
        )
    }

    func reveal(_ screenReplyCards: [ScreenReplyCard]) {
        guard !hasStopped else { return }
        for screenReplyCard in screenReplyCards {
            companionEventBus.emit(.replyCardShownOnScreen(screenReplyCard))
        }
    }

    func stopRevealing() {
        hasStopped = true
    }
}

// MARK: - The open cards

/// The cards on screen, oldest first, with their window frames (screen
/// coordinates, y up, as AppKit's). Pure: the controller changes it, and the
/// windows follow it.
nonisolated struct ScreenCardStack: Equatable {

    /// A few cards at a time: a card is for a glance, and more would cover
    /// the work the user is doing.
    static let maximumOpenCards = 3

    struct OpenCard: Equatable, Identifiable {
        /// The card as shown now: a checklist carries the user's own ticks.
        var screenReplyCard: ScreenReplyCard
        var windowFrame: CGRect
        /// Past this the card's content scrolls (a share of its screen).
        let maximumWindowHeight: CGFloat
        /// The card as it came with the reply, before any tick of the user's.
        let arrivedReplyCard: ReplyCard

        init(screenReplyCard: ScreenReplyCard, windowFrame: CGRect, maximumWindowHeight: CGFloat) {
            self.screenReplyCard = screenReplyCard
            self.windowFrame = windowFrame
            self.maximumWindowHeight = maximumWindowHeight
            self.arrivedReplyCard = screenReplyCard.replyCard
        }

        var id: UUID { screenReplyCard.id }

        /// A checklist the user is working through: an item is ticked now
        /// that wasn't when the card came. Esc leaves it; only its X closes it.
        var isChecklistTheUserIsWorkingThrough: Bool {
            guard case let .checklist(checklistNow) = screenReplyCard.replyCard,
                  case let .checklist(arrivedChecklist) = arrivedReplyCard else { return false }
            return zip(checklistNow.items, arrivedChecklist.items).contains { itemNow, arrivedItem in
                itemNow.isDone && !arrivedItem.isDone
            }
        }
    }

    private(set) var openCards: [OpenCard] = []

    func openCard(withIdentifier cardIdentifier: UUID) -> OpenCard? {
        openCards.first { $0.id == cardIdentifier }
    }

    /// Opens a card (a card already open is left as it is) and returns the
    /// cards closed to keep within the cap, oldest first.
    @discardableResult
    mutating func open(_ screenReplyCard: ScreenReplyCard, windowFrame: CGRect, maximumWindowHeight: CGFloat) -> [UUID] {
        guard openCard(withIdentifier: screenReplyCard.id) == nil else { return [] }
        openCards.append(OpenCard(
            screenReplyCard: screenReplyCard,
            windowFrame: windowFrame,
            maximumWindowHeight: maximumWindowHeight
        ))
        var closedCardIdentifiers: [UUID] = []
        while openCards.count > Self.maximumOpenCards {
            closedCardIdentifiers.append(openCards.removeFirst().id)
        }
        return closedCardIdentifiers
    }

    /// The user dragged the card: it stays there until closed.
    mutating func moveCard(withIdentifier cardIdentifier: UUID, toOrigin windowOrigin: CGPoint) {
        guard let cardIndex = openCards.firstIndex(where: { $0.id == cardIdentifier }) else { return }
        openCards[cardIndex].windowFrame.origin = windowOrigin
    }

    /// The card's content changed height: its top edge and sides stay where
    /// they are, so it grows or shrinks downward, never past its tallest.
    mutating func resizeCard(withIdentifier cardIdentifier: UUID, toHeight preferredWindowHeight: CGFloat) {
        guard let cardIndex = openCards.firstIndex(where: { $0.id == cardIdentifier }) else { return }
        let openCard = openCards[cardIndex]
        let windowHeight = min(preferredWindowHeight, openCard.maximumWindowHeight)
        openCards[cardIndex].windowFrame = CGRect(
            x: openCard.windowFrame.minX,
            y: openCard.windowFrame.maxY - windowHeight,
            width: openCard.windowFrame.width,
            height: windowHeight
        )
    }

    /// The user ticked or unticked a checklist item. The tick stays on this
    /// card on screen; the chat keeps the reply as the Elf wrote it.
    mutating func toggleChecklistItem(atIndex itemIndex: Int, inCardWithIdentifier cardIdentifier: UUID) {
        guard let cardIndex = openCards.firstIndex(where: { $0.id == cardIdentifier }),
              case let .checklist(checklist) = openCards[cardIndex].screenReplyCard.replyCard else { return }
        openCards[cardIndex].screenReplyCard.replyCard = .checklist(checklist.togglingItem(atIndex: itemIndex))
    }

    mutating func closeCard(withIdentifier cardIdentifier: UUID) {
        openCards.removeAll { $0.id == cardIdentifier }
    }

    mutating func closeAllCards() {
        openCards.removeAll()
    }

    /// Esc closes every card except a checklist the user is working
    /// through (`isChecklistTheUserIsWorkingThrough`), which stays until its X.
    mutating func closeCardsOnEscape() {
        openCards.removeAll { !$0.isChecklistTheUserIsWorkingThrough }
    }

    /// Whether Esc would close any card now: only then is Esc watched for
    /// the cards' sake.
    var hasCardsEscapeCloses: Bool {
        openCards.contains { !$0.isChecklistTheUserIsWorkingThrough }
    }
}

// MARK: - Where a card opens

/// The screen a new card opens on (the one under the mouse, where the user
/// is looking) and the windows already on it that a card shouldn't cover:
/// the notepad and the other cards.
nonisolated struct ScreenCardPlacementEnvironment: Equatable {
    let visibleScreenFrame: CGRect
    let otherOccupiedWindowFrames: [CGRect]
}

nonisolated enum ScreenCardPlacement {

    /// Space between a card and the screen's edges, and between cards.
    static let screenEdgeInset: CGFloat = 24
    /// A card's content scrolls once the card would cover more than this
    /// much of its screen's height (as the notepad's does).
    static let maximumShareOfScreenHeight: CGFloat = 0.7

    /// Where a new card opens: along the screen's right edge, from the top,
    /// in the first spot that covers neither the notepad nor another card;
    /// the next column to the left when the right one is full; and when no
    /// spot is free, at the top right a little lower for each card already
    /// open, so it never opens exactly on top of one. Always inside the
    /// screen's usable area.
    static func initialWindowFrame(
        windowSize: CGSize,
        visibleScreenFrame: CGRect,
        occupiedWindowFrames: [CGRect],
        screenEdgeInset: CGFloat
    ) -> CGRect {
        let maximumWindowHeight = max(visibleScreenFrame.height - 2 * screenEdgeInset, 1)
        let windowHeight = min(windowSize.height, maximumWindowHeight)
        let windowWidth = min(windowSize.width, max(visibleScreenFrame.width - 2 * screenEdgeInset, 1))
        let occupiedFramesOnThisScreen = occupiedWindowFrames.filter { $0.intersects(visibleScreenFrame) }
        let topMostWindowTop = visibleScreenFrame.maxY - screenEdgeInset
        let lowestWindowBottom = visibleScreenFrame.minY + screenEdgeInset

        var columnLeft = visibleScreenFrame.maxX - screenEdgeInset - windowWidth
        while columnLeft >= visibleScreenFrame.minX + screenEdgeInset {
            // Candidate tops: the top of the screen, and just under each
            // window already there, highest first.
            let candidateTops = ([topMostWindowTop] + occupiedFramesOnThisScreen.map { $0.minY - screenEdgeInset })
                .filter { $0 <= topMostWindowTop }
                .sorted(by: >)
            for candidateTop in candidateTops where candidateTop - windowHeight >= lowestWindowBottom {
                let candidateFrame = CGRect(x: columnLeft, y: candidateTop - windowHeight, width: windowWidth, height: windowHeight)
                let coversAnotherWindow = occupiedFramesOnThisScreen.contains {
                    $0.insetBy(dx: -1, dy: -1).intersects(candidateFrame)
                }
                if !coversAnotherWindow { return candidateFrame }
            }
            columnLeft -= windowWidth + screenEdgeInset
        }

        let cascadeStep = screenEdgeInset * CGFloat(occupiedFramesOnThisScreen.count)
        let cascadedTop = max(topMostWindowTop - cascadeStep, lowestWindowBottom + windowHeight)
        let cascadedLeft = max(
            visibleScreenFrame.maxX - screenEdgeInset - windowWidth - cascadeStep,
            visibleScreenFrame.minX + screenEdgeInset
        )
        return CGRect(x: cascadedLeft, y: cascadedTop - windowHeight, width: windowWidth, height: windowHeight)
    }
}

// MARK: - Driven by events

/// Applies CompanionEventBus events to the cards on screen: a card shown on
/// screen opens; Esc (`.allGuidanceDismissed`, or
/// `.screenCardsDismissedOnEscape` when cards were all it had to stop)
/// closes every card but a checklist the user is ticking; while
/// the screen agent runs (`.computerUseRunStarted` to
/// `.computerUseRunFinished`) the cards are hidden, kept as they are, so
/// they're never in its way. Nothing else closes or moves a card except the
/// user (its close button, dragging it). Turns starting and finishing leave
/// cards alone.
@MainActor
final class ScreenCardsController: ObservableObject {
    @Published private(set) var cardStack = ScreenCardStack()
    /// True while the screen agent works: every card's window is out of
    /// sight (the stack is kept) and comes back when the run ends.
    @Published private(set) var areCardsHiddenForScreenWork = false

    /// The screen under the mouse and the windows on it, or nil with no
    /// screen (the card isn't shown).
    private let placementEnvironment: () -> ScreenCardPlacementEnvironment?
    /// The card's window size before it is laid out; the window then takes
    /// its content's height, growing from its top edge.
    private let estimatedWindowSize: (ScreenReplyCard) -> CGSize
    private var eventSubscription: AnyCancellable?
    /// Every card of a reply that has opened: a reply started over by a
    /// fallback model hands the same cards out again, and they don't reopen.
    private var openedCardsOfReplies: Set<ScreenReplyCardOfReply> = []

    init(
        placementEnvironment: @escaping () -> ScreenCardPlacementEnvironment?,
        estimatedWindowSize: @escaping (ScreenReplyCard) -> CGSize
    ) {
        self.placementEnvironment = placementEnvironment
        self.estimatedWindowSize = estimatedWindowSize
    }

    var hasOpenCards: Bool { !cardStack.openCards.isEmpty }

    /// Whether a card shown now would open: false with no screen to put it
    /// on, and then a spoken reply says its card is in the chat.
    var canOpenCards: Bool { placementEnvironment() != nil }

    func startListening(to companionEventBus: CompanionEventBus) {
        eventSubscription = companionEventBus.events.sink { [weak self] companionEvent in
            switch companionEvent {
            case let .replyCardShownOnScreen(screenReplyCard):
                self?.openCard(screenReplyCard)
            case .allGuidanceDismissed, .screenCardsDismissedOnEscape:
                self?.closeCardsOnEscape()
            case .computerUseRunStarted:
                self?.areCardsHiddenForScreenWork = true
            case .computerUseRunFinished:
                self?.areCardsHiddenForScreenWork = false
            default:
                break
            }
        }
    }

    private func openCard(_ screenReplyCard: ScreenReplyCard) {
        guard cardStack.openCard(withIdentifier: screenReplyCard.id) == nil,
              !openedCardsOfReplies.contains(screenReplyCard.cardOfReply),
              let placementEnvironment = placementEnvironment() else { return }
        openedCardsOfReplies.insert(screenReplyCard.cardOfReply)
        let visibleScreenFrame = placementEnvironment.visibleScreenFrame
        let maximumWindowHeight = visibleScreenFrame.height * ScreenCardPlacement.maximumShareOfScreenHeight
        let estimatedSize = estimatedWindowSize(screenReplyCard)
        // With the stack full, the oldest card closes for this one: its
        // place is free.
        let cardsStayingOpen = cardStack.openCards.suffix(ScreenCardStack.maximumOpenCards - 1)
        let windowFrame = ScreenCardPlacement.initialWindowFrame(
            windowSize: CGSize(width: estimatedSize.width, height: min(estimatedSize.height, maximumWindowHeight)),
            visibleScreenFrame: visibleScreenFrame,
            occupiedWindowFrames: placementEnvironment.otherOccupiedWindowFrames + cardsStayingOpen.map(\.windowFrame),
            screenEdgeInset: ScreenCardPlacement.screenEdgeInset
        )
        cardStack.open(screenReplyCard, windowFrame: windowFrame, maximumWindowHeight: maximumWindowHeight)
    }

    func moveCard(withIdentifier cardIdentifier: UUID, toOrigin windowOrigin: CGPoint) {
        cardStack.moveCard(withIdentifier: cardIdentifier, toOrigin: windowOrigin)
    }

    func resizeCard(withIdentifier cardIdentifier: UUID, toHeight preferredWindowHeight: CGFloat) {
        cardStack.resizeCard(withIdentifier: cardIdentifier, toHeight: preferredWindowHeight)
    }

    func toggleChecklistItem(atIndex itemIndex: Int, inCardWithIdentifier cardIdentifier: UUID) {
        cardStack.toggleChecklistItem(atIndex: itemIndex, inCardWithIdentifier: cardIdentifier)
    }

    func closeCard(withIdentifier cardIdentifier: UUID) {
        cardStack.closeCard(withIdentifier: cardIdentifier)
    }

    func closeAllCards() {
        cardStack.closeAllCards()
    }

    func closeCardsOnEscape() {
        cardStack.closeCardsOnEscape()
    }
}
