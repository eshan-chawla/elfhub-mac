//
//  ServiceAccounts.swift
//  elfhub
//
//  Accounts: each API key is saved once, as an account of the service it
//  belongs to (OpenAI, ElevenLabs, Brave…), and every layer that service
//  can power uses it — an OpenAI key works for a GPT model, Whisper speech
//  recognition and an OpenAI voice without being pasted three times. A
//  service can have several named accounts ("OpenRouter · Work"); a use
//  then remembers which one it picked.
//
//  The key itself is only in the Keychain (`service-account-<uuid>`); the
//  account's name and service are in UserDefaults. Keys saved by builds
//  before accounts (one Keychain item per model, per speech slot and per
//  web search service) are imported at launch (`ServiceAccountMigration`):
//  the same key used in several places becomes one account. Those old
//  items are left in place so an older build still works after a
//  downgrade; replacing an account's key updates them too, and removing the
//  account deletes them.
//

import Combine
import Foundation

// MARK: - Services

/// What a key can power.
enum ServiceAccountCapability: String, CaseIterable {
    case languageModel
    case speechToText
    case textToSpeech
    case webSearch

    var shortName: String {
        switch self {
        case .languageModel:
            return String(localized: "models", comment: "Settings › Providers and keys: what an account's key is used for.")
        case .speechToText:
            return String(localized: "speech", comment: "Settings › Providers and keys: what an account's key is used for.")
        case .textToSpeech:
            return String(localized: "voice", comment: "Settings › Providers and keys: what an account's key is used for.")
        case .webSearch:
            return String(localized: "web search", comment: "Settings › Providers and keys: what an account's key is used for.")
        }
    }
}

/// The service a key belongs to.
enum ServiceAccountProvider: String, Codable, CaseIterable, Identifiable {
    case anthropic
    case openAI
    case gemini
    case openRouter
    case mistral
    case xAI
    case groq
    case deepSeek
    case together
    case elevenLabs
    case assemblyAI
    case firecrawl
    case brave
    case tavily
    case exa
    /// A server not in this list (a custom URL in Add a model, a custom
    /// Whisper or voice address, a self-hosted Firecrawl), told apart by its host.
    case customEndpoint

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .anthropic: return "Anthropic"
        case .openAI: return "OpenAI"
        case .gemini: return "Google Gemini"
        case .openRouter: return "OpenRouter"
        case .mistral: return "Mistral"
        case .xAI: return "xAI"
        case .groq: return "Groq"
        case .deepSeek: return "DeepSeek"
        case .together: return "Together"
        case .elevenLabs: return "ElevenLabs"
        case .assemblyAI: return "AssemblyAI"
        case .firecrawl: return "Firecrawl"
        case .brave: return "Brave Search"
        case .tavily: return "Tavily"
        case .exa: return "Exa"
        case .customEndpoint:
            return String(localized: "Custom endpoint", comment: "Settings › Providers and keys: a self-configured service.")
        }
    }

    /// What this service's key can be used for in elfhub.
    var capabilities: [ServiceAccountCapability] {
        switch self {
        case .openAI: return [.languageModel, .speechToText, .textToSpeech]
        case .groq: return [.languageModel, .speechToText]
        case .anthropic, .gemini, .openRouter, .mistral, .xAI, .deepSeek, .together: return [.languageModel]
        case .elevenLabs: return [.speechToText, .textToSpeech]
        case .assemblyAI: return [.speechToText]
        case .firecrawl, .brave, .tavily, .exa: return [.webSearch]
        case .customEndpoint: return []
        }
    }

    /// "models · speech · voice".
    var capabilitiesSummary: String {
        capabilities.map(\.shortName).joined(separator: " · ")
    }

    /// Where to create a key, opened in the user's browser.
    var keyPageURL: URL? {
        switch self {
        case .anthropic: return URL(string: "https://console.anthropic.com/settings/keys")
        case .openAI: return URL(string: "https://platform.openai.com/api-keys")
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")
        case .openRouter: return URL(string: "https://openrouter.ai/keys")
        case .mistral: return URL(string: "https://console.mistral.ai/api-keys")
        case .xAI: return URL(string: "https://console.x.ai")
        case .groq: return URL(string: "https://console.groq.com/keys")
        case .deepSeek: return URL(string: "https://platform.deepseek.com/api_keys")
        case .together: return URL(string: "https://api.together.ai/settings/api-keys")
        case .elevenLabs: return URL(string: "https://elevenlabs.io/app/settings/api-keys")
        case .assemblyAI: return URL(string: "https://www.assemblyai.com/dashboard/api-keys")
        case .firecrawl: return WebSearchServicePreset.firecrawl.keyPageURL
        case .brave: return WebSearchServicePreset.brave.keyPageURL
        case .tavily: return WebSearchServicePreset.tavily.keyPageURL
        case .exa: return WebSearchServicePreset.exa.keyPageURL
        case .customEndpoint: return nil
        }
    }

    /// The language-model preset with this service's address, if any.
    var languageModelPresetIdentifier: String? {
        switch self {
        case .anthropic: return "anthropic"
        case .openAI: return "openai"
        case .gemini: return "gemini"
        case .openRouter: return "openrouter"
        case .mistral: return "mistral"
        case .xAI: return "xai"
        case .groq: return "groq"
        case .deepSeek: return "deepseek"
        case .together: return "together"
        case .elevenLabs, .assemblyAI, .firecrawl, .brave, .tavily, .exa, .customEndpoint: return nil
        }
    }

    static func provider(forLanguageModelPresetIdentifier presetIdentifier: String?) -> ServiceAccountProvider? {
        guard let presetIdentifier else { return nil }
        return allCases.first { $0.languageModelPresetIdentifier == presetIdentifier }
    }

    /// The service an address belongs to, from its host.
    static func provider(forHost host: String) -> ServiceAccountProvider? {
        switch host.lowercased() {
        case "api.anthropic.com": return .anthropic
        case "api.openai.com": return .openAI
        case "generativelanguage.googleapis.com": return .gemini
        case "openrouter.ai": return .openRouter
        case "api.mistral.ai": return .mistral
        case "api.x.ai": return .xAI
        case "api.groq.com": return .groq
        case "api.deepseek.com": return .deepSeek
        case "api.together.xyz", "api.together.ai": return .together
        case "api.elevenlabs.io": return .elevenLabs
        case "api.assemblyai.com", "streaming.assemblyai.com": return .assemblyAI
        case "api.firecrawl.dev": return .firecrawl
        case "api.search.brave.com": return .brave
        case "api.tavily.com": return .tavily
        case "api.exa.ai": return .exa
        default: return nil
        }
    }

    static func provider(for webSearchPreset: WebSearchServicePreset) -> ServiceAccountProvider? {
        switch webSearchPreset {
        case .firecrawl: return .firecrawl
        case .brave: return .brave
        case .tavily: return .tavily
        case .exa: return .exa
        case .duckDuckGo, .modelsOwnSearch, .searxng: return nil
        }
    }
}

