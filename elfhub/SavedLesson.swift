//
//  SavedLesson.swift
//  elfhub
//
//  Lessons (Show S5): a reply that drew on the screen is kept as a lesson
//  once it finishes speaking (while "Keep drawn answers as lessons" is on;
//  off, only the reply's "Keep as lesson" keeps one) and replayed inside that
//  reply: the screenshot with the Elf's marks drawn in time with the voice,
//  as it was said. Lessons kept automatically make room for newer ones past
//  the caps; pinned ones never do.
//
//  What a lesson keeps, and nothing more:
//   - the masked, privacy-filtered screenshot the marks were drawn over —
//     the image the model saw (blocklisted apps and private websites left
//     out at capture), passed through the personal-number masker again
//     before it is stored; never an unmasked capture,
//   - the marks (shape, label, emphasis) and the words each goes with, so
//     the replay times them to the sentences the way the live pen did,
//   - the sentences as they were said, with the voice audio made at the
//     time for each (an audio voice's bytes, uncompressed ones turned into
//     AAC). Apple's own voice speaks straight to the speakers and leaves no
//     audio, so those sentences replay silently, timed by their words.
//
//  Replay sends nothing and costs nothing: no model, no voice service, no
//  network (SavedLessonReplay.swift). Lessons sit beside their chat and
//  follow "Save chats" (ChatConversationStore), go with the chat, and are
//  never exported in a .elf.
//

import AVFoundation
import CoreGraphics
import Foundation

// MARK: - What is kept

/// One mark of a kept lesson, in display-local AppKit points (the same space
/// as `SavedScreenGuidance`).
struct SavedLessonMark: Codable, Equatable {
    let shape: PlacedAnnotationShape
    let label: String?
    let emphasis: ScreenMarkEmphasis
    /// The words of the reply this mark goes with (`ScreenMarkSpokenCue`);
    /// nil for a mark that appeared whole.
    let spokenCue: String?
}

/// The only file names a lesson's folder holds: `screenshot.jpg` and
/// `sentence-N.<ext>`. Names read back from a chat file are checked against
/// these before any path is made from them, so a damaged or hand-edited chat
/// can't point a lesson at another file.
nonisolated enum SavedLessonFileNames {
    static let screenshot = "screenshot.jpg"
    private static let sentenceAudioPrefix = "sentence-"

    static func sentenceAudio(sentenceNumber: Int, fileExtension: String) -> String {
        "\(sentenceAudioPrefix)\(sentenceNumber).\(fileExtension)"
    }

    static func isAcceptable(_ fileName: String) -> Bool {
        fileName == screenshot || isAcceptableSentenceAudio(fileName)
    }

    /// "sentence-", a number from 1 (no leading zero, at most 5 digits), a
    /// dot, and an extension of 1 to 5 lowercase letters or digits.
    static func isAcceptableSentenceAudio(_ fileName: String) -> Bool {
        guard fileName.hasPrefix(sentenceAudioPrefix) else { return false }
        let nameParts = fileName.dropFirst(sentenceAudioPrefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard nameParts.count == 2 else { return false }
        let sentenceNumberText = nameParts[0]
        let fileExtension = nameParts[1]
        let isSentenceNumber = (1...5).contains(sentenceNumberText.count)
            && sentenceNumberText.allSatisfy { $0.isASCII && $0.isNumber }
            && sentenceNumberText.first != "0"
        let isFileExtension = (1...5).contains(fileExtension.count)
            && fileExtension.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber) }
        return isSentenceNumber && isFileExtension
    }
}

/// One sentence of the reply as it was said.
struct SavedLessonSentence: Codable, Equatable {
    let text: String
    /// The voice audio made for it at the time, in the lesson's folder; nil
    /// when none was kept (voice off, Apple's voice, or it never played).
    let audioFileName: String?
    /// How long it takes: the audio's length, or its words' reading time.
    let durationSeconds: Double

    enum CodingKeys: String, CodingKey {
        case text, audioFileName, durationSeconds
    }
}

extension SavedLessonSentence {
    /// A clip name that isn't a lesson's own is dropped: that sentence
    /// replays silently, by its words' timing.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        let storedAudioFileName = try container.decodeIfPresent(String.self, forKey: .audioFileName)
        audioFileName = storedAudioFileName.flatMap { SavedLessonFileNames.isAcceptableSentenceAudio($0) ? $0 : nil }
        durationSeconds = try container.decode(Double.self, forKey: .durationSeconds)
    }
}

