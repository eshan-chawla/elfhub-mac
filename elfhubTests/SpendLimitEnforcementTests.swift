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

    @Test func aSpendLimitStopIsAFailureNeverAStopByTheUserOrAMoveToTheFallbackModel() {
        #expect(!ReplyStopDetection.isStoppedByUser(sampleSpendLimitReachedError(), taskIsCancelled: false))
        let chatGPTPlanConfiguration = ProviderConfiguration(
            kind: .chatGPTPlan, displayName: "ChatGPT plan", baseURL: "", model: "gpt-5.4", supportsVision: false
        )
        #expect(CompanionTurnPipeline.fallbackConfiguration(
            afterFailure: sampleSpendLimitReachedError(),
            of: chatGPTPlanConfiguration,
            fallbackConfiguration: gpt54Configuration,
            isFallbackReady: true
        ) == nil)
    }

    @Test func aStoppedTurnsBannerSaysWhichLimitAndOffersRaiseAndSwitch() {
        let stoppedTurnNotice = SpendLimitNotice(stoppedBy: sampleSpendLimitReachedError())
        #expect(stoppedTurnNotice.chatMessage
            == "OpenAI is at its monthly spend limit ($5.00 of $5.00). Raise the limit or switch model.")
        #expect(stoppedTurnNotice.pillText == "OpenAI is at its spend limit. raise it in Settings")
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

    @Test func theChatShowsTheSpendLimitNoticeUntilDismissed() {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-tests-spend-limit-chat-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "elfhub-tests-\(UUID().uuidString)"
        defer {
            try? FileManager.default.removeItem(at: storageDirectoryURL)
            UserDefaults().removePersistentDomain(forName: userDefaultsSuiteName)
        }
        let chatConversationStore = ChatConversationStore(
            storageDirectoryURL: storageDirectoryURL,
            userDefaults: UserDefaults(suiteName: userDefaultsSuiteName)!
        )
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let stoppedTurnNotice = SpendLimitNotice(stoppedBy: sampleSpendLimitReachedError())

        textChatViewModel.showSpendLimitNotice(stoppedTurnNotice)
        #expect(textChatViewModel.spendLimitNotice == stoppedTurnNotice)
        // Shown whichever chat is open (the main window and the compact chat share the model).
        textChatViewModel.startNewConversation()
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
}
