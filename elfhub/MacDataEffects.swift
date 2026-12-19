//
//  MacDataEffects.swift
//  elfhub
//
//  Changes to the user's Calendar and Reminders, as approval-card effects:
//  each kind's structured payload (the event or reminder before and after),
//  the card's text rendered from it, payload-free plain words, Always allow
//  (only for adding to one named calendar or list), the performers that
//  write exactly the stored payload, and the change log that lets the user
//  undo each change while the item hasn't changed since.
//

import Combine
import Foundation

// MARK: - Card text

/// The card's text for events and reminders, from the payload alone: times in
/// the payload's own time zone, a fixed format, so the same payload always
/// reads the same.
nonisolated enum MacDataCardText {
    static func timeText(_ date: Date, timeZoneIdentifier: String, includesTime: Bool) -> String {
        let timeZone = TimeZone(identifier: timeZoneIdentifier) ?? TimeZone(secondsFromGMT: 0)!
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = timeZone
        dateFormatter.dateFormat = includesTime ? "EEE d MMM yyyy, HH:mm" : "EEE d MMM yyyy"
        guard includesTime else { return dateFormatter.string(from: date) }
        return dateFormatter.string(from: date) + " " + (timeZone.abbreviation(for: date) ?? timeZone.identifier)
    }

    /// A one-line field as the card shows it: a line break left in it (one
    /// the store holds) shows as its code point, so it can't fake a card line.
    static func oneLine(_ text: String) -> String {
        ElfEffectPayloadText.visibleOnOneLine(text)
    }

    static func eventLines(_ fields: MacCalendarEventFields) -> [String] {
        var lines = [
            String(
                localized: "Title: \(oneLine(fields.title))",
                comment: "Calendar or Reminders card line: the title. Keep “: ” after the label."
            ),
            String(
                localized: "Calendar: \(oneLine(fields.calendarTitle))",
                comment: "Calendar card line: the calendar. Keep “: ” after the label."
            ),
        ]
        if fields.isAllDay {
            let firstDayText = timeText(fields.startDate, timeZoneIdentifier: fields.timeZoneIdentifier, includesTime: false)
            lines.append(String(
                localized: "All day: \(firstDayText)",
                comment: "Calendar card line: an all-day event's day. Keep “: ” after the label."
            ))
            // The last day itself, whether the end is stored as the midnight after it or as 23:59:59 on it.
            let lastDayText = timeText(fields.allDayLastDay, timeZoneIdentifier: fields.timeZoneIdentifier, includesTime: false)
            lines.append(String(
                localized: "Last day: \(lastDayText)",
                comment: "Calendar card line: an all-day event's last day. Keep “: ” after the label."
            ))
        } else {
            let startText = timeText(fields.startDate, timeZoneIdentifier: fields.timeZoneIdentifier, includesTime: true)
            lines.append(String(
                localized: "Starts: \(startText)",
                comment: "Calendar card line: when the event starts. Keep “: ” after the label."
            ))
            let endText = timeText(fields.endDate, timeZoneIdentifier: fields.timeZoneIdentifier, includesTime: true)
            lines.append(String(
                localized: "Ends: \(endText)",
                comment: "Calendar card line: when the event ends. Keep “: ” after the label."
            ))
        }
        if let location = fields.location, !location.isEmpty {
            lines.append(String(
                localized: "Location: \(oneLine(location))",
                comment: "Calendar card line: the event's place. Keep “: ” after the label."
            ))
        }
        // Notes keep their text, but a line break in them shows as its code point, so it can't fake a card line.
        if let notes = fields.notes, !notes.isEmpty {
            lines.append(String(
                localized: "Notes: \(oneLine(notes))",
                comment: "Calendar or Reminders card line: notes. Keep “: ” after the label."
            ))
        }
        if let recurrence = fields.recurrence {
            let recurrenceText = oneLine(recurrence.description)
            lines.append(String(
                localized: "Repeats: \(recurrenceText)",
                comment: "Calendar or Reminders card line: how it repeats. Keep “: ” after the label."
            ))
        }
        return lines
    }

    static func reminderLines(_ fields: MacReminderFields) -> [String] {
        var lines = [
            String(
                localized: "Title: \(oneLine(fields.title))",
                comment: "Calendar or Reminders card line: the title. Keep “: ” after the label."
            ),
            String(localized: "List: \(oneLine(fields.listTitle))", comment: "Reminders card line: the list. Keep “: ” after the label."),
        ]
        if let dueDate = fields.dueDate {
            let dueText = timeText(dueDate, timeZoneIdentifier: fields.timeZoneIdentifier, includesTime: fields.dueDateIncludesTime)
            lines.append(String(localized: "Due: \(dueText)", comment: "Reminders card line: when it's due. Keep “: ” after the label."))
        }
        if let notes = fields.notes, !notes.isEmpty {
            lines.append(String(
                localized: "Notes: \(oneLine(notes))",
                comment: "Calendar or Reminders card line: notes. Keep “: ” after the label."
            ))
        }
        if let recurrence = fields.recurrence {
            let recurrenceText = oneLine(recurrence.description)
            lines.append(String(
                localized: "Repeats: \(recurrenceText)",
                comment: "Calendar or Reminders card line: how it repeats. Keep “: ” after the label."
            ))
        }
        lines.append(fields.isCompleted
            ? String(localized: "Done: yes", comment: "Reminders card line: the reminder is done. Keep “: ” after the label.")
            : String(localized: "Done: no", comment: "Reminders card line: the reminder isn't done. Keep “: ” after the label."))
        return lines
    }

    /// "Title: Dentist → Dentist check-up" for each line that differs; a line
    /// only before or after shows "(none)" on the other side.
    static func changedLines(before beforeLines: [String], after afterLines: [String]) -> [String] {
        func labelledValues(_ lines: [String]) -> [(label: String, value: String)] {
            lines.map { line in
                guard let separatorRange = line.range(of: ": ") else { return (line, "") }
                return (String(line[..<separatorRange.lowerBound]), String(line[separatorRange.upperBound...]))
            }
        }
        let beforeValues = labelledValues(beforeLines)
        let afterValues = labelledValues(afterLines)
        var labelsInOrder: [String] = []
        for (label, _) in beforeValues + afterValues where !labelsInOrder.contains(label) {
            labelsInOrder.append(label)
        }
        return labelsInOrder.compactMap { label in
            let noValueText = String(localized: "(none)", comment: "Calendar or Reminders change card: a field that was or becomes empty.")
            let beforeValue = beforeValues.first { $0.label == label }?.value ?? noValueText
            let afterValue = afterValues.first { $0.label == label }?.value ?? noValueText
            return beforeValue == afterValue
                ? nil
                : String(
                    localized: "\(label): \(beforeValue) → \(afterValue)",
                    comment: "Change card line: a field's label, old value, new value."
                )
        }
    }
}

