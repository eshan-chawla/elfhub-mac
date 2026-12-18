//
//  ReplyCardParserTests.swift
//  elfhubTests
//
//  Cards in a chat reply: each kind parses from its fenced block, anything
//  malformed, partial (mid-stream) or over a limit falls back to plain text
//  with nothing lost, and the reply's other markdown is left as it was.
//

import Foundation
import Testing
@testable import elfhub

struct ReplyCardParserTests {

    private func cardFence(_ kind: ReplyCardKind, _ body: String) -> String {
        "```\(kind.fenceName)\n\(body)\n```"
    }

    private func onlyCard(in replyMarkdown: String) -> ReplyCard? {
        let cardSegments = ReplyCardParser.segments(fromReplyMarkdown: replyMarkdown).compactMap { segment -> ReplyCard? in
            if case let .card(replyCard) = segment { return replyCard }
            return nil
        }
        return cardSegments.count == 1 ? cardSegments[0] : nil
    }

    private func markdownLines(in replyMarkdown: String) -> [String] {
        ReplyCardParser.segments(fromReplyMarkdown: replyMarkdown).flatMap { segment -> [String] in
            if case let .markdown(lines) = segment { return lines }
            return []
        }
    }

    // MARK: - Each kind

    @Test func aPlanCardParsesItsStepsAndTheirTicks() {
        let replyMarkdown = cardFence(.plan, """
        {"title": "Moving the blog", "steps": [
          {"text": "Export the posts", "status": "done"},
          {"text": "Set up the new host", "status": "doing"},
          {"text": "Point the domain", "status": "todo"},
          "Tell the readers"
        ]}
        """)
        let expectedCard = ReplyCard.plan(ReplyCardPlan(title: "Moving the blog", steps: [
            ReplyCardPlanStep(text: "Export the posts", status: .done),
            ReplyCardPlanStep(text: "Set up the new host", status: .doing),
            ReplyCardPlanStep(text: "Point the domain", status: .todo),
            ReplyCardPlanStep(text: "Tell the readers", status: .todo),
        ]))
        #expect(onlyCard(in: replyMarkdown) == expectedCard)
    }

