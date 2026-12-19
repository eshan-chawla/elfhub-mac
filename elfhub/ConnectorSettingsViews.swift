//
//  ConnectorSettingsViews.swift
//  elfhub
//
//  Settings › Tools and capabilities › Connectors: add a remote connector
//  server (name, address, optional token) or a command on this Mac (name,
//  command, environment variables, a secret one kept in the Keychain), see
//  the tools it lists with their descriptions as plain text, refresh the
//  list, remove the server. Adding lists the tools first and shows them
//  right away, so the user reads what Elfs will be offered before any
//  call; a command is shown exactly as it will run, before listing and
//  again on the add card.
//

import SwiftUI

/// What the add form adds: a server at an address, or a command on this Mac.
enum ConnectorAddFormKind: Hashable {
    case address
    case command
}

struct ConnectorSettingsSection: View {
    @ObservedObject var connectorServices: ConnectorServices
    @ObservedObject private var connectorStore: ConnectorStore

    @State private var newServerName = ""
    @State private var newServerAddress = ""
    @State private var newServerToken = ""
    @State private var isAdding = false
    @State private var addProblemText: String?
    /// The server listed but not added yet: its tools are shown, and only Add keeps it.
    @State private var pendingPreview: ConnectorServerPreview?
    @State private var expandedServerIdentifiers: Set<UUID> = []
    @State private var newServerKind = ConnectorAddFormKind.address
    @State private var newCommandText = ""
    @State private var newEnvironmentVariables: [ConnectorLocalEnvironmentVariableDraft] = []
    /// The PATH a new command gets, read once from the user's login shell when they chose a command.
    @State private var newCommandSearchPath: String?
    /// The new command's id, so its folder shown before listing is the one it gets.
    @State private var newCommandServerIdentifier = UUID()
    /// The address answered "needs sign-in": the form offers "Sign in with your browser".
    @State private var offersBrowserSignIn = false
    @State private var isSigningIn = false
    @State private var pastedClientIdentifier = ""
    @State private var pastedClientSecret = ""
    /// The service doesn't send its issuer back: the form offers "I trust this sign-in page" (unticked).
    @State private var offersSignInPageTrust = false
    @State private var trustsSignInPage = false
    static let pastedClientInfo = String(
        localized: "elfhub registers itself with services that allow it. Some don't: then create an app (an OAuth client) in the service's developer settings with the redirect URI http://127.0.0.1:47819/callback, and paste its client ID here (and its client secret, if it gave one; kept only in your Keychain). A pasted client ID stays tied to the sign-in service it first worked with: if that moves, paste it again. A service that doesn't say which sign-in sent your browser back is refused unless you tick “I trust this sign-in page”. Sign-in tokens are kept only in your Keychain and sent only to this connector's address.",
        comment: "Settings › Connectors: info about pasting an OAuth client ID."
    )

    static let connectorsInfo = String(
        localized: "A connector is a server that gives Elfs extra tools (it speaks the Model Context Protocol). elfhub only lists a connector's tools and calls them: Elfs whose own Connectors switch is on (the main Elf to begin with; side Elfs and imported Elfs start with it off) see each tool, and every call shows you its exact arguments and runs only if you allow it, until you choose Always allow for that tool. After an Elf read a page, a file or a connector's answer in that chat, it asks again. A token is kept only in your Keychain. Addresses must start with https (http only for a server on this Mac). A command on this Mac runs with your access: it's shown exactly as it will run, starts only while an Elf that uses it is working, stops when that Elf's turn or task ends (or when you press Stop, or quit elfhub), and gets a clean environment (a PATH, your home folder, a language and the variables you give it, a secret one's value kept in your Keychain), never elfhub's own keys. It runs in an empty folder of its own. A command changed outside elfhub is turned off. A package runner such as npx or uvx downloads its package each time it starts unless you pin a version, so its tools are listed again when an Elf first uses it and any that changed are refused until you press Refresh. Only a cleaned end of its error output (no secrets, tokens or personal numbers) is ever shown. A server that asks you to sign in opens its sign-in page in your browser; its tokens are kept only in your Keychain, renewed when they expire and deleted when you sign out or remove it.",
        comment: "Settings › Connectors: info about what connectors are and how they run."
    )

