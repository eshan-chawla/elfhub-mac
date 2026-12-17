//
//  OfficialKitsSettingsView.swift
//  elfhub
//
//  Settings › Kits › Official kits: elfhub's registry on GitHub
//  (KitRegistry). Its switch, "Keep official kits up to date" (on by
//  default), lets KitRegistryUpdater add and update them once a day, and
//  Update now runs that at once. Updates keep what the user changed. Browse
//  lists them, each with Add, Update or Added; adding downloads its .kit,
//  checks it against its entry and adds it through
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

    /// What the last daily check did: "Added LinkedIn. Updated GitHub.",
    /// "Nothing new.", or why it couldn't.
    static func reportSentences(_ updateReport: KitRegistryUpdateReport) -> String {
        var sentences: [String] = []
        if !updateReport.addedKitNames.isEmpty {
            sentences.append("Added \(updateReport.addedKitNames.joined(separator: ", ")).")
        }
        if !updateReport.updatedKitNames.isEmpty {
            sentences.append("Updated \(updateReport.updatedKitNames.joined(separator: ", ")).")
        }
        sentences += updateReport.notes
        if let firstProblem = updateReport.problems.first {
            let otherProblemCount = updateReport.problems.count - 1
            sentences.append(firstProblem + (otherProblemCount > 0 ? " (and \(otherProblemCount) more)" : ""))
        }
        return sentences.isEmpty ? "Nothing new." : sentences.joined(separator: " ")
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
        companionManager.kitRegistryClient
    }

    var body: some View {
        SettingsSection(
            title: "Official kits",
            caption: "Reviewed by elfhub's maintainer; they run without the check other kits get.",
            info: "Kits from elfhub's registry on GitHub (eshan-chawla/elfhub-kits), reviewed by elfhub's maintainer. They run without the check other kits get, and Elfs leave them as published.",
            trailingAccessory: AnyView(browseButton)
        ) {
            if let kitRegistryUpdater = companionManager.kitRegistryUpdater {
                OfficialKitsAutomaticUpdateRow(kitRegistryUpdater: kitRegistryUpdater)
                SettingsRowDivider()
            }

            if registryClient == nil {
                sectionNote("This copy of elfhub doesn't read the registry.")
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
                sectionNote("Press Browse to see them all, or to check the ones you have for updates now.")
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }

            sectionNote(
                "To share one of your kits, choose Publish… in its menu above.",
                info: "To share one of your kits, choose Publish… in its menu above. elfhub saves it as a .kit and opens the registry's upload page on GitHub, where you propose it. It's listed here once elfhub's maintainer has reviewed it and added it to the registry."
            )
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

    private func sectionNote(_ noteText: String, info: String? = nil) -> some View {
        SettingsInfoLine(info: info) {
            Text(noteText)
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
        }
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
                let installResult = try companionManager.installOfficialKit(verifiedPackage)
                statusMessage = ([OfficialKitsText.addedMessage(registryEntry: registryEntry, wasUpdate: wasUpdate)]
                    + KitRegistryUpdatePlanning.notes(about: installResult, kitName: registryEntry.name)).joined(separator: " ")
            } catch {
                statusMessage = "\(registryEntry.name): \(error.localizedDescription)"
            }
            busyEntrySlugs.remove(registryEntry.slug)
            refreshStatuses()
        }
    }
}

/// "Keep official kits up to date": the switch, Update now, and when the
/// last check ran and what it did. Turning the switch on checks at once
/// when a day has passed since the last check; Update now checks now,
/// switch on or off.
private struct OfficialKitsAutomaticUpdateRow: View {
    @ObservedObject var kitRegistryUpdater: KitRegistryUpdater
    @AppStorage(KitRegistryUpdateSettings.keepsOfficialKitsUpToDateKey) private var keepsOfficialKitsUpToDate = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsToggleRow(
                iconName: "arrow.triangle.2.circlepath",
                title: "Keep official kits up to date",
                detail: keepsOfficialKitsUpToDate
                    ? "Once a day, adds and updates official kits from the registry on GitHub."
                    : "Only when you press a button here.",
                info: "On: once a day elfhub reads the registry on GitHub, adds the official kits you don't have and updates the ones you do. A command or file you changed or added stays as you have it; an update only adds new commands that aren't like one of yours. It doesn't add back a kit you deleted, or one named like a kit of your own. Off: only when you press a button here.",
                isOn: $keepsOfficialKitsUpToDate
            )
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(lastCheckLine ?? "Not checked yet.")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(kitRegistryUpdater.isChecking ? "Updating…" : "Update now") {
                    Task { await kitRegistryUpdater.check() }
                }
                .buttonStyle(DSButtonStyle(kind: .secondary, size: .small))
                .disabled(kitRegistryUpdater.isChecking)
                .help("Read the registry now: add the official kits you don't have and update the ones you do")
                .pointerCursor(isEnabled: !kitRegistryUpdater.isChecking)
            }
        }
        .onChange(of: keepsOfficialKitsUpToDate) { _, isNowOn in
            guard isNowOn else { return }
            Task { await kitRegistryUpdater.checkIfDue() }
        }
    }

    private var lastCheckLine: String? {
        if kitRegistryUpdater.isChecking { return "Checking the registry…" }
        guard let lastCheckDate = kitRegistryUpdater.lastCheckDate else { return nil }
        let checkedText = "Last checked \(lastCheckDate.formatted(date: .abbreviated, time: .shortened))."
        guard let lastReport = kitRegistryUpdater.lastReport else { return checkedText }
        return checkedText + " " + OfficialKitsText.reportSentences(lastReport)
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
                    .help(actionTitle == "Add" ? "Download \(registryEntry.name) and add it" : "Download version \(registryEntry.version) and put it in place of yours")
                    .pointerCursor()
            } else {
                DSStatusBadge(text: "Added", tone: .success)
            }
        }
        .padding(.vertical, 10)
    }
}
