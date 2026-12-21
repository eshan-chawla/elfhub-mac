//
//  ElfStreamStore.swift
//  elfhub
//
//  One Elf's stream: every message it has ever had with the user, in the order they
//  happened, in a SQLite file of its own (`Streams/<elf id>/stream.sqlite`, or in
//  memory while "Save chats" is off). The store owns the database, the sessions that
//  carry the "read outside content" safety mark, the running summary of the older
//  part, full-text search and paging, and what happens to a file that is damaged.
//  Nothing here talks to a model or to the view: it is the storage the stream view
//  model, the summarizer and the recall tool are built on.
//
//  A session is a run of messages with no gap of `ElfStreamSessionRule.quietGap` or
//  more; a relaunch starts one too. The clock for that is the store's own `now`, read
//  when a message is appended, not the message's `createdAt`, which is only what the
//  bubble shows.
//

import Foundation

// MARK: - Values

/// Where a stream lives: a folder of its own (the database, `Attachments/`, `Lessons/`), or only in memory.
nonisolated enum ElfStreamLocation: Sendable {
    case onDisk(directoryURL: URL)
    case inMemory
}

nonisolated enum ElfStreamSessionRule {
    /// A message that comes this long after the last activity starts a new session (and so clears the safety mark).
    static let quietGap: TimeInterval = 30 * 60
}

/// A run of messages with no long gap. The safety mark ("something from outside was read") belongs to the session.
nonisolated struct ElfStreamSession: Equatable, Sendable {
    let identifier: UUID
    let startedAt: Date
    var lastActivityAt: Date
    /// What was read from outside in this session (a page, a file, the screen...).
    var outsideContentKindsRead: Set<ElfChangeLogEntry.Influence>
    var hasReadOutsideContent: Bool
}

/// A message as the store keeps it: the message itself, where it stands in the stream and in which session.
nonisolated struct ElfStreamMessageRecord: Equatable, Sendable {
    /// The message's place in the stream; only ever grows, and is never handed out twice.
    let sequence: Int64
    let sessionIdentifier: UUID
    /// The turn this message belongs to read something from outside (set on its question and its reply).
    var turnReadOutsideContent: Bool
    var message: StoredChatMessage
}

/// The running summary of the older part of a stream.
nonisolated struct ElfStreamSummary: Equatable, Sendable {
    var text: String
    /// Messages up to and including this sequence are folded into the text.
    var coversThroughSequence: Int64
    var updatedAt: Date
    var wasEditedByUser: Bool
    /// A message it covers was deleted or cleared, so it is rebuilt from what is left at the next fold.
    var isStale: Bool
}

nonisolated enum ElfStreamStoreError: Error, Equatable {
    /// The message is gone but a folder belonging to it could not be removed.
    case couldNotRemoveFiles(path: String, reason: String)
}

// MARK: - The store

