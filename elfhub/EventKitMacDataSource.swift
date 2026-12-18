//
//  EventKitMacDataSource.swift
//  elfhub
//
//  The real Calendar and Reminders behind `CalendarDataSource` and
//  `RemindersDataSource`, through EventKit. Full access is asked for only
//  when the user turns a group's switch on in Settings (never at launch),
//  with the usage strings in Info.plist. The unit-test host never makes
//  one (CompanionManager uses the in-memory stand-ins there), so no test
//  touches the user's real calendars.
//

import EventKit
import Foundation

@MainActor
final class EventKitMacDataSource: CalendarDataSource {
    /// Made on first use, so nothing touches EventKit until a group is used.
    private lazy var eventStore = EKEventStore()

    // MARK: Access

    nonisolated static func accessStatus(for entityType: EKEntityType) -> MacDataAccessStatus {
        switch EKEventStore.authorizationStatus(for: entityType) {
        case .fullAccess: return .granted
        case .writeOnly: return .writeOnly
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    var accessStatus: MacDataAccessStatus { Self.accessStatus(for: .event) }
    var remindersAccessStatus: MacDataAccessStatus { Self.accessStatus(for: .reminder) }

    func requestFullAccess() async -> MacDataAccessStatus {
        _ = try? await eventStore.requestFullAccessToEvents()
        eventStore.reset()
        return accessStatus
    }

    func requestFullAccessToReminders() async -> MacDataAccessStatus {
        _ = try? await eventStore.requestFullAccessToReminders()
        eventStore.reset()
        return remindersAccessStatus
    }

    // MARK: Calendar

    func calendars() -> [MacCalendarSummary] {
        guard accessStatus == .granted else { return [] }
        return eventStore.calendars(for: .event).map(Self.summary)
    }

    func events(from startDate: Date, to endDate: Date) -> [MacCalendarEvent] {
        guard accessStatus == .granted else { return [] }
        let predicate = eventStore.predicateForEvents(withStart: startDate, end: endDate, calendars: nil)
        return eventStore.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }
            .compactMap(Self.event)
    }

    func event(_ reference: MacCalendarEventReference) -> MacCalendarEvent? {
        ekEvent(reference).flatMap(Self.event)
    }

    func createEvent(_ fields: MacCalendarEventFields) throws -> MacCalendarEvent {
        guard accessStatus == .granted else { throw MacDataSourceError.noAccess }
        let newEvent = EKEvent(eventStore: eventStore)
        try apply(fields, to: newEvent, includingRecurrence: true)
        try save(newEvent)
        guard let createdEvent = Self.event(newEvent) else { throw MacDataSourceError.couldNotSave("it has no identifier") }
        return createdEvent
    }

    func updateEvent(_ reference: MacCalendarEventReference, to fields: MacCalendarEventFields) throws -> MacCalendarEvent {
        guard accessStatus == .granted else { throw MacDataSourceError.noAccess }
        guard let existingEvent = ekEvent(reference) else { throw MacDataSourceError.notFound }
        try apply(fields, to: existingEvent, includingRecurrence: false)
        try save(existingEvent)
        guard let updatedEvent = Self.event(existingEvent) else { throw MacDataSourceError.notFound }
        return updatedEvent
    }

    func deleteEvent(_ reference: MacCalendarEventReference) throws {
        guard accessStatus == .granted else { throw MacDataSourceError.noAccess }
        guard let existingEvent = ekEvent(reference) else { throw MacDataSourceError.notFound }
        do {
            try eventStore.remove(existingEvent, span: .thisEvent, commit: true)
        } catch {
            throw MacDataSourceError.couldNotSave(error.localizedDescription)
        }
    }

    /// The one occurrence a reference names: same identifier, same start.
    private func ekEvent(_ reference: MacCalendarEventReference) -> EKEvent? {
        guard accessStatus == .granted else { return nil }
        let searchStart = reference.occurrenceStartDate.addingTimeInterval(-1)
        let searchEnd = reference.occurrenceStartDate.addingTimeInterval(2 * 86_400)
        let predicate = eventStore.predicateForEvents(withStart: searchStart, end: searchEnd, calendars: nil)
        return eventStore.events(matching: predicate).first { candidateEvent in
            candidateEvent.eventIdentifier == reference.eventIdentifier
                && abs(candidateEvent.startDate.timeIntervalSince(reference.occurrenceStartDate)) < 1
        }
    }

    private func apply(_ fields: MacCalendarEventFields, to event: EKEvent, includingRecurrence: Bool) throws {
        guard let calendar = eventStore.calendar(withIdentifier: fields.calendarIdentifier), calendar.allowsContentModifications else {
            throw MacDataSourceError.calendarNotFound
        }
        event.calendar = calendar
        event.title = fields.title
        event.startDate = fields.startDate
        event.endDate = fields.endDate
        event.isAllDay = fields.isAllDay
        event.location = fields.location
        event.notes = fields.notes
        if includingRecurrence, let recurrence = fields.recurrence {
            event.recurrenceRules = [Self.recurrenceRule(recurrence)]
        }
    }

    private func save(_ event: EKEvent) throws {
        do {
            try eventStore.save(event, span: .thisEvent, commit: true)
        } catch {
            throw MacDataSourceError.couldNotSave(error.localizedDescription)
        }
    }

    private static func summary(_ calendar: EKCalendar) -> MacCalendarSummary {
        MacCalendarSummary(
            identifier: calendar.calendarIdentifier,
            title: calendar.title,
            allowsChanges: calendar.allowsContentModifications,
            accountName: calendar.source?.title
        )
    }

    private static func event(_ event: EKEvent) -> MacCalendarEvent? {
        guard let eventIdentifier = event.eventIdentifier, let calendar = event.calendar else { return nil }
        return MacCalendarEvent(
            reference: MacCalendarEventReference(eventIdentifier: eventIdentifier, occurrenceStartDate: event.startDate),
            fields: MacCalendarEventFields(
                title: event.title ?? "",
                calendarIdentifier: calendar.calendarIdentifier,
                calendarTitle: calendar.title,
                startDate: event.startDate,
                endDate: event.endDate,
                isAllDay: event.isAllDay,
                location: emptyAsNil(event.location),
                notes: emptyAsNil(event.notes),
                recurrence: event.recurrenceRules?.first.flatMap(recurrence),
                timeZoneIdentifier: TimeZone.current.identifier,
                // An invitation (someone else organised it) or an event with invitees.
                hasInvitees: event.hasAttendees || (event.organizer.map { !$0.isCurrentUser } ?? false)
            )
        )
    }

    // MARK: Reminders

    func lists() -> [MacCalendarSummary] {
        guard remindersAccessStatus == .granted else { return [] }
        return eventStore.calendars(for: .reminder).map(Self.summary)
    }

    func reminders(includingCompleted: Bool) async -> [MacReminder] {
        guard remindersAccessStatus == .granted else { return [] }
        let predicate = includingCompleted
            ? eventStore.predicateForReminders(in: nil)
            : eventStore.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        return await withCheckedContinuation { continuation in
            // EventKit answers on its own queue; the values are made there and only they cross back.
            eventStore.fetchReminders(matching: predicate) { fetchedReminders in
                continuation.resume(returning: (fetchedReminders ?? []).compactMap(Self.reminder))
            }
        }
    }

    func reminder(withIdentifier identifier: String) async -> MacReminder? {
        guard remindersAccessStatus == .granted else { return nil }
        return (eventStore.calendarItem(withIdentifier: identifier) as? EKReminder).flatMap(Self.reminder)
    }

    func createReminder(_ fields: MacReminderFields) throws -> MacReminder {
        guard remindersAccessStatus == .granted else { throw MacDataSourceError.noAccess }
        let newReminder = EKReminder(eventStore: eventStore)
        try apply(fields, to: newReminder, includingRecurrence: true)
        try save(newReminder)
        guard let createdReminder = Self.reminder(newReminder) else { throw MacDataSourceError.couldNotSave("it has no identifier") }
        return createdReminder
    }

    func updateReminder(withIdentifier identifier: String, to fields: MacReminderFields) throws -> MacReminder {
        guard remindersAccessStatus == .granted else { throw MacDataSourceError.noAccess }
        guard let existingReminder = eventStore.calendarItem(withIdentifier: identifier) as? EKReminder else { throw MacDataSourceError.notFound }
        try apply(fields, to: existingReminder, includingRecurrence: false)
        try save(existingReminder)
        guard let updatedReminder = Self.reminder(existingReminder) else { throw MacDataSourceError.notFound }
        return updatedReminder
    }

    func deleteReminder(withIdentifier identifier: String) throws {
        guard remindersAccessStatus == .granted else { throw MacDataSourceError.noAccess }
        guard let existingReminder = eventStore.calendarItem(withIdentifier: identifier) as? EKReminder else { throw MacDataSourceError.notFound }
        do {
            try eventStore.remove(existingReminder, commit: true)
        } catch {
            throw MacDataSourceError.couldNotSave(error.localizedDescription)
        }
    }

    private func apply(_ fields: MacReminderFields, to reminder: EKReminder, includingRecurrence: Bool) throws {
        guard let list = eventStore.calendar(withIdentifier: fields.listIdentifier), list.allowsContentModifications else {
            throw MacDataSourceError.calendarNotFound
        }
        reminder.calendar = list
        reminder.title = fields.title
        reminder.notes = fields.notes
        reminder.isCompleted = fields.isCompleted
        if let dueDate = fields.dueDate {
            var gregorianCalendar = Calendar(identifier: .gregorian)
            gregorianCalendar.timeZone = TimeZone(identifier: fields.timeZoneIdentifier) ?? .current
            let componentNames: Set<Calendar.Component> = fields.dueDateIncludesTime
                ? [.year, .month, .day, .hour, .minute]
                : [.year, .month, .day]
            var dueDateComponents = gregorianCalendar.dateComponents(componentNames, from: dueDate)
            dueDateComponents.calendar = gregorianCalendar
            dueDateComponents.timeZone = fields.dueDateIncludesTime ? gregorianCalendar.timeZone : nil
            reminder.dueDateComponents = dueDateComponents
        } else {
            reminder.dueDateComponents = nil
        }
        if includingRecurrence, let recurrence = fields.recurrence {
            reminder.recurrenceRules = [Self.recurrenceRule(recurrence)]
        }
    }

    private func save(_ reminder: EKReminder) throws {
        do {
            try eventStore.save(reminder, commit: true)
        } catch {
            throw MacDataSourceError.couldNotSave(error.localizedDescription)
        }
    }

    nonisolated private static func reminder(_ reminder: EKReminder) -> MacReminder? {
        guard let list = reminder.calendar else { return nil }
        let dueDateComponents = reminder.dueDateComponents
        var gregorianCalendar = Calendar(identifier: .gregorian)
        gregorianCalendar.timeZone = dueDateComponents?.timeZone ?? .current
        let dueDate = dueDateComponents.flatMap { gregorianCalendar.date(from: $0) }
        return MacReminder(
            identifier: reminder.calendarItemIdentifier,
            fields: MacReminderFields(
                title: reminder.title ?? "",
                listIdentifier: list.calendarIdentifier,
                listTitle: list.title,
                dueDate: dueDate,
                dueDateIncludesTime: dueDateComponents?.hour != nil,
                notes: emptyAsNil(reminder.notes),
                isCompleted: reminder.isCompleted,
                recurrence: reminder.recurrenceRules?.first.flatMap(recurrence),
                timeZoneIdentifier: TimeZone.current.identifier
            )
        )
    }

    // MARK: Shared

    nonisolated private static func emptyAsNil(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    private static func recurrenceRule(_ recurrence: MacDataRecurrence) -> EKRecurrenceRule {
        let frequency: EKRecurrenceFrequency
        switch recurrence.frequency {
        case .daily: frequency = .daily
        case .weekly: frequency = .weekly
        case .monthly: frequency = .monthly
        case .yearly: frequency = .yearly
        }
        return EKRecurrenceRule(recurrenceWith: frequency, interval: recurrence.interval, end: nil)
    }

    nonisolated private static func recurrence(_ recurrenceRule: EKRecurrenceRule) -> MacDataRecurrence? {
        let frequency: MacDataRecurrenceFrequency
        switch recurrenceRule.frequency {
        case .daily: frequency = .daily
        case .weekly: frequency = .weekly
        case .monthly: frequency = .monthly
        case .yearly: frequency = .yearly
        @unknown default: return nil
        }
        return MacDataRecurrence(frequency: frequency, interval: recurrenceRule.interval)
    }
}

/// The reminders side of the same EventKit store: `RemindersDataSource`
/// names its access the same way as `CalendarDataSource`, so each group
/// gets its own small view of the one store.
@MainActor
final class EventKitRemindersDataSource: RemindersDataSource {
    private let eventKitDataSource: EventKitMacDataSource

    init(eventKitDataSource: EventKitMacDataSource) {
        self.eventKitDataSource = eventKitDataSource
    }

    var accessStatus: MacDataAccessStatus { eventKitDataSource.remindersAccessStatus }
    func requestFullAccess() async -> MacDataAccessStatus { await eventKitDataSource.requestFullAccessToReminders() }
    func lists() -> [MacCalendarSummary] { eventKitDataSource.lists() }
    func reminders(includingCompleted: Bool) async -> [MacReminder] { await eventKitDataSource.reminders(includingCompleted: includingCompleted) }
    func reminder(withIdentifier identifier: String) async -> MacReminder? { await eventKitDataSource.reminder(withIdentifier: identifier) }
    func createReminder(_ fields: MacReminderFields) throws -> MacReminder { try eventKitDataSource.createReminder(fields) }
    func updateReminder(withIdentifier identifier: String, to fields: MacReminderFields) throws -> MacReminder {
        try eventKitDataSource.updateReminder(withIdentifier: identifier, to: fields)
    }
    func deleteReminder(withIdentifier identifier: String) throws { try eventKitDataSource.deleteReminder(withIdentifier: identifier) }
}
