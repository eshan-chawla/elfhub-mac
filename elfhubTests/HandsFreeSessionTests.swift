//
//  HandsFreeSessionTests.swift
//  elfhubTests
//
//  Hands-free mode as a state machine, with a fake microphone, a fake
//  speech-to-text sink that counts the frames it is sent, a hand-driven
//  clock and a fake lock watcher: the real microphone and network are never
//  touched. The mode is never on without its indicator; audio goes to the
//  speech service only while speech is detected; speaking over a reply stops
//  it; the mode ends after two quiet minutes, on lock or sleep, at a spend
//  limit and in text-only mode; without echo cancelling on speakers it asks
//  for headphones instead of starting.
//

import AVFoundation
import Combine
import CoreAudio
import Foundation
import Testing
@testable import elfhub

/// One ordered record of what happened, across the microphone and the
/// indicator, so a test can check which came first.
@MainActor
final class HandsFreeTestLog {
    private(set) var entries: [String] = []
    func add(_ entry: String) { entries.append(entry) }
}

@MainActor
final class FakeHandsFreeMicrophone: HandsFreeMicrophone {
    let log: HandsFreeTestLog
    /// Whether the system's echo cancelling would turn on.
    var echoCancellingIsAvailable = true
    /// Headphones by default: hands-free's default is headphones only.
    var outputIsHeadphones = true
    var failsToOpen = false
    private(set) var isOpen = false
    private(set) var openCount = 0
    private var onAudio: ((AVAudioPCMBuffer) -> Void)?

    init(log: HandsFreeTestLog) { self.log = log }

    func open(requestingEchoCancelling: Bool, onAudio: @escaping @MainActor (AVAudioPCMBuffer) -> Void) throws -> Bool {
        if failsToOpen { throw HandsFreeTestError.microphoneRefused }
        isOpen = true
        openCount += 1
        self.onAudio = onAudio
        log.add(requestingEchoCancelling ? "microphone opened with echo cancelling requested" : "microphone opened")
        return requestingEchoCancelling && echoCancellingIsAvailable
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        onAudio = nil
        log.add("microphone closed")
    }

    func isOutputLikelyHeadphones() -> Bool { outputIsHeadphones }

    /// As if the microphone heard these samples, in 20 ms buffers.
    func hear(_ samples: [Float]) {
        for chunk in SyntheticSound.chunks(samples) {
            onAudio?(SyntheticSound.pcmBuffer(chunk))
        }
    }
}

enum HandsFreeTestError: Error {
    case microphoneRefused
}

/// The speech-to-text side: counts what it was sent.
@MainActor
final class FakeHandsFreeUtteranceSink: HandsFreeUtteranceSink {
    var isReadyForUtterance = true
    private(set) var framesSent: AVAudioFrameCount = 0
    private(set) var utterancesBegun = 0
    private(set) var utterancesFinished = 0
    private(set) var utterancesCancelled = 0
    private(set) var isUtteranceOpen = false

    func beginUtterance(preRollBuffers: [AVAudioPCMBuffer]) {
        utterancesBegun += 1
        isUtteranceOpen = true
        framesSent += preRollBuffers.reduce(0) { $0 + $1.frameLength }
    }

    func appendUtteranceAudio(_ buffer: AVAudioPCMBuffer) {
        // Audio after the end would be a leak: never counted silently.
        precondition(isUtteranceOpen, "audio sent outside an utterance")
        framesSent += buffer.frameLength
    }

    func finishUtterance() {
        utterancesFinished += 1
        isUtteranceOpen = false
    }

    func cancelUtterance() {
        utterancesCancelled += 1
        isUtteranceOpen = false
    }
}

@MainActor
final class ManualHandsFreeClock {
    var uptimeSeconds: TimeInterval = 1000
    private var tickAction: (@MainActor () -> Void)?
    var isTicking: Bool { tickAction != nil }

    func startTicking(every intervalSeconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        tickAction = action
        return { [weak self] in self?.tickAction = nil }
    }

    /// Moves time on, then lets the session's timer fire once.
    func advance(bySeconds seconds: TimeInterval) {
        uptimeSeconds += seconds
        tickAction?()
    }
}

