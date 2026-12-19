//
//  ScreenAgentSettings.swift
//  elfhub
//
//  Which model the screen agent (the sub-agent that does the clicking and
//  typing) uses. The user may pick a faster, cheaper model for it in
//  Settings › Tools and capabilities; with no pick it uses the Elf's own model.
//  Which of those is first is the pure `configuration(...)`; the store
//  extension looks things up and goes on through the fallback list, keeping
//  only models that can act on the screen.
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

    /// The model the cloud tick is judged against when screen work goes on through the fallback list: the user's own
    /// model for that work. That is the model they chose for screen work when the work starts from it, else the Elf's
    /// own model (`elfPrimaryConfiguration`), never a fallback answering the Elf's turn in its place. Otherwise a
    /// cloud fallback ticked for a model on this Mac would let every unticked cloud model take its screenshots.
    static func privacyOriginConfiguration(
        screenAgentPrimaryConfiguration: ProviderConfiguration,
        chosenConfiguration: ProviderConfiguration?,
        elfPrimaryConfiguration: ProviderConfiguration
    ) -> ProviderConfiguration {
        if let chosenConfiguration, chosenConfiguration.id == screenAgentPrimaryConfiguration.id {
            return chosenConfiguration
        }
        return elfPrimaryConfiguration
    }

    static let mainModelCannotCallToolsDetail = String(
        localized: "Your main model can't call tools, so Elfs can point but not hand work to the screen agent. Pick a model that can call tools in Settings › Models.",
        comment: "Settings › Models: screen agent row when the main model can't call tools."
    )
    static let noModelCanActDetail = String(
        localized: "Acting on the screen needs a model that can see images and call tools. Add one in Settings › Models.",
        comment: "Settings › Models: screen agent row when no model can act."
    )
    static let mainModelCannotActDetail = String(
        localized: "Your main model can't act on the screen. Pick a model here for screen work.",
        comment: "Settings › Models: screen agent row when the main model can't act."
    )
    static let screenAgentExplanationDetail = String(
        localized: "The screen agent does the clicking and typing. A faster, cheaper model here makes long tasks quicker; the Elf still plans and talks with its own model.",
        comment: "Settings › Models: what the screen agent's model is for."
    )
    static let screenAgentShortExplanationDetail = String(
        localized: "The screen agent clicks and types; the Elf still plans with its own model.",
        comment: "Settings › Models: short note on what the screen agent does."
    )

    /// The line under "Model for screen work". It says why acting is
    /// unavailable when it is, since nothing else in Settings would: the
    /// hand-over is a tool, so the main model must call tools whatever is
    /// chosen here; and with nothing chosen, the main model itself acts.
    static func settingsDetail(
        mainConfiguration: ProviderConfiguration?,
        chosenConfiguration: ProviderConfiguration?,
        modelsThatCanAct: [ProviderConfiguration]
    ) -> String {
        if let mainConfiguration, !mainConfiguration.supportsToolCalling {
            return mainModelCannotCallToolsDetail
        }
        if modelsThatCanAct.isEmpty {
            return noModelCanActDetail
        }
        if chosenConfiguration == nil, let mainConfiguration, !canActOnScreen(mainConfiguration) {
            return mainModelCannotActDetail
        }
        return screenAgentExplanationDetail
    }
}

extension ProviderConfigurationStore {

    /// The screen agent's model for work whose Elf answers with `elfTurnConfiguration`: the model chosen for screen
    /// work when it's ready and can act, else the Elf's answering model when that can act
    /// (`ScreenAgentSettings.configuration`), then the fallback list, taking only models that can act on the screen.
    /// `elfPrimaryConfiguration` is the Elf's own model, which `elfTurnConfiguration` may be a fallback for: the cloud
    /// tick is judged against it (`ScreenAgentSettings.privacyOriginConfiguration`). Nil when no model can act, or
    /// with no Elf model at all.
    func screenAgentSelection(
        elfTurnConfiguration: ProviderConfiguration?,
        elfPrimaryConfiguration: ProviderConfiguration,
        excludingConfigurationIdentifiers: Set<UUID> = []
    ) -> LanguageModelSelection? {
        guard let elfTurnConfiguration else { return nil }
        let chosenConfiguration = ScreenAgentSettings.chosenConfigurationIdentifier().flatMap { chosenIdentifier in
            configurations.first { $0.id == chosenIdentifier }
        }
        guard let screenAgentPrimaryConfiguration = ScreenAgentSettings.configuration(
            chosenConfiguration: chosenConfiguration,
            isChosenConfigurationReady: chosenConfiguration.map(isReady) ?? false,
            elfTurnConfiguration: elfTurnConfiguration
        ) else {
            return nil
        }
        return selection(
            primary: screenAgentPrimaryConfiguration,
            requirement: .actsOnScreen,
            excludingConfigurationIdentifiers: excludingConfigurationIdentifiers,
            privacyOriginConfiguration: ScreenAgentSettings.privacyOriginConfiguration(
                screenAgentPrimaryConfiguration: screenAgentPrimaryConfiguration,
                chosenConfiguration: chosenConfiguration,
                elfPrimaryConfiguration: elfPrimaryConfiguration
            )
        )
    }

    /// The screen agent's model for a turn answered by `elfTurnConfiguration` for the Elf's own `elfPrimaryConfiguration`.
    func screenAgentConfiguration(
        elfTurnConfiguration: ProviderConfiguration,
        elfPrimaryConfiguration: ProviderConfiguration
    ) -> ProviderConfiguration? {
        screenAgentSelection(elfTurnConfiguration: elfTurnConfiguration, elfPrimaryConfiguration: elfPrimaryConfiguration)?.answering
    }
}
