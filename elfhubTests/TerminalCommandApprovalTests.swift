//
//  TerminalCommandApprovalTests.swift
//  elfhubTests
//
//  A2's terminal lines: a Return the screen agent presses in a terminal
//  waits for the approval card showing the exact line (in every mode), an
//  unreadable line is the user's step, a line changed by the moment of
//  pressing doesn't run, "Always allow" covers that exact text only, a
//  spoken yes must say "run", and hidden characters show as code points.
//  Nothing here posts a real event: Return goes to a recording poster.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

/// Hands out readings one after another (the last one repeats).
@MainActor
final class ScriptedTerminalCommandLineReader: TerminalCommandLineReading {
    private var readings: [TerminalLineReading]
    private(set) var readCount = 0

    init(_ readings: [TerminalLineReading]) {
        self.readings = readings
    }

    func readLineReturnWouldRun() async -> TerminalLineReading {
        readCount += 1
        if readings.count > 1 { return readings.removeFirst() }
        return readings.first ?? .notATerminal
    }
}

/// Hands out one Save dialog destination for every step.
@MainActor
final class FixedSaveDialogDestinationReader: SaveDialogDestinationReading {
    var destination: SaveDialogDestination?
    private(set) var readCount = 0

    init(_ destination: SaveDialogDestination?) {
        self.destination = destination
    }

    func destination(forStep resolvedAction: ResolvedScreenAction) async -> SaveDialogDestination? {
        readCount += 1
        return destination
    }
}

@MainActor
struct TerminalCommandApprovalTests {

    static func line(_ text: String, bundleIdentifier: String = "com.apple.Terminal", applicationName: String = "Terminal") -> TerminalCommandLine {
        TerminalCommandLine(commandLineText: text, applicationName: applicationName, applicationBundleIdentifier: bundleIdentifier, workingFolderPath: "/Users/someone/project")
    }

    /// A coordinator acting in "allow everything" mode (the card must still
    /// come), its Return going to a recorder, with the given readers and asker.
    private func coordinator(
        terminalReadings: [TerminalLineReading],
        saveDialogDestination: SaveDialogDestination? = nil,
        cardAnswer: ElfEffectScreenStepAnswer,
        askedEffects: RecordedScreenStepEffects,
        postedKeyCombos: RecordedKeyCombos
    ) -> ScreenActionCoordinator {
        let screenActionCoordinator = ScreenActionCoordinator.withThrowawayPreferences()
        screenActionCoordinator.setActionModeEnabled(true)
        screenActionCoordinator.hasAccessibilityPermission = { true }
        screenActionCoordinator.setExecutionMode(.allowEverythingWithoutAsking)
        screenActionCoordinator.ownWindowHasKeyboardFocus = { false }
        screenActionCoordinator.waitUntilNoModifierKeyIsHeld = { true }
        screenActionCoordinator.isSecureEventInputActive = { false }
        screenActionCoordinator.terminalCommandLineReader = ScriptedTerminalCommandLineReader(terminalReadings)
        screenActionCoordinator.saveDialogDestinationReader = FixedSaveDialogDestinationReader(saveDialogDestination)
        screenActionCoordinator.postKeyCombo = { comboString in
            postedKeyCombos.combos.append(comboString)
            return true
        }
        screenActionCoordinator.askOnTheApprovalCardBeforeAStep = { screenStepEffect, _ in
            askedEffects.effects.append(screenStepEffect)
            return cardAnswer
        }
        return screenActionCoordinator
    }

    private func pressReturn(
        _ screenActionCoordinator: ScreenActionCoordinator,
        combo: String = "return"
    ) async -> ComputerUseStepPerformance {
        let turnToken = screenActionCoordinator.beginTurn()
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        return await screenActionCoordinator.performActionInComputerUseRun(
            .key(comboString: combo),
            screenCapture: FakeComputerUseScreen.capture(imageData: Data()),
            userUtterance: "run the tests in the terminal",
            turnToken: turnToken,
            runApproval: ComputerUseRunApproval(),
            stepDescription: "press \(combo)"
        )
    }

    // MARK: - Return waits for the card