@MainActor
struct HandsFreeSessionTests {

    /// Everything a test needs, wired the way CompanionManager wires the real ones.
    @MainActor
    final class Harness {
        let log = HandsFreeTestLog()
        let companionEventBus = CompanionEventBus()
        let microphone: FakeHandsFreeMicrophone
        let sink = FakeHandsFreeUtteranceSink()
        let clock = ManualHandsFreeClock()
        let screenWatcher = FakeComputerUseWakeGuard()
        let session: HandsFreeSession
        private(set) var indicatorIsOn = false
        private(set) var hints: [String] = []
        private(set) var replyStopCount = 0
        var replyIsPlaying = false
        var speechToTextRefusalText: String?
        var utteranceIsAllowed = true
        var voiceInputIsEnabled = true
        var indicatorSurfaceIsAvailable = true
        var microphoneIsNeededElsewhere = false
        private var eventSubscription: AnyCancellable?

        init(configuration: HandsFreeConfiguration = .standard) {
            microphone = FakeHandsFreeMicrophone(log: log)
            session = HandsFreeSession(
                microphone: microphone,
                utteranceSink: sink,
                companionEventBus: companionEventBus,
                screenWatcher: screenWatcher,
                configuration: configuration,
                currentUptimeSeconds: { [clock] in clock.uptimeSeconds },
                startRepeatingTimer: { [clock] intervalSeconds, action in clock.startTicking(every: intervalSeconds, action) }
            )
            // Synchronous: the order of events against the microphone is what's checked.
            eventSubscription = companionEventBus.events.sink { [weak self] event in
                guard let self else { return }
                switch event {
                case let .handsFreeModeChanged(isOn):
                    self.indicatorIsOn = isOn
                    self.log.add(isOn ? "indicator on" : "indicator off")
                case let .hintRequested(hintText):
                    self.hints.append(hintText)
                default:
                    break
                }
            }
            session.speechToTextRefusalText = { [weak self] in self?.speechToTextRefusalText }
            session.isUtteranceAllowedNow = { [weak self] in self?.utteranceIsAllowed ?? false }
            session.isReplySpeechPlaying = { [weak self] in self?.replyIsPlaying ?? false }
            session.stopReplyVoiceForUserSpeech = { [weak self] in self?.replyStopCount += 1 }
            session.isVoiceInputEnabled = { [weak self] in self?.voiceInputIsEnabled ?? false }
            session.isIndicatorSurfaceAvailable = { [weak self] in self?.indicatorSurfaceIsAvailable ?? false }
            session.isMicrophoneNeededElsewhere = { [weak self] in self?.microphoneIsNeededElsewhere ?? true }
        }

        /// The rule every step must keep: the mode is on exactly when its
        /// indicator is, and the microphone is never open without both.
        func expectIndicatorMatchesTheMode(sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(indicatorIsOn == session.isOn, sourceLocation: sourceLocation)
            if microphone.isOpen {
                #expect(session.isOn && indicatorIsOn, sourceLocation: sourceLocation)
            }
        }

        static let sentence = SyntheticSound.roomTone(seconds: 1) + SyntheticSound.voiceLikeSpeech(seconds: 2) + SyntheticSound.roomTone(seconds: 2)
    }

    // MARK: Starting

    @Test func theIndicatorComesOnBeforeTheMicrophoneOpens() {
        let harness = Harness()
        #expect(harness.session.start() == .started)
        #expect(harness.session.state == .listening)
        #expect(harness.log.entries == ["indicator on", "microphone opened"])
        #expect(harness.clock.isTicking)
        #expect(harness.screenWatcher.isWatching)
        harness.expectIndicatorMatchesTheMode()
    }

    @Test func itIsOffUntilTheUserStartsIt() {
        let harness = Harness()
        #expect(!harness.session.isOn)
        #expect(harness.session.state == .off)
        #expect(harness.microphone.openCount == 0)
    }

