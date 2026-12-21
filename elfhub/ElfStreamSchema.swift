//
//  ElfStreamSchema.swift
//  elfhub
//
//  The tables of an Elf's stream database (one per Elf, owned by
//  `ElfStreamStore`) and the version number that says which layout a file has.
//  `migrate` makes the tables in a new database, does nothing to a current
//  one, and refuses one made by a newer elfhub rather than guessing at it.
//
//  messages       one row per message, in the order they happened (`sequence`)
//  sessions       runs of messages with no long gap; each carries its own
//                 "read outside content" mark (the safety mark's new home)
//  summary        the one running summary of the older part of the stream
//  messages_fts   full-text index over messages.text, kept in step by triggers
//

import Foundation

nonisolated enum ElfStreamSchemaError: Error, Equatable {
    /// The file's version is higher than this build knows: it was written by a newer elfhub and is left untouched.
    case createdByANewerVersion(foundVersion: Int)
}

nonisolated enum ElfStreamSchema {
    /// Raise this and add the upgrade step to `migrate` whenever the tables change after a release.
    static let currentVersion = 1

    /// Brings `database` to `currentVersion`, all or nothing: a new database gets every table, an older one each step it
    /// is missing, a current one is left as it is.
    static func migrate(_ database: SQLiteDatabase) throws {
        let foundVersion = try database.userVersion
        guard foundVersion <= currentVersion else {
            throw ElfStreamSchemaError.createdByANewerVersion(foundVersion: foundVersion)
        }
        guard foundVersion < currentVersion else { return }

        // Every step and the version number share one transaction, so a step that fails leaves the file exactly as it
        // was found: never tables with no version, and never a half-upgraded layout.
        try database.inTransaction {
            if foundVersion < 1 {
                for statement in versionOneStatements {
                    try database.execute(statement)
                }
            }
            // A later release adds its step here, after raising `currentVersion`:
            // if foundVersion < 2 { try applyVersionTwoChanges(to: database) }
            try database.setUserVersion(currentVersion)
        }
    }

    private static let versionOneStatements: [String] = [
        // AUTOINCREMENT: a sequence number is never handed out twice, even after the newest message is deleted, because
        // the summary says which sequence it covers through and a reused number would make a new message look covered.
        """
        CREATE TABLE messages (
            sequence INTEGER PRIMARY KEY AUTOINCREMENT,
            identifier TEXT NOT NULL UNIQUE,
            created_at REAL NOT NULL,
            role TEXT NOT NULL,
            input_source TEXT,
            text TEXT NOT NULL,
            payload_json TEXT,
            session_identifier TEXT NOT NULL,
            turn_read_outside_content INTEGER NOT NULL DEFAULT 0
        )
        """,
        "CREATE INDEX messages_by_session ON messages (session_identifier)",
        "CREATE INDEX messages_by_date ON messages (created_at)",

        """
        CREATE TABLE sessions (
            identifier TEXT PRIMARY KEY,
            started_at REAL NOT NULL,
            last_activity_at REAL NOT NULL,
            read_outside_content INTEGER NOT NULL DEFAULT 0,
            outside_content_kinds TEXT NOT NULL DEFAULT '[]',
            ended_reason TEXT
        )
        """,

        // `id = 1` makes a second row impossible: a stream has one summary.
        """
        CREATE TABLE summary (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            text TEXT NOT NULL,
            covers_through_sequence INTEGER NOT NULL,
            updated_at REAL NOT NULL,
            user_edited INTEGER NOT NULL DEFAULT 0,
            is_stale INTEGER NOT NULL DEFAULT 0
        )
        """,

        // External content: the index holds the words, `messages` holds the text, so the text isn't stored twice.
        // unicode61 with remove_diacritics 2 ignores case and accents, so "cafe" finds "Café".
        """
        CREATE VIRTUAL TABLE messages_fts USING fts5(
            text,
            content = 'messages',
            content_rowid = 'sequence',
            tokenize = 'unicode61 remove_diacritics 2'
        )
        """,

        // An external-content index is not updated by SQLite itself; these keep it in step. A delete must give the old
        // text back to the index so it knows which words to forget.
        """
        CREATE TRIGGER messages_after_insert AFTER INSERT ON messages BEGIN
            INSERT INTO messages_fts (rowid, text) VALUES (new.sequence, new.text);
        END
        """,
        """
        CREATE TRIGGER messages_after_delete AFTER DELETE ON messages BEGIN
            INSERT INTO messages_fts (messages_fts, rowid, text) VALUES ('delete', old.sequence, old.text);
        END
        """,
        // Only a change to the text touches the index; a message's cards or footnotes changing does not.
        """
        CREATE TRIGGER messages_after_text_update AFTER UPDATE OF text ON messages BEGIN
            INSERT INTO messages_fts (messages_fts, rowid, text) VALUES ('delete', old.sequence, old.text);
            INSERT INTO messages_fts (rowid, text) VALUES (new.sequence, new.text);
        END
        """,
    ]
}
