//
//  ScreenMarkTimeline.swift
//  elfhub
//
//  Marks in time with speech (Show S2). Each mark carries a cue: a few
//  words of the reply it goes with (the sentence its tag follows, or the
//  annotate tool's `with_words`). While a reply is being spoken, a mark
//  waits for the sentence holding its cue and is drawn stroke by stroke as
//  that sentence is said; marks sharing a sentence are drawn one after the
//  other across it. The user interrupting pauses the pen where it is; the
//  Elf answering again (or that turn ending) finishes what was left. With
//  Reduce Motion a mark appears whole when its sentence starts. With no
//  speech (a typed reply with the voice off), marks appear whole at once.
//
//  This is the design rule's second named exception to "nothing fades or
//  slides in by itself" ("Pen draws", decided 2026-12-18), beside the
//  welcome's arrival: the pen moves only as the words are said.
//
//  Pure: the overlay feeds it speech events and reads each mark's progress.
//

import Foundation

// MARK: - Cues

enum ScreenMarkSpokenCue {
    /// Enough words to find the sentence again, few enough to stay inside it.
    static let maximumCueWordCount = 6

    /// Lowercase letters and digits as words, one space apart: what both
    /// sides of a match are reduced to, so markdown and punctuation (which
    /// speech drops) never stop a match.
    static func normalizedWords(_ text: String) -> String {
        var words: [String] = []
        var currentWord = ""
        for character in text.lowercased() {
            if character.isLetter || character.isNumber {
                currentWord.append(character)
            } else if !currentWord.isEmpty {
                words.append(currentWord)
                currentWord = ""
            }
        }
        if !currentWord.isEmpty { words.append(currentWord) }
        return words.joined(separator: " ")
    }

    /// Whether a spoken sentence (already normalized) holds the cue, as
    /// whole words.
    static func sentence(_ normalizedSentence: String, contains cue: String) -> Bool {
        guard !cue.isEmpty else { return false }
        return (" " + normalizedSentence + " ").contains(" " + cue + " ")
    }

    /// A tag's cue: the last words of the sentence it follows (or sits in).
    /// A tag before any words goes with the first sentence after it.
    static func cue(forTagStartingAt tagStart: String.Index, in replyText: String) -> String? {
        let wordsBefore = spokenSentences(in: String(replyText[..<tagStart]))
        if let sentenceBefore = wordsBefore.last {
            return lastWords(of: sentenceBefore)
        }
        // Nothing said yet: the first sentence after the tag.
        guard let tagEnd = replyText[tagStart...].firstIndex(of: "]") else { return nil }
        let textAfterTag = String(replyText[replyText.index(after: tagEnd)...])
        guard let sentenceAfter = spokenSentences(in: textAfterTag).first else { return nil }
        let firstWords = normalizedWords(sentenceAfter)
            .split(separator: " ")
            .prefix(maximumCueWordCount)
            .joined(separator: " ")
        return firstWords.isEmpty ? nil : firstWords
    }

    /// The annotate tool's `with_words`: the words the mark goes with.
    static func cue(fromQuotedWords quotedWords: String?) -> String? {
        guard let quotedWords else { return nil }
        return lastWords(of: quotedWords)
    }

    private static func lastWords(of text: String) -> String? {
        let cue = normalizedWords(text)
            .split(separator: " ")
            .suffix(maximumCueWordCount)
            .joined(separator: " ")
        return cue.isEmpty ? nil : cue
    }

    /// The text as it's said (tags and markdown removed), split into
    /// sentences the way speech splits them: at . ! or ? before a space, and
    /// at a line break. Empty pieces are dropped.
    private static func spokenSentences(in text: String) -> [String] {
        let speakableText = SpeakableMarkdownFilter.captionText(
            fromMarkdown: SpokenSentenceSegmenter.speakableText(fromPartialResponse: text)
        )
        var sentences: [String] = []
        var currentSentence = ""
        let characters = Array(speakableText)
        for (characterIndex, character) in characters.enumerated() {
            currentSentence.append(character)
            let nextCharacter: Character? = characterIndex + 1 < characters.count ? characters[characterIndex + 1] : nil
            let endsSentence = character == "\n"
                || ((character == "." || character == "!" || character == "?") && (nextCharacter == nil || nextCharacter?.isWhitespace == true))
            if endsSentence {
                sentences.append(currentSentence)
                currentSentence = ""
            }
        }
        sentences.append(currentSentence)
        return sentences.filter { !normalizedWords($0).isEmpty }
    }
}

