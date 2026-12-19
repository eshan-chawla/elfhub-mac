import Foundation

/// Which provider served a request (or a spoken word, in later tasks), so a provider's spend
/// can be added up whatever its model setups are called. It is a struct over a storage-key
/// string, not an enum, so a newer build's providers survive a downgrade (any string decodes).
struct UsageProviderIdentity: Hashable, Codable, Sendable {
    let storageKey: String

    init(storageKey: String) {
        self.storageKey = storageKey
    }

    /// Paid for by the user's ChatGPT plan.
    static let chatGPTPlan = UsageProviderIdentity(storageKey: "chatGPTPlan")
    /// Models, speech and voices running on this Mac: free.
    static let onThisMac = UsageProviderIdentity(storageKey: "onThisMac")
    /// Usage from a custom endpoint whose host can no longer be known (its setup was deleted).
    static let unidentifiedCustomEndpoint = UsageProviderIdentity(storageKey: "unidentifiedCustomEndpoint")

    private static let customHostStorageKeyPrefix = "custom:"

    /// A named service. Never called with `.customEndpoint`: that one is identified by its host.
    static func service(_ provider: ServiceAccountProvider) -> UsageProviderIdentity {
        UsageProviderIdentity(storageKey: provider.rawValue)
    }

    static func customHost(_ host: String) -> UsageProviderIdentity {
        UsageProviderIdentity(storageKey: customHostStorageKeyPrefix + host.lowercased())
    }

    /// The identity of a Providers and keys row; a custom endpoint without a host can't be told apart.
    init(serviceAccountKind: ServiceAccountKind) {
        if serviceAccountKind.provider != .customEndpoint {
            self = .service(serviceAccountKind.provider)
        } else if let customHost = serviceAccountKind.customHost, !customHost.isEmpty {
            self = .customHost(customHost)
        } else {
            self = .unidentifiedCustomEndpoint
        }
    }

    /// The Providers and keys row this identity lines up with; nil for the three specials and unknown keys.
    var serviceAccountKind: ServiceAccountKind? {
        if storageKey.hasPrefix(Self.customHostStorageKeyPrefix) {
            let host = String(storageKey.dropFirst(Self.customHostStorageKeyPrefix.count))
            return host.isEmpty ? nil : ServiceAccountKind(provider: .customEndpoint, customHost: host)
        }
        guard let provider = ServiceAccountProvider(rawValue: storageKey), provider != .customEndpoint else { return nil }
        return ServiceAccountKind(provider: provider)
    }

    /// The host of a custom endpoint's identity; nil for a service or one of the specials.
    var customHostName: String? {
        guard storageKey.hasPrefix(Self.customHostStorageKeyPrefix) else { return nil }
        let host = String(storageKey.dropFirst(Self.customHostStorageKeyPrefix.count))
        return host.isEmpty ? nil : host
    }

    /// A custom host on the user's own network: its spend can be marked free, since no one bills for it.
    var canBeMarkedFree: Bool {
        customHostName.map(FetchPageURLPolicy.isPrivateNetworkHost) ?? false
    }

    var displayName: String {
        if let serviceAccountKind {
            return serviceAccountKind.displayName
        }
        switch self {
        case .chatGPTPlan:
            return String(
                localized: "ChatGPT plan",
                comment: "Settings › Usage and limits: provider name for the ChatGPT plan."
            )
        case .onThisMac:
            return String(
                localized: "On this Mac",
                comment: "Settings › Usage and limits: provider name for models on this Mac."
            )
        case .unidentifiedCustomEndpoint:
            return String(
                localized: "Other custom endpoints",
                comment: "Settings › Usage and limits: provider name for unnamed custom servers."
            )
        default: return storageKey
        }
    }

    /// Never spend, so never counted against a limit.
    var isAlwaysFree: Bool {
        self == .chatGPTPlan || self == .onThisMac
    }

    /// The name this provider has in the price lists; nil for a custom host or a special, which have none.
    var priceListProviderName: String? {
        guard let provider = serviceAccountKind?.provider, provider != .customEndpoint else { return nil }
        return provider.priceListName
    }

    /// Which provider a language model setup is served by. Order matters: the ChatGPT plan and
    /// this Mac come first because `ServiceAccountKind.forLanguageModel` returns nil for them.
    static func forLanguageModel(_ configuration: ProviderConfiguration) -> UsageProviderIdentity {
        if configuration.kind == .chatGPTPlan {
            return .chatGPTPlan
        }
        if configuration.kind == .openAICompatible,
           LanguageModelPricing.runsOnThisMac(presetIdentifier: configuration.presetIdentifier, baseURL: configuration.baseURL) {
            return .onThisMac
        }
        if let serviceAccountKind = ServiceAccountKind.forLanguageModel(configuration) ?? ServiceAccountKind.forBaseURL(configuration.baseURL) {
            return UsageProviderIdentity(serviceAccountKind: serviceAccountKind)
        }
        return .unidentifiedCustomEndpoint
    }

