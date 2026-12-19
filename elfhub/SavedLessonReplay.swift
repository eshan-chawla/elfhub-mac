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

// MARK: - The lesson's own files

/// Reads one of a kept lesson's own files on this Mac (its chat's lesson
/// folder, or memory while "Save chats" is off) — the only way replay gets
/// anything.
protocol LessonFileReading {
    func lessonFileData(named fileName: String) -> Data?
}

/// A kept lesson and its files, read once before it's shown: everything the
/// replay card draws and plays comes from this value, so replay can't reach
/// anything else.
struct SavedLessonFiles {
    let lesson: SavedLesson
    /// The masked screenshot; nil when its file is gone.
    let screenshotJPEGData: Data?
    /// Each sentence's kept audio, by its file name.
    let audioDataByFileName: [String: Data]

    /// Asks the reader for the lesson's own files only — its screenshot and
    /// each sentence's audio, once each.
    static func load(lesson: SavedLesson, from lessonFileReader: LessonFileReading) -> SavedLessonFiles {
        var audioDataByFileName: [String: Data] = [:]
        for audioFileName in lesson.sentences.compactMap(\.audioFileName) where audioDataByFileName[audioFileName] == nil {
            audioDataByFileName[audioFileName] = lessonFileReader.lessonFileData(named: audioFileName)
        }
        return SavedLessonFiles(
            lesson: lesson,
            screenshotJPEGData: lessonFileReader.lessonFileData(named: lesson.screenshotFileName),
            audioDataByFileName: audioDataByFileName
        )
    }
}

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
        let normalizedSentences = lesson.sentences.map { ScreenMarkSpokenCue.normalizedWords($0.text) }
        var screenMarkTimeline = ScreenMarkTimeline()
        screenMarkTimeline.replySpeechOpened()
        // Every mark waits for its words from the start, so each is drawn as
        // its sentence is said — even one the live reply placed late. A mark
        // whose words no kept sentence holds would wait for ever: it's whole
        // from the start instead.
        screenMarkTimeline.marksPlaced(
            zip(markIdentifiers, lesson.marks).map { markIdentifier, savedLessonMark in
                let spokenCueThatIsSaid = savedLessonMark.spokenCue.flatMap { spokenCue in
                    normalizedSentences.contains { ScreenMarkSpokenCue.sentence($0, contains: spokenCue) } ? spokenCue : nil
                }
                return (markIdentifier: markIdentifier, spokenCue: spokenCueThatIsSaid)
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
            screenMarkTimeline.sentenceSpoken(
                sentence.text,
                spokenFraction: spokenFraction,
                reduceMotion: reduceMotion,
                startsNewSentence: true
            )
        }
        return markIdentifiers.map { screenMarkTimeline.drawProgress(ofMarkIdentifier: $0) }
    }
}

// MARK: - Sound

/// A kept sentence's audio, and the type its file name says it is.
struct LessonAudioClip: Equatable {
    let audioData: Data
    /// For `AVAudioPlayer(data:fileTypeHint:)`, e.g. "public.aac-audio".
    let fileTypeHint: String?
}

/// Plays a kept sentence's audio on this Mac.
protocol LessonReplayAudioOutput: AnyObject {
    /// Told when the clip that's playing reaches its end on its own (never
    /// after `stopClip`), so the replay moves on only once its last words
    /// were heard.
    var onClipFinished: (() -> Void)? { get set }
    /// Readies a clip ahead of its sentence, so starting it at the sentence
    /// switch doesn't hold the pen up.
    func prepareClip(_ audioClip: LessonAudioClip)
    /// Starts a clip; false when it can't play (the replay then doesn't wait
    /// for it).
    func startClip(_ audioClip: LessonAudioClip) -> Bool
    func pauseClip()
    func resumeClip()
    func stopClip()
}

/// The real output: the kept bytes through `AVAudioPlayer`, the next clip
/// decoded and prepared while the one before it plays.
final class AudioPlayerLessonReplayAudioOutput: NSObject, LessonReplayAudioOutput, AVAudioPlayerDelegate {
    var onClipFinished: (() -> Void)?
    private var audioPlayer: AVAudioPlayer?
    private var preparedAudioPlayer: AVAudioPlayer?
    private var preparedAudioClip: LessonAudioClip?

    func prepareClip(_ audioClip: LessonAudioClip) {
        preparedAudioPlayer = makePreparedAudioPlayer(audioClip)
        preparedAudioClip = audioClip
    }