    init(connectorServices: ConnectorServices) {
        self.connectorServices = connectorServices
        _connectorStore = ObservedObject(wrappedValue: connectorServices.store)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            HStack(spacing: DS.Spacing.sm) {
                Text("Elfs ask before every call to a connector's tool.")
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                SettingsInfoButton(explanation: Self.connectorsInfo)
            }
            if let loadProblem = connectorStore.loadProblem {
                VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                    Text(loadProblem)
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.destructiveText)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: DS.Spacing.sm) {
                        Button("Read again") { connectorStore.readAgain() }
                            .dsSecondaryButtonStyle(size: .small)
                            .pointerCursor()
                        Button("Start over") { Task { await connectorServices.startOver() } }
                            .dsSecondaryButtonStyle(size: .small)
                            .pointerCursor()
                    }
                }
            }
            if let startOverNote = connectorStore.startOverNote {
                Text(startOverNote)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(connectorStore.servers) { server in
                ConnectorServerRow(
                    server: server,
                    isExpanded: expandedServerIdentifiers.contains(server.id),
                    onToggleExpanded: { toggleExpanded(server.id) },
                    connectorServices: connectorServices
                )
                SettingsRowDivider()
            }
            addServerForm
        }
    }

    private var addServerForm: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Picker("Kind", selection: $newServerKind) {
                Text("Address").tag(ConnectorAddFormKind.address)
                Text("Command on this Mac").tag(ConnectorAddFormKind.command)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(pendingPreview != nil)
            .pointerCursor()
            DSLabelledField(label: String(localized: "Name", comment: "Settings › Connectors: add form name field label.")) {
                TextField("Name", text: $newServerName, prompt: DS.noFieldPrompt)
                    .dsFieldExample(String(
                        localized: "Weather",
                        comment: "Example connector name in the name field."
                    ), isShown: newServerName.isEmpty)
                    .dsFieldChrome()
            }
            if newServerKind == .address {
                DSLabelledField(label: String(localized: "Address", comment: "Settings › Connectors: add form address field label.")) {
                    TextField("Address", text: $newServerAddress, prompt: DS.noFieldPrompt)
                        .dsFieldExample("https://example.com/mcp", isShown: newServerAddress.isEmpty)
                        .dsFieldChrome()
                }
                DSLabelledField(label: String(localized: "Token (optional)", comment: "Settings › Connectors: add form token field label.")) {
                    SecureField("Token", text: $newServerToken, prompt: DS.noFieldPrompt)
                        .dsFieldChrome()
                }
            } else {
                localCommandFields
            }
            if let pendingPreview {
                ConnectorPreviewCard(
                    preview: pendingPreview,
                    onAdd: { addPreviewedServer(pendingPreview) },
                    onCancel: {
                        connectorServices.discard(pendingPreview)
                        let cancelledPreview = pendingPreview
                        Task { await connectorServices.discardSignIn(of: cancelledPreview) }
                        self.pendingPreview = nil
                    }
                )
            }
            HStack(spacing: DS.Spacing.sm) {
                Button(listButtonTitle, action: listServerTools)
                    .dsSecondaryButtonStyle(size: .small)
                    .disabled(isAdding || pendingPreview != nil || newServerName.trimmingCharacters(in: .whitespaces).isEmpty
                        || !hasWhatTheKindNeeds)
                    .pointerCursor()
                if let addProblemText {
                    Text(addProblemText)
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.destructiveText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if offersBrowserSignIn && newServerKind == .address && pendingPreview == nil {
                browserSignInFields
            }
        }
    }

    /// Shown after the address asked for a sign-in: the browser sign-in, with a client ID only when the service needs one.
    private var browserSignInFields: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            HStack(spacing: DS.Spacing.sm) {
                Text("This server asks you to sign in. A client ID is only for some services.")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textSecondary)
                SettingsInfoButton(explanation: Self.pastedClientInfo)
            }
            HStack(spacing: DS.Spacing.sm) {
                TextField("Client ID", text: $pastedClientIdentifier, prompt: DS.noFieldPrompt)
                    .dsFieldExample("elfhub-desktop", isShown: pastedClientIdentifier.isEmpty)
                    .dsFieldChrome()
                SecureField("Client secret", text: $pastedClientSecret, prompt: DS.noFieldPrompt)
                    .dsFieldChrome()
            }
            if offersSignInPageTrust {
                Toggle("I trust this sign-in page", isOn: $trustsSignInPage)
                    .toggleStyle(.checkbox)
                    .pointerCursor()
            }
            Button(
                isSigningIn
                    ? String(localized: "Waiting for your browser…", comment: "Connector sign-in button while the browser sign-in runs.")
                    : String(localized: "Sign in with your browser", comment: "Connector sign-in button."),
                action: signInFromAddForm
            )
                .dsSecondaryButtonStyle(size: .small)
                .disabled(isSigningIn || newServerName.trimmingCharacters(in: .whitespaces).isEmpty)
                .pointerCursor()
        }
    }

    private func signInFromAddForm() {
        isSigningIn = true
        addProblemText = nil
        Task {
            defer { isSigningIn = false }
            do {
                pendingPreview = try await connectorServices.previewServerSigningIn(
                    name: newServerName, address: newServerAddress,
                    pastedClientIdentifier: pastedClientIdentifier, pastedClientSecret: pastedClientSecret, trustsSignInPage: trustsSignInPage
                )
                offersBrowserSignIn = false
            } catch let signInError as ConnectorSignInError {
                if case .issuerNotSentBack = signInError { offersSignInPageTrust = true }
                addProblemText = String(
                    localized: "Not signed in: \(signInError.localizedDescription)",
                    comment: "Connector sign-in failure; the argument is why."
                )
            } catch let failure as ElfToolFailure {
                addProblemText = String(localized: "Not signed in: \(failure.reason)", comment: "Connector sign-in failure; the argument is why.")
            } catch {
                addProblemText = String(
                    localized: "Not signed in: \(error.localizedDescription)",
                    comment: "Connector sign-in failure; the argument is why."
                )
            }
        }
    }

    /// A package runner may download its package first (up to two minutes), so its wait says so.
    private var listButtonTitle: String {
        guard isAdding else { return String(localized: "List its tools", comment: "Settings › Connectors: add form button.") }
        if newServerKind == .command, let commandDraft = try? newCommandDraftResult?.get(), commandDraft.command.fetchesCodeAtRunTime {
            return String(localized: "Downloading…", comment: "Connector add button while a package runner downloads.")
        }
        return String(localized: "Listing tools…", comment: "Connector add button while listing the server's tools.")
    }

    private var hasWhatTheKindNeeds: Bool {
        switch newServerKind {
        case .address:
            return !newServerAddress.trimmingCharacters(in: .whitespaces).isEmpty
        case .command:
            return (try? newCommandDraftResult?.get()) != nil
        }
    }

    /// The command as it will run, or why it can't; nil until the PATH was read or a command typed.
    private var newCommandDraftResult: Result<ConnectorLocalCommandDraft, ElfToolFailure>? {
        guard let newCommandSearchPath, !newCommandText.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return ConnectorLocalCommandDraft.make(
            serverIdentifier: newCommandServerIdentifier,
            commandText: newCommandText,
            searchPath: newCommandSearchPath,
            environmentVariables: newEnvironmentVariables,
            workingFoldersRootURL: connectorServices.localWorkingFoldersRootURL
        )
    }

    private var localCommandFields: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            DSLabelledField(label: String(localized: "Command", comment: "Settings › Connectors: add form command field label.")) {
                TextField("Command", text: $newCommandText, prompt: DS.noFieldPrompt)
                    .dsFieldExample("npx -y @modelcontextprotocol/server-everything", isShown: newCommandText.isEmpty)
                    .dsFieldChrome()
            }
            ForEach($newEnvironmentVariables) { $environmentVariable in
                HStack(spacing: DS.Spacing.sm) {
                    TextField("Variable", text: $environmentVariable.name, prompt: DS.noFieldPrompt)
                        .dsFieldExample("API_REGION", isShown: environmentVariable.name.isEmpty)
                        .dsFieldChrome()
                    if environmentVariable.isSecret {
                        SecureField("Value", text: $environmentVariable.value, prompt: DS.noFieldPrompt)
                            .dsFieldChrome()
                    } else {
                        TextField("Value", text: $environmentVariable.value, prompt: DS.noFieldPrompt)
                            .dsFieldExample("eu", isShown: environmentVariable.value.isEmpty)
                            .dsFieldChrome()
                    }
                    Toggle("Secret", isOn: $environmentVariable.isSecret)
                        .toggleStyle(.checkbox)
                        .pointerCursor()
                    Button("Remove") {
                        let removedVariableIdentifier = environmentVariable.id
                        newEnvironmentVariables.removeAll { $0.id == removedVariableIdentifier }
                    }
                    .dsSecondaryButtonStyle(size: .small)
                    .pointerCursor()
                }
            }
            Button("Add a variable") {
                newEnvironmentVariables.append(ConnectorLocalEnvironmentVariableDraft(name: "", value: "", isSecret: false))
            }
            .dsSecondaryButtonStyle(size: .small)
            .pointerCursor()
            if newCommandSearchPath == nil {
                Text("Reading your PATH…")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
            } else if let newCommandDraftResult {
                switch newCommandDraftResult {
                case let .success(commandDraft):
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Runs exactly as shown:")
                            .font(DS.Typography.interface(size: 11))
                            .foregroundColor(DS.Colors.textSecondary)
                        ConnectorLocalCommandSummaryView(command: commandDraft.command, workingFolderPath: commandDraft.workingFolderURL.path)
                    }
                case let .failure(problem):
                    Text(verbatim: String(
                        localized: "Can't run: \(problem.reason)",
                        comment: "Connector command that can't run; the argument is why."
                    ))
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.destructiveText)
                }
            }
        }
        .task(id: newServerKind) {
            // The login shell's PATH is read once, when the user chooses a command, and shown with it.
            guard newServerKind == .command, newCommandSearchPath == nil else { return }
            newCommandSearchPath = await connectorServices.searchPathForNewCommand()
        }
    }

    private func toggleExpanded(_ serverIdentifier: UUID) {
        if expandedServerIdentifiers.contains(serverIdentifier) {
            expandedServerIdentifiers.remove(serverIdentifier)
        } else {
            expandedServerIdentifiers.insert(serverIdentifier)
        }
    }

    /// Lists the server's tools for the add card; nothing is added until the user reads them and presses Add.
    private func listServerTools() {
        isAdding = true
        addProblemText = nil
        Task {
            defer { isAdding = false }
            do {
                if newServerKind == .command {
                    guard let commandDraft = try newCommandDraftResult?.get() else { return }
                    pendingPreview = try await connectorServices.previewLocalServer(name: newServerName, draft: commandDraft)
                    return
                }
                offersBrowserSignIn = false
                pendingPreview = try await connectorServices.previewServer(name: newServerName, address: newServerAddress, token: newServerToken)
            } catch ConnectorError.needsSignIn {
                offersBrowserSignIn = true
                addProblemText = String(
                    localized: "Not added yet: it asks you to sign in.",
                    comment: "Connector add form: the server needs a sign-in."
                )
            } catch let failure as ElfToolFailure {
                addProblemText = String(localized: "Not added: \(failure.reason)", comment: "Connector add failure; the argument is why.")
            } catch {
                addProblemText = String(localized: "Not added: \(error.localizedDescription)", comment: "Connector add failure; the argument is why.")
            }
        }
    }

    private func addPreviewedServer(_ preview: ConnectorServerPreview) {
        do {
            let addedServer = try connectorServices.add(preview)
            expandedServerIdentifiers.insert(addedServer.id)
            pendingPreview = nil
            newServerName = ""
            newServerAddress = ""
            newServerToken = ""
            newCommandText = ""
            newEnvironmentVariables = []
            newCommandServerIdentifier = UUID()
            pastedClientIdentifier = ""
            pastedClientSecret = ""
            offersSignInPageTrust = false
            trustsSignInPage = false
        } catch let failure as ElfToolFailure {
            addProblemText = String(localized: "Not added: \(failure.reason)", comment: "Connector add failure; the argument is why.")
        } catch {
            addProblemText = String(localized: "Not added: \(error.localizedDescription)", comment: "Connector add failure; the argument is why.")
        }
    }
}

