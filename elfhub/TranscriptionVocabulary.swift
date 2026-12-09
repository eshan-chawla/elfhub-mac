//
//  TranscriptionVocabulary.swift
//  elfhub
//
//  The words speech-to-text is told to expect (keyterms), and how many of
//  them each service takes. Every service has its own limits, and going over
//  them makes the request fail (ElevenLabs closes the socket; OpenAI rejects
//  a keyword with "<", ">" or a line break), so the list is cut to fit each
//  one. The list is in priority order — the user's own words, then the
//  Elfs' names, then elfhub's built-in words — and cutting keeps the front.
//

import Foundation

/// Cuts a priority-ordered keyterm list to what one service accepts. Pure,
/// so it can be tested.
enum TranscriptionKeytermBudget {

    struct Limits: Equatable {
        /// The most terms the service accepts.
        let maximumTermCount: Int
        /// The most characters all terms may add up to, if the service has
        /// such a limit.
        let maximumTotalCharacterCount: Int?
        /// The longest single term the service accepts, if it has a limit.
        let maximumTermLength: Int?
        /// Characters the service rejects; they're removed from each term.
        let charactersToRemove: CharacterSet?

        /// ElevenLabs Scribe realtime: at most 100 terms and 1,000
        /// characters in all, each under 50 characters. Over that, the
        /// server closes the connection.
        static let elevenLabsRealtime = Limits(
            maximumTermCount: 100,
            maximumTotalCharacterCount: 1_000,
            maximumTermLength: 50,
            charactersToRemove: nil
        )

        /// AssemblyAI's `keyterms_prompt`.
        static let assemblyAI = Limits(
            maximumTermCount: 100,
            maximumTotalCharacterCount: nil,
            maximumTermLength: nil,
            charactersToRemove: nil
        )

        /// OpenAI's `keywords` for gpt-transcribe: the whole request is
        /// rejected if a keyword has "<", ">" or a line break.
        static let openAIKeywords = Limits(
            maximumTermCount: 900,
            maximumTotalCharacterCount: nil,
            maximumTermLength: nil,
            charactersToRemove: CharacterSet(charactersIn: "<>").union(.newlines)
        )

        /// Apple's `contextualStrings`.
        static let appleContextualStrings = Limits(
            maximumTermCount: 100,
            maximumTotalCharacterCount: nil,
            maximumTermLength: nil,
            charactersToRemove: nil
        )
    }

    /// The terms to send, in the order given: trimmed, cleaned of characters
    /// the service rejects, blanks and repeats (ignoring case) left out. A
    /// term too long for the service is skipped; a term that would go over
    /// the total character limit is skipped too, and later shorter ones may
    /// still fit.
    static func selectKeyterms(from priorityOrderedKeyterms: [String], within limits: Limits) -> [String] {
        var selectedKeyterms: [String] = []
        var seenLowercasedKeyterms = Set<String>()
        var totalCharacterCount = 0

        for keyterm in priorityOrderedKeyterms {
            guard selectedKeyterms.count < limits.maximumTermCount else { break }

            var cleanedKeyterm = keyterm
            if let charactersToRemove = limits.charactersToRemove {
                cleanedKeyterm = String(cleanedKeyterm.unicodeScalars.filter { !charactersToRemove.contains($0) })
            }
            cleanedKeyterm = cleanedKeyterm.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanedKeyterm.isEmpty else { continue }

            if let maximumTermLength = limits.maximumTermLength, cleanedKeyterm.count > maximumTermLength {
                continue
            }
            if let maximumTotalCharacterCount = limits.maximumTotalCharacterCount,
               totalCharacterCount + cleanedKeyterm.count > maximumTotalCharacterCount {
                continue
            }
            guard seenLowercasedKeyterms.insert(cleanedKeyterm.lowercased()).inserted else { continue }

            selectedKeyterms.append(cleanedKeyterm)
            totalCharacterCount += cleanedKeyterm.count
        }
        return selectedKeyterms
    }

    /// Whisper-family endpoints (Groq, a local server, OpenAI's older
    /// models) take the vocabulary only inside the `prompt`. Groq rejects a
    /// prompt over 896 characters, so it stays within 890. Whisper keeps the
    /// prompt's end when it has to cut, so the most important terms go
    /// last. Nil when there are no terms.
    static let maximumWhisperPromptCharacterCount = 890

    static func whisperPromptText(priorityOrderedKeyterms: [String]) -> String? {
        let promptOpening = "Vocabulary: "
        let promptClosing = "."
        let separator = ", "
        let characterBudgetForTerms = maximumWhisperPromptCharacterCount - promptOpening.count - promptClosing.count

        var keytermsThatFit: [String] = []
        var charactersUsed = 0
        for keyterm in selectKeyterms(
            from: priorityOrderedKeyterms,
            within: Limits(maximumTermCount: .max, maximumTotalCharacterCount: nil, maximumTermLength: nil, charactersToRemove: .newlines)
        ) {
            let charactersThisTermNeeds = keyterm.count + (keytermsThatFit.isEmpty ? 0 : separator.count)
            guard charactersUsed + charactersThisTermNeeds <= characterBudgetForTerms else { continue }
            keytermsThatFit.append(keyterm)
            charactersUsed += charactersThisTermNeeds
        }
        guard !keytermsThatFit.isEmpty else { return nil }

        // Lowest priority first, so the most important terms end the prompt.
        return promptOpening + keytermsThatFit.reversed().joined(separator: separator) + promptClosing
    }
}
