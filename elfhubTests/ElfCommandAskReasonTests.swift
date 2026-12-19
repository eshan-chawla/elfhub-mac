//
//  ElfCommandAskReasonTests.swift
//  elfhubTests
//
//  The command card's reasons as stable codes: every reason survives being
//  stored in a parked payload, a payload saved before the codes (reasons as
//  English text) still decodes and reads as it did, the card shows one
//  sentence per reason, and the English the model reads hasn't changed.
//

import Foundation
import Testing
@testable import elfhub

struct ElfCommandAskReasonTests {

    static let everyKindOfReason: [ElfCommandAskReason] = [
        .pipe, .orElse, .andThen, .runsInTheBackground, .oneCommandAfterAnother, .redirection, .variableOrCommandOutput,
        .backticks, .glob, .braces, .parentheses, .homeFolderTilde, .comment, .backslash, .historyOrNegation, .zshPattern,
        .specialCharacter(codePoints: "U+00A0"), .equalsAtAWordsStart, .variableSetForTheCommand,
        .administratorRights(word: "sudo"),
        .usesTheKeychainTool, .usesTheAppControlTool, .usesTheLaunchTool, .shutsDownOrRestartsTheMac(tool: "shutdown"),
        .runsOtherCommandsAsItsTold(executable: "xargs"), .opensAppsFilesOrAddresses, .usesTheNetwork(tool: "git push"),
        .findRunsDeletesOrWrites(action: "-exec"), .changesWhatGitRunsOrWhereItWorks(option: "-c"),
        .givesGitAnAliasThatRunsACommand, .runsTheCommandsGitIsGiven(subcommand: "filter-branch"),
        .runsTheCommandsGitIsGiven(subcommand: nil), .runsCodeWrittenOnTheLine(interpreter: "python3", option: "-c"),
        .runsCommandsFromAwk, .runsCommandsOrWritesFilesFromSed, .runsInAProtectedPlace(place: "SSH keys and settings"),
        .namesAPlaceOnAnotherComputer, .namesAProtectedPlace(place: "system settings in /etc"), .namesElfhubsOwnData,
        .namesAPathOutsideItsFolder, .runsAProgramFromAFolderAnElfCanChange, .runsAFileElfhubCouldntRead,
        .runsWhereFilesChangedAfterOutsideContent(shownPlaces: ["build", "src"], morePlaceCount: 0),
        .runsWhereFilesChangedAfterOutsideContent(shownPlaces: ["a", "b", "c"], morePlaceCount: 2),
        .kitCheckFinding(problem: "runs code it downloads"), .written("an older reason"),
    ]

    @Test func everyReasonSurvivesBeingStored() throws {
        let encodedReasons = try JSONEncoder().encode(Self.everyKindOfReason)
        let decodedReasons = try JSONDecoder().decode([ElfCommandAskReason].self, from: encodedReasons)
        #expect(decodedReasons == Self.everyKindOfReason)
    }

    @Test func aReasonIsStoredAsItsCodeWithItsEnglishBeside() throws {
        let encodedReason = try JSONEncoder().encode(ElfCommandAskReason.usesTheNetwork(tool: "curl"))
        let storedObject = try #require(try JSONSerialization.jsonObject(with: encodedReason) as? [String: Any])
        #expect(storedObject["code"] as? String == "network")
        #expect(storedObject["values"] as? [String] == ["curl"])
        #expect(storedObject["english"] as? String == "uses the network (curl)")
    }

    /// A code this elfhub doesn't know (a newer one wrote it) reads as its English, never fails the payload.
    @Test func anUnknownCodeReadsAsItsEnglish() throws {
        let storedJSON = #"{"code": "something-new", "values": ["x"], "english": "does something new (x)"}"#
        let decodedReason = try JSONDecoder().decode(ElfCommandAskReason.self, from: Data(storedJSON.utf8))
        #expect(decodedReason == .written("does something new (x)"))
    }