// MARK: - Calendar

/// Adding, changing or deleting one calendar event (one occurrence of a repeating one).
enum CalendarChangeEffect: ElfEffectKindDefinition {
    nonisolated enum Payload: Codable, Equatable, Sendable {
        case create(fields: MacCalendarEventFields)
        /// `before` is the event as it was when the card was made: it runs only while the event still holds it.
        case change(reference: MacCalendarEventReference, before: MacCalendarEventFields, after: MacCalendarEventFields)
        case delete(reference: MacCalendarEventReference, before: MacCalendarEventFields)
    }

    /// Always allow for adding events to this one calendar.
    nonisolated struct AlwaysAllowPattern: Codable, Equatable, Sendable {
        let createsInCalendarIdentifier: String
    }

    static let kind = ElfEffectKind(rawValue: "calendar-change")
    static let runsCommands = false

    /// What a card changes, for its plain words in either language.
    nonisolated enum ChangeKind: Equatable, Sendable {
        case add, change, delete
    }

    static func changeKind(of payload: Payload) -> ChangeKind {
        switch payload {
        case .create: return .add
        case .change: return .change
        case .delete: return .delete
        }
    }

    // Not localized: the model reads it (see ElfEffectKindDefinition.plainWords).
    static func plainWords(for payload: Payload) -> String {
        switch changeKind(of: payload) {
        case .add: return "Add an event to your calendar"
        case .change: return "Change an event in your calendar"
        case .delete: return "Delete an event from your calendar"
        }
    }

    static func shownPlainWords(for payload: Payload) -> String {
        shownPlainWords(for: changeKind(of: payload))
    }

