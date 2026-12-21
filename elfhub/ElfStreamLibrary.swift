//
//  ElfStreamLibrary.swift
//  elfhub
//
//  Every Elf's stream, one `ElfStreamStore` per Elf under
//  `Application Support/elfhub/Streams/<elf id>/` (in memory while "Save chats" is
//  off, in the unit-test host, or for a file a newer elfhub made). Stores open
//  lazily and off the main actor (opening checks the whole file), and each Elf's
//  work runs one step at a time in the order it was asked for, so a reply's
//  update never lands before its question, and a check of the safety mark sees
//  every mark asked for before it.
//
//  Switching "Save chats" moves the open streams: off, each becomes an in-memory
//  copy of the newest page it had (so the window stays in view) carrying its
//  safety mark; on, each opens its file again and writes there from then on.
//

import Combine
import CryptoKit
import Foundation
import os

nonisolated enum ElfStreamLibraryError: Error, Equatable {
    /// An Elf identifier that isn't a plain folder name ("", ".hidden", "a/b").
    case unusableElfIdentifier(String)
    /// The Elf's stream is being removed (the Elf was deleted): no new step is taken for it.
    case streamIsBeingRemoved(String)
    /// The Elf's stream was removed (the Elf was deleted) and no Elf of that identifier is on the roster: a late step
    /// would only open its store again and make its folder anew.
    case streamWasRemoved(String)
}

/// A one-line notice a stream shows the user about its storage.
nonisolated enum ElfStreamNotice: Equatable, Sendable {
    /// The stream's file couldn't be read, was copied aside, and a new one started.
    case damagedFileSetAside
    /// The stream's file was made by a newer elfhub: it is left as it is, and this stream lasts until quit.
    case keptInMemoryBecauseANewerElfhubMadeIt

    var message: String {
        switch self {
        case .damagedFileSetAside:
            return String(
                localized: "This conversation's saved history couldn't be read, so it was set aside and a new one started.",
                comment: "One-line notice in an Elf's conversation: its history file was damaged and copied aside."
            )
        case .keptInMemoryBecauseANewerElfhubMadeIt:
            return String(
                localized: "A newer elfhub saved this conversation, so it's left as it is and nothing new is saved until you update.",
                comment: "One-line notice in an Elf's conversation: its file is from a newer elfhub, so it isn't written."
            )
        }
    }
}

@MainActor
final class ElfStreamLibrary: ObservableObject {
    /// How many messages a page holds: the newest page when a stream opens, then one more each time the user scrolls up.
    nonisolated static let pageSize = 60

    @Published private(set) var savesChats: Bool
    /// What each stream has to tell the user about its storage, by Elf.
    @Published private(set) var noticeByElfIdentifier: [String: ElfStreamNotice] = [:]

    /// Nil: every stream lives in memory, whatever "Save chats" says (the unit-test host).
    let streamsDirectoryURL: URL?
    private let now: @Sendable () -> Date

    /// Each Elf's store, opening or open.
    private var storeOpeningByElfIdentifier: [String: Task<ElfStreamStore, Error>] = [:]
    /// The last step asked of each Elf's stream; the next one waits for it.
    private var lastStepByElfIdentifier: [String: Task<Void, Never>] = [:]
    /// A relaunch starts a new session once per Elf per launch, when its stream first opens, never when it reopens
    /// after "Save chats" changed (that would clear the safety mark of a session still going).
    private var elfIdentifiersWhoseRelaunchSessionStarted: Set<String> = []
    /// Elfs whose file a newer elfhub made: their stream stays in memory, whatever "Save chats" says, until quit.
    private var elfIdentifiersKeptInMemory: Set<String> = []
    /// Elfs whose stream is being removed: a step asked for meanwhile is refused, so it can't open the store again or
    /// write into the folder as it goes.
    private var elfIdentifiersWhoseStreamIsBeingRemoved: Set<String> = []
    /// Elfs whose stream was removed this launch: never opened again (a late reply write, summarizer or memory keeper
    /// step would make the folder anew) until an Elf with the same identifier is on the roster again (made anew).
    private var removedElfIdentifiers: Set<String> = []

