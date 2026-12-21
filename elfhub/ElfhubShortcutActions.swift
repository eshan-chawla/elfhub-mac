//
//  ElfhubShortcutActions.swift
//  elfhub
//
//  What the Shortcuts actions do (Ask an Elf, Start a task, Run a schedule
//  now; the App Intents in ElfhubAppIntents.swift only call in here). They
//  run only while elfhub is already open and set up, under spend limits, as
//  background work: a Shortcut can run while the user is away, so nothing
//  speaks over them or cancels their turn, and a run reports in its Elf's
//  stream (the Elf the Shortcut named, else the one selected), never another's.
//
//  Text that comes through a Shortcut can come from anywhere (another app,
//  a web page, a message), so it is outside content, never the user's own
//  words: its task starts as having read outside content and judges no words
//  as the user's, so it can't pass the consent check, add a memory line,
//  make a schedule or save a kit command. There is no "Start dictation"
//  action: the system doesn't tell an action whether its Shortcut was run by
//  hand or by an automation.
//

import AppKit
import Foundation

/// When this elfhub process started, recorded by elfhub itself first thing
/// in `ElfhubEntryPoint.main` (the system's `launchDate` can be nil, e.g. when
/// launched from a debugger).
enum ElfhubLaunchTime {
    private(set) static var recordedLaunchDate: Date?

    static func recordLaunch(at launchDate: Date = Date()) {
        guard recordedLaunchDate == nil else { return }
        recordedLaunchDate = launchDate
    }
}

/// Whether a Shortcut action may run now: never while elfhub is only being
/// started by that Shortcut, nor before setup is done.
nonisolated enum ShortcutReadiness {
    /// elfhub's own record of its launch, else the system's; nil (refused)
    /// only when neither is known.
    static func launchDate(recordedAtLaunch: Date?, processLaunchDate: Date?) -> Date? {
        recordedAtLaunch ?? processLaunchDate
    }

    /// A run this soon after elfhub started counts as the run that started
    /// it. The system gives an action no way to tell, so this is the
    /// conservative reading: the user who just opened elfhub runs it again.
    static let secondsAfterLaunchARunCountsAsHavingStartedElfhub: TimeInterval = 10

    static let openElfhubFirstMessage = String(
        localized: "Open elfhub first, then run this Shortcut again.",
        comment: "Shortcuts result when elfhub isn't running."
    )
    static let finishSetupFirstMessage = String(
        localized: "Finish setting up elfhub first, then run this Shortcut again.",
        comment: "Shortcuts result when onboarding isn't finished."
    )

    /// Nil when the action may run, else what it says instead.
    static func refusalMessage(
        appLaunchDate: Date?,
        now: Date,
        hasFinishedStarting: Bool,
        hasCompletedOnboarding: Bool
    ) -> String? {
        guard let appLaunchDate,
              hasFinishedStarting,
              now.timeIntervalSince(appLaunchDate) >= secondsAfterLaunchARunCountsAsHavingStartedElfhub
        else { return openElfhubFirstMessage }
        guard hasCompletedOnboarding else { return finishSetupFirstMessage }
        return nil
    }
}

@MainActor
final class ElfhubShortcutActions {
    /// Longer Shortcut text is refused rather than cut, so nothing the
    /// Shortcut meant to send is lost without a word.
    nonisolated static let maximumShortcutTextCharacters = 8_000
    /// How long Ask an Elf waits for the answer before it says where the
    /// answer will appear instead. Below what the system gives an action:
    /// Apple's `IntentCancellationReason.timeout` documents "a default timeout
    /// of around 30 seconds" on iOS, iPadOS, tvOS, visionOS and watchOS (macOS
    /// isn't named), and Siri may stop waiting sooner, so it answers in time.
    nonisolated static let defaultMaximumSecondsToWaitForAnAnswer: TimeInterval = 20
    nonisolated static let titlePrefix = "Shortcut: "
    /// Shortcut-started tasks queued or running at once, across all Elfs: a
    /// Shortcut in a loop or an automation can't pile up model calls. A task
    /// waiting on the user's answer doesn't count (it calls no model).
    nonisolated static let maximumShortcutTasksAtOnce = 5
    nonisolated static let tooManyShortcutTasksMessage =
        String(
            localized: "Five Shortcut tasks are already waiting or running in elfhub. Run this again when one has finished.",
            comment: "Shortcuts result when too many Shortcut tasks are running."
        )

