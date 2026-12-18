//
//  LanguageModelUsageTests.swift
//  elfhubTests
//
//  Usage and limits: every provider's token counts read the same way (cached
//  input counted apart), the price list found and applied (cache rates,
//  long prompts, web searches), free and plan models, unknown models with a
//  price the user set, daily totals per model and kind of work, periods,
//  saving and resetting — and the test host never writes the real file.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct LanguageModelUsageTests {

    private func temporaryLedger(priceList: LanguageModelPriceList = .bundled) -> (LanguageModelUsageLedger, URL) {
        let storageDirectoryURL = FileManager.default.temporaryDirectory.appendingPathComponent("elfhub-usage-tests-\(UUID().uuidString)")
        return (LanguageModelUsageLedger(storageDirectoryURL: storageDirectoryURL, priceList: priceList), storageDirectoryURL)
    }

    private func configuration(
        kind: LanguageModelProviderKind,
        baseURL: String,
        model: String,
        presetIdentifier: String?
    ) -> ProviderConfiguration {
        ProviderConfiguration(kind: kind, displayName: model, baseURL: baseURL, model: model, supportsVision: true, presetIdentifier: presetIdentifier)
    }

    private var claudeOpus: ProviderConfiguration {
        configuration(kind: .anthropic, baseURL: "https://api.anthropic.com", model: "claude-opus-5-5", presetIdentifier: "anthropic")
    }

    // MARK: - Reading each provider's counts

    @Test func openAICompatibleStreamsReportUsageInTheirLastChunkWithCachedInputApart() {
        var accumulator = OpenAIStreamAccumulator()
        _ = accumulator.consume(sseLine: #"data: {"choices":[{"delta":{"content":"hi"}}]}"#)
        _ = accumulator.consume(sseLine: #"data: {"choices":[],"usage":{"prompt_tokens":1000,"completion_tokens":50,"prompt_tokens_details":{"cached_tokens":800}}}"#)
        #expect(accumulator.accumulatedText == "hi")
        #expect(accumulator.usage == LanguageModelUsage(inputTokens: 200, outputTokens: 50, cacheReadInputTokens: 800))
    }

    @Test func openRouterSaysWhatItCharged() {
        let usage = OpenAIStreamAccumulator.usage(fromUsageJSON: ["prompt_tokens": 100, "completion_tokens": 10, "cost": 0.0042])
        #expect(usage.reportedCostInDollars == 0.0042)
    }

    @Test func onlyKnownServersAreAskedForUsageInTheStream() {
        let request = LanguageModelRequest(systemPrompt: "s", userText: "hi")
        let askingBody = OpenAICompatibleLanguageModelProvider.buildRequestBody(model: "m", request: request, includeImages: false, requestsUsageInStream: true)
        let plainBody = OpenAICompatibleLanguageModelProvider.buildRequestBody(model: "m", request: request, includeImages: false)
        #expect((askingBody["stream_options"] as? [String: Bool])?["include_usage"] == true)
        #expect(plainBody["stream_options"] == nil)
        #expect(ProviderConfigurationStore.presetIdentifiersThatReportUsageWhenAsked.contains("openai"))
        #expect(!ProviderConfigurationStore.presetIdentifiersThatReportUsageWhenAsked.contains("mistral"))
    }

    @Test func geminiCountsCachedInputApartAndThinkingAsOutput() {
        let usage = GeminiLanguageModelProvider.usage(fromSSELine: #"data: {"usageMetadata":{"promptTokenCount":500,"cachedContentTokenCount":300,"candidatesTokenCount":40,"thoughtsTokenCount":60}}"#)
        #expect(usage == LanguageModelUsage(inputTokens: 200, outputTokens: 100, cacheReadInputTokens: 300))
        #expect(GeminiLanguageModelProvider.usage(fromSSELine: #"data: {"candidates":[]}"#) == nil)
    }

    // MARK: - The price list

    @Test func theBundledPriceListShipsWithADateAndTheCurrentModels() {
        let priceList = LanguageModelPriceList.bundled
        #expect(!priceList.pricesAsOf.isEmpty)
        #expect(priceList.entry(forProvider: "anthropic", model: "claude-opus-5-5")?.input == 4)
        #expect(priceList.entry(forProvider: "anthropic", model: "claude-sonnet-5-5") != nil)
        #expect(priceList.entry(forProvider: "openai", model: "gpt-5.4") != nil)
        #expect(priceList.entry(forProvider: "gemini", model: "gemini-3.8-flash") != nil)
        #expect(priceList.webSearchDollarsPerThousand["anthropic"] == 10)
    }

    @Test func modelsMatchTheirEntryOrADatedVersionOfItAndTheLongestWins() {
        let priceList = LanguageModelPriceList.bundled
        #expect(priceList.entry(forProvider: "anthropic", model: "claude-sonnet-4-5-20250929")?.model == "claude-sonnet-4-5")
        #expect(priceList.entry(forProvider: "openai", model: "gpt-5-mini")?.model == "gpt-5-mini")
        #expect(priceList.entry(forProvider: "openai", model: "gpt-5.4-mini-2026-03-01")?.model == "gpt-5.4-mini")
        #expect(priceList.entry(forProvider: "gemini", model: "models/gemini-2.5-flash")?.model == "gemini-2.5-flash")
        // "gpt-5" is not a prefix match for an unrelated name.
        #expect(priceList.entry(forProvider: "openai", model: "gpt-50") == nil)
        #expect(priceList.entry(forProvider: "openai", model: "claude-opus-5-5") == nil)
    }

    @Test func claudesCacheReadsAndWritesArePricedAtTheirOwnRates() {
        // Opus 5.5: $4 input, $5 cache writes, $0.20 cache reads, $20 output per million.
        let usage = LanguageModelUsage(inputTokens: 1_000_000, outputTokens: 1_000_000, cacheReadInputTokens: 1_000_000, cacheCreationInputTokens: 1_000_000)
        let priced = LanguageModelPricing.cost(
            of: usage, webSearchCount: 0, providerIdentity: .service(.anthropic), model: "claude-opus-5-5", priceList: .bundled
        )
        #expect(priced.source == .priceList)
        #expect(abs(priced.costInDollars - 29.2) < 0.0001)
    }

    @Test func aLongPromptUsesTheLongPromptRates() {
        let haiku = LanguageModelPriceList.bundled.entry(forProvider: "anthropic", model: "claude-haiku-5-5")!
        #expect(haiku.prices(forRequestUsing: LanguageModelUsage(inputTokens: 50_000)).input == 0.1)
        #expect(haiku.prices(forRequestUsing: LanguageModelUsage(inputTokens: 20_000, cacheReadInputTokens: 90_000)).input == 0.5)
    }

    @Test func claudesOwnWebSearchesAreCharged() {
        let priced = LanguageModelPricing.cost(
            of: LanguageModelUsage(), webSearchCount: 3, providerIdentity: .service(.anthropic), model: "claude-opus-5-5", priceList: .bundled
        )
        #expect(abs(priced.costInDollars - 0.03) < 0.0001)
    }

    @Test func openAIsCachedInputIsCheaperAndWritingTheCacheCostsNothingExtra() {
        let prices = LanguageModelPriceList.bundled.entry(forProvider: "openai", model: "gpt-5.4")!.standardPrices
        let usage = LanguageModelUsage(inputTokens: 1_000_000, outputTokens: 0, cacheReadInputTokens: 1_000_000)
        #expect(abs(prices.cost(of: usage) - 2.75) < 0.0001)
    }

    @Test func modelsOnThisMacAreFreeAndTheChatGPTPlanCostsNothingExtra() {
        let usage = LanguageModelUsage(inputTokens: 10_000, outputTokens: 1_000)
        let onThisMac = LanguageModelPricing.cost(
            of: usage, webSearchCount: 0, providerIdentity: .onThisMac, model: "llama", priceList: .bundled
        )
        #expect(onThisMac.source == .onThisMac && onThisMac.costInDollars == 0)
        let plan = LanguageModelPricing.cost(
            of: usage, webSearchCount: 0, providerIdentity: .chatGPTPlan, model: "gpt-5.4", priceList: .bundled
        )
        #expect(plan.source == .chatGPTPlan && plan.costInDollars == 0)
    }

    @Test func modelsWithoutAPriceAreUnknownIncludingClaudeBehindAProxy() {
        let usage = LanguageModelUsage(inputTokens: 10_000, outputTokens: 1_000)
        let groq = LanguageModelPricing.cost(
            of: usage, webSearchCount: 0, providerIdentity: .service(.groq), model: "llama-4-scout", priceList: .bundled
        )
        #expect(groq.source == .unknown)
        let proxiedClaude = LanguageModelPricing.cost(
            of: usage, webSearchCount: 0, providerIdentity: .customHost("my-proxy.example.com"), model: "claude-opus-5-5", priceList: .bundled
        )
        #expect(proxiedClaude.source == .unknown)
    }

    // MARK: - The ledger

    @Test func requestsAddUpPerDayModelAndKindOfWork() {
        let (usageLedger, _) = temporaryLedger()
        let usage = LanguageModelUsage(inputTokens: 1_000, outputTokens: 100, cacheReadInputTokens: 9_000)
        usageLedger.record(usage: usage, webSearchCount: 0, configuration: claudeOpus, category: .chat)
        usageLedger.record(usage: usage, webSearchCount: 0, configuration: claudeOpus, category: .chat)
        usageLedger.record(usage: usage, webSearchCount: 0, configuration: claudeOpus, category: .screenWork)
        #expect(usageLedger.entries.count == 2)

        let summary = LanguageModelUsageSummary.summarizing(usageLedger.entries, userPricesByModelKey: [:])
        #expect(summary.totals.requests == 3)
        #expect(summary.totals.inputTokens == 3_000)
        #expect(summary.totals.cacheReadTokens == 27_000)
        #expect(summary.totals.cachedInputShare == 0.9)
        #expect(summary.models.count == 1)
        #expect(summary.categories.map(\.category) == [.chat, .screenWork])
        #expect(summary.totals.costInDollars > 0)
    }

    @Test func aResponseWithoutCountsStillCountsAsARequest() {
        let (usageLedger, _) = temporaryLedger()
        usageLedger.record(usage: nil, webSearchCount: 0, configuration: claudeOpus, category: .chat)
        let summary = LanguageModelUsageSummary.summarizing(usageLedger.entries, userPricesByModelKey: [:])
        #expect(summary.totals.requests == 1)
        #expect(summary.totals.requestsWithoutTokenCounts == 1)
    }

    @Test func aPriceTheUserSetIsUsedForAnUnpricedModel() {
        let (usageLedger, _) = temporaryLedger()
        let groq = configuration(kind: .openAICompatible, baseURL: "https://api.groq.com/openai/v1", model: "llama-4-scout", presetIdentifier: "groq")
        usageLedger.record(usage: LanguageModelUsage(inputTokens: 1_000_000, outputTokens: 1_000_000), webSearchCount: 0, configuration: groq, category: .chat)

        let unpricedSummary = LanguageModelUsageSummary.summarizing(usageLedger.entries, userPricesByModelKey: [:])
        #expect(unpricedSummary.totals.costInDollars == 0)
        #expect(unpricedSummary.unpricedTokens == 2_000_000)
        #expect(unpricedSummary.models.first?.hasUnpricedRequests == true)

        let modelKey = LanguageModelUsageLedger.modelKey(for: groq)
        let pricedSummary = LanguageModelUsageSummary.summarizing(usageLedger.entries, userPricesByModelKey: [modelKey: LanguageModelTokenPrices(input: 0.1, output: 0.3, cacheWrite: nil, cacheRead: nil)]
        )
        #expect(abs(pricedSummary.totals.costInDollars - 0.4) < 0.0001)
        #expect(pricedSummary.unpricedTokens == 0)
    }

    @Test func usageIsSavedAndReadBackAndResetRemovesIt() {
        let (usageLedger, storageDirectoryURL) = temporaryLedger()
        usageLedger.record(usage: LanguageModelUsage(inputTokens: 500, outputTokens: 50), webSearchCount: 1, configuration: claudeOpus, category: .memory)
        usageLedger.saveNow()

        let reopenedLedger = LanguageModelUsageLedger(storageDirectoryURL: storageDirectoryURL)
        #expect(reopenedLedger.entries == usageLedger.entries)

        // Only counts are kept: nothing a request said.
        let storedText = (try? String(contentsOf: storageDirectoryURL.appendingPathComponent(LanguageModelUsageLedger.storageFileName), encoding: .utf8)) ?? ""
        #expect(storedText.contains("\"inputTokens\":500"))

        reopenedLedger.resetUsage()
        #expect(reopenedLedger.entries.isEmpty)
        #expect(LanguageModelUsageLedger(storageDirectoryURL: storageDirectoryURL).entries.isEmpty)
    }

    @Test func theTestHostNeverWritesTheRealUsageFile() {
        let applicationSupportPath = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.path
        #expect(!LanguageModelUsageLedger.defaultStorageDirectoryURL.path.hasPrefix(applicationSupportPath))
    }

    // MARK: - Recording every request

    @Test func everyResponseIsRecordedWithWhatTheRequestWasFor() async throws {
        let (usageLedger, _) = temporaryLedger()
        var scriptedResponse = ScriptedLanguageModelProvider.reply("hello")
        scriptedResponse.usage = LanguageModelUsage(inputTokens: 300, outputTokens: 20)
        let recordingProvider = UsageRecordingLanguageModelProvider(
            wrapping: ScriptedLanguageModelProvider(scriptedResponses: [scriptedResponse]),
            configuration: claudeOpus,
            usageLedger: usageLedger
        )
        var request = LanguageModelRequest(systemPrompt: "s", userText: "hi")
        request.usageCategory = .backgroundTask
        let response = try await recordingProvider.streamResponse(request) { _ in }
        #expect(response.text == "hello")
        #expect(usageLedger.entries.count == 1)
        #expect(usageLedger.entries.first?.category == .backgroundTask)
        #expect(usageLedger.entries.first?.totals.inputTokens == 300)
    }

    // The screen agent's own requests count as screen work (ScreenAgentTests);
    // the Elf that hands work to it is still chatting.
    @Test func anElfTurnThatCanHandOverScreenWorkStillCountsAsChat() async throws {
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: ComputerUseRunLimits.standard.maximumSteps,
            userWords: "click it",
            prepareScreenAgent: { _ in .failure(ScreenWorkUnavailable(reasonForElf: "no screen in tests")) }
        )
        let languageModelProvider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply("done.")])
        _ = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(systemPrompt: "s", userText: "click it", tools: [HandToScreenAgentTool.toolDefinition]),
            languageModelProvider: languageModelProvider,
            toolRegistry: ElfToolRegistry(tools: [HandToScreenAgentTool(screenWork: screenWork)]),
            toolContext: nil,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: 3,
            computerUseExecutor: nil,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )
        #expect(languageModelProvider.receivedRequests.first?.usageCategory == .chat)
    }

    @Test func amountsAndTokenCountsReadNaturally() {
        #expect(LanguageModelUsageFormatting.compactTokenCount(950) == "950")
        #expect(LanguageModelUsageFormatting.compactTokenCount(12_400) == "12.4K")
        #expect(LanguageModelUsageFormatting.compactTokenCount(3_200_000) == "3.2M")
        #expect(LanguageModelUsageFormatting.dollars(0) == "$0.00")
        #expect(LanguageModelUsageFormatting.dollars(0.004) == "<$0.01")
        #expect(LanguageModelUsageFormatting.dollars(1.244) == "$1.24")
    }

    @Test func theBundledPriceListCoversEveryCloudPreset() {
        let priceList = LanguageModelPriceList.bundled
        #expect(priceList.entry(forProvider: "xai", model: "grok-4.7")?.input == 2)
        #expect(priceList.entry(forProvider: "xai", model: "grok-4.20-0309-non-reasoning")?.output == 2.5)
        #expect(priceList.entry(forProvider: "groq", model: "openai/gpt-oss-120b")?.output == 0.71)
        #expect(priceList.entry(forProvider: "groq", model: "llama-3.3-70b-versatile") == nil, "Groq lists it as Contact Sales")
        #expect(priceList.entry(forProvider: "mistral", model: "mistral-small-latest")?.input == 0.15)
        #expect(priceList.entry(forProvider: "mistral", model: "ministral-8b-2512")?.output == 0.15)
        #expect(priceList.entry(forProvider: "deepseek", model: "deepseek-v4-flash-vision-exp")?.model == "deepseek-v4-flash")
        #expect(priceList.entry(forProvider: "together", model: "zai-org/glm-5.3-flash")?.model == "zai-org/GLM-5.3-Flash")
        #expect(priceList.entry(forProvider: "together", model: "Qwen/Qwen4-Max")?.cacheRead == 0.075)
    }

    @Test func everyListedProviderIsAServiceElfhubKnows() {
        let knownNames = Set(ServiceAccountProvider.allCases.filter { $0 != .customEndpoint }.map(\.priceListName))
        #expect(Set(LanguageModelPriceList.bundled.models.map(\.provider)).isSubset(of: knownNames))
    }

    @Test func grokPromptsFrom200kTokensUseTheLongPromptCard() throws {
        let grok = try #require(LanguageModelPriceList.bundled.entry(forProvider: "xai", model: "grok-4.7"))
        #expect(grok.prices(forRequestUsing: LanguageModelUsage(inputTokens: 199_999)).input == 2)
        let longPrices = grok.prices(forRequestUsing: LanguageModelUsage(inputTokens: 150_000, cacheReadInputTokens: 50_000))
        #expect(longPrices.input == 4 && longPrices.cacheRead == 1 && longPrices.output == 12)
    }

    @Test func deepSeekCacheHitsArePricedAtTheirOwnRate() {
        let usage = OpenAIStreamAccumulator.usage(fromUsageJSON: ["prompt_tokens": 1_000_000, "completion_tokens": 100_000, "prompt_cache_hit_tokens": 800_000])
        let priced = LanguageModelPricing.cost(of: usage, webSearchCount: 0, providerIdentity: .service(.deepSeek),
                                               model: "deepseek-flash", priceList: .bundled)
        #expect(priced.source == .priceList)
        #expect(abs(priced.costInDollars - 0.1848) < 0.000001) // 200k × 0.3 + 100k × 1.2 + 800k × 0.006, per million
    }

    private func identity(kind: LanguageModelProviderKind, baseURL: String, presetIdentifier: String?) -> UsageProviderIdentity {
        UsageProviderIdentity.forLanguageModel(ProviderConfiguration(kind: kind, displayName: "m", baseURL: baseURL, model: "m",
                                                                     supportsVision: false, presetIdentifier: presetIdentifier))
    }

    @Test func anOpenAIPresetPointedAtAProxyHasNoListPrice() {
        let proxiedIdentity = identity(kind: .openAICompatible, baseURL: "https://my-proxy.example.com/v1", presetIdentifier: "openai")
        #expect(proxiedIdentity == .customHost("my-proxy.example.com"))
        let priced = LanguageModelPricing.cost(of: LanguageModelUsage(inputTokens: 1_000), webSearchCount: 0,
                                               providerIdentity: proxiedIdentity, model: "gpt-5.4", priceList: .bundled)
        #expect(priced.source == .unknown)
    }

    @Test func anOpenAICompatibleSetupAtGooglesAddressIsPricedFromGeminisList() {
        let googleIdentity = identity(kind: .openAICompatible, baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", presetIdentifier: nil)
        #expect(googleIdentity == .service(.gemini))
        let priced = LanguageModelPricing.cost(of: LanguageModelUsage(inputTokens: 1_000), webSearchCount: 0,
                                               providerIdentity: googleIdentity, model: "gemini-2.5-flash", priceList: .bundled)
        #expect(priced.source == .priceList)
    }
    // MARK: - Requests that end without an answer

    @Test func aStoppedRequestCountsWhatTheProviderAlreadyReported() async throws {
        let (usageLedger, _) = temporaryLedger()
        let scriptedProvider = ScriptedLanguageModelProvider(scriptedResponses: [])
        scriptedProvider.streamEventsBeforeError = [.usageReported(LanguageModelUsage(inputTokens: 5_000, cacheReadInputTokens: 20_000), providerWebSearchCount: 0)]
        scriptedProvider.errorToThrowOnRequestNumber = (requestNumber: 1, error: CancellationError())
        let recordingProvider = UsageRecordingLanguageModelProvider(wrapping: scriptedProvider, configuration: claudeOpus, usageLedger: usageLedger)
        await #expect(throws: CancellationError.self) {
            _ = try await recordingProvider.streamResponse(LanguageModelRequest(systemPrompt: "s", userText: "hi")) { _ in }
        }
        let summary = LanguageModelUsageSummary.summarizing(usageLedger.entries, userPricesByModelKey: [:])
        #expect(summary.totals.requests == 1)
        #expect(summary.totals.inputTokens == 5_000 && summary.totals.cacheReadTokens == 20_000)
        #expect(summary.totals.requestsWithoutTokenCounts == 0)
        #expect(summary.totals.costInDollars > 0)
    }

    @Test func aRefusedRequestStillCountsItsTokens() async throws {
        let (usageLedger, _) = temporaryLedger()
        let scriptedProvider = ScriptedLanguageModelProvider(scriptedResponses: [])
        scriptedProvider.streamEventsBeforeError = [
            .usageReported(LanguageModelUsage(inputTokens: 700, outputTokens: 1), providerWebSearchCount: 0),
            .usageReported(LanguageModelUsage(inputTokens: 700, outputTokens: 40), providerWebSearchCount: 0),
        ]
        scriptedProvider.errorToThrowOnRequestNumber = (requestNumber: 1, error: ClaudeAPIError.refused)
        let recordingProvider = UsageRecordingLanguageModelProvider(wrapping: scriptedProvider, configuration: claudeOpus, usageLedger: usageLedger)
        await #expect(throws: ClaudeAPIError.self) {
            _ = try await recordingProvider.streamResponse(LanguageModelRequest(systemPrompt: "s", userText: "hi")) { _ in }
        }
        #expect(usageLedger.entries.count == 1)
        let summary = LanguageModelUsageSummary.summarizing(usageLedger.entries, userPricesByModelKey: [:])
        #expect(summary.totals.requests == 1)
        // The latest report wins: the counts so far, not a sum of reports.
        #expect(summary.totals.inputTokens == 700 && summary.totals.outputTokens == 40)
    }

    @Test func aStopBeforeAnyUsageRecordsNothing() async throws {
        let (usageLedger, _) = temporaryLedger()
        let scriptedProvider = ScriptedLanguageModelProvider(scriptedResponses: [])
        scriptedProvider.errorToThrowOnRequestNumber = (requestNumber: 1, error: CancellationError())
        let recordingProvider = UsageRecordingLanguageModelProvider(wrapping: scriptedProvider, configuration: claudeOpus, usageLedger: usageLedger)
        await #expect(throws: CancellationError.self) {
            _ = try await recordingProvider.streamResponse(LanguageModelRequest(systemPrompt: "s", userText: "hi")) { _ in }
        }
        #expect(usageLedger.entries.isEmpty)
    }

    @Test func freeModelsAreSpendItemsOfZeroDollarsNotUnknown() {
        // Phase 4's limits count a free model as $0 spent, not as an unpriced one.
        let (usageLedger, _) = temporaryLedger()
        let usage = LanguageModelUsage(inputTokens: 1_000, outputTokens: 500)
        usageLedger.record(usage: usage, webSearchCount: 0,
                           configuration: configuration(kind: .openAICompatible, baseURL: "http://localhost:11434/v1", model: "llama3", presetIdentifier: "ollama"),
                           category: .chat)
        usageLedger.record(usage: usage, webSearchCount: 0, configuration: ProviderConfiguration.chatGPTPlan(model: "gpt-5.4"), category: .chat)
        let spendItems = usageLedger.spendItems(userPricesByModelKey: [:])
        #expect(Set(spendItems.map(\.providerIdentity)) == [.onThisMac, .chatGPTPlan])
        #expect(spendItems.allSatisfy { $0.costInDollars == 0 })

        let (speechLedger, _) = temporarySpeechLedger()
        speechLedger.record(SpeechServiceUsageTarget.onThisMac(.voice, modelIdentifier: "apple-on-device").report(characters: 40))
        speechLedger.record(SpeechServiceUsageTarget.onThisMac(.speechToText, modelIdentifier: "apple-on-device").report(audioSeconds: 30))
        let speechSpendItems = speechLedger.spendItems(userPricesByModelKey: [:])
        #expect(speechSpendItems.count == 2)
        #expect(speechSpendItems.allSatisfy { $0.costInDollars == 0 })
    }

    @Test func aStoppedRequestWithOutputButNoUsageCountsAsARequestWithoutCounts() async throws {
        let (usageLedger, _) = temporaryLedger()
        let scriptedProvider = ScriptedLanguageModelProvider(scriptedResponses: [])
        // OpenAI-style streams send usage only in the last chunk, so a stop mid-reply has text but no counts.
        scriptedProvider.streamEventsBeforeError = [.textDelta("Half of an ans")]
        scriptedProvider.errorToThrowOnRequestNumber = (requestNumber: 1, error: CancellationError())
        let recordingProvider = UsageRecordingLanguageModelProvider(wrapping: scriptedProvider, configuration: claudeOpus, usageLedger: usageLedger)
        await #expect(throws: CancellationError.self) {
            _ = try await recordingProvider.streamResponse(LanguageModelRequest(systemPrompt: "s", userText: "hi")) { _ in }
        }
        let summary = LanguageModelUsageSummary.summarizing(usageLedger.entries, userPricesByModelKey: [:])
        #expect(summary.totals.requests == 1)
        #expect(summary.totals.requestsWithoutTokenCounts == 1)
        #expect(summary.totals.inputTokens == 0)
    }

    @MainActor final class ModelFailureCollector {
        var failures: [Error] = []
        var ledgerEntryCountWhenReported: [Int] = []
    }

    @Test func everyModelRequestReportsItsFailureBeforeRethrowing() async throws {
        let (usageLedger, _) = temporaryLedger()
        let scriptedProvider = ScriptedLanguageModelProvider(scriptedResponses: [ScriptedLanguageModelProvider.reply("later")])
        scriptedProvider.streamEventsBeforeError = [.usageReported(LanguageModelUsage(inputTokens: 900), providerWebSearchCount: 0)]
        scriptedProvider.errorToThrowOnRequestNumber = (requestNumber: 1, error: LanguageModelProviderError.httpError(statusCode: 429, body: ""))
        let failureCollector = ModelFailureCollector()
        let recordingProvider = UsageRecordingLanguageModelProvider(
            wrapping: scriptedProvider,
            configuration: claudeOpus,
            usageLedger: usageLedger,
            onModelFailure: { failure in
                failureCollector.failures.append(failure)
                failureCollector.ledgerEntryCountWhenReported.append(usageLedger.entries.count)
            }
        )
        await #expect(throws: LanguageModelProviderError.self) {
            _ = try await recordingProvider.streamResponse(LanguageModelRequest(systemPrompt: "s", userText: "hi")) { _ in }
        }
        #expect(failureCollector.failures.count == 1)
        #expect(LanguageModelFallbackReason.forFailure(try #require(failureCollector.failures.first)) == .rateLimited)
        // Reported after what the request used was counted.
        #expect(failureCollector.ledgerEntryCountWhenReported == [1])

        // A request that answers reports nothing.
        _ = try await recordingProvider.streamResponse(LanguageModelRequest(systemPrompt: "s", userText: "again")) { _ in }
        #expect(failureCollector.failures.count == 1)
    }

    @Test func aFinishedRequestIsCountedOnceAfterReportingUsageOnTheWay() async throws {
        let (usageLedger, _) = temporaryLedger()
        var finishedResponse = ScriptedLanguageModelProvider.reply("done")
        finishedResponse.usage = LanguageModelUsage(inputTokens: 300, outputTokens: 20)
        let scriptedProvider = ScriptedLanguageModelProvider(scriptedResponses: [finishedResponse])
        scriptedProvider.reportsUsageWhileStreaming = true
        let recordingProvider = UsageRecordingLanguageModelProvider(wrapping: scriptedProvider, configuration: claudeOpus, usageLedger: usageLedger)
        var forwardedEvents: [LanguageModelStreamEvent] = []
        let collector = StreamEventCollector()
        _ = try await recordingProvider.streamResponse(LanguageModelRequest(systemPrompt: "s", userText: "hi")) { collector.events.append($0) }
        forwardedEvents = collector.events
        #expect(forwardedEvents.contains(.usageReported(LanguageModelUsage(inputTokens: 300, outputTokens: 20), providerWebSearchCount: 0)))
        #expect(usageLedger.entries.count == 1)
        let summary = LanguageModelUsageSummary.summarizing(usageLedger.entries, userPricesByModelKey: [:])
        #expect(summary.totals.requests == 1)
        #expect(summary.totals.inputTokens == 300)
    }
}

/// Collects the events a request forwards (the closure runs on the main actor).
@MainActor
private final class StreamEventCollector {
    var events: [LanguageModelStreamEvent] = []
}
