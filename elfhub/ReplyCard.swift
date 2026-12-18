//
//  ReplyCard.swift
//  elfhub
//
//  Cards an Elf writes inside its markdown reply: a plan with ticks, a
//  checklist, a table, a chart, the files it made, a question, its sources.
//  Each card is a fenced block named for its kind (```elfhub-table) holding
//  one JSON object. This file is pure: the card kinds, the parser that
//  splits a reply into markdown and cards, the limits, and the two
//  decisions about what a card may reach (which files open, which addresses
//  open). The views are in ReplyCardViews.swift. Chat replies use the cards
//  today; a task's result page (W2) and cards on screen (S4) reuse them.
//

import Foundation
import UniformTypeIdentifiers

// MARK: - Kinds

nonisolated enum ReplyCardKind: String, CaseIterable, Equatable, Sendable {
    case plan
    case checklist
    case table
    case chart
    case files
    case question
    case source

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

    /// What the voice and the captions say in place of a card: its JSON is
    /// never read aloud.
    var spokenMention: String {
        switch self {
        case .plan: return "(the plan is in the chat)"
        case .checklist: return "(the checklist is in the chat)"
        case .table: return "(the table is in the chat)"
        case .chart: return "(the chart is in the chat)"
        case .files: return "(the files are listed in the chat)"
        case .question: return "(the question is in the chat)"
        case .source: return "(the sources are in the chat)"
        }
    }
}

// MARK: - Cards

nonisolated struct ReplyCardPlanStep: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case done
        case doing
        case todo
    }

    let text: String
    let status: Status
}

nonisolated struct ReplyCardPlan: Equatable, Sendable {
    let title: String?
    let steps: [ReplyCardPlanStep]
}

nonisolated struct ReplyCardChecklistItem: Equatable, Sendable {
    let text: String
    let isDone: Bool
}

nonisolated struct ReplyCardChecklist: Equatable, Sendable {
    let title: String?
    let items: [ReplyCardChecklistItem]
}

nonisolated struct ReplyCardTable: Equatable, Sendable {
    let title: String?
    let columns: [String]
    /// Every row has exactly one cell per column (short rows are padded
    /// with empty cells when parsed).
    let rows: [[String]]
}

nonisolated struct ReplyCardChartSeries: Equatable, Sendable {
    let name: String?
    /// One value per label of the chart, in the labels' order.
    let values: [Double]
}

nonisolated struct ReplyCardChart: Equatable, Sendable {
    enum Style: Equatable, Sendable {
        case bar
        case line
    }

    let title: String?
    let style: Style
    /// The value axis's title ("people", "$"), when the Elf gave one.
    let valueAxisTitle: String?
    /// The category axis, in order; no label appears twice.
    let labels: [String]
    let series: [ReplyCardChartSeries]
}

nonisolated struct ReplyCardFileEntry: Equatable, Sendable {
    /// As the Elf wrote it: a path in its own folder ("files/report.md") or
    /// the name of a file attached to the chat. Opened only through
    /// `ReplyCardFileAccess`.
    let path: String
    let note: String?
}

nonisolated struct ReplyCardFiles: Equatable, Sendable {
    let title: String?
    let files: [ReplyCardFileEntry]
}

nonisolated struct ReplyCardQuestion: Equatable, Sendable {
    let question: String
    let options: [String]
}

nonisolated struct ReplyCardSourceEntry: Equatable, Sendable {
    let title: String?
    /// Shown as text; opened only through `ReplyCardSourceLink` when clicked.
    let address: String
    let note: String?
}

nonisolated struct ReplyCardSources: Equatable, Sendable {
    let sources: [ReplyCardSourceEntry]
}

