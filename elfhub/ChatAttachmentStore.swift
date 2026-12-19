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
nonisolated enum ChatAttachmentPreviewTarget: Equatable, Sendable {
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
    /// Chips redraw with every streamed word: a thumbnail is made once (at
    /// intake, or off the main thread for a kept file), by chat, so deleting
    /// a chat forgets its thumbnails too.
    private var thumbnailCacheByConversation: [UUID: [UUID: CGImage]] = [:]
    /// Whether a file is there, by path, asked of the disk once: chips redraw
    /// with every streamed word. Kept current by the store's own writes and
    /// deletes.
    private var fileExistsByPath: [String: Bool] = [:]
    private let fileExists: (String) -> Bool

    init(
        rootDirectoryURL: URL,
        isSavingToDisk: Bool,
        fileExists: @escaping (String) -> Bool = { filePath in FileManager.default.fileExists(atPath: filePath) }
    ) {
        self.rootDirectoryURL = rootDirectoryURL
        self.isSavingToDisk = isSavingToDisk
        self.fileExists = fileExists
    }

    // MARK: Keeping

    /// Keeps a sent file with its chat: on disk while chats are saved, else
    /// in memory. A write that fails keeps it in memory, so the turn still
    /// has it.
    func keep(_ pendingAttachment: PendingChatAttachment, inConversationWithIdentifier conversationIdentifier: UUID) {
        if let thumbnail = pendingAttachment.thumbnail {
            thumbnailCacheByConversation[conversationIdentifier, default: [:]][pendingAttachment.id] = thumbnail
        }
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
            let savedFileURL = conversationDirectoryURL.appendingPathComponent(attachment.storedFileName)
            try fileData.write(to: savedFileURL, options: .atomic)
            fileExistsByPath[savedFileURL.path] = true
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
        return cachedFileExists(atPath: savedFileURL.path) ? savedFileURL : nil
    }

    private func cachedFileExists(atPath filePath: String) -> Bool {
        if let knownAnswer = fileExistsByPath[filePath] { return knownAnswer }
        let answer = fileExists(filePath)
        fileExistsByPath[filePath] = answer
        return answer
    }

    /// What clicking the chip opens: the saved copy; else, for a file kept in
    /// memory, the user's own original (nothing is written to show it) or a
    /// pasted image's bytes. Nil when nothing is left to show.
    func previewTarget(for attachment: ChatAttachment, inConversationWithIdentifier conversationIdentifier: UUID) -> ChatAttachmentPreviewTarget? {
        if let savedFileURL = savedFileURL(for: attachment, inConversationWithIdentifier: conversationIdentifier) {
            return .file(savedFileURL)
        }
        guard let attachmentKeptInMemory = attachmentsKeptInMemoryByConversation[conversationIdentifier]?[attachment.id] else { return nil }
        if let originalFileURL = attachmentKeptInMemory.originalFileURL, cachedFileExists(atPath: originalFileURL.path) {
            return .file(originalFileURL)
        }
        return attachment.kind.isImage ? .imageData(attachmentKeptInMemory.data) : nil
    }

    /// The chat's attachments as its reply cards may name them, from its
    /// own messages only: each by the name the model reads, where its saved
    /// copy is or its bytes kept in memory. A name two of the chat's files
    /// share (even one no longer kept) is left out, so a card naming it
    /// shows as text; a file that's gone is left out too.
    func replyCardAttachments(of conversation: ChatConversation) -> [ReplyCardChatAttachment] {
        let chatsAttachments = conversation.messages
            .filter { $0.role == .user }
            .flatMap(\.attachments)
        var attachmentCountByName: [String: Int] = [:]
        for attachment in chatsAttachments {
            attachmentCountByName[attachment.modelFacingName, default: 0] += 1
        }
        return chatsAttachments
            .filter { attachmentCountByName[$0.modelFacingName] == 1 }
            .compactMap { attachment -> ReplyCardChatAttachment? in
                if let savedFileURL = savedFileURL(for: attachment, inConversationWithIdentifier: conversation.id) {
                    return ReplyCardChatAttachment(
                        identifier: attachment.id,
                        modelFacingName: attachment.modelFacingName,
                        location: .savedFile(savedFileURL)
                    )
                }
                guard let attachmentKeptInMemory = attachmentsKeptInMemoryByConversation[conversation.id]?[attachment.id] else { return nil }
                return ReplyCardChatAttachment(
                    identifier: attachment.id,
                    modelFacingName: attachment.modelFacingName,
                    location: .keptInMemory(
                        bytes: ReplyCardAttachmentBytes(data: attachmentKeptInMemory.data),
                        originalFileURL: attachmentKeptInMemory.originalFileURL
                    )
                )
            }
    }

    /// An image attachment's chip picture, if it's been made: never decodes
    /// anything, so a chip can ask on every redraw.
    func cachedThumbnail(for attachment: ChatAttachment, inConversationWithIdentifier conversationIdentifier: UUID) -> CGImage? {
        thumbnailCacheByConversation[conversationIdentifier]?[attachment.id]
    }

    /// Makes an image attachment's chip picture off the main thread (read
    /// from memory or its kept copy), once; nil for a document, a file no
    /// longer kept, or an image over the pixel limit.
    func loadThumbnail(for attachment: ChatAttachment, inConversationWithIdentifier conversationIdentifier: UUID) async -> CGImage? {
        guard attachment.kind.isImage else { return nil }
        if let cachedThumbnail = cachedThumbnail(for: attachment, inConversationWithIdentifier: conversationIdentifier) {
            return cachedThumbnail
        }
        let imageDataKeptInMemory = attachmentsKeptInMemoryByConversation[conversationIdentifier]?[attachment.id]?.data
        let savedFileURL = imageDataKeptInMemory == nil
            ? savedFileURL(for: attachment, inConversationWithIdentifier: conversationIdentifier)
            : nil
        guard imageDataKeptInMemory != nil || savedFileURL != nil else { return nil }
        let thumbnail = await Task.detached(priority: .utility) { () -> CGImage? in
            let savedImageData = savedFileURL.flatMap { savedFileURL in
                try? ChatAttachmentFileReading.readRegularFile(
                    at: savedFileURL,
                    maximumByteCount: ChatAttachmentLimits.maximumImageFileSizeInBytes
                ).get().data
            }
            guard let imageData = imageDataKeptInMemory ?? savedImageData else { return nil }
            return ChatAttachmentImageSafety.thumbnail(fromImageData: imageData)
        }.value
        if let thumbnail {
            thumbnailCacheByConversation[conversationIdentifier, default: [:]][attachment.id] = thumbnail
        }
        return thumbnail
    }

    // MARK: Deleting

    func deleteAttachments(ofConversationWithIdentifier conversationIdentifier: UUID) {
        attachmentsKeptInMemoryByConversation[conversationIdentifier] = nil
        thumbnailCacheByConversation[conversationIdentifier] = nil
        let conversationDirectoryURL = directoryURL(forConversationIdentifier: conversationIdentifier)
        try? FileManager.default.removeItem(at: conversationDirectoryURL)
        let conversationDirectoryPathPrefix = conversationDirectoryURL.path + "/"
        fileExistsByPath = fileExistsByPath.filter { !$0.key.hasPrefix(conversationDirectoryPathPrefix) }
    }

    func deleteAllAttachments() {
        attachmentsKeptInMemoryByConversation.removeAll()
        thumbnailCacheByConversation.removeAll()
        fileExistsByPath.removeAll()
        try? FileManager.default.removeItem(at: rootDirectoryURL)
    }

    private func directoryURL(forConversationIdentifier conversationIdentifier: UUID) -> URL {
        rootDirectoryURL.appendingPathComponent(conversationIdentifier.uuidString, isDirectory: true)
    }
}
