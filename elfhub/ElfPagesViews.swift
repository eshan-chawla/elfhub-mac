//
//  ElfPagesViews.swift
//  elfhub
//
//  The Elf pages' parts that aren't the editor cards (those stay in
//  ElfHubViews):
//    - ElfPageHeader: avatar, name, a line, and the Settings (gear) button.
//    - ElfSettingsSheet: every setting of one Elf in a sheet, opened by the
//      gear or from the sidebar — the pages themselves are for chat and work.
//    - ElfFilesSection + ElfFilePreviewSheet: everything in an Elf's folder,
//      for auditing what it keeps and changes.
//    - MainElfCaptainPage: the main Elf's own page. It's the Elf in charge:
//      your other Elfs and what they're doing, the work it handed out, its
//      memory of you, and its files. It talks with you in the sidebar's chats
//      and never works in the background itself.
//

import AppKit
import SwiftUI

// MARK: - Header

struct ElfPageHeader<Trailing: View>: View {
    let elf: Elf
    let subtitle: String
    var avatarSize: CGFloat = 32
    @ViewBuilder let trailing: () -> Trailing

    /// The Elf's name: a main view's title beside a large avatar, a section heading beside a small one.
    @ViewBuilder
    private var elfNameHeading: some View {
        let elfName = elf.configuration.identity.name
        if avatarSize >= 48 {
            Text(elfName).dsDisplayHeading(size: DS.Typography.DisplaySize.mainViewTitle)
        } else {
            Text(elfName).font(DS.Typography.headingSmall)
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ElfAvatar(elf: elf, size: avatarSize)
            VStack(alignment: .leading, spacing: 2) {
                elfNameHeading
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            trailing()
        }
    }
}

/// The gear that opens an Elf's settings sheet.
struct ElfSettingsButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "gearshape")
                Text("Settings")
            }
        }
        .dsSecondaryButtonStyle(size: .small)
        .help("Identity, how it answers, soul, notes about you, skills, folders and export")
    }
}

// MARK: - Settings sheet

/// One Elf's settings in a sheet: the same cards as before, minus the work
/// (tasks and changes live on its page's Work view).
struct ElfSettingsSheet: View {
    @ObservedObject var companionManager: CompanionManager
    @StateObject private var elfEditor: ElfEditor
    let onOpenModelSettings: () -> Void
    let onElfDeleted: () -> Void

    @Environment(\.dismiss) private var dismiss

    init(
        companionManager: CompanionManager,
        elfIdentifier: String,
        onOpenModelSettings: @escaping () -> Void,
        onElfDeleted: @escaping () -> Void
    ) {
        self.companionManager = companionManager
        self.onOpenModelSettings = onOpenModelSettings
        self.onElfDeleted = onElfDeleted
        let elfManager = companionManager.elfManager
        _elfEditor = StateObject(wrappedValue: (try? ElfEditor(elfIdentifier: elfIdentifier, elfManager: elfManager))
            ?? ElfEditor(editingMainElfOf: elfManager))
    }

    var body: some View {
        VStack(spacing: 0) {
            ElfPageHeader(
                elf: elfEditor.elf,
                subtitle: elfEditor.isMainElf
                    ? String(localized: "Your main Elf's settings", comment: "Elf settings sheet: subtitle for the main Elf.")
                    : String(localized: "Settings", comment: "Elf settings sheet: subtitle for a side Elf.")
            ) {
                Button("Done") { dismiss() }
                    .dsPrimaryButtonStyle(size: .small)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            Divider().background(DS.Colors.borderSubtle)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ElfSettingsContent(
                        companionManager: companionManager,
                        elfEditor: elfEditor,
                        onOpenModelSettings: {
                            dismiss()
                            onOpenModelSettings()
                        },
                        onElfDeleted: {
                            dismiss()
                            onElfDeleted()
                        },
                        includesWorkSections: false
                    )
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 720, idealWidth: 760, minHeight: 560, idealHeight: 680)
        .background(DS.Colors.background)
        .buttonStyle(DSButtonStyle(kind: .secondary, size: .small))
        .tint(DS.Colors.controlTint)
    }
}

/// Which Elf's settings sheet is open (for `.sheet(item:)`).
struct ElfSettingsRequest: Identifiable, Equatable {
    let elfIdentifier: String
    var id: String { elfIdentifier }
}

// MARK: - Files

/// Everything in an Elf's folder, grouped by folder, newest first — so you
/// can see exactly what it keeps. Files it changed recently are marked.
struct ElfFilesSection: View {
    @ObservedObject var elfEditor: ElfEditor

