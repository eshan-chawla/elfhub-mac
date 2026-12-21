//
//  ElfChangeLog.swift
//  elfhub
//
//  Every change the elf's own tools (and its memory) make to a file in its
//  folder goes through here (edits in the hub and imports write directly): the change is made, recorded in
//  .elfhub/changes.jsonl, and the content before and after is kept in
//  .elfhub/change-backups/<sha256> (each content stored once). Any change
//  can be undone, which is recorded as a change of its own, so an undo can
//  be undone too. An undo is refused when the file changed since (someone
//  edited it by hand, say) unless the user forces it. The log keeps the
//  last 500 changes from the last 30 days and at most 20 MB of backups.
//  It lives in .elfhub/, which elf tools can never reach. A credentials
//  file's change (logins, tokens, keys) keeps no copy of its text, so it
//  can't be undone; its entry and its card say so.
//

import CryptoKit
import Foundation

nonisolated struct ElfChangeLogEntry: Codable, Equatable, Identifiable, Sendable {
    enum Operation: String, Codable, Sendable {
        case create
        case modify
        case delete
        case rename
        /// An undo of another entry (`revertsEntryIdentifier`).
        case revert
    }

    /// Who made the change.
    enum Origin: Codable, Equatable, Hashable, Sendable {
        /// A reply in a conversation (nil when it isn't saved).
        case turn(conversationIdentifier: UUID?)
        /// A background task.
        case task(taskIdentifier: UUID)
        /// The user, in the Elfs hub.
        case hub
        /// An imported `.elf` file.
        case `import`
        /// The main Elf's memory job folding a quiet chat into user.md
        /// (MainElfMemoryKeeper).
        case memory(conversationIdentifier: UUID)
    }

    /// Content the elf had read before making the change, which may have
    /// steered it (text on screen, in a file, on a web page). The hub
    /// shows a warning on such changes. Every kind marks the turn as one that
    /// read outside content (memory, schedules, Always allow). A raw value
    /// this build doesn't know reads as `.file` where tasks and chats load it.
    enum Influence: String, Codable, Hashable, Sendable {
        case screen
        case file
        case web
        /// A connector's tool result (a server the user added).
        case connector
        /// A file the user attached to a message.
        case attachment
        /// Text handed in from outside elfhub: a Shortcut's input, a Services selection.
        case sharedText = "shared-text"
        /// The user's Mac data read through a tool group (Calendar, Reminders,
        /// Contacts, Messages): an invitation's title is someone else's text.
        case macData = "mac-data"
        /// What a command printed (run_command): a program's output can carry anyone's text.
        case command
        /// Earlier conversation recalled from the Elf's stream (`recall_conversation`) that held a reply of a turn
        /// which had read something from outside: judged as a file is, and never the user's words.
        case earlierConversation = "earlier-conversation"
    }

    /// Whether the change came after reading someone else's text: every
    /// kind but the screen (the user's own view) — so a kind added later is
    /// warned about without being listed here.
    static func wasSteeredByWhatItRead(influencedBy: Set<Influence>) -> Bool {
        !influencedBy.subtracting([.screen]).isEmpty
    }

    let id: UUID
    let date: Date
    /// The file's path inside the elf's folder ("files/trip.md"), or the
    /// full path of a file in a folder the user granted.
    let path: String
    /// For a rename: where the file went.
    let renamedToPath: String?
    let operation: Operation
    /// The content before the change; nil when the file didn't exist.
    let previousContentSHA256: String?
    /// The content after the change; nil when the file no longer exists.
    let newContentSHA256: String?
    let origin: Origin
    let influencedBy: Set<Influence>
    /// For an undo: the entry it undid.
    let revertsEntryIdentifier: UUID?
    /// The undo of this entry, if it was undone. Worked out when reading
    /// the log, never stored.
    var revertedByEntryIdentifier: UUID?
    /// A credentials file's change (`ProtectedSavePlaces.credentialMasking`):
    /// no copy of its text before or after is kept (nor their hashes), so it
    /// can't be undone. Nil for every other change, and in older logs.
    var keepsNoUndoCopy: Bool? = nil
    /// Why no copy was kept (nil in older logs, where it was always a credentials file).
    var noUndoCopyReason: NoUndoCopyReason? = nil

    /// Why a change keeps no copy of its text.
    enum NoUndoCopyReason: String, Codable, Sendable {
        /// Logins, tokens or keys (`ProtectedSavePlaces.credentialMasking`).
        case credentialsFile = "credentials-file"
        /// What a command printed (run_command's output file): it never takes Undo history's space.
        case commandOutput = "command-output"
    }

    var isUndone: Bool { revertedByEntryIdentifier != nil }
    var isUndoable: Bool { keepsNoUndoCopy != true }
}