/// A kept explanation, saved on its reply (`StoredChatMessage.keptLesson`);
/// the screenshot and audio files live in the chat's lesson folder.
struct SavedLesson: Codable, Equatable, Identifiable {
    let id: UUID
    let createdAt: Date
    /// The captured display's size; the screenshot has the same shape.
    let displaySizeInPoints: CGSize
    let screenshotFileName: String
    let pointer: SavedScreenGuidance.SavedPointer?
    let marks: [SavedLessonMark]
    let sentences: [SavedLessonSentence]
    /// Every file of the lesson together.
    let sizeInBytes: Int64
    /// The user's own words that led to the reply, on one line, cut to about
    /// 80 characters (`SavedLessonIndex.title`): what the lesson index lists.
    /// Nil for lessons kept before lessons had titles.
    var title: String? = nil
    /// The app whose window the marks were drawn on, when it could be told.
    var appName: String? = nil
    /// A pinned lesson is never dropped to make room. The ones the user kept
    /// with the button are pinned; automatic ones aren't until pinned.
    var isPinned = false

    enum CodingKeys: String, CodingKey {
        case id, createdAt, displaySizeInPoints, screenshotFileName, pointer, marks, sentences, sizeInBytes, title, appName, isPinned
    }

    var hasSound: Bool {
        sentences.contains { $0.audioFileName != nil }
    }

    var totalDurationSeconds: Double {
        sentences.reduce(0) { $0 + $1.durationSeconds }
    }

    /// Rebuilt for the overlay's own mark views, at full draw.
    var placedAnnotations: [PlacedAnnotation] {
        marks.map { savedLessonMark in
            var placedAnnotation = PlacedAnnotation(
                shape: savedLessonMark.shape,
                label: savedLessonMark.label,
                displayFrame: localScreenFrame
            )
            placedAnnotation.emphasis = savedLessonMark.emphasis
            return placedAnnotation
        }
    }

    var placedPointer: PlacedPointer? {
        pointer.map { savedPointer in
            PlacedPointer(
                appKitGlobalPoint: savedPointer.tipPoint,
                displayFrame: localScreenFrame,
                label: savedPointer.label,
                highlightedElementFrame: savedPointer.highlightedElementFrame
            )
        }
    }

    var localScreenFrame: CGRect {
        CGRect(origin: .zero, size: displaySizeInPoints)
    }
}

extension SavedLesson {
    /// A lesson whose screenshot isn't its own `screenshot.jpg` isn't read
    /// (its reply then simply has no lesson).
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let storedScreenshotFileName = try container.decode(String.self, forKey: .screenshotFileName)
        guard storedScreenshotFileName == SavedLessonFileNames.screenshot else {
            throw DecodingError.dataCorruptedError(
                forKey: .screenshotFileName,
                in: container,
                debugDescription: "A lesson's screenshot is always its own screenshot.jpg."
            )
        }
        id = try container.decode(UUID.self, forKey: .id)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        displaySizeInPoints = try container.decode(CGSize.self, forKey: .displaySizeInPoints)
        screenshotFileName = storedScreenshotFileName
        pointer = try container.decodeIfPresent(SavedScreenGuidance.SavedPointer.self, forKey: .pointer)
        marks = try container.decode([SavedLessonMark].self, forKey: .marks)
        sentences = try container.decode([SavedLessonSentence].self, forKey: .sentences)
        sizeInBytes = try container.decode(Int64.self, forKey: .sizeInBytes)
        title = try? container.decodeIfPresent(String.self, forKey: .title)
        appName = try? container.decodeIfPresent(String.self, forKey: .appName)
        // Lessons kept before they were kept automatically were all kept by
        // the user's press: they count as pinned.
        isPinned = (try? container.decodeIfPresent(Bool.self, forKey: .isPinned)) ?? true
    }
}

// MARK: - Limits

/// How much lessons may take on this Mac. A lesson over its cap isn't kept;
/// one that would take all lessons over theirs (or past their count) makes
/// room by dropping the oldest unpinned lessons (`SavedLessonSpace`), and
/// isn't kept when only pinned ones fill the space.
enum SavedLessonLimits {
    /// One lesson: its screenshot and every sentence's audio.
    static let maximumLessonSizeInBytes: Int64 = 12 * 1024 * 1024
    /// Every lesson together, on disk and kept in memory.
    static let maximumTotalSizeInBytes: Int64 = 200 * 1024 * 1024
    /// Lessons kept at once, across every chat.
    static let maximumLessonCount = 100
    /// Lessons held in memory while "Save chats" is off, part of the total.
    static let maximumInMemorySizeInBytes: Int64 = 50 * 1024 * 1024

