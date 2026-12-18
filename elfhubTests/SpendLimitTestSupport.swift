import Foundation
import Testing
@testable import elfhub

/// $2.50 per million input tokens in the bundled price list, so one million input tokens cost $2.50.
let gpt54Configuration = ProviderConfiguration(
    kind: .openAICompatible,
    displayName: "OpenAI",
    baseURL: "https://api.openai.com/v1",
    model: "gpt-5.4",
    supportsVision: false,
    presetIdentifier: "openai"
)

/// A model entry written by a newer build (a category this build doesn't know), dated 2026-12-03.
let unreadableDecemberModelEntryJSON = """
    {"day":"2026-12-03","providerIdentity":"openAI","modelIdentifier":"gpt-5.4","modelName":"gpt-5.4","category":"translation",\
    "pricingSource":"priceList","totals":{"requests":2,"requestsWithoutTokenCounts":0,"inputTokens":2000,"cacheWriteTokens":0,\
    "cacheReadTokens":0,"outputTokens":200,"webSearches":0,"costInDollars":0.008}}
    """

/// A gate over throwaway folders and a throwaway defaults suite, clocked at `today`. Voice is priced at $100 per million
/// characters, so 10,000 ElevenLabs characters cost $1.00. `languageModelUsageFileContents` is written as the model
/// ledger's file before it loads (for a file with entries this build can't read).
@MainActor
func makeSpendLimitTestGate(today: Date, languageModelUsageFileContents: String? = nil) -> (
    gate: SpendLimitGate,
    store: SpendLimitStore,
    languageModelLedger: LanguageModelUsageLedger,
    speechLedger: SpeechServiceUsageLedger,
    cleanUp: () -> Void
) {
    let storageDirectoryURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("elfhub-tests-spend-limit-gate-\(UUID().uuidString)", isDirectory: true)
    if let languageModelUsageFileContents {
        try? FileManager.default.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
        try? languageModelUsageFileContents.write(
            to: storageDirectoryURL.appendingPathComponent(LanguageModelUsageLedger.storageFileName),
            atomically: true,
            encoding: .utf8
        )
    }
    let suiteName = "elfhub-tests-\(UUID().uuidString)"
    let store = SpendLimitStore(userDefaults: UserDefaults(suiteName: suiteName)!)
    let languageModelLedger = LanguageModelUsageLedger(storageDirectoryURL: storageDirectoryURL)
    let speechPriceList = SpeechServicePriceList(
        pricesAsOf: "2026-12-17",
        speechToText: [],
        voice: [VoicePriceListEntry(
            provider: ServiceAccountProvider.elevenLabs.priceListName,
            model: ElevenLabsTTSClient.speechModelIdentifier,
            dollarsPerMillionCharacters: 100
        )]
    )
    let speechLedger = SpeechServiceUsageLedger(storageDirectoryURL: storageDirectoryURL, priceList: speechPriceList)
    let gate = SpendLimitGate(
        spendLimitStore: store,
        languageModelUsageLedger: languageModelLedger,
        speechServiceUsageLedger: speechLedger,
        now: { today }
    )
    return (gate, store, languageModelLedger, speechLedger, {
        UserDefaults().removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: storageDirectoryURL)
    })
}

/// OpenAI at $5.00 of its $5.00 limit.
func sampleSpendLimitReachedError() -> SpendLimitReachedError {
    SpendLimitReachedError(stopReason: .limitReached(SpendLimitStanding(
        scope: .provider(.service(.openAI)),
        spentDollars: 5,
        limitDollars: 5
    )))
}
