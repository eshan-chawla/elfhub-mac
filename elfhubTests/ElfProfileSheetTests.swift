//
//  ElfProfileSheetTests.swift
//  elfhubTests
//
//  An Elf's profile: its sections in their order (Background work keeping
//  every control of the old Work tab), what Clear history… offers and the
//  dates each choice clears before, a clear refused while a reply runs and
//  one that keeps newer messages, and each Elf's memory keeper for its own
//  Update memory now. In-memory streams and throwaway settings only.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfProfileSheetTests {

    @Test func theSectionsAreAllThereInTheirOrder() {
        #expect(ElfProfileSection.allCases == [
            .about, .modelAndVoice, .memory, .files, .skills, .schedules, .backgroundWork, .permissions, .changes,
            .historyExportAndDelete,
        ])
        let sectionTitles = ElfProfileSection.allCases.map(\.title)
        #expect(sectionTitles.allSatisfy { !$0.isEmpty })
        #expect(Set(sectionTitles).count == sectionTitles.count)
        #expect(sectionTitles.first == "About")
        #expect(sectionTitles.contains("Background work"))
    }

    @Test func clearHistoryOffersAllADayAWeekOrAMonth() throws {
        #expect(ElfHistoryClearChoice.allCases == [.everything, .olderThanADay, .olderThanAWeek, .olderThanAMonth])
        #expect(ElfHistoryClearChoice.allCases.map(\.title) == ["All of it", "Older than a day", "Older than a week", "Older than a month"])

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12)))
        #expect(ElfHistoryClearChoice.everything.cutoffDate(now: now, calendar: calendar) == nil)
        #expect(ElfHistoryClearChoice.olderThanADay.cutoffDate(now: now, calendar: calendar)
            == calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12)))
        #expect(ElfHistoryClearChoice.olderThanAWeek.cutoffDate(now: now, calendar: calendar)
            == calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 12)))
        #expect(ElfHistoryClearChoice.olderThanAMonth.cutoffDate(now: now, calendar: calendar)
            == calendar.date(from: DateComponents(year: 2026, month: 11, day: 21, hour: 12)))
    }

    @Test func clearingIsRefusedWhileAReplyRunsAndSaysWhy() async throws {
        let (textChatViewModel, cleanUp) = GuidedTourTests.makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        try await textChatViewModel.streamLibrary.perform(onStreamOf: "juniper") { store in
            try await store.append(StoredChatMessage(role: .user, text: "an old question", createdAt: Date(timeIntervalSinceNow: -30 * 86_400)))
        }
        textChatViewModel.typedTurnResponderForTests = GuidedTourTests.answerThatStreamsUntilStopped
        textChatViewModel.draft = "what's on my screen?"
        textChatViewModel.sendDraft()
        #expect(textChatViewModel.isAnyTurnUnderWay)

        let refusedOutcome = await ElfHistoryClearing.clear(.everything, ofElf: "juniper", in: textChatViewModel)
        #expect(refusedOutcome == .refusedWhileWorkRuns)
        #expect(!refusedOutcome.explanation.isEmpty)
        let keptMessages = try await textChatViewModel.streamLibrary.perform(onStreamOf: "juniper") { store in
            try await store.newestMessages(limit: 10)
        }
        #expect(keptMessages.count == 1)

        textChatViewModel.stopCurrentReply()
        await GuidedTourTests.waitUntilNotResponding(textChatViewModel)
    }

    @Test func clearingOlderThanAWeekKeepsTheNewerMessages() async throws {
        let (textChatViewModel, cleanUp) = GuidedTourTests.makeIsolatedTextChatViewModel()
        defer { cleanUp() }
        let now = Date()
        try await textChatViewModel.streamLibrary.perform(onStreamOf: "juniper") { store in
            try await store.append(StoredChatMessage(role: .user, text: "from last month", createdAt: now.addingTimeInterval(-30 * 86_400)))
            try await store.append(StoredChatMessage(role: .user, text: "from yesterday", createdAt: now.addingTimeInterval(-86_400)))
        }

        let clearOutcome = await ElfHistoryClearing.clear(.olderThanAWeek, ofElf: "juniper", in: textChatViewModel, now: now)
        #expect(clearOutcome == .cleared)
        let keptMessages = try await textChatViewModel.streamLibrary.perform(onStreamOf: "juniper") { store in
            try await store.newestMessages(limit: 10)
        }
        #expect(keptMessages.map(\.message.text) == ["from yesterday"])
    }

    /// A summary that can't be read leaves the editor off (nil), so a save can't replace what the user never saw; an
    /// empty stream reads as no summary yet, and a stored one as its text.
    @Test func aSummaryThatCantBeReadIsNotOfferedForEditing() async throws {
        let streamLibrary = ElfStreamLibrary(streamsDirectoryURL: nil, savesChats: false, now: { Date() })
        #expect(await ElfMemorySection.readSummaryText(elfIdentifier: "juniper", streamLibrary: streamLibrary) == "")
        try await streamLibrary.perform(onStreamOf: "juniper") { store in
            try await store.saveSummary(ElfStreamSummary(
                text: "- planning a trip to Porto",
                coversThroughSequence: 0,
                updatedAt: Date(),
                wasEditedByUser: false,
                isStale: false
            ))
        }
        #expect(await ElfMemorySection.readSummaryText(elfIdentifier: "juniper", streamLibrary: streamLibrary) == "- planning a trip to Porto")
        // A stream that can't be opened (here: a name that isn't a plain folder name).
        #expect(await ElfMemorySection.readSummaryText(elfIdentifier: "not/a/folder", streamLibrary: streamLibrary) == nil)
    }

    /// A save reports whether it worked: nothing to show when it did, a problem (the text stays in the editor) when not.
    @Test func aSummarySaveThatFailsSaysSo() async throws {
        let userDefaultsSuiteName = "elfhub-tests-profile-summary-\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: userDefaultsSuiteName))
        defer { UserDefaults().removePersistentDomain(forName: userDefaultsSuiteName) }
        let streamLibrary = ElfStreamLibrary(streamsDirectoryURL: nil, savesChats: false, now: { Date() })
        let elfStreamSummarizer = ElfStreamSummarizer(
            streamLibrary: streamLibrary,
            languageModelProviderForElf: { _ in nil },
            userDefaults: userDefaults,
            now: { Date() }
        )

        let savedProblem = await ElfMemorySection.saveEditedSummary(
            "  - booked the hotel  ",
            elfIdentifier: "juniper",
            elfStreamSummarizer: elfStreamSummarizer
        )
        #expect(savedProblem == nil)
        #expect(await ElfMemorySection.readSummaryText(elfIdentifier: "juniper", streamLibrary: streamLibrary) == "- booked the hotel")

        let failedProblem = await ElfMemorySection.saveEditedSummary(
            "- booked the hotel",
            elfIdentifier: "not/a/folder",
            elfStreamSummarizer: elfStreamSummarizer
        )
        #expect(failedProblem?.isEmpty == false)
    }

    @Test func theMainElfsProfileHasItsOwnMemoryKeeper() {
        let companionManager = CompanionManager.shared
        let mainElfsKeeper = companionManager.memoryKeeper(forElfWithIdentifier: ElfManager.mainElfIdentifier)
        #expect(mainElfsKeeper === companionManager.mainElfMemoryKeeper)
        // Other Elfs' keepers start with the app (never in the unit-test host), each its own.
        #expect(companionManager.memoryKeeper(forElfWithIdentifier: "nobody-here") == nil)
    }
}
