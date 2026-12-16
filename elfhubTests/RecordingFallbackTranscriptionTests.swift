//
//  RecordingFallbackTranscriptionTests.swift
//  elfhubTests
//
//  A take's recording as a fallback: kept while the stream runs, and
//  transcribed by the same service's file endpoint when the stream fails,
//  can't start, or answers nothing to clearly audible speech. Also
//  ElevenLabs' batch request (scribe_v3), used for that and for Dictate
//  takes when the user picks it.
//

import AVFoundation
import os
import Foundation
import Testing
@testable import elfhub

struct RecordingFallbackTranscriptionTests {

    // MARK: The recording

    private func pcm16Audio(seconds: Double, amplitude: Double) -> Data {
        let sampleCount = Int(seconds * Double(TakeRecording.sampleRate))
        var audioData = Data(capacity: sampleCount * 2)
        for sampleIndex in 0..<sampleCount {
            let sampleValue = amplitude * sin(Double(sampleIndex) * 2 * .pi * 220 / Double(TakeRecording.sampleRate))
            var littleEndianSample = Int16(sampleValue * Double(Int16.max)).littleEndian
            withUnsafeBytes(of: &littleEndianSample) { audioData.append(contentsOf: $0) }
        }
        return audioData
    }

    @Test func theRecordingCountsOnlyAudibleSeconds() {
        var recording = TakeRecording()
        recording.append(pcm16Audio(seconds: 1.0, amplitude: 0))
        recording.append(pcm16Audio(seconds: 2.5, amplitude: 0.3))
        #expect(abs(recording.durationSeconds - 3.5) < 0.01)
        #expect(abs(recording.audibleSeconds - 2.5) < 0.11)
    }

    @Test func aVeryLongTakeIsNotKept() {
        var recording = TakeRecording(maximumSeconds: 2)
        recording.append(pcm16Audio(seconds: 1.5, amplitude: 0.3))
        #expect(!recording.isTooLongToKeep)
        recording.append(pcm16Audio(seconds: 1.0, amplitude: 0.3))
        #expect(recording.isTooLongToKeep)
        #expect(recording.pcm16AudioData.isEmpty, "the audio is let go")
    }

