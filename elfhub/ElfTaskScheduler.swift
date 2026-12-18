//
//  ElfTaskScheduler.swift
//  elfhub
//
//  Runs background tasks. A task starts when there's room — one at a time
//  per elf, three in all — and runs the agent loop as that elf in its
//  background-worker role: its own notes, files and skills, plus the
//  worker's tools (report progress, ask the user, finish), and never the
//  screen itself (pointing, acting) or the main elf's task tools — a run
//  the user let use the screen hands that work to the screen agent and
//  reads its reports. Each run has 25
//  model rounds and 15 minutes, and a task 80,000 output tokens in all; out
//  of budget, it stops as failed with its notes kept. A run with the screen
//  also gets the time its screen work may take (the steps' and waits' time,
//  and 20 s a step for the screen agent's thinking, as in the foreground);
//  that screen work has its own deadline, a little before the run's, which
//  stops it within a sub-task too, so the worker can read the last report.
//  The tokens cover the worker only: the screen agent's go to the usage
//  ledger and its card. A run that fails because the service was busy or
//  the connection dropped is queued again once, two minutes later. A task
//  that asks the user waits until answered. Esc never cancels background work — only the
//  user's "cancel" (by voice, through the main elf, or in the hub) does.
//  macOS is told work is under way so App Nap doesn't stall it.
//

import Combine
import Foundation

/// What a background task gets for one run on the user's screen, after the
/// user said yes to its request_screen: the screen work it hands to the
/// screen agent (the worker never sees or acts on the screen itself), and
/// the clean-up for when the run ends (the pointer back, the pill, the
/// screen back to the main elf).
struct ElfWorkerScreenAccess {
    let screenWork: ScreenWorkForTurn
    let finish: @MainActor () -> Void
}

enum ElfWorkerScreenAccessOutcome {
    case granted(ElfWorkerScreenAccess)
    /// The screen can't be used now; the reason is told to the elf.
    case unavailable(reason: String)
}

@MainActor
final class ElfTaskScheduler: ObservableObject {
    static let maximumConcurrentTasks = 3
    static let maximumWorkerRounds = 25
    static let maximumOutputTokensPerTask = 80_000
    static let maximumDurationPerRunInSeconds: TimeInterval = 15 * 60
    /// What a run keeps after its screen work's deadline: time for a wait
    /// already under way to end, and for the worker to read the screen
    /// agent's report and finish — the run's own deadline would otherwise
    /// stop the worker before it reads a report that ended for time.
    static let workerTimeAfterScreenWorkInSeconds: TimeInterval = ComputerUseRunLimits.maximumSingleWaitInSeconds + 3 * 60

    static func screenWorkDeadline(runDeadline: Date) -> Date {
        runDeadline.addingTimeInterval(-workerTimeAfterScreenWorkInSeconds)
    }

    /// A run's deadline: 15 minutes for the worker, and with the screen the
    /// time its screen work may take — every step's active time and every
    /// wait, plus the model's thinking for each step, which isn't active time
    /// (the foreground deadline's `ComputerUseRequestBudget.modelSecondsAllowedPerStep`).
    static func runDeadline(startingAt runStartedAt: Date, withScreen: Bool, limits: ComputerUseRunLimits) -> Date {
        let runDeadlineWithoutScreen = runStartedAt.addingTimeInterval(maximumDurationPerRunInSeconds)
        guard withScreen else { return runDeadlineWithoutScreen }
        return runDeadlineWithoutScreen.addingTimeInterval(
            limits.maximumWholeRunDurationInSeconds
                + Double(limits.maximumSteps) * ComputerUseRequestBudget.modelSecondsAllowedPerStep
        )
    }

    /// The service busy or failing for a moment, or the connection dropped:
    /// worth one more run a little later. Never a rejected request, a rate
    /// limit (the fallback list handles those), a refusal, a stop or the budget.
    static func isBusyServiceFailure(_ error: Error) -> Bool {
        if LanguageModelRetryPolicy.isTransientStreamFailure(error) { return true }
        if case let LanguageModelProviderError.httpError(statusCode, _) = error {
            return statusCode >= 500
        }
        return false
    }

    static let maximumBusyServiceRequeues = 1
    static let requestScreenToolName = "request_screen"
    /// The worker's own tools: they note progress, ask the user (for an
    /// answer or the screen) or finish, changing nothing outside the task.
    static let workerToolsThatOnlyTouchTheTask: Set<String> = ["report_progress", "ask_user", requestScreenToolName, "finish_task"]
    /// How long a task queued again after a busy service waits; shortened in tests.
    var busyServiceRequeueDelayInSeconds: TimeInterval = 2 * 60

    /// Every elf's tasks, oldest first.
    @Published private(set) var tasks: [ElfTask] = []

    /// A task finished (done, failed or cancelled).
    var onTaskFinished: ((ElfTask) -> Void)?
    /// A task asked the user something and is waiting.
    var onTaskNeedsInput: ((ElfTask) -> Void)?
    /// A run stopped on an error (not a cancel): CompanionManager offers to
    /// report it.
    var onTaskRunFailedWithError: ((Error) -> Void)?

    private let elfManager: ElfManager
    private let languageModelProviderForWorker: (Elf) -> LanguageModelProvider?
    private let maximumOutputTokensPerTask: Int
    /// The web and the user's folders, for elfs that may use them.
    private let outsideToolsForElf: (Elf) -> [ElfTool]
    private var runningTaskHandles: [UUID: Task<Void, Never>] = [:]
    private var taskIdentifiersBeingCancelled: Set<UUID> = []
    /// Tasks of a deleted elf: stopped, never saved or reported again.
    private var forgottenTaskIdentifiers: Set<UUID> = []
    /// Sets up a run on the user's screen for a task the user let use it;
    /// the date is its screen work's deadline (`screenWorkDeadline`).
    private let screenAccessForWorker: (Elf, ElfTask, LanguageModelProvider, Date) async -> ElfWorkerScreenAccessOutcome
    /// The kits, for a run the user let use the screen (KitTool).
    private let kitsForTurnProvider: () -> KitsForTurn?
    /// Asked for each queued task a schedule made, just before it could start:
    /// false when the schedule was paused, edited or deleted since (the task
    /// is then cancelled, never run).
    private let scheduledTaskMayStart: (ElfTask) -> Bool

    /// What a task asks after the user stopped it on the screen.
    static let stoppedOnTheScreenQuestion = "You stopped me while I was using your screen. Should I carry on another way, or leave it there?"

