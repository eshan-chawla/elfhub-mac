//
//  MacDataSources.swift
//  elfhub
//
//  The seams between the Calendar and Reminders tools and the user's data:
//  one protocol per tool group (`CalendarDataSource`, `RemindersDataSource`),
//  the values that cross them, and in-memory stand-ins. The app uses the
//  real stores (EventKitMacDataSource); the unit-test host and the tests use
//  the stand-ins, so no test ever touches the real Calendar or Reminders.
//  Contacts and Messages (R5) add their own protocols beside these.
//

import Foundation

/// Whether elfhub may read and change this kind of data, as macOS says.
nonisolated enum MacDataAccessStatus: Equatable, Sendable {
    case notDetermined
    /// Full access: read and change.
    case granted
    case denied
    /// A profile or parental control blocks it.
    case restricted
    /// Add-only access (granted to another app's request), which can't read.
    case writeOnly
    /// Nothing to read on this Mac (Messages was never set up here).
    case unavailable
}

/// A calendar or a reminders list.
nonisolated struct MacCalendarSummary: Codable, Equatable, Sendable {
    let identifier: String
    let title: String
    /// False for subscribed and read-only calendars.
    let allowsChanges: Bool
    /// The account it belongs to ("iCloud", "Work Exchange"), shown when two share a title.
    var accountName: String? = nil
}

nonisolated enum MacDataRecurrenceFrequency: String, Codable, CaseIterable, Sendable {
    case daily
    case weekly
    case monthly
    case yearly
}

/// "Every 2 weeks": how an event or reminder repeats, forever.
nonisolated struct MacDataRecurrence: Codable, Equatable, Sendable {
    let frequency: MacDataRecurrenceFrequency
    let interval: Int

    /// "every week", "every 2 months".
    // Not localized: the Elf reads it in Calendar and Reminders results, and the card shows the same words.
    var description: String {
        let unitName: String
        switch frequency {
        case .daily: unitName = "day"
        case .weekly: unitName = "week"
        case .monthly: unitName = "month"
        case .yearly: unitName = "year"
        }
        return interval <= 1 ? "every \(unitName)" : "every \(interval) \(unitName)s"
    }
}

/// What an event is: everything the card shows and the store writes.
nonisolated struct MacCalendarEventFields: Codable, Equatable, Sendable {
    var title: String
    var calendarIdentifier: String
    /// The calendar's name as it was read, for the card; the identifier decides.
    var calendarTitle: String
    var startDate: Date
    var endDate: Date
    var isAllDay: Bool
    var location: String?
    var notes: String?
    /// Set only when creating; an existing event's repeating isn't changed here.
    var recurrence: MacDataRecurrence?
    /// The zone the card's times are shown in, so the card's text depends on the payload alone.
    var timeZoneIdentifier: String
    /// True when the event has invitees, or someone else organised it (an
    /// invitation): Elfs never change or delete such an event, since the
    /// user decides how the others are told. Creating never adds invitees.
    var hasInvitees: Bool = false

    /// The same event, whichever zone each was shown in and whatever its
    /// calendar's name reads as (the identifier decides). An all-day event's
    /// end matches within a second: EventKit gives 23:59:59 on the last day
    /// where elfhub writes midnight after it.
    func isSameEvent(as otherFields: MacCalendarEventFields?) -> Bool {
        guard var comparedFields = otherFields else { return false }
        comparedFields.timeZoneIdentifier = timeZoneIdentifier
        comparedFields.calendarTitle = calendarTitle
        if isAllDay, comparedFields.isAllDay, abs(comparedFields.endDate.timeIntervalSince(endDate)) <= 1 {
            comparedFields.endDate = endDate
        }
        return comparedFields == self
    }

    /// An all-day event's last day (its end is exclusive midnight or 23:59:59 on that day).
    var allDayLastDay: Date {
        endDate.addingTimeInterval(-1)
    }
}

extension MacCalendarEventFields {
    private enum CodingKeys: String, CodingKey {
        case title, calendarIdentifier, calendarTitle, startDate, endDate, isAllDay, location, notes, recurrence
        case timeZoneIdentifier, hasInvitees
    }

