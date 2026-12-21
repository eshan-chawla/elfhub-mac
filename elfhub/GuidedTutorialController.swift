//
//  GuidedTutorialController.swift
//  elfhub
//
//  The tour: four short live demos, offered at the end of onboarding and
//  from Settings › General. Each demo uses the real feature with the user's
//  own models and services — ask about the screen, one consented screen
//  step, a dictation, a background task — so it goes through every gate a
//  normal request does (the consent gate, the Dictate rules, the spend
//  limits). The tour only watches for the feature to work; it never sends a
//  message, fills the composer, answers a card or speaks for the user.
//
//  A demo whose feature isn't set up is passed over with a one-line reason
//  and a place in Settings to set it up. Nothing moves on by itself: the
//  user presses Next, Skip or Leave tour (Esc). Progress is kept in
//  UserDefaults so a tour that was left can be resumed.
//

import Combine
import Foundation

// MARK: - Demos

/// The tour's demos, in the order they're shown.
enum GuidedTourDemo: String, CaseIterable, Codable, Identifiable {
    case askAboutTheScreen
    case oneConsentedStep
    case dictation
    case backgroundTask

    var id: String { rawValue }

    var title: String {
        switch self {
        case .askAboutTheScreen:
            return String(localized: "Ask about your screen", comment: "Guided tour: title of the screen question demo.")
        case .oneConsentedStep:
            return String(localized: "Let it take one step", comment: "Guided tour: title of the one-step action demo.")
        case .dictation:
            return String(localized: "Dictate into a field", comment: "Guided tour: title of the dictation demo.")
        case .backgroundTask:
            return String(localized: "Start a background task", comment: "Guided tour: title of the background task demo.")
        }
    }

    /// What the user can say or type for this demo. Shown only: the tour
    /// never sends it, never puts it in the composer and never hands it to
    /// the consent gate, so it is never the user's words.
    var examplePhrase: String? {
        switch self {
        case .askAboutTheScreen:
            return String(localized: "Where's the Apple menu?", comment: "Guided tour: example question the user can ask.")
        case .oneConsentedStep:
            return String(localized: "Click the Finder's Go menu.", comment: "Guided tour: example request the user can make.")
        case .dictation: return nil
        case .backgroundTask:
            return String(
                localized: "In the background, find three facts about otters.",
                comment: "Guided tour: example background request."
            )
        }
    }

    func instruction(pushToTalkShortcutText: String, dictateKeyText: String) -> String {
        switch self {
        case .askAboutTheScreen:
            return String(
                localized: "Hold \(pushToTalkShortcutText) and ask it, or type it in the chat below. Your Elf looks at the screen and points.",
                comment: "Guided tour: instruction for the screen question demo."
            )
        case .oneConsentedStep:
            return String(
                localized: "Say it or type it yourself. Your Elf shows where it will click and asks first when a step needs your yes. Esc stops the step; the tour stays open.",
                comment: "Guided tour: instruction for the one-step action demo."
            )
        case .dictation:
            return String(
                localized: "Click the field below, hold \(dictateKeyText) and say a sentence. Your words are typed into the field; nothing is sent and Return is never pressed.",
                comment: "Guided tour: instruction for the dictation demo."
            )
        case .backgroundTask:
            return String(
                localized: "Type it in the chat below. Your Elf hands it to a background copy of itself, which reports in this chat when it's done.",
                comment: "Guided tour: instruction for the background task demo."
            )
        }
    }

    /// The status pill's line when the demo starts.
    func statusPillHint(pushToTalkShortcutText: String, dictateKeyText: String) -> String {
        switch self {
        case .askAboutTheScreen:
            return String(
                localized: "Hold \(pushToTalkShortcutText) and ask where the Apple menu is.",
                comment: "Status pill hint in the guided tour's screen question demo."
            )
        case .oneConsentedStep:
            return String(
                localized: "Ask your Elf to click the Finder's Go menu.",
                comment: "Status pill hint in the guided tour's one-step action demo."
            )
        case .dictation:
            return String(
                localized: "Click the tour's field and hold \(dictateKeyText).",
                comment: "Status pill hint in the guided tour's dictation demo."
            )
        case .backgroundTask:
            return String(
                localized: "Ask for three facts about otters, in the background.",
                comment: "Status pill hint in the guided tour's background task demo."
            )
        }
    }

    /// Whether the demo happens in the tour's chat, shown under its card.
    var usesTheTourChat: Bool {
        self != .dictation
    }
}