    static func fitsInTotal(
        newLessonSizeInBytes: Int64,
        storedLessonsSizeInBytes: Int64,
        maximumTotalSizeInBytes: Int64 = maximumTotalSizeInBytes
    ) -> Bool {
        storedLessonsSizeInBytes + newLessonSizeInBytes <= maximumTotalSizeInBytes
    }
}

/// The caps a keep is checked against: `SavedLessonLimits`' own, or smaller
/// ones in tests.
struct SavedLessonCaps: Equatable {
    var maximumLessonSizeInBytes: Int64
    var maximumTotalSizeInBytes: Int64
    var maximumLessonCount: Int
    var maximumInMemorySizeInBytes: Int64

    static let standard = SavedLessonCaps(
        maximumLessonSizeInBytes: SavedLessonLimits.maximumLessonSizeInBytes,
        maximumTotalSizeInBytes: SavedLessonLimits.maximumTotalSizeInBytes,
        maximumLessonCount: SavedLessonLimits.maximumLessonCount,
        maximumInMemorySizeInBytes: SavedLessonLimits.maximumInMemorySizeInBytes
    )
}

// MARK: - Timing without audio

enum SavedLessonTextTiming {
    /// About 150 words a minute, a calm speaking pace.
    static let wordsPerSecond: Double = 2.5
    /// Even a one-word sentence gets time to be seen.
    static let minimumSentenceSeconds: Double = 1

    /// How long a sentence takes to say, from its words alone: used when no
    /// audio was kept for it.
    static func estimatedSpeechSeconds(for sentence: String) -> Double {
        let wordCount = ScreenMarkSpokenCue.normalizedWords(sentence)
            .split(separator: " ")
            .count
        return max(minimumSentenceSeconds, Double(wordCount) / wordsPerSecond)
    }
}

// MARK: - Material held after a reply

/// The screen side of a reply that drew: what `CompanionTurnPipeline` hands
/// the chat with the turn's result, held in memory until the user keeps it
/// or it's dropped.
struct ReplyLessonScreen {
    /// The masked screenshot the marks were placed on (the guidance
    /// capture the model saw); nil only if the marks had no screenshot.
    let screenshotJPEGData: Data?
    let displaySizeInPoints: CGSize
    let pointer: SavedScreenGuidance.SavedPointer?
    let marks: [SavedLessonMark]
    /// The app whose window the marks were drawn on (set by the pipeline;
    /// nil when it couldn't be told, or it's privacy-blocked).
    var appName: String? = nil

    /// The reply's pointer and marks on the guidance screenshot's display,
    /// made display-local; nil when it drew nothing there.
    static func make(
        placedPointer: PlacedPointer?,
        placedAnnotations: [PlacedAnnotation],
        guidanceScreenshotJPEGData: Data?,
        guidanceDisplayFrame: CGRect?
    ) -> ReplyLessonScreen? {
        // Without a screenshot the display is the first mark's own.
        guard let displayFrame = guidanceDisplayFrame
                ?? placedAnnotations.first?.displayFrame
                ?? placedPointer?.displayFrame else { return nil }
        let marksOnDisplay = placedAnnotations
            .filter { $0.displayFrame == displayFrame }
            .map { placedAnnotation in
                SavedLessonMark(
                    shape: SavedScreenGuidance.displayLocalShape(placedAnnotation.shape, displayOrigin: displayFrame.origin),
                    label: placedAnnotation.label,
                    emphasis: placedAnnotation.emphasis,
                    spokenCue: placedAnnotation.spokenCue
                )
            }
        let pointerOnDisplay = SavedScreenGuidance(pointer: placedPointer, annotations: [], displayFrame: displayFrame)?.pointer
        guard pointerOnDisplay != nil || !marksOnDisplay.isEmpty else { return nil }
        return ReplyLessonScreen(
            screenshotJPEGData: guidanceScreenshotJPEGData,
            displaySizeInPoints: displayFrame.size,
            pointer: pointerOnDisplay,
            marks: marksOnDisplay
        )
    }
}

