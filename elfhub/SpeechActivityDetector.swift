//
//  SpeechActivityDetector.swift
//  elfhub
//
//  Hands-free's ear on this Mac: decides from the microphone's samples alone
//  (no network, no model) when the user starts talking and when a sentence
//  has ended. Only between those two moments does any audio go to the
//  speech-to-text service (HandsFreeSession). Pure and value-typed, so it is
//  tested with synthetic buffers instead of a microphone.
//
//  How it decides, in 20 ms windows:
//  - A window is loud when its level is well above the room's noise floor
//    (tracked from the quiet windows: it falls at once, rises slowly) and
//    above an absolute minimum.
//  - A window is voiced when it is loud and its zero-crossing rate is low,
//    as a voice's is. A cough, a click, a fan or a key press is broadband
//    noise with a high crossing rate, so it never starts an utterance.
//  - Speech starts after 0.3 s of voiced windows with no gap over 0.15 s,
//    so a short "mm" or a single knock starts nothing.
//  - While speech goes on, any loud window (voiced or not: consonants like
//    "s" aren't) keeps it going; 0.9 s without one ends the sentence. An
//    utterance is also ended at 30 s, so a television can't hold it open.
//  - While a reply is playing, a window must be much louder to count, so
//    the Elf's own voice coming back through the speakers is less likely
//    to interrupt it (HandsFreeSession's echo handling is the main defence).
//

import AVFoundation
import Foundation

/// What changed in the window just heard.
enum SpeechActivityChange: Equatable {
    case speechStarted
    case speechEnded
}

struct SpeechActivityDetector {
    struct Configuration: Equatable {
        var analysisWindowSeconds: Double = 0.02
        /// How far above the noise floor a window must be to be loud.
        var speechMarginAboveNoiseFloorDecibels: Float = 12
        /// Nothing quieter than this is ever speech, however quiet the room.
        var minimumSpeechLevelDecibels: Float = -50
        /// While a reply plays: the margin and minimum that apply instead.
        var speechMarginAboveNoiseFloorWhileReplyPlaysDecibels: Float = 22
        var minimumSpeechLevelWhileReplyPlaysDecibels: Float = -35
        /// A voice crosses zero far less often than broadband noise does.
        var maximumVoicedZeroCrossingRate: Float = 0.25
        /// Voiced time needed before an utterance starts.
        var speechStartSeconds: Double = 0.3
        /// A gap longer than this before the start forgets the voiced time.
        var speechStartGapToleranceSeconds: Double = 0.15
        /// The pause that ends a sentence.
        var endOfSentenceSilenceSeconds: Double = 0.9
        /// An utterance is ended here even if the sound goes on.
        var maximumUtteranceSeconds: Double = 30
        /// How fast the noise floor may rise, per second (it falls at once).
        var noiseFloorRiseDecibelsPerSecond: Float = 5
        var initialNoiseFloorDecibels: Float = -60

        static let standard = Configuration()
    }

    let configuration: Configuration

    private(set) var isHearingSpeech = false
    private(set) var noiseFloorDecibels: Float
    private var voicedWindowsTowardStart = 0
    private var gapWindowsBeforeStart = 0
    private var silentWindowsInSpeech = 0
    private var windowsInUtterance = 0
    /// Samples left over from the last chunk, short of a whole window.
    private var leftoverSamples: [Float] = []
    private var leftoverSampleRate: Double = 0

    init(configuration: Configuration = .standard) {
        self.configuration = configuration
        self.noiseFloorDecibels = configuration.initialNoiseFloorDecibels
    }

    /// Forgets any utterance under way (the noise floor is kept).
    mutating func reset() {
        isHearingSpeech = false
        voicedWindowsTowardStart = 0
        gapWindowsBeforeStart = 0
        silentWindowsInSpeech = 0
        windowsInUtterance = 0
        leftoverSamples = []
    }

    /// Hears the next samples (mono) and says what changed, in order.
    mutating func process(samples: [Float], sampleRate: Double, isReplySpeechPlaying: Bool) -> [SpeechActivityChange] {
        guard sampleRate > 0 else { return [] }
        if sampleRate != leftoverSampleRate {
            leftoverSamples = []
            leftoverSampleRate = sampleRate
        }
        let windowLength = max(Int((configuration.analysisWindowSeconds * sampleRate).rounded()), 1)
        var pendingSamples = leftoverSamples + samples
        var changes: [SpeechActivityChange] = []
        var windowStart = 0
        while pendingSamples.count - windowStart >= windowLength {
            let window = pendingSamples[windowStart..<(windowStart + windowLength)]
            if let change = processWindow(window, isReplySpeechPlaying: isReplySpeechPlaying) {
                changes.append(change)
            }
            windowStart += windowLength
        }
        pendingSamples.removeFirst(windowStart)
        leftoverSamples = pendingSamples
        return changes
    }

    // MARK: Windows

    private func windowCount(forSeconds seconds: Double) -> Int {
        max(Int((seconds / configuration.analysisWindowSeconds).rounded()), 1)
    }

