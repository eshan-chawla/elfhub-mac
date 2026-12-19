//
//  HandsFreeSession.swift
//  elfhub
//
//  Hands-free mode: while the user has it on, the microphone stays open and
//  a sentence spoken without any key becomes a turn, exactly as push-to-talk
//  would make it. Off by default and started only by the user (the switch in
//  the menu bar panel); never remembered across launches.
//
//  What leaves the Mac: nothing while nobody speaks. `SpeechActivityDetector`
//  listens on this Mac; only when it hears speech start does the audio (with
//  a short pre-roll held in memory) go to the user's speech-to-text service,
//  and only until the sentence ends. Each utterance is checked against the
//  speech-to-text spend limit before anything is sent.
//
//  The indicator: the mode can't be on without the status pill and the menu
//  bar glyph showing it. That is structural, not a convention: `state` is
//  the only record of the mode, and its `didSet` emits
//  `CompanionEvent.handsFreeModeChanged` whenever "on" changes, which is
//  what the pill and the glyph follow. Turning on sets the state (indicator
//  on) before the microphone opens; turning off closes the microphone before
//  the state (indicator off). A start is refused when there is no overlay to
//  show the pill on.
//
//  It ends itself after two quiet minutes, when the screen locks, the Mac or
//  its display sleeps or another user takes over, at a spend limit (saying
//  which), and in text-only mode. Speaking over a reply stops the reply.
//
//  Everything outside it is injected — the microphone, the speech-to-text
//  sink, the clock, the timer, the lock watcher and a few questions for
//  CompanionManager — so it is tested without a microphone or a network.
//

import AVFoundation
import Combine
import Foundation

// MARK: - Seams

/// The hands-free microphone. The real one is `HandsFreeVoiceProcessingMicrophone`.
@MainActor
protocol HandsFreeMicrophone: AnyObject {
    var isOpen: Bool { get }
    /// Opens the microphone; its audio (mono) arrives on the main actor.
    /// Returns whether the system's echo cancelling is on. Throws when the
    /// microphone can't be opened at all.
    func open(requestingEchoCancelling: Bool, onAudio: @escaping @MainActor (AVAudioPCMBuffer) -> Void) throws -> Bool
    func close()
    /// Whether replies play into headphones (so the microphone can't hear them).
    func isOutputLikelyHeadphones() -> Bool
}

/// Where an utterance's audio goes: the speech-to-text service, through the
/// same take as push-to-talk (`BuddyDictationManager.startHandsFreeTake`).
@MainActor
protocol HandsFreeUtteranceSink: AnyObject {
    /// False while the speech service is still busy (the last sentence is
    /// being transcribed, or another take holds it).
    var isReadyForUtterance: Bool { get }
    func beginUtterance(preRollBuffers: [AVAudioPCMBuffer])
    func appendUtteranceAudio(_ buffer: AVAudioPCMBuffer)
    /// The sentence ended: transcribe it and make it a turn.
    func finishUtterance()
    /// Throw the sentence away unsent-further and untranscribed.
    func cancelUtterance()
}

// MARK: - Configuration

/// How hands-free keeps the Elf's own voice from coming back in. Headphones
/// only until the in-app check shows echo cancelling covers replies on the
/// speakers (they play through StreamingSpeechPlayer's own engine, which the
/// microphone's voice processing may have no reference for; see the E4/E5
/// ledger): this one setting is the switch.
enum HandsFreeEchoHandling: Equatable {
    /// The system's echo cancelling (voice processing) on the microphone;
    /// where it isn't available, only on headphones.
    case cancelEchoElseRequireHeadphones
    /// Only on headphones; echo cancelling isn't asked for.
    case requireHeadphones
}

enum HandsFreeEchoPlan: Equatable {
    case listenWithEchoCancelling
    case listenOnHeadphones
    case askForHeadphones

    static func decide(echoHandling: HandsFreeEchoHandling, echoCancellingIsOn: Bool, outputIsHeadphones: Bool) -> HandsFreeEchoPlan {
        switch echoHandling {
        case .cancelEchoElseRequireHeadphones where echoCancellingIsOn:
            return .listenWithEchoCancelling
        case .cancelEchoElseRequireHeadphones, .requireHeadphones:
            return outputIsHeadphones ? .listenOnHeadphones : .askForHeadphones
        }
    }
}

