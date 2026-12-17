//
//  SpeechToTextUsageCountingTests.swift
//  elfhubTests
//
//  Speech-to-text seconds counted where the audio is sent: a live stream's
//  audio only once it opened (and reported once, however its end races), a
//  stream that never opened counting nothing, AssemblyAI billed for the time
//  it stayed connected, a take's recording sent again counted beside its
//  stream, a silent take neither sent nor counted, Apple's and downloaded
//  models counted as free on this Mac, and the service and model each send
//  is counted under. Reports go to a capturing reporter, never the shared
//  ledger, and every session runs over fakes: nothing reaches the network.
//

import AVFoundation
import Foundation
import Testing
@testable import elfhub

/// A clock the test moves by hand. Lock-protected: a tally reads it on a
/// socket's queue while the test moves it.
final class SettableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var currentDate: Date

    init(start: Date) {
        currentDate = start
    }

    var now: @Sendable () -> Date {
        { [self] in lock.withLock { currentDate } }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { currentDate = currentDate.addingTimeInterval(seconds) }
    }
}

/// Stands in for Apple's recognition: makes a session that does nothing,
/// and keeps its callbacks so the test can answer or fail it.
private final class DoNothingTranscriptionProvider: BuddyTranscriptionProvider, @unchecked Sendable {
    let displayName = "Test recognition"
    let requiresSpeechRecognitionPermission = true
    let isConfigured = true
    let unavailableExplanation: String? = nil
    let canCommitTextWhileSpeaking = true

    private let lock = NSLock()
    private var latestOnFinalTranscriptReady: ((String) -> Void)?
    private var latestOnError: ((Error) -> Void)?

    func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        lock.withLock {
            latestOnFinalTranscriptReady = onFinalTranscriptReady
            latestOnError = onError
        }
        return DoNothingTranscriptionSession()
    }

    func answer(_ transcriptText: String) {
        lock.withLock { latestOnFinalTranscriptReady }?(transcriptText)
    }

    func fail() {
        lock.withLock { latestOnError }?(NSError(domain: "test", code: 3))
    }
}

private final class DoNothingTranscriptionSession: BuddyStreamingTranscriptionSession {
    let finalTranscriptFallbackDelaySeconds: TimeInterval = 1
    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {}
    func requestFinalTranscript() {}
    func cancel() {}
}

