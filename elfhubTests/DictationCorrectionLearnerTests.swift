//
//  DictationCorrectionLearnerTests.swift
//  elfhubTests
//
//  Learn from my corrections: which fixed words go into Words to recognize,
//  when the watched field counts as edited, and how learned words are kept.
//  The learner's cases follow OpenWhispr's correctionLearner tests (MIT).
//

import Foundation
import Testing
@testable import elfhub

struct DictationCorrectionLearnerTests {

    private func learned(_ originalText: String, _ fieldText: String, knownWords: [String] = []) -> [String] {
        DictationCorrectionLearner.learnedWords(originalText: originalText, fieldText: fieldText, knownWords: knownWords)
    }

    @Test func emptyOrUntouchedTakesTeachNothing() {
        #expect(learned("", "hello").isEmpty)
        #expect(learned("hello", "").isEmpty)
        #expect(learned("hello world", "hello world").isEmpty)
    }

    @Test func aMisheardNameTheUserFixedIsLearned() {
        #expect(learned("Hey Shunade how are you", "Hey Sinead how are you") == ["Sinead"])
    }

    @Test func punctuationAroundAWordIsLeftOff() {
        #expect(learned("Thanks, Shunade.", "Thanks, Sinead.") == ["Sinead"])
    }

    @Test func wordsAlreadyKnownAreNotLearnedAgain() {
        #expect(learned("Hey Shunade how are you", "Hey Sinead how are you", knownWords: ["sinead"]).isEmpty)
    }

    @Test func aRewriteIsNotACorrection() {
        #expect(learned("the cat sat on the mat", "a dog stood under a rug").isEmpty)
    }

    @Test func shortWordsUnrelatedSwapsAndEverydayWordsAreLeftOut() {
        #expect(learned("I went to see XX today", "I went to see Al today").isEmpty)
        #expect(learned("I saw a cat yesterday", "I saw a elephant yesterday").isEmpty)
        #expect(learned("This is why I'm speaking", "This is what I'm speaking").isEmpty)
        #expect(learned("This is why I'm speaking", "This is where I'm speaking").isEmpty)
    }

    @Test func theSameFixTwiceIsLearnedOnce() {
        #expect(learned("Shunade said hi to Shunade", "Sinead said hi to Sinead") == ["Sinead"])
    }

    @Test func theEditIsFoundInsideALongerField() {
        let fieldText = "Notes from Monday's call, kept for the record and the team. Hey Sinead how are you"
        #expect(learned("Hey Shunade how are you", fieldText) == ["Sinead"])
        let untouchedFieldText = "Notes from Monday's call, kept for the record and the team. Hey Shunade how are you"
        #expect(learned("Hey Shunade how are you", untouchedFieldText).isEmpty)
    }

    // MARK: Watching the field

    @Test func itLearnsOnceTheFieldHasSettled() {
        let startDate = Date(timeIntervalSinceReferenceDate: 0)
        var watch = DictationCorrectionWatch(startDate: startDate)
        #expect(watch.step(fieldText: "Hey Shunade", at: startDate.addingTimeInterval(0.5)) == .keepWatching)
        #expect(watch.step(fieldText: "Hey Sinead", at: startDate.addingTimeInterval(2)) == .keepWatching)
        #expect(watch.step(fieldText: "Hey Sinead", at: startDate.addingTimeInterval(3)) == .keepWatching, "still within 1.5 s of the edit")
        #expect(watch.step(fieldText: "Hey Sinead", at: startDate.addingTimeInterval(3.5)) == .learn(fieldText: "Hey Sinead"))
        #expect(watch.step(fieldText: "Hey Sinead", at: startDate.addingTimeInterval(4)) == .keepWatching, "the same text only once")
    }

    @Test func theWatchEndsAfterThirtySecondsWithAnyEditNotYetLearned() {
        let startDate = Date(timeIntervalSinceReferenceDate: 0)
        var watch = DictationCorrectionWatch(startDate: startDate)
        _ = watch.step(fieldText: "Hey Shunade", at: startDate.addingTimeInterval(0.5))
        #expect(watch.step(fieldText: "Hey Sinead", at: startDate.addingTimeInterval(29.5)) == .keepWatching)
        #expect(watch.step(fieldText: "Hey Sinead", at: startDate.addingTimeInterval(30)) == .learnThenStop(fieldText: "Hey Sinead"))

        var untouchedWatch = DictationCorrectionWatch(startDate: startDate)
        _ = untouchedWatch.step(fieldText: "Hey Shunade", at: startDate.addingTimeInterval(0.5))
        #expect(untouchedWatch.step(fieldText: "Hey Shunade", at: startDate.addingTimeInterval(30)) == .stop)
    }

    @Test func aFieldThatCantBeReadOrIsTooLongEndsTheWatch() {
        let startDate = Date(timeIntervalSinceReferenceDate: 0)
        var unreadableWatch = DictationCorrectionWatch(startDate: startDate)
        #expect(unreadableWatch.step(fieldText: nil, at: startDate.addingTimeInterval(0.5)) == .stop)

        var hugeWatch = DictationCorrectionWatch(startDate: startDate)
        let hugeFieldText = String(repeating: "a", count: DictationCorrectionWatch.maximumFieldCharacterCount + 1)
        #expect(hugeWatch.step(fieldText: hugeFieldText, at: startDate.addingTimeInterval(0.5)) == .stop)
    }

    // MARK: Keeping what was learned

    @MainActor
    @Test func learnedWordsJoinWordsToRecognizeOnThisMac() throws {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-learned-words-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: storageDirectoryURL) }
        let store = TranscriptionVocabularyStore(storageDirectoryURL: storageDirectoryURL)
        store.setUserWords(fromLines: "Juniper")

        let addedWords = store.addLearnedWords(["Sinead", "juniper"])
        #expect(addedWords == ["Sinead"])
        #expect(store.userWords == ["Juniper", "Sinead"])
        #expect(TranscriptionVocabularyStore(storageDirectoryURL: storageDirectoryURL).userWords == ["Juniper", "Sinead"])
    }

    @Test func learningIsOffUntilTheUserTurnsItOn() {
        #expect(DictationSettings.defaultLearnsFromCorrections == false)
    }
}