// MARK: - Timeline

/// When each mark of a spoken reply is drawn, and how far.
struct ScreenMarkTimeline: Equatable {

    private struct TimedMark: Equatable {
        let cue: String
        /// The spoken sentence it was found in; nil while it waits.
        var sentenceIndex: Int?
        /// Its turn among the marks of that sentence, and how many there are.
        var slotIndex = 0
        var slotCount = 1
        /// 0 (not drawn yet) … 1 (whole). Never goes back.
        var drawProgress: Double = 0
    }

    /// True from a spoken reply's start until its speech ends.
    private(set) var isReplySpeechOpen = false
    /// The user interrupted: the pen stays where it is.
    private(set) var isPaused = false
    /// This reply's sentences as they started being said, normalized.
    private var spokenSentences: [String] = []
    private var currentSentenceSpokenFraction: Double = 0
    /// Marks still being timed, by name, in the order they were placed.
    private var timedMarks: [String: TimedMark] = [:]
    private var timedMarkOrder: [String] = []

    /// 1 for a mark the timeline isn't holding back (drawn whole).
    func drawProgress(ofMarkIdentifier markIdentifier: String) -> Double {
        timedMarks[markIdentifier]?.drawProgress ?? 1
    }

    /// A spoken reply starts. Marks of an earlier reply are finished.
    mutating func replySpeechOpened() {
        finishEveryMark()
        isPaused = false
        isReplySpeechOpen = true
        spokenSentences = []
        currentSentenceSpokenFraction = 0
    }

    /// A reply's marks were placed, in reply order. Without speech, or
    /// without a cue, a mark is whole at once.
    mutating func marksPlaced(_ placedMarks: [(markIdentifier: String, spokenCue: String?)], reduceMotion: Bool) {
        for placedMark in placedMarks {
            forget(markIdentifier: placedMark.markIdentifier)
        }
        guard isReplySpeechOpen, !isPaused else { return }
        // Marks come in reply order, so each is looked for from the sentence
        // the one before it was found in.
        var earliestSentenceIndex = 0
        for placedMark in placedMarks {
            guard let spokenCue = placedMark.spokenCue, !spokenCue.isEmpty else { continue }
            var timedMark = TimedMark(cue: spokenCue)
            if let sentenceIndex = spokenSentences.indices.dropFirst(earliestSentenceIndex).first(where: { sentenceIndex in
                ScreenMarkSpokenCue.sentence(spokenSentences[sentenceIndex], contains: spokenCue)
            }) {
                earliestSentenceIndex = sentenceIndex
                if sentenceIndex < spokenSentences.count - 1 {
                    // Its sentence was already said.
                    continue
                }
                timedMark.sentenceIndex = sentenceIndex
            }
            timedMarks[placedMark.markIdentifier] = timedMark
            timedMarkOrder.append(placedMark.markIdentifier)
        }
        assignSlotsInCurrentSentence()
        advanceDrawing(reduceMotion: reduceMotion)
    }

