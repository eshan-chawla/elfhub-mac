//
//  OnDeviceVoiceModelLayers.swift
//  elfhub
//
//  The downloaded MLX models (OnDeviceVoiceModelStore / Runtime) as a
//  choice in the speech-to-text and voice layers: "On-device model" in
//  Settings › Models and onboarding. Speech-to-text collects push-to-talk
//  audio and transcribes it with the chosen model when the user lets go;
//  the voice speaks each sentence with the chosen model and voice. Until a
//  model is downloaded and chosen, the layer says what's missing and the
//  voice falls back to Apple's on-device voice.
//

import AVFoundation
import Foundation

/// The one model store and engine the app shares.
@MainActor
final class OnDeviceVoiceModelLayers {
    static let shared = OnDeviceVoiceModelLayers()

    let store = OnDeviceVoiceModelStore()
    private(set) lazy var runtime = OnDeviceVoiceModelRuntime(storageDirectory: store.storageDirectory)

    /// What's missing before a layer can use its model, or nil when ready.
    nonisolated static func unavailableExplanation(
        kind: OnDeviceVoiceModelKind,
        activeModelIdentifier: String?,
        installedModelIdentifiers: Set<String>
    ) -> String? {
        let isSpeechToText = kind == .speechToText
        guard let activeModelIdentifier else {
            return isSpeechToText
                ? String(
                    localized: "Download a speech model below and choose it.",
                    comment: "Settings › Models: no on-device speech model chosen."
                )
                : String(
                    localized: "Download a voice model below and choose it.",
                    comment: "Settings › Models: no on-device voice model chosen."
                )
        }
        guard installedModelIdentifiers.contains(activeModelIdentifier) else {
            return isSpeechToText
                ? String(
                    localized: "The chosen speech model isn't downloaded. Download it again below, or choose another.",
                    comment: "Settings › Models: the chosen on-device speech model is missing."
                )
                : String(
                    localized: "The chosen voice model isn't downloaded. Download it again below, or choose another.",
                    comment: "Settings › Models: the chosen on-device voice model is missing."
                )
        }
        return nil
    }

    func unavailableExplanation(kind: OnDeviceVoiceModelKind) -> String? {
        Self.unavailableExplanation(
            kind: kind,
            activeModelIdentifier: store.activeModelIdentifier(forKind: kind),
            installedModelIdentifiers: Set(store.installedModels.map(\.id))
        )
    }

    func isReady(kind: OnDeviceVoiceModelKind) -> Bool {
        unavailableExplanation(kind: kind) == nil
    }

    /// Frees a layer's model (the layer moved to another service, or its
    /// model was deleted).
    func unloadModel(kind: OnDeviceVoiceModelKind) {
        let runtime = self.runtime
        Task.detached(priority: .utility) { await runtime.unloadModel(ofKind: kind) }
    }

    /// Loads the chosen model ahead of time, so the first sentence or
    /// recording doesn't wait for it (loading takes seconds).
    func prepareActiveModel(kind: OnDeviceVoiceModelKind) {
        guard isReady(kind: kind), let activeModelIdentifier = store.activeModelIdentifier(forKind: kind) else { return }
        let runtime = self.runtime
        Task.detached(priority: .utility) {
            switch kind {
            case .speechToText: try? await runtime.prepareSpeechToTextModel(repositoryIdentifier: activeModelIdentifier)
            case .textToSpeech: try? await runtime.prepareTextToSpeechModel(repositoryIdentifier: activeModelIdentifier)
            }
        }
    }

    /// A voice that speaks with the chosen model (and `voiceIdentifierOverride`
    /// for an elf with its own voice), or nil when it isn't ready.
    func makeSpeechProvider(
        voiceIdentifierOverride: String? = nil,
        usageReporter: @escaping SpeechServiceUsageReporter = SpeechServiceUsageLedger.reportToSharedLedger
    ) -> SpeechSynthesisProvider? {
        guard isReady(kind: .textToSpeech), let activeModelIdentifier = store.activeTextToSpeechModelIdentifier else { return nil }
        // An elf's voice saved for another model isn't passed to this one.
        let availableVoiceIdentifiers = Set(store.availableVoices(forModelIdentifier: activeModelIdentifier).map(\.id))
        let usableVoiceOverride = voiceIdentifierOverride.flatMap { availableVoiceIdentifiers.contains($0) ? $0 : nil }
        let voiceIdentifier = usableVoiceOverride ?? store.voiceIdentifier(forModelIdentifier: activeModelIdentifier)
        let runtime = self.runtime
        return NetworkAudioSpeechSynthesisProvider(synthesizeSpeechAudio: { sentence in
            let synthesizedWAVData = try await runtime.synthesizeWAVData(sentence: sentence, repositoryIdentifier: activeModelIdentifier, voiceIdentifier: voiceIdentifier)
            // Free, but counted so the Usage view shows how much was spoken on this Mac.
            usageReporter(SpeechServiceUsageTarget.onThisMac(.voice, modelIdentifier: activeModelIdentifier).report(characters: sentence.unicodeScalars.count))
            return synthesizedWAVData
        })
    }
}

