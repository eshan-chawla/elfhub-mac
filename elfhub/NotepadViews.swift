//
//  NotepadViews.swift
//  elfhub
//
//  How a notepad looks, shared by the floating window (NotepadPanelManager)
//  and the saved copy in chat: the rendered markdown, the copy button
//  (plain text by default, Markdown from its menu), the floating card with
//  its close button, and the chat card.
//

import AppKit
import SwiftUI

// MARK: - Links to an Elf's pages

/// Opens a link in a reply that names one of the speaking Elf's pages
/// (`ElfPageLink`), set by `ReplyMarkdownWithCardsView`; answers false when
/// the link names no page, which then opens nothing.
private struct ElfPageLinkOpenerKey: EnvironmentKey {
    static let defaultValue: ((URL) -> Bool)? = nil
}

extension EnvironmentValues {
    var elfPageLinkOpener: ((URL) -> Bool)? {
        get { self[ElfPageLinkOpenerKey.self] }
        set { self[ElfPageLinkOpenerKey.self] = newValue }
    }
}

// MARK: - Content

/// The notepad's lines rendered as headings, lists, quotes and code. Read
/// only, but selectable so any part can be copied. Chat replies use the same
/// rendering at the chat's reading size (`TextStyle.chatReply`).
struct NotepadContentView: View {
    /// The notepad's compact card text, or the chat's larger reading text.
    enum TextStyle {
        case notepad
        case chatReply

        /// The notepad's steps are numbered circles; a chat reply's numbered
        /// list is a reply's own words, so it keeps "1." as plain text.
        var drawsNumbersInCircles: Bool {
            self == .notepad
        }
    }

