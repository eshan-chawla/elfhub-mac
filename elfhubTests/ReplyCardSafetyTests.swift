//
//  ReplyCardSafetyTests.swift
//  elfhubTests
//
//  What a card may reach: a files card opens only files in the Elf's own
//  folder (or the chat's attachments), never an app or a script; a source
//  card opens only a web address, and only when the user clicks it, so
//  nothing about a card is fetched. Speech never reads a card's JSON, and a
//  saved chat keeps the reply's raw markdown so its cards draw again.
//

import Foundation
import Testing
@testable import elfhub

struct ReplyCardFileLocatorTests {

    private func makeHomeWithFiles() throws -> (home: ElfHome, homeFolderURL: URL, outsideFolderURL: URL) {
        let testFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-reply-card-tests-\(UUID().uuidString)", isDirectory: true)
        let homeFolderURL = testFolderURL.appendingPathComponent("elf", isDirectory: true)
        let outsideFolderURL = testFolderURL.appendingPathComponent("outside", isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: homeFolderURL.appendingPathComponent("files"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: homeFolderURL.appendingPathComponent(".elfhub"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: outsideFolderURL, withIntermediateDirectories: true)
        try Data("report".utf8).write(to: homeFolderURL.appendingPathComponent("files/report.md"))
        try Data("{}".utf8).write(to: homeFolderURL.appendingPathComponent("elf.json"))
        try Data("secret".utf8).write(to: homeFolderURL.appendingPathComponent(".elfhub/state.json"))
        try Data("private".utf8).write(to: outsideFolderURL.appendingPathComponent("private.txt"))
        try fileManager.createSymbolicLink(
            at: homeFolderURL.appendingPathComponent("files/escape"),
            withDestinationURL: outsideFolderURL
        )
        return (ElfHome(directory: homeFolderURL), homeFolderURL, outsideFolderURL)
    }

    @Test func aFileInTheElfsFolderIsAllowed() throws {
        let (home, homeFolderURL, _) = try makeHomeWithFiles()
        defer { try? FileManager.default.removeItem(at: homeFolderURL.deletingLastPathComponent()) }
        let reachableFile = ReplyCardFileLocator(elfHome: home, attachmentsFolderURL: nil).reachableFile(forCardPath: "files/report.md")
        #expect(reachableFile?.fileURL.lastPathComponent == "report.md")
        #expect(reachableFile?.opensWithDefaultApp == true)
        #expect(home.replyCardFile(forCardPath: "files/report.md") == reachableFile)
    }

    @Test(arguments: [
        "/etc/hosts",                   // an absolute path
        "~/Documents/x.txt",            // the user's home
        "../outside/private.txt",       // climbing out
        "files/escape/private.txt",     // a link that leads out
        "elf.json",                     // the app's own files
        ".elfhub/state.json",
        "files/missing.md",             // nothing there
        "",
    ])
    func aPathOutsideTheAllowedFoldersIsRefused(cardPath: String) throws {
        let (home, homeFolderURL, _) = try makeHomeWithFiles()
        defer { try? FileManager.default.removeItem(at: homeFolderURL.deletingLastPathComponent()) }
        #expect(ReplyCardFileLocator(elfHome: home, attachmentsFolderURL: nil).reachableFile(forCardPath: cardPath) == nil)
    }

    @Test func withoutAnElfFolderNothingIsAllowed() {
        #expect(ReplyCardFileLocator.none.reachableFile(forCardPath: "files/report.md") == nil)
        #expect(ReplyCardFileLocator(elf: nil, attachmentsFolderURL: nil) == .none)
    }

    @Test func aFileAmongTheChatsAttachmentsIsAllowedButNothingBesideIt() throws {
        let (_, homeFolderURL, outsideFolderURL) = try makeHomeWithFiles()
        defer { try? FileManager.default.removeItem(at: homeFolderURL.deletingLastPathComponent()) }
        let attachmentsFolderURL = homeFolderURL.deletingLastPathComponent().appendingPathComponent("attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: attachmentsFolderURL, withIntermediateDirectories: true)
        try Data("pdf".utf8).write(to: attachmentsFolderURL.appendingPathComponent("invoice.pdf"))

        let attachmentsLocator = ReplyCardFileLocator(elfHome: nil, attachmentsFolderURL: attachmentsFolderURL)
        #expect(attachmentsLocator.reachableFile(forCardPath: "invoice.pdf") != nil)
        #expect(attachmentsLocator.reachableFile(forCardPath: "../outside/private.txt") == nil)
        #expect(attachmentsLocator.reachableFile(forCardPath: outsideFolderURL.appendingPathComponent("private.txt").path) == nil)
    }

    @Test func documentsOpenButAppsScriptsAndFoldersAreOnlyShownInFinder() throws {
        let testFolderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-reply-card-open-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: testFolderURL) }
        try FileManager.default.createDirectory(at: testFolderURL, withIntermediateDirectories: true)
        let home = ElfHome(directory: testFolderURL)

        func makeFile(_ fileName: String, executable: Bool = false) throws -> String {
            let fileURL = testFolderURL.appendingPathComponent(fileName)
            try Data("x".utf8).write(to: fileURL)
            if executable {
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fileURL.path)
            }
            return fileName
        }

        for documentName in ["notes.md", "data.csv", "photo.png", "report.pdf", "notes.txt"] {
            let reachableFile = home.replyCardFile(forCardPath: try makeFile(documentName))
            #expect(reachableFile?.opensWithDefaultApp == true, "\(documentName) should open")
        }
        for runnableName in ["run.command", "setup.sh", "tool.py", "page.html", "link.webloc", "x.terminal", "a.scpt"] {
            let reachableFile = home.replyCardFile(forCardPath: try makeFile(runnableName))
            #expect(reachableFile?.opensWithDefaultApp == false, "\(runnableName) should only be shown in Finder")
        }
        #expect(home.replyCardFile(forCardPath: try makeFile("notes-but-executable.txt", executable: true))?.opensWithDefaultApp == false)

        try FileManager.default.createDirectory(at: testFolderURL.appendingPathComponent("Folder.app", isDirectory: true), withIntermediateDirectories: true)
        #expect(home.replyCardFile(forCardPath: "Folder.app")?.opensWithDefaultApp == false)
    }