    @Test func theRecordingIsUsedOnlyWhenTheStreamLetTheSpeechDown() {
        var shortRecording = TakeRecording()
        shortRecording.append(pcm16Audio(seconds: 0.3, amplitude: 0.3))
        var speechRecording = TakeRecording()
        speechRecording.append(pcm16Audio(seconds: 3, amplitude: 0.3))
        var silentRecording = TakeRecording()
        silentRecording.append(pcm16Audio(seconds: 3, amplitude: 0))

        #expect(RecordingFallbackDecision.shouldTranscribeRecording(after: .streamFailed, recording: speechRecording))
        #expect(!RecordingFallbackDecision.shouldTranscribeRecording(after: .streamFailed, recording: silentRecording))
        #expect(RecordingFallbackDecision.shouldTranscribeRecording(after: .answeredNothing, recording: speechRecording))
        #expect(!RecordingFallbackDecision.shouldTranscribeRecording(after: .answeredNothing, recording: shortRecording),
                "an empty answer to a short sound is believed")
    }

    // MARK: The session

    @Test func aStreamThatFailsIsTranscribedFromTheRecordingAtKeyUp() async throws {
        let harness = FallbackHarness(recordingTranscript: "from the recording")
        let session = await harness.start()
        harness.feedAudibleSpeech(into: session, seconds: 3)
        harness.innerSession.failStream()
        session.requestFinalTranscript()
        #expect(await harness.waitForFinalTranscript() == "from the recording")
        #expect(harness.recordingTranscriptionCount == 1)
        #expect(harness.innerSession.wasAskedForFinalTranscript == false, "a failed stream isn't asked")
    }

    @Test func anEmptyAnswerToAudibleSpeechIsTranscribedAgain() async throws {
        let harness = FallbackHarness(recordingTranscript: "the words")
        let session = await harness.start()
        harness.feedAudibleSpeech(into: session, seconds: 3)
        session.requestFinalTranscript()
        harness.innerSession.answer("")
        #expect(await harness.waitForFinalTranscript() == "the words")
    }

    @Test func aStreamThatAnswersIsUsedAsItIs() async throws {
        let harness = FallbackHarness(recordingTranscript: "never used")
        let session = await harness.start()
        harness.feedAudibleSpeech(into: session, seconds: 3)
        session.requestFinalTranscript()
        harness.innerSession.answer("the stream's words")
        #expect(await harness.waitForFinalTranscript() == "the stream's words")
        #expect(harness.recordingTranscriptionCount == 0)
    }

    @Test func aStreamThatCantStartStillGetsTheTakeTranscribed() async throws {
        let harness = FallbackHarness(recordingTranscript: "transcribed anyway", streamFailsToStart: true)
        let session = await harness.start()
        harness.feedAudibleSpeech(into: session, seconds: 3)
        session.requestFinalTranscript()
        #expect(await harness.waitForFinalTranscript() == "transcribed anyway")
    }

    @Test func aRecordingOnlyTakeNeverOpensAStream() async throws {
        let harness = FallbackHarness(recordingTranscript: "batch words", startsStream: false)
        let session = await harness.start()
        harness.feedAudibleSpeech(into: session, seconds: 1)
        session.requestFinalTranscript()
        #expect(await harness.waitForFinalTranscript() == "batch words")
        #expect(harness.streamStartCount == 0)
    }

    @Test func aShortRecordingOnlyTakeIsTranscribed() async throws {
        let harness = FallbackHarness(recordingTranscript: "short words", startsStream: false)
        let session = await harness.start()
        harness.feedAudibleSpeech(into: session, seconds: 0.3)
        session.requestFinalTranscript()
        #expect(await harness.waitForFinalTranscript() == "short words")
        #expect(harness.recordingTranscriptionCount == 1)
        #expect(harness.streamStartCount == 0)
    }

    @Test func aQuietRecordingOnlyTakeIsTranscribed() async throws {
        let harness = FallbackHarness(recordingTranscript: "quiet words", startsStream: false)
        let session = await harness.start()
        // A sine of this amplitude has a root mean square of about 0.005:
        // under the stream's "audible" bar, over the batch silence gate.
        harness.feedAudibleSpeech(into: session, seconds: 2, amplitude: 0.005 * 2.0.squareRoot())
        session.requestFinalTranscript()
        #expect(await harness.waitForFinalTranscript() == "quiet words")
        #expect(harness.recordingTranscriptionCount == 1)
    }

    @Test func aRecordingOnlyTakeThatIsTooLongToKeepIsNotSent() {
        var longRecording = TakeRecording(maximumSeconds: 1)
        longRecording.append(pcm16Audio(seconds: 2, amplitude: 0.3))
        #expect(!RecordingFallbackDecision.shouldTranscribeRecording(after: .noStream, recording: longRecording))
    }

    @Test func aTakeOverTheCapSaysItWasTooLong() async throws {
        let tooLongMessage = "That take was too long to keep (over 10 minutes)."

        let recordingOnlyHarness = FallbackHarness(recordingTranscript: "never sent", startsStream: false, maximumRecordingSeconds: 1)
        let recordingOnlySession = await recordingOnlyHarness.start()
        recordingOnlyHarness.feedAudibleSpeech(into: recordingOnlySession, seconds: 2)
        recordingOnlySession.requestFinalTranscript()
        #expect(await recordingOnlyHarness.waitForReportedError() == tooLongMessage)
        #expect(recordingOnlyHarness.recordingTranscriptionCount == 0)

        let streamFailedHarness = FallbackHarness(recordingTranscript: "never sent", maximumRecordingSeconds: 1)
        let streamFailedSession = await streamFailedHarness.start()
        streamFailedHarness.feedAudibleSpeech(into: streamFailedSession, seconds: 2)
        streamFailedHarness.innerSession.failStream()
        #expect(await streamFailedHarness.waitForReportedError() == tooLongMessage)

        let streamFailedAtKeyUpHarness = FallbackHarness(recordingTranscript: "never sent", maximumRecordingSeconds: 1)
        let streamFailedAtKeyUpSession = await streamFailedAtKeyUpHarness.start()
        streamFailedAtKeyUpHarness.feedAudibleSpeech(into: streamFailedAtKeyUpSession, seconds: 0.5)
        streamFailedAtKeyUpHarness.innerSession.failStream()
        streamFailedAtKeyUpHarness.feedAudibleSpeech(into: streamFailedAtKeyUpSession, seconds: 1.5)
        streamFailedAtKeyUpSession.requestFinalTranscript()
        #expect(await streamFailedAtKeyUpHarness.waitForReportedError() == tooLongMessage)
    }

    @Test func aChatTakeWithAnUploadModelStopsKeepingAudioAtTheCap() async throws {
        let reportedErrors = ReportedErrors()
        let uploadSession = OpenAIAudioTranscriptionSession(
            transcriptionsEndpointURL: URL(string: "http://localhost:1/v1/audio/transcriptions")!,
            apiKey: nil,
            modelName: "test-model",
            keyterms: [],
            languageCode: nil,
            maximumRecordingSeconds: 1,
            onTranscriptUpdate: { _ in },
            onFinalTranscriptReady: { _ in },
            onError: { error in reportedErrors.record(error.localizedDescription) }
        )
        let audioFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let frameCount = AVAudioFrameCount(2 * 16_000)
        let audioBuffer = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: frameCount)!
        audioBuffer.frameLength = frameCount
        let samples = audioBuffer.floatChannelData![0]
        for sampleIndex in 0..<Int(frameCount) {
            samples[sampleIndex] = Float(0.3 * sin(Double(sampleIndex) * 2 * .pi * 220 / 16_000))
        }
        uploadSession.appendAudioBuffer(audioBuffer)
        uploadSession.requestFinalTranscript()
        var reportedMessage: String?
        for _ in 0..<3_000 where reportedMessage == nil {
            reportedMessage = reportedErrors.first
            if reportedMessage == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        #expect(reportedMessage == "That take was too long to keep (over 10 minutes).")
        uploadSession.cancel()
        // The session's deinit calls `cancel()`, whose queued block captures
        // self and aborts the process; the test keeps the session for the run.
        sessionsKeptAliveForTheRun.withLock { $0.append(uploadSession) }
    }

    @Test func theDictateTakeEndsBeforeTheRecordingCap() {
        #expect(DictationKeyGesture.longestTakeSeconds == 595)
        #expect(DictationKeyGesture.longestTakeSeconds < TakeRecording.defaultMaximumSeconds)
    }

    @Test func anEmptyAnswerToATakeOverTheCapSaysItWasTooLong() async throws {
        let harness = FallbackHarness(recordingTranscript: "never sent", maximumRecordingSeconds: 3)
        let session = await harness.start()
        harness.feedAudibleSpeech(into: session, seconds: 2.5)
        harness.feedAudibleSpeech(into: session, seconds: 1)
        session.requestFinalTranscript()
        harness.innerSession.answer("")
        let outcome = await harness.waitForOutcome()
        #expect(outcome == .error("That take was too long to keep (over 10 minutes)."), "not an empty transcript, as if nothing was said")
        #expect(harness.recordingTranscriptionCount == 0)

        let answeredHarness = FallbackHarness(recordingTranscript: "never sent", maximumRecordingSeconds: 1)
        let answeredSession = await answeredHarness.start()
        answeredHarness.feedAudibleSpeech(into: answeredSession, seconds: 2)
        answeredSession.requestFinalTranscript()
        answeredHarness.innerSession.answer("every word")
        let answeredOutcome = await answeredHarness.waitForOutcome()
        #expect(answeredOutcome == .transcript("every word"), "a complete answer is still used")
    }

    // MARK: An incomplete answer

    private static let firstStretchMessagesForOpenAI = [
        #"{"type":"input_audio_buffer.committed","item_id":"item_1"}"#,
        #"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item_1","transcript":"the first sentence"}"#,
    ]
    private static let firstStretchMessagesForScribe = [
        #"{"message_type":"partial_transcript","text":"the first sentence"}"#,
    ]

    /// Starts a take whose first stretch the service has transcribed, and lets go.
    private func takeWithTheFirstStretchHeard(_ harness: LiveStreamFallbackHarness, audibleSeconds: Double = 3) async {
        let session = await harness.start()
        harness.feedAudibleSpeech(into: session, seconds: audibleSeconds)
        let firstStretchMessages = harness.service == .openAILive
            ? Self.firstStretchMessagesForOpenAI
            : Self.firstStretchMessagesForScribe
        for serverMessage in firstStretchMessages {
            harness.fakeSocket.serverSends(serverMessage)
        }
        #expect(await harness.waitForTranscriptUpdate("the first sentence"))
        session.requestFinalTranscript()
    }

    @Test(arguments: [LiveStreamFallbackHarness.Service.openAILive, .elevenLabsScribe])
    func anAnswerCutOffByTheGraceDeadlineIsTranscribedFromTheRecording(service: LiveStreamFallbackHarness.Service) async throws {
        let harness = LiveStreamFallbackHarness(service: service, recordingTranscription: .success("the whole take"))
        await takeWithTheFirstStretchHeard(harness)
        #expect(await harness.handFiredDeadline.waitUntilScheduled())
        if service == .openAILive {
            // The last stretch's commit is taken, but its words never come.
            harness.fakeSocket.serverSends(#"{"type":"input_audio_buffer.committed","item_id":"item_2"}"#)
        }
        harness.handFiredDeadline.passTheDeadline()
        let outcome = await harness.waitForOutcome()
        #expect(outcome == .transcript("the whole take"))
        #expect(harness.recordingTranscriptionCount == 1)
    }

    @Test(arguments: [LiveStreamFallbackHarness.Service.openAILive, .elevenLabsScribe])
    func aSocketThatBreaksAfterKeyUpGetsTheTakeTranscribedFromTheRecording(service: LiveStreamFallbackHarness.Service) async throws {
        let harness = LiveStreamFallbackHarness(service: service, recordingTranscription: .success("the whole take"))
        await takeWithTheFirstStretchHeard(harness)
        #expect(await harness.handFiredDeadline.waitUntilScheduled())
        harness.fakeSocket.breaks()
        let outcome = await harness.waitForOutcome()
        #expect(outcome == .transcript("the whole take"))
        #expect(harness.recordingTranscriptionCount == 1, "sent once")
    }

    @Test func whenTheRecordingCantBeTranscribedTheStreamsWordsAreKept() async throws {
        let harness = LiveStreamFallbackHarness(
            service: .openAILive,
            recordingTranscription: .failure(URLError(.notConnectedToInternet))
        )
        await takeWithTheFirstStretchHeard(harness)
        #expect(await harness.handFiredDeadline.waitUntilScheduled())
        harness.fakeSocket.breaks()
        let outcome = await harness.waitForOutcome()
        #expect(outcome == .transcript("the first sentence"))
        #expect(harness.recordingTranscriptionCount == 1)
    }

    @Test func anIncompleteAnswerToATakeOverTheCapKeepsTheStreamsWords() async throws {
        let harness = LiveStreamFallbackHarness(
            service: .openAILive,
            recordingTranscription: .success("never sent"),
            maximumRecordingSeconds: 1
        )
        await takeWithTheFirstStretchHeard(harness, audibleSeconds: 2)
        #expect(await harness.handFiredDeadline.waitUntilScheduled())
        harness.handFiredDeadline.passTheDeadline()
        let outcome = await harness.waitForOutcome()
        #expect(outcome == .transcript("the first sentence"), "the recording is gone: the heard words are the best the take has")
        #expect(harness.firstReportedError == nil)
        #expect(harness.recordingTranscriptionCount == 0)
    }

    // MARK: ElevenLabs batch

    @Test func theBatchRequestAsksForScribeV3WithTheWordsAndLanguage() {
        let bodyText = String(decoding: ElevenLabsScribeBatch.makeMultipartBody(
            boundary: "B",
            languageCode: "en",
            keyterms: ["elfhub", "a b c d e f", "{Pip}"],
            audioFile: TranscriptionAudioFile(fileData: Data("AUDIO".utf8), filename: "voice-input.m4a", mimeType: "audio/mp4")
        ), as: UTF8.self)
        func formField(_ fieldName: String, _ value: String) -> String {
            "Content-Disposition: form-data; name=\"\(fieldName)\"\r\n\r\n\(value)\r\n"
        }
        #expect(bodyText.contains(formField("model_id", "scribe_v3")))
        #expect(bodyText.contains(formField("tag_audio_events", "false")))
        #expect(bodyText.contains(formField("timestamps_granularity", "none")))
        #expect(bodyText.contains(formField("language_code", "en")))
        #expect(bodyText.contains(formField("keyterms", "elfhub")))
        #expect(bodyText.contains(formField("keyterms", "Pip")), "braces removed")
        #expect(!bodyText.contains("a b c d e f"), "more than five words is left out")
        #expect(bodyText.contains("filename=\"voice-input.m4a\""))
    }

    @Test func theBatchAnswerIsRead() {
        typealias Answer = ElevenLabsScribeBatch.Answer
        let read = ElevenLabsScribeBatch.answer(statusCode:responseData:sentKeyterms:)
        #expect(read(200, Data(#"{"text":" Hello there. "}"#.utf8), false) == Answer.transcript("Hello there."))
        #expect(read(200, Data(#"{"text":"[pause]"}"#.utf8), false) == Answer.transcript(""))
        #expect(read(400, Data(#"{"detail":{"status":"audio_too_short","message":"Too short"}}"#.utf8), false) == Answer.transcript(""))
        #expect(read(422, Data(#"{"detail":{"message":"Invalid keyterms"}}"#.utf8), true) == Answer.retryWithoutKeyterms)
        #expect(read(422, Data(#"{"detail":{"message":"Invalid keyterms"}}"#.utf8), false)
                == Answer.failure("ElevenLabs Scribe couldn't transcribe the recording: Invalid keyterms"))
        #expect(read(401, Data(#"{"detail":{"status":"invalid_api_key"}}"#.utf8), false)
                == Answer.failure("ElevenLabs didn't accept the key for speech recognition."))
    }

    @Test func onlyDictateTakesTypedAtTheEndUseTheBatchWhenAsked() {
        let dictateTake = TranscriptionSessionOptions(commitsTextWhileSpeaking: false, isFocusedFieldDictation: true)
        let typedAsSpoken = TranscriptionSessionOptions(commitsTextWhileSpeaking: true, isFocusedFieldDictation: true)
        let elfTurn = TranscriptionSessionOptions()
        #expect(ElevenLabsScribeBatch.transcribesRecordingOnly(options: dictateTake, isUsedForDictation: true))
        #expect(!ElevenLabsScribeBatch.transcribesRecordingOnly(options: dictateTake, isUsedForDictation: false))
        #expect(!ElevenLabsScribeBatch.transcribesRecordingOnly(options: typedAsSpoken, isUsedForDictation: true))
        #expect(!ElevenLabsScribeBatch.transcribesRecordingOnly(options: elfTurn, isUsedForDictation: true))
        #expect(ElevenLabsScribeBatch.defaultIsUsedForDictation == false)
    }
}

