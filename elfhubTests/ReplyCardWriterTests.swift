//
//  ReplyCardWriterTests.swift
//  elfhubTests
//
//  A card written back to its fenced block parses to the same card, so a
//  task's result page (W2) or a card on screen (S4) can store a card, change
//  it and write it into Markdown again: numbers stay numbers, the Elf's own
//  item ids are kept, and the Codable form round-trips too.
//

import Foundation
import Testing
@testable import elfhub

struct ReplyCardWriterTests {

    private func onlyCard(in replyMarkdown: String) -> ReplyCard? {
        let cards = ReplyCardParser.segments(fromReplyMarkdown: replyMarkdown).compactMap { segment -> ReplyCard? in
            if case let .card(replyCard) = segment { return replyCard }
            return nil
        }
        return cards.count == 1 ? cards[0] : nil
    }

    /// Each kind, in the forms models write (lenient ones included).
    private static let cardBlocks: [String] = [
        "```elfhub-plan\n{\"title\": \"Move\", \"steps\": [{\"id\": \"export\", \"text\": \"Export\", \"status\": \"completed\"}, {\"text\": \"Host\", \"done\": true}, {\"text\": \"Point\", \"status\": \"in progress\"}, \"Tell them\"]}\n```",
        "```elfhub-checklist\n{\"items\": [{\"id\": 7, \"text\": \"Passport\", \"done\": true}, \"Snacks\"]}\n```",
        "```elfhub-table\n{\"title\": \"Plans\", \"columns\": [\"Plan\", 2024, \"Seats\"], \"rows\": [[\"Basic\", 4.5, 1], [\"Team\", \"12\", true], [\"Free\", null], [\"Tab\\there\", \"```x```\"]]}\n```",
        "```elfhub-chart\n{\"title\": \"Visits\", \"style\": \"line\", \"unit\": \"people\", \"labels\": [\"Mon\", 2, true], \"series\": [{\"name\": \"A\", \"values\": [1, \"2.5\", -3]}, {\"values\": [0, 0, 0]}]}\n```",
        "```elfhub-chart\n{\"labels\": [\"a\"], \"series\": [{\"values\": [1]}]}\n```",
        "```elfhub-files\n{\"title\": \"Made\", \"files\": [{\"path\": \"files/report.md\", \"note\": \"summary\"}, \"files/data.csv\"]}\n```",
        "```elfhub-question\n{\"question\": \"Which city?\", \"options\": [\"Lisbon\", \"Porto\"]}\n```",
        "```elfhub-question\n{\"question\": \"Ready?\"}\n```",
        "```elfhub-source\n{\"title\": \"Notes\", \"url\": \"https://example.com/a?b=1\", \"note\": \"section 2\"}\n```",
        "```elfhub-source\n{\"sources\": [{\"url\": \"https://a.example\"}, {\"title\": \"B\", \"url\": \"https://b.example/x\"}]}\n```",
    ]

    @Test(arguments: cardBlocks)
    func aCardWrittenBackParsesToTheSameCard(cardBlock: String) throws {
        let parsedCard = try #require(onlyCard(in: cardBlock))
        let writtenBlock = try ReplyCardWriter.fencedMarkdown(for: parsedCard)
        #expect(onlyCard(in: writtenBlock) == parsedCard)
        // Written once more, it is the same text: the canonical form is stable.
        #expect(try ReplyCardWriter.fencedMarkdown(for: try #require(onlyCard(in: writtenBlock))) == writtenBlock)
        // One line of JSON between the fences, so no line of it can close the card.
        #expect(writtenBlock.components(separatedBy: "\n").count == 3)
    }

    @Test(arguments: cardBlocks)
    func theCodableFormRoundTrips(cardBlock: String) throws {
        let parsedCard = try #require(onlyCard(in: cardBlock))
        let encodedCard = try JSONEncoder().encode(parsedCard)
        #expect(try JSONDecoder().decode(ReplyCard.self, from: encodedCard) == parsedCard)
    }

    @Test func everyPromptExampleRoundTrips() throws {
        let promptCards = ReplyCardParser.segments(fromReplyMarkdown: CompanionPromptBuilder.replyCardInstructions).compactMap { segment -> ReplyCard? in
            if case let .card(replyCard) = segment { return replyCard }
            return nil
        }
        #expect(promptCards.count == ReplyCardKind.allCases.count)
        for promptCard in promptCards {
            #expect(onlyCard(in: try ReplyCardWriter.fencedMarkdown(for: promptCard)) == promptCard)
        }
    }

    @Test func numbersAndYesOrNoAreWrittenAsJSONNumbersAndBooleans() throws {
        let tableCard = try #require(onlyCard(in: "```elfhub-table\n{\"columns\": [\"A\", \"B\", \"C\", \"D\"], \"rows\": [[4.5, 120, true, null]]}\n```"))
        #expect(try ReplyCardWriter.bodyJSON(for: tableCard) == #"{"columns":["A","B","C","D"],"rows":[[4.5,120,true,null]]}"#)
    }

    @Test func theElfsItemIdsAreKeptAndARepeatedIdIsRefused() throws {
        let planCard = try #require(onlyCard(in: "```elfhub-plan\n{\"steps\": [{\"id\": \"a\", \"text\": \"One\"}, {\"id\": 2, \"text\": \"Two\"}, {\"text\": \"Three\"}]}\n```"))
        guard case let .plan(plan) = planCard else {
            Issue.record("the plan didn't parse")
            return
        }
        #expect(plan.steps.map(\.id) == ["a", "2", nil])
        #expect(onlyCard(in: "```elfhub-checklist\n{\"items\": [{\"id\": \"x\", \"text\": \"One\"}, {\"id\": \"x\", \"text\": \"Two\"}]}\n```") == nil)
    }
}
