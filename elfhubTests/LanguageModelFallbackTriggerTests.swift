import Foundation
import Testing
@testable import elfhub

@MainActor
struct LanguageModelFallbackTriggerTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func eachFailureMapsToItsTrigger() {
        #expect(LanguageModelFallbackReason.forFailure(sampleSpendLimitReachedError())
            == .spendLimitReached(sampleSpendLimitReachedError()))
        #expect(LanguageModelFallbackReason.forFailure(httpError(429)) == .rateLimited)
        for statusCode in [500, 502, 503, 504, 520, 529, 599] {
            #expect(LanguageModelFallbackReason.forFailure(httpError(statusCode)) == .outage(.serverError))
        }
        #expect(LanguageModelFallbackReason.forFailure(LanguageModelProviderError.streamFailed("overloaded"))
            == .outage(.serverError))
        #expect(LanguageModelFallbackReason.forFailure(httpError(408)) == .outage(.timedOut))
        #expect(LanguageModelFallbackReason.forFailure(URLError(.timedOut)) == .outage(.timedOut))
        for code: URLError.Code in [.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed] {
            #expect(LanguageModelFallbackReason.forFailure(URLError(code)) == .outage(.unreachable))
        }
        for code: URLError.Code in [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff] {
            #expect(LanguageModelFallbackReason.forFailure(URLError(code)) == .outage(.offline))
        }
        let planErrors: [ChatGPTPlanUsageError] = [
            .usageLimitReached, .notEligible, .usageTemporarilyUnavailable, .planUsageNotEnabled, .credentialRejected
        ]
        for planError in planErrors {
            #expect(LanguageModelFallbackReason.forFailure(planError) == .chatGPTPlanUnavailable(planError))
        }
        #expect(LanguageModelFallbackReason.forFailure(httpError(401)) == .keyRejected)
        // Any other model's 403 is its key; the ChatGPT plan's provider turns its own 403 into a plan error first.
        #expect(LanguageModelFallbackReason.forFailure(httpError(403)) == .keyRejected)
        #expect(LanguageModelFallbackReason.forFailure(
            httpError(400, body: #"{"error":{"details":[{"reason":"API_KEY_INVALID"}]}}"#)) == .keyRejected)
    }

    @Test func refusalsBadRequestsAndStopsNeverFallBack() {
        let failures: [Error] = [
            ClaudeAPIError.refused, LanguageModelProviderError.declined(providerName: "OpenAI"),
            httpError(400, body: "bad"), httpError(404), httpError(409), httpError(413), httpError(422),
            CancellationError(), URLError(.cancelled), LanguageModelProviderError.invalidResponse,
            LanguageModelProviderError.missingConfiguration(
                LanguageModelProviderError.missingAPIKeyDetail(serviceName: "Anthropic")),
            ChatGPTPlanUsageError.unsupportedCapability(parameter: "x"),
            ChatGPTPlanUsageError.requestNotAuthorized(code: "x")
        ]
        for failure in failures {
            #expect(LanguageModelFallbackReason.forFailure(failure) == nil, "\(failure)")
        }
    }

    @Test func aClaude401IsARejectedKeyNeverAPlanProblem() {
        #expect(LanguageModelFallbackReason.forFailure(httpError(401)) == .keyRejected)
    }

    @Test func anOutageMovesTheTurnOnlyBeforeAnythingStreamed() {
        #expect(LanguageModelFallbackReason.outage(.serverError).allowsRestart(afterSomethingStreamed: false))
        #expect(!LanguageModelFallbackReason.outage(.serverError).allowsRestart(afterSomethingStreamed: true))
        #expect(LanguageModelFallbackReason.chatGPTPlanUnavailable(.usageLimitReached).allowsRestart(afterSomethingStreamed: true))
        #expect(LanguageModelFallbackReason.rateLimited.allowsRestart(afterSomethingStreamed: true))
        #expect(LanguageModelFallbackReason.keyRejected.allowsRestart(afterSomethingStreamed: true))
        #expect(!LanguageModelFallbackReason.spendLimitReached(sampleSpendLimitReachedError())
            .allowsRestart(afterSomethingStreamed: false))
        #expect(!LanguageModelFallbackReason.notReady.allowsRestart(afterSomethingStreamed: false))
    }

    @Test func eachReasonHasItsNoticeKind() {
        #expect(LanguageModelFallbackReason.chatGPTPlanUnavailable(.usageLimitReached).kind == .chatGPTPlanLimit)
        #expect(LanguageModelFallbackReason.chatGPTPlanUnavailable(.notEligible).kind == .chatGPTPlanLimit)
        #expect(LanguageModelFallbackReason.chatGPTPlanUnavailable(.usageTemporarilyUnavailable).kind
            == .chatGPTPlanUnavailableForNow)
        #expect(LanguageModelFallbackReason.chatGPTPlanUnavailable(.credentialRejected).kind == .chatGPTPlanSignIn)
        #expect(LanguageModelFallbackReason.chatGPTPlanUnavailable(.planUsageNotEnabled).kind == .chatGPTPlanSignIn)
        #expect(LanguageModelFallbackReason.rateLimited.kind == .rateLimit)
        #expect(LanguageModelFallbackReason.outage(.offline).kind == .outage)
        #expect(LanguageModelFallbackReason.keyRejected.kind == .keyRejected)
        #expect(LanguageModelFallbackReason.notReady.kind == .notReady)
        #expect(LanguageModelFallbackReason.spendLimitReached(sampleSpendLimitReachedError()).kind == .spendLimit)
    }

    @Test func cooldownsLastAsLongAsTheirCause() {
        func ends(_ reason: LanguageModelFallbackReason) -> LanguageModelCooldown.Ends? {
            LanguageModelCooldownBook.cooldown(after: reason, now: now)?.ends
        }
        #expect(ends(.rateLimited) == .at(now + 300))
        #expect(ends(.outage(.serverError)) == .at(now + 300))
        #expect(ends(.outage(.offline)) == nil)
        #expect(ends(.chatGPTPlanUnavailable(.usageLimitReached)) == .at(now + 3600))
        #expect(ends(.chatGPTPlanUnavailable(.notEligible)) == .at(now + 3600))
        #expect(ends(.chatGPTPlanUnavailable(.usageTemporarilyUnavailable)) == .at(now + 300))
        #expect(ends(.chatGPTPlanUnavailable(.credentialRejected)) == .whenSetupChanges)
        #expect(ends(.chatGPTPlanUnavailable(.planUsageNotEnabled)) == .whenSetupChanges)
        #expect(ends(.keyRejected) == .whenSetupChanges)
        #expect(ends(.spendLimitReached(sampleSpendLimitReachedError())) == nil)
        #expect(ends(.notReady) == nil)
    }

    @Test func aCooldownEndsOnTimeAndTheOriginalIsTriedAgain() {
        var cooldownBook = LanguageModelCooldownBook()
        let modelIdentifier = UUID()
        cooldownBook.record(.rateLimited, forConfigurationIdentifier: modelIdentifier, now: now)
        #expect(cooldownBook.activeCooldown(forConfigurationIdentifier: modelIdentifier, now: now + 299)?.reason == .rateLimited)
        #expect(cooldownBook.activeCooldown(forConfigurationIdentifier: modelIdentifier, now: now + 300) == nil)
    }

    @Test func aNewKeyOrSignInEndsTheCooldownsItCanFix() {
        var cooldownBook = LanguageModelCooldownBook()
        let claudeIdentifier = UUID()
        let planIdentifier = UUID()
        let geminiIdentifier = UUID()
        cooldownBook.record(.keyRejected, forConfigurationIdentifier: claudeIdentifier, now: now)
        cooldownBook.record(.chatGPTPlanUnavailable(.usageLimitReached), forConfigurationIdentifier: planIdentifier, now: now)
        cooldownBook.record(.rateLimited, forConfigurationIdentifier: geminiIdentifier, now: now)

        cooldownBook.clearKeyRejectedCooldowns()
        #expect(cooldownBook.activeCooldown(forConfigurationIdentifier: claudeIdentifier, now: now + 1) == nil)
        #expect(cooldownBook.activeCooldown(forConfigurationIdentifier: planIdentifier, now: now + 1) != nil)
        #expect(cooldownBook.activeCooldown(forConfigurationIdentifier: geminiIdentifier, now: now + 1) != nil)

        cooldownBook.clearChatGPTPlanCooldowns()
        #expect(cooldownBook.activeCooldown(forConfigurationIdentifier: planIdentifier, now: now + 1) == nil)
        #expect(cooldownBook.activeCooldown(forConfigurationIdentifier: geminiIdentifier, now: now + 1) != nil)

        cooldownBook.clear(forConfigurationIdentifier: geminiIdentifier)
        #expect(cooldownBook.activeCooldown(forConfigurationIdentifier: geminiIdentifier, now: now + 1) == nil)
    }

    @Test func aChatGPTPlanProblemCoolsEveryPlanModelSinceTheyShareOneSignIn() {
        let firstPlanModel = ProviderConfiguration.chatGPTPlan(model: "gpt-first")
        let secondPlanModel = ProviderConfiguration.chatGPTPlan(model: "gpt-second")
        let claudeModel = ProviderConfiguration.directAnthropic()
        let configurations = [firstPlanModel, secondPlanModel, claudeModel]
        func activeCooldownReason(in cooldownBook: LanguageModelCooldownBook, of configuration: ProviderConfiguration, at date: Date)
            -> LanguageModelFallbackReason? {
            cooldownBook.activeCooldown(forConfigurationIdentifier: configuration.id, now: date)?.reason
        }

        // The plan's limit: an hour for every plan model, none for anything else.
        var planLimitBook = LanguageModelCooldownBook()
        planLimitBook.record(
            .chatGPTPlanUnavailable(.usageLimitReached), forFailedConfiguration: firstPlanModel, amongConfigurations: configurations, now: now
        )
        for planModel in [firstPlanModel, secondPlanModel] {
            #expect(activeCooldownReason(in: planLimitBook, of: planModel, at: now + 3_599) == .chatGPTPlanUnavailable(.usageLimitReached))
            #expect(activeCooldownReason(in: planLimitBook, of: planModel, at: now + 3_600) == nil)
        }
        #expect(activeCooldownReason(in: planLimitBook, of: claudeModel, at: now) == nil)

        // A sign-in problem: every plan model until the next sign-in.
        var signInBook = LanguageModelCooldownBook()
        signInBook.record(
            .chatGPTPlanUnavailable(.credentialRejected), forFailedConfiguration: secondPlanModel, amongConfigurations: configurations, now: now
        )
        #expect(activeCooldownReason(in: signInBook, of: firstPlanModel, at: now + 86_400) == .chatGPTPlanUnavailable(.credentialRejected))
        signInBook.clearChatGPTPlanCooldowns()
        #expect(activeCooldownReason(in: signInBook, of: firstPlanModel, at: now) == nil)
        #expect(activeCooldownReason(in: signInBook, of: secondPlanModel, at: now) == nil)

        // Any other failure stays with the model that failed: a 429 or an outage may be that model's alone.
        var rateLimitBook = LanguageModelCooldownBook()
        rateLimitBook.record(.rateLimited, forFailedConfiguration: firstPlanModel, amongConfigurations: configurations, now: now)
        #expect(activeCooldownReason(in: rateLimitBook, of: firstPlanModel, at: now) == .rateLimited)
        #expect(activeCooldownReason(in: rateLimitBook, of: secondPlanModel, at: now) == nil)

        // A model that failed but isn't among the saved ones (a test's, or one just deleted) still cools.
        var unsavedModelBook = LanguageModelCooldownBook()
        unsavedModelBook.record(
            .chatGPTPlanUnavailable(.notEligible), forFailedConfiguration: firstPlanModel, amongConfigurations: [], now: now
        )
        #expect(activeCooldownReason(in: unsavedModelBook, of: firstPlanModel, at: now) == .chatGPTPlanUnavailable(.notEligible))
    }
}
