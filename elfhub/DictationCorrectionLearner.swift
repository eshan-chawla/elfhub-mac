//
//  DictationCorrectionLearner.swift
//  elfhub
//
//  Learn from my corrections (Settings › Dictation, off by default). After
//  a Dictate take is typed, elfhub reads that one field for 30 seconds.
//  When the user fixes a misheard word there ("Shunade" → "Sinead"), the
//  fixed word joins Words to recognize, so speech-to-text hears it next
//  time. The field's text stays in memory only: it never leaves the Mac,
//  never reaches a model and is never logged; only the learned words are
//  kept, in Words to recognize.
//
//  Never watched: elfhub's own window, password fields, privacy-blocked
//  apps, private websites, a field over 10,240 characters, or anything
//  while the screen is locked. Only the field the words went into is read,
//  never whatever is focused later. A new take, a push-to-talk press or a
//  screen run ends the watch.
//
//  Which words count is ported from OpenWhispr's correctionLearner.js
//  (MIT; see NOTICE): find the part of the field that holds the take,
//  line its words up with the take's (longest common subsequence), and
//  keep a word taken out and another put in its place as a fix — unless
//  more than half the words changed (a rewrite), the new word is under 3
//  letters, already known, the same ignoring case, an everyday word, or
//  too unlike the old one to be a mishearing.
//

import AppKit
import Foundation