    @Test func returnInEachTerminalWaitsForTheCardEvenWhenEverythingIsAllowed() async {
        let terminals = TerminalApplications.terminalBundleIdentifiers.sorted()
        #expect(terminals.count >= 10)
        for terminalBundleIdentifier in terminals {
            let reading = TerminalCommandRules.reading(
                applicationBundleIdentifier: terminalBundleIdentifier,
                applicationName: "A terminal",
                focusedElement: TerminalFocusedElement(role: "AXTextArea", value: "~ % make test", caretLocationInUTF16: 13)
            )
            guard case let .line(readLine) = reading else {
                Issue.record("\(terminalBundleIdentifier) wasn't read as a terminal")
                continue
            }
            #expect(readLine.commandLineText == "~ % make test")
            let askedEffects = RecordedScreenStepEffects()
            let postedKeyCombos = RecordedKeyCombos()
            let screenActionCoordinator = coordinator(
                terminalReadings: [reading],
                cardAnswer: .notAllowed,
                askedEffects: askedEffects,
                postedKeyCombos: postedKeyCombos
            )
            let performance = await pressReturn(screenActionCoordinator)
            #expect(askedEffects.effects == [.terminalCommand(readLine)], "\(terminalBundleIdentifier) asked on the card")
            #expect(performance.outcome == .declinedByUser)
            #expect(postedKeyCombos.combos.isEmpty, "nothing pressed in \(terminalBundleIdentifier)")
        }
    }

    @Test func everyReturnComboAndControlMOrJAsks() async {
        for combo in ["return", "enter", "cmd+return", "shift+enter", "keypad_enter", "ctrl+m", "ctrl+j"] {
            #expect(TerminalCommandRules.pressesReturn(.key(comboString: combo)), "\(combo)")
            let askedEffects = RecordedScreenStepEffects()
            let postedKeyCombos = RecordedKeyCombos()
            let screenActionCoordinator = coordinator(
                terminalReadings: [.line(Self.line("ls"))],
                cardAnswer: .notAllowed,
                askedEffects: askedEffects,
                postedKeyCombos: postedKeyCombos
            )
            _ = await pressReturn(screenActionCoordinator, combo: combo)
            #expect(askedEffects.effects.count == 1, "\(combo) asked")
            #expect(postedKeyCombos.combos.isEmpty)
        }
        #expect(!TerminalCommandRules.pressesReturn(.key(comboString: "ctrl+c")))
        #expect(!TerminalCommandRules.pressesReturn(.key(comboString: "m")))
        #expect(!TerminalCommandRules.pressesReturn(.key(comboString: "tab")))
    }

