//
//  ProviderConfigurationStore.swift
//  elfhub
//
//  Source of truth for which model elfhub talks to: the user's own configured
//  providers (any catalog preset — Claude, OpenAI, Gemini, OpenRouter… with
//  their key — or a model server on this Mac such as Ollama). Configs persist
//  as JSON in UserDefaults; keys live in the Keychain. Every pick of a model,
//  for a turn or for background work, goes through the user's fallback list
//  (`LanguageModelFallbackChain`), and a model that just failed cools down here,
//  in memory only.
//

import Combine
import Foundation
import os

@MainActor
final class ProviderConfigurationStore: ObservableObject {
    /// The user's provider configurations.
    @Published private(set) var configurations: [ProviderConfiguration]
    @Published private(set) var activeConfigurationID: UUID?
    /// The user's fallback models, in the order they're tried (Settings › Models).
    let fallbackListStore: LanguageModelFallbackListStore
    /// Models that failed a moment ago and give way to the fallback list for a while (`recordModelFailure`). Kept in
    /// memory only: a relaunch tries every model again, which costs at most one quick failure, where a saved cooldown
    /// with a wrong end could strand the user on a fallback.
    @Published private(set) var cooldownBook = LanguageModelCooldownBook()
    /// Which switches the user was told about, so each is told once (in memory only, like the cooldowns).
    private var switchAnnouncements = LanguageModelSwitchAnnouncements()
    /// Checked quietly while a model is chosen; it tells the user only at a stop.
    private let spendLimitGate: SpendLimitGate
    private let now: () -> Date

    private static let configurationsKey = "llmProviderConfigurations"
    private static let activeIDKey = "activeLLMProviderID"

    /// Readiness of the ChatGPT plan depends on its sign-in, so views that
    /// watch this store also refresh when the sign-in changes.
    private var chatGPTPlanAccountChangeSubscription: AnyCancellable?
    private var chatGPTPlanSignInCompletedSubscription: AnyCancellable?
    /// Readiness depends on the saved keys too (Settings › Providers and keys).
    private var serviceAccountChangeSubscription: AnyCancellable?
    /// Views that watch this store show the fallback list too.
    private var fallbackListChangeSubscription: AnyCancellable?

    /// Saved entries this build couldn't read (say, a kind added by a newer
    /// version the user downgraded from). They're kept exactly as stored and
    /// written back with every save, so a downgrade never erases a setup or
    /// orphans its Keychain key.
    private var unreadableStoredConfigurationEntries: [Data] = []

    init(
        fallbackListStore: LanguageModelFallbackListStore = .shared,
        /// Nil for the shared gate, looked up here in the initializer's own isolation (a test passes its own).
        spendLimitGate: SpendLimitGate? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.fallbackListStore = fallbackListStore
        self.spendLimitGate = spendLimitGate ?? .shared
        self.now = now
        let storedConfigurations = Self.loadConfigurations()
        var loadedConfigurations = storedConfigurations.readableConfigurations
        // Keys older builds saved per model become accounts (once each;
        // never in the unit-test host, so tests don't read real keys).
        if !CompanionManager.isRunningUnitTests {
            let accountIdentifierByConfigurationIdentifier = ServiceAccountMigration.importLegacyKeys(
                languageModelConfigurations: loadedConfigurations,
                into: ServiceAccountStore.shared
            )
            for configurationIndex in loadedConfigurations.indices where loadedConfigurations[configurationIndex].accountIdentifier == nil {
                if let importedAccountIdentifier = accountIdentifierByConfigurationIdentifier[loadedConfigurations[configurationIndex].id] {
                    loadedConfigurations[configurationIndex].accountIdentifier = importedAccountIdentifier
                }
            }
            // Prices the user set per model move to provider keys (only when an old key is found).
            LanguageModelUserPrices.migrateVersion1KeysIfNeeded(savedConfigurations: loadedConfigurations)
        }
        self.configurations = loadedConfigurations
        self.unreadableStoredConfigurationEntries = storedConfigurations.unreadableEntries
        self.activeConfigurationID = UserDefaults.standard.string(forKey: Self.activeIDKey)
            .flatMap(UUID.init(uuidString:))
            .flatMap { storedActiveID in
                loadedConfigurations.contains(where: { $0.id == storedActiveID }) ? storedActiveID : nil
            }
            ?? loadedConfigurations.first?.id
        // Re-save so older formats are rewritten in the current one — but
        // only when everything was read: otherwise the stored data stays
        // exactly as it is until the user changes a model themselves.
        if storedConfigurations.wasReadCompletely {
            Self.saveConfigurations(loadedConfigurations, keepingUnreadableEntries: [])
            // Only then, too: a fallback may be one of the setups this build couldn't read.
            fallbackListStore.dropEntries(notIn: Set(loadedConfigurations.map(\.id)))
        }
        chatGPTPlanAccountChangeSubscription = ChatGPTPlanAccount.shared.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // A fresh sign-in can answer right away, so it ends the plan's cooldowns.
        chatGPTPlanSignInCompletedSubscription = ChatGPTPlanAccount.shared.signInCompletedPublisher.sink { [weak self] _ in
            self?.updateCooldownBook { cooldownBook in cooldownBook.clearChatGPTPlanCooldowns() }
        }
        serviceAccountChangeSubscription = ServiceAccountStore.shared.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            // A key added, changed or picked may be the fix for one that was refused.
            self?.updateCooldownBook { cooldownBook in cooldownBook.clearKeyRejectedCooldowns() }
        }
        fallbackListChangeSubscription = fallbackListStore.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    // MARK: - Active config

