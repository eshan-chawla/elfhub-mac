//
//  SettingsTextScanner.swift
//  elfhubTests
//
//  A small, pure Swift-source reader for the Settings text check. It finds the
//  calls of the Settings components whose text must stay short and returns the
//  string literals of their labelled arguments, decoded the way Swift decodes
//  them. It lives in the test target: the app never reads its own sources.
//

import Foundation

struct SettingsTextScanner {

    struct ScannedText: Equatable {
        let fileName: String
        let lineNumber: Int
        let componentName: String
        let argumentLabel: String
        let text: String

        /// One line of the failure report, e.g. "File.swift:123 SettingsToggleRow.detail 31 words: …".
        var reportLine: String {
            let measurement: String
            switch SettingsTextScanner.limitsByComponentAndLabel["\(componentName).\(argumentLabel)"] {
            case .characters:
                measurement = "\(SettingsTextScanner.characterCount(of: text)) characters"
            default:
                measurement = "\(SettingsTextScanner.wordCount(of: text)) words"
            }
            return "\(fileName):\(lineNumber) \(componentName).\(argumentLabel) \(measurement): \(text)"
        }
    }

    enum Limit: Equatable {
        case words(Int)
        case characters(Int)
    }

    /// Which argument of which component is checked, and how long it may be.
    /// `info:` and titles are deliberately absent: they are never scanned.
    static let limitsByComponentAndLabel: [String: Limit] = [
        "SettingsToggleRow.detail": .words(14),
        "SettingsLabeledRow.detail": .words(14),
        "SettingsRowDetail.text": .words(14),
        "SettingsSection.caption": .characters(80),
        "ModelLayerCard.subtitle": .characters(80),
    ]

    /// Onboarding and the Elf pages keep their own layout.
    static let exemptFileNames: Set<String> = ["MainAppOnboardingViews.swift", "ElfHubViews.swift"]

    /// An interpolation `\(…)` is replaced by this character; it counts as one word of twelve characters.
    static let interpolationPlaceholder = "\u{FFFC}"
    private static let interpolationPlaceholderCharacterCost = 12

    // MARK: - Measuring

