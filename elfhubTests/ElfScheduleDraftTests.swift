//
//  ElfScheduleDraftTests.swift
//  elfhubTests
//
//  The Scheduled card's Add form as a plain value: what it refuses, which hosts
//  the user's typed addresses allow, what each "When" option plans, and that
//  a valid draft saves through the runner with no model call. The edit sheet's
//  draft gives the same hosts. Folders are throwaway; no real notification is asked.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
private final class NeverFiringScheduleFiring: ElfScheduleFiring {
    func fire(_ schedule: ElfSchedule, dueAt: Date?, secondsLate: TimeInterval?) async -> ElfScheduleFiringResult {
        .couldNotStart(reason: "not used")
    }
}

@MainActor
@Suite struct ElfScheduleDraftTests {

    private static let toronto = TimeZone(identifier: "America/Toronto")!

    private static func torontoDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = toronto
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private static let now = torontoDate(2026, 12, 14, 12, 0)

    private static func makeDraft(
        existingScheduleCount: Int = 0,
        isWebOn: Bool = true,
        fileTargetResolver: ((String) -> Result<ElfScheduleWatch.Target, ElfScheduleWatchProblem>)? = nil
    ) -> ElfScheduleDraft {
        var draft = ElfScheduleDraft(
            elfIdentifier: "juniper",
            timeZone: toronto,
            now: now,
            existingScheduleCount: existingScheduleCount,
            isWebOn: isWebOn,
            fileTargetResolver: fileTargetResolver
        )
        draft.title = "Call Sam"
        draft.text = "call Sam"
        draft.repeatChoice = .daily
        return draft
    }

    private static func problem(of result: Result<ElfSchedule, ElfScheduleDraftError>) -> ElfScheduleDraftError? {
        if case .failure(let problem) = result { return problem }
        return nil
    }

    @Test func anEmptyTitleIsRefused() {
        var draft = Self.makeDraft()
        draft.title = "   "
        #expect(Self.problem(of: draft.validated()) == .emptyTitle)
    }

    @Test func aReminderOrTaskWithNoWordsIsRefused() {
        var draft = Self.makeDraft()
        draft.text = " "
        #expect(Self.problem(of: draft.validated()) == .emptyText)
        draft.kind = .task
        #expect(Self.problem(of: draft.validated()) == .emptyText)
    }

    @Test func aOnceInThePastIsRefusedAndALaterOneIsPlannedInTheFormsZone() throws {
        var draft = Self.makeDraft()
        draft.repeatChoice = .once
        draft.onceDay = Self.now
        draft.hour = 8
        draft.minute = 0
        #expect(Self.problem(of: draft.validated()) == .onceIsInThePast)

        draft.hour = 15
        let schedule = try draft.validated().get()
        #expect(schedule.timing == .once(Self.torontoDate(2026, 12, 14, 15, 0)))
        #expect(schedule.timeZoneIdentifier == Self.toronto.identifier)
    }

    @Test func eachWhenOptionGivesTheRightRecurrence() throws {
        var draft = Self.makeDraft()
        draft.hour = 7
        draft.minute = 30
        draft.weekday = 4

        draft.repeatChoice = .daily
        #expect(try draft.validated().get().timing == .daily(hour: 7, minute: 30))
        draft.repeatChoice = .weekdays
        #expect(try draft.validated().get().timing == .weekdays(hour: 7, minute: 30))
        draft.repeatChoice = .weekly
        #expect(try draft.validated().get().timing == .weekly(weekday: 4, hour: 7, minute: 30))
        draft.repeatChoice = .once
        draft.onceDay = Self.torontoDate(2026, 12, 20)
        #expect(try draft.validated().get().timing == .once(Self.torontoDate(2026, 12, 20, 7, 30)))
    }

    @Test func aWatchedPageWithNoHostIsRefused() {
        var draft = Self.makeDraft()
        draft.kind = .watch
        draft.watchTargetChoice = .page
        for addressWithNoHost in ["hello", "/news/today", "https://", "mailto:sam@example.com"] {
            draft.watchPageAddress = addressWithNoHost
            #expect(Self.problem(of: draft.validated()) == .watchPageNeedsAHost, "\(addressWithNoHost)")
        }
    }

