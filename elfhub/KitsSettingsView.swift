//
//  KitsSettingsView.swift
//  elfhub
//
//  Settings › Kits: every kit in the Kits folder with its commands, where
//  it came from, whether it passed its check, and how often each command
//  ran; and per kit: turn it off (Elfs stop seeing it), check it now,
//  export it as a .kit, publish it to elfhub's registry (a .kit, then
//  GitHub's upload page in the browser), show it in Finder, delete it (not
//  the built-in ones). "Import a kit…" adds a .kit; official kits come from
//  OfficialKitsSection below. Everything on disk goes through KitLibrary;
//  checks through the shared KitAuditor.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What Settings › Kits says about a kit, apart from the view.
enum KitSettingsText {
    /// Each kit's name as the list shows it, by slug: a name another kit shown before it already has (an Elfs' kit
    /// beside elfhub's own Chrome, made before saves got their own name) gets its folder's name after it, so no two
    /// rows read the same. Built-in and official kits keep theirs.
    static func shownNames(of kits: [Kit]) -> [String: String] {
        let kitsInShowingOrder = kits.sorted { firstKit, secondKit in
            let firstIsElfhubs = firstKit.source == .builtIn || firstKit.source == .official
            let secondIsElfhubs = secondKit.source == .builtIn || secondKit.source == .official
            if firstIsElfhubs != secondIsElfhubs { return firstIsElfhubs }
            return firstKit.slug < secondKit.slug
        }
        var shownNameBySlug: [String: String] = [:]
        var namesShown: Set<String> = []
        for kit in kitsInShowingOrder {
            let comparedName = kit.name.lowercased()
            let shownName = namesShown.contains(comparedName) ? "\(kit.name) (\(kit.slug))" : kit.name
            namesShown.insert(comparedName)
            namesShown.insert(shownName.lowercased())
            shownNameBySlug[kit.slug] = shownName
        }
        return shownNameBySlug
    }

    static func sourceLabel(_ kitSource: KitSource) -> String {
        switch kitSource {
        case .builtIn: return String(localized: "Comes with elfhub", comment: "Settings › Kits: where a kit came from (built in).")
        case .official: return String(
            localized: "Official, from elfhub's registry",
            comment: "Settings › Kits: where a kit came from (official)."
        )
        case .thirdParty: return String(localized: "Imported", comment: "Settings › Kits: where a kit came from (imported).")
        case .madeByElf: return String(localized: "Made by an Elf", comment: "Settings › Kits: where a kit came from (an Elf).")
        }
    }

    /// The kit's check, as a short badge and a line under it.
    static func checkStatus(trust: KitTrust, isChecking: Bool) -> (badge: String, tone: DSStatusTone, detail: String?) {
        if isChecking { return (String(
            localized: "Checking…",
            comment: "Settings › Kits: check badge while a kit is checked."
        ), .info, nil) }
        switch trust {
        case .elfhubsOwn:
            return (String(localized: "elfhub's own", comment: "Settings › Kits: check badge of a built-in kit."), .neutral, nil)
        case let .fromOfficialRegistry(officialRecord):
            return (
                String(localized: "Official", comment: "Settings › Kits: check badge of an official kit."),
                .success,
                String(
                    localized: "From elfhub's registry, reviewed by its maintainer: version \(officialRecord.version), added \(officialRecord.addedDate.formatted(date: .abbreviated, time: .omitted)).",
                    comment: "Settings › Kits: line under an official kit's badge; its version and date added."
                )
            )
        case let .passedCheck(auditRecord):
            return (
                String(localized: "Passed its check", comment: "Settings › Kits: check badge of a kit that passed."),
                .success,
                String(
                    localized: "\(auditRecord.reason) Checked by \(auditRecord.auditor), \(auditRecord.date.formatted(date: .abbreviated, time: .omitted)).",
                    comment: "Settings › Kits: line under a passed kit's badge; the check's reason, checker and date."
                )
            )
        case let .failedCheck(auditRecord):
            return (
                String(localized: "Didn't pass", comment: "Settings › Kits: check badge of a kit that failed."),
                .danger,
                String(
                    localized: "\(auditRecord.reason) Its commands don't run until it's changed and checked again.",
                    comment: "Settings › Kits: line under a failed kit's badge; the check's reason."
                )
            )
        case .needsCheck:
            return (
                String(localized: "Not checked yet", comment: "Settings › Kits: check badge of an unchecked kit."),
                .warning,
                String(
                    localized: "It's checked before an Elf first uses it, or now with Check now.",
                    comment: "Settings › Kits: line under an unchecked kit's badge."
                )
            )
        }
    }