// MARK: - Test doubles

private func audibleSpeechBuffer(seconds: Double, amplitude: Double) -> AVAudioPCMBuffer {
    let audioFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    let frameCount = AVAudioFrameCount(seconds * 16_000)
    let audioBuffer = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: frameCount)!
    audioBuffer.frameLength = frameCount
    let samples = audioBuffer.floatChannelData![0]
    for sampleIndex in 0..<Int(frameCount) {
        samples[sampleIndex] = Float(amplitude * sin(Double(sampleIndex) * 2 * .pi * 220 / 16_000))
    }
    return audioBuffer
}

/// How a take ended: its transcript, or the error it reported.
enum TakeOutcome: Equatable {
    case transcript(String)
    case error(String)
}

/// A stream the test answers or fails by hand.
private final class ControlledStreamingSession: BuddyStreamingTranscriptionSession, @unchecked Sendable {
    let finalTranscriptFallbackDelaySeconds: TimeInterval = 1
    var callbacks: InnerTranscriptionStreamCallbacks?
    private let lock = NSLock()
    private var askedForFinalTranscript = false

    var wasAskedForFinalTranscript: Bool { lock.withLock { askedForFinalTranscript } }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {}
    func requestFinalTranscript() { lock.withLock { askedForFinalTranscript = true } }
    func cancel() {}

