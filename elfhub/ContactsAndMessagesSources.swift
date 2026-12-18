//
//  ContactsAndMessagesSources.swift
//  elfhub
//
//  The seams behind the Contacts and Messages tool groups (Reach R5), beside
//  Calendar's and Reminders' in MacDataSources: `ContactsDataSource` (the
//  Contacts framework in the app, ContactsFrameworkDataSource) and
//  `MessagesDataSource` (the Messages database, read only, through the
//  system's SQLite). In-memory stand-ins serve the unit-test host; the tests
//  read a database they make in a temporary folder, never the real chat.db.
//  Also here: which messages look like one-time codes (left out) and the
//  small decoder for message text kept only in `attributedBody`.
//

import Foundation
import SQLite3

// MARK: - Contacts

/// The fields a lookup may return besides the name, only when the user asked about them.
nonisolated enum MacContactField: String, CaseIterable, Codable, Sendable {
    case phone
    case email
    case birthday
    case address
}

/// One person, with only the fields a lookup asked for filled in.
nonisolated struct MacContact: Equatable, Sendable {
    var name: String
    /// "mobile: +1 415 555 0134".
    var phoneNumbers: [String] = []
    var emailAddresses: [String] = []
    /// "1990-05-04", or "--05-04" without a year.
    var birthday: String?
    /// One line each: "home: 1 Main St, Springfield".
    var postalAddresses: [String] = []

    /// The same person with only the asked-for fields (and at most `maximumValuesPerField` of each).
    func keepingOnly(_ fields: Set<MacContactField>, maximumValuesPerField: Int) -> MacContact {
        MacContact(
            name: name,
            phoneNumbers: fields.contains(.phone) ? Array(phoneNumbers.prefix(maximumValuesPerField)) : [],
            emailAddresses: fields.contains(.email) ? Array(emailAddresses.prefix(maximumValuesPerField)) : [],
            birthday: fields.contains(.birthday) ? birthday : nil,
            postalAddresses: fields.contains(.address) ? Array(postalAddresses.prefix(maximumValuesPerField)) : []
        )
    }
}

/// What one lookup found: the first few people, and how many matched in all.
nonisolated struct MacContactLookupResult: Equatable, Sendable {
    let matches: [MacContact]
    let totalMatchCount: Int
}

/// The user's contacts, behind a seam. There is no way to list them: every
/// lookup needs a name, and only the fields asked for are read.
@MainActor
protocol ContactsDataSource: AnyObject {
    var accessStatus: MacDataAccessStatus { get }
    /// Asks macOS (only when the user turns the switch on, or presses Allow access).
    func requestFullAccess() async -> MacDataAccessStatus
    /// Async, so the Contacts store is read off the main thread.
    func contacts(matchingName name: String, fields: Set<MacContactField>, limit: Int) async throws -> MacContactLookupResult
    /// The name of the person in Contacts with this phone number or email, if anyone has it.
    func name(forHandle handle: String) async throws -> String?
}

/// Contacts kept in memory: the unit-test host's and the tests' store.
@MainActor
final class InMemoryContactsDataSource: ContactsDataSource {
    var accessStatus: MacDataAccessStatus
    var accessStatusAfterRequest: MacDataAccessStatus
    var storedContacts: [MacContact]
    /// What each lookup asked for, so tests can see nothing more was read.
    private(set) var lookups: [(name: String, fields: Set<MacContactField>)] = []

    init(accessStatus: MacDataAccessStatus = .notDetermined, contacts: [MacContact] = []) {
        self.accessStatus = accessStatus
        self.accessStatusAfterRequest = accessStatus == .notDetermined ? .granted : accessStatus
        self.storedContacts = contacts
    }

    func requestFullAccess() async -> MacDataAccessStatus {
        accessStatus = accessStatusAfterRequest
        return accessStatus
    }

