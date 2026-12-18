import Foundation

/// How a model's service failed to answer, in the words a fallback notice uses.
enum LanguageModelOutageKind: Equatable {
    case serverError
    case timedOut
    case unreachable
    case offline
}

/// The groups the fallback notices are worded by, so the copy never switches over the reason's payload.
enum LanguageModelFallbackReasonKind: Equatable {
    case spendLimit
    case rateLimit
    case outage
    case chatGPTPlanLimit
    case chatGPTPlanUnavailableForNow
    case chatGPTPlanSignIn
    case keyRejected
    case notReady
}

/// Why a turn may be answered by a fallback model instead of the model the user chose. Refusals, bad requests and
/// stops are never a reason: another model would only be asked the same thing, or the user stopped it.
enum LanguageModelFallbackReason: Equatable {
    case spendLimitReached(SpendLimitReachedError)
    case rateLimited
    case outage(LanguageModelOutageKind)
    case chatGPTPlanUnavailable(ChatGPTPlanUsageError)
    case keyRejected
    case notReady

    /// Every 5xx, not only the common ones: proxies such as OpenRouter and Cloudflare answer outages with 520–524, and
    /// Anthropic's "overloaded" is 529.
    private static let serverErrorStatusCodes: ClosedRange<Int> = 500...599
    private static let unreachableURLErrorCodes: Set<URLError.Code> = [
        .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed
    ]
    private static let offlineURLErrorCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff
    ]

    /// The reason a failed model call should move to a fallback, or nil when it should not. It never looks at which
    /// model failed, so a Claude 401 is a rejected key and never a ChatGPT plan problem.
    static func forFailure(_ failure: Error) -> LanguageModelFallbackReason? {
        // The plan's typed errors come first: they are the only ones that carry the plan's own meaning.
        if let planUsageError = failure as? ChatGPTPlanUsageError {
            return planUsageError.switchesToFallbackModel ? .chatGPTPlanUnavailable(planUsageError) : nil
        }
        if let spendLimitReachedError = failure as? SpendLimitReachedError {
            return .spendLimitReached(spendLimitReachedError)
        }
        if let providerError = failure as? LanguageModelProviderError {
            return reason(forProviderError: providerError)
        }
        if let urlError = failure as? URLError {
            if urlError.code == .timedOut { return .outage(.timedOut) }
            if unreachableURLErrorCodes.contains(urlError.code) { return .outage(.unreachable) }
            if offlineURLErrorCodes.contains(urlError.code) { return .outage(.offline) }
        }
        return nil
    }

    private static func reason(forProviderError providerError: LanguageModelProviderError) -> LanguageModelFallbackReason? {
        switch providerError {
        case let .httpError(statusCode, body):
            if statusCode == 401 || statusCode == 403 { return .keyRejected }
            if statusCode == 429 { return .rateLimited }
            if statusCode == 408 { return .outage(.timedOut) }
            if serverErrorStatusCodes.contains(statusCode) { return .outage(.serverError) }
            // Gemini answers a bad key with a 400 that names the reason.
            if statusCode == 400 && body.contains("API_KEY_INVALID") { return .keyRejected }
            return nil
        case .streamFailed:
            return .outage(.serverError)
        case .invalidResponse, .missingConfiguration, .declined:
            return nil
        }
    }

    /// Whether the turn may start again on the next model. Once part of a reply has streamed, only a failure that
    /// can't have cost the user anything (a limit or a rejected key) is safe to restart; an outage mid-reply is not.
    /// Whatever the cause, a turn that already called a tool that may change something isn't restarted
    /// (`CompanionTurnPipeline.restartAfterFailure`).
    func allowsRestart(afterSomethingStreamed: Bool) -> Bool {
        switch self {
        case .spendLimitReached, .notReady:
            return false
        case .outage:
            return !afterSomethingStreamed
        case .rateLimited, .chatGPTPlanUnavailable, .keyRejected:
            return true
        }
    }

    var kind: LanguageModelFallbackReasonKind {
        switch self {
        case .spendLimitReached: return .spendLimit
        case .rateLimited: return .rateLimit
        case .outage: return .outage
        case .keyRejected: return .keyRejected
        case .notReady: return .notReady
        case .chatGPTPlanUnavailable(let planUsageError):
            switch planUsageError {
            case .usageLimitReached, .notEligible:
                return .chatGPTPlanLimit
            case .usageTemporarilyUnavailable:
                return .chatGPTPlanUnavailableForNow
            case .credentialRejected, .planUsageNotEnabled, .unsupportedCapability, .requestNotAuthorized:
                return .chatGPTPlanSignIn
            }
        }
    }
}

