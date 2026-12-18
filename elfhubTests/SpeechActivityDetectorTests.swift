//
//  SpeechActivityDetectorTests.swift
//  elfhubTests
//
//  Hands-free decides on this Mac when the user starts and stops talking.
//  These feed the detector synthetic sample buffers (never the microphone):
//  silence and a quiet room start nothing, a cough or a click starts
//  nothing, a voice-like sound starts an utterance, a pause after it ends
//  the sentence, and speech over a playing reply needs to be clearer.
//

import AVFoundation
import Foundation
import Testing
@testable import elfhub

/// Synthetic sounds at 16 kHz, in 20 ms chunks like the microphone's.
enum SyntheticSound {
    static let sampleRate: Double = 16_000
    static let chunkSeconds: Double = 0.02

    /// Very quiet hiss, like a room.
    static func roomTone(seconds: Double, amplitude: Float = 0.0005) -> [Float] {
        var randomNumberGenerator = SeededRandomNumberGenerator(seed: 7)
        return (0..<sampleCount(seconds)).map { _ in Float.random(in: -amplitude...amplitude, using: &randomNumberGenerator) }
    }

    /// A voice-like sound: a 180 Hz tone with harmonics, rising and falling
    /// in syllables four times a second (never quite to nothing).
    static func voiceLikeSpeech(seconds: Double, amplitude: Float = 0.2) -> [Float] {
        (0..<sampleCount(seconds)).map { sampleIndex in
            let time = Double(sampleIndex) / sampleRate
            let syllableEnvelope = 0.55 + 0.45 * sin(2 * Double.pi * 4 * time)
            let fundamental = sin(2 * Double.pi * 180 * time)
            let secondHarmonic = 0.5 * sin(2 * Double.pi * 360 * time)
            let thirdHarmonic = 0.25 * sin(2 * Double.pi * 540 * time)
            return Float(syllableEnvelope * (fundamental + secondHarmonic + thirdHarmonic) / 1.75) * amplitude
        }
    }

    /// A cough: a loud burst of broadband noise, a fifth of a second.
    static func cough(seconds: Double = 0.2, amplitude: Float = 0.5) -> [Float] {
        var randomNumberGenerator = SeededRandomNumberGenerator(seed: 11)
        return (0..<sampleCount(seconds)).map { _ in Float.random(in: -amplitude...amplitude, using: &randomNumberGenerator) }
    }

    static func sampleCount(_ seconds: Double) -> Int { Int((seconds * sampleRate).rounded()) }

    /// The samples cut into 20 ms chunks.
    static func chunks(_ samples: [Float]) -> [[Float]] {
        let chunkLength = sampleCount(chunkSeconds)
        return stride(from: 0, to: samples.count, by: chunkLength).map { chunkStart in
            Array(samples[chunkStart..<min(chunkStart + chunkLength, samples.count)])
        }
    }

    /// A mono float buffer, as the hands-free microphone hands out.
    static func pcmBuffer(_ samples: [Float]) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(samples.count, 1)))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for sampleIndex in 0..<samples.count {
            buffer.floatChannelData![0][sampleIndex] = samples[sampleIndex]
        }
        return buffer
    }
}

/// The same "random" noise every run, so the tests never flake.
struct SeededRandomNumberGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58476D1CE4E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D049BB133111EB
        return mixed ^ (mixed >> 31)
    }
}

struct SpeechActivityDetectorTests {

    /// Every change the detector reports for the samples, with the time (in
    /// seconds from the first sample) of the chunk that reported it.
    private func changes(
        for samples: [Float],
        detector: inout SpeechActivityDetector,
        isReplySpeechPlaying: Bool = false
    ) -> [(change: SpeechActivityChange, atSeconds: Double)] {
        var reportedChanges: [(SpeechActivityChange, Double)] = []
        var elapsedSeconds = 0.0
        for chunk in SyntheticSound.chunks(samples) {
            elapsedSeconds += Double(chunk.count) / SyntheticSound.sampleRate
            for change in detector.process(samples: chunk, sampleRate: SyntheticSound.sampleRate, isReplySpeechPlaying: isReplySpeechPlaying) {
                reportedChanges.append((change, elapsedSeconds))
            }
        }
        return reportedChanges
    }

    @Test func silenceStartsNothing() {
        var detector = SpeechActivityDetector()
        let reported = changes(for: [Float](repeating: 0, count: SyntheticSound.sampleCount(10)), detector: &detector)
        #expect(reported.isEmpty)
        #expect(!detector.isHearingSpeech)
    }

    @Test func aQuietRoomStartsNothing() {
        var detector = SpeechActivityDetector()
        let reported = changes(for: SyntheticSound.roomTone(seconds: 10), detector: &detector)
        #expect(reported.isEmpty)
    }

    @Test func aVoiceStartsAnUtteranceAfterAShortStretch() {
        var detector = SpeechActivityDetector()
        let samples = SyntheticSound.roomTone(seconds: 2) + SyntheticSound.voiceLikeSpeech(seconds: 1.5)
        let reported = changes(for: samples, detector: &detector)
        #expect(reported.count == 1)
        #expect(reported.first?.change == .speechStarted)
        // Started within half a second of the voice, never before it.
        let startSeconds = reported.first?.atSeconds ?? 0
        #expect(startSeconds > 2.0)
        #expect(startSeconds < 2.5)
        #expect(detector.isHearingSpeech)
    }

