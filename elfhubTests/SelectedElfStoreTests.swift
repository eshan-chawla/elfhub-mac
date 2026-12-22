//
//  SelectedElfStoreTests.swift
//  elfhubTests
//
//  The selected Elf is the one source of who the user is talking to: the main
//  Elf until another is picked, remembered across launches, back to the main
//  Elf when the remembered or selected Elf is gone, and never switched while a
//  turn or screen work runs.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct SelectedElfStoreTests {
    private final class Roster {
        var elfIdentifiers: Set<String> = [ElfManager.mainElfIdentifier, "juniper", "researcher"]
    }

    private struct IsolatedDefaults {
        let suiteName = "elfhub-selected-elf-tests-\(UUID().uuidString)"
        var userDefaults: UserDefaults { UserDefaults(suiteName: suiteName)! }
        func removeEverything() { userDefaults.removePersistentDomain(forName: suiteName) }
    }

    private func makeStore(roster: Roster, userDefaults: UserDefaults?, isWorkRunning: @escaping () -> Bool = { false }) -> SelectedElfStore {
        SelectedElfStore(
            userDefaults: userDefaults,
            elfExists: { elfIdentifier in roster.elfIdentifiers.contains(elfIdentifier) },
            isWorkRunning: isWorkRunning
        )
    }

    @Test func startsOnTheMainElfAndRemembersThePickAcrossLaunches() {
        let isolatedDefaults = IsolatedDefaults()
        defer { isolatedDefaults.removeEverything() }
        let roster = Roster()
        let firstLaunchStore = makeStore(roster: roster, userDefaults: isolatedDefaults.userDefaults)
        #expect(firstLaunchStore.selectedElfIdentifier == ElfManager.mainElfIdentifier)

        #expect(firstLaunchStore.select("juniper") == nil)
        #expect(firstLaunchStore.selectedElfIdentifier == "juniper")
        #expect(isolatedDefaults.userDefaults.string(forKey: SelectedElfStore.userDefaultsKey) == "juniper")

        let nextLaunchStore = makeStore(roster: roster, userDefaults: isolatedDefaults.userDefaults)
        #expect(nextLaunchStore.selectedElfIdentifier == "juniper")
    }

    @Test func aRememberedElfThatIsGoneFallsBackToTheMainElf() {
        let isolatedDefaults = IsolatedDefaults()
        defer { isolatedDefaults.removeEverything() }
        isolatedDefaults.userDefaults.set("juniper", forKey: SelectedElfStore.userDefaultsKey)
        let roster = Roster()
        roster.elfIdentifiers.remove("juniper")
        let store = makeStore(roster: roster, userDefaults: isolatedDefaults.userDefaults)
        #expect(store.selectedElfIdentifier == ElfManager.mainElfIdentifier)
        #expect(store.select("juniper") == .noSuchElf)
        #expect(store.selectedElfIdentifier == ElfManager.mainElfIdentifier)
    }

    @Test func switchingIsRefusedWhileWorkRuns() {
        var workIsRunning = true
        let store = makeStore(roster: Roster(), userDefaults: nil, isWorkRunning: { workIsRunning })
        #expect(store.select("juniper") == .workIsRunning)
        #expect(store.selectedElfIdentifier == ElfManager.mainElfIdentifier)
        // The Elf already selected is no switch, so it's never refused.
        #expect(store.select(ElfManager.mainElfIdentifier) == nil)

        workIsRunning = false
        #expect(store.select("juniper") == nil)
        #expect(store.selectedElfIdentifier == "juniper")
    }

    @Test func theMainElfIsSelectedWhenTheSelectedElfIsDeletedOrGone() {
        let roster = Roster()
        let store = makeStore(roster: roster, userDefaults: nil, isWorkRunning: { true })
        store.isWorkRunning = { false }
        store.select("juniper")
        store.isWorkRunning = { true }

        // Another Elf deleted: the selection stays.
        store.elfWasDeleted(withIdentifier: "researcher")
        #expect(store.selectedElfIdentifier == "juniper")
        // A roster read that lists nobody (an unreadable folder) changes nothing.
        store.selectMainElfIfTheSelectedElfIsGone(existingElfIdentifiers: [])
        #expect(store.selectedElfIdentifier == "juniper")

        // The selected one deleted, even with work running: the main Elf.
        store.elfWasDeleted(withIdentifier: "juniper")
        #expect(store.selectedElfIdentifier == ElfManager.mainElfIdentifier)

        store.isWorkRunning = { false }
        store.select("researcher")
        store.selectMainElfIfTheSelectedElfIsGone(existingElfIdentifiers: [ElfManager.mainElfIdentifier, "juniper"])
        #expect(store.selectedElfIdentifier == ElfManager.mainElfIdentifier)
    }
}
