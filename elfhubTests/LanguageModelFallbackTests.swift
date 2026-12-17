//
//  LanguageModelFallbackTests.swift
//  elfhubTests
//
//  Which model answers the next turn when the ChatGPT plan is the active
//  model: the plan while it works, the user's fallback for an hour after
//  the plan hit its limit (then the plan is tried again), the fallback while
//  the plan can't be used at all, and never a fallback that isn't ready.
//  Also the ChatGPT plan configuration itself.
//

import Combine
import Foundation
import Testing
@testable import elfhub

struct LanguageModelFallbackTests {

    private let referenceDate = Date(timeIntervalSince1970: 1_790_000_000)
    private let chatGPTPlanConfiguration = ProviderConfiguration.chatGPTPlan(model: "gpt-test")
    private let claudeConfiguration = ProviderConfiguration.directAnthropic()

    private func route(
        active: ProviderConfiguration?,
        fallback: ProviderConfiguration?,
        isFallbackReady: Bool = true,
        canUseChatGPTPlan: Bool = true,
        unavailableSince: Date? = nil,
        now: Date? = nil
    ) -> ProviderConfiguration? {
        LanguageModelTurnRouting.configurationForNextTurn(
            activeConfiguration: active,
            fallbackConfiguration: fallback,
            isFallbackReady: isFallbackReady,
            canUseChatGPTPlan: canUseChatGPTPlan,
            chatGPTPlanUnavailableSince: unavailableSince,
            now: now ?? referenceDate
        )
    }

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

    @Test func thePlanFallbackStillAppliesToASideElfOnThePlan() {
        let elfActiveConfiguration = LanguageModelTurnRouting.activeConfiguration(
            mainActiveConfiguration: claudeConfiguration,
            elfPreferredConfiguration: chatGPTPlanConfiguration,
            isElfPreferredConfigurationReady: true
        )
        #expect(route(active: elfActiveConfiguration, fallback: claudeConfiguration, unavailableSince: referenceDate) == claudeConfiguration)
    }

    @Test func nonPlanModelsAlwaysAnswerThemselves() {
        #expect(route(active: claudeConfiguration, fallback: chatGPTPlanConfiguration, unavailableSince: referenceDate) == claudeConfiguration)
        #expect(route(active: nil, fallback: claudeConfiguration) == nil)
    }

    @Test func workingPlanAnswers() {
        #expect(route(active: chatGPTPlanConfiguration, fallback: claudeConfiguration) == chatGPTPlanConfiguration)
    }

    @Test func fallbackAnswersForAnHourAfterTheLimitThenThePlanIsTriedAgain() {
        let limitHitDate = referenceDate
        #expect(route(active: chatGPTPlanConfiguration, fallback: claudeConfiguration, unavailableSince: limitHitDate,
                      now: limitHitDate.addingTimeInterval(60)) == claudeConfiguration)
        #expect(route(active: chatGPTPlanConfiguration, fallback: claudeConfiguration, unavailableSince: limitHitDate,
                      now: limitHitDate.addingTimeInterval(3599)) == claudeConfiguration)
        #expect(route(active: chatGPTPlanConfiguration, fallback: claudeConfiguration, unavailableSince: limitHitDate,
                      now: limitHitDate.addingTimeInterval(3600)) == chatGPTPlanConfiguration)
    }

    @Test func fallbackAnswersWhileThePlanCannotBeUsed() {
        #expect(route(active: chatGPTPlanConfiguration, fallback: claudeConfiguration, canUseChatGPTPlan: false) == claudeConfiguration)
    }

    @Test func aFallbackThatIsNotReadyOrMissingIsNeverUsed() {
        #expect(route(active: chatGPTPlanConfiguration, fallback: claudeConfiguration, isFallbackReady: false,
                      unavailableSince: referenceDate) == chatGPTPlanConfiguration)
        #expect(route(active: chatGPTPlanConfiguration, fallback: nil, unavailableSince: referenceDate) == chatGPTPlanConfiguration)
        #expect(route(active: chatGPTPlanConfiguration, fallback: ProviderConfiguration.chatGPTPlan(model: "other"),
                      unavailableSince: referenceDate)?.model == "gpt-test")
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

    @Test func onlyTheLimitAndEligibilityPauseThePlanForAnHour() {
        #expect(CompanionTurnPipeline.chatGPTPlanPauseReason(afterFailure: ChatGPTPlanUsageError.usageLimitReached) == .usageLimitReached)
        #expect(CompanionTurnPipeline.chatGPTPlanPauseReason(afterFailure: ChatGPTPlanUsageError.notEligible) == .notEligible)
        for passingFailure in [ChatGPTPlanUsageError.usageTemporarilyUnavailable, .credentialRejected, .planUsageNotEnabled] {
            #expect(CompanionTurnPipeline.chatGPTPlanPauseReason(afterFailure: passingFailure) == nil)
        }
        #expect(CompanionTurnPipeline.chatGPTPlanPauseReason(afterFailure: CancellationError()) == nil)
    }

    @Test func spokenErrorForTheUsageLimitPointsToChatGPTSettings() {
        let utterance = CompanionManager.spokenErrorUtterance(for: ChatGPTPlanUsageError.usageLimitReached)
        #expect(utterance.localizedCaseInsensitiveContains("usage limit"))
        #expect(utterance.localizedCaseInsensitiveContains("ChatGPT"))
        #expect(CompanionManager.spokenErrorUtterance(for: LanguageModelProviderError.streamFailed("x")).contains("Check your connection"))
    }

    @Test @MainActor func aNewSignInEndsThePauseAndKeepsTheReasonUntilThen() {
        let providerConfigurationStore = ProviderConfigurationStore()
        providerConfigurationStore.recordChatGPTPlanUnavailable(reason: .notEligible)
        #expect(providerConfigurationStore.chatGPTPlanUnavailableReason == .notEligible)
        #expect(providerConfigurationStore.chatGPTPlanUnavailableSince != nil)
        ChatGPTPlanAccount.shared.signInCompletedPublisher.send()
        #expect(providerConfigurationStore.chatGPTPlanUnavailableSince == nil)
        #expect(providerConfigurationStore.chatGPTPlanUnavailableReason == nil)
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
