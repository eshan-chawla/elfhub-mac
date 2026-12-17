//
//  UsageLedgerFileStorage.swift
//  elfhub
//
//  Reads and writes the two usage files (`LanguageModelUsageLedger`'s and `SpeechServiceUsageLedger`'s, both
//  `{"version": n, "entries": [...]}`) so that nothing a newer build wrote is lost. Spend limits rest on these
//  files, so a ledger must never quietly empty itself and then save over the user's history:
//   - each entry is decoded on its own (as `ProviderConfigurationStore` reads saved model setups); one this build
//     can't read — a newer build's category, pricing source or layer — is kept value for value (it's re-encoded, so
//     key order and spacing may change) and written back after the readable ones;
//   - a file that isn't a usage file at all, or has a newer `version`, is copied aside as
//     `<name>.unreadable-<yyyy-MM-dd>.json` before the ledger writes anything; when no copy can be made, the
//     ledger writes nothing that session.
//  The months such usage may belong to can't be counted, so spend limits treat them as unknown
//  (`hasUnreadableUsage(inMonthKey:)` on each ledger).
//

import Foundation

/// What a usage file held, as far as this build can read it.
struct UsageLedgerFileReadResult<Entry> {
    var readableEntries: [Entry]
    /// Each entry this build couldn't decode, as its JSON value for value (re-encoded, so key order may differ).
    var unreadableEntryData: [Data]
    /// Each unreadable entry's "day" when it holds a string, else nil; in the same order as `unreadableEntryData`.
    var unreadableEntryDays: [String?]
    /// Not JSON, no `entries` list, no whole-number `version`, or a `version` above the one this build writes.
    var isWholeFileUnreadable: Bool
}

enum UsageLedgerFileStorage {
    private static let versionKey = "version"
    private static let entriesKey = "entries"
    private static let dayKey = "day"
    /// What goes between a usage file's name and the day it was set aside.
    private static let setAsideNameMarker = ".unreadable-"

    private enum WriteError: Error {
        /// The readable entries' own JSON didn't read back as a usage file, so the unreadable ones had nowhere to go.
        case readableEntriesNotAUsageFile
    }

    /// The `{version, entries}` shape both ledgers write.
    private struct StoredUsageFile<Entry: Encodable>: Encodable {
        var version: Int
        var entries: [Entry]
    }

    // MARK: Reading and writing

    /// Reads a usage file entry by entry, so one entry this build doesn't understand can't take the others with it.
    static func read<Entry: Decodable>(
        _ fileData: Data,
        entryType: Entry.Type,
        highestKnownVersion: Int
    ) -> UsageLedgerFileReadResult<Entry> {
        let wholeFileUnreadable = UsageLedgerFileReadResult<Entry>(
            readableEntries: [], unreadableEntryData: [], unreadableEntryDays: [], isWholeFileUnreadable: true
        )
        guard let storedFileObject = (try? JSONSerialization.jsonObject(with: fileData)) as? [String: Any],
              let storedVersion = storedFileObject[versionKey] as? Int,
              storedVersion <= highestKnownVersion,
              let storedEntries = storedFileObject[entriesKey] as? [Any] else {
            return wholeFileUnreadable
        }

        var readResult = UsageLedgerFileReadResult<Entry>(
            readableEntries: [], unreadableEntryData: [], unreadableEntryDays: [], isWholeFileUnreadable: false
        )
        let entryDecoder = JSONDecoder()
        for storedEntry in storedEntries {
            // Fragments allowed, so even an entry that isn't an object is kept as it was rather than dropped.
            guard let storedEntryData = try? JSONSerialization.data(
                withJSONObject: storedEntry,
                options: [.fragmentsAllowed, .withoutEscapingSlashes]
            ) else {
                // Can't happen for JSON that was just parsed; if it did, the entry couldn't be kept, so the file
                // is treated as unreadable and set aside whole instead.
                return wholeFileUnreadable
            }
            if let readableEntry = try? entryDecoder.decode(Entry.self, from: storedEntryData) {
                readResult.readableEntries.append(readableEntry)
            } else {
                readResult.unreadableEntryData.append(storedEntryData)
                readResult.unreadableEntryDays.append((storedEntry as? [String: Any])?[dayKey] as? String)
            }
        }
        return readResult
    }

    /// The readable entries, then the unreadable ones exactly as they were read. Throws rather than leave one out.
    static func fileData<Entry: Encodable>(
        version: Int,
        readableEntries: [Entry],
        keepingUnreadableEntries unreadableEntryData: [Data]
    ) throws -> Data {
        let readableFileData = try JSONEncoder().encode(StoredUsageFile(version: version, entries: readableEntries))
        guard !unreadableEntryData.isEmpty else { return readableFileData }

        guard var fileObject = try JSONSerialization.jsonObject(with: readableFileData) as? [String: Any],
              var allEntries = fileObject[entriesKey] as? [Any] else {
            throw WriteError.readableEntriesNotAUsageFile
        }
        for unreadableEntry in unreadableEntryData {
            allEntries.append(try JSONSerialization.jsonObject(with: unreadableEntry, options: .fragmentsAllowed))
        }
        fileObject[entriesKey] = allEntries
        return try JSONSerialization.data(withJSONObject: fileObject, options: .withoutEscapingSlashes)
    }

