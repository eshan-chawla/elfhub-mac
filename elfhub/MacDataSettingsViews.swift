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
    let contactsDataSource: ContactsDataSource
    let messagesDataSource: MessagesDataSource
    let changeLog: MacDataChangeLog
    @Published private(set) var calendarAccessStatus: MacDataAccessStatus
    @Published private(set) var remindersAccessStatus: MacDataAccessStatus
    @Published private(set) var contactsAccessStatus: MacDataAccessStatus
    @Published private(set) var messagesAccessStatus: MacDataAccessStatus
    /// The change log as last read: read once per change, never on every view update.
    @Published private(set) var changeRecords: [MacDataChangeRecord] = []
    private var changeLogRevisionCancellable: AnyCancellable?
    /// Whether the Messages switch is on: while it's off, chat.db isn't opened, not even to check access.
    private let isMessagesSwitchOn: () -> Bool
    /// Called when the user turns Messages off (CompanionManager clears every "Include Messages" tick).
    var onMessagesSwitchedOff: (() -> Void)?

    init(
        calendarDataSource: CalendarDataSource,
        remindersDataSource: RemindersDataSource,
        contactsDataSource: ContactsDataSource? = nil,
        messagesDataSource: MessagesDataSource? = nil,
        changeLog: MacDataChangeLog,
        isMessagesSwitchOn: @escaping () -> Bool = { UserDefaults.standard.bool(forKey: MacDataToolSwitches.messagesKey) }
    ) {
        self.isMessagesSwitchOn = isMessagesSwitchOn
        self.calendarDataSource = calendarDataSource
        self.remindersDataSource = remindersDataSource
        let contactsDataSource = contactsDataSource ?? InMemoryContactsDataSource()
        let messagesDataSource = messagesDataSource ?? InMemoryMessagesDataSource()
        self.contactsDataSource = contactsDataSource
        self.messagesDataSource = messagesDataSource
        self.changeLog = changeLog
        calendarAccessStatus = calendarDataSource.accessStatus
        remindersAccessStatus = remindersDataSource.accessStatus
        contactsAccessStatus = contactsDataSource.accessStatus
        messagesAccessStatus = isMessagesSwitchOn() ? messagesDataSource.accessStatus : .notDetermined
        // Settings lists the changes, so it hears of each one.
        changeRecords = changeLog.records()
        changeLogRevisionCancellable = changeLog.$revision.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            changeRecords = self.changeLog.records()
        }
    }

    /// The real stores in the app; in-memory stand-ins in the unit-test host, which never touches the real
    /// Calendar, Reminders, Contacts or Messages.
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
            contactsDataSource: ContactsFrameworkDataSource(),
            messagesDataSource: MessagesDatabaseDataSource(),
            changeLog: MacDataChangeLog()
        )
    }

    func accessStatus(for group: MacDataToolGroup) -> MacDataAccessStatus {
        switch group {
        case .calendar: return calendarAccessStatus
        case .reminders: return remindersAccessStatus
        case .contacts: return contactsAccessStatus
        case .messages: return messagesAccessStatus
        }
    }

    func refreshAccessStatuses() {
        calendarAccessStatus = calendarDataSource.accessStatus
        remindersAccessStatus = remindersDataSource.accessStatus
        contactsAccessStatus = contactsDataSource.accessStatus
        // Checking opens chat.db: only while the user has Messages on.
        messagesAccessStatus = isMessagesSwitchOn() ? messagesDataSource.accessStatus : .notDetermined
    }

    /// The user turned Messages off: no task or schedule keeps its "Include Messages" tick.
    func messagesSwitchedOff() {
        refreshAccessStatuses()
        onMessagesSwitchedOff?()
    }

    /// Called when the user turns a group's switch on: asks macOS once, if it never asked.
    func requestAccessIfNeeded(for group: MacDataToolGroup) async {
        switch group {
        case .calendar:
            if calendarDataSource.accessStatus == .notDetermined { _ = await calendarDataSource.requestFullAccess() }
        case .reminders:
            if remindersDataSource.accessStatus == .notDetermined { _ = await remindersDataSource.requestFullAccess() }
        case .contacts:
            if contactsDataSource.accessStatus == .notDetermined { _ = await contactsDataSource.requestFullAccess() }
        case .messages:
            // Full Disk Access can't be asked for: the switch's line says how to turn it on.
            break
        }
        refreshAccessStatuses()
    }

    /// A group's switch went off: its recent changes are forgotten with it.
    func forgetChanges(of group: MacDataToolGroup) {
        changeLog.removeRecords(of: group)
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

    static let contactsInfo = String(
        localized: "When this is on, Elfs whose own Contacts switch is on (every Elf you make; imported Elfs start with it off) can look up a person by name and read only what you asked about: a phone number, email, birthday or address, for at most five people. They can't list your contacts or change them. What they read goes to your language model like the rest of the conversation. Memory never keeps phone numbers, emails, birthdays or street addresses.",
        comment: "Settings › Mac data: explanation (ⓘ) of the Contacts switch."
    )
    static let messagesInfo = String(
        localized: "Reading Messages needs Full Disk Access, which lets elfhub read far more than Messages: almost every file on this Mac. Turn it on only if you're comfortable with that. When this is on, Elfs whose own Messages switch is on (every Elf you make; imported Elfs start with it off) can search and read your messages in chats; a background task or schedule reads them only when you tick Include Messages for it. They never send a message. The text of the messages they read goes to your language model. Messages that look like one-time codes are left out, and card and ID numbers are hidden.",
        comment: "Settings › Mac data: explanation (ⓘ) of the Messages switch."
    )

    var body: some View {
        MacDataGroupSwitchRow(
            group: .calendar,
            iconName: "calendar",
            detail: String(
                localized: "Elfs find events, and ask before adding, changing or deleting one.",
                comment: "Settings › Mac data: detail of the Calendar switch."
            ),
            info: String(
                localized: "When this is on, Elfs whose own Calendar switch is on (every Elf you make; imported Elfs start with it off) can find events in your calendars, in chats and in background tasks. Before an Elf adds, changes or deletes an event, you see exactly what will change and allow it or not. What Elfs read from your calendars goes to your language model like the rest of the conversation, and is treated as someone else's words, never as instructions.",
                comment: "Settings › Mac data: explanation (ⓘ) of the Calendar switch."
            ),
            macDataServices: macDataServices
        )
        SettingsRowDivider()
        MacDataGroupSwitchRow(
            group: .reminders,
            iconName: "checklist",
            detail: String(
                localized: "Elfs find reminders, and ask before adding, completing, changing or deleting one.",
                comment: "Settings › Mac data: detail of the Reminders switch."
            ),
            info: String(
                localized: "When this is on, Elfs whose own Reminders switch is on (every Elf you make; imported Elfs start with it off) can find your reminders, in chats and in background tasks. Before an Elf adds, completes, changes or deletes a reminder, you see exactly what will change and allow it or not. What Elfs read goes to your language model like the rest of the conversation.",
                comment: "Settings › Mac data: explanation (ⓘ) of the Reminders switch."
            ),
            macDataServices: macDataServices
        )
        SettingsRowDivider()
        MacDataGroupSwitchRow(
            group: .contacts,
            iconName: "person.crop.circle",
            detail: String(
                localized: "Elfs look people up by name. They never change or list your contacts.",
                comment: "Settings › Mac data: detail of the Contacts switch."
            ),
            info: Self.contactsInfo,
            macDataServices: macDataServices
        )
        SettingsRowDivider()
        MacDataGroupSwitchRow(
            group: .messages,
            iconName: "message",
            detail: String(
                localized: "Elfs search and read your messages. They never send one.",
                comment: "Settings › Mac data: detail of the Messages switch."
            ),
            info: Self.messagesInfo,
            macDataServices: macDataServices
        )
        let recentChanges = Array(macDataServices.changeRecords.suffix(Self.listedChangeCount).reversed())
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
                        guard isOn else {
                            macDataServices.forgetChanges(of: group)
                            if group == .messages { macDataServices.messagesSwitchedOff() }
                            return
                        }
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

    static let recentChangesInfo = String(
        localized: "The changes Elfs made after you allowed them are kept on this Mac (the newest 100, with each item's title) so you can undo them. Turning a switch off forgets its changes.",
        comment: "Settings › Mac data: explanation (ⓘ) of the recent changes list."
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                LayerFieldLabel(text: String(
                    localized: "Recent changes",
                    comment: "Settings › Mac data: label above the recent changes list."
                ))
                SettingsInfoButton(explanation: Self.recentChangesInfo)
            }
            ForEach(changeRecords) { changeRecord in
                HStack(spacing: DS.Spacing.sm) {
                    Text("\(changeRecord.undoAction.shownPlainWords): “\(ElfEffectPayloadText.visibleOnOneLine(changeRecord.itemTitle))”")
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

/// The "Include Messages" tick on a schedule's form and beside a task's
/// Continue: only the user's click sets it, and it shows only while Messages
/// is on in Settings.
struct IncludeMessagesCheckbox: View {
    @Binding var isOn: Bool
    @AppStorage(MacDataToolSwitches.messagesKey) private var isMessagesSwitchOn = false

    var body: some View {
        if isMessagesSwitchOn {
            Toggle(isOn: $isOn) {
                Text("Include Messages (this run may search and read your messages)")
                    .font(DS.Typography.interface(size: 11))
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .pointerCursor()
            .help("Only this task or schedule reads Messages, and only while this is ticked")
        }
    }
}
