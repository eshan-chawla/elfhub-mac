//
//  NotepadPanelManager.swift
//  elfhub
//
//  The floating notepad window. It opens when a reply starts writing a
//  notepad (CompanionEvent.notepadOpened), gains each line as elfhub
//  reaches it (.notepadLineWritten), and stays until the user clicks its X —
//  new turns, Esc and the overlay's timers don't close it. A new notepad
//  replaces the open one.
//
//  Unlike the click-through overlay, this window takes clicks: text can be
//  selected and copied. It's a non-activating panel, so it never pulls the
//  user out of the app they're in. Like every elfhub window it is left out
//  of screenshots, so the model never sees it — it remembers the notepad
//  through its conversation history instead.
//

import AppKit
import Combine
import SwiftUI

/// What the notepad window shows. Lines are written one at a time: when
/// several arrive together (a model that wrote them back to back, or a reply
/// streaming in with the voice off), each waits `secondsBetweenLines` after
/// the one before, so the window always fills in line by line.
@MainActor
final class NotepadPanelModel: ObservableObject {
    @Published private(set) var title = ""
    @Published private(set) var markdownLines: [String] = []

    nonisolated static let defaultSecondsBetweenLines: Double = 0.45
    private let secondsBetweenLines: Double
    private var linesWaitingToAppear: [String] = []
    private var lastLineShownDate: Date?
    private var waitingLinesRevealTask: Task<Void, Never>?

    init(secondsBetweenLines: Double = NotepadPanelModel.defaultSecondsBetweenLines) {
        self.secondsBetweenLines = secondsBetweenLines
    }

    var notepad: SavedNotepad {
        SavedNotepad(title: title, markdownLines: markdownLines)
    }

    /// Starts a new, empty notepad; lines still waiting from the old one are dropped.
    func open(title notepadTitle: String) {
        waitingLinesRevealTask?.cancel()
        waitingLinesRevealTask = nil
        linesWaitingToAppear = []
        lastLineShownDate = nil
        title = notepadTitle
        markdownLines = []
    }

    func append(markdownLine: String) {
        linesWaitingToAppear.append(markdownLine)
        // Already pacing earlier lines: this one joins the queue.
        guard waitingLinesRevealTask == nil else { return }
        // After a pause the line shows right away; otherwise it waits its beat.
        if isNextWaitingLineDue {
            showNextWaitingLine()
        }
        if !linesWaitingToAppear.isEmpty {
            waitingLinesRevealTask = Task { [weak self] in
                await self?.revealWaitingLines()
            }
        }
    }

    private var isNextWaitingLineDue: Bool {
        guard let lastLineShownDate else { return true }
        return Date().timeIntervalSince(lastLineShownDate) >= secondsBetweenLines
    }

    private func revealWaitingLines() async {
        while !linesWaitingToAppear.isEmpty, !Task.isCancelled {
            let nextLineIsCodeFence = linesWaitingToAppear.first.map(NotepadBlock.isCodeFenceLine) ?? false
            if !nextLineIsCodeFence, let lastLineShownDate {
                let secondsLeftToWait = secondsBetweenLines - Date().timeIntervalSince(lastLineShownDate)
                if secondsLeftToWait > 0 {
                    try? await Task.sleep(for: .seconds(secondsLeftToWait))
                    if Task.isCancelled { return }
                }
            }
            showNextWaitingLine()
        }
        waitingLinesRevealTask = nil
    }

    private func showNextWaitingLine() {
        guard !linesWaitingToAppear.isEmpty else { return }
        let nextLine = linesWaitingToAppear.removeFirst()
        markdownLines.append(nextLine)
        // A ``` fence draws nothing by itself, so it doesn't use up a beat.
        if !NotepadBlock.isCodeFenceLine(nextLine) {
            lastLineShownDate = Date()
        }
    }
}

@MainActor
final class NotepadPanelManager {
    let notepadPanelModel = NotepadPanelModel()

    private var notepadPanel: NSPanel?
    private var eventSubscription: AnyCancellable?
    /// Where the mouse and the window were when the current header drag
    /// began (screen coordinates); nil when no drag is in progress.
    private var notepadDragStart: NotepadWindowDragStart?

