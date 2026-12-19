//
//  ScreenCardTests.swift
//  elfhubTests
//
//  Cards on screen (S4): a checklist, table, chart or picture from a spoken
//  reply opens as a floating card that stays where the user dragged it until
//  they close it or press Esc, at most a few at a time (the oldest closes
//  first). Cards are driven only by CompanionEventBus events. A picture comes
//  only from a file the Elf may reach, never from the web.
//

import AppKit
import Combine
import Foundation
import ImageIO
import Testing
@testable import elfhub

// MARK: - Helpers

private enum ScreenCardSamples {
    static let checklistCard = ReplyCard.checklist(ReplyCardChecklist(
        title: "Packing",
        items: [
            ReplyCardChecklistItem(text: "Passport", isDone: true),
            ReplyCardChecklistItem(text: "Charger", isDone: false),
            ReplyCardChecklistItem(text: "Tickets", isDone: false),
        ]
    ))
    static let tableCard = ReplyCard.table(ReplyCardTable(title: "Plans", columns: ["Plan", "Price"], rows: [["Basic", 4]]))

    static func screenReplyCard(_ replyCard: ReplyCard = checklistCard) -> ScreenReplyCard {
        ScreenReplyCard(id: UUID(), replyCard: replyCard, fileLocator: .none)
    }

    static let laptopScreen = CGRect(x: 0, y: 0, width: 1440, height: 875)
    static let displayToTheRight = CGRect(x: 1440, y: 0, width: 1920, height: 1055)
}

// MARK: - The cards' own model

struct ScreenCardStackTests {

    @Test func aDraggedCardStaysWhereItWasDraggedUntilClosed() throws {
        var cardStack = ScreenCardStack()
        let draggedCard = ScreenCardSamples.screenReplyCard()
        cardStack.open(draggedCard, windowFrame: CGRect(x: 1000, y: 500, width: 420, height: 300), maximumWindowHeight: 600)
        cardStack.moveCard(withIdentifier: draggedCard.id, toOrigin: CGPoint(x: 200, y: 150))

        // Other cards come and go, its content grows, a checklist item is ticked:
        // it stays where the user put it (it grows from its top edge).
        let otherCard = ScreenCardSamples.screenReplyCard(ScreenCardSamples.tableCard)
        cardStack.open(otherCard, windowFrame: CGRect(x: 1000, y: 100, width: 420, height: 200), maximumWindowHeight: 600)
        cardStack.closeCard(withIdentifier: otherCard.id)
        cardStack.resizeCard(withIdentifier: draggedCard.id, toHeight: 340)
        cardStack.toggleChecklistItem(atIndex: 1, inCardWithIdentifier: draggedCard.id)

        let openCard = try #require(cardStack.openCard(withIdentifier: draggedCard.id))
        #expect(openCard.windowFrame == CGRect(x: 200, y: 110, width: 420, height: 340))

        cardStack.closeCard(withIdentifier: draggedCard.id)
        #expect(cardStack.openCards.isEmpty)
    }

    @Test func aCardNeverGrowsPastItsTallestHeight() throws {
        var cardStack = ScreenCardStack()
        let card = ScreenCardSamples.screenReplyCard()
        cardStack.open(card, windowFrame: CGRect(x: 0, y: 500, width: 420, height: 100), maximumWindowHeight: 300)
        cardStack.resizeCard(withIdentifier: card.id, toHeight: 900)
        #expect(try #require(cardStack.openCard(withIdentifier: card.id)).windowFrame.height == 300)
    }

    @Test func openingPastTheCapClosesTheOldestFirst() {
        var cardStack = ScreenCardStack()
        let openedCards = (0..<(ScreenCardStack.maximumOpenCards + 2)).map { _ in ScreenCardSamples.screenReplyCard() }
        var closedToMakeRoom: [UUID] = []
        for openedCard in openedCards {
            closedToMakeRoom += cardStack.open(openedCard, windowFrame: .zero, maximumWindowHeight: 600)
        }
        #expect(cardStack.openCards.count == ScreenCardStack.maximumOpenCards)
        #expect(closedToMakeRoom == [openedCards[0].id, openedCards[1].id])
        #expect(cardStack.openCards.map(\.id) == openedCards.suffix(ScreenCardStack.maximumOpenCards).map(\.id))
    }

    @Test func theCapIsAFewCards() {
        #expect(ScreenCardStack.maximumOpenCards == 3)
    }

    @Test func closeAllClosesEveryCard() {
        var cardStack = ScreenCardStack()
        cardStack.open(ScreenCardSamples.screenReplyCard(), windowFrame: .zero, maximumWindowHeight: 600)
        cardStack.open(ScreenCardSamples.screenReplyCard(ScreenCardSamples.tableCard), windowFrame: .zero, maximumWindowHeight: 600)
        cardStack.closeAllCards()
        #expect(cardStack.openCards.isEmpty)
    }

    @Test func tickingAChecklistItemFlipsOnlyThatItemAndOnlyOnThisCard() throws {
        var cardStack = ScreenCardStack()
        let card = ScreenCardSamples.screenReplyCard()
        cardStack.open(card, windowFrame: .zero, maximumWindowHeight: 600)
        cardStack.toggleChecklistItem(atIndex: 1, inCardWithIdentifier: card.id)
        cardStack.toggleChecklistItem(atIndex: 0, inCardWithIdentifier: card.id)
        cardStack.toggleChecklistItem(atIndex: 9, inCardWithIdentifier: card.id)

        let openCard = try #require(cardStack.openCard(withIdentifier: card.id))
        guard case let .checklist(tickedChecklist) = openCard.screenReplyCard.replyCard else {
            Issue.record("the card stopped being a checklist")
            return
        }
        #expect(tickedChecklist.items.map(\.isDone) == [false, true, false])
        #expect(tickedChecklist.items.map(\.text) == ["Passport", "Charger", "Tickets"])
        // The card that came with the reply is untouched: ticks stay on screen.
        guard case let .checklist(originalChecklist) = card.replyCard else { return }
        #expect(originalChecklist.items.map(\.isDone) == [true, false, false])
    }

    @Test func ticksApplyOnlyToChecklists() throws {
        var cardStack = ScreenCardStack()
        let tableCard = ScreenCardSamples.screenReplyCard(ScreenCardSamples.tableCard)
        cardStack.open(tableCard, windowFrame: .zero, maximumWindowHeight: 600)
        cardStack.toggleChecklistItem(atIndex: 0, inCardWithIdentifier: tableCard.id)
        #expect(try #require(cardStack.openCard(withIdentifier: tableCard.id)).screenReplyCard == tableCard)
    }

    @Test func aTickedChecklistWritesBackAsAChecklistCard() throws {
        let checklist = ReplyCardChecklist(title: nil, items: [ReplyCardChecklistItem(id: "a", text: "One", isDone: false)])
        let tickedChecklist = checklist.togglingItem(atIndex: 0)
        #expect(tickedChecklist.items == [ReplyCardChecklistItem(id: "a", text: "One", isDone: true)])
        let writtenBlock = try ReplyCardWriter.fencedMarkdown(for: .checklist(tickedChecklist))
        #expect(ReplyCardParser.segments(fromReplyMarkdown: writtenBlock) == [.card(.checklist(tickedChecklist))])
    }
}

// MARK: - Where a card opens

struct ScreenCardPlacementTests {

    private let cardSize = CGSize(width: 420, height: 300)

