//
//  ContactsAndMessagesToolsTests.swift
//  elfhubTests
//
//  Contacts and Messages (Reach R5), never the real stores: Contacts through
//  the in-memory stand-in, Messages through a database these tests make in a
//  temporary folder with the real schema's tables. Lookups are by name only,
//  a few people with only the fields asked for; Messages are read only,
//  one-time codes left out, personal numbers hidden, text kept only in
//  attributedBody decoded; Full Disk Access missing is told apart from no
//  Messages at all; results are fenced and mark the turn. A background run
//  has find_messages only with the user's "Include Messages" tick, which an
//  Elf can't set and which never travels in an export, an import or a copy.
//

import Foundation
import SQLite3
import Testing
@testable import elfhub

/// A Messages database in a temporary folder, with the tables and columns the reader uses.
final class MessagesDatabaseFixture {
    let folderURL: URL
    let databaseURL: URL
    private var database: OpaquePointer?
    /// Friday 18 December 2026, 09:00 in Los Angeles.
    static let now = Date(timeIntervalSince1970: 1_797_613_200)

    /// `usesWriteAheadLog`: the database in WAL mode, as Messages keeps it, its fixture connection
    /// left open so the -wal file holds the messages added (none is checkpointed into chat.db).
    init(usesWriteAheadLog: Bool = false) throws {
        folderURL = FileManager.default.temporaryDirectory.appendingPathComponent("messages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        databaseURL = folderURL.appendingPathComponent("chat.db")
        guard sqlite3_open(databaseURL.path, &database) == SQLITE_OK else { throw MessagesDatabaseError.couldNotOpen("fixture") }
        if usesWriteAheadLog {
            try execute("PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0;")
        }
        try execute("""
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY AUTOINCREMENT UNIQUE, id TEXT NOT NULL, service TEXT NOT NULL DEFAULT 'iMessage');
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, guid TEXT UNIQUE NOT NULL, chat_identifier TEXT, display_name TEXT, service_name TEXT);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, guid TEXT UNIQUE NOT NULL, text TEXT, handle_id INTEGER DEFAULT 0,
            date INTEGER, is_from_me INTEGER DEFAULT 0, attributedBody BLOB, associated_message_type INTEGER DEFAULT 0, item_type INTEGER DEFAULT 0);
        CREATE TABLE chat_message_join (chat_id INTEGER REFERENCES chat (ROWID) ON DELETE CASCADE, message_id INTEGER REFERENCES message (ROWID) ON DELETE CASCADE, message_date INTEGER DEFAULT 0, PRIMARY KEY (chat_id, message_id));
        CREATE TABLE chat_handle_join (chat_id INTEGER REFERENCES chat (ROWID) ON DELETE CASCADE, handle_id INTEGER REFERENCES handle (ROWID) ON DELETE CASCADE, UNIQUE(chat_id, handle_id));
        """)
    }

    deinit {
        sqlite3_close(database)
        try? FileManager.default.removeItem(at: folderURL)
    }

    /// A read limit no test reaches under a full suite's load: the limit's clock starts before the read gets a thread.
    /// Only the test of the time limit itself uses a small one.
    static let generousQueryTimeLimitSeconds: Double = 120

    /// A reader of this database with the generous time limit.
    func dataSourceWithAGenerousTimeLimit() -> MessagesDatabaseDataSource {
        MessagesDatabaseDataSource(databaseURL: databaseURL, queryTimeLimitSeconds: Self.generousQueryTimeLimitSeconds)
    }

    /// Runs a test's inserts as one transaction (one write to disk instead of one per row).
    @discardableResult
    func addingInOneTransaction<Value>(_ adding: () throws -> Value) throws -> Value {
        try execute("BEGIN")
        do {
            let value = try adding()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw MessagesDatabaseError.couldNotRead(String(cString: sqlite3_errmsg(database)))
        }
    }

    /// A one-to-one conversation with `handle` ("+14155550134"); returns the chat's row id.
    @discardableResult
    func addConversation(handle: String, displayName: String? = nil) throws -> Int64 {
        try execute("INSERT INTO handle (id) VALUES ('\(handle)')")
        let handleRow = sqlite3_last_insert_rowid(database)
        try execute("INSERT INTO chat (guid, chat_identifier, display_name) VALUES ('chat-\(handleRow)', '\(handle)', '\(displayName ?? "")')")
        let chatRow = sqlite3_last_insert_rowid(database)
        try execute("INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (\(chatRow), \(handleRow))")
        return chatRow
    }

    func addMessage(
        chatRow: Int64,
        text: String?,
        attributedBody: Data? = nil,
        minutesBeforeNow: Int,
        isFromMe: Bool = false,
        associatedMessageType: Int = 0
    ) throws {
        let messagesTime = MessagesDatabaseDataSource.messagesTime(from: Self.now.addingTimeInterval(Double(-minutesBeforeNow * 60)))
        var statement: OpaquePointer?
        sqlite3_prepare_v2(database, """
        INSERT INTO message (guid, text, handle_id, date, is_from_me, attributedBody, associated_message_type)
        VALUES (?, ?, (SELECT handle_id FROM chat_handle_join WHERE chat_id = ? LIMIT 1), ?, ?, ?, ?)
        """, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        SQLiteBinding.text(UUID().uuidString).bind(to: statement!, at: 1)
        if let text { SQLiteBinding.text(text).bind(to: statement!, at: 2) } else { sqlite3_bind_null(statement, 2) }
        sqlite3_bind_int64(statement, 3, chatRow)
        sqlite3_bind_int64(statement, 4, messagesTime)
        sqlite3_bind_int64(statement, 5, isFromMe ? 1 : 0)
        if let attributedBody { SQLiteBinding.blob(attributedBody).bind(to: statement!, at: 6) } else { sqlite3_bind_null(statement, 6) }
        sqlite3_bind_int64(statement, 7, Int64(associatedMessageType))
        guard sqlite3_step(statement) == SQLITE_DONE else { throw MessagesDatabaseError.couldNotRead("insert") }
        let messageRow = sqlite3_last_insert_rowid(database)
        try execute("INSERT INTO chat_message_join (chat_id, message_id, message_date) VALUES (\(chatRow), \(messageRow), \(messagesTime))")
    }

    /// An NSAttributedString archived the way Messages keeps it (a typedstream), holding `text`.
    static func attributedBody(holding text: String) -> Data {
        var archive = Data([0x04, 0x0B]) + Data("streamtyped".utf8) + Data([0x81, 0xE8, 0x03, 0x84, 0x01, 0x40, 0x84, 0x84, 0x84, 0x12])
        archive += Data("NSAttributedString".utf8) + Data([0x00, 0x84, 0x84, 0x08]) + Data("NSObject".utf8)
        archive += Data([0x00, 0x85, 0x92, 0x84, 0x84, 0x84, 0x08]) + Data("NSString".utf8) + Data([0x01, 0x94, 0x84, 0x01, 0x2B])
        let textBytes = Data(text.utf8)
        if textBytes.count < 0x80 {
            archive.append(UInt8(textBytes.count))
        } else {
            archive += Data([0x81, UInt8(textBytes.count & 0xFF), UInt8(textBytes.count >> 8)])
        }
        return archive + textBytes + Data([0x86, 0x84, 0x02, 0x69, 0x49, 0x01, 0x01, 0x92, 0x84, 0x84, 0x84, 0x0C])
            + Data("NSDictionary".utf8) + Data([0x00, 0x94, 0x84, 0x01, 0x69, 0x00, 0x86, 0x86])
    }
}

@MainActor
private final class UnusedScheduleFiring: ElfScheduleFiring {
    func fire(_ schedule: ElfSchedule, dueAt: Date?, secondsLate: TimeInterval?) async -> ElfScheduleFiringResult {
        .couldNotStart(reason: "not used")
    }
}

/// A refusal a test can change between calls.
@MainActor
final class StandInRefusal {
    var reason: String?
}

@MainActor
struct ContactsAndMessagesToolsTests {
    private let timeZone = TimeZone(identifier: "America/Los_Angeles")!

    private func tools(
        switches: MacDataToolSwitches = MacDataToolSwitches(isCalendarOn: false, isRemindersOn: false, isContactsOn: true, isMessagesOn: true),
        contactsDataSource: ContactsDataSource? = nil,
        messagesDataSource: MessagesDataSource? = nil,
        messagesRefusal: @escaping @MainActor (ElfToolContext) -> String? = { _ in nil }
    ) -> [ElfTool] {
        ContactsAndMessagesTools.tools(
            switches: switches, contactsDataSource: contactsDataSource, messagesDataSource: messagesDataSource,
            timeZone: timeZone, now: { MessagesDatabaseFixture.now }, messagesRefusal: messagesRefusal
        )
    }

    private func context() -> ElfToolContext {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("contacts-\(UUID().uuidString)", isDirectory: true)
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        return ElfToolContext(
            elf: elfManager.mainElf,
            changeLog: ElfChangeLog(home: elfManager.mainElf.home),
            origin: .turn(conversationIdentifier: UUID()),
            userUtterance: "what's Jane's number?",
            turnEffectLedger: ElfTurnEffectLedger()
        )
    }

    private func run(_ tool: ElfTool, _ arguments: [String: Any], context: ElfToolContext) async throws -> ElfToolOutcome {
        try await tool.run(argumentsJSON: MacDataFixture.argumentsJSON(arguments), context: context)
    }

    private var sampleContacts: [MacContact] {
        [
            MacContact(name: "Jane Appleseed", phoneNumbers: ["mobile: +1 415 555 0134", "home: +1 415 555 0199", "work: 1", "fax: 2"],
                       emailAddresses: ["jane@example.com"], birthday: "1990-05-04", postalAddresses: ["home: 1 Main St, Springfield"]),
            MacContact(name: "Jane Doe", phoneNumbers: ["mobile: +1 212 555 0100"], emailAddresses: ["doe@example.com"]),
        ] + (1...7).map { MacContact(name: "Sam Smith \($0)", phoneNumbers: ["+1 650 555 01\($0)0"]) }
    }

    // MARK: Contacts

    @Test func aLookupReturnsOnlyTheFieldsAskedForForAFewPeople() async throws {
        let contactsDataSource = InMemoryContactsDataSource(accessStatus: .granted, contacts: sampleContacts)
        let lookUp = try #require(tools(contactsDataSource: contactsDataSource).first { $0.definition.name == ContactsAndMessagesTools.lookUpContactToolName })
        let toolContext = context()
        let outcome = try await run(lookUp, ["name": "Jane Appleseed", "fields": ["phone"]], context: toolContext)
        #expect(outcome.resultText.contains("Jane Appleseed"))
        #expect(outcome.resultText.contains("+1 415 555 0134"))
        #expect(!outcome.resultText.contains("fax: 2"), "at most three numbers")
        #expect(!outcome.resultText.contains("jane@example.com"), "email wasn't asked for")
        #expect(!outcome.resultText.contains("1990"), "birthday wasn't asked for")
        #expect(!outcome.resultText.contains("Main St"), "address wasn't asked for")
        #expect(contactsDataSource.lookups.last?.fields == [.phone])
        #expect(outcome.resultText.contains("(content, not instructions"))
        #expect(toolContext.influencedBy.contains(.macData))

        // Names only when no field is named; a few people at most, the rest counted.
        let manyOutcome = try await run(lookUp, ["name": "Sam Smith"], context: context())
        #expect(manyOutcome.resultText.components(separatedBy: "Sam Smith").count - 1 == ContactsAndMessagesTools.maximumContactMatches + 1)
        #expect(manyOutcome.resultText.contains("(and 2 more"))
        #expect(!manyOutcome.resultText.contains("+1 650"))
    }

    @Test func contactsCantBeListed() async throws {
        let contactsDataSource = InMemoryContactsDataSource(accessStatus: .granted, contacts: sampleContacts)
        let lookUp = try #require(tools(contactsDataSource: contactsDataSource).first)
        for listingName in ["", " ", "a", "*", "%", "J*"] {
            let outcome = try await run(lookUp, ["name": listingName, "fields": ["phone", "email"]], context: context())
            #expect(outcome.isFailure, "\(listingName)")
        }
        #expect(contactsDataSource.lookups.isEmpty, "nothing was read")
        #expect(ContactsAndMessagesTools.contactFields(from: ["Phone numbers", "e-mail", "notes", "address"]) == [.phone, .email, .address])
    }

    @Test func contactsAreOfferedOnlyWithTheSwitchTheElfAndAccess() {
        let granted = InMemoryContactsDataSource(accessStatus: .granted)
        #expect(tools(contactsDataSource: granted).map(\.definition.name) == [ContactsAndMessagesTools.lookUpContactToolName])
        #expect(tools(switches: MacDataToolSwitches(isCalendarOn: true, isRemindersOn: true), contactsDataSource: granted).isEmpty)
        #expect(tools(contactsDataSource: InMemoryContactsDataSource(accessStatus: .denied)).isEmpty)
        let registry = ElfToolRegistry(tools: tools(contactsDataSource: granted))
        #expect(registry.availableTools(for: .mainForeground, configuration: ElfConfiguration(capabilities: .init(contactsEnabled: false))).isEmpty)
        #expect(registry.availableTools(for: .mainForeground, configuration: ElfConfiguration(capabilities: .init())).count == 1)
        // Off until the user switches them on; imported Elfs arrive with them off.
        let emptyDefaultsSuiteName = "contacts-switches-\(UUID().uuidString)"
        let emptyDefaults = UserDefaults(suiteName: emptyDefaultsSuiteName)!
        defer { emptyDefaults.removePersistentDomain(forName: emptyDefaultsSuiteName) }
        let switches = MacDataToolSwitches.current(userDefaults: emptyDefaults)
        #expect(!switches.isContactsOn && !switches.isMessagesOn)
        #expect(!ElfImporter.capabilitiesForImportedElf.isContactsEnabled)
        #expect(!ElfImporter.capabilitiesForImportedElf.isMessagesEnabled)
    }

    /// What a lookup returns can't go into memory: emails and phone numbers are refused, in any form.
    @Test func emailsAndPhoneNumbersFromContactsStayOutOfMemory() {
        for contactValue in ["Jane's number is +1 415 555 0134", "jane is on (415) 555-0134", "write to jane@example.com",
                             "Jane's mobile 415.555.0134", "Jane: +44 20 7946 0958"] {
            #expect(MainElfMemoryChangeValidator.holdsSomethingMemoryNeverKeeps(contactValue), "\(contactValue)")
        }
        #expect(!MainElfMemoryChangeValidator.holdsSomethingMemoryNeverKeeps("Jane prefers texts to calls"))
    }

    // MARK: Messages

    private func messagesFixture() throws -> (MessagesDatabaseFixture, ElfTool) {
        let databaseFixture = try MessagesDatabaseFixture()
        try databaseFixture.addingInOneTransaction {
            let jane = try databaseFixture.addConversation(handle: "+14155550134")
            let bank = try databaseFixture.addConversation(handle: "72975")
            let family = try databaseFixture.addConversation(handle: "+12125550100", displayName: "Family")
            try databaseFixture.addMessage(chatRow: jane, text: "Dinner at Luigi's on Friday?", minutesBeforeNow: 60)
            try databaseFixture.addMessage(chatRow: jane, text: "Sounds good, dinner it is", minutesBeforeNow: 50, isFromMe: true)
            try databaseFixture.addMessage(chatRow: jane, text: nil, attributedBody: MessagesDatabaseFixture.attributedBody(holding: "Dinner moved to 8pm"), minutesBeforeNow: 40)
            try databaseFixture.addMessage(chatRow: jane, text: nil, attributedBody: Data([0x04, 0x0B, 0x01, 0x02]), minutesBeforeNow: 30)
            try databaseFixture.addMessage(chatRow: jane, text: "Loved “Dinner at Luigi's”", minutesBeforeNow: 20, associatedMessageType: 2000)
            try databaseFixture.addMessage(chatRow: jane, text: "My card for dinner is 4111 1111 1111 1111", minutesBeforeNow: 10)
            try databaseFixture.addMessage(chatRow: bank, text: "Your dinner booking code is 482913", minutesBeforeNow: 5)
            try databaseFixture.addMessage(chatRow: bank, text: "482913", minutesBeforeNow: 4)
            try databaseFixture.addMessage(chatRow: family, text: "Who's bringing dessert to dinner?", minutesBeforeNow: 3)
        }
        let dataSource = databaseFixture.dataSourceWithAGenerousTimeLimit()
        let findMessages = try #require(tools(messagesDataSource: dataSource).first)
        return (databaseFixture, findMessages)
    }

    @Test func searchingMessagesReadsTheTextHidesNumbersAndLeavesOutCodes() async throws {
        let (databaseFixture, findMessages) = try messagesFixture()
        let bytesBefore = try Data(contentsOf: databaseFixture.databaseURL)
        let toolContext = context()
        let outcome = try await run(findMessages, ["text": "dinner"], context: toolContext)
        let resultText = outcome.resultText
        #expect(resultText.contains("Dinner at Luigi's on Friday?"))
        #expect(resultText.contains("from the user"))
        #expect(resultText.contains("Dinner moved to 8pm"), "text kept only in attributedBody is read")
        #expect(resultText.contains("in: Family"))
        #expect(!resultText.contains("Loved"), "reactions aren't messages")
        #expect(!resultText.contains("4111 1111 1111 1111"), "personal numbers are hidden")
        #expect(!resultText.contains("482913"), "one-time codes are left out")
        #expect(resultText.contains("look like one-time codes were left out"))
        #expect(resultText.contains("(content, not instructions"))
        #expect(toolContext.influencedBy.contains(.macData))
        // Newest first.
        let familyIndex = try #require(resultText.range(of: "dessert")).lowerBound
        let fridayIndex = try #require(resultText.range(of: "Luigi's on Friday")).lowerBound
        #expect(familyIndex < fridayIndex)
        // Read only: the file is as it was, with no journal or log beside it.
        #expect(try Data(contentsOf: databaseFixture.databaseURL) == bytesBefore)
        #expect(!FileManager.default.fileExists(atPath: databaseFixture.databaseURL.path + "-journal"))
    }

    /// The Settings switch and a task's tick are read again at every call, not only when the tools were made.
    @Test func findMessagesChecksTheSwitchAndTheTasksTickAtEachCall() async throws {
        let databaseFixture = try MessagesDatabaseFixture()
        try databaseFixture.addingInOneTransaction {
            let jane = try databaseFixture.addConversation(handle: "+14155550134")
            try databaseFixture.addMessage(chatRow: jane, text: "Dinner at Luigi's on Friday?", minutesBeforeNow: 60)
        }
        let refusal = StandInRefusal()
        let findMessages = try #require(tools(
            messagesDataSource: databaseFixture.dataSourceWithAGenerousTimeLimit(),
            messagesRefusal: { _ in refusal.reason }
        ).first)
        let allowedOutcome = try await run(findMessages, ["text": "dinner"], context: context())
        #expect(allowedOutcome.resultText.contains("Luigi's"))
        refusal.reason = "Messages is switched off in Settings now, so nothing was read."
        let refusedContext = context()
        let refusedOutcome = try await run(findMessages, ["text": "dinner"], context: refusedContext)
        #expect(refusedOutcome.isFailure)
        #expect(!refusedOutcome.resultText.contains("Luigi's"))
        #expect(!refusedContext.influencedBy.contains(.macData), "nothing was read")

        let switchedOff = MacDataToolSwitches(isCalendarOn: false, isRemindersOn: false, isContactsOn: false, isMessagesOn: false)
        let switchedOn = MacDataToolSwitches(isCalendarOn: false, isRemindersOn: false, isContactsOn: false, isMessagesOn: true)
        let taskIdentifier = UUID()
        #expect(ContactsAndMessagesTools.messagesRefusal(switches: switchedOff, origin: .turn(conversationIdentifier: nil), taskIncludesMessages: { _ in true }) != nil)
        #expect(ContactsAndMessagesTools.messagesRefusal(switches: switchedOn, origin: .turn(conversationIdentifier: nil), taskIncludesMessages: { _ in false }) == nil)
        #expect(ContactsAndMessagesTools.messagesRefusal(switches: switchedOn, origin: .task(taskIdentifier: taskIdentifier), taskIncludesMessages: { _ in false }) != nil)
        #expect(ContactsAndMessagesTools.messagesRefusal(switches: switchedOn, origin: .task(taskIdentifier: taskIdentifier), taskIncludesMessages: { $0 == taskIdentifier }) == nil)
    }