    /// The card asks again at the click: a file swapped for a link that
    /// leads out of the folder after the card was drawn no longer opens.
    @Test func aFileSwappedForALinkLeadingOutIsRefusedWhenCheckedAgain() throws {
        let (home, homeFolderURL, outsideFolderURL) = try makeHomeWithFiles()
        defer { try? FileManager.default.removeItem(at: homeFolderURL.deletingLastPathComponent()) }
        let fileLocator = ReplyCardFileLocator(elfHome: home, attachmentsFolderURL: nil)
        #expect(fileLocator.reachableFile(forCardPath: "files/report.md") != nil)

        let reportURL = homeFolderURL.appendingPathComponent("files/report.md")
        try FileManager.default.removeItem(at: reportURL)
        try FileManager.default.createSymbolicLink(at: reportURL, withDestinationURL: outsideFolderURL.appendingPathComponent("private.txt"))
        #expect(fileLocator.reachableFile(forCardPath: "files/report.md") == nil)
    }
}

struct ReplyCardSourceLinkTests {

    @Test func onlyWebAddressesWithAHostCanBeOpened() {
        #expect(ReplyCardSourceLink.openableURL(fromAddress: "https://example.com/notes?x=1")?.host == "example.com")
        #expect(ReplyCardSourceLink.openableURL(fromAddress: " http://example.com ") != nil)
        for refusedAddress in [
            "file:///etc/hosts", "javascript:alert(1)", "mailto:a@b.c", "elfhub://open", "ftp://example.com",
            "https://", "example.com", "", "https://user:pass@example.com",
        ] {
            #expect(ReplyCardSourceLink.openableURL(fromAddress: refusedAddress) == nil, "\(refusedAddress) should not open")
        }
    }