    /// A card or change record saved before invitees were read counts as none.
    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        calendarIdentifier = try container.decode(String.self, forKey: .calendarIdentifier)
        calendarTitle = try container.decode(String.self, forKey: .calendarTitle)
        startDate = try container.decode(Date.self, forKey: .startDate)
        endDate = try container.decode(Date.self, forKey: .endDate)
        isAllDay = try container.decode(Bool.self, forKey: .isAllDay)
        location = try container.decodeIfPresent(String.self, forKey: .location)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
        recurrence = try container.decodeIfPresent(MacDataRecurrence.self, forKey: .recurrence)
        timeZoneIdentifier = try container.decode(String.self, forKey: .timeZoneIdentifier)
        hasInvitees = try container.decodeIfPresent(Bool.self, forKey: .hasInvitees) ?? false
    }
}

/// One occurrence of an event: a repeating event shares its identifier across occurrences.
nonisolated struct MacCalendarEventReference: Codable, Hashable, Sendable {
    let eventIdentifier: String
    let occurrenceStartDate: Date

    /// What the find tool lists and the change tool takes back: "<identifier>@<start, ISO 8601>".
    var token: String {
        eventIdentifier + "@" + ISO8601DateFormatter().string(from: occurrenceStartDate)
    }

    init(eventIdentifier: String, occurrenceStartDate: Date) {
        self.eventIdentifier = eventIdentifier
        self.occurrenceStartDate = occurrenceStartDate
    }

    init?(token: String) {
        guard let separatorIndex = token.lastIndex(of: "@"),
              let occurrenceStartDate = ISO8601DateFormatter().date(from: String(token[token.index(after: separatorIndex)...])) else { return nil }
        let eventIdentifier = String(token[..<separatorIndex])
        guard !eventIdentifier.isEmpty else { return nil }
        self.init(eventIdentifier: eventIdentifier, occurrenceStartDate: occurrenceStartDate)
    }
}

nonisolated struct MacCalendarEvent: Codable, Equatable, Sendable {
    let reference: MacCalendarEventReference
    var fields: MacCalendarEventFields
}

nonisolated struct MacReminderFields: Codable, Equatable, Sendable {
    var title: String
    var listIdentifier: String
    var listTitle: String
    var dueDate: Date?
    /// False for a due day without a time.
    var dueDateIncludesTime: Bool
    var notes: String?
    var isCompleted: Bool
    /// Set only when creating.
    var recurrence: MacDataRecurrence?
    var timeZoneIdentifier: String

    /// The same reminder, whichever zone each was shown in and whatever its list's name reads as.
    func isSameReminder(as otherFields: MacReminderFields?) -> Bool {
        guard var comparedFields = otherFields else { return false }
        comparedFields.timeZoneIdentifier = timeZoneIdentifier
        comparedFields.listTitle = listTitle
        return comparedFields == self
    }
}

nonisolated struct MacReminder: Codable, Equatable, Sendable {
    let identifier: String
    var fields: MacReminderFields
}

nonisolated enum MacDataSourceError: LocalizedError, Equatable {
    case noAccess
    case notFound
    case calendarNotFound
    case couldNotSave(String)
    case couldNotRead(String)

    // Not localized: these reasons go back to the Elf as tool results.
    var errorDescription: String? {
        switch self {
        case .noAccess: return "elfhub doesn't have full access to it in System Settings."
        case .notFound: return "it isn't there any more."
        case .calendarNotFound: return "that calendar or list isn't there, or can't be changed."
        case let .couldNotSave(reason): return "it couldn't be saved: \(reason)"
        case let .couldNotRead(reason): return "it couldn't be read: \(reason)"
        }
    }
}

/// The user's calendars, behind a seam (EventKit in the app, memory in tests).
/// Changes apply to one occurrence of a repeating event.
@MainActor
protocol CalendarDataSource: AnyObject {
    var accessStatus: MacDataAccessStatus { get }
    /// Asks macOS for full access (only when the user turns the switch on).
    func requestFullAccess() async -> MacDataAccessStatus
    func calendars() -> [MacCalendarSummary]
    /// Occurrences that overlap the range, by start.
    func events(from startDate: Date, to endDate: Date) -> [MacCalendarEvent]
    func event(_ reference: MacCalendarEventReference) -> MacCalendarEvent?
    func createEvent(_ fields: MacCalendarEventFields) throws -> MacCalendarEvent
    func updateEvent(_ reference: MacCalendarEventReference, to fields: MacCalendarEventFields) throws -> MacCalendarEvent
    func deleteEvent(_ reference: MacCalendarEventReference) throws
}

