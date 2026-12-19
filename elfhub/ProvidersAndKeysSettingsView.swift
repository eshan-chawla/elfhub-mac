//
//  ProvidersAndKeysSettingsView.swift
//  elfhub
//
//  Settings › Providers and keys — one row per provider with its keys, what uses
//  each, a balance check for that row only (on press) and Add another key;
//  "Add a key" and "Add custom endpoint" sit at the foot. The key editor and the
//  removal flow are the ones the page always had; `AccountKeyPicker`,
//  `AccountAddGroup` and `ServiceAccountRemovalFallback` stay in
//  ServiceAccountViews.swift.
//

import AppKit
import Combine
import SwiftUI

// MARK: - Grouping keys into provider rows

/// One provider (or one custom host) and every key saved for it.
struct ProviderKeyRow: Identifiable {
    let kind: ServiceAccountKind
    let accounts: [ServiceAccount]

    var id: ServiceAccountKind { kind }

    /// The service that reports what's left on the account, when this provider has one.
    var balanceService: ProviderAccountBalanceService? {
        ProviderAccountBalanceService.service(for: kind.provider)
    }

    /// Whose spend and limit this row shows: the same identity the usage ledgers and the limit gate use. A key saved for a
    /// server on this Mac (an LM Studio or llama.cpp server with auth) is On this Mac, as what's sent there is counted:
    /// free and never limited, so the row offers no limit that could never apply.
    var usageProviderIdentity: UsageProviderIdentity {
        if let customHost = kind.customHost, LanguageModelPricing.isHostOnThisMac(customHost) {
            return .onThisMac
        }
        return UsageProviderIdentity(serviceAccountKind: kind)
    }

    /// What Set limit… edits for this row.
    var spendLimitScope: SpendLimitScope {
        .provider(usageProviderIdentity)
    }
}

/// The one line on a provider's card: what this month has cost and the limit, if there is one.
enum ProviderMonthSpendLine {
    /// The row's line from this month's spend and the limits. A row is shown only for a paid provider, which the total
    /// limit covers, so a reached total is said there: it's what stops the provider when it has no limit of its own.
    static func text(for providerIdentity: UsageProviderIdentity, monthSpend: MonthSpend, limits: SpendLimits) -> String {
        let providerScope = SpendLimitScope.provider(providerIdentity)
        let isTotalLimitReached = limits.totalDollars.map { totalLimitDollars in
            SpendLimitPolicy.hasReached(spent: monthSpend.totalDollars, limit: totalLimitDollars)
        } ?? false
        return text(
            monthDollars: monthSpend.spentDollars(for: providerScope),
            limitDollars: limits.limitDollars(for: providerScope),
            isMonthUnknown: monthSpend.isUnknown,
            isTotalLimitReached: isTotalLimitReached
        )
    }

    /// While the month is unknown (some usage couldn't be read) the figure is a floor, so it says "at least". A reached
    /// total limit is named, never left as "no limit" while every request to the provider stops.
    static func text(monthDollars: Double, limitDollars: Double?, isMonthUnknown: Bool = false, isTotalLimitReached: Bool = false) -> String {
        let spentText = LanguageModelUsageFormatting.dollars(monthDollars)
        let spentThisMonthPhrase = isMonthUnknown
            ? String(localized: "at least \(spentText) this month", comment: "Settings › Providers and keys: spend so far, a floor.")
            : String(localized: "\(spentText) this month", comment: "Settings › Providers and keys: spend so far this month.")
        var limitPhrases: [String] = []
        if let limitDollars {
            let limitText = LanguageModelUsageFormatting.dollars(limitDollars)
            limitPhrases.append(String(
                localized: "limit \(limitText)",
                comment: "Settings › Providers and keys: the provider's monthly spend limit."
            ))
        }
        if isTotalLimitReached {
            limitPhrases.append(String(
                localized: "total limit reached",
                comment: "Settings › Providers and keys: the total spend limit is reached."
            ))
        }
        if limitPhrases.isEmpty {
            limitPhrases.append(String(localized: "no limit", comment: "Settings › Providers and keys: no spend limit is set."))
        }
        return ([spentThisMonthPhrase] + limitPhrases).joined(separator: " · ")
    }