/// Which fixed words to learn. Pure.
nonisolated enum DictationCorrectionLearner {
    /// A fix is kept only if the words are this alike: edit distance over
    /// the longer word's length. "Shunade" → "Sinead" is 0.57.
    static let maximumEditDistanceRatio = 0.65
    /// More than this share of the take's words changed is a rewrite.
    static let maximumSubstitutedShare = 0.5
    static let minimumWordLength = 3

    /// Swapping one everyday word for another ("why" → "what") is a content
    /// edit, not vocabulary. Words under three letters are already left out.
    static let everydayWords: Set<String> = Set("""
        the and for not with you this but his from they say her she will one all would
        there their what out about who get which when make can like time just him know
        take into year your good some could them see other than then now look only come
        over think also back after use two how our work first well way even new want
        because any these give day most are was were been has had did does said went
        made got came took saw knew thought where why here very much many still too again
        off down never every own same another both each few more less last next while
        before through under between should might must being have that its yes okay
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// The fixed words worth learning from the field as it is now, given
    /// the text the take typed and the words already known.
    static func learnedWords(originalText: String, fieldText: String, knownWords: [String]) -> [String] {
        guard !originalText.isEmpty, !fieldText.isEmpty, originalText != fieldText else { return [] }
        let editedRegion = editedRegion(originalText: originalText, fieldText: fieldText)
        guard editedRegion != originalText else { return [] }

        let originalWords = words(in: originalText)
        let editedWords = words(in: editedRegion)
        guard !originalWords.isEmpty, !editedWords.isEmpty else { return [] }

        let substitutions = substitutions(originalWords: originalWords, editedWords: editedWords)
        guard Double(substitutions.count) <= Double(originalWords.count) * maximumSubstitutedShare else { return [] }

        let lowercasedKnownWords = Set(knownWords.map { $0.lowercased() })
        var lowercasedLearnedWords = Set<String>()
        var learnedWords: [String] = []
        for (originalWord, correctedWord) in substitutions {
            let lowercasedCorrectedWord = correctedWord.lowercased()
            guard !lowercasedKnownWords.contains(lowercasedCorrectedWord),
                  !lowercasedLearnedWords.contains(lowercasedCorrectedWord),
                  originalWord.lowercased() != lowercasedCorrectedWord,
                  correctedWord.count >= minimumWordLength,
                  !everydayWords.contains(lowercasedCorrectedWord) else { continue }
            let editDistance = editDistance(originalWord.lowercased(), lowercasedCorrectedWord)
            let longerWordLength = max(originalWord.count, correctedWord.count)
            guard Double(editDistance) / Double(longerWordLength) <= maximumEditDistanceRatio else { continue }
            learnedWords.append(correctedWord)
            lowercasedLearnedWords.insert(lowercasedCorrectedWord)
        }
        return learnedWords
    }

    /// The words of a text, without the punctuation around each.
    static func words(in text: String) -> [String] {
        let wordCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
        return text
            .split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: wordCharacters.inverted) }
            .filter { !$0.isEmpty }
    }

    /// The part of the field that holds the take: the whole field when it's
    /// not much longer than the take, the take itself when it's there
    /// untouched, else the run of words that shares the most with it (at
    /// least 30 %; otherwise the whole field).
    private static func editedRegion(originalText: String, fieldText: String) -> String {
        if Double(fieldText.count) <= Double(originalText.count) * 1.5 {
            return fieldText
        }
        if fieldText.contains(originalText) {
            return originalText
        }
        let originalWords = words(in: originalText)
        let fieldWords = words(in: fieldText)
        let windowSize = originalWords.count
        guard fieldWords.count > windowSize, windowSize > 0 else { return fieldText }

        var bestWindowStart = 0
        var bestMatchCount = -1
        for windowStart in 0...(fieldWords.count - windowSize) {
            var matchCount = 0
            for wordOffset in 0..<windowSize
            where fieldWords[windowStart + wordOffset].lowercased() == originalWords[wordOffset].lowercased() {
                matchCount += 1
            }
            if matchCount > bestMatchCount {
                bestMatchCount = matchCount
                bestWindowStart = windowStart
            }
        }
        guard Double(bestMatchCount) >= Double(windowSize) * 0.3 else { return fieldText }
        return fieldWords[bestWindowStart..<(bestWindowStart + windowSize)].joined(separator: " ")
    }

    /// Lines the words up (longest common subsequence, ignoring case); a
    /// word taken out right before one put in is a substitution.
    private static func substitutions(originalWords: [String], editedWords: [String]) -> [(String, String)] {
        let originalCount = originalWords.count
        let editedCount = editedWords.count
        var commonLengths = Array(repeating: Array(repeating: 0, count: editedCount + 1), count: originalCount + 1)
        for originalIndex in 1...originalCount {
            for editedIndex in 1...editedCount {
                if originalWords[originalIndex - 1].lowercased() == editedWords[editedIndex - 1].lowercased() {
                    commonLengths[originalIndex][editedIndex] = commonLengths[originalIndex - 1][editedIndex - 1] + 1
                } else {
                    commonLengths[originalIndex][editedIndex] = max(
                        commonLengths[originalIndex - 1][editedIndex],
                        commonLengths[originalIndex][editedIndex - 1]
                    )
                }
            }
        }

        // Walk back from the end: (original word or nil, edited word or nil).
        var alignedPairs: [(String?, String?)] = []
        var originalIndex = originalCount
        var editedIndex = editedCount
        while originalIndex > 0 || editedIndex > 0 {
            if originalIndex > 0, editedIndex > 0,
               originalWords[originalIndex - 1].lowercased() == editedWords[editedIndex - 1].lowercased() {
                alignedPairs.insert((originalWords[originalIndex - 1], editedWords[editedIndex - 1]), at: 0)
                originalIndex -= 1
                editedIndex -= 1
            } else if editedIndex > 0,
                      originalIndex == 0 || commonLengths[originalIndex][editedIndex - 1] >= commonLengths[originalIndex - 1][editedIndex] {
                alignedPairs.insert((nil, editedWords[editedIndex - 1]), at: 0)
                editedIndex -= 1
            } else {
                alignedPairs.insert((originalWords[originalIndex - 1], nil), at: 0)
                originalIndex -= 1
            }
        }

        var substitutions: [(String, String)] = []
        guard alignedPairs.count > 1 else { return substitutions }
        for pairIndex in 0..<(alignedPairs.count - 1) {
            let (originalWord, editedWord) = alignedPairs[pairIndex]
            let (nextOriginalWord, nextEditedWord) = alignedPairs[pairIndex + 1]
            if let originalWord, editedWord == nil, nextOriginalWord == nil, let nextEditedWord {
                substitutions.append((originalWord, nextEditedWord))
            }
        }
        return substitutions
    }

    /// Levenshtein distance between two words.
    static func editDistance(_ firstWord: String, _ secondWord: String) -> Int {
        let firstCharacters = Array(firstWord)
        let secondCharacters = Array(secondWord)
        guard !firstCharacters.isEmpty else { return secondCharacters.count }
        guard !secondCharacters.isEmpty else { return firstCharacters.count }
        var previousRow = Array(0...secondCharacters.count)
        for firstIndex in 1...firstCharacters.count {
            var currentRow = [firstIndex] + Array(repeating: 0, count: secondCharacters.count)
            for secondIndex in 1...secondCharacters.count {
                if firstCharacters[firstIndex - 1] == secondCharacters[secondIndex - 1] {
                    currentRow[secondIndex] = previousRow[secondIndex - 1]
                } else {
                    currentRow[secondIndex] = 1 + min(previousRow[secondIndex], currentRow[secondIndex - 1], previousRow[secondIndex - 1])
                }
            }
            previousRow = currentRow
        }
        return previousRow[secondCharacters.count]
    }
}

/// When the watched field counts as edited: its text has to stay the same
/// for 1.5 s, and the watch lasts 30 s. Pure; fed each reading.
nonisolated struct DictationCorrectionWatch: Equatable {
    static let watchSeconds: TimeInterval = 30
    static let pollSeconds: TimeInterval = 0.5
    static let settleSeconds: TimeInterval = 1.5
    /// A longer field (a whole document) isn't read.
    static let maximumFieldCharacterCount = 10_240

    enum Step: Equatable {
        case keepWatching
        case learn(fieldText: String)
        case learnThenStop(fieldText: String)
        case stop
    }

    let startDate: Date
    private var lastSeenFieldText: String?
    private var lastLearnedFieldText: String?
    private var lastChangeDate: Date?

    init(startDate: Date) {
        self.startDate = startDate
    }

    /// One reading of the field; nil when it can't be read (gone, a
    /// password field, too long).
    mutating func step(fieldText: String?, at date: Date) -> Step {
        guard let fieldText, fieldText.count <= Self.maximumFieldCharacterCount else { return .stop }
        guard let previousFieldText = lastSeenFieldText else {
            // The first reading is the field as the take left it.
            lastSeenFieldText = fieldText
            lastLearnedFieldText = fieldText
            return .keepWatching
        }
        if fieldText != previousFieldText {
            lastSeenFieldText = fieldText
            lastChangeDate = date
        }
        let hasUnlearnedEdit = lastSeenFieldText != lastLearnedFieldText
        if date.timeIntervalSince(startDate) >= Self.watchSeconds - 0.001 {
            return hasUnlearnedEdit ? .learnThenStop(fieldText: fieldText) : .stop
        }
        if hasUnlearnedEdit, let lastChangeDate, date.timeIntervalSince(lastChangeDate) >= Self.settleSeconds - 0.001 {
            lastLearnedFieldText = fieldText
            return .learn(fieldText: fieldText)
        }
        return .keepWatching
    }
}

/// The reads the correction watch makes, on the one field it was given:
/// Accessibility in the app (`live`), a fake in tests, so tests never call
/// live Accessibility or wait out real polls. Nothing here looks up the
/// focused field: the watch never reads a field it wasn't handed.
struct DictationCorrectionFieldAccess {
    var frontmostProcessIdentifier: () -> pid_t?
    /// What is known of the field, judged again before it is read.
    var readElementFacts: (_ elementReference: AccessibilityElementReference) async -> AccessibilityElementFacts?
    /// The field's text; nil when it can't be read (gone, a password field, too long).
    var readFieldText: (_ elementReference: AccessibilityElementReference, _ maximumCharacterCount: Int) async -> String?
    var isScreenUnavailable: () -> Bool
    /// Returns after one poll interval; returns at once when the watch is cancelled.
    var waitForNextPoll: () async -> Void

    @MainActor
    static var live: DictationCorrectionFieldAccess {
        DictationCorrectionFieldAccess(
            frontmostProcessIdentifier: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            readElementFacts: { elementReference in
                await AccessibilityElementLocator.elementFacts(of: elementReference)
            },
            readFieldText: { elementReference, maximumCharacterCount in
                await AccessibilityElementLocator.fieldText(of: elementReference, maximumCharacterCount: maximumCharacterCount)
            },
            isScreenUnavailable: { ComputerUseWakeGuards.forThisProcess().currentSessionUnavailability() != nil },
            waitForNextPoll: {
                try? await Task.sleep(nanoseconds: UInt64(DictationCorrectionWatch.pollSeconds * 1_000_000_000))
            }
        )
    }
}

/// Reads the field a take went into, for 30 seconds, and learns the words
/// the user fixed there.
@MainActor
final class DictationCorrectionWatcher {
    /// Told the words just added to Words to recognize.
    var onWordsLearned: ([String]) -> Void = { _ in }

    private let fieldAccess: DictationCorrectionFieldAccess
    private var watchTask: Task<Void, Never>?

    /// Nil: the live field access (tests pass a fake's).
    init(fieldAccess: DictationCorrectionFieldAccess? = nil) {
        self.fieldAccess = fieldAccess ?? .live
    }

    /// A watch was started and hasn't been stopped.
    var isWatching: Bool { watchTask != nil }

    /// Watches `typedElementReference`: the element the words went into,
    /// kept at insert time. With none there is no watch, and never one of
    /// whatever field is focused later (the user may have tabbed on).
    func startWatching(
        insertedText: String,
        target: DictationTarget,
        typedElementReference: AccessibilityElementReference?
    ) {
        stopWatching()
        let originalText = insertedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let typedElementReference, !originalText.isEmpty, !target.isElfhubItself else { return }
        // Never a privacy-blocked app (owning the field or in front) or a
        // private website.
        guard DictationPrivacyGate.mayReadField(
            focusedElementFacts: target.focusedTextFieldContext?.elementFacts,
            frontmostBundleIdentifier: target.bundleIdentifier
        ) else { return }
        watchTask = Task { @MainActor [weak self] in
            await self?.watch(originalText: originalText, target: target, typedElementReference: typedElementReference)
        }
    }

    func stopWatching() {
        watchTask?.cancel()
        watchTask = nil
    }

    /// Returns when the running watch has ended. Tests await it.
    func waitUntilWatchEnds() async {
        await watchTask?.value
    }

    private func watch(
        originalText: String,
        target: DictationTarget,
        typedElementReference: AccessibilityElementReference
    ) async {
        await fieldAccess.waitForNextPoll()
        guard !Task.isCancelled,
              fieldAccess.frontmostProcessIdentifier() == target.processIdentifier,
              let typedElementFacts = await fieldAccess.readElementFacts(typedElementReference),
              !typedElementFacts.isSecureTextField,
              // The typed field, judged again (the target app is in front).
              DictationPrivacyGate.mayReadField(
                  focusedElementFacts: typedElementFacts,
                  frontmostBundleIdentifier: target.bundleIdentifier
              ) else { return }

        var correctionWatch = DictationCorrectionWatch(startDate: Date())
        while !Task.isCancelled {
            let fieldText = fieldAccess.isScreenUnavailable()
                ? nil
                : await fieldAccess.readFieldText(typedElementReference, DictationCorrectionWatch.maximumFieldCharacterCount)
            guard !Task.isCancelled else { return }
            switch correctionWatch.step(fieldText: fieldText, at: Date()) {
            case .keepWatching:
                break
            case let .learn(editedFieldText):
                learn(originalText: originalText, fieldText: editedFieldText)
            case let .learnThenStop(editedFieldText):
                learn(originalText: originalText, fieldText: editedFieldText)
                return
            case .stop:
                return
            }
            await fieldAccess.waitForNextPoll()
        }
    }

    private func learn(originalText: String, fieldText: String) {
        let vocabularyStore = TranscriptionVocabularyStore.shared
        let learnedWords = DictationCorrectionLearner.learnedWords(
            originalText: originalText,
            fieldText: fieldText,
            knownWords: vocabularyStore.userWords
        )
        guard !learnedWords.isEmpty else { return }
        let addedWords = vocabularyStore.addLearnedWords(learnedWords)
        guard !addedWords.isEmpty else { return }
        print("🎙️ Learn from my corrections: added \(addedWords.count) word(s) to Words to recognize")
        onWordsLearned(addedWords)
    }
}