/// The user's reminders, behind a seam.
@MainActor
protocol RemindersDataSource: AnyObject {
    var accessStatus: MacDataAccessStatus { get }
    func requestFullAccess() async -> MacDataAccessStatus
    func lists() -> [MacCalendarSummary]
    func reminders(includingCompleted: Bool) async -> [MacReminder]
    func reminder(withIdentifier identifier: String) async -> MacReminder?
    func createReminder(_ fields: MacReminderFields) throws -> MacReminder
    func updateReminder(withIdentifier identifier: String, to fields: MacReminderFields) throws -> MacReminder
    func deleteReminder(withIdentifier identifier: String) throws
}

// MARK: - In-memory stand-ins

/// Calendars kept in memory: the unit-test host's and the tests' store.
@MainActor
final class InMemoryCalendarDataSource: CalendarDataSource {
    var accessStatus: MacDataAccessStatus
    /// What `requestFullAccess` answers.
    var accessStatusAfterRequest: MacDataAccessStatus
    private let calendarSummaries: [MacCalendarSummary]
    private(set) var storedEvents: [MacCalendarEvent] = []
    private var nextEventNumber = 1
    /// Stores an all-day end as 23:59:59 on the last day, as EventKit reports it.
    var storesAllDayEndsAsLastSecond = false

    init(accessStatus: MacDataAccessStatus = .notDetermined, calendars: [MacCalendarSummary] = []) {
        self.accessStatus = accessStatus
        self.accessStatusAfterRequest = accessStatus == .notDetermined ? .granted : accessStatus
        self.calendarSummaries = calendars
    }

    func requestFullAccess() async -> MacDataAccessStatus {
        accessStatus = accessStatusAfterRequest
        return accessStatus
    }

    func calendars() -> [MacCalendarSummary] { calendarSummaries }

    func events(from startDate: Date, to endDate: Date) -> [MacCalendarEvent] {
        storedEvents
            .filter { $0.fields.endDate > startDate && $0.fields.startDate < endDate }
            .sorted { $0.fields.startDate < $1.fields.startDate }
    }

    func event(_ reference: MacCalendarEventReference) -> MacCalendarEvent? {
        storedEvents.first { $0.reference == reference }
    }

    func createEvent(_ fields: MacCalendarEventFields) throws -> MacCalendarEvent {
        guard calendarSummaries.contains(where: { $0.identifier == fields.calendarIdentifier && $0.allowsChanges }) else {
            throw MacDataSourceError.calendarNotFound
        }
        let createdEvent = MacCalendarEvent(
            reference: MacCalendarEventReference(eventIdentifier: "event-\(nextEventNumber)", occurrenceStartDate: fields.startDate),
            fields: storedFields(fields)
        )
        nextEventNumber += 1
        storedEvents.append(createdEvent)
        return createdEvent
    }

    func updateEvent(_ reference: MacCalendarEventReference, to fields: MacCalendarEventFields) throws -> MacCalendarEvent {
        guard let eventIndex = storedEvents.firstIndex(where: { $0.reference == reference }) else { throw MacDataSourceError.notFound }
        // Moving an occurrence moves its reference with it, as EventKit does.
        let updatedEvent = MacCalendarEvent(
            reference: MacCalendarEventReference(eventIdentifier: reference.eventIdentifier, occurrenceStartDate: fields.startDate),
            fields: storedFields(fields)
        )
        storedEvents[eventIndex] = updatedEvent
        return updatedEvent
    }

    private func storedFields(_ fields: MacCalendarEventFields) -> MacCalendarEventFields {
        guard storesAllDayEndsAsLastSecond, fields.isAllDay else { return fields }
        var lastSecondFields = fields
        lastSecondFields.endDate = fields.allDayLastDay
        return lastSecondFields
    }

    func deleteEvent(_ reference: MacCalendarEventReference) throws {
        guard storedEvents.contains(where: { $0.reference == reference }) else { throw MacDataSourceError.notFound }
        storedEvents.removeAll { $0.reference == reference }
    }
}

/// Reminders kept in memory: the unit-test host's and the tests' store.
@MainActor
final class InMemoryRemindersDataSource: RemindersDataSource {
    var accessStatus: MacDataAccessStatus
    var accessStatusAfterRequest: MacDataAccessStatus
    private let listSummaries: [MacCalendarSummary]
    private(set) var storedReminders: [MacReminder] = []
    private var nextReminderNumber = 1

    init(accessStatus: MacDataAccessStatus = .notDetermined, lists: [MacCalendarSummary] = []) {
        self.accessStatus = accessStatus
        self.accessStatusAfterRequest = accessStatus == .notDetermined ? .granted : accessStatus
        self.listSummaries = lists
    }

