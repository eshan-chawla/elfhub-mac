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
        case .notAdded: return String(localized: "Add", comment: "Settings › Kits › Official kits: Add button.")
        case .updateAvailable: return String(localized: "Update", comment: "Settings › Kits › Official kits: button that updates a kit, a verb. The screen agent card's “Update” label (a noun) has its own key.")
        case .added: return nil
        }
    }

    /// "version 1.2 · you have 1.1 · 3 commands"
    static func detailLine(registryEntry: KitRegistryEntry, entryStatus: KitRegistryEntryStatus) -> String {
        var detailParts = [
            String(
                localized: "version \(registryEntry.version)",
                comment: "Settings › Kits › Official kits: a kit's version in its detail line."
            )
        ]
        switch entryStatus {
        case .notAdded:
            break
        case let .added(localSlug):
            detailParts.append(
                localSlug == registryEntry.slug
                    ? String(localized: "added", comment: "Settings › Kits › Official kits: detail when the kit is added.")
                    : String(
                        localized: "added as \(localSlug)",
                        comment: "Settings › Kits › Official kits: detail when added under another name."
                    )
            )
        case let .updateAvailable(_, addedVersion):
            detailParts.append(
                String(localized: "you have \(addedVersion)", comment: "Settings › Kits › Official kits: the version the user has.")
            )
        }
        let commandCount = registryEntry.commands.count
        detailParts.append(
            String(localized: "\(commandCount) commands", comment: "Settings › Kits › Official kits: how many commands a kit has.")
        )
        return detailParts.joined(separator: " · ")
    }

    /// Under an update the daily check leaves for the user: "Your changes
    /// to KIT.md won't carry into this version's new format."
    static func changesNotCarriedOverNote(_ fileNames: [String]) -> String? {
        guard !fileNames.isEmpty else { return nil }
        let fileNamesText = fileNames.joined(separator: ", ")
        return String(
            localized: "Your changes to \(fileNamesText) won't carry into this version's new format.",
            comment: "Settings › Kits › Official kits: under an update that moves a kit to a new format. The argument is a file name (KIT.md)."
        )
    }

    static func addedMessage(registryEntry: KitRegistryEntry, wasUpdate: Bool) -> String {
        wasUpdate
            ? String(
                localized: "Updated \(registryEntry.name) to version \(registryEntry.version).",
                comment: "Settings › Kits › Official kits: after updating a kit. Kit name, version."
            )
            : String(
                localized: "Added \(registryEntry.name). Your Elfs can use it now.",
                comment: "Settings › Kits › Official kits: after adding a kit. The argument is its name."
            )
    }

    /// What the last daily check did: "Added LinkedIn. Updated GitHub.",
    /// "Nothing new.", or why it couldn't.
    static func reportSentences(_ updateReport: KitRegistryUpdateReport) -> String {
        var sentences: [String] = []
        if !updateReport.addedKitNames.isEmpty {
            let addedKitNamesText = updateReport.addedKitNames.joined(separator: ", ")
            sentences.append(
                String(
                    localized: "Added \(addedKitNamesText).",
                    comment: "Settings › Kits: daily check report. The argument lists kit names."
                )
            )
        }
        if !updateReport.updatedKitNames.isEmpty {
            let updatedKitNamesText = updateReport.updatedKitNames.joined(separator: ", ")
            sentences.append(
                String(
                    localized: "Updated \(updatedKitNamesText).",
                    comment: "Settings › Kits: daily check report. The argument lists kit names."
                )
            )
        }
        sentences += updateReport.notes
        if let firstProblem = updateReport.problems.first {
            let otherProblemCount = updateReport.problems.count - 1
            sentences.append(
                otherProblemCount > 0
                    ? String(
                        localized: "\(firstProblem) (and \(otherProblemCount) more)",
                        comment: "Settings › Kits: daily check report. The first problem, then how many others."
                    )
                    : firstProblem
            )
        }
        return sentences.isEmpty
            ? String(localized: "Nothing new.", comment: "Settings › Kits: daily check report when nothing changed.")
            : sentences.joined(separator: " ")
    }
}