    /// `languageModelProviderForWorker` gives the model an elf works with in
    /// the background (one that can use tools), or nil when there's none.
    init(
        elfManager: ElfManager,
        languageModelProviderForWorker: @escaping (Elf) -> LanguageModelProvider?,
        maximumOutputTokensPerTask: Int = ElfTaskScheduler.maximumOutputTokensPerTask,
        outsideToolsForElf: @escaping (Elf) -> [ElfTool] = { _ in [] },
        screenAccessForWorker: @escaping (Elf, ElfTask, LanguageModelProvider, Date) async -> ElfWorkerScreenAccessOutcome = { _, _, _, _ in
            .unavailable(reason: "the screen isn't available to background work here.")
        },
        kitsForTurnProvider: @escaping () -> KitsForTurn? = { nil },
        scheduledTaskMayStart: @escaping (ElfTask) -> Bool = { _ in true }
    ) {
        self.scheduledTaskMayStart = scheduledTaskMayStart
        self.screenAccessForWorker = screenAccessForWorker
        self.kitsForTurnProvider = kitsForTurnProvider
        self.outsideToolsForElf = outsideToolsForElf
        self.elfManager = elfManager
        self.languageModelProviderForWorker = languageModelProviderForWorker
        self.maximumOutputTokensPerTask = maximumOutputTokensPerTask
    }

    // MARK: Loading

    /// Reads every elf's tasks; tasks that were running when elfhub quit are
    /// queued again and started.
    func loadTasksAndResumeInterruptedOnes() {
        var loadedTasks: [ElfTask] = []
        var loadedTaskIdentifiers: Set<UUID> = []
        var tasksParkedAtLaunch: [ElfTask] = []
        for elf in elfManager.elfs {
            let elfTaskStore = ElfTaskStore(home: elf.home)
            let identifiersOfTasksRunningAtQuit = Set(elfTaskStore.tasks().filter { $0.status == .running }.map(\.id))
            _ = try? elfTaskStore.requeueInterruptedTasks()
            // A task interrupted twice in a row is parked with a question instead of queued.
            tasksParkedAtLaunch += elfTaskStore.tasks().filter {
                identifiersOfTasksRunningAtQuit.contains($0.id) && $0.status == .needsInput
            }
            // Only the elf's own tasks, each once — a folder duplicated in
            // Finder carries copies of the original's task files.
            for storedTask in elfTaskStore.tasks()
            where storedTask.elfIdentifier == elf.id && !loadedTaskIdentifiers.contains(storedTask.id) {
                loadedTasks.append(storedTask)
                loadedTaskIdentifiers.insert(storedTask.id)
            }
        }
        // Old finished tasks go, so the list and the files don't grow forever.
        let forgottenFinishedTasks = Self.finishedTasksToForget(among: loadedTasks, now: Date())
        let forgottenTaskIdentifiers = Set(forgottenFinishedTasks.map(\.id))
        for forgottenTask in forgottenFinishedTasks {
            if let taskElf = elfManager.elf(withIdentifier: forgottenTask.elfIdentifier) {
                ElfTaskStore(home: taskElf.home).delete(taskIdentifier: forgottenTask.id)
            }
        }
        tasks = loadedTasks.filter { !forgottenTaskIdentifiers.contains($0.id) }.sorted { $0.createdAt < $1.createdAt }
        startTasksThatHaveRoom()
        // A task queued again after a busy service, before a quit, starts
        // when its time comes — not only at the next unrelated start.
        let now = Date()
        for heldBackTask in tasks where heldBackTask.status == .queued {
            if let notBefore = heldBackTask.notBefore, notBefore > now {
                scheduleStartCheck(afterSeconds: notBefore.timeIntervalSince(now))
            }
        }
        for parkedTask in tasksParkedAtLaunch where tasks.contains(where: { $0.id == parkedTask.id }) {
            onTaskNeedsInput?(parkedTask)
        }
    }

    // MARK: Assigning, answering, cancelling

    /// Queues a task for an elf ("main" for a background copy of the main
    /// elf) and starts it if there's room.
    @discardableResult
    func enqueue(
        elfIdentifier: String,
        instruction: String,
        contextFromMain: String = "",
        conversationExcerpt: [ElfTaskConversationTurn] = [],
        originConversationIdentifier: UUID? = nil,
        wasAssignedByMainElf: Bool = false,
        kitRepairCommand: String? = nil,
        title: String? = nil,
        origin: ElfTaskOrigin = .chat,
        scheduledRunNote: String? = nil,
        usedResources: Set<ElfOutsideResource> = [],
        influencedBy: Set<ElfChangeLogEntry.Influence> = []
    ) throws -> ElfTask {
        guard elfManager.elf(withIdentifier: elfIdentifier) != nil else { throw ElfManagerError.unknownElf(elfIdentifier) }
        var newTask = ElfTask(
            elfIdentifier: elfIdentifier,
            instruction: instruction,
            contextFromMain: contextFromMain,
            conversationExcerpt: conversationExcerpt,
            originConversationIdentifier: originConversationIdentifier,
            wasAssignedByMainElf: wasAssignedByMainElf,
            kitRepairCommand: kitRepairCommand,
            title: title,
            origin: origin,
            scheduledRunNote: scheduledRunNote
        )
        newTask.usedResources = usedResources
        newTask.influencedBy = influencedBy
        store(newTask)
        startTasksThatHaveRoom()
        return task(withIdentifier: newTask.id) ?? newTask
    }

    /// A task repairing this command is queued, running or waiting.
    func isKitRepairUnderway(_ commandReference: KitCommandReference) -> Bool {
        tasks.contains { $0.kitRepairCommand == commandReference.description && !$0.status.isFinished }
    }

    /// How long a yes to "may i use your screen?" lasts: the screen isn't
    /// taken long after (or after a relaunch) when the user has moved on.
    static let screenGrantLifetimeInSeconds: TimeInterval = 5 * 60

    nonisolated static func isScreenGrantStillValid(grantedAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(grantedAt) <= screenGrantLifetimeInSeconds
    }

    /// Finished tasks kept per elf; older ones beyond this are forgotten.
    static let finishedTasksKeptPerElf = 50
    /// Finished, reported tasks older than this are forgotten.
    static let finishedTaskLifetimeInSeconds: TimeInterval = 30 * 86_400

    /// Finished tasks to forget: reported ones older than 30 days, and any
    /// beyond an elf's newest 50 finished ones. Waiting or unreported tasks stay.
    nonisolated static func finishedTasksToForget(among elfTasks: [ElfTask], now: Date) -> [ElfTask] {
        var tasksToForget: [ElfTask] = []
        let finishedTasksByElf = Dictionary(grouping: elfTasks.filter { $0.status.isFinished }, by: \.elfIdentifier)
        for (_, finishedTasks) in finishedTasksByElf {
            let newestFirst = finishedTasks.sorted { $0.createdAt > $1.createdAt }
            for (position, finishedTask) in newestFirst.enumerated() {
                // Never one the user hasn't been told about yet. (Age is from
                // when the task was made; tasks don't record when they ended.)
                guard finishedTask.reportedToUser else { continue }
                let isBeyondTheKeptNumber = position >= finishedTasksKeptPerElf
                let isOld = now.timeIntervalSince(finishedTask.createdAt) > finishedTaskLifetimeInSeconds
                if isBeyondTheKeptNumber || isOld {
                    tasksToForget.append(finishedTask)
                }
            }
        }
        return tasksToForget.sorted { $0.createdAt < $1.createdAt }
    }

