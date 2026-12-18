//
//  LanguageModelUsageMigration.swift
//  elfhub
//
//  Carries usage and prices saved before phase 3 over to the provider they came from.
//  Builds before phase 3 keyed a model by "kind|preset|model" (preset "custom" when none);
//  now a model is keyed by its provider ("openAI|gpt-5.4", `UsageModelKey`), so two custom
//  hosts serving the same model id keep separate prices and a provider's spend adds up.
//

import Foundation

/// What builds before phase 3 wrote for one day of one model's usage (`language-model-usage.json`).
struct LanguageModelUsageEntryVersion1: Codable, Equatable {
    var day: String
    var modelKey: String
    var modelName: String
    var providerName: String
    var category: LanguageModelUsageCategory
    var pricingSource: LanguageModelPricingSource
    var totals: LanguageModelUsageTotals
}

enum LanguageModelUsageMigration {
    private static let version1ModelKeySeparator = "|"
    private static let version1ModelKeyPartCount = 3
    /// What a version 1 key held where the setup had no preset.
    private static let version1CustomPresetName = "custom"

    /// Three "|" parts, the first a `LanguageModelProviderKind` raw value.
    static func isVersion1ModelKey(_ modelKey: String) -> Bool {
        let keyParts = modelKey.components(separatedBy: version1ModelKeySeparator)
        return keyParts.count == version1ModelKeyPartCount && LanguageModelProviderKind(rawValue: keyParts[0]) != nil
    }

    /// The model id a version 1 key ended with (already lowercased there); a key that isn't version 1 is returned normalized.
    static func modelIdentifier(forVersion1ModelKey modelKey: String) -> String {
        guard isVersion1ModelKey(modelKey) else {
            return PriceListModelMatching.normalizedModelIdentifier(modelKey)
        }
        return PriceListModelMatching.normalizedModelIdentifier(modelKey.components(separatedBy: version1ModelKeySeparator)[2])
    }

    /// Which provider a version 1 key's usage came from; the first rule that fits wins.
    static func providerIdentity(
        forVersion1ModelKey modelKey: String,
        pricingSource: LanguageModelPricingSource?,
        savedConfigurations: [ProviderConfiguration]
    ) -> UsageProviderIdentity {
        guard isVersion1ModelKey(modelKey) else {
            return .unidentifiedCustomEndpoint
        }
        let keyParts = modelKey.components(separatedBy: version1ModelKeySeparator)
        guard let providerKind = LanguageModelProviderKind(rawValue: keyParts[0]) else {
            return .unidentifiedCustomEndpoint
        }
        let presetName = keyParts[1]

        if pricingSource == .chatGPTPlan || providerKind == .chatGPTPlan {
            return .chatGPTPlan
        }
        let presetRanOnThisMac = LanguageModelProviderCatalog.preset(withIdentifier: presetName)?.category == .onThisMac
        if pricingSource == .onThisMac || presetRanOnThisMac {
            return .onThisMac
        }
        let normalizedModelIdentifier = modelIdentifier(forVersion1ModelKey: modelKey)
        if let serviceProvider = ServiceAccountProvider.provider(forLanguageModelPresetIdentifier: presetName) {
            // A preset's setup may have pointed at a proxy, where new usage is recorded under the
            // proxy's host; follow it there when the saved setups agree, else keep the preset's service.
            return identityOfSavedSetups(
                presetIdentifier: presetName,
                providerKind: providerKind,
                normalizedModelIdentifier: normalizedModelIdentifier,
                savedConfigurations: savedConfigurations
            ) ?? .service(serviceProvider)
        }
        if presetName == version1CustomPresetName {
            return identityOfSavedSetups(
                presetIdentifier: nil,
                providerKind: providerKind,
                normalizedModelIdentifier: normalizedModelIdentifier,
                savedConfigurations: savedConfigurations
            ) ?? .unidentifiedCustomEndpoint
        }
        return .unidentifiedCustomEndpoint
    }