struct OfficialKitsSection: View {
    @ObservedObject var companionManager: CompanionManager
    /// Nil until Browse is pressed.
    @State private var registryEntries: [KitRegistryEntry]?
    @State private var entryStatuses: [String: KitRegistryEntryStatus] = [:]
    /// What each row's update wouldn't carry over, by registry slug: worked out off the main thread when the list loads
    /// or the kits change (it reads the kits' files), never while drawing a row.
    @State private var changesNotCarriedOverByRegistrySlug: [String: [String]] = [:]
    @State private var changesRefreshGeneration = 0
    @State private var isBrowsing = false
    @State private var busyEntrySlugs: Set<String> = []
    @State private var statusMessage: String?

    private var registryClient: KitRegistryClient? {
        companionManager.kitRegistryClient
    }

    var body: some View {
        SettingsSection(
            title: String(localized: "Official kits", comment: "Settings › Kits: section title."),
            caption: String(
                localized: "Reviewed by elfhub's maintainer; they run without the check other kits get.",
                comment: "Settings › Kits › Official kits: section caption."
            ),
            info: String(
                localized: "Kits from elfhub's registry on GitHub (eshan-chawla/elfhub-kits), reviewed by elfhub's maintainer. They run without the check other kits get, and Elfs leave them as published.",
                comment: "Settings › Kits › Official kits: explanation behind the info button."
            ),
            trailingAccessory: AnyView(browseButton)
        ) {
            if let kitRegistryUpdater = companionManager.kitRegistryUpdater {
                OfficialKitsAutomaticUpdateRow(kitRegistryUpdater: kitRegistryUpdater)
                SettingsRowDivider()
            }

            if registryClient == nil {
                sectionNote(String(
                    localized: "This copy of elfhub doesn't read the registry.",
                    comment: "Settings › Kits › Official kits: note when this build has no registry client."
                ))
            } else if let registryEntries {
                if registryEntries.isEmpty {
                    sectionNote(String(localized: "No official kits yet.", comment: "Settings › Kits › Official kits: empty registry."))
                }
                ForEach(Array(registryEntries.enumerated()), id: \.element.slug) { entryIndex, registryEntry in
                    if entryIndex > 0 { SettingsRowDivider() }
                    OfficialKitRow(
                        registryEntry: registryEntry,
                        entryStatus: entryStatuses[registryEntry.slug] ?? .notAdded,
                        changesNotCarriedOver: changesNotCarriedOverByRegistrySlug[registryEntry.slug] ?? [],
                        isBusy: busyEntrySlugs.contains(registryEntry.slug),
                        onAdd: { add(registryEntry) }
                    )
                }
            } else {
                sectionNote(String(
                    localized: "Press Browse to see them all, or to check the ones you have for updates now.",
                    comment: "Settings › Kits › Official kits: note before Browse is pressed."
                ))
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }

            sectionNote(
                String(
                    localized: "To share one of your kits, choose Publish… in its menu above.",
                    comment: "Settings › Kits › Official kits: how to publish a kit."
                ),
                info: String(
                    localized: "To share one of your kits, choose Publish… in its menu above. elfhub saves it as a .kit and opens the registry's upload page on GitHub, where you propose it. It's listed here once elfhub's maintainer has reviewed it and added it to the registry.",
                    comment: "Settings › Kits › Official kits: how to publish a kit, behind the info button."
                )
            )
            .padding(.top, 8)
        }
        .onChange(of: companionManager.kitLibraryRevision) { _, _ in refreshStatuses() }
    }

    private var browseButton: some View {
        Button(
            isBrowsing
                ? String(localized: "Browsing…", comment: "Settings › Kits › Official kits: Browse button while reading.")
                : (registryEntries == nil
                    ? String(localized: "Browse", comment: "Settings › Kits › Official kits: button that lists the official kits.")
                    : String(localized: "Check again", comment: "Settings › Kits › Official kits: Browse button after a first browse."))
        ) { browse() }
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
        refreshChangesNotCarriedOver(for: registryEntries)
    }