    /// Whether an Elf is on the roster now; set by the chat (`TextChatViewModel`). Nil: no Elf counts as on it.
    var isElfOnTheRoster: ((String) -> Bool)?

    /// The guided tour's own stream: in memory only, discarded when the tour ends or is left. A space never appears in an Elf's identifier (a
    /// slug of its name, `ElfNameRules.uniqueIdentifier`), so no Elf's stream can be taken for it.
    nonisolated static let guidedTourStreamIdentifier = "guided tour"
    /// Streams that never touch the disk.
    private let temporaryStreamIdentifiers: Set<String> = [guidedTourStreamIdentifier]

    nonisolated static var defaultStreamsDirectoryURL: URL? {
        // The unit-test host never opens the real streams.
        if CompanionManager.isRunningUnitTests { return nil }
        let applicationSupportDirectoryURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return applicationSupportDirectoryURL
            .appendingPathComponent("elfhub", isDirectory: true)
            .appendingPathComponent("Streams", isDirectory: true)
    }

    init(streamsDirectoryURL: URL?, savesChats: Bool, now: @escaping @Sendable () -> Date = { Date() }) {
        self.streamsDirectoryURL = streamsDirectoryURL
        self.savesChats = savesChats
        self.now = now
    }

    // MARK: Identity