    /// Free providers (and hosts the user marked free) cost nothing and are never limited, so they show no line.
    static func isShown(for providerIdentity: UsageProviderIdentity, providerStorageKeysMarkedFree: Set<String>) -> Bool {
        !providerIdentity.isAlwaysFree && !providerStorageKeysMarkedFree.contains(providerIdentity.storageKey)
    }
}

enum ProviderKeyRows {
    /// One row per kind, in the order of `ServiceAccountProvider.allCases`, custom
    /// hosts last by host (case-insensitive); a row's keys stay in the order saved.
    static func rows(for accounts: [ServiceAccount]) -> [ProviderKeyRow] {
        let kindsInSavedOrder = accounts.reduce(into: [ServiceAccountKind]()) { uniqueKinds, account in
            if !uniqueKinds.contains(account.kind) { uniqueKinds.append(account.kind) }
        }
        let providerOrder = ServiceAccountProvider.allCases
        let orderedKinds = kindsInSavedOrder.sorted { firstKind, secondKind in
            if firstKind.provider != secondKind.provider {
                let firstProviderPosition = providerOrder.firstIndex(of: firstKind.provider) ?? providerOrder.count
                let secondProviderPosition = providerOrder.firstIndex(of: secondKind.provider) ?? providerOrder.count
                return firstProviderPosition < secondProviderPosition
            }
            return (firstKind.customHost ?? "").lowercased() < (secondKind.customHost ?? "").lowercased()
        }
        return orderedKinds.map { kind in
            ProviderKeyRow(kind: kind, accounts: accounts.filter { $0.kind == kind })
        }
    }
}

// MARK: - Settings › Providers and keys

