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
        var stopInFlightWorkCount = 0
        var cancelledTaskIdentifiers: [UUID] = []
        var reopenedConversationIdentifiers: [UUID?] = []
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
                stopInFlightWork: { [unowned self] in self.stopInFlightWorkCount += 1 },
                cancelTask: { [unowned self] taskIdentifier in self.cancelledTaskIdentifiers.append(taskIdentifier) },
                reopenConversation: { [unowned self] conversationIdentifier in
                    self.reopenedConversationIdentifiers.append(conversationIdentifier)
                },
                showStatusPillHint: { [unowned self] hint in self.statusPillHints.append(hint) }
            )
        }
    }

    /// Everything set up, nothing at a limit.
    static let everythingSetUp = GuidedTourSetupFacts(
        hasLanguageModel: true,
        languageModelCallsTools: true,
        languageModelSeesScreen: true,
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
        let consentedStepPerformed: PassthroughSubject<Void, Never>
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
        let consentedStepPerformed = PassthroughSubject<Void, Never>()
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

        let noTools = availabilities { $0.languageModelCallsTools = false }
        #expect(setUpPlace(noTools[.askAboutTheScreen]) == .models)
        #expect(setUpPlace(noTools[.oneConsentedStep]) == .models)
        #expect(setUpPlace(noTools[.backgroundTask]) == .models)
        #expect(noTools[.dictation] == .ready)

        let noVision = availabilities { $0.languageModelSeesScreen = false }
        #expect(setUpPlace(noVision[.askAboutTheScreen]) == .models)
        #expect(setUpPlace(noVision[.oneConsentedStep]) == .models)
        #expect(noVision[.backgroundTask] == .ready)

        let actionModeOff = availabilities { $0.isActionModeOn = false }
        #expect(setUpPlace(actionModeOff[.oneConsentedStep]) == .tools)
        #expect(actionModeOff[.askAboutTheScreen] == .ready)
        #expect(actionModeOff[.backgroundTask] == .ready)

        let noAccessibility = availabilities { $0.hasAccessibilityPermission = false }
        #expect(setUpPlace(noAccessibility[.oneConsentedStep]) == .privacy)
        #expect(noAccessibility[.askAboutTheScreen] == .ready)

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

        // ScreenActionCoordinator says a step went through after its gate.
        tour.consentedStepPerformed.send()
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

    @Test func theTourNeverSpeaksForTheUserOrAnswersACard() throws {
        // The tour's own text may never become the user's words: its code
        // has no way to send a message, fill the composer, start a turn or
        // answer a consent or approval card.
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let forbiddenCalls = [
            "respondToChatMessage", "sendDraft", ".draft", "beginTurn(", "armPendingConsent", "confirmPendingActions",
            "recordApproval", "answerEffectApprovalCard", "handleFinalTranscript", "placeServicesQuoteInComposer",
            "startTask(", "assignTask(",
        ]
        for fileName in ["GuidedTutorialController.swift", "GuidedTutorialPane.swift"] {
            let sourceText = try String(contentsOf: repositoryRootURL.appendingPathComponent("elfhub/\(fileName)"), encoding: .utf8)
            for forbiddenCall in forbiddenCalls {
                #expect(!sourceText.contains(forbiddenCall), "\(fileName) calls \(forbiddenCall)")
            }
        }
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
        #expect(textChatViewModel.openTourConversation(savedTourConversationIdentifier: nil) == nil)
        #expect(textChatViewModel.activeConversation.id == usersChatIdentifier)

        textChatViewModel.stopCurrentReply()
        await Self.waitUntilNotResponding(textChatViewModel)
        let tourConversationIdentifier = try #require(textChatViewModel.openTourConversation(savedTourConversationIdentifier: nil))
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
        #expect(tour.recordingHost.stopInFlightWorkCount == 0)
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
            #expect(tour.recordingHost.stopInFlightWorkCount == 1, "left at \(demoToLeaveAt)")
            #expect(tour.recordingHost.reopenedConversationIdentifiers == [chatBeforeTheTour])
            #expect(tour.controller.dictationFieldText.isEmpty)
        }
    }

    @Test func leavingCancelsTheTourChatsRunningTaskAndNoOtherWork() {
        let tour = Self.makeTour()
        tour.controller.start()
        tour.controller.beginDemos()
        let tourConversationIdentifier = tour.recordingHost.newTourConversationIdentifier
        let tourTaskIdentifier = UUID()
        let otherChatsTaskIdentifier = UUID()
        tour.taskSnapshots.send([
            GuidedTourTaskSnapshot(taskIdentifier: tourTaskIdentifier, originConversationIdentifier: tourConversationIdentifier, status: .running),
            GuidedTourTaskSnapshot(taskIdentifier: otherChatsTaskIdentifier, originConversationIdentifier: UUID(), status: .running),
        ])
        tour.controller.leaveTour()
        #expect(tour.recordingHost.cancelledTaskIdentifiers == [tourTaskIdentifier])
    }

    @Test func escLeavesThroughTheSameStop() throws {
        // Esc is the Leave tour button's shortcut on every card.
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let paneSource = try String(contentsOf: repositoryRootURL.appendingPathComponent("elfhub/GuidedTutorialPane.swift"), encoding: .utf8)
        #expect(paneSource.contains(".keyboardShortcut(.cancelAction)"))
        #expect(paneSource.contains("guidedTutorialController.leaveTour()"))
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