    private let elfManager: ElfManager
    private let elfTaskScheduler: ElfTaskScheduler
    private let elfScheduleRunner: ElfScheduleRunner
    /// Nil when the action may run, else what it says instead (ShortcutReadiness).
    private let readinessRefusal: () -> String?
    /// Nil when this Elf's background work can start now; else why not: no
    /// model that can use tools, or the message a turn shows at a spend limit.
    private let whyBackgroundWorkCantStart: (Elf) -> String?
    /// The Elf the user has selected, which a Shortcut with no Elf picked
    /// reaches. Only read: a Shortcut never changes the selection.
    private let selectedElfIdentifier: () -> String
    /// The stream a run's bubbles go to: its Elf's own.
    private let conversationIdentifierForShortcutRun: (Elf) -> UUID
    /// Shows that the run started, in that chat, and marks the chat as having
    /// read outside content.
    private let recordShortcutRunStarted: (ShortcutRunStartedBubble) -> Void
    private let maximumSecondsToWaitForAnAnswer: TimeInterval
    private let secondsBetweenAnswerChecks: TimeInterval

    init(
        elfManager: ElfManager,
        elfTaskScheduler: ElfTaskScheduler,
        elfScheduleRunner: ElfScheduleRunner,
        readinessRefusal: @escaping () -> String?,
        whyBackgroundWorkCantStart: @escaping (Elf) -> String?,
        selectedElfIdentifier: @escaping () -> String,
        conversationIdentifierForShortcutRun: @escaping (Elf) -> UUID,
        recordShortcutRunStarted: @escaping (ShortcutRunStartedBubble) -> Void,
        maximumSecondsToWaitForAnAnswer: TimeInterval = ElfhubShortcutActions.defaultMaximumSecondsToWaitForAnAnswer,
        secondsBetweenAnswerChecks: TimeInterval = 0.25
    ) {
        self.elfManager = elfManager
        self.elfTaskScheduler = elfTaskScheduler
        self.elfScheduleRunner = elfScheduleRunner
        self.readinessRefusal = readinessRefusal
        self.whyBackgroundWorkCantStart = whyBackgroundWorkCantStart
        self.selectedElfIdentifier = selectedElfIdentifier
        self.conversationIdentifierForShortcutRun = conversationIdentifierForShortcutRun
        self.recordShortcutRunStarted = recordShortcutRunStarted
        self.maximumSecondsToWaitForAnAnswer = maximumSecondsToWaitForAnAnswer
        self.secondsBetweenAnswerChecks = secondsBetweenAnswerChecks
    }

    /// What a run's chat shows when it starts.
    struct ShortcutRunStartedBubble: Equatable {
        let reportText: String
        let elfIdentifier: String
        let taskIdentifier: UUID
        let conversationIdentifier: UUID
        /// The title a new chat gets.
        let conversationTitle: String
    }

    // MARK: Elfs and schedules to pick from

    /// Every Elf, the main Elf first.
    func elfChoices() -> [(identifier: String, name: String)] {
        let mainElf = elfManager.mainElf
        let sideElfs = elfManager.elfs.filter { !$0.isMainElf }
        return [(mainElf.id, mainElf.configuration.identity.name)]
            + sideElfs.map { ($0.id, $0.configuration.identity.name) }
    }

    /// The schedules a Shortcut can pick, with their Elf's name: paused ones
    /// are left out (a Shortcut already set to one is told it's paused, so
    /// it is still found by its identifier).
    func scheduleChoices(includingPaused: Bool = false) -> [(identifier: UUID, title: String, elfName: String)] {
        elfScheduleRunner.schedules
            .filter { includingPaused || !$0.isPaused }
            .map { schedule in (schedule.id, schedule.title, elfName(forIdentifier: schedule.elfIdentifier)) }
    }

    // MARK: Actions

    /// Ask an Elf: the Elf (the selected one when none is picked) works on the
    /// text as a background task and the answer comes back to the Shortcut;
    /// the run shows in that Elf's chat. When it takes longer than the wait,
    /// the Shortcut is told where the answer will appear.
    func askElf(elfIdentifier: String?, text: String) async -> String {
        let startedTask: ElfTask
        switch startShortcutTask(elfIdentifier: elfIdentifier, text: text) {
        case .refused(let refusalMessage): return refusalMessage
        case .started(let task): startedTask = task
        }
        let elfName = elfName(forIdentifier: startedTask.elfIdentifier)
        let waitDeadline = Date().addingTimeInterval(maximumSecondsToWaitForAnAnswer)
        while Date() < waitDeadline {
            if let latestTask = elfTaskScheduler.task(withIdentifier: startedTask.id),
               let answer = Self.answer(for: latestTask, elfName: elfName) {
                return answer
            }
            // Cancelled (the Shortcut was stopped or timed out): stop
            // waiting; the task goes on and reports in its chat.
            do {
                try await Task.sleep(for: .seconds(secondsBetweenAnswerChecks))
            } catch {
                break
            }
        }
        return String(
            localized: "\(elfName) is still working on it. The answer will appear in its chat in elfhub.",
            comment: "Shortcuts result of Ask an Elf when the answer takes too long."
        )
    }