enum OnDeviceModelTranscriptionError: LocalizedError {
    case notReady(String)

    var errorDescription: String? {
        switch self {
        case let .notReady(explanation): return explanation
        }
    }
}

/// Speech-to-text with the downloaded model chosen in Settings › Models.
final class OnDeviceModelTranscriptionProvider: BuddyTranscriptionProvider {
    let displayName = String(localized: "On-device model", comment: "Speech-to-text choice: a downloaded speech model on this Mac.")
    let requiresSpeechRecognitionPermission = false

    var isConfigured: Bool {
        OnDeviceVoiceModelLayers.shared.isReady(kind: .speechToText)
    }

    var unavailableExplanation: String? {
        OnDeviceVoiceModelLayers.shared.unavailableExplanation(kind: .speechToText)
    }

    func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        let onDeviceVoiceModelLayers = OnDeviceVoiceModelLayers.shared
        guard let activeModelIdentifier = onDeviceVoiceModelLayers.store.activeSpeechToTextModelIdentifier,
              onDeviceVoiceModelLayers.isReady(kind: .speechToText) else {
            throw OnDeviceModelTranscriptionError.notReady(
                unavailableExplanation ?? String(
                    localized: "Choose a speech model in Settings › Models.",
                    comment: "Error when push-to-talk starts with no on-device speech model ready."
                )
            )
        }
        let runtime = onDeviceVoiceModelLayers.runtime
        return OnDeviceModelTranscriptionSession(
            transcribe: { pcm16MonoAudio, sampleRate in
                try await runtime.transcribe(pcm16MonoAudio: pcm16MonoAudio, sampleRate: sampleRate, repositoryIdentifier: activeModelIdentifier)
            },
            onTranscriptUpdate: onTranscriptUpdate,
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )
    }
}

/// How long to wait for an on-device model to transcribe a whole take. Pure,
/// so it can be tested.
nonisolated enum OnDeviceTranscriptionTiming {
    /// 30 s, plus 1 s per 4 s of audio: the model decodes the take in 15 s
    /// pieces only after the key is let go, so an 8-minute take on a slower
    /// Mac needs far more than a fixed 30 s (which ended it empty).
    static func finalTranscriptWaitSeconds(forAudioDurationSeconds audioDurationSeconds: TimeInterval) -> TimeInterval {
        30 + max(0, audioDurationSeconds) / 4
    }
}

/// Collects push-to-talk audio as 16 kHz 16-bit mono and transcribes it all
/// when the user lets go (these models work on a whole recording).
final class OnDeviceModelTranscriptionSession: BuddyStreamingTranscriptionSession {
    static let recordingSampleRate = 16_000
    /// Read when the key is let go, after the last audio arrived: long
    /// recordings on a slow Mac take a while to transcribe.
    var finalTranscriptFallbackDelaySeconds: TimeInterval {
        let bufferedAudioByteCount = stateQueue.sync { bufferedPCM16AudioData.count }
        let bytesPerSecond = Double(Self.recordingSampleRate * MemoryLayout<Int16>.size)
        return OnDeviceTranscriptionTiming.finalTranscriptWaitSeconds(
            forAudioDurationSeconds: Double(bufferedAudioByteCount) / bytesPerSecond
        )
    }

    private let transcribe: (_ pcm16MonoAudio: Data, _ sampleRate: Int) async throws -> String
    private let onTranscriptUpdate: (String) -> Void
    private let onFinalTranscriptReady: (String) -> Void
    private let onError: (Error) -> Void

    private let stateQueue = DispatchQueue(label: "so.elfhub.on-device-model.transcription")
    private let audioPCM16Converter = BuddyPCM16AudioConverter(targetSampleRate: Double(recordingSampleRate))
    private var bufferedPCM16AudioData = Data()
    private var hasRequestedFinalTranscript = false
    private var isCancelled = false
    private var transcriptionTask: Task<Void, Never>?

    init(
        transcribe: @escaping (_ pcm16MonoAudio: Data, _ sampleRate: Int) async throws -> String,
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) {
        self.transcribe = transcribe
        self.onTranscriptUpdate = onTranscriptUpdate
        self.onFinalTranscriptReady = onFinalTranscriptReady
        self.onError = onError
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        guard let audioPCM16Data = audioPCM16Converter.convertToPCM16Data(from: audioBuffer), !audioPCM16Data.isEmpty else { return }
        stateQueue.async {
            guard !self.hasRequestedFinalTranscript, !self.isCancelled else { return }
            self.bufferedPCM16AudioData.append(audioPCM16Data)
        }
    }