    /// "Improved by your Elfs: added “send message”, and 2 more changes."
    static func elfChangesText(_ elfChanges: [KitElfChange]) -> String? {
        guard let latestChange = elfChanges.last else { return nil }
        let earlierChangeCount = elfChanges.count - 1
        let latestText = "\(latestChange.summary) (\(latestChange.date.formatted(date: .abbreviated, time: .omitted)))"
        guard earlierChangeCount > 0 else {
            return String(localized: "Improved by your Elfs: \(latestText).", comment: "Settings › Kits: an Elf's latest change to a kit.")
        }
        return String(
            localized: "Improved by your Elfs: \(latestText), and \(earlierChangeCount) earlier changes.",
            comment: "Settings › Kits: an Elf's latest change to a kit and how many came before."
        )
    }

    static func runCountText(_ runStats: KitCommandRunStats?) -> String {
        guard let runStats, runStats.successfulRuns + runStats.failedRuns > 0 else {
            return String(localized: "never run", comment: "Settings › Kits: a command that has never run.")
        }
        let runCount = runStats.successfulRuns + runStats.failedRuns
        var runText = String(localized: "\(runCount) runs", comment: "Settings › Kits: how many times a command ran.")
        if runStats.failedRuns > 0 {
            runText += ", " + String(
                localized: "\(runStats.failedRuns) didn't work",
                comment: "Settings › Kits: how many of a command's runs failed."
            )
        }
        return runText + (runStats.isProven
            ? " · " + String(localized: "proven", comment: "Settings › Kits: a command that has worked reliably.")
            : "")
    }

    /// A command's effects in plain words, the ones that ask every run
    /// first; nil when it declares none and elfhub found none.
    static func effectsLine(_ commandEffects: KitCommandEffects) -> String? {
        let highImpactEffects = commandEffects.highImpact
        let otherEffects = commandEffects.all.filter { !$0.isHighImpact }
        let otherEffectsText = ListFormatter.localizedString(byJoining: otherEffects.map(\.shownWords))
        guard !highImpactEffects.isEmpty else {
            guard !otherEffects.isEmpty else { return nil }
            return String(localized: "It \(otherEffectsText).", comment: "Settings › Kits: a command's effects; a list like “reads and opens pages”.")
        }
        let highImpactEffectsText = ListFormatter.localizedString(byJoining: highImpactEffects.map(\.shownWords))
        let asksLine = String(
            localized: "Asks you each run: it \(highImpactEffectsText).",
            comment: "Settings › Kits: a command that asks on the approval card every run; a list like “sends messages and deletes things”."
        )
        guard !otherEffects.isEmpty else { return asksLine }
        return asksLine + " " + String(
            localized: "It also \(otherEffectsText).",
            comment: "Settings › Kits: a command's other effects after the ones that ask; a list like “reads and opens pages”."
        )
    }

    /// Where the effects come from, for the line's tooltip: what its files
    /// say, and what elfhub found in its code and why.
    static func effectsHelpText(_ commandEffects: KitCommandEffects) -> String? {
        var helpLines: [String] = []
        if !commandEffects.declared.isEmpty {
            let declaredEffectsText = ListFormatter.localizedString(byJoining: commandEffects.declared.map(\.shownWords))
            helpLines.append(String(
                localized: "Its files say it \(declaredEffectsText).",
                comment: "Settings › Kits: tooltip, the effects a kit's files declare; a list like “reads and opens pages”."
            ))
        }
        if !commandEffects.inferred.isEmpty {
            let explanationsText = commandEffects.inferred.map(\.shownExplanation).joined(separator: "; ")
            helpLines.append(String(
                localized: "elfhub found: \(explanationsText).",
                comment: "Settings › Kits: tooltip, why elfhub counts effects a kit's files may not say; reasons like “its page code presses “Send””."
            ))
        }
        return helpLines.isEmpty ? nil : helpLines.joined(separator: "\n")
    }
}