    @Test func turningItOffClosesTheMicrophoneBeforeTheIndicatorGoesOut() {
        let harness = Harness()
        _ = harness.session.start()
        harness.session.end(.turnedOffByUser)
        #expect(harness.log.entries.suffix(2) == ["microphone closed", "indicator off"])
        #expect(!harness.session.isOn)
        #expect(!harness.clock.isTicking)
        #expect(!harness.screenWatcher.isWatching)
        harness.expectIndicatorMatchesTheMode()
    }

    @Test func itWontStartWithoutASurfaceToShowItOn() {
        let harness = Harness()
        harness.indicatorSurfaceIsAvailable = false
        #expect(harness.session.start() == .refused(.indicatorUnavailable))
        #expect(harness.microphone.openCount == 0)
        #expect(harness.log.entries.isEmpty)
    }

    @Test func itWontStartInTextOnlyMode() {
        let harness = Harness()
        harness.voiceInputIsEnabled = false
        #expect(harness.session.start() == .refused(.textOnlyMode))
        #expect(harness.microphone.openCount == 0)
    }

    @Test func itWontStartWhileTheScreenIsLocked() {
        let harness = Harness()
        harness.screenWatcher.sessionUnavailability = .screenLocked
        #expect(harness.session.start() == .refused(.screenUnavailable))
        #expect(harness.microphone.openCount == 0)
    }

    @Test func itWontStartAtASpendLimitAndSaysWhichOne() {
        let harness = Harness()
        harness.speechToTextRefusalText = "ElevenLabs is at its spend limit, so speech-to-text is off."
        let startResult = harness.session.start()
        #expect(startResult == .refused(.spendLimit(refusalText: "ElevenLabs is at its spend limit, so speech-to-text is off.")))
        #expect(harness.microphone.openCount == 0)
        #expect(harness.hints.last?.contains("ElevenLabs is at its spend limit") == true)
    }

    @Test func aMicrophoneThatWontOpenLeavesItOff() {
        let harness = Harness()
        harness.microphone.failsToOpen = true
        guard case .refused(.microphoneUnavailable) = harness.session.start() else {
            Issue.record("expected the microphone refusal")
            return
        }
        #expect(!harness.session.isOn)
        #expect(harness.log.entries == ["indicator on", "indicator off"])
        harness.expectIndicatorMatchesTheMode()
    }

    // MARK: Echo: speakers and headphones

    /// The speakers path, kept behind its one setting until the in-app echo check passes.
    static let echoCancellingConfiguration: HandsFreeConfiguration = {
        var configuration = HandsFreeConfiguration.standard
        configuration.echoHandling = .cancelEchoElseRequireHeadphones
        return configuration
    }()

    @Test func theDefaultIsHeadphonesOnly() {
        #expect(HandsFreeConfiguration.standard.echoHandling == .requireHeadphones)
        let harness = Harness()
        harness.microphone.outputIsHeadphones = false
        #expect(harness.session.start() == .refused(.needsHeadphones))
        #expect(harness.microphone.openCount == 0)
        #expect(harness.log.entries.isEmpty)
    }

    @Test func withEchoCancellingOnSpeakersItStartsWhenThatSettingIsChosen() {
        let harness = Harness(configuration: Self.echoCancellingConfiguration)
        harness.microphone.outputIsHeadphones = false
        #expect(harness.session.start() == .started)
        #expect(harness.log.entries == ["indicator on", "microphone opened with echo cancelling requested"])
    }

    @Test func withoutEchoCancellingOnSpeakersItAsksForHeadphones() {
        let harness = Harness(configuration: Self.echoCancellingConfiguration)
        harness.microphone.echoCancellingIsAvailable = false
        harness.microphone.outputIsHeadphones = false
        #expect(harness.session.start() == .refused(.needsHeadphones))
        #expect(!harness.session.isOn)
        #expect(!harness.microphone.isOpen)
        #expect(harness.log.entries.suffix(2) == ["microphone closed", "indicator off"])
        #expect(harness.hints.last?.localizedCaseInsensitiveContains("headphones") == true)
    }

    @Test func withoutEchoCancellingOnHeadphonesItStarts() {
        let harness = Harness(configuration: Self.echoCancellingConfiguration)
        harness.microphone.echoCancellingIsAvailable = false
        harness.microphone.outputIsHeadphones = true
        #expect(harness.session.start() == .started)
        #expect(harness.session.isOn)
    }

