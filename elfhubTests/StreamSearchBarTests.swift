//
//  StreamSearchBarTests.swift
//  elfhubTests
//
//  The top bar's search (`StreamSearchModel`: open, debounced, at most 50
//  hits, Esc or clearing closes, a hit selects its Elf and reveals the
//  message, a refused switch says why), what a result does (the stream it
//  opens comes on screen loaded back to the message, in the stream's own
//  order, however the reads land) and the stream's day and session
//  dividers. In-memory streams and throwaway settings only.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct StreamSearchBarTests {
    /// A view model over in-memory streams, with a settings domain of its own.
    private static func makeIsolatedTextChatViewModel() -> (textChatViewModel: TextChatViewModel, cleanUp: () -> Void) {
        let userDefaultsSuiteName = "elfhub-tests-stream-search-\(UUID().uuidString)"
        let chatConversationStore = ChatConversationStore(
            storageDirectoryURL: nil,
            userDefaults: UserDefaults(suiteName: userDefaultsSuiteName)!
        )
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        return (textChatViewModel, {
            UserDefaults().removePersistentDomain(forName: userDefaultsSuiteName)
        })
    }

    private static func record(sequence: Int64, text: String) -> ElfStreamMessageRecord {
        ElfStreamMessageRecord(
            sequence: sequence,
            sessionIdentifier: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            turnReadOutsideContent: false,
            message: StoredChatMessage(role: .user, text: text)
        )
    }

    // MARK: - Revealing a message

    @Test func theNewestPageArrivingAfterAnEarlierPageKeepsTheStreamInItsOrder() {
        var window = ChatConversation.stream(ofElf: "juniper")
        // A revealed message's neighbours were put in first…
        window.mergeEarlierPage((10...12).map { Self.record(sequence: $0, text: "old \($0)") }, pageSize: 3)
        // …and the newest page, read before them, lands after.
        window.mergeNewestPage((90...92).map { Self.record(sequence: $0, text: "new \($0)") }, pageSize: 60)

        #expect(window.messages.map(\.text) == ["old 10", "old 11", "old 12", "new 90", "new 91", "new 92"])
        #expect(window.firstLoadedSequence == 10)
    }

    @Test func aMessageSaidThisLaunchStaysAtTheEndWhenTheNewestPageLands() {
        var window = ChatConversation.stream(ofElf: "juniper")
        window.appendExchange(userText: "just asked", inputSource: .typed)
        window.mergeNewestPage((5...6).map { Self.record(sequence: $0, text: "stored \($0)") }, pageSize: 60)

        #expect(window.messages.map(\.text) == ["stored 5", "stored 6", "just asked", ""])
    }

    @Test func revealingAMessageRightAwayLoadsOneUnbrokenStretchInOrder() async throws {
        let (textChatViewModel, cleanUp) = Self.makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        let storedMessages = (0..<150).map { messageIndex in
            StoredChatMessage(role: messageIndex.isMultiple(of: 2) ? .user : .assistant, text: "message \(messageIndex)")
        }
        try await textChatViewModel.streamLibrary.perform(onStreamOf: "juniper") { store in
            for storedMessage in storedMessages {
                try await store.append(storedMessage)
            }
        }

        // Asked before the Elf's newest page was even read (a search result or a notification click).
        let revealRefusal = await textChatViewModel.reveal(messageIdentifier: storedMessages[20].id, inElf: "juniper")
        #expect(revealRefusal == nil)
        // The reveal merged the newest page before filling the gap; nothing is left to land after it.
        await textChatViewModel.waitForNewestPage(ofStreamWithIdentifier: "juniper")

        #expect(textChatViewModel.activeConversation.streamIdentifier == "juniper")
        #expect(textChatViewModel.revealedMessageIdentifier == storedMessages[20].id)
        let loadedTexts = textChatViewModel.messages.map(\.text)
        let firstLoadedIndex = try #require(storedMessages.firstIndex { $0.text == loadedTexts.first })
        #expect(firstLoadedIndex <= 20)
        // Everything from there to the newest message, each once, in the stream's order.
        #expect(loadedTexts == storedMessages[firstLoadedIndex...].map(\.text))
    }

    @Test func revealingIsRefusedWhileAReplyRunsAndTheStreamOnScreenStays() async throws {
        let (textChatViewModel, cleanUp) = Self.makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        let juniperMessage = StoredChatMessage(role: .user, text: "about tulips")
        try await textChatViewModel.streamLibrary.perform(onStreamOf: "juniper") { store in
            try await store.append(juniperMessage)
        }
        textChatViewModel.typedTurnResponderForTests = GuidedTourTests.answerThatStreamsUntilStopped
        textChatViewModel.draft = "what's on my screen?"
        textChatViewModel.sendDraft()
        #expect(textChatViewModel.isResponding)

        let revealRefusal = await textChatViewModel.reveal(messageIdentifier: juniperMessage.id, inElf: "juniper")
        #expect(revealRefusal == .workIsRunning)
        #expect(textChatViewModel.activeConversation.streamIdentifier == ElfManager.mainElfIdentifier)
        #expect(textChatViewModel.revealedMessageIdentifier == nil)

        textChatViewModel.stopCurrentReply()
        await GuidedTourTests.waitUntilNotResponding(textChatViewModel)
    }

    // MARK: - The search model

    private static func hit(elfIdentifier: String = "main", snippet: String = "porto hotel", minutesAgo: Double = 0) -> ElfStreamSearchHit {
        ElfStreamSearchHit(
            elfIdentifier: elfIdentifier,
            messageIdentifier: UUID(),
            createdAt: Date(timeIntervalSince1970: 1_800_000_000 - minutesAgo * 60),
            role: .user,
            snippet: snippet,
            matchedRanges: []
        )
    }

    /// A search model whose searches and reveals are recorded.
    @MainActor
    private final class RecordingSearch {
        var searchedWords: [String] = []
        var askedLimits: [Int] = []
        var revealedHits: [ElfStreamSearchHit] = []
        var answerHits: [ElfStreamSearchHit] = [StreamSearchBarTests.hit()]
        var revealRefusal: SelectedElfStore.SelectionRefusal?

        lazy var model = StreamSearchModel(
            searchStreams: { [unowned self] words, limit in
                self.searchedWords.append(words)
                self.askedLimits.append(limit)
                return self.answerHits
            },
            revealHit: { [unowned self] hit in
                self.revealedHits.append(hit)
                return self.revealRefusal
            },
            debounceInterval: .milliseconds(40)
        )
    }

    @Test func openingTurnsTheBandIntoAnEmptySearchAndNothingIsSearchedYet() async {
        let recordingSearch = RecordingSearch()
        let model = recordingSearch.model
        #expect(!model.isOpen)
        model.open()
        #expect(model.isOpen)
        #expect(model.words.isEmpty)
        #expect(model.hits.isEmpty)
        await model.waitForPendingSearch()
        #expect(recordingSearch.searchedWords.isEmpty)
    }

    @Test func typingIsDebouncedIntoOneSearchOfTheLastWords() async {
        let recordingSearch = RecordingSearch()
        let model = recordingSearch.model
        model.open()
        model.words = "p"
        model.words = "po"
        model.words = "porto"
        await model.waitForPendingSearch()
        #expect(recordingSearch.searchedWords == ["porto"])
        #expect(recordingSearch.askedLimits == [StreamSearchModel.maximumHitCount])
        #expect(StreamSearchModel.maximumHitCount == 50)
        #expect(model.hits.count == 1)
    }

    @Test func atMostFiftyHitsAreShownInTheOrderTheyCame() async {
        let recordingSearch = RecordingSearch()
        recordingSearch.answerHits = (0..<70).map { Self.hit(elfIdentifier: $0.isMultiple(of: 2) ? "main" : "juniper", minutesAgo: Double($0)) }
        let model = recordingSearch.model
        model.open()
        model.words = "porto"
        await model.waitForPendingSearch()
        #expect(model.hits.count == 50)
        #expect(model.hits == Array(recordingSearch.answerHits.prefix(50)))
    }

    @Test func escOrClearingTheFieldClosesIt() async {
        let recordingSearch = RecordingSearch()
        let model = recordingSearch.model
        model.open()
        model.words = "porto"
        await model.waitForPendingSearch()
        #expect(!model.hits.isEmpty)

        // Clearing the field closes it.
        model.words = ""
        #expect(!model.isOpen)
        #expect(model.hits.isEmpty)

        // Esc closes it, and a search still waiting never lands.
        model.open()
        model.words = "tulips"
        model.close()
        await model.waitForPendingSearch()
        #expect(!model.isOpen)
        #expect(model.words.isEmpty)
        #expect(model.hits.isEmpty)
        #expect(recordingSearch.searchedWords == ["porto"])
    }

    @Test func choosingAHitRevealsItThenCloses() async {
        let recordingSearch = RecordingSearch()
        let model = recordingSearch.model
        let chosenHit = Self.hit(elfIdentifier: "juniper")
        model.open()
        model.words = "porto"
        await model.waitForPendingSearch()

        await model.choose(chosenHit)
        #expect(recordingSearch.revealedHits == [chosenHit])
        #expect(!model.isOpen)
        #expect(model.choiceRefusalMessage == nil)
    }

    @Test func aHitWhoseElfCantBeSelectedNowSaysWhyAndStaysOpen() async {
        let recordingSearch = RecordingSearch()
        recordingSearch.revealRefusal = .workIsRunning
        let model = recordingSearch.model
        model.open()
        model.words = "porto"
        await model.waitForPendingSearch()

        await model.choose(Self.hit(elfIdentifier: "juniper"))
        #expect(model.isOpen)
        #expect(model.choiceRefusalMessage == SelectedElfStore.SelectionRefusal.workIsRunning.explanation)
        #expect(!(model.choiceRefusalMessage ?? "").isEmpty)
        // Typing again takes the message away.
        model.words = "porto hotel"
        #expect(model.choiceRefusalMessage == nil)
        model.close()
    }

    @Test func theAppSearchesEveryElfOnTheRosterNewestFirst() async throws {
        let streamLibrary = ElfStreamLibrary(streamsDirectoryURL: nil, savesChats: false)
        try await streamLibrary.perform(onStreamOf: "main") { store in
            try await store.append(StoredChatMessage(role: .user, text: "porto older", createdAt: Date(timeIntervalSince1970: 1_000)))
        }
        try await streamLibrary.perform(onStreamOf: "juniper") { store in
            try await store.append(StoredChatMessage(role: .user, text: "porto newer", createdAt: Date(timeIntervalSince1970: 2_000)))
        }
        try await streamLibrary.perform(onStreamOf: "gone") { store in
            try await store.append(StoredChatMessage(role: .user, text: "porto from an Elf that's gone", createdAt: Date(timeIntervalSince1970: 3_000)))
        }
        let foundHits = await StreamSearchModel.searchEveryElf(
            words: "porto",
            limit: 50,
            streamLibrary: streamLibrary,
            rosterElfIdentifiers: ["main", "juniper"]
        )
        #expect(foundHits.map(\.elfIdentifier) == ["juniper", "main"])
    }

    // MARK: - Dividers

    @Test func aDayDividerOpensEachDayAndASessionDividerEachNewSessionWithinADay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let firstSession = UUID()
        let secondSession = UUID()
        let morning = Date(timeIntervalSince1970: 1_800_000_000)
        let laterThatMorning = morning.addingTimeInterval(60)
        let afternoon = morning.addingTimeInterval(4 * 3600)
        let nextDay = morning.addingTimeInterval(26 * 3600)

        #expect(StreamDivider.divider(
            beforeMessageAt: morning, inSession: firstSession, previousMessageAt: nil, previousSession: nil, calendar: calendar
        ) == .day(morning))
        #expect(StreamDivider.divider(
            beforeMessageAt: laterThatMorning, inSession: firstSession, previousMessageAt: morning, previousSession: firstSession, calendar: calendar
        ) == nil)
        #expect(StreamDivider.divider(
            beforeMessageAt: afternoon, inSession: secondSession, previousMessageAt: laterThatMorning, previousSession: firstSession, calendar: calendar
        ) == .session(afternoon))
        #expect(StreamDivider.divider(
            beforeMessageAt: nextDay, inSession: secondSession, previousMessageAt: afternoon, previousSession: secondSession, calendar: calendar
        ) == .day(nextDay))
        // A message whose session isn't known yet (said just now) draws no session divider.
        #expect(StreamDivider.divider(
            beforeMessageAt: afternoon, inSession: nil, previousMessageAt: laterThatMorning, previousSession: firstSession, calendar: calendar
        ) == nil)
    }
}