/// Which accounts a use can take its key from: a service, or for a custom
/// endpoint, that endpoint's host.
struct ServiceAccountKind: Hashable {
    let provider: ServiceAccountProvider
    /// Only for `customEndpoint`.
    let customHost: String?

    init(provider: ServiceAccountProvider, customHost: String? = nil) {
        self.provider = provider
        self.customHost = provider == .customEndpoint ? customHost?.lowercased() : nil
    }

    var displayName: String {
        provider == .customEndpoint
            ? (customHost ?? String(localized: "Custom endpoint", comment: "Settings › Providers and keys: a self-configured service."))
            : provider.displayName
    }

    /// The kind for an address: its service when known, else the host.
    static func forBaseURL(_ baseURL: String) -> ServiceAccountKind? {
        let trimmedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URL(string: trimmedBaseURL)?.host?.lowercased(), !host.isEmpty else { return nil }
        if let provider = ServiceAccountProvider.provider(forHost: host) {
            return ServiceAccountKind(provider: provider)
        }
        return ServiceAccountKind(provider: .customEndpoint, customHost: host)
    }

    /// The kind a language model takes its key from; nil when it takes no
    /// key (the ChatGPT plan, a model server on this Mac). A server on the
    /// user's network needs none but takes one saved for its host.
    static func forLanguageModel(_ configuration: ProviderConfiguration) -> ServiceAccountKind? {
        guard configuration.acceptsAPIKey else { return nil }
        if let provider = ServiceAccountProvider.provider(forLanguageModelPresetIdentifier: configuration.presetIdentifier),
           URL(string: configuration.baseURL)?.host?.lowercased() == URL(string: LanguageModelProviderCatalog.preset(withIdentifier: configuration.presetIdentifier)?.baseURL ?? "")?.host?.lowercased() {
            return ServiceAccountKind(provider: provider)
        }
        return forBaseURL(configuration.baseURL)
    }
}

// MARK: - Accounts

struct ServiceAccount: Codable, Identifiable, Equatable {
    let id: UUID
    var provider: ServiceAccountProvider
    var customHost: String?
    /// "OpenAI", or what the user called it ("OpenRouter · Work").
    var name: String
    /// Keychain items from builds before accounts that held this key; kept
    /// in step for a downgrade and deleted with the account.
    var legacyKeychainAccountNames: [String]

    init(id: UUID = UUID(), kind: ServiceAccountKind, name: String, legacyKeychainAccountNames: [String] = []) {
        self.id = id
        self.provider = kind.provider
        self.customHost = kind.customHost
        self.name = name
        self.legacyKeychainAccountNames = legacyKeychainAccountNames
    }

    var kind: ServiceAccountKind {
        ServiceAccountKind(provider: provider, customHost: customHost)
    }

    var keychainAccountName: String {
        KeychainSecretStore.account(forServiceAccountIdentifier: id)
    }
}

/// One use of a key that isn't a language model: each remembers whether
/// it's set up and which account it picked.
enum ServiceAccountSlot: Hashable, CaseIterable {
    case assemblyAITranscription
    case whisperTranscription
    case elevenLabsTranscription
    /// OpenAI live speech recognition (gpt-live-transcribe).
    case openAILiveTranscription
    case elevenLabsVoice
    case openAICompatibleVoice
    case webSearch(WebSearchServicePreset)

    static var allCases: [ServiceAccountSlot] {
        [.assemblyAITranscription, .whisperTranscription, .elevenLabsTranscription, .openAILiveTranscription, .elevenLabsVoice, .openAICompatibleVoice]
            + WebSearchServicePreset.allCases
                .filter { ServiceAccountProvider.provider(for: $0) != nil }
                .map { ServiceAccountSlot.webSearch($0) }
    }