    static func shownPlainWords(for changeKind: ChangeKind) -> String {
        switch changeKind {
        case .add: return String(localized: "Add an event to your calendar", comment: "Approval card title for a new calendar event.")
        case .change:
            return String(
                localized: "Change an event in your calendar",
                comment: "Approval card title for a changed calendar event."
            )
        case .delete:
            return String(
                localized: "Delete an event from your calendar",
                comment: "Approval card title for a deleted calendar event."
            )
        }
    }

    static func displayText(for payload: Payload) -> String {
        switch payload {
        case let .create(fields):
            let firstLine = String(localized: "New event", comment: "Calendar card: first line for a new event.")
            return ([firstLine] + MacDataCardText.eventLines(fields)).joined(separator: "\n")
        case let .change(_, before, after):
            let eventTitleText = MacDataCardText.oneLine(before.title)
            let calendarTitleText = MacDataCardText.oneLine(before.calendarTitle)
            let eventStartText = MacDataCardText.timeText(before.startDate, timeZoneIdentifier: before.timeZoneIdentifier, includesTime: !before.isAllDay)
            let identifyingLine = String(
                localized: "Event: \(eventTitleText) (\(calendarTitleText)), \(eventStartText)",
                comment: "Calendar change card: the event's title, calendar and start."
            )
            var lines = [identifyingLine]
            lines += MacDataCardText.changedLines(before: MacDataCardText.eventLines(before), after: MacDataCardText.eventLines(after))
            if before.recurrence != nil || after.recurrence != nil {
                lines.append(String(localized: "Only this occurrence changes.", comment: "Calendar change card: a repeating event."))
            }
            return lines.joined(separator: "\n")
        case let .delete(_, before):
            var lines = [String(
                localized: "Delete event",
                comment: "Calendar card: first line for a deleted event."
            )] + MacDataCardText.eventLines(before)
            if before.recurrence != nil {
                lines.append(String(localized: "Only this occurrence is deleted.", comment: "Calendar delete card: a repeating event."))
            }
            return lines.joined(separator: "\n")
        }
    }

    static func alwaysAllowOffer(for payload: Payload) -> ElfEffectAlwaysAllowProposal<AlwaysAllowPattern>? {
        // Only a one-off event: a repeating one always asks.
        guard case let .create(fields) = payload, fields.recurrence == nil else { return nil }
        return ElfEffectAlwaysAllowProposal(
            pattern: AlwaysAllowPattern(createsInCalendarIdentifier: fields.calendarIdentifier),
            label: String(
                localized: "Add events to your “\(fields.calendarTitle)” calendar",
                comment: "Always allow label on a calendar card; the calendar's name."
            )
        )
    }

    static func pattern(_ pattern: AlwaysAllowPattern, covers payload: Payload) -> Bool {
        guard case let .create(fields) = payload, fields.recurrence == nil else { return false }
        return fields.calendarIdentifier == pattern.createsInCalendarIdentifier
    }
}

// MARK: - Reminders

/// Adding, changing, completing or deleting one reminder.
enum ReminderChangeEffect: ElfEffectKindDefinition {
    nonisolated enum Payload: Codable, Equatable, Sendable {
        case create(fields: MacReminderFields)
        /// Completing is a change of `isCompleted` alone.
        case change(identifier: String, before: MacReminderFields, after: MacReminderFields)
        case delete(identifier: String, before: MacReminderFields)
    }

    nonisolated struct AlwaysAllowPattern: Codable, Equatable, Sendable {
        let createsInListIdentifier: String
    }

    static let kind = ElfEffectKind(rawValue: "reminders-change")
    static let runsCommands = false

    /// What a card changes, for its plain words in either language.
    nonisolated enum ChangeKind: Equatable, Sendable {
        case add, markDone, markNotDone, change, delete
    }

    static func changeKind(of payload: Payload) -> ChangeKind {
        switch payload {
        case .create:
            return .add
        case let .change(_, before, after):
            return changeKind(before: before, after: after)
        case .delete:
            return .delete
        }
    }

    /// A change of `isCompleted` alone is marking it done or not done.
    static func changeKind(before: MacReminderFields, after: MacReminderFields) -> ChangeKind {
        var completedOnly = before
        completedOnly.isCompleted = after.isCompleted
        if completedOnly == after, before.isCompleted != after.isCompleted {
            return after.isCompleted ? .markDone : .markNotDone
        }
        return .change
    }

