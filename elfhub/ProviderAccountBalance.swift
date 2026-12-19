//
//  ProviderAccountBalance.swift
//  elfhub
//
//  What's left on the user's accounts, for the providers whose API tells
//  you with an ordinary key: OpenRouter (the key's credit limit and spend,
//  `GET /api/v1/key`), DeepSeek (the account balance, `GET /user/balance`)
//  and ElevenLabs (characters left this period, `GET /v1/user/subscription`).
//  Anthropic, OpenAI and Gemini only show balances on their own sites (their
//  usage APIs need an admin key), and OpenRouter's account credits need a
//  management key, so those aren't asked.
//
//  Checked only when the user presses Check in Settings › Providers and keys, never in
//  the background, and never from the unit-test host (keys live in the
//  Keychain every build shares).
//

import Combine
import Foundation

/// A provider whose API reports what's left on the account.
enum ProviderAccountBalanceService: String, CaseIterable, Equatable {
    case openRouter
    case deepSeek
    case elevenLabs

    var displayName: String {
        switch self {
        case .openRouter: return "OpenRouter"
        case .deepSeek: return "DeepSeek"
        case .elevenLabs: return "ElevenLabs"
        }
    }

    /// Where the user adds credits or changes plan, opened in their browser.
    var billingPageURL: URL {
        switch self {
        case .openRouter: return URL(string: "https://openrouter.ai/settings/credits")!
        case .deepSeek: return URL(string: "https://platform.deepseek.com/top_up")!
        case .elevenLabs: return URL(string: "https://elevenlabs.io/app/subscription")!
        }
    }

    var billingPageTitle: String {
        switch self {
        case .openRouter, .deepSeek:
            return String(localized: "Add credits", comment: "Settings: link to the provider's page for adding credits.")
        case .elevenLabs:
            return String(localized: "Manage plan", comment: "Settings: link to ElevenLabs' subscription page.")
        }
    }

    /// The service a saved key's balance can be read from.
    static func service(for provider: ServiceAccountProvider) -> ProviderAccountBalanceService? {
        switch provider {
        case .openRouter: return .openRouter
        case .deepSeek: return .deepSeek
        case .elevenLabs: return .elevenLabs
        default: return nil
        }
    }

    /// The service a language model's balance can be read from: by its
    /// preset, or by its address for a custom endpoint pointed at one.
    static func service(forLanguageModel configuration: ProviderConfiguration) -> ProviderAccountBalanceService? {
        switch configuration.presetIdentifier {
        case "openrouter": return .openRouter
        case "deepseek": return .deepSeek
        default: break
        }
        guard configuration.kind == .openAICompatible,
              let host = URL(string: configuration.baseURL)?.host?.lowercased() else {
            return nil
        }
        if host == "openrouter.ai" { return .openRouter }
        if host == "api.deepseek.com" { return .deepSeek }
        return nil
    }

