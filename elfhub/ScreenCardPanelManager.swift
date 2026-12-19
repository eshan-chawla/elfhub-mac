//
//  ScreenCardPanelManager.swift
//  elfhub
//
//  The windows of the cards on screen (ScreenCards.swift has their model).
//  Each card is a floating panel grown from the notepad's: non-activating,
//  exactly the card (macOS draws its shadow, so a click beside the card
//  reaches the app underneath), on every Space, never in screenshots. The
//  windows follow `ScreenCardsController`'s stack: a card in the stack has a
//  window at its frame, a card that left it has none. A card appears and
//  goes in place, with no fade or slide, Reduce Motion or not.
//
//  What a window takes from the user: its close button, a drag of its
//  header (the card then stays there), a checklist's ticks, Copy, and text
//  selection. Everything else (opening, Esc closing all) comes through
//  CompanionEventBus events to the controller.
//

import AppKit
import Combine
import SwiftUI

/// How a card's window looks and opens.
enum ScreenCardPanelStyle {
    static let windowWidth: CGFloat = 420
    static let headerHeight: CGFloat = 40
    static let contentPadding: CGFloat = 14
    /// Cards appear and close at once: AppKit's own window animations would
    /// fade them in and out.
    static let windowAnimationBehavior: NSWindow.AnimationBehavior = .none

    /// The window's size before its content is laid out, from what the card
    /// holds, so a new card opens in a free spot of about the right height;
    /// the window then takes its content's real height from its top edge.
    static func estimatedWindowSize(for replyCard: ReplyCard) -> CGSize {
        let estimatedContentHeight: CGFloat
        switch replyCard {
        case let .checklist(checklist):
            estimatedContentHeight = CGFloat(checklist.items.count) * 24
        case let .table(table):
            estimatedContentHeight = CGFloat(table.rows.count + 1) * 22 + 12
        case let .chart(chart):
            estimatedContentHeight = 230 + (chart.series.count > 1 ? 24 : 0) + (chart.valueAxisTitle == nil ? 0 : 18)
        case let .image(image):
            estimatedContentHeight = 262 + (image.note == nil ? 0 : 18)
        case .plan, .files, .question, .source:
            estimatedContentHeight = 120
        }
        return CGSize(width: windowWidth, height: headerHeight + 1 + 2 * contentPadding + estimatedContentHeight)
    }
}

/// One card's content as its window shows it now (a checklist's ticks
/// change it).
@MainActor
final class ScreenCardContentModel: ObservableObject {
    @Published var screenReplyCard: ScreenReplyCard

    init(screenReplyCard: ScreenReplyCard) {
        self.screenReplyCard = screenReplyCard
    }
}

@MainActor
final class ScreenCardPanelManager {
    let screenCardsController: ScreenCardsController

    private struct CardWindow {
        let panel: NSPanel
        let contentModel: ScreenCardContentModel
        let moveObserver: NSObjectProtocol
    }

    private var cardWindowsByIdentifier: [UUID: CardWindow] = [:]
    private var cardStackSubscription: AnyCancellable?
    private var screenWorkVisibilitySubscription: AnyCancellable?
    /// The card whose header is being dragged and where the drag began.
    private var cardDragStart: (cardIdentifier: UUID, dragStart: NotepadWindowDragStart)?
    /// True while windows are being moved to match the stack, so their own
    /// "moved" notices aren't sent back as the user's moves.
    private var isApplyingCardStack = false

