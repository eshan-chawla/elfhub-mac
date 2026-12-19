//
//  SpeakableMarkdown.swift
//  elfhub
//
//  Turns the markdown the chat shows into the words a person would read
//  aloud. The voice and the live captions get this text; the chat keeps
//  the markdown.
//

import Foundation

/// Removes markdown marks from one reply, one sentence at a time. It is
/// stateful because a fenced code block can span many sentences: make a new
/// filter for each reply so an unclosed fence never carries over. A reply
/// card's block is skipped like code and said, where its fence closes, as a
/// short mention of where it is shown ("(the table is in the chat)", "… on
/// screen"): only then is it known whether the card is whole.
struct SpeakableMarkdownFilter {

    static let codeBlockAnnouncement = String(localized: "(the code is in the chat)",
        comment: "Spoken and captioned in place of a code block in a reply.")

    /// Where a card whose fence has just closed is shown, given its kind and
    /// its place among the reply's cards (0 for the first card block): asked
    /// once per card, as its fence closes. A spoken reply's presenter answers
    /// "on screen" only for a card that parses and will open there.
    typealias ReplyCardPlaceDecision = (_ cardKind: ReplyCardKind, _ cardIndexInReply: Int) -> ReplyCardPlace

    /// Where the reply's cards are shown, for the mention said in their place
    /// when no decision is given.
    private let replyCardPlace: ReplyCardPlace

    init(replyCardPlace: ReplyCardPlace = .chat) {
        self.replyCardPlace = replyCardPlace
    }

