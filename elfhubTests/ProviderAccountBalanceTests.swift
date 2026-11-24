//
//  ProviderAccountBalanceTests.swift
//  elfhubTests
//
//  Settings › General › Balance left: which accounts can be checked, the
//  requests sent, and how each provider's answer reads.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ProviderAccountBalanceTests {

    // MARK: - Which models have a balance to read

    @Test func openRouterAndDeepSeekModelsHaveABalanceByPresetOrAddress() {
        let openRouterModel = ProviderConfiguration(
            kind: .openAICompatible, displayName: "OpenRouter", baseURL: "https://openrouter.ai/api/v1",
            model: "anthropic/claude-sonnet-4.5", supportsVision: true, presetIdentifier: "openrouter"
        )
        let customDeepSeekEndpoint = ProviderConfiguration(
            kind: .openAICompatible, displayName: "Mine", baseURL: "https://api.deepseek.com/v1", model: "deepseek-chat", supportsVision: false
        )
        let openAIModel = ProviderConfiguration(
            kind: .openAICompatible, displayName: "OpenAI", baseURL: "https://api.openai.com/v1",
            model: "gpt-5", supportsVision: true, presetIdentifier: "openai"
        )
        #expect(ProviderAccountBalanceService.service(forLanguageModel: openRouterModel) == .openRouter)
        #expect(ProviderAccountBalanceService.service(forLanguageModel: customDeepSeekEndpoint) == .deepSeek)
        #expect(ProviderAccountBalanceService.service(forLanguageModel: openAIModel) == nil,
                "OpenAI's balance needs an admin key, so it isn't asked")
    }

    @Test func modelsOnTheSameKeyAreOneAccountAndModelsWithoutAKeyAreLeftOut() {
        let accounts = ProviderAccountBalanceAccounts.accounts(from: [
            ProviderAccountBalanceCandidate(service: .openRouter, apiKey: "sk-or-one", usedByName: "model-a"),
            ProviderAccountBalanceCandidate(service: .openRouter, apiKey: "sk-or-one", usedByName: "model-b"),
            ProviderAccountBalanceCandidate(service: .openRouter, apiKey: "sk-or-two", usedByName: "model-c"),
            ProviderAccountBalanceCandidate(service: .deepSeek, apiKey: nil, usedByName: "deepseek-chat"),
            ProviderAccountBalanceCandidate(service: .elevenLabs, apiKey: "  ", usedByName: "Voice"),
        ])
        #expect(accounts.map(\.usedBy) == [["model-a", "model-b"], ["model-c"]])
        #expect(accounts.allSatisfy { !$0.id.contains("sk-or") }, "the key never appears in an identifier")
    }

    // MARK: - Requests

    @Test func eachServiceIsAskedWithTheKeyTheWayItExpects() {
        let openRouterRequest = ProviderAccountBalanceService.openRouter.balanceRequest(apiKey: "sk-or-key")
        #expect(openRouterRequest.url?.absoluteString == "https://openrouter.ai/api/v1/key")
        #expect(openRouterRequest.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-key")

        let deepSeekRequest = ProviderAccountBalanceService.deepSeek.balanceRequest(apiKey: "sk-ds")
        #expect(deepSeekRequest.url?.absoluteString == "https://api.deepseek.com/user/balance")
        #expect(deepSeekRequest.value(forHTTPHeaderField: "Authorization") == "Bearer sk-ds")

        let elevenLabsRequest = ProviderAccountBalanceService.elevenLabs.balanceRequest(apiKey: "xi-key")
        #expect(elevenLabsRequest.url?.absoluteString == "https://api.elevenlabs.io/v1/user/subscription")
        #expect(elevenLabsRequest.value(forHTTPHeaderField: "xi-api-key") == "xi-key")
        #expect(elevenLabsRequest.value(forHTTPHeaderField: "Authorization") == nil)
        #expect([openRouterRequest, deepSeekRequest, elevenLabsRequest].allSatisfy { $0.httpMethod == "GET" })
    }

    // MARK: - Reading the answers

    @Test func anOpenRouterKeyWithALimitShowsWhatsLeftOfIt() throws {
        let responseData = Data("""
        {"data":{"label":"sk-or-v1-abc","limit":10,"limit_remaining":0.5,"limit_reset":"monthly","usage":9.5,"usage_monthly":2,"is_free_tier":false}}
        """.utf8)
        let balance = try ProviderAccountBalanceService.openRouter.balance(fromResponseData: responseData)
        #expect(balance.headline == "$0.50 left")
        #expect(balance.detail == "of $10.00 on this key · resets monthly")
        #expect(balance.fractionLeft == 0.05)
        #expect(balance.isRunningLow)
    }

    @Test func anOpenRouterKeyWithoutALimitShowsWhatWasSpent() throws {
        let responseData = Data("""
        {"data":{"limit":null,"limit_remaining":null,"usage":12.25,"usage_monthly":3.1,"is_free_tier":false}}
        """.utf8)
        let balance = try ProviderAccountBalanceService.openRouter.balance(fromResponseData: responseData)
        #expect(balance.headline == "No limit on this key")
        #expect(balance.detail == "spent $3.10 this month · $12.25 in all")
        #expect(balance.fractionLeft == nil)
        #expect(!balance.isRunningLow)
    }

    @Test func deepSeekShowsTheBalanceInItsCurrency() throws {
        let responseData = Data("""
        {"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"}]}
        """.utf8)
        let balance = try ProviderAccountBalanceService.deepSeek.balance(fromResponseData: responseData)
        #expect(balance.headline == "¥110.00 left")
        #expect(balance.detail == "¥10.00 of it granted")
        #expect(!balance.isRunningLow)

        let emptyResponseData = Data("""
        {"is_available":false,"balance_infos":[{"currency":"USD","total_balance":"0.00","granted_balance":"0.00","topped_up_balance":"0.00"}]}
        """.utf8)
        let emptyBalance = try ProviderAccountBalanceService.deepSeek.balance(fromResponseData: emptyResponseData)
        #expect(emptyBalance.headline == "$0.00 left")
        #expect(emptyBalance.detail == "not enough for requests")
        #expect(emptyBalance.isRunningLow)
    }

    @Test func elevenLabsShowsTheCharactersLeftThisPeriod() throws {
        let responseData = Data("""
        {"tier":"creator","character_count":17231,"character_limit":100000,"next_character_count_reset_unix":1738356858,"status":"active"}
        """.utf8)
        let balance = try ProviderAccountBalanceService.elevenLabs.balance(fromResponseData: responseData)
        #expect(balance.headline == "\(82_769.formatted()) characters left")
        #expect(balance.detail?.hasPrefix("of \(100_000.formatted()) · resets ") == true)
        #expect(balance.detail?.hasSuffix("creator plan") == true)
        #expect(!balance.isRunningLow)
    }

    @Test func anAnswerThatCantBeReadOrAnErrorStatusSaysSo() {
        #expect(throws: ProviderAccountBalanceError.unreadableResponse(serviceName: "DeepSeek")) {
            try ProviderAccountBalanceService.deepSeek.balance(fromResponseData: Data("<html>".utf8))
        }
        #expect(ProviderAccountBalanceService.openRouter.explanation(forFailedStatusCode: 401) == "OpenRouter didn't accept the key.")
        #expect(ProviderAccountBalanceService.elevenLabs.explanation(forFailedStatusCode: 403).contains("User: read"))
    }

    @Test func theTestHostNeverAsksAProvider() {
        let balanceChecker = ProviderAccountBalanceChecker()
        balanceChecker.check([ProviderAccountBalanceAccount(service: .openRouter, apiKey: "sk-or-key", usedBy: ["model"])])
        #expect(balanceChecker.checkStatesByAccountIdentifier.isEmpty)
        #expect(!balanceChecker.isChecking)
    }
}
