//
//  SpeechAnalyzerTranscriptionProvider.swift
//  elfhub
//
//  On-device transcription with Apple's SpeechAnalyzer + SpeechTranscriber
//  (macOS 26+). Fully local and private — audio never leaves the Mac — and
//  much more accurate than the older SFSpeechRecognizer, which remains the
//  fallback on earlier macOS versions (AppleSpeechTranscriptionProvider).
//
//  The first use for a language may download Apple's on-device speech model;
//  that is handled transparently before the session starts.
//

import AVFoundation
import Foundation
import Speech

@available(macOS 26, *)
final class SpeechAnalyzerTranscriptionProvider: BuddyTranscriptionProvider {
    let displayName = String(localized: "On-device (Apple)", comment: "Speech-to-text choice: Apple's on-device speech recognition.")
    let requiresSpeechRecognitionPermission = true
    let isConfigured = true
    let unavailableExplanation: String? = nil

    /// The language the user picked in Settings › Models when Apple supports
    /// it, else the Mac's language, else US English.
    private static func transcriptionLocale() async -> Locale {
        if let chosenLanguageCode = SpeechRecognitionLanguageSettings.chosenLanguageCode,
           let chosenLanguageLocale = SpeechRecognitionLanguageSettings.appleRecognitionLocale(
               forLanguageCode: chosenLanguageCode,
               amongSupportedLocales: await SpeechTranscriber.supportedLocales,
               userRegionCode: Locale.current.region?.identifier
           ) {
            return chosenLanguageLocale
        }
        // The Mac's language, not the one elfhub's text is shown in.
        return await SpeechTranscriber.supportedLocale(equivalentTo: MacLanguage.currentLocale)
            ?? Locale(identifier: "en-US")
    }

    /// Downloads Apple's on-device speech model for the user's language
    /// ahead of the first recording (onboarding's Dictate step, and at
    /// launch once set up), so the first press doesn't wait for it. Apple's
    /// own system download, the same one the first recording would start;
    /// nothing when it's installed.
    static func prepareModelInBackground() {
        Task.detached(priority: .utility) {
            let speechTranscriber = SpeechTranscriber(
                locale: await transcriptionLocale(),
                transcriptionOptions: [],
                reportingOptions: [.volatileResults],
                attributeOptions: []
            )
            do {
                if let assetInstallationRequest = try await AssetInventory.assetInstallationRequest(supporting: [speechTranscriber]) {
                    try await assetInstallationRequest.downloadAndInstall()
                }
            } catch {
                print("🎙️ SpeechAnalyzer: couldn't prepare the on-device model ahead of time: \(error)")
            }
        }
    }

    /// Apple's analyzer finalizes stretches of speech as it goes.
    let canCommitTextWhileSpeaking = true

    func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        try await startStreamingSession(
            keyterms: keyterms,
            options: TranscriptionSessionOptions(),
            onTranscriptUpdate: onTranscriptUpdate,
            onCommittedTextUpdate: { _ in },
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )
    }

    /// Finalized results are the committed text; the options change nothing.
    func startStreamingSession(
        keyterms: [String],
        options: TranscriptionSessionOptions,
        onTranscriptUpdate: @escaping (String) -> Void,
        onCommittedTextUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        let transcriptionLocale = await Self.transcriptionLocale()
        let speechTranscriber = SpeechTranscriber(
            locale: transcriptionLocale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        )

        // Download the on-device model for this language if it isn't installed yet.
        if let assetInstallationRequest = try await AssetInventory.assetInstallationRequest(supporting: [speechTranscriber]) {
            try await assetInstallationRequest.downloadAndInstall()
        }

        guard let analyzerAudioFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [speechTranscriber]) else {
            throw AppleSpeechTranscriptionProviderError(message: String(
                localized: "on-device transcription isn't available for this language.",
                comment: "Speech-to-text error: Apple's on-device recognition lacks the chosen language."
            ))
        }

        let transcriptionSession = SpeechAnalyzerTranscriptionSession(
            speechTranscriber: speechTranscriber,
            analyzerAudioFormat: analyzerAudioFormat,
            onTranscriptUpdate: onTranscriptUpdate,
            onCommittedTextUpdate: onCommittedTextUpdate,
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )
        try await transcriptionSession.start()
        return transcriptionSession
    }
}

@available(macOS 26, *)
private final class SpeechAnalyzerTranscriptionSession: BuddyStreamingTranscriptionSession {
    let finalTranscriptFallbackDelaySeconds: TimeInterval = 2.5

    private let speechTranscriber: SpeechTranscriber
    private let speechAnalyzer: SpeechAnalyzer
    private let analyzerAudioFormat: AVAudioFormat
    private let analyzerInputContinuation: AsyncStream<AnalyzerInput>.Continuation
    private let analyzerInputSequence: AsyncStream<AnalyzerInput>
    private let onTranscriptUpdate: (String) -> Void
    /// The finalized text so far, each time more is finalized.
    private let onCommittedTextUpdate: (String) -> Void
    private let onFinalTranscriptReady: (String) -> Void
    private let onError: (Error) -> Void