    /// Start a task: the Elf works on the instruction in the background,
    /// like a schedule's run; the Shortcut is told it started.
    func startTask(elfIdentifier: String?, instruction: String) -> String {
        switch startShortcutTask(elfIdentifier: elfIdentifier, text: instruction) {
        case .refused(let refusalMessage): return refusalMessage
        case .started(let task):
            return String(
                localized: "\(elfName(forIdentifier: task.elfIdentifier)) started it. Its report will appear in its chat in elfhub.",
                comment: "Shortcuts result when a task started; the value is the Elf's name."
            )
        }
    }

    /// Run a schedule now: the schedule runs once, as it would on time,
    /// without moving its next time. Nothing new comes from the Shortcut but
    /// the pick, so the run is the schedule's own.
    func runScheduleNow(scheduleIdentifier: UUID) async -> String {
        if let readinessRefusalMessage = readinessRefusal() { return readinessRefusalMessage }
        guard let schedule = elfScheduleRunner.schedule(withIdentifier: scheduleIdentifier) else {
            return String(localized: "That schedule is gone.", comment: "Shortcuts result when the picked schedule was deleted.")
        }
        // Paused by the user: a Shortcut doesn't run it behind their back.
        // Run now in elfhub itself still can.
        guard !schedule.isPaused else {
            return String(localized: "“\(schedule.title)” is paused.", comment: "Shortcuts result when the picked schedule is paused.")
        }
        // A reminder calls no language model; a task or a watch does.
        if !schedule.kind.isReminder {
            guard let scheduleElf = elfManager.elf(withIdentifier: schedule.elfIdentifier) else {
                return String(localized: "That schedule's Elf is gone.", comment: "Shortcuts result when the schedule's Elf was deleted.")
            }
            if let backgroundWorkRefusal = whyBackgroundWorkCantStart(scheduleElf) { return backgroundWorkRefusal }
        }
        let runRecord = await elfScheduleRunner.runNow(scheduleIdentifier: scheduleIdentifier)
        return Self.runNowMessage(for: runRecord, scheduleTitle: schedule.title)
    }

    // MARK: Helpers

    private enum ShortcutTaskStart {
        case started(ElfTask)
        case refused(String)
    }