nonisolated enum ReplyCard: Equatable, Sendable {
    case plan(ReplyCardPlan)
    case checklist(ReplyCardChecklist)
    case table(ReplyCardTable)
    case chart(ReplyCardChart)
    case files(ReplyCardFiles)
    case question(ReplyCardQuestion)
    case source(ReplyCardSources)

    var kind: ReplyCardKind {
        switch self {
        case .plan: return .plan
        case .checklist: return .checklist
        case .table: return .table
        case .chart: return .chart
        case .files: return .files
        case .question: return .question
        case .source: return .source
        }
    }

    /// The card as plain text, for Copy: a table's cells separated by tabs
    /// so it pastes into a spreadsheet, ticks written as [x] and [ ].
    var plainText: String {
        var plainLines: [String] = []
        switch self {
        case let .plan(plan):
            if let title = plan.title { plainLines.append(title) }
            for step in plan.steps {
                switch step.status {
                case .done: plainLines.append("[x] " + step.text)
                case .doing: plainLines.append("[ ] " + step.text + " (in progress)")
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
            plainLines.append(table.columns.joined(separator: "\t"))
            for row in table.rows {
                plainLines.append(row.joined(separator: "\t"))
            }
        case let .chart(chart):
            if let title = chart.title { plainLines.append(title) }
            plainLines.append("\t" + chart.seriesDisplayNames.joined(separator: "\t"))
            for (labelIndex, label) in chart.labels.enumerated() {
                let valueTexts = chart.series.map { ReplyCardParser.text(forNumber: $0.values[labelIndex]) }
                plainLines.append(([label] + valueTexts).joined(separator: "\t"))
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
        }
        return plainLines.joined(separator: "\n")
    }
}

extension ReplyCardChart {
    /// A series the Elf didn't name, in the legend and when copied.
    nonisolated static let unnamedSeriesName = "Value"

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
}

// MARK: - Parsing

/// A reply split into what the chat draws: runs of markdown lines, and cards.
nonisolated enum ReplyMarkdownSegment: Equatable, Sendable {
    /// Lines drawn as markdown (`NotepadContentView`). A card that is
    /// malformed, over a limit or still streaming is one of these too: its
    /// text inside an ordinary ``` code block.
    case markdown(lines: [String])
    case card(ReplyCard)
}

nonisolated enum ReplyCardParser {

    /// The reply's markdown and cards, in order. A card shows only once its
    /// closing fence has arrived and its JSON is whole and within the limits;
    /// until then (mid-stream) or otherwise, its text shows as plain code.
    /// An empty card shows nothing. Fences are read as the chat draws them:
    /// any line starting with ``` opens or closes a block, so a card fence
    /// inside an ordinary code block is never a card.
    static func segments(fromReplyMarkdown replyMarkdown: String) -> [ReplyMarkdownSegment] {
        var segments: [ReplyMarkdownSegment] = []
        var pendingMarkdownLines: [String] = []
        var isInsideOrdinaryCodeBlock = false
        var openCardKind: ReplyCardKind?
        var openCardBodyLines: [String] = []

        func flushPendingMarkdownLines() {
            let hasVisibleText = pendingMarkdownLines.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if hasVisibleText {
                segments.append(.markdown(lines: pendingMarkdownLines))
            }
            pendingMarkdownLines = []
        }

        for replyLine in replyMarkdown.components(separatedBy: "\n") {
            if let cardKind = openCardKind {
                if isFenceLine(replyLine) {
                    if let closedCardSegment = segment(forClosedCardOfKind: cardKind, bodyLines: openCardBodyLines) {
                        segments.append(closedCardSegment)
                    }
                    openCardKind = nil
                    openCardBodyLines = []
                } else {
                    openCardBodyLines.append(replyLine)
                }
                continue
            }

            if isInsideOrdinaryCodeBlock {
                pendingMarkdownLines.append(replyLine)
                if isFenceLine(replyLine) { isInsideOrdinaryCodeBlock = false }
                continue
            }

            if let cardKind = ReplyCardKind.kind(fromFenceOpeningLine: replyLine) {
                flushPendingMarkdownLines()
                openCardKind = cardKind
                continue
            }

            if isFenceLine(replyLine) { isInsideOrdinaryCodeBlock = true }
            pendingMarkdownLines.append(replyLine)
        }

        // Still streaming (or the Elf never closed it): the text so far, as code.
        if openCardKind != nil, !isBlank(openCardBodyLines) {
            segments.append(.markdown(lines: ["```"] + openCardBodyLines))
        }
        flushPendingMarkdownLines()
        return segments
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
        guard let parsedValue = try? JSONSerialization.jsonObject(with: Data(cardBody.utf8), options: [.json5Allowed]) else {
            return nil
        }
        return parsedValue as? [String: Any]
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

    /// A table cell: text, a number or a yes/no as text, an empty cell for
    /// null; nil for anything else (a list or an object).
    private static func cellText(_ jsonValue: Any) -> String? {
        if let text = jsonValue as? String { return text }
        if jsonValue is NSNull { return "" }
        if let number = jsonValue as? NSNumber {
            if isJSONBool(number) { return number.boolValue ? "Yes" : "No" }
            return text(forNumber: number.doubleValue)
        }
        return nil
    }

    /// A chart value: a finite number, or text that reads as one ("140").
    private static func chartValue(_ jsonValue: Any) -> Double? {
        var parsedValue: Double?
        if let number = jsonValue as? NSNumber, !isJSONBool(number) {
            parsedValue = number.doubleValue
        } else if let text = jsonValue as? String {
            parsedValue = Double(text.trimmingCharacters(in: .whitespaces))
        }
        guard let parsedValue, parsedValue.isFinite else { return nil }
        return parsedValue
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
            steps.append(ReplyCardPlanStep(text: stepText, status: planStepStatus(from: stepObject)))
        }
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
            items.append(ReplyCardChecklistItem(text: itemText, isDone: isDone))
        }
        return ReplyCardChecklist(title: nonEmptyText(bodyObject["title"]), items: items)
    }

    private static func tableCard(from bodyObject: [String: Any]) -> ReplyCardTable? {
        guard let columnValues = bodyObject["columns"] as? [Any],
              !columnValues.isEmpty,
              columnValues.count <= ReplyCardLimits.maximumTableColumns,
              let rowValues = bodyObject["rows"] as? [Any],
              rowValues.count <= ReplyCardLimits.maximumTableRows else { return nil }
        let columns = columnValues.compactMap(cellText)
        guard columns.count == columnValues.count else { return nil }

        var rows: [[String]] = []
        for rowValue in rowValues {
            guard let cellValues = rowValue as? [Any], cellValues.count <= columns.count else { return nil }
            let cells = cellValues.compactMap(cellText)
            guard cells.count == cellValues.count else { return nil }
            rows.append(cells + Array(repeating: "", count: columns.count - cells.count))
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
        let labels = labelValues.compactMap(cellText)
        // Swift Charts would merge two bars with the same label into one.
        guard labels.count == labelValues.count, Set(labels).count == labels.count else { return nil }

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
}

// MARK: - What a files card may open

/// A files card names files by the paths an Elf wrote, which may come from
/// outside content. Only a file inside the Elf's own folder (by the same
/// rules as its file tools: no absolute paths, no "..", no link leading out,
/// none of the app's own files) or among the chat's attachments is ever
/// opened or shown in Finder; any other path shows as plain text.
nonisolated enum ReplyCardFileAccess {

    static func allowedFileURL(forCardPath cardPath: String, elfHome: ElfHome?, attachmentsFolderURL: URL?) -> URL? {
        let trimmedPath = cardPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return nil }
        if let elfHome,
           let fileURLInHome = try? elfHome.resolvedURLForElfTool(trimmedPath, access: .read),
           FileManager.default.fileExists(atPath: fileURLInHome.path) {
            return fileURLInHome
        }
        if let attachmentsFolderURL,
           let attachedFileURL = fileURL(forRelativePath: trimmedPath, insideFolder: attachmentsFolderURL),
           FileManager.default.fileExists(atPath: attachedFileURL.path) {
            return attachedFileURL
        }
        return nil
    }

    /// The same containment as `ElfHome.resolvedURLInsideHome`, for a folder
    /// that isn't an Elf's home.
    private static func fileURL(forRelativePath relativePath: String, insideFolder folderURL: URL) -> URL? {
        let pathComponents = relativePath.split(separator: "/").map(String.init)
        guard !relativePath.hasPrefix("/"),
              !relativePath.hasPrefix("~"),
              !pathComponents.isEmpty,
              !pathComponents.contains("..") else { return nil }
        let resolvedFolderPath = ElfHome.resolvedPath(of: folderURL)
        let resolvedCandidatePath = ElfHome.resolvedPath(of: folderURL.appendingPathComponent(relativePath))
        guard resolvedCandidatePath.hasPrefix(resolvedFolderPath + "/") else { return nil }
        return URL(fileURLWithPath: resolvedCandidatePath)
    }

    /// Kinds that run something or open somewhere else when opened (a
    /// .command runs in Terminal, a .webloc opens a page, an .svg or .html
    /// can run script in a browser), named so that a type the system files
    /// under text can't slip through.
    private static let fileExtensionsNeverOpened: Set<String> = [
        "app", "command", "tool", "terminal", "workflow", "action", "scpt", "scptd", "applescript", "shortcut",
        "pkg", "mpkg", "dmg", "jar", "prefpane", "plugin", "kext", "mobileconfig", "webloc", "inetloc", "fileloc",
        "url", "html", "htm", "xhtml", "svg", "webarchive", "sh", "zsh", "bash", "py", "rb", "pl", "js",
    ]

    private static let contentTypesNeverOpened: [UTType] = [
        .executable, .application, .applicationBundle, .script, .shellScript, .html, .internetLocation,
        .package, .bundle, .unixExecutable, .svg,
    ]

    private static let contentTypesOpened: [UTType] = [
        .text, .image, .pdf, .audiovisualContent, .presentation, .spreadsheet, .rtf, .json, .commaSeparatedText,
    ]

    /// Whether the file may open in its default app. Folders, apps,
    /// packages, scripts, executables, links and web pages are only ever
    /// shown in Finder; documents, images, PDFs and media open.
    static func opensWithDefaultApp(_ fileURL: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              !FileManager.default.isExecutableFile(atPath: fileURL.path) else { return false }
        let fileExtension = fileURL.pathExtension.lowercased()
        guard !fileExtensionsNeverOpened.contains(fileExtension),
              let contentType = UTType(filenameExtension: fileExtension) else { return false }
        if contentTypesNeverOpened.contains(where: { contentType.conforms(to: $0) }) { return false }
        return contentTypesOpened.contains { contentType.conforms(to: $0) }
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
