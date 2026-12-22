//
//  ChatAttachmentStore.swift
//  elfhub
//
//  Keeps the files attached to a question beside the question, and follows
//  "Save chats": while its stream is saved, each file is copied to
//  Streams/<elf id>/Attachments/<message id>/<attachment id>.<ext> (the
//  message holds only that file name, never a path), so deleting the message
//  or clearing the stream takes it; while it isn't, the bytes stay in memory
//  for the session and are gone when elfhub quits. Owned by
//  ChatConversationStore.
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

/// The question a file was attached to: which stream, which message.
nonisolated struct ChatAttachmentOwner: Hashable, Sendable {
    let streamIdentifier: String
    let messageIdentifier: UUID
}

@MainActor
final class ChatAttachmentStore {
    /// Where a stream's message folders go while it is saved; nil while it lives in memory ("Save chats" off).
    private let attachmentsDirectoryURL: (_ streamIdentifier: String) -> URL?

    /// A file kept only for this session (chats aren't saved, or the write
    /// failed). The original file's location is kept for its preview, in
    /// memory only.
    private struct AttachmentKeptInMemory {
        let attachment: ChatAttachment
        let data: Data
        let originalFileURL: URL?
    }

    private var attachmentsKeptInMemoryByOwner: [ChatAttachmentOwner: [UUID: AttachmentKeptInMemory]] = [:]
    /// Chips redraw with every streamed word: a thumbnail is made once (at
    /// intake, or off the main thread for a kept file), by message, so
    /// deleting a message forgets its thumbnails too.
    private var thumbnailCacheByOwner: [ChatAttachmentOwner: [UUID: CGImage]] = [:]
    /// Whether a file is there, by path, asked of the disk once: chips redraw
    /// with every streamed word. Kept current by the store's own writes and
    /// deletes.
    private var fileExistsByPath: [String: Bool] = [:]
    private let fileExists: (String) -> Bool

    init(
        attachmentsDirectoryURL: @escaping (_ streamIdentifier: String) -> URL?,
        fileExists: @escaping (String) -> Bool = { filePath in FileManager.default.fileExists(atPath: filePath) }
    ) {
        self.attachmentsDirectoryURL = attachmentsDirectoryURL
        self.fileExists = fileExists
    }

    // MARK: Keeping

    /// Keeps a sent file with its question: on disk while its stream is
    /// saved, else in memory. A write that fails keeps it in memory, so the
    /// turn still has it.
    func keep(_ pendingAttachment: PendingChatAttachment, ownedBy owner: ChatAttachmentOwner) {
        if let thumbnail = pendingAttachment.thumbnail {
            thumbnailCacheByOwner[owner, default: [:]][pendingAttachment.id] = thumbnail
        }
        if write(pendingAttachment.data, of: pendingAttachment.attachment, ownedBy: owner) {
            return
        }
        attachmentsKeptInMemoryByOwner[owner, default: [:]][pendingAttachment.id] = AttachmentKeptInMemory(
            attachment: pendingAttachment.attachment,
            data: pendingAttachment.data,
            originalFileURL: pendingAttachment.originalFileURL
        )
    }