    var storageKey: String {
        switch self {
        case .assemblyAITranscription: return "assemblyAITranscription"
        case .whisperTranscription: return "whisperTranscription"
        case .elevenLabsTranscription: return "elevenLabsTranscription"
        case .openAILiveTranscription: return "openAILiveTranscription"
        case .elevenLabsVoice: return "elevenLabsVoice"
        case .openAICompatibleVoice: return "openAICompatibleVoice"
        case .webSearch(let preset): return "webSearch." + preset.rawValue
        }
    }

    /// How the use is named where an account lists what it's used by.
    var usageName: String {
        switch self {
        case .assemblyAITranscription:
            return String(localized: "AssemblyAI speech recognition", comment: "Settings › Providers and keys: what uses this key.")
        case .whisperTranscription:
            return String(localized: "Whisper speech recognition", comment: "Settings › Providers and keys: what uses this key.")
        case .elevenLabsTranscription:
            return String(localized: "Scribe speech recognition", comment: "Settings › Providers and keys: what uses this key.")
        case .openAILiveTranscription:
            return String(localized: "OpenAI live speech recognition", comment: "Settings › Providers and keys: what uses this key.")
        case .elevenLabsVoice:
            return String(localized: "ElevenLabs voice", comment: "Settings › Providers and keys: what uses this key.")
        case .openAICompatibleVoice:
            return String(localized: "Voice", comment: "Settings › Providers and keys: what uses this key.")
        case .webSearch:
            return String(localized: "Web search", comment: "Settings › Providers and keys: what uses this key.")
        }
    }

    /// The Keychain item builds before accounts kept this use's key in.
    var legacyKeychainAccountName: String? {
        switch self {
        case .assemblyAITranscription: return ServiceSecretAccount.assemblyAI.keychainAccountName
        case .whisperTranscription: return ServiceSecretAccount.openAICompatibleTranscription.keychainAccountName
        case .elevenLabsVoice: return ServiceSecretAccount.elevenLabs.keychainAccountName
        case .openAICompatibleVoice: return ServiceSecretAccount.openAICompatibleSpeech.keychainAccountName
        case .webSearch(let preset): return WebSearchSettings.keychainAccountName(for: preset)
        case .elevenLabsTranscription, .openAILiveTranscription: return nil
        }
    }

    /// Which accounts the use takes its key from now, from the address it's
    /// set to; nil when it needs none.
    var currentKind: ServiceAccountKind? {
        switch self {
        case .assemblyAITranscription: return ServiceAccountKind(provider: .assemblyAI)
        case .elevenLabsTranscription, .elevenLabsVoice: return ServiceAccountKind(provider: .elevenLabs)
        case .openAILiveTranscription: return ServiceAccountKind(provider: .openAI)
        case .whisperTranscription: return ServiceAccountKind.forBaseURL(WhisperTranscriptionSettings.baseURL)
        case .openAICompatibleVoice: return ServiceAccountKind.forBaseURL(OpenAICompatibleSpeechSettings.baseURL)
        case .webSearch(let preset):
            if preset == .firecrawl {
                return ServiceAccountKind.forBaseURL(WebSearchSettings.firecrawlBaseURL)
            }
            return ServiceAccountProvider.provider(for: preset).map { ServiceAccountKind(provider: $0) }
        }
    }
}

// MARK: - Choosing an account (pure)

enum ServiceAccountResolver {
    /// The account a use takes its key from: the one it picked if it still
    /// exists, else the first of that kind (the only one, usually), else none.
    static func account(
        for kind: ServiceAccountKind,
        chosenAccountIdentifier: UUID?,
        in accounts: [ServiceAccount]
    ) -> ServiceAccount? {
        let matchingAccounts = accounts.filter { $0.kind == kind }
        if let chosenAccountIdentifier,
           let chosenAccount = matchingAccounts.first(where: { $0.id == chosenAccountIdentifier }) {
            return chosenAccount
        }
        return matchingAccounts.first
    }

    /// "OpenAI", then "OpenAI 2", "OpenAI 3"… for a new account.
    static func newAccountName(for kind: ServiceAccountKind, existingAccounts: [ServiceAccount]) -> String {
        let takenNames = Set(existingAccounts.map(\.name))
        let baseName = kind.displayName
        if !takenNames.contains(baseName) { return baseName }
        var number = 2
        while takenNames.contains("\(baseName) \(number)") { number += 1 }
        return "\(baseName) \(number)"
    }

    /// "…a1b2", the end of a key, so two accounts can be told apart.
    static func keyEnding(_ key: String) -> String {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedKey.count > 8 else { return "…" }
        return "…" + trimmedKey.suffix(4)
    }
}

// MARK: - Where keys are kept

/// The Keychain in the app; a dictionary in tests, so test runs never
/// read or write the user's real keys.
protocol ServiceAccountSecretStorage: AnyObject {
    func secret(forKeychainAccount keychainAccountName: String) -> String?
    @discardableResult func setSecret(_ secret: String?, forKeychainAccount keychainAccountName: String) -> Bool
}

final class KeychainServiceAccountSecretStorage: ServiceAccountSecretStorage {
    func secret(forKeychainAccount keychainAccountName: String) -> String? {
        KeychainSecretStore.secret(forAccount: keychainAccountName)
    }

