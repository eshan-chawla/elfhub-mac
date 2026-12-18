//
//  ComputerUseClipboardTests.swift
//  elfhubTests
//
//  The screen agent's clipboard, on an in-memory pasteboard (never the
//  user's): it reads only what its run put there, never a concealed or
//  transient item; writing is judged like typing; the user's clipboard is
//  put back when the run ends unless they copied something meanwhile; the
//  trace and the action log keep only the text's length.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ComputerUseClipboardTests {

    private let plainTextType = "public.utf8-plain-text"

    /// A keeper that never really waits for a copy to land.
    private func makeKeeper(_ pasteboard: InMemoryComputerUsePasteboard) -> ComputerUseClipboardKeeper {
        ComputerUseClipboardKeeper(pasteboard: pasteboard, sleep: { _ in })
    }

    /// The run puts `text` on the clipboard as write_clipboard would.
    private func runWrites(_ text: String, keeper: ComputerUseClipboardKeeper, pasteboard: InMemoryComputerUsePasteboard) async {
        let action = CompanionScreenAction.writeClipboard(text: text)
        let changeCountBefore = keeper.prepareForStep(action)
        pasteboard.setString(text)
        await keeper.recordChange(after: action, changeCountBeforeStep: changeCountBefore)
    }

    private func readText(_ reading: ComputerUseScreenTextReading) -> String? {
        if case let .read(text) = reading { return text }
        return nil
    }

    @Test func readingTheClipboardIsRefusedWhenTheUserCopiedSomethingDuringTheRun() async {
        let pasteboard = InMemoryComputerUsePasteboard()
        pasteboard.setString("the user's own note")
        let keeper = makeKeeper(pasteboard)
        // Before the run copied anything, nothing is read.
        #expect(keeper.read(hidesPersonalNumbers: false) == .notRead(reason: ComputerUseClipboardRules.notTheRunsReason))
        await runWrites("invoice 42", keeper: keeper, pasteboard: pasteboard)
        // The user copies something else mid-run.
        pasteboard.setString("my bank details")
        let reading = keeper.read(hidesPersonalNumbers: false)
        #expect(reading == .notRead(reason: ComputerUseClipboardRules.notTheRunsReason))
        #expect(!ComputerUseClipboardRules.canRead(currentChangeCount: 7, changeCountsThisRunProduced: [3, 5], types: [plainTextType]))
    }

    @Test func concealedClipboardItemsAreNeverRead() async {
        #expect(!ComputerUseClipboardRules.canRead(currentChangeCount: 3, changeCountsThisRunProduced: [3], types: [plainTextType, ComputerUseClipboardRules.concealedType]))
        #expect(!ComputerUseClipboardRules.canRead(currentChangeCount: 3, changeCountsThisRunProduced: [3], types: [ComputerUseClipboardRules.transientType]))
        // Even when the run's own copy came out marked concealed (it copied
        // from a password manager), it isn't read.
        let pasteboard = InMemoryComputerUsePasteboard()
        let keeper = makeKeeper(pasteboard)
        let copyAction = CompanionScreenAction.key(comboString: "cmd+c")
        let changeCountBefore = keeper.prepareForStep(copyAction)
        pasteboard.replaceItems(with: [[plainTextType: Data("s3cret".utf8), ComputerUseClipboardRules.concealedType: Data()]])
        await keeper.recordChange(after: copyAction, changeCountBeforeStep: changeCountBefore)
        #expect(keeper.read(hidesPersonalNumbers: false) == .notRead(reason: ComputerUseClipboardRules.concealedReason))
    }

    @Test func whatTheRunCopiedCanBeRead() async throws {
        let pasteboard = InMemoryComputerUsePasteboard()
        let keeper = makeKeeper(pasteboard)
        // ⌘C: the app fills the clipboard a moment after the key.
        let copyAction = CompanionScreenAction.key(comboString: "command+C")
        let changeCountBefore = keeper.prepareForStep(copyAction)
        pasteboard.setString("Total: 1,240.50 <b>SSN 078-05-1120</b>")
        await keeper.recordChange(after: copyAction, changeCountBeforeStep: changeCountBefore)
        let text = try #require(readText(keeper.read(hidesPersonalNumbers: true, fenceMarker: "c0ffee")))
        #expect(text.contains("Total: 1,240.50"))
        // Masked like a screenshot, fenced as outside content.
        #expect(!text.contains("078-05-1120"))
        #expect(text.contains("<content-c0ffee>"))
        #expect(!text.contains("<b>"))
        // Paste doesn't change the clipboard; cut does.
        #expect(!ComputerUseClipboardRules.mayChangeClipboard(.key(comboString: "cmd+v")))
        #expect(ComputerUseClipboardRules.mayChangeClipboard(.key(comboString: "cmd+x")))
    }

    @Test func aCopyThatChangedNothingIsNotTheRuns() async {
        let pasteboard = InMemoryComputerUsePasteboard()
        pasteboard.setString("the user's own note")
        let keeper = makeKeeper(pasteboard)
        let copyAction = CompanionScreenAction.key(comboString: "cmd+c")
        let changeCountBefore = keeper.prepareForStep(copyAction)
        // Nothing was selected: the clipboard didn't change.
        await keeper.recordChange(after: copyAction, changeCountBeforeStep: changeCountBefore)
        #expect(keeper.read(hidesPersonalNumbers: false) == .notRead(reason: ComputerUseClipboardRules.notTheRunsReason))
    }

    @Test func writingTheClipboardIsJudgedLikeTyping() {
        func decision(_ action: CompanionScreenAction, frontmostApplication: String, secureEventInput: Bool = false) -> ScreenActionConsentDecision {
            ConsentPolicy.evaluate(ScreenActionConsentContext(
                action: action,
                targetElementFacts: nil,
                frontmostApplicationBundleIdentifier: frontmostApplication,
                isTargetApplicationPrivacyBlocked: false,
                userUtterance: "copy the total into the form",
                isSecureEventInputActive: secureEventInput
            ))
        }
        let typing = CompanionScreenAction.type(text: "hello")
        let writing = CompanionScreenAction.writeClipboard(text: "hello")
        // In a chat app (a send-like context) both ask first.
        let typingInChat = decision(typing, frontmostApplication: "com.tinyspeck.slackmacgap")
        let writingInChat = decision(writing, frontmostApplication: "com.tinyspeck.slackmacgap")
        guard case .requiresExplicitConfirmation = writingInChat, case .requiresExplicitConfirmation = typingInChat else {
            Issue.record("expected both to ask, got \(writingInChat) and \(typingInChat)")
            return
        }
        // Under Secure Event Input both are the user's step.
        guard case .usersStep = decision(writing, frontmostApplication: "com.apple.TextEdit", secureEventInput: true) else {
            Issue.record("writing under Secure Event Input should be the user's step")
            return
        }
        // Elsewhere both go ahead with a preview.
        #expect(decision(writing, frontmostApplication: "com.apple.TextEdit") == decision(typing, frontmostApplication: "com.apple.TextEdit"))
        // While elfhub has the keyboard it's the user's step, as typing is.
        #expect(ScreenActionCoordinator.usersStepReasonForOwnWindow(action: writing, ownWindowIsAtTargetPoint: false, ownWindowIsAtDragEndPoint: false, ownWindowHasKeyboardFocus: true) != nil)
    }

    @Test func theUsersClipboardIsPutBackWhenTheRunEnds() async {
        let pasteboard = InMemoryComputerUsePasteboard()
        pasteboard.replaceItems(with: [[plainTextType: Data("the user's own note".utf8), "public.rtf": Data("{\\rtf1}".utf8)]])
        let keeper = makeKeeper(pasteboard)
        await runWrites("first", keeper: keeper, pasteboard: pasteboard)
        await runWrites("second", keeper: keeper, pasteboard: pasteboard)
        await keeper.putBackUsersClipboard()
        #expect(pasteboard.string() == "the user's own note")
        #expect(pasteboard.types.contains("public.rtf"))
    }

    @Test func unlessTheUserCopiedSomethingElseMeanwhile() async {
        let pasteboard = InMemoryComputerUsePasteboard()
        pasteboard.setString("the user's own note")
        let keeper = makeKeeper(pasteboard)
        await runWrites("the run's text", keeper: keeper, pasteboard: pasteboard)
        pasteboard.setString("copied by the user just now")
        await keeper.putBackUsersClipboard()
        #expect(pasteboard.string() == "copied by the user just now")
        // A run that never changed the clipboard changes nothing at its end.
        let untouchedPasteboard = InMemoryComputerUsePasteboard()
        untouchedPasteboard.setString("untouched")
        let changeCountBefore = untouchedPasteboard.changeCount
        await makeKeeper(untouchedPasteboard).putBackUsersClipboard()
        #expect(untouchedPasteboard.changeCount == changeCountBefore)
    }

    @Test func aConcealedItemOfTheUsersIsNeverSavedSoTheRunsTextIsCleared() async {
        let pasteboard = InMemoryComputerUsePasteboard()
        pasteboard.replaceItems(with: [[plainTextType: Data("p4ssw0rd".utf8), ComputerUseClipboardRules.concealedType: Data()]])
        let keeper = makeKeeper(pasteboard)
        await runWrites("the run's text", keeper: keeper, pasteboard: pasteboard)
        await keeper.putBackUsersClipboard()
        #expect(pasteboard.string() == nil)
        #expect(pasteboard.types.isEmpty)
    }

    @Test func typedTextIsNeverInTheTrace() {
        let secretText = "account 12345678 for Sam"
        let action = CompanionScreenAction.writeClipboard(text: secretText)
        #expect(ComputerUseRunTraceStep.kind(of: action) == .clipboard)
        #expect(ComputerUseRunTraceStep.recordLineWithoutTypedText(of: action) == "put \(secretText.count) characters on the clipboard")
        #expect(ComputerUseRunTraceStep.typedCharacterCount(of: action) == secretText.count)
        // Handed to the trace's redaction, so it's removed from the round's words.
        #expect(ComputerUseRunTraceStep.typedText(of: action) == secretText)
        #expect(ComputerUseAuditEntry.actionKindName(of: action) == "write_clipboard")
    }

    @Test func theToolsAreReadFromTheirArguments() {
        let size = CGSize(width: 1280, height: 800)
        let writeCall = LanguageModelToolCall(toolCallIdentifier: "w", toolName: GuidanceToolDefinitions.writeClipboardToolName, argumentsJSON: #"{"text":"  two spaces\nand a line"}"#)
        #expect(ComputerUseToolCallTranslator.command(for: writeCall, convention: .imagePixels, sentImageSize: size) == .act(.writeClipboard(text: "  two spaces\nand a line"), repeatCount: 1))
        let readCall = LanguageModelToolCall(toolCallIdentifier: "r", toolName: GuidanceToolDefinitions.readClipboardToolName, argumentsJSON: "{}")
        #expect(ComputerUseToolCallTranslator.command(for: readCall, convention: .imagePixels, sentImageSize: size) == .readClipboard)
        #expect(ComputerUseToolCallTranslator.isComputerUseCall(writeCall))
        #expect(ComputerUseToolCallTranslator.isComputerUseCall(readCall))
    }

    /// Review fix: a write_clipboard that waited on the card, timed out, was
    /// stopped mid-step or handed to the user keeps only its length in the
    /// step the history and a fresh start's notes name.
    @Test func aClipboardWriteThatDidntFinishKeepsOnlyItsLength() async {
        let secretText = "account 12345678 for Sam"
        let writeCall = LanguageModelToolCall(toolCallIdentifier: "w", toolName: GuidanceToolDefinitions.writeClipboardToolName, argumentsJSON: #"{"text":"account 12345678 for Sam"}"#)
        let outcomes: [ComputerUseActionOutcome] = [.declinedByUser, .approvalTimedOut, .stoppedWhileFiring, .handedToUser(reason: "the screen locked.")]
        for outcome in outcomes {
            let screen = FakeComputerUseScreen()
            screen.scriptedOutcomes = [outcome]
            if case .handedToUser = outcome {
                screen.performThrough = { _, _, _ in
                    ComputerUseStepPerformance(
                        outcome: outcome,
                        receipt: nil,
                        approvalWaitSeconds: 0,
                        askedForApproval: false,
                        screenUnavailability: .screenLocked
                    )
                }
            }
            let session = ComputerUseSession(
                screen: screen,
                firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
                coordinateConvention: .imagePixels,
                limits: .standard
            )
            _ = await session.runStep([writeCall])
            let namedSteps = [session.stepLeftWaitingForApproval, session.stepStoppedWhileFiring].compactMap { $0 }
            #expect(!namedSteps.isEmpty, "\(outcome) should name the step")
            for namedStep in namedSteps {
                #expect(!namedStep.contains("12345678"), "\(outcome): \(namedStep)")
                #expect(namedStep == "put \(secretText.count) characters on the clipboard")
            }
        }
        // Performed without a receipt: the history's step keeps only the length too.
        let screen = FakeComputerUseScreen()
        let session = ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
        _ = await session.runStep([writeCall])
        #expect(session.performedStepDescriptions == ["put \(secretText.count) characters on the clipboard"])
    }

    @Test func readClipboardInARunUsesNoStepAndMarksTheTurn() async throws {
        let screen = FakeComputerUseScreen()
        let session = ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
        let pasteboard = InMemoryComputerUsePasteboard()
        let keeper = makeKeeper(pasteboard)
        session.clipboardKeeper = keeper
        var readCount = 0
        session.onReadScreenText = { readCount += 1 }
        await runWrites("the run's text", keeper: keeper, pasteboard: pasteboard)
        let readCall = LanguageModelToolCall(toolCallIdentifier: "r", toolName: GuidanceToolDefinitions.readClipboardToolName, argumentsJSON: "{}")
        let stepResult = await session.runStep([readCall])
        let results = stepResult.resultBlocks.compactMap { resultBlock -> LanguageModelComputerToolResult? in
            if case let .computerToolResult(toolResult) = resultBlock { return toolResult }
            return nil
        }
        let result = try #require(results.first)
        #expect(!result.isError)
        #expect(result.resultText.contains("the run's text"))
        #expect(readCount == 1)
        #expect(session.stepsTaken == 0)
    }

    // MARK: Review fixes: a copy by menu or click, a late ⌘C, a paste at the end

    /// The user's clipboard is saved before the run's first step of any
    /// kind: a click on an app's own Copy button changes it too.
    @Test func aClickThatCopiesStillGetsTheUsersClipboardPutBack() async {
        let pasteboard = InMemoryComputerUsePasteboard()
        pasteboard.setString("the user's own note")
        let keeper = makeKeeper(pasteboard)
        let click = CompanionScreenAction.click(screenshotPixel: CGPoint(x: 10, y: 10), label: "Copy link", screenNumber: nil)
        let changeCountBefore = keeper.prepareForStep(click)
        pasteboard.setString("https://example.com/shared")
        await keeper.recordChange(after: click, changeCountBeforeStep: changeCountBefore)
        await keeper.putBackUsersClipboard()
        #expect(pasteboard.string() == "the user's own note")
    }

    @Test func copyAndCutMenuItemsChangeTheClipboard() async {
        #expect(ComputerUseClipboardRules.mayChangeClipboard(.chooseMenuItem(path: ["Edit", "Copy"])))
        #expect(ComputerUseClipboardRules.mayChangeClipboard(.chooseMenuItem(path: ["Edit", "Cut"])))
        #expect(ComputerUseClipboardRules.mayChangeClipboard(.chooseMenuItem(path: ["Edit", "Copy Link"])))
        #expect(!ComputerUseClipboardRules.mayChangeClipboard(.chooseMenuItem(path: ["Edit", "Paste"])))
        #expect(!ComputerUseClipboardRules.mayChangeClipboard(.chooseMenuItem(path: ["Format", "Customize Toolbar…"])))
        // What a Copy menu item copied may be read, like a ⌘C's.
        let pasteboard = InMemoryComputerUsePasteboard()
        let keeper = makeKeeper(pasteboard)
        let menuCopy = CompanionScreenAction.chooseMenuItem(path: ["Edit", "Copy"])
        let changeCountBefore = keeper.prepareForStep(menuCopy)
        pasteboard.setString("Total: 12")
        await keeper.recordChange(after: menuCopy, changeCountBeforeStep: changeCountBefore)
        #expect(readText(keeper.read(hidesPersonalNumbers: false))?.contains("Total: 12") == true)
    }

    /// A ⌘C whose copy lands after the 0.5 s wait is still the run's, so
    /// the user's clipboard goes back over it — unless the user copied
    /// something too after it.
    @Test func aLateCopyIsStillPutBackButNotOverTheUsersNewCopy() async {
        let pasteboard = InMemoryComputerUsePasteboard()
        pasteboard.setString("the user's own note")
        let keeper = makeKeeper(pasteboard)
        let copy = CompanionScreenAction.key(comboString: "cmd+c")
        let changeCountBefore = keeper.prepareForStep(copy)
        await keeper.recordChange(after: copy, changeCountBeforeStep: changeCountBefore)
        pasteboard.setString("copied late by the app")
        await keeper.putBackUsersClipboard()
        #expect(pasteboard.string() == "the user's own note")

        let secondPasteboard = InMemoryComputerUsePasteboard()
        secondPasteboard.setString("the user's own note")
        let secondKeeper = makeKeeper(secondPasteboard)
        let secondChangeCountBefore = secondKeeper.prepareForStep(copy)
        await secondKeeper.recordChange(after: copy, changeCountBeforeStep: secondChangeCountBefore)
        secondPasteboard.setString("copied late by the app")
        secondPasteboard.setString("then the user copied this")
        await secondKeeper.putBackUsersClipboard()
        #expect(secondPasteboard.string() == "then the user copied this")
    }

    /// A paste just before the run ended: the clipboard is put back only
    /// about a second after it, so the app pastes the run's text, not the user's.
    @Test func aPasteRightBeforeTheEndIsGivenTimeToLand() async {
        let pasteboard = InMemoryComputerUsePasteboard()
        pasteboard.setString("the user's own note")
        var sleptSeconds: [TimeInterval] = []
        var currentTime = Date(timeIntervalSinceReferenceDate: 1_000)
        let keeper = ComputerUseClipboardKeeper(
            pasteboard: pasteboard,
            sleep: { seconds in
                sleptSeconds.append(seconds)
                currentTime = currentTime.addingTimeInterval(seconds)
            },
            now: { currentTime }
        )
        await runWrites("the run's text", keeper: keeper, pasteboard: pasteboard)
        let paste = CompanionScreenAction.key(comboString: "command+v")
        let changeCountBefore = keeper.prepareForStep(paste)
        await keeper.recordChange(after: paste, changeCountBeforeStep: changeCountBefore)
        currentTime = currentTime.addingTimeInterval(0.25)
        #expect(keeper.secondsToWaitForLastPaste() > 0.7)
        await keeper.putBackUsersClipboard()
        #expect(sleptSeconds.last.map { abs($0 - 0.75) < 0.01 } == true)
        #expect(pasteboard.string() == "the user's own note")
        // Nothing pasted lately: no wait.
        #expect(keeper.secondsToWaitForLastPaste() == 0)
    }

    /// Only data already on the clipboard is saved: file promises and types
    /// another app would have to make on demand are skipped.
    @Test func onlyTypesAlreadyOnTheClipboardAreSaved() {
        let savedTypes = SystemComputerUsePasteboard.typesToSave(from: [
            "public.utf8-plain-text", "public.rtf", "public.html", "public.png",
            "com.apple.pasteboard.promised-file-url", "com.apple.NSFilePromiseItemMetaData",
            "com.apple.pasteboard.promised-file-content-type", "dyn.ah62d4rv4gu8y63n2nuuhg5pbsm4ca6dbsr4gnkduqf31k3pcr7u1e3basv61a3k",
            "com.example.app-private-type",
        ])
        #expect(savedTypes == ["public.utf8-plain-text", "public.rtf", "public.html", "public.png"])
    }

    @Test func readingTheClipboardIsRefusedWhereScreenTextIsNeverRead() async throws {
        let screen = FakeComputerUseScreen()
        screen.clipboardReadRefusalToReturn = "secure keyboard entry is on."
        let session = ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
        let pasteboard = InMemoryComputerUsePasteboard()
        let keeper = makeKeeper(pasteboard)
        session.clipboardKeeper = keeper
        await runWrites("the run's text", keeper: keeper, pasteboard: pasteboard)
        let readCall = LanguageModelToolCall(toolCallIdentifier: "r", toolName: GuidanceToolDefinitions.readClipboardToolName, argumentsJSON: "{}")
        let stepResult = await session.runStep([readCall])
        let result = try #require(stepResult.resultBlocks.compactMap { resultBlock -> LanguageModelComputerToolResult? in
            if case let .computerToolResult(toolResult) = resultBlock { return toolResult }
            return nil
        }.first)
        #expect(result.isError)
        #expect(!result.resultText.contains("the run's text"))
        #expect(result.resultText.contains("secure keyboard entry"))
    }
}