    @State private var fileEntries: [ElfFileEntry] = []
    @State private var latestChangeDateByPath: [String: Date] = [:]
    @State private var collapsedFolderPaths: Set<String> = []
    @State private var previewedFileEntry: ElfFileEntry?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                LayerFieldLabel(text: String(localized: "Files", comment: "Elf page: heading of the Files card."))
                Spacer()
                Button("Show in Finder") { elfEditor.revealHomeInFinder() }
                    .dsGhostButtonStyle(size: .small)
            }
            Text("Everything in \(elfEditor.elf.configuration.identity.name)'s folder on this Mac. Click a file to read it.")
                .font(DS.Typography.small)
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            if fileEntries.isEmpty {
                Text("No files yet. Files this Elf writes show up here.")
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textTertiary)
                    .padding(.vertical, 4)
            }

            ForEach(ElfFileEntry.groupedByFolder(fileEntries), id: \.folderPath) { folderGroup in
                folderGroupView(folderPath: folderGroup.folderPath, fileEntries: folderGroup.fileEntries)
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reload() }
        .onChange(of: elfEditor.elfFileCount) { _, _ in reload() }
        .sheet(item: $previewedFileEntry) { fileEntry in
            ElfFilePreviewSheet(elfHome: elfEditor.home, fileEntry: fileEntry)
        }
    }

    private func folderGroupView(folderPath: String, fileEntries: [ElfFileEntry]) -> some View {
        let isExpanded = !collapsedFolderPaths.contains(folderPath)
        return VStack(alignment: .leading, spacing: 2) {
            if !folderPath.isEmpty {
                Button {
                    if isExpanded { collapsedFolderPaths.insert(folderPath) } else { collapsedFolderPaths.remove(folderPath) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(DS.Typography.interface(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 10)
                        Image(systemName: "folder")
                        Text(folderPath + "/")
                            .font(DS.Typography.code)
                        Text("\(fileEntries.count)")
                            .font(DS.Typography.micro)
                            .foregroundColor(DS.Colors.textTertiary)
                        Spacer()
                    }
                    .foregroundColor(DS.Colors.textSecondary)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
            if isExpanded {
                ForEach(fileEntries) { fileEntry in
                    ElfFileRow(
                        fileEntry: fileEntry,
                        latestChangeDate: latestChangeDateByPath[fileEntry.path],
                        isIndented: !folderPath.isEmpty,
                        onOpen: { previewedFileEntry = fileEntry }
                    )
                }
            }
        }
    }

    private func reload() {
        fileEntries = elfEditor.home.fileEntries()
        var latestChangeDates: [String: Date] = [:]
        for changeLogEntry in ElfChangeLog(home: elfEditor.home).entries() {
            for changedPath in [changeLogEntry.path] + [changeLogEntry.renamedToPath].compactMap({ $0 }) {
                if latestChangeDates[changedPath].map({ $0 < changeLogEntry.date }) ?? true {
                    latestChangeDates[changedPath] = changeLogEntry.date
                }
            }
        }
        latestChangeDateByPath = latestChangeDates
    }
}

private struct ElfFileRow: View {
    let fileEntry: ElfFileEntry
    /// When the Elf last changed it through its tools, if it did.
    let latestChangeDate: Date?
    let isIndented: Bool
    let onOpen: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .foregroundColor(DS.Colors.textTertiary)
                Text(fileEntry.fileName)
                    .font(DS.Typography.bodyMedium)
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let latestChangeDate {
                    let relativeChangeDateText = latestChangeDate.formatted(.relative(presentation: .named))
                    DSStatusBadge(
                        text: String(
                            localized: "Changed by the Elf \(relativeChangeDateText)",
                            comment: "Elf page › Files: badge on a file the Elf changed, with when."
                        ),
                        tone: .neutral
                    )
                }
                Spacer(minLength: 8)
                Text(fileEntry.modifiedAt.formatted(.relative(presentation: .named)))
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textTertiary)
                Text(ByteCountFormatter.string(fromByteCount: fileEntry.byteCount, countStyle: .file))
                    .font(DS.Typography.small)
                    .monospacedDigit()
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(minWidth: 64, alignment: .trailing)
            }
            .padding(.leading, isIndented ? 22 : 0)
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .fill(isHovered ? DS.Colors.surface2 : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerCursor()
        .help(fileEntry.path)
    }
}

