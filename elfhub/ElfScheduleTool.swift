//
//  ElfScheduleTool.swift
//  elfhub
//
//  The `schedule` tool: the Elf the user is talking to makes, lists, pauses,
//  resumes, deletes and runs reminders and schedules — only in a turn with
//  the user, and only when the user's own words ask. Background workers and
//  scheduled runs never get it. Times are resolved here, in code, from the
//  tool's arguments (`day`, `time`, `in_minutes`), never by the model.
//

import Foundation

nonisolated enum ElfScheduleToolAction: String, Sendable {
    case create, list, pause, resume, delete
    case runNow = "run_now"
}

/// Did the user's own words ask for a reminder or schedule, or to change one?
/// A main Elf's turn that read no outside content holds only the user's
/// words, so any words do, in any language. Once the turn (or an earlier one
/// of the chat) has read a file, a page or an Elf's report
/// (`ElfToolContext.influencedBy`), that text could be steering the Elf, so
/// only words that ask outright count: never because the Elf decided to, and
/// never from text it read. A side Elf always needs those words: an imported
/// one's soul and skills are someone else's text in every prompt.
nonisolated enum ElfScheduleRequest {

    private static let weekdayNames: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    ]
    /// Each asks for a reminder or for a repeat the tool has: daily
    /// ("everyday", "nightly"), weekdays, or weekly ("mondays").
    private static let outrightWords: Set<String> = [
        "remind", "reminder", "reminders", "schedule", "scheduled", "schedules", "daily", "weekly", "weekdays",
        "everyday", "nightly",
        "mondays", "tuesdays", "wednesdays", "thursdays", "fridays", "saturdays", "sundays",
    ]
    private static let wordsAfterEveryOrEach: Set<String> = ["day", "morning", "afternoon", "evening", "night", "week", "weekday"]
    /// An example of asking for a repeat outright, shown on the Scheduled
    /// card: the words above are English, so it's shown in English in every
    /// language (an argument, never written into a translation).
    static let outrightRequestExample = "every weekday at 8, …"

    // Only words that name the change: "on", "back", "start", "now", "try"
    // and "off" turn up in too many other sentences.
    private static let pauseVerbs: Set<String> = ["pause", "stop", "hold", "mute", "skip"]
    private static let resumeVerbs: Set<String> = ["resume", "restart", "unpause", "continue"]
    private static let deleteVerbs: Set<String> = ["delete", "remove", "cancel", "drop", "clear", "forget", "stop"]
    private static let runNowVerbs: Set<String> = ["run", "test"]
    private static let scheduleNouns: Set<String> = ["schedule", "schedules", "reminder", "reminders", "watch", "watches"]
    /// Title words that don't name a schedule: "the" in "Check the news"
    /// would match almost any sentence.
    private static let titleWordsTooCommonToNameASchedule: Set<String> = [
        "the", "and", "for", "with", "from", "this", "that", "you", "your", "our",
    ]
    private static let shortestTitleWordThatNamesASchedule = 3

    /// A reminder or a repeat asked for outright ("remind me …", "every
    /// weekday at 8 …"): enough to send a request to the foreground, where
    /// the schedule tool is, instead of to a background task.
    static func asksForAScheduleOutright(_ userUtterance: String) -> Bool {
        asksForAReminderOrRepeat(userUtterance) || asksForAWatch(userUtterance)
    }

    private static let watchWordsPattern =
        #"\b(?:watch|monitor|keep an eye on|track changes)\b|\b(?:tell me|let me know)\s+(?:when|if)\b[^.!?\n]*\bchanges?\b"#
    private static let webAddressPattern = #"https?://\S+"#
    /// A name with an extension, like notes.txt or ~/Documents/todo.md.
    private static let fileNamePattern = #"(?<![\w@])[\w~./-]*[\w-]\.[A-Za-z][A-Za-z0-9]{0,7}\b"#

    /// Watch wording ("watch", "keep an eye on", "tell me when … changes")
    /// together with a web address or a file name in the same message. Counts
    /// only for a watch: "watch a movie tonight" names neither.
    static func asksForAWatch(_ userUtterance: String) -> Bool {
        let loweredUtterance = userUtterance.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let namesAWebAddress = loweredUtterance.range(of: webAddressPattern, options: .regularExpression) != nil
        // Addresses are taken out first: their dots would end the "… changes" sentence match.
        let withoutWebAddresses = loweredUtterance.replacingOccurrences(of: webAddressPattern, with: " ", options: .regularExpression)
        guard withoutWebAddresses.range(of: watchWordsPattern, options: .regularExpression) != nil else { return false }
        return namesAWebAddress || withoutWebAddresses.range(of: fileNamePattern, options: .regularExpression) != nil
    }

    private static func asksForAReminderOrRepeat(_ userUtterance: String) -> Bool {
        let utteranceWords = UtteranceWords.words(in: userUtterance)
        if utteranceWords.contains(where: { outrightWords.contains($0) }) { return true }
        for (wordIndex, utteranceWord) in utteranceWords.enumerated() where utteranceWord == "every" || utteranceWord == "each" {
            guard wordIndex + 1 < utteranceWords.count else { continue }
            let followingWord = utteranceWords[wordIndex + 1]
            if wordsAfterEveryOrEach.contains(followingWord) || weekdayNames.contains(followingWord) { return true }
        }
        return false
    }

    /// Making a reminder or schedule. After outside content the message must
    /// ask outright: for a reminder or a repeat, or (for a watch only) with
    /// watch wording and the address or file name. A time alone ("I need it
    /// for Monday") never does.
    static func userWordsAllowCreating(isWatch: Bool, userUtterance: String, turnReadOutsideContent: Bool) -> Bool {
        guard turnReadOutsideContent else { return true }
        return asksForAReminderOrRepeat(userUtterance) || (isWatch && asksForAWatch(userUtterance))
    }

    /// Pausing, resuming, deleting or running one now. After outside content
    /// the message must hold the change's verb and name the schedule: by
    /// "schedule", "reminder" or "watch", or by a word of its title. Only
    /// whether the user asked for this kind of change at all; the model picks
    /// the action and says it back. A negation check would refuse "no, cancel
    /// the reminder" and "never mind, cancel that reminder".
    static func userWordsAllowChanging(
        _ action: ElfScheduleToolAction,
        scheduleTitle: String,
        userUtterance: String,
        turnReadOutsideContent: Bool
    ) -> Bool {
        guard turnReadOutsideContent else { return true }
        let actionVerbs: Set<String>
        switch action {
        case .pause: actionVerbs = pauseVerbs
        case .resume: actionVerbs = resumeVerbs
        case .delete: actionVerbs = deleteVerbs
        case .runNow: actionVerbs = runNowVerbs
        // Not changes: creating has its own check and listing needs none.
        case .create, .list: return false
        }
        let utteranceWords = Set(UtteranceWords.words(in: userUtterance))
        guard !utteranceWords.isDisjoint(with: actionVerbs) else { return false }
        let titleWordsThatNameTheSchedule = UtteranceWords.words(in: scheduleTitle).filter { titleWord in
            titleWord.count >= shortestTitleWordThatNamesASchedule && !titleWordsTooCommonToNameASchedule.contains(titleWord)
        }
        return !utteranceWords.isDisjoint(with: scheduleNouns) || !utteranceWords.isDisjoint(with: titleWordsThatNameTheSchedule)
    }
}