    /// The configuration the next turn will use, or nil when nothing is set up yet.
    var activeConfiguration: ProviderConfiguration? {
        configurations.first(where: { $0.id == activeConfigurationID }) ?? configurations.first
    }

    /// True when the active configuration has what it needs to make a request
    /// (e.g. a key for APIs that require one).
    var isActiveConfigurationReady: Bool {
        guard let activeConfiguration else { return false }
        return isReady(activeConfiguration)
    }

    /// True when a configuration has a model and, if it needs one, a key
    /// (or, for the ChatGPT plan, a sign-in that may use the plan).
    func isReady(_ configuration: ProviderConfiguration) -> Bool {
        guard !configuration.model.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        if configuration.kind == .chatGPTPlan { return ChatGPTPlanAccount.shared.canUsePlan }
        guard configuration.requiresAPIKey else { return true }
        return ServiceAccountStore.shared.key(forLanguageModel: configuration)?.isEmpty == false
    }

    func setActiveConfiguration(id: UUID) {
        guard configurations.contains(where: { $0.id == id }) else { return }
        activeConfigurationID = id
        UserDefaults.standard.set(id.uuidString, forKey: Self.activeIDKey)
    }

// MARK: - CRUD

    /// Adds or updates a configuration. A key passed in is saved as an
    /// account of the model's service (or reused, when that key is already
    /// saved) and the model picks it; nil or "" leaves the model's account
    /// as it is. Throws, saving nothing, when the Keychain refuses the key.
    func upsert(_ configuration: ProviderConfiguration, apiKey: String?, serviceAccountStore: ServiceAccountStore? = nil) throws {
        var configurationToSave = configuration
        if let apiKey, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let kind = ServiceAccountKind.forLanguageModel(configuration) ?? ServiceAccountKind.forBaseURL(configuration.baseURL) {
            configurationToSave.accountIdentifier = try (serviceAccountStore ?? .shared).addAccount(kind: kind, key: apiKey).id
        }
        upsert(configurationToSave)
    }

    /// Adds or updates a configuration as it is, with no key to save.
    func upsert(_ configurationToSave: ProviderConfiguration) {
        if let existingIndex = configurations.firstIndex(where: { $0.id == configurationToSave.id }) {
            configurations[existingIndex] = configurationToSave
        } else {
            configurations.append(configurationToSave)
        }
        if activeConfigurationID == nil {
            setActiveConfiguration(id: configurationToSave.id)
        }
        // A changed setup (its model, its key, its address) may answer, so it's tried again at once.
        updateCooldownBook { cooldownBook in cooldownBook.clear(forConfigurationIdentifier: configurationToSave.id) }
        persist()
    }

    /// Removes a model. Its key stays in Settings › Providers and keys for other
    /// models and layers; only removing the account deletes it.
    func delete(id: UUID) {
        configurations.removeAll { $0.id == id }
        fallbackListStore.remove(configurationIdentifier: id)
        updateCooldownBook { cooldownBook in cooldownBook.clear(forConfigurationIdentifier: id) }
        if activeConfigurationID == id {
            activeConfigurationID = configurations.first?.id
            if let newActiveID = activeConfigurationID {
                UserDefaults.standard.set(newActiveID.uuidString, forKey: Self.activeIDKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.activeIDKey)
            }
        }
        persist()
    }

