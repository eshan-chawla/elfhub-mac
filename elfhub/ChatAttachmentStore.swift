//
//  ChatAttachmentStore.swift
//  elfhub
//
//  Keeps the files attached to a chat's questions beside the chat, and
//  follows "Save chats": while chats are saved, each file is copied to
//  Conversations/Attachments/<conversation id>/<attachment id>.<ext> (the
//  chat's JSON holds only that file name, never a path); while they aren't,
//  the bytes stay in memory for the session and are gone when elfhub quits.
//  Turning saving on writes the session's files too, as it does the chats.
//  Deleting a chat deletes its folder. Owned by ChatConversationStore, the
//  only code that touches the folder.
//

import AppKit
import Foundation
import ImageIO

/// What a chip opens: a file Quick Look can show, or (an unsaved pasted
/// image, which has no file) the image itself.
enum ChatAttachmentPreviewTarget: Equatable {
    case file(URL)
    case imageData(Data)
}

@MainActor
final class ChatAttachmentStore {
    let rootDirectoryURL: URL
    /// Set by ChatConversationStore from "Save chats".
    var isSavingToDisk: Bool

    /// A file kept only for this session (chats aren't saved, or the write
    /// failed). The original file's location is kept for its preview, in
    /// memory only.
    private struct AttachmentKeptInMemory {
        let attachment: ChatAttachment
        let data: Data
        let originalFileURL: URL?
    }

    private var attachmentsKeptInMemoryByConversation: [UUID: [UUID: AttachmentKeptInMemory]] = [:]
    /// Chips redraw with every streamed word; a thumbnail is made once.
    private var thumbnailCache: [UUID: NSImage] = [:]

    init(rootDirectoryURL: URL, isSavingToDisk: Bool) {
        self.rootDirectoryURL = rootDirectoryURL
        self.isSavingToDisk = isSavingToDisk
    }

    // MARK: Keeping

    /// Keeps a sent file with its chat: on disk while chats are saved, else
    /// in memory. A write that fails keeps it in memory, so the turn still
    /// has it.
    func keep(_ pendingAttachment: PendingChatAttachment, inConversationWithIdentifier conversationIdentifier: UUID) {
        if isSavingToDisk, write(pendingAttachment.data, of: pendingAttachment.attachment, inConversationWithIdentifier: conversationIdentifier) {
            return
        }
        attachmentsKeptInMemoryByConversation[conversationIdentifier, default: [:]][pendingAttachment.id] = AttachmentKeptInMemory(
            attachment: pendingAttachment.attachment,
            data: pendingAttachment.data,
            originalFileURL: pendingAttachment.originalFileURL
        )
    }

    /// "Save chats" was turned on: the files kept in memory this session are
    /// written beside their chats.
    func writeAttachmentsKeptInMemoryToDisk() {
        for (conversationIdentifier, attachmentsKeptInMemory) in attachmentsKeptInMemoryByConversation {
            for (attachmentIdentifier, attachmentKeptInMemory) in attachmentsKeptInMemory
            where write(attachmentKeptInMemory.data, of: attachmentKeptInMemory.attachment, inConversationWithIdentifier: conversationIdentifier) {
                attachmentsKeptInMemoryByConversation[conversationIdentifier]?[attachmentIdentifier] = nil
            }
        }
    }