    /// A key doesn't say which host it was. The saved setups with that preset (none for a custom key), the
    /// same kind and the same model tell it, but only when they all point at one provider; otherwise nil.
    private static func identityOfSavedSetups(
        presetIdentifier: String?,
        providerKind: LanguageModelProviderKind,
        normalizedModelIdentifier: String,
        savedConfigurations: [ProviderConfiguration]
    ) -> UsageProviderIdentity? {
        let matchingIdentities = Set(
            savedConfigurations
                .filter { configuration in
                    configuration.presetIdentifier == presetIdentifier
                        && configuration.kind == providerKind
                        && PriceListModelMatching.normalizedModelIdentifier(configuration.model) == normalizedModelIdentifier
                }
                .map { UsageProviderIdentity.forLanguageModel($0) }
        )
        if matchingIdentities.count == 1, let onlyIdentity = matchingIdentities.first {
            return onlyIdentity
        }
        return nil
    }

    /// Version 1 entries moved to their providers; entries that meet on one key are added together and the first name kept.
    static func migratedEntries(
        _ version1Entries: [LanguageModelUsageEntryVersion1],
        savedConfigurations: [ProviderConfiguration]
    ) -> [LanguageModelUsageEntry] {
        var migratedEntries: [LanguageModelUsageEntry] = []
        for version1Entry in version1Entries {
            let migratedEntry = LanguageModelUsageEntry(
                day: version1Entry.day,
                providerIdentity: providerIdentity(
                    forVersion1ModelKey: version1Entry.modelKey,
                    pricingSource: version1Entry.pricingSource,
                    savedConfigurations: savedConfigurations
                ),
                modelIdentifier: modelIdentifier(forVersion1ModelKey: version1Entry.modelKey),
                modelName: version1Entry.modelName,
                category: version1Entry.category,
                pricingSource: version1Entry.pricingSource,
                totals: version1Entry.totals
            )
            if let existingIndex = migratedEntries.firstIndex(where: {
                $0.day == migratedEntry.day && $0.modelKey == migratedEntry.modelKey
                    && $0.category == migratedEntry.category && $0.pricingSource == migratedEntry.pricingSource
            }) {
                migratedEntries[existingIndex].totals.add(migratedEntry.totals)
            } else {
                migratedEntries.append(migratedEntry)
            }
        }
        return migratedEntries
    }

    /// Prices the user set, keyed by provider. Keys already in the new format are kept and win; among old keys that
    /// land on one new key, the alphabetically first old key wins, so the result doesn't depend on dictionary order.
    static func migratedUserPrices(
        _ storedPrices: [String: LanguageModelTokenPrices],
        savedConfigurations: [ProviderConfiguration]
    ) -> [String: LanguageModelTokenPrices] {
        var migratedPrices: [String: LanguageModelTokenPrices] = [:]
        for (storedKey, prices) in storedPrices where !isVersion1ModelKey(storedKey) {
            migratedPrices[storedKey] = prices
        }
        for storedKey in storedPrices.keys.sorted() where isVersion1ModelKey(storedKey) {
            guard let prices = storedPrices[storedKey] else { continue }
            let providerIdentity = providerIdentity(forVersion1ModelKey: storedKey, pricingSource: nil, savedConfigurations: savedConfigurations)
            let newKey = UsageModelKey.languageModel(
                providerIdentity: providerIdentity,
                modelIdentifier: modelIdentifier(forVersion1ModelKey: storedKey)
            )
            if migratedPrices[newKey] == nil {
                migratedPrices[newKey] = prices
            }
        }
        return migratedPrices
    }
}

extension LanguageModelUserPrices {
    /// Rewrites prices saved under version 1 keys to provider keys. Writes only when an old key was found.
    static func migrateVersion1KeysIfNeeded(
        savedConfigurations: [ProviderConfiguration],
        in userDefaults: UserDefaults = .standard
    ) {
        let storedPrices = all(in: userDefaults)
        guard storedPrices.keys.contains(where: LanguageModelUsageMigration.isVersion1ModelKey) else { return }
        let migratedPrices = LanguageModelUsageMigration.migratedUserPrices(storedPrices, savedConfigurations: savedConfigurations)
        if let encodedPrices = try? JSONEncoder().encode(migratedPrices) {
            userDefaults.set(encodedPrices, forKey: userDefaultsKey)
        }
    }
}
