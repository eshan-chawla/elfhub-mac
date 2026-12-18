//
//  ModelEndpointAddressTests.swift
//  elfhubTests
//
//  Cleaning up a typed model address, and the full-sentence connection problems.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ModelEndpointAddressTests {
    @Test func cleansWhatPeoplePaste() {
        #expect(ModelEndpointAddress.normalized("  api.groq.com/openai/v1/chat/completions \n", kind: .openAICompatible)
                == "https://api.groq.com/openai/v1")
        #expect(ModelEndpointAddress.normalized("\"https://api.x.ai/v1/\"", kind: .openAICompatible) == "https://api.x.ai/v1")
        #expect(ModelEndpointAddress.normalized("https://gw.example.com/v1/responses?x=1#y", kind: .openAICompatible)
                == "https://gw.example.com/v1")
        #expect(ModelEndpointAddress.normalized("https://gw.example.com/v1/models", kind: .openAICompatible) == "https://gw.example.com/v1")
        #expect(ModelEndpointAddress.normalized("localhost:1234/v1", kind: .openAICompatible) == "http://localhost:1234/v1")
        #expect(ModelEndpointAddress.normalized("127.0.0.1:8080", kind: .openAICompatible) == "http://127.0.0.1:8080")
        #expect(ModelEndpointAddress.normalized("studio.local:1234/v1", kind: .openAICompatible) == "http://studio.local:1234/v1")
        #expect(ModelEndpointAddress.normalized("   ", kind: .openAICompatible) == "")
    }

    @Test func anthropicAndGeminiAddressesKeepTheirOwnShape() {
        // ClaudeAPI appends /v1/messages itself; Gemini's base ends at its version.
        #expect(ModelEndpointAddress.normalized("https://api.anthropic.com/v1/messages", kind: .anthropic) == "https://api.anthropic.com")
        #expect(ModelEndpointAddress.normalized("https://api.anthropic.com/v1", kind: .anthropic) == "https://api.anthropic.com")
        #expect(ModelEndpointAddress.normalized(
            "https://generativelanguage.googleapis.com/v1beta/models/gemini-x:streamGenerateContent", kind: .gemini)
            == "https://generativelanguage.googleapis.com/v1beta")
    }

    @Test func privateNetworkAddressesWithoutASchemeGetHttp() {
        #expect(ModelEndpointAddress.normalized("192.168.1.20:1234/v1", kind: .openAICompatible) == "http://192.168.1.20:1234/v1")
        #expect(ModelEndpointAddress.normalized("10.0.0.5:11434", kind: .openAICompatible) == "http://10.0.0.5:11434")
        #expect(ModelEndpointAddress.normalized("172.16.4.2", kind: .openAICompatible) == "http://172.16.4.2")
        #expect(ModelEndpointAddress.normalized("172.32.0.1", kind: .openAICompatible) == "https://172.32.0.1")
        #expect(ModelEndpointAddress.normalized("8.8.8.8", kind: .openAICompatible) == "https://8.8.8.8")
    }

    @Test func geminiOnlyCutsAtModelsInThePath() {
        #expect(ModelEndpointAddress.normalized("https://models.example.com/v1beta", kind: .gemini) == "https://models.example.com/v1beta")
    }

    @Test func textThatIsOnlyAQueryOrFragmentIsEmpty() {
        #expect(ModelEndpointAddress.normalized("#", kind: .openAICompatible) == "")
        #expect(ModelEndpointAddress.normalized("?x", kind: .openAICompatible) == "")
    }

    @Test func aBareHostAlsoTriesV1() {
        #expect(ModelEndpointAddress.candidateBaseURLs(forNormalizedAddress: "https://api.x.ai", kind: .openAICompatible)
                == ["https://api.x.ai", "https://api.x.ai/v1"])
        #expect(ModelEndpointAddress.candidateBaseURLs(forNormalizedAddress: "https://api.x.ai/v1", kind: .openAICompatible)
                == ["https://api.x.ai/v1"])
        #expect(ModelEndpointAddress.candidateBaseURLs(forNormalizedAddress: "https://api.anthropic.com", kind: .anthropic)
                == ["https://api.anthropic.com"])
        #expect(ModelEndpointAddress.candidateBaseURLs(forNormalizedAddress: "", kind: .openAICompatible) == [])
    }

    @Test func guessesTheAPIFormatFromTheHost() {
        #expect(ModelEndpointAddress.likelyKind(forNormalizedAddress: "https://api.anthropic.com") == .anthropic)
        #expect(ModelEndpointAddress.likelyKind(forNormalizedAddress: "https://generativelanguage.googleapis.com/v1beta") == .gemini)
        #expect(ModelEndpointAddress.likelyKind(forNormalizedAddress: "https://api.groq.com/openai/v1") == .openAICompatible)
    }

    @Test func tellsAddressesFromOtherText() {
        #expect(ModelEndpointAddress.looksLikeAddress("https://api.x.ai/v1"))
        #expect(ModelEndpointAddress.looksLikeAddress("api.groq.com/openai/v1"))
        #expect(ModelEndpointAddress.looksLikeAddress("localhost:11434"))
        #expect(!ModelEndpointAddress.looksLikeAddress("groq"))
        #expect(!ModelEndpointAddress.looksLikeAddress("claude pro"))
        #expect(!ModelEndpointAddress.looksLikeAddress("gsk_abcdefghijklmnopqrstuvwxyz"))
    }

    @Test func readsTheHostOfAnAddress() {
        #expect(ModelEndpointAddress.host(of: "https://api.x.ai/v1") == "api.x.ai")
        #expect(ModelEndpointAddress.host(of: "") == nil)
    }

    @Test func explainsConnectionProblemsInFull() {
        let rejected = LanguageModelProviderError.httpError(statusCode: 401, body: "{\"error\":{\"message\":\"Invalid API Key\"}}")
        #expect(ModelConnectionProblem.message(for: rejected, baseURL: "https://api.groq.com/openai/v1", runsLocally: false)
                == "The key was rejected (HTTP 401): Invalid API Key")
        let missing = LanguageModelProviderError.httpError(statusCode: 404, body: "<html>not found</html>")
        #expect(ModelConnectionProblem.message(for: missing, baseURL: "https://gw.example.com", runsLocally: false)
                == "Nothing answered at this address (HTTP 404). Check it — most end in /v1.")
        let unknownModel = LanguageModelProviderError.httpError(
            statusCode: 404, body: "{\"error\":{\"message\":\"The model `grok-9` does not exist or you do not have access to it.\"}}")
        #expect(ModelConnectionProblem.message(for: unknownModel, baseURL: "https://api.x.ai/v1", runsLocally: false)
                == "The service answered HTTP 404: The model `grok-9` does not exist or you do not have access to it.")
        let limited = LanguageModelProviderError.httpError(statusCode: 429, body: "{\"message\":\"slow down\"}")
        #expect(ModelConnectionProblem.message(for: limited, baseURL: "https://x", runsLocally: false)
                == "The service is rate-limiting this key (HTTP 429): slow down")
        let other = LanguageModelProviderError.httpError(statusCode: 400, body: "{\"error\":{\"message\":\"model `x` does not exist\"}}")
        #expect(ModelConnectionProblem.message(for: other, baseURL: "https://x", runsLocally: false)
                == "The service answered HTTP 400: model `x` does not exist")
        let longBody = String(repeating: "a", count: 900)
        #expect(ModelConnectionProblem.message(for: LanguageModelProviderError.httpError(statusCode: 500, body: longBody),
                                               baseURL: "https://x", runsLocally: false).count < 560)
        let unreachable = URLError(.cannotConnectToHost)
        #expect(ModelConnectionProblem.message(for: unreachable, baseURL: "http://localhost:1234/v1", runsLocally: true)
                == "Couldn't reach the server at localhost:1234. Is it running?")
        #expect(ModelConnectionProblem.message(for: URLError(.cannotFindHost), baseURL: "https://api.exmple.com/v1", runsLocally: false)
                == "Couldn't reach api.exmple.com. Check the address and your internet connection.")
        #expect(ModelConnectionProblem.message(for: LanguageModelProviderError.missingConfiguration("invalid base URL"),
                                               baseURL: "", runsLocally: false)
                == "That address isn't valid. It should look like https://api.example.com/v1.")
    }

    @Test func aNotFoundWithNothingReadableBlamesTheAddress() {
        let emptyNotFound = LanguageModelProviderError.httpError(statusCode: 404, body: "")
        #expect(ModelConnectionProblem.message(for: emptyNotFound, baseURL: "https://gw.example.com", runsLocally: false)
                == "Nothing answered at this address (HTTP 404). Check it — most end in /v1.")
        let htmlNotFound = LanguageModelProviderError.httpError(statusCode: 404, body: "<!doctype html><title>404</title>")
        #expect(ModelConnectionProblem.message(for: htmlNotFound, baseURL: "https://gw.example.com", runsLocally: false)
                == "Nothing answered at this address (HTTP 404). Check it — most end in /v1.")
        let ollamaStyleNotFound = LanguageModelProviderError.httpError(statusCode: 404, body: "{\"error\":\"model 'llama9' not found\"}")
        #expect(ModelConnectionProblem.message(for: ollamaStyleNotFound, baseURL: "http://localhost:11434/v1", runsLocally: true)
                == "The service answered HTTP 404: model 'llama9' not found")
    }

    @Test func aMissingClaudeOrGeminiKeyAsksForTheKeyNotTheAddress() {
        for configuration in [ProviderConfiguration.directAnthropic(),
                              LanguageModelProviderCatalog.preset(withIdentifier: "gemini")!.makeConfiguration()] {
            do {
                _ = try ProviderConfigurationStore.makeProvider(for: configuration, apiKey: nil)
                Issue.record("a provider was made without its key")
            } catch {
                #expect(ModelConnectionProblem.message(for: error, baseURL: configuration.baseURL, runsLocally: false)
                        == "Add its API key.")
            }
        }
    }

    @Test func tellsTheUsersOwnNetworkFromThisMacAndTheInternet() {
        #expect(ModelEndpointAddress.isPrivateNetworkIPv4Address("10.0.0.5"))
        #expect(ModelEndpointAddress.isPrivateNetworkIPv4Address("172.16.4.2"))
        #expect(ModelEndpointAddress.isPrivateNetworkIPv4Address("172.31.255.1"))
        #expect(ModelEndpointAddress.isPrivateNetworkIPv4Address("192.168.1.20"))
        #expect(!ModelEndpointAddress.isPrivateNetworkIPv4Address("172.32.0.1"))
        #expect(!ModelEndpointAddress.isPrivateNetworkIPv4Address("172.15.0.1"))
        #expect(!ModelEndpointAddress.isPrivateNetworkIPv4Address("8.8.8.8"))
        #expect(!ModelEndpointAddress.isPrivateNetworkIPv4Address("127.0.0.1"))
        #expect(!ModelEndpointAddress.isPrivateNetworkIPv4Address("api.x.ai"))
        #expect(ModelEndpointAddress.isOnPrivateNetwork("http://192.168.1.20:1234/v1"))
        #expect(!ModelEndpointAddress.isOnPrivateNetwork("https://api.x.ai/v1"))
        #expect(!ModelEndpointAddress.isOnPrivateNetwork(""))
    }

    // MARK: - What Continue's model lists add up to

    private func httpFailure(_ statusCode: Int, body: String = "") -> Error {
        LanguageModelProviderError.httpError(statusCode: statusCode, body: body)
    }

    @Test func theFirstListWithModelsWins() {
        let decision = ModelEndpointListing.decision(
            for: [.failed(baseURL: "https://api.x.ai", error: httpFailure(404)),
                  .listed(baseURL: "https://api.x.ai/v1", modelIdentifiers: ["grok-4.7"])],
            fallbackBaseURL: "https://api.x.ai", runsLocally: false)
        #expect(decision == .showModels(modelIdentifiers: ["grok-4.7"], workingBaseURL: "https://api.x.ai/v1"))
    }

    @Test func aRejectedKeyBeatsAPageThatListedNothing() {
        let decision = ModelEndpointListing.decision(
            for: [.listed(baseURL: "https://gw.example.com", modelIdentifiers: []),
                  .failed(baseURL: "https://gw.example.com/v1", error: httpFailure(401, body: "{\"error\":{\"message\":\"Invalid key\"}}"))],
            fallbackBaseURL: "https://gw.example.com", runsLocally: false)
        #expect(decision == .showProblem(message: "The key was rejected (HTTP 401): Invalid key"))
    }

    @Test func amongEmptyAnswersV1IsPreferred() {
        let decision = ModelEndpointListing.decision(
            for: [.listed(baseURL: "https://gw.example.com", modelIdentifiers: []),
                  .listed(baseURL: "https://gw.example.com/v1", modelIdentifiers: [])],
            fallbackBaseURL: "https://gw.example.com", runsLocally: false)
        #expect(decision == .showModels(modelIdentifiers: [], workingBaseURL: "https://gw.example.com/v1"))

        let onlyBareHostAnswered = ModelEndpointListing.decision(
            for: [.listed(baseURL: "https://gw.example.com", modelIdentifiers: []),
                  .failed(baseURL: "https://gw.example.com/v1", error: URLError(.timedOut))],
            fallbackBaseURL: "https://gw.example.com", runsLocally: false)
        #expect(onlyBareHostAnswered == .showModels(modelIdentifiers: [], workingBaseURL: "https://gw.example.com"))
    }

    @Test func withOnlyFailuresA404IsToldLast() {
        let decision = ModelEndpointListing.decision(
            for: [.failed(baseURL: "http://localhost:1234", error: httpFailure(404)),
                  .failed(baseURL: "http://localhost:1234/v1", error: URLError(.cannotConnectToHost))],
            fallbackBaseURL: "http://localhost:1234", runsLocally: true)
        #expect(decision == .showProblem(message: "Couldn't reach the server at localhost:1234. Is it running?"))

        let onlyNotFound = ModelEndpointListing.decision(
            for: [.failed(baseURL: "https://gw.example.com", error: httpFailure(404, body: "<html></html>"))],
            fallbackBaseURL: "https://gw.example.com", runsLocally: false)
        #expect(onlyNotFound == .showProblem(message: "Nothing answered at this address (HTTP 404). Check it — most end in /v1."))

        let nothingTried = ModelEndpointListing.decision(for: [], fallbackBaseURL: "", runsLocally: false)
        #expect(nothingTried == .showProblem(message: "That address isn't valid. It should look like https://api.example.com/v1."))
    }
}
