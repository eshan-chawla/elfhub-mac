import Foundation
import Testing
@testable import elfhub

@MainActor
struct LanguageModelUsageMigrationTests {
    // MARK: Helpers

    private let customSetupAtOpenAI = ProviderConfiguration(
        kind: .openAICompatible, displayName: "My OpenAI proxy", baseURL: "https://api.openai.com/v1",
        model: "gpt-5.4", supportsVision: false, presetIdentifier: nil
    )

    private func version1Entry(modelKey: String, requests: Int, inputTokens: Int = 100, outputTokens: Int = 10,
                               pricingSource: LanguageModelPricingSource = .unknown) -> LanguageModelUsageEntryVersion1 {
        var totals = LanguageModelUsageTotals()
        totals.requests = requests
        totals.inputTokens = inputTokens
        totals.outputTokens = outputTokens
        return LanguageModelUsageEntryVersion1(
            day: "2026-12-01", modelKey: modelKey, modelName: modelKey, providerName: "Old name",
            category: .chat, pricingSource: pricingSource, totals: totals
        )
    }

    private func presetOpenAIEntry(requests: Int) -> LanguageModelUsageEntryVersion1 {
        version1Entry(modelKey: "openAICompatible|openai|gpt-5.4", requests: requests, pricingSource: .priceList)
    }

    private func customOpenAIEntry(requests: Int) -> LanguageModelUsageEntryVersion1 {
        version1Entry(modelKey: "openAICompatible|custom|gpt-5.4", requests: requests, pricingSource: .priceList)
    }

    private func customEntry(modelKey: String, inputTokens: Int, outputTokens: Int) -> LanguageModelUsageEntryVersion1 {
        version1Entry(modelKey: modelKey, requests: 1, inputTokens: inputTokens, outputTokens: outputTokens, pricingSource: .unknown)
    }

    private struct Version1File: Codable {
        var version = 1
        var entries: [LanguageModelUsageEntryVersion1]
    }

    private func writeVersion1File(entries: [LanguageModelUsageEntryVersion1]) throws -> URL {
        let folderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-tests-usage-migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let encodedData = try JSONEncoder().encode(Version1File(entries: entries))
        try encodedData.write(to: folderURL.appendingPathComponent(LanguageModelUsageLedger.version1StorageFileName))
        return folderURL
    }

    // MARK: Tests

    @Test func eachEarlierEntryGoesToItsProvider() {
        let customSetup = ProviderConfiguration(kind: .openAICompatible, displayName: "Mine", baseURL: "https://llm.example.com/v1",
                                                model: "Llama3", supportsVision: false, presetIdentifier: nil)
        func identity(_ key: String, _ source: LanguageModelPricingSource, _ saved: [ProviderConfiguration] = []) -> UsageProviderIdentity {
            LanguageModelUsageMigration.providerIdentity(forVersion1ModelKey: key, pricingSource: source, savedConfigurations: saved)
        }
        #expect(identity("anthropic|anthropic|claude-opus-5-5", .priceList) == .service(.anthropic))
        #expect(identity("openAICompatible|groq|llama-4-scout", .unknown) == .service(.groq))
        #expect(identity("gemini|gemini|gemini-2.5-flash", .priceList) == .service(.gemini))
        #expect(identity("openAICompatible|openrouter|x-ai/grok-4.3", .reportedByProvider) == .service(.openRouter))
        #expect(identity("openAICompatible|custom|llama3", .unknown, [customSetup]) == .customHost("llm.example.com"))
        #expect(identity("openAICompatible|custom|mystery-1", .unknown) == .unidentifiedCustomEndpoint)
        #expect(identity("openAICompatible|ollama|qwen3", .onThisMac) == .onThisMac)
        #expect(identity("openAICompatible|custom|phi4", .onThisMac) == .onThisMac)
        #expect(identity("chatGPTPlan|chatgpt-plan|gpt-5.4", .chatGPTPlan) == .chatGPTPlan)
        var secondSetup = customSetup
        secondSetup.id = UUID()
        secondSetup.baseURL = "https://other.example.com/v1"
        #expect(identity("openAICompatible|custom|llama3", .unknown, [customSetup, secondSetup]) == .unidentifiedCustomEndpoint)
        #expect(identity("nonsense", .unknown) == .unidentifiedCustomEndpoint)
        #expect(LanguageModelUsageMigration.modelIdentifier(forVersion1ModelKey: "openAICompatible|custom|llama3") == "llama3")
    }

    @Test func aPresetPointedAtAProxyMigratesToTheHostNewUsageGoesTo() {
        let anthropicAtAProxy = ProviderConfiguration(kind: .anthropic, displayName: "Claude via proxy", baseURL: "https://my-proxy.example.com",
                                                      model: "Claude-Opus-5-5", supportsVision: true, presetIdentifier: "anthropic")
        // New usage from this setup is recorded under the proxy's host, so the old key must land there too.
        let newUsageIdentity = UsageProviderIdentity.forLanguageModel(anthropicAtAProxy)
        #expect(newUsageIdentity == .customHost("my-proxy.example.com"))
        let oldKey = "anthropic|anthropic|claude-opus-5-5"
        #expect(LanguageModelUsageMigration.providerIdentity(forVersion1ModelKey: oldKey, pricingSource: .priceList, savedConfigurations: [anthropicAtAProxy]) == newUsageIdentity)
        // With no saved setup to look at, the preset's own service is the best answer.
        #expect(LanguageModelUsageMigration.providerIdentity(forVersion1ModelKey: oldKey, pricingSource: .priceList, savedConfigurations: []) == .service(.anthropic))
        // Two setups with that preset that disagree: keep the preset's service.
        var secondProxySetup = anthropicAtAProxy
        secondProxySetup.id = UUID()
        secondProxySetup.baseURL = "https://other-proxy.example.com"
        #expect(LanguageModelUsageMigration.providerIdentity(forVersion1ModelKey: oldKey, pricingSource: .priceList, savedConfigurations: [anthropicAtAProxy, secondProxySetup]) == .service(.anthropic))
        // A price the user set follows the same rule.
        let userPrice = LanguageModelTokenPrices(input: 1, output: 2)
        let migratedPrices = LanguageModelUsageMigration.migratedUserPrices([oldKey: userPrice], savedConfigurations: [anthropicAtAProxy])
        #expect(migratedPrices == [UsageModelKey.languageModel(providerIdentity: newUsageIdentity, modelIdentifier: "claude-opus-5-5"): userPrice])
    }