    // Not localized: the model reads it (see ElfEffectKindDefinition.plainWords).
    static func plainWords(for payload: Payload) -> String {
        switch changeKind(of: payload) {
        case .add: return "Add a reminder"
        case .markDone: return "Mark a reminder as done"
        case .markNotDone: return "Mark a reminder as not done"
        case .change: return "Change a reminder"
        case .delete: return "Delete a reminder"
        }
    }

    static func shownPlainWords(for payload: Payload) -> String {
        shownPlainWords(for: changeKind(of: payload))
    }

    static func shownPlainWords(for changeKind: ChangeKind) -> String {
        switch changeKind {
        case .add:
            return String(localized: "Add a reminder", comment: "Approval card title for a new reminder.")
        case .markDone:
            return String(localized: "Mark a reminder as done", comment: "Approval card title when a reminder is ticked.")
        case .markNotDone:
            return String(localized: "Mark a reminder as not done", comment: "Approval card title when a reminder is unticked.")
        case .change:
            return String(localized: "Change a reminder", comment: "Approval card title for a changed reminder.")
        case .delete:
            return String(localized: "Delete a reminder", comment: "Approval card title for a deleted reminder.")
        }
    }

    static func displayText(for payload: Payload) -> String {
        switch payload {
        case let .create(fields):
            let firstLine = String(localized: "New reminder", comment: "Reminders card: first line for a new reminder.")
            return ([firstLine] + MacDataCardText.reminderLines(fields)).joined(separator: "\n")
        case let .change(_, before, after):
            let reminderTitleText = MacDataCardText.oneLine(before.title)
            let listTitleText = MacDataCardText.oneLine(before.listTitle)
            let lines = [String(
                localized: "Reminder: \(reminderTitleText) (\(listTitleText))",
                comment: "Reminders change card: the reminder's title and list."
            )]
                + MacDataCardText.changedLines(before: MacDataCardText.reminderLines(before), after: MacDataCardText.reminderLines(after))
            return lines.joined(separator: "\n")
        case let .delete(_, before):
            let firstLine = String(localized: "Delete reminder", comment: "Reminders card: first line for a deleted reminder.")
            return ([firstLine] + MacDataCardText.reminderLines(before)).joined(separator: "\n")
        }
    }

    static func alwaysAllowOffer(for payload: Payload) -> ElfEffectAlwaysAllowProposal<AlwaysAllowPattern>? {
        // Only a one-off reminder: a repeating one always asks.
        guard case let .create(fields) = payload, fields.recurrence == nil else { return nil }
        return ElfEffectAlwaysAllowProposal(
            pattern: AlwaysAllowPattern(createsInListIdentifier: fields.listIdentifier),
            label: String(
                localized: "Add reminders to your “\(fields.listTitle)” list",
                comment: "Always allow label on a reminders card; the list's name."
            )
        )
    }

    static func pattern(_ pattern: AlwaysAllowPattern, covers payload: Payload) -> Bool {
        guard case let .create(fields) = payload, fields.recurrence == nil else { return false }
        return fields.listIdentifier == pattern.createsInListIdentifier
    }
}

// MARK: - Performers

/// Writes an approved calendar change, exactly as stored, and records how to undo it.
@MainActor
final class CalendarChangePerformer: ElfEffectPerforming {
    typealias Definition = CalendarChangeEffect

    private let dataSource: CalendarDataSource
    private let changeLog: MacDataChangeLog

    init(dataSource: CalendarDataSource, changeLog: MacDataChangeLog) {
        self.dataSource = dataSource
        self.changeLog = changeLog
    }

    static let changedSinceText = "the event changed since you were asked, so nothing was changed. find it again."

    func preconditionFailure(for payload: CalendarChangeEffect.Payload, elf: Elf) async -> String? {
        guard dataSource.accessStatus == .granted else { return MacDataSourceError.noAccess.localizedDescription }
        switch payload {
        case let .create(fields):
            guard dataSource.calendars().contains(where: { $0.identifier == fields.calendarIdentifier && $0.allowsChanges }) else {
                return MacDataSourceError.calendarNotFound.localizedDescription
            }
            return nil
        case let .change(reference, before, _), let .delete(reference, before):
            guard let currentEvent = dataSource.event(reference) else { return MacDataSourceError.notFound.localizedDescription }
            guard !currentEvent.fields.hasInvitees else { return MacDataTools.eventHasInviteesText }
            return before.isSameEvent(as: currentEvent.fields) ? nil : Self.changedSinceText
        }
    }

