//
//  ElfStreamSearch.swift
//  elfhub
//
//  Turning what the user types into a search of an Elf's stream (`ElfStreamStore.search`
//  and `recall`): their words become an FTS5 match expression that can never be a
//  syntax error, and the highlighted snippet SQLite gives back becomes plain text
//  with the ranges of the matched words.
//

import Foundation

/// One match in a stream's search: which message, and a short excerpt around the words with the matched ones located.
nonisolated struct ElfStreamSearchHit: Equatable, Sendable {
    let elfIdentifier: String
    let messageIdentifier: UUID
    let createdAt: Date
    let role: StoredChatMessage.Role
    /// An excerpt of the message (cut at its ends with "…"), never the whole text.
    let snippet: String
    /// Where the matched words are in `snippet`, in order, for bolding.
    let matchedRanges: [Range<String.Index>]
}

nonisolated enum ElfStreamSearchQuery {
    /// The words the user typed as a full-text match expression, or nil when there is nothing to look for (nothing typed,
    /// or only punctuation).
    ///
    /// FTS5 reads `"`, `*`, `-`, `:`, `(`, `AND`, `OR`, `NOT`, `NEAR` and more as syntax, and a stray one is an error, so
    /// no typed character is ever left bare: each word becomes an FTS5 string in double quotes (a quote inside it doubled),
    /// where everything is plain text. The last word also matches as a prefix (`"hot"*` finds "hotel"), so results appear
    /// while the user is still typing it. Words are joined by a space, which FTS5 reads as AND.
    static func ftsMatchExpression(fromUserWords words: String) -> String? {
        let wordsWorthSearching = words
            // Whitespace and control characters (a NUL would end the expression early inside SQLite) separate words.
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.controlCharacters))
            // A word with no letter or digit has no tokens, and an FTS5 string with none is an error or matches nothing.
            .filter { word in word.rangeOfCharacter(from: .alphanumerics) != nil }
        guard let lastWord = wordsWorthSearching.last else { return nil }

        let earlierWords = wordsWorthSearching.dropLast().map { quotedAsFTSString($0) }
        let lastWordAsPrefix = quotedAsFTSString(lastWord) + "*"
        return (earlierWords + [lastWordAsPrefix]).joined(separator: " ")
    }

    private static func quotedAsFTSString(_ word: String) -> String {
        "\"" + word.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

nonisolated enum ElfStreamSearchSnippet {
    /// Private-use characters that mark where a match starts and ends inside SQLite's `snippet()`. They are bound as text
    /// to the query; no real text has them in practice, and if one did, only that excerpt's bolding would be off.
    static let matchStartMarker: Unicode.Scalar = "\u{E000}"
    static let matchEndMarker: Unicode.Scalar = "\u{E001}"

    /// What `snippet()` gave back with its markers removed, and where the marked words are in the result. A marker with
    /// no partner is ignored.
    static func plainText(
        fromMarkedSnippet markedSnippet: String
    ) -> (snippet: String, matchedRanges: [Range<String.Index>]) {
        var plainSnippetScalars = String.UnicodeScalarView()
        // Offsets are counted in UTF-8 bytes of the plain text and turned into indexes once it is complete: an index made
        // earlier could stop being a character boundary when a later combining mark joins the character before it. The
        // text is read by scalar, not by character, so a combining mark right after a marker can't swallow it.
        var matchedByteOffsets: [Range<Int>] = []
        var currentMatchStartOffset: Int?
        var plainByteCount = 0

        for scalar in markedSnippet.unicodeScalars {
            if scalar == matchStartMarker {
                currentMatchStartOffset = plainByteCount
            } else if scalar == matchEndMarker {
                if let matchStartOffset = currentMatchStartOffset, matchStartOffset < plainByteCount {
                    matchedByteOffsets.append(matchStartOffset ..< plainByteCount)
                }
                currentMatchStartOffset = nil
            } else {
                plainSnippetScalars.append(scalar)
                plainByteCount += UTF8.width(scalar)
            }
        }
        let plainSnippet = String(plainSnippetScalars)

        let matchedRanges = matchedByteOffsets.map { byteOffsets -> Range<String.Index> in
            let rangeStart = plainSnippet.utf8.index(plainSnippet.utf8.startIndex, offsetBy: byteOffsets.lowerBound)
            let rangeEnd = plainSnippet.utf8.index(plainSnippet.utf8.startIndex, offsetBy: byteOffsets.upperBound)
            return rangeStart ..< rangeEnd
        }
        return (plainSnippet, matchedRanges)
    }
}
