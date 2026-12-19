//
//  WebCommitmentConsent.swift
//  elfhub
//
//  A web page's buttons and links that commit money or a message: pay, buy,
//  place an order, book, subscribe, donate, send, transfer. They are known by
//  their own name, or a submit button by its part of the form, in several
//  languages ("Subscribe" and "Transfer" only with money around them, "Confirm"
//  only in a checkout or payment form, a bare "Order" only as a button; codes,
//  histories and statuses never). A click on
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
    case book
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
            return ["transfer", "transfer money", "send money", "confirm transfer", "send transfer", "wire",
                    "überweisen", "überweisung", "virement", "transferir", "transferencia", "transferência", "bonifico",
                    "trasferisci", "overmaken", "overboeken", "振込", "送金", "转账", "轉帳", "ट्रांसफर",
                    "송금", "이체", "перевести", "перевод денег", "przelew", "przelej", "تحويل الأموال", "حوّل"]
        case .donate:
            return ["donate", "donate now", "give now", "spenden", "jetzt spenden", "faire un don", "donner", "donar", "dona",
                    "doneren", "doar", "寄付", "捐款", "捐赠", "捐贈", "दान"]
        case .subscribe:
            return ["subscribe", "subscribe now", "start subscription", "start membership", "abonnieren", "abo abschließen",
                    "s'abonner", "abonner", "suscribirse", "suscribirme", "abbonati", "abbonarsi", "abonneren", "assinar",
                    "定期購入", "订阅", "訂閱", "सदस्यता लें", "구독하기", "подписаться", "oformić subskrypcję", "subskrybuj", "اشترك"]
        case .book:
            return ["book", "book now", "reserve", "reserve now", "complete booking", "confirm booking", "complete reservation",
                    "confirm reservation", "buchen", "jetzt buchen", "verbindlich buchen", "reservieren", "réserver", "reservar",
                    "confirmar reserva", "prenota", "prenota ora", "boeken", "reserveren", "予約する", "予約を確定", "预订", "預訂",
                    "立即预订", "बुक करें", "예약하기", "забронировать", "zarezerwuj", "احجز", "احجز الآن"]
        case .placeOrder:
            return ["place order", "place your order", "order now", "complete order", "submit order", "confirm order",
                    "checkout", "proceed to checkout",
                    "bestellen", "jetzt bestellen", "zahlungspflichtig bestellen", "kaufen und bestellen", "bestellung abschicken",
                    "commander", "passer la commande", "valider la commande", "realizar pedido", "hacer pedido",
                    "confirmar pedido", "finalizar pedido", "fazer pedido", "ordina", "conferma ordine", "bestelling plaatsen",
                    "注文する", "注文を確定", "下单", "下單", "提交订单", "提交訂單", "ऑर्डर करें",
                    "주문하기", "주문", "заказать", "оформить заказ", "zamów", "zamawiam", "złóż zamówienie", "اطلب", "اطلب الآن",
                    "تأكيد الطلب"]
        case .pay:
            return ["pay", "pay now", "submit payment", "complete payment", "make payment", "confirm payment",
                    "bezahlen", "jetzt bezahlen", "zahlen", "payer", "pagar", "paga", "pagare", "betalen", "afrekenen",
                    "支払う", "支払い", "お支払い", "支付", "付款", "भुगतान",
                    "결제하기", "결제", "지불", "оплатить", "заплатить", "zapłać", "opłać", "płacę", "ادفع", "ادفع الآن"]
        case .buy:
            return ["buy", "buy now", "purchase", "complete purchase", "confirm purchase",
                    "kaufen", "jetzt kaufen", "acheter", "comprar", "acquista", "compra", "kopen", "购买", "購買", "購入", "खरीदें",
                    "구매하기", "구매", "구입", "купить", "kup", "kup teraz", "kupuję", "اشتر", "اشتر الآن", "شراء"]
        case .send:
            return ["send", "send now", "senden", "absenden", "envoyer", "enviar", "invia", "verzenden",
                    "versturen", "送信", "发送", "發送", "भेजें"]
        }
    }

    /// Words in the user's own request that name this action, in scripts
    /// written with spaces (WebCommitmentRequestReading reads them only as
    /// commands, never negated). Buying, ordering and paying are one
    /// purchase: "buy the shoes" names the "Place order" and "Pay now" that
    /// finish it.
    var requestWords: [String] {
        switch self {
        case .transfer:
            return ["transfer", "wire", "send money", "send the money", "überweise", "überweisen", "virement", "transferir", "transferencia",
                    "bonifico", "overmaken", "переведи", "перевести", "przelej", "ट्रांसफर करो", "حوّل", "حول"]
        case .donate:
            return ["donate", "make a donation", "give money", "spende", "spenden", "faire un don", "donar", "doneren",
                    "пожертвуй", "przekaż darowiznę", "दान करो", "تبرع"]
        case .book:
            return ["book", "reserve", "make a reservation", "make a booking", "buchen", "buche", "reservieren", "reserviere",
                    "réserver", "reservar", "prenota", "prenotare", "boeken", "boek", "reserveren", "забронируй", "забронировать",
                    "zarezerwuj", "बुक करो", "बुक करें", "احجز"]
        case .subscribe:
            return ["subscribe", "sign up for", "abonniere", "abonnieren", "abonner", "suscribir", "suscribirme", "abonneren",
                    "подпишись", "подписаться", "zasubskrybuj", "सदस्यता लो", "اشترك"]
        case .placeOrder, .pay, .buy:
            return ["buy", "purchase", "order", "pay", "check out", "checkout", "place the order", "place an order", "place my order",
                    "complete the purchase", "complete my purchase", "make the payment", "make a payment",
                    "kaufen", "kaufe", "bestellen", "bestelle", "bezahlen", "bezahle", "acheter", "achète", "achete", "commander",
                    "payer", "paie", "payez", "comprar", "compra", "compre", "pedir", "pagar", "paga", "pague", "acquista", "ordina",
                    "kopen", "koop", "bestel", "betalen", "betaal", "купи", "купить", "купите", "оплати", "оплатить", "оплатите",
                    "закажи", "заказать", "закажите", "kup", "kupić", "kupcie", "zapłać", "zamów", "zamówić", "खरीदो", "खरीदें",
                    "खरीद लो", "खरीदिए", "भुगतान करो", "भुगतान करें", "ऑर्डर करो", "ऑर्डर करें", "اشتر", "اشتري", "ادفع", "اطلب"]
        case .send:
            // Only sending itself: "write a reply" asks for the words, not the Send.
            return ["send", "schicke", "schick", "senden", "sende", "envoyer", "envoie", "enviar", "envía", "invia",
                    "stuur", "verstuur", "отправь", "отправить", "wyślij", "भेजो", "भेजें", "أرسل"]
        }
    }

    /// The same, for Chinese, Japanese and Korean, written without spaces:
    /// the stem, which names the action only in a command form
    /// (WebCommitmentRequestReading: 帮我购买, 購入して, 결제해 줘; never
    /// 购买记录, 購入履歴, 주문 내역, nor 不要购买, 購入しないで).
    var requestStemsWrittenWithoutSpaces: [String] {
        switch self {
        case .transfer: return ["转账", "轉帳", "汇款", "送金", "振込", "振り込", "송금", "이체"]
        case .donate: return ["捐款", "捐赠", "捐贈", "寄付", "기부"]
        case .book: return ["预订", "預訂", "预定", "予約", "예약"]
        case .subscribe: return ["订阅", "訂閱", "定期購入", "登録", "구독"]
        case .placeOrder, .pay, .buy:
            return ["购买", "購買", "买", "買", "下单", "下單", "支付", "付款", "结账", "結帳", "購入", "注文", "支払", "払", "決済",
                    "구매", "결제", "주문"]
        case .send: return ["发送", "發送", "送信", "전송", "보내"]
        }
    }

    /// Words that commit money only with money around them: a price next
    /// to the button, or a payment form or frame on the page (a channel's
    /// free "Subscribe", a file's "Transfer" aren't).
    func needsMoneyAround(_ word: String) -> Bool {
        switch self {
        case .subscribe:
            return true
        case .transfer:
            return ["transfer", "confirm transfer", "send transfer", "wire", "transferir", "transferencia", "transferência",
                    "trasferisci", "ट्रांसफर"].contains(word)
        default:
            return false
        }
    }

    /// The verbs a spoken yes must say ("yes, pay").
    var confirmationVerbKeywords: [String] {
        switch self {
        case .transfer: return ["transfer"]
        case .donate: return ["donate"]
        case .subscribe: return ["subscribe"]
        case .book: return ["book", "reserve"]
        case .placeOrder: return ["order", "place"]
        case .pay: return ["pay"]
        case .buy: return ["buy", "purchase"]
        case .send: return ["send"]
        }
    }

    /// Why the card asks, said and shown on it.
    // Not localized: a consent decision's reason, also kept in the action log, like ConsentPolicy's own.
    var confirmationReason: String {
        switch self {
        case .transfer: return "that would transfer money on this page"
        case .donate: return "that would donate money on this page"
        case .subscribe: return "that would start a subscription on this page"
        case .book: return "that would make a booking on this page"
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

    /// Pressing a button or link: its own title, the model's label, a
    /// submit button's part of the form (from the outline), or a "Confirm"
    /// in a checkout or payment part of a form.
    private static func commitmentOfPressing(_ targetElementFacts: AccessibilityElementFacts, modelLabel: String?) -> WebCommitmentAction? {
        let control = targetElementFacts.webControlFromTheOutline
        let surroundings = CommitmentWordSurroundings(
            isAButton: targetElementFacts.role == "AXButton" || control?.role == "button",
            moneyIsAround: targetElementFacts.webPageHasPaymentContext.map { $0 || control?.hasPriceNearby == true }
        )
        if let commitmentByTitle = commitment(inText: targetElementFacts.title, surroundings: surroundings) { return commitmentByTitle }
        if let commitmentByLabel = commitment(inText: modelLabel, surroundings: surroundings) { return commitmentByLabel }
        guard let control, let formCommitment = formContextCommitment(control.formContext) else { return nil }
        if control.isSubmitButton { return formCommitment }
        let isAConfirmButton = [targetElementFacts.title, modelLabel].contains { text in
            guard let text else { return false }
            let foldedText = folded(text)
            return confirmWords.contains { containsWord(folded($0), in: foldedText) }
        }
        return isAConfirmButton && [.pay, .buy, .placeOrder].contains(formCommitment) ? formCommitment : nil
    }

    /// "Confirm" in several languages: a commitment only in a checkout or payment part of a form.
    static let confirmWords = ["confirm", "bestätigen", "confirmer", "confirmar", "conferma", "bevestigen", "確認", "确认", "확인",
                               "подтвердить", "potwierdź", "تأكيد", "पुष्टि करें"]

    /// Names of a part of a form that is the payment or the checkout, though
    /// no button of that name commits ("Payment methods" is a link to a list).
    static let paymentFormWords = ["payment", "payment details", "payment information", "card details", "zahlung", "bezahlung",
                                   "zahlungsdetails", "kasse", "paiement", "pago", "pagamento", "betaling", "оплата", "płatność",
                                   "결제", "支払い", "支付", "付款", "الدفع"]

    /// What a part of a form named so commits: its commitment words, else
    /// paying when it is named for the payment.
    static func formContextCommitment(_ formContext: String?) -> WebCommitmentAction? {
        guard let formContext, !formContext.isEmpty else { return nil }
        if let commitmentByName = commitment(inText: formContext) { return commitmentByName }
        let foldedFormContext = folded(formContext)
        return paymentFormWords.contains { containsWord(folded($0), in: foldedFormContext) } ? .pay : nil
    }

    /// Return in a field: the form's default button (its name, else its
    /// part of the form), as the outline told. A text area takes Return as
    /// a new line.
    private static func commitmentOfSubmittingTheFormOf(_ targetElementFacts: AccessibilityElementFacts) -> WebCommitmentAction? {
        guard targetElementFacts.role != "AXTextArea", let control = targetElementFacts.webControlFromTheOutline else { return nil }
        let surroundings = CommitmentWordSurroundings(isAButton: true, moneyIsAround: targetElementFacts.webPageHasPaymentContext)
        return commitment(inText: control.formSubmitName, surroundings: surroundings) ?? formContextCommitment(control.formContext)
    }

    /// Where a commitment's words are: a bare "Order" commits only on a
    /// button, and "Subscribe" or "Transfer" only with money around them
    /// (nil: no outline of the page known, so they count — the cautious reading).
    nonisolated struct CommitmentWordSurroundings: Sendable {
        var isAButton = false
        var moneyIsAround: Bool? = nil
    }

    /// Buttons, links and histories whose words are commitment words but
    /// that commit nothing: sending a sign-in code, an order's history or
    /// status. Taken out of the text before its words are matched.
    static let ordinaryPhrases = [
        "send code", "send a code", "send the code", "send me a code", "send verification code", "send a verification code",
        "send login code", "send a login code", "send link", "send a link", "send me a link", "send magic link", "send again",
        "resend code", "resend", "order history", "order status", "order details", "order number", "order tracking", "track order",
        "track your order", "track my order", "your orders", "my orders", "purchase history", "past purchases", "payment history",
        "booking history", "my bookings", "your bookings", "code senden", "code erneut senden", "bestellhistorie", "bestellstatus",
        "meine bestellungen", "envoyer le code", "envoyer un code", "historique des commandes", "mes commandes", "enviar código",
        "enviar codigo", "historial de pedidos", "mis pedidos", "invia codice", "i miei ordini", "история заказов", "мои заказы",
        "отправить код", "historia zamówień", "moje zamówienia", "wyślij kod", "주문 내역", "주문내역", "구매 내역", "구매내역",
        "결제 내역", "결제내역", "예약 내역", "예약내역", "注文履歴", "購入履歴", "予約履歴", "订单历史", "订单状态", "购买记录",
        "訂單記錄", "سجل الطلبات", "결제 수단", "결제수단", "支払い方法", "支付方式", "付款方式",
    ]

    /// A price or a recurring charge in a button's own words ("Subscribe for $9.99/month").
    static func showsAPrice(_ text: String) -> Bool {
        let pricePattern = #"[$€£¥₹₩₽]\s?\d|\d[\d.,]*\s?(?:€|\$|£|¥|₹|₩|₽|zł|usd|eur|gbp|chf|pln|jpy|inr)(?![\p{L}])|/\s?(?:mo|month|yr|year)\b|\bper (?:month|year)\b"#
        return text.lowercased().range(of: pricePattern, options: .regularExpression) != nil
    }

    /// The first commitment whose words are in the text, most specific
    /// first (a "Send transfer" is a transfer, a "Place order" an order),
    /// once its ordinary phrases ("Send code", "Order history") are taken out.
    static func commitment(inText text: String?, surroundings: CommitmentWordSurroundings = CommitmentWordSurroundings()) -> WebCommitmentAction? {
        guard let text, !text.isEmpty else { return nil }
        let foldedText = withoutOrdinaryPhrases(folded(text))
        let textFoldedKeepingAccents = withoutOrdinaryPhrases(foldedKeepingAccents(text))
        let moneyIsAround = showsAPrice(text) || (surroundings.moneyIsAround ?? true)
        let commitmentByWords = WebCommitmentAction.allCases.first { commitmentAction in
            commitmentAction.targetWords.contains { word in
                guard !commitmentAction.needsMoneyAround(word) || moneyIsAround else { return false }
                return containsWord(word, inFoldedText: foldedText, textFoldedKeepingAccents: textFoldedKeepingAccents)
            }
        }
        if let commitmentByWords { return commitmentByWords }
        // A bare "Order" commits as a button; a menu's "Order" link doesn't.
        if surroundings.isAButton, foldedText.trimmingCharacters(in: .whitespacesAndNewlines) == "order" { return .placeOrder }
        return nil
    }

    private static func withoutOrdinaryPhrases(_ foldedText: String) -> String {
        var remainingText = foldedText
        for ordinaryPhrase in ordinaryPhrases {
            let foldedPhrase = folded(ordinaryPhrase)
            if isWrittenWithoutSpaces(foldedPhrase) {
                remainingText = remainingText.replacingOccurrences(of: foldedPhrase, with: " ")
            } else {
                let escapedPhrase = NSRegularExpression.escapedPattern(for: foldedPhrase)
                remainingText = remainingText.replacingOccurrences(
                    of: #"(?<![\p{L}\p{N}])"# + escapedPhrase + #"(?![\p{L}\p{N}])"#, with: " ", options: .regularExpression
                )
            }
        }
        return remainingText
    }

    /// Whether the user's own request named this action as a command (not
    /// "don't pay", not "my order status"), and no word said to the agent
    /// since took it back (WebCommitmentRequestReading). Steering words
    /// never name it: "just pay" doesn't remove the card.
    static func userRequestNames(_ commitment: WebCommitmentAction, userUtterance: String, steeringWords: [String]) -> Bool {
        guard WebCommitmentRequestReading.namesAsACommand(commitment, in: userUtterance) else { return false }
        let isTakenBack = steeringWords.contains { steeringText in WebCommitmentRequestReading.takesBack(commitment, in: steeringText) }
        return !isTakenBack
    }

    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
    }

    /// Case and width folded, accents kept: a word written without accents
    /// is matched only where the page wrote it so ("dona" isn't "Doña").
    static func foldedKeepingAccents(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
    }

    /// Japanese, Chinese, Korean and the like: their words are matched
    /// anywhere in the text (Korean attaches its endings to the word).
    static func isWrittenWithoutSpaces(_ word: String) -> Bool {
        word.unicodeScalars.contains { scalar in
            (0x2E80...0x9FFF).contains(scalar.value) || (0xAC00...0xD7AF).contains(scalar.value) || (0x1100...0x11FF).contains(scalar.value)
        }
    }

    /// A word with accents matches the text with or without them; one with
    /// none matches only the same letters, unaccented.
    private static func containsWord(_ word: String, inFoldedText foldedText: String, textFoldedKeepingAccents: String) -> Bool {
        let foldedWord = folded(word)
        let wordHasAccents = foldedWord != foldedKeepingAccents(word)
        return wordHasAccents
            ? containsWord(foldedWord, in: foldedText)
            : containsWord(foldedWord, in: textFoldedKeepingAccents)
    }

    private static func containsWord(_ foldedWord: String, in foldedText: String) -> Bool {
        if isWrittenWithoutSpaces(foldedWord) { return foldedText.contains(foldedWord) }
        let escapedWord = NSRegularExpression.escapedPattern(for: foldedWord)
        return foldedText.range(of: #"(?<![\p{L}\p{N}])"# + escapedWord + #"(?![\p{L}\p{N}])"#, options: .regularExpression) != nil
    }
}
