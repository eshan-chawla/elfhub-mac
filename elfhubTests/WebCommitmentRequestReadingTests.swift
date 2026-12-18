//
//  WebCommitmentRequestReadingTests.swift
//  elfhubTests
//
//  Whether the user's own request names a payment, order, booking or send
//  on a web page: only a word used as a command, in several languages —
//  never a noun ("check my order status", "in order to", "how much did I
//  pay"), never a negated one ("nicht bezahlen", "ne pas payer", 不要购买,
//  しないで, मत), and Chinese, Japanese and Korean words only in a command
//  form. Words said to the agent since can take a request back in the same
//  languages.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct WebCommitmentRequestReadingTests {

    private func names(_ request: String, _ commitment: WebCommitmentAction = .pay, steeringWords: [String] = []) -> Bool {
        WebCommitmentConsent.userRequestNames(commitment, userUtterance: request, steeringWords: steeringWords)
    }

    @Test func aCommandNamesThePurchase() {
        for request in ["buy these running shoes", "pay the invoice", "order me a pizza", "place the order", "check out now",
                        "check out with my saved card", "go to checkout", "Kaufe die Schuhe", "bitte bezahlen", "payer la facture",
                        "compra las entradas", "acquista il biglietto", "帮我购买这本书", "购买这本书", "请下单", "この本を購入して",
                        "注文してください", "결제해줘", "이 책 구매해 주세요", "купи билеты", "zapłać za bilety", "ادفع الفاتورة", "खरीदो"] {
            #expect(names(request), "\(request)")
        }
        #expect(names("book a table for two tonight", .book))
        #expect(names("transfer 20 euros to Sam", .transfer))
    }

    /// Nouns, questions and descriptions name nothing.
    @Test func nounsQuestionsAndDescriptionsDontNameIt() {
        for request in ["check my order status", "check order status", "read the terms in order to compare", "check out the reviews",
                        "how much did I pay last month", "what did I order", "find the purchase history", "open the order details",
                        "show me the payment page", "查看我的购买记录", "購入履歴を見せて", "주문 내역 보여줘", "find a book about cooking"] {
            #expect(!names(request) && !names(request, .book), "\(request)")
        }
    }

    /// Negated in several languages: never named.
    @Test func aNegatedRequestDoesntNameIt() {
        for request in ["fill in the form but don't pay", "nicht bezahlen", "bitte bezahle nicht", "ne pas payer", "n'achète pas les billets",
                        "no pagues todavía", "não pague ainda", "non pagare", "niet betalen", "不要购买", "别下单", "不用付款",
                        "購入しないで", "購入するな", "注文はやめて", "결제하지 마", "मत खरीदो", "भुगतान मत करो", "не покупай и не купи",
                        "nie kupuj, nie zapłać", "لا تدفع ولا ادفع"] {
            #expect(!names(request), "\(request)")
        }
    }

    /// Steering words never name it, and can take it back, in the same languages.
    @Test func steeringWordsTakeItBackInSeveralLanguages() {
        #expect(names("buy the shoes", steeringWords: ["just pay"]))
        for takeBack in ["actually don't pay yet", "doch nicht bezahlen", "ne paie pas", "不要购买了", "やっぱり購入しないで", "결제하지 마"] {
            #expect(!names("buy the shoes", steeringWords: [takeBack]), "\(takeBack)")
        }
        #expect(!names("fill in my shipping address", steeringWords: ["just pay", "购买吧"]))
    }
}