struct HandsFreeConfiguration: Equatable {
    /// No speech from the user or the Elf for this long ends the mode.
    var quietSecondsBeforeEnding: TimeInterval = 120
    /// Audio kept in memory before speech is detected, sent with the utterance.
    var preRollSeconds: Double = 0.8
    var echoHandling: HandsFreeEchoHandling = .requireHeadphones
    var detector: SpeechActivityDetector.Configuration = .standard
    /// How often the quiet clock is checked.
    var quietCheckIntervalSeconds: TimeInterval = 5

    static let standard = HandsFreeConfiguration()
}

// MARK: - States, starts and ends

enum HandsFreeSessionState: Equatable {
    case off
    /// The microphone is open; nothing is sent.
    case listening
    /// Speech was detected: this utterance's audio goes to the speech service.
    case hearingSpeech
    /// On, but the microphone is closed while something else uses it (a
    /// push-to-talk or Dictate take, a run on the screen).
    case paused

    var isOn: Bool { self != .off }
}

enum HandsFreeStartRefusal: Equatable {
    case alreadyOn
    case textOnlyMode
    /// No overlay to show the pill on (setup or a permission is missing).
    case indicatorUnavailable
    case screenUnavailable
    case spendLimit(refusalText: String)
    case needsHeadphones
    case microphoneUnavailable(String)

    /// What the pill says; nil when nothing needs saying.
    var pillText: String? {
        switch self {
        case .alreadyOn:
            return nil
        case .textOnlyMode:
            return String(localized: "Hands-free needs voice input. Switch from Text to Voice or Both.",
                comment: "Status pill: hands-free refused because input mode is Text.")
        case .indicatorUnavailable:
            return String(localized: "Hands-free needs setup and its permissions first.",
                comment: "Status pill: hands-free refused because setup or permissions are missing.")
        case .screenUnavailable:
            return String(localized: "Hands-free can't start while the screen is locked.",
                comment: "Status pill: hands-free refused while the screen is locked.")
        case let .spendLimit(refusalText):
            return String(localized: "Hands-free didn't start. \(refusalText)",
                comment: "Status pill: hands-free refused, followed by the spend limit's explanation.")
        case .needsHeadphones:
            return String(localized: "Put on headphones for hands-free: this Mac can't keep the Elf's voice out of the microphone.",
                comment: "Status pill: hands-free needs headphones on this Mac.")
        case let .microphoneUnavailable(problem):
            return String(localized: "Hands-free couldn't open the microphone. \(problem)",
                comment: "Status pill: hands-free couldn't open the microphone, then the problem.")
        }
    }
}

enum HandsFreeStartResult: Equatable {
    case started
    case refused(HandsFreeStartRefusal)
}

enum HandsFreeEndReason: Equatable {
    case turnedOffByUser
    case quietTooLong
    case screenLocked
    case switchedToAnotherUser
    case macWentToSleep
    /// The speech-to-text or language model limit that stopped it, in the
    /// words a push-to-talk press at that limit would show.
    case spendLimit(refusalText: String)
    case textOnlyMode
    case microphoneStopped
    /// The overlay that shows the pill went away (a permission was removed).
    case indicatorUnavailable
    /// Replies would now play on speakers the microphone can hear.
    case headphonesRemoved

    var pillText: String {
        switch self {
        case .turnedOffByUser:
            return String(localized: "Hands-free is off.", comment: "Status pill: the user turned hands-free off.")
        case .quietTooLong:
            return String(localized: "Hands-free is off after two quiet minutes.",
                comment: "Status pill: hands-free ended after two quiet minutes.")
        case .screenLocked:
            return String(localized: "Hands-free is off: the screen locked.",
                comment: "Status pill: hands-free ended because the screen locked.")
        case .switchedToAnotherUser:
            return String(localized: "Hands-free is off: you switched to another user.",
                comment: "Status pill: hands-free ended because the user switched accounts.")
        case .macWentToSleep:
            return String(localized: "Hands-free is off: the Mac went to sleep.",
                comment: "Status pill: hands-free ended because the Mac slept.")
        case let .spendLimit(refusalText):
            return String(localized: "Hands-free is off. \(refusalText)",
                comment: "Status pill: hands-free ended, followed by the spend limit's explanation.")
        case .textOnlyMode:
            return String(localized: "Hands-free is off: voice input is off.",
                comment: "Status pill: hands-free ended because voice input was turned off.")
        case .microphoneStopped:
            return String(localized: "Hands-free is off: the microphone stopped.",
                comment: "Status pill: hands-free ended because the microphone stopped.")
        case .indicatorUnavailable:
            return String(localized: "Hands-free is off: a permission it needs is missing.",
                comment: "Status pill: hands-free ended because a permission is missing.")
        case .headphonesRemoved:
            return String(localized: "Hands-free is off: replies would play on speakers. Put on headphones to use it.",
                comment: "Status pill: hands-free ended because headphones were removed.")
        }
    }

