//
//  ScreenAgentSettings.swift
//  elfhub
//
//  Which model the screen agent (the sub-agent that does the clicking and
//  typing) uses. The user may pick a faster, cheaper model for it in
//  Settings › Tools & capabilities; with no pick it uses the Elf's own model.
//  All decisions are in the pure `configuration(...)`; the store extension
//  only looks things up.
//

import Foundation

nonisolated enum ScreenAgentSettings {

    static let chosenConfigurationIdentifierKey = "screenAgentConfigurationIdentifier"

    static func chosenConfigurationIdentifier(userDefaults: UserDefaults = .standard) -> UUID? {
        userDefaults.string(forKey: chosenConfigurationIdentifierKey).flatMap(UUID.init(uuidString:))
    }

    static func setChosenConfigurationIdentifier(_ chosenConfigurationIdentifier: UUID?, userDefaults: UserDefaults = .standard) {
        if let chosenConfigurationIdentifier {
            userDefaults.set(chosenConfigurationIdentifier.uuidString, forKey: chosenConfigurationIdentifierKey)
        } else {
            userDefaults.removeObject(forKey: chosenConfigurationIdentifierKey)
        }
    }

    /// A model can act when it sees images and calls tools.
    static func canActOnScreen(_ configuration: ProviderConfiguration) -> Bool {
        configuration.supportsVision && configuration.supportsToolCalling
    }

    /// The chosen model when it's ready and can act; else the Elf's own model
    /// when that can act; else nil (no screen agent).
    static func configuration(
        chosenConfiguration: ProviderConfiguration?,
        isChosenConfigurationReady: Bool,
        elfTurnConfiguration: ProviderConfiguration
    ) -> ProviderConfiguration? {
        if let chosenConfiguration, isChosenConfigurationReady, canActOnScreen(chosenConfiguration) {
            return chosenConfiguration
        }
        return canActOnScreen(elfTurnConfiguration) ? elfTurnConfiguration : nil
    }
}

extension ProviderConfigurationStore {

    /// The screen agent's model for a turn answered by `elfTurnConfiguration`.
    func screenAgentConfiguration(elfTurnConfiguration: ProviderConfiguration) -> ProviderConfiguration? {
        let chosenConfiguration = ScreenAgentSettings.chosenConfigurationIdentifier().flatMap { chosenIdentifier in
            configurations.first { $0.id == chosenIdentifier }
        }
        // Resolve the chosen model the way a turn would (a paused ChatGPT plan
        // gives its fallback), without `configurationForNextTurn(preferred…)`,
        // which answers with the main model when the preferred one isn't ready.
        let resolvedChosenConfiguration = chosenConfiguration.flatMap { chosen in
            LanguageModelTurnRouting.configurationForNextTurn(
                activeConfiguration: chosen,
                fallbackConfiguration: fallbackConfiguration,
                isFallbackReady: fallbackConfiguration.map(isReady) ?? false,
                canUseChatGPTPlan: ChatGPTPlanAccount.shared.canUsePlan,
                chatGPTPlanUnavailableSince: chatGPTPlanUnavailableSince,
                now: Date()
            )
        }
        return ScreenAgentSettings.configuration(
            chosenConfiguration: resolvedChosenConfiguration,
            isChosenConfigurationReady: resolvedChosenConfiguration.map(isReady) ?? false,
            elfTurnConfiguration: elfTurnConfiguration
        )
    }
}