    @Test func theFirstCardOpensAtTheTopRightOfTheScreenItIsShownOn() {
        let windowFrame = ScreenCardPlacement.initialWindowFrame(
            windowSize: cardSize,
            visibleScreenFrame: ScreenCardSamples.laptopScreen,
            occupiedWindowFrames: [],
            screenEdgeInset: 24
        )
        #expect(windowFrame == CGRect(x: 1440 - 420 - 24, y: 875 - 24 - 300, width: 420, height: 300))
    }

    @Test func aNewCardNeverOpensOnTopOfTheNotepadOrAnotherCard() {
        let notepadFrame = CGRect(x: 1440 - 380 - 24, y: 875 - 24 - 200, width: 380, height: 200)
        let firstCardFrame = ScreenCardPlacement.initialWindowFrame(
            windowSize: cardSize,
            visibleScreenFrame: ScreenCardSamples.laptopScreen,
            occupiedWindowFrames: [notepadFrame],
            screenEdgeInset: 24
        )
        #expect(!firstCardFrame.intersects(notepadFrame))
        #expect(ScreenCardSamples.laptopScreen.contains(firstCardFrame))

        let secondCardFrame = ScreenCardPlacement.initialWindowFrame(
            windowSize: cardSize,
            visibleScreenFrame: ScreenCardSamples.laptopScreen,
            occupiedWindowFrames: [notepadFrame, firstCardFrame],
            screenEdgeInset: 24
        )
        #expect(!secondCardFrame.intersects(notepadFrame))
        #expect(!secondCardFrame.intersects(firstCardFrame))
        #expect(ScreenCardSamples.laptopScreen.contains(secondCardFrame))
    }

    @Test func aCardOpensOnTheDisplayItIsShownOnAndStaysInsideIt() {
        let windowFrame = ScreenCardPlacement.initialWindowFrame(
            windowSize: cardSize,
            visibleScreenFrame: ScreenCardSamples.displayToTheRight,
            occupiedWindowFrames: [CGRect(x: 1000, y: 500, width: 420, height: 300)],
            screenEdgeInset: 24
        )
        #expect(ScreenCardSamples.displayToTheRight.contains(windowFrame))
        let rightColumnLeft: CGFloat = 1440 + 1920 - 420 - 24
        #expect(windowFrame.minX == rightColumnLeft)
    }

    @Test func whenNoRoomIsLeftTheCardStillOpensInsideTheScreen() {
        let fullScreenWindow = ScreenCardSamples.laptopScreen
        let windowFrame = ScreenCardPlacement.initialWindowFrame(
            windowSize: cardSize,
            visibleScreenFrame: ScreenCardSamples.laptopScreen,
            occupiedWindowFrames: [fullScreenWindow],
            screenEdgeInset: 24
        )
        #expect(ScreenCardSamples.laptopScreen.contains(windowFrame))
    }

    @Test func aCardTallerThanTheScreenIsHeldToItsTallestHeight() {
        let windowFrame = ScreenCardPlacement.initialWindowFrame(
            windowSize: CGSize(width: 420, height: 5000),
            visibleScreenFrame: ScreenCardSamples.laptopScreen,
            occupiedWindowFrames: [],
            screenEdgeInset: 24
        )
        #expect(ScreenCardSamples.laptopScreen.contains(windowFrame))
    }
}

// MARK: - Driven by events

@MainActor
struct ScreenCardsControllerTests {

    private func makeController() -> (controller: ScreenCardsController, companionEventBus: CompanionEventBus) {
        let companionEventBus = CompanionEventBus()
        let controller = ScreenCardsController(
            placementEnvironment: {
                ScreenCardPlacementEnvironment(visibleScreenFrame: ScreenCardSamples.laptopScreen, otherOccupiedWindowFrames: [])
            },
            estimatedWindowSize: { _ in CGSize(width: 420, height: 200) }
        )
        controller.startListening(to: companionEventBus)
        return (controller, companionEventBus)
    }

    @Test func aCardShownOnScreenEventOpensACard() {
        let (controller, companionEventBus) = makeController()
        let shownCard = ScreenCardSamples.screenReplyCard()
        companionEventBus.emit(.replyCardShownOnScreen(shownCard))
        #expect(controller.cardStack.openCards.map(\.id) == [shownCard.id])
        #expect(ScreenCardSamples.laptopScreen.contains(controller.cardStack.openCards[0].windowFrame))
    }

    @Test func escClosesEveryCard() {
        let (controller, companionEventBus) = makeController()
        companionEventBus.emit(.replyCardShownOnScreen(ScreenCardSamples.screenReplyCard()))
        companionEventBus.emit(.replyCardShownOnScreen(ScreenCardSamples.screenReplyCard(ScreenCardSamples.tableCard)))
        companionEventBus.emit(.allGuidanceDismissed)
        #expect(controller.cardStack.openCards.isEmpty)
        #expect(!controller.hasOpenCards)
    }