/// How a demo ended.
enum GuidedTourDemoOutcome: String, Codable, Equatable {
    /// The feature worked.
    case done
    /// The user pressed Skip.
    case skipped
    /// Its feature wasn't set up when the tour reached it.
    case notSetUp
}

/// Whether a demo can run with the user's setup now.
enum GuidedTourDemoAvailability: Equatable {
    case ready
    /// One line saying what's missing, and the Settings page that sets it up.
    case notSetUp(reason: String, setUpIn: SettingsCategory)
    /// The service it would use is at its monthly spend limit (the stop's own
    /// words). The demo says so and offers Skip; the request would be stopped
    /// by `SpendLimitGate` anyway.
    case atSpendLimit(reason: String)
}

/// What the tour needs to know about the user's setup, read when it's needed.
struct GuidedTourSetupFacts: Equatable {
    var hasLanguageModel = false
    var languageModelCallsTools = false
    /// The model that answers a turn sees images (it points with tags when
    /// it can't call tools, so asking about the screen needs only this).
    var languageModelSeesScreen = false
    /// A model can do the screen work (`ScreenAgentSettings.configuration`:
    /// the one chosen for screen work, else the Elf's own when it can act).
    var screenWorkModelCanAct = false
    var hasScreenRecordingPermission = false
    var isActionModeOn = false
    var hasAccessibilityPermission = false
    var isVoiceInputOn = false
    var hasMicrophonePermission = false
    /// Why speech-to-text can't be used yet (a missing key), or nil.
    var speechToTextProblem: String? = nil
    var isDictateKeySet = false
    /// The stop's words when the language model the demos would use is at a spend limit.
    var languageModelSpendLimitStop: String? = nil
    /// The stop's words when the speech-to-text service is at a spend limit.
    var speechToTextSpendLimitStop: String? = nil

    /// A missing setup is told before a spend limit: setting it up comes first.
    func availability(of demo: GuidedTourDemo) -> GuidedTourDemoAvailability {
        if let missingSetup = missingSetup(for: demo) {
            return .notSetUp(reason: missingSetup.reason, setUpIn: missingSetup.settingsCategory)
        }
        let spendLimitStop = demo == .dictation ? speechToTextSpendLimitStop : languageModelSpendLimitStop
        if let spendLimitStop {
            return .atSpendLimit(reason: spendLimitStop)
        }
        return .ready
    }

    private func missingSetup(for demo: GuidedTourDemo) -> (reason: String, settingsCategory: SettingsCategory)? {
        switch demo {
        case .askAboutTheScreen:
            return missingLanguageModel() ?? missingScreenSight() ?? missingScreenRecording()
        case .oneConsentedStep:
            // The hand-over to the screen agent is a tool, and the screen
            // agent's model does the seeing.
            if let missing = missingToolUsingModel() ?? missingScreenWorkModel() ?? missingScreenRecording() { return missing }
            if !isActionModeOn {
                return (String(localized: "Needs action mode turned on.", comment: "Guided tour: why a demo can't run yet."), .tools)
            }
            if !hasAccessibilityPermission {
                return (String(localized: "Needs Accessibility permission.", comment: "Guided tour: why a demo can't run yet."), .privacy)
            }
            return nil
        case .dictation:
            if !isVoiceInputOn {
                return (
                    String(localized: "Needs voice input; you chose to type only.", comment: "Guided tour: why a demo can't run yet."),
                    .controls
                )
            }
            if !hasMicrophonePermission {
                return (String(localized: "Needs microphone access.", comment: "Guided tour: why a demo can't run yet."), .privacy)
            }
            // The Dictate key types the words through Accessibility.
            if !hasAccessibilityPermission {
                return (
                    String(localized: "Needs Accessibility permission to type your words.", comment: "Guided tour: why a demo can't run yet."),
                    .privacy
                )
            }
            if let speechToTextProblem { return (speechToTextProblem, .models) }
            if !isDictateKeySet {
                return (String(localized: "Needs a Dictate key.", comment: "Guided tour: why a demo can't run yet."), .controls)
            }
            return nil
        case .backgroundTask:
            return missingToolUsingModel()
        }
    }

    private func missingLanguageModel() -> (reason: String, settingsCategory: SettingsCategory)? {
        hasLanguageModel
            ? nil
            : (String(localized: "Needs a language model.", comment: "Guided tour: why a demo can't run yet."), .models)
    }