/// One kit as the page shows it, read fresh from the library.
private struct KitSettingsEntry: Identifiable {
    let kit: Kit
    /// Its name as the list shows it (`KitSettingsText.shownNames`).
    let shownName: String
    let trust: KitTrust
    let runStatsByCommandSlug: [String: KitCommandRunStats]
    /// Each command's effects, declared and found in its code (KitEffectInference).
    let effectsByCommandSlug: [String: KitCommandEffects]
    let elfChanges: [KitElfChange]
    let isTurnedOn: Bool
    let isBuiltIn: Bool

    var id: String { kit.slug }

    var isFromOfficialRegistry: Bool {
        if case .fromOfficialRegistry = trust { return true }
        return false
    }

    /// Kits the user (or their Elfs) made or imported can be proposed for
    /// the registry; built-in and official ones are already elfhub's.
    var canBePublished: Bool {
        !kit.source.isKeptAsPublished
    }
}

/// A command's code (or, for a kind without code, its COMMAND.md), shown
/// read only when the user asks for it: Elfs never paste it into a chat.
private struct KitCommandCodeViewing: Identifiable {
    let id = UUID()
    let title: String
    /// The command's own files as they are on disk (`KitLibrary.filesToView`): a Kit Spec command's command.json, code
    /// and notes, or a format-1 command's code or COMMAND.md.
    let files: [KitLibrary.CommandFileToView]
}

struct KitsSettingsContent: View {
    @ObservedObject var companionManager: CompanionManager
    @State private var viewedCommandCode: KitCommandCodeViewing?
    @State private var kitEntries: [KitSettingsEntry] = []
    @State private var checkingKitSlugs: Set<String> = []
    @State private var statusMessage: String?
    @State private var kitPendingDeletion: Kit?
    @State private var kitPendingPublishing: Kit?

    private var kitLibrary: KitLibrary { companionManager.kitLibrary }

    @AppStorage(KitLearningSettings.learnsCommandsAutomaticallyKey) private var learnsCommandsAutomatically = true