    /// Why a task failed, in words that can be spoken — never an API's raw
    /// error body.
    nonisolated static func spokenFailureReason(for error: Error) -> String {
        if let providerError = error as? LanguageModelProviderError {
            switch providerError {
            case let .httpError(statusCode, _):
                switch statusCode {
                case 401, 403: return "the model's service didn't accept the key"
                case 429: return "the model's service said it's had too many requests for now"
                case 500...599: return "the model's service is busy right now"
                default: return "the model's service answered with an error (\(statusCode))"
                }
            case .streamFailed: return "the model's reply was cut off partway"
            case .invalidResponse: return "the model's service sent back something unreadable"
            case let .missingConfiguration(detail): return detail
            case .declined: return "the model declined to work on it"
            }
        }
        if error is URLError {
            return "the internet connection dropped"
        }
        if let elfAgentLoopError = error as? ElfAgentLoopError {
            return elfAgentLoopError.localizedDescription
        }
        if let chatGPTPlanUsageError = error as? ChatGPTPlanUsageError {
            return chatGPTPlanUsageError.wordingForAnElf
        }
        return "something went wrong while it worked"
    }

    /// The user's answer to a task's question: it goes back in the queue.
    /// `usersOwnWords` is what the user actually said when someone else
    /// (the main elf) passes the answer on — a screen request is granted
    /// only by those words, never by the passed-on answer.
    func answer(taskIdentifier: UUID, answer: String, usersOwnWords: String? = nil) throws {
        guard var answeredTask = task(withIdentifier: taskIdentifier) else { throw ElfTaskError.unknownTask }
        try answeredTask.move(to: .queued)
        let taskJournal = journal(forTask: answeredTask)
        try? taskJournal?.append(.answerReceived)
        if let pendingQuestion = answeredTask.pendingQuestion {
            answeredTask.answers.append("\(pendingQuestion) → \(answer)")
        } else {
            answeredTask.answers.append(answer)
        }
        // A yes to "may i use your screen?" lets the next run use it.
        if answeredTask.isWaitingForTheScreen {
            let userSaidYes = SpokenConfirmationParser.interpret(usersOwnWords ?? answer, requiredVerbKeywords: []) == .confirmed
            answeredTask.screenGrantedAt = userSaidYes ? Date() : nil
            if userSaidYes {
                try? taskJournal?.append(.screenGranted)
            }
        }
        answeredTask.pendingQuestion = nil
        answeredTask.isWaitingForTheScreen = false
        store(answeredTask)
        startTasksThatHaveRoom()
    }

    func cancel(taskIdentifier: UUID) {
        guard var cancelledTask = task(withIdentifier: taskIdentifier), !cancelledTask.status.isFinished else { return }
        if cancelledTask.status == .running, let runningTaskHandle = runningTaskHandles[taskIdentifier] {
            // The run notices, stops, and records it as cancelled.
            taskIdentifiersBeingCancelled.insert(taskIdentifier)
            runningTaskHandle.cancel()
            return
        }
        try? cancelledTask.move(to: .cancelled)
        store(cancelledTask)
        onTaskFinished?(cancelledTask)
    }

    /// The user was told these results.
    func markReported(taskIdentifiers: [UUID]) {
        for taskIdentifier in taskIdentifiers {
            guard var reportedTask = task(withIdentifier: taskIdentifier), !reportedTask.reportedToUser else { continue }
            reportedTask.reportedToUser = true
            store(reportedTask)
        }
    }

    /// Before an elf is deleted: its tasks stop, and are forgotten — not
    /// saved, not reported. Waits for a running one to stop, so it can't
    /// write into the folder as it goes to the Trash.
    func cancelAndForgetTasks(forElfIdentifier elfIdentifier: String) async {
        let forgottenTasks = tasks.filter { $0.elfIdentifier == elfIdentifier }
        forgottenTaskIdentifiers.formUnion(forgottenTasks.map(\.id))
        tasks.removeAll { $0.elfIdentifier == elfIdentifier }
        for forgottenTask in forgottenTasks {
            guard let runningTaskHandle = runningTaskHandles[forgottenTask.id] else { continue }
            runningTaskHandle.cancel()
            await runningTaskHandle.value
        }
    }

    func task(withIdentifier taskIdentifier: UUID) -> ElfTask? {
        tasks.first { $0.id == taskIdentifier }
    }

    /// A task by the short id the main elf sees ("3f2a9c1e"), or its full id.
    func task(withShortIdentifier shortIdentifier: String) -> ElfTask? {
        let loweredIdentifier = shortIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // At least four characters, so a stray "a" or "3" from the model
        // can't match (and cancel or answer) some other task.
        guard loweredIdentifier.count >= Self.minimumShortTaskIdentifierLength else { return nil }
        return tasks.last { $0.id.uuidString.lowercased().hasPrefix(loweredIdentifier) }
    }

    static let minimumShortTaskIdentifierLength = 4

    /// Waits until no task is running (used by tests).
    func waitUntilIdle() async {
        while let runningTaskHandle = runningTaskHandles.values.first {
            await runningTaskHandle.value
        }
    }

    // MARK: Starting

    /// Which queued tasks may start now: oldest first, one per elf, and no
    /// more than `maximumConcurrentTasks` running in all.
    nonisolated static func tasksToStart(queuedTasks: [ElfTask], runningTasks: [ElfTask], maximumConcurrentTasks: Int, now: Date = Date()) -> [ElfTask] {
        var busyElfIdentifiers = Set(runningTasks.map(\.elfIdentifier))
        var runningCount = runningTasks.count
        var startableTasks: [ElfTask] = []
        for queuedTask in queuedTasks.sorted(by: { $0.createdAt < $1.createdAt }) {
            guard runningCount < maximumConcurrentTasks else { break }
            // Queued again after a busy service: not before its time.
            if let notBefore = queuedTask.notBefore, notBefore > now { continue }
            guard !busyElfIdentifiers.contains(queuedTask.elfIdentifier) else { continue }
            startableTasks.append(queuedTask)
            busyElfIdentifiers.insert(queuedTask.elfIdentifier)
            runningCount += 1
        }
        return startableTasks
    }