    @discardableResult
    func setSecret(_ secret: String?, forKeychainAccount keychainAccountName: String) -> Bool {
        KeychainSecretStore.setSecret(secret, forAccount: keychainAccountName)
    }
}

/// Why the Keychain refused a key: it is locked, or elfhub is denied access.
/// The messages name no key, and no part of one.
enum ServiceAccountStoreError: Error, Equatable, LocalizedError {
    case keychainWriteFailed
    case keychainDeleteFailed

    var errorDescription: String? {
        switch self {
        case .keychainWriteFailed:
            return String(
                localized: "Couldn't save the key to your Keychain. Unlock it or check Keychain Access, then try again.",
                comment: "Error when a key can't be saved to the Keychain."
            )
        case .keychainDeleteFailed:
            return String(
                localized: "Couldn't remove the key from your Keychain, so the account is still here. Try again.",
                comment: "Error when a key can't be removed from the Keychain."
            )
        }
    }
}

final class InMemoryServiceAccountSecretStorage: ServiceAccountSecretStorage {
    private(set) var secretsByKeychainAccountName: [String: String] = [:]
    /// Tests set these to act as a locked Keychain: a refused write or
    /// delete returns false and changes nothing, as the real one does.
    var refusesAllWrites = false
    var refusedKeychainAccountNames: Set<String> = []

    init(secretsByKeychainAccountName: [String: String] = [:]) {
        self.secretsByKeychainAccountName = secretsByKeychainAccountName
    }

    func secret(forKeychainAccount keychainAccountName: String) -> String? {
        secretsByKeychainAccountName[keychainAccountName]
    }

    @discardableResult
    func setSecret(_ secret: String?, forKeychainAccount keychainAccountName: String) -> Bool {
        if refusesAllWrites || refusedKeychainAccountNames.contains(keychainAccountName) {
            return false
        }
        if let secret, !secret.isEmpty {
            secretsByKeychainAccountName[keychainAccountName] = secret
        } else {
            secretsByKeychainAccountName[keychainAccountName] = nil
        }
        return true
    }
}

// MARK: - Store

@MainActor
final class ServiceAccountStore: ObservableObject {
    /// The app's accounts. The unit-test host gets its own empty store with
    /// keys kept in memory, so tests never touch the user's Keychain.
    static let shared: ServiceAccountStore = {
        if CompanionManager.isRunningUnitTests {
            let testDefaults = UserDefaults(suiteName: "elfhub.unit-tests.service-accounts") ?? .standard
            testDefaults.removePersistentDomain(forName: "elfhub.unit-tests.service-accounts")
            return ServiceAccountStore(userDefaults: testDefaults, secretStorage: InMemoryServiceAccountSecretStorage())
        }
        return ServiceAccountStore(userDefaults: .standard, secretStorage: KeychainServiceAccountSecretStorage())
    }()

    @Published private(set) var accounts: [ServiceAccount]
    /// Each use that's set up, by `ServiceAccountSlot.storageKey`: the
    /// account it picked, or "" when it picked none (a server needing no key).
    @Published private(set) var slotSelections: [String: String]

    static let accountsDefaultsKey = "serviceAccounts.v1"
    static let slotSelectionsDefaultsKey = "serviceAccountSlotSelections.v1"

    private let userDefaults: UserDefaults
    let secretStorage: ServiceAccountSecretStorage

    init(userDefaults: UserDefaults, secretStorage: ServiceAccountSecretStorage) {
        self.userDefaults = userDefaults
        self.secretStorage = secretStorage
        self.accounts = userDefaults.data(forKey: Self.accountsDefaultsKey)
            .flatMap { try? JSONDecoder().decode([ServiceAccount].self, from: $0) } ?? []
        self.slotSelections = userDefaults.dictionary(forKey: Self.slotSelectionsDefaultsKey) as? [String: String] ?? [:]
    }

    // MARK: Accounts

    func accounts(of kind: ServiceAccountKind) -> [ServiceAccount] {
        accounts.filter { $0.kind == kind }
    }

    func account(withIdentifier accountIdentifier: UUID) -> ServiceAccount? {
        accounts.first { $0.id == accountIdentifier }
    }

    func key(for account: ServiceAccount) -> String? {
        guard let key = secretStorage.secret(forKeychainAccount: account.keychainAccountName), !key.isEmpty else { return nil }
        return key
    }

    func keyEnding(for account: ServiceAccount) -> String {
        key(for: account).map(ServiceAccountResolver.keyEnding)
            ?? String(localized: "no key", comment: "Settings › Providers and keys: shown when an account has no key.")
    }

    func resolvedAccount(for kind: ServiceAccountKind, chosenAccountIdentifier: UUID?) -> ServiceAccount? {
        ServiceAccountResolver.account(for: kind, chosenAccountIdentifier: chosenAccountIdentifier, in: accounts)
    }

    /// Saves a key as an account. The same key already saved for that
    /// service is reused rather than saved twice. Throws, leaving the
    /// accounts as they were, when the Keychain refuses the key.
    @discardableResult
    func addAccount(kind: ServiceAccountKind, key: String, name: String? = nil) throws -> ServiceAccount {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existingAccount = accounts(of: kind).first(where: { self.key(for: $0) == trimmedKey }) {
            return existingAccount
        }
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let newAccount = ServiceAccount(
            kind: kind,
            name: trimmedName.isEmpty ? ServiceAccountResolver.newAccountName(for: kind, existingAccounts: accounts) : trimmedName
        )
        // The account is recorded only once its key is in the Keychain, so a
        // refused write never leaves an account with no key.
        guard secretStorage.setSecret(trimmedKey, forKeychainAccount: newAccount.keychainAccountName) else {
            throw ServiceAccountStoreError.keychainWriteFailed
        }
        accounts.append(newAccount)
        persistAccounts()
        return newAccount
    }

