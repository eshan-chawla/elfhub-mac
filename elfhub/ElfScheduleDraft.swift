//
//  ElfScheduleDraft.swift
//  elfhub
//
//  What the Scheduled card's Add form collects, as a plain value that checks
//  itself without a view: the kind, the words, what a watch looks at and when
//  it is due. A valid draft becomes an `ElfSchedule` saved through the same
//  runner as one an Elf made, with no model call. The addresses the user
//  typed (here and in the edit sheet) are the hosts the schedule's runs may open.
//

import Foundation

/// The web hosts named by addresses the user typed into a schedule's form.
nonisolated enum ElfScheduleTypedAddresses {
    /// The hosts of the http(s) addresses written in `typedTexts`, as
    /// `FetchPageURLPolicy.comparableHost` gives them, without repeats, in order.
    static func hosts(in typedTexts: [String]) -> [String] {
        var hostsInOrder: [String] = []
        for typedText in typedTexts {
            for address in FetchPageURLPolicy.addresses(writtenIn: typedText) {
                guard let scheme = address.scheme?.lowercased(), scheme == "http" || scheme == "https",
                      let host = address.host, !host.isEmpty else { continue }
                let comparableHost = FetchPageURLPolicy.comparableHost(host)
                if !hostsInOrder.contains(comparableHost) { hostsInOrder.append(comparableHost) }
            }
        }
        return hostsInOrder
    }
}

nonisolated enum ElfScheduleDraftError: Error, Equatable {
    case emptyTitle
    case emptyText
    case onceIsInThePast
    case watchPageNeedsAHost
    case watchFileNeeded
    case watchTargetRefused(ElfScheduleWatchProblem)
    case tooManySchedules
    case holdsASecret
    /// An Elf has one Morning brief: the button opens it instead.
    case morningBriefAlreadyExists

    var message: String {
        switch self {
        case .emptyTitle: String(localized: "Give it a name.", comment: "Schedule form error: the name is empty.")
        case .emptyText: String(localized: "Say what it should do.", comment: "Schedule form error: the instruction is empty.")
        case .onceIsInThePast:
            String(
                localized: "That time has passed. Pick a later one.",
                comment: "Schedule form error: one-time date is past."
            )
        case .watchPageNeedsAHost:
            String(
                localized: "Type a web address with a site name, like example.com/news.",
                comment: "Schedule form error: the watched address has no site name."
            )
        case .watchFileNeeded: String(localized: "Type the path of the file to watch.", comment: "Schedule form error: no file path.")
        case .watchTargetRefused(let problem): Self.wording(for: problem)
        case .holdsASecret:
            String(
                localized: "That has a key, password, or a card, health or insurance number in it. Leave it out.",
                comment: "Schedule form error: the text holds a secret."
            )
        case .tooManySchedules:
            String(
                localized: "This Elf already has \(ElfScheduleRunner.maximumSchedulesPerElf) schedules. Delete some first.",
                comment: "Schedule form error: the Elf has the most schedules allowed."
            )
        case .morningBriefAlreadyExists:
            String(
                localized: "This Elf already has a Morning brief. Edit it instead.",
                comment: "Schedule form error: the Elf already has a Morning brief."
            )
        }
    }

    /// The watch problems are worded for the model elsewhere; the form speaks to the person.
    private static func wording(for problem: ElfScheduleWatchProblem) -> String {
        switch problem {
        case .notInAGrantedFolder:
            String(
                localized: "That file isn't in a folder you've shared with this Elf.",
                comment: "Schedule form error: the watched file is outside the Elf's shared folders."
            )
        case .notAReadableFile:
            String(
                localized: "We can't read that as a text file. Type the path of a text file.",
                comment: "Schedule form error: the watched file isn't readable text."
            )
        case .notGivenByTheUser:
            String(
                localized: "Type a web address that starts with http or https.",
                comment: "Schedule form error: the watched address isn't http or https."
            )
        case .privateAddress:
            String(
                localized: "That address is on your own Mac or network. An Elf can only watch pages on the internet.",
                comment: "Schedule form error: the watched address is private."
            )
        case .webIsOff:
            String(
                localized: "The web is switched off for this Elf, so it can't watch a page.",
                comment: "Schedule form error: the Elf's web access is off."
            )
        case .fetchFailed, .offline:
            String(
                localized: "We couldn't reach that target. Check it and try again.",
                comment: "Schedule form error: the watched page or file couldn't be reached."
            )
        }
    }
}