    @Test func theAddressIsShownAsItsWholeHostAndThenItsPath() {
        #expect(ReplyCardSourceLink.displayedAddress(fromAddress: "https://www.example.com/a/b?q=1#top")
            == .init(host: "www.example.com", pathAndQuery: "/a/b?q=1#top"))
        #expect(ReplyCardSourceLink.displayedAddress(fromAddress: "https://Example.COM:8443/")
            == .init(host: "example.com:8443", pathAndQuery: ""))
        #expect(ReplyCardSourceLink.displayedAddress(fromAddress: "not a url") == nil)
        #expect(ReplyCardSourceLink.displayedAddress(fromAddress: "javascript:alert(1)") == nil)
    }

    /// A look-alike letter (a Cyrillic "а" in "аpple.com") or an encoded
    /// host shows as the ASCII the browser really goes to, and that is
    /// exactly the address that opens.
    @Test func theHostIsShownInPunycodeSoALookAlikeCantPassForAnotherSite() {
        let lookAlikeAddress = "https://\u{0430}pple.com/login"
        #expect(ReplyCardSourceLink.displayedAddress(fromAddress: lookAlikeAddress)?.host == "xn--pple-43d.com")
        #expect(ReplyCardSourceLink.openableURL(fromAddress: lookAlikeAddress)?.absoluteString == "https://xn--pple-43d.com/login")
        #expect(ReplyCardSourceLink.displayedAddress(fromAddress: "https://bücher.de/x")?.host == "xn--bcher-kva.de")
        #expect(ReplyCardSourceLink.displayedAddress(fromAddress: "https://exa%6Dple.com/p")?.host == "example.com")
        #expect(ReplyCardSourceLink.openableURL(fromAddress: "https://exa%6Dple.com/p")?.absoluteString == "https://example.com/p")
    }

    /// Parsing a source card is pure: it yields text and an address and
    /// fetches nothing (no favicon, no preview). Opening happens only in the
    /// view's click handler, through `openableURL`.
    @Test func parsingASourceCardKeepsOnlyText() {
        let replyMarkdown = "```elfhub-source\n{\"title\": \"T\", \"url\": \"https://example.com\"}\n```"
        let segments = ReplyCardParser.segments(fromReplyMarkdown: replyMarkdown)
        guard case let .card(.source(sources)) = segments.first else {
            Issue.record("the source card didn't parse")
            return
        }
        #expect(sources.sources == [ReplyCardSourceEntry(title: "T", address: "https://example.com", note: nil)])
    }
}

@MainActor
struct ReplyCardSpeechTests {

    @Test func aCardIsNeverReadAloudOnlyMentionedOnce() {
        var speakableFilter = SpeakableMarkdownFilter()
        let spokenText = speakableFilter.speakableText(fromMarkdown: """
        Here's the comparison.
        ```elfhub-table
        {"columns": ["Plan", "Price"], "rows": [["Basic", 4]]}
        ```
        Pick whichever suits you.
        """)
        #expect(spokenText == "Here's the comparison.\n\(ReplyCardKind.table.spokenMention(shownIn: .chat))\nPick whichever suits you.")
        #expect(!spokenText.contains("{"))
        #expect(!spokenText.contains("Basic"))
    }

