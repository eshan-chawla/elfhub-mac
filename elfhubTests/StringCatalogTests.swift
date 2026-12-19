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

    @Test func noCatalogEntryIsStale() throws {
        let catalog = try StringCatalogScanner.loadCatalog()
        let allLiterals = try StringCatalogScanner.allLiteralsInAppSources()
        let staleKeys = catalog.entries.filter { entry in
            entry.extractionState == "stale" || !allLiterals.contains(StringCatalogScanner.normalized(catalogKey: entry.key))
        }
        #expect(staleKeys.isEmpty, """
            Catalog entries whose text is no longer in the sources:
            \(staleKeys.map(\.key).joined(separator: "\n"))
            """)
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