    let markdownLines: [String]
    /// The floating window fades each new line in as elfhub writes it.
    var animatesNewLines = false
    var textStyle: TextStyle = .notepad
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.elfPageLinkOpener) private var elfPageLinkOpener

    var body: some View {
        let notepadBlocks = NotepadBlock.blocks(fromMarkdownLines: markdownLines)
        VStack(alignment: .leading, spacing: spacingBetweenBlocks) {
            ForEach(notepadBlocks.indices, id: \.self) { blockIndex in
                blockView(notepadBlocks[blockIndex])
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
            }
        }
        .animation(animatesNewLines ? DS.Motion.animation(DS.Motion.base, reduceMotion: reduceMotion) : nil, value: notepadBlocks.count)
        .textSelection(.enabled)
        // The text can carry words from web pages or the screen, so a link
        // only ever opens a web page or a new email in the user's own apps —
        // never a file or another app's URL scheme. In an Elf's reply, a
        // bare path to one of its own pages opens that page in elfhub's
        // sandboxed window (ElfPageLink), never anything else.
        .environment(\.openURL, OpenURLAction { clickedLinkURL in
            if Self.isSafeToOpen(clickedLinkURL) { return .systemAction }
            if let elfPageLinkOpener, elfPageLinkOpener(clickedLinkURL) { return .handled }
            return .discarded
        })
    }

    static func isSafeToOpen(_ clickedLinkURL: URL) -> Bool {
        guard let linkScheme = clickedLinkURL.scheme?.lowercased() else { return false }
        return ["http", "https", "mailto"].contains(linkScheme)
    }

    private var spacingBetweenBlocks: CGFloat {
        switch textStyle {
        case .notepad: return 8
        case .chatReply: return 10
        }
    }

    private func headingFontSize(forLevel headingLevel: Int) -> CGFloat {
        switch textStyle {
        case .notepad: return headingLevel == 1 ? 17 : (headingLevel == 2 ? 15 : 13.5)
        case .chatReply: return headingLevel == 1 ? 20 : (headingLevel == 2 ? 17 : 15)
        }
    }

    @ViewBuilder
    private func blockView(_ notepadBlock: NotepadBlock) -> some View {
        switch notepadBlock.kind {
        case let .heading(level):
            Text(NotepadBlock.attributedText(fromInlineMarkdown: notepadBlock.text))
                .font(DS.Typography.interface(size: headingFontSize(forLevel: level), weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)

        case .bullet:
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("•")
                    .foregroundColor(DS.Colors.textSecondary)
                inlineText(notepadBlock.text)
            }

        case let .numbered(number):
            if textStyle.drawsNumbersInCircles {
                HStack(alignment: .top, spacing: 8) {
                    numberCircle(number)
                    inlineText(notepadBlock.text)
                        // The first line of 13 pt text is about 16 pt tall:
                        // 2 pt down puts its middle level with the circle's.
                        .padding(.top, 2)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(number).")
                        .monospacedDigit()
                        .foregroundColor(DS.Colors.textSecondary)
                    inlineText(notepadBlock.text)
                }
            }

        case .quote:
            HStack(alignment: .top, spacing: 8) {
                Capsule()
                    .fill(DS.Colors.textTertiary)
                    .frame(width: 2)
                inlineText(notepadBlock.text)
                    .foregroundColor(DS.Colors.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)

        case .rule:
            Rectangle()
                .fill(DS.Colors.borderSubtle)
                .frame(height: 1)
                .padding(.vertical, 2)

        case .code:
            Text(notepadBlock.text)
                .font(DS.Typography.code)
                .foregroundColor(DS.Colors.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                        .fill(DS.Colors.surface2)
                )

        case .paragraph:
            inlineText(notepadBlock.text)
        }
    }

    /// A step's number: 10 pt semibold in a 20 pt circle outlined in border
    /// strong. No fill and no tick: the notepad has no notion of a done step.
    private func numberCircle(_ number: String) -> some View {
        Text("\(number)")
            .font(DS.Typography.interface(size: 10, weight: .semibold))
            .monospacedDigit()
            .foregroundColor(DS.Colors.textTertiary)
            .frame(width: Self.numberCircleDiameter, height: Self.numberCircleDiameter)
            .overlay(Circle().strokeBorder(DS.Colors.borderStrong, lineWidth: 1))
    }

    private static let numberCircleDiameter: CGFloat = 20

    private func inlineText(_ inlineMarkdown: String) -> some View {
        Text(NotepadBlock.attributedText(fromInlineMarkdown: inlineMarkdown))
            .font(textStyle == .chatReply ? DS.Typography.body : DS.Typography.interface(size: 13))
            .foregroundColor(DS.Colors.textPrimary)
            // Chat replies keep the line spacing plain-text replies had.
            .lineSpacing(textStyle == .chatReply ? 3 : 0)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Copy

enum NotepadClipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Click copies friendly plain text (no markdown symbols); the arrow next
/// to it offers "Copy as Markdown". A checkmark confirms the copy.
struct NotepadCopyButton: View {
    let notepad: SavedNotepad

    @State private var showsCopiedConfirmation = false
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Menu {
            Button("Copy") { copy(notepad.plainText) }
            Button("Copy as Markdown") { copy(notepad.markdownText) }
        } label: {
            Image(systemName: showsCopiedConfirmation ? "checkmark" : "doc.on.doc")
                .font(DS.Typography.interface(size: 11, weight: .medium))
        } primaryAction: {
            copy(notepad.plainText)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .foregroundColor(showsCopiedConfirmation ? DS.Colors.success : (isHovered ? DS.Colors.textPrimary : DS.Colors.textSecondary))
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                .fill(isHovered ? DS.Colors.surface2 : Color.clear)
        )
        .onHover { isHovered = $0 }
        .help("Copy the notepad as plain text — the arrow also has Copy as Markdown")
        .accessibilityLabel("Copy the notepad")
        .pointerCursor()
    }

    private func copy(_ text: String) {
        NotepadClipboard.copy(text)
        withAnimation(DS.Motion.animation(DS.Motion.fast, reduceMotion: reduceMotion)) {
            showsCopiedConfirmation = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation(DS.Motion.animation(DS.Motion.fast, reduceMotion: reduceMotion)) {
                showsCopiedConfirmation = false
            }
        }
    }
}

// MARK: - Floating Window Content

/// The notepad window on the screen: close at the top left, title, copy at
/// the top right, then the lines — scrolling once they outgrow the screen.
/// The view is exactly the card: the window is the same size and macOS
/// draws the shadow around it (see `NotepadPanelManager`).
struct FloatingNotepadView: View {
    @ObservedObject var notepadPanelModel: NotepadPanelModel
    /// Tallest the lines may get before they scroll (from the screen's size).
    let maximumContentHeight: CGFloat
    let onClose: () -> Void
    /// The window's height follows its content; reported here.
    let onPreferredHeightChange: (CGFloat) -> Void
    /// The header is the handle for moving the window. Called on every
    /// mouse movement of a header drag with how far the mouse has moved
    /// since the press (SwiftUI points, y down).
    let onHeaderDragChanged: (CGSize) -> Void
    let onHeaderDragEnded: () -> Void

    static let width: CGFloat = 380
    static let headerHeight: CGFloat = 40
    private static let contentPadding: CGFloat = 14

    @State private var measuredContentHeight: CGFloat = 0
    @State private var isCloseButtonHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visibleContentHeight: CGFloat {
        min(measuredContentHeight, maximumContentHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(DS.Colors.borderSubtle)
                .frame(height: 1)
            lines
        }
        .frame(width: Self.width)
        // A solid panel you read in (brand chapter 09): surface fill, a
        // hairline, floating-panel corners. No orange inside it.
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
            onPreferredHeightChange(Self.headerHeight + 1 + newVisibleContentHeight)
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
            .help("Close the notepad (it stays saved in the chat)")
            .accessibilityLabel("Close the notepad (it stays saved in the chat)")
            .pointerCursor()

            Image(systemName: "note.text")
                .font(DS.Typography.interface(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
            Text(notepadPanelModel.title)
                .font(DS.Typography.interface(size: 13, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            NotepadCopyButton(notepad: notepadPanelModel.notepad)
        }
        .padding(.horizontal, 12)
        .frame(height: Self.headerHeight)
        .background(NotepadHeaderOpenHandCursor())
        // The whole header (title included; the buttons keep their clicks)
        // is the handle for moving the window anywhere on screen. A SwiftUI
        // gesture, because an AppKit view behind SwiftUI content only gets
        // the clicks nothing in front of it claims.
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

    private var lines: some View {
        ScrollViewReader { scrollViewProxy in
            ScrollView(.vertical, showsIndicators: measuredContentHeight > maximumContentHeight) {
                VStack(spacing: 0) {
                    NotepadContentView(markdownLines: notepadPanelModel.markdownLines, animatesNewLines: true)
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomOfLinesIdentifier)
                }
                .padding(Self.contentPadding)
                .background(
                    GeometryReader { contentGeometry in
                        Color.clear.preference(key: NotepadContentHeightPreferenceKey.self, value: contentGeometry.size.height)
                    }
                )
            }
            .frame(height: visibleContentHeight)
            .onPreferenceChange(NotepadContentHeightPreferenceKey.self) { contentHeight in
                measuredContentHeight = contentHeight
            }
            .onChange(of: notepadPanelModel.markdownLines.count) {
                // Follow the writing, like a teacher's hand moving down the page.
                withAnimation(DS.Motion.animation(DS.Motion.base, reduceMotion: reduceMotion)) {
                    scrollViewProxy.scrollTo(Self.bottomOfLinesIdentifier, anchor: .bottom)
                }
            }
        }
    }

    private static let bottomOfLinesIdentifier = "notepad-bottom-of-lines"
}

/// Shows an open hand over the header so it reads as something you can
/// grab. Only sets the cursor: it never takes clicks (the header's drag
/// gesture moves the window). Cards on screen use it too.
struct NotepadHeaderOpenHandCursor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        OpenHandCursorView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.window?.invalidateCursorRects(for: nsView)
    }

    private final class OpenHandCursorView: NSView {
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}

private struct NotepadContentHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// MARK: - In Chat

/// The notepad a reply wrote, shown whole under that reply in chat.
struct SavedNotepadCard: View {
    let notepad: SavedNotepad

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "note.text")
                    .font(DS.Typography.interface(size: 11, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                Text(notepad.title)
                    .font(DS.Typography.interface(size: 13, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                NotepadCopyButton(notepad: notepad)
            }
            NotepadContentView(markdownLines: notepad.markdownLines)
        }
        .padding(12)
        .frame(maxWidth: 520, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                .fill(DS.Colors.contrastTint.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 1)
        )
    }
}
