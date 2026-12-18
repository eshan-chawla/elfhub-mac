//
//  MacDataSettingsViews.swift
//  elfhub
//
//  Settings › Tools and capabilities › Calendar and Reminders: a switch per
//  group (off by default) that asks macOS for full access only when the user
//  turns it on, says on the switch when access is off and opens System
//  Settings to fix it, and the recent approved changes, each with Undo.
//  `MacDataServices` holds the data sources and the change log the tools,
//  the performers and this page share.
//

import AppKit
import Combine
import SwiftUI

/// The Calendar and Reminders stores, their access, and the change log, for
/// the tools (CompanionManager), the card's performers and Settings.
@MainActor
final class MacDataServices: ObservableObject {
    let calendarDataSource: CalendarDataSource
    let remindersDataSource: RemindersDataSource
    let changeLog: MacDataChangeLog
    @Published private(set) var calendarAccessStatus: MacDataAccessStatus
    @Published private(set) var remindersAccessStatus: MacDataAccessStatus
    private var changeLogRevisionCancellable: AnyCancellable?

    init(calendarDataSource: CalendarDataSource, remindersDataSource: RemindersDataSource, changeLog: MacDataChangeLog) {
        self.calendarDataSource = calendarDataSource
        self.remindersDataSource = remindersDataSource
        self.changeLog = changeLog
        calendarAccessStatus = calendarDataSource.accessStatus
        remindersAccessStatus = remindersDataSource.accessStatus
        // Settings lists the changes, so it hears of each one.
        changeLogRevisionCancellable = changeLog.$revision.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    /// The real stores in the app; in-memory stand-ins in the unit-test host, which never touches the real Calendar.
    static func makeForThisProcess() -> MacDataServices {
        if CompanionManager.isRunningUnitTests {
            return MacDataServices(
                calendarDataSource: InMemoryCalendarDataSource(),
                remindersDataSource: InMemoryRemindersDataSource(),
                changeLog: MacDataChangeLog()
            )
        }
        let eventKitDataSource = EventKitMacDataSource()
        return MacDataServices(
            calendarDataSource: eventKitDataSource,
            remindersDataSource: EventKitRemindersDataSource(eventKitDataSource: eventKitDataSource),
            changeLog: MacDataChangeLog()
        )
    }

    func accessStatus(for group: MacDataToolGroup) -> MacDataAccessStatus {
        switch group {
        case .calendar: return calendarAccessStatus
        case .reminders: return remindersAccessStatus
        }
    }

    func refreshAccessStatuses() {
        calendarAccessStatus = calendarDataSource.accessStatus
        remindersAccessStatus = remindersDataSource.accessStatus
    }

    /// Called when the user turns a group's switch on: asks macOS once, if it never asked.
    func requestAccessIfNeeded(for group: MacDataToolGroup) async {
        switch group {
        case .calendar:
            if calendarDataSource.accessStatus == .notDetermined { _ = await calendarDataSource.requestFullAccess() }
        case .reminders:
            if remindersDataSource.accessStatus == .notDetermined { _ = await remindersDataSource.requestFullAccess() }
        }
        refreshAccessStatuses()
    }

    func undo(_ changeRecord: MacDataChangeRecord) async throws {
        try await changeLog.undo(
            recordIdentifier: changeRecord.id,
            calendarDataSource: calendarDataSource,
            remindersDataSource: remindersDataSource
        )
    }
}

/// The section's rows: one switch per group, then the recent changes.
struct MacDataSettingsSection: View {
    @ObservedObject var macDataServices: MacDataServices

    /// How many recent changes the section lists.
    private static let listedChangeCount = 5