    /// The key a saved model uses, from its account.
    func apiKey(forProviderID providerID: UUID) -> String? {
        guard let configuration = configurations.first(where: { $0.id == providerID }) else { return nil }
        return ServiceAccountStore.shared.key(forLanguageModel: configuration)
    }

    // MARK: - Fallback models

    /// The user's fallback list, in the order it's tried.
    var fallbackEntries: [LanguageModelFallbackEntry] {
        fallbackListStore.entries
    }

    /// Models the user set up that aren't in the fallback list yet (Settings › Models' "Add a fallback").
    var fallbackEntryChoices: [ProviderConfiguration] {
        let listedConfigurationIdentifiers = Set(fallbackEntries.map(\.configurationIdentifier))
        return configurations.filter { !listedConfigurationIdentifiers.contains($0.id) }
    }

    // MARK: - Choosing the model that answers

    /// The model a turn starts from, before the fallback list: a side Elf's own model when it's ready, else the main
    /// model. A side Elf on the ChatGPT plan stays on it while the list has a ready model for it, so the list answers
    /// for it rather than the main model.
    func primaryConfiguration(preferredConfigurationIdentifier: UUID?) -> ProviderConfiguration? {
        let elfPreferredConfiguration = preferredConfigurationIdentifier.flatMap { preferredIdentifier in
            configurations.first { $0.id == preferredIdentifier }
        }
        return LanguageModelTurnRouting.activeConfiguration(
            mainActiveConfiguration: activeConfiguration,
            elfPreferredConfiguration: elfPreferredConfiguration,
            isElfPreferredConfigurationReady: elfPreferredConfiguration.map(isReady) ?? false,
            hasReadyFallbackEntry: elfPreferredConfiguration.map(hasReadyFallbackEntry(for:)) ?? false
        )
    }

    /// A listed model, other than `primary` itself, that is set up and could answer for it.
    private func hasReadyFallbackEntry(for primary: ProviderConfiguration) -> Bool {
        fallbackEntries.contains { fallbackEntry in
            guard fallbackEntry.configurationIdentifier != primary.id,
                  let listedConfiguration = configurations.first(where: { $0.id == fallbackEntry.configurationIdentifier }) else {
                return false
            }
            return isReady(listedConfiguration)
        }
    }

    /// The model that answers for `primary`: it, or the first model of the fallback list that can, given what's set
    /// up, what is cooling down and the spend limits. The limits are checked quietly, so choosing never raises a
    /// notice (`spendLimitCheckTellingTheUserAtAStop` and `SpendLimitRouting.admitTurn` tell the user). The cloud tick
    /// is judged against `privacyOriginConfiguration` when `primary` may be a fallback answering for the user's own model.
    func selection(
        primary: ProviderConfiguration,
        requirement: LanguageModelWorkRequirement,
        excludingConfigurationIdentifiers: Set<UUID> = [],
        privacyOriginConfiguration: ProviderConfiguration? = nil
    ) -> LanguageModelSelection {
        LanguageModelFallbackChain.select(
            primary: primary,
            fallbackEntries: fallbackEntries,
            configurations: configurations,
            requirement: requirement,
            excludingConfigurationIdentifiers: excludingConfigurationIdentifiers,
            privacyOriginConfiguration: privacyOriginConfiguration,
            isReady: isReady,
            activeCooldown: activeCooldown(for:),
            quietSpendLimitCheck: { [spendLimitGate] configuration in
                spendLimitGate.check(languageModel: configuration, raisingNotices: false)
            }
        )
    }

    /// The selection for an Elf's work (nil for the main model's), or nil when no model is set up.
    func selection(preferredConfigurationIdentifier: UUID?, requirement: LanguageModelWorkRequirement) -> LanguageModelSelection? {
        guard let primary = primaryConfiguration(preferredConfigurationIdentifier: preferredConfigurationIdentifier) else {
            return nil
        }
        return selection(primary: primary, requirement: requirement)
    }

    /// The model the next turn, or a piece of background work, answers with, through the fallback list. Nil only when
    /// nothing is set up.
    func configurationForNextTurn(
        preferredConfigurationIdentifier: UUID? = nil,
        requirement: LanguageModelWorkRequirement = .answersTurn
    ) -> ProviderConfiguration? {
        selection(preferredConfigurationIdentifier: preferredConfigurationIdentifier, requirement: requirement)?.answering
    }