    /// Caption text for a whole text at once: a filter of its own (so no fence
    /// state is shared), trimmed. Used where captions are shown as written.
    static func captionText(
        fromMarkdown text: String,
        replyCardPlace: ReplyCardPlace = .chat,
        replyCardPlaceDecision: ReplyCardPlaceDecision? = nil
    ) -> String {
        var captionFilter = SpeakableMarkdownFilter(replyCardPlace: replyCardPlace)
        return captionFilter.speakableText(fromMarkdown: text, replyCardPlaceDecision: replyCardPlaceDecision)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The fence mark (``` or ~~~) that opened the code block we are inside, if any.
    private var openFenceMark: String?
    /// The kind of reply card (```elfhub-table) that block is, if it is one:
    /// its JSON may hold ``` inside a string, so it closes only on a line
    /// that is exactly ```, the way the Elf is told to close a card.
    private var openReplyCardKind: ReplyCardKind?
    /// How many card blocks this reply has opened so far: the next card's
    /// place among them.
    private var openedReplyCardCount = 0
    /// The places among the reply's cards of those whose fences closed since
    /// `takeClosedReplyCardIndices()` was last asked.
    private var closedReplyCardIndices: [Int] = []

    /// The cards whose fences closed in the text filtered since this was
    /// last asked, by their place among the reply's cards, in order.
    mutating func takeClosedReplyCardIndices() -> [Int] {
        defer { closedReplyCardIndices.removeAll() }
        return closedReplyCardIndices
    }

    /// Marks that open a line and are not spoken: headings, quotes, bullets, numbered items.
    private static let lineLeadingMarkPattern = #"^\s*(?:#{1,6}\s+|(?:>\s?)+|[-*+]\s+|\d{1,2}[.)]\s+)"#

    /// Ordered rules for marks inside a line. Emphasis marks only count at a
    /// word edge, so snake_case and 2*3 are left alone.
    private static let inlineRules: [(pattern: String, replacement: String)] = [
        (#"!?\[([^\]]*)\]\([^)]*\)"#, "$1"),
        (#"`([^`]*)`"#, "$1"),
        (#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#, "$2"),
        (#"(?<![\w*])\*(?=[^\s*])(.+?)(?<=[^\s*])\*(?![\w*])"#, "$1"),
        (#"(?<![\w_])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![\w_])"#, "$1"),
    ]

    /// The text to speak and caption for `sentence`; empty when nothing is
    /// left to say (a table separator, the inside of a code block).
    /// `startsAtLineStart` is false for a piece the sentence splitter cut
    /// mid-line (`SpokenSentenceSegment.startsAtLineStart`): its first line
    /// is the rest of a line, so a ``` there is never a fence.
    /// `replyCardPlaceDecision` says where a card whose fence closes here is
    /// shown; without one, `replyCardPlace` decides by the card's kind.
    mutating func speakableText(
        fromMarkdown sentence: String,
        startsAtLineStart: Bool = true,
        replyCardPlaceDecision: ReplyCardPlaceDecision? = nil
    ) -> String {
        var speakableLines: [String] = []
        for (lineIndex, line) in sentence.components(separatedBy: "\n").enumerated() {
            let isAtLineStart = lineIndex > 0 || startsAtLineStart
            if let speakableLine = speakableLine(
                fromMarkdownLine: line,
                isAtLineStart: isAtLineStart,
                replyCardPlaceDecision: replyCardPlaceDecision
            ) {
                speakableLines.append(speakableLine)
            }
        }
        return speakableLines.joined(separator: "\n")
    }

    /// Nil when the line says nothing aloud.
    private mutating func speakableLine(
        fromMarkdownLine line: String,
        isAtLineStart: Bool,
        replyCardPlaceDecision: ReplyCardPlaceDecision?
    ) -> String? {
        let trimmedLine = line.trimmingCharacters(in: .whitespaces)

        if isAtLineStart, let fenceMark = Self.fenceMark(startingLine: trimmedLine) {
            if let openFenceMark {
                if let closedReplyCardKind = openReplyCardKind {
                    guard trimmedLine == "```" else { return nil }
                    self.openFenceMark = nil
                    openReplyCardKind = nil
                    // The card is whole only now: it's said where it is
                    // really shown (in the chat when it didn't parse).
                    let cardIndexInReply = openedReplyCardCount - 1
                    closedReplyCardIndices.append(cardIndexInReply)
                    let cardPlace = replyCardPlaceDecision?(closedReplyCardKind, cardIndexInReply)
                        ?? replyCardPlace.place(forCardOfKind: closedReplyCardKind)
                    return closedReplyCardKind.spokenMention(shownIn: cardPlace)
                }
                if fenceMark == openFenceMark {
                    self.openFenceMark = nil
                }
                return nil
            }
            // A block that closes on its own line (```code```) never opens a fence.
            let textAfterOpeningMark = trimmedLine.dropFirst(fenceMark.count)
            if textAfterOpeningMark.contains(fenceMark) { return Self.codeBlockAnnouncement }
            openFenceMark = fenceMark
            // A card (```elfhub-table) is JSON: never read out, only
            // mentioned where it closes.
            if let replyCardKind = ReplyCardKind.kind(fromFenceOpeningLine: trimmedLine) {
                openReplyCardKind = replyCardKind
                openedReplyCardCount += 1
                return nil
            }
            return Self.codeBlockAnnouncement
        }
        if openFenceMark != nil { return nil }

        if trimmedLine.hasPrefix("|") {
            return Self.speakableTableRow(trimmedLine)
        }

        let lineWithoutLeadingMark = Self.replacing(Self.lineLeadingMarkPattern, in: line, with: "")
        return Self.removingInlineMarks(from: lineWithoutLeadingMark)
    }

    private static func fenceMark(startingLine trimmedLine: String) -> String? {
        if trimmedLine.hasPrefix("```") { return "```" }
        if trimmedLine.hasPrefix("~~~") { return "~~~" }
        return nil
    }

    /// Cells joined with ", "; nil for the separator row under a header.
    private static func speakableTableRow(_ trimmedRow: String) -> String? {
        let cellTexts = trimmedRow
            .split(separator: "|", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let isSeparatorRow = cellTexts.allSatisfy { cellText in
            cellText.isEmpty || cellText.range(of: #"^:?-+:?$"#, options: .regularExpression) != nil
        }
        if isSeparatorRow { return nil }
        let spokenCells = cellTexts
            .filter { !$0.isEmpty }
            .map { removingInlineMarks(from: $0) }
        return spokenCells.joined(separator: ", ")
    }

    private static func removingInlineMarks(from text: String) -> String {
        var cleanedText = text
        for inlineRule in inlineRules {
            cleanedText = replacing(inlineRule.pattern, in: cleanedText, with: inlineRule.replacement)
        }
        // A table row split at a full stop leaves a bar at one end of a piece.
        return replacing(#"^\s*\|\s*|\s*\|\s*$"#, in: cleanedText, with: "")
    }

    private static func replacing(_ pattern: String, in text: String, with replacement: String) -> String {
        text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
    }
}