/// The add card: the tools a server lists, with their descriptions as plain text, before the user presses Add.
private struct ConnectorPreviewCard: View {
    let preview: ConnectorServerPreview
    let onAdd: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            if let localCommandDraft = preview.localCommandDraft {
                Text(verbatim: String(localized: "\(preview.name) · this Mac", comment: "Connector preview card title for a command on this Mac."))
                    .font(DS.Typography.interface(size: 13))
                Text("It runs on your Mac with your access.")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textSecondary)
                if let unpinnedDownloadWarning = localCommandDraft.command.unpinnedDownloadWarning {
                    Text(verbatim: unpinnedDownloadWarning)
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.destructiveText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ConnectorLocalCommandSummaryView(command: localCommandDraft.command, workingFolderPath: localCommandDraft.workingFolderURL.path)
            } else {
                Text(verbatim: "\(preview.name) · \(URL(string: preview.address)?.host ?? preview.address)")
                    .font(DS.Typography.interface(size: 13))
            }
            Text("Elfs will be offered these tools; every call asks you first.")
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textSecondary)
            ConnectorToolListView(listing: preview.listing, toolsChangedSinceAllowed: [])
            HStack(spacing: DS.Spacing.sm) {
                Button("Add", action: onAdd)
                    .dsSecondaryButtonStyle(size: .small)
                    .pointerCursor()
                Button("Cancel", action: onCancel)
                    .dsSecondaryButtonStyle(size: .small)
                    .pointerCursor()
            }
        }
        .padding(DS.Spacing.sm)
        .overlay(RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous).strokeBorder(DS.Colors.borderSubtle, lineWidth: 1))
    }
}