/// `seconds` of 16 kHz mono audio: a 220 Hz tone, or silence at amplitude 0.
private func testAudioBuffer(seconds: Double, amplitude: Double = 0.3) -> AVAudioPCMBuffer {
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

/// `seconds` of silent 16 kHz 16-bit mono audio, as a take's recording.
private func silentPCM16Audio(seconds: Double) -> Data {
    Data(count: Int(seconds * Double(TakeRecording.sampleRate)) * 2)
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct SpeechToTextUsageCountingTests {

    private func makeTally(
        billing: SpeechToTextSessionTally.Billing,
        now: @escaping @Sendable () -> Date = { Date() }
    ) -> (SpeechToTextSessionTally, CapturedSpeechUsageReports) {
        let reports = CapturedSpeechUsageReports()
        let tally = SpeechToTextSessionTally(target: .openAILiveStream, billing: billing, reporter: reports.reporter, now: now)
        return (tally, reports)
    }

    /// The reports once at least `expectedCount` are in (sessions report from their own queues).
    private func waitForReports(_ reports: CapturedSpeechUsageReports, count expectedCount: Int) async -> [SpeechServiceUsageReport] {
        for _ in 0..<3_000 {
            if reports.all.count >= expectedCount { return reports.all }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return reports.all
    }

    /// Reading the wait runs on the take's queue, after the work queued
    /// before it (the cancel): whatever it was going to report, it has.
    private func waitUntilTheTakesQueuedWorkHasRun(_ session: RecordingFallbackTranscriptionSession) {
        _ = session.finalTranscriptFallbackDelaySeconds
    }

    // MARK: The tally

    @Test func audioSentIsReportedOnceTheConnectionOpened() {
        let (tally, reports) = makeTally(billing: .audioSent)
        tally.countAudioSent(seconds: 1.5)          // waited while the stream opened
        tally.connectionOpened()
        tally.countAudioSent(seconds: 2.0)
        tally.sessionEnded(); tally.sessionEnded()
        #expect(reports.all.map(\.audioSeconds) == [3.5])
        #expect(reports.all.first?.target == .openAILiveStream)
        #expect(reports.all.first?.characters == 0)
    }

    @Test func audioForAConnectionThatNeverOpenedIsNotReported() {
        let (tally, reports) = makeTally(billing: .audioSent)
        tally.countAudioSent(seconds: 4)
        tally.sessionEnded()
        #expect(reports.all.isEmpty)
    }

    @Test func aConnectionIsBilledForTheTimeItStayedOpen() {
        let clock = SettableClock(start: Date(timeIntervalSince1970: 1_000))
        let (tally, reports) = makeTally(billing: .connectionOpenTime, now: clock.now)
        tally.connectionOpened()
        tally.countAudioSent(seconds: 1)            // ignored for this billing
        clock.advance(by: 6.5)
        tally.sessionEnded()
        #expect(reports.all.map(\.audioSeconds) == [6.5])
    }

    @Test func aSessionEndedBeforeItOpenedNeverReports() {
        let clock = SettableClock(start: Date(timeIntervalSince1970: 1_000))
        let (tally, reports) = makeTally(billing: .connectionOpenTime, now: clock.now)
        tally.sessionEnded()
        // A late "ready" from a session already cancelled or given up on.
        tally.connectionOpened()
        clock.advance(by: 3)
        tally.sessionEnded()
        #expect(reports.all.isEmpty)
    }

    @Test func noSecondsReportNothing() {
        let (tally, reports) = makeTally(billing: .audioSent)
        tally.connectionOpened()
        tally.sessionEnded()
        #expect(reports.all.isEmpty)
    }

    @Test func buffersFromEveryThreadAreCountedAndRacingEndsReportOnce() {
        let (tally, reports) = makeTally(billing: .audioSent)
        tally.connectionOpened()
        DispatchQueue.concurrentPerform(iterations: 1_000) { _ in
            tally.countAudioSent(seconds: 0.01)
        }
        // A cancel racing the answer and a failure.
        DispatchQueue.concurrentPerform(iterations: 50) { _ in
            tally.sessionEnded()
        }
        #expect(reports.all.count == 1)
        #expect(abs((reports.all.first?.audioSeconds ?? 0) - 10) < 1e-6)
    }

    @Test func aBufferIsCountedByItsFramesAndSampleRate() {
        let (tally, reports) = makeTally(billing: .audioSent)
        tally.connectionOpened()
        tally.countAudioSent(testAudioBuffer(seconds: 1.25))
        let fortyEightKilohertzFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let tapBuffer = AVAudioPCMBuffer(pcmFormat: fortyEightKilohertzFormat, frameCapacity: 24_000)!
        tapBuffer.frameLength = 24_000
        tally.countAudioSent(tapBuffer)
        tally.sessionEnded()
        #expect(abs((reports.all.first?.audioSeconds ?? 0) - 1.75) < 1e-9)
    }

    // MARK: Live streams and the recording behind them

    @Test func aFailedStreamsSecondsAreCountedBesideItsUpload() async throws {
        let reports = CapturedSpeechUsageReports()
        let streamTally = SpeechToTextSessionTally(
            target: .elevenLabsScribeStream(model: .scribeV3Live),
            billing: .audioSent,
            reporter: reports.reporter
        )
        let harness = FallbackHarness(recordingTranscript: "from the recording", streamUsageTally: streamTally)
        let session = await harness.start()
        harness.feedAudibleSpeech(into: session, seconds: 3)
        // The stream opened and the 3 s went to it.
        #expect(await harness.waitUntilTheStreamReceived(seconds: 3))
        harness.innerSession.failStream()
        // Heard after the stream failed: kept in the recording, never sent to the stream.
        harness.feedAudibleSpeech(into: session, seconds: 1)
        session.requestFinalTranscript()
        #expect(await harness.waitForFinalTranscript() == "from the recording")
        session.cancel()
        waitUntilTheTakesQueuedWorkHasRun(session)

        #expect(reports.all.count == 1)
        #expect(reports.all.first?.target == .elevenLabsScribeStream(model: .scribeV3Live))
        #expect(abs((reports.all.first?.audioSeconds ?? 0) - 3) < 0.05)
        #expect(abs(harness.innerSession.receivedAudioSeconds - 3) < 0.05, "what was counted is what reached the stream")
        #expect(harness.recordingTranscriptionCount == 1)   // the upload, counted by ElevenLabsScribeBatchTranscriber
    }

    @Test func aStreamThatNeverOpenedCountsNothing() async throws {
        let reports = CapturedSpeechUsageReports()
        let streamTally = SpeechToTextSessionTally(target: .openAILiveStream, billing: .audioSent, reporter: reports.reporter)
        let harness = FallbackHarness(recordingTranscript: "transcribed anyway", streamFailsToStart: true, streamUsageTally: streamTally)
        let session = await harness.start()
        harness.feedAudibleSpeech(into: session, seconds: 3)
        session.requestFinalTranscript()
        #expect(await harness.waitForFinalTranscript() == "transcribed anyway")
        session.cancel()
        waitUntilTheTakesQueuedWorkHasRun(session)

        #expect(reports.all.isEmpty)
        #expect(harness.innerSession.receivedAudioSeconds == 0)
        #expect(harness.recordingTranscriptionCount == 1)
    }

    @Test func aStreamThatAnswersCountsTheAudioItWasSent() async throws {
        let reports = CapturedSpeechUsageReports()
        let streamTally = SpeechToTextSessionTally(target: .openAILiveStream, billing: .audioSent, reporter: reports.reporter)
        let harness = FallbackHarness(recordingTranscript: "never used", streamUsageTally: streamTally)
        let session = await harness.start()
        harness.feedAudibleSpeech(into: session, seconds: 2)
        #expect(await harness.waitUntilTheStreamReceived(seconds: 2))
        session.requestFinalTranscript()
        harness.innerSession.answer("the stream's words")
        #expect(await harness.waitForFinalTranscript() == "the stream's words")
        session.cancel()
        waitUntilTheTakesQueuedWorkHasRun(session)

        #expect(reports.all.count == 1)
        #expect(abs((reports.all.first?.audioSeconds ?? 0) - 2) < 0.05)
        #expect(harness.recordingTranscriptionCount == 0)
    }

    @Test func anAssemblyAISessionIsBilledFromReadyToClose() async throws {
        let clock = SettableClock(start: Date(timeIntervalSince1970: 1_000))
        let reports = CapturedSpeechUsageReports()
        let usageTally = SpeechToTextSessionTally(
            target: .assemblyAIStream,
            billing: .connectionOpenTime,
            reporter: reports.reporter,
            now: clock.now
        )
        let liveSession = LiveSessionUnderTest(service: .assemblyAI, usageTally: usageTally)
        liveSession.serviceSaysItIsReady()
        liveSession.startOpening()
        let openOutcome = try #require(await liveSession.waitForTheOpenToEnd())
        #expect(openOutcome == .opened)
        clock.advance(by: 4)
        liveSession.cancel()
        // The socket's own close afterwards is no second report.
        try #require(await liveSession.waitUntilTheSocketsCloseHasBeenHandled())

        #expect(reports.all.map(\.audioSeconds) == [4])
        #expect(reports.all.first?.target == .assemblyAIStream)
    }

    @Test func anAssemblyAISessionRefusedBeforeItWasReadyIsNotBilled() async throws {
        let reports = CapturedSpeechUsageReports()
        let usageTally = SpeechToTextSessionTally(target: .assemblyAIStream, billing: .connectionOpenTime, reporter: reports.reporter)
        let liveSession = LiveSessionUnderTest(service: .assemblyAI, usageTally: usageTally)
        liveSession.startOpening()
        try #require(await liveSession.handFiredOpenDeadline.waitUntilScheduled())
        liveSession.handFiredOpenDeadline.passTheDeadline()
        let openOutcome = try #require(await liveSession.waitForTheOpenToEnd())
        #expect(openOutcome == .failed)
        try #require(await liveSession.waitUntilTheSocketsCloseHasBeenHandled())
        #expect(reports.all.isEmpty)
    }

    // MARK: Uploads

    @Test func aSilentTakeIsNeitherUploadedNorCounted() async throws {
        let reports = CapturedSpeechUsageReports()
        let openAITranscribe = try #require(
            SpeechServiceUsageTarget.speechToTextEndpoint(baseURL: "https://api.openai.com/v1", modelName: "gpt-transcribe")
        )
        let transcriptDelivered = CapturedTranscripts()
        // An address nothing listens on: the silent take never gets that far.
        let uploadSession = OpenAIAudioTranscriptionSession(
            transcriptionsEndpointURL: URL(string: "http://localhost:1/v1/audio/transcriptions")!,
            apiKey: nil,
            modelName: "gpt-transcribe",
            keyterms: [],
            languageCode: nil,
            usageTarget: openAITranscribe,
            usageReporter: reports.reporter,
            onTranscriptUpdate: { _ in },
            onFinalTranscriptReady: { transcriptText in transcriptDelivered.record(transcriptText) },
            onError: { error in transcriptDelivered.record("error: \(error.localizedDescription)") }
        )
        uploadSession.appendAudioBuffer(testAudioBuffer(seconds: 1, amplitude: 0))
        uploadSession.requestFinalTranscript()
        #expect(await transcriptDelivered.waitForFirst() == "")
        uploadSession.cancel()

        let batchTranscriber = ElevenLabsScribeBatchTranscriber(apiKey: "test-key", usageReporter: reports.reporter)
        let batchTranscript = try await batchTranscriber.transcribe(pcm16AudioData: silentPCM16Audio(seconds: 2), keyterms: [], languageCode: nil)
        #expect(batchTranscript == "")

        #expect(reports.all.isEmpty)
    }

    @Test func eachSpeechServiceReportsUnderItsProvider() {
        #expect(SpeechServiceUsageTarget.assemblyAIStream.providerIdentity == .service(.assemblyAI))
        #expect(SpeechServiceUsageTarget.assemblyAIStream.modelIdentifier == "u3-rt-pro")
        #expect(SpeechServiceUsageTarget.openAILiveStream.providerIdentity == .service(.openAI))
        #expect(SpeechServiceUsageTarget.openAILiveStream.modelIdentifier == "gpt-live-transcribe")
        #expect(SpeechServiceUsageTarget.elevenLabsScribeBatch.providerIdentity == .service(.elevenLabs))
        #expect(SpeechServiceUsageTarget.elevenLabsScribeBatch.modelIdentifier == "scribe_v3")
        #expect(SpeechServiceUsageTarget.elevenLabsScribeStream(model: .scribeV2Realtime).modelIdentifier == "scribe_v2_realtime")
        #expect(SpeechServiceUsageTarget.elevenLabsScribeStream(model: .scribeV3Live).modelIdentifier == "scribe_v3_live")
        let allTargets: [SpeechServiceUsageTarget] = [
            .assemblyAIStream, .openAILiveStream, .elevenLabsScribeBatch, .elevenLabsScribeStream(model: .scribeV3Live),
        ]
        #expect(allTargets.allSatisfy { $0.layer == .speechToText })
        // Each is on the bundled price list.
        #expect(allTargets.allSatisfy {
            SpeechServicePricing.price($0.report(audioSeconds: 60), priceList: .bundled).source == .priceList
        })
    }

    // MARK: On this Mac

    @Test func appleRecognitionCountsItsAudioAsFreeOnThisMac() async throws {
        let reports = CapturedSpeechUsageReports()
        let countingProvider = OnThisMacTranscriptionUsageCountingProvider(
            wrapping: DoNothingTranscriptionProvider(),
            modelIdentifier: SpeechServiceUsageTarget.appleOnDeviceModelIdentifier,
            reporter: reports.reporter
        )
        let session = try await countingProvider.startStreamingSession(
            keyterms: [],
            onTranscriptUpdate: { _ in },
            onFinalTranscriptReady: { _ in },
            onError: { _ in }
        )
        session.appendAudioBuffer(testAudioBuffer(seconds: 2))
        session.cancel()

        let report = try #require(reports.all.first)
        #expect(reports.all.count == 1)
        #expect(report.target == .onThisMac(.speechToText, modelIdentifier: "apple-on-device"))
        #expect(abs(report.audioSeconds - 2) < 0.001)
        #expect(SpeechServicePricing.price(report, priceList: .bundled).source == .onThisMac)
    }

    @Test func anOnThisMacSessionEndsAtItsAnswerOrError() async throws {
        let reports = CapturedSpeechUsageReports()
        let testProvider = DoNothingTranscriptionProvider()
        let countingProvider = OnThisMacTranscriptionUsageCountingProvider(
            wrapping: testProvider,
            modelIdentifier: "mlx-community/Whisper-Large-v3-Turbo",
            reporter: reports.reporter
        )
        let answeredTranscripts = CapturedTranscripts()
        let answeredSession = try await countingProvider.startStreamingSession(
            keyterms: [],
            options: TranscriptionSessionOptions(),
            onTranscriptUpdate: { _ in },
            onCommittedTextUpdate: { _ in },
            onFinalTranscriptReady: { transcriptText in answeredTranscripts.record(transcriptText) },
            onError: { _ in }
        )
        answeredSession.appendAudioBuffer(testAudioBuffer(seconds: 1))
        testProvider.answer("the words")
        // Audio after the answer, and the take's cancel, add nothing.
        answeredSession.appendAudioBuffer(testAudioBuffer(seconds: 1))
        answeredSession.cancel()
        #expect(answeredTranscripts.all == ["the words"], "the answer still reaches the take")
        #expect(reports.all.map(\.audioSeconds) == [1])
        #expect(reports.all.first?.target == .onThisMac(.speechToText, modelIdentifier: "mlx-community/whisper-large-v3-turbo"))

        let failedErrors = CapturedTranscripts()
        let failedSession = try await countingProvider.startStreamingSession(
            keyterms: [],
            onTranscriptUpdate: { _ in },
            onFinalTranscriptReady: { _ in },
            onError: { error in failedErrors.record(error.localizedDescription) }
        )
        failedSession.appendAudioBuffer(testAudioBuffer(seconds: 0.5))
        testProvider.fail()
        failedSession.cancel()
        #expect(failedErrors.all.count == 1, "the error still reaches the take")
        #expect(reports.all.map(\.audioSeconds) == [1, 0.5])
    }

    @Test func theOnThisMacWrapperKeepsWhatItsProviderSays() {
        let countingProvider = OnThisMacTranscriptionUsageCountingProvider(
            wrapping: DoNothingTranscriptionProvider(),
            modelIdentifier: SpeechServiceUsageTarget.appleOnDeviceModelIdentifier,
            reporter: { _ in }
        )
        #expect(countingProvider.displayName == "Test recognition")
        #expect(countingProvider.requiresSpeechRecognitionPermission)
        #expect(countingProvider.isConfigured)
        #expect(countingProvider.unavailableExplanation == nil)
        #expect(countingProvider.canCommitTextWhileSpeaking, "not the protocol's default of false")

        let appleProvider = BuddyTranscriptionProviderFactory.makeProvider(for: .appleOnDevice)
        #expect(appleProvider is OnThisMacTranscriptionUsageCountingProvider)
        #expect(appleProvider.displayName == BuddyTranscriptionProviderFactory.makeAppleOnDeviceProvider().displayName)
        #expect(appleProvider.requiresSpeechRecognitionPermission)
    }
}

/// Transcripts (or error messages) a session handed over, in order.
private final class CapturedTranscripts: @unchecked Sendable {
    private let lock = NSLock()
    private var capturedTexts: [String] = []

    func record(_ text: String) { lock.withLock { capturedTexts.append(text) } }
    var all: [String] { lock.withLock { capturedTexts } }

    func waitForFirst() async -> String? {
        for _ in 0..<3_000 {
            if let firstText = all.first { return firstText }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }
}