    /// The spend-limit check for work about to start on `selection.answering`: `.allowed` when the quiet check allowed
    /// it; when every model left was at a limit, the check that tells the user (its notice is raised once a month),
    /// whose stop names the model it stopped, so Switch model leads to where that model is chosen.
    func spendLimitCheckTellingTheUserAtAStop(for selection: LanguageModelSelection) -> SpendLimitCheck {
        guard let answeringConfiguration = selection.answering, selection.answeringSpendLimitCheck != .allowed else {
            return .allowed
        }
        switch spendLimitGate.check(languageModel: answeringConfiguration) {
        case .allowed:
            return .allowed
        case .stopped(var spendLimitReachedError):
            spendLimitReachedError.stoppedConfigurationIdentifier = answeringConfiguration.id
            return .stopped(spendLimitReachedError)
        }
    }

    // MARK: - Cooldowns and what the user is told

    func activeCooldown(for configuration: ProviderConfiguration) -> LanguageModelCooldown? {
        cooldownBook.activeCooldown(forConfigurationIdentifier: configuration.id, now: now())
    }

    /// Called by every provider this store builds when its model fails (`UsageRecordingLanguageModelProvider`), so a
    /// failure anywhere skips the model for as long as its cause lasts. A stop, a refusal or a bad request is no
    /// reason to skip it, and leaves nothing. A problem with the ChatGPT plan itself skips every ChatGPT plan model,
    /// since they share one sign-in.
    func recordModelFailure(_ failure: Error, of configuration: ProviderConfiguration) {
        guard let reason = LanguageModelFallbackReason.forFailure(failure) else { return }
        updateCooldownBook { cooldownBook in
            cooldownBook.record(reason, forFailedConfiguration: configuration, amongConfigurations: configurations, now: now())
        }
    }

    /// A model answered a turn that started from `turnPrimary`: it's no longer skipped, and "Back on …" is returned
    /// once when it is the turn's own model and the user was told a turn had moved off it
    /// (`LanguageModelSwitchAnnouncements.noticeWhenTurnAnswered`); never for a fallback answering in its place.
    func recordModelAnswered(
        _ answeringConfiguration: ProviderConfiguration,
        turnPrimary turnPrimaryConfiguration: ProviderConfiguration,
        turnRestartedAfterAFailure: Bool
    ) -> LanguageModelSwitchNotice? {
        updateCooldownBook { cooldownBook in cooldownBook.clear(forConfigurationIdentifier: answeringConfiguration.id) }
        return switchAnnouncements.noticeWhenTurnAnswered(
            by: answeringConfiguration,
            turnPrimary: turnPrimaryConfiguration,
            turnRestartedAfterAFailure: turnRestartedAfterAFailure
        )
    }

    /// The notice for a switch to a fallback, or nil when the user was already told this one.
    func noticeForSwitch(_ fallbackSwitch: LanguageModelFallbackSwitch) -> LanguageModelSwitchNotice? {
        switchAnnouncements.notice(for: fallbackSwitch)
    }

    func noticeWhenOnlyCloudFallbacksWereLeft(turnPrimary turnPrimaryConfiguration: ProviderConfiguration) -> LanguageModelSwitchNotice? {
        switchAnnouncements.noticeWhenOnlyCloudFallbacksWereLeft(turnPrimary: turnPrimaryConfiguration)
    }

    /// Publishes only a real change, so views watching this store don't redraw for a clear that found nothing.
    private func updateCooldownBook(_ change: (inout LanguageModelCooldownBook) -> Void) {
        var changedCooldownBook = cooldownBook
        change(&changedCooldownBook)
        guard changedCooldownBook != cooldownBook else { return }
        cooldownBook = changedCooldownBook
    }

    // MARK: - Building the live provider

    /// Builds a provider for one of the stored configurations, with its key.
    /// Every request it makes is counted in Settings › Usage and limits
    /// (`UsageRecordingLanguageModelProvider`) and, by default, checked
    /// against the spend limits before it is sent. A foreground turn passes
    /// `.checkedOnceByCaller`: it checked at its start, and is never stopped
    /// mid-reply. Each failure is recorded here, so the model cools down.
    func makeProvider(
        for configuration: ProviderConfiguration,
        spendLimitEnforcement: SpendLimitEnforcement = .beforeEveryRequest
    ) throws -> LanguageModelProvider {
        Self.usageRecordingProvider(
            wrapping: try Self.makeProvider(for: configuration, apiKey: ServiceAccountStore.shared.key(forLanguageModel: configuration)),
            configuration: configuration,
            spendLimitEnforcement: spendLimitEnforcement,
            onModelFailure: { [weak self] failure in self?.recordModelFailure(failure, of: configuration) }
        )
    }

