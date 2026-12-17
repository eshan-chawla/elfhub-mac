//
//  SpeakableMarkdownFilterTests.swift
//  elfhubTests
//
//  What the voice and the live captions get from a markdown reply: the
//  words a person would read, with no marks, and code blocks left out
//  (said once as "(the code is in the chat)").
//

import Testing
@testable import elfhub

struct SpeakableMarkdownFilterTests {

    private func spoken(_ markdown: String) -> String {
        var filter = SpeakableMarkdownFilter()
        return filter.speakableText(fromMarkdown: markdown)
    }

    @Test func boldAndEmphasisMarksAreRemovedAndTheTextIsKept() {
        #expect(spoken("This is **bold** and *slanted* and _also slanted_ text.") == "This is bold and slanted and also slanted text.")
    }

    @Test func headingMarksAreRemoved() {
        #expect(spoken("## Getting started") == "Getting started")
    }

    @Test func bulletAndNumberedListMarksAreRemoved() {
        #expect(spoken("- first item") == "first item")
        #expect(spoken("* second item") == "second item")
        #expect(spoken("1. third item") == "third item")
    }

    @Test func aHyphenInTheMiddleOfASentenceStays() {
        #expect(spoken("Open it - then press the button.") == "Open it - then press the button.")
    }

    @Test func quoteMarksAreRemoved() {
        #expect(spoken("> a quoted line") == "a quoted line")
    }

    @Test func inlineCodeBackticksAreRemoved() {
        #expect(spoken("Run `git status` now.") == "Run git status now.")
    }

    @Test func aLinkIsSpokenAsItsLabel() {
        #expect(spoken("See [the guide](https://example.com/guide) for more.") == "See the guide for more.")
    }

    @Test func aFencedCodeBlockIsSkippedAndAnnouncedOnce() {
        var filter = SpeakableMarkdownFilter()
        let spokenText = filter.speakableText(fromMarkdown: "```swift\nlet value = 1\nprint(value)\n```")
        #expect(spokenText == "(the code is in the chat)")
    }

    @Test func aFenceSpanningSeveralSentencesIsAnnouncedOnceAndEverythingInsideIsSkipped() {
        var filter = SpeakableMarkdownFilter()
        #expect(filter.speakableText(fromMarkdown: "Here is the script:") == "Here is the script:")
        #expect(filter.speakableText(fromMarkdown: "```bash") == "(the code is in the chat)")
        #expect(filter.speakableText(fromMarkdown: "echo one.") == "")
        #expect(filter.speakableText(fromMarkdown: "echo two.") == "")
        #expect(filter.speakableText(fromMarkdown: "```") == "")
        #expect(filter.speakableText(fromMarkdown: "That is all.") == "That is all.")
    }

    @Test func aFreshFilterForANewReplyStartsOutsideAnyFence() {
        var filterForUnfinishedReply = SpeakableMarkdownFilter()
        _ = filterForUnfinishedReply.speakableText(fromMarkdown: "```")
        #expect(filterForUnfinishedReply.speakableText(fromMarkdown: "hidden words") == "")

        var filterForNextReply = SpeakableMarkdownFilter()
        #expect(filterForNextReply.speakableText(fromMarkdown: "hidden words") == "hidden words")
    }

    @Test func tableSeparatorRowsAreDropped() {
        #expect(spoken("| --- | :---: |") == "")
        #expect(spoken("|---|---|") == "")
    }

    @Test func tableRowsAreSpokenAsCellsJoinedByCommas() {
        #expect(spoken("| Name | Price |") == "Name, Price")
        #expect(spoken("| Tea | 3 |") == "Tea, 3")
    }

    @Test func snakeCaseAndLoneAsterisksInsideWordsSurvive() {
        #expect(spoken("Set my_variable_name to 2*3 please.") == "Set my_variable_name to 2*3 please.")
    }

    @Test func plainProseIsUnchanged() {
        #expect(spoken("Sure, I can do that. It takes a minute.") == "Sure, I can do that. It takes a minute.")
    }

    @Test func aFenceThatClosesOnItsOwnLineIsAnnouncedAndTheNextSentenceIsSpoken() {
        var filter = SpeakableMarkdownFilter()
        #expect(filter.speakableText(fromMarkdown: "```code```") == "(the code is in the chat)")
        #expect(filter.speakableText(fromMarkdown: "The next sentence is spoken.") == "The next sentence is spoken.")
    }

    @Test func aYearFollowedByAFullStopIsNotANumberedListMark() {
        #expect(spoken("2024. It was a good year") == "2024. It was a good year")
    }

    @Test func aLoneTableBarLeftBySplittingARowAtAFullStopIsRemoved() {
        #expect(spoken("Really |") == "Really")
        #expect(spoken("| Tea is nice.") == "Tea is nice.")
    }

    @Test func doubleUnderscoreBoldAndPlusAndParenthesisListMarksAreRemoved() {
        #expect(spoken("This is __bold__ text.") == "This is bold text.")
        #expect(spoken("+ plus item") == "plus item")
        #expect(spoken("1) paren item") == "paren item")
    }

    @Test func inlineMarksInsideTableCellsAreRemoved() {
        #expect(spoken("| **Tea** | [a](b) |") == "Tea, a")
    }

    @Test func captionTextWithoutMarkdownMarksIsTrimmedAndFiltered() {
        #expect(SpeakableMarkdownFilter.captionText(fromMarkdown: "  **Done.** See [notes](https://x.y)\n") == "Done. See notes")
    }
}