    private func startTasksThatHaveRoom() {
        // A run that waited queued may belong to a schedule that has changed.
        let queuedScheduledTasksToRefuse = tasks.filter {
            // Only a run that never started: one requeued after a question was
            // answered, or after a relaunch, has started and goes on.
            $0.status == .queued && $0.scheduleIdentifier != nil && $0.budgetUsage.startedAt == nil && !scheduledTaskMayStart($0)
        }
        for refusedTask in queuedScheduledTasksToRefuse {
            cancel(taskIdentifier: refusedTask.id)
        }
        let startableTasks = Self.tasksToStart(
            queuedTasks: tasks.filter { $0.status == .queued },
            runningTasks: tasks.filter { $0.status == .running },
            maximumConcurrentTasks: Self.maximumConcurrentTasks
        )
        for var startingTask in startableTasks {
            try? startingTask.move(to: .running)
            startingTask.notBefore = nil
            if startingTask.budgetUsage.startedAt == nil {
                startingTask.budgetUsage.startedAt = Date()
            }
            store(startingTask)
            let startingTaskIdentifier = startingTask.id
            runningTaskHandles[startingTaskIdentifier] = Task { [weak self] in
                await self?.run(taskIdentifier: startingTaskIdentifier)
                self?.runningTaskHandles[startingTaskIdentifier] = nil
                self?.startTasksThatHaveRoom()
            }
        }
    }

    // MARK: Running

    /// The model a worker uses: its own when it can use tools, otherwise
    /// the main model when that can, otherwise none.
    nonisolated static func workerConfiguration(
        elfPreferredConfiguration: ProviderConfiguration?,
        mainConfiguration: ProviderConfiguration?
    ) -> ProviderConfiguration? {
        if let elfPreferredConfiguration, elfPreferredConfiguration.supportsToolCalling { return elfPreferredConfiguration }
        if let mainConfiguration, mainConfiguration.supportsToolCalling { return mainConfiguration }
        return nil
    }

    /// A worker's tools: its own folder and skills, plus progress, asking
    /// and finishing. No screen tools and no task tools.
    static func workerToolRegistry(session: ElfWorkerSession, outsideTools: [ElfTool] = [], mayRequestScreen: Bool = true) -> ElfToolRegistry {
        ElfToolRegistry(tools: ElfFileTools.allTools + ElfWorkerTools.tools(session: session, mayRequestScreen: mayRequestScreen) + outsideTools)
    }

    /// Said to a worker that answered with words only.
    static let finishNudge = "you haven't finished the task yet. keep working with your tools, call ask_user if you need the user, or call finish_task with a short summary when you're done."

    static let workerInstructions = """
    how to work on this task: nobody is watching while you work. use your tools — read your notes and skills, and write longer findings to a file under files/ so the user can open it later. call report_progress now and then with a short note. if you need something only the user can tell you, call ask_user with one clear question and stop. if part of the task can only be done in the user's apps on their screen, call request_screen saying what for, and stop. when you're done, call finish_task with a summary of two or three sentences, written to be spoken to the user, and the files you wrote. don't ask for permission to start; just do the task.
    """

    private func run(taskIdentifier: UUID) async {
        guard var runningTask = task(withIdentifier: taskIdentifier) else { return }
        guard let workingElf = elfManager.elf(withIdentifier: runningTask.elfIdentifier) else {
            taskIdentifiersBeingCancelled.remove(taskIdentifier)
            finish(&runningTask, as: .failed, failureReason: "the Elf for this task is gone")
            return
        }
        guard let languageModelProvider = languageModelProviderForWorker(workingElf) else {
            taskIdentifiersBeingCancelled.remove(taskIdentifier)
            finish(&runningTask, as: .failed, failureReason: "background work needs a language model that can use tools. pick one in Settings › Models.")
            return
        }

        let taskJournal = journal(forTask: runningTask)
        // Taken before this run's own start is appended, so the resume brief
        // covers only earlier runs.
        let earlierRunEntries = taskJournal?.entries() ?? []
        let earlierRunCount = earlierRunEntries.filter { journalEntry in
            if case .runStarted = journalEntry.event { return true }
            return false
        }.count
        try? taskJournal?.append(.runStarted(runNumber: earlierRunCount + 1))
        // Every way out of the run says how it ended; a run that is cut off
        // by a quit never gets here, and the relaunch marks it interrupted.
        var runEndReason: ElfTaskRunEndReason = .failed("it stopped without finishing")
        defer { try? taskJournal?.append(.runEnded(reason: runEndReason)) }

        // Keeps macOS from napping the app while the elf works.
        // App Nap is held off; a closed or idle Mac may still sleep.
        let backgroundActivity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "An Elf is working on a task"
        )
        defer { ProcessInfo.processInfo.endActivity(backgroundActivity) }

        let workerSession = ElfWorkerSession(progressNotes: runningTask.progressNotes)
        workerSession.onProgressNoted = { [weak self] progressNotes in
            guard var progressingTask = self?.task(withIdentifier: taskIdentifier) else { return }
            progressingTask.progressNotes = progressNotes
            self?.store(progressingTask)
        }
        let taskInstruction = runningTask.instruction
        let workingElfHome = workingElf.home
        let workingElfIsMainElf = workingElf.isMainElf
        var elfPromptContext = await Task.detached(priority: .utility) {
            ElfPromptContext.reading(home: workingElfHome, role: .backgroundWorker(taskInstruction: taskInstruction), isMainElf: workingElfIsMainElf)
        }.value
        // A run with the screen gets time for every step and wait chosen in
        // Settings › Tools and capabilities; its screen work ends a little
        // before the run, so the worker can still read the last report.
        let runStartedAt = Date()
        let runDeadlineWithoutScreen = Self.runDeadline(startingAt: runStartedAt, withScreen: false, limits: ComputerUseRunLimits.current())
        let runDeadlineWithScreen = Self.runDeadline(startingAt: runStartedAt, withScreen: true, limits: ComputerUseRunLimits.current())
        // The user said yes to this task using their screen: this run gets it.
        var subtasksWithJournalledScreenWork: Set<UUID> = []
        var screenAccess: ElfWorkerScreenAccess?
        var screenUnavailableReason: String?
        // Kept for a run a spend limit stops before it hands anything over: the user's yes then still counts for the next
        // run, which needs it within the same few minutes.
        let screenGrantedAtWhenThisRunStarted = runningTask.screenGrantedAt
        if let screenGrantedAt = runningTask.screenGrantedAt {
            runningTask.screenGrantedAt = nil
            store(runningTask)
            if Self.isScreenGrantStillValid(grantedAt: screenGrantedAt, now: Date()) {
                switch await screenAccessForWorker(workingElf, runningTask, languageModelProvider, Self.screenWorkDeadline(runDeadline: runDeadlineWithScreen)) {
                case let .granted(grantedScreenAccess):
                    screenAccess = grantedScreenAccess
                    // A hand-over refused at a spend limit ends this run, which then pauses on the limit (below).
                    grantedScreenAccess.screenWork.endsTheElfsRunAtSpendLimit = true
                    // What the screen agent does is kept with the task as it
                    // happens, so a stopped run or a quit still shows it.
                    grantedScreenAccess.screenWork.onRunChanged = { [weak self] changedRun in
                        guard var taskWithScreenWork = self?.task(withIdentifier: taskIdentifier) else { return }
                        // The effect is journalled when a sub-task's first acting
                        // step is recorded, so a quit or an error mid-hand-over
                        // still leaves it. A wait-only step changes nothing.
                        for subtaskRecord in changedRun.subtasks
                        where !subtasksWithJournalledScreenWork.contains(subtaskRecord.id)
                            && subtaskRecord.steps.contains(where: { !$0.hasPrefix("wait ") }) {
                            subtasksWithJournalledScreenWork.insert(subtaskRecord.id)
                            try? taskJournal?.append(.outsideEffect(kind: .screenWork, summary: "screen work: \(subtaskRecord.task)"))
                        }
                        taskWithScreenWork.recordScreenAgentRun(changedRun)
                        self?.store(taskWithScreenWork)
                    }
                case let .unavailable(reason):
                    screenUnavailableReason = reason
                }
            } else {
                screenUnavailableReason = "the user's okay ran out (it lasts \(Int(Self.screenGrantLifetimeInSeconds / 60)) minutes). ask for the screen again if you still need it."
            }
        }
        defer { screenAccess?.finish() }
        // Kit commands act on the screen, so a worker has them only in a run
        // the user let use it — or one repairing a kit command, which
        // reaches pages through the extension, never the screen agent.
        let kitsForTurn = screenAccess == nil && runningTask.kitRepairCommand == nil ? nil : kitsForTurnProvider()
        // Decided once for the whole run: only a kit repair saves commands.
        let kitToolOffer = kitsForTurn?.offer(for: .backgroundTask(isKitRepair: runningTask.kitRepairCommand != nil))
        elfPromptContext.kits = kitsForTurn?.kits ?? []
        elfPromptContext.offersKitSavingTools = kitToolOffer?.offersSavingTools ?? false
        elfPromptContext.learnsKitCommandsAutomatically = kitsForTurn?.learnsCommandsAutomatically ?? true

