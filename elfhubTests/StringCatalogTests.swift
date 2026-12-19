//
//  StringCatalogTests.swift
//  elfhubTests
//
//  The string catalog check: every localized literal in the app's sources is in elfhub/Localizable.xcstrings, no
//  entry there is left over from text that is gone, every entry has a comment for translators, and every translation
//  (or English plural variant) takes the same format arguments as its key. InfoPlist.xcstrings carries the
//  permission prompts, word for word as the app's Info.plist has them.
//

import Foundation
import Testing
@testable import elfhub

struct StringCatalogTests {

    // MARK: - The scanner itself

    @Test func findsSwiftUILiteralsAndLocalizedStringsButNotPlainStrings() {
        let source = #"""
        Text("Hello")
        Button("Save \(name)") { }
        Text(verbatim: "Not a key")
        Text("Joined " + suffix)
        let plain = "Not a key either"
        let shown = String(localized: "Shown \(count) times", comment: "Where it shows.")
        // Text("commented out")
        .help("Opens it")
        .keyboardShortcut("k")
        """#
        let usedKeys = StringCatalogScanner.usedKeys(inSource: source, fileName: "Sample.swift")
        #expect(usedKeys.map(\.text) == ["Hello", "Save \u{FFFC}", "Shown \u{FFFC} times", "Opens it"])
    }

    @Test func findsALocalizedStringInsideAnotherLiteralsInterpolation() {
        let source = #"""
        let page = "<p>\(String(localized: "You can close this tab.", comment: "Browser page."))</p>"
        """#
        let nestedKeys = StringCatalogScanner.localizedKeysNestedInInterpolations(inSource: source, fileName: "Sample.swift")
        #expect(nestedKeys.map(\.text) == ["You can close this tab."])
    }

    @Test func normalizesFormatSpecifiersLikeInterpolations() {
        #expect(StringCatalogScanner.normalized(catalogKey: "%lld files in %@") == "\u{FFFC} files in \u{FFFC}")
        #expect(StringCatalogScanner.normalized(catalogKey: "100%% sure, %1$@") == "100% sure, \u{FFFC}")
        #expect(StringCatalogScanner.formatSpecifierConversions(in: "%2$@ has %1$lld") == ["%lld", "%@"])
        #expect(StringCatalogScanner.formatSpecifierConversions(in: "%.1f%% of %@") == ["%f", "%@"])
    }

    @Test func readsAPluralSubstitutionAsItsArgument() throws {
        let localization: [String: Any] = [
            "stringUnit": ["state": "translated", "value": "Changed by %1$@, and %#@earlier@."],
            "substitutions": ["earlier": ["argNum": 2, "formatSpecifier": "lld", "variations": ["plural": [
                "one": ["stringUnit": ["state": "translated", "value": "%arg earlier change"]],
                "other": ["stringUnit": ["state": "translated", "value": "%arg earlier changes"]],
            ]]]],
        ]
        let values = StringCatalogScanner.stringUnitValuesForTesting(in: localization)
        #expect(values == ["Changed by %1$@, and %2$lld."])
        #expect(StringCatalogScanner.formatSpecifierConversions(in: values[0])
                == StringCatalogScanner.formatSpecifierConversions(in: "Changed by %@, and %lld."))
    }

    /// The compiler's keys come with their exact specifiers, and a `.stringsdata` left from a deleted source is skipped.
    @Test func readsTheCompilersExactKeysAndSkipsGoneSources() throws {
        let buildFolderURL = FileManager.default.temporaryDirectory.appendingPathComponent("stringsdata-\(UUID().uuidString)/Build")
        defer { try? FileManager.default.removeItem(at: buildFolderURL.deletingLastPathComponent()) }
        let appBundleURL = buildFolderURL.appendingPathComponent("Products/Debug/elfhub.app")
        let objectsFolderURL = buildFolderURL.appendingPathComponent("Intermediates.noindex/elfhub.build/Debug/elfhub.build/Objects-normal/arm64")
        try FileManager.default.createDirectory(at: objectsFolderURL, withIntermediateDirectories: true)
        func writeStringsData(named fileName: String, sourcePath: String, key: String) throws {
            let object: [String: Any] = [
                "source": sourcePath, "version": 1,
                "tables": ["Localizable": [["key": key, "comment": "x", "location": ["startingLine": 3, "startingColumn": 1]]]],
            ]
            try JSONSerialization.data(withJSONObject: object).write(to: objectsFolderURL.appendingPathComponent(fileName))
        }
        try writeStringsData(named: "Here.stringsdata", sourcePath: #filePath, key: "%lld files")
        try writeStringsData(named: "Gone.stringsdata", sourcePath: "/nonexistent/Gone.swift", key: "Gone text")
        let compilerKeys = StringCatalogScanner.compilerKeysForTheAppSources(appBundleURL: appBundleURL)
        #expect(Set(compilerKeys.keys) == ["%lld files"], "exact, so “%@ files” would not match it")
    }

    // MARK: - The app's catalog

    @Test func everyLocalizedLiteralInTheSourcesIsInTheCatalog() throws {
        let catalog = try StringCatalogScanner.loadCatalog()
        let normalizedCatalogKeys = Set(catalog.entries.map { StringCatalogScanner.normalized(catalogKey: $0.key) })
        let missingKeys = try StringCatalogScanner.usedKeysInAppSources().filter { !normalizedCatalogKeys.contains($0.text) }
        #expect(missingKeys.isEmpty, """
            Not in elfhub/Localizable.xcstrings (build, then run swift scripts/strings/update-string-catalog.swift):
            \(missingKeys.map(\.reportLine).joined(separator: "\n"))
            """)
    }

    @Test func theScanFindsTheAppsStrings() throws {
        #expect(try StringCatalogScanner.usedKeysInAppSources().count >= 500)
        #expect(try StringCatalogScanner.loadCatalog().entries.count >= 500)
    }

    /// Exact keys, as the compiler wrote them for this build: a key whose specifier changed type (`%@` to `%lld`) is
    /// missing here even though the source scan, which reads every specifier alike, finds it.
    @Test func everyKeyTheCompilerFoundIsInTheCatalogExactly() throws {
        let compilerKeys = StringCatalogScanner.compilerKeysForTheAppSources()
        try #require(!compilerKeys.isEmpty, "No .stringsdata beside the test host; the app is built with SWIFT_EMIT_LOC_STRINGS = YES.")
        let catalogKeys = Set(try StringCatalogScanner.loadCatalog().entries.map(\.key))
        let missingKeys = compilerKeys.filter { !catalogKeys.contains($0.key) }.flatMap(\.value)
        #expect(missingKeys.isEmpty, """
            Not in elfhub/Localizable.xcstrings as the compiler writes them (run swift scripts/strings/update-string-catalog.swift):
            \(missingKeys.map(\.reportLine).sorted().joined(separator: "\n"))
            """)
    }

    /// Stale is judged from the compiler's own keys for this build, not from a mark the sync script leaves.
    @Test func noCatalogEntryIsStale() throws {
        let compilerKeys = StringCatalogScanner.compilerKeysForTheAppSources()
        try #require(!compilerKeys.isEmpty, "No .stringsdata beside the test host; the app is built with SWIFT_EMIT_LOC_STRINGS = YES.")
        let staleKeys = try StringCatalogScanner.loadCatalog().entries.filter { entry in
            entry.extractionState == "stale" || compilerKeys[entry.key] == nil
        }
        #expect(staleKeys.isEmpty, """
            Catalog entries no source uses any more (run swift scripts/strings/update-string-catalog.swift, or move a translation):
            \(staleKeys.map(\.key).joined(separator: "\n"))
            """)
    }

    /// A space at either end of a key is invisible to a translator and easily lost; sentences are joined in code.
    @Test func noKeyStartsOrEndsWithASpace() throws {
        let paddedKeys = try StringCatalogScanner.loadCatalog().entries.map(\.key).filter { $0 != $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        #expect(paddedKeys.isEmpty, "Keys with a space at an end:\n\(paddedKeys.map { "“\($0)”" }.joined(separator: "\n"))")
    }

    @Test func everyEntryHasACommentForTranslators() throws {
        let uncommentedKeys = try StringCatalogScanner.loadCatalog().entries.filter {
            $0.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        #expect(uncommentedKeys.isEmpty, "Entries without a comment:\n\(uncommentedKeys.map(\.key).joined(separator: "\n"))")
    }

    @Test func everyVariantTakesTheSameArgumentsAsItsKey() throws {
        for entry in try StringCatalogScanner.loadCatalog().entries {
            let keyConversions = StringCatalogScanner.formatSpecifierConversions(in: entry.key)
            for (language, values) in entry.valuesByLanguage {
                for value in values {
                    #expect(StringCatalogScanner.formatSpecifierConversions(in: value) == keyConversions,
                            "\(language): “\(value)” doesn't take the arguments of “\(entry.key)”")
                }
            }
        }
    }

    // MARK: - Words the app matches

    /// Every word or phrase a matcher compares the user's words with: stop words, spoken and typed answers to a
    /// card, the word that resumes a paused run and the verbs a spoken yes must say.
    @MainActor
    static var matchedWordsAndPhrases: Set<String> {
        var matchedWords = Set(SpokenStopCommand.stopWordsAndPhrasesAsShown)
        matchedWords.formUnion(SpokenConfirmationParser.affirmativePhrases)
        matchedWords.formUnion(SpokenConfirmationParser.negativePhrases)
        matchedWords.formUnion(SpokenConfirmationParser.affirmativeFillerWords)
        matchedWords.formUnion(ElfEffectApprovalTypedAnswer.allTypedAnswers)
        matchedWords.formUnion(ScreenAgentSteering.stopWords)
        matchedWords.formUnion(ScreenAgentSteering.stopPhrases.map { $0.joined(separator: " ") })
        matchedWords.insert(ScreenAgentRunWording.resumeMessageText)
        matchedWords.formUnion(ConsentPolicy.launcherReturnConfirmationVerbKeywords)
        matchedWords.formUnion(TerminalCommandEffect.spokenYesVerbKeywords)
        return matchedWords
    }

    /// The words translatable text tells the user to say or type: each quoted part (“go”, "yes, run") and the
    /// word right after "say" or "type" ("type allow").
    static func wordsNamedForTheUser(in text: String) -> [String] {
        var namedWords: [String] = []
        let quotedPattern = #"[“"]([^”"]+)[”"]"#
        let afterSayOrTypePattern = #"(?i)\b(?:say|type)\s+([A-Za-z']+)"#
        for pattern in [quotedPattern, afterSayOrTypePattern] {
            let expression = try! NSRegularExpression(pattern: pattern)
            for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let wordRange = Range(match.range(at: 1), in: text) else { continue }
                namedWords.append(String(text[wordRange]))
            }
        }
        return namedWords
    }

    /// A named word is a matched one when it is one, or starts with one before a comma ("yes, run").
    @MainActor
    static func isAMatchedWord(_ namedWord: String) -> Bool {
        let normalizedWord = namedWord.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!?,;: "))
        if matchedWordsAndPhrases.contains(normalizedWord) { return true }
        if let firstPart = normalizedWord.split(separator: ",").first, normalizedWord.contains(",") {
            return matchedWordsAndPhrases.contains(String(firstPart).trimmingCharacters(in: .whitespaces))
        }
        return false
    }

    @MainActor
    @Test func theMatchedWordsCheckFindsThem() {
        #expect(Self.wordsNamedForTheUser(in: "Or just say “go”.").contains { Self.isAMatchedWord($0) })
        #expect(Self.wordsNamedForTheUser(in: "Say “yes, run”, or type allow.").filter { Self.isAMatchedWord($0) }.count == 2)
        #expect(!Self.wordsNamedForTheUser(in: "Say “%@”, or type %@.").contains { Self.isAMatchedWord($0) })
        #expect(!Self.wordsNamedForTheUser(in: "Turn on its “Allow User Scripts” switch.").contains { Self.isAMatchedWord($0) })
    }

    /// A translator could change a word the app matches in English, and the text would then promise a word that
    /// does nothing: such words go into the text as arguments, filled in from the matcher's own constants.
    @MainActor
    @Test func noTranslatableTextNamesAWordTheAppMatches() throws {
        var offendingTexts: [String] = []
        for entry in try StringCatalogScanner.loadCatalog().entries where entry.shouldTranslate {
            let englishTexts = [entry.key] + (entry.valuesByLanguage["en"] ?? [])
            for englishText in englishTexts {
                let matchedWords = Self.wordsNamedForTheUser(in: englishText).filter { Self.isAMatchedWord($0) }
                if !matchedWords.isEmpty {
                    offendingTexts.append("\(matchedWords): \(englishText)")
                }
            }
        }
        #expect(offendingTexts.isEmpty, """
            Translatable text names a word the app matches in English; pass it as an argument from the matcher instead:
            \(offendingTexts.joined(separator: "\n"))
            """)
    }

    @MainActor
    @Test func theHintsNameTheMatchersOwnWords() {
        #expect(SpokenConfirmationParser.affirmativePhrases.contains(SpokenConfirmationParser.shortestSpokenYes))
        #expect(SpokenConfirmationParser.affirmativePhrases.contains(SpokenConfirmationParser.plainSpokenYes))
        #expect(ElfEffectApprovalTypedAnswer.interpret(ElfEffectApprovalTypedAnswer.typedAllowWord, cardOffersAlwaysAllow: false) == .allowOnce)
        #expect(ElfEffectApprovalGate.spokenAnswerRefusalHint.contains(ElfEffectApprovalTypedAnswer.typedAllowWord))
        #expect(ElfEffectApprovalGate.spokenYesNeedsItsVerbHint(verb: "run").contains("yes, run"))
        #expect(SpokenConfirmationParser.interpret("yes, run", requiredVerbKeywords: ["run"]) == .confirmed)
        #expect(ScreenWorkForTurn.macWentToSleepReply.contains("\u{201C}\(ScreenAgentRunWording.resumeMessageText)\u{201D}"))
    }

    /// English plural variants reach the built app: one and other read right, and a count beside another
    /// argument varies through its substitution.
    @Test func englishPluralVariantsAreUsedByTheApp() {
        func formatted(_ key: String, _ arguments: CVarArg...) -> String {
            String(format: NSLocalizedString(key, bundle: .main, comment: ""), locale: Locale(identifier: "en"), arguments: arguments)
        }
        #expect(formatted("Keep the name to %lld characters or fewer.", 1) == "Keep the name to 1 character or fewer.")
        #expect(formatted("Keep the name to %lld characters or fewer.", 40) == "Keep the name to 40 characters or fewer.")
        #expect(formatted("%lld of %lld steps", 1, 1) == "1 of 1 step")
        #expect(formatted("%lld of %lld steps", 1, 3) == "1 of 3 steps")
        #expect(formatted("%@ and %lld more", "Tom", 1) == "Tom and 1 more")
        #expect(formatted("You've used %lld%% of your monthly spend limit.", 80) == "You've used 80% of your monthly spend limit.")
        #expect(formatted("Automatic: %@. %lld of your own voices are in the menu too.", "Rachel", 1)
                == "Automatic: Rachel. 1 of your own voices is in the menu too.")
    }

    /// The permission prompts macOS shows come from the Info.plist; their catalog keeps the same English, so a
    /// change in one place can't leave the other behind.
    @Test func thePermissionPromptsAreInTheirCatalogWordForWord() throws {
        let infoPlistCatalog = try StringCatalogScanner.loadCatalog(named: "InfoPlist.xcstrings")
        let infoDictionary = try #require(Bundle.main.infoDictionary)
        let usageDescriptionKeys = infoDictionary.keys.filter { $0.hasSuffix("UsageDescription") }
        #expect(!usageDescriptionKeys.isEmpty)
        for usageDescriptionKey in usageDescriptionKeys {
            let entry = try #require(infoPlistCatalog.entries.first { $0.key == usageDescriptionKey }, "\(usageDescriptionKey)")
            #expect(entry.valuesByLanguage[infoPlistCatalog.sourceLanguage] == [infoDictionary[usageDescriptionKey] as? String ?? ""],
                    "\(usageDescriptionKey)")
            #expect(!entry.comment.isEmpty)
        }
    }
}