    private func refreshChangesNotCarriedOver(for registryEntries: [KitRegistryEntry]) {
        changesRefreshGeneration += 1
        let thisRefreshGeneration = changesRefreshGeneration
        let kitLibrary = companionManager.kitLibrary
        let heldBackUpdateVersions = KitRegistryUpdateSettings.heldBackUpdateVersions()
        Task { @MainActor in
            let refreshedChanges = await Task.detached(priority: .userInitiated) {
                KitOfficialInstaller.changesThatMayNotCarryOver(
                    to: registryEntries, heldBackUpdateVersions: heldBackUpdateVersions, library: kitLibrary
                )
            }.value
            // A later refresh (the kits changed again) has the newer answer.
            guard thisRefreshGeneration == changesRefreshGeneration else { return }
            changesNotCarriedOverByRegistrySlug = refreshedChanges
        }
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
                statusMessage = String(
                    localized: "\(registryEntry.name): \(error.localizedDescription)",
                    comment: "Settings › Kits › Official kits: a kit that could not be added, then why."
                )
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
                title: String(localized: "Keep official kits up to date", comment: "Settings › Kits: toggle title."),
                detail: keepsOfficialKitsUpToDate
                    ? String(
                        localized: "Once a day, adds and updates official kits from the registry on GitHub.",
                        comment: "Settings › Kits: detail of Keep official kits up to date when on."
                    )
                    : String(
                        localized: "Only when you press a button here.",
                        comment: "Settings › Kits: detail of Keep official kits up to date when off."
                    ),
                info: String(
                    localized: "On: once a day elfhub reads the registry on GitHub, adds the official kits you don't have and updates the ones you do. A command or file you changed or added stays as you have it; an update only adds new commands that aren't like one of yours. It doesn't add back a kit you deleted, or one named like a kit of your own. Off: only when you press a button here.",
                    comment: "Settings › Kits: Keep official kits up to date, behind the info button."
                ),
                isOn: $keepsOfficialKitsUpToDate
            )
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(lastCheckLine ?? String(localized: "Not checked yet.", comment: "Settings › Kits: the registry was never checked."))
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(
                    kitRegistryUpdater.isChecking
                        ? String(localized: "Updating…", comment: "Settings › Kits: Update now button while checking.")
                        : String(localized: "Update now", comment: "Settings › Kits: button that checks the registry now.")
                ) {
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
        if kitRegistryUpdater.isChecking {
            return String(localized: "Checking the registry…", comment: "Settings › Kits: while the registry is being checked.")
        }
        guard let lastCheckDate = kitRegistryUpdater.lastCheckDate else { return nil }
        let lastCheckDateText = lastCheckDate.formatted(date: .abbreviated, time: .shortened)
        let checkedText = String(
            localized: "Last checked \(lastCheckDateText).",
            comment: "Settings › Kits: when the registry was last checked. The argument is a date and time."
        )
        guard let lastReport = kitRegistryUpdater.lastReport else { return checkedText }
        return checkedText + " " + OfficialKitsText.reportSentences(lastReport)
    }
}

/// One registry kit: its name, what it does, its version and commands, and
/// Add, Update or an Added badge.
private struct OfficialKitRow: View {
    let registryEntry: KitRegistryEntry
    let entryStatus: KitRegistryEntryStatus
    /// What the user changed that this update would leave out ("KIT.md").
    let changesNotCarriedOver: [String]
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
                if case .updateAvailable = entryStatus, let formatChangeNote = OfficialKitsText.changesNotCarriedOverNote(changesNotCarriedOver) {
                    Text(formatChangeNote)
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(DS.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
                    .help(
                        actionTitle == OfficialKitsText.actionTitle(for: .notAdded)
                            ? String(
                                localized: "Download \(registryEntry.name) and add it",
                                comment: "Settings › Kits › Official kits: help on Add. The argument is the kit's name."
                            )
                            : String(
                                localized: "Download version \(registryEntry.version) and put it in place of yours",
                                comment: "Settings › Kits › Official kits: help on Update. The argument is a version."
                            )
                    )
                    .pointerCursor()
            } else {
                DSStatusBadge(text: String(
                    localized: "Added",
                    comment: "Settings › Kits › Official kits: badge on a kit already added."
                ), tone: .success)
            }
        }
        .padding(.vertical, 10)
    }
}