    private func missingScreenWorkModel() -> (reason: String, settingsCategory: SettingsCategory)? {
        screenWorkModelCanAct
            ? nil
            : (String(localized: "Needs a model that can see the screen and use tools.", comment: "Guided tour: why a demo can't run yet."), .models)
    }

    private func missingScreenRecording() -> (reason: String, settingsCategory: SettingsCategory)? {
        hasScreenRecordingPermission
            ? nil
            : (String(localized: "Needs Screen Recording permission.", comment: "Guided tour: why a demo can't run yet."), .privacy)
    }

    private func missingToolUsingModel() -> (reason: String, settingsCategory: SettingsCategory)? {
        guard hasLanguageModel, languageModelCallsTools else {
            return (
                String(localized: "Needs a language model that can use tools.", comment: "Guided tour: why a demo can't run yet."),
                .models
            )
        }
        return nil
    }

    private func missingScreenSight() -> (reason: String, settingsCategory: SettingsCategory)? {
        languageModelSeesScreen
            ? nil
            : (String(localized: "Needs a model that can see the screen.", comment: "Guided tour: why a demo can't run yet."), .models)
    }
}

// MARK: - Progress

/// Where the tour is, kept so a tour that was left can be resumed.
struct GuidedTourProgress: Codable, Equatable {
    var hasPassedIntroduction = false
    /// The demo on screen; nil after the last one (or before the first).
    var currentDemo: GuidedTourDemo? = nil
    var outcomes: [GuidedTourDemo: GuidedTourDemoOutcome] = [:]
    /// The tour's own chat, reopened on resume while it still exists.
    var tourConversationIdentifier: UUID? = nil
    /// Background tasks the demos started (new tasks from the tour's chat),
    /// recorded as they appear: the only tasks leaving the tour cancels.
    var tourStartedTaskIdentifiers: [UUID] = []
}

extension GuidedTourProgress {
    private enum CodingKeys: String, CodingKey {
        case hasPassedIntroduction, currentDemo, outcomes, tourConversationIdentifier, tourStartedTaskIdentifiers
    }

    /// Progress saved before tasks were recorded has none.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hasPassedIntroduction = try container.decode(Bool.self, forKey: .hasPassedIntroduction)
        currentDemo = try container.decodeIfPresent(GuidedTourDemo.self, forKey: .currentDemo)
        outcomes = try container.decode([GuidedTourDemo: GuidedTourDemoOutcome].self, forKey: .outcomes)
        tourConversationIdentifier = try container.decodeIfPresent(UUID.self, forKey: .tourConversationIdentifier)
        tourStartedTaskIdentifiers = try container.decodeIfPresent([UUID].self, forKey: .tourStartedTaskIdentifiers) ?? []
    }
}

/// Keeps `GuidedTourProgress` in UserDefaults (a throwaway suite in tests).
struct GuidedTourProgressStore {
    static let defaultsKey = "guidedTourProgress"
    let userDefaults: UserDefaults

    func load() -> GuidedTourProgress? {
        guard let storedData = userDefaults.data(forKey: Self.defaultsKey) else { return nil }
        return try? JSONDecoder().decode(GuidedTourProgress.self, from: storedData)
    }

    func save(_ progress: GuidedTourProgress) {
        guard let encodedData = try? JSONEncoder().encode(progress) else { return }
        userDefaults.set(encodedData, forKey: Self.defaultsKey)
    }

    func clear() {
        userDefaults.removeObject(forKey: Self.defaultsKey)
    }
}

// MARK: - What the tour asks of the rest of elfhub

/// The tour's reach into the app, as closures so tests can stand in for it.
/// None of them sends a message, fills the composer or answers a card.
struct GuidedTourHost {
    /// The chat open now, so leaving the tour can bring it back.
    var currentConversationIdentifier: () -> UUID? = { nil }
    /// Opens the tour's chat — the saved one while it exists, else a new,
    /// empty one — and returns its identifier; nil while a reply streams,
    /// when no chat can be switched to.
    var openTourConversation: (_ savedTourConversationIdentifier: UUID?) -> UUID? = { savedIdentifier in savedIdentifier ?? UUID() }
    /// Stops only what the tour's chat started: its reply, that turn's
    /// screen-agent run and cards, and these tasks (`GuidedTourWorkStopper`).
    var stopTheToursWork: (_ tourConversationIdentifier: UUID, _ tourTaskIdentifiers: [UUID]) -> Void = { _, _ in }
    /// Reopens the chat that was open before the tour (a new one when it was
    /// never saved), once a stopped reply has settled, and only while the
    /// tour's chat is still the one on screen.
    var reopenConversation: (_ conversationIdentifier: UUID?, _ tourConversationIdentifier: UUID?) -> Void = { _, _ in }
    /// A new tour starting: a reopening still waiting from the last one is dropped.
    var cancelReopeningTheEarlierChat: () -> Void = {}
    /// The chat the newest turn was asked in (the screen action
    /// coordinator's), so only the tour chat's turn completes a demo.
    var conversationOfTheCurrentTurn: () -> UUID? = { nil }
    /// A Dictate take is going on (one begun before the dictation demo
    /// never counts for it).
    var isDictationTakeActive: () -> Bool = { false }
    var showStatusPillHint: (String) -> Void = { _ in }
}