/// One content a file had, kept in the change log's backups.
nonisolated struct ElfFileVersion: Equatable, Hashable, Identifiable, Sendable {
    /// The logged path ("files/tool.html").
    let path: String
    let contentSHA256: String
    /// The latest time a change left the file with this content.
    let savedDate: Date

    var id: String { contentSHA256 }
}

nonisolated enum ElfChangeLogError: LocalizedError, Equatable {
    case fileChangedSinceThisChange(path: String)
    case alreadyUndone
    case unknownEntry
    case missingBackup(path: String)
    /// The elf's folder is gone (deleted, or removed in Finder).
    case elfFolderGone
    /// A credentials file's change: no copy of its text was kept.
    case notUndoableCredentialsFile

    var errorDescription: String? {
        switch self {
        case let .fileChangedSinceThisChange(path):
            return String(
                localized: "\(path) changed since then. Undo anyway to put back the earlier version?",
                comment: "Undo of an Elf's change: the file changed since; asks to undo anyway."
            )
        case .alreadyUndone:
            return String(localized: "That change was already undone.", comment: "Undo of an Elf's change: it was already undone.")
        case .unknownEntry:
            return String(localized: "That change isn't in the list any more.", comment: "Undo of an Elf's change: the change is no longer listed.")
        case let .missingBackup(path):
            return String(
                localized: "The earlier version of \(path) is no longer kept, so this can't be undone.",
                comment: "Undo of an Elf's change: the earlier version of the file is gone."
            )
        case .elfFolderGone:
            return String(localized: "This Elf's folder is gone.", comment: "Undo of an Elf's change: the Elf's folder was deleted.")
        case .notUndoableCredentialsFile:
            return String(
                localized: "This was a credentials file, so elfhub kept no copy of it and it can't be undone.",
                comment: "Undo of an Elf's change: a credentials file's change can't be undone."
            )
        }
    }
}