    @Test func entriesThatMeetUnderOneProviderAreAddedTogether() {
        // gpt-5.4 through the OpenAI preset and through a custom setup pointed at api.openai.com, same day and kind.
        let migrated = LanguageModelUsageMigration.migratedEntries(
            [presetOpenAIEntry(requests: 2), customOpenAIEntry(requests: 3)],
            savedConfigurations: [customSetupAtOpenAI]
        )
        #expect(migrated.count == 1)
        #expect(migrated.first?.providerIdentity == .service(.openAI))
        #expect(migrated.first?.modelKey == "openAI|gpt-5.4")
        #expect(migrated.first?.totals.requests == 5)
    }

    @Test func pricesTheUserSetFollowTheirModel() {
        let groqPrice = LanguageModelTokenPrices(input: 0.1, output: 0.3)
        let mysteryPrice = LanguageModelTokenPrices(input: 1, output: 2)
        let alreadyNewPrice = LanguageModelTokenPrices(input: 3, output: 4)
        let migrated = LanguageModelUsageMigration.migratedUserPrices([
            "openAICompatible|groq|llama-4-scout": groqPrice,
            "openAICompatible|custom|mystery-1": mysteryPrice,
            "xAI|grok-9": alreadyNewPrice,
        ], savedConfigurations: [])
        #expect(migrated == ["groq|llama-4-scout": groqPrice, "unidentifiedCustomEndpoint|mystery-1": mysteryPrice, "xAI|grok-9": alreadyNewPrice])
    }

    @Test func migratingPricesTwiceChangesNothingAndNoOldKeysWritesNothing() {
        let userDefaults = UserDefaults(suiteName: "elfhub-tests-\(UUID().uuidString)")!
        LanguageModelUserPrices.setPrices(LanguageModelTokenPrices(input: 1, output: 2), forModelKey: "openAICompatible|groq|llama-4-scout", in: userDefaults)
        LanguageModelUserPrices.migrateVersion1KeysIfNeeded(savedConfigurations: [], in: userDefaults)
        LanguageModelUserPrices.migrateVersion1KeysIfNeeded(savedConfigurations: [], in: userDefaults)
        #expect(Array(LanguageModelUserPrices.all(in: userDefaults).keys) == ["groq|llama-4-scout"])
        let emptyDefaults = UserDefaults(suiteName: "elfhub-tests-\(UUID().uuidString)")!
        LanguageModelUserPrices.migrateVersion1KeysIfNeeded(savedConfigurations: [], in: emptyDefaults)
        #expect(emptyDefaults.object(forKey: LanguageModelUserPrices.userDefaultsKey) == nil)
    }

    @Test func version1UsageIsMovedOnceAndTheOldFileIsLeftAsItWas() throws {
        let folderURL = try writeVersion1File(entries: [presetOpenAIEntry(requests: 2)])
        let version1FileURL = folderURL.appendingPathComponent(LanguageModelUsageLedger.version1StorageFileName)
        let version1Bytes = try Data(contentsOf: version1FileURL)
        let migratedLedger = LanguageModelUsageLedger(storageDirectoryURL: folderURL, savedConfigurationsForMigration: { [] })
        #expect(migratedLedger.entries.first?.providerIdentity == .service(.openAI))
        #expect(FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(LanguageModelUsageLedger.storageFileName).path))
        #expect(try Data(contentsOf: version1FileURL) == version1Bytes)
        var migrationAskedAgain = false
        let reopenedLedger = LanguageModelUsageLedger(storageDirectoryURL: folderURL, savedConfigurationsForMigration: { migrationAskedAgain = true; return [] })
        #expect(!migrationAskedAgain)
        #expect(reopenedLedger.entries == migratedLedger.entries)
        reopenedLedger.resetUsage()
        #expect(!FileManager.default.fileExists(atPath: version1FileURL.path))
        #expect(LanguageModelUsageLedger(storageDirectoryURL: folderURL, savedConfigurationsForMigration: { [] }).entries.isEmpty)
    }

    @Test func aDeletedCustomEndpointsUsageAndPriceStayTogether() throws {
        let folderURL = try writeVersion1File(entries: [customEntry(modelKey: "openAICompatible|custom|mystery-1",
                                                                    inputTokens: 1_000_000, outputTokens: 1_000_000)])
        let usageLedger = LanguageModelUsageLedger(storageDirectoryURL: folderURL, savedConfigurationsForMigration: { [] })
        let migratedPrices = LanguageModelUsageMigration.migratedUserPrices(
            ["openAICompatible|custom|mystery-1": LanguageModelTokenPrices(input: 1, output: 2)], savedConfigurations: [])
        let summary = LanguageModelUsageSummary.summarizing(usageLedger.entries, userPricesByModelKey: migratedPrices)
        #expect(summary.models.first?.providerName == "Other custom endpoints")
        #expect(abs(summary.totals.costInDollars - 3.0) < 0.0001)
        #expect(summary.unpricedTokens == 0)
    }
}
