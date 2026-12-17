//
//  LanguageModelFallbackTests.swift
//  elfhubTests
//
//  Which model an Elf's turn starts from (a side Elf's own, or the main
//  model), how the model store keeps failing models cooling down in memory
//  and what ends each cooldown, that choosing a model is quiet about spend
//  limits, and that each switch is told once. The chain's own picks are in
//  LanguageModelFallbackChainTests. Also the ChatGPT plan configuration.
//

import Combine
import Foundation
import Testing
@testable import elfhub

struct LanguageModelFallbackTests {

    private let chatGPTPlanConfiguration = ProviderConfiguration.chatGPTPlan(model: "gpt-test")
    private let claudeConfiguration = ProviderConfiguration.directAnthropic()

    // MARK: - An elf's own model

    @Test func aSideElfUsesItsOwnReadyModel() {
        let ollamaConfiguration = ProviderConfiguration.localServer(.ollama)
        #expect(LanguageModelTurnRouting.activeConfiguration(
            mainActiveConfiguration: claudeConfiguration,
            elfPreferredConfiguration: ollamaConfiguration,
            isElfPreferredConfigurationReady: true
        ) == ollamaConfiguration)
    }

    @Test func aMissingOrUnreadyModelFallsBackToMains() {
        let ollamaConfiguration = ProviderConfiguration.localServer(.ollama)
        #expect(LanguageModelTurnRouting.activeConfiguration(
            mainActiveConfiguration: claudeConfiguration,
            elfPreferredConfiguration: ollamaConfiguration,
            isElfPreferredConfigurationReady: false
        ) == claudeConfiguration)
        #expect(LanguageModelTurnRouting.activeConfiguration(
            mainActiveConfiguration: claudeConfiguration,
            elfPreferredConfiguration: nil,
            isElfPreferredConfigurationReady: false
        ) == claudeConfiguration)
    }

    @Test @MainActor func thePlanFallbackStillAppliesToASideElfOnThePlan() {
        // A side Elf on the plan stays on it while the list has a ready entry, signed in or not…
        let elfActiveConfiguration = LanguageModelTurnRouting.activeConfiguration(
            mainActiveConfiguration: fallbackTestClaude,
            elfPreferredConfiguration: fallbackTestPlan,
            isElfPreferredConfigurationReady: false,
            hasReadyFallbackEntry: true
        )
        #expect(elfActiveConfiguration == fallbackTestPlan)
        // …so the list answers for it, not the main Elf's model.
        let selection = selectForTest(
            primary: fallbackTestPlan, entries: [fallbackEntry(fallbackTestGemini)], notReady: [fallbackTestPlan.id]
        )
        #expect(selection.answering == fallbackTestGemini)
        // With no ready entry, the main model answers instead of a plan that can't.
        #expect(LanguageModelTurnRouting.activeConfiguration(
            mainActiveConfiguration: fallbackTestClaude,
            elfPreferredConfiguration: fallbackTestPlan,
            isElfPreferredConfigurationReady: false,
            hasReadyFallbackEntry: false
        ) == fallbackTestClaude)
    }

    // MARK: - Cooldowns in the model store

    /// A model store over a throwaway fallback list and spend-limit gate, on the clock `now`.
    @MainActor
    private func makeIsolatedModelStore(now: @escaping () -> Date = Date.init) -> (
        modelStore: ProviderConfigurationStore,
        spendLimitFixture: (gate: SpendLimitGate, store: SpendLimitStore, languageModelLedger: LanguageModelUsageLedger,
                            speechLedger: SpeechServiceUsageLedger, cleanUp: () -> Void),
        cleanUp: () -> Void
    ) {
        let fallbackListSuiteName = "elfhub-tests-\(UUID().uuidString)"
        let fallbackListStore = LanguageModelFallbackListStore(userDefaults: UserDefaults(suiteName: fallbackListSuiteName)!)
        let spendLimitFixture = makeSpendLimitTestGate(today: now())
        let modelStore = ProviderConfigurationStore(
            fallbackListStore: fallbackListStore,
            spendLimitGate: spendLimitFixture.gate,
            now: now
        )
        return (modelStore, spendLimitFixture, {
            spendLimitFixture.cleanUp()
            UserDefaults().removePersistentDomain(forName: fallbackListSuiteName)
        })
    }

    @Test @MainActor func aNewSignInEndsTheChatGPTPlanCooldown() {
        let isolated = makeIsolatedModelStore()
        defer { isolated.cleanUp() }
        let store = isolated.modelStore
        store.recordModelFailure(ChatGPTPlanUsageError.notEligible, of: fallbackTestPlan)
        store.recordModelFailure(httpError(401), of: fallbackTestClaude)
        #expect(store.activeCooldown(for: fallbackTestPlan)?.reason == .chatGPTPlanUnavailable(.notEligible))

        ChatGPTPlanAccount.shared.signInCompletedPublisher.send()
        #expect(store.activeCooldown(for: fallbackTestPlan) == nil)
        // Signing in to ChatGPT fixes nothing about Claude's key.
        #expect(store.activeCooldown(for: fallbackTestClaude)?.reason == .keyRejected)
    }

    @Test @MainActor func aChangedKeyEndsAKeyRejectedCooldown() {
        let isolated = makeIsolatedModelStore()
        defer { isolated.cleanUp() }
        let store = isolated.modelStore
        store.recordModelFailure(httpError(401), of: fallbackTestClaude)
        store.recordModelFailure(httpError(429), of: fallbackTestGemini)
        #expect(store.activeCooldown(for: fallbackTestClaude)?.reason == .keyRejected)

        ServiceAccountStore.shared.objectWillChange.send()
        #expect(store.activeCooldown(for: fallbackTestClaude) == nil)
        // A rate limit isn't the key's doing: it waits out its minutes.
        #expect(store.activeCooldown(for: fallbackTestGemini)?.reason == .rateLimited)
    }

    @Test @MainActor func aStopByTheUserOrARefusalLeavesNoCooldown() {
        let isolated = makeIsolatedModelStore()
        defer { isolated.cleanUp() }
        let store = isolated.modelStore
        let failuresThatNeverMoveATurn: [Error] = [
            CancellationError(), URLError(.cancelled), LanguageModelProviderError.declined(providerName: "Anthropic"),
            ClaudeAPIError.refused, httpError(400), httpError(404), LanguageModelProviderError.invalidResponse,
        ]
        for failure in failuresThatNeverMoveATurn {
            store.recordModelFailure(failure, of: fallbackTestClaude)
            #expect(store.activeCooldown(for: fallbackTestClaude) == nil)
        }
    }

    @MainActor final class StoreNoticeCollector {
        var notices: [SpendLimitNotice] = []
    }

    @Test @MainActor func choosingAModelIsQuietAndOnlyAStopTellsTheUser() {
        let today = localNoon(year: 2026, month: 12, day: 17)
        let isolated = makeIsolatedModelStore(now: { today })
        defer { isolated.cleanUp() }
        let store = isolated.modelStore
        let fixture = isolated.spendLimitFixture
        let noticeCollector = StoreNoticeCollector()
        fixture.gate.onNotice = { noticeCollector.notices.append($0) }
        let openAIScope = SpendLimitScope.provider(.service(.openAI))
        fixture.languageModelLedger.record(
            usage: LanguageModelUsage(inputTokens: 1_000_000), webSearchCount: 0, configuration: gpt54Configuration,
            category: .chat, date: today
        )

        // Near the limit: chosen, and nothing said (the turn's own check gives the heads-up).
        fixture.store.setLimit(3, for: openAIScope)
        let nearTheLimitSelection = store.selection(primary: gpt54Configuration, requirement: .answersTurn)
        #expect(nearTheLimitSelection.answering == gpt54Configuration)
        #expect(nearTheLimitSelection.answeringSpendLimitCheck == .allowed)
        #expect(store.spendLimitCheckTellingTheUserAtAStop(for: nearTheLimitSelection) == .allowed)
        #expect(noticeCollector.notices.isEmpty)

        // At the limit: still quiet to choose; telling the user is the stop's job, once.
        fixture.store.setLimit(2.5, for: openAIScope)
        let reachedStop = SpendLimitCheck.stopped(SpendLimitReachedError(stopReason: .limitReached(
            SpendLimitStanding(scope: openAIScope, spentDollars: 2.5, limitDollars: 2.5)
        )))
        let atTheLimitSelection = store.selection(primary: gpt54Configuration, requirement: .answersTurn)
        #expect(atTheLimitSelection.answeringSpendLimitCheck == reachedStop)
        #expect(noticeCollector.notices.isEmpty)
        #expect(store.spendLimitCheckTellingTheUserAtAStop(for: atTheLimitSelection) == reachedStop)
        #expect(noticeCollector.notices.count == 1)
    }

    @Test @MainActor func theOriginalAnsweringAgainIsToldOnce() {
        let isolated = makeIsolatedModelStore()
        defer { isolated.cleanUp() }
        let store = isolated.modelStore
        let startOfTurnSwitch = LanguageModelFallbackSwitch(
            original: fallbackTestGemini, fallback: fallbackTestClaude, reason: .rateLimited, happenedMidTurn: false
        )
        #expect(store.noticeForSwitch(startOfTurnSwitch) == .switchedToFallback(startOfTurnSwitch))
        #expect(store.noticeForSwitch(startOfTurnSwitch) == nil)

        store.recordModelFailure(httpError(429), of: fallbackTestGemini)
        #expect(store.recordModelAnswered(fallbackTestGemini) == .returnedToOriginal(modelName: "Gemini", isChatGPTPlan: false))
        // Its answer ends its cooldown too, and there's nothing more to say.
        #expect(store.activeCooldown(for: fallbackTestGemini) == nil)
        #expect(store.recordModelAnswered(fallbackTestGemini) == nil)

        #expect(store.noticeWhenOnlyCloudFallbacksWereLeft(original: fallbackTestLlamaOnThisMac)
            == .cloudFallbacksNotAllowed(originalModelName: "Ollama"))
        #expect(store.noticeWhenOnlyCloudFallbacksWereLeft(original: fallbackTestLlamaOnThisMac) == nil)
    }

    @Test @MainActor func aCauseToldMidTurnIsNotToldAgainWhenTheNextTurnStartsOnTheFallback() {
        let isolated = makeIsolatedModelStore()
        defer { isolated.cleanUp() }
        let store = isolated.modelStore
        // The plan hits its limit partway through a turn: the wrapper records it, and the turn moves to Claude.
        let planLimitFailure = ChatGPTPlanUsageError.usageLimitReached
        store.recordModelFailure(planLimitFailure, of: fallbackTestPlan)
        let midTurnSwitch = LanguageModelFallbackSwitch(
            original: fallbackTestPlan,
            fallback: fallbackTestClaude,
            reason: .chatGPTPlanUnavailable(planLimitFailure),
            happenedMidTurn: true
        )
        #expect(store.noticeForSwitch(midTurnSwitch) == .switchedToFallback(midTurnSwitch))

        // The next turn starts on Claude because the plan is cooling: the same cause, so the same kind, so not told twice.
        let nextTurnSelection = selectForTest(
            primary: fallbackTestPlan,
            entries: [fallbackEntry(fallbackTestClaude)],
            cooling: [fallbackTestPlan.id: store.activeCooldown(for: fallbackTestPlan)!]
        )
        #expect(nextTurnSelection.answering == fallbackTestClaude)
        let startOfTurnReason = nextTurnSelection.reasonPrimaryWasPassedOver
        #expect(startOfTurnReason?.kind == midTurnSwitch.reason.kind)
        #expect(store.noticeForSwitch(LanguageModelFallbackSwitch(
            original: fallbackTestPlan, fallback: fallbackTestClaude, reason: startOfTurnReason!, happenedMidTurn: false
        )) == nil)
    }

    @MainActor final class TestClock {
        var currentDate: Date
        init(currentDate: Date) { self.currentDate = currentDate }
    }

    /// Each switch notice says when the original is tried again, and its cooldown is what makes that true.
    @Test @MainActor func eachSwitchNoticesPromiseIsKeptByItsCooldown() {
        let failedAt = localNoon(year: 2026, month: 12, day: 17)
        let clock = TestClock(currentDate: failedAt)
        let isolated = makeIsolatedModelStore(now: { clock.currentDate })
        defer { isolated.cleanUp() }
        let store = isolated.modelStore
        func failedModel(for failure: Error) -> ProviderConfiguration {
            failure is ChatGPTPlanUsageError ? fallbackTestPlan : fallbackTestGemini
        }
        func noticeMessage(after failure: Error) -> String {
            LanguageModelSwitchNotice.switchedToFallback(LanguageModelFallbackSwitch(
                original: failedModel(for: failure),
                fallback: fallbackTestClaude,
                reason: LanguageModelFallbackReason.forFailure(failure)!,
                happenedMidTurn: false
            )).message
        }
        func recordAtTheMomentOfFailure(_ failure: Error) {
            clock.currentDate = failedAt
            store.recordModelFailure(failure, of: failedModel(for: failure))
        }

        // "in a few minutes": five of them.
        let briefFailures: [Error] = [
            httpError(429), httpError(503), httpError(529), URLError(.timedOut), URLError(.cannotFindHost),
            ChatGPTPlanUsageError.usageTemporarilyUnavailable,
        ]
        for briefFailure in briefFailures {
            recordAtTheMomentOfFailure(briefFailure)
            #expect(noticeMessage(after: briefFailure).hasSuffix(" again in a few minutes."))
            clock.currentDate = failedAt.addingTimeInterval(299)
            #expect(store.activeCooldown(for: failedModel(for: briefFailure)) != nil)
            clock.currentDate = failedAt.addingTimeInterval(300)
            #expect(store.activeCooldown(for: failedModel(for: briefFailure)) == nil)
        }

        // "in about an hour": the plan's limit or eligibility.
        for planLimitFailure in [ChatGPTPlanUsageError.usageLimitReached, .notEligible] {
            recordAtTheMomentOfFailure(planLimitFailure)
            #expect(noticeMessage(after: planLimitFailure).hasSuffix(" again in about an hour."))
            clock.currentDate = failedAt.addingTimeInterval(3_599)
            #expect(store.activeCooldown(for: fallbackTestPlan) != nil)
            clock.currentDate = failedAt.addingTimeInterval(3_600)
            #expect(store.activeCooldown(for: fallbackTestPlan) == nil)
        }

        // "after you sign in": however long that takes.
        for planSignInFailure in [ChatGPTPlanUsageError.credentialRejected, .planUsageNotEnabled] {
            recordAtTheMomentOfFailure(planSignInFailure)
            #expect(noticeMessage(after: planSignInFailure).hasSuffix(" again after you sign in."))
            clock.currentDate = failedAt.addingTimeInterval(86_400)
            #expect(store.activeCooldown(for: fallbackTestPlan) != nil)
            ChatGPTPlanAccount.shared.signInCompletedPublisher.send()
            #expect(store.activeCooldown(for: fallbackTestPlan) == nil)
        }

        // "Fix the key": until the keys change.
        recordAtTheMomentOfFailure(httpError(401))
        #expect(noticeMessage(after: httpError(401)).hasSuffix(" Fix the key in Settings › Providers & keys."))
        clock.currentDate = failedAt.addingTimeInterval(86_400)
        #expect(store.activeCooldown(for: fallbackTestGemini) != nil)
        ServiceAccountStore.shared.objectWillChange.send()
        #expect(store.activeCooldown(for: fallbackTestGemini) == nil)

        // "on your next message": this Mac was offline, so nothing is held against the model.
        recordAtTheMomentOfFailure(URLError(.notConnectedToInternet))
        #expect(noticeMessage(after: URLError(.notConnectedToInternet)).hasSuffix(" again on your next message."))
        #expect(store.activeCooldown(for: fallbackTestGemini) == nil)

        // "when you raise the limit or the month ends": nothing stored; the live spend-limit check decides.
        recordAtTheMomentOfFailure(sampleSpendLimitReachedError())
        #expect(noticeMessage(after: sampleSpendLimitReachedError()).hasSuffix(" when you raise the limit or the month ends."))
        #expect(store.activeCooldown(for: fallbackTestGemini) == nil)
    }

    // MARK: - The ChatGPT plan configuration

    @Test func chatGPTPlanConfigurationUsesTheResponsesRouteWithoutAKey() {
        #expect(chatGPTPlanConfiguration.kind == .chatGPTPlan)
        #expect(!chatGPTPlanConfiguration.requiresAPIKey)
        #expect(!chatGPTPlanConfiguration.runsLocally)
        #expect(chatGPTPlanConfiguration.supportsToolCalling)
        #expect(chatGPTPlanConfiguration.supportsVision)
        #expect(chatGPTPlanConfiguration.coordinateConvention == .imagePixels)
        #expect(chatGPTPlanConfiguration.baseURL == "https://api.openai.com/v1")
    }

    @Test func chatGPTPlanConfigurationRoundTrips() throws {
        let decoded = try JSONDecoder().decode(ProviderConfiguration.self, from: JSONEncoder().encode(chatGPTPlanConfiguration))
        #expect(decoded == chatGPTPlanConfiguration)
    }

    @Test @MainActor func chatGPTPlanBuildsTheResponsesProvider() throws {
        let provider = try ProviderConfigurationStore.makeProvider(for: chatGPTPlanConfiguration, apiKey: nil)
        #expect(provider is OpenAIResponsesLanguageModelProvider)
        #expect(provider.capabilities.supportsToolCalling)
    }
}