    /// A word is a whitespace-separated token with a letter, a digit or an interpolation in it.
    static func wordCount(of text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).filter { token in
            token.contains { $0.isLetter || $0.isNumber || String($0) == interpolationPlaceholder }
        }.count
    }

    static func characterCount(of text: String) -> Int {
        let interpolationCount = text.filter { String($0) == interpolationPlaceholder }.count
        return text.count - interpolationCount + interpolationCount * interpolationPlaceholderCharacterCost
    }

    static func isOverLimit(_ scannedText: ScannedText) -> Bool {
        guard let limit = limitsByComponentAndLabel["\(scannedText.componentName).\(scannedText.argumentLabel)"] else { return false }
        switch limit {
        case .words(let maximumWords):
            return wordCount(of: scannedText.text) > maximumWords
        case .characters(let maximumCharacters):
            return characterCount(of: scannedText.text) > maximumCharacters
        }
    }

    // MARK: - Translations

    /// Each translation (every plural variant too) of a measured Settings text, measured by its English text's limit.
    /// A format specifier counts like an interpolation. Returns one report line per translation over its limit.
    static func overLongTranslations(of scannedTexts: [ScannedText], in catalog: StringCatalogScanner.Catalog) -> [String] {
        let entriesByNormalizedKey = catalog.entriesByNormalizedKey()
        var reportLines: [String] = []
        for scannedText in scannedTexts {
            guard let entry = entriesByNormalizedKey[scannedText.text] else { continue }
            for (language, values) in entry.valuesByLanguage.sorted(by: { $0.key < $1.key }) where language != catalog.sourceLanguage {
                for value in values {
                    let translatedText = ScannedText(
                        fileName: scannedText.fileName,
                        lineNumber: scannedText.lineNumber,
                        componentName: scannedText.componentName,
                        argumentLabel: scannedText.argumentLabel,
                        text: StringCatalogScanner.normalized(catalogKey: value)
                    )
                    if isOverLimit(translatedText) { reportLines.append("[\(language)] \(translatedText.reportLine)") }
                }
            }
        }
        return reportLines
    }

    // MARK: - Reading the app's own sources

    struct SourceFolderNotFound: Error, CustomStringConvertible {
        let folderPath: String
        var description: String { "The app's source folder was not found at \(folderPath); the Settings text check cannot run." }
    }

    /// `elfhub/` next to `elfhubTests/`, found from this test target's own path (works in CI's checkout too).
    static func appSourceFolderURL(testFilePath: String = #filePath) -> URL {
        URL(fileURLWithPath: testFilePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("elfhub")
    }

    static func appSourceFileURLs() throws -> [URL] {
        let folderURL = appSourceFolderURL()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folderURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SourceFolderNotFound(folderPath: folderURL.path)
        }
        return try FileManager.default.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func scannedTextsInAppSources() throws -> [ScannedText] {
        try appSourceFileURLs()
            .filter { !exemptFileNames.contains($0.lastPathComponent) }
            .flatMap { fileURL in
                scannedTexts(inSource: try String(contentsOf: fileURL, encoding: .utf8), fileName: fileURL.lastPathComponent)
            }
    }

    // MARK: - Scanning one source

    static func allStringLiterals(inSource source: String) -> [String] {
        tokens(inSource: source).compactMap { token in
            if case .literal(let text, _) = token { return text }
            return nil
        }
    }

    static func scannedTexts(inSource source: String, fileName: String) -> [ScannedText] {
        let allTokens = tokens(inSource: source)
        var scannedTexts: [ScannedText] = []

        for tokenIndex in allTokens.indices {
            guard case .identifier(let componentName) = allTokens[tokenIndex],
                  limitsByComponentAndLabel.keys.contains(where: { $0.hasPrefix(componentName + ".") }),
                  tokenIndex + 1 < allTokens.count,
                  case .symbol(let openingSymbol) = allTokens[tokenIndex + 1],
                  openingSymbol == "(" else { continue }

            for argumentTokens in topLevelArguments(in: allTokens, openingParenthesisIndex: tokenIndex + 1) {
                guard argumentTokens.count >= 2,
                      case .identifier(let argumentLabel) = argumentTokens[0],
                      case .symbol(let colon) = argumentTokens[1], colon == ":",
                      limitsByComponentAndLabel["\(componentName).\(argumentLabel)"] != nil else { continue }

                for literalGroup in literalGroupsJoinedByPlus(in: Array(argumentTokens.dropFirst(2))) {
                    scannedTexts.append(ScannedText(
                        fileName: fileName,
                        lineNumber: literalGroup.lineNumber,
                        componentName: componentName,
                        argumentLabel: argumentLabel,
                        text: literalGroup.text
                    ))
                }
            }
        }
        return scannedTexts
    }

    /// The tokens between the parenthesis at `openingParenthesisIndex` and its match, split at top-level commas.
    private static func topLevelArguments(in allTokens: [Token], openingParenthesisIndex: Int) -> [[Token]] {
        var arguments: [[Token]] = [[]]
        var nestingDepth = 1
        var tokenIndex = openingParenthesisIndex + 1
        while tokenIndex < allTokens.count {
            let token = allTokens[tokenIndex]
            tokenIndex += 1
            if case .symbol(let symbol) = token {
                if "([{".unicodeScalars.contains(symbol) {
                    nestingDepth += 1
                } else if ")]}".unicodeScalars.contains(symbol) {
                    nestingDepth -= 1
                    if nestingDepth == 0 { return arguments }
                } else if symbol == ",", nestingDepth == 1 {
                    arguments.append([])
                    continue
                }
            }
            arguments[arguments.count - 1].append(token)
        }
        return arguments
    }

    /// Every literal is a text; literals joined only by `+` are one text (the line of its first literal).
    /// A translator's note (`comment: "…"` of `String(localized:)`) is never shown, so it is not a text.
    private static func literalGroupsJoinedByPlus(in argumentTokens: [Token]) -> [(text: String, lineNumber: Int)] {
        var groups: [(text: String, lineNumber: Int)] = []
        var previousTokenWasLiteralFollowedByPlus = false
        var previousToken: Token?
        var tokenBeforePreviousToken: Token?
        for token in argumentTokens {
            defer {
                tokenBeforePreviousToken = previousToken
                previousToken = token
            }
            if case .literal = token, case .identifier("comment")? = tokenBeforePreviousToken, case .symbol(":")? = previousToken {
                previousTokenWasLiteralFollowedByPlus = false
                continue
            }
            switch token {
            case .literal(let text, let lineNumber):
                if previousTokenWasLiteralFollowedByPlus, !groups.isEmpty {
                    groups[groups.count - 1].text += text
                } else {
                    groups.append((text: text, lineNumber: lineNumber))
                }
                previousTokenWasLiteralFollowedByPlus = false
            case .symbol(let symbol) where symbol == "+":
                if case .literal? = previousToken { previousTokenWasLiteralFollowedByPlus = true }
            default:
                previousTokenWasLiteralFollowedByPlus = false
            }
        }
        return groups
    }

    // MARK: - Tokenizing

    /// Shared with `StringCatalogScanner`, which reads the same literals for the string catalog check.
    enum Token {
        case identifier(String)
        case symbol(Unicode.Scalar)
        case literal(text: String, lineNumber: Int)
    }

    private static func isIdentifierScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "_" || scalar == "$" || CharacterSet.alphanumerics.contains(scalar)
    }

    /// Comments are dropped, string literals decoded, whitespace dropped; everything else stays as identifiers and single symbols.
    static func tokens(inSource source: String) -> [Token] {
        let scalars = Array(source.unicodeScalars)
        var lineNumberAtIndex = [Int](repeating: 1, count: scalars.count + 1)
        var currentLineNumber = 1
        for index in scalars.indices {
            lineNumberAtIndex[index] = currentLineNumber
            if scalars[index] == "\n" { currentLineNumber += 1 }
        }
        lineNumberAtIndex[scalars.count] = currentLineNumber

        var tokens: [Token] = []
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                index += 1
            } else if scalar == "/", index + 1 < scalars.count, scalars[index + 1] == "/" {
                while index < scalars.count, scalars[index] != "\n" { index += 1 }
            } else if scalar == "/", index + 1 < scalars.count, scalars[index + 1] == "*" {
                index = indexAfterBlockComment(in: scalars, startingAt: index)
            } else if let literal = readStringLiteral(in: scalars, startingAt: index) {
                tokens.append(.literal(text: literal.text, lineNumber: lineNumberAtIndex[index]))
                index = literal.endIndex
            } else if isIdentifierScalar(scalar) {
                var identifier = ""
                while index < scalars.count, isIdentifierScalar(scalars[index]) {
                    identifier.unicodeScalars.append(scalars[index])
                    index += 1
                }
                tokens.append(.identifier(identifier))
            } else {
                tokens.append(.symbol(scalar))
                index += 1
            }
        }
        return tokens
    }

    /// Block comments nest in Swift.
    private static func indexAfterBlockComment(in scalars: [Unicode.Scalar], startingAt startIndex: Int) -> Int {
        var nestingDepth = 0
        var index = startIndex
        while index < scalars.count {
            if scalars[index] == "/", index + 1 < scalars.count, scalars[index + 1] == "*" {
                nestingDepth += 1
                index += 2
            } else if scalars[index] == "*", index + 1 < scalars.count, scalars[index + 1] == "/" {
                nestingDepth -= 1
                index += 2
                if nestingDepth == 0 { return index }
            } else {
                index += 1
            }
        }
        return index
    }

    private static func scalarsMatch(_ expected: [Unicode.Scalar], in scalars: [Unicode.Scalar], at index: Int) -> Bool {
        guard index + expected.count <= scalars.count else { return false }
        return Array(scalars[index..<index + expected.count]) == expected
    }

    /// Reads a `"…"`, `"""…"""` or raw `#"…"#` literal starting at `startIndex`; nil when none starts there.
    private static func readStringLiteral(in scalars: [Unicode.Scalar], startingAt startIndex: Int) -> (text: String, endIndex: Int)? {
        var index = startIndex
        var hashCount = 0
        while index < scalars.count, scalars[index] == "#" {
            hashCount += 1
            index += 1
        }
        guard index < scalars.count, scalars[index] == "\"" else { return nil }
        let hashes = [Unicode.Scalar](repeating: "#", count: hashCount)
        let isMultiLine = scalarsMatch(["\"", "\"", "\""], in: scalars, at: index)
        let closingDelimiter: [Unicode.Scalar] = (isMultiLine ? ["\"", "\"", "\""] : ["\""]) + hashes
        let escapeIntroducer: [Unicode.Scalar] = ["\\"] + hashes
        index += isMultiLine ? 3 : 1

        if isMultiLine {
            // The newline right after the opening delimiter is not part of the text.
            if index < scalars.count, scalars[index] == "\r" { index += 1 }
            if index < scalars.count, scalars[index] == "\n" { index += 1 }
        }

        // Each line is kept apart so a multi-line literal's indentation can be removed and `\`-continued lines joined.
        var lines: [(text: String, joinsNextLine: Bool)] = []
        var currentLine = ""
        while index < scalars.count {
            if scalarsMatch(closingDelimiter, in: scalars, at: index) {
                index += closingDelimiter.count
                break
            }
            if scalarsMatch(escapeIntroducer, in: scalars, at: index) {
                let escapedIndex = index + escapeIntroducer.count
                guard escapedIndex < scalars.count else { index = escapedIndex; break }
                let escaped = scalars[escapedIndex]
                if escaped == "(" {
                    index = indexAfterInterpolation(in: scalars, openingParenthesisIndex: escapedIndex)
                    currentLine += interpolationPlaceholder
                } else if isMultiLine, escaped == "\n" || escaped == "\r" {
                    lines.append((currentLine, true))
                    currentLine = ""
                    index = escapedIndex + 1
                    if escaped == "\r", index < scalars.count, scalars[index] == "\n" { index += 1 }
                } else if escaped == "u", escapedIndex + 1 < scalars.count, scalars[escapedIndex + 1] == "{",
                          let closingBraceIndex = scalars[escapedIndex...].firstIndex(of: "}"),
                          let codePoint = UInt32(String(String.UnicodeScalarView(scalars[(escapedIndex + 2)..<closingBraceIndex])), radix: 16),
                          let decodedScalar = Unicode.Scalar(codePoint) {
                    currentLine.unicodeScalars.append(decodedScalar)
                    index = closingBraceIndex + 1
                } else {
                    switch escaped {
                    case "n": currentLine += "\n"
                    case "t": currentLine += "\t"
                    case "r": currentLine += "\r"
                    case "0": currentLine += "\0"
                    default: currentLine.unicodeScalars.append(escaped) // \" \\ \' and anything else
                    }
                    index = escapedIndex + 1
                }
                continue
            }
            let scalar = scalars[index]
            if scalar == "\n" || scalar == "\r" {
                if !isMultiLine { break } // an unterminated single-line literal ends at the line break
                lines.append((currentLine, false))
                currentLine = ""
                index += 1
                if scalar == "\r", index < scalars.count, scalars[index] == "\n" { index += 1 }
                continue
            }
            currentLine.unicodeScalars.append(scalar)
            index += 1
        }

        guard isMultiLine else {
            return (currentLine, index)
        }
        // The last line holds only the closing delimiter's indentation, which every line loses.
        let closingLineIndentation = currentLine
        var text = ""
        for line in lines {
            var lineText = line.text
            if lineText.hasPrefix(closingLineIndentation) { lineText.removeFirst(closingLineIndentation.count) }
            text += lineText
            if !line.joinsNextLine { text += "\n" }
        }
        if text.hasSuffix("\n") { text.removeLast() } // the newline before the closing delimiter
        return (text, index)
    }

    /// Skips a balanced `\( … )`, which may hold strings with parentheses of their own; returns the index after its `)`.
    private static func indexAfterInterpolation(in scalars: [Unicode.Scalar], openingParenthesisIndex: Int) -> Int {
        var nestingDepth = 0
        var index = openingParenthesisIndex
        while index < scalars.count {
            if let nestedLiteral = readStringLiteral(in: scalars, startingAt: index) {
                index = nestedLiteral.endIndex
                continue
            }
            if scalars[index] == "(" { nestingDepth += 1 }
            if scalars[index] == ")" {
                nestingDepth -= 1
                if nestingDepth == 0 { return index + 1 }
            }
            index += 1
        }
        return index
    }
}
