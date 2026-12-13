//
//  CommittedTranscriptTests.swift
//  elfhubTests
//
//  Type as I speak needs words a speech service won't change any more,
//  handed over while the user is still talking: ElevenLabs commits at each
//  pause after speech (never on silence alone), and AssemblyAI's turns
//  count once their formatted copy is in, in order.
//

import Foundation
import Testing
@testable import elfhub

struct CommittedTranscriptTests {

    @Test func typingAsYouSpeakCommitsAtEachPauseAfterSpeech() {
        var commitScheduler = ScribeCommitScheduler(commitsAtEveryPause: true)
        // 1.5 s of speech, then a pause.
        for _ in 0..<15 {
            let commitsWhileSpeaking = commitScheduler.shouldCommit(afterChunkOfSeconds: 0.1, isQuiet: false)
            #expect(!commitsWhileSpeaking)
        }
        var commitCountDuringPause = 0
        for _ in 0..<7 {
            if commitScheduler.shouldCommit(afterChunkOfSeconds: 0.1, isQuiet: true) { commitCountDuringPause += 1 }
        }
        #expect(commitCountDuringPause == 0, "0.7 s isn't a pause yet")
        let commitsAtEightTenthsOfASecond = commitScheduler.shouldCommit(afterChunkOfSeconds: 0.1, isQuiet: true)
        #expect(commitsAtEightTenthsOfASecond, "0.8 s of quiet after speech commits")
        // More quiet: nothing new to commit.
        for _ in 0..<20 {
            let commitsDuringMoreQuiet = commitScheduler.shouldCommit(afterChunkOfSeconds: 0.1, isQuiet: true)
            #expect(!commitsDuringMoreQuiet)
        }
    }

    @Test func silenceAloneNeverCommits() {
        var commitScheduler = ScribeCommitScheduler(commitsAtEveryPause: true)
        for _ in 0..<50 {
            let commitsOnSilence = commitScheduler.shouldCommit(afterChunkOfSeconds: 0.1, isQuiet: true)
            #expect(!commitsOnSilence)
        }
    }

    @Test func aShortWordBeforeAPauseWaitsForMore() {
        var commitScheduler = ScribeCommitScheduler(commitsAtEveryPause: true)
        // 0.3 s of speech: under a second of audio since the last commit.
        for _ in 0..<3 { _ = commitScheduler.shouldCommit(afterChunkOfSeconds: 0.1, isQuiet: false) }
        var commitCount = 0
        for _ in 0..<8 {
            if commitScheduler.shouldCommit(afterChunkOfSeconds: 0.1, isQuiet: true) { commitCount += 1 }
        }
        #expect(commitCount == 1, "1.1 s in all, the last 0.8 s quiet")
    }

    @Test func withoutTypingAsYouSpeakPausesDontCommitEarly() {
        var commitScheduler = ScribeCommitScheduler()
        for _ in 0..<15 { _ = commitScheduler.shouldCommit(afterChunkOfSeconds: 0.1, isQuiet: false) }
        for _ in 0..<20 {
            let commitsAtAPause = commitScheduler.shouldCommit(afterChunkOfSeconds: 0.1, isQuiet: true)
            #expect(!commitsAtAPause)
        }
    }

    @Test func assemblyAITurnsCountOnceFormattedAndInOrder() {
        var turnTranscripts = AssemblyAITurnTranscripts()
        turnTranscripts.store("hello there", forTurnOrder: 0, isFormatted: false)
        #expect(turnTranscripts.committedTextForTyping == "", "the formatted copy is still coming")
        turnTranscripts.store("Hello there.", forTurnOrder: 0, isFormatted: true)
        #expect(turnTranscripts.committedTextForTyping == "Hello there.")

        turnTranscripts.store("See you.", forTurnOrder: 2, isFormatted: true)
        #expect(turnTranscripts.committedTextForTyping == "Hello there.", "turn 1 isn't in yet, so turn 2 waits")
        turnTranscripts.store("How are you?", forTurnOrder: 1, isFormatted: true)
        #expect(turnTranscripts.committedTextForTyping == "Hello there. How are you? See you.")

        turnTranscripts.store("how are you", forTurnOrder: 1, isFormatted: false)
        #expect(turnTranscripts.committedTextForTyping == "Hello there. How are you? See you.",
                "a late unformatted copy never replaces the formatted one")
        #expect(turnTranscripts.fullTranscript(activeTurnText: "and then") == "Hello there. How are you? See you. and then")
    }
}
