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

    // MARK: At the microphone's usual 48 kHz

    static let microphoneSampleRate: Double = 48_000

    static func sampleCount(_ seconds: Double, atSampleRate sampleRate: Double) -> Int { Int((seconds * sampleRate).rounded()) }

    /// Pink noise (a fan, air conditioning, rain): broadband, most of its
    /// energy low. Paul Kellet's filter over white noise, scaled so its RMS
    /// level is `levelDecibels`.
    static func pinkNoise(seconds: Double, levelDecibels: Float, sampleRate: Double = microphoneSampleRate, seed: UInt64 = 21) -> [Float] {
        var randomNumberGenerator = SeededRandomNumberGenerator(seed: seed)
        var filterStates = [Float](repeating: 0, count: 7)
        let rawSamples: [Float] = (0..<sampleCount(seconds, atSampleRate: sampleRate)).map { _ in
            let white = Float.random(in: -1...1, using: &randomNumberGenerator)
            filterStates[0] = 0.99886 * filterStates[0] + white * 0.0555179
            filterStates[1] = 0.99332 * filterStates[1] + white * 0.0750759
            filterStates[2] = 0.96900 * filterStates[2] + white * 0.1538520
            filterStates[3] = 0.86650 * filterStates[3] + white * 0.3104856
            filterStates[4] = 0.55000 * filterStates[4] + white * 0.5329522
            filterStates[5] = -0.7616 * filterStates[5] - white * 0.0168980
            let pink = filterStates[0] + filterStates[1] + filterStates[2] + filterStates[3] + filterStates[4] + filterStates[5]
                + filterStates[6] + white * 0.5362
            filterStates[6] = white * 0.115926
            return pink
        }
        return scaled(rawSamples, toLevelDecibels: levelDecibels)
    }

    /// A fan's rumble: brown noise (white noise through a leaky integrator),
    /// so low that it crosses zero about as rarely as a voice does.
    static func fanRumble(seconds: Double, levelDecibels: Float, sampleRate: Double = microphoneSampleRate, seed: UInt64 = 33) -> [Float] {
        var randomNumberGenerator = SeededRandomNumberGenerator(seed: seed)
        var integrated: Float = 0
        let rawSamples: [Float] = (0..<sampleCount(seconds, atSampleRate: sampleRate)).map { _ in
            integrated = 0.995 * integrated + Float.random(in: -1...1, using: &randomNumberGenerator)
            return integrated
        }
        return scaled(rawSamples, toLevelDecibels: levelDecibels)
    }

    /// Mains hum: 120 Hz and its harmonic, perfectly steady.
    static func hum(seconds: Double, levelDecibels: Float, sampleRate: Double = microphoneSampleRate) -> [Float] {
        let rawSamples: [Float] = (0..<sampleCount(seconds, atSampleRate: sampleRate)).map { sampleIndex in
            let time = Double(sampleIndex) / sampleRate
            return Float(sin(2 * Double.pi * 120 * time) + 0.4 * sin(2 * Double.pi * 240 * time))
        }
        return scaled(rawSamples, toLevelDecibels: levelDecibels)
    }

    /// The voice-like sound at another sample rate.
    static func voiceLikeSpeech(seconds: Double, amplitude: Float = 0.2, sampleRate: Double) -> [Float] {
        (0..<sampleCount(seconds, atSampleRate: sampleRate)).map { sampleIndex in
            let time = Double(sampleIndex) / sampleRate
            let syllableEnvelope = 0.55 + 0.45 * sin(2 * Double.pi * 4 * time)
            let fundamental = sin(2 * Double.pi * 180 * time)
            let secondHarmonic = 0.5 * sin(2 * Double.pi * 360 * time)
            let thirdHarmonic = 0.25 * sin(2 * Double.pi * 540 * time)
            return Float(syllableEnvelope * (fundamental + secondHarmonic + thirdHarmonic) / 1.75) * amplitude
        }
    }

    static func silence(seconds: Double, sampleRate: Double = microphoneSampleRate) -> [Float] {
        [Float](repeating: 0, count: sampleCount(seconds, atSampleRate: sampleRate))
    }

    /// Two sounds heard at once.
    static func mixed(_ firstSound: [Float], _ secondSound: [Float]) -> [Float] {
        (0..<max(firstSound.count, secondSound.count)).map { sampleIndex in
            (sampleIndex < firstSound.count ? firstSound[sampleIndex] : 0) + (sampleIndex < secondSound.count ? secondSound[sampleIndex] : 0)
        }
    }

    private static func scaled(_ rawSamples: [Float], toLevelDecibels levelDecibels: Float) -> [Float] {
        let rawRootMeanSquare = (rawSamples.reduce(0) { $0 + $1 * $1 } / Float(max(rawSamples.count, 1))).squareRoot()
        guard rawRootMeanSquare > 0 else { return rawSamples }
        let gain = pow(10, levelDecibels / 20) / rawRootMeanSquare
        return rawSamples.map { $0 * gain }
    }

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

    /// The same at any sample rate, in 20 ms chunks.
    private func changes(
        for samples: [Float],
        sampleRate: Double,
        detector: inout SpeechActivityDetector
    ) -> [(change: SpeechActivityChange, atSeconds: Double)] {
        var reportedChanges: [(SpeechActivityChange, Double)] = []
        let chunkLength = SyntheticSound.sampleCount(SyntheticSound.chunkSeconds, atSampleRate: sampleRate)
        var chunkStart = 0
        while chunkStart < samples.count {
            let chunk = Array(samples[chunkStart..<min(chunkStart + chunkLength, samples.count)])
            chunkStart += chunk.count
            for change in detector.process(samples: chunk, sampleRate: sampleRate, isReplySpeechPlaying: false) {
                reportedChanges.append((change, Double(chunkStart) / sampleRate))
            }
        }
        return reportedChanges
    }

    // MARK: Steady sound is the room, not speech

    @Test func steadyPinkNoiseAt48kHzStartsNothing() {
        // A fan or air conditioning, as loud as a quiet voice, from the start.
        var detector = SpeechActivityDetector()
        let fan = SyntheticSound.pinkNoise(seconds: 20, levelDecibels: -45)
        #expect(changes(for: fan, sampleRate: SyntheticSound.microphoneSampleRate, detector: &detector).isEmpty)
        #expect(!detector.isHearingSpeech)
    }

    @Test func aFansLowRumbleIsLearnedAsTheRoomWithinSeconds() {
        // Brown noise crosses zero about as often as a voice and its level
        // swings like syllables, so its very start can pass for speech; once
        // the floor has heard it (4 s) it is the room, never speech again.
        var detector = SpeechActivityDetector()
        let quietRoomThenFan = SyntheticSound.silence(seconds: 2) + SyntheticSound.fanRumble(seconds: 30, levelDecibels: -40)
        let reported = changes(for: quietRoomThenFan, sampleRate: SyntheticSound.microphoneSampleRate, detector: &detector)
        #expect(reported.count <= 2)
        let floorWindowSeconds = SpeechActivityDetector.Configuration.standard.noiseFloorWindowSeconds
        #expect(reported.allSatisfy { $0.atSeconds < 2 + floorWindowSeconds + 1.5 })
        #expect(!detector.isHearingSpeech)
    }

    @Test func aHumStartingMidSessionStartsNothing() {
        var detector = SpeechActivityDetector()
        let quietThenHum = SyntheticSound.silence(seconds: 3) + SyntheticSound.hum(seconds: 30, levelDecibels: -40)
        let reported = changes(for: quietThenHum, sampleRate: SyntheticSound.microphoneSampleRate, detector: &detector)
        #expect(reported.isEmpty)
        #expect(!detector.isHearingSpeech)
    }

    @Test func speechOverAFanIsStillHeardAndEnds() {
        let sampleRate = SyntheticSound.microphoneSampleRate
        var detector = SpeechActivityDetector()
        let fan = SyntheticSound.pinkNoise(seconds: 12, levelDecibels: -45)
        let voiceAfterFiveSeconds = SyntheticSound.silence(seconds: 5) + SyntheticSound.voiceLikeSpeech(seconds: 2, sampleRate: sampleRate)
        let reported = changes(for: SyntheticSound.mixed(fan, voiceAfterFiveSeconds), sampleRate: sampleRate, detector: &detector)
        #expect(reported.map(\.change) == [.speechStarted, .speechEnded])
        #expect((reported.first?.atSeconds ?? 0) > 5)
        #expect((reported.first?.atSeconds ?? 0) < 5.6)
        #expect((reported.last?.atSeconds ?? 0) < 8.2)
    }

    @Test func speechOverARumblingFanIsStillHeard() {
        let sampleRate = SyntheticSound.microphoneSampleRate
        var detector = SpeechActivityDetector()
        let fan = SyntheticSound.fanRumble(seconds: 14, levelDecibels: -40)
        let voiceAfterEightSeconds = SyntheticSound.silence(seconds: 8) + SyntheticSound.voiceLikeSpeech(seconds: 2, sampleRate: sampleRate)
        let reported = changes(for: SyntheticSound.mixed(fan, voiceAfterEightSeconds), sampleRate: sampleRate, detector: &detector)
        #expect(reported.map(\.change) == [.speechStarted, .speechEnded])
        #expect((reported.first?.atSeconds ?? 0) > 8)
    }

    @Test func afterTheCapANewUtteranceWaitsForAQuietGap() {
        var detector = SpeechActivityDetector()
        let maximumSeconds = SpeechActivityDetector.Configuration.standard.maximumUtteranceSeconds
        // A television talking on and on: one utterance, cut at the cap, then nothing more while it goes on.
        let endlessTalk = SyntheticSound.roomTone(seconds: 1) + SyntheticSound.voiceLikeSpeech(seconds: maximumSeconds * 2 + 5)
        let reported = changes(for: endlessTalk, detector: &detector)
        #expect(reported.map(\.change) == [.speechStarted, .speechEnded])
        // After a real pause, a new sentence is heard again.
        let pauseThenSentence = SyntheticSound.roomTone(seconds: 2) + SyntheticSound.voiceLikeSpeech(seconds: 1.5)
        #expect(changes(for: pauseThenSentence, detector: &detector).first?.change == .speechStarted)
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