    func rename(accountWithIdentifier accountIdentifier: UUID, to newName: String) {
        let trimmedName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, let accountIndex = accounts.firstIndex(where: { $0.id == accountIdentifier }) else { return }
        accounts[accountIndex].name = trimmedName
        persistAccounts()
    }

    /// A new key for an account: everything using it switches at once, and
    /// the older builds' copies are updated too. If the Keychain refuses any
    /// copy, the copies already written get their old key back and this
    /// throws, so one key is in use everywhere or nowhere changed. If the
    /// Keychain also refuses to put a copy's old key back, that copy keeps the
    /// new key (the account then uses the new key, which the user still has in
    /// the field), and the views read the stored key again either way.
    func replaceKey(ofAccountWithIdentifier accountIdentifier: UUID, with newKey: String) throws {
        let trimmedKey = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty, let account = account(withIdentifier: accountIdentifier) else { return }
        let keychainAccountNames = [account.keychainAccountName] + account.legacyKeychainAccountNames
        var oldKeyByWrittenKeychainAccountName: [String: String?] = [:]
        for keychainAccountName in keychainAccountNames {
            let oldKey = secretStorage.secret(forKeychainAccount: keychainAccountName)
            guard secretStorage.setSecret(trimmedKey, forKeychainAccount: keychainAccountName) else {
                for (writtenKeychainAccountName, oldKeyToRestore) in oldKeyByWrittenKeychainAccountName {
                    secretStorage.setSecret(oldKeyToRestore, forKeychainAccount: writtenKeychainAccountName)
                }
                objectWillChange.send()
                throw ServiceAccountStoreError.keychainWriteFailed
            }
            oldKeyByWrittenKeychainAccountName[keychainAccountName] = oldKey
        }
        objectWillChange.send()
    }

    /// Deletes the account and its key (with the older builds' copies).
    /// Uses that picked it fall to another account of the service, or show
    /// that they need a key.
    /// Throws, keeping the account, when the Keychain refuses a delete. The
    /// older builds' copies go first and the account's own key last, so a
    /// refusal part-way leaves the account with the key it still uses.
    func removeAccount(withIdentifier accountIdentifier: UUID) throws {
        guard let account = account(withIdentifier: accountIdentifier) else { return }
        for keychainAccountName in account.legacyKeychainAccountNames + [account.keychainAccountName] {
            guard secretStorage.setSecret(nil, forKeychainAccount: keychainAccountName) else {
                throw ServiceAccountStoreError.keychainDeleteFailed
            }
        }
        accounts.removeAll { $0.id == accountIdentifier }
        persistAccounts()
    }

    private func persistAccounts() {
        if let encodedAccounts = try? JSONEncoder().encode(accounts) {
            userDefaults.set(encodedAccounts, forKey: Self.accountsDefaultsKey)
        }
    }

    // MARK: Uses (slots)

    /// Whether a use was set up (its row shows in its layer).
    func isSetUp(_ slot: ServiceAccountSlot) -> Bool {
        slotSelections[slot.storageKey] != nil
    }

    func chosenAccountIdentifier(for slot: ServiceAccountSlot) -> UUID? {
        slotSelections[slot.storageKey].flatMap(UUID.init(uuidString:))
    }

    /// Marks a use set up, with the account it picked (nil: the automatic one).
    func markSetUp(_ slot: ServiceAccountSlot, accountIdentifier: UUID?) {
        slotSelections[slot.storageKey] = accountIdentifier?.uuidString ?? ""
        persistSlotSelections()
    }

    func chooseAccount(_ accountIdentifier: UUID, for slot: ServiceAccountSlot) {
        markSetUp(slot, accountIdentifier: accountIdentifier)
    }

    /// "Stop using this here": the row leaves its layer; the key stays.
    func clearSetUp(_ slot: ServiceAccountSlot) {
        slotSelections[slot.storageKey] = nil
        persistSlotSelections()
    }

    private func persistSlotSelections() {
        userDefaults.set(slotSelections, forKey: Self.slotSelectionsDefaultsKey)
    }

    func account(for slot: ServiceAccountSlot) -> ServiceAccount? {
        guard let kind = slot.currentKind else { return nil }
        return resolvedAccount(for: kind, chosenAccountIdentifier: chosenAccountIdentifier(for: slot))
    }

    func key(for slot: ServiceAccountSlot) -> String? {
        account(for: slot).flatMap { key(for: $0) }
    }

    // MARK: Language models