    func balanceRequest(apiKey: String) -> URLRequest {
        let balanceURL: URL
        switch self {
        case .openRouter: balanceURL = URL(string: "https://openrouter.ai/api/v1/key")!
        case .deepSeek: balanceURL = URL(string: "https://api.deepseek.com/user/balance")!
        case .elevenLabs: balanceURL = URL(string: "https://api.elevenlabs.io/v1/user/subscription")!
        }
        var request = URLRequest(url: balanceURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        switch self {
        case .openRouter, .deepSeek:
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        case .elevenLabs:
            request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        }
        return request
    }

    /// Reads the provider's answer into the lines Settings shows.
    func balance(fromResponseData responseData: Data) throws -> ProviderAccountBalance {
        switch self {
        case .openRouter: return try ProviderAccountBalanceParsing.openRouterKeyBalance(from: responseData)
        case .deepSeek: return try ProviderAccountBalanceParsing.deepSeekBalance(from: responseData)
        case .elevenLabs: return try ProviderAccountBalanceParsing.elevenLabsSubscriptionBalance(from: responseData)
        }
    }

    /// As above, reading the answer's body too: ElevenLabs answers a key that
    /// is real but lacks `user_read` with 401 and `missing_permissions`.
    func explanation(forFailedStatusCode statusCode: Int, responseData: Data) -> String {
        if self == .elevenLabs, statusCode == 401,
           ProviderAccountBalanceParsing.elevenLabsAnswerSaysPermissionIsMissing(responseData) {
            return explanation(forFailedStatusCode: 403)
        }
        return explanation(forFailedStatusCode: statusCode)
    }

    /// What to say when the provider answered with an error status.
    func explanation(forFailedStatusCode statusCode: Int) -> String {
        switch statusCode {
        case 401:
            return String(localized: "\(displayName) didn't accept the key.", comment: "Check balance: provider refused the key.")
        case 403:
            if self == .elevenLabs {
                return String(
                    localized: "This key can't read your plan. On ElevenLabs, give the key the “User: read” permission.",
                    comment: "Check balance: the ElevenLabs key lacks the User read permission."
                )
            }
            return String(localized: "This key isn't allowed to read the balance.", comment: "Check balance: key lacks permission.")
        case 429:
            return String(localized: "\(displayName) is busy. Try again in a minute.", comment: "Check balance: provider rate limit.")
        case 500...599:
            // The service's own trouble: asking again later is what helps.
            return String(
                localized: "Couldn't check (\(displayName) answered \(statusCode)). Try again later.",
                comment: "Check balance: the provider had a server error; the number is the HTTP status."
            )
        default:
            return String(
                localized: "Couldn't check (\(displayName) answered \(statusCode)).",
                comment: "Check balance: the provider answered an error; the number is the HTTP status."
            )
        }
    }
}

/// What's left on one account, as Settings shows it.
struct ProviderAccountBalance: Equatable {
    /// "$9.50 left", "¥110.00 left", "82,769 characters left".
    let headline: String
    /// "of $10.00 on this key · resets monthly", "spent $0.50 this month".
    let detail: String?
    /// 0…1 of the limit still left, when there is a limit (draws a meter).
    let fractionLeft: Double?
    /// Little or nothing left, so the headline shows in the warning color.
    let isRunningLow: Bool
}

enum ProviderAccountBalanceError: LocalizedError, Equatable {
    case unreadableResponse(serviceName: String)

    var errorDescription: String? {
        switch self {
        case .unreadableResponse(let serviceName):
            return String(
                localized: "\(serviceName)'s answer couldn't be read. Check your connection and try again.",
                comment: "Check balance: the provider's answer couldn't be parsed."
            )
        }
    }
}

/// Pure reading of each provider's answer.
enum ProviderAccountBalanceParsing {
    /// Under a tenth of the limit left counts as running low.
    static let runningLowFraction = 0.1

    /// ElevenLabs' `{"detail": {"status": "missing_permissions", ...}}`.
    static func elevenLabsAnswerSaysPermissionIsMissing(_ responseData: Data) -> Bool {
        guard let answer = (try? JSONSerialization.jsonObject(with: responseData)) as? [String: Any],
              let detail = answer["detail"] as? [String: Any] else { return false }
        return (detail["status"] as? String) == "missing_permissions"
    }

    // MARK: OpenRouter

    private struct OpenRouterKeyResponse: Decodable {
        struct KeyData: Decodable {
            let limit: Double?
            let limitRemaining: Double?
            let limitReset: String?
            let usage: Double?
            let usageMonthly: Double?
            let isFreeTier: Bool?

            enum CodingKeys: String, CodingKey {
                case limit
                case limitRemaining = "limit_remaining"
                case limitReset = "limit_reset"
                case usage
                case usageMonthly = "usage_monthly"
                case isFreeTier = "is_free_tier"
            }
        }

        let data: KeyData
    }