/// A command exactly as it runs: the executable's path and each argument quoted, its variables (a secret one's
/// value never shown), its PATH and the folder it runs in.
private struct ConnectorLocalCommandSummaryView: View {
    let command: ConnectorLocalCommand
    let workingFolderPath: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: command.displayText)
                .font(DS.Typography.mono(size: 11))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let interpreterText = command.interpreterText {
                Text(verbatim: String(localized: "Interpreter: \(interpreterText)", comment: "Connector command summary: the script's interpreter."))
                    .font(DS.Typography.mono(size: 11))
                    .foregroundColor(DS.Colors.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(command.environmentDisplayLines.enumerated()), id: \.offset) { _, environmentLine in
                Text(verbatim: environmentLine)
                    .font(DS.Typography.mono(size: 11))
                    .foregroundColor(DS.Colors.textSecondary)
            }
            Text(verbatim: "PATH=" + command.searchPath)
                .font(DS.Typography.mono(size: 11))
                .foregroundColor(DS.Colors.textTertiary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: String(localized: "Runs in \(workingFolderPath)", comment: "Connector command summary: the folder it runs in."))
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textTertiary)
                .textSelection(.enabled)
        }
    }
}

/// A listing's tools and descriptions as plain text (never rendered as Markdown or links), and what was left out.
private struct ConnectorToolListView: View {
    let listing: ConnectorToolListing
    let toolsChangedSinceAllowed: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            ForEach(listing.tools) { tool in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: tool.originalName)
                        .font(DS.Typography.interface(size: 12))
                    if toolsChangedSinceAllowed.contains(tool.originalName) {
                        Text("Changed since you allowed it")
                            .font(DS.Typography.interface(size: 11))
                            .foregroundColor(DS.Colors.destructiveText)
                    }
                    if !tool.description.isEmpty {
                        Text(verbatim: tool.description)
                            .font(DS.Typography.interface(size: 11))
                            .foregroundColor(DS.Colors.textSecondary)
                            .textSelection(.enabled)
                    }
                }
            }
            if listing.wasCutShort {
                Text("It lists more tools; Elfs see the first \(ConnectorToolCatalog.maximumToolsPerServer).")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
            }
            ForEach(Array(listing.excludedTools.enumerated()), id: \.offset) { _, excludedTool in
                Text(verbatim: String(
                    localized: "Left out: \(excludedTool.name) — \(excludedTool.reason)",
                    comment: "Connector tool list: a tool left out; arguments are its name and why."
                ))
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
            }
        }
    }
}

