//
//  ElfProfileSheet.swift
//  elfhub
//
//  One Elf's profile, opened from the switcher's gear: everything about it in
//  one sheet, in a fixed order (`ElfProfileSection`) — About, Model and voice,
//  Memory (its user.md and its "From earlier conversations" summary, each
//  editable, with its own Update memory now), Files, Skills, Schedules,
//  Background work (its sessions with Stop, Tell it… and Continue), Permissions
//  (tool switches, folders, Always allow), Changes, then Clear history…
//  (asks first, refused while a turn runs), Export and Delete Elf.
//

import SwiftUI
import os

// MARK: - Sections

/// The profile's sections, in the order the sheet shows them.
enum ElfProfileSection: String, CaseIterable, Identifiable {
    case about
    case modelAndVoice
    case memory
    case files
    case skills
    case schedules
    /// The Elf's background sessions: every control the old Work tab had (Stop, Tell it…, answer, Continue…, Delete…).
    case backgroundWork
    case permissions
    case changes
    /// Clear history…, Export and Delete Elf.
    case historyExportAndDelete

    var id: String { rawValue }

    var title: String {
        switch self {
        case .about: return String(localized: "About", comment: "Elf profile: section heading (name, look, how it answers, soul).")
        case .modelAndVoice: return String(localized: "Model and voice", comment: "Elf profile: section heading.")
        case .memory: return String(localized: "Memory", comment: "Elf profile: section heading.")
        case .files: return String(localized: "Files", comment: "Elf profile: section heading.")
        case .skills: return String(localized: "Skills", comment: "Elf profile: section heading.")
        case .schedules: return String(localized: "Schedules", comment: "Elf profile: section heading.")
        case .backgroundWork: return String(localized: "Background work", comment: "Elf profile: section heading (its background sessions).")
        case .permissions: return String(localized: "Permissions", comment: "Elf profile: section heading.")
        case .changes: return String(localized: "Changes", comment: "Elf profile: section heading.")
        case .historyExportAndDelete: return String(localized: "History, export and delete", comment: "Elf profile: section heading.")
        }
    }
}

/// Which Elf's profile is open, and the section to show first (a notification about its background work opens there).
struct ElfProfileRequest: Identifiable, Equatable {
    let elfIdentifier: String
    var sectionToShowFirst: ElfProfileSection?
    var id: String { elfIdentifier }
}

// MARK: - Clear history

/// What Clear history… offers: everything, or what's older than a day, a week or a month.
enum ElfHistoryClearChoice: String, CaseIterable, Identifiable {
    case everything
    case olderThanADay
    case olderThanAWeek
    case olderThanAMonth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .everything: return String(localized: "All of it", comment: "Elf profile › Clear history: clear every message.")
        case .olderThanADay: return String(localized: "Older than a day", comment: "Elf profile › Clear history: choice.")
        case .olderThanAWeek: return String(localized: "Older than a week", comment: "Elf profile › Clear history: choice.")
        case .olderThanAMonth: return String(localized: "Older than a month", comment: "Elf profile › Clear history: choice.")
        }
    }

    /// Messages before this moment are cleared; nil clears them all.
    func cutoffDate(now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .everything: return nil
        case .olderThanADay: return calendar.date(byAdding: .day, value: -1, to: now)
        case .olderThanAWeek: return calendar.date(byAdding: .day, value: -7, to: now)
        case .olderThanAMonth: return calendar.date(byAdding: .month, value: -1, to: now)
        }
    }
}

/// How a Clear history… went, said under its button.
enum ElfHistoryClearOutcome: Equatable {
    case cleared
    /// A reply or screen work runs, and could still be writing into what a clear empties.
    case refusedWhileWorkRuns
    case failed

    var explanation: String {
        switch self {
        case .cleared:
            return String(localized: "History cleared.", comment: "Elf profile › Clear history: done.")
        case .refusedWhileWorkRuns:
            return String(
                localized: "Not cleared: a reply is still running. Try again once it ends.",
                comment: "Elf profile › Clear history: refused while a turn runs."
            )
        case .failed:
            return String(localized: "The history couldn't be cleared. Try again.", comment: "Elf profile › Clear history: it failed.")
        }
    }
}

