//
//  SettingsTextLengthTests.swift
//  elfhubTests
//
//  The Settings text check: row details stay within 14 words and section
//  captions and layer-card subtitles within 80 characters, read straight from
//  the app's Swift sources by `SettingsTextScanner`. A survival list pins every
//  long explanation word for word so none is lost while it moves behind an ⓘ.
//

import Foundation
import Testing
@testable import elfhub

struct SettingsTextLengthTests {

    // MARK: - The scanner itself

    @Test func findsTheDetailOfAToggleRowAndNothingElse() {
        let source = #"SettingsToggleRow(iconName: "bell", title: "A long title of many words here", detail: "Short detail.", info: "A very long explanation that is allowed to be long because it sits behind the button.", isOn: $isOn)"#
        let scannedTexts = SettingsTextScanner.scannedTexts(inSource: source, fileName: "Sample.swift")
        #expect(scannedTexts.map(\.text) == ["Short detail."])
        #expect(scannedTexts.first?.argumentLabel == "detail")
    }

    @Test func readsMultiLineRawAndJoinedLiterals() {
        let source = "SettingsSection(title: \"T\", caption: \"\"\"\n        First line \\\n        same line.\n        \"\"\") {}\n"
            + "SettingsLabeledRow(title: \"T\", detail: #\"Raw \"quoted\" text\"# + \" and more\") { EmptyView() }"
        let scannedTexts = SettingsTextScanner.scannedTexts(inSource: source, fileName: "Sample.swift")
        #expect(scannedTexts.map(\.text) == ["First line same line.", "Raw \"quoted\" text and more"])
        #expect(scannedTexts.map(\.lineNumber) == [1, 5])
    }

    @Test func countsEachInterpolationAsOneWordOfTwelveCharacters() throws {
        let source = #"SettingsToggleRow(iconName: "x", title: "T", detail: "Up to \(limits.maximumSteps("a)")) steps", isOn: $isOn)"#
        let scannedText = try #require(SettingsTextScanner.scannedTexts(inSource: source, fileName: "Sample.swift").first)
        #expect(SettingsTextScanner.wordCount(of: scannedText.text) == 4)
        #expect(SettingsTextScanner.characterCount(of: scannedText.text) == "Up to  steps".count + 12)
    }

    @Test func collectsBothBranchesOfATernaryAndSkipsComments() {
        let source = """
        // SettingsToggleRow(iconName: "x", title: "T", detail: "commented out", isOn: $isOn)
        /* outer /* nested */ SettingsSection(title: "T", caption: "also commented") */
        SettingsToggleRow(iconName: "x", title: "T", detail: isOn ? "On: types for you." : "Off: // not a comment", isOn: $isOn)
        MySettingsToggleRow(detail: "a look-alike")
        """
        let scannedTexts = SettingsTextScanner.scannedTexts(inSource: source, fileName: "Sample.swift")
        #expect(scannedTexts.map(\.text) == ["On: types for you.", "Off: // not a comment"])
    }

    @Test func measuresWordsAndCharactersByTheRules() {
        #expect(SettingsTextScanner.wordCount(of: "Saves chats — only on this Mac.") == 6)
        let overLongDetail = SettingsTextScanner.ScannedText(fileName: "F.swift", lineNumber: 1, componentName: "SettingsToggleRow",
            argumentLabel: "detail", text: Array(repeating: "word", count: 15).joined(separator: " "))
        #expect(SettingsTextScanner.isOverLimit(overLongDetail))
        let caption = SettingsTextScanner.ScannedText(fileName: "F.swift", lineNumber: 1, componentName: "SettingsSection",
            argumentLabel: "caption", text: String(repeating: "c", count: 80))
        #expect(!SettingsTextScanner.isOverLimit(caption))
    }

    // MARK: - The app's own sources

