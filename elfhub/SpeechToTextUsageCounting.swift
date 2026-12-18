//
//  SpeechToTextUsageCounting.swift
//  elfhub
//
//  Counts the seconds each speech-to-text service is sent, where the audio
//  is sent, and reports them to the speech usage ledger
//  (`SpeechServiceUsage.swift`): a count, never the audio or its words.
//
//   - A live stream (ElevenLabs Scribe realtime, OpenAI live) bills the
//     audio it's sent: `RecordingFallbackTranscriptionSession` counts each
//     buffer as it reaches the stream, and reports at the end of the take
//     only if the stream opened, so a stream that never opened counts
//     nothing.
//   - AssemblyAI bills the time its connection is open: from the service's
//     "Begin" until the session is cancelled or fails.
//   - An upload (an OpenAI-compatible endpoint, Scribe's batch) is counted
//     by its uploader when the service answers 2xx, so a take sent again
//     from its recording is counted beside its stream.
//   - Apple's recognition and downloaded models run on this Mac: counted,
//     and free (`OnThisMacTranscriptionUsageCountingProvider`).
//

import AVFoundation
import Foundation

/// One speech-to-text session's billed seconds, reported once when it ends.
/// Called from the audio thread, socket callbacks and the main actor, so a
/// lock keeps it whole; counting a buffer is only the lock and an add.
nonisolated final class SpeechToTextSessionTally: @unchecked Sendable {
    /// What the service bills a session for.
    nonisolated enum Billing: Equatable {
        /// The seconds of audio it was sent (Scribe, OpenAI live, models on this Mac).
        case audioSent
        /// The time the connection stayed open, whatever was said (AssemblyAI).
        case connectionOpenTime
    }

    private let target: SpeechServiceUsageTarget
    private let billing: Billing
    private let reporter: SpeechServiceUsageReporter
    /// A clock for the connection's open time. The default is monotonic
    /// (the system's uptime, which doesn't count time asleep), so a change to the wall clock while a
    /// connection is open can't stretch, shrink or drop its count.
    private let now: @Sendable () -> Date

    private let lock = NSLock()
    /// The three below are read and written only while holding `lock`.
    private var audioSecondsSent: Double = 0
    private var connectionOpenedDate: Date?
    private var hasEnded = false

    init(
        target: SpeechServiceUsageTarget,
        billing: Billing,
        reporter: @escaping SpeechServiceUsageReporter,
        now: @escaping @Sendable () -> Date = { Date(timeIntervalSinceReferenceDate: ProcessInfo.processInfo.systemUptime) }
    ) {
        self.target = target
        self.billing = billing
        self.reporter = reporter
        self.now = now
    }

    /// Audio that went to the service. Audio that waited for a connection
    /// and went once it opened counts the same as audio sent after. Audio
    /// counted after the session ended is never reported: the report has gone.
    func countAudioSent(seconds: Double) {
        lock.lock()
        audioSecondsSent += seconds
        lock.unlock()
    }

    func countAudioSent(_ audioBuffer: AVAudioPCMBuffer) {
        let sampleRate = audioBuffer.format.sampleRate
        guard sampleRate > 0 else { return }
        countAudioSent(seconds: Double(audioBuffer.frameLength) / sampleRate)
    }

    /// The service accepted the connection: from here the session is billed.
    /// Only the first call counts, and none after the session ended (a late
    /// "ready" for a session already cancelled or given up on).
    func connectionOpened() {
        // Read before taking the lock, so the lock never waits on the clock.
        let openedDate = now()
        lock.lock()
        defer { lock.unlock() }
        guard !hasEnded, connectionOpenedDate == nil else { return }
        connectionOpenedDate = openedDate
    }

    /// Reports the session's billed seconds, once however many times and
    /// from wherever it's called (a cancel can race the answer or a
    /// failure). Nothing for a connection that never opened, or no seconds.
    func sessionEnded() {
        // Read before taking the lock, like `connectionOpened()`.
        let endedDate = now()
        let reportToSend: SpeechServiceUsageReport? = lock.withLock {
            guard !hasEnded else { return nil }
            hasEnded = true
            guard let connectionOpenedDate else { return nil }
            let billedSeconds: Double
            switch billing {
            case .audioSent:
                billedSeconds = audioSecondsSent
            case .connectionOpenTime:
                billedSeconds = endedDate.timeIntervalSince(connectionOpenedDate)
            }
            guard billedSeconds > 0 else { return nil }
            return SpeechServiceUsageReport(target: target, audioSeconds: billedSeconds, characters: 0)
        }
        // Outside the lock: the reporter is the caller's code.
        if let reportToSend {
            reporter(reportToSend)
        }
    }
}

// MARK: - Which service and model each send is counted under

extension SpeechServiceUsageTarget {
    /// AssemblyAI's streaming model, billed per hour connected.
    static let assemblyAIStream = SpeechServiceUsageTarget(
        layer: .speechToText,
        providerIdentity: .service(.assemblyAI),
        modelIdentifier: PriceListModelMatching.normalizedModelIdentifier(AssemblyAIStreamingTranscriptionSession.speechModelIdentifier)
    )

