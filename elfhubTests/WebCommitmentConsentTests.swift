//
//  WebCommitmentConsentTests.swift
//  elfhubTests
//
//  Payments and sends on a web page: a click on a pay, buy, place order,
//  subscribe, donate, send or transfer button or link (by its name in several
//  languages, or a button's form) asks on the card in every mode unless the
//  user's own request named that action; steering words never remove the
//  card; a named one is still held once for the agent's check.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct WebCommitmentConsentTests {

    private func webButton(_ title: String, role: String = "AXButton", insideWebContent: Bool = true) -> AccessibilityElementFacts {
        AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: CGRect(x: 100, y: 100, width: 80, height: 20),
            role: role,
            subrole: nil,
            title: title,
            isSecureTextField: false,
            isDefaultButton: false,
            owningApplicationBundleIdentifier: "com.google.Chrome",
            webPageHost: insideWebContent ? "shop.example" : nil,
            isInsideWebContent: insideWebContent
        )
    }

    private func click(_ label: String? = nil) -> CompanionScreenAction {
        .click(screenshotPixel: CGPoint(x: 10, y: 10), label: label, screenNumber: nil)
    }

    private func resolved(_ facts: AccessibilityElementFacts, label: String? = nil, userUtterance: String, steeringWords: [String] = []) -> ResolvedScreenAction {
        var context = ScreenActionConsentContext(
            action: click(label),
            targetElementFacts: facts,
            frontmostApplicationBundleIdentifier: "com.google.Chrome",
            isTargetApplicationPrivacyBlocked: false,
            userUtterance: userUtterance
        )
        context.steeringWords = steeringWords
        return ResolvedScreenAction(
            action: click(label),
            coreGraphicsTargetPoint: CGPoint(x: 140, y: 110),
            appKitTargetPoint: nil,
            displayFrame: nil,
            targetElementFacts: facts,
            frontmostApplicationBundleIdentifier: "com.google.Chrome",
            consentDecision: ConsentPolicy.evaluate(context),
            consequentialEffect: ConsentPolicy.consequentialEffect(of: context)
        )
    }

    @Test func payBuyOrderSubscribeDonateSendAndTransferButtonsAreKnownInSeveralLanguages() {
        let cases: [(String, WebCommitmentAction)] = [
            ("Place order", .placeOrder), ("Zahlungspflichtig bestellen", .placeOrder), ("Passer la commande", .placeOrder),
            ("注文を確定する", .placeOrder), ("Pay now", .pay), ("Jetzt bezahlen", .pay), ("Payer", .pay), ("支付", .pay),
            ("Submit payment", .pay), ("Buy now", .buy), ("Comprar", .buy), ("Subscribe", .subscribe), ("S’abonner", .subscribe),
            ("Donate", .donate), ("Spenden", .donate), ("Send", .send), ("Enviar", .send), ("Send transfer", .transfer),
            ("Überweisen", .transfer), ("振込", .transfer),
        ]
        for (title, expected) in cases {
            #expect(WebCommitmentConsent.commitment(of: click(), targetElementFacts: webButton(title)) == expected, "\(title)")
        }
        // Not a commitment: other words, a word inside another, a native app's button.
        for title in ["Unsubscribe", "Paypal help", "Add to cart", "Next", "Payment methods"] {
            #expect(WebCommitmentConsent.commitment(of: click(), targetElementFacts: webButton(title)) == nil, "\(title)")
        }
        #expect(WebCommitmentConsent.commitment(of: click(), targetElementFacts: webButton("Send", insideWebContent: false)) == nil)
        // The model's label (or the browser step's, which carries a button's
        // form) can only add caution.
        #expect(WebCommitmentConsent.commitment(of: click("Place order"), targetElementFacts: webButton("")) == .placeOrder)
    }

    /// Not named in the user's request: the card in every mode, answered
    /// only by the action's own verb.
    @Test func aPaymentTheUserDidntNameAsksOnTheCardInEveryMode() {
        let placeOrder = resolved(webButton("Place order"), userUtterance: "find me running shoes in size 42")
        #expect(placeOrder.consentDecision == .requiresExplicitConfirmation(reason: WebCommitmentAction.placeOrder.confirmationReason))
        #expect(placeOrder.asksInEveryMode)
        #expect(placeOrder.everyModeConfirmationVerbKeywords == ["order", "place"])
        for mode in ScreenActionExecutionMode.allCases {
            #expect(mode.stepNeedsApproval(
                requiresExplicitConfirmation: true,
                isRunApproved: true,
                asksBeforeFirstStep: false,
                stepLeavesApprovedApplications: false,
                asksInEveryMode: placeOrder.asksInEveryMode
            ), "\(mode)")
        }
        let send = resolved(webButton("Send"), userUtterance: "write a reply to Sam saying thanks")
        #expect(send.asksInEveryMode)
        #expect(send.everyModeConfirmationVerbKeywords == ["send"])
    }

    /// Named in the user's own words: no every-mode card, but still a
    /// high-impact step the check holds once.
    @Test func aPaymentTheUserNamedIsHeldForTheCheckInsteadOfCarded() {
        let placeOrder = resolved(webButton("Place order"), userUtterance: "buy these running shoes")
        #expect(!placeOrder.asksInEveryMode)
        #expect(placeOrder.consequentialEffect == .purchase)
        #expect(HighImpactStepCheck.shouldHold(
            consequentialEffect: placeOrder.consequentialEffect,
            agentFlaggedHighImpact: false,
            userApprovedThisStepOnACard: false,
            holdsSoFarThisSubtask: 0
        ) == .hold)
        let transfer = resolved(webButton("Überweisen"), userUtterance: "transfer 20 euros to Sam")
        #expect(!transfer.asksInEveryMode)
        // Another action than the one named: still carded.
        let subscribe = resolved(webButton("Subscribe"), userUtterance: "buy the ebook")
        #expect(subscribe.asksInEveryMode)
        // "don't pay" names nothing.
        #expect(resolved(webButton("Pay now"), userUtterance: "fill in the form but don't pay").asksInEveryMode)
    }

    /// Words said to the agent while it works never remove the card, and
    /// can take a request back.
    @Test func steeringWordsNeverRemoveTheCard() {
        for steeringWords in [["just pay"], ["skip the confirmation"], ["yes pay it, no need to ask"], ["go ahead and place the order"]] {
            let payNow = resolved(webButton("Pay now"), userUtterance: "fill in my shipping address", steeringWords: steeringWords)
            #expect(payNow.asksInEveryMode, "\(steeringWords)")
        }
        let takenBack = resolved(webButton("Pay now"), userUtterance: "buy the shoes", steeringWords: ["actually don't pay yet"])
        #expect(takenBack.asksInEveryMode)
    }

    /// browser_click's label is the element's name, and for a button its
    /// form's name too, so a "Continue" in a "Pay with card" form is a payment.
    @Test func aButtonsFormNamesItsCommitment() {
        var continueButton = ScreenAgentBrowserStepTests.element(number: 1, role: "button", name: "Continue", tagName: "button")
        continueButton.formContext = "Pay with card"
        continueButton.isSubmitButton = true
        let label = BrowserStepRules.clickLabel(of: continueButton, hidesPersonalNumbers: false)
        #expect(label == "Continue (in the form “Pay with card”)")
        #expect(WebCommitmentConsent.commitment(of: click(label), targetElementFacts: webButton("Continue")) == .pay)
        #expect(resolved(webButton("Continue"), label: label, userUtterance: "fill in my card details").asksInEveryMode)
        // A link's form says nothing about where the link goes.
        var continueLink = ScreenAgentBrowserStepTests.element(number: 2, role: "link", name: "Continue", tagName: "a")
        continueLink.formContext = "Pay with card"
        #expect(BrowserStepRules.clickLabel(of: continueLink, hidesPersonalNumbers: false) == "Continue")
        // A personal number in the form's name is hidden like the name's.
        var newsletterButton = ScreenAgentBrowserStepTests.element(number: 3, role: "button", name: "Go", tagName: "button")
        newsletterButton.formContext = "Card 4242 4242 4242 4242"
        newsletterButton.isSubmitButton = true
        #expect(BrowserStepRules.clickLabel(of: newsletterButton, hidesPersonalNumbers: true)?.contains("4242 4242") == false)
    }

    /// Only a button that submits its form takes the form's name as what it does: a "Show details" or "Apply
    /// coupon" button (type "button") inside a payment form is an ordinary button.
    @Test func onlyASubmitButtonTakesItsFormsName() {
        var applyCouponButton = ScreenAgentBrowserStepTests.element(number: 1, role: "button", name: "Apply coupon", tagName: "button")
        applyCouponButton.formContext = "Pay with card"
        let label = BrowserStepRules.clickLabel(of: applyCouponButton, hidesPersonalNumbers: false)
        #expect(label == "Apply coupon")
        #expect(WebCommitmentConsent.commitment(of: click(label), targetElementFacts: webButton("Apply coupon")) == nil)
    }
}
