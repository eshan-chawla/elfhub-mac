//
//  ElfCommandOutsideInfluence.swift
//  elfhub
//
//  Keeps an allowed command pattern from running files an Elf wrote after
//  it read something from outside (A3 review fix 3): an Elf that read a web
//  page could write package.json, and a later clean schedule's allowed
//  `npm test` would run it with nobody looking. So before a pattern may
//  cover a line, the folders it touches — the folder it runs in, and the
//  executable's and a script's folders — are checked for:
//   - change-list entries (ElfChangeLog) the outside content steered
//     (`influencedBy` not empty, not undone), and
//   - folders a command ran in while its run had read outside content
//     (`ElfCommandInfluencedFolders`): what such a command wrote isn't in
//     the change list, so the whole folder counts;
//  that the user hasn't marked with "I checked them" in the Elf's Changes
//  (`ElfOutsideInfluenceReview`, by their ids: only what was listed then). Any of them makes the line ask on its
//  card (foreground) or park (background), and the card says why.
//

import Foundation

/// Folders a command ran in while its run (or chat) had read outside
/// content, kept in the Elf's `.elfhub/` (per Mac, never exported), so a
/// later allowed pattern there asks until the user checked them.
nonisolated struct ElfCommandInfluencedFolders {
    struct Mark: Codable, Equatable, Sendable {
        let id: UUID
        /// The folder the command ran in, links followed.
        let folderPath: String
        let date: Date
        let influencedBy: Set<ElfChangeLogEntry.Influence>
    }

    /// Marks older than the change list keeps its entries are dropped.
    static let maximumMarkAge = ElfChangeLog.maximumEntryAge
    static let maximumMarkCount = 200

    let home: ElfHome

    var fileURL: URL { home.appDataDirectory.appendingPathComponent("command-influenced-folders.json") }

    func marks() -> [Mark] {
        guard let storedData = try? Data(contentsOf: fileURL) else { return [] }
        return (try? Self.jsonDecoder.decode([Mark].self, from: storedData)) ?? []
    }

    /// Records that a command ran in `folderPath` after this outside content.
    func record(folderPath: String, influencedBy: Set<ElfChangeLogEntry.Influence>, now: Date = Date()) throws {
        var keptMarks = marks().filter { now.timeIntervalSince($0.date) <= Self.maximumMarkAge }
        keptMarks.append(Mark(id: UUID(), folderPath: folderPath, date: now, influencedBy: influencedBy))
        if keptMarks.count > Self.maximumMarkCount { keptMarks.removeFirst(keptMarks.count - Self.maximumMarkCount) }
        try FileManager.default.createDirectory(at: home.appDataDirectory, withIntermediateDirectories: true)
        try Self.jsonEncoder.encode(keptMarks).write(to: fileURL, options: .atomic)
    }

    private static let jsonEncoder: JSONEncoder = {
        let jsonEncoder = JSONEncoder()
        jsonEncoder.dateEncodingStrategy = .iso8601
        jsonEncoder.outputFormatting = [.sortedKeys]
        return jsonEncoder
    }()

    private static let jsonDecoder: JSONDecoder = {
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        return jsonDecoder
    }()
}

/// The steered changes and folders the user said they checked ("I checked
/// them" in the Elf's Changes), by id: they no longer make an allowed
/// command ask. Only the ids listed when the user pressed it are kept, so
/// anything newer still asks.
nonisolated struct ElfOutsideInfluenceReview {
    let home: ElfHome

    var fileURL: URL { home.appDataDirectory.appendingPathComponent("outside-influence-checked.json") }

    private struct Stored: Codable {
        let checkedIdentifiers: Set<UUID>
    }

    var checkedIdentifiers: Set<UUID> {
        guard let storedData = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode(Stored.self, from: storedData))?.checkedIdentifiers ?? []
    }

    /// Adds these to the checked ones, keeping only ids that still name a change or a folder mark.
    func markChecked(_ identifiers: [UUID]) throws {
        let stillKnownIdentifiers = Set(ElfChangeLog(home: home).entries().map(\.id))
            .union(ElfCommandInfluencedFolders(home: home).marks().map(\.id))
        let keptIdentifiers = checkedIdentifiers.union(identifiers).intersection(stillKnownIdentifiers)
        try FileManager.default.createDirectory(at: home.appDataDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(Stored(checkedIdentifiers: keptIdentifiers)).write(to: fileURL, options: .atomic)
    }
}