    static func openRouterKeyBalance(from responseData: Data) throws -> ProviderAccountBalance {
        guard let keyResponse = try? JSONDecoder().decode(OpenRouterKeyResponse.self, from: responseData) else {
            throw ProviderAccountBalanceError.unreadableResponse(serviceName: "OpenRouter")
        }
        let keyData = keyResponse.data
        var detailParts: [String] = []

        if let creditLimit = keyData.limit, let limitRemaining = keyData.limitRemaining, creditLimit > 0 {
            let remainingNeverNegative = max(0, limitRemaining)
            let creditLimitText = LanguageModelUsageFormatting.dollars(creditLimit)
            let limitPart: String
            if let limitReset = keyData.limitReset, !limitReset.isEmpty {
                limitPart = String(
                    localized: "of \(creditLimitText) on this key · resets \(limitReset)",
                    comment: "OpenRouter balance detail: the key's credit limit and how often it resets."
                )
            } else {
                limitPart = String(localized: "of \(creditLimitText) on this key", comment: "OpenRouter balance: key's limit.")
            }
            detailParts.append(limitPart)
            if keyData.isFreeTier == true {
                detailParts.append(String(localized: "free tier", comment: "OpenRouter balance detail: the key is on the free tier."))
            }
            let fractionLeft = min(1, remainingNeverNegative / creditLimit)
            return ProviderAccountBalance(
                headline: String(
                    localized: "\(LanguageModelUsageFormatting.dollars(remainingNeverNegative)) left",
                    comment: "OpenRouter balance headline: dollars left on the key."
                ),
                detail: detailParts.joined(separator: " · "),
                fractionLeft: fractionLeft,
                isRunningLow: fractionLeft < runningLowFraction
            )
        }

        // No limit on the key: the account's credits decide, and OpenRouter
        // only shows those to a management key — so say what was spent.
        if let usageMonthly = keyData.usageMonthly {
            detailParts.append(String(
                localized: "spent \(LanguageModelUsageFormatting.dollars(usageMonthly)) this month",
                comment: "OpenRouter balance detail: dollars spent this month."
            ))
        }
        if let usage = keyData.usage {
            detailParts.append(String(
                localized: "\(LanguageModelUsageFormatting.dollars(usage)) in all",
                comment: "OpenRouter balance detail: dollars spent in all."
            ))
        }
        if keyData.isFreeTier == true {
            detailParts.append(String(localized: "free tier", comment: "OpenRouter balance detail: the key is on the free tier."))
        }
        return ProviderAccountBalance(
            headline: String(localized: "No limit on this key", comment: "OpenRouter balance headline when the key has no limit."),
            detail: detailParts.isEmpty ? nil : detailParts.joined(separator: " · "),
            fractionLeft: nil,
            isRunningLow: false
        )
    }

    // MARK: DeepSeek

    private struct DeepSeekBalanceResponse: Decodable {
        struct BalanceInfo: Decodable {
            let currency: String
            let totalBalance: String
            let grantedBalance: String?
            let toppedUpBalance: String?

            enum CodingKeys: String, CodingKey {
                case currency
                case totalBalance = "total_balance"
                case grantedBalance = "granted_balance"
                case toppedUpBalance = "topped_up_balance"
            }
        }

        let isAvailable: Bool
        let balanceInfos: [BalanceInfo]

        enum CodingKeys: String, CodingKey {
            case isAvailable = "is_available"
            case balanceInfos = "balance_infos"
        }
    }

    static func deepSeekBalance(from responseData: Data) throws -> ProviderAccountBalance {
        guard let balanceResponse = try? JSONDecoder().decode(DeepSeekBalanceResponse.self, from: responseData) else {
            throw ProviderAccountBalanceError.unreadableResponse(serviceName: "DeepSeek")
        }
        guard !balanceResponse.balanceInfos.isEmpty else {
            return ProviderAccountBalance(
                headline: balanceResponse.isAvailable
                    ? String(localized: "Balance available", comment: "DeepSeek balance headline without amounts.")
                    : String(localized: "No balance left", comment: "DeepSeek balance headline when nothing is left."),
                detail: nil,
                fractionLeft: nil,
                isRunningLow: !balanceResponse.isAvailable
            )
        }

        let headlineAmounts = balanceResponse.balanceInfos.map { balanceInfo in
            money(balanceInfo.totalBalance, currency: balanceInfo.currency)
        }
        var detailParts: [String] = []
        for balanceInfo in balanceResponse.balanceInfos {
            // Granted credit runs out on its own date, so it's worth saying
            // how much of the total it is.
            if let grantedBalance = balanceInfo.grantedBalance,
               let grantedAmount = Double(grantedBalance), grantedAmount > 0 {
                let grantedMoneyText = money(grantedBalance, currency: balanceInfo.currency)
                detailParts.append(String(
                    localized: "\(grantedMoneyText) of it granted",
                    comment: "DeepSeek balance detail: how much of the balance is granted credit."
                ))
            }
        }
        let joinedHeadlineAmounts = headlineAmounts.joined(separator: " + ")
        if !balanceResponse.isAvailable {
            detailParts.insert(String(localized: "not enough for requests", comment: "DeepSeek balance detail: too little left."), at: 0)
        }
        return ProviderAccountBalance(
            headline: String(
                localized: "\(joinedHeadlineAmounts) left",
                comment: "DeepSeek balance headline: the amounts left, joined with plus signs."
            ),
            detail: detailParts.isEmpty ? nil : detailParts.joined(separator: " · "),
            fractionLeft: nil,
            isRunningLow: !balanceResponse.isAvailable
        )
    }