    @Test func theHeadphonesOnlySettingNeverAsksForEchoCancelling() {
        var configuration = HandsFreeConfiguration.standard
        configuration.echoHandling = .requireHeadphones
        let speakersHarness = Harness(configuration: configuration)
        speakersHarness.microphone.outputIsHeadphones = false
        #expect(speakersHarness.session.start() == .refused(.needsHeadphones))
        #expect(speakersHarness.log.entries.contains("microphone opened") == false)

        let headphonesHarness = Harness(configuration: configuration)
        headphonesHarness.microphone.outputIsHeadphones = true
        #expect(headphonesHarness.session.start() == .started)
        #expect(headphonesHarness.log.entries == ["indicator on", "microphone opened"])
    }

    @Test func takingOffTheHeadphonesEndsIt() {
        let harness = Harness()
        _ = harness.session.start()
        harness.microphone.outputIsHeadphones = false
        harness.session.outputRouteMayHaveChanged()
        #expect(!harness.session.isOn)
        #expect(harness.log.entries.suffix(2) == ["microphone closed", "indicator off"])
        #expect(harness.hints.last == HandsFreeEndReason.headphonesRemoved.pillText)
        harness.expectIndicatorMatchesTheMode()
    }

    @Test func theRouteIsCheckedAgainOnTheQuietClockAndBeforeEachSentence() {
        let tickHarness = Harness()
        _ = tickHarness.session.start()
        tickHarness.microphone.outputIsHeadphones = false
        tickHarness.clock.advance(bySeconds: 5)
        #expect(!tickHarness.session.isOn)

        let sentenceHarness = Harness()
        _ = sentenceHarness.session.start()
        sentenceHarness.microphone.outputIsHeadphones = false
        sentenceHarness.microphone.hear(Harness.sentence)
        #expect(!sentenceHarness.session.isOn)
        #expect(sentenceHarness.sink.framesSent == 0)

        let pausedHarness = Harness()
        _ = pausedHarness.session.start()
        pausedHarness.session.pause()
        pausedHarness.microphone.outputIsHeadphones = false
        pausedHarness.session.resume()
        #expect(!pausedHarness.session.isOn)
        #expect(!pausedHarness.microphone.isOpen)
    }

    @Test func withEchoCancellingOnARouteChangeToSpeakersKeepsListening() {
        let harness = Harness(configuration: Self.echoCancellingConfiguration)
        _ = harness.session.start()
        harness.microphone.outputIsHeadphones = false
        harness.session.outputRouteMayHaveChanged()
        #expect(harness.session.isOn)
        // The restarted microphone came back without echo cancelling.
        harness.session.microphoneRestarted(echoCancellingIsOn: false)
        #expect(!harness.session.isOn)
    }

    @Test func onlyAHeadphoneSourceCountsAsHeadphones() {
        let headphonesDataSource: UInt32 = 0x6864_706E
        let builtIn = UInt32(kAudioDeviceTransportTypeBuiltIn)
        let bluetooth = UInt32(kAudioDeviceTransportTypeBluetooth)
        #expect(HandsFreeVoiceProcessingMicrophone.outputCountsAsHeadphones(transportType: builtIn, dataSource: headphonesDataSource))
        #expect(!HandsFreeVoiceProcessingMicrophone.outputCountsAsHeadphones(transportType: builtIn, dataSource: 0x6973_706B))
        // A Bluetooth output may be a speaker: speakers unless it reports headphones.
        #expect(!HandsFreeVoiceProcessingMicrophone.outputCountsAsHeadphones(transportType: bluetooth, dataSource: nil))
        #expect(HandsFreeVoiceProcessingMicrophone.outputCountsAsHeadphones(transportType: bluetooth, dataSource: headphonesDataSource))
        #expect(!HandsFreeVoiceProcessingMicrophone.outputCountsAsHeadphones(transportType: nil, dataSource: nil))
    }

