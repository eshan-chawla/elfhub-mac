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
// translated, one whose shape doesn't match how its English varies, and one whose format specifiers differ from the
// English (by argument number and type; positional forms such as %2$@ are fine). It ends by listing the translatable
// keys still without this language, and exits with status 1 when anything was refused.
//
// StringCatalogTests and SettingsTextLengthTests check every language in the catalog afterwards. CONTRIBUTING.md
// ("Add a language") has the whole workflow.

import Foundation

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let repositoryRootURL = scriptURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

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
    if languageCode == nil {
        languageCode = argument
    } else {
        translationFileURLs.append(URL(fileURLWithPath: argument).standardizedFileURL)
    }
    argumentIndex += 1
}
guard let languageCode, !translationFileURLs.isEmpty else {
    FileHandle.standardError.write("Usage: swift scripts/strings/apply-translations.swift <language> <translations.json>... [--catalog <file.xcstrings>]\n".data(using: .utf8)!)
    exit(2)
}
guard languageCode != "en" else {
    FileHandle.standardError.write("English is the catalog's source language; change it in the Swift sources instead.\n".data(using: .utf8)!)
    exit(2)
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

// MARK: - Reading the catalog and the translations

func failAndExit(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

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

/// Every string a localization holds (its value, each plural variant, each substitution's variants), for the
/// specifier check. A substitution's own variants use %arg for their count, which is checked by name instead.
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

// MARK: - Merging

var appliedKeyCount = 0
var refusals: [String] = []
for key in translationByKey.keys.sorted() {
    let translation = translationByKey[key]!
    guard var entry = strings[key] else {
        refusals.append("Not in the catalog (renamed or removed?): \(key)")
        continue
    }
    if entry["shouldTranslate"] as? Bool == false {
        refusals.append("Marked not to be translated: \(key)")
        continue
    }
    var localizations = entry["localizations"] as? [String: Any] ?? [:]
    let englishLocalization = localizations["en"] as? [String: Any] ?? [:]
    let englishSubstitutions = englishLocalization["substitutions"] as? [String: Any] ?? [:]
    let englishVariesByPlural = englishLocalization["variations"] != nil
    let englishVariesBySubstitution = !englishSubstitutions.isEmpty

    var newLocalization: [String: Any] = [:]
    if let formsByCategory = translation["plural"] as? [String: Any] {
        guard let variations = pluralVariations(from: formsByCategory) else {
            refusals.append("Plural forms need at least \"other\", all strings: \(key)")
            continue
        }
        if englishVariesBySubstitution {
            refusals.append("Its English varies through a substitution; give \"value\" with %#@name@ and \"substitutions\": \(key)")
            continue
        }
        newLocalization["variations"] = ["plural": variations]
    } else if let value = translation["value"] as? String {
        if let translatedSubstitutions = translation["substitutions"] as? [String: Any] {
            var substitutions: [String: Any] = [:]
            for case let (name, formsByCategory as [String: Any]) in translatedSubstitutions {
                guard let variations = pluralVariations(from: formsByCategory) else {
                    refusals.append("Substitution \(name) needs at least \"other\", all strings: \(key)")
                    continue
                }
                // The argument number and format: given here, else from the English substitution of the same name,
                // else from the English's only substitution.
                let englishSubstitution = (englishSubstitutions[name] as? [String: Any])
                    ?? (englishSubstitutions.count == 1 ? englishSubstitutions.values.first as? [String: Any] : nil)
                guard let argumentNumber = (formsByCategory["argNum"] as? Int)
                        ?? (formsByCategory["argNum"] as? String).flatMap({ Int($0) })
                        ?? englishSubstitution?["argNum"] as? Int else {
                    refusals.append("Substitution \(name) needs \"argNum\" (no English substitution of that name): \(key)")
                    continue
                }
                let formatSpecifier = formsByCategory["formatSpecifier"] as? String
                    ?? englishSubstitution?["formatSpecifier"] as? String
                    ?? "lld"
                substitutions[name] = ["argNum": argumentNumber, "formatSpecifier": formatSpecifier, "variations": ["plural": variations]]
            }
            guard substitutions.count == translatedSubstitutions.count else { continue }
            newLocalization = translatedStringUnit(value)
            newLocalization["substitutions"] = substitutions
        } else {
            if englishVariesByPlural || englishVariesBySubstitution {
                refusals.append("Its English has plural variants; give \(englishVariesByPlural ? "\"plural\"" : "\"value\" with \"substitutions\"") forms: \(key)")
                continue
            }
            newLocalization = translatedStringUnit(value)
        }
    } else {
        refusals.append("No \"value\" or \"plural\": \(key)")
        continue
    }

    // Same arguments as the English (or the key itself when the English has no value of its own).
    let english = formatStringsAndSubstitutions(ofLocalization: englishLocalization)
    let englishFormatStrings = english.formatStrings.isEmpty ? [key] : english.formatStrings
    let englishArguments = Set(englishFormatStrings.flatMap {
        formatArguments(in: $0, substitutionArgumentByName: english.substitutionArgumentByName)
    })
    let translated = formatStringsAndSubstitutions(ofLocalization: newLocalization)
    var argumentsDiffer = false
    for formatString in translated.formatStrings {
        let translatedArguments = Set(formatArguments(in: formatString, substitutionArgumentByName: translated.substitutionArgumentByName))
        // A plural variant may leave out its count ("one" written as a word), never take another argument.
        let leavesOutOnlyTheCount = englishVariesByPlural && translatedArguments.isSubset(of: englishArguments)
        if translatedArguments != englishArguments && !leavesOutOnlyTheCount {
            argumentsDiffer = true
        }
    }
    if argumentsDiffer {
        refusals.append("Format specifiers differ from the English: \(key)")
        continue
    }

    localizations[languageCode] = newLocalization
    entry["localizations"] = localizations
    strings[key] = entry
    appliedKeyCount += 1
}

catalog["strings"] = strings
// Xcode's own layout: sorted keys, two-space indentation, " : " separators (as update-string-catalog.swift writes it).
let outputData = try! JSONSerialization.data(withJSONObject: catalog, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
try! (String(data: outputData, encoding: .utf8)! + "\n").write(to: catalogURL, atomically: true, encoding: .utf8)

let keysStillWithoutLanguage = strings.keys.sorted().filter { key in
    let entry = strings[key]!
    if entry["shouldTranslate"] as? Bool == false { return false }
    return (entry["localizations"] as? [String: Any])?[languageCode] == nil
}

print("\(appliedKeyCount) translations into \(languageCode) in \(catalogURL.lastPathComponent).")
if !refusals.isEmpty {
    print("\(refusals.count) refused:\n" + refusals.map { "  \($0)" }.joined(separator: "\n"))
}
if !keysStillWithoutLanguage.isEmpty {
    print("\(keysStillWithoutLanguage.count) translatable keys still without \(languageCode):\n"
        + keysStillWithoutLanguage.prefix(50).map { "  \($0)" }.joined(separator: "\n")
        + (keysStillWithoutLanguage.count > 50 ? "\n  …" : ""))
}
exit(refusals.isEmpty ? 0 : 1)