    /// "$1.20", "¥110.00", "12.00 EUR".
    static func money(_ amountText: String, currency: String) -> String {
        guard let amount = Double(amountText) else { return "\(amountText) \(currency)" }
        let amountWithTwoDecimals = amount.formatted(.number.precision(.fractionLength(2)))
        switch currency.uppercased() {
        case "USD": return "$" + amountWithTwoDecimals
        case "CNY": return "¥" + amountWithTwoDecimals
        default: return "\(amountWithTwoDecimals) \(currency)"
        }
    }

    // MARK: ElevenLabs

    private struct ElevenLabsSubscriptionResponse: Decodable {
        let tier: String?
        let characterCount: Int
        let characterLimit: Int
        let nextCharacterCountResetUnix: Double?

        enum CodingKeys: String, CodingKey {
            case tier
            case characterCount = "character_count"
            case characterLimit = "character_limit"
            case nextCharacterCountResetUnix = "next_character_count_reset_unix"
        }
    }

    static func elevenLabsSubscriptionBalance(from responseData: Data) throws -> ProviderAccountBalance {
        guard let subscription = try? JSONDecoder().decode(ElevenLabsSubscriptionResponse.self, from: responseData) else {
            throw ProviderAccountBalanceError.unreadableResponse(serviceName: "ElevenLabs")
        }
        let charactersLeft = max(0, subscription.characterLimit - subscription.characterCount)
        var detailParts = [String(
            localized: "of \(subscription.characterLimit.formatted())",
            comment: "ElevenLabs balance detail: the plan's character limit."
        )]
        if let nextCharacterCountResetUnix = subscription.nextCharacterCountResetUnix {
            let resetDate = Date(timeIntervalSince1970: nextCharacterCountResetUnix)
            detailParts.append(String(
                localized: "resets \(resetDate.formatted(date: .abbreviated, time: .omitted))",
                comment: "ElevenLabs balance detail: when the character count resets."
            ))
        }
        if let tier = subscription.tier, !tier.isEmpty {
            let tierName = tier.replacingOccurrences(of: "_", with: " ")
            detailParts.append(String(localized: "\(tierName) plan", comment: "ElevenLabs balance detail: the plan's name."))
        }
        let fractionLeft: Double? = subscription.characterLimit > 0
            ? Double(charactersLeft) / Double(subscription.characterLimit)
            : nil
        return ProviderAccountBalance(
            headline: String(
                localized: "\(charactersLeft.formatted()) characters left",
                comment: "ElevenLabs balance headline: characters left this period."
            ),
            detail: detailParts.joined(separator: " · "),
            fractionLeft: fractionLeft,
            isRunningLow: (fractionLeft ?? 0) < runningLowFraction
        )
    }
}

/// One account to check: a service and a key, with what uses it.
struct ProviderAccountBalanceAccount: Identifiable, Equatable {
    let service: ProviderAccountBalanceService
    let apiKey: String
    /// The models or voice that use this key ("Claude Sonnet 4.5 · GPT-5").
    let usedBy: [String]

    /// Stable within a launch and never the key itself.
    var id: String { "\(service.rawValue)-\(apiKey.hashValue)" }

