//
//  HandsFreeTakeTests.swift
//  elfhubTests
//
//  A hands-free sentence goes through the same take as push-to-talk: the
//  speech service gets exactly the audio hands-free hands it (never its own
//  microphone's), and the words are submitted as a turn once it ends. A
//  cancelled sentence submits nothing. A fake speech service stands in; no
//  microphone, permission prompt or network is touched.
//

import AVFoundation
import Foundation
import Testing
@testable import elfhub

/// A speech service that counts the audio it gets and answers with set words.
final class CountingTranscriptionSession: BuddyStreamingTranscriptionSession {
    var finalTranscriptFallbackDelaySeconds: TimeInterval { 5 }
    private(set) var framesReceived: AVAudioFrameCount = 0
    private(set) var isCancelled = false
    var onFinalTranscriptRequested: (() -> Void)?

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        framesReceived += audioBuffer.frameLength
    }

    func requestFinalTranscript() {
        onFinalTranscriptRequested?()
    }

    func cancel() {
        isCancelled = true
    }
}

final class CountingTranscriptionProvider: BuddyTranscriptionProvider {
    let displayName = "Counting"
    let requiresSpeechRecognitionPermission = false
    let isConfigured = true
    let unavailableExplanation: String? = nil
    let session = CountingTranscriptionSession()
    var finalWords = "open my calendar"

    func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        let finalWords = finalWords
        session.onFinalTranscriptRequested = {
            onFinalTranscriptReady(finalWords)
        }
        return session
    }
}

@MainActor
struct HandsFreeTakeTests {

    private func makeManager() -> (BuddyDictationManager, CountingTranscriptionProvider) {
        let buddyDictationManager = BuddyDictationManager()
        let countingTranscriptionProvider = CountingTranscriptionProvider()
        #expect(buddyDictationManager.replaceTranscriptionProvider(countingTranscriptionProvider))
        return (buddyDictationManager, countingTranscriptionProvider)
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @Test func theSentenceAudioReachesTheServiceAndItsWordsBecomeATurn() async {
        let (buddyDictationManager, countingTranscriptionProvider) = makeManager()
        var submittedTranscripts: [String] = []
        let preRollBuffers = [SyntheticSound.pcmBuffer(SyntheticSound.voiceLikeSpeech(seconds: 0.5))]

        let connectingTask = buddyDictationManager.startHandsFreeTake(
            preRollBuffers: preRollBuffers,
            submitTranscript: { submittedTranscripts.append($0) },
            onHeardTextUpdate: { _ in }
        )
        // Set up at once: audio heard before the service connects waits for it.
        #expect(buddyDictationManager.isRecordingForHandsFree)
        buddyDictationManager.appendHandsFreeAudio(SyntheticSound.pcmBuffer(SyntheticSound.voiceLikeSpeech(seconds: 0.25)))
        await connectingTask?.value
        #expect(buddyDictationManager.isRecordingForHandsFree)
        #expect(buddyDictationManager.isDictationInProgress)
        #expect(buddyDictationManager.currentTakePurpose == .elfTurn)

        buddyDictationManager.appendHandsFreeAudio(SyntheticSound.pcmBuffer(SyntheticSound.voiceLikeSpeech(seconds: 1)))
        buddyDictationManager.finishHandsFreeTake()
        await waitUntil { !submittedTranscripts.isEmpty }

        #expect(submittedTranscripts == ["open my calendar"])
        #expect(countingTranscriptionProvider.session.framesReceived == AVAudioFrameCount(1.75 * SyntheticSound.sampleRate))
        #expect(!buddyDictationManager.isDictationInProgress)
    }

    @Test func aCancelledSentenceSubmitsNothing() async {
        let (buddyDictationManager, countingTranscriptionProvider) = makeManager()
        var submittedTranscripts: [String] = []
        await buddyDictationManager.startHandsFreeTake(
            preRollBuffers: [],
            submitTranscript: { submittedTranscripts.append($0) },
            onHeardTextUpdate: { _ in }
        )?.value
        buddyDictationManager.appendHandsFreeAudio(SyntheticSound.pcmBuffer(SyntheticSound.voiceLikeSpeech(seconds: 1)))
        buddyDictationManager.cancelCurrentDictation(preserveDraftText: false)
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(submittedTranscripts.isEmpty)
        #expect(countingTranscriptionProvider.session.isCancelled)
        #expect(!buddyDictationManager.isDictationInProgress)
    }

    @Test func audioAfterTheTakeIsNeverSent() async {
        let (buddyDictationManager, countingTranscriptionProvider) = makeManager()
        await buddyDictationManager.startHandsFreeTake(preRollBuffers: [], submitTranscript: { _ in }, onHeardTextUpdate: { _ in })?.value
        buddyDictationManager.finishHandsFreeTake()
        let framesWhenFinished = countingTranscriptionProvider.session.framesReceived
        buddyDictationManager.appendHandsFreeAudio(SyntheticSound.pcmBuffer(SyntheticSound.voiceLikeSpeech(seconds: 1)))
        #expect(countingTranscriptionProvider.session.framesReceived == framesWhenFinished)
    }

    @Test func aSentenceCancelledBeforeTheServiceConnectsNeverConnects() async {
        let (buddyDictationManager, countingTranscriptionProvider) = makeManager()
        let connectingTask = buddyDictationManager.startHandsFreeTake(preRollBuffers: [], submitTranscript: { _ in }, onHeardTextUpdate: { _ in })
        buddyDictationManager.cancelCurrentDictation(preserveDraftText: false)
        await connectingTask?.value
        #expect(countingTranscriptionProvider.session.onFinalTranscriptRequested == nil, "the service was never started")
        #expect(!buddyDictationManager.isDictationInProgress)
    }

    @Test func aPushToTalkTakeIsntTakenForAHandsFreeOne() async {
        let (buddyDictationManager, _) = makeManager()
        // No take: hands-free audio and a finish go nowhere and start nothing.
        buddyDictationManager.appendHandsFreeAudio(SyntheticSound.pcmBuffer(SyntheticSound.voiceLikeSpeech(seconds: 1)))
        buddyDictationManager.finishHandsFreeTake()
        #expect(!buddyDictationManager.isDictationInProgress)
    }
}
