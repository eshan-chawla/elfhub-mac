//
//  SavedLessonTests.swift
//  elfhubTests
//
//  Lessons (Show S5): a reply that drew on the screen can be kept, with the
//  masked screenshot the marks were drawn over, the marks and their cues, and
//  the voice audio made at the time; it replays inside the chat with nothing
//  sent. Only the masker's output is stored; "Save chats" off keeps it in
//  memory only; deleting the chat deletes it; `.elf` exports leave it out;
//  each lesson and all of them together have a size cap; Reduce Motion shows
//  marks whole as each sentence starts.
//

import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import elfhub

/// A voice that hands back audio bytes for each sentence, like ElevenLabs.
@MainActor
private final class AudioBytesSpeechSynthesisProvider: SpeechSynthesisProvider {
    var isPlaying: Bool { false }
    func prepareSpeech(for sentence: String) async throws -> PreparedSpeech {
        .audioData(Data("audio of \(sentence)".utf8))
    }
    func playPreparedSpeech(
        _ preparedSpeech: PreparedSpeech,
        onPlaybackProgress: @escaping @MainActor (SpeechPlaybackProgress) -> Void
    ) async {
        onPlaybackProgress(.playedFraction(1))
    }
    func stopPlayback() {}
}

/// Records what the replay asked to play; never makes a sound. The test says
/// when the clip that's playing finishes (`finishClip`), as `AVAudioPlayer`'s
/// delegate would.
@MainActor
private final class RecordingLessonReplayAudioOutput: LessonReplayAudioOutput {
    var onClipFinished: (() -> Void)?
    private(set) var startedClips: [Data] = []
    private(set) var preparedClips: [Data] = []
    private(set) var pauseCount = 0
    private(set) var resumeCount = 0
    private(set) var stopCount = 0
    /// False: every clip fails to start, as undecodable bytes would.
    var clipsStart = true

    private(set) var startedFileTypeHints: [String?] = []

    func prepareClip(_ audioClip: LessonAudioClip) { preparedClips.append(audioClip.audioData) }
    func startClip(_ audioClip: LessonAudioClip) -> Bool {
        startedClips.append(audioClip.audioData)
        startedFileTypeHints.append(audioClip.fileTypeHint)
        return clipsStart
    }
    func pauseClip() { pauseCount += 1 }
    func resumeClip() { resumeCount += 1 }
    func stopClip() { stopCount += 1 }

    /// The clip playing now reached its end.
    func finishClip() { onClipFinished?() }
}

/// Hands out a lesson's files from memory and notes every name asked for.
@MainActor
private final class RecordingLessonFileReader: LessonFileReading {
    let fileDataByName: [String: Data]
    private(set) var requestedFileNames: [String] = []

    init(fileDataByName: [String: Data]) {
        self.fileDataByName = fileDataByName
    }

    func lessonFileData(named fileName: String) -> Data? {
        requestedFileNames.append(fileName)
        return fileDataByName[fileName]
    }
}

@MainActor
struct SavedLessonTests {

    @MainActor private struct IsolatedChatStorage {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-lesson-tests-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "elfhub-lesson-tests-\(UUID().uuidString)"

        var userDefaults: UserDefaults { UserDefaults(suiteName: userDefaultsSuiteName)! }

        /// "Keep drawn answers as lessons" is off here, so these tests see the
        /// button keep a lesson as it did before lessons were kept
        /// automatically (AutomaticLessonTests covers the switch on).
        func makeStore() -> ChatConversationStore {
            let chatConversationStore = ChatConversationStore(storageDirectoryURL: storageDirectoryURL, userDefaults: userDefaults)
            chatConversationStore.setKeepingDrawnAnswersAsLessonsEnabled(false)
            return chatConversationStore
        }

        func removeEverything() {
            try? FileManager.default.removeItem(at: storageDirectoryURL)
            userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        }
    }

    private let unmaskedScreenshotJPEGData = Data([0xFF, 0xD8, 0x01, 0x02, 0x03, 0xFF, 0xD9])
    private let maskedScreenshotJPEGData = Data([0xFF, 0xD8, 0x00, 0x00, 0x00, 0xFF, 0xD9])

    private func makeLessonScreen(screenshotJPEGData: Data?) -> ReplyLessonScreen {
        ReplyLessonScreen(
            screenshotJPEGData: screenshotJPEGData,
            displaySizeInPoints: CGSize(width: 1440, height: 900),
            pointer: nil,
            marks: [
                SavedLessonMark(
                    shape: .circle(center: CGPoint(x: 100, y: 100), radius: 30),
                    label: "save",
                    emphasis: .normal,
                    spokenCue: "click save"
                ),
                SavedLessonMark(
                    shape: .arrow(tail: CGPoint(x: 400, y: 400), head: CGPoint(x: 300, y: 300)),
                    label: nil,
                    emphasis: .bold,
                    spokenCue: "then press cancel"
                ),
            ]
        )
    }

    private let twoSentencesWithAudio = [
        LessonSentenceMaterial(text: "First, click Save.", audioData: Data("first clip".utf8)),
        LessonSentenceMaterial(text: "If it asks, then press Cancel.", audioData: Data("second clip".utf8)),
    ]

    /// Stands in for AVFoundation: keeps the bytes, two seconds each.
    private static let twoSecondAudioCompressor: @Sendable (Data) async -> CompactLessonAudio? = { audioData in
        CompactLessonAudio(data: audioData, fileExtension: "m4a", durationSeconds: 2)
    }

    private func makeKeptLesson(
        screenshotJPEGData: Data? = nil,
        sentences: [LessonSentenceMaterial]? = nil,
        maximumLessonSizeInBytes: Int64 = SavedLessonLimits.maximumLessonSizeInBytes
    ) async -> Result<SavedLessonKeeper.KeptLessonFiles, SavedLessonKeeper.KeepFailure> {
        let maskedScreenshotJPEGData = self.maskedScreenshotJPEGData
        return await SavedLessonKeeper.makeLesson(
            screen: makeLessonScreen(screenshotJPEGData: screenshotJPEGData ?? unmaskedScreenshotJPEGData),
            sentences: sentences ?? twoSentencesWithAudio,
            screenshotMasker: { _ in maskedScreenshotJPEGData },
            audioCompressor: Self.twoSecondAudioCompressor,
            maximumLessonSizeInBytes: maximumLessonSizeInBytes
        )
    }

    // MARK: - Keeping

