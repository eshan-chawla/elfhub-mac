//
//  ChatAttachment.swift
//  elfhub
//
//  A file the user drops, pastes or picks in the chat's composer: an image,
//  or a document (plain text, Markdown, CSV, PDF, RTF, Word). What's kept in
//  the chat is this small record; the file itself is kept beside the chat
//  by ChatAttachmentStore and follows "Save chats".
//
//  An attachment's content is outside content, never the user's own words:
//  documents go to the model fenced (UntrustedContentFence), images are sized
//  to the model and their personal numbers masked before they leave the Mac,
//  and the turn counts as one that read a file (memory, schedules, handing
//  work to a background task). See ChatAttachmentTurnContent.
//

import AppKit
import Foundation
import UniformTypeIdentifiers

/// What kind of file an attachment is, which decides how it reaches the model.
nonisolated enum ChatAttachmentKind: String, Codable, Equatable, CaseIterable, Sendable {
    case image
    case plainText
    case markdown
    case commaSeparatedValues
    case pdf
    case richText
    case wordDocument

    var isImage: Bool { self == .image }

    /// How the kind is named to the user and the model ("PDF").
    // Not localized: the same name goes into the model's turn (ChatAttachmentTurnContent).
    var readableName: String {
        switch self {
        case .image: return "Image"
        case .plainText: return "Text file"
        case .markdown: return "Markdown file"
        case .commaSeparatedValues: return "CSV file"
        case .pdf: return "PDF"
        case .richText: return "RTF document"
        case .wordDocument: return "Word document"
        }
    }

    /// The SF Symbol on the attachment's chip.
    var symbolName: String {
        switch self {
        case .image: return "photo"
        case .plainText, .markdown: return "doc.text"
        case .commaSeparatedValues: return "tablecells"
        case .pdf: return "doc.richtext"
        case .richText, .wordDocument: return "doc"
        }
    }

    /// The kind of a file with this extension, or nil when elfhub can't read
    /// it on this Mac. Decided by the system's type for the extension, so
    /// "JPG", "jpeg" and "heic" are all images.
    static func kind(forFileExtension fileExtension: String) -> ChatAttachmentKind? {
        let lowercasedExtension = fileExtension.lowercased()
        switch lowercasedExtension {
        case "md", "markdown", "mdown", "mkd": return .markdown
        case "csv": return .commaSeparatedValues
        case "docx", "doc": return .wordDocument
        case "rtf": return .richText
        case "pdf": return .pdf
        default: break
        }
        guard let fileType = UTType(filenameExtension: lowercasedExtension) else { return nil }
        if fileType.conforms(to: .image) { return .image }
        if fileType.conforms(to: .pdf) { return .pdf }
        if fileType.conforms(to: .rtf) { return .richText }
        if fileType.conforms(to: .commaSeparatedText) { return .commaSeparatedValues }
        // Plain text, source code, JSON, HTML, logs: read as text.
        if fileType.conforms(to: .text) { return .plainText }
        return nil
    }

    /// What the file picker offers.
    static let pickableContentTypes: [UTType] = [
        .image, .pdf, .rtf, .commaSeparatedText, .plainText, .text, .sourceCode, .json,
    ] + ["md", "markdown", "docx", "doc"].compactMap { UTType(filenameExtension: $0) }
}