/// A file's text, read-only, with Show in Finder.
struct ElfFilePreviewSheet: View {
    let elfHome: ElfHome
    let fileEntry: ElfFileEntry

    @Environment(\.dismiss) private var dismiss

    /// Long files show their start, like read_file's first page.
    private static let previewCharacterLimit = 20_000

    private var fileURL: URL? {
        try? elfHome.resolvedURLInsideHome(fileEntry.path)
    }

    private var previewText: String {
        guard let fileURL, let fileData = try? Data(contentsOf: fileURL) else {
            return String(localized: "This file can't be read.", comment: "Elf file preview: the file couldn't be read.")
        }
        guard let fileText = String(data: fileData, encoding: .utf8) else {
            let fileSizeText = ByteCountFormatter.string(fromByteCount: fileEntry.byteCount, countStyle: .file)
            return String(
                localized: "This isn't a text file (\(fileSizeText)).",
                comment: "Elf file preview: the file isn't text; shows its size."
            )
        }
        guard fileText.count > Self.previewCharacterLimit else { return fileText }
        return String(fileText.prefix(Self.previewCharacterLimit)) + "\n\n" + String(
            localized: "… (open it in Finder for the rest)",
            comment: "Elf file preview: added after a long file's start."
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(fileEntry.fileName)
                        .font(DS.Typography.headingSmall)
                        .foregroundColor(DS.Colors.textPrimary)
                    Text(fileEntry.path)
                        .font(DS.Typography.code)
                        .foregroundColor(DS.Colors.textTertiary)
                }
                Spacer()
                Button("Show in Finder") {
                    if let fileURL { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }
                }
                .dsSecondaryButtonStyle(size: .small)
                Button("Done") { dismiss() }
                    .dsPrimaryButtonStyle(size: .small)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
            Divider().background(DS.Colors.borderSubtle)
            ScrollView {
                Text(previewText)
                    .font(DS.Typography.code)
                    .foregroundColor(DS.Colors.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
        }
        .frame(minWidth: 640, idealWidth: 720, minHeight: 480, idealHeight: 600)
        .background(DS.Colors.background)
    }
}

// MARK: - The main Elf's page

/// The Elf in charge: it talks with you (its chats are in the sidebar),
/// keeps its memory of you, and hands longer work to your other Elfs.
struct MainElfCaptainPage: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var elfEditor: ElfEditor
    @ObservedObject private var elfManager: ElfManager
    @ObservedObject private var elfTaskScheduler: ElfTaskScheduler
    @ObservedObject private var mainElfMemoryKeeper: MainElfMemoryKeeper
    let onOpenElf: (String) -> Void
    let onOpenSettings: () -> Void
    let onStartNewChat: () -> Void

    @AppStorage(MainElfMemorySettings.isEnabledKey) private var buildsMemoryFromChats = true
    @State private var isShowingNewElfSheet = false

    init(
        companionManager: CompanionManager,
        elfEditor: ElfEditor,
        onOpenElf: @escaping (String) -> Void,
        onOpenSettings: @escaping () -> Void,
        onStartNewChat: @escaping () -> Void
    ) {
        self.companionManager = companionManager
        self.elfEditor = elfEditor
        self.elfManager = companionManager.elfManager
        self.elfTaskScheduler = companionManager.elfTaskScheduler
        self.mainElfMemoryKeeper = companionManager.mainElfMemoryKeeper
        self.onOpenElf = onOpenElf
        self.onOpenSettings = onOpenSettings
        self.onStartNewChat = onStartNewChat
    }