nonisolated struct ElfChangeLog {
    static let maximumEntryCount = 500
    static let maximumEntryAge: TimeInterval = 30 * 24 * 3600
    static let maximumBackupsByteCount = 20 * 1024 * 1024
    /// Changes this recent are never dropped to save space.
    static let minimumKeptAge: TimeInterval = 24 * 3600

    let home: ElfHome

    init(home: ElfHome) {
        self.home = home
    }

    var logFileURL: URL { home.appDataDirectory.appendingPathComponent("changes.jsonl") }
    var backupsDirectory: URL { home.appDataDirectory.appendingPathComponent("change-backups", isDirectory: true) }

    // MARK: Recording changes

    /// Writes `newText` to the file (making its folders) and records it.
    /// `noUndoCopyReason`: keep no copy of its text for this reason (a
    /// command's output); a credentials file never keeps one either way.
    @discardableResult
    func recordWrite(
        path: String,
        newText: String,
        origin: ElfChangeLogEntry.Origin,
        influencedBy: Set<ElfChangeLogEntry.Influence>,
        noUndoCopyReason requestedNoUndoCopyReason: ElfChangeLogEntry.NoUndoCopyReason? = nil
    ) throws -> ElfChangeLogEntry {
        try requireElfFolder()
        let fileURL = try fileURL(forLoggedPath: path)
        let previousContent = try? Data(contentsOf: fileURL)
        let newContent = Data(newText.utf8)
        // A credentials file's text is never copied into the backups (nor hashed): it can't be undone.
        let noUndoCopyReason: ElfChangeLogEntry.NoUndoCopyReason? = Self.keepsNoUndoCopy(ofPath: path) || Self.keepsNoUndoCopy(ofPath: fileURL.path)
            ? .credentialsFile
            : requestedNoUndoCopyReason
        let keepsNoUndoCopy = noUndoCopyReason != nil
        let previousContentSHA256 = keepsNoUndoCopy ? nil : try previousContent.map(storeBackup)
        let newContentSHA256: String? = keepsNoUndoCopy ? nil : try storeBackup(newContent)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try newContent.write(to: fileURL, options: .atomic)
        return try appendEntry(ElfChangeLogEntry(
            id: UUID(),
            date: Date(),
            path: path,
            renamedToPath: nil,
            operation: previousContent == nil ? .create : .modify,
            previousContentSHA256: previousContentSHA256,
            newContentSHA256: newContentSHA256,
            origin: origin,
            influencedBy: influencedBy,
            revertsEntryIdentifier: nil,
            keepsNoUndoCopy: keepsNoUndoCopy ? true : nil,
            noUndoCopyReason: noUndoCopyReason
        ))
    }

    /// Deletes the file and records it (with a backup to restore).
    @discardableResult
    func recordDelete(
        path: String,
        origin: ElfChangeLogEntry.Origin,
        influencedBy: Set<ElfChangeLogEntry.Influence>
    ) throws -> ElfChangeLogEntry {
        try requireElfFolder()
        let fileURL = try fileURL(forLoggedPath: path)
        let previousContent = try Data(contentsOf: fileURL)
        let keepsNoUndoCopy = Self.keepsNoUndoCopy(ofPath: path) || Self.keepsNoUndoCopy(ofPath: fileURL.path)
        let previousContentSHA256 = keepsNoUndoCopy ? nil : try storeBackup(previousContent)
        try FileManager.default.removeItem(at: fileURL)
        return try appendEntry(ElfChangeLogEntry(
            id: UUID(),
            date: Date(),
            path: path,
            renamedToPath: nil,
            operation: .delete,
            previousContentSHA256: previousContentSHA256,
            newContentSHA256: nil,
            origin: origin,
            influencedBy: influencedBy,
            revertsEntryIdentifier: nil,
            keepsNoUndoCopy: keepsNoUndoCopy ? true : nil,
            noUndoCopyReason: keepsNoUndoCopy ? .credentialsFile : nil
        ))
    }

    /// Moves the file (making the new folders) and records it.
    @discardableResult
    func recordRename(
        from originalPath: String,
        to newPath: String,
        origin: ElfChangeLogEntry.Origin,
        influencedBy: Set<ElfChangeLogEntry.Influence>
    ) throws -> ElfChangeLogEntry {
        try requireElfFolder()
        let originalFileURL = try home.resolvedURLInsideHome(originalPath)
        let newFileURL = try home.resolvedURLInsideHome(newPath)
        let contentSHA256 = Self.sha256(of: try Data(contentsOf: originalFileURL))
        // Renamed to a credentials file's name: its earlier contents' copies go, and the rename keeps none.
        let becomesACredentialsFile = Self.keepsNoUndoCopy(ofPath: newPath) || Self.keepsNoUndoCopy(ofPath: newFileURL.path)
        try FileManager.default.createDirectory(at: newFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: originalFileURL, to: newFileURL)
        if becomesACredentialsFile {
            try dropUndoCopies(ofLoggedPaths: [originalPath], alsoDroppingContentSHA256s: [contentSHA256])
        }
        return try appendEntry(ElfChangeLogEntry(
            id: UUID(),
            date: Date(),
            path: originalPath,
            renamedToPath: newPath,
            operation: .rename,
            previousContentSHA256: becomesACredentialsFile ? nil : contentSHA256,
            newContentSHA256: becomesACredentialsFile ? nil : contentSHA256,
            origin: origin,
            influencedBy: influencedBy,
            revertsEntryIdentifier: nil,
            keepsNoUndoCopy: becomesACredentialsFile ? true : nil,
            noUndoCopyReason: becomesACredentialsFile ? .credentialsFile : nil
        ))
    }

    // MARK: Reading

    /// Every recorded change, newest first, each marked when it was undone.
    func entries() -> [ElfChangeLogEntry] {
        var storedEntries = readStoredEntries()
        var undoEntryIdentifierByUndoneEntryIdentifier: [UUID: UUID] = [:]
        for storedEntry in storedEntries {
            if let revertsEntryIdentifier = storedEntry.revertsEntryIdentifier {
                undoEntryIdentifierByUndoneEntryIdentifier[revertsEntryIdentifier] = storedEntry.id
            }
        }
        for entryIndex in storedEntries.indices {
            storedEntries[entryIndex].revertedByEntryIdentifier = undoEntryIdentifierByUndoneEntryIdentifier[storedEntries[entryIndex].id]
        }
        return storedEntries.reversed()
    }

    // MARK: Earlier versions of a file

    /// The contents a file in the elf's folder was left with by its recorded
    /// changes (a page's "Versions" menu), newest first, each content once
    /// at the latest date it was saved, leaving out what the file holds now
    /// and any whose backup is no longer kept.
    func earlierVersions(ofPath path: String) -> [ElfFileVersion] {
        let currentContentSHA256 = (try? fileURL(forLoggedPath: path))
            .flatMap { try? Data(contentsOf: $0) }
            .map(Self.sha256)
        var listedContentSHA256s: Set<String> = []
        var earlierVersions: [ElfFileVersion] = []
        for entry in entries() {
            let landedOnThisPath = entry.renamedToPath.map { $0 == path } ?? (entry.path == path)
            guard landedOnThisPath,
                  let newContentSHA256 = entry.newContentSHA256,
                  newContentSHA256 != currentContentSHA256,
                  !listedContentSHA256s.contains(newContentSHA256),
                  FileManager.default.fileExists(atPath: backupURL(forContentSHA256: newContentSHA256).path) else { continue }
            listedContentSHA256s.insert(newContentSHA256)
            earlierVersions.append(ElfFileVersion(path: path, contentSHA256: newContentSHA256, savedDate: entry.date))
        }
        return earlierVersions
    }

    /// A version's content from its backup, only when it still is exactly
    /// what was saved (its hash matches).
    func keptContent(of fileVersion: ElfFileVersion) -> Data? {
        guard let backupContent = try? Data(contentsOf: backupURL(forContentSHA256: fileVersion.contentSHA256)),
              Self.sha256(of: backupContent) == fileVersion.contentSHA256 else { return nil }
        return backupContent
    }

    // MARK: Undo

    /// Undoes a change — puts the file back the way it was before it — and
    /// records the undo. Refused when the file changed since, unless
    /// `force` is true.
    @discardableResult
    func undo(entryIdentifier: UUID, force: Bool) throws -> ElfChangeLogEntry {
        try requireElfFolder()
        guard let undoneEntry = entries().first(where: { $0.id == entryIdentifier }) else {
            throw ElfChangeLogError.unknownEntry
        }
        guard !undoneEntry.isUndone else { throw ElfChangeLogError.alreadyUndone }
        guard undoneEntry.isUndoable else { throw ElfChangeLogError.notUndoableCredentialsFile }

        if let renamedToPath = undoneEntry.renamedToPath {
            // A rename (or the undo of one) is undone by moving it back.
            let currentFileURL = try home.resolvedURLInsideHome(renamedToPath)
            let originalFileURL = try home.resolvedURLInsideHome(undoneEntry.path)
            let currentContentSHA256 = (try? Data(contentsOf: currentFileURL)).map(Self.sha256)
            let fileIsStillWhereTheRenamePutIt = currentContentSHA256 != nil
                && !FileManager.default.fileExists(atPath: originalFileURL.path)
            guard fileIsStillWhereTheRenamePutIt else {
                throw ElfChangeLogError.fileChangedSinceThisChange(path: renamedToPath)
            }
            try FileManager.default.createDirectory(at: originalFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: currentFileURL, to: originalFileURL)
            return try appendEntry(ElfChangeLogEntry(
                id: UUID(),
                date: Date(),
                path: renamedToPath,
                renamedToPath: undoneEntry.path,
                operation: .revert,
                previousContentSHA256: currentContentSHA256,
                newContentSHA256: currentContentSHA256,
                origin: .hub,
                influencedBy: [],
                revertsEntryIdentifier: undoneEntry.id
            ))
        }

        let fileURL = try fileURL(forLoggedPath: undoneEntry.path)
        let currentContent = try? Data(contentsOf: fileURL)
        let currentContentSHA256 = currentContent.map(Self.sha256)
        if !force, currentContentSHA256 != undoneEntry.newContentSHA256 {
            throw ElfChangeLogError.fileChangedSinceThisChange(path: undoneEntry.path)
        }
        // A forced undo keeps what it overwrites, so it can be undone too.
        let overwrittenContentSHA256 = try currentContent.map(storeBackup)

        if let previousContentSHA256 = undoneEntry.previousContentSHA256 {
            guard let previousContent = try? Data(contentsOf: backupURL(forContentSHA256: previousContentSHA256)) else {
                throw ElfChangeLogError.missingBackup(path: undoneEntry.path)
            }
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try previousContent.write(to: fileURL, options: .atomic)
        } else if currentContent != nil {
            try FileManager.default.removeItem(at: fileURL)
        }

        return try appendEntry(ElfChangeLogEntry(
            id: UUID(),
            date: Date(),
            path: undoneEntry.path,
            renamedToPath: nil,
            operation: .revert,
            previousContentSHA256: overwrittenContentSHA256,
            newContentSHA256: undoneEntry.previousContentSHA256,
            origin: .hub,
            influencedBy: [],
            revertsEntryIdentifier: undoneEntry.id
        ))
    }

    // MARK: Pruning

    /// Keeps the newest 500 changes from the last 30 days, then drops the
    /// oldest until the backups they need fit in 20 MB (a test's own cap),
    /// and deletes backups no change needs any more.
    func prune(now: Date, maximumBackupsByteCount: Int = Self.maximumBackupsByteCount) throws {
        var keptEntries = readStoredEntries()
            .filter { now.timeIntervalSince($0.date) <= Self.maximumEntryAge }
        if keptEntries.count > Self.maximumEntryCount {
            keptEntries.removeFirst(keptEntries.count - Self.maximumEntryCount)
        }

        var backupByteCountBySHA256: [String: Int] = [:]
        for backupFileName in (try? FileManager.default.contentsOfDirectory(atPath: backupsDirectory.path)) ?? [] {
            let backupFileSize = (try? FileManager.default.attributesOfItem(
                atPath: backupsDirectory.appendingPathComponent(backupFileName).path
            )[.size] as? Int) ?? 0
            backupByteCountBySHA256[backupFileName] = backupFileSize
        }
        func neededBackupByteCount(_ entries: [ElfChangeLogEntry]) -> Int {
            let neededSHA256s = Set(entries.flatMap { [$0.previousContentSHA256, $0.newContentSHA256].compactMap { $0 } })
            return neededSHA256s.reduce(0) { byteCount, contentSHA256 in byteCount + (backupByteCountBySHA256[contentSHA256] ?? 0) }
        }
        // Over the size budget, the oldest go first — but never a change
        // from the last day, so a fresh undo is always there.
        while let oldestEntry = keptEntries.first,
              now.timeIntervalSince(oldestEntry.date) > Self.minimumKeptAge,
              neededBackupByteCount(keptEntries) > maximumBackupsByteCount {
            keptEntries.removeFirst()
        }

        try writeStoredEntries(keptEntries)
        let neededSHA256s = Set(keptEntries.flatMap { [$0.previousContentSHA256, $0.newContentSHA256].compactMap { $0 } })
        for backupFileName in backupByteCountBySHA256.keys where !neededSHA256s.contains(backupFileName) {
            try? FileManager.default.removeItem(at: backupsDirectory.appendingPathComponent(backupFileName))
        }
    }

    /// Every change to a credentials file (by its logged path or where it
    /// lands, links followed) keeps no copy of its text: copies an older
    /// build kept are deleted and their entries marked not undoable. Run at
    /// launch for every Elf (`purgeUndoCopiesOfCredentialsFiles(inElfsDirectory:)`).
    func purgeUndoCopiesOfCredentialsFiles() throws {
        let credentialsFilePaths = Set(readStoredEntries().flatMap { [$0.path, $0.renamedToPath].compactMap { $0 } }.filter { loggedPath in
            Self.keepsNoUndoCopy(ofPath: loggedPath) || ((try? fileURL(forLoggedPath: loggedPath)).map { Self.keepsNoUndoCopy(ofPath: $0.path) } ?? false)
        })
        guard !credentialsFilePaths.isEmpty else { return }
        try dropUndoCopies(ofLoggedPaths: credentialsFilePaths, alsoDroppingContentSHA256s: [])
    }

    /// At launch: every Elf's change list keeps no copy of a credentials file.
    static func purgeUndoCopiesOfCredentialsFiles(inElfsDirectory elfsDirectory: URL) {
        let elfFolderNames = (try? FileManager.default.contentsOfDirectory(atPath: elfsDirectory.path)) ?? []
        for elfFolderName in elfFolderNames {
            let home = ElfHome(directory: elfsDirectory.appendingPathComponent(elfFolderName, isDirectory: true))
            guard FileManager.default.fileExists(atPath: ElfChangeLog(home: home).logFileURL.path) else { continue }
            try? ElfChangeLog(home: home).purgeUndoCopiesOfCredentialsFiles()
        }
    }

    /// The changes to these paths (and to the paths renamed into them, back
    /// through each rename) keep no copy any more: their backups are deleted
    /// — with `alsoDroppingContentSHA256s` — and their entries keep no hashes
    /// and are marked as a credentials file's.
    private func dropUndoCopies(ofLoggedPaths loggedPaths: Set<String>, alsoDroppingContentSHA256s extraContentSHA256s: Set<String>) throws {
        var storedEntries = readStoredEntries()
        var affectedPaths = loggedPaths
        // Follow renames back: the file had other names before.
        var foundAnotherName = true
        while foundAnotherName {
            foundAnotherName = false
            for storedEntry in storedEntries {
                if let renamedToPath = storedEntry.renamedToPath, affectedPaths.contains(renamedToPath), !affectedPaths.contains(storedEntry.path) {
                    affectedPaths.insert(storedEntry.path)
                    foundAnotherName = true
                }
            }
        }
        var droppedContentSHA256s = extraContentSHA256s
        for entryIndex in storedEntries.indices {
            let storedEntry = storedEntries[entryIndex]
            guard affectedPaths.contains(storedEntry.path) || storedEntry.renamedToPath.map(affectedPaths.contains) == true else { continue }
            guard storedEntry.previousContentSHA256 != nil || storedEntry.newContentSHA256 != nil || storedEntry.keepsNoUndoCopy != true else { continue }
            droppedContentSHA256s.formUnion([storedEntry.previousContentSHA256, storedEntry.newContentSHA256].compactMap { $0 })
            storedEntries[entryIndex] = ElfChangeLogEntry(
                id: storedEntry.id,
                date: storedEntry.date,
                path: storedEntry.path,
                renamedToPath: storedEntry.renamedToPath,
                operation: storedEntry.operation,
                previousContentSHA256: nil,
                newContentSHA256: nil,
                origin: storedEntry.origin,
                influencedBy: storedEntry.influencedBy,
                revertsEntryIdentifier: storedEntry.revertsEntryIdentifier,
                keepsNoUndoCopy: true,
                noUndoCopyReason: .credentialsFile
            )
        }
        try writeStoredEntries(storedEntries)
        for droppedContentSHA256 in droppedContentSHA256s {
            try? FileManager.default.removeItem(at: backupURL(forContentSHA256: droppedContentSHA256))
        }
    }

    /// The size of every kept backup, in bytes.
    func backupsByteCount() -> Int {
        let backupFileNames = (try? FileManager.default.contentsOfDirectory(atPath: backupsDirectory.path)) ?? []
        return backupFileNames.reduce(0) { byteCount, backupFileName in
            let backupFileSize = (try? FileManager.default.attributesOfItem(
                atPath: backupsDirectory.appendingPathComponent(backupFileName).path
            )[.size] as? Int) ?? 0
            return byteCount + backupFileSize
        }
    }

    // MARK: Storage

    /// Where a logged path is: inside the elf's folder ("files/a.md"), or a
    /// file in a folder the user granted (an absolute path, checked against
    /// the grants by the folder tools before it's ever logged).
    private func fileURL(forLoggedPath loggedPath: String) throws -> URL {
        guard loggedPath.hasPrefix("/") else { return try home.resolvedURLInsideHome(loggedPath) }
        // A logged path outside the elf's folder never points into elfhub's
        // own data — an undo can't be used to rewrite it.
        let elfhubDataFolderPath = ElfHome.resolvedPath(of: ElfHome.defaultElfhubDataDirectory)
        let resolvedLoggedPath = ElfHome.resolvedPath(of: URL(fileURLWithPath: loggedPath))
        guard !Self.isInsideElfhubData(resolvedLoggedPath, elfhubDataFolderPath: elfhubDataFolderPath),
              !Self.isInsideElfhubData(resolvedLoggedPath, elfhubDataFolderPath: ElfHome.resolvedPath(of: home.directory)) else {
            throw ElfChangeLogError.elfFolderGone
        }
        return URL(fileURLWithPath: resolvedLoggedPath)
    }

    /// Whether a change to this path keeps no copy of its text: a file of
    /// logins, tokens or keys (the same list whose values a protected save's
    /// card hides), so Undo history never holds credentials on disk.
    static func keepsNoUndoCopy(ofPath path: String) -> Bool {
        if ProtectedSavePlaces.credentialMasking(forPath: path) != nil { return true }
        // A link (or a folder link) to a credentials file under another name is judged where it lands.
        guard path.hasPrefix("/") || path.hasPrefix("~") else { return false }
        let resolvedPath = ElfHome.resolvedPath(of: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        return ProtectedSavePlaces.credentialMasking(forPath: resolvedPath) != nil
    }

    static func isInsideElfhubData(_ path: String, elfhubDataFolderPath: String) -> Bool {
        path == elfhubDataFolderPath || path.hasPrefix(elfhubDataFolderPath + "/")
    }

    /// A change never recreates an elf whose folder is gone — a worker still
    /// finishing after its elf was deleted, say.
    private func requireElfFolder() throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: home.directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ElfChangeLogError.elfFolderGone
        }
    }

    static func sha256(of content: Data) -> String {
        SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
    }

    private func backupURL(forContentSHA256 contentSHA256: String) -> URL {
        backupsDirectory.appendingPathComponent(contentSHA256)
    }

    /// Keeps a copy of `content` (once per content) and returns its hash.
    private func storeBackup(_ content: Data) throws -> String {
        let contentSHA256 = Self.sha256(of: content)
        let contentBackupURL = backupURL(forContentSHA256: contentSHA256)
        if !FileManager.default.fileExists(atPath: contentBackupURL.path) {
            try FileManager.default.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
            try content.write(to: contentBackupURL, options: .atomic)
        }
        return contentSHA256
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

    /// Oldest first, as stored. Lines that can't be read are skipped.
    private func readStoredEntries() -> [ElfChangeLogEntry] {
        guard let logText = try? String(contentsOf: logFileURL, encoding: .utf8) else { return [] }
        return logText
            .split(separator: "\n")
            .compactMap { logLine in try? Self.jsonDecoder.decode(ElfChangeLogEntry.self, from: Data(logLine.utf8)) }
    }

    /// Lines this build can't read (written by a newer version, say). Kept
    /// at the top of the log on every rewrite rather than pruned away.
    private func unreadableStoredLines() -> [String] {
        guard let logText = try? String(contentsOf: logFileURL, encoding: .utf8) else { return [] }
        return logText
            .split(separator: "\n")
            .filter { logLine in (try? Self.jsonDecoder.decode(ElfChangeLogEntry.self, from: Data(logLine.utf8))) == nil }
            .map(String.init)
    }

    private func writeStoredEntries(_ storedEntries: [ElfChangeLogEntry]) throws {
        try FileManager.default.createDirectory(at: home.appDataDirectory, withIntermediateDirectories: true)
        let preservedUnreadableLines = unreadableStoredLines()
        let logLines = try preservedUnreadableLines + storedEntries.map { storedEntry -> String in
            var entryWithoutDerivedFields = storedEntry
            entryWithoutDerivedFields.revertedByEntryIdentifier = nil
            return String(decoding: try Self.jsonEncoder.encode(entryWithoutDerivedFields), as: UTF8.self)
        }
        try Data((logLines.joined(separator: "\n") + (logLines.isEmpty ? "" : "\n")).utf8).write(to: logFileURL, options: .atomic)
    }

    private func appendEntry(_ entry: ElfChangeLogEntry) throws -> ElfChangeLogEntry {
        try FileManager.default.createDirectory(at: home.appDataDirectory, withIntermediateDirectories: true)
        let logLine = String(decoding: try Self.jsonEncoder.encode(entry), as: UTF8.self) + "\n"
        if let logFileHandle = try? FileHandle(forWritingTo: logFileURL) {
            defer { try? logFileHandle.close() }
            try logFileHandle.seekToEnd()
            try logFileHandle.write(contentsOf: Data(logLine.utf8))
        } else {
            try Data(logLine.utf8).write(to: logFileURL, options: .atomic)
        }
        NotificationCenter.default.post(name: Self.didRecordChangeNotification, object: nil, userInfo: [
            Self.changedElfDirectoryPathKey: home.directory.standardizedFileURL.path,
            Self.changedPathsKey: [entry.path] + [entry.renamedToPath].compactMap { $0 },
        ])
        return entry
    }

    // MARK: Change events

    /// Posted after each change is recorded (a tool's, a page edit, an Undo),
    /// so a view showing a file (a task's result page) reads it again.
    static let didRecordChangeNotification = Notification.Name("ElfChangeLogDidRecordChange")
    /// The changed Elf's folder, as a standardized path.
    static let changedElfDirectoryPathKey = "changedElfDirectoryPath"
    /// The logged paths the change touched (both of a rename's).
    static let changedPathsKey = "changedPaths"
}