    func startClip(_ audioClip: LessonAudioClip) -> Bool {
        audioPlayer?.stop()
        let startingAudioPlayer = preparedAudioClip == audioClip
            ? preparedAudioPlayer
            : makePreparedAudioPlayer(audioClip)
        preparedAudioPlayer = nil
        preparedAudioClip = nil
        guard let startingAudioPlayer, startingAudioPlayer.play() else {
            audioPlayer = nil
            return false
        }
        audioPlayer = startingAudioPlayer
        return true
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

    private func makePreparedAudioPlayer(_ audioClip: LessonAudioClip) -> AVAudioPlayer? {
        guard let preparedAudioPlayer = try? AVAudioPlayer(data: audioClip.audioData, fileTypeHint: audioClip.fileTypeHint) else { return nil }
        preparedAudioPlayer.delegate = self
        preparedAudioPlayer.prepareToPlay()
        return preparedAudioPlayer
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedAudioPlayerIdentifier = ObjectIdentifier(player)
        Task { @MainActor in self.clipEnded(audioPlayerIdentifier: finishedAudioPlayerIdentifier) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let failedAudioPlayerIdentifier = ObjectIdentifier(player)
        Task { @MainActor in self.clipEnded(audioPlayerIdentifier: failedAudioPlayerIdentifier) }
    }

    /// Only the clip playing now counts: one stopped or replaced since says nothing.
    private func clipEnded(audioPlayerIdentifier: ObjectIdentifier) {
        guard let audioPlayer, ObjectIdentifier(audioPlayer) == audioPlayerIdentifier else { return }
        self.audioPlayer = nil
        onClipFinished?()
    }
}

// MARK: - One replay at a time

/// Only one lesson replays at a time across every chat window: starting one
/// stops the other, and the live voice takes over from a replay — it's
/// stopped when push-to-talk goes down, when a reply starts speaking, and
/// when the window showing it hides.
final class SavedLessonReplayCoordinator {
    static let shared = SavedLessonReplayCoordinator()

    /// The replay playing or paused now, if any.
    private(set) weak var activeReplayPlayer: SavedLessonReplayPlayer?

    /// Whether a lesson's voice is playing now. Hands-free hears it as reply
    /// speech (the echo threshold applies, and speech over it stops it).
    var isReplayPlaying: Bool {
        activeReplayPlayer?.playbackState == .playing
    }

    /// Called when a replay starts or ends: the Elf spoke, for hands-free's
    /// quiet minutes.
    var onReplayVoiceStartedOrEnded: (() -> Void)?

    /// A replay starts or resumes: any other one stops.
    func replayStarted(_ replayPlayer: SavedLessonReplayPlayer) {
        if let activeReplayPlayer, activeReplayPlayer !== replayPlayer {
            activeReplayPlayer.stop()
        }
        activeReplayPlayer = replayPlayer
        onReplayVoiceStartedOrEnded?()
    }

    /// A replay stopped or played to its end.
    func replayEnded(_ replayPlayer: SavedLessonReplayPlayer) {
        guard activeReplayPlayer === replayPlayer else { return }
        activeReplayPlayer = nil
        onReplayVoiceStartedOrEnded?()
    }

    /// Push-to-talk, the live voice or a hidden window takes over.
    func stopActiveReplay() {
        activeReplayPlayer?.stop()
    }
}

// MARK: - Player

/// Where a replay is, and what it shows. The clock is the sentences' stored
/// durations, and the clip decides when a sentence ends: the replay moves on
/// once the sentence's stored time has passed and its clip has finished, so
/// a clip running a little longer than measured isn't cut off. Each clip
/// starts as its sentence does, so sound and pen meet again every sentence.
final class SavedLessonReplayPlayer: ObservableObject {
    enum PlaybackState: Equatable {
        /// Not played yet, or stopped: the finished picture shows.
        case notStarted
        case playing
        case paused
        /// Played to the end: every mark whole.
        case finished
    }

    let lessonFiles: SavedLessonFiles
    var lesson: SavedLesson { lessonFiles.lesson }
    @Published private(set) var playbackState: PlaybackState = .notStarted
    @Published private(set) var currentSentenceIndex = 0
    @Published private(set) var secondsIntoSentence: Double = 0
    /// New each time the replay plays from the start. The card keys the
    /// marks' views with it, so a new run starts them afresh at nothing drawn
    /// instead of animating the poster's whole marks back to nothing (the
    /// pen never draws backwards).
    @Published private(set) var replayRunIdentifier = UUID()

    private let audioOutput: LessonReplayAudioOutput
    private let replayCoordinator: SavedLessonReplayCoordinator
    /// Off in tests, which move the clock themselves with `advance`.
    private let ticksAutomatically: Bool
    private var tickingTask: Task<Void, Never>?

    /// The clip of the sentence being said is still sounding.
    private var isCurrentClipSounding = false
    /// How long the clock has waited, past the sentence's stored time, for
    /// its clip to finish.
    private var secondsWaitedForClip: Double = 0

    /// About 30 updates a second: smooth enough for a pen stroke.
    static let tickIntervalNanoseconds: UInt64 = 33_000_000
    /// A clip that never says it finished doesn't hold the replay forever.
    static let maximumSecondsToWaitForAClip: Double = 5
    /// The most one tick moves the clock: after a stall (a busy main thread,
    /// a sleeping Mac) the replay picks up where it was rather than jumping
    /// ahead through sentences, starting and stopping their clips.
    static let maximumSecondsPerTick: Double = 0.25

    static func clampedTickSeconds(_ elapsedSeconds: Double) -> Double {
        min(elapsedSeconds, maximumSecondsPerTick)
    }

    init(
        lessonFiles: SavedLessonFiles,
        audioOutput: LessonReplayAudioOutput = AudioPlayerLessonReplayAudioOutput(),
        replayCoordinator: SavedLessonReplayCoordinator = .shared,
        ticksAutomatically: Bool = true
    ) {
        self.lessonFiles = lessonFiles
        self.audioOutput = audioOutput
        self.replayCoordinator = replayCoordinator
        self.ticksAutomatically = ticksAutomatically
        audioOutput.onClipFinished = { [weak self] in
            self?.currentClipFinished()
        }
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
            replayCoordinator.replayStarted(self)
            playbackState = .playing
            audioOutput.resumeClip()
        case .notStarted, .finished:
            currentSentenceIndex = 0
            secondsIntoSentence = 0
            secondsWaitedForClip = 0
            guard !lesson.sentences.isEmpty else {
                playbackState = .finished
                return
            }
            replayCoordinator.replayStarted(self)
            replayRunIdentifier = UUID()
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
        isCurrentClipSounding = false
        secondsWaitedForClip = 0
        playbackState = .notStarted
        currentSentenceIndex = 0
        secondsIntoSentence = 0
        replayCoordinator.replayEnded(self)
    }

    /// Moves the replay's clock on; nothing moves unless it's playing. At a
    /// sentence's end the clock holds while its clip still sounds.
    func advance(bySeconds elapsedSeconds: Double) {
        guard playbackState == .playing, elapsedSeconds > 0 else { return }
        var secondsLeftToAdvance = elapsedSeconds
        while playbackState == .playing, secondsLeftToAdvance > 0 {
            let currentSentenceDuration = lesson.sentences[currentSentenceIndex].durationSeconds
            let secondsLeftInSentence = currentSentenceDuration - secondsIntoSentence
            if secondsLeftToAdvance < secondsLeftInSentence {
                secondsIntoSentence += secondsLeftToAdvance
                return
            }
            secondsLeftToAdvance -= max(0, secondsLeftInSentence)
            secondsIntoSentence = max(secondsIntoSentence, currentSentenceDuration)
            guard isCurrentClipSounding else {
                moveToNextSentence()
                continue
            }
            // The sentence's time is up but its clip isn't: wait for it.
            let secondsLeftToWait = Self.maximumSecondsToWaitForAClip - secondsWaitedForClip
            if secondsLeftToAdvance < secondsLeftToWait {
                secondsWaitedForClip += secondsLeftToAdvance
                return
            }
            secondsLeftToAdvance -= secondsLeftToWait
            isCurrentClipSounding = false
            moveToNextSentence()
        }
    }

    /// The sentence's clip reached its end: on to the next sentence if its
    /// stored time has passed too (else the clock gets there).
    private func currentClipFinished() {
        isCurrentClipSounding = false
        guard playbackState == .playing,
              lesson.sentences.indices.contains(currentSentenceIndex),
              secondsIntoSentence >= lesson.sentences[currentSentenceIndex].durationSeconds else { return }
        moveToNextSentence()
    }

    private func moveToNextSentence() {
        let nextSentenceIndex = currentSentenceIndex + 1
        secondsWaitedForClip = 0
        guard lesson.sentences.indices.contains(nextSentenceIndex) else {
            audioOutput.stopClip()
            isCurrentClipSounding = false
            stopTicking()
            secondsIntoSentence = 0
            playbackState = .finished
            replayCoordinator.replayEnded(self)
            return
        }
        currentSentenceIndex = nextSentenceIndex
        secondsIntoSentence = 0
        startClipOfCurrentSentence()
    }

    private func audioClip(ofSentenceAt sentenceIndex: Int) -> LessonAudioClip? {
        guard lesson.sentences.indices.contains(sentenceIndex) else { return nil }
        let sentence = lesson.sentences[sentenceIndex]
        guard let audioFileName = sentence.audioFileName,
              let audioData = lessonFiles.audioDataByFileName[audioFileName] else { return nil }
        let audioFileExtension = (audioFileName as NSString).pathExtension
        return LessonAudioClip(
            audioData: audioData,
            fileTypeHint: SavedLessonAudioCompressor.fileTypeHint(forFileExtension: audioFileExtension)
        )
    }

    private func startClipOfCurrentSentence() {
        guard let currentSentenceAudioClip = audioClip(ofSentenceAt: currentSentenceIndex) else {
            // No audio kept: this sentence passes silently.
            audioOutput.stopClip()
            isCurrentClipSounding = false
            return
        }
        isCurrentClipSounding = audioOutput.startClip(currentSentenceAudioClip)
        if let nextSentenceAudioClip = audioClip(ofSentenceAt: currentSentenceIndex + 1) {
            audioOutput.prepareClip(nextSentenceAudioClip)
        }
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
                self.advance(bySeconds: Self.clampedTickSeconds(elapsedSeconds))
                if self.playbackState != .playing { return }
            }
        }
    }

    private func stopTicking() {
        tickingTask?.cancel()
        tickingTask = nil
    }
}