    @Test func turnsComingAndGoingLeaveCardsWhereTheyAre() throws {
        let (controller, companionEventBus) = makeController()
        let shownCard = ScreenCardSamples.screenReplyCard()
        companionEventBus.emit(.replyCardShownOnScreen(shownCard))
        controller.moveCard(withIdentifier: shownCard.id, toOrigin: CGPoint(x: 40, y: 60))
        companionEventBus.emit(.turnFinished)
        companionEventBus.emit(.speechFinished)
        companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: nil))
        companionEventBus.emit(.notepadOpened(title: "Notes"))
        let openCard = try #require(controller.cardStack.openCard(withIdentifier: shownCard.id))
        #expect(openCard.windowFrame.origin == CGPoint(x: 40, y: 60))
    }

    @Test func theCapHoldsWhenEventsKeepComing() {
        let (controller, companionEventBus) = makeController()
        let shownCards = (0..<5).map { _ in ScreenCardSamples.screenReplyCard() }
        for shownCard in shownCards {
            companionEventBus.emit(.replyCardShownOnScreen(shownCard))
        }
        #expect(controller.cardStack.openCards.map(\.id) == shownCards.suffix(ScreenCardStack.maximumOpenCards).map(\.id))
    }

    /// A fallback model starting the reply over hands its cards out again:
    /// a card of that reply already shown (by its place in the reply) never
    /// opens a second time, even after the user closed it.
    @Test func aCardOfTheSameReplyAlreadyShownNeverOpensAgain() {
        let (controller, companionEventBus) = makeController()
        let replyIdentifier = UUID()
        func cardOfTheReply(atIndex cardIndexInReply: Int) -> ScreenReplyCard {
            ScreenReplyCard(
                id: UUID(),
                replyCard: ScreenCardSamples.checklistCard,
                fileLocator: .none,
                replyIdentifier: replyIdentifier,
                cardIndexInReply: cardIndexInReply
            )
        }
        let firstShowing = cardOfTheReply(atIndex: 0)
        companionEventBus.emit(.replyCardShownOnScreen(firstShowing))
        companionEventBus.emit(.replyCardShownOnScreen(cardOfTheReply(atIndex: 0)))
        #expect(controller.cardStack.openCards.map(\.id) == [firstShowing.id])

        controller.closeCard(withIdentifier: firstShowing.id)
        companionEventBus.emit(.replyCardShownOnScreen(cardOfTheReply(atIndex: 0)))
        #expect(controller.cardStack.openCards.isEmpty)

        let nextCardOfTheReply = cardOfTheReply(atIndex: 1)
        companionEventBus.emit(.replyCardShownOnScreen(nextCardOfTheReply))
        #expect(controller.cardStack.openCards.map(\.id) == [nextCardOfTheReply.id])
    }

    /// With the stack full, the oldest card closes for the new one, so the
    /// new one may open where the oldest was.
    @Test func aNewCardMayTakeThePlaceOfTheCardItCloses() throws {
        let (controller, companionEventBus) = makeController()
        let shownCards = (0..<(ScreenCardStack.maximumOpenCards + 1)).map { _ in ScreenCardSamples.screenReplyCard() }
        for shownCard in shownCards.prefix(ScreenCardStack.maximumOpenCards) {
            companionEventBus.emit(.replyCardShownOnScreen(shownCard))
        }
        let oldestCardFrame = try #require(controller.cardStack.openCard(withIdentifier: shownCards[0].id)).windowFrame
        companionEventBus.emit(.replyCardShownOnScreen(shownCards[ScreenCardStack.maximumOpenCards]))
        let newestCardFrame = try #require(controller.cardStack.openCard(withIdentifier: shownCards[ScreenCardStack.maximumOpenCards].id)).windowFrame
        #expect(newestCardFrame == oldestCardFrame)
    }

    @Test func theSameCardShownTwiceOpensOnce() {
        let (controller, companionEventBus) = makeController()
        let shownCard = ScreenCardSamples.screenReplyCard()
        companionEventBus.emit(.replyCardShownOnScreen(shownCard))
        companionEventBus.emit(.replyCardShownOnScreen(shownCard))
        #expect(controller.cardStack.openCards.count == 1)
    }

    @Test func theCloseButtonClosesOnlyItsCard() {
        let (controller, companionEventBus) = makeController()
        let firstCard = ScreenCardSamples.screenReplyCard()
        let secondCard = ScreenCardSamples.screenReplyCard(ScreenCardSamples.tableCard)
        companionEventBus.emit(.replyCardShownOnScreen(firstCard))
        companionEventBus.emit(.replyCardShownOnScreen(secondCard))
        controller.closeCard(withIdentifier: firstCard.id)
        #expect(controller.cardStack.openCards.map(\.id) == [secondCard.id])
    }

    /// While the screen agent works, the cards step aside (so they're not
    /// in its way) and come back where they were when it's done.
    @Test func cardsStepAsideWhileTheScreenAgentWorksAndComeBackAfter() throws {
        let (controller, companionEventBus) = makeController()
        let shownCard = ScreenCardSamples.screenReplyCard()
        companionEventBus.emit(.replyCardShownOnScreen(shownCard))
        controller.moveCard(withIdentifier: shownCard.id, toOrigin: CGPoint(x: 40, y: 60))
        #expect(!controller.areCardsHiddenForScreenWork)

        companionEventBus.emit(.computerUseRunStarted)
        #expect(controller.areCardsHiddenForScreenWork)
        // A card shown meanwhile joins the others, out of sight too.
        let cardShownDuringTheRun = ScreenCardSamples.screenReplyCard(ScreenCardSamples.tableCard)
        companionEventBus.emit(.replyCardShownOnScreen(cardShownDuringTheRun))
        #expect(controller.cardStack.openCards.map(\.id) == [shownCard.id, cardShownDuringTheRun.id])

        companionEventBus.emit(.computerUseRunFinished)
        #expect(!controller.areCardsHiddenForScreenWork)
        #expect(try #require(controller.cardStack.openCard(withIdentifier: shownCard.id)).windowFrame.origin == CGPoint(x: 40, y: 60))
    }

    @Test func withNoScreenNothingOpens() {
        let companionEventBus = CompanionEventBus()
        let controller = ScreenCardsController(placementEnvironment: { nil }, estimatedWindowSize: { _ in .zero })
        controller.startListening(to: companionEventBus)
        companionEventBus.emit(.replyCardShownOnScreen(ScreenCardSamples.screenReplyCard()))
        #expect(controller.cardStack.openCards.isEmpty)
    }

    /// Esc closes the cards, except a checklist the user is working
    /// through (they ticked an item on it): that one stays until its X.
    @Test func escLeavesAChecklistTheUserIsTickingAndClosesTheRest() {
        let (controller, companionEventBus) = makeController()
        let tickedChecklist = ScreenCardSamples.screenReplyCard()
        let untouchedChecklist = ScreenCardSamples.screenReplyCard()
        let tableCard = ScreenCardSamples.screenReplyCard(ScreenCardSamples.tableCard)
        for shownCard in [tickedChecklist, untouchedChecklist, tableCard] {
            companionEventBus.emit(.replyCardShownOnScreen(shownCard))
        }
        controller.toggleChecklistItem(atIndex: 1, inCardWithIdentifier: tickedChecklist.id)
        #expect(controller.cardStack.hasCardsEscapeCloses)

        companionEventBus.emit(.allGuidanceDismissed)
        #expect(controller.cardStack.openCards.map(\.id) == [tickedChecklist.id])
        // Nothing left for Esc to close: Esc isn't watched for it.
        #expect(!controller.cardStack.hasCardsEscapeCloses)

        // Esc when only cards were on screen does the same.
        let laterTable = ScreenCardSamples.screenReplyCard(ScreenCardSamples.tableCard)
        companionEventBus.emit(.replyCardShownOnScreen(laterTable))
        companionEventBus.emit(.screenCardsDismissedOnEscape)
        #expect(controller.cardStack.openCards.map(\.id) == [tickedChecklist.id])

        controller.closeCard(withIdentifier: tickedChecklist.id)
        #expect(controller.cardStack.openCards.isEmpty)
    }

    /// A tick the checklist came with, or one the user took back, isn't
    /// the user working through it.
    @Test func onlyTheUsersOwnTicksKeepAChecklistThroughEsc() {
        let (controller, companionEventBus) = makeController()
        let checklistCard = ScreenCardSamples.screenReplyCard()
        companionEventBus.emit(.replyCardShownOnScreen(checklistCard))
        // "Passport" came ticked; the user unticks it and ticks it again.
        controller.toggleChecklistItem(atIndex: 0, inCardWithIdentifier: checklistCard.id)
        controller.toggleChecklistItem(atIndex: 0, inCardWithIdentifier: checklistCard.id)
        // "Charger" is ticked and unticked.
        controller.toggleChecklistItem(atIndex: 1, inCardWithIdentifier: checklistCard.id)
        controller.toggleChecklistItem(atIndex: 1, inCardWithIdentifier: checklistCard.id)
        companionEventBus.emit(.allGuidanceDismissed)
        #expect(controller.cardStack.openCards.isEmpty)
    }

    /// When cards are the only reason Esc is watched, Esc closes just the
    /// cards; with anything else going on it stops everything, as always.
    @Test func escWithOnlyCardsOnScreenClosesOnlyTheCards() {
        #expect(CompanionManager.escapeResponse(
            hasVisibleGuidance: false,
            voiceState: .idle,
            isChatReplyStreaming: false,
            hasScreenCardsEscapeCloses: true
        ) == .closeScreenCardsOnly)
        #expect(CompanionManager.escapeResponse(
            hasVisibleGuidance: false,
            voiceState: .responding,
            isChatReplyStreaming: false,
            hasScreenCardsEscapeCloses: true
        ) == .stopEverything)
        #expect(CompanionManager.escapeResponse(
            hasVisibleGuidance: true,
            voiceState: .idle,
            isChatReplyStreaming: false,
            hasScreenCardsEscapeCloses: false
        ) == .stopEverything)
        #expect(CompanionManager.escapeResponse(
            hasVisibleGuidance: false,
            voiceState: .idle,
            isChatReplyStreaming: true,
            hasScreenCardsEscapeCloses: true
        ) == .stopEverything)
        #expect(CompanionManager.escapeResponse(
            hasVisibleGuidance: false,
            voiceState: .idle,
            isChatReplyStreaming: false,
            hasScreenCardsEscapeCloses: false
        ) == .nothing)
    }

    @Test func escIsWatchedWhileACardIsOnScreen() {
        #expect(CompanionManager.shouldListenForEscape(
            hasVisibleGuidance: false,
            voiceState: .idle,
            isChatReplyStreaming: false,
            hasScreenCards: true
        ))
        #expect(!CompanionManager.shouldListenForEscape(
            hasVisibleGuidance: false,
            voiceState: .idle,
            isChatReplyStreaming: false,
            hasScreenCards: false
        ))
    }
}