    /// How `makeProvider(for:)` wraps every provider it builds: counted in
    /// the shared usage ledger and checked on the shared spend-limit gate,
    /// before every request unless the caller checks, with its failures
    /// reported to `onModelFailure`. Static, so a test can check the
    /// wrapping without this store (which reads the user's setups).
    static func usageRecordingProvider(
        wrapping languageModelProvider: LanguageModelProvider,
        configuration: ProviderConfiguration,
        spendLimitEnforcement: SpendLimitEnforcement = .beforeEveryRequest,
        onModelFailure: ((Error) -> Void)? = nil
    ) -> UsageRecordingLanguageModelProvider {
        UsageRecordingLanguageModelProvider(
            wrapping: languageModelProvider,
            configuration: configuration,
            usageLedger: LanguageModelUsageLedger.shared,
            spendLimitGate: SpendLimitGate.shared,
            spendLimitEnforcement: spendLimitEnforcement,
            onModelFailure: onModelFailure
        )
    }

    /// Servers known to accept `stream_options.include_usage`, so they're
    /// asked for token counts. Others send them unasked or not at all.
    /// OpenAI's own API (its preset, or a custom setup pointed at it) takes
    /// `max_completion_tokens`; its reasoning models refuse `max_tokens`.
    static func usesMaxCompletionTokens(_ configuration: ProviderConfiguration) -> Bool {
        configuration.presetIdentifier == "openai"
            || URL(string: configuration.baseURL)?.host?.lowercased() == "api.openai.com"
    }

    static let presetIdentifiersThatReportUsageWhenAsked: Set<String> = [
        "openai", "openrouter", "groq", "deepseek", "together", "xai",
        LocalModelServerPreset.ollama.rawValue, LocalModelServerPreset.lmStudio.rawValue,
    ]

    /// Builds a provider for any configuration (also used by the add sheet's capability check).
    static func makeProvider(for configuration: ProviderConfiguration, apiKey: String?) throws -> LanguageModelProvider {
        let capabilities = configuration.languageModelCapabilities

        switch configuration.kind {
        case .anthropic:
            guard let apiKey, !apiKey.isEmpty else {
                throw LanguageModelProviderError.missingConfiguration(LanguageModelProviderError.missingAPIKeyDetail(serviceName: "Anthropic"))
            }
            guard let messagesEndpointURL = ClaudeAPI.directMessagesEndpointURL(forBaseURL: configuration.baseURL) else {
                throw LanguageModelProviderError.missingConfiguration(
                    String(localized: "invalid Anthropic base URL", comment: "Error detail after “Model provider is not configured: ”.")
                )
            }
            return AnthropicLanguageModelProvider(
                claudeAPI: ClaudeAPI(messagesEndpointURL: messagesEndpointURL, apiKey: apiKey, model: configuration.model),
                displayName: configuration.displayName,
                capabilities: capabilities
            )

        case .openAICompatible:
            return try OpenAICompatibleLanguageModelProvider(
                displayName: configuration.displayName,
                baseURL: configuration.baseURL,
                apiKey: apiKey,
                model: configuration.model,
                capabilities: capabilities,
                requestsUsageInStream: configuration.presetIdentifier.map(presetIdentifiersThatReportUsageWhenAsked.contains) ?? false,
                usesMaxCompletionTokens: Self.usesMaxCompletionTokens(configuration)
            )

        case .gemini:
            guard let apiKey, !apiKey.isEmpty else {
                throw LanguageModelProviderError.missingConfiguration(LanguageModelProviderError.missingAPIKeyDetail(serviceName: "Gemini"))
            }
            return GeminiLanguageModelProvider(
                displayName: configuration.displayName,
                baseURL: configuration.baseURL,
                apiKey: apiKey,
                model: configuration.model,
                capabilities: capabilities
            )

        case .chatGPTPlan:
            // No key: each request asks the ChatGPT account for a fresh token.
            return OpenAIResponsesLanguageModelProvider(
                displayName: configuration.displayName,
                model: configuration.model,
                capabilities: capabilities,
                accessTokenSource: { forcingRefresh in
                    try await ChatGPTPlanAccount.shared.validAccessToken(forcingRefresh: forcingRefresh)
                }
            )
        }
    }