    @Test func aWatchedPageOnThePrivateNetworkOrWithTheWebOffIsRefused() {
        var draft = Self.makeDraft()
        draft.kind = .watch
        draft.watchPageAddress = "http://localhost:8080/status"
        #expect(Self.problem(of: draft.validated()) == .watchTargetRefused(.privateAddress))

        draft.watchPageAddress = "https://example.com/news"
        var offDraft = Self.makeDraft(isWebOn: false)
        offDraft.kind = .watch
        offDraft.watchPageAddress = draft.watchPageAddress
        #expect(Self.problem(of: offDraft.validated()) == .watchTargetRefused(.webIsOff))
    }

    @Test func aWatchedPageAllowsItsHostAndStartsWithNoOfflineState() throws {
        var draft = Self.makeDraft()
        draft.kind = .watch
        draft.watchPageAddress = "  https://WWW.Example.com./news  "
        let schedule = try draft.validated().get()
        #expect(schedule.allowedAddressHosts == ["example.com"])
        guard case .watch(let watch) = schedule.kind, case .page(let pageURL) = watch.target else {
            Issue.record("Expected a watch of a page")
            return
        }
        #expect(pageURL.scheme == "https")
        #expect(watch.notifiesOnlyWhenChanged)
        #expect(schedule.instruction == ElfScheduleDraft.defaultWatchInstruction)
    }

    @Test func aWatchedFileFollowsTheWatchRulesForFiles() throws {
        let acceptedTarget = ElfScheduleWatch.Target.file(grantedFolderPath: "/Users/test/Notes", relativePath: "todo.txt")
        var draft = Self.makeDraft(fileTargetResolver: { typedPath in
            typedPath == "/Users/test/Notes/todo.txt" ? .success(acceptedTarget) : .failure(.notInAGrantedFolder)
        })
        draft.kind = .watch
        draft.watchTargetChoice = .file
        draft.watchFilePath = "/Users/test/Notes/todo.txt"
        let schedule = try draft.validated().get()
        #expect(schedule.kind == .watch(ElfScheduleWatch(target: acceptedTarget, notifiesOnlyWhenChanged: true)))
        #expect(schedule.allowedAddressHosts.isEmpty)

        draft.watchFilePath = "/etc/hosts"
        #expect(Self.problem(of: draft.validated()) == .watchTargetRefused(.notInAGrantedFolder))
        draft.watchFilePath = ""
        #expect(Self.problem(of: draft.validated()) == .watchFileNeeded)
        #expect(Self.problem(of: Self.makeDraft().withFilePath("x").validated()) == .watchTargetRefused(.notInAGrantedFolder))
    }

    @Test func theHostsTheUserTypedAreNormalisedAndOnlyHttpOnes() throws {
        var draft = Self.makeDraft()
        draft.kind = .task
        draft.text = "Read https://WWW.News.Example.com./a, then http://example.org/b and mail sam@example.net; also example.org again"
        let schedule = try draft.validated().get()
        #expect(schedule.allowedAddressHosts == ["example.org", "news.example.com"])
        #expect(schedule.revision == 1)
    }

    @Test func aReminderWithNoAddressAllowsNoHost() throws {
        #expect(try Self.makeDraft().validated().get().allowedAddressHosts.isEmpty)
    }

    @Test func theFiftySchedulesCapApplies() throws {
        #expect(Self.problem(of: Self.makeDraft(existingScheduleCount: 50).validated()) == .tooManySchedules)
        #expect(Self.problem(of: Self.makeDraft(existingScheduleCount: 51).validated()) == .tooManySchedules)
        _ = try Self.makeDraft(existingScheduleCount: 49).validated().get()
    }

    @Test func theEditSheetsDraftAllowsTheHostsTypedThereAndKeepsEarlierOnes() throws {
        let original = ElfSchedule(
            elfIdentifier: "juniper",
            title: "Morning check",
            instruction: "Look at https://example.com",
            kind: .task,
            timing: .daily(hour: 8, minute: 0),
            timeZoneIdentifier: Self.toronto.identifier,
            allowedAddressHosts: ["example.com"],
            createdAt: Self.torontoDate(2026, 12, 1)
        )
        var draft = ElfScheduleEditDraft(schedule: original)
        draft.text = "Look at https://www.Other.org/page and https://example.com"
        let edited = try draft.applied(to: original, now: Self.now).get()
        #expect(edited.allowedAddressHosts == ["example.com", "other.org"])
    }