    func contacts(matchingName name: String, fields: Set<MacContactField>, limit: Int) async throws -> MacContactLookupResult {
        guard accessStatus == .granted else { throw MacDataSourceError.noAccess }
        lookups.append((name, fields))
        // Every word of the name in the person's name, as the Contacts framework matches.
        let nameWords = name.split(whereSeparator: \.isWhitespace).map(String.init)
        let matchingContacts = storedContacts.filter { contact in
            nameWords.allSatisfy { contact.name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        return MacContactLookupResult(
            matches: matchingContacts.prefix(limit).map { $0.keepingOnly(fields, maximumValuesPerField: ContactsAndMessagesTools.maximumValuesPerField) },
            totalMatchCount: matchingContacts.count
        )
    }

    func name(forHandle handle: String) async throws -> String? {
        guard accessStatus == .granted else { throw MacDataSourceError.noAccess }
        return storedContacts.first { contact in
            if handle.contains("@") {
                return contact.emailAddresses.contains { $0.range(of: handle, options: .caseInsensitive) != nil }
            }
            return contact.phoneNumbers.contains { MessagesHandleText.isSamePhoneNumber($0, handle) }
        }?.name
    }
}

// MARK: - Messages

/// One message as read from the Messages database.
nonisolated struct MacMessage: Equatable, Sendable {
    let date: Date
    let isFromMe: Bool
    /// Who sent it (a phone number or an email), when it isn't from the user.
    let senderHandle: String?
    /// The conversation's own name, else its phone number or email.
    let conversationName: String
    let text: String
    /// The conversation has no name of its own, so `conversationName` is its phone number or email.
    var conversationNameIsAHandle = false
}

/// What to look for. A search always has words or a conversation: never "everything".
nonisolated struct MacMessagesQuery: Equatable, Sendable {
    /// Words that must all be in a message.
    var searchText: String?
    /// A person's phone number or email, or a conversation's name.
    var conversation: String?
    var fromDate: Date?
    var toDate: Date?
    /// How many to read at most, newest first.
    var candidateLimit: Int
}

nonisolated struct MacMessagesReadResult: Equatable, Sendable {
    /// Newest first.
    var messages: [MacMessage]
    /// Messages whose text is kept only in a form that couldn't be read.
    var unreadableCount: Int
    /// The search reached its time limit (`MessagesDatabaseDataSource.queryTimeLimitSeconds`)
    /// and stopped: `messages` is what it found until then.
    var stoppedAtTimeLimit = false
}

nonisolated enum MessagesDatabaseError: LocalizedError, Equatable {
    case couldNotOpen(String)
    case couldNotRead(String)

    var errorDescription: String? {
        switch self {
        case let .couldNotOpen(reason): return "the Messages database couldn't be opened (\(reason))."
        case let .couldNotRead(reason): return "the Messages database couldn't be read (\(reason))."
        }
    }
}

/// The user's messages, behind a seam: read only, nothing to send with.
@MainActor
protocol MessagesDataSource: AnyObject {
    /// `.granted` when elfhub can read the database (Full Disk Access), `.denied`
    /// when macOS blocks it, `.unavailable` when Messages has no database here.
    var accessStatus: MacDataAccessStatus { get }
    /// Async, so the database is read off the main thread.
    func messages(matching query: MacMessagesQuery) async throws -> MacMessagesReadResult
}

/// Messages kept in memory: the unit-test host's store.
@MainActor
final class InMemoryMessagesDataSource: MessagesDataSource {
    var accessStatus: MacDataAccessStatus
    var storedMessages: [MacMessage]

    init(accessStatus: MacDataAccessStatus = .denied, messages: [MacMessage] = []) {
        self.accessStatus = accessStatus
        self.storedMessages = messages
    }

    func messages(matching query: MacMessagesQuery) async throws -> MacMessagesReadResult {
        guard accessStatus == .granted else { throw MacDataSourceError.noAccess }
        let matchingMessages = storedMessages
            .filter { message in
                MessagesSearchMatching.textMatches(message.text, searchText: query.searchText)
                    && (query.conversation.map { MessagesSearchMatching.conversationMatches(message, conversation: $0) } ?? true)
                    && (query.fromDate.map { message.date >= $0 } ?? true)
                    && (query.toDate.map { message.date < $0 } ?? true)
            }
            .sorted { $0.date > $1.date }
        return MacMessagesReadResult(messages: Array(matchingMessages.prefix(query.candidateLimit)), unreadableCount: 0)
    }
}

/// How words and a conversation match, the same for the database and the stand-in.
nonisolated enum MessagesSearchMatching {
    static func searchWords(_ searchText: String?) -> [String] {
        (searchText ?? "").split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.isEmpty }
    }

    /// Every word in the text, case and accents aside.
    static func textMatches(_ text: String, searchText: String?) -> Bool {
        searchWords(searchText).allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// The digits of a phone number written any way ("(415) 555-0134" → "4155550134"), when it has at least four.
    static func phoneDigits(_ conversation: String) -> String? {
        let digits = conversation.filter(\.isNumber)
        let otherCharacters = conversation.filter { !$0.isNumber && !" +-().".contains($0) }
        return digits.count >= 4 && otherCharacters.isEmpty ? String(digits) : nil
    }

    static func conversationMatches(_ message: MacMessage, conversation: String) -> Bool {
        let trimmedConversation = conversation.trimmingCharacters(in: .whitespacesAndNewlines)
        if let digits = phoneDigits(trimmedConversation) {
            return [message.senderHandle ?? "", message.conversationName].contains { $0.filter(\.isNumber).contains(digits) }
        }
        return [message.senderHandle ?? "", message.conversationName].contains {
            $0.range(of: trimmedConversation, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

// MARK: Handles

/// How a phone number or email from Messages reads to the model when it isn't
/// shown as the person's name: masked ("phone ending 42", "j…@example.com"),
/// so a raw number or address never reaches the model. A business's sender
/// name ("AMAZON") or short code stays as it is.
nonisolated enum MessagesHandleText {
    static func masked(_ handle: String) -> String {
        let trimmedHandle = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let atIndex = trimmedHandle.firstIndex(of: "@") {
            let domain = trimmedHandle[trimmedHandle.index(after: atIndex)...]
            guard let firstCharacter = trimmedHandle.first, firstCharacter != "@" else { return "an email address" }
            return "\(firstCharacter)…@\(domain)"
        }
        if !MessagesOneTimeCodeFilter.isBusinessSender(trimmedHandle) {
            return "phone ending " + String(trimmedHandle.filter(\.isNumber).suffix(2))
        }
        return trimmedHandle
    }

    /// The same number however it's written: equal digits, or one ending the other with at least seven.
    static func isSamePhoneNumber(_ firstNumber: String, _ secondNumber: String) -> Bool {
        let firstDigits = firstNumber.filter(\.isNumber)
        let secondDigits = secondNumber.filter(\.isNumber)
        guard firstDigits.count >= 7, secondDigits.count >= 7 else { return false }
        return firstDigits.hasSuffix(secondDigits) || secondDigits.hasSuffix(firstDigits)
    }
}

// MARK: One-time codes

/// Which messages look like one-time codes, which elfhub never reads to a
/// model: a message is left out whole when it holds a code-like token (4 to
/// 8 digits, "123 456", "G-123456", or 6 to 8 letters mixed with digits,
/// either case) and either a word about codes, passwords, signing in or
/// verifying — matched by stem, so "codice", "kodunuz", "verificatiecode",
/// "Sicherheitscode", "код" and "пароль" count — or a business sender: any
/// handle that is neither a phone number nor an email (a short code like
/// "72975", a name like "AMAZON"). A dated "code review at 1530" is left out
/// too: leaving out too much costs less than reading a code to a model.
nonisolated enum MessagesOneTimeCodeFilter {
    private static let codeTokenPattern = try! NSRegularExpression(pattern: #"""
    (?<![\p{L}\p{N}])(?:[A-Z]{1,4}-)?\d{4,8}(?![\p{L}\p{N}])|(?<![\p{L}\p{N}])\d{3}[ -]\d{3}(?![\p{L}\p{N}])|(?<![\p{L}\p{N}])(?=[A-Za-z0-9]*\d)(?=[A-Za-z0-9]*[A-Za-z])[A-Za-z0-9]{6,8}(?![\p{L}\p{N}])
    """#)
    /// Stems, so a word is caught in any language that builds on them ("code" ending a word included).
    private static let codeWordPattern = try! NSRegularExpression(pattern: #"""
    (?i)(?<![\p{L}])(?:\p{L}*c[oó]d\p{L}*|kod\p{L}*|\p{L}*код\p{L}*|\p{L}*парол\p{L}*|passcode|password|otp|one[- ]?time|verification|verify|verifying|security|log[- ]?in|login|sign[- ]?in|2fa|two[- ]?factor|authenticat\p{L}*|pin|confirm\p{L}*|verificaci[oó]n|best[aä]tigung\p{L}*)(?![\p{L}])
    """#)
    /// Words written without spaces between them, so matched as they stand.
    private static let codeWordsWithoutSpaces = ["验证码", "驗證碼", "認証", "確認コード", "コード", "인증", "코드"]

    static func looksLikeAOneTimeCode(_ text: String, senderHandle: String?) -> Bool {
        let textRange = NSRange(text.startIndex..., in: text)
        guard codeTokenPattern.firstMatch(in: text, range: textRange) != nil else { return false }
        if codeWordPattern.firstMatch(in: text, range: textRange) != nil { return true }
        if codeWordsWithoutSpaces.contains(where: text.contains) { return true }
        if let senderHandle, isBusinessSender(senderHandle) { return true }
        return false
    }

    /// A sender that is neither a phone number (at least seven digits, written with
    /// only "+", spaces, dashes, dots or brackets besides) nor an email: a short code
    /// like "72975" or a business's name.
    static func isBusinessSender(_ senderHandle: String) -> Bool {
        let trimmedHandle = senderHandle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHandle.isEmpty else { return false }
        if trimmedHandle.contains("@") { return false }
        let digitCount = trimmedHandle.filter(\.isNumber).count
        let isWrittenLikeAPhoneNumber = trimmedHandle.allSatisfy { $0.isNumber || " +-().".contains($0) }
        return !(isWrittenLikeAPhoneNumber && digitCount >= 7)
    }
}

// MARK: attributedBody

/// Newer macOS keeps some messages' text only in `attributedBody`, an
/// NSAttributedString archived as a typedstream. Rather than unarchive it
/// (which would run Foundation's decoder on a file another app writes),
/// this reads the one string it holds by the stream's layout: the class
/// name "NSString" (or "NSMutableString"), then within a few bytes "+" and
/// the string's length (one byte under 0x80, or 0x81 and two bytes, or 0x82
/// and four, little-endian), then that many bytes of UTF-8. Every step is
/// bounds-checked; anything else is "couldn't read", never a guess.
nonisolated enum MessagesAttributedBodyDecoder {
    /// The longest text it will read.
    static let maximumTextBytes = 100_000
    /// The class name sits near the start; it isn't looked for further in.
    private static let markerSearchBytes = 4_096
    private static let lengthMarkerSearchBytes = 16
    private static let stringTypeMarker: UInt8 = 0x2B

    static func text(fromAttributedBody attributedBody: Data) -> String? {
        let bytes = [UInt8](attributedBody)
        guard let classNameEnd = endIndex(of: Array("NSString".utf8), in: bytes)
                ?? endIndex(of: Array("NSMutableString".utf8), in: bytes) else { return nil }
        var index = classNameEnd
        let lengthMarkerSearchEnd = min(bytes.count, classNameEnd + lengthMarkerSearchBytes)
        while index < lengthMarkerSearchEnd && bytes[index] != stringTypeMarker { index += 1 }
        guard index < lengthMarkerSearchEnd else { return nil }
        index += 1
        guard index < bytes.count else { return nil }
        let textLength: Int
        switch bytes[index] {
        case 0x81:
            guard index + 2 < bytes.count else { return nil }
            textLength = Int(bytes[index + 1]) | Int(bytes[index + 2]) << 8
            index += 3
        case 0x82:
            guard index + 4 < bytes.count else { return nil }
            textLength = Int(bytes[index + 1]) | Int(bytes[index + 2]) << 8 | Int(bytes[index + 3]) << 16 | Int(bytes[index + 4]) << 24
            index += 5
        case let lengthByte where lengthByte < 0x80:
            textLength = Int(lengthByte)
            index += 1
        default:
            return nil
        }
        guard textLength > 0, textLength <= maximumTextBytes, index + textLength <= bytes.count else { return nil }
        return String(bytes: bytes[index..<(index + textLength)], encoding: .utf8)
    }

    private static func endIndex(of marker: [UInt8], in bytes: [UInt8]) -> Int? {
        let searchEnd = min(bytes.count, markerSearchBytes) - marker.count
        guard searchEnd >= 0 else { return nil }
        for startIndex in 0...searchEnd where bytes[startIndex] == marker[0] {
            if Array(bytes[startIndex..<(startIndex + marker.count)]) == marker { return startIndex + marker.count }
        }
        return nil
    }
}

// MARK: The Messages database

/// The Messages database (`~/Library/Messages/chat.db`), read in place, read
/// only: opened with SQLite's read-only mode (`mode=ro`) and `query_only`
/// on, so the database file and its write-ahead log (-wal) are never
/// written (SQLite may still create or update the -shm index beside them,
/// as any reader does, and can't checkpoint the log),
/// and never copied. Reading it needs Full Disk Access; without it the open
/// fails, which `accessStatus` reports before any tool is offered.
/// Nonisolated: every query runs on a background thread, never the main one,
/// and stops after `queryTimeLimitSeconds` (SQLite's progress handler
/// interrupts it, and the loop that decodes rows checks the same deadline).
nonisolated final class MessagesDatabaseDataSource: MessagesDataSource, Sendable {
    static var defaultDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db")
    }

    /// How long one search may take before it stops with what it found.
    static let defaultQueryTimeLimitSeconds: Double = 5
    /// SQLite calls the progress handler after this many virtual-machine steps.
    private static let progressHandlerStepInterval: Int32 = 1_000

    let databaseURL: URL
    let queryTimeLimitSeconds: Double

    init(databaseURL: URL = MessagesDatabaseDataSource.defaultDatabaseURL, queryTimeLimitSeconds: Double = MessagesDatabaseDataSource.defaultQueryTimeLimitSeconds) {
        self.databaseURL = databaseURL
        self.queryTimeLimitSeconds = queryTimeLimitSeconds
    }

    var accessStatus: MacDataAccessStatus { Self.accessStatus(ofDatabaseAt: databaseURL) }

    /// Whether the file can be opened for reading: macOS answers "not permitted" without Full Disk Access.
    static func accessStatus(ofDatabaseAt databaseURL: URL) -> MacDataAccessStatus {
        let fileDescriptor = open(databaseURL.path, O_RDONLY)
        if fileDescriptor >= 0 {
            close(fileDescriptor)
            return .granted
        }
        switch errno {
        case ENOENT, ENOTDIR: return .unavailable
        default: return .denied
        }
    }

    /// Messages store times as nanoseconds since 2001 (seconds in very old databases).
    static func date(fromMessagesTime messagesTime: Int64) -> Date {
        let seconds = messagesTime > 1_000_000_000_000 ? Double(messagesTime) / 1_000_000_000 : Double(messagesTime)
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    static func messagesTime(from date: Date) -> Int64 {
        Int64(date.timeIntervalSinceReferenceDate * 1_000_000_000)
    }

    /// Stop reaches the read: the turn's cancellation sets the query's stop flag, which SQLite's progress handler
    /// checks between steps (SQLITE_INTERRUPT); a statement already past its last step is bounded by the deadline.
    func messages(matching query: MacMessagesQuery) async throws -> MacMessagesReadResult {
        try Task.checkCancellation()
        let databaseURL = databaseURL
        let queryDeadline = QueryDeadline(deadline: Date().addingTimeInterval(queryTimeLimitSeconds))
        let readingTask = Task.detached(priority: .userInitiated) {
            try Self.readMessages(matching: query, databaseURL: databaseURL, queryDeadline: queryDeadline)
        }
        let readResult = try await withTaskCancellationHandler {
            try await readingTask.value
        } onCancel: {
            queryDeadline.stop()
            readingTask.cancel()
        }
        try Task.checkCancellation()
        return readResult
    }

    /// Kept alive for the progress handler while a statement runs: it reads the deadline and the stop flag.
    private nonisolated final class QueryDeadline: @unchecked Sendable {
        let deadline: Date
        private let lock = NSLock()
        private var isStopped = false

        init(deadline: Date) { self.deadline = deadline }

        func stop() {
            lock.lock()
            isStopped = true
            lock.unlock()
        }

        var shouldInterrupt: Bool {
            lock.lock()
            defer { lock.unlock() }
            return isStopped || Date() > deadline
        }
    }

    private static func readMessages(matching query: MacMessagesQuery, databaseURL: URL, queryDeadline: QueryDeadline) throws -> MacMessagesReadResult {
        let database = try openReadOnly(databaseURL: databaseURL)
        defer { sqlite3_close_v2(database) }
        // Past the deadline, or once stopped, SQLite stops the statement (SQLITE_INTERRUPT) instead of scanning on.
        let unmanagedDeadline = Unmanaged.passRetained(queryDeadline)
        defer {
            sqlite3_progress_handler(database, 0, nil, nil)
            unmanagedDeadline.release()
        }
        sqlite3_progress_handler(database, progressHandlerStepInterval, { contextPointer in
            guard let contextPointer else { return 0 }
            let queryDeadline = Unmanaged<QueryDeadline>.fromOpaque(contextPointer).takeUnretainedValue()
            return queryDeadline.shouldInterrupt ? 1 : 0
        }, unmanagedDeadline.toOpaque())

        var conditions = ["m.associated_message_type = 0", "m.item_type = 0"]
        var bindings: [SQLiteBinding] = []
        if let fromDate = query.fromDate {
            conditions.append("m.date >= ?")
            bindings.append(.integer(Self.messagesTime(from: fromDate)))
        }
        if let toDate = query.toDate {
            conditions.append("m.date < ?")
            bindings.append(.integer(Self.messagesTime(from: toDate)))
        }
        if let conversation = query.conversation?.trimmingCharacters(in: .whitespacesAndNewlines), !conversation.isEmpty {
            let handlePattern = "%" + Self.escapedForLike(MessagesSearchMatching.phoneDigits(conversation) ?? conversation) + "%"
            let namePattern = "%" + Self.escapedForLike(conversation) + "%"
            conditions.append("""
            (c.ROWID IN (SELECT chj.chat_id FROM chat_handle_join chj JOIN handle hh ON hh.ROWID = chj.handle_id WHERE hh.id LIKE ? ESCAPE '\\')
             OR c.display_name LIKE ? ESCAPE '\\' OR c.chat_identifier LIKE ? ESCAPE '\\')
            """)
            bindings += [.text(handlePattern), .text(namePattern), .text(handlePattern)]
        }
        // SQL narrows only where it can't disagree with the text match below: the date window
        // and the conversation. Words are matched here, case and accents aside, on the plain or
        // decoded text, so "cafe" finds "café" and "hello" finds "HELLO" kept only in attributedBody.
        // With words to match, rows are read until enough match or the time limit stops it;
        // without, a few times more than asked are read, since some are dropped after decoding.
        let hasSearchWords = !MessagesSearchMatching.searchWords(query.searchText).isEmpty
        let rowLimitClause = hasSearchWords ? "" : "LIMIT \(max(query.candidateLimit, 1) * 4)"
        let statementText = """
        SELECT m.text, m.attributedBody, m.date, m.is_from_me, h.id, c.chat_identifier, c.display_name
        FROM message m
        JOIN chat_message_join cmj ON cmj.message_id = m.ROWID
        JOIN chat c ON c.ROWID = cmj.chat_id
        LEFT JOIN handle h ON h.ROWID = m.handle_id
        WHERE \(conditions.joined(separator: " AND "))
        ORDER BY m.date DESC
        \(rowLimitClause)
        """
        if queryDeadline.shouldInterrupt { return MacMessagesReadResult(messages: [], unreadableCount: 0, stoppedAtTimeLimit: true) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, statementText, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw MessagesDatabaseError.couldNotRead(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        for (bindingIndex, binding) in bindings.enumerated() {
            binding.bind(to: statement, at: Int32(bindingIndex + 1))
        }

        var readResult = MacMessagesReadResult(messages: [], unreadableCount: 0)
        while readResult.messages.count < query.candidateLimit {
            if queryDeadline.shouldInterrupt {
                readResult.stoppedAtTimeLimit = true
                break
            }
            let stepResult = sqlite3_step(statement)
            if stepResult == SQLITE_DONE { break }
            if stepResult == SQLITE_INTERRUPT {
                readResult.stoppedAtTimeLimit = true
                break
            }
            guard stepResult == SQLITE_ROW else { throw MessagesDatabaseError.couldNotRead(String(cString: sqlite3_errmsg(database))) }
            let plainText = Self.columnText(statement, 0)
            let messageText: String
            if let plainText, !plainText.isEmpty {
                messageText = plainText
            } else if let attributedBody = Self.columnData(statement, 1),
                      let decodedText = MessagesAttributedBodyDecoder.text(fromAttributedBody: attributedBody) {
                messageText = decodedText
            } else {
                readResult.unreadableCount += 1
                continue
            }
            guard MessagesSearchMatching.textMatches(messageText, searchText: query.searchText) else { continue }
            let isFromMe = sqlite3_column_int64(statement, 3) != 0
            let chatIdentifier = Self.columnText(statement, 5) ?? ""
            let displayName = Self.columnText(statement, 6) ?? ""
            readResult.messages.append(MacMessage(
                date: Self.date(fromMessagesTime: sqlite3_column_int64(statement, 2)),
                isFromMe: isFromMe,
                senderHandle: isFromMe ? nil : Self.columnText(statement, 4),
                conversationName: displayName.isEmpty ? chatIdentifier : displayName,
                text: messageText,
                conversationNameIsAHandle: displayName.isEmpty
            ))
        }
        return readResult
    }

    private static func openReadOnly(databaseURL: URL) throws -> OpaquePointer {
        var uriComponents = URLComponents()
        uriComponents.scheme = "file"
        uriComponents.path = databaseURL.path
        uriComponents.queryItems = [URLQueryItem(name: "mode", value: "ro")]
        guard let databaseURI = uriComponents.string else { throw MessagesDatabaseError.couldNotOpen("its path can't be read") }
        var database: OpaquePointer?
        let openResult = sqlite3_open_v2(databaseURI, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil)
        guard openResult == SQLITE_OK, let database else {
            let reason = database.map { String(cString: sqlite3_errmsg($0)) } ?? "error \(openResult)"
            sqlite3_close_v2(database)
            throw MessagesDatabaseError.couldNotOpen(reason)
        }
        sqlite3_busy_timeout(database, 2_000)
        // Belt and braces: this connection refuses any statement that would write.
        sqlite3_exec(database, "PRAGMA query_only = ON", nil, nil, nil)
        return database
    }

    private static func escapedForLike(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    private static func columnText(_ statement: OpaquePointer, _ columnIndex: Int32) -> String? {
        guard sqlite3_column_type(statement, columnIndex) != SQLITE_NULL, let textPointer = sqlite3_column_text(statement, columnIndex) else { return nil }
        return String(cString: textPointer)
    }

    private static func columnData(_ statement: OpaquePointer, _ columnIndex: Int32) -> Data? {
        guard sqlite3_column_type(statement, columnIndex) == SQLITE_BLOB, let blobPointer = sqlite3_column_blob(statement, columnIndex) else { return nil }
        return Data(bytes: blobPointer, count: Int(sqlite3_column_bytes(statement, columnIndex)))
    }
}

/// A value bound to a statement's "?".
nonisolated enum SQLiteBinding {
    case integer(Int64)
    case text(String)
    case blob(Data)

    /// SQLite copies the value (SQLITE_TRANSIENT), so nothing here has to outlive the call.
    func bind(to statement: OpaquePointer, at position: Int32) {
        let transientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        switch self {
        case let .integer(integerValue):
            sqlite3_bind_int64(statement, position, integerValue)
        case let .text(textValue):
            sqlite3_bind_text(statement, position, textValue, -1, transientDestructor)
        case let .blob(blobValue):
            _ = blobValue.withUnsafeBytes { rawBuffer in
                sqlite3_bind_blob(statement, position, rawBuffer.baseAddress, Int32(rawBuffer.count), transientDestructor)
            }
        }
    }
}
