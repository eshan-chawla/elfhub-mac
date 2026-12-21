import Foundation
import Testing
@testable import elfhub

/// Where spend limits stop model requests: before a request is sent (the wrapper's backstop), once at the start of a
/// foreground turn (never mid-reply), and what the user then reads, hears and can press.
@MainActor
struct SpendLimitEnforcementTests {
    private let openAIScope = SpendLimitScope.provider(.service(.openAI))

    /// One million input tokens on `gpt54Configuration`: $2.50 each.
    private func recordGPT54Requests(_ requestCount: Int, into ledger: LanguageModelUsageLedger, on date: Date) {
        for _ in 0..<requestCount {
            ledger.record(
                usage: LanguageModelUsage(inputTokens: 1_000_000),
                webSearchCount: 0,
                configuration: gpt54Configuration,
                category: .chat,
                date: date
            )
        }
    }

    /// A reply that used one million input tokens: $2.50 on `gpt54Configuration`.
    private func replyCostingTwoFiftyOnGPT54(_ replyText: String) -> LanguageModelResponse {
        var scriptedResponse = ScriptedLanguageModelProvider.reply(replyText)
        scriptedResponse.usage = LanguageModelUsage(inputTokens: 1_000_000)
        return scriptedResponse
    }

    private func recordingProvider(
        wrapping scriptedProvider: ScriptedLanguageModelProvider,
        fixture: (gate: SpendLimitGate, store: SpendLimitStore, languageModelLedger: LanguageModelUsageLedger,
                  speechLedger: SpeechServiceUsageLedger, cleanUp: () -> Void),
        spendLimitEnforcement: SpendLimitEnforcement
    ) -> UsageRecordingLanguageModelProvider {
        UsageRecordingLanguageModelProvider(
            wrapping: scriptedProvider,
            configuration: gpt54Configuration,
            usageLedger: fixture.languageModelLedger,
            userPricesByModelKey: { LanguageModelUserPrices.all(in: fixture.store.userDefaults) },
            spendLimitGate: fixture.gate,
            spendLimitEnforcement: spendLimitEnforcement
        )
    }

    // MARK: - Where the check runs

