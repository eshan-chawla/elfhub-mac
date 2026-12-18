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
        resolved(click(label), on: facts, userUtterance: userUtterance, steeringWords: steeringWords)
    }

    private func resolved(_ action: CompanionScreenAction, on facts: AccessibilityElementFacts, userUtterance: String, steeringWords: [String] = []) -> ResolvedScreenAction {
        var context = ScreenActionConsentContext(
            action: action,
            targetElementFacts: facts,
            frontmostApplicationBundleIdentifier: "com.google.Chrome",
            isTargetApplicationPrivacyBlocked: false,
            userUtterance: userUtterance
        )
        context.steeringWords = steeringWords
        return ResolvedScreenAction(
            action: action,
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

    /// A text field on a page, with what the browser outline said about it (WebPageControlFacts).
    private func webField(_ title: String, formSubmitName: String? = nil, formContext: String? = nil, role: String = "AXTextField") -> AccessibilityElementFacts {
        var facts = webButton(title, role: role)
        facts.webControlFromTheOutline = WebPageControlFacts.Control(
            frameInCoreGraphicsGlobalCoordinates: nil, role: "textbox", name: title, sensitiveField: nil,
            formContext: formContext, isSubmitButton: false, formSubmitName: formSubmitName, hasPriceNearby: false
        )
        return facts
    }

    /// Return or Space on a focused button presses it, so it's judged as a click on that button; Return in a field
    /// of a form presses the form's default button (its name, else its part of the form). Every-mode card alike.
    @Test func returnOrSpaceIsJudgedAsPressingWhatItWouldPress() {
        for keyName in ["return", "enter", "space"] {
            #expect(WebCommitmentConsent.commitment(of: .key(comboString: keyName), targetElementFacts: webButton("Place order")) == .placeOrder, "\(keyName)")
            let placeOrder = resolved(.key(comboString: keyName), on: webButton("Place order"), userUtterance: "find me running shoes in size 42")
            #expect(placeOrder.asksInEveryMode, "\(keyName)")
            #expect(placeOrder.consequentialEffect == .purchase, "\(keyName)")
        }
        let couponField = webField("Coupon code", formSubmitName: "Pay now", formContext: "Payment")
        #expect(WebCommitmentConsent.commitment(of: .key(comboString: "return"), targetElementFacts: couponField) == .pay)
        #expect(WebCommitmentConsent.commitment(of: .type(text: "SAVE10\n"), targetElementFacts: couponField) == .pay)
        #expect(resolved(.key(comboString: "return"), on: couponField, userUtterance: "apply the coupon SAVE10").asksInEveryMode)
        // Space in a field types a space; typing without a new line submits nothing.
        #expect(WebCommitmentConsent.commitment(of: .key(comboString: "space"), targetElementFacts: couponField) == nil)
        #expect(WebCommitmentConsent.commitment(of: .type(text: "SAVE10"), targetElementFacts: couponField) == nil)
        // A form known only by its part's name.
        #expect(WebCommitmentConsent.commitment(of: .key(comboString: "return"), targetElementFacts: webField("Name on card", formContext: "Pay with card")) == .pay)
        // A search form, a field the outline doesn't know, and a text area (Return there is a new line) commit nothing.
        #expect(WebCommitmentConsent.commitment(of: .key(comboString: "return"), targetElementFacts: webField("Search", formSubmitName: "Search")) == nil)
        #expect(WebCommitmentConsent.commitment(of: .key(comboString: "return"), targetElementFacts: webButton("Coupon code", role: "AXTextField")) == nil)
        #expect(WebCommitmentConsent.commitment(of: .key(comboString: "return"), targetElementFacts: webField("Notes", formSubmitName: "Pay now", role: "AXTextArea")) == nil)
        // The user named the purchase: no every-mode card, still held for the check.
        let named = resolved(.key(comboString: "return"), on: couponField, userUtterance: "buy the shoes with coupon SAVE10")
        #expect(!named.asksInEveryMode)
        #expect(named.consequentialEffect == .purchase)
    }

    /// A pointer click (by screen point, not number) gets a submit button's part of the form from the outline too.
    @Test func aPointerClickGetsASubmitButtonsFormFromTheOutline() {
        func continueButton(isSubmitButton: Bool) -> AccessibilityElementFacts {
            var facts = webButton("Continue")
            facts.webControlFromTheOutline = WebPageControlFacts.Control(
                frameInCoreGraphicsGlobalCoordinates: nil, role: "button", name: "Continue", sensitiveField: nil,
                formContext: "Pay with card", isSubmitButton: isSubmitButton, formSubmitName: nil, hasPriceNearby: false
            )
            return facts
        }
        #expect(WebCommitmentConsent.commitment(of: click(), targetElementFacts: continueButton(isSubmitButton: true)) == .pay)
        #expect(WebCommitmentConsent.commitment(of: click(), targetElementFacts: continueButton(isSubmitButton: false)) == nil)
    }

    private func webControl(_ title: String, role: String = "AXButton", formContext: String? = nil, isSubmitButton: Bool = false,
                            hasPriceNearby: Bool = false, pageHasPaymentContext: Bool? = false) -> AccessibilityElementFacts {
        var facts = webButton(title, role: role)
        facts.webPageHasPaymentContext = pageHasPaymentContext
        if pageHasPaymentContext != nil {
            facts.webControlFromTheOutline = WebPageControlFacts.Control(
                frameInCoreGraphicsGlobalCoordinates: nil, role: role == "AXLink" ? "link" : "button", name: title, sensitiveField: nil,
                formContext: formContext, isSubmitButton: isSubmitButton, formSubmitName: nil, hasPriceNearby: hasPriceNearby
            )
        }
        return facts
    }

    private func commitment(_ facts: AccessibilityElementFacts) -> WebCommitmentAction? {
        WebCommitmentConsent.commitment(of: click(), targetElementFacts: facts)
    }

    /// More buttons that commit: a bare "Order" button, booking and reserving, "Checkout", and pay, buy and order in
    /// Korean, Russian, Polish and Arabic.
    @Test func moreCommitmentWordsAreKnown() {
        let cases: [(String, WebCommitmentAction)] = [
            ("Order", .placeOrder), ("Checkout", .placeOrder), ("Proceed to checkout", .placeOrder), ("Complete purchase", .buy),
            ("Book", .book), ("Book now", .book), ("Reserve", .book), ("Confirm reservation", .book), ("Jetzt buchen", .book),
            ("Réserver", .book), ("予約する", .book),
            ("결제하기", .pay), ("구매하기", .buy), ("주문하기", .placeOrder),
            ("Оплатить", .pay), ("Купить", .buy), ("Оформить заказ", .placeOrder),
            ("Zapłać", .pay), ("Kup teraz", .buy), ("Zamów", .placeOrder),
            ("ادفع الآن", .pay), ("اشتر الآن", .buy), ("اطلب الآن", .placeOrder),
        ]
        for (title, expected) in cases {
            #expect(commitment(webButton(title)) == expected, "\(title)")
        }
        // "Order" alone counts only as a button; a link of that name is a page's menu.
        #expect(commitment(webButton("Order", role: "AXLink")) == nil)
        #expect(WebCommitmentAction.book.effect == .purchase)
        #expect(WebCommitmentAction.book.confirmationVerbKeywords == ["book", "reserve"])
    }

    /// Codes, histories and statuses aren't commitments, and a word with no accent doesn't match one with
    /// ("dona" isn't "Doña").
    @Test func ordinaryButtonsWithCommitmentWordsArent() {
        for title in ["Send code", "Send verification code", "Resend code", "Send me a code", "Purchase history", "Order history",
                      "Order status", "Track your order", "주문 내역", "Doña Ana", "Señora Doña"] {
            #expect(commitment(webButton(title)) == nil, "\(title)")
        }
        #expect(commitment(webButton("Dona ahora")) == .donate)
    }

    /// "Subscribe" and "Transfer" commit money only with money around them: a price next to the button or a
    /// payment form or frame on the page (a channel's free Subscribe is ordinary, as is a file transfer). With no
    /// outline of the page known, they ask, the cautious reading.
    @Test func subscribeAndTransferCountOnlyWithMoneyAround() {
        #expect(commitment(webControl("Subscribe")) == nil)
        #expect(commitment(webControl("Subscribe", hasPriceNearby: true)) == .subscribe)
        #expect(commitment(webControl("Subscribe", pageHasPaymentContext: true)) == .subscribe)
        #expect(commitment(webControl("Subscribe for $9.99/month")) == .subscribe)
        #expect(commitment(webControl("Subscribe", pageHasPaymentContext: nil)) == .subscribe)
        #expect(commitment(webControl("Transfer")) == nil)
        #expect(commitment(webControl("Transfer", pageHasPaymentContext: true)) == .transfer)
        #expect(commitment(webControl("Transfer $20")) == .transfer)
        // Words that only mean moving money always count.
        #expect(commitment(webControl("Überweisen")) == .transfer)
        #expect(commitment(webControl("Send money")) == .transfer)
    }

    /// "Confirm" commits only in a checkout or payment part of a form (any button there, submit or not).
    @Test func confirmCountsOnlyInACheckoutOrPaymentForm() {
        #expect(commitment(webControl("Confirm", formContext: "Pay with card")) == .pay)
        #expect(commitment(webControl("Confirm", formContext: "Checkout")) == .placeOrder)
        #expect(commitment(webControl("Bestätigen", formContext: "Zahlung")) == .pay)
        #expect(commitment(webControl("Confirm", formContext: "Newsletter")) == nil)
        #expect(commitment(webControl("Confirm")) == nil)
        #expect(commitment(webButton("Confirm")) == nil)
    }
}