    @Test func eachCardKindHasAShortMentionOfWhereItIsShown() {
        for cardPlace in [ReplyCardPlace.chat, .resultPage, .screen] {
            for cardKind in ReplyCardKind.allCases {
                let spokenMention = cardKind.spokenMention(shownIn: cardPlace)
                #expect(spokenMention.hasSuffix(cardPlace.spokenPhrase + ")"))
                #expect(spokenMention.count < 40)
                // A spoken reply puts only some kinds on screen; the rest are said to be in the chat.
                var speakableFilter = SpeakableMarkdownFilter(replyCardPlace: cardPlace)
                // Said where the card closes, never at its opening fence.
                #expect(speakableFilter.speakableText(fromMarkdown: "```\(cardKind.fenceName)") == "")
                #expect(speakableFilter.speakableText(fromMarkdown: "{}\n```")
                    == cardKind.spokenMention(shownIn: cardPlace.place(forCardOfKind: cardKind)))
            }
        }
        #expect(ReplyCardKind.table.spokenMention(shownIn: .screen) == "(the table is on screen)")
        #expect(SpeakableMarkdownFilter.captionText(fromMarkdown: "```elfhub-plan\n{}\n```", replyCardPlace: .resultPage) == "(the plan is on the page)")
    }

    @Test func aCardSplitAcrossSentencesIsMentionedOnlyWhereItsFenceCloses() {
        var speakableFilter = SpeakableMarkdownFilter()
        let spokenPieces = [
            "Here you go.\n```elfhub-chart\n{\"title\": \"Sales. By month.",
            "\", \"labels\": [\"Jan\"], \"series\": [{\"values\": [1]}]}\n```\nThat's the trend.",
        ].map { speakableFilter.speakableText(fromMarkdown: $0) }
        #expect(spokenPieces[0] == "Here you go.")
        #expect(spokenPieces[1] == "\(ReplyCardKind.chart.spokenMention(shownIn: .chat))\nThat's the trend.")
    }

    /// The real path: the sentence splitter cuts a card's JSON at a full
    /// stop inside a cell, so a piece starts mid-line with ```. That's text
    /// in the JSON, never a fence, and the card stays silent to its end.
    @Test func fenceMarksInsideACardCellNeverCloseTheCardEarly() {
        let replyMarkdown = """
        Here's the plan you asked for.
        ```elfhub-table
        {"columns": ["Step"],
         "rows": [["The first one comes first. ```x```. Step two."],
         ["Step three is something to read aloud"]]}
        ```
        That's all for now, thanks for asking.
        """
        var sentenceSegmenter = SpokenSentenceSegmenter()
        var speakableFilter = SpeakableMarkdownFilter()
        let spokenSegments = sentenceSegmenter.append(replyMarkdown) + sentenceSegmenter.finish()
        #expect(spokenSegments.contains { !$0.startsAtLineStart && $0.text.hasPrefix("```x```") })
        let spokenPieces = spokenSegments
            .map { speakableFilter.speakableText(fromMarkdown: $0.text, startsAtLineStart: $0.startsAtLineStart) }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let spokenText = spokenPieces.joined(separator: " ")
        #expect(!spokenText.contains("Step"))
        #expect(!spokenText.contains("first"))
        #expect(!spokenText.contains("{"))
        #expect(spokenText.contains(ReplyCardKind.table.spokenMention(shownIn: .chat)))
        #expect(spokenText.hasSuffix("That's all for now, thanks for asking."))
    }

    @Test func insideACardOnlyALineThatIsExactlyThreeBackticksClosesIt() {
        var speakableFilter = SpeakableMarkdownFilter()
        let spokenText = speakableFilter.speakableText(fromMarkdown: """
        ```elfhub-checklist
        ```not the end
        {"items": ["Read this aloud"]}
        ```
        After the card.
        """)
        #expect(spokenText == "\(ReplyCardKind.checklist.spokenMention(shownIn: .chat))\nAfter the card.")
    }

    @Test func aPieceCutMidLineNeverOpensAFence() {
        var speakableFilter = SpeakableMarkdownFilter()
        let spokenPiece = speakableFilter.speakableText(fromMarkdown: "```elfhub-table is how cards start.", startsAtLineStart: false)
        #expect(!spokenPiece.contains(ReplyCardKind.table.spokenMention(shownIn: .chat)))
        #expect(speakableFilter.speakableText(fromMarkdown: "The next sentence is spoken.") == "The next sentence is spoken.")
    }

    @Test func captionsSkipCardsToo() {
        let captionText = SpeakableMarkdownFilter.captionText(
            fromMarkdown: "Done.\n```elfhub-question\n{\"question\": \"Which?\"}\n```"
        )
        #expect(captionText == "Done.\n\(ReplyCardKind.question.spokenMention(shownIn: .chat))")
    }
}

@MainActor
struct ReplyCardTitleRequestTests {

    /// The chat-title request gets the reply's words, with each card (whole,
    /// broken or unclosed) as its mention, never its JSON.
    @Test func theTitleRequestCarriesACardsMentionNotItsJSON() {
        let firstReplyText = """
        Here's the comparison.
        ```elfhub-table
        {"columns": ["Plan", "Price"], "rows": [["Basic", 4]]}
        ```
        ```swift
        let kept = true
        ```
        And a broken one:
        ```elfhub-chart
        {"labels": ["a"
        """
        let titleRequest = ChatTitleGenerator.titleRequest(firstUserText: "compare plans", firstReplyText: firstReplyText)
        let sentText = titleRequest.messages.flatMap(\.content).compactMap { contentBlock -> String? in
            if case let .text(text) = contentBlock { return text }
            return nil
        }.joined(separator: "\n")
        #expect(!sentText.contains("{"))
        #expect(!sentText.contains("Basic"))
        #expect(sentText.contains(ReplyCardKind.table.spokenMention(shownIn: .chat)))
        #expect(sentText.contains(ReplyCardKind.chart.spokenMention(shownIn: .chat)))
        #expect(sentText.contains("let kept = true"))
        #expect(sentText.contains("And a broken one:"))
    }
}

@MainActor
struct ReplyCardHistoryTests {

    @Test func aSavedChatKeepsTheRawMarkdownSoCardsDrawAgain() throws {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-reply-card-history-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "elfhub-reply-card-history-\(UUID().uuidString)"
        defer {
            try? FileManager.default.removeItem(at: storageDirectoryURL)
            UserDefaults(suiteName: userDefaultsSuiteName)?.removePersistentDomain(forName: userDefaultsSuiteName)
        }
        let replyMarkdown = "Here:\n```elfhub-table\n{\"columns\": [\"A\"], \"rows\": [[\"1\"]]}\n```"
        var conversation = ChatConversation()
        _ = conversation.appendExchange(userText: "show me", inputSource: .typed)
        conversation.messages[1].text = replyMarkdown

        let firstStore = ChatConversationStore(storageDirectoryURL: storageDirectoryURL, userDefaults: UserDefaults(suiteName: userDefaultsSuiteName)!)
        firstStore.save(conversation)
        let reopenedStore = ChatConversationStore(storageDirectoryURL: storageDirectoryURL, userDefaults: UserDefaults(suiteName: userDefaultsSuiteName)!)
        let reopenedReply = try #require(reopenedStore.conversation(withIdentifier: conversation.id)?.messages[1])
        #expect(reopenedReply.text == replyMarkdown)
        #expect(ReplyCardParser.segments(fromReplyMarkdown: reopenedReply.text).contains { segment in
            if case .card(.table) = segment { return true }
            return false
        })
    }
}

