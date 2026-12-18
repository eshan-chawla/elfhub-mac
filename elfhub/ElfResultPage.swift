//
//  ElfResultPage.swift
//  elfhub
//
//  A task session's result page: one Markdown file per session, kept in the
//  task's own data beside its record (.elfhub/tasks/<id>.page.md, through
//  ElfHome), made of sections. Each section is Markdown with optional reply
//  cards (a plan with ticked steps, a checklist, a table, a chart, files,
//  sources) and remembers what outside content its writer had read.
//
//  The worker edits it one section at a time with update_result_page — add,
//  replace, remove, or tick one plan step or checklist item by its id —
//  never by sending the whole file. A tick reads the card, changes the one
//  item and writes the card back with `ReplyCardWriter`, so every other line
//  stays as it was. Every change goes through the Elf's change log (Undo).
//  The tool takes no task or path: a session only ever writes its own page,
//  so two sessions of one Elf never write each other's.
//
//  The page goes when its task goes (`ElfTaskStore.delete`), lives in
//  .elfhub/ (out of the Elf tools' reach) and is never exported. A question
//  the task waits on shows on the page as a question card with the Work
//  tab's answer field (`ElfResultPageQuestion`); a worker can't write one.
//  The views are in ElfResultPageViews.swift.
//

import Combine
import Foundation

// MARK: - The page

nonisolated struct ElfResultPageSection: Equatable, Sendable {
    /// The worker's name for the section ("plan", "findings"): lowercase
    /// letters, digits, "-" and "_", at most 40 characters.
    let identifier: String
    var markdown: String
    /// Outside content (a page, a file, the screen) the session had read
    /// when it last wrote this section: its words came after that reading,
    /// so they are never the user's own.
    var influencedBy: Set<ElfChangeLogEntry.Influence>
}

nonisolated struct ElfResultPage: Equatable, Sendable {
    var sections: [ElfResultPageSection]

    init(sections: [ElfResultPageSection]) {
        self.sections = sections
    }

    func section(withIdentifier sectionIdentifier: String) -> ElfResultPageSection? {
        sections.first { $0.identifier == sectionIdentifier }
    }

    /// Every kind of outside content any section was written after.
    var influencedBy: Set<ElfChangeLogEntry.Influence> {
        sections.reduce(into: Set<ElfChangeLogEntry.Influence>()) { influences, section in influences.formUnion(section.influencedBy) }
    }

    // MARK: The file

    /// "<!-- elfhub-section: findings -->", or with what was read before it
    /// was written: "<!-- elfhub-section: findings read: file, web -->".
    static let sectionMarkerPrefix = "<!-- elfhub-section"

    private static let sectionMarkerExpression: NSRegularExpression = {
        // A fixed pattern: it always compiles.
        try! NSRegularExpression(pattern: #"^<!-- elfhub-section: ([a-z0-9][a-z0-9_-]{0,39})(?: read: ([a-z, ]*))? -->$"#)
    }()

    /// The page as it is saved: each section's marker line, then its
    /// Markdown, with a blank line between sections.
    var fileText: String {
        guard !sections.isEmpty else { return "" }
        return sections.map { section in
            Self.markerLine(for: section) + "\n" + section.markdown
        }.joined(separator: "\n\n") + "\n"
    }

    private static func markerLine(for section: ElfResultPageSection) -> String {
        guard !section.influencedBy.isEmpty else { return "\(sectionMarkerPrefix): \(section.identifier) -->" }
        let influenceNames = section.influencedBy.map(\.rawValue).sorted().joined(separator: ", ")
        return "\(sectionMarkerPrefix): \(section.identifier) read: \(influenceNames) -->"
    }

    /// Reads a saved page. Text before the first section (there is none in a
    /// page elfhub wrote) is kept as a section with no name, so nothing is
    /// lost; a read mark this build doesn't know counts as a file.
    init(fileText: String) {
        var parsedSections: [ElfResultPageSection] = []
        var currentIdentifier: String?
        var currentInfluences: Set<ElfChangeLogEntry.Influence> = []
        var currentLines: [String] = []

        func closeCurrentSection() {
            let markdown = currentLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
            defer { currentLines = [] }
            if currentIdentifier == nil && markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
            parsedSections.append(ElfResultPageSection(
                identifier: currentIdentifier ?? "",
                markdown: markdown,
                influencedBy: currentInfluences
            ))
        }

        for fileLine in fileText.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if let marker = Self.sectionMarker(in: fileLine) {
                closeCurrentSection()
                currentIdentifier = marker.identifier
                currentInfluences = marker.influencedBy
            } else {
                currentLines.append(fileLine)
            }
        }
        closeCurrentSection()
        sections = parsedSections
    }

    private static func sectionMarker(in fileLine: String) -> (identifier: String, influencedBy: Set<ElfChangeLogEntry.Influence>)? {
        let trimmedLine = fileLine.trimmingCharacters(in: .whitespaces)
        let lineRange = NSRange(trimmedLine.startIndex..., in: trimmedLine)
        guard let match = sectionMarkerExpression.firstMatch(in: trimmedLine, range: lineRange),
              let identifierRange = Range(match.range(at: 1), in: trimmedLine) else { return nil }
        var influences: Set<ElfChangeLogEntry.Influence> = []
        if let influenceNamesRange = Range(match.range(at: 2), in: trimmedLine) {
            for influenceName in trimmedLine[influenceNamesRange].split(separator: ",") {
                let trimmedName = influenceName.trimmingCharacters(in: .whitespaces)
                guard !trimmedName.isEmpty else { continue }
                influences.insert(ElfChangeLogEntry.Influence(rawValue: trimmedName) ?? .file)
            }
        }
        return (String(trimmedLine[identifierRange]), influences)
    }

    /// Whether a line would read as a section marker (so a section's own
    /// Markdown may never hold one).
    static func looksLikeASectionMarker(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix(sectionMarkerPrefix)
    }
}

