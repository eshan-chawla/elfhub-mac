//
//  ScreenActionExecutionTests.swift
//  elfhubTests
//
//  The pure parts of acting on screen: how key combos are read (strictly,
//  and on the user's own keyboard layout), when a re-checked target still
//  counts as the element the user approved, which channel an action uses,
//  and what a spoken yes must name.
//

import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ScreenActionExecutionTests {

    // MARK: - Key combos

    @Test func readsModifiersInPressOrderAndOneTerminalKey() {
        let resolvedCombo = ScreenActionSynthesizer.resolveKeyCombo(from: "cmd+shift+z")
        #expect(resolvedCombo?.keyCode == CGKeyCode(kVK_ANSI_Z))
        #expect(resolvedCombo?.modifierKeyCodes == [CGKeyCode(kVK_Command), CGKeyCode(kVK_Shift)])
        #expect(resolvedCombo?.modifiers.contains(.maskCommand) == true)
        #expect(resolvedCombo?.modifiers.contains(.maskShift) == true)
    }

    @Test func unknownOrAmbiguousCombosAreRefusedNotGuessed() {
        // "cmd+foo+s" used to quietly become cmd+s.
        #expect(ScreenActionSynthesizer.resolveKeyCombo(from: "cmd+foo+s") == nil)
        #expect(ScreenActionSynthesizer.resolveKeyCombo(from: "cmd+a+b") == nil)
        #expect(ScreenActionSynthesizer.resolveKeyCombo(from: "cmd+shift") == nil)
        #expect(ScreenActionSynthesizer.resolveKeyCombo(from: "") == nil)
    }

    @Test func understandsOtherToolsKeyNames() {
        #expect(ScreenActionSynthesizer.resolveKeyCombo(from: "super+c")?.modifierKeyCodes == [CGKeyCode(kVK_Command)])
        #expect(ScreenActionSynthesizer.resolveKeyCombo(from: "Page_Down")?.keyCode == CGKeyCode(kVK_PageDown))
        #expect(ScreenActionSynthesizer.resolveKeyCombo(from: "f5")?.keyCode == CGKeyCode(kVK_F5))
        #expect(ScreenActionSynthesizer.resolveKeyCombo(from: "forwarddelete")?.keyCode == CGKeyCode(kVK_ForwardDelete))
        #expect(ScreenActionSynthesizer.resolveKeyCombo(from: "cmd+,")?.keyCode == CGKeyCode(kVK_ANSI_Comma))
        #expect(ScreenActionSynthesizer.resolveKeyCombo(from: "cmd++")?.keyCode == CGKeyCode(kVK_ANSI_Equal))
    }

    @Test func singleCharactersFollowTheUsersKeyboardLayout() {
        // On a French AZERTY keyboard the key labeled Z sits where US has W.
        let azertyCharacterKeyCodes: [String: CGKeyCode] = ["z": CGKeyCode(kVK_ANSI_W), "a": CGKeyCode(kVK_ANSI_Q)]
        let undoOnAzerty = ScreenActionSynthesizer.resolveKeyCombo(
            from: "cmd+z",
            characterKeyCodeForCurrentLayout: azertyCharacterKeyCodes
        )
        #expect(undoOnAzerty?.keyCode == CGKeyCode(kVK_ANSI_W))
        // Characters the layout doesn't list fall back to the US key.
        let saveOnAzerty = ScreenActionSynthesizer.resolveKeyCombo(
            from: "cmd+s",
            characterKeyCodeForCurrentLayout: azertyCharacterKeyCodes
        )
        #expect(saveOnAzerty?.keyCode == CGKeyCode(kVK_ANSI_S))
    }

    // MARK: - Re-checking approved targets

    private func resolvedClick(
        title: String?,
        role: String = "AXButton",
        application: String = "com.example.app",
        decision: ScreenActionConsentDecision = .proceedWithPreview,
        effect: ConsentSensitiveEffect? = nil
    ) -> ResolvedScreenAction {
        ResolvedScreenAction(
            action: .click(screenshotPixel: CGPoint(x: 10, y: 10), label: nil, screenNumber: nil),
            coreGraphicsTargetPoint: CGPoint(x: 10, y: 10),
            appKitTargetPoint: CGPoint(x: 10, y: 10),
            displayFrame: CGRect(x: 0, y: 0, width: 100, height: 100),
            targetElementFacts: title.map { title in
                AccessibilityElementFacts(
                    frameInCoreGraphicsGlobalCoordinates: nil,
                    role: role,
                    subrole: nil,
                    title: title,
                    isSecureTextField: false,
                    isDefaultButton: false,
                    owningApplicationBundleIdentifier: application
                )
            },
            frontmostApplicationBundleIdentifier: application,
            consentDecision: decision,
            consequentialEffect: effect
        )
    }

    @Test func sameElementMatchesOnRoleTitleAndApp() {
        let shownSaveButton = resolvedClick(title: "Save")
        #expect(resolvedClick(title: "Save").targetsSameElement(as: shownSaveButton))
        #expect(!resolvedClick(title: "Delete").targetsSameElement(as: shownSaveButton))
        #expect(!resolvedClick(title: "Save", role: "AXLink").targetsSameElement(as: shownSaveButton))
        #expect(!resolvedClick(title: "Save", application: "com.other.app").targetsSameElement(as: shownSaveButton))
        // Something appeared where nothing readable was before: not the same.
        #expect(!resolvedClick(title: "Save").targetsSameElement(as: resolvedClick(title: nil)))
    }

    @Test func pendingConsentAsksForTheVerbsOfItsRiskyActions() {
        let sendClick = resolvedClick(
            title: "Send",
            decision: .requiresExplicitConfirmation(reason: "this would send something"),
            effect: .send
        )
        let ordinaryClick = resolvedClick(title: "Bold")
        let pendingConsent = PendingScreenActionConsent(
            resolvedActions: [ordinaryClick, sendClick],
            summary: "click “Bold”, then click “Send”",
            includesHighRiskAction: true,
            screenCaptures: [],
            userUtterance: "make it bold"
        )
        #expect(pendingConsent.confirmationEffects == [.send])
        #expect(pendingConsent.requiredConfirmationVerbKeywords.contains("send"))
        #expect(SpokenConfirmationParser.interpret("yes", requiredVerbKeywords: pendingConsent.requiredConfirmationVerbKeywords) == .needsVerbRestatement)
    }

    @Test func authorizedRiskyActionNeedsNoVerb() {
        // The user already said "send it", so the send proceeds with a preview
        // and a plain "go" is enough.
        let authorizedSend = resolvedClick(title: "Send", decision: .proceedWithPreview, effect: .send)
        let pendingConsent = PendingScreenActionConsent(
            resolvedActions: [authorizedSend],
            summary: "click “Send”",
            includesHighRiskAction: false,
            screenCaptures: [],
            userUtterance: "send it"
        )
        #expect(pendingConsent.confirmationEffects.isEmpty)
        #expect(pendingConsent.requiredConfirmationVerbKeywords.isEmpty)
    }

    // MARK: - Channel choice

    private func facts(role: String, isInsideWebContent: Bool = false, isSecureTextField: Bool = false) -> AccessibilityElementFacts {
        var elementFacts = AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: nil,
            role: role,
            subrole: nil,
            title: "Field",
            isSecureTextField: isSecureTextField,
            isDefaultButton: false,
            owningApplicationBundleIdentifier: "com.example.app"
        )
        elementFacts.isInsideWebContent = isInsideWebContent
        return elementFacts
    }

    @Test func nativeButtonsArePressedThroughAccessibility() {
        #expect(AccessibilityElementActions.shouldPressWithAccessibility(facts(role: "AXButton")))
        #expect(!AccessibilityElementActions.shouldPressWithAccessibility(facts(role: "AXButton", isInsideWebContent: true)))
        #expect(!AccessibilityElementActions.shouldPressWithAccessibility(facts(role: "AXTextArea")))
        #expect(!AccessibilityElementActions.shouldPressWithAccessibility(nil))
    }

    @Test func onlyLongPlainTextGoesInThroughAccessibility() {
        let longText = String(repeating: "a", count: 60)
        #expect(AccessibilityElementActions.shouldInsertTextWithAccessibility(longText, into: facts(role: "AXTextArea")))
        #expect(!AccessibilityElementActions.shouldInsertTextWithAccessibility("short", into: facts(role: "AXTextArea")))
        // A newline is a real Return press, so it must be typed.
        #expect(!AccessibilityElementActions.shouldInsertTextWithAccessibility(longText + "\n", into: facts(role: "AXTextArea")))
        #expect(!AccessibilityElementActions.shouldInsertTextWithAccessibility(longText, into: facts(role: "AXTextArea", isInsideWebContent: true)))
        #expect(!AccessibilityElementActions.shouldInsertTextWithAccessibility(longText, into: facts(role: "AXTextField", isSecureTextField: true)))
    }

    // MARK: - elfhub's own window

    @Test func aPointerStepOnElfhubsOwnWindowIsTheUsersStep() {
        let targetPixel = CGPoint(x: 100, y: 200)
        let pointerSteps: [CompanionScreenAction] = [
            .click(screenshotPixel: targetPixel, label: nil, screenNumber: nil),
            .doubleClick(screenshotPixel: targetPixel, label: nil, screenNumber: nil),
            .tripleClick(screenshotPixel: targetPixel, label: nil, screenNumber: nil),
            .rightClick(screenshotPixel: targetPixel, label: nil, screenNumber: nil),
            .drag(fromScreenshotPixel: targetPixel, toScreenshotPixel: CGPoint(x: 300, y: 200), screenNumber: nil),
            .scroll(screenshotPixel: targetPixel, direction: .down, screenNumber: nil),
        ]
        for pointerStep in pointerSteps {
            #expect(ScreenActionCoordinator.usersStepReasonForOwnWindow(action: pointerStep, ownWindowIsAtTargetPoint: true, ownWindowIsAtDragEndPoint: false, ownWindowHasKeyboardFocus: true)
                == ScreenActionCoordinator.ownWindowCoversTargetReason)
            #expect(ScreenActionCoordinator.usersStepReasonForOwnWindow(action: pointerStep, ownWindowIsAtTargetPoint: false, ownWindowIsAtDragEndPoint: false, ownWindowHasKeyboardFocus: true) == nil)
        }
        // A drag that would let go on elfhub's window is held back too.
        #expect(ScreenActionCoordinator.usersStepReasonForOwnWindow(action: pointerSteps[4], ownWindowIsAtTargetPoint: false, ownWindowIsAtDragEndPoint: true, ownWindowHasKeyboardFocus: true)
            == ScreenActionCoordinator.ownWindowCoversTargetReason)
        // Moving the pointer touches nothing; typing and keys depend only on who has the keyboard.
        #expect(ScreenActionCoordinator.usersStepReasonForOwnWindow(action: .moveMouse(screenshotPixel: targetPixel, screenNumber: nil), ownWindowIsAtTargetPoint: true, ownWindowIsAtDragEndPoint: true, ownWindowHasKeyboardFocus: true) == nil)
        for keyboardStep in [CompanionScreenAction.type(text: "hello"), .key(comboString: "cmd+s")] {
            #expect(ScreenActionCoordinator.usersStepReasonForOwnWindow(action: keyboardStep, ownWindowIsAtTargetPoint: true, ownWindowIsAtDragEndPoint: true, ownWindowHasKeyboardFocus: false) == nil)
            #expect(ScreenActionCoordinator.usersStepReasonForOwnWindow(action: keyboardStep, ownWindowIsAtTargetPoint: false, ownWindowIsAtDragEndPoint: false, ownWindowHasKeyboardFocus: true)
                == ScreenActionCoordinator.ownWindowHasKeyboardReason)
        }
    }

    /// A coordinator whose window checks answer from these, never from the
    /// test host's real windows.
    private func coordinator(
        ownWindowAtAppKitPoints ownWindowAppKitPoints: [CGPoint],
        ownWindowHasKeyboardFocus: Bool
    ) -> ScreenActionCoordinator {
        let screenActionCoordinator = ScreenActionCoordinator(wakeGuard: FakeComputerUseWakeGuard())
        screenActionCoordinator.ownWindowWouldReceivePointerEvent = { appKitGlobalPoint in
            ownWindowAppKitPoints.contains(appKitGlobalPoint)
        }
        screenActionCoordinator.ownWindowHasKeyboardFocus = { ownWindowHasKeyboardFocus }
        return screenActionCoordinator
    }

    /// A step as resolveSingleAction hands it to the consent check when it
    /// lands in elfhub's own UI: Accessibility gives no facts for it.
    private func consentContextWithoutFacts(
        for action: CompanionScreenAction,
        frontmostApplicationBundleIdentifier: String
    ) -> ScreenActionConsentContext {
        ScreenActionConsentContext(
            action: action,
            targetElementFacts: nil,
            frontmostApplicationBundleIdentifier: frontmostApplicationBundleIdentifier,
            isTargetApplicationPrivacyBlocked: false,
            userUtterance: "make the title bold"
        )
    }

    @Test func elfhubsOwnWindowHandsAStepBackBeforeConsentPolicyJudgesIt() {
        let appKitTargetPoint = CGPoint(x: 400, y: 300)
        // The model's label says Send, so ConsentPolicy alone would ask for a yes.
        let sendClick = CompanionScreenAction.click(screenshotPixel: CGPoint(x: 800, y: 600), label: "Send", screenNumber: nil)
        let sendClickContext = consentContextWithoutFacts(for: sendClick, frontmostApplicationBundleIdentifier: "com.apple.Safari")
        // A typed newline in Mail would send.
        let typedSend = CompanionScreenAction.type(text: "see you then\n")
        let typedSendContext = consentContextWithoutFacts(for: typedSend, frontmostApplicationBundleIdentifier: "com.apple.mail")

        // elfhub's window is the top window where the click lands; with keys held it's still a click.
        let ownWindowAtTarget = coordinator(ownWindowAtAppKitPoints: [appKitTargetPoint], ownWindowHasKeyboardFocus: false)
        let coveredClick = ownWindowAtTarget.consentDecisionAndConsequentialEffect(
            for: sendClickContext, appKitTargetPoint: appKitTargetPoint, coreGraphicsDragEndPoint: nil
        )
        #expect(coveredClick.consentDecision == .usersStep(reason: ScreenActionCoordinator.ownWindowCoversTargetReason))
        #expect(coveredClick.consequentialEffect == nil)
        let coveredCommandClick = ownWindowAtTarget.consentDecisionAndConsequentialEffect(
            for: consentContextWithoutFacts(for: .withModifierKeys(["cmd"], sendClick), frontmostApplicationBundleIdentifier: "com.apple.Safari"),
            appKitTargetPoint: appKitTargetPoint,
            coreGraphicsDragEndPoint: nil
        )
        #expect(coveredCommandClick.consentDecision == .usersStep(reason: ScreenActionCoordinator.ownWindowCoversTargetReason))

        // A drag judged where it lets go: the end point is asked in AppKit coordinates.
        let coreGraphicsDragEndPoint = CGPoint(x: 500, y: 100)
        let appKitDragEndPoint = GlobalCoordinateSpaceConversion.appKitPoint(fromCoreGraphicsGlobalPoint: coreGraphicsDragEndPoint)
        let dragOntoOwnWindow = coordinator(ownWindowAtAppKitPoints: [appKitDragEndPoint], ownWindowHasKeyboardFocus: false)
            .consentDecisionAndConsequentialEffect(
                for: consentContextWithoutFacts(
                    for: .drag(fromScreenshotPixel: CGPoint(x: 800, y: 600), toScreenshotPixel: CGPoint(x: 1000, y: 1000), screenNumber: nil),
                    frontmostApplicationBundleIdentifier: "com.apple.finder"
                ),
                appKitTargetPoint: appKitTargetPoint,
                coreGraphicsDragEndPoint: coreGraphicsDragEndPoint
            )
        #expect(dragOntoOwnWindow.consentDecision == .usersStep(reason: ScreenActionCoordinator.ownWindowCoversTargetReason))

        // Keys while elfhub has the keyboard would go into elfhub.
        let typedIntoOwnWindow = coordinator(ownWindowAtAppKitPoints: [], ownWindowHasKeyboardFocus: true)
            .consentDecisionAndConsequentialEffect(for: typedSendContext, appKitTargetPoint: nil, coreGraphicsDragEndPoint: nil)
        #expect(typedIntoOwnWindow.consentDecision == .usersStep(reason: ScreenActionCoordinator.ownWindowHasKeyboardReason))
        #expect(typedIntoOwnWindow.consequentialEffect == nil)

        // Neither: ConsentPolicy judges the step as before.
        let neitherOwnWindow = coordinator(ownWindowAtAppKitPoints: [], ownWindowHasKeyboardFocus: false)
        for consentContext in [sendClickContext, typedSendContext] {
            let judgement = neitherOwnWindow.consentDecisionAndConsequentialEffect(
                for: consentContext, appKitTargetPoint: appKitTargetPoint, coreGraphicsDragEndPoint: nil
            )
            #expect(judgement.consentDecision == ConsentPolicy.evaluate(consentContext))
            #expect(judgement.consentDecision == .requiresExplicitConfirmation(reason: "this would send something"))
            #expect(judgement.consequentialEffect == .send)
        }
    }

    @Test func resolvesOwnWindowAndKeyboardBeforeApplyingConsentPolicy() async {
        let capture = FakeComputerUseScreen.capture(imageData: Data())
        let targetPixel = CGPoint(x: 200, y: 150)
        let targetPoint = GlobalCoordinateSpaceConversion.appKitPoint(
            fromCoreGraphicsGlobalPoint: capture.coreGraphicsGlobalPoint(fromScreenshotPixel: targetPixel)
        )
        let sendClick = CompanionScreenAction.click(screenshotPixel: targetPixel, label: "Send", screenNumber: nil)
        let screenActionCoordinator = coordinator(
            ownWindowAtAppKitPoints: [targetPoint],
            ownWindowHasKeyboardFocus: true
        )
        let coveredClick = await screenActionCoordinator.resolveSingleAction(
            sendClick, screenCaptures: [capture], userUtterance: "make the title bold",
            readElementFacts: { _ in nil }, frontmostApplicationBundleIdentifier: nil
        )
        #expect(coveredClick.consentDecision == .usersStep(reason: ScreenActionCoordinator.ownWindowCoversTargetReason))
        #expect(coveredClick.consequentialEffect == nil)

        let coveredTyping = await screenActionCoordinator.resolveSingleAction(
            .type(text: "hello"), screenCaptures: [capture], userUtterance: "type hello",
            readElementFacts: { _ in nil }, frontmostApplicationBundleIdentifier: nil
        )
        #expect(coveredTyping.consentDecision == .usersStep(reason: ScreenActionCoordinator.ownWindowHasKeyboardReason))

        screenActionCoordinator.ownWindowWouldReceivePointerEvent = { _ in false }
        screenActionCoordinator.ownWindowHasKeyboardFocus = { false }
        let uncoveredClick = await screenActionCoordinator.resolveSingleAction(
            sendClick, screenCaptures: [capture], userUtterance: "make the title bold",
            readElementFacts: { _ in nil }, frontmostApplicationBundleIdentifier: nil
        )
        #expect(uncoveredClick.consentDecision == .requiresExplicitConfirmation(reason: "this would send something"))
        #expect(uncoveredClick.consequentialEffect == .send)
    }

    @Test func checksForOwnWindowsAgainAfterResolvingAnAction() async {
        let capture = FakeComputerUseScreen.capture(imageData: Data())
        let click = CompanionScreenAction.click(screenshotPixel: CGPoint(x: 200, y: 150), label: nil, screenNumber: nil)
        let screenActionCoordinator = coordinator(ownWindowAtAppKitPoints: [], ownWindowHasKeyboardFocus: false)
        let resolved = await screenActionCoordinator.resolveSingleAction(
            click, screenCaptures: [capture], userUtterance: "click there",
            readElementFacts: { _ in nil }, frontmostApplicationBundleIdentifier: nil
        )
        #expect(screenActionCoordinator.ownWindowReasonForActionAboutToFire(resolved) == nil)
        screenActionCoordinator.ownWindowWouldReceivePointerEvent = { _ in true }
        #expect(
            screenActionCoordinator.ownWindowReasonForActionAboutToFire(resolved)
                == ScreenActionCoordinator.ownWindowCoversTargetReason
        )
    }

    @Test func skipsClickThroughWindowsWhenCheckingThePointerTarget() {
        let targetPoint = CGPoint(x: 40, y: 80)
        var searchedBelowWindowNumbers: [Int] = []
        let findsOwnWindow = ScreenActionCoordinator.defaultOwnWindowWouldReceivePointerEvent(
            atAppKitGlobalPoint: targetPoint,
            windowNumberAtPoint: { _, belowWindowNumber in
                searchedBelowWindowNumbers.append(belowWindowNumber)
                return belowWindowNumber == 0 ? 10 : 20
            },
            ownWindowIgnoresMouseEvents: { windowNumber in windowNumber == 10 }
        )
        #expect(findsOwnWindow)
        #expect(searchedBelowWindowNumbers == [0, 10])
        #expect(!ScreenActionCoordinator.defaultOwnWindowWouldReceivePointerEvent(
            atAppKitGlobalPoint: targetPoint,
            windowNumberAtPoint: { _, belowWindowNumber in belowWindowNumber == 0 ? 10 : 20 },
            ownWindowIgnoresMouseEvents: { windowNumber in windowNumber == 10 ? true : nil }
        ))
    }

    @Test func givesARecentClickTimeToTransferTheKeyboard() {
        let currentTime = Date(timeIntervalSinceReferenceDate: 100)
        let screenActionCoordinator = coordinator(ownWindowAtAppKitPoints: [], ownWindowHasKeyboardFocus: true)
        let type = CompanionScreenAction.type(text: "hello")
        let click = CompanionScreenAction.click(screenshotPixel: .zero, label: nil, screenNumber: nil)

        #expect(screenActionCoordinator.keyboardFocusSettleDelay(for: type, after: currentTime, now: currentTime) == 0.25)
        #expect(screenActionCoordinator.keyboardFocusSettleDelay(for: click, after: currentTime, now: currentTime) == nil)
        #expect(screenActionCoordinator.keyboardFocusSettleDelay(for: type, after: nil, now: currentTime) == nil)
        #expect(screenActionCoordinator.keyboardFocusSettleDelay(for: type, after: currentTime.addingTimeInterval(-1), now: currentTime) == nil)

        screenActionCoordinator.ownWindowHasKeyboardFocus = { false }
        #expect(screenActionCoordinator.keyboardFocusSettleDelay(for: type, after: currentTime, now: currentTime) == nil)
    }

}