        let systemPrompt = (elfPromptContext.promptSections + [Self.workerInstructions]).joined(separator: "\n\n")
        // With the screen, the worker hands screen work to the screen agent
        // and reads its reports.
        let workerToolRegistry = Self.workerToolRegistry(
            session: workerSession,
            outsideTools: outsideToolsForElf(workingElf)
                + CompanionTurnPipeline.handToScreenAgentTools(
                    screenWork: screenAccess?.screenWork, kitsForTurn: kitsForTurn, offer: kitToolOffer, reportKitActivity: nil
                )
                // A background task keeps no reply to show kit runs under.
                + CompanionTurnPipeline.kitTools(kitsForTurn: kitsForTurn, offer: kitToolOffer, screenWork: screenAccess?.screenWork, reportKitActivity: nil),
            // A repair reaches pages through its kit tools, which bring the
            // browser forward themselves: it never asks for the screen.
            mayRequestScreen: screenAccess == nil && runningTask.kitRepairCommand == nil
        )
        let turnEffectLedger = ElfTurnEffectLedger(onFileChanged: { fileChange in
            try? taskJournal?.append(.outsideEffect(kind: .fileChange, summary: "\(fileChange.operation.rawValue) \(fileChange.path)"))
        })
        turnEffectLedger.onKitCommandStarted = { commandName in
            try? taskJournal?.append(.outsideEffect(kind: .kitCommand, summary: "ran \(commandName)"))
        }
        let toolContext = ElfToolContext(
            elf: workingElf,
            changeLog: ElfChangeLog(home: workingElf.home),
            origin: .task(taskIdentifier: taskIdentifier),
            userUtterance: runningTask.instruction,
            // A schedule's instruction was written by the model: its run opens
            // only addresses on the hosts the user gave when it was made.
            addressHostsTheUserGave: runningTask.scheduleIdentifier.map {
                ElfScheduleStore(home: workingElf.home).allowedAddressHosts(ofScheduleIdentifier: $0)
            },
            // What earlier runs of this task read and used still counts.
            influencedBy: runningTask.influencedBy,
            turnEffectLedger: turnEffectLedger
        )
        toolContext.usedResources = runningTask.usedResources
        // A hand-over marks the run screen-influenced once a report comes
        // back: what the screen agent read can steer what it writes after.
        // Whatever happens, the next run (and the hub) know what this one used.
        defer {
            if var endedTask = task(withIdentifier: taskIdentifier) {
                endedTask.usedResources.formUnion(toolContext.usedResources)
                endedTask.influencedBy.formUnion(toolContext.influencedBy)
                store(endedTask)
            }
            if !turnEffectLedger.recordedFileChanges.isEmpty {
                try? ElfChangeLog(home: workingElf.home).prune(now: Date())
            }
        }
        var workerUserText = Self.workerUserText(for: runningTask, earlierRunEntries: earlierRunEntries)
        if screenAccess != nil {
            workerUserText += "\n\n" + Self.screenGrantedNote
        } else if let screenUnavailableReason {
            workerUserText += "\n\nthe user said you may use their screen, but it can't be used right now: \(screenUnavailableReason) carry on another way, or finish and say what's left."
        }
        var initialRequest = LanguageModelRequest(
            systemPrompt: systemPrompt,
            history: runningTask.conversationExcerpt.map { LanguageModelHistoryTurn(userText: $0.userText, assistantText: $0.assistantText) },
            userText: workerUserText,
            images: [],
            tools: workerToolRegistry.toolDefinitions(
                for: .backgroundWorker(taskInstruction: taskInstruction),
                configuration: workingElf.configuration
            )
        )
        initialRequest.usageCategory = .backgroundTask
        let remainingOutputTokens = max(0, maximumOutputTokensPerTask - runningTask.budgetUsage.outputTokens)
        // A run with the screen gets a round per hand-over it may make (the
        // next round reads the report).
        let maximumRounds = Self.maximumWorkerRounds
            + (screenAccess.map { ScreenWorkForTurn.maximumHandovers(totalStepsForRequest: $0.screenWork.stepsLeftForRequest) } ?? 0)
        let runDeadline = screenAccess == nil ? runDeadlineWithoutScreen : runDeadlineWithScreen
        do {
            _ = try await ElfAgentLoop.run(
                initialRequest: initialRequest,
                languageModelProvider: languageModelProvider,
                toolRegistry: workerToolRegistry,
                toolContext: toolContext,
                guidanceToolNames: [],
                maximumRounds: maximumRounds,
                budget: ElfAgentLoopBudget(
                    maximumOutputTokens: remainingOutputTokens,
                    deadline: runDeadline
                ),
                textOnlyRoundNudge: Self.finishNudge,
                computerUseExecutor: nil,
                onReplyTextDelta: { _ in },
                onModelRoundEnded: { _ in },
                onModelRoundUsage: { roundUsage, roundPricing, _ in
                    // Counted as each round lands (even one that ran over the
                    // budget, a cancelled one, or one before a quit), so the
                    // task's numbers always match its journal.
                    var roundEstimatedCostInUSD: Double?
                    if var budgetedTask = task(withIdentifier: taskIdentifier) {
                        budgetedTask.budgetUsage.rounds += 1
                        if let roundUsage {
                            budgetedTask.budgetUsage.inputTokens += roundUsage.totalInputTokens
                            budgetedTask.budgetUsage.outputTokens += roundUsage.outputTokens
                        }
                        // A plan or local round has no dollars; an unknown
                        // price has none to give.
                        switch roundPricing?.source {
                        case .chatGPTPlan:
                            budgetedTask.budgetUsage.ranOnChatGPTPlan = true
                        case .onThisMac:
                            budgetedTask.budgetUsage.ranOnThisMac = true
                        case .priceList, .reportedByProvider, .unknown:
                            if let pricedDollars = roundPricing?.costInDollars {
                                roundEstimatedCostInUSD = pricedDollars
                                budgetedTask.budgetUsage.estimatedCostInUSD = (budgetedTask.budgetUsage.estimatedCostInUSD ?? 0) + pricedDollars
                            }
                        case nil:
                            break
                        }
                        store(budgetedTask)
                    }
                    guard let roundUsage else { return }
                    try? taskJournal?.append(.usage(
                        inputTokens: roundUsage.totalInputTokens,
                        outputTokens: roundUsage.outputTokens,
                        estimatedCostInUSD: roundEstimatedCostInUSD
                    ))
                },
                onToolFinished: { toolName, toolOutcome in
                    try? taskJournal?.append(.toolFinished(
                        toolName: toolName,
                        succeeded: !toolOutcome.isFailure,
                        summary: toolOutcome.resultText
                    ))
                }
            )
            runningTask = task(withIdentifier: taskIdentifier) ?? runningTask
            runningTask.progressNotes = workerSession.progressNotes
            // Stop pressed while the last round's tools ran: it's stopped.
            if taskIdentifiersBeingCancelled.remove(taskIdentifier) != nil {
                runEndReason = .stopped
                finish(&runningTask, as: .cancelled, failureReason: nil)
                return
            }
            if let pendingQuestion = workerSession.pendingQuestion {
                runEndReason = .askedAQuestion
                parkForAnswer(&runningTask, question: pendingQuestion, isAskingForTheScreen: false)
                return
            }
            if let screenRequestReason = workerSession.pendingScreenRequestReason {
                runEndReason = .askedAQuestion
                let elfName = workingElf.configuration.identity.name
                parkForAnswer(
                    &runningTask,
                    question: "\(elfName) needs your screen for a moment, to \(screenRequestReason). Okay to go ahead?",
                    isAskingForTheScreen: true
                )
                return
            }
            // The screen agent's model was at a spend limit (the worker's wasn't): it pauses on the limit, as a run whose
            // own request was stopped does, and its unused yes to the screen is kept for the run after the answer.
            if let screenWork = screenAccess?.screenWork, let spendLimitReachedError = screenWork.spendLimitThatRefusedAHandover {
                runEndReason = .askedAQuestion
                if screenWork.handoverCount == 0 {
                    runningTask.screenGrantedAt = screenGrantedAtWhenThisRunStarted
                }
                parkForAnswer(&runningTask, question: Self.questionAtSpendLimit(spendLimitReachedError), isAskingForTheScreen: false)
                return
            }
            // The user stopped it (or it reached their step) on the screen:
            // it asks how to go on rather than failing.
            if workerSession.result == nil, let screenStopQuestion = Self.questionAfterScreenWorkStopped(
                screenAgentEnding: screenAccess?.screenWork.lastReport?.ending
            ) {
                runEndReason = .askedAQuestion
                parkForAnswer(&runningTask, question: screenStopQuestion, isAskingForTheScreen: false)
                return
            }
            // Only finish_task finishes a task; talking about it doesn't.
            guard var finishedResult = workerSession.result else {
                finish(&runningTask, as: .failed, failureReason: "it stopped without finishing")
                return
            }
            finishedResult.filePaths = Self.filePathsTheElfReallyHas(
                finishedResult.filePaths,
                writtenFilePaths: Set(turnEffectLedger.recordedFileChanges.map(\.path)),
                home: workingElf.home
            )
            runningTask.result = finishedResult
            runEndReason = .finished
            finish(&runningTask, as: .done, failureReason: nil)
        } catch {
            runningTask = task(withIdentifier: taskIdentifier) ?? runningTask
            runningTask.progressNotes = workerSession.progressNotes
            if taskIdentifiersBeingCancelled.remove(taskIdentifier) != nil {
                runEndReason = .stopped
                finish(&runningTask, as: .cancelled, failureReason: nil)
            } else if let spendLimitReachedError = error as? SpendLimitReachedError {
                // Work the user asked for waits for them at a limit: its notes
                // are kept, it asks, and the user's answer once they've raised
                // the limit runs it again. Nothing was sent, so it isn't a
                // failure and no error report is offered.
                runEndReason = .askedAQuestion
                // A yes to the screen this run never used (no hand-over) is kept for the run after the answer, with
                // its own date, so it still runs out as before.
                if let screenAccess, screenAccess.screenWork.handoverCount == 0 {
                    runningTask.screenGrantedAt = screenGrantedAtWhenThisRunStarted
                }
                parkForAnswer(&runningTask, question: Self.questionAtSpendLimit(spendLimitReachedError), isAskingForTheScreen: false)
            } else if Self.isBusyServiceFailure(error), runningTask.transientFailureRetryCount < Self.maximumBusyServiceRequeues,
                      !Self.runChangedSomething(turnEffectLedger: turnEffectLedger, screenWorkTriedToAct: screenAccess?.screenWork.didTryToAct == true) {
                // A blip, not the task: queued once more, two minutes later.
                // The screen yes this run used isn't kept: the next run asks again.
                runEndReason = .failed(Self.spokenFailureReason(for: error) + " — trying again in 2 minutes")
                requeueAfterBusyService(&runningTask)
            } else {
                if let agentLoopError = error as? ElfAgentLoopError, agentLoopError == .budgetExceeded {
                    runEndReason = .outOfBudget
                } else {
                    runEndReason = .failed(Self.spokenFailureReason(for: error))
                }
                finish(&runningTask, as: .failed, failureReason: Self.spokenFailureReason(for: error))
                if !(error is CancellationError) {
                    onTaskRunFailedWithError?(error)
                }
            }
        }
    }

    /// What a worker is told when the user let it use the screen.
    static let screenGrantedNote = "the user said yes: you may use their screen now, through hand_to_screen_agent. hand over the part that needs the screen, read the report, then carry on or call finish_task. you only have it for this run."

    /// What a task asks when its model is at a spend limit: why, and what the user can do there.
    static func questionAtSpendLimit(_ spendLimitReachedError: SpendLimitReachedError) -> String {
        switch spendLimitReachedError.stopReason {
        case .limitReached:
            return spendLimitReachedError.shortReasonStartingWithACapital + ", so I've paused. Raise it in Settings › Usage and limits, then tell me to go on."
        case .monthSpendUnknown:
            // The short reason already says "so spend limits can't be checked": the question names its own remedy.
            return "This month's usage couldn't all be read, so I've paused. Open Usage and limits in Settings to choose, then tell me to go on."
        }
    }

    /// What a task asks when its last hand-over ended with the user
    /// stopping it, or at a step only the user may take; nil otherwise.
    static func questionAfterScreenWorkStopped(screenAgentEnding: ScreenAgentReport.Ending?) -> String? {
        switch screenAgentEnding {
        case .stoppedByUser, .approvalTimedOut:
            return stoppedOnTheScreenQuestion
        case let .usersStep(reason):
            // The reason is the screen's own words ("that's a password field"), so its first letter gets the capital.
            let reasonAsSentence = ScreenAgentReport.reasonAsSentence(reason)
            let reasonStartingWithACapital = reasonAsSentence.prefix(1).uppercased() + reasonAsSentence.dropFirst()
            return reasonStartingWithACapital + " Should I carry on another way, or leave it there?"
        default:
            return nil
        }
    }

    private func requeueAfterBusyService(_ requeuedTask: inout ElfTask) {
        // Straight back to the queue, as a run cut off by a quit is: the
        // status moves only allow a running task to end or ask, so no
        // other path can put a run back by mistake.
        guard requeuedTask.status == .running else { return }
        requeuedTask.status = .queued
        requeuedTask.transientFailureRetryCount += 1
        let delayInSeconds = busyServiceRequeueDelayInSeconds
        requeuedTask.notBefore = Date().addingTimeInterval(delayInSeconds)
        store(requeuedTask)
        // Nothing else may start it before then (it's held back), so it's
        // looked at again once the time has passed.
        scheduleStartCheck(afterSeconds: delayInSeconds)
    }

    /// Whether a run did something a second run would do again: a step on
    /// the screen, a kit command, a file change, or any tool besides those
    /// that only read and the worker's own. Such a run isn't queued again
    /// after a busy service; it fails as before.
    static func runChangedSomething(turnEffectLedger: ElfTurnEffectLedger, screenWorkTriedToAct: Bool) -> Bool {
        let toolsThatMayChangeSomething = turnEffectLedger.namesOfToolsThatMayChangeSomething
            .subtracting(Self.workerToolsThatOnlyTouchTheTask)
        return screenWorkTriedToAct
            || turnEffectLedger.didActOnScreen
            || turnEffectLedger.didRunKitCommand
            || !turnEffectLedger.recordedFileChanges.isEmpty
            || !toolsThatMayChangeSomething.isEmpty
    }

    /// Start checks waiting for a held-back task's time, by identifier.
    private var scheduledStartChecks: [UUID: Task<Void, Never>] = [:]

    /// Looks for tasks that may start once `afterSeconds` have passed.
    private func scheduleStartCheck(afterSeconds delayInSeconds: TimeInterval) {
        let startCheckIdentifier = UUID()
        scheduledStartChecks[startCheckIdentifier] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delayInSeconds) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.scheduledStartChecks[startCheckIdentifier] = nil
            self?.startTasksThatHaveRoom()
        }
    }

    /// Drops the start checks still waiting (as quitting does).
    func cancelScheduledStartChecks() {
        for scheduledStartCheck in scheduledStartChecks.values {
            scheduledStartCheck.cancel()
        }
        scheduledStartChecks.removeAll()
    }

    private func parkForAnswer(_ parkedTask: inout ElfTask, question: String, isAskingForTheScreen: Bool) {
        try? parkedTask.move(to: .needsInput)
        parkedTask.pendingQuestion = question
        parkedTask.isWaitingForTheScreen = isAskingForTheScreen
        try? journal(forTask: parkedTask)?.append(.questionAsked(question: question))
        store(parkedTask)
        onTaskNeedsInput?(parkedTask)
    }

    /// The files a finished task lists, kept only when they're real files in
    /// the elf's own folder (written this run, or already there).
    static func filePathsTheElfReallyHas(_ claimedFilePaths: [String], writtenFilePaths: Set<String>, home: ElfHome) -> [String] {
        var keptFilePaths: [String] = []
        for claimedFilePath in claimedFilePaths {
            guard let homeRelativePath = try? home.homeRelativePathForElfTool(claimedFilePath, access: .read) else { continue }
            let isRealFile = writtenFilePaths.contains(homeRelativePath)
                || ((try? home.resolvedURLInsideHome(homeRelativePath)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
            if isRealFile, !keptFilePaths.contains(homeRelativePath) {
                keptFilePaths.append(homeRelativePath)
            }
        }
        return keptFilePaths
    }

    /// What the worker is told when its run starts (or resumes).
    static func workerUserText(for elfTask: ElfTask, earlierRunEntries: [ElfTaskJournalEntry] = []) -> String {
        // The task itself is in the system prompt (the worker's identity).
        var userTextParts = ["work on your task now."]
        if let scheduledRunNote = elfTask.scheduledRunNote, !scheduledRunNote.isEmpty {
            userTextParts.append(scheduledRunNote)
        }
        let trimmedContext = elfTask.contextFromMain.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedContext.isEmpty {
            userTextParts.append("what the main Elf passed along: " + trimmedContext)
        }
        if !elfTask.progressNotes.isEmpty {
            userTextParts.append("your notes so far (you're picking this up again):\n" + elfTask.progressNotes.map { "- " + $0 }.joined(separator: "\n"))
        }
        if !elfTask.answers.isEmpty {
            userTextParts.append("the user's answers to your questions:\n" + elfTask.answers.map { "- " + $0 }.joined(separator: "\n"))
        }
        if let resumeBrief = ElfTaskResumeBrief.make(from: earlierRunEntries) {
            userTextParts.append(resumeBrief)
        }
        return userTextParts.joined(separator: "\n\n")
    }

    private func finish(_ finishedTask: inout ElfTask, as finalStatus: ElfTaskStatus, failureReason: String?) {
        // A deleted elf's task is just dropped.
        guard !forgottenTaskIdentifiers.contains(finishedTask.id) else { return }
        // A queued task that can't start (its elf or model is gone) runs
        // for no time; anything else must be allowed to end this way.
        if finishedTask.status == .queued {
            try? finishedTask.move(to: .running)
        }
        guard (try? finishedTask.move(to: finalStatus)) != nil else { return }
        finishedTask.failureReason = failureReason
        store(finishedTask)
        onTaskFinished?(finishedTask)
    }

    // MARK: Journal

    /// The task's journal in its elf's folder; nil for a forgotten task or
    /// an elf that's gone. Writes to it use `try?`: a failed journal entry
    /// must never fail or hold up a run.
    private func journal(forTask journaledTask: ElfTask) -> ElfTaskJournal? {
        guard !forgottenTaskIdentifiers.contains(journaledTask.id),
              let taskElf = elfManager.elf(withIdentifier: journaledTask.elfIdentifier) else { return nil }
        return ElfTaskJournal(store: ElfTaskStore(home: taskElf.home), taskIdentifier: journaledTask.id)
    }

    /// The journal's entries for the task's Details (empty when it has none).
    func journalEntries(forTask journaledTask: ElfTask) -> [ElfTaskJournalEntry] {
        journal(forTask: journaledTask)?.entries() ?? []
    }

    /// A file a task lists, found only inside its Elf's folder (nil when the
    /// path leaves it or the Elf is gone).
    func fileURL(forTask elfTask: ElfTask, homeRelativePath: String) -> URL? {
        guard let taskElf = elfManager.elf(withIdentifier: elfTask.elfIdentifier) else { return nil }
        return try? taskElf.home.resolvedURLForElfTool(homeRelativePath, access: .read)
    }

    // MARK: Storage

    /// Saves the task in its elf's folder and updates the published list.
    private func store(_ storedTask: ElfTask) {
        guard !forgottenTaskIdentifiers.contains(storedTask.id) else { return }
        if let index = tasks.firstIndex(where: { $0.id == storedTask.id }) {
            tasks[index] = storedTask
        } else {
            tasks.append(storedTask)
        }
        guard let taskElf = elfManager.elf(withIdentifier: storedTask.elfIdentifier) else { return }
        try? ElfTaskStore(home: taskElf.home).save(storedTask)
    }
}

// MARK: - Worker tools

/// What a worker's own tools record during a run.
@MainActor
final class ElfWorkerSession {
    var progressNotes: [String]
    var pendingQuestion: String?
    /// Why it asked to use the screen (request_screen).
    var pendingScreenRequestReason: String?
    var result: ElfTaskResult?
    var onProgressNoted: (([String]) -> Void)?

    init(progressNotes: [String] = []) {
        self.progressNotes = progressNotes
    }
}

enum ElfWorkerTools {
    static func tools(session: ElfWorkerSession, mayRequestScreen: Bool = true) -> [ElfTool] {
        var workerTools: [ElfTool] = [ReportProgressTool(session: session), AskUserTool(session: session), FinishTaskTool(session: session)]
        if mayRequestScreen {
            workerTools.append(RequestScreenTool(session: session))
        }
        return workerTools
    }
}

private protocol WorkerOnlyTool: ElfTool {}
extension WorkerOnlyTool {
    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool {
        if case .backgroundWorker = role { return true }
        return false
    }
}

private struct ReportProgressTool: WorkerOnlyTool {
    let session: ElfWorkerSession
    let group = ElfToolGroup.worker
    let resultFeedsBackToModel = true
    let definition = LanguageModelToolDefinition(
        name: "report_progress",
        description: "Note how the task is going, in one short line. The user sees it in the task's notes.",
        inputSchema: ["type": "object", "properties": ["note": ["type": "string"]], "required": ["note"]]
    )

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        guard let note = ElfToolArguments(argumentsJSON: argumentsJSON).string("note")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !note.isEmpty else { return .failure("give a short note.") }
        session.progressNotes.append(note)
        session.onProgressNoted?(session.progressNotes)
        return ElfToolOutcome(resultText: "noted.")
    }
}