    static func fromScreenUnavailability(_ screenUnavailability: ComputerUseScreenUnavailability) -> HandsFreeEndReason {
        switch screenUnavailability {
        case .screenLocked: return .screenLocked
        case .switchedToAnotherUser: return .switchedToAnotherUser
        case .wentToSleep, .displayWentToSleep: return .macWentToSleep
        }
    }
}

// MARK: - Session

@MainActor
final class HandsFreeSession: ObservableObject {
    /// The only record of whether the mode is on. Every change of "on" emits
    /// the indicator event before anything else can happen, so nothing can
    /// turn the mode on without the pill and the glyph knowing.
    @Published private(set) var state: HandsFreeSessionState = .off {
        didSet {
            guard state.isOn != oldValue.isOn else { return }
            companionEventBus.emit(.handsFreeModeChanged(isOn: state.isOn))
        }
    }

    var isOn: Bool { state.isOn }

    /// Set by CompanionManager.
    /// The speech-to-text spend limit's refusal ("… is at its spend limit…"), or nil when a request may go.
    var speechToTextRefusalText: () -> String? = { nil }
    /// False while a push-to-talk or Dictate take, a run on the screen or a
    /// card waiting for a yes means a sentence mustn't become a turn now.
    var isUtteranceAllowedNow: () -> Bool = { true }
    var isReplySpeechPlaying: () -> Bool = { false }
    /// Speaking over a reply: its voice stops at once. The turn itself is
    /// cancelled only when the sentence's words arrive (CompanionManager).
    var stopReplyVoiceForUserSpeech: () -> Void = {}
    var isVoiceInputEnabled: () -> Bool = { true }
    /// Whether the overlay that shows the pill is on screen.
    var isIndicatorSurfaceAvailable: () -> Bool = { true }
    /// Something else holds the microphone (a push-to-talk or Dictate take,
    /// a run on the screen listening for "stop"): the mode starts, or stays,
    /// paused.
    var isMicrophoneNeededElsewhere: () -> Bool = { false }

