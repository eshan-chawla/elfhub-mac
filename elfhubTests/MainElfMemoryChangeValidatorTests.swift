//
//  MainElfMemoryChangeValidatorTests.swift
//  elfhubTests
//
//  The memory keeper's proposed additions are checked in code: each needs a
//  quote found in the user's own messages (never the Elf's replies), and a
//  fact never holds a key or a personal number.
//

import Foundation
import Testing
@testable import elfhub

struct MainElfMemoryChangeValidatorTests {

    private func additionProposal(fact: String, quote: String, section: MainElfMemorySection = .aboutYou) -> MainElfMemoryProposal {
        MainElfMemoryProposal(
            additions: [.init(section: section, fact: fact, quote: quote)],
            removals: []
        )
    }

    private func validatedAdditions(
        fact: String,
        quote: String,
        usersOwnMessages: [String],
        currentUserNotes: String = ""
    ) -> [MainElfMemoryProposal.Addition] {
        MainElfMemoryChangeValidator.validated(
            additionProposal(fact: fact, quote: quote),
            usersOwnMessages: usersOwnMessages,
            currentUserNotes: currentUserNotes
        ).additions
    }

    @Test func aQuoteFoundOnlyInTheElfsReplyIsRefused() {
        let usersOwnMessages = ["we're going to Lisbon in May"]
        let keptAdditions = validatedAdditions(fact: "loves seafood", quote: "love seafood", usersOwnMessages: usersOwnMessages)
        #expect(keptAdditions.isEmpty)
    }

    @Test func aQuoteMatchesIgnoringCaseSpacingAndCurlyApostrophes() {
        let usersOwnMessages = ["I’m  Vegetarian"]
        #expect(MainElfMemoryChangeValidator.quoteIsInUsersOwnWords("i'm vegetarian", usersOwnMessages: usersOwnMessages))
        let keptAdditions = validatedAdditions(fact: "is vegetarian", quote: "i'm vegetarian", usersOwnMessages: usersOwnMessages)
        #expect(keptAdditions.count == 1)
    }

    @Test func aCardNumberEmailOrPhoneIsRefused() {
        for sensitiveText in ["4111 1111 1111 1111", "sam@example.com", "416-555-0199"] {
            let usersOwnMessages = ["my number is \(sensitiveText), keep it"]
            #expect(validatedAdditions(fact: "uses \(sensitiveText)", quote: sensitiveText, usersOwnMessages: usersOwnMessages).isEmpty)
            #expect(validatedAdditions(fact: "reachable", quote: sensitiveText, usersOwnMessages: usersOwnMessages).isEmpty)
        }
    }

    @Test func aKeyInTheQuoteIsRefused() {
        let apiKey = "sk-ant-api03-AbCdEfGhIjKlMnOpQrStUvWxYz0123456789"
        let usersOwnMessages = ["use this key \(apiKey) for work"]
        #expect(validatedAdditions(fact: "has an anthropic key", quote: apiKey, usersOwnMessages: usersOwnMessages).isEmpty)
        #expect(validatedAdditions(fact: "key is \(apiKey)", quote: "use this key", usersOwnMessages: usersOwnMessages).isEmpty)
    }

    @Test func aWebAddressOrOrdinaryPhraseIsNotRefusedForMentioningIt() {
        let linkMessage = "keeps her reading list at https://example.com/2026/12/reading-list-for-the-winter-holidays"
        #expect(!MainElfMemoryChangeValidator.holdsSomethingMemoryNeverKeeps(linkMessage))
        #expect(validatedAdditions(fact: linkMessage, quote: "keeps her reading list at", usersOwnMessages: [linkMessage]).count == 1)

        let stretchingMessage = "does basic stretching every morning"
        #expect(!MainElfMemoryChangeValidator.holdsSomethingMemoryNeverKeeps(stretchingMessage))
        #expect(validatedAdditions(fact: stretchingMessage, quote: "basic stretching", usersOwnMessages: [stretchingMessage]).count == 1)
    }

    @Test func aFactMustBeUnder300Characters() {
        let usersOwnMessages = ["I love long walks along the river"]
        let factOf299Characters = String(repeating: "a", count: 299)
        let factOf300Characters = String(repeating: "a", count: 300)
        #expect(validatedAdditions(fact: factOf299Characters, quote: "long walks", usersOwnMessages: usersOwnMessages).count == 1)
        #expect(validatedAdditions(fact: factOf300Characters, quote: "long walks", usersOwnMessages: usersOwnMessages).isEmpty)
    }

    @Test func aFactOnMoreThanOneLineIsRefused() {
        let usersOwnMessages = ["I love long walks along the river"]
        #expect(validatedAdditions(fact: "likes walks\nand rivers", quote: "long walks", usersOwnMessages: usersOwnMessages).isEmpty)
    }

    @Test func aTooShortQuoteIsRefused() {
        #expect(validatedAdditions(fact: "agrees a lot", quote: "yes", usersOwnMessages: ["yes"]).isEmpty)
    }

