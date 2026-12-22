//
//  ElfStreamSearchTests.swift
//  elfhubTests
//
//  What the user types becomes a search that can't fail: every word is plain text to
//  the full-text index, however much it looks like search syntax, and the last word
//  matches as a prefix. Also how SQLite's highlighted excerpt becomes plain text with
//  the matched words located. In-memory stores only.
//

import Foundation
import Testing
@testable import elfhub

struct ElfStreamSearchTests {
    // MARK: The match expression

    @Test func everyWordIsQuotedAndTheLastOneMatchesAsAPrefix() {
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "porto") == "\"porto\"*")
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "hotels in porto") == "\"hotels\" \"in\" \"porto\"*")
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "  spaced \t out\nwords  ") == "\"spaced\" \"out\" \"words\"*")
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "Café Ñandú") == "\"Café\" \"Ñandú\"*", "accents and case are left to the index")
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "नमस्ते दुनिया") == "\"नमस्ते\" \"दुनिया\"*")
    }

    @Test func aQuoteInsideAWordIsDoubled() {
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "say \"hi\" now") == "\"say\" \"\"\"hi\"\"\" \"now\"*")
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "5\"") == "\"5\"\"\"*")
    }

    @Test func nothingToSearchForGivesNil() {
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "") == nil)
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "   \n\t ") == nil)
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "!!! ... --- ***") == nil)
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "\"") == nil)
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "\u{0}\u{1}") == nil)
    }

    @Test func wordsWithoutLettersOrDigitsAreDroppedAndTheLastRealWordIsThePrefix() {
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "porto - lisbon") == "\"porto\" \"lisbon\"*")
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "porto lisbon ***") == "\"porto\" \"lisbon\"*")
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "a\u{0}b") == "\"a\" \"b\"*", "a NUL splits words instead of cutting the text off")
    }

    @Test func searchSyntaxTypedByTheUserIsJustWords() {
        // Each of these is an operator or special character to FTS5; here it is only text inside a quoted word.
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "cats AND dogs") == "\"cats\" \"AND\" \"dogs\"*")
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "cats OR dogs NOT mice") == "\"cats\" \"OR\" \"dogs\" \"NOT\" \"mice\"*")
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "NEAR(cats dogs)") == "\"NEAR(cats\" \"dogs)\"*")
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "-cats") == "\"-cats\"*")
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "text:cats") == "\"text:cats\"*")
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "ca*") == "\"ca*\"*")
        #expect(ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: "^cats (dogs") == "\"^cats\" \"(dogs\"*")
    }

    // MARK: Running them

    private let troublesomeThingsToType = [
        "\"", "\"\"", "\"unmatched", "unmatched\"", "a \"b c", "*", "**", "-", "--", "- - -", "+", "^", "(", ")", "()", "(((",
        ":", "::", "text:", "text:porto", "{text}: porto", "AND", "OR", "NOT", "NEAR", "NEAR(", "NEAR(porto lisbon)",
        "NEAR(porto lisbon, 2)", "porto AND", "AND porto", "porto OR OR lisbon", "porto NOT", "ca*", "*ca", "ca*ca",
        "'", "''", "' OR 1=1 --", "porto; DROP TABLE messages;", "\\", "\\\"", "%", "_", "[", "]", "<>", "\u{0}", "porto\u{0}lisbon",
        "😀", "😀 porto", "ि", "है", "\u{200B}", "., ,.", "porto,", ",porto", "porto.", "c++", "#hashtag", "@mention", "a-b-c", "a_b",
        "rank", "messages_fts", "messages_fts MATCH", String(repeating: "porto ", count: 500), String(repeating: "(", count: 200),
    ]

    @Test func nothingTheUserCanTypeIsEverASearchError() async throws {
        let store = try ElfStreamStore(elfIdentifier: "main", location: .inMemory)
        try await store.append(StoredChatMessage(role: .user, text: "Hotels in Porto and Lisbon, c++ at 5\" with café ☕ and 😀"))
        try await store.append(StoredChatMessage(role: .assistant, text: "नमस्ते दुनिया, है न"))

        for typedWords in troublesomeThingsToType {
            let hits = try await store.search(words: typedWords, limit: 10)
            _ = try await store.recall(words: typedWords, from: nil, to: nil, limit: 8)
            #expect(hits.count <= 2, "\(typedWords.debugDescription) gave an answer, not an error")
        }
    }

    @Test func wordsThatLookLikeOperatorsAreMatchedAsPlainWords() async throws {
        let store = try ElfStreamStore(elfIdentifier: "main", location: .inMemory)
        let andRecord = try await store.append(StoredChatMessage(role: .user, text: "cats AND dogs are friends"))
        try await store.append(StoredChatMessage(role: .user, text: "cats are friends"))
        try await store.append(StoredChatMessage(role: .user, text: "dogs are loud"))

        // "AND" is a word here (and so the first message has it), not an operator.
        let hitsForAndAsAWord = try await store.search(words: "cats AND dogs", limit: 10)
        #expect(hitsForAndAsAWord.map(\.messageIdentifier) == [andRecord.message.id])

        // "NOT" and "OR" don't exclude or widen anything: every word has to be there.
        #expect(try await store.search(words: "cats NOT dogs", limit: 10).isEmpty)
        #expect(try await store.search(words: "cats OR dogs", limit: 10).isEmpty)
        #expect(try await store.search(words: "cats dogs", limit: 10).map(\.messageIdentifier) == [andRecord.message.id], "all words, in any place")
        #expect(try await store.search(words: "-cats", limit: 10).count == 2, "a minus is punctuation, not 'without'")
        #expect(try await store.search(words: "cats*", limit: 10).count == 2)
        #expect(try await store.search(words: "text:cats", limit: 10).isEmpty, "not a column filter: it looks for the words \"text cats\" together")
        #expect(try await store.search(words: "\"cats are\"", limit: 10).count == 2, "quotes don't make a phrase search; the words are matched on their own")
    }

    @Test func aWordWithPunctuationInsideStillFindsTheMessage() async throws {
        let store = try ElfStreamStore(elfIdentifier: "main", location: .inMemory)
        let record = try await store.append(StoredChatMessage(role: .user, text: "Call me at 5pm, e-mail is better; the check-in is at 3."))

        #expect(try await store.search(words: "check-in", limit: 5).map(\.messageIdentifier) == [record.message.id])
        #expect(try await store.search(words: "e-mail", limit: 5).map(\.messageIdentifier) == [record.message.id])
        #expect(try await store.search(words: "5pm,", limit: 5).map(\.messageIdentifier) == [record.message.id])
        #expect(try await store.search(words: "better;", limit: 5).map(\.messageIdentifier) == [record.message.id])
    }

    @Test func searchFindsWordsInOtherScripts() async throws {
        let store = try ElfStreamStore(elfIdentifier: "main", location: .inMemory)
        let hindiRecord = try await store.append(StoredChatMessage(role: .user, text: "कल पोर्टो में होटल देखना है"))
        let germanRecord = try await store.append(StoredChatMessage(role: .user, text: "Wir treffen uns in Köln, Straße 5"))

        #expect(try await store.search(words: "होटल", limit: 5).map(\.messageIdentifier) == [hindiRecord.message.id])
        #expect(try await store.search(words: "koln", limit: 5).map(\.messageIdentifier) == [germanRecord.message.id])
        #expect(try await store.search(words: "KÖLN", limit: 5).map(\.messageIdentifier) == [germanRecord.message.id])
    }

    // MARK: Excerpts

    @Test func aMarkedExcerptBecomesPlainTextWithTheMatchedRanges() {
        let start = String(ElfStreamSearchSnippet.matchStartMarker)
        let end = String(ElfStreamSearchSnippet.matchEndMarker)

        let result = ElfStreamSearchSnippet.plainText(fromMarkedSnippet: "…the \(start)hotel\(end) in \(start)Porto\(end) was nice…")

        #expect(result.snippet == "…the hotel in Porto was nice…")
        #expect(result.matchedRanges.map { String(result.snippet[$0]) } == ["hotel", "Porto"])
    }

    @Test func rangesStayRightAroundMultiByteCharacters() {
        let start = String(ElfStreamSearchSnippet.matchStartMarker)
        let end = String(ElfStreamSearchSnippet.matchEndMarker)

        let result = ElfStreamSearchSnippet.plainText(fromMarkedSnippet: "☕ \(start)Café\(end) 😀 \(start)होटल\(end) \(start)e\u{301}\(end)")

        #expect(result.snippet == "☕ Café 😀 होटल e\u{301}")
        #expect(result.matchedRanges.map { String(result.snippet[$0]) } == ["Café", "होटल", "e\u{301}"])
    }

    @Test func aMarkerWithoutAPartnerAndAnExcerptWithoutMatchesAreHandled() {
        let start = String(ElfStreamSearchSnippet.matchStartMarker)
        let end = String(ElfStreamSearchSnippet.matchEndMarker)

        let noMarkers = ElfStreamSearchSnippet.plainText(fromMarkedSnippet: "just text")
        #expect(noMarkers.snippet == "just text")
        #expect(noMarkers.matchedRanges.isEmpty)

        let unclosedStart = ElfStreamSearchSnippet.plainText(fromMarkedSnippet: "a \(start)b c")
        #expect(unclosedStart.snippet == "a b c")
        #expect(unclosedStart.matchedRanges.isEmpty)

        let strayEnd = ElfStreamSearchSnippet.plainText(fromMarkedSnippet: "a\(end) b")
        #expect(strayEnd.snippet == "a b")
        #expect(strayEnd.matchedRanges.isEmpty)

        let emptyMatch = ElfStreamSearchSnippet.plainText(fromMarkedSnippet: "a\(start)\(end)b")
        #expect(emptyMatch.snippet == "ab")
        #expect(emptyMatch.matchedRanges.isEmpty)

        let empty = ElfStreamSearchSnippet.plainText(fromMarkedSnippet: "")
        #expect(empty.snippet == "")
        #expect(empty.matchedRanges.isEmpty)
    }
}