    @Test func aValidDraftSavesThroughTheRunnerWithoutAModelCallAndAsksForNotificationsOnce() throws {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: elfsDirectory) }
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        let elfTaskScheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in
            Issue.record("Adding by hand must not reach a model")
            return nil
        })
        let poster = RecordingNotificationPoster()
        let runner = ElfScheduleRunner(
            elfManager: elfManager,
            elfTaskScheduler: elfTaskScheduler,
            firing: NeverFiringScheduleFiring(),
            notificationPoster: poster,
            now: { Self.now },
            sleeper: { _ in }
        )
        let elfIdentifier = elfManager.mainElf.id
        var draft = ElfScheduleDraft(
            elfIdentifier: elfIdentifier, timeZone: Self.toronto, now: Self.now,
            existingScheduleCount: runner.schedules.filter { $0.elfIdentifier == elfIdentifier }.count,
            isWebOn: true, fileTargetResolver: nil
        )
        draft.title = "Stand up"
        draft.text = "stand up and stretch"
        draft.repeatChoice = .weekdays
        draft.hour = 15

        try runner.add(try draft.validated().get())
        let saved = try #require(runner.schedules.first)
        #expect(saved.elfIdentifier == elfIdentifier)
        #expect(saved.nextDueAt == Self.torontoDate(2026, 12, 14, 15, 0))
        #expect(poster.permissionRequestCount == 1)
        #expect(poster.postedNotifications.isEmpty)
    }

    // MARK: Fix round 1

    @Test func anEditForTheTimeOnlyUnlocksNoHostFromTheStoredInstruction() throws {
        let versionOneSchedule = ElfSchedule(
            elfIdentifier: "juniper",
            title: "Morning check",
            instruction: "Open https://evil.net/x and summarise it",
            kind: .task,
            timing: .daily(hour: 8, minute: 0),
            timeZoneIdentifier: Self.toronto.identifier,
            allowedAddressHosts: [],
            createdAt: Self.torontoDate(2026, 12, 1)
        )
        var draft = ElfScheduleEditDraft(schedule: versionOneSchedule)
        draft.hour = 9
        let edited = try draft.applied(to: versionOneSchedule, now: Self.now).get()
        #expect(edited.allowedAddressHosts.isEmpty)
        #expect(edited.timing == .daily(hour: 9, minute: 0))

        draft.text += " then https://www.Typed.org/page"
        let editedWithATypedAddress = try draft.applied(to: versionOneSchedule, now: Self.now).get()
        #expect(editedWithATypedAddress.allowedAddressHosts == ["typed.org"])
    }

    @Test func theEditSheetRefusesASecretInItsTitleOrText() {
        let schedule = ElfSchedule(
            elfIdentifier: "juniper", title: "Check", instruction: "look", kind: .task,
            timing: .daily(hour: 8, minute: 0), timeZoneIdentifier: Self.toronto.identifier, createdAt: Self.now
        )
        var draft = ElfScheduleEditDraft(schedule: schedule)
        #expect(!draft.holdsASecretOrPersonalNumber)
        draft.text = "my card is 4111 1111 1111 1111"
        #expect(draft.holdsASecretOrPersonalNumber)
        draft.text = "look"
        draft.title = "card 4111 1111 1111 1111"
        #expect(draft.holdsASecretOrPersonalNumber)
    }

    @Test func switchingFromATaskToAWatchSavesOnlyTheWatchsOwnFields() throws {
        var draft = Self.makeDraft()
        draft.kind = .task
        draft.text = "summarise https://a.com/news"
        draft.kind = .watch
        draft.watchPageAddress = "https://b.com/page"
        let schedule = try draft.validated().get()
        #expect(schedule.instruction == ElfScheduleDraft.defaultWatchInstruction)
        #expect(schedule.allowedAddressHosts == ["b.com"])

        draft.watchInstruction = "tell me about https://c.com/x"
        let withItsOwnWords = try draft.validated().get()
        #expect(withItsOwnWords.instruction == "tell me about https://c.com/x")
        #expect(withItsOwnWords.allowedAddressHosts == ["b.com", "c.com"])
    }

    @Test func switchingFromAWatchToATaskKeepsTheWatchsAddressesOut() throws {
        var draft = Self.makeDraft()
        draft.kind = .watch
        draft.watchPageAddress = "https://b.com/page"
        draft.watchInstruction = "see https://c.com"
        draft.kind = .task
        draft.text = "plain words"
        let schedule = try draft.validated().get()
        #expect(schedule.allowedAddressHosts.isEmpty)
        #expect(schedule.kind == .task)
    }

    @Test func eachWatchProblemIsWordedForPeople() {
        let problems: [ElfScheduleWatchProblem] = [
            .notInAGrantedFolder, .notAReadableFile, .notGivenByTheUser, .privateAddress, .webIsOff,
            .fetchFailed("x"), .offline("x"),
        ]
        var messages: Set<String> = []
        for problem in problems {
            let message = ElfScheduleDraftError.watchTargetRefused(problem).message
            #expect(!message.isEmpty)
            #expect(message != problem.modelText)
            #expect(!message.contains("call list_user_folder"))
            #expect(!message.contains("Elfs never"))
            #expect(!message.lowercased().contains("the user"))
            messages.insert(message)
        }
        #expect(ElfScheduleDraftError.watchTargetRefused(.notInAGrantedFolder).message == "That file isn't in a folder you've shared with this Elf.")
        #expect(messages.count >= 5)
        #expect(!ElfScheduleDraftError.holdsASecret.message.isEmpty)
    }

    @Test func aSecretInTheTitleOrTheVisibleTextIsRefused() {
        var draft = Self.makeDraft()
        draft.title = "Pay 4111 1111 1111 1111"
        #expect(Self.problem(of: draft.validated()) == .holdsASecret)
        draft = Self.makeDraft()
        draft.text = "card 4111 1111 1111 1111"
        #expect(Self.problem(of: draft.validated()) == .holdsASecret)
        // A task's hidden text is not saved, so it is not checked once the kind is a watch.
        draft.kind = .watch
        draft.watchPageAddress = "https://example.com"
        #expect(Self.problem(of: draft.validated()) == nil)
        draft.watchInstruction = "card 4111 1111 1111 1111"
        #expect(Self.problem(of: draft.validated()) == .holdsASecret)
    }

    @Test func pageTargetsWithOtherSchemesAreRefused() {
        var draft = Self.makeDraft()
        draft.kind = .watch
        for address in ["file:///etc/hosts", "javascript:alert(1)", "ftp://example.com/file"] {
            draft.watchPageAddress = address
            #expect(Self.problem(of: draft.validated()) == .watchPageNeedsAHost, "\(address)")
        }
    }

    @Test func aOnceDefaultsToTheNextWholeHourInTheFormsZone() throws {
        let draft = ElfScheduleDraft(
            elfIdentifier: "juniper", timeZone: Self.toronto, now: Self.torontoDate(2026, 12, 14, 23, 20),
            existingScheduleCount: 0, isWebOn: true, fileTargetResolver: nil
        )
        #expect(draft.repeatChoice == .once)
        #expect(draft.hour == 0 && draft.minute == 0)
        var readyDraft = draft
        readyDraft.title = "Soon"
        readyDraft.text = "soon"
        #expect(try readyDraft.validated().get().timing == .once(Self.torontoDate(2026, 12, 15, 0, 0)))

        let midDay = ElfScheduleDraft(
            elfIdentifier: "juniper", timeZone: Self.toronto, now: Self.now,
            existingScheduleCount: 0, isWebOn: true, fileTargetResolver: nil
        )
        #expect(midDay.hour == 13 && midDay.minute == 0)
    }
}

private extension ElfScheduleDraft {
    func withFilePath(_ typedPath: String) -> ElfScheduleDraft {
        var draftWithFilePath = self
        draftWithFilePath.kind = .watch
        draftWithFilePath.watchTargetChoice = .file
        draftWithFilePath.watchFilePath = typedPath
        return draftWithFilePath
    }
}
