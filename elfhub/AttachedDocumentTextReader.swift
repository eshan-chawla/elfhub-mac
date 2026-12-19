//
//  AttachedDocumentTextReader.swift
//  elfhub
//
//  Turns a document attached in the chat into text, on this Mac — no
//  network, no conversion service, no package: PDF with PDFKit (page by
//  page), Word (.docx, .doc) and RTF with NSAttributedString (paragraph by
//  paragraph), plain text, Markdown and CSV as text (line by line, row by
//  row). AttachedDocumentBudget then sends a document as far as it fits the
//  message's budget, inside an UntrustedContentFence that is always closed,
//  and says where it stopped ("page 8 of 20") so the Elf can tell the user.
//

import AppKit
import Foundation
import PDFKit

/// A document's text in the units its stop is told in: pages for a PDF,
/// paragraphs for Word and RTF, rows for CSV, lines for the rest.
nonisolated struct AttachedDocumentReading: Equatable, Sendable {
    let units: [String]
    /// "page", "paragraph", "row" or "line".
    let unitName: String
    /// Pages get a "[page N]" line ahead of their text, so the model can say
    /// which page it read something on.
    let isPaged: Bool
}

nonisolated enum AttachedDocumentReadingFailure: Error, Equatable, Sendable {
    /// Not a file of its kind, damaged, or locked with a password.
    case unreadable
    /// It opened but has no text (a scanned PDF, an empty file).
    case noText
    /// Not a document (an image).
    case notADocument
    /// A Word file whose zip would unpack past ZipArchiveInspector's cap, or
    /// looks built to: refused before the system's reader opens it.
    case unsafeArchive
}

nonisolated enum AttachedDocumentTextReader {
    /// Reads a document's text. Can take a moment on a long PDF: call it off
    /// the main thread.
    static func read(data documentData: Data, kind: ChatAttachmentKind) -> Result<AttachedDocumentReading, AttachedDocumentReadingFailure> {
        switch kind {
        case .image:
            return .failure(.notADocument)
        case .pdf:
            return readPDF(documentData)
        case .richText:
            return readAttributedDocument(documentData, documentTypes: [.rtf])
        case .wordDocument:
            // A .docx is a zip: its directory is checked before it's unpacked.
            if ZipArchiveInspector.looksLikeZipArchive(documentData),
               ZipArchiveInspector.inspect(documentData) != .acceptable {
                return .failure(.unsafeArchive)
            }
            return readAttributedDocument(documentData, documentTypes: [.officeOpenXML, .docFormat])
        case .plainText, .markdown:
            return readText(documentData, unitName: "line")
        case .commaSeparatedValues:
            return readText(documentData, unitName: "row")
        }
    }

    private static func readPDF(_ documentData: Data) -> Result<AttachedDocumentReading, AttachedDocumentReadingFailure> {
        guard let pdfDocument = PDFDocument(data: documentData), !pdfDocument.isLocked, pdfDocument.pageCount > 0 else {
            return .failure(.unreadable)
        }
        let pageTexts = (0..<pdfDocument.pageCount).map { pageIndex in
            (pdfDocument.page(at: pageIndex)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard pageTexts.contains(where: { !$0.isEmpty }) else { return .failure(.noText) }
        return .success(AttachedDocumentReading(units: pageTexts, unitName: "page", isPaged: true))
    }

    private static func readAttributedDocument(
        _ documentData: Data,
        documentTypes: [NSAttributedString.DocumentType]
    ) -> Result<AttachedDocumentReading, AttachedDocumentReadingFailure> {
        for documentType in documentTypes {
            guard let attributedDocument = try? NSAttributedString(
                data: documentData,
                options: [.documentType: documentType],
                documentAttributes: nil
            ) else { continue }
            let paragraphs = lines(of: attributedDocument.string)
            guard paragraphs.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return .failure(.noText) }
            return .success(AttachedDocumentReading(units: paragraphs, unitName: "paragraph", isPaged: false))
        }
        return .failure(.unreadable)
    }

    private static func readText(_ documentData: Data, unitName: String) -> Result<AttachedDocumentReading, AttachedDocumentReadingFailure> {
        guard let text = decodedText(documentData) else { return .failure(.unreadable) }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failure(.noText) }
        return .success(AttachedDocumentReading(units: lines(of: text), unitName: unitName, isPaged: false))
    }

    /// UTF-8 first (with or without its mark), then UTF-16 with its mark,
    /// then the Western encoding most older files use.
    private static func decodedText(_ documentData: Data) -> String? {
        if let utf8Text = String(data: documentData, encoding: .utf8) {
            return utf8Text.hasPrefix("\u{FEFF}") ? String(utf8Text.dropFirst()) : utf8Text
        }
        if documentData.starts(with: [0xFF, 0xFE]) || documentData.starts(with: [0xFE, 0xFF]),
           let utf16Text = String(data: documentData, encoding: .utf16) {
            return utf16Text
        }
        return String(data: documentData, encoding: .windowsCP1252) ?? String(data: documentData, encoding: .isoLatin1)
    }

    /// Lines, with "\r\n" as one break, and no empty line after a final break.
    private static func lines(of text: String) -> [String] {
        var textLines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        if textLines.count > 1, textLines.last?.isEmpty == true {
            textLines.removeLast()
        }
        return textLines
    }
}

