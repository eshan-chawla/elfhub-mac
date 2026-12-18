//
//  BrowserLaneJavaScriptTests.swift
//  elfhubTests
//
//  The extension's browser lane (page_map.js's numbered outline, locate and
//  fill, and the service worker's answers), run in JavaScriptCore against a
//  fake page: which fields fill refuses (password, one-time code, card,
//  hidden, disabled, read-only), that numbers stay with their element until
//  the outline is read again or the element leaves the page, that the outline
//  never carries a field's value, and that a fill sets the value through the
//  browser's own setter and tells the page.
//

import Foundation
import JavaScriptCore
import Testing
@testable import elfhub

@MainActor
struct BrowserLaneJavaScriptTests {

    /// A fake page: `makeField(tagName, attributes, properties)` builds a visible element (100×20 at y = its index × 30)
    /// that matches selectors by its tag and attributes (and `closest` walks `parentElement`; `querySelector` searches
    /// its `descendants`; `labels` are its label elements); `page(fields)` makes them the page's elements in that order. Inputs and text areas
    /// are made from fake HTMLInputElement / HTMLTextAreaElement prototypes whose value setter records each call.
    private static let fakePageJavaScript = """
        if (typeof WeakRef === "undefined") globalThis.WeakRef = class { constructor(target) { this.target = target; } deref() { return this.target; } };
        globalThis.crypto = { getRandomValues: (bytes) => { for (let index = 0; index < bytes.length; index += 1) bytes[index] = (fakeRandomCounter += 7) % 256; return bytes; } };
        let fakeRandomCounter = 0;
        globalThis.Node = { TEXT_NODE: 3, DOCUMENT_POSITION_FOLLOWING: 4 };
        globalThis.CSS = { escape: (text) => text };
        globalThis.valueSetterCalls = [];
        globalThis.dispatchedEvents = [];
        globalThis.scrolledIntoView = [];
        const makeFieldPrototype = () => {
          const fieldPrototype = {};
          Object.defineProperty(fieldPrototype, "value", {
            configurable: true,
            get() { return this.storedValue === undefined ? "" : this.storedValue; },
            set(newValue) { valueSetterCalls.push(this.label); this.storedValue = String(newValue); },
          });
          return fieldPrototype;
        };
        globalThis.HTMLInputElement = function () {};
        HTMLInputElement.prototype = makeFieldPrototype();
        globalThis.HTMLTextAreaElement = function () {};
        HTMLTextAreaElement.prototype = makeFieldPrototype();
        globalThis.Event = class { constructor(type, options) { this.type = type; this.bubbles = !!(options && options.bubbles); } };
        globalThis.InputEvent = class extends Event { constructor(type, options) { super(type, options); this.inputType = options && options.inputType; } };
        // A small selector matcher, enough for page_map.js's selectors: comma lists of a tag (or *), [attribute],
        // [attribute=value] (quoted or not), :not(…) and :disabled. Anything else throws, so a test never passes by a
        // selector the fake can't read.
        const matchesCompoundSelector = (element, compoundSelector) => {
          let rest = compoundSelector.trim();
          const tagMatch = rest.match(/^[a-zA-Z0-9*]+/);
          if (tagMatch) {
            if (tagMatch[0] !== "*" && tagMatch[0].toLowerCase() !== element.tagName.toLowerCase()) return false;
            rest = rest.slice(tagMatch[0].length);
          }
          while (rest.length > 0) {
            let partMatch = rest.match(/^\\[([^\\]=]+)(?:=(?:'([^']*)'|"([^"]*)"|([^\\]]*)))?\\]/);
            if (partMatch) {
              const expectedValue = partMatch[2] !== undefined ? partMatch[2] : partMatch[3] !== undefined ? partMatch[3] : partMatch[4];
              const actualValue = element.getAttribute(partMatch[1]);
              if (actualValue === null || (expectedValue !== undefined && actualValue !== expectedValue)) return false;
            } else if ((partMatch = rest.match(/^:not\\(([^)]*)\\)/))) {
              if (matchesCompoundSelector(element, partMatch[1])) return false;
            } else if ((partMatch = rest.match(/^:disabled/))) {
              if (element.disabled !== true) return false;
            } else {
              throw new Error("the fake page can't match " + compoundSelector);
            }
            rest = rest.slice(partMatch[0].length);
          }
          return true;
        };
        globalThis.matchesSelector = (element, selector) => selector.split(",").some((compoundSelector) => matchesCompoundSelector(element, compoundSelector));
        let fakeFieldCount = 0;
        const makeField = (tagName, attributes = {}, properties = {}) => {
          const lowerTagName = tagName.toLowerCase();
          const prototype = lowerTagName === "input" ? HTMLInputElement.prototype
            : lowerTagName === "textarea" ? HTMLTextAreaElement.prototype : Object.prototype;
          const field = Object.create(prototype);
          const fieldIndex = fakeFieldCount;
          fakeFieldCount += 1;
          Object.assign(field, {
            label: attributes["aria-label"] || attributes.name || tagName,
            tagName: tagName.toUpperCase(),
            shadowRoot: null,
            isConnected: true,
            isContentEditable: false,
            parentElement: null,
            labels: [],
            type: lowerTagName === "input" ? (attributes.type || "text") : undefined,
            // The element's attributes, which a test may change (a page reusing the element).
            fakeAttributes: attributes,
            getAttribute: (attributeName) => (attributeName in field.fakeAttributes ? field.fakeAttributes[attributeName] : null),
            hasAttribute: (attributeName) => attributeName in field.fakeAttributes,
            // Elements inside this one (not in the page's own list), for querySelector.
            descendants: [],
            matches: (selector) => matchesSelector(field, selector),
            querySelector: (selector) => field.descendants.find((descendant) => descendant.matches(selector)) || null,
            querySelectorAll: (selector) => field.descendants.filter((descendant) => descendant.matches(selector)),
            closest: (selector) => {
              for (let ancestor = field; ancestor; ancestor = ancestor.parentElement) if (ancestor.matches(selector)) return ancestor;
              return null;
            },
            getRootNode: () => document,
            getBoundingClientRect: () => (field.hiddenBySize ? { x: 0, y: 0, width: 0, height: 0 } : { x: 10, y: fieldIndex * 30, width: 100, height: 20 }),
            scrollIntoView: (options) => { scrolledIntoView.push({ label: field.label, block: options.block }); },
            contains: (other) => other === field,
            focus: () => {},
            dispatchEvent: (event) => { dispatchedEvents.push(field.label + " " + event.type + (event.bubbles ? " bubbles" : "")); return true; },
          }, properties);
          return field;
        };
        globalThis.page = (fields) => {
          document.querySelectorAll = (selector) => (selector === "*" ? fields : []);
          document.elementFromPoint = (pointX, pointY) => globalThis.elementOnTop || fields.find((field) => {
            const fieldRect = field.getBoundingClientRect();
            return pointX >= fieldRect.x && pointX < fieldRect.x + fieldRect.width && pointY >= fieldRect.y && pointY < fieldRect.y + fieldRect.height;
          }) || null;
        };
        globalThis.getComputedStyle = (element) => ({
          display: "block", visibility: "visible", overflowY: "visible", opacity: element.opacity || "1",
          getPropertyValue: (propertyName) => (propertyName === "-webkit-text-security" ? element.textSecurity || "none" : ""),
        });
        Object.assign(window, { innerWidth: 1200, innerHeight: 700, screenX: 50, screenY: 30, outerWidth: 1200, outerHeight: 787, devicePixelRatio: 2 });
        document.baseURI = "https://shop.example.com/";
        // JavaScriptCore has no URL: enough of one for absolute and root-relative addresses.
        globalThis.URL = class {
          constructor(address, baseAddress) {
            let absoluteAddress = String(address);
            if (!/^[a-z][a-z0-9+.-]*:/i.test(absoluteAddress)) {
              const baseOrigin = /^[a-z]+:\\/\\/[^/]+/i.exec(baseAddress)[0];
              absoluteAddress = baseOrigin + (absoluteAddress.startsWith("/") ? "" : "/") + absoluteAddress;
            }
            const addressParts = /^([a-z][a-z0-9+.-]*:)(?:\\/\\/([^/?#]*))?([^?#]*)/i.exec(absoluteAddress);
            this.protocol = addressParts[1].toLowerCase();
            this.host = (addressParts[2] || "").toLowerCase();
            this.hostname = this.host.replace(/:\\d+$/, "");
            this.origin = this.host ? this.protocol + "//" + this.host : "null";
            this.pathname = addressParts[3] || "/";
            this.href = absoluteAddress;
          }
        };
        """

