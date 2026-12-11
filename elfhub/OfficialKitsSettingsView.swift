//
//  OfficialKitsSettingsView.swift
//  elfhub
//
//  Settings › Kits › Official kits: elfhub's registry on GitHub
//  (KitRegistry). GitHub is asked nothing until the user presses Browse.
//  Then each kit shows Add, Update or Added. Adding downloads its .kit,
//  checks it against the maintainer's signature, and adds it through
//  CompanionManager.installOfficialKit. The section also says how to
//  publish a kit: Publish… in the kit's menu under Your kits.
//

import SwiftUI

/// What the section says about a registry kit, apart from the view.
enum OfficialKitsText {
    /// The row's button: Add, Update, or none once it's added.
    static func actionTitle(for entryStatus: KitRegistryEntryStatus) -> String? {
        switch entryStatus {
        case .notAdded: return "Add"
        case .updateAvailable: return "Update"
        case .added: return nil
        }
    }

    /// "version 1.2 · you have 1.1 · 3 commands"
    static func detailLine(registryEntry: KitRegistryEntry, entryStatus: KitRegistryEntryStatus) -> String {
        var detailParts = ["version \(registryEntry.version)"]
        switch entryStatus {
        case .notAdded:
            break
        case let .added(localSlug):
            detailParts.append(localSlug == registryEntry.slug ? "added" : "added as \(localSlug)")
        case let .updateAvailable(_, addedVersion):
            detailParts.append("you have \(addedVersion)")
        }
        let commandCount = registryEntry.commands.count
        detailParts.append("\(commandCount) command\(commandCount == 1 ? "" : "s")")
        return detailParts.joined(separator: " · ")
    }

    static func addedMessage(registryEntry: KitRegistryEntry, wasUpdate: Bool) -> String {
        wasUpdate
            ? "Updated \(registryEntry.name) to version \(registryEntry.version)."
            : "Added \(registryEntry.name). Your Elfs can use it now."
    }
}

struct OfficialKitsSection: View {
    @ObservedObject var companionManager: CompanionManager
    /// Nil until Browse is pressed.
    @State private var registryEntries: [KitRegistryEntry]?
    @State private var entryStatuses: [String: KitRegistryEntryStatus] = [:]
    @State private var isBrowsing = false
    @State private var busyEntrySlugs: Set<String> = []
    @State private var statusMessage: String?

    private var registryClient: KitRegistryClient? {
        guard let kitRegistryClient = companionManager.kitRegistryClient, kitRegistryClient.isSetUp else { return nil }
        return kitRegistryClient
    }

    var body: some View {
        SettingsSection(
            title: "Official kits",
            caption: "Kits from elfhub's registry on GitHub, reviewed and signed by elfhub's maintainer. They run without the check other kits get, and Elfs leave them as signed. elfhub asks GitHub only when you press Browse, Add or Update.",
            trailingAccessory: AnyView(browseButton)
        ) {
            if registryClient == nil {
                sectionNote("This build of elfhub can't add official kits: it has no key to check their signatures.")
            } else if let registryEntries {
                if registryEntries.isEmpty {
                    sectionNote("No official kits yet.")
                }
                ForEach(Array(registryEntries.enumerated()), id: \.element.slug) { entryIndex, registryEntry in
                    if entryIndex > 0 { SettingsRowDivider() }
                    OfficialKitRow(
                        registryEntry: registryEntry,
                        entryStatus: entryStatuses[registryEntry.slug] ?? .notAdded,
                        isBusy: busyEntrySlugs.contains(registryEntry.slug),
                        onAdd: { add(registryEntry) }
                    )
                }
            } else {
                sectionNote("Press Browse to see them, or to check the ones you have for updates.")
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }

            sectionNote("To share one of your kits, choose Publish… in its menu above. elfhub saves it as a .kit and opens the registry's upload page on GitHub, where you propose it. It's listed here once elfhub's maintainer has reviewed and signed it.")
                .padding(.top, 8)
        }
        .onChange(of: companionManager.kitLibraryRevision) { _, _ in refreshStatuses() }
    }

    private var browseButton: some View {
        Button(isBrowsing ? "Browsing…" : (registryEntries == nil ? "Browse" : "Check again")) { browse() }
            .disabled(isBrowsing || registryClient == nil)
            .help("Read the list of official kits from GitHub")
            .pointerCursor(isEnabled: !isBrowsing && registryClient != nil)
    }

    private func sectionNote(_ noteText: String) -> some View {
        Text(noteText)
            .font(DS.Typography.interface(size: 12))
            .foregroundColor(DS.Colors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
    }

    private func browse() {
        guard let registryClient, !isBrowsing else { return }
        isBrowsing = true
        statusMessage = nil
        Task { @MainActor in
            do {
                registryEntries = try await registryClient.fetchIndex()
                refreshStatuses()
            } catch {
                statusMessage = error.localizedDescription
            }
            isBrowsing = false
        }
    }

    private func refreshStatuses() {
        guard let registryEntries else { return }
        var refreshedStatuses: [String: KitRegistryEntryStatus] = [:]
        for registryEntry in registryEntries {
            refreshedStatuses[registryEntry.slug] = KitOfficialInstaller.status(of: registryEntry, library: companionManager.kitLibrary)
        }
        entryStatuses = refreshedStatuses
    }

    private func add(_ registryEntry: KitRegistryEntry) {
        guard let registryClient, !busyEntrySlugs.contains(registryEntry.slug) else { return }
        let wasUpdate: Bool
        if case .updateAvailable = entryStatuses[registryEntry.slug] { wasUpdate = true } else { wasUpdate = false }
        busyEntrySlugs.insert(registryEntry.slug)
        statusMessage = nil
        Task { @MainActor in
            do {
                let verifiedPackage = try await registryClient.downloadVerifiedPackage(for: registryEntry)
                try companionManager.installOfficialKit(verifiedPackage)
                statusMessage = OfficialKitsText.addedMessage(registryEntry: registryEntry, wasUpdate: wasUpdate)
            } catch {
                statusMessage = "\(registryEntry.name): \(error.localizedDescription)"
            }
            busyEntrySlugs.remove(registryEntry.slug)
            refreshStatuses()
        }
    }
}

/// One registry kit: its name, what it does, its version and commands, and
/// Add, Update or an Added badge.
private struct OfficialKitRow: View {
    let registryEntry: KitRegistryEntry
    let entryStatus: KitRegistryEntryStatus
    let isBusy: Bool
    let onAdd: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(registryEntry.name)
                    .font(DS.Typography.interface(size: 13, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                Text(OfficialKitsText.detailLine(registryEntry: registryEntry, entryStatus: entryStatus))
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                if !registryEntry.description.isEmpty {
                    Text(registryEntry.description)
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(DS.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !registryEntry.commands.isEmpty {
                    Text(registryEntry.commands.joined(separator: ", "))
                        .font(DS.Typography.mono(size: 11))
                        .foregroundColor(DS.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if isBusy {
                ProgressView()
                    .controlSize(.small)
            } else if let actionTitle = OfficialKitsText.actionTitle(for: entryStatus) {
                Button(actionTitle) { onAdd() }
                    .buttonStyle(DSButtonStyle(kind: .secondary, size: .small))
                    .help(actionTitle == "Add" ? "Download \(registryEntry.name), check its signature and add it" : "Download version \(registryEntry.version), check its signature and put it in place of yours")
                    .pointerCursor()
            } else {
                DSStatusBadge(text: "Added", tone: .success)
            }
        }
        .padding(.vertical, 10)
    }
}