    var body: some View {
        SettingsSection(
            title: String(localized: "Learning", comment: "Settings › Kits: section title."),
            caption: String(
                localized: "How your Elfs get faster at jobs you ask for again.",
                comment: "Settings › Kits: caption of Learning."
            )
        ) {
            SettingsToggleRow(
                iconName: "sparkles",
                title: String(localized: "Learn kit commands as Elfs work", comment: "Settings › Kits: toggle title."),
                detail: learnsCommandsAutomatically
                    ? String(
                        localized: "Elfs save repeat jobs as kit commands and fix them without asking.",
                        comment: "Settings › Kits: detail of the Learn toggle when on."
                    )
                    : String(
                        localized: "Elfs save and fix commands only when you ask.",
                        comment: "Settings › Kits: detail of the Learn toggle when off."
                    ),
                info: String(
                    localized: "On: when an Elf finishes a job that could come back (uploading a file, reading a page), it saves it as a kit command without being asked. When a command fails or misses part of a list, it's fixed in the background after your request is done (it may use your browser briefly), and the chat says when the kit was updated. Each one is checked before it's kept. Off: Elfs save and fix commands only when you ask.",
                    comment: "Settings › Kits: info of the Learn toggle."
                ),
                isOn: $learnsCommandsAutomatically
            )
        }

        SettingsSection(
            title: String(localized: "Your kits", comment: "Settings › Kits: section title."),
            caption: String(
                localized: "Commands that send, post, buy or delete ask each run; others don't.",
                comment: "Settings › Kits: caption of Your kits."
            ),
            info: String(
                localized: "Shared by every Elf. Elfs run a kit's commands without asking each time, except ones that post publicly, send messages, spend money, delete things or change account settings: those ask you on a card every run, showing exactly what they'll use, and never offer Always allow. elfhub reads each command's code for these as well as what its kit says. Ones that act on your screen need action mode on, and none ever types a password.",
                comment: "Settings › Kits: info of Your kits."
            ),
            trailingAccessory: AnyView(
                Button("Import a kit…") { chooseKitToImport() }
                    .pointerCursor()
            )
        ) {
            if kitEntries.isEmpty {
                Text("No kits yet. Import a .kit file, or add an official kit below.")
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .padding(.vertical, 8)
            }
            ForEach(Array(kitEntries.enumerated()), id: \.element.id) { entryIndex, kitEntry in
                if entryIndex > 0 { SettingsRowDivider() }
                KitSettingsRow(
                    kitEntry: kitEntry,
                    isChecking: checkingKitSlugs.contains(kitEntry.kit.slug),
                    onTurnedOnChanged: { isTurnedOn in setKit(kitEntry.kit, turnedOn: isTurnedOn) },
                    onCheckNow: { checkNow(kitEntry.kit) },
                    onExport: { _ = export(kitEntry.kit) },
                    onPublish: { kitPendingPublishing = kitEntry.kit },
                    onShowInFinder: { showInFinder(kitEntry.kit) },
                    onDelete: { kitPendingDeletion = kitEntry.kit },
                    onViewCode: { command in viewCode(of: command, in: kitEntry.kit) }
                )
            }
        }

        if let statusMessage {
            Text(statusMessage)
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        }

        OfficialKitsSection(companionManager: companionManager)

        Color.clear
            .frame(height: 0)
            .onAppear { reloadKits() }
            .onChange(of: companionManager.kitLibraryRevision) { _, _ in reloadKits() }
            .sheet(item: $viewedCommandCode) { codeViewing in
                KitCommandCodeSheet(codeViewing: codeViewing)
            }
            .confirmationDialog(
                kitPendingDeletion.map {
                    String(localized: "Delete \($0.name)?", comment: "Settings › Kits: delete confirmation title; the kit's name.")
                } ?? String(localized: "Delete this kit?", comment: "Settings › Kits: delete confirmation title."),
                isPresented: Binding(get: { kitPendingDeletion != nil }, set: { if !$0 { kitPendingDeletion = nil } }),
                titleVisibility: .visible
            ) {
                Button("Move to Trash", role: .destructive) {
                    if let kitPendingDeletion { delete(kitPendingDeletion) }
                    kitPendingDeletion = nil
                }
            } message: {
                Text(kitPendingDeletion?.source == .official
                     ? String(
                         localized: "Its folder goes to the Trash, so you can still get it back from there. Elfs stop seeing it straight away, and the daily update won't add it back (Add under Official kits does).",
                         comment: "Settings › Kits: delete confirmation message for an official kit."
                     )
                     : String(
                         localized: "Its folder goes to the Trash, so you can still get it back from there. Elfs stop seeing it straight away.",
                         comment: "Settings › Kits: delete confirmation message."
                     ))
            }
            .confirmationDialog(
                kitPendingPublishing.map {
                    String(
                        localized: "Publish \($0.name) to elfhub's registry?",
                        comment: "Settings › Kits: publish confirmation title; the kit's name."
                    )
                } ?? String(localized: "Publish this kit to elfhub's registry?", comment: "Settings › Kits: publish confirmation title."),
                isPresented: Binding(get: { kitPendingPublishing != nil }, set: { if !$0 { kitPendingPublishing = nil } }),
                titleVisibility: .visible
            ) {
                Button("Save and open GitHub") {
                    if let kitPendingPublishing { publish(kitPendingPublishing) }
                    kitPendingPublishing = nil
                }
            } message: {
                Text("elfhub saves it as a .kit, then opens the registry's upload page on GitHub in your browser, where you drag the file in and propose it. Everything in it becomes public, so look through its commands (View code) for anything personal first. It's listed under Official kits once elfhub's maintainer has reviewed it and added it to the registry.")
            }
    }

    private func viewCode(of command: KitCommand, in kit: Kit) {
        guard let commandReference = KitCommandReference(kitSlug: kit.slug, commandSlug: command.slug) else { return }
        let filesOnDisk = kitLibrary.filesToView(of: commandReference)
        let shownKitName = kitEntries.first { $0.kit.slug == kit.slug }?.shownName ?? kit.name
        viewedCommandCode = KitCommandCodeViewing(
            title: "\(shownKitName) › \(command.name)",
            files: filesOnDisk.isEmpty ? [KitLibrary.CommandFileToView(fileName: KitCommand.fileName, text: command.markdown)] : filesOnDisk
        )
    }

