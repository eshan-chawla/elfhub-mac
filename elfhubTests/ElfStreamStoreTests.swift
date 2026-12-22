//
//  ElfStreamStoreTests.swift
//  elfhubTests
//
//  An Elf's stream storage: messages kept in order and paged, sessions that start after
//  a quiet gap or a relaunch and carry the safety mark, the running summary, deleting
//  and clearing (rows, search entries, folders and the bytes on disk), searching and
//  recalling, a damaged file set aside, and speed at 10,000 messages. In-memory stores
//  and throwaway folders under the temporary directory only; never a real stream.
//

import Foundation
import Testing
@testable import elfhub

/// A clock the tests move by hand; the store reads it for its sessions.
final class StreamTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var moment: Date

    init(startingAt moment: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.moment = moment
    }

    var current: Date { lock.withLock { moment } }

    func advance(byMinutes minutes: Double) {
        lock.withLock { moment = moment.addingTimeInterval(minutes * 60) }
    }
}

struct ElfStreamStoreTests {
    // MARK: Helpers

    private func makeInMemoryStore(clock: StreamTestClock = StreamTestClock(), elfIdentifier: String = "main") throws -> ElfStreamStore {
        try ElfStreamStore(elfIdentifier: elfIdentifier, location: .inMemory, now: { clock.current })
    }