/// A model that is being skipped, and when it is tried again.
struct LanguageModelCooldown: Equatable {
    enum Ends: Equatable {
        case at(Date)
        /// Until the user changes the key or signs in again.
        case whenSetupChanges
    }

    let reason: LanguageModelFallbackReason
    let ends: Ends

    func isActive(now: Date) -> Bool {
        switch ends {
        case .at(let endDate): return now < endDate
        case .whenSetupChanges: return true
        }
    }
}

/// What the app remembers, in memory only, about models it just saw fail, so the next turn doesn't wait on them again.
struct LanguageModelCooldownBook: Equatable {
    static let outageAndRateLimitCooldownInSeconds: TimeInterval = 300
    static let chatGPTPlanLimitCooldownInSeconds: TimeInterval = 3600

    private var cooldownsByConfigurationIdentifier: [UUID: LanguageModelCooldown] = [:]

    /// The cooldown a failure earns, or nil when the next turn should simply try the model again (offline,
    /// a spend limit the user can lift, a model not set up).
    static func cooldown(after reason: LanguageModelFallbackReason, now: Date) -> LanguageModelCooldown? {
        switch reason {
        case .rateLimited:
            return LanguageModelCooldown(reason: reason, ends: .at(now + outageAndRateLimitCooldownInSeconds))
        case .outage(let outageKind):
            if outageKind == .offline { return nil }
            return LanguageModelCooldown(reason: reason, ends: .at(now + outageAndRateLimitCooldownInSeconds))
        case .chatGPTPlanUnavailable(let planUsageError):
            switch planUsageError {
            case .usageLimitReached, .notEligible:
                return LanguageModelCooldown(reason: reason, ends: .at(now + chatGPTPlanLimitCooldownInSeconds))
            case .usageTemporarilyUnavailable:
                return LanguageModelCooldown(reason: reason, ends: .at(now + outageAndRateLimitCooldownInSeconds))
            case .credentialRejected, .planUsageNotEnabled:
                return LanguageModelCooldown(reason: reason, ends: .whenSetupChanges)
            case .unsupportedCapability, .requestNotAuthorized:
                return nil
            }
        case .keyRejected:
            return LanguageModelCooldown(reason: reason, ends: .whenSetupChanges)
        case .spendLimitReached, .notReady:
            return nil
        }
    }

    mutating func record(_ reason: LanguageModelFallbackReason, forConfigurationIdentifier: UUID, now: Date) {
        guard let cooldown = Self.cooldown(after: reason, now: now) else { return }
        cooldownsByConfigurationIdentifier[forConfigurationIdentifier] = cooldown
    }

    /// Records a failure on the model that failed and, for a problem with the ChatGPT plan itself (its limit,
    /// eligibility, availability or sign-in), on every ChatGPT plan model among `configurations` too: they share one
    /// sign-in and one plan, so another plan model would only meet the same problem. Any other failure (a 429, an
    /// outage) may be that one model's alone, so it stays with it.
    mutating func record(
        _ reason: LanguageModelFallbackReason,
        forFailedConfiguration failedConfiguration: ProviderConfiguration,
        amongConfigurations configurations: [ProviderConfiguration],
        now: Date
    ) {
        record(reason, forConfigurationIdentifier: failedConfiguration.id, now: now)
        guard failedConfiguration.kind == .chatGPTPlan, case .chatGPTPlanUnavailable = reason else { return }
        for planConfiguration in configurations where planConfiguration.kind == .chatGPTPlan {
            record(reason, forConfigurationIdentifier: planConfiguration.id, now: now)
        }
    }

    func activeCooldown(forConfigurationIdentifier: UUID, now: Date) -> LanguageModelCooldown? {
        guard let cooldown = cooldownsByConfigurationIdentifier[forConfigurationIdentifier],
              cooldown.isActive(now: now) else { return nil }
        return cooldown
    }

    mutating func clear(forConfigurationIdentifier: UUID) {
        cooldownsByConfigurationIdentifier[forConfigurationIdentifier] = nil
    }

    /// A new key can fix a rejected one.
    mutating func clearKeyRejectedCooldowns() {
        cooldownsByConfigurationIdentifier = cooldownsByConfigurationIdentifier.filter { $0.value.reason != .keyRejected }
    }

    /// Signing in to ChatGPT again can fix any of the plan's problems.
    mutating func clearChatGPTPlanCooldowns() {
        cooldownsByConfigurationIdentifier = cooldownsByConfigurationIdentifier.filter {
            if case .chatGPTPlanUnavailable = $0.value.reason { return false }
            return true
        }
    }
}