    private func reloadKits() {
        let turnedOffKitSlugs = kitLibrary.turnedOffKitSlugs()
        let builtInKitSlugs = Set(BuiltInKits.all.map(\.slug))
        let kits = kitLibrary.readKits()
        let shownNameBySlug = KitSettingsText.shownNames(of: kits)
        kitEntries = kits.map { kit in
            KitSettingsEntry(
                kit: kit,
                shownName: shownNameBySlug[kit.slug] ?? kit.name,
                trust: kitLibrary.trust(forKitSlug: kit.slug),
                runStatsByCommandSlug: kitLibrary.runStats(forKitSlug: kit.slug),
                effectsByCommandSlug: Dictionary(
                    kit.commands.map { command in (command.slug, KitEffectInference.effects(of: command, in: kit, library: kitLibrary)) },
                    uniquingKeysWith: { first, _ in first }
                ),
                elfChanges: kitLibrary.elfChanges(forKitSlug: kit.slug),
                isTurnedOn: !turnedOffKitSlugs.contains(kit.slug),
                isBuiltIn: builtInKitSlugs.contains(kit.slug)
            )
        }
    }

    private func setKit(_ kit: Kit, turnedOn: Bool) {
        do {
            try kitLibrary.setKit(kit.slug, turnedOn: turnedOn)
            statusMessage = nil
        } catch {
            statusMessage = turnedOn
                ? String(
                    localized: "Couldn't turn \(kit.name) on: \(error.localizedDescription)",
                    comment: "Settings › Kits: turning a kit on failed; the kit's name and the error."
                )
                : String(
                    localized: "Couldn't turn \(kit.name) off: \(error.localizedDescription)",
                    comment: "Settings › Kits: turning a kit off failed; the kit's name and the error."
                )
        }
        companionManager.noteKitLibraryChanged()
    }

    private func checkNow(_ kit: Kit) {
        guard !checkingKitSlugs.contains(kit.slug) else { return }
        checkingKitSlugs.insert(kit.slug)
        statusMessage = nil
        Task { @MainActor in
            let checkOutcome = await companionManager.kitAuditor.check(kitSlug: kit.slug)
            checkingKitSlugs.remove(kit.slug)
            if case let .couldNotCheck(reason) = checkOutcome {
                statusMessage = String(
                    localized: "\(kit.name) couldn't be checked: \(reason)",
                    comment: "Settings › Kits: Check now failed; the kit's name and the reason."
                )
            }
            companionManager.noteKitLibraryChanged()
        }
    }

    /// Saves the kit as a .kit, shows it in Finder and opens GitHub's
    /// upload page for the registry's submissions in the user's browser.
    private func publish(_ kit: Kit) {
        guard let exportedURL = export(kit) else { return }
        NSWorkspace.shared.open(KitRegistryLocation.submissionPageURL)
        statusMessage = String(
            localized: "Saved \(exportedURL.lastPathComponent). On the GitHub page that just opened, drag it in and press Propose changes.",
            comment: "Settings › Kits: after Publish saved the .kit; its file name."
        )
    }

    @discardableResult
    private func export(_ kit: Kit) -> URL? {
        let savePanel = NSSavePanel()
        savePanel.title = String(localized: "Export kit", comment: "Settings › Kits: title of the export save panel.")
        savePanel.nameFieldStringValue = KitPackage.fileName(forKitSlug: kit.slug)
        savePanel.allowedContentTypes = [UTType(filenameExtension: KitPackage.fileExtension) ?? .zip]
        savePanel.canCreateDirectories = true
        guard savePanel.runModal() == .OK, let destinationURL = savePanel.url else { return nil }
        do {
            let packageData = try KitPackage.packageData(
                kit: kit,
                kitFiles: try kitLibrary.filesForExport(kitSlug: kit.slug),
                createdBy: "elfhub " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
            )
            try packageData.write(to: destinationURL, options: .atomic)
            statusMessage = String(
                localized: "Exported \(kit.name) to \(destinationURL.lastPathComponent).",
                comment: "Settings › Kits: a kit was exported; its name and the file name."
            )
            NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
            return destinationURL
        } catch {
            statusMessage = String(
                localized: "Couldn't export \(kit.name): \(error.localizedDescription)",
                comment: "Settings › Kits: export failed; the kit's name and the error."
            )
            return nil
        }
    }

    private func showInFinder(_ kit: Kit) {
        guard let kitFolderURL = try? kitLibrary.resolvedURLInsideLibrary(kit.slug) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([kitFolderURL])
    }

