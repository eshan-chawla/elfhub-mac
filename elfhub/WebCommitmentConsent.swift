//
//  WebCommitmentConsent.swift
//  elfhub
//
//  A web page's buttons and links that commit money or a message: pay, buy,
//  place an order, subscribe, donate, send, transfer. They are known by their
//  own name, or a button by its form's name, in several languages. A click on
//  one asks on the card in every mode ("allow everything" included) unless
//  the user's own request named that action; words said to the screen agent
//  while it works never do ("just pay" changes nothing), they can only take
//  a request back ("don't pay"). When the request named it, it is still a
//  high-impact step (held once for the agent to check).
//

import Foundation

nonisolated enum WebCommitmentAction: String, CaseIterable, Sendable {
    case transfer
    case donate
    case subscribe
    case placeOrder
    case pay
    case buy
    case send

    /// The effect the high-impact check and the card's spoken yes use.
    var effect: ConsentSensitiveEffect {
        self == .send ? .send : .purchase
    }

    /// Words on the button or link (or a button's form), several languages.
    /// Matched after folding case and accents: whole words in alphabetic
    /// scripts, anywhere in the text in scripts without spaces.
    var targetWords: [String] {
        switch self {
        case .transfer:
            return ["transfer", "transfer money", "confirm transfer", "send transfer", "wire",
                    "überweisen", "überweisung", "virement", "transferir", "transferencia", "transferência", "bonifico",
                    "trasferisci", "overmaken", "overboeken", "振込", "送金", "转账", "轉帳", "ट्रांसफर"]
        case .donate:
            return ["donate", "donate now", "give now", "spenden", "jetzt spenden", "faire un don", "donner", "donar", "dona",
                    "doneren", "doar", "寄付", "捐款", "捐赠", "捐贈", "दान"]
        case .subscribe:
            return ["subscribe", "subscribe now", "start subscription", "start membership", "abonnieren", "abo abschließen",
                    "s'abonner", "abonner", "suscribirse", "suscribirme", "abbonati", "abbonarsi", "abonneren", "assinar",
                    "定期購入", "订阅", "訂閱", "सदस्यता लें"]
        case .placeOrder:
            return ["place order", "place your order", "order now", "complete order", "submit order", "confirm order",
                    "bestellen", "jetzt bestellen", "zahlungspflichtig bestellen", "kaufen und bestellen", "bestellung abschicken",
                    "commander", "passer la commande", "valider la commande", "realizar pedido", "hacer pedido",
                    "confirmar pedido", "finalizar pedido", "fazer pedido", "ordina", "conferma ordine", "bestelling plaatsen",
                    "注文する", "注文を確定", "下单", "下單", "提交订单", "提交訂單", "ऑर्डर करें"]
        case .pay:
            return ["pay", "pay now", "submit payment", "complete payment", "make payment", "confirm payment",
                    "bezahlen", "jetzt bezahlen", "zahlen", "payer", "pagar", "paga", "pagare", "betalen", "afrekenen",
                    "支払う", "支払い", "お支払い", "支付", "付款", "भुगतान"]
        case .buy:
            return ["buy", "buy now", "purchase", "complete purchase", "confirm purchase",
                    "kaufen", "jetzt kaufen", "acheter", "comprar", "acquista", "compra", "kopen", "购买", "購買", "購入", "खरीदें"]
        case .send:
            return ["send", "send now", "send money", "senden", "absenden", "envoyer", "enviar", "invia", "verzenden",
                    "versturen", "送信", "发送", "發送", "भेजें"]
        }
    }

    /// Words in the user's own request that name this action. Buying,
    /// ordering and paying are one purchase: "buy the shoes" names the
    /// "Place order" and "Pay now" that finish it.
    var requestWords: [String] {
        switch self {
        case .transfer:
            return ["transfer", "wire", "send money", "send the money", "überweise", "überweisen", "virement", "transferir", "transferencia",
                    "bonifico", "overmaken", "振込", "送金", "转账"]
        case .donate:
            return ["donate", "make a donation", "give money", "spende", "spenden", "faire un don", "donar", "doneren", "寄付", "捐款"]
        case .subscribe:
            return ["subscribe", "sign up for", "abonniere", "abonnieren", "abonner", "suscribir", "suscribirme", "abonneren",
                    "订阅", "登録"]
        case .placeOrder, .pay, .buy:
            return ["buy", "purchase", "order", "pay", "check out", "checkout",
                    "kaufen", "kaufe", "bestellen", "bestelle", "bezahlen", "bezahle", "acheter", "commander", "payer",
                    "comprar", "compra", "pedir", "pagar", "acquista", "ordina", "kopen", "bestel", "betalen",
                    "購入", "注文", "支払", "购买", "下单", "支付", "खरीद"]
        case .send:
            // Only sending itself: "write a reply" asks for the words, not the Send.
            return ["send", "schicke", "schick", "senden", "sende", "envoyer", "envoie", "enviar", "envía", "invia",
                    "stuur", "verstuur", "送信", "发送"]
        }
    }

    /// The verbs a spoken yes must say ("yes, pay").
    var confirmationVerbKeywords: [String] {
        switch self {
        case .transfer: return ["transfer"]
        case .donate: return ["donate"]
        case .subscribe: return ["subscribe"]
        case .placeOrder: return ["order", "place"]
        case .pay: return ["pay"]
        case .buy: return ["buy", "purchase"]
        case .send: return ["send"]
        }
    }

    /// Why the card asks, said and shown on it.
    var confirmationReason: String {
        switch self {
        case .transfer: return "that would transfer money on this page"
        case .donate: return "that would donate money on this page"
        case .subscribe: return "that would start a subscription on this page"
        case .placeOrder: return "that would place an order on this page"
        case .pay: return "that would pay on this page"
        case .buy: return "that would buy something on this page"
        case .send: return "that would send something from this page"
        }
    }
}