/// Where a document that didn't fit stopped.
nonisolated struct AttachedDocumentStop: Equatable, Sendable {
    let unitName: String
    /// The last unit sent (whole or in part), counted from 1.
    let lastUnitNumber: Int
    let totalUnitCount: Int
    /// The last unit was cut partway (it alone didn't fit).
    let isPartwayThroughLastUnit: Bool

    /// On the attachment's chip: "Stopped at page 8 of 20".
    var chipText: String {
        let lastUnitNumberText = Self.formatted(lastUnitNumber)
        let totalUnitCountText = Self.formatted(totalUnitCount)
        switch unitName {
        case "page":
            return String(
                localized: "Stopped at page \(lastUnitNumberText) of \(totalUnitCountText)",
                comment: "Attachment chip: a PDF that didn't fit stopped at this page."
            )
        case "line":
            return String(
                localized: "Stopped at line \(lastUnitNumberText) of \(totalUnitCountText)",
                comment: "Attachment chip: a text file that didn't fit stopped at this line."
            )
        case "row":
            return String(
                localized: "Stopped at row \(lastUnitNumberText) of \(totalUnitCountText)",
                comment: "Attachment chip: a spreadsheet file that didn't fit stopped at this row."
            )
        case "paragraph":
            return String(
                localized: "Stopped at paragraph \(lastUnitNumberText) of \(totalUnitCountText)",
                comment: "Attachment chip: a document that didn't fit stopped at this paragraph."
            )
        default:
            return String(
                localized: "Stopped at \(unitName) \(lastUnitNumberText) of \(totalUnitCountText)",
                comment: "Attachment chip: where a document that didn't fit stopped (unit, number, total)."
            )
        }
    }

    /// For the note to the model: "after page 8 of 20", or "partway
    /// through page 9 of 20".
    var modelText: String {
        (isPartwayThroughLastUnit ? "partway through " : "after ")
            + "\(unitName) \(Self.formatted(lastUnitNumber)) of \(Self.formatted(totalUnitCount))"
    }

    private static func formatted(_ number: Int) -> String {
        number.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US")))
    }
}

/// A document as it goes to the model: fenced, and where it stopped if it
/// didn't fit.
nonisolated struct AttachedFencedDocument: Equatable, Sendable {
    let fencedText: String
    let stop: AttachedDocumentStop?
}

nonisolated enum AttachedDocumentBudget {
    /// Below this much room for the text itself, the document isn't sent: a
    /// few words would say nothing and use the space.
    static let minimumCharactersWorthSending = 80

    /// The document fenced, as far as fits in `maximumCharacters` counting
    /// the fence itself, cut between units where it can (inside one only
    /// when not even the first fits) — never inside the fence's own lines.
    /// Personal numbers are hidden like on a screenshot when
    /// `hidesPersonalNumbers`. Nil when there's no room to send any of it.
    static func fencedDocument(
        _ reading: AttachedDocumentReading,
        describedAs sourceDescription: String,
        maximumCharacters: Int,
        hidesPersonalNumbers: Bool,
        marker: String = UntrustedContentFence.makeMarker()
    ) -> AttachedFencedDocument? {
        let fenceOverhead = UntrustedContentFence.fenced("", describedAs: sourceDescription, marker: marker).count
        let roomForText = maximumCharacters - fenceOverhead
        guard roomForText >= minimumCharactersWorthSending else { return nil }

        var sentText = ""
        // Counted as it grows: a long CSV has thousands of rows, and
        // counting the whole text again for each would take a while.
        var sentCharacterCount = 0
        var stop: AttachedDocumentStop?
        for (unitIndex, unitText) in reading.units.enumerated() {
            let visibleUnitText = hidesPersonalNumbers ? SensitiveIdentifierDetector.textHidingPersonalNumbers(unitText) : unitText
            let unitBlock = reading.isPaged ? "[\(reading.unitName) \(unitIndex + 1)]\n\(visibleUnitText)" : visibleUnitText
            let separator = sentText.isEmpty ? "" : "\n"
            let roomLeft = roomForText - sentCharacterCount - separator.count
            let unitBlockCharacterCount = unitBlock.count
            if unitBlockCharacterCount <= roomLeft {
                sentText += separator + unitBlock
                sentCharacterCount += separator.count + unitBlockCharacterCount
                continue
            }
            // It doesn't fit. Units already sent end the document there; with
            // none sent yet, as much of this one as fits is sent instead.
            if unitIndex == 0 || sentText.isEmpty {
                sentText += separator + prefixFitting(unitBlock, maximumCharacters: roomLeft)
                stop = AttachedDocumentStop(
                    unitName: reading.unitName,
                    lastUnitNumber: unitIndex + 1,
                    totalUnitCount: reading.units.count,
                    isPartwayThroughLastUnit: true
                )
            } else {
                stop = AttachedDocumentStop(
                    unitName: reading.unitName,
                    lastUnitNumber: unitIndex,
                    totalUnitCount: reading.units.count,
                    isPartwayThroughLastUnit: false
                )
            }
            break
        }
        return AttachedFencedDocument(
            fencedText: UntrustedContentFence.fenced(sentText, describedAs: sourceDescription, marker: marker),
            stop: stop
        )
    }

    /// The longest start of `text` within `maximumCharacters`, ending at a
    /// line break or a space when there's one in its second half.
    static func prefixFitting(_ text: String, maximumCharacters: Int) -> String {
        guard text.count > maximumCharacters else { return text }
        guard maximumCharacters > 0 else { return "" }
        let hardCut = String(text.prefix(maximumCharacters))
        let earliestGoodBreak = hardCut.index(hardCut.startIndex, offsetBy: maximumCharacters / 2)
        if let lineBreakIndex = hardCut[earliestGoodBreak...].lastIndex(where: \.isNewline) {
            return String(hardCut[..<lineBreakIndex])
        }
        if let spaceIndex = hardCut[earliestGoodBreak...].lastIndex(where: \.isWhitespace) {
            return String(hardCut[..<spaceIndex])
        }
        return hardCut
    }
}