nonisolated enum ElfScheduleTimingProblem: Error, Equatable {
    case unknownRepeat, missingTime, unreadableTime, unreadableDay, weeklyNeedsAWeekday
    case inThePast(nowText: String)

    var modelText: String {
        switch self {
        case .unknownRepeat: return "repeat is once, daily, weekdays or weekly."
        case .missingTime, .unreadableTime: return "give the time as HH:MM (24-hour), like 15:00."
        case .unreadableDay: return "give the day as today, tomorrow, a weekday or YYYY-MM-DD."
        case .weeklyNeedsAWeekday: return "a weekly schedule needs a weekday, like tuesday."
        case .inThePast(let nowText): return "that time has already passed (it's \(nowText) now). ask the user when they meant."
        }
    }
}

/// Turns the tool's day, time and repeat arguments into a timing, in the
/// user's time zone.
nonisolated enum ElfScheduleTimingArguments {

    /// Weekday names and short forms, as `Calendar` numbers them (1 Sunday).
    private static let weekdayNumberByName: [String: Int] = [
        "sunday": 1, "sun": 1, "monday": 2, "mon": 2, "tuesday": 3, "tue": 3, "tues": 3, "wednesday": 4, "wed": 4,
        "thursday": 5, "thu": 5, "thur": 5, "thurs": 5, "friday": 6, "fri": 6, "saturday": 7, "sat": 7,
    ]

    static func timing(
        repeatText: String?,
        dayText: String?,
        timeText: String?,
        inMinutes: Int?,
        now: Date,
        timeZone: TimeZone
    ) -> Result<ElfScheduleTiming, ElfScheduleTimingProblem> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let normalizedRepeat = repeatText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let normalizedDay = dayText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

        switch normalizedRepeat {
        case "", "once":
            if let inMinutes {
                guard inMinutes >= 1 else { return .failure(.unreadableTime) }
                return .success(.once(now.addingTimeInterval(TimeInterval(inMinutes) * 60)))
            }
            return onceTiming(normalizedDay: normalizedDay, timeText: timeText, now: now, calendar: calendar)
        case "daily":
            return parsedTime(timeText).map { .daily(hour: $0.hour, minute: $0.minute) }
        case "weekdays":
            return parsedTime(timeText).map { .weekdays(hour: $0.hour, minute: $0.minute) }
        case "weekly":
            guard let weekday = weekdayNumberByName[normalizedDay] else { return .failure(.weeklyNeedsAWeekday) }
            return parsedTime(timeText).map { .weekly(weekday: weekday, hour: $0.hour, minute: $0.minute) }
        default:
            return .failure(.unknownRepeat)
        }
    }

    private static func parsedTime(_ timeText: String?) -> Result<(hour: Int, minute: Int), ElfScheduleTimingProblem> {
        let trimmedTime = timeText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedTime.isEmpty else { return .failure(.missingTime) }
        guard let timeMatch = trimmedTime.wholeMatch(of: /(\d{1,2}):(\d{2})/),
              let hour = Int(timeMatch.1), let minute = Int(timeMatch.2),
              (0...23).contains(hour), (0...59).contains(minute)
        else { return .failure(.unreadableTime) }
        return .success((hour, minute))
    }

    private static func onceTiming(
        normalizedDay: String,
        timeText: String?,
        now: Date,
        calendar: Calendar
    ) -> Result<ElfScheduleTiming, ElfScheduleTimingProblem> {
        let time: (hour: Int, minute: Int)
        switch parsedTime(timeText) {
        case .success(let parsedTimeOfDay): time = parsedTimeOfDay
        case .failure(let problem): return .failure(problem)
        }
        let startOfToday = calendar.startOfDay(for: now)

        func dueDate(onDayStarting dayStart: Date) -> Date? {
            calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: dayStart)
        }

        if let weekday = weekdayNumberByName[normalizedDay] {
            // The next such weekday; today when the time is still ahead.
            for dayOffset in 0...7 {
                guard let candidateDay = calendar.date(byAdding: .day, value: dayOffset, to: startOfToday),
                      calendar.component(.weekday, from: candidateDay) == weekday,
                      let candidateDate = dueDate(onDayStarting: candidateDay),
                      candidateDate > now
                else { continue }
                return .success(.once(candidateDate))
            }
            return .failure(.unreadableDay)
        }

        let dayStart: Date
        switch normalizedDay {
        case "", "today":
            dayStart = startOfToday
        case "tomorrow":
            guard let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: startOfToday) else { return .failure(.unreadableDay) }
            dayStart = tomorrowStart
        default:
            guard let dateMatch = normalizedDay.wholeMatch(of: /(\d{4})-(\d{2})-(\d{2})/),
                  let year = Int(dateMatch.1), let month = Int(dateMatch.2), let day = Int(dateMatch.3),
                  let namedDayStart = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                  calendar.component(.day, from: namedDayStart) == day
            else { return .failure(.unreadableDay) }
            dayStart = namedDayStart
        }
        guard let dueDate = dueDate(onDayStarting: dayStart) else { return .failure(.unreadableTime) }
        guard dueDate > now else { return .failure(.inThePast(nowText: ElfScheduleDescription.clockText(now, timeZone: calendar.timeZone))) }
        return .success(.once(dueDate))
    }
}

