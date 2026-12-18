//
//  BrowserLaneSensitiveFields.swift
//  elfhub
//
//  Which fields are the user's step, mirrored from page_map.js's
//  sensitiveFieldKind, so elfhub can classify a field again from what it
//  knows of it (the numbered outline's name and field type, or what
//  Accessibility says of it) before a browser step types into it (A6). The
//  word patterns are the extension's own, written the same; the tests check
//  that both give the same answers.
//
//  A field's describing words (name, id, autocomplete, label, placeholder,
//  title) are folded as the extension folds them: camelCase split,
//  lowercased, "_", "-", ".", ":" and brackets made spaces, accents removed
//  (é → e, ñ → n; a Japanese or Devanagari word keeps its marks).
//

import Foundation

nonisolated enum BrowserLaneSensitiveFieldClassifier {

    /// What is known of a field. Anything unknown is nil (or false).
    struct FieldDescription: Equatable, Sendable {
        var tagName: String
        var inputType: String?
        var autocomplete: String?
        /// Its name, id, autocomplete, aria-label, placeholder, title and label texts, in any order.
        var describingTexts: [String?]
        var inputMode: String?
        var maximumLength: Int?
        var pattern: String?
        var isMaskedByStyle: Bool = false
    }

    // The extension's patterns (page_map.js), source for source. JavaScript's \b is ASCII-only; ICU's isn't, so each
    // \b is turned into an ASCII boundary before compiling (`asciiWordBoundaries`).
    static let passwordWordsPattern = #"\b(password|passwords|passwd|passwort|pwd|pw|pass|kennwort|contrasena|mot de passe|senha|wachtwoord|haslo|losenord|passord|adgangskode|salasana|sifre|kata sandi)\b|hasło|пароль|パスワード|密码|密碼|पासवर्ड|비밀번호|كلمة المرور|סיסמה"#
    static let cardWordsPattern = #"\b(card ?(number|num|no)|cc ?(number|num|no|csc|exp)|credit ?card|debit ?card|cvc2?|cvv2?|csc|cvn|card ?(code|verification|security)|security ?code|expiry|expiration|exp ?(date|month|year)|mm ?\/ ?yy(yy)?|kartennummer|kreditkarte|kartenprufnummer|prufnummer|sicherheitscode|ablaufdatum|gultig bis|numero de (la )?tarjeta|tarjeta de (credito|debito)|codigo de seguridad|fecha de (vencimiento|caducidad|expiracion)|numero de (la )?carte|carte (bancaire|de credit)|cryptogramme|date d.?expiration|numero do cartao|cartao de (credito|debito)|codigo de seguranca|validade|numero (della )?carta|carta di credito|scadenza|kaartnummer)\b|カード番号|セキュリティコード|有効期限|卡号|卡號|信用卡|安全码|安全碼|有效期|कार्ड नंबर|कार्ड संख्या|номер карты"#
    static let oneTimeCodeWordsPattern = #"\b(otp|one ?time|2fa|mfa|totp|passcode|pin|two ?factor|2 ?step|verification ?code|auth(entication)? ?code|sms ?code|login ?code|confirmation ?code|codigo|code de (verification|confirmation|securite)|bestatigungscode|verifizierungscode|einmalcode|einmalpasswort|verificatiecode|codice di verifica|codigo de verificacao)\b|認証コード|確認コード|ワンタイム|验证码|驗證碼|动态码|校验码|सत्यापन कोड|ओटीपी|код подтверждения|인증번호"#
    static let identityNumberWordsPattern = #"\b(ssn|social security|social insurance|national (id|identity|identification|insurance)|nino|tax ?id|tax identification|taxpayer|tin|itin|employer identification|passport (number|no)|aadhaa?r|steuer ?id|steueridentifikationsnummer|steuernummer|sozialversicherungsnummer|personalausweis(nummer)?|ausweisnummer|dni|nif|numero de (la )?seguridad social|cpf|curp|numero de securite sociale|codice fiscale|bsn|burgerservicenummer|personnummer|henkilotunnus|pesel)\b|マイナンバー|個人番号|身份证|身分證|आधार|주민등록번호"#
    static let bankAccountWordsPattern = #"\b(iban|bank ?account|account ?(number|no|num)|acct ?(number|no|num)|routing ?(number|no)|aba ?(number|routing)|sort ?code|bsb|kontonummer|bankverbindung|bankleitzahl|blz|numero de cuenta|cuenta bancaria|clabe|numero de compte|compte bancaire|rib|conta bancaria|numero da conta|rekeningnummer|conto corrente)\b|口座番号|银行账号|銀行帳號|बैंक खाता|계좌번호"#
    static let codeWordsPattern = #"\b(code|otp|verification|verify)\b"#
    static let postalCodeWordsPattern = #"\b(zip|postal|post ?code|postcode|pin ?code|plz|postleitzahl|cep|code postal|codigo postal|codice postale|postnummer)\b|郵便番号|邮编|邮政编码|पिन ?कोड"#
    static let notASecretCodeWordsPattern = #"\b(promo|promotional|promocional|coupon|cupon|discount|descuento|voucher|referral|gutschein|rabatt)\b"#
    static let digitPatternPattern = #"0-9|\\d"#
    static let oneTimeCodeMaximumLength = 8
    static let fillableInputTypes = ["text", "search", "email", "url", "tel", "number"]

    /// The field's kind when it is the user's step, else nil.
    static func sensitiveField(of field: FieldDescription) -> BrowserLaneSensitiveField? {
        let tagName = field.tagName.lowercased()
        let inputType = (field.inputType?.lowercased()).flatMap { $0.isEmpty ? nil : $0 } ?? "text"
        let autocompleteTokens = (field.autocomplete ?? "").lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let words = foldedDescribingWords(field.describingTexts)
        if (tagName == "input" && inputType == "password") || autocompleteTokens.contains("current-password")
            || autocompleteTokens.contains("new-password") || field.isMaskedByStyle || matches(passwordWordsPattern, words) {
            return .password
        }
        if autocompleteTokens.contains(where: { $0.hasPrefix("cc-") }) || matches(cardWordsPattern, words) {
            return .card
        }
        if matches(identityNumberWordsPattern, words) { return .identityNumber }
        if matches(bankAccountWordsPattern, words) { return .bankAccount }
        if autocompleteTokens.contains("one-time-code") { return .oneTimeCode }
        // A postal code ("ZIP", India's "PIN code") and a promotion or discount code are never one-time codes.
        if matches(postalCodeWordsPattern, words) || matches(notASecretCodeWordsPattern, words) { return nil }
        if matches(oneTimeCodeWordsPattern, words) { return .oneTimeCode }
        let inputMode = (field.inputMode ?? "").lowercased()
        let asksForDigits = matches(digitPatternPattern, field.pattern ?? "")
        let isNumberField = inputMode == "numeric" || inputMode == "decimal" || asksForDigits
            || (tagName == "input" && ["number", "tel"].contains(inputType))
        let isTextLikeInput = tagName == "input" && fillableInputTypes.contains(inputType)
        if isTextLikeInput && field.maximumLength == 1 { return .oneTimeCode }
        if let maximumLength = field.maximumLength, isNumberField, (1...oneTimeCodeMaximumLength).contains(maximumLength),
           matches(codeWordsPattern, words) {
            return .oneTimeCode
        }
        return nil
    }

    /// The describing words folded as page_map.js's describingWords folds them.
    static func foldedDescribingWords(_ describingTexts: [String?]) -> String {
        let joinedText = describingTexts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        let camelCaseSplit = joinedText.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
        let separatorsAsSpaces = camelCaseSplit.lowercased()
            .replacingOccurrences(of: #"[_\-.:\[\]]+"#, with: " ", options: .regularExpression)
        // Accents off: decompose, drop the combining accents (U+0300–U+036F), compose again.
        let withoutAccents = String(String.UnicodeScalarView(
            separatorsAsSpaces.decomposedStringWithCanonicalMapping.unicodeScalars.filter { !(0x300...0x36F).contains($0.value) }
        ))
        return withoutAccents.precomposedStringWithCanonicalMapping
    }

    // MARK: Matching

    /// Whether the pattern matches somewhere in the text. A pattern that didn't compile (none does, as a test checks)
    /// counts as matching for the patterns that refuse and as not matching for the postal and promotion exceptions, so a
    /// broken pattern refuses rather than lets a secret through.
    private static func matches(_ pattern: String, _ text: String) -> Bool {
        guard let expression = compiledExpressions[pattern] else {
            return pattern != postalCodeWordsPattern && pattern != notASecretCodeWordsPattern
        }
        return expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// JavaScript's \b (between an ASCII word character and anything else) written for ICU, whose \b counts every
    /// letter as a word character.
    static func asciiWordBoundaries(_ pattern: String) -> String {
        let asciiWordCharacter = "[A-Za-z0-9_]"
        let boundary = "(?:(?<=\(asciiWordCharacter))(?!\(asciiWordCharacter))|(?<!\(asciiWordCharacter))(?=\(asciiWordCharacter)))"
        return pattern.replacingOccurrences(of: #"\b"#, with: boundary)
    }

    static let allPatterns = [
        passwordWordsPattern, cardWordsPattern, identityNumberWordsPattern, bankAccountWordsPattern, oneTimeCodeWordsPattern,
        codeWordsPattern, postalCodeWordsPattern, notASecretCodeWordsPattern, digitPatternPattern,
    ]

    private static let compiledExpressions: [String: NSRegularExpression] = {
        var expressions: [String: NSRegularExpression] = [:]
        for pattern in allPatterns {
            expressions[pattern] = try? NSRegularExpression(pattern: asciiWordBoundaries(pattern))
        }
        return expressions
    }()

    /// The patterns that failed to compile (none, as a test checks).
    static var patternsThatDidNotCompile: [String] {
        allPatterns.filter { compiledExpressions[$0] == nil }
    }
}

/// Card fields a payment processor puts in a frame of its own, which neither
/// the page nor the extension can read: a frame from one of these hosts ("*."
/// also takes any subdomain) is a card field, the user's step. The list names
/// js.stripe.com, *.braintreegateway.com, *.adyen.com (checkoutshopper-*.adyen.com
/// among them), *.paypal.com, *.squareup.com and *.checkout.com, and a few more
/// processors' card frames. page_map.js has the same list (a test checks);
/// change both together.
nonisolated enum BrowserLanePaymentFrames {
    static let hostPatterns: [String] = [
        "js.stripe.com", "*.stripe.com", "*.braintreegateway.com", "*.braintree-api.com", "*.adyen.com", "*.paypal.com",
        "*.squareup.com", "*.squarecdn.com", "*.checkout.com", "*.authorize.net", "*.cybersource.com", "*.recurly.com",
        "*.spreedly.com", "*.mollie.com", "*.worldpay.com", "*.chargebee.com", "*.razorpay.com", "*.shopifycs.com",
        "*.shopifyinc.com",
    ]

    /// Whether a frame's origin ("https://js.stripe.com") is a payment processor's.
    static func isPaymentProcessorOrigin(_ origin: String) -> Bool {
        guard let url = URL(string: origin), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        return hostPatterns.contains { hostPattern in
            guard hostPattern.hasPrefix("*.") else { return host == hostPattern }
            let baseHost = String(hostPattern.dropFirst(2))
            return host == baseHost || host.hasSuffix("." + baseHost)
        }
    }
}