nonisolated enum ElfScheduleDraftKind: String, CaseIterable, Identifiable, Equatable {
    case reminder = "Reminder"
    case task = "Task"
    case watch = "Watch"

    var id: String { rawValue }

    /// The choice's name in the Add schedule sheet's Kind picker.
    var displayName: String {
        switch self {
        case .reminder: return String(localized: "Reminder", comment: "Add schedule sheet: Kind picker choice.")
        case .task: return String(localized: "Task", comment: "Add schedule sheet: Kind picker choice.")
        case .watch: return String(localized: "Watch", comment: "Add schedule sheet: Kind picker choice (watch a page or file).")
        }
    }
}

nonisolated enum ElfScheduleDraftWatchTargetChoice: String, CaseIterable, Identifiable, Equatable {
    case page = "Web page"
    case file = "File"

    var id: String { rawValue }

    /// The choice's name in the Add schedule sheet's Watch picker.
    var displayName: String {
        switch self {
        case .page: return String(localized: "Web page", comment: "Add schedule sheet: what a watch checks.")
        case .file: return String(localized: "File", comment: "Add schedule sheet: what a watch checks.")
        }
    }
}

nonisolated struct ElfScheduleDraft {
    /// The Elf whose card the form is on; the schedule belongs to it.
    let elfIdentifier: String
    let timeZone: TimeZone
    var now: Date
    /// How many schedules this Elf already has, for the per-Elf cap.
    var existingScheduleCount: Int
    /// Whether this Elf may use the web; a watched page needs it. The form reads it from the Elf's settings
    /// when Add is pressed, so it starts false.
    var isWebOn: Bool
    /// Accepts a typed file path by the rules every watch follows (inside a
    /// folder shared with the Elf, a readable text file). Nil: no folder is shared.
    let fileTargetResolver: ((String) -> Result<ElfScheduleWatch.Target, ElfScheduleWatchProblem>)?

    var kind: ElfScheduleDraftKind = .reminder
    var title = ""
    /// The reminder's words or the task's instruction. A watch never saves it (see `watchInstruction`).
    var text = ""
    var watchTargetChoice: ElfScheduleDraftWatchTargetChoice = .page
    /// Only a watch's own optional words, shown as "What to do when it changes".
    var watchInstruction = ""
    var watchPageAddress = ""
    var watchFilePath = ""
    var notifiesOnlyWhenChanged = true
    /// The user's "Include Messages" tick; a task or watch keeps it, a reminder never reads anything.
    var includesMessages = false
    var repeatChoice: ElfScheduleRepeatChoice = .once
    /// Calendar numbering, 1 Sunday … 7 Saturday; used by a weekly schedule.
    var weekday = 2
    /// Any moment on the day a one-time schedule is due; the time comes from `hour` and `minute`.
    var onceDay: Date
    var hour: Int
    var minute: Int

    /// Used when a watch is made by hand: the watch's own words carry no task.
    static let defaultWatchInstruction = "Tell the user what changed since the last check."

    init(
        elfIdentifier: String,
        timeZone: TimeZone = .current,
        now: Date = Date(),
        existingScheduleCount: Int,
        isWebOn: Bool = false,
        fileTargetResolver: ((String) -> Result<ElfScheduleWatch.Target, ElfScheduleWatchProblem>)?
    ) {
        self.elfIdentifier = elfIdentifier
        self.timeZone = timeZone
        self.now = now
        self.existingScheduleCount = existingScheduleCount
        self.isWebOn = isWebOn
        self.fileTargetResolver = fileTargetResolver
        // A one-time schedule starts at the next whole hour, in the form's zone (never a time already gone).
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let nextWholeHour = calendar.nextDate(
            after: now, matching: DateComponents(minute: 0, second: 0), matchingPolicy: .nextTime
        ) ?? now.addingTimeInterval(3600)
        onceDay = nextWholeHour
        hour = calendar.component(.hour, from: nextWholeHour)
        minute = 0
    }

    /// The Add button is enabled once the words a person must type are there.
    var hasTheWordsItNeeds: Bool {
        guard !title.trimmed.isEmpty else { return false }
        switch kind {
        case .reminder, .task: return !text.trimmed.isEmpty
        case .watch:
            return watchTargetChoice == .page ? !watchPageAddress.trimmed.isEmpty : !watchFilePath.trimmed.isEmpty
        }
    }

    func validated() -> Result<ElfSchedule, ElfScheduleDraftError> {
        let trimmedTitle = title.trimmed
        guard !trimmedTitle.isEmpty else { return .failure(.emptyTitle) }
        guard existingScheduleCount < ElfScheduleRunner.maximumSchedulesPerElf else { return .failure(.tooManySchedules) }

        let timing: ElfScheduleTiming
        switch resolvedTiming() {
        case .success(let resolvedTiming): timing = resolvedTiming
        case .failure(let problem): return .failure(problem)
        }

        // Each kind uses only the fields its form shows; text typed under another kind is never saved.
        let trimmedText = text.trimmed
        let trimmedWatchInstruction = watchInstruction.trimmed
        let wordsThisKindSaves = kind == .watch ? trimmedWatchInstruction : trimmedText
        if [trimmedTitle, wordsThisKindSaves].contains(where: ElfScheduleTextCheck.holdsASecretOrPersonalNumber) {
            return .failure(.holdsASecret)
        }
        let scheduleKind: ElfScheduleKind
        let instruction: String
        var typedTexts = [wordsThisKindSaves]
        switch kind {
        case .reminder:
            guard !trimmedText.isEmpty else { return .failure(.emptyText) }
            scheduleKind = .reminder(text: trimmedText)
            instruction = trimmedText
        case .task:
            guard !trimmedText.isEmpty else { return .failure(.emptyText) }
            scheduleKind = .task
            instruction = trimmedText
        case .watch:
            let watchTarget: ElfScheduleWatch.Target
            switch resolvedWatchTarget() {
            case .success(let resolvedTarget): watchTarget = resolvedTarget
            case .failure(let problem): return .failure(problem)
            }
            if watchTargetChoice == .page { typedTexts.append(watchPageAddress.trimmed) }
            scheduleKind = .watch(ElfScheduleWatch(target: watchTarget, notifiesOnlyWhenChanged: notifiesOnlyWhenChanged))
            instruction = trimmedWatchInstruction.isEmpty ? Self.defaultWatchInstruction : trimmedWatchInstruction
        }

        return .success(ElfSchedule(
            elfIdentifier: elfIdentifier,
            title: trimmedTitle,
            instruction: instruction,
            kind: scheduleKind,
            timing: timing,
            timeZoneIdentifier: timeZone.identifier,
            allowedAddressHosts: ElfScheduleTypedAddresses.hosts(in: typedTexts).sorted(),
            createdAt: now,
            includesMessages: kind != .reminder && includesMessages
        ))
    }

    private func resolvedTiming() -> Result<ElfScheduleTiming, ElfScheduleDraftError> {
        switch repeatChoice {
        case .once:
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let dayStart = calendar.startOfDay(for: onceDay)
            guard let dueDate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: dayStart), dueDate > now
            else { return .failure(.onceIsInThePast) }
            return .success(.once(dueDate))
        case .daily: return .success(.daily(hour: hour, minute: minute))
        case .weekdays: return .success(.weekdays(hour: hour, minute: minute))
        case .weekly: return .success(.weekly(weekday: weekday, hour: hour, minute: minute))
        }
    }

    private func resolvedWatchTarget() -> Result<ElfScheduleWatch.Target, ElfScheduleDraftError> {
        switch watchTargetChoice {
        case .page:
            // A page address needs an http(s) site name; "hello" or a bare path has none.
            let typedAddress = watchPageAddress.trimmed
            guard let detectedAddress = FetchPageURLPolicy.addresses(writtenIn: typedAddress).first(where: { address in
                guard let scheme = address.scheme?.lowercased() else { return false }
                return (scheme == "http" || scheme == "https") && !(address.host ?? "").isEmpty
            }) else { return .failure(.watchPageNeedsAHost) }
            // The user typed this address in the form, so it counts as written in their own words.
            return ElfScheduleWatchTargets.pageTarget(
                forAddress: detectedAddress.absoluteString, userUtterance: typedAddress, isWebOn: isWebOn
            ).mapError { .watchTargetRefused($0) }
        case .file:
            let typedPath = watchFilePath.trimmed
            guard !typedPath.isEmpty else { return .failure(.watchFileNeeded) }
            guard let fileTargetResolver else { return .failure(.watchTargetRefused(.notInAGrantedFolder)) }
            return fileTargetResolver(typedPath).mapError { .watchTargetRefused($0) }
        }
    }
}

private extension String {
    nonisolated var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
