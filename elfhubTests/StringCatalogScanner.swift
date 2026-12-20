//
//  StringCatalogScanner.swift
//  elfhubTests
//
//  Reads elfhub/Localizable.xcstrings and finds, in the app's Swift sources, the literals that are localization keys:
//  a SwiftUI text literal (`Text("…")`, `Button("…")`, `.help("…")`, …), `String(localized: "…")` and
//  `LocalizedStringResource("…")`. The compiler is what really extracts keys (scripts/strings/update-string-catalog.swift
//  syncs the catalog from its output); this scan is the lighter check StringCatalogTests runs without a build.
//

import Foundation
@testable import elfhub

enum StringCatalogScanner {

    struct UsedKey: Hashable {
        let fileName: String
        let lineNumber: Int
        /// The literal as written, each interpolation `\(…)` read as `SettingsTextScanner.interpolationPlaceholder`.
        let text: String

        var reportLine: String { "\(fileName):\(lineNumber) \(text)" }
    }

    /// SwiftUI initializers and modifiers whose first, unlabelled argument is a `LocalizedStringKey` when it is a
    /// literal. `.keyboardShortcut("…")` and `Image("…")` are deliberately absent: they are not text.
    static let namesTakingALocalizedLiteralFirst: Set<String> = [
        "Text", "Button", "Label", "Toggle", "Picker", "Section", "Menu", "TextField", "SecureField", "Link",
        "LabeledContent", "GroupBox", "DisclosureGroup", "Stepper", "ContentUnavailableView", "ProgressView", "ShareLink",
        "navigationTitle", "navigationSubtitle", "help", "accessibilityLabel", "accessibilityHint", "accessibilityValue",
        "alert", "confirmationDialog", "LocalizedStringKey", "LocalizedStringResource",
    ]

    // MARK: - The catalog

    struct Catalog {
        struct Entry {
            let key: String
            let comment: String
            let extractionState: String?
            let shouldTranslate: Bool
            /// Every value a translator wrote (or English plural variants), by language; a plural's variants are listed
            /// one by one.
            let valuesByLanguage: [String: [String]]
        }
        let sourceLanguage: String
        let entries: [Entry]

        var languagesWithTranslations: Set<String> {
            Set(entries.flatMap(\.valuesByLanguage.keys)).subtracting([sourceLanguage])
        }

