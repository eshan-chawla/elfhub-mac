// Merges translations into a string catalog (elfhub/Localizable.xcstrings by default) as one language's localizations.
//
//   swift scripts/strings/apply-translations.swift <language> <translations.json>... [--catalog <file.xcstrings>]
//
// <language> is the catalog's language code (es, hi, pt-BR, …). Each JSON file maps a catalog key to its translation,
// in one of three shapes, chosen by how the key's English varies:
//
//   {"Save": {"value": "Guardar"}}
//       a plain string;
//   {"%lld files": {"plural": {"one": "%lld archivo", "other": "%lld archivos"}}}
//       the key's English has plural variants: give every plural category your language uses (CLDR: es one/many/other,
//       hi one/other, ja other, …; Foundation falls back to "other" for a missing one);
//   {"%lld of %lld steps": {"value": "%1$lld de %#@steps@", "substitutions": {"steps": {"one": "%arg paso", "other": "%arg pasos"}}}}
//       the key's English varies through a substitution (a key with several arguments, of which one is a count): name it
//       in the value as %#@name@ and give its variants, where %arg stands for the count. Its argument number and format
//       come from the English substitution of the same name (or give "argNum" and "formatSpecifier" yourself).
//
// Every translation is stored with state "translated", replacing that language's earlier one for the key; other
// languages are left alone. The script refuses (and leaves out) a key that isn't in the catalog, one marked not to be
// translated, one whose shape doesn't match how its English varies (a "plural" for a key whose English doesn't vary
// by count included), one whose format specifiers differ from the English (by argument number and type, in its value
// and in every plural variant, as StringCatalogTests requires: no variant leaves an argument out; positional forms
// such as %2$@ are fine), one that doesn't keep an App Intent summary's ${name} placeholders exactly, and one with a
// substitution variant that isn't exactly one %arg and words. It ends by
// listing the translatable keys still without this language, and exits with status 1 when anything was refused.
//
//   swift scripts/strings/apply-translations.swift --self-test
//
// checks the script's own rules on small made-up entries (no catalog is read or written).
//
// StringCatalogTests and SettingsTextLengthTests check every language in the catalog afterwards. CONTRIBUTING.md
// ("Add a language") has the whole workflow.

import Foundation

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let repositoryRootURL = scriptURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

let isSelfTest = CommandLine.arguments.dropFirst().contains("--self-test")
var catalogURL = repositoryRootURL.appendingPathComponent("elfhub/Localizable.xcstrings")
var languageCode: String?
var translationFileURLs: [URL] = []
var argumentIndex = 1
while argumentIndex < CommandLine.arguments.count {
    let argument = CommandLine.arguments[argumentIndex]
    if argument == "--catalog", argumentIndex + 1 < CommandLine.arguments.count {
        catalogURL = URL(fileURLWithPath: CommandLine.arguments[argumentIndex + 1], relativeTo: repositoryRootURL).standardizedFileURL
        argumentIndex += 2
        continue
    }
    if argument == "--self-test" {
        argumentIndex += 1
        continue
    }
    if languageCode == nil {
        languageCode = argument
    } else {
        translationFileURLs.append(URL(fileURLWithPath: argument).standardizedFileURL)
    }
    argumentIndex += 1
}
if !isSelfTest {
    guard let languageCode, !translationFileURLs.isEmpty else {
        FileHandle.standardError.write("Usage: swift scripts/strings/apply-translations.swift <language> <translations.json>... [--catalog <file.xcstrings>] | --self-test\n".data(using: .utf8)!)
        exit(2)
    }
    guard languageCode != "en" else {
        FileHandle.standardError.write("English is the catalog's source language; change it in the Swift sources instead.\n".data(using: .utf8)!)
        exit(2)
    }
}

// MARK: - Format specifiers

/// One argument a format string takes: its argument number (1-based) and the kind of value it formats.
struct FormatArgument: Hashable, Comparable {
    let argumentNumber: Int
    let valueKind: String

    static func < (left: FormatArgument, right: FormatArgument) -> Bool {
        (left.argumentNumber, left.valueKind) < (right.argumentNumber, right.valueKind)
    }
}

/// "@" for an object, "integer" for %d/%lld/…, "decimal" for %f/%lf/…, the conversion letter otherwise.
func valueKind(ofConversion conversion: String) -> String {
    let letter = conversion.last.map(String.init) ?? ""
    switch letter {
    case "@": return "@"
    case "d", "i", "u", "D", "U", "x", "X", "o", "O": return "integer"
    case "f", "F", "e", "E", "g", "G", "a", "A": return "decimal"
    default: return letter
    }
}

