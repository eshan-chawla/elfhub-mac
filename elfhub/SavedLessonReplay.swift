//
//  SavedLessonReplay.swift
//  elfhub
//
//  Replays a kept lesson inside its reply: the stored screenshot with the
//  Elf's marks drawn in time with the stored voice audio, sentence by
//  sentence, the way the live pen drew them (`ScreenMarkTimeline`, fed the
//  stored sentences instead of the voice). Play, pause and stop; with Reduce
//  Motion each mark appears whole as its sentence starts.
//
//  It sends nothing and costs nothing: everything comes from the lesson's
//  own files, sound plays from the kept bytes on this Mac, and a sentence
//  whose audio wasn't kept passes silently in its words' time. This file
//  reaches no model, no voice service and no network (a test keeps it so).
//

import AVFoundation
import Combine
import Foundation

// MARK: - Timeline

enum SavedLessonReplayTimeline {
    /// Each mark's draw progress (0…1, in the lesson's order) with the replay
    /// `secondsIntoSentence` into the sentence at `sentenceIndex`.
    static func markDrawProgress(
        lesson: SavedLesson,
        sentenceIndex: Int,
        secondsIntoSentence: Double,
        reduceMotion: Bool
    ) -> [Double] {
        let markIdentifiers = lesson.marks.indices.map { "lesson-mark-\($0)" }
        var screenMarkTimeline = ScreenMarkTimeline()
        screenMarkTimeline.replySpeechOpened()
        // Every mark waits for its words from the start, so each is drawn as
        // its sentence is said — even one the live reply placed late.
        screenMarkTimeline.marksPlaced(
            zip(markIdentifiers, lesson.marks).map { markIdentifier, savedLessonMark in
                (markIdentifier: markIdentifier, spokenCue: savedLessonMark.spokenCue)
            },
            reduceMotion: reduceMotion
        )
        for (spokenSentenceIndex, sentence) in lesson.sentences.enumerated() where spokenSentenceIndex <= sentenceIndex {
            let spokenFraction: Double
            if spokenSentenceIndex < sentenceIndex {
                spokenFraction = 1
            } else {
                spokenFraction = sentence.durationSeconds > 0 ? secondsIntoSentence / sentence.durationSeconds : 1
            }
            screenMarkTimeline.sentenceSpoken(sentence.text, spokenFraction: spokenFraction, reduceMotion: reduceMotion)
        }
        return markIdentifiers.map { screenMarkTimeline.drawProgress(ofMarkIdentifier: $0) }
    }
}

// MARK: - Sound

/// Plays a kept sentence's audio on this Mac.
protocol LessonReplayAudioOutput: AnyObject {
    func startClip(_ audioData: Data)
    func pauseClip()
    func resumeClip()
    func stopClip()
}

/// The real output: the kept bytes through `AVAudioPlayer`.
final class AudioPlayerLessonReplayAudioOutput: LessonReplayAudioOutput {
    private var audioPlayer: AVAudioPlayer?

    func startClip(_ audioData: Data) {
        audioPlayer?.stop()
        audioPlayer = try? AVAudioPlayer(data: audioData)
        audioPlayer?.play()
    }

    func pauseClip() {
        audioPlayer?.pause()
    }

    func resumeClip() {
        audioPlayer?.play()
    }

    func stopClip() {
        audioPlayer?.stop()
        audioPlayer = nil
    }
}

// MARK: - Player

/// Where a replay is, and what it shows. The clock is the sentences' stored
/// durations; each sentence's clip starts as its sentence does, so sound and
/// pen meet again at every sentence.
final class SavedLessonReplayPlayer: ObservableObject {
    enum PlaybackState: Equatable {
        /// Not played yet, or stopped: the finished picture shows.
        case notStarted
        case playing
        case paused
        /// Played to the end: every mark whole.
        case finished
    }

    let lesson: SavedLesson
    @Published private(set) var playbackState: PlaybackState = .notStarted
    @Published private(set) var currentSentenceIndex = 0
    @Published private(set) var secondsIntoSentence: Double = 0

    private let sentenceAudioData: (SavedLessonSentence) -> Data?
    private let audioOutput: LessonReplayAudioOutput
    /// Off in tests, which move the clock themselves with `advance`.
    private let ticksAutomatically: Bool
    private var tickingTask: Task<Void, Never>?

    /// About 30 updates a second: smooth enough for a pen stroke.
    static let tickIntervalNanoseconds: UInt64 = 33_000_000

