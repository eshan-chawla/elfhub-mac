//
//  GuidedTourTests.swift
//  elfhubTests
//
//  The tour (GuidedTutorialController): demos passed over when their
//  feature isn't set up, the consented step left to the real consent gate
//  and the user's own words, leaving at any step, resuming, spend limits,
//  and Reduce Motion. Everything stands in for the app: no network, no
//  real chats, tasks or settings.
//

import Combine
import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct GuidedTourTests {

    // MARK: - Stand-ins

    /// Records what the tour asked of the app.
    final class RecordingTourHost {
        var conversationOpenBeforeTheTour: UUID? = UUID()
        let newTourConversationIdentifier = UUID()
        var openTourConversationRequests: [UUID?] = []
        /// Each leave's tour chat and the tasks it asked to cancel.
        var stopTheToursWorkRequests: [(tourConversationIdentifier: UUID, tourTaskIdentifiers: [UUID])] = []
        var reopenedConversationIdentifiers: [UUID?] = []
        var reopenCancellationCount = 0
        /// The chat of the newest turn; nil stands for the tour's own chat.
        var conversationOfTheCurrentTurn: UUID? = nil
        var isDictationTakeActive = false
        var statusPillHints: [String] = []
        /// As the app does while a reply streams: no chat can be opened.
        var refusesToOpenTheTourConversation = false

        var host: GuidedTourHost {
            GuidedTourHost(
                currentConversationIdentifier: { [unowned self] in self.conversationOpenBeforeTheTour },
                openTourConversation: { [unowned self] savedIdentifier in
                    self.openTourConversationRequests.append(savedIdentifier)
                    if self.refusesToOpenTheTourConversation { return nil }
                    return savedIdentifier ?? self.newTourConversationIdentifier
                },
                stopTheToursWork: { [unowned self] tourConversationIdentifier, tourTaskIdentifiers in
                    self.stopTheToursWorkRequests.append((tourConversationIdentifier, tourTaskIdentifiers))
                },
                reopenConversation: { [unowned self] conversationIdentifier, _ in
                    self.reopenedConversationIdentifiers.append(conversationIdentifier)
                },
                cancelReopeningTheEarlierChat: { [unowned self] in self.reopenCancellationCount += 1 },
                conversationOfTheCurrentTurn: { [unowned self] in
                    self.conversationOfTheCurrentTurn ?? self.newTourConversationIdentifier
                },
                isDictationTakeActive: { [unowned self] in self.isDictationTakeActive },
                showStatusPillHint: { [unowned self] hint in self.statusPillHints.append(hint) }
            )
        }
    }

    /// Everything set up, nothing at a limit.
    static let everythingSetUp = GuidedTourSetupFacts(
        hasLanguageModel: true,
        languageModelCallsTools: true,
        languageModelSeesScreen: true,
        screenWorkModelCanAct: true,
        hasScreenRecordingPermission: true,
        isActionModeOn: true,
        hasAccessibilityPermission: true,
        isVoiceInputOn: true,
        hasMicrophonePermission: true,
        speechToTextProblem: nil,
        isDictateKeySet: true
    )

    struct TourUnderTest {
        let controller: GuidedTutorialController
        let recordingHost: RecordingTourHost
        let companionEventBus: CompanionEventBus
        let consentedStepPerformed: PassthroughSubject<UUID?, Never>
        let taskSnapshots: CurrentValueSubject<[GuidedTourTaskSnapshot], Never>
        let progressStore: GuidedTourProgressStore

        /// Skips demos until `demo` is on screen, at most once per demo (a
        /// tour that never gets there fails instead of looping).
        @MainActor func skipUntil(_ demo: GuidedTourDemo) {
            for _ in GuidedTourDemo.allCases where controller.currentDemo != demo {
                controller.skipCurrentDemo()
            }
            #expect(controller.currentDemo == demo)
        }
    }

    static func makeProgressStore() -> GuidedTourProgressStore {
        let suiteName = "GuidedTourTests-\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        userDefaults.removePersistentDomain(forName: suiteName)
        return GuidedTourProgressStore(userDefaults: userDefaults)
    }

    static func makeTour(
        setupFacts: GuidedTourSetupFacts = everythingSetUp,
        progressStore suppliedProgressStore: GuidedTourProgressStore? = nil,
        recordingHost suppliedRecordingHost: RecordingTourHost? = nil
    ) -> TourUnderTest {
        let progressStore = suppliedProgressStore ?? makeProgressStore()
        let recordingHost = suppliedRecordingHost ?? RecordingTourHost()
        let companionEventBus = CompanionEventBus()
        let consentedStepPerformed = PassthroughSubject<UUID?, Never>()
        let taskSnapshots = CurrentValueSubject<[GuidedTourTaskSnapshot], Never>([])
        let controller = GuidedTutorialController(
            companionEventBus: companionEventBus,
            consentedStepPerformed: consentedStepPerformed.eraseToAnyPublisher(),
            taskSnapshots: taskSnapshots.eraseToAnyPublisher(),
            host: recordingHost.host,
            progressStore: progressStore
        )
        controller.setupFacts = { setupFacts }
        return TourUnderTest(
            controller: controller,
            recordingHost: recordingHost,
            companionEventBus: companionEventBus,
            consentedStepPerformed: consentedStepPerformed,
            taskSnapshots: taskSnapshots,
            progressStore: progressStore
        )
    }

    /// A chat view model on throwaway storage, as the app's own.
    static func makeIsolatedTextChatViewModel() -> (textChatViewModel: TextChatViewModel, cleanUp: () -> Void) {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-tests-guided-tour-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "elfhub-tests-guided-tour-\(UUID().uuidString)"
        let chatConversationStore = ChatConversationStore(
            storageDirectoryURL: storageDirectoryURL,
            userDefaults: UserDefaults(suiteName: userDefaultsSuiteName)!
        )
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        return (textChatViewModel, {
            try? FileManager.default.removeItem(at: storageDirectoryURL)
            UserDefaults().removePersistentDomain(forName: userDefaultsSuiteName)
        })
    }

    /// A typed reply that streams until it's stopped.
    static func answerThatStreamsUntilStopped(
        _ typedTurnRequest: TextChatViewModel.TypedTurnRequest
    ) async throws -> CompanionTurnPipeline.TurnResult {
        try await Task.sleep(for: .seconds(600))
        return CompanionTurnPipeline.TurnResult(
            spokenText: "ok",
            consentCardIsPending: false,
            originalScreenshotJPEGData: nil,
            shownUserInk: nil,
            shownScreenGuidance: nil,
            shownNotepad: nil
        )
    }

    static func waitUntilNotResponding(_ textChatViewModel: TextChatViewModel) async {
        for _ in 0..<300 where textChatViewModel.isResponding {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    static let pointerOnTheAppleMenu = PlacedPointer(
        appKitGlobalPoint: CGPoint(x: 10, y: 890),
        displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        label: "Apple menu",
        highlightedElementFrame: nil
    )

    // MARK: - Demos that aren't set up

    @Test func eachMissingSetupPassesOverItsDemoWithOneLineAndWhereToSetItUp() {
        func availabilities(_ change: (inout GuidedTourSetupFacts) -> Void) -> [GuidedTourDemo: GuidedTourDemoAvailability] {
            var setupFacts = Self.everythingSetUp
            change(&setupFacts)
            return Dictionary(uniqueKeysWithValues: GuidedTourDemo.allCases.map { ($0, setupFacts.availability(of: $0)) })
        }
        func setUpPlace(_ availability: GuidedTourDemoAvailability?) -> SettingsCategory? {
            guard case let .notSetUp(reason, setUpIn) = availability else { return nil }
            // One line, short enough for a row.
            #expect(!reason.contains("\n"))
            #expect(reason.count <= 80)
            return setUpIn
        }

        #expect(GuidedTourDemo.allCases.allSatisfy { Self.everythingSetUp.availability(of: $0) == .ready })

        let noLanguageModel = availabilities { $0.hasLanguageModel = false }
        #expect(setUpPlace(noLanguageModel[.askAboutTheScreen]) == .models)
        #expect(setUpPlace(noLanguageModel[.oneConsentedStep]) == .models)
        #expect(setUpPlace(noLanguageModel[.backgroundTask]) == .models)
        #expect(noLanguageModel[.dictation] == .ready)

        // A model without tools still points with tags: asking about the
        // screen needs only sight; the step and the task need tools.
        let noTools = availabilities { $0.languageModelCallsTools = false }
        #expect(noTools[.askAboutTheScreen] == .ready)
        #expect(setUpPlace(noTools[.oneConsentedStep]) == .models)
        #expect(setUpPlace(noTools[.backgroundTask]) == .models)
        #expect(noTools[.dictation] == .ready)

        // The step is seen by the screen-work model, so a main model that
        // can't see doesn't stop it while that one can act.
        let noVision = availabilities { $0.languageModelSeesScreen = false }
        #expect(setUpPlace(noVision[.askAboutTheScreen]) == .models)
        #expect(noVision[.oneConsentedStep] == .ready)
        #expect(noVision[.backgroundTask] == .ready)

        let noScreenWorkModel = availabilities { $0.screenWorkModelCanAct = false }
        #expect(setUpPlace(noScreenWorkModel[.oneConsentedStep]) == .models)
        #expect(noScreenWorkModel[.askAboutTheScreen] == .ready)
        #expect(noScreenWorkModel[.backgroundTask] == .ready)

        let noScreenRecording = availabilities { $0.hasScreenRecordingPermission = false }
        #expect(setUpPlace(noScreenRecording[.askAboutTheScreen]) == .privacy)
        #expect(setUpPlace(noScreenRecording[.oneConsentedStep]) == .privacy)
        #expect(noScreenRecording[.backgroundTask] == .ready)
        #expect(noScreenRecording[.dictation] == .ready)

        let actionModeOff = availabilities { $0.isActionModeOn = false }
        #expect(setUpPlace(actionModeOff[.oneConsentedStep]) == .tools)
        #expect(actionModeOff[.askAboutTheScreen] == .ready)
        #expect(actionModeOff[.backgroundTask] == .ready)

        let noAccessibility = availabilities { $0.hasAccessibilityPermission = false }
        #expect(setUpPlace(noAccessibility[.oneConsentedStep]) == .privacy)
        // Dictation types its words through Accessibility.
        #expect(setUpPlace(noAccessibility[.dictation]) == .privacy)
        #expect(noAccessibility[.askAboutTheScreen] == .ready)
        #expect(noAccessibility[.backgroundTask] == .ready)

        let typingOnly = availabilities { $0.isVoiceInputOn = false }
        #expect(setUpPlace(typingOnly[.dictation]) == .controls)
        // Asking about the screen can be typed.
        #expect(typingOnly[.askAboutTheScreen] == .ready)

        let noMicrophone = availabilities { $0.hasMicrophonePermission = false }
        #expect(setUpPlace(noMicrophone[.dictation]) == .privacy)

        let noSpeechToText = availabilities { $0.speechToTextProblem = "Add an ElevenLabs key to use Scribe." }
        #expect(noSpeechToText[.dictation] == .notSetUp(reason: "Add an ElevenLabs key to use Scribe.", setUpIn: .models))

        let noDictateKey = availabilities { $0.isDictateKeySet = false }
        #expect(setUpPlace(noDictateKey[.dictation]) == .controls)
        #expect(noDictateKey[.askAboutTheScreen] == .ready)
    }

    @Test func theTourPassesOverADemoThatIsntSetUpAndSaysWhy() {
        var setupFacts = Self.everythingSetUp
        setupFacts.isActionModeOn = false
        let tour = Self.makeTour(setupFacts: setupFacts)
        tour.controller.start()
        tour.controller.beginDemos()
        #expect(tour.controller.currentDemo == .askAboutTheScreen)

        tour.companionEventBus.emit(.guidancePlaced(pointer: Self.pointerOnTheAppleMenu, annotations: []))
        tour.controller.goToNextDemo()

        #expect(tour.controller.progress.outcomes[.oneConsentedStep] == .notSetUp)
        #expect(tour.controller.currentDemo == .dictation)

        // Set up afterwards: the user can try it from the list.
        tour.controller.setupFacts = { Self.everythingSetUp }
        tour.controller.tryDemoAgain(.oneConsentedStep)
        #expect(tour.controller.currentDemo == .oneConsentedStep)
        #expect(tour.controller.progress.outcomes[.oneConsentedStep] == nil)
    }

    // MARK: - Spend limits

    @Test func aDemoAtItsSpendLimitSaysSoAndOffersSkip() {
        var setupFacts = Self.everythingSetUp
        let stopWords = "You've reached your monthly Anthropic limit ($5.00)."
        setupFacts.languageModelSpendLimitStop = stopWords
        setupFacts.speechToTextSpendLimitStop = "You've reached your monthly ElevenLabs limit ($2.00)."
        #expect(setupFacts.availability(of: .askAboutTheScreen) == .atSpendLimit(reason: stopWords))
        #expect(setupFacts.availability(of: .oneConsentedStep) == .atSpendLimit(reason: stopWords))
        #expect(setupFacts.availability(of: .backgroundTask) == .atSpendLimit(reason: stopWords))
        #expect(setupFacts.availability(of: .dictation) == .atSpendLimit(reason: "You've reached your monthly ElevenLabs limit ($2.00)."))

        // A missing setup is told before a limit.
        setupFacts.isActionModeOn = false
        guard case .notSetUp = setupFacts.availability(of: .oneConsentedStep) else {
            Issue.record("expected notSetUp")
            return
        }

        // The tour stays on the demo (it isn't passed over) until the user skips.
        let tour = Self.makeTour(setupFacts: setupFacts)
        tour.controller.start()
        tour.controller.beginDemos()
        #expect(tour.controller.currentDemo == .askAboutTheScreen)
        tour.controller.skipCurrentDemo()
        #expect(tour.controller.progress.outcomes[.askAboutTheScreen] == .skipped)
        #expect(tour.controller.progress.outcomes[.oneConsentedStep] == .notSetUp)
        #expect(tour.controller.currentDemo == .dictation)
    }

    // MARK: - Nothing moves on by itself

    @Test func aDemoThatWorkedWaitsForNext() {
        let tour = Self.makeTour()
        tour.controller.start()
        #expect(tour.controller.isActive)
        #expect(tour.controller.phase == .introduction)
        tour.controller.beginDemos()
        #expect(tour.controller.phase == .demo(.askAboutTheScreen))
        #expect(!tour.controller.isCurrentDemoDone)

        // Annotations-free guidance with no pointer isn't pointing.
        tour.companionEventBus.emit(.guidancePlaced(pointer: nil, annotations: []))
        #expect(!tour.controller.isCurrentDemoDone)

        tour.companionEventBus.emit(.guidancePlaced(pointer: Self.pointerOnTheAppleMenu, annotations: []))
        #expect(tour.controller.isCurrentDemoDone)
        #expect(tour.controller.phase == .demo(.askAboutTheScreen))

        tour.controller.goToNextDemo()
        #expect(tour.controller.phase == .demo(.oneConsentedStep))
        // Next does nothing before the demo worked.
        tour.controller.goToNextDemo()
        #expect(tour.controller.phase == .demo(.oneConsentedStep))
        #expect(tour.recordingHost.statusPillHints.count == 2)
    }

    // MARK: - The consented step

    @Test func theConsentedStepCountsOnlyAStepThatPassedTheConsentGate() {
        let tour = Self.makeTour()
        tour.controller.start()
        tour.controller.beginDemos()
        tour.controller.skipCurrentDemo()
        #expect(tour.controller.currentDemo == .oneConsentedStep)

        // Pointing, a progress note or the pill's acting line isn't a step.
        tour.companionEventBus.emit(.guidancePlaced(pointer: Self.pointerOnTheAppleMenu, annotations: []))
        tour.companionEventBus.emit(.actionsStarted(summary: "Clicking Go"))
        tour.companionEventBus.emit(.computerUseRunStarted)
        #expect(!tour.controller.isCurrentDemoDone)

        // A step from another chat's turn, or background work's, isn't the tour's.
        tour.consentedStepPerformed.send(UUID())
        tour.consentedStepPerformed.send(nil)
        #expect(!tour.controller.isCurrentDemoDone)

        // ScreenActionCoordinator says the tour chat's step went through after its gate.
        tour.consentedStepPerformed.send(tour.recordingHost.newTourConversationIdentifier)
        #expect(tour.controller.isCurrentDemoDone)
    }

    @Test func theTourExampleIsAHarmlessStepTheRealGateJudgesOnTheUsersOwnWords() throws {
        let examplePhrase = try #require(GuidedTourDemo.oneConsentedStep.examplePhrase)
        let goMenuFacts = AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: CGRect(x: 200, y: 0, width: 30, height: 24),
            role: "AXMenuBarItem",
            subrole: nil,
            title: "Go",
            isSecureTextField: false,
            isDefaultButton: false,
            owningApplicationBundleIdentifier: "com.apple.finder"
        )
        let clickOnGo = CompanionScreenAction.click(screenshotPixel: CGPoint(x: 210, y: 10), label: "Go menu", screenNumber: nil)
        let usersOwnWordsContext = ScreenActionConsentContext(
            action: clickOnGo,
            targetElementFacts: goMenuFacts,
            frontmostApplicationBundleIdentifier: "com.apple.finder",
            isTargetApplicationPrivacyBlocked: false,
            userUtterance: examplePhrase
        )
        // Said by the user, the example is an ordinary step: shown, then done.
        #expect(ConsentPolicy.evaluate(usersOwnWordsContext) == .proceedWithPreview)
        #expect(ConsentPolicy.consequentialEffect(of: usersOwnWordsContext) == nil)
        #expect(ConsentPolicy.authorizedEffects(fromUserUtterance: examplePhrase).isEmpty)
    }

    @Test func goingThroughTheWholeTourNeverSpeaksForTheUserOrAnswersACard() async throws {
        // The real chat and the real consent gate, driven through every demo,
        // Next, Skip, Try it now and Leave tour: the tour's own words never
        // become the user's — nothing is sent, the composer stays empty and
        // a card waiting from another chat is neither answered nor withdrawn.
        let (textChatViewModel, cleanUpChats) = Self.makeIsolatedTextChatViewModel()
        defer { cleanUpChats() }
        var typedTurnRequestCount = 0
        textChatViewModel.typedTurnResponderForTests = { typedTurnRequest in
            typedTurnRequestCount += 1
            return try await Self.answerThatStreamsUntilStopped(typedTurnRequest)
        }
        let preferencesSuiteName = "GuidedTourTests-preferences-\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: preferencesSuiteName)!
        defer { preferences.removePersistentDomain(forName: preferencesSuiteName) }
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: FakeComputerUseWakeGuard(), preferences: preferences)
        let otherChatTurnToken = screenActionCoordinator.beginTurn(conversationIdentifier: UUID())
        screenActionCoordinator.armPendingConsent(
            resolvedActions: [Self.resolvedClick()],
            screenCaptures: [],
            userUtterance: "click export",
            spokenIntroduction: nil
        )
        let waitingConsentIdentifier = try #require(screenActionCoordinator.pendingConsent?.id)

        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: elfsDirectory) }
        let elfTaskScheduler = ElfTaskScheduler(
            elfManager: ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently),
            languageModelProviderForWorker: { _ in ScriptedLanguageModelProvider(scriptedResponses: []) }
        )

        var setupFacts = Self.everythingSetUp
        setupFacts.isActionModeOn = false
        let companionEventBus = CompanionEventBus()
        let taskSnapshots = CurrentValueSubject<[GuidedTourTaskSnapshot], Never>([])
        let controller = GuidedTutorialController(
            companionEventBus: companionEventBus,
            consentedStepPerformed: screenActionCoordinator.consentedStepPerformed.eraseToAnyPublisher(),
            taskSnapshots: taskSnapshots.eraseToAnyPublisher(),
            host: GuidedTourHost(
                currentConversationIdentifier: { textChatViewModel.activeConversation.id },
                openTourConversation: { _ in textChatViewModel.openTourConversation() },
                stopTheToursWork: { tourConversationIdentifier, tourTaskIdentifiers in
                    GuidedTourWorkStopper(
                        screenActionCoordinator: screenActionCoordinator,
                        textChatViewModel: textChatViewModel,
                        elfTaskScheduler: elfTaskScheduler
                    ).stopTheToursWork(tourConversationIdentifier: tourConversationIdentifier, tourTaskIdentifiers: tourTaskIdentifiers)
                },
                conversationOfTheCurrentTurn: { screenActionCoordinator.currentTurnConversationIdentifier }
            ),
            progressStore: Self.makeProgressStore()
        )
        controller.setupFacts = { setupFacts }

        controller.start()
        controller.beginDemos()
        controller.skipCurrentDemo()
        setupFacts.isActionModeOn = true
        controller.tryDemoAgain(.oneConsentedStep)
        controller.skipCurrentDemo()
        controller.dictationFieldText = "typed by hand"
        controller.skipCurrentDemo()
        controller.tryTheBackgroundTaskAgain()
        controller.leaveTour()
        controller.resume()
        controller.leaveTour()

        #expect(typedTurnRequestCount == 0)
        #expect(!textChatViewModel.isResponding)
        #expect(textChatViewModel.draft.isEmpty)
        #expect(screenActionCoordinator.pendingConsent?.id == waitingConsentIdentifier)
        #expect(screenActionCoordinator.isCurrentTurn(otherChatTurnToken))
        screenActionCoordinator.cancelPendingActions(speakDenial: false)
    }

    // MARK: - Opening the tour's chat

    @Test func theTourChatNeverOpensOverAReplyStillStreaming() async throws {
        let (textChatViewModel, cleanUp) = Self.makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        textChatViewModel.typedTurnResponderForTests = Self.answerThatStreamsUntilStopped
        textChatViewModel.draft = "what's on my screen?"
        textChatViewModel.sendDraft()
        #expect(textChatViewModel.isResponding)
        let usersChatIdentifier = textChatViewModel.activeConversation.id

        // While the reply streams, the user's chat is never taken for the tour's.
        #expect(textChatViewModel.openTourConversation() == nil)
        #expect(textChatViewModel.activeConversation.id == usersChatIdentifier)

        textChatViewModel.stopCurrentReply()
        await Self.waitUntilNotResponding(textChatViewModel)
        let tourConversationIdentifier = try #require(textChatViewModel.openTourConversation())
        #expect(tourConversationIdentifier != usersChatIdentifier)
        #expect(textChatViewModel.activeConversation.id == tourConversationIdentifier)
        #expect(textChatViewModel.activeConversation.messages.isEmpty)
    }

    @Test func aTourWhoseChatCantOpenStaysOnTheIntroductionAndSaysWhy() {
        let recordingHost = RecordingTourHost()
        recordingHost.refusesToOpenTheTourConversation = true
        let tour = Self.makeTour(recordingHost: recordingHost)
        tour.controller.start()
        tour.controller.beginDemos()
        #expect(tour.controller.phase == .introduction)
        #expect(tour.controller.tourConversationProblem == GuidedTourText.finishTheReplyFirst)
        #expect(tour.controller.progress.tourConversationIdentifier == nil)
        #expect(tour.progressStore.load() == nil)
        #expect(recordingHost.statusPillHints.isEmpty)

        // Once the reply is over, starting again works.
        recordingHost.refusesToOpenTheTourConversation = false
        tour.controller.beginDemos()
        #expect(tour.controller.phase == .demo(.askAboutTheScreen))
        #expect(tour.controller.tourConversationProblem == nil)
        #expect(tour.controller.progress.tourConversationIdentifier == recordingHost.newTourConversationIdentifier)
    }

    @Test func aResumedTourWhoseChatCantOpenWaitsOnTheIntroduction() {
        let progressStore = Self.makeProgressStore()
        let firstVisit = Self.makeTour(progressStore: progressStore)
        firstVisit.controller.start()
        firstVisit.controller.beginDemos()
        firstVisit.controller.skipCurrentDemo()
        firstVisit.controller.leaveTour()

        let recordingHost = RecordingTourHost()
        recordingHost.refusesToOpenTheTourConversation = true
        let secondVisit = Self.makeTour(progressStore: progressStore, recordingHost: recordingHost)
        secondVisit.controller.resume()
        #expect(secondVisit.controller.phase == .introduction)
        #expect(secondVisit.controller.tourConversationProblem == GuidedTourText.finishTheReplyFirst)

        recordingHost.refusesToOpenTheTourConversation = false
        secondVisit.controller.beginDemos()
        #expect(secondVisit.controller.currentDemo == .oneConsentedStep)
        #expect(secondVisit.controller.progress.outcomes[.askAboutTheScreen] == .skipped)
    }

    // MARK: - Leaving

    @Test func leavingAtTheIntroductionTouchesNothing() {
        let tour = Self.makeTour()
        tour.controller.start()
        tour.controller.leaveTour()
        #expect(!tour.controller.isActive)
        #expect(tour.recordingHost.stopTheToursWorkRequests.isEmpty)
        #expect(tour.recordingHost.reopenedConversationIdentifiers.isEmpty)
        #expect(tour.recordingHost.openTourConversationRequests.isEmpty)
        // Nothing to resume from before the first demo.
        #expect(!tour.controller.hasProgressToResume)
    }

    @Test func leavingAtAnyDemoStopsItsWorkAndBringsBackTheChat() {
        for demoToLeaveAt in GuidedTourDemo.allCases {
            let tour = Self.makeTour()
            let chatBeforeTheTour = tour.recordingHost.conversationOpenBeforeTheTour
            tour.controller.start()
            tour.controller.beginDemos()
            tour.skipUntil(demoToLeaveAt)
            tour.controller.dictationFieldText = "half a sentence"
            tour.controller.leaveTour()

            #expect(!tour.controller.isActive)
            #expect(tour.recordingHost.stopTheToursWorkRequests.map(\.tourConversationIdentifier)
                == [tour.recordingHost.newTourConversationIdentifier], "left at \(demoToLeaveAt)")
            #expect(tour.recordingHost.reopenedConversationIdentifiers == [chatBeforeTheTour])
            #expect(tour.controller.dictationFieldText.isEmpty)
        }
    }

    @Test func leavingCancelsOnlyTheTasksTheDemosStarted() {
        let tour = Self.makeTour()
        let tourConversationIdentifier = tour.recordingHost.newTourConversationIdentifier
        let usersOwnTaskIdentifier = UUID()
        // The user's own task, already running when the tour's chat opened.
        tour.taskSnapshots.send([
            GuidedTourTaskSnapshot(taskIdentifier: usersOwnTaskIdentifier, originConversationIdentifier: UUID(), status: .running),
        ])
        tour.controller.start()
        tour.controller.beginDemos()
        let tourTaskIdentifier = UUID()
        let finishedTourTaskIdentifier = UUID()
        let otherChatsTaskIdentifier = UUID()
        tour.taskSnapshots.send([
            GuidedTourTaskSnapshot(taskIdentifier: usersOwnTaskIdentifier, originConversationIdentifier: UUID(), status: .running),
            GuidedTourTaskSnapshot(taskIdentifier: tourTaskIdentifier, originConversationIdentifier: tourConversationIdentifier, status: .running),
            GuidedTourTaskSnapshot(taskIdentifier: finishedTourTaskIdentifier, originConversationIdentifier: tourConversationIdentifier, status: .running),
            GuidedTourTaskSnapshot(taskIdentifier: otherChatsTaskIdentifier, originConversationIdentifier: UUID(), status: .running),
        ])
        tour.taskSnapshots.send([
            GuidedTourTaskSnapshot(taskIdentifier: usersOwnTaskIdentifier, originConversationIdentifier: UUID(), status: .running),
            GuidedTourTaskSnapshot(taskIdentifier: tourTaskIdentifier, originConversationIdentifier: tourConversationIdentifier, status: .running),
            GuidedTourTaskSnapshot(taskIdentifier: finishedTourTaskIdentifier, originConversationIdentifier: tourConversationIdentifier, status: .done),
            GuidedTourTaskSnapshot(taskIdentifier: otherChatsTaskIdentifier, originConversationIdentifier: UUID(), status: .running),
        ])
        #expect(tour.controller.progress.tourStartedTaskIdentifiers == [tourTaskIdentifier, finishedTourTaskIdentifier])
        tour.controller.leaveTour()
        #expect(tour.recordingHost.stopTheToursWorkRequests.count == 1)
        #expect(tour.recordingHost.stopTheToursWorkRequests.first?.tourTaskIdentifiers == [tourTaskIdentifier])
    }

    @Test func closingTheTourCancelsNothing() {
        let tour = Self.makeTour()
        let tourConversationIdentifier = tour.recordingHost.newTourConversationIdentifier
        let chatBeforeTheTour = tour.recordingHost.conversationOpenBeforeTheTour
        tour.controller.start()
        tour.controller.beginDemos()
        tour.taskSnapshots.send([
            GuidedTourTaskSnapshot(taskIdentifier: UUID(), originConversationIdentifier: tourConversationIdentifier, status: .running),
        ])
        for _ in GuidedTourDemo.allCases {
            tour.controller.skipCurrentDemo()
        }
        #expect(tour.controller.phase == .finished)
        tour.controller.finishTour()
        // The tour's chat and its still-running task stay with the user's.
        #expect(tour.recordingHost.stopTheToursWorkRequests.isEmpty)
        #expect(tour.recordingHost.reopenedConversationIdentifiers == [chatBeforeTheTour])
    }

    @Test func leavingWithTheRealStopLeavesEveryoneElsesWorkRunning() async throws {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: elfsDirectory) }
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        let slowProvider = ScriptedLanguageModelProvider(scriptedResponses: [])
        slowProvider.responseDelayInSeconds = 30
        let elfTaskScheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in slowProvider })
        let preferencesSuiteName = "GuidedTourTests-preferences-\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: preferencesSuiteName)!
        defer { preferences.removePersistentDomain(forName: preferencesSuiteName) }
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: FakeComputerUseWakeGuard(), preferences: preferences)
        let (textChatViewModel, cleanUpChats) = Self.makeIsolatedTextChatViewModel()
        defer { cleanUpChats() }
        let guidedTourWorkStopper = GuidedTourWorkStopper(
            screenActionCoordinator: screenActionCoordinator,
            textChatViewModel: textChatViewModel,
            elfTaskScheduler: elfTaskScheduler
        )
        let tourConversationIdentifier = UUID()
        let otherChatIdentifier = UUID()

        // A Dictate take going on in another app.
        let focusedFieldDictationController = FocusedFieldDictationController(
            buddyDictationManager: BuddyDictationManager(),
            companionEventBus: CompanionEventBus(),
            initialKeyBehavior: .holdToTalk,
            initialIsCleanupEnabled: false
        )
        focusedFieldDictationController.waitUntilKeyHasBeenHeldAlone = {}
        focusedFieldDictationController.beginRecordingAndTargetCapture = { _ in }
        focusedFieldDictationController.recordActionLogEntry = { _ in }
        focusedFieldDictationController.handle(.pressed)
        await focusedFieldDictationController.takeStartGateTask?.value
        #expect(focusedFieldDictationController.isTakeActive)

        // The user's own task in another chat, and the one the tour's demo started.
        let usersTask = try elfTaskScheduler.enqueue(
            elfIdentifier: "juniper", instruction: "summarise my notes", originConversationIdentifier: otherChatIdentifier
        )
        let tourTask = try elfTaskScheduler.enqueue(
            elfIdentifier: "juniper", instruction: "find three facts about otters", originConversationIdentifier: tourConversationIdentifier
        )

        // A typed reply streaming in another chat.
        textChatViewModel.typedTurnResponderForTests = Self.answerThatStreamsUntilStopped
        textChatViewModel.draft = "what's on my calendar?"
        textChatViewModel.sendDraft()
        #expect(textChatViewModel.isResponding)

        // A scheduled run's screen work holds the screen, its card up.
        let scheduledRunTurnToken = screenActionCoordinator.beginTurn()
        screenActionCoordinator.armPendingConsent(
            resolvedActions: [Self.resolvedClick()],
            screenCaptures: [],
            userUtterance: "check the weather",
            spokenIntroduction: nil,
            isBackgroundTaskFirstStep: true
        )

        let stoppedAReply = guidedTourWorkStopper.stopTheToursWork(
            tourConversationIdentifier: tourConversationIdentifier,
            tourTaskIdentifiers: [tourTask.id]
        )
        #expect(!stoppedAReply)
        #expect(screenActionCoordinator.isCurrentTurn(scheduledRunTurnToken))
        #expect(screenActionCoordinator.pendingConsent != nil)
        #expect(focusedFieldDictationController.isTakeActive)
        #expect(textChatViewModel.isResponding)
        #expect(elfTaskScheduler.task(withIdentifier: usersTask.id)?.status.isFinished == false)
        for _ in 0..<300 where elfTaskScheduler.task(withIdentifier: tourTask.id)?.status != .cancelled {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(elfTaskScheduler.task(withIdentifier: tourTask.id)?.status == .cancelled)

        // A card from another chat's turn stays up.
        let otherChatTurnToken = screenActionCoordinator.beginTurn(conversationIdentifier: otherChatIdentifier)
        screenActionCoordinator.armPendingConsent(
            resolvedActions: [Self.resolvedClick()],
            screenCaptures: [],
            userUtterance: "click export",
            spokenIntroduction: nil
        )
        guidedTourWorkStopper.stopTheToursWork(tourConversationIdentifier: tourConversationIdentifier, tourTaskIdentifiers: [])
        #expect(screenActionCoordinator.isCurrentTurn(otherChatTurnToken))
        #expect(screenActionCoordinator.pendingConsent != nil)

        // The tour chat's own turn: its card goes and its actions can't run.
        let tourTurnToken = screenActionCoordinator.beginTurn(conversationIdentifier: tourConversationIdentifier)
        screenActionCoordinator.armPendingConsent(
            resolvedActions: [Self.resolvedClick()],
            screenCaptures: [],
            userUtterance: "click the Finder's Go menu",
            spokenIntroduction: nil
        )
        guidedTourWorkStopper.stopTheToursWork(tourConversationIdentifier: tourConversationIdentifier, tourTaskIdentifiers: [])
        #expect(screenActionCoordinator.pendingConsent == nil)
        #expect(!screenActionCoordinator.isCurrentTurn(tourTurnToken))

        // The tour chat's own typed reply stops.
        textChatViewModel.stopCurrentReply()
        await Self.waitUntilNotResponding(textChatViewModel)
        let tourChatIdentifier = try #require(textChatViewModel.openTourConversation())
        textChatViewModel.draft = "where's the Apple menu?"
        textChatViewModel.sendDraft()
        #expect(guidedTourWorkStopper.stopTheToursWork(tourConversationIdentifier: tourChatIdentifier, tourTaskIdentifiers: []))
        await Self.waitUntilNotResponding(textChatViewModel)
        #expect(!textChatViewModel.isResponding)

        focusedFieldDictationController.cancelTake()
        elfTaskScheduler.cancel(taskIdentifier: usersTask.id)
        await elfTaskScheduler.waitUntilIdle()
    }

    static func resolvedClick() -> ResolvedScreenAction {
        ResolvedScreenAction(
            action: .click(screenshotPixel: CGPoint(x: 10, y: 10), label: "Go", screenNumber: nil),
            coreGraphicsTargetPoint: CGPoint(x: 10, y: 10),
            appKitTargetPoint: CGPoint(x: 10, y: 10),
            displayFrame: CGRect(x: 0, y: 0, width: 100, height: 100),
            targetElementFacts: nil,
            frontmostApplicationBundleIdentifier: "com.example.app",
            consentDecision: .proceedWithPreview,
            consequentialEffect: nil
        )
    }

    @Test func escLeavesTheTourOnlyWhenNothingElseWouldTakeIt() {
        #expect(GuidedTourEscapeFacts().leavesTheTour)
        let somethingElseForEsc: [GuidedTourEscapeFacts] = [
            GuidedTourEscapeFacts(isReplyStreaming: true),
            GuidedTourEscapeFacts(hasGuidanceOnScreen: true),
            GuidedTourEscapeFacts(isTakeRecording: true),
            GuidedTourEscapeFacts(isCardWaiting: true),
            GuidedTourEscapeFacts(isScreenAgentRunning: true),
        ]
        for escapeFacts in somethingElseForEsc {
            #expect(!escapeFacts.leavesTheTour, "\(escapeFacts)")
        }
        // The one-step demo says Esc stops the step and keeps the tour.
        let oneStepInstruction = GuidedTourDemo.oneConsentedStep.instruction(pushToTalkShortcutText: "⌃⌥", dictateKeyText: "fn")
        #expect(oneStepInstruction.contains("Esc stops the step"))
        #expect(oneStepInstruction.contains("the tour stays open"))
    }

    // MARK: - Resuming

    @Test func aTourThatWasLeftResumesWhereItWas() {
        let progressStore = Self.makeProgressStore()
        let firstVisit = Self.makeTour(progressStore: progressStore)
        firstVisit.controller.start()
        firstVisit.controller.beginDemos()
        firstVisit.companionEventBus.emit(.guidancePlaced(pointer: Self.pointerOnTheAppleMenu, annotations: []))
        firstVisit.controller.goToNextDemo()
        firstVisit.controller.skipCurrentDemo()
        firstVisit.controller.leaveTour()
        let tourConversationIdentifier = firstVisit.recordingHost.newTourConversationIdentifier

        let secondVisit = Self.makeTour(progressStore: progressStore)
        #expect(secondVisit.controller.hasProgressToResume)
        secondVisit.controller.resume()
        #expect(secondVisit.controller.isActive)
        #expect(secondVisit.controller.currentDemo == .dictation)
        #expect(secondVisit.controller.progress.outcomes[.askAboutTheScreen] == .done)
        #expect(secondVisit.controller.progress.outcomes[.oneConsentedStep] == .skipped)
        // Its own chat comes back.
        #expect(secondVisit.recordingHost.openTourConversationRequests == [tourConversationIdentifier])

        // Starting over forgets it.
        secondVisit.controller.leaveTour()
        secondVisit.controller.start()
        #expect(secondVisit.controller.phase == .introduction)
        #expect(secondVisit.controller.progress.outcomes.isEmpty)
    }

    @Test func finishingTheTourForgetsItsProgress() {
        let tour = Self.makeTour()
        tour.controller.start()
        tour.controller.beginDemos()
        for _ in GuidedTourDemo.allCases {
            tour.controller.skipCurrentDemo()
        }
        #expect(tour.controller.phase == .finished)
        tour.controller.finishTour()
        #expect(!tour.controller.isActive)
        #expect(!tour.controller.hasProgressToResume)
        #expect(tour.progressStore.load() == nil)
    }

    // MARK: - Dictation and the background task

    @Test func theDictationDemoCountsOnlyATakeThatChangedTheField() {
        let tour = Self.makeTour()
        tour.controller.start()
        tour.controller.beginDemos()
        tour.controller.skipCurrentDemo()
        tour.controller.skipCurrentDemo()
        #expect(tour.controller.currentDemo == .dictation)

        // Typed with the keyboard, no take: not a dictation.
        tour.controller.dictationFieldText = "typed by hand"
        #expect(!tour.controller.isCurrentDemoDone)

        // A take that left the field as it was.
        tour.companionEventBus.emit(.dictationListening(handsFreeStopHint: nil))
        tour.companionEventBus.emit(.dictationFinished(resultMessage: "That's a password field, so it wasn't typed."))
        #expect(!tour.controller.isCurrentDemoDone)

        tour.companionEventBus.emit(.dictationListening(handsFreeStopHint: nil))
        tour.controller.dictationFieldText = "typed by hand and then some spoken words"
        tour.companionEventBus.emit(.dictationFinished(resultMessage: nil))
        #expect(tour.controller.isCurrentDemoDone)
    }

    @Test func theBackgroundTaskDemoCountsATaskFromTheTourChatThatReported() {
        let tour = Self.makeTour()
        let otherChatIdentifier = UUID()
        let earlierTourTaskIdentifier = UUID()
        let tourConversationIdentifier = tour.recordingHost.newTourConversationIdentifier
        tour.controller.start()
        tour.controller.beginDemos()
        // A task that had already finished before this visit never counts.
        tour.taskSnapshots.send([
            GuidedTourTaskSnapshot(taskIdentifier: earlierTourTaskIdentifier, originConversationIdentifier: tourConversationIdentifier, status: .done),
        ])
        tour.skipUntil(.backgroundTask)
        #expect(!tour.controller.isCurrentDemoDone)

        let otherChatsTask = UUID()
        tour.taskSnapshots.send([
            GuidedTourTaskSnapshot(taskIdentifier: otherChatsTask, originConversationIdentifier: otherChatIdentifier, status: .running),
        ])
        tour.taskSnapshots.send([
            GuidedTourTaskSnapshot(taskIdentifier: otherChatsTask, originConversationIdentifier: otherChatIdentifier, status: .done),
        ])
        #expect(!tour.controller.isCurrentDemoDone)

        let tourTask = UUID()
        tour.taskSnapshots.send([
            GuidedTourTaskSnapshot(taskIdentifier: tourTask, originConversationIdentifier: tourConversationIdentifier, status: .running),
        ])
        #expect(!tour.controller.isCurrentDemoDone)
        tour.taskSnapshots.send([
            GuidedTourTaskSnapshot(taskIdentifier: tourTask, originConversationIdentifier: tourConversationIdentifier, status: .done),
        ])
        #expect(tour.controller.isCurrentDemoDone)
    }

    @Test func theBackgroundTaskDemoCountsOnlyATaskThatFinishedAndShowsAFailure() {
        let tour = Self.makeTour()
        let tourConversationIdentifier = tour.recordingHost.newTourConversationIdentifier
        tour.controller.start()
        tour.controller.beginDemos()
        tour.skipUntil(.backgroundTask)

        func report(_ taskIdentifier: UUID, _ status: ElfTaskStatus, failureReason: String? = nil) {
            tour.taskSnapshots.send([GuidedTourTaskSnapshot(
                taskIdentifier: taskIdentifier,
                originConversationIdentifier: tourConversationIdentifier,
                status: status,
                failureReason: failureReason
            )])
        }

        // It failed: not done, and the card says what failed.
        let failedTask = UUID()
        report(failedTask, .running)
        report(failedTask, .failed, failureReason: "The web search didn't answer.")
        #expect(!tour.controller.isCurrentDemoDone)
        #expect(tour.controller.backgroundTaskFailure == "The web search didn't answer.")

        // Try again waits for the user to ask once more.
        tour.controller.tryTheBackgroundTaskAgain()
        #expect(tour.controller.backgroundTaskFailure == nil)
        #expect(!tour.controller.isCurrentDemoDone)

        // Stopped, with no reason given: not done either.
        let stoppedTask = UUID()
        report(stoppedTask, .running)
        report(stoppedTask, .cancelled)
        #expect(!tour.controller.isCurrentDemoDone)
        #expect(tour.controller.backgroundTaskFailure == GuidedTourText.taskDidNotFinish)

        // One that finished its work counts.
        let finishedTask = UUID()
        report(finishedTask, .running)
        report(finishedTask, .done)
        #expect(tour.controller.isCurrentDemoDone)
        #expect(tour.controller.backgroundTaskFailure == nil)

        // Skip stays the other way on after a failure.
        let secondTour = Self.makeTour()
        secondTour.controller.start()
        secondTour.controller.beginDemos()
        secondTour.skipUntil(.backgroundTask)
        let secondFailedTask = UUID()
        secondTour.taskSnapshots.send([GuidedTourTaskSnapshot(
            taskIdentifier: secondFailedTask, originConversationIdentifier: secondTour.recordingHost.newTourConversationIdentifier, status: .running
        )])
        secondTour.taskSnapshots.send([GuidedTourTaskSnapshot(
            taskIdentifier: secondFailedTask, originConversationIdentifier: secondTour.recordingHost.newTourConversationIdentifier, status: .failed
        )])
        secondTour.controller.skipCurrentDemo()
        #expect(secondTour.controller.progress.outcomes[.backgroundTask] == .skipped)
        #expect(secondTour.controller.phase == .finished)
    }

    @Test func pointingFromAnotherChatsTurnDoesntCount() {
        let tour = Self.makeTour()
        tour.recordingHost.conversationOfTheCurrentTurn = UUID()
        tour.controller.start()
        tour.controller.beginDemos()
        tour.companionEventBus.emit(.guidancePlaced(pointer: Self.pointerOnTheAppleMenu, annotations: []))
        #expect(!tour.controller.isCurrentDemoDone)

        tour.recordingHost.conversationOfTheCurrentTurn = tour.recordingHost.newTourConversationIdentifier
        tour.companionEventBus.emit(.guidancePlaced(pointer: Self.pointerOnTheAppleMenu, annotations: []))
        #expect(tour.controller.isCurrentDemoDone)
    }

    @Test func aTakeBegunBeforeTheDictationDemoDoesntCount() {
        let tour = Self.makeTour()
        tour.controller.start()
        tour.controller.beginDemos()
        tour.skipUntil(.oneConsentedStep)
        // A take in another app is running as the dictation demo comes up.
        tour.recordingHost.isDictationTakeActive = true
        tour.controller.skipCurrentDemo()
        #expect(tour.controller.currentDemo == .dictation)
        tour.companionEventBus.emit(.dictationListening(handsFreeStopHint: "Tap fn to stop."))
        tour.controller.dictationFieldText = "typed by hand"
        tour.companionEventBus.emit(.dictationFinished(resultMessage: "Typed into Notes."))
        #expect(!tour.controller.isCurrentDemoDone)

        // The next take, begun during the demo, counts.
        tour.recordingHost.isDictationTakeActive = false
        tour.companionEventBus.emit(.dictationListening(handsFreeStopHint: nil))
        tour.controller.dictationFieldText = "typed by hand, then spoken words"
        tour.companionEventBus.emit(.dictationFinished(resultMessage: nil))
        #expect(tour.controller.isCurrentDemoDone)
    }

    @Test func aNewTourDropsTheLastToursReopeningAndResumeShowsAtOnce() {
        let tour = Self.makeTour()
        #expect(!tour.controller.hasProgressToResume)
        tour.controller.start()
        #expect(tour.recordingHost.reopenCancellationCount == 1)
        tour.controller.beginDemos()
        // Published as soon as there is something to resume.
        var publishedValues: [Bool] = []
        let subscription = tour.controller.$hasProgressToResume.sink { publishedValues.append($0) }
        tour.controller.leaveTour()
        #expect(tour.controller.hasProgressToResume)
        tour.controller.resume()
        #expect(tour.recordingHost.reopenCancellationCount == 2)
        tour.controller.leaveTour()
        tour.controller.start()
        #expect(tour.recordingHost.reopenCancellationCount == 3)
        #expect(!tour.controller.hasProgressToResume)
        #expect(publishedValues.last == false)
        #expect(publishedValues.contains(true))
        subscription.cancel()
    }

    @Test func theEarlierStreamComesBackOnlyWhileTheTourStreamIsStillOnScreen() async throws {
        let (textChatViewModel, cleanUpChats) = Self.makeIsolatedTextChatViewModel()
        defer { cleanUpChats() }
        textChatViewModel.selectElf(withIdentifier: "juniper")
        let earlierConversationIdentifier = textChatViewModel.activeConversation.id

        // Still in the tour's stream: the earlier stream comes back.
        let tourConversationIdentifier = try #require(textChatViewModel.openTourConversation())
        #expect(tourConversationIdentifier != earlierConversationIdentifier)
        await textChatViewModel.returnFromTheTourConversation(tourConversationIdentifier, to: earlierConversationIdentifier)
        #expect(textChatViewModel.activeConversation.id == earlierConversationIdentifier)

        // The user moved on to another Elf's stream: it stays.
        let secondTourConversationIdentifier = try #require(textChatViewModel.openTourConversation())
        textChatViewModel.showMainChat()
        let streamTheUserMovedTo = textChatViewModel.activeConversation.id
        #expect(streamTheUserMovedTo != secondTourConversationIdentifier)
        await textChatViewModel.returnFromTheTourConversation(secondTourConversationIdentifier, to: earlierConversationIdentifier)
        #expect(textChatViewModel.activeConversation.id == streamTheUserMovedTo)
    }

    @Test func aTourThatEndedLeavesNothingAndTheNextTourStartsEmpty() async throws {
        let (textChatViewModel, cleanUpChats) = Self.makeIsolatedTextChatViewModel()
        defer { cleanUpChats() }
        textChatViewModel.typedTurnResponderForTests = { _ in
            CompanionTurnPipeline.TurnResult(
                spokenText: "Here is the tour's answer",
                consentCardIsPending: false,
                originalScreenshotJPEGData: nil,
                shownUserInk: nil,
                shownScreenGuidance: nil,
                shownNotepad: nil
            )
        }
        let earlierConversationIdentifier = textChatViewModel.activeConversation.id

        let tourConversationIdentifier = try #require(textChatViewModel.openTourConversation())
        textChatViewModel.draft = "show me around"
        textChatViewModel.sendDraft()
        await Self.waitUntilNotResponding(textChatViewModel)
        await textChatViewModel.streamLibrary.waitForQueuedSteps(ofElf: ElfStreamLibrary.guidedTourStreamIdentifier)
        #expect(textChatViewModel.activeConversation.messages.count == 2)

        // The tour ends (or is left): the earlier stream comes back and the tour's is let go.
        await textChatViewModel.returnFromTheTourConversation(tourConversationIdentifier, to: earlierConversationIdentifier)
        #expect(textChatViewModel.activeConversation.id == earlierConversationIdentifier)
        #expect(textChatViewModel.loadedStreamWindow(forStreamIdentifier: ElfStreamLibrary.guidedTourStreamIdentifier) == nil)
        let tourStoreAfterTheTour = try await textChatViewModel.streamLibrary.temporaryStore()
        #expect(try await tourStoreAfterTheTour.newestMessages(limit: 10).isEmpty)

        // A second tour starts with an empty stream, and the main Elf's stream never got the tour's words.
        _ = try #require(textChatViewModel.openTourConversation())
        await textChatViewModel.streamLibrary.waitForQueuedSteps(ofElf: ElfStreamLibrary.guidedTourStreamIdentifier)
        #expect(textChatViewModel.activeConversation.messages.isEmpty)
        let mainElfsMessages = try await textChatViewModel.streamLibrary.perform(onStreamOf: ElfManager.mainElfIdentifier) { store in
            try await store.newestMessages(limit: 10)
        }
        #expect(mainElfsMessages.isEmpty)
    }

    /// A task a tour demo started that reports after the tour closed goes to the main Elf's stream, where a
    /// notification's click finds it, and never into a hidden tour stream the next tour would open with.
    @Test func aTourTasksReportAfterTheTourClosedLandsInTheMainElfsStream() async throws {
        let (textChatViewModel, cleanUpChats) = Self.makeIsolatedTextChatViewModel()
        defer { cleanUpChats() }
        let earlierConversationIdentifier = textChatViewModel.activeConversation.id
        let tourConversationIdentifier = try #require(textChatViewModel.openTourConversation())
        var tourTask = ElfTask(
            elfIdentifier: ElfManager.mainElfIdentifier,
            instruction: "find three tulip facts",
            originConversationIdentifier: tourConversationIdentifier
        )
        tourTask.status = .done
        // While the tour is on screen, its demo's report is the tour's.
        #expect(textChatViewModel.reportStreamIdentifier(for: tourTask) == ElfStreamLibrary.guidedTourStreamIdentifier)

        await textChatViewModel.returnFromTheTourConversation(tourConversationIdentifier, to: earlierConversationIdentifier)
        let appendedReport = try #require(textChatViewModel.appendTaskReport("Here are three tulip facts.", for: tourTask))
        #expect(appendedReport.streamIdentifier == ElfManager.mainElfIdentifier)
        let reportMessageIdentifier = try #require(appendedReport.messageIdentifier)
        await textChatViewModel.streamLibrary.waitForQueuedSteps(ofElf: ElfManager.mainElfIdentifier)
        let mainElfsMessages = try await textChatViewModel.streamLibrary.perform(onStreamOf: ElfManager.mainElfIdentifier) { store in
            try await store.newestMessages(limit: 10)
        }
        #expect(mainElfsMessages.map(\.message.id) == [reportMessageIdentifier])
        #expect(await textChatViewModel.reveal(messageIdentifier: reportMessageIdentifier, inElf: ElfManager.mainElfIdentifier) == nil)
        #expect(textChatViewModel.revealedMessageIdentifier == reportMessageIdentifier)

        // The next tour starts empty.
        _ = try #require(textChatViewModel.openTourConversation())
        await textChatViewModel.streamLibrary.waitForQueuedSteps(ofElf: ElfStreamLibrary.guidedTourStreamIdentifier)
        #expect(textChatViewModel.activeConversation.messages.isEmpty)
    }

    @Test func eachTourStepHasOnePrimaryButton() {
        // Under a chat demo the chat's Send is the primary, so Next (or Skip)
        // is secondary; the dictation demo, the introduction and the last
        // card have no composer, so their way on is the primary.
        for demo in GuidedTourDemo.allCases {
            #expect(GuidedTourCardLayout.wayOnIsPrimary(showsTheTourChat: demo.usesTheTourChat) == !demo.usesTheTourChat)
        }
        #expect(GuidedTourCardLayout.wayOnIsPrimary(showsTheTourChat: false))
        // The dictation field shows an example, never its name or the instruction.
        #expect(!GuidedTourText.dictationFieldExample.lowercased().contains("click"))
        #expect(!GuidedTourText.dictationFieldExample.lowercased().contains("field"))
    }

    // MARK: - Words and motion

    @Test func theIntroductionSaysItUsesTokensAndCanBeLeft() {
        #expect(GuidedTourText.introduction.contains("a few tokens"))
        #expect(GuidedTourText.introduction.contains("spend limits"))
        #expect(GuidedTourText.introduction.contains("Leave tour"))
        #expect(GuidedTourText.introduction.contains("Esc"))
    }

    @Test func reduceMotionStillsTheWaitingLine() {
        #expect(!GuidedTourMotion.showsSpinnerWhileWaiting(reduceMotion: true))
        #expect(GuidedTourMotion.showsSpinnerWhileWaiting(reduceMotion: false))
    }
}