    private mutating func processWindow(_ window: ArraySlice<Float>, isReplySpeechPlaying: Bool) -> SpeechActivityChange? {
        let levelDecibels = Self.levelDecibels(of: window)
        let margin = isReplySpeechPlaying
            ? configuration.speechMarginAboveNoiseFloorWhileReplyPlaysDecibels
            : configuration.speechMarginAboveNoiseFloorDecibels
        let minimumLevel = isReplySpeechPlaying
            ? configuration.minimumSpeechLevelWhileReplyPlaysDecibels
            : configuration.minimumSpeechLevelDecibels
        let isLoud = levelDecibels > max(noiseFloorDecibels + margin, minimumLevel)
        let isVoiced = isLoud && Self.zeroCrossingRate(of: window) <= configuration.maximumVoicedZeroCrossingRate

        if isHearingSpeech {
            windowsInUtterance += 1
            silentWindowsInSpeech = isLoud ? 0 : silentWindowsInSpeech + 1
            let sentenceEnded = silentWindowsInSpeech >= windowCount(forSeconds: configuration.endOfSentenceSilenceSeconds)
            let utteranceTooLong = windowsInUtterance >= windowCount(forSeconds: configuration.maximumUtteranceSeconds)
            guard sentenceEnded || utteranceTooLong else { return nil }
            reset()
            return .speechEnded
        }

        if isVoiced {
            voicedWindowsTowardStart += 1
            gapWindowsBeforeStart = 0
        } else {
            gapWindowsBeforeStart += 1
            if gapWindowsBeforeStart > windowCount(forSeconds: configuration.speechStartGapToleranceSeconds) {
                voicedWindowsTowardStart = 0
            }
            // The room is heard between sounds, never during them.
            if !isLoud {
                updateNoiseFloor(withQuietLevel: levelDecibels)
            }
        }

        guard voicedWindowsTowardStart >= windowCount(forSeconds: configuration.speechStartSeconds) else { return nil }
        isHearingSpeech = true
        voicedWindowsTowardStart = 0
        gapWindowsBeforeStart = 0
        silentWindowsInSpeech = 0
        windowsInUtterance = 0
        return .speechStarted
    }

    private mutating func updateNoiseFloor(withQuietLevel levelDecibels: Float) {
        if levelDecibels < noiseFloorDecibels {
            // Quieter than thought: follow it down at once.
            noiseFloorDecibels = levelDecibels
        } else {
            let largestRise = configuration.noiseFloorRiseDecibelsPerSecond * Float(configuration.analysisWindowSeconds)
            noiseFloorDecibels = min(levelDecibels, noiseFloorDecibels + largestRise)
        }
        noiseFloorDecibels = max(noiseFloorDecibels, -100)
    }

    // MARK: Measures (pure)

    /// Root-mean-square level in dB below full scale; -100 for silence.
    static func levelDecibels(of window: ArraySlice<Float>) -> Float {
        guard !window.isEmpty else { return -100 }
        var summedSquares: Float = 0
        for sample in window {
            summedSquares += sample * sample
        }
        let rootMeanSquare = (summedSquares / Float(window.count)).squareRoot()
        guard rootMeanSquare > 0.000_01 else { return -100 }
        return 20 * log10(rootMeanSquare)
    }

    /// The share of neighbouring samples whose sign differs.
    static func zeroCrossingRate(of window: ArraySlice<Float>) -> Float {
        guard window.count > 1 else { return 0 }
        var crossingCount = 0
        var previousSample = window[window.startIndex]
        for sample in window.dropFirst() {
            if (sample >= 0) != (previousSample >= 0) {
                crossingCount += 1
            }
            previousSample = sample
        }
        return Float(crossingCount) / Float(window.count - 1)
    }
}

/// The last moments of audio heard before speech was detected, kept in
/// memory only, so the utterance's first syllable (heard while the detector
/// was still making up its mind) reaches the speech service too. Nothing in
/// it is sent unless speech starts; it is replaced continuously.
struct AudioPreRollBuffer {
    let maximumSeconds: Double
    private var buffers: [AVAudioPCMBuffer] = []

    init(maximumSeconds: Double) {
        self.maximumSeconds = maximumSeconds
    }

    var bufferedSeconds: Double {
        buffers.reduce(0) { total, buffer in
            total + Double(buffer.frameLength) / buffer.format.sampleRate
        }
    }

    mutating func append(_ buffer: AVAudioPCMBuffer) {
        buffers.append(buffer)
        while buffers.count > 1, bufferedSeconds > maximumSeconds + 0.000_001 {
            buffers.removeFirst()
        }
    }

    /// Everything kept, oldest first; the buffer is empty afterwards.
    mutating func takeAll() -> [AVAudioPCMBuffer] {
        let takenBuffers = buffers
        buffers = []
        return takenBuffers
    }

    mutating func removeAll() {
        buffers = []
    }
}