// MARK: - Which cards go on screen, and when

struct ClosedReplyCardBlockTests {

    @Test func eachClosedCardBlockIsListedInOrderWithItsCardWhenItParses() {
        let replyMarkdown = """
        Here you go.
        ```elfhub-checklist
        {"items": ["Passport"]}
        ```
        ```elfhub-plan
        {"steps": ["Pack"]}
        ```
        ```elfhub-table
        {"columns": ["A"], "rows": [["1"]]}
        ```
        ```swift
        let kept = true
        ```
        ```elfhub-chart
        {"labels": ["Mon"], "series": [{"values": [1]}]}
        ```
        ```elfhub-image
        {"path": "files/photo.png"}
        ```
        ```elfhub-table
        {"columns": ["broken"
        ```
        ```elfhub-table
        {"columns": ["still streaming"
        """
        let closedBlocks = ReplyCardParser.closedCardBlocks(fromReplyMarkdown: replyMarkdown)
        // Ordinary code is no card; a card still streaming isn't closed yet.
        #expect(closedBlocks.map(\.kind) == [.checklist, .plan, .table, .chart, .image, .table])
        #expect(closedBlocks.map { $0.replyCard != nil } == [true, true, true, true, true, false])
        #expect(closedBlocks.compactMap(\.replyCard).filter(\.kind.isShownOnScreen).map(\.kind) == [.checklist, .table, .chart, .image])
    }

    @Test func aCardStillStreamingIsNotClosedYet() {
        let closedBlocks = ReplyCardParser.closedCardBlocks(fromReplyMarkdown: "```elfhub-table\n{\"columns\": [\"A\"], \"rows\": []}\n")
        #expect(closedBlocks.isEmpty)
    }

    @Test func eachKindKnowsWhetherItGoesOnScreen() {
        let kindsShownOnScreen = Set(ReplyCardKind.allCases.filter(\.isShownOnScreen))
        #expect(kindsShownOnScreen == [.checklist, .table, .chart, .image])
    }
}

private final class SilentSpeechSynthesisProvider: SpeechSynthesisProvider {
    private(set) var playedSentences: [String] = []
    var isPlaying: Bool { false }

    func prepareSpeech(for sentence: String) async throws -> PreparedSpeech {
        .onDeviceVoiceText(sentence)
    }

    func playPreparedSpeech(
        _ preparedSpeech: PreparedSpeech,
        onPlaybackProgress: @escaping @MainActor (SpeechPlaybackProgress) -> Void
    ) async {
        if case let .onDeviceVoiceText(sentence) = preparedSpeech {
            playedSentences.append(sentence)
        }
    }

    func stopPlayback() {}
}

@MainActor
struct ScreenCardPresenterTests {