    private var sideElfs: [Elf] {
        elfManager.elfs.filter { $0.id != ElfManager.mainElfIdentifier }
    }

    private var handedOutTasks: [ElfTask] {
        Array(elfTaskScheduler.tasks.filter(\.wasAssignedByMainElf).reversed().prefix(10))
    }

    var body: some View {
        MainAppPage {
            ElfPageHeader(
                elf: elfEditor.elf,
                subtitle: String(
                    localized: "Your main Elf. It talks with you, remembers what matters to you, and hands longer work to your other Elfs.",
                    comment: "Main Elf page: subtitle."
                ),
                avatarSize: 48
            ) {
                HStack(spacing: 8) {
                    ElfSettingsButton(action: onOpenSettings)
                    Button("New chat", action: onStartNewChat)
                        .dsPrimaryButtonStyle(size: .small)
                }
            }
            .padding(.bottom, 4)

            yourElfsCard
                .mainAppCard()
            handedOutCard
                .mainAppCard()
            ElfSchedulesSection(
                elfIdentifier: elfEditor.elf.id,
                elfName: elfEditor.elf.configuration.identity.name,
                elfHome: elfEditor.elf.home,
                elfScheduleRunner: companionManager.elfScheduleRunner,
                elfTaskScheduler: companionManager.elfTaskScheduler,
                onOpenGeneralSettings: { companionManager.showMainWindow(section: .settings(.general)) }
            )
                .mainAppCard()
            memoryCard
                .mainAppCard()
            ElfFilesSection(elfEditor: elfEditor)
                .mainAppCard()
            ElfChangesSection(elfEditor: elfEditor)
                .mainAppCard()
        }
        .onAppear { elfEditor.reload() }
        .sheet(isPresented: $isShowingNewElfSheet) {
            NewElfSheet(elfManager: elfManager, onCreated: { createdElf in onOpenElf(createdElf.id) })
        }
    }

    // MARK: Your Elfs

