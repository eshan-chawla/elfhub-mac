//
//  RecordingFallbackTranscriptionTests.swift
//  elfhubTests
//
//  A take's recording as a fallback: kept from the first buffer while the
//  stream opens and runs, and transcribed by the same service's file
//  endpoint when the stream fails, never opens, answers nothing to clearly
//  audible speech, or answers incompletely. How the live sessions open:
//  given up on in time, their socket closed when they fail, and never made
//  for a take cancelled before they open. Freeing an upload session. Also
//  ElevenLabs' batch request (scribe_v3), used for that and for Dictate
//  takes when the user picks it.
//

import AVFoundation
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
        let tooLongMessage = "That take was too long to keep (over 10 minutes). Try again in shorter takes."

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
        for _ in 0..<12_000 where reportedMessage == nil {
            reportedMessage = reportedErrors.first
            if reportedMessage == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        #expect(reportedMessage == "That take was too long to keep (over 10 minutes). Try again in shorter takes.")
        uploadSession.cancel()
    }

    @MainActor
    @Test func freeingAnUploadSessionDoesNotCrash() {
        weak var freedUploadSession: OpenAIAudioTranscriptionSession?
        do {
            let uploadSession = OpenAIAudioTranscriptionSession(
                transcriptionsEndpointURL: URL(string: "http://localhost:1/v1/audio/transcriptions")!,
                apiKey: nil,
                modelName: "test-model",
                keyterms: [],
                languageCode: nil,
                onTranscriptUpdate: { _ in },
                onFinalTranscriptReady: { _ in },
                onError: { _ in }
            )
            uploadSession.appendAudioBuffer(audibleSpeechBuffer(seconds: 0.5, amplitude: 0.3))
            // Reading the wait drains the session's queue: the audio's queued
            // work, which holds the session, has run.
            _ = uploadSession.finalTranscriptFallbackDelaySeconds
            freedUploadSession = uploadSession
        }
        // Freed here, never cancelled: a deinit that queued work holding the
        // session would abort the test run at this point.
        #expect(freedUploadSession == nil)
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
        #expect(outcome == .error("That take was too long to keep (over 10 minutes). Try again in shorter takes."), "not an empty transcript, as if nothing was said")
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
            // The last stretch's commit is taken and its first words come,
            // but it never completes. Waiting for those words makes sure the
            // acknowledgement is in before the deadline passes.
            harness.fakeSocket.serverSends(#"{"type":"input_audio_buffer.committed","item_id":"item_2"}"#)
            harness.fakeSocket.serverSends(
                #"{"type":"conversation.item.input_audio_transcription.delta","item_id":"item_2","delta":"and the"}"#
            )
            #expect(await harness.waitForTranscriptUpdate("the first sentence and the"))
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

    @Test func aTakeWithAFailedOpenAIStretchIsTranscribedFromTheRecordingOnce() async throws {
        let harness = LiveStreamFallbackHarness(service: .openAILive, recordingTranscription: .success("the whole take"))
        await takeWithTheFirstStretchHeard(harness)
        #expect(await harness.handFiredDeadline.waitUntilScheduled())
        // The last stretch's commit is taken, but OpenAI couldn't transcribe it.
        harness.fakeSocket.serverSends(#"{"type":"input_audio_buffer.committed","item_id":"item_2"}"#)
        harness.fakeSocket.serverSends(
            #"{"type":"conversation.item.input_audio_transcription.failed","item_id":"item_2","error":{"message":"x"}}"#
        )
        let outcome = await harness.waitForOutcome()
        #expect(outcome == .transcript("the whole take"), "the failed stretch's words aren't lost")
        #expect(harness.recordingTranscriptionCount == 1)
    }

    @Test func aCleanOpenAITakeSendsNoRecording() async throws {
        let harness = LiveStreamFallbackHarness(service: .openAILive, recordingTranscription: .success("never sent"))
        await takeWithTheFirstStretchHeard(harness)
        #expect(await harness.handFiredDeadline.waitUntilScheduled())
        harness.fakeSocket.serverSends(#"{"type":"input_audio_buffer.committed","item_id":"item_2"}"#)
        harness.fakeSocket.serverSends(
            #"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item_2","transcript":"and the rest."}"#
        )
        let outcome = await harness.waitForOutcome()
        #expect(outcome == .transcript("the first sentence and the rest."))
        #expect(harness.recordingTranscriptionCount == 0)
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

    // MARK: A stream that won't open

    @Test(arguments: [LiveStreamFallbackHarness.Service.openAILive, .elevenLabsScribe])
    func aStreamThatNeverOpensFallsBackToTheRecording(service: LiveStreamFallbackHarness.Service) async throws {
        let harness = LiveStreamFallbackHarness(
            service: service,
            recordingTranscription: .success("the whole take"),
            serviceSaysItIsReady: false
        )
        // Started apart from the test: a start that waited for the stream
        // would fail the wait below instead of hanging the test.
        Task { _ = await harness.start() }
        let session = try #require(await harness.waitForTheStartedSession(), "the take records before its stream opens")
        harness.feedAudibleSpeech(into: session, seconds: 3)
        session.requestFinalTranscript()
        try #require(await harness.handFiredOpenDeadline.waitUntilScheduled())
        #expect(harness.handFiredOpenDeadline.scheduledDelaySeconds == 8)
        harness.handFiredOpenDeadline.passTheDeadline()
        let outcome = await harness.waitForOutcome()
        #expect(outcome == .transcript("the whole take"))
        #expect(harness.recordingTranscriptionCount == 1)
        #expect(harness.fakeSocket.wasCancelled, "the stream that never opened doesn't keep its socket")
    }

    @Test func aStreamTooSlowForTheAudioWaitingForItIsGivenUpForTheRecording() async throws {
        let harness = LiveStreamFallbackHarness(
            service: .openAILive,
            recordingTranscription: .success("the whole take"),
            serviceSaysItIsReady: false
        )
        Task { _ = await harness.start() }
        let session = try #require(await harness.waitForTheStartedSession())
        // More audio than may wait for a stream that hasn't opened; its own
        // deadline never passes.
        harness.feedAudibleSpeech(into: session, seconds: CaptureFirstAudioBuffer.maximumBufferedSeconds + 1)
        session.requestFinalTranscript()
        let outcome = await harness.waitForOutcome()
        #expect(outcome == .transcript("the whole take"))
        #expect(harness.recordingTranscriptionCount == 1)
        #expect(harness.fakeSocket.wasCancelled)
    }

    @Test(arguments: [LiveStreamFallbackHarness.Service.openAILive, .elevenLabsScribe])
    func aTakeCancelledInTheTurnItStartsNeverOpensASocket(service: LiveStreamFallbackHarness.Service) async throws {
        let harness = LiveStreamFallbackHarness(service: service, recordingTranscription: .success("never sent"))
        await harness.startAndCancelInTheSameTurn()
        // The stream is let go once its open task has run its course.
        #expect(await harness.waitUntilTheStreamIsFreed())
        #expect(harness.fakeSocket.factoryCallCount == 0, "no socket is opened with the user's key for a take already over")
        #expect(harness.firstReportedError == nil)
    }

    @Test(arguments: [LiveSessionUnderTest.Service.openAILive, .elevenLabsScribe])
    func aSessionCancelledBeforeItOpensNeverMakesASocket(service: LiveSessionUnderTest.Service) async throws {
        let liveSession = LiveSessionUnderTest(service: service)
        liveSession.fakeSocket.serverSends(liveSession.readyMessage)
        liveSession.startOpening(cancelledFirst: true)
        let openOutcome = try #require(await liveSession.waitForTheOpenToEnd())
        #expect(openOutcome == .failed)
        #expect(liveSession.fakeSocket.factoryCallCount == 0)
    }

    @Test(arguments: LiveSessionUnderTest.Service.allCases)
    func failingASessionClosesItsSocket(service: LiveSessionUnderTest.Service) async throws {
        let liveSession = LiveSessionUnderTest(service: service)
        liveSession.fakeSocket.serverSends(liveSession.refusalMessage)
        liveSession.startOpening()
        let openOutcome = try #require(await liveSession.waitForTheOpenToEnd())
        #expect(openOutcome == .failed)
        #expect(liveSession.fakeSocket.wasCancelled, "a stream refused before it was ready doesn't keep its socket open")
        try #require(await liveSession.waitUntilTheSocketsCloseHasBeenHandled())
        #expect(liveSession.reportedErrorCount == 1)
    }

    @Test(arguments: LiveSessionUnderTest.Service.allCases)
    func aServiceThatNeverSaysItIsReadyIsGivenUpOnAfterEightSeconds(service: LiveSessionUnderTest.Service) async throws {
        let liveSession = LiveSessionUnderTest(service: service)
        liveSession.startOpening()
        try #require(await liveSession.handFiredOpenDeadline.waitUntilScheduled())
        #expect(liveSession.handFiredOpenDeadline.scheduledDelaySeconds == TranscriptionDeadline.streamOpenTimeoutSeconds)
        #expect(TranscriptionDeadline.streamOpenTimeoutSeconds == 8)
        liveSession.handFiredOpenDeadline.passTheDeadline()
        let openOutcome = try #require(await liveSession.waitForTheOpenToEnd())
        #expect(openOutcome == .failed)
        #expect(liveSession.firstReportedError == "\(liveSession.serviceName) didn't connect in time. Check your connection and try again.")
        #expect(liveSession.fakeSocket.wasCancelled)
        try #require(await liveSession.waitUntilTheSocketsCloseHasBeenHandled())
        #expect(liveSession.reportedErrorCount == 1, "the socket's own close isn't a second failure")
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
                == Answer.failure("ElevenLabs didn't accept the key for speech recognition. Check it in Settings › Providers and keys."))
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

/// A stream the test answers or fails by hand. Internal, like
/// `FallbackHarness`, for the usage counting tests.
final class ControlledStreamingSession: LiveTranscriptionStream, @unchecked Sendable {
    let finalTranscriptFallbackDelaySeconds: TimeInterval = 1
    var callbacks: InnerTranscriptionStreamCallbacks?
    var failsToOpen = false
    private let lock = NSLock()
    private var askedForFinalTranscript = false
    private var secondsOfAudioReceived: Double = 0

    var wasAskedForFinalTranscript: Bool { lock.withLock { askedForFinalTranscript } }
    /// The audio that reached the stream: what a service would bill.
    var receivedAudioSeconds: Double { lock.withLock { secondsOfAudioReceived } }

    func open() async throws {
        if failsToOpen {
            throw NSError(domain: "test", code: 2)
        }
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        let bufferSeconds = Double(audioBuffer.frameLength) / audioBuffer.format.sampleRate
        lock.withLock { secondsOfAudioReceived += bufferSeconds }
    }
    func requestFinalTranscript() { lock.withLock { askedForFinalTranscript = true } }
    func cancel() {}

    func failStream() {
        callbacks?.onError(NSError(domain: "test", code: 1))
    }

    func answer(_ transcriptText: String, isComplete: Bool = true) {
        callbacks?.onFinalTranscriptReady(transcriptText, isComplete)
    }
}

private final class ReportedErrors: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []
    func record(_ message: String) { lock.withLock { messages.append(message) } }
    var first: String? { lock.withLock { messages.first } }
    var count: Int { lock.withLock { messages.count } }
}

/// A take around a `ControlledStreamingSession`. Internal, so the usage
/// counting tests can give it a stream tally.
final class FallbackHarness: @unchecked Sendable {
    let innerSession = ControlledStreamingSession()
    private let recordingTranscript: String
    private let streamFailsToStart: Bool
    private let startsStream: Bool
    private let maximumRecordingSeconds: Double
    private let streamUsageTally: SpeechToTextSessionTally?
    private let reportedErrors = ReportedErrors()
    private let lock = NSLock()
    private var finalTranscript: String?
    private var recordingTranscriptions = 0
    private var streamStarts = 0

    init(recordingTranscript: String, streamFailsToStart: Bool = false, startsStream: Bool = true,
         maximumRecordingSeconds: Double = TakeRecording.defaultMaximumSeconds,
         streamUsageTally: SpeechToTextSessionTally? = nil) {
        self.maximumRecordingSeconds = maximumRecordingSeconds
        self.recordingTranscript = recordingTranscript
        self.streamFailsToStart = streamFailsToStart
        self.startsStream = startsStream
        self.streamUsageTally = streamUsageTally
    }

    var recordingTranscriptionCount: Int { lock.withLock { recordingTranscriptions } }
    var streamStartCount: Int { lock.withLock { streamStarts } }

    func start() async -> RecordingFallbackTranscriptionSession {
        innerSession.failsToOpen = streamFailsToStart
        return await RecordingFallbackTranscriptionSession.start(
            serviceName: "Test",
            startsStream: startsStream,
            makeStream: { [self] callbacks in
                lock.withLock { streamStarts += 1 }
                innerSession.callbacks = callbacks
                return innerSession
            },
            transcribeRecording: { [self] _ in
                lock.withLock { recordingTranscriptions += 1 }
                return recordingTranscript
            },
            recordingWaitSeconds: { _ in 5 },
            maximumRecordingSeconds: maximumRecordingSeconds,
            streamUsageTally: streamUsageTally,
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

    /// The stream has opened and been handed at least this much audio.
    func waitUntilTheStreamReceived(seconds expectedSeconds: Double) async -> Bool {
        for _ in 0..<12_000 {
            if innerSession.receivedAudioSeconds >= expectedSeconds - 0.001 { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }

    func waitForOutcome() async -> TakeOutcome? {
        for _ in 0..<12_000 {
            if let finalTranscript = lock.withLock({ finalTranscript }) { return .transcript(finalTranscript) }
            if let message = reportedErrors.first { return .error(message) }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }

    func waitForReportedError() async -> String? {
        for _ in 0..<12_000 {
            if let message = reportedErrors.first { return message }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }

    func waitForFinalTranscript() async -> String? {
        // Up to two minutes: the full suite runs every test at once and keeps the main actor busy for about one.
        for _ in 0..<12_000 {
            if let finalTranscript = lock.withLock({ finalTranscript }) { return finalTranscript }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }
}

/// A socket the test speaks for: the server's messages are queued by hand
/// and handed to the session's `receive` in order; every send succeeds. A
/// cancel ends the waiting `receive` with an error, as a real socket's does.
private final class FakeTranscriptionWebSocket: TranscriptionWebSocket, @unchecked Sendable {
    typealias ReceiveHandler = @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void

    private let lock = NSLock()
    private let deliveryQueue = DispatchQueue(label: "test.fake-transcription-socket")
    private var waitingReceiveHandler: ReceiveHandler?
    private var undeliveredResults: [Result<URLSessionWebSocketTask.Message, Error>] = []
    private var hasBeenCancelled = false
    private var hasDeliveredItsCancellation = false
    private var timesMadeByTheFactory = 0

    var wasCancelled: Bool { lock.withLock { hasBeenCancelled } }
    /// True once a `receive` has been handed the error of the socket's own
    /// cancel, and has returned.
    var cancellationWasDelivered: Bool { lock.withLock { hasDeliveredItsCancellation } }
    /// How many times a session's socket factory was asked for a socket.
    var factoryCallCount: Int { lock.withLock { timesMadeByTheFactory } }

    /// The socket factory the sessions are given: hands out this socket,
    /// counting each time.
    func madeByTheFactory() -> FakeTranscriptionWebSocket {
        lock.withLock { timesMadeByTheFactory += 1 }
        return self
    }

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
            deliver(resultToDeliver, to: completionHandler)
        }
    }

    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let isFirstCancel: Bool = lock.withLock {
            guard !hasBeenCancelled else { return false }
            hasBeenCancelled = true
            return true
        }
        if isFirstCancel {
            hand(.failure(URLError(.cancelled)))
        }
    }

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
            deliver(result, to: receiveHandler)
        }
    }

    private func deliver(_ result: Result<URLSessionWebSocketTask.Message, Error>, to receiveHandler: @escaping ReceiveHandler) {
        deliveryQueue.async { [self] in
            receiveHandler(result)
            if case let .failure(receiveError as URLError) = result, receiveError.code == .cancelled {
                lock.withLock { hasDeliveredItsCancellation = true }
            }
        }
    }
}

/// A live session's deadline (to open, or for the last words after key-up),
/// passed when the test says so.
final class HandFiredDeadline: @unchecked Sendable {
    private let lock = NSLock()
    private var scheduledWorkItem: DispatchWorkItem?
    private var delaySecondsAsked: TimeInterval?

    var scheduledDelaySeconds: TimeInterval? { lock.withLock { delaySecondsAsked } }

    func schedule(_ delaySeconds: TimeInterval, _ deadlineWorkItem: DispatchWorkItem) {
        lock.withLock {
            scheduledWorkItem = deadlineWorkItem
            delaySecondsAsked = delaySeconds
        }
    }

    func waitUntilScheduled() async -> Bool {
        for _ in 0..<12_000 {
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
    let handFiredOpenDeadline = HandFiredDeadline()
    private let recordingTranscription: Result<String, Error>
    private let maximumRecordingSeconds: Double
    /// False for a service that never answers the connection.
    private let serviceSaysItIsReady: Bool
    /// The take's usage tally, given to the take and (for Scribe, which adds
    /// its commit silence) to the live session, as the provider does.
    private let streamUsageTally: SpeechToTextSessionTally?
    /// Scribe commits at each pause after speech (Type as I speak).
    private let scribeCommitsAtEveryPause: Bool
    private let reportedErrors = ReportedErrors()
    private let lock = NSLock()
    private var finalTranscript: String?
    private var latestTranscriptUpdate = ""
    private var recordingTranscriptions = 0
    /// Held for the test, as the app holds its take: the session's queued
    /// work keeps only a weak hold on it.
    private var startedSession: RecordingFallbackTranscriptionSession?
    /// The live session the take made, without keeping it.
    private weak var madeStreamSession: AnyObject?

    init(service: Service, recordingTranscription: Result<String, Error>,
         maximumRecordingSeconds: Double = TakeRecording.defaultMaximumSeconds, serviceSaysItIsReady: Bool = true,
         streamUsageTally: SpeechToTextSessionTally? = nil, scribeCommitsAtEveryPause: Bool = false) {
        self.service = service
        self.recordingTranscription = recordingTranscription
        self.maximumRecordingSeconds = maximumRecordingSeconds
        self.serviceSaysItIsReady = serviceSaysItIsReady
        self.streamUsageTally = streamUsageTally
        self.scribeCommitsAtEveryPause = scribeCommitsAtEveryPause
    }

    /// A message from the service over the fake socket.
    func serviceSends(_ messageText: String) {
        fakeSocket.serverSends(messageText)
    }

    var recordingTranscriptionCount: Int { lock.withLock { recordingTranscriptions } }
    var firstReportedError: String? { reportedErrors.first }

    func start() async -> RecordingFallbackTranscriptionSession {
        let session = await startOnTheMainActor()
        lock.withLock { startedSession = session }
        return session
    }

    /// Starts the take and cancels it in the same main-actor turn, before
    /// the stream's open task (which runs later on the main actor) can run.
    @MainActor
    func startAndCancelInTheSameTurn() {
        let session = startOnTheMainActor()
        session.cancel()
        lock.withLock { startedSession = session }
    }

    /// The live session the take made is freed: nothing (its open task, the
    /// take) holds it any more.
    func waitUntilTheStreamIsFreed() async -> Bool {
        for _ in 0..<12_000 {
            if lock.withLock({ madeStreamSession }) == nil { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }

    @MainActor
    private func startOnTheMainActor() -> RecordingFallbackTranscriptionSession {
        if serviceSaysItIsReady {
            switch service {
            case .openAILive:
                fakeSocket.serverSends(#"{"type":"transcription_session.updated"}"#)
            case .elevenLabsScribe:
                fakeSocket.serverSends(#"{"message_type":"session_started"}"#)
            }
        }
        let fakeSocket = self.fakeSocket
        let handFiredDeadline = self.handFiredDeadline
        let handFiredOpenDeadline = self.handFiredOpenDeadline
        let streamUsageTally = self.streamUsageTally
        let scribeCommitsAtEveryPause = self.scribeCommitsAtEveryPause
        return RecordingFallbackTranscriptionSession.start(
            serviceName: "Test",
            startsStream: true,
            makeStream: { [self, service] streamCallbacks in
                let streamSession: any LiveTranscriptionStream
                switch service {
                case .openAILive:
                    streamSession = OpenAILiveTranscriptionSession(
                        apiKey: "test-key",
                        makeWebSocket: { _ in fakeSocket.madeByTheFactory() },
                        keywords: [],
                        languageCode: nil,
                        scheduleStreamOpenDeadline: handFiredOpenDeadline.schedule,
                        scheduleFinalTranscriptDeadline: handFiredDeadline.schedule,
                        onTranscriptUpdate: streamCallbacks.onTranscriptUpdate,
                        onCommittedTextUpdate: streamCallbacks.onCommittedTextUpdate,
                        onFinalTranscriptReady: streamCallbacks.onFinalTranscriptReady,
                        onError: streamCallbacks.onError
                    )
                case .elevenLabsScribe:
                    streamSession = ElevenLabsScribeTranscriptionSession(
                        apiKey: "test-key",
                        makeWebSocket: { _ in fakeSocket.madeByTheFactory() },
                        keyterms: [],
                        languageCode: nil,
                        model: ElevenLabsScribeProtocol.defaultModel,
                        commitsAtEveryPause: scribeCommitsAtEveryPause,
                        scheduleStreamOpenDeadline: handFiredOpenDeadline.schedule,
                        scheduleFinalTranscriptDeadline: handFiredDeadline.schedule,
                        usageTally: streamUsageTally,
                        onTranscriptUpdate: streamCallbacks.onTranscriptUpdate,
                        onCommittedTextUpdate: streamCallbacks.onCommittedTextUpdate,
                        onFinalTranscriptReady: streamCallbacks.onFinalTranscriptReady,
                        onError: streamCallbacks.onError
                    )
                }
                lock.withLock { madeStreamSession = streamSession }
                return streamSession
            },
            transcribeRecording: { [self] _ in
                lock.withLock { recordingTranscriptions += 1 }
                return try recordingTranscription.get()
            },
            recordingWaitSeconds: { _ in 5 },
            maximumRecordingSeconds: maximumRecordingSeconds,
            streamUsageTally: streamUsageTally,
            callbacks: TranscriptionStreamCallbacks(
                onTranscriptUpdate: { [self] transcriptText in lock.withLock { latestTranscriptUpdate = transcriptText } },
                onCommittedTextUpdate: { _ in },
                onFinalTranscriptReady: { [self] transcriptText in lock.withLock { finalTranscript = transcriptText } },
                onError: { [self] error in reportedErrors.record(error.localizedDescription) }
            )
        )
    }

    func feedAudibleSpeech(into session: RecordingFallbackTranscriptionSession, seconds: Double) {
        session.appendAudioBuffer(audibleSpeechBuffer(seconds: seconds, amplitude: 0.3))
    }

    /// The take, once `start` has returned it.
    func waitForTheStartedSession() async -> RecordingFallbackTranscriptionSession? {
        for _ in 0..<12_000 {
            if let startedSession = lock.withLock({ startedSession }) { return startedSession }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }

    func waitForTranscriptUpdate(_ expectedTranscriptText: String) async -> Bool {
        for _ in 0..<12_000 {
            if lock.withLock({ latestTranscriptUpdate }) == expectedTranscriptText { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }

    func waitForOutcome() async -> TakeOutcome? {
        for _ in 0..<12_000 {
            if let finalTranscript = lock.withLock({ finalTranscript }) { return .transcript(finalTranscript) }
            if let message = reportedErrors.first { return .error(message) }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }
}

/// One live session (OpenAI live, Scribe realtime or AssemblyAI) on its own
/// over the fake socket, opened apart from the test.
final class LiveSessionUnderTest: @unchecked Sendable {
    enum Service: CaseIterable {
        case openAILive
        case elevenLabsScribe
        case assemblyAI
    }

    enum OpenOutcome: Equatable {
        case opened
        case failed
    }

    let service: Service
    fileprivate let fakeSocket = FakeTranscriptionWebSocket()
    let handFiredOpenDeadline = HandFiredDeadline()
    /// AssemblyAI's own tally; OpenAI live and Scribe are counted by the
    /// recording fallback around them, so theirs take none.
    private let usageTally: SpeechToTextSessionTally?
    private let reportedErrors = ReportedErrors()
    private let lock = NSLock()
    private var openOutcome: OpenOutcome?
    /// Held for the test, as a take holds its session.
    private var openedSession: AnyObject?
    private var cancelOpenedSession: (() -> Void)?

    init(service: Service, usageTally: SpeechToTextSessionTally? = nil) {
        self.service = service
        self.usageTally = usageTally
    }

    /// The service says the session is ready (queued until it's listened for).
    func serviceSaysItIsReady() {
        fakeSocket.serverSends(readyMessage)
    }

    /// Ends the session, as a take does when it's over.
    func cancel() {
        lock.withLock { cancelOpenedSession }?()
    }

    var serviceName: String {
        switch service {
        case .openAILive: return "OpenAI live"
        case .elevenLabsScribe: return "ElevenLabs Scribe"
        case .assemblyAI: return "AssemblyAI"
        }
    }

    /// The service turning the session down before it's ready.
    var refusalMessage: String {
        switch service {
        case .openAILive: return #"{"type":"error","error":{"code":"invalid_api_key","message":"Incorrect API key"}}"#
        case .elevenLabsScribe: return #"{"message_type":"auth_error","error":"Invalid API key"}"#
        case .assemblyAI: return #"{"type":"Error","error":"Unauthorized"}"#
        }
    }

    /// The service saying the session is ready.
    var readyMessage: String {
        switch service {
        case .openAILive: return #"{"type":"transcription_session.updated"}"#
        case .elevenLabsScribe: return #"{"message_type":"session_started"}"#
        case .assemblyAI: return #"{"type":"Begin"}"#
        }
    }

    var firstReportedError: String? { reportedErrors.first }
    var reportedErrorCount: Int { reportedErrors.count }

    /// Opens the session on the main actor, as a take does, without the test
    /// waiting for it: an open that never ends fails the test's wait instead
    /// of hanging it. `cancelledFirst` cancels the session before it opens,
    /// as a take let go at once can.
    func startOpening(cancelledFirst: Bool = false) {
        let fakeSocket = self.fakeSocket
        let handFiredOpenDeadline = self.handFiredOpenDeadline
        let reportedErrors = self.reportedErrors
        let usageTally = self.usageTally
        let recordError: (Error) -> Void = { error in reportedErrors.record(error.localizedDescription) }
        Task { @MainActor [self] in
            let openSession: () async throws -> Void
            let cancelSession: () -> Void
            switch service {
            case .openAILive:
                let session = OpenAILiveTranscriptionSession(
                    apiKey: "test-key",
                    makeWebSocket: { _ in fakeSocket.madeByTheFactory() },
                    keywords: [],
                    languageCode: nil,
                    scheduleStreamOpenDeadline: handFiredOpenDeadline.schedule,
                    onTranscriptUpdate: { _ in },
                    onCommittedTextUpdate: { _ in },
                    onFinalTranscriptReady: { _, _ in },
                    onError: recordError
                )
                lock.withLock { openedSession = session }
                cancelSession = session.cancel
                openSession = session.open
            case .elevenLabsScribe:
                let session = ElevenLabsScribeTranscriptionSession(
                    apiKey: "test-key",
                    makeWebSocket: { _ in fakeSocket.madeByTheFactory() },
                    keyterms: [],
                    languageCode: nil,
                    model: ElevenLabsScribeProtocol.defaultModel,
                    commitsAtEveryPause: false,
                    scheduleStreamOpenDeadline: handFiredOpenDeadline.schedule,
                    onTranscriptUpdate: { _ in },
                    onCommittedTextUpdate: { _ in },
                    onFinalTranscriptReady: { _, _ in },
                    onError: recordError
                )
                lock.withLock { openedSession = session }
                cancelSession = session.cancel
                openSession = session.open
            case .assemblyAI:
                let session = AssemblyAIStreamingTranscriptionSession(
                    apiKey: "test-key",
                    makeWebSocket: { _ in fakeSocket.madeByTheFactory() },
                    keyterms: [],
                    scheduleStreamOpenDeadline: handFiredOpenDeadline.schedule,
                    usageTally: usageTally,
                    onTranscriptUpdate: { _ in },
                    onCommittedTextUpdate: { _ in },
                    onFinalTranscriptReady: { _ in },
                    onError: recordError
                )
                lock.withLock { openedSession = session }
                cancelSession = session.cancel
                openSession = session.open
            }
            lock.withLock { cancelOpenedSession = cancelSession }
            if cancelledFirst {
                cancelSession()
            }
            do {
                try await openSession()
                lock.withLock { openOutcome = .opened }
            } catch {
                lock.withLock { openOutcome = .failed }
            }
        }
    }

    func waitForTheOpenToEnd() async -> OpenOutcome? {
        for _ in 0..<12_000 {
            if let openOutcome = lock.withLock({ openOutcome }) { return openOutcome }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }

    /// The socket's own close has reached the session and been dealt with:
    /// the cancelled `receive` is delivered while the session is held, then
    /// the session is let go, and it's freed only once the work it queued
    /// for that close (which holds it) has run.
    func waitUntilTheSocketsCloseHasBeenHandled() async -> Bool {
        for _ in 0..<12_000 where !fakeSocket.cancellationWasDelivered {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        guard fakeSocket.cancellationWasDelivered else { return false }
        weak var letGoSession: AnyObject? = lock.withLock { openedSession }
        // The kept cancel holds the session too.
        lock.withLock {
            openedSession = nil
            cancelOpenedSession = nil
        }
        for _ in 0..<12_000 where letGoSession != nil {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return letGoSession == nil
    }
}
