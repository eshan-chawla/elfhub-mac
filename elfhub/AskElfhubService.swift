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
//  read outside content (`influencedBy` gets `.file`, and its chat's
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
    /// article, without one selection filling the model's context.
    static let maximumQuotedCharacters = 8_000

    /// Said under a quote that was cut, in the composer, so the user sees it
    /// before sending (and the model reads it too).
    static let cutNote = "(Only the first 8,000 characters of the selection are quoted.)"

    struct ComposerText: Equatable {
        /// The quote, the cut note when it was cut, then a blank line for
        /// the user's question.
        let text: String
        let wasCut: Bool
    }

    /// Nil for a selection with nothing but blanks.
    static func composerText(forSelectedText selectedText: String) -> ComposerText? {
        let evenedLineEndings = selectedText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let trimmedSelection = evenedLineEndings.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSelection.isEmpty else { return nil }

        let wasCut = trimmedSelection.count > maximumQuotedCharacters
        let quotedSelection = wasCut ? String(trimmedSelection.prefix(maximumQuotedCharacters)) : trimmedSelection
        let quotedLines = quotedSelection
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { selectionLine -> String in
                let isBlankLine = selectionLine.trimmingCharacters(in: .whitespaces).isEmpty
                return isBlankLine ? ">" : "> " + selectionLine
            }
        var composerText = quotedLines.joined(separator: "\n") + "\n"
        if wasCut {
            composerText += cutNote + "\n"
        }
        composerText += "\n"
        return ComposerText(text: composerText, wasCut: wasCut)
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