    // MARK: - Persistence

    private func persist() {
        Self.saveConfigurations(configurations, keepingUnreadableEntries: unreadableStoredConfigurationEntries)
    }

    /// The saved model setups, read one by one so a single entry this build
    /// doesn't understand can't take the others down with it.
    nonisolated struct StoredConfigurations: Equatable {
        var readableConfigurations: [ProviderConfiguration]
        /// Each unreadable entry's JSON, exactly as stored.
        var unreadableEntries: [Data]
        /// False when the stored data wasn't a list at all, or any entry was
        /// unreadable: then nothing is written back until the user changes
        /// a model themselves.
        var wasReadCompletely: Bool
    }

    private static func loadConfigurations() -> StoredConfigurations {
        guard let data = UserDefaults.standard.data(forKey: configurationsKey) else {
            return StoredConfigurations(readableConfigurations: [], unreadableEntries: [], wasReadCompletely: true)
        }
        let storedConfigurations = decodeStoredConfigurations(from: data)
        if !storedConfigurations.wasReadCompletely {
            // Keep a copy of the data as it was, in case nothing in it can be
            // read and a later save has to replace it.
            UserDefaults.standard.set(data, forKey: unreadableConfigurationsBackupKey)
            companionLogger.error("Some saved model setups couldn't be read; they're kept as they were.")
        }
        return storedConfigurations
    }

    /// The readable saved setups, for carrying earlier usage to the provider it came from. Nothing in the
    /// unit-test host, which never reads the real settings.
    nonisolated static func savedConfigurationsForUsageMigration() -> [ProviderConfiguration] {
        guard !CompanionManager.isRunningUnitTests,
              let storedData = UserDefaults.standard.data(forKey: configurationsKey) else {
            return []
        }
        return decodeStoredConfigurations(from: storedData).readableConfigurations
    }

    private static let unreadableConfigurationsBackupKey = "llmProviderConfigurationsUnreadableBackup"

    nonisolated static func decodeStoredConfigurations(from data: Data) -> StoredConfigurations {
        guard let storedEntries = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            return StoredConfigurations(readableConfigurations: [], unreadableEntries: [], wasReadCompletely: false)
        }
        var readableConfigurations: [ProviderConfiguration] = []
        var unreadableEntries: [Data] = []
        for storedEntry in storedEntries {
            guard let entryData = try? JSONSerialization.data(withJSONObject: storedEntry) else { continue }
            if let configuration = try? JSONDecoder().decode(ProviderConfiguration.self, from: entryData) {
                readableConfigurations.append(configuration)
            } else {
                unreadableEntries.append(entryData)
            }
        }
        return StoredConfigurations(
            readableConfigurations: readableConfigurations,
            unreadableEntries: unreadableEntries,
            wasReadCompletely: unreadableEntries.isEmpty
        )
    }

    /// The readable setups followed by the unreadable entries, untouched.
    nonisolated static func encodedConfigurationsForStorage(
        _ configurations: [ProviderConfiguration],
        keepingUnreadableEntries unreadableEntries: [Data]
    ) -> Data? {
        guard let readableData = try? JSONEncoder().encode(configurations) else { return nil }
        guard !unreadableEntries.isEmpty else { return readableData }
        guard var allEntries = try? JSONSerialization.jsonObject(with: readableData) as? [Any] else { return nil }
        for unreadableEntry in unreadableEntries {
            if let unreadableObject = try? JSONSerialization.jsonObject(with: unreadableEntry) {
                allEntries.append(unreadableObject)
            }
        }
        return try? JSONSerialization.data(withJSONObject: allEntries)
    }

    private static func saveConfigurations(_ configurations: [ProviderConfiguration], keepingUnreadableEntries unreadableEntries: [Data]) {
        guard let data = encodedConfigurationsForStorage(configurations, keepingUnreadableEntries: unreadableEntries) else { return }
        UserDefaults.standard.set(data, forKey: configurationsKey)
    }
}

// MARK: - Local server discovery

/// Talks to providers outside a chat turn: listing models (Add a model's
/// Continue, and "Check key" in Settings › Providers and keys).
enum LocalModelServerDiscovery {