    func account(forLanguageModel configuration: ProviderConfiguration) -> ServiceAccount? {
        guard let kind = ServiceAccountKind.forLanguageModel(configuration) else { return nil }
        // A model migrated from 0.1.0 has no saved account until its mapping is stored (a launch where one stored model did not
        // decode, or a quit before the save, leaves it unset). Its own old key's account is then the one made from that key, so a
        // second model on the same service does not take the first model's key. Only an account of the same service counts.
        if configuration.accountIdentifier == nil {
            let legacyKeychainAccountName = KeychainSecretStore.account(forProviderID: configuration.id)
            let accountMadeFromOwnOldKey = accounts(of: kind).first {
                $0.legacyKeychainAccountNames.contains(legacyKeychainAccountName)
            }
            if let accountMadeFromOwnOldKey {
                return accountMadeFromOwnOldKey
            }
        }
        return resolvedAccount(for: kind, chosenAccountIdentifier: configuration.accountIdentifier)
    }

    /// The account the model editor's key picker shows: the one requests use, so an unmapped migrated model shows its own key.
    func accountIdentifierShown(forLanguageModel configuration: ProviderConfiguration) -> UUID? {
        account(forLanguageModel: configuration)?.id ?? configuration.accountIdentifier
    }

    func key(forLanguageModel configuration: ProviderConfiguration) -> String? {
        account(forLanguageModel: configuration).flatMap { key(for: $0) }
    }

    // MARK: What uses an account

    /// The models and uses taking their key from an account, by name.
    func usages(of account: ServiceAccount, languageModelConfigurations: [ProviderConfiguration]) -> [String] {
        var usageNames: [String] = []
        for configuration in languageModelConfigurations where self.account(forLanguageModel: configuration)?.id == account.id {
            usageNames.append(configuration.model.isEmpty ? configuration.displayName : configuration.model)
        }
        for slot in ServiceAccountSlot.allCases where isInUse(slot) && self.account(for: slot)?.id == account.id {
            if !usageNames.contains(slot.usageName) { usageNames.append(slot.usageName) }
        }
        return usageNames
    }

    /// A web-search key is never "set up" by a row (the key resolves without one), so it is in use exactly when its search is the
    /// selected one; every other use is in use once it was set up.
    private func isInUse(_ slot: ServiceAccountSlot) -> Bool {
        if case let .webSearch(preset) = slot {
            return WebSearchSettings.selectedPreset(in: userDefaults) == preset
        }
        return isSetUp(slot)
    }

    // MARK: Importing keys saved before accounts

    /// Turns keys saved before accounts into accounts: the same key for the
    /// same service becomes one account. Items already imported are
    /// skipped, so this can run every launch (a Keychain that was locked
    /// the first time is picked up later). Returns the account each newly
    /// imported item now uses.
    @discardableResult
    func importLegacyKeys(_ legacyKeyItems: [ServiceAccountLegacyKeyItem]) -> [ServiceAccountLegacyKeyUse: UUID] {
        var accountIdentifierByUse: [ServiceAccountLegacyKeyUse: UUID] = [:]
        var didChangeAccounts = false
        for legacyKeyItem in legacyKeyItems {
            let trimmedKey = legacyKeyItem.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else { continue }
            if accounts.contains(where: { $0.legacyKeychainAccountNames.contains(legacyKeyItem.legacyKeychainAccountName) }) {
                continue
            }
            let accountIndex: Int
            if let existingIndex = accounts.firstIndex(where: { $0.kind == legacyKeyItem.kind && key(for: $0) == trimmedKey }) {
                accountIndex = existingIndex
            } else {
                let newAccount = ServiceAccount(
                    kind: legacyKeyItem.kind,
                    name: ServiceAccountResolver.newAccountName(for: legacyKeyItem.kind, existingAccounts: accounts)
                )
                // A refused write skips this item without recording its old
                // name, so the next launch tries it again.
                guard secretStorage.setSecret(trimmedKey, forKeychainAccount: newAccount.keychainAccountName) else { continue }
                accounts.append(newAccount)
                accountIndex = accounts.count - 1
            }
            accounts[accountIndex].legacyKeychainAccountNames.append(legacyKeyItem.legacyKeychainAccountName)
            didChangeAccounts = true
            accountIdentifierByUse[legacyKeyItem.use] = accounts[accountIndex].id
            if case let .slot(slot) = legacyKeyItem.use, !isSetUp(slot) {
                markSetUp(slot, accountIdentifier: accounts[accountIndex].id)
            }
        }
        if didChangeAccounts { persistAccounts() }
        return accountIdentifierByUse
    }
}

/// What a key saved before accounts was used for.
enum ServiceAccountLegacyKeyUse: Hashable {
    case languageModel(configurationIdentifier: UUID)
    case slot(ServiceAccountSlot)
}

/// One key saved before accounts, read from its old Keychain item.
struct ServiceAccountLegacyKeyItem: Equatable {
    let legacyKeychainAccountName: String
    let key: String
    let kind: ServiceAccountKind
    let use: ServiceAccountLegacyKeyUse
}

// MARK: - Migration at launch