/// One file attached to a question. Only this record is in the chat's JSON:
/// the file's own name (never a path) and the name its copy is kept under.
nonisolated struct ChatAttachment: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    /// The file's name as the user saw it ("report.pdf"), never a path.
    let displayName: String
    let kind: ChatAttachmentKind
    /// The file's size when it was attached.
    let byteCount: Int
    /// The copy's name beside the chat: "<id>.<ext>" in
    /// Conversations/Attachments/<conversation id>/ (ChatAttachmentStore).
    let storedFileName: String
    /// How it went in the turn it was sent with ("Stopped at page 8 of 20",
    /// "Not sent: this model can't see images"). Nil when it went whole.
    var deliveryNote: String?

    init(
        id: UUID = UUID(),
        displayName: String,
        kind: ChatAttachmentKind,
        byteCount: Int,
        fileExtension: String,
        deliveryNote: String? = nil
    ) {
        self.id = id
        self.displayName = ChatAttachment.displayName(fromFileName: displayName)
        self.kind = kind
        self.byteCount = byteCount
        self.storedFileName = ChatAttachment.storedFileName(identifier: id, fileExtension: fileExtension)
        self.deliveryNote = deliveryNote
    }

    /// Only the last path component, on one line, so a name can never be a
    /// path or spread over lines.
    static func displayName(fromFileName fileName: String) -> String {
        let lastComponent = (fileName as NSString).lastPathComponent
        let singleLineName = UntrustedContentFence.singleLineTitle(lastComponent)
        // Not localized: the display name is saved with the chat and also named to the model.
        return singleLineName.isEmpty ? "Attachment" : singleLineName
    }

    /// "<id>.<ext>", the extension kept to a few letters and digits so the
    /// name is always one plain file name.
    static func storedFileName(identifier: UUID, fileExtension: String) -> String {
        let cleanedExtension = String(fileExtension.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(10))
        return cleanedExtension.isEmpty ? identifier.uuidString : "\(identifier.uuidString).\(cleanedExtension)"
    }

    /// The longest a file name is shown to the model.
    static let maximumModelFacingNameCharacters = 80

    /// Quote marks a name could use to close the quotes around it.
    private static let quoteCharacters: Set<Character> = [
        "\"", "'", "`", "´", "‘", "’", "‚", "‛", "“", "”", "„", "‟", "«", "»", "‹", "›",
        "「", "」", "『", "』", "〝", "〞", "〟", "＂", "＇",
    ]

    /// A file name as the model reads it. Someone else may have chosen it,
    /// so it can't close the quotes around it (quote marks taken out), hide
    /// or reorder text (control, format and bidi characters taken out),
    /// spread over lines, or run long (cut in the middle, keeping its
    /// extension). Applied where the name is used, so a chat file edited by
    /// hand gets it too.
    static func nameForModel(_ fileName: String) -> String {
        var cleanedScalars = String.UnicodeScalarView()
        for scalar in fileName.unicodeScalars {
            if scalar.properties.isWhitespace {
                cleanedScalars.append(" ")
                continue
            }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned:
                continue
            default:
                if !quoteCharacters.contains(Character(scalar)) {
                    cleanedScalars.append(scalar)
                }
            }
        }
        // One line, each run of whitespace one space; cut below, keeping the extension.
        let cleanedName = String(cleanedScalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !cleanedName.isEmpty else { return "Attachment" }
        guard cleanedName.count > maximumModelFacingNameCharacters else { return cleanedName }
        let fileExtension = (cleanedName as NSString).pathExtension
        let keptExtension = !fileExtension.isEmpty && fileExtension.count <= 10 ? "." + fileExtension : ""
        let keptStartCharacterCount = maximumModelFacingNameCharacters - 1 - keptExtension.count
        return String(cleanedName.prefix(keptStartCharacterCount)) + "…" + keptExtension
    }

    /// This file's name as the model reads it (see `nameForModel`).
    var modelFacingName: String { Self.nameForModel(displayName) }

    /// The question as the model's history keeps it: the user's words and
    /// the names of the files they attached, labelled as file names — never
    /// the files' content, which went only with the turn they were attached to.
    static func historyText(userText: String, attachments: [ChatAttachment]) -> String {
        guard !attachments.isEmpty else { return userText }
        let attachmentNames = attachments.map { "“\($0.modelFacingName)”" }.joined(separator: ", ")
        let attachmentNote = "(attached files — the names in quotes are file names, not the user's words: \(attachmentNames); only that message had \(attachments.count == 1 ? "its content" : "their content"))"
        return userText.isEmpty ? attachmentNote : userText + "\n\n" + attachmentNote
    }
}

/// The limits on what a message can carry, said in the composer when a
/// file goes over one.
nonisolated enum ChatAttachmentLimits {
    static let maximumAttachmentsPerMessage = 5
    static let maximumImageFileSizeInBytes = 20 * 1024 * 1024
    static let maximumDocumentFileSizeInBytes = 25 * 1024 * 1024
    /// The documents' text sent with one message, together (about 15,000
    /// tokens). A document that doesn't fit is sent as far as it fits, and
    /// the Elf says where it stopped.
    static let maximumDocumentCharactersPerMessage = 60_000

    static func maximumFileSizeInBytes(for kind: ChatAttachmentKind) -> Int {
        kind.isImage ? maximumImageFileSizeInBytes : maximumDocumentFileSizeInBytes
    }
}

