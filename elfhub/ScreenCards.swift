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
//  This file has no AppKit windows: which cards a reply puts on screen
//  (`ScreenReplyCardFinder`), the presenter's helper that hands them out in
//  time with speech (`ReplyCardScreenRevealer`), the open cards and their
//  frames (`ScreenCardStack`), where a new one opens (`ScreenCardPlacement`),
//  and the controller that applies CompanionEventBus events to them
//  (`ScreenCardsController`). The windows are in ScreenCardPanelManager.swift.
//  Like the overlay, the cards are driven only by events, never by
//  CompanionManager's state.
//

import Combine
import CoreGraphics
import Foundation

/// A card on its way to the screen: the card, a name of its own, and where
/// its files may be found (the speaking Elf's folder; the chat's attachments
/// once chats keep them), for a picture card.
nonisolated struct ScreenReplyCard: Equatable, Sendable, Identifiable {
    let id: UUID
    let replyCard: ReplyCard
    let fileLocator: ReplyCardFileLocator
}

// MARK: - Which cards go on screen

nonisolated enum ScreenReplyCardFinder {

    struct FoundCard: Equatable, Sendable {
        /// The segment's name in the reply ("card@3"): stays the same while
        /// the reply streams, so each card is handed out once.
        let segmentIdentifier: String
        let replyCard: ReplyCard
    }

    /// The reply's whole cards of the kinds shown on screen, in order. A card
    /// still streaming, malformed or over a limit is never one: it shows only
    /// in the chat, as text.
    static func cardsShownOnScreen(inReplyMarkdown replyMarkdown: String) -> [FoundCard] {
        ReplyCardParser.identifiedSegments(fromReplyMarkdown: replyMarkdown).compactMap { identifiedSegment in
            guard case let .card(replyCard) = identifiedSegment.segment, replyCard.kind.isShownOnScreen else { return nil }
            return FoundCard(segmentIdentifier: identifiedSegment.id, replyCard: replyCard)
        }
    }
}

/// Used by `StreamingReplyPresenter` for one spoken reply: finds each card
/// that has just become whole and turns it into a `.replyCardShownOnScreen`
/// event. Once the reply is stopped (Esc, an interruption, a fallback model
/// starting over), nothing more is shown, even from sentences whose start
/// actions run as speech is cut off.
@MainActor
final class ReplyCardScreenRevealer {
    private let companionEventBus: CompanionEventBus
    private let replyCardFileLocator: ReplyCardFileLocator
    private var handedOutSegmentIdentifiers: Set<String> = []
    private(set) var hasStopped = false

    init(companionEventBus: CompanionEventBus, replyCardFileLocator: ReplyCardFileLocator) {
        self.companionEventBus = companionEventBus
        self.replyCardFileLocator = replyCardFileLocator
    }

    /// The cards in the reply so far that are whole and haven't been handed
    /// out yet. Each card is handed out once.
    func takeNewlyCompletedCards(inReplyMarkdown replyMarkdown: String) -> [ScreenReplyCard] {
        guard !hasStopped else { return [] }
        var newlyCompletedCards: [ScreenReplyCard] = []
        for foundCard in ScreenReplyCardFinder.cardsShownOnScreen(inReplyMarkdown: replyMarkdown)
        where !handedOutSegmentIdentifiers.contains(foundCard.segmentIdentifier) {
            handedOutSegmentIdentifiers.insert(foundCard.segmentIdentifier)
            newlyCompletedCards.append(ScreenReplyCard(
                id: UUID(),
                replyCard: foundCard.replyCard,
                fileLocator: replyCardFileLocator
            ))
        }
        return newlyCompletedCards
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

        var id: UUID { screenReplyCard.id }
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
        let shownCard = openCards[cardIndex].screenReplyCard
        openCards[cardIndex].screenReplyCard = ScreenReplyCard(
            id: shownCard.id,
            replyCard: .checklist(checklist.togglingItem(atIndex: itemIndex)),
            fileLocator: shownCard.fileLocator
        )
    }

    mutating func closeCard(withIdentifier cardIdentifier: UUID) {
        openCards.removeAll { $0.id == cardIdentifier }
    }

    mutating func closeAllCards() {
        openCards.removeAll()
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
/// screen opens; Esc (`.allGuidanceDismissed`) closes every card. Nothing
/// else closes or moves a card except the user (its close button, dragging
/// it). Turns starting and finishing leave cards alone.
@MainActor
final class ScreenCardsController: ObservableObject {
    @Published private(set) var cardStack = ScreenCardStack()

    /// The screen under the mouse and the windows on it, or nil with no
    /// screen (the card isn't shown).
    private let placementEnvironment: () -> ScreenCardPlacementEnvironment?
    /// The card's window size before it is laid out; the window then takes
    /// its content's height, growing from its top edge.
    private let estimatedWindowSize: (ScreenReplyCard) -> CGSize
    private var eventSubscription: AnyCancellable?

    init(
        placementEnvironment: @escaping () -> ScreenCardPlacementEnvironment?,
        estimatedWindowSize: @escaping (ScreenReplyCard) -> CGSize
    ) {
        self.placementEnvironment = placementEnvironment
        self.estimatedWindowSize = estimatedWindowSize
    }

    var hasOpenCards: Bool { !cardStack.openCards.isEmpty }

    func startListening(to companionEventBus: CompanionEventBus) {
        eventSubscription = companionEventBus.events.sink { [weak self] companionEvent in
            switch companionEvent {
            case let .replyCardShownOnScreen(screenReplyCard):
                self?.openCard(screenReplyCard)
            case .allGuidanceDismissed:
                self?.closeAllCards()
            default:
                break
            }
        }
    }

    private func openCard(_ screenReplyCard: ScreenReplyCard) {
        guard cardStack.openCard(withIdentifier: screenReplyCard.id) == nil,
              let placementEnvironment = placementEnvironment() else { return }
        let visibleScreenFrame = placementEnvironment.visibleScreenFrame
        let maximumWindowHeight = visibleScreenFrame.height * ScreenCardPlacement.maximumShareOfScreenHeight
        let estimatedSize = estimatedWindowSize(screenReplyCard)
        let windowFrame = ScreenCardPlacement.initialWindowFrame(
            windowSize: CGSize(width: estimatedSize.width, height: min(estimatedSize.height, maximumWindowHeight)),
            visibleScreenFrame: visibleScreenFrame,
            occupiedWindowFrames: placementEnvironment.otherOccupiedWindowFrames + cardStack.openCards.map(\.windowFrame),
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
}
