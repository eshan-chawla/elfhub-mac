//
//  ConnectorSettingsViews.swift
//  elfhub
//
//  Settings › Tools and capabilities › Connectors: add a remote connector
//  server (name, address, optional token), see the tools it lists with
//  their descriptions as plain text, refresh the list, remove the server.
//  Adding lists the tools first and shows them right away, so the user
//  reads what Elfs will be offered before any call.
//

import SwiftUI

struct ConnectorSettingsSection: View {
    @ObservedObject var connectorServices: ConnectorServices
    @ObservedObject private var connectorStore: ConnectorStore

    @State private var newServerName = ""
    @State private var newServerAddress = ""
    @State private var newServerToken = ""
    @State private var isAdding = false
    @State private var addProblemText: String?
    @State private var expandedServerIdentifiers: Set<UUID> = []

    static let connectorsInfo = "A connector is a server that gives Elfs extra tools (it speaks the Model Context Protocol). elfhub only lists a connector's tools and calls them: Elfs whose own Connectors switch is on (every Elf you make; imported Elfs start with it off) see each tool, and every call shows you its exact arguments and runs only if you allow it, until you choose Always allow for that tool. After an Elf read a page, a file or a connector's answer in that chat, it asks again. A token is kept only in your Keychain. Addresses must start with https (http only for a server on this Mac)."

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
                        Button("Start over") { connectorStore.startOver() }
                            .dsSecondaryButtonStyle(size: .small)
                            .pointerCursor()
                    }
                }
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
            DSLabelledField(label: "Name") {
                TextField("Name", text: $newServerName, prompt: DS.fieldPrompt("Weather"))
                    .dsFieldChrome()
            }
            DSLabelledField(label: "Address") {
                TextField("Address", text: $newServerAddress, prompt: DS.fieldPrompt("https://example.com/mcp"))
                    .dsFieldChrome()
            }
            DSLabelledField(label: "Token (optional)") {
                SecureField("Token", text: $newServerToken, prompt: DS.fieldPrompt(nil))
                    .dsFieldChrome()
            }
            HStack(spacing: DS.Spacing.sm) {
                Button(isAdding ? "Adding…" : "Add connector", action: addServer)
                    .dsSecondaryButtonStyle(size: .small)
                    .disabled(isAdding || newServerName.trimmingCharacters(in: .whitespaces).isEmpty
                        || newServerAddress.trimmingCharacters(in: .whitespaces).isEmpty)
                    .pointerCursor()
                if let addProblemText {
                    Text(addProblemText)
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.destructiveText)
                }
            }
        }
    }

    private func toggleExpanded(_ serverIdentifier: UUID) {
        if expandedServerIdentifiers.contains(serverIdentifier) {
            expandedServerIdentifiers.remove(serverIdentifier)
        } else {
            expandedServerIdentifiers.insert(serverIdentifier)
        }
    }

    private func addServer() {
        isAdding = true
        addProblemText = nil
        Task {
            defer { isAdding = false }
            do {
                let addedServer = try await connectorServices.addServer(name: newServerName, address: newServerAddress, token: newServerToken)
                // The tools and their descriptions show at once: the user reads what Elfs will be offered.
                expandedServerIdentifiers.insert(addedServer.id)
                newServerName = ""
                newServerAddress = ""
                newServerToken = ""
            } catch let failure as ElfToolFailure {
                addProblemText = "Not added: " + failure.reason
            } catch {
                addProblemText = "Not added: " + error.localizedDescription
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
                Button(isRefreshing ? "Refreshing…" : "Refresh", action: refresh)
                    .dsSecondaryButtonStyle(size: .small)
                    .disabled(isRefreshing)
                    .pointerCursor()
                Button("Remove") { connectorServices.removeServer(serverIdentifier: server.id) }
                    .dsSecondaryButtonStyle(size: .small)
                    .pointerCursor()
            }
            if let refreshProblemText {
                Text(refreshProblemText)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.destructiveText)
            }
            if isExpanded {
                toolList
            }
        }
    }

    private var summaryText: String {
        if let addressProblem = server.addressProblem { return "Turned off: \(addressProblem)" }
        let toolCountText = server.listing.tools.count == 1 ? "1 tool" : "\(server.listing.tools.count) tools"
        if server.needsSignIn { return "\(server.hostText) · needs sign-in" }
        return "\(server.hostText) · \(toolCountText)"
    }

    /// The tools and their descriptions as plain text (never rendered as Markdown or links).
    private var toolList: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            ForEach(server.listing.tools) { tool in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: tool.originalName)
                        .font(DS.Typography.interface(size: 12))
                    if server.toolsChangedSinceAllowed.contains(tool.originalName) {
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
            if server.listing.wasCutShort {
                Text("It lists more tools; Elfs see the first \(ConnectorToolCatalog.maximumToolsPerServer).")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
            }
            ForEach(Array(server.listing.excludedTools.enumerated()), id: \.offset) { _, excludedTool in
                Text(verbatim: "Left out: \(excludedTool.name) — \(excludedTool.reason)")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
            }
        }
        .padding(.leading, DS.Spacing.lg)
    }

    private func refresh() {
        isRefreshing = true
        refreshProblemText = nil
        Task {
            defer { isRefreshing = false }
            do {
                try await connectorServices.refreshListing(ofServerIdentifier: server.id)
            } catch {
                refreshProblemText = "Couldn't refresh: " + error.localizedDescription
            }
        }
    }
}
