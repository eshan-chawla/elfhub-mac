//
//  ElfStreamSchemaTests.swift
//  elfhubTests
//
//  The database layout under an Elf's stream: the tables and their version are
//  made once and a second run changes nothing, a database from a newer elfhub
//  is refused, and the full-text index finds words whatever their case or
//  accents and follows edits and deletes. In-memory databases only.
//

import Foundation
import Testing
@testable import elfhub

struct ElfStreamSchemaTests {
    private func makeMigratedDatabase() throws -> SQLiteDatabase {
        let database = try SQLiteDatabase(location: .inMemory)
        try ElfStreamSchema.migrate(database)
        return database
    }

    private func insertMessage(into database: SQLiteDatabase, text: String) throws -> Int64 {
        try database.execute(
            """
            INSERT INTO messages (identifier, created_at, role, input_source, text, payload_json, session_identifier)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .text(UUID().uuidString), .real(1_700_000_000), .text("user"), .text("typed"), .text(text),
                .text("{}"), .text(UUID().uuidString),
            ]
        )
        return database.lastInsertedRowIdentifier
    }

    /// The sequences of the messages whose text matches the words, found through the full-text index.
    private func sequencesMatching(_ words: String, in database: SQLiteDatabase) throws -> [Int64] {
        try database.rows(
            "SELECT rowid FROM messages_fts WHERE messages_fts MATCH ? ORDER BY rowid",
            [.text(words)]
        ).compactMap { $0.int64("rowid") }
    }

    private func tableNames(in database: SQLiteDatabase) throws -> Set<String> {
        let rows = try database.rows("SELECT name FROM sqlite_master WHERE type = 'table'")
        return Set(rows.compactMap { $0.string("name") })
    }

    @Test func migrateCreatesTablesAndSetsVersion() throws {
        let database = try SQLiteDatabase(location: .inMemory)
        #expect(try database.userVersion == 0)

        try ElfStreamSchema.migrate(database)

        #expect(try database.userVersion == ElfStreamSchema.currentVersion)
        let names = try tableNames(in: database)
        #expect(names.isSuperset(of: ["messages", "sessions", "summary", "messages_fts"]))
        #expect(database.integrityCheckPasses())
    }

    @Test func migrateTwiceIsANoOp() throws {
        let database = try makeMigratedDatabase()
        let sequence = try insertMessage(into: database, text: "Hello Porto")
        let tableNamesBefore = try tableNames(in: database)

        try ElfStreamSchema.migrate(database)

        #expect(try database.userVersion == ElfStreamSchema.currentVersion)
        #expect(try tableNames(in: database) == tableNamesBefore)
        #expect(try database.rows("SELECT sequence FROM messages").compactMap { $0.int64("sequence") } == [sequence])
        #expect(try sequencesMatching("porto", in: database) == [sequence], "the index survives a second migrate")
    }

    @Test func aDatabaseFromANewerElfhubIsRefusedAndLeftAlone() throws {
        let database = try SQLiteDatabase(location: .inMemory)
        try database.setUserVersion(ElfStreamSchema.currentVersion + 1)

        #expect(throws: ElfStreamSchemaError.createdByANewerVersion(foundVersion: ElfStreamSchema.currentVersion + 1)) {
            try ElfStreamSchema.migrate(database)
        }
        #expect(try tableNames(in: database).isEmpty, "nothing was created in it")
        #expect(try database.userVersion == ElfStreamSchema.currentVersion + 1)
    }

    @Test func aFailingMigrationLeavesNoVersionAndNoTables() throws {
        // A database that already has a table named like one of ours, but no version: not ours to build on.
        let database = try SQLiteDatabase(location: .inMemory)
        try database.execute("CREATE TABLE sessions (something_else TEXT)")

        #expect(throws: SQLiteError.self) {
            try ElfStreamSchema.migrate(database)
        }

        #expect(try database.userVersion == 0, "no version was recorded")
        let names = try tableNames(in: database)
        #expect(!names.contains("messages"), "the table made before the failure was undone")
        #expect(names.contains("sessions"), "what was there before is untouched")
        #expect(try database.rows("PRAGMA table_info(sessions)").compactMap { $0.string("name") } == ["something_else"])
    }

    @Test func aFileDatabaseIsMigratedOnceAndStaysInWAL() throws {
        let throwawayFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ElfStreamSchemaTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: throwawayFolderURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let databaseFileURL = throwawayFolderURL.appendingPathComponent("stream.sqlite")

        do {
            let database = try SQLiteDatabase(location: .file(databaseFileURL))
            try ElfStreamSchema.migrate(database)
            _ = try insertMessage(into: database, text: "Saved on disk")
        }

        let reopenedDatabase = try SQLiteDatabase(location: .file(databaseFileURL))
        try ElfStreamSchema.migrate(reopenedDatabase)
        #expect(try reopenedDatabase.userVersion == ElfStreamSchema.currentVersion)
        #expect(try reopenedDatabase.rows("SELECT * FROM messages").count == 1)
        #expect(try sequencesMatching("disk", in: reopenedDatabase).count == 1)
        #expect(try reopenedDatabase.rows("PRAGMA journal_mode").first?.string("journal_mode") == "wal")
    }

    @Test func messageSequencesAreNeverReusedAfterTheNewestIsDeleted() throws {
        // A summary says "covers through sequence N"; a new message must never take a number an old one had.
        let database = try makeMigratedDatabase()
        _ = try insertMessage(into: database, text: "one")
        let secondSequence = try insertMessage(into: database, text: "two")

        try database.execute("DELETE FROM messages WHERE sequence = ?", [.integer(secondSequence)])
        let thirdSequence = try insertMessage(into: database, text: "three")

        #expect(thirdSequence > secondSequence)
    }

    @Test func theSummaryHoldsOneRowOnly() throws {
        let database = try makeMigratedDatabase()
        try database.execute(
            "INSERT INTO summary (text, covers_through_sequence, updated_at) VALUES (?, ?, ?)",
            [.text("First summary"), .integer(10), .real(1_700_000_000)]
        )

        #expect(throws: SQLiteError.self) {
            try database.execute(
                "INSERT INTO summary (id, text, covers_through_sequence, updated_at) VALUES (2, ?, ?, ?)",
                [.text("A second one"), .integer(20), .real(1_700_000_100)]
            )
        }
        let row = try #require(try database.rows("SELECT * FROM summary").first)
        #expect(row.string("text") == "First summary")
        #expect(row.int64("user_edited") == 0, "not edited by the user until they say so")
        #expect(row.int64("is_stale") == 0)
    }

    @Test func ftsFindsAccentAndCaseInsensitiveWords() throws {
        let database = try makeMigratedDatabase()
        let sequence = try insertMessage(into: database, text: "Café Porto")
        _ = try insertMessage(into: database, text: "Something else entirely")

        #expect(try sequencesMatching("cafe", in: database) == [sequence], "no accent in the query")
        #expect(try sequencesMatching("CAFÉ", in: database) == [sequence], "other case and the accent")
        #expect(try sequencesMatching("porto", in: database) == [sequence])
        #expect(try sequencesMatching("hotel", in: database).isEmpty)
    }

    @Test func ftsFollowsUpdatesAndDeletes() throws {
        let database = try makeMigratedDatabase()
        let sequence = try insertMessage(into: database, text: "Café Porto")
        #expect(try sequencesMatching("cafe", in: database) == [sequence])

        try database.execute("UPDATE messages SET text = ? WHERE sequence = ?", [.text("Lisbon trip"), .integer(sequence)])
        #expect(try sequencesMatching("cafe", in: database).isEmpty, "the old words are gone from the index")
        #expect(try sequencesMatching("lisbon", in: database) == [sequence])

        try database.execute("UPDATE messages SET payload_json = ? WHERE sequence = ?", [.text("{\"a\":1}"), .integer(sequence)])
        #expect(try sequencesMatching("lisbon", in: database) == [sequence], "a change that leaves the text alone keeps it findable")

        try database.execute("DELETE FROM messages WHERE sequence = ?", [.integer(sequence)])
        #expect(try sequencesMatching("lisbon", in: database).isEmpty, "a deleted message is not found")
        #expect(database.integrityCheckPasses())
    }
}