    // MARK: Set-aside copies

    /// "language-model-usage-v2.json" set aside on "2026-12-17" → "language-model-usage-v2.unreadable-2026-12-17.json".
    static func setAsideFileName(for fileName: String, day: String) -> String {
        let fileNameWithoutExtension = (fileName as NSString).deletingPathExtension
        let fileExtension = (fileName as NSString).pathExtension
        let setAsideNameWithoutExtension = fileNameWithoutExtension + setAsideNameMarker + day
        return fileExtension.isEmpty ? setAsideNameWithoutExtension : setAsideNameWithoutExtension + "." + fileExtension
    }

    /// The days on which copies of `fileName` were set aside in that folder, oldest first.
    static func setAsideDays(in directoryURL: URL, forFileNamed fileName: String) -> [String] {
        guard let folderFileNames = try? FileManager.default.contentsOfDirectory(atPath: directoryURL.path) else { return [] }
        let setAsideNamePrefix = (fileName as NSString).deletingPathExtension + setAsideNameMarker
        let fileExtension = (fileName as NSString).pathExtension
        let setAsideNameSuffix = fileExtension.isEmpty ? "" : "." + fileExtension

        var setAsideDays: [String] = []
        for folderFileName in folderFileNames
        where folderFileName.hasPrefix(setAsideNamePrefix) && folderFileName.hasSuffix(setAsideNameSuffix) {
            let dayPart = String(folderFileName.dropFirst(setAsideNamePrefix.count).dropLast(setAsideNameSuffix.count))
            if monthKey(ofDay: dayPart) != nil {
                setAsideDays.append(dayPart)
            }
        }
        return setAsideDays.sorted()
    }

    /// Copies a usage file this build can't read to its set-aside name for `day`, so no save can lose it. A copy already
    /// under that name with the same bytes is enough (the file was found again before anything was saved over it); a
    /// different file there is never overwritten. False when the file isn't safely kept: then its ledger must write
    /// nothing this session.
    static func setAsideUnreadableFile(
        at fileURL: URL,
        day: String,
        setAsideCopier: (URL, URL) throws -> Void
    ) -> Bool {
        let setAsideFileURL = fileURL.deletingLastPathComponent()
            .appendingPathComponent(setAsideFileName(for: fileURL.lastPathComponent, day: day))
        if FileManager.default.fileExists(atPath: setAsideFileURL.path) {
            guard let storedFileData = try? Data(contentsOf: fileURL),
                  let setAsideFileData = try? Data(contentsOf: setAsideFileURL) else {
                return false
            }
            return storedFileData == setAsideFileData
        }
        do {
            try setAsideCopier(fileURL, setAsideFileURL)
            return true
        } catch {
            return false
        }
    }

    /// Removes every set-aside copy of `fileName` in that folder (Reset usage).
    static func removeSetAsideCopies(in directoryURL: URL, forFileNamed fileName: String) {
        for setAsideDay in setAsideDays(in: directoryURL, forFileNamed: fileName) {
            try? FileManager.default.removeItem(at: directoryURL.appendingPathComponent(setAsideFileName(for: fileName, day: setAsideDay)))
        }
    }

    // MARK: Months

    /// Whether usage this build can't count may belong to `monthKey` ("yyyy-MM"): an unreadable entry dated in it, or
    /// one without a readable day (which could be any month), or a copy set aside in it.
    static func unreadableUsageMayBelong(
        toMonthKey monthKey: String,
        unreadableEntryDays: [String?],
        setAsideDays: [String]
    ) -> Bool {
        let anUnreadableEntryMayBelong = unreadableEntryDays.contains { unreadableEntryDay in
            guard let unreadableEntryDay, let entryMonthKey = self.monthKey(ofDay: unreadableEntryDay) else { return true }
            return entryMonthKey == monthKey
        }
        return anUnreadableEntryMayBelong || setAsideDays.contains { self.monthKey(ofDay: $0) == monthKey }
    }

    /// "2026-12" for "2026-12-17"; nil for anything not shaped like a usage day.
    static func monthKey(ofDay day: String) -> String? {
        let dayCharacters = Array(day)
        let hyphenPositions: Set<Int> = [4, 7]
        guard dayCharacters.count == 10 else { return nil }
        for (characterPosition, dayCharacter) in dayCharacters.enumerated() {
            let isWhereAHyphenGoes = hyphenPositions.contains(characterPosition)
            guard isWhereAHyphenGoes ? dayCharacter == "-" : dayCharacter.isASCII && dayCharacter.isNumber else { return nil }
        }
        return String(day.prefix(7))
    }
}
