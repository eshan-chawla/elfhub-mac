import Foundation
@testable import elfhub

func httpError(_ statusCode: Int, body: String = "") -> LanguageModelProviderError {
    .httpError(statusCode: statusCode, body: body)
}

// The fallback chain's models. Each sets vision and tool calling explicitly, since what a fallback can do decides
// whether background and screen work may use it.

@MainActor let fallbackTestClaude: ProviderConfiguration = {
    var configuration = ProviderConfiguration.directAnthropic()
    configuration.supportsVision = true
    configuration.supportsToolCalling = true
    return configuration
}()

@MainActor let fallbackTestPlan: ProviderConfiguration = {
    var configuration = ProviderConfiguration.chatGPTPlan(model: "gpt-test")
    configuration.supportsVision = true
    configuration.supportsToolCalling = true
    return configuration
}()

/// A second model on the same ChatGPT plan: one sign-in and one usage limit with `fallbackTestPlan`.
@MainActor let fallbackTestSecondPlanModel: ProviderConfiguration = {
    var configuration = ProviderConfiguration.chatGPTPlan(model: "gpt-test-mini")
    configuration.supportsVision = true
    configuration.supportsToolCalling = true
    return configuration
}()

@MainActor let fallbackTestGemini = ProviderConfiguration(
    kind: .gemini,
    displayName: "Gemini",
    baseURL: "https://generativelanguage.googleapis.com",
    model: "gemini-test",
    supportsVision: true,
    supportsToolCalling: true
)

/// On this Mac: it can neither see the screen nor call tools.
@MainActor let fallbackTestLlamaOnThisMac = ProviderConfiguration(
    kind: .openAICompatible,
    displayName: "Ollama",
    baseURL: "http://localhost:11434/v1",
    model: "llama3.2",
    supportsVision: false,
    supportsToolCalling: false
)

/// On the user's own network: it calls tools but can't see the screen.
@MainActor let fallbackTestModelOnTheNetwork = ProviderConfiguration(
    kind: .openAICompatible,
    displayName: "Home server",
    baseURL: "http://192.168.1.20:8000/v1",
    model: "qwen",
    supportsVision: false,
    supportsToolCalling: true
)

/// Served by Ollama on this Mac, but a "-cloud" model: Ollama forwards its requests to its cloud.
@MainActor let fallbackTestOllamaCloudModel = ProviderConfiguration(
    kind: .openAICompatible,
    displayName: "Ollama",
    baseURL: "http://localhost:11434/v1",
    model: "gpt-oss:120b-cloud",
    supportsVision: false,
    supportsToolCalling: true
)

/// Every fixture above: the models set up on the Mac the chain picks from.
@MainActor let fallbackTestConfigurations: [ProviderConfiguration] = [
    fallbackTestClaude, fallbackTestPlan, fallbackTestSecondPlanModel, fallbackTestGemini, fallbackTestLlamaOnThisMac,
    fallbackTestModelOnTheNetwork, fallbackTestOllamaCloudModel,
]

/// Anthropic at $10.00 of its $10.00 limit.
func sampleAnthropicSpendLimitReachedError() -> SpendLimitReachedError {
    SpendLimitReachedError(stopReason: .limitReached(SpendLimitStanding(
        scope: .provider(.service(.anthropic)),
        spentDollars: 10,
        limitDollars: 10
    )))
}

/// Runs the chain over every fixture above. Models are ready, not cooling and under their limits unless named; the cloud
/// tick is judged against `privacyOrigin` when given, else the primary.
@MainActor
func selectForTest(
    primary: ProviderConfiguration,
    entries: [LanguageModelFallbackEntry],
    requirement: LanguageModelWorkRequirement = .answersTurn,
    excluding: Set<UUID> = [],
    notReady: Set<UUID> = [],
    cooling: [UUID: LanguageModelCooldown] = [:],
    stopped: [UUID: SpendLimitReachedError] = [:],
    privacyOrigin: ProviderConfiguration? = nil
) -> LanguageModelSelection {
    LanguageModelFallbackChain.select(
        primary: primary,
        fallbackEntries: entries,
        configurations: fallbackTestConfigurations,
        requirement: requirement,
        excludingConfigurationIdentifiers: excluding,
        privacyOriginConfiguration: privacyOrigin,
        isReady: { configuration in !notReady.contains(configuration.id) },
        activeCooldown: { configuration in cooling[configuration.id] },
        quietSpendLimitCheck: { configuration in
            guard let spendLimitReachedError = stopped[configuration.id] else { return .allowed }
            return .stopped(spendLimitReachedError)
        }
    )
}

/// Named so it can't be taken for the private `entry(_:)` helpers in the ElfTaskJournal suites.
@MainActor
func fallbackEntry(_ configuration: ProviderConfiguration, allowsCloud: Bool = false) -> LanguageModelFallbackEntry {
    LanguageModelFallbackEntry(configurationIdentifier: configuration.id, answersForModelsOnThisMacOrNetwork: allowsCloud)
}

/// The same identifier every time for the same model name, so a switch built twice is the same switch. The name's
/// first 16 bytes are the identifier's bytes.
func fallbackSwitchTestIdentifier(forModelName modelName: String) -> UUID {
    var identifierBytes = [UInt8](repeating: 0, count: 16)
    for (byteIndex, nameByte) in modelName.utf8.prefix(16).enumerated() {
        identifierBytes[byteIndex] = nameByte
    }
    return NSUUID(uuidBytes: identifierBytes) as UUID
}

/// A switch between two models named in the notice, each with its fixed identifier, told under the model the turn
/// started from: `turnPrimary` when a fallback failed in turn, else the original.
@MainActor
func makeSwitch(
    original originalModelName: String,
    fallback fallbackModelName: String,
    reason: LanguageModelFallbackReason,
    turnPrimary turnPrimaryModelName: String? = nil,
    originalSeesScreen: Bool = true,
    fallbackSeesScreen: Bool = true,
    happenedMidTurn: Bool = false,
    originalIsChatGPTPlan: Bool = false
) -> LanguageModelFallbackSwitch {
    LanguageModelFallbackSwitch(
        turnPrimaryConfigurationIdentifier: fallbackSwitchTestIdentifier(forModelName: turnPrimaryModelName ?? originalModelName),
        fallbackConfigurationIdentifier: fallbackSwitchTestIdentifier(forModelName: fallbackModelName),
        originalModelName: originalModelName,
        originalIsChatGPTPlan: originalIsChatGPTPlan,
        fallbackModelName: fallbackModelName,
        originalSeesScreen: originalSeesScreen,
        fallbackSeesScreen: fallbackSeesScreen,
        reason: reason,
        happenedMidTurn: happenedMidTurn
    )
}