/// A spoken reply's sentences in the order they were queued, each with the
/// audio its voice made when it played. Filled by `StreamingReplyPresenter`
/// through `StreamingSpeechPlayer`; finished when the reply's utterance ends
/// (said through, or stopped).
final class ReplySpeechRecording {
    struct RecordedSentence: Equatable {
        let text: String
        /// An audio voice's bytes; nil for Apple's voice or a sentence that
        /// never played.
        var audioData: Data?
    }

    private(set) var recordedSentences: [RecordedSentence] = []
    /// How the utterance ended; nil while it's still being said.
    private(set) var ending: SpeechUtteranceEnding?
    var isFinished: Bool { ending != nil }
    /// Told once, when the utterance ends, how it ended.
    var onFinished: ((SpeechUtteranceEnding) -> Void)?

    /// A sentence queued to be said; returns its place.
    func sentenceQueued(_ sentence: String) -> Int {
        recordedSentences.append(RecordedSentence(text: sentence, audioData: nil))
        return recordedSentences.count - 1
    }

    /// The sentence at `sentenceIndex` started playing with this speech (nil:
    /// it was skipped).
    func sentencePlayed(atIndex sentenceIndex: Int, preparedSpeech: PreparedSpeech?) {
        guard recordedSentences.indices.contains(sentenceIndex),
              case let .audioData(audioData) = preparedSpeech else { return }
        recordedSentences[sentenceIndex].audioData = audioData
    }

    /// Adds `finishedHandler` to what is told when the utterance ends (the
    /// lesson keep and a replay waiting for the reply's voice both wait for
    /// it, and both act only on a reply said through).
    func addFinishedHandler(_ finishedHandler: @escaping (SpeechUtteranceEnding) -> Void) {
        let earlierFinishedHandler = onFinished
        onFinished = { utteranceEnding in
            earlierFinishedHandler?(utteranceEnding)
            finishedHandler(utteranceEnding)
        }
    }

    func finish(_ utteranceEnding: SpeechUtteranceEnding) {
        guard !isFinished else { return }
        ending = utteranceEnding
        onFinished?(utteranceEnding)
        onFinished = nil
    }
}

/// One sentence ready to keep.
struct LessonSentenceMaterial: Equatable {
    let text: String
    let audioData: Data?

    /// The sentences that were said, with their audio; a reply that wasn't
    /// spoken (voice off) is split from its text the way speech would split it.
    static func sentences(spokenText: String, speechRecording: ReplySpeechRecording?) -> [LessonSentenceMaterial] {
        if let speechRecording, !speechRecording.recordedSentences.isEmpty {
            return speechRecording.recordedSentences.map { recordedSentence in
                LessonSentenceMaterial(text: recordedSentence.text, audioData: recordedSentence.audioData)
            }
        }
        var sentenceSegmenter = SpokenSentenceSegmenter()
        var speakableMarkdownFilter = SpeakableMarkdownFilter()
        return (sentenceSegmenter.append(spokenText) + sentenceSegmenter.finish()).compactMap { spokenSentenceSegment in
            let speakableSentence = speakableMarkdownFilter
                .speakableText(fromMarkdown: spokenSentenceSegment.text)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return speakableSentence.isEmpty ? nil : LessonSentenceMaterial(text: speakableSentence, audioData: nil)
        }
    }
}

/// Everything held for one reply until it is kept as a lesson.
struct ReplyLessonMaterial {
    let conversationIdentifier: UUID
    let replyMessageIdentifier: UUID
    let screen: ReplyLessonScreen
    let spokenText: String
    let speechRecording: ReplySpeechRecording?
    /// The lesson's title: the user's own words that led to the reply.
    var title: String? = nil

    /// Ready once the reply has finished speaking (at once when unspoken),
    /// so its last sentences' audio is in.
    var isReadyToKeep: Bool {
        speechRecording?.isFinished ?? true
    }

    var sentences: [LessonSentenceMaterial] {
        LessonSentenceMaterial.sentences(spokenText: spokenText, speechRecording: speechRecording)
    }
}

// MARK: - Keeping

enum SavedLessonKeeper {
    struct KeptLessonFiles {
        let lesson: SavedLesson
        /// The lesson folder's files by name.
        let fileDataByName: [String: Data]
    }

    enum KeepFailure: Error, Equatable {
        case noScreenshot
        case tooLarge(maximumSizeInBytes: Int64)
        case noRoomLeft(maximumTotalSizeInBytes: Int64)
        case couldntSave
        /// Its chat was deleted (Delete all chats included) before the press.
        case chatDeleted

