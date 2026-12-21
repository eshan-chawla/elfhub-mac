//
//  SelectedElfStore.swift
//  elfhub
//
//  Which Elf the user is talking to: the one place that says so. Every way of
//  reaching an Elf — typing, push-to-talk, hands-free, the menu bar panel,
//  Services and a Shortcut with no Elf picked — answers with this Elf, and the
//  chat shows its stream. Only the user changes it, by hand: names said or typed
//  never pick an Elf. Switching waits while a turn or screen work runs, so a
//  reply never lands in a stream that is no longer on screen. Remembered across
//  launches; when the remembered Elf is gone, the main Elf is selected.
//

import Combine
import Foundation

@MainActor
final class SelectedElfStore: ObservableObject {
    /// Why a switch didn't happen.
    enum SelectionRefusal: Equatable {
        /// A turn or screen work is running; the switch waits until it ends (or Esc).
        case workIsRunning
        /// No Elf on the roster has that identifier.
        case noSuchElf

        /// Why the switch didn't happen, in the user's words, for the line or tooltip beside what refused it.
        var explanation: String {
            switch self {
            case .workIsRunning:
                return String(
                    localized: "You can switch Elfs once the reply or screen work ends (or press Esc).",
                    comment: "Shown when switching Elfs is refused because a reply or screen work is running."
                )
            case .noSuchElf:
                return String(localized: "That Elf no longer exists.", comment: "Shown when switching to an Elf that was deleted.")
            }
        }
    }

    nonisolated static let userDefaultsKey = "selectedElfIdentifier"

    @Published private(set) var selectedElfIdentifier: String

    /// Where the selection is remembered across launches; nil keeps it in memory only (a view model of its own in
    /// tests, which must never touch the app's defaults).
    private let userDefaults: UserDefaults?
    /// Whether an Elf with this identifier is on the roster now.
    private let elfExists: (String) -> Bool
    /// Whether a turn or screen work is running now, when a switch is refused. Set by whoever knows (CompanionManager
    /// for the app's selection, the view model for one of its own).
    var isWorkRunning: () -> Bool

    init(
        userDefaults: UserDefaults?,
        elfExists: @escaping (String) -> Bool,
        isWorkRunning: @escaping () -> Bool = { false }
    ) {
        self.userDefaults = userDefaults
        self.elfExists = elfExists
        self.isWorkRunning = isWorkRunning
        let rememberedElfIdentifier = userDefaults?.string(forKey: Self.userDefaultsKey)
        if let rememberedElfIdentifier, rememberedElfIdentifier == ElfManager.mainElfIdentifier || elfExists(rememberedElfIdentifier) {
            selectedElfIdentifier = rememberedElfIdentifier
        } else {
            selectedElfIdentifier = ElfManager.mainElfIdentifier
        }
    }

    /// A selection kept only in memory, where every identifier counts as an Elf (a view model made without the app's
    /// selection: tests and previews).
    static func keptInMemory() -> SelectedElfStore {
        SelectedElfStore(userDefaults: nil, elfExists: { _ in true })
    }

    /// Whether this Elf is on the roster (the main Elf always is): a report, card or Shortcut run for an Elf that isn't
    /// has no stream to go to.
    func isOnTheRoster(_ elfIdentifier: String) -> Bool {
        elfIdentifier == ElfManager.mainElfIdentifier || elfExists(elfIdentifier)
    }

    /// The user picked an Elf. Refused while a turn or screen work runs (unless it is already the selected one), and
    /// for an Elf that isn't on the roster.
    @discardableResult
    func select(_ elfIdentifier: String) -> SelectionRefusal? {
        guard elfIdentifier != selectedElfIdentifier else { return nil }
        guard isOnTheRoster(elfIdentifier) else { return .noSuchElf }
        guard !isWorkRunning() else { return .workIsRunning }
        setSelection(elfIdentifier)
        return nil
    }

    /// The roster changed: when the selected Elf is no longer on it, the main Elf is selected. Never refused — the
    /// selected Elf's stream is gone, so nothing could keep showing it. A roster read that lists nobody (an
    /// unreadable folder) changes nothing.
    func selectMainElfIfTheSelectedElfIsGone(existingElfIdentifiers: Set<String>) {
        guard existingElfIdentifiers.contains(ElfManager.mainElfIdentifier),
              !existingElfIdentifiers.contains(selectedElfIdentifier) else { return }
        setSelection(ElfManager.mainElfIdentifier)
    }

    /// An Elf was deleted: when it was the selected one, the main Elf is selected. Never refused, as above.
    func elfWasDeleted(withIdentifier deletedElfIdentifier: String) {
        guard deletedElfIdentifier != ElfManager.mainElfIdentifier, selectedElfIdentifier == deletedElfIdentifier else { return }
        setSelection(ElfManager.mainElfIdentifier)
    }

    private func setSelection(_ elfIdentifier: String) {
        selectedElfIdentifier = elfIdentifier
        userDefaults?.set(elfIdentifier, forKey: Self.userDefaultsKey)
    }
}
