//
//  SQLiteDatabase.swift
//  elfhub
//
//  A small read-write layer over the system's SQLite (the C API, no package),
//  made for the Elf streams (`ElfStreamSchema`, then `ElfStreamStore`): values
//  bound by position and read back by column name, transactions that roll back
//  when their work throws, WAL for files. Not thread safe on purpose: one
//  database belongs to one actor, which is the only thing that touches it.
//  (Messages' read-only reader in ContactsAndMessagesSources.swift is separate.)
//

import Foundation
import SQLite3

/// One value going into a statement's "?" or coming out of a result column.
nonisolated enum SQLiteValue: Equatable, Sendable {
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
    case null
}

/// One result row, read by column name (the name in the query, or its `AS` alias).
nonisolated struct SQLiteRow: Sendable {
    private let valuesByColumnName: [String: SQLiteValue]

    fileprivate init(valuesByColumnName: [String: SQLiteValue]) {
        self.valuesByColumnName = valuesByColumnName
    }

    /// The column's value; `.null` when the row has no column of that name.
    subscript(column: String) -> SQLiteValue {
        valuesByColumnName[column] ?? .null
    }

    /// The column's integer, or nil when it is NULL, missing or not an integer.
    func int64(_ column: String) -> Int64? {
        if case let .integer(integerValue) = self[column] { return integerValue }
        return nil
    }

    /// The column's real number, or nil when it is NULL, missing or not a number. An integer reads as its Double, because
    /// a value SQLite stored as a whole number in a number column is still a number to the caller.
    func double(_ column: String) -> Double? {
        switch self[column] {
        case let .real(realValue):
            return realValue
        case let .integer(integerValue):
            return Double(integerValue)
        default:
            return nil
        }
    }

    /// The column's text, or nil when it is NULL, missing or not text.
    func string(_ column: String) -> String? {
        if case let .text(textValue) = self[column] { return textValue }
        return nil
    }

    /// The column's bytes, or nil when it is NULL, missing or not a blob.
    func data(_ column: String) -> Data? {
        if case let .blob(blobValue) = self[column] { return blobValue }
        return nil
    }
}

nonisolated enum SQLiteDatabaseLocation {
    case file(URL)
    /// A database that lives only in memory and is gone when the object is; each one is separate.
    case inMemory
}

/// SQLite said no: its result code (the main one, e.g. 1 for an error, 19 for a constraint) and its own words.
nonisolated struct SQLiteError: Error, Equatable {
    let resultCode: Int32
    let message: String
}

