//
//  ElfSwitcherViews.swift
//  elfhub
//
//  The Elf switcher: every Elf is its own profile, switched by hand. The
//  button shows the selected Elf (avatar, name, chevron) and a dot when
//  another Elf needs the user; its list shows every Elf with a count badge
//  (`ElfAttention.counts(forElf:)`: only a number, never what waits), then
//  New Elf…, Import .elf… and the starter Elfs; the gear opens the selected
//  Elf's profile. Switching is refused while a reply or screen work runs, and
//  the list says why (a line, and each row's tooltip). The main window's
//  sidebar uses the full style; the menu bar panel and the compact chat
//  window a compact one.
//

import SwiftUI

/// One Elf in the switcher's list, kept pure so its order, selection and badge are tested.
struct ElfSwitcherEntry: Identifiable, Equatable {
    let elfIdentifier: String
    let name: String
    let isSelected: Bool
    /// What waits for the user from this Elf, as one count (approvals, questions and unread reports). Never what.
    let attentionCount: Int

    var id: String { elfIdentifier }

    /// The roster's order (the main Elf first), the selected one marked, each with its count.
    static func entries(
        elfs: [Elf],
        selectedElfIdentifier: String,
        attentionCount: (String) -> Int
    ) -> [ElfSwitcherEntry] {
        let mainElfFirst = elfs.filter { $0.id == ElfManager.mainElfIdentifier } + elfs.filter { $0.id != ElfManager.mainElfIdentifier }
        return mainElfFirst.map { elf in
            ElfSwitcherEntry(
                elfIdentifier: elf.id,
                name: elf.configuration.identity.name,
                isSelected: elf.id == selectedElfIdentifier,
                attentionCount: attentionCount(elf.id)
            )
        }
    }

    /// The badge's words for VoiceOver and its tooltip: how many things wait, never what they are.
    static func attentionBadgeHelp(attentionCount: Int) -> String {
        String(
            localized: "\(attentionCount) things waiting for you",
            comment: "Elf switcher: tooltip of an Elf's badge; how many approvals, questions or reports wait (never what)."
        )
    }
}

struct ElfSwitcher: View {
    enum Style {
        /// The main window's sidebar: a full-width row.
        case sidebar
        /// The menu bar panel and the compact chat window: a small button.
        case compact
    }

    @ObservedObject var textChatViewModel: TextChatViewModel
    @ObservedObject var selectedElfStore: SelectedElfStore
    @ObservedObject var elfManager: ElfManager
    @ObservedObject var elfAttention: ElfAttention
    let companionManager: CompanionManager
    var style: Style = .sidebar
    /// The gear: the selected Elf's profile.
    let onOpenProfile: (_ elfIdentifier: String) -> Void
    /// An Elf was selected (or made): the caller shows its stream.
    let onSelectedElf: () -> Void

    @State private var isShowingList = false
    @State private var isShowingNewElfSheet = false
    @State private var isButtonHovered = false
    @State private var selectionRefusalMessage: String?
    @State private var addStarterElfErrorMessage: String?

    init(
        companionManager: CompanionManager,
        style: Style = .sidebar,
        onOpenProfile: @escaping (_ elfIdentifier: String) -> Void,
        onSelectedElf: @escaping () -> Void = {}
    ) {
        self.companionManager = companionManager
        self.textChatViewModel = companionManager.textChatViewModel
        self.selectedElfStore = companionManager.textChatViewModel.selectedElfStore
        self.elfManager = companionManager.elfManager
        self.elfAttention = companionManager.elfAttention
        self.style = style
        self.onOpenProfile = onOpenProfile
        self.onSelectedElf = onSelectedElf
    }

    private var selectedElf: Elf {
        elfManager.elf(withIdentifier: selectedElfStore.selectedElfIdentifier) ?? elfManager.mainElf
    }

    /// A reply or screen work runs: the list's other Elfs can't be picked now.
    private var isSwitchingBlocked: Bool {
        selectedElfStore.isWorkRunning()
    }