    private func delete(_ kit: Kit) {
        do {
            try kitLibrary.moveKitToTrash(slug: kit.slug)
            statusMessage = String(localized: "Moved \(kit.name) to the Trash.", comment: "Settings › Kits: a kit was deleted; its name.")
        } catch {
            statusMessage = String(
                localized: "Couldn't delete \(kit.name): \(error.localizedDescription)",
                comment: "Settings › Kits: deleting a kit failed; its name and the error."
            )
        }
        companionManager.noteKitLibraryChanged()
    }

    private func chooseKitToImport() {
        let openPanel = NSOpenPanel()
        openPanel.title = String(localized: "Import a kit", comment: "Settings › Kits: title of the import open panel.")
        openPanel.allowedContentTypes = [UTType(filenameExtension: KitPackage.fileExtension) ?? .zip]
        openPanel.allowsMultipleSelection = false
        guard openPanel.runModal() == .OK, let packageURL = openPanel.url else { return }
        companionManager.requestKitImport(from: packageURL)
    }
}

/// One kit: its name and where it came from, its check, its commands, and
/// its switch and actions.
private struct KitSettingsRow: View {
    let kitEntry: KitSettingsEntry
    let isChecking: Bool
    let onTurnedOnChanged: (Bool) -> Void
    let onCheckNow: () -> Void
    let onExport: () -> Void
    let onPublish: () -> Void
    let onShowInFinder: () -> Void
    let onDelete: () -> Void
    let onViewCode: (KitCommand) -> Void