@MainActor
struct ReplyCardPromptTests {

    /// Spoken and typed turns get the same prompt (so switching keeps the
    /// prompt cache), and it always explains the cards: speech only ever
    /// says a card's mention.
    @Test func theCardsAreExplainedOnEveryTurn() {
        let systemPrompt = CompanionPromptBuilder.systemPrompt(
            coordinateConvention: .imagePixels,
            guidanceEncoding: .nativeTools,
            handsScreenWorkToScreenAgent: false
        )
        for cardKind in ReplyCardKind.allCases {
            #expect(systemPrompt.contains("```\(cardKind.fenceName)"))
        }
    }

    /// The prompt's examples are themselves valid cards, so a model that
    /// copies them gets a card, not a block of text.
    @Test func everyExampleInThePromptParsesAsACard() {
        let segments = ReplyCardParser.segments(fromReplyMarkdown: CompanionPromptBuilder.replyCardInstructions)
        let parsedKinds = Set(segments.compactMap { segment -> ReplyCardKind? in
            if case let .card(replyCard) = segment { return replyCard.kind }
            return nil
        })
        #expect(parsedKinds == Set(ReplyCardKind.allCases))
    }
}

struct ReplyCardViewSourceTests {

    private func replyCardViewsSource() throws -> String {
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: repositoryRootURL.appendingPathComponent("elfhub/ReplyCardViews.swift"), encoding: .utf8)
    }

    /// Only `ElfHome` touches an Elf's folder: the card files ask it, and
    /// never look at the disk themselves.
    @Test func cardFilesNeverLookAtTheDiskThemselves() throws {
        let repositoryRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for sourceFileName in ["ReplyCard.swift", "ReplyCardViews.swift"] {
            let sourceText = try String(contentsOf: repositoryRootURL.appendingPathComponent("elfhub/\(sourceFileName)"), encoding: .utf8)
            #expect(!sourceText.contains("FileManager"), "\(sourceFileName) reads the disk itself")
        }
    }

    /// Selection on a whole card can take a click meant for a button inside
    /// it, so only the Elf's words (`ReplyCardText`) are selectable.
    @Test func onlyTheCardsTextIsSelectableNeverTheWholeCard() throws {
        let sourceText = try replyCardViewsSource()
        let selectionModifierCount = sourceText.components(separatedBy: ".textSelection(").count - 1
        #expect(selectionModifierCount == 1)
        let textViewStart = try #require(sourceText.range(of: "private struct ReplyCardText: View"))
        let selectionModifier = try #require(sourceText.range(of: ".textSelection(.enabled)"))
        let nextStructAfterTextView = try #require(sourceText.range(of: "\nprivate struct", range: textViewStart.upperBound..<sourceText.endIndex))
        #expect(selectionModifier.lowerBound > textViewStart.upperBound)
        #expect(selectionModifier.lowerBound < nextStructAfterTextView.lowerBound)
    }
}

struct ReplyCardChartColorTests {

    /// Blue keeps its five meanings (main button, selection, link, focus or
    /// a switched-on control, "working"), so a chart card never draws in it.
    @Test func chartSeriesNeverUseBlue() {
        let blueTokens = [DS.Colors.accent, DS.Colors.accentText, DS.Colors.accentTextHover, DS.Colors.igloo600, DS.Colors.chartSeries1]
        for seriesCount in 1...ReplyCardLimits.maximumChartSeries {
            let seriesColors = ReplyCardChartView.seriesColors(forSeriesCount: seriesCount)
            #expect(seriesColors.count == seriesCount)
            for seriesColor in seriesColors {
                #expect(!blueTokens.contains(seriesColor))
                #expect(seriesColor != DS.Colors.annotate)
            }
        }
        #expect(ReplyCardChartView.seriesColors(forSeriesCount: 1) == [DS.Colors.replyChartSingleSeries])
    }
}