    private func startShortcutTask(elfIdentifier: String?, text: String) -> ShortcutTaskStart {
        if let readinessRefusalMessage = readinessRefusal() { return .refused(readinessRefusalMessage) }
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            return .refused(String(localized: "There's no text to send.", comment: "Shortcuts result when the Shortcut passed empty text."))
        }
        guard trimmedText.count <= Self.maximumShortcutTextCharacters else {
            return .refused(String(
                localized: "That text is longer than 8,000 characters, so it wasn't sent. Shorten it and run the Shortcut again.",
                comment: "Shortcuts result when the passed text is too long."
            ))
        }
        let shortcutTasksWaitingOrRunning = elfTaskScheduler.tasks.filter { listedTask in
            listedTask.instructionCameFromAShortcut && (listedTask.status == .queued || listedTask.status == .running)
        }
        guard shortcutTasksWaitingOrRunning.count < Self.maximumShortcutTasksAtOnce else {
            return .refused(Self.tooManyShortcutTasksMessage)
        }
        let workingElf: Elf
        if let elfIdentifier {
            guard let pickedElf = elfManager.elf(withIdentifier: elfIdentifier) else {
                return .refused(String(localized: "That Elf is gone.", comment: "Shortcuts result when the picked Elf was deleted."))
            }
            workingElf = pickedElf
        } else {
            // None picked: the Elf the user has selected (the main Elf if it is gone meanwhile).
            workingElf = elfManager.elf(withIdentifier: selectedElfIdentifier()) ?? elfManager.mainElf
        }
        if let backgroundWorkRefusal = whyBackgroundWorkCantStart(workingElf) { return .refused(backgroundWorkRefusal) }
        let conversationIdentifier = conversationIdentifierForShortcutRun(workingElf)
        let runTitle = Self.runTitle(forShortcutText: trimmedText)
        let queuedTask: ElfTask
        do {
            queuedTask = try elfTaskScheduler.enqueue(
                elfIdentifier: workingElf.id,
                instruction: trimmedText,
                originConversationIdentifier: conversationIdentifier,
                title: runTitle,
                // Outside content from the start: what it changes is flagged, and
                // remember, schedules and the consent check find no words of the user's.
                influencedBy: [.sharedText],
                instructionCameFromAShortcut: true
            )
        } catch {
            return .refused(String(
                localized: "It couldn't start: \(error.localizedDescription)",
                comment: "Shortcuts result when a task couldn't be queued; the value is the error."
            ))
        }
        // No suspension since the enqueue, so the run can't have reported yet.
        recordShortcutRunStarted(ShortcutRunStartedBubble(
            reportText: ElfTaskReportText.report(for: queuedTask, elfName: workingElf.configuration.identity.name),
            elfIdentifier: workingElf.id,
            taskIdentifier: queuedTask.id,
            conversationIdentifier: conversationIdentifier,
            conversationTitle: runTitle
        ))
        return .started(queuedTask)
    }

    /// "Shortcut: " and the text's first line, at most 140 characters.
    static func runTitle(forShortcutText shortcutText: String) -> String {
        let firstLine = shortcutText.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces) ?? shortcutText
        let fullTitle = titlePrefix + firstLine
        guard fullTitle.count > ElfTask.maximumDisplayTitleCharacters else { return fullTitle }
        return String(fullTitle.prefix(ElfTask.maximumDisplayTitleCharacters - 1)) + "…"
    }

    /// What Ask an Elf returns once the task has ended or asks something;
    /// nil while it is still queued or running.
    static func answer(for elfTask: ElfTask, elfName: String) -> String? {
        switch elfTask.status {
        case .done:
            return elfTask.result?.summary ?? String(
                localized: "Done.",
                comment: "Shortcuts result of Ask an Elf when the task finished without a summary."
            )
        case .failed:
            let failureReason = (elfTask.failureReason ?? String(
                localized: "it stopped",
                comment: "Shortcuts result: fallback reason a task failed, inside a sentence."
            )).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            return String(
                localized: "\(elfName) couldn't finish it: \(failureReason).",
                comment: "Shortcuts result of Ask an Elf when the task failed."
            )
        case .needsInput:
            let pendingQuestion = elfTask.pendingQuestion ?? ""
            return String(
                localized: "\(elfName) asks: \(pendingQuestion) Answer in elfhub.",
                comment: "Shortcuts result of Ask an Elf when the Elf asks the user something."
            )
        case .cancelled:
            return String(localized: "\(elfName) stopped.", comment: "Shortcuts result of Ask an Elf when the task was stopped.")
        case .queued, .running:
            return nil
        }
    }

    static func runNowMessage(for runRecord: ElfScheduleRunRecord?, scheduleTitle: String) -> String {
        guard let runRecord else {
            return String(
                localized: "“\(scheduleTitle)” is already running.",
                comment: "Shortcuts result of Run schedule now when it is already running."
            )
        }
        switch runRecord.outcome {
        case .checkedNoChange:
            return String(
                localized: "Checked “\(scheduleTitle)”: nothing new.",
                comment: "Shortcuts result of Run schedule now when a watch saw no change."
            )
        case .checkFailed(let reason):
            return String(
                localized: "“\(scheduleTitle)” couldn't check: \(reason)",
                comment: "Shortcuts result of Run schedule now when a watch failed."
            )
        case .skipped(.couldNotStart(let reason)):
            return String(
                localized: "“\(scheduleTitle)” couldn't start: \(reason)",
                comment: "Shortcuts result of Run schedule now when the run couldn't start."
            )
        case .skipped:
            return String(
                localized: "“\(scheduleTitle)” didn't run.",
                comment: "Shortcuts result of Run schedule now when the run was skipped."
            )
        case .ranNow, .firedOnTime, .firedLate:
            return runRecord.taskIdentifier == nil
                ? String(localized: "Ran “\(scheduleTitle)”.", comment: "Shortcuts result of Run schedule now after a reminder.")
                : String(
                    localized: "Started “\(scheduleTitle)”. Its report will appear in elfhub.",
                    comment: "Shortcuts result of Run schedule now after a task started."
                )
        }
    }

    private func elfName(forIdentifier elfIdentifier: String) -> String {
        elfIdentifier == ElfManager.mainElfIdentifier
            ? elfManager.mainElf.configuration.identity.name
            : ElfTaskTools.elfName(forIdentifier: elfIdentifier, in: elfManager)
    }
}