nonisolated final class SQLiteDatabase {
    private let databaseHandle: OpaquePointer
    /// `close()` was called: the connection is gone and every statement after it throws.
    private var isClosed = false

    /// SQLite copies a bound value (SQLITE_TRANSIENT), so nothing handed to a statement has to outlive the call.
    private static let copyBoundValue = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// How long a statement waits for a lock another connection holds (a second elfhub on the same file, a backup tool
    /// reading it) before it fails with "database is locked". Without it the answer is an immediate failure.
    static let busyTimeoutInMilliseconds: Int64 = 2_000

    /// A file database must really be in WAL mode: SQLite answers "delete" (or another mode) when it can't switch, for
    /// example on a file system without shared memory, and every promise built on WAL would then be false.
    static func requireWriteAheadLogging(reportedJournalMode: String) throws {
        guard reportedJournalMode.lowercased() == "wal" else {
            throw SQLiteError(
                resultCode: SQLITE_ERROR,
                message: "The database file can't use write-ahead logging (it answered \"\(reportedJournalMode)\")."
            )
        }
    }

    /// Opens the database, creating a file that isn't there yet (its folder must exist). A file that isn't a SQLite
    /// database throws here, so the caller can set it aside instead of writing over it.
    init(location: SQLiteDatabaseLocation) throws {
        let databasePath: String
        switch location {
        case let .file(databaseFileURL):
            databasePath = databaseFileURL.path
        case .inMemory:
            databasePath = ":memory:"
        }

        // NOMUTEX: SQLite does no locking of its own because the one owning actor already serializes every call.
        let openFlags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        var openedHandle: OpaquePointer?
        let openResult = sqlite3_open_v2(databasePath, &openedHandle, openFlags, nil)
        guard openResult == SQLITE_OK, let openedHandle else {
            let reason = openedHandle.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite couldn't allocate a database"
            sqlite3_close_v2(openedHandle)
            throw SQLiteError(resultCode: openResult, message: reason)
        }

        sqlite3_busy_timeout(openedHandle, Int32(Self.busyTimeoutInMilliseconds))

        // WAL: a write never blocks on readers and a crash mid-write can't leave a half-written page behind. It is a
        // property of the file, so it is set once at open; asking for it on an in-memory database does nothing useful.
        // This is also the first read of the file, which is where "file is not a database" shows up.
        if case .file = location {
            do {
                let reportedJournalMode = try Self.journalModeAfterRequestingWriteAheadLogging(of: openedHandle)
                try Self.requireWriteAheadLogging(reportedJournalMode: reportedJournalMode)
            } catch {
                sqlite3_close_v2(openedHandle)
                throw error
            }
        }

        databaseHandle = openedHandle
    }

    deinit {
        if !isClosed {
            sqlite3_close_v2(databaseHandle)
        }
    }

    /// Closes the connection now rather than when the last reference goes, so the file can be removed with nothing
    /// left open on it (a deleted Elf's stream). Every statement after it throws; closing twice does nothing.
    func close() {
        guard !isClosed else { return }
        sqlite3_close_v2(databaseHandle)
        isClosed = true
    }

    // MARK: - Statements

    /// Runs one statement (an insert, update, delete, create or pragma) and ignores any rows it returns.
    func execute(_ statement: String, _ bindings: [SQLiteValue] = []) throws {
        try withPreparedStatement(statement, bindings) { preparedStatement in
            var stepResult = sqlite3_step(preparedStatement)
            while stepResult == SQLITE_ROW {
                stepResult = sqlite3_step(preparedStatement)
            }
            guard stepResult == SQLITE_DONE else { throw currentError(resultCode: stepResult) }
        }
    }

    /// Runs one query and returns all its rows, in order. Rows are read by column name, so two result columns with the
    /// same name collapse to the later one: give each an `AS` alias when a query selects the same name twice.
    func rows(_ query: String, _ bindings: [SQLiteValue] = []) throws -> [SQLiteRow] {
        try withPreparedStatement(query, bindings) { preparedStatement in
            let columnCount = sqlite3_column_count(preparedStatement)
            let columnNames = (0 ..< columnCount).map { columnIndex in
                String(cString: sqlite3_column_name(preparedStatement, columnIndex))
            }

            var collectedRows: [SQLiteRow] = []
            var stepResult = sqlite3_step(preparedStatement)
            while stepResult == SQLITE_ROW {
                var valuesByColumnName: [String: SQLiteValue] = [:]
                for columnIndex in 0 ..< columnCount {
                    valuesByColumnName[columnNames[Int(columnIndex)]] = Self.value(inColumn: columnIndex, of: preparedStatement)
                }
                collectedRows.append(SQLiteRow(valuesByColumnName: valuesByColumnName))
                stepResult = sqlite3_step(preparedStatement)
            }
            guard stepResult == SQLITE_DONE else { throw currentError(resultCode: stepResult) }
            return collectedRows
        }
    }

    /// Runs `work` as one all-or-nothing change: it is kept when `work` returns and undone when it throws (or when
    /// the commit fails). Transactions don't nest; starting one inside another throws SQLite's own error.
    func inTransaction<T>(_ work: () throws -> T) throws -> T {
        // IMMEDIATE takes the write lock now, so a transaction that will write never fails halfway on upgrading to it.
        try execute("BEGIN IMMEDIATE")
        do {
            let workResult = try work()
            try execute("COMMIT")
            return workResult
        } catch {
            // After a failed COMMIT the transaction may still be open; after some errors SQLite already ended it, and
            // then this ROLLBACK reports "no transaction is active", which is no news. The first error is the one to show.
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// The row identifier SQLite gave the latest successful insert on this connection.
    var lastInsertedRowIdentifier: Int64 {
        sqlite3_last_insert_rowid(databaseHandle)
    }

    // MARK: - File header values

    /// The number kept in the database file's header for the app's own use (the schema version; 0 in a new file).
    var userVersion: Int {
        get throws {
            let versionRow = try rows("PRAGMA user_version").first
            return Int(versionRow?.int64("user_version") ?? 0)
        }
    }

    func setUserVersion(_ version: Int) throws {
        // A pragma can't take a bound value; an Int has nothing in it that could change the statement.
        try execute("PRAGMA user_version = \(version)")
    }

    /// Whether SQLite's own check of the file's structure finds nothing wrong. An unreadable database counts as failing.
    func integrityCheckPasses() -> Bool {
        guard let checkRows = try? rows("PRAGMA integrity_check") else { return false }
        return checkRows.count == 1 && checkRows[0].string("integrity_check") == "ok"
    }

    // MARK: - Preparing, binding, reading

    /// Prepares one statement, binds `bindings` to its "?" in order, hands it to `work` and always finalizes it.
    private func withPreparedStatement<T>(
        _ statementText: String,
        _ bindings: [SQLiteValue],
        _ work: (OpaquePointer) throws -> T
    ) throws -> T {
        guard !isClosed else { throw SQLiteError(resultCode: SQLITE_MISUSE, message: "The database was closed.") }
        var preparedStatement: OpaquePointer?
        var prepareResult: Int32 = SQLITE_OK
        var textAfterStatementIsMoreSQL = false
        // The tail pointer SQLite hands back points into the C string, so it is only read while that string is alive.
        statementText.withCString { statementCString in
            var textAfterStatement: UnsafePointer<CChar>?
            prepareResult = sqlite3_prepare_v2(databaseHandle, statementCString, -1, &preparedStatement, &textAfterStatement)
            guard prepareResult == SQLITE_OK, let textAfterStatement else { return }
            // SQLite prepares only the first statement of a text and leaves the rest unread, which would silently drop
            // a second insert. Preparing the rest tells SQL from nothing: blank space, semicolons and comments prepare to
            // no statement at all and are fine; anything else (a statement, or text that isn't one) is a mistake.
            var statementAfterThisOne: OpaquePointer?
            let prepareAfterResult = sqlite3_prepare_v2(databaseHandle, textAfterStatement, -1, &statementAfterThisOne, nil)
            textAfterStatementIsMoreSQL = prepareAfterResult != SQLITE_OK || statementAfterThisOne != nil
            sqlite3_finalize(statementAfterThisOne)
        }
        guard prepareResult == SQLITE_OK else {
            sqlite3_finalize(preparedStatement)
            throw currentError(resultCode: prepareResult)
        }
        guard let preparedStatement else {
            throw SQLiteError(resultCode: SQLITE_MISUSE, message: "The statement is empty.")
        }
        defer { sqlite3_finalize(preparedStatement) }

        guard !textAfterStatementIsMoreSQL else {
            throw SQLiteError(resultCode: SQLITE_MISUSE, message: "Only one statement can be run at a time.")
        }

        // Too few bindings would leave a "?" silently NULL, too many would be dropped: either is a mistake in the caller.
        let placeholderCount = Int(sqlite3_bind_parameter_count(preparedStatement))
        guard placeholderCount == bindings.count else {
            throw SQLiteError(
                resultCode: SQLITE_RANGE,
                message: "The statement has \(placeholderCount) placeholders but \(bindings.count) values were given."
            )
        }
        for (bindingIndex, binding) in bindings.enumerated() {
            let bindResult = bind(binding, toPlaceholderAt: Int32(bindingIndex + 1), of: preparedStatement)
            guard bindResult == SQLITE_OK else { throw currentError(resultCode: bindResult) }
        }

        return try work(preparedStatement)
    }

    private func bind(_ value: SQLiteValue, toPlaceholderAt position: Int32, of preparedStatement: OpaquePointer) -> Int32 {
        switch value {
        case let .integer(integerValue):
            return sqlite3_bind_int64(preparedStatement, position, integerValue)
        case let .real(realValue):
            return sqlite3_bind_double(preparedStatement, position, realValue)
        case let .text(textValue):
            var mutableTextValue = textValue
            return mutableTextValue.withUTF8 { utf8Bytes in
                // An empty buffer has no address, and SQLite binds NULL for a null pointer; an empty text is not NULL.
                guard let firstByteAddress = utf8Bytes.baseAddress else {
                    return sqlite3_bind_text(preparedStatement, position, "", 0, Self.copyBoundValue)
                }
                // The length is passed in bytes so that a zero character inside the text doesn't end it early.
                return firstByteAddress.withMemoryRebound(to: CChar.self, capacity: utf8Bytes.count) { characterPointer in
                    sqlite3_bind_text(preparedStatement, position, characterPointer, Int32(utf8Bytes.count), Self.copyBoundValue)
                }
            }
        case let .blob(blobValue):
            return blobValue.withUnsafeBytes { rawBytes in
                guard let firstByteAddress = rawBytes.baseAddress else {
                    return sqlite3_bind_zeroblob(preparedStatement, position, 0)
                }
                return sqlite3_bind_blob(preparedStatement, position, firstByteAddress, Int32(rawBytes.count), Self.copyBoundValue)
            }
        case .null:
            return sqlite3_bind_null(preparedStatement, position)
        }
    }

    private static func value(inColumn columnIndex: Int32, of preparedStatement: OpaquePointer) -> SQLiteValue {
        switch sqlite3_column_type(preparedStatement, columnIndex) {
        case SQLITE_INTEGER:
            return .integer(sqlite3_column_int64(preparedStatement, columnIndex))
        case SQLITE_FLOAT:
            return .real(sqlite3_column_double(preparedStatement, columnIndex))
        case SQLITE_TEXT:
            // Read by byte count, not as a C string, so a text with a zero character in it comes back whole.
            guard let textPointer = sqlite3_column_text(preparedStatement, columnIndex) else { return .text("") }
            let byteCount = Int(sqlite3_column_bytes(preparedStatement, columnIndex))
            return .text(String(decoding: UnsafeBufferPointer(start: textPointer, count: byteCount), as: UTF8.self))
        case SQLITE_BLOB:
            // SQLite gives no pointer for an empty blob.
            guard let blobPointer = sqlite3_column_blob(preparedStatement, columnIndex) else { return .blob(Data()) }
            return .blob(Data(bytes: blobPointer, count: Int(sqlite3_column_bytes(preparedStatement, columnIndex))))
        default:
            return .null
        }
    }

    /// Asks for WAL and returns the mode SQLite says the file is in afterwards. Runs on a bare handle because it happens
    /// during `init`, before the object exists.
    private static func journalModeAfterRequestingWriteAheadLogging(of openedHandle: OpaquePointer) throws -> String {
        var preparedStatement: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(openedHandle, "PRAGMA journal_mode = WAL", -1, &preparedStatement, nil)
        defer { sqlite3_finalize(preparedStatement) }
        guard prepareResult == SQLITE_OK, let preparedStatement else {
            throw SQLiteError(resultCode: prepareResult, message: String(cString: sqlite3_errmsg(openedHandle)))
        }
        let stepResult = sqlite3_step(preparedStatement)
        guard stepResult == SQLITE_ROW else {
            throw SQLiteError(resultCode: stepResult, message: String(cString: sqlite3_errmsg(openedHandle)))
        }
        guard case let .text(reportedJournalMode) = value(inColumn: 0, of: preparedStatement) else {
            throw SQLiteError(resultCode: SQLITE_ERROR, message: "SQLite didn't say which journal mode the file is in.")
        }
        return reportedJournalMode
    }

    private func currentError(resultCode: Int32) -> SQLiteError {
        SQLiteError(resultCode: resultCode, message: String(cString: sqlite3_errmsg(databaseHandle)))
    }
}
