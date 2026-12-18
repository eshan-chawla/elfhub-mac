import Foundation
import Testing
@testable import elfhub

struct UsageProviderIdentityTests {
    private func identity(_ kind: LanguageModelProviderKind, _ baseURL: String, preset: String?) -> UsageProviderIdentity {
        UsageProviderIdentity.forLanguageModel(ProviderConfiguration(kind: kind, displayName: "m", baseURL: baseURL, model: "m",
                                                                     supportsVision: false, presetIdentifier: preset))
    }

    @Test func eachModelSetupBelongsToOneProvider() {
        #expect(identity(.anthropic, "https://api.anthropic.com", preset: "anthropic") == .service(.anthropic))
        #expect(identity(.openAICompatible, "https://api.x.ai/v1", preset: "xai") == .service(.xAI))
        #expect(identity(.openAICompatible, "https://api.openai.com/v1", preset: nil) == .service(.openAI))
        #expect(identity(.openAICompatible, "https://LLM.Example.com/v1", preset: nil) == .customHost("llm.example.com"))
        #expect(identity(.anthropic, "https://my-proxy.example.com", preset: "anthropic") == .customHost("my-proxy.example.com"))
        #expect(identity(.openAICompatible, "http://192.168.1.20:8000/v1", preset: nil) == .customHost("192.168.1.20"))
        #expect(identity(.openAICompatible, "http://localhost:11434/v1", preset: LocalModelServerPreset.ollama.rawValue) == .onThisMac)
        #expect(identity(.openAICompatible, "http://127.0.0.1:9000/v1", preset: nil) == .onThisMac)
        #expect(identity(.chatGPTPlan, "", preset: ProviderConfiguration.chatGPTPlanPresetIdentifier) == .chatGPTPlan)
    }

    @Test func identitiesAreSavedAsOneStringAndUnknownOnesSurvive() throws {
        let encodedData = try JSONEncoder().encode([UsageProviderIdentity.service(.xAI), .customHost("a.example"), .chatGPTPlan, .onThisMac])
        #expect(String(decoding: encodedData, as: UTF8.self) == #"["xAI","custom:a.example","chatGPTPlan","onThisMac"]"#)
        let decoded = try JSONDecoder().decode([UsageProviderIdentity].self, from: Data(#"["someFutureService"]"#.utf8))
        #expect(decoded.first?.storageKey == "someFutureService")
        #expect(decoded.first?.serviceAccountKind == nil)
        #expect(decoded.first?.displayName == "someFutureService")
    }

    @Test func identitiesLineUpWithProviderAndKeyRows() {
        #expect(UsageProviderIdentity(serviceAccountKind: ServiceAccountKind(provider: .customEndpoint, customHost: "Host.Example")) == .customHost("host.example"))
        #expect(UsageProviderIdentity.service(.openRouter).serviceAccountKind == ServiceAccountKind(provider: .openRouter))
        #expect(UsageProviderIdentity.customHost("host.example").serviceAccountKind == ServiceAccountKind(provider: .customEndpoint, customHost: "host.example"))
        #expect(UsageProviderIdentity.service(.openAI).displayName == "OpenAI")
        #expect(UsageProviderIdentity.customHost("host.example").displayName == "host.example")
        #expect(UsageProviderIdentity.onThisMac.displayName == "On this Mac")
        #expect(UsageProviderIdentity.unidentifiedCustomEndpoint.displayName == "Other custom endpoints")
    }

    @Test func onlyPaidServicesHaveAPriceListName() {
        #expect(UsageProviderIdentity.service(.xAI).priceListProviderName == "xai")
        #expect(UsageProviderIdentity.service(.deepSeek).priceListProviderName == "deepseek")
        #expect(UsageProviderIdentity.service(.elevenLabs).priceListProviderName == "elevenlabs")
        #expect(UsageProviderIdentity.customHost("a.example").priceListProviderName == nil)
        #expect(UsageProviderIdentity.onThisMac.priceListProviderName == nil)
        #expect(UsageProviderIdentity.chatGPTPlan.isAlwaysFree && UsageProviderIdentity.onThisMac.isAlwaysFree)
        #expect(!UsageProviderIdentity.service(.openAI).isAlwaysFree)
    }

    @Test func modelKeysBelongToTheirProvider() {
        #expect(UsageModelKey.languageModel(providerIdentity: .customHost("a.example"), modelIdentifier: "Llama3") == "custom:a.example|llama3")
        #expect(UsageModelKey.languageModel(providerIdentity: .customHost("a.example"), modelIdentifier: "llama3")
                != UsageModelKey.languageModel(providerIdentity: .customHost("b.example"), modelIdentifier: "llama3"))
    }

    @Test func aGeminiModelBehindAProxyHasNoListPrice() {
        let proxiedGemini = identity(.gemini, "https://gemini-proxy.example.com/v1beta", preset: "gemini")
        let priced = LanguageModelPricing.cost(of: LanguageModelUsage(inputTokens: 1_000), webSearchCount: 0,
                                               providerIdentity: proxiedGemini, model: "gemini-2.5-flash", priceList: .bundled)
        #expect(priced.source == .unknown)
    }
}