    @Test func anEditorAsksOnlyWhenItsTerminalPanelHasTheFocus() {
        let terminalPanel = TerminalFocusedElement(role: "AXTextArea", labels: ["Terminal 1, zsh"], value: "$ npm run build", caretLocationInUTF16: 15)
        let codeEditor = TerminalFocusedElement(role: "AXTextArea", labels: ["Editor content"], value: "let x = 1", caretLocationInUTF16: 9)
        for editorBundleIdentifier in ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92"] {
            let panelReading = TerminalCommandRules.reading(applicationBundleIdentifier: editorBundleIdentifier, applicationName: "Editor", focusedElement: terminalPanel)
            #expect(panelReading == .line(TerminalCommandLine(
                commandLineText: "$ npm run build", applicationName: "Editor", applicationBundleIdentifier: editorBundleIdentifier, workingFolderPath: nil
            )))
            #expect(TerminalCommandRules.reading(applicationBundleIdentifier: editorBundleIdentifier, applicationName: "Editor", focusedElement: codeEditor) == .notATerminal)
        }
        #expect(TerminalCommandRules.reading(applicationBundleIdentifier: "com.apple.Notes", applicationName: "Notes", focusedElement: terminalPanel) == .notATerminal)
    }

    @Test func returnOutsideATerminalDoesntAsk() async {
        let askedEffects = RecordedScreenStepEffects()
        let postedKeyCombos = RecordedKeyCombos()
        let screenActionCoordinator = coordinator(
            terminalReadings: [.notATerminal],
            cardAnswer: .notAllowed,
            askedEffects: askedEffects,
            postedKeyCombos: postedKeyCombos
        )
        _ = await pressReturn(screenActionCoordinator)
        #expect(askedEffects.effects.isEmpty)
    }

    // MARK: - Unreadable lines

    @Test func anUnreadableLineIsTheUsersStepAndNothingIsPressed() async {
        let askedEffects = RecordedScreenStepEffects()
        let postedKeyCombos = RecordedKeyCombos()
        let screenActionCoordinator = coordinator(
            terminalReadings: [.unreadable(applicationName: "kitty")],
            cardAnswer: .allowed(approvalProvenance: .userClickedConfirm),
            askedEffects: askedEffects,
            postedKeyCombos: postedKeyCombos
        )
        let performance = await pressReturn(screenActionCoordinator)
        #expect(performance.outcome == .handedToUser(reason: TerminalCommandRules.unreadableLineReason))
        #expect(TerminalCommandRules.unreadableLineReason == "I can't read the command — your step")
        #expect(askedEffects.effects.isEmpty)
        #expect(postedKeyCombos.combos.isEmpty)
    }

    @Test func aLineThatCantBeToldForSureIsUnreadable() {
        func reading(_ value: String?, caret: Int?) -> TerminalLineReading {
            TerminalCommandRules.reading(
                applicationBundleIdentifier: "net.kovidgoyal.kitty",
                applicationName: "kitty",
                focusedElement: TerminalFocusedElement(role: "AXTextArea", value: value, caretLocationInUTF16: caret)
            )
        }
        #expect(reading(nil, caret: 0) == .unreadable(applicationName: "kitty"))
        #expect(reading("$ ls", caret: nil) == .unreadable(applicationName: "kitty"))
        // Text after the caret's line: a full-screen program, or the caret isn't at the prompt.
        #expect(reading("$ ls\nmore output", caret: 4) == .unreadable(applicationName: "kitty"))
        // Continued from the line before.
        #expect(reading("$ echo one \\\n> two", caret: 18) == .unreadable(applicationName: "kitty"))
        #expect(reading("$ ls", caret: 99) == .unreadable(applicationName: "kitty"))
        #expect(TerminalCommandRules.reading(applicationBundleIdentifier: "com.apple.Terminal", applicationName: "Terminal", focusedElement: nil)
            == .unreadable(applicationName: "Terminal"))
        // Scrollback above and blank rows below are fine.
        #expect(reading("old output\n$ git status\n\n  ", caret: 23) == .line(TerminalCommandLine(
            commandLineText: "$ git status", applicationName: "kitty", applicationBundleIdentifier: "net.kovidgoyal.kitty", workingFolderPath: nil
        )))
    }

    // MARK: - The moment of pressing

    @Test func aLineChangedByTheMomentOfPressingDoesntRun() async {
        let askedEffects = RecordedScreenStepEffects()
        let postedKeyCombos = RecordedKeyCombos()
        let screenActionCoordinator = coordinator(
            terminalReadings: [.line(Self.line("$ ls")), .line(Self.line("$ ls; rm -rf ~"))],
            cardAnswer: .allowed(approvalProvenance: .userClickedConfirm),
            askedEffects: askedEffects,
            postedKeyCombos: postedKeyCombos
        )
        let performance = await pressReturn(screenActionCoordinator)
        #expect(askedEffects.effects == [.terminalCommand(Self.line("$ ls"))])
        #expect(performance.outcome == .notPerformed(reason: TerminalCommandRules.changedLineReason))
        #expect(postedKeyCombos.combos.isEmpty)
    }

    @Test func theAllowedLineStillThereIsPressedOnce() async {
        let askedEffects = RecordedScreenStepEffects()
        let postedKeyCombos = RecordedKeyCombos()
        let screenActionCoordinator = coordinator(
            terminalReadings: [.line(Self.line("$ ls"))],
            cardAnswer: .allowed(approvalProvenance: .userClickedConfirm),
            askedEffects: askedEffects,
            postedKeyCombos: postedKeyCombos
        )
        let performance = await pressReturn(screenActionCoordinator)
        #expect(performance.outcome == .performed)
        #expect(performance.askedForApproval)
        #expect(postedKeyCombos.combos == ["return"])
    }

    @Test func aTimedOutOrStoppedCardPressesNothing() async {
        for cardAnswer in [ElfEffectScreenStepAnswer.timedOut, .stopped, .refused(reason: "no card here")] {
            let postedKeyCombos = RecordedKeyCombos()
            let screenActionCoordinator = coordinator(
                terminalReadings: [.line(Self.line("$ ls"))],
                cardAnswer: cardAnswer,
                askedEffects: RecordedScreenStepEffects(),
                postedKeyCombos: postedKeyCombos
            )
            let performance = await pressReturn(screenActionCoordinator)
            #expect(postedKeyCombos.combos.isEmpty)
            #expect(performance.outcome != .performed)
        }
    }

    @Test func aLineBreakTypedOrPastedIntoATerminalWouldRunItAndIsCaught() {
        #expect(TerminalCommandRules.typesALineBreak(.type(text: "ls\n")))
        #expect(TerminalCommandRules.typesALineBreak(.type(text: "ls\r")))
        #expect(!TerminalCommandRules.typesALineBreak(.type(text: "ls -la")))
        #expect(TerminalCommandRules.containsALineBreak("one\u{2028}two"))
    }

    // MARK: - The card

    @Test func hiddenCharactersInTheLineAreShownAsCodePoints() throws {
        let fixture = try EffectApprovalFixture()
        defer { fixture.cleanUp() }
        fixture.gate.registerScreenStepKind(TerminalCommandEffect.self)
        let hiddenLine = Self.line("$ echo safe\u{202E}fr- mr\u{200B}\tx")
        let request = try ScreenStepEffect.terminalCommand(hiddenLine).approvalRequest(context: fixture.foregroundContext())
        #expect(request.exactPayload.contains("⟨U+202E⟩"))
        #expect(request.exactPayload.contains("⟨U+200B⟩"))
        #expect(request.exactPayload.contains("⟨U+0009⟩"))
        #expect(!request.exactPayload.contains("\u{202E}"))
        #expect(request.exactPayload.contains("In Terminal, in the folder /Users/someone/project"))
        #expect(request.plainWords == "Run a command in a terminal")
        // Shown, not refused: the line is already on the screen.
        #expect(fixture.gate.refusal(for: request) == nil)
    }

    @Test func alwaysAllowCoversTheExactTextOnly() throws {
        let fixture = try EffectApprovalFixture()
        defer { fixture.cleanUp() }
        fixture.gate.registerScreenStepKind(TerminalCommandEffect.self)
        let allowedLine = Self.line("$ git status")
        let offer = try #require(TerminalCommandEffect.alwaysAllowOffer(for: allowedLine))
        try ElfEffectAlwaysAllowStore(home: fixture.juniper.home).allow(kind: TerminalCommandEffect.kind, offer: try ElfEffectAlwaysAllowOffer(proposal: offer))
        func isAlwaysAllowed(_ text: String) throws -> Bool {
            fixture.gate.isAlwaysAllowed(try ElfEffectStructuredPayload(encoding: Self.line(text), kind: TerminalCommandEffect.kind), home: fixture.juniper.home)
        }
        #expect(try isAlwaysAllowed("$ git status"))
        #expect(try !isAlwaysAllowed("$ git status && rm -rf ~"))
        #expect(try !isAlwaysAllowed("$ git statu"))
        #expect(try !isAlwaysAllowed("$ git status "))
        #expect(try !isAlwaysAllowed("$ GIT STATUS"))
        #expect(offer.label == "Run exactly “$ git status” in a terminal")
    }

    @Test func anAlwaysAllowedLineRunsWithoutACardOnlyInACleanTurn() async throws {
        let fixture = try EffectApprovalFixture()
        defer { fixture.cleanUp() }
        fixture.gate.registerScreenStepKind(TerminalCommandEffect.self)
        let allowedLine = Self.line("$ git status")
        let offer = try #require(TerminalCommandEffect.alwaysAllowOffer(for: allowedLine))
        try ElfEffectAlwaysAllowStore(home: fixture.juniper.home).allow(kind: TerminalCommandEffect.kind, offer: try ElfEffectAlwaysAllowOffer(proposal: offer))
        let cleanRequest = try ScreenStepEffect.terminalCommand(allowedLine).approvalRequest(context: fixture.foregroundContext())
        let cleanAnswer = await fixture.gate.askBeforeAScreenStep(cleanRequest, home: fixture.juniper.home, timeoutSeconds: 5)
        #expect(cleanAnswer == .allowed(approvalProvenance: .alwaysAllowedByUser))
        #expect(fixture.gate.waitingCards.isEmpty)
        // After reading the screen's text, the card comes back (review focus 1).
        let steeredRequest = try ScreenStepEffect.terminalCommand(allowedLine).approvalRequest(context: fixture.foregroundContext(influencedBy: [.screen]))
        let steeredAsk = Task { @MainActor in
            await fixture.gate.askBeforeAScreenStep(steeredRequest, home: fixture.juniper.home, timeoutSeconds: 5)
        }
        let card = try await fixture.waitForWaitingCard()
        #expect(!card.offersAlwaysAllow)
        fixture.gate.answer(requestIdentifier: card.id, with: .dontAllow, source: .click)
        #expect(await steeredAsk.value == .notAllowed)
    }

    @Test func aSpokenYesMustNameRun() async throws {
        let fixture = try EffectApprovalFixture()
        defer { fixture.cleanUp() }
        fixture.gate.registerScreenStepKind(TerminalCommandEffect.self)
        let request = try ScreenStepEffect.terminalCommand(Self.line("$ make deploy")).approvalRequest(context: fixture.foregroundContext())
        let ask = Task { @MainActor in
            await fixture.gate.askBeforeAScreenStep(request, home: fixture.juniper.home, timeoutSeconds: 5)
        }
        let card = try await fixture.waitForWaitingCard()
        #expect(fixture.gate.answerBySpokenWords("yes") == .needsItsVerb("run"))
        #expect(fixture.gate.answerBySpokenWords("sure, go ahead") == .needsItsVerb("run"))
        #expect(fixture.gate.answerBySpokenWords("what's the weather") == .notAnAnswer)
        #expect(fixture.gate.waitingCards.map(\.id) == [card.id], "still waiting")
        #expect(fixture.gate.answerBySpokenWords("yes, run it") == .answered)
        #expect(await ask.value == .allowed(approvalProvenance: .userSaidYes))
        // A card of a kind with no verb is never answered by voice.
        #expect(fixture.gate.answerBySpokenWords("yes, run it") == .notAnAnswer)
    }

    @Test func aSpokenYesIsNeverAlwaysAllowAndASpokenNoDeclines() async throws {
        let fixture = try EffectApprovalFixture()
        defer { fixture.cleanUp() }
        fixture.gate.registerScreenStepKind(TerminalCommandEffect.self)
        let request = try ScreenStepEffect.terminalCommand(Self.line("$ ls")).approvalRequest(context: fixture.foregroundContext())
        let ask = Task { @MainActor in
            await fixture.gate.askBeforeAScreenStep(request, home: fixture.juniper.home, timeoutSeconds: 5)
        }
        _ = try await fixture.waitForWaitingCard()
        #expect(fixture.gate.answerBySpokenWords("no, don't run it") == .answered)
        #expect(await ask.value == .notAllowed)
        #expect(!fixture.gate.isAlwaysAllowed(try ElfEffectStructuredPayload(encoding: Self.line("$ ls"), kind: TerminalCommandEffect.kind), home: fixture.juniper.home))
    }

    @Test func aCardNobodyAnswersTimesOut() async throws {
        let fixture = try EffectApprovalFixture()
        defer { fixture.cleanUp() }
        fixture.gate.registerScreenStepKind(TerminalCommandEffect.self)
        let request = try ScreenStepEffect.terminalCommand(Self.line("$ ls")).approvalRequest(context: fixture.foregroundContext())
        let answer = await fixture.gate.askBeforeAScreenStep(request, home: fixture.juniper.home, timeoutSeconds: 0.05)
        #expect(answer == .timedOut)
        #expect(fixture.gate.waitingCards.isEmpty)
    }
}

/// What the coordinator asked the approval card about.
@MainActor
final class RecordedScreenStepEffects {
    var effects: [ScreenStepEffect] = []
}

/// What the coordinator would have pressed.
@MainActor
final class RecordedKeyCombos {
    var combos: [String] = []
}
