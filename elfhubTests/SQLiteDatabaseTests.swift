//
//  SQLiteDatabaseTests.swift
//  elfhubTests
//
//  The small SQLite layer under the Elf streams: every value kind binds and
//  reads back, a failing transaction leaves nothing behind, a SQL mistake says
//  what was wrong, in-memory databases never share data, and a file database
//  uses WAL. Only in-memory databases and a throwaway folder; never real data.
//

import Foundation
import Testing
@testable import elfhub

struct SQLiteDatabaseTests {
    private func makeNotesTable(in database: SQLiteDatabase) throws {
        try database.execute("CREATE TABLE notes (note_number INTEGER PRIMARY KEY, title TEXT, amount REAL, payload BLOB)")
    }

    @Test func bindsAndReadsEveryValueKind() throws {
        let database = try SQLiteDatabase(location: .inMemory)
        try makeNotesTable(in: database)
        let payloadBytes = Data([0x00, 0xFF, 0x10, 0x00, 0x7F])

        try database.execute(
            "INSERT INTO notes (note_number, title, amount, payload) VALUES (?, ?, ?, ?)",
            [.integer(Int64.max), .text("Café ☕ 日本語"), .real(2.5), .blob(payloadBytes)]
        )
        try database.execute(
            "INSERT INTO notes (note_number, title, amount, payload) VALUES (?, ?, ?, ?)",
            [.integer(-7), .null, .null, .null]
        )

        let rows = try database.rows("SELECT * FROM notes ORDER BY note_number DESC")
        #expect(rows.count == 2)

        let fullRow = rows[0]
        #expect(fullRow["note_number"] == .integer(Int64.max))
        #expect(fullRow["title"] == .text("Café ☕ 日本語"))
        #expect(fullRow["amount"] == .real(2.5))
        #expect(fullRow["payload"] == .blob(payloadBytes))
        #expect(fullRow.int64("note_number") == Int64.max)
        #expect(fullRow.string("title") == "Café ☕ 日本語")
        #expect(fullRow.data("payload") == payloadBytes)

        let emptyRow = rows[1]
        #expect(emptyRow["note_number"] == .integer(-7))
        #expect(emptyRow["title"] == .null)
        #expect(emptyRow["amount"] == .null)
        #expect(emptyRow["payload"] == .null)
        #expect(emptyRow.string("title") == nil, "a NULL column has no text")
        #expect(emptyRow.int64("amount") == nil)
        #expect(emptyRow.data("payload") == nil)
    }

    @Test func anEmptyTextAndAnEmptyBlobStayValuesNotNull() throws {
        // SQLite binds NULL when handed a null pointer, which is what an empty buffer gives; these must stay empty values.
        let database = try SQLiteDatabase(location: .inMemory)
        try makeNotesTable(in: database)
        try database.execute(
            "INSERT INTO notes (note_number, title, payload) VALUES (?, ?, ?)",
            [.integer(1), .text(""), .blob(Data())]
        )

        let row = try #require(try database.rows("SELECT * FROM notes").first)
        #expect(row["title"] == .text(""))
        #expect(row["payload"] == .blob(Data()))
    }

    @Test func aMissingColumnReadsAsNullAndTextKeepsEmbeddedZeroCharacters() throws {
        let database = try SQLiteDatabase(location: .inMemory)
        try makeNotesTable(in: database)
        let textWithZero = "before\u{0}after"
        try database.execute("INSERT INTO notes (note_number, title) VALUES (?, ?)", [.integer(1), .text(textWithZero)])

        let row = try #require(try database.rows("SELECT title FROM notes").first)
        #expect(row["title"] == .text(textWithZero))
        #expect(row["no_such_column"] == .null)
        #expect(row.string("no_such_column") == nil)
    }

    @Test func lastInsertedRowIdentifierFollowsTheLatestInsert() throws {
        let database = try SQLiteDatabase(location: .inMemory)
        try makeNotesTable(in: database)
        try database.execute("INSERT INTO notes (title) VALUES (?)", [.text("first")])
        let firstIdentifier = database.lastInsertedRowIdentifier
        try database.execute("INSERT INTO notes (title) VALUES (?)", [.text("second")])

        #expect(database.lastInsertedRowIdentifier == firstIdentifier + 1)
    }