    private static let replyWithChecklist = "Here's your list.\n```elfhub-checklist\n{\"title\": \"Packing\", \"items\": [\"Passport\", \"Charger\"]}\n```\nHave a good trip."

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<1000 where !condition() {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private struct PresentedReply {
        let shownCards: [ScreenReplyCard]
        /// With the voice on, the sentences said before each card opened.
        let sentencesSaidBeforeEachCardOpened: [[String]]
        /// The newest unspoken caption after each delta (voice off).
        let unspokenCaptions: [String]
    }

    private func presentReply(
        _ replyMarkdown: String,
        replyCardPlace: ReplyCardPlace,
        speechProvider: SilentSpeechSynthesisProvider?,
        screenCardsCanOpen: @escaping () -> Bool = { true }
    ) async -> PresentedReply {
        let companionEventBus = CompanionEventBus()
        var shownCards: [ScreenReplyCard] = []
        var sentencesSaidBeforeEachCardOpened: [[String]] = []
        var unspokenCaptions: [String] = []
        let eventSubscription = companionEventBus.events.sink { companionEvent in
            switch companionEvent {
            case let .replyCardShownOnScreen(screenReplyCard):
                shownCards.append(screenReplyCard)
                sentencesSaidBeforeEachCardOpened.append(speechProvider?.playedSentences ?? [])
            case let .unspokenCaptionAvailable(caption):
                unspokenCaptions.append(caption)
            default:
                break
            }
        }
        defer { eventSubscription.cancel() }
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: SilentSpeechSynthesisProvider())
        let streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: companionEventBus,
            streamingSpeechPlayer: streamingSpeechPlayer,
            speechProvider: speechProvider,
            replyCardPlace: replyCardPlace,
            replyCardFileLocator: .none,
            screenCardsCanOpen: screenCardsCanOpen
        )
        // Streamed a few characters at a time, as a model does.
        var remainingText = Substring(replyMarkdown)
        while !remainingText.isEmpty {
            streamingReplyPresenter.receive(replyTextDelta: String(remainingText.prefix(7)))
            remainingText = remainingText.dropFirst(7)
        }
        streamingReplyPresenter.finish(finalSpokenText: replyMarkdown)
        await waitUntil { !streamingSpeechPlayer.isSpeaking }
        return PresentedReply(
            shownCards: shownCards,
            sentencesSaidBeforeEachCardOpened: sentencesSaidBeforeEachCardOpened,
            unspokenCaptions: unspokenCaptions
        )
    }

    @Test func aSpokenTurnsChecklistGoesOnScreenOnce() async {
        let presented = await presentReply(Self.replyWithChecklist, replyCardPlace: .screen, speechProvider: nil)
        #expect(presented.shownCards.map(\.replyCard.kind) == [.checklist])
    }

    /// The card opens as its mention starts: after the words before it, and
    /// before the mention and the words after it are said.
    @Test func withTheVoiceOnTheCardOpensAfterItsMentionIsSaid() async {
        let speechProvider = SilentSpeechSynthesisProvider()
        let presented = await presentReply(Self.replyWithChecklist, replyCardPlace: .screen, speechProvider: speechProvider)
        #expect(presented.shownCards.count == 1)
        #expect(presented.sentencesSaidBeforeEachCardOpened == [["Here's your list."]])
        #expect(speechProvider.playedSentences == ["Here's your list.", "(the checklist is on screen)\nHave a good trip."])
        #expect(!speechProvider.playedSentences.joined().contains("Passport"))
    }

    /// The sentence that opens a card is still kept in the reply's lesson
    /// recording: both wait on the same sentence being played.
    @Test func theSentenceThatOpensACardIsKeptForTheLessonToo() async {
        let companionEventBus = CompanionEventBus()
        var shownCardCount = 0
        let eventSubscription = companionEventBus.events.sink { companionEvent in
            if case .replyCardShownOnScreen = companionEvent { shownCardCount += 1 }
        }
        defer { eventSubscription.cancel() }
        let speechProvider = SilentSpeechSynthesisProvider()
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: SilentSpeechSynthesisProvider())
        let streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: companionEventBus,
            streamingSpeechPlayer: streamingSpeechPlayer,
            speechProvider: speechProvider,
            replyCardPlace: .screen,
            replyCardFileLocator: .none
        )
        streamingReplyPresenter.receive(replyTextDelta: Self.replyWithChecklist)
        streamingReplyPresenter.finish(finalSpokenText: Self.replyWithChecklist)
        await waitUntil { !streamingSpeechPlayer.isSpeaking }
        #expect(shownCardCount == 1)
        #expect(streamingReplyPresenter.speechRecording?.recordedSentences.map(\.text) == speechProvider.playedSentences)
        #expect(speechProvider.playedSentences.contains { $0.contains("(the checklist is on screen)") })
    }

    @Test func eachCardCarriesItsReplyAndItsPlaceInIt() async {
        let companionEventBus = CompanionEventBus()
        var shownCards: [ScreenReplyCard] = []
        let eventSubscription = companionEventBus.events.sink { companionEvent in
            if case let .replyCardShownOnScreen(screenReplyCard) = companionEvent { shownCards.append(screenReplyCard) }
        }
        defer { eventSubscription.cancel() }
        let replyIdentifier = UUID()
        let streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: companionEventBus,
            streamingSpeechPlayer: StreamingSpeechPlayer(onDeviceFallbackProvider: SilentSpeechSynthesisProvider()),
            speechProvider: nil,
            replyCardPlace: .screen,
            replyCardFileLocator: .none,
            replyIdentifier: replyIdentifier
        )
        streamingReplyPresenter.receive(replyTextDelta: "```elfhub-plan\n{\"steps\": [\"Pack\"]}\n```\n" + Self.replyWithChecklist)
        streamingReplyPresenter.finish(finalSpokenText: "")
        #expect(shownCards.map(\.replyIdentifier) == [replyIdentifier])
        // The plan (chat only) is the reply's first card, the checklist its second.
        #expect(shownCards.map(\.cardIndexInReply) == [1])
    }

    @Test func aTypedTurnsCardStaysInTheChat() async {
        let presented = await presentReply(Self.replyWithChecklist, replyCardPlace: .chat, speechProvider: nil)
        #expect(presented.shownCards.isEmpty)
    }

    @Test func nothingIsSaidAtTheOpeningFenceOnlyOnceTheCardIsWhole() {
        let companionEventBus = CompanionEventBus()
        var unspokenCaptions: [String] = []
        let eventSubscription = companionEventBus.events.sink { companionEvent in
            if case let .unspokenCaptionAvailable(caption) = companionEvent { unspokenCaptions.append(caption) }
        }
        defer { eventSubscription.cancel() }
        let streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: companionEventBus,
            streamingSpeechPlayer: StreamingSpeechPlayer(onDeviceFallbackProvider: SilentSpeechSynthesisProvider()),
            speechProvider: nil,
            replyCardPlace: .screen,
            replyCardFileLocator: .none
        )
        streamingReplyPresenter.receive(replyTextDelta: "Here's your list.\n```elfhub-checklist\n{\"items\": [\"Passport\"]}\n")
        #expect(unspokenCaptions.last == "Here's your list.")
        streamingReplyPresenter.receive(replyTextDelta: "```\nHave a good trip.")
        #expect(unspokenCaptions.last == "Here's your list.\n(the checklist is on screen)\nHave a good trip.")
    }

    /// A card that won't open on screen is said to be where it really is:
    /// in the chat, as text or as a card there.
    @Test(arguments: [
        // Malformed JSON.
        "Here's the table.\n```elfhub-table\n{\"columns\": [\"A\"\n```\nThat's all I have for you.",
        // More columns than a table may have.
        "Here's the table.\n```elfhub-table\n{\"columns\": [\(Array(repeating: "\"A\"", count: ReplyCardLimits.maximumTableColumns + 1).joined(separator: ", "))], \"rows\": []}\n```\nThat's all I have for you.",
    ])
    func aCardThatDoesntParseIsSaidToBeInTheChatAndNeverOpens(replyMarkdown: String) async {
        let speechProvider = SilentSpeechSynthesisProvider()
        let spoken = await presentReply(replyMarkdown, replyCardPlace: .screen, speechProvider: speechProvider)
        #expect(spoken.shownCards.isEmpty)
        #expect(speechProvider.playedSentences.joined(separator: " ").contains("(the table is in the chat)"))
        #expect(!speechProvider.playedSentences.joined(separator: " ").contains("on screen"))

        let captioned = await presentReply(replyMarkdown, replyCardPlace: .screen, speechProvider: nil)
        #expect(captioned.shownCards.isEmpty)
        #expect(captioned.unspokenCaptions.last?.contains("(the table is in the chat)") == true)
    }

    @Test func withNoScreenToOpenItOnTheCardIsSaidToBeInTheChat() async {
        let speechProvider = SilentSpeechSynthesisProvider()
        let presented = await presentReply(
            Self.replyWithChecklist,
            replyCardPlace: .screen,
            speechProvider: speechProvider,
            screenCardsCanOpen: { false }
        )
        #expect(presented.shownCards.isEmpty)
        #expect(speechProvider.playedSentences.joined(separator: " ").contains("(the checklist is in the chat)"))
    }

    @Test func aStoppedReplyShowsNoMoreCards() async {
        let companionEventBus = CompanionEventBus()
        var shownCardCount = 0
        let eventSubscription = companionEventBus.events.sink { companionEvent in
            if case .replyCardShownOnScreen = companionEvent { shownCardCount += 1 }
        }
        defer { eventSubscription.cancel() }
        let speechProvider = SilentSpeechSynthesisProvider()
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: speechProvider)
        let streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: companionEventBus,
            streamingSpeechPlayer: streamingSpeechPlayer,
            speechProvider: speechProvider,
            replyCardPlace: .screen,
            replyCardFileLocator: .none
        )
        streamingReplyPresenter.receive(replyTextDelta: "```elfhub-table\n{\"columns\": [\"A\"], \"rows\": [[\"1\"]]}\n")
        streamingReplyPresenter.abandon()
        streamingReplyPresenter.receive(replyTextDelta: "```\n")
        await waitUntil { !streamingSpeechPlayer.isSpeaking }
        #expect(shownCardCount == 0)
    }
}

/// Plays each sentence until speech is stopped, so the sentences after the
/// first wait in the queue: what a long sentence being said looks like.
private final class HeldSpeechSynthesisProvider: SpeechSynthesisProvider {
    private(set) var startedSentences: [String] = []
    private var isStopped = false
    var isPlaying: Bool { false }

    func prepareSpeech(for sentence: String) async throws -> PreparedSpeech {
        .onDeviceVoiceText(sentence)
    }

    func playPreparedSpeech(
        _ preparedSpeech: PreparedSpeech,
        onPlaybackProgress: @escaping @MainActor (SpeechPlaybackProgress) -> Void
    ) async {
        if case let .onDeviceVoiceText(sentence) = preparedSpeech {
            startedSentences.append(sentence)
        }
        while !isStopped && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    func stopPlayback() {
        isStopped = true
    }
}

/// Speech cut off before a card's sentence is said (push-to-talk, the Dictate
/// key, a typed message, the voice switched off, Esc): the card never opens,
/// not even for a moment before Esc closes it.
@MainActor
struct ScreenCardCutOffSpeechTests {

    /// How each path cuts the voice off. Every one stops the voice first;
    /// some then end the reply, others let it carry on in its chat.
    enum SpeechCutOff: String, CaseIterable {
        /// Push-to-talk pressed: the reply is cancelled after the voice stops.
        case pushToTalkPressed
        /// A typed message sent: the spoken reply is cancelled.
        case typedMessageSent
        /// Esc: the reply is cancelled, then everything on screen dismissed.
        case escapePressed
        /// The Dictate key: only the voice stops; the reply carries on.
        case dictateKeyPressed
        /// The voice set to off: the reply carries on, unspoken.
        case voiceSwitchedOff