@MainActor
enum ElfHistoryClearing {
    /// Clears the Elf's history as chosen; never while a turn is under way.
    static func clear(
        _ clearChoice: ElfHistoryClearChoice,
        ofElf elfIdentifier: String,
        in textChatViewModel: TextChatViewModel,
        now: Date = Date()
    ) async -> ElfHistoryClearOutcome {
        guard !textChatViewModel.isAnyTurnUnderWay else { return .refusedWhileWorkRuns }
        let wasCleared = await textChatViewModel.clearHistory(ofElf: elfIdentifier, olderThan: clearChoice.cutoffDate(now: now))
        return wasCleared ? .cleared : .failed
    }
}

// MARK: - The sheet

struct ElfProfileSheet: View {
    @ObservedObject var companionManager: CompanionManager
    @StateObject private var elfEditor: ElfEditor
    let sectionToShowFirst: ElfProfileSection?
    let onOpenModelSettings: () -> Void
    let onElfDeleted: () -> Void

    @Environment(\.dismiss) private var dismiss

    init(
        companionManager: CompanionManager,
        elfIdentifier: String,
        sectionToShowFirst: ElfProfileSection? = nil,
        onOpenModelSettings: @escaping () -> Void,
        onElfDeleted: @escaping () -> Void
    ) {
        self.companionManager = companionManager
        self.sectionToShowFirst = sectionToShowFirst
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
                subtitle: elfEditor.elf.configuration.identity.description.isEmpty
                    ? String(localized: "Profile", comment: "Elf profile sheet: subtitle when the Elf has no description.")
                    : elfEditor.elf.configuration.identity.description
            ) {
                Button("Done") { dismiss() }
                    .dsPrimaryButtonStyle(size: .small)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            Divider().background(DS.Colors.borderSubtle)

            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(ElfProfileSection.allCases) { profileSection in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: DS.Spacing.xs) {
                                    Text(profileSection.title)
                                        .font(DS.Typography.headingSmall)
                                        .foregroundColor(DS.Colors.textPrimary)
                                    // What of the Elf reaches the language model, and where its files live.
                                    if profileSection == .about {
                                        SettingsInfoButton(explanation: Self.whatGoesToTheModelExplanation)
                                    }
                                }
                                sectionContent(profileSection)
                            }
                            .id(profileSection)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onAppear {
                    elfEditor.reload()
                    if let sectionToShowFirst {
                        scrollProxy.scrollTo(sectionToShowFirst, anchor: .top)
                    }
                }
            }
        }
        .frame(minWidth: 720, idealWidth: 760, minHeight: 560, idealHeight: 680)
        .background(DS.Colors.background)
        .buttonStyle(DSButtonStyle(kind: .secondary, size: .small))
        .tint(DS.Colors.controlTint)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            elfEditor.reload()
        }
    }

    static let whatGoesToTheModelExplanation = String(
        localized: "An Elf's soul, its skills and its notes about you go to your language model with every question it answers, like the rest of the conversation. They're plain files in the Elfs' home folders — edit them here or in any text editor.",
        comment: "Elf profile › About: info button explaining what of the Elf is sent to the language model."
    )

    @ViewBuilder
    private func sectionContent(_ profileSection: ElfProfileSection) -> some View {
        switch profileSection {
        case .about:
            ElfIdentitySection(elfEditor: elfEditor, elfManager: companionManager.elfManager)
                .mainAppCard()
            ElfBehaviourSection(elfEditor: elfEditor)
                .mainAppCard()
            ElfMarkdownFileSection(
                title: String(localized: "Soul", comment: "Elf settings: title of the soul.md editor."),
                fileName: "soul.md",
                explanation: String(
                    localized: "Instructions this Elf follows in every reply. Only you change this file — the Elf can suggest changes for you to approve.",
                    comment: "Elf settings: explanation of the soul.md editor."
                ),
                savedText: elfEditor.soulText,
                characterLimit: ElfHome.soulCharacterLimit,
                editorHeight: 240,
                onSave: { try elfEditor.saveSoul($0) },
                resetButtonTitle: String(localized: "Reset to the starter soul…", comment: "Elf settings: button resetting soul.md. Keep the “…”: the dialog swaps it for “?”."),
                resetConfirmationMessage: String(
                    localized: "This replaces \(ElfHome.soulFileName) with the soul a new Elf starts with.",
                    comment: "Elf settings: confirmation message before resetting soul.md. File names in the arguments (soul.md) are filled in by the app: never translated."
                ),
                onReset: { try elfEditor.resetSoulToStarter() }
            )
            .mainAppCard()
        case .modelAndVoice:
            ElfModelAndVoiceSummarySection(
                elfEditor: elfEditor,
                companionManager: companionManager,
                providerConfigurationStore: companionManager.providerConfigurationStore,
                mainElfName: companionManager.elfManager.mainElf.configuration.identity.name,
                onOpenModelSettings: {
                    dismiss()
                    onOpenModelSettings()
                }
            )
            .mainAppCard()
        case .memory:
            ElfMemorySection(companionManager: companionManager, elfEditor: elfEditor)
                .mainAppCard()
            if let movedOwnNotesPath = elfEditor.home.pathOfMovedSideElfUserNotes() {
                MovedOwnNotesNotice(movedOwnNotesPath: movedOwnNotesPath)
                    .mainAppCard()
            }
        case .files:
            ElfFilesSection(elfEditor: elfEditor)
                .mainAppCard()
            ElfHomeFolderSection(elfEditor: elfEditor)
                .mainAppCard()
        case .skills:
            ElfSkillsSection(elfEditor: elfEditor)
                .mainAppCard()
        case .schedules:
            ElfSchedulesSection(
                elfIdentifier: elfEditor.elf.id,
                elfName: elfEditor.elf.configuration.identity.name,
                elfHome: elfEditor.elf.home,
                elfScheduleRunner: companionManager.elfScheduleRunner,
                elfTaskScheduler: companionManager.elfTaskScheduler,
                onOpenGeneralSettings: {
                    dismiss()
                    companionManager.showMainWindow(section: .settings(.general))
                }
            )
            .mainAppCard()
        case .backgroundWork:
            ElfTasksSection(elfEditor: elfEditor, elfTaskScheduler: companionManager.elfTaskScheduler)
                .mainAppCard()
        case .permissions:
            ElfPermissionSwitchesSection(elfEditor: elfEditor)
                .mainAppCard()
            ElfFolderGrantsSection(elfEditor: elfEditor)
                .mainAppCard()
            // Effects the user chose "Always allow" for on an approval card, to take back.
            ElfAlwaysAllowedSection(home: elfEditor.home)
                .id(elfEditor.elf.id)
        case .changes:
            ElfChangesSection(elfEditor: elfEditor)
                .mainAppCard()
        case .historyExportAndDelete:
            ElfClearHistorySection(
                textChatViewModel: companionManager.textChatViewModel,
                elfIdentifier: elfEditor.elf.id,
                elfName: elfEditor.elf.configuration.identity.name
            )
            .mainAppCard()
            ElfExportSection(companionManager: companionManager, elfEditor: elfEditor)
                .mainAppCard()
            if !elfEditor.isMainElf {
                ElfDeleteSection(
                    companionManager: companionManager,
                    elfEditor: elfEditor,
                    textChatViewModel: companionManager.textChatViewModel,
                    onElfDeleted: {
                        dismiss()
                        onElfDeleted()
                    }
                )
                .mainAppCard()
            }
        }
    }
}