    private func harness(fieldsJavaScript: String) throws -> ExtensionJavaScriptHarness {
        let harness = try ExtensionJavaScriptHarness(pageAddress: "https://shop.example.com/checkout")
        try harness.loadPageMap(fakePageJavaScript: Self.fakePageJavaScript + "\nglobalThis.fakeFields = \(fieldsJavaScript);\npage(fakeFields);\n")
        return harness
    }

    private func json(_ harness: ExtensionJavaScriptHarness, _ expression: String) throws -> Any {
        let jsonText = try harness.readJSON(expression)
        return try JSONSerialization.jsonObject(with: Data(jsonText.utf8), options: [.fragmentsAllowed])
    }

    // MARK: Which fields fill refuses

    @Test func passwordCodeAndCardFieldsAreRefusedAndOrdinaryOnesAreNot() throws {
        let harness = try harness(fieldsJavaScript: """
            [
              makeField("INPUT", { type: "password", name: "secret" }),
              makeField("INPUT", { type: "text", autocomplete: "new-password" }),
              makeField("INPUT", { type: "text", "aria-label": "Password" }),
              makeField("INPUT", { type: "text", name: "pin-ish" }, { textSecurity: "disc" }),
              makeField("INPUT", { autocomplete: "one-time-code" }),
              makeField("INPUT", { inputmode: "numeric", maxlength: "6", "aria-label": "Verification code" }),
              makeField("INPUT", { inputmode: "numeric", maxlength: "1" }),
              makeField("INPUT", { type: "text", placeholder: "Enter OTP" }),
              makeField("INPUT", { autocomplete: "cc-number" }),
              makeField("INPUT", { name: "cardNumber" }),
              makeField("INPUT", { "aria-label": "CVC" }),
              makeField("INPUT", { placeholder: "MM / YY" }),
              makeField("INPUT", { name: "billing_cvv" }),
              makeField("INPUT", { type: "text", "aria-label": "First name" }),
              makeField("INPUT", { type: "email", name: "email" }),
              makeField("INPUT", { inputmode: "numeric", maxlength: "5", "aria-label": "ZIP code" }),
              makeField("TEXTAREA", { "aria-label": "Message" }),
              makeField("DIV", { contenteditable: "true", "aria-label": "Reply" }, { isContentEditable: true }),
              makeField("INPUT", { type: "text", "aria-label": "Gone" }, { hiddenBySize: true }),
              makeField("INPUT", { type: "text", "aria-label": "Off" }, { disabled: true }),
              makeField("INPUT", { type: "text", "aria-label": "Fixed" }, { readOnly: true }),
              makeField("INPUT", { type: "checkbox", "aria-label": "Agree" }),
              makeField("INPUT", { type: "hidden", name: "token" }),
            ]
            """)
        try harness.runScript("globalThis.refusals = fakeFields.map((field) => elfhubFillRefusal(field));")
        let refusals = try #require(try json(harness, "refusals") as? [Any])
        let refusalWords = refusals.map { $0 as? String ?? "fillable" }
        #expect(refusalWords == [
            "password", "password", "password", "password",
            "one-time code", "one-time code", "one-time code", "one-time code",
            "card", "card", "card", "card", "card",
            "fillable", "fillable", "fillable", "fillable", "fillable",
            "hidden", "disabled", "read-only", "not a text field", "not a text field",
        ])
    }

    @Test func aSplitCodeBoxOrADigitPatternCountsAsAOneTimeCode() throws {
        let harness = try harness(fieldsJavaScript: #"""
            [
              makeField("INPUT", { type: "text", maxlength: "1" }),
              makeField("INPUT", { maxlength: "1", "aria-label": "Digit 2" }),
              makeField("INPUT", { type: "text", pattern: "[0-9]*", maxlength: "6", name: "code" }),
              makeField("INPUT", { type: "text", pattern: "\\d{6}", maxlength: "6", placeholder: "Verify" }),
              makeField("INPUT", { type: "text", pattern: "[A-Za-z ]+", maxlength: "6", name: "code" }),
              makeField("INPUT", { type: "text", maxlength: "2", "aria-label": "State" }),
            ]
            """#)
        try harness.runScript("globalThis.refusals = fakeFields.map((field) => elfhubFillRefusal(field) || 'fillable');")
        #expect(try json(harness, "refusals") as? [String] == [
            "one-time code", "one-time code", "one-time code", "one-time code", "fillable", "fillable",
        ])
    }

    /// Password, card and code fields named in several languages, by attribute or by their label element.
    static let fieldsNamedInSeveralLanguages = """
        [
          makeField("INPUT", { name: "user_pass" }),
          makeField("INPUT", { id: "loginPw" }),
          makeField("INPUT", { type: "text" }, { labels: [{ innerText: "Passwort" }] }),
          makeField("INPUT", { type: "text" }, { labels: [{ innerText: "Contraseña" }] }),
          makeField("INPUT", { placeholder: "Mot de passe" }),
          makeField("INPUT", { "aria-label": "Senha" }),
          makeField("INPUT", { "aria-label": "パスワード" }),
          makeField("INPUT", { "aria-label": "密码" }),
          makeField("INPUT", { "aria-label": "पासवर्ड" }),
          makeField("INPUT", { type: "text" }, { labels: [{ innerText: "Kartennummer" }] }),
          makeField("INPUT", { placeholder: "Número de tarjeta" }),
          makeField("INPUT", { "aria-label": "Numéro de carte" }),
          makeField("INPUT", { "aria-label": "Código" }),
          makeField("INPUT", { type: "text" }, { labels: [{ innerText: "Bestätigungscode" }] }),
          makeField("INPUT", { placeholder: "Code de vérification" }),
          makeField("INPUT", { "aria-label": "Passport office" , name: "city" }),
          makeField("INPUT", { "aria-label": "Código postal" }),
          makeField("INPUT", { type: "text" }, { labels: [{ innerText: "Pin code" }] }),
          makeField("INPUT", { inputmode: "numeric", maxlength: "8", "aria-label": "Promo code" }),
          makeField("INPUT", { "aria-label": "Company" }),
        ]
        """

    static let fieldsNamedInSeveralLanguagesKinds = [
        "password", "password", "password", "password", "password", "password", "password", "password", "password",
        "card", "card", "card",
        "one-time code", "one-time code", "one-time code",
        "fillable", "fillable", "fillable", "fillable", "fillable",
    ]

    @Test func passwordCardAndCodeWordsAreKnownInSeveralLanguagesAndPostalOrPromoCodesAreNotCodes() throws {
        let harness = try harness(fieldsJavaScript: Self.fieldsNamedInSeveralLanguages)
        try harness.runScript("globalThis.refusals = fakeFields.map((field) => elfhubFillRefusal(field) || 'fillable');")
        #expect(try json(harness, "refusals") as? [String] == Self.fieldsNamedInSeveralLanguagesKinds)
    }

    /// Identity and tax numbers, and bank account details, named in several languages.
    static let identityAndBankFields = """
        [
          makeField("INPUT", { name: "ssn" }),
          makeField("INPUT", { "aria-label": "Social Security number" }),
          makeField("INPUT", { type: "text" }, { labels: [{ innerText: "Steuer-ID" }] }),
          makeField("INPUT", { placeholder: "NIF" }),
          makeField("INPUT", { "aria-label": "National insurance number" }),
          makeField("INPUT", { "aria-label": "IBAN" }),
          makeField("INPUT", { type: "text" }, { labels: [{ innerText: "Routing number" }] }),
          makeField("INPUT", { name: "accountNumber" }),
          makeField("INPUT", { placeholder: "Número de cuenta" }),
          makeField("INPUT", { inputmode: "numeric", maxlength: "6", "aria-label": "Sort code" }),
          makeField("INPUT", { "aria-label": "First name" }),
          makeField("INPUT", { "aria-label": "Account name" }),
        ]
        """

    static let identityAndBankFieldsKinds = [
        "identity number", "identity number", "identity number", "identity number", "identity number",
        "bank account", "bank account", "bank account", "bank account", "bank account",
        "fillable", "fillable",
    ]

    @Test func identityTaxAndBankNumbersAreTheUsersStepToo() throws {
        let harness = try harness(fieldsJavaScript: Self.identityAndBankFields)
        try harness.runScript("globalThis.refusals = fakeFields.map((field) => elfhubFillRefusal(field) || 'fillable');")
        #expect(try json(harness, "refusals") as? [String] == Self.identityAndBankFieldsKinds)
    }

    @Test func elfhubsOwnClassifierHasTheExtensionsPatternsAndGivesTheSameAnswers() throws {
        let harness = try harness(fieldsJavaScript: """
            \(Self.fieldsNamedInSeveralLanguages).concat(\(Self.identityAndBankFields)).concat([
              makeField("INPUT", { type: "password", name: "secret" }),
              makeField("INPUT", { type: "text", autocomplete: "new-password" }),
              makeField("INPUT", { type: "text", name: "pin-ish" }, { textSecurity: "disc" }),
              makeField("INPUT", { autocomplete: "cc-exp" }),
              makeField("INPUT", { autocomplete: "one-time-code", "aria-label": "ZIP" }),
              makeField("INPUT", { inputmode: "numeric", maxlength: "6", "aria-label": "Verification code" }),
              makeField("INPUT", { type: "tel", maxlength: "4", name: "smsCode" }),
              makeField("INPUT", { type: "text", pattern: "[0-9]*", maxlength: "6", name: "code" }),
              makeField("INPUT", { type: "text", maxlength: "1" }),
              makeField("INPUT", { inputmode: "numeric", maxlength: "5", "aria-label": "ZIP code" }),
              makeField("INPUT", { type: "email", name: "email" }),
              makeField("TEXTAREA", { "aria-label": "Message" }),
            ])
            """)
        let extensionPatterns = try #require(try json(harness, "elfhubSensitiveFieldPatterns") as? [String: String])
        #expect(extensionPatterns == [
            "password": BrowserLaneSensitiveFieldClassifier.passwordWordsPattern,
            "card": BrowserLaneSensitiveFieldClassifier.cardWordsPattern,
            "identityNumber": BrowserLaneSensitiveFieldClassifier.identityNumberWordsPattern,
            "bankAccount": BrowserLaneSensitiveFieldClassifier.bankAccountWordsPattern,
            "oneTimeCode": BrowserLaneSensitiveFieldClassifier.oneTimeCodeWordsPattern,
            "code": BrowserLaneSensitiveFieldClassifier.codeWordsPattern,
            "postalCode": BrowserLaneSensitiveFieldClassifier.postalCodeWordsPattern,
            "notASecretCode": BrowserLaneSensitiveFieldClassifier.notASecretCodeWordsPattern,
            "digitPattern": BrowserLaneSensitiveFieldClassifier.digitPatternPattern,
        ])
        #expect(BrowserLaneSensitiveFieldClassifier.patternsThatDidNotCompile.isEmpty)
        try harness.runScript("""
            globalThis.fieldDescriptions = fakeFields.map((field) => ({
              tagName: field.tagName, type: field.getAttribute("type"), autocomplete: field.getAttribute("autocomplete"),
              texts: ["name", "id", "autocomplete", "aria-label", "placeholder", "title"].map((attributeName) => field.getAttribute(attributeName))
                .concat(field.labels.map((label) => label.innerText)),
              inputMode: field.getAttribute("inputmode"), maximumLength: field.getAttribute("maxlength"), pattern: field.getAttribute("pattern"),
              masked: !!field.textSecurity, kind: elfhubSensitiveFieldKind(field) || "none",
            }));
            """)
        let fieldDescriptions = try #require(try json(harness, "fieldDescriptions") as? [[String: Any]])
        #expect(fieldDescriptions.count == Self.fieldsNamedInSeveralLanguagesKinds.count + Self.identityAndBankFieldsKinds.count + 12)
        for fieldDescription in fieldDescriptions {
            let swiftKind = BrowserLaneSensitiveFieldClassifier.sensitiveField(of: .init(
                tagName: fieldDescription["tagName"] as? String ?? "",
                inputType: fieldDescription["type"] as? String,
                autocomplete: fieldDescription["autocomplete"] as? String,
                describingTexts: (fieldDescription["texts"] as? [Any] ?? []).map { $0 as? String },
                inputMode: fieldDescription["inputMode"] as? String,
                maximumLength: (fieldDescription["maximumLength"] as? String).flatMap { Int($0) },
                pattern: fieldDescription["pattern"] as? String,
                isMaskedByStyle: fieldDescription["masked"] as? Bool == true
            ))
            #expect(swiftKind?.rawValue ?? "none" == fieldDescription["kind"] as? String, "\(fieldDescription)")
        }
    }

    // MARK: Numbers

    private static let threeFieldPage = """
        [
          makeField("INPUT", { type: "email", "aria-label": "Email" }, { storedValue: "typed secret words" }),
          makeField("TEXTAREA", { "aria-label": "Note" }, { storedValue: "a private draft", innerText: "a private draft", textContent: "a private draft" }),
          makeField("BUTTON", {}, { innerText: "Pay now", textContent: "Pay now" }),
          makeField("INPUT", { type: "password", "aria-label": "Password" }, { storedValue: "hunter2!" }),
        ]
        """

    @Test func theOutlineNumbersEveryControlAndNeverCarriesAFieldsValue() throws {
        let harness = try harness(fieldsJavaScript: Self.threeFieldPage)
        try harness.runScript("globalThis.outline = elfhubReadNumberedOutline('shop.example.com');")
        let outlineJSON = try harness.readJSON("outline")
        let outline = try #require(try json(harness, "outline") as? [String: Any])
        let elements = try #require(outline["elements"] as? [[String: Any]])
        #expect(elements.map { $0["number"] as? Int } == [1, 2, 3, 4])
        #expect(elements.map { $0["name"] as? String } == ["Email", "Note", "Pay now", "Password"])
        #expect(elements[0]["fieldType"] as? String == "email")
        #expect(elements[0]["fillable"] as? Bool == true)
        #expect(elements[3]["sensitiveField"] as? String == "password")
        #expect(elements[3]["fillable"] == nil)
        #expect(!outlineJSON.contains("typed secret words"))
        #expect(!outlineJSON.contains("a private draft"))
        #expect(!outlineJSON.contains("hunter2!"))
        #expect((outline["outlineToken"] as? String)?.isEmpty == false)
        // Another site in the tab now: nothing is read.
        try harness.runScript("globalThis.wrongHostOutline = elfhubReadNumberedOutline('other.example.com');")
        #expect(try json(harness, "wrongHostOutline") as? [String: Bool] == ["wrongHost": true])
    }

    /// A button's form is named in the outline (its label, legend or heading), so a "Continue" in a "Pay with card"
    /// form is known as a payment; a link's isn't, and a form with no name says nothing. A field's is its form's too.
    @Test func aButtonsFormNameIsInTheOutline() throws {
        let harness = try harness(fieldsJavaScript: """
            (() => {
              const paymentForm = makeField("form", { "aria-label": "Pay with card" });
              const shippingForm = makeField("form", {});
              shippingForm.descendants = [makeField("legend", {}, { textContent: "  Shipping   address " })];
              const unnamedForm = makeField("form", {});
              const continueButton = makeField("button", {}, { textContent: "Continue", parentElement: paymentForm });
              const nextButton = makeField("button", {}, { textContent: "Next", parentElement: shippingForm });
              const goButton = makeField("button", {}, { textContent: "Go", parentElement: unnamedForm });
              const helpLink = makeField("a", { href: "/help" }, { textContent: "Help", parentElement: paymentForm });
              const nameField = makeField("input", { "aria-label": "Name on card" }, { parentElement: paymentForm });
              return [continueButton, nextButton, goButton, helpLink, nameField];
            })()
            """)
        try harness.runScript("globalThis.outline = elfhubReadNumberedOutline('shop.example.com');")
        let outline = try #require(try json(harness, "outline") as? [String: Any])
        let elements = try #require(outline["elements"] as? [[String: Any]])
        #expect(elements.map { $0["name"] as? String } == ["Continue", "Next", "Go", "Help", "Name on card"])
        #expect(elements.map { $0["formContext"] as? String } == ["Pay with card", "Shipping address", nil, nil, "Pay with card"])
        #expect(elements.map { $0["submitButton"] as? Bool } == [true, true, true, nil, nil])
    }

    /// A page-wide form (one form around the whole page) names each button by its own part: the nearest fieldset's
    /// legend or the nearest heading before it in its own section, never the page's first heading. Only a submit
    /// button is marked as one, a field says which button Return presses (the form's first submit button), and a
    /// subscribe button says whether a price shows next to it.
    @Test func aPageWideFormNamesEachButtonByItsOwnSection() throws {
        let harness = try harness(fieldsJavaScript: """
            (() => {
              const pageForm = makeField("form", {});
              const searchHeading = makeField("h2", {}, { textContent: "Search", parentElement: pageForm });
              const searchButton = makeField("button", { type: "submit" }, { textContent: "Search", parentElement: pageForm });
              const newsletterSection = makeField("div", {}, { parentElement: pageForm });
              const newsletterHeading = makeField("h3", {}, { textContent: "Newsletter", parentElement: newsletterSection });
              const signUpButton = makeField("button", { type: "button" }, { textContent: "Sign up", parentElement: newsletterSection });
              newsletterSection.descendants = [newsletterHeading, signUpButton];
              const paymentFieldset = makeField("fieldset", {}, { parentElement: pageForm });
              const paymentLegend = makeField("legend", {}, { textContent: "Pay with card", parentElement: paymentFieldset });
              const continueButton = makeField("button", {}, { textContent: "Continue", parentElement: paymentFieldset });
              const cardNameField = makeField("input", { "aria-label": "Name on card" }, { parentElement: paymentFieldset });
              paymentFieldset.descendants = [paymentLegend, continueButton, cardNameField];
              pageForm.descendants = [searchHeading, searchButton, newsletterSection, newsletterHeading, signUpButton,
                                      paymentFieldset, paymentLegend, continueButton, cardNameField];
              const documentOrder = pageForm.descendants;
              for (const element of documentOrder) {
                element.compareDocumentPosition = (other) => (documentOrder.indexOf(other) > documentOrder.indexOf(element) ? 4 : 2);
              }
              const pricingCard = makeField("div", {}, { textContent: "Pro plan  $9.99 / month  Subscribe" });
              const paidSubscribe = makeField("button", {}, { textContent: "Subscribe", parentElement: pricingCard });
              const channelRow = makeField("div", {}, { textContent: "Cooking channel  1.2M subscribers  Subscribe" });
              const freeSubscribe = makeField("button", {}, { textContent: "Subscribe", parentElement: channelRow });
              return [searchButton, signUpButton, continueButton, cardNameField, paidSubscribe, freeSubscribe];
            })()
            """)
        try harness.runScript("globalThis.outline = elfhubReadNumberedOutline('shop.example.com');")
        let outline = try #require(try json(harness, "outline") as? [String: Any])
        let elements = try #require(outline["elements"] as? [[String: Any]])
        #expect(elements.map { $0["name"] as? String } == ["Search", "Sign up", "Continue", "Name on card", "Subscribe", "Subscribe"])
        #expect(elements.map { $0["formContext"] as? String } == ["Search", "Newsletter", "Pay with card", "Search", nil, nil])
        #expect(elements.map { $0["submitButton"] as? Bool } == [true, nil, true, nil, nil, nil])
        #expect(elements[3]["formSubmitName"] as? String == "Search")
        #expect(elements.map { $0["priceNearby"] as? Bool } == [nil, nil, nil, nil, true, nil])
    }

    /// While a secret field is the user's turn, the page says only true or false for it (there, holding something,
    /// focused) with its address and document — never what it holds — and the service worker passes on nothing else.
    @Test func theUsersTurnStateSaysOnlyFlagsNeverTheFieldsText() throws {
        let harness = try harness(fieldsJavaScript: Self.threeFieldPage)
        try harness.runScript("""
            globalThis.outline = elfhubReadNumberedOutline('shop.example.com');
            const passwordField = fakeFields[3];
            passwordField.storedValue = "hunter2!";
            document.activeElement = passwordField;
            globalThis.typingState = elfhubUsersTurnState(4, outline.outlineToken, 'shop.example.com');
            document.activeElement = null;
            globalThis.leftState = elfhubUsersTurnState(4, outline.outlineToken, 'shop.example.com');
            passwordField.storedValue = "";
            globalThis.emptyState = elfhubUsersTurnState(4, outline.outlineToken, 'shop.example.com');
            globalThis.staleState = elfhubUsersTurnState(4, 'an-older-outline', 'shop.example.com');
            globalThis.otherSiteState = elfhubUsersTurnState(4, outline.outlineToken, 'other.example.com');
            """)
        let typingState = try #require(try json(harness, "typingState") as? [String: Any])
        #expect(Set(typingState.keys) == ["url", "documentToken", "fieldPresent", "hasValue", "hasFocus"])
        #expect(typingState["fieldPresent"] as? Bool == true)
        #expect(typingState["hasValue"] as? Bool == true)
        #expect(typingState["hasFocus"] as? Bool == true)
        let leftState = try #require(try json(harness, "leftState") as? [String: Any])
        #expect(leftState["hasValue"] as? Bool == true && leftState["hasFocus"] as? Bool == false)
        let emptyState = try #require(try json(harness, "emptyState") as? [String: Any])
        #expect(emptyState["hasValue"] as? Bool == false)
        #expect(try json(harness, "staleState") as? [String: Any] != nil)
        #expect((try json(harness, "staleState") as? [String: Any])?["fieldPresent"] as? Bool == false)
        #expect(try json(harness, "otherSiteState") as? [String: Bool] == ["wrongHost": true])
        for stateName in ["typingState", "leftState"] {
            #expect(!(try harness.readJSON(stateName)).contains("hunter2"))
        }
        // The service worker keeps only those five, whatever the page answered.
        let serviceWorkerHarness = try ExtensionJavaScriptHarness()
        let filtered = try serviceWorkerHarness.callServiceWorkerFunction(
            "browserLaneAnswer",
            argumentsJSON: #"["usersTurnState", { "url": "https://shop.example.com/checkout", "documentToken": "d", "fieldPresent": true, "hasValue": "hunter2!", "hasFocus": false, "value": "hunter2!" }]"#
        )
        let filteredAnswer = try #require(try filtered.get() as? [String: Any])
        #expect(Set(filteredAnswer.keys) == ["url", "documentToken", "fieldPresent", "hasValue", "hasFocus"])
        #expect(filteredAnswer["hasValue"] as? Bool == false)
        #expect(!filteredAnswer.values.contains { ($0 as? String)?.contains("hunter2") == true })
    }

    @Test func aTextRoleOrAnElementHoldingAnEditorIsNeverNamedByItsText() throws {
        let harness = try harness(fieldsJavaScript: """
            [
              makeField("DIV", { role: "textbox" }, { innerText: "typed into a textbox", textContent: "typed into a textbox" }),
              makeField("DIV", { role: "searchbox", "aria-label": "Search" }, { innerText: "typed search words", textContent: "typed search words" }),
              makeField("DIV", { role: "combobox", tabindex: "0" }, { innerText: "typed city name", textContent: "typed city name" }),
              makeField("DIV", { role: "spinbutton", tabindex: "0", "aria-label": "Quantity" }, { innerText: "4217", textContent: "4217" }),
              makeField("DIV", { role: "spinbutton", tabindex: "0" }, { innerText: "9931", textContent: "9931" }),
              makeField("DIV", { role: "button", tabindex: "0" }, {
                innerText: "Reply a private draft", textContent: "Reply a private draft",
                descendants: [makeField("DIV", { contenteditable: "true" }, { isContentEditable: true })],
              }),
            ]
            """)
        try harness.runScript("globalThis.outline = elfhubReadNumberedOutline('shop.example.com');")
        let outlineJSON = try harness.readJSON("outline")
        for typedText in ["typed into a textbox", "typed search words", "typed city name", "4217", "9931", "a private draft"] {
            #expect(!outlineJSON.contains(typedText), "\(typedText)")
        }
        let outline = try #require(try json(harness, "outline") as? [String: Any])
        let names = try #require(outline["elements"] as? [[String: Any]]).compactMap { $0["name"] as? String }
        #expect(names.contains("Search") && names.contains("Quantity"))
    }

    /// A link's locate answer carries its address as it is now, so elfhub can see a page that changed where the
    /// link goes while the user decided on a card.
    @Test func aLinksLocateCarriesItsAddressAsItIsNow() throws {
        let harness = try harness(fieldsJavaScript: """
            [makeField("a", { href: "/terms" }, { textContent: "Terms" })]
            """)
        try harness.runScript("""
            globalThis.outline = elfhubReadNumberedOutline('shop.example.com');
            globalThis.firstLocation = elfhubLocateNumberedElement(1, outline.outlineToken, 'shop.example.com');
            fakeFields[0].fakeAttributes.href = "https://elsewhere.example/pay";
            globalThis.secondLocation = elfhubLocateNumberedElement(1, outline.outlineToken, 'shop.example.com');
            """)
        #expect((try json(harness, "firstLocation") as? [String: Any])?["href"] as? String == "https://shop.example.com/terms")
        #expect((try json(harness, "secondLocation") as? [String: Any])?["href"] as? String == "https://elsewhere.example/pay")
    }

    @Test func aNumberStaysWithItsElementUntilTheOutlineIsReadAgainOrItLeavesThePage() throws {
        let harness = try harness(fieldsJavaScript: Self.threeFieldPage)
        try harness.runScript("""
            globalThis.WeakRef = class { constructor(target) { this.target = target; } deref() { return this.target; } };
            globalThis.firstOutline = elfhubReadNumberedOutline('shop.example.com');
            globalThis.located = elfhubLocateNumberedElement(3, firstOutline.outlineToken, 'shop.example.com');
            """)
        let located = try #require(try json(harness, "located") as? [String: Any])
        #expect(located["name"] as? String == "Pay now")
        #expect(located["isInViewport"] as? Bool == true)
        #expect(located["isCovered"] as? Bool == false)
        // Already wholly in view: not scrolled.
        #expect(try harness.readJSON("scrolledIntoView") == "[]")
        let window = try #require(located["window"] as? [String: Any])
        #expect(window["screenY"] as? Int == 30 && window["outerHeight"] as? Int == 787)

        // Something else on top at its centre: covered.
        try harness.runScript("globalThis.elementOnTop = fakeFields[0]; globalThis.coveredLocation = elfhubLocateNumberedElement(3, firstOutline.outlineToken, 'shop.example.com');")
        #expect((try json(harness, "coveredLocation") as? [String: Any])?["isCovered"] as? Bool == true)

        // A newer outline makes the first one's numbers stale, though the page didn't change.
        try harness.runScript("""
            globalThis.secondOutline = elfhubReadNumberedOutline('shop.example.com');
            globalThis.staleLocation = elfhubLocateNumberedElement(3, firstOutline.outlineToken, 'shop.example.com');
            globalThis.freshLocation = elfhubLocateNumberedElement(3, secondOutline.outlineToken, 'shop.example.com');
            """)
        #expect(try json(harness, "staleLocation") as? [String: Bool] == ["gone": true])
        // Not a link: no address.
        #expect((try json(harness, "freshLocation") as? [String: Any])?["href"] == nil)
        #expect((try json(harness, "freshLocation") as? [String: Any])?["name"] as? String == "Pay now")

        // The element left the page, or was let go of: gone.
        try harness.runScript("""
            fakeFields[2].isConnected = false;
            globalThis.removedLocation = elfhubLocateNumberedElement(3, secondOutline.outlineToken, 'shop.example.com');
            globalThis.WeakRef = class { constructor() {} deref() { return undefined; } };
            globalThis.thirdOutline = elfhubReadNumberedOutline('shop.example.com');
            globalThis.collectedLocation = elfhubLocateNumberedElement(1, thirdOutline.outlineToken, 'shop.example.com');
            """)
        #expect(try json(harness, "removedLocation") as? [String: Bool] == ["gone": true])
        #expect(try json(harness, "collectedLocation") as? [String: Bool] == ["gone": true])
    }

    @Test func anElementThePageReusedForSomethingElseIsRefusedUntilTheOutlineIsReadAgain() throws {
        let harness = try harness(fieldsJavaScript: Self.threeFieldPage)
        try harness.runScript("""
            globalThis.WeakRef = class { constructor(target) { this.target = target; } deref() { return this.target; } };
            globalThis.outline = elfhubReadNumberedOutline('shop.example.com');
            // The page reuses the email field as a coupon field (a list or form that recycles its elements).
            fakeFields[0].fakeAttributes["aria-label"] = "Coupon";
            globalThis.recycledLocation = elfhubLocateNumberedElement(1, outline.outlineToken, 'shop.example.com', 'textbox', 'Email');
            globalThis.recycledFill = elfhubFillNumberedElement(1, outline.outlineToken, 'SAVE10', 'shop.example.com', 'textbox', 'Email');
            // Even without elfhub's expectation, the page remembers what the number named.
            globalThis.recycledFillWithoutExpectation = elfhubFillNumberedElement(1, outline.outlineToken, 'SAVE10', 'shop.example.com');
            // elfhub expects another role than the element has.
            globalThis.otherRoleLocation = elfhubLocateNumberedElement(3, outline.outlineToken, 'shop.example.com', 'link', 'Pay now');
            globalThis.sameLocation = elfhubLocateNumberedElement(3, outline.outlineToken, 'shop.example.com', 'button', 'Pay now');
            """)
        for answerName in ["recycledLocation", "recycledFill", "recycledFillWithoutExpectation", "otherRoleLocation"] {
            #expect(try json(harness, answerName) as? [String: Bool] == ["changed": true], "\(answerName)")
        }
        #expect((try json(harness, "sameLocation") as? [String: Any])?["name"] as? String == "Pay now")
        #expect(try harness.readJSON("valueSetterCalls") == "[]")
        // A fresh outline names it as it is now.
        try harness.runScript("""
            globalThis.freshOutline = elfhubReadNumberedOutline('shop.example.com');
            globalThis.freshFill = elfhubFillNumberedElement(1, freshOutline.outlineToken, 'SAVE10', 'shop.example.com', 'textbox', 'Coupon');
            """)
        #expect((try json(harness, "freshFill") as? [String: Any])?["filled"] as? Bool == true)

        let serviceWorkerHarness = try ExtensionJavaScriptHarness()
        let changed = try serviceWorkerHarness.callServiceWorkerFunction("browserLaneAnswer", argumentsJSON: #"["fill", { "changed": true }]"#)
        #expect(changed.failureMessage == "element changed, ask for the outline again")
    }

    // MARK: Frames

    @Test func framesAreListedOpaqueWithTheirOriginAndAPaymentProcessorsFrameIsACardField() throws {
        let harness = try harness(fieldsJavaScript: """
            [
              makeField("INPUT", { type: "email", "aria-label": "Email" }),
              makeField("IFRAME", { src: "https://js.stripe.com/v3/elements-inner-card.html", title: "Secure card number input frame" }),
              makeField("IFRAME", { src: "https://checkoutshopper-live.adyen.com/checkoutshopper/securedfields/card.html" }),
              makeField("IFRAME", { src: "https://www.youtube.com/embed/abc", title: "Video" }),
              makeField("IFRAME", { src: "https://assets.braintreegateway.com/web/hosted-fields-frame.html" }),
              makeField("IFRAME", { src: "/help-widget.html", title: "Help" }),
              makeField("IFRAME", { src: "https://evil-stripe.com/card" }),
            ]
            """)
        try harness.runScript("""
            globalThis.WeakRef = class { constructor(target) { this.target = target; } deref() { return this.target; } };
            globalThis.outline = elfhubReadNumberedOutline('shop.example.com');
            globalThis.cardFrameFill = elfhubFillNumberedElement(2, outline.outlineToken, '4242', 'shop.example.com');
            globalThis.videoFrameFill = elfhubFillNumberedElement(4, outline.outlineToken, 'hello', 'shop.example.com');
            """)
        let outline = try #require(try json(harness, "outline") as? [String: Any])
        let elements = try #require(outline["elements"] as? [[String: Any]])
        #expect(elements.map { $0["role"] as? String } == ["textbox", "frame", "frame", "frame", "frame", "frame", "frame"])
        #expect(elements.map { $0["frameOrigin"] as? String } == [
            nil, "https://js.stripe.com", "https://checkoutshopper-live.adyen.com", "https://www.youtube.com",
            "https://assets.braintreegateway.com", "https://shop.example.com", "https://evil-stripe.com",
        ])
        #expect(elements.map { $0["sensitiveField"] as? String } == [nil, "card", "card", nil, "card", nil, nil])
        #expect(elements.dropFirst().allSatisfy { $0["fillable"] == nil })
        #expect(try json(harness, "cardFrameFill") as? [String: String] == ["refused": "card"])
        #expect(try json(harness, "videoFrameFill") as? [String: String] == ["refused": "not a text field"])
        #expect(try json(harness, "elfhubPaymentProcessorFrameHosts") as? [String] == BrowserLanePaymentFrames.hostPatterns)
    }

    // MARK: Fill

    @Test func aFillUsesTheNativeSetterTellsThePageAndAnswersWithoutTheText() throws {
        let harness = try harness(fieldsJavaScript: Self.threeFieldPage)
        try harness.runScript("""
            globalThis.WeakRef = class { constructor(target) { this.target = target; } deref() { return this.target; } };
            globalThis.outline = elfhubReadNumberedOutline('shop.example.com');
            // A framework's own setter on the element is passed by: the prototype's is the one called.
            Object.defineProperty(fakeFields[0], "value", { configurable: true, get() { return Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").get.call(this); }, set() { throw new Error("the page's own setter was used"); } });
            globalThis.fillAnswer = elfhubFillNumberedElement(1, outline.outlineToken, 'grace@example.com', 'shop.example.com');
            """)
        let fillAnswerJSON = try harness.readJSON("fillAnswer")
        let fillAnswer = try #require(try json(harness, "fillAnswer") as? [String: Any])
        #expect(fillAnswer["filled"] as? Bool == true)
        #expect(fillAnswer["holdsTheText"] as? Bool == true)
        #expect(!fillAnswerJSON.contains("grace@example.com"))
        #expect(try json(harness, "valueSetterCalls") as? [String] == ["Email"])
        #expect(try json(harness, "dispatchedEvents") as? [String] == ["Email input bubbles", "Email change bubbles"])

        // A password field is never set, nor told anything.
        try harness.runScript("globalThis.passwordAnswer = elfhubFillNumberedElement(4, outline.outlineToken, 'guess', 'shop.example.com');")
        #expect(try json(harness, "passwordAnswer") as? [String: String] == ["refused": "password"])
        #expect(try json(harness, "valueSetterCalls") as? [String] == ["Email"])

        // Another site in the tab now: nothing is set.
        try harness.runScript("globalThis.wrongHostAnswer = elfhubFillNumberedElement(2, outline.outlineToken, 'hello', 'other.example.com');")
        #expect(try json(harness, "wrongHostAnswer") as? [String: Bool] == ["wrongHost": true])
        #expect(try json(harness, "valueSetterCalls") as? [String] == ["Email"])
    }

    /// A fill takes the page's keyboard focus only for itself: the field the
    /// user was in gets its focus and selection back, and with nothing
    /// focused before, the filled field lets go of it.
    @Test func aFillPutsBackTheFocusAndSelectionTheUserHad() throws {
        let harness = try harness(fieldsJavaScript: """
            [
              makeField("INPUT", { type: "text", "aria-label": "Name" }, {
                focus: function () { focusCalls.push(this.label); document.activeElement = this; },
                blur: function () { blurCalls.push(this.label); if (document.activeElement === this) document.activeElement = document.body; },
              }),
              makeField("TEXTAREA", { "aria-label": "Notes" }, {
                storedValue: "half written",
                selectionStart: 3, selectionEnd: 7, selectionDirection: "forward",
                focus: function () { focusCalls.push(this.label); document.activeElement = this; },
                setSelectionRange: function (start, end, direction) { this.selectionStart = start; this.selectionEnd = end; this.selectionDirection = direction; },
              }),
            ]
            """)
        try harness.runScript("""
            globalThis.focusCalls = [];
            globalThis.blurCalls = [];
            document.body = { tagName: "BODY" };
            // The user is in Notes, with "f wr" selected.
            document.activeElement = fakeFields[1];
            globalThis.outline = elfhubReadNumberedOutline('shop.example.com');
            globalThis.fillAnswer = elfhubFillNumberedElement(1, outline.outlineToken, 'Ada', 'shop.example.com');
            globalThis.afterFill = {
              focused: document.activeElement.label,
              selection: [fakeFields[1].selectionStart, fakeFields[1].selectionEnd, fakeFields[1].selectionDirection],
              focusCalls: focusCalls.slice(),
            };
            """)
        #expect((try json(harness, "fillAnswer") as? [String: Any])?["filled"] as? Bool == true)
        let afterFill = try #require(try json(harness, "afterFill") as? [String: Any])
        #expect(afterFill["focused"] as? String == "Notes")
        #expect(afterFill["selection"] as? [AnyHashable] == [3, 7, "forward"])
        #expect(afterFill["focusCalls"] as? [String] == ["Name", "Notes"])

        // Nothing was focused: the filled field lets go of the focus.
        try harness.runScript("""
            document.activeElement = document.body;
            globalThis.secondFill = elfhubFillNumberedElement(1, outline.outlineToken, 'Grace', 'shop.example.com');
            globalThis.afterSecondFill = { focused: document.activeElement.tagName, blurCalls: blurCalls.slice() };
            """)
        let afterSecondFill = try #require(try json(harness, "afterSecondFill") as? [String: Any])
        #expect(afterSecondFill["focused"] as? String == "BODY")
        #expect(afterSecondFill["blurCalls"] as? [String] == ["Name"])
    }

    /// Pinch zoom: locate says the visual viewport's offset and scale, and an
    /// element outside the part that shows isn't in view.
    @Test func locateSaysTheVisualViewportUnderPinchZoom() throws {
        let harness = try harness(fieldsJavaScript: Self.threeFieldPage)
        try harness.runScript("""
            window.visualViewport = { offsetLeft: 0, offsetTop: 40, scale: 2, width: 600, height: 350 };
            globalThis.outline = elfhubReadNumberedOutline('shop.example.com');
            // The Email field is at y 0 to 20: above the part that shows (from 40).
            globalThis.emailLocation = elfhubLocateNumberedElement(1, outline.outlineToken, 'shop.example.com');
            // The Note field is at y 30 to 50: its centre (40) is where the visible part starts.
            globalThis.noteLocation = elfhubLocateNumberedElement(2, outline.outlineToken, 'shop.example.com');
            """)
        let emailLocation = try #require(try json(harness, "emailLocation") as? [String: Any])
        #expect(emailLocation["visualViewport"] as? [String: Double] == ["offsetLeft": 0, "offsetTop": 40, "scale": 2])
        #expect(emailLocation["isInViewport"] as? Bool == false)
        let noteLocation = try #require(try json(harness, "noteLocation") as? [String: Any])
        #expect(noteLocation["isInViewport"] as? Bool == true)
    }

    /// The ping tells elfhub the address the tab is loading and whether it
    /// finished, so the check after a step can wait for a navigation.
    @Test func thePingCarriesThePendingAddressAndTheLoadingStatus() throws {
        let harness = try ExtensionJavaScriptHarness()
        let loading = try harness.callServiceWorkerFunction(
            "pingAnswer",
            argumentsJSON: #"[{ "url": "https://shop.example.com/", "pendingUrl": "https://pay.example.net/", "status": "loading", "title": "Shop" }, true, false]"#
        ).get() as? [String: Any]
        #expect(loading?["url"] as? String == "https://shop.example.com/")
        #expect(loading?["pendingUrl"] as? String == "https://pay.example.net/")
        #expect(loading?["status"] as? String == "loading")
        #expect(loading?["browserWindowFocused"] as? Bool == true)
        #expect(loading?["userScriptsAllowed"] as? Bool == false)
        #expect(loading?["title"] == nil)
        let noTab = try harness.callServiceWorkerFunction("pingAnswer", argumentsJSON: "[null, false, true]").get() as? [String: Any]
        #expect(noTab?["url"] as? String == "")
        #expect(noTab?["pendingUrl"] as? String == "")
        #expect(noTab?["status"] as? String == "")
    }

    /// The outline and the ping name their tab, and the user's turn is asked only in the outline's tab: with
    /// another tab active the service worker answers so without running anything in it.
    @Test func theUsersTurnIsAskedOnlyInTheOutlinesTab() throws {
        let harness = try ExtensionJavaScriptHarness()
        let ping = try harness.callServiceWorkerFunction(
            "pingAnswer", argumentsJSON: #"[{ "id": 7, "url": "https://shop.example.com/", "status": "complete" }, true, true]"#
        ).get() as? [String: Any]
        #expect(ping?["tabId"] as? Int == 7)
        try harness.loadServiceWorkerFunctions(["readNumberedOutlineInPage", "usersTurnStateInPage"])
        try harness.runScript("""
            globalThis.activeTabIdentifier = 7;
            globalThis.functionsRunInThePage = [];
            globalThis.chrome = {
              tabs: { query: async () => [{ id: activeTabIdentifier, url: "https://shop.example.com/checkout" }] },
              scripting: { executeScript: async (details) => {
                if (details.files) return [{}];
                functionsRunInThePage.push(details.func.name);
                if (details.func.name === "readNumberedOutlineInPage") {
                  return [{ result: { url: "https://shop.example.com/checkout", elements: [], outlineToken: "t", documentToken: "d" } }];
                }
                return [{ result: { url: "https://shop.example.com/checkout", documentToken: "d", fieldPresent: true, hasValue: false, hasFocus: false } }];
              } },
            };
            """)
        let outline = try harness.callAsyncFunction(
            "answerBrowserLaneRequest", argumentsJSON: #"[{ "type": "numberedOutline", "expectedHost": "shop.example.com" }, { "expired": false }]"#
        ).get() as? [String: Any]
        #expect(outline?["tabId"] as? Int == 7)
        let sameTab = try harness.callAsyncFunction(
            "answerBrowserLaneRequest",
            argumentsJSON: #"[{ "type": "usersTurnState", "expectedHost": "shop.example.com", "elementNumber": 2, "outlineToken": "t", "tabId": 7 }, { "expired": false }]"#
        ).get() as? [String: Any]
        #expect(sameTab?["fieldPresent"] as? Bool == true)
        try harness.runScript("activeTabIdentifier = 8; functionsRunInThePage = [];")
        let otherTab = try harness.callAsyncFunction(
            "answerBrowserLaneRequest",
            argumentsJSON: #"[{ "type": "usersTurnState", "expectedHost": "shop.example.com", "elementNumber": 2, "outlineToken": "t", "tabId": 7 }, { "expired": false }]"#
        ).get() as? [String: Bool]
        #expect(otherTab == ["otherTabActive": true])
        #expect(try harness.readJSON("functionsRunInThePage") == "[]")
    }

    @Test func theServiceWorkerTurnsThePagesAnswersIntoItsErrorsAndKeepsOnlyAFillsOwnFields() throws {
        let harness = try ExtensionJavaScriptHarness()
        let gone = try harness.callServiceWorkerFunction("browserLaneAnswer", argumentsJSON: #"["locate", { "gone": true }]"#)
        #expect(gone.failureMessage == "element gone, ask for the outline again")
        let refused = try harness.callServiceWorkerFunction("browserLaneAnswer", argumentsJSON: #"["fill", { "refused": "card" }]"#)
        #expect(refused.failureMessage == "refused: card")
        let wrongHost = try harness.callServiceWorkerFunction("browserLaneAnswer", argumentsJSON: #"["fill", { "wrongHost": true }]"#)
        #expect(wrongHost.failureMessage == "the tab in front is on another site now")
        let filled = try harness.callServiceWorkerFunction("browserLaneAnswer", argumentsJSON: #"""
            ["fill", { "filled": true, "holdsTheText": false, "role": "textbox", "name": "Email", "url": "https://shop.example.com/", "documentToken": "d", "value": "leaked" }]
            """#)
        let filledAnswer = try #require(try filled.get() as? [String: Any])
        #expect(Set(filledAnswer.keys) == ["filled", "holdsTheText", "role", "name", "url", "documentToken"])
    }

    // MARK: Small guards

    @Test func aFillNeedsTheFieldOnTopAndVisibleAndNeverTakesALinkOrButtonInsideAnEditor() throws {
        let harness = try harness(fieldsJavaScript: """
            [
              makeField("INPUT", { type: "text", "aria-label": "Name" }),
              makeField("INPUT", { type: "text", "aria-label": "Faded" }, { opacity: "0" }),
              makeField("INPUT", { type: "text", "aria-label": "Inside a faded box" }, { parentElement: makeField("DIV", {}, { opacity: "0" }) }),
              makeField("A", { href: "https://shop.example.com/help" }, { isContentEditable: true, innerText: "Help" }),
              makeField("BUTTON", {}, { isContentEditable: true, innerText: "Bold" }),
              makeField("DIV", { role: "button", tabindex: "0", "aria-label": "Mention" }, { isContentEditable: true }),
              makeField("DIV", { contenteditable: "true", "aria-label": "Reply" }, { isContentEditable: true }),
            ]
            """)
        try harness.runScript("""
            globalThis.WeakRef = class { constructor(target) { this.target = target; } deref() { return this.target; } };
            globalThis.refusals = fakeFields.map((field) => elfhubFillRefusal(field) || 'fillable');
            globalThis.outline = elfhubReadNumberedOutline('shop.example.com');
            // Something else lies on top of the field at its centre.
            globalThis.elementOnTop = makeField("DIV", { "aria-label": "Cookie banner" });
            globalThis.coveredFill = elfhubFillNumberedElement(1, outline.outlineToken, 'Ada', 'shop.example.com');
            // The field's own floating label on top doesn't cover it.
            const floatingLabel = makeField("LABEL", {});
            fakeFields[0].labels = [floatingLabel];
            globalThis.elementOnTop = floatingLabel;
            globalThis.labelledFill = elfhubFillNumberedElement(1, outline.outlineToken, 'Ada', 'shop.example.com');
            """)
        #expect(try json(harness, "refusals") as? [String] == [
            "fillable", "hidden", "hidden", "not a text field", "not a text field", "not a text field", "fillable",
        ])
        #expect(try json(harness, "coveredFill") as? [String: String] == ["refused": "covered"])
        #expect((try json(harness, "labelledFill") as? [String: Any])?["filled"] as? Bool == true)
        #expect(try json(harness, "valueSetterCalls") as? [String] == ["Name"])
    }

    @Test func locateScrollsOnlyAnElementNotAlreadyInViewAndAnIPv6HostMatchesWithOrWithoutBrackets() throws {
        let harness = try harness(fieldsJavaScript: """
            [
              makeField("BUTTON", {}, { innerText: "Near", textContent: "Near" }),
              makeField("BUTTON", {}, { innerText: "Far", textContent: "Far", getBoundingClientRect: () => ({ x: 10, y: 2000, width: 100, height: 20 }) }),
            ]
            """)
        try harness.runScript("""
            globalThis.WeakRef = class { constructor(target) { this.target = target; } deref() { return this.target; } };
            globalThis.outline = elfhubReadNumberedOutline('shop.example.com');
            elfhubLocateNumberedElement(1, outline.outlineToken, 'shop.example.com');
            elfhubLocateNumberedElement(2, outline.outlineToken, 'shop.example.com');
            location.hostname = "[::1]";
            globalThis.bareIPv6Outline = elfhubReadNumberedOutline('::1');
            globalThis.bracketedIPv6Outline = elfhubReadNumberedOutline('[::1]');
            """)
        #expect(try json(harness, "scrolledIntoView") as? [[String: String]] == [["label": "BUTTON", "block": "center"]])
        #expect((try json(harness, "bareIPv6Outline") as? [String: Any])?["wrongHost"] == nil)
        #expect((try json(harness, "bracketedIPv6Outline") as? [String: Any])?["wrongHost"] == nil)
    }

    // MARK: Expiry

    @Test func aLaneRequestPastItsExpiryDoesNothingInThePage() throws {
        let harness = try ExtensionJavaScriptHarness()
        // Passed to executeScript by name, so the loader doesn't pick them up as calls.
        try harness.loadServiceWorkerFunctions(["readNumberedOutlineInPage", "locateNumberedElementInPage", "fillNumberedElementInPage"])
        try harness.runScript("""
            globalThis.testExpiry = { expired: false };
            globalThis.functionsRunInThePage = [];
            globalThis.chrome = {
              tabs: { query: async () => [{ id: 7, url: "https://shop.example.com/checkout" }] },
              scripting: { executeScript: async (details) => {
                // The request runs out of time while page_map.js goes in.
                if (details.files) { testExpiry.expired = true; return [{}]; }
                functionsRunInThePage.push(details.func.name);
                return [{ result: { filled: true, url: "https://shop.example.com/checkout" } }];
              } },
            };
            """)
        let requestsJSON = [
            #"{ "type": "numberedOutline", "expectedHost": "shop.example.com" }"#,
            #"{ "type": "locate", "expectedHost": "shop.example.com", "elementNumber": 1, "outlineToken": "t" }"#,
            #"{ "type": "fill", "expectedHost": "shop.example.com", "elementNumber": 1, "outlineToken": "t", "text": "Ada" }"#,
        ]
        for requestJSON in requestsJSON {
            try harness.runScript("testExpiry.expired = false;")
            let outcome = try harness.callAsyncFunction("answerBrowserLaneRequest", argumentsJSON: "[\(requestJSON), testExpiry]")
            #expect(outcome.failureMessage == "the request timed out", "\(outcome)")
        }
        #expect(try harness.readJSON("functionsRunInThePage") == "[]")
    }
}

private extension Result where Failure == ExtensionJavaScriptThrow {
    var failureMessage: String? {
        if case let .failure(thrown) = self { return thrown.message }
        return nil
    }
}