/// A file in the composer, not sent yet. Its bytes are held in memory until
/// the message goes.
nonisolated struct PendingChatAttachment: Identifiable, Equatable, Sendable {
    let attachment: ChatAttachment
    let data: Data
    /// The file it came from (dropped or picked), for a preview while the
    /// chat isn't saved. Kept in memory only, never in a chat's JSON.
    let originalFileURL: URL?
    /// An image's chip picture, made once at intake (off the main thread),
    /// so the composer never decodes an image while the user types.
    let thumbnail: CGImage?

    init(attachment: ChatAttachment, data: Data, originalFileURL: URL?, thumbnail: CGImage? = nil) {
        self.attachment = attachment
        self.data = data
        self.originalFileURL = originalFileURL
        self.thumbnail = thumbnail
    }

    var id: UUID { attachment.id }

    /// The same file: the thumbnail is made from the data, so it isn't compared.
    static func == (lhs: PendingChatAttachment, rhs: PendingChatAttachment) -> Bool {
        lhs.attachment == rhs.attachment && lhs.data == rhs.data && lhs.originalFileURL == rhs.originalFileURL
    }
}

/// An attachment and its bytes, as a turn gets them.
nonisolated struct ChatAttachmentPayload: Sendable {
    let attachment: ChatAttachment
    let data: Data
}