    let configuration: HandsFreeConfiguration
    private let microphone: HandsFreeMicrophone
    /// Weak: CompanionManager is the sink and owns the session.
    private weak var utteranceSink: HandsFreeUtteranceSink?
    private let companionEventBus: CompanionEventBus
    private let screenWatcher: ComputerUseWakeGuarding
    private let currentUptimeSeconds: () -> TimeInterval
    private let startRepeatingTimer: (_ intervalSeconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void

    private var detector: SpeechActivityDetector
    private var preRoll: AudioPreRollBuffer
    private var lastActivityUptimeSeconds: TimeInterval = 0
    private var stopQuietTimer: (() -> Void)?
    /// Whether this run of the mode asks for echo cancelling (else headphones).
    private var echoCancellingRequested = false
    /// Whether the microphone, as last opened, has echo cancelling on.
    private var echoCancellingIsOn = false

    init(
        microphone: HandsFreeMicrophone,
        utteranceSink: HandsFreeUtteranceSink,
        companionEventBus: CompanionEventBus,
        screenWatcher: ComputerUseWakeGuarding,
        configuration: HandsFreeConfiguration = .standard,
        currentUptimeSeconds: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        startRepeatingTimer: @escaping (_ intervalSeconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void = HandsFreeSession.foundationRepeatingTimer
    ) {
        self.microphone = microphone
        self.utteranceSink = utteranceSink
        self.companionEventBus = companionEventBus
        self.screenWatcher = screenWatcher
        self.configuration = configuration
        self.currentUptimeSeconds = currentUptimeSeconds
        self.startRepeatingTimer = startRepeatingTimer
        self.detector = SpeechActivityDetector(configuration: configuration.detector)
        self.preRoll = AudioPreRollBuffer(maximumSeconds: configuration.preRollSeconds)
    }

    /// A main-run-loop timer; returns what stops it.
    static let foundationRepeatingTimer: (_ intervalSeconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void = { intervalSeconds, action in
        let timer = Timer.scheduledTimer(withTimeInterval: intervalSeconds, repeats: true) { _ in
            MainActor.assumeIsolated { action() }
        }
        return { timer.invalidate() }
    }

    // MARK: Turning on and off

    /// Only ever called from the user's own switch.
    @discardableResult
    func start() -> HandsFreeStartResult {
        guard !isOn else { return .refused(.alreadyOn) }
        if let refusal = startRefusal() {
            if let pillText = refusal.pillText {
                companionEventBus.emit(.hintRequested(pillText))
            }
            return .refused(refusal)
        }

        // Headphones only: nothing is opened on speakers.
        if configuration.echoHandling == .requireHeadphones && !microphone.isOutputLikelyHeadphones() {
            let refusal = HandsFreeStartRefusal.needsHeadphones
            if let pillText = refusal.pillText {
                companionEventBus.emit(.hintRequested(pillText))
            }
            return .refused(refusal)
        }

        resetHearing()
        lastActivityUptimeSeconds = currentUptimeSeconds()
        echoCancellingRequested = configuration.echoHandling == .cancelEchoElseRequireHeadphones
        if isMicrophoneNeededElsewhere() {
            // On and shown, its microphone closed until the other take or
            // run is done (CompanionManager resumes it).
            state = .paused
        } else {
            // Indicator on first (the state's didSet), then the microphone.
            state = .listening
        }
        if state == .listening, let refusal = openMicrophoneUnderTheEchoPlan() {
            state = .off
            if let pillText = refusal.pillText {
                companionEventBus.emit(.hintRequested(pillText))
            }
            return .refused(refusal)
        }

        screenWatcher.startWatching { [weak self] screenUnavailability in
            self?.end(.fromScreenUnavailability(screenUnavailability))
        }
        stopQuietTimer = startRepeatingTimer(configuration.quietCheckIntervalSeconds) { [weak self] in
            self?.checkQuietTimeout()
        }
        return .started
    }

    private func startRefusal() -> HandsFreeStartRefusal? {
        if !isVoiceInputEnabled() { return .textOnlyMode }
        if !isIndicatorSurfaceAvailable() { return .indicatorUnavailable }
        if screenWatcher.currentSessionUnavailability() != nil { return .screenUnavailable }
        if let refusalText = speechToTextRefusalText() { return .spendLimit(refusalText: refusalText) }
        return nil
    }

    /// Ends the mode: the microphone closes, then the indicator goes out and
    /// the pill says why — unless the caller shows that line itself
    /// (`announcesReason: false`), so it isn't covered by another.
    func end(_ reason: HandsFreeEndReason, announcesReason: Bool = true) {
        guard isOn else { return }
        // A sentence being heard, or one whose words are still being
        // transcribed, is dropped: no turn after a lock, sleep or the switch.
        utteranceSink?.cancelUtterance()
        microphone.close()
        screenWatcher.stopWatching()
        stopQuietTimer?()
        stopQuietTimer = nil
        resetHearing()
        state = .off
        if announcesReason {
            companionEventBus.emit(.hintRequested(reason.pillText))
        }
    }

    // MARK: Pausing for another take

    /// Something else needs the microphone (a push-to-talk or Dictate take,
    /// a run on the screen): it closes, the mode stays on and shown.
    func pause() {
        guard state == .listening || state == .hearingSpeech else { return }
        if state == .hearingSpeech {
            utteranceSink?.cancelUtterance()
        }
        microphone.close()
        resetHearing()
        state = .paused
    }

    func resume() {
        guard state == .paused, !isMicrophoneNeededElsewhere() else { return }
        resetHearing()
        lastActivityUptimeSeconds = currentUptimeSeconds()
        state = .listening
        switch openMicrophoneUnderTheEchoPlan() {
        case nil:
            break
        case .needsHeadphones?:
            end(.headphonesRemoved)
        case _?:
            end(.microphoneStopped)
        }
    }

    // MARK: Where replies play

    /// The audio route may have changed (headphones in or out, another
    /// output): if replies would now reach the microphone, the mode ends.
    /// Also asked on every quiet-clock tick and before each sentence.
    func outputRouteMayHaveChanged() {
        guard isOn else { return }
        let echoPlan = HandsFreeEchoPlan.decide(
            echoHandling: configuration.echoHandling,
            echoCancellingIsOn: echoCancellingIsOn,
            outputIsHeadphones: microphone.isOutputLikelyHeadphones()
        )
        if echoPlan == .askForHeadphones {
            end(.headphonesRemoved)
        }
    }

    /// The microphone started again after a route change, with or without
    /// echo cancelling.
    func microphoneRestarted(echoCancellingIsOn restartedWithEchoCancelling: Bool) {
        echoCancellingIsOn = restartedWithEchoCancelling
        outputRouteMayHaveChanged()
    }

    /// Opens the microphone and keeps it open only if the echo plan allows;
    /// nil when listening, else why not (the microphone is closed again).
    private func openMicrophoneUnderTheEchoPlan() -> HandsFreeStartRefusal? {
        do {
            echoCancellingIsOn = try openMicrophone()
        } catch {
            return .microphoneUnavailable(error.localizedDescription)
        }
        let echoPlan = HandsFreeEchoPlan.decide(
            echoHandling: configuration.echoHandling,
            echoCancellingIsOn: echoCancellingIsOn,
            outputIsHeadphones: microphone.isOutputLikelyHeadphones()
        )
        guard echoPlan != .askForHeadphones else {
            microphone.close()
            return .needsHeadphones
        }
        return nil
    }

    /// A sentence's words became a turn: the user is there, so the quiet
    /// minutes start over. Only then: sound that never makes a turn (noise
    /// heard as a sentence, a sentence refused while a card waits) doesn't
    /// keep the mode on.
    func noteSentenceBecameATurn() {
        guard isOn else { return }
        lastActivityUptimeSeconds = currentUptimeSeconds()
    }

    /// The Elf spoke: the quiet minutes start over.
    func noteElfSpoke() {
        guard isOn else { return }
        lastActivityUptimeSeconds = currentUptimeSeconds()
    }

    private func openMicrophone() throws -> Bool {
        try microphone.open(requestingEchoCancelling: echoCancellingRequested) { [weak self] buffer in
            self?.hear(buffer)
        }
    }

    private func resetHearing() {
        detector.reset()
        preRoll.removeAll()
    }

    // MARK: Quiet

    func checkQuietTimeout() {
        // Never mid-sentence, nor while a sentence's words are still being
        // transcribed (they may become a turn). Paused counts: a pause that
        // is never undone must not keep the mode on.
        outputRouteMayHaveChanged()
        switch state {
        case .off, .hearingSpeech:
            return
        case .listening:
            guard utteranceSink?.isReadyForUtterance ?? true else { return }
        case .paused:
            break
        }
        if currentUptimeSeconds() - lastActivityUptimeSeconds >= configuration.quietSecondsBeforeEnding {
            end(.quietTooLong)
        }
    }

    // MARK: Hearing

    private func hear(_ buffer: AVAudioPCMBuffer) {
        guard state == .listening || state == .hearingSpeech else { return }
        if state == .hearingSpeech {
            utteranceSink?.appendUtteranceAudio(buffer)
        } else {
            preRoll.append(buffer)
        }
        let changes = detector.process(
            samples: Self.firstChannelSamples(of: buffer),
            sampleRate: buffer.format.sampleRate,
            isReplySpeechPlaying: isReplySpeechPlaying()
        )
        for change in changes {
            switch change {
            case .speechStarted:
                beginUtterance()
            case .speechEnded:
                finishUtterance()
            }
            // An ending (a spend limit) or a pause stops hearing the rest.
            guard state == .listening || state == .hearingSpeech else { return }
        }
    }

    private func beginUtterance() {
        guard isUtteranceAllowedNow(), let utteranceSink, utteranceSink.isReadyForUtterance else {
            // Not now: forget it, so nothing of it is sent later either.
            resetHearing()
            return
        }
        // Replies must not reach the microphone: checked before anything is sent.
        outputRouteMayHaveChanged()
        guard isOn else { return }
        // The same check a push-to-talk press makes, before anything is sent.
        if let refusalText = speechToTextRefusalText() {
            end(.spendLimit(refusalText: refusalText))
            return
        }
        if isReplySpeechPlaying() {
            stopReplyVoiceForUserSpeech()
        }
        state = .hearingSpeech
        utteranceSink.beginUtterance(preRollBuffers: preRoll.takeAll())
    }

    private func finishUtterance() {
        guard state == .hearingSpeech else { return }
        state = .listening
        utteranceSink?.finishUtterance()
    }

    static func firstChannelSamples(of buffer: AVAudioPCMBuffer) -> [Float] {
        guard let channelData = buffer.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: channelData[0], count: Int(buffer.frameLength)))
    }
}