    /// The voice is saying `sentence`, `spokenFraction` of the way through.
    /// Live speech reports each sentence many times as it plays, so the same
    /// words again are the same sentence; a lesson's replay knows where each
    /// sentence starts and says so (`startsNewSentence`), so a sentence said
    /// twice in a row is two sentences there.
    mutating func sentenceSpoken(_ sentence: String, spokenFraction: Double, reduceMotion: Bool, startsNewSentence: Bool = false) {
        guard isReplySpeechOpen, !isPaused else { return }
        let normalizedSentence = ScreenMarkSpokenCue.normalizedWords(sentence)
        if startsNewSentence || spokenSentences.last != normalizedSentence {
            // A new sentence: the previous one's marks are finished, and
            // waiting marks whose words it holds start now, in order.
            for markIdentifier in timedMarkOrder where timedMarks[markIdentifier]?.sentenceIndex != nil {
                timedMarks[markIdentifier]?.drawProgress = 1
            }
            spokenSentences.append(normalizedSentence)
            let newSentenceIndex = spokenSentences.count - 1
            for markIdentifier in timedMarkOrder {
                guard let timedMark = timedMarks[markIdentifier], timedMark.sentenceIndex == nil else { continue }
                // A mark whose words never come (misquoted) doesn't hold the
                // others back: it is finished when the speech ends.
                guard ScreenMarkSpokenCue.sentence(normalizedSentence, contains: timedMark.cue) else { continue }
                timedMarks[markIdentifier]?.sentenceIndex = newSentenceIndex
            }
            assignSlotsInCurrentSentence()
            removeFinishedMarks()
        }
        currentSentenceSpokenFraction = max(0, min(1, spokenFraction))
        advanceDrawing(reduceMotion: reduceMotion)
    }

    /// The reply's speech ended on its own: every mark is whole.
    mutating func replySpeechEnded() {
        finishEveryMark()
        isReplySpeechOpen = false
        isPaused = false
    }

    /// The user cut the voice off: the pen stops where it is.
    mutating func replySpeechInterrupted() {
        guard isReplySpeechOpen else { return }
        isPaused = true
        isReplySpeechOpen = false
    }

    /// The Elf answers again (or that turn ended): paused marks are finished.
    mutating func finishPausedMarks() {
        guard isPaused else { return }
        finishEveryMark()
        isPaused = false
    }

    mutating func forget(markIdentifier: String) {
        timedMarks[markIdentifier] = nil
        timedMarkOrder.removeAll { $0 == markIdentifier }
    }

    mutating func forgetEveryMark() {
        timedMarks = [:]
        timedMarkOrder = []
    }

    // MARK: Drawing

    private mutating func finishEveryMark() {
        forgetEveryMark()
    }

    /// Marks found in the sentence being said share it in placing order.
    private mutating func assignSlotsInCurrentSentence() {
        guard !spokenSentences.isEmpty else { return }
        let currentSentenceIndex = spokenSentences.count - 1
        let marksInCurrentSentence = timedMarkOrder.filter { timedMarks[$0]?.sentenceIndex == currentSentenceIndex }
        for (slotIndex, markIdentifier) in marksInCurrentSentence.enumerated() {
            timedMarks[markIdentifier]?.slotIndex = slotIndex
            timedMarks[markIdentifier]?.slotCount = marksInCurrentSentence.count
        }
    }

    private mutating func advanceDrawing(reduceMotion: Bool) {
        guard !spokenSentences.isEmpty else { return }
        let currentSentenceIndex = spokenSentences.count - 1
        for markIdentifier in timedMarkOrder {
            guard var timedMark = timedMarks[markIdentifier], timedMark.sentenceIndex == currentSentenceIndex else { continue }
            let slotStart = Double(timedMark.slotIndex) / Double(timedMark.slotCount)
            let slotProgress = (currentSentenceSpokenFraction - slotStart) * Double(timedMark.slotCount)
            // Reduce Motion: no pen movement; the mark is whole once its sentence starts.
            let newDrawProgress = reduceMotion ? 1 : max(0, min(1, slotProgress))
            timedMark.drawProgress = max(timedMark.drawProgress, newDrawProgress)
            timedMarks[markIdentifier] = timedMark
        }
    }

    /// Marks drawn whole need no more timing.
    private mutating func removeFinishedMarks() {
        let finishedMarkIdentifiers = timedMarkOrder.filter { timedMarks[$0]?.drawProgress ?? 1 >= 1 }
        for finishedMarkIdentifier in finishedMarkIdentifiers {
            forget(markIdentifier: finishedMarkIdentifier)
        }
    }
}