actor ElfStreamStore {
    nonisolated let elfIdentifier: String

    private let database: SQLiteDatabase
    private let now: @Sendable () -> Date
    private let streamDirectoryURL: URL?
    private var damagedNoticeIsPending: Bool

    /// The file name inside a stream's folder.
    nonisolated static let databaseFileName = "stream.sqlite"
    /// SQLite's own side files of a database in WAL mode.
    private static let databaseSideFileSuffixes = ["-wal", "-shm"]
    /// What follows the database's name in a damaged copy's (`stream.sqlite.damaged-<date>`).
    private static let damagedCopyNameInfix = ".damaged-"

    /// Where `ChatAttachmentStore` keeps this stream's files, one folder per message; nil while the stream is only in memory.
    nonisolated var attachmentsDirectoryURL: URL? {
        streamDirectoryURL?.appendingPathComponent("Attachments", isDirectory: true)
    }

    /// Where kept lessons live, one folder per message; nil while the stream is only in memory.
    nonisolated var lessonsDirectoryURL: URL? {
        streamDirectoryURL?.appendingPathComponent("Lessons", isDirectory: true)
    }

    /// Opens the stream, making its folder and tables when they are new. A file that can't be read as a database (not a
    /// database, a corrupt page, tables that aren't ours, or an integrity check that fails) is copied aside as
    /// `stream.sqlite.damaged-<date>` (with its -wal and -shm), never written over, and a new database is started;
    /// `takeDamagedNotice()` says so once. A file made by a newer elfhub is not damaged: it is refused with
    /// `ElfStreamSchemaError.createdByANewerVersion` and left exactly as it is.
    init(
        elfIdentifier: String,
        location: ElfStreamLocation,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        self.elfIdentifier = elfIdentifier
        self.now = now

        switch location {
        case .inMemory:
            let memoryDatabase = try SQLiteDatabase(location: .inMemory)
            try ElfStreamSchema.migrate(memoryDatabase)
            database = memoryDatabase
            streamDirectoryURL = nil
            damagedNoticeIsPending = false
        case let .onDisk(directoryURL):
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let databaseFileURL = directoryURL.appendingPathComponent(Self.databaseFileName)
            let opening = try Self.openDatabaseFile(at: databaseFileURL, now: now())
            // A deleted message must be gone from the file, not just unlisted: freed pages are overwritten with zeros.
            // This is a setting of the connection, not of the file, so it is asked for at every open.
            try opening.database.execute("PRAGMA secure_delete = ON")
            database = opening.database
            streamDirectoryURL = directoryURL
            damagedNoticeIsPending = opening.hadToSetAsideADamagedFile
        }
    }

    /// True once after a damaged file was set aside at open, so the stream can tell the user in a line; false afterwards.
    func takeDamagedNotice() -> Bool {
        let wasPending = damagedNoticeIsPending
        damagedNoticeIsPending = false
        return wasPending
    }

    // MARK: Writing messages

    /// Adds a message at the end of the stream. It joins the current session, or starts a new one when the last activity
    /// was `ElfStreamSessionRule.quietGap` or more ago. A message whose identifier is already in the stream is refused.
    @discardableResult
    func append(_ message: StoredChatMessage) throws -> ElfStreamMessageRecord {
        let appendMoment = now()
        let payloadJSON = try Self.payloadJSON(of: message)
        return try database.inTransaction {
            let session = try sessionForActivity(at: appendMoment)
            try database.execute(
                """
                INSERT INTO messages (identifier, created_at, role, input_source, text, payload_json, session_identifier)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    .text(message.id.uuidString),
                    .real(message.createdAt.timeIntervalSince1970),
                    .text(message.role.rawValue),
                    .text(message.inputSource.rawValue),
                    .text(message.text),
                    .text(payloadJSON),
                    .text(session.identifier.uuidString),
                ]
            )
            let sequence = database.lastInsertedRowIdentifier
            try database.execute(
                "UPDATE sessions SET last_activity_at = MAX(last_activity_at, ?) WHERE identifier = ?",
                [.real(appendMoment.timeIntervalSince1970), .text(session.identifier.uuidString)]
            )
            return ElfStreamMessageRecord(
                sequence: sequence,
                sessionIdentifier: session.identifier,
                turnReadOutsideContent: false,
                message: message
            )
        }
    }

    /// Saves a message's new content (a reply that has grown, a lesson that was kept). A message that is no longer in the
    /// stream is left gone: a reply still streaming into a message the user just deleted must not bring it back.
    ///
    /// The search index is only touched when the text itself changed, so call this when there is something new to say, not
    /// for every streamed word. An update is activity of its session when the message is the newest in the stream (a turn
    /// in progress keeps its session alive, however long it was silent before this update), or when its session is still
    /// live; an update to an older message of a session that has already lapsed never revives it.
    func update(_ message: StoredChatMessage) throws {
        let updateMoment = now()
        let payloadJSON = try Self.payloadJSON(of: message)
        try database.inTransaction {
            let existingRows = try database.rows(
                "SELECT sequence, text, session_identifier FROM messages WHERE identifier = ?",
                [.text(message.id.uuidString)]
            )
            guard let existingRow = existingRows.first, let sequence = existingRow.int64("sequence") else { return }

            let textChanged = existingRow.string("text") != message.text
            if textChanged {
                try database.execute(
                    "UPDATE messages SET text = ?, input_source = ?, payload_json = ? WHERE sequence = ?",
                    [.text(message.text), .text(message.inputSource.rawValue), .text(payloadJSON), .integer(sequence)]
                )
                // Words that were folded into the summary changed under it.
                try database.execute(
                    "UPDATE summary SET is_stale = 1 WHERE covers_through_sequence >= ?",
                    [.integer(sequence)]
                )
            } else {
                // `text` is left out of the statement on purpose: naming it would rewrite the message's index entry.
                try database.execute(
                    "UPDATE messages SET input_source = ?, payload_json = ? WHERE sequence = ?",
                    [.text(message.inputSource.rawValue), .text(payloadJSON), .integer(sequence)]
                )
            }

            let newestSequenceRows = try database.rows("SELECT MAX(sequence) AS newest_sequence FROM messages")
            let messageIsTheNewestInTheStream = newestSequenceRows.first?.int64("newest_sequence") == sequence
            if let latestSession = try latestSession(),
               latestSession.identifier.uuidString == existingRow.string("session_identifier"),
               messageIsTheNewestInTheStream
                   || updateMoment.timeIntervalSince(latestSession.lastActivityAt) < ElfStreamSessionRule.quietGap {
                try database.execute(
                    "UPDATE sessions SET last_activity_at = MAX(last_activity_at, ?) WHERE identifier = ?",
                    [.real(updateMoment.timeIntervalSince1970), .text(latestSession.identifier.uuidString)]
                )
            }
        }
    }

    // MARK: Sessions and the safety mark

    /// Records that these messages' turn read something from outside, and that this kind of thing was read in the current
    /// session (so the session counts as marked until a quiet break or a relaunch). The read is activity: the session's
    /// 30 quiet minutes run from now, so a turn that worked a long while without a new message and read a page late is
    /// still marked when it ends. Messages that aren't in the stream are skipped.
    func markTurnReadOutsideContent(messageIdentifiers: [UUID], kinds: Set<ElfChangeLogEntry.Influence>) throws {
        let markMoment = now()
        try database.inTransaction {
            for messageIdentifier in messageIdentifiers {
                try database.execute(
                    "UPDATE messages SET turn_read_outside_content = 1 WHERE identifier = ?",
                    [.text(messageIdentifier.uuidString)]
                )
            }
            let session = try sessionForActivity(at: markMoment)
            let kindsReadInSession = session.outsideContentKindsRead.union(kinds)
            try database.execute(
                """
                UPDATE sessions SET read_outside_content = 1, outside_content_kinds = ?,
                                    last_activity_at = MAX(last_activity_at, ?)
                WHERE identifier = ?
                """,
                [
                    .text(try Self.json(ofKinds: kindsReadInSession)),
                    .real(markMoment.timeIntervalSince1970),
                    .text(session.identifier.uuidString),
                ]
            )
        }
    }

    /// Starts a new, unmarked session now, whatever the gap: elfhub has just been opened, and nothing read in an earlier
    /// run is still in front of the model. (An earlier session that never got a message is reused, not stacked up.)
    func startNewSessionAfterRelaunch() throws {
        let relaunchMoment = now()
        try database.inTransaction {
            _ = try startNewSession(at: relaunchMoment, previousSessionEndedBecause: "relaunch")
        }
    }

    /// The session a message arriving now would join. The rule: the newest session while its last activity (a message
    /// appended, a turn's read marked, an update of the newest message) was less than `ElfStreamSessionRule.quietGap`
    /// ago; otherwise a new, unmarked session. So this may write: when the gap has passed it makes the new session's row
    /// here (time alone ends the mark, whether or not anything is said), and the next message joins it. Asking is not
    /// itself activity.
    func currentSession() throws -> ElfStreamSession {
        let askMoment = now()
        return try database.inTransaction {
            try sessionForActivity(at: askMoment)
        }
    }

    /// The sessions that have messages from `fromSequence` on, oldest first, for the dividers between them.
    func sessions(fromSequence: Int64) throws -> [ElfStreamSession] {
        let sessionRows = try database.rows(
            """
            SELECT identifier, started_at, last_activity_at, read_outside_content, outside_content_kinds
            FROM (
                SELECT sessions.identifier, sessions.started_at, sessions.last_activity_at,
                       sessions.read_outside_content, sessions.outside_content_kinds,
                       (SELECT MIN(messages.sequence) FROM messages
                        WHERE messages.session_identifier = sessions.identifier AND messages.sequence >= ?) AS first_sequence
                FROM sessions
            )
            WHERE first_sequence IS NOT NULL
            ORDER BY first_sequence
            """,
            [.integer(fromSequence)]
        )
        return sessionRows.compactMap { Self.session(from: $0) }
    }

    // MARK: Reading messages

    /// The newest `limit` messages, oldest first (the order they are shown in).
    func newestMessages(limit: Int) throws -> [ElfStreamMessageRecord] {
        guard limit > 0 else { return [] }
        let newestRows = try database.rows(
            "SELECT \(Self.messageColumns) FROM messages ORDER BY sequence DESC LIMIT ?",
            [.integer(Int64(limit))]
        )
        return Array(Self.records(from: newestRows).reversed())
    }

    /// The newest `limit` sessions that have a message, newest first: the ones the memory keeper may fold.
    func newestSessionsWithMessages(limit: Int) throws -> [ElfStreamSession] {
        guard limit > 0 else { return [] }
        let sessionRows = try database.rows(
            """
            SELECT identifier, started_at, last_activity_at, read_outside_content, outside_content_kinds
            FROM sessions
            WHERE EXISTS (SELECT 1 FROM messages WHERE messages.session_identifier = sessions.identifier)
            ORDER BY rowid DESC LIMIT ?
            """,
            [.integer(Int64(limit))]
        )
        return sessionRows.compactMap { Self.session(from: $0) }
    }

    /// Every message of one session, oldest first, or nil when it has more than `limit`: read whole or not at all, so
    /// nothing folds a session it saw only part of.
    func wholeSession(_ sessionIdentifier: UUID, limit: Int) throws -> [ElfStreamMessageRecord]? {
        guard limit > 0 else { return nil }
        let sessionMessageRows = try database.rows(
            "SELECT \(Self.messageColumns) FROM messages WHERE session_identifier = ? ORDER BY sequence ASC LIMIT ?",
            [.text(sessionIdentifier.uuidString), .integer(Int64(limit) + 1)]
        )
        guard sessionMessageRows.count <= limit else { return nil }
        return Self.records(from: sessionMessageRows)
    }

    /// Every message with a kept lesson, oldest first, wherever it is in the stream (not only the pages loaded), so
    /// the lessons' count and size caps cover them all. The payload is JSON with the lesson under its own key, which a
    /// message's words can't fake (their quotes are escaped); each row is decoded and checked all the same.
    func messagesWithKeptLessons() throws -> [ElfStreamMessageRecord] {
        let lessonRows = try database.rows(
            "SELECT \(Self.messageColumns) FROM messages WHERE payload_json LIKE ? ORDER BY sequence ASC",
            [.text("%\"keptLesson\":%")]
        )
        return Self.records(from: lessonRows).filter { $0.message.keptLesson != nil }
    }

    /// Up to `limit` messages just before `beforeSequence`, oldest first: the next page when the user scrolls up.
    func messages(beforeSequence: Int64, limit: Int) throws -> [ElfStreamMessageRecord] {
        guard limit > 0 else { return [] }
        let earlierRows = try database.rows(
            "SELECT \(Self.messageColumns) FROM messages WHERE sequence < ? ORDER BY sequence DESC LIMIT ?",
            [.integer(beforeSequence), .integer(Int64(limit))]
        )
        return Array(Self.records(from: earlierRows).reversed())
    }

    /// Up to `limit` messages just after `afterSequence`, oldest first: what the summarizer folds next, from where the
    /// summary stops.
    func messages(afterSequence: Int64, limit: Int) throws -> [ElfStreamMessageRecord] {
        guard limit > 0 else { return [] }
        let laterRows = try database.rows(
            "SELECT \(Self.messageColumns) FROM messages WHERE sequence > ? ORDER BY sequence ASC LIMIT ?",
            [.integer(afterSequence), .integer(Int64(limit))]
        )
        return Self.records(from: laterRows)
    }

    /// The message and up to `radius` messages on each side of it, oldest first: a page to land on when a search result
    /// is opened. Empty when the message isn't in the stream.
    func messages(around messageIdentifier: UUID, radius: Int) throws -> [ElfStreamMessageRecord] {
        let centerRows = try database.rows(
            "SELECT \(Self.messageColumns) FROM messages WHERE identifier = ?",
            [.text(messageIdentifier.uuidString)]
        )
        guard let centerRecord = Self.records(from: centerRows).first else { return [] }
        let neighborCount = Int64(max(0, radius))

        let earlierRows = try database.rows(
            "SELECT \(Self.messageColumns) FROM messages WHERE sequence < ? ORDER BY sequence DESC LIMIT ?",
            [.integer(centerRecord.sequence), .integer(neighborCount)]
        )
        let laterRows = try database.rows(
            "SELECT \(Self.messageColumns) FROM messages WHERE sequence > ? ORDER BY sequence ASC LIMIT ?",
            [.integer(centerRecord.sequence), .integer(neighborCount)]
        )
        let recordsBeforeCenter = Array(Self.records(from: earlierRows).reversed())
        let recordsAfterCenter = Self.records(from: laterRows)
        return recordsBeforeCenter + [centerRecord] + recordsAfterCenter
    }

    // MARK: Deleting

    /// Deletes one message for good: its row and search entry, its attachments and its kept lesson (their folders), and
    /// the traces SQLite would otherwise keep in the file. A summary that covered it is marked stale.
    func deleteMessage(identifier: UUID) throws {
        try database.inTransaction {
            let deletedRows = try database.rows(
                "SELECT sequence FROM messages WHERE identifier = ?",
                [.text(identifier.uuidString)]
            )
            if let deletedSequence = deletedRows.first?.int64("sequence") {
                try database.execute(
                    "UPDATE summary SET is_stale = 1 WHERE covers_through_sequence >= ?",
                    [.integer(deletedSequence)]
                )
                try database.execute("DELETE FROM messages WHERE sequence = ?", [.integer(deletedSequence)])
            }
        }
        // The file is made clean first: a folder that can't be removed throws, and must not leave the database's own
        // copies of the words behind.
        try makeDeletionsReachTheDisk()
        try removeFolders(ofMessagesWithIdentifiers: [identifier])
    }

    /// Clears the stream: every message (`cutoff` nil, which also clears the summary and removes the damaged copies set
    /// aside beside the file) or the ones made before `cutoff`
    /// (a summary that covered any of them is marked stale), with their attachment and lesson folders. The current
    /// session's row stays, with its mark: clearing the transcript doesn't clear what a turn in flight has read.
    func clearHistory(olderThan cutoff: Date?) throws {
        let clearedIdentifiers = try database.inTransaction { () -> [UUID] in
            let whichMessages: String
            let whichMessagesBindings: [SQLiteValue]
            if let cutoff {
                whichMessages = "WHERE created_at < ?"
                whichMessagesBindings = [.real(cutoff.timeIntervalSince1970)]
            } else {
                whichMessages = ""
                whichMessagesBindings = []
            }

            let clearedRows = try database.rows("SELECT identifier FROM messages \(whichMessages)", whichMessagesBindings)
            let identifiers = clearedRows.compactMap { clearedRow -> UUID? in
                clearedRow.string("identifier").flatMap { UUID(uuidString: $0) }
            }

            if cutoff == nil {
                try database.execute("DELETE FROM summary")
            } else {
                try database.execute(
                    """
                    UPDATE summary SET is_stale = 1 WHERE EXISTS (
                        SELECT 1 FROM messages WHERE created_at < ? AND sequence <= summary.covers_through_sequence
                    )
                    """,
                    whichMessagesBindings
                )
            }
            try database.execute("DELETE FROM messages \(whichMessages)", whichMessagesBindings)
            // Sessions left with no messages go, except the newest, which is the one a turn in flight belongs to.
            try database.execute(
                """
                DELETE FROM sessions
                WHERE rowid <> (SELECT MAX(rowid) FROM sessions)
                  AND NOT EXISTS (SELECT 1 FROM messages WHERE messages.session_identifier = sessions.identifier)
                """
            )
            return identifiers
        }

        try makeDeletionsReachTheDisk()
        if cutoff == nil {
            // An emptied file would otherwise stay as big as the history it held.
            try database.execute("VACUUM")
            try checkpointTheWriteAheadLog()
            try removeEverything(insideFolder: attachmentsDirectoryURL)
            try removeEverything(insideFolder: lessonsDirectoryURL)
            try removeDamagedCopiesSetAside()
        } else {
            try removeFolders(ofMessagesWithIdentifiers: clearedIdentifiers)
        }
    }

    // MARK: The summary

    func summary() throws -> ElfStreamSummary? {
        let summaryRows = try database.rows(
            "SELECT text, covers_through_sequence, updated_at, user_edited, is_stale FROM summary WHERE id = 1"
        )
        guard let summaryRow = summaryRows.first,
              let text = summaryRow.string("text"),
              let coversThroughSequence = summaryRow.int64("covers_through_sequence"),
              let updatedAtSeconds = summaryRow.double("updated_at") else { return nil }
        return ElfStreamSummary(
            text: text,
            coversThroughSequence: coversThroughSequence,
            updatedAt: Date(timeIntervalSince1970: updatedAtSeconds),
            wasEditedByUser: (summaryRow.int64("user_edited") ?? 0) != 0,
            isStale: (summaryRow.int64("is_stale") ?? 0) != 0
        )
    }

    /// Keeps `summary` as the stream's one summary, replacing the earlier one.
    func saveSummary(_ summary: ElfStreamSummary) throws {
        try database.execute(
            """
            INSERT INTO summary (id, text, covers_through_sequence, updated_at, user_edited, is_stale)
            VALUES (1, ?, ?, ?, ?, ?)
            ON CONFLICT (id) DO UPDATE SET
                text = excluded.text,
                covers_through_sequence = excluded.covers_through_sequence,
                updated_at = excluded.updated_at,
                user_edited = excluded.user_edited,
                is_stale = excluded.is_stale
            """,
            [
                .text(summary.text),
                .integer(summary.coversThroughSequence),
                .real(summary.updatedAt.timeIntervalSince1970),
                .integer(summary.wasEditedByUser ? 1 : 0),
                .integer(summary.isStale ? 1 : 0),
            ]
        )
    }

    // MARK: Searching

    /// The messages whose words match what the user typed (every word, the last one as far as it has been typed), newest
    /// first, each with a short excerpt and where the words are in it. Never an error for odd characters: words that
    /// can't be searched for find nothing.
    func search(words: String, limit: Int) throws -> [ElfStreamSearchHit] {
        guard limit > 0, let matchExpression = ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: words) else { return [] }
        let hitRows: [SQLiteRow]
        do {
            hitRows = try database.rows(
                """
                SELECT messages.identifier AS identifier, messages.created_at AS created_at, messages.role AS role,
                       snippet(messages_fts, 0, ?, ?, '…', 24) AS marked_snippet
                FROM messages_fts
                JOIN messages ON messages.sequence = messages_fts.rowid
                WHERE messages_fts MATCH ?
                ORDER BY messages_fts.rowid DESC
                LIMIT ?
                """,
                [
                    .text(String(ElfStreamSearchSnippet.matchStartMarker)),
                    .text(String(ElfStreamSearchSnippet.matchEndMarker)),
                    .text(matchExpression),
                    .integer(Int64(limit)),
                ]
            )
        } catch let error as SQLiteError where Self.isFullTextSyntaxError(error) {
            return []
        }

        return hitRows.compactMap { hitRow in
            guard let messageIdentifier = hitRow.string("identifier").flatMap({ UUID(uuidString: $0) }),
                  let createdAtSeconds = hitRow.double("created_at"),
                  let role = hitRow.string("role").flatMap({ StoredChatMessage.Role(rawValue: $0) }),
                  let markedSnippet = hitRow.string("marked_snippet") else { return nil }
            let plainSnippet = ElfStreamSearchSnippet.plainText(fromMarkedSnippet: markedSnippet)
            return ElfStreamSearchHit(
                elfIdentifier: elfIdentifier,
                messageIdentifier: messageIdentifier,
                createdAt: Date(timeIntervalSince1970: createdAtSeconds),
                role: role,
                snippet: plainSnippet.snippet,
                matchedRanges: plainSnippet.matchedRanges
            )
        }
    }

    /// For the model's recall tool: whole messages that match the words, newest first, optionally only from `from` to
    /// `to` (both ends included).
    func recall(words: String, from: Date?, to: Date?, limit: Int) throws -> [ElfStreamMessageRecord] {
        guard limit > 0, let matchExpression = ElfStreamSearchQuery.ftsMatchExpression(fromUserWords: words) else { return [] }

        var dateConditions = ""
        var bindings: [SQLiteValue] = [.text(matchExpression)]
        if let from {
            dateConditions += " AND messages.created_at >= ?"
            bindings.append(.real(from.timeIntervalSince1970))
        }
        if let to {
            dateConditions += " AND messages.created_at <= ?"
            bindings.append(.real(to.timeIntervalSince1970))
        }
        bindings.append(.integer(Int64(limit)))

        do {
            let recalledRows = try database.rows(
                """
                SELECT \(Self.messageColumns(prefixedWith: "messages."))
                FROM messages_fts
                JOIN messages ON messages.sequence = messages_fts.rowid
                WHERE messages_fts MATCH ?\(dateConditions)
                ORDER BY messages_fts.rowid DESC
                LIMIT ?
                """,
                bindings
            )
            return Self.records(from: recalledRows)
        } catch let error as SQLiteError where Self.isFullTextSyntaxError(error) {
            return []
        }
    }

    // MARK: - Sessions, inside a transaction

    private func latestSession() throws -> ElfStreamSession? {
        let latestRows = try database.rows(
            """
            SELECT identifier, started_at, last_activity_at, read_outside_content, outside_content_kinds
            FROM sessions ORDER BY rowid DESC LIMIT 1
            """
        )
        return latestRows.first.flatMap { Self.session(from: $0) }
    }

    /// The session that activity at `moment` belongs to: the newest one while its last activity was less than the quiet
    /// gap ago, else a new one.
    private func sessionForActivity(at moment: Date) throws -> ElfStreamSession {
        if let newestSession = try latestSession(),
           moment.timeIntervalSince(newestSession.lastActivityAt) < ElfStreamSessionRule.quietGap {
            return newestSession
        }
        return try startNewSession(at: moment, previousSessionEndedBecause: "quiet")
    }

    private func startNewSession(at moment: Date, previousSessionEndedBecause endedReason: String) throws -> ElfStreamSession {
        let momentSeconds = SQLiteValue.real(moment.timeIntervalSince1970)

        if let newestSession = try latestSession() {
            let messagesInNewestSession = try database.rows(
                "SELECT 1 AS found FROM messages WHERE session_identifier = ? LIMIT 1",
                [.text(newestSession.identifier.uuidString)]
            )
            if messagesInNewestSession.isEmpty {
                // It never got a message (a relaunch with nothing said, or a cleared stream): start over in it instead of
                // leaving one empty session behind every launch.
                try database.execute(
                    """
                    UPDATE sessions SET started_at = ?, last_activity_at = ?, read_outside_content = 0,
                                        outside_content_kinds = '[]', ended_reason = NULL
                    WHERE identifier = ?
                    """,
                    [momentSeconds, momentSeconds, .text(newestSession.identifier.uuidString)]
                )
                return ElfStreamSession(
                    identifier: newestSession.identifier,
                    startedAt: moment,
                    lastActivityAt: moment,
                    outsideContentKindsRead: [],
                    hasReadOutsideContent: false
                )
            }
            try database.execute(
                "UPDATE sessions SET ended_reason = ? WHERE identifier = ? AND ended_reason IS NULL",
                [.text(endedReason), .text(newestSession.identifier.uuidString)]
            )
        }

        let newSessionIdentifier = UUID()
        try database.execute(
            "INSERT INTO sessions (identifier, started_at, last_activity_at) VALUES (?, ?, ?)",
            [.text(newSessionIdentifier.uuidString), momentSeconds, momentSeconds]
        )
        return ElfStreamSession(
            identifier: newSessionIdentifier,
            startedAt: moment,
            lastActivityAt: moment,
            outsideContentKindsRead: [],
            hasReadOutsideContent: false
        )
    }

    private static func session(from sessionRow: SQLiteRow) -> ElfStreamSession? {
        guard let identifier = sessionRow.string("identifier").flatMap({ UUID(uuidString: $0) }),
              let startedAtSeconds = sessionRow.double("started_at"),
              let lastActivityAtSeconds = sessionRow.double("last_activity_at") else { return nil }
        let kindsRead = kinds(fromJSON: sessionRow.string("outside_content_kinds") ?? "[]")
        return ElfStreamSession(
            identifier: identifier,
            startedAt: Date(timeIntervalSince1970: startedAtSeconds),
            lastActivityAt: Date(timeIntervalSince1970: lastActivityAtSeconds),
            outsideContentKindsRead: kindsRead,
            hasReadOutsideContent: (sessionRow.int64("read_outside_content") ?? 0) != 0
        )
    }

    /// The kinds are kept as a sorted JSON list of their raw values, so the file reads the same whatever the set's order.
    private static func json(ofKinds kinds: Set<ElfChangeLogEntry.Influence>) throws -> String {
        let rawValues = kinds.map(\.rawValue).sorted()
        let jsonData = try JSONEncoder().encode(rawValues)
        return String(decoding: jsonData, as: UTF8.self)
    }

    /// A kind this build doesn't know reads as `.file`, as everywhere else the kinds are loaded, so a mark is never lost.
    private static func kinds(fromJSON kindsJSON: String) -> Set<ElfChangeLogEntry.Influence> {
        guard let rawValues = try? JSONDecoder().decode([String].self, from: Data(kindsJSON.utf8)) else { return [] }
        return Set(rawValues.map { ElfChangeLogEntry.Influence(rawValue: $0) ?? .file })
    }

    // MARK: - Messages, to and from rows

    private static let messageColumnNames = [
        "sequence", "identifier", "created_at", "role", "input_source", "text", "payload_json",
        "session_identifier", "turn_read_outside_content",
    ]

    private static var messageColumns: String {
        messageColumnNames.joined(separator: ", ")
    }

    private static func messageColumns(prefixedWith tablePrefix: String) -> String {
        messageColumnNames.map { tablePrefix + $0 }.joined(separator: ", ")
    }

    /// The whole message as JSON: what the indexed columns don't hold (cards, marks, attachments, lesson...).
    private static func payloadJSON(of message: StoredChatMessage) throws -> String {
        String(decoding: try JSONEncoder().encode(message), as: UTF8.self)
    }

    /// Rows that can't be read as a message are left out, never the rest of the page.
    private static func records(from messageRows: [SQLiteRow]) -> [ElfStreamMessageRecord] {
        messageRows.compactMap { messageRow in
            guard let sequence = messageRow.int64("sequence"),
                  let sessionIdentifier = messageRow.string("session_identifier").flatMap({ UUID(uuidString: $0) }),
                  let message = message(from: messageRow) else { return nil }
            return ElfStreamMessageRecord(
                sequence: sequence,
                sessionIdentifier: sessionIdentifier,
                turnReadOutsideContent: (messageRow.int64("turn_read_outside_content") ?? 0) != 0,
                message: message
            )
        }
    }

    private static func message(from messageRow: SQLiteRow) -> StoredChatMessage? {
        if let payloadText = messageRow.string("payload_json"),
           let decodedMessage = try? JSONDecoder().decode(StoredChatMessage.self, from: Data(payloadText.utf8)) {
            return decodedMessage
        }
        // The payload can't be read (a record from a newer build, or a damaged row), but the indexed columns still hold
        // the words, the author and the moment: show those rather than lose the message.
        guard let identifier = messageRow.string("identifier").flatMap({ UUID(uuidString: $0) }),
              let role = messageRow.string("role").flatMap({ StoredChatMessage.Role(rawValue: $0) }),
              let text = messageRow.string("text"),
              let createdAtSeconds = messageRow.double("created_at") else { return nil }
        let inputSource = messageRow.string("input_source").flatMap { StoredChatMessage.InputSource(rawValue: $0) } ?? .typed
        return StoredChatMessage(
            id: identifier,
            role: role,
            text: text,
            createdAt: Date(timeIntervalSince1970: createdAtSeconds),
            inputSource: inputSource
        )
    }

    /// FTS5 reports a bad match expression as "fts5: syntax error near …"; the expression builder avoids those, and this
    /// keeps a mistake there from ever reaching the user as an error.
    private static func isFullTextSyntaxError(_ error: SQLiteError) -> Bool {
        error.message.hasPrefix("fts5:")
    }

    // MARK: - Files

    /// Removes the attachment and lesson folders named by these messages' identifiers.
    private func removeFolders(ofMessagesWithIdentifiers messageIdentifiers: [UUID]) throws {
        let fileManager = FileManager.default
        for messageIdentifier in messageIdentifiers {
            for rootDirectoryURL in [attachmentsDirectoryURL, lessonsDirectoryURL].compactMap({ $0 }) {
                let messageFolderURL = rootDirectoryURL.appendingPathComponent(messageIdentifier.uuidString, isDirectory: true)
                guard fileManager.fileExists(atPath: messageFolderURL.path) else { continue }
                try removeItemOnDisk(at: messageFolderURL)
            }
        }
    }

    /// Empties a folder but leaves the folder.
    private func removeEverything(insideFolder folderURL: URL?) throws {
        guard let folderURL, FileManager.default.fileExists(atPath: folderURL.path) else { return }
        let itemURLs = try FileManager.default.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: nil)
        for itemURL in itemURLs {
            try removeItemOnDisk(at: itemURL)
        }
    }

    /// Removes the damaged files set aside in the stream's folder (`stream.sqlite.damaged-<date>`, with its -wal and
    /// -shm): each is a whole old history, so clearing everything takes them too. Never the stream's own file.
    private func removeDamagedCopiesSetAside() throws {
        guard let streamDirectoryURL else { return }
        let damagedCopyNamePrefix = Self.databaseFileName + Self.damagedCopyNameInfix
        let fileNames = try FileManager.default.contentsOfDirectory(atPath: streamDirectoryURL.path)
        for fileName in fileNames where fileName.hasPrefix(damagedCopyNamePrefix) {
            try removeItemOnDisk(at: streamDirectoryURL.appendingPathComponent(fileName))
        }
    }

    private func removeItemOnDisk(at itemURL: URL) throws {
        do {
            try FileManager.default.removeItem(at: itemURL)
        } catch {
            throw ElfStreamStoreError.couldNotRemoveFiles(path: itemURL.path, reason: error.localizedDescription)
        }
    }

    /// A deleted message is gone from the tables at once, but two places still hold its words: the search index, which
    /// keeps a deleted message's words as markers until its segments are merged, and the write-ahead log, which holds
    /// the old pages until they are folded into the file. Merging the index and folding the log (zeroing it) leaves
    /// nothing of it on disk (`secure_delete` already zeroed the freed pages).
    private func makeDeletionsReachTheDisk() throws {
        try database.execute("INSERT INTO messages_fts (messages_fts) VALUES ('optimize')")
        try checkpointTheWriteAheadLog()
    }

    /// Closes the database now (the Elf was deleted and its folder is about to go): nothing stays open on the file, and
    /// any step that still reaches this store fails instead of writing.
    func close() {
        database.close()
    }

    /// Folds the write-ahead log into the database file and empties it: what was written is all in the file, so closing
    /// this connection later changes nothing on disk. Used when "Save chats" goes off and the stream moves to memory.
    func foldWriteAheadLogIntoTheFile() throws {
        try checkpointTheWriteAheadLog()
    }

    private func checkpointTheWriteAheadLog() throws {
        guard streamDirectoryURL != nil else { return }
        try database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    // MARK: - Opening a file, and what to do with a damaged one

    /// The result codes that mean "this file is not a usable stream database": not a database at all, a corrupt page, or
    /// a database whose tables aren't ours. Anything else (a lock, no permission, a full disk) is no sign of damage and
    /// is thrown, so a healthy file is never moved aside for a passing problem.
    private static let resultCodesOfADamagedFile: Set<Int32> = [
        1, // SQLITE_ERROR: e.g. "table sessions already exists", a database that isn't an elfhub stream
        11, // SQLITE_CORRUPT
        26, // SQLITE_NOTADB
    ]

    private static func openDatabaseFile(
        at databaseFileURL: URL,
        now: Date
    ) throws -> (database: SQLiteDatabase, hadToSetAsideADamagedFile: Bool) {
        if let healthyDatabase = try openDatabaseIfHealthy(at: databaseFileURL) {
            return (healthyDatabase, false)
        }
        // The first database object is gone by now (it was local to the call above), so its file is closed and folded in.
        try setAsideDamagedFiles(of: databaseFileURL, at: now)
        let freshDatabase = try SQLiteDatabase(location: .file(databaseFileURL))
        try ElfStreamSchema.migrate(freshDatabase)
        return (freshDatabase, true)
    }

    /// The opened and migrated database, or nil when the file is damaged. A file from a newer elfhub throws.
    private static func openDatabaseIfHealthy(at databaseFileURL: URL) throws -> SQLiteDatabase? {
        do {
            let openedDatabase = try SQLiteDatabase(location: .file(databaseFileURL))
            try ElfStreamSchema.migrate(openedDatabase)
            return openedDatabase.integrityCheckPasses() ? openedDatabase : nil
        } catch let error as SQLiteError where resultCodesOfADamagedFile.contains(error.resultCode) {
            return nil
        }
    }

    /// Copies the database and its -wal and -shm to `stream.sqlite.damaged-<date>` (with the same endings), and only
    /// when every copy is made removes the originals, so the damaged file is never lost on the way. (Internal, not
    /// private, so a test can give it files SQLite itself would have changed on the way here.)
    static func setAsideDamagedFiles(of databaseFileURL: URL, at moment: Date) throws {
        let fileManager = FileManager.default
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.calendar = Calendar(identifier: .gregorian)
        dateFormatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let datedPath = databaseFileURL.path + damagedCopyNameInfix + dateFormatter.string(from: moment)

        // Two damaged files in the same second must not write over each other.
        var damagedFilePath = datedPath
        var copyNumber = 2
        while fileManager.fileExists(atPath: damagedFilePath) {
            damagedFilePath = datedPath + "-\(copyNumber)"
            copyNumber += 1
        }

        let endings = [""] + databaseSideFileSuffixes
        for ending in endings {
            let originalPath = databaseFileURL.path + ending
            guard fileManager.fileExists(atPath: originalPath) else { continue }
            try fileManager.copyItem(atPath: originalPath, toPath: damagedFilePath + ending)
        }
        for ending in endings {
            let originalPath = databaseFileURL.path + ending
            guard fileManager.fileExists(atPath: originalPath) else { continue }
            try fileManager.removeItem(atPath: originalPath)
        }
    }
}
