//
//  WebPageControlFactsTests.swift
//  elfhubTests
//
//  The browser outline's controls kept for the screen agent's pointer
//  steps: matched to Accessibility's element by site and place on screen
//  (a secret field also by name), and typing into a field the outline
//  called secret at a screen point is the user's step through the real
//  coordinator, as filling it by number is.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct WebPageControlFactsTests {

    private static let cardFieldScreenFrame = CGRect(x: 100, y: 320, width: 200, height: 20)

    private static func pageFacts() -> WebPageControlFacts {
        WebPageControlFacts(
            outline: ScreenAgentBrowserStepTests.outline(),
            webAreaFrameInCoreGraphicsGlobalCoordinates: ScreenAgentBrowserStepTests.webAreaFrame
        )
    }

    private static func focusedField(title: String, frame: CGRect, host: String = ScreenAgentBrowserStepTests.shopHost) -> AccessibilityElementFacts {
        AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: frame,
            role: "AXTextField",
            subrole: nil,
            title: title,
            isSecureTextField: false,
            isDefaultButton: false,
            owningApplicationBundleIdentifier: ScreenAgentBrowserStepTests.chrome,
            webPageHost: host,
            isInsideWebContent: true
        )
    }

    private static func coordinator() -> ScreenActionCoordinator {
        let coordinator = ScreenActionCoordinator(wakeGuard: FakeComputerUseWakeGuard())
        coordinator.ownWindowWouldReceivePointerEvent = { _ in false }
        coordinator.ownWindowHasKeyboardFocus = { false }
        coordinator.isSecureEventInputActive = { false }
        coordinator.isWebsitePrivate = { _ in false }
        return coordinator
    }

    private static func resolveTyping(_ coordinator: ScreenActionCoordinator, into focusedFacts: AccessibilityElementFacts) async -> ResolvedScreenAction {
        await coordinator.resolveSingleAction(
            .type(text: "4242 4242 4242 4242"),
            screenCaptures: [FakeComputerUseScreen.capture(imageData: Data())],
            userUtterance: "check out with my saved address",
            readElementFacts: { _ in focusedFacts },
            frontmostApplicationBundleIdentifier: ScreenAgentBrowserStepTests.chrome
        )
    }

    @Test func typingIntoAFieldTheOutlineCalledSecretIsTheUsersStep() async {
        let coordinator = Self.coordinator()
        let cardField = Self.focusedField(title: "Card number", frame: Self.cardFieldScreenFrame)
        // No outline known: Accessibility alone can't tell a card field.
        let withoutOutline = await Self.resolveTyping(coordinator, into: cardField)
        #expect(withoutOutline.consentDecision != .usersStep(reason: BrowserStepRules.sensitiveFieldUsersStepReason(.card)))

        coordinator.webPageControlFactsForPointerSteps = Self.pageFacts()
        let atItsPlace = await Self.resolveTyping(coordinator, into: cardField)
        #expect(atItsPlace.consentDecision == .usersStep(reason: BrowserStepRules.sensitiveFieldUsersStepReason(.card)))
        // Scrolled since the outline: still known by its name.
        let scrolled = await Self.resolveTyping(coordinator, into: Self.focusedField(title: "Card number", frame: CGRect(x: 100, y: 120, width: 200, height: 20)))
        #expect(scrolled.consentDecision == .usersStep(reason: BrowserStepRules.sensitiveFieldUsersStepReason(.card)))
        // The email field next to it is an ordinary field; another site's "Card number" isn't the outline's.
        let emailField = await Self.resolveTyping(coordinator, into: Self.focusedField(title: "Email", frame: CGRect(x: 100, y: 260, width: 200, height: 20)))
        #expect(emailField.consentDecision != .usersStep(reason: BrowserStepRules.sensitiveFieldUsersStepReason(.card)))
        let otherSite = await Self.resolveTyping(coordinator, into: Self.focusedField(title: "Card number", frame: Self.cardFieldScreenFrame, host: "other.example"))
        #expect(otherSite.consentDecision != .usersStep(reason: BrowserStepRules.sensitiveFieldUsersStepReason(.card)))

        // A new run starts with no outline known.
        let runIdentifier = coordinator.beginComputerUseRun()
        coordinator.finishComputerUseRun(runIdentifier, didTryToAct: false)
        #expect(coordinator.webPageControlFactsForPointerSteps == nil)
    }

    @Test func aControlIsMatchedBySiteAndPlace() {
        let pageFacts = Self.pageFacts()
        #expect(pageFacts.control(matching: Self.focusedField(title: "", frame: Self.cardFieldScreenFrame))?.name == "Card number")
        #expect(pageFacts.control(matching: Self.focusedField(title: "Card number", frame: .zero))?.sensitiveField == .card)
        #expect(pageFacts.control(matching: Self.focusedField(title: "Nickname", frame: CGRect(x: 600, y: 600, width: 50, height: 20))) == nil)
    }

    /// Through the coordinator: Return in a checkout form's field, matched to the outline's field, asks on the card in
    /// every mode; the same Return with no outline known is an ordinary key.
    @Test func returnInACheckoutFormsFieldAsksOnTheCardThroughTheCoordinator() async {
        var checkoutOutline = ScreenAgentBrowserStepTests.outline()
        var elements = checkoutOutline.elements
        elements[1].formContext = "Payment"
        elements[1].formSubmitName = "Pay now"
        checkoutOutline = BrowserLaneNumberedOutline(
            connectionIdentifier: checkoutOutline.connectionIdentifier, pageHost: checkoutOutline.pageHost, pageAddress: checkoutOutline.pageAddress,
            pageTitle: checkoutOutline.pageTitle, headings: checkoutOutline.headings, elements: elements, isTruncated: false,
            viewportSizeInCSSPixels: checkoutOutline.viewportSizeInCSSPixels, outlineToken: checkoutOutline.outlineToken,
            documentToken: checkoutOutline.documentToken
        )
        let coordinator = Self.coordinator()
        let emailField = Self.focusedField(title: "Email", frame: CGRect(x: 100, y: 260, width: 200, height: 20))
        func pressReturn() async -> ResolvedScreenAction {
            await coordinator.resolveSingleAction(
                .key(comboString: "return"),
                screenCaptures: [FakeComputerUseScreen.capture(imageData: Data())],
                userUtterance: "fill in my email",
                readElementFacts: { _ in emailField },
                frontmostApplicationBundleIdentifier: ScreenAgentBrowserStepTests.chrome
            )
        }
        #expect(await !pressReturn().asksInEveryMode)
        coordinator.webPageControlFactsForPointerSteps = WebPageControlFacts(
            outline: checkoutOutline,
            webAreaFrameInCoreGraphicsGlobalCoordinates: ScreenAgentBrowserStepTests.webAreaFrame
        )
        let withOutline = await pressReturn()
        #expect(withOutline.asksInEveryMode)
        #expect(withOutline.consentDecision == .requiresExplicitConfirmation(reason: WebCommitmentAction.pay.confirmationReason))
    }
}