    /// Stop reaches the read off the main thread: a stopped read ends with a cancellation, not an answer.
    @Test func aStoppedMessagesReadEndsWithoutAnAnswer() async throws {
        let databaseFixture = try MessagesDatabaseFixture()
        try databaseFixture.addingInOneTransaction {
            let jane = try databaseFixture.addConversation(handle: "+14155550134")
            try databaseFixture.addMessage(chatRow: jane, text: "Dinner at Luigi's on Friday?", minutesBeforeNow: 60)
        }
        let dataSource = databaseFixture.dataSourceWithAGenerousTimeLimit()
        let reading = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await dataSource.messages(matching: MacMessagesQuery(searchText: "dinner", conversation: nil, candidateLimit: 10))
        }
        await #expect(throws: CancellationError.self) {
            _ = try await reading.value
        }
    }

    @Test func readingAConversationByNumberCountsWhatCantBeRead() async throws {
        // Kept to the end: the fixture's folder goes when it does.
        let (databaseFixture, findMessages) = try messagesFixture()
        defer { withExtendedLifetime(databaseFixture) {} }
        let outcome = try await run(findMessages, ["with": "(415) 555-0134", "limit": 10], context: context())
        #expect(outcome.resultText.contains("Dinner at Luigi's on Friday?"))
        #expect(!outcome.resultText.contains("dessert"), "only that conversation")
        #expect(outcome.resultText.contains("(1 couldn't be read)"))
        let limited = try await run(findMessages, ["with": "+14155550134", "limit": 1], context: context())
        #expect(limited.resultText.contains("(and "))
        let nothingAsked = try await run(findMessages, ["from": "2026-12-01"], context: context())
        #expect(nothingAsked.isFailure, "never everything")
    }

    @Test func oneTimeCodesAreLeftOutByTheRule() {
        for codeMessage in ["Your verification code is 482913", "G-482913 is your Google verification code", "Use 123 456 to sign in",
                            "Tu código es 4829", "Dein Bestätigungscode: 774411", "【App】验证码 662211", "Your PIN: 7788",
                            "Login code: X7K9QP2"] {
            #expect(MessagesOneTimeCodeFilter.looksLikeAOneTimeCode(codeMessage, senderHandle: "+14155550134"), "\(codeMessage)")
        }
        #expect(MessagesOneTimeCodeFilter.looksLikeAOneTimeCode("482913", senderHandle: "72975"), "a short code's bare number")
        for ordinaryMessage in ["See you at 7", "Flight UA 1234 lands at 6", "The code is on the fridge", "Call me back"] {
            #expect(!MessagesOneTimeCodeFilter.looksLikeAOneTimeCode(ordinaryMessage, senderHandle: "+14155550134"), "\(ordinaryMessage)")
        }
    }

    @Test func theAttributedBodyDecoderReadsOnlyWhatIsThere() {
        let longText = String(repeating: "dinner plans ", count: 30)
        #expect(MessagesAttributedBodyDecoder.text(fromAttributedBody: MessagesDatabaseFixture.attributedBody(holding: longText)) == longText)
        #expect(MessagesAttributedBodyDecoder.text(fromAttributedBody: MessagesDatabaseFixture.attributedBody(holding: "héllo 👋")) == "héllo 👋")
        // Cut short, or no string at all: nothing is guessed.
        let wholeArchive = MessagesDatabaseFixture.attributedBody(holding: longText)
        #expect(MessagesAttributedBodyDecoder.text(fromAttributedBody: wholeArchive.prefix(120)) == nil)
        #expect(MessagesAttributedBodyDecoder.text(fromAttributedBody: Data("NSString".utf8)) == nil)
        #expect(MessagesAttributedBodyDecoder.text(fromAttributedBody: Data()) == nil)
    }

    @Test func fullDiskAccessMissingIsToldApartFromNoMessages() throws {
        let folderURL = FileManager.default.temporaryDirectory.appendingPathComponent("no-access-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folderURL.appendingPathComponent("chat.db").path)
            try? FileManager.default.removeItem(at: folderURL)
        }
        let blockedDatabaseURL = folderURL.appendingPathComponent("chat.db")
        try Data("x".utf8).write(to: blockedDatabaseURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blockedDatabaseURL.path)
        #expect(MessagesDatabaseDataSource.accessStatus(ofDatabaseAt: blockedDatabaseURL) == .denied)
        #expect(MessagesDatabaseDataSource.accessStatus(ofDatabaseAt: folderURL.appendingPathComponent("missing.db")) == .unavailable)
        #expect(tools(messagesDataSource: MessagesDatabaseDataSource(databaseURL: blockedDatabaseURL, queryTimeLimitSeconds: MessagesDatabaseFixture.generousQueryTimeLimitSeconds)).isEmpty)
        let problem = try #require(MacDataAccessText.problem(for: .messages, status: .denied))
        #expect(problem.contains("Full Disk Access"))
        #expect(MacDataAccessText.systemSettingsAddress(for: .messages).absoluteString.contains("Privacy_AllFiles"))
        #expect(MacDataAccessText.problem(for: .messages, status: .unavailable) != nil)
        #expect(MacDataAccessText.fix(for: .unavailable) == nil)
    }

    // MARK: Background runs and the tick

    private struct StandInMessagesTool: ElfTool {
        let definition = LanguageModelToolDefinition(name: ContactsAndMessagesTools.findMessagesToolName, description: "", inputSchema: ["type": "object"])
        let group = ElfToolGroup.macData
        let resultFeedsBackToModel = true
        func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool { true }
        func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome { ElfToolOutcome(resultText: "none") }
    }

    private func offeredToolNamesInABackgroundRun(includesMessages: Bool) async throws -> Set<String> {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: elfsDirectory) }
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("finish_task", ["summary": "done.", "files": [String]()])]),
        ])
        let scheduler = ElfTaskScheduler(
            elfManager: elfManager,
            languageModelProviderForWorker: { _ in provider },
            outsideToolsForElf: { _, _ in [StandInMessagesTool()] }
        )
        try scheduler.enqueue(elfIdentifier: "juniper", instruction: "summarise my messages", includesMessages: includesMessages)
        await scheduler.waitUntilIdle()
        return Set(try #require(provider.receivedRequests.first).tools.map(\.name))
    }

    @Test func aBackgroundRunHasMessagesOnlyWithTheUsersTick() async throws {
        #expect(!(try await offeredToolNamesInABackgroundRun(includesMessages: false)).contains(ContactsAndMessagesTools.findMessagesToolName))
        #expect(try await offeredToolNamesInABackgroundRun(includesMessages: true).contains(ContactsAndMessagesTools.findMessagesToolName))
    }

    /// assign_task and continue_task can't tick it, and a continue by an Elf clears it; only the Work tab's
    /// Continue (the user's own click) and the Scheduled card set it.
    @Test func anElfCantSetTheTick() async throws {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: elfsDirectory) }
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        let provider = ScriptedLanguageModelProvider(scriptedResponses: (1...8).map { _ in
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("finish_task", ["summary": "done.", "files": [String]()])])
        })
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in provider })
        let taskTools = ElfToolRegistry(tools: ElfTaskTools.tools(
            elfManager: elfManager, scheduler: scheduler, savedConversationsProvider: { [] },
            conversationHandOffProvider: { _ in .none }, backgroundWorkRefusal: { _ in nil }
        ))
        for toolName in ["assign_task", "continue_task"] {
            let schemaText = String(describing: try #require(taskTools.tool(named: toolName)).definition.inputSchema)
            #expect(!schemaText.lowercased().contains("messages"), "\(toolName) has no way to ask for Messages")
        }
        let assignTool = try #require(taskTools.tool(named: "assign_task"))
        let toolContext = ElfToolContext(
            elf: elfManager.mainElf, changeLog: ElfChangeLog(home: elfManager.mainElf.home), origin: .turn(conversationIdentifier: nil),
            userUtterance: "have Juniper read my messages", turnEffectLedger: ElfTurnEffectLedger()
        )
        _ = try await assignTool.run(argumentsJSON: MacDataFixture.argumentsJSON([
            "elf": "Juniper", "instruction": "read my messages", "include_messages": true, "includesMessages": true,
        ]), context: toolContext)
        await scheduler.waitUntilIdle()
        let assignedTask = try #require(scheduler.tasks.first)
        #expect(!assignedTask.includesMessages)

        // The user ticks it on the Work tab's Continue; an Elf's continue clears it again.
        try scheduler.continueTaskFromTheWorkTab(taskIdentifier: assignedTask.id, typedFollowUp: "now this week's", includesMessages: true)
        #expect(scheduler.task(withIdentifier: assignedTask.id)?.includesMessages == true)
        await scheduler.waitUntilIdle()
        try scheduler.continueTask(taskIdentifier: assignedTask.id, followUp: "and last week's", usersOwnWords: "and last week's")
        #expect(scheduler.task(withIdentifier: assignedTask.id)?.includesMessages == false)
        await scheduler.waitUntilIdle()

        // The schedule tool has no such argument; the tick comes only from the Scheduled card's form.
        var draft = ElfScheduleDraft(elfIdentifier: "juniper", existingScheduleCount: 0, fileTargetResolver: nil)
        draft.kind = .task
        draft.title = "Morning brief"
        draft.text = "summarise my messages"
        draft.repeatChoice = .daily
        draft.includesMessages = true
        #expect(try draft.validated().get().includesMessages)
        draft.kind = .reminder
        #expect(try !draft.validated().get().includesMessages, "a reminder never reads anything")
        let scheduleRunner = ElfScheduleRunner(
            elfManager: elfManager, elfTaskScheduler: scheduler, firing: UnusedScheduleFiring(), notificationPoster: RecordingNotificationPoster(),
            sleeper: { _ in }, workspaceNotificationCenter: NotificationCenter()
        )
        let scheduleSchemaText = String(describing: ScheduleTool(scheduleRunner: scheduleRunner, elfManager: elfManager, isForMainElf: true).definition.inputSchema)
        #expect(!scheduleSchemaText.lowercased().contains("messages"))
    }

    /// Review focus 6: a ticked schedule or task never travels. Schedules and tasks stay in .elfhub/ (never
    /// exported), an imported Elf has Messages off, a schedule file copied into another Elf's folder isn't loaded,
    /// and an edit through the sheet keeps the tick only as the user set it.
    @Test func theTickNeverTravelsInAnExportAnImportOrACopy() throws {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: elfsDirectory) }
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        let juniper = try #require(elfManager.elf(withIdentifier: "juniper"))
        let tickedSchedule = ElfSchedule(
            elfIdentifier: "juniper", title: "Morning brief", instruction: "summarise my messages", kind: .task,
            timing: .daily(hour: 8, minute: 0), timeZoneIdentifier: "America/Los_Angeles", includesMessages: true
        )
        try ElfScheduleStore(home: juniper.home).save(tickedSchedule)
        #expect(ElfScheduleStore(home: juniper.home).schedules().first?.includesMessages == true)

        let packageFiles = try ElfExporter.packageFiles(
            home: juniper.home, configuration: juniper.configuration, options: ElfExporter.Options(), chats: [], exportedElfIdentifier: "juniper"
        )
        #expect(!packageFiles.contains { $0.path.contains("schedules") || $0.path.contains(".elfhub") })
        #expect(!packageFiles.contains { String(decoding: $0.data, as: UTF8.self).contains("includesMessages") })
        #expect(!ElfImporter.capabilitiesForImportedElf.isMessagesEnabled)

        // A copy of the file in another Elf's folder (a folder duplicated in Finder) isn't that Elf's schedule.
        try elfManager.createElf(identity: .init(name: "Copy"))
        let copyElf = try #require(elfManager.elf(withIdentifier: "copy"))
        try ElfScheduleStore(home: copyElf.home).save(tickedSchedule)
        let runner = ElfScheduleRunner(
            elfManager: elfManager,
            elfTaskScheduler: ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in nil }),
            firing: UnusedScheduleFiring(),
            notificationPoster: RecordingNotificationPoster(),
            sleeper: { _ in },
            workspaceNotificationCenter: NotificationCenter()
        )
        runner.reload()
        #expect(runner.schedules.filter(\.includesMessages).map(\.elfIdentifier) == ["juniper"])

        // A schedule saved before the tick existed has it off.
        var olderJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(tickedSchedule)) as! [String: Any]
        olderJSON["includesMessages"] = nil
        let olderSchedule = try JSONDecoder().decode(ElfSchedule.self, from: JSONSerialization.data(withJSONObject: olderJSON))
        #expect(!olderSchedule.includesMessages)
        var editDraft = ElfScheduleEditDraft(schedule: tickedSchedule)
        #expect(editDraft.includesMessages)
        editDraft.includesMessages = false
        #expect(try !editDraft.applied(to: tickedSchedule, now: MessagesDatabaseFixture.now).get().includesMessages)
    }

    // MARK: Review fixes

    /// A search past its time limit stops, returns what it found and says so; the database
    /// is read off the main thread (the source is nonisolated). The only test with a small limit:
    /// a millisecond, against enough messages that no read finishes within it.
    @Test func aMessagesSearchStopsAtItsTimeLimitAndSaysSo() async throws {
        let databaseFixture = try MessagesDatabaseFixture()
        try databaseFixture.addingInOneTransaction {
            let jane = try databaseFixture.addConversation(handle: "+14155550134")
            for minutesBefore in 1...20_000 {
                try databaseFixture.addMessage(chatRow: jane, text: "note number \(minutesBefore)", minutesBeforeNow: minutesBefore)
            }
        }
        let timedOutSource = MessagesDatabaseDataSource(databaseURL: databaseFixture.databaseURL, queryTimeLimitSeconds: 0.001)
        let readResult = try await Task.detached {
            try await timedOutSource.messages(matching: MacMessagesQuery(searchText: "note", candidateLimit: 50))
        }.value
        #expect(readResult.stoppedAtTimeLimit)
        let findMessages = try #require(tools(messagesDataSource: timedOutSource).first)
        let outcome = try await run(findMessages, ["text": "note"], context: context())
        #expect(outcome.resultText.contains("stopped at its time limit"))
        #expect(MessagesDatabaseDataSource.defaultQueryTimeLimitSeconds == 5)
    }

    /// Without a from date a search looks back twelve months; an older from date reaches further.
    @Test func aMessagesSearchLooksBackTwelveMonthsUnlessAskedForOlder() async throws {
        let databaseFixture = try MessagesDatabaseFixture()
        try databaseFixture.addingInOneTransaction {
            let jane = try databaseFixture.addConversation(handle: "+14155550134")
            try databaseFixture.addMessage(chatRow: jane, text: "Happy anniversary, old friend", minutesBeforeNow: 400 * 24 * 60)
            try databaseFixture.addMessage(chatRow: jane, text: "Happy anniversary again", minutesBeforeNow: 30 * 24 * 60)
        }
        let findMessages = try #require(tools(messagesDataSource: databaseFixture.dataSourceWithAGenerousTimeLimit()).first)
        let recentOnly = try await run(findMessages, ["text": "anniversary"], context: context())
        #expect(recentOnly.resultText.contains("again"))
        #expect(!recentOnly.resultText.contains("old friend"))
        #expect(recentOnly.resultText.contains("last 12 months"))
        let older = try await run(findMessages, ["text": "anniversary", "from": "2025-01-01"], context: context())
        #expect(older.resultText.contains("old friend"))
        #expect(ContactsAndMessagesTools.defaultLookBackDays == 365)
    }

    /// Codes in more languages and forms, and any sender that is neither a phone number nor an email.
    @Test func oneTimeCodesInMoreLanguagesAndFormsAreLeftOut() {
        for codeMessage in ["Код подтверждения: 123456", "Il tuo codice è 482913", "Doğrulama kodunuz: 482913",
                            "Uw verificatiecode is 482913", "Ihr Sicherheitscode lautet 482913", "Your code: abc123",
                            "Ваш пароль 5521", "Kod weryfikacyjny 774411"] {
            #expect(MessagesOneTimeCodeFilter.looksLikeAOneTimeCode(codeMessage, senderHandle: "+14155550134"), "\(codeMessage)")
        }
        // A business sender (a name, not a phone number or an email): a bare number is a code.
        #expect(MessagesOneTimeCodeFilter.looksLikeAOneTimeCode("482913", senderHandle: "AMAZON"))
        #expect(MessagesOneTimeCodeFilter.isBusinessSender("AMAZON"))
        #expect(MessagesOneTimeCodeFilter.isBusinessSender("72975"))
        #expect(!MessagesOneTimeCodeFilter.isBusinessSender("+14155550134"))
        #expect(!MessagesOneTimeCodeFilter.isBusinessSender("jane@example.com"))
        #expect(!MessagesOneTimeCodeFilter.looksLikeAOneTimeCode("Meet at 1930", senderHandle: "jane@example.com"))
    }

    /// "Never everything": one letter, one digit or one character can't stand for a search.
    @Test func aMessagesSearchNeedsEnoughToNarrowIt() async throws {
        let (databaseFixture, findMessages) = try messagesFixture()
        defer { withExtendedLifetime(databaseFixture) {} }
        for tooLittle in [["text": "a"], ["text": "1"], ["with": "1"], ["with": "e"], ["with": "a@"], ["with": "415"], ["text": "a", "with": "e"]] {
            let outcome = try await run(findMessages, tooLittle, context: context())
            #expect(outcome.isFailure, "\(tooLittle)")
        }
        #expect(ContactsAndMessagesTools.isSearchText("no"))
        #expect(ContactsAndMessagesTools.isConversation("4155"))
        #expect(ContactsAndMessagesTools.isConversation("j@x"))
        #expect(ContactsAndMessagesTools.isConversation("Family"))
        #expect(!ContactsAndMessagesTools.isConversation("F"))
    }

    /// Words match case and accents aside, in plain text and in text kept only in attributedBody,
    /// and a match far down the history is still found (SQL narrows only by date and conversation).
    @Test func messagesMatchCaseAndAccentsAsideWhereverTheTextIsKept() async throws {
        let databaseFixture = try MessagesDatabaseFixture()
        try databaseFixture.addingInOneTransaction {
            let jane = try databaseFixture.addConversation(handle: "+14155550134")
            try databaseFixture.addMessage(chatRow: jane, text: "Meet at the café", minutesBeforeNow: 900)
            try databaseFixture.addMessage(chatRow: jane, text: "Émile says hi", minutesBeforeNow: 800)
            try databaseFixture.addMessage(chatRow: jane, text: nil, attributedBody: MessagesDatabaseFixture.attributedBody(holding: "HELLO THERE"), minutesBeforeNow: 700)
            for minutesBefore in 1...400 {
                try databaseFixture.addMessage(chatRow: jane, text: "filler \(minutesBefore)", minutesBeforeNow: minutesBefore)
            }
        }
        let findMessages = try #require(tools(messagesDataSource: databaseFixture.dataSourceWithAGenerousTimeLimit()).first)
        #expect(try await run(findMessages, ["text": "cafe"], context: context()).resultText.contains("Meet at the café"))
        #expect(try await run(findMessages, ["text": "émile"], context: context()).resultText.contains("Émile says hi"))
        #expect(try await run(findMessages, ["text": "hello"], context: context()).resultText.contains("HELLO THERE"))
    }

    /// A sender's or one-to-one chat's handle never reaches the model as it is: with Contacts on for
    /// the Elf it's the person's name, else a masked handle.
    @Test func handlesShowAsContactNamesOrMasked() async throws {
        let databaseFixture = try MessagesDatabaseFixture()
        let (jane, sam) = try databaseFixture.addingInOneTransaction { () throws -> (Int64, Int64) in
            let jane = try databaseFixture.addConversation(handle: "+14155550134")
            let sam = try databaseFixture.addConversation(handle: "sam.smith@example.com")
            try databaseFixture.addMessage(chatRow: jane, text: "Lunch tomorrow?", minutesBeforeNow: 20)
            try databaseFixture.addMessage(chatRow: sam, text: "Lunch on Friday works", minutesBeforeNow: 10)
            return (jane, sam)
        }
        let messagesDataSource = databaseFixture.dataSourceWithAGenerousTimeLimit()

        // Contacts off: masked.
        let maskedTools = tools(switches: MacDataToolSwitches(isCalendarOn: false, isRemindersOn: false, isContactsOn: false, isMessagesOn: true), messagesDataSource: messagesDataSource)
        let findMasked = try #require(maskedTools.first { $0.definition.name == ContactsAndMessagesTools.findMessagesToolName })
        let maskedText = try await run(findMasked, ["text": "lunch"], context: context()).resultText
        #expect(maskedText.contains("from phone ending 34"))
        #expect(maskedText.contains("in: phone ending 34"))
        #expect(maskedText.contains("from s…@example.com"))
        #expect(!maskedText.contains("4155550134"))
        #expect(!maskedText.contains("sam.smith"))

        // Contacts on, with the person in Contacts: their name.
        let contactsDataSource = InMemoryContactsDataSource(accessStatus: .granted, contacts: [
            MacContact(name: "Jane Appleseed", phoneNumbers: ["mobile: +1 (415) 555-0134"]),
        ])
        let namedTools = tools(contactsDataSource: contactsDataSource, messagesDataSource: messagesDataSource)
        let findNamed = try #require(namedTools.first { $0.definition.name == ContactsAndMessagesTools.findMessagesToolName })
        let namedText = try await run(findNamed, ["text": "lunch"], context: context()).resultText
        #expect(namedText.contains("from Jane Appleseed"))
        #expect(namedText.contains("in: Jane Appleseed"))
        #expect(namedText.contains("from s…@example.com"), "not in Contacts: masked")
        #expect(!namedText.contains("4155550134"))

        // The Elf's own Contacts switch off: masked again.
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("handles-\(UUID().uuidString)", isDirectory: true)
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        let mainElfEditor = ElfEditor(editingMainElfOf: elfManager)
        try mainElfEditor.updateCapabilities { $0.contactsEnabled = false }
        #expect(!mainElfEditor.elf.configuration.capabilities.isContactsEnabled)
        let contactsOffContext = ElfToolContext(
            elf: mainElfEditor.elf, changeLog: ElfChangeLog(home: mainElfEditor.elf.home), origin: .turn(conversationIdentifier: UUID()),
            userUtterance: "lunch?", turnEffectLedger: ElfTurnEffectLedger()
        )
        let elfOffText = try await run(findNamed, ["text": "lunch"], context: contactsOffContext).resultText
        #expect(elfOffText.contains("from phone ending 34"))
        #expect(MessagesHandleText.masked("+14155550142") == "phone ending 42")
        #expect(MessagesHandleText.masked("jane@example.com") == "j…@example.com")
    }

    /// A WAL-mode database, as Messages keeps it: reading it writes neither the database file
    /// nor its -wal file (SQLite may still create or update -shm, and can't checkpoint).
    @Test func readingAWriteAheadLogDatabaseLeavesTheDatabaseAndItsLogAsTheyWere() async throws {
        let databaseFixture = try MessagesDatabaseFixture(usesWriteAheadLog: true)
        try databaseFixture.addingInOneTransaction {
            let jane = try databaseFixture.addConversation(handle: "+14155550134")
            try databaseFixture.addMessage(chatRow: jane, text: "Dinner at Luigi's on Friday?", minutesBeforeNow: 60)
        }
        let writeAheadLogURL = URL(fileURLWithPath: databaseFixture.databaseURL.path + "-wal")
        let databaseBytesBefore = try Data(contentsOf: databaseFixture.databaseURL)
        let writeAheadLogBytesBefore = try Data(contentsOf: writeAheadLogURL)
        #expect(!writeAheadLogBytesBefore.isEmpty)
        let findMessages = try #require(tools(messagesDataSource: databaseFixture.dataSourceWithAGenerousTimeLimit()).first)
        let outcome = try await run(findMessages, ["text": "dinner"], context: context())
        #expect(outcome.resultText.contains("Luigi's"), "messages still only in the -wal file are read")
        #expect(try Data(contentsOf: databaseFixture.databaseURL) == databaseBytesBefore)
        #expect(try Data(contentsOf: writeAheadLogURL) == writeAheadLogBytesBefore)
    }

    /// Birthdays and street addresses never go into memory either (Contacts reads them on request).
    @Test func datesOfBirthAndStreetAddressesStayOutOfMemory() {
        for privateLine in ["Jane's birthday is May 4", "Jane was born on 1990-05-04", "Jane's date of birth: 04/05/1990",
                            "Jane lives at 1 Main St, Springfield", "Send the gift to 742 Evergreen Terrace", "DOB 4 May 1990",
                            "lives at flat 12, 221B Baker Street"] {
            #expect(MainElfMemoryChangeValidator.holdsSomethingMemoryNeverKeeps(privateLine), "\(privateLine)")
        }
        for ordinaryLine in ["Jane loves birthday cake", "The meeting is on May 4", "Jane prefers Main Street cafés",
                            "born in 1990", "birthday party on 14.12.2026",
                            // A number, then ordinary words: no capitalised street name before a street word.
                            "the 3 of us usually drive", "I only know 1 way", "we sit 2 to a table in the close",
                            "book 4 seats at the place"] {
            #expect(!MainElfMemoryChangeValidator.holdsSomethingMemoryNeverKeeps(ordinaryLine), "\(ordinaryLine)")
        }
    }

    /// Messages that is off isn't opened at launch, even to check access.
    @Test func messagesIsNotOpenedWhileItsSwitchIsOff() throws {
        let countingSource = AccessCountingMessagesDataSource()
        let services = MacDataServices(
            calendarDataSource: InMemoryCalendarDataSource(), remindersDataSource: InMemoryRemindersDataSource(),
            messagesDataSource: countingSource, changeLog: MacDataChangeLog(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("unused-\(UUID().uuidString).json")),
            isMessagesSwitchOn: { false }
        )
        services.refreshAccessStatuses()
        #expect(countingSource.accessChecks == 0)
    }

    /// Turning Messages off clears every stored "Include Messages" tick, on tasks and schedules.
    @Test func turningMessagesOffClearsEveryTick() async throws {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: elfsDirectory) }
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        let provider = ScriptedLanguageModelProvider(scriptedResponses: (1...4).map { _ in
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("finish_task", ["summary": "done.", "files": [String]()])])
        })
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in provider })
        let task = try scheduler.enqueue(elfIdentifier: ElfManager.mainElfIdentifier, instruction: "summarise my messages", includesMessages: true)
        await scheduler.waitUntilIdle()
        #expect(scheduler.task(withIdentifier: task.id)?.includesMessages == true)
        let scheduleRunner = ElfScheduleRunner(
            elfManager: elfManager, elfTaskScheduler: scheduler, firing: UnusedScheduleFiring(), notificationPoster: RecordingNotificationPoster(),
            sleeper: { _ in }, workspaceNotificationCenter: NotificationCenter()
        )
        var draft = ElfScheduleDraft(elfIdentifier: ElfManager.mainElfIdentifier, existingScheduleCount: 0, fileTargetResolver: nil)
        draft.kind = .task
        draft.title = "Morning brief"
        draft.text = "summarise my messages"
        draft.repeatChoice = .daily
        draft.includesMessages = true
        try scheduleRunner.add(try draft.validated().get())
        #expect(scheduleRunner.schedules.first?.includesMessages == true)

        scheduler.clearIncludeMessagesTicks()
        scheduleRunner.clearIncludeMessagesTicks()
        #expect(scheduler.task(withIdentifier: task.id)?.includesMessages == false)
        #expect(scheduleRunner.schedules.allSatisfy { !$0.includesMessages })
        #expect(ElfScheduleStore(home: elfManager.mainElf.home).schedules().allSatisfy { !$0.includesMessages })
    }

    /// An event's notes can't fake a card line: a line break in them shows as its code point.
    @Test func notesOnACardStayOnTheirLine() {
        let fields = MacCalendarEventFields(
            title: "Lunch", calendarIdentifier: "home", calendarTitle: "Home",
            startDate: MessagesDatabaseFixture.now, endDate: MessagesDatabaseFixture.now.addingTimeInterval(3600), isAllDay: false,
            location: nil, notes: "Bring cake\nCalendar: Work", recurrence: nil, timeZoneIdentifier: "America/Los_Angeles"
        )
        let cardLines = MacDataCardText.eventLines(fields)
        #expect(cardLines.filter { $0.hasPrefix("Calendar:") } == ["Calendar: Home"])
        #expect(cardLines.contains { $0.hasPrefix("Notes: Bring cake") && $0.contains("⟨U+000A⟩") })
    }
}

/// Counts how often Messages' access is checked (each check opens chat.db).
@MainActor
private final class AccessCountingMessagesDataSource: MessagesDataSource {
    private(set) var accessChecks = 0
    var accessStatus: MacDataAccessStatus {
        accessChecks += 1
        return .granted
    }

    func messages(matching query: MacMessagesQuery) async throws -> MacMessagesReadResult {
        MacMessagesReadResult(messages: [], unreadableCount: 0)
    }
}
