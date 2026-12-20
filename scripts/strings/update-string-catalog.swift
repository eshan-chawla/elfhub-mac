// Brings elfhub/Localizable.xcstrings up to date with the strings the Swift compiler found in the app's sources.
//
// The compiler writes a .stringsdata file per source file while building the app (SWIFT_EMIT_LOC_STRINGS = YES):
// every SwiftUI text literal (`Text("…")`, `Button("…")`, …), every `String(localized:)` and every
// `LocalizedStringResource`, with the exact format string an interpolation becomes (`%@`, `%lld`, …). This script
//   1. runs `xcrun xcstringstool sync` with those files, which adds new keys and marks gone ones stale;
//   2. removes stale entries that have no translation yet (one with a translation stays for a translator to move;
//      StringCatalogTests fails until it is gone);
//   3. gives every entry without a comment one saying which type and file show it (a SwiftUI literal has no comment
//      of its own; a `String(localized:comment:)` keeps the one written in the source);
//   4. marks keys that are only format specifiers or punctuation (`%@`, `%lld`, "·") as not to be translated;
//   5. with `--english-plurals <file.json>`, adds English plural variants: a JSON object of
//      {"<key as in the catalog>": {"one": "%lld file", "other": "%lld files"}}. A key with several arguments varies
//      through a substitution: {"value": "Changed by %1$@, and %#@earlier@.", "argNum": "2", "formatSpecifier": "lld",
//      "one": "%arg earlier change", "other": "%arg earlier changes"}.
//
// Build first with the unit-test command in AGENTS.md (it builds the app into build/test-derived-data), then:
//
//   swift scripts/strings/update-string-catalog.swift [--derived-data <folder>] [--english-plurals <file.json>]
//
// Xcode does steps 1 and 2 by itself when you build in the IDE; this script is for terminal-only work and for the
// comments. It never touches translations.

import Foundation

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let repositoryRootURL = scriptURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let catalogURL = repositoryRootURL.appendingPathComponent("elfhub/Localizable.xcstrings")

var derivedDataURL = repositoryRootURL.appendingPathComponent("build/test-derived-data")
var englishPluralsFileURL: URL?
var argumentIndex = 1
while argumentIndex < CommandLine.arguments.count {
    let argument = CommandLine.arguments[argumentIndex]
    let value = argumentIndex + 1 < CommandLine.arguments.count ? CommandLine.arguments[argumentIndex + 1] : nil
    switch (argument, value) {
    case ("--derived-data", let value?):
        derivedDataURL = URL(fileURLWithPath: value, relativeTo: repositoryRootURL).standardizedFileURL
    case ("--english-plurals", let value?):
        englishPluralsFileURL = URL(fileURLWithPath: value, relativeTo: repositoryRootURL).standardizedFileURL
    default:
        FileHandle.standardError.write("Unknown argument \(argument)\n".data(using: .utf8)!)
        exit(2)
    }
    argumentIndex += 2
}

// MARK: - The compiler's .stringsdata files

/// The App Intents' parameter summaries ("Ask ${elf}: ${text}"), which the build extracts into the Localizable table
/// (Xcode adds them to this catalog on every build). Their source is no file, so they get no generated comment.
func isAppIntentsMetadata(_ fileURL: URL) -> Bool {
    fileURL.lastPathComponent == "ExtractedAppShortcutsMetadata.stringsdata"
}

