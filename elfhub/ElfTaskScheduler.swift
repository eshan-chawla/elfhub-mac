//
//  ElfTaskScheduler.swift
//  elfhub
//
//  Runs background tasks. A task starts when there's room — three in all,
//  several of them the same elf's if need be — and runs the agent loop as that elf in its
//  background-worker role: its own notes, files and skills, plus the
//  worker's tools (report progress, ask the user, finish), and never the
//  screen itself (pointing, acting) or the main elf's task tools — a run
//  the user let use the screen hands that work to the screen agent and
//  reads its reports. Each run has 25
//  model rounds and 15 minutes, and a task 80,000 output tokens in all (a
//  fresh 80,000 each time the user continues a finished session); out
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
    /// The web and the user's folders, for elfs that may use them, given
    /// the worker's role (the web only goes to a background worker).
    private let outsideToolsForElf: (Elf, ElfPromptRole) -> [ElfTool]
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
    /// Where effects that aren't screen steps are approved and carried out:
    /// a run that needs a yes parks on its card, and the user's answer on
    /// the card carries out exactly the parked request.
    let effectApprovalGate: ElfEffectApprovalGate
    /// Told when a task parks on an approval card, so the user hears of it
    /// while away (the unit-test host gets one that posts nothing).
    private let approvalNotificationPoster: ElfNotificationPosting
    /// Tasks whose card answer is being carried out right now, so a second
    /// click can't carry it out twice.
    private var taskIdentifiersBeingAnsweredOnTheirCard: Set<UUID> = []

    static let noModelForBackgroundWorkReason = "background work needs a language model that can use tools. pick one in Settings › Models."

    /// What a stopped task's session says about how it ended.
    static let stoppedBeforeFinishingText = ElfTask.stoppedBeforeFinishingText

    /// What a task asks after the user stopped it on the screen.
    // Not localized: a task's questions and notes are saved in its record and go back to its model with the answer.
    static let stoppedOnTheScreenQuestion = "You stopped me while I was using your screen. Should I carry on another way, or leave it there?"

    /// `languageModelProviderForWorker` gives the model an elf works with in
    /// the background (one that can use tools), or nil when there's none.
    init(
        elfManager: ElfManager,
        languageModelProviderForWorker: @escaping (Elf) -> LanguageModelProvider?,
        maximumOutputTokensPerTask: Int = ElfTaskScheduler.maximumOutputTokensPerTask,
        outsideToolsForElf: @escaping (Elf, ElfPromptRole) -> [ElfTool] = { _, _ in [] },
        screenAccessForWorker: @escaping (Elf, ElfTask, LanguageModelProvider, Date) async -> ElfWorkerScreenAccessOutcome = { _, _, _, _ in
            .unavailable(reason: "the screen isn't available to background work here.")
        },
        kitsForTurnProvider: @escaping () -> KitsForTurn? = { nil },
        scheduledTaskMayStart: @escaping (ElfTask) -> Bool = { _ in true },
        effectApprovalGate: ElfEffectApprovalGate? = nil,
        approvalNotificationPoster: ElfNotificationPosting? = nil
    ) {
        self.scheduledTaskMayStart = scheduledTaskMayStart
        self.effectApprovalGate = effectApprovalGate ?? ElfEffectApprovalGate()
        self.approvalNotificationPoster = approvalNotificationPoster ?? SilentNotificationPoster()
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
        // An approved effect was being carried out when elfhub quit: it may have
        // happened, so the task asks the user to check — the card is never offered again.
        for var interruptedTask in tasks where interruptedTask.effectBeingCarriedOut != nil {
            let plainWords = interruptedTask.effectBeingCarriedOut?.plainWords ?? ""
            interruptedTask.effectBeingCarriedOut = nil
            interruptedTask.pendingEffectApproval = nil
            interruptedTask.effectsNotCarriedOut.append("It may have happened (elfhub closed while carrying it out): \(plainWords). Check it.")
            if interruptedTask.status == .needsInput {
                interruptedTask.pendingQuestion = Self.interruptedWhileCarryingOutQuestion(plainWords)
                tasksParkedAtLaunch.append(interruptedTask)
            }
            store(interruptedTask)
        }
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
        influencedBy: Set<ElfChangeLogEntry.Influence> = [],
        includesMessages: Bool = false,
        scheduleTemplate: ElfScheduleTemplate? = nil,
        instructionCameFromAShortcut: Bool = false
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
            scheduledRunNote: scheduledRunNote,
            includesMessages: includesMessages,
            scheduleTemplate: scheduleTemplate,
            instructionCameFromAShortcut: instructionCameFromAShortcut
        )
        newTask.usedResources = usedResources
        newTask.influencedBy = influencedBy
        // The instruction keeps the mark of what the handing turn and its chat read.
        newTask.appendSessionMessage(.instruction, text: instruction, influencedBy: influencedBy, at: newTask.createdAt)
        store(newTask)
        startTasksThatHaveRoom()
        return task(withIdentifier: newTask.id) ?? newTask
    }

    /// The user's follow-up to a finished session (done, failed or
    /// cancelled): it goes back in the queue and runs again from its own
    /// memory (ElfTaskSessionMemory), with a fresh output-token allowance.
    /// `followUp` is what to do next, as passed on (by the main Elf, or as
    /// the user typed it); `usersOwnWords` is what the user actually said,
    /// which alone counts as their own words in the next runs. `influencedBy`
    /// is what the passing turn and its chat read, kept as the follow-up's
    /// mark. A chat it came from (`originConversationIdentifier`) gets the
    /// next report; without one the report goes where it went before.
    /// Where the session came from (a chat, a schedule, the main Elf) never
    /// changes, and a schedule's continued run is the user's, so it starts
    /// even when that schedule was paused since; while another run of that
    /// schedule is unfinished, it stays queued until that one has finished
    /// (`waitsForItsSchedulesCurrentRun`). Kit repairs are app-made and
    /// never continued.
    @discardableResult
    func continueTask(
        taskIdentifier: UUID,
        followUp: String,
        contextFromMain: String = "",
        usersOwnWords: String?,
        originConversationIdentifier: UUID? = nil,
        influencedBy: Set<ElfChangeLogEntry.Influence> = [],
        includesMessages: Bool = false
    ) throws -> ElfTask {
        guard var continuedTask = task(withIdentifier: taskIdentifier) else { throw ElfTaskError.unknownTask }
        guard continuedTask.kitRepairCommand == nil else { throw ElfTaskError.kitRepairCannotBeContinued }
        guard continuedTask.scheduleTemplate?.isRecognized != false else { throw ElfTaskError.madeByANewerElfhub }
        let trimmedFollowUp = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFollowUp.isEmpty else { throw ElfTaskError.emptyFollowUp }
        continuedTask.materializeRebuiltSession()
        try continuedTask.moveToQueuedToContinue()
        continuedTask.appendSessionMessage(
            .followUp,
            text: trimmedFollowUp,
            influencedBy: influencedBy,
            usersOwnWords: usersOwnWords?.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        continuedTask.influencedBy.formUnion(influencedBy)
        // What it said last is answered by the run to come.
        continuedTask.result = nil
        continuedTask.failureReason = nil
        continuedTask.pendingQuestion = nil
        continuedTask.isWaitingForTheScreen = false
        continuedTask.screenGrantedAt = nil
        continuedTask.reportedToUser = false
        continuedTask.outputTokensAtLastContinuation = continuedTask.budgetUsage.outputTokens
        continuedTask.resultPageAtRunStart = nil
        continuedTask.resultPageChanges = nil
        continuedTask.notCarriedOutNote = nil
        // A new run: a busy service gets its own one retry again.
        continuedTask.transientFailureRetryCount = 0
        // Ticked again by the user for each continue (the Work tab); any other continue reads no Messages.
        continuedTask.includesMessages = includesMessages
        // New context replaces the old: earlier runs already worked from it, and their words are in the session.
        let trimmedContext = contextFromMain.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedContext.isEmpty {
            continuedTask.contextFromMain = trimmedContext
        }
        if let originConversationIdentifier {
            continuedTask.originConversationIdentifier = originConversationIdentifier
        }
        try? journal(forTask: continuedTask)?.append(.followUpAdded(summary: trimmedFollowUp))
        store(continuedTask)
        startTasksThatHaveRoom()
        return task(withIdentifier: taskIdentifier) ?? continuedTask
    }

    /// Words the user told a running session, waiting for its worker's next
    /// round: as passed on, what the user actually said (when someone else
    /// passed them on), and the mark of what the passing turn read. In memory
    /// only: a run that ends first notes them as not read.
    private struct SteeringWordsWaiting {
        let words: String
        let usersOwnWords: String?
        let influencedBy: Set<ElfChangeLogEntry.Influence>
    }

    private var steeringWordsWaitingByTaskIdentifier: [UUID: [SteeringWordsWaiting]] = [:]

    /// The user's words for a session working now ("Tell it…" on the Work
    /// tab or its page, typed by the user; or tell_task, from the user's own
    /// message). They reach the worker before its next round, added to the
    /// newest message, never to one already sent. They narrow or redirect
    /// only: they never answer its question (that is `answer`), never count
    /// as the words its work or permissions rest on, and change nothing it
    /// may use or any yes it still needs. `usersOwnWords` is what the user
    /// actually said when the main Elf passed `words` on: the worker reads
    /// that, and the session keeps both, as a follow-up does.
    @discardableResult
    func tell(
        taskIdentifier: UUID,
        words: String,
        usersOwnWords: String? = nil,
        influencedBy: Set<ElfChangeLogEntry.Influence> = []
    ) throws -> ElfTask {
        guard let toldTask = task(withIdentifier: taskIdentifier) else { throw ElfTaskError.unknownTask }
        guard toldTask.kitRepairCommand == nil else { throw ElfTaskError.kitRepairCannotBeTold }
        switch toldTask.status {
        case .running: break
        case .needsInput:
            // Waiting on its approval card (or carrying out what was allowed there): only the card answers it.
            if toldTask.pendingEffectApproval != nil || toldTask.effectBeingCarriedOut != nil {
                throw ElfTaskError.waitsForAnApprovalOnItsCard
            }
            throw ElfTaskError.askingSoAnswerInstead
        case .queued: throw ElfTaskError.notStartedSoCannotBeTold
        case .done, .failed, .cancelled: throw ElfTaskError.finishedSoContinueInstead
        }
        let trimmedWords = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWords.isEmpty else { throw ElfTaskError.emptyFollowUp }
        let trimmedUsersOwnWords = usersOwnWords?.trimmingCharacters(in: .whitespacesAndNewlines)
        steeringWordsWaitingByTaskIdentifier[taskIdentifier, default: []].append(SteeringWordsWaiting(
            words: trimmedWords,
            usersOwnWords: trimmedUsersOwnWords?.isEmpty == false ? trimmedUsersOwnWords : nil,
            influencedBy: influencedBy
        ))
        return toldTask
    }

    /// What the user told the session that its worker hasn't read yet.
    func steeringWordsWaiting(forTask taskIdentifier: UUID) -> [String] {
        steeringWordsWaitingByTaskIdentifier[taskIdentifier]?.map(\.words) ?? []
    }

    /// Hands the worker's loop what the user told the session, framed, with
    /// the marks they were passed on with, and keeps each in the session and
    /// its journal as read.
    private func takeSteeringTexts(forTask taskIdentifier: UUID) -> (texts: [String], influencedBy: Set<ElfChangeLogEntry.Influence>) {
        guard let waitingSteeringWords = steeringWordsWaitingByTaskIdentifier.removeValue(forKey: taskIdentifier),
              !waitingSteeringWords.isEmpty else { return ([], []) }
        if var toldTask = task(withIdentifier: taskIdentifier) {
            for steeringWords in waitingSteeringWords {
                toldTask.appendSessionMessage(
                    .told, text: steeringWords.words, influencedBy: steeringWords.influencedBy, usersOwnWords: steeringWords.usersOwnWords
                )
                toldTask.influencedBy.formUnion(steeringWords.influencedBy)
                try? journal(forTask: toldTask)?.append(.told(summary: steeringWords.words))
            }
            store(toldTask)
        }
        // The worker reads what the user said, never only another Elf's wording of it.
        let steeringTexts = waitingSteeringWords.map { Self.steeringText(words: $0.usersOwnWords ?? $0.words, influencedBy: $0.influencedBy) }
        let steeringMarks = waitingSteeringWords.reduce(into: Set<ElfChangeLogEntry.Influence>()) { $0.formUnion($1.influencedBy) }
        return (steeringTexts, steeringMarks)
    }

    /// Words a run never read: noted in its Details, then dropped.
    private func dropUnreadSteeringWords(forTask taskIdentifier: UUID) {
        guard let unreadSteeringWords = steeringWordsWaitingByTaskIdentifier.removeValue(forKey: taskIdentifier),
              let toldTask = task(withIdentifier: taskIdentifier) else { return }
        for steeringWords in unreadSteeringWords {
            try? journal(forTask: toldTask)?.append(.toldButNotRead(summary: steeringWords.words))
        }
    }

    /// How steering words reach the worker: the user's, for what to do
    /// next, and plainly no answer, approval or new permission. Fenced when
    /// passed on after outside content was read.
    nonisolated static func steeringText(words: String, influencedBy: Set<ElfChangeLogEntry.Influence>) -> String {
        let shownWords = influencedBy.isEmpty
            ? "\"\(words)\""
            : UntrustedContentFence.fenced(words, describedAs: "words passed on after outside content was read")
        return "the user told you while you worked: \(shownWords)\nuse it to narrow or change what you do next. it is not an answer to a question, not an approval or a confirmation, and it changes nothing you may use: anything that needed the user's yes still does."
    }

    /// "Continue…" in a task's row in its Elf's Work tab. The user typed
    /// these words into elfhub themselves, so they are both the follow-up
    /// and the user's own words, with no outside mark: nothing the Elf read
    /// stands between the user and the field. The report goes where the
    /// session's reports went before.
    @discardableResult
    func continueTaskFromTheWorkTab(taskIdentifier: UUID, typedFollowUp: String, includesMessages: Bool = false) throws -> ElfTask {
        let trimmedTypedFollowUp = typedFollowUp.trimmingCharacters(in: .whitespacesAndNewlines)
        return try continueTask(
            taskIdentifier: taskIdentifier,
            followUp: trimmedTypedFollowUp,
            usersOwnWords: trimmedTypedFollowUp,
            influencedBy: [],
            // The user's own tick beside the field.
            includesMessages: includesMessages
        )
    }

    /// The outside tools a run gets: Messages only when the user ticked "Include Messages" for this task.
    static func outsideToolsForRun(_ outsideTools: [ElfTool], includesMessages: Bool) -> [ElfTool] {
        guard !includesMessages else { return outsideTools }
        return outsideTools.filter { !ContactsAndMessagesTools.messagesToolNames.contains($0.definition.name) }
    }

    /// More work for a task the same turn handed off that hasn't started yet
    /// (still queued): a follow-up session message with its mark and the
    /// user's own words, read by its first run. Nil when the task has
    /// started, or is gone, and nothing changes.
    func addFollowUpToQueuedTask(
        taskIdentifier: UUID,
        followUp: String,
        usersOwnWords: String?,
        influencedBy: Set<ElfChangeLogEntry.Influence> = []
    ) -> ElfTask? {
        guard var queuedTask = task(withIdentifier: taskIdentifier), queuedTask.status == .queued else { return nil }
        let trimmedFollowUp = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFollowUp.isEmpty else { return nil }
        queuedTask.materializeRebuiltSession()
        // The queue runs by last activity: more work joining a task that
        // waits keeps its place rather than sending it to the back.
        let lastActivityBeforeTheFollowUp = queuedTask.lastActivityAt
        queuedTask.appendSessionMessage(
            .followUp,
            text: trimmedFollowUp,
            influencedBy: influencedBy,
            usersOwnWords: usersOwnWords?.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        queuedTask.lastActivityAt = lastActivityBeforeTheFollowUp
        queuedTask.influencedBy.formUnion(influencedBy)
        try? journal(forTask: queuedTask)?.append(.followUpAdded(summary: trimmedFollowUp))
        store(queuedTask)
        return queuedTask
    }

    /// Removes a finished session and its journal (the user's "Delete…" in
    /// its Elf's Work tab). One still under way or waiting is cancelled first,
    /// and one whose run is still closing (finished, but its run hasn't
    /// returned and may still write to its journal) waits for that.
    func deleteFinishedTask(taskIdentifier: UUID) throws {
        guard let deletedTask = task(withIdentifier: taskIdentifier) else { throw ElfTaskError.unknownTask }
        guard deletedTask.status.isFinished else { throw ElfTaskError.notFinishedSoCannotBeDeleted(deletedTask.status) }
        guard runningTaskHandles[taskIdentifier] == nil else { throw ElfTaskError.stillEndingSoCannotBeDeleted }
        tasks.removeAll { $0.id == taskIdentifier }
        if let taskElf = elfManager.elf(withIdentifier: deletedTask.elfIdentifier) {
            ElfTaskStore(home: taskElf.home).delete(taskIdentifier: taskIdentifier)
        }
    }

    /// The task as the worker's system prompt states it: the instruction,
    /// then the newest follow-up, so a continued run works on what was asked
    /// last (a follow-up passed on after outside content was read is fenced,
    /// as in its session messages).
    nonisolated static func workerTaskInstruction(for elfTask: ElfTask) -> String {
        let instruction = taskInstructionForWorkerPrompt(elfTask)
        guard let latestFollowUp = elfTask.sessionMessages.last(where: { $0.kind == .followUp }) else { return instruction }
        let followUpText = latestFollowUp.influencedBy.isEmpty
            ? latestFollowUp.text
            : UntrustedContentFence.fenced(latestFollowUp.text, describedAs: "words passed on after outside content was read")
        return instruction + "\n\nwhat the user asks now:\n" + followUpText
    }

    /// What counts as the user's own words in a session's run (links in
    /// them may be opened, and they can ask to save a skill): the task as it
    /// was handed over — nothing when it came through a Shortcut, whose text
    /// can come from anywhere — then what the user said with each follow-up,
    /// never a follow-up's passed-on wording.
    nonisolated static func wordsThatCountAsTheUsersOwn(in elfTask: ElfTask) -> String {
        let followUpsInTheUsersWords = elfTask.sessionMessages
            .filter { $0.kind == .followUp }
            .compactMap(\.usersOwnWords)
            .filter { !$0.isEmpty }
        let instructionInTheUsersWords = elfTask.instructionCameFromAShortcut ? [] : [elfTask.instruction]
        return (instructionInTheUsersWords + followUpsInTheUsersWords).joined(separator: "\n\n")
    }

    /// What a task's tools may take as the user's own words
    /// (`wordsThatCountAsTheUsersOwn`): its instruction, or nothing when the
    /// instruction came through a Shortcut (its text can come from anywhere,
    /// so it saves no skill and unlocks no address), and what the user said
    /// with each follow-up.
    nonisolated static func usersOwnWords(of elfTask: ElfTask) -> String {
        wordsThatCountAsTheUsersOwn(in: elfTask)
    }

    /// The hosts a schedule's run may open addresses on: the ones the user
    /// gave the schedule, and the ones the user typed in a follow-up to this
    /// run (its own words, "Continue…" or continue_task's). As a schedule's
    /// edit unlocks only newly typed hosts, a host in the instruction the
    /// model wrote stays locked.
    nonisolated static func addressHostsTheUserGave(forScheduledRunOf elfTask: ElfTask, hostsGivenToTheSchedule: Set<String>) -> Set<String> {
        let followUpsInTheUsersWords = elfTask.sessionMessages.filter { $0.kind == .followUp }.compactMap(\.usersOwnWords)
        return hostsGivenToTheSchedule.union(ElfScheduleTypedAddresses.hosts(in: followUpsInTheUsersWords))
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

    /// Finished tasks to forget: reported ones idle for more than 30 days,
    /// and any beyond an elf's 50 most recently active finished ones. Waiting
    /// or unreported tasks stay. A session ages from its last activity, so
    /// one the user continued last week is as fresh as a new one.
    nonisolated static func finishedTasksToForget(among elfTasks: [ElfTask], now: Date) -> [ElfTask] {
        var tasksToForget: [ElfTask] = []
        let finishedTasksByElf = Dictionary(grouping: elfTasks.filter { $0.status.isFinished }, by: \.elfIdentifier)
        for (_, finishedTasks) in finishedTasksByElf {
            let mostRecentlyActiveFirst = finishedTasks.sorted { $0.lastActivityAt > $1.lastActivityAt }
            for (position, finishedTask) in mostRecentlyActiveFirst.enumerated() {
                // Never one the user hasn't been told about yet.
                guard finishedTask.reportedToUser else { continue }
                let isBeyondTheKeptNumber = position >= finishedTasksKeptPerElf
                let isOld = now.timeIntervalSince(finishedTask.lastActivityAt) > finishedTaskLifetimeInSeconds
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
    /// only by those words, never by the passed-on answer. `influencedBy` is
    /// what the passing turn read, kept as the answer's mark in the session.
    func answer(
        taskIdentifier: UUID,
        answer: String,
        usersOwnWords: String? = nil,
        influencedBy: Set<ElfChangeLogEntry.Influence> = []
    ) throws {
        guard var answeredTask = task(withIdentifier: taskIdentifier) else { throw ElfTaskError.unknownTask }
        answeredTask.materializeRebuiltSession()
        // An approval card is answered only on the card, by the user — never by
        // words passed on here (an Elf's answer_task, or the Work tab's field).
        guard answeredTask.pendingEffectApproval == nil, answeredTask.effectBeingCarriedOut == nil else {
            throw ElfTaskError.waitsForAnApprovalOnItsCard
        }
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
        answeredTask.appendSessionMessage(.answer, text: answer, influencedBy: influencedBy)
        // The run it starts counts what the passing turn and its chat read, as after a follow-up.
        answeredTask.influencedBy.formUnion(influencedBy)
        store(answeredTask)
        startTasksThatHaveRoom()
    }

    /// Stops an approved effect that is being carried out for a task the user
    /// stopped (a command's run, ElfCommandRunner), by its card's request id.
    var stopEffectBeingCarriedOut: ((UUID) -> Void)?

    /// Whether the effect with this card's request id belongs to a task the
    /// user stopped (asked by a command's run just before it starts).
    func isEffectOfAStoppedTask(requestIdentifier: UUID) -> Bool {
        tasks.contains { $0.effectBeingCarriedOut?.requestIdentifier == requestIdentifier && $0.status == .cancelled }
    }

    func cancel(taskIdentifier: UUID) {
        guard var cancelledTask = task(withIdentifier: taskIdentifier), !cancelledTask.status.isFinished else { return }
        if cancelledTask.status == .running, let runningTaskHandle = runningTaskHandles[taskIdentifier] {
            // The run notices, stops, and records it as cancelled.
            taskIdentifiersBeingCancelled.insert(taskIdentifier)
            runningTaskHandle.cancel()
            return
        }
        cancelledTask.materializeRebuiltSession()
        try? cancelledTask.move(to: .cancelled)
        // Stopped while it waited on a card: the effect is dropped, never run.
        cancelledTask.pendingEffectApproval = nil
        var stoppedText = Self.stoppedBeforeFinishingText
        // Stopped while its approved effect was being carried out: it can't be
        // called back, so the report says it may have happened (and, once the
        // performer is done, what came of it).
        if let effectBeingCarriedOut = cancelledTask.effectBeingCarriedOut {
            stopEffectBeingCarriedOut?(effectBeingCarriedOut.requestIdentifier)
            let mayHaveHappenedText = Self.stoppedWhileCarryingOutText(effectBeingCarriedOut.plainWords)
            stoppedText += " " + mayHaveHappenedText
            cancelledTask.failureReason = mayHaveHappenedText
        }
        cancelledTask.appendSessionMessage(.couldNotFinish, text: stoppedText, influencedBy: cancelledTask.influencedBy)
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

    /// Which queued tasks may start now: in the order they joined the queue
    /// (their last activity: made, answered or continued), and no more than
    /// `maximumConcurrentTasks` running in all — so a continued old session
    /// doesn't jump ahead of work queued before it. Several may be the same
    /// elf's (two background copies of the main elf, or a scheduled run
    /// beside a chat task): each task is its own session with its own run,
    /// and a task never runs twice at once. A task queued again after a busy
    /// service waits for its `notBefore`.
    nonisolated static func tasksToStart(queuedTasks: [ElfTask], runningTasks: [ElfTask], maximumConcurrentTasks: Int, now: Date = Date()) -> [ElfTask] {
        let roomForMoreTasks = max(0, maximumConcurrentTasks - runningTasks.count)
        let oldestQueuedTasksFirst = queuedTasks.filter { queuedTask in
            // Queued again after a busy service: not before its time.
            guard let notBefore = queuedTask.notBefore else { return true }
            return notBefore <= now
        }.sorted {
            ($0.lastActivityAt, $0.createdAt) < ($1.lastActivityAt, $1.createdAt)
        }
        return Array(oldestQueuedTasksFirst.prefix(roomForMoreTasks))
    }

    /// A queued run of a schedule waits while another run of that schedule
    /// is running or waiting on the user, or queued and newer (the
    /// schedule's current run goes first): a continued run then starts once
    /// the other has finished.
    nonisolated static func waitsForItsSchedulesCurrentRun(_ queuedTask: ElfTask, among allTasks: [ElfTask]) -> Bool {
        guard queuedTask.status == .queued, let scheduleIdentifier = queuedTask.scheduleIdentifier else { return false }
        return allTasks.contains { otherTask in
            guard otherTask.id != queuedTask.id, otherTask.scheduleIdentifier == scheduleIdentifier else { return false }
            switch otherTask.status {
            case .running, .needsInput: return true
            case .queued: return (otherTask.createdAt, otherTask.id.uuidString) > (queuedTask.createdAt, queuedTask.id.uuidString)
            case .done, .failed, .cancelled: return false
            }
        }
    }

    /// The task is queued behind another run of its schedule ("waiting for
    /// this schedule's current run to finish").
    func isWaitingForItsSchedulesCurrentRun(_ elfTask: ElfTask) -> Bool {
        Self.waitsForItsSchedulesCurrentRun(task(withIdentifier: elfTask.id) ?? elfTask, among: tasks)
    }

    static let waitingForTheSchedulesCurrentRunText = "waiting for this schedule's current run to finish"

    /// The one task an Elf's roster row shows, now that an Elf may have
    /// several: one waiting on the user's answer first (the newest such),
    /// else its newest unfinished task.
    nonisolated static func taskToShowOnTheRoster(forElfIdentifier elfIdentifier: String, among allTasks: [ElfTask]) -> ElfTask? {
        let unfinishedTasksOfTheElf = allTasks.filter { $0.elfIdentifier == elfIdentifier && !$0.status.isFinished }
        return unfinishedTasksOfTheElf.last { $0.status == .needsInput } ?? unfinishedTasksOfTheElf.last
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
            // One run of a schedule at a time, so two never edit its page or diff it against each other.
            queuedTasks: tasks.filter { $0.status == .queued && !Self.waitsForItsSchedulesCurrentRun($0, among: tasks) },
            runningTasks: tasks.filter { $0.status == .running },
            maximumConcurrentTasks: Self.maximumConcurrentTasks
        )
        for var startingTask in startableTasks {
            // Before the run changes its result, question or status.
            startingTask.materializeRebuiltSession()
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
    /// The Elf's web and folder tools for one run, without the web for a kit
    /// repair: its instruction carries the command's code, which counts as the
    /// user's own words (so addresses in it would open), and it reaches its
    /// kit's pages through the kit tools. With no web tool there is no model's
    /// own search either (`ElfToolRegistry`).
    static func outsideToolsForRun(of elfTask: ElfTask, elfsOutsideTools: [ElfTool]) -> [ElfTool] {
        guard elfTask.kitRepairCommand != nil else { return elfsOutsideTools }
        return elfsOutsideTools.filter { $0.group != .web }
    }

    /// What a Morning brief's run is offered on top of the reading tools it
    /// keeps (`ElfMorningBrief.toolsForRun`): the open tasks, and whether its
    /// schedule allows the web.
    struct MorningBriefRunTools {
        let openTasksTool: ElfTool
        let allowsWeb: Bool
    }

    /// `offersResultPage` is false for a kit repair, which reports by a short
    /// title and never shows a command's code (`UpdateResultPageTool`). A
    /// Morning brief's run (`morningBriefRunTools`) keeps only the tools that
    /// read, and its page.
    static func workerToolRegistry(
        session: ElfWorkerSession,
        outsideTools: [ElfTool] = [],
        mayRequestScreen: Bool = true,
        offersResultPage: Bool = true,
        morningBriefRunTools: MorningBriefRunTools? = nil
    ) -> ElfToolRegistry {
        let resultPageTools: [ElfTool] = offersResultPage ? [UpdateResultPageTool()] : []
        let workerTools = ElfFileTools.allTools + ElfWorkerTools.tools(session: session, mayRequestScreen: mayRequestScreen) + resultPageTools + outsideTools
        guard let morningBriefRunTools else { return ElfToolRegistry(tools: workerTools) }
        return ElfToolRegistry(tools: ElfMorningBrief.toolsForRun(
            workerTools + [morningBriefRunTools.openTasksTool], allowsWeb: morningBriefRunTools.allowsWeb
        ))
    }

    /// What a worker is told about its page on each run: the sections it
    /// already has and the ids of their plan steps and checklist items (all
    /// its own, letters and digits only), so a continued session replaces and
    /// ticks rather than starting over.
    nonisolated static func resultPageNote(for page: ElfResultPage?, belongsToSchedule: Bool) -> String {
        guard belongsToSchedule else { return resultPageNote(for: page) }
        let namedSections = page?.sections.filter { !$0.identifier.isEmpty } ?? []
        guard !namedSections.isEmpty else {
            return "your schedule's page is empty. start it with update_result_page: the answer in sections with short ids. every run of this schedule updates the same page in place."
        }
        return "your schedule's page has these sections from earlier runs: \(sectionDescriptions(of: namedSections)). update it in place with update_result_page (replace what changed, remove what's out of date, add what's new) rather than starting over; the user is told only what changed on it."
    }

    private nonisolated static func sectionDescriptions(of namedSections: [ElfResultPageSection]) -> String {
        namedSections.map { section in
            let itemIdentifiers = ElfResultPageEditor.itemIdentifiers(inSectionMarkdown: section.markdown)
            return itemIdentifiers.isEmpty ? section.identifier : "\(section.identifier) (items: \(itemIdentifiers.joined(separator: ", ")))"
        }.joined(separator: ", ")
    }

    nonisolated static func resultPageNote(for page: ElfResultPage?) -> String {
        let namedSections = page?.sections.filter { !$0.identifier.isEmpty } ?? []
        guard !namedSections.isEmpty else {
            return "your result page is empty. start it with update_result_page: a plan card whose steps have ids, then the answer as you find it."
        }
        return "your result page has these sections: \(sectionDescriptions(of: namedSections)). update them with update_result_page (replace, tick) rather than starting over."
    }

    /// Added to a worker's last allowed round (to that round's newest
    /// message only, which no round follows, so nothing sent before changes).
    static let lastRoundInstructionForWorkers = "this is your last round: call finish_task, or report_progress with what's done and what's left."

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
        // A run of a newer elfhub's template (left queued, or answered) has limits this build doesn't know.
        guard runningTask.scheduleTemplate?.isRecognized != false else {
            taskIdentifiersBeingCancelled.remove(taskIdentifier)
            finish(&runningTask, as: .failed, failureReason: ElfScheduleTemplate.madeByANewerElfhubReason)
            return
        }
        guard let languageModelProvider = languageModelProviderForWorker(workingElf) else {
            taskIdentifiersBeingCancelled.remove(taskIdentifier)
            finish(&runningTask, as: .failed, failureReason: Self.noModelForBackgroundWorkReason)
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
        let taskInstruction = Self.workerTaskInstruction(for: runningTask)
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
        // A Morning brief reads and writes only its page: it never uses the screen.
        let runsAsMorningBrief = runningTask.scheduleTemplate == .morningBrief
        if let screenGrantedAt = runningTask.screenGrantedAt {
            runningTask.screenGrantedAt = nil
            store(runningTask)
            if runsAsMorningBrief {
                screenUnavailableReason = "a morning brief doesn't use the screen."
            } else if Self.isScreenGrantStillValid(grantedAt: screenGrantedAt, now: Date()) {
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
        // A schedule's instruction was written by the model: its run opens
        // only addresses on the hosts the user gave when it was made, or
        // typed in a follow-up to this run.
        let scheduledRunAddressHosts: Set<String>? = runningTask.scheduleIdentifier.map {
            Self.addressHostsTheUserGave(
                forScheduledRunOf: runningTask,
                hostsGivenToTheSchedule: ElfScheduleStore(home: workingElf.home).allowedAddressHosts(ofScheduleIdentifier: $0)
            )
        }
        // With the screen, the worker hands screen work to the screen agent
        // and reads its reports.
        let workerToolRegistry = Self.workerToolRegistry(
            session: workerSession,
            outsideTools: Self.outsideToolsForRun(
                of: runningTask,
                elfsOutsideTools: Self.outsideToolsForRun(
                    outsideToolsForElf(workingElf, .backgroundWorker(taskInstruction: taskInstruction)),
                    includesMessages: runningTask.includesMessages
                )
            )
                + CompanionTurnPipeline.handToScreenAgentTools(
                    screenWork: screenAccess?.screenWork, kitsForTurn: kitsForTurn, offer: kitToolOffer, reportKitActivity: nil
                )
                // A background task keeps no reply to show kit runs under.
                + CompanionTurnPipeline.kitTools(kitsForTurn: kitsForTurn, offer: kitToolOffer, screenWork: screenAccess?.screenWork, reportKitActivity: nil),
            // A repair reaches pages through its kit tools, which bring the
            // browser forward themselves: it never asks for the screen.
            mayRequestScreen: screenAccess == nil && runningTask.kitRepairCommand == nil,
            offersResultPage: runningTask.kitRepairCommand == nil,
            // The web only when its schedule allows it: an address the user typed into it, or into a follow-up.
            morningBriefRunTools: runsAsMorningBrief
                ? MorningBriefRunTools(
                    openTasksTool: ElfMorningBrief.OpenTasksTool(elfManager: elfManager, scheduler: self),
                    allowsWeb: !(scheduledRunAddressHosts ?? []).isEmpty
                )
                : nil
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
            // The task and what the user said with each follow-up, never a passed-on wording.
            userUtterance: Self.wordsThatCountAsTheUsersOwn(in: runningTask),
            addressHostsTheUserGave: scheduledRunAddressHosts,
            // What earlier runs of this task read and used still counts.
            influencedBy: runningTask.influencedBy,
            turnEffectLedger: turnEffectLedger
        )
        toolContext.usedResources = runningTask.usedResources
        toolContext.isKitRepairRun = runningTask.kitRepairCommand != nil
        // A scheduled run edits its schedule's page, shared by all its runs.
        let resultPagePath = ElfHome.resultPagePath(for: runningTask)
        toolContext.resultPagePath = resultPagePath
        // A hand-over marks the run screen-influenced once a report comes
        // back: what the screen agent read can steer what it writes after.
        // Whatever happens, the next run (and the hub) know what this one used.
        defer {
            dropUnreadSteeringWords(forTask: taskIdentifier)
            // The local connector commands this run started stop with it (Stop included).
            toolContext.connectorLocalRun.stopSoon()
            if var endedTask = task(withIdentifier: taskIdentifier) {
                endedTask.usedResources.formUnion(toolContext.usedResources)
                endedTask.influencedBy.formUnion(toolContext.influencedBy)
                store(endedTask)
            }
            if !turnEffectLedger.recordedFileChanges.isEmpty {
                try? ElfChangeLog(home: workingElf.home).prune(now: Date())
            }
        }
        // The chat it came from, its own conversation with the user (text only) and where things stand.
        let sessionMemory = ElfTaskSessionMemory.make(task: runningTask, earlierRunEntries: earlierRunEntries)
        var workerUserText = sessionMemory.userText
        if runningTask.kitRepairCommand == nil {
            let pageAsTheRunBegins = workingElf.home.readResultPage(atPath: resultPagePath)
            // A scheduled run's report says only what changed on its schedule's page from here.
            if runningTask.scheduleIdentifier != nil, runningTask.resultPageAtRunStart == nil {
                runningTask.resultPageAtRunStart = (pageAsTheRunBegins ?? ElfResultPage(sections: [])).sectionFingerprints
                store(runningTask)
            }
            workerUserText += "\n\n" + Self.resultPageNote(for: pageAsTheRunBegins, belongsToSchedule: runningTask.scheduleIdentifier != nil)
        }
        if screenAccess != nil {
            workerUserText += "\n\n" + Self.screenGrantedNote
        } else if let screenUnavailableReason {
            workerUserText += "\n\nthe user said you may use their screen, but it can't be used right now: \(screenUnavailableReason) carry on another way, or finish and say what's left."
        }
        var initialRequest = LanguageModelRequest(
            systemPrompt: systemPrompt,
            history: sessionMemory.history,
            userText: workerUserText,
            images: [],
            tools: workerToolRegistry.toolDefinitions(
                for: .backgroundWorker(taskInstruction: taskInstruction),
                configuration: workingElf.configuration
            )
        )
        initialRequest.usageCategory = .backgroundTask
        // A continued session counts from its last continue (a fresh allowance).
        let remainingOutputTokens = max(0, maximumOutputTokensPerTask - runningTask.outputTokensSinceLastContinuation)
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
                // So a run that uses every round still leaves where things stand for the next one.
                lastRoundInstruction: Self.lastRoundInstructionForWorkers,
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
                },
                // What the user told the session while it worked, read before the next round.
                // Words passed on after outside content mark what the run writes from then on, as reading it would.
                takeSteeringTexts: { [weak self] in
                    guard let takenSteering = self?.takeSteeringTexts(forTask: taskIdentifier) else { return [] }
                    toolContext.influencedBy.formUnion(takenSteering.influencedBy)
                    return takenSteering.texts
                }
            )
            runningTask = task(withIdentifier: taskIdentifier) ?? runningTask
            runningTask.progressNotes = workerSession.progressNotes
            // What this run read marks what the Elf says as it ends (the defer above keeps it too).
            runningTask.influencedBy.formUnion(toolContext.influencedBy)
            // Stop pressed while the last round's tools ran: it's stopped.
            if taskIdentifiersBeingCancelled.remove(taskIdentifier) != nil {
                runEndReason = .stopped
                finish(&runningTask, as: .cancelled, failureReason: nil)
                return
            }
            // An effect waiting on the user's card comes first: a worker that
            // also called finish_task in that round hasn't done it yet.
            if let parkedEffectApproval = toolContext.parkedEffectApproval {
                runEndReason = .askedAQuestion
                parkOnApprovalCard(&runningTask, request: parkedEffectApproval)
                return
            }
            if let pendingQuestion = workerSession.pendingQuestion {
                runEndReason = .askedAQuestion
                parkForAnswer(&runningTask, question: pendingQuestion, isAskingForTheScreen: false)
                return
            }
            if let screenRequestReason = workerSession.pendingScreenRequestReason {
                runEndReason = .askedAQuestion
                parkForAnswer(
                    &runningTask,
                    question: Self.screenRequestQuestion(
                        elfName: workingElf.configuration.identity.name, reason: screenRequestReason, for: runningTask
                    ),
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
            runningTask.influencedBy.formUnion(toolContext.influencedBy)
            if taskIdentifiersBeingCancelled.remove(taskIdentifier) != nil {
                runEndReason = .stopped
                finish(&runningTask, as: .cancelled, failureReason: nil)
            } else if let parkedEffectApproval = toolContext.parkedEffectApproval, !(error is CancellationError) {
                // A later call in the parking round failed the run: the effect
                // still waits for the user rather than being dropped.
                runEndReason = .askedAQuestion
                parkOnApprovalCard(&runningTask, request: parkedEffectApproval)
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

    /// What a task stopped while its approved effect was being carried out says.
    static func stoppedWhileCarryingOutText(_ plainWords: String) -> String {
        "It was stopped while carrying out what you allowed (\(plainWords)), so that may have happened. Check it."
    }

    /// What a task asks after elfhub closed while its approved effect was being carried out.
    static func interruptedWhileCarryingOutQuestion(_ plainWords: String) -> String {
        "elfhub closed while carrying out what you allowed (\(plainWords)), so it may have happened. Check it, then answer to let the task go on."
    }

    /// What a task parked on an approval card says it waits for.
    static func questionForApprovalCard(_ request: ElfEffectApprovalRequest) -> String {
        "Needs your OK on its card: \(request.plainWords). Allow it or not there."
    }

    /// Parks the task on the effect's card and tells the user, here and in
    /// a notification. It waits — with no time limit — until the user
    /// answers on the card or stops the task.
    private func parkOnApprovalCard(_ parkedTask: inout ElfTask, request: ElfEffectApprovalRequest) {
        parkedTask.pendingEffectApproval = request
        parkForAnswer(&parkedTask, question: Self.questionForApprovalCard(request), isAskingForTheScreen: false)
        let elfName = elfManager.elf(withIdentifier: parkedTask.elfIdentifier)?.configuration.identity.name ?? request.elfName
        let approvalNotification = ElfNotificationPolicy.notification(forApprovalCardOf: parkedTask, request: request, elfName: elfName)
        let approvalNotificationPoster = approvalNotificationPoster
        Task { _ = await approvalNotificationPoster.post(approvalNotification) }
    }

    /// The user's answer on a parked task's card (a click, a key or typed
    /// text — nothing an Elf passes on reaches this). Allowed: the parked
    /// request is carried out exactly as shown, with its action-log entry,
    /// and the task goes on knowing the result. Not allowed: nothing runs,
    /// the task goes on told so, and its next report says it wasn't done.
    func answerEffectApproval(
        taskIdentifier: UUID,
        requestIdentifier: UUID,
        answer: ElfEffectApprovalAnswer,
        source: ElfEffectApprovalAnswerSource
    ) async throws {
        guard let waitingTask = task(withIdentifier: taskIdentifier) else { throw ElfTaskError.unknownTask }
        guard waitingTask.status == .needsInput,
              let parkedRequest = waitingTask.pendingEffectApproval,
              parkedRequest.id == requestIdentifier,
              !taskIdentifiersBeingAnsweredOnTheirCard.contains(taskIdentifier) else {
            throw ElfTaskError.notWaitingOnThatApprovalCard
        }
        taskIdentifiersBeingAnsweredOnTheirCard.insert(taskIdentifier)
        defer { taskIdentifiersBeingAnsweredOnTheirCard.remove(taskIdentifier) }

        var answerText: String
        var answerInfluence: Set<ElfChangeLogEntry.Influence> = []
        var effectNotCarriedOutNote: String?
        if answer.allows, let workingElf = elfManager.elf(withIdentifier: waitingTask.elfIdentifier) {
            // Saved before the performer is awaited: the card is gone for good, and a
            // relaunch or a stop meanwhile knows the effect may have happened.
            var taskBeingCarriedOut = waitingTask
            taskBeingCarriedOut.pendingEffectApproval = nil
            taskBeingCarriedOut.pendingQuestion = nil
            taskBeingCarriedOut.effectBeingCarriedOut = ElfEffectBeingCarriedOut(
                requestIdentifier: parkedRequest.id,
                plainWords: parkedRequest.plainWords,
                startedAt: Date()
            )
            store(taskBeingCarriedOut)

            let performanceResult = await effectApprovalGate.carryOutApprovedEffect(parkedRequest, elf: workingElf, answer: answer, source: source)
            answerInfluence = performanceResult.influencedBy
            if performanceResult.happened {
                answerText = "the user allowed it on the card (\(parkedRequest.plainWords)), and it's done: \(performanceResult.resultText)"
            } else if performanceResult.mayHaveHappened {
                answerText = "the user allowed it on the card (\(parkedRequest.plainWords)), and it may have happened — check before trying again: \(performanceResult.resultText)"
                effectNotCarriedOutNote = "May have happened: \(parkedRequest.plainWords). Check it."
            } else {
                answerText = "the user allowed it on the card (\(parkedRequest.plainWords)), but it couldn't be done: \(performanceResult.resultText)"
                effectNotCarriedOutNote = "Couldn't do: \(parkedRequest.plainWords) (\(performanceResult.resultText))"
            }
            guard var carriedOutTask = task(withIdentifier: taskIdentifier) else { return }
            carriedOutTask.effectBeingCarriedOut = nil
            if carriedOutTask.status == .cancelled {
                // Stopped meanwhile: it stays stopped, and says what came of the effect.
                let outcomeText: String
                if performanceResult.happened {
                    outcomeText = "\(parkedRequest.plainWords) was done after you stopped the task."
                } else if performanceResult.mayHaveHappened {
                    outcomeText = "\(parkedRequest.plainWords) may have happened after you stopped the task. Check it."
                } else {
                    outcomeText = "\(parkedRequest.plainWords) wasn't done (\(performanceResult.resultText))."
                }
                carriedOutTask.failureReason = outcomeText
                carriedOutTask.appendSessionMessage(.couldNotFinish, text: outcomeText, influencedBy: carriedOutTask.influencedBy)
                store(carriedOutTask)
                return
            }
            store(carriedOutTask)
        } else if answer.allows {
            answerText = "the user allowed it, but this Elf is gone, so it wasn't done."
            effectNotCarriedOutNote = "Not done: \(parkedRequest.plainWords)."
        } else {
            answerText = "the user didn't allow it on the card (\(parkedRequest.plainWords)), so it wasn't done. don't try it another way; carry on without it, and say in your summary that it wasn't done."
            effectNotCarriedOutNote = "Not done, as you chose: \(parkedRequest.plainWords)."
        }

        // Read again: the task may have changed while the effect was carried out.
        guard var answeredTask = task(withIdentifier: taskIdentifier), answeredTask.status == .needsInput else { return }
        answeredTask.pendingEffectApproval = nil
        answeredTask.pendingQuestion = nil
        answeredTask.isWaitingForTheScreen = false
        if let effectNotCarriedOutNote {
            answeredTask.effectsNotCarriedOut.append(effectNotCarriedOutNote)
        }
        answeredTask.answers.append(answerText)
        answeredTask.influencedBy.formUnion(answerInfluence)
        // What came back from outside is marked, so it's fenced for the next run.
        answeredTask.appendSessionMessage(.answer, text: answerText, influencedBy: answerInfluence)
        try answeredTask.move(to: .queued)
        try? journal(forTask: answeredTask)?.append(.answerReceived)
        store(answeredTask)
        startTasksThatHaveRoom()
    }

    private func parkForAnswer(_ parkedTask: inout ElfTask, question: String, isAskingForTheScreen: Bool) {
        try? parkedTask.move(to: .needsInput)
        parkedTask.pendingQuestion = question
        parkedTask.isWaitingForTheScreen = isAskingForTheScreen
        parkedTask.appendSessionMessage(.question, text: question, influencedBy: parkedTask.influencedBy)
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

    /// The task as the worker's prompt states it: a Shortcut's text says
    /// where it came from, so the worker doesn't take it as the user's words.
    nonisolated static func taskInstructionForWorkerPrompt(_ elfTask: ElfTask) -> String {
        elfTask.instructionCameFromAShortcut
            ? "(from a Shortcut; text the user didn't type here, not their own words) " + elfTask.instruction
            : elfTask.instruction
    }

    /// What the user is asked when a worker calls request_screen; a
    /// Shortcut's task says so, so the user's yes is informed.
    static func screenRequestQuestion(elfName: String, reason screenRequestReason: String, for elfTask: ElfTask) -> String {
        let shortcutNote = elfTask.instructionCameFromAShortcut ? " (for a task from a Shortcut)" : ""
        return "\(elfName) needs your screen for a moment\(shortcutNote), to \(screenRequestReason). Okay to go ahead?"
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
        finishedTask.notCarriedOutNote = nil
        // Effects that didn't happen are said in the report, whatever the Elf wrote.
        if !finishedTask.effectsNotCarriedOut.isEmpty {
            let notCarriedOutText = finishedTask.effectsNotCarriedOut.joined(separator: " ")
            // Kept on its own too: a scheduled run's report is its page's changes, not the summary.
            finishedTask.notCarriedOutNote = notCarriedOutText
            if finalStatus == .done, var finishedResult = finishedTask.result {
                finishedResult.summary += " " + notCarriedOutText
                finishedTask.result = finishedResult
            } else if finalStatus == .failed {
                finishedTask.failureReason = [failureReason, notCarriedOutText].compactMap { $0 }.joined(separator: " ")
            }
            finishedTask.effectsNotCarriedOut = []
        }
        finishedTask.resultPageChanges = nil
        // A page whose schedule was deleted mid-run is gone, not emptied: the report is then the run's summary.
        let resultPagePath = ElfHome.resultPagePath(for: finishedTask)
        if finalStatus == .done, let pageAtRunStart = finishedTask.resultPageAtRunStart, !pageAtRunStart.isEmpty,
           let home = home(forTask: finishedTask), home.resultPageOwnerExists(pagePath: resultPagePath) {
            let pageNow = home.readResultPage(atPath: resultPagePath) ?? ElfResultPage(sections: [])
            finishedTask.resultPageChanges = ElfResultPageChanges.between(earlier: pageAtRunStart, later: pageNow)
        }
        if finalStatus == .done, let finishedResult = finishedTask.result {
            finishedTask.appendSessionMessage(.result, text: finishedResult.summary, influencedBy: finishedTask.influencedBy)
        } else {
            finishedTask.appendSessionMessage(
                .couldNotFinish,
                text: failureReason ?? Self.stoppedBeforeFinishingText,
                influencedBy: finishedTask.influencedBy
            )
        }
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

    /// The folder of the Elf doing the task (its result page is there); nil
    /// when the Elf is gone.
    func home(forTask elfTask: ElfTask) -> ElfHome? {
        elfManager.elf(withIdentifier: elfTask.elfIdentifier)?.home
    }

    /// The name of the Elf doing the task, for "Told <Elf>: …"; nil when the Elf is gone.
    func elfName(forTask elfTask: ElfTask) -> String? {
        elfManager.elf(withIdentifier: elfTask.elfIdentifier)?.configuration.identity.name
    }

    /// The folder of an Elf by id (a schedule's page is there); nil when the Elf is gone.
    func home(forElfIdentifier elfIdentifier: String) -> ElfHome? {
        elfManager.elf(withIdentifier: elfIdentifier)?.home
    }

    /// A file a task lists, found only inside its Elf's folder (nil when the
    /// path leaves it or the Elf is gone).
    func fileURL(forTask elfTask: ElfTask, homeRelativePath: String) -> URL? {
        guard let taskElf = elfManager.elf(withIdentifier: elfTask.elfIdentifier) else { return nil }
        return try? taskElf.home.resolvedURLForElfTool(homeRelativePath, access: .read)
    }

    /// Messages was switched off: no task keeps an "Include Messages" tick, so turning it
    /// back on later doesn't quietly bring back a run's access to it.
    func clearIncludeMessagesTicks() {
        for tickedTask in tasks where tickedTask.includesMessages {
            var clearedTask = tickedTask
            clearedTask.includesMessages = false
            store(clearedTask)
        }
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