        var endsTheReply: Bool {
            switch self {
            case .pushToTalkPressed, .typedMessageSent, .escapePressed: return true
            case .dictateKeyPressed, .voiceSwitchedOff: return false
            }
        }
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<1000 where !condition() {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    @Test(arguments: SpeechCutOff.allCases)
    func aCardWaitingForItsSentenceNeverOpensOnceSpeechIsCutOff(speechCutOff: SpeechCutOff) async {
        let companionEventBus = CompanionEventBus()
        var shownCardCount = 0
        let eventSubscription = companionEventBus.events.sink { companionEvent in
            if case .replyCardShownOnScreen = companionEvent { shownCardCount += 1 }
        }
        defer { eventSubscription.cancel() }
        let speechProvider = HeldSpeechSynthesisProvider()
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: speechProvider)
        let streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: companionEventBus,
            streamingSpeechPlayer: streamingSpeechPlayer,
            speechProvider: speechProvider,
            replyCardPlace: .screen,
            replyCardFileLocator: .none
        )

        streamingReplyPresenter.receive(replyTextDelta: "Here is the first sentence, still being said.\n")
        await waitUntil { !speechProvider.startedSentences.isEmpty }
        streamingReplyPresenter.receive(replyTextDelta: "```elfhub-checklist\n{\"items\": [\"Passport\"]}\n```\nMore words after the card.\n")

        streamingSpeechPlayer.stop()
        if speechCutOff.endsTheReply {
            streamingReplyPresenter.abandon()
        } else {
            // The reply keeps streaming with the voice stopped: its next card
            // is never said either, so it stays in the chat too.
            streamingReplyPresenter.receive(replyTextDelta: "```elfhub-table\n{\"columns\": [\"A\"], \"rows\": [[\"1\"]]}\n```\nThe end of the reply.\n")
            streamingReplyPresenter.finish(finalSpokenText: "")
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(shownCardCount == 0)
    }

    @Test func whatWaitsForASentenceToPlayIsDroppedWhenSpeechStopsWhileItsNotepadLineStillShows() async {
        let speechProvider = HeldSpeechSynthesisProvider()
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: speechProvider)
        streamingSpeechPlayer.startUtterance(using: speechProvider)
        streamingSpeechPlayer.enqueue(sentence: "The first sentence, still being said.")
        await waitUntil { !speechProvider.startedSentences.isEmpty }
        var shownNotepadLineCount = 0
        var openedCardCount = 0
        streamingSpeechPlayer.enqueue(
            sentence: "The second sentence.",
            onSentenceStarted: { shownNotepadLineCount += 1 },
            onSentencePlayed: { _ in openedCardCount += 1 }
        )
        streamingSpeechPlayer.stop()
        // With no utterance left, a sentence's own actions run now; what
        // waits for it to be heard never does.
        streamingSpeechPlayer.enqueue(
            sentence: "A sentence after the stop.",
            onSentenceStarted: { shownNotepadLineCount += 1 },
            onSentencePlayed: { _ in openedCardCount += 1 }
        )
        #expect(shownNotepadLineCount == 2)
        #expect(openedCardCount == 0)
    }

    @Test func whatWaitsForASentenceRunsAsItPlays() async {
        let speechProvider = SilentSpeechSynthesisProvider()
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: speechProvider)
        streamingSpeechPlayer.startUtterance(using: speechProvider)
        var playedSentencesWhenTheActionRan: [String]?
        streamingSpeechPlayer.enqueue(sentence: "The first sentence.")
        streamingSpeechPlayer.enqueue(
            sentence: "The second sentence.",
            onSentencePlayed: { _ in playedSentencesWhenTheActionRan = speechProvider.playedSentences }
        )
        streamingSpeechPlayer.finishUtterance()
        await waitUntil { !streamingSpeechPlayer.isSpeaking }
        #expect(playedSentencesWhenTheActionRan == ["The first sentence."])
        #expect(speechProvider.playedSentences == ["The first sentence.", "The second sentence."])
    }

    /// A card opens after the notepad lines its sentence shows, so it is
    /// placed below them.
    @Test func whatWaitsForASentenceRunsAfterItsNotepadLinesShow() async {
        let speechProvider = SilentSpeechSynthesisProvider()
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: speechProvider)
        streamingSpeechPlayer.startUtterance(using: speechProvider)
        var actionsInTheOrderTheyRan: [String] = []
        streamingSpeechPlayer.enqueue(
            sentence: "The sentence with a notepad line and a card.",
            onSentenceStarted: { actionsInTheOrderTheyRan.append("notepad line") },
            onSentencePlayed: { _ in actionsInTheOrderTheyRan.append("card") }
        )
        streamingSpeechPlayer.finishUtterance()
        await waitUntil { !streamingSpeechPlayer.isSpeaking }
        #expect(actionsInTheOrderTheyRan == ["notepad line", "card"])
    }

    /// A sentence with no words that only carries what waits for it still
    /// takes its turn, after what was queued before it.
    @Test func aWordlessSentenceThatOnlyWaitsToBePlayedStillTakesItsTurn() async {
        let speechProvider = SilentSpeechSynthesisProvider()
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: speechProvider)
        streamingSpeechPlayer.startUtterance(using: speechProvider)
        var playedSentencesWhenTheActionRan: [String]?
        streamingSpeechPlayer.enqueue(sentence: "The first sentence.")
        streamingSpeechPlayer.enqueue(
            sentence: "  ",
            onSentencePlayed: { _ in playedSentencesWhenTheActionRan = speechProvider.playedSentences }
        )
        streamingSpeechPlayer.finishUtterance()
        await waitUntil { !streamingSpeechPlayer.isSpeaking }
        #expect(playedSentencesWhenTheActionRan == ["The first sentence."])
    }
}

// MARK: - What the voice says

struct ScreenCardSpeechTests {

    @Test func aCardShownOnScreenIsMentionedAsOnScreenAndTheRestAsInTheChat() {
        var speakableFilter = SpeakableMarkdownFilter(replyCardPlace: .screen)
        #expect(speakableFilter.speakableText(fromMarkdown: "```elfhub-table\n{}\n```") == "(the table is on screen)")
        #expect(speakableFilter.speakableText(fromMarkdown: "```elfhub-image\n{}\n```") == "(the picture is on screen)")
        #expect(speakableFilter.speakableText(fromMarkdown: "```elfhub-plan\n{}\n```") == "(the plan is in the chat)")
        #expect(ReplyCardPlace.screen.place(forCardOfKind: .source) == .chat)
        #expect(ReplyCardPlace.screen.place(forCardOfKind: .chart) == .screen)
        #expect(ReplyCardPlace.chat.place(forCardOfKind: .chart) == .chat)
    }
}

// MARK: - Pictures come only from the Elf's folder or the chat's attachments

struct ReplyCardImageTests {

