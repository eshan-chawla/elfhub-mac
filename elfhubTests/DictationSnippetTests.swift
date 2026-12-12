//
//  DictationSnippetTests.swift
//  elfhubTests
//
//  Spoken snippets: a phrase said while dictating ("my address") is typed
//  as the text saved for it. Only in Dictate takes, after cleanup, so the
//  saved text is typed exactly as saved.
//

import Foundation
import Testing
@testable import elfhub

struct DictationSnippetTests {

    private let addressSnippet = DictationSnippet(trigger: "my address", expansion: "12 Elm Street, Springfield")
    private let workAddressSnippet = DictationSnippet(trigger: "my work address", expansion: "1 Market Square")
    private let signOffSnippet = DictationSnippet(trigger: "sign off", expansion: "Best,\nSam")

    // MARK: Expanding

    @Test func aTriggerIsTypedAsItsTextWhateverItsCase() {
        let expansion = DictationSnippetExpander.expanded("Send it to My address.", snippets: [addressSnippet])
        #expect(expansion.text == "Send it to 12 Elm Street, Springfield.")
        #expect(expansion.expandedCount == 1)
    }

    @Test func punctuationTheRecognizerPutBetweenTheWordsStillMatches() {
        #expect(DictationSnippetExpander.expanded("Thanks. Sign-off", snippets: [signOffSnippet]).text == "Thanks. Best,\nSam")
        #expect(DictationSnippetExpander.expanded("thanks, sign, off", snippets: [signOffSnippet]).text == "thanks, Best,\nSam")
    }

    @Test func onlyWholeWordsMatch() {
        let snippet = DictationSnippet(trigger: "sig", expansion: "SIGNATURE")
        #expect(DictationSnippetExpander.expanded("my signature", snippets: [snippet]).expandedCount == 0)
        #expect(DictationSnippetExpander.expanded("my sig", snippets: [snippet]).text == "my SIGNATURE")
    }

    @Test func theLongerTriggerWins() {
        let expansion = DictationSnippetExpander.expanded(
            "Ship it to my work address, not my address",
            snippets: [addressSnippet, workAddressSnippet]
        )
        #expect(expansion.text == "Ship it to 1 Market Square, not 12 Elm Street, Springfield")
        #expect(expansion.expandedCount == 2)
    }

    @Test func theSavedTextIsTypedLiterally() {
        let snippet = DictationSnippet(trigger: "price", expansion: #"$1 \0 (each)"#)
        #expect(DictationSnippetExpander.expanded("the price", snippets: [snippet]).text == #"the $1 \0 (each)"#)
    }

    // MARK: With cleanup

    @Test func aCleanedTakeIsExpandedWhenItKeptTheTriggers() {
        let textToType = DictationSnippetExpander.textToType(
            rawTranscript: "um send it to my address",
            cleanedText: "Send it to my address.",
            snippets: [addressSnippet]
        )
        #expect(textToType == "Send it to 12 Elm Street, Springfield.")
    }

    @Test func whenCleanupLosesATriggerTheExpandedRawWordsAreTyped() {
        let textToType = DictationSnippetExpander.textToType(
            rawTranscript: "um send it to my address",
            cleanedText: "Send it to my home.",
            snippets: [addressSnippet]
        )
        #expect(textToType == "um send it to 12 Elm Street, Springfield")
    }

    @Test func withoutCleanupTheRawWordsAreExpanded() {
        #expect(DictationSnippetExpander.textToType(rawTranscript: "my address", cleanedText: nil, snippets: [addressSnippet])
                == "12 Elm Street, Springfield")
        #expect(DictationSnippetExpander.textToType(rawTranscript: "hello", cleanedText: "Hello.", snippets: [])
                == "Hello.")
    }

    // MARK: Saving

    @Test func blankRepeatedAndTooLongTriggersAreLeftOut() {
        let cleanedSnippets = DictationSnippetStore.cleanedSnippets([
            DictationSnippet(trigger: "  my address ", expansion: "12 Elm Street"),
            DictationSnippet(trigger: "My Address", expansion: "somewhere else"),
            DictationSnippet(trigger: "", expansion: "no trigger"),
            DictationSnippet(trigger: "no text", expansion: "  "),
            DictationSnippet(trigger: String(repeating: "a", count: 50), expansion: "too long a trigger"),
        ])
        #expect(cleanedSnippets.map(\.trigger) == ["my address"])
        #expect(cleanedSnippets.first?.expansion == "12 Elm Street")
    }

    @Test @MainActor func snippetsAreKeptOnThisMac() throws {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-snippet-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: storageDirectoryURL) }

        let store = DictationSnippetStore(storageDirectoryURL: storageDirectoryURL)
        #expect(store.snippets.isEmpty)
        store.setSnippets([addressSnippet, signOffSnippet])

        let reopenedStore = DictationSnippetStore(storageDirectoryURL: storageDirectoryURL)
        #expect(reopenedStore.snippets == [addressSnippet, signOffSnippet])
        #expect(reopenedStore.triggers == ["my address", "sign off"])
    }
}