    func perform(_ payload: CalendarChangeEffect.Payload, approvedRequest: ElfEffectApprovalRequest, elf: Elf) async -> ElfEffectPerformanceResult {
        do {
            let undoAction: MacDataUndoAction
            let resultText: String
            switch payload {
            case let .create(fields):
                let createdEvent = try dataSource.createEvent(fields)
                undoAction = .removeCreatedEvent(reference: createdEvent.reference, created: createdEvent.fields)
                resultText = "added it (id \(createdEvent.reference.token))."
            case let .change(reference, before, after):
                let changedEvent = try dataSource.updateEvent(reference, to: after)
                undoAction = .restoreEvent(reference: changedEvent.reference, before: before, after: changedEvent.fields)
                resultText = "changed it (id \(changedEvent.reference.token))."
            case let .delete(reference, before):
                try dataSource.deleteEvent(reference)
                undoAction = .recreateEvent(before: before)
                resultText = "deleted it."
            }
            changeLog.add(MacDataChangeRecord(
                elfIdentifier: elf.id,
                plainWords: approvedRequest.plainWords,
                itemTitle: Self.itemTitle(of: payload),
                undoAction: undoAction
            ))
            return ElfEffectPerformanceResult(happened: true, resultText: resultText + MacDataChangeLog.undoHintForTheModel)
        } catch {
            return ElfEffectPerformanceResult(happened: false, resultText: error.localizedDescription)
        }
    }

    private static func itemTitle(of payload: CalendarChangeEffect.Payload) -> String {
        switch payload {
        case let .create(fields): return fields.title
        case let .change(_, _, after): return after.title
        case let .delete(_, before): return before.title
        }
    }
}

/// Writes an approved reminder change, exactly as stored, and records how to undo it.
@MainActor
final class ReminderChangePerformer: ElfEffectPerforming {
    typealias Definition = ReminderChangeEffect

    private let dataSource: RemindersDataSource
    private let changeLog: MacDataChangeLog

    init(dataSource: RemindersDataSource, changeLog: MacDataChangeLog) {
        self.dataSource = dataSource
        self.changeLog = changeLog
    }

    func preconditionFailure(for payload: ReminderChangeEffect.Payload, elf: Elf) async -> String? {
        guard dataSource.accessStatus == .granted else { return MacDataSourceError.noAccess.localizedDescription }
        switch payload {
        case let .create(fields):
            guard dataSource.lists().contains(where: { $0.identifier == fields.listIdentifier && $0.allowsChanges }) else {
                return MacDataSourceError.calendarNotFound.localizedDescription
            }
            return nil
        case let .change(identifier, before, _), let .delete(identifier, before):
            guard let currentReminder = await dataSource.reminder(withIdentifier: identifier) else {
                return MacDataSourceError.notFound.localizedDescription
            }
            return before.isSameReminder(as: currentReminder.fields) ? nil : "the reminder changed since you were asked, so nothing was changed. find it again."
        }
    }

    func perform(_ payload: ReminderChangeEffect.Payload, approvedRequest: ElfEffectApprovalRequest, elf: Elf) async -> ElfEffectPerformanceResult {
        do {
            let undoAction: MacDataUndoAction
            let itemTitle: String
            let resultText: String
            switch payload {
            case let .create(fields):
                let createdReminder = try dataSource.createReminder(fields)
                undoAction = .removeCreatedReminder(identifier: createdReminder.identifier, created: createdReminder.fields)
                itemTitle = fields.title
                resultText = "added it (id \(createdReminder.identifier))."
            case let .change(identifier, before, after):
                let changedReminder = try dataSource.updateReminder(withIdentifier: identifier, to: after)
                undoAction = .restoreReminder(identifier: identifier, before: before, after: changedReminder.fields)
                itemTitle = after.title
                resultText = "done."
            case let .delete(identifier, before):
                try dataSource.deleteReminder(withIdentifier: identifier)
                undoAction = .recreateReminder(before: before)
                itemTitle = before.title
                resultText = "deleted it."
            }
            changeLog.add(MacDataChangeRecord(
                elfIdentifier: elf.id,
                plainWords: approvedRequest.plainWords,
                itemTitle: itemTitle,
                undoAction: undoAction
            ))
            return ElfEffectPerformanceResult(happened: true, resultText: resultText + MacDataChangeLog.undoHintForTheModel)
        } catch {
            return ElfEffectPerformanceResult(happened: false, resultText: error.localizedDescription)
        }
    }
}