// MARK: - Limits

/// How much a page holds. Over a limit nothing is cut: the edit is refused
/// and the worker is told which limit, so it can split or shorten its text.
nonisolated enum ElfResultPageLimits {
    static let maximumSections = 30
    /// One section's Markdown (a 200-row table card fits).
    static let maximumSectionCharacters = 40_000
    /// The whole saved page, as an Elf's own files are capped.
    static let maximumPageBytes = ElfHome.fileByteLimit
    static let maximumSectionIdentifierLength = 40
}

// MARK: - Edits

/// One change a worker makes to its page.
nonisolated enum ElfResultPageEdit: Equatable, Sendable {
    /// A new section at the end of the page.
    case add(sectionIdentifier: String, markdown: String)
    case replace(sectionIdentifier: String, markdown: String)
    case remove(sectionIdentifier: String)
    /// Sets one plan step's status, or ticks (done) or unticks a checklist
    /// item, found by its id in the section's cards.
    case tick(sectionIdentifier: String, itemIdentifier: String, status: ReplyCardPlanStep.Status)
}

nonisolated enum ElfResultPageEditError: LocalizedError, Equatable {
    case sectionAlreadyThere(String)
    case noSuchSection(String, existing: [String])
    case invalidSectionIdentifier(String)
    case emptyMarkdown
    case markdownHoldsASectionMarker
    case questionCardOnThePage
    case noSuchItem(String, sectionIdentifier: String, existing: [String])
    case itemInSeveralCards(String)
    case tooManySections
    case sectionTooLong
    case pageTooLarge

    /// Read back by the worker, so it can fix the call.
    var errorDescription: String? {
        switch self {
        case let .sectionAlreadyThere(sectionIdentifier):
            return "your page already has a section \"\(sectionIdentifier)\". use replace to change it."
        case let .noSuchSection(sectionIdentifier, existingIdentifiers):
            let existingList = existingIdentifiers.isEmpty ? "it has none yet" : "it has: " + existingIdentifiers.joined(separator: ", ")
            return "your page has no section \"\(sectionIdentifier)\" (\(existingList)). use add for a new one."
        case let .invalidSectionIdentifier(sectionIdentifier):
            return "\"\(sectionIdentifier)\" can't name a section: use lowercase letters, digits, - and _, at most \(ElfResultPageLimits.maximumSectionIdentifierLength) characters (like \"findings\")."
        case .emptyMarkdown:
            return "give the section's markdown."
        case .markdownHoldsASectionMarker:
            return "a section can't hold a line starting with \(ElfResultPage.sectionMarkerPrefix); elfhub writes those itself."
        case .questionCardOnThePage:
            return "a page can't hold a question card. to ask the user, call ask_user: the question shows on your page with a field to answer."
        case let .noSuchItem(itemIdentifier, sectionIdentifier, existingIdentifiers):
            let existingList = existingIdentifiers.isEmpty
                ? "it has no plan or checklist items with ids"
                : "its item ids are: " + existingIdentifiers.joined(separator: ", ")
            return "no plan step or checklist item \"\(itemIdentifier)\" in section \"\(sectionIdentifier)\" (\(existingList)). give each step an \"id\" to tick it later."
        case let .itemInSeveralCards(itemIdentifier):
            return "more than one card in that section has an item \"\(itemIdentifier)\". give each item its own id, then replace the section."
        case .tooManySections:
            return "your page has \(ElfResultPageLimits.maximumSections) sections, the most it can have. replace or remove one instead."
        case .sectionTooLong:
            return "that section is longer than \(ElfResultPageLimits.maximumSectionCharacters) characters. split it into several sections, or write the long part to a file under files/ and list it in a files card."
        case .pageTooLarge:
            return "that would make your page larger than \(ElfResultPageLimits.maximumPageBytes / 1_000) KB. shorten it, or write the long parts to files under files/ and list them in a files card."
        }
    }
}

