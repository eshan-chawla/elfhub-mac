//
//  LanguageModelFallbackListSection.swift
//  elfhub
//
//  Settings › Models › Language model's "If it can't answer, use…": the user's fallback models in the order they're
//  tried, each with Try earlier, Try later and Remove; under a cloud model, the tick that lets it answer for a model on
//  this Mac or the user's network; and "Add a fallback", listing the models set up but not listed yet. The list itself
//  lives in `LanguageModelFallbackListStore`; what the rows and the Add menu say is pure (`LanguageModelFallbackListRows`).
//

import SwiftUI

/// What the fallback list's rows and its Add menu say, kept apart from the view so the wording can be tested.
enum LanguageModelFallbackListRows {
    /// "llama3.2 · text only", and what the model still needs when it isn't set up ("gemini-test · sees screen · needs key").
    static func detail(for configuration: ProviderConfiguration, isReady: Bool) -> String {
        var detailParts: [String] = []
        if !configuration.model.isEmpty {
            detailParts.append(configuration.model)
        }
        detailParts.append(
            configuration.supportsVision
                ? String(localized: "sees screen", comment: "Settings › Models fallback row: the model can see the screen.")
                : String(localized: "text only", comment: "Settings › Models fallback row: the model reads text only.")
        )
        if !isReady {
            detailParts.append(ProviderSettingsView.notReadyBadgeText(for: configuration))
        }
        return detailParts.joined(separator: " · ")
    }

    /// The tick matters only for a cloud fallback, and only when the user has a model whose requests stay off the
    /// internet for it to answer for.
    static func showsCloudToggle(for configuration: ProviderConfiguration, configurations: [ProviderConfiguration]) -> Bool {
        guard !configuration.keepsRequestsOffTheInternet else { return false }
        return configurations.contains { configuredModel in configuredModel.keepsRequestsOffTheInternet }
    }

    static func canAddAnother(listedFallbackCount: Int, addableModelCount: Int) -> Bool {
        listedFallbackCount < LanguageModelFallbackEntry.maximumCount && addableModelCount > 0
    }

    /// Says why the menu can't add one when it can't: the list is full, or every model set up is listed already.
    static func addMenuHelp(listedFallbackCount: Int, addableModelCount: Int) -> String {
        if listedFallbackCount >= LanguageModelFallbackEntry.maximumCount {
            return String(localized: "Up to 3 fallbacks", comment: "Help on Add a fallback when the list is full.")
        }
        if addableModelCount == 0 {
            return String(localized: "Set up another model first", comment: "Help on Add a fallback when no model can be added.")
        }
        return String(localized: "Adds a model to try when the one answering can't", comment: "Help on the Add a fallback menu.")
    }
}

struct LanguageModelFallbackListSection: View {
    @ObservedObject var providerConfigurationStore: ProviderConfigurationStore

    /// One listed fallback whose model is still set up.
    private struct ListedFallback {
        let entry: LanguageModelFallbackEntry
        let configuration: ProviderConfiguration
    }

    /// The list's entries in order, each with its model. An entry whose model is gone is dropped by the store; this
    /// only keeps a row from ever showing without a model.
    private var listedFallbacks: [ListedFallback] {
        providerConfigurationStore.fallbackEntries.compactMap { fallbackEntry in
            providerConfigurationStore.configurations
                .first { configuration in configuration.id == fallbackEntry.configurationIdentifier }
                .map { configuration in ListedFallback(entry: fallbackEntry, configuration: configuration) }
        }
    }