nonisolated enum ElfCommandOutsideInfluence {
    /// One steered change or folder the user hasn't checked yet.
    struct SteeredPlace: Equatable, Sendable {
        let identifier: UUID
        /// Its logged path ("files/package.json") or the folder's path.
        let shownPath: String
    }

    /// What the user hasn't checked yet, listed with "I checked them": the
    /// steered changes (not a command's own output) and the marked folders, newest first.
    static func uncheckedPlaces(home: ElfHome) -> [SteeredPlace] {
        let checkedIdentifiers = ElfOutsideInfluenceReview(home: home).checkedIdentifiers
        var places: [SteeredPlace] = []
        for entry in ElfChangeLog(home: home).entries()
        where !checkedIdentifiers.contains(entry.id) && !entry.influencedBy.isEmpty && !entry.isUndone && !isCommandOutput(entry) {
            places.append(SteeredPlace(identifier: entry.id, shownPath: entry.renamedToPath ?? entry.path))
        }
        for mark in ElfCommandInfluencedFolders(home: home).marks().reversed() where !checkedIdentifiers.contains(mark.id) {
            places.append(SteeredPlace(identifier: mark.id, shownPath: mark.folderPath))
        }
        return places
    }

    /// The steered places in or under these folders, or these exact files,
    /// not checked by the user since: change-list entries (a command's own
    /// output files only when one is named exactly) and folders a command
    /// ran in after outside content (inside one of them, or holding one).
    static func uncheckedPlaces(home: ElfHome, folderPaths: [String], exactFilePaths: [String]) -> [String] {
        let checkedIdentifiers = ElfOutsideInfluenceReview(home: home).checkedIdentifiers
        let homeFolderPath = ElfHome.resolvedPath(of: home.directory)
        var places: [String] = []
        func note(_ place: String) {
            if !places.contains(place) { places.append(place) }
        }
        for entry in ElfChangeLog(home: home).entries() where !checkedIdentifiers.contains(entry.id) && !entry.influencedBy.isEmpty && !entry.isUndone {
            for loggedPath in [entry.path, entry.renamedToPath].compactMap({ $0 }) {
                let absolutePath = loggedPath.hasPrefix("/")
                    ? ElfHome.resolvedPath(of: URL(fileURLWithPath: loggedPath))
                    : ElfHome.resolvedPath(of: URL(fileURLWithPath: homeFolderPath).appendingPathComponent(loggedPath))
                let isNamedExactly = exactFilePaths.contains { ElfHome.foldedAsTheDiskCompares($0) == ElfHome.foldedAsTheDiskCompares(absolutePath) }
                let isInAFolder = !isCommandOutput(entry) && folderPaths.contains { ElfCommandFolders.isInside(absolutePath, folderPath: $0) }
                if isNamedExactly || isInAFolder { note(loggedPath) }
            }
        }
        for mark in ElfCommandInfluencedFolders(home: home).marks() where !checkedIdentifiers.contains(mark.id) {
            let overlapsAFolder = folderPaths.contains {
                ElfCommandFolders.isInside(mark.folderPath, folderPath: $0) || ElfCommandFolders.isInside($0, folderPath: mark.folderPath)
            }
            let holdsAFile = exactFilePaths.contains { ElfCommandFolders.isInside($0, folderPath: mark.folderPath) }
            if overlapsAFolder || holdsAFile { note(mark.folderPath) }
        }
        return places
    }

    /// A command's own output file (`files/command output/`): what a command
    /// printed, never run by the folder's tools, so it doesn't make its folder ask.
    static func isCommandOutput(_ entry: ElfChangeLogEntry) -> Bool {
        entry.path.hasPrefix(ElfCommandOutputFile.folderPath + "/") && entry.renamedToPath == nil
    }

    /// The card's reason, naming at most three of the places. They're stored as the card shows them (hidden
    /// characters as code points), so a file's odd name can't make the payload look like a hidden command.
    static func reason(forPlaces places: [String]) -> ElfCommandAskReason {
        .runsWhereFilesChangedAfterOutsideContent(
            shownPlaces: places.prefix(3).map { ElfEffectPayloadText.visibleOnOneLine($0) },
            morePlaceCount: max(places.count - 3, 0)
        )
    }
}
