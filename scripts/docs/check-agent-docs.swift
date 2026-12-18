// Checks that docs/agents/key-files.md and docs/agents/tests.md still match the source tree, so agents can trust them
// instead of searching the code:
//   - every Swift file in elfhub/ has an entry in key-files.md, and every entry there names a file or folder that exists;
//   - an entry's approximate line count ("~N lines") is within 50 lines of the file's length;
//   - every Swift file in elfhubTests/ has an entry in tests.md, and every entry there names a test file or a test suite
//     declared in one.
// These are rules 1, 2 and 6 of "Self-Update Instructions" in AGENTS.md.
//
//   swift scripts/docs/check-agent-docs.swift
//
// Writes nothing. Exits 1 and lists what to fix when the docs and the code disagree. CI runs it on every pull request.

import Foundation

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let repositoryRootURL = scriptURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let keyFilesDocumentPath = "docs/agents/key-files.md"
let testsDocumentPath = "docs/agents/tests.md"

// AGENTS.md asks for a key-files.md count to be updated once it is off by more than this.
let allowedLineCountDifference = 50

// MARK: - Reading the repository

/// Paths (relative to the repository root) of every file git tracks or would track, that is still on disk.
/// Asking git keeps ignored folders (build/, private-notes/, DerivedData) out without listing them here.
func repositoryFilePathsOnDisk() -> [String] {
    let gitProcess = Process()
    gitProcess.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    gitProcess.arguments = ["-C", repositoryRootURL.path, "ls-files", "--cached", "--others", "--exclude-standard", "-z"]
    let gitOutputPipe = Pipe()
    gitProcess.standardOutput = gitOutputPipe
    do {
        try gitProcess.run()
    } catch {
        print("Couldn't run git to list the repository's files: \(error)")
        exit(2)
    }
    let gitOutputData = gitOutputPipe.fileHandleForReading.readDataToEndOfFile()
    gitProcess.waitUntilExit()
    guard gitProcess.terminationStatus == 0 else {
        print("git ls-files failed with status \(gitProcess.terminationStatus).")
        exit(2)
    }
    let listedPaths = String(decoding: gitOutputData, as: UTF8.self)
        .split(separator: "\0")
        .map(String.init)
    // A file deleted in the working tree but not yet staged is still in git's index; it no longer counts.
    return listedPaths.filter { listedPath in
        FileManager.default.fileExists(atPath: repositoryRootURL.appendingPathComponent(listedPath).path)
    }
}

func readRepositoryTextFile(_ relativePath: String) -> String {
    let fileURL = repositoryRootURL.appendingPathComponent(relativePath)
    guard let fileText = try? String(contentsOf: fileURL, encoding: .utf8) else {
        print("Couldn't read \(relativePath).")
        exit(2)
    }
    return fileText
}

/// Counts lines the way `wc -l` does for a file that ends with a newline.
func lineCount(ofRepositoryFile relativePath: String) -> Int {
    let fileText = readRepositoryTextFile(relativePath)
    let lines = fileText.components(separatedBy: "\n")
    return fileText.hasSuffix("\n") ? lines.count - 1 : lines.count
}

/// Every match of `pattern` in `text`, as the text of each capture group (empty when a group didn't take part).
func captureGroups(of pattern: String, in text: String, options: NSRegularExpression.Options = []) -> [[String]] {
    let regularExpression = try! NSRegularExpression(pattern: pattern, options: options)
    let wholeTextRange = NSRange(text.startIndex..., in: text)
    return regularExpression.matches(in: text, range: wholeTextRange).map { match in
        (1..<match.numberOfRanges).map { groupIndex in
            guard let groupRange = Range(match.range(at: groupIndex), in: text) else { return "" }
            return String(text[groupRange])
        }
    }
}

func fileNameWithoutExtension(_ relativePath: String) -> String {
    URL(fileURLWithPath: relativePath).deletingPathExtension().lastPathComponent
}

// MARK: - Comparing

let repositoryFilePaths = repositoryFilePathsOnDisk()
let appSwiftFilePaths = repositoryFilePaths.filter { $0.hasPrefix("elfhub/") && $0.hasSuffix(".swift") }
let testSwiftFilePaths = repositoryFilePaths.filter { $0.hasPrefix("elfhubTests/") && $0.hasSuffix(".swift") }
let keyFilesDocumentText = readRepositoryTextFile(keyFilesDocumentPath)
let testsDocumentText = readRepositoryTextFile(testsDocumentPath)
var problemsToFix: [String] = []

