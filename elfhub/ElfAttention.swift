//
//  ElfAttention.swift
//  elfhub
//
//  What each Elf has waiting for the user: approval cards its background work
//  parked, questions it asked, and reports that arrived while another Elf was
//  selected. Cards and questions are read from the tasks themselves (so a
//  parked card counts again after a relaunch, and answering it clears it);
//  unread reports are remembered per Elf in UserDefaults (task identifiers
//  only, never a word of the report), kept only while their task and their
//  Elf still exist, and viewing that Elf's stream (by selecting it) clears
//  them. They are this badge's own record: a task's `reportedToUser` (what
//  the Elf's status block has told) is never read or changed here. Only the
//  selected Elf's reports are spoken; the others are counted here and
//  notified instead.
//

import Combine
import Foundation

struct ElfAttentionCounts: Equatable {
    var waitingApprovals: Int = 0
    var waitingQuestions: Int = 0
    var unreadReports: Int = 0

    var total: Int { waitingApprovals + waitingQuestions + unreadReports }
}

@MainActor
final class ElfAttention: ObservableObject {
    /// How a background report reaches the user.
    enum ReportDelivery: Equatable {
        /// Its Elf is the one selected: shown, and spoken as before.
        case toTheSelectedElf
        /// Another Elf is selected: it lands in its own Elf's stream, counts as unread there, is never spoken and is
        /// notified instead.
        case unreadForAnElfNotSelected
    }

    /// Every Elf's counts, for the switcher's badges. Elfs with nothing waiting are left out.
    @Published private(set) var countsByElfIdentifier: [String: ElfAttentionCounts] = [:]

    /// Where unread reports are remembered across launches: each Elf's identifier → its unread reports' task
    /// identifiers.
    nonisolated static let unreadReportsUserDefaultsKey = "elfUnreadReportTaskIdentifiers"

    private var latestTasks: [ElfTask] = []
    private var unreadReportTaskIdentifiersByElfIdentifier: [String: Set<UUID>] = [:] {
        didSet { saveUnreadReports() }
    }
    private(set) var selectedElfIdentifier: String
    private let isOnTheRoster: (String) -> Bool
    /// Nil keeps unread reports in memory only (a view model's own in tests that don't ask for defaults).
    private let userDefaults: UserDefaults?
    private var subscriptions: Set<AnyCancellable> = []

    init(
        tasksPublisher: AnyPublisher<[ElfTask], Never>,
        selectedElfIdentifierPublisher: AnyPublisher<String, Never>,
        initiallySelectedElfIdentifier: String,
        isOnTheRoster: @escaping (String) -> Bool,
        userDefaults: UserDefaults?
    ) {
        self.selectedElfIdentifier = initiallySelectedElfIdentifier
        self.isOnTheRoster = isOnTheRoster
        self.userDefaults = userDefaults
        self.unreadReportTaskIdentifiersByElfIdentifier = Self.readUnreadReports(from: userDefaults)
        tasksPublisher
            .sink { [weak self] tasks in
                self?.latestTasks = tasks
                self?.recount()
            }
            .store(in: &subscriptions)
        selectedElfIdentifierPublisher
            .sink { [weak self] newlySelectedElfIdentifier in
                self?.elfWasSelected(newlySelectedElfIdentifier)
            }
            .store(in: &subscriptions)
    }

    func counts(forElf elfIdentifier: String) -> ElfAttentionCounts {
        countsByElfIdentifier[elfIdentifier] ?? ElfAttentionCounts()
    }

    /// Whether an Elf other than the selected one has a card, a question or a report waiting.
    var anyOtherElfNeedsAttention: Bool {
        countsByElfIdentifier.contains { elfIdentifier, counts in
            elfIdentifier != selectedElfIdentifier && counts.total > 0
        }
    }

    /// A background task reported (done or failed): to the selected Elf as before, or counted as unread for its own.
    /// A question or a parked card isn't a report here: it counts from the task while it waits.
    func recordReport(of reportedTask: ElfTask) -> ReportDelivery {
        guard reportedTask.elfIdentifier != selectedElfIdentifier else { return .toTheSelectedElf }
        if reportedTask.status == .done || reportedTask.status == .failed {
            unreadReportTaskIdentifiersByElfIdentifier[reportedTask.elfIdentifier, default: []].insert(reportedTask.id)
            recount()
        }
        return .unreadForAnElfNotSelected
    }

    /// The user is looking at this Elf's stream: its reports are read.
    func userViewedStream(ofElf viewedElfIdentifier: String) {
        guard unreadReportTaskIdentifiersByElfIdentifier.removeValue(forKey: viewedElfIdentifier) != nil else { return }
        recount()
    }

    /// An Elf was deleted: its badges go with it.
    func elfWasDeleted(withIdentifier deletedElfIdentifier: String) {
        unreadReportTaskIdentifiersByElfIdentifier.removeValue(forKey: deletedElfIdentifier)
        recount()
    }

    private func elfWasSelected(_ newlySelectedElfIdentifier: String) {
        selectedElfIdentifier = newlySelectedElfIdentifier
        userViewedStream(ofElf: newlySelectedElfIdentifier)
        recount()
    }