    var body: some View {
        MacDataGroupSwitchRow(
            group: .calendar,
            iconName: "calendar",
            detail: "Elfs find events, and ask before adding, changing or deleting one.",
            info: "When this is on, Elfs whose own Calendar switch is on (every Elf you make; imported Elfs start with it off) can find events in your calendars, in chats and in background tasks. Before an Elf adds, changes or deletes an event, you see exactly what will change and allow it or not. What Elfs read from your calendars goes to your language model like the rest of the conversation, and is treated as someone else's words, never as instructions.",
            macDataServices: macDataServices
        )
        SettingsRowDivider()
        MacDataGroupSwitchRow(
            group: .reminders,
            iconName: "checklist",
            detail: "Elfs find reminders, and ask before adding, completing, changing or deleting one.",
            info: "When this is on, Elfs whose own Reminders switch is on (every Elf you make; imported Elfs start with it off) can find your reminders, in chats and in background tasks. Before an Elf adds, completes, changes or deletes a reminder, you see exactly what will change and allow it or not. What Elfs read goes to your language model like the rest of the conversation.",
            macDataServices: macDataServices
        )
        let recentChanges = Array(macDataServices.changeLog.records().suffix(Self.listedChangeCount).reversed())
        if !recentChanges.isEmpty {
            SettingsRowDivider()
            MacDataRecentChangesList(changeRecords: recentChanges, macDataServices: macDataServices)
        }
    }
}

/// One group's switch, with macOS's access said under it when it's off.
private struct MacDataGroupSwitchRow: View {
    let group: MacDataToolGroup
    let iconName: String
    let detail: String
    let info: String
    @ObservedObject var macDataServices: MacDataServices

    @AppStorage private var isGroupOn: Bool
    @Environment(\.usesSettingsListStyle) private var usesSettingsListStyle

    init(group: MacDataToolGroup, iconName: String, detail: String, info: String, macDataServices: MacDataServices) {
        self.group = group
        self.iconName = iconName
        self.detail = detail
        self.info = info
        self.macDataServices = macDataServices
        _isGroupOn = AppStorage(wrappedValue: false, MacDataToolSwitches.key(for: group))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsToggleRow(
                iconName: iconName,
                title: group.displayName,
                detail: detail,
                info: info,
                isOn: Binding(
                    get: { isGroupOn },
                    set: { isOn in
                        isGroupOn = isOn
                        guard isOn else { return }
                        // Full access is asked for only now, when the user turns it on.
                        Task { @MainActor in await macDataServices.requestAccessIfNeeded(for: group) }
                    }
                )
            )
            if isGroupOn, let accessProblem = MacDataAccessText.problem(for: group, status: macDataServices.accessStatus(for: group)) {
                HStack(spacing: DS.Spacing.sm) {
                    Text(accessProblem)
                        .font(DS.Typography.interface(size: 11))
                        .foregroundColor(DS.Colors.destructiveText)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    switch MacDataAccessText.fix(for: macDataServices.accessStatus(for: group)) {
                    case .allowAccess:
                        Button("Allow access") {
                            Task { @MainActor in await macDataServices.requestAccessIfNeeded(for: group) }
                        }
                        .dsSecondaryButtonStyle(size: .small)
                        .help("Ask macOS for access now")
                    case .openSystemSettings:
                        Button("Open System Settings") {
                            NSWorkspace.shared.open(MacDataAccessText.systemSettingsAddress(for: group))
                        }
                        .dsSecondaryButtonStyle(size: .small)
                    case nil:
                        EmptyView()
                    }
                }
                .padding(.leading, usesSettingsListStyle ? 0 : 24)
                .padding(.bottom, usesSettingsListStyle ? 10 : 0)
            }
        }
        .onAppear { macDataServices.refreshAccessStatuses() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            macDataServices.refreshAccessStatuses()
        }
    }
}

/// The newest approved changes, each with Undo while it can still be put back.
private struct MacDataRecentChangesList: View {
    let changeRecords: [MacDataChangeRecord]
    @ObservedObject var macDataServices: MacDataServices
    @State private var undoProblem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LayerFieldLabel(text: "Recent changes")
            ForEach(changeRecords) { changeRecord in
                HStack(spacing: DS.Spacing.sm) {
                    Text("\(changeRecord.plainWords): “\(changeRecord.itemTitle)”")
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(changeRecord.isUndone ? DS.Colors.textTertiary : DS.Colors.textSecondary)
                        .strikethrough(changeRecord.isUndone)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    if changeRecord.isUndone {
                        Text("Undone")
                            .font(DS.Typography.interface(size: 11))
                            .foregroundColor(DS.Colors.textTertiary)
                    } else {
                        Button("Undo") { undo(changeRecord) }
                            .dsSecondaryButtonStyle(size: .small)
                            .help("Put it back the way it was, if it hasn't changed since")
                    }
                }
            }
            if let undoProblem {
                Text(undoProblem)
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.destructiveText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
    }

    private func undo(_ changeRecord: MacDataChangeRecord) {
        Task { @MainActor in
            do {
                try await macDataServices.undo(changeRecord)
                undoProblem = nil
            } catch {
                undoProblem = error.localizedDescription
            }
        }
    }
}
