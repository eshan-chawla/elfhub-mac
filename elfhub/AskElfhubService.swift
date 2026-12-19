//
//  AskElfhubService.swift
//  elfhub
//
//  Services › "Ask elfhub" (declared under NSServices in Info.plist): text
//  selected in any app lands in the main window's composer as a Markdown
//  quote, unsent. Nothing goes to a model until the user presses Send.
//
//  The quote is someone else's text, so it counts as outside content: a
//  message sent while the composer still holds it marks its turn as having
//  read outside content (`influencedBy` gets `.sharedText`, and its chat's
//  `hasReadOutsideContent` is set), and its quoted lines never count as the
//  user's own words — not for consent to act on the screen, the tools' word
//  checks (memory, schedules, tasks, skills, kits, addresses), nor which Elf
//  is addressed. The model still reads the whole message.
//

import AppKit
import Foundation

/// The composer text a Services selection becomes, and how a sent message's
/// own words are told apart from it.
nonisolated enum ServicesQuote {
    /// About two pages of text: enough for an email or a section of an
    /// article, without one selection filling the model's context. It is
    /// also the most quoted text one composer holds, however many times
    /// Services is used before sending.
    static let maximumQuotedCharacters = 8_000

    /// Said as the quote's last line when it was cut, in the composer, so
    /// the user sees it before sending (and the model reads it too). Quoted,
    /// so it never counts as the user's own words.
    static let cutNote = String(
        localized: "(cut here: a quote holds at most 8,000 characters)",
        comment: "Last line of a Services quote in the chat composer when the selection was cut."
    )

    /// Longer selections are cut before anything else is done with them, so
    /// a huge selection is never copied or counted whole on the main thread.
    /// Twice the cap leaves room for the blank lines trimmed off its ends.
    static let selectionReadLimit = maximumQuotedCharacters * 2

    struct ComposerText: Equatable {
        /// The quote (with the cut note as its last line when it was cut),
        /// then a blank line for the user's question.
        let text: String
        let wasCut: Bool
        /// The quote's lines with words in them, as put in the composer: what
        /// later tells a sent message that still carries it.
        let quotedLines: [String]
    }

    /// Nil for a selection with nothing but blanks.
    /// `quotedCharactersAlreadyInComposer`: quoted text the composer holds
    /// already (`quotedCharacterCount(in:)`), which counts toward the cap.
    static func composerText(forSelectedText selectedText: String, quotedCharactersAlreadyInComposer: Int = 0) -> ComposerText? {
        let boundedSelection = selectedText.prefix(selectionReadLimit)
        let wasCutBeforeReading = boundedSelection.endIndex != selectedText.endIndex
        let evenedLineEndings = String(boundedSelection)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let trimmedSelection = evenedLineEndings.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSelection.isEmpty else { return nil }

        let quoteBudget = max(0, maximumQuotedCharacters - quotedCharactersAlreadyInComposer)
        let wasCut = wasCutBeforeReading || trimmedSelection.count > quoteBudget
        let quotedSelection = String(trimmedSelection.prefix(quoteBudget))
        var composerLines: [String] = []
        if !quotedSelection.isEmpty {
            composerLines = quotedSelection
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { selectionLine -> String in
                    let isBlankLine = selectionLine.trimmingCharacters(in: .whitespaces).isEmpty
                    return isBlankLine ? ">" : "> " + selectionLine
                }
        }
        if wasCut {
            composerLines.append("> " + cutNote)
        }
        return ComposerText(
            text: composerLines.joined(separator: "\n") + "\n\n",
            wasCut: wasCut,
            quotedLines: composerLines.filter { $0 != ">" }
        )
    }

    /// How much quoted text (lines starting with ">") a composer holds.
    static func quotedCharacterCount(in composerText: String) -> Int {
        composerText
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { $0.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix(">") }
            .reduce(0) { quotedCharacterCount, quotedLine in quotedCharacterCount + quotedLine.count }
    }

    /// Whether a message still carries any of the quote lines Services put
    /// in the composer — judged on the text itself, so a quote brought back
    /// by Undo, or left after part of it was edited, still counts. A line's
    /// words (four characters or more) found anywhere in the message count,
    /// with or without its ">"; a shorter line counts only as a whole line.
    static func messageCarriesServicesQuote(_ messageText: String, servicesQuotedLines: Set<String>) -> Bool {
        guard !servicesQuotedLines.isEmpty else { return false }
        let messageLines = Set(messageText
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) })
        for servicesQuotedLine in servicesQuotedLines {
            let quotedWords = String(servicesQuotedLine.drop(while: { $0 == ">" || $0 == " " }))
                .trimmingCharacters(in: .whitespaces)
            guard !quotedWords.isEmpty else { continue }
            if quotedWords.count >= 4 {
                if messageText.contains(quotedWords) { return true }
            } else if messageLines.contains(servicesQuotedLine.trimmingCharacters(in: .whitespaces)) {
                return true
            }
        }
        return false
    }

    /// A sent message without its quoted lines (any line starting with ">",
    /// after spaces): what the user wrote themselves.
    static func usersOwnWords(in messageText: String) -> String {
        messageText
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { messageLine in
                !messageLine.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix(">")
            }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The object AppKit calls for the "Ask elfhub" service
/// (`NSApp.servicesProvider`). It only reads the selection's text and hands
/// it on; it never writes back to the pasteboard (no NSReturnTypes).
final class AskElfhubServiceProvider: NSObject {
    /// Info.plist's NSMessage: AppKit calls `askElfhub(_:userData:error:)`.
    static let servicesMessageName = "askElfhub"

    private let onSelectedText: @MainActor (String) -> Void

    init(onSelectedText: @escaping @MainActor (String) -> Void) {
        self.onSelectedText = onSelectedText
    }

    @objc func askElfhub(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        // An empty selection does nothing: no error alert, as with links.
        guard let selectedText = pasteboard.string(forType: .string) else { return }
        onSelectedText(selectedText)
    }
}