struct ProvidersAndKeysSettingsContent: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject private var serviceAccountStore: ServiceAccountStore = .shared
    @ObservedObject private var providerConfigurationStore: ProviderConfigurationStore
    @ObservedObject private var chatGPTPlanAccount: ChatGPTPlanAccount = .shared
    @ObservedObject private var balanceChecker: ProviderAccountBalanceChecker = .shared
    @ObservedObject private var spendLimitStore: SpendLimitStore = .shared

    @ObservedObject private var languageModelUsageLedger: LanguageModelUsageLedger = .shared
    @ObservedObject private var speechServiceUsageLedger: SpeechServiceUsageLedger = .shared

    /// The provider whose limit is being edited.
    @State private var spendLimitScopeBeingEdited: SpendLimitScope?
    /// This month's spend, summed once and kept: summing reads both ledgers and lists the usage folder, so the body
    /// (which re-runs on every keystroke in the key editor) only reads this. Refreshed by `refreshMonthSpend`.
    @State private var monthSpendSnapshot: MonthSpend?

    /// The account whose editor is open.
    @State private var editingAccountIdentifier: UUID?
    /// The service a new key is being added for.
    @State private var kindBeingAdded: ServiceAccountKind?
    @State private var isShowingAddPicker = false
    @State private var accountPendingRemoval: ServiceAccount?
    /// After a key that powers several layers is added: where else it works.
    @State private var justAddedAccountIdentifier: UUID?
    /// The "Add custom endpoint" sheets, when open. A new request each opening starts them fresh.
    @State private var addModelSheetRequest: AddLanguageModelSheetRequest?
    @State private var speechEndpointSheetRequest: AddSpeechEndpointSheetRequest?

    // The editor's fields.
    @State private var nameInput = ""
    @State private var keyInput = ""
    @State private var keyCheckMessage: String?
    @State private var isCheckingKey = false
    /// Why the Keychain refused the last save or removal; the editor stays
    /// open and the account stays as it was.
    @State private var keychainErrorMessage: String?
    /// The account the refused save or removal was for, so the message shows
    /// at its row; nil for a key being added (the message shows in the editor).
    @State private var keychainErrorAccountIdentifier: UUID?

    init(companionManager: CompanionManager) {
        self.companionManager = companionManager
        self.providerConfigurationStore = companionManager.providerConfigurationStore
    }

    var body: some View {
        if case let .signedIn(email, _) = chatGPTPlanAccount.signInStatus {
            SettingsSection(
                title: "ChatGPT",
                caption: String(
                    localized: "Your ChatGPT plan answers with OpenAI's models, signed in instead of with a key.",
                    comment: "Settings › Providers and keys: caption of the ChatGPT section."
                )
            ) {
                SettingsLabeledRow(
                    title: "ChatGPT",
                    detail: email ?? String(
                        localized: "Signed in",
                        comment: "Settings › Providers and keys: ChatGPT row when the account has no email."
                    )
                ) {
                    HStack(spacing: 8) {
                        Button("Use a different account") { chatGPTPlanAccount.startSignIn(asDifferentAccount: true) }
                            .pointerCursor()
                        Button("Sign out") { Task { await chatGPTPlanAccount.signOut() } }
                            .pointerCursor()
                    }
                }
            }
        }

        SettingsSection(
            title: String(localized: "Keys", comment: "Settings › Providers and keys: title of the Keys section."),
            caption: String(
                localized: "Kept in your Keychain. Requests go from this Mac straight to each service.",
                comment: "Settings › Providers and keys: caption of the Keys section."
            )
        ) {
            VStack(alignment: .leading, spacing: 10) {
                if let kindBeingAdded {
                    accountEditor(account: nil, kind: kindBeingAdded)
                    keychainErrorText(forAccountWithIdentifier: nil)
                } else if isShowingAddPicker {
                    addPicker
                } else {
                    if serviceAccountStore.accounts.isEmpty {
                        Text("No keys yet. Add one here, or while adding a model, speech recognition or a voice.")
                            .font(DS.Typography.interface(size: 12))
                            .foregroundColor(DS.Colors.textTertiary)
                    }
                    VStack(spacing: 10) {
                        ForEach(ProviderKeyRows.rows(for: serviceAccountStore.accounts)) { providerKeyRow in
                            providerRow(providerKeyRow, monthSpend: monthSpendSnapshot)
                        }
                    }
                    HStack(spacing: 16) {
                        ModelProviderAddButton(
                            title: String(localized: "Add a key", comment: "Settings › Providers and keys: button that adds a key.")
                        ) {
                            keychainErrorMessage = nil
                            isShowingAddPicker = true
                        }
                        addCustomEndpointMenu
                        Spacer()
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .onAppear {
            keychainErrorMessage = nil
            refreshMonthSpend()
        }
        // Each of these announces a change just before it happens, so the sum waits one turn of the main run loop.
        .onReceive(
            Publishers.Merge4(
                languageModelUsageLedger.objectWillChange,
                speechServiceUsageLedger.objectWillChange,
                spendLimitStore.objectWillChange,
                serviceAccountStore.objectWillChange
            ).receive(on: DispatchQueue.main)
        ) { _ in refreshMonthSpend() }
        .sheet(item: $spendLimitScopeBeingEdited) { spendLimitScope in
            SpendLimitEditorSheet(scope: spendLimitScope, spendLimitStore: spendLimitStore)
        }
        .sheet(item: $addModelSheetRequest) { openedSheetRequest in
            AddLanguageModelSheet(
                store: providerConfigurationStore,
                initialDraft: openedSheetRequest.initialDraft,
                // The ChatGPT plan and Ollama are set up under Models, so the sheet closes and the page follows.
                onChooseChatGPTPlan: {
                    addModelSheetRequest = nil
                    companionManager.requestedLanguageModelPanel = .chatGPTPlan
                    companionManager.requestedMainAppSection = .settings(.models)
                },
                onChooseOllamaDownloads: {
                    addModelSheetRequest = nil
                    companionManager.requestedLanguageModelPanel = .ollamaDownloads
                    companionManager.requestedMainAppSection = .settings(.models)
                },
                onClose: { addModelSheetRequest = nil }
            )
        }
        .sheet(item: $speechEndpointSheetRequest) { openedSheetRequest in
            AddSpeechEndpointSheet(
                companionManager: companionManager,
                initialDraft: openedSheetRequest.initialDraft,
                onClose: { speechEndpointSheetRequest = nil }
            )
        }
        .confirmationDialog(
            "Remove your \(accountPendingRemoval?.name ?? "") key?",
            isPresented: Binding(
                get: { accountPendingRemoval != nil },
                set: { isPresented in if !isPresented { accountPendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove key", role: .destructive) {
                if let accountPendingRemoval { remove(accountPendingRemoval) }
                accountPendingRemoval = nil
            }
        } message: {
            Text(accountPendingRemoval.map(removalMessage(for:)) ?? "")
        }
    }

    /// The Keychain's refusal, shown where the user acted: under the account's
    /// row or editor, or under the editor of a key being added.
    @ViewBuilder
    private func keychainErrorText(forAccountWithIdentifier accountIdentifier: UUID?) -> some View {
        if let keychainErrorMessage, keychainErrorAccountIdentifier == accountIdentifier {
            Text(keychainErrorMessage)
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.destructiveText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
        }
    }

    // MARK: Rows

    private func refreshMonthSpend() {
        monthSpendSnapshot = SpendLimitGate.shared.monthSpend()
    }

    private func usages(of account: ServiceAccount) -> [String] {
        serviceAccountStore.usages(of: account, languageModelConfigurations: providerConfigurationStore.configurations)
    }

    /// One provider: its name, a balance check for its own keys when it has one,
    /// each key on its own line and Add another key.
    private func providerRow(_ providerKeyRow: ProviderKeyRow, monthSpend: MonthSpend?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(providerKeyRow.kind.displayName)
                    .font(DS.Typography.interface(size: 13, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if providerKeyRow.balanceService != nil {
                    balanceCheckControl(for: providerKeyRow)
                }
            }
            monthSpendAndLimit(for: providerKeyRow, monthSpend: monthSpend)
            ForEach(providerKeyRow.accounts) { account in
                if editingAccountIdentifier == account.id {
                    accountEditor(account: account, kind: account.kind)
                } else {
                    accountRow(account)
                }
                keychainErrorText(forAccountWithIdentifier: account.id)
                if justAddedAccountIdentifier == account.id {
                    alsoWorksForHint(account)
                }
            }
            ModelProviderAddButton(
                title: String(localized: "Add another key", comment: "Settings › Providers and keys: adds another key.")
            ) {
                startAdding(providerKeyRow.kind)
            }
        }
        // One card per provider, its key lines inside it.
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .fill(DS.Colors.contrastTint.opacity(0.03))
        )
    }

    /// This month's spend and limit for the provider, with Set limit…; nothing for a provider that's free.
    @ViewBuilder
    private func monthSpendAndLimit(for providerKeyRow: ProviderKeyRow, monthSpend: MonthSpend?) -> some View {
        let providerScope = providerKeyRow.spendLimitScope
        if let monthSpend, ProviderMonthSpendLine.isShown(
            for: providerKeyRow.usageProviderIdentity,
            providerStorageKeysMarkedFree: spendLimitStore.providerStorageKeysMarkedFree
        ) {
            HStack(alignment: .center, spacing: 8) {
                SettingsRowDetail(text: ProviderMonthSpendLine.text(
                    for: providerKeyRow.usageProviderIdentity,
                    monthSpend: monthSpend,
                    limits: spendLimitStore.limits
                ))
                Spacer(minLength: 8)
                Button("Set limit…") { spendLimitScopeBeingEdited = providerScope }
                    .dsSecondaryButtonStyle(size: .small)
                    .help("Stop requests to \(providerKeyRow.kind.displayName) once this month's spend reaches an amount")
            }
        }
    }

    private func accountRow(_ account: ServiceAccount) -> some View {
        let accountUsages = usages(of: account)
        let accountUsageList = accountUsages.joined(separator: ", ")
        let usedByText = accountUsages.isEmpty
            ? ""
            : " · " + String(
                localized: "used by \(accountUsageList)",
                comment: "Settings › Providers and keys: key row: what uses the key."
            )
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: "key")
                .font(DS.Typography.interface(size: 13))
                .foregroundColor(DS.Colors.textTertiary)
            Text("\(account.name) · \(serviceAccountStore.keyEnding(for: account))\(usedByText)")
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .lineLimit(2)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if accountUsages.isEmpty {
                ModelProviderBadgeView(badge: ModelProviderRowBadge(
                    text: String(localized: "not used yet", comment: "Settings › Providers and keys: badge on a key nothing uses."),
                    tone: .neutral
                ))
            }
            balanceText(for: account)
            Button(action: { startEditing(account) }) {
                Image(systemName: "pencil").foregroundColor(DS.Colors.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Rename, replace or check the key")
            .accessibilityLabel("Rename, replace or check the key")
            .pointerCursor()
            Button(action: { accountPendingRemoval = account }) {
                Image(systemName: "trash").foregroundColor(DS.Colors.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Remove the key from your Keychain")
            .accessibilityLabel("Remove the key from your Keychain")
            .pointerCursor()
        }
        .padding(.vertical, 4)
    }

    // MARK: Add custom endpoint

    /// For a service elfhub has no tile for: opens the sheet at its address step.
    private var addCustomEndpointMenu: some View {
        Menu {
            Button("For a language model…") {
                addModelSheetRequest = AddLanguageModelSheetRequest(initialDraft: AddLanguageModelDraft.addingCustomAddress())
            }
            Button("For speech-to-text…") {
                speechEndpointSheetRequest = AddSpeechEndpointSheetRequest(initialDraft: AddSpeechEndpointDraft.addingCustomAddress(for: .speechToText))
            }
            Button("For the voice…") {
                speechEndpointSheetRequest = AddSpeechEndpointSheetRequest(initialDraft: AddSpeechEndpointDraft.addingCustomAddress(for: .voice))
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                Text("Add custom endpoint")
            }
            .font(DS.Typography.interface(size: 12, weight: .medium))
            .foregroundColor(DS.Colors.accentText)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointerCursor()
    }

    // MARK: Balances

    /// The balance accounts of this row's keys only, so pressing Check balance
    /// asks nothing about another provider.
    private func balanceAccounts(for providerKeyRow: ProviderKeyRow) -> [ProviderAccountBalanceAccount] {
        providerKeyRow.accounts.compactMap { account in
            ProviderAccountBalanceAccounts.balanceAccount(
                for: account,
                serviceAccountStore: serviceAccountStore,
                languageModelConfigurations: providerConfigurationStore.configurations
            )
        }
    }

    /// Asks the service only when pressed, never on appear.
    @ViewBuilder
    private func balanceCheckControl(for providerKeyRow: ProviderKeyRow) -> some View {
        let rowBalanceAccounts = balanceAccounts(for: providerKeyRow)
        let isRowChecking = rowBalanceAccounts.contains { balanceChecker.checkStatesByAccountIdentifier[$0.id] == .checking }
        let hasRowBeenChecked = rowBalanceAccounts.contains { balanceChecker.checkStatesByAccountIdentifier[$0.id] != nil }
        HStack(spacing: 8) {
            if isRowChecking {
                ProgressView().controlSize(.small)
            }
            Button(
                hasRowBeenChecked
                    ? String(localized: "Check balance again", comment: "Settings › Providers and keys: button after a balance check.")
                    : String(
                        localized: "Check balance",
                        comment: "Settings › Providers and keys: button that asks the provider for the balance."
                    )
            ) {
                balanceChecker.check(rowBalanceAccounts)
            }
            .controlSize(.small)
            .disabled(isRowChecking || rowBalanceAccounts.isEmpty)
            .help(
                providerKeyRow.balanceService.map { balanceService in
                    let balanceServiceName = balanceService.displayName
                    return String(
                        localized: "Asks \(balanceServiceName) what's left on your account, with this provider's keys",
                        comment: "Settings › Providers and keys: help of Check balance."
                    )
                } ?? String(
                    localized: "Asks the service what's left on your account, with this provider's keys",
                    comment: "Settings › Providers and keys: help of Check balance when the service has no name."
                )
            )
            .pointerCursor(isEnabled: !isRowChecking && !rowBalanceAccounts.isEmpty)
        }
    }

    @ViewBuilder
    private func balanceText(for account: ServiceAccount) -> some View {
        if let balanceAccount = ProviderAccountBalanceAccounts.balanceAccount(
            for: account,
            serviceAccountStore: serviceAccountStore,
            languageModelConfigurations: providerConfigurationStore.configurations
        ) {
            switch balanceChecker.checkStatesByAccountIdentifier[balanceAccount.id] {
            case .checked(let balance):
                VStack(alignment: .trailing, spacing: 1) {
                    Text(balance.headline)
                        .font(DS.Typography.interface(size: 12, weight: .semibold))
                        .foregroundColor(balance.isRunningLow ? DS.Colors.warning : DS.Colors.textPrimary)
                        .monospacedDigit()
                    if let detail = balance.detail {
                        Text(detail)
                            .font(DS.Typography.interface(size: 10))
                            .foregroundColor(DS.Colors.textTertiary)
                            .lineLimit(1)
                    }
                }
                .help(balance.detail ?? balance.headline)
            case .failed(let message):
                Image(systemName: "exclamationmark.circle")
                    .foregroundColor(DS.Colors.warning)
                    .help(message)
            case .checking:
                ProgressView().controlSize(.small)
            case nil:
                EmptyView()
            }
        }
    }

    // MARK: Adding

    private var addPicker: some View {
        ModelProviderAddPicker(onCancel: { isShowingAddPicker = false }) {
            ForEach(AccountAddGroup.allCases) { addGroup in
                VStack(alignment: .leading, spacing: 6) {
                    Text(addGroup.title)
                        .dsLabelStyle()
                        .foregroundColor(DS.Colors.textTertiary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(addGroup.providers) { provider in
                            ModelProviderPresetTile(
                                title: provider.displayName,
                                subtitle: provider.capabilitiesSummary,
                                reservesSubtitleLine: true
                            ) {
                                startAdding(ServiceAccountKind(provider: provider))
                            }
                        }
                    }
                }
            }
        }
    }

    /// After adding a key that powers more than one layer, where else it works.
    private func alsoWorksForHint(_ account: ServiceAccount) -> some View {
        let otherLayerNames = account.provider.capabilities.compactMap { capability -> String? in
            switch capability {
            case .languageModel: return String(
                localized: "a model",
                comment: "Settings › Providers and keys: a list item: what a new key is ready for."
            )
            case .speechToText: return String(
                localized: "speech recognition",
                comment: "Settings › Providers and keys: a list item: what a new key is ready for."
            )
            case .textToSpeech: return String(
                localized: "a voice",
                comment: "Settings › Providers and keys: a list item: what a new key is ready for."
            )
            case .webSearch: return nil
            }
        }
        return HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .foregroundColor(DS.Colors.textTertiary)
            Text("Your \(account.kind.displayName) key is ready for \(otherLayerNames.joined(separator: ", ")). Its tiles under Models say “key saved”.")
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Set up in Models") { companionManager.showMainWindow(section: .settings(.models)) }
                .controlSize(.small)
                .pointerCursor()
            Button(action: { justAddedAccountIdentifier = nil }) {
                Image(systemName: "xmark").foregroundColor(DS.Colors.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
            .pointerCursor()
        }
        .padding(.horizontal, 10)
    }

    // MARK: Editor

    /// The caption under "Replace the key" while a saved key is edited: its ending ("…a1b2", from
    /// `ServiceAccountStore.keyEnding(for:)`, as the list shows it), never more of the key.
    static func savedKeyCaption(savedKeyEnding: String) -> String {
        String(
            localized: "\(savedKeyEnding) saved · paste a new one to replace it",
            comment: "Settings › Providers and keys: caption under Replace the key; starts with the saved key's ending."
        )
    }

    private func accountEditor(account: ServiceAccount?, kind: ServiceAccountKind) -> some View {
        let isAdding = account == nil
        let trimmedKeyInput = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let kindName = kind.displayName
        let capabilitiesSummary = kind.provider.capabilitiesSummary
        let keyFieldLabel = isAdding
            ? String(localized: "Key", comment: "Settings › Providers and keys: label of the key field when adding a key.")
            : String(localized: "Replace the key", comment: "Settings › Providers and keys: label of the key field when editing a key.")
        return ModelProviderEditorPanel(
            title: isAdding
                ? String(
                    localized: "Add a \(kindName) key",
                    comment: "Settings › Providers and keys: title of the editor adding a key of a service."
                )
                : String(localized: "\(kindName) key", comment: "Settings › Providers and keys: title of the editor of a service's key."),
            explanation: kind.provider.capabilities.isEmpty
                ? nil
                : String(
                    localized: "Used for \(capabilitiesSummary). Every \(kindName) setup takes its key from here.",
                    comment: "Settings › Providers and keys: key editor: what the service's key is used for."
                ),
            apiKeyPageURL: kind.provider.keyPageURL,
            primaryTitle: isAdding
                ? String(localized: "Save key", comment: "Settings › Providers and keys: key editor button that saves a new key.")
                : String(localized: "Done", comment: "Settings › Providers and keys: key editor button that closes the editor."),
            onPrimary: { finishEditing(account: account, kind: kind) },
            onCancel: { cancelEditing() }
        ) {
            VStack(alignment: .leading, spacing: 10) {
                DSLabelledField(
                    label: String(localized: "Name", comment: "Settings › Providers and keys: label of the key's name field.")
                ) {
                    TextField("Name", text: $nameInput, prompt: DS.noFieldPrompt)
                        .dsFieldExample(kind.displayName, isShown: nameInput.isEmpty)
                        .dsFieldChrome()
                }
                DSLabelledField(label: keyFieldLabel) {
                    SecureField(keyFieldLabel, text: $keyInput, prompt: DS.noFieldPrompt)
                        .dsFieldChrome()
                }
                if let account {
                    // The field is empty, so say which key is kept: its ending, as the list shows it.
                    Text(Self.savedKeyCaption(savedKeyEnding: serviceAccountStore.keyEnding(for: account)))
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if ServiceAccountKeyCheck.canCheck(kind) {
                    HStack(spacing: 8) {
                        let keyToCheck = trimmedKeyInput.isEmpty ? account.flatMap(serviceAccountStore.key(for:)) : trimmedKeyInput
                        Button(
                            isCheckingKey
                                ? String(localized: "Checking…", comment: "Settings › Providers and keys: Check key button while checking.")
                                : String(
                                    localized: "Check key",
                                    comment: "Settings › Providers and keys: button that checks the key with its service."
                                )
                        ) {
                            guard let keyToCheck else { return }
                            isCheckingKey = true
                            keyCheckMessage = nil
                            Task { @MainActor in
                                keyCheckMessage = await ServiceAccountKeyCheck.check(kind: kind, key: keyToCheck)
                                isCheckingKey = false
                            }
                        }
                        .disabled(isCheckingKey || keyToCheck == nil)
                        .pointerCursor(isEnabled: !isCheckingKey && keyToCheck != nil)
                        if let keyCheckMessage {
                            Text(keyCheckMessage)
                                .font(DS.Typography.interface(size: 11))
                                .foregroundColor(DS.Colors.textTertiary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if let account {
                    let accountUsages = usages(of: account)
                    let accountUsageList = accountUsages.joined(separator: ", ")
                    Text(
                        accountUsages.isEmpty
                            ? String(
                                localized: "Nothing uses this key yet.",
                                comment: "Settings › Providers and keys: key editor: nothing uses the key."
                            )
                            : String(
                                localized: "Used by \(accountUsageList).",
                                comment: "Settings › Providers and keys: key editor: what uses the key."
                            )
                    )
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func startAdding(_ kind: ServiceAccountKind) {
        isShowingAddPicker = false
        editingAccountIdentifier = nil
        kindBeingAdded = kind
        nameInput = ServiceAccountResolver.newAccountName(for: kind, existingAccounts: serviceAccountStore.accounts)
        keyInput = ""
        keyCheckMessage = nil
        keychainErrorMessage = nil
    }

    private func startEditing(_ account: ServiceAccount) {
        kindBeingAdded = nil
        editingAccountIdentifier = account.id
        nameInput = account.name
        keyInput = ""
        keyCheckMessage = nil
        keychainErrorMessage = nil
    }

    private func cancelEditing() {
        kindBeingAdded = nil
        editingAccountIdentifier = nil
        keyInput = ""
        keyCheckMessage = nil
        keychainErrorMessage = nil
    }

    private func finishEditing(account: ServiceAccount?, kind: ServiceAccountKind) {
        let trimmedKeyInput = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let account {
            // The key goes first: if the Keychain refuses it, nothing changes
            // and the editor stays open with what the user typed.
            if !trimmedKeyInput.isEmpty {
                do {
                    try serviceAccountStore.replaceKey(ofAccountWithIdentifier: account.id, with: trimmedKeyInput)
                } catch {
                    keychainErrorMessage = error.localizedDescription
                    keychainErrorAccountIdentifier = account.id
                    return
                }
            }
            serviceAccountStore.rename(accountWithIdentifier: account.id, to: nameInput)
        } else {
            guard !trimmedKeyInput.isEmpty else { return }
            let savedAccount: ServiceAccount
            do {
                savedAccount = try serviceAccountStore.addAccount(kind: kind, key: trimmedKeyInput, name: nameInput)
            } catch {
                keychainErrorMessage = error.localizedDescription
                keychainErrorAccountIdentifier = nil
                return
            }
            justAddedAccountIdentifier = savedAccount.provider.capabilities.count > 1 ? savedAccount.id : nil
        }
        if kind.provider == .elevenLabs {
            // A new key may see other voices.
            ElevenLabsVoiceDirectory.shared.forgetAccountVoices()
        }
        cancelEditing()
    }

    // MARK: Removing

    private func removalMessage(for account: ServiceAccount) -> String {
        let accountUsages = usages(of: account)
        let otherAccountOfService = serviceAccountStore.accounts(of: account.kind).contains { $0.id != account.id }
        guard !accountUsages.isEmpty else {
            return String(
                localized: "It's deleted from your Keychain.",
                comment: "Settings › Providers and keys: message of Remove key when nothing uses it."
            )
        }
        let accountUsageList = accountUsages.joined(separator: ", ")
        let kindName = account.kind.displayName
        if otherAccountOfService {
            return String(
                localized: "It's deleted from your Keychain. \(accountUsageList) will use your other \(kindName) key.",
                comment: "Settings › Providers and keys: message of Remove key when another key of the service is left."
            )
        }
        return String(
            localized: "It's deleted from your Keychain. \(accountUsageList) will need a key. If speech recognition or the voice used it, it goes back to Apple's, unless its endpoint is on this Mac or your network, which works without a key.",
            comment: "Settings › Providers and keys: message of Remove key when no other key of the service is left."
        )
    }

    private func remove(_ account: ServiceAccount) {
        do {
            try serviceAccountStore.removeAccount(withIdentifier: account.id)
        } catch {
            keychainErrorMessage = error.localizedDescription
            keychainErrorAccountIdentifier = account.id
            return
        }
        keychainErrorMessage = nil
        if editingAccountIdentifier == account.id { cancelEditing() }
        if account.provider == .elevenLabs {
            ElevenLabsVoiceDirectory.shared.forgetAccountVoices()
        }
        // Speech recognition or a voice that just lost its key goes back to Apple's.
        if let fallbackTranscriptionChoice = ServiceAccountRemovalFallback.transcriptionChoice(
            activeChoice: companionManager.transcriptionProviderChoice,
            serviceAccountStore: serviceAccountStore
        ) {
            companionManager.setTranscriptionProviderChoice(fallbackTranscriptionChoice)
        }
        if let fallbackSpeechOutputMode = ServiceAccountRemovalFallback.speechOutputMode(
            activeMode: companionManager.speechOutputMode,
            serviceAccountStore: serviceAccountStore
        ) {
            companionManager.setSpeechOutputMode(fallbackSpeechOutputMode)
        }
    }
}