private struct ConnectorServerRow: View {
    let server: ConnectorServer
    let isExpanded: Bool
    let onToggleExpanded: () -> Void
    let connectorServices: ConnectorServices

    @State private var isRefreshing = false
    @State private var refreshProblemText: String?
    @State private var isSigningIn = false
    /// The row's sign-in needs a (fresh) client ID: its fields are shown.
    @State private var offersClientFields = false
    @State private var pastedClientIdentifier = ""
    @State private var pastedClientSecret = ""
    /// The service doesn't send its issuer back: "I trust this sign-in page" is offered (unticked).
    @State private var offersSignInPageTrust = false
    @State private var trustsSignInPage = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            HStack(spacing: DS.Spacing.sm) {
                Button(action: onToggleExpanded) {
                    HStack(spacing: DS.Spacing.sm) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(DS.Typography.interface(size: 11))
                            .foregroundColor(DS.Colors.textTertiary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(server.name)
                                .font(DS.Typography.interface(size: 13))
                            Text(summaryText)
                                .font(DS.Typography.interface(size: 11))
                                .foregroundColor(server.needsSignIn || server.addressProblem != nil ? DS.Colors.destructiveText : DS.Colors.textSecondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .pointerCursor()
                Spacer()
                if server.needsLaunchReview {
                    // First the command is shown (the row opens), then it's saved again.
                    Button(
                        isExpanded
                            ? String(localized: "Save again", comment: "Connector row button that saves a reviewed command again.")
                            : String(localized: "Review and save again", comment: "Connector row button that opens a changed command for review."),
                        action: isExpanded ? saveReviewedLaunch : onToggleExpanded
                    )
                        .dsSecondaryButtonStyle(size: .small)
                        .pointerCursor()
                }
                if server.localCommand == nil && server.needsSignIn {
                    Button(
                        isSigningIn
                            ? String(localized: "Waiting for your browser…", comment: "Connector sign-in button while the browser sign-in runs.")
                            : String(localized: "Sign in with your browser", comment: "Connector sign-in button."),
                        action: signIn
                    )
                        .dsSecondaryButtonStyle(size: .small)
                        .disabled(isSigningIn)
                        .pointerCursor()
                } else if server.usesBrowserSignIn {
                    Button("Sign out") {
                        let signedOutServerIdentifier = server.id
                        Task { await connectorServices.signOut(serverIdentifier: signedOutServerIdentifier) }
                    }
                    .dsSecondaryButtonStyle(size: .small)
                    .pointerCursor()
                }
                Button(
                    isRefreshing
                        ? String(localized: "Refreshing…", comment: "Connector row Refresh button while refreshing.")
                        : String(localized: "Refresh", comment: "Connector row button that lists its tools again."),
                    action: refresh
                )
                    .dsSecondaryButtonStyle(size: .small)
                    .disabled(isRefreshing)
                    .pointerCursor()
                Button("Remove") {
                    let removedServerIdentifier = server.id
                    Task { await connectorServices.removeServer(serverIdentifier: removedServerIdentifier) }
                }
                    .dsSecondaryButtonStyle(size: .small)
                    .pointerCursor()
            }
            if let refreshProblemText {
                Text(refreshProblemText)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.destructiveText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if server.needsSignIn && (offersClientFields || offersSignInPageTrust) {
                signInChoices
            }
            if isExpanded {
                toolList
            }
        }
    }

    private var summaryText: String {
        if let addressProblem = server.addressProblem {
            return String(localized: "Turned off: \(addressProblem)", comment: "Connector row summary when its address is refused.")
        }
        let toolCountText = String(localized: "\(server.listing.tools.count) tools", comment: "Connector row summary: how many tools it lists.")
        if server.needsSignIn {
            return String(localized: "\(server.hostText) · needs sign-in", comment: "Connector row summary; the argument is its host.")
        }
        return "\(server.hostText) · \(toolCountText)"
    }

    private var toolList: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            if let localCommand = server.localCommand {
                ConnectorLocalCommandSummaryView(
                    command: localCommand,
                    workingFolderPath: ConnectorLocalCommandDraft.workingFolderURL(root: connectorServices.localWorkingFoldersRootURL, serverIdentifier: server.id).path
                )
            }
            ConnectorToolListView(listing: server.listing, toolsChangedSinceAllowed: server.toolsChangedSinceAllowed)
        }
        .padding(.leading, DS.Spacing.lg)
    }

