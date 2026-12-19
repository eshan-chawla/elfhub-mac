//
//  ElfEffectCardTextTests.swift
//  elfhubTests
//
//  The approval card's text in any language: hidden characters are shown as
//  code points only inside the payload's values (a command, a path, a
//  connector's arguments), never in the card's own translated wording, where
//  Hindi writes conjuncts with zero-width joiners. A card parked before the
//  app's language changed is refused with its own calm reason, not the one
//  for a card that doesn't match what would run.
//

import Foundation
import Testing
@testable import elfhub

/// A kind whose card wording is Hindi with zero-width joiners in it, around one payload value.
enum TranslatedTemplateTestEffect: ElfEffectKindDefinition {
    struct Payload: Codable, Equatable, Sendable {
        let message: String
    }
    struct AlwaysAllowPattern: Codable, Equatable, Sendable {}

    /// "क्‍ष" (a half form, with U+200D) and "क्‌ष" (no conjunct, with U+200C): what a Hindi translation may hold.
    static let templateBeforeThePayload = "संदेश क्\u{200D}ष और क्\u{200C}ष: "

    static let kind = ElfEffectKind(rawValue: "translated-template-test")
    static let runsCommands = false

    static func plainWords(for payload: Payload) -> String { "Post a message" }

    static func displayText(for payload: Payload) -> String {
        templateBeforeThePayload + ElfEffectPayloadText.visibleOnOneLine(payload.message)
    }

    static func alwaysAllowOffer(for payload: Payload) -> ElfEffectAlwaysAllowProposal<AlwaysAllowPattern>? { nil }

    static func pattern(_ pattern: AlwaysAllowPattern, covers payload: Payload) -> Bool { false }
}

@MainActor
struct ElfEffectCardTextTests {

    private func makeContext() -> ElfToolContext {
        ElfToolContext(
            elf: Elf(id: "juniper", home: ElfHome(directory: FileManager.default.temporaryDirectory), configuration: ElfConfiguration()),
            changeLog: ElfChangeLog(home: ElfHome(directory: FileManager.default.temporaryDirectory)),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "post it",
            turnEffectLedger: ElfTurnEffectLedger()
        )
    }

    @Test func theCardsOwnTranslatedWordingKeepsItsJoinersAndThePayloadShowsItsOwn() throws {
        let request = try ElfEffectApprovalRequest.make(
            TranslatedTemplateTestEffect.self,
            payload: TranslatedTemplateTestEffect.Payload(message: "hi\u{200D}there"),
            offersAlwaysAllow: false,
            context: makeContext()
        )
        #expect(request.exactPayload.hasPrefix(TranslatedTemplateTestEffect.templateBeforeThePayload))
        let wordingOutsideThePayload = String(request.exactPayload.dropLast("hi⟨U+200D⟩there".count))
        #expect(wordingOutsideThePayload == TranslatedTemplateTestEffect.templateBeforeThePayload)
        #expect(!wordingOutsideThePayload.contains("⟨U+"), "the card's own wording shows as written")
        #expect(request.exactPayload.hasSuffix("hi⟨U+200D⟩there"), "a joiner in the payload still shows as its code point")

        let gate = ElfEffectApprovalGate(actionLog: ComputerUseAuditLog(logFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("card-text-\(UUID().uuidString).jsonl")))
        gate.registerScreenStepKind(TranslatedTemplateTestEffect.self)
        #expect(gate.refusal(for: request) == nil, "what the card shows is what its payload renders to")
    }

    /// Every real kind's payload values show their hidden characters, now that the card's wording isn't passed
    /// through `visible` as a whole.
    @Test func eachKindShowsAJoinerInItsPayloadValues() {
        let connectorText = ConnectorToolCallEffect.displayText(for: ConnectorToolCallEffect.Payload(
            serverIdentifier: UUID(), serverName: "Lin\u{200D}ear", serverAddress: "https://mcp.example.com",
            toolName: "create\u{200D}issue", toolFingerprint: "", argumentsJSON: "{\n  \"title\" : \"a\u{200D}b\"\n}"
        ))
        #expect(!connectorText.unicodeScalars.contains("\u{200D}"))
        #expect(connectorText.components(separatedBy: "⟨U+200D⟩").count == 4)

        let terminalText = TerminalCommandEffect.displayText(for: TerminalCommandLine(
            commandLineText: "rm\u{200D} -rf x", applicationName: "Term\u{200D}inal", applicationBundleIdentifier: "com.apple.Terminal",
            workingFolderPath: "/tmp/a\u{200D}b"
        ))
        #expect(!terminalText.unicodeScalars.contains("\u{200D}"))
        #expect(terminalText.components(separatedBy: "⟨U+200D⟩").count == 4)
    }
}
