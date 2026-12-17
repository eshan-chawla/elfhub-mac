//
//  AddLanguageModelSearchTests.swift
//  elfhubTests
//
//  The "Add a model" search: pasted keys and addresses are recognised, Grok
//  and Groq are told apart, subscriptions get a one-line note, and a model
//  list is narrowed to chat models.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct AddLanguageModelSearchTests {

    @Test func recognisesKeysByTheirPrefix() {
        #expect(ServiceKeyRecognizer.recognize(" xai-abcdefghijklmnopqrstuvwxyz0123 ") == .service(.xAI))
        #expect(ServiceKeyRecognizer.recognize("gsk_abcdefghijklmnopqrstuvwxyz0123") == .service(.groq))
        #expect(ServiceKeyRecognizer.recognize("sk-ant-api03-abcdefghijklmnopqrstu") == .service(.anthropic))
        #expect(ServiceKeyRecognizer.recognize("sk-or-v1-abcdefghijklmnopqrstuvwx") == .service(.openRouter))
        #expect(ServiceKeyRecognizer.recognize("sk-proj-abcdefghijklmnopqrstuvwxyz") == .service(.openAI))
        #expect(ServiceKeyRecognizer.recognize("AIzaSyAbcdefghijklmnopqrstuvwxyz012") == .service(.gemini))
        #expect(ServiceKeyRecognizer.recognize("sk_abcdefghijklmnopqrstuvwxyz012345") == .service(.elevenLabs))
        #expect(ServiceKeyRecognizer.recognize("crsr_abcdefghijklmnopqrstuvwxyz0123") == .grokBuildAgentKey)
        // A generic "sk-" key could be OpenAI, DeepSeek or many others: not guessed.
        #expect(ServiceKeyRecognizer.recognize("sk-abcdefghijklmnopqrstuvwxyz012345") == nil)
        #expect(ServiceKeyRecognizer.recognize("xai-short") == nil)
        #expect(ServiceKeyRecognizer.recognize("xai rocks and grok") == nil)
    }

    @Test func subscriptionsGetAOneLineNote() {
        #expect(ModelSubscriptionNote.note(forSearchText: "Cursor")?.contains("only inside Grok Build") == true)
        #expect(ModelSubscriptionNote.note(forSearchText: "grok build credits")?.contains("xAI API key") == true)
        #expect(ModelSubscriptionNote.note(forSearchText: "claude pro")?.contains("Anthropic API key") == true)
        #expect(ModelSubscriptionNote.note(forSearchText: "gemini advanced")?.contains("Gemini API key") == true)
        #expect(ModelSubscriptionNote.note(forSearchText: "chatgpt plus")?.contains("choose ChatGPT plan") == true)
        #expect(ModelSubscriptionNote.note(forSearchText: "groq") == nil)
    }

    @Test func onlyChatModelsAreListed() {
        let listed = ["whisper-large-v3", "llama-3.3-70b-versatile", "playai-tts", "meta-llama/llama-guard-4-12b",
                      "text-embedding-3-small", "gpt-4o-mini-transcribe", "openai/gpt-oss-120b", "gpt-image-1"]
        #expect(ChatModelListFilter.chatModels(from: listed) == ["llama-3.3-70b-versatile", "openai/gpt-oss-120b"])
        #expect(ChatModelListFilter.chatModels(from: ["whisper-large-v3"]) == ["whisper-large-v3"],
                "never filter a list down to nothing")
        #expect(ChatModelListFilter.chatModels(from: []) == [])
    }

    @Test func grokAndGroqAreToldApart() {
        let grokResults = LanguageModelAddSearch.outcome(forSearchText: "grok").results
        #expect(grokResults.first == .choice(.preset(LanguageModelProviderCatalog.preset(withIdentifier: "xai")!)))
        #expect(LanguageModelProviderCatalog.preset(withIdentifier: "groq")!.summary.contains("not Grok"))
        #expect(LanguageModelProviderCatalog.preset(withIdentifier: "xai")!.summary.contains("xAI API key"))
    }

    @Test func pastingAnAddressOrAKeyOffersToUseIt() {
        #expect(LanguageModelAddSearch.outcome(forSearchText: "api.groq.com/openai/v1").results.first
                == .pastedAddress("https://api.groq.com/openai/v1"))
        #expect(LanguageModelAddSearch.outcome(forSearchText: "gsk_abcdefghijklmnopqrstuvwxyz0123").results
                == [.pastedKey(provider: .groq, key: "gsk_abcdefghijklmnopqrstuvwxyz0123")])
        #expect(LanguageModelAddSearch.outcome(forSearchText: "crsr_abcdefghijklmnopqrstuvwxyz0123").results
                == [.keyNotForLanguageModels(.grokBuildAgentKey)])
        #expect(LanguageModelAddSearch.outcome(forSearchText: "sk_abcdefghijklmnopqrstuvwxyz012345").results
                == [.keyNotForLanguageModels(.service(.elevenLabs))])
    }

    @Test func emptySearchListsCustomFirstThenEveryChoice() {
        let results = LanguageModelAddSearch.outcome(forSearchText: "").results
        #expect(results.first == .choice(.customEndpoint))
        #expect(results.count == 1 + LanguageModelAddChoices.groups.flatMap(\.choices).count)
        #expect(LanguageModelAddSearch.outcome(forSearchText: "url").results.first == .choice(.customEndpoint))
        #expect(LanguageModelAddSearch.outcome(forSearchText: "zzzz-nothing").results == [.choice(.customEndpoint)],
                "Custom URL is always offered when nothing matches")
    }

    @Test func aCustomEndpointStartsTextOnlyWithTools() {
        let custom = LanguageModelProviderCatalog.customOpenAICompatibleConfiguration()
        #expect(!custom.supportsVision, "a screenshot with every message breaks text-only models")
        #expect(custom.supportsToolCalling)
    }
}