    @Test func theEchoPlanForEachCase() {
        #expect(HandsFreeEchoPlan.decide(echoHandling: .cancelEchoElseRequireHeadphones, echoCancellingIsOn: true, outputIsHeadphones: false) == .listenWithEchoCancelling)
        #expect(HandsFreeEchoPlan.decide(echoHandling: .cancelEchoElseRequireHeadphones, echoCancellingIsOn: false, outputIsHeadphones: true) == .listenOnHeadphones)
        #expect(HandsFreeEchoPlan.decide(echoHandling: .cancelEchoElseRequireHeadphones, echoCancellingIsOn: false, outputIsHeadphones: false) == .askForHeadphones)
        #expect(HandsFreeEchoPlan.decide(echoHandling: .requireHeadphones, echoCancellingIsOn: false, outputIsHeadphones: false) == .askForHeadphones)
        #expect(HandsFreeEchoPlan.decide(echoHandling: .requireHeadphones, echoCancellingIsOn: false, outputIsHeadphones: true) == .listenOnHeadphones)
    }

    // MARK: Listening and sending

    @Test func silenceSendsNothing() {
        let harness = Harness()
        _ = harness.session.start()
        harness.microphone.hear(SyntheticSound.roomTone(seconds: 10))
        #expect(harness.sink.utterancesBegun == 0)
        #expect(harness.sink.framesSent == 0)
        #expect(harness.session.state == .listening)
    }

    @Test func aSentenceBecomesOneUtteranceAndOnlyItsAudioIsSent() {
        let harness = Harness()
        _ = harness.session.start()
        harness.microphone.hear(SyntheticSound.roomTone(seconds: 3))
        #expect(harness.sink.framesSent == 0)

        harness.microphone.hear(SyntheticSound.voiceLikeSpeech(seconds: 0.6))
        #expect(harness.session.state == .hearingSpeech)
        #expect(harness.sink.utterancesBegun == 1)

        harness.microphone.hear(SyntheticSound.voiceLikeSpeech(seconds: 1.4) + SyntheticSound.roomTone(seconds: 2))
        #expect(harness.sink.utterancesFinished == 1)
        #expect(harness.session.state == .listening)
        // The pre-roll, the speech and the pause that ended it: never the
        // three seconds of room before or the second after.
        let configuration = HandsFreeConfiguration.standard
        let mostSecondsSent = configuration.preRollSeconds + 2 + configuration.detector.endOfSentenceSilenceSeconds + 0.05
        let framesSentAfterTheSentence = harness.sink.framesSent
        #expect(framesSentAfterTheSentence > AVAudioFrameCount(2 * SyntheticSound.sampleRate))
        #expect(Double(framesSentAfterTheSentence) <= mostSecondsSent * SyntheticSound.sampleRate)

        harness.microphone.hear(SyntheticSound.roomTone(seconds: 5))
        #expect(harness.sink.framesSent == framesSentAfterTheSentence)
        harness.expectIndicatorMatchesTheMode()
    }

    @Test func aCoughSendsNothing() {
        let harness = Harness()
        _ = harness.session.start()
        harness.microphone.hear(SyntheticSound.roomTone(seconds: 1) + SyntheticSound.cough() + SyntheticSound.roomTone(seconds: 2))
        #expect(harness.sink.framesSent == 0)
        #expect(harness.replyStopCount == 0)
    }

    @Test func speechThatCantBeAUtteranceNowIsNeitherSentNorStopsTheReply() {
        // A push-to-talk or Dictate take, a run on the screen or a card waiting for a yes.
        let harness = Harness()
        _ = harness.session.start()
        harness.utteranceIsAllowed = false
        harness.replyIsPlaying = true
        harness.microphone.hear(SyntheticSound.roomTone(seconds: 1) + SyntheticSound.voiceLikeSpeech(seconds: 2, amplitude: 0.4) + SyntheticSound.roomTone(seconds: 2))
        #expect(harness.sink.framesSent == 0)
        #expect(harness.replyStopCount == 0)
    }

    @Test func aSpeechServiceStillBusyWithTheLastSentenceIsntSentAnother() {
        let harness = Harness()
        _ = harness.session.start()
        harness.sink.isReadyForUtterance = false
        harness.microphone.hear(Harness.sentence)
        #expect(harness.sink.utterancesBegun == 0)
        #expect(harness.sink.framesSent == 0)
    }

