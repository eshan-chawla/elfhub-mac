//
//  MainElfNotesCopy.swift
//  elfhub
//
//  When every Elf became its own profile, each existing Elf other than the
//  main one stopped reading the main Elf's user.md and started keeping its
//  own. So it still knows the user, it gets a copy of the main Elf's notes
//  once, at the first launch of that version: only an Elf with no user.md
//  yet, never one imported from a .elf file (someone else's soul and skills
//  get no notes about this user). Each copy is written through the Elf's
//  change log (Undo removes it); the keeper's source comments are left out,
//  so the copied lines count as the user's and no Elf's memory keeper takes
//  one back. From then on each Elf's memory is its own.
//
//  An Elf imported before imports were marked can't be told apart for sure;
//  every import arrived with its web switched off, so an unmarked Elf whose
//  saved web switch is off is taken for an imported one (marked, no copy).
//  An Elf the user made and switched the web off for is then held to the
//  stricter rules, never the looser ones.
//

import Foundation

@MainActor
enum MainElfNotesCopy {
    /// Set once every copy was made (a failed one is tried again at the next launch).
    static let userDefaultsKey = "sideElfsGotMainMemoryCopy"

    /// Copies the main Elf's notes to every Elf that should get them, once. Returns the Elfs given a copy.
    @discardableResult
    static func copyMainElfNotesOnce(elfManager: ElfManager, userDefaults: UserDefaults) -> [String] {
        guard !userDefaults.bool(forKey: userDefaultsKey) else { return [] }
        let mainElfNotesText = MainElfMemoryEditor.textWithoutSourceComments(elfManager.mainElf.home.readUserNotes())
        var copiedElfIdentifiers: [String] = []
        var everyCopyWasMade = true
        for receivingElf in elfManager.elfs where !receivingElf.isMainElf && !receivingElf.wasImportedFromElfFile {
            if mayHaveBeenImportedBeforeImportsWereMarked(receivingElf) {
                do {
                    try receivingElf.home.markAsImportedFromElfFile()
                } catch {
                    print("⚠️ Couldn't mark \(receivingElf.id) as imported: \(error.localizedDescription)")
                    everyCopyWasMade = false
                }
                continue
            }
            guard !receivingElf.home.hasOwnUserNotesFile else { continue }
            do {
                try ElfChangeLog(home: receivingElf.home).recordWrite(
                    path: ElfHome.userNotesFileName,
                    newText: mainElfNotesText,
                    origin: .hub,
                    influencedBy: []
                )
                copiedElfIdentifiers.append(receivingElf.id)
            } catch {
                print("⚠️ Couldn't copy the main Elf's notes to \(receivingElf.id): \(error.localizedDescription)")
                everyCopyWasMade = false
            }
        }
        if everyCopyWasMade {
            userDefaults.set(true, forKey: userDefaultsKey)
        }
        return copiedElfIdentifiers
    }

    /// Every .elf import, old and new, saved the web switch off; an Elf made here leaves it unset until the user switches it.
    static func mayHaveBeenImportedBeforeImportsWereMarked(_ elf: Elf) -> Bool {
        elf.configuration.capabilities.webEnabled == false
    }
}