    private func write(_ fileData: Data, of attachment: ChatAttachment, inConversationWithIdentifier conversationIdentifier: UUID) -> Bool {
        let conversationDirectoryURL = directoryURL(forConversationIdentifier: conversationIdentifier)
        do {
            try FileManager.default.createDirectory(at: conversationDirectoryURL, withIntermediateDirectories: true)
            try fileData.write(to: conversationDirectoryURL.appendingPathComponent(attachment.storedFileName), options: .atomic)
            return true
        } catch {
            print("⚠️ Chat attachments: couldn't save a file: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: Reading

    /// The file's bytes, from memory or disk; nil when it's gone (deleted,
    /// or kept only in memory by an earlier session).
    func data(for attachment: ChatAttachment, inConversationWithIdentifier conversationIdentifier: UUID) -> Data? {
        if let attachmentKeptInMemory = attachmentsKeptInMemoryByConversation[conversationIdentifier]?[attachment.id] {
            return attachmentKeptInMemory.data
        }
        guard let savedFileURL = savedFileURL(for: attachment, inConversationWithIdentifier: conversationIdentifier) else { return nil }
        return try? Data(contentsOf: savedFileURL)
    }

    /// The saved copy beside the chat, when there is one.
    func savedFileURL(for attachment: ChatAttachment, inConversationWithIdentifier conversationIdentifier: UUID) -> URL? {
        // Only ever a plain name inside the chat's folder, even from a chat file edited by hand.
        guard !attachment.storedFileName.contains("/"), !attachment.storedFileName.hasPrefix(".") else { return nil }
        let savedFileURL = directoryURL(forConversationIdentifier: conversationIdentifier).appendingPathComponent(attachment.storedFileName)
        return FileManager.default.fileExists(atPath: savedFileURL.path) ? savedFileURL : nil
    }

    /// What clicking the chip opens: the saved copy; else, for a file kept in
    /// memory, the user's own original (nothing is written to show it) or a
    /// pasted image's bytes. Nil when nothing is left to show.
    func previewTarget(for attachment: ChatAttachment, inConversationWithIdentifier conversationIdentifier: UUID) -> ChatAttachmentPreviewTarget? {
        if let savedFileURL = savedFileURL(for: attachment, inConversationWithIdentifier: conversationIdentifier) {
            return .file(savedFileURL)
        }
        guard let attachmentKeptInMemory = attachmentsKeptInMemoryByConversation[conversationIdentifier]?[attachment.id] else { return nil }
        if let originalFileURL = attachmentKeptInMemory.originalFileURL, FileManager.default.fileExists(atPath: originalFileURL.path) {
            return .file(originalFileURL)
        }
        return attachment.kind.isImage ? .imageData(attachmentKeptInMemory.data) : nil
    }

    /// A small picture of an image attachment for its chip.
    func thumbnail(for attachment: ChatAttachment, inConversationWithIdentifier conversationIdentifier: UUID) -> NSImage? {
        guard attachment.kind.isImage else { return nil }
        if let cachedThumbnail = thumbnailCache[attachment.id] { return cachedThumbnail }
        guard let imageData = data(for: attachment, inConversationWithIdentifier: conversationIdentifier),
              let thumbnail = Self.thumbnail(fromImageData: imageData) else { return nil }
        thumbnailCache[attachment.id] = thumbnail
        return thumbnail
    }

    static func thumbnail(fromImageData imageData: Data, maximumPixelSize: Int = 160) -> NSImage? {
        guard let imageSource = CGImageSourceCreateWithData(imageData as CFData, nil) else { return nil }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
        ]
        guard let thumbnailImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbnailOptions as CFDictionary) else { return nil }
        return NSImage(cgImage: thumbnailImage, size: NSSize(width: thumbnailImage.width, height: thumbnailImage.height))
    }

    // MARK: Deleting

    func deleteAttachments(ofConversationWithIdentifier conversationIdentifier: UUID) {
        attachmentsKeptInMemoryByConversation[conversationIdentifier] = nil
        try? FileManager.default.removeItem(at: directoryURL(forConversationIdentifier: conversationIdentifier))
    }

    func deleteAllAttachments() {
        attachmentsKeptInMemoryByConversation.removeAll()
        thumbnailCache.removeAll()
        try? FileManager.default.removeItem(at: rootDirectoryURL)
    }

    private func directoryURL(forConversationIdentifier conversationIdentifier: UUID) -> URL {
        rootDirectoryURL.appendingPathComponent(conversationIdentifier.uuidString, isDirectory: true)
    }
}