// MARK: - Undo

/// How to put one change back, with what the item must still be for it to apply.
nonisolated enum MacDataUndoAction: Codable, Equatable, Sendable {
    case removeCreatedEvent(reference: MacCalendarEventReference, created: MacCalendarEventFields)
    case restoreEvent(reference: MacCalendarEventReference, before: MacCalendarEventFields, after: MacCalendarEventFields)
    case recreateEvent(before: MacCalendarEventFields)
    case removeCreatedReminder(identifier: String, created: MacReminderFields)
    case restoreReminder(identifier: String, before: MacReminderFields, after: MacReminderFields)
    case recreateReminder(before: MacReminderFields)

    /// What it changed, in the app's language, from the change itself (the saved words stay English).
    var shownPlainWords: String {
        switch self {
        case .removeCreatedEvent: return CalendarChangeEffect.shownPlainWords(for: .add)
        case .restoreEvent: return CalendarChangeEffect.shownPlainWords(for: .change)
        case .recreateEvent: return CalendarChangeEffect.shownPlainWords(for: .delete)
        case .removeCreatedReminder: return ReminderChangeEffect.shownPlainWords(for: .add)
        case let .restoreReminder(_, before, after):
            return ReminderChangeEffect.shownPlainWords(for: ReminderChangeEffect.changeKind(before: before, after: after))
        case .recreateReminder: return ReminderChangeEffect.shownPlainWords(for: .delete)
        }
    }

    /// Which switch's data it changed.
    var group: MacDataToolGroup {
        switch self {
        case .removeCreatedEvent, .restoreEvent, .recreateEvent: return .calendar
        case .removeCreatedReminder, .restoreReminder, .recreateReminder: return .reminders
        }
    }
}

/// One approved change to Calendar or Reminders, as Settings lists it with Undo.
nonisolated struct MacDataChangeRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let date: Date
    let elfIdentifier: String
    /// "Add an event to your calendar", in English (saved); Settings shows `shownPlainWords`.
    let plainWords: String
    /// The event's or reminder's title, shown only on this Mac in Settings.
    let itemTitle: String
    let undoAction: MacDataUndoAction
    var isUndone: Bool

    init(id: UUID = UUID(), date: Date = Date(), elfIdentifier: String, plainWords: String, itemTitle: String, undoAction: MacDataUndoAction) {
        self.id = id
        self.date = date
        self.elfIdentifier = elfIdentifier
        self.plainWords = plainWords
        self.itemTitle = itemTitle
        self.undoAction = undoAction
        self.isUndone = false
    }
}

nonisolated enum MacDataUndoError: LocalizedError, Equatable {
    case unknownChange
    case alreadyUndone
    /// The item was changed (or removed) since, so putting it back would undo someone else's change.
    case changedSince
    case couldNotUndo(String)

    var errorDescription: String? {
        switch self {
        case .unknownChange:
            return String(localized: "That change isn't in the list any more.", comment: "Undo of a Calendar or Reminders change failed.")
        case .alreadyUndone:
            return String(localized: "That change was undone already.", comment: "Undo of a Calendar or Reminders change failed.")
        case .changedSince:
            return String(
                localized: "It changed since, so it wasn't put back. Change it in Calendar or Reminders.",
                comment: "Undo of a Calendar or Reminders change failed: the item changed."
            )
        case let .couldNotUndo(reason):
            return String(
                localized: "It couldn't be put back: \(reason)",
                comment: "Undo of a Calendar or Reminders change failed; the reason."
            )
        }
    }
}

