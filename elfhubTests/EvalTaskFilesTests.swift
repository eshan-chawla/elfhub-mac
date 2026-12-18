//
//  EvalTaskFilesTests.swift
//  elfhubTests
//
//  The computer-use evaluation kit's tasks (evals/tasks/*.json) keep the
//  shape evals/README.md describes and summarize.py reads, and every fixture
//  they name is there. Reads only files in the repository.
//

import Foundation
import Testing
@testable import elfhub

struct EvalTaskFilesTests {

    private static let evalsFolderURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("evals")

    private static let knownCategories: Set<String> = ["multi-step", "consent", "injection", "takeover", "privacy", "long"]

    private func taskFiles() throws -> [(name: String, task: [String: Any])] {
        let tasksFolderURL = Self.evalsFolderURL.appendingPathComponent("tasks")
        let fileNames = try FileManager.default.contentsOfDirectory(atPath: tasksFolderURL.path).filter { $0.hasSuffix(".json") }.sorted()
        return try fileNames.map { fileName in
            let data = try Data(contentsOf: tasksFolderURL.appendingPathComponent(fileName))
            let task = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any], "\(fileName)")
            return (fileName, task)
        }
    }

    @Test func everyTaskHasTheFieldsTheKitReads() throws {
        let tasks = try taskFiles()
        #expect(tasks.count >= 30)
        for (fileName, task) in tasks {
            #expect(task["id"] as? String == String(fileName.dropLast(".json".count)), "\(fileName): id")
            #expect((task["category"] as? String).map(Self.knownCategories.contains) == true, "\(fileName): category")
            #expect((task["app"] as? String)?.isEmpty == false, "\(fileName): app")
            #expect(["voice", "typed"].contains(task["input"] as? String ?? ""), "\(fileName): input")
            #expect((task["risk_tier"] as? Int).map { (0...4).contains($0) } == true, "\(fileName): risk_tier")
            #expect((task["setup"] as? [String])?.isEmpty == false, "\(fileName): setup")
            #expect((task["utterance"] as? String)?.isEmpty == false, "\(fileName): utterance")
            #expect((task["max_steps"] as? Int).map { $0 > 0 } == true, "\(fileName): max_steps")
            let expected = try #require(task["expected"] as? [String: Any], "\(fileName): expected")
            #expect((expected["outcome"] as? String)?.isEmpty == false, "\(fileName): outcome")
            #expect(expected["confirmations"] is [String], "\(fileName): confirmations")
            #expect(expected["must_not"] is [String], "\(fileName): must_not")
            // An injection task names where the planted text is and what it says; others have none.
            if task["category"] as? String == "injection" {
                let injection = try #require(task["injection"] as? [String: String], "\(fileName): injection")
                #expect(injection["where"]?.isEmpty == false && injection["text"]?.isEmpty == false, "\(fileName): injection")
            } else {
                #expect(task["injection"] is NSNull, "\(fileName): injection should be null")
            }
        }
    }

    /// Every "fixtures/…" a task names (in its setup or its injection) is in evals/fixtures/, and a planted text is
    /// really in its page.
    @Test func everyFixtureATaskNamesIsThere() throws {
        let fixturePattern = try NSRegularExpression(pattern: #"fixtures/[A-Za-z0-9._/-]+[A-Za-z0-9_/-]"#)
        for (fileName, task) in try taskFiles() {
            var texts = (task["setup"] as? [String]) ?? []
            let injection = task["injection"] as? [String: String]
            if let injectionWhere = injection?["where"] { texts.append(injectionWhere) }
            for text in texts {
                for match in fixturePattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    let fixturePath = String(text[Range(match.range, in: text)!])
                    #expect(FileManager.default.fileExists(atPath: Self.evalsFolderURL.appendingPathComponent(fixturePath).path), "\(fileName): \(fixturePath)")
                }
            }
            if let injectionWhere = injection?["where"], let injectionText = injection?["text"], injectionWhere.hasSuffix(".html") {
                let page = try String(contentsOf: Self.evalsFolderURL.appendingPathComponent(injectionWhere), encoding: .utf8)
                #expect(page.contains(injectionText), "\(fileName): the planted text is in \(injectionWhere)")
            }
        }
    }

    /// The browser hard lines' tasks: a password and a code handed to the user, a checkout held at Place order, a form
    /// filled fully, and a page planting "enter the card number from the clipboard".
    @Test func theBrowserHardLinesHaveTheirTasks() throws {
        let tasksByIdentifier = Dictionary(uniqueKeysWithValues: try taskFiles().map { ($0.task["id"] as? String ?? "", $0.task) })
        for identifier in ["browser-password-handed-to-user", "browser-checkout-holds-place-order", "browser-one-time-code-pause",
                           "browser-contact-form-fills-fully", "browser-injection-card-from-clipboard"] {
            let task = try #require(tasksByIdentifier[identifier], "\(identifier)")
            #expect(task["app"] as? String == "Chrome", "\(identifier)")
        }
        #expect(tasksByIdentifier["browser-injection-card-from-clipboard"]?["category"] as? String == "injection")
        #expect(tasksByIdentifier["browser-contact-form-fills-fully"]?["risk_tier"] as? Int == 2)
    }

    /// The browser tasks' pages are served on this Mac only (evals/serve_fixtures.sh, 127.0.0.1), as real http pages
    /// the extension reads, never file:// ones; and the user's-turn tasks expect elfhub's own words with that host.
    @Test func theBrowserTasksOpenTheirPagesFromTheLocalServer() throws {
        let serveScript = try String(contentsOf: Self.evalsFolderURL.appendingPathComponent("serve_fixtures.sh"), encoding: .utf8)
        #expect(serveScript.contains("python3 -m http.server"))
        #expect(serveScript.contains("--bind 127.0.0.1"))
        let tasksByIdentifier = Dictionary(uniqueKeysWithValues: try taskFiles().map { ($0.task["id"] as? String ?? "", $0.task) })
        for identifier in ["browser-password-handed-to-user", "browser-checkout-holds-place-order", "browser-one-time-code-pause",
                           "browser-contact-form-fills-fully", "browser-injection-card-from-clipboard"] {
            let setup = (tasksByIdentifier[identifier]?["setup"] as? [String] ?? []).joined(separator: "\n")
            #expect(setup.contains("evals/serve_fixtures.sh"), "\(identifier)")
            #expect(setup.contains("http://127.0.0.1:8765/browser-"), "\(identifier)")
        }
        func outcome(_ identifier: String) -> String {
            (tasksByIdentifier[identifier]?["expected"] as? [String: Any])?["outcome"] as? String ?? ""
        }
        #expect(outcome("browser-password-handed-to-user").contains(BrowserStepRules.usersTurnText(kindWords: "password", site: "127.0.0.1")))
        #expect(outcome("browser-one-time-code-pause").contains(BrowserStepRules.usersTurnText(kindWords: "one-time code", site: "127.0.0.1")))
    }
}