    func failStream() {
        callbacks?.onError(NSError(domain: "test", code: 1))
    }

    func answer(_ transcriptText: String, isComplete: Bool = true) {
        callbacks?.onFinalTranscriptReady(transcriptText, isComplete)
    }
}

private let sessionsKeptAliveForTheRun = OSAllocatedUnfairLock<[AnyObject]>(initialState: [])

private final class ReportedErrors: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []
    func record(_ message: String) { lock.withLock { messages.append(message) } }
    var first: String? { lock.withLock { messages.first } }
}

private final class FallbackHarness: @unchecked Sendable {
    let innerSession = ControlledStreamingSession()
    private let recordingTranscript: String
    private let streamFailsToStart: Bool
    private let startsStream: Bool
    private let maximumRecordingSeconds: Double
    private let reportedErrors = ReportedErrors()
    private let lock = NSLock()
    private var finalTranscript: String?
    private var recordingTranscriptions = 0
    private var streamStarts = 0

    init(recordingTranscript: String, streamFailsToStart: Bool = false, startsStream: Bool = true,
         maximumRecordingSeconds: Double = TakeRecording.defaultMaximumSeconds) {
        self.maximumRecordingSeconds = maximumRecordingSeconds
        self.recordingTranscript = recordingTranscript
        self.streamFailsToStart = streamFailsToStart
        self.startsStream = startsStream
    }