/// How the tool words a schedule back to the model, in a fixed en_US_POSIX
/// format so the text never depends on the Mac's language.
nonisolated enum ElfScheduleDescription {
    private static let weekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    static func timingWords(_ timing: ElfScheduleTiming) -> String {
        func clock(_ hour: Int, _ minute: Int) -> String { String(format: "%02d:%02d", hour, minute) }
        switch timing {
        case .once: return "once"
        case .daily(let hour, let minute): return "every day at \(clock(hour, minute))"
        case .weekdays(let hour, let minute): return "weekdays at \(clock(hour, minute))"
        case .weekly(let weekday, let hour, let minute):
            let weekdayName = weekdayNames[min(max(weekday, 1), 7) - 1]
            return "every \(weekdayName) at \(clock(hour, minute))"
        }
    }

    /// "Sunday 14 March 2027 at 08:00"
    static func dateAndClockText(_ date: Date, timeZone: TimeZone) -> String {
        formatter("EEEE d MMMM yyyy 'at' HH:mm", timeZone: timeZone).string(from: date)
    }

    /// "Sunday 14 March 2027 at 15:00 (America/Toronto)"
    static func nextRunText(_ date: Date, timeZone: TimeZone) -> String {
        let dateFormatter = formatter("EEEE d MMMM yyyy 'at' HH:mm", timeZone: timeZone)
        return dateFormatter.string(from: date) + " (\(timeZone.identifier))"
    }

    /// "10:00"
    static func clockText(_ date: Date, timeZone: TimeZone) -> String {
        formatter("HH:mm", timeZone: timeZone).string(from: date)
    }

    private static func formatter(_ dateFormat: String, timeZone: TimeZone) -> DateFormatter {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.calendar = Calendar(identifier: .gregorian)
        dateFormatter.timeZone = timeZone
        dateFormatter.dateFormat = dateFormat
        return dateFormatter
    }
}

