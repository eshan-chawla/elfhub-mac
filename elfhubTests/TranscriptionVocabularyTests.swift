//
//  TranscriptionVocabularyTests.swift
//  elfhubTests
//
//  The words speech-to-text is told to expect: each service gets the
//  priority-ordered list cut to its own limits, most important first.
//

import Foundation
import Testing
@testable import elfhub

struct TranscriptionVocabularyTests {

    @Test func elevenLabsGetsAtMostAThousandCharactersInAll() {
        let tenCharacterTerms = (0..<150).map { String(format: "Term%06d", $0) }
        let selectedKeyterms = TranscriptionKeytermBudget.selectKeyterms(
            from: tenCharacterTerms,
            within: .elevenLabsRealtime
        )
        #expect(selectedKeyterms.count == 100, "100 terms of 10 characters is exactly the 1,000-character budget")
        #expect(selectedKeyterms.reduce(0) { $0 + $1.count } <= 1_000)
        #expect(selectedKeyterms.first == "Term000000", "the front of the list is kept")
    }

    @Test func longTermsAreSkippedAndShorterOnesStillFit() {
        let tooLongTerm = String(repeating: "x", count: 51)
        let selectedKeyterms = TranscriptionKeytermBudget.selectKeyterms(
            from: ["Juniper", tooLongTerm, "Clementine"],
            within: .elevenLabsRealtime
        )
        #expect(selectedKeyterms == ["Juniper", "Clementine"])

        // 19 × 50 + 45 = 995 characters: "Pipster" would make 1,002, "Pip" 998.
        let fiftyCharacterTerms = (0..<19).map { termIndex in String(format: "%02d", termIndex) + String(repeating: "y", count: 48) }
        let fortyFiveCharacterTerm = String(repeating: "z", count: 45)
        let afterTheBudget = TranscriptionKeytermBudget.selectKeyterms(
            from: fiftyCharacterTerms + [fortyFiveCharacterTerm, "Pipster", "Pip"],
            within: .elevenLabsRealtime
        )
        #expect(afterTheBudget.reduce(0) { $0 + $1.count } == 998)
        #expect(!afterTheBudget.contains("Pipster"), "a term that would go over 1,000 characters is skipped")
        #expect(afterTheBudget.last == "Pip", "a shorter term after it still fits")
    }

    @Test func blanksAndRepeatsAreLeftOutIgnoringCase() {
        let selectedKeyterms = TranscriptionKeytermBudget.selectKeyterms(
            from: ["Juniper", " juniper ", "", "   ", "Clementine"],
            within: .assemblyAI
        )
        #expect(selectedKeyterms == ["Juniper", "Clementine"])
    }

    @Test func openAIKeywordsLoseTheCharactersThatWouldFailTheRequest() {
        let selectedKeywords = TranscriptionKeytermBudget.selectKeyterms(
            from: ["<Juniper>", "Next.js\nlocalhost", "elfhub"],
            within: .openAIKeywords
        )
        #expect(selectedKeywords == ["Juniper", "Next.jslocalhost", "elfhub"])
        #expect(selectedKeywords.allSatisfy { !$0.contains("<") && !$0.contains(">") && !$0.contains("\n") })
    }

    @Test func assemblyAIAndOpenAIHaveTheirOwnCounts() {
        let manyTerms = (0..<1_200).map { "Term\($0)" }
        #expect(TranscriptionKeytermBudget.selectKeyterms(from: manyTerms, within: .assemblyAI).count == 100)
        #expect(TranscriptionKeytermBudget.selectKeyterms(from: manyTerms, within: .openAIKeywords).count == 900)
    }

    @Test func whisperPromptsPutTheMostImportantTermsLastAndStayUnderGroqsLimit() throws {
        let promptText = try #require(TranscriptionKeytermBudget.whisperPromptText(
            priorityOrderedKeyterms: ["Juniper", "Clementine", "localhost"]
        ))
        #expect(promptText == "Vocabulary: localhost, Clementine, Juniper.")

        let manyTerms = (0..<500).map { "Term\($0)" }
        let longPromptText = try #require(TranscriptionKeytermBudget.whisperPromptText(priorityOrderedKeyterms: manyTerms))
        #expect(longPromptText.count <= TranscriptionKeytermBudget.maximumWhisperPromptCharacterCount)
        #expect(longPromptText.hasSuffix("Term0."), "the first term in priority ends the prompt, where Whisper keeps it")

        #expect(TranscriptionKeytermBudget.whisperPromptText(priorityOrderedKeyterms: []) == nil)
    }
}