/// Section edits on a page, pure: the page in, the edited page out, or the
/// reason the edit is refused (the page then stays as it was).
nonisolated enum ElfResultPageEditor {

    static func applying(
        _ edit: ElfResultPageEdit,
        to page: ElfResultPage,
        influencedBy: Set<ElfChangeLogEntry.Influence>
    ) throws -> ElfResultPage {
        var editedPage = page
        switch edit {
        case let .add(sectionIdentifier, markdown):
            try requireValidIdentifier(sectionIdentifier)
            guard page.section(withIdentifier: sectionIdentifier) == nil else { throw ElfResultPageEditError.sectionAlreadyThere(sectionIdentifier) }
            guard page.sections.count < ElfResultPageLimits.maximumSections else { throw ElfResultPageEditError.tooManySections }
            let checkedMarkdown = try checkedSectionMarkdown(markdown)
            editedPage.sections.append(ElfResultPageSection(identifier: sectionIdentifier, markdown: checkedMarkdown, influencedBy: influencedBy))
        case let .replace(sectionIdentifier, markdown):
            let sectionIndex = try indexOfSection(sectionIdentifier, in: page)
            let checkedMarkdown = try checkedSectionMarkdown(markdown)
            editedPage.sections[sectionIndex] = ElfResultPageSection(identifier: sectionIdentifier, markdown: checkedMarkdown, influencedBy: influencedBy)
        case let .remove(sectionIdentifier):
            let sectionIndex = try indexOfSection(sectionIdentifier, in: page)
            editedPage.sections.remove(at: sectionIndex)
        case let .tick(sectionIdentifier, itemIdentifier, status):
            let sectionIndex = try indexOfSection(sectionIdentifier, in: page)
            let tickedMarkdown = try markdownWithItemTicked(
                page.sections[sectionIndex].markdown,
                itemIdentifier: itemIdentifier,
                status: status,
                sectionIdentifier: sectionIdentifier
            )
            editedPage.sections[sectionIndex].markdown = tickedMarkdown
            // The words are the same; whatever the session read since may still have steered the tick.
            editedPage.sections[sectionIndex].influencedBy.formUnion(influencedBy)
        }
        guard editedPage.fileText.utf8.count <= ElfResultPageLimits.maximumPageBytes else { throw ElfResultPageEditError.pageTooLarge }
        return editedPage
    }

    private static let sectionIdentifierExpression: NSRegularExpression = {
        // A fixed pattern: it always compiles.
        try! NSRegularExpression(pattern: #"^[a-z0-9][a-z0-9_-]{0,39}$"#)
    }()

    static func isValidSectionIdentifier(_ sectionIdentifier: String) -> Bool {
        let identifierRange = NSRange(sectionIdentifier.startIndex..., in: sectionIdentifier)
        return sectionIdentifierExpression.firstMatch(in: sectionIdentifier, range: identifierRange) != nil
    }

    private static func requireValidIdentifier(_ sectionIdentifier: String) throws {
        guard isValidSectionIdentifier(sectionIdentifier) else { throw ElfResultPageEditError.invalidSectionIdentifier(sectionIdentifier) }
    }

    private static func indexOfSection(_ sectionIdentifier: String, in page: ElfResultPage) throws -> Int {
        guard let sectionIndex = page.sections.firstIndex(where: { $0.identifier == sectionIdentifier }) else {
            throw ElfResultPageEditError.noSuchSection(sectionIdentifier, existing: page.sections.map(\.identifier).filter { !$0.isEmpty })
        }
        return sectionIndex
    }

    /// The Markdown as it is kept: line breaks as "\n", without blank lines
    /// before or after; refused when empty, over the limit, holding a
    /// section marker, or holding a question card.
    private static func checkedSectionMarkdown(_ markdown: String) throws -> String {
        let normalizedMarkdown = markdown.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines)
        guard !normalizedMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ElfResultPageEditError.emptyMarkdown }
        guard normalizedMarkdown.count <= ElfResultPageLimits.maximumSectionCharacters else { throw ElfResultPageEditError.sectionTooLong }
        let markdownLines = normalizedMarkdown.components(separatedBy: "\n")
        guard !markdownLines.contains(where: ElfResultPage.looksLikeASectionMarker) else {
            throw ElfResultPageEditError.markdownHoldsASectionMarker
        }
        guard !cardBlocks(inMarkdownLines: markdownLines).contains(where: { $0.kind == .question }) else {
            throw ElfResultPageEditError.questionCardOnThePage
        }
        return normalizedMarkdown
    }

    // MARK: Ticking

    /// A closed card block in a section: its kind, the line its opening
    /// fence is on, and the line its closing fence is on.
    struct CardBlock: Equatable {
        let kind: ReplyCardKind
        let openingLineIndex: Int
        let closingLineIndex: Int
    }

    /// The closed card blocks in Markdown lines, read the way the chat
    /// draws them (`ReplyCardParser`): any ``` line opens or closes a block,
    /// so a card fence inside ordinary code is never a card.
    static func cardBlocks(inMarkdownLines markdownLines: [String]) -> [CardBlock] {
        var cardBlocks: [CardBlock] = []
        var isInsideOrdinaryCodeBlock = false
        var openCard: (kind: ReplyCardKind, openingLineIndex: Int)?
        for (lineIndex, markdownLine) in markdownLines.enumerated() {
            let isFenceLine = markdownLine.trimmingCharacters(in: .whitespaces).hasPrefix("```")
            if let openCardBlock = openCard {
                if isFenceLine {
                    cardBlocks.append(CardBlock(kind: openCardBlock.kind, openingLineIndex: openCardBlock.openingLineIndex, closingLineIndex: lineIndex))
                    openCard = nil
                }
                continue
            }
            if isInsideOrdinaryCodeBlock {
                if isFenceLine { isInsideOrdinaryCodeBlock = false }
                continue
            }
            if let cardKind = ReplyCardKind.kind(fromFenceOpeningLine: markdownLine) {
                openCard = (cardKind, lineIndex)
                continue
            }
            if isFenceLine { isInsideOrdinaryCodeBlock = true }
        }
        return cardBlocks
    }

    /// The section's Markdown with one plan step or checklist item set to
    /// `status`: only that card's lines change, rewritten by the card writer.
    static func markdownWithItemTicked(
        _ sectionMarkdown: String,
        itemIdentifier: String,
        status: ReplyCardPlanStep.Status,
        sectionIdentifier: String
    ) throws -> String {
        var markdownLines = sectionMarkdown.components(separatedBy: "\n")
        var allItemIdentifiers: [String] = []
        var matchingCards: [(block: CardBlock, card: ReplyCard)] = []
        for cardBlock in cardBlocks(inMarkdownLines: markdownLines) where cardBlock.kind == .plan || cardBlock.kind == .checklist {
            let cardBody = markdownLines[(cardBlock.openingLineIndex + 1)..<cardBlock.closingLineIndex].joined(separator: "\n")
            guard let replyCard = ReplyCardParser.card(ofKind: cardBlock.kind, fromBody: cardBody) else { continue }
            let cardItemIdentifiers = itemIdentifiers(of: replyCard)
            allItemIdentifiers += cardItemIdentifiers
            if cardItemIdentifiers.contains(itemIdentifier) {
                matchingCards.append((cardBlock, replyCard))
            }
        }
        guard !matchingCards.isEmpty else {
            throw ElfResultPageEditError.noSuchItem(itemIdentifier, sectionIdentifier: sectionIdentifier, existing: allItemIdentifiers)
        }
        guard matchingCards.count == 1, let matchingCard = matchingCards.first else {
            throw ElfResultPageEditError.itemInSeveralCards(itemIdentifier)
        }
        let tickedCard = card(matchingCard.card, withItem: itemIdentifier, setTo: status)
        let writtenCardLines = try ReplyCardWriter.fencedMarkdown(for: tickedCard).components(separatedBy: "\n")
        markdownLines.replaceSubrange(matchingCard.block.openingLineIndex...matchingCard.block.closingLineIndex, with: writtenCardLines)
        return markdownLines.joined(separator: "\n")
    }

    private static func itemIdentifiers(of replyCard: ReplyCard) -> [String] {
        switch replyCard {
        case let .plan(plan): return plan.steps.compactMap(\.id)
        case let .checklist(checklist): return checklist.items.compactMap(\.id)
        default: return []
        }
    }

    private static func card(_ replyCard: ReplyCard, withItem itemIdentifier: String, setTo status: ReplyCardPlanStep.Status) -> ReplyCard {
        switch replyCard {
        case let .plan(plan):
            return .plan(ReplyCardPlan(title: plan.title, steps: plan.steps.map { step in
                step.id == itemIdentifier ? ReplyCardPlanStep(id: step.id, text: step.text, status: status) : step
            }))
        case let .checklist(checklist):
            return .checklist(ReplyCardChecklist(title: checklist.title, items: checklist.items.map { item in
                item.id == itemIdentifier ? ReplyCardChecklistItem(id: item.id, text: item.text, isDone: status == .done) : item
            }))
        default:
            return replyCard
        }
    }

    /// How many cards in the Markdown didn't parse (they show as plain text),
    /// so the worker can be told to fix them.
    static func unreadableCardCount(inMarkdown markdown: String) -> Int {
        ReplyCardParser.identifiedSegments(fromReplyMarkdown: markdown).filter { identifiedSegment in
            identifiedSegment.id.hasPrefix("card-text@") || identifiedSegment.id.hasPrefix("unclosed-card@")
        }.count
    }
}