    /// The identifier the rest of elfhub knows an Elf's stream by (approval cards, paused screen work, a task's origin,
    /// the turn's screen gate): the same for the same Elf in every launch, different for every Elf.
    nonisolated static func conversationIdentifier(forElf elfIdentifier: String) -> UUID {
        let digest = SHA256.hash(data: Data("elfhub-elf-stream:\(elfIdentifier)".utf8))
        var uuidBytes = Array(digest.prefix(16))
        // Marked as a name-based UUID (version 5 layout, RFC 4122 variant), so it never looks like a random one.
        uuidBytes[6] = (uuidBytes[6] & 0x0F) | 0x50
        uuidBytes[8] = (uuidBytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            uuidBytes[0], uuidBytes[1], uuidBytes[2], uuidBytes[3], uuidBytes[4], uuidBytes[5], uuidBytes[6], uuidBytes[7],
            uuidBytes[8], uuidBytes[9], uuidBytes[10], uuidBytes[11], uuidBytes[12], uuidBytes[13], uuidBytes[14], uuidBytes[15]
        ))
    }

    /// Whether an Elf identifier can name a folder of its own (no path in it, nothing hidden).
    nonisolated static func isUsableElfIdentifier(_ elfIdentifier: String) -> Bool {
        !elfIdentifier.isEmpty
            && !elfIdentifier.hasPrefix(".")
            && !elfIdentifier.contains("/")
            && !elfIdentifier.contains(":")
            && elfIdentifier.rangeOfCharacter(from: .controlCharacters) == nil
    }

    // MARK: Where an Elf's files go

    /// The folder for an Elf's stream while it is saved to disk; nil while it lives in memory.
    func streamDirectoryURL(forElf elfIdentifier: String) -> URL? {
        guard savesChats,
              !elfIdentifiersKeptInMemory.contains(elfIdentifier),
              !temporaryStreamIdentifiers.contains(elfIdentifier),
              Self.isUsableElfIdentifier(elfIdentifier),
              let streamsDirectoryURL else { return nil }
        return streamsDirectoryURL.appendingPathComponent(elfIdentifier, isDirectory: true)
    }

    /// Where a message's files go (`Attachments/<message id>/`), so deleting the message or clearing the stream
    /// takes them; nil while the stream lives in memory.
    func attachmentsDirectoryURL(forElf elfIdentifier: String) -> URL? {
        streamDirectoryURL(forElf: elfIdentifier)?.appendingPathComponent("Attachments", isDirectory: true)
    }

    /// Where a reply's kept lesson goes (`Lessons/<message id>/`); nil while the stream lives in memory.
    func lessonsDirectoryURL(forElf elfIdentifier: String) -> URL? {
        streamDirectoryURL(forElf: elfIdentifier)?.appendingPathComponent("Lessons", isDirectory: true)
    }

    /// Every Elf folder under Streams that has one of these subfolders, for measuring or deleting all of a kind of file.
    func everyStreamSubfolderURL(named subfolderName: String) -> [URL] {
        guard let streamsDirectoryURL else { return [] }
        let elfFolderURLs = (try? FileManager.default.contentsOfDirectory(
            at: streamsDirectoryURL,
            includingPropertiesForKeys: [.isDirectoryKey]
        )) ?? []
        return elfFolderURLs
            .map { $0.appendingPathComponent(subfolderName, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Every stream there is: the folders under Streams (an Elf on the roster or not) and the stores open this launch
    /// (in memory while "Save chats" is off). Not the tour's, which is no Elf's.
    func everyStreamIdentifier() -> [String] {
        var streamIdentifiers = Set(storeOpeningByElfIdentifier.keys)
        if let streamsDirectoryURL {
            let elfFolderURLs = (try? FileManager.default.contentsOfDirectory(
                at: streamsDirectoryURL,
                includingPropertiesForKeys: [.isDirectoryKey]
            )) ?? []
            for elfFolderURL in elfFolderURLs where (try? elfFolderURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                streamIdentifiers.insert(elfFolderURL.lastPathComponent)
            }
        }
        return streamIdentifiers
            .filter { Self.isUsableElfIdentifier($0) && !temporaryStreamIdentifiers.contains($0) }
            .sorted()
    }

    // MARK: Stores

    /// The Elf's store, opened the first time it's asked for. A file from a newer elfhub is left untouched and the Elf
    /// gets an in-memory store with a notice; a damaged file set aside gets a notice too.
    func store(forElf elfIdentifier: String) async throws -> ElfStreamStore {
        try await storeOpening(forElf: elfIdentifier).value
    }

    private func storeOpening(forElf elfIdentifier: String) throws -> Task<ElfStreamStore, Error> {
        guard Self.isUsableElfIdentifier(elfIdentifier) else { throw ElfStreamLibraryError.unusableElfIdentifier(elfIdentifier) }
        if let storeOpening = storeOpeningByElfIdentifier[elfIdentifier] { return storeOpening }
        if removedElfIdentifiers.contains(elfIdentifier) {
            guard isElfOnTheRoster?(elfIdentifier) == true else { throw ElfStreamLibraryError.streamWasRemoved(elfIdentifier) }
            removedElfIdentifiers.remove(elfIdentifier)
        }
        let storeOpening = openStore(forElf: elfIdentifier, carryingFrom: nil)
        storeOpeningByElfIdentifier[elfIdentifier] = storeOpening
        return storeOpening
    }

    /// Opens the Elf's store where it belongs now. With `previousStore`, the stream is moving between disk and memory:
    /// into memory it takes the newest page along, and either way the safety mark of the session going on comes too.
    private func openStore(forElf elfIdentifier: String, carryingFrom previousStoreOpening: Task<ElfStreamStore, Error>?) -> Task<ElfStreamStore, Error> {
        let location: ElfStreamLocation = streamDirectoryURL(forElf: elfIdentifier).map { .onDisk(directoryURL: $0) } ?? .inMemory
        let startsRelaunchSession = !elfIdentifiersWhoseRelaunchSessionStarted.contains(elfIdentifier)
        elfIdentifiersWhoseRelaunchSessionStarted.insert(elfIdentifier)
        let now = now
        return Task { [weak self] in
            let openedStore = try await Task.detached(priority: .userInitiated) { () -> (store: ElfStreamStore, fileIsNewer: Bool) in
                do {
                    return (try ElfStreamStore(elfIdentifier: elfIdentifier, location: location, now: now), false)
                } catch ElfStreamSchemaError.createdByANewerVersion {
                    return (try ElfStreamStore(elfIdentifier: elfIdentifier, location: .inMemory, now: now), true)
                }
            }.value
            if openedStore.fileIsNewer {
                self?.elfIdentifiersKeptInMemory.insert(elfIdentifier)
                self?.noticeByElfIdentifier[elfIdentifier] = .keptInMemoryBecauseANewerElfhubMadeIt
            }
            if await openedStore.store.takeDamagedNotice() {
                self?.noticeByElfIdentifier[elfIdentifier] = .damagedFileSetAside
            }

            if let previousStoreOpening, let previousStore = try? await previousStoreOpening.value {
                try await Self.carry(from: previousStore, to: openedStore.store, copyingNewestPage: location.isInMemory)
            } else if startsRelaunchSession {
                try await openedStore.store.startNewSessionAfterRelaunch()
            }
            return openedStore.store
        }
    }

    /// Moving a stream: into memory, its newest page is copied so it stays in view (marked turns stay marked); the
    /// session going on keeps its safety mark either way. Copied messages all join the new store's one session, which
    /// is then marked whenever anything copied or the session was: never less marked than before.
    private static func carry(from previousStore: ElfStreamStore, to newStore: ElfStreamStore, copyingNewestPage: Bool) async throws {
        let previousSession = try await previousStore.currentSession()
        var markedMessageIdentifiers: [UUID] = []
        if copyingNewestPage {
            for copiedRecord in try await previousStore.newestMessages(limit: pageSize) {
                try await newStore.append(copiedRecord.message)
                if copiedRecord.turnReadOutsideContent {
                    markedMessageIdentifiers.append(copiedRecord.message.id)
                }
            }
            // The file is left settled now, at the switch: its connection closes whenever it is let go, and that must
            // not write the log into the file later, while saving is off. A fold that fails (a read or write error
            // on the disk) doesn't stop the move: the stream still moves to memory and its safety mark comes along.
            do {
                try await previousStore.foldWriteAheadLogIntoTheFile()
            } catch {
                companionLogger.error("A stream's log couldn't be folded into its file when Save chats went off: \(error.localizedDescription, privacy: .public)")
            }
        }
        guard previousSession.hasReadOutsideContent || !markedMessageIdentifiers.isEmpty else { return }
        // A copied turn marked in an earlier session carries no kinds of its own: it counts as a file, as an unknown kind does.
        let carriedKinds = previousSession.outsideContentKindsRead.isEmpty ? [.file] : previousSession.outsideContentKindsRead
        try await newStore.markTurnReadOutsideContent(messageIdentifiers: markedMessageIdentifiers, kinds: carriedKinds)
    }

    // MARK: Steps, one at a time per Elf

    /// Runs `step` on the Elf's store after every step asked for before it, and returns what it returns.
    func perform<StepResult: Sendable>(
        onStreamOf elfIdentifier: String,
        _ step: @escaping @Sendable (ElfStreamStore) async throws -> StepResult
    ) async throws -> StepResult {
        try await scheduleStep(onStreamOf: elfIdentifier, step).value
    }

    /// As `perform`, handing back the step's task at once: it has its place in line before this returns, so a caller
    /// can ask for several steps in order and await what they return later.
    func schedule<StepResult: Sendable>(
        onStreamOf elfIdentifier: String,
        _ step: @escaping @Sendable (ElfStreamStore) async throws -> StepResult
    ) throws -> Task<StepResult, Error> {
        try scheduleStep(onStreamOf: elfIdentifier, step)
    }

    /// As `perform`, without waiting: a failure is logged (a write the user can't fix from here). The step takes its
    /// place in line now, before this returns, so a `perform` asked for right after runs after it.
    func enqueue(onStreamOf elfIdentifier: String, _ step: @escaping @Sendable (ElfStreamStore) async throws -> Void) {
        do {
            let stepTask = try scheduleStep(onStreamOf: elfIdentifier, step)
            Task {
                do {
                    try await stepTask.value
                } catch {
                    companionLogger.error("An Elf's stream couldn't be written: \(error.localizedDescription, privacy: .public)")
                }
            }
        } catch {
            companionLogger.error("An Elf's stream couldn't be opened: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Puts `step` in line for the Elf's stream, synchronously, so steps run in the order they were asked for.
    private func scheduleStep<StepResult: Sendable>(
        onStreamOf elfIdentifier: String,
        _ step: @escaping @Sendable (ElfStreamStore) async throws -> StepResult
    ) throws -> Task<StepResult, Error> {
        guard !elfIdentifiersWhoseStreamIsBeingRemoved.contains(elfIdentifier) else {
            throw ElfStreamLibraryError.streamIsBeingRemoved(elfIdentifier)
        }
        let storeOpening = try storeOpening(forElf: elfIdentifier)
        let previousStep = lastStepByElfIdentifier[elfIdentifier]
        let stepTask = Task { () throws -> StepResult in
            await previousStep?.value
            return try await step(try await storeOpening.value)
        }
        lastStepByElfIdentifier[elfIdentifier] = Task { _ = try? await stepTask.value }
        return stepTask
    }

    /// Waits until every step asked of the Elf's stream so far has run.
    func waitForQueuedSteps(ofElf elfIdentifier: String) async {
        _ = try? await perform(onStreamOf: elfIdentifier) { _ in () }
    }

    // MARK: Removing and switching

    /// Deletes the Elf's stream and its folder (the Elf is gone). From the start, no new step is taken for it (one asked
    /// for meanwhile throws `streamIsBeingRemoved`, and one asked for later `streamWasRemoved`, until an Elf with the
    /// same identifier is on the roster again); the steps already asked for run to their end, then the store is closed,
    /// so nothing is open on the file, and the folder is removed.
    func removeStream(forElf elfIdentifier: String) async throws {
        guard Self.isUsableElfIdentifier(elfIdentifier) else { throw ElfStreamLibraryError.unusableElfIdentifier(elfIdentifier) }
        removedElfIdentifiers.insert(elfIdentifier)
        elfIdentifiersWhoseStreamIsBeingRemoved.insert(elfIdentifier)
        defer { elfIdentifiersWhoseStreamIsBeingRemoved.remove(elfIdentifier) }
        let removedStoreOpening = storeOpeningByElfIdentifier[elfIdentifier]
        await lastStepByElfIdentifier[elfIdentifier]?.value
        storeOpeningByElfIdentifier[elfIdentifier] = nil
        lastStepByElfIdentifier[elfIdentifier] = nil
        noticeByElfIdentifier[elfIdentifier] = nil
        if let removedStore = try? await removedStoreOpening?.value {
            await removedStore.close()
        }
        if let streamsDirectoryURL {
            let elfFolderURL = streamsDirectoryURL.appendingPathComponent(elfIdentifier, isDirectory: true)
            if FileManager.default.fileExists(atPath: elfFolderURL.path) {
                try FileManager.default.removeItem(at: elfFolderURL)
            }
        }
    }

    // MARK: Deleting what the user asked to delete

    /// Deletes one message of the Elf's stream, with its files. While the stream is a copy in memory ("Save chats" off),
    /// the message goes from what an earlier launch saved too, or it would come back when Save chats goes on again.
    func deleteMessage(identifier messageIdentifier: UUID, inStreamOf elfIdentifier: String) async throws {
        let savedStreamFolderURL = savedStreamFolderNotInUse(forElf: elfIdentifier)
        let now = now
        try await perform(onStreamOf: elfIdentifier) { store in
            if let savedStreamFolderURL {
                try await Self.changeSavedStream(inFolder: savedStreamFolderURL, elfIdentifier: elfIdentifier, now: now) { savedStore in
                    try await savedStore.deleteMessage(identifier: messageIdentifier)
                }
            }
            try await store.deleteMessage(identifier: messageIdentifier)
        }
    }

    /// Clears the Elf's history: all of it (`cutoff` nil) or what's older. While the stream is a copy in memory ("Save
    /// chats" off), what an earlier launch saved is cleared too: all of it by removing the Elf's folder under Streams
    /// (as Delete all chats does), older messages in the saved file itself.
    func clearHistory(ofElf elfIdentifier: String, olderThan cutoff: Date?) async throws {
        let savedStreamFolderURL = savedStreamFolderNotInUse(forElf: elfIdentifier)
        let now = now
        try await perform(onStreamOf: elfIdentifier) { store in
            if let savedStreamFolderURL {
                if cutoff == nil {
                    try FileManager.default.removeItem(at: savedStreamFolderURL)
                } else {
                    try await Self.changeSavedStream(inFolder: savedStreamFolderURL, elfIdentifier: elfIdentifier, now: now) { savedStore in
                        try await savedStore.clearHistory(olderThan: cutoff)
                    }
                }
            }
            try await store.clearHistory(olderThan: cutoff)
        }
    }

    /// The Elf's folder under Streams while its stream isn't written there ("Save chats" off) and an earlier launch saved
    /// something in it; nil otherwise (the stream on its file is changed by the step itself). Never a newer elfhub's
    /// file, which is left as it is, nor the tour's, which is never on disk.
    private func savedStreamFolderNotInUse(forElf elfIdentifier: String) -> URL? {
        guard let streamsDirectoryURL,
              Self.isUsableElfIdentifier(elfIdentifier),
              !temporaryStreamIdentifiers.contains(elfIdentifier),
              !elfIdentifiersKeptInMemory.contains(elfIdentifier),
              streamDirectoryURL(forElf: elfIdentifier) == nil else { return nil }
        let elfFolderURL = streamsDirectoryURL.appendingPathComponent(elfIdentifier, isDirectory: true)
        return FileManager.default.fileExists(atPath: elfFolderURL.path) ? elfFolderURL : nil
    }

    /// Opens the saved stream in this folder on its own, briefly (never kept, never the store the Elf talks through),
    /// applies the change, and closes it. A folder without a saved database is left alone.
    nonisolated private static func changeSavedStream(
        inFolder savedStreamFolderURL: URL,
        elfIdentifier: String,
        now: @escaping @Sendable () -> Date,
        change: (ElfStreamStore) async throws -> Void
    ) async throws {
        let databaseFileURL = savedStreamFolderURL.appendingPathComponent(ElfStreamStore.databaseFileName)
        guard FileManager.default.fileExists(atPath: databaseFileURL.path) else { return }
        let savedStore = try ElfStreamStore(elfIdentifier: elfIdentifier, location: .onDisk(directoryURL: savedStreamFolderURL), now: now)
        do {
            try await change(savedStore)
        } catch {
            await savedStore.close()
            throw error
        }
        await savedStore.close()
    }

    // MARK: The tour's temporary stream

    /// The guided tour's own stream (`guidedTourStreamIdentifier`): in memory only, never listed among the Elfs'
    /// streams nor searched with them. It lasts until `discardTemporaryStore()`, so the next tour starts empty.
    func temporaryStore() async throws -> ElfStreamStore {
        try await store(forElf: Self.guidedTourStreamIdentifier)
    }

    /// The tour ended or was left: once the steps asked of its stream have run, its store is closed and forgotten (it
    /// was never on disk). A step asked for meanwhile is refused, as for a removed stream; the next step or
    /// `temporaryStore()` opens a new, empty one.
    func discardTemporaryStore() async {
        let temporaryStreamIdentifier = Self.guidedTourStreamIdentifier
        elfIdentifiersWhoseStreamIsBeingRemoved.insert(temporaryStreamIdentifier)
        defer { elfIdentifiersWhoseStreamIsBeingRemoved.remove(temporaryStreamIdentifier) }
        let discardedStoreOpening = storeOpeningByElfIdentifier[temporaryStreamIdentifier]
        await lastStepByElfIdentifier[temporaryStreamIdentifier]?.value
        storeOpeningByElfIdentifier[temporaryStreamIdentifier] = nil
        lastStepByElfIdentifier[temporaryStreamIdentifier] = nil
        noticeByElfIdentifier[temporaryStreamIdentifier] = nil
        if let discardedStore = try? await discardedStoreOpening?.value {
            await discardedStore.close()
        }
    }

    /// Settings › Delete all chats: every stream on this Mac emptied, whatever "Save chats" says. A store open this
    /// launch is cleared through itself (rows, search index, summary, attachment and lesson folders), after the steps
    /// asked of it; then every folder under Streams whose stream isn't open on its file — an Elf off the roster, every
    /// Elf while "Save chats" is off, a newer elfhub's file — is removed whole. False when something couldn't be
    /// removed (the rest still goes).
    func clearEveryStream() async -> Bool {
        var everythingWasCleared = true
        for streamIdentifier in everyStreamIdentifier() {
            if storeOpeningByElfIdentifier[streamIdentifier] != nil {
                do {
                    try await perform(onStreamOf: streamIdentifier) { store in
                        try await store.clearHistory(olderThan: nil)
                    }
                } catch {
                    companionLogger.error("An Elf's stream couldn't be cleared: \(error.localizedDescription, privacy: .public)")
                    everythingWasCleared = false
                }
            }
            let isOpenOnItsFile = storeOpeningByElfIdentifier[streamIdentifier] != nil && streamDirectoryURL(forElf: streamIdentifier) != nil
            guard !isOpenOnItsFile, let streamsDirectoryURL else { continue }
            let elfFolderURL = streamsDirectoryURL.appendingPathComponent(streamIdentifier, isDirectory: true)
            guard FileManager.default.fileExists(atPath: elfFolderURL.path) else { continue }
            do {
                try FileManager.default.removeItem(at: elfFolderURL)
            } catch {
                companionLogger.error("An Elf's stream folder couldn't be removed: \(error.localizedDescription, privacy: .public)")
                everythingWasCleared = false
            }
        }
        return everythingWasCleared
    }

    /// "Save chats" changed. Off: every open stream becomes an in-memory copy of its newest page, and new ones open in
    /// memory; nothing more touches the disk. On: every stream opens its file again and writes there from then on (what
    /// was said while it was off is not written). Each move runs after the steps already asked of that stream.
    func setSavesChats(_ savesChats: Bool) {
        guard savesChats != self.savesChats else { return }
        self.savesChats = savesChats
        for (elfIdentifier, previousStoreOpening) in storeOpeningByElfIdentifier
        where !elfIdentifiersKeptInMemory.contains(elfIdentifier) && !temporaryStreamIdentifiers.contains(elfIdentifier) {
            let previousStep = lastStepByElfIdentifier[elfIdentifier]
            let waitingPreviousStoreOpening = Task { () throws -> ElfStreamStore in
                await previousStep?.value
                return try await previousStoreOpening.value
            }
            let movedStoreOpening = openStore(forElf: elfIdentifier, carryingFrom: waitingPreviousStoreOpening)
            storeOpeningByElfIdentifier[elfIdentifier] = movedStoreOpening
            lastStepByElfIdentifier[elfIdentifier] = Task { _ = try? await movedStoreOpening.value }
        }
    }

    // MARK: Searching

    /// The matches in these Elfs' streams, newest first, at most `limit`. An Elf whose stream can't be opened adds none.
    func search(words: String, elfIdentifiers: [String], limit: Int) async -> [ElfStreamSearchHit] {
        var everyHit: [ElfStreamSearchHit] = []
        for elfIdentifier in elfIdentifiers {
            let elfsHits = (try? await perform(onStreamOf: elfIdentifier) { store in
                try await store.search(words: words, limit: limit)
            }) ?? []
            everyHit += elfsHits
        }
        return Array(everyHit.sorted { $0.createdAt > $1.createdAt }.prefix(max(0, limit)))
    }
}

private extension ElfStreamLocation {
    var isInMemory: Bool {
        if case .inMemory = self { return true }
        return false
    }
}