    @Test func speakingOverAReplyStopsIt() {
        let harness = Harness()
        _ = harness.session.start()
        harness.replyIsPlaying = true
        harness.microphone.hear(SyntheticSound.roomTone(seconds: 1) + SyntheticSound.voiceLikeSpeech(seconds: 1, amplitude: 0.4))
        #expect(harness.replyStopCount == 1)
        #expect(harness.sink.utterancesBegun == 1)
    }

    @Test func speechStartingWhileNothingPlaysStopsNothing() {
        // A reply still being written (or a turn working) is left alone until
        // the sentence's words arrive; only a playing voice is stopped at once.
        let harness = Harness()
        _ = harness.session.start()
        harness.replyIsPlaying = false
        harness.microphone.hear(SyntheticSound.roomTone(seconds: 1) + SyntheticSound.voiceLikeSpeech(seconds: 1, amplitude: 0.4))
        #expect(harness.sink.utterancesBegun == 1)
        #expect(harness.replyStopCount == 0)
    }

    @Test func theRepliesOwnFaintEchoDoesntStopIt() {
        let harness = Harness()
        _ = harness.session.start()
        harness.replyIsPlaying = true
        harness.microphone.hear(SyntheticSound.roomTone(seconds: 1) + SyntheticSound.voiceLikeSpeech(seconds: 2, amplitude: 0.01))
        #expect(harness.replyStopCount == 0)
        #expect(harness.sink.framesSent == 0)
    }

    // MARK: Ending by itself

    @Test func twoQuietMinutesEndIt() {
        let harness = Harness()
        _ = harness.session.start()
        harness.clock.advance(bySeconds: 119)
        #expect(harness.session.isOn)
        harness.clock.advance(bySeconds: 2)
        #expect(!harness.session.isOn)
        #expect(!harness.microphone.isOpen)
        #expect(harness.log.entries.suffix(2) == ["microphone closed", "indicator off"])
        #expect(harness.hints.last == HandsFreeEndReason.quietTooLong.pillText)
        harness.expectIndicatorMatchesTheMode()
    }

    @Test func aSentenceThatBecameATurnStartsTheQuietMinutesOver() {
        let harness = Harness()
        _ = harness.session.start()
        harness.clock.advance(bySeconds: 100)
        harness.microphone.hear(Harness.sentence)
        harness.session.noteSentenceBecameATurn()
        harness.clock.advance(bySeconds: 100)
        #expect(harness.session.isOn)
        harness.clock.advance(bySeconds: 25)
        #expect(!harness.session.isOn)
    }

    @Test func soundThatNeverBecomesATurnDoesntKeepItOn() {
        // Noise heard as a sentence (its transcript empty) or a sentence
        // refused while a card waits: neither counts as the user being there.
        let harness = Harness()
        _ = harness.session.start()
        harness.clock.advance(bySeconds: 60)
        harness.microphone.hear(Harness.sentence)
        harness.utteranceIsAllowed = false
        harness.microphone.hear(Harness.sentence)
        harness.clock.advance(bySeconds: 61)
        #expect(!harness.session.isOn)
        #expect(harness.hints.last == HandsFreeEndReason.quietTooLong.pillText)
    }

    @Test func itWaitsForASentenceBeingTranscribed() {
        let harness = Harness()
        _ = harness.session.start()
        harness.clock.advance(bySeconds: 115)
        harness.microphone.hear(Harness.sentence)
        // The speech service is still working on the sentence's words.
        harness.sink.isReadyForUtterance = false
        harness.clock.advance(bySeconds: 30)
        #expect(harness.session.isOn)
        // Its words became a turn.
        harness.sink.isReadyForUtterance = true
        harness.session.noteSentenceBecameATurn()
        harness.clock.advance(bySeconds: 60)
        #expect(harness.session.isOn)
    }

    @Test func theElfSpeakingStartsTheQuietMinutesOver() {
        let harness = Harness()
        _ = harness.session.start()
        harness.clock.advance(bySeconds: 110)
        harness.session.noteElfSpoke()
        harness.clock.advance(bySeconds: 110)
        #expect(harness.session.isOn)
    }