/// A schedule is refused, not redacted, when it would hold a secret or a
/// card, health or insurance number. Emails and phone numbers pass: the
/// redactor replaces phone numbers with their own marker (before it looks for
/// personal numbers), which isn't checked here, because a reminder to call a
/// number is normal. Web addresses are ignored (their paths look like opaque
/// tokens to the redactor), and the redactor's Bearer/Basic rule counts only
/// for a real credential, not "do basic stretching".
nonisolated enum ElfScheduleTextCheck {

    /// A Bearer or Basic word followed by one token-like word: no spaces,
    /// 16 or more characters, letters mixed with digits.
    private static let bearerOrBasicCredentialPattern =
        #"(?i)\b(?:bearer|basic)\s+(?=[A-Za-z0-9._~+/=-]*\d)(?=[A-Za-z0-9._~+/=-]*[A-Za-z])[A-Za-z0-9._~+/=-]{16,}"#

    static func holdsASecretOrPersonalNumber(_ text: String) -> Bool {
        let textWithoutWebAddresses = text.replacingOccurrences(of: #"(?i)https?://\S+"#, with: " ", options: .regularExpression)
        if textWithoutWebAddresses.range(of: bearerOrBasicCredentialPattern, options: .regularExpression) != nil { return true }
        // A comma after the word keeps the redactor's own Bearer/Basic rule
        // (any word of 8+ characters) from matching ordinary sentences.
        let textForRedactor = textWithoutWebAddresses.replacingOccurrences(
            of: #"(?i)\b(bearer|basic)\s+"#, with: "$1, ", options: .regularExpression
        )
        let redactedText = ErrorReportRedactor.redacted(textForRedactor)
        let refusedMarkers = [
            ErrorReportRedactor.Replacement.key,
            ErrorReportRedactor.Replacement.token,
            ErrorReportRedactor.Replacement.value,
            ErrorReportRedactor.Replacement.personalNumber,
        ]
        return refusedMarkers.contains { redactedText.contains($0) }
    }
}

/// Which web addresses a schedule may name. Its instruction runs later, with
/// nobody watching, and opens the addresses it names, so it may name only
/// http(s) ones on a host the user wrote in this message — never one a page
/// or a file put there. Hosts compare as `FetchPageURLPolicy.comparableHost`
/// gives them: "example.com" allows example.com and www.example.com, never
/// docs.example.com or example.com.evil.net.
nonisolated enum ElfScheduleAddressCheck {
    static let refusal = "that names a website the user didn't mention. ask the user to name it themselves."

    /// "https:/", "ftp:\\": where an address starts, whether or not the
    /// address finder can read the rest of it.
    private static let schemeSeparator = try? NSRegularExpression(pattern: #"(?i)\b[a-z][a-z0-9+.-]*:[/\\]"#)

    /// The hosts the texts name, or nil when one names an address on a host
    /// the user didn't write, an address that isn't http(s), one with a name
    /// or a backslash before its host ("https://example.com@evil.net"), or
    /// one the address finder can't read whole. Addresses are found as
    /// `fetch_page` finds the user's; an email address is no website, so it
    /// is left alone.
    static func hostsTheUserGave(namedIn texts: [String], userUtterance: String) -> Set<String>? {
        guard let schemeSeparator else { return nil }
        let hostsTheUserWrote = Set(FetchPageURLPolicy.addressMatches(writtenIn: userUtterance).compactMap { webHost(of: $0.address) })
        var namedHosts: Set<String> = []
        for text in texts {
            var acceptedAddressRanges: [Range<String.Index>] = []
            for addressMatch in FetchPageURLPolicy.addressMatches(writtenIn: text) {
                if addressMatch.address.scheme?.lowercased() == "mailto" { continue }
                guard !text[addressMatch.range].contains("\\"),
                      let namedHost = webHost(of: addressMatch.address), hostsTheUserWrote.contains(namedHost) else { return nil }
                namedHosts.insert(namedHost)
                acceptedAddressRanges.append(addressMatch.range)
            }
            // A scheme outside every accepted address starts one that was misread or hidden.
            for separatorMatch in schemeSeparator.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let separatorRange = Range(separatorMatch.range, in: text),
                      acceptedAddressRanges.contains(where: { $0.contains(separatorRange.lowerBound) }) else { return nil }
            }
        }
        return namedHosts
    }

    /// The comparable host of an http(s) address without a name or password
    /// before its host; nil for any other.
    private static func webHost(of address: URL) -> String? {
        guard let scheme = address.scheme?.lowercased(), scheme == "http" || scheme == "https",
              address.user == nil, address.password == nil,
              let host = address.host, !host.isEmpty else { return nil }
        return FetchPageURLPolicy.comparableHost(host)
    }
}

/// What the status pill says when the schedule tool makes, changes or
/// deletes a schedule. Written by code, so the user learns of a change
/// whatever the Elf says about it.
nonisolated enum ElfScheduleChangeNotice {
    /// The model wrote the title: the pill shows it on one line, at most this long.
    static let longestTitleShown = 80

    /// "Scheduled: Morning summary, every day at 08:00"; a one-time
    /// schedule gives its day: "Scheduled: Call Sam, Sunday 14 March 2027 at 15:00".
    static func scheduled(_ schedule: ElfSchedule) -> String {
        let timingText: String
        if case .once(let dueDate) = schedule.timing {
            timingText = ElfScheduleDescription.dateAndClockText(dueDate, timeZone: schedule.timeZone)
        } else {
            timingText = ElfScheduleDescription.timingWords(schedule.timing)
        }
        let shownScheduleTitle = shownTitle(of: schedule)
        return String(
            localized: "Scheduled: \(shownScheduleTitle), \(timingText)",
            comment: "Status pill after an Elf made a schedule: its title, then when it runs."
        )
    }

    static func paused(_ schedule: ElfSchedule) -> String {
        let shownScheduleTitle = shownTitle(of: schedule)
        return String(localized: "Paused: \(shownScheduleTitle)", comment: "Status pill after an Elf paused a schedule.")
    }

    static func deleted(_ schedule: ElfSchedule) -> String {
        let shownScheduleTitle = shownTitle(of: schedule)
        return String(localized: "Deleted: \(shownScheduleTitle)", comment: "Status pill after an Elf deleted a schedule.")
    }

    /// The title's lines joined with spaces, cut with "…" to `longestTitleShown`.
    private static func shownTitle(of schedule: ElfSchedule) -> String {
        let singleLineTitle = schedule.title
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard singleLineTitle.count > longestTitleShown else { return singleLineTitle }
        return String(singleLineTitle.prefix(longestTitleShown - 1)) + "…"
    }
}

struct ScheduleTool: ElfTool {
    let scheduleRunner: ElfScheduleRunner
    let elfManager: ElfManager
    let isForMainElf: Bool
    /// Where each change's notice goes (the status pill); nil sends none.
    let companionEventBus: CompanionEventBus?
    let now: () -> Date
    let timeZone: () -> TimeZone

    let group = ElfToolGroup.schedules
    let resultFeedsBackToModel = true

    init(
        scheduleRunner: ElfScheduleRunner,
        elfManager: ElfManager,
        isForMainElf: Bool,
        companionEventBus: CompanionEventBus? = nil,
        now: @escaping () -> Date = Date.init,
        timeZone: @escaping () -> TimeZone = { .current }
    ) {
        self.scheduleRunner = scheduleRunner
        self.elfManager = elfManager
        self.isForMainElf = isForMainElf
        self.companionEventBus = companionEventBus
        self.now = now
        self.timeZone = timeZone
    }

    var definition: LanguageModelToolDefinition {
        var properties: [String: Any] = [
            "action": ["type": "string", "enum": ["create", "list", "pause", "resume", "delete", "run_now"]],
            "kind": ["type": "string", "enum": ["reminder", "task", "watch"]],
            "title": ["type": "string"],
            "text": ["type": "string"],
            "instruction": ["type": "string"],
            "repeat": ["type": "string", "enum": ["once", "daily", "weekdays", "weekly"]],
            "day": ["type": "string"],
            "time": ["type": "string"],
            "in_minutes": ["type": "integer"],
            "file": ["type": "string", "description": "the full path of a file in a folder the user shared"],
            "url": ["type": "string"],
            "notify": ["type": "string", "enum": ["changes", "every_check"]],
            "schedule": ["type": "string"],
        ]
        if isForMainElf {
            properties["elf"] = ["type": "string", "description": "who does a task (default: you)"]
        }
        return LanguageModelToolDefinition(
            name: "schedule",
            description: "Make or change the user's reminders and schedules, only when the user asks in their own words; use it, not assign_task, for anything later or repeating. kind reminder: text said and shown at the time, no work. task: you do the instruction in the background then. watch: at those times, check file or url (an address they gave) and do the instruction only when it changed. time: HH:MM, 24-hour, the user's; day: for once, today, tomorrow, a weekday or YYYY-MM-DD, for weekly the weekday; or in_minutes for once. No time given: daily at 09:00, and say so. list gives the ids (schedule) the other actions take. Say back when it runs.",
            inputSchema: ["type": "object", "properties": properties, "required": ["action"]]
        )
    }

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool {
        role == .mainForeground || role == .sideElfForeground
    }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        guard case .turn(let conversationIdentifier) = context.origin else {
            return .failure("schedules are made and changed only while the user is talking to you.")
        }
        let arguments = ElfToolArguments(argumentsJSON: argumentsJSON)
        guard let action = arguments.string("action").flatMap({ ElfScheduleToolAction(rawValue: $0.lowercased()) }) else {
            return .failure("action is create, list, pause, resume, delete or run_now.")
        }
        let onlyOutrightWordsCount = Self.onlyOutrightWordsCount(
            isForMainElf: isForMainElf,
            turnInfluences: context.influencedBy,
            chatHasReadOutsideContent: context.chatHasReadOutsideContent,
            wordsWereHeardHandsFree: context.wordsWereHeardHandsFree
        )
        switch action {
        case .create:
            guard ElfScheduleRequest.userWordsAllowCreating(
                isWatch: arguments.string("kind")?.lowercased() == "watch",
                userUtterance: context.userUtterance,
                turnReadOutsideContent: onlyOutrightWordsCount
            ) else { return .failure(Self.notAskedRefusal) }
            return create(arguments: arguments, context: context, conversationIdentifier: conversationIdentifier)
        case .list:
            return list(context: context)
        case .pause, .resume, .delete, .runNow:
            guard let changedSchedule = visibleSchedule(arguments: arguments, context: context) else {
                return .failure("there's no schedule with that id. call list to see them.")
            }
            // Found first: after outside content, the user's words must name it.
            guard ElfScheduleRequest.userWordsAllowChanging(
                action,
                scheduleTitle: changedSchedule.title,
                userUtterance: context.userUtterance,
                turnReadOutsideContent: onlyOutrightWordsCount
            ) else { return .failure(Self.notAskedRefusal) }
            return await change(changedSchedule, action: action)
        }
    }

    /// Pure: whether only outright words make or change a schedule: a file,
    /// a page or an Elf's report read in this turn or an earlier one of the
    /// chat could be steering the Elf, a side Elf's prompt always holds
    /// someone else's text (an imported soul and skills), and words heard
    /// hands-free may be the room's.
    static func onlyOutrightWordsCount(
        isForMainElf: Bool,
        turnInfluences: Set<ElfChangeLogEntry.Influence>,
        chatHasReadOutsideContent: Bool,
        wordsWereHeardHandsFree: Bool
    ) -> Bool {
        !isForMainElf || !turnInfluences.isEmpty || chatHasReadOutsideContent || wordsWereHeardHandsFree
    }

    private static let notAskedRefusal = "only the user can ask for a reminder or schedule, in their own words. if one would help, offer it."

    /// Tells the user of a change in the status pill, and marks the changed
    /// schedule's row on the Scheduled card (none for a delete).
    private func announceChange(_ noticeText: String, markingScheduleIdentifier changedScheduleIdentifier: UUID?) {
        companionEventBus?.emit(.hintRequested(noticeText))
        if let changedScheduleIdentifier {
            scheduleRunner.markChangedByAnElf(scheduleIdentifier: changedScheduleIdentifier)
        }
    }

    // MARK: Create

    private func create(arguments: ElfToolArguments, context: ElfToolContext, conversationIdentifier: UUID?) -> ElfToolOutcome {
        let title = arguments.string("title")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let reminderText = arguments.string("text")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let taskInstruction = arguments.string("instruction")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty else { return .failure("give the schedule a short title.") }
        let isReminder: Bool
        let isWatch: Bool
        switch arguments.string("kind")?.lowercased() {
        case "reminder": (isReminder, isWatch) = (true, false)
        case "task": (isReminder, isWatch) = (false, false)
        case "watch": (isReminder, isWatch) = (false, true)
        default: return .failure("kind is reminder, task or watch.")
        }
        if isReminder, reminderText.isEmpty { return .failure("a reminder needs its text.") }
        if !isReminder, taskInstruction.isEmpty { return .failure("a task needs its instruction.") }

        let textsToCheck = [title, reminderText, taskInstruction, context.userUtterance]
        if textsToCheck.contains(where: ElfScheduleTextCheck.holdsASecretOrPersonalNumber) {
            return .failure("a schedule can't keep keys, passwords or card, health or insurance numbers. leave them out.")
        }
        // What the schedule will name: its instruction (a reminder's text) and a watched page.
        let watchedPageAddress = isWatch ? arguments.string("url")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" : ""
        guard let allowedAddressHosts = ElfScheduleAddressCheck.hostsTheUserGave(
            namedIn: [isReminder ? reminderText : taskInstruction, watchedPageAddress],
            userUtterance: context.userUtterance
        ) else { return .failure(ElfScheduleAddressCheck.refusal) }

        let currentDate = now()
        let currentTimeZone = timeZone()
        let timing: ElfScheduleTiming
        switch ElfScheduleTimingArguments.timing(
            repeatText: arguments.string("repeat"),
            dayText: arguments.string("day"),
            timeText: arguments.string("time"),
            inMinutes: arguments.integer("in_minutes"),
            now: currentDate,
            timeZone: currentTimeZone
        ) {
        case .success(let resolvedTiming): timing = resolvedTiming
        case .failure(let problem): return .failure(problem.modelText)
        }

        // Reminders always belong to the Elf talking; only the main Elf may
        // give scheduled work to another.
        var owningElf = context.elf
        if !isReminder, isForMainElf, let requestedElfName = arguments.string("elf"), !requestedElfName.isEmpty {
            guard let namedElf = ElfTaskTools.elf(named: requestedElfName, in: elfManager) else {
                return .failure("there's no Elf called \(requestedElfName).")
            }
            owningElf = namedElf
        }

        var watch: ElfScheduleWatch?
        if isWatch {
            let notifyText = arguments.string("notify")?.lowercased() ?? "changes"
            guard notifyText == "changes" || notifyText == "every_check" else { return .failure("notify is changes or every_check.") }
            let filePath = arguments.string("file")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard filePath.isEmpty != watchedPageAddress.isEmpty else { return .failure("a watch needs either a file or a url, not both.") }
            let watchTarget: Result<ElfScheduleWatch.Target, ElfScheduleWatchProblem>
            if filePath.isEmpty {
                watchTarget = ElfScheduleWatchTargets.pageTarget(
                    forAddress: watchedPageAddress,
                    userUtterance: context.userUtterance,
                    isWebOn: owningElf.home.readConfiguration().capabilities.isWebEnabled
                )
            } else {
                watchTarget = ElfScheduleWatchTargets.fileTarget(
                    forPath: filePath, grants: owningElf.home.readFolderGrants(), elfHome: owningElf.home
                )
            }
            switch watchTarget {
            case .success(let acceptedTarget):
                watch = ElfScheduleWatch(target: acceptedTarget, notifiesOnlyWhenChanged: notifyText == "changes")
            case .failure(let problem):
                return .failure(problem.modelText)
            }
        }

        // A turn restarted on the fallback model makes the schedule once.
        let timingWords = ElfScheduleDescription.timingWords(timing)
        // The raw timing arguments are in the key, so two one-time reminders
        // in a turn ("in 10 minutes and again in an hour") stay two. Never the
        // resolved date: in_minutes resolves again after a restart.
        let rawTimingArguments = [
            arguments.string("repeat") ?? "", arguments.string("day") ?? "", arguments.string("time") ?? "",
            arguments.integer("in_minutes").map(String.init) ?? "",
        ].joined(separator: "|")
        let creationKey = "\(owningElf.id)|\(isReminder ? "reminder" : (isWatch ? "watch" : "task"))|\(title)|\(timingWords)|\(rawTimingArguments)".lowercased()
        if let alreadyCreatedIdentifier = context.turnEffectLedger.createdScheduleIdentifier(forKey: creationKey),
           let alreadyCreatedSchedule = scheduleRunner.schedule(withIdentifier: alreadyCreatedIdentifier) {
            return createdOutcome(for: alreadyCreatedSchedule)
        }

        let owningElfScheduleCount = scheduleRunner.schedules.filter { $0.elfIdentifier == owningElf.id }.count
        guard owningElfScheduleCount < ElfScheduleRunner.maximumSchedulesPerElf else {
            return .failure("this Elf already has \(ElfScheduleRunner.maximumSchedulesPerElf) schedules. ask the user to delete some first.")
        }

        let createdSchedule = ElfSchedule(
            elfIdentifier: owningElf.id,
            title: title,
            instruction: isReminder ? reminderText : taskInstruction,
            kind: isReminder ? .reminder(text: reminderText) : (watch.map { .watch($0) } ?? .task),
            timing: timing,
            timeZoneIdentifier: currentTimeZone.identifier,
            allowedAddressHosts: allowedAddressHosts.sorted(),
            createdAt: currentDate,
            originConversationIdentifier: conversationIdentifier
        )
        do {
            try scheduleRunner.add(createdSchedule)
        } catch {
            return .failure("couldn't save it: \(error.localizedDescription)")
        }
        context.turnEffectLedger.recordCreatedSchedule(createdSchedule.id, forKey: creationKey)
        let savedSchedule = scheduleRunner.schedule(withIdentifier: createdSchedule.id) ?? createdSchedule
        announceChange(ElfScheduleChangeNotice.scheduled(savedSchedule), markingScheduleIdentifier: savedSchedule.id)
        return createdOutcome(for: savedSchedule)
    }

    private func createdOutcome(for schedule: ElfSchedule) -> ElfToolOutcome {
        ElfToolOutcome(resultText: "scheduled “\(schedule.title)” (\(ElfScheduleDescription.timingWords(schedule.timing))), next \(nextRunText(of: schedule)). id \(ElfStatusBlock.shortTaskIdentifier(schedule.id)). tell the user when it will run.")
    }

    private func nextRunText(of schedule: ElfSchedule) -> String {
        guard let nextDueAt = schedule.nextDueAt else { return "never" }
        return ElfScheduleDescription.nextRunText(nextDueAt, timeZone: schedule.timeZone)
    }

    // MARK: List and change

    /// The main Elf sees every Elf's schedules; a side Elf sees its own.
    private func visibleSchedules(context: ElfToolContext) -> [ElfSchedule] {
        isForMainElf ? scheduleRunner.schedules : scheduleRunner.schedules.filter { $0.elfIdentifier == context.elf.id }
    }

    private func visibleSchedule(arguments: ElfToolArguments, context: ElfToolContext) -> ElfSchedule? {
        guard let shortIdentifier = arguments.string("schedule"),
              let foundSchedule = scheduleRunner.schedule(withShortIdentifier: shortIdentifier)
        else { return nil }
        return visibleSchedules(context: context).contains { $0.id == foundSchedule.id } ? foundSchedule : nil
    }

    private func list(context: ElfToolContext) -> ElfToolOutcome {
        let listedSchedules = visibleSchedules(context: context)
        guard !listedSchedules.isEmpty else { return ElfToolOutcome(resultText: "no schedules.") }
        let lines = listedSchedules.map { schedule -> String in
            let kindWord: String
            switch schedule.kind {
            case .reminder: kindWord = "reminder"
            case .task: kindWord = "task"
            case .watch: kindWord = "watch"
            }
            let nextText = schedule.isPaused ? "paused" : "next \(nextRunText(of: schedule))"
            return "- \(ElfStatusBlock.shortTaskIdentifier(schedule.id)) · \(kindWord) · “\(schedule.title)” · \(ElfScheduleDescription.timingWords(schedule.timing)) · \(nextText)"
        }
        return ElfToolOutcome(resultText: lines.joined(separator: "\n"))
    }

    private func change(_ schedule: ElfSchedule, action: ElfScheduleToolAction) async -> ElfToolOutcome {
        do {
            switch action {
            case .pause:
                try scheduleRunner.setPaused(true, scheduleIdentifier: schedule.id)
                announceChange(ElfScheduleChangeNotice.paused(schedule), markingScheduleIdentifier: schedule.id)
                return ElfToolOutcome(resultText: "paused “\(schedule.title)”.")
            case .resume:
                try scheduleRunner.setPaused(false, scheduleIdentifier: schedule.id)
                let resumedSchedule = scheduleRunner.schedule(withIdentifier: schedule.id) ?? schedule
                // Resumed, it is on its timing again.
                announceChange(ElfScheduleChangeNotice.scheduled(resumedSchedule), markingScheduleIdentifier: schedule.id)
                guard resumedSchedule.nextDueAt != nil else { return ElfToolOutcome(resultText: "resumed “\(schedule.title)”.") }
                return ElfToolOutcome(resultText: "resumed “\(schedule.title)”, next \(nextRunText(of: resumedSchedule)).")
            case .delete:
                scheduleRunner.delete(scheduleIdentifier: schedule.id)
                announceChange(ElfScheduleChangeNotice.deleted(schedule), markingScheduleIdentifier: nil)
                return ElfToolOutcome(resultText: "deleted “\(schedule.title)”.")
            case .runNow:
                // Run now runs a paused schedule once and leaves it paused.
                guard let runRecord = await scheduleRunner.runNow(scheduleIdentifier: schedule.id) else {
                    return ElfToolOutcome(resultText: "it's already running.")
                }
                if case .skipped(.couldNotStart(let reason)) = runRecord.outcome {
                    return .failure("couldn't start “\(schedule.title)”: \(reason)")
                }
                return ElfToolOutcome(resultText: "running “\(schedule.title)” now.")
            case .create, .list:
                return .failure("that isn't a change.")
            }
        } catch {
            return .failure("couldn't change it: \(error.localizedDescription)")
        }
    }
}