enum ServiceAccountMigration {
    /// Imports the keys older builds saved (never in the unit-test host).
    /// Returns, for models whose key was just imported, the account each now
    /// uses, so the store can record it.
    static func importLegacyKeys(
        languageModelConfigurations: [ProviderConfiguration],
        into serviceAccountStore: ServiceAccountStore
    ) -> [UUID: UUID] {
        let legacyKeyItems = collectLegacyKeyItems(
            languageModelConfigurations: languageModelConfigurations,
            readSecret: { KeychainSecretStore.secret(forAccount: $0) }
        )
        let accountIdentifierByUse = serviceAccountStore.importLegacyKeys(legacyKeyItems)
        // An endpoint whose key was saved but whose address never was (the
        // default OpenAI one) is set up: save its address so its row shows.
        for legacyKeyItem in legacyKeyItems where accountIdentifierByUse[legacyKeyItem.use] != nil {
            if legacyKeyItem.use == .slot(.whisperTranscription), !WhisperTranscriptionSettings.hasSavedEndpoint {
                WhisperTranscriptionSettings.baseURL = WhisperTranscriptionSettings.baseURL
            }
            if legacyKeyItem.use == .slot(.openAICompatibleVoice), !OpenAICompatibleSpeechSettings.hasSavedEndpoint {
                OpenAICompatibleSpeechSettings.baseURL = OpenAICompatibleSpeechSettings.baseURL
            }
        }
        var accountIdentifierByConfigurationIdentifier: [UUID: UUID] = [:]
        for (use, accountIdentifier) in accountIdentifierByUse {
            if case let .languageModel(configurationIdentifier) = use {
                accountIdentifierByConfigurationIdentifier[configurationIdentifier] = accountIdentifier
            }
        }
        return accountIdentifierByConfigurationIdentifier
    }

    /// Every key an older build saved, with the service it belongs to.
    static func collectLegacyKeyItems(
        languageModelConfigurations: [ProviderConfiguration],
        readSecret: (String) -> String?
    ) -> [ServiceAccountLegacyKeyItem] {
        var legacyKeyItems: [ServiceAccountLegacyKeyItem] = []
        for configuration in languageModelConfigurations {
            let legacyKeychainAccountName = KeychainSecretStore.account(forProviderID: configuration.id)
            guard let kind = ServiceAccountKind.forLanguageModel(configuration)
                    ?? ServiceAccountKind.forBaseURL(configuration.baseURL),
                  let key = readSecret(legacyKeychainAccountName), !key.isEmpty else { continue }
            legacyKeyItems.append(ServiceAccountLegacyKeyItem(
                legacyKeychainAccountName: legacyKeychainAccountName,
                key: key,
                kind: kind,
                use: .languageModel(configurationIdentifier: configuration.id)
            ))
        }
        for slot in ServiceAccountSlot.allCases {
            guard let legacyKeychainAccountName = slot.legacyKeychainAccountName,
                  let kind = slot.currentKind,
                  let key = readSecret(legacyKeychainAccountName), !key.isEmpty else { continue }
            legacyKeyItems.append(ServiceAccountLegacyKeyItem(
                legacyKeychainAccountName: legacyKeychainAccountName,
                key: key,
                kind: kind,
                use: .slot(slot)
            ))
        }
        return legacyKeyItems
    }
}

// MARK: - Checking a key

enum ServiceAccountKeyCheck {
    /// Whether "Check key" can ask this service.
    static func canCheck(_ kind: ServiceAccountKind) -> Bool {
        kind.provider.languageModelPresetIdentifier != nil
            || kind.provider == .elevenLabs
            || kind.provider == .assemblyAI
    }

    /// What "Check key" sends to services that are checked by a request of their own
    /// rather than by listing models; nil for the rest. The key goes only in the
    /// header the service expects, never in the address.
    ///
    /// OpenRouter lists its models to anyone, so a model list says nothing about
    /// the key; its key request (`GET /api/v1/key`, the one the balance check
    /// uses) is answered 401 for a key it doesn't know.
    static func checkRequest(kind: ServiceAccountKind, key: String) -> URLRequest? {
        switch kind.provider {
        case .openRouter:
            return ProviderAccountBalanceService.openRouter.balanceRequest(apiKey: key)
        case .elevenLabs:
            return ProviderAccountBalanceService.elevenLabs.balanceRequest(apiKey: key)
        case .assemblyAI:
            var transcriptListRequest = URLRequest(url: URL(string: "https://api.assemblyai.com/v2/transcript?limit=1")!)
            transcriptListRequest.setValue(key, forHTTPHeaderField: "Authorization")
            transcriptListRequest.timeoutInterval = 15
            return transcriptListRequest
        default:
            return nil
        }
    }

    /// The words for a service's answer to its check request. A success whose
    /// body isn't what that service sends is never called working.
    static func message(forKind kind: ServiceAccountKind, statusCode: Int, responseData: Data) -> String {
        let permissionMessage = String(
            localized: "This key works for speech but can't read your account (it lacks the user_read permission).",
            comment: "Key check: the ElevenLabs key lacks the user_read permission."
        )
        switch statusCode {
        case 200..<300:
            guard let answer = (try? JSONSerialization.jsonObject(with: responseData)) as? [String: Any] else {
                return String(
                    localized: "Couldn't check (\(kind.displayName)'s answer couldn't be read). Check your connection and try again.",
                    comment: "Key check: the service's answer couldn't be read."
                )
            }
            // OpenRouter's key request answers {"data": {...}}.
            if kind.provider == .openRouter, !(answer["data"] is [String: Any]) {
                return String(
                    localized: "Couldn't check (\(kind.displayName)'s answer couldn't be read). Check your connection and try again.",
                    comment: "Key check: the service's answer couldn't be read."
                )
            }
            return String(localized: "The key works.", comment: "Key check: the service accepted the key.")
        case 401:
            if kind.provider == .elevenLabs,
               ProviderAccountBalanceParsing.elevenLabsAnswerSaysPermissionIsMissing(responseData) {
                return permissionMessage
            }
            return String(
                localized: "\(kind.displayName) didn't accept the key. Check it and try again.",
                comment: "Key check: the service refused the key."
            )
        case 403 where kind.provider == .elevenLabs:
            // The key is real, and limited to what it was given.
            return permissionMessage
        case 500...599:
            // The service's own trouble: asking again later is what helps.
            return String(
                localized: "Couldn't check (\(kind.displayName) answered \(statusCode)). Try again later.",
                comment: "Key check: server error; the number is the HTTP status."
            )
        default:
            return String(
                localized: "Couldn't check (\(kind.displayName) answered \(statusCode)).",
                comment: "Key check: error answer; the number is the HTTP status."
            )
        }
    }