    private func recount() {
        pruneUnreadReportsToTasksAndElfsThatStillExist()
        let existingTaskIdentifiers = Set(latestTasks.map(\.id))
        var newCountsByElfIdentifier: [String: ElfAttentionCounts] = [:]
        for waitingTask in latestTasks where waitingTask.status == .needsInput {
            if waitingTask.pendingEffectApproval != nil {
                newCountsByElfIdentifier[waitingTask.elfIdentifier, default: ElfAttentionCounts()].waitingApprovals += 1
            } else {
                newCountsByElfIdentifier[waitingTask.elfIdentifier, default: ElfAttentionCounts()].waitingQuestions += 1
            }
        }
        for (elfIdentifier, unreadReportTaskIdentifiers) in unreadReportTaskIdentifiersByElfIdentifier {
            let unreadReportCount = unreadReportTaskIdentifiers.intersection(existingTaskIdentifiers).count
            guard unreadReportCount > 0 else { continue }
            newCountsByElfIdentifier[elfIdentifier, default: ElfAttentionCounts()].unreadReports = unreadReportCount
        }
        let countsOfElfsOnTheRoster = newCountsByElfIdentifier.filter { elfIdentifier, _ in isOnTheRoster(elfIdentifier) }
        if countsOfElfsOnTheRoster != countsByElfIdentifier {
            countsByElfIdentifier = countsOfElfsOnTheRoster
        }
    }

    // MARK: Remembered across launches

    /// Keeps only reports whose task is still on the list and whose Elf is still on the roster. Not before the tasks
    /// have loaded: the scheduler's list starts empty, and every remembered report would look gone.
    private func pruneUnreadReportsToTasksAndElfsThatStillExist() {
        guard !latestTasks.isEmpty else { return }
        let existingTaskIdentifiers = Set(latestTasks.map(\.id))
        var prunedUnreadReports: [String: Set<UUID>] = [:]
        for (elfIdentifier, unreadReportTaskIdentifiers) in unreadReportTaskIdentifiersByElfIdentifier where isOnTheRoster(elfIdentifier) {
            let stillExistingTaskIdentifiers = unreadReportTaskIdentifiers.intersection(existingTaskIdentifiers)
            if !stillExistingTaskIdentifiers.isEmpty {
                prunedUnreadReports[elfIdentifier] = stillExistingTaskIdentifiers
            }
        }
        if prunedUnreadReports != unreadReportTaskIdentifiersByElfIdentifier {
            unreadReportTaskIdentifiersByElfIdentifier = prunedUnreadReports
        }
    }

    private static func readUnreadReports(from userDefaults: UserDefaults?) -> [String: Set<UUID>] {
        guard let storedUnreadReports = userDefaults?.dictionary(forKey: unreadReportsUserDefaultsKey) as? [String: [String]] else {
            return [:]
        }
        var unreadReports: [String: Set<UUID>] = [:]
        for (elfIdentifier, taskIdentifierTexts) in storedUnreadReports {
            let taskIdentifiers = Set(taskIdentifierTexts.compactMap(UUID.init(uuidString:)))
            if !taskIdentifiers.isEmpty {
                unreadReports[elfIdentifier] = taskIdentifiers
            }
        }
        return unreadReports
    }

    private func saveUnreadReports() {
        guard let userDefaults else { return }
        let storedUnreadReports = unreadReportTaskIdentifiersByElfIdentifier
            .filter { !$0.value.isEmpty }
            .mapValues { taskIdentifiers in taskIdentifiers.map(\.uuidString).sorted() }
        if storedUnreadReports.isEmpty {
            userDefaults.removeObject(forKey: Self.unreadReportsUserDefaultsKey)
        } else {
            userDefaults.set(storedUnreadReports, forKey: Self.unreadReportsUserDefaultsKey)
        }
    }
}

/// How a background report reaches the user, decided in one place (CompanionManager.reportBackgroundTask carries it
/// out): the selected Elf's is shown on the pill, notified as before and spoken when the user is idle and spoken
/// reports are on; another Elf's is never spoken nor put on the pill, and is notified with fixed words instead.
struct ElfTaskReportPresentation: Equatable {
    var speaksNow: Bool
    var showsPillLine: Bool
    var notification: ElfNotification?

    /// `selectedElfsDelivery` is asked only for the selected Elf's report.
    static func plan(
        for reportedTask: ElfTask,
        elfName: String,
        attentionDelivery: ElfAttention.ReportDelivery,
        reportMessageIdentifier: UUID?,
        isAppActive: Bool,
        selectedElfsDelivery: () -> ElfTaskReportDelivery
    ) -> ElfTaskReportPresentation {
        switch attentionDelivery {
        case .unreadForAnElfNotSelected:
            return ElfTaskReportPresentation(
                speaksNow: false,
                showsPillLine: false,
                notification: ElfNotificationPolicy.notification(
                    forReportOfAnElfNotSelected: reportedTask, elfName: elfName, reportMessageIdentifier: reportMessageIdentifier
                )
            )
        case .toTheSelectedElf:
            return ElfTaskReportPresentation(
                speaksNow: selectedElfsDelivery() == .speakNow,
                showsPillLine: true,
                notification: ElfNotificationPolicy.notification(forTaskReport: reportedTask, elfName: elfName, isAppActive: isAppActive)
            )
        }
    }
}