    @Test func aFactUserMdAlreadyHasIsDropped() {
        let currentUserNotes = "# user\n## About you\n- Is  vegetarian\n"
        let keptAdditions = validatedAdditions(
            fact: "is vegetarian",
            quote: "i'm vegetarian",
            usersOwnMessages: ["I'm vegetarian"],
            currentUserNotes: currentUserNotes
        )
        #expect(keptAdditions.isEmpty)
    }

    @Test func aFactOnlyInsideALongerWordIsNotADuplicate() {
        let keptAdditions = validatedAdditions(
            fact: "likes cilantro",
            quote: "i like cilantro",
            usersOwnMessages: ["I like cilantro"],
            currentUserNotes: "## About you\n- dislikes cilantro\n"
        )
        #expect(keptAdditions.count == 1)
    }

    @Test func accentedAndNonLatinFactsAreMatchedAsWholeWords() {
        #expect(MainElfMemoryChangeValidator.containsAsWholeWords("café", in: "- loves café au lait"))
        #expect(!MainElfMemoryChangeValidator.containsAsWholeWords("caf", in: "- loves café au lait"))
        #expect(MainElfMemoryChangeValidator.containsAsWholeWords("любит зелёный чай", in: "- любит зелёный чай <!-- from a chat -->"))
        #expect(MainElfMemoryChangeValidator.containsAsWholeWords("喜欢绿茶", in: "- 喜欢绿茶"))
        let keptAdditions = validatedAdditions(
            fact: "喜欢绿茶",
            quote: "我喜欢绿茶",
            usersOwnMessages: ["我喜欢绿茶"],
            currentUserNotes: "## About you\n- 喜欢绿茶\n"
        )
        #expect(keptAdditions.isEmpty)
    }

    @Test func aValidFactKeepsItsSection() {
        let proposal = additionProposal(fact: "planned a Lisbon trip for May", quote: "going to Lisbon", section: .talkedAbout)
        let validatedProposal = MainElfMemoryChangeValidator.validated(
            proposal,
            usersOwnMessages: ["we're going to Lisbon in May"],
            currentUserNotes: ""
        )
        #expect(validatedProposal.additions == proposal.additions)
        #expect(validatedProposal.additions.first?.section == .talkedAbout)
    }

    @Test func aRemovalNeedsAQuoteFromTheUsersOwnWords() {
        let proposal = MainElfMemoryProposal(
            additions: [],
            removals: [
                .init(fact: "- is vegetarian", quote: "eating steak again"),
                .init(fact: "- lives in Oslo", quote: "moved to Bergen"),
            ]
        )
        let validatedProposal = MainElfMemoryChangeValidator.validated(
            proposal,
            usersOwnMessages: ["I moved to Bergen last week"],
            currentUserNotes: ""
        )
        #expect(validatedProposal.removals.map(\.fact) == ["- lives in Oslo"])
    }

    @Test func theModelsJSONIsReadInsideACodeFenceOrWithTextAround() throws {
        let jsonText = #"{"add": [{"section": "about_you", "fact": "is vegetarian", "quote": "i'm vegetarian"}], "remove": [{"fact": "- eats meat", "quote": "no meat"}]}"#
        for modelReply in [jsonText, "```json\n\(jsonText)\n```", "Here you go: \(jsonText) hope that helps"] {
            let proposal = try #require(MainElfMemoryProposal.reading(modelReply: modelReply))
            #expect(proposal.additions == [.init(section: .aboutYou, fact: "is vegetarian", quote: "i'm vegetarian")])
            #expect(proposal.removals == [.init(fact: "- eats meat", quote: "no meat")])
        }
    }

    @Test func aReplyWithoutJSONGivesNil() {
        #expect(MainElfMemoryProposal.reading(modelReply: "nothing new to remember") == nil)
    }

    @Test func theTranscriptMarksTheElfsLinesAsContextOnly() {
        let conversation = ChatConversation(title: "trip", messages: [
            StoredChatMessage(role: .user, text: "we're going to Lisbon in May"),
            StoredChatMessage(role: .assistant, text: "you seem to love seafood"),
            StoredChatMessage(role: .assistant, text: "network problem", isError: true),
            StoredChatMessage(role: .user, text: ""),
        ])
        let transcript = MainElfMemoryPlanner.proposalTranscript(of: conversation, elfName: "Juniper")
        #expect(transcript.contains("user: we're going to Lisbon in May"))
        #expect(transcript.contains("Juniper (context only, never a quote): you seem to love seafood"))
        #expect(!transcript.contains("network problem"))
        #expect(MainElfMemoryPlanner.usersOwnMessages(in: conversation) == ["we're going to Lisbon in May"])
        #expect(MainElfMemoryPlanner.proposalSystemPrompt(elfName: "Juniper").contains("Juniper's lines are context, never a quote."))
    }
}