/// What leaving the tour stops, and nothing else: the reply in the tour's
/// chat (typed or spoken), that turn's screen-agent run and its waiting
/// cards, and the tasks the tour saw its demos start. Another chat's reply
/// and cards, a background or scheduled run's screen work, a Dictate take
/// and the user's own tasks carry on. Not Esc's stop-everything.
@MainActor
struct GuidedTourWorkStopper {
    let screenActionCoordinator: ScreenActionCoordinator
    let textChatViewModel: TextChatViewModel
    let elfTaskScheduler: ElfTaskScheduler
    /// Cancels the spoken turn in flight when its question went into that
    /// chat; true when one was (CompanionManager owns spoken turns).
    var stopSpokenTurn: (_ conversationIdentifier: UUID) -> Bool = { _ in false }

    /// True when a reply in the tour's chat was stopped, so its voice and
    /// marks can go too.
    @discardableResult
    func stopTheToursWork(tourConversationIdentifier: UUID, tourTaskIdentifiers: [UUID]) -> Bool {
        screenActionCoordinator.stopScreenWork(ofTurnInConversationWithIdentifier: tourConversationIdentifier)
        let stoppedTypedReply = textChatViewModel.stopCurrentReply(inConversationWithIdentifier: tourConversationIdentifier)
        let stoppedSpokenTurn = stopSpokenTurn(tourConversationIdentifier)
        for tourTaskIdentifier in tourTaskIdentifiers {
            elfTaskScheduler.cancel(taskIdentifier: tourTaskIdentifier)
        }
        return stoppedTypedReply || stoppedSpokenTurn
    }
}

/// A background task as the tour sees it.
struct GuidedTourTaskSnapshot: Equatable {
    let taskIdentifier: UUID
    let originConversationIdentifier: UUID?
    let status: ElfTaskStatus
    /// Why it failed, in the task's own words, when it did.
    var failureReason: String? = nil
}

/// Where the tour is on screen.
enum GuidedTourPhase: Equatable {
    case introduction
    case demo(GuidedTourDemo)
    case finished
}

/// The tour's fixed words.
enum GuidedTourText {
    static let introductionTitle = String(localized: "Try elfhub in four short demos", comment: "Guided tour: title of the introduction.")
    static let introduction = String(
        localized: "Each demo uses your own models and services, so it uses a few tokens and counts toward your spend limits. Skip any demo, or press Leave tour (or Esc) at any step; you can resume later. Nothing moves on until you press Next.",
        comment: "Guided tour: introduction text."
    )
    /// What the dictation field shows while it's empty: an example to say.
    static let dictationFieldExample = String(
        localized: "I'll be there around six, so start without me.",
        comment: "Guided tour: example sentence shown in the empty dictation field."
    )
    /// The background task demo's task didn't finish, and it gave no reason.
    static let taskDidNotFinish = String(
        localized: "The task stopped before it finished.",
        comment: "Guided tour: background task demo, when the task failed or was stopped without a reason."
    )
    /// Why the tour's chat can't open now: a reply is still streaming.
    static let finishTheReplyFirst = String(
        localized: "Finish or stop the reply first.",
        comment: "Guided tour: shown when the tour can't open its chat because a reply is still streaming."
    )
}

/// What Esc would stop now. Esc leaves the tour only when it would stop
/// nothing else: while a reply streams, guidance is on screen, a take
/// records, a card waits or the screen agent runs, Esc is theirs (it stops
/// them, as anywhere) and the tour stays open.
struct GuidedTourEscapeFacts: Equatable {
    var isReplyStreaming = false
    var hasGuidanceOnScreen = false
    var isTakeRecording = false
    var isCardWaiting = false
    var isScreenAgentRunning = false

