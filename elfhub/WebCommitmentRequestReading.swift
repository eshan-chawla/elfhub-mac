//
//  WebCommitmentRequestReading.swift
//  elfhub
//
//  Whether the user's own request names a payment, order, booking,
//  subscription, donation, send or transfer (WebCommitmentConsent) — only
//  as a command, in several languages. A word used as a noun or
//  description ("check my order status", "in order to", "the purchase
//  history"), in a question ("how much did I pay"), negated before or after
//  ("don't pay", "nicht bezahlen", "bezahle nicht", "ne pas payer",
//  "no pagues", "não pague", "non pagare", "niet betalen", "не купи",
//  "nie kupuj", "لا تدفع", "मत खरीदो") names nothing. Chinese, Japanese and
//  Korean, written without spaces, count only in a command form (帮我购买,
//  購入して, 결제해 줘), never a noun (购买记录, 購入履歴, 주문 내역) nor a
//  negated one (不要购买, 別下单, 購入しないで, 購入するな, 결제하지 마).
//  Words said to the agent since never name anything; a negated one takes
//  the request back.
//

import Foundation

nonisolated enum WebCommitmentRequestReading {

    /// The request names the action as a command somewhere.
    static func namesAsACommand(_ commitment: WebCommitmentAction, in request: String) -> Bool {
        occurrences(of: commitment, in: request).contains { $0 == .command }
    }

    /// Words said to the agent take the request back: a negated mention.
    static func takesBack(_ commitment: WebCommitmentAction, in steeringText: String) -> Bool {
        occurrences(of: commitment, in: steeringText).contains { $0 == .negated }
    }

    enum Occurrence: Equatable {
        case command
        case negated
        /// A noun, a description, a question or a look ("check out the reviews").
        case notACommand
    }

    static func occurrences(of commitment: WebCommitmentAction, in text: String) -> [Occurrence] {
        let foldedText = WebCommitmentConsent.folded(text)
        var foundOccurrences: [Occurrence] = []
        for clause in clauses(in: foldedText) {
            foundOccurrences += spacedOccurrences(of: commitment, in: clause)
            foundOccurrences += occurrencesWrittenWithoutSpaces(of: commitment, in: clause)
        }
        return foundOccurrences
    }

    // MARK: Scripts written with spaces

    /// How many words before a request word a negation still applies to,
    /// and after it (German and French put theirs after the verb).
    static let negationReachBeforeInWords = 3
    static let negationReachAfterInWords = 2

    static let negationWordsBefore: Set<String> = folded([
        "not", "never", "no", "without", "nor", "cannot", "don't", "dont", "doesn't", "doesnt", "didn't", "didnt", "won't", "wont",
        "shouldn't", "shouldnt", "can't", "cant", "mustn't", "mustnt",
        "nicht", "kein", "keine", "keinen", "nie", "niemals", "ohne",
        "ne", "n", "pas", "jamais", "sans",
        "nunca", "sin", "jamás", "não", "sem", "non", "mai", "senza",
        "niet", "geen", "nooit", "zonder",
        "не", "нет", "никогда", "без", "bez", "nigdy",
        "मत", "नहीं", "न",
        "لا", "ولا", "لن", "لم", "بدون",
    ])

    static let negationWordsAfter: Set<String> = folded(["nicht", "pas", "jamais", "nie", "niemals", "मत", "नहीं"])

    /// Right before a request word: it is a noun or description ("the
    /// order", "my purchase", "in order to", "it's paid"), in several languages.
    static let nounMarkersBefore: Set<String> = folded([
        "a", "an", "the", "my", "your", "our", "their", "his", "her", "its", "this", "that", "these", "those", "some", "any", "in",
        "it", "it's", "is", "are", "was", "were", "be", "been", "i",
        "der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "einem", "mein", "meine", "meinen", "meiner", "ihre",
        "ihr", "unsere", "le", "la", "les", "l", "un", "une", "mon", "ma", "mes", "ton", "ta", "votre", "vos", "notre", "du",
        "de", "el", "los", "las", "una", "mi", "mis", "tu", "tus", "su", "sus", "o", "os", "as", "um", "uma", "meu", "minha",
        "meus", "minhas", "il", "lo", "gli", "mio", "mia", "miei", "het", "een", "mijn", "uw",
        "мой", "моя", "мои", "мою", "этот", "эту", "mój", "moja", "moje", "mojego",
    ])

    /// Right after a request word: it names a thing ("order status",
    /// "payment details", "purchase history").
    static let nounFollowers: Set<String> = folded([
        "status", "history", "number", "details", "detail", "confirmation", "id", "page", "summary", "total", "form", "tracking",
        "list", "button", "receipt", "date", "info", "information", "reviews", "review", "method", "methods", "options",
        "option", "settings", "link", "code", "statement",
    ])

    /// A clause starting with one of these is a question.
    static let questionStartWords: Set<String> = folded([
        "how", "what", "when", "where", "why", "which", "who", "whom", "whose", "did", "do", "does", "was", "were", "have",
        "has", "had", "is", "are", "wie", "was", "wann", "wo", "warum", "welche", "welcher", "comment", "combien", "quand",
        "pourquoi", "quel", "quelle", "cómo", "cuánto", "cuánta", "cuándo", "dónde", "quanto", "quando", "dove", "perché",
    ])

    /// "check out" is the checkout only at the end, or before these
    /// ("check out now", "check out with my card"); "check out the
    /// reviews" is a look.
    static let checkOutCommandFollowers: Set<String> = ["now", "please", "with", "using", "it", "for", "securely", "here"]
    static let checkOutBasketWords: Set<String> = ["cart", "basket", "bag", "order", "items"]

    private static func spacedOccurrences(of commitment: WebCommitmentAction, in clause: String) -> [Occurrence] {
        let clauseWords = words(in: clause)
        guard !clauseWords.isEmpty else { return [] }
        let isAQuestion = questionStartWords.contains(clauseWords[0])
        var foundOccurrences: [Occurrence] = []
        for requestWord in commitment.requestWords {
            let phraseWords = words(in: WebCommitmentConsent.folded(requestWord))
            guard !phraseWords.isEmpty, clauseWords.count >= phraseWords.count else { continue }
            for startIndex in 0...(clauseWords.count - phraseWords.count)
            where Array(clauseWords[startIndex..<(startIndex + phraseWords.count)]) == phraseWords {
                let endIndex = startIndex + phraseWords.count
                let wordsBefore = clauseWords[max(0, startIndex - negationReachBeforeInWords)..<startIndex]
                let wordsAfter = clauseWords[endIndex..<min(clauseWords.count, endIndex + negationReachAfterInWords)]
                if wordsBefore.contains(where: negationWordsBefore.contains) || wordsAfter.contains(where: negationWordsAfter.contains) {
                    foundOccurrences.append(.negated)
                    continue
                }
                let wordRightBefore = startIndex > 0 ? clauseWords[startIndex - 1] : nil
                let wordRightAfter = endIndex < clauseWords.count ? clauseWords[endIndex] : nil
                let isANoun = wordRightBefore.map(nounMarkersBefore.contains) == true || wordRightAfter.map(nounFollowers.contains) == true
                var isALook = false
                if phraseWords == ["check", "out"], let wordRightAfter {
                    let wordAfterThat = endIndex + 1 < clauseWords.count ? clauseWords[endIndex + 1] : nil
                    let namesTheBasket = ["my", "the", "your"].contains(wordRightAfter) && wordAfterThat.map(checkOutBasketWords.contains) == true
                    isALook = !checkOutCommandFollowers.contains(wordRightAfter) && !namesTheBasket
                }
                foundOccurrences.append(isANoun || isALook || isAQuestion ? .notACommand : .command)
            }
        }
        return foundOccurrences
    }

    /// Lowercased (folded) words, letters with their marks so Devanagari,
    /// Cyrillic and Arabic words stay whole; French elisions are split
    /// ("n'achete" is "n" and "achete").
    static func words(in foldedText: String) -> [String] {
        guard let wordRegex = try? NSRegularExpression(pattern: #"[\p{L}\p{M}\p{N}]+(?:'[\p{L}\p{M}]+)?"#) else { return [] }
        let fullRange = NSRange(foldedText.startIndex..., in: foldedText)
        var foundWords: [String] = []
        for match in wordRegex.matches(in: foldedText, range: fullRange) {
            guard let wordRange = Range(match.range, in: foldedText) else { continue }
            let word = String(foldedText[wordRange])
            if let apostropheIndex = word.firstIndex(of: "'"),
               ["l", "d", "j", "m", "n", "s", "t", "c", "qu"].contains(String(word[..<apostropheIndex])) {
                foundWords.append(String(word[..<apostropheIndex]))
                foundWords.append(String(word[word.index(after: apostropheIndex)...]))
            } else {
                foundWords.append(word)
            }
        }
        return foundWords
    }

    /// Clauses end at punctuation (any script's) and at "but" and its
    /// kin, so in "it's not a problem, pay it" the "not" doesn't reach "pay".
    static func clauses(in foldedText: String) -> [String] {
        foldedText
            .replacingOccurrences(of: #"(?<![\p{L}\p{M}])(?:but|aber|mais|pero|mas|ma|но|ale)(?![\p{L}\p{M}])"#, with: ",", options: .regularExpression)
            .components(separatedBy: CharacterSet(charactersIn: ",.;:!?\n。，、！？；؛،"))
    }

    // MARK: Chinese, Japanese and Korean

    /// Right before a stem (within a few characters): negated.
    static let negationBeforeStem = ["不要", "别", "別", "不用", "不必", "无需", "無需", "不", "勿", "没", "沒", "莫", "안 ", "안"]
    /// Shortly after a stem: negated (Japanese and Korean put it after).
    static let negationAfterStem = ["ないで", "なくて", "するな", "うな", "んな", "しない", "やめ", "止め", "不要", "必要はない",
                                    "하지 마", "하지마", "하지 말", "지 마", "지마", "면 안", "안 해", "안해"]
    static let negationAfterStemReachInCharacters = 10
    /// Right after a stem: it names a thing (a record, history, status, page, method).
    static let nounFollowersOfStem = ["记录", "紀錄", "記錄", "历史", "歷史", "状态", "狀態", "页面", "頁面", "按钮", "按鈕", "方式", "方法",
                                      "的", "履歴", "状況", "画面", "ボタン", "の", "内容", "내역", " 내역", "방법", "버튼", "상태", "수단"]
    /// Right before a stem: asking for it (Chinese).
    static let commandLeadsBeforeStem = ["帮我", "幫我", "请", "請", "给我", "給我", "去", "就", "直接", "替我", "马上", "馬上", "立即", "立刻",
                                         "现在", "現在", "你", "然后", "然後", "再", "并", "並", "帮忙", "幫忙"]
    /// Right after a stem: a command form (Chinese particles, Japanese て
    /// and dictionary forms, Korean 해 forms).
    static let commandFormsAfterStem = ["吧", "一下", "它", "这", "這", "那",
                                        "して", "する", "しろ", "って", "う", "んで", "む", "お願い", "をお願い", "をして", "を確定", "を完了",
                                        "해", "하세요", "하십시오", "하자", "를 해", "을 해", "를 진행", "을 진행", "줘", " 줘", "주세요", " 주세요"]

    private static func occurrencesWrittenWithoutSpaces(of commitment: WebCommitmentAction, in clause: String) -> [Occurrence] {
        var foundOccurrences: [Occurrence] = []
        for stem in commitment.requestStemsWrittenWithoutSpaces {
            let foldedStem = WebCommitmentConsent.folded(stem)
            var searchStart = clause.startIndex
            while searchStart < clause.endIndex, let stemRange = clause.range(of: foldedStem, range: searchStart..<clause.endIndex) {
                searchStart = stemRange.upperBound
                let textBefore = String(clause[..<stemRange.lowerBound])
                let textAfter = String(clause[stemRange.upperBound...])
                let nearTextBefore = String(textBefore.suffix(3))
                let nearTextAfter = String(textAfter.prefix(negationAfterStemReachInCharacters))
                if negationBeforeStem.contains(where: { nearTextBefore.hasSuffix($0) || nearTextBefore.contains($0) })
                    || negationAfterStem.contains(where: nearTextAfter.contains) {
                    foundOccurrences.append(.negated)
                    continue
                }
                if nounFollowersOfStem.contains(where: textAfter.hasPrefix) {
                    foundOccurrences.append(.notACommand)
                    continue
                }
                let startsTheClause = textBefore.trimmingCharacters(in: .whitespaces).isEmpty
                let isACommandForm = startsTheClause
                    || commandLeadsBeforeStem.contains(where: textBefore.hasSuffix)
                    || commandFormsAfterStem.contains(where: textAfter.hasPrefix)
                foundOccurrences.append(isACommandForm ? .command : .notACommand)
            }
        }
        return foundOccurrences
    }

    private static func folded(_ words: [String]) -> Set<String> {
        Set(words.map(WebCommitmentConsent.folded))
    }
}
