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
//    and above an absolute minimum. The floor is the quietest window of the
//    last 4 seconds, whatever was playing: a fan, an air conditioner or a
//    hum that goes on is the room within seconds, even one that starts
//    mid-session (speech never stays at one level that long).
//  - A window is voiced when it is loud and it crosses zero less often than
//    a voice's pitch does (counted per second, so 16 and 48 kHz are judged
//    alike). A cough, a click or hiss crosses far more often.
//  - Speech starts after 0.3 s of voiced windows with no gap over 0.15 s
//    that also rise and fall like syllables (a level that dips at least 6 dB
//    from a peak and rises 6 dB again): a steady hum or a fan's rumble, which
//    can be as low as a voice, never does.
//  - While speech goes on, any loud window (voiced or not: consonants like
//    "s" aren't) keeps it going; 0.9 s without one ends the sentence. An
//    utterance is also ended at 30 s, and the next one waits for 0.9 s of
//    quiet, so a television can't chain them.
//  - While a reply is playing, a window must be much louder to count, so
//    the Elf's own voice coming back through the speakers is less likely
//    to interrupt it (headphones are the main defence: HandsFreeSession).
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
        /// A voice's pitch crosses zero a few hundred times a second; hiss,
        /// a cough or a click thousands of times.
        var maximumVoicedZeroCrossingsPerSecond: Float = 2_500
        /// How far a voice's level falls and rises again between syllables.
        var minimumSyllableModulationDecibels: Float = 6
        /// Voiced time needed before an utterance starts.
        var speechStartSeconds: Double = 0.3
        /// A gap longer than this before the start forgets the voiced time.
        var speechStartGapToleranceSeconds: Double = 0.15
        /// The pause that ends a sentence (and that must come after an
        /// utterance cut at the cap before the next can start).
        var endOfSentenceSilenceSeconds: Double = 0.9
        /// An utterance is ended here even if the sound goes on.
        var maximumUtteranceSeconds: Double = 30
        /// The noise floor is the quietest window heard in this long.
        var noiseFloorWindowSeconds: Double = 4
        /// The floor before anything has been heard.
        var initialNoiseFloorDecibels: Float = -60

        static let standard = Configuration()
    }

    let configuration: Configuration

    private(set) var isHearingSpeech = false
    /// The quietest recent window: the room, whatever is steadily playing in it.
    var noiseFloorDecibels: Float {
        recentWindowLevels.min() ?? configuration.initialNoiseFloorDecibels
    }
    private var recentWindowLevels: [Float] = []
    private var nextRecentWindowLevelIndex = 0
    private var voicedWindowsTowardStart = 0
    private var gapWindowsBeforeStart = 0
    private var silentWindowsInSpeech = 0
    private var windowsInUtterance = 0
    /// After an utterance was cut at the cap: quiet windows still needed
    /// before another may start.
    private var quietWindowsNeededBeforeNextUtterance = 0
    /// The rise and fall of the level since the start stretch began.
    private var syllableTracker = SyllableModulationTracker()
    /// Samples left over from the last chunk, short of a whole window.
    private var leftoverSamples: [Float] = []
    private var leftoverSampleRate: Double = 0

    init(configuration: Configuration = .standard) {
        self.configuration = configuration
    }

    /// Forgets any utterance under way (the noise floor is kept).
    mutating func reset() {
        isHearingSpeech = false
        voicedWindowsTowardStart = 0
        gapWindowsBeforeStart = 0
        silentWindowsInSpeech = 0
        windowsInUtterance = 0
        quietWindowsNeededBeforeNextUtterance = 0
        syllableTracker = SyllableModulationTracker()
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
            if let change = processWindow(window, sampleRate: sampleRate, isReplySpeechPlaying: isReplySpeechPlaying) {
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

    private mutating func processWindow(_ window: ArraySlice<Float>, sampleRate: Double, isReplySpeechPlaying: Bool) -> SpeechActivityChange? {
        let levelDecibels = Self.levelDecibels(of: window)
        let margin = isReplySpeechPlaying
            ? configuration.speechMarginAboveNoiseFloorWhileReplyPlaysDecibels
            : configuration.speechMarginAboveNoiseFloorDecibels
        let minimumLevel = isReplySpeechPlaying
            ? configuration.minimumSpeechLevelWhileReplyPlaysDecibels
            : configuration.minimumSpeechLevelDecibels
        // Judged against the floor before this window joins it.
        let isLoud = levelDecibels > max(noiseFloorDecibels + margin, minimumLevel)
        let zeroCrossingsPerSecond = Self.zeroCrossingRate(of: window) * Float(sampleRate)
        let isVoiced = isLoud && zeroCrossingsPerSecond <= configuration.maximumVoicedZeroCrossingsPerSecond
        rememberWindowLevelForNoiseFloor(levelDecibels)

        if isHearingSpeech {
            windowsInUtterance += 1
            silentWindowsInSpeech = isLoud ? 0 : silentWindowsInSpeech + 1
            let sentenceEnded = silentWindowsInSpeech >= windowCount(forSeconds: configuration.endOfSentenceSilenceSeconds)
            let utteranceTooLong = windowsInUtterance >= windowCount(forSeconds: configuration.maximumUtteranceSeconds)
            guard sentenceEnded || utteranceTooLong else { return nil }
            reset()
            if utteranceTooLong && !sentenceEnded {
                quietWindowsNeededBeforeNextUtterance = windowCount(forSeconds: configuration.endOfSentenceSilenceSeconds)
            }
            return .speechEnded
        }

        // Cut at the cap: the sound must stop for a real pause first.
        if quietWindowsNeededBeforeNextUtterance > 0 {
            if isLoud {
                quietWindowsNeededBeforeNextUtterance = windowCount(forSeconds: configuration.endOfSentenceSilenceSeconds)
            } else {
                quietWindowsNeededBeforeNextUtterance -= 1
            }
            return nil
        }

        if isVoiced {
            voicedWindowsTowardStart += 1
            gapWindowsBeforeStart = 0
            syllableTracker.note(levelDecibels: levelDecibels)
        } else if voicedWindowsTowardStart > 0 {
            gapWindowsBeforeStart += 1
            if gapWindowsBeforeStart > windowCount(forSeconds: configuration.speechStartGapToleranceSeconds) {
                voicedWindowsTowardStart = 0
                gapWindowsBeforeStart = 0
                syllableTracker = SyllableModulationTracker()
            } else {
                // A dip between syllables counts toward their rise and fall.
                syllableTracker.note(levelDecibels: levelDecibels)
            }
        }

        guard voicedWindowsTowardStart >= windowCount(forSeconds: configuration.speechStartSeconds),
              syllableTracker.hasRisenAndFallen(byAtLeastDecibels: configuration.minimumSyllableModulationDecibels)
        else { return nil }
        isHearingSpeech = true
        voicedWindowsTowardStart = 0
        gapWindowsBeforeStart = 0
        silentWindowsInSpeech = 0
        windowsInUtterance = 0
        syllableTracker = SyllableModulationTracker()
        return .speechStarted
    }

    /// Every window joins the floor's memory, loud or not: a sound that
    /// goes on for seconds is the room.
    private mutating func rememberWindowLevelForNoiseFloor(_ levelDecibels: Float) {
        let windowsRemembered = windowCount(forSeconds: configuration.noiseFloorWindowSeconds)
        if recentWindowLevels.count < windowsRemembered {
            recentWindowLevels.append(levelDecibels)
        } else {
            recentWindowLevels[nextRecentWindowLevelIndex] = levelDecibels
            nextRecentWindowLevelIndex = (nextRecentWindowLevelIndex + 1) % windowsRemembered
        }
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

/// Whether a stretch of sound rose and fell like syllables: a peak, a dip at
/// least so far below it, then a rise at least so far again.
struct SyllableModulationTracker {
    private var peakLevelDecibels: Float?
    private var troughLevelDecibels: Float?
    private var hasRisenAndFallenByDecibels: Float = 0

    mutating func note(levelDecibels: Float) {
        guard let peakLevelDecibels, let troughLevelDecibels else {
            self.peakLevelDecibels = levelDecibels
            self.troughLevelDecibels = levelDecibels
            return
        }
        let dipBelowPeak = peakLevelDecibels - troughLevelDecibels
        let riseFromTrough = levelDecibels - troughLevelDecibels
        hasRisenAndFallenByDecibels = max(hasRisenAndFallenByDecibels, min(dipBelowPeak, riseFromTrough))
        if levelDecibels > peakLevelDecibels && dipBelowPeak < riseFromTrough {
            // A new, higher peak: the next dip is measured from it.
            self.peakLevelDecibels = levelDecibels
            self.troughLevelDecibels = levelDecibels
        } else {
            self.troughLevelDecibels = min(troughLevelDecibels, levelDecibels)
        }
    }

    func hasRisenAndFallen(byAtLeastDecibels modulationDecibels: Float) -> Bool {
        hasRisenAndFallenByDecibels >= modulationDecibels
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