    @Test func itNeverTimesOutMidSentence() {
        let harness = Harness()
        _ = harness.session.start()
        harness.microphone.hear(SyntheticSound.voiceLikeSpeech(seconds: 1))
        #expect(harness.session.state == .hearingSpeech)
        harness.clock.advance(bySeconds: 500)
        #expect(harness.session.isOn)
    }

    @Test func lockingTheScreenEndsIt() {
        let harness = Harness()
        _ = harness.session.start()
        harness.screenWatcher.simulate(.screenLocked)
        #expect(!harness.session.isOn)
        #expect(!harness.microphone.isOpen)
        #expect(harness.hints.last == HandsFreeEndReason.screenLocked.pillText)
        harness.expectIndicatorMatchesTheMode()
    }

    @Test func sleepingEndsIt() {
        let harness = Harness()
        _ = harness.session.start()
        harness.screenWatcher.simulate(.wentToSleep)
        #expect(!harness.session.isOn)
        #expect(harness.hints.last == HandsFreeEndReason.macWentToSleep.pillText)
    }

    @Test func lockingMidSentenceThrowsTheSentenceAway() {
        let harness = Harness()
        _ = harness.session.start()
        harness.microphone.hear(SyntheticSound.voiceLikeSpeech(seconds: 1))
        harness.screenWatcher.simulate(.screenLocked)
        #expect(harness.sink.utterancesCancelled == 1)
        #expect(harness.sink.utterancesFinished == 0)
    }

    @Test func lockingWhileASentenceIsBeingTranscribedDropsItsWords() {
        // No turn after the screen locked or the Mac slept.
        let harness = Harness()
        _ = harness.session.start()
        harness.microphone.hear(Harness.sentence)
        #expect(harness.sink.utterancesFinished == 1)
        harness.screenWatcher.simulate(.wentToSleep)
        #expect(harness.sink.utterancesCancelled == 1)
    }

    @Test func aSpendLimitWhenSpeechStartsEndsItAndSaysWhichLimit() {
        let harness = Harness()
        _ = harness.session.start()
        harness.speechToTextRefusalText = "OpenAI is at its spend limit, so speech-to-text is off."
        harness.microphone.hear(Harness.sentence)
        #expect(!harness.session.isOn)
        #expect(harness.sink.utterancesBegun == 0)
        #expect(harness.sink.framesSent == 0)
        #expect(harness.hints.last == HandsFreeEndReason.spendLimit(refusalText: "OpenAI is at its spend limit, so speech-to-text is off.").pillText)
        #expect(harness.hints.last?.contains("OpenAI is at its spend limit") == true)
        harness.expectIndicatorMatchesTheMode()
    }

    @Test func anEndingCanLeaveItsLineToTheCaller() {
        // A turn stopped at a spend limit says it once, in its own pill line.
        let harness = Harness()
        _ = harness.session.start()
        let hintsBefore = harness.hints.count
        harness.session.end(.spendLimit(refusalText: "OpenAI is at its spend limit."), announcesReason: false)
        #expect(!harness.session.isOn)
        #expect(harness.hints.count == hintsBefore)
    }

    @Test func textOnlyModeEndsIt() {
        let harness = Harness()
        _ = harness.session.start()
        harness.session.end(.textOnlyMode)
        #expect(!harness.session.isOn)
        #expect(!harness.microphone.isOpen)
    }

    // MARK: Pausing for other takes

    @Test func aPushToTalkTakePausesTheMicrophoneButNotTheMode() {
        let harness = Harness()
        _ = harness.session.start()
        harness.session.pause()
        #expect(harness.session.state == .paused)
        #expect(!harness.microphone.isOpen)
        #expect(harness.indicatorIsOn)
        harness.clock.advance(bySeconds: 60)
        #expect(harness.session.isOn)
        harness.session.resume()
        #expect(harness.session.state == .listening)
        #expect(harness.microphone.isOpen)
        harness.expectIndicatorMatchesTheMode()
    }