    private func write(_ fileData: Data, of attachment: ChatAttachment, ownedBy owner: ChatAttachmentOwner) -> Bool {
        guard let messageDirectoryURL = directoryURL(ownedBy: owner) else { return false }
        do {
            try FileManager.default.createDirectory(at: messageDirectoryURL, withIntermediateDirectories: true)
            let savedFileURL = messageDirectoryURL.appendingPathComponent(attachment.storedFileName)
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
    func data(for attachment: ChatAttachment, ownedBy owner: ChatAttachmentOwner) -> Data? {
        if let attachmentKeptInMemory = attachmentsKeptInMemoryByOwner[owner]?[attachment.id] {
            return attachmentKeptInMemory.data
        }
        guard let savedFileURL = savedFileURL(for: attachment, ownedBy: owner) else { return nil }
        return try? Data(contentsOf: savedFileURL)
    }

    /// The saved copy beside the question, when there is one.
    func savedFileURL(for attachment: ChatAttachment, ownedBy owner: ChatAttachmentOwner) -> URL? {
        // Only ever a plain name inside the message's folder, even from a stream edited by hand.
        guard !attachment.storedFileName.contains("/"), !attachment.storedFileName.hasPrefix("."),
              let messageDirectoryURL = directoryURL(ownedBy: owner) else { return nil }
        let savedFileURL = messageDirectoryURL.appendingPathComponent(attachment.storedFileName)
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
    func previewTarget(for attachment: ChatAttachment, ownedBy owner: ChatAttachmentOwner) -> ChatAttachmentPreviewTarget? {
        if let savedFileURL = savedFileURL(for: attachment, ownedBy: owner) {
            return .file(savedFileURL)
        }
        guard let attachmentKeptInMemory = attachmentsKeptInMemoryByOwner[owner]?[attachment.id] else { return nil }
        if let originalFileURL = attachmentKeptInMemory.originalFileURL, cachedFileExists(atPath: originalFileURL.path) {
            return .file(originalFileURL)
        }
        return attachment.kind.isImage ? .imageData(attachmentKeptInMemory.data) : nil
    }

    /// The attachments of these questions (a reply's own session) as its
    /// reply cards may name them: each by the name the model reads, where
    /// its saved copy is or its bytes kept in memory. A name two of the
    /// files share (even one no longer kept) is left out, so a card naming
    /// it shows as text; a file that's gone is left out too.
    func replyCardAttachments(of messages: [StoredChatMessage], inStream streamIdentifier: String) -> [ReplyCardChatAttachment] {
        let ownedAttachments = messages
            .filter { $0.role == .user }
            .flatMap { message in
                message.attachments.map { attachment in
                    (attachment: attachment, owner: ChatAttachmentOwner(streamIdentifier: streamIdentifier, messageIdentifier: message.id))
                }
            }
        var attachmentCountByName: [String: Int] = [:]
        for ownedAttachment in ownedAttachments {
            attachmentCountByName[ownedAttachment.attachment.modelFacingName, default: 0] += 1
        }
        return ownedAttachments
            .filter { attachmentCountByName[$0.attachment.modelFacingName] == 1 }
            .compactMap { ownedAttachment -> ReplyCardChatAttachment? in
                let attachment = ownedAttachment.attachment
                if let savedFileURL = savedFileURL(for: attachment, ownedBy: ownedAttachment.owner) {
                    return ReplyCardChatAttachment(
                        identifier: attachment.id,
                        modelFacingName: attachment.modelFacingName,
                        location: .savedFile(savedFileURL)
                    )
                }
                guard let attachmentKeptInMemory = attachmentsKeptInMemoryByOwner[ownedAttachment.owner]?[attachment.id] else { return nil }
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
    func cachedThumbnail(for attachment: ChatAttachment, ownedBy owner: ChatAttachmentOwner) -> CGImage? {
        thumbnailCacheByOwner[owner]?[attachment.id]
    }

    /// Makes an image attachment's chip picture off the main thread (read
    /// from memory or its kept copy), once; nil for a document, a file no
    /// longer kept, or an image over the pixel limit.
    func loadThumbnail(for attachment: ChatAttachment, ownedBy owner: ChatAttachmentOwner) async -> CGImage? {
        guard attachment.kind.isImage else { return nil }
        if let cachedThumbnail = cachedThumbnail(for: attachment, ownedBy: owner) {
            return cachedThumbnail
        }
        let imageDataKeptInMemory = attachmentsKeptInMemoryByOwner[owner]?[attachment.id]?.data
        let savedFileURL = imageDataKeptInMemory == nil
            ? savedFileURL(for: attachment, ownedBy: owner)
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
            thumbnailCacheByOwner[owner, default: [:]][attachment.id] = thumbnail
        }
        return thumbnail
    }

    // MARK: Forgetting

    /// The messages were deleted, or (nil) the whole stream was cleared or removed: their files on disk went with them
    /// (`ElfStreamStore`); what was kept in memory, the thumbnails and the existence checks go too.
    func forgetAttachments(ofMessagesWithIdentifiers messageIdentifiers: Set<UUID>?, inStream streamIdentifier: String) {
        func isForgotten(_ owner: ChatAttachmentOwner) -> Bool {
            owner.streamIdentifier == streamIdentifier && (messageIdentifiers?.contains(owner.messageIdentifier) ?? true)
        }
        attachmentsKeptInMemoryByOwner = attachmentsKeptInMemoryByOwner.filter { !isForgotten($0.key) }
        thumbnailCacheByOwner = thumbnailCacheByOwner.filter { !isForgotten($0.key) }
        // A path checked once may now be gone: ask the disk again.
        fileExistsByPath.removeAll()
    }

    private func directoryURL(ownedBy owner: ChatAttachmentOwner) -> URL? {
        attachmentsDirectoryURL(owner.streamIdentifier)?.appendingPathComponent(owner.messageIdentifier.uuidString, isDirectory: true)
    }
}