    /// The model-list request for a kind (its own route and auth header); nil
    /// when the base URL is invalid or the kind has no key-based list. One
    /// place builds it, for listing models and for "Check key".
    static func modelListRequest(for configuration: ProviderConfiguration, apiKey: String?) -> URLRequest? {
        switch configuration.kind {
        case .openAICompatible:
            guard let modelsURL = LanguageModelWireFormatSupport.url(byAppending: "/models", to: configuration.baseURL) else { return nil }
            var request = URLRequest(url: modelsURL)
            request.timeoutInterval = 8
            if let apiKey, !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            return request
        case .anthropic:
            guard let modelsURL = LanguageModelWireFormatSupport.url(byAppending: "/v1/models?limit=100", to: configuration.baseURL) else { return nil }
            var request = URLRequest(url: modelsURL)
            request.timeoutInterval = 8
            request.setValue(apiKey ?? "", forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            return request
        case .gemini:
            guard let modelsURL = LanguageModelWireFormatSupport.url(byAppending: "/models?pageSize=200", to: configuration.baseURL) else { return nil }
            var request = URLRequest(url: modelsURL)
            request.timeoutInterval = 8
            request.setValue(apiKey ?? "", forHTTPHeaderField: "x-goog-api-key")
            return request
        case .chatGPTPlan:
            return nil
        }
    }

    /// Model ids the configured endpoint offers, using each kind's own
    /// model-list route and auth header.
    static func listModelIdentifiers(for configuration: ProviderConfiguration, apiKey: String?) async throws -> [String] {
        if configuration.kind == .chatGPTPlan {
            return try await ChatGPTPlanAccount.shared.listModels().map(\.slug)
        }
        guard let request = modelListRequest(for: configuration, apiKey: apiKey) else {
            throw LanguageModelProviderError.missingConfiguration(
                String(localized: "invalid base URL", comment: "Error detail after “Model provider is not configured: ”.")
            )
        }
        let responseData = try await performModelListRequest(request)
        return configuration.kind == .gemini
            ? parseGeminiModelIdentifiers(fromModelsResponse: responseData)
            : parseModelIdentifiers(fromModelsResponse: responseData)
    }

    private static func performModelListRequest(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw LanguageModelProviderError.httpError(
                statusCode: (response as? HTTPURLResponse)?.statusCode ?? -1,
                body: String(decoding: data, as: UTF8.self)
            )
        }
        return data
    }

    /// Parses Gemini's {"models":[{"name":"models/…","supportedGenerationMethods":[…]}]},
    /// keeping only chat-capable models and dropping the "models/" prefix
    /// (the provider adds it back when building request URLs).
    static func parseGeminiModelIdentifiers(fromModelsResponse responseData: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
              let modelEntries = json["models"] as? [[String: Any]] else {
            return []
        }
        return modelEntries.compactMap { modelEntry -> String? in
            guard let modelName = modelEntry["name"] as? String else { return nil }
            let supportedGenerationMethods = modelEntry["supportedGenerationMethods"] as? [String] ?? []
            guard supportedGenerationMethods.isEmpty || supportedGenerationMethods.contains("generateContent") else { return nil }
            return modelName.hasPrefix("models/") ? String(modelName.dropFirst("models/".count)) : modelName
        }
        .sorted()
    }

    /// Model ids from GET <baseURL>/models, sorted.
    static func listModelIdentifiers(baseURL: String, apiKey: String?) async throws -> [String] {
        guard let modelsURL = LanguageModelWireFormatSupport.url(byAppending: "/models", to: baseURL) else {
            throw LanguageModelProviderError.missingConfiguration(
                String(localized: "invalid base URL", comment: "Error detail after “Model provider is not configured: ”.")
            )
        }
        var request = URLRequest(url: modelsURL)
        request.timeoutInterval = 8
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw LanguageModelProviderError.httpError(
                statusCode: (response as? HTTPURLResponse)?.statusCode ?? -1,
                body: String(decoding: data, as: UTF8.self)
            )
        }
        return parseModelIdentifiers(fromModelsResponse: data)
    }

    /// Parses the OpenAI-style {"data":[{"id":...}]} model list.
    static func parseModelIdentifiers(fromModelsResponse responseData: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
              let modelEntries = json["data"] as? [[String: Any]] else {
            return []
        }
        return modelEntries.compactMap { $0["id"] as? String }.sorted()
    }
}
