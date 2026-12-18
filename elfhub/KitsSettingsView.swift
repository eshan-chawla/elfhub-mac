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
    static func sourceLabel(_ kitSource: KitSource) -> String {
        switch kitSource {
        case .builtIn: return "Comes with elfhub"
        case .official: return "Official, from elfhub's registry"
        case .thirdParty: return "Imported"
        case .madeByElf: return "Made by an Elf"
        }
    }

    /// The kit's check, as a short badge and a line under it.
    static func checkStatus(trust: KitTrust, isChecking: Bool) -> (badge: String, tone: DSStatusTone, detail: String?) {
        if isChecking { return ("Checking…", .info, nil) }
        switch trust {
        case .elfhubsOwn:
            return ("elfhub's own", .neutral, nil)
        case let .fromOfficialRegistry(officialRecord):
            return ("Official", .success, "From elfhub's registry, reviewed by its maintainer: version \(officialRecord.version), added \(officialRecord.addedDate.formatted(date: .abbreviated, time: .omitted)).")
        case let .passedCheck(auditRecord):
            return ("Passed its check", .success, "\(auditRecord.reason) Checked by \(auditRecord.auditor), \(auditRecord.date.formatted(date: .abbreviated, time: .omitted)).")
        case let .failedCheck(auditRecord):
            return ("Didn't pass", .danger, "\(auditRecord.reason) Its commands don't run until it's changed and checked again.")
        case .needsCheck:
            return ("Not checked yet", .warning, "It's checked before an Elf first uses it, or now with Check now.")
        }
    }

    /// "Improved by your Elfs: added “send message”, and 2 more changes."
    static func elfChangesText(_ elfChanges: [KitElfChange]) -> String? {
        guard let latestChange = elfChanges.last else { return nil }
        let earlierChangeCount = elfChanges.count - 1
        let latestText = "\(latestChange.summary) (\(latestChange.date.formatted(date: .abbreviated, time: .omitted)))"
        guard earlierChangeCount > 0 else { return "Improved by your Elfs: \(latestText)." }
        return "Improved by your Elfs: \(latestText), and \(earlierChangeCount) earlier change\(earlierChangeCount == 1 ? "" : "s")."
    }

    static func runCountText(_ runStats: KitCommandRunStats?) -> String {
        guard let runStats, runStats.successfulRuns + runStats.failedRuns > 0 else { return "never run" }
        let runCount = runStats.successfulRuns + runStats.failedRuns
        var runText = "\(runCount) run\(runCount == 1 ? "" : "s")"
        if runStats.failedRuns > 0 { runText += ", \(runStats.failedRuns) didn't work" }
        return runText + (runStats.isProven ? " · proven" : "")
    }
}

