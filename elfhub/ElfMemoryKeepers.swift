//
//  ElfMemoryKeepers.swift
//  elfhub
//
//  Every Elf keeps its own memory. The main Elf's keeper is CompanionManager's
//  (its page shows it); this keeps one for each other Elf on the roster,
//  made when the Elf appears and stopped when it goes, each folding only its
//  own Elf's stream into that Elf's own user.md (MainElfMemoryKeeper's rules:
//  quotes only from the user's own words, through the Elf's change log).
//  Started only outside the unit-test host, by CompanionManager.
//
//  ElfMemorySessionReader reads a stream for a keeper: the newest sessions,
//  each whole or not at all, so no session is folded from a part of it.
//

import Foundation

/// Reads an Elf's stream as its memory keeper folds it: one chat per session, every message of it.
enum ElfMemorySessionReader {
    /// How many of the newest sessions a keeper looks at; it folds only those of the last two weeks on its own.
    static let newestSessionCountRead = 60
    /// A session with more messages than this is left out rather than read in part.
    static let maximumMessagesPerSession = 400

    /// The Elf's newest sessions, oldest first, each read whole; a session too long to read whole is left out.
    @MainActor
    static func chats(ofElfWithIdentifier elfIdentifier: String, streamLibrary: ElfStreamLibrary) async -> [MainElfMemoryChat] {
        let sessionCountRead = newestSessionCountRead
        let messageLimit = maximumMessagesPerSession
        guard let sessionRecords = try? await streamLibrary.perform(onStreamOf: elfIdentifier, { store in
            var recordsOfWholeSessions: [[ElfStreamMessageRecord]] = []
            for session in try await store.newestSessionsWithMessages(limit: sessionCountRead).reversed() {
                guard let wholeSessionRecords = try await store.wholeSession(session.identifier, limit: messageLimit) else { continue }
                recordsOfWholeSessions.append(wholeSessionRecords)
            }
            return recordsOfWholeSessions
        }) else { return [] }
        return sessionRecords.flatMap { MainElfMemoryChat.chats(bySessionFrom: $0) }
    }
}

/// The memory keepers of every Elf but the main one, kept in step with the roster.
@MainActor
final class ElfMemoryKeepers {
    private let makeKeeper: (String) -> MainElfMemoryKeeper
    private(set) var keepersByElfIdentifier: [String: MainElfMemoryKeeper] = [:]
    private var isStarted = false

    /// `makeKeeper`: a keeper for the Elf with that identifier, reading its own stream and asking its own model.
    init(makeKeeper: @escaping (String) -> MainElfMemoryKeeper) {
        self.makeKeeper = makeKeeper
    }

    /// Starts a keeper for each Elf on the roster but the main one; `keepUpWithRoster` keeps it so afterwards.
    func start(elfIdentifiers: [String]) {
        isStarted = true
        keepUpWithRoster(elfIdentifiers: elfIdentifiers)
    }

    /// A keeper for each Elf newly on the roster (started), and none for an Elf that is gone (stopped and let go).
    func keepUpWithRoster(elfIdentifiers: [String]) {
        let otherElfIdentifiers = Set(elfIdentifiers.filter { $0 != ElfManager.mainElfIdentifier })
        for goneElfIdentifier in Set(keepersByElfIdentifier.keys).subtracting(otherElfIdentifiers) {
            keepersByElfIdentifier[goneElfIdentifier]?.stop()
            keepersByElfIdentifier[goneElfIdentifier] = nil
        }
        for newElfIdentifier in otherElfIdentifiers.subtracting(keepersByElfIdentifier.keys) {
            let keeper = makeKeeper(newElfIdentifier)
            keepersByElfIdentifier[newElfIdentifier] = keeper
            if isStarted { keeper.start() }
        }
    }

    func stop() {
        isStarted = false
        for keeper in keepersByElfIdentifier.values { keeper.stop() }
    }
}