let formatSpecifierPattern = try! NSRegularExpression(
    pattern: #"%(?:(\d+)\$)?(#@[A-Za-z0-9_]+@|[-+ #0]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j)?[@dDiuUxXoOfFeEgGcCsSpaA]|%)"#
)

/// The arguments a format string takes. A substitution (%#@name@) counts as the argument its substitution names,
/// with that substitution's format.
func formatArguments(in formatString: String, substitutionArgumentByName: [String: FormatArgument]) -> [FormatArgument] {
    var arguments: [FormatArgument] = []
    var nextSequentialArgumentNumber = 1
    let fullRange = NSRange(formatString.startIndex..., in: formatString)
    for match in formatSpecifierPattern.matches(in: formatString, range: fullRange) {
        let conversion = Range(match.range(at: 2), in: formatString).map { String(formatString[$0]) } ?? ""
        if conversion == "%" { continue }
        if conversion.hasPrefix("#@") {
            let substitutionName = String(conversion.dropFirst(2).dropLast())
            if let substitutionArgument = substitutionArgumentByName[substitutionName] {
                arguments.append(substitutionArgument)
            }
            continue
        }
        let explicitArgumentNumber = Range(match.range(at: 1), in: formatString).flatMap { Int(formatString[$0]) }
        let argumentNumber = explicitArgumentNumber ?? nextSequentialArgumentNumber
        if explicitArgumentNumber == nil { nextSequentialArgumentNumber += 1 }
        arguments.append(FormatArgument(argumentNumber: argumentNumber, valueKind: valueKind(ofConversion: conversion)))
    }
    return Array(Set(arguments)).sorted()
}

// MARK: - One translation