        var explanation: String {
            switch self {
            case .noScreenshot:
                return String(
                    localized: "A lesson can't be kept for this reply: there's no screenshot of what it drew on.",
                    comment: "Chat: why a reply could not be kept as a lesson."
                )
            case let .tooLarge(maximumSizeInBytes):
                return String(
                    localized: "This explanation is too long to keep as a lesson (over \(Self.sizeText(maximumSizeInBytes))).",
                    comment: "Chat: why a reply could not be kept as a lesson."
                )
            case let .noRoomLeft(maximumTotalSizeInBytes):
                return String(
                    localized: "Lessons are using all their space (\(Self.sizeText(maximumTotalSizeInBytes))). Remove a lesson or a chat to keep this one.",
                    comment: "Chat: why a reply could not be kept as a lesson."
                )
            case .couldntSave:
                return String(
                    localized: "The lesson couldn't be saved on this Mac.",
                    comment: "Chat: why a reply could not be kept as a lesson."
                )
            case .chatDeleted:
                return String(
                    localized: "This chat was deleted, so its lesson wasn't kept.",
                    comment: "Chat: why a reply could not be kept as a lesson."
                )
            }
        }

        private static func sizeText(_ sizeInBytes: Int64) -> String {
            ByteCountFormatter.string(fromByteCount: sizeInBytes, countStyle: .file)
        }
    }

    static let screenshotFileName = SavedLessonFileNames.screenshot

    /// The personal-number masker every screenshot passes before leaving
    /// the Mac, run again on the stored copy (it follows the user's switch).
    static let defaultScreenshotMasker: (Data) async -> Data = { screenshotJPEGData in
        guard ScreenshotSensitiveContentMasker.isEnabled else { return screenshotJPEGData }
        return await ScreenshotSensitiveContentMasker.masking(screenshotJPEGData).jpegData
    }

    /// Builds the lesson and its files. Only the masker's output is stored;
    /// each sentence's audio goes through `audioCompressor` (nil: replayed
    /// silently by its words' timing).
    static func makeLesson(
        screen: ReplyLessonScreen,
        sentences: [LessonSentenceMaterial],
        lessonIdentifier: UUID = UUID(),
        createdAt: Date = Date(),
        screenshotMasker: (Data) async -> Data = defaultScreenshotMasker,
        audioCompressor: (Data) async -> CompactLessonAudio? = { await SavedLessonAudioCompressor.compactAudio(from: $0, mayWriteTemporaryFiles: false) },
        maximumLessonSizeInBytes: Int64 = SavedLessonLimits.maximumLessonSizeInBytes
    ) async -> Result<KeptLessonFiles, KeepFailure> {
        guard let screenshotJPEGData = screen.screenshotJPEGData else { return .failure(.noScreenshot) }
        let maskedScreenshotJPEGData = await screenshotMasker(screenshotJPEGData)
        var fileDataByName: [String: Data] = [screenshotFileName: maskedScreenshotJPEGData]

        var savedSentences: [SavedLessonSentence] = []
        for (sentenceIndex, sentence) in sentences.enumerated() {
            let compactAudio: CompactLessonAudio?
            if let audioData = sentence.audioData {
                compactAudio = await audioCompressor(audioData)
            } else {
                compactAudio = nil
            }
            if let compactAudio, compactAudio.durationSeconds > 0 {
                let audioFileName = SavedLessonFileNames.sentenceAudio(
                    sentenceNumber: sentenceIndex + 1,
                    fileExtension: compactAudio.fileExtension
                )
                fileDataByName[audioFileName] = compactAudio.data
                savedSentences.append(SavedLessonSentence(
                    text: sentence.text,
                    audioFileName: audioFileName,
                    durationSeconds: compactAudio.durationSeconds
                ))
            } else {
                savedSentences.append(SavedLessonSentence(
                    text: sentence.text,
                    audioFileName: nil,
                    durationSeconds: SavedLessonTextTiming.estimatedSpeechSeconds(for: sentence.text)
                ))
            }
        }

        let lessonSizeInBytes = fileDataByName.values.reduce(Int64(0)) { $0 + Int64($1.count) }
        guard lessonSizeInBytes <= maximumLessonSizeInBytes else {
            return .failure(.tooLarge(maximumSizeInBytes: maximumLessonSizeInBytes))
        }
        let lesson = SavedLesson(
            id: lessonIdentifier,
            createdAt: createdAt,
            displaySizeInPoints: screen.displaySizeInPoints,
            screenshotFileName: screenshotFileName,
            pointer: screen.pointer,
            marks: screen.marks,
            sentences: savedSentences,
            sizeInBytes: lessonSizeInBytes,
            appName: screen.appName
        )
        return .success(KeptLessonFiles(lesson: lesson, fileDataByName: fileDataByName))
    }
}