// MARK: - Writing a session's page

/// Applies one edit to a task's page as it is on disk now, and saves the
/// result through the Elf's change log (so it can be undone). Read and
/// write happen together on the caller's actor, so an edit always builds on
/// the latest page — an Undo the user made a moment ago included.
nonisolated struct ElfResultPageWriter {
    let home: ElfHome

    @discardableResult
    func apply(
        _ edit: ElfResultPageEdit,
        taskIdentifier: UUID,
        origin: ElfChangeLogEntry.Origin,
        influencedBy: Set<ElfChangeLogEntry.Influence>
    ) throws -> ElfChangeLogEntry {
        let currentPage = home.readResultPage(taskIdentifier: taskIdentifier) ?? ElfResultPage(sections: [])
        let editedPage = try ElfResultPageEditor.applying(edit, to: currentPage, influencedBy: influencedBy)
        return try ElfChangeLog(home: home).recordWrite(
            path: ElfHome.resultPagePath(taskIdentifier: taskIdentifier),
            newText: editedPage.fileText,
            origin: origin,
            influencedBy: influencedBy
        )
    }
}

// MARK: - The worker's tool

/// update_result_page: a background session's only way to change its page.
/// No task id and no path: the page is always the running session's own.
struct UpdateResultPageTool: ElfTool {
    static let toolName = "update_result_page"