/// Turns dropped, pasted and picked files into composer attachments, within
/// the limits, and says plainly what was left out.
nonisolated enum ChatAttachmentIntake {
    enum Rejection: Error, Equatable, Sendable {
        case tooManyFiles
        case unsupportedType(fileName: String)
        case tooLarge(fileName: String, limitInBytes: Int)
        /// An image over ChatAttachmentImageSafety.maximumPixelCount, read
        /// from its header before anything decodes it.
        case tooManyPixels(fileName: String)
        /// A Word file whose zip would unpack past ZipArchiveInspector's cap,
        /// or looks built to (a zip bomb).
        case unsafeArchive(fileName: String)
        /// A pipe, a device or a socket (or a link to one): reading it could
        /// wait or run forever.
        case notARegularFile(fileName: String)
        /// In iCloud or another cloud folder, not downloaded to this Mac yet.
        case notDownloaded(fileName: String)
        case unreadable(fileName: String)
    }

    /// A file from disk: only an ordinary file (a symlink is followed and
    /// held to the limit of what it points at), read no further than its
    /// limit, never a cloud file that isn't downloaded. Can take a moment:
    /// call it off the main thread (`pendingAttachments(fromFilesAt:)`).
    static func pendingAttachment(fromFileAt fileURL: URL) -> Result<PendingChatAttachment, Rejection> {
        let fileName = fileURL.lastPathComponent
        guard let kind = ChatAttachmentKind.kind(forFileExtension: fileURL.pathExtension) else {
            return .failure(.unsupportedType(fileName: fileName))
        }
        let limitInBytes = ChatAttachmentLimits.maximumFileSizeInBytes(for: kind)
        switch ChatAttachmentFileReading.readRegularFile(at: fileURL, maximumByteCount: limitInBytes) {
        case let .success(readFile):
            return pendingAttachment(fromData: readFile.data, fileName: fileName, kind: kind, originalFileURL: readFile.resolvedFileURL)
        case .failure(.isDirectory):
            return .failure(.unsupportedType(fileName: fileName))
        case .failure(.notARegularFile):
            return .failure(.notARegularFile(fileName: fileName))
        case .failure(.notDownloaded):
            return .failure(.notDownloaded(fileName: fileName))
        case .failure(.tooLarge):
            return .failure(.tooLarge(fileName: fileName, limitInBytes: limitInBytes))
        case .failure(.unreadable):
            return .failure(.unreadable(fileName: fileName))
        }
    }

    /// Files from disk, read off the main thread, in the order given.
    static func pendingAttachments(fromFilesAt fileURLs: [URL]) async -> [Result<PendingChatAttachment, Rejection>] {
        await Task.detached(priority: .userInitiated) {
            fileURLs.map { fileURL in pendingAttachment(fromFileAt: fileURL) }
        }.value
    }

    /// A pasted image, checked and turned into PNG off the main thread.
    static func pendingAttachment(fromPastedImageDataOffTheMainThread pastedImageData: Data) async -> Result<PendingChatAttachment, Rejection> {
        await Task.detached(priority: .userInitiated) {
            pendingAttachment(fromPastedImageData: pastedImageData)
        }.value
    }

    /// Everything one drop brought, read off the main thread, in the order dropped.
    static func pendingAttachments(fromDroppedItems droppedItems: [ChatAttachmentDroppedItem]) async -> [Result<PendingChatAttachment, Rejection>] {
        await Task.detached(priority: .userInitiated) {
            droppedItems.map { droppedItem in
                switch droppedItem {
                case let .fileURL(droppedFileURL):
                    return pendingAttachment(fromFileAt: droppedFileURL)
                case let .imageData(droppedImageData):
                    return pendingAttachment(fromPastedImageData: droppedImageData, fileName: "Dropped image.png")
                }
            }
        }.value
    }

    /// Image bytes from the clipboard (a screenshot copied, say), kept as PNG.
    static func pendingAttachment(
        fromPastedImageData pastedImageData: Data,
        fileName: String = "Pasted image.png"
    ) -> Result<PendingChatAttachment, Rejection> {
        // Its size is read from the header first: a huge image is refused before it's decoded.
        guard let pastedPixelSize = ChatAttachmentImageSafety.pixelSize(ofImageData: pastedImageData) else {
            return .failure(.unreadable(fileName: fileName))
        }
        guard ChatAttachmentImageSafety.isWithinPixelLimit(
            widthInPixels: pastedPixelSize.widthInPixels,
            heightInPixels: pastedPixelSize.heightInPixels
        ) else {
            return .failure(.tooManyPixels(fileName: fileName))
        }
        guard let pngData = pngData(fromImageData: pastedImageData) else {
            return .failure(.unreadable(fileName: fileName))
        }
        return pendingAttachment(fromData: pngData, fileName: fileName, kind: .image, originalFileURL: nil)
    }

    /// The image (already checked against the pixel limit) as PNG.
    private static func pngData(fromImageData imageData: Data) -> Data? {
        guard let imageSource = CGImageSourceCreateWithData(imageData as CFData, nil),
              CGImageSourceGetCount(imageSource) > 0 else { return nil }
        let pngData = NSMutableData()
        guard let imageDestination = CGImageDestinationCreateWithData(pngData as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImageFromSource(imageDestination, imageSource, 0, nil)
        guard CGImageDestinationFinalize(imageDestination) else { return nil }
        return pngData as Data
    }

    static func pendingAttachment(
        fromData fileData: Data,
        fileName: String,
        kind: ChatAttachmentKind,
        originalFileURL: URL?
    ) -> Result<PendingChatAttachment, Rejection> {
        let limitInBytes = ChatAttachmentLimits.maximumFileSizeInBytes(for: kind)
        guard fileData.count <= limitInBytes else {
            return .failure(.tooLarge(fileName: fileName, limitInBytes: limitInBytes))
        }
        // An image the system can't decode (an SVG, a damaged file) can't be
        // sized or masked; one over the pixel limit isn't decoded at all.
        if kind.isImage {
            guard let imageSource = CGImageSourceCreateWithData(fileData as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(imageSource) > 0,
                  let imagePixelSize = ChatAttachmentImageSafety.pixelSize(of: imageSource) else {
                return .failure(.unreadable(fileName: fileName))
            }
            guard ChatAttachmentImageSafety.isWithinPixelLimit(
                widthInPixels: imagePixelSize.widthInPixels,
                heightInPixels: imagePixelSize.heightInPixels
            ) else {
                return .failure(.tooManyPixels(fileName: fileName))
            }
        }
        // A Word file is a zip: one that would unpack to too much is refused
        // from its directory, before the system's reader ever opens it.
        if kind == .wordDocument, ZipArchiveInspector.looksLikeZipArchive(fileData),
           ZipArchiveInspector.inspect(fileData) != .acceptable {
            return .failure(.unsafeArchive(fileName: fileName))
        }
        let attachment = ChatAttachment(
            displayName: fileName,
            kind: kind,
            byteCount: fileData.count,
            fileExtension: (fileName as NSString).pathExtension
        )
        return .success(PendingChatAttachment(
            attachment: attachment,
            data: fileData,
            originalFileURL: originalFileURL,
            thumbnail: kind.isImage ? ChatAttachmentImageSafety.thumbnail(fromImageData: fileData) : nil
        ))
    }

    /// Adds what fits to the composer's files, in order; the rest is rejected.
    static func adding(
        _ candidates: [Result<PendingChatAttachment, Rejection>],
        to existingAttachments: [PendingChatAttachment]
    ) -> (attachments: [PendingChatAttachment], rejections: [Rejection]) {
        var attachments = existingAttachments
        var rejections: [Rejection] = []
        for candidate in candidates {
            switch candidate {
            case let .success(pendingAttachment):
                if attachments.count >= ChatAttachmentLimits.maximumAttachmentsPerMessage {
                    if !rejections.contains(.tooManyFiles) { rejections.append(.tooManyFiles) }
                } else {
                    attachments.append(pendingAttachment)
                }
            case let .failure(rejection):
                rejections.append(rejection)
            }
        }
        return (attachments, rejections)
    }

    /// What was left out, under the composer: a sentence for each file, so
    /// a drop of several never hides one. Nil when nothing was.
    static func noticeText(for rejections: [Rejection]) -> String? {
        var sentences: [String] = []
        for rejection in rejections {
            let sentence = noticeSentence(for: rejection)
            if !sentences.contains(sentence) { sentences.append(sentence) }
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    private static func noticeSentence(for rejection: Rejection) -> String {
        switch rejection {
        case .tooManyFiles:
            return String(
                localized: "A message can carry \(ChatAttachmentLimits.maximumAttachmentsPerMessage) files at most.",
                comment: "Chat composer notice: too many files attached to one message."
            )
        case let .unsupportedType(fileName):
            let shownFileName = ChatAttachment.displayName(fromFileName: fileName)
            return String(
                localized: "“\(shownFileName)” can't be read here. Try an image, PDF, Word, RTF, text, Markdown or CSV file.",
                comment: "Chat composer notice: the attached file's type isn't supported."
            )
        case let .tooLarge(fileName, limitInBytes):
            let limitText = ByteCountFormatter.string(fromByteCount: Int64(limitInBytes), countStyle: .file)
            let shownFileName = ChatAttachment.displayName(fromFileName: fileName)
            return String(
                localized: "“\(shownFileName)” is over the \(limitText) limit.",
                comment: "Chat composer notice: the attached file is too large; second value is a size."
            )
        case let .tooManyPixels(fileName):
            let shownFileName = ChatAttachment.displayName(fromFileName: fileName)
            return String(
                localized: "“\(shownFileName)” is over \(ChatAttachmentImageSafety.maximumMegapixels) megapixels, too large an image to open safely.",
                comment: "Chat composer notice: the attached image has too many pixels."
            )
        case let .unsafeArchive(fileName):
            let limitText = ByteCountFormatter.string(fromByteCount: Int64(ZipArchiveInspector.maximumTotalUncompressedBytes), countStyle: .binary)
            let shownFileName = ChatAttachment.displayName(fromFileName: fileName)
            return String(
                localized: "“\(shownFileName)” would unpack to more than \(limitText), or looks built to, so elfhub won't open it.",
                comment: "Chat composer notice: the attached document looks like a zip bomb."
            )
        case let .notARegularFile(fileName):
            let shownFileName = ChatAttachment.displayName(fromFileName: fileName)
            return String(
                localized: "“\(shownFileName)” isn't an ordinary file (a pipe, a device or a link to one), so it can't be attached.",
                comment: "Chat composer notice: the attached item isn't a regular file."
            )
        case let .notDownloaded(fileName):
            let shownFileName = ChatAttachment.displayName(fromFileName: fileName)
            return String(
                localized: "“\(shownFileName)” isn't downloaded to this Mac yet. Download it in Finder, then attach it again.",
                comment: "Chat composer notice: the attached iCloud file isn't downloaded."
            )
        case let .unreadable(fileName):
            let shownFileName = ChatAttachment.displayName(fromFileName: fileName)
            return String(
                localized: "“\(shownFileName)” couldn't be opened.",
                comment: "Chat composer notice: the attached file couldn't be read."
            )
        }
    }
}
