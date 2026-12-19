//
//  DictationCleanupOnThisMac.swift
//  elfhub
//
//  Dictation cleanup with a model on this Mac (Ollama), picked under "Clean
//  up" in Settings › Controls › Dictate into any app: the words never leave
//  the Mac. The cleanup request goes to Ollama's OpenAI-compatible API on
//  localhost, like a local language model in Settings › Models. Loading a
//  model into memory takes seconds, so when a take starts with cleanup on,
//  one empty request asks Ollama to load the model and keep it loaded for
//  a while; by the time the user lets go, it's ready. Nothing here runs in
//  the unit-test host.
//

import Foundation

/// Which model cleans up a Dictate take.
enum DictationCleanupModelChoice: String, CaseIterable {
    /// The language model chosen in Settings › Models.
    case yourLanguageModel
    /// A model on this Mac, through Ollama.
    case modelOnThisMac
}

enum DictationCleanupOnThisMac {
    static let ollamaBaseURLString = "http://localhost:11434"
    /// How long Ollama keeps the model loaded after the warm-up.
    static let keepAliveDuration = "10m"
    /// A key press warms the same model again only after this long.
    static let minimumSecondsBetweenWarmUps: TimeInterval = 30

    /// The cleanup model as a language model configuration, for the usual
    /// OpenAI-compatible provider.
    static func providerConfiguration(ollamaModelName: String) -> ProviderConfiguration {
        ProviderConfiguration(
            kind: .openAICompatible,
            displayName: String(localized: "\(ollamaModelName) on this Mac", comment: "Name of the dictation cleanup model run by Ollama."),
            baseURL: LocalModelServerPreset.ollama.defaultBaseURL,
            model: ollamaModelName,
            supportsVision: false,
            supportsToolCalling: false,
            presetIdentifier: LocalModelServerPreset.ollama.rawValue
        )
    }

    /// The configuration for a model the user picked earlier, only when this
    /// session read Ollama's list successfully and the pick is in it. The list
    /// leaves cloud entries out, so a cloud pick, an unlisted pick, an unread
    /// list (nil) and a failed read all give nil: cleanup then behaves as if no
    /// model on this Mac was picked, and nothing is sent to it.
    static func providerConfigurationForSavedPick(
        ollamaModelName: String,
        localModelNamesReadThisSession: [String]?
    ) -> ProviderConfiguration? {
        guard let localModelNamesReadThisSession,
              !OllamaWireFormat.isCloudModelName(ollamaModelName),
              localModelNamesReadThisSession.contains(where: { OllamaWireFormat.modelNamesMatch($0, ollamaModelName) }) else {
            return nil
        }
        return providerConfiguration(ollamaModelName: ollamaModelName)
    }

    /// Ollama loads a model when asked to generate from an empty prompt.
    static func warmUpRequest(ollamaModelName: String) -> URLRequest {
        var request = URLRequest(url: URL(string: ollamaBaseURLString + "/api/generate")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Loading a big model can take a while; nobody waits on this.
        request.timeoutInterval = 120
        let body: [String: Any] = [
            "model": ollamaModelName,
            "prompt": "",
            "keep_alive": keepAliveDuration,
            "stream": false,
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// When a key press should warm the model. Pure.
    struct WarmUpSchedule {
        private var lastWarmedModelName: String?
        private var lastWarmUpDate: Date?

        mutating func shouldWarmUp(ollamaModelName: String, now: Date) -> Bool {
            if ollamaModelName == lastWarmedModelName,
               let lastWarmUpDate,
               now.timeIntervalSince(lastWarmUpDate) < DictationCleanupOnThisMac.minimumSecondsBetweenWarmUps {
                return false
            }
            lastWarmedModelName = ollamaModelName
            lastWarmUpDate = now
            return true
        }
    }

    @MainActor private static var warmUpSchedule = WarmUpSchedule()

    /// Asks Ollama to load the model, without waiting for it.
    @MainActor static func warmUp(ollamaModelName: String) {
        guard warmUpSchedule.shouldWarmUp(ollamaModelName: ollamaModelName, now: Date()) else { return }
        let request = warmUpRequest(ollamaModelName: ollamaModelName)
        Task.detached(priority: .utility) {
            // Ollama not running is found out (and said) when cleanup runs.
            _ = try? await URLSession.shared.data(for: request)
        }
    }
}