    private func makeThrowawayFolder() throws -> URL {
        let throwawayFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ElfStreamStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: throwawayFolderURL, withIntermediateDirectories: true)
        return throwawayFolderURL
    }

    private func makeMessage(
        _ text: String,
        role: StoredChatMessage.Role = .user,
        createdAt: Date = Date(timeIntervalSince1970: 1_800_000_000)
    ) -> StoredChatMessage {
        StoredChatMessage(role: role, text: text, createdAt: createdAt)
    }

    private func texts(of records: [ElfStreamMessageRecord]) -> [String] {
        records.map(\.message.text)
    }

    private func makeFolder(named folderName: String, inside rootURL: URL?, holding fileName: String = "file.txt") throws -> URL {
        let folderURL = try #require(rootURL).appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        try Data("kept".utf8).write(to: folderURL.appendingPathComponent(fileName))
        return folderURL
    }

    // MARK: Appending and paging

    @Test func messagesComeBackInTheOrderTheyWereAppendedWithTheirWholeContent() async throws {
        let store = try makeInMemoryStore()
        let richMessage = StoredChatMessage(
            role: .assistant,
            text: "Here is the trip",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000.123),
            inputSource: .spoken,
            fileChanges: [SavedElfFileChange(changeEntryIdentifier: UUID(), elfIdentifier: "main", note: "saved trip.md")],
            speakingElfIdentifier: "researcher",
            screenSteps: ["click “Export”"],
            wasStoppedByUser: true,
            quotesOutsideText: true,
            wasHeardHandsFree: true
        )

        let firstRecord = try await store.append(makeMessage("first"))
        let secondRecord = try await store.append(richMessage)
        let thirdRecord = try await store.append(makeMessage("third"))

        #expect(firstRecord.sequence < secondRecord.sequence)
        #expect(secondRecord.sequence < thirdRecord.sequence)
        let allRecords = try await store.newestMessages(limit: 10)
        #expect(texts(of: allRecords) == ["first", "Here is the trip", "third"])
        #expect(allRecords[1].message == richMessage, "everything the message carried comes back, not only its text")
        #expect(allRecords[1].sessionIdentifier == allRecords[0].sessionIdentifier)
        #expect(!allRecords[1].turnReadOutsideContent)
    }

    @Test func newestMessagesAndEarlierPagesWalkBackThroughTheStream() async throws {
        let store = try makeInMemoryStore()
        for number in 1 ... 10 {
            try await store.append(makeMessage("message \(number)"))
        }

        let newestPage = try await store.newestMessages(limit: 4)
        #expect(texts(of: newestPage) == ["message 7", "message 8", "message 9", "message 10"], "the newest few, oldest first")

        let earlierPage = try await store.messages(beforeSequence: newestPage[0].sequence, limit: 4)
        #expect(texts(of: earlierPage) == ["message 3", "message 4", "message 5", "message 6"])

        let firstPage = try await store.messages(beforeSequence: earlierPage[0].sequence, limit: 4)
        #expect(texts(of: firstPage) == ["message 1", "message 2"], "the last page is short")
        let pageBeforeTheFirst = try await store.messages(beforeSequence: firstPage[0].sequence, limit: 4)
        #expect(pageBeforeTheFirst.isEmpty)

        #expect(try await store.newestMessages(limit: 0).isEmpty)
    }

    @Test func aMessageIdentifierIsNeverAppendedTwice() async throws {
        let store = try makeInMemoryStore()
        let message = makeMessage("only once")
        try await store.append(message)

        await #expect(throws: SQLiteError.self) {
            try await store.append(message)
        }
        #expect(try await store.newestMessages(limit: 10).count == 1)
    }

    @Test func aRowWhosePayloadCantBeReadStillShowsItsWordsAndMoment() async throws {
        // The store's own file, damaged by hand in one row: the page should still show the message.
        let throwawayFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let message = makeMessage("words that must survive", role: .assistant, createdAt: Date(timeIntervalSince1970: 1_700_000_500))
        do {
            let store = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL))
            try await store.append(message)
        }
        do {
            let database = try SQLiteDatabase(location: .file(throwawayFolderURL.appendingPathComponent("stream.sqlite")))
            try database.execute("UPDATE messages SET payload_json = '{ not json'")
        }

        let reopenedStore = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL))
        let records = try await reopenedStore.newestMessages(limit: 5)
        #expect(records.count == 1)
        #expect(records.first?.message.id == message.id)
        #expect(records.first?.message.text == "words that must survive")
        #expect(records.first?.message.role == .assistant)
        #expect(records.first?.message.createdAt == message.createdAt)
    }

    @Test func messagesAroundOneComeBackWithTheirNeighbors() async throws {
        let store = try makeInMemoryStore()
        var recordsByNumber: [Int: ElfStreamMessageRecord] = [:]
        for number in 1 ... 9 {
            recordsByNumber[number] = try await store.append(makeMessage("message \(number)"))
        }

        let aroundFive = try await store.messages(around: try #require(recordsByNumber[5]).message.id, radius: 2)
        #expect(texts(of: aroundFive) == ["message 3", "message 4", "message 5", "message 6", "message 7"])

        let aroundTheFirst = try await store.messages(around: try #require(recordsByNumber[1]).message.id, radius: 2)
        #expect(texts(of: aroundTheFirst) == ["message 1", "message 2", "message 3"], "fewer neighbors at the start")

        let aroundTheLast = try await store.messages(around: try #require(recordsByNumber[9]).message.id, radius: 100)
        #expect(aroundTheLast.count == 9)

        let aroundNothing = try await store.messages(around: UUID(), radius: 2)
        #expect(aroundNothing.isEmpty, "a message that isn't there has no page")
    }

    @Test func anUpdatedMessageKeepsItsPlaceAndIsFoundByItsNewWords() async throws {
        let store = try makeInMemoryStore()
        var reply = makeMessage("Looking at hotels", role: .assistant)
        let replyRecord = try await store.append(reply)
        try await store.append(makeMessage("after the reply"))

        reply.text = "Looking at hotels in Porto"
        reply.screenSteps = ["click “Search”"]
        try await store.update(reply)

        let records = try await store.newestMessages(limit: 10)
        #expect(texts(of: records) == ["Looking at hotels in Porto", "after the reply"])
        #expect(records[0].sequence == replyRecord.sequence)
        #expect(records[0].message.screenSteps == ["click “Search”"])
        #expect(try await store.search(words: "porto", limit: 5).count == 1)

        // A message that was deleted while its reply streamed is not brought back by the next update.
        try await store.deleteMessage(identifier: reply.id)
        reply.text = "Looking at hotels in Porto and Lisbon"
        try await store.update(reply)
        #expect(texts(of: try await store.newestMessages(limit: 10)) == ["after the reply"])
    }

    // MARK: Sessions

    @Test func aGapOfThirtyMinutesStartsANewSessionButTwentyNineDoesNot() async throws {
        let clock = StreamTestClock()
        let store = try makeInMemoryStore(clock: clock)
        let firstRecord = try await store.append(makeMessage("first"))

        clock.advance(byMinutes: 29)
        let afterTwentyNine = try await store.append(makeMessage("twenty-nine minutes later"))
        #expect(afterTwentyNine.sessionIdentifier == firstRecord.sessionIdentifier, "29 quiet minutes is still the same session")

        clock.advance(byMinutes: 31)
        let afterThirtyOne = try await store.append(makeMessage("thirty-one minutes later"))
        #expect(afterThirtyOne.sessionIdentifier != firstRecord.sessionIdentifier)

        // The gap counts from the last activity, so each message keeps the session alive.
        clock.advance(byMinutes: 29)
        let keptAlive = try await store.append(makeMessage("kept alive"))
        #expect(keptAlive.sessionIdentifier == afterThirtyOne.sessionIdentifier)
        clock.advance(byMinutes: 30)
        let exactlyThirty = try await store.append(makeMessage("exactly thirty"))
        #expect(exactlyThirty.sessionIdentifier != keptAlive.sessionIdentifier, "a gap of 30 minutes or more is a break")

        let sessions = try await store.sessions(fromSequence: 0)
        #expect(sessions.count == 3)
        #expect(sessions.map(\.identifier) == [firstRecord.sessionIdentifier, afterThirtyOne.sessionIdentifier, exactlyThirty.sessionIdentifier])
        #expect(ElfStreamSessionRule.quietGap == 30 * 60)
    }

    @Test func sessionsFromASequenceListOnlyTheSessionsThatHaveMessagesFromThere() async throws {
        let clock = StreamTestClock()
        let store = try makeInMemoryStore(clock: clock)
        try await store.append(makeMessage("a1"))
        try await store.append(makeMessage("a2"))
        clock.advance(byMinutes: 45)
        let firstOfSecond = try await store.append(makeMessage("b1"))
        clock.advance(byMinutes: 45)
        let firstOfThird = try await store.append(makeMessage("c1"))

        let fromSecondSession = try await store.sessions(fromSequence: firstOfSecond.sequence)
        #expect(fromSecondSession.map(\.identifier) == [firstOfSecond.sessionIdentifier, firstOfThird.sessionIdentifier])
        let fromThirdSession = try await store.sessions(fromSequence: firstOfThird.sequence)
        #expect(fromThirdSession.map(\.identifier) == [firstOfThird.sessionIdentifier])
        #expect(try await store.sessions(fromSequence: firstOfThird.sequence + 1).isEmpty)
    }

    @Test func aSessionIsOnlyKeptAliveByActivityInIt() async throws {
        let clock = StreamTestClock()
        let store = try makeInMemoryStore(clock: clock)
        var longReply = makeMessage("working…", role: .assistant)
        let replyRecord = try await store.append(longReply)

        // A reply that streams for a long time, updated every 20 minutes, never lets its session lapse.
        for minutesIntoTheReply in 1 ... 3 {
            clock.advance(byMinutes: 20)
            longReply.text = "working… \(minutesIntoTheReply)"
            try await store.update(longReply)
        }
        let followUp = try await store.append(makeMessage("thanks"))
        #expect(followUp.sessionIdentifier == replyRecord.sessionIdentifier)

        // An update long after the break (a lesson kept the next day) doesn't bring the finished session back.
        clock.advance(byMinutes: 24 * 60)
        longReply.text = "working… and kept"
        try await store.update(longReply)
        let nextDay = try await store.append(makeMessage("good morning"))
        #expect(nextDay.sessionIdentifier != replyRecord.sessionIdentifier)
    }

    @Test func markingATurnCountsAsActivityAndKeepsTheMarkedSessionAlive() async throws {
        // A turn can work for a long time without a new message (a screen run, an approval card, a tool loop) and read a
        // page late in it: the mark must last 30 quiet minutes from that read, not from the question.
        let clock = StreamTestClock()
        let store = try makeInMemoryStore(clock: clock)
        let questionRecord = try await store.append(makeMessage("find me a hotel"))

        clock.advance(byMinutes: 25)
        try await store.markTurnReadOutsideContent(messageIdentifiers: [questionRecord.message.id], kinds: [.web])
        clock.advance(byMinutes: 6)

        let sessionAfterTheRead = try await store.currentSession()
        #expect(sessionAfterTheRead.identifier == questionRecord.sessionIdentifier, "31 minutes after the question, 6 after the read")
        #expect(sessionAfterTheRead.hasReadOutsideContent)
        #expect(sessionAfterTheRead.outsideContentKindsRead == [.web])
        let replyRecord = try await store.append(makeMessage("Here are some hotels", role: .assistant))
        #expect(replyRecord.sessionIdentifier == questionRecord.sessionIdentifier)

        // The mark still ends after a quiet break counted from the last activity.
        clock.advance(byMinutes: 30)
        let sessionAfterTheBreak = try await store.currentSession()
        #expect(sessionAfterTheBreak.identifier != questionRecord.sessionIdentifier)
        #expect(!sessionAfterTheBreak.hasReadOutsideContent)
    }

    @Test func updatingTheNewestMessageIsActivityEvenAfterALongSilence() async throws {
        let clock = StreamTestClock()
        let store = try makeInMemoryStore(clock: clock)

        // A reply updated 29 minutes in keeps its session for 29 more.
        var replyBeingWritten = makeMessage("working…", role: .assistant)
        let replyRecord = try await store.append(replyBeingWritten)
        clock.advance(byMinutes: 29)
        replyBeingWritten.text = "working… still"
        try await store.update(replyBeingWritten)
        clock.advance(byMinutes: 29)
        #expect(try await store.currentSession().identifier == replyRecord.sessionIdentifier)

        // A turn that is silent for more than 30 minutes and then finishes: its final update is activity of its own session.
        clock.advance(byMinutes: 1)
        let secondRecord = try await store.append(makeMessage("one more thing"))
        let secondSessionIdentifier = secondRecord.sessionIdentifier
        var finalReply = makeMessage("", role: .assistant)
        try await store.append(finalReply)
        clock.advance(byMinutes: 40)
        finalReply.text = "Done, after a long run"
        try await store.update(finalReply)
        clock.advance(byMinutes: 1)

        let followUp = try await store.append(makeMessage("thanks"))
        #expect(followUp.sessionIdentifier == secondSessionIdentifier, "the turn in progress kept its session alive")
    }

    @Test func relaunchingStartsAFreshUnmarkedSession() async throws {
        let clock = StreamTestClock()
        let store = try makeInMemoryStore(clock: clock)
        let questionRecord = try await store.append(makeMessage("read this page"))
        try await store.markTurnReadOutsideContent(messageIdentifiers: [questionRecord.message.id], kinds: [.web])
        let markedSession = try await store.currentSession()
        #expect(markedSession.hasReadOutsideContent)
        #expect(markedSession.identifier == questionRecord.sessionIdentifier)

        clock.advance(byMinutes: 2)
        try await store.startNewSessionAfterRelaunch()

        let sessionAfterRelaunch = try await store.currentSession()
        #expect(sessionAfterRelaunch.identifier != markedSession.identifier)
        #expect(!sessionAfterRelaunch.hasReadOutsideContent)
        #expect(sessionAfterRelaunch.outsideContentKindsRead.isEmpty)
        let nextMessage = try await store.append(makeMessage("hello again"))
        #expect(nextMessage.sessionIdentifier == sessionAfterRelaunch.identifier, "the next message joins the new session")

        // Launching again with nothing said in between doesn't pile up empty sessions.
        try await store.startNewSessionAfterRelaunch()
        try await store.startNewSessionAfterRelaunch()
        let sessions = try await store.sessions(fromSequence: 0)
        #expect(sessions.count == 2, "only sessions with messages show")
    }

    @Test func markingATurnSetsItsFlagsAndTheSessionsKinds() async throws {
        let clock = StreamTestClock()
        let store = try makeInMemoryStore(clock: clock)
        let questionRecord = try await store.append(makeMessage("what's on this page?"))
        let replyRecord = try await store.append(makeMessage("It says…", role: .assistant))
        let unrelatedRecord = try await store.append(makeMessage("and by the way"))
        #expect(try await store.currentSession().hasReadOutsideContent == false)

        try await store.markTurnReadOutsideContent(
            messageIdentifiers: [questionRecord.message.id, replyRecord.message.id],
            kinds: [.web]
        )
        try await store.markTurnReadOutsideContent(messageIdentifiers: [], kinds: [.file, .screen])

        let records = try await store.newestMessages(limit: 10)
        #expect(records.map(\.turnReadOutsideContent) == [true, true, false])
        #expect(records[2].message.id == unrelatedRecord.message.id)
        let session = try await store.currentSession()
        #expect(session.hasReadOutsideContent)
        #expect(session.outsideContentKindsRead == [.web, .file, .screen], "kinds add up within a session")

        // After a quiet break, a new session starts clean; the earlier one keeps its mark.
        clock.advance(byMinutes: 31)
        let afterBreak = try await store.currentSession()
        #expect(afterBreak.identifier != session.identifier)
        #expect(!afterBreak.hasReadOutsideContent)
        #expect(afterBreak.outsideContentKindsRead.isEmpty)
        let earlierSessions = try await store.sessions(fromSequence: 0)
        #expect(earlierSessions.count == 1)
        #expect(earlierSessions[0].hasReadOutsideContent)
        #expect(earlierSessions[0].outsideContentKindsRead == [.web, .file, .screen])
    }

    @Test func aKindThisBuildDoesNotKnowReadsAsAFileSoAMarkIsNeverLost() async throws {
        let throwawayFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        do {
            let store = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL))
            try await store.append(makeMessage("hello"))
            try await store.markTurnReadOutsideContent(messageIdentifiers: [], kinds: [.web])
        }
        do {
            let database = try SQLiteDatabase(location: .file(throwawayFolderURL.appendingPathComponent("stream.sqlite")))
            try database.execute("UPDATE sessions SET outside_content_kinds = '[\"web\",\"hologram\"]'")
        }

        let reopenedStore = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL))
        let session = try await reopenedStore.currentSession()
        #expect(session.outsideContentKindsRead == [.web, .file])
        #expect(session.hasReadOutsideContent)
    }

    @Test func aStreamKeepsItsMessagesSessionsAndMarksAcrossReopens() async throws {
        let throwawayFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let clock = StreamTestClock()
        let firstRecord: ElfStreamMessageRecord
        do {
            let store = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL), now: { clock.current })
            firstRecord = try await store.append(makeMessage("kept on disk"))
            try await store.markTurnReadOutsideContent(messageIdentifiers: [firstRecord.message.id], kinds: [.attachment])
            try await store.saveSummary(ElfStreamSummary(
                text: "Planning a trip", coversThroughSequence: 3, updatedAt: clock.current, wasEditedByUser: false, isStale: false
            ))
        }

        clock.advance(byMinutes: 5)
        let reopenedStore = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL), now: { clock.current })
        let records = try await reopenedStore.newestMessages(limit: 10)
        #expect(records.count == 1)
        #expect(records[0].message == firstRecord.message)
        #expect(records[0].turnReadOutsideContent)
        #expect(records[0].sessionIdentifier == firstRecord.sessionIdentifier)
        let session = try await reopenedStore.currentSession()
        #expect(session.identifier == firstRecord.sessionIdentifier, "reopening alone doesn't end a session; the launch asks for that")
        #expect(session.outsideContentKindsRead == [.attachment])
        #expect(try await reopenedStore.summary()?.text == "Planning a trip")
        let noticeAfterReopen = await reopenedStore.takeDamagedNotice()
        #expect(!noticeAfterReopen)
    }

    // MARK: The summary

    @Test func theSummaryIsOneRowThatCanBeReplaced() async throws {
        let store = try makeInMemoryStore()
        #expect(try await store.summary() == nil)

        let firstSummary = ElfStreamSummary(
            text: "Talked about Porto.",
            coversThroughSequence: 12,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_100),
            wasEditedByUser: false,
            isStale: false
        )
        try await store.saveSummary(firstSummary)
        #expect(try await store.summary() == firstSummary)

        let editedSummary = ElfStreamSummary(
            text: "Talked about Porto. Prefers trains.",
            coversThroughSequence: 20,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_200),
            wasEditedByUser: true,
            isStale: true
        )
        try await store.saveSummary(editedSummary)
        #expect(try await store.summary() == editedSummary)
    }

    // MARK: Deleting

    @Test func deletingAMessageRemovesItsRowSearchEntryAndFoldersAndMarksACoveringSummaryStale() async throws {
        let throwawayFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let store = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL))
        let keptRecord = try await store.append(makeMessage("Porto is lovely"))
        let doomedRecord = try await store.append(makeMessage("The password hint is Lisbon"))
        let laterRecord = try await store.append(makeMessage("Lisbon too"))
        let doomedAttachmentFolderURL = try makeFolder(named: doomedRecord.message.id.uuidString, inside: store.attachmentsDirectoryURL)
        let doomedLessonFolderURL = try makeFolder(named: doomedRecord.message.id.uuidString, inside: store.lessonsDirectoryURL)
        let keptAttachmentFolderURL = try makeFolder(named: keptRecord.message.id.uuidString, inside: store.attachmentsDirectoryURL)
        try await store.saveSummary(ElfStreamSummary(
            text: "Porto and Lisbon", coversThroughSequence: doomedRecord.sequence, updatedAt: Date(), wasEditedByUser: false, isStale: false
        ))
        #expect(try await store.search(words: "lisbon", limit: 10).count == 2)

        try await store.deleteMessage(identifier: doomedRecord.message.id)

        #expect(texts(of: try await store.newestMessages(limit: 10)) == ["Porto is lovely", "Lisbon too"])
        let lisbonHits = try await store.search(words: "lisbon", limit: 10)
        #expect(lisbonHits.map(\.messageIdentifier) == [laterRecord.message.id], "the deleted message is no longer found")
        #expect(try await store.search(words: "password", limit: 10).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: doomedAttachmentFolderURL.path))
        #expect(!FileManager.default.fileExists(atPath: doomedLessonFolderURL.path))
        #expect(FileManager.default.fileExists(atPath: keptAttachmentFolderURL.path), "another message's files are left alone")
        #expect(try await store.summary()?.isStale == true)

        // Deleting something the summary doesn't cover leaves it as it was, and a message that's gone is no error.
        try await store.saveSummary(ElfStreamSummary(
            text: "Porto", coversThroughSequence: keptRecord.sequence, updatedAt: Date(), wasEditedByUser: false, isStale: false
        ))
        try await store.deleteMessage(identifier: laterRecord.message.id)
        #expect(try await store.summary()?.isStale == false)
        try await store.deleteMessage(identifier: laterRecord.message.id)
    }

    @Test func aDeletedMessagesWordsAreGoneFromTheFilesOnDisk() async throws {
        let throwawayFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let store = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL))
        for number in 1 ... 40 {
            try await store.append(makeMessage("Filler message number \(number) about hotels and trains"))
        }
        let secretRecord = try await store.append(makeMessage("The vault word is Xylophonezebra and also Quincunxwhale"))
        for number in 41 ... 60 {
            try await store.append(makeMessage("More filler message number \(number)"))
        }

        func bytesOnDisk() throws -> Data {
            var allBytes = Data()
            for fileName in ["stream.sqlite", "stream.sqlite-wal"] {
                let fileURL = throwawayFolderURL.appendingPathComponent(fileName)
                if let fileBytes = try? Data(contentsOf: fileURL) { allBytes.append(fileBytes) }
            }
            return allBytes
        }
        func occurrences(of word: String, in bytes: Data) -> Int {
            // The index keeps words lowercased, the message keeps them as written: look for both.
            bytes.numberOfOccurrences(of: Data(word.utf8)) + bytes.numberOfOccurrences(of: Data(word.lowercased().utf8))
        }

        let bytesBefore = try bytesOnDisk()
        #expect(occurrences(of: "Xylophonezebra", in: bytesBefore) > 0, "the test looks in the right files")

        try await store.deleteMessage(identifier: secretRecord.message.id)

        let bytesAfter = try bytesOnDisk()
        #expect(occurrences(of: "Xylophonezebra", in: bytesAfter) == 0)
        #expect(occurrences(of: "Quincunxwhale", in: bytesAfter) == 0)
        #expect(occurrences(of: "Filler message number 7", in: bytesAfter) > 0, "the rest of the history is still there")
    }

    @Test func clearingOlderHistoryKeepsTheNewerMessagesAndStalesTheSummary() async throws {
        let throwawayFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let clock = StreamTestClock()
        let store = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL), now: { clock.current })
        let dayInSeconds: TimeInterval = 24 * 60 * 60
        let now = clock.current
        let oldRecord = try await store.append(makeMessage("old question", createdAt: now.addingTimeInterval(-10 * dayInSeconds)))
        let oldReply = try await store.append(makeMessage("old answer", role: .assistant, createdAt: now.addingTimeInterval(-10 * dayInSeconds + 5)))
        clock.advance(byMinutes: 60)
        let recentRecord = try await store.append(makeMessage("recent question", createdAt: now.addingTimeInterval(-1 * dayInSeconds)))
        let oldFolderURL = try makeFolder(named: oldRecord.message.id.uuidString, inside: store.attachmentsDirectoryURL)
        let oldLessonURL = try makeFolder(named: oldReply.message.id.uuidString, inside: store.lessonsDirectoryURL)
        let recentFolderURL = try makeFolder(named: recentRecord.message.id.uuidString, inside: store.attachmentsDirectoryURL)
        try await store.saveSummary(ElfStreamSummary(
            text: "Old things", coversThroughSequence: oldReply.sequence, updatedAt: now, wasEditedByUser: true, isStale: false
        ))

        try await store.clearHistory(olderThan: now.addingTimeInterval(-7 * dayInSeconds))

        #expect(texts(of: try await store.newestMessages(limit: 10)) == ["recent question"])
        #expect(try await store.search(words: "old", limit: 10).isEmpty)
        #expect(try await store.search(words: "recent", limit: 10).count == 1)
        #expect(!FileManager.default.fileExists(atPath: oldFolderURL.path))
        #expect(!FileManager.default.fileExists(atPath: oldLessonURL.path))
        #expect(FileManager.default.fileExists(atPath: recentFolderURL.path))
        let summary = try #require(try await store.summary())
        #expect(summary.isStale, "it covered messages that are gone")
        #expect(summary.text == "Old things", "the user's text stays until it is rebuilt")
        #expect(summary.wasEditedByUser)
    }

    @Test func clearingEverythingEmptiesTheStreamItsSummaryAndFoldersButKeepsTheSafetyMark() async throws {
        let throwawayFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let clock = StreamTestClock()
        let store = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL), now: { clock.current })
        let firstRecord = try await store.append(makeMessage("one"))
        clock.advance(byMinutes: 40)
        let secondRecord = try await store.append(makeMessage("two"))
        try await store.markTurnReadOutsideContent(messageIdentifiers: [secondRecord.message.id], kinds: [.web])
        let attachmentFolderURL = try makeFolder(named: firstRecord.message.id.uuidString, inside: store.attachmentsDirectoryURL)
        let lessonFolderURL = try makeFolder(named: secondRecord.message.id.uuidString, inside: store.lessonsDirectoryURL)
        try await store.saveSummary(ElfStreamSummary(
            text: "Before", coversThroughSequence: 1, updatedAt: clock.current, wasEditedByUser: false, isStale: false
        ))

        try await store.clearHistory(olderThan: nil)

        #expect(try await store.newestMessages(limit: 10).isEmpty)
        #expect(try await store.summary() == nil)
        #expect(try await store.search(words: "one", limit: 10).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: attachmentFolderURL.path))
        #expect(!FileManager.default.fileExists(atPath: lessonFolderURL.path))
        // Clearing the transcript doesn't clear what a turn in flight has read: the live session keeps its mark.
        let session = try await store.currentSession()
        #expect(session.hasReadOutsideContent)
        #expect(session.outsideContentKindsRead == [.web])
        #expect(try await store.sessions(fromSequence: 0).isEmpty)

        // The stream goes on from where it was: a new message gets a sequence no earlier message had.
        let nextRecord = try await store.append(makeMessage("fresh start"))
        #expect(nextRecord.sequence > secondRecord.sequence)
        #expect(texts(of: try await store.newestMessages(limit: 10)) == ["fresh start"])
    }

    /// A damaged file set aside is a whole old history: clearing everything removes those copies (and their -wal and
    /// -shm) too, and never the stream's own file. Clearing only older messages leaves them.
    @Test func clearingEverythingRemovesTheDamagedCopiesSetAside() async throws {
        let throwawayFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let damagedCopyNames = [
            "stream.sqlite.damaged-2026-12-01-101010",
            "stream.sqlite.damaged-2026-12-01-101010-wal",
            "stream.sqlite.damaged-2026-12-01-101010-shm",
            "stream.sqlite.damaged-2026-12-01-101010-2",
        ]
        for damagedCopyName in damagedCopyNames {
            try Data("an old history".utf8).write(to: throwawayFolderURL.appendingPathComponent(damagedCopyName))
        }
        let store = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL))
        try await store.append(makeMessage("one"))

        try await store.clearHistory(olderThan: Date(timeIntervalSince1970: 0))
        for damagedCopyName in damagedCopyNames {
            #expect(FileManager.default.fileExists(atPath: throwawayFolderURL.appendingPathComponent(damagedCopyName).path))
        }

        try await store.clearHistory(olderThan: nil)

        let filesLeft = try FileManager.default.contentsOfDirectory(atPath: throwawayFolderURL.path)
        #expect(!filesLeft.contains { $0.contains(".damaged-") }, "left: \(filesLeft)")
        #expect(filesLeft.contains("stream.sqlite"))
        #expect(try await store.newestMessages(limit: 10).isEmpty)
        try await store.append(makeMessage("still works"))
    }

    // MARK: Searching

    @Test func searchFindsWordsWhateverTheirCaseOrAccentsAndHighlightsThem() async throws {
        let store = try makeInMemoryStore(elfIdentifier: "researcher")
        let cafeRecord = try await store.append(makeMessage("We had Café con leche near the Ribeira in Porto", role: .assistant))
        try await store.append(makeMessage("Something else entirely"))

        for typedWords in ["cafe", "CAFÉ", "Cafe leche", "caf"] {
            let hits = try await store.search(words: typedWords, limit: 10)
            #expect(hits.count == 1, "\(typedWords) finds the message")
            #expect(hits.first?.messageIdentifier == cafeRecord.message.id)
        }

        let hit = try #require(try await store.search(words: "porto cafe", limit: 10).first)
        #expect(hit.elfIdentifier == "researcher")
        #expect(hit.role == .assistant)
        #expect(hit.createdAt == cafeRecord.message.createdAt)
        let highlightedWords = hit.matchedRanges.map { String(hit.snippet[$0]) }
        #expect(highlightedWords == ["Café", "Porto"])
        #expect(!hit.snippet.contains("\u{E000}") && !hit.snippet.contains("\u{E001}"), "no marker is left in the text")

        #expect(try await store.search(words: "lisbon", limit: 10).isEmpty)
        #expect(try await store.search(words: "   ", limit: 10).isEmpty)
        #expect(try await store.search(words: "café", limit: 0).isEmpty)
    }

    @Test func searchReturnsTheNewestMatchesFirstUpToTheLimit() async throws {
        let store = try makeInMemoryStore()
        var identifiersInOrder: [UUID] = []
        for number in 1 ... 8 {
            let record = try await store.append(makeMessage("hotel idea number \(number)"))
            identifiersInOrder.append(record.message.id)
        }

        let hits = try await store.search(words: "hotel", limit: 3)

        #expect(hits.map(\.messageIdentifier) == [identifiersInOrder[7], identifiersInOrder[6], identifiersInOrder[5]])
    }

    @Test func aLongMessageIsShownAsAnExcerptAroundTheMatch() async throws {
        let store = try makeInMemoryStore()
        let longText = String(repeating: "filler words about nothing in particular ", count: 60)
            + "the answer is Quokka for sure "
            + String(repeating: "and more filler to close it out ", count: 60)
        try await store.append(makeMessage(longText))

        let hit = try #require(try await store.search(words: "quokka", limit: 5).first)

        #expect(hit.snippet.count < longText.count / 5, "an excerpt, not the whole message")
        #expect(hit.snippet.contains("Quokka"))
        #expect(hit.matchedRanges.map { String(hit.snippet[$0]) } == ["Quokka"])
    }

    @Test func recallReturnsWholeMatchingMessagesNewestFirstWithinADateRange() async throws {
        let store = try makeInMemoryStore()
        let dayInSeconds: TimeInterval = 24 * 60 * 60
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var identifiers: [String: UUID] = [:]
        for (label, dayOffset) in [("june", 0.0), ("july", 30.0), ("august", 60.0)] {
            let record = try await store.append(makeMessage("The hotel in \(label) was nice", createdAt: start.addingTimeInterval(dayOffset * dayInSeconds)))
            identifiers[label] = record.message.id
        }
        try await store.append(makeMessage("Nothing about lodging", createdAt: start.addingTimeInterval(61 * dayInSeconds)))

        let everything = try await store.recall(words: "hotel nice", from: nil, to: nil, limit: 8)
        #expect(everything.map(\.message.id) == [identifiers["august"], identifiers["july"], identifiers["june"]].compactMap { $0 })

        let middle = try await store.recall(
            words: "hotel", from: start.addingTimeInterval(10 * dayInSeconds), to: start.addingTimeInterval(40 * dayInSeconds), limit: 8
        )
        #expect(middle.map(\.message.id) == [identifiers["july"]].compactMap { $0 })

        let fromAugust = try await store.recall(words: "hotel", from: start.addingTimeInterval(60 * dayInSeconds), to: nil, limit: 8)
        #expect(fromAugust.map(\.message.id) == [identifiers["august"]].compactMap { $0 }, "the range includes its ends")
        #expect(try await store.recall(words: "hotel", from: nil, to: nil, limit: 2).count == 2)
        #expect(try await store.recall(words: "!!!", from: nil, to: nil, limit: 8).isEmpty)
    }

    // MARK: Files and damage

    @Test func anInMemoryStreamWritesNoFileAndHasNoFolders() async throws {
        let throwawayFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let store = try makeInMemoryStore()

        let record = try await store.append(makeMessage("only in memory"))
        try await store.markTurnReadOutsideContent(messageIdentifiers: [record.message.id], kinds: [.web])
        try await store.saveSummary(ElfStreamSummary(
            text: "s", coversThroughSequence: 1, updatedAt: Date(), wasEditedByUser: false, isStale: false
        ))
        try await store.deleteMessage(identifier: record.message.id)
        try await store.clearHistory(olderThan: nil)

        #expect(store.attachmentsDirectoryURL == nil)
        #expect(store.lessonsDirectoryURL == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: throwawayFolderURL.path).isEmpty)
    }

    @Test func anOnDiskStreamLivesInItsOwnFolderWithAttachmentAndLessonFolders() async throws {
        let throwawayFolderURL = try makeThrowawayFolder().appendingPathComponent("elf-abc", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL.deletingLastPathComponent()) }

        let store = try ElfStreamStore(elfIdentifier: "elf-abc", location: .onDisk(directoryURL: throwawayFolderURL))

        #expect(FileManager.default.fileExists(atPath: throwawayFolderURL.appendingPathComponent("stream.sqlite").path))
        #expect(store.attachmentsDirectoryURL == throwawayFolderURL.appendingPathComponent("Attachments", isDirectory: true))
        #expect(store.lessonsDirectoryURL == throwawayFolderURL.appendingPathComponent("Lessons", isDirectory: true))
        #expect(store.elfIdentifier == "elf-abc")
    }

    @Test func aFileThatIsNotADatabaseIsSetAsideAndANewStreamStarts() async throws {
        let throwawayFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let databaseFileURL = throwawayFolderURL.appendingPathComponent("stream.sqlite")
        let garbageBytes = Data(repeating: 0x41, count: 5_000)
        try garbageBytes.write(to: databaseFileURL)
        try Data("wal bytes".utf8).write(to: throwawayFolderURL.appendingPathComponent("stream.sqlite-wal"))
        try Data("shm bytes".utf8).write(to: throwawayFolderURL.appendingPathComponent("stream.sqlite-shm"))
        let clock = StreamTestClock(startingAt: Date(timeIntervalSince1970: 1_800_000_000))

        let store = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL), now: { clock.current })

        let firstNotice = await store.takeDamagedNotice()
        let secondNotice = await store.takeDamagedNotice()
        #expect(firstNotice, "the notice is there once...")
        #expect(!secondNotice, "...and only once")
        let namesInFolder = try FileManager.default.contentsOfDirectory(atPath: throwawayFolderURL.path)
        let damagedMainNames = namesInFolder.filter { $0.hasPrefix("stream.sqlite.damaged-") && !$0.hasSuffix("-wal") && !$0.hasSuffix("-shm") }
        let damagedMainName = try #require(damagedMainNames.first)
        #expect(damagedMainNames.count == 1)
        #expect(damagedMainName.count == "stream.sqlite.damaged-".count + "yyyy-MM-dd-HHmmss".count)
        #expect(try Data(contentsOf: throwawayFolderURL.appendingPathComponent(damagedMainName)) == garbageBytes, "the damaged file is kept whole")

        // The new stream works, and the old side files weren't left to confuse it.
        try await store.append(makeMessage("a fresh start"))
        #expect(texts(of: try await store.newestMessages(limit: 5)) == ["a fresh start"])
        let reopenedStore = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL))
        #expect(try await reopenedStore.newestMessages(limit: 5).count == 1)
        let noticeFromHealthyFile = await reopenedStore.takeDamagedNotice()
        #expect(!noticeFromHealthyFile, "a healthy file raises no notice")
    }

    @Test func settingAsideCopiesTheDatabaseAndItsSideFilesThenRemovesTheOriginals() throws {
        let throwawayFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let databaseFileURL = throwawayFolderURL.appendingPathComponent("stream.sqlite")
        try Data("database bytes".utf8).write(to: databaseFileURL)
        try Data("wal bytes".utf8).write(to: throwawayFolderURL.appendingPathComponent("stream.sqlite-wal"))
        try Data("shm bytes".utf8).write(to: throwawayFolderURL.appendingPathComponent("stream.sqlite-shm"))
        try Data("another file".utf8).write(to: throwawayFolderURL.appendingPathComponent("notes.txt"))

        try ElfStreamStore.setAsideDamagedFiles(of: databaseFileURL, at: Date(timeIntervalSince1970: 1_800_000_000))

        let namesInFolder = try FileManager.default.contentsOfDirectory(atPath: throwawayFolderURL.path)
        let damagedName = try #require(namesInFolder.first { $0.hasPrefix("stream.sqlite.damaged-") && !$0.hasSuffix("-wal") && !$0.hasSuffix("-shm") })
        #expect(try Data(contentsOf: throwawayFolderURL.appendingPathComponent(damagedName)) == Data("database bytes".utf8))
        #expect(try Data(contentsOf: throwawayFolderURL.appendingPathComponent(damagedName + "-wal")) == Data("wal bytes".utf8))
        #expect(try Data(contentsOf: throwawayFolderURL.appendingPathComponent(damagedName + "-shm")) == Data("shm bytes".utf8))
        #expect(Set(namesInFolder) == ["notes.txt", damagedName, damagedName + "-wal", damagedName + "-shm"], "the originals are gone, nothing else is touched")

        // With no side files, only the database is copied.
        try Data("lonely database".utf8).write(to: databaseFileURL)
        try ElfStreamStore.setAsideDamagedFiles(of: databaseFileURL, at: Date(timeIntervalSince1970: 1_800_000_100))
        #expect(!FileManager.default.fileExists(atPath: databaseFileURL.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: throwawayFolderURL.path).count == 4 + 1)
    }

    @Test func aDatabaseWhoseBodyIsDamagedFailsItsIntegrityCheckAndIsSetAside() async throws {
        let throwawayFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let databaseFileURL = throwawayFolderURL.appendingPathComponent("stream.sqlite")
        do {
            let store = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL))
            for number in 1 ... 300 {
                try await store.append(makeMessage("A message that takes up some room in the file, number \(number), " + String(repeating: "x", count: 100)))
            }
        }
        let intactBytes = try Data(contentsOf: databaseFileURL)
        #expect(intactBytes.count > 4_096 * 4)
        var damagedBytes = intactBytes.prefix(4_096)
        damagedBytes.append(Data(repeating: 0xA7, count: intactBytes.count - 4_096))
        try damagedBytes.write(to: databaseFileURL)

        let store = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL))

        let damagedNotice = await store.takeDamagedNotice()
        #expect(damagedNotice)
        #expect(try await store.newestMessages(limit: 5).isEmpty, "a new, empty stream")
        let setAsideNames = try FileManager.default.contentsOfDirectory(atPath: throwawayFolderURL.path)
            .filter { $0.hasPrefix("stream.sqlite.damaged-") }
        #expect(setAsideNames.count >= 1)
        let setAsideSize = try #require(setAsideNames.first { !$0.hasSuffix("-wal") && !$0.hasSuffix("-shm") }
            .flatMap { try? Data(contentsOf: throwawayFolderURL.appendingPathComponent($0)).count })
        #expect(setAsideSize == intactBytes.count, "the damaged file was copied whole")
    }

    @Test func twoDamagedFilesSetAsideInTheSameSecondDoNotWriteOverEachOther() async throws {
        let throwawayFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let databaseFileURL = throwawayFolderURL.appendingPathComponent("stream.sqlite")
        let fixedMoment = Date(timeIntervalSince1970: 1_800_000_000)
        let firstGarbage = Data(repeating: 0x41, count: 5_000)
        let secondGarbage = Data(repeating: 0x42, count: 6_000)

        try firstGarbage.write(to: databaseFileURL)
        do {
            let firstStore = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL), now: { fixedMoment })
            let firstNotice = await firstStore.takeDamagedNotice()
            #expect(firstNotice)
        }
        try secondGarbage.write(to: databaseFileURL)
        do {
            let secondStore = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL), now: { fixedMoment })
            let secondNotice = await secondStore.takeDamagedNotice()
            #expect(secondNotice)
        }

        let setAsideFiles = try FileManager.default.contentsOfDirectory(atPath: throwawayFolderURL.path)
            .filter { $0.hasPrefix("stream.sqlite.damaged-") && !$0.hasSuffix("-wal") && !$0.hasSuffix("-shm") }
        let setAsideContents = try setAsideFiles.map { try Data(contentsOf: throwawayFolderURL.appendingPathComponent($0)) }
        #expect(setAsideFiles.count == 2)
        #expect(Set(setAsideContents) == [firstGarbage, secondGarbage], "both damaged files are kept")
    }

    @Test func aDatabaseFromANewerElfhubIsRefusedAndNotMovedAside() async throws {
        let throwawayFolderURL = try makeThrowawayFolder()
        defer { try? FileManager.default.removeItem(at: throwawayFolderURL) }
        let databaseFileURL = throwawayFolderURL.appendingPathComponent("stream.sqlite")
        do {
            let database = try SQLiteDatabase(location: .file(databaseFileURL))
            try database.setUserVersion(ElfStreamSchema.currentVersion + 1)
        }
        let bytesBefore = try Data(contentsOf: databaseFileURL)

        #expect(throws: ElfStreamSchemaError.createdByANewerVersion(foundVersion: ElfStreamSchema.currentVersion + 1)) {
            _ = try ElfStreamStore(elfIdentifier: "main", location: .onDisk(directoryURL: throwawayFolderURL))
        }

        #expect(try Data(contentsOf: databaseFileURL) == bytesBefore, "the file is left as it was")
        let namesInFolder = try FileManager.default.contentsOfDirectory(atPath: throwawayFolderURL.path)
        #expect(!namesInFolder.contains { $0.contains("damaged") })
    }

    // MARK: Speed

    @Test func aStreamOfTenThousandMessagesStillPagesAndSearchesQuickly() async throws {
        let store = try makeInMemoryStore()
        for number in 1 ... 10_000 {
            let topic = number % 1_000 == 0 ? "needleword" : "ordinary"
            try await store.append(makeMessage("Message \(number) about \(topic) things and plans for the weekend in Porto"))
        }
        let clock = ContinuousClock()

        let pagingStart = clock.now
        let newestPage = try await store.newestMessages(limit: 60)
        let pagingTime = clock.now - pagingStart

        let searchStart = clock.now
        let searchHits = try await store.search(words: "needleword", limit: 50)
        let searchTime = clock.now - searchStart

        let earlierPagingStart = clock.now
        let earlierPage = try await store.messages(beforeSequence: newestPage[0].sequence, limit: 60)
        let earlierPagingTime = clock.now - earlierPagingStart

        let prefixSearchStart = clock.now
        let prefixHits = try await store.search(words: "weekend in por", limit: 50)
        let prefixSearchTime = clock.now - prefixSearchStart

        print("ElfStreamStore timings at 10,000 messages: newest page \(pagingTime), earlier page \(earlierPagingTime), search \(searchTime), prefix search \(prefixSearchTime)")
        #expect(newestPage.count == 60)
        #expect(earlierPage.count == 60)
        #expect(searchHits.count == 10)
        #expect(prefixHits.count == 50)
        #expect(pagingTime < .milliseconds(200), "the newest page took \(pagingTime)")
        #expect(earlierPagingTime < .milliseconds(200), "an earlier page took \(earlierPagingTime)")
        #expect(searchTime < .milliseconds(200), "a search took \(searchTime)")
        #expect(prefixSearchTime < .milliseconds(200), "a search with a prefix took \(prefixSearchTime)")
    }
}

private extension Data {
    /// How many times `pattern` occurs in this data, not counting overlaps.
    func numberOfOccurrences(of pattern: Data) -> Int {
        guard !pattern.isEmpty else { return 0 }
        var occurrenceCount = 0
        var searchStart = startIndex
        while let foundRange = range(of: pattern, in: searchStart ..< endIndex) {
            occurrenceCount += 1
            searchStart = foundRange.upperBound
        }
        return occurrenceCount
    }
}