    /// The English the model and a typed pattern's error read is what the reasons said before they had codes.
    @Test func theEnglishIsUnchanged() {
        #expect(ElfCommandAskReason.oneCommandAfterAnother.englishText == "; (one command after another)")
        #expect(ElfCommandAskReason.administratorRights(word: "sudo").englishText == "administrator rights (sudo)")
        #expect(ElfCommandAskReason.usesTheNetwork(tool: "curl").englishText == "uses the network (curl)")
        #expect(ElfCommandAskReason.runsCodeWrittenOnTheLine(interpreter: "python3", option: "-c").englishText
                == "runs code written on the line (python3 -c)")
        #expect(ElfCommandAskReason.runsInAProtectedPlace(place: "git hooks").englishText == "runs in git hooks")
        #expect(ElfCommandAskReason.runsWhereFilesChangedAfterOutsideContent(shownPlaces: ["a", "b", "c"], morePlaceCount: 2).englishText
                == "runs where files changed after an Elf read something from outside (a, b, c and 2 more); check them, then press “I checked them” in its Changes")
        guard case .failure(let problem) = CommandPattern.parse("ls | wc") else {
            Issue.record("a pipe isn't a pattern")
            return
        }
        #expect(problem.reason.contains("a pipe (|)"))
    }

    @Test func theLineReaderAndTheFlagsGiveCodes() {
        guard case .success(.needsTheShell(let shellReasons)) = ElfCommandLine.read("sudo ls | wc -l; echo `id`") else {
            Issue.record("should need the shell")
            return
        }
        #expect(shellReasons == [.pipe, .oneCommandAfterAnother, .backticks, .administratorRights(word: "sudo")])
        #expect(ElfCommandStaticFlags.reasons(commandLine: "npm install", plainWords: ["npm", "install"]) == [.usesTheNetwork(tool: "npm install")])
        #expect(ElfCommandStaticFlags.reasons(commandLine: "curl https://example.com", plainWords: ["curl", "https://example.com"])
                .contains(.kitCheckFinding(problem: "uses the network")))
    }

    // MARK: - On the card

    private static func request(shellReasons: [ElfCommandAskReason], alwaysAsksReasons: [ElfCommandAskReason]) -> ElfCommandRequest {
        ElfCommandRequest(
            commandLine: "ls | wc -l", plainWords: shellReasons.isEmpty ? ["ls"] : nil, executablePath: "/bin/zsh",
            workingFolderPath: "/tmp", timeLimitSeconds: 120, shellReasons: shellReasons, alwaysAsksReasons: alwaysAsksReasons,
            origin: .hub
        )
    }

    @Test func theCardShowsOneSentencePerReason() {
        let cardText = RunCommandEffect.displayText(for: Self.request(
            shellReasons: [.pipe, .administratorRights(word: "sudo")],
            alwaysAsksReasons: [.usesTheNetwork(tool: "curl"), .namesAPathOutsideItsFolder]
        ))
        let cardLines = cardText.components(separatedBy: "\n")
        #expect(cardLines.contains("Through zsh, because it has a pipe (|)"))
        #expect(cardLines.contains("Through zsh, because it asks for administrator rights (sudo)"))
        #expect(cardLines.contains("Always asks: it uses the network (curl)"))
        #expect(cardLines.contains("Always asks: it names a path outside its folder"))
    }

    /// A card parked before the codes stored its reasons as English text: it decodes, and reads as the card it
    /// showed then, so the gate's comparison with its saved text still holds.
    @Test func aPayloadSavedBeforeTheCodesReadsAsItDid() throws {
        let savedPayloadJSON = """
        {"commandLine": "ls | wc -l; curl x", "executablePath": "/bin/zsh", "workingFolderPath": "/tmp", "timeLimitSeconds": 120,
         "shellReasons": ["a pipe (|)", "; (one command after another)"],
         "alwaysAsksReasons": ["uses the network (curl)", "names a path outside its folder"],
         "origin": {"hub": {}}}
        """
        let savedOrigin = try JSONEncoder().encode(ElfChangeLogEntry.Origin.hub)
        let payloadJSON = savedPayloadJSON.replacingOccurrences(of: #"{"hub": {}}"#, with: String(decoding: savedOrigin, as: UTF8.self))
        let decodedRequest = try JSONDecoder().decode(ElfCommandRequest.self, from: Data(payloadJSON.utf8))
        #expect(decodedRequest.shellReasons == [.written("a pipe (|)"), .written("; (one command after another)")])
        let cardLines = RunCommandEffect.displayText(for: decodedRequest).components(separatedBy: "\n")
        #expect(cardLines.contains("Through zsh, because it has a pipe (|), ; (one command after another)"))
        #expect(cardLines.contains("Always asks: it uses the network (curl); names a path outside its folder"))
    }
}
