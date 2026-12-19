//
//  ReplyCard.swift
//  elfhub
//
//  Cards an Elf writes inside its markdown reply: a plan with ticks, a
//  checklist, a table, a chart, the files it made, a question, its sources,
//  a picture from its folder.
//  Each card is a fenced block named for its kind (```elfhub-table) holding
//  one JSON object. This file is pure: the card kinds, the parser that
//  splits a reply into markdown and cards, the writer that turns a card back
//  into its fenced block, the limits, and what a card may reach (which files,
//  asked of ElfHome; which addresses open). The views are in
//  ReplyCardViews.swift. Chat replies and cards on screen (S4,
//  ScreenCards.swift) use them; a task's result page (W2) reuses them.
//

import Foundation
import ImageIO

// MARK: - Kinds

nonisolated enum ReplyCardKind: String, CaseIterable, Equatable, Sendable, Codable {
    case plan
    case checklist
    case table
    case chart
    case files
    case question
    case source
    case image

    static let fenceNamePrefix = "elfhub-"

    /// What the model writes after the opening ``` ("elfhub-table").
    var fenceName: String { Self.fenceNamePrefix + rawValue }

    /// The card a fence's opening line names ("```elfhub-table", any case,
    /// spaces around it ignored); nil for an ordinary code fence, a name no
    /// card has, or any other line.
    static func kind(fromFenceOpeningLine line: String) -> ReplyCardKind? {
        let trimmedLine = line.trimmingCharacters(in: .whitespaces)
        guard trimmedLine.hasPrefix("```") else { return nil }
        let fenceInfo = trimmedLine.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
        guard fenceInfo.hasPrefix(fenceNamePrefix) else { return nil }
        return ReplyCardKind(rawValue: String(fenceInfo.dropFirst(fenceNamePrefix.count)))
    }

    /// What the voice and the captions say in place of a card, naming where
    /// it is shown: its JSON is never read aloud.
    func spokenMention(shownIn cardPlace: ReplyCardPlace) -> String {
        let placePhrase = cardPlace.spokenPhrase
        switch self {
        case .plan: return String(localized: "(the plan is \(placePhrase))", comment: "Spoken instead of a card; argument: where it is.")
        case .checklist: return String(localized: "(the checklist is \(placePhrase))", comment: "Spoken instead of a card; argument: where it is.")
        case .table: return String(localized: "(the table is \(placePhrase))", comment: "Spoken instead of a card; argument: where it is.")
        case .chart: return String(localized: "(the chart is \(placePhrase))", comment: "Spoken instead of a card; argument: where it is.")
        case .files: return String(localized: "(the files are listed \(placePhrase))", comment: "Spoken instead of a card; argument: where it is.")
        case .question: return String(localized: "(the question is \(placePhrase))", comment: "Spoken instead of a card; argument: where it is.")
        case .source: return String(localized: "(the sources are \(placePhrase))", comment: "Spoken instead of a card; argument: where it is.")
        case .image: return String(localized: "(the picture is \(placePhrase))", comment: "Spoken instead of a card; argument: where it is.")
        }
    }

    /// The kinds a spoken reply puts on the user's screen as a floating card
    /// (S4): things to glance at or tick while working. A plan, files,
    /// a question and sources stay in the chat, where they can be acted on.
    var isShownOnScreen: Bool {
        switch self {
        case .checklist, .table, .chart, .image: return true
        case .plan, .files, .question, .source: return false
        }
    }

    /// What a card of this kind is called when it has no title of its own.
    var displayName: String {
        switch self {
        case .plan: return String(localized: "Plan", comment: "Title of a reply card that has no title of its own.")
        case .checklist: return String(localized: "Checklist", comment: "Title of a reply card that has no title of its own.")
        case .table: return String(localized: "Table", comment: "Title of a reply card that has no title of its own.")
        case .chart: return String(localized: "Chart", comment: "Title of a reply card that has no title of its own.")
        case .files: return String(localized: "Files", comment: "Title of a reply card that has no title of its own.")
        case .question: return String(localized: "Question", comment: "Title of a reply card that has no title of its own.")
        case .source: return String(localized: "Sources", comment: "Title of a reply card that has no title of its own.")
        case .image: return String(localized: "Picture", comment: "Title of a reply card that has no title of its own.")
        }
    }

    /// The symbol beside a card's title.
    var symbolName: String {
        switch self {
        case .plan: return "list.bullet.clipboard"
        case .checklist: return "checklist"
        case .table: return "tablecells"
        case .chart: return "chart.bar.xaxis"
        case .files: return "doc.on.doc"
        case .question: return "questionmark.bubble"
        case .source: return "link"
        case .image: return "photo"
        }
    }
}

/// Where a card is shown: a chat reply, a task's result page (W2), or a
/// card on the user's screen (S4).
nonisolated enum ReplyCardPlace: Equatable, Sendable {
    case chat
    case resultPage
    case screen

    var spokenPhrase: String {
        switch self {
        case .chat: return String(localized: "in the chat", comment: "Where a reply card is shown, said in its place.")
        case .resultPage: return String(localized: "on the page", comment: "Where a reply card is shown, said in its place.")
        case .screen: return String(localized: "on screen", comment: "Where a reply card is shown, said in its place.")
        }
    }

    /// Where a card of `cardKind` in a reply shown here really goes: a
    /// spoken reply puts only some kinds on screen (`isShownOnScreen`); the
    /// rest stay in the chat, and the voice says so.
    func place(forCardOfKind cardKind: ReplyCardKind) -> ReplyCardPlace {
        if self == .screen && !cardKind.isShownOnScreen { return .chat }
        return self
    }
}

// MARK: - Cards