    private static func pngData() throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    private func makeHomeWithPictures() throws -> (home: ElfHome, testFolderURL: URL) {
        let testFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-screen-card-tests-\(UUID().uuidString)", isDirectory: true)
        let homeFolderURL = testFolderURL.appendingPathComponent("elf", isDirectory: true)
        let outsideFolderURL = testFolderURL.appendingPathComponent("outside", isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: homeFolderURL.appendingPathComponent("files"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: homeFolderURL.appendingPathComponent(".elfhub"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: outsideFolderURL, withIntermediateDirectories: true)
        let pngData = try Self.pngData()
        try pngData.write(to: homeFolderURL.appendingPathComponent("files/photo.png"))
        try pngData.write(to: homeFolderURL.appendingPathComponent(".elfhub/photo.png"))
        try pngData.write(to: outsideFolderURL.appendingPathComponent("photo.png"))
        try Data("<svg/>".utf8).write(to: homeFolderURL.appendingPathComponent("files/page.svg"))
        try Data("notes".utf8).write(to: homeFolderURL.appendingPathComponent("files/notes.txt"))
        try fileManager.createSymbolicLink(
            at: homeFolderURL.appendingPathComponent("files/escape"),
            withDestinationURL: outsideFolderURL
        )
        return (ElfHome(directory: homeFolderURL), testFolderURL)
    }

    @Test func aPictureCardParsesAndWritesBack() throws {
        let block = "```elfhub-image\n{\"title\": \"The chart I made\", \"path\": \"files/photo.png\", \"note\": \"from your sales sheet\"}\n```"
        let segments = ReplyCardParser.segments(fromReplyMarkdown: block)
        let expectedCard = ReplyCard.image(ReplyCardImage(title: "The chart I made", path: "files/photo.png", note: "from your sales sheet"))
        #expect(segments == [.card(expectedCard)])
        #expect(ReplyCardParser.segments(fromReplyMarkdown: try ReplyCardWriter.fencedMarkdown(for: expectedCard)) == [.card(expectedCard)])
        #expect(try JSONDecoder().decode(ReplyCard.self, from: JSONEncoder().encode(expectedCard)) == expectedCard)
        #expect(expectedCard.plainText.contains("files/photo.png"))
        // A plain string is the path too; a card with no path is text.
        #expect(ReplyCardParser.segments(fromReplyMarkdown: "```elfhub-image\n{\"title\": \"x\"}\n```").first?.isCard == false)
    }

    @Test func aPictureInTheElfsFolderIsShownWithWhereItCameFrom() throws {
        let (home, testFolderURL) = try makeHomeWithPictures()
        defer { try? FileManager.default.removeItem(at: testFolderURL) }
        let reachableImage = try #require(
            ReplyCardFileLocator(elfHome: home).reachableImage(forCardPath: "files/photo.png")
        )
        #expect(reachableImage.origin == .elfFolder)
        #expect(reachableImage.imageData == (try Self.pngData()))
        #expect(reachableImage.originDescription == "From this Elf's folder")
        #expect(reachableImage.displayPath == "files/photo.png")
    }

    /// The path under the picture is where the file really is in the
    /// folder, worked out by elfhub, never the text the Elf wrote.
    @Test func thePathShownIsTheFilesRealPathNotTheElfsText() throws {
        let (home, testFolderURL) = try makeHomeWithPictures()
        defer { try? FileManager.default.removeItem(at: testFolderURL) }
        try FileManager.default.createSymbolicLink(
            at: home.directory.appendingPathComponent("files/nickname.png"),
            withDestinationURL: home.directory.appendingPathComponent("files/photo.png")
        )
        let fileLocator = ReplyCardFileLocator(elfHome: home)
        for cardPath in ["./files/photo.png", "files//photo.png", "files/nickname.png", "  files/photo.png  "] {
            #expect(fileLocator.reachableImage(forCardPath: cardPath)?.displayPath == "files/photo.png", "\(cardPath)")
        }
    }

    @Test func aPictureAmongTheChatsAttachmentsSaysSo() throws {
        let (_, testFolderURL) = try makeHomeWithPictures()
        defer { try? FileManager.default.removeItem(at: testFolderURL) }
        let attachmentsFolderURL = testFolderURL.appendingPathComponent("attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: attachmentsFolderURL, withIntermediateDirectories: true)
        let storedFileURL = attachmentsFolderURL.appendingPathComponent("\(UUID().uuidString).png")
        try Self.pngData().write(to: storedFileURL)
        let chatAttachment = ReplyCardChatAttachment(identifier: UUID(), modelFacingName: "scan.png", location: .savedFile(storedFileURL))
        let fileLocator = ReplyCardFileLocator(elfHome: nil, chatAttachments: [chatAttachment])
        // Only by the attachment prefix: never a name in a folder.
        #expect(fileLocator.reachableImage(forCardPath: "scan.png") == nil)
        #expect(fileLocator.reachableImage(forCardPath: storedFileURL.lastPathComponent) == nil)
        let reachableImage = try #require(fileLocator.reachableImage(forCardPath: "attachment:scan.png"))
        #expect(reachableImage.origin == .chatAttachments)
        #expect(reachableImage.originDescription == "From this chat's attachments")
        #expect(reachableImage.displayPath == "scan.png")
    }

    /// A real PNG of 10,001 × 10,001 blank pixels (just over 100 MP),
    /// whose pixels compress to about 12 KB: small on disk, and hundreds of
    /// megabytes once decoded.
    private static func hugeBlankPNGData() throws -> Data {
        func bigEndianBytes(_ value: UInt32) -> [UInt8] {
            [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
        }
        func crc32(_ bytes: [UInt8]) -> UInt32 {
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in bytes {
                crc ^= UInt32(byte)
                for _ in 0..<8 {
                    crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
                }
            }
            return crc ^ 0xFFFF_FFFF
        }
        func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
            let typeAndBody = Array(type.utf8) + body
            return bigEndianBytes(UInt32(body.count)) + typeAndBody + bigEndianBytes(crc32(typeAndBody))
        }
        let sideInPixels: UInt32 = 10_001
        // One bit per pixel, each row led by its filter byte; all zero.
        let uncompressedRowsByteCount = ((Int(sideInPixels) + 7) / 8 + 1) * Int(sideInPixels)
        let deflatedRows = try (Data(count: uncompressedRowsByteCount) as NSData).compressed(using: .zlib) as Data
        // A zlib stream: its header, the deflated rows, and the Adler-32 of
        // all-zero bytes (1 in the low half, the byte count in the high).
        let adlerChecksum = UInt32(uncompressedRowsByteCount % 65_521) << 16 | 1
        let compressedPixels: [UInt8] = [0x78, 0x01] + Array(deflatedRows) + bigEndianBytes(adlerChecksum)
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let imageHeader = bigEndianBytes(sideInPixels) + bigEndianBytes(sideInPixels) + [1, 0, 0, 0, 0]
        return Data(pngSignature + chunk("IHDR", imageHeader) + chunk("IDAT", compressedPixels) + chunk("IEND", []))
    }

    private static func pdfData() throws -> Data {
        let pdfData = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 20, height: 20)
        let dataConsumer = try #require(CGDataConsumer(data: pdfData as CFMutableData))
        let pdfContext = try #require(CGContext(consumer: dataConsumer, mediaBox: &mediaBox, nil))
        pdfContext.beginPDFPage(nil)
        pdfContext.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        pdfContext.endPDFPage()
        pdfContext.closePDF()
        return pdfData as Data
    }

    @Test func aPictureOfTooManyPixelsIsRefusedBeforeItIsDecoded() throws {
        let hugePNGData = try Self.hugeBlankPNGData()
        #expect(hugePNGData.count < 64 * 1024)
        // ImageIO reads the size without decoding…
        let imageSource = try #require(CGImageSourceCreateWithData(hugePNGData as CFData, nil))
        let imageProperties = try #require(CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any])
        #expect(imageProperties[kCGImagePropertyPixelWidth] as? Int == 10_001)
        // …so the card refuses it without decoding a pixel.
        #expect(ReplyCardPictureDecoder.thumbnail(fromImageData: hugePNGData, maximumPixelSize: 1200) == nil)

        let (home, testFolderURL) = try makeHomeWithPictures()
        defer { try? FileManager.default.removeItem(at: testFolderURL) }
        try hugePNGData.write(to: home.directory.appendingPathComponent("files/huge.png"))
        #expect(ReplyCardFileLocator(elfHome: home).reachableImage(forCardPath: "files/huge.png") == nil)
    }

    @Test func aPDFNamedAsAPictureIsRefused() throws {
        let pdfData = try Self.pdfData()
        #expect(ReplyCardPictureDecoder.thumbnail(fromImageData: pdfData, maximumPixelSize: 1200) == nil)
        let (home, testFolderURL) = try makeHomeWithPictures()
        defer { try? FileManager.default.removeItem(at: testFolderURL) }
        try pdfData.write(to: home.directory.appendingPathComponent("files/drawing.png"))
        #expect(ReplyCardFileLocator(elfHome: home).reachableImage(forCardPath: "files/drawing.png") == nil)
    }

    @Test func aRealPictureStillGivesAThumbnailNoLargerThanAsked() throws {
        let thumbnail = try #require(ReplyCardPictureDecoder.thumbnail(fromImageData: try Self.pngData(), maximumPixelSize: 1200))
        #expect(thumbnail.width == 2 && thumbnail.height == 2)
    }

    /// The file is read through the descriptor that was checked: a link
    /// swapped in after the check, or something that isn't a plain file
    /// (a pipe that would never finish reading), is never read.
    @Test func onlyAPlainFileIsReadNeverALinkOrAPipeSwappedIn() throws {
        let (home, testFolderURL) = try makeHomeWithPictures()
        defer { try? FileManager.default.removeItem(at: testFolderURL) }
        let linkURL = home.directory.appendingPathComponent("files/swapped.png")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: home.directory.appendingPathComponent("files/photo.png"))
        #expect(ElfHome.replyCardImage(of: ElfHomeReplyCardFile(fileURL: linkURL, opensWithDefaultApp: true)) == nil)

        let pipeURL = home.directory.appendingPathComponent("files/pipe.png")
        #expect(mkfifo(pipeURL.path, 0o600) == 0)
        #expect(ElfHome.replyCardImage(of: ElfHomeReplyCardFile(fileURL: pipeURL, opensWithDefaultApp: true)) == nil)

        let realFileURL = URL(fileURLWithPath: ElfHome.resolvedPath(of: home.directory.appendingPathComponent("files/photo.png")))
        #expect(ElfHome.replyCardImage(of: ElfHomeReplyCardFile(fileURL: realFileURL, opensWithDefaultApp: true))?.imageData == (try Self.pngData()))
    }

