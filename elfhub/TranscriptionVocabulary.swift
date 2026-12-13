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
//  The user's own words ("Words to recognize", Settings › Models ›
//  Speech-to-text) are kept by `TranscriptionVocabularyStore`, on this Mac
//  only. A model told to expect words can recite them back over silence;
//  `TranscriptionEchoFilter` drops a dictation that is only that list, or a
//  last sentence that recites it (ported from OpenWhispr's
//  dictionaryEchoFilter.js, MIT; see NOTICE).
//

import Combine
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

// MARK: - The user's own words

/// "Words to recognize": names, product words and jargon the user wants
/// heard right. Saved as JSON on this Mac only (a throwaway folder in the
/// unit-test host); sent first in every speech service's keyterms and
/// listed in the dictation cleanup prompt.
@MainActor
final class TranscriptionVocabularyStore: ObservableObject {
    static let shared = TranscriptionVocabularyStore(storageDirectoryURL: defaultStorageDirectoryURL)

    /// More would crowd out the Elfs' names in the services' budgets.
    static let maximumWordCount = 200
    /// ElevenLabs refuses a keyterm of 50 characters or more.
    static let maximumWordLength = 49

    @Published private(set) var userWords: [String]

    private let storageFileURL: URL

    init(storageDirectoryURL: URL) {
        storageFileURL = storageDirectoryURL.appendingPathComponent("transcription-vocabulary.json")
        if let savedData = try? Data(contentsOf: storageFileURL),
           let savedWords = try? JSONDecoder().decode([String].self, from: savedData) {
            userWords = Self.userWords(fromLines: savedWords.joined(separator: "\n"))
        } else {
            userWords = []
        }
    }