    var body: some View {
        HStack(spacing: style == .sidebar ? 4 : 2) {
            switcherButton
            Button {
                onOpenProfile(selectedElf.id)
            } label: {
                Image(systemName: "gearshape")
            }
            .dsIconButtonStyle(
                size: style == .sidebar ? 26 : 22,
                tooltip: String(localized: "\(selectedElf.configuration.identity.name)'s profile", comment: "Elf switcher: tooltip of the gear; the selected Elf's name."),
                tooltipAlignment: style == .sidebar ? .center : .trailing
            )
        }
        .sheet(isPresented: $isShowingNewElfSheet) {
            NewElfSheet(elfManager: elfManager, onCreated: { createdElf in select(createdElf.id) })
        }
        .alert(
            "Couldn't add that Elf",
            isPresented: Binding(
                get: { addStarterElfErrorMessage != nil },
                set: { isPresented in if !isPresented { addStarterElfErrorMessage = nil } }
            )
        ) {
            Button("OK") { addStarterElfErrorMessage = nil }
        } message: {
            Text(addStarterElfErrorMessage ?? "")
        }
    }

    private var switcherButton: some View {
        Button {
            selectionRefusalMessage = nil
            isShowingList.toggle()
        } label: {
            HStack(spacing: DS.Spacing.sm) {
                ElfAvatar(elf: selectedElf, size: style == .sidebar ? 22 : 18)
                Text(selectedElf.configuration.identity.name)
                    .font(DS.Typography.interface(size: style == .sidebar ? 13 : 12, weight: .semibold))
                    .foregroundColor(style == .sidebar ? DS.Colors.sidebarText : DS.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if elfAttention.anyOtherElfNeedsAttention {
                    Circle()
                        .fill(DS.Colors.warning)
                        .frame(width: 6, height: 6)
                        .accessibilityLabel(String(localized: "Another Elf has something for you", comment: "Elf switcher: VoiceOver label of the dot when another Elf has something waiting."))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(DS.Typography.interface(size: 10, weight: .semibold))
                    .foregroundColor(style == .sidebar ? DS.Colors.sidebarTextMuted : DS.Colors.textTertiary)
            }
            .padding(.horizontal, style == .sidebar ? 10 : 6)
            .padding(.vertical, style == .sidebar ? 7 : 4)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .fill(isButtonHovered ? DS.Colors.surface2 : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isButtonHovered = $0 }
        .pointerCursor()
        .help(String(localized: "Switch Elf", comment: "Elf switcher: tooltip of the button that lists every Elf."))
        .popover(isPresented: $isShowingList, arrowEdge: .bottom) {
            switcherList
        }
    }

    private var switcherList: some View {
        let switcherEntries = ElfSwitcherEntry.entries(
            elfs: elfManager.elfs,
            selectedElfIdentifier: selectedElfStore.selectedElfIdentifier,
            attentionCount: { elfIdentifier in elfAttention.counts(forElf: elfIdentifier).total }
        )
        let isSwitchingBlocked = isSwitchingBlocked
        return VStack(alignment: .leading, spacing: 2) {
            if isSwitchingBlocked || selectionRefusalMessage != nil {
                Text(selectionRefusalMessage ?? SelectedElfStore.SelectionRefusal.workIsRunning.explanation)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, DS.Spacing.sm)
                    .padding(.vertical, DS.Spacing.xs)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(switcherEntries) { switcherEntry in
                        if let elf = elfManager.elf(withIdentifier: switcherEntry.elfIdentifier) {
                            ElfSwitcherRow(
                                elf: elf,
                                switcherEntry: switcherEntry,
                                isBlocked: isSwitchingBlocked && !switcherEntry.isSelected,
                                onChoose: { select(switcherEntry.elfIdentifier) }
                            )
                        }
                    }
                }
            }
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
            Divider().background(DS.Colors.borderSubtle).padding(.vertical, DS.Spacing.xs)
            ElfSwitcherActionRow(iconName: "plus", title: String(localized: "New Elf…", comment: "Elf switcher: makes a new Elf.")) {
                isShowingList = false
                isShowingNewElfSheet = true
            }
            ElfSwitcherActionRow(iconName: "square.and.arrow.down", title: String(localized: "Import .elf…", comment: "Elf switcher: imports an Elf from a .elf file.")) {
                isShowingList = false
                ElfImportPicker.chooseAndPreview(companionManager: companionManager)
            }
            ForEach(elfManager.availableStarterTemplates) { starterTemplate in
                ElfSwitcherActionRow(
                    iconName: "sparkles",
                    title: String(localized: "Add \(starterTemplate.identity.name)", comment: "Elf switcher: adds a starter Elf; its name.")
                ) {
                    isShowingList = false
                    addStarterElf(starterTemplate)
                }
            }
        }
        .padding(DS.Spacing.sm)
        .frame(width: 260)
    }

    /// The user's pick: refused while a reply or screen work runs (the list says why and stays open).
    private func select(_ elfIdentifier: String) {
        if let selectionRefusal = textChatViewModel.selectElf(withIdentifier: elfIdentifier) {
            selectionRefusalMessage = selectionRefusal.explanation
            return
        }
        selectionRefusalMessage = nil
        isShowingList = false
        onSelectedElf()
    }

    private func addStarterElf(_ starterTemplate: ElfStarterTemplate) {
        do {
            let createdElf = try elfManager.createElf(fromStarterTemplate: starterTemplate)
            select(createdElf.id)
        } catch {
            addStarterElfErrorMessage = error.localizedDescription
        }
    }
}

/// One Elf in the switcher's list: avatar, name, its count, and a check on the selected one.
private struct ElfSwitcherRow: View {
    let elf: Elf
    let switcherEntry: ElfSwitcherEntry
    /// Switching is refused now (a reply or screen work runs): shown dimmed, with the reason as its tooltip.
    let isBlocked: Bool
    let onChoose: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onChoose) {
            HStack(spacing: DS.Spacing.sm) {
                ElfAvatar(elf: elf, size: 20)
                Text(switcherEntry.name)
                    .font(DS.Typography.interface(size: 13, weight: switcherEntry.isSelected ? .semibold : .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: DS.Spacing.sm)
                if switcherEntry.attentionCount > 0 {
                    Text("\(switcherEntry.attentionCount)")
                        .font(DS.Typography.interface(size: 10, weight: .semibold))
                        .foregroundColor(DS.Colors.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(DS.Colors.surface2))
                        .help(ElfSwitcherEntry.attentionBadgeHelp(attentionCount: switcherEntry.attentionCount))
                        .accessibilityLabel(ElfSwitcherEntry.attentionBadgeHelp(attentionCount: switcherEntry.attentionCount))
                }
                if switcherEntry.isSelected {
                    Image(systemName: "checkmark")
                        .font(DS.Typography.interface(size: 11, weight: .semibold))
                        .foregroundColor(DS.Colors.accentText)
                        .accessibilityLabel(String(localized: "Selected", comment: "Elf switcher: VoiceOver label of the selected Elf's check."))
                }
            }
            .padding(.horizontal, DS.Spacing.sm)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .fill(isHovered && !isBlocked ? DS.Colors.surface2 : Color.clear)
            )
            .opacity(isBlocked ? DS.Colors.disabledOpacity : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerCursor(isEnabled: !isBlocked)
        .help(isBlocked ? SelectedElfStore.SelectionRefusal.workIsRunning.explanation : switcherEntry.name)
    }
}

/// New Elf…, Import .elf… and the starter Elfs under the list.
private struct ElfSwitcherActionRow: View {
    let iconName: String
    let title: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Spacing.sm) {
                Image(systemName: iconName)
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
                    .frame(width: 20)
                Text(title)
                    .font(DS.Typography.interface(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Spacing.sm)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .fill(isHovered ? DS.Colors.surface2 : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerCursor()
        .help(title)
    }
}
