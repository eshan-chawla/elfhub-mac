//
//  ScreenStepModifierKeysTests.swift
//  elfhubTests
//
//  The user's own modifier keys never ride along on a step elfhub posts:
//  a push-to-talk press that speaks to the run stops only the step being
//  done (the model may do it again after reading the words), every pointer
//  and key step first waits up to half a second for the keys to come up
//  and posts nothing if one stays down, and synthesized mouse events carry
//  exactly the keys elfhub holds, never the ones the user is holding. The
//  modifier state is injected; no event is ever posted here.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ScreenStepModifierKeysTests {

    // MARK: - The wait for the user's keys

    @Test func aStepWaitsForTheUsersModifierKeysAndGivesUpAfterHalfASecond() async {
        // Let go after three checks: the step may go.
        var checksWhileHeld = 0
        let releasedInTime = await ScreenActionSynthesizer.waitUntilNoModifierKeyIsHeld(
            areModifierKeysHeld: {
                checksWhileHeld += 1
                return checksWhileHeld <= 3
            },
            pause: {}
        )
        #expect(releasedInTime)
        #expect(checksWhileHeld == 4)

        // Held throughout: 25 checks 20 ms apart, then the step posts nothing.
        var pauses = 0
        let stillHeld = await ScreenActionSynthesizer.waitUntilNoModifierKeyIsHeld(
            areModifierKeysHeld: { true },
            pause: { pauses += 1 }
        )
        #expect(!stillHeld)
        #expect(pauses == 25)

        // Nothing held: no wait at all.
        var pausesWhenNothingHeld = 0
        #expect(await ScreenActionSynthesizer.waitUntilNoModifierKeyIsHeld(areModifierKeysHeld: { false }, pause: { pausesWhenNothingHeld += 1 }))
        #expect(pausesWhenNothingHeld == 0)
    }

    @Test func pointerAndKeyStepsWaitForTheKeysButElementStepsDont() {
        let point = CGPoint(x: 10, y: 10)
        let postingSteps: [CompanionScreenAction] = [
            .click(screenshotPixel: point, label: nil, screenNumber: nil),
            .doubleClick(screenshotPixel: point, label: nil, screenNumber: nil),
            .tripleClick(screenshotPixel: point, label: nil, screenNumber: nil),
            .rightClick(screenshotPixel: point, label: nil, screenNumber: nil),
            .scroll(screenshotPixel: point, direction: .down, screenNumber: nil),
            .drag(fromScreenshotPixel: point, toScreenshotPixel: CGPoint(x: 50, y: 50), screenNumber: nil),
            .moveMouse(screenshotPixel: point, screenNumber: nil),
            .type(text: "hello"),
            .key(comboString: "cmd+s"),
            .withModifierKeys(["cmd"], .click(screenshotPixel: point, label: nil, screenNumber: nil)),
        ]
        for step in postingSteps {
            #expect(ScreenActionCoordinator.stepPostsKeyOrPointerEvents(step), "\(step)")
        }
        let quietSteps: [CompanionScreenAction] = [
            .pressElement(identifier: "c1", title: "Bold"),
            .setElementText(identifier: "c2", text: "hi"),
            .chooseMenuItem(path: ["File", "Save"]),
            .openApplication(name: "Notes"),
            .openWebsite(url: URL(string: "https://example.com")!),
            .writeClipboard(text: "hi"),
        ]
        for step in quietSteps {
            #expect(!ScreenActionCoordinator.stepPostsKeyOrPointerEvents(step), "\(step)")
        }
    }

    // MARK: - Flags set explicitly

    @Test func aMouseEventNeverCarriesTheKeysTheUserIsHolding() throws {
        // Made, never posted: as an event from the HID state would be while
        // the user holds push-to-talk's ⌃⌥.
        let click = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left))
        click.flags = [.maskControl, .maskAlternate, .maskNonCoalesced]
        ScreenActionSynthesizer.setModifierFlagsExplicitly(on: click, heldForPointerEvents: [])
        #expect(click.flags.intersection(ScreenActionSynthesizer.modifierKeyFlags).isEmpty)
        // Flags that aren't keys stay.
        #expect(click.flags.contains(.maskNonCoalesced))

        // A ⌘-click elfhub means to make carries ⌘ and nothing the user holds.
        let commandClick = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: .zero, mouseButton: .left))
        commandClick.flags = [.maskShift]
        ScreenActionSynthesizer.setModifierFlagsExplicitly(on: commandClick, heldForPointerEvents: [.maskCommand])
        #expect(commandClick.flags.intersection(ScreenActionSynthesizer.modifierKeyFlags) == [.maskCommand])

        // A scroll too.
        let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -10, wheel2: 0, wheel3: 0))
        scroll.flags = [.maskCommand]
        ScreenActionSynthesizer.setModifierFlagsExplicitly(on: scroll, heldForPointerEvents: [])
        #expect(scroll.flags.intersection(ScreenActionSynthesizer.modifierKeyFlags).isEmpty)

        // A key event keeps the flags its maker set (⌘ for ⌘S).
        let keyDown = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 1, keyDown: true))
        keyDown.flags = [.maskCommand]
        ScreenActionSynthesizer.setModifierFlagsExplicitly(on: keyDown, heldForPointerEvents: [])
        #expect(keyDown.flags.contains(.maskCommand))
    }

    // MARK: - Push-to-talk while a step is being done

    /// A run's coordinator, a pretend control to press and the step's own
    /// start: `onStepStarted` runs as the step begins firing.
    private func pressOnAPretendControl(
        onStepStarted: @escaping (ScreenActionCoordinator) -> Void
    ) async -> (performance: ComputerUseStepPerformance, pressCount: Int) {
        let handle = FakeActionableElement(facts: FakeActionableElement.facts(role: "AXButton", title: "Bold", bundleIdentifier: "com.apple.Notes"))
        let registeredElement = AccessibilityRegisteredElement(
            element: AccessibilitySnapshotElement(
                role: "AXButton",
                title: "Bold",
                value: nil,
                frameInCoreGraphicsGlobalCoordinates: CGRect(x: 100, y: 100, width: 60, height: 20),
                isEnabled: true,
                isSecureTextField: false
            ),
            application: ComputerUseRunApplication(processIdentifier: 502, bundleIdentifier: "com.apple.Notes", name: "Notes"),
            isInWebContent: false,
            handle: handle
        )
        let screenActionCoordinator = ScreenActionCoordinator.withThrowawayPreferences()
        screenActionCoordinator.setActionModeEnabled(true)
        screenActionCoordinator.setExecutionMode(.allowEverythingWithoutAsking)
        screenActionCoordinator.hasAccessibilityPermission = { true }
        let turnToken = screenActionCoordinator.beginTurn()
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        screenActionCoordinator.emitCompanionEvent = { event in
            if case let .actionsStarted(summary) = event, summary == "press Bold" {
                onStepStarted(screenActionCoordinator)
            }
        }
        let performance = await screenActionCoordinator.performActionInComputerUseRun(
            .pressElement(identifier: "c1", title: "Bold"),
            screenCapture: FakeComputerUseScreen.capture(imageData: Data()),
            userUtterance: "make it bold",
            turnToken: turnToken,
            runApproval: ComputerUseRunApproval(),
            stepDescription: "press Bold",
            registeredElement: registeredElement
        )
        return (performance, handle.pressCount)
    }

    @Test func pushToTalkWhileAStepIsBeingDoneStopsOnlyThatStep() async {
        let (performance, pressCount) = await pressOnAPretendControl { screenActionCoordinator in
            screenActionCoordinator.noteUserStartedSpeakingToTheRun()
        }
        #expect(performance.outcome == .gaveWayToTheUsersWords(mayHavePartlyHappened: false))
        #expect(!performance.outcome.endsTheRun)
        #expect(pressCount == 0)
    }

    @Test func aStepNobodySpokeDuringStillFires() async {
        let (performance, pressCount) = await pressOnAPretendControl { _ in }
        #expect(performance.outcome == .performed)
        #expect(pressCount == 1)
    }
}
