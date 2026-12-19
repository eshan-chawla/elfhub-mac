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

    private static let commandRequest = ElfCommandRequest(
        commandLine: "ls", plainWords: ["ls"], executablePath: "/bin/ls", workingFolderPath: "/tmp", timeLimitSeconds: 120,
        shellReasons: [], alwaysAsksReasons: [], origin: .hub
    )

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

    /// The model reads a card's plain words in English whatever the app's language; the card and the pill show
    /// them translated.
    @Test func theModelReadsEnglishPlainWordsWhileTheCardShowsTranslatedOnes() throws {
        let englishRequest = try ElfEffectApprovalRequest.make(
            TestLogEffect.self, payload: TestLogEffect.Payload(message: "hello"), offersAlwaysAllow: false, context: makeContext()
        )
        let request = ElfEffectApprovalRequest(
            kind: englishRequest.kind, elfIdentifier: englishRequest.elfIdentifier, elfName: "Juniper",
            plainWords: "Post a message to the test log", shownPlainWords: "Publicar un mensaje en el registro",
            exactPayload: englishRequest.exactPayload, structuredPayload: englishRequest.structuredPayload, alwaysAllowOffer: nil,
            usersOwnWords: "post hello", outsideContentReadThisTurn: [], chatHasReadOutsideContent: false, conversationIdentifier: nil
        )
        let card = ElfEffectApprovalCard(request: request, waitingTaskIdentifier: nil)
        #expect(card.shownPlainWords == "Publicar un mensaje en el registro")
        #expect(ElfEffectApprovalGate.pillSummary(for: card).contains("Publicar un mensaje en el registro"))
        let modelText = ElfEffectApprovalGate.notAllowedResultText(for: request)
        #expect(modelText.contains("Post a message to the test log"))
        #expect(!modelText.contains("Publicar"))

        // The real kinds' English words are plain literals, never looked up in the catalog.
        #expect(RunCommandEffect.plainWords(for: Self.commandRequest) == "Run a command on your Mac")
        #expect(TerminalCommandEffect.plainWords(for: TerminalCommandLine(
            commandLineText: "ls", applicationName: "Terminal", applicationBundleIdentifier: "com.apple.Terminal", workingFolderPath: nil
        )) == "Run a command in a terminal")
        let catalogKeys = Set(try StringCatalogScanner.loadCatalog().entries.map(\.key))
        for englishWords in ["Run a command on your Mac", "Add an event to your calendar", "Mark a reminder as done"] {
            #expect(catalogKeys.contains(englishWords), "the card's translated copy of “\(englishWords)” is in the catalog")
        }
    }

    /// A saved card from before there were two copies shows its English words.
    @Test func aCardSavedWithOnlyEnglishWordsStillShowsThem() throws {
        let request = try ElfEffectApprovalRequest.make(
            TestLogEffect.self, payload: TestLogEffect.Payload(message: "hello"), offersAlwaysAllow: false, context: makeContext()
        )
        var encodedObject = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        encodedObject.removeValue(forKey: "shownPlainWords")
        let olderRequest = try JSONDecoder().decode(ElfEffectApprovalRequest.self, from: JSONSerialization.data(withJSONObject: encodedObject))
        #expect(olderRequest.shownPlainWords == nil)
        #expect(ElfEffectApprovalCard(request: olderRequest, waitingTaskIdentifier: nil).shownPlainWords == "Post a message to the test log")
    }

    /// A card parked before the app's language changed renders differently now: it is refused with its own calm
    /// reason, while a card whose text doesn't match its payload in the same language keeps the stern one.
    @Test func aCardAskedInAnotherLanguageIsRefusedCalmly() throws {
        let gate = ElfEffectApprovalGate(actionLog: ComputerUseAuditLog(logFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("card-language-\(UUID().uuidString).jsonl")))
        gate.registerScreenStepKind(TranslatedTemplateTestEffect.self)
        gate.currentAppLanguage = { "en" }
        let freshRequest = try ElfEffectApprovalRequest.make(
            TranslatedTemplateTestEffect.self, payload: TranslatedTemplateTestEffect.Payload(message: "hello"),
            offersAlwaysAllow: false, context: makeContext()
        )
        func parkedRequest(exactPayload: String, askedInLanguage: String?) -> ElfEffectApprovalRequest {
            ElfEffectApprovalRequest(
                id: freshRequest.id, kind: freshRequest.kind, elfIdentifier: freshRequest.elfIdentifier, elfName: freshRequest.elfName,
                plainWords: freshRequest.plainWords, exactPayload: exactPayload, structuredPayload: freshRequest.structuredPayload,
                alwaysAllowOffer: nil, usersOwnWords: "post it", outsideContentReadThisTurn: [], chatHasReadOutsideContent: false,
                conversationIdentifier: nil, askedInLanguage: askedInLanguage
            )
        }
        let askedInHindi = parkedRequest(exactPayload: "संदेश: hello", askedInLanguage: "hi")
        #expect(gate.refusal(for: askedInHindi) == ElfEffectApprovalGate.languageChangedSinceAskedText)
        let tamperedInEnglish = parkedRequest(exactPayload: "say hello", askedInLanguage: "en")
        #expect(gate.refusal(for: tamperedInEnglish) == ElfEffectApprovalGate.shownTextDoesNotMatchText)
        let savedBeforeLanguagesWereKept = parkedRequest(exactPayload: "say hello", askedInLanguage: nil)
        #expect(gate.refusal(for: savedBeforeLanguagesWereKept) == ElfEffectApprovalGate.shownTextDoesNotMatchText)
        #expect(gate.refusal(for: parkedRequest(exactPayload: freshRequest.exactPayload, askedInLanguage: "hi")) == nil,
                "an unchanged rendering runs, whatever language it was asked in")
    }

    /// "Always allow" labels are saved as which label and its values, and put into words when shown, so a
    /// label saved in one language reads in the next; one saved as text before still reads as written.
    @Test func alwaysAllowLabelsAreSavedAsKeysAndShownInTheAppsLanguage() throws {
        let labels: [ElfEffectAlwaysAllowLabel] = [
            .addEventsToCalendar(calendarTitle: "Home"),
            .addRemindersToList(listTitle: "Groceries"),
            .useConnectorTool(toolName: "create_issue", serverName: "Linear"),
            .runCommandPattern(patternText: "git status", allowsMoreArguments: false),
            .runCommandPattern(patternText: "ls *", allowsMoreArguments: true),
            .written("Post messages to the test log"),
        ]
        for label in labels {
            let savedData = try JSONEncoder().encode(label)
            #expect(try JSONDecoder().decode(ElfEffectAlwaysAllowLabel.self, from: savedData) == label)
        }
        let savedCalendarLabel = String(decoding: try JSONEncoder().encode(labels[0]), as: UTF8.self)
        #expect(!savedCalendarLabel.contains("Add events"), "no words are saved, only the label and its values")
        #expect(labels[0].shownText == "Add events to your “Home” calendar")
        #expect(labels[3].shownText == "Run “git status”: exactly these words")
        #expect(ElfEffectAlwaysAllowLabel.useConnectorTool(toolName: "a\u{200D}b", serverName: "Linear").shownText.contains("a⟨U+200D⟩b"))

        let labelSavedAsText = try JSONDecoder().decode(ElfEffectAlwaysAllowLabel.self, from: Data(#""Añadir eventos a tu calendario “Casa”""#.utf8))
        #expect(labelSavedAsText == .written("Añadir eventos a tu calendario “Casa”"))
        #expect(labelSavedAsText.shownText == "Añadir eventos a tu calendario “Casa”")
    }
}