    static var defaultStorageDirectoryURL: URL {
        if CompanionManager.isRunningUnitTests {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("elfhub-tests-vocabulary-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        let applicationSupportDirectoryURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return applicationSupportDirectoryURL.appendingPathComponent("elfhub", isDirectory: true)
    }

    /// The words one per line, for the editor.
    var editorText: String {
        userWords.joined(separator: "\n")
    }

    /// Saves what the editor holds: one word or phrase per line.
    func setUserWords(fromLines editorText: String) {
        userWords = Self.userWords(fromLines: editorText)
        do {
            try FileManager.default.createDirectory(at: storageFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(userWords).write(to: storageFileURL, options: .atomic)
        } catch {
            print("[Words to recognize] Couldn't save the list: \(error.localizedDescription)")
        }
    }

    /// Adds words learned from the user's corrections after the ones there,
    /// and saves. Returns the words actually added (not known already, and
    /// while there's room).
    @discardableResult
    func addLearnedWords(_ learnedWords: [String]) -> [String] {
        let wordsBefore = userWords
        setUserWords(fromLines: (wordsBefore + learnedWords).joined(separator: "\n"))
        let lowercasedWordsBefore = Set(wordsBefore.map { $0.lowercased() })
        return userWords.filter { !lowercasedWordsBefore.contains($0.lowercased()) }
    }

    /// One word or phrase per line: trimmed, blanks and repeats (ignoring
    /// case) left out, too-long lines skipped, at most 200. Pure.
    nonisolated static func userWords(fromLines editorText: String) -> [String] {
        var keptWords: [String] = []
        var seenLowercasedWords = Set<String>()
        for line in editorText.components(separatedBy: .newlines) {
            let trimmedWord = line.trimmingCharacters(in: .whitespaces)
            guard !trimmedWord.isEmpty, trimmedWord.count <= maximumWordLength else { continue }
            guard seenLowercasedWords.insert(trimmedWord.lowercased()).inserted else { continue }
            keptWords.append(trimmedWord)
            if keptWords.count == maximumWordCount { break }
        }
        return keptWords
    }
}

// MARK: - Recited word lists

/// A speech model told which words to expect can, over silence, recite the
/// list back ("Juniper, Clementine, Xcode."), or tack it on after the real
/// words. This drops a take that is only the list and cuts a recited last
/// sentence. Pure. Ported from OpenWhispr's `matchesDictionaryPrompt`,
/// `isSingleKeytermUtterance` and `stripTrailingDictionaryEcho` (MIT).
nonisolated enum TranscriptionEchoFilter {
    /// A recited tail is at least two of the user's words in a row.
    static let minimumTrailingEchoTermCount = 2
    /// A tail from the middle of the list must run to its end and be this long.
    static let minimumListEndEchoTermCount = 5

    /// Lowercased, letters, numbers and spaces only, single-spaced.
    static func normalized(_ text: String) -> String {
        let lettersNumbersAndSpaces = text.lowercased().unicodeScalars.filter { scalar in
            CharacterSet.letters.contains(scalar)
                || CharacterSet.decimalDigits.contains(scalar)
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
        return String(String.UnicodeScalarView(lettersNumbersAndSpaces))
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Text split at commas into normalized terms, blanks left out.
    static func normalizedTerms(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ",、，"))
            .map(normalized)
            .filter { !$0.isEmpty }
    }

    /// What the take should type: "" when it's only the list recited, else
    /// the text with any recited last sentence cut. `sentKeyterms` is the
    /// list as it was sent (most important first); a Whisper prompt carries
    /// it reversed, so both orders are checked.
    static func filteredTranscript(_ transcriptText: String, sentKeyterms: [String], userWords: [String]) -> String {
        guard !transcriptText.isEmpty, !sentKeyterms.isEmpty else { return transcriptText }
        let sentTermOrders = [sentKeyterms, Array(sentKeyterms.reversed())]
        if !isSingleKeytermUtterance(transcriptText, keyterms: sentKeyterms),
           sentTermOrders.contains(where: { isWholeTranscriptAnEcho(transcriptText, sentTermsInOrder: $0) }) {
            return ""
        }
        for sentTermsInOrder in sentTermOrders {
            let textWithoutRecitedTail = removingTrailingEcho(from: transcriptText, sentTermsInOrder: sentTermsInOrder, userWords: userWords)
            if textWithoutRecitedTail != transcriptText {
                return textWithoutRecitedTail
            }
        }
        return transcriptText
    }

    /// The whole take is the list: at least two complete entries in the
    /// order sent, making up 90 % of its words and using 70 % of the list's.
    static func isWholeTranscriptAnEcho(_ transcriptText: String, sentTermsInOrder: [String]) -> Bool {
        let sentTerms = sentTermsInOrder.map(normalized).filter { !$0.isEmpty }
        let normalizedSentList = sentTerms.joined(separator: " ")
        let normalizedTranscript = normalizedTerms(transcriptText).joined(separator: " ")
        guard !normalizedTranscript.isEmpty, !normalizedSentList.isEmpty else { return false }
        if normalizedTranscript == normalizedSentList { return true }

        let transcriptWords = normalizedTranscript.split(separator: " ").map(String.init)
        let sentListWords = normalizedSentList.split(separator: " ").map(String.init)
        if sentTerms.count == 1 {
            // One phrase can loop whole; saying its first word again is speech.
            return transcriptWords.count % sentListWords.count == 0
                && transcriptWords.enumerated().allSatisfy { wordIndex, transcriptWord in
                    transcriptWord == sentListWords[wordIndex % sentListWords.count]
                }
        }

        // Only complete entries, in the order sent, count.
        let paddedTranscript = " \(normalizedTranscript) "
        let uniqueTranscriptWords = Set(transcriptWords)
        var matchedWords = Set<String>()
        var searchStartIndex = paddedTranscript.startIndex
        var matchedTermCount = 0
        for sentTerm in sentTerms {
            let termWords = sentTerm.split(separator: " ").map(String.init)
            guard let firstTermWord = termWords.first, uniqueTranscriptWords.contains(firstTermWord) else { continue }
            guard let matchRange = paddedTranscript.range(of: " \(sentTerm) ", range: searchStartIndex..<paddedTranscript.endIndex) else { continue }
            // The next entry may share this one's closing space.
            searchStartIndex = paddedTranscript.index(before: matchRange.upperBound)
            matchedTermCount += 1
            matchedWords.formUnion(termWords)
        }

        let shareOfTranscriptFromTheList = Double(matchedWords.count) / Double(uniqueTranscriptWords.count)
        let shareOfTheListUsed = Double(matchedWords.count) / Double(Set(sentListWords).count)
        return matchedTermCount >= 2 && shareOfTranscriptFromTheList >= 0.9 && shareOfTheListUsed >= 0.7
    }

    /// Saying one multi-word keyterm, or part of it, is ordinary dictation.
    static func isSingleKeytermUtterance(_ transcriptText: String, keyterms: [String]) -> Bool {
        let transcriptWords = normalized(transcriptText).split(separator: " ").map(String.init)
        guard !transcriptWords.isEmpty else { return false }
        return keyterms.contains { keyterm in
            let keytermWords = normalized(keyterm).split(separator: " ").map(String.init)
            return transcriptWords.count <= keytermWords.count
                && transcriptWords.allSatisfy { keytermWords.contains($0) }
        }
    }

    /// Cuts a last sentence that recites the user's words in the list's own
    /// order: starting on one of them, at least two of them, and opening
    /// the list (or, five or more long, closing it).
    static func removingTrailingEcho(from transcriptText: String, sentTermsInOrder: [String], userWords: [String]) -> String {
        let userTerms = Set(userWords.flatMap(normalizedTerms))
        let sentTerms = sentTermsInOrder.flatMap(normalizedTerms)
        let countOfUserTerms: ([String]) -> Int = { terms in terms.filter { userTerms.contains($0) }.count }
        guard countOfUserTerms(sentTerms) >= minimumTrailingEchoTermCount else { return transcriptText }
        var firstIndexOfSentTerm: [String: Int] = [:]
        for (termIndex, sentTerm) in sentTerms.enumerated() where firstIndexOfSentTerm[sentTerm] == nil {
            firstIndexOfSentTerm[sentTerm] = termIndex
        }

        let body = transcriptText.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        guard let tailStartIndex = startOfLastSentence(in: body) else { return transcriptText }

        let tailTerms = normalizedTerms(String(body[tailStartIndex...]))
        guard let firstTailTerm = tailTerms.first, userTerms.contains(firstTailTerm),
              countOfUserTerms(tailTerms) >= minimumTrailingEchoTermCount else { return transcriptText }
        let tailTermIndexes = tailTerms.map { firstIndexOfSentTerm[$0] }
        for position in 1..<tailTermIndexes.count {
            guard let currentIndex = tailTermIndexes[position], let previousIndex = tailTermIndexes[position - 1],
                  currentIndex == previousIndex + 1 else { return transcriptText }
        }
        let opensTheList = tailTermIndexes.first == 0
        let closesTheList = tailTermIndexes.count >= minimumListEndEchoTermCount && tailTermIndexes.last == sentTerms.count - 1
        guard opensTheList || closesTheList else { return transcriptText }
        return String(body[..<tailStartIndex]).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
    }

    /// Where the last sentence starts, after a ".", "!" or "?" and a space
    /// (so "Node.js" stays whole); a period after an abbreviation, an
    /// initial or a list number doesn't end a sentence. Nil when there's
    /// only one sentence.
    private static func startOfLastSentence(in body: String) -> String.Index? {
        guard let sentenceBreakExpression = try? NSRegularExpression(pattern: "[.!?]\\s+|[。！？]\\s*"),
              let nonTerminalPeriodExpression = try? NSRegularExpression(
                pattern: "(?:(?:^|[\\s(])(?:etc|vs|mrs?|ms|dr|st|jr|sra?|prof|incl|esp|approx|ca|cf|al|no|nr|ex|ej|vgl|bzw|usw|\\p{L}|\\d{1,2})|\\p{L}\\.\\p{L})$|\\.$",
                options: [.caseInsensitive]
              ) else { return nil }
        let wholeRange = NSRange(body.startIndex..., in: body)
        var lastSentenceStart: String.Index?
        for sentenceBreak in sentenceBreakExpression.matches(in: body, range: wholeRange) {
            guard let breakRange = Range(sentenceBreak.range, in: body), breakRange.upperBound < body.endIndex else { continue }
            if body[breakRange.lowerBound] == "." {
                let textBeforePeriod = String(body[..<breakRange.lowerBound])
                let beforeRange = NSRange(textBeforePeriod.startIndex..., in: textBeforePeriod)
                if nonTerminalPeriodExpression.firstMatch(in: textBeforePeriod, range: beforeRange) != nil { continue }
            }
            lastSentenceStart = breakRange.upperBound
        }
        guard let lastSentenceStart, lastSentenceStart > body.startIndex else { return nil }
        return lastSentenceStart
    }
}