    /// A picture is decoded once per version of its file: shown again, the
    /// same thumbnail is drawn; changed on disk, it is decoded afresh.
    @Test func theThumbnailIsKeptForTheFileUntilTheFileChanges() throws {
        let (home, testFolderURL) = try makeHomeWithPictures()
        defer { try? FileManager.default.removeItem(at: testFolderURL) }
        let fileLocator = ReplyCardFileLocator(elfHome: home)
        let firstReachableImage = try #require(fileLocator.reachableImage(forCardPath: "files/photo.png"))
        let firstThumbnail = try #require(ReplyCardPictureDecoder.thumbnail(for: firstReachableImage, maximumPixelSize: 1200))
        let againReachableImage = try #require(fileLocator.reachableImage(forCardPath: "files/photo.png"))
        let againThumbnail = try #require(ReplyCardPictureDecoder.thumbnail(for: againReachableImage, maximumPixelSize: 1200))
        #expect(firstThumbnail === againThumbnail)

        let photoURL = home.directory.appendingPathComponent("files/photo.png")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: photoURL.path)
        let changedReachableImage = try #require(fileLocator.reachableImage(forCardPath: "files/photo.png"))
        #expect(changedReachableImage.fileVersion != firstReachableImage.fileVersion)
        let changedThumbnail = try #require(ReplyCardPictureDecoder.thumbnail(for: changedReachableImage, maximumPixelSize: 1200))
        #expect(changedThumbnail !== firstThumbnail)
    }

    @Test(arguments: [
        "https://example.com/photo.png",    // the web: never fetched
        "http://example.com/photo.png",
        "file:///tmp/photo.png",
        "/tmp/photo.png",                   // an absolute path
        "~/Pictures/photo.png",
        "../outside/photo.png",             // climbing out
        "files/escape/photo.png",           // a link that leads out
        ".elfhub/photo.png",                // the app's own files
        "files/page.svg",                   // can carry script
        "files/notes.txt",                  // not a picture
        "files/missing.png",
        "",
    ])
    func aPictureFromAnywhereElseIsRefused(cardPath: String) throws {
        let (home, testFolderURL) = try makeHomeWithPictures()
        defer { try? FileManager.default.removeItem(at: testFolderURL) }
        #expect(ReplyCardFileLocator(elfHome: home).reachableImage(forCardPath: cardPath) == nil)
    }

    /// Nothing about a card is fetched: no view builds a URL from what the
    /// Elf wrote or loads an image from one.
    @Test func noCardViewEverLoadsAPictureFromAnAddress() throws {
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for sourceFileName in ["ReplyCardViews.swift", "ScreenCardPanelManager.swift", "ScreenCards.swift"] {
            let sourceText = try String(contentsOf: repositoryRootURL.appendingPathComponent("elfhub/\(sourceFileName)"), encoding: .utf8)
            for forbiddenCall in ["AsyncImage", "URL(string", "NSImage(contentsOf", "Data(contentsOf", "URLSession", "FileManager"] {
                #expect(!sourceText.contains(forbiddenCall), "\(sourceFileName) uses \(forbiddenCall)")
            }
        }
    }
}

// MARK: - Nothing moves by itself

struct ScreenCardMotionTests {

    @Test func cardWindowsAppearAndCloseWithoutAnimation() {
        #expect(ScreenCardPanelStyle.windowAnimationBehavior == .none)
    }

    /// Ticking an item, closing a card or pressing Copy never takes the
    /// keyboard from the app the user is typing in: the card becomes key
    /// only for what needs it (selecting text), and never activates elfhub.
    @Test @MainActor func theScreenAgentsRunSaysWhenItStartsAndEnds() {
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: FakeComputerUseWakeGuard())
        var runEvents: [String] = []
        screenActionCoordinator.emitCompanionEvent = { companionEvent in
            switch companionEvent {
            case .computerUseRunStarted: runEvents.append("started")
            case .computerUseRunFinished: runEvents.append("finished")
            default: break
            }
        }
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false)
        #expect(runEvents == ["started", "finished"])
    }

    @Test @MainActor func aCardsWindowBecomesKeyOnlyWhenItMust() {
        let cardPanel = ScreenCardPanelManager.makeCardPanel(contentRect: CGRect(x: 0, y: 0, width: 420, height: 200))
        defer { cardPanel.close() }
        #expect(cardPanel.becomesKeyOnlyIfNeeded)
        #expect(cardPanel.styleMask.contains(.nonactivatingPanel))
        #expect(cardPanel.isFloatingPanel)
        #expect(!cardPanel.hidesOnDeactivate)
        #expect(!cardPanel.isMovableByWindowBackground)
        #expect(cardPanel.animationBehavior == .none)
        #expect(!cardPanel.isKeyWindow)
    }

    /// Cards appear and go in place, with no fade or slide, and a tick
    /// changes in place too: Reduce Motion or not, nothing animates.
    @Test func cardViewsNeverAnimate() throws {
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        // The card's own views are drawn on screen too (ReplyCardContentView).
        for sourceFileName in ["ScreenCardPanelManager.swift", "ReplyCardViews.swift"] {
            let sourceText = try String(contentsOf: repositoryRootURL.appendingPathComponent("elfhub/\(sourceFileName)"), encoding: .utf8)
            for animatingCall in ["withAnimation", ".animation(", ".transition("] {
                #expect(!sourceText.contains(animatingCall), "\(sourceFileName) uses \(animatingCall)")
            }
        }
    }
}