    var recordingTranscriptionCount: Int { lock.withLock { recordingTranscriptions } }
    var streamStartCount: Int { lock.withLock { streamStarts } }

    func start() async -> RecordingFallbackTranscriptionSession {
        await RecordingFallbackTranscriptionSession.start(
            serviceName: "Test",
            startsStream: startsStream,
            startStream: { [self] callbacks in
                lock.withLock { streamStarts += 1 }
                if streamFailsToStart {
                    throw NSError(domain: "test", code: 2)
                }
                innerSession.callbacks = callbacks
                return innerSession
            },
            transcribeRecording: { [self] _ in
                lock.withLock { recordingTranscriptions += 1 }
                return recordingTranscript
            },
            recordingWaitSeconds: { _ in 5 },
            maximumRecordingSeconds: maximumRecordingSeconds,
            callbacks: TranscriptionStreamCallbacks(
                onTranscriptUpdate: { _ in },
                onCommittedTextUpdate: { _ in },
                onFinalTranscriptReady: { [self] transcriptText in lock.withLock { finalTranscript = transcriptText } },
                onError: { [self] error in reportedErrors.record(error.localizedDescription) }
            )
        )
    }

    func feedAudibleSpeech(into session: RecordingFallbackTranscriptionSession, seconds: Double, amplitude: Double = 0.3) {
        session.appendAudioBuffer(audibleSpeechBuffer(seconds: seconds, amplitude: amplitude))
    }