    /// OpenAI's live transcription socket (gpt-live-transcribe).
    static let openAILiveStream = SpeechServiceUsageTarget(
        layer: .speechToText,
        providerIdentity: .service(.openAI),
        modelIdentifier: PriceListModelMatching.normalizedModelIdentifier(OpenAILiveTranscriptionProtocol.modelName)
    )

    /// ElevenLabs Scribe's realtime socket, with the model the take used.
    static func elevenLabsScribeStream(model: ElevenLabsScribeProtocol.Model) -> SpeechServiceUsageTarget {
        SpeechServiceUsageTarget(
            layer: .speechToText,
            providerIdentity: .service(.elevenLabs),
            modelIdentifier: PriceListModelMatching.normalizedModelIdentifier(model.rawValue)
        )
    }

    /// ElevenLabs Scribe's batch endpoint (a take's recording, or Dictate with Scribe v3).
    static let elevenLabsScribeBatch = SpeechServiceUsageTarget(
        layer: .speechToText,
        providerIdentity: .service(.elevenLabs),
        modelIdentifier: PriceListModelMatching.normalizedModelIdentifier(ElevenLabsScribeBatch.modelIdentifier)
    )
}

// MARK: - Recognition on this Mac

/// A speech-to-text provider that runs on this Mac (Apple's recognition or a
/// downloaded model) with its seconds counted, as free. Everything it says
/// and does is the wrapped provider's own; only the audio is counted.
final class OnThisMacTranscriptionUsageCountingProvider: BuddyTranscriptionProvider {
    private let wrappedProvider: any BuddyTranscriptionProvider
    private let usageTarget: SpeechServiceUsageTarget
    private let reporter: SpeechServiceUsageReporter

    init(
        wrapping wrappedProvider: any BuddyTranscriptionProvider,
        modelIdentifier: String,
        reporter: @escaping SpeechServiceUsageReporter = SpeechServiceUsageLedger.reportToSharedLedger
    ) {
        self.wrappedProvider = wrappedProvider
        self.usageTarget = .onThisMac(.speechToText, modelIdentifier: modelIdentifier)
        self.reporter = reporter
    }

    var displayName: String { wrappedProvider.displayName }
    var requiresSpeechRecognitionPermission: Bool { wrappedProvider.requiresSpeechRecognitionPermission }
    var isConfigured: Bool { wrappedProvider.isConfigured }
    var unavailableExplanation: String? { wrappedProvider.unavailableExplanation }
    var canCommitTextWhileSpeaking: Bool { wrappedProvider.canCommitTextWhileSpeaking }

    func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        let usageTally = SpeechToTextSessionTally(target: usageTarget, billing: .audioSent, reporter: reporter)
        let wrappedSession = try await wrappedProvider.startStreamingSession(
            keyterms: keyterms,
            onTranscriptUpdate: onTranscriptUpdate,
            onFinalTranscriptReady: { transcriptText in
                usageTally.sessionEnded()
                onFinalTranscriptReady(transcriptText)
            },
            onError: { error in
                usageTally.sessionEnded()
                onError(error)
            }
        )
        return OnThisMacTranscriptionUsageCountingSession(wrappedSession: wrappedSession, usageTally: usageTally)
    }

    func startStreamingSession(
        keyterms: [String],
        options: TranscriptionSessionOptions,
        onTranscriptUpdate: @escaping (String) -> Void,
        onCommittedTextUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        let usageTally = SpeechToTextSessionTally(target: usageTarget, billing: .audioSent, reporter: reporter)
        let wrappedSession = try await wrappedProvider.startStreamingSession(
            keyterms: keyterms,
            options: options,
            onTranscriptUpdate: onTranscriptUpdate,
            onCommittedTextUpdate: onCommittedTextUpdate,
            onFinalTranscriptReady: { transcriptText in
                usageTally.sessionEnded()
                onFinalTranscriptReady(transcriptText)
            },
            onError: { error in
                usageTally.sessionEnded()
                onError(error)
            }
        )
        return OnThisMacTranscriptionUsageCountingSession(wrappedSession: wrappedSession, usageTally: usageTally)
    }
}

/// The wrapped session with its audio counted: each buffer handed to it from
/// its start until it's cancelled, answers or fails.
private final class OnThisMacTranscriptionUsageCountingSession: BuddyStreamingTranscriptionSession {
    private let wrappedSession: any BuddyStreamingTranscriptionSession
    private let usageTally: SpeechToTextSessionTally

    init(wrappedSession: any BuddyStreamingTranscriptionSession, usageTally: SpeechToTextSessionTally) {
        self.wrappedSession = wrappedSession
        self.usageTally = usageTally
        // Nothing to connect to on this Mac: the session is open once it started.
        usageTally.connectionOpened()
    }

    var finalTranscriptFallbackDelaySeconds: TimeInterval {
        wrappedSession.finalTranscriptFallbackDelaySeconds
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        usageTally.countAudioSent(audioBuffer)
        wrappedSession.appendAudioBuffer(audioBuffer)
    }

    func requestFinalTranscript() {
        wrappedSession.requestFinalTranscript()
    }

    func cancel() {
        usageTally.sessionEnded()
        wrappedSession.cancel()
    }

    func provideTextBeforeSpeech(_ textBeforeSpeech: String) {
        wrappedSession.provideTextBeforeSpeech(textBeforeSpeech)
    }
}