// MARK: - Memory

/// What the Elf keeps about the user: its memory's state with its own Update memory now, its notes (user.md) by section
/// with where each line came from, the user.md editor (through `ElfEditor`, so `ElfHome` writes it and `ElfChangeLog`
/// keeps it undoable), and the "From earlier conversations" summary of its older stream, saved as the user's own edit.
struct ElfMemorySection: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var elfEditor: ElfEditor

    @AppStorage(MainElfMemorySettings.isEnabledKey) private var buildsMemoryFromChats = true
    @State private var summaryText = ""
    @State private var hasLoadedSummary = false
    /// Why the summary couldn't be read: the editor stays off, so a save can't replace a summary the user never saw.
    @State private var summaryReadProblem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let memoryKeeper = companionManager.memoryKeeper(forElfWithIdentifier: elfEditor.elf.id) {
                ElfMemoryKeeperStatus(
                    memoryKeeper: memoryKeeper,
                    elfEditor: elfEditor,
                    buildsMemoryFromChats: $buildsMemoryFromChats
                )
            }
            ElfMarkdownFileSection(
                title: String(localized: "What this Elf knows about you", comment: "Elf settings: title of the user.md editor."),
                fileName: ElfHome.userNotesFileName,
                explanation: String(
                    localized: "Your preferences and what you've talked about, as this Elf noted them. Only this Elf reads and writes these notes. Edit or clear anything.",
                    comment: "Elf profile › Memory: explanation of the user.md editor."
                ),
                savedText: elfEditor.profileText,
                characterLimit: ElfHome.userNotesCharacterLimit,
                editorHeight: 140,
                onSave: { try elfEditor.saveProfile($0) },
                resetButtonTitle: String(localized: "Clear…", comment: "Main Elf settings: button clearing user.md. Keep the “…”: the dialog swaps it for “?”."),
                resetConfirmationMessage: String(
                    localized: "This deletes every note in \(ElfHome.userNotesFileName).",
                    comment: "Main Elf settings: confirmation message before clearing user.md. File names in the arguments (user.md) are filled in by the app: never translated."
                ),
                onReset: { try elfEditor.clearProfile() }
            )
            Divider().background(DS.Colors.borderSubtle)
            ElfMarkdownFileSection(
                title: String(localized: "From earlier conversations", comment: "Elf profile › Memory: title of the stream summary editor."),
                fileName: "",
                explanation: String(
                    localized: "A summary of this Elf's older messages, which it reads instead of them. Your edits are kept when it adds more.",
                    comment: "Elf profile › Memory: explanation of the stream summary editor."
                ),
                savedText: summaryText,
                characterLimit: ElfStreamHistoryBuilder.maximumSummaryCharacters,
                editorHeight: 120,
                onSave: { _ in },
                resetButtonTitle: String(localized: "Clear summary…", comment: "Elf profile › Memory: button clearing the stream summary. Keep the “…”: the dialog swaps it for “?”."),
                resetConfirmationMessage: String(
                    localized: "This empties the summary of earlier conversations. The messages themselves stay.",
                    comment: "Elf profile › Memory: confirmation before clearing the stream summary."
                ),
                onReset: {},
                saveAsynchronously: { editedSummaryText in await saveSummary(editedSummaryText) },
                resetAsynchronously: { await saveSummary("") }
            )
            .disabled(!hasLoadedSummary)
            if let summaryReadProblem {
                Text(summaryReadProblem)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.destructiveText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: elfEditor.elf.id) { await loadSummary() }
    }

    /// The summary as stored, "" when there is none yet, or nil when it couldn't be read.
    static func readSummaryText(elfIdentifier: String, streamLibrary: ElfStreamLibrary) async -> String? {
        do {
            let storedSummary: ElfStreamSummary? = try await streamLibrary.perform(onStreamOf: elfIdentifier) { store in
                try await store.summary()
            }
            return storedSummary?.text ?? ""
        } catch {
            companionLogger.error("An Elf's conversation summary couldn't be read: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Saves the user's edit; nil when it was saved, else what the editor says (the typed text stays in it).
    static func saveEditedSummary(
        _ editedSummaryText: String,
        elfIdentifier: String,
        elfStreamSummarizer: ElfStreamSummarizer
    ) async -> String? {
        let wasSaved = await elfStreamSummarizer.saveUserEditedSummary(editedSummaryText, elfIdentifier: elfIdentifier)
        return wasSaved ? nil : String(
            localized: "Couldn't save the summary. Your text is still here: try again.",
            comment: "Elf profile › Memory: the edited summary of earlier conversations couldn't be saved."
        )
    }

    private func loadSummary() async {
        hasLoadedSummary = false
        summaryReadProblem = nil
        guard let storedSummaryText = await Self.readSummaryText(
            elfIdentifier: elfEditor.elf.id,
            streamLibrary: companionManager.textChatViewModel.streamLibrary
        ) else {
            summaryReadProblem = String(
                localized: "Couldn't read the summary, so it can't be edited now. Close the profile and open it again to retry.",
                comment: "Elf profile › Memory: the summary of earlier conversations couldn't be read; its editor stays off."
            )
            return
        }
        summaryText = storedSummaryText
        hasLoadedSummary = true
    }

    private func saveSummary(_ editedSummaryText: String) async -> String? {
        let elfIdentifier = elfEditor.elf.id
        if let saveProblem = await Self.saveEditedSummary(
            editedSummaryText,
            elfIdentifier: elfIdentifier,
            elfStreamSummarizer: companionManager.elfStreamSummarizer
        ) {
            return saveProblem
        }
        // Shows what was kept (trimmed, within the cap).
        if let savedSummaryText = await Self.readSummaryText(
            elfIdentifier: elfIdentifier,
            streamLibrary: companionManager.textChatViewModel.streamLibrary
        ) {
            summaryText = savedSummaryText
        }
        return nil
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
}

/// The memory keeper's line for one Elf: when it last updated, its own Update memory now, and why it can't add more.
private struct ElfMemoryKeeperStatus: View {
    @ObservedObject var memoryKeeper: MainElfMemoryKeeper
    @ObservedObject var elfEditor: ElfEditor
    @Binding var buildsMemoryFromChats: Bool

    var body: some View {
        let userNotesSections = UserNotesSections(userNotesText: elfEditor.profileText)
        let keeperWrittenLines = memoryKeeper.memoryState.keeperWrittenLines
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(memoryStatusLine)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if buildsMemoryFromChats {
                    Button(
                        memoryKeeper.isUpdating
                            ? String(localized: "Updating…", comment: "Main Elf page › Memory: button while memory updates.")
                            : String(localized: "Update memory now", comment: "Main Elf page › Memory: button to update memory.")
                    ) {
                        Task {
                            await memoryKeeper.updateNow()
                            elfEditor.reload()
                        }
                    }
                    .dsSecondaryButtonStyle(size: .small)
                    .disabled(memoryKeeper.isUpdating || memoryKeeper.isMemoryFull)
                    .pointerCursor(isEnabled: !(memoryKeeper.isUpdating || memoryKeeper.isMemoryFull))
                } else {
                    DSStatusBadge(text: String(localized: "Off", comment: "Main Elf page › Memory: badge when memory is off."), tone: .neutral)
                    Button("Turn on") { buildsMemoryFromChats = true }
                        .dsGhostButtonStyle(size: .small)
                        .pointerCursor()
                }
            }

            // The user pressed Update memory now and a spend limit held it back: say why nothing changed.
            if buildsMemoryFromChats, let updateNowStopReason = memoryKeeper.updateNowStopReason {
                Text("Not updated: \(ScreenAgentReport.reasonAsSentence(updateNowStopReason))")
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if buildsMemoryFromChats, memoryKeeper.isMemoryFull {
                VStack(alignment: .leading, spacing: 6) {
                    DSStatusBadge(text: String(localized: "Memory full", comment: "Main Elf page › Memory: badge when memory is full."), tone: .warning)
                    Text(String(
                        localized: "New chats aren't added. Remove notes you no longer need in the editor below.",
                        comment: "Elf profile › Memory: under the Memory full badge."
                    ))
                        .font(DS.Typography.small)
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if buildsMemoryFromChats, memoryKeeper.hasRepeatedFailures {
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

            memoryLines(
                title: String(localized: "About you", comment: "Main Elf page › Memory: section heading."),
                lines: userNotesSections.aboutYouLines,
                keeperWrittenLines: keeperWrittenLines
            )
            memoryLines(
                title: String(localized: "What you've talked about", comment: "Main Elf page › Memory: section heading."),
                lines: userNotesSections.talkedAboutLines,
                keeperWrittenLines: keeperWrittenLines
            )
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
        guard let lastUpdate = memoryKeeper.memoryState.lastUpdate else {
            return String(
                localized: "Not updated yet. Half an hour after a chat goes quiet, it's added here (sent once to your model).",
                comment: "Main Elf page › Memory: status line before the first update."
            )
        }
        let relativeUpdateDateText = lastUpdate.date.formatted(.relative(presentation: .named))
        return String(
            localized: "Last updated \(relativeUpdateDateText) from a chat.",
            comment: "Main Elf page › Memory: when memory was last updated, from an untitled chat."
        )
    }

    @ViewBuilder
    private func memoryLines(title: String, lines: [UserNotesLine], keeperWrittenLines: [String: MainElfMemoryLineRecord]) -> some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(DS.Typography.smallMedium)
                    .foregroundColor(DS.Colors.textSecondary)
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    let lineText = Text(line.text)
                        .font(DS.Typography.body)
                        .foregroundColor(DS.Colors.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    // A tooltip only when there is a source to tell; the line itself is not an action.
                    if let hoverText = ElfMemorySection.hoverText(for: line, keeperWrittenLines: keeperWrittenLines, locale: .current) {
                        lineText.help(hoverText)
                    } else {
                        lineText
                    }
                }
            }
        }
    }
}

// MARK: - Clear history

/// Clear history…: the choices, then a confirm; refused (and said so) while a reply runs.
private struct ElfClearHistorySection: View {
    @ObservedObject var textChatViewModel: TextChatViewModel
    let elfIdentifier: String
    let elfName: String

    @State private var choiceAwaitingConfirmation: ElfHistoryClearChoice?
    @State private var clearOutcome: ElfHistoryClearOutcome?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LayerFieldLabel(text: String(localized: "Clear history", comment: "Elf profile: section heading."))
            HStack(spacing: 8) {
                Menu {
                    ForEach(ElfHistoryClearChoice.allCases) { clearChoice in
                        Button(clearChoice.title) {
                            clearOutcome = nil
                            choiceAwaitingConfirmation = clearChoice
                        }
                    }
                } label: {
                    Text("Clear history…", comment: "Elf profile: menu offering what to clear of the Elf's history.")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(textChatViewModel.isAnyTurnUnderWay)
                .pointerCursor(isEnabled: !textChatViewModel.isAnyTurnUnderWay)
                if textChatViewModel.isAnyTurnUnderWay {
                    Text(ElfHistoryClearOutcome.refusedWhileWorkRuns.explanation)
                        .font(DS.Typography.small)
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let clearOutcome {
                    Text(clearOutcome.explanation)
                        .font(DS.Typography.small)
                        .foregroundColor(clearOutcome == .cleared ? DS.Colors.textTertiary : DS.Colors.destructiveText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .confirmationDialog(
            Text("Clear \(elfName)'s history?", comment: "Elf profile › Clear history: confirmation title; the Elf's name."),
            isPresented: Binding(
                get: { choiceAwaitingConfirmation != nil },
                set: { isPresented in if !isPresented { choiceAwaitingConfirmation = nil } }
            ),
            presenting: choiceAwaitingConfirmation
        ) { clearChoice in
            Button(role: .destructive) {
                Task {
                    clearOutcome = await ElfHistoryClearing.clear(clearChoice, ofElf: elfIdentifier, in: textChatViewModel)
                }
            } label: {
                Text("Clear", comment: "Elf profile › Clear history: confirms clearing.")
            }
            // A reply that started while the dialog was open makes the clear wait for it.
            .disabled(textChatViewModel.isAnyTurnUnderWay)
        } message: { clearChoice in
            Text(
                "\(clearChoice.title): those messages, their files and lessons are deleted. This can't be undone.",
                comment: "Elf profile › Clear history: confirmation message; the chosen range (for example “Older than a week”)."
            )
        }
    }
}
