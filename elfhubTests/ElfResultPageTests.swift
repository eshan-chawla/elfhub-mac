//
//  ElfResultPageTests.swift
//  elfhubTests
//
//  A task session's result page: sections of Markdown with reply cards,
//  edited one section at a time (add, replace, remove, tick an item) by the
//  worker's update_result_page, each earlier version kept in the page's own
//  history (never the Elf's change log) for the page's "Undo last change",
//  kept in the task's own data beside its record, deleted with
//  the task and never exported. Two sessions of one Elf each keep their own
//  page. A parked question shows on the page; the page's view model follows
//  change events. Throwaway folders only.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfResultPageTests {

    // MARK: Helpers

    @MainActor private struct IsolatedChatStorage {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-result-page-tests-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "elfhub-result-page-tests-\(UUID().uuidString)"

        var userDefaults: UserDefaults { UserDefaults(suiteName: userDefaultsSuiteName)! }

        func makeStore() -> ChatConversationStore {
            ChatConversationStore(storageDirectoryURL: storageDirectoryURL, userDefaults: userDefaults)
        }

        func removeEverything() {
            try? FileManager.default.removeItem(at: storageDirectoryURL)
            userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        }
    }

    private func makeHome() throws -> (home: ElfHome, cleanUp: () -> Void) {
        let homeDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elf-page-\(UUID().uuidString)", isDirectory: true)
        let home = ElfHome(directory: homeDirectory)
        try home.createIfNeeded()
        return (home, { try? FileManager.default.removeItem(at: homeDirectory) })
    }

    /// A page belongs to a task that exists: its record is saved first.
    private func saveTaskRecord(home: ElfHome, taskIdentifier: UUID) throws {
        try ElfTaskStore(home: home).save(ElfTask(id: taskIdentifier, elfIdentifier: "main", instruction: "research hotels in Porto"))
    }

    private func makeSessionContext(home: ElfHome, taskIdentifier: UUID, influencedBy: Set<ElfChangeLogEntry.Influence> = []) -> ElfToolContext {
        try? saveTaskRecord(home: home, taskIdentifier: taskIdentifier)
        return ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .task(taskIdentifier: taskIdentifier),
            userUtterance: "research hotels in Porto",
            influencedBy: influencedBy,
            turnEffectLedger: ElfTurnEffectLedger()
        )
    }

    private func runPageTool(_ arguments: [String: Any], in toolContext: ElfToolContext) async throws -> ElfToolOutcome {
        let argumentsJSON = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
        return try await UpdateResultPageTool().run(argumentsJSON: argumentsJSON, context: toolContext)
    }

    private static let planMarkdown = """
    ## Plan
    What I'm doing, step by step.
    ```elfhub-plan
    {"title": "Hotels", "steps": [{"id": "find", "text": "Find hotels", "status": "doing"}, {"id": "compare", "text": "Compare prices", "status": "todo"}]}
    ```
    Then the answer.
    ```elfhub-checklist
    {"items": [{"id": "pack", "text": "Pack", "done": false}, {"id": "book", "text": "Book", "done": false}]}
    ```
    Last line.
    """

    // MARK: The file

    @Test func sectionsAndTheirMarksRoundTripThroughTheFile() {
        let page = ElfResultPage(sections: [
            ElfResultPageSection(identifier: "plan", markdown: Self.planMarkdown, influencedBy: []),
            ElfResultPageSection(identifier: "findings", markdown: "## Findings\nThree hotels.", influencedBy: [.web, .file]),
        ])
        let fileText = page.fileText
        #expect(ElfResultPage(fileText: fileText) == page)
        #expect(ElfResultPage(fileText: ElfResultPage(fileText: fileText).fileText).fileText == fileText)
        #expect(fileText.contains("<!-- elfhub-section: findings read: file, web -->"))
    }

    @Test func anEmptyOrMissingFileIsAnEmptyPage() {
        #expect(ElfResultPage(fileText: "").sections.isEmpty)
        #expect(ElfResultPage(fileText: "\n\n").sections.isEmpty)
    }

    // MARK: Section edits

    @Test func addReplaceAndRemoveLeaveTheOtherSectionsAsTheyWere() throws {
        var page = ElfResultPage(sections: [])
        page = try ElfResultPageEditor.applying(.add(sectionIdentifier: "plan", markdown: Self.planMarkdown), to: page, influencedBy: [])
        page = try ElfResultPageEditor.applying(.add(sectionIdentifier: "findings", markdown: "## Findings\nnone yet"), to: page, influencedBy: [.web])
        page = try ElfResultPageEditor.applying(.add(sectionIdentifier: "sources", markdown: "## Sources\nlater"), to: page, influencedBy: [])
        let planBefore = try #require(page.section(withIdentifier: "plan"))
        let sourcesBefore = try #require(page.section(withIdentifier: "sources"))

        page = try ElfResultPageEditor.applying(.replace(sectionIdentifier: "findings", markdown: "## Findings\nThree hotels."), to: page, influencedBy: [.web])
        #expect(page.sections.map(\.identifier) == ["plan", "findings", "sources"])
        #expect(page.section(withIdentifier: "plan") == planBefore)
        #expect(page.section(withIdentifier: "sources") == sourcesBefore)
        #expect(page.section(withIdentifier: "findings")?.markdown == "## Findings\nThree hotels.")
        #expect(page.section(withIdentifier: "findings")?.influencedBy == [.web])
        // The plan's text is in the file exactly as written.
        #expect(page.fileText.contains(Self.planMarkdown))

        page = try ElfResultPageEditor.applying(.remove(sectionIdentifier: "findings"), to: page, influencedBy: [])
        #expect(page.sections.map(\.identifier) == ["plan", "sources"])
        #expect(page.section(withIdentifier: "plan") == planBefore)
    }

    @Test func editsOnTheWrongSectionAreRefusedWithAReason() throws {
        let page = try ElfResultPageEditor.applying(.add(sectionIdentifier: "plan", markdown: "a plan"), to: ElfResultPage(sections: []), influencedBy: [])
        #expect(throws: ElfResultPageEditError.sectionAlreadyThere("plan")) {
            try ElfResultPageEditor.applying(.add(sectionIdentifier: "plan", markdown: "again"), to: page, influencedBy: [])
        }
        #expect(throws: ElfResultPageEditError.noSuchSection("notes", existing: ["plan"])) {
            try ElfResultPageEditor.applying(.replace(sectionIdentifier: "notes", markdown: "x"), to: page, influencedBy: [])
        }
        #expect(throws: ElfResultPageEditError.noSuchSection("notes", existing: ["plan"])) {
            try ElfResultPageEditor.applying(.remove(sectionIdentifier: "notes"), to: page, influencedBy: [])
        }
        #expect(throws: ElfResultPageEditError.invalidSectionIdentifier("My Plan")) {
            try ElfResultPageEditor.applying(.add(sectionIdentifier: "My Plan", markdown: "x"), to: page, influencedBy: [])
        }
        #expect(throws: ElfResultPageEditError.emptyMarkdown) {
            try ElfResultPageEditor.applying(.add(sectionIdentifier: "notes", markdown: "  \n "), to: page, influencedBy: [])
        }
    }

    @Test func aSectionCantCarryASectionMarkerOrAQuestionCard() throws {
        let page = ElfResultPage(sections: [])
        #expect(throws: ElfResultPageEditError.markdownHoldsASectionMarker) {
            try ElfResultPageEditor.applying(
                .add(sectionIdentifier: "notes", markdown: "text\n<!-- elfhub-section: plan -->\nmore"), to: page, influencedBy: []
            )
        }
        #expect(throws: ElfResultPageEditError.questionCardOnThePage) {
            try ElfResultPageEditor.applying(
                .add(sectionIdentifier: "ask", markdown: "```elfhub-question\n{\"question\": \"which area?\"}\n```"), to: page, influencedBy: []
            )
        }
        // A question fence inside ordinary code is only code.
        let codePage = try ElfResultPageEditor.applying(
            .add(sectionIdentifier: "howto", markdown: "```\n```elfhub-question\n```"), to: page, influencedBy: []
        )
        #expect(codePage.sections.count == 1)
    }

    // MARK: Ticking through the card writer

    @Test func tickingAPlanStepRewritesOnlyThatCardThroughTheWriter() throws {
        let page = ElfResultPage(sections: [ElfResultPageSection(identifier: "plan", markdown: Self.planMarkdown, influencedBy: [])])
        let tickedPage = try ElfResultPageEditor.applying(
            .tick(sectionIdentifier: "plan", itemIdentifier: "find", status: .done), to: page, influencedBy: []
        )
        let tickedMarkdown = try #require(tickedPage.section(withIdentifier: "plan")?.markdown)
        let expectedPlan = ReplyCard.plan(ReplyCardPlan(title: "Hotels", steps: [
            ReplyCardPlanStep(id: "find", text: "Find hotels", status: .done),
            ReplyCardPlanStep(id: "compare", text: "Compare prices", status: .todo),
        ]))
        let originalLines = Self.planMarkdown.components(separatedBy: "\n")
        let tickedLines = tickedMarkdown.components(separatedBy: "\n")
        // The card's three lines became the writer's three lines; every other line is untouched.
        #expect(tickedLines.count == originalLines.count)
        #expect(tickedLines[2...4].joined(separator: "\n") == (try ReplyCardWriter.fencedMarkdown(for: expectedPlan)))
        #expect(Array(tickedLines[0...1]) == Array(originalLines[0...1]))
        #expect(Array(tickedLines[5...]) == Array(originalLines[5...]))
        // And it parses back as the ticked card.
        let tickedCards = ReplyCardParser.segments(fromReplyMarkdown: tickedMarkdown).compactMap { segment -> ReplyCard? in
            if case let .card(replyCard) = segment { return replyCard }
            return nil
        }
        #expect(tickedCards.first == expectedPlan)
    }

    @Test func tickingAChecklistItemLeavesThePlanAlone() throws {
        let page = ElfResultPage(sections: [ElfResultPageSection(identifier: "plan", markdown: Self.planMarkdown, influencedBy: [])])
        let tickedPage = try ElfResultPageEditor.applying(
            .tick(sectionIdentifier: "plan", itemIdentifier: "book", status: .done), to: page, influencedBy: []
        )
        let tickedLines = try #require(tickedPage.section(withIdentifier: "plan")?.markdown).components(separatedBy: "\n")
        let originalLines = Self.planMarkdown.components(separatedBy: "\n")
        let expectedChecklist = ReplyCard.checklist(ReplyCardChecklist(title: nil, items: [
            ReplyCardChecklistItem(id: "pack", text: "Pack", isDone: false),
            ReplyCardChecklistItem(id: "book", text: "Book", isDone: true),
        ]))
        #expect(tickedLines[6...8].joined(separator: "\n") == (try ReplyCardWriter.fencedMarkdown(for: expectedChecklist)))
        #expect(Array(tickedLines[0...5]) == Array(originalLines[0...5]))
        #expect(tickedLines[9] == originalLines[9])
    }

    @Test func aTickNeedsOneItemWithThatIdentifier() throws {
        let page = ElfResultPage(sections: [ElfResultPageSection(identifier: "plan", markdown: Self.planMarkdown, influencedBy: [])])
        #expect(throws: ElfResultPageEditError.noSuchItem("ship", sectionIdentifier: "plan", existing: ["find", "compare", "pack", "book"])) {
            try ElfResultPageEditor.applying(.tick(sectionIdentifier: "plan", itemIdentifier: "ship", status: .done), to: page, influencedBy: [])
        }
        let twoCardsWithTheSameIdentifier = ElfResultPage(sections: [ElfResultPageSection(
            identifier: "lists",
            markdown: "```elfhub-checklist\n{\"items\": [{\"id\": \"a\", \"text\": \"one\"}]}\n```\n```elfhub-plan\n{\"steps\": [{\"id\": \"a\", \"text\": \"two\"}]}\n```",
            influencedBy: []
        )])
        #expect(throws: ElfResultPageEditError.itemInSeveralCards("a")) {
            try ElfResultPageEditor.applying(.tick(sectionIdentifier: "lists", itemIdentifier: "a", status: .done), to: twoCardsWithTheSameIdentifier, influencedBy: [])
        }
        // A card inside ordinary code is not a card, so its items can't be ticked.
        let cardInCode = ElfResultPage(sections: [ElfResultPageSection(
            identifier: "code",
            markdown: "```\n```elfhub-checklist\n{\"items\": [{\"id\": \"x\", \"text\": \"one\"}]}\n```",
            influencedBy: []
        )])
        #expect(throws: ElfResultPageEditError.noSuchItem("x", sectionIdentifier: "code", existing: [])) {
            try ElfResultPageEditor.applying(.tick(sectionIdentifier: "code", itemIdentifier: "x", status: .done), to: cardInCode, influencedBy: [])
        }
    }

    // MARK: Review nits

    @Test func aChecklistItemIsOnlyDoneOrTodo() throws {
        let page = ElfResultPage(sections: [ElfResultPageSection(identifier: "plan", markdown: Self.planMarkdown, influencedBy: [])])
        #expect(throws: ElfResultPageEditError.checklistItemIsDoneOrTodo("book")) {
            try ElfResultPageEditor.applying(.tick(sectionIdentifier: "plan", itemIdentifier: "book", status: .doing), to: page, influencedBy: [])
        }
        // A plan step may be doing.
        _ = try ElfResultPageEditor.applying(.tick(sectionIdentifier: "plan", itemIdentifier: "find", status: .doing), to: page, influencedBy: [])
    }

    @Test func aMarkerWithAReadMarkThisBuildDoesntKnowStillStartsASection() {
        let fileText = "<!-- elfhub-section: findings read: web, mac_data-2 -->\nthree hotels\n"
        let page = ElfResultPage(fileText: fileText)
        #expect(page.sections.map(\.identifier) == ["findings"])
        #expect(page.section(withIdentifier: "findings")?.markdown == "three hotels")
        #expect(page.section(withIdentifier: "findings")?.influencedBy == [.web, .file])
    }

    @Test func reservedSectionIdentifiersAreRefusedAndDuplicatesStillDrawOncEach() throws {
        #expect(throws: ElfResultPageEditError.invalidSectionIdentifier("untitled-0")) {
            try ElfResultPageEditor.applying(.add(sectionIdentifier: "untitled-0", markdown: "x"), to: ElfResultPage(sections: []), influencedBy: [])
        }
        // A file edited by hand can still hold two sections of one name, or a reserved one: each gets its own id to draw by.
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let taskIdentifier = UUID()
        try saveTaskRecord(home: home, taskIdentifier: taskIdentifier)
        let handEditedText = "before any marker\n<!-- elfhub-section: untitled-0 -->\na\n<!-- elfhub-section: plan -->\nb\n<!-- elfhub-section: plan -->\nc\n"
        try Data(handEditedText.utf8).write(to: home.resultPageURL(taskIdentifier: taskIdentifier))
        let pageViewModel = ElfResultPageViewModel(home: home, taskIdentifier: taskIdentifier)
        let drawnIdentifiers = pageViewModel.sectionSegments.map(\.id)
        #expect(drawnIdentifiers.count == 4)
        #expect(Set(drawnIdentifiers).count == 4)
    }

    @Test func aTickKeepsTheSectionWithinItsCharacterLimit() throws {
        let plan = ReplyCard.plan(ReplyCardPlan(title: nil, steps: [ReplyCardPlanStep(id: "find", text: "Find", status: .todo)]))
        let writtenPlan = try ReplyCardWriter.fencedMarkdown(for: plan)
        let padding = String(repeating: "a", count: ElfResultPageLimits.maximumSectionCharacters - writtenPlan.count - 1)
        let fullSection = writtenPlan + "\n" + padding
        #expect(fullSection.count == ElfResultPageLimits.maximumSectionCharacters)
        let page = ElfResultPage(sections: [ElfResultPageSection(identifier: "plan", markdown: fullSection, influencedBy: [])])
        // "todo" → "doing" is one character longer: over the limit, refused.
        #expect(throws: ElfResultPageEditError.sectionTooLong) {
            try ElfResultPageEditor.applying(.tick(sectionIdentifier: "plan", itemIdentifier: "find", status: .doing), to: page, influencedBy: [])
        }
    }

    @Test func eachRunIsToldItsSectionsAndTheirItemIds() {
        let page = ElfResultPage(sections: [
            ElfResultPageSection(identifier: "plan", markdown: Self.planMarkdown, influencedBy: []),
            ElfResultPageSection(identifier: "findings", markdown: "three hotels", influencedBy: []),
        ])
        let pageNote = ElfTaskScheduler.resultPageNote(for: page)
        #expect(pageNote.contains("plan (items: find, compare, pack, book)"))
        #expect(pageNote.contains("findings"))
        #expect(!pageNote.contains("findings (items"))
    }

    // MARK: Limits

    @Test func pagesHaveStatedLimitsAndNothingIsCut() throws {
        #expect(ElfResultPageLimits.maximumSections == 30)
        #expect(ElfResultPageLimits.maximumSectionCharacters == 40_000)
        #expect(ElfResultPageLimits.maximumPageBytes == 256_000)
        var page = ElfResultPage(sections: [])
        for sectionNumber in 1...ElfResultPageLimits.maximumSections {
            page = try ElfResultPageEditor.applying(.add(sectionIdentifier: "s\(sectionNumber)", markdown: "section \(sectionNumber)"), to: page, influencedBy: [])
        }
        #expect(throws: ElfResultPageEditError.tooManySections) {
            try ElfResultPageEditor.applying(.add(sectionIdentifier: "one-more", markdown: "x"), to: page, influencedBy: [])
        }
        let overlongMarkdown = String(repeating: "a", count: ElfResultPageLimits.maximumSectionCharacters + 1)
        #expect(throws: ElfResultPageEditError.sectionTooLong) {
            try ElfResultPageEditor.applying(.replace(sectionIdentifier: "s1", markdown: overlongMarkdown), to: page, influencedBy: [])
        }
        // Each section within its own limit, the whole page over its bytes: refused, the page as it was.
        var largePage = ElfResultPage(sections: [])
        let largeMarkdown = String(repeating: "é", count: 30_000)
        for sectionNumber in 1...4 {
            largePage = try ElfResultPageEditor.applying(.add(sectionIdentifier: "big\(sectionNumber)", markdown: largeMarkdown), to: largePage, influencedBy: [])
        }
        #expect(throws: ElfResultPageEditError.pageTooLarge) {
            try ElfResultPageEditor.applying(.add(sectionIdentifier: "big5", markdown: largeMarkdown), to: largePage, influencedBy: [])
        }
    }

    // MARK: The tool, the page's own history and undo

    @Test func theToolWritesTheSessionsPageOutsideTheChangeLogAndUndoOnThePagePutsItBack() async throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let taskIdentifier = UUID()
        let sessionContext = makeSessionContext(home: home, taskIdentifier: taskIdentifier)

        let addOutcome = try await runPageTool(["action": "add", "section": "plan", "markdown": Self.planMarkdown], in: sessionContext)
        #expect(!addOutcome.isFailure)
        #expect(addOutcome.fileChanges.isEmpty)
        let tickOutcome = try await runPageTool(["action": "tick", "section": "plan", "item": "find"], in: sessionContext)
        #expect(!tickOutcome.isFailure, "\(tickOutcome.resultText)")

        let pageAfterTick = try #require(home.readResultPage(taskIdentifier: taskIdentifier))
        #expect(pageAfterTick.section(withIdentifier: "plan")?.markdown.contains("\"status\":\"done\"") == true)

        // The Elf's change log (and so the hub's Changes list) never hears of the page.
        #expect(ElfChangeLog(home: home).entries().isEmpty)
        let pagePath = ElfHome.resultPagePath(taskIdentifier: taskIdentifier)
        let pageHistory = ElfResultPageHistory(home: home, pagePath: pagePath)
        #expect(pageHistory.versionCount() == 2)
        // The page and its history are in the task's own data, beside its record, where Elf tools can't reach.
        #expect(pagePath.hasPrefix(".elfhub/tasks/"))
        #expect(throws: (any Error).self) { try home.resolvedURLForElfTool(pagePath, access: .read) }
        #expect(ElfHome.resultPageHistoryPath(forPagePath: pagePath).hasPrefix(".elfhub/tasks/"))

        let pageWriter = ElfResultPageWriter(home: home)
        #expect(try pageWriter.undoLastChange(pagePath: pagePath))
        #expect(home.readResultPage(taskIdentifier: taskIdentifier)?.section(withIdentifier: "plan")?.markdown == Self.planMarkdown)
        #expect(try pageWriter.undoLastChange(pagePath: pagePath))
        #expect(home.readResultPage(taskIdentifier: taskIdentifier) == nil)
        // Nothing older to go back to.
        #expect(try !pageWriter.undoLastChange(pagePath: pagePath))
        #expect(ElfChangeLog(home: home).entries().isEmpty)
    }

    @Test func aHundredTicksLeaveTheChangeLogUntouchedAndKeepTwentyVersions() async throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let taskIdentifier = UUID()
        let sessionContext = makeSessionContext(home: home, taskIdentifier: taskIdentifier)
        // A file the Elf changed earlier: its entry must stay the only one.
        try ElfChangeLog(home: home).recordWrite(path: "files/notes.md", newText: "notes", origin: .hub, influencedBy: [])
        _ = try await runPageTool(["action": "add", "section": "plan", "markdown": Self.planMarkdown], in: sessionContext)
        for tickNumber in 1...100 {
            let tickOutcome = try await runPageTool(
                ["action": "tick", "section": "plan", "item": "find", "status": tickNumber.isMultiple(of: 2) ? "done" : "doing"],
                in: sessionContext
            )
            #expect(!tickOutcome.isFailure)
        }
        #expect(ElfChangeLog(home: home).entries().map(\.path) == ["files/notes.md"])
        let pageHistory = ElfResultPageHistory(home: home, pagePath: ElfHome.resultPagePath(taskIdentifier: taskIdentifier))
        #expect(ElfResultPageHistory.maximumVersions == 20)
        #expect(pageHistory.versionCount() == 20)
    }

    @Test func anEditThatLeavesThePageAsItWasKeepsNoVersion() throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let taskIdentifier = UUID()
        try saveTaskRecord(home: home, taskIdentifier: taskIdentifier)
        let pagePath = ElfHome.resultPagePath(taskIdentifier: taskIdentifier)
        let pageWriter = ElfResultPageWriter(home: home)
        try pageWriter.apply(.add(sectionIdentifier: "prices", markdown: "120"), pagePath: pagePath, influencedBy: [])
        // The same words again: the page doesn't change, so Undo has nothing new to step back over.
        try pageWriter.apply(.replace(sectionIdentifier: "prices", markdown: "120"), pagePath: pagePath, influencedBy: [])
        let pageHistory = ElfResultPageHistory(home: home, pagePath: pagePath)
        #expect(pageHistory.versionCount() == 1)
        #expect(try pageWriter.undoLastChange(pagePath: pagePath))
        #expect(home.readResultPage(atPath: pagePath) == nil)
    }

    @Test func aPagesHistoryIsCappedInBytesTooOldestFirst() throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        #expect(ElfResultPageHistory.maximumBytes == 2 * 1024 * 1024)
        let taskIdentifier = UUID()
        try saveTaskRecord(home: home, taskIdentifier: taskIdentifier)
        let pagePath = ElfHome.resultPagePath(taskIdentifier: taskIdentifier)
        let pageWriter = ElfResultPageWriter(home: home)
        // Each version about 230 KB: only the newest ones that fit in 2 MB stay.
        let largeMarkdown = String(repeating: "a", count: 38_000)
        try pageWriter.apply(.add(sectionIdentifier: "s0", markdown: largeMarkdown), pagePath: pagePath, influencedBy: [])
        for sectionNumber in 1...5 {
            try pageWriter.apply(.add(sectionIdentifier: "s\(sectionNumber)", markdown: largeMarkdown), pagePath: pagePath, influencedBy: [])
        }
        for versionNumber in 1...12 {
            try pageWriter.apply(.replace(sectionIdentifier: "s0", markdown: largeMarkdown + "\(versionNumber)"), pagePath: pagePath, influencedBy: [])
        }
        let pageHistory = ElfResultPageHistory(home: home, pagePath: pagePath)
        #expect(pageHistory.storedByteCount() <= ElfResultPageHistory.maximumBytes)
        #expect(pageHistory.versionCount() < 18)
        // The newest version kept is the page just before the last change.
        #expect(pageHistory.versionTexts().last?.contains(largeMarkdown + "11") == true)
    }

    @Test func theToolKeepsTheSessionsMarksOnWhatItWrote() async throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let taskIdentifier = UUID()
        let sessionContext = makeSessionContext(home: home, taskIdentifier: taskIdentifier, influencedBy: [.web])
        _ = try await runPageTool(["action": "add", "section": "findings", "markdown": "## Findings\nthree hotels"], in: sessionContext)
        #expect(home.readResultPage(taskIdentifier: taskIdentifier)?.section(withIdentifier: "findings")?.influencedBy == [.web])
    }

    @Test func onlyABackgroundSessionHasAPageAndItCantNameAnother() async throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let foregroundContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "hi",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        let refusal = try await runPageTool(["action": "add", "section": "plan", "markdown": "x"], in: foregroundContext)
        #expect(refusal.isFailure)
        #expect(UpdateResultPageTool().isAvailable(for: .backgroundWorker(taskInstruction: "x"), configuration: ElfConfiguration()))
        #expect(!UpdateResultPageTool().isAvailable(for: .mainForeground, configuration: ElfConfiguration()))
        // The tool takes no task or path: its schema has none.
        let schemaProperties = try #require(UpdateResultPageTool().definition.inputSchema["properties"] as? [String: Any])
        #expect(Set(schemaProperties.keys) == ["action", "section", "markdown", "item", "status"])
    }

    // MARK: Review focus 5

    @Test func twoSessionsOfOneElfEachKeepTheirOwnPageAndNeitherOverwritesTheOther() async throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let flightsTaskIdentifier = UUID()
        let hotelsTaskIdentifier = UUID()
        let flightsContext = makeSessionContext(home: home, taskIdentifier: flightsTaskIdentifier)
        let hotelsContext = makeSessionContext(home: home, taskIdentifier: hotelsTaskIdentifier)
        // Interleaved, with the same section names.
        _ = try await runPageTool(["action": "add", "section": "findings", "markdown": "flights: two"], in: flightsContext)
        _ = try await runPageTool(["action": "add", "section": "findings", "markdown": "hotels: three"], in: hotelsContext)
        _ = try await runPageTool(["action": "replace", "section": "findings", "markdown": "flights: four"], in: flightsContext)
        _ = try await runPageTool(["action": "add", "section": "sources", "markdown": "hotel sites"], in: hotelsContext)
        #expect(home.readResultPage(taskIdentifier: flightsTaskIdentifier)?.sections.map(\.markdown) == ["flights: four"])
        #expect(home.readResultPage(taskIdentifier: hotelsTaskIdentifier)?.sections.map(\.markdown) == ["hotels: three", "hotel sites"])

        // A file both sessions write: the one that hasn't seen the latest content is refused (read before replace).
        let sharedFileURL = home.filesDirectory.appendingPathComponent("trip.md")
        try Data("the old trip".utf8).write(to: sharedFileURL)
        let registry = ElfToolRegistry.standard()
        let readTool = try #require(registry.tool(named: "read_file"))
        let writeTool = try #require(registry.tool(named: "write_file"))
        _ = try await readTool.run(argumentsJSON: #"{"path":"files/trip.md"}"#, context: flightsContext)
        _ = try await readTool.run(argumentsJSON: #"{"path":"files/trip.md"}"#, context: hotelsContext)
        flightsContext.turnEffectLedger.promotePendingReads()
        hotelsContext.turnEffectLedger.promotePendingReads()
        let flightsWrite = try await writeTool.run(argumentsJSON: #"{"path":"files/trip.md","content":"trip with flights"}"#, context: flightsContext)
        #expect(!flightsWrite.isFailure)
        let staleHotelsWrite = try await writeTool.run(argumentsJSON: #"{"path":"files/trip.md","content":"trip with hotels"}"#, context: hotelsContext)
        #expect(staleHotelsWrite.isFailure)
        #expect(try String(contentsOf: sharedFileURL, encoding: .utf8) == "trip with flights")
    }

    // MARK: Retention and export

    @Test func thePageGoesWithItsTaskAndIsNeverExported() async throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let taskIdentifier = UUID()
        _ = try await runPageTool(["action": "add", "section": "plan", "markdown": "the plan"], in: makeSessionContext(home: home, taskIdentifier: taskIdentifier))
        #expect(home.readResultPage(taskIdentifier: taskIdentifier) != nil)

        let packageFiles = try ElfExporter.packageFiles(home: home, configuration: home.readConfiguration(), options: .init(), chats: [])
        #expect(!packageFiles.contains { $0.path.contains("page") || $0.path.contains(".elfhub") })
        #expect(!packageFiles.contains { String(decoding: $0.data, as: UTF8.self).contains("the plan") })

        ElfTaskStore(home: home).delete(taskIdentifier: taskIdentifier)
        #expect(home.readResultPage(taskIdentifier: taskIdentifier) == nil)
    }

    @Test func aDeletedTasksPageAndHistoryAreGoneAndNothingWritesThemBack() async throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let taskIdentifier = UUID()
        let sessionContext = makeSessionContext(home: home, taskIdentifier: taskIdentifier)
        _ = try await runPageTool(["action": "add", "section": "plan", "markdown": "the plan"], in: sessionContext)
        _ = try await runPageTool(["action": "replace", "section": "plan", "markdown": "the plan, changed"], in: sessionContext)
        let pagePath = ElfHome.resultPagePath(taskIdentifier: taskIdentifier)
        let historyURL = home.directory.appendingPathComponent(ElfHome.resultPageHistoryPath(forPagePath: pagePath))
        #expect(FileManager.default.fileExists(atPath: historyURL.path))

        ElfTaskStore(home: home).delete(taskIdentifier: taskIdentifier)
        #expect(home.readResultPage(atPath: pagePath) == nil)
        #expect(!FileManager.default.fileExists(atPath: historyURL.path))

        // A late edit from the session finds no task: refused, no orphan page or history written.
        let lateEdit = try await runPageTool(["action": "add", "section": "late", "markdown": "too late"], in: sessionContext)
        #expect(lateEdit.isFailure)
        #expect(home.readResultPage(atPath: pagePath) == nil)
        #expect(!FileManager.default.fileExists(atPath: historyURL.path))
        // Nothing to undo back into place.
        #expect(try !ElfResultPageWriter(home: home).undoLastChange(pagePath: pagePath))
        #expect(home.readResultPage(atPath: pagePath) == nil)
    }

    // MARK: The live view

    @Test func thePagesViewModelFollowsChangeEventsIncludingUndo() throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let taskIdentifier = UUID()
        try saveTaskRecord(home: home, taskIdentifier: taskIdentifier)
        let pageViewModel = ElfResultPageViewModel(home: home, taskIdentifier: taskIdentifier)
        #expect(pageViewModel.page.sections.isEmpty)

        let pageWriter = ElfResultPageWriter(home: home)
        try pageWriter.apply(
            .add(sectionIdentifier: "plan", markdown: Self.planMarkdown),
            taskIdentifier: taskIdentifier, influencedBy: []
        )
        #expect(pageViewModel.page.sections.map(\.identifier) == ["plan"])
        #expect(pageViewModel.canUndo)
        #expect(pageViewModel.sectionSegments.first?.segments.contains { $0.segment.isCard } == true)

        try pageWriter.apply(
            .tick(sectionIdentifier: "plan", itemIdentifier: "compare", status: .doing),
            taskIdentifier: taskIdentifier, influencedBy: []
        )
        #expect(pageViewModel.page.section(withIdentifier: "plan")?.markdown.contains("\"status\":\"doing\"") == true)

        // The page's own "Undo last change".
        pageViewModel.undoLastChange()
        #expect(pageViewModel.page.section(withIdentifier: "plan")?.markdown == Self.planMarkdown)

        // Another task's page changing leaves this one alone.
        let otherTaskIdentifier = UUID()
        try saveTaskRecord(home: home, taskIdentifier: otherTaskIdentifier)
        let reloadsBefore = pageViewModel.reloadCount
        try pageWriter.apply(
            .add(sectionIdentifier: "x", markdown: "y"),
            taskIdentifier: otherTaskIdentifier, influencedBy: []
        )
        #expect(pageViewModel.reloadCount == reloadsBefore)
    }

    // MARK: The question on the page

    @Test func aParkedQuestionShowsOnThePageAndAnsweringResumes() async throws {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: elfsDirectory) }
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall(
                "update_result_page", ["action": "add", "section": "plan", "markdown": Self.planMarkdown]
            )]),
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("ask_user", ["question": "Which area of Porto?"])]),
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall(
                "update_result_page", ["action": "tick", "section": "plan", "item": "find"]
            )]),
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("finish_task", ["summary": "found three hotels."])]),
        ])
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in provider })
        let juniperHome = try #require(elfManager.elf(withIdentifier: "juniper")).home
        let startedTask = try scheduler.enqueue(elfIdentifier: "juniper", instruction: "research hotels in Porto")
        await scheduler.waitUntilIdle()

        let parkedTask = try #require(scheduler.task(withIdentifier: startedTask.id))
        #expect(parkedTask.status == .needsInput)
        #expect(ElfResultPageQuestion.card(for: parkedTask) == .question(ReplyCardQuestion(question: "Which area of Porto?", options: [])))
        #expect(juniperHome.readResultPage(taskIdentifier: startedTask.id)?.sections.map(\.identifier) == ["plan"])

        try scheduler.answer(taskIdentifier: startedTask.id, answer: "Ribeira")
        await scheduler.waitUntilIdle()
        let finishedTask = try #require(scheduler.task(withIdentifier: startedTask.id))
        #expect(finishedTask.status == .done)
        #expect(ElfResultPageQuestion.card(for: finishedTask) == nil)
        #expect(juniperHome.readResultPage(taskIdentifier: startedTask.id)?.section(withIdentifier: "plan")?.markdown.contains("\"status\":\"done\"") == true)
    }

    @Test func aKitRepairHasNoPageAndForegroundTurnsNeverGetTheTool() {
        let session = ElfWorkerSession()
        let workerRegistry = ElfTaskScheduler.workerToolRegistry(session: session)
        #expect(workerRegistry.tool(named: UpdateResultPageTool.toolName) != nil)
        let repairRegistry = ElfTaskScheduler.workerToolRegistry(session: session, offersResultPage: false)
        #expect(repairRegistry.tool(named: UpdateResultPageTool.toolName) == nil)
        #expect(ElfToolsThatOnlyRead.mayChangeSomething(toolName: UpdateResultPageTool.toolName, argumentsJSON: "{}"))
    }

    // MARK: The chat reply that started the task

    @Test func aStoppedOrFailedReplyStillShowsThePagesOfTheWorkItHandedOff() throws {
        // The ledger tells each hand-off as it happens, once, so the reply records it before the turn ends.
        let ledger = ElfTurnEffectLedger()
        var toldTaskIdentifiers: [UUID] = []
        ledger.onTaskHandedOff = { toldTaskIdentifiers.append($0) }
        let handedOffTaskIdentifier = UUID()
        ledger.recordAssignedTask(handedOffTaskIdentifier, forKey: "juniper", instruction: "research hotels")
        ledger.recordAssignedTask(handedOffTaskIdentifier, forKey: "juniper")
        #expect(toldTaskIdentifiers == [handedOffTaskIdentifier])

        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        func savedReply(_ recordedExchange: TextChatViewModel.RecordedExchange) throws -> StoredChatMessage {
            let savedConversation = try #require(chatConversationStore.conversation(withIdentifier: recordedExchange.conversationIdentifier))
            return try #require(savedConversation.messages.first { $0.id == recordedExchange.assistantMessageIdentifier })
        }

        // Stopped with Esc after handing work off.
        let stoppedExchange = textChatViewModel.beginExchange(userText: "research hotels in Porto", inputSource: .typed)
        textChatViewModel.recordStartedTask(handedOffTaskIdentifier, for: stoppedExchange)
        textChatViewModel.saveInterruptedExchange(stoppedExchange, rawReplyTextSoFar: "on it")
        #expect(try savedReply(stoppedExchange).startedTaskIdentifiers == [handedOffTaskIdentifier])

        // Failed after handing work off.
        let failedTaskIdentifier = UUID()
        let failedExchange = textChatViewModel.beginExchange(userText: "research flights to Porto", inputSource: .typed)
        textChatViewModel.recordStartedTask(failedTaskIdentifier, for: failedExchange)
        textChatViewModel.failExchange(failedExchange, with: URLError(.badServerResponse))
        #expect(try savedReply(failedExchange).startedTaskIdentifiers == [failedTaskIdentifier])
    }

    @Test func workThatJoinedThisTurnsQueuedTaskKeepsThatTaskOnTheReply() async throws {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: elfsDirectory) }
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        try elfManager.createElf(identity: .init(name: "Juniper"))
        try elfManager.createElf(identity: .init(name: "Rowan"))
        let slowProvider = ScriptedLanguageModelProvider(scriptedResponses: [])
        slowProvider.responseDelayInSeconds = 30
        let scheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in slowProvider })
        // Every slot is taken, so Juniper's task waits in the queue.
        for busyNumber in 1...ElfTaskScheduler.maximumConcurrentTasks {
            _ = try scheduler.enqueue(elfIdentifier: "rowan", instruction: "busy work \(busyNumber)")
        }
        let juniper = try #require(elfManager.elf(withIdentifier: "juniper"))
        let ledger = ElfTurnEffectLedger()
        var toldTaskIdentifiers: [UUID] = []
        ledger.onTaskHandedOff = { toldTaskIdentifiers.append($0) }
        let turnContext = ElfToolContext(
            elf: elfManager.mainElf,
            changeLog: ElfChangeLog(home: elfManager.mainElf.home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "have Juniper research hotels and flights in Porto",
            turnEffectLedger: ledger
        )
        func handOff(_ instruction: String) throws -> ElfTaskTools.HandOffOutcome {
            try ElfTaskTools.handOff(
                to: juniper, instruction: instruction, contextFromMain: "", wasAssignedByMainElf: true, scheduler: scheduler,
                conversationHandOffProvider: { _ in .none }, backgroundWorkRefusal: { _ in nil }, context: turnContext
            )
        }
        guard case let .started(startedTask) = try handOff("research hotels in Porto") else { Issue.record("not started"); return }
        guard case let .addedToQueuedTask(joinedTask) = try handOff("research flights to Porto") else { Issue.record("not joined"); return }
        #expect(joinedTask.id == startedTask.id)
        #expect(ledger.handedOffTaskIdentifiers == [startedTask.id])
        #expect(toldTaskIdentifiers == [startedTask.id])
        for elfTask in scheduler.tasks { scheduler.cancel(taskIdentifier: elfTask.id) }
        await scheduler.waitUntilIdle()
    }

    @Test func theReplyThatHandedWorkOffKeepsTheTaskAndExportsDropIt() throws {
        let ledger = ElfTurnEffectLedger()
        let firstTaskIdentifier = UUID()
        let secondTaskIdentifier = UUID()
        ledger.recordAssignedTask(firstTaskIdentifier, forKey: "juniper")
        ledger.recordAssignedTask(secondTaskIdentifier, forKey: "main")
        ledger.recordAssignedTask(firstTaskIdentifier, forKey: "juniper")
        #expect(ledger.handedOffTaskIdentifiers == [firstTaskIdentifier, secondTaskIdentifier])

        var conversation = ChatConversation()
        let exchangeIdentifiers = conversation.appendExchange(userText: "research hotels", inputSource: .typed, speakingElfIdentifier: nil)
        conversation.recordStartedTasks([firstTaskIdentifier], assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier)
        conversation.setText("on it.", ofMessageWithIdentifier: exchangeIdentifiers.assistantMessageIdentifier)
        let reply = try #require(conversation.messages.first { $0.id == exchangeIdentifiers.assistantMessageIdentifier })
        #expect(reply.startedTaskIdentifiers == [firstTaskIdentifier])

        let encodedReply = try JSONEncoder().encode(reply)
        #expect(try JSONDecoder().decode(StoredChatMessage.self, from: encodedReply).startedTaskIdentifiers == [firstTaskIdentifier])
        // A reply saved before pages has none.
        let olderReplyJSON = #"{"id":"\#(UUID().uuidString)","role":"assistant","text":"hi","createdAt":0}"#
        #expect(try JSONDecoder().decode(StoredChatMessage.self, from: Data(olderReplyJSON.utf8)).startedTaskIdentifiers == [])

        let exportedConversation = try #require(ElfExporter.conversationWithOnlyExchanges(of: ElfManager.mainElfIdentifier, from: conversation))
        #expect(exportedConversation.messages.allSatisfy { $0.startedTaskIdentifiers.isEmpty })
    }
}