    @Test func theQuietMinutesRunWhilePausedSoItStillEnds() {
        // Paused and never resumed (a press that started nothing, say): it
        // must not stay on, unseen by its microphone, for ever.
        let harness = Harness()
        _ = harness.session.start()
        harness.session.pause()
        harness.clock.advance(bySeconds: 121)
        #expect(!harness.session.isOn)
        #expect(harness.hints.last == HandsFreeEndReason.quietTooLong.pillText)
        harness.expectIndicatorMatchesTheMode()
    }

    @Test func startingWhileSomethingElseHoldsTheMicrophoneStartsPaused() {
        // A run on the screen listening for a spoken "stop", say.
        let harness = Harness()
        harness.microphoneIsNeededElsewhere = true
        #expect(harness.session.start() == .started)
        #expect(harness.session.state == .paused)
        #expect(harness.microphone.openCount == 0)
        #expect(harness.indicatorIsOn)
        // Still held: it stays paused.
        harness.session.resume()
        #expect(harness.session.state == .paused)
        #expect(harness.microphone.openCount == 0)
        harness.microphoneIsNeededElsewhere = false
        harness.session.resume()
        #expect(harness.session.state == .listening)
        #expect(harness.microphone.isOpen)
        harness.expectIndicatorMatchesTheMode()
    }

    @Test func pausingMidSentenceThrowsTheSentenceAway() {
        let harness = Harness()
        _ = harness.session.start()
        harness.microphone.hear(SyntheticSound.voiceLikeSpeech(seconds: 1))
        harness.session.pause()
        #expect(harness.sink.utterancesCancelled == 1)
    }

    // MARK: The indicator, whatever happens

    @Test func theIndicatorFollowsTheModeThroughEveryPath() {
        let harness = Harness()
        let steps: [(String, () -> Void)] = [
            ("start", { _ = harness.session.start() }),
            ("room", { harness.microphone.hear(SyntheticSound.roomTone(seconds: 1)) }),
            ("sentence", { harness.microphone.hear(Harness.sentence) }),
            ("pause", { harness.session.pause() }),
            ("resume", { harness.session.resume() }),
            ("start again while on", { _ = harness.session.start() }),
            ("lock", { harness.screenWatcher.simulate(.screenLocked) }),
            ("start", { _ = harness.session.start() }),
            ("quiet", { harness.clock.advance(bySeconds: 200) }),
            ("start", { _ = harness.session.start() }),
            ("off", { harness.session.end(.turnedOffByUser) }),
            ("off twice", { harness.session.end(.turnedOffByUser) }),
        ]
        for (stepName, step) in steps {
            step()
            #expect(harness.indicatorIsOn == harness.session.isOn, "after \(stepName)")
            #expect(!harness.microphone.isOpen || harness.indicatorIsOn, "after \(stepName)")
        }
    }

    @Test func theSessionDoesntKeepItsSinkAlive() {
        // CompanionManager is the sink and owns the session: no cycle.
        var sink: FakeHandsFreeUtteranceSink? = FakeHandsFreeUtteranceSink()
        weak var weakSink = sink
        let log = HandsFreeTestLog()
        let session = HandsFreeSession(
            microphone: FakeHandsFreeMicrophone(log: log),
            utteranceSink: sink!,
            companionEventBus: CompanionEventBus(),
            screenWatcher: FakeComputerUseWakeGuard()
        )
        sink = nil
        #expect(weakSink == nil)
        // With its sink gone, a sentence goes nowhere and nothing breaks.
        session.end(.turnedOffByUser)
        #expect(!session.isOn)
    }

    @Test func startingWhileOnChangesNothing() {
        let harness = Harness()
        _ = harness.session.start()
        #expect(harness.session.start() == .refused(.alreadyOn))
        #expect(harness.microphone.openCount == 1)
    }

    @Test func everyEndingHasAPillLine() {
        let reasons: [HandsFreeEndReason] = [
            .turnedOffByUser, .quietTooLong, .screenLocked, .switchedToAnotherUser, .macWentToSleep,
            .spendLimit(refusalText: "X is at its spend limit."), .textOnlyMode, .microphoneStopped, .indicatorUnavailable, .headphonesRemoved,
        ]
        for reason in reasons {
            #expect(!reason.pillText.isEmpty)
            #expect(reason.pillText.hasPrefix("Hands-free is off"))
        }
    }
}