    /// Converts microphone buffers to the analyzer's format; created from the
    /// first buffer, since the mic format is only known then.
    private var audioConverter: AVAudioConverter?
    private var resultsTask: Task<Void, Never>?
    private let stateLock = NSLock()
    private var finalizedTranscriptText = ""
    private var volatileTranscriptText = ""
    private var hasRequestedFinalTranscript = false
    private var hasDeliveredFinalTranscript = false

    init(
        speechTranscriber: SpeechTranscriber,
        analyzerAudioFormat: AVAudioFormat,
        onTranscriptUpdate: @escaping (String) -> Void,
        onCommittedTextUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) {
        self.speechTranscriber = speechTranscriber
        self.speechAnalyzer = SpeechAnalyzer(modules: [speechTranscriber])
        self.analyzerAudioFormat = analyzerAudioFormat
        self.onTranscriptUpdate = onTranscriptUpdate
        self.onCommittedTextUpdate = onCommittedTextUpdate
        self.onFinalTranscriptReady = onFinalTranscriptReady
        self.onError = onError
        (analyzerInputSequence, analyzerInputContinuation) = AsyncStream<AnalyzerInput>.makeStream()
    }

    func start() async throws {
        resultsTask = Task { [weak self] in
            await self?.consumeTranscriptionResults()
        }
        try await speechAnalyzer.start(inputSequence: analyzerInputSequence)
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        let shouldAcceptAudio = stateLock.withLock { !hasRequestedFinalTranscript }
        guard shouldAcceptAudio, let convertedBuffer = convertToAnalyzerFormat(audioBuffer) else { return }
        analyzerInputContinuation.yield(AnalyzerInput(buffer: convertedBuffer))
    }

    func requestFinalTranscript() {
        let isFirstFinalRequest = stateLock.withLock {
            guard !hasRequestedFinalTranscript else { return false }
            hasRequestedFinalTranscript = true
            return true
        }
        guard isFirstFinalRequest else { return }

        analyzerInputContinuation.finish()
        Task { [speechAnalyzer] in
            // Finalizes everything heard so far; the results stream then ends,
            // which delivers the final transcript.
            try? await speechAnalyzer.finalizeAndFinishThroughEndOfInput()
        }
    }

    func cancel() {
        analyzerInputContinuation.finish()
        resultsTask?.cancel()
        Task { [speechAnalyzer] in
            await speechAnalyzer.cancelAndFinishNow()
        }
    }

    // MARK: - Results

    private func consumeTranscriptionResults() async {
        do {
            for try await transcriptionResult in speechTranscriber.results {
                let resultText = String(transcriptionResult.text.characters)
                let currentTranscriptText = stateLock.withLock {
                    if transcriptionResult.isFinal {
                        finalizedTranscriptText += resultText
                        volatileTranscriptText = ""
                    } else {
                        volatileTranscriptText = resultText
                    }
                    return finalizedTranscriptText + volatileTranscriptText
                }
                onTranscriptUpdate(currentTranscriptText.trimmingCharacters(in: .whitespacesAndNewlines))
                if transcriptionResult.isFinal {
                    let committedText = stateLock.withLock { finalizedTranscriptText }
                    onCommittedTextUpdate(committedText.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
            deliverFinalTranscriptIfNeeded()
        } catch is CancellationError {
            return
        } catch {
            let hasUsableTranscript = stateLock.withLock {
                hasRequestedFinalTranscript
                    && !(finalizedTranscriptText + volatileTranscriptText).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if hasUsableTranscript {
                deliverFinalTranscriptIfNeeded()
            } else {
                onError(error)
            }
        }
    }

    private func deliverFinalTranscriptIfNeeded() {
        let finalTranscriptText: String? = stateLock.withLock {
            guard !hasDeliveredFinalTranscript else { return nil }
            hasDeliveredFinalTranscript = true
            return (finalizedTranscriptText + volatileTranscriptText)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let finalTranscriptText else { return }
        onFinalTranscriptReady(finalTranscriptText)
    }

    // MARK: - Audio conversion

    private func convertToAnalyzerFormat(_ inputBuffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let inputFormat = inputBuffer.format
        if inputFormat == analyzerAudioFormat {
            return inputBuffer
        }

        if audioConverter == nil || audioConverter?.inputFormat != inputFormat {
            audioConverter = AVAudioConverter(from: inputFormat, to: analyzerAudioFormat)
        }
        guard let audioConverter else { return nil }

        let sampleRateRatio = analyzerAudioFormat.sampleRate / inputFormat.sampleRate
        let outputFrameCapacity = AVAudioFrameCount((Double(inputBuffer.frameLength) * sampleRateRatio).rounded(.up)) + 1
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: analyzerAudioFormat, frameCapacity: outputFrameCapacity) else {
            return nil
        }

        var hasProvidedInputBuffer = false
        var conversionError: NSError?
        let conversionStatus = audioConverter.convert(to: outputBuffer, error: &conversionError) { _, inputStatus in
            if hasProvidedInputBuffer {
                inputStatus.pointee = .noDataNow
                return nil
            }
            hasProvidedInputBuffer = true
            inputStatus.pointee = .haveData
            return inputBuffer
        }
        guard conversionStatus != .error, conversionError == nil, outputBuffer.frameLength > 0 else { return nil }
        return outputBuffer
    }
}
