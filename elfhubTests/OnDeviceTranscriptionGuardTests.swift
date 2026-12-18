//
//  OnDeviceTranscriptionGuardTests.swift
//  elfhubTests
//
//  Speech models on this Mac: a silent take never reaches the model,
//  "[BLANK_AUDIO]" is no words, an empty answer to speech is tried once
//  more, and takes over 15 s are cut at pauses, not mid-word.
//

import AVFoundation
import Foundation
import Testing
@testable import elfhub

struct OnDeviceTranscriptionGuardTests {

    private static let sampleRate = 16_000

    /// A 220 Hz tone, with silence over the given stretches (in seconds).
    private func samples(seconds: Double, silentStretches: [ClosedRange<Double>] = []) -> [Float] {
        let sampleCount = Int(seconds * Double(Self.sampleRate))
        return (0..<sampleCount).map { sampleIndex in
            let time = Double(sampleIndex) / Double(Self.sampleRate)
            if silentStretches.contains(where: { $0.contains(time) }) { return 0 }
            return Float(0.3 * sin(time * 2 * .pi * 220))
        }
    }

    // MARK: Blank audio

    @Test func blankAudioMarkersAreNoWords() {
        #expect(OnDeviceTranscriptGuards.cleanedTranscript("[BLANK_AUDIO]") == "")
        #expect(OnDeviceTranscriptGuards.cleanedTranscript(" [BLANK_AUDIO] Hello there. [blank_audio]") == "Hello there.")
        #expect(OnDeviceTranscriptGuards.cleanedTranscript("Hello") == "Hello")
    }

    // MARK: Cutting long takes

    @Test func aTakeUnderTheLimitIsOnePiece() {
        let takeSamples = samples(seconds: 15.4)
        let segmentRanges = PauseAwareAudioSplitter.segmentRanges(of: takeSamples, sampleRate: Self.sampleRate)
        #expect(segmentRanges == [0..<takeSamples.count], "up to half a second over stays whole")
    }

    @Test func longTakesAreCutInsideThePauses() {
        let takeSamples = samples(seconds: 40, silentStretches: [12.0...12.6, 26.0...26.6])
        let segmentRanges = PauseAwareAudioSplitter.segmentRanges(of: takeSamples, sampleRate: Self.sampleRate)
        #expect(segmentRanges.count == 3)
        let cutSeconds = segmentRanges.dropFirst().map { Double($0.lowerBound) / Double(Self.sampleRate) }
        #expect(cutSeconds.count == 2)
        #expect((12.0...12.6).contains(cutSeconds[0]))
        #expect((26.0...26.6).contains(cutSeconds[1]))
        #expect(segmentRanges.first?.lowerBound == 0)
        #expect(segmentRanges.last?.upperBound == takeSamples.count)
        for (earlierRange, laterRange) in zip(segmentRanges, segmentRanges.dropFirst()) {
            #expect(earlierRange.upperBound == laterRange.lowerBound, "the pieces cover the take in order")
        }
        #expect(segmentRanges.allSatisfy { $0.count <= 15 * Self.sampleRate + Self.sampleRate / 2 })
    }

    @Test func withoutAPauseTheCutStaysAtTheLimit() {
        let takeSamples = samples(seconds: 31)
        let segmentRanges = PauseAwareAudioSplitter.segmentRanges(of: takeSamples, sampleRate: Self.sampleRate)
        #expect(segmentRanges.map(\.lowerBound) == [0, 15 * Self.sampleRate, 30 * Self.sampleRate])
        #expect(segmentRanges.last?.upperBound == takeSamples.count)
    }

    // MARK: The session

    @Test func aSilentTakeNeverReachesTheModel() async {
        let harness = OnDeviceSessionHarness(answers: ["made up words"])
        harness.feed(samples(seconds: 2, silentStretches: [0...2]))
        #expect(await harness.finish() == "")
        #expect(harness.decodeCount == 0)
    }

    @Test func anEmptyAnswerToSpeechIsTriedOnceMore() async {
        let harness = OnDeviceSessionHarness(answers: ["[BLANK_AUDIO]", "hello there"])
        harness.feed(samples(seconds: 2))
        #expect(await harness.finish() == "hello there")
        #expect(harness.decodeCount == 2)
    }

    @Test func aSecondEmptyAnswerIsBelieved() async {
        let harness = OnDeviceSessionHarness(answers: ["", "", "never asked"])
        harness.feed(samples(seconds: 2))
        #expect(await harness.finish() == "")
        #expect(harness.decodeCount == 2)
    }
}

private final class OnDeviceSessionHarness: @unchecked Sendable {
    private let lock = NSLock()
    private var remainingAnswers: [String]
    private var decodes = 0
    private var finalTranscript: String?
    private var session: OnDeviceModelTranscriptionSession!

    init(answers: [String]) {
        remainingAnswers = answers
        session = OnDeviceModelTranscriptionSession(
            transcribe: { [self] _, _ in
                lock.withLock {
                    decodes += 1
                    return remainingAnswers.isEmpty ? "" : remainingAnswers.removeFirst()
                }
            },
            onTranscriptUpdate: { _ in },
            onFinalTranscriptReady: { [self] transcriptText in lock.withLock { finalTranscript = transcriptText } },
            onError: { _ in }
        )
    }

    var decodeCount: Int { lock.withLock { decodes } }

    func feed(_ floatSamples: [Float]) {
        let audioFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let audioBuffer = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: AVAudioFrameCount(floatSamples.count))!
        audioBuffer.frameLength = AVAudioFrameCount(floatSamples.count)
        for (sampleIndex, sampleValue) in floatSamples.enumerated() {
            audioBuffer.floatChannelData![0][sampleIndex] = sampleValue
        }
        session.appendAudioBuffer(audioBuffer)
    }

    func finish() async -> String? {
        session.requestFinalTranscript()
        // Up to two minutes: the full suite runs every test at once and keeps the main actor busy for about one.
        for _ in 0..<12_000 {
            if let finalTranscript = lock.withLock({ finalTranscript }) { return finalTranscript }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }
}