private struct AskUserTool: WorkerOnlyTool {
    let session: ElfWorkerSession
    let group = ElfToolGroup.worker
    let resultFeedsBackToModel = true
    let definition = LanguageModelToolDefinition(
        name: "ask_user",
        description: "Ask the user one clear question you can't answer yourself. The task waits for the answer, so stop after asking.",
        inputSchema: ["type": "object", "properties": ["question": ["type": "string"]], "required": ["question"]]
    )

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        guard let question = ElfToolArguments(argumentsJSON: argumentsJSON).string("question")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !question.isEmpty else { return .failure("give the question.") }
        session.pendingQuestion = question
        return ElfToolOutcome(resultText: "the user will be asked. stop now; you'll pick this up with their answer.", endsTheRun: true)
    }
}

/// Asks the user to let the elf use their screen for a while (click, type,
/// scroll in their apps). The task waits for the answer; a yes lets the
/// next run hand screen work to the screen agent, with the user watching.
private struct RequestScreenTool: WorkerOnlyTool {
    let session: ElfWorkerSession
    let group = ElfToolGroup.worker
    let resultFeedsBackToModel = true
    let definition = LanguageModelToolDefinition(
        name: ElfTaskScheduler.requestScreenToolName,
        description: "Ask to use the user's screen (click, type and scroll in their apps) for part of the task that can only be done there. Say what for, in a few words (\"export the sheet from Numbers\"). The task waits for the user's answer, so stop after asking.",
        inputSchema: ["type": "object", "properties": ["reason": ["type": "string"]], "required": ["reason"]]
    )

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        guard let reason = ElfToolArguments(argumentsJSON: argumentsJSON).string("reason")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reason.isEmpty else { return .failure("say what you need the screen for.") }
        session.pendingScreenRequestReason = reason
        return ElfToolOutcome(resultText: "the user will be asked. stop now; you'll pick this up with their answer.", endsTheRun: true)
    }
}

private struct FinishTaskTool: WorkerOnlyTool {
    let session: ElfWorkerSession
    let group = ElfToolGroup.worker
    let resultFeedsBackToModel = true
    let definition = LanguageModelToolDefinition(
        name: "finish_task",
        description: "Finish the task: a summary of two or three sentences, to be spoken to the user, and the files you wrote for them.",
        inputSchema: [
            "type": "object",
            "properties": [
                "summary": ["type": "string"],
                "files": ["type": "array", "items": ["type": "string"], "description": "paths under files/ you wrote, if any"],
            ],
            "required": ["summary"],
        ]
    )

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        let argumentsData = Data(argumentsJSON.utf8)
        let parsedArguments = (try? JSONSerialization.jsonObject(with: argumentsData)) as? [String: Any] ?? [:]
        guard let summary = (parsedArguments["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty else {
            return .failure("give a short summary.")
        }
        let filePaths = (parsedArguments["files"] as? [String] ?? []).filter { !$0.isEmpty }
        session.result = ElfTaskResult(summary: summary, filePaths: filePaths)
        return ElfToolOutcome(resultText: "finished.", endsTheRun: true)
    }
}
