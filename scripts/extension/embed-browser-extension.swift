// Writes elfhub/BrowserExtensionFiles.swift from the files in browser-extension/.
//
//   swift scripts/extension/embed-browser-extension.swift           rewrite the Swift file
//   swift scripts/extension/embed-browser-extension.swift --check   write nothing; exit 1 if it would change
//
// browser-extension/ is the source. Run this after every change there and commit both; never edit
// elfhub/BrowserExtensionFiles.swift by hand (BrowserExtensionFilesTests fails when the two differ).

import Foundation

let fileManager = FileManager.default
let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let repositoryRootURL = scriptURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let extensionFolderURL = repositoryRootURL.appendingPathComponent("browser-extension")
let swiftFileURL = repositoryRootURL.appendingPathComponent("elfhub/BrowserExtensionFiles.swift")
let onlyChecking = CommandLine.arguments.contains("--check")

let fileHeader = """
//
//  BrowserExtensionFiles.swift
//  elfhub
//
//  The browser extension's files as text, so Setup can write them to a folder the user loads
//  unpacked. browser-extension/ holds the same files for developers; this file is written from
//  them by `swift scripts/extension/embed-browser-extension.swift` and never edited by hand
//  (BrowserExtensionFilesTests fails when the two differ). The manifest's "key" pins the
//  extension ID, which the native messaging host manifest must list as an allowed origin.
//

import Foundation

enum BrowserExtensionFiles {

    /// What Chrome derives from the manifest's "key" (checked by the tests).
    nonisolated static let extensionIdentifier = "plodpfgepjbibmcooefaapibpclenkdl"

    /// File name to exact file contents.
    static let files: [String: String] = [

"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let fileNames: [String]
do {
    fileNames = try fileManager.contentsOfDirectory(atPath: extensionFolderURL.path)
        .filter { $0 != "README.md" && !$0.hasPrefix(".") }
        .sorted()
} catch {
    fail("Cannot read \(extensionFolderURL.path): \(error)")
}

var swiftFileText = fileHeader
for fileName in fileNames {
    let fileURL = extensionFolderURL.appendingPathComponent(fileName)
    guard let fileContents = try? String(contentsOf: fileURL, encoding: .utf8) else {
        fail("Cannot read \(fileURL.path) as UTF-8 text")
    }
    if fileContents.contains("\"\"\"#") {
        fail("\(fileName) contains \"\"\"# which would end its raw string literal early")
    }
    swiftFileText += "        \"\(fileName)\": #\"\"\"\n\(fileContents)\n\"\"\"#,\n"
}
swiftFileText += "    ]\n}\n"

let currentSwiftFileText = try? String(contentsOf: swiftFileURL, encoding: .utf8)
if onlyChecking {
    if currentSwiftFileText == swiftFileText {
        exit(0)
    }
    fail("elfhub/BrowserExtensionFiles.swift is out of date; run swift scripts/extension/embed-browser-extension.swift")
}
if currentSwiftFileText != swiftFileText {
    do {
        try swiftFileText.write(to: swiftFileURL, atomically: true, encoding: .utf8)
    } catch {
        fail("Cannot write \(swiftFileURL.path): \(error)")
    }
}