    @Test func aRequestCheckedBeforeSendingNeverReachesTheProvider() async {
        // Recorded spend is dated by the real clock when the wrapper records it, so the gate's month is this one.
        let today = Date()
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        fixture.store.setLimit(5, for: openAIScope)
        recordGPT54Requests(2, into: fixture.languageModelLedger, on: today)
        let scriptedProvider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply("hi")])
        let wrapper = recordingProvider(wrapping: scriptedProvider, fixture: fixture, spendLimitEnforcement: .beforeEveryRequest)

        await #expect(throws: SpendLimitReachedError.self) {
            _ = try await wrapper.streamResponse(LanguageModelRequest(systemPrompt: "s", userText: "hi")) { _ in }
        }
        #expect(scriptedProvider.receivedRequests.isEmpty)
        // Nothing was sent, so nothing more is counted.
        #expect(abs(fixture.gate.monthSpend().totalDollars - 5) <= 1e-9)
    }

    @Test func aTurnAdmittedUnderTheLimitFinishesEveryRound() async throws {
        let today = Date()
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        fixture.store.setLimit(5, for: openAIScope)
        recordGPT54Requests(2, into: fixture.languageModelLedger, on: today)
        let scriptedProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.reply("one"),
            ScriptedLanguageModelProvider.reply("two"),
            ScriptedLanguageModelProvider.reply("three"),
        ])
        // The turn's own provider: its caller checked once, at the turn's start.
        let wrapper = recordingProvider(wrapping: scriptedProvider, fixture: fixture, spendLimitEnforcement: .checkedOnceByCaller)

        var replyTexts: [String] = []
        for _ in 0..<3 {
            let response = try await wrapper.streamResponse(LanguageModelRequest(systemPrompt: "s", userText: "go on")) { _ in }
            replyTexts.append(response.text)
        }
        #expect(scriptedProvider.receivedRequests.count == 3)
        #expect(replyTexts == ["one", "two", "three"])
    }

    @Test func aBurstCrossesTheLimitOnlyByWhatWasAlreadyAdmitted() async throws {
        let today = Date()
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        fixture.store.setLimit(5, for: openAIScope)
        // $4.99 so far, on an OpenAI model the price list doesn't know, priced by the user.
        let unlistedOpenAIConfiguration = ProviderConfiguration(
            kind: .openAICompatible,
            displayName: "OpenAI",
            baseURL: "https://api.openai.com/v1",
            model: "unlisted-test-model",
            supportsVision: false,
            presetIdentifier: "openai"
        )
        LanguageModelUserPrices.setPrices(
            LanguageModelTokenPrices(input: 4.99, output: 0),
            forModelKey: LanguageModelUsageLedger.modelKey(for: unlistedOpenAIConfiguration),
            in: fixture.store.userDefaults
        )
        fixture.languageModelLedger.record(
            usage: LanguageModelUsage(inputTokens: 1_000_000),
            webSearchCount: 0,
            configuration: unlistedOpenAIConfiguration,
            category: .chat,
            date: today
        )
        #expect(abs(fixture.gate.monthSpend().totalDollars - 4.99) <= 1e-9)

        // The turn is admitted at $4.99 of $5…
        #expect(fixture.gate.check(languageModel: gpt54Configuration) == .allowed)
        // …and its round, already under way, costs $2.50.
        let scriptedProvider = ScriptedLanguageModelProvider(scriptedResponses: [replyCostingTwoFiftyOnGPT54("done")])
        let turnProvider = recordingProvider(wrapping: scriptedProvider, fixture: fixture, spendLimitEnforcement: .checkedOnceByCaller)
        _ = try await turnProvider.streamResponse(LanguageModelRequest(systemPrompt: "s", userText: "go")) { _ in }
        #expect(abs(fixture.gate.monthSpend().totalDollars - 7.49) <= 1e-9)

        // The next turn stops, at what was spent.
        guard case .stopped(let spendLimitReachedError) = fixture.gate.check(languageModel: gpt54Configuration),
              case .limitReached(let standing) = spendLimitReachedError.stopReason else {
            Issue.record("the next turn should stop at OpenAI's limit")
            return
        }
        #expect(standing.scope == openAIScope)
        #expect(abs(standing.spentDollars - 7.49) <= 1e-9)
        #expect(abs(standing.limitDollars - 5) <= 1e-9)

        // And so does every request checked before sending (background work, the screen agent's next step).
        let backgroundProvider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply("later")])
        let backgroundWrapper = recordingProvider(wrapping: backgroundProvider, fixture: fixture, spendLimitEnforcement: .beforeEveryRequest)
        await #expect(throws: SpendLimitReachedError.self) {
            _ = try await backgroundWrapper.streamResponse(LanguageModelRequest(systemPrompt: "s", userText: "later")) { _ in }
        }
        #expect(backgroundProvider.receivedRequests.isEmpty)
        #expect(abs(fixture.gate.monthSpend().totalDollars - 7.49) <= 1e-9)
    }

    @Test func aWrapperWithoutAGateChecksNothing() async throws {
        let today = Date()
        let fixture = makeSpendLimitTestGate(today: today)
        defer { fixture.cleanUp() }
        fixture.store.setLimit(5, for: openAIScope)
        recordGPT54Requests(2, into: fixture.languageModelLedger, on: today)
        let scriptedProvider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply("hi")])
        let wrapper = UsageRecordingLanguageModelProvider(
            wrapping: scriptedProvider,
            configuration: gpt54Configuration,
            usageLedger: fixture.languageModelLedger,
            userPricesByModelKey: { [:] }
        )
        _ = try await wrapper.streamResponse(LanguageModelRequest(systemPrompt: "s", userText: "hi")) { _ in }
        #expect(scriptedProvider.receivedRequests.count == 1)
    }

    // MARK: - A stopped turn

    @Test func aSpendLimitIsNotOfferedAsAnErrorReport() {
        #expect(!ErrorReportEligibility.shouldOfferReport(for: sampleSpendLimitReachedError()))
    }

    @Test func theSpokenFallbackNamesTheLimit() {
        #expect(CompanionManager.spokenErrorUtterance(for: sampleSpendLimitReachedError())
            == "OpenAI is at its monthly spend limit, so I didn't send that.")
    }

    @Test func aSpendLimitStopIsAFailureNeverAStopByTheUserNorARestartMidTurn() {
        #expect(!ReplyStopDetection.isStoppedByUser(sampleSpendLimitReachedError(), taskIsCancelled: false))
        // A fallback is ready, yet a limit met partway through a turn never moves it: limits are acted on only when a
        // model is chosen.
        #expect(CompanionTurnPipeline.restartAfterFailure(
            sampleSpendLimitReachedError(),
            somethingStreamedInAttempt: false,
            didActOnScreen: false,
            didRunKitCommand: false,
            didRunAToolThatChangesSomething: false,
            nextSelection: selectForTest(
                primary: fallbackTestGemini, entries: [fallbackEntry(fallbackTestClaude)], excluding: [fallbackTestGemini.id]
            )
        ) == nil)
    }

    @Test func aStoppedTurnsBannerSaysWhichLimitAndOffersRaiseAndSwitch() {
        let stoppedTurnNotice = SpendLimitNotice(stoppedBy: sampleSpendLimitReachedError())
        #expect(stoppedTurnNotice.chatMessage
            == "OpenAI is at its monthly spend limit ($5.00 of $5.00). Raise the limit or switch model.")
        #expect(stoppedTurnNotice.pillText == "OpenAI is at its spend limit. Raise it in Settings.")
        #expect(stoppedTurnNotice.actions == [.raiseLimit(openAIScope), .switchModel])

        let totalStoppedNotice = SpendLimitNotice(stoppedBy: SpendLimitReachedError(stopReason: .limitReached(
            SpendLimitStanding(scope: .total, spentDollars: 10, limitDollars: 10)
        )))
        #expect(totalStoppedNotice.actions == [.raiseLimit(.total), .switchModel])

        let unknownMonthNotice = SpendLimitNotice(stoppedBy: SpendLimitReachedError(stopReason: .monthSpendUnknown(scope: openAIScope)))
        #expect(unknownMonthNotice.chatMessage == SpendLimitReachedError.unknownChatText)
        #expect(unknownMonthNotice.actions == [.openUsageAndLimits])
    }

    @MainActor final class SpendLimitNoticeActionCollector {
        var takenActions: [SpendLimitNotice.Action] = []
    }

    /// A chat view model on a throwaway chat folder and defaults suite, as ChatHistoryTests builds one.
    private func makeIsolatedTextChatViewModel() -> (textChatViewModel: TextChatViewModel, cleanUp: () -> Void) {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-tests-spend-limit-chat-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "elfhub-tests-\(UUID().uuidString)"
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

    @Test func theChatShowsTheSpendLimitNoticeUntilDismissed() {
        let (textChatViewModel, cleanUp) = makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        let stoppedTurnNotice = SpendLimitNotice(stoppedBy: sampleSpendLimitReachedError())

        textChatViewModel.showSpendLimitNotice(stoppedTurnNotice)
        #expect(textChatViewModel.spendLimitNotice == stoppedTurnNotice)
        // Shown whichever Elf's stream is open (the main window and the compact chat share the model).
        textChatViewModel.selectElf(withIdentifier: "juniper")
        #expect(textChatViewModel.spendLimitNotice == stoppedTurnNotice)

        textChatViewModel.dismissSpendLimitNotice()
        #expect(textChatViewModel.spendLimitNotice == nil)

        // Pressing one of its buttons goes to the handler and closes it: the user went to fix it.
        let actionCollector = SpendLimitNoticeActionCollector()
        textChatViewModel.onSpendLimitNoticeAction = { actionCollector.takenActions.append($0) }
        textChatViewModel.showSpendLimitNotice(stoppedTurnNotice)
        textChatViewModel.takeSpendLimitNoticeAction(.raiseLimit(openAIScope))
        #expect(actionCollector.takenActions == [.raiseLimit(openAIScope)])
        #expect(textChatViewModel.spendLimitNotice == nil)
    }

    // MARK: - A switch to a fallback at a limit

    @Test func aSwitchNoticeForASpendLimitReplacesThatLimitsBanner() {
        let (textChatViewModel, cleanUp) = makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        let conversationIdentifier = textChatViewModel.activeConversation.id
        let openAIStoppedNotice = SpendLimitNotice(stoppedBy: sampleSpendLimitReachedError())

        // The switch says the same thing and offers Raise limit, so the stop's banner goes.
        textChatViewModel.showSpendLimitNotice(openAIStoppedNotice)
        textChatViewModel.showLanguageModelSwitchNotice(
            .switchedToFallback(makeSwitch(
                original: "OpenAI", fallback: "Claude", reason: .spendLimitReached(sampleSpendLimitReachedError())
            )),
            inConversationWithIdentifier: conversationIdentifier
        )
        #expect(textChatViewModel.spendLimitNotice == nil)

        // Matched by the limit, not the whole error: the stop the chain makes names the model it stopped.
        textChatViewModel.showSpendLimitNotice(openAIStoppedNotice)
        var openAIStopNamingItsModel = sampleSpendLimitReachedError()
        openAIStopNamingItsModel.stoppedConfigurationIdentifier = UUID()
        textChatViewModel.showLanguageModelSwitchNotice(
            .switchedToFallback(makeSwitch(original: "OpenAI", fallback: "Claude", reason: .spendLimitReached(openAIStopNamingItsModel))),
            inConversationWithIdentifier: conversationIdentifier
        )
        #expect(textChatViewModel.spendLimitNotice == nil)

        // Another cause, or another limit, says nothing about this one.
        textChatViewModel.showSpendLimitNotice(openAIStoppedNotice)
        textChatViewModel.showLanguageModelSwitchNotice(
            .switchedToFallback(makeSwitch(original: "OpenAI", fallback: "Claude", reason: .rateLimited)),
            inConversationWithIdentifier: conversationIdentifier
        )
        #expect(textChatViewModel.spendLimitNotice == openAIStoppedNotice)
        textChatViewModel.showLanguageModelSwitchNotice(
            .switchedToFallback(makeSwitch(
                original: "Claude", fallback: "OpenAI", reason: .spendLimitReached(sampleAnthropicSpendLimitReachedError())
            )),
            inConversationWithIdentifier: conversationIdentifier
        )
        #expect(textChatViewModel.spendLimitNotice == openAIStoppedNotice)
    }

    @MainActor final class LanguageModelSwitchNoticeActionCollector {
        var takenActions: [LanguageModelSwitchNoticeAction] = []
    }

    @Test func theSwitchBannersButtonPassesItsAction() {
        let (textChatViewModel, cleanUp) = makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        let actionCollector = LanguageModelSwitchNoticeActionCollector()
        textChatViewModel.onLanguageModelSwitchNoticeAction = { actionCollector.takenActions.append($0) }

        // No banner, no button.
        textChatViewModel.takeLanguageModelSwitchNoticeAction()
        #expect(actionCollector.takenActions.isEmpty)

        textChatViewModel.showLanguageModelSwitchNotice(
            .switchedToFallback(makeSwitch(original: "Gemini", fallback: "Claude", reason: .keyRejected)),
            inConversationWithIdentifier: textChatViewModel.activeConversation.id
        )
        textChatViewModel.takeLanguageModelSwitchNoticeAction()
        #expect(actionCollector.takenActions == [.fixKey])
        // The banner closes: the user went to fix it.
        #expect(textChatViewModel.visibleLanguageModelSwitchNotice == nil)
    }

    // MARK: - Switch model leads to where the stopped model is chosen

    @Test func aStoppedSideElfsSwitchModelLeadsToItsOwnModelAndMainsToModels() {
        let mainTurnNotice = SpendLimitNotice(stoppedBy: sampleSpendLimitReachedError())
        #expect(mainTurnNotice.actions == [.raiseLimit(openAIScope), .switchModel])

        let sideElfTurnNotice = SpendLimitNotice(stoppedBy: sampleSpendLimitReachedError(), elfIdentifierAnsweringOnItsOwnModel: "juniper")
        #expect(sideElfTurnNotice.actions == [.raiseLimit(openAIScope), .switchElfModel(elfIdentifier: "juniper")])
        #expect(sideElfTurnNotice.chatMessage == mainTurnNotice.chatMessage)

        // An unreadable month has no model to switch, whoever answered.
        let unknownMonthNotice = SpendLimitNotice(
            stoppedBy: SpendLimitReachedError(stopReason: .monthSpendUnknown(scope: openAIScope)),
            elfIdentifierAnsweringOnItsOwnModel: "juniper"
        )
        #expect(unknownMonthNotice.actions == [.openUsageAndLimits])
    }

    @Test func onlyASideElfAnsweringOnItsOwnModelLeadsToItsPage() {
        let juniperModelIdentifier = UUID()
        #expect(CompanionManager.elfIdentifierAnsweringOnItsOwnModel(
            speakingElfIdentifier: "juniper",
            elfOwnModelConfigurationIdentifier: juniperModelIdentifier,
            turnConfigurationIdentifier: juniperModelIdentifier
        ) == "juniper")
        // Its own model isn't ready, so the main model answers: Settings › Models changes that.
        #expect(CompanionManager.elfIdentifierAnsweringOnItsOwnModel(
            speakingElfIdentifier: "juniper",
            elfOwnModelConfigurationIdentifier: juniperModelIdentifier,
            turnConfigurationIdentifier: UUID()
        ) == nil)
        // No model of its own.
        #expect(CompanionManager.elfIdentifierAnsweringOnItsOwnModel(
            speakingElfIdentifier: "juniper",
            elfOwnModelConfigurationIdentifier: nil,
            turnConfigurationIdentifier: UUID()
        ) == nil)
        // The main Elf always answers on the main model.
        #expect(CompanionManager.elfIdentifierAnsweringOnItsOwnModel(
            speakingElfIdentifier: ElfManager.mainElfIdentifier,
            elfOwnModelConfigurationIdentifier: juniperModelIdentifier,
            turnConfigurationIdentifier: juniperModelIdentifier
        ) == nil)
        #expect(CompanionManager.elfIdentifierAnsweringOnItsOwnModel(
            speakingElfIdentifier: nil,
            elfOwnModelConfigurationIdentifier: nil,
            turnConfigurationIdentifier: juniperModelIdentifier
        ) == nil)
        // A stop that doesn't name the model it stopped leads to Settings › Models.
        #expect(CompanionManager.elfIdentifierAnsweringOnItsOwnModel(
            speakingElfIdentifier: "juniper",
            elfOwnModelConfigurationIdentifier: juniperModelIdentifier,
            turnConfigurationIdentifier: sampleSpendLimitReachedError().stoppedConfigurationIdentifier
        ) == nil)
    }

    // MARK: - A long request to a side Elf at a limit

    @Test func aLongRequestIsRefusedPlainlyOnlyWhenTheTurnsOwnModelCouldAnswer() {
        let stoppedCheck = SpendLimitCheck.stopped(sampleSpendLimitReachedError())
        var turnChecksMade = 0
        // Its background model may be used: the request becomes a background task, and the turn's model isn't asked about.
        #expect(CompanionManager.longRequestHandOffAtSpendLimit(
            backgroundWorkSpendLimitCheck: .allowed,
            turnSpendLimitCheck: { turnChecksMade += 1; return .allowed }
        ) == .handOver)
        #expect(turnChecksMade == 0)
        // Stopped, and the turn answers on the same model or another one at a limit: the turn's own check tells the user.
        #expect(CompanionManager.longRequestHandOffAtSpendLimit(
            backgroundWorkSpendLimitCheck: stoppedCheck,
            turnSpendLimitCheck: { stoppedCheck }
        ) == .leaveToTheTurn)
        // No model for the turn: the turn says so itself.
        #expect(CompanionManager.longRequestHandOffAtSpendLimit(
            backgroundWorkSpendLimitCheck: stoppedCheck,
            turnSpendLimitCheck: { nil }
        ) == .leaveToTheTurn)
        // Its own model can't use tools, so background work would run on the main model, which is at its limit, while the
        // turn could answer on its own model: a long request is refused with the limit that held it back, never answered as if taken on.
        #expect(CompanionManager.longRequestHandOffAtSpendLimit(
            backgroundWorkSpendLimitCheck: stoppedCheck,
            turnSpendLimitCheck: { .allowed }
        ) == .refuseALongRequest(sampleSpendLimitReachedError()))
    }

    @Test func aLongRequestGoesToTheBackgroundOnAFallbackWhenTheElfsModelIsAtItsLimit() {
        // Both the background work and the turn pick through the list, quietly: the Elf's model is at its limit, so
        // Claude takes the background work, and the request is handed over rather than refused.
        let workerSelection = selectForTest(
            primary: fallbackTestGemini,
            entries: [fallbackEntry(fallbackTestClaude)],
            requirement: .callsTools,
            stopped: [fallbackTestGemini.id: sampleSpendLimitReachedError()]
        )
        let turnSelection = selectForTest(
            primary: fallbackTestGemini,
            entries: [fallbackEntry(fallbackTestClaude)],
            stopped: [fallbackTestGemini.id: sampleSpendLimitReachedError()]
        )
        #expect(workerSelection.answering == fallbackTestClaude)
        #expect(CompanionManager.longRequestHandOffAtSpendLimit(
            backgroundWorkSpendLimitCheck: workerSelection.answeringSpendLimitCheck,
            turnSpendLimitCheck: { turnSelection.answeringSpendLimitCheck }
        ) == .handOver)

        // Nothing left that could take it: the stop on the Elf's model is the background work's, and the turn's own
        // stop says why.
        let stoppedWorkerSelection = selectForTest(
            primary: fallbackTestGemini,
            entries: [fallbackEntry(fallbackTestLlamaOnThisMac)],
            requirement: .callsTools,
            stopped: [fallbackTestGemini.id: sampleSpendLimitReachedError()]
        )
        #expect(stoppedWorkerSelection.answeringSpendLimitCheck == .stopped(sampleSpendLimitReachedError()))
        #expect(CompanionManager.longRequestHandOffAtSpendLimit(
            backgroundWorkSpendLimitCheck: stoppedWorkerSelection.answeringSpendLimitCheck,
            turnSpendLimitCheck: { stoppedWorkerSelection.answeringSpendLimitCheck }
        ) == .leaveToTheTurn)
    }

    // MARK: - No screenshot for a turn that will stop

    @Test func theKeyUpScreenshotIsSkippedWhenTheMainModelIsAtItsLimit() {
        let visionConfiguration = ProviderConfiguration(
            kind: .openAICompatible,
            displayName: "OpenAI",
            baseURL: "https://api.openai.com/v1",
            model: "gpt-5.4",
            supportsVision: true,
            presetIdentifier: "openai"
        )
        #expect(CompanionTurnPipeline.takesKeyUpScreenCapture(
            nextTurnConfiguration: visionConfiguration,
            spendLimitCheck: .allowed
        ))
        #expect(!CompanionTurnPipeline.takesKeyUpScreenCapture(
            nextTurnConfiguration: visionConfiguration,
            spendLimitCheck: .stopped(sampleSpendLimitReachedError())
        ))
        // A text-only model never gets one.
        #expect(!CompanionTurnPipeline.takesKeyUpScreenCapture(
            nextTurnConfiguration: gpt54Configuration,
            spendLimitCheck: .allowed
        ))
        // No model chosen yet: taken at the generic size, as before.
        #expect(CompanionTurnPipeline.takesKeyUpScreenCapture(
            nextTurnConfiguration: nil,
            spendLimitCheck: .stopped(sampleSpendLimitReachedError())
        ))
    }

    @Test func theKeyUpScreenshotFollowsTheModelThatWillAnswer() {
        let stopped = [fallbackTestGemini.id: sampleSpendLimitReachedError()]
        // The main model is at its limit and a fallback that sees answers: the screenshot is taken, at its size.
        let toSeeingFallback = selectForTest(primary: fallbackTestGemini, entries: [fallbackEntry(fallbackTestClaude)], stopped: stopped)
        #expect(toSeeingFallback.answering == fallbackTestClaude)
        #expect(CompanionTurnPipeline.takesKeyUpScreenCapture(
            nextTurnConfiguration: toSeeingFallback.answering,
            spendLimitCheck: toSeeingFallback.answeringSpendLimitCheck
        ))
        // A text-only fallback answers: nothing is taken, as for a text-only main model.
        let toTextOnlyFallback = selectForTest(
            primary: fallbackTestGemini, entries: [fallbackEntry(fallbackTestModelOnTheNetwork)], stopped: stopped
        )
        #expect(toTextOnlyFallback.answering == fallbackTestModelOnTheNetwork)
        #expect(!CompanionTurnPipeline.takesKeyUpScreenCapture(
            nextTurnConfiguration: toTextOnlyFallback.answering,
            spendLimitCheck: toTextOnlyFallback.answeringSpendLimitCheck
        ))
    }

    // MARK: - The banner says where spend stands now

    private func approachingNotice(scope: SpendLimitScope, limitDollars: Double) -> SpendLimitNotice {
        SpendLimitNotice(
            kind: .approaching(SpendLimitStanding(scope: scope, spentDollars: limitDollars * 0.85, limitDollars: limitDollars)),
            id: "2026-12|approaching|\(scope.storageKey)|\(String(format: "%.2f", limitDollars))"
        )
    }

    @Test func anApproachingNoticeNeverHidesAStop() {
        let (textChatViewModel, cleanUp) = makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        let stoppedTurnNotice = SpendLimitNotice(stoppedBy: sampleSpendLimitReachedError())
        textChatViewModel.showSpendLimitNotice(stoppedTurnNotice)

        textChatViewModel.showSpendLimitNotice(approachingNotice(scope: .total, limitDollars: 10))
        #expect(textChatViewModel.spendLimitNotice == stoppedTurnNotice)

        // A newer stop does replace it.
        let totalStoppedNotice = SpendLimitNotice(stoppedBy: SpendLimitReachedError(stopReason: .limitReached(
            SpendLimitStanding(scope: .total, spentDollars: 10, limitDollars: 10)
        )))
        textChatViewModel.showSpendLimitNotice(totalStoppedNotice)
        #expect(textChatViewModel.spendLimitNotice == totalStoppedNotice)
        let unknownMonthNotice = SpendLimitNotice(stoppedBy: SpendLimitReachedError(stopReason: .monthSpendUnknown(scope: openAIScope)))
        textChatViewModel.showSpendLimitNotice(unknownMonthNotice)
        #expect(textChatViewModel.spendLimitNotice == unknownMonthNotice)
        textChatViewModel.showSpendLimitNotice(approachingNotice(scope: openAIScope, limitDollars: 5))
        #expect(textChatViewModel.spendLimitNotice == unknownMonthNotice)

        // With no stop showing, the newest heads-up shows.
        textChatViewModel.dismissSpendLimitNotice()
        textChatViewModel.showSpendLimitNotice(approachingNotice(scope: openAIScope, limitDollars: 5))
        textChatViewModel.showSpendLimitNotice(approachingNotice(scope: .total, limitDollars: 10))
        #expect(textChatViewModel.spendLimitNotice == approachingNotice(scope: .total, limitDollars: 10))
    }

    @Test func aTurnLetThroughTakesDownTheStopItAnswers() {
        let (textChatViewModel, cleanUp) = makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        let openAIStoppedNotice = SpendLimitNotice(stoppedBy: sampleSpendLimitReachedError())
        textChatViewModel.showSpendLimitNotice(openAIStoppedNotice)

        // Another provider let through says nothing about OpenAI's limit.
        textChatViewModel.takeDownSpendLimitNotice(outdatedByTurnAdmittedOn: .service(.anthropic), countsTowardTotal: true)
        #expect(textChatViewModel.spendLimitNotice == openAIStoppedNotice)
        textChatViewModel.takeDownSpendLimitNotice(outdatedByTurnAdmittedOn: .service(.openAI), countsTowardTotal: true)
        #expect(textChatViewModel.spendLimitNotice == nil)

        // The total: only a provider counted toward it shows it's no longer reached.
        let totalStoppedNotice = SpendLimitNotice(stoppedBy: SpendLimitReachedError(stopReason: .limitReached(
            SpendLimitStanding(scope: .total, spentDollars: 10, limitDollars: 10)
        )))
        textChatViewModel.showSpendLimitNotice(totalStoppedNotice)
        textChatViewModel.takeDownSpendLimitNotice(outdatedByTurnAdmittedOn: .chatGPTPlan, countsTowardTotal: false)
        #expect(textChatViewModel.spendLimitNotice == totalStoppedNotice)
        textChatViewModel.takeDownSpendLimitNotice(outdatedByTurnAdmittedOn: .service(.anthropic), countsTowardTotal: true)
        #expect(textChatViewModel.spendLimitNotice == nil)

        // A heads-up stays: the turn's own check may just have raised it.
        textChatViewModel.showSpendLimitNotice(approachingNotice(scope: openAIScope, limitDollars: 5))
        textChatViewModel.takeDownSpendLimitNotice(outdatedByTurnAdmittedOn: .service(.openAI), countsTowardTotal: true)
        #expect(textChatViewModel.spendLimitNotice == approachingNotice(scope: openAIScope, limitDollars: 5))
    }

    @Test func changedLimitsTakeDownANoticeAboutTheOldValue() {
        let (textChatViewModel, cleanUp) = makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        let openAIStorageKey = UsageProviderIdentity.service(.openAI).storageKey
        let openAIStoppedNotice = SpendLimitNotice(stoppedBy: sampleSpendLimitReachedError())
        textChatViewModel.showSpendLimitNotice(openAIStoppedNotice)

        textChatViewModel.takeDownSpendLimitNotice(outdatedByLimits: SpendLimits(
            dollarsByProviderStorageKey: [openAIStorageKey: 5], totalDollars: 20
        ))
        #expect(textChatViewModel.spendLimitNotice == openAIStoppedNotice)
        textChatViewModel.takeDownSpendLimitNotice(outdatedByLimits: SpendLimits(
            dollarsByProviderStorageKey: [openAIStorageKey: 6], totalDollars: 20
        ))
        #expect(textChatViewModel.spendLimitNotice == nil)

        // A heads-up about a limit that's gone goes too.
        textChatViewModel.showSpendLimitNotice(approachingNotice(scope: .total, limitDollars: 10))
        textChatViewModel.takeDownSpendLimitNotice(outdatedByLimits: SpendLimits(dollarsByProviderStorageKey: [:], totalDollars: nil))
        #expect(textChatViewModel.spendLimitNotice == nil)

        // An unreadable month isn't about a limit's value.
        let unknownMonthNotice = SpendLimitNotice(stoppedBy: SpendLimitReachedError(stopReason: .monthSpendUnknown(scope: openAIScope)))
        textChatViewModel.showSpendLimitNotice(unknownMonthNotice)
        textChatViewModel.takeDownSpendLimitNotice(outdatedByLimits: SpendLimits(dollarsByProviderStorageKey: [:], totalDollars: nil))
        #expect(textChatViewModel.spendLimitNotice == unknownMonthNotice)
    }

    // MARK: - How the store wraps every provider it builds

    @Test func providersTheStoreBuildsCheckBeforeEveryRequestOnTheSharedGate() {
        let backgroundWrapper = ProviderConfigurationStore.usageRecordingProvider(
            wrapping: ScriptedLanguageModelProvider(scriptedResponses: []),
            configuration: gpt54Configuration
        )
        #expect(backgroundWrapper.spendLimitGate === SpendLimitGate.shared)
        #expect(backgroundWrapper.spendLimitEnforcement == .beforeEveryRequest)

        let turnWrapper = ProviderConfigurationStore.usageRecordingProvider(
            wrapping: ScriptedLanguageModelProvider(scriptedResponses: []),
            configuration: gpt54Configuration,
            spendLimitEnforcement: .checkedOnceByCaller
        )
        #expect(turnWrapper.spendLimitGate === SpendLimitGate.shared)
        #expect(turnWrapper.spendLimitEnforcement == .checkedOnceByCaller)
    }
}