    let group = ElfToolGroup.worker
    let resultFeedsBackToModel = true
    let definition = LanguageModelToolDefinition(
        name: UpdateResultPageTool.toolName,
        description: """
        Change your task's result page, one section at a time. The user watches it fill in while you work, in the chat and the \
        Work tab. add: a new section at the end. replace: a section's whole markdown. remove: a section. tick: set one plan \
        step (done, doing, todo) or checklist item (done, todo) by its id. Sections are markdown and may hold cards: start with \
        a plan card whose steps have ids, tick them as you go, then add the answer with tables, charts, files and sources. \
        To ask the user something, call ask_user: the question shows on the page by itself.
        """,
        inputSchema: [
            "type": "object",
            "properties": [
                "action": ["type": "string", "enum": ["add", "replace", "remove", "tick"]],
                "section": ["type": "string", "description": "the section's id: lowercase letters, digits, - and _ (e.g. plan, findings)"],
                "markdown": ["type": "string", "description": "for add and replace: the section's whole markdown, cards included"],
                "item": ["type": "string", "description": "for tick: the plan step's or checklist item's id"],
                "status": ["type": "string", "enum": ["done", "doing", "todo"], "description": "for tick: done by default"],
            ],
            "required": ["action", "section"],
        ]
    )

    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool {
        if case .backgroundWorker = role { return true }
        return false
    }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        guard case let .task(taskIdentifier) = context.origin else {
            return .failure("only a background task has a result page.")
        }
        let pageEdit: ElfResultPageEdit
        switch Self.edit(fromArgumentsJSON: argumentsJSON) {
        case let .success(parsedEdit): pageEdit = parsedEdit
        case let .failure(refusal): return .failure(refusal.reason)
        }
        try Task.checkCancellation()
        do {
            let pageChange = try ElfResultPageWriter(home: context.elf.home).apply(
                pageEdit,
                taskIdentifier: taskIdentifier,
                origin: context.origin,
                influencedBy: context.influencedBy
            )
            context.turnEffectLedger.recordResultPageChange()
            return ElfToolOutcome(resultText: Self.resultText(for: pageEdit), fileChanges: [pageChange])
        } catch let pageEditError as ElfResultPageEditError {
            return .failure(pageEditError.errorDescription ?? "that change can't be made.")
        } catch {
            return .failure("couldn't update your page: \(error.localizedDescription)")
        }
    }

    static func edit(fromArgumentsJSON argumentsJSON: String) -> Result<ElfResultPageEdit, ElfToolPathRefusal> {
        let arguments = ElfToolArguments(argumentsJSON: argumentsJSON)
        let action = (arguments.string("action") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Names are compared as written by a model that may capitalise them.
        let sectionIdentifier = (arguments.string("section") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !sectionIdentifier.isEmpty else { return .failure(ElfToolPathRefusal(reason: "give the section's id.")) }
        switch action {
        case "add", "replace":
            guard let markdown = arguments.string("markdown") else {
                return .failure(ElfToolPathRefusal(reason: "give the section's markdown."))
            }
            return .success(action == "add"
                ? .add(sectionIdentifier: sectionIdentifier, markdown: markdown)
                : .replace(sectionIdentifier: sectionIdentifier, markdown: markdown))
        case "remove":
            return .success(.remove(sectionIdentifier: sectionIdentifier))
        case "tick":
            guard let itemIdentifier = arguments.string("item")?.trimmingCharacters(in: .whitespacesAndNewlines), !itemIdentifier.isEmpty else {
                return .failure(ElfToolPathRefusal(reason: "give the id of the step or item to tick."))
            }
            let statusName = (arguments.string("status") ?? "done").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let status = ReplyCardPlanStep.Status(rawValue: statusName) else {
                return .failure(ElfToolPathRefusal(reason: "status is done, doing or todo."))
            }
            return .success(.tick(sectionIdentifier: sectionIdentifier, itemIdentifier: itemIdentifier, status: status))
        default:
            return .failure(ElfToolPathRefusal(reason: "action is add, replace, remove or tick."))
        }
    }

    private static func resultText(for pageEdit: ElfResultPageEdit) -> String {
        switch pageEdit {
        case let .add(sectionIdentifier, markdown):
            return "added \(sectionIdentifier) to your page." + unreadableCardsNote(inMarkdown: markdown)
        case let .replace(sectionIdentifier, markdown):
            return "replaced \(sectionIdentifier) on your page." + unreadableCardsNote(inMarkdown: markdown)
        case let .remove(sectionIdentifier):
            return "removed \(sectionIdentifier) from your page."
        case let .tick(sectionIdentifier, itemIdentifier, status):
            return "\(itemIdentifier) in \(sectionIdentifier) is now \(status.rawValue)."
        }
    }

    private static func unreadableCardsNote(inMarkdown markdown: String) -> String {
        let unreadableCardCount = ElfResultPageEditor.unreadableCardCount(inMarkdown: markdown)
        guard unreadableCardCount > 0 else { return "" }
        return " \(unreadableCardCount == 1 ? "one card" : "\(unreadableCardCount) cards") didn't parse and show as plain text: check the JSON and replace the section."
    }
}

// MARK: - The question on the page

/// A question the task waits on, as the page shows it: the existing
/// park-for-answer (`ElfTaskScheduler.parkForAnswer`) as a question card,
/// answered with the Work tab's field (typed by the user, nobody else).
nonisolated enum ElfResultPageQuestion {
    static func card(for elfTask: ElfTask) -> ReplyCard? {
        guard ElfTaskRowActions.available(for: elfTask).contains(.answer),
              let pendingQuestion = elfTask.pendingQuestion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !pendingQuestion.isEmpty else { return nil }
        return .question(ReplyCardQuestion(question: pendingQuestion, options: []))
    }
}

// MARK: - Following a page live

/// One section as the view draws it, parsed once per change.
struct ElfResultPageSectionSegments: Identifiable, Equatable {
    let identifier: String
    let influencedBy: Set<ElfChangeLogEntry.Influence>
    let segments: [IdentifiedReplyMarkdownSegment]

    var id: String { identifier }
}

/// A task's page for a view: read when made, and read again whenever the
/// Elf's change log records a change to this page (the worker's edit, or
/// the user's Undo), so it updates in place while the task works.
@MainActor
final class ElfResultPageViewModel: ObservableObject {
    let home: ElfHome
    let taskIdentifier: UUID

    @Published private(set) var page: ElfResultPage
    @Published private(set) var sectionSegments: [ElfResultPageSectionSegments]
    /// How many times the page was read again (for tests).
    private(set) var reloadCount = 0

    private var changeSubscription: AnyCancellable?

    init(home: ElfHome, taskIdentifier: UUID) {
        self.home = home
        self.taskIdentifier = taskIdentifier
        let loadedPage = home.readResultPage(taskIdentifier: taskIdentifier) ?? ElfResultPage(sections: [])
        page = loadedPage
        sectionSegments = Self.sectionSegments(of: loadedPage)
        let watchedElfDirectoryPath = home.directory.standardizedFileURL.path
        let watchedPagePath = ElfHome.resultPagePath(taskIdentifier: taskIdentifier)
        changeSubscription = NotificationCenter.default.publisher(for: ElfChangeLog.didRecordChangeNotification)
            .sink { @Sendable [weak self] notification in
                guard notification.userInfo?[ElfChangeLog.changedElfDirectoryPathKey] as? String == watchedElfDirectoryPath,
                      (notification.userInfo?[ElfChangeLog.changedPathsKey] as? [String] ?? []).contains(watchedPagePath) else { return }
                // Changes are recorded on the main actor (tools, Undo); one from elsewhere is read on it next.
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.reload() }
                } else {
                    Task { @MainActor in self?.reload() }
                }
            }
    }

    var isEmpty: Bool { page.sections.isEmpty }

    func reload() {
        reloadCount += 1
        let reloadedPage = home.readResultPage(taskIdentifier: taskIdentifier) ?? ElfResultPage(sections: [])
        guard reloadedPage != page else { return }
        page = reloadedPage
        sectionSegments = Self.sectionSegments(of: reloadedPage)
    }

    private static func sectionSegments(of page: ElfResultPage) -> [ElfResultPageSectionSegments] {
        page.sections.enumerated().map { sectionIndex, section in
            ElfResultPageSectionSegments(
                // A section with no name (text before the first marker) still needs its own id.
                identifier: section.identifier.isEmpty ? "untitled-\(sectionIndex)" : section.identifier,
                influencedBy: section.influencedBy,
                segments: ReplyCardParser.identifiedSegments(fromReplyMarkdown: section.markdown)
            )
        }
    }
}