    /// Every explanation that was too long when this check landed. Each must stay, word for word, in some
    /// string literal of the app (an `info:`, a `static` text) — several are privacy and network disclosures.
    /// Interpolations are written as "\u{FFFC}". An entry may change only in the commit that must change its
    /// wording, saying why.
    static let explanationsThatMustSurvive: [String] = [
        // The over-long texts the scanner reported when the check landed.
        "Takes out ums and repeats and fixes punctuation before typing. Your words stay on this Mac.",
        "Takes out ums and repeats and fixes punctuation before typing. Sends your words to your language model.",
        "For apps that don't take typed text. Briefly uses the clipboard, then puts back what was there.",
        "For 30 seconds after typing, elfhub reads that field. Names you fix go into Words to recognize. The field's text stays on this Mac and is never kept; password fields, private websites and blocked apps are never read.",
        "On: when an Elf finishes a job that could come back (uploading a file, reading a page), it saves it as a kit command without being asked. When a command fails or misses part of a list, it's fixed in the background after your request is done (it may use your browser briefly), and the chat says when the kit was updated. Each one is checked before it's kept. Off: Elfs save and fix commands only when you ask.",
        "Shared by every Elf. Elfs run a kit's commands without asking each time, except ones that post publicly, send messages, spend money, delete things or change account settings: those ask you on a card every run, showing exactly what they'll use, and never offer Always allow. elfhub reads each command's code for these as well as what its kit says. Ones that act on your screen need action mode on, and none ever types a password.",
        "Go through every setup screen a new user sees, from the welcome, filled in with your current settings. Nothing is reset.",
        "What thinks. Click a model to use it. Your ChatGPT plan, cloud APIs and models on this Mac are all under Add a model.",
        "Your Elfs can work in your apps step by step, showing where they'll act first. Press Esc, or touch the mouse or keyboard, to stop at once.",
                // Elf streams: every Elf answers for itself now, so the report row, the memory row and the folders line say so
        // (the main Elf no longer speaks for the others, and an Elf's settings are in its profile, not a page).
        "When the Elf you're talking to finishes a task (or has a question) and you're not busy, it says so. Another Elf's report waits in its own conversation, with a badge and a notification. Off: a sound and a note in the chat, and it's mentioned in the next reply.",
        "Once a day, elfhub asks GitHub whether a newer version exists. Only the app's version is sent.",
        "Typed and spoken questions and their replies are stored only in your Library folder — never on a server.",
        "Keeps the screenshot each question sent to the model and shows it in the chat. Screenshots can contain anything on your screen; apps on the privacy blocklist are never captured.",
        "Records each click, keypress, scroll and dictation elfhub takes or is stopped from taking — the control it landed on, why it asked or didn't, and who approved it. Kept only on this Mac; typed and dictated text is never written to it.",
        // Widened when attached files were masked too: the switch covers them.
        "Before a screenshot or an attached file leaves your Mac, card numbers, social security and social insurance numbers, health card numbers and anything labelled as a patient ID, medical record number or date of birth are blacked out (in a document, hidden in its text). The text is read on this Mac.",
        "While elfhub works on your screen step by step, you can say any of these English words instead of pressing Esc: \u{FFFC}. The microphone is on only during those runs, and what it hears is recognized on this Mac and never sent anywhere. Bluetooth headsets may switch to their call microphone meanwhile.",
        "Off: the Elf works quietly and only says how it went at the end. Approval requests still appear on screen, with a chime when sound cues are on.",
        "Off: no pointer before each step and no drawing on the result. The status pill and approval cards still show.",
        "Saves every step with a screenshot before and after it, on this Mac only, so you can replay the run.",
        "When something unexpected goes wrong, elfhub offers to open a GitHub issue about it. You read and edit it first, with keys and personal details taken out, and nothing is sent unless you submit it on GitHub.",
        "Shows what your Elf says in a panel at the top of the screen, word by word as it's spoken. When the voice is off, replies always show there.",
                "Half an hour after a conversation goes quiet, each Elf sends that part to its own model once to update its notes about you (\u{FFFC}), so later turns know what you've talked about. With a model on this Mac, it never leaves it. Every change is listed in the Elf's profile, with Undo.",
        "Kits from elfhub's registry on GitHub (eshan-chawla/elfhub-kits), reviewed by elfhub's maintainer. They run without the check other kits get, and Elfs leave them as published.",
        "On: once a day elfhub reads the registry on GitHub, adds the official kits you don't have and updates the ones you do. A command or file you changed or added stays as you have it; an update only adds new commands that aren't like one of yours. It doesn't add back a kit you deleted, or one named like a kit of your own. Off: only when you press a button here.",
        "While a browser has one of these open (banks, patient portals, password vaults — and any site you add), its windows are left out of screenshots, elfhub doesn't read the page, and it won't click or type there. On by default.",
        // Texts the scanner cannot see: the old page subtitles (`subtitleInfo`), the Tools page's two paragraphs, the
        // "Steps per task" explanation, the browser-without-Accessibility note and the browser extension row.
        "Speech-to-text, the language model and the voice. Requests go straight from this app to the services you pick — or stay on this Mac with local models. Keys are saved once, under Providers and keys.",
        "Your keys and sign-ins. Each key is saved once and used wherever its service can help: models, speech recognition, voices and web search.",
        "What your Elfs can do beyond the model: act on your screen, search the web, and use the web and your folders. Whatever you pick, the pages they open are fetched by this Mac.",
        "Packaged commands every Elf can run on its own, like loading the extension into Chrome. A kit that doesn't come with elfhub is checked before its first use.",
        "Elfs with the web switched on (every Elf you make, your main Elf included; imported Elfs start with it off) use it only in background tasks: they send their search words to the web search you picked above (DuckDuckGo unless you change it; with “the model's own search”, to your model's company inside the model call), and open web pages they were led to — search results and their links, or addresses you give them. Pages are fetched by this app straight from those sites over https, never through an elfhub server, and addresses on your own Mac or home network are refused.",
        "Elfs read and change only folders you grant them in their profile (read only unless you allow changes), and every change they make is kept so you can undo it. What they read goes to your language model like the rest of the conversation.",
        "Up to \u{FFFC} steps and \u{FFFC} of work on the screen per request, shared by every part an Elf hands over, plus up to \u{FFFC} minutes of waiting for things to load or finish (waiting uses no steps, and the model's thinking isn't counted). Press Esc to stop at any time. More steps can mean more model usage.",
        "Without Accessibility, we can't tell which site a browser shows, so browser windows are left out of what Elfs see. Turn on Accessibility in System Settings to include them.",
        // Dictate and Kits: the full texts behind the ⓘ of rows whose line was shortened (Task 9).
        "Tap the key, talk as long as you like, tap again to type it. Holding it still works too.",
        "Your speech-to-text only finishes words when you let go, so it types then. Apple's on-device recognition (macOS 26), AssemblyAI, ElevenLabs Scribe and OpenAI live can type as you speak.",
        "Finished words go in at each pause, and stop the moment you click elsewhere. In apps that only take typed keys, they wait while you hold the key.",
        "Through Ollama. It starts loading when you press the Dictate key, so it's ready when you let go.",
        "Your words are typed as heard until the list shows this model on this Mac.",
        "Say a phrase like “my address” while dictating, and the text you saved for it is typed instead. Saved on this Mac only.",
        "To share one of your kits, choose Publish… in its menu above. elfhub saves it as a .kit and opens the registry's upload page on GitHub, where you propose it. It's listed here once elfhub's maintainer has reviewed it and added it to the registry.",
        "Lets your Elf read the page in your browser straight from the page itself — faster and more complete than reading the screen. Clicks still ask as usual. Kits you add can also run their page commands on their own sites, in tabs the extension opens and closes.",
        // Fallback models: the privacy rule behind the "If it can't answer, use…" section's ⓘ.
        "A model on this Mac or your network uses a cloud fallback only when you allow it.",
    ]