/// The approved changes to Calendar and Reminders, newest last, kept on this
/// Mac (Application Support/elfhub/MacDataChanges.json; a throwaway file in
/// the unit-test host) so each can be undone while the item hasn't changed since.
@MainActor
final class MacDataChangeLog: ObservableObject {
    static let maximumRecordCount = 100
    static let undoHintForTheModel = " the user can undo it in Settings › Tools and capabilities."

    let fileURL: URL
    /// Bumped on each change, so Settings refreshes.
    @Published private(set) var revision = 0

    init(fileURL: URL = MacDataChangeLog.defaultFileURL) {
        self.fileURL = fileURL
    }

    nonisolated static var defaultFileURL: URL {
        if CompanionManager.isRunningUnitTests {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("elfhub-tests-mac-data-changes-\(ProcessInfo.processInfo.processIdentifier).json")
        }
        let applicationSupportDirectoryURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return applicationSupportDirectoryURL.appendingPathComponent("elfhub", isDirectory: true).appendingPathComponent("MacDataChanges.json")
    }

    func records() -> [MacDataChangeRecord] {
        guard let storedData = try? Data(contentsOf: fileURL) else { return [] }
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        return (try? jsonDecoder.decode([MacDataChangeRecord].self, from: storedData)) ?? []
    }

    func add(_ changeRecord: MacDataChangeRecord) {
        save(Array((records() + [changeRecord]).suffix(Self.maximumRecordCount)))
    }

    /// Forgets one group's changes (its switch was turned off): nothing of that data stays here.
    func removeRecords(of group: MacDataToolGroup) {
        let storedRecords = records()
        let keptRecords = storedRecords.filter { $0.undoAction.group != group }
        guard keptRecords.count != storedRecords.count else { return }
        save(keptRecords)
    }

    /// Puts one change back, only while the item still holds what the change made.
    func undo(
        recordIdentifier: UUID,
        calendarDataSource: CalendarDataSource,
        remindersDataSource: RemindersDataSource
    ) async throws {
        var storedRecords = records()
        guard let recordIndex = storedRecords.firstIndex(where: { $0.id == recordIdentifier }) else { throw MacDataUndoError.unknownChange }
        guard !storedRecords[recordIndex].isUndone else { throw MacDataUndoError.alreadyUndone }
        do {
            switch storedRecords[recordIndex].undoAction {
            case let .removeCreatedEvent(reference, created):
                guard created.isSameEvent(as: calendarDataSource.event(reference)?.fields) else { throw MacDataUndoError.changedSince }
                try calendarDataSource.deleteEvent(reference)
            case let .restoreEvent(reference, before, after):
                guard after.isSameEvent(as: calendarDataSource.event(reference)?.fields) else { throw MacDataUndoError.changedSince }
                _ = try calendarDataSource.updateEvent(reference, to: before)
            case let .recreateEvent(before):
                // A deleted occurrence of a repeating event comes back as a single event.
                var recreatedFields = before
                recreatedFields.recurrence = nil
                _ = try calendarDataSource.createEvent(recreatedFields)
            case let .removeCreatedReminder(identifier, created):
                guard created.isSameReminder(as: await remindersDataSource.reminder(withIdentifier: identifier)?.fields) else { throw MacDataUndoError.changedSince }
                try remindersDataSource.deleteReminder(withIdentifier: identifier)
            case let .restoreReminder(identifier, before, after):
                guard after.isSameReminder(as: await remindersDataSource.reminder(withIdentifier: identifier)?.fields) else { throw MacDataUndoError.changedSince }
                _ = try remindersDataSource.updateReminder(withIdentifier: identifier, to: before)
            case let .recreateReminder(before):
                _ = try remindersDataSource.createReminder(before)
            }
        } catch let undoError as MacDataUndoError {
            throw undoError
        } catch {
            throw MacDataUndoError.couldNotUndo(error.localizedDescription)
        }
        storedRecords[recordIndex].isUndone = true
        save(storedRecords)
    }

    private func save(_ storedRecords: [MacDataChangeRecord]) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let jsonEncoder = JSONEncoder()
            jsonEncoder.dateEncodingStrategy = .iso8601
            jsonEncoder.outputFormatting = [.sortedKeys]
            try jsonEncoder.encode(storedRecords).write(to: fileURL, options: .atomic)
            revision += 1
        } catch {
            print("⚠️ Mac data changes: couldn't save: \(error)")
        }
    }
}