    /// Space between the card and the screen's edges (and the menu bar).
    private static let screenEdgeInset: CGFloat = 24
    /// The lines scroll once the card would cover more than this much of
    /// the screen's height.
    private static let maximumShareOfScreenHeight: CGFloat = 0.7

    func startListening(to companionEventBus: CompanionEventBus) {
        eventSubscription = companionEventBus.events.sink { [weak self] companionEvent in
            switch companionEvent {
            case let .notepadOpened(title):
                self?.openNotepad(title: title)
            case let .notepadLineWritten(markdownLine):
                self?.notepadPanelModel.append(markdownLine: markdownLine)
            default:
                break
            }
        }
    }

    func closeNotepad() {
        notepadPanel?.orderOut(nil)
        notepadPanel = nil
        notepadDragStart = nil
        notepadPanelModel.open(title: "")
    }

    // MARK: - Window

    /// Opens on the screen the mouse is on — where the user is looking —
    /// in its top-right corner, below the menu bar.
    private func openNotepad(title: String) {
        closeNotepad()
        notepadPanelModel.open(title: title)

        let targetScreen = screenUnderMouse() ?? NSScreen.main
        guard let visibleScreenFrame = targetScreen?.visibleFrame else { return }
        let maximumCardHeight = visibleScreenFrame.height * Self.maximumShareOfScreenHeight
        let maximumContentHeight = maximumCardHeight - FloatingNotepadView.headerHeight - 1

        // Where the card goes is worked out first; the window is that card
        // with room around it for its shadow.
        let initialCardFrame = NotepadWindowPlacement.initialCardFrame(
            cardSize: CGSize(width: FloatingNotepadView.width, height: FloatingNotepadView.headerHeight + 1),
            visibleScreenFrame: visibleScreenFrame,
            screenEdgeInset: Self.screenEdgeInset
        )
        let initialWindowFrame = NotepadWindowPlacement.windowFrame(aroundCardFrame: initialCardFrame)

        let notepadPanel = NotepadPanel(
            contentRect: initialWindowFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        notepadPanel.isFloatingPanel = true
        notepadPanel.level = .floating
        notepadPanel.isOpaque = false
        notepadPanel.backgroundColor = .clear
        // The card draws its own shadow (`dsShadow(.large)`, in the room the
        // window leaves around it), as the approval card does, so the
        // system doesn't add a second one.
        notepadPanel.hasShadow = false
        notepadPanel.hidesOnDeactivate = false
        notepadPanel.isExcludedFromWindowsMenu = true
        notepadPanel.isMovableByWindowBackground = true
        notepadPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let floatingNotepadView = FloatingNotepadView(
            notepadPanelModel: notepadPanelModel,
            maximumContentHeight: maximumContentHeight,
            onClose: { [weak self] in
                self?.closeNotepad()
            },
            onPreferredHeightChange: { [weak self] preferredCardHeight in
                self?.resizeNotepadPanel(toCardHeight: preferredCardHeight)
            },
            onHeaderDragChanged: { [weak self] dragTranslation in
                self?.moveNotepadPanel(followingHeaderDragTranslation: dragTranslation)
            },
            onHeaderDragEnded: { [weak self] in
                self?.notepadDragStart = nil
            }
        )
        let hostingView = FirstClickHostingView(rootView: floatingNotepadView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        notepadPanel.contentView = hostingView

        // Shown without taking focus; clicking into it to select text makes
        // it key without activating elfhub.
        notepadPanel.orderFrontRegardless()
        self.notepadPanel = notepadPanel
    }

    /// Grows downward: the card's top edge stays where it is (or where the
    /// user dragged it).
    private func resizeNotepadPanel(toCardHeight preferredCardHeight: CGFloat) {
        guard let notepadPanel else { return }
        let resizedWindowFrame = NotepadWindowPlacement.windowFrame(
            afterResizingCardTo: preferredCardHeight,
            from: notepadPanel.frame
        )
        notepadPanel.setFrame(resizedWindowFrame, display: true)
    }

    /// Moves the window with the mouse while its header is dragged. The
    /// window's position comes from the mouse's screen location, not from
    /// the gesture's own coordinates: those are relative to the window, which
    /// is moving under them. The card moves exactly as far as the window,
    /// since the room around it is the same all the way round.
    private func moveNotepadPanel(followingHeaderDragTranslation dragTranslation: CGSize) {
        guard let notepadPanel else { return }
        let currentMouseLocation = NSEvent.mouseLocation
        if notepadDragStart == nil {
            // The gesture reports its first change after a small movement;
            // step back by that movement to find where the press was. The
            // window hasn't moved yet, so the translation is exact here.
            // SwiftUI's y grows downward, the screen's grows upward.
            notepadDragStart = NotepadWindowDragStart(
                mouseLocation: NSPoint(
                    x: currentMouseLocation.x - dragTranslation.width,
                    y: currentMouseLocation.y + dragTranslation.height
                ),
                windowOrigin: notepadPanel.frame.origin
            )
        }
        guard let notepadDragStart else { return }
        notepadPanel.setFrameOrigin(
            notepadDragStart.windowOrigin(forMouseLocation: currentMouseLocation)
        )
    }

    private func screenUnderMouse() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
    }
}

/// Borderless panels can't become key by default; this one must, so its
/// text can be selected and copied with ⌘C.
private final class NotepadPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// The panel never activates elfhub, so almost every click on it lands
/// while the user is in another app. Without this, AppKit spends that first
/// click making the panel key and the header drag (or a button) only works
/// on a second try.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Where the notepad's window goes. The card is what the person sees and
/// moves, but its shadow is drawn by SwiftUI, so the window is the card with
/// `shadowRoom` of clear space on every side (a window clips whatever is
/// drawn outside it). Everything about where the notepad sits and how it
/// grows is worked out for the card, and the room is added last, here.
nonisolated enum NotepadWindowPlacement {
    /// The large shadow is blurred 12 pt and dropped 8 pt, but its faint tail
    /// reaches further than the 20 pt that suggests: in dark, where it is
    /// strongest, it is still 3% black 24 pt out and gone by 32.
    static let shadowRoom: CGFloat = 32

    /// The window around a card: the card, grown by the room on every side.
    static func windowFrame(aroundCardFrame cardFrame: CGRect) -> CGRect {
        cardFrame.insetBy(dx: -shadowRoom, dy: -shadowRoom)
    }

    /// The card inside a window: the window, less the room on every side.
    static func cardFrame(inWindowFrame windowFrame: CGRect) -> CGRect {
        windowFrame.insetBy(dx: shadowRoom, dy: shadowRoom)
    }

    /// A new notepad's card: at the top right of the screen's usable area,
    /// `screenEdgeInset` in from the right edge and down from the menu bar.
    static func initialCardFrame(cardSize: CGSize, visibleScreenFrame: CGRect, screenEdgeInset: CGFloat) -> CGRect {
        CGRect(
            x: visibleScreenFrame.maxX - cardSize.width - screenEdgeInset,
            y: visibleScreenFrame.maxY - screenEdgeInset - cardSize.height,
            width: cardSize.width,
            height: cardSize.height
        )
    }

    /// The window once its card is `cardHeight` tall: the card's top edge and
    /// sides stay where they are, so it grows downward.
    static func windowFrame(afterResizingCardTo cardHeight: CGFloat, from currentWindowFrame: CGRect) -> CGRect {
        let currentCardFrame = cardFrame(inWindowFrame: currentWindowFrame)
        let resizedCardFrame = CGRect(
            x: currentCardFrame.minX,
            y: currentCardFrame.maxY - cardHeight,
            width: currentCardFrame.width,
            height: cardHeight
        )
        return windowFrame(aroundCardFrame: resizedCardFrame)
    }
}

/// Where a header drag began: the window keeps the same offset from the
/// mouse for the whole drag.
struct NotepadWindowDragStart: Equatable {
    let mouseLocation: NSPoint
    let windowOrigin: NSPoint

    func windowOrigin(forMouseLocation currentMouseLocation: NSPoint) -> NSPoint {
        NSPoint(
            x: windowOrigin.x + (currentMouseLocation.x - mouseLocation.x),
            y: windowOrigin.y + (currentMouseLocation.y - mouseLocation.y)
        )
    }
}