/// Only the app target's own files: packages and the test targets are built into the same folder. A file left
/// from a source that was deleted or renamed is skipped, so its keys go stale instead of staying.
func appStringsDataFileURLs() -> [URL] {
    let intermediatesURL = derivedDataURL.appendingPathComponent("Build/Intermediates.noindex/elfhub.build")
    guard let enumerator = FileManager.default.enumerator(at: intermediatesURL, includingPropertiesForKeys: nil) else { return [] }
    var fileURLs: [URL] = []
    for case let fileURL as URL in enumerator where fileURL.pathExtension == "stringsdata" {
        // …/elfhub.build/<Configuration>/elfhub.build/Objects-normal/<arch>/<File>.stringsdata
        let pathComponents = fileURL.pathComponents
        guard pathComponents.count >= 5,
              pathComponents[pathComponents.count - 3] == "Objects-normal",
              pathComponents[pathComponents.count - 4] == "elfhub.build" else { continue }
        guard let data = try? Data(contentsOf: fileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sourceFilePath = object["source"] as? String,
              isAppIntentsMetadata(fileURL) || FileManager.default.fileExists(atPath: sourceFilePath) else { continue }
        fileURLs.append(fileURL)
    }
    return fileURLs.sorted { $0.path < $1.path }
}

struct StringLocation {
    let sourceFilePath: String
    let lineNumber: Int
}

/// The first place each key is used, read from the .stringsdata files.
func firstLocationByKey(stringsDataFileURLs: [URL]) -> [String: StringLocation] {
    var locationByKey: [String: StringLocation] = [:]
    for fileURL in stringsDataFileURLs where !isAppIntentsMetadata(fileURL) {
        guard let data = try? Data(contentsOf: fileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sourceFilePath = object["source"] as? String,
              let tables = object["tables"] as? [String: [[String: Any]]],
              let entries = tables["Localizable"] else { continue }
        for entry in entries {
            guard let key = entry["key"] as? String, locationByKey[key] == nil else { continue }
            let location = entry["location"] as? [String: Any]
            locationByKey[key] = StringLocation(sourceFilePath: sourceFilePath, lineNumber: location?["startingLine"] as? Int ?? 1)
        }
    }
    return locationByKey
}

// MARK: - Comments for literals without one

var sourceLinesByPath: [String: [String]] = [:]

/// "Shown by GeneralSettingsPage in MainAppSettingsViews.swift": the nearest type declared above the string.
func generatedComment(for location: StringLocation) -> String {
    let fileName = URL(fileURLWithPath: location.sourceFilePath).lastPathComponent
    if sourceLinesByPath[location.sourceFilePath] == nil {
        let source = (try? String(contentsOfFile: location.sourceFilePath, encoding: .utf8)) ?? ""
        sourceLinesByPath[location.sourceFilePath] = source.components(separatedBy: "\n")
    }
    let lines = sourceLinesByPath[location.sourceFilePath] ?? []
    let declarationPattern = try! NSRegularExpression(pattern: #"^\s*(?:@\w+\s+)*(?:(?:private|fileprivate|internal|public|final|nonisolated)\s+)*(struct|class|enum|extension|actor)\s+([A-Za-z_][A-Za-z0-9_.]*)"#)
    var lineIndex = min(location.lineNumber - 1, lines.count - 1)
    while lineIndex >= 0 {
        let line = lines[lineIndex]
        let range = NSRange(line.startIndex..., in: line)
        if let match = declarationPattern.firstMatch(in: line, range: range),
           let nameRange = Range(match.range(at: 2), in: line) {
            return "Shown by \(line[nameRange]) in \(fileName)."
        }
        lineIndex -= 1
    }
    return "Shown by \(fileName)."
}

/// A key with no letters in it (a lone `%@`, a separator) has nothing to translate. Quotation marks do: languages
/// write them differently (“%@” becomes «%@»).
func isOnlyFormatSpecifiersOrPunctuation(_ key: String) -> Bool {
    if key.contains(where: { "“”‘’\"'«»„‚".contains($0) }) { return false }
    let withoutSpecifiers = key.replacingOccurrences(
        of: #"%(\d+\$)?[-+ #0]*\d*(\.\d+)?(hh|h|ll|l|q|z|t|j)?[@dDuUxXoOfeEgGcCsSpaA%]"#,
        with: "",
        options: .regularExpression
    )
    return !withoutSpecifiers.unicodeScalars.contains { CharacterSet.letters.contains($0) }
}

// MARK: - Running

let stringsDataFileURLs = appStringsDataFileURLs()
guard !stringsDataFileURLs.isEmpty else {
    FileHandle.standardError.write("""
    No .stringsdata files under \(derivedDataURL.path).
    Build first with the unit-test command in AGENTS.md (it builds the app into build/test-derived-data).

    """.data(using: .utf8)!)
    exit(1)
}

if !FileManager.default.fileExists(atPath: catalogURL.path) {
    try! #"{"sourceLanguage":"en","strings":{},"version":"1.0"}"#.write(to: catalogURL, atomically: true, encoding: .utf8)
}

let syncProcess = Process()
syncProcess.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
syncProcess.arguments = ["xcstringstool", "sync", catalogURL.path, "--stringsdata"] + stringsDataFileURLs.map(\.path)
try! syncProcess.run()
syncProcess.waitUntilExit()
guard syncProcess.terminationStatus == 0 else {
    FileHandle.standardError.write("xcstringstool sync failed.\n".data(using: .utf8)!)
    exit(1)
}

var catalog = try! JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as! [String: Any]
var strings = catalog["strings"] as? [String: [String: Any]] ?? [:]
let locationByKey = firstLocationByKey(stringsDataFileURLs: stringsDataFileURLs)

var removedStaleKeyCount = 0
var keptStaleKeys: [String] = []
var commentedKeyCount = 0
for key in strings.keys.sorted() {
    var entry = strings[key]!
    if entry["extractionState"] as? String == "stale" {
        let localizations = entry["localizations"] as? [String: Any] ?? [:]
        if localizations.keys.allSatisfy({ $0 == "en" }) {
            strings[key] = nil
            removedStaleKeyCount += 1
            continue
        }
        keptStaleKeys.append(key)
    }
    if (entry["comment"] as? String ?? "").isEmpty, let location = locationByKey[key] {
        entry["comment"] = generatedComment(for: location)
        commentedKeyCount += 1
    }
    if isOnlyFormatSpecifiersOrPunctuation(key) {
        entry["shouldTranslate"] = false
    } else {
        entry["shouldTranslate"] = nil
    }
    strings[key] = entry
}

var pluralizedKeyCount = 0
if let englishPluralsFileURL {
    let pluralForms = try! JSONSerialization.jsonObject(with: Data(contentsOf: englishPluralsFileURL)) as! [String: [String: String]]
    for (key, formsByCategory) in pluralForms {
        guard var entry = strings[key] else {
            print("Not in the catalog, skipped: \(key)")
            continue
        }
        var pluralVariations: [String: Any] = [:]
        for (category, value) in formsByCategory where !["value", "argNum", "formatSpecifier"].contains(category) {
            pluralVariations[category] = ["stringUnit": ["state": "translated", "value": value]]
        }
        var localizations = entry["localizations"] as? [String: Any] ?? [:]
        if let substitutedValue = formsByCategory["value"], let argumentNumber = formsByCategory["argNum"].flatMap({ Int($0) }) {
            // Several arguments: only one varies, through a substitution named in the value as %#@count@.
            let substitutionNamePattern = try! NSRegularExpression(pattern: "%#@([A-Za-z0-9_]+)@")
            let match = substitutionNamePattern.firstMatch(in: substitutedValue, range: NSRange(substitutedValue.startIndex..., in: substitutedValue))
            let substitutionName = match.flatMap { Range($0.range(at: 1), in: substitutedValue) }.map { String(substitutedValue[$0]) } ?? "count"
            localizations["en"] = [
                "stringUnit": ["state": "translated", "value": substitutedValue],
                "substitutions": [substitutionName: [
                    "argNum": argumentNumber,
                    "formatSpecifier": formsByCategory["formatSpecifier"] ?? "lld",
                    "variations": ["plural": pluralVariations],
                ]],
            ]
        } else {
            localizations["en"] = ["variations": ["plural": pluralVariations]]
        }
        entry["localizations"] = localizations
        strings[key] = entry
        pluralizedKeyCount += 1
    }
}

catalog["strings"] = strings
// Xcode's own layout: sorted keys, two-space indentation, " : " separators.
let outputData = try! JSONSerialization.data(withJSONObject: catalog, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
try! (String(data: outputData, encoding: .utf8)! + "\n").write(to: catalogURL, atomically: true, encoding: .utf8)

print("\(strings.count) strings in \(catalogURL.lastPathComponent); \(removedStaleKeyCount) stale removed; "
    + "\(commentedKeyCount) given a comment; \(pluralizedKeyCount) given English plural variants.")
if !keptStaleKeys.isEmpty {
    print("Stale but translated (move or delete the translation):\n" + keptStaleKeys.map { "  \($0)" }.joined(separator: "\n"))
}