    var body: some View {
        SettingsSection(
            title: String(localized: "If it can't answer, use…", comment: "Settings › Models: title of the fallback models section."),
            caption: String(
                localized: "Tried in order when a model can't answer. Up to 3.",
                comment: "Settings › Models: fallback section caption."
            ),
            info: String(
                localized: "When the model answering hits its spend limit, has had too many requests, isn't answering, reaches the ChatGPT plan's limit or has its key refused, elfhub tries these in order and tells you. Never after a refusal, a bad request or Stop, nor once it acted on your screen, ran a kit command or used a tool that changed something (a file, a task, a reminder, a memory), nor after an outage once it started answering. Side Elfs and background work use the same list; the screen agent switches only between sub-tasks. A model on this Mac or your network uses a cloud fallback only when you allow it. The first model is tried again after a few minutes, an hour for the ChatGPT plan's limit, after you fix the key or sign in, or when you raise a spend limit or the month ends.",
                comment: "Settings › Models: fallback section explanation behind the info button."
            )
        ) {
            let currentListedFallbacks = listedFallbacks
            if currentListedFallbacks.isEmpty {
                SettingsRowDetail(text: String(
                    localized: "None yet: elfhub stops and tells you when a model can't answer.",
                    comment: "Settings › Models: fallback list when empty."
                ))
                    .padding(.vertical, SettingsRowMetrics.verticalPadding(usesSettingsListStyle: true))
            } else {
                ForEach(Array(currentListedFallbacks.enumerated()), id: \.element.entry.configurationIdentifier) { listIndex, listedFallback in
                    if listIndex > 0 {
                        SettingsRowDivider()
                    }
                    fallbackRow(
                        listedFallback,
                        position: listIndex + 1,
                        isFirst: listIndex == 0,
                        isLast: listIndex == currentListedFallbacks.count - 1
                    )
                }
            }
            addFallbackMenu
                .padding(.top, DS.Spacing.sm)
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func fallbackRow(_ listedFallback: ListedFallback, position: Int, isFirst: Bool, isLast: Bool) -> some View {
        let configuration = listedFallback.configuration
        SettingsLabeledRow(
            title: String(
                localized: "\(position). \(configuration.displayName)",
                comment: "Settings › Models: a fallback row. Its place in the list, then the model's name."
            ),
            detail: LanguageModelFallbackListRows.detail(
                for: configuration,
                isReady: providerConfigurationStore.isReady(configuration)
            )
        ) {
            HStack(spacing: DS.Spacing.xs) {
                fallbackRowIconButton(
                    systemName: "chevron.up",
                    help: String(localized: "Try earlier", comment: "Settings › Models: moves a fallback up."),
                    isEnabled: !isFirst
                ) {
                    providerConfigurationStore.fallbackListStore.move(configurationIdentifier: configuration.id, by: -1)
                }
                fallbackRowIconButton(
                    systemName: "chevron.down",
                    help: String(localized: "Try later", comment: "Settings › Models: moves a fallback down."),
                    isEnabled: !isLast
                ) {
                    providerConfigurationStore.fallbackListStore.move(configurationIdentifier: configuration.id, by: 1)
                }
                fallbackRowIconButton(
                    systemName: "xmark",
                    help: String(localized: "Remove from fallbacks", comment: "Settings › Models: removes a fallback."),
                    isEnabled: true
                ) {
                    providerConfigurationStore.fallbackListStore.remove(configurationIdentifier: configuration.id)
                }
            }
        }

        if LanguageModelFallbackListRows.showsCloudToggle(for: configuration, configurations: providerConfigurationStore.configurations) {
            // Indented under its row: the tick belongs to this fallback only.
            SettingsToggleRow(
                iconName: "cloud",
                title: String(
                    localized: "Also for models on this Mac or your network",
                    comment: "Settings › Models: toggle under a cloud fallback."
                ),
                detail: String(
                    localized: "Off: they stop and tell you instead of using this cloud model.",
                    comment: "Settings › Models: detail of the cloud fallback toggle."
                ),
                isOn: Binding(
                    get: { listedFallback.entry.answersForModelsOnThisMacOrNetwork },
                    set: { isAllowed in
                        providerConfigurationStore.fallbackListStore.setAnswersForModelsOnThisMacOrNetwork(
                            isAllowed,
                            configurationIdentifier: configuration.id
                        )
                    }
                )
            )
            .padding(.leading, DS.Spacing.lg)
        }
    }

    /// The icon style has its own hover fill; disabled at either end of the list, so it keeps the arrow cursor there.
    private func fallbackRowIconButton(
        systemName: String,
        help: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
        }
        .dsIconButtonStyle(size: 24)
        .disabled(!isEnabled)
        .help(help)
        .accessibilityLabel(help)
        .pointerCursor(isEnabled: isEnabled)
    }

    // MARK: - Adding

    private var addFallbackMenu: some View {
        let addableModels = providerConfigurationStore.fallbackEntryChoices
        let listedFallbackCount = providerConfigurationStore.fallbackEntries.count
        let canAddAnother = LanguageModelFallbackListRows.canAddAnother(
            listedFallbackCount: listedFallbackCount,
            addableModelCount: addableModels.count
        )
        return Menu {
            ForEach(addableModels) { addableModel in
                Button("\(addableModel.displayName) · \(addableModel.model)") {
                    providerConfigurationStore.fallbackListStore.add(configurationIdentifier: addableModel.id)
                }
            }
        } label: {
            Text("Add a fallback")
        }
        // A button that opens the menu, drawn in the secondary style: the page's one primary action is elsewhere.
        .menuStyle(.button)
        .dsSecondaryButtonStyle(size: .small)
        .fixedSize()
        .disabled(!canAddAnother)
        .help(LanguageModelFallbackListRows.addMenuHelp(
            listedFallbackCount: listedFallbackCount,
            addableModelCount: addableModels.count
        ))
        .pointerCursor(isEnabled: canAddAnother)
    }
}