    /// `otherOccupiedWindowFrames`: windows a new card shouldn't cover (the
    /// notepad's).
    init(otherOccupiedWindowFrames: @escaping @MainActor () -> [CGRect]) {
        screenCardsController = ScreenCardsController(
            placementEnvironment: {
                // The screen the mouse is on: where the user is looking.
                let mouseLocation = NSEvent.mouseLocation
                let screenUnderMouse = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) } ?? NSScreen.main
                guard let visibleScreenFrame = screenUnderMouse?.visibleFrame else { return nil }
                return ScreenCardPlacementEnvironment(
                    visibleScreenFrame: visibleScreenFrame,
                    otherOccupiedWindowFrames: otherOccupiedWindowFrames()
                )
            },
            estimatedWindowSize: { screenReplyCard in
                ScreenCardPanelStyle.estimatedWindowSize(for: screenReplyCard.replyCard)
            }
        )
        cardStackSubscription = screenCardsController.$cardStack.sink { [weak self] cardStack in
            self?.showWindows(matching: cardStack)
        }
        screenWorkVisibilitySubscription = screenCardsController.$areCardsHiddenForScreenWork
            .removeDuplicates()
            .sink { [weak self] areCardsHiddenForScreenWork in
                self?.setCardWindowsHidden(areCardsHiddenForScreenWork)
            }
    }

    func startListening(to companionEventBus: CompanionEventBus) {
        screenCardsController.startListening(to: companionEventBus)
    }

    func closeAllCards() {
        screenCardsController.closeAllCards()
    }

    // MARK: - Windows follow the stack

    private func showWindows(matching cardStack: ScreenCardStack) {
        isApplyingCardStack = true
        defer { isApplyingCardStack = false }

        let openCardIdentifiers = Set(cardStack.openCards.map(\.id))
        for (cardIdentifier, cardWindow) in cardWindowsByIdentifier where !openCardIdentifiers.contains(cardIdentifier) {
            closeWindow(cardWindow)
            cardWindowsByIdentifier[cardIdentifier] = nil
            if cardDragStart?.cardIdentifier == cardIdentifier { cardDragStart = nil }
        }

        for openCard in cardStack.openCards {
            if let cardWindow = cardWindowsByIdentifier[openCard.id] {
                if cardWindow.panel.frame != openCard.windowFrame {
                    cardWindow.panel.setFrame(openCard.windowFrame, display: true)
                    // The system shadow follows the window's shape.
                    cardWindow.panel.invalidateShadow()
                }
                if cardWindow.contentModel.screenReplyCard != openCard.screenReplyCard {
                    cardWindow.contentModel.screenReplyCard = openCard.screenReplyCard
                }
            } else {
                cardWindowsByIdentifier[openCard.id] = makeWindow(for: openCard)
            }
        }
    }

    /// While the screen agent works the windows are taken off the screen
    /// (kept, with their cards and frames) so no step lands on a card, and
    /// put back in place when it is done.
    private func setCardWindowsHidden(_ areCardWindowsHidden: Bool) {
        for cardWindow in cardWindowsByIdentifier.values {
            if areCardWindowsHidden {
                cardWindow.panel.orderOut(nil)
            } else {
                cardWindow.panel.orderFrontRegardless()
            }
        }
    }

    private func closeWindow(_ cardWindow: CardWindow) {
        NotificationCenter.default.removeObserver(cardWindow.moveObserver)
        cardWindow.panel.orderOut(nil)
    }

    /// A card's window, configured but not shown.
    static func makeCardPanel(contentRect: CGRect) -> NSPanel {
        let cardPanel = NotepadPanel(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        cardPanel.isFloatingPanel = true
        // Key only when a click needs it (selecting text to copy): ticking
        // an item, closing the card or Copy leave the keyboard with the app
        // the user is typing in.
        cardPanel.becomesKeyOnlyIfNeeded = true
        cardPanel.level = .floating
        cardPanel.isOpaque = false
        cardPanel.backgroundColor = .clear
        // As the notepad: the window is exactly the card and macOS draws its
        // shadow outside it, so no faint pixel beside the card takes a click.
        cardPanel.hasShadow = true
        cardPanel.hidesOnDeactivate = false
        cardPanel.isExcludedFromWindowsMenu = true
        // Moved only by its header, so a drag in a table or across text
        // never moves the card by accident.
        cardPanel.isMovableByWindowBackground = false
        cardPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        cardPanel.animationBehavior = ScreenCardPanelStyle.windowAnimationBehavior
        return cardPanel
    }

    private func makeWindow(for openCard: ScreenCardStack.OpenCard) -> CardWindow {
        let cardIdentifier = openCard.id
        let cardPanel = Self.makeCardPanel(contentRect: openCard.windowFrame)

        let contentModel = ScreenCardContentModel(screenReplyCard: openCard.screenReplyCard)
        let floatingCardView = FloatingScreenCardView(
            screenCardContentModel: contentModel,
            maximumContentHeight: openCard.maximumWindowHeight - ScreenCardPanelStyle.headerHeight - 1,
            onClose: { [weak self] in
                self?.screenCardsController.closeCard(withIdentifier: cardIdentifier)
            },
            onPreferredHeightChange: { [weak self] preferredWindowHeight in
                self?.screenCardsController.resizeCard(withIdentifier: cardIdentifier, toHeight: preferredWindowHeight)
            },
            onHeaderDragChanged: { [weak self] dragTranslation in
                self?.moveCard(withIdentifier: cardIdentifier, followingHeaderDragTranslation: dragTranslation)
            },
            onHeaderDragEnded: { [weak self] in
                self?.cardDragStart = nil
            },
            onToggleChecklistItem: { [weak self] itemIndex in
                self?.screenCardsController.toggleChecklistItem(atIndex: itemIndex, inCardWithIdentifier: cardIdentifier)
            }
        )
        let hostingView = FirstClickHostingView(rootView: floatingCardView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        cardPanel.contentView = hostingView

        // Moved by anything but the header drag (a display going away, say):
        // the card stays where the system put it.
        let moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: cardPanel,
            queue: .main
        ) { [weak self, weak cardPanel] _ in
            MainActor.assumeIsolated {
                guard let self, let cardPanel, !self.isApplyingCardStack else { return }
                guard self.screenCardsController.cardStack.openCard(withIdentifier: cardIdentifier)?.windowFrame.origin
                    != cardPanel.frame.origin else { return }
                self.screenCardsController.moveCard(withIdentifier: cardIdentifier, toOrigin: cardPanel.frame.origin)
            }
        }

        // Shown without taking focus; a click that needs the keyboard (to
        // select text) makes it key without activating elfhub. A card shown
        // while the screen agent works waits out of sight until it's done.
        if !screenCardsController.areCardsHiddenForScreenWork {
            cardPanel.orderFrontRegardless()
        }
        return CardWindow(panel: cardPanel, contentModel: contentModel, moveObserver: moveObserver)
    }

    /// Moves the card with the mouse while its header is dragged, by the
    /// mouse's screen location (as the notepad does): the card then stays
    /// where it was dropped.
    private func moveCard(withIdentifier cardIdentifier: UUID, followingHeaderDragTranslation dragTranslation: CGSize) {
        guard let cardPanel = cardWindowsByIdentifier[cardIdentifier]?.panel else { return }
        let currentMouseLocation = NSEvent.mouseLocation
        if cardDragStart?.cardIdentifier != cardIdentifier {
            // The gesture reports its first change after a small movement;
            // step back by it to find where the press was. SwiftUI's y grows
            // downward, the screen's upward.
            cardDragStart = (
                cardIdentifier,
                NotepadWindowDragStart(
                    mouseLocation: NSPoint(
                        x: currentMouseLocation.x - dragTranslation.width,
                        y: currentMouseLocation.y + dragTranslation.height
                    ),
                    windowOrigin: cardPanel.frame.origin
                )
            )
        }
        guard let cardDragStart else { return }
        screenCardsController.moveCard(
            withIdentifier: cardIdentifier,
            toOrigin: cardDragStart.dragStart.windowOrigin(forMouseLocation: currentMouseLocation)
        )
    }
}