    static func == (left: ProviderAccountBalanceAccount, right: ProviderAccountBalanceAccount) -> Bool {
        left.service == right.service && left.apiKey == right.apiKey && left.usedBy == right.usedBy
    }
}

/// Something set up with a key that might have a balance to read.
struct ProviderAccountBalanceCandidate: Equatable {
    let service: ProviderAccountBalanceService
    let apiKey: String?
    let usedByName: String
}

enum ProviderAccountBalanceAccounts {
    /// The accounts to check: one per service and key (two models on the
    /// same OpenRouter key are one account), in the order first set up.
    static func accounts(from candidates: [ProviderAccountBalanceCandidate]) -> [ProviderAccountBalanceAccount] {
        var accounts: [ProviderAccountBalanceAccount] = []
        for candidate in candidates {
            guard let apiKey = candidate.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else {
                continue
            }
            if let existingIndex = accounts.firstIndex(where: { $0.service == candidate.service && $0.apiKey == apiKey }) {
                let existingAccount = accounts[existingIndex]
                guard !existingAccount.usedBy.contains(candidate.usedByName) else { continue }
                accounts[existingIndex] = ProviderAccountBalanceAccount(
                    service: existingAccount.service,
                    apiKey: existingAccount.apiKey,
                    usedBy: existingAccount.usedBy + [candidate.usedByName]
                )
            } else {
                accounts.append(ProviderAccountBalanceAccount(service: candidate.service, apiKey: apiKey, usedBy: [candidate.usedByName]))
            }
        }
        return accounts
    }

    /// One balance account per saved key of a service that reports one,
    /// listing what uses it (or the key's name when nothing does yet).
    @MainActor
    static func accounts(
        serviceAccountStore: ServiceAccountStore,
        languageModelConfigurations: [ProviderConfiguration]
    ) -> [ProviderAccountBalanceAccount] {
        serviceAccountStore.accounts.compactMap { serviceAccount in
            balanceAccount(for: serviceAccount, serviceAccountStore: serviceAccountStore, languageModelConfigurations: languageModelConfigurations)
        }
    }

    @MainActor
    static func balanceAccount(
        for serviceAccount: ServiceAccount,
        serviceAccountStore: ServiceAccountStore,
        languageModelConfigurations: [ProviderConfiguration]
    ) -> ProviderAccountBalanceAccount? {
        guard let service = ProviderAccountBalanceService.service(for: serviceAccount.provider),
              let apiKey = serviceAccountStore.key(for: serviceAccount) else { return nil }
        let usages = serviceAccountStore.usages(of: serviceAccount, languageModelConfigurations: languageModelConfigurations)
        return ProviderAccountBalanceAccount(service: service, apiKey: apiKey, usedBy: usages.isEmpty ? [serviceAccount.name] : usages)
    }
}

/// Checks balances when asked and keeps the answers for this launch.
@MainActor
final class ProviderAccountBalanceChecker: ObservableObject {
    static let shared = ProviderAccountBalanceChecker()

    enum CheckState: Equatable {
        case checking
        case checked(ProviderAccountBalance)
        case failed(message: String)
    }

    @Published private(set) var checkStatesByAccountIdentifier: [String: CheckState] = [:]
    @Published private(set) var lastCheckedDate: Date?

    var isChecking: Bool {
        checkStatesByAccountIdentifier.values.contains(.checking)
    }

    func check(_ accounts: [ProviderAccountBalanceAccount]) {
        // Keys live in the Keychain every build shares, so the unit-test host
        // would otherwise call these services with the user's real keys.
        guard !CompanionManager.isRunningUnitTests else { return }
        for account in accounts {
            checkStatesByAccountIdentifier[account.id] = .checking
            Task {
                let checkState = await Self.checkState(for: account)
                checkStatesByAccountIdentifier[account.id] = checkState
                lastCheckedDate = Date()
            }
        }
    }

    private static func checkState(for account: ProviderAccountBalanceAccount) async -> CheckState {
        do {
            let (responseData, response) = try await URLSession.shared.data(for: account.service.balanceRequest(apiKey: account.apiKey))
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(statusCode) else {
                return .failed(message: account.service.explanation(forFailedStatusCode: statusCode, responseData: responseData))
            }
            return .checked(try account.service.balance(fromResponseData: responseData))
        } catch {
            return .failed(message: error.localizedDescription)
        }
    }
}