    @Test func onlyTheMaskersOutputIsStored() async throws {
        let keptLessonFiles = try await makeKeptLesson().get()
        let storedScreenshot = try #require(keptLessonFiles.fileDataByName[keptLessonFiles.lesson.screenshotFileName])
        #expect(storedScreenshot == maskedScreenshotJPEGData)
        #expect(!keptLessonFiles.fileDataByName.values.contains(unmaskedScreenshotJPEGData),
                "the capture as it came in is never kept")
    }

    @Test func aReplyWithoutAScreenshotCantBeKept() async {
        let keepResult = await SavedLessonKeeper.makeLesson(
            screen: makeLessonScreen(screenshotJPEGData: nil),
            sentences: twoSentencesWithAudio,
            screenshotMasker: { $0 },
            audioCompressor: Self.twoSecondAudioCompressor,
            maximumLessonSizeInBytes: SavedLessonLimits.maximumLessonSizeInBytes
        )
        #expect(throws: SavedLessonKeeper.KeepFailure.noScreenshot) { try keepResult.get() }
        #expect(SavedLessonKeeper.KeepFailure.noScreenshot.explanation.contains("can't be kept"))
    }

    @Test func theMarksCuesAndAudioAreKept() async throws {
        let keptLessonFiles = try await makeKeptLesson().get()
        let lesson = keptLessonFiles.lesson
        #expect(lesson.marks.map(\.spokenCue) == ["click save", "then press cancel"])
        #expect(lesson.marks.map(\.emphasis) == [.normal, .bold])
        #expect(lesson.sentences.map(\.text) == ["First, click Save.", "If it asks, then press Cancel."])
        #expect(lesson.sentences.map(\.durationSeconds) == [2, 2])
        let firstAudioFileName = try #require(lesson.sentences[0].audioFileName)
        #expect(keptLessonFiles.fileDataByName[firstAudioFileName] == Data("first clip".utf8))
        #expect(lesson.hasSound)
        #expect(lesson.sizeInBytes == Int64(keptLessonFiles.fileDataByName.values.reduce(0) { $0 + $1.count }))
    }

    @Test func sentencesWithoutAudioReplayByTheirTextsTiming() async throws {
        let silentSentences = [
            LessonSentenceMaterial(text: "First, click Save.", audioData: nil),
            LessonSentenceMaterial(text: "If it asks, then press Cancel and wait a moment.", audioData: nil),
        ]
        let lesson = try await makeKeptLesson(sentences: silentSentences).get().lesson
        #expect(!lesson.hasSound)
        #expect(lesson.sentences.allSatisfy { $0.audioFileName == nil })
        #expect(lesson.sentences[0].durationSeconds == SavedLessonTextTiming.estimatedSpeechSeconds(for: "First, click Save."))
        #expect(lesson.sentences[1].durationSeconds > lesson.sentences[0].durationSeconds, "longer sentences take longer")
    }

    @Test func aVoiceOffReplysSentencesComeFromItsText() {
        let sentenceMaterials = LessonSentenceMaterial.sentences(
            spokenText: "First, **click** the Save button. Then press Cancel to close it.",
            speechRecording: nil
        )
        #expect(sentenceMaterials.map(\.text) == ["First, click the Save button.", "Then press Cancel to close it."])
        #expect(sentenceMaterials.allSatisfy { $0.audioData == nil })
    }

    @Test func aLessonOverItsCapIsRefused() async {
        let keepResult = await makeKeptLesson(maximumLessonSizeInBytes: 8)
        #expect(throws: SavedLessonKeeper.KeepFailure.tooLarge(maximumSizeInBytes: 8)) { try keepResult.get() }
    }

    @Test func theCapsAreTheStatedOnes() {
        #expect(SavedLessonLimits.maximumLessonSizeInBytes == 12 * 1024 * 1024)
        #expect(SavedLessonLimits.maximumTotalSizeInBytes == 200 * 1024 * 1024)
    }

    // MARK: - The voice's audio, recorded as it played

    @Test func aSpokenReplyKeepsTheAudioMadeForEachSentence() async throws {
        let audioProvider = AudioBytesSpeechSynthesisProvider()
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: audioProvider)
        let streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: CompanionEventBus(),
            streamingSpeechPlayer: streamingSpeechPlayer,
            speechProvider: audioProvider
        )
        let speechRecording = try #require(streamingReplyPresenter.speechRecording)
        streamingReplyPresenter.receive(replyTextDelta: "First, click the Save button. Then press Cancel to close it.")
        streamingReplyPresenter.finish(finalSpokenText: "First, click the Save button. Then press Cancel to close it.")
        for _ in 0..<400 where !speechRecording.isFinished {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(speechRecording.isFinished)
        let sentenceMaterials = LessonSentenceMaterial.sentences(spokenText: "ignored", speechRecording: speechRecording)
        #expect(sentenceMaterials.map(\.text) == ["First, click the Save button.", "Then press Cancel to close it."])
        #expect(sentenceMaterials.map(\.audioData) == [
            Data("audio of First, click the Save button.".utf8),
            Data("audio of Then press Cancel to close it.".utf8),
        ])
    }

    @Test func aVoiceOffReplyHasNoRecording() {
        let streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: CompanionEventBus(),
            streamingSpeechPlayer: StreamingSpeechPlayer(onDeviceFallbackProvider: AudioBytesSpeechSynthesisProvider()),
            speechProvider: nil
        )
        #expect(streamingReplyPresenter.speechRecording == nil)
    }

    @Test func aStoppedReplyKeepsItsWordsButOnlyTheAudioThatPlayed() {
        let speechRecording = ReplySpeechRecording()
        let firstIndex = speechRecording.sentenceQueued("First, click Save.")
        _ = speechRecording.sentenceQueued("Then press Cancel.")
        speechRecording.sentencePlayed(atIndex: firstIndex, preparedSpeech: .audioData(Data("clip".utf8)))
        speechRecording.finish(.saidThrough)
        let sentenceMaterials = LessonSentenceMaterial.sentences(spokenText: "", speechRecording: speechRecording)
        #expect(sentenceMaterials.map(\.audioData) == [Data("clip".utf8), nil])
    }

    @Test func theAppleVoiceLeavesNoAudio() {
        let speechRecording = ReplySpeechRecording()
        let sentenceIndex = speechRecording.sentenceQueued("First, click Save.")
        speechRecording.sentencePlayed(atIndex: sentenceIndex, preparedSpeech: .onDeviceVoiceText("First, click Save."))
        speechRecording.finish(.saidThrough)
        #expect(LessonSentenceMaterial.sentences(spokenText: "", speechRecording: speechRecording).map(\.audioData) == [nil])
    }

    // MARK: - Compact audio

    /// A folder of its own standing in for the system's temporary folder.
    private static func makeIsolatedTemporaryDirectoryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("elfhub-lesson-temp-tests-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func uncompressedAudioIsKeptAsAACWhileChatsAreSaved() async throws {
        let temporaryDirectoryURL = Self.makeIsolatedTemporaryDirectoryURL()
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectoryURL) }
        let waveData = try Self.makeOneSecondToneWAVData()
        let compactAudio = try #require(await SavedLessonAudioCompressor.compactAudio(
            from: waveData,
            mayWriteTemporaryFiles: true,
            temporaryDirectoryURL: temporaryDirectoryURL
        ))
        #expect(compactAudio.fileExtension == "aac")
        #expect(compactAudio.data.count < waveData.count / 3, "AAC is much smaller than the WAV it came from")
        #expect(abs(compactAudio.durationSeconds - 1) < 0.1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: temporaryDirectoryURL.path).isEmpty, "its work folder is gone")
    }

    @Test func theCompactedAACPlaysFromItsBytesForItsWholeLength() async throws {
        let temporaryDirectoryURL = Self.makeIsolatedTemporaryDirectoryURL()
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectoryURL) }
        let compactAudio = try #require(await SavedLessonAudioCompressor.compactAudio(
            from: try Self.makeOneSecondToneWAVData(),
            mayWriteTemporaryFiles: true,
            temporaryDirectoryURL: temporaryDirectoryURL
        ))
        #expect(SavedLessonAudioCompressor.audioFileExtension(guessedFrom: compactAudio.data) == "aac",
                "a raw AAC (ADTS) stream is recognised as AAC, not MP3")
        let fileTypeHint = SavedLessonAudioCompressor.fileTypeHint(forFileExtension: compactAudio.fileExtension)
        #expect(fileTypeHint == "public.aac-audio")
        // Decoded only, never played: no sound, no network.
        let audioPlayer = try AVAudioPlayer(data: compactAudio.data, fileTypeHint: fileTypeHint)
        #expect(abs(audioPlayer.duration - 1) < 0.1)
    }

    @Test func audioSignaturesNameTheirFormat() {
        #expect(SavedLessonAudioCompressor.audioFileExtension(guessedFrom: Data([0xFF, 0xF1, 0x50, 0x80])) == "aac", "ADTS, MPEG-4")
        #expect(SavedLessonAudioCompressor.audioFileExtension(guessedFrom: Data([0xFF, 0xF9, 0x58, 0x60])) == "aac", "ADTS, MPEG-2")
        #expect(SavedLessonAudioCompressor.audioFileExtension(guessedFrom: Data([0xFF, 0xFB, 0x90, 0x64])) == "mp3", "an MP3 frame")
        #expect(SavedLessonAudioCompressor.audioFileExtension(guessedFrom: Data("ID3\u{03}".utf8)) == "mp3")
        #expect(SavedLessonAudioCompressor.fileTypeHint(forFileExtension: "mp3") == "public.mp3")
    }

    @Test func withSaveChatsOffVoiceAudioNeverTouchesTheDisk() async throws {
        let temporaryDirectoryURL = Self.makeIsolatedTemporaryDirectoryURL()
        defer { try? FileManager.default.removeItem(at: temporaryDirectoryURL) }
        let waveData = try Self.makeOneSecondToneWAVData()
        let compactAudio = try #require(await SavedLessonAudioCompressor.compactAudio(
            from: waveData,
            mayWriteTemporaryFiles: false,
            temporaryDirectoryURL: temporaryDirectoryURL
        ))
        #expect(!FileManager.default.fileExists(atPath: temporaryDirectoryURL.path), "nothing was written, not even a work file")
        #expect(compactAudio.data == waveData, "kept in memory as the voice made it, untranscoded")
        #expect(compactAudio.fileExtension == "wav")
        #expect(abs(compactAudio.durationSeconds - 1) < 0.1, "measured in memory")
    }

    @Test func leftoverWorkFoldersAreRemovedAtLaunch() throws {
        let temporaryDirectoryURL = Self.makeIsolatedTemporaryDirectoryURL()
        defer { try? FileManager.default.removeItem(at: temporaryDirectoryURL) }
        let leftoverWorkFolderURL = temporaryDirectoryURL.appendingPathComponent("\(SavedLessonAudioCompressor.workFolderNamePrefix)\(UUID().uuidString)")
        let someoneElsesFolderURL = temporaryDirectoryURL.appendingPathComponent("another-apps-folder")
        try FileManager.default.createDirectory(at: leftoverWorkFolderURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: someoneElsesFolderURL, withIntermediateDirectories: true)

        SavedLessonAudioCompressor.removeLeftoverWorkFolders(in: temporaryDirectoryURL)

        #expect(!FileManager.default.fileExists(atPath: leftoverWorkFolderURL.path))
        #expect(FileManager.default.fileExists(atPath: someoneElsesFolderURL.path), "only ours")
    }

    @Test func keepingWithSaveChatsOffKeepsTheVoicesAudioUntranscoded() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(false)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let waveData = try Self.makeOneSecondToneWAVData()
        let speechRecording = ReplySpeechRecording()
        let sentenceIndex = speechRecording.sentenceQueued("First, click the Save button.")
        speechRecording.sentencePlayed(atIndex: sentenceIndex, preparedSpeech: .audioData(waveData))
        speechRecording.finish(.saidThrough)
        let recordedExchange = completeReplyThatDrew(in: textChatViewModel, screenshotJPEGData: unmaskedScreenshotJPEGData, speechRecording: speechRecording)

        await textChatViewModel.keepLesson(forReplyWithIdentifier: recordedExchange.assistantMessageIdentifier, screenshotMasker: { $0 })

        let keptLesson = try #require(textChatViewModel.activeConversation.messages.last?.keptLesson)
        #expect(keptLesson.sentences.first?.audioFileName == "sentence-1.wav", "no transcoding, so no work file on disk")
        #expect(textChatViewModel.lessonFileData(named: "sentence-1.wav", of: keptLesson) == waveData)
    }

    @Test func audioThatIsntAudioIsLeftOut() async {
        #expect(await SavedLessonAudioCompressor.compactAudio(from: Data("not audio".utf8), mayWriteTemporaryFiles: false) == nil)
    }

    /// A 24 kHz mono 440 Hz tone, the shape of an on-device voice's WAV.
    private static func makeOneSecondToneWAVData() throws -> Data {
        let waveFileURL = FileManager.default.temporaryDirectory.appendingPathComponent("elfhub-lesson-tone-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: waveFileURL) }
        let sampleRate = 24_000.0
        let audioFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        do {
            let waveFile = try AVAudioFile(
                forWriting: waveFileURL,
                settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: sampleRate,
                    AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                ]
            )
            let frameCount = AVAudioFrameCount(sampleRate)
            let toneBuffer = try #require(AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: frameCount))
            toneBuffer.frameLength = frameCount
            let samples = try #require(toneBuffer.floatChannelData?[0])
            for frameIndex in 0..<Int(frameCount) {
                samples[frameIndex] = Float(sin(2 * Double.pi * 440 * Double(frameIndex) / sampleRate) * 0.3)
            }
            try waveFile.write(from: toneBuffer)
        }
        return try Data(contentsOf: waveFileURL)
    }

    // MARK: - Storage beside the chat

    private func makeConversationWithKeptLesson(_ lesson: SavedLesson) -> ChatConversation {
        var conversation = ChatConversation()
        let exchangeIdentifiers = conversation.appendExchange(userText: "where do i save?", inputSource: .spoken)
        conversation.setText("First, click Save.", ofMessageWithIdentifier: exchangeIdentifiers.assistantMessageIdentifier)
        conversation.recordKeptLesson(lesson, assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier)
        return conversation
    }

    @Test func aLessonIsStoredInAFolderBesideItsChat() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let keptLessonFiles = try await makeKeptLesson().get()
        let conversation = makeConversationWithKeptLesson(keptLessonFiles.lesson)
        chatConversationStore.save(conversation)
        #expect(chatConversationStore.saveLessonFiles(keptLessonFiles, conversationIdentifier: conversation.id))

        let lessonFolderURL = isolatedChatStorage.storageDirectoryURL
            .appendingPathComponent("Lessons", isDirectory: true)
            .appendingPathComponent(conversation.id.uuidString, isDirectory: true)
            .appendingPathComponent(keptLessonFiles.lesson.id.uuidString, isDirectory: true)
        let storedScreenshotURL = lessonFolderURL.appendingPathComponent(keptLessonFiles.lesson.screenshotFileName)
        #expect(try Data(contentsOf: storedScreenshotURL) == maskedScreenshotJPEGData)

        let reloadedStore = isolatedChatStorage.makeStore()
        let reloadedLesson = try #require(reloadedStore.conversation(withIdentifier: conversation.id)?.messages.last?.keptLesson)
        // Dates come back to the millisecond.
        #expect(reloadedLesson.id == keptLessonFiles.lesson.id)
        #expect(reloadedLesson.marks == keptLessonFiles.lesson.marks)
        #expect(reloadedLesson.sentences == keptLessonFiles.lesson.sentences)
        #expect(reloadedLesson.sizeInBytes == keptLessonFiles.lesson.sizeInBytes)
        #expect(reloadedStore.lessonFileData(
            named: reloadedLesson.screenshotFileName,
            lessonIdentifier: reloadedLesson.id,
            conversationIdentifier: conversation.id
        ) == maskedScreenshotJPEGData)
    }

    @Test func withSaveChatsOffNothingIsWritten() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(false)
        let keptLessonFiles = try await makeKeptLesson().get()
        let conversation = makeConversationWithKeptLesson(keptLessonFiles.lesson)
        chatConversationStore.save(conversation)
        #expect(chatConversationStore.saveLessonFiles(keptLessonFiles, conversationIdentifier: conversation.id))

        #expect(!FileManager.default.fileExists(atPath: isolatedChatStorage.storageDirectoryURL.path),
                "neither the chat nor its lesson reaches the disk")
        #expect(chatConversationStore.lessonFileData(
            named: keptLessonFiles.lesson.screenshotFileName,
            lessonIdentifier: keptLessonFiles.lesson.id,
            conversationIdentifier: conversation.id
        ) == maskedScreenshotJPEGData, "it replays for the rest of the session")
        #expect(chatConversationStore.lessonStorageSizeInBytes() == keptLessonFiles.lesson.sizeInBytes)
    }

    @Test func turningSaveChatsOnWritesTheSessionsLessons() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(false)
        let keptLessonFiles = try await makeKeptLesson().get()
        let conversation = makeConversationWithKeptLesson(keptLessonFiles.lesson)
        chatConversationStore.save(conversation)
        _ = chatConversationStore.saveLessonFiles(keptLessonFiles, conversationIdentifier: conversation.id)

        chatConversationStore.setSavingChatsEnabled(true)
        let reloadedStore = isolatedChatStorage.makeStore()
        #expect(reloadedStore.lessonFileData(
            named: keptLessonFiles.lesson.screenshotFileName,
            lessonIdentifier: keptLessonFiles.lesson.id,
            conversationIdentifier: conversation.id
        ) == maskedScreenshotJPEGData)
    }

    @Test func deletingTheChatDeletesItsLessons() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let keptLessonFiles = try await makeKeptLesson().get()
        let conversation = makeConversationWithKeptLesson(keptLessonFiles.lesson)
        chatConversationStore.save(conversation)
        _ = chatConversationStore.saveLessonFiles(keptLessonFiles, conversationIdentifier: conversation.id)

        chatConversationStore.deleteConversation(withIdentifier: conversation.id)

        let lessonsOfThisChatURL = isolatedChatStorage.storageDirectoryURL
            .appendingPathComponent("Lessons", isDirectory: true)
            .appendingPathComponent(conversation.id.uuidString, isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: lessonsOfThisChatURL.path))
        #expect(chatConversationStore.lessonStorageSizeInBytes() == 0)
    }

    @Test func deletingAChatKeptOnlyInMemoryForgetsItsLessons() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(false)
        let keptLessonFiles = try await makeKeptLesson().get()
        let conversation = makeConversationWithKeptLesson(keptLessonFiles.lesson)
        chatConversationStore.save(conversation)
        _ = chatConversationStore.saveLessonFiles(keptLessonFiles, conversationIdentifier: conversation.id)

        chatConversationStore.deleteConversation(withIdentifier: conversation.id)
        #expect(chatConversationStore.lessonFileData(
            named: keptLessonFiles.lesson.screenshotFileName,
            lessonIdentifier: keptLessonFiles.lesson.id,
            conversationIdentifier: conversation.id
        ) == nil)
    }

    @Test func deletingAllChatsDeletesEveryLesson() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let keptLessonFiles = try await makeKeptLesson().get()
        let conversation = makeConversationWithKeptLesson(keptLessonFiles.lesson)
        chatConversationStore.save(conversation)
        _ = chatConversationStore.saveLessonFiles(keptLessonFiles, conversationIdentifier: conversation.id)

        chatConversationStore.deleteAllConversations()
        #expect(!FileManager.default.fileExists(atPath: isolatedChatStorage.storageDirectoryURL.appendingPathComponent("Lessons").path))
    }

    @Test func lessonFoldersLeftWithoutTheirChatOrLessonAreRemovedAtLaunch() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let keptLessonFiles = try await makeKeptLesson().get()
        let conversation = makeConversationWithKeptLesson(keptLessonFiles.lesson)
        chatConversationStore.save(conversation)
        _ = chatConversationStore.saveLessonFiles(keptLessonFiles, conversationIdentifier: conversation.id)

        let lessonsRootURL = isolatedChatStorage.storageDirectoryURL.appendingPathComponent("Lessons", isDirectory: true)
        let keptLessonFolderURL = lessonsRootURL
            .appendingPathComponent(conversation.id.uuidString)
            .appendingPathComponent(keptLessonFiles.lesson.id.uuidString)
        let folderOfAChatThatIsGoneURL = lessonsRootURL
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent(UUID().uuidString)
        let folderOfALessonThatIsGoneURL = lessonsRootURL
            .appendingPathComponent(conversation.id.uuidString)
            .appendingPathComponent(UUID().uuidString)
        let folderThatIsntOursURL = lessonsRootURL.appendingPathComponent("Notes")
        for folderURL in [folderOfAChatThatIsGoneURL, folderOfALessonThatIsGoneURL, folderThatIsntOursURL] {
            try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
            try Data([0x01]).write(to: folderURL.appendingPathComponent("screenshot.jpg"))
        }

        isolatedChatStorage.makeStore().removeOrphanedLessonFolders()

        #expect(!FileManager.default.fileExists(atPath: folderOfAChatThatIsGoneURL.deletingLastPathComponent().path))
        #expect(!FileManager.default.fileExists(atPath: folderOfALessonThatIsGoneURL.path))
        #expect(FileManager.default.fileExists(atPath: keptLessonFolderURL.path), "a kept lesson stays")
        #expect(FileManager.default.fileExists(atPath: folderThatIsntOursURL.path), "only our own folders are touched")
    }

    @Test func withSaveChatsOffTheLessonsOfChatsOnDiskStay() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let keptLessonFiles = try await makeKeptLesson().get()
        let conversation = makeConversationWithKeptLesson(keptLessonFiles.lesson)
        chatConversationStore.save(conversation)
        _ = chatConversationStore.saveLessonFiles(keptLessonFiles, conversationIdentifier: conversation.id)
        chatConversationStore.setSavingChatsEnabled(false)

        // Chats aren't loaded with Save chats off, but their files stay until the user deletes them.
        isolatedChatStorage.makeStore().removeOrphanedLessonFolders()

        #expect(isolatedChatStorage.makeStore().lessonFileData(
            named: keptLessonFiles.lesson.screenshotFileName,
            lessonIdentifier: keptLessonFiles.lesson.id,
            conversationIdentifier: conversation.id
        ) == maskedScreenshotJPEGData)
    }

    @Test func removingALessonLeavesTheChat() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let keptLessonFiles = try await makeKeptLesson().get()
        var conversation = makeConversationWithKeptLesson(keptLessonFiles.lesson)
        chatConversationStore.save(conversation)
        _ = chatConversationStore.saveLessonFiles(keptLessonFiles, conversationIdentifier: conversation.id)

        chatConversationStore.deleteLessonFiles(lessonIdentifier: keptLessonFiles.lesson.id, conversationIdentifier: conversation.id)
        conversation.recordKeptLesson(nil, assistantMessageIdentifier: conversation.messages[1].id)
        chatConversationStore.save(conversation)

        #expect(chatConversationStore.lessonStorageSizeInBytes() == 0)
        #expect(chatConversationStore.conversation(withIdentifier: conversation.id)?.messages.count == 2)
    }

    @Test func theTotalCapIsCheckedBeforeKeeping() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let keptLessonFiles = try await makeKeptLesson().get()
        let conversation = makeConversationWithKeptLesson(keptLessonFiles.lesson)
        chatConversationStore.save(conversation)
        _ = chatConversationStore.saveLessonFiles(keptLessonFiles, conversationIdentifier: conversation.id)

        let storedSize = chatConversationStore.lessonStorageSizeInBytes()
        #expect(storedSize == keptLessonFiles.lesson.sizeInBytes)
        #expect(SavedLessonLimits.fitsInTotal(newLessonSizeInBytes: 10, storedLessonsSizeInBytes: storedSize, maximumTotalSizeInBytes: storedSize + 10))
        #expect(!SavedLessonLimits.fitsInTotal(newLessonSizeInBytes: 11, storedLessonsSizeInBytes: storedSize, maximumTotalSizeInBytes: storedSize + 10))
    }

    @Test func aChatSavedBeforeLessonsStillReads() throws {
        let olderMessageJSON = #"{"id":"6F1C1E8A-55D4-4C59-9E6B-0B8C0F8E6A11","role":"assistant","text":"hi","createdAt":"2026-12-01T10:00:00.000Z"}"#
        let decodedMessage = try ChatConversationStore.makeJSONDecoder().decode(StoredChatMessage.self, from: Data(olderMessageJSON.utf8))
        #expect(decodedMessage.keptLesson == nil)
    }

    @Test func onlyTheLessonsOwnFileNamesAreReadFromAChatFile() throws {
        let lesson = makeReplayLesson(withAudio: true)
        let lessonJSON = try #require(String(data: JSONEncoder().encode(lesson), encoding: .utf8))
        #expect(try JSONDecoder().decode(SavedLesson.self, from: Data(lessonJSON.utf8)) == lesson)

        let lessonWithAStrayScreenshotJSON = lessonJSON.replacingOccurrences(of: #""screenshot.jpg""#, with: #""../../Keychains/login.jpg""#)
        #expect(throws: (any Error).self, "a lesson pointing outside its folder isn't read (and is dropped from its reply)") {
            try JSONDecoder().decode(SavedLesson.self, from: Data(lessonWithAStrayScreenshotJSON.utf8))
        }

        let lessonWithAStrayClipJSON = lessonJSON.replacingOccurrences(of: #""sentence-2.m4a""#, with: #""../sentence-2.m4a""#)
        let lessonWithAStrayClip = try JSONDecoder().decode(SavedLesson.self, from: Data(lessonWithAStrayClipJSON.utf8))
        #expect(lessonWithAStrayClip.sentences.map(\.audioFileName) == ["sentence-1.m4a", nil], "that sentence replays silently")

        #expect(SavedLessonFileNames.isAcceptable("screenshot.jpg"))
        #expect(SavedLessonFileNames.isAcceptable("sentence-12.aac"))
        for strayFileName in ["../screenshot.jpg", "sentence-1.aac/../../x", "sentence-.aac", "sentence-1", "Sentence-1.aac", "notes.txt", ""] {
            #expect(!SavedLessonFileNames.isAcceptable(strayFileName), "\(strayFileName)")
        }
    }

    @Test func theStoreReadsNoFileButALessonsOwn() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let keptLessonFiles = try await makeKeptLesson().get()
        let conversation = makeConversationWithKeptLesson(keptLessonFiles.lesson)
        chatConversationStore.save(conversation)
        _ = chatConversationStore.saveLessonFiles(keptLessonFiles, conversationIdentifier: conversation.id)
        #expect(chatConversationStore.lessonFileData(
            named: "../../\(conversation.id.uuidString).json",
            lessonIdentifier: keptLessonFiles.lesson.id,
            conversationIdentifier: conversation.id
        ) == nil, "the chat's own file, reached by climbing out of the lesson folder")
    }

    // MARK: - Never exported

    @Test func anElfExportLeavesLessonsOut() async throws {
        let keptLessonFiles = try await makeKeptLesson().get()
        let conversation = makeConversationWithKeptLesson(keptLessonFiles.lesson)
        let exportedConversation = try #require(ElfExporter.conversationWithOnlyExchanges(of: ElfManager.mainElfIdentifier, from: conversation))
        #expect(exportedConversation.messages.allSatisfy { $0.keptLesson == nil })
    }

    // MARK: - Replay

    private func makeReplayLesson(withAudio: Bool) -> SavedLesson {
        SavedLesson(
            id: UUID(),
            createdAt: Date(),
            displaySizeInPoints: CGSize(width: 1440, height: 900),
            screenshotFileName: "screenshot.jpg",
            pointer: nil,
            marks: makeLessonScreen(screenshotJPEGData: nil).marks + [
                SavedLessonMark(shape: .underline(start: .zero, end: CGPoint(x: 10, y: 0)), label: nil, emphasis: .normal, spokenCue: nil),
            ],
            sentences: [
                SavedLessonSentence(text: "First, click Save.", audioFileName: withAudio ? "sentence-1.m4a" : nil, durationSeconds: 2),
                SavedLessonSentence(text: "If it asks, then press Cancel.", audioFileName: withAudio ? "sentence-2.m4a" : nil, durationSeconds: 4),
            ],
            sizeInBytes: 100
        )
    }

    private func makeReplayPlayer(
        lesson: SavedLesson,
        audioOutput: LessonReplayAudioOutput,
        replayCoordinator: SavedLessonReplayCoordinator = SavedLessonReplayCoordinator()
    ) -> SavedLessonReplayPlayer {
        // Each file's bytes are its own name.
        let lessonFileReader = RecordingLessonFileReader(fileDataByName: Dictionary(
            uniqueKeysWithValues: ([lesson.screenshotFileName] + lesson.sentences.compactMap(\.audioFileName)).map { ($0, Data($0.utf8)) }
        ))
        return SavedLessonReplayPlayer(
            lessonFiles: SavedLessonFiles.load(lesson: lesson, from: lessonFileReader),
            audioOutput: audioOutput,
            replayCoordinator: replayCoordinator,
            ticksAutomatically: false
        )
    }

    @Test func beforePlayingTheLessonShowsEveryMarkWhole() {
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: RecordingLessonReplayAudioOutput())
        #expect(replayPlayer.markDrawProgress(reduceMotion: false) == [1, 1, 1])
    }

    @Test func marksAreDrawnAsTheirSentencesAreSaid() {
        let audioOutput = RecordingLessonReplayAudioOutput()
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: audioOutput)
        replayPlayer.play()
        #expect(replayPlayer.playbackState == .playing)
        #expect(audioOutput.startedClips == [Data("sentence-1.m4a".utf8)], "the first sentence's kept audio plays")
        #expect(replayPlayer.markDrawProgress(reduceMotion: false) == [0, 0, 1], "a mark without a cue is whole from the start")

        replayPlayer.advance(bySeconds: 1)
        #expect(replayPlayer.markDrawProgress(reduceMotion: false) == [0.5, 0, 1])

        replayPlayer.advance(bySeconds: 1)
        audioOutput.finishClip()
        replayPlayer.advance(bySeconds: 1)
        #expect(replayPlayer.currentSentenceIndex == 1)
        #expect(audioOutput.startedClips == [Data("sentence-1.m4a".utf8), Data("sentence-2.m4a".utf8)])
        #expect(replayPlayer.markDrawProgress(reduceMotion: false) == [1, 0.25, 1])

        replayPlayer.advance(bySeconds: 3)
        audioOutput.finishClip()
        #expect(replayPlayer.playbackState == .finished)
        #expect(replayPlayer.markDrawProgress(reduceMotion: false) == [1, 1, 1])
    }

    @Test func pausingHoldsThePenAndTheSound() {
        let audioOutput = RecordingLessonReplayAudioOutput()
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: audioOutput)
        replayPlayer.play()
        replayPlayer.advance(bySeconds: 1)
        replayPlayer.pause()
        #expect(replayPlayer.playbackState == .paused)
        #expect(audioOutput.pauseCount == 1)
        replayPlayer.advance(bySeconds: 5)
        #expect(replayPlayer.markDrawProgress(reduceMotion: false) == [0.5, 0, 1], "nothing moves while paused")
        replayPlayer.play()
        #expect(audioOutput.resumeCount == 1)
        #expect(audioOutput.startedClips.count == 1, "the clip carries on, it isn't started again")
    }

    @Test func stoppingGoesBackToTheStart() {
        let audioOutput = RecordingLessonReplayAudioOutput()
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: audioOutput)
        replayPlayer.play()
        replayPlayer.advance(bySeconds: 3)
        replayPlayer.stop()
        #expect(replayPlayer.playbackState == .notStarted)
        #expect(replayPlayer.currentSentenceIndex == 0)
        #expect(audioOutput.stopCount >= 1)
    }

    @Test func withoutKeptAudioItReplaysSilentlyByTheSentencesTiming() {
        let audioOutput = RecordingLessonReplayAudioOutput()
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: false), audioOutput: audioOutput)
        replayPlayer.play()
        replayPlayer.advance(bySeconds: 3)
        #expect(audioOutput.startedClips.isEmpty)
        #expect(replayPlayer.currentSentenceIndex == 1)
        #expect(replayPlayer.markDrawProgress(reduceMotion: false) == [1, 0.25, 1])
    }

    @Test func reduceMotionShowsEachMarkWholeAsItsSentenceStarts() {
        let audioOutput = RecordingLessonReplayAudioOutput()
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: audioOutput)
        replayPlayer.play()
        #expect(replayPlayer.markDrawProgress(reduceMotion: true) == [1, 0, 1])
        replayPlayer.advance(bySeconds: 2)
        audioOutput.finishClip()
        replayPlayer.advance(bySeconds: 0.5)
        #expect(replayPlayer.markDrawProgress(reduceMotion: true) == [1, 1, 1])
    }

    @Test func theNextSentenceWaitsForItsClipToFinish() {
        let audioOutput = RecordingLessonReplayAudioOutput()
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: audioOutput)
        replayPlayer.play()
        // The clip runs longer than the stored two seconds: its last words aren't cut off.
        replayPlayer.advance(bySeconds: 2.6)
        #expect(replayPlayer.currentSentenceIndex == 0, "the sentence holds while its clip still sounds")
        #expect(audioOutput.startedClips.count == 1)
        #expect(replayPlayer.markDrawProgress(reduceMotion: false) == [1, 0, 1], "the pen has finished its mark meanwhile")
        audioOutput.finishClip()
        #expect(replayPlayer.currentSentenceIndex == 1, "the clip's end moves the replay on at once")
        #expect(audioOutput.startedClips == [Data("sentence-1.m4a".utf8), Data("sentence-2.m4a".utf8)])
        #expect(replayPlayer.secondsIntoSentence == 0)
    }

    @Test func aClipThatEndsEarlyStillWaitsForItsSentencesTime() {
        let audioOutput = RecordingLessonReplayAudioOutput()
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: audioOutput)
        replayPlayer.play()
        replayPlayer.advance(bySeconds: 1.5)
        audioOutput.finishClip()
        #expect(replayPlayer.currentSentenceIndex == 0)
        replayPlayer.advance(bySeconds: 0.5)
        #expect(replayPlayer.currentSentenceIndex == 1)
    }

    @Test func aClipThatCantStartDoesntHoldTheReplay() {
        let audioOutput = RecordingLessonReplayAudioOutput()
        audioOutput.clipsStart = false
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: audioOutput)
        replayPlayer.play()
        replayPlayer.advance(bySeconds: 2)
        #expect(replayPlayer.currentSentenceIndex == 1)
    }

    @Test func aClipThatNeverSaysItFinishedIsLetGoAfterAWhile() {
        let audioOutput = RecordingLessonReplayAudioOutput()
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: audioOutput)
        replayPlayer.play()
        replayPlayer.advance(bySeconds: 2 + SavedLessonReplayPlayer.maximumSecondsToWaitForAClip - 0.1)
        #expect(replayPlayer.currentSentenceIndex == 0)
        replayPlayer.advance(bySeconds: 0.2)
        #expect(replayPlayer.currentSentenceIndex == 1)
    }

    @Test func theNextSentencesClipIsPreparedWhileThisOnePlays() {
        let audioOutput = RecordingLessonReplayAudioOutput()
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: audioOutput)
        replayPlayer.play()
        #expect(audioOutput.preparedClips == [Data("sentence-2.m4a".utf8)], "ready before its sentence comes, not at the switch")
    }

    @Test func eachPlayFromTheStartIsANewRunSoThePenNeverDrawsBackwards() {
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: false), audioOutput: RecordingLessonReplayAudioOutput())
        let posterRunIdentifier = replayPlayer.replayRunIdentifier
        replayPlayer.play()
        let firstRunIdentifier = replayPlayer.replayRunIdentifier
        #expect(firstRunIdentifier != posterRunIdentifier, "the whole marks of the poster aren't wound back to nothing")

        replayPlayer.pause()
        replayPlayer.play()
        #expect(replayPlayer.replayRunIdentifier == firstRunIdentifier, "resuming carries on the same run")

        replayPlayer.stop()
        replayPlayer.play()
        let secondRunIdentifier = replayPlayer.replayRunIdentifier
        #expect(secondRunIdentifier != firstRunIdentifier)

        replayPlayer.advance(bySeconds: 60)
        #expect(replayPlayer.playbackState == .finished)
        replayPlayer.play()
        #expect(replayPlayer.replayRunIdentifier != secondRunIdentifier, "playing again after the end is a new run too")
    }

    @Test func eachClipIsPlayedWithTheTypeItsFileNameSays() {
        let audioOutput = RecordingLessonReplayAudioOutput()
        let lesson = SavedLesson(
            id: UUID(),
            createdAt: Date(),
            displaySizeInPoints: CGSize(width: 1440, height: 900),
            screenshotFileName: "screenshot.jpg",
            pointer: nil,
            marks: [],
            sentences: [
                SavedLessonSentence(text: "First, click Save.", audioFileName: "sentence-1.aac", durationSeconds: 1),
                SavedLessonSentence(text: "Then press Cancel.", audioFileName: "sentence-2.mp3", durationSeconds: 1),
            ],
            sizeInBytes: 100
        )
        let replayPlayer = makeReplayPlayer(lesson: lesson, audioOutput: audioOutput)
        replayPlayer.play()
        audioOutput.finishClip()
        replayPlayer.advance(bySeconds: 1)
        #expect(audioOutput.startedFileTypeHints == ["public.aac-audio", "public.mp3"])
    }

    @Test func aMarkWhoseWordsWerentSaidIsWholeFromTheStart() {
        var lesson = makeReplayLesson(withAudio: false)
        lesson = SavedLesson(
            id: lesson.id,
            createdAt: lesson.createdAt,
            displaySizeInPoints: lesson.displaySizeInPoints,
            screenshotFileName: lesson.screenshotFileName,
            pointer: nil,
            marks: lesson.marks + [
                SavedLessonMark(shape: .circle(center: CGPoint(x: 5, y: 5), radius: 3), label: nil, emphasis: .normal, spokenCue: "words never said"),
            ],
            sentences: lesson.sentences,
            sizeInBytes: lesson.sizeInBytes
        )
        let replayPlayer = makeReplayPlayer(lesson: lesson, audioOutput: RecordingLessonReplayAudioOutput())
        replayPlayer.play()
        #expect(replayPlayer.markDrawProgress(reduceMotion: false) == [0, 0, 1, 1], "it doesn't wait for words that never come")
    }

    @Test func aRepeatedSentenceIsItsOwnSentenceInTheReplay() {
        let lesson = SavedLesson(
            id: UUID(),
            createdAt: Date(),
            displaySizeInPoints: CGSize(width: 1440, height: 900),
            screenshotFileName: "screenshot.jpg",
            pointer: nil,
            marks: [
                SavedLessonMark(shape: .circle(center: CGPoint(x: 5, y: 5), radius: 3), label: nil, emphasis: .normal, spokenCue: "click save"),
                SavedLessonMark(shape: .circle(center: CGPoint(x: 9, y: 9), radius: 3), label: nil, emphasis: .normal, spokenCue: "then cancel"),
            ],
            sentences: [
                SavedLessonSentence(text: "Click Save.", audioFileName: nil, durationSeconds: 2),
                SavedLessonSentence(text: "Click Save.", audioFileName: nil, durationSeconds: 2),
                SavedLessonSentence(text: "Then Cancel.", audioFileName: nil, durationSeconds: 2),
            ],
            sizeInBytes: 10
        )
        // Halfway through the repeat: the first mark was finished as the repeat began.
        #expect(SavedLessonReplayTimeline.markDrawProgress(lesson: lesson, sentenceIndex: 1, secondsIntoSentence: 1, reduceMotion: false) == [1, 0])
        #expect(SavedLessonReplayTimeline.markDrawProgress(lesson: lesson, sentenceIndex: 2, secondsIntoSentence: 1, reduceMotion: false) == [1, 0.5])
    }

    @Test func liveSpeechStillTreatsARepeatedSentenceAsTheSameOne() {
        var screenMarkTimeline = ScreenMarkTimeline()
        screenMarkTimeline.replySpeechOpened()
        screenMarkTimeline.sentenceSpoken("Click Save.", spokenFraction: 0.2, reduceMotion: false)
        screenMarkTimeline.marksPlaced([(markIdentifier: "save", spokenCue: "click save")], reduceMotion: false)
        screenMarkTimeline.sentenceSpoken("Click Save.", spokenFraction: 0.4, reduceMotion: false)
        #expect(screenMarkTimeline.drawProgress(ofMarkIdentifier: "save") == 0.4, "the voice's progress through the same sentence")

        var replayTimeline = ScreenMarkTimeline()
        replayTimeline.replySpeechOpened()
        replayTimeline.sentenceSpoken("Click Save.", spokenFraction: 0.2, reduceMotion: false, startsNewSentence: true)
        replayTimeline.marksPlaced([(markIdentifier: "save", spokenCue: "click save")], reduceMotion: false)
        replayTimeline.sentenceSpoken("Click Save.", spokenFraction: 0, reduceMotion: false, startsNewSentence: true)
        #expect(replayTimeline.drawProgress(ofMarkIdentifier: "save") == 1, "a new sentence finishes the one before")
    }

    @Test func aLongPauseInTheClockIsTakenAsOneShortStep() {
        #expect(SavedLessonReplayPlayer.clampedTickSeconds(0.033) == 0.033)
        #expect(SavedLessonReplayPlayer.clampedTickSeconds(10) == SavedLessonReplayPlayer.maximumSecondsPerTick,
                "a stalled clock doesn't skip sentences, starting and stopping their clips")
        #expect(SavedLessonReplayPlayer.maximumSecondsPerTick <= 0.25)
    }

    @Test func labelsAndNotesStayReadableAtTheCardsScale() {
        // A 1440-point display in a 360-point picture: a quarter size.
        let quarterScaleTextScale = SavedLessonReplayCard.markTextScale(compositionScale: 0.25)
        #expect(abs(DS.Typography.labelSize * quarterScaleTextScale * 0.25 - DS.Typography.nanoSize) < 0.001,
                "a label shows at the smallest size the app sets, not at 3 points")
        #expect(SavedLessonReplayCard.markTextScale(compositionScale: 1) == 1, "never smaller than drawn live")
        #expect(SavedLessonReplayCard.markTextScale(compositionScale: 0) == 1)
    }

    // MARK: - One replay at a time

    @Test func startingOneReplayStopsAnother() {
        let replayCoordinator = SavedLessonReplayCoordinator()
        let firstAudioOutput = RecordingLessonReplayAudioOutput()
        let secondAudioOutput = RecordingLessonReplayAudioOutput()
        let firstReplayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: firstAudioOutput, replayCoordinator: replayCoordinator)
        let secondReplayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: secondAudioOutput, replayCoordinator: replayCoordinator)
        firstReplayPlayer.play()
        #expect(replayCoordinator.activeReplayPlayer === firstReplayPlayer)

        secondReplayPlayer.play()
        #expect(firstReplayPlayer.playbackState == .notStarted, "the first lesson stops")
        #expect(firstAudioOutput.stopCount >= 1, "and its sound with it")
        #expect(secondReplayPlayer.playbackState == .playing)
        #expect(replayCoordinator.activeReplayPlayer === secondReplayPlayer)
    }

    @Test func resumingAPausedReplayStopsTheOneThatStartedSince() {
        let replayCoordinator = SavedLessonReplayCoordinator()
        let firstReplayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: RecordingLessonReplayAudioOutput(), replayCoordinator: replayCoordinator)
        let secondReplayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: RecordingLessonReplayAudioOutput(), replayCoordinator: replayCoordinator)
        firstReplayPlayer.play()
        firstReplayPlayer.pause()
        secondReplayPlayer.play()
        #expect(firstReplayPlayer.playbackState == .notStarted)
        firstReplayPlayer.play()
        #expect(secondReplayPlayer.playbackState == .notStarted)
        #expect(firstReplayPlayer.playbackState == .playing)
    }

    @Test func liveSpeechPushToTalkOrAHiddenWindowStopTheReplay() {
        let replayCoordinator = SavedLessonReplayCoordinator()
        let audioOutput = RecordingLessonReplayAudioOutput()
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: audioOutput, replayCoordinator: replayCoordinator)
        replayPlayer.play()
        replayCoordinator.stopActiveReplay()
        #expect(replayPlayer.playbackState == .notStarted)
        #expect(audioOutput.stopCount >= 1)
        #expect(replayCoordinator.activeReplayPlayer == nil)
    }

    // MARK: - A replay is reply speech to hands-free

    @Test func aPlayingReplayIsReplySpeechToHandsFree() {
        let replayCoordinator = SavedLessonReplayCoordinator()
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: RecordingLessonReplayAudioOutput(), replayCoordinator: replayCoordinator)
        #expect(!CompanionManager.isReplySpeechPlaying(isLiveVoiceSpeaking: false, lessonReplayCoordinator: replayCoordinator))
        replayPlayer.play()
        // The echo threshold applies while a lesson's voice plays, as for a live reply.
        #expect(CompanionManager.isReplySpeechPlaying(isLiveVoiceSpeaking: false, lessonReplayCoordinator: replayCoordinator))
        replayPlayer.pause()
        #expect(!CompanionManager.isReplySpeechPlaying(isLiveVoiceSpeaking: false, lessonReplayCoordinator: replayCoordinator))
        #expect(CompanionManager.isReplySpeechPlaying(isLiveVoiceSpeaking: true, lessonReplayCoordinator: replayCoordinator))
    }

    @Test func aHandsFreeSentenceStopsAReplayLikeTheLiveVoice() {
        let replayCoordinator = SavedLessonReplayCoordinator()
        let audioOutput = RecordingLessonReplayAudioOutput()
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: audioOutput, replayCoordinator: replayCoordinator)
        replayPlayer.play()
        var liveVoiceStopCount = 0
        let wasLiveVoiceSpeaking = CompanionManager.stopReplySpeechForHandsFreeSpeech(
            stopLiveVoice: { liveVoiceStopCount += 1; return false },
            lessonReplayCoordinator: replayCoordinator
        )
        #expect(!wasLiveVoiceSpeaking)
        #expect(liveVoiceStopCount == 1)
        #expect(replayPlayer.playbackState == .notStarted)
        #expect(audioOutput.stopCount >= 1)
    }

    @Test func aReplayStartingOrEndingCountsAsTheElfSpeaking() {
        let replayCoordinator = SavedLessonReplayCoordinator()
        var elfSpokeCount = 0
        replayCoordinator.onReplayVoiceStartedOrEnded = { elfSpokeCount += 1 }
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: true), audioOutput: RecordingLessonReplayAudioOutput(), replayCoordinator: replayCoordinator)
        replayPlayer.play()
        #expect(elfSpokeCount == 1)
        replayPlayer.stop()
        #expect(elfSpokeCount == 2)
    }

    @Test func aReplayThatEndsIsNoLongerTheActiveOne() {
        let replayCoordinator = SavedLessonReplayCoordinator()
        let audioOutput = RecordingLessonReplayAudioOutput()
        let replayPlayer = makeReplayPlayer(lesson: makeReplayLesson(withAudio: false), audioOutput: audioOutput, replayCoordinator: replayCoordinator)
        replayPlayer.play()
        replayPlayer.advance(bySeconds: 60)
        #expect(replayPlayer.playbackState == .finished)
        #expect(replayCoordinator.activeReplayPlayer == nil)
    }

    /// Replay is built only from what was stored: the lesson's files are
    /// read once, by their own names, and the sound played is only their bytes.
    @Test func aWholeReplayReadsOnlyTheLessonsOwnFilesAndPlaysOnlyTheirBytes() {
        let lesson = makeReplayLesson(withAudio: true)
        let firstClipData = Data([0x01, 0x02, 0x03])
        let secondClipData = Data([0x04, 0x05, 0x06])
        let lessonFileReader = RecordingLessonFileReader(fileDataByName: [
            "screenshot.jpg": maskedScreenshotJPEGData,
            "sentence-1.m4a": firstClipData,
            "sentence-2.m4a": secondClipData,
            "someone-elses-file.m4a": Data([0x09]),
        ])
        let lessonFiles = SavedLessonFiles.load(lesson: lesson, from: lessonFileReader)
        #expect(lessonFiles.screenshotJPEGData == maskedScreenshotJPEGData)
        #expect(lessonFileReader.requestedFileNames.sorted() == ["screenshot.jpg", "sentence-1.m4a", "sentence-2.m4a"],
                "each of the lesson's own files, once, and nothing else")

        let audioOutput = RecordingLessonReplayAudioOutput()
        let replayPlayer = SavedLessonReplayPlayer(
            lessonFiles: lessonFiles,
            audioOutput: audioOutput,
            replayCoordinator: SavedLessonReplayCoordinator(),
            ticksAutomatically: false
        )
        replayPlayer.play()
        replayPlayer.advance(bySeconds: 2)
        audioOutput.finishClip()
        replayPlayer.advance(bySeconds: 4)
        audioOutput.finishClip()
        #expect(replayPlayer.playbackState == .finished)

        #expect(lessonFileReader.requestedFileNames.count == 3, "playing reads nothing more")
        #expect(audioOutput.startedClips == [firstClipData, secondClipData], "only the kept bytes are played")
        #expect(audioOutput.preparedClips.allSatisfy { [firstClipData, secondClipData].contains($0) })
    }

    /// A second check beside the types: the replay's code names no model,
    /// voice or network at all.
    @Test func replayCodeReachesNoModelVoiceOrNetwork() throws {
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let forbiddenNames = [
            "URLSession", "URLRequest", "LanguageModelProvider", "SpeechSynthesisProvider", "prepareSpeech",
            "CompanionManager", "ProviderConfigurationStore", "StreamingSpeechPlayer", "AVSpeechSynthesizer",
        ]
        for replaySourceFileName in ["SavedLessonReplay.swift", "SavedLessonViews.swift"] {
            let sourceText = try String(
                contentsOf: repositoryRootURL.appendingPathComponent("elfhub").appendingPathComponent(replaySourceFileName),
                encoding: .utf8
            )
            for forbiddenName in forbiddenNames {
                #expect(!sourceText.contains(forbiddenName), "\(replaySourceFileName) mentions \(forbiddenName)")
            }
        }
    }

    // MARK: - From the turn

    @Test func theLessonScreenIsTheGuidanceScreenshotWithDisplayLocalMarks() {
        let displayFrame = CGRect(x: 1440, y: 0, width: 1440, height: 900)
        var placedAnnotation = PlacedAnnotation(
            shape: .circle(center: CGPoint(x: 1540, y: 100), radius: 20),
            label: "save",
            displayFrame: displayFrame
        )
        placedAnnotation.spokenCue = "click save"
        placedAnnotation.emphasis = .dashed
        let otherDisplayAnnotation = PlacedAnnotation(
            shape: .circle(center: CGPoint(x: 10, y: 10), radius: 20),
            label: nil,
            displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        let lessonScreen = ReplyLessonScreen.make(
            placedPointer: nil,
            placedAnnotations: [placedAnnotation, otherDisplayAnnotation],
            guidanceScreenshotJPEGData: maskedScreenshotJPEGData,
            guidanceDisplayFrame: displayFrame
        )
        #expect(lessonScreen?.screenshotJPEGData == maskedScreenshotJPEGData)
        #expect(lessonScreen?.marks == [
            SavedLessonMark(shape: .circle(center: CGPoint(x: 100, y: 100), radius: 20), label: "save", emphasis: .dashed, spokenCue: "click save"),
        ])
        #expect(ReplyLessonScreen.make(placedPointer: nil, placedAnnotations: [], guidanceScreenshotJPEGData: maskedScreenshotJPEGData, guidanceDisplayFrame: displayFrame) == nil,
                "a reply that drew nothing has no lesson")
    }

    // MARK: - Keep as lesson, from the chat

    private func completeReplyThatDrew(
        in textChatViewModel: TextChatViewModel,
        screenshotJPEGData: Data?,
        speechRecording: ReplySpeechRecording? = nil,
        drewMarks: Bool = true
    ) -> TextChatViewModel.RecordedExchange {
        let recordedExchange = textChatViewModel.beginExchange(userText: "where do i save?", inputSource: .typed)
        var turnResult = CompanionTurnPipeline.TurnResult(
            spokenText: "First, click the Save button. If it asks, then press Cancel.",
            consentCardIsPending: false,
            originalScreenshotJPEGData: nil,
            shownUserInk: nil,
            shownScreenGuidance: nil,
            shownNotepad: nil
        )
        turnResult.lessonScreen = drewMarks ? makeLessonScreen(screenshotJPEGData: screenshotJPEGData) : nil
        turnResult.replySpeechRecording = speechRecording
        textChatViewModel.completeExchange(recordedExchange, with: turnResult)
        return recordedExchange
    }

    @Test func aReplyThatDrewCanBeKeptAsALessonAndRemoved() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let recordedExchange = completeReplyThatDrew(in: textChatViewModel, screenshotJPEGData: unmaskedScreenshotJPEGData)
        let replyIdentifier = recordedExchange.assistantMessageIdentifier
        #expect(textChatViewModel.lessonOffer(forReplyWithIdentifier: replyIdentifier) == .available)

        let maskedScreenshotJPEGData = self.maskedScreenshotJPEGData
        await textChatViewModel.keepLesson(
            forReplyWithIdentifier: replyIdentifier,
            screenshotMasker: { _ in maskedScreenshotJPEGData },
            audioCompressor: Self.twoSecondAudioCompressor
        )
        let keptLesson = try #require(textChatViewModel.activeConversation.messages.last?.keptLesson)
        #expect(keptLesson.sentences.map(\.text) == ["First, click the Save button.", "If it asks, then press Cancel."])
        #expect(textChatViewModel.lessonFileData(named: keptLesson.screenshotFileName, of: keptLesson) == maskedScreenshotJPEGData)
        #expect(chatConversationStore.conversation(withIdentifier: recordedExchange.conversationIdentifier)?.messages.last?.keptLesson == keptLesson,
                "the chat is saved with its lesson")
        #expect(textChatViewModel.lessonOffer(forReplyWithIdentifier: replyIdentifier) == .none, "kept once")

        textChatViewModel.removeLesson(forReplyWithIdentifier: replyIdentifier)
        #expect(textChatViewModel.activeConversation.messages.last?.keptLesson == nil)
        #expect(chatConversationStore.lessonStorageSizeInBytes() == 0)
    }

    @Test func aReplyStillSpeakingIsKeptOnceItFinishes() async {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: isolatedChatStorage.makeStore())
        let speechRecording = ReplySpeechRecording()
        _ = speechRecording.sentenceQueued("First, click Save.")
        let recordedExchange = completeReplyThatDrew(
            in: textChatViewModel,
            screenshotJPEGData: unmaskedScreenshotJPEGData,
            speechRecording: speechRecording
        )
        #expect(textChatViewModel.lessonOffer(forReplyWithIdentifier: recordedExchange.assistantMessageIdentifier) == .waitingForSpeech)
        speechRecording.finish(.saidThrough)
        #expect(textChatViewModel.lessonOffer(forReplyWithIdentifier: recordedExchange.assistantMessageIdentifier) == .available)
    }

    @Test func aReplyThatDrewNothingOffersNoLesson() {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: isolatedChatStorage.makeStore())
        let recordedExchange = completeReplyThatDrew(in: textChatViewModel, screenshotJPEGData: unmaskedScreenshotJPEGData, drewMarks: false)
        #expect(textChatViewModel.lessonOffer(forReplyWithIdentifier: recordedExchange.assistantMessageIdentifier) == .none)
    }

    @Test func marksWithoutAScreenshotSayALessonCantBeKept() async {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: isolatedChatStorage.makeStore())
        let recordedExchange = completeReplyThatDrew(in: textChatViewModel, screenshotJPEGData: nil)
        let replyIdentifier = recordedExchange.assistantMessageIdentifier
        await textChatViewModel.keepLesson(forReplyWithIdentifier: replyIdentifier, screenshotMasker: { $0 }, audioCompressor: Self.twoSecondAudioCompressor)
        #expect(textChatViewModel.activeConversation.messages.last?.keptLesson == nil)
        #expect(textChatViewModel.lessonNotice(forReplyWithIdentifier: replyIdentifier) == SavedLessonKeeper.KeepFailure.noScreenshot.explanation)
    }

    @Test func deletingAllChatsLetsGoOfHeldLessonsAndStartsANewChat() {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let recordedExchange = completeReplyThatDrew(in: textChatViewModel, screenshotJPEGData: unmaskedScreenshotJPEGData)

        textChatViewModel.deleteAllConversations()

        #expect(chatConversationStore.conversations.isEmpty)
        #expect(textChatViewModel.lessonOffer(forReplyWithIdentifier: recordedExchange.assistantMessageIdentifier) == .none)
        #expect(textChatViewModel.activeConversation.id != recordedExchange.conversationIdentifier, "the deleted chat isn't left on screen")
        #expect(textChatViewModel.activeConversation.messages.isEmpty)
    }

    @Test func keepingALessonOfADeletedChatDoesNothingAndSaysSo() async {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let recordedExchange = completeReplyThatDrew(in: textChatViewModel, screenshotJPEGData: unmaskedScreenshotJPEGData)
        let replyIdentifier = recordedExchange.assistantMessageIdentifier
        // Deleted behind the chat's back, while its reply is still on screen.
        chatConversationStore.deleteAllConversations()

        await textChatViewModel.keepLesson(
            forReplyWithIdentifier: replyIdentifier,
            screenshotMasker: { $0 },
            audioCompressor: Self.twoSecondAudioCompressor
        )

        #expect(chatConversationStore.conversations.isEmpty, "the deleted chat doesn't come back")
        #expect(chatConversationStore.lessonStorageSizeInBytes() == 0)
        #expect(!FileManager.default.fileExists(atPath: isolatedChatStorage.storageDirectoryURL.appendingPathComponent("Lessons").path))
        #expect(textChatViewModel.lessonNotice(forReplyWithIdentifier: replyIdentifier) == SavedLessonKeeper.KeepFailure.chatDeleted.explanation)
        #expect(textChatViewModel.lessonOffer(forReplyWithIdentifier: replyIdentifier) == .none)
    }

    @Test func twoKeepsAtOnceCantBothPassTheTotalCap() async throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let firstReplyIdentifier = completeReplyThatDrew(in: textChatViewModel, screenshotJPEGData: unmaskedScreenshotJPEGData).assistantMessageIdentifier
        let secondReplyIdentifier = completeReplyThatDrew(in: textChatViewModel, screenshotJPEGData: unmaskedScreenshotJPEGData).assistantMessageIdentifier
        let maskedScreenshotJPEGData = self.maskedScreenshotJPEGData
        // Each lesson is only its screenshot here; the total cap fits one.
        let totalCapForOneLesson = Int64(maskedScreenshotJPEGData.count) + 1
        var keepTasks: [Task<Void, Never>] = []
        for replyIdentifier in [firstReplyIdentifier, secondReplyIdentifier] {
            keepTasks.append(Task {
                await textChatViewModel.keepLesson(
                    forReplyWithIdentifier: replyIdentifier,
                    screenshotMasker: { _ in
                        // Both keeps are under way before either stores its files.
                        await Task.yield()
                        return maskedScreenshotJPEGData
                    },
                    audioCompressor: Self.twoSecondAudioCompressor,
                    maximumTotalSizeInBytes: totalCapForOneLesson
                )
            })
        }
        for keepTask in keepTasks { await keepTask.value }

        let keptLessonCount = textChatViewModel.activeConversation.messages.filter { $0.keptLesson != nil }.count
        #expect(keptLessonCount == 1)
        #expect(chatConversationStore.lessonStorageSizeInBytes() <= totalCapForOneLesson)
        let refusedNotice = SavedLessonKeeper.KeepFailure.noRoomLeft(maximumTotalSizeInBytes: totalCapForOneLesson).explanation
        #expect([firstReplyIdentifier, secondReplyIdentifier].compactMap { textChatViewModel.lessonNotice(forReplyWithIdentifier: $0) } == [refusedNotice])
    }

    @Test func onlyTheLastFewRepliesHoldTheirMaterial() {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: isolatedChatStorage.makeStore())
        let recordedExchanges = (0...TextChatViewModel.maximumRepliesHoldingLessonMaterial).map { _ in
            completeReplyThatDrew(in: textChatViewModel, screenshotJPEGData: unmaskedScreenshotJPEGData)
        }
        #expect(textChatViewModel.lessonOffer(forReplyWithIdentifier: recordedExchanges[0].assistantMessageIdentifier) == .none,
                "the oldest reply's screenshot and audio were let go")
        #expect(textChatViewModel.lessonOffer(forReplyWithIdentifier: recordedExchanges.last!.assistantMessageIdentifier) == .available)
    }
}