/// One kit as the page shows it, read fresh from the library.
private struct KitSettingsEntry: Identifiable {
    let kit: Kit
    let trust: KitTrust
    let runStatsByCommandSlug: [String: KitCommandRunStats]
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
    let fileName: String
    let text: String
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
            title: "Learning",
            caption: "How your Elfs get faster at jobs you ask for again."
        ) {
            SettingsToggleRow(
                iconName: "sparkles",
                title: "Learn kit commands as Elfs work",
                detail: learnsCommandsAutomatically
                    ? "Elfs save repeat jobs as kit commands and fix them without asking."
                    : "Elfs save and fix commands only when you ask.",
                info: "On: when an Elf finishes a job that could come back (uploading a file, reading a page), it saves it as a kit command without being asked. When a command fails or misses part of a list, it's fixed in the background after your request is done (it may use your browser briefly), and the chat says when the kit was updated. Each one is checked before it's kept. Off: Elfs save and fix commands only when you ask.",
                isOn: $learnsCommandsAutomatically
            )
        }

        SettingsSection(
            title: "Your kits",
            caption: "Commands run without asking; screen ones need action mode. None type passwords.",
            info: "Shared by every Elf. Elfs run a kit's commands without asking each time; ones that act on your screen need action mode on, and none ever types a password.",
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
                "Delete \(kitPendingDeletion?.name ?? "this kit")?",
                isPresented: Binding(get: { kitPendingDeletion != nil }, set: { if !$0 { kitPendingDeletion = nil } }),
                titleVisibility: .visible
            ) {
                Button("Move to Trash", role: .destructive) {
                    if let kitPendingDeletion { delete(kitPendingDeletion) }
                    kitPendingDeletion = nil
                }
            } message: {
                Text(kitPendingDeletion?.source == .official
                     ? "Its folder goes to the Trash, so you can still get it back from there. Elfs stop seeing it straight away, and the daily update won't add it back (Add under Official kits does)."
                     : "Its folder goes to the Trash, so you can still get it back from there. Elfs stop seeing it straight away.")
            }
            .confirmationDialog(
                "Publish \(kitPendingPublishing?.name ?? "this kit") to elfhub's registry?",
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
        let code = command.kind.codeFileName == nil ? nil : kitLibrary.readScript(of: commandReference)
        viewedCommandCode = KitCommandCodeViewing(
            title: "\(kit.name) › \(command.name)",
            fileName: code == nil ? KitCommand.fileName : (command.kind.codeFileName ?? KitCommand.scriptFileName),
            text: code ?? command.markdown
        )
    }

    private func reloadKits() {
        let turnedOffKitSlugs = kitLibrary.turnedOffKitSlugs()
        let builtInKitSlugs = Set(BuiltInKits.all.map(\.slug))
        kitEntries = kitLibrary.readKits().map { kit in
            KitSettingsEntry(
                kit: kit,
                trust: kitLibrary.trust(forKitSlug: kit.slug),
                runStatsByCommandSlug: kitLibrary.runStats(forKitSlug: kit.slug),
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
            statusMessage = "Couldn't turn \(kit.name) \(turnedOn ? "on" : "off"): \(error.localizedDescription)"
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
                statusMessage = "\(kit.name) couldn't be checked: \(reason)"
            }
            companionManager.noteKitLibraryChanged()
        }
    }

    /// Saves the kit as a .kit, shows it in Finder and opens GitHub's
    /// upload page for the registry's submissions in the user's browser.
    private func publish(_ kit: Kit) {
        guard let exportedURL = export(kit) else { return }
        NSWorkspace.shared.open(KitRegistryLocation.submissionPageURL)
        statusMessage = "Saved \(exportedURL.lastPathComponent). On the GitHub page that just opened, drag it in and press Propose changes."
    }

    @discardableResult
    private func export(_ kit: Kit) -> URL? {
        let savePanel = NSSavePanel()
        savePanel.title = "Export kit"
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
            statusMessage = "Exported \(kit.name) to \(destinationURL.lastPathComponent)."
            NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
            return destinationURL
        } catch {
            statusMessage = "Couldn't export \(kit.name): \(error.localizedDescription)"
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
            statusMessage = "Moved \(kit.name) to the Trash."
        } catch {
            statusMessage = "Couldn't delete \(kit.name): \(error.localizedDescription)"
        }
        companionManager.noteKitLibraryChanged()
    }

    private func chooseKitToImport() {
        let openPanel = NSOpenPanel()
        openPanel.title = "Import a kit"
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
                Text(kit.name)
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
                    .help(kitEntry.isTurnedOn ? "Turn off: Elfs stop seeing \(kit.name)" : "Turn on: Elfs can use \(kit.name)")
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
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(command.signatureForIndex)
                            .font(DS.Typography.mono(size: 11))
                            .foregroundColor(DS.Colors.textPrimary)
                        Text("\(command.kind.displayName) · \(KitSettingsText.runCountText(kitEntry.runStatsByCommandSlug[command.slug]))")
                            .font(DS.Typography.interface(size: 11))
                            .foregroundColor(DS.Colors.textTertiary)
                        Button(command.kind.codeFileName == nil ? "View" : "View code") { onViewCode(command) }
                            .buttonStyle(.link)
                            .font(DS.Typography.interface(size: 11))
                            .help("See \(command.name) as it is now")
                            .pointerCursor()
                    }
                    .help(command.description)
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
        if !kit.version.isEmpty { detailParts.append("version \(kit.version)") }
        if !kit.author.isEmpty { detailParts.append("by \(kit.author)") }
        if !kitEntry.isTurnedOn { detailParts.append("turned off") }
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
                    previewLine("No commands")
                }
                previewLine("\(importPreview.fileCount) file\(importPreview.fileCount == 1 ? "" : "s") in all")
                if importPreview.wasRenamed {
                    previewLine("Added as \(importPreview.installSlug), since a kit with its name is already here")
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
            VStack(alignment: .leading, spacing: 2) {
                Text(codeViewing.title)
                    .font(DS.Typography.interface(size: 14, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                Text(codeViewing.fileName)
                    .font(DS.Typography.mono(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
            }
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: codeViewing.text)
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