    init(
        lesson: SavedLesson,
        sentenceAudioData: @escaping (SavedLessonSentence) -> Data?,
        audioOutput: LessonReplayAudioOutput = AudioPlayerLessonReplayAudioOutput(),
        ticksAutomatically: Bool = true
    ) {
        self.lesson = lesson
        self.sentenceAudioData = sentenceAudioData
        self.audioOutput = audioOutput
        self.ticksAutomatically = ticksAutomatically
    }

    var currentSentenceText: String? {
        guard playbackState == .playing || playbackState == .paused,
              lesson.sentences.indices.contains(currentSentenceIndex) else { return nil }
        return lesson.sentences[currentSentenceIndex].text
    }

    /// Each mark's draw progress now. Before playing and after the end the
    /// lesson shows whole.
    func markDrawProgress(reduceMotion: Bool) -> [Double] {
        switch playbackState {
        case .notStarted, .finished:
            return lesson.marks.map { _ in 1 }
        case .playing, .paused:
            return SavedLessonReplayTimeline.markDrawProgress(
                lesson: lesson,
                sentenceIndex: currentSentenceIndex,
                secondsIntoSentence: secondsIntoSentence,
                reduceMotion: reduceMotion
            )
        }
    }

    func play() {
        switch playbackState {
        case .playing:
            return
        case .paused:
            playbackState = .playing
            audioOutput.resumeClip()
        case .notStarted, .finished:
            currentSentenceIndex = 0
            secondsIntoSentence = 0
            guard !lesson.sentences.isEmpty else {
                playbackState = .finished
                return
            }
            playbackState = .playing
            startClipOfCurrentSentence()
        }
        startTicking()
    }

    func pause() {
        guard playbackState == .playing else { return }
        playbackState = .paused
        audioOutput.pauseClip()
        stopTicking()
    }

    /// Back to the start, showing the finished picture.
    func stop() {
        stopTicking()
        audioOutput.stopClip()
        playbackState = .notStarted
        currentSentenceIndex = 0
        secondsIntoSentence = 0
    }

    /// Moves the replay's clock on; nothing moves unless it's playing.
    func advance(bySeconds elapsedSeconds: Double) {
        guard playbackState == .playing, elapsedSeconds > 0 else { return }
        var secondsLeftToAdvance = elapsedSeconds
        while playbackState == .playing, secondsLeftToAdvance > 0 {
            let currentSentenceDuration = lesson.sentences[currentSentenceIndex].durationSeconds
            let secondsLeftInSentence = currentSentenceDuration - secondsIntoSentence
            if secondsLeftToAdvance < secondsLeftInSentence {
                secondsIntoSentence += secondsLeftToAdvance
                secondsLeftToAdvance = 0
            } else {
                secondsLeftToAdvance -= max(0, secondsLeftInSentence)
                moveToNextSentence()
            }
        }
    }

    private func moveToNextSentence() {
        let nextSentenceIndex = currentSentenceIndex + 1
        guard lesson.sentences.indices.contains(nextSentenceIndex) else {
            audioOutput.stopClip()
            stopTicking()
            secondsIntoSentence = 0
            playbackState = .finished
            return
        }
        currentSentenceIndex = nextSentenceIndex
        secondsIntoSentence = 0
        startClipOfCurrentSentence()
    }

    private func startClipOfCurrentSentence() {
        let currentSentence = lesson.sentences[currentSentenceIndex]
        guard currentSentence.audioFileName != nil, let audioData = sentenceAudioData(currentSentence) else {
            // No audio kept: this sentence passes silently.
            audioOutput.stopClip()
            return
        }
        audioOutput.startClip(audioData)
    }

    private func startTicking() {
        guard ticksAutomatically, tickingTask == nil else { return }
        tickingTask = Task { [weak self] in
            var lastTickInstant = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.tickIntervalNanoseconds)
                guard !Task.isCancelled, let self else { return }
                let tickInstant = ContinuousClock.now
                let elapsedDuration = lastTickInstant.duration(to: tickInstant)
                lastTickInstant = tickInstant
                let elapsedSeconds = Double(elapsedDuration.components.seconds)
                    + Double(elapsedDuration.components.attoseconds) / 1e18
                self.advance(bySeconds: elapsedSeconds)
                if self.playbackState != .playing { return }
            }
        }
    }

    private func stopTicking() {
        tickingTask?.cancel()
        tickingTask = nil
    }
}