    @Test func modelsPageComputedTextsStayShort() {
        for transcriptionProviderChoice in TranscriptionProviderChoice.allCases {
            for chosenLanguageCode in [nil, "fr"] as [String?] {
                let shortExplanation = SpeechRecognitionLanguageSettings.shortExplanation(
                    for: transcriptionProviderChoice,
                    chosenLanguageCode: chosenLanguageCode
                )
                #expect(SettingsTextScanner.wordCount(of: shortExplanation) <= 14, "\(shortExplanation)")
            }
        }
    }

    @Test func toolsAndGeneralComputedTextsStayShort() {
        for executionMode in ScreenActionExecutionMode.allCases {
            #expect(SettingsTextScanner.wordCount(of: ScreenActionModeControls.shortExplanation(for: executionMode)) <= 14)
        }
        for webSearchServicePreset in WebSearchServicePreset.allCases {
            #expect(SettingsTextScanner.wordCount(of: webSearchServicePreset.shortExplanation) <= 14, "\(webSearchServicePreset)")
        }
        // The model's own search is the only line shown for that choice: it keeps the cost and the fallback.
        #expect(WebSearchServicePreset.modelsOwnSearch.shortExplanation.contains("1¢"))
        #expect(WebSearchServicePreset.modelsOwnSearch.shortExplanation.contains("DuckDuckGo"))
        #expect(SettingsTextScanner.wordCount(of: BrowserExtensionDescriptions.settingsRowShort) <= 14)
        #expect(SettingsTextScanner.wordCount(of: ScreenAgentSettings.screenAgentShortExplanationDetail) <= 14)
    }