    func requestFullAccess() async -> MacDataAccessStatus {
        accessStatus = accessStatusAfterRequest
        return accessStatus
    }

    func lists() -> [MacCalendarSummary] { listSummaries }

    func reminders(includingCompleted: Bool) async -> [MacReminder] {
        storedReminders.filter { includingCompleted || !$0.fields.isCompleted }
    }

    func reminder(withIdentifier identifier: String) async -> MacReminder? {
        storedReminders.first { $0.identifier == identifier }
    }

    func createReminder(_ fields: MacReminderFields) throws -> MacReminder {
        guard listSummaries.contains(where: { $0.identifier == fields.listIdentifier && $0.allowsChanges }) else {
            throw MacDataSourceError.calendarNotFound
        }
        let createdReminder = MacReminder(identifier: "reminder-\(nextReminderNumber)", fields: fields)
        nextReminderNumber += 1
        storedReminders.append(createdReminder)
        return createdReminder
    }

    func updateReminder(withIdentifier identifier: String, to fields: MacReminderFields) throws -> MacReminder {
        guard let reminderIndex = storedReminders.firstIndex(where: { $0.identifier == identifier }) else { throw MacDataSourceError.notFound }
        storedReminders[reminderIndex].fields = fields
        return storedReminders[reminderIndex]
    }

    func deleteReminder(withIdentifier identifier: String) throws {
        guard storedReminders.contains(where: { $0.identifier == identifier }) else { throw MacDataSourceError.notFound }
        storedReminders.removeAll { $0.identifier == identifier }
    }
}

// MARK: - Dates

/// How the tools read the model's dates and write them back: the user's own
/// time zone, "2026-12-19T15:00", "2026-12-19 15:00", "2026-12-19", "today",
/// "tomorrow", either with a time ("tomorrow 09:30").
nonisolated struct MacDataDateFormats: Sendable {
    let timeZone: TimeZone

    struct ParsedDate: Equatable, Sendable {
        let date: Date
        let includesTime: Bool
    }

    private var gregorianCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private func formatter(_ format: String) -> DateFormatter {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = timeZone
        dateFormatter.dateFormat = format
        return dateFormatter
    }

    func parsedDate(_ text: String, now: Date) -> ParsedDate? {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else { return nil }
        let lowercasedText = trimmedText.lowercased()
        for (relativeWord, dayOffset) in [("today", 0), ("tomorrow", 1)] where lowercasedText.hasPrefix(relativeWord) {
            guard let relativeDay = gregorianCalendar.date(byAdding: .day, value: dayOffset, to: gregorianCalendar.startOfDay(for: now)) else { return nil }
            let timeText = lowercasedText.dropFirst(relativeWord.count).trimmingCharacters(in: .whitespaces)
            if timeText.isEmpty { return ParsedDate(date: relativeDay, includesTime: false) }
            let dayText = formatter("yyyy-MM-dd").string(from: relativeDay)
            return parsedDate(dayText + "T" + timeText, now: now)
        }
        for format in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss"] {
            if let parsed = formatter(format).date(from: trimmedText) { return ParsedDate(date: parsed, includesTime: true) }
        }
        if let parsed = formatter("yyyy-MM-dd").date(from: trimmedText) { return ParsedDate(date: parsed, includesTime: false) }
        // With its own zone ("2026-12-19T15:00:00Z", "…-08:00").
        let zonedFormatter = ISO8601DateFormatter()
        if let parsed = zonedFormatter.date(from: trimmedText) { return ParsedDate(date: parsed, includesTime: true) }
        return nil
    }

    /// "2026-12-19 15:00", how results list a time (and how the model can write it back).
    func listedDateText(_ date: Date) -> String {
        formatter("yyyy-MM-dd HH:mm").string(from: date)
    }

    func listedDayText(_ date: Date) -> String {
        formatter("yyyy-MM-dd").string(from: date)
    }

    /// "Thu 2026-12-18 09:00 (America/Los_Angeles)", for tool descriptions.
    func nowText(_ now: Date) -> String {
        formatter("EEE yyyy-MM-dd HH:mm").string(from: now) + " (\(timeZone.identifier))"
    }

    func startOfDay(_ date: Date) -> Date {
        gregorianCalendar.startOfDay(for: date)
    }

    func adding(days: Int, to date: Date) -> Date {
        gregorianCalendar.date(byAdding: .day, value: days, to: date) ?? date.addingTimeInterval(Double(days) * 86_400)
    }
}