    /// Which provider serves a speech-to-text or voice address: this Mac for a local server, else the
    /// named service or the address's host (so "HTTPS://API.OpenAI.com/v1/" and a path both group by host).
    /// Nil for text that isn't an address.
    static func forSpeechEndpoint(baseURL: String) -> UsageProviderIdentity? {
        let trimmedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if LocalModelServerPreset.isLocalBaseURL(trimmedBaseURL) {
            return .onThisMac
        }
        guard let serviceAccountKind = ServiceAccountKind.forBaseURL(trimmedBaseURL) else { return nil }
        return UsageProviderIdentity(serviceAccountKind: serviceAccountKind)
    }

    // MARK: Codable (one JSON string)

    init(from decoder: Decoder) throws {
        storageKey = try decoder.singleValueContainer().decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(storageKey)
    }
}

extension ServiceAccountProvider {
    /// The provider's name in `LanguageModelPrices.json` and the other price lists.
    var priceListName: String {
        rawValue.lowercased()
    }
}

/// Keys that say which model of which provider, so two custom hosts serving the same model id keep separate prices.
enum UsageModelKey {
    static func languageModel(providerIdentity: UsageProviderIdentity, modelIdentifier: String) -> String {
        providerIdentity.storageKey + "|" + PriceListModelMatching.normalizedModelIdentifier(modelIdentifier)
    }

    /// "speechToText|openAI|gpt-transcribe": the layer is part of the key because one provider's
    /// speech-to-text and voice are priced in different units.
    static func speech(layer: SpeechUsageLayer, providerIdentity: UsageProviderIdentity, modelIdentifier: String) -> String {
        layer.rawValue + "|" + providerIdentity.storageKey + "|" + PriceListModelMatching.normalizedModelIdentifier(modelIdentifier)
    }
}

/// One day's spend on one model of one provider, from either ledger, in the shape spend limits add up.
struct UsageSpendItem: Equatable {
    /// The local day, "yyyy-MM-dd".
    var day: String
    var providerIdentity: UsageProviderIdentity
    var modelKey: String
    /// Nil when no price is known (and the user set none), so it can't be added.
    var costInDollars: Double?
}

enum UsageSpendTotals {
    /// Each provider's dollars over the days asked (inclusive; day strings compare in date order).
    /// An unpriced item adds nothing, and a provider with only unpriced items is left out.
    static func dollarsByProvider(
        _ items: [UsageSpendItem],
        fromDay firstDay: String,
        throughDay lastDay: String
    ) -> [UsageProviderIdentity: Double] {
        var dollarsByProvider: [UsageProviderIdentity: Double] = [:]
        for item in items where item.day >= firstDay && item.day <= lastDay {
            guard let costInDollars = item.costInDollars else { continue }
            dollarsByProvider[item.providerIdentity, default: 0] += costInDollars
        }
        return dollarsByProvider
    }

    /// Every provider's dollars together, added in storage-key order. A dictionary's own order differs from one instance to
    /// the next, and a sum of doubles depends on its order, so the gate and the Usage page add the same way and get the
    /// same total to the last bit.
    static func totalDollars(of dollarsByProvider: [UsageProviderIdentity: Double]) -> Double {
        dollarsByProvider
            .sorted { firstEntry, secondEntry in firstEntry.key.storageKey < secondEntry.key.storageKey }
            .reduce(0) { runningTotal, providerEntry in runningTotal + providerEntry.value }
    }
}

/// How a model id is matched to a price list entry.
enum PriceListModelMatching {
    /// Lowercased, without Gemini's "models/" in front.
    static func normalizedModelIdentifier(_ model: String) -> String {
        var normalizedModel = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedModel.hasPrefix("models/") {
            normalizedModel.removeFirst("models/".count)
        }
        return normalizedModel
    }

    /// The entry whose listed model is the exact id, or the longest one the id is a dated or suffixed
    /// version of ("claude-sonnet-4-5-20250929" → "claude-sonnet-4-5"; "gpt-5-mini" stays "gpt-5-mini", not "gpt-5").
    static func bestMatch<Entry>(forModel model: String, among entries: [Entry], listedModel: (Entry) -> String) -> Entry? {
        let normalizedModel = normalizedModelIdentifier(model)
        return entries
            .filter { entry in
                let listedModelIdentifier = listedModel(entry).lowercased()
                return normalizedModel == listedModelIdentifier
                    || normalizedModel.hasPrefix(listedModelIdentifier + "-")
                    || normalizedModel.hasPrefix(listedModelIdentifier + "@")
            }
            .max { listedModel($0).count < listedModel($1).count }
    }
}
