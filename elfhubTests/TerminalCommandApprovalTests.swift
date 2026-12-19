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
        combo: String = "return",
        runApplication: ComputerUseRunApplication? = nil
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
            stepDescription: "press \(combo)",
            runApplication: runApplication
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

    /// An editor's terminal panel (VS Code, Cursor) draws its text itself, so what Accessibility reports there can't be
    /// trusted as the line Return runs: with the panel focused, it's the user's step; Return in the code editor isn't asked about.
    @Test func anEditorsTerminalPanelIsTheUsersStepAndItsCodeEditorIsNotATerminal() {
        let terminalPanel = TerminalFocusedElement(role: "AXTextArea", labels: ["Terminal 1, zsh"], value: "$ npm run build", caretLocationInUTF16: 15)
        let codeEditor = TerminalFocusedElement(role: "AXTextArea", labels: ["Editor content"], value: "let x = 1", caretLocationInUTF16: 9)
        for editorBundleIdentifier in ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92"] {
            let panelReading = TerminalCommandRules.reading(applicationBundleIdentifier: editorBundleIdentifier, applicationName: "Editor", focusedElement: terminalPanel)
            #expect(panelReading == .unreadable(applicationName: "Editor"))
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
        // An empty caret line: nothing to show for what Return would do.
        #expect(reading("old output\n", caret: 11) == .unreadable(applicationName: "kitty"))
        #expect(reading("old output\n   ", caret: 14) == .unreadable(applicationName: "kitty"))
        // A shell's grey suggestion after the caret would run too.
        #expect(reading("$ git st" + "atus --short", caret: 8) == .unreadable(applicationName: "kitty"))
        // Scrollback above and blank rows below are fine.
        #expect(reading("old output\n$ git status\n\n  ", caret: 23) == .line(TerminalCommandLine(
            commandLineText: "$ git status", applicationName: "kitty", applicationBundleIdentifier: "net.kovidgoyal.kitty", workingFolderPath: nil
        )))
    }

    /// Under ssh or tmux the window's folder is this Mac's, not the one the line runs in: no folder is shown.
    @Test func noWorkingFolderIsShownUnderSSHOrTmux() {
        func reading(windowTitle: String) -> TerminalLineReading {
            TerminalCommandRules.reading(
                applicationBundleIdentifier: "com.apple.Terminal",
                applicationName: "Terminal",
                focusedElement: TerminalFocusedElement(
                    role: "AXTextArea", value: "$ rm -rf build", caretLocationInUTF16: 14, windowFolderPath: "/Users/someone/project", windowTitle: windowTitle
                )
            )
        }
        func shownFolder(_ terminalLineReading: TerminalLineReading) -> String? {
            guard case let .line(terminalCommandLine) = terminalLineReading else { return "unreadable" }
            return terminalCommandLine.workingFolderPath
        }
        #expect(shownFolder(reading(windowTitle: "someone — ssh deploy@box — 80×24")) == nil)
        #expect(shownFolder(reading(windowTitle: "tmux: 0:zsh")) == nil)
        #expect(shownFolder(reading(windowTitle: "SSH")) == nil)
        #expect(shownFolder(reading(windowTitle: "project — -zsh — 80×24")) == "/Users/someone/project")
        #expect(shownFolder(reading(windowTitle: "sshfs-notes — -zsh")) == "/Users/someone/project")
    }

    /// A command written over several lines runs only at its last Return, so its caret line alone isn't what runs:
    /// a continuation prompt on the caret line or the one above, an open quote or a heredoc make it unreadable.
    @Test func aCommandOverSeveralLinesIsUnreadable() {
        func reading(_ value: String) -> TerminalLineReading {
            TerminalCommandRules.reading(
                applicationBundleIdentifier: "com.apple.Terminal",
                applicationName: "Terminal",
                focusedElement: TerminalFocusedElement(role: "AXTextArea", value: value, caretLocationInUTF16: value.utf16.count)
            )
        }
        let unreadable = TerminalLineReading.unreadable(applicationName: "Terminal")
        for continuedValue in [
            "$ echo \"one\ndquote> two\"",
            "$ echo 'one\nquote> two'",
            "$ cat <<EOF\nheredoc> rm -rf ~",
            "$ echo $(date\ncmdsubst> )",
            "bash-5.2$ for x in a b\n> do echo $x",
            "$ if true\nthen> ",
            "$ ls |\npipe> wc -l",
            "$ echo \"still open",
            "$ echo 'still open",
            "$ cat <<EOF",
            "$ cat << 'END'",
        ] {
            #expect(reading(continuedValue) == unreadable, "\(continuedValue)")
        }
        // The line before a continuation prompt is its own command's start.
        #expect(reading("dquote> two\"\n$ ls") == unreadable)
        // Closed quotes, a here-string and a plain prompt line read as they are.
        for readableValue in ["$ echo \"one two\"", "$ echo 'one'", "$ cat <<< word", "~ % git commit -m \"fix: \\\"quoted\\\" words\""] {
            guard case .line = reading(readableValue) else {
                Issue.record("\(readableValue) should read as a line")
                continue
            }
        }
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

    // MARK: - After the card

    /// The user took time on the card: secure keyboard entry came on (a password prompt) by then, so Return is theirs.
    @Test func secureKeyboardEntryOnAfterTheCardMakesReturnTheUsersStep() async {
        let postedKeyCombos = RecordedKeyCombos()
        let askedEffects = RecordedScreenStepEffects()
        let screenActionCoordinator = coordinator(
            terminalReadings: [.line(Self.line("$ sudo make install"))],
            cardAnswer: .allowed(approvalProvenance: .userClickedConfirm),
            askedEffects: askedEffects,
            postedKeyCombos: postedKeyCombos
        )
        screenActionCoordinator.askOnTheApprovalCardBeforeAStep = { screenStepEffect, _ in
            askedEffects.effects.append(screenStepEffect)
            screenActionCoordinator.isSecureEventInputActive = { true }
            return .allowed(approvalProvenance: .userClickedConfirm)
        }
        let performance = await pressReturn(screenActionCoordinator)
        guard case .handedToUser = performance.outcome else {
            Issue.record("expected the user's step, got \(performance.outcome)")
            return
        }
        #expect(askedEffects.effects.count == 1)
        #expect(postedKeyCombos.combos.isEmpty)
    }

    /// Answering the card can leave elfhub in front: the run's terminal is brought back before Return goes, and when
    /// it can't be, nothing is pressed.
    @Test func theRunsTerminalIsBroughtBackToTheFrontBeforeReturn() async {
        let terminal = ComputerUseRunApplication(processIdentifier: 4242, bundleIdentifier: "com.apple.Terminal", name: "Terminal")
        let elfhubItself = ComputerUseRunApplication(processIdentifier: 1, bundleIdentifier: "com.elfhub.os", name: "elfhub")
        for terminalComesForward in [true, false] {
            let postedKeyCombos = RecordedKeyCombos()
            let screenActionCoordinator = coordinator(
                terminalReadings: [.line(Self.line("$ ls"))],
                cardAnswer: .allowed(approvalProvenance: .userClickedConfirm),
                askedEffects: RecordedScreenStepEffects(),
                postedKeyCombos: postedKeyCombos
            )
            var applicationInFront = terminal
            var broughtForward: [ComputerUseRunApplication] = []
            screenActionCoordinator.frontmostRunApplication = { applicationInFront }
            screenActionCoordinator.bringApplicationToFront = { application in
                broughtForward.append(application)
                if terminalComesForward { applicationInFront = application }
                return terminalComesForward
            }
            screenActionCoordinator.askOnTheApprovalCardBeforeAStep = { _, _ in
                // The click on the card put elfhub in front.
                applicationInFront = elfhubItself
                return .allowed(approvalProvenance: .userClickedConfirm)
            }
            let performance = await pressReturn(screenActionCoordinator, runApplication: terminal)
            #expect(broughtForward == [terminal])
            if terminalComesForward {
                #expect(performance.outcome == .performed)
                #expect(postedKeyCombos.combos == ["return"])
            } else {
                #expect(performance.outcome == .notPerformed(reason: ScreenActionCoordinator.runApplicationNotInFrontReason(terminal)))
                #expect(postedKeyCombos.combos.isEmpty)
            }
        }
    }

    /// A background task that handed work to the screen agent reaches a terminal line: the screen hands the card the
    /// task's own tool context (as `ScreenAgent.run` does), and the card waits in the foreground — a screen step's card
    /// never parks the task — and Return goes once the user allows it.
    @Test func aBackgroundTasksScreenWorkAsksOnTheTerminalCardWithoutParking() async throws {
        let fixture = try EffectApprovalFixture()
        defer { fixture.cleanUp() }
        fixture.gate.registerScreenStepKind(TerminalCommandEffect.self)
        let postedKeyCombos = RecordedKeyCombos()
        let screenActionCoordinator = coordinator(
            terminalReadings: [.line(Self.line("$ make test"))],
            cardAnswer: .notAllowed,
            askedEffects: RecordedScreenStepEffects(),
            postedKeyCombos: postedKeyCombos
        )
        // Wired as CompanionManager wires it: the card in the run's Elf's name, on the real gate.
        screenActionCoordinator.askOnTheApprovalCardBeforeAStep = { screenStepEffect, toolContext in
            guard let toolContext else { return .refused(reason: TerminalCommandRules.noApprovalCardReason) }
            guard let request = try? screenStepEffect.approvalRequest(context: toolContext) else { return .refused(reason: "no request") }
            return await fixture.gate.askBeforeAScreenStep(request, home: toolContext.elf.home, timeoutSeconds: 600)
        }
        let backgroundTaskContext = fixture.backgroundContext()
        let liveScreen = ComputerUseLiveScreen(
            screenActionCoordinator: screenActionCoordinator,
            visionProfile: .claudeStandardResolution,
            displayID: 1,
            userUtterance: "run the tests in the terminal",
            turnToken: screenActionCoordinator.beginTurn(),
            runApproval: ComputerUseRunApproval(asksBeforeFirstStep: true),
            capturer: ComputerUseScreenCapturer(
                captureDisplay: { displayID, _, _ in FakeComputerUseScreen.capture(imageData: Data([1]), displayID: displayID) },
                captureComparisonFrame: { _ in Data([1]) },
                captureZoomedRegion: { _, _ in Data([1]) },
                snapshotOfFrontmostWindow: { nil },
                sleepWhileSettling: { _ in }
            )
        )
        liveScreen.useForApprovalCards(backgroundTaskContext)
        let runIdentifier = screenActionCoordinator.beginComputerUseRun(watchesForTakeoverFromStart: true)
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: true) }
        let pressingReturn = Task { @MainActor in
            await liveScreen.perform(.key(comboString: "return"), on: FakeComputerUseScreen.capture(imageData: Data()), stepDescription: "press return")
        }
        let card = try await fixture.waitForWaitingCard()
        #expect(card.request.kind == TerminalCommandEffect.kind)
        #expect(card.waitingTaskIdentifier == nil, "a foreground card, not a parked one")
        #expect(backgroundTaskContext.parkedEffectApproval == nil)
        #expect(card.request.exactPayload.contains("$ make test"))
        #expect(postedKeyCombos.combos.isEmpty, "nothing pressed while the card waits")
        fixture.gate.answer(requestIdentifier: card.id, with: .allowOnce, source: .click)
        let performance = await pressingReturn.value
        #expect(performance.outcome == .performed)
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

    /// ⌃O (operate-and-get-next in bash, accept-line-and-down-history in zsh) runs the line like Return, as ⌃M and ⌃J do.
    @Test func controlOAsksLikeReturn() {
        #expect(TerminalCommandRules.pressesReturn(.key(comboString: "ctrl+o")))
        #expect(TerminalCommandRules.pressesReturn(.key(comboString: "ctrl+shift+o")))
        #expect(!TerminalCommandRules.pressesReturn(.key(comboString: "cmd+o")))
        #expect(!TerminalCommandRules.pressesReturn(.key(comboString: "o")))
    }

    /// Any C0 control character typed into a terminal is a key the shell acts on (⌃C, ⌃O, a tab's completion…), so
    /// typing one there is refused, as a line break is.
    @Test func typingAControlCharacterIntoATerminalIsRefused() async {
        #expect(TerminalCommandRules.typesAControlCharacter(.type(text: "ls\u{0F}")))
        #expect(TerminalCommandRules.typesAControlCharacter(.type(text: "git sta\t")))
        #expect(TerminalCommandRules.typesAControlCharacter(.type(text: "\u{03}")))
        #expect(TerminalCommandRules.typesAControlCharacter(.type(text: "ls\n")))
        #expect(!TerminalCommandRules.typesAControlCharacter(.type(text: "ls -la ~/Documents")))
        let screenActionCoordinator = coordinator(
            terminalReadings: [.line(Self.line("$ "))],
            cardAnswer: .notAllowed,
            askedEffects: RecordedScreenStepEffects(),
            postedKeyCombos: RecordedKeyCombos()
        )
        let refusal = await screenActionCoordinator.refusalOfWhatTheStepWouldRunOrSave(Self.resolved(.type(text: "make\u{0F}")))
        #expect(refusal?.reason == TerminalCommandRules.controlCharacterReason)
        // Outside a terminal it's typed as usual.
        let outsideCoordinator = coordinator(
            terminalReadings: [.notATerminal],
            cardAnswer: .notAllowed,
            askedEffects: RecordedScreenStepEffects(),
            postedKeyCombos: RecordedKeyCombos()
        )
        #expect(await outsideCoordinator.refusalOfWhatTheStepWouldRunOrSave(Self.resolved(.type(text: "a\tb"))) == nil)
    }

    /// Every way a paste reaches a terminal (the keys, the Edit menu, a context menu's Paste clicked, a right-click
    /// that pastes) is judged like typing a line break: refused, whatever the clipboard holds.
    @Test func everyKindOfPasteIntoATerminalIsRefused() async {
        let screenActionCoordinator = coordinator(
            terminalReadings: [.line(Self.line("$ "))],
            cardAnswer: .notAllowed,
            askedEffects: RecordedScreenStepEffects(),
            postedKeyCombos: RecordedKeyCombos()
        )
        screenActionCoordinator.clipboardTextForPaste = { "ls" }
        let pasteMenuItem = AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: CGRect(x: 10, y: 10, width: 80, height: 20), role: "AXMenuItem", subrole: nil,
            title: "Paste", isSecureTextField: false, isDefaultButton: false, owningApplicationBundleIdentifier: "com.apple.Terminal"
        )
        let terminalTextArea = AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: CGRect(x: 0, y: 0, width: 800, height: 600), role: "AXTextArea", subrole: nil,
            title: nil, isSecureTextField: false, isDefaultButton: false, owningApplicationBundleIdentifier: "com.apple.Terminal"
        )
        let pasteSteps: [ResolvedScreenAction] = [
            Self.resolved(.key(comboString: "cmd+v")),
            Self.resolved(.chooseMenuItem(path: ["Edit", "Paste"])),
            Self.resolved(.click(screenshotPixel: CGPoint(x: 20, y: 20), label: "Paste", screenNumber: nil), targetElementFacts: pasteMenuItem),
            Self.resolved(.rightClick(screenshotPixel: CGPoint(x: 200, y: 200), label: nil, screenNumber: nil), targetElementFacts: terminalTextArea),
        ]
        for pasteStep in pasteSteps {
            let refusal = await screenActionCoordinator.refusalOfWhatTheStepWouldRunOrSave(pasteStep)
            #expect(refusal?.reason == TerminalCommandRules.pasteReason, "\(pasteStep.action)")
        }
        // A plain click in the terminal isn't a paste.
        #expect(await screenActionCoordinator.refusalOfWhatTheStepWouldRunOrSave(Self.resolved(
            .click(screenshotPixel: CGPoint(x: 200, y: 200), label: nil, screenNumber: nil), targetElementFacts: terminalTextArea
        )) == nil)
    }

    static func resolved(_ action: CompanionScreenAction, targetElementFacts: AccessibilityElementFacts? = nil) -> ResolvedScreenAction {
        ResolvedScreenAction(
            action: action,
            coreGraphicsTargetPoint: nil,
            appKitTargetPoint: nil,
            displayFrame: nil,
            targetElementFacts: targetElementFacts,
            frontmostApplicationBundleIdentifier: "com.apple.Terminal",
            consentDecision: .proceedWithPreview,
            consequentialEffect: nil
        )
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

    /// A screen step has always seen the screen, so Always allow could never apply to a terminal line: it isn't offered,
    /// and even a pattern stored for the kind covers nothing.
    @Test func aTerminalLineIsNeverOfferedAlwaysAllowAndNoStoredPatternSkipsItsCard() async throws {
        let fixture = try EffectApprovalFixture()
        defer { fixture.cleanUp() }
        fixture.gate.registerScreenStepKind(TerminalCommandEffect.self)
        let line = Self.line("$ git status")
        #expect(TerminalCommandEffect.alwaysAllowOffer(for: line) == nil)
        let request = try ScreenStepEffect.terminalCommand(line).approvalRequest(context: fixture.foregroundContext())
        #expect(request.alwaysAllowOffer == nil)
        // A pattern written for the exact line (by an older build, say) doesn't cover it.
        let storedProposal = ElfEffectAlwaysAllowProposal(
            pattern: TerminalCommandEffect.AlwaysAllowPattern(exactCommandLineText: "$ git status"), label: "Run exactly “$ git status” in a terminal"
        )
        try ElfEffectAlwaysAllowStore(home: fixture.juniper.home).allow(kind: TerminalCommandEffect.kind, offer: try ElfEffectAlwaysAllowOffer(proposal: storedProposal))
        #expect(!fixture.gate.isAlwaysAllowed(try ElfEffectStructuredPayload(encoding: line, kind: TerminalCommandEffect.kind), home: fixture.juniper.home))
        let ask = Task { @MainActor in
            await fixture.gate.askBeforeAScreenStep(request, home: fixture.juniper.home, timeoutSeconds: 60)
        }
        let card = try await fixture.waitForWaitingCard()
        #expect(!card.offersAlwaysAllow)
        fixture.gate.answer(requestIdentifier: card.id, with: .allowAlways, source: .click)
        #expect(await ask.value == .allowed(approvalProvenance: .userClickedConfirm))
    }

    @Test func aSpokenYesMustNameRun() async throws {
        let fixture = try EffectApprovalFixture()
        defer { fixture.cleanUp() }
        fixture.gate.registerScreenStepKind(TerminalCommandEffect.self)
        let request = try ScreenStepEffect.terminalCommand(Self.line("$ make deploy")).approvalRequest(context: fixture.foregroundContext())
        let ask = Task { @MainActor in
            await fixture.gate.askBeforeAScreenStep(request, home: fixture.juniper.home, timeoutSeconds: 60)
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

    /// "yes, run it" names the terminal card's verb, so it answers that card even when a newer card of another kind
    /// is up; that newer card, which no spoken words answer, keeps waiting.
    @Test func aSpokenYesNamingRunAnswersTheTerminalCardBehindANewerCard() async throws {
        let fixture = try EffectApprovalFixture()
        defer { fixture.cleanUp() }
        fixture.gate.registerScreenStepKind(TerminalCommandEffect.self)
        fixture.gate.registerScreenStepKind(ProtectedSaveEffect.self)
        let terminalRequest = try ScreenStepEffect.terminalCommand(Self.line("$ make deploy")).approvalRequest(context: fixture.foregroundContext())
        let terminalAsk = Task { @MainActor in
            await fixture.gate.askBeforeAScreenStep(terminalRequest, home: fixture.juniper.home, timeoutSeconds: 60)
        }
        let terminalCard = try await fixture.waitForWaitingCard()
        let destination = SaveDialogDestination(applicationName: "TextEdit", fileName: ".zshrc", folderPath: "/Users/someone", folderName: "someone")
        let saveRequest = try ScreenStepEffect.protectedSave(ProtectedSave.dialogSave(destination, protectedPlace: "a shell startup file"))
            .approvalRequest(context: fixture.foregroundContext())
        let saveAsk = Task { @MainActor in
            await fixture.gate.askBeforeAScreenStep(saveRequest, home: fixture.juniper.home, timeoutSeconds: 60)
        }
        for _ in 0..<12_000 where fixture.gate.waitingCards.count < 2 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let saveCard = try #require(fixture.gate.waitingCards.last)
        #expect(saveCard.id != terminalCard.id)
        #expect(fixture.gate.answerBySpokenWords("yes, run it") == .answered)
        #expect(await terminalAsk.value == .allowed(approvalProvenance: .userSaidYes))
        #expect(fixture.gate.waitingCards.map(\.id) == [saveCard.id], "the save's card still waits")
        #expect(fixture.gate.answerBySpokenWords("yes, save it") == .notAnAnswer)
        fixture.gate.answer(requestIdentifier: saveCard.id, with: .dontAllow, source: .click)
        #expect(await saveAsk.value == .notAllowed)
    }

    /// What the pill tells someone who spoke to a waiting terminal card: the words that answer it by voice.
    @Test func theVoiceHintForATerminalCardSaysYesRun() async throws {
        let fixture = try EffectApprovalFixture()
        defer { fixture.cleanUp() }
        fixture.gate.registerScreenStepKind(TerminalCommandEffect.self)
        #expect(fixture.gate.spokenAnswerHint == ElfEffectApprovalGate.spokenAnswerRefusalHint)
        let request = try ScreenStepEffect.terminalCommand(Self.line("$ ls")).approvalRequest(context: fixture.foregroundContext())
        let ask = Task { @MainActor in
            await fixture.gate.askBeforeAScreenStep(request, home: fixture.juniper.home, timeoutSeconds: 60)
        }
        let card = try await fixture.waitForWaitingCard()
        #expect(fixture.gate.spokenAnswerHint == "Say “yes, run”, or answer the card in elfhub: click Allow, or type allow.")
        #expect(ElfEffectApprovalGate.spokenYesNeedsItsVerbHint(verb: "run") == fixture.gate.spokenAnswerHint)
        fixture.gate.answer(requestIdentifier: card.id, with: .dontAllow, source: .click)
        _ = await ask.value
    }

    @Test func aSpokenYesIsNeverAlwaysAllowAndASpokenNoDeclines() async throws {
        let fixture = try EffectApprovalFixture()
        defer { fixture.cleanUp() }
        fixture.gate.registerScreenStepKind(TerminalCommandEffect.self)
        let request = try ScreenStepEffect.terminalCommand(Self.line("$ ls")).approvalRequest(context: fixture.foregroundContext())
        let ask = Task { @MainActor in
            await fixture.gate.askBeforeAScreenStep(request, home: fixture.juniper.home, timeoutSeconds: 60)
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
