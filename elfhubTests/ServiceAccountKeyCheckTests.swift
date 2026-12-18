//
//  ServiceAccountKeyCheckTests.swift
//  elfhubTests
//
//  Settings › Providers and keys › Check key: what each service's answer is called.
//  Every answer here is stubbed from the service's documented response; no
//  request leaves the test host.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ServiceAccountKeyCheckTests {

    private let openRouterKind = ServiceAccountKind(provider: .openRouter)
    private let elevenLabsKind = ServiceAccountKind(provider: .elevenLabs)
    private let assemblyAIKind = ServiceAccountKind(provider: .assemblyAI)
    private let geminiKind = ServiceAccountKind(provider: .gemini)

    private let permissionMessage = "This key works for speech but can't read your account (it lacks the user_read permission)."

    private func data(_ json: String) -> Data { Data(json.utf8) }

    private func answer(for kind: ServiceAccountKind, statusCode: Int, body: String) -> String {
        ServiceAccountKeyCheck.message(forKind: kind, statusCode: statusCode, responseData: data(body))
    }

    // MARK: - The request

    @Test func openRouterIsCheckedWithTheKeyRequestNotTheModelList() throws {
        let request = try #require(ServiceAccountKeyCheck.checkRequest(kind: openRouterKind, key: "sk-or-secret"))
        #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/key")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-secret")
    }

    @Test func aCheckRequestCarriesTheKeyOnlyInItsHeader() throws {
        for kind in [openRouterKind, elevenLabsKind, assemblyAIKind] {
            let request = try #require(ServiceAccountKeyCheck.checkRequest(kind: kind, key: "secret-key-value"))
            #expect(request.url?.absoluteString.contains("secret-key-value") == false)
            #expect(request.httpBody == nil)
        }
    }

    @Test func aModelServiceWithAPublicListHasNoPlainCheckRequest() {
        #expect(ServiceAccountKeyCheck.checkRequest(kind: geminiKind, key: "k") == nil)
        #expect(ServiceAccountKeyCheck.checkRequest(kind: ServiceAccountKind(provider: .openAI), key: "k") == nil)
    }

    // MARK: - OpenRouter

    @Test func openRouterAcceptsAKeyItsKeyRequestAnswersFor() {
        let message = answer(for: openRouterKind, statusCode: 200, body: #"{"data":{"label":"sk-or-v1-abc","usage":0.5,"limit":null}}"#)
        #expect(message == "The key works.")
    }

    @Test func openRouterRefusingTheKeyIsSaidSo() {
        let message = answer(for: openRouterKind, statusCode: 401, body: #"{"error":{"message":"User not found.","code":401}}"#)
        #expect(message == "OpenRouter didn't accept the key. Check it and try again.")
    }

    @Test func anOpenRouterAnswerWithoutTheKeyDataIsNeverCalledWorking() {
        #expect(answer(for: openRouterKind, statusCode: 200, body: #"{"models":[]}"#) != "The key works.")
        #expect(answer(for: openRouterKind, statusCode: 200, body: "<html>proxy</html>") != "The key works.")
    }

    // MARK: - ElevenLabs

    @Test func anElevenLabsKeyThatLacksUserReadIsNamedAsSpeechOnly() {
        let body = #"{"detail":{"status":"missing_permissions","message":"The API key you used is missing the permission user_read to execute this operation."}}"#
        #expect(answer(for: elevenLabsKind, statusCode: 401, body: body) == permissionMessage)
    }

    @Test func anElevenLabsKeyItRefusedIsNotCalledSpeechOnly() {
        let body = #"{"detail":{"status":"invalid_api_key","message":"Invalid API key"}}"#
        #expect(answer(for: elevenLabsKind, statusCode: 401, body: body) == "ElevenLabs didn't accept the key. Check it and try again.")
        #expect(answer(for: elevenLabsKind, statusCode: 401, body: "") == "ElevenLabs didn't accept the key. Check it and try again.")
        #expect(answer(for: elevenLabsKind, statusCode: 401, body: #"{"detail":"nope"}"#) == "ElevenLabs didn't accept the key. Check it and try again.")
    }

    @Test func anElevenLabs403IsTheSamePermissionMessage() {
        #expect(answer(for: elevenLabsKind, statusCode: 403, body: "") == permissionMessage)
    }

    @Test func anElevenLabsKeyWithPlanAccessWorks() {
        #expect(answer(for: elevenLabsKind, statusCode: 200, body: #"{"tier":"starter","character_count":10}"#) == "The key works.")
    }

    @Test func theBalanceCheckNamesAMissingElevenLabsPermissionToo() {
        let body = data(#"{"detail":{"status":"missing_permissions","message":"x"}}"#)
        let explanation = ProviderAccountBalanceService.elevenLabs.explanation(forFailedStatusCode: 401, responseData: body)
        #expect(explanation == "This key can't read your plan. On ElevenLabs, give the key the “User: read” permission.")
        let refusedExplanation = ProviderAccountBalanceService.elevenLabs.explanation(forFailedStatusCode: 401, responseData: Data())
        #expect(refusedExplanation == "ElevenLabs didn't accept the key.")
    }

    @Test func aServiceInTroubleIsAskedAgainLaterOnlyForItsOwnErrors() {
        #expect(ProviderAccountBalanceService.elevenLabs.explanation(forFailedStatusCode: 503, responseData: Data())
            == "Couldn't check (ElevenLabs answered 503). Try again later.")
        #expect(ProviderAccountBalanceService.elevenLabs.explanation(forFailedStatusCode: 404, responseData: Data())
            == "Couldn't check (ElevenLabs answered 404).")
        #expect(answer(for: openRouterKind, statusCode: 404, body: "") == "Couldn't check (OpenRouter answered 404).")
    }

    // MARK: - AssemblyAI

    @Test func assemblyAIAnswersAreReadByStatus() {
        #expect(answer(for: assemblyAIKind, statusCode: 200, body: #"{"transcripts":[]}"#) == "The key works.")
        #expect(answer(for: assemblyAIKind, statusCode: 401, body: #"{"error":"Authentication error"}"#) == "AssemblyAI didn't accept the key. Check it and try again.")
    }

    // MARK: - Unexpected answers never read as working

    @Test func anUnreadableSuccessAnswerFallsBackToTheGenericMessage() {
        for kind in [openRouterKind, elevenLabsKind, assemblyAIKind] {
            let message = answer(for: kind, statusCode: 200, body: "not json")
            #expect(message.hasPrefix("Couldn't check"), "\(kind.displayName): \(message)")
        }
    }

    @Test func anOtherStatusSaysWhatTheServiceAnswered() {
        #expect(answer(for: openRouterKind, statusCode: 500, body: "") == "Couldn't check (OpenRouter answered 500). Try again later.")
    }

    // MARK: - Gemini and the model lists

    private let geminiInvalidKeyBody = """
    {"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT",\
    "details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"API_KEY_INVALID","domain":"googleapis.com"}]}}
    """

    @Test func geminiRefusingTheKeyWithA400IsSaidSo() {
        let failure = LanguageModelProviderError.httpError(statusCode: 400, body: geminiInvalidKeyBody)
        #expect(ServiceAccountKeyCheck.message(forModelListFailure: failure, kind: geminiKind) == "Google Gemini didn't accept the key. Check it and try again.")
    }

    @Test func aGemini400ForAnotherReasonStaysACouldntCheck() {
        let failure = LanguageModelProviderError.httpError(statusCode: 400, body: #"{"error":{"code":400,"status":"INVALID_ARGUMENT","details":[{"reason":"OTHER"}]}}"#)
        #expect(ServiceAccountKeyCheck.message(forModelListFailure: failure, kind: geminiKind).hasPrefix("Couldn't check"))
    }

    @Test func aModelListRefusalWith401Or403IsStillTheKeyBeingRefused() {
        let openAIKind = ServiceAccountKind(provider: .openAI)
        for statusCode in [401, 403] {
            let failure = LanguageModelProviderError.httpError(statusCode: statusCode, body: "")
            #expect(ServiceAccountKeyCheck.message(forModelListFailure: failure, kind: openAIKind) == "OpenAI didn't accept the key. Check it and try again.")
        }
    }

    @Test func aGeminiInvalidKeyBodyIsRecognisedOnlyOnA400() {
        #expect(ServiceAccountKeyCheck.isGeminiInvalidKeyAnswer(statusCode: 400, responseData: data(geminiInvalidKeyBody)))
        #expect(!ServiceAccountKeyCheck.isGeminiInvalidKeyAnswer(statusCode: 500, responseData: data(geminiInvalidKeyBody)))
        #expect(!ServiceAccountKeyCheck.isGeminiInvalidKeyAnswer(statusCode: 400, responseData: data("garbage")))
    }

    // MARK: - Running a check with a stubbed answer

    @Test func checkingAKeyUsesTheStubbedAnswerAndNeverTheNetwork() async {
        var requestsSent: [URLRequest] = []
        let message = await ServiceAccountKeyCheck.check(kind: elevenLabsKind, key: "xi-key") { request in
            requestsSent.append(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"detail":{"status":"missing_permissions"}}"#.utf8), response)
        }
        #expect(message == permissionMessage)
        #expect(requestsSent.count == 1)
        #expect(requestsSent.first?.value(forHTTPHeaderField: "xi-api-key") == "xi-key")
    }
}

// MARK: - Model-list services go through the same request path

@MainActor
struct ServiceAccountModelListKeyCheckTests {

    private let geminiKind = ServiceAccountKind(provider: .gemini)
    private let openAIKind = ServiceAccountKind(provider: .openAI)
    private let anthropicKind = ServiceAccountKind(provider: .anthropic)

    private func stubbedCheck(
        kind: ServiceAccountKind,
        key: String = "secret-key-value",
        statusCode: Int = 200,
        body: String
    ) async -> (message: String, requestsSent: [URLRequest]) {
        var requestsSent: [URLRequest] = []
        let message = await ServiceAccountKeyCheck.check(kind: kind, key: key) { request in
            requestsSent.append(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), response)
        }
        return (message, requestsSent)
    }

    @Test func aGeminiModelListCheckSendsOneRequestWithTheKeyOnlyInItsHeader() async throws {
        let (message, requestsSent) = await stubbedCheck(kind: geminiKind, body: #"{"models":[{"name":"models/gemini-x","supportedGenerationMethods":["generateContent"]}]}"#)
        #expect(requestsSent.count == 1)
        let request = try #require(requestsSent.first)
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "secret-key-value")
        #expect(request.url?.absoluteString.contains("secret-key-value") == false)
        #expect(message == "The key works · 1 models.")
    }

    @Test func anHTMLOrEmptyObjectAnswerIsNeverCalledWorkingOnAnyModelService() async {
        for kind in [geminiKind, openAIKind, anthropicKind] {
            for body in ["<html>Sign in to the Wi-Fi</html>", "{}"] {
                let (message, requestsSent) = await stubbedCheck(kind: kind, body: body)
                #expect(requestsSent.count == 1)
                #expect(message.hasPrefix("Couldn't check"), "\(kind.displayName) with \(body): \(message)")
            }
        }
    }

    @Test func aValidModelListWorksAndAnEmptyListThatIsPresentIsFine() async {
        let openAIAnswer = await stubbedCheck(kind: openAIKind, body: #"{"data":[{"id":"gpt-a"},{"id":"gpt-b"}]}"#)
        #expect(openAIAnswer.message == "The key works · 2 models.")
        let emptyOpenAIAnswer = await stubbedCheck(kind: openAIKind, body: #"{"data":[]}"#)
        #expect(emptyOpenAIAnswer.message == "The key works.")
        let emptyGeminiAnswer = await stubbedCheck(kind: geminiKind, body: #"{"models":[]}"#)
        #expect(emptyGeminiAnswer.message == "The key works.")
    }

    @Test func aRefusedModelListStillNamesTheKeyBeingRefused() async {
        let answer = await stubbedCheck(kind: openAIKind, statusCode: 401, body: "")
        #expect(answer.message == "OpenAI didn't accept the key. Check it and try again.")
        let geminiAnswer = await stubbedCheck(
            kind: geminiKind, statusCode: 400,
            body: #"{"error":{"code":400,"details":[{"reason":"API_KEY_INVALID"}]}}"#
        )
        #expect(geminiAnswer.message == "Google Gemini didn't accept the key. Check it and try again.")
    }
}