    func requestFinalTranscript() {
        let resamplerTailAudioData = audioPCM16Converter.flushRemainingAudio() ?? Data()
        stateQueue.async {
            guard !self.hasRequestedFinalTranscript, !self.isCancelled else { return }
            self.hasRequestedFinalTranscript = true
            self.bufferedPCM16AudioData.append(resamplerTailAudioData)
            let bufferedPCM16AudioData = self.bufferedPCM16AudioData
            self.transcriptionTask = Task { [weak self] in
                await self?.transcribeBufferedAudio(bufferedPCM16AudioData)
            }
        }
    }

    func cancel() {
        stateQueue.async {
            self.isCancelled = true
            self.bufferedPCM16AudioData.removeAll(keepingCapacity: false)
        }
        transcriptionTask?.cancel()
    }

    private func transcribeBufferedAudio(_ bufferedPCM16AudioData: Data) async {
        guard !Task.isCancelled, !stateQueue.sync(execute: { isCancelled }) else { return }
        // Off the main actor: a long take is a lot of samples to look at.
        let recordingSampleRate = Self.recordingSampleRate
        let audiblePieces = await Task.detached(priority: .userInitiated) {
            Self.audiblePieces(ofPCM16Audio: bufferedPCM16AudioData, sampleRate: recordingSampleRate)
        }.value
        // A silent take never reaches the model: Whisper-style models make
        // up words for silence (OnDeviceTranscriptionGuards.swift).
        guard !audiblePieces.isEmpty else {
            guard !stateQueue.sync(execute: { isCancelled }) else { return }
            onFinalTranscriptReady("")
            return
        }
        do {
            let transcriptText = try await transcribeInPieces(audiblePieces)
            guard !stateQueue.sync(execute: { isCancelled }) else { return }
            if !transcriptText.isEmpty {
                onTranscriptUpdate(transcriptText)
            }
            onFinalTranscriptReady(transcriptText)
        } catch {
            guard !stateQueue.sync(execute: { isCancelled }) else { return }
            onError(error)
        }
    }

    /// The take cut at pauses into pieces of at most 15 s (one piece for a
    /// shorter take), leaving out silent pieces.
    nonisolated private static func audiblePieces(ofPCM16Audio recordedPCM16AudioData: Data, sampleRate: Int) -> [Data] {
        let recordedSamples = OnDeviceVoiceAudioConversion.floatSamples(fromPCM16Data: recordedPCM16AudioData)
        let bytesPerSample = MemoryLayout<Int16>.size
        return PauseAwareAudioSplitter.segmentRanges(of: recordedSamples, sampleRate: sampleRate)
            .map { segmentRange in
                recordedPCM16AudioData.subdata(
                    in: (segmentRange.lowerBound * bytesPerSample)..<(segmentRange.upperBound * bytesPerSample)
                )
            }
            .filter { pieceAudioData in
                !pieceAudioData.isEmpty && !AudioSilenceGate.isSilent(pcm16MonoAudio: pieceAudioData, sampleRate: sampleRate)
            }
    }

    /// Each piece decoded in turn, the words joined in order.
    private func transcribeInPieces(_ audiblePieces: [Data]) async throws -> String {
        var pieceTranscripts: [String] = []
        for pieceAudioData in audiblePieces {
            try Task.checkCancellation()
            let pieceTranscript = try await transcribeOnePiece(pieceAudioData)
            // A piece that finishes after the take ended (its wait ran out,
            // or it was cancelled) reports nothing.
            guard !stateQueue.sync(execute: { isCancelled }) else { throw CancellationError() }
            if !pieceTranscript.isEmpty {
                pieceTranscripts.append(pieceTranscript)
                // Reported after each piece, so when the take's wait runs out
                // the words already decoded are kept, not lost with the rest.
                onTranscriptUpdate(pieceTranscripts.joined(separator: " "))
            }
        }
        return pieceTranscripts.joined(separator: " ")
    }

    /// An empty answer to audible speech is tried once more: these models
    /// now and then decode nothing on the first pass.
    private func transcribeOnePiece(_ pieceAudioData: Data) async throws -> String {
        let firstTranscript = OnDeviceTranscriptGuards.cleanedTranscript(
            try await transcribe(pieceAudioData, Self.recordingSampleRate)
        )
        guard firstTranscript.isEmpty else { return firstTranscript }
        try Task.checkCancellation()
        print("[On-device speech] ⚠️ No words for audible speech; trying once more")
        return OnDeviceTranscriptGuards.cleanedTranscript(
            try await transcribe(pieceAudioData, Self.recordingSampleRate)
        )
    }
}