    /// The words for a model list that failed. Gemini answers a key it doesn't
    /// know with 400 and a body naming `API_KEY_INVALID`, not with 401.
    static func message(forModelListFailure failure: Error, kind: ServiceAccountKind) -> String {
        if case let LanguageModelProviderError.httpError(statusCode, body) = failure {
            if statusCode == 401 || statusCode == 403 {
                return String(
                    localized: "\(kind.displayName) didn't accept the key. Check it and try again.",
                    comment: "Key check: the service refused the key."
                )
            }
            if kind.provider == .gemini, isGeminiInvalidKeyAnswer(statusCode: statusCode, responseData: Data(body.utf8)) {
                return String(
                    localized: "\(kind.displayName) didn't accept the key. Check it and try again.",
                    comment: "Key check: the service refused the key."
                )
            }
        }
        let shortFailureDescription = String(failure.localizedDescription.prefix(100))
        return String(localized: "Couldn't check: \(shortFailureDescription)", comment: "Key check: the request failed with this error.")
    }

    /// Gemini's answer for an unknown key: 400, with `API_KEY_INVALID` as the
    /// `reason` of an entry in `error.details`.
    static func isGeminiInvalidKeyAnswer(statusCode: Int, responseData: Data) -> Bool {
        guard statusCode == 400,
              let answer = (try? JSONSerialization.jsonObject(with: responseData)) as? [String: Any],
              let errorObject = answer["error"] as? [String: Any],
              let detailEntries = errorObject["details"] as? [[String: Any]] else { return false }
        return detailEntries.contains { ($0["reason"] as? String) == "API_KEY_INVALID" }
    }

    /// Asks the service something small with the key; the answer in words.
    /// `send` is how a request goes out (the tests give a stubbed answer).
    static func check(
        kind: ServiceAccountKind,
        key: String,
        send: ((URLRequest) async throws -> (Data, URLResponse))? = nil
    ) async -> String {
        guard send != nil || !CompanionManager.isRunningUnitTests else { return "Not checked in tests." }
        if let checkRequest = checkRequest(kind: kind, key: key) {
            do {
                let (responseData, response) = try await (send ?? { try await URLSession.shared.data(for: $0) })(checkRequest)
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                return message(forKind: kind, statusCode: statusCode, responseData: responseData)
            } catch {
                let shortErrorDescription = String(error.localizedDescription.prefix(100))
                return String(
                    localized: "Couldn't check: \(shortErrorDescription)",
                    comment: "Key check: the request failed with this error."
                )
            }
        }
        guard let presetIdentifier = kind.provider.languageModelPresetIdentifier,
              let preset = LanguageModelProviderCatalog.preset(withIdentifier: presetIdentifier) else {
            return String(
                localized: "This key is checked when it's used.",
                comment: "Key check: this service can't be checked ahead of use."
            )
        }
        let configuration = preset.makeConfiguration()
        guard let modelListRequest = LocalModelServerDiscovery.modelListRequest(for: configuration, apiKey: key) else {
            return String(
                localized: "This key is checked when it's used.",
                comment: "Key check: this service can't be checked ahead of use."
            )
        }
        do {
            let (responseData, response) = try await (send ?? { try await URLSession.shared.data(for: $0) })(modelListRequest)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(statusCode) else {
                return message(
                    forModelListFailure: LanguageModelProviderError.httpError(statusCode: statusCode, body: String(decoding: responseData, as: UTF8.self)),
                    kind: kind
                )
            }
            // "Works" only for an answer that carries the list: a captive
            // portal's page or an unrelated JSON object proves nothing.
            let listFieldName = configuration.kind == .gemini ? "models" : "data"
            guard let answer = (try? JSONSerialization.jsonObject(with: responseData)) as? [String: Any],
                  answer[listFieldName] is [Any] else {
                return String(
                    localized: "Couldn't check (\(kind.displayName)'s answer couldn't be read). Check your connection and try again.",
                    comment: "Key check: the service's answer couldn't be read."
                )
            }
            let modelIdentifiers = configuration.kind == .gemini
                ? LocalModelServerDiscovery.parseGeminiModelIdentifiers(fromModelsResponse: responseData)
                : LocalModelServerDiscovery.parseModelIdentifiers(fromModelsResponse: responseData)
            return modelIdentifiers.isEmpty
                ? String(localized: "The key works.", comment: "Key check: the service accepted the key.")
                : String(
                    localized: "The key works · \(modelIdentifiers.count) models.",
                    comment: "Key check: the key works; the number is how many models it lists."
                )
        } catch {
            return message(forModelListFailure: error, kind: kind)
        }
    }
}