        /// Entries by their key as the source writes it (see `normalized(catalogKey:)`).
        func entriesByNormalizedKey() -> [String: Entry] {
            Dictionary(entries.map { (StringCatalogScanner.normalized(catalogKey: $0.key), $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    struct CatalogNotFound: Error, CustomStringConvertible {
        let path: String
        var description: String { "The string catalog was not found at \(path)." }
    }

    static func catalogURL(named fileName: String = "Localizable.xcstrings") -> URL {
        SettingsTextScanner.appSourceFolderURL().appendingPathComponent(fileName)
    }

    static func loadCatalog(named fileName: String = "Localizable.xcstrings") throws -> Catalog {
        let url = catalogURL(named: fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { throw CatalogNotFound(path: url.path) }
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
        let sourceLanguage = object["sourceLanguage"] as? String ?? "en"
        let strings = object["strings"] as? [String: [String: Any]] ?? [:]
        let entries = strings.keys.sorted().map { key -> Catalog.Entry in
            let rawEntry = strings[key] ?? [:]
            let localizations = rawEntry["localizations"] as? [String: Any] ?? [:]
            var valuesByLanguage: [String: [String]] = [:]
            for (language, localization) in localizations {
                valuesByLanguage[language] = stringUnitValues(in: localization)
            }
            return Catalog.Entry(
                key: key,
                comment: rawEntry["comment"] as? String ?? "",
                extractionState: rawEntry["extractionState"] as? String,
                shouldTranslate: rawEntry["shouldTranslate"] as? Bool ?? true,
                valuesByLanguage: valuesByLanguage
            )
        }
        return Catalog(sourceLanguage: sourceLanguage, entries: entries)
    }

    /// Every `stringUnit.value` under a localization, through any nesting of plural or device variations. A string
    /// with several arguments varies by plural through substitutions (`%#@count@` standing for one argument); each is
    /// read back as that argument's specifier (`%2$lld`), and the substitution's own variants are not listed.
    private static func stringUnitValues(in node: Any, substitutions: [String: Any] = [:]) -> [String] {
        guard let dictionary = node as? [String: Any] else { return [] }
        let substitutionsHere = dictionary["substitutions"] as? [String: Any] ?? substitutions
        var values: [String] = []
        if let stringUnit = dictionary["stringUnit"] as? [String: Any], let value = stringUnit["value"] as? String {
            values.append(expandingSubstitutions(in: value, substitutions: substitutionsHere))
        }
        for (name, child) in dictionary where name != "stringUnit" && name != "substitutions" {
            values += stringUnitValues(in: child, substitutions: substitutionsHere)
        }
        return values
    }

    static func stringUnitValuesForTesting(in localization: [String: Any]) -> [String] {
        stringUnitValues(in: localization)
    }

    private static func expandingSubstitutions(in value: String, substitutions: [String: Any]) -> String {
        var expandedValue = value
        for (name, rawSubstitution) in substitutions {
            guard let substitution = rawSubstitution as? [String: Any] else { continue }
            let formatSpecifier = substitution["formatSpecifier"] as? String ?? "@"
            let argumentNumber = substitution["argNum"] as? Int
            let specifier = argumentNumber.map { "%\($0)$\(formatSpecifier)" } ?? "%\(formatSpecifier)"
            expandedValue = expandedValue.replacingOccurrences(of: "%#@\(name)@", with: specifier)
        }
        return expandedValue
    }

    // MARK: - Format specifiers

    /// `%@`, `%lld`, `%1$@`, `%.1f` … (`%%` is a percent sign, not a specifier).
    static let formatSpecifierPattern = #"%(\d+\$)?[-+ #0']*\d*(\.\d+)?(hh|h|ll|l|q|z|t|j)?[@dDuUxXoOfeEgGcCsSpaA]"#

    /// The conversions of a format string, in argument order (a positional `%2$@` counts for argument 2).
    static func formatSpecifierConversions(in formatString: String) -> [String] {
        let withoutPercentSigns = formatString.replacingOccurrences(of: "%%", with: "")
        guard let expression = try? NSRegularExpression(pattern: formatSpecifierPattern) else { return [] }
        let matches = expression.matches(in: withoutPercentSigns, range: NSRange(withoutPercentSigns.startIndex..., in: withoutPercentSigns))
        var conversionsByPosition: [Int: String] = [:]
        for (matchIndex, match) in matches.enumerated() {
            guard let specifierRange = Range(match.range, in: withoutPercentSigns) else { continue }
            var specifier = String(withoutPercentSigns[specifierRange])
            var position = matchIndex + 1
            if let positionRange = Range(match.range(at: 1), in: withoutPercentSigns) {
                position = Int(withoutPercentSigns[positionRange].dropLast()) ?? position
                specifier = specifier.replacingOccurrences(of: String(withoutPercentSigns[positionRange]), with: "")
            }
            // Width and precision may differ between languages; the length and conversion may not.
            let conversion = specifier.replacingOccurrences(of: #"^%[-+ #0']*\d*(\.\d+)?"#, with: "%", options: .regularExpression)
            conversionsByPosition[position] = conversion
        }
        return conversionsByPosition.keys.sorted().compactMap { conversionsByPosition[$0] }
    }

    /// A key as the source writes it: specifiers become the interpolation placeholder, `%%` a percent sign.
    static func normalized(catalogKey: String) -> String {
        let placeholderMarker = "\u{1}"
        return catalogKey
            .replacingOccurrences(of: "%%", with: placeholderMarker)
            .replacingOccurrences(of: formatSpecifierPattern, with: SettingsTextScanner.interpolationPlaceholder, options: .regularExpression)
            .replacingOccurrences(of: placeholderMarker, with: "%")
    }

    // MARK: - The compiler's keys

    /// The keys the compiler recorded for the app's sources in the build these tests run from: one `.stringsdata`
    /// per source file, with each key's exact format string (`%lld`, `%@`), so a changed specifier shows. The test
    /// host is `<Build>/Products/<Configuration>/elfhub.app`; its intermediates are beside the products. A file
    /// left from a source that is gone is skipped. The App Intents' parameter summaries ("Ask ${elf}: ${text}") come
    /// from `ExtractedAppShortcutsMetadata.stringsdata`, whose source is no file; they are looked up in Localizable too.
    /// The App Intents metadata the build extracts: the intents' parameter summaries, in the Localizable table.
    static let appIntentsMetadataStringsDataFileName = "ExtractedAppShortcutsMetadata.stringsdata"

    static func compilerKeysForTheAppSources(appBundleURL: URL = Bundle.main.bundleURL) -> [String: [UsedKey]] {
        let buildFolderURL = appBundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let configurationName = appBundleURL.deletingLastPathComponent().lastPathComponent
        let objectsFolderURL = buildFolderURL
            .appendingPathComponent("Intermediates.noindex/elfhub.build/\(configurationName)/elfhub.build/Objects-normal")
        guard let enumerator = FileManager.default.enumerator(at: objectsFolderURL, includingPropertiesForKeys: nil) else { return [:] }
        var usedKeysByKey: [String: [UsedKey]] = [:]
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "stringsdata" {
            let isAppIntentsMetadata = fileURL.lastPathComponent == appIntentsMetadataStringsDataFileName
            guard let data = try? Data(contentsOf: fileURL),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sourceFilePath = object["source"] as? String,
                  isAppIntentsMetadata || FileManager.default.fileExists(atPath: sourceFilePath),
                  let tables = object["tables"] as? [String: [[String: Any]]],
                  let entries = tables["Localizable"] else { continue }
            let sourceFileName = isAppIntentsMetadata ? "ElfhubAppIntents.swift (parameter summaries)" : URL(fileURLWithPath: sourceFilePath).lastPathComponent
            for entry in entries {
                guard let key = entry["key"] as? String else { continue }
                let location = entry["location"] as? [String: Any]
                let usedKey = UsedKey(fileName: sourceFileName, lineNumber: location?["startingLine"] as? Int ?? 1, text: key)
                usedKeysByKey[key, default: []].append(usedKey)
            }
        }
        return usedKeysByKey
    }

    // MARK: - The sources

    static func usedKeys(inSource source: String, fileName: String) -> [UsedKey] {
        let tokens = SettingsTextScanner.tokens(inSource: source)
        var usedKeys: [UsedKey] = []
        for tokenIndex in tokens.indices {
            guard case .identifier(let name) = tokens[tokenIndex],
                  tokenIndex + 2 < tokens.count,
                  case .symbol("(") = tokens[tokenIndex + 1] else { continue }

            var literalIndex = tokenIndex + 2
            if name == "String" {
                // String(localized: "…")
                guard tokenIndex + 4 < tokens.count,
                      case .identifier("localized") = tokens[tokenIndex + 2],
                      case .symbol(":") = tokens[tokenIndex + 3] else { continue }
                literalIndex = tokenIndex + 4
            } else if !namesTakingALocalizedLiteralFirst.contains(name) {
                continue
            }
            guard case .literal(let text, let lineNumber) = tokens[literalIndex] else { continue }
            // `Text("a" + b)` or `Text("a".uppercased())` is a String, not a key.
            if literalIndex + 1 < tokens.count, case .symbol(let followingSymbol) = tokens[literalIndex + 1],
               followingSymbol != ")", followingSymbol != "," {
                continue
            }
            usedKeys.append(UsedKey(fileName: fileName, lineNumber: lineNumber, text: text))
        }
        return usedKeys
    }

    /// `String(localized: "…")` written inside another literal's interpolation (`"<p>\(String(localized: "Done"))</p>"`),
    /// which the tokenizer reads as part of the outer literal: each is read on its own from the source text.
    static func localizedKeysNestedInInterpolations(inSource source: String, fileName: String) -> [UsedKey] {
        var usedKeys: [UsedKey] = []
        var searchStart = source.startIndex
        while let markerRange = source.range(of: "localized:", range: searchStart..<source.endIndex) {
            searchStart = markerRange.upperBound
            // Only an argument label (`String(localized:`), never the words "Not localized:" in a comment.
            let textBeforeMarker = source[..<markerRange.lowerBound].reversed().drop { $0 == " " || $0 == "\n" }
            guard let characterBeforeMarker = textBeforeMarker.first, characterBeforeMarker == "(" || characterBeforeMarker == "," else {
                continue
            }
            let snippetEnd = source.index(markerRange.upperBound, offsetBy: 4_000, limitedBy: source.endIndex) ?? source.endIndex
            let snippet = String(source[markerRange.upperBound..<snippetEnd])
            guard case .literal(let text, _)? = SettingsTextScanner.tokens(inSource: snippet).first else { continue }
            let lineNumber = source[..<markerRange.lowerBound].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            usedKeys.append(UsedKey(fileName: fileName, lineNumber: lineNumber, text: text))
        }
        return usedKeys
    }

    static func usedKeysInAppSources() throws -> [UsedKey] {
        try SettingsTextScanner.appSourceFileURLs().flatMap { fileURL in
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            return usedKeys(inSource: source, fileName: fileURL.lastPathComponent)
                + localizedKeysNestedInInterpolations(inSource: source, fileName: fileURL.lastPathComponent)
        }
    }

    static func allLiteralsInAppSources() throws -> Set<String> {
        Set(try SettingsTextScanner.appSourceFileURLs().flatMap { fileURL in
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            return SettingsTextScanner.allStringLiterals(inSource: source)
                + localizedKeysNestedInInterpolations(inSource: source, fileName: fileURL.lastPathComponent).map(\.text)
        })
    }
}