struct LanguageModelFallbackSwitchTests {

    private let chatGPTPlanConfiguration = ProviderConfiguration.chatGPTPlan(model: "gpt-test")
    private let claudeConfiguration = ProviderConfiguration.directAnthropic()

    @Test func planLimitSwitchesToAReadyFallback() {
        let fallback = CompanionTurnPipeline.fallbackConfiguration(
            afterFailure: ChatGPTPlanUsageError.usageLimitReached,
            of: chatGPTPlanConfiguration,
            fallbackConfiguration: claudeConfiguration,
            isFallbackReady: true
        )
        #expect(fallback == claudeConfiguration)
    }

    @Test func otherFailuresNeverSwitch() {
        for failure in [
            ChatGPTPlanUsageError.unsupportedCapability(parameter: "x") as Error,
            LanguageModelProviderError.streamFailed("overloaded"),
            CancellationError(),
        ] {
            #expect(CompanionTurnPipeline.fallbackConfiguration(
                afterFailure: failure, of: chatGPTPlanConfiguration,
                fallbackConfiguration: claudeConfiguration, isFallbackReady: true
            ) == nil)
        }
    }

    @Test func noSwitchWithoutAReadyFallbackOrFromANonPlanModel() {
        #expect(CompanionTurnPipeline.fallbackConfiguration(
            afterFailure: ChatGPTPlanUsageError.usageLimitReached, of: chatGPTPlanConfiguration,
            fallbackConfiguration: claudeConfiguration, isFallbackReady: false
        ) == nil)
        #expect(CompanionTurnPipeline.fallbackConfiguration(
            afterFailure: ChatGPTPlanUsageError.usageLimitReached, of: chatGPTPlanConfiguration,
            fallbackConfiguration: nil, isFallbackReady: true
        ) == nil)
        #expect(CompanionTurnPipeline.fallbackConfiguration(
            afterFailure: ChatGPTPlanUsageError.usageLimitReached, of: claudeConfiguration,
            fallbackConfiguration: chatGPTPlanConfiguration, isFallbackReady: true
        ) == nil)
    }

    @Test func spokenErrorForTheUsageLimitPointsToChatGPTSettings() {
        let utterance = CompanionManager.spokenErrorUtterance(for: ChatGPTPlanUsageError.usageLimitReached)
        #expect(utterance.localizedCaseInsensitiveContains("usage limit"))
        #expect(utterance.localizedCaseInsensitiveContains("ChatGPT"))
        #expect(CompanionManager.spokenErrorUtterance(for: LanguageModelProviderError.streamFailed("x")).contains("Check your connection"))
    }

    // MARK: - Switch notices

    @Test @MainActor func planNoticesKeepTodaysWords() {
        #expect(LanguageModelSwitchNotice.switchedToFallback(makeSwitch(
            original: "ChatGPT plan", fallback: "Claude",
            reason: .chatGPTPlanUnavailable(.usageLimitReached), originalIsChatGPTPlan: true
        )).message == "Your ChatGPT plan's usage limit is reached — answering with Claude. elfhub will try ChatGPT again in about an hour.")
        #expect(LanguageModelSwitchNotice.switchedToFallback(makeSwitch(
            original: "ChatGPT plan", fallback: "Claude",
            reason: .chatGPTPlanUnavailable(.notEligible), originalIsChatGPTPlan: true
        )).message == "Your ChatGPT plan can't be used here — answering with Claude. elfhub will try ChatGPT again in about an hour.")
        #expect(LanguageModelSwitchNotice.returnedToOriginal(modelName: "ChatGPT plan", isChatGPTPlan: true).message
            == "Back on your ChatGPT plan.")
    }

    @Test @MainActor func eachReasonSaysWhatHappenedAndWhenTheOriginalIsTriedAgain() {
        func message(_ reason: LanguageModelFallbackReason, original: String = "Gemini", isChatGPTPlan: Bool = false) -> String {
            LanguageModelSwitchNotice.switchedToFallback(makeSwitch(
                original: original, fallback: "Claude", reason: reason, originalIsChatGPTPlan: isChatGPTPlan
            )).message
        }
        #expect(message(.rateLimited)
            == "Gemini has had too many requests for now — answering with Claude. elfhub will try Gemini again in a few minutes.")
        for outageKind in [LanguageModelOutageKind.serverError, .timedOut, .unreachable] {
            #expect(message(.outage(outageKind))
                == "Gemini isn't answering right now — answering with Claude. elfhub will try Gemini again in a few minutes.")
        }
        #expect(message(.outage(.offline))
            == "This Mac seems to be offline — answering with Claude. elfhub will try Gemini again on your next message.")
        #expect(message(.keyRejected)
            == "Gemini didn't accept its key — answering with Claude. Fix the key in Settings › Providers & keys.")
        #expect(message(.spendLimitReached(sampleSpendLimitReachedError()), original: "OpenAI")
            == "OpenAI's monthly spend limit is reached — answering with Claude. elfhub will use OpenAI again when you raise the limit or the month ends.")
        let totalLimitReachedError = SpendLimitReachedError(stopReason: .limitReached(
            SpendLimitStanding(scope: .total, spentDollars: 10, limitDollars: 10)
        ))
        #expect(message(.spendLimitReached(totalLimitReachedError), original: "OpenAI")
            == "Your monthly spend limit is reached — answering with Claude. elfhub will use OpenAI again when you raise the limit or the month ends.")
        let unknownMonthError = SpendLimitReachedError(stopReason: .monthSpendUnknown(scope: .provider(.service(.openAI))))
        #expect(message(.spendLimitReached(unknownMonthError), original: "OpenAI")
            == "This month's usage couldn't all be read, so spend limits can't be checked — answering with Claude. Open Usage & limits to choose.")
        #expect(message(.notReady) == "Gemini isn't set up — answering with Claude.")
        #expect(message(.chatGPTPlanUnavailable(.usageTemporarilyUnavailable), original: "ChatGPT plan", isChatGPTPlan: true)
            .hasSuffix("elfhub will try ChatGPT again in a few minutes."))
        for signInError in [ChatGPTPlanUsageError.credentialRejected, .planUsageNotEnabled] {
            #expect(message(.chatGPTPlanUnavailable(signInError), original: "ChatGPT plan", isChatGPTPlan: true)
                == "Your ChatGPT sign-in needs attention in Settings — answering with Claude. elfhub will use ChatGPT again after you sign in.")
        }
        #expect(LanguageModelSwitchNotice.returnedToOriginal(modelName: "Gemini", isChatGPTPlan: false).message == "Back on Gemini.")
        #expect(LanguageModelSwitchNotice.cloudFallbacksNotAllowed(originalModelName: "Ollama").message
            == "Ollama can't answer, and your fallbacks are cloud models it may not use. You can allow them in Settings › Models.")
    }

    @Test @MainActor func aTextOnlyFallbackSaysItCantSeeTheScreen() {
        let textOnlyFallbackNotice = LanguageModelSwitchNotice.switchedToFallback(makeSwitch(
            original: "Gemini", fallback: "Llama", reason: .rateLimited, fallbackSeesScreen: false
        ))
        #expect(textOnlyFallbackNotice.message
            == "Gemini has had too many requests for now — answering with Llama. It can't see your screen. elfhub will try Gemini again in a few minutes.")
        #expect(textOnlyFallbackNotice.pillText == "Gemini has had too many requests, answering with Llama (it can't see your screen)")

        // The original couldn't see it either: nothing changed for the user.
        let neitherSeesNotice = LanguageModelSwitchNotice.switchedToFallback(makeSwitch(
            original: "Gemini", fallback: "Llama", reason: .rateLimited, originalSeesScreen: false, fallbackSeesScreen: false
        ))
        #expect(!neitherSeesNotice.message.contains("screen"))
        #expect(!neitherSeesNotice.pillText.contains("screen"))
    }

    @Test @MainActor func pillLinesAreShortLowercaseSentences() {
        func pillText(_ reason: LanguageModelFallbackReason, original: String = "Gemini", isChatGPTPlan: Bool = false) -> String {
            LanguageModelSwitchNotice.switchedToFallback(makeSwitch(
                original: original, fallback: "Claude", reason: reason, originalIsChatGPTPlan: isChatGPTPlan
            )).pillText
        }
        #expect(pillText(.chatGPTPlanUnavailable(.usageLimitReached), original: "ChatGPT plan", isChatGPTPlan: true)
            == "your ChatGPT plan's limit is reached, answering with Claude")
        #expect(pillText(.chatGPTPlanUnavailable(.notEligible), original: "ChatGPT plan", isChatGPTPlan: true)
            == "your ChatGPT plan can't be used here, answering with Claude")
        #expect(pillText(.chatGPTPlanUnavailable(.usageTemporarilyUnavailable), original: "ChatGPT plan", isChatGPTPlan: true)
            == "your ChatGPT plan isn't available, answering with Claude")
        #expect(pillText(.chatGPTPlanUnavailable(.credentialRejected), original: "ChatGPT plan", isChatGPTPlan: true)
            == "your ChatGPT sign-in needs attention, answering with Claude")
        #expect(pillText(.rateLimited) == "Gemini has had too many requests, answering with Claude")
        #expect(pillText(.outage(.serverError)) == "Gemini isn't answering, answering with Claude")
        #expect(pillText(.outage(.offline)) == "this Mac seems to be offline, answering with Claude")
        #expect(pillText(.keyRejected) == "Gemini didn't accept its key, answering with Claude")
        #expect(pillText(.spendLimitReached(sampleSpendLimitReachedError()), original: "OpenAI")
            == "OpenAI's monthly spend limit is reached, answering with Claude")
        #expect(pillText(.notReady) == "Gemini isn't set up, answering with Claude")
        #expect(LanguageModelSwitchNotice.returnedToOriginal(modelName: "Gemini", isChatGPTPlan: false).pillText == "back on Gemini")
        #expect(LanguageModelSwitchNotice.returnedToOriginal(modelName: "ChatGPT plan", isChatGPTPlan: true).pillText
            == "back on your ChatGPT plan")
        #expect(LanguageModelSwitchNotice.cloudFallbacksNotAllowed(originalModelName: "Ollama").pillText
            == "Ollama can't answer, and cloud fallbacks aren't allowed for it")
    }

    @Test @MainActor func eachNoticeOffersTheFixForItsCause() {
        func notice(
            _ reason: LanguageModelFallbackReason,
            original: String = "Gemini",
            isChatGPTPlan: Bool = false
        ) -> LanguageModelSwitchNotice {
            .switchedToFallback(makeSwitch(original: original, fallback: "Claude", reason: reason, originalIsChatGPTPlan: isChatGPTPlan))
        }
        let planLimitNotice = notice(.chatGPTPlanUnavailable(.usageLimitReached), original: "ChatGPT plan", isChatGPTPlan: true)
        #expect(planLimitNotice.action == .manageChatGPTUsage)
        #expect(planLimitNotice.actionTitle == "Manage usage")
        let planSignInNotice = notice(.chatGPTPlanUnavailable(.credentialRejected), original: "ChatGPT plan", isChatGPTPlan: true)
        #expect(planSignInNotice.action == .signInToChatGPT)
        #expect(planSignInNotice.actionTitle == "Sign in")
        #expect(notice(.chatGPTPlanUnavailable(.planUsageNotEnabled), original: "ChatGPT plan", isChatGPTPlan: true).action
            == .signInToChatGPT)
        let keyRejectedNotice = notice(.keyRejected)
        #expect(keyRejectedNotice.action == .fixKey)
        #expect(keyRejectedNotice.actionTitle == "Fix key")
        let spendLimitNotice = notice(.spendLimitReached(sampleSpendLimitReachedError()), original: "OpenAI")
        #expect(spendLimitNotice.action == .spendLimit(.raiseLimit(.provider(.service(.openAI)))))
        #expect(spendLimitNotice.actionTitle == "Raise limit")
        let unknownMonthNotice = notice(
            .spendLimitReached(SpendLimitReachedError(stopReason: .monthSpendUnknown(scope: .provider(.service(.openAI))))),
            original: "OpenAI"
        )
        #expect(unknownMonthNotice.action == .spendLimit(.openUsageAndLimits))
        #expect(unknownMonthNotice.actionTitle == "Open Usage & limits")
        let cloudNotice = LanguageModelSwitchNotice.cloudFallbacksNotAllowed(originalModelName: "Ollama")
        #expect(cloudNotice.action == .openModelSettings)
        #expect(cloudNotice.actionTitle == "Open Models")

        // Nothing for the user to fix: the original is tried again by itself.
        for reasonWithoutAFix in [
            LanguageModelFallbackReason.outage(.serverError), .outage(.offline), .rateLimited, .notReady,
            .chatGPTPlanUnavailable(.notEligible), .chatGPTPlanUnavailable(.usageTemporarilyUnavailable),
        ] {
            #expect(notice(reasonWithoutAFix).action == nil)
            #expect(notice(reasonWithoutAFix).actionTitle == nil)
        }
        #expect(LanguageModelSwitchNotice.returnedToOriginal(modelName: "Gemini", isChatGPTPlan: false).action == nil)
        #expect(LanguageModelSwitchNotice.returnedToOriginal(modelName: "Gemini", isChatGPTPlan: false).actionTitle == nil)
    }

    @Test @MainActor func onlyAMidTurnSwitchRestartsTheReply() {
        #expect(LanguageModelSwitchNotice.switchedToFallback(makeSwitch(
            original: "Gemini", fallback: "Claude", reason: .rateLimited, happenedMidTurn: true
        )).restartsTheReply)
        #expect(!LanguageModelSwitchNotice.switchedToFallback(makeSwitch(
            original: "Gemini", fallback: "Claude", reason: .rateLimited
        )).restartsTheReply)
        #expect(!LanguageModelSwitchNotice.returnedToOriginal(modelName: "Gemini", isChatGPTPlan: false).restartsTheReply)
        #expect(!LanguageModelSwitchNotice.cloudFallbacksNotAllowed(originalModelName: "Ollama").restartsTheReply)
    }

    @Test @MainActor func aSwitchTakesItsNamesIdentifiersAndScreenFromTheModels() {
        let planToLlamaSwitch = LanguageModelFallbackSwitch(
            original: fallbackTestPlan,
            fallback: fallbackTestLlamaOnThisMac,
            reason: .chatGPTPlanUnavailable(.usageLimitReached),
            happenedMidTurn: true
        )
        #expect(planToLlamaSwitch == LanguageModelFallbackSwitch(
            originalConfigurationIdentifier: fallbackTestPlan.id,
            fallbackConfigurationIdentifier: fallbackTestLlamaOnThisMac.id,
            originalModelName: fallbackTestPlan.displayName,
            originalIsChatGPTPlan: true,
            fallbackModelName: "Ollama",
            originalSeesScreen: true,
            fallbackSeesScreen: false,
            reason: .chatGPTPlanUnavailable(.usageLimitReached),
            happenedMidTurn: true
        ))
        let geminiToClaudeSwitch = LanguageModelFallbackSwitch(
            original: fallbackTestGemini, fallback: fallbackTestClaude, reason: .rateLimited, happenedMidTurn: false
        )
        #expect(!geminiToClaudeSwitch.originalIsChatGPTPlan)
        #expect(geminiToClaudeSwitch.originalModelName == "Gemini")
        #expect(geminiToClaudeSwitch.fallbackSeesScreen)
    }

    @Test @MainActor func aSwitchIsToldOnceUntilTheOriginalAnswersAgain() {
        var announcements = LanguageModelSwitchAnnouncements()
        var geminiConfiguration = fallbackTestGemini
        geminiConfiguration.id = fallbackSwitchTestIdentifier(forModelName: "Gemini")
        let rateLimitedSwitch = makeSwitch(original: "Gemini", fallback: "Claude", reason: .rateLimited)

        #expect(announcements.notice(for: rateLimitedSwitch) == .switchedToFallback(rateLimitedSwitch))
        #expect(announcements.notice(for: rateLimitedSwitch) == nil)
        // Another kind of cause, or another fallback, is news.
        let outageSwitch = makeSwitch(original: "Gemini", fallback: "Claude", reason: .outage(.serverError))
        #expect(announcements.notice(for: outageSwitch) == .switchedToFallback(outageSwitch))
        let otherFallbackSwitch = makeSwitch(original: "Gemini", fallback: "Llama", reason: .rateLimited)
        #expect(announcements.notice(for: otherFallbackSwitch) == .switchedToFallback(otherFallbackSwitch))
        // A reply that starts again on another model always says why.
        let midTurnSwitch = makeSwitch(original: "Gemini", fallback: "Claude", reason: .rateLimited, happenedMidTurn: true)
        #expect(announcements.notice(for: midTurnSwitch) == .switchedToFallback(midTurnSwitch))
        #expect(announcements.notice(for: midTurnSwitch) == .switchedToFallback(midTurnSwitch))

        #expect(announcements.noticeWhenOriginalAnswered(geminiConfiguration)
            == .returnedToOriginal(modelName: "Gemini", isChatGPTPlan: false))
        #expect(announcements.noticeWhenOriginalAnswered(geminiConfiguration) == nil)
        #expect(announcements.notice(for: rateLimitedSwitch) == .switchedToFallback(rateLimitedSwitch))
    }

    @Test @MainActor func aMidTurnSwitchIsNotToldAgainAtTheNextTurnsStart() {
        var announcements = LanguageModelSwitchAnnouncements()
        let midTurnSwitch = makeSwitch(original: "Gemini", fallback: "Claude", reason: .rateLimited, happenedMidTurn: true)
        #expect(announcements.notice(for: midTurnSwitch) != nil)
        #expect(announcements.notice(for: makeSwitch(original: "Gemini", fallback: "Claude", reason: .rateLimited)) == nil)
    }

    @Test @MainActor func backOnThePlanSaysTheWordsOfThePlan() {
        var announcements = LanguageModelSwitchAnnouncements()
        _ = announcements.notice(for: LanguageModelFallbackSwitch(
            original: fallbackTestPlan, fallback: fallbackTestClaude, reason: .chatGPTPlanUnavailable(.usageLimitReached),
            happenedMidTurn: false
        ))
        let returnedNotice = announcements.noticeWhenOriginalAnswered(fallbackTestPlan)
        #expect(returnedNotice == .returnedToOriginal(modelName: fallbackTestPlan.displayName, isChatGPTPlan: true))
        #expect(returnedNotice?.message == "Back on your ChatGPT plan.")
    }

    @Test @MainActor func aModelThatIsNotSetUpIsPassedOverQuietly() {
        var announcements = LanguageModelSwitchAnnouncements()
        var geminiConfiguration = fallbackTestGemini
        geminiConfiguration.id = fallbackSwitchTestIdentifier(forModelName: "Gemini")
        #expect(announcements.notice(for: makeSwitch(original: "Gemini", fallback: "Claude", reason: .notReady)) == nil)
        #expect(announcements.notice(for: makeSwitch(original: "Gemini", fallback: "Claude", reason: .notReady)) == nil)
        // Nothing was said, so nothing is said when it answers again.
        #expect(announcements.noticeWhenOriginalAnswered(geminiConfiguration) == nil)
    }

    @Test @MainActor func cloudFallbacksHeldBackAreToldOncePerModel() {
        var announcements = LanguageModelSwitchAnnouncements()
        #expect(announcements.noticeWhenOnlyCloudFallbacksWereLeft(original: fallbackTestLlamaOnThisMac)
            == .cloudFallbacksNotAllowed(originalModelName: "Ollama"))
        #expect(announcements.noticeWhenOnlyCloudFallbacksWereLeft(original: fallbackTestLlamaOnThisMac) == nil)
        #expect(announcements.noticeWhenOnlyCloudFallbacksWereLeft(original: fallbackTestModelOnTheNetwork)
            == .cloudFallbacksNotAllowed(originalModelName: "Home server"))
        // It never moved off its model, so there is nothing to be back on.
        #expect(announcements.noticeWhenOriginalAnswered(fallbackTestLlamaOnThisMac) == nil)
        #expect(announcements.noticeWhenOnlyCloudFallbacksWereLeft(original: fallbackTestLlamaOnThisMac)
            == .cloudFallbacksNotAllowed(originalModelName: "Ollama"))
    }

    @Test func switchNoticeShowsOnlyInTheChatWhereTheTurnHappened() {
        let conversationIdentifier = UUID()
        let chatNotice = LanguageModelSwitchChatNotice(
            switchNotice: .returnedToOriginal(modelName: "Gemini", isChatGPTPlan: false),
            conversationIdentifier: conversationIdentifier
        )
        #expect(chatNotice.isShown(inConversationWithIdentifier: conversationIdentifier))
        #expect(!chatNotice.isShown(inConversationWithIdentifier: UUID()))
    }

    @Test func switchHintIsNotShownAgainOverRunningActions() {
        #expect(CompanionManager.shouldShowLanguageModelSwitchHintAfterTurn(isRunningScreenActions: false))
        #expect(!CompanionManager.shouldShowLanguageModelSwitchHintAfterTurn(isRunningScreenActions: true))
    }

    @Test func smallerScreenshotsFitALargerModelButNotTheOtherWay() {
        let genericProfile = ModelVisionProfile.genericVisionModel(coordinateConvention: .imagePixels)
        #expect(ScreenshotGeometry.imageFits(widthInPixels: 1280, heightInPixels: 800, profile: .claudeHighResolution))
        #expect(ScreenshotGeometry.imageFits(widthInPixels: 1280, heightInPixels: 800, profile: genericProfile))
        #expect(!ScreenshotGeometry.imageFits(widthInPixels: 1920, heightInPixels: 1200, profile: genericProfile))
    }
}
