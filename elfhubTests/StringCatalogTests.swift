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

    // MARK: - The translations

    /// The languages elfhub ships besides English. Adding one here makes every check below hold it to the same rules.
    static let shippedTranslationLanguages: Set<String> = ["es", "hi"]

    /// The plural forms a language must give where the English varies by count (CLDR's categories for whole
    /// numbers; Spanish's "many", for a million and up, falls back to "other").
    static func requiredPluralCategories(forLanguage language: String) -> Set<String> {
        let languagesWithOnlyOtherForm: Set<String> = ["ja", "ko", "zh-Hans", "zh-Hant", "th", "vi", "id", "ms"]
        return languagesWithOnlyOtherForm.contains(language) ? ["other"] : ["one", "other"]
    }

    @Test func everyTranslatableKeyHasEveryShippedLanguage() throws {
        let catalogs = [
            try StringCatalogScanner.loadCatalog(),
            try StringCatalogScanner.loadCatalog(named: "InfoPlist.xcstrings"),
            try StringCatalogScanner.loadCatalog(named: "ServicesMenu.xcstrings"),
        ]
        for catalog in catalogs {
            for language in Self.shippedTranslationLanguages.sorted() {
                let untranslatedKeys = catalog.entries.filter { $0.shouldTranslate && ($0.valuesByLanguage[language] ?? []).isEmpty }
                #expect(untranslatedKeys.isEmpty, "\(language): \(untranslatedKeys.count) keys without a translation:\n\(untranslatedKeys.prefix(30).map(\.key).joined(separator: "\n"))")
            }
        }
    }

    /// The App Intents' parameter summaries ("Ask ${elf}: ${text}") are in the catalog with every language, and each
    /// translation keeps the key's ${…} placeholders exactly: Shortcuts fills them in by name.
    @Test func theIntentSummariesKeepTheirPlaceholdersInEveryLanguage() throws {
        let catalog = try StringCatalogScanner.loadCatalog()
        let placeholderPattern = try NSRegularExpression(pattern: #"\$\{[^}]*\}"#)
        func placeholders(in text: String) -> [String] {
            placeholderPattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
                .compactMap { Range($0.range, in: text).map { String(text[$0]) } }
                .sorted()
        }
        let summaryKeys = ["Ask ${elf}: ${text}", "Have ${elf} work on ${instruction}", "Run ${schedule} now"]
        for summaryKey in summaryKeys {
            let entry = try #require(catalog.entries.first { $0.key == summaryKey }, "\(summaryKey)")
            for language in Self.shippedTranslationLanguages.sorted() {
                #expect(!(entry.valuesByLanguage[language] ?? []).isEmpty, "[\(language)] \(summaryKey)")
            }
        }
        for entry in catalog.entries where entry.key.contains("${") {
            let keyPlaceholders = placeholders(in: entry.key)
            for (language, values) in entry.valuesByLanguage.sorted(by: { $0.key < $1.key }) {
                for value in values {
                    #expect(placeholders(in: value) == keyPlaceholders, "[\(language)] \(entry.key): \(value)")
                }
            }
        }
    }

    /// The Services menu's title is localized by its own table (ServicesMenu.strings, from ServicesMenu.xcstrings),
    /// keyed by the Info.plist's English title, word for word.
    @Test func theServicesMenuTitleIsInItsCatalogWordForWord() throws {
        let servicesMenuCatalog = try StringCatalogScanner.loadCatalog(named: "ServicesMenu.xcstrings")
        let infoDictionary = try #require(Bundle.main.infoDictionary)
        let services = try #require(infoDictionary["NSServices"] as? [[String: Any]])
        let menuTitles = services.compactMap { ($0["NSMenuItem"] as? [String: String])?["default"] }
        #expect(!menuTitles.isEmpty)
        for menuTitle in menuTitles {
            let entry = try #require(servicesMenuCatalog.entries.first { $0.key == menuTitle }, "\(menuTitle)")
            #expect(!entry.comment.isEmpty)
            for language in Self.shippedTranslationLanguages.sorted() {
                #expect(!(entry.valuesByLanguage[language] ?? []).isEmpty, "[\(language)] \(menuTitle)")
            }
        }
    }

    /// Where the English varies by count, each language gives its own plural forms, every one of them.
    @Test func pluralFormsAreCompleteInEveryLanguage() throws {
        let catalogObject = try JSONSerialization.jsonObject(with: Data(contentsOf: StringCatalogScanner.catalogURL())) as? [String: Any] ?? [:]
        let strings = catalogObject["strings"] as? [String: [String: Any]] ?? [:]
        var incompleteTranslations: [String] = []
        /// The plural categories a localization gives: its own, or (for a key with several arguments) each substitution's.
        func pluralCategoriesByPart(of localization: [String: Any]) -> [String: Set<String>] {
            var categoriesByPart: [String: Set<String>] = [:]
            if let plural = (localization["variations"] as? [String: Any])?["plural"] as? [String: Any] {
                categoriesByPart["count"] = Set(plural.keys)
            }
            let substitutions = localization["substitutions"] as? [String: Any] ?? [:]
            for case let substitution as [String: Any] in substitutions.values {
                let plural = (substitution["variations"] as? [String: Any])?["plural"] as? [String: Any] ?? [:]
                categoriesByPart["substitution"] = (categoriesByPart["substitution"] ?? []).union(plural.keys)
            }
            return categoriesByPart
        }
        for (key, entry) in strings.sorted(by: { $0.key < $1.key }) where entry["shouldTranslate"] as? Bool != false {
            let localizations = entry["localizations"] as? [String: Any] ?? [:]
            let englishParts = pluralCategoriesByPart(of: localizations["en"] as? [String: Any] ?? [:])
            guard !englishParts.isEmpty else { continue }
            for (language, rawLocalization) in localizations where language != "en" {
                let parts = pluralCategoriesByPart(of: rawLocalization as? [String: Any] ?? [:])
                let required = Self.requiredPluralCategories(forLanguage: language)
                if parts.isEmpty || parts.values.contains(where: { !required.isSubset(of: $0) }) {
                    incompleteTranslations.append("[\(language)] \(key): \(parts.mapValues { $0.sorted() })")
                }
            }
        }
        #expect(incompleteTranslations.isEmpty, "Plural forms missing:\n\(incompleteTranslations.joined(separator: "\n"))")
    }

    /// The built app carries every shipped language (Xcode compiles the catalogs into an .lproj per language).
    @Test func theAppBundleHasEveryShippedLanguage() {
        #expect(Set(Bundle.main.localizations).isSuperset(of: Self.shippedTranslationLanguages), "\(Bundle.main.localizations)")
        for language in Self.shippedTranslationLanguages {
            let languageBundle = Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))
            #expect(languageBundle?.localizedString(forKey: "Cancel", value: "«missing»", table: nil) != "«missing»", "\(language)")
        }
    }

    /// A translated count reads right: one and many, and a count beside another argument.
    @Test func translatedPluralFormsAreUsedByTheApp() throws {
        func formatted(_ key: String, language: String, _ arguments: CVarArg...) throws -> String {
            let languageBundle = try #require(Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)))
            let format = languageBundle.localizedString(forKey: key, value: nil, table: nil)
            return String(format: format, locale: Locale(identifier: language), arguments: arguments)
        }
        #expect(try formatted("Keep the name to %lld characters or fewer.", language: "es", 1) == "Usa 1 carácter o menos para el nombre.")
        #expect(try formatted("Keep the name to %lld characters or fewer.", language: "es", 40) == "Usa 40 caracteres o menos para el nombre.")
        #expect(try formatted("%lld of %lld steps", language: "es", 1, 3) == "1 de 3 pasos")
        #expect(try formatted("A message can carry %lld files at most.", language: "hi", 1).contains("1 फ़ाइल जा सकती है"))
        #expect(try formatted("A message can carry %lld files at most.", language: "hi", 5).contains("5 फ़ाइलें जा सकती हैं"))
    }

    /// The secret-field pill is one whole sentence per kind, translated whole ("tu contraseña", "tus datos de la
    /// tarjeta"); the kind's English words stay for the model, the action log and the run trace.
    @Test func theSecretFieldPillIsWordedWholeInEveryLanguage() throws {
        let kinds: [BrowserLaneSensitiveField] = [.password, .oneTimeCode, .card, .identityNumber, .bankAccount]
        for language in Self.shippedTranslationLanguages.sorted() {
            let languageBundle = try #require(Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)))
            var translatedSentences: Set<String> = []
            for kind in kinds {
                let englishKindWords = BrowserStepRules.usersTurnKindWords(kind)
                let key = "Your turn: enter the \(englishKindWords) in %@ — I'll pick up when the page moves on"
                #expect(BrowserStepRules.usersTurnText(for: kind, site: "%@") == key, "\(kind)")
                let translatedSentence = languageBundle.localizedString(forKey: key, value: "«missing»", table: nil)
                #expect(translatedSentence != "«missing»" && translatedSentence != key, "[\(language)] \(kind)")
                #expect(!translatedSentence.contains(englishKindWords), "[\(language)] \(translatedSentence)")
                translatedSentences.insert(translatedSentence)
            }
            #expect(translatedSentences.count == kinds.count, "[\(language)] each kind has its own sentence")
        }
        #expect(BrowserStepRules.usersTurnKindWords(.card) == "card details")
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
        // Examples of what to say that English-only matchers read (compared lowercased, as isAMatchedWord does).
        matchedWords.insert(TaskRequest.backgroundWorkExampleRequest.lowercased())
        matchedWords.insert(ElfScheduleRequest.outrightRequestExample.lowercased())
        return matchedWords
    }

    /// The words translatable text tells the user to say or type: each quoted part (“go”, ‘go’, "yes, run") and the
    /// word right after "say" or "type" ("type allow").
    static func wordsNamedForTheUser(in text: String) -> [String] {
        var namedWords: [String] = []
        let quotedPattern = #"[“"‘]([^”"’]+)[”"’]"#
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
        #expect(Self.wordsNamedForTheUser(in: "Or just say ‘go’.").contains { Self.isAMatchedWord($0) })
        #expect(!Self.wordsNamedForTheUser(in: "Don’t worry, it’s fine.").contains { Self.isAMatchedWord($0) })
        #expect(Self.wordsNamedForTheUser(in: "ask in your own words — “every weekday at 8, …”.").contains { Self.isAMatchedWord($0) })
        #expect(Self.wordsNamedForTheUser(in: "such as \"research hotels in Porto\".").contains { Self.isAMatchedWord($0) })
    }

    /// An example of what to say that an English-only matcher reads comes from the matcher's own constant, and
    /// that matcher accepts it: the background-work refusal and the Scheduled card show it as an argument, so a
    /// translation keeps it in English (and says so) instead of offering words the matcher would refuse.
    @MainActor
    @Test func examplesOfWhatToSayComeFromTheMatchersAndPassThem() {
        #expect(TaskRequest.userAskedForBackgroundWork(userUtterance: TaskRequest.backgroundWorkExampleRequest))
        #expect(ElfTaskTools.backgroundWorkNeedsTheUsersOwnAskRefusal.contains("\"\(TaskRequest.backgroundWorkExampleRequest)\""))
        #expect(ElfScheduleRequest.userWordsAllowCreating(
            isWatch: false, userUtterance: ElfScheduleRequest.outrightRequestExample, turnReadOutsideContent: true
        ))
        #expect(ElfScheduleRequest.asksForAScheduleOutright(ElfScheduleRequest.outrightRequestExample))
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

    /// The same check on every translation: a translator who quoted the English word the app listens for ("stop",
    /// “go”) instead of keeping its argument would promise a word that is matched only by luck; one who translated it
    /// would promise a word that does nothing. Only quoted words are read here ("say"/"type" are English).
    @MainActor
    @Test func noTranslationQuotesAWordTheAppMatches() throws {
        let quotedPattern = try NSRegularExpression(pattern: #"[“"«„‘]([^”"»“’]+)[”"»“’]"#)
        var offendingTranslations: [String] = []
        for entry in try StringCatalogScanner.loadCatalog().entries where entry.shouldTranslate {
            for (language, values) in entry.valuesByLanguage where language != "en" {
                for value in values {
                    for match in quotedPattern.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
                        guard let quotedRange = Range(match.range(at: 1), in: value) else { continue }
                        let quotedWords = String(value[quotedRange])
                        if Self.isAMatchedWord(quotedWords) {
                            offendingTranslations.append("[\(language)] “\(quotedWords)”: \(value)")
                        }
                    }
                }
            }
        }
        #expect(offendingTranslations.isEmpty, """
            A translation quotes a word the app matches in English; keep the key's argument instead:
            \(offendingTranslations.joined(separator: "\n"))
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
