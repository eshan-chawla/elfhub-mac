//
//  ModelEndpointAddressTests.swift
//  elfhubTests
//
//  Cleaning up a typed model address, and the full-sentence connection problems.
//

import Foundation
import Testing
@testable import elfhub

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
}