/// A value the Elf wrote in a table cell, a column heading or a chart label,
/// kept as written (text, a number, yes or no, or empty for null) so a card
/// writes back exactly what it read: a number stays a number.
nonisolated enum ReplyCardScalar: Hashable, Sendable, Codable,
    ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral {
    case text(String)
    case number(Double)
    case yesOrNo(Bool)
    /// JSON null, or a cell a short row didn't reach.
    case empty

    init(stringLiteral text: String) { self = .text(text) }
    init(integerLiteral number: Int) { self = .number(Double(number)) }
    init(floatLiteral number: Double) { self = .number(number) }
    init(booleanLiteral isYes: Bool) { self = .yesOrNo(isYes) }

    /// As the card shows it: a number without a needless ".0", yes or no
    /// as "Yes" / "No", null as nothing.
    var displayText: String {
        switch self {
        case let .text(text): return text
        case let .number(number): return ReplyCardParser.text(forNumber: number)
        case let .yesOrNo(isYes):
            return isYes
                ? String(localized: "Yes", comment: "Reply card cell holding true.")
                : String(localized: "No", comment: "Reply card cell holding false.")
        case .empty: return ""
        }
    }

    init(from decoder: Decoder) throws {
        let valueContainer = try decoder.singleValueContainer()
        if valueContainer.decodeNil() {
            self = .empty
        } else if let isYes = try? valueContainer.decode(Bool.self) {
            self = .yesOrNo(isYes)
        } else if let number = try? valueContainer.decode(Double.self) {
            self = .number(number)
        } else {
            self = .text(try valueContainer.decode(String.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var valueContainer = encoder.singleValueContainer()
        switch self {
        case let .text(text): try valueContainer.encode(text)
        case let .number(number): try valueContainer.encode(number)
        case let .yesOrNo(isYes): try valueContainer.encode(isYes)
        case .empty: try valueContainer.encodeNil()
        }
    }
}

nonisolated struct ReplyCardPlanStep: Equatable, Sendable, Codable {
    enum Status: String, Equatable, Sendable, Codable {
        case done
        case doing
        case todo
    }

    /// The Elf's own name for the step, when it gave one, so a later update
    /// (a result page ticking it) finds the same step; kept exactly.
    let id: String?
    let text: String
    let status: Status

    init(id: String? = nil, text: String, status: Status) {
        self.id = id
        self.text = text
        self.status = status
    }
}

nonisolated struct ReplyCardPlan: Equatable, Sendable, Codable {
    let title: String?
    let steps: [ReplyCardPlanStep]
}

nonisolated struct ReplyCardChecklistItem: Equatable, Sendable, Codable {
    /// The Elf's own name for the item, when it gave one; kept exactly.
    let id: String?
    let text: String
    let isDone: Bool

    init(id: String? = nil, text: String, isDone: Bool) {
        self.id = id
        self.text = text
        self.isDone = isDone
    }

    enum CodingKeys: String, CodingKey {
        case id
        case text
        case isDone = "done"
    }
}

nonisolated struct ReplyCardChecklist: Equatable, Sendable, Codable {
    let title: String?
    let items: [ReplyCardChecklistItem]

    /// The same checklist with one item ticked or unticked (the user's own
    /// click on a card on screen); an index past the end changes nothing.
    func togglingItem(atIndex itemIndex: Int) -> ReplyCardChecklist {
        guard items.indices.contains(itemIndex) else { return self }
        var toggledItems = items
        let toggledItem = items[itemIndex]
        toggledItems[itemIndex] = ReplyCardChecklistItem(id: toggledItem.id, text: toggledItem.text, isDone: !toggledItem.isDone)
        return ReplyCardChecklist(title: title, items: toggledItems)
    }
}

nonisolated struct ReplyCardTable: Equatable, Sendable, Codable {
    let title: String?
    let columns: [ReplyCardScalar]
    /// Every row has exactly one cell per column (short rows are padded
    /// with empty cells when parsed).
    let rows: [[ReplyCardScalar]]
}

nonisolated struct ReplyCardChartSeries: Equatable, Sendable, Codable {
    let name: String?
    /// One value per label of the chart, in the labels' order, each within
    /// ±`ReplyCardLimits.largestChartValue`.
    let values: [Double]
}

nonisolated struct ReplyCardChart: Equatable, Sendable, Codable {
    enum Style: String, Equatable, Sendable, Codable {
        case bar
        case line
    }

    let title: String?
    let style: Style
    /// The value axis's title ("people", "$"), when the Elf gave one.
    let valueAxisTitle: String?
    /// The category axis, in order; no two labels read the same.
    let labels: [ReplyCardScalar]
    let series: [ReplyCardChartSeries]

    enum CodingKeys: String, CodingKey {
        case title
        case style
        case valueAxisTitle = "unit"
        case labels
        case series
    }
}

nonisolated struct ReplyCardFileEntry: Equatable, Sendable, Codable {
    /// As the Elf wrote it: a path in its own folder ("files/report.md") or
    /// the name of a file attached to the chat. Opened only through
    /// `ReplyCardFileLocator`, which asks `ElfHome`.
    let path: String
    let note: String?
}

nonisolated struct ReplyCardFiles: Equatable, Sendable, Codable {
    let title: String?
    let files: [ReplyCardFileEntry]
}

nonisolated struct ReplyCardQuestion: Equatable, Sendable, Codable {
    let question: String
    let options: [String]
}

nonisolated struct ReplyCardSourceEntry: Equatable, Sendable, Codable {
    let title: String?
    /// Shown as text; opened only through `ReplyCardSourceLink` when clicked.
    let address: String
    let note: String?

    enum CodingKeys: String, CodingKey {
        case title
        case address = "url"
        case note
    }
}

nonisolated struct ReplyCardSources: Equatable, Sendable, Codable {
    let sources: [ReplyCardSourceEntry]
}

/// A picture from a file: one in the speaking Elf's folder or among the
/// chat's attachments, found only through `ReplyCardFileLocator` (which asks
/// `ElfHome`). Never an address: nothing is fetched for a card.
nonisolated struct ReplyCardImage: Equatable, Sendable, Codable {
    let title: String?
    /// As the Elf wrote it ("files/chart.png").
    let path: String
    let note: String?
}

/// A card. Codable as `{"kind": "table", "card": {…}}` for anything that
/// stores cards (a task's result page); `ReplyCardWriter` writes one back as
/// the fenced block an Elf writes.
nonisolated enum ReplyCard: Equatable, Sendable, Codable {
    case plan(ReplyCardPlan)
    case checklist(ReplyCardChecklist)
    case table(ReplyCardTable)
    case chart(ReplyCardChart)
    case files(ReplyCardFiles)
    case question(ReplyCardQuestion)
    case source(ReplyCardSources)
    case image(ReplyCardImage)

    var kind: ReplyCardKind {
        switch self {
        case .plan: return .plan
        case .checklist: return .checklist
        case .table: return .table
        case .chart: return .chart
        case .files: return .files
        case .question: return .question
        case .source: return .source
        case .image: return .image
        }
    }

    /// The title the Elf gave the card, if any.
    var title: String? {
        switch self {
        case let .plan(plan): return plan.title
        case let .checklist(checklist): return checklist.title
        case let .table(table): return table.title
        case let .chart(chart): return chart.title
        case let .files(files): return files.title
        case let .image(image): return image.title
        case .question, .source: return nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case card
    }

    init(from decoder: Decoder) throws {
        let cardContainer = try decoder.container(keyedBy: CodingKeys.self)
        switch try cardContainer.decode(ReplyCardKind.self, forKey: .kind) {
        case .plan: self = .plan(try cardContainer.decode(ReplyCardPlan.self, forKey: .card))
        case .checklist: self = .checklist(try cardContainer.decode(ReplyCardChecklist.self, forKey: .card))
        case .table: self = .table(try cardContainer.decode(ReplyCardTable.self, forKey: .card))
        case .chart: self = .chart(try cardContainer.decode(ReplyCardChart.self, forKey: .card))
        case .files: self = .files(try cardContainer.decode(ReplyCardFiles.self, forKey: .card))
        case .question: self = .question(try cardContainer.decode(ReplyCardQuestion.self, forKey: .card))
        case .source: self = .source(try cardContainer.decode(ReplyCardSources.self, forKey: .card))
        case .image: self = .image(try cardContainer.decode(ReplyCardImage.self, forKey: .card))
        }
    }

    func encode(to encoder: Encoder) throws {
        var cardContainer = encoder.container(keyedBy: CodingKeys.self)
        try cardContainer.encode(kind, forKey: .kind)
        switch self {
        case let .plan(plan): try cardContainer.encode(plan, forKey: .card)
        case let .checklist(checklist): try cardContainer.encode(checklist, forKey: .card)
        case let .table(table): try cardContainer.encode(table, forKey: .card)
        case let .chart(chart): try cardContainer.encode(chart, forKey: .card)
        case let .files(files): try cardContainer.encode(files, forKey: .card)
        case let .question(question): try cardContainer.encode(question, forKey: .card)
        case let .source(sources): try cardContainer.encode(sources, forKey: .card)
        case let .image(image): try cardContainer.encode(image, forKey: .card)
        }
    }

    /// The card as plain text, for Copy: a table's cells separated by tabs
    /// so it pastes into a spreadsheet (a cell holding a tab, a line break
    /// or a quote is quoted), ticks written as [x] and [ ].
    var plainText: String {
        var plainLines: [String] = []
        switch self {
        case let .plan(plan):
            if let title = plan.title { plainLines.append(title) }
            for step in plan.steps {
                switch step.status {
                case .done: plainLines.append("[x] " + step.text)
                case .doing:
                    plainLines.append(String(localized: "[ ] \(step.text) (in progress)", comment: "Copied plan card: a step in progress."))
                case .todo: plainLines.append("[ ] " + step.text)
                }
            }
        case let .checklist(checklist):
            if let title = checklist.title { plainLines.append(title) }
            for item in checklist.items {
                plainLines.append((item.isDone ? "[x] " : "[ ] ") + item.text)
            }
        case let .table(table):
            if let title = table.title { plainLines.append(title) }
            plainLines.append(Self.tabSeparatedLine(table.columns.map(\.displayText)))
            for row in table.rows {
                plainLines.append(Self.tabSeparatedLine(row.map(\.displayText)))
            }
        case let .chart(chart):
            if let title = chart.title { plainLines.append(title) }
            plainLines.append(Self.tabSeparatedLine([""] + chart.seriesDisplayNames))
            for (labelIndex, label) in chart.labels.enumerated() {
                let valueTexts = chart.series.map { ReplyCardParser.text(forNumber: $0.values[labelIndex]) }
                plainLines.append(Self.tabSeparatedLine([label.displayText] + valueTexts))
            }
        case let .files(files):
            if let title = files.title { plainLines.append(title) }
            for fileEntry in files.files {
                plainLines.append(fileEntry.note.map { fileEntry.path + " — " + $0 } ?? fileEntry.path)
            }
        case let .question(question):
            plainLines.append(question.question)
            for option in question.options {
                plainLines.append("- " + option)
            }
        case let .source(sources):
            for source in sources.sources {
                var sourceLine = source.title.map { $0 + " — " + source.address } ?? source.address
                if let note = source.note { sourceLine += " (" + note + ")" }
                plainLines.append(sourceLine)
            }
        case let .image(image):
            if let title = image.title { plainLines.append(title) }
            plainLines.append(image.note.map { image.path + " — " + $0 } ?? image.path)
        }
        return plainLines.joined(separator: "\n")
    }

    /// Cells joined by tabs, a cell that holds a tab, a line break or a
    /// quote wrapped in quotes (its quotes doubled), as spreadsheets read it,
    /// so one cell never spills into the next column or row.
    static func tabSeparatedLine(_ cellTexts: [String]) -> String {
        cellTexts.map { cellText in
            let needsQuoting = cellText.contains { $0 == "\t" || $0 == "\"" || $0.isNewline }
            guard needsQuoting else { return cellText }
            return "\"" + cellText.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }.joined(separator: "\t")
    }
}

extension ReplyCardChart {
    /// A series the Elf didn't name, in the legend and when copied.
    nonisolated static let unnamedSeriesName = String(localized: "Value", comment: "Reply card chart: legend name of an unnamed series.")

    /// The labels as the chart shows them.
    nonisolated var labelTexts: [String] { labels.map(\.displayText) }

    /// One name per series, never the same twice ("Value", "Value 2"): the
    /// chart tells its series apart by name, so two alike would merge.
    nonisolated var seriesDisplayNames: [String] {
        var displayNames: [String] = []
        for seriesEntry in series {
            let baseName = seriesEntry.name ?? Self.unnamedSeriesName
            var displayName = baseName
            var repeatNumber = 2
            while displayNames.contains(displayName) {
                displayName = "\(baseName) \(repeatNumber)"
                repeatNumber += 1
            }
            displayNames.append(displayName)
        }
        return displayNames
    }
}

// MARK: - Writing a card back

/// A card as the fenced block an Elf writes: the fence naming its kind, its
/// object as one line of JSON (keys sorted), and the closing fence. Parsing
/// what it writes gives back the same card, so a card can be stored, changed
/// (a step ticked) and written into Markdown again.
nonisolated enum ReplyCardWriter {

    /// The card's object as one line of JSON.
    static func bodyJSON(for replyCard: ReplyCard) throws -> String {
        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bodyData: Data
        switch replyCard {
        case let .plan(plan): bodyData = try jsonEncoder.encode(plan)
        case let .checklist(checklist): bodyData = try jsonEncoder.encode(checklist)
        case let .table(table): bodyData = try jsonEncoder.encode(table)
        case let .chart(chart): bodyData = try jsonEncoder.encode(chart)
        case let .files(files): bodyData = try jsonEncoder.encode(files)
        case let .question(question): bodyData = try jsonEncoder.encode(question)
        case let .source(sources): bodyData = try jsonEncoder.encode(sources)
        case let .image(image): bodyData = try jsonEncoder.encode(image)
        }
        return String(decoding: bodyData, as: UTF8.self)
    }

    /// The fenced block: "```elfhub-table", the JSON, "```".
    static func fencedMarkdown(for replyCard: ReplyCard) throws -> String {
        "```" + replyCard.kind.fenceName + "\n" + (try bodyJSON(for: replyCard)) + "\n```"
    }
}

// MARK: - Limits

/// How much one card holds. A card is something to take in at a glance, and
/// a chart or grid much bigger than this is slow to draw and hard to read in
/// a chat column. Over a limit nothing is cut: the whole card shows as its
/// text instead, so every value the Elf wrote is still there.
nonisolated enum ReplyCardLimits {
    /// The JSON between the fences.
    static let maximumBodyCharacters = 40_000
    static let maximumTableColumns = 12
    static let maximumTableRows = 200
    /// One colour each from the design system's four chart series colours.
    static let maximumChartSeries = 4
    /// Labels on the category axis (each series has one value per label).
    static let maximumChartPoints = 120
    /// Steps of a plan, items of a checklist.
    static let maximumListItems = 50
    static let maximumFiles = 30
    static let maximumSources = 20
    static let maximumQuestionOptions = 8
    /// How deeply the JSON may nest (a card needs four levels). Deeper is
    /// refused before it is parsed, so no body can exhaust the parser.
    static let maximumNestingDepth = 32
    /// The largest chart value either way; a value past it is drawn at it.
    /// Beyond it an axis is unreadable and the number has no exact text.
    static let largestChartValue: Double = 1e15
}

// MARK: - Parsing

/// A reply split into what the chat draws: runs of markdown lines, and cards.
nonisolated enum ReplyMarkdownSegment: Equatable, Sendable {
    /// Lines drawn as markdown (`NotepadContentView`). A card that is
    /// malformed, over a limit or still streaming is one of these too: its
    /// text inside an ordinary ``` code block.
    case markdown(lines: [String])
    case card(ReplyCard)

    var isCard: Bool {
        if case .card = self { return true }
        return false
    }
}

/// A segment and a name for it that stays the same while the reply streams
/// (text is only ever added at the end): where it starts in the reply and
/// what it is. The chat draws segments by this name, so a card that becomes
/// whole is drawn fresh and the text before it is left alone.
nonisolated struct IdentifiedReplyMarkdownSegment: Identifiable, Equatable, Sendable {
    let id: String
    let segment: ReplyMarkdownSegment
}

/// A card block in a reply whose closing fence has arrived: its kind, and
/// its card when the JSON parses within the limits.
nonisolated struct ClosedReplyCardBlock: Equatable, Sendable {
    let kind: ReplyCardKind
    let replyCard: ReplyCard?
}

nonisolated enum ReplyCardParser {

    /// The reply's markdown and cards, in order. A card shows only once its
    /// closing fence has arrived and its JSON is whole and within the limits;
    /// until then (mid-stream) or otherwise, its text shows as plain code.
    /// An empty card shows nothing. Fences are read as the chat draws them:
    /// any line starting with ``` opens or closes a block, so a card fence
    /// inside an ordinary code block is never a card.
    static func segments(fromReplyMarkdown replyMarkdown: String) -> [ReplyMarkdownSegment] {
        identifiedSegments(fromReplyMarkdown: replyMarkdown).map(\.segment)
    }

    /// The same segments, each named by the line it starts on and its kind.
    static func identifiedSegments(fromReplyMarkdown replyMarkdown: String) -> [IdentifiedReplyMarkdownSegment] {
        var segments: [IdentifiedReplyMarkdownSegment] = []
        var pendingMarkdownLines: [String] = []
        var pendingMarkdownFirstLineIndex = 0
        var isInsideOrdinaryCodeBlock = false
        var openCardKind: ReplyCardKind?
        var openCardFirstLineIndex = 0
        var openCardBodyLines: [String] = []

        func flushPendingMarkdownLines() {
            let hasVisibleText = pendingMarkdownLines.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if hasVisibleText {
                segments.append(IdentifiedReplyMarkdownSegment(
                    id: "markdown@\(pendingMarkdownFirstLineIndex)",
                    segment: .markdown(lines: pendingMarkdownLines)
                ))
            }
            pendingMarkdownLines = []
        }

        func appendPendingMarkdownLine(_ markdownLine: String, lineIndex: Int) {
            if pendingMarkdownLines.isEmpty { pendingMarkdownFirstLineIndex = lineIndex }
            pendingMarkdownLines.append(markdownLine)
        }

        for (lineIndex, replyLine) in replyMarkdown.components(separatedBy: "\n").enumerated() {
            if let cardKind = openCardKind {
                if isFenceLine(replyLine) {
                    if let closedCardSegment = segment(forClosedCardOfKind: cardKind, bodyLines: openCardBodyLines) {
                        let segmentName = closedCardSegment.isCard ? "card" : "card-text"
                        segments.append(IdentifiedReplyMarkdownSegment(
                            id: "\(segmentName)@\(openCardFirstLineIndex)",
                            segment: closedCardSegment
                        ))
                    }
                    openCardKind = nil
                    openCardBodyLines = []
                } else {
                    openCardBodyLines.append(replyLine)
                }
                continue
            }

            if isInsideOrdinaryCodeBlock {
                appendPendingMarkdownLine(replyLine, lineIndex: lineIndex)
                if isFenceLine(replyLine) { isInsideOrdinaryCodeBlock = false }
                continue
            }

            if let cardKind = ReplyCardKind.kind(fromFenceOpeningLine: replyLine) {
                flushPendingMarkdownLines()
                openCardKind = cardKind
                openCardFirstLineIndex = lineIndex
                continue
            }

            if isFenceLine(replyLine) { isInsideOrdinaryCodeBlock = true }
            appendPendingMarkdownLine(replyLine, lineIndex: lineIndex)
        }

        // Still streaming (or the Elf never closed it): the text so far, as code.
        if openCardKind != nil, !isBlank(openCardBodyLines) {
            segments.append(IdentifiedReplyMarkdownSegment(
                id: "unclosed-card@\(openCardFirstLineIndex)",
                segment: .markdown(lines: ["```"] + openCardBodyLines)
            ))
        }
        flushPendingMarkdownLines()
        return segments
    }

    /// Each card block whose closing fence has arrived, in order, by the
    /// same fence rules as `identifiedSegments`, with its card when it
    /// parses (nil when it is empty, malformed or over a limit: the chat
    /// then shows it as text, or nothing). A spoken reply's mention of its
    /// card is decided from this (`StreamingReplyPresenter`).
    static func closedCardBlocks(fromReplyMarkdown replyMarkdown: String) -> [ClosedReplyCardBlock] {
        var closedBlocks: [ClosedReplyCardBlock] = []
        var isInsideOrdinaryCodeBlock = false
        var openCardKind: ReplyCardKind?
        var openCardBodyLines: [String] = []
        for replyLine in replyMarkdown.components(separatedBy: "\n") {
            if let cardKind = openCardKind {
                if isFenceLine(replyLine) {
                    let replyCard = isBlank(openCardBodyLines)
                        ? nil
                        : card(ofKind: cardKind, fromBody: openCardBodyLines.joined(separator: "\n"))
                    closedBlocks.append(ClosedReplyCardBlock(kind: cardKind, replyCard: replyCard))
                    openCardKind = nil
                    openCardBodyLines = []
                } else {
                    openCardBodyLines.append(replyLine)
                }
                continue
            }
            if isInsideOrdinaryCodeBlock {
                if isFenceLine(replyLine) { isInsideOrdinaryCodeBlock = false }
                continue
            }
            if let cardKind = ReplyCardKind.kind(fromFenceOpeningLine: replyLine) {
                openCardKind = cardKind
                continue
            }
            if isFenceLine(replyLine) { isInsideOrdinaryCodeBlock = true }
        }
        return closedBlocks
    }

    /// The reply with each card block (closed or still open, whether or not
    /// its JSON parses) replaced by its spoken mention, so a card's JSON
    /// never goes where only the words matter (the chat-title request).
    static func textWithCardsAsMentions(fromReplyMarkdown replyMarkdown: String, cardPlace: ReplyCardPlace = .chat) -> String {
        var keptLines: [String] = []
        var isInsideOrdinaryCodeBlock = false
        var isInsideCard = false
        for replyLine in replyMarkdown.components(separatedBy: "\n") {
            if isInsideCard {
                if isFenceLine(replyLine) { isInsideCard = false }
                continue
            }
            if isInsideOrdinaryCodeBlock {
                keptLines.append(replyLine)
                if isFenceLine(replyLine) { isInsideOrdinaryCodeBlock = false }
                continue
            }
            if let cardKind = ReplyCardKind.kind(fromFenceOpeningLine: replyLine) {
                keptLines.append(cardKind.spokenMention(shownIn: cardPlace.place(forCardOfKind: cardKind)))
                isInsideCard = true
                continue
            }
            if isFenceLine(replyLine) { isInsideOrdinaryCodeBlock = true }
            keptLines.append(replyLine)
        }
        return keptLines.joined(separator: "\n")
    }

    /// The card from the JSON between its fences, or nil when the JSON is
    /// malformed, the wrong shape, empty or over a limit.
    static func card(ofKind cardKind: ReplyCardKind, fromBody cardBody: String) -> ReplyCard? {
        guard cardBody.count <= ReplyCardLimits.maximumBodyCharacters,
              let bodyObject = jsonObject(fromBody: cardBody) else { return nil }
        switch cardKind {
        case .plan: return planCard(from: bodyObject).map(ReplyCard.plan)
        case .checklist: return checklistCard(from: bodyObject).map(ReplyCard.checklist)
        case .table: return tableCard(from: bodyObject).map(ReplyCard.table)
        case .chart: return chartCard(from: bodyObject).map(ReplyCard.chart)
        case .files: return filesCard(from: bodyObject).map(ReplyCard.files)
        case .question: return questionCard(from: bodyObject).map(ReplyCard.question)
        case .source: return sourcesCard(from: bodyObject).map(ReplyCard.source)
        case .image: return imageCard(from: bodyObject).map(ReplyCard.image)
        }
    }

    // MARK: Fences

    private static func isFenceLine(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("```")
    }

    private static func isBlank(_ lines: [String]) -> Bool {
        lines.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private static func segment(forClosedCardOfKind cardKind: ReplyCardKind, bodyLines: [String]) -> ReplyMarkdownSegment? {
        guard !isBlank(bodyLines) else { return nil }
        if let replyCard = card(ofKind: cardKind, fromBody: bodyLines.joined(separator: "\n")) {
            return .card(replyCard)
        }
        return .markdown(lines: ["```"] + bodyLines + ["```"])
    }

    // MARK: JSON

    /// JSON5 is accepted (trailing commas, comments, single quotes), since
    /// those are the slips models make most; the result must be an object.
    private static func jsonObject(fromBody cardBody: String) -> [String: Any]? {
        guard nestingDepthIsWithinLimit(cardBody),
              let parsedValue = try? JSONSerialization.jsonObject(with: Data(cardBody.utf8), options: [.json5Allowed]) else {
            return nil
        }
        return parsedValue as? [String: Any]
    }

    /// Whether no list or object in the body nests deeper than the limit.
    /// Brackets inside strings (either quote) and comments don't count.
    static func nestingDepthIsWithinLimit(_ cardBody: String) -> Bool {
        enum ScanState {
            case outsideStrings
            case insideString(quote: UInt8, isEscaped: Bool)
            case insideLineComment
            case insideBlockComment(sawStar: Bool)
        }
        let slash = UInt8(ascii: "/")
        let star = UInt8(ascii: "*")
        let backslash = UInt8(ascii: "\\")
        var scanState = ScanState.outsideStrings
        var nestingDepth = 0
        var previousByte: UInt8 = 0
        for byte in cardBody.utf8 {
            switch scanState {
            case let .insideString(quote, isEscaped):
                if isEscaped {
                    scanState = .insideString(quote: quote, isEscaped: false)
                } else if byte == backslash {
                    scanState = .insideString(quote: quote, isEscaped: true)
                } else if byte == quote {
                    scanState = .outsideStrings
                }
            case .insideLineComment:
                if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") { scanState = .outsideStrings }
            case let .insideBlockComment(sawStar):
                if sawStar && byte == slash {
                    scanState = .outsideStrings
                } else {
                    scanState = .insideBlockComment(sawStar: byte == star)
                }
            case .outsideStrings:
                if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    scanState = .insideString(quote: byte, isEscaped: false)
                } else if previousByte == slash && byte == slash {
                    scanState = .insideLineComment
                } else if previousByte == slash && byte == star {
                    scanState = .insideBlockComment(sawStar: false)
                } else if byte == UInt8(ascii: "[") || byte == UInt8(ascii: "{") {
                    nestingDepth += 1
                    if nestingDepth > ReplyCardLimits.maximumNestingDepth { return false }
                } else if byte == UInt8(ascii: "]") || byte == UInt8(ascii: "}") {
                    nestingDepth -= 1
                }
            }
            // A slash that opened a comment can't also start the next one.
            if case .outsideStrings = scanState { previousByte = byte } else { previousByte = 0 }
        }
        return true
    }

    /// Trimmed text, nil when missing, empty or not text.
    private static func nonEmptyText(_ jsonValue: Any?) -> String? {
        guard let text = jsonValue as? String else { return nil }
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedText.isEmpty ? nil : trimmedText
    }

    private static func isJSONBool(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    /// A number written without a needless ".0" (3, 4.5).
    static func text(forNumber number: Double) -> String {
        if number.rounded() == number, abs(number) < 1e15 {
            return String(Int64(number))
        }
        return String(number)
    }

    /// A table cell, column heading or chart label, kept as written: text,
    /// a finite number, a yes/no, or empty for null; nil for anything else
    /// (a list or an object).
    private static func scalarValue(_ jsonValue: Any) -> ReplyCardScalar? {
        if let text = jsonValue as? String { return .text(text) }
        if jsonValue is NSNull { return .empty }
        if let number = jsonValue as? NSNumber {
            if isJSONBool(number) { return .yesOrNo(number.boolValue) }
            guard number.doubleValue.isFinite else { return nil }
            return .number(number.doubleValue)
        }
        return nil
    }

    /// An item's own name as the Elf wrote it: text, or a whole number
    /// (kept as its text). Nil when it gave none.
    private static func itemIdentifier(from itemObject: [String: Any]) -> String? {
        if let identifierText = nonEmptyText(itemObject["id"]) { return identifierText }
        if let identifierNumber = itemObject["id"] as? NSNumber,
           !isJSONBool(identifierNumber),
           identifierNumber.doubleValue.isFinite,
           identifierNumber.doubleValue.rounded() == identifierNumber.doubleValue {
            return text(forNumber: identifierNumber.doubleValue)
        }
        return nil
    }

    /// Ids name items for later updates, so two items may not share one.
    private static func hasRepeatedIdentifiers(_ identifiers: [String?]) -> Bool {
        let givenIdentifiers = identifiers.compactMap { $0 }
        return Set(givenIdentifiers).count != givenIdentifiers.count
    }

    /// A chart value: a finite number, or text that reads as one ("140"),
    /// held within ±`ReplyCardLimits.largestChartValue`.
    private static func chartValue(_ jsonValue: Any) -> Double? {
        var parsedValue: Double?
        if let number = jsonValue as? NSNumber, !isJSONBool(number) {
            parsedValue = number.doubleValue
        } else if let text = jsonValue as? String {
            parsedValue = Double(text.trimmingCharacters(in: .whitespaces))
        }
        guard let parsedValue, parsedValue.isFinite else { return nil }
        return min(max(parsedValue, -ReplyCardLimits.largestChartValue), ReplyCardLimits.largestChartValue)
    }

    // MARK: Kinds

    private static func planCard(from bodyObject: [String: Any]) -> ReplyCardPlan? {
        guard let stepValues = bodyObject["steps"] as? [Any],
              !stepValues.isEmpty,
              stepValues.count <= ReplyCardLimits.maximumListItems else { return nil }
        var steps: [ReplyCardPlanStep] = []
        for stepValue in stepValues {
            if let stepText = nonEmptyText(stepValue) {
                steps.append(ReplyCardPlanStep(text: stepText, status: .todo))
                continue
            }
            guard let stepObject = stepValue as? [String: Any],
                  let stepText = nonEmptyText(stepObject["text"]) else { return nil }
            steps.append(ReplyCardPlanStep(
                id: itemIdentifier(from: stepObject),
                text: stepText,
                status: planStepStatus(from: stepObject)
            ))
        }
        guard !hasRepeatedIdentifiers(steps.map(\.id)) else { return nil }
        return ReplyCardPlan(title: nonEmptyText(bodyObject["title"]), steps: steps)
    }

    /// "done" / "doing" / "todo", with the few other words models use for
    /// them; `"done": true` also ticks a step. Anything else is still to do.
    private static func planStepStatus(from stepObject: [String: Any]) -> ReplyCardPlanStep.Status {
        if let doneFlag = stepObject["done"] as? NSNumber, isJSONBool(doneFlag), doneFlag.boolValue {
            return .done
        }
        let statusWord = (nonEmptyText(stepObject["status"]) ?? "").lowercased()
        switch statusWord {
        case "done", "complete", "completed", "finished":
            return .done
        case "doing", "in progress", "in_progress", "working", "current", "active":
            return .doing
        default:
            return .todo
        }
    }

    private static func checklistCard(from bodyObject: [String: Any]) -> ReplyCardChecklist? {
        guard let itemValues = bodyObject["items"] as? [Any],
              !itemValues.isEmpty,
              itemValues.count <= ReplyCardLimits.maximumListItems else { return nil }
        var items: [ReplyCardChecklistItem] = []
        for itemValue in itemValues {
            if let itemText = nonEmptyText(itemValue) {
                items.append(ReplyCardChecklistItem(text: itemText, isDone: false))
                continue
            }
            guard let itemObject = itemValue as? [String: Any],
                  let itemText = nonEmptyText(itemObject["text"]) else { return nil }
            let doneFlag = itemObject["done"] as? NSNumber
            let isDone = doneFlag.map { isJSONBool($0) && $0.boolValue } ?? false
            items.append(ReplyCardChecklistItem(id: itemIdentifier(from: itemObject), text: itemText, isDone: isDone))
        }
        guard !hasRepeatedIdentifiers(items.map(\.id)) else { return nil }
        return ReplyCardChecklist(title: nonEmptyText(bodyObject["title"]), items: items)
    }

    private static func tableCard(from bodyObject: [String: Any]) -> ReplyCardTable? {
        guard let columnValues = bodyObject["columns"] as? [Any],
              !columnValues.isEmpty,
              columnValues.count <= ReplyCardLimits.maximumTableColumns,
              let rowValues = bodyObject["rows"] as? [Any],
              rowValues.count <= ReplyCardLimits.maximumTableRows else { return nil }
        let columns = columnValues.compactMap(scalarValue)
        guard columns.count == columnValues.count else { return nil }

        var rows: [[ReplyCardScalar]] = []
        for rowValue in rowValues {
            guard let cellValues = rowValue as? [Any], cellValues.count <= columns.count else { return nil }
            let cells = cellValues.compactMap(scalarValue)
            guard cells.count == cellValues.count else { return nil }
            rows.append(cells + Array(repeating: ReplyCardScalar.empty, count: columns.count - cells.count))
        }
        return ReplyCardTable(title: nonEmptyText(bodyObject["title"]), columns: columns, rows: rows)
    }

    private static func chartCard(from bodyObject: [String: Any]) -> ReplyCardChart? {
        guard let labelValues = bodyObject["labels"] as? [Any],
              !labelValues.isEmpty,
              labelValues.count <= ReplyCardLimits.maximumChartPoints,
              let seriesValues = bodyObject["series"] as? [Any],
              !seriesValues.isEmpty,
              seriesValues.count <= ReplyCardLimits.maximumChartSeries else { return nil }
        let labels = labelValues.compactMap(scalarValue)
        // Swift Charts would merge two bars with the same label into one.
        let labelTexts = labels.map(\.displayText)
        guard labels.count == labelValues.count, Set(labelTexts).count == labelTexts.count else { return nil }

        var series: [ReplyCardChartSeries] = []
        for seriesValue in seriesValues {
            guard let seriesObject = seriesValue as? [String: Any],
                  let pointValues = seriesObject["values"] as? [Any],
                  pointValues.count == labels.count else { return nil }
            let values = pointValues.compactMap(chartValue)
            guard values.count == pointValues.count else { return nil }
            series.append(ReplyCardChartSeries(name: nonEmptyText(seriesObject["name"]), values: values))
        }
        let style: ReplyCardChart.Style = (nonEmptyText(bodyObject["style"])?.lowercased() == "line") ? .line : .bar
        return ReplyCardChart(
            title: nonEmptyText(bodyObject["title"]),
            style: style,
            valueAxisTitle: nonEmptyText(bodyObject["unit"]),
            labels: labels,
            series: series
        )
    }

    private static func filesCard(from bodyObject: [String: Any]) -> ReplyCardFiles? {
        guard let fileValues = bodyObject["files"] as? [Any],
              !fileValues.isEmpty,
              fileValues.count <= ReplyCardLimits.maximumFiles else { return nil }
        var fileEntries: [ReplyCardFileEntry] = []
        for fileValue in fileValues {
            if let filePath = nonEmptyText(fileValue) {
                fileEntries.append(ReplyCardFileEntry(path: filePath, note: nil))
                continue
            }
            guard let fileObject = fileValue as? [String: Any],
                  let filePath = nonEmptyText(fileObject["path"]) else { return nil }
            fileEntries.append(ReplyCardFileEntry(path: filePath, note: nonEmptyText(fileObject["note"])))
        }
        return ReplyCardFiles(title: nonEmptyText(bodyObject["title"]), files: fileEntries)
    }

    private static func questionCard(from bodyObject: [String: Any]) -> ReplyCardQuestion? {
        guard let questionText = nonEmptyText(bodyObject["question"]) else { return nil }
        let optionValues = bodyObject["options"] as? [Any] ?? []
        guard optionValues.count <= ReplyCardLimits.maximumQuestionOptions else { return nil }
        let options = optionValues.compactMap(nonEmptyText)
        guard options.count == optionValues.count else { return nil }
        return ReplyCardQuestion(question: questionText, options: options)
    }

    /// `{"sources": [...]}`, or one source written as the object itself.
    private static func sourcesCard(from bodyObject: [String: Any]) -> ReplyCardSources? {
        let sourceValues: [Any]
        if let listedSourceValues = bodyObject["sources"] as? [Any] {
            sourceValues = listedSourceValues
        } else {
            sourceValues = [bodyObject]
        }
        guard !sourceValues.isEmpty, sourceValues.count <= ReplyCardLimits.maximumSources else { return nil }
        var sources: [ReplyCardSourceEntry] = []
        for sourceValue in sourceValues {
            guard let sourceObject = sourceValue as? [String: Any],
                  let address = nonEmptyText(sourceObject["url"]) else { return nil }
            sources.append(ReplyCardSourceEntry(
                title: nonEmptyText(sourceObject["title"]),
                address: address,
                note: nonEmptyText(sourceObject["note"])
            ))
        }
        return ReplyCardSources(sources: sources)
    }

    /// `{"path": "files/chart.png", "title": …, "note": …}`; the path is
    /// required and checked only when the card is shown.
    private static func imageCard(from bodyObject: [String: Any]) -> ReplyCardImage? {
        guard let imagePath = nonEmptyText(bodyObject["path"]) else { return nil }
        return ReplyCardImage(
            title: nonEmptyText(bodyObject["title"]),
            path: imagePath,
            note: nonEmptyText(bodyObject["note"])
        )
    }
}

// MARK: - What a files card may open

/// Where a reply's files card may find files: the folder of the Elf that
/// wrote it, and the files attached to questions in the card's own chat. A
/// files card names files by the paths an Elf wrote, which may come from
/// outside content, so only `ElfHome` judges a path (by the Elf file tools'
/// own rules, from the disk as it is when asked), and an attachment is named
/// only as `attachment:<its name as the model reads it>`, matched exactly
/// and only when one file in the chat has that name; anything else shows as
/// plain text. It holds no answers: the card asks when it appears and again
/// at a click.
nonisolated struct ReplyCardFileLocator: Equatable, Sendable {
    let elfHome: ElfHome?
    /// The card's own chat's attachments, from `ChatAttachmentStore`.
    let chatAttachments: [ReplyCardChatAttachment]

    /// How a card names one of the chat's attachments.
    static let attachmentCardPathPrefix = "attachment:"

    static let none = ReplyCardFileLocator(elfHome: nil)

    init(elf: Elf?, chatAttachments: [ReplyCardChatAttachment] = []) {
        self.init(elfHome: elf?.home, chatAttachments: chatAttachments)
    }

    init(elfHome: ElfHome?, chatAttachments: [ReplyCardChatAttachment] = []) {
        self.elfHome = elfHome
        self.chatAttachments = chatAttachments
    }

    /// The file a card path names, if the chat may reach it now.
    func reachableFile(forCardPath cardPath: String) -> ElfHomeReplyCardFile? {
        reachableFileAndOrigin(forCardPath: cardPath)?.file
    }

    /// A picture card's file, read now, when it is a picture the chat may
    /// reach (by the same rules as a files card) and `ElfHome` reads it as
    /// one. Only ever a file: an address is a path that doesn't exist.
    func reachableImage(forCardPath cardPath: String) -> ReplyCardReachableImage? {
        if let attachmentName = Self.attachmentName(inCardPath: cardPath) {
            guard let chatAttachment = uniqueChatAttachment(named: attachmentName) else { return nil }
            return Self.reachableImage(of: chatAttachment)
        }
        guard let elfHome,
              let reachableFile = elfHome.replyCardFile(forCardPath: cardPath),
              let readImage = ElfHome.replyCardImage(of: reachableFile),
              let displayPath = ElfHome.replyCardDisplayPath(of: reachableFile, insideFolder: elfHome.directory) else { return nil }
        return ReplyCardReachableImage(
            imageData: readImage.imageData,
            fileVersion: readImage.fileVersion,
            origin: .elfFolder,
            displayPath: displayPath
        )
    }

    private func reachableFileAndOrigin(forCardPath cardPath: String) -> (file: ElfHomeReplyCardFile, origin: ReplyCardImageOrigin)? {
        if let attachmentName = Self.attachmentName(inCardPath: cardPath) {
            guard let chatAttachment = uniqueChatAttachment(named: attachmentName) else { return nil }
            return ElfHome.replyCardFile(ofChatAttachment: chatAttachment).map { ($0, .chatAttachments) }
        }
        if let elfHome, let fileInHome = elfHome.replyCardFile(forCardPath: cardPath) {
            return (fileInHome, .elfFolder)
        }
        return nil
    }

    /// The one attachment in the chat with exactly this name; nil when none
    /// has it or several do (the card can't tell which, so it shows text).
    private func uniqueChatAttachment(named attachmentName: String) -> ReplyCardChatAttachment? {
        let matchingAttachments = chatAttachments.filter { $0.modelFacingName == attachmentName }
        return matchingAttachments.count == 1 ? matchingAttachments.first : nil
    }

    /// A picture attachment: from memory as the user sent it, or its saved
    /// copy read by `ElfHome`'s picture rules.
    private static func reachableImage(of chatAttachment: ReplyCardChatAttachment) -> ReplyCardReachableImage? {
        switch chatAttachment.location {
        case let .savedFile(savedFileURL):
            guard savedFileURL.isFileURL,
                  let savedFile = ElfHome.replyCardFile(ofChatAttachment: chatAttachment),
                  let readImage = ElfHome.replyCardImage(of: savedFile) else { return nil }
            return ReplyCardReachableImage(
                imageData: readImage.imageData,
                fileVersion: readImage.fileVersion,
                origin: .chatAttachments,
                displayPath: chatAttachment.modelFacingName
            )
        case let .keptInMemory(bytes, _):
            let imageData = bytes.data
            guard !imageData.isEmpty,
                  imageData.count <= ElfHome.maximumReplyCardImageByteCount,
                  ReplyCardPictureDecoder.isPictureItMayDecode(imageData) else { return nil }
            return ReplyCardReachableImage(
                imageData: imageData,
                // Bytes in memory never change: one version per attachment.
                fileVersion: ReplyCardImageFileVersion(
                    filePath: "attachment-in-memory:\(chatAttachment.identifier.uuidString)",
                    modificationDate: .distantPast,
                    byteCount: imageData.count
                ),
                origin: .chatAttachments,
                displayPath: chatAttachment.modelFacingName
            )
        }
    }

    /// The name after the attachment prefix, or nil when the path has none
    /// (then it's a path in the Elf's folder, never an attachment).
    static func attachmentName(inCardPath cardPath: String) -> String? {
        let trimmedPath = cardPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedPath.hasPrefix(attachmentCardPathPrefix) else { return nil }
        return String(trimmedPath.dropFirst(attachmentCardPathPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The page a card path names, when it is an .html page in the speaking
    /// Elf's own folder that may open inside elfhub (ElfPageSandboxView).
    /// Never one among the chat's attachments: those aren't the Elf's pages.
    func elfPage(forCardPath cardPath: String) -> ElfPageLocation? {
        guard Self.attachmentName(inCardPath: cardPath) == nil else { return nil }
        return elfHome?.elfPage(forPath: cardPath)
    }
}

/// One file attached to a question in a reply card's own chat, as
/// `ChatAttachmentStore` has it: by the name the model reads, and where its
/// bytes are (the saved copy beside the chat, or memory while chats aren't
/// saved). Never a folder.
nonisolated struct ReplyCardChatAttachment: Equatable, Sendable {
    let identifier: UUID
    let modelFacingName: String
    let location: ReplyCardChatAttachmentLocation
}

nonisolated enum ReplyCardChatAttachmentLocation: Equatable, Sendable {
    /// The copy saved beside the chat.
    case savedFile(URL)
    /// Kept only for this session: its bytes, and the user's own original
    /// file when it came from one (a pasted picture has none).
    case keptInMemory(bytes: ReplyCardAttachmentBytes, originalFileURL: URL?)
}

/// An attachment's bytes held in memory, compared by identity so a card's
/// redraw never compares a file's bytes.
nonisolated final class ReplyCardAttachmentBytes: Equatable, Sendable {
    let data: Data

    init(data: Data) {
        self.data = data
    }

    static func == (lhs: ReplyCardAttachmentBytes, rhs: ReplyCardAttachmentBytes) -> Bool {
        lhs === rhs
    }
}

/// Where a picture card's file was found: the card says so under the
/// picture, from where the file really is, never from what the Elf wrote.
nonisolated enum ReplyCardImageOrigin: Equatable, Sendable {
    case elfFolder
    case chatAttachments
}

/// A picture card's file, read and ready to draw.
nonisolated struct ReplyCardReachableImage: Equatable, Sendable {
    let imageData: Data
    let fileVersion: ReplyCardImageFileVersion
    let origin: ReplyCardImageOrigin
    /// Where the file really is in its folder ("files/chart.png"), worked
    /// out from its resolved path, never the text the Elf wrote.
    let displayPath: String

    /// Said under the picture, beside `displayPath`.
    var originDescription: String {
        switch origin {
        case .elfFolder: return String(localized: "From this Elf's folder", comment: "Reply card picture: where the file is.")
        case .chatAttachments: return String(localized: "From this chat's attachments", comment: "Reply card picture: where the file is.")
        }
    }
}

/// Turns a picture card's bytes into a small image to draw, with ImageIO,
/// only for a plain raster picture (never a PDF, or anything else ImageIO
/// reads) whose size, read from its header before a pixel is decoded, is
/// within `maximumPixelCount`. Nothing is cached by ImageIO itself; the
/// thumbnail drawn is kept per version of the file instead.
nonisolated enum ReplyCardPictureDecoder {

    /// More pixels than any picture worth a glance: past this, a small file
    /// could still take gigabytes to decode.
    static let maximumPixelCount = 100_000_000

    /// The picture types a card draws, by ImageIO's type identifier: PNG,
    /// JPEG, HEIC/HEIF, GIF, TIFF, WebP and BMP.
    static let allowedImageTypeIdentifiers: Set<String> = [
        "public.png", "public.jpeg", "public.heic", "public.heif", "com.compuserve.gif",
        "public.tiff", "org.webmproject.webp", "com.microsoft.bmp",
    ]

    /// How many thumbnails are kept: a few cards' worth.
    private static let keptThumbnailCount = 32

    private static var imageSourceOptions: CFDictionary {
        [kCGImageSourceShouldCache: false] as CFDictionary
    }

    /// The picture's source when it may be decoded: an allowed raster type
    /// whose pixel count, read from its header, is within the limit.
    private static func imageSourceItMayDecode(from imageData: Data) -> CGImageSource? {
        guard let imageSource = CGImageSourceCreateWithData(imageData as CFData, imageSourceOptions),
              let imageTypeIdentifier = CGImageSourceGetType(imageSource) as String?,
              allowedImageTypeIdentifiers.contains(imageTypeIdentifier),
              CGImageSourceGetCount(imageSource) > 0,
              let imageProperties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, imageSourceOptions) as? [CFString: Any],
              let pixelWidth = imageProperties[kCGImagePropertyPixelWidth] as? Int,
              let pixelHeight = imageProperties[kCGImagePropertyPixelHeight] as? Int,
              pixelWidth > 0, pixelHeight > 0 else { return nil }
        let (pixelCount, pixelCountOverflowed) = pixelWidth.multipliedReportingOverflow(by: pixelHeight)
        guard !pixelCountOverflowed, pixelCount <= maximumPixelCount else { return nil }
        return imageSource
    }

    /// Whether `imageData` is a picture a card may decode (nothing decoded).
    static func isPictureItMayDecode(_ imageData: Data) -> Bool {
        imageSourceItMayDecode(from: imageData) != nil
    }

    /// A thumbnail at most `maximumPixelSize` on its long side, turned
    /// upright, decoded straight to that size (the whole picture never is).
    static func thumbnail(fromImageData imageData: Data, maximumPixelSize: Int) -> CGImage? {
        guard let imageSource = imageSourceItMayDecode(from: imageData) else { return nil }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        return CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbnailOptions as CFDictionary)
    }

    /// The thumbnail of a picture card's file, decoded once per version of
    /// the file (its path, modification date and size): a card drawn again
    /// draws the same one until the file changes.
    static func thumbnail(for reachableImage: ReplyCardReachableImage, maximumPixelSize: Int) -> CGImage? {
        let fileVersion = reachableImage.fileVersion
        let cacheKey = "\(maximumPixelSize)|\(fileVersion.byteCount)|\(fileVersion.modificationDate.timeIntervalSince1970)|\(fileVersion.filePath)" as NSString
        if let keptThumbnail = keptThumbnails.object(forKey: cacheKey) {
            return keptThumbnail.thumbnail
        }
        guard let thumbnail = thumbnail(fromImageData: reachableImage.imageData, maximumPixelSize: maximumPixelSize) else { return nil }
        keptThumbnails.setObject(KeptReplyCardThumbnail(thumbnail: thumbnail), forKey: cacheKey)
        return thumbnail
    }

    /// NSCache is safe to use from any thread; pictures are decoded off the
    /// main thread.
    nonisolated(unsafe) private static let keptThumbnails: NSCache<NSString, KeptReplyCardThumbnail> = {
        let thumbnailCache = NSCache<NSString, KeptReplyCardThumbnail>()
        thumbnailCache.countLimit = keptThumbnailCount
        return thumbnailCache
    }()
}

nonisolated private final class KeptReplyCardThumbnail {
    let thumbnail: CGImage

    init(thumbnail: CGImage) {
        self.thumbnail = thumbnail
    }
}

// MARK: - What a source card may open

/// A source card shows its address as text and fetches nothing (no favicon,
/// no preview). Only a web address opens, in the user's own browser, and
/// only when they click it. The host is shown in full and in ASCII
/// (punycode, "xn--pple-43d.com"), so a look-alike letter can't pass for
/// another site, and what is shown is exactly what opens.
nonisolated enum ReplyCardSourceLink {

    /// A web address as the card shows it: the host always whole, the rest
    /// (path, query, fragment) the only part that may be cut short.
    struct DisplayedAddress: Equatable, Sendable {
        /// Lowercase ASCII, with its port when it has one ("example.com:8443").
        let host: String
        /// "/notes?x=1", or empty for the site's front page.
        let pathAndQuery: String
    }

    /// The address that opens: http(s) only, with a host and no user name or
    /// password, its host lowercased and in punycode.
    static func openableURL(fromAddress address: String) -> URL? {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var addressComponents = URLComponents(string: trimmedAddress),
              let scheme = addressComponents.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let decodedHost = addressComponents.host, !decodedHost.isEmpty,
              addressComponents.user == nil,
              addressComponents.password == nil else { return nil }
        // Setting the decoded host back makes the URL write it in punycode
        // ("bücher.de", "xn--bcher-kva.de" and "b%C3%BCcher.de" all become
        // "xn--bcher-kva.de").
        addressComponents.host = decodedHost.lowercased()
        guard let openableURL = addressComponents.url,
              let asciiHost = openableURL.host(percentEncoded: true),
              !asciiHost.isEmpty,
              asciiHost.allSatisfy(\.isASCII),
              !asciiHost.contains("%") else { return nil }
        return openableURL
    }

    /// The host and the rest, as the card shows them; nil for anything that
    /// isn't a web address (shown exactly as written instead).
    static func displayedAddress(fromAddress address: String) -> DisplayedAddress? {
        guard let openableURL = openableURL(fromAddress: address),
              let openableComponents = URLComponents(url: openableURL, resolvingAgainstBaseURL: false),
              let asciiHost = openableURL.host(percentEncoded: true) else { return nil }
        var displayedHost = asciiHost.contains(":") ? "[" + asciiHost + "]" : asciiHost
        if let port = openableComponents.port { displayedHost += ":\(port)" }
        var pathAndQuery = openableComponents.percentEncodedPath
        if pathAndQuery == "/" { pathAndQuery = "" }
        if let query = openableComponents.percentEncodedQuery { pathAndQuery += "?" + query }
        if let fragment = openableComponents.percentEncodedFragment { pathAndQuery += "#" + fragment }
        return DisplayedAddress(host: displayedHost, pathAndQuery: pathAndQuery)
    }
}

// MARK: - Parsed once per version of a reply

/// A chat's replies split into segments, kept per message and per version
/// of its text, so a redraw (scrolling, hovering, another message streaming)
/// never parses a reply again; a streaming reply is parsed once per change.
final class ReplyCardSegmentsCache {

    private struct CachedSegments {
        let replyTextHash: Int
        let replyTextLength: Int
        let segments: [IdentifiedReplyMarkdownSegment]
    }

    /// More than a long chat shows; past it the cache starts over.
    static let maximumCachedReplyCount = 500

    private var cachedSegmentsByMessageIdentifier: [UUID: CachedSegments] = [:]

    /// How many times a reply was parsed (for tests).
    private(set) var parseCount = 0

    func segments(forMessageIdentifier messageIdentifier: UUID, replyMarkdown: String) -> [IdentifiedReplyMarkdownSegment] {
        let replyTextHash = replyMarkdown.hashValue
        if let cachedSegments = cachedSegmentsByMessageIdentifier[messageIdentifier],
           cachedSegments.replyTextHash == replyTextHash,
           cachedSegments.replyTextLength == replyMarkdown.utf8.count {
            return cachedSegments.segments
        }
        if cachedSegmentsByMessageIdentifier.count >= Self.maximumCachedReplyCount {
            cachedSegmentsByMessageIdentifier.removeAll()
        }
        let segments = ReplyCardParser.identifiedSegments(fromReplyMarkdown: replyMarkdown)
        parseCount += 1
        cachedSegmentsByMessageIdentifier[messageIdentifier] = CachedSegments(
            replyTextHash: replyTextHash,
            replyTextLength: replyMarkdown.utf8.count,
            segments: segments
        )
        return segments
    }
}
