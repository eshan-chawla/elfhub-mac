//
//  ElementActionTests.swift
//  elfhubTests
//
//  press_control and set_text: a control of the run's app pressed or
//  filled through Accessibility alone (fake elements here, never a real
//  app), refused in web content, browsers and for a changed control, a
//  password field the user's step, and consent judged in the element's
//  own app rather than the app in front.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElementActionTests {

    static let notes = ComputerUseRunApplication(processIdentifier: 502, bundleIdentifier: "com.apple.Notes", name: "Notes")
    static let mail = ComputerUseRunApplication(processIdentifier: 501, bundleIdentifier: "com.apple.mail", name: "Mail")
    static let safari = ComputerUseRunApplication(processIdentifier: 503, bundleIdentifier: "com.apple.Safari", name: "Safari")

    private func registered(
        title: String?,
        role: String = "AXButton",
        application: ComputerUseRunApplication = notes,
        isInWebContent: Bool = false,
        liveTitle: String?? = nil,
        isSecureTextField: Bool = false
    ) -> (AccessibilityRegisteredElement, FakeActionableElement) {
        let handle = FakeActionableElement(facts: FakeActionableElement.facts(
            role: role,
            title: liveTitle ?? title,
            bundleIdentifier: application.bundleIdentifier ?? "",
            isSecureTextField: isSecureTextField,
            isInsideWebContent: isInWebContent
        ))
        let element = AccessibilityRegisteredElement(
            element: AccessibilitySnapshotElement(
                role: role,
                title: title,
                value: nil,
                frameInCoreGraphicsGlobalCoordinates: CGRect(x: 100, y: 100, width: 60, height: 20),
                isEnabled: true,
                isSecureTextField: isSecureTextField
            ),
            application: application,
            isInWebContent: isInWebContent,
            handle: handle
        )
        return (element, handle)
    }

    private func resolve(
        _ action: CompanionScreenAction,
        _ registeredElement: AccessibilityRegisteredElement,
        userUtterance: String = "tidy up my notes",
        isSecureEventInputActive: Bool = false
    ) -> ElementActionResolution {
        ScreenActionCoordinator.resolveElementAction(
            action,
            registeredElement: registeredElement,
            liveFacts: registeredElement.handle.currentFacts(),
            userUtterance: userUtterance,
            isSecureEventInputActive: isSecureEventInputActive,
            isApplicationPrivacyBlocked: { _ in false },
            isWebsitePrivate: { _ in false }
        )
    }

    @Test func pressingAControlNeverMovesThePointer() async throws {
        let (element, handle) = registered(title: "Bold")
        guard case let .resolved(resolvedAction) = resolve(.pressElement(identifier: "c3", title: "Bold"), element) else {
            Issue.record("a plain press should resolve")
            return
        }
        // No point anywhere: nothing for a pointer preview or a click.
        #expect(resolvedAction.coreGraphicsTargetPoint == nil)
        #expect(resolvedAction.appKitTargetPoint == nil)
        #expect(resolvedAction.consentDecision == .proceedWithPreview)
        #expect(resolvedAction.elementHandle === handle)
        let delivery = await ScreenActionCoordinator.deliverElementAction(.pressElement(identifier: "c3", title: "Bold"), to: handle, isSecureEventInputActive: false)
        #expect(delivery.performed)
        #expect(handle.pressCount == 1)
        #expect(handle.textValuesSet.isEmpty)
        // The tool is read from its arguments.
        let call = LanguageModelToolCall(toolCallIdentifier: "p", toolName: GuidanceToolDefinitions.pressControlToolName, argumentsJSON: #"{"id":"[C3]"}"#)
        #expect(ComputerUseToolCallTranslator.command(for: call, convention: .imagePixels, sentImageSize: CGSize(width: 1280, height: 800))
                == .act(.pressElement(identifier: "c3", title: nil), repeatCount: 1))
        #expect(ComputerUseToolCallTranslator.isComputerUseCall(call))
    }

    @Test func setTextNeverTypesKeys() async {
        let (element, handle) = registered(title: "Subject", role: "AXTextField")
        let action = CompanionScreenAction.setElementText(identifier: "c4", text: "Quarterly numbers")
        guard case .resolved = resolve(action, element) else {
            Issue.record("a text field should resolve")
            return
        }
        let delivery = await ScreenActionCoordinator.deliverElementAction(action, to: handle, isSecureEventInputActive: false)
        #expect(delivery.performed)
        #expect(handle.textValuesSet == ["Quarterly numbers"])
        #expect(handle.pressCount == 0)
        // Under Secure Event Input at the moment of setting: nothing is set.
        let refusedDelivery = await ScreenActionCoordinator.deliverElementAction(action, to: handle, isSecureEventInputActive: true)
        #expect(!refusedDelivery.performed)
        #expect(refusedDelivery.refusal != nil)
        #expect(handle.textValuesSet.count == 1)
        // The trace and history keep its length only.
        #expect(ComputerUseRunTraceStep.recordLineWithoutTypedText(of: action) == "set the text of [c4] to 17 characters")
        #expect(ComputerUseRunTraceStep.typedCharacterCount(of: action) == 17)
        // A control that takes no text is refused.
        let (button, _) = registered(title: "Send")
        guard case .refused = resolve(action, button) else {
            Issue.record("set_text on a button should be refused")
            return
        }
    }

    @Test func webContentIsRefusedWithAPointerToClickElement() {
        let (pageLink, _) = registered(title: "Unsubscribe", role: "AXLink", application: Self.mail, isInWebContent: true)
        guard case let .refused(reason) = resolve(.pressElement(identifier: "c9", title: "Unsubscribe"), pageLink) else {
            Issue.record("web content should be refused")
            return
        }
        #expect(reason.contains("click_element"))
        // A browser's own controls are refused too.
        let (reloadButton, _) = registered(title: "Reload", application: Self.safari)
        guard case let .refused(browserReason) = resolve(.pressElement(identifier: "c2", title: "Reload"), reloadButton) else {
            Issue.record("a browser should be refused")
            return
        }
        #expect(browserReason.contains("click_element"))
    }

    @Test func aSecureFieldIsTheUsersStep() {
        let (passwordField, _) = registered(title: "Password", role: "AXTextField", isSecureTextField: true)
        guard case let .resolved(resolvedAction) = resolve(.setElementText(identifier: "c5", text: "hunter2"), passwordField),
              case .usersStep = resolvedAction.consentDecision else {
            Issue.record("a password field should be the user's step")
            return
        }
        // Secure Event Input on: set_text is the user's step too.
        let (plainField, _) = registered(title: "Name", role: "AXTextField")
        guard case let .resolved(underSecureInput) = resolve(.setElementText(identifier: "c6", text: "Sam"), plainField, isSecureEventInputActive: true),
              case .usersStep = underSecureInput.consentDecision else {
            Issue.record("set_text under Secure Event Input should be the user's step")
            return
        }
        // A private app is the user's step.
        let (mailButton, _) = registered(title: "Flag", application: Self.mail)
        let blockedResolution = ScreenActionCoordinator.resolveElementAction(
            .pressElement(identifier: "c1", title: "Flag"),
            registeredElement: mailButton,
            liveFacts: mailButton.handle.currentFacts(),
            userUtterance: "flag it",
            isSecureEventInputActive: false,
            isApplicationPrivacyBlocked: { $0 == "com.apple.mail" },
            isWebsitePrivate: { _ in false }
        )
        guard case let .resolved(blockedAction) = blockedResolution, case .usersStep = blockedAction.consentDecision else {
            Issue.record("a private app should be the user's step")
            return
        }
    }

    /// Mail in the background, Notes in front: a press in Mail is judged
    /// in Mail.
    @Test func consentIsJudgedByTheElementsAppNotTheFrontApp() {
        let (sendButton, _) = registered(title: "Send", application: Self.mail)
        guard case let .resolved(sendPress) = resolve(.pressElement(identifier: "c8", title: "Send"), sendButton),
              case .requiresExplicitConfirmation = sendPress.consentDecision else {
            Issue.record("a Send press the user didn't ask for should need confirmation")
            return
        }
        #expect(sendPress.frontmostApplicationBundleIdentifier == "com.apple.mail")
        #expect(sendPress.consequentialEffect == .send)
        // Any press in Mail (where actions can send) asks; the same press in Notes doesn't.
        let (flagInMail, _) = registered(title: "Format", application: Self.mail)
        guard case let .resolved(mailPress) = resolve(.pressElement(identifier: "c1", title: "Format"), flagInMail),
              case .requiresExplicitConfirmation = mailPress.consentDecision else {
            Issue.record("a press in Mail should ask")
            return
        }
        let (formatInNotes, _) = registered(title: "Format", application: Self.notes)
        guard case let .resolved(notesPress) = resolve(.pressElement(identifier: "c2", title: "Format"), formatInNotes) else {
            Issue.record("a press in Notes should resolve")
            return
        }
        #expect(notesPress.consentDecision == .proceedWithPreview)
    }

    /// "Don't Save" in a save sheet throws the user's changes away: pressed
    /// on a dialog of an app behind the user's, it is a delete the user
    /// didn't ask for, so it asks — as Discard and Move to Trash do.
    @Test func dontSaveOnABackgroundDialogIsADelete() {
        let textEdit = ComputerUseRunApplication(processIdentifier: 504, bundleIdentifier: "com.apple.TextEdit", name: "TextEdit")
        for buttonTitle in ["Don’t Save", "Don't Save", "Do not save", "Discard", "Delete Draft", "Move to Trash"] {
            let (dialogButton, _) = registered(title: buttonTitle, application: textEdit)
            guard case let .resolved(press) = resolve(.pressElement(identifier: "c7", title: buttonTitle), dialogButton, userUtterance: "close the report"),
                  case .requiresExplicitConfirmation = press.consentDecision else {
                Issue.record("pressing \(buttonTitle) should ask")
                continue
            }
            #expect(press.consequentialEffect == .delete, "\(buttonTitle)")
        }
        // "Save" itself isn't one.
        let (saveButton, _) = registered(title: "Save", application: textEdit)
        guard case let .resolved(savePress) = resolve(.pressElement(identifier: "c8", title: "Save"), saveButton, userUtterance: "close the report") else {
            Issue.record("Save should resolve")
            return
        }
        #expect(savePress.consequentialEffect == nil)
    }

    /// Approval is bound to the control shown on the card: the same
    /// element, role and title (an empty title too) when it fires.
    @Test func aControlThatChangedWhileTheCardWaitedIsNotPressed() async throws {
        let (untitledButton, handle) = registered(title: nil, application: Self.mail)
        handle.facts = FakeActionableElement.facts(role: "AXButton", title: nil, bundleIdentifier: "com.apple.mail")
        guard case let .resolved(shownOnTheCard) = resolve(.pressElement(identifier: "c4", title: nil), untitledButton) else {
            Issue.record("an untitled button should resolve")
            return
        }
        #expect(shownOnTheCard.targetsSameElement(as: shownOnTheCard))
        // The same control now says "Delete": not what was shown.
        handle.facts = FakeActionableElement.facts(role: "AXButton", title: "Delete", bundleIdentifier: "com.apple.mail")
        guard case let .resolved(nowRetitled) = resolve(.pressElement(identifier: "c4", title: nil), untitledButton) else {
            Issue.record("a listed control without a title isn't refused as changed")
            return
        }
        #expect(!nowRetitled.targetsSameElement(as: shownOnTheCard))
        // Another control with the same (empty) title and role isn't it either.
        let (otherButton, _) = registered(title: nil, application: Self.mail, liveTitle: .some(nil))
        guard case let .resolved(otherControl) = resolve(.pressElement(identifier: "c5", title: nil), otherButton) else {
            Issue.record("another untitled button should resolve")
            return
        }
        #expect(!otherControl.targetsSameElement(as: shownOnTheCard))

        // Through the card: the control changes while it waits, and nothing is pressed.
        handle.facts = FakeActionableElement.facts(role: "AXButton", title: nil, bundleIdentifier: "com.apple.mail")
        let screenActionCoordinator = ScreenActionCoordinator.withThrowawayPreferences()
        screenActionCoordinator.setActionModeEnabled(true)
        screenActionCoordinator.hasAccessibilityPermission = { true }
        let turnToken = screenActionCoordinator.beginTurn()
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        let stepTask = Task { @MainActor in
            await screenActionCoordinator.performActionInComputerUseRun(
                .pressElement(identifier: "c4", title: nil),
                screenCapture: FakeComputerUseScreen.capture(imageData: Data()),
                userUtterance: "tidy up my inbox",
                turnToken: turnToken,
                runApproval: ComputerUseRunApproval(),
                stepDescription: "press the control",
                registeredElement: untitledButton
            )
        }
        for _ in 0..<200 where screenActionCoordinator.pendingConsent == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(screenActionCoordinator.pendingConsent != nil)
        handle.facts = FakeActionableElement.facts(role: "AXButton", title: "Delete", bundleIdentifier: "com.apple.mail")
        screenActionCoordinator.confirmPendingActions()
        let performance = await stepTask.value
        guard case let .notPerformed(reason) = performance.outcome else {
            Issue.record("a control that changed under the card should not be pressed, not \(performance.outcome)")
            return
        }
        #expect(reason.contains("changed"))
        #expect(handle.pressCount == 0)
    }

    @Test func aStaleElementIsRefused() async {
        // Listed as "Save", now "Delete": nothing is done.
        let (changedButton, handle) = registered(title: "Save", liveTitle: "Delete")
        guard case let .refused(reason) = resolve(.pressElement(identifier: "c3", title: "Save"), changedButton) else {
            Issue.record("a changed control should be refused")
            return
        }
        #expect(reason.contains("changed"))
        #expect(handle.pressCount == 0)
        // Gone: refused too.
        let (goneButton, goneHandle) = registered(title: "Save")
        goneHandle.facts = nil
        guard case .refused = resolve(.pressElement(identifier: "c3", title: "Save"), goneButton) else {
            Issue.record("a control that's gone should be refused")
            return
        }
        // An id that isn't in the latest list never reaches the gate.
        let screen = FakeComputerUseScreen()
        let session = ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
        let stepResult = await session.runStep([LanguageModelToolCall(toolCallIdentifier: "p", toolName: GuidanceToolDefinitions.pressControlToolName, argumentsJSON: #"{"id":"c99"}"#)])
        #expect(screen.performedActions.isEmpty)
        let resultTexts = stepResult.resultBlocks.compactMap { resultBlock -> String? in
            if case let .computerToolResult(toolResult) = resultBlock { return toolResult.resultText }
            return nil
        }
        #expect(resultTexts.first?.contains("isn't in the latest controls list") == true)
    }
}