    private var yourElfsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                LayerFieldLabel(text: String(localized: "Your Elfs", comment: "Main Elf page: heading of the side Elfs card."))
                Spacer()
                Button("Add an Elf") { isShowingNewElfSheet = true }
                    .dsGhostButtonStyle(size: .small)
            }
            if sideElfs.isEmpty {
                Text("No other Elfs yet. Add one, and \(elfEditor.elf.configuration.identity.name) can hand it longer work.")
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(sideElfs) { sideElf in
                ElfRosterStatusRow(
                    elf: sideElf,
                    currentTask: ElfTaskScheduler.taskToShowOnTheRoster(forElfIdentifier: sideElf.id, among: elfTaskScheduler.tasks),
                    onOpen: { onOpenElf(sideElf.id) }
                )
            }
        }
    }

    // MARK: Handed out

    private var handedOutCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            LayerFieldLabel(text: String(localized: "Handed out", comment: "Main Elf page: heading of the handed-out work card."))
            Text("Longer work \(elfEditor.elf.configuration.identity.name) gave your other Elfs, newest first. It tells you when each is done.")
                .font(DS.Typography.small)
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            if handedOutTasks.isEmpty {
                Text("Nothing handed out yet. Work your main Elf gives to other Elfs shows up here.")
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textTertiary)
                    .padding(.vertical, 2)
            }
            ForEach(handedOutTasks) { handedOutTask in
                VStack(alignment: .leading, spacing: 4) {
                    if let assignedElf = elfManager.elf(withIdentifier: handedOutTask.elfIdentifier) {
                        HStack(spacing: 6) {
                            ElfAvatar(elf: assignedElf, size: 20)
                            Text("To \(assignedElf.configuration.identity.name)")
                                .font(DS.Typography.smallMedium)
                                .foregroundColor(DS.Colors.textSecondary)
                        }
                    }
                    ElfTaskRow(elfTask: handedOutTask, elfTaskScheduler: elfTaskScheduler)
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: Memory

    private var memoryCard: some View {
        let userNotesSections = UserNotesSections(userNotesText: elfEditor.profileText)
        let keeperWrittenLines = mainElfMemoryKeeper.memoryState.keeperWrittenLines
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                LayerFieldLabel(text: String(localized: "Memory", comment: "Main Elf page: heading of the Memory card."))
                Spacer()
                if buildsMemoryFromChats {
                    Button(
                        mainElfMemoryKeeper.isUpdating
                            ? String(localized: "Updating…", comment: "Main Elf page › Memory: button while memory updates.")
                            : String(localized: "Update memory now", comment: "Main Elf page › Memory: button to update memory.")
                    ) {
                        Task {
                            await mainElfMemoryKeeper.updateNow()
                            elfEditor.reload()
                        }
                    }
                    .dsSecondaryButtonStyle(size: .small)
                    .disabled(mainElfMemoryKeeper.isUpdating || mainElfMemoryKeeper.isMemoryFull)
                }
                Button("Edit") { onOpenSettings() }
                    .dsGhostButtonStyle(size: .small)
            }

            Text(memoryStatusLine)
                .font(DS.Typography.small)
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            // The user pressed Update memory now and a spend limit held it back: say why nothing changed.
            if buildsMemoryFromChats, let updateNowStopReason = mainElfMemoryKeeper.updateNowStopReason {
                Text("Not updated: \(ScreenAgentReport.reasonAsSentence(updateNowStopReason))")
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !buildsMemoryFromChats {
                HStack(spacing: 8) {
                    DSStatusBadge(text: String(
                        localized: "Off",
                        comment: "Main Elf page › Memory: badge when memory is off."
                    ), tone: .neutral)
                    Button("Turn on") { buildsMemoryFromChats = true }
                        .dsGhostButtonStyle(size: .small)
                }
            } else if mainElfMemoryKeeper.isMemoryFull {
                VStack(alignment: .leading, spacing: 6) {
                    DSStatusBadge(text: String(
                        localized: "Memory full",
                        comment: "Main Elf page › Memory: badge when memory is full."
                    ), tone: .warning)
                    Text("New chats aren't added. Press Edit and remove notes you no longer need.")
                        .font(DS.Typography.small)
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if mainElfMemoryKeeper.hasRepeatedFailures {
                VStack(alignment: .leading, spacing: 6) {
                    DSStatusBadge(
                        text: String(localized: "Couldn't update", comment: "Main Elf page › Memory: badge after repeated failures."),
                        tone: .warning
                    )
                    Text("Check your model in Settings › Models.")
                        .font(DS.Typography.small)
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            memorySection(
                title: String(localized: "About you", comment: "Main Elf page › Memory: section heading."),
                lines: userNotesSections.aboutYouLines,
                keeperWrittenLines: keeperWrittenLines,
                emptyText: String(
                    localized: "Nothing yet. It notes what you tell it about yourself.",
                    comment: "Main Elf page › Memory: About you section is empty."
                )
            )
            memorySection(
                title: String(localized: "What you've talked about", comment: "Main Elf page › Memory: section heading."),
                lines: userNotesSections.talkedAboutLines,
                keeperWrittenLines: keeperWrittenLines,
                emptyText: String(
                    localized: "Nothing yet. Each chat is added half an hour after it goes quiet.",
                    comment: "Main Elf page › Memory: talked-about section is empty."
                )
            )
            if !userNotesSections.otherLines.isEmpty {
                memorySection(
                    title: String(localized: "Other notes", comment: "Main Elf page › Memory: section heading."),
                    lines: userNotesSections.otherLines,
                    keeperWrittenLines: keeperWrittenLines,
                    emptyText: ""
                )
            }
        }
    }

    private var memoryStatusLine: String {
        guard buildsMemoryFromChats else {
            let elfName = elfEditor.elf.configuration.identity.name
            return String(
                localized: "Memory is off: \(elfName) keeps only notes it writes itself.",
                comment: "Main Elf page › Memory: status line when memory is off."
            )
        }
        guard let lastUpdate = mainElfMemoryKeeper.memoryState.lastUpdate else {
            return String(
                localized: "Not updated yet. Half an hour after a chat goes quiet, it's added here (sent once to your model).",
                comment: "Main Elf page › Memory: status line before the first update."
            )
        }
        let relativeUpdateDateText = lastUpdate.date.formatted(.relative(presentation: .named))
        guard let conversationTitle = lastUpdate.conversationTitle else {
            return String(
                localized: "Last updated \(relativeUpdateDateText) from a chat.",
                comment: "Main Elf page › Memory: when memory was last updated, from an untitled chat."
            )
        }
        return String(
            localized: "Last updated \(relativeUpdateDateText) from \u{201C}\(conversationTitle)\u{201D}.",
            comment: "Main Elf page › Memory: when memory was last updated, and from which chat."
        )
    }

    /// What the tooltip on a memory line says about where it came from: the chat, the day and,
    /// when the keeper wrote the line and it is still exactly as written, what the user said.
    /// A line the user edited no longer matches its record, so it falls back to its comment.
    static func hoverText(for line: UserNotesLine, keeperWrittenLines: [String: MainElfMemoryLineRecord], locale: Locale) -> String? {
        if let record = keeperWrittenLines[MainElfMemoryEditor.lineHash(line.rawLine)] {
            let dateText = record.date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale))
            let titleText = line.source?.conversationTitle ?? record.conversationTitle
            let quote = record.quote
            if let titleText {
                return String(
                    localized: "From \u{201C}\(titleText)\u{201D}, \(dateText) \u{2014} you said \u{201C}\(quote)\u{201D}",
                    comment: "Memory line tooltip: the chat it came from, the day, and the user's words."
                )
            }
            return String(
                localized: "From a chat, \(dateText) \u{2014} you said \u{201C}\(quote)\u{201D}",
                comment: "Memory line tooltip: an untitled chat, the day, and the user's words."
            )
        }
        guard let source = line.source else { return nil }
        let sourceDateText = source.dateText
        if let conversationTitle = source.conversationTitle {
            return String(
                localized: "From \u{201C}\(conversationTitle)\u{201D}, \(sourceDateText)",
                comment: "Memory line tooltip: the chat it came from and the day."
            )
        }
        return String(localized: "From a chat, \(sourceDateText)", comment: "Memory line tooltip: an untitled chat and the day.")
    }

    private func memorySection(title: String, lines: [UserNotesLine], keeperWrittenLines: [String: MainElfMemoryLineRecord], emptyText: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(DS.Typography.smallMedium)
                .foregroundColor(DS.Colors.textSecondary)
            if lines.isEmpty {
                Text(emptyText)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                let lineText = Text(line.text)
                    .font(DS.Typography.body)
                    .foregroundColor(DS.Colors.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                // A tooltip only when there is a source to tell; the line itself is not an action.
                if let hoverText = Self.hoverText(for: line, keeperWrittenLines: keeperWrittenLines, locale: .current) {
                    lineText.help(hoverText)
                } else {
                    lineText
                }
            }
        }
    }
}

/// A memory line for display: its text without the list marker and the trailing source
/// comment, the line as written (the key of the keeper's record of it), and that comment.
nonisolated struct UserNotesLine: Equatable {
    let text: String
    let rawLine: String
    let source: UserNotesLineSource?
}

nonisolated struct UserNotesLineSource: Equatable {
    let conversationTitle: String?
    let dateText: String

    /// Only a comment at the very end of the line, in one of the two forms the keeper writes:
    /// `<!-- from “Title”, yyyy-MM-dd -->` or `<!-- from a chat, yyyy-MM-dd -->`.
    static func parsingTrailingComment(of displayedLine: String) -> (textWithoutComment: String, source: UserNotesLineSource)? {
        guard displayedLine.hasSuffix("-->"), let commentStart = displayedLine.range(of: "<!-- from ", options: .backwards) else { return nil }
        let commentBody = String(displayedLine[commentStart.upperBound...].dropLast(3)).trimmingCharacters(in: .whitespaces)
        let textWithoutComment = String(displayedLine[..<commentStart.lowerBound]).trimmingCharacters(in: .whitespaces)
        guard !textWithoutComment.isEmpty, !commentBody.contains("<!--"), commentBody.count >= 10 else { return nil }
        let dateText = String(commentBody.suffix(10))
        guard dateText.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        let beforeDate = commentBody.dropLast(10)
        guard beforeDate.hasSuffix(", ") else { return nil }
        let titlePart = String(beforeDate.dropLast(2))
        if titlePart == "a chat" {
            return (textWithoutComment, UserNotesLineSource(conversationTitle: nil, dateText: dateText))
        }
        guard titlePart.hasPrefix("\u{201C}"), titlePart.hasSuffix("\u{201D}"), titlePart.count >= 2 else { return nil }
        let title = String(titlePart.dropFirst().dropLast())
        return (textWithoutComment, UserNotesLineSource(conversationTitle: title, dateText: dateText))
    }
}

/// user.md split for display: the two memory sections and anything else
/// the Elf wrote. Lines keep their text, without list markers or source comments.
nonisolated struct UserNotesSections: Equatable {
    var aboutYouLines: [UserNotesLine] = []
    var talkedAboutLines: [UserNotesLine] = []
    var otherLines: [UserNotesLine] = []

    init(userNotesText: String) {
        enum CurrentSection { case other, aboutYou, talkedAbout }
        var currentSection = CurrentSection.other
        // Swift reads "\r\n" as one Character, so a Windows-style file would never split on "\n".
        let normalizedUserNotesText = userNotesText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for rawLine in normalizedUserNotesText.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmedLine = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmedLine.hasPrefix("#") {
                switch trimmedLine {
                case MainElfMemoryPlanner.aboutYouHeading: currentSection = .aboutYou
                case MainElfMemoryPlanner.talkedAboutHeading: currentSection = .talkedAbout
                default: if trimmedLine.hasPrefix("## ") { currentSection = .other }
                }
                continue
            }
            var displayedLine = trimmedLine
            for listMarker in ["- ", "* "] where displayedLine.hasPrefix(listMarker) {
                displayedLine = String(displayedLine.dropFirst(listMarker.count))
            }
            guard !displayedLine.isEmpty else { continue }
            let parsedComment = UserNotesLineSource.parsingTrailingComment(of: displayedLine)
            let memoryLine = UserNotesLine(
                text: parsedComment?.textWithoutComment ?? displayedLine,
                rawLine: trimmedLine,
                source: parsedComment?.source
            )
            switch currentSection {
            case .aboutYou: aboutYouLines.append(memoryLine)
            case .talkedAbout: talkedAboutLines.append(memoryLine)
            case .other: otherLines.append(memoryLine)
            }
        }
    }
}

/// One of your other Elfs on the main Elf's page: what it's doing now.
private struct ElfRosterStatusRow: View {
    let elf: Elf
    let currentTask: ElfTask?
    let onOpen: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                ElfAvatar(elf: elf, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(elf.configuration.identity.name)
                        .font(DS.Typography.bodyMedium)
                        .foregroundColor(DS.Colors.textPrimary)
                    Text(
                        currentTask?.displayTitle
                            ?? (elf.configuration.identity.description.isEmpty
                                ? String(
                                    localized: "Nothing to do right now.",
                                    comment: "Elf row: shown when the Elf has no task or description."
                                )
                                : elf.configuration.identity.description)
                    )
                        .font(DS.Typography.small)
                        .foregroundColor(DS.Colors.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 8)
                statusBadge
                Image(systemName: "chevron.right")
                    .font(DS.Typography.interface(size: 10, weight: .semibold))
                    .foregroundColor(DS.Colors.textTertiary)
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .fill(isHovered ? DS.Colors.surface2 : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerCursor()
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch currentTask?.status {
        case .running?: DSStatusBadge(text: String(localized: "Working", comment: "Elf row badge: the Elf is working."), tone: .info)
        // The same words as each task's own row (ElfTaskRow).
        case .needsInput?:
            DSStatusBadge(text: String(
                localized: "Has a question",
                comment: "Elf row badge: the Elf has a question."
            ), tone: .warning)
        case .queued?:
            DSStatusBadge(text: String(
                localized: "Waiting to start",
                comment: "Elf row badge: the task waits to start."
            ), tone: .neutral)
        default: DSStatusBadge(text: String(localized: "Idle", comment: "Elf row badge: the Elf is idle."), tone: .neutral)
        }
    }
}