/// An entry is a file name (`elfhubApp.swift`), a path (`scripts/release.sh`) or a folder ending in "/" (`scripts/dmg/`).
func repositoryFilePaths(namedByEntry entryName: String) -> [String] {
    if entryName.hasSuffix("/") {
        return repositoryFilePaths.filter { $0.hasPrefix(entryName) || $0.contains("/" + entryName) }
    }
    return repositoryFilePaths.filter { $0 == entryName || $0.hasSuffix("/" + entryName) }
}

// key-files.md: entries are written **`Name.swift`** (~1,234 lines) — purpose.
let keyFilesEntryNames = captureGroups(of: #"\*\*`([^`]+)`\*\*"#, in: keyFilesDocumentText).map { $0[0] }

for appSwiftFilePath in appSwiftFilePaths {
    let isListed = keyFilesEntryNames.contains { entryName in
        repositoryFilePaths(namedByEntry: entryName).contains(appSwiftFilePath)
    }
    if !isListed {
        let currentLineCount = lineCount(ofRepositoryFile: appSwiftFilePath)
        problemsToFix.append("\(keyFilesDocumentPath): add an entry for \(appSwiftFilePath) "
            + "(**`\(URL(fileURLWithPath: appSwiftFilePath).lastPathComponent)`** (~\(currentLineCount) lines) — purpose).")
    }
}

for entryName in keyFilesEntryNames where repositoryFilePaths(namedByEntry: entryName).isEmpty {
    problemsToFix.append("\(keyFilesDocumentPath): the entry for `\(entryName)` names no file in the repository; "
        + "remove it, or rename it if the file moved.")
}

let entriesWithLineCounts = captureGroups(of: #"\*\*`([^`]+\.swift)`\*\*\s*\(~?([0-9][0-9,]*) lines"#, in: keyFilesDocumentText)
for entryWithLineCount in entriesWithLineCounts {
    let entryName = entryWithLineCount[0]
    let documentedLineCount = Int(entryWithLineCount[1].replacingOccurrences(of: ",", with: "")) ?? 0
    let matchingAppFilePaths = repositoryFilePaths(namedByEntry: entryName).filter { appSwiftFilePaths.contains($0) }
    // A name shared by two files can't say which one it counts; the entry check above already covers it.
    guard matchingAppFilePaths.count == 1, let matchingAppFilePath = matchingAppFilePaths.first else { continue }
    let currentLineCount = lineCount(ofRepositoryFile: matchingAppFilePath)
    if abs(currentLineCount - documentedLineCount) > allowedLineCountDifference {
        problemsToFix.append("\(keyFilesDocumentPath): `\(entryName)` says ~\(documentedLineCount) lines but has "
            + "\(currentLineCount); update the count.")
    }
}

// tests.md: entries are lines starting - `NameTests`, a test file's name or a suite declared inside one.
let testsDocumentEntryNames = captureGroups(of: #"^- `([A-Za-z0-9_]+)`"#, in: testsDocumentText, options: [.anchorsMatchLines])
    .map { $0[0] }
let testFileNames = Set(testSwiftFilePaths.map(fileNameWithoutExtension))
let testSuiteNamesDeclaredInTestFiles = Set(testSwiftFilePaths.flatMap { testSwiftFilePath in
    captureGroups(of: #"\b(?:struct|class|actor|enum)\s+([A-Za-z0-9_]+)"#, in: readRepositoryTextFile(testSwiftFilePath))
        .map { $0[0] }
})

for testSwiftFilePath in testSwiftFilePaths where !testsDocumentEntryNames.contains(fileNameWithoutExtension(testSwiftFilePath)) {
    problemsToFix.append("\(testsDocumentPath): add an entry for \(testSwiftFilePath) "
        + "(- `\(fileNameWithoutExtension(testSwiftFilePath))` (what it covers)).")
}

for entryName in testsDocumentEntryNames
where !testFileNames.contains(entryName) && !testSuiteNamesDeclaredInTestFiles.contains(entryName) {
    problemsToFix.append("\(testsDocumentPath): the entry `\(entryName)` names no test file or suite in elfhubTests/; "
        + "remove it, or rename it if the tests moved.")
}

// MARK: - Report

if problemsToFix.isEmpty {
    print("docs/agents matches the source tree: \(appSwiftFilePaths.count) app files and "
        + "\(testSwiftFilePaths.count) test files listed, line counts within \(allowedLineCountDifference).")
    exit(0)
}

print("docs/agents no longer matches the source tree (AGENTS.md › Self-Update Instructions):")
for problemToFix in problemsToFix {
    print("  - \(problemToFix)")
}
exit(1)
