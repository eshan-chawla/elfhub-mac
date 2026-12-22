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
        let reachedError = SpendLimitReachedError(stopReason: .limitReached(
            SpendLimitStanding(scope: openAIScope, spentDollars: 2.5, limitDollars: 2.5)
        ))
        let atTheLimitSelection = store.selection(primary: gpt54Configuration, requirement: .answersTurn)
        #expect(atTheLimitSelection.answeringSpendLimitCheck == .stopped(reachedError))
        #expect(noticeCollector.notices.isEmpty)
        // The stop names the model it stopped, so Switch model leads to where that model is chosen.
        var reachedErrorNamingItsModel = reachedError
        reachedErrorNamingItsModel.stoppedConfigurationIdentifier = gpt54Configuration.id
        #expect(store.spendLimitCheckTellingTheUserAtAStop(for: atTheLimitSelection) == .stopped(reachedErrorNamingItsModel))
        #expect(noticeCollector.notices.count == 1)
    }

    @Test @MainActor func theOriginalAnsweringAgainIsToldOnce() {
        let isolated = makeIsolatedModelStore()
        defer { isolated.cleanUp() }
        let store = isolated.modelStore
        let startOfTurnSwitch = LanguageModelFallbackSwitch(
            turnPrimary: fallbackTestGemini, original: fallbackTestGemini, fallback: fallbackTestClaude, reason: .rateLimited,
            happenedMidTurn: false
        )
        #expect(store.noticeForSwitch(startOfTurnSwitch) == .switchedToFallback(startOfTurnSwitch))
        #expect(store.noticeForSwitch(startOfTurnSwitch) == nil)

        store.recordModelFailure(httpError(429), of: fallbackTestGemini)
        #expect(store.recordModelAnswered(fallbackTestGemini, turnPrimary: fallbackTestGemini, turnRestartedAfterAFailure: false)
            == .returnedToOriginal(modelName: "Gemini", isChatGPTPlan: false))
        // Its answer ends its cooldown too, and there's nothing more to say.
        #expect(store.activeCooldown(for: fallbackTestGemini) == nil)
        #expect(store.recordModelAnswered(fallbackTestGemini, turnPrimary: fallbackTestGemini, turnRestartedAfterAFailure: false) == nil)

        #expect(store.noticeWhenOnlyCloudFallbacksWereLeft(turnPrimary: fallbackTestLlamaOnThisMac)
            == .cloudFallbacksNotAllowed(originalModelName: "Ollama"))
        #expect(store.noticeWhenOnlyCloudFallbacksWereLeft(turnPrimary: fallbackTestLlamaOnThisMac) == nil)
    }

    /// The final review's I1: a mid-turn hop from a fallback that failed in turn is told under the turn's own model, so
    /// a later turn that fallback answers for that model never says "Back on" it, which would replace the live notice.
    @Test @MainActor func backOnNamesOnlyTheModelTheTurnStartedFromNeverOneThatWasOnlyAFallback() {
        let isolated = makeIsolatedModelStore()
        defer { isolated.cleanUp() }
        let store = isolated.modelStore
        // This Mac drops offline partway through a turn: Gemini fails, then the home server, and the model on this Mac
        // answers. Both hops are told.
        let geminiToHomeServer = LanguageModelFallbackSwitch(
            turnPrimary: fallbackTestGemini, original: fallbackTestGemini, fallback: fallbackTestModelOnTheNetwork,
            reason: .outage(.offline), happenedMidTurn: true
        )
        let homeServerToLlama = LanguageModelFallbackSwitch(
            turnPrimary: fallbackTestGemini, original: fallbackTestModelOnTheNetwork, fallback: fallbackTestLlamaOnThisMac,
            reason: .outage(.offline), happenedMidTurn: true
        )
        #expect(store.noticeForSwitch(geminiToHomeServer) == .switchedToFallback(geminiToHomeServer))
        #expect(store.noticeForSwitch(homeServerToLlama) == .switchedToFallback(homeServerToLlama))
        // The second hop still names the model that failed in its words.
        #expect(LanguageModelSwitchNotice.switchedToFallback(homeServerToLlama).message.hasSuffix(
            " elfhub will try Home server again on your next message."
        ))
        // The model on this Mac answered in Gemini's place: no "Back on" for it.
        #expect(store.recordModelAnswered(
            fallbackTestLlamaOnThisMac, turnPrimary: fallbackTestGemini, turnRestartedAfterAFailure: true
        ) == nil)

        // Back online, Gemini answers the next turn: back on it, once.
        #expect(store.recordModelAnswered(fallbackTestGemini, turnPrimary: fallbackTestGemini, turnRestartedAfterAFailure: false)
            == .returnedToOriginal(modelName: "Gemini", isChatGPTPlan: false))

        // Later Gemini has had too many requests, and the home server answers from the start of a turn: that's told…
        store.recordModelFailure(httpError(429), of: fallbackTestGemini)
        store.recordModelFailure(httpError(503), of: fallbackTestModelOnTheNetwork)
        let rateLimitedSwitch = LanguageModelFallbackSwitch(
            turnPrimary: fallbackTestGemini, original: fallbackTestGemini, fallback: fallbackTestModelOnTheNetwork,
            reason: .rateLimited, happenedMidTurn: false
        )
        #expect(store.noticeForSwitch(rateLimitedSwitch) == .switchedToFallback(rateLimitedSwitch))
        // …and the home server answering for Gemini never says "Back on Home server", though a turn once moved off it.
        #expect(store.recordModelAnswered(
            fallbackTestModelOnTheNetwork, turnPrimary: fallbackTestGemini, turnRestartedAfterAFailure: false
        ) == nil)
        // Its own cooldown still ends, and the switch it answers for is still told, so the next start says nothing.
        #expect(store.activeCooldown(for: fallbackTestModelOnTheNetwork) == nil)
        #expect(store.noticeForSwitch(rateLimitedSwitch) == nil)

        // The negative case: Gemini answering again is the return the user hears about.
        #expect(store.recordModelAnswered(fallbackTestGemini, turnPrimary: fallbackTestGemini, turnRestartedAfterAFailure: false)
            == .returnedToOriginal(modelName: "Gemini", isChatGPTPlan: false))
        #expect(store.activeCooldown(for: fallbackTestGemini) == nil)
    }

    /// The review's side-Elf variant: a model that is one Elf's own and another turn's fallback.
    @Test @MainActor func aSideElfsSwitchIsLeftForItsOwnChatWhenItsModelAnswersForTheMainModel() {
        let isolated = makeIsolatedModelStore()
        defer { isolated.cleanUp() }
        let store = isolated.modelStore
        // A side Elf's own model is Claude, which is also on the list. Its chat moves to Gemini partway through a turn.
        let sideElfSwitch = LanguageModelFallbackSwitch(
            turnPrimary: fallbackTestClaude, original: fallbackTestClaude, fallback: fallbackTestGemini, reason: .rateLimited,
            happenedMidTurn: true
        )
        #expect(store.noticeForSwitch(sideElfSwitch) == .switchedToFallback(sideElfSwitch))
        // The main chat's model is the ChatGPT plan, at its limit, and Claude answers in its place: nothing said there…
        let mainChatSwitch = LanguageModelFallbackSwitch(
            turnPrimary: fallbackTestPlan, original: fallbackTestPlan, fallback: fallbackTestClaude,
            reason: .chatGPTPlanUnavailable(.usageLimitReached), happenedMidTurn: false
        )
        #expect(store.noticeForSwitch(mainChatSwitch) == .switchedToFallback(mainChatSwitch))
        #expect(store.recordModelAnswered(fallbackTestClaude, turnPrimary: fallbackTestPlan, turnRestartedAfterAFailure: false) == nil)
        // …so the side Elf's chat still hears it when Claude answers the side Elf's own turn again.
        #expect(store.recordModelAnswered(fallbackTestClaude, turnPrimary: fallbackTestClaude, turnRestartedAfterAFailure: false)
            == .returnedToOriginal(modelName: fallbackTestClaude.displayName, isChatGPTPlan: false))
    }

    @Test @MainActor func theTurnsOwnModelAnsweringAfterARestartKeepsThatTurnsSwitchNoticeAndItsButton() {
        let isolated = makeIsolatedModelStore()
        defer { isolated.cleanUp() }
        let store = isolated.modelStore
        // Gemini is cooling, so Claude starts the turn; Claude's key is refused partway, and the turn restarts on Gemini,
        // the last model left.
        let startOfTurnSwitch = LanguageModelFallbackSwitch(
            turnPrimary: fallbackTestGemini, original: fallbackTestGemini, fallback: fallbackTestClaude, reason: .rateLimited,
            happenedMidTurn: false
        )
        #expect(store.noticeForSwitch(startOfTurnSwitch) != nil)
        let midTurnSwitch = LanguageModelFallbackSwitch(
            turnPrimary: fallbackTestGemini, original: fallbackTestClaude, fallback: fallbackTestGemini, reason: .keyRejected,
            happenedMidTurn: true
        )
        #expect(store.noticeForSwitch(midTurnSwitch)?.actionTitle == "Fix key")
        // Gemini answers. "Back on Gemini." would replace that notice and its Fix key button, so nothing is said…
        #expect(store.recordModelAnswered(fallbackTestGemini, turnPrimary: fallbackTestGemini, turnRestartedAfterAFailure: true) == nil)
        // …but what was told about Gemini is forgotten: nothing is left to be back on, and its next failure is told again.
        #expect(store.recordModelAnswered(fallbackTestGemini, turnPrimary: fallbackTestGemini, turnRestartedAfterAFailure: false) == nil)
        #expect(store.noticeForSwitch(startOfTurnSwitch) == .switchedToFallback(startOfTurnSwitch))
    }

    @Test @MainActor func aCauseToldMidTurnIsNotToldAgainWhenTheNextTurnStartsOnTheFallback() {
        let isolated = makeIsolatedModelStore()
        defer { isolated.cleanUp() }
        let store = isolated.modelStore
        // The plan hits its limit partway through a turn: the wrapper records it, and the turn moves to Claude.
        let planLimitFailure = ChatGPTPlanUsageError.usageLimitReached
        store.recordModelFailure(planLimitFailure, of: fallbackTestPlan)
        let midTurnSwitch = LanguageModelFallbackSwitch(
            turnPrimary: fallbackTestPlan,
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
            turnPrimary: fallbackTestPlan, original: fallbackTestPlan, fallback: fallbackTestClaude, reason: startOfTurnReason!,
            happenedMidTurn: false
        )) == nil)
    }

    @Test @MainActor func aCauseFirstToldAtTheStartIsNotToldAgainAtTheNextTurnsStart() throws {
        let isolated = makeIsolatedModelStore()
        defer { isolated.cleanUp() }
        let store = isolated.modelStore
        // Gemini had too many requests (its provider recorded it), so turns start on Claude while it cools down.
        store.recordModelFailure(httpError(429), of: fallbackTestGemini)
        let geminiCooldown = try #require(store.activeCooldown(for: fallbackTestGemini))
        func startOfTurnSwitch() throws -> LanguageModelFallbackSwitch {
            let turnSelection = selectForTest(
                primary: fallbackTestGemini, entries: [fallbackEntry(fallbackTestClaude)], cooling: [fallbackTestGemini.id: geminiCooldown]
            )
            #expect(turnSelection.isOnFallback)
            return LanguageModelFallbackSwitch(
                turnPrimary: fallbackTestGemini,
                original: fallbackTestGemini,
                fallback: try #require(turnSelection.answering),
                reason: try #require(turnSelection.reasonPrimaryWasPassedOver),
                happenedMidTurn: false
            )
        }
        let firstTurnSwitch = try startOfTurnSwitch()
        #expect(store.noticeForSwitch(firstTurnSwitch) == .switchedToFallback(firstTurnSwitch))
        #expect(store.noticeForSwitch(try startOfTurnSwitch()) == nil)

        // The same cause met partway through a turn is the same kind of cause, and a reply that restarts is always told.
        let midTurnRestart = try #require(CompanionTurnPipeline.restartAfterFailure(
            httpError(429),
            somethingStreamedInAttempt: true,
            didActOnScreen: false,
            didRunKitCommand: false,
            didRunAToolThatChangesSomething: false,
            nextSelection: selectForTest(
                primary: fallbackTestGemini, entries: [fallbackEntry(fallbackTestClaude)], excluding: [fallbackTestGemini.id]
            )
        ))
        #expect(midTurnRestart.reason.kind == firstTurnSwitch.reason.kind)
        let midTurnSwitch = LanguageModelFallbackSwitch(
            turnPrimary: fallbackTestGemini, original: fallbackTestGemini, fallback: midTurnRestart.configuration,
            reason: midTurnRestart.reason, happenedMidTurn: true
        )
        #expect(store.noticeForSwitch(midTurnSwitch) == .switchedToFallback(midTurnSwitch))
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
                turnPrimary: failedModel(for: failure),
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
        #expect(noticeMessage(after: httpError(401)).hasSuffix(" Fix the key in Settings › Providers and keys."))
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

    // MARK: - Restarting a failed turn on the next model

    /// The turn's restart after `failure` in an attempt on Gemini, with Claude left to try.
    @MainActor
    private func restartFromGeminiToClaude(
        after failure: Error,
        somethingStreamedInAttempt: Bool = false,
        didActOnScreen: Bool = false,
        didRunKitCommand: Bool = false,
        didRunAToolThatChangesSomething: Bool = false
    ) -> LanguageModelTurnRestart? {
        CompanionTurnPipeline.restartAfterFailure(
            failure,
            somethingStreamedInAttempt: somethingStreamedInAttempt,
            didActOnScreen: didActOnScreen,
            didRunKitCommand: didRunKitCommand,
            didRunAToolThatChangesSomething: didRunAToolThatChangesSomething,
            nextSelection: selectForTest(
                primary: fallbackTestGemini, entries: [fallbackEntry(fallbackTestClaude)], excluding: [fallbackTestGemini.id]
            )
        )
    }

    @Test @MainActor func aFailureMovesTheTurnToTheNextModelOnlyWhenItMay() {
        #expect(restartFromGeminiToClaude(after: httpError(429))
            == LanguageModelTurnRestart(reason: .rateLimited, configuration: fallbackTestClaude))
        // The plan's limit, a rate limit and a refused key restart even after part of the reply streamed, while every
        // tool the turn called only read: the partial reply is kept as interrupted, and nothing was done that the next
        // model would do again.
        let afterThePlan = selectForTest(
            primary: fallbackTestPlan, entries: [fallbackEntry(fallbackTestClaude)], excluding: [fallbackTestPlan.id]
        )
        #expect(CompanionTurnPipeline.restartAfterFailure(
            ChatGPTPlanUsageError.usageLimitReached,
            somethingStreamedInAttempt: true,
            didActOnScreen: false,
            didRunKitCommand: false,
            didRunAToolThatChangesSomething: false,
            nextSelection: afterThePlan
        )?.configuration == fallbackTestClaude)
        #expect(restartFromGeminiToClaude(after: httpError(429), somethingStreamedInAttempt: true)?.reason == .rateLimited)
        #expect(restartFromGeminiToClaude(after: httpError(401), somethingStreamedInAttempt: true)?.reason == .keyRejected)
    }

    @Test @MainActor func noRestartAfterScreenStepsKitCommandsOrAStreamedOutage() {
        // Steps on the screen would be taken again from the first screenshot, and a kit command may have sent something.
        #expect(restartFromGeminiToClaude(after: httpError(429), didActOnScreen: true) == nil)
        #expect(restartFromGeminiToClaude(after: httpError(429), didRunKitCommand: true) == nil)
        // An outage partway through a reply may have cost the user something; before anything streamed it costs nothing.
        #expect(restartFromGeminiToClaude(after: LanguageModelProviderError.streamFailed("overloaded"), somethingStreamedInAttempt: true)
            == nil)
        #expect(restartFromGeminiToClaude(after: URLError(.timedOut))
            == LanguageModelTurnRestart(reason: .outage(.timedOut), configuration: fallbackTestClaude))
    }

    /// A turn's ledger after it called each of these tools, as the agent loop records them before they run.
    @MainActor
    private func ledgerAfterCalling(_ toolCalls: [(toolName: String, argumentsJSON: String)]) -> ElfTurnEffectLedger {
        let turnEffectLedger = ElfTurnEffectLedger()
        for toolCall in toolCalls {
            turnEffectLedger.recordToolCallStarting(toolName: toolCall.toolName, argumentsJSON: toolCall.argumentsJSON)
        }
        return turnEffectLedger
    }

    @Test @MainActor func aRateLimitAfterAToolRoundThatOnlyReadRestartsTheTurn() {
        let readOnlyRound = ledgerAfterCalling([
            (LookAtScreenTool.toolName, "{}"),
            (GuidanceToolDefinitions.pointToolName, #"{"x":10,"y":20,"label":"Save"}"#),
            (GuidanceToolDefinitions.annotateToolName, "{}"),
            ("list_files", "{}"),
            ("read_file", #"{"path":"files/trip.md"}"#),
            ("load_skill", #"{"name":"deploy"}"#),
            ("list_user_folder", "{}"),
            ("read_user_file", #"{"path":"notes.txt"}"#),
            ("web_search", #"{"query":"lisbon trams"}"#),
            ("fetch_page", #"{"url":"https://example.com"}"#),
            ("list_tasks", "{}"),
            ("check_task", #"{"id":"a1b2"}"#),
            (InspectPageTool.toolName, "{}"),
            // Given a kit's name, the kit tool only lists its commands.
            (KitTool.toolName, #"{"command":"linkedin"}"#),
        ])
        #expect(!readOnlyRound.didRunAToolThatChangesSomething)
        #expect(restartFromGeminiToClaude(
            after: httpError(429),
            somethingStreamedInAttempt: true,
            didRunAToolThatChangesSomething: readOnlyRound.didRunAToolThatChangesSomething
        ) == LanguageModelTurnRestart(reason: .rateLimited, configuration: fallbackTestClaude))
    }

    @Test @MainActor func aRateLimitAfterAWriteAScheduleOrRememberNeverRestartsTheTurn() {
        // The next model would word the call its own way, so the turn's checks against exact repeats wouldn't catch it:
        // the file saved again, a second schedule, a second line in user.md.
        let toolCallsThatChangeSomething: [(toolName: String, argumentsJSON: String)] = [
            ("write_file", #"{"path":"files/trip.md","content":"lisbon"}"#),
            ("write_user_file", #"{"path":"notes.txt","content":"lisbon"}"#),
            ("schedule", #"{"title":"water the plants"}"#),
            ("remember", #"{"fact":"prefers metric"}"#),
            ("forget", #"{"words":"metric"}"#),
            ("delete_file", #"{"path":"files/trip.md"}"#),
            ("rename_file", #"{"from":"files/a.md","to":"files/b.md"}"#),
            ("save_skill", #"{"name":"deploy"}"#),
            ("start_background_task", #"{"instruction":"find flights"}"#),
            ("continue_task", #"{"id":"a1b2","instruction":"and hotels"}"#),
            ("tell_task", #"{"id":"a1b2","words":"only direct flights"}"#),
            ("cancel_task", #"{"id":"a1b2"}"#),
            ("answer_task", #"{"id":"a1b2","answer":"yes"}"#),
            (HandToScreenAgentTool.toolName, #"{"subtask":"open Settings"}"#),
            (KitTool.toolName, #"{"command":"linkedin/accept-invitations"}"#),
            (SaveCommandTool.toolName, "{}"),
            (SaveScreenStepsTool.toolName, "{}"),
            (FixCommandTool.toolName, "{}"),
        ]
        for toolCall in toolCallsThatChangeSomething {
            let changingRound = ledgerAfterCalling([("read_file", #"{"path":"files/trip.md"}"#), toolCall])
            #expect(changingRound.didRunAToolThatChangesSomething, "\(toolCall.toolName)")
            #expect(restartFromGeminiToClaude(
                after: httpError(429),
                somethingStreamedInAttempt: true,
                didRunAToolThatChangesSomething: changingRound.didRunAToolThatChangesSomething
            ) == nil, "\(toolCall.toolName)")
        }
    }

    @Test @MainActor func noCauseRestartsATurnThatCalledAToolThatChangesSomething() {
        // Before anything streamed in the new attempt too: the change was made in an earlier round or attempt.
        let failuresThatRestartAReadOnlyTurn: [Error] = [
            httpError(429), httpError(401), ChatGPTPlanUsageError.usageLimitReached, URLError(.timedOut),
        ]
        for failure in failuresThatRestartAReadOnlyTurn {
            #expect(restartFromGeminiToClaude(after: failure) != nil)
            #expect(restartFromGeminiToClaude(after: failure, didRunAToolThatChangesSomething: true) == nil)
        }
    }

    @Test @MainActor func aToolNobodyListedCountsAsChanging() {
        // An allow list: a new tool, a misspelt one or one the model made up counts as changing until it's added.
        for unlistedToolName in ["make_coffee", "Read_File", "read_files", ""] {
            #expect(ElfToolsThatOnlyRead.mayChangeSomething(toolName: unlistedToolName, argumentsJSON: "{}"), "\(unlistedToolName)")
        }
        // The kit tool given nothing it can read as a kit's name counts as running a command.
        for unreadableKitArguments in ["{}", #"{"command":"  "}"#, #"{"command":7}"#, "not json"] {
            #expect(ElfToolsThatOnlyRead.mayChangeSomething(toolName: KitTool.toolName, argumentsJSON: unreadableKitArguments))
        }
        #expect(ledgerAfterCalling([("make_coffee", "{}")]).didRunAToolThatChangesSomething)
    }

    @Test @MainActor func refusalsBadRequestsAndStopsNeverRestart() {
        let failuresAnotherModelWouldOnlyMeetAgain: [Error] = [
            LanguageModelProviderError.declined(providerName: "Anthropic"), ClaudeAPIError.refused, httpError(400),
            CancellationError(), URLError(.cancelled),
        ]
        for failure in failuresAnotherModelWouldOnlyMeetAgain {
            #expect(restartFromGeminiToClaude(after: failure) == nil)
        }
    }

    @Test @MainActor func aSpendLimitMetMidTurnNeverRestartsIt() {
        // A turn is checked once, at its start, and never mid-reply: a model at its limit gives way only when one is chosen.
        #expect(restartFromGeminiToClaude(after: sampleSpendLimitReachedError()) == nil)
    }

    @Test @MainActor func whenNoModelIsLeftTheFailureStands() {
        let nothingLeft = selectForTest(
            primary: fallbackTestGemini,
            entries: [fallbackEntry(fallbackTestClaude)],
            excluding: [fallbackTestGemini.id, fallbackTestClaude.id]
        )
        #expect(nothingLeft.answering == nil)
        #expect(CompanionTurnPipeline.restartAfterFailure(
            httpError(429),
            somethingStreamedInAttempt: false,
            didActOnScreen: false,
            didRunKitCommand: false,
            didRunAToolThatChangesSomething: false,
            nextSelection: nothingLeft
        ) == nil)
    }

    /// The final review's I2: the message already went to the model that failed, so a restart into a model at its spend
    /// limit would end the turn with a stop saying nothing was sent, and hide the failure (a refused key, every turn).
    @Test @MainActor func aRestartNeverGoesToAModelAtItsSpendLimitSoTheFailureItMetStands() {
        let claudeAtItsLimit = selectForTest(
            primary: fallbackTestGemini,
            entries: [fallbackEntry(fallbackTestClaude)],
            excluding: [fallbackTestGemini.id],
            stopped: [fallbackTestClaude.id: sampleAnthropicSpendLimitReachedError()]
        )
        #expect(claudeAtItsLimit.answering == fallbackTestClaude)
        #expect(claudeAtItsLimit.answeringSpendLimitCheck == .stopped(sampleAnthropicSpendLimitReachedError()))
        let failuresThatWouldOtherwiseRestart: [Error] = [
            httpError(401), httpError(429), URLError(.timedOut), ChatGPTPlanUsageError.usageLimitReached,
        ]
        for failure in failuresThatWouldOtherwiseRestart {
            #expect(CompanionTurnPipeline.restartAfterFailure(
                failure,
                somethingStreamedInAttempt: false,
                didActOnScreen: false,
                didRunKitCommand: false,
                didRunAToolThatChangesSomething: false,
                nextSelection: claudeAtItsLimit
            ) == nil, "\(failure)")
        }
        // A model under its limit left after one at it: the restart goes there.
        let planPastClaudeAtItsLimit = selectForTest(
            primary: fallbackTestGemini,
            entries: [fallbackEntry(fallbackTestClaude), fallbackEntry(fallbackTestPlan)],
            excluding: [fallbackTestGemini.id],
            stopped: [fallbackTestClaude.id: sampleAnthropicSpendLimitReachedError()]
        )
        #expect(CompanionTurnPipeline.restartAfterFailure(
            httpError(401),
            somethingStreamedInAttempt: false,
            didActOnScreen: false,
            didRunKitCommand: false,
            didRunAToolThatChangesSomething: false,
            nextSelection: planPastClaudeAtItsLimit
        ) == LanguageModelTurnRestart(reason: .keyRejected, configuration: fallbackTestPlan))
    }

    @Test @MainActor func aStopFoundOnlyAsARestartIsAdmittedGivesBackTheFailureTheTurnMet() throws {
        // The chain found Claude under its limit, but a request landed before the restart was admitted.
        let claudeUnderItsLimit = selectForTest(
            primary: fallbackTestGemini, entries: [fallbackEntry(fallbackTestClaude)], excluding: [fallbackTestGemini.id]
        )
        do {
            _ = try CompanionTurnPipeline.admitRestart(
                claudeUnderItsLimit,
                afterFailure: httpError(401),
                notifyingCheck: { _ in .stopped(sampleAnthropicSpendLimitReachedError()) }
            )
            Issue.record("A restart into a model at its limit was admitted")
        } catch LanguageModelProviderError.httpError(let statusCode, _) {
            #expect(statusCode == 401)
        } catch {
            Issue.record("Expected the refused key, got \(error)")
        }
        // Under its limit, the restart is admitted with the one check that may tell the user (its heads-up).
        var notifiedModels: [ProviderConfiguration] = []
        #expect(try CompanionTurnPipeline.admitRestart(
            claudeUnderItsLimit,
            afterFailure: httpError(401),
            notifyingCheck: { configuration in
                notifiedModels.append(configuration)
                return .allowed
            }
        ) == fallbackTestClaude)
        #expect(notifiedModels == [fallbackTestClaude])
    }

    @Test @MainActor func atATurnsStartTheSpendLimitStopIsStillTheLastResort() {
        // Before anything was sent, every model at its limit: phase 4's stop ends the turn and names the model it stopped.
        let everyModelStopped = selectForTest(
            primary: fallbackTestGemini,
            entries: [fallbackEntry(fallbackTestClaude)],
            stopped: [
                fallbackTestGemini.id: sampleSpendLimitReachedError(),
                fallbackTestClaude.id: sampleAnthropicSpendLimitReachedError(),
            ]
        )
        do {
            _ = try SpendLimitRouting.admitTurn(everyModelStopped, notifyingCheck: { _ in .stopped(sampleSpendLimitReachedError()) })
            Issue.record("A turn with every model at its limit was admitted")
        } catch let spendLimitReachedError as SpendLimitReachedError {
            #expect(spendLimitReachedError.stopReason == sampleSpendLimitReachedError().stopReason)
            #expect(spendLimitReachedError.stoppedConfigurationIdentifier == fallbackTestGemini.id)
        } catch {
            Issue.record("Expected the spend-limit stop, got \(error)")
        }
    }

    /// The final review's M3: while this Mac is offline a cloud model can't be reached either, so only a model that keeps
    /// its requests off the internet is worth a restart.
    @Test @MainActor func offlineATurnRestartsOnlyOnAModelThatKeepsItsRequestsOffTheInternet() {
        func restart(
            after failure: Error,
            primary: ProviderConfiguration,
            entries: [LanguageModelFallbackEntry]
        ) -> (restart: LanguageModelTurnRestart?, nextSelection: LanguageModelSelection) {
            let leftOutConfigurationIdentifiers = CompanionTurnPipeline.configurationIdentifiersARestartLeavesOut(
                after: failure,
                configurations: fallbackTestConfigurations,
                activeCooldown: { _ in nil }
            )
            let nextSelection = selectForTest(
                primary: primary, entries: entries, excluding: leftOutConfigurationIdentifiers.union([primary.id])
            )
            let turnRestart = CompanionTurnPipeline.restartAfterFailure(
                failure,
                somethingStreamedInAttempt: false,
                didActOnScreen: false,
                didRunKitCommand: false,
                didRunAToolThatChangesSomething: false,
                nextSelection: nextSelection
            )
            return (turnRestart, nextSelection)
        }
        let claudeThenLlama = [fallbackEntry(fallbackTestClaude), fallbackEntry(fallbackTestLlamaOnThisMac)]
        // Claude comes first in the list, but it needs the internet: the model on this Mac answers.
        for offlineFailure in [URLError(.notConnectedToInternet), URLError(.networkConnectionLost)] {
            #expect(restart(after: offlineFailure, primary: fallbackTestGemini, entries: claudeThenLlama).restart
                == LanguageModelTurnRestart(reason: .outage(.offline), configuration: fallbackTestLlamaOnThisMac))
        }
        // The home server on the user's network keeps its requests off the internet too.
        #expect(restart(
            after: URLError(.notConnectedToInternet),
            primary: fallbackTestGemini,
            entries: [fallbackEntry(fallbackTestClaude), fallbackEntry(fallbackTestModelOnTheNetwork)]
        ).restart?.configuration == fallbackTestModelOnTheNetwork)
        // Any other outage still tries the list in order.
        #expect(restart(after: httpError(503), primary: fallbackTestGemini, entries: claudeThenLlama).restart?.configuration
            == fallbackTestClaude)
        // Only cloud models left: no restart, so the failure stands, and no notice asks to allow cloud fallbacks for a
        // private model when they couldn't be reached anyway.
        let onlyCloudLeft = restart(
            after: URLError(.networkConnectionLost),
            primary: fallbackTestModelOnTheNetwork,
            entries: [fallbackEntry(fallbackTestClaude), fallbackEntry(fallbackTestOllamaCloudModel, allowsCloud: true)]
        )
        #expect(onlyCloudLeft.restart == nil)
        #expect(onlyCloudLeft.nextSelection.answering == nil)
        #expect(!onlyCloudLeft.nextSelection.cloudFallbacksWereHeldBack)
    }

    /// The final review's M4: a problem with the ChatGPT plan cools every plan model (one plan, one sign-in), so a
    /// restart never asks another plan model, as the screen agent's rerun never takes a cooling model.
    @Test @MainActor func aTurnRestartNeverTakesAChatGPTPlanModelCoolingAfterThePlanFailed() {
        let failedAt = Date(timeIntervalSince1970: 1_000_000)
        func cooldowns(afterFailing failedConfiguration: ProviderConfiguration, with reason: LanguageModelFallbackReason)
            -> [UUID: LanguageModelCooldown] {
            var cooldownBook = LanguageModelCooldownBook()
            cooldownBook.record(
                reason, forFailedConfiguration: failedConfiguration, amongConfigurations: fallbackTestConfigurations, now: failedAt
            )
            var activeCooldownsByConfigurationIdentifier: [UUID: LanguageModelCooldown] = [:]
            for configuration in fallbackTestConfigurations {
                activeCooldownsByConfigurationIdentifier[configuration.id] = cooldownBook.activeCooldown(
                    forConfigurationIdentifier: configuration.id, now: failedAt
                )
            }
            return activeCooldownsByConfigurationIdentifier
        }
        func nextModel(
            after failure: Error,
            primary: ProviderConfiguration,
            entries: [LanguageModelFallbackEntry],
            cooling: [UUID: LanguageModelCooldown]
        ) -> ProviderConfiguration? {
            let leftOutConfigurationIdentifiers = CompanionTurnPipeline.configurationIdentifiersARestartLeavesOut(
                after: failure,
                configurations: fallbackTestConfigurations,
                activeCooldown: { configuration in cooling[configuration.id] }
            )
            return CompanionTurnPipeline.restartAfterFailure(
                failure,
                somethingStreamedInAttempt: false,
                didActOnScreen: false,
                didRunKitCommand: false,
                didRunAToolThatChangesSomething: false,
                nextSelection: selectForTest(
                    primary: primary,
                    entries: entries,
                    excluding: leftOutConfigurationIdentifiers.union([primary.id]),
                    cooling: cooling
                )
            )?.configuration
        }

        for planFailure in [ChatGPTPlanUsageError.usageLimitReached, .credentialRejected, .usageTemporarilyUnavailable] {
            let coolingAfterThePlanFailed = cooldowns(afterFailing: fallbackTestPlan, with: .chatGPTPlanUnavailable(planFailure))
            #expect(coolingAfterThePlanFailed[fallbackTestSecondPlanModel.id] != nil)
            // The chain alone would ask the cooling plan model last, when it's the only one left.
            #expect(selectForTest(
                primary: fallbackTestPlan,
                entries: [fallbackEntry(fallbackTestSecondPlanModel)],
                excluding: [fallbackTestPlan.id],
                cooling: coolingAfterThePlanFailed
            ).answering == fallbackTestSecondPlanModel)
            // A restart leaves it out: the plan's own failure stands…
            #expect(nextModel(
                after: planFailure,
                primary: fallbackTestPlan,
                entries: [fallbackEntry(fallbackTestSecondPlanModel)],
                cooling: coolingAfterThePlanFailed
            ) == nil, "\(planFailure)")
            // …or the next model that isn't on the plan answers.
            #expect(nextModel(
                after: planFailure,
                primary: fallbackTestPlan,
                entries: [fallbackEntry(fallbackTestSecondPlanModel), fallbackEntry(fallbackTestGemini)],
                cooling: coolingAfterThePlanFailed
            ) == fallbackTestGemini, "\(planFailure)")
        }
        // The plan cooling from an earlier turn isn't asked when another model's failure restarts a turn either.
        let planCooling = cooldowns(afterFailing: fallbackTestPlan, with: .chatGPTPlanUnavailable(.usageLimitReached))
        #expect(nextModel(
            after: httpError(429), primary: fallbackTestClaude, entries: [fallbackEntry(fallbackTestPlan)], cooling: planCooling
        ) == nil)
        // A model cooling for its own reason (too many requests minutes ago) is still tried last, as at a turn's start.
        let geminiCooling = cooldowns(afterFailing: fallbackTestGemini, with: .rateLimited)
        #expect(nextModel(
            after: httpError(503), primary: fallbackTestClaude, entries: [fallbackEntry(fallbackTestGemini)], cooling: geminiCooling
        ) == fallbackTestGemini)
    }

    @Test @MainActor func eachModelIsTriedAtMostOncePerTurnAndStreamingIsCountedPerAttempt() {
        let attempts = CompanionTurnPipeline.TurnAttempts()
        attempts.start(on: fallbackTestGemini)
        #expect(!attempts.somethingStreamedInCurrentAttempt)
        attempts.noteOutput()
        #expect(attempts.somethingStreamedInCurrentAttempt)
        attempts.start(on: fallbackTestClaude)
        #expect(!attempts.somethingStreamedInCurrentAttempt)
        #expect(attempts.triedConfigurationIdentifiers == [fallbackTestGemini.id, fallbackTestClaude.id])
    }

    @Test @MainActor func aTurnThatKeepsFailingTriesTheModelAndEachFallbackOnceAndThenStops() {
        let fallbackEntries = [
            fallbackEntry(fallbackTestClaude), fallbackEntry(fallbackTestPlan), fallbackEntry(fallbackTestModelOnTheNetwork),
        ]
        let attempts = CompanionTurnPipeline.TurnAttempts()
        var modelsTriedInOrder: [ProviderConfiguration] = []
        var nextModel: ProviderConfiguration? = fallbackTestGemini
        while let modelForThisAttempt = nextModel, modelsTriedInOrder.count <= fallbackEntries.count + 1 {
            attempts.start(on: modelForThisAttempt)
            modelsTriedInOrder.append(modelForThisAttempt)
            nextModel = CompanionTurnPipeline.restartAfterFailure(
                httpError(503),
                somethingStreamedInAttempt: attempts.somethingStreamedInCurrentAttempt,
                didActOnScreen: false,
                didRunKitCommand: false,
                didRunAToolThatChangesSomething: false,
                nextSelection: selectForTest(
                    primary: fallbackTestGemini, entries: fallbackEntries, excluding: attempts.triedConfigurationIdentifiers
                )
            )?.configuration
        }
        #expect(modelsTriedInOrder == [fallbackTestGemini, fallbackTestClaude, fallbackTestPlan, fallbackTestModelOnTheNetwork])
        #expect(nextModel == nil)
    }

    @Test @MainActor func aTextOnlyFallbackIsToldItCantSeeTheScreen() {
        #expect(CompanionTurnPipeline.fallbackCannotSeeTheScreen(primary: fallbackTestClaude, answering: fallbackTestLlamaOnThisMac))
        // The user's own model couldn't see it either, the fallback sees it, or the user's own model answers.
        #expect(!CompanionTurnPipeline.fallbackCannotSeeTheScreen(
            primary: fallbackTestLlamaOnThisMac, answering: fallbackTestModelOnTheNetwork
        ))
        #expect(!CompanionTurnPipeline.fallbackCannotSeeTheScreen(primary: fallbackTestClaude, answering: fallbackTestGemini))
        #expect(!CompanionTurnPipeline.fallbackCannotSeeTheScreen(primary: fallbackTestClaude, answering: fallbackTestClaude))

        let textOnlyFallbackSentence = "You're answering in place of the user's usual model and can't see their screen in this turn."
            + " If they ask about it, say you can't see it right now."
        for guidanceEncoding in [CompanionPromptBuilder.GuidanceEncoding.nativeTools, .textTags] {
            let textOnlyFallbackPrompt = CompanionPromptBuilder.systemPrompt(
                coordinateConvention: .imagePixels,
                guidanceEncoding: guidanceEncoding,
                handsScreenWorkToScreenAgent: false,
                answeringWithoutTheScreenOnAFallback: true
            )
            #expect(textOnlyFallbackPrompt.contains("can't see their screen in this turn"))
            #expect(textOnlyFallbackPrompt.hasSuffix(textOnlyFallbackSentence))
            #expect(!CompanionPromptBuilder.systemPrompt(
                coordinateConvention: .imagePixels,
                guidanceEncoding: guidanceEncoding,
                handsScreenWorkToScreenAgent: false
            ).contains("can't see their screen in this turn"))
        }
    }

    @Test func spokenErrorForTheUsageLimitPointsToChatGPTSettings() {
        let utterance = CompanionManager.spokenErrorUtterance(for: ChatGPTPlanUsageError.usageLimitReached)
        #expect(utterance.localizedCaseInsensitiveContains("usage limit"))
        #expect(utterance.localizedCaseInsensitiveContains("ChatGPT"))
        #expect(CompanionManager.spokenErrorUtterance(for: LanguageModelProviderError.streamFailed("x")).contains("Check your connection"))
    }

    @Test func spokenErrorsSayWhatHappenedWithoutApologising() {
        #expect(CompanionManager.spokenErrorUtterance(for: ClaudeAPIError.refused) == "The model declined that request.")
        #expect(CompanionManager.spokenErrorUtterance(for: LanguageModelProviderError.streamFailed("x"))
            == "I couldn't get a response. Check your connection or model settings and try again.")
    }

    @Test func modelErrorsThePersonReadsSayWhatToDoNext() {
        #expect(LanguageModelProviderError.invalidResponse.errorDescription
            == "The model's answer couldn't be read. Try again, or choose another model in Settings.")
        #expect(LanguageModelProviderError.declined(providerName: "Gemini").errorDescription
            == "Gemini declined this request. Ask in different words, or choose another model.")
        #expect(ClaudeAPIError.refused.errorDescription == "Claude declined this request. Ask in different words, or choose another model.")
        #expect(LanguageModelProviderError.streamFailed("overloaded").errorDescription
            == "The model's reply was interrupted (overloaded). Try again.")
        #expect(ChatGPTPlanUsageError.planUsageNotEnabled.errorDescription
            == "We aren't allowed to use your ChatGPT plan yet. Continue with ChatGPT again in Settings, under Models, to allow it.")
        #expect(ChatGPTPlanUsageError.usageTemporarilyUnavailable.errorDescription
            == "ChatGPT couldn't check your plan's usage right now. Try again in a moment.")
    }

    /// An Elf (a model) hears a model failure in the words it always had: "we" would mean nothing to it.
    @Test func anElfIsToldOfAModelFailureInItsOwnWords() {
        #expect(LanguageModelFailureWordingForElfs.description(of: ChatGPTPlanUsageError.planUsageNotEnabled)
            == "elfhub isn't allowed to use your ChatGPT plan yet. Continue with ChatGPT again in Settings, under Models, to allow it.")
        #expect(LanguageModelFailureWordingForElfs.description(of: ClaudeAPIError.refused) == "Claude declined this request.")
        #expect(LanguageModelFailureWordingForElfs.description(of: LanguageModelProviderError.invalidResponse)
            == "The model returned an invalid response.")
        #expect(LanguageModelFailureWordingForElfs.description(of: LanguageModelProviderError.streamFailed("overloaded"))
            == "The model's reply was interrupted: overloaded")
        #expect(LanguageModelFailureWordingForElfs.description(of: URLError(.timedOut)) == URLError(.timedOut).localizedDescription)
        #expect(ElfTaskScheduler.spokenFailureReason(for: ChatGPTPlanUsageError.usageTemporarilyUnavailable)
            == "ChatGPT couldn't check your plan's usage right now. Please try again in a moment.")
    }

    /// Renewing the ChatGPT sign-in runs inside every plan request, so its failures reach an Elf too, in their earlier words.
    @Test func anElfIsToldOfAFailedSignInRenewalInItsOwnWords() {
        let wordingsForAnElf: [(ChatGPTPlanSignInError, String)] = [
            (.tokenRequestFailed(statusCode: 503), "ChatGPT sign-in failed (HTTP 503)."),
            (.codeExchangeRejected(statusCode: 400, openAIReason: nil), "ChatGPT sign-in failed (HTTP 400)."),
            (.codeExchangeRejected(statusCode: 400, openAIReason: "invalid_grant"), "ChatGPT sign-in failed (HTTP 400: invalid_grant)."),
            (.invalidTokenResponse, "ChatGPT sent an unreadable sign-in response."),
            (.discoveryFailed, "Couldn't reach ChatGPT's sign-in service."),
            (.stateMismatch, "The sign-in reply didn't match this sign-in attempt. Please try again."),
            (.accessDenied, "ChatGPT sign-in was cancelled."),
            (.authorizationFailed("denied"), "ChatGPT sign-in failed: denied"),
            (.missingAuthorizationCode, "ChatGPT sign-in didn't return a code. Please try again."),
            (.missingIssuedClientIdentifier, "ChatGPT didn't finish registering elfhub. Please try again."),
            (.unexpectedClientIdentifier, "ChatGPT returned a different app registration than expected. Please try again."),
            (.invalidIDToken("expired"), "ChatGPT's sign-in token couldn't be verified (expired)."),
            (.callbackListenerFailed, "elfhub couldn't listen for the sign-in reply on this Mac."),
            (.signInTimedOut, "ChatGPT sign-in took too long. Please try again."),
            (.differentAccount, "That's a different ChatGPT account. Sign out first to switch accounts."),
            (.signInRequired, "Sign in with ChatGPT again in Settings, under Models."),
        ]
        for (signInError, wordingForAnElf) in wordingsForAnElf {
            #expect(LanguageModelFailureWordingForElfs.description(of: signInError) == wordingForAnElf)
        }
        // The person reads the next step.
        #expect(ChatGPTPlanSignInError.tokenRequestFailed(statusCode: 503).errorDescription == "ChatGPT sign-in failed (HTTP 503). Try again.")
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
            == "Gemini didn't accept its key — answering with Claude. Fix the key in Settings › Providers and keys.")
        #expect(message(.spendLimitReached(sampleSpendLimitReachedError()), original: "OpenAI")
            == "OpenAI's monthly spend limit is reached — answering with Claude. elfhub will use OpenAI again when you raise the limit or the month ends.")
        let totalLimitReachedError = SpendLimitReachedError(stopReason: .limitReached(
            SpendLimitStanding(scope: .total, spentDollars: 10, limitDollars: 10)
        ))
        #expect(message(.spendLimitReached(totalLimitReachedError), original: "OpenAI")
            == "Your monthly spend limit is reached — answering with Claude. elfhub will use OpenAI again when you raise the limit or the month ends.")
        let unknownMonthError = SpendLimitReachedError(stopReason: .monthSpendUnknown(scope: .provider(.service(.openAI))))
        #expect(message(.spendLimitReached(unknownMonthError), original: "OpenAI")
            == "This month's usage couldn't all be read, so spend limits can't be checked — answering with Claude. Open Usage and limits to choose.")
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
        #expect(textOnlyFallbackNotice.pillText == "Gemini has had too many requests, answering with Llama (it can't see your screen).")

        // The original couldn't see it either: nothing changed for the user.
        let neitherSeesNotice = LanguageModelSwitchNotice.switchedToFallback(makeSwitch(
            original: "Gemini", fallback: "Llama", reason: .rateLimited, originalSeesScreen: false, fallbackSeesScreen: false
        ))
        #expect(!neitherSeesNotice.message.contains("screen"))
        #expect(!neitherSeesNotice.pillText.contains("screen"))
    }

    @Test @MainActor func pillLinesAreShortSentencesWithACapitalAndAFullStop() {
        func pillText(_ reason: LanguageModelFallbackReason, original: String = "Gemini", isChatGPTPlan: Bool = false) -> String {
            LanguageModelSwitchNotice.switchedToFallback(makeSwitch(
                original: original, fallback: "Claude", reason: reason, originalIsChatGPTPlan: isChatGPTPlan
            )).pillText
        }
        #expect(pillText(.chatGPTPlanUnavailable(.usageLimitReached), original: "ChatGPT plan", isChatGPTPlan: true)
            == "Your ChatGPT plan's limit is reached, answering with Claude.")
        #expect(pillText(.chatGPTPlanUnavailable(.notEligible), original: "ChatGPT plan", isChatGPTPlan: true)
            == "Your ChatGPT plan can't be used here, answering with Claude.")
        #expect(pillText(.chatGPTPlanUnavailable(.usageTemporarilyUnavailable), original: "ChatGPT plan", isChatGPTPlan: true)
            == "Your ChatGPT plan isn't available, answering with Claude.")
        #expect(pillText(.chatGPTPlanUnavailable(.credentialRejected), original: "ChatGPT plan", isChatGPTPlan: true)
            == "Your ChatGPT sign-in needs attention, answering with Claude.")
        #expect(pillText(.rateLimited) == "Gemini has had too many requests, answering with Claude.")
        #expect(pillText(.outage(.serverError)) == "Gemini isn't answering, answering with Claude.")
        #expect(pillText(.outage(.offline)) == "This Mac seems to be offline, answering with Claude.")
        #expect(pillText(.keyRejected) == "Gemini didn't accept its key, answering with Claude.")
        #expect(pillText(.spendLimitReached(sampleSpendLimitReachedError()), original: "OpenAI")
            == "OpenAI's monthly spend limit is reached, answering with Claude.")
        #expect(pillText(.notReady) == "Gemini isn't set up, answering with Claude.")
        // The total's reason starts with "your": the pill's sentence starts with a capital.
        let totalLimitReachedError = SpendLimitReachedError(stopReason: .limitReached(
            SpendLimitStanding(scope: .total, spentDollars: 12, limitDollars: 10)))
        #expect(pillText(.spendLimitReached(totalLimitReachedError), original: "OpenAI")
            == "Your monthly spend limit is reached, answering with Claude.")
        #expect(LanguageModelSwitchNotice.returnedToOriginal(modelName: "Gemini", isChatGPTPlan: false).pillText == "Back on Gemini.")
        #expect(LanguageModelSwitchNotice.returnedToOriginal(modelName: "ChatGPT plan", isChatGPTPlan: true).pillText
            == "Back on your ChatGPT plan.")
        #expect(LanguageModelSwitchNotice.cloudFallbacksNotAllowed(originalModelName: "Ollama").pillText
            == "Ollama can't answer, and cloud fallbacks aren't allowed for it.")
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
        #expect(unknownMonthNotice.actionTitle == "Open Usage and limits")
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
            turnPrimary: fallbackTestPlan,
            original: fallbackTestPlan,
            fallback: fallbackTestLlamaOnThisMac,
            reason: .chatGPTPlanUnavailable(.usageLimitReached),
            happenedMidTurn: true
        )
        #expect(planToLlamaSwitch == LanguageModelFallbackSwitch(
            turnPrimaryConfigurationIdentifier: fallbackTestPlan.id,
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
            turnPrimary: fallbackTestGemini, original: fallbackTestGemini, fallback: fallbackTestClaude, reason: .rateLimited,
            happenedMidTurn: false
        )
        #expect(!geminiToClaudeSwitch.originalIsChatGPTPlan)
        #expect(geminiToClaudeSwitch.originalModelName == "Gemini")
        #expect(geminiToClaudeSwitch.fallbackSeesScreen)
        // A fallback that failed in turn: worded with its own name, told under the model the turn started from.
        let claudeToLlamaSwitch = LanguageModelFallbackSwitch(
            turnPrimary: fallbackTestGemini, original: fallbackTestClaude, fallback: fallbackTestLlamaOnThisMac,
            reason: .outage(.serverError), happenedMidTurn: true
        )
        #expect(claudeToLlamaSwitch.originalModelName == fallbackTestClaude.displayName)
        #expect(claudeToLlamaSwitch.turnPrimaryConfigurationIdentifier == fallbackTestGemini.id)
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

        // A fallback answering in its place says nothing and forgets nothing.
        var claudeConfiguration = fallbackTestClaude
        claudeConfiguration.id = fallbackSwitchTestIdentifier(forModelName: "Claude")
        #expect(announcements.noticeWhenTurnAnswered(
            by: claudeConfiguration, turnPrimary: geminiConfiguration, turnRestartedAfterAFailure: false
        ) == nil)
        #expect(announcements.notice(for: rateLimitedSwitch) == nil)

        #expect(announcements.noticeWhenTurnAnswered(
            by: geminiConfiguration, turnPrimary: geminiConfiguration, turnRestartedAfterAFailure: false
        ) == .returnedToOriginal(modelName: "Gemini", isChatGPTPlan: false))
        #expect(announcements.noticeWhenTurnAnswered(
            by: geminiConfiguration, turnPrimary: geminiConfiguration, turnRestartedAfterAFailure: false
        ) == nil)
        #expect(announcements.notice(for: rateLimitedSwitch) == .switchedToFallback(rateLimitedSwitch))
    }

    @Test @MainActor func aHopFromAFailedFallbackIsToldUnderTheTurnsOwnModel() {
        var announcements = LanguageModelSwitchAnnouncements()
        var geminiConfiguration = fallbackTestGemini
        geminiConfiguration.id = fallbackSwitchTestIdentifier(forModelName: "Gemini")
        var claudeConfiguration = fallbackTestClaude
        claudeConfiguration.id = fallbackSwitchTestIdentifier(forModelName: "Claude")
        // Gemini → Claude → Llama in one turn: the second hop is Claude's failure, told under Gemini.
        let secondHop = makeSwitch(
            original: "Claude", fallback: "Llama", reason: .outage(.serverError), turnPrimary: "Gemini", happenedMidTurn: true
        )
        #expect(announcements.notice(for: secondHop) == .switchedToFallback(secondHop))
        // Claude answering, even as its own turn's model, isn't a return from that hop…
        #expect(announcements.noticeWhenTurnAnswered(
            by: claudeConfiguration, turnPrimary: claudeConfiguration, turnRestartedAfterAFailure: false
        ) == nil)
        // …and the next turn of Gemini's starting on Llama for the same kind of cause isn't told twice.
        #expect(announcements.notice(for: makeSwitch(
            original: "Gemini", fallback: "Llama", reason: .outage(.timedOut)
        )) == nil)
        #expect(announcements.noticeWhenTurnAnswered(
            by: geminiConfiguration, turnPrimary: geminiConfiguration, turnRestartedAfterAFailure: false
        ) == .returnedToOriginal(modelName: "Gemini", isChatGPTPlan: false))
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
            turnPrimary: fallbackTestPlan, original: fallbackTestPlan, fallback: fallbackTestClaude,
            reason: .chatGPTPlanUnavailable(.usageLimitReached), happenedMidTurn: false
        ))
        let returnedNotice = announcements.noticeWhenTurnAnswered(
            by: fallbackTestPlan, turnPrimary: fallbackTestPlan, turnRestartedAfterAFailure: false
        )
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
        #expect(announcements.noticeWhenTurnAnswered(
            by: geminiConfiguration, turnPrimary: geminiConfiguration, turnRestartedAfterAFailure: false
        ) == nil)
    }

    @Test @MainActor func cloudFallbacksHeldBackAreToldOncePerModel() {
        var announcements = LanguageModelSwitchAnnouncements()
        #expect(announcements.noticeWhenOnlyCloudFallbacksWereLeft(turnPrimary: fallbackTestLlamaOnThisMac)
            == .cloudFallbacksNotAllowed(originalModelName: "Ollama"))
        #expect(announcements.noticeWhenOnlyCloudFallbacksWereLeft(turnPrimary: fallbackTestLlamaOnThisMac) == nil)
        #expect(announcements.noticeWhenOnlyCloudFallbacksWereLeft(turnPrimary: fallbackTestModelOnTheNetwork)
            == .cloudFallbacksNotAllowed(originalModelName: "Home server"))
        // A fallback answering for it isn't it answering: the notice isn't owed again yet.
        #expect(announcements.noticeWhenTurnAnswered(
            by: fallbackTestModelOnTheNetwork, turnPrimary: fallbackTestLlamaOnThisMac, turnRestartedAfterAFailure: false
        ) == nil)
        #expect(announcements.noticeWhenOnlyCloudFallbacksWereLeft(turnPrimary: fallbackTestLlamaOnThisMac) == nil)
        // It never moved off its model, so there is nothing to be back on.
        #expect(announcements.noticeWhenTurnAnswered(
            by: fallbackTestLlamaOnThisMac, turnPrimary: fallbackTestLlamaOnThisMac, turnRestartedAfterAFailure: false
        ) == nil)
        #expect(announcements.noticeWhenOnlyCloudFallbacksWereLeft(turnPrimary: fallbackTestLlamaOnThisMac)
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
