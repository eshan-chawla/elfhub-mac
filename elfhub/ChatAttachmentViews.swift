//
//  ChatAttachmentViews.swift
//  elfhub
//
//  The chat's attachments on screen: chips for the files in the composer
//  (each with a remove button) and under a question (a thumbnail for an
//  image, an icon for a document, and how it went — "Stopped at page 8 of
//  20"). Clicking a chip opens a Quick Look preview over the chat; its
//  right-click menu reveals the kept copy in Finder. Also: the composer's
//  paperclip (a file picker), and pasting an image or a copied file with
//  Command + V while the composer has the keyboard.
//

import AppKit
import Quartz
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Chip

/// One attachment: its picture or icon, its name and a short line under it.
struct ChatAttachmentChip: View {
    let attachment: ChatAttachment
    /// Made once, never decoded while drawing the chip.
    let thumbnail: CGImage?
    /// "Stopped at page 8 of 20", or the kind and size.
    let detailText: String
    let onOpen: (() -> Void)?
    var onRemove: (() -> Void)? = nil
    var onRevealInFinder: (() -> Void)? = nil

    @State private var isHovered = false
    @State private var isRemoveButtonHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: { onOpen?() }) {
                HStack(spacing: 8) {
                    preview
                    VStack(alignment: .leading, spacing: 1) {
                        Text(attachment.displayName)
                            .font(DS.Typography.interface(size: 12, weight: .medium))
                            .foregroundColor(DS.Colors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(detailText)
                            .font(DS.Typography.interface(size: 11))
                            .foregroundColor(attachment.deliveryNote == nil ? DS.Colors.textTertiary : DS.Colors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(Text(detailText))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(onOpen == nil)
            .pointerCursor(isEnabled: onOpen != nil)
            .help(onOpen == nil
                  ? String(localized: "This file is no longer kept", comment: "Chat attachment chip tooltip when its file is gone.")
                  : String(localized: "Preview", comment: "Chat attachment chip tooltip: opens a preview."))

            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(DS.Typography.interface(size: 10, weight: .semibold))
                        // Hovered, it darkens on a wash, so it reads as its own button inside the chip.
                        .foregroundColor(isRemoveButtonHovered ? DS.Colors.textPrimary : DS.Colors.textTertiary)
                        .frame(width: 18, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                                .fill(isRemoveButtonHovered ? DS.Colors.hoverWash : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isRemoveButtonHovered = $0 }
                .pointerCursor()
                .help("Remove")
                .accessibilityLabel("Remove \(attachment.displayName)")
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, onRemove == nil ? 10 : 6)
        .padding(.vertical, 6)
        .frame(maxWidth: 260, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                .fill(isHovered && onOpen != nil ? DS.Colors.hoverWash : Color.clear)
        )
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                .fill(DS.Colors.surface2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
        )
        .onHover { isHovered = $0 }
        .contextMenu {
            if let onOpen {
                Button("Preview", action: onOpen)
            }
            if let onRevealInFinder {
                Button("Show in Finder", action: onRevealInFinder)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(attachment.displayName), \(detailText)")
    }

    @ViewBuilder
    private var preview: some View {
        if let thumbnail {
            Image(decorative: thumbnail, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous))
        } else {
            Image(systemName: attachment.kind.symbolName)
                .font(DS.Typography.interface(size: 13, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(DS.Colors.surface1)
                )
        }
    }

    /// The kind and size ("PDF · 2.1 MB") when nothing went wrong.
    static func detailText(for attachment: ChatAttachment) -> String {
        if let deliveryNote = attachment.deliveryNote { return deliveryNote }
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(attachment.byteCount), countStyle: .file)
        return "\(attachment.kind.readableName) · \(sizeText)"
    }
}

// MARK: - Preview

/// What a chip asked to show, in a sheet over the chat.
struct ChatAttachmentPreviewRequest: Identifiable {
    let id = UUID()
    let title: String
    let kind: ChatAttachmentKind
    let target: ChatAttachmentPreviewTarget
}

/// How a file is previewed. Quick Look renders HTML (a .html file is read as
/// text) and Markdown with WebKit, and Word by way of HTML, so a page could
/// fetch a picture from the web while it shows — and elfhub makes no request
/// the user didn't set up. Those kinds are shown as their plain text instead.
nonisolated enum ChatAttachmentPreviewStyle: Equatable, Sendable {
    case quickLook
    case plainText

    static func style(for kind: ChatAttachmentKind) -> ChatAttachmentPreviewStyle {
        switch kind {
        case .plainText, .markdown, .wordDocument: return .plainText
        case .image, .pdf, .commaSeparatedValues, .richText: return .quickLook
        }
    }
}

/// A text, Markdown or Word file's text, for its preview: read on this Mac
/// off the main thread (AttachedDocumentTextReader), as rows short enough to
/// draw quickly — a long line is split over rows, never cut.
nonisolated enum ChatAttachmentPlainTextPreview {
    static let maximumCharactersPerRow = 2_000

    static func rows(fromData fileData: Data, kind: ChatAttachmentKind) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            guard case let .success(reading) = AttachedDocumentTextReader.read(data: fileData, kind: kind) else { return [] }
            return reading.units.flatMap(splitIntoRows)
        }.value
    }

    /// The file's bytes for the preview: a kept or original file is read as
    /// an ordinary file within the document limit.
    static func rows(for previewTarget: ChatAttachmentPreviewTarget, kind: ChatAttachmentKind) async -> [String] {
        switch previewTarget {
        case let .imageData(fileData):
            return await rows(fromData: fileData, kind: kind)
        case let .file(fileURL):
            let fileData = await Task.detached(priority: .userInitiated) {
                try? ChatAttachmentFileReading.readRegularFile(
                    at: fileURL,
                    maximumByteCount: ChatAttachmentLimits.maximumDocumentFileSizeInBytes
                ).get().data
            }.value
            guard let fileData else { return [] }
            return await rows(fromData: fileData, kind: kind)
        }
    }

    private static func splitIntoRows(_ line: String) -> [String] {
        guard line.count > maximumCharactersPerRow else { return [line] }
        var rows: [String] = []
        var remainingText = Substring(line)
        while !remainingText.isEmpty {
            rows.append(String(remainingText.prefix(maximumCharactersPerRow)))
            remainingText = remainingText.dropFirst(maximumCharactersPerRow)
        }
        return rows
    }
}

/// Quick Look's own view of the file (PDF, Word, spreadsheet, text, image),
/// or a pasted image that has no file. Esc or Done closes it.
struct ChatAttachmentPreviewSheet: View {
    let previewRequest: ChatAttachmentPreviewRequest

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(previewRequest.title)
                    .font(DS.Typography.interface(size: 13, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                if case let .file(fileURL) = previewRequest.target {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                    }
                    .buttonStyle(DSButtonStyle(kind: .secondary, size: .small))
                    .pointerCursor()
                }

                Button("Done") { dismiss() }
                    .buttonStyle(DSButtonStyle(kind: .primary, size: .small))
                    .keyboardShortcut(.cancelAction)
                    .pointerCursor()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider().background(DS.Colors.borderSubtle)

            switch (ChatAttachmentPreviewStyle.style(for: previewRequest.kind), previewRequest.target) {
            case (.plainText, _):
                ChatAttachmentPlainTextPreviewView(previewTarget: previewRequest.target, kind: previewRequest.kind)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let (.quickLook, .file(fileURL)):
                QuickLookFilePreview(fileURL: fileURL, title: previewRequest.title)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let (.quickLook, .imageData(imageData)):
                if let image = NSImage(data: imageData) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Text("This image can't be shown.")
                        .font(DS.Typography.interface(size: 13))
                        .foregroundColor(DS.Colors.textTertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 640, idealWidth: 860, minHeight: 420, idealHeight: 640)
        .background(DS.Colors.background)
    }
}

/// A text, Markdown or Word file's plain text, never rendered (see
/// ChatAttachmentPreviewStyle), selectable, drawn a row at a time.
private struct ChatAttachmentPlainTextPreviewView: View {
    let previewTarget: ChatAttachmentPreviewTarget
    let kind: ChatAttachmentKind

    @State private var previewRows: [String]?

    var body: some View {
        Group {
            if let previewRows, !previewRows.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(previewRows.indices, id: \.self) { rowIndex in
                            Text(previewRows[rowIndex].isEmpty ? " " : previewRows[rowIndex])
                                .font(kind == .wordDocument ? DS.Typography.body : DS.Typography.code)
                                .foregroundColor(DS.Colors.textPrimary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(16)
                }
            } else {
                Text(previewRows == nil
                     ? String(localized: "Reading…", comment: "Attachment preview sheet while the file is read.")
                     : String(localized: "This file has no text to show.", comment: "Attachment preview sheet for a file without text."))
                    .font(DS.Typography.interface(size: 13))
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            previewRows = await ChatAttachmentPlainTextPreview.rows(for: previewTarget, kind: kind)
        }
    }
}

/// Quick Look's preview view, given the file's own name as its title (the
/// kept copy is named by its id).
private struct QuickLookFilePreview: NSViewRepresentable {
    let fileURL: URL
    let title: String

    final class PreviewItem: NSObject, QLPreviewItem {
        let previewItemURL: URL?
        let previewItemTitle: String?

        init(fileURL: URL, title: String) {
            previewItemURL = fileURL
            previewItemTitle = title
        }
    }

    func makeNSView(context: Context) -> QLPreviewView {
        let previewView = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        previewView.autostarts = true
        previewView.previewItem = PreviewItem(fileURL: fileURL, title: title)
        return previewView
    }

    func updateNSView(_ previewView: QLPreviewView, context: Context) {
        if (previewView.previewItem as? PreviewItem)?.previewItemURL != fileURL {
            previewView.previewItem = PreviewItem(fileURL: fileURL, title: title)
        }
    }

    static func dismantleNSView(_ previewView: QLPreviewView, coordinator: ()) {
        previewView.close()
    }
}

// MARK: - Under a question

/// A question's files, under its bubble. A file no longer kept (the chat
/// wasn't saved, and elfhub has quit since) still shows, without a preview.
struct ChatMessageAttachmentList: View {
    let attachments: [ChatAttachment]
    let conversationIdentifier: UUID
    let attachmentStore: ChatAttachmentStore
    let onOpenPreview: (ChatAttachmentPreviewRequest) -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ForEach(attachments) { attachment in
                ChatMessageAttachmentChip(
                    attachment: attachment,
                    conversationIdentifier: conversationIdentifier,
                    attachmentStore: attachmentStore,
                    onOpenPreview: onOpenPreview
                )
            }
        }
    }
}

/// One of a question's files. Its picture is made off the main thread the
/// first time it shows, and kept (ChatAttachmentStore); whether its file is
/// still there is asked of the disk once.
private struct ChatMessageAttachmentChip: View {
    let attachment: ChatAttachment
    let conversationIdentifier: UUID
    let attachmentStore: ChatAttachmentStore
    let onOpenPreview: (ChatAttachmentPreviewRequest) -> Void

    @State private var loadedThumbnail: CGImage?

    var body: some View {
        let previewTarget = attachmentStore.previewTarget(for: attachment, inConversationWithIdentifier: conversationIdentifier)
        let savedFileURL = attachmentStore.savedFileURL(for: attachment, inConversationWithIdentifier: conversationIdentifier)
        ChatAttachmentChip(
            attachment: attachment,
            thumbnail: loadedThumbnail ?? attachmentStore.cachedThumbnail(for: attachment, inConversationWithIdentifier: conversationIdentifier),
            detailText: previewTarget == nil && attachment.deliveryNote == nil
                ? String(localized: "No longer kept on this Mac", comment: "Chat attachment chip detail when its file was removed.")
                : ChatAttachmentChip.detailText(for: attachment),
            onOpen: previewTarget.map { previewTarget in
                { onOpenPreview(ChatAttachmentPreviewRequest(title: attachment.displayName, kind: attachment.kind, target: previewTarget)) }
            },
            onRevealInFinder: savedFileURL.map { savedFileURL in
                { NSWorkspace.shared.activateFileViewerSelecting([savedFileURL]) }
            }
        )
        .task(id: attachment.id) {
            guard attachment.kind.isImage,
                  attachmentStore.cachedThumbnail(for: attachment, inConversationWithIdentifier: conversationIdentifier) == nil else { return }
            loadedThumbnail = await attachmentStore.loadThumbnail(for: attachment, inConversationWithIdentifier: conversationIdentifier)
        }
    }
}

// MARK: - In the composer

/// The files waiting to go with the next message, each removable.
struct ChatComposerAttachmentStrip: View {
    let pendingAttachments: [PendingChatAttachment]
    let onRemove: (UUID) -> Void
    let onOpenPreview: (ChatAttachmentPreviewRequest) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pendingAttachments) { pendingAttachment in
                    ChatAttachmentChip(
                        attachment: pendingAttachment.attachment,
                        // Made at intake: typing never decodes an image.
                        thumbnail: pendingAttachment.thumbnail,
                        detailText: ChatAttachmentChip.detailText(for: pendingAttachment.attachment),
                        onOpen: Self.previewTarget(for: pendingAttachment).map { previewTarget in
                            {
                                onOpenPreview(ChatAttachmentPreviewRequest(
                                    title: pendingAttachment.attachment.displayName,
                                    kind: pendingAttachment.attachment.kind,
                                    target: previewTarget
                                ))
                            }
                        },
                        onRemove: { onRemove(pendingAttachment.id) }
                    )
                }
            }
        }
    }

    /// The user's own file, or a pasted image's bytes; nothing is written to preview it.
    static func previewTarget(for pendingAttachment: PendingChatAttachment) -> ChatAttachmentPreviewTarget? {
        if let originalFileURL = pendingAttachment.originalFileURL { return .file(originalFileURL) }
        return pendingAttachment.attachment.kind.isImage ? .imageData(pendingAttachment.data) : nil
    }
}

