//
//  ElfAttention.swift
//  elfhub
//
//  What each Elf has waiting for the user: approval cards its background work
//  parked, questions it asked, and reports that arrived while another Elf was
//  selected. Cards and questions are read from the tasks themselves (so a
//  parked card counts again after a relaunch, and answering it clears it);
//  unread reports are kept in memory only, and viewing that Elf's stream (by
//  selecting it) clears them. Only the selected Elf's reports are spoken; the
//  others are counted here and notified instead.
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

    private var latestTasks: [ElfTask] = []
    private var unreadReportTaskIdentifiersByElfIdentifier: [String: Set<UUID>] = [:]
    private(set) var selectedElfIdentifier: String
    private let isOnTheRoster: (String) -> Bool
    private var subscriptions: Set<AnyCancellable> = []

    init(
        tasksPublisher: AnyPublisher<[ElfTask], Never>,
        selectedElfIdentifierPublisher: AnyPublisher<String, Never>,
        initiallySelectedElfIdentifier: String,
        isOnTheRoster: @escaping (String) -> Bool
    ) {
        self.selectedElfIdentifier = initiallySelectedElfIdentifier
        self.isOnTheRoster = isOnTheRoster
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
        var newCountsByElfIdentifier: [String: ElfAttentionCounts] = [:]
        for waitingTask in latestTasks where waitingTask.status == .needsInput {
            if waitingTask.pendingEffectApproval != nil {
                newCountsByElfIdentifier[waitingTask.elfIdentifier, default: ElfAttentionCounts()].waitingApprovals += 1
            } else {
                newCountsByElfIdentifier[waitingTask.elfIdentifier, default: ElfAttentionCounts()].waitingQuestions += 1
            }
        }
        for (elfIdentifier, unreadReportTaskIdentifiers) in unreadReportTaskIdentifiersByElfIdentifier where !unreadReportTaskIdentifiers.isEmpty {
            newCountsByElfIdentifier[elfIdentifier, default: ElfAttentionCounts()].unreadReports = unreadReportTaskIdentifiers.count
        }
        let countsOfElfsOnTheRoster = newCountsByElfIdentifier.filter { elfIdentifier, _ in isOnTheRoster(elfIdentifier) }
        if countsOfElfsOnTheRoster != countsByElfIdentifier {
            countsByElfIdentifier = countsOfElfsOnTheRoster
        }
    }
}