    @Test func aChecklistCardParsesItsItemsAndWhichAreDone() {
        let replyMarkdown = cardFence(.checklist, #"{"items": [{"text": "Passport", "done": true}, {"text": "Charger"}, "Snacks"]}"#)
        let expectedCard = ReplyCard.checklist(ReplyCardChecklist(title: nil, items: [
            ReplyCardChecklistItem(text: "Passport", isDone: true),
            ReplyCardChecklistItem(text: "Charger", isDone: false),
            ReplyCardChecklistItem(text: "Snacks", isDone: false),
        ]))
        #expect(onlyCard(in: replyMarkdown) == expectedCard)
    }

    @Test func aTableCardParsesColumnsAndRowsAndKeepsNumbersAsNumbers() {
        let replyMarkdown = cardFence(.table, #"{"title": "Plans", "columns": ["Plan", "Price", "Seats"], "rows": [["Basic", 4.5, 1], ["Team", "12", true], ["Free", null]]}"#)
        let expectedCard = ReplyCard.table(ReplyCardTable(
            title: "Plans",
            columns: ["Plan", "Price", "Seats"],
            rows: [["Basic", 4.5, 1], ["Team", "12", true], ["Free", .empty, .empty]]
        ))
        #expect(onlyCard(in: replyMarkdown) == expectedCard)
        guard case let .table(table) = onlyCard(in: replyMarkdown) else { return }
        #expect(table.rows.map { $0.map(\.displayText) } == [["Basic", "4.5", "1"], ["Team", "12", "Yes"], ["Free", "", ""]])
    }

    @Test func aBarChartCardParsesItsLabelsAndSeries() {
        let replyMarkdown = cardFence(.chart, """
        {"title": "Visitors", "style": "bar", "unit": "people", "labels": ["Mon", "Tue", "Wed"],
         "series": [{"name": "This week", "values": [120, 98.5, "140"]}, {"name": "Last week", "values": [100, 90, 130]}]}
        """)
        let expectedCard = ReplyCard.chart(ReplyCardChart(
            title: "Visitors",
            style: .bar,
            valueAxisTitle: "people",
            labels: ["Mon", "Tue", "Wed"],
            series: [
                ReplyCardChartSeries(name: "This week", values: [120, 98.5, 140]),
                ReplyCardChartSeries(name: "Last week", values: [100, 90, 130]),
            ]
        ))
        #expect(onlyCard(in: replyMarkdown) == expectedCard)
    }

    @Test func aLineChartCardParsesAndAnUnknownStyleIsABarChart() {
        let lineMarkdown = cardFence(.chart, #"{"style": "line", "labels": ["a", "b"], "series": [{"values": [1, 2]}]}"#)
        guard case let .chart(lineChart) = onlyCard(in: lineMarkdown) else {
            Issue.record("the line chart didn't parse")
            return
        }
        #expect(lineChart.style == .line)
        #expect(lineChart.series == [ReplyCardChartSeries(name: nil, values: [1, 2])])

        let unknownStyleMarkdown = cardFence(.chart, #"{"style": "pie", "labels": ["a"], "series": [{"values": [1]}]}"#)
        guard case let .chart(unknownStyleChart) = onlyCard(in: unknownStyleMarkdown) else {
            Issue.record("the chart with an unknown style didn't parse")
            return
        }
        #expect(unknownStyleChart.style == .bar)
    }

    @Test func aFilesCardParsesPathsWithOrWithoutNotes() {
        let replyMarkdown = cardFence(.files, #"{"title": "What I made", "files": [{"path": "files/report.md", "note": "the summary"}, "files/data.csv"]}"#)
        let expectedCard = ReplyCard.files(ReplyCardFiles(title: "What I made", files: [
            ReplyCardFileEntry(path: "files/report.md", note: "the summary"),
            ReplyCardFileEntry(path: "files/data.csv", note: nil),
        ]))
        #expect(onlyCard(in: replyMarkdown) == expectedCard)
    }

    @Test func aQuestionCardParsesTheQuestionAndItsOptions() {
        let replyMarkdown = cardFence(.question, #"{"question": "Which city?", "options": ["Lisbon", "Porto"]}"#)
        #expect(onlyCard(in: replyMarkdown) == .question(ReplyCardQuestion(question: "Which city?", options: ["Lisbon", "Porto"])))
    }

    @Test func aSourceCardParsesOneSourceOrAList() {
        let oneSourceMarkdown = cardFence(.source, #"{"title": "Release notes", "url": "https://example.com/notes", "note": "section 2"}"#)
        #expect(onlyCard(in: oneSourceMarkdown) == .source(ReplyCardSources(sources: [
            ReplyCardSourceEntry(title: "Release notes", address: "https://example.com/notes", note: "section 2"),
        ])))

        let listMarkdown = cardFence(.source, #"{"sources": [{"title": "A", "url": "https://a.example"}, {"url": "https://b.example/x"}]}"#)
        #expect(onlyCard(in: listMarkdown) == .source(ReplyCardSources(sources: [
            ReplyCardSourceEntry(title: "A", address: "https://a.example", note: nil),
            ReplyCardSourceEntry(title: nil, address: "https://b.example/x", note: nil),
        ])))
    }

    @Test func theFenceNameIsReadWhateverItsCaseAndSpacing() {
        let replyMarkdown = "  ```ELFHUB-Question  \n{\"question\": \"Ready?\"}\n  ```"
        #expect(onlyCard(in: replyMarkdown) == .question(ReplyCardQuestion(question: "Ready?", options: [])))
    }

    // MARK: - Markdown around cards