/// The composer's paperclip: picks files to attach.
struct ChatComposerAttachButton: View {
    let isEnabled: Bool
    let onPickFiles: ([URL]) -> Void

    @State private var isHovered = false

    var body: some View {
        let showsHover = isHovered && isEnabled
        Button(action: pickFiles) {
            Image(systemName: "paperclip")
                .font(DS.Typography.interface(size: 13, weight: .medium))
                // Hovered, it darkens on a wash, like the composer's other quiet controls.
                .foregroundColor(showsHover ? DS.Colors.textPrimary : DS.Colors.textTertiary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                        .fill(showsHover ? DS.Colors.hoverWash : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .disabled(!isEnabled)
        .pointerCursor(isEnabled: isEnabled)
        .help("Attach images or documents (up to \(ChatAttachmentLimits.maximumAttachmentsPerMessage)), or drop or paste them here")
        .accessibilityLabel("Attach files")
    }

    private func pickFiles() {
        let openPanel = NSOpenPanel()
        openPanel.allowsMultipleSelection = true
        openPanel.canChooseDirectories = false
        openPanel.canChooseFiles = true
        openPanel.allowedContentTypes = ChatAttachmentKind.pickableContentTypes
        openPanel.prompt = String(localized: "Attach", comment: "Open panel button for attaching files to a chat message.")
        openPanel.begin { response in
            guard response == .OK else { return }
            onPickFiles(openPanel.urls)
        }
    }
}

// MARK: - Dropping and pasting

/// One thing dropped on the composer: a file from Finder, or an image
/// dragged out of another app.
nonisolated enum ChatAttachmentDroppedItem: Equatable, Sendable {
    case fileURL(URL)
    case imageData(Data)
}

enum ChatAttachmentDropReader {
    static let acceptedTypes: [UTType] = [.fileURL, .image]

    /// Files dropped from Finder, or an image dragged out of another app.
    /// Everything dropped together is gathered first and handed over in one
    /// call, in the order dropped, so the composer takes them as one batch
    /// and its notice names every file left out.
    static func readDroppedItems(
        _ itemProviders: [NSItemProvider],
        onDroppedItems: @escaping @MainActor ([ChatAttachmentDroppedItem]) -> Void
    ) -> Bool {
        let acceptedItemProviders = itemProviders.filter { itemProvider in
            itemProvider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                || itemProvider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        }
        guard !acceptedItemProviders.isEmpty else { return false }
        Task { @MainActor in
            let droppedItems = await droppedItems(from: acceptedItemProviders)
            guard !droppedItems.isEmpty else { return }
            onDroppedItems(droppedItems)
        }
        return true
    }

    /// What each provider holds, in the providers' order; one that can't be
    /// read is skipped.
    static func droppedItems(from itemProviders: [NSItemProvider]) async -> [ChatAttachmentDroppedItem] {
        var droppedItems: [ChatAttachmentDroppedItem] = []
        for itemProvider in itemProviders {
            if itemProvider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                if let droppedFileURL = await droppedFileURL(from: itemProvider) {
                    droppedItems.append(.fileURL(droppedFileURL))
                }
            } else if itemProvider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                if let droppedImageData = await droppedImageData(from: itemProvider) {
                    droppedItems.append(.imageData(droppedImageData))
                }
            }
        }
        return droppedItems
    }

    /// Finder hands a file URL as a URL or as its data representation.
    private static func droppedFileURL(from itemProvider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            itemProvider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { loadedItem, _ in
                if let loadedURL = loadedItem as? URL {
                    continuation.resume(returning: loadedURL)
                } else if let loadedURLData = loadedItem as? Data {
                    continuation.resume(returning: URL(dataRepresentation: loadedURLData, relativeTo: nil))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func droppedImageData(from itemProvider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = itemProvider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { droppedImageData, _ in
                continuation.resume(returning: droppedImageData)
            }
        }
    }
}

/// Command + V in the composer: a copied file (Finder) or a copied image (a
/// screenshot) is attached instead of pasted as text. Text on the clipboard
/// is always pasted as text. Watches only the window the composer is in.
struct ChatComposerPasteWatcher: ViewModifier {
    let isComposerFocused: Bool
    let onPasteFiles: ([URL]) -> Void
    let onPasteImage: (Data) -> Void

    @State private var pasteWatcher = PasteWatcher()

    func body(content: Content) -> some View {
        content
            .background(HostWindowReader { hostWindow in pasteWatcher.hostWindow = hostWindow })
            .onAppear {
                pasteWatcher.isComposerFocused = isComposerFocused
                pasteWatcher.onPasteFiles = onPasteFiles
                pasteWatcher.onPasteImage = onPasteImage
                pasteWatcher.start()
            }
            .onDisappear { pasteWatcher.stop() }
            .onChange(of: isComposerFocused) { newValue in pasteWatcher.isComposerFocused = newValue }
    }

    @MainActor
    final class PasteWatcher {
        weak var hostWindow: NSWindow?
        var isComposerFocused = false
        var onPasteFiles: ([URL]) -> Void = { _ in }
        var onPasteImage: (Data) -> Void = { _ in }
        private var eventMonitor: Any?

        func start() {
            guard eventMonitor == nil else { return }
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] keyEvent in
                guard let self, self.handlesPaste(keyEvent) else { return keyEvent }
                return nil
            }
        }

        func stop() {
            if let eventMonitor {
                NSEvent.removeMonitor(eventMonitor)
            }
            eventMonitor = nil
        }

        private func handlesPaste(_ keyEvent: NSEvent) -> Bool {
            guard isComposerFocused,
                  let hostWindow, keyEvent.window === hostWindow,
                  keyEvent.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  keyEvent.charactersIgnoringModifiers?.lowercased() == "v" else { return false }
            let pasteboard = NSPasteboard.general
            if let copiedFileURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
               !copiedFileURLs.isEmpty {
                onPasteFiles(copiedFileURLs)
                return true
            }
            // Text wins: only a clipboard with an image and no text is attached.
            guard pasteboard.string(forType: .string) == nil,
                  let copiedImageData = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) else { return false }
            onPasteImage(copiedImageData)
            return true
        }
    }
}

/// Hands the window a view is in to `onWindow` once it's in one.
private struct HostWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let windowReadingView = NSView()
        DispatchQueue.main.async { onWindow(windowReadingView.window) }
        return windowReadingView
    }

    func updateNSView(_ windowReadingView: NSView, context: Context) {
        DispatchQueue.main.async { onWindow(windowReadingView.window) }
    }
}