func failAndExit(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

func translatedStringUnit(_ value: String) -> [String: Any] {
    ["stringUnit": ["state": "translated", "value": value]]
}

func pluralVariations(from formsByCategory: [String: Any]) -> [String: Any]? {
    let pluralCategories: Set<String> = ["zero", "one", "two", "few", "many", "other"]
    var variations: [String: Any] = [:]
    for (category, value) in formsByCategory where pluralCategories.contains(category) {
        guard let text = value as? String else { return nil }
        variations[category] = translatedStringUnit(text)
    }
    return variations["other"] == nil ? nil : variations
}

/// Every string a localization holds (its value, each plural variant), for the specifier check, and the argument
/// each substitution stands for. A substitution's own variants use %arg for their count and are checked on their own
/// (`isASubstitutionVariant`).
func formatStringsAndSubstitutions(ofLocalization localization: [String: Any]) -> (formatStrings: [String], substitutionArgumentByName: [String: FormatArgument]) {
    var formatStrings: [String] = []
    if let value = (localization["stringUnit"] as? [String: Any])?["value"] as? String { formatStrings.append(value) }
    if let plural = (localization["variations"] as? [String: Any])?["plural"] as? [String: Any] {
        for case let variant as [String: Any] in plural.values {
            if let value = (variant["stringUnit"] as? [String: Any])?["value"] as? String { formatStrings.append(value) }
        }
    }
    var substitutionArgumentByName: [String: FormatArgument] = [:]
    for case let (name, substitution as [String: Any]) in localization["substitutions"] as? [String: Any] ?? [:] {
        let argumentNumber = substitution["argNum"] as? Int ?? 0
        let formatSpecifier = substitution["formatSpecifier"] as? String ?? "lld"
        substitutionArgumentByName[name] = FormatArgument(argumentNumber: argumentNumber, valueKind: valueKind(ofConversion: formatSpecifier))
    }
    return (formatStrings, substitutionArgumentByName)
}

/// A substitution's variant is its count, written once as %arg, and words: no other specifier (the substitution's
/// argument number and format say what %arg is).
func isASubstitutionVariant(_ variantText: String) -> Bool {
    let withoutPercentSigns = variantText.replacingOccurrences(of: "%%", with: "")
    guard withoutPercentSigns.components(separatedBy: "%arg").count == 2 else { return false }
    let withoutCount = withoutPercentSigns.replacingOccurrences(of: "%arg", with: "")
    return formatArguments(in: withoutCount, substitutionArgumentByName: [:]).isEmpty && !withoutCount.contains("%")
}

enum MergeOutcome {
    case localization([String: Any])
    case refused(String)
}

/// An App Intent parameter summary's parameters ("Ask ${elf}: ${text}"), sorted: the system fills each in by its name,
/// so a translation keeps every one, spelled exactly.
func appIntentPlaceholders(in text: String) -> [String] {
    let placeholderPattern = try! NSRegularExpression(pattern: #"\$\{[^}]*\}"#)
    return placeholderPattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
        .compactMap { Range($0.range, in: text).map { String(text[$0]) } }
        .sorted()
}

/// The localization a translation becomes for a catalog entry, or why it's refused.
func mergeOutcome(key: String, translation: [String: Any], entry: [String: Any]) -> MergeOutcome {
    if entry["shouldTranslate"] as? Bool == false {
        return .refused("Marked not to be translated: \(key)")
    }
    let localizations = entry["localizations"] as? [String: Any] ?? [:]
    let englishLocalization = localizations["en"] as? [String: Any] ?? [:]
    let englishSubstitutions = englishLocalization["substitutions"] as? [String: Any] ?? [:]
    let englishVariesByPlural = englishLocalization["variations"] != nil
    let englishVariesBySubstitution = !englishSubstitutions.isEmpty

    var newLocalization: [String: Any] = [:]
    if let formsByCategory = translation["plural"] as? [String: Any] {
        guard let variations = pluralVariations(from: formsByCategory) else {
            return .refused("Plural forms need at least \"other\", all strings: \(key)")
        }
        if englishVariesBySubstitution {
            return .refused("Its English varies through a substitution; give \"value\" with %#@name@ and \"substitutions\": \(key)")
        }
        guard englishVariesByPlural else {
            return .refused("Its English doesn't vary by count; give \"value\": \(key)")
        }
        newLocalization["variations"] = ["plural": variations]
    } else if let value = translation["value"] as? String {
        if let translatedSubstitutions = translation["substitutions"] as? [String: Any] {
            guard englishVariesByPlural || englishVariesBySubstitution else {
                return .refused("Its English doesn't vary by count; give \"value\" alone: \(key)")
            }
            var substitutions: [String: Any] = [:]
            for case let (name, formsByCategory as [String: Any]) in translatedSubstitutions {
                guard let variations = pluralVariations(from: formsByCategory) else {
                    return .refused("Substitution \(name) needs at least \"other\", all strings: \(key)")
                }
                let variantTexts = variations.values.compactMap { (($0 as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String }
                guard variantTexts.allSatisfy(isASubstitutionVariant) else {
                    return .refused("Substitution \(name)'s variants each take %arg once and no other specifier: \(key)")
                }
                // The argument number and format: given here, else from the English substitution of the same name,
                // else from the English's only substitution.
                let englishSubstitution = (englishSubstitutions[name] as? [String: Any])
                    ?? (englishSubstitutions.count == 1 ? englishSubstitutions.values.first as? [String: Any] : nil)
                guard let argumentNumber = (formsByCategory["argNum"] as? Int)
                        ?? (formsByCategory["argNum"] as? String).flatMap({ Int($0) })
                        ?? englishSubstitution?["argNum"] as? Int else {
                    return .refused("Substitution \(name) needs \"argNum\" (no English substitution of that name): \(key)")
                }
                let formatSpecifier = formsByCategory["formatSpecifier"] as? String
                    ?? englishSubstitution?["formatSpecifier"] as? String
                    ?? "lld"
                substitutions[name] = ["argNum": argumentNumber, "formatSpecifier": formatSpecifier, "variations": ["plural": variations]]
            }
            newLocalization = translatedStringUnit(value)
            newLocalization["substitutions"] = substitutions
        } else {
            if englishVariesByPlural || englishVariesBySubstitution {
                return .refused("Its English has plural variants; give \(englishVariesByPlural ? "\"plural\"" : "\"value\" with \"substitutions\"") forms: \(key)")
            }
            newLocalization = translatedStringUnit(value)
        }
    } else {
        return .refused("No \"value\" or \"plural\": \(key)")
    }

    // Same arguments as the English (or the key itself when the English has no value of its own), in the value and
    // in every plural variant: StringCatalogTests requires every argument everywhere, so no variant may leave its
    // count out ("one" written as a word) or take another argument.
    let english = formatStringsAndSubstitutions(ofLocalization: englishLocalization)
    let englishFormatStrings = english.formatStrings.isEmpty ? [key] : english.formatStrings
    let englishArguments = Set(englishFormatStrings.flatMap {
        formatArguments(in: $0, substitutionArgumentByName: english.substitutionArgumentByName)
    })
    let translated = formatStringsAndSubstitutions(ofLocalization: newLocalization)
    let englishAppIntentPlaceholders = englishFormatStrings.map(appIntentPlaceholders).first ?? []
    for formatString in translated.formatStrings {
        let translatedArguments = Set(formatArguments(in: formatString, substitutionArgumentByName: translated.substitutionArgumentByName))
        if translatedArguments != englishArguments {
            return .refused("Format specifiers differ from the English: \(key)")
        }
        if appIntentPlaceholders(in: formatString) != englishAppIntentPlaceholders {
            return .refused("${…} placeholders differ from the English (keep each name exactly): \(key)")
        }
    }
    return .localization(newLocalization)
}

// MARK: - Self-test

/// The script's rules on made-up entries; prints each case and exits 1 if any outcome isn't the expected one.
func runSelfTest() -> Never {
    func englishEntry(_ englishLocalization: [String: Any]) -> [String: Any] {
        ["localizations": ["en": englishLocalization]]
    }
    let plainEntry = englishEntry(translatedStringUnit("Save %@"))
    let pluralEntry = englishEntry(["variations": ["plural": [
        "one": translatedStringUnit("%lld file"), "other": translatedStringUnit("%lld files"),
    ]]])
    let substitutionEntry = englishEntry([
        "stringUnit": ["state": "new", "value": "%1$@ and %#@more@"],
        "substitutions": ["more": ["argNum": 2, "formatSpecifier": "lld", "variations": ["plural": [
            "one": translatedStringUnit("%arg more"), "other": translatedStringUnit("%arg more"),
        ]]]],
    ])
    let notTranslatedEntry: [String: Any] = ["shouldTranslate": false]
    let cases: [(name: String, key: String, entry: [String: Any], translation: [String: Any], isAccepted: Bool)] = [
        ("a plain value", "Save %@", plainEntry, ["value": "Guardar %@"], true),
        ("a plain value missing its argument", "Save %@", plainEntry, ["value": "Guardar"], false),
        ("a plain value with another argument type", "Save %@", plainEntry, ["value": "Guardar %lld"], false),
        ("a plural for a key whose English doesn't vary", "Save %@", plainEntry, ["plural": ["one": "Guardar %@", "other": "Guardar %@"]], false),
        ("substitutions for a key whose English doesn't vary", "Save %@", plainEntry,
         ["value": "Guardar %#@x@", "substitutions": ["x": ["argNum": 1, "formatSpecifier": "@", "other": "%arg"]]], false),
        ("plural forms", "%lld files", pluralEntry, ["plural": ["one": "%lld archivo", "other": "%lld archivos"]], true),
        ("a plural variant leaving its count out", "%lld files", pluralEntry, ["plural": ["one": "un archivo", "other": "%lld archivos"]], false),
        ("a plural variant with another argument", "%lld files", pluralEntry, ["plural": ["one": "%lld archivo %@", "other": "%lld archivos"]], false),
        ("plural forms without other", "%lld files", pluralEntry, ["plural": ["one": "%lld archivo"]], false),
        ("a plain value for a plural key", "%lld files", pluralEntry, ["value": "%lld archivos"], false),
        ("a substitution", "%@ and %lld more", substitutionEntry,
         ["value": "%1$@ y %#@more@", "substitutions": ["more": ["one": "%arg más", "other": "%arg más"]]], true),
        ("a substitution variant without %arg", "%@ and %lld more", substitutionEntry,
         ["value": "%1$@ y %#@more@", "substitutions": ["more": ["one": "uno más", "other": "%arg más"]]], false),
        ("a substitution variant with another specifier", "%@ and %lld more", substitutionEntry,
         ["value": "%1$@ y %#@more@", "substitutions": ["more": ["one": "%arg más %@", "other": "%arg más"]]], false),
        ("a substitution variant with %arg twice", "%@ and %lld more", substitutionEntry,
         ["value": "%1$@ y %#@more@", "substitutions": ["more": ["one": "%arg más", "other": "%arg %arg"]]], false),
        ("a substitution value missing the first argument", "%@ and %lld more", substitutionEntry,
         ["value": "y %#@more@", "substitutions": ["more": ["one": "%arg más", "other": "%arg más"]]], false),
        ("a plural for a substitution key", "%@ and %lld more", substitutionEntry, ["plural": ["one": "%@ y %lld más", "other": "%@ y %lld más"]], false),
        ("a key marked not to be translated", "%@", notTranslatedEntry, ["value": "%@"], false),
        ("App Intent placeholders kept", "Ask ${elf}: ${text}", englishEntry([:]), ["value": "Preguntar a ${elf}: ${text}"], true),
        ("an App Intent placeholder translated", "Ask ${elf}: ${text}", englishEntry([:]), ["value": "Preguntar a ${elfo}: ${text}"], false),
        ("an App Intent placeholder left out", "Ask ${elf}: ${text}", englishEntry([:]), ["value": "Preguntar a ${elf}"], false),
    ]
    var failedCaseNames: [String] = []
    for testCase in cases {
        let outcome = mergeOutcome(key: testCase.key, translation: testCase.translation, entry: testCase.entry)
        let wasAccepted: Bool
        switch outcome {
        case .localization: wasAccepted = true
        case .refused: wasAccepted = false
        }
        let passed = wasAccepted == testCase.isAccepted
        print("\(passed ? "ok  " : "FAIL") \(testCase.name): \(wasAccepted ? "accepted" : "refused")")
        if !passed { failedCaseNames.append(testCase.name) }
    }
    print(failedCaseNames.isEmpty ? "All \(cases.count) cases passed." : "\(failedCaseNames.count) of \(cases.count) cases failed.")
    exit(failedCaseNames.isEmpty ? 0 : 1)
}

if isSelfTest { runSelfTest() }
let targetLanguageCode = languageCode!

// MARK: - Reading the catalog and the translations

guard let catalogData = try? Data(contentsOf: catalogURL),
      var catalog = try? JSONSerialization.jsonObject(with: catalogData) as? [String: Any],
      var strings = catalog["strings"] as? [String: [String: Any]] else {
    failAndExit("Couldn't read the catalog at \(catalogURL.path).")
}

var translationByKey: [String: [String: Any]] = [:]
for fileURL in translationFileURLs {
    guard let data = try? Data(contentsOf: fileURL),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
        failAndExit("Couldn't read \(fileURL.path): expected a JSON object of key → {\"value\"} | {\"plural\"} | {\"value\", \"substitutions\"}.")
    }
    for (key, translation) in object {
        if translationByKey[key] != nil {
            print("Given twice, the later one is used: \(key)")
        }
        translationByKey[key] = translation
    }
}

// MARK: - Merging

var appliedKeyCount = 0
var refusals: [String] = []
for key in translationByKey.keys.sorted() {
    guard var entry = strings[key] else {
        refusals.append("Not in the catalog (renamed or removed?): \(key)")
        continue
    }
    switch mergeOutcome(key: key, translation: translationByKey[key]!, entry: entry) {
    case let .refused(reason):
        refusals.append(reason)
    case let .localization(newLocalization):
        var localizations = entry["localizations"] as? [String: Any] ?? [:]
        localizations[targetLanguageCode] = newLocalization
        entry["localizations"] = localizations
        strings[key] = entry
        appliedKeyCount += 1
    }
}

catalog["strings"] = strings
// Xcode's own layout: sorted keys, two-space indentation, " : " separators (as update-string-catalog.swift writes it).
let outputData = try! JSONSerialization.data(withJSONObject: catalog, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
try! (String(data: outputData, encoding: .utf8)! + "\n").write(to: catalogURL, atomically: true, encoding: .utf8)

let keysStillWithoutLanguage = strings.keys.sorted().filter { key in
    let entry = strings[key]!
    if entry["shouldTranslate"] as? Bool == false { return false }
    return (entry["localizations"] as? [String: Any])?[targetLanguageCode] == nil
}

print("\(appliedKeyCount) translations into \(targetLanguageCode) in \(catalogURL.lastPathComponent).")
if !refusals.isEmpty {
    print("\(refusals.count) refused:\n" + refusals.map { "  \($0)" }.joined(separator: "\n"))
}
if !keysStillWithoutLanguage.isEmpty {
    print("\(keysStillWithoutLanguage.count) translatable keys still without \(targetLanguageCode):\n"
        + keysStillWithoutLanguage.prefix(50).map { "  \($0)" }.joined(separator: "\n")
        + (keysStillWithoutLanguage.count > 50 ? "\n  …" : ""))
}
exit(refusals.isEmpty ? 0 : 1)