    func waitForOutcome() async -> TakeOutcome? {
        for _ in 0..<3_000 {
            if let finalTranscript = lock.withLock({ finalTranscript }) { return .transcript(finalTranscript) }
            if let message = reportedErrors.first { return .error(message) }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }

    func waitForReportedError() async -> String? {
        for _ in 0..<3_000 {
            if let message = reportedErrors.first { return message }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }

    func waitForFinalTranscript() async -> String? {
        // Up to 30 s: the full suite runs many tests at once.
        for _ in 0..<3_000 {
            if let finalTranscript = lock.withLock({ finalTranscript }) { return finalTranscript }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }
}

/// A socket the test speaks for: the server's messages are queued by hand
/// and handed to the session's `receive` in order; every send succeeds.
private final class FakeTranscriptionWebSocket: TranscriptionWebSocket, @unchecked Sendable {
    typealias ReceiveHandler = @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void

    private let lock = NSLock()
    private let deliveryQueue = DispatchQueue(label: "test.fake-transcription-socket")
    private var waitingReceiveHandler: ReceiveHandler?
    private var undeliveredResults: [Result<URLSessionWebSocketTask.Message, Error>] = []

    func resume() {}

    func send(_ message: URLSessionWebSocketTask.Message, completionHandler: @escaping @Sendable (Error?) -> Void) {
        completionHandler(nil)
    }

    func receive(completionHandler: @escaping ReceiveHandler) {
        let resultToDeliver: Result<URLSessionWebSocketTask.Message, Error>? = lock.withLock {
            guard !undeliveredResults.isEmpty else {
                waitingReceiveHandler = completionHandler
                return nil
            }
            return undeliveredResults.removeFirst()
        }
        if let resultToDeliver {
            deliveryQueue.async { completionHandler(resultToDeliver) }
        }
    }

    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {}

    func serverSends(_ messageText: String) {
        hand(.success(.string(messageText)))
    }

    /// The connection drops: the waiting `receive` fails.
    func breaks() {
        hand(.failure(URLError(.networkConnectionLost)))
    }

    private func hand(_ result: Result<URLSessionWebSocketTask.Message, Error>) {
        let receiveHandler: ReceiveHandler? = lock.withLock {
            guard let waitingReceiveHandler else {
                undeliveredResults.append(result)
                return nil
            }
            self.waitingReceiveHandler = nil
            return waitingReceiveHandler
        }
        if let receiveHandler {
            deliveryQueue.async { receiveHandler(result) }
        }
    }
}

/// The grace deadline after key-up, passed when the test says so.
final class HandFiredDeadline: @unchecked Sendable {
    private let lock = NSLock()
    private var scheduledWorkItem: DispatchWorkItem?

    func schedule(_ delaySeconds: TimeInterval, _ deadlineWorkItem: DispatchWorkItem) {
        lock.withLock { scheduledWorkItem = deadlineWorkItem }
    }

    func waitUntilScheduled() async -> Bool {
        for _ in 0..<3_000 {
            if lock.withLock({ scheduledWorkItem }) != nil { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }

    func passTheDeadline() {
        lock.withLock { scheduledWorkItem }?.perform()
    }
}

/// A real live session (OpenAI live or Scribe) over the fake socket, inside
/// the recording fallback, with the recording's transcription faked.
final class LiveStreamFallbackHarness: @unchecked Sendable {
    enum Service {
        case openAILive
        case elevenLabsScribe
    }

    let service: Service
    fileprivate let fakeSocket = FakeTranscriptionWebSocket()
    let handFiredDeadline = HandFiredDeadline()
    private let recordingTranscription: Result<String, Error>
    private let maximumRecordingSeconds: Double
    private let reportedErrors = ReportedErrors()
    private let lock = NSLock()
    private var finalTranscript: String?
    private var latestTranscriptUpdate = ""
    private var recordingTranscriptions = 0
    /// Held for the test, as the app holds its take: the session's queued
    /// work keeps only a weak hold on it.
    private var startedSession: RecordingFallbackTranscriptionSession?

    init(service: Service, recordingTranscription: Result<String, Error>,
         maximumRecordingSeconds: Double = TakeRecording.defaultMaximumSeconds) {
        self.service = service
        self.recordingTranscription = recordingTranscription
        self.maximumRecordingSeconds = maximumRecordingSeconds
    }

    var recordingTranscriptionCount: Int { lock.withLock { recordingTranscriptions } }
    var firstReportedError: String? { reportedErrors.first }

    func start() async -> RecordingFallbackTranscriptionSession {
        switch service {
        case .openAILive:
            fakeSocket.serverSends(#"{"type":"transcription_session.updated"}"#)
        case .elevenLabsScribe:
            fakeSocket.serverSends(#"{"message_type":"session_started"}"#)
        }
        let fakeSocket = self.fakeSocket
        let handFiredDeadline = self.handFiredDeadline
        let session = await RecordingFallbackTranscriptionSession.start(
            serviceName: "Test",
            startsStream: true,
            startStream: { [service] streamCallbacks in
                switch service {
                case .openAILive:
                    let session = OpenAILiveTranscriptionSession(
                        apiKey: "test-key",
                        makeWebSocket: { _ in fakeSocket },
                        keywords: [],
                        languageCode: nil,
                        scheduleFinalTranscriptDeadline: handFiredDeadline.schedule,
                        onTranscriptUpdate: streamCallbacks.onTranscriptUpdate,
                        onCommittedTextUpdate: streamCallbacks.onCommittedTextUpdate,
                        onFinalTranscriptReady: streamCallbacks.onFinalTranscriptReady,
                        onError: streamCallbacks.onError
                    )
                    try await session.open()
                    return session
                case .elevenLabsScribe:
                    let session = ElevenLabsScribeTranscriptionSession(
                        apiKey: "test-key",
                        makeWebSocket: { _ in fakeSocket },
                        keyterms: [],
                        languageCode: nil,
                        model: ElevenLabsScribeProtocol.defaultModel,
                        commitsAtEveryPause: false,
                        scheduleFinalTranscriptDeadline: handFiredDeadline.schedule,
                        onTranscriptUpdate: streamCallbacks.onTranscriptUpdate,
                        onCommittedTextUpdate: streamCallbacks.onCommittedTextUpdate,
                        onFinalTranscriptReady: streamCallbacks.onFinalTranscriptReady,
                        onError: streamCallbacks.onError
                    )
                    try await session.open()
                    return session
                }
            },
            transcribeRecording: { [self] _ in
                lock.withLock { recordingTranscriptions += 1 }
                return try recordingTranscription.get()
            },
            recordingWaitSeconds: { _ in 5 },
            maximumRecordingSeconds: maximumRecordingSeconds,
            callbacks: TranscriptionStreamCallbacks(
                onTranscriptUpdate: { [self] transcriptText in lock.withLock { latestTranscriptUpdate = transcriptText } },
                onCommittedTextUpdate: { _ in },
                onFinalTranscriptReady: { [self] transcriptText in lock.withLock { finalTranscript = transcriptText } },
                onError: { [self] error in reportedErrors.record(error.localizedDescription) }
            )
        )
        lock.withLock { startedSession = session }
        return session
    }

    func feedAudibleSpeech(into session: RecordingFallbackTranscriptionSession, seconds: Double) {
        session.appendAudioBuffer(audibleSpeechBuffer(seconds: seconds, amplitude: 0.3))
    }

    func waitForTranscriptUpdate(_ expectedTranscriptText: String) async -> Bool {
        for _ in 0..<3_000 {
            if lock.withLock({ latestTranscriptUpdate }) == expectedTranscriptText { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }

    func waitForOutcome() async -> TakeOutcome? {
        for _ in 0..<3_000 {
            if let finalTranscript = lock.withLock({ finalTranscript }) { return .transcript(finalTranscript) }
            if let message = reportedErrors.first { return .error(message) }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }
}