    var leavesTheTour: Bool {
        !isReplyStreaming && !hasGuidanceOnScreen && !isTakeRecording && !isCardWaiting && !isScreenAgentRunning
    }
}

/// The tour card's buttons.
enum GuidedTourCardLayout {
    /// One primary button per step: under a chat demo the chat's Send is
    /// the primary, so the card's own way on (Next, or Skip when the demo
    /// can't run) is secondary; elsewhere it's the primary.
    static func wayOnIsPrimary(showsTheTourChat: Bool) -> Bool {
        !showsTheTourChat
    }
}

/// Motion on the tour page.
enum GuidedTourMotion {
    /// The waiting line spins only when Reduce Motion is off; with it on, a
    /// still symbol says the same.
    static func showsSpinnerWhileWaiting(reduceMotion: Bool) -> Bool {
        !reduceMotion
    }
}

// MARK: - Controller

@MainActor
final class GuidedTutorialController: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var progress = GuidedTourProgress()
    /// The dictation demo's field. In memory only, like every Dictate take's words.
    @Published var dictationFieldText = ""
    /// Why the tour's chat couldn't open just now ("Finish or stop the reply
    /// first."), shown on the introduction card; nil otherwise.
    @Published private(set) var tourConversationProblem: String?
    /// What went wrong with the background task demo's task (it failed or
    /// was stopped); the card offers Try again and Skip. Nil otherwise.
    @Published private(set) var backgroundTaskFailure: String?

    /// Read whenever availability is asked, so it follows Settings.
    var setupFacts: () -> GuidedTourSetupFacts = { GuidedTourSetupFacts() }
    var pushToTalkShortcutText: () -> String = { BuddyPushToTalkShortcut.pushToTalkDisplayText }
    var dictateKeyText: () -> String = {
        String(localized: "the Dictate key", comment: "Guided tour: stands in for the Dictate key's name inside a sentence.")
    }

    private let host: GuidedTourHost
    private let progressStore: GuidedTourProgressStore
    private var subscriptions = Set<AnyCancellable>()

    /// The chat that was open when the tour started, brought back on leaving.
    private var conversationOpenBeforeTheTour: UUID?
    /// Whether this visit opened the tour's chat (and so may have started a
    /// turn or a task that leaving must stop).
    private var hasOpenedTheTourConversation = false
    /// A resumed tour whose chat couldn't open yet: the introduction shows
    /// again, with the reason, until the user tries once more.
    private var isWaitingToOpenTheTourConversation = false
    /// The dictation field's text when the current Dictate take started; nil
    /// when no take has started during the dictation demo.
    private var dictationFieldTextAtTakeStart: String?
    /// A take ended without changing the field yet: its words may still be
    /// on their way into it.
    private var isWaitingForDictatedWords = false
    /// A Dictate take began before the dictation demo came up: its events
    /// are passed over until it finishes.
    private var isIgnoringTheTakeFromBeforeTheDemo = false
    /// Each task's latest status, from the scheduler's list.
    private var latestTaskStatusByIdentifier: [UUID: ElfTaskStatus] = [:]
    /// Tasks that existed when the tour's chat opened: never the demo's own.
    private var taskIdentifiersSeenBeforeTheTourChatOpened: Set<UUID> = []
    /// The tour's tasks already seen finished, so each counts at most once.
    private var tourTaskIdentifiersSeenFinished: Set<UUID> = []

    init(
        companionEventBus: CompanionEventBus,
        consentedStepPerformed: AnyPublisher<UUID?, Never>,
        taskSnapshots: AnyPublisher<[GuidedTourTaskSnapshot], Never>,
        host: GuidedTourHost,
        progressStore: GuidedTourProgressStore
    ) {
        self.host = host
        self.progressStore = progressStore
        self.hasProgressToResume = progressStore.load() != nil
        companionEventBus.events
            .sink { [weak self] companionEvent in self?.handle(companionEvent) }
            .store(in: &subscriptions)
        consentedStepPerformed
            .sink { [weak self] stepConversationIdentifier in
                self?.noteConsentedStepPerformed(inConversationWithIdentifier: stepConversationIdentifier)
            }
            .store(in: &subscriptions)
        taskSnapshots
            .sink { [weak self] taskSnapshots in self?.noteTaskSnapshots(taskSnapshots) }
            .store(in: &subscriptions)
        $dictationFieldText
            .dropFirst()
            .sink { [weak self] newFieldText in self?.noteDictationFieldChanged(to: newFieldText) }
            .store(in: &subscriptions)
    }

    var phase: GuidedTourPhase {
        if !progress.hasPassedIntroduction || isWaitingToOpenTheTourConversation { return .introduction }
        if let currentDemo = progress.currentDemo { return .demo(currentDemo) }
        return .finished
    }

    var currentDemo: GuidedTourDemo? {
        guard isActive, case let .demo(currentDemo) = phase else { return nil }
        return currentDemo
    }

    var isCurrentDemoDone: Bool {
        guard let currentDemo else { return false }
        return progress.outcomes[currentDemo] == .done
    }

    /// A tour was left after its introduction and can be picked up again.
    @Published private(set) var hasProgressToResume = false

    func availability(of demo: GuidedTourDemo) -> GuidedTourDemoAvailability {
        setupFacts().availability(of: demo)
    }

    // MARK: Starting and resuming

    /// From the introduction; a tour that was left is forgotten.
    func start() {
        if isActive {
            stopTheToursWork()
        } else {
            conversationOpenBeforeTheTour = host.currentConversationIdentifier()
        }
        // The last tour's chat isn't reopened over this one.
        host.cancelReopeningTheEarlierChat()
        forgetSavedProgress()
        progress = GuidedTourProgress()
        isWaitingToOpenTheTourConversation = false
        tourConversationProblem = nil
        isActive = true
    }

    /// Where the tour was left, its own chat open again. While a reply
    /// streams the chat can't open: the introduction shows with the reason.
    func resume() {
        guard let savedProgress = progressStore.load() else {
            start()
            return
        }
        host.cancelReopeningTheEarlierChat()
        if !isActive {
            conversationOpenBeforeTheTour = host.currentConversationIdentifier()
        }
        progress = savedProgress
        isActive = true
        guard progress.hasPassedIntroduction else { return }
        guard openTheTourConversation() else {
            isWaitingToOpenTheTourConversation = true
            return
        }
        isWaitingToOpenTheTourConversation = false
        if let currentDemo, case .notSetUp = availability(of: currentDemo) {
            progress.outcomes[currentDemo] = .notSetUp
            moveToTheNextDemo()
        } else {
            resetTheDemoSignals()
            saveProgress()
            showHintForTheCurrentDemo()
        }
    }

    /// The introduction's "Start the tour" (or, for a resumed tour whose
    /// chat couldn't open, "Resume the tour"). Stays on the introduction,
    /// saying why, while a reply streams.
    func beginDemos() {
        guard isActive, phase == .introduction else { return }
        guard openTheTourConversation() else { return }
        isWaitingToOpenTheTourConversation = false
        progress.hasPassedIntroduction = true
        moveToTheNextDemo()
    }

    // MARK: Moving through the demos (only ever by the user's press)

    func skipCurrentDemo() {
        guard let currentDemo else { return }
        if progress.outcomes[currentDemo] != .done {
            progress.outcomes[currentDemo] = .skipped
        }
        moveToTheNextDemo()
    }

    /// Next: only once the demo worked.
    func goToNextDemo() {
        guard isCurrentDemoDone else { return }
        moveToTheNextDemo()
    }

    /// A demo passed over because it wasn't set up, tried now that it is.
    func tryDemoAgain(_ demo: GuidedTourDemo) {
        guard isActive, progress.hasPassedIntroduction,
              progress.outcomes[demo] == .notSetUp,
              !isNotSetUp(demo) else { return }
        progress.outcomes[demo] = nil
        progress.currentDemo = demo
        resetTheDemoSignals()
        saveProgress()
        showHintForTheCurrentDemo()
    }

    private func isNotSetUp(_ demo: GuidedTourDemo) -> Bool {
        if case .notSetUp = availability(of: demo) { return true }
        return false
    }

    /// The first demo without an outcome; one whose feature isn't set up is
    /// passed over with its reason, straight away (no timer).
    private func moveToTheNextDemo() {
        var nextDemo = firstDemoWithoutAnOutcome()
        while let candidateDemo = nextDemo, isNotSetUp(candidateDemo) {
            progress.outcomes[candidateDemo] = .notSetUp
            nextDemo = firstDemoWithoutAnOutcome()
        }
        progress.currentDemo = nextDemo
        resetTheDemoSignals()
        saveProgress()
        showHintForTheCurrentDemo()
    }

    private func firstDemoWithoutAnOutcome() -> GuidedTourDemo? {
        GuidedTourDemo.allCases.first { demo in progress.outcomes[demo] == nil }
    }

    // MARK: Leaving

    /// Leave tour (or Esc), at any step: what the demos started stops, the
    /// chat from before comes back, and the progress is kept for Resume.
    func leaveTour() {
        guard isActive else { return }
        stopTheToursWork()
        if progress.hasPassedIntroduction {
            saveProgress()
        } else {
            forgetSavedProgress()
        }
        isActive = false
    }

        /// Close tour, after the last demo: nothing is cancelled (tasks the tour
    /// started keep running), the stream from before comes back, the tour's
    /// throwaway stream is discarded, and the progress is forgotten.
    func finishTour() {
        guard isActive else { return }
        if hasOpenedTheTourConversation {
            host.reopenConversation(conversationOpenBeforeTheTour, progress.tourConversationIdentifier)
        }
        forgetThisVisit()
        forgetSavedProgress()
        progress = GuidedTourProgress()
        isActive = false
    }

    /// Stops only what the tour started, then brings back the chat from before.
    private func stopTheToursWork() {
        if hasOpenedTheTourConversation, let tourConversationIdentifier = progress.tourConversationIdentifier {
            host.stopTheToursWork(tourConversationIdentifier, tourStartedTasksStillRunning())
            host.reopenConversation(conversationOpenBeforeTheTour, tourConversationIdentifier)
        }
        forgetThisVisit()
    }

    private func tourStartedTasksStillRunning() -> [UUID] {
        progress.tourStartedTaskIdentifiers.filter { tourTaskIdentifier in
            guard let latestStatus = latestTaskStatusByIdentifier[tourTaskIdentifier] else { return false }
            return !latestStatus.isFinished
        }
    }

    private func forgetThisVisit() {
        tourTaskIdentifiersSeenFinished = []
        hasOpenedTheTourConversation = false
        isWaitingToOpenTheTourConversation = false
        tourConversationProblem = nil
        dictationFieldText = ""
        resetTheDemoSignals()
    }

    // MARK: What the demos watch

    private func handle(_ companionEvent: CompanionEvent) {
        guard let currentDemo, !isCurrentDemoDone else { return }
        switch (companionEvent, currentDemo) {
        case let (.guidancePlaced(pointer, annotations, _), .askAboutTheScreen):
            // Only the tour chat's turn pointing counts, not another chat's.
            guard isTheTourChatsTurn(host.conversationOfTheCurrentTurn()) else { return }
            if pointer != nil || !annotations.isEmpty {
                markTheCurrentDemoDone()
            }
        case (.dictationListening, .dictation):
            if isIgnoringTheTakeFromBeforeTheDemo { return }
            // Sent again when a tap makes the take hands-free: the take's
            // start is the first one.
            if dictationFieldTextAtTakeStart == nil || isWaitingForDictatedWords {
                dictationFieldTextAtTakeStart = dictationFieldText
                isWaitingForDictatedWords = false
            }
        case (.dictationFinished, .dictation):
            if isIgnoringTheTakeFromBeforeTheDemo {
                isIgnoringTheTakeFromBeforeTheDemo = false
                return
            }
            guard dictationFieldTextAtTakeStart != nil else { return }
            if fieldChangedSinceTheTakeStarted(dictationFieldText) {
                markTheCurrentDemoDone()
            } else {
                isWaitingForDictatedWords = true
            }
        default:
            break
        }
    }

    private func noteDictationFieldChanged(to newFieldText: String) {
        guard currentDemo == .dictation, !isCurrentDemoDone, isWaitingForDictatedWords,
              fieldChangedSinceTheTakeStarted(newFieldText) else { return }
        markTheCurrentDemoDone()
    }

    private func fieldChangedSinceTheTakeStarted(_ fieldText: String) -> Bool {
        guard let dictationFieldTextAtTakeStart else { return false }
        return fieldText != dictationFieldTextAtTakeStart
            && !fieldText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func noteConsentedStepPerformed(inConversationWithIdentifier stepConversationIdentifier: UUID?) {
        guard currentDemo == .oneConsentedStep, !isCurrentDemoDone,
              isTheTourChatsTurn(stepConversationIdentifier) else { return }
        markTheCurrentDemoDone()
    }

    private func isTheTourChatsTurn(_ turnConversationIdentifier: UUID?) -> Bool {
        guard hasOpenedTheTourConversation, let tourConversationIdentifier = progress.tourConversationIdentifier else { return false }
        return turnConversationIdentifier == tourConversationIdentifier
    }

    private func noteTaskSnapshots(_ taskSnapshots: [GuidedTourTaskSnapshot]) {
        latestTaskStatusByIdentifier = Dictionary(
            taskSnapshots.map { taskSnapshot in (taskSnapshot.taskIdentifier, taskSnapshot.status) },
            uniquingKeysWith: { _, newerStatus in newerStatus }
        )
        guard isActive, hasOpenedTheTourConversation,
              let tourConversationIdentifier = progress.tourConversationIdentifier else { return }
        for taskSnapshot in taskSnapshots where taskSnapshot.originConversationIdentifier == tourConversationIdentifier {
            let taskIdentifier = taskSnapshot.taskIdentifier
            // A new task from the tour's chat, seen before it finished: the demo started it.
            if !progress.tourStartedTaskIdentifiers.contains(taskIdentifier),
               !taskIdentifiersSeenBeforeTheTourChatOpened.contains(taskIdentifier),
               !taskSnapshot.status.isFinished {
                progress.tourStartedTaskIdentifiers.append(taskIdentifier)
                saveProgress()
            }
            guard progress.tourStartedTaskIdentifiers.contains(taskIdentifier),
                  taskSnapshot.status.isFinished,
                  tourTaskIdentifiersSeenFinished.insert(taskIdentifier).inserted,
                  currentDemo == .backgroundTask, !isCurrentDemoDone else { continue }
            // Only a task that finished its work counts; one that failed or
            // was stopped says so, and the user can try again or skip.
            if taskSnapshot.status == .done {
                backgroundTaskFailure = nil
                markTheCurrentDemoDone()
            } else {
                let failureReason = taskSnapshot.failureReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                backgroundTaskFailure = failureReason.isEmpty ? GuidedTourText.taskDidNotFinish : failureReason
            }
        }
    }

    /// Try again, after the demo's task failed: the card waits for the user
    /// to ask once more in the tour's chat (the tour never asks for them).
    func tryTheBackgroundTaskAgain() {
        guard currentDemo == .backgroundTask else { return }
        backgroundTaskFailure = nil
    }

    private func markTheCurrentDemoDone() {
        guard let currentDemo else { return }
        progress.outcomes[currentDemo] = .done
        saveProgress()
    }

    private func resetTheDemoSignals() {
        dictationFieldTextAtTakeStart = nil
        isWaitingForDictatedWords = false
        backgroundTaskFailure = nil
        // A take already going when the dictation demo comes up began
        // elsewhere: its events don't count.
        isIgnoringTheTakeFromBeforeTheDemo = isActive && currentDemo == .dictation && host.isDictationTakeActive()
    }

    // MARK: Helpers

    /// False, with the reason shown, when the chat couldn't open (a reply
    /// still streams); nothing about the tour changes then.
    private func openTheTourConversation() -> Bool {
        guard let tourConversationIdentifier = host.openTourConversation(progress.tourConversationIdentifier) else {
            tourConversationProblem = GuidedTourText.finishTheReplyFirst
            return false
        }
        tourConversationProblem = nil
        progress.tourConversationIdentifier = tourConversationIdentifier
        hasOpenedTheTourConversation = true
        taskIdentifiersSeenBeforeTheTourChatOpened = Set(latestTaskStatusByIdentifier.keys)
            .subtracting(progress.tourStartedTaskIdentifiers)
        // A task of the tour's that finished while it was away doesn't count now.
        tourTaskIdentifiersSeenFinished = Set(progress.tourStartedTaskIdentifiers.filter { tourTaskIdentifier in
            latestTaskStatusByIdentifier[tourTaskIdentifier]?.isFinished == true
        })
        return true
    }

    private func saveProgress() {
        guard progress.hasPassedIntroduction else { return }
        progressStore.save(progress)
        hasProgressToResume = true
    }

    /// Developer mode's "Reset progress": a tour that was left is forgotten,
    /// so Resume starts it from the introduction. Never while it runs.
    func resetSavedProgress() {
        guard !isActive else { return }
        forgetSavedProgress()
    }

    private func forgetSavedProgress() {
        progressStore.clear()
        hasProgressToResume = false
    }

    private func showHintForTheCurrentDemo() {
        guard let currentDemo, availability(of: currentDemo) == .ready else { return }
        host.showStatusPillHint(currentDemo.statusPillHint(
            pushToTalkShortcutText: pushToTalkShortcutText(),
            dictateKeyText: dictateKeyText()
        ))
    }
}