// MARK: - The card's window content

/// A card on screen: a header (close, the card's title, Copy; dragging it
/// moves the card) over the card's content, drawn by the same views as the
/// chat's (`ReplyCardContentView`). A plain DS surface like the notepad's:
/// no orange, which stays for what an Elf draws on the screen.
struct FloatingScreenCardView: View {
    @ObservedObject var screenCardContentModel: ScreenCardContentModel
    /// Tallest the content may get before it scrolls.
    let maximumContentHeight: CGFloat
    let onClose: () -> Void
    let onPreferredHeightChange: (CGFloat) -> Void
    let onHeaderDragChanged: (CGSize) -> Void
    let onHeaderDragEnded: () -> Void
    let onToggleChecklistItem: (Int) -> Void

    @State private var measuredContentHeight: CGFloat = 0
    @State private var isCloseButtonHovered = false

    private var replyCard: ReplyCard { screenCardContentModel.screenReplyCard.replyCard }

    private var visibleContentHeight: CGFloat {
        min(measuredContentHeight, maximumContentHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(DS.Colors.borderSubtle)
                .frame(height: 1)
            content
        }
        .frame(width: ScreenCardPanelStyle.windowWidth)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.dialog, style: .continuous)
                .fill(DS.Colors.surface1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.dialog, style: .continuous)
                .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.dialog, style: .continuous))
        .onChange(of: visibleContentHeight) { _, newVisibleContentHeight in
            onPreferredHeightChange(ScreenCardPanelStyle.headerHeight + 1 + newVisibleContentHeight)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(DS.Typography.interface(size: 10, weight: .bold))
                    .foregroundColor(isCloseButtonHovered ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                    .frame(width: 20, height: 20)
                    .background(
                        Circle()
                            .fill(DS.Colors.surface2)
                            .overlay(Circle().fill(isCloseButtonHovered ? DS.Colors.pressedWash : Color.clear))
                    )
            }
            .buttonStyle(.plain)
            .onHover { isCloseButtonHovered = $0 }
            .help("Close this card (it stays in the chat)")
            .accessibilityLabel("Close this card (it stays in the chat)")
            .pointerCursor()

            Image(systemName: replyCard.kind.symbolName)
                .font(DS.Typography.interface(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
                .accessibilityHidden(true)
            // The Elf's own words: plain text, never markdown.
            Text(verbatim: replyCard.title ?? replyCard.kind.displayName)
                .font(DS.Typography.interface(size: 13, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            ScreenCardCopyButton(replyCard: replyCard)
        }
        .padding(.horizontal, 12)
        .frame(height: ScreenCardPanelStyle.headerHeight)
        .background(NotepadHeaderOpenHandCursor())
        // The whole header (the buttons keep their clicks) moves the card.
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { dragValue in
                    onHeaderDragChanged(dragValue.translation)
                }
                .onEnded { _ in
                    onHeaderDragEnded()
                }
        )
    }

    private var content: some View {
        ScrollView(.vertical, showsIndicators: measuredContentHeight > maximumContentHeight) {
            ReplyCardContentView(
                replyCard: replyCard,
                fileLocator: screenCardContentModel.screenReplyCard.fileLocator,
                onToggleChecklistItem: replyCard.kind == .checklist ? onToggleChecklistItem : nil
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(ScreenCardPanelStyle.contentPadding)
            .background(
                GeometryReader { contentGeometry in
                    Color.clear.preference(key: ScreenCardContentHeightPreferenceKey.self, value: contentGeometry.size.height)
                }
            )
        }
        .frame(height: visibleContentHeight)
        .onPreferenceChange(ScreenCardContentHeightPreferenceKey.self) { contentHeight in
            measuredContentHeight = contentHeight
        }
    }
}

/// Copies the card as text (`ReplyCard.plainText`: a table tab-separated,
/// ticks as [x] / [ ], so the user's own ticks go with it). The icon turns
/// into a tick for a moment, in place.
private struct ScreenCardCopyButton: View {
    let replyCard: ReplyCard

    @State private var showsCopiedConfirmation = false
    @State private var isHovered = false

    var body: some View {
        Button {
            NotepadClipboard.copy(replyCard.plainText)
            showsCopiedConfirmation = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                showsCopiedConfirmation = false
            }
        } label: {
            Image(systemName: showsCopiedConfirmation ? "checkmark" : "doc.on.doc")
                .font(DS.Typography.interface(size: 11, weight: .medium))
                .foregroundColor(showsCopiedConfirmation ? DS.Colors.success : (isHovered ? DS.Colors.textPrimary : DS.Colors.textSecondary))
                .frame(width: 24, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(isHovered ? DS.Colors.surface2 : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Copy this card as text")
        .accessibilityLabel("Copy this card as text")
        .pointerCursor()
    }
}

private struct ScreenCardContentHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