    @Test func textAroundACardStaysMarkdownInOrder() {
        let replyMarkdown = "Here's the split:\n" + cardFence(.question, #"{"question": "Which?"}"#) + "\nThat's all."
        let segments = ReplyCardParser.segments(fromReplyMarkdown: replyMarkdown)
        #expect(segments == [
            .markdown(lines: ["Here's the split:"]),
            .card(.question(ReplyCardQuestion(question: "Which?", options: []))),
            .markdown(lines: ["That's all."]),
        ])
    }

    @Test func aReplyWithoutCardsIsOneMarkdownSegmentWithEveryLine() {
        let replyMarkdown = "# Title\n\n- one\n```swift\nlet x = 1\n```\ndone"
        #expect(ReplyCardParser.segments(fromReplyMarkdown: replyMarkdown) == [
            .markdown(lines: replyMarkdown.components(separatedBy: "\n")),
        ])
    }

    @Test func aCardFenceInsideAnOrdinaryCodeBlockIsCodeNotACard() {
        let replyMarkdown = "```markdown\n```elfhub-question\n{\"question\": \"x\"}\n```\n```"
        let segments = ReplyCardParser.segments(fromReplyMarkdown: replyMarkdown)
        // The first ``` line after ```markdown closes that block (as the chat
        // draws it), so the card fence line is code, and what follows is text.
        #expect(!segments.contains { if case .card = $0 { return true } else { return false } })
    }

    @Test func anUnknownElfhubFenceIsAnOrdinaryCodeBlock() {
        let replyMarkdown = "```elfhub-poster\n{\"a\": 1}\n```"
        #expect(ReplyCardParser.segments(fromReplyMarkdown: replyMarkdown) == [
            .markdown(lines: replyMarkdown.components(separatedBy: "\n")),
        ])
    }

    // MARK: - Malformed and partial input

    @Test(arguments: [
        "{\"steps\": [",                                   // cut-off JSON
        "not json at all",                                  // prose
        "[\"a\", \"b\"]",                                   // JSON but not an object
        "{\"steps\": []}",                                  // nothing in it
        "{\"steps\": [{\"status\": \"done\"}]}",            // a step without text
        "{\"steps\": \"Export the posts\"}",                // the wrong shape
    ])
    func aMalformedPlanShowsItsTextAsPlainCode(body: String) {
        let replyMarkdown = cardFence(.plan, body)
        let segments = ReplyCardParser.segments(fromReplyMarkdown: replyMarkdown)
        #expect(segments == [.markdown(lines: ["```"] + body.components(separatedBy: "\n") + ["```"])])
    }

    @Test(arguments: [
        #"{"columns": [], "rows": [["a"]]}"#,                     // no columns
        #"{"columns": ["A"], "rows": [["a", "b"]]}"#,             // a row wider than the columns
        #"{"columns": ["A"], "rows": [{"A": "a"}]}"#,             // a row that isn't a list
        #"{"columns": ["A"], "rows": [[{"nested": true}]]}"#,     // a cell that isn't text or a number
    ])
    func aMalformedTableFallsBackToText(body: String) {
        #expect(onlyCard(in: cardFence(.table, body)) == nil)
    }

    @Test(arguments: [
        #"{"labels": ["a", "b"], "series": [{"values": [1]}]}"#,          // fewer values than labels
        #"{"labels": ["a"], "series": [{"values": ["lots"]}]}"#,          // a value that isn't a number
        #"{"labels": ["a", "a"], "series": [{"values": [1, 2]}]}"#,       // the same label twice
        #"{"labels": [], "series": [{"values": []}]}"#,                   // nothing to draw
        #"{"labels": ["a"], "series": []}"#,                              // no series
        #"{"labels": ["a"], "series": [{"values": [1e400]}]}"#,           // not a finite number
    ])
    func aMalformedChartFallsBackToText(body: String) {
        #expect(onlyCard(in: cardFence(.chart, body)) == nil)
    }

    @Test func aQuestionWithoutAQuestionAndASourceWithoutAnAddressFallBackToText() {
        #expect(onlyCard(in: cardFence(.question, #"{"options": ["a"]}"#)) == nil)
        #expect(onlyCard(in: cardFence(.source, #"{"title": "No address"}"#)) == nil)
        #expect(onlyCard(in: cardFence(.files, #"{"files": [{"note": "no path"}]}"#)) == nil)
    }

    @Test func anEmptyCardShowsNothingRatherThanAnEmptyBox() {
        #expect(ReplyCardParser.segments(fromReplyMarkdown: "```elfhub-table\n```") == [])
        #expect(ReplyCardParser.segments(fromReplyMarkdown: "```elfhub-table\n   \n```") == [])
        #expect(ReplyCardParser.segments(fromReplyMarkdown: "Before\n```elfhub-table") == [.markdown(lines: ["Before"])])
    }

    @Test func anUnclosedCardMidStreamIsPlainCodeUntilItsFenceCloses() {
        let body = #"{"question": "Which city?", "options": ["Lisbon", "Porto"]}"#
        let unclosedMarkdown = "Quick one:\n```elfhub-question\n" + body
        #expect(ReplyCardParser.segments(fromReplyMarkdown: unclosedMarkdown) == [
            .markdown(lines: ["Quick one:"]),
            .markdown(lines: ["```", body]),
        ])
        #expect(onlyCard(in: unclosedMarkdown + "\n```") != nil)
    }

    /// Every prefix of a streamed reply: no crash, and a card only ever shows
    /// once it is whole, never a half-read version of it.
    @Test func everyStreamingPrefixShowsTheWholeCardOrNoCard() {
        let fullReply = "Here are the numbers.\n"
            + cardFence(.table, #"{"columns": ["Day", "Visits"], "rows": [["Mon", 3], ["Tue", 5]]}"#)
            + "\nAnd a chart:\n"
            + cardFence(.chart, #"{"labels": ["Mon", "Tue"], "series": [{"name": "Visits", "values": [3, 5]}]}"#)
            + "\nDone."
        let finalCards = ReplyCardParser.segments(fromReplyMarkdown: fullReply).compactMap { segment -> ReplyCard? in
            if case let .card(replyCard) = segment { return replyCard }
            return nil
        }
        #expect(finalCards.count == 2)

        for prefixLength in 0...fullReply.count {
            let streamedPrefix = String(fullReply.prefix(prefixLength))
            for segment in ReplyCardParser.segments(fromReplyMarkdown: streamedPrefix) {
                if case let .card(replyCard) = segment {
                    #expect(finalCards.contains(replyCard), "a partial card showed at \(prefixLength) characters")
                }
                if case let .markdown(lines) = segment {
                    #expect(!lines.isEmpty)
                }
            }
        }
    }

    // MARK: - Limits

    @Test func aTableOverItsLimitsIsShownWholeAsTextNotCut() {
        let tooManyColumns = (0...ReplyCardLimits.maximumTableColumns).map { "\"C\($0)\"" }.joined(separator: ",")
        #expect(onlyCard(in: cardFence(.table, "{\"columns\": [\(tooManyColumns)], \"rows\": []}")) == nil)

        let rowsAtTheLimit = Array(repeating: "[\"x\"]", count: ReplyCardLimits.maximumTableRows).joined(separator: ",")
        #expect(onlyCard(in: cardFence(.table, "{\"columns\": [\"A\"], \"rows\": [\(rowsAtTheLimit)]}")) != nil)
        let rowsOverTheLimit = rowsAtTheLimit + ",[\"x\"]"
        let overLimitBody = "{\"columns\": [\"A\"], \"rows\": [\(rowsOverTheLimit)]}"
        #expect(ReplyCardParser.segments(fromReplyMarkdown: cardFence(.table, overLimitBody)) == [
            .markdown(lines: ["```", overLimitBody, "```"]),
        ])
    }

    @Test func aChartOverItsLimitsFallsBackToText() {
        let tooManyLabels = (0...ReplyCardLimits.maximumChartPoints).map { "\"L\($0)\"" }.joined(separator: ",")
        let tooManyValues = (0...ReplyCardLimits.maximumChartPoints).map { "\($0)" }.joined(separator: ",")
        #expect(onlyCard(in: cardFence(.chart, "{\"labels\": [\(tooManyLabels)], \"series\": [{\"values\": [\(tooManyValues)]}]}")) == nil)

        let oneSeries = "{\"values\": [1]}"
        let tooManySeries = Array(repeating: oneSeries, count: ReplyCardLimits.maximumChartSeries + 1).joined(separator: ",")
        #expect(onlyCard(in: cardFence(.chart, "{\"labels\": [\"a\"], \"series\": [\(tooManySeries)]}")) == nil)
        let seriesAtTheLimit = Array(repeating: oneSeries, count: ReplyCardLimits.maximumChartSeries).joined(separator: ",")
        #expect(onlyCard(in: cardFence(.chart, "{\"labels\": [\"a\"], \"series\": [\(seriesAtTheLimit)]}")) != nil)
    }

    @Test func listCardsOverTheirLimitsFallBackToText() {
        let tooManySteps = Array(repeating: "\"step\"", count: ReplyCardLimits.maximumListItems + 1).joined(separator: ",")
        #expect(onlyCard(in: cardFence(.plan, "{\"steps\": [\(tooManySteps)]}")) == nil)
        #expect(onlyCard(in: cardFence(.checklist, "{\"items\": [\(tooManySteps)]}")) == nil)
        let tooManyFiles = Array(repeating: "\"a.md\"", count: ReplyCardLimits.maximumFiles + 1).joined(separator: ",")
        #expect(onlyCard(in: cardFence(.files, "{\"files\": [\(tooManyFiles)]}")) == nil)
        let tooManySources = Array(repeating: "{\"url\": \"https://a.example\"}", count: ReplyCardLimits.maximumSources + 1).joined(separator: ",")
        #expect(onlyCard(in: cardFence(.source, "{\"sources\": [\(tooManySources)]}")) == nil)
        let tooManyOptions = Array(repeating: "\"x\"", count: ReplyCardLimits.maximumQuestionOptions + 1).joined(separator: ",")
        #expect(onlyCard(in: cardFence(.question, "{\"question\": \"q\", \"options\": [\(tooManyOptions)]}")) == nil)
    }

    /// 19,000 levels of lists (inside the size limit) are refused before
    /// they reach the JSON parser, and nothing crashes.
    @Test func deeplyNestedJSONIsRefusedWithoutACrash() {
        let deepBody = "{\"steps\": " + String(repeating: "[", count: 19_000) + String(repeating: "]", count: 19_000) + "}"
        #expect(deepBody.count <= ReplyCardLimits.maximumBodyCharacters)
        #expect(!ReplyCardParser.nestingDepthIsWithinLimit(deepBody))
        #expect(ReplyCardParser.card(ofKind: .plan, fromBody: deepBody) == nil)
        #expect(ReplyCardParser.segments(fromReplyMarkdown: cardFence(.plan, deepBody)) == [
            .markdown(lines: ["```", deepBody, "```"]),
        ])
    }

    @Test func bracketsInsideStringsAndCommentsDontCountAsNesting() {
        let manyBrackets = String(repeating: "[", count: ReplyCardLimits.maximumNestingDepth + 5)
        let body = "{\"question\": \"\(manyBrackets) \\\" \(manyBrackets)\", // \(manyBrackets) it's\n 'options': ['\(manyBrackets)'] /* \(manyBrackets) */}"
        #expect(ReplyCardParser.nestingDepthIsWithinLimit(body))
        #expect(ReplyCardParser.card(ofKind: .question, fromBody: body) != nil)
    }

    @Test func chartValuesAreHeldWithinTheLargestValue() {
        let chartBody = #"{"labels": ["a", "b", "c"], "series": [{"values": [1e20, -1e300, 42]}]}"#
        guard case let .chart(chart) = ReplyCardParser.card(ofKind: .chart, fromBody: chartBody) else {
            Issue.record("the chart didn't parse")
            return
        }
        #expect(chart.series[0].values == [ReplyCardLimits.largestChartValue, -ReplyCardLimits.largestChartValue, 42])
    }

    @Test func aCardBodyOverTheSizeLimitIsNotParsed() {
        let longText = String(repeating: "x", count: ReplyCardLimits.maximumBodyCharacters)
        #expect(onlyCard(in: cardFence(.question, "{\"question\": \"\(longText)\"}")) == nil)
    }

    // MARK: - Copy

    @Test func aCardCopiesAsPlainText() {
        let tableCard = ReplyCard.table(ReplyCardTable(title: "Plans", columns: ["Plan", "Price"], rows: [["Basic", "4"], ["Team", "12"]]))
        #expect(tableCard.plainText == "Plans\nPlan\tPrice\nBasic\t4\nTeam\t12")
        let planCard = ReplyCard.plan(ReplyCardPlan(title: nil, steps: [
            ReplyCardPlanStep(text: "One", status: .done), ReplyCardPlanStep(text: "Two", status: .todo),
        ]))
        #expect(planCard.plainText == "[x] One\n[ ] Two")
        let chartCard = ReplyCard.chart(ReplyCardChart(
            title: "Visits", style: .bar, valueAxisTitle: nil, labels: ["Mon"],
            series: [ReplyCardChartSeries(name: "Visits", values: [3])]
        ))
        #expect(chartCard.plainText == "Visits\n\tVisits\nMon\t3")
    }

    /// A cell with a tab, a line break or a quote is quoted, so it stays one
    /// cell when pasted into a spreadsheet.
    @Test func copiedCellsWithTabsLineBreaksOrQuotesAreQuoted() {
        let tableCard = ReplyCard.table(ReplyCardTable(
            title: nil,
            columns: ["Name", "Note"],
            rows: [["a\tb", "line one\nline two"], ["say \"hi\"", "plain"]]
        ))
        #expect(tableCard.plainText == "Name\tNote\n\"a\tb\"\t\"line one\nline two\"\n\"say \"\"hi\"\"\"\tplain")
    }

    // MARK: - Names and the cache

    /// Each segment keeps its name while the reply streams, so the chat
    /// draws by a stable name rather than a position.
    @Test func segmentNamesStayTheSameAsTheReplyGrows() {
        let firstPart = "Intro line.\n" + cardFence(.question, #"{"question": "Which?"}"#) + "\nMiddle."
        let grownReply = firstPart + "\nMore text.\n```elfhub-table\n{\"columns\": [\"A\"]"
        let firstNames = ReplyCardParser.identifiedSegments(fromReplyMarkdown: firstPart).map(\.id)
        let grownNames = ReplyCardParser.identifiedSegments(fromReplyMarkdown: grownReply).map(\.id)
        #expect(firstNames == ["markdown@0", "card@1", "markdown@4"])
        #expect(Array(grownNames.prefix(2)) == Array(firstNames.prefix(2)))
        #expect(grownNames.last == "unclosed-card@6")
        #expect(Set(grownNames).count == grownNames.count)
    }

    @MainActor
    @Test func aReplyIsParsedOncePerVersionOfItsText() {
        let segmentsCache = ReplyCardSegmentsCache()
        let messageIdentifier = UUID()
        let replyMarkdown = "Here:\n" + cardFence(.question, #"{"question": "Which?"}"#)
        let firstSegments = segmentsCache.segments(forMessageIdentifier: messageIdentifier, replyMarkdown: replyMarkdown)
        for _ in 0..<5 {
            #expect(segmentsCache.segments(forMessageIdentifier: messageIdentifier, replyMarkdown: replyMarkdown) == firstSegments)
        }
        #expect(segmentsCache.parseCount == 1)
        _ = segmentsCache.segments(forMessageIdentifier: messageIdentifier, replyMarkdown: replyMarkdown + "\nMore.")
        #expect(segmentsCache.parseCount == 2)
        _ = segmentsCache.segments(forMessageIdentifier: UUID(), replyMarkdown: replyMarkdown)
        #expect(segmentsCache.parseCount == 3)
    }
}
