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
            "Title: \(oneLine(fields.title))",
            "Calendar: \(oneLine(fields.calendarTitle))",
        ]
        if fields.isAllDay {
            lines.append("All day: \(timeText(fields.startDate, timeZoneIdentifier: fields.timeZoneIdentifier, includesTime: false))")
            // The last day itself, whether the end is stored as the midnight after it or as 23:59:59 on it.
            lines.append("Last day: \(timeText(fields.allDayLastDay, timeZoneIdentifier: fields.timeZoneIdentifier, includesTime: false))")
        } else {
            lines.append("Starts: \(timeText(fields.startDate, timeZoneIdentifier: fields.timeZoneIdentifier, includesTime: true))")
            lines.append("Ends: \(timeText(fields.endDate, timeZoneIdentifier: fields.timeZoneIdentifier, includesTime: true))")
        }
        if let location = fields.location, !location.isEmpty { lines.append("Location: \(oneLine(location))") }
        // Notes keep their text, but a line break in them shows as its code point, so it can't fake a card line.
        if let notes = fields.notes, !notes.isEmpty { lines.append("Notes: \(oneLine(notes))") }
        if let recurrence = fields.recurrence { lines.append("Repeats: \(recurrence.description)") }
        return lines
    }

    static func reminderLines(_ fields: MacReminderFields) -> [String] {
        var lines = [
            "Title: \(oneLine(fields.title))",
            "List: \(oneLine(fields.listTitle))",
        ]
        if let dueDate = fields.dueDate {
            lines.append("Due: \(timeText(dueDate, timeZoneIdentifier: fields.timeZoneIdentifier, includesTime: fields.dueDateIncludesTime))")
        }
        if let notes = fields.notes, !notes.isEmpty { lines.append("Notes: \(oneLine(notes))") }
        if let recurrence = fields.recurrence { lines.append("Repeats: \(recurrence.description)") }
        lines.append("Done: \(fields.isCompleted ? "yes" : "no")")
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
            let beforeValue = beforeValues.first { $0.label == label }?.value ?? "(none)"
            let afterValue = afterValues.first { $0.label == label }?.value ?? "(none)"
            return beforeValue == afterValue ? nil : "\(label): \(beforeValue) → \(afterValue)"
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

    static func plainWords(for payload: Payload) -> String {
        switch payload {
        case .create: return "Add an event to your calendar"
        case .change: return "Change an event in your calendar"
        case .delete: return "Delete an event from your calendar"
        }
    }

    static func displayText(for payload: Payload) -> String {
        switch payload {
        case let .create(fields):
            return (["New event"] + MacDataCardText.eventLines(fields)).joined(separator: "\n")
        case let .change(_, before, after):
            let identifyingLine = "Event: \(MacDataCardText.oneLine(before.title)) (\(MacDataCardText.oneLine(before.calendarTitle))), " +
                MacDataCardText.timeText(before.startDate, timeZoneIdentifier: before.timeZoneIdentifier, includesTime: !before.isAllDay)
            var lines = [identifyingLine]
            lines += MacDataCardText.changedLines(before: MacDataCardText.eventLines(before), after: MacDataCardText.eventLines(after))
            if before.recurrence != nil || after.recurrence != nil { lines.append("Only this occurrence changes.") }
            return lines.joined(separator: "\n")
        case let .delete(_, before):
            var lines = ["Delete event"] + MacDataCardText.eventLines(before)
            if before.recurrence != nil { lines.append("Only this occurrence is deleted.") }
            return lines.joined(separator: "\n")
        }
    }

    static func alwaysAllowOffer(for payload: Payload) -> ElfEffectAlwaysAllowProposal<AlwaysAllowPattern>? {
        // Only a one-off event: a repeating one always asks.
        guard case let .create(fields) = payload, fields.recurrence == nil else { return nil }
        return ElfEffectAlwaysAllowProposal(
            pattern: AlwaysAllowPattern(createsInCalendarIdentifier: fields.calendarIdentifier),
            label: "Add events to your “\(fields.calendarTitle)” calendar"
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

    static func plainWords(for payload: Payload) -> String {
        switch payload {
        case .create:
            return "Add a reminder"
        case let .change(_, before, after):
            var completedOnly = before
            completedOnly.isCompleted = after.isCompleted
            if completedOnly == after, before.isCompleted != after.isCompleted {
                return after.isCompleted ? "Mark a reminder as done" : "Mark a reminder as not done"
            }
            return "Change a reminder"
        case .delete:
            return "Delete a reminder"
        }
    }

    static func displayText(for payload: Payload) -> String {
        switch payload {
        case let .create(fields):
            return (["New reminder"] + MacDataCardText.reminderLines(fields)).joined(separator: "\n")
        case let .change(_, before, after):
            let lines = ["Reminder: \(MacDataCardText.oneLine(before.title)) (\(MacDataCardText.oneLine(before.listTitle)))"]
                + MacDataCardText.changedLines(before: MacDataCardText.reminderLines(before), after: MacDataCardText.reminderLines(after))
            return lines.joined(separator: "\n")
        case let .delete(_, before):
            return (["Delete reminder"] + MacDataCardText.reminderLines(before)).joined(separator: "\n")
        }
    }

    static func alwaysAllowOffer(for payload: Payload) -> ElfEffectAlwaysAllowProposal<AlwaysAllowPattern>? {
        // Only a one-off reminder: a repeating one always asks.
        guard case let .create(fields) = payload, fields.recurrence == nil else { return nil }
        return ElfEffectAlwaysAllowProposal(
            pattern: AlwaysAllowPattern(createsInListIdentifier: fields.listIdentifier),
            label: "Add reminders to your “\(fields.listTitle)” list"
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
    /// "Add an event to your calendar".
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
        case .unknownChange: return "That change isn't in the list any more."
        case .alreadyUndone: return "That change was undone already."
        case .changedSince: return "It changed since, so it wasn't put back. Change it in Calendar or Reminders."
        case let .couldNotUndo(reason): return "It couldn't be put back: \(reason)"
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