    @Test func aTransactionThatSucceedsKeepsItsWorkAndReturnsItsResult() throws {
        let database = try SQLiteDatabase(location: .inMemory)
        try makeNotesTable(in: database)

        let insertedCount = try database.inTransaction { () -> Int in
            try database.execute("INSERT INTO notes (title) VALUES (?)", [.text("a")])
            try database.execute("INSERT INTO notes (title) VALUES (?)", [.text("b")])
            return 2
        }

        #expect(insertedCount == 2)
        #expect(try database.rows("SELECT * FROM notes").count == 2)
    }

    @Test func rollsBackATransactionThatThrows() throws {
        struct StopTheWork: Error {}
        let database = try SQLiteDatabase(location: .inMemory)
        try makeNotesTable(in: database)
        try database.execute("INSERT INTO notes (title) VALUES (?)", [.text("kept")])

        #expect(throws: StopTheWork.self) {
            try database.inTransaction {
                try database.execute("INSERT INTO notes (title) VALUES (?)", [.text("lost")])
                throw StopTheWork()
            }
        }

        let titles = try database.rows("SELECT title FROM notes").compactMap { $0.string("title") }
        #expect(titles == ["kept"], "the insert before the throw is undone")
        // The database is usable afterwards: no transaction was left open.
        try database.execute("INSERT INTO notes (title) VALUES (?)", [.text("after")])
        #expect(try database.rows("SELECT * FROM notes").count == 2)
    }

    @Test func rollsBackATransactionWhenASQLStatementInsideItFails() throws {
        let database = try SQLiteDatabase(location: .inMemory)
        try makeNotesTable(in: database)

        #expect(throws: SQLiteError.self) {
            try database.inTransaction {
                try database.execute("INSERT INTO notes (title) VALUES (?)", [.text("lost")])
                try database.execute("INSERT INTO missing_table (title) VALUES (?)", [.text("fails")])
            }
        }

        #expect(try database.rows("SELECT * FROM notes").isEmpty)
    }

    @Test func reportsAnSQLErrorWithItsMessage() throws {
        let database = try SQLiteDatabase(location: .inMemory)
        try makeNotesTable(in: database)

        let syntaxError = #expect(throws: SQLiteError.self) {
            try database.execute("SELEKT 1")
        }
        #expect(syntaxError?.resultCode == 1, "SQLITE_ERROR")
        #expect(syntaxError?.message.contains("syntax error") == true)

        let missingTableError = #expect(throws: SQLiteError.self) {
            _ = try database.rows("SELECT * FROM no_such_table")
        }
        #expect(missingTableError?.message.contains("no_such_table") == true)

        try database.execute("INSERT INTO notes (note_number) VALUES (?)", [.integer(1)])
        let duplicateError = #expect(throws: SQLiteError.self) {
            try database.execute("INSERT INTO notes (note_number) VALUES (?)", [.integer(1)])
        }
        #expect(duplicateError?.resultCode == 19, "SQLITE_CONSTRAINT")
        #expect(duplicateError?.message.contains("UNIQUE") == true)
    }

    @Test func refusesBindingsThatDontMatchTheStatementsPlaceholders() throws {
        let database = try SQLiteDatabase(location: .inMemory)
        try makeNotesTable(in: database)

        #expect(throws: SQLiteError.self) {
            try database.execute("INSERT INTO notes (title) VALUES (?)")
        }
        #expect(throws: SQLiteError.self) {
            try database.execute("INSERT INTO notes (title) VALUES (?)", [.text("a"), .text("b")])
        }
        #expect(try database.rows("SELECT * FROM notes").isEmpty)
    }

    @Test func refusesASecondStatementInsteadOfSilentlyDroppingIt() throws {
        let database = try SQLiteDatabase(location: .inMemory)
        try makeNotesTable(in: database)

        #expect(throws: SQLiteError.self) {
            try database.execute("INSERT INTO notes (title) VALUES ('a'); INSERT INTO notes (title) VALUES ('b')")
        }
        #expect(try database.rows("SELECT * FROM notes").isEmpty)
        // A single statement may still end in a semicolon.
        try database.execute("INSERT INTO notes (title) VALUES ('c');")
        #expect(try database.rows("SELECT * FROM notes").count == 1)
    }

    @Test func aTrailingCommentOrBlankTailIsNotASecondStatement() throws {
        let database = try SQLiteDatabase(location: .inMemory)
        try makeNotesTable(in: database)

        try database.execute("INSERT INTO notes (title) VALUES ('a') -- a note to the next reader")
        try database.execute("INSERT INTO notes (title) VALUES ('b'); -- done")
        try database.execute("INSERT INTO notes (title) VALUES ('c'); /* done */")
        try database.execute("INSERT INTO notes (title) VALUES ('d');\n\n   \t")
        #expect(try database.rows("SELECT * FROM notes").count == 4)

        // Text after the statement that is neither blank nor a comment is still refused, parsable or not.
        #expect(throws: SQLiteError.self) {
            try database.execute("INSERT INTO notes (title) VALUES ('e'); nonsense that is no statement")
        }
        #expect(throws: SQLiteError.self) {
            try database.execute("INSERT INTO notes (title) VALUES ('f'); -- fine\nINSERT INTO notes (title) VALUES ('g')")
        }
        #expect(try database.rows("SELECT * FROM notes").count == 4, "a refused text runs none of its statements")
    }

    @Test func aRowReadsItsRealNumbers() throws {
        let database = try SQLiteDatabase(location: .inMemory)
        try makeNotesTable(in: database)
        try database.execute("INSERT INTO notes (note_number, title, amount) VALUES (?, ?, ?)", [.integer(1), .text("a"), .real(1_700_000_000.25)])
        try database.execute("INSERT INTO notes (note_number, title, amount) VALUES (?, ?, ?)", [.integer(2), .text("b"), .null])

        let rows = try database.rows("SELECT * FROM notes ORDER BY note_number")
        #expect(rows[0].double("amount") == 1_700_000_000.25)
        #expect(rows[1].double("amount") == nil, "a NULL column has no number")
        #expect(rows[0].double("title") == nil, "text is not a number")
        #expect(rows[0].double("no_such_column") == nil)
    }

    @Test func aRowsDuplicateColumnNamesCollapseToTheLastSoTheyMustBeAliased() throws {
        let database = try SQLiteDatabase(location: .inMemory)
        try makeNotesTable(in: database)
        try database.execute("INSERT INTO notes (note_number, title) VALUES (?, ?)", [.integer(1), .text("a")])

        let collapsedRow = try #require(try database.rows("SELECT note_number, note_number + 10 AS note_number FROM notes").first)
        #expect(collapsedRow.int64("note_number") == 11, "the later column wins; the first is no longer reachable")
        let aliasedRow = try #require(try database.rows("SELECT note_number AS first_number, note_number + 1 AS second_number FROM notes").first)
        #expect(aliasedRow.int64("first_number") == 1)
        #expect(aliasedRow.int64("second_number") == 2)
    }

    @Test func waitsForALockedDatabaseInsteadOfFailingAtOnce() throws {
        let throwawayFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SQLiteDatabaseTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: throwawayFolderURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }

        let fileDatabase = try SQLiteDatabase(location: .file(throwawayFolderURL.appendingPathComponent("test.sqlite")))
        let memoryDatabase = try SQLiteDatabase(location: .inMemory)
        for database in [fileDatabase, memoryDatabase] {
            let timeoutRow = try #require(try database.rows("PRAGMA busy_timeout").first)
            #expect(timeoutRow.int64("timeout") == SQLiteDatabase.busyTimeoutInMilliseconds)
        }
        #expect(SQLiteDatabase.busyTimeoutInMilliseconds == 2_000)
    }

    @Test func aFileThatCannotBeInWALModeIsRefused() throws {
        try SQLiteDatabase.requireWriteAheadLogging(reportedJournalMode: "wal")
        try SQLiteDatabase.requireWriteAheadLogging(reportedJournalMode: "WAL")

        let refusal = #expect(throws: SQLiteError.self) {
            try SQLiteDatabase.requireWriteAheadLogging(reportedJournalMode: "delete")
        }
        #expect(refusal?.message.contains("delete") == true, "it says which mode the file answered with")
    }

    @Test func aDamagedDatabaseFailsItsIntegrityCheck() throws {
        let throwawayFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SQLiteDatabaseTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: throwawayFolderURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let databaseFileURL = throwawayFolderURL.appendingPathComponent("test.sqlite")

        // Many rows so the table spans several pages; closing the only connection folds the WAL into the file.
        do {
            let database = try SQLiteDatabase(location: .file(databaseFileURL))
            try makeNotesTable(in: database)
            try database.inTransaction {
                for noteNumber in 1 ... 400 {
                    try database.execute(
                        "INSERT INTO notes (note_number, title) VALUES (?, ?)",
                        [.integer(Int64(noteNumber)), .text(String(repeating: "note \(noteNumber) ", count: 20))]
                    )
                }
            }
            #expect(database.integrityCheckPasses())
        }

        // Keep the first page (the header and the schema) and overwrite everything after it.
        let intactBytes = try Data(contentsOf: databaseFileURL)
        #expect(intactBytes.count > 4_096 * 3)
        var damagedBytes = intactBytes.prefix(4_096)
        damagedBytes.append(Data(repeating: 0xA7, count: intactBytes.count - 4_096))
        try damagedBytes.write(to: databaseFileURL)

        let damagedDatabase = try SQLiteDatabase(location: .file(databaseFileURL))
        #expect(!damagedDatabase.integrityCheckPasses())
    }

    @Test func inMemoryDatabasesAreIndependent() throws {
        let firstDatabase = try SQLiteDatabase(location: .inMemory)
        let secondDatabase = try SQLiteDatabase(location: .inMemory)
        try makeNotesTable(in: firstDatabase)
        try firstDatabase.execute("INSERT INTO notes (title) VALUES (?)", [.text("only in the first")])

        #expect(try firstDatabase.rows("SELECT * FROM notes").count == 1)
        #expect(throws: SQLiteError.self) {
            _ = try secondDatabase.rows("SELECT * FROM notes")
        }
    }

    @Test func userVersionStartsAtZeroAndIsKept() throws {
        let database = try SQLiteDatabase(location: .inMemory)
        #expect(try database.userVersion == 0)

        try database.setUserVersion(7)

        #expect(try database.userVersion == 7)
    }

    @Test func aHealthyDatabasePassesItsIntegrityCheck() throws {
        let database = try SQLiteDatabase(location: .inMemory)
        try makeNotesTable(in: database)
        try database.execute("INSERT INTO notes (title) VALUES (?)", [.text("a")])

        #expect(database.integrityCheckPasses())
    }

    @Test func aFileDatabaseUsesWALAndKeepsItsDataAcrossOpens() throws {
        let throwawayFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SQLiteDatabaseTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: throwawayFolderURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let databaseFileURL = throwawayFolderURL.appendingPathComponent("test.sqlite")

        do {
            let database = try SQLiteDatabase(location: .file(databaseFileURL))
            let journalModeRow = try #require(try database.rows("PRAGMA journal_mode").first)
            #expect(journalModeRow.string("journal_mode") == "wal")
            try makeNotesTable(in: database)
            try database.execute("INSERT INTO notes (title) VALUES (?)", [.text("saved")])
        }

        let reopenedDatabase = try SQLiteDatabase(location: .file(databaseFileURL))
        let titles = try reopenedDatabase.rows("SELECT title FROM notes").compactMap { $0.string("title") }
        #expect(titles == ["saved"])
    }

    @Test func aFileThatIsNotADatabaseFailsToOpen() throws {
        let throwawayFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SQLiteDatabaseTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: throwawayFolderURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let notADatabaseURL = throwawayFolderURL.appendingPathComponent("garbage.sqlite")
        try Data(repeating: 0x41, count: 4_096).write(to: notADatabaseURL)

        #expect(throws: SQLiteError.self) {
            _ = try SQLiteDatabase(location: .file(notADatabaseURL))
        }
    }
}