// MARK: - Compact audio

nonisolated struct CompactLessonAudio: Equatable, Sendable {
    let data: Data
    let fileExtension: String
    let durationSeconds: Double
}

/// Keeps a voice's audio small with AVFoundation alone: compressed audio
/// (MP3 from ElevenLabs, AAC, Opus…) is kept as the voice made it, and
/// uncompressed audio (WAV from an on-device model or a speech server) is
/// turned into a raw AAC stream at 32 kbit/s a channel (about 4 KB a second)
/// — but only while chats are saved: AVFoundation encodes through a file, and
/// with "Save chats" off no voice audio may reach the disk, so the WAV is then
/// kept in memory as it came (bigger, and counted against the caps).
nonisolated enum SavedLessonAudioCompressor {
    static let aacBitRatePerChannel = 32_000
    /// Our work folders in the temporary folder start with this, so the ones
    /// a crash left behind can be found and removed at launch.
    static let workFolderNamePrefix = "elfhub-lesson-audio-"

    /// Nil when the bytes aren't audio AVFoundation can read. Reading the
    /// audio and measuring it happen in memory; only transcoding uses a
    /// work file, and only when `mayWriteTemporaryFiles` ("Save chats" on).
    @concurrent static func compactAudio(
        from audioData: Data,
        mayWriteTemporaryFiles: Bool,
        temporaryDirectoryURL: URL = FileManager.default.temporaryDirectory
    ) async -> CompactLessonAudio? {
        guard let audioPlayer = try? AVAudioPlayer(data: audioData), audioPlayer.duration > 0 else { return nil }
        let sourceFileExtension = audioFileExtension(guessedFrom: audioData)
        let sourceFormatIdentifier = (audioPlayer.format.settings[AVFormatIDKey] as? NSNumber)?.uint32Value
        let isUncompressed = sourceFormatIdentifier == kAudioFormatLinearPCM
        guard isUncompressed, mayWriteTemporaryFiles else {
            // Already compressed, or chats aren't saved: kept exactly as the
            // voice made it.
            return CompactLessonAudio(data: audioData, fileExtension: sourceFileExtension, durationSeconds: audioPlayer.duration)
        }

        let workFolderURL = temporaryDirectoryURL
            .appendingPathComponent("\(workFolderNamePrefix)\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workFolderURL) }
        do {
            try FileManager.default.createDirectory(at: workFolderURL, withIntermediateDirectories: true)
            let sourceFileURL = workFolderURL.appendingPathComponent("source.\(sourceFileExtension)")
            try audioData.write(to: sourceFileURL)
            let sourceAudioFile = try AVAudioFile(forReading: sourceFileURL)
            guard sourceAudioFile.fileFormat.sampleRate > 0, sourceAudioFile.length > 0 else { return nil }
            // A raw AAC stream (ADTS, by its extension): an .m4a's header
            // alone is about 32 KB, more than a sentence's sound.
            let compactFileURL = workFolderURL.appendingPathComponent("compact.aac")
            try transcodeToAAC(sourceAudioFile: sourceAudioFile, destinationFileURL: compactFileURL)
            let compactAudioData = try Data(contentsOf: compactFileURL)
            return CompactLessonAudio(
                data: compactAudioData,
                fileExtension: "aac",
                durationSeconds: playedDurationSeconds(of: compactAudioData) ?? audioPlayer.duration
            )
        } catch {
            // Couldn't transcode: kept as it came rather than lost.
            return CompactLessonAudio(data: audioData, fileExtension: sourceFileExtension, durationSeconds: audioPlayer.duration)
        }
    }

    /// At launch: work folders a crash or a quit mid-keep left behind (ours
    /// only, by their name).
    static func removeLeftoverWorkFolders(in temporaryDirectoryURL: URL = FileManager.default.temporaryDirectory) {
        let temporaryItemURLs = (try? FileManager.default.contentsOfDirectory(
            at: temporaryDirectoryURL,
            includingPropertiesForKeys: nil
        )) ?? []
        for temporaryItemURL in temporaryItemURLs where temporaryItemURL.lastPathComponent.hasPrefix(workFolderNamePrefix) {
            try? FileManager.default.removeItem(at: temporaryItemURL)
        }
    }

    /// How long the stored bytes play for, measured in memory the way replay
    /// plays them (an encoder's padding included), so the replay's clock
    /// matches the clip.
    static func playedDurationSeconds(of audioData: Data) -> Double? {
        guard let audioPlayer = try? AVAudioPlayer(data: audioData), audioPlayer.duration > 0 else { return nil }
        return audioPlayer.duration
    }

    /// Writes the whole file as AAC; the destination closes when this returns.
    private static func transcodeToAAC(sourceAudioFile: AVAudioFile, destinationFileURL: URL) throws {
        let processingFormat = sourceAudioFile.processingFormat
        let aacSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: processingFormat.sampleRate,
            AVNumberOfChannelsKey: processingFormat.channelCount,
        ]
        let destinationAudioFile: AVAudioFile
        do {
            var aacSettingsWithBitRate = aacSettings
            aacSettingsWithBitRate[AVEncoderBitRatePerChannelKey] = aacBitRatePerChannel
            destinationAudioFile = try AVAudioFile(
                forWriting: destinationFileURL,
                settings: aacSettingsWithBitRate,
                commonFormat: processingFormat.commonFormat,
                interleaved: processingFormat.isInterleaved
            )
        } catch {
            // A rate the encoder won't take at that bit rate: its own choice.
            destinationAudioFile = try AVAudioFile(
                forWriting: destinationFileURL,
                settings: aacSettings,
                commonFormat: processingFormat.commonFormat,
                interleaved: processingFormat.isInterleaved
            )
        }
        guard let readBuffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: 8192) else {
            throw CocoaError(.fileWriteUnknown)
        }
        while sourceAudioFile.framePosition < sourceAudioFile.length {
            try sourceAudioFile.read(into: readBuffer)
            guard readBuffer.frameLength > 0 else { break }
            try destinationAudioFile.write(from: readBuffer)
        }
    }

    /// The type a stored clip is handed to `AVAudioPlayer` as, from its
    /// file's extension (nil: it looks at the content).
    static func fileTypeHint(forFileExtension fileExtension: String) -> String? {
        switch fileExtension.lowercased() {
        case "aac": return "public.aac-audio"
        case "mp3": return "public.mp3"
        case "m4a": return "com.apple.m4a-audio"
        case "wav": return "com.microsoft.waveform-audio"
        case "caf": return "com.apple.coreaudio-format"
        case "aiff": return "public.aiff-audio"
        default: return nil
        }
    }

    /// A file extension from the bytes' signature, so AVFoundation reads the
    /// right format ("audio" when unknown: it then looks at the content).
    static func audioFileExtension(guessedFrom audioData: Data) -> String {
        let leadingBytes = [UInt8](audioData.prefix(12))
        func startsWith(_ signature: [UInt8], at offset: Int = 0) -> Bool {
            leadingBytes.count >= offset + signature.count && Array(leadingBytes[offset..<(offset + signature.count)]) == signature
        }
        if startsWith(Array("RIFF".utf8)) { return "wav" }
        if startsWith(Array("ID3".utf8)) { return "mp3" }
        // Both start with an 11-bit frame sync. ADTS (raw AAC) has 12 sync
        // bits and its layer bits at 00 (0xFF then 0xF0–0xF1 or 0xF8–0xF9);
        // an MPEG audio frame (MP3) has a layer that isn't 00.
        if leadingBytes.count >= 2, leadingBytes[0] == 0xFF, leadingBytes[1] & 0xF6 == 0xF0 { return "aac" }
        if leadingBytes.count >= 2, leadingBytes[0] == 0xFF, leadingBytes[1] & 0xE0 == 0xE0 { return "mp3" }
        if startsWith(Array("ftyp".utf8), at: 4) { return "m4a" }
        if startsWith(Array("OggS".utf8)) { return "ogg" }
        if startsWith(Array("fLaC".utf8)) { return "flac" }
        if startsWith(Array("FORM".utf8)) { return "aiff" }
        if startsWith(Array("caff".utf8)) { return "caf" }
        return "audio"
    }
}