    private func saveReviewedLaunch() {
        refreshProblemText = nil
        do {
            try connectorServices.saveReviewedLaunch(serverIdentifier: server.id)
        } catch {
            refreshProblemText = String(localized: "Not saved: \(error.localizedDescription)", comment: "Connector row: saving again failed.")
        }
    }

    /// A client ID to paste (the service needs one, or its sign-in moved) and the trust tick, once a sign-in asked.
    private var signInChoices: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            if offersClientFields {
                HStack(spacing: DS.Spacing.sm) {
                    TextField("Client ID", text: $pastedClientIdentifier, prompt: DS.noFieldPrompt)
                        .dsFieldExample("elfhub-desktop", isShown: pastedClientIdentifier.isEmpty)
                        .dsFieldChrome()
                    SecureField("Client secret", text: $pastedClientSecret, prompt: DS.noFieldPrompt)
                        .dsFieldChrome()
                    SettingsInfoButton(explanation: ConnectorSettingsSection.pastedClientInfo)
                }
            }
            if offersSignInPageTrust {
                Toggle("I trust this sign-in page", isOn: $trustsSignInPage)
                    .toggleStyle(.checkbox)
                    .pointerCursor()
            }
        }
        .padding(.leading, DS.Spacing.lg)
    }

    /// The row's sign-in uses the client ID kept from the add card, if the user pasted one there (or one pasted here).
    private func signIn() {
        isSigningIn = true
        refreshProblemText = nil
        Task {
            defer { isSigningIn = false }
            do {
                try await connectorServices.signIn(
                    serverIdentifier: server.id,
                    pastedClientIdentifier: offersClientFields ? pastedClientIdentifier : nil,
                    pastedClientSecret: offersClientFields ? pastedClientSecret : nil,
                    trustsSignInPage: trustsSignInPage
                )
                offersClientFields = false
                offersSignInPageTrust = false
                pastedClientIdentifier = ""
                pastedClientSecret = ""
            } catch let signInError as ConnectorSignInError {
                switch signInError {
                case .needsClientIdentifier, .pastedClientIssuerChanged: offersClientFields = true
                case .issuerNotSentBack: offersSignInPageTrust = true
                default: break
                }
                refreshProblemText = String(
                    localized: "Not signed in: \(signInError.localizedDescription)",
                    comment: "Connector sign-in failure; the argument is why."
                )
            } catch {
                refreshProblemText = String(
                    localized: "Not signed in: \(error.localizedDescription)",
                    comment: "Connector sign-in failure; the argument is why."
                )
            }
        }
    }

    private func refresh() {
        isRefreshing = true
        refreshProblemText = nil
        Task {
            defer { isRefreshing = false }
            do {
                try await connectorServices.refreshListing(ofServerIdentifier: server.id)
            } catch {
                refreshProblemText = String(localized: "Couldn't refresh: \(error.localizedDescription)", comment: "Connector row: refresh failed.")
            }
        }
    }
}