    @Test func aCoughStartsNothing() {
        var detector = SpeechActivityDetector()
        let samples = SyntheticSound.roomTone(seconds: 1) + SyntheticSound.cough() + SyntheticSound.roomTone(seconds: 2)
            + SyntheticSound.cough(seconds: 0.4) + SyntheticSound.roomTone(seconds: 2)
        let reported = changes(for: samples, detector: &detector)
        #expect(reported.isEmpty)
    }

    @Test func aShortVoicedSoundStartsNothing() {
        // "Mm" for a tenth of a second isn't a sentence.
        var detector = SpeechActivityDetector()
        let samples = SyntheticSound.roomTone(seconds: 1) + SyntheticSound.voiceLikeSpeech(seconds: 0.12) + SyntheticSound.roomTone(seconds: 2)
        #expect(changes(for: samples, detector: &detector).isEmpty)
    }

    @Test func aPauseAfterTheSentenceEndsIt() {
        var detector = SpeechActivityDetector()
        let samples = SyntheticSound.roomTone(seconds: 1) + SyntheticSound.voiceLikeSpeech(seconds: 2) + SyntheticSound.roomTone(seconds: 2)
        let reported = changes(for: samples, detector: &detector)
        #expect(reported.map(\.change) == [.speechStarted, .speechEnded])
        // Ended by the pause: after the voice stopped (3 s), within about a second.
        let endSeconds = reported.last?.atSeconds ?? 0
        let endOfSentencePause = SpeechActivityDetector.Configuration.standard.endOfSentenceSilenceSeconds
        #expect(endSeconds >= 3 + endOfSentencePause - 0.05)
        #expect(endSeconds <= 3 + endOfSentencePause + 0.1)
        #expect(!detector.isHearingSpeech)
    }

    @Test func aBreathBetweenWordsDoesNotEndTheSentence() {
        var detector = SpeechActivityDetector()
        let samples = SyntheticSound.roomTone(seconds: 1) + SyntheticSound.voiceLikeSpeech(seconds: 1)
            + SyntheticSound.roomTone(seconds: 0.3) + SyntheticSound.voiceLikeSpeech(seconds: 1) + SyntheticSound.roomTone(seconds: 2)
        let reported = changes(for: samples, detector: &detector)
        #expect(reported.map(\.change) == [.speechStarted, .speechEnded])
    }

    @Test func aVeryLongUtteranceIsEndedAtTheCap() {
        var detector = SpeechActivityDetector()
        let maximumSeconds = SpeechActivityDetector.Configuration.standard.maximumUtteranceSeconds
        let reported = changes(for: SyntheticSound.voiceLikeSpeech(seconds: maximumSeconds + 5), detector: &detector)
        #expect(reported.first?.change == .speechStarted)
        #expect(reported.contains { $0.change == .speechEnded })
    }

    @Test func speechOverAPlayingReplyMustBeClearerToCount() {
        // A faint voice (the reply's own echo, say) doesn't interrupt a reply…
        var detectorDuringReply = SpeechActivityDetector()
        let faintVoice = SyntheticSound.roomTone(seconds: 1) + SyntheticSound.voiceLikeSpeech(seconds: 1.5, amplitude: 0.01)
        #expect(changes(for: faintVoice, detector: &detectorDuringReply, isReplySpeechPlaying: true).isEmpty)
        // …though the same voice counts when nothing is playing.
        var detectorInQuiet = SpeechActivityDetector()
        #expect(changes(for: faintVoice, detector: &detectorInQuiet).first?.change == .speechStarted)
        // A clear voice still interrupts.
        var detectorForClearVoice = SpeechActivityDetector()
        let clearVoice = SyntheticSound.roomTone(seconds: 1) + SyntheticSound.voiceLikeSpeech(seconds: 1.5, amplitude: 0.3)
        #expect(changes(for: clearVoice, detector: &detectorForClearVoice, isReplySpeechPlaying: true).first?.change == .speechStarted)
    }

    @Test func resetForgetsAnUtteranceUnderWay() {
        var detector = SpeechActivityDetector()
        _ = changes(for: SyntheticSound.voiceLikeSpeech(seconds: 1), detector: &detector)
        #expect(detector.isHearingSpeech)
        detector.reset()
        #expect(!detector.isHearingSpeech)
        #expect(changes(for: SyntheticSound.roomTone(seconds: 2), detector: &detector).isEmpty)
    }

    @Test func thePreRollKeepsOnlyTheNewestAudio() {
        var preRoll = AudioPreRollBuffer(maximumSeconds: 0.5)
        for _ in 0..<50 {
            preRoll.append(SyntheticSound.pcmBuffer([Float](repeating: 0.1, count: SyntheticSound.sampleCount(0.02))))
        }
        // 50 chunks of 20 ms (1 s) were heard; only the last half second is kept.
        #expect(abs(preRoll.bufferedSeconds - 0.5) < 0.021)
        let takenBuffers = preRoll.takeAll()
        #expect(takenBuffers.count == 25)
        #expect(preRoll.bufferedSeconds == 0)
    }
}