    @Test func controlsAndKitsComputedTextsStayShort() {
        for keyBehavior in DictationKeyBehavior.allCases {
            let keyBehaviorDetail = DictationKeyBehaviorPicker.detailText(for: keyBehavior)
            #expect(SettingsTextScanner.wordCount(of: keyBehaviorDetail.shortText) <= 14, "\(keyBehavior)")
        }
        for typingTiming in DictationTypingTiming.allCases {
            for canTypeAsYouSpeak in [false, true] {
                let typingTimingDetail = DictationTypingTimingPicker.detailText(
                    for: typingTiming,
                    canTypeAsYouSpeakWithCurrentSpeechService: canTypeAsYouSpeak
                )
                #expect(SettingsTextScanner.wordCount(of: typingTimingDetail.shortText) <= 14, "\(typingTimingDetail.shortText)")
            }
        }
        for hasModelsOnThisMac in [false, true] {
            let languageModelDetail = DictationCleanupModelPicker.detailTextForYourLanguageModel(hasModelsOnThisMac: hasModelsOnThisMac)
            #expect(SettingsTextScanner.wordCount(of: languageModelDetail.shortText) <= 14, "\(languageModelDetail.shortText)")
        }
        // A model listed this session gets the short line; an unlisted one gets the full problem message.
        #expect(SettingsTextScanner.wordCount(of: DictationCleanupModelPicker.shortDetailTextForModelOnThisMac(
            ollamaModelName: "llama3.2:3b", localModelNamesReadThisSession: ["llama3.2:3b"])) <= 14)
        #expect(SettingsTextScanner.wordCount(of: DictationSnippetsRow.emptySummaryShortText) <= 14)
    }

    @Test func theScanFindsTheSettingsPages() throws {
        let scannedTexts = try SettingsTextScanner.scannedTextsInAppSources()
        #expect(scannedTexts.count >= 30)
        #expect(scannedTexts.contains { $0.fileName == "MainAppSettingsViews.swift" })
        #expect(!scannedTexts.contains { SettingsTextScanner.exemptFileNames.contains($0.fileName) })
    }

    @Test func settingsTextsStayShort() throws {
        let overLongTexts = try SettingsTextScanner.scannedTextsInAppSources().filter(SettingsTextScanner.isOverLimit)
        #expect(overLongTexts.isEmpty, "Over-long Settings texts:\n\(overLongTexts.map(\.reportLine).joined(separator: "\n"))")
    }

    /// The same limits hold in every language the string catalog has a translation for (F3 adds Spanish and Hindi).
    @Test func settingsTextsStayShortInEveryLanguage() throws {
        let catalog = try StringCatalogScanner.loadCatalog()
        let overLongTranslations = SettingsTextScanner.overLongTranslations(
            of: try SettingsTextScanner.scannedTextsInAppSources(), in: catalog
        )
        #expect(overLongTranslations.isEmpty, "Over-long translated Settings texts:\n\(overLongTranslations.joined(separator: "\n"))")
    }

    /// The per-language check above measures every language the catalog has; this makes sure the shipped ones are
    /// among them and really measured (a translation lost from the catalog would make the check pass on nothing).
    @Test func theShippedLanguagesAreMeasured() throws {
        let catalog = try StringCatalogScanner.loadCatalog()
        #expect(catalog.languagesWithTranslations.isSuperset(of: StringCatalogTests.shippedTranslationLanguages))
        let entriesByNormalizedKey = catalog.entriesByNormalizedKey()
        let scannedTexts = try SettingsTextScanner.scannedTextsInAppSources()
        for language in StringCatalogTests.shippedTranslationLanguages {
            let measuredTextCount = scannedTexts.filter { entriesByNormalizedKey[$0.text]?.valuesByLanguage[language]?.isEmpty == false }.count
            #expect(measuredTextCount == scannedTexts.count, "\(language): \(measuredTextCount) of \(scannedTexts.count) Settings texts translated")
        }
    }

    /// Row details built in code (the pickers' and modes' short lines) are measured in every language too: each
    /// English line found as a catalog key has its translations held to the same 14 words.
    @Test func computedRowDetailsStayShortInEveryLanguage() throws {
        var computedEnglishDetails: [String] = []
        for transcriptionProviderChoice in TranscriptionProviderChoice.allCases {
            computedEnglishDetails.append(SpeechRecognitionLanguageSettings.shortExplanation(for: transcriptionProviderChoice, chosenLanguageCode: nil))
        }
        computedEnglishDetails += ScreenActionExecutionMode.allCases.map { ScreenActionModeControls.shortExplanation(for: $0) }
        computedEnglishDetails += WebSearchServicePreset.allCases.map(\.shortExplanation)
        computedEnglishDetails += [BrowserExtensionDescriptions.settingsRowShort, ScreenAgentSettings.screenAgentShortExplanationDetail,
                                   DictationSnippetsRow.emptySummaryShortText]
        computedEnglishDetails += DictationKeyBehavior.allCases.map { DictationKeyBehaviorPicker.detailText(for: $0).shortText }
        for typingTiming in DictationTypingTiming.allCases {
            for canTypeAsYouSpeak in [false, true] {
                computedEnglishDetails.append(DictationTypingTimingPicker.detailText(
                    for: typingTiming, canTypeAsYouSpeakWithCurrentSpeechService: canTypeAsYouSpeak
                ).shortText)
            }
        }
        let entriesByKey = Dictionary(try StringCatalogScanner.loadCatalog().entries.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var measuredDetailCount = 0
        var overLongTranslations: [String] = []
        for englishDetail in Set(computedEnglishDetails) {
            guard let entry = entriesByKey[englishDetail] else { continue }
            measuredDetailCount += 1
            for (language, values) in entry.valuesByLanguage where language != "en" {
                for value in values where SettingsTextScanner.wordCount(of: StringCatalogScanner.normalized(catalogKey: value)) > 14 {
                    overLongTranslations.append("[\(language)] \(value)")
                }
            }
        }
        #expect(measuredDetailCount >= 10, "the computed details should be found in the catalog")
        #expect(overLongTranslations.isEmpty, "Over-long translated row details:\n\(overLongTranslations.joined(separator: "\n"))")
    }

    @Test func measuresATranslationByItsEnglishTextsLimit() {
        let englishDetail = SettingsTextScanner.ScannedText(fileName: "F.swift", lineNumber: 3, componentName: "SettingsToggleRow",
            argumentLabel: "detail", text: "Types \u{FFFC} words for you.")
        let catalog = StringCatalogScanner.Catalog(sourceLanguage: "en", entries: [
            .init(key: "Types %lld words for you.", comment: "c", extractionState: nil, shouldTranslate: true, valuesByLanguage: [
                "es": ["Escribe %lld palabras por ti."],
                "xx": [Array(repeating: "palabra", count: 14).joined(separator: " ") + " %lld"],
            ]),
        ])
        let reportLines = SettingsTextScanner.overLongTranslations(of: [englishDetail], in: catalog)
        #expect(reportLines.count == 1)
        #expect(reportLines.first?.hasPrefix("[xx] F.swift:3") == true)
    }

    /// Every measured Settings text is localized, so a translation can be measured at all.
    @Test func everyMeasuredSettingsTextIsInTheCatalog() throws {
        let entriesByNormalizedKey = try StringCatalogScanner.loadCatalog().entriesByNormalizedKey()
        let unlocalizedTexts = try SettingsTextScanner.scannedTextsInAppSources().filter { entriesByNormalizedKey[$0.text] == nil }
        #expect(unlocalizedTexts.isEmpty, "Settings texts not in the catalog:\n\(unlocalizedTexts.map(\.reportLine).joined(separator: "\n"))")
    }

    /// If a counted component or label is renamed (or its calls stop being found), the check would silently
    /// pass with nothing to measure; this fails instead.
    @Test func everyCountedComponentAndLabelIsStillScanned() throws {
        let scannedTexts = try SettingsTextScanner.scannedTextsInAppSources()
        let scannedKeys = Set(scannedTexts.map { "\($0.componentName).\($0.argumentLabel)" })
        for countedKey in SettingsTextScanner.limitsByComponentAndLabel.keys {
            #expect(scannedKeys.contains(countedKey), "No scanned Settings text for \(countedKey)")
        }
    }

    @Test func everyLongExplanationStillExistsWordForWord() throws {
        let allLiterals = try SettingsTextScanner.appSourceFileURLs()
            .flatMap { SettingsTextScanner.allStringLiterals(inSource: try String(contentsOf: $0, encoding: .utf8)) }
        for explanation in Self.explanationsThatMustSurvive {
            #expect(allLiterals.contains { $0.contains(explanation) }, "Missing: \(explanation.prefix(60))…")
        }
    }
}