    var body: some View {
        let kit = kitEntry.kit
        let checkStatus = KitSettingsText.checkStatus(trust: kitEntry.trust, isChecking: isChecking)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Text(kitEntry.shownName)
                    .font(DS.Typography.interface(size: 13, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                DSStatusBadge(text: checkStatus.badge, tone: checkStatus.tone)
                Spacer(minLength: 8)
                Menu {
                    if !kitEntry.isBuiltIn && !kitEntry.isFromOfficialRegistry {
                        Button("Check now") { onCheckNow() }
                            .disabled(isChecking)
                    }
                    Button("Export…") { onExport() }
                    if kitEntry.canBePublished {
                        Button("Publish…") { onPublish() }
                    }
                    Button("Show in Finder") { onShowInFinder() }
                    if !kitEntry.isBuiltIn {
                        Divider()
                        Button("Delete…", role: .destructive) { onDelete() }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                // Settings tints its controls blue; this menu isn't a switch or
                // a link, so it takes the quiet text color instead.
                .tint(DS.Colors.textSecondary)
                .fixedSize()
                .help("More for \(kit.name)")
                .accessibilityLabel("More for \(kit.name)")
                .pointerCursor()
                Toggle("", isOn: Binding(get: { kitEntry.isTurnedOn }, set: { onTurnedOnChanged($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
                    .help(kitEntry.isTurnedOn
                          ? String(
                              localized: "Turn off: Elfs stop seeing \(kit.name)",
                              comment: "Settings › Kits: tooltip of a kit's switch when on."
                          )
                          : String(
                              localized: "Turn on: Elfs can use \(kit.name)",
                              comment: "Settings › Kits: tooltip of a kit's switch when off."
                          ))
                    .pointerCursor()
            }
            Text(kitDetailLine(kit))
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textTertiary)
            if !kit.description.isEmpty {
                Text(kit.description)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let elfChangesText = KitSettingsText.elfChangesText(kitEntry.elfChanges) {
                Text(elfChangesText)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let checkDetail = checkStatus.detail {
                Text(checkDetail)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 3) {
                ForEach(kit.commands, id: \.slug) { command in
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(command.signatureForIndex)
                                .font(DS.Typography.mono(size: 11))
                                .foregroundColor(DS.Colors.textPrimary)
                            Text("\(command.kind.displayName) · \(KitSettingsText.runCountText(kitEntry.runStatsByCommandSlug[command.slug]))")
                                .font(DS.Typography.interface(size: 11))
                                .foregroundColor(DS.Colors.textTertiary)
                            Button(command.kind.codeFileName == nil
                                   ? String(localized: "View", comment: "Settings › Kits: button that shows a command without code.")
                                   : String(localized: "View code", comment: "Settings › Kits: button that shows a command's code.")) {
                                onViewCode(command)
                            }
                                .buttonStyle(.link)
                                .font(DS.Typography.interface(size: 11))
                                .help("See \(command.name) as it is now")
                                .pointerCursor()
                        }
                        .help(command.description)
                        if let commandEffects = kitEntry.effectsByCommandSlug[command.slug],
                           let effectsLine = KitSettingsText.effectsLine(commandEffects) {
                            // The ones that ask every run in the warning color, so they stand out from the rest.
                            Text(effectsLine)
                                .font(DS.Typography.interface(size: 11))
                                .foregroundColor(commandEffects.highImpact.isEmpty ? DS.Colors.textTertiary : DS.Colors.warning)
                                .fixedSize(horizontal: false, vertical: true)
                                .help(KitSettingsText.effectsHelpText(commandEffects) ?? "")
                        }
                    }
                }
                if kit.commands.isEmpty {
                    Text("No commands yet. Elfs save commands here as they work or when you ask.")
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                }
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 10)
        .opacity(kitEntry.isTurnedOn ? 1 : 0.6)
    }

    private func kitDetailLine(_ kit: Kit) -> String {
        var detailParts = [KitSettingsText.sourceLabel(kit.source)]
        if !kit.version.isEmpty {
            detailParts.append(String(localized: "version \(kit.version)", comment: "Settings › Kits: a kit's version in its detail line."))
        }
        if !kit.author.isEmpty {
            detailParts.append(String(localized: "by \(kit.author)", comment: "Settings › Kits: a kit's author in its detail line."))
        }
        if !kitEntry.isTurnedOn {
            detailParts.append(String(localized: "turned off", comment: "Settings › Kits: a turned-off kit in its detail line."))
        }
        return detailParts.joined(separator: " · ")
    }
}

// MARK: - Importing

/// What a .kit would add, before anything is written: Add or Cancel.
struct KitImportPreviewSheet: View {
    let importPreview: KitImportPreview
    let onImport: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add the \(importPreview.kit.name) kit?")
                .font(DS.Typography.interface(size: 15, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
            if !importPreview.kit.description.isEmpty {
                Text(importPreview.kit.description)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(importPreview.kit.commands, id: \.slug) { command in
                    previewLine("\(command.signatureForIndex): \(command.kind.displayName.lowercased())\(command.description.isEmpty ? "" : ", " + command.description)")
                }
                if importPreview.kit.commands.isEmpty {
                    previewLine(String(localized: "No commands", comment: "Kit import sheet: the kit has no commands."))
                }
                previewLine(String(
                    localized: "\(importPreview.fileCount) files in all",
                    comment: "Kit import sheet: how many files the kit has."
                ))
                if importPreview.wasRenamed {
                    previewLine(String(
                        localized: "Added as \(importPreview.installSlug), since a kit with its name is already here",
                        comment: "Kit import sheet: the kit is added under another name; that name."
                    ))
                }
            }
            Text("elfhub checks it right after adding it: automatic checks, then a review by your language model. None of its commands runs unless it passes. The check is a first filter, not a guarantee, so only add kits from people you trust: once it passes, your Elfs run its commands without asking.")
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                    .pointerCursor()
                Button("Add kit") { onImport() }
                    .keyboardShortcut(.defaultAction)
                    .pointerCursor()
            }
        }
        .padding(16)
        .frame(width: 440)
        .background(DS.Colors.background)
    }

    private func previewLine(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("·").foregroundColor(DS.Colors.textTertiary)
            Text(text)
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A command's code, read only and selectable, with Done.
private struct KitCommandCodeSheet: View {
    let codeViewing: KitCommandCodeViewing
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(codeViewing.title)
                .font(DS.Typography.interface(size: 14, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(codeViewing.files, id: \.fileName) { commandFile in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: commandFile.fileName)
                                .font(DS.Typography.mono(size: 11))
                                .foregroundColor(DS.Colors.textTertiary)
                            ScrollView(.horizontal) {
                                Text(verbatim: commandFile.text)
                                    .font(DS.Typography.mono(size: 12))
                                    .foregroundColor(DS.Colors.textPrimary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                                    .padding(12)
                            }
                            .background(
                                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                                    .fill(DS.Colors.contrastTint.opacity(0.04))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                                    .stroke(DS.Colors.borderSubtle, lineWidth: 1)
                            )
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(DSButtonStyle(kind: .primary, size: .small))
                    .keyboardShortcut(.defaultAction)
                    .pointerCursor()
            }
        }
        .padding(20)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 420, idealHeight: 520)
    }
}