nonisolated enum WebCommitmentConsent {

    /// The commitment a step would make inside a web page (or an app built
    /// of one): a click on a button or link, by its own title (the model's
    /// label can only add caution: browser_click's carries a submit
    /// button's form, BrowserStepRules.clickLabel), or a submit button's
    /// part of the form from the outline; Return or Space on a focused
    /// button or link, judged as that click; Return (a key, or a new line
    /// typed) in a field of a form, judged as pressing the button Return
    /// presses there. Nil for anything else.
    static func commitment(of action: CompanionScreenAction, targetElementFacts: AccessibilityElementFacts?) -> WebCommitmentAction? {
        guard let targetElementFacts, targetElementFacts.isInsideWebContent || targetElementFacts.webPageHost != nil else { return nil }
        let isTextEntry = targetElementFacts.role.map(WebPageControlFacts.textEntryRoles.contains) ?? false
        switch action.withoutModifierKeys {
        case let .click(_, label, _), let .doubleClick(_, label, _), let .tripleClick(_, label, _):
            return commitmentOfPressing(targetElementFacts, modelLabel: label)
        case let .key(comboString):
            switch ConsentPolicy.canonicalKeyCombo(comboString) {
            case "return":
                return isTextEntry ? commitmentOfSubmittingTheFormOf(targetElementFacts) : commitmentOfPressing(targetElementFacts, modelLabel: nil)
            case "space":
                // In a field, Space types a space.
                return isTextEntry ? nil : commitmentOfPressing(targetElementFacts, modelLabel: nil)
            default:
                return nil
            }
        case let .type(text):
            // A new line is typed as a real Return press.
            guard text.contains("\n") || text.contains("\r") else { return nil }
            return isTextEntry ? commitmentOfSubmittingTheFormOf(targetElementFacts) : commitmentOfPressing(targetElementFacts, modelLabel: nil)
        default:
            return nil
        }
    }

    /// Pressing a button or link: its own title, the model's label, or a
    /// submit button's part of the form (from the outline).
    private static func commitmentOfPressing(_ targetElementFacts: AccessibilityElementFacts, modelLabel: String?) -> WebCommitmentAction? {
        if let commitmentByTitle = commitment(inText: targetElementFacts.title) { return commitmentByTitle }
        if let commitmentByLabel = commitment(inText: modelLabel) { return commitmentByLabel }
        guard let control = targetElementFacts.webControlFromTheOutline, control.isSubmitButton else { return nil }
        return commitment(inText: control.formContext)
    }

    /// Return in a field: the form's default button (its name, else its
    /// part of the form), as the outline told. A text area takes Return as
    /// a new line.
    private static func commitmentOfSubmittingTheFormOf(_ targetElementFacts: AccessibilityElementFacts) -> WebCommitmentAction? {
        guard targetElementFacts.role != "AXTextArea", let control = targetElementFacts.webControlFromTheOutline else { return nil }
        return commitment(inText: control.formSubmitName) ?? commitment(inText: control.formContext)
    }

    /// The first commitment whose words are in the text, most specific
    /// first (a "Send transfer" is a transfer, a "Place order" an order).
    static func commitment(inText text: String?) -> WebCommitmentAction? {
        guard let text, !text.isEmpty else { return nil }
        let foldedText = folded(text)
        return WebCommitmentAction.allCases.first { commitmentAction in
            commitmentAction.targetWords.contains { word in containsWord(folded(word), in: foldedText) }
        }
    }

    /// Whether the user's own request named this action, affirmed (not
    /// "don't pay"), and no word said to the agent since took it back.
    /// Steering words never name it: "just pay" doesn't remove the card.
    static func userRequestNames(_ commitment: WebCommitmentAction, userUtterance: String, steeringWords: [String]) -> Bool {
        let foldedRequest = folded(userUtterance)
        let isNamed = commitment.requestWords.contains { word in
            let foldedWord = folded(word)
            if isWrittenWithoutSpaces(foldedWord) { return foldedRequest.contains(foldedWord) }
            return ConsentPolicy.containsAffirmedPhrase(foldedWord, in: foldedRequest)
        }
        guard isNamed else { return false }
        let isTakenBack = steeringWords.contains { steeringText in
            let foldedSteering = folded(steeringText)
            return commitment.requestWords.contains { word in ConsentPolicy.containsNegatedPhrase(folded(word), in: foldedSteering) }
        }
        return !isTakenBack
    }

    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
    }

    /// Japanese, Chinese and the like are written without spaces between
    /// words: their words are matched anywhere in the text.
    static func isWrittenWithoutSpaces(_ word: String) -> Bool {
        word.unicodeScalars.contains { scalar in scalar.value >= 0x2E80 && scalar.value <= 0x9FFF }
    }

    private static func containsWord(_ foldedWord: String, in foldedText: String) -> Bool {
        if isWrittenWithoutSpaces(foldedWord) { return foldedText.contains(foldedWord) }
        let escapedWord = NSRegularExpression.escapedPattern(for: foldedWord)
        return foldedText.range(of: #"(?<![\p{L}\p{N}])"# + escapedWord + #"(?![\p{L}\p{N}])"#, options: .regularExpression) != nil
    }
}
