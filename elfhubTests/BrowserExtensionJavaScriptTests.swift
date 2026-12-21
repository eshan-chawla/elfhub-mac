import Foundation
import JavaScriptCore
import Testing
@testable import elfhub

@MainActor
struct BrowserExtensionJavaScriptTests {

    @Test func theWrapperRunsThePageCodeWithItsInputsAndReturnsItsResultAsJSON() throws {
        let harness = try ExtensionJavaScriptHarness()
        let outcome = try harness.runWrappedPageCode("return elfhub.inputs.query + \"!\";", inputs: ["query": "Ada"])
        #expect(outcome["ok"] as? Bool == true)
        #expect(outcome["json"] as? String == "\"Ada!\"")
        #expect(outcome["loadedMore"] as? Bool == false)
    }

    @Test func pageCodeGetsTheSameFrozenObjectUnderKitSpecsNameKit() throws {
        let harness = try ExtensionJavaScriptHarness()
        let outcome = try harness.runWrappedPageCode(
            "return [kit === elfhub, Object.isFrozen(kit), kit.inputs.query, typeof kit.loadAll, typeof kit.waitFor];",
            inputs: ["query": "Ada"]
        )
        #expect(outcome["ok"] as? Bool == true)
        #expect(outcome["json"] as? String == #"[true,true,"Ada","function","function"]"#)
    }

    @Test func pageCodeThatDeclaresItsOwnKitStillRuns() throws {
        // Written before Kit Spec named the object `kit`: its own name shadows it rather than clashing with it.
        let harness = try ExtensionJavaScriptHarness()
        let outcome = try harness.runWrappedPageCode("const kit = { count: 2 }; return kit.count + elfhub.inputs.word.length;", inputs: ["word": "a"])
        #expect(outcome["ok"] as? Bool == true)
        #expect(outcome["json"] as? String == "3")
    }

    @Test func numberAndBooleanInputsReachPageCodeAsTheirTypes() throws {
        let harness = try ExtensionJavaScriptHarness()
        let outcome = try harness.runWrappedPageCode(
            "return [kit.inputs.limit + 1, kit.inputs.archived === true, typeof kit.inputs.name];",
            inputs: ["limit": 5, "archived": true, "name": "42"]
        )
        #expect(outcome["json"] as? String == #"[6,true,"string"]"#)
    }

    @Test func aPageCommandRequestPassesTextNumbersAndBooleansAndNothingElse() throws {
        let harness = try ExtensionJavaScriptHarness()
        try Self.installFakeChromeForATimedOutRequest(harness, heldStepName: "no step is held")
        try harness.runScript("""
        globalThis.executedCode = null;
        chrome.userScripts.execute = async (details) => {
          executedCode = details.js[0].code;
          return [{ result: { ok: true, json: "1", url: "https://www.linkedin.com/feed/" } }];
        };
        handleRequest(fakePort, { id: 12, type: "runPageCode", tabId: 41, expectedHost: "www.linkedin.com", timeoutMilliseconds: 30000,
          code: "return 1;", inputs: { name: "Ada", limit: 5, archived: false, unboundedInput: Infinity, nestedInput: { a: 1 }, listInput: [1] } });
        """)
        try harness.runScript("")
        let executedCode = try harness.readJSON("executedCode")
        #expect(executedCode.contains(#"\"name\":\"Ada\""#), "\(executedCode.prefix(300))")
        #expect(executedCode.contains(#"\"limit\":5"#))
        #expect(executedCode.contains(#"\"archived\":false"#))
        #expect(!executedCode.contains("unboundedInput"))
        #expect(!executedCode.contains("nestedInput"))
        #expect(!executedCode.contains("listInput"))
    }

    @Test func aPageCodeErrorComesBackAsItsMessage() throws {
        let harness = try ExtensionJavaScriptHarness()
        let outcome = try harness.runWrappedPageCode("throw new Error(\"Connect button not found\");")
        #expect(outcome["ok"] as? Bool == false)
        #expect(outcome["error"] as? String == "Connect button not found")
    }

    @Test func theWrapperRefusesAPageOnAnotherHostBeforeAnyOfTheCodeRuns() throws {
        let harness = try ExtensionJavaScriptHarness(pageAddress: "https://bank.example.com/accounts")
        let outcome = try harness.runWrappedPageCode("globalThis.pageCodeRan = true; return 1;", expectedHost: "www.linkedin.com")
        #expect(outcome["ok"] as? Bool == false)
        #expect(outcome["wrongHost"] as? Bool == true)
        #expect(outcome["url"] as? String == "https://bank.example.com/accounts")
        #expect(harness.context.objectForKeyedSubscript("pageCodeRan").isUndefined)
    }

    @Test func theWrapperSaysWhichPageTheCodeRanOn() throws {
        let harness = try ExtensionJavaScriptHarness(pageAddress: "https://www.linkedin.com/feed/")
        let outcome = try harness.runWrappedPageCode("return 1;", expectedHost: "WWW.LinkedIn.com")
        #expect(outcome["ok"] as? Bool == true)
        #expect(outcome["url"] as? String == "https://www.linkedin.com/feed/")
        let failed = try harness.runWrappedPageCode("throw new Error(\"no\");", expectedHost: "www.linkedin.com")
        #expect(failed["url"] as? String == "https://www.linkedin.com/feed/")
    }

    @Test func aPageWhoseHostCantBeReadOrNoSiteNamedCountsAsAnotherHost() throws {
        let unreadableHarness = try ExtensionJavaScriptHarness(pageAddress: "https://www.linkedin.com/feed/")
        unreadableHarness.context.evaluateScript("Object.defineProperty(globalThis.location, \"hostname\", { get() { throw new Error(\"unreadable\"); } });")
        let unreadableOutcome = try unreadableHarness.runWrappedPageCode("globalThis.pageCodeRan = true; return 1;", expectedHost: "www.linkedin.com")
        #expect(unreadableOutcome["wrongHost"] as? Bool == true)
        #expect(unreadableOutcome["url"] as? String == "https://www.linkedin.com/feed/")
        #expect(unreadableHarness.context.objectForKeyedSubscript("pageCodeRan").isUndefined)

        // A page without a host (about:blank) doesn't match a site that is missing either.
        let blankHarness = try ExtensionJavaScriptHarness(pageAddress: "about:blank")
        let blankOutcome = try blankHarness.runWrappedPageCode("globalThis.pageCodeRan = true; return 1;", expectedHost: "")
        #expect(blankOutcome["wrongHost"] as? Bool == true)
        #expect(blankHarness.context.objectForKeyedSubscript("pageCodeRan").isUndefined)
    }

    private static let linkedInFeed = "https://www.linkedin.com/feed/"

    private func thrownMessage(_ harness: ExtensionJavaScriptHarness, codeOutcome: [String: Any], passwordValues: [String]) throws -> String? {
        let argumentsJSON = String(decoding: try JSONSerialization.data(withJSONObject: [codeOutcome, passwordValues]), as: UTF8.self)
        guard case let .failure(thrown) = try harness.callServiceWorkerFunction("pageCodeAnswer", argumentsJSON: argumentsJSON) else { return nil }
        return thrown.message
    }

    @Test func anErrorThatHoldsWhatAPasswordFieldHoldsIsDroppedAndAnyOtherIsReported() throws {
        let harness = try ExtensionJavaScriptHarness()
        let droppedMessage = "the page code failed: its error held what's in a password field, so it was dropped"
        #expect(try thrownMessage(harness, codeOutcome: ["ok": false, "error": "unexpected form: {\"password\":\"hunter2!\"}", "url": Self.linkedInFeed], passwordValues: ["hunter2!"]) == droppedMessage)
        // As JSON text holds it, and past the 300 characters that are reported.
        #expect(try thrownMessage(harness, codeOutcome: ["ok": false, "error": "saw pa\\\"ss", "url": Self.linkedInFeed], passwordValues: ["pa\"ss"]) == droppedMessage)
        let longError = String(repeating: "x", count: 296) + "hunter2!"
        #expect(try thrownMessage(harness, codeOutcome: ["ok": false, "error": longError, "url": Self.linkedInFeed], passwordValues: ["hunter2!"]) == droppedMessage)
        #expect(try thrownMessage(harness, codeOutcome: ["ok": false, "error": "Connect button not found", "url": Self.linkedInFeed], passwordValues: ["hunter2!"])
            == "the page code failed: Connect button not found")
        #expect(try thrownMessage(harness, codeOutcome: ["ok": true, "json": "\"it is hunter2!\"", "url": Self.linkedInFeed], passwordValues: ["hunter2!"])
            == "its result held what's in a password field, so it was dropped")
    }

    /// What `passwordValuesFromInjectionResults` answers for injection results written as JavaScript (nil: it answered null).
    private func passwordValues(fromInjectionResults injectionResultsJavaScript: String) throws -> [String]? {
        let harness = try ExtensionJavaScriptHarness()
        let returnedValue = try harness.callServiceWorkerFunction(
            "passwordValuesFromInjectionResults", argumentsJSON: "[\(injectionResultsJavaScript)]").get()
        if returnedValue is NSNull { return nil }
        return try #require(returnedValue as? [String])
    }

    @Test func aFailedPasswordReadIsNotAnEmptyList() throws {
        // No answer, no frame, a main frame that failed, or only a subframe's list: the page's own fields weren't read.
        #expect(try passwordValues(fromInjectionResults: "undefined") == nil)
        #expect(try passwordValues(fromInjectionResults: "[]") == nil)
        #expect(try passwordValues(fromInjectionResults: "[{ frameId: 0, error: \"x\" }]") == nil)
        #expect(try passwordValues(fromInjectionResults: "[{ frameId: 3, result: [] }]") == nil)
        // A main frame without password fields is read, and has none.
        #expect(try passwordValues(fromInjectionResults: "[{ frameId: 0, result: [] }]") == [])
        // Every frame's fields count; a subframe Chrome wouldn't read adds nothing.
        #expect(try passwordValues(fromInjectionResults: """
            [{ frameId: 0, result: ["hunter2!"] }, { frameId: 3, result: ["4711-code"] }, { frameId: 4, error: "blocked" }]
            """) == ["hunter2!", "4711-code"])
        // Only text is a value; anything else in a list is skipped.
        #expect(try passwordValues(fromInjectionResults: "[{ frameId: 0, result: [1, \"abcd\"] }]") == ["abcd"])
    }

    /// A fake page for page_map.js whose elements are `fieldsJavaScript`, a list of
    /// `fakeField(tagName, attributes, { value, textContent, innerText, textSecurity, shadowRoot })`; a field's computed
    /// style masks it when it has a `textSecurity`.
    private static func fakePageJavaScript(fieldsJavaScript: String) -> String {
        """
        const fakeField = (tagName, attributes, properties) => ({
          tagName,
          shadowRoot: null,
          getAttribute: (attributeName) => (attributeName in attributes ? attributes[attributeName] : null),
          ...properties,
        });
        const fakeFields = \(fieldsJavaScript);
        // Every element of this fake page is one of its fields, so any selector that finds fields finds them all.
        document.querySelectorAll = () => fakeFields;
        globalThis.getComputedStyle = (element) => ({
          overflowY: "visible",
          getPropertyValue: (propertyName) => (propertyName === "-webkit-text-security" ? element.textSecurity || "none" : ""),
        });
        """
    }

    @Test func aFieldThePageMasksWithCSSCountsAsAPasswordField() throws {
        let harness = try ExtensionJavaScriptHarness()
        try harness.loadPageMap(fakePageJavaScript: Self.fakePageJavaScript(fieldsJavaScript: """
            [
              fakeField("INPUT", { type: "password" }, { value: "hunter2!" }),
              fakeField("INPUT", { type: "text" }, { value: "9988-pin", textSecurity: "disc" }),
              fakeField("INPUT", { autocomplete: "one-time-code" }, { value: "445566" }),
              fakeField("INPUT", { type: "text" }, { value: "Ada" }),
            ]
            """))
        let returnedValue = try harness.callServiceWorkerFunction("readPasswordFieldValuesInPage", argumentsJSON: "[4]").get()
        #expect(returnedValue as? [String] == ["hunter2!", "9988-pin", "445566"])

        // A masked box the page edits as text counts by the text it holds (textContent; Chrome renders its innerText as the
        // mask's bullets), and by its rendered text too only when that differs; a field inside a shadow root counts, and a
        // plain text box never does.
        let editableHarness = try ExtensionJavaScriptHarness()
        try editableHarness.loadPageMap(fakePageJavaScript: Self.fakePageJavaScript(fieldsJavaScript: """
            [
              fakeField("DIV", { contenteditable: "true" }, { textContent: "5150-secret", innerText: "•••••••••••", textSecurity: "disc" }),
              fakeField("DIV", { contenteditable: "" }, { textContent: "7788-code", innerText: "7788-code", textSecurity: "circle" }),
              fakeField("TEXTAREA", {}, { value: "Grace Hopper" }),
              fakeField("DIV", {}, { shadowRoot: { querySelectorAll: () => [fakeField("INPUT", { type: "password" }, { value: "deep-secret" })] } }),
            ]
            """))
        let editableReturnedValue = try editableHarness.callServiceWorkerFunction("readPasswordFieldValuesInPage", argumentsJSON: "[4]").get()
        let editableValues = try #require(editableReturnedValue as? [String])
        #expect(editableValues.contains("5150-secret"))
        #expect(editableValues == ["5150-secret", "7788-code", "deep-secret"])
    }

    @Test func aMaskedBoxsBulletsAreNotAPasswordValueSoASavedCardResultIsKept() throws {
        let harness = try ExtensionJavaScriptHarness()
        try harness.loadPageMap(fakePageJavaScript: Self.fakePageJavaScript(fieldsJavaScript: """
            [fakeField("DIV", { contenteditable: "true" }, { textContent: "5150-secret", innerText: "••••", textSecurity: "disc" })]
            """))
        let returnedValue = try harness.callServiceWorkerFunction("readPasswordFieldValuesInPage", argumentsJSON: "[4]").get()
        let passwordValues = try #require(returnedValue as? [String])
        #expect(passwordValues == ["5150-secret"])
        // A result that shows a saved card as bullets and its last digits is the page's own data, not the box's text.
        let keptAnswer = try harness.callServiceWorkerFunction("pageCodeAnswer", argumentsJSON: String(
            decoding: try JSONSerialization.data(withJSONObject: [["ok": true, "json": "\"•••• 1234\"", "url": Self.linkedInFeed], passwordValues]),
            as: UTF8.self))
        _ = try keptAnswer.get()
        // A box whose rendered text is bullets and something else (a visible digit, say) still counts by that text.
        let partlyMaskedHarness = try ExtensionJavaScriptHarness()
        try partlyMaskedHarness.loadPageMap(fakePageJavaScript: Self.fakePageJavaScript(fieldsJavaScript: """
            [fakeField("DIV", { contenteditable: "true" }, { textContent: "5150-secret", innerText: "•••• 1234", textSecurity: "disc" })]
            """))
        let partlyMaskedValue = try partlyMaskedHarness.callServiceWorkerFunction("readPasswordFieldValuesInPage", argumentsJSON: "[4]").get()
        #expect(partlyMaskedValue as? [String] == ["5150-secret", "•••• 1234"])
    }

    /// A fake page for the page outline: `makeElement(tagName, { id, classes, attributes, children, text, innerText,
    /// isContentEditable })` builds an element, `text` being a text node of its own and `innerText` (when given) its
    /// rendered text, children's included.
    private static let fakeOutlinePageJavaScript = """
        globalThis.Node = { TEXT_NODE: 3 };
        globalThis.CSS = { escape: (text) => text };
        const makeElement = (tagName, options = {}) => {
          const attributes = options.attributes || {};
          const children = options.children || [];
          const element = {
            tagName: tagName.toUpperCase(),
            id: options.id || "",
            classList: options.classes || [],
            children,
            shadowRoot: null,
            isContentEditable: options.isContentEditable === true,
            childNodes: options.text === undefined ? [] : [{ nodeType: 3, textContent: options.text }],
            innerText: options.innerText !== undefined ? options.innerText : (options.text || ""),
            getAttribute: (attributeName) => (attributeName in attributes ? attributes[attributeName] : null),
            querySelectorAll: () => [],
          };
          return element;
        };
        globalThis.getComputedStyle = (element) => ({ display: "block", overflowY: "visible", getPropertyValue: () => "" });
        document.baseURI = "https://example.com/";
        """

    /// `wirePage(pageBody)` makes `pageBody` the fake outline page's body, with a flat fake of the selectors the page
    /// facts use: "*" is every element below, the editor selector ("[contenteditable]:not([contenteditable=false])") an
    /// element whose contenteditable attribute isn't "false", any other part its tag name; every element is visible and
    /// comes before the next.
    private static let wiringOutlinePageJavaScript = """
        const matchesSelectorPart = (candidate, selectorPart) => {
          if (selectorPart === "[contenteditable]:not([contenteditable=false])") {
            const contentEditableValue = candidate.getAttribute("contenteditable");
            return contentEditableValue !== null && contentEditableValue !== "false";
          }
          return candidate.tagName.toLowerCase() === selectorPart;
        };
        const wire = (element, parentElement) => {
          element.parentElement = parentElement;
          element.getRootNode = () => document;
          element.hasAttribute = () => false;
          element.getBoundingClientRect = () => ({ x: 0, y: 0, width: 100, height: 20 });
          element.contains = (other) => { for (let node = other; node; node = node.parentElement) { if (node === element) return true; } return false; };
          element.compareDocumentPosition = () => 4;
          const below = [];
          for (const child of element.children) { wire(child, element); below.push(child, ...child.descendants); }
          element.descendants = below;
          element.querySelectorAll = (selector) => selector === "*" ? below
            : below.filter((candidate) => selector.split(",").some((selectorPart) => matchesSelectorPart(candidate, selectorPart.trim())));
          element.querySelector = (selector) => element.querySelectorAll(selector)[0] || null;
        };
        const wirePage = (pageBody) => {
          wire(pageBody, null);
          Node.DOCUMENT_POSITION_FOLLOWING = 4;
          document.body = pageBody;
          document.querySelectorAll = pageBody.querySelectorAll;
        };
        """

    @Test func theOutlineListsAFieldButNeverItsText() throws {
        let harness = try ExtensionJavaScriptHarness()
        try harness.loadPageMap(fakePageJavaScript: Self.fakeOutlinePageJavaScript + """
        const sendButton = makeElement("button", { text: "Send" });
        const noteField = makeElement("textarea", { id: "note", text: "draft secret" });
        const editorField = makeElement("div", {
          classes: ["editor"], attributes: { contenteditable: "true" }, isContentEditable: true, text: "editor own words",
          children: [makeElement("p", { text: "typed reply" })],
        });
        document.body = makeElement("body", { children: [makeElement("form", { children: [noteField, editorField, sendButton] })] });
        """)
        try harness.runScript("globalThis.outlineOutcome = undefined; elfhubReadPageOutline('', false).then((outcome) => { globalThis.outlineOutcome = outcome; });")
        let outline = try Self.decodedOutline(harness)
        #expect(outline.contains("textarea#note"))
        #expect(outline.contains("div.editor"))
        #expect(!outline.contains("draft secret"))
        #expect(!outline.contains("typed reply"))
        #expect(!outline.contains("editor own words"))
        #expect(outline.contains("button \"Send\""))
    }

    /// The outline text `elfhubReadPageOutline` answered (set in `outlineOutcome`), as the string it is.
    private static func decodedOutline(_ harness: ExtensionJavaScriptHarness) throws -> String {
        let outlineJSON = try harness.readJSON("outlineOutcome.outline")
        let decodedOutline = try JSONSerialization.jsonObject(with: Data(outlineJSON.utf8), options: [.fragmentsAllowed])
        return try #require(decodedOutline as? String)
    }

    @Test func theOutlinesFactsNeverQuoteAnEditorsHeadingsLinksOrListLabels() throws {
        let harness = try ExtensionJavaScriptHarness()
        // A rich editor holding a link, a heading and a bulleted list under it; after it, a list of the page's own (the
        // nearest heading before it being the editor's) and a button of the page's own with a count.
        try harness.loadPageMap(fakePageJavaScript: Self.fakeOutlinePageJavaScript + Self.wiringOutlinePageJavaScript + """
        const typedLink = makeElement("a", { text: "Invoice 4821", attributes: { href: "/invoices/4821" }, isContentEditable: true });
        const typedHeading = makeElement("h2", { text: "Typed Heading", isContentEditable: true });
        const typedItems = [1, 2, 3].map(() => makeElement("li", { text: "item", isContentEditable: true }));
        const typedList = makeElement("ul", { children: typedItems, isContentEditable: true });
        const editor = makeElement("div", {
          classes: ["editor"], attributes: { contenteditable: "true" }, isContentEditable: true,
          children: [typedLink, typedHeading, typedList],
        });
        const pageResults = makeElement("ul", { classes: ["results"], children: [1, 2, 3].map(() => makeElement("li", { text: "result" })) });
        const pageButton = makeElement("button", { text: "Send 7" });
        wirePage(makeElement("body", { children: [editor, pageResults, pageButton] }));
        """)
        try harness.runScript("globalThis.outlineOutcome = undefined; elfhubReadPageOutline('', false).then((outcome) => { globalThis.outlineOutcome = outcome; });")
        let outline = try Self.decodedOutline(harness)
        #expect(!outline.contains("Invoice 4821"))
        // The page's list is listed without a label: the heading before it was typed into the editor (nearestShownLabel).
        #expect(outline.contains("list: ul.results > li (3 now)"))
        #expect(!outline.contains("Typed Heading"))
        // The editor's own list isn't one of the page's lists (listFacts).
        #expect(!outline.contains("list: ul > li"))
        // The page's own count is still shown.
        #expect(outline.contains("\"Send 7\""))
    }

    @Test func theOutlinesFactsNeverQuoteAHeadingThatHoldsAnEditor() throws {
        let harness = try ExtensionJavaScriptHarness()
        // <h1><div contenteditable>Q4 Budget 2027</div></h1>, then a list of the page's own: the heading itself isn't an
        // editor, but its text is what was typed into the one inside it, as a count shown or as the list's label.
        try harness.loadPageMap(fakePageJavaScript: Self.fakeOutlinePageJavaScript + Self.wiringOutlinePageJavaScript + """
        const typedTitle = makeElement("div", { attributes: { contenteditable: "" }, isContentEditable: true, text: "Q4 Budget 2027" });
        const titleHeading = makeElement("h1", { children: [typedTitle], innerText: "Q4 Budget 2027" });
        const pageResults = makeElement("ul", { classes: ["results"], children: [1, 2, 3].map(() => makeElement("li", { text: "result" })) });
        wirePage(makeElement("body", { children: [titleHeading, pageResults] }));
        """)
        try harness.runScript("globalThis.outlineOutcome = undefined; elfhubReadPageOutline('', false).then((outcome) => { globalThis.outlineOutcome = outcome; });")
        let outline = try Self.decodedOutline(harness)
        #expect(!outline.contains("Q4 Budget 2027"))
        #expect(outline.contains("list: ul.results > li (3 now)"))
    }

    @Test func everyPasswordFieldIsReadHoweverManyAFrameHas() throws {
        // Fifty filled decoys don't hide the field after them.
        let harness = try ExtensionJavaScriptHarness()
        try harness.loadPageMap(fakePageJavaScript: Self.fakePageJavaScript(fieldsJavaScript: """
            Array.from({ length: 60 }, (unusedElement, fieldIndex) =>
              fakeField("INPUT", { type: "password" }, { value: fieldIndex === 59 ? "the-real-one" : "decoy-" + fieldIndex }))
            """))
        let returnedValue = try harness.callServiceWorkerFunction("readPasswordFieldValuesInPage", argumentsJSON: "[4]").get()
        let values = try #require(returnedValue as? [String])
        #expect(values.count == 60)
        #expect(values.contains("the-real-one"))
    }

    @Test func aListsReasonIsOnlyEverOneOfTheExtensionsOwnSentences() throws {
        let harness = try ExtensionJavaScriptHarness()
        let codeOutcome: [String: Any] = ["ok": true, "json": "[]", "url": Self.linkedInFeed, "lists": [
            ["count": 0, "complete": false, "reason": "nothing matched hunter2!"],
            ["count": 32, "complete": true, "reason": "reached the total", "shownCount": 32],
        ]]
        let argumentsJSON = String(decoding: try JSONSerialization.data(withJSONObject: [codeOutcome, [String]()]), as: UTF8.self)
        guard case let .success(answer) = try harness.callServiceWorkerFunction("pageCodeAnswer", argumentsJSON: argumentsJSON),
              let lists = (answer as? [String: Any])?["lists"] as? [[String: Any]] else {
            Issue.record("expected an answer")
            return
        }
        #expect(lists.map { $0["reason"] as? String } == ["it stopped", "reached the total"])
        #expect(lists[1]["shownCount"] as? Int == 32)
    }

    @Test func loadAllDoesNotRepeatItsSelectorWhenNothingMatched() throws {
        let harness = try ExtensionJavaScriptHarness()
        let outcome = try harness.runWrappedPageCode("return (await elfhub.loadAll(\"li.hunter2\")).reason;", timeoutMilliseconds: 30000)
        #expect(outcome["json"] as? String == "\"nothing matched its item selector\"")
    }

    /// A fake page for page_map.js's whole-page load, `startingScreenCount` screens (600 px each) tall to start, that grows
    /// a screen at a time: on every scroll when `growsOnEveryScroll` (an endless feed), else a second after its end is
    /// reached, `batchCount` times (a JavaScript number: a list that loads in slow batches). Its clock is the harness's
    /// fake one, so each wait passes at once; `fakePageHeight` is its height now.
    private static func growingPageJavaScript(growsOnEveryScroll: Bool, batchCount: String = "0", startingScreenCount: Int = 1) -> String {
        """
        const screenHeight = 600;
        let fakePageHeight = screenHeight * \(startingScreenCount);
        let fakeScrollY = 0;
        let batchesLeft = \(batchCount);
        let endReachedAt = null;
        const growsOnEveryScroll = \(growsOnEveryScroll);
        const loadTheNextBatchWhenDue = () => {
          if (growsOnEveryScroll) return;
          if (fakeScrollY + screenHeight < fakePageHeight) {
            endReachedAt = null;
            return;
          }
          if (endReachedAt === null) endReachedAt = Date.now();
          if (batchesLeft > 0 && Date.now() - endReachedAt >= 1000) {
            fakePageHeight += screenHeight;
            batchesLeft -= 1;
            endReachedAt = null;
          }
        };
        const growingScrollingElement = { get scrollHeight() { loadTheNextBatchWhenDue(); return fakePageHeight; } };
        document.scrollingElement = growingScrollingElement;
        document.documentElement = growingScrollingElement;
        document.getElementsByTagName = () => ({ length: 1 });
        globalThis.window = {
          innerHeight: screenHeight,
          get scrollY() { return fakeScrollY; },
          scrollBy(horizontalDistance, verticalDistance) {
            if (growsOnEveryScroll) fakePageHeight += screenHeight;
            fakeScrollY = Math.max(0, Math.min(fakeScrollY + verticalDistance, fakePageHeight - screenHeight));
            loadTheNextBatchWhenDue();
          },
        };
        """
    }

    /// What `elfhubLoadWholePage(15000)` answered on the harness's page.
    private static func wholePageLoadOutcome(_ harness: ExtensionJavaScriptHarness) throws -> [String: Any] {
        try harness.runScript("globalThis.loadOutcome = undefined; elfhubLoadWholePage(15000).then((outcome) => { globalThis.loadOutcome = outcome; });")
        let outcomeJSON = try harness.readJSON("loadOutcome")
        return try #require(try JSONSerialization.jsonObject(with: Data(outcomeJSON.utf8)) as? [String: Any])
    }

    @Test func aListThatLoadsInSlowBatchesIsLoadedToItsEnd() throws {
        let harness = try ExtensionJavaScriptHarness()
        try harness.loadPageMap(fakePageJavaScript: Self.growingPageJavaScript(growsOnEveryScroll: false, batchCount: "8"))
        let outcome = try Self.wholePageLoadOutcome(harness)
        #expect(outcome["complete"] as? Bool == true)
        #expect(outcome["endless"] as? Bool == false)
        // One screen scrolled for each batch; the rounds that only waited for one didn't count.
        #expect(outcome["screens"] as? Int == 8)
        // All eight batches came: the page is nine screens tall.
        let pageHeightJSON = try harness.readJSON("fakePageHeight")
        #expect(pageHeightJSON == "5400")
    }

    @Test func aListStillLoadingWhenTheTimeRunsOutIsNeitherCompleteNorEndless() throws {
        // Slow batches without end: the load stops because its 15 s ran out, not at its most screens, so it is only cut short.
        let harness = try ExtensionJavaScriptHarness()
        try harness.loadPageMap(fakePageJavaScript: Self.growingPageJavaScript(growsOnEveryScroll: false, batchCount: "Infinity"))
        let loadStartedAt = try #require(Int(try harness.readJSON("fakeNow")))
        let outcome = try Self.wholePageLoadOutcome(harness)
        let loadEndedAt = try #require(Int(try harness.readJSON("fakeNow")))
        #expect(outcome["complete"] as? Bool == false)
        #expect(outcome["endless"] as? Bool == false)
        // It went on until the time left couldn't hold another 450 ms round, and never started one that would run past it.
        #expect(loadEndedAt - loadStartedAt > 15000 - 450)
        #expect(loadEndedAt - loadStartedAt <= 15000)
    }

    @Test func twelveScreensOfALongPageThatDidntGrowAreNeitherCompleteNorEndless() throws {
        // Twenty screens tall and never growing: the load stops at its most screens without reaching the end.
        let harness = try ExtensionJavaScriptHarness()
        try harness.loadPageMap(fakePageJavaScript: Self.growingPageJavaScript(growsOnEveryScroll: false, startingScreenCount: 20))
        let outcome = try Self.wholePageLoadOutcome(harness)
        #expect(outcome["screens"] as? Int == 12)
        #expect(outcome["complete"] as? Bool == false)
        #expect(outcome["endless"] as? Bool == false)
        #expect(try harness.readJSON("fakeScrollY") == "7200")
    }

    @Test func aPageThatSnapsBackAfterEveryScrollStopsAtTwelveCountedScreens() throws {
        // Twenty screens tall; each scroll moves the page, which is back at its top by the time the round's wait is over.
        let harness = try ExtensionJavaScriptHarness()
        try harness.loadPageMap(fakePageJavaScript: """
            const screenHeight = 600;
            let scrollCallCount = 0;
            let lastScrolledAt = null;
            const longPage = { scrollHeight: screenHeight * 20 };
            document.scrollingElement = longPage;
            document.documentElement = longPage;
            document.getElementsByTagName = () => ({ length: 1 });
            globalThis.window = {
              innerHeight: screenHeight,
              get scrollY() { return lastScrolledAt === Date.now() ? screenHeight : 0; },
              scrollBy() {
                scrollCallCount += 1;
                lastScrolledAt = Date.now();
              },
            };
            """)
        let outcome = try Self.wholePageLoadOutcome(harness)
        // Each round moved the page right after its scroll, so each counted: scroll events stop after twelve screens.
        #expect(outcome["screens"] as? Int == 12)
        #expect(try harness.readJSON("scrollCallCount") == "12")
        #expect(outcome["complete"] as? Bool == false)
        #expect(outcome["endless"] as? Bool == false)
    }

    @Test func aPageThatGoesQuietAtItsEndInTheLastRoundIsStillComplete() throws {
        // One screen tall (always at its end), its elements changing until 12.7 s into the load. Rounds start every 450 ms,
        // so the last change is seen at 13.05 s and the 1.5 s of quiet are over at 14.85 s, when no round fits before the
        // 15 s run out: the load still says complete, since it checks that before whether another round fits.
        let harness = try ExtensionJavaScriptHarness()
        try harness.loadPageMap(fakePageJavaScript: """
            const loadStartedAt = Date.now();
            const quietFrom = loadStartedAt + 12700;
            document.getElementsByTagName = () => ({ length: Date.now() < quietFrom ? Date.now() : 1 });
            """)
        let outcome = try Self.wholePageLoadOutcome(harness)
        let loadEndedAt = try #require(Int(try harness.readJSON("fakeNow")))
        let loadStartedAt = try #require(Int(try harness.readJSON("loadStartedAt")))
        #expect(outcome["complete"] as? Bool == true)
        #expect(outcome["endless"] as? Bool == false)
        #expect(loadEndedAt - loadStartedAt == 14850)
    }

    @Test func anEndlessPageStopsAfterTwelveScreensAndSaysSo() throws {
        let harness = try ExtensionJavaScriptHarness()
        try harness.loadPageMap(fakePageJavaScript: Self.growingPageJavaScript(growsOnEveryScroll: true))
        let outcome = try Self.wholePageLoadOutcome(harness)
        #expect(outcome["complete"] as? Bool == false)
        #expect(outcome["endless"] as? Bool == true)
        #expect(outcome["screens"] as? Int == 12)
    }

    /// The outline page_map.js reads with `load_all` (`elfhubReadPageOutline('', true)`) on a growing fake page whose body
    /// is a list of three results.
    private static func outlineAfterLoadingTheWholePage(_ growingPageJavaScript: String) throws -> String {
        let harness = try ExtensionJavaScriptHarness()
        try harness.loadPageMap(fakePageJavaScript: growingPageJavaScript + Self.fakeOutlinePageJavaScript + Self.wiringOutlinePageJavaScript + """
        wirePage(makeElement("body", { children: [makeElement("ul", { classes: ["results"], children: [1, 2, 3].map(() => makeElement("li", { text: "result" })) })] }));
        """)
        try harness.runScript("globalThis.outlineOutcome = undefined; elfhubReadPageOutline('', true).then((outcome) => { globalThis.outlineOutcome = outcome; });")
        return try Self.decodedOutline(harness)
    }

    @Test func anOutlineWhoseLoadStoppedWhileThePageWasStillGrowingSaysSo() throws {
        // Slow batches without end: the 15 s run out while the page still grows.
        let stillGrowingOutline = try Self.outlineAfterLoadingTheWholePage(
            Self.growingPageJavaScript(growsOnEveryScroll: false, batchCount: "Infinity"))
        #expect(stillGrowingOutline.contains("\nstill loading: the page was still loading more when the load stopped after "))
        #expect(stillGrowingOutline.contains(" screens; load a list by its items (elfhub.loadAll), never the page to its end\n"))
        #expect(!stillGrowingOutline.contains("endless:"))
        // A long page that didn't grow is only long: no such fact.
        let longOutline = try Self.outlineAfterLoadingTheWholePage(
            Self.growingPageJavaScript(growsOnEveryScroll: false, startingScreenCount: 20))
        #expect(!longOutline.contains("still loading"))
        #expect(longOutline.contains("list: ul.results > li (3 now)"))
    }

    @Test func theCodesAnswerSaysHowTheWholePageLoadBeforeItEnded() throws {
        let harness = try ExtensionJavaScriptHarness()
        let codeOutcome: [String: Any] = ["ok": true, "json": "[1,2,3]", "url": Self.linkedInFeed]
        let loadOutcome: [String: Any] = ["complete": false, "endless": true, "screens": 12, "pressedButtons": 0]
        let argumentsJSON = String(decoding: try JSONSerialization.data(withJSONObject: [codeOutcome, [String](), loadOutcome]), as: UTF8.self)
        let answer = try #require(try harness.callServiceWorkerFunction("pageCodeAnswer", argumentsJSON: argumentsJSON).get() as? [String: Any])
        #expect(answer["wholePageLoad"] as? [String: Bool] == ["complete": false, "endless": true])
        // A run that didn't load the whole page first (runPageCode passes null) says nothing about a load.
        let withoutLoadJSON = String(decoding: try JSONSerialization.data(withJSONObject: [codeOutcome, [String](), NSNull()]), as: UTF8.self)
        let answerWithoutLoad = try #require(try harness.callServiceWorkerFunction("pageCodeAnswer", argumentsJSON: withoutLoadJSON).get() as? [String: Any])
        #expect(answerWithoutLoad["wholePageLoad"] == nil)
        #expect(answerWithoutLoad["resultJSON"] as? String == "[1,2,3]")
    }

    /// Page code that fakes a list of two items next to one button the kit's own selector matches, calls
    /// `elfhub.loadAll` with that selector, and returns how many times the button was pressed. Pressing it adds an item,
    /// and the total of 3 ends the run, so a pressed button can't loop for ever.
    private func pageCodeWithAKitsOwnMoreButton(label: String, isInsideALink: Bool) -> String {
        return """
        const fakeItems = [];
        const fakeParent = {
          contains: (element) => fakeItems.includes(element),
          parentElement: null,
          querySelectorAll: () => [],
          querySelector: (selector) => selector === "button.kits-own" ? fakeButton : null
        };
        const makeItem = () => ({
          parentElement: fakeParent,
          scrollHeight: 0,
          clientHeight: 0,
          querySelectorAll: () => [],
          scrollIntoView() {}
        });
        fakeItems.push(makeItem(), makeItem());
        let pressCount = 0;
        const fakeButton = {
          innerText: \(try! Self.javaScriptStringLiteral(label)),
          disabled: false,
          offsetParent: {},
          getAttribute: () => null,
          closest: (selector) => \(isInsideALink ? "selector === \"a[href]\" ? {} : null" : "null"),
          click() { pressCount += 1; fakeItems.push(makeItem()); }
        };
        document.querySelectorAll = (selector) => selector === "li.kits-item" ? fakeItems : [];
        await elfhub.loadAll("li.kits-item", { total: 3, moreButton: "button.kits-own" });
        return pressCount;
        """
    }

    private static func javaScriptStringLiteral(_ text: String) throws -> String {
        return String(decoding: try JSONSerialization.data(withJSONObject: [text]), as: UTF8.self)
            .dropFirst().dropLast().description
    }

    @Test func aKitsOwnMoreButtonThatIsntAShowMoreButtonIsNeverPressed() throws {
        let harness = try ExtensionJavaScriptHarness()
        let outcome = try harness.runWrappedPageCode(
            pageCodeWithAKitsOwnMoreButton(label: "Withdraw", isInsideALink: false), timeoutMilliseconds: 30000)
        #expect(outcome["json"] as? String == "0")
    }

    @Test func aKitsOwnMoreButtonInsideALinkIsNeverPressed() throws {
        let harness = try ExtensionJavaScriptHarness()
        let outcome = try harness.runWrappedPageCode(
            pageCodeWithAKitsOwnMoreButton(label: "Show more", isInsideALink: true), timeoutMilliseconds: 30000)
        #expect(outcome["json"] as? String == "0")
    }

    @Test func aKitsOwnShowMoreButtonIsStillPressed() throws {
        let harness = try ExtensionJavaScriptHarness()
        let outcome = try harness.runWrappedPageCode(
            pageCodeWithAKitsOwnMoreButton(label: "Show more results", isInsideALink: false), timeoutMilliseconds: 30000)
        let pressCount = Int(outcome["json"] as? String ?? "") ?? 0
        #expect(pressCount >= 1)
    }

    // MARK: - A request whose time ran out

    /// Replaces `chrome` with a fake for a runPageCode or pageOutline request in tab 41 (one the extension opened), and
    /// `setTimeout` with one that holds its callbacks in `heldTimeouts` until the test calls them. Every chrome step is
    /// listed in `calledChromeSteps` (an executeScript by the name of the function it runs, else "page_map.js"); the first
    /// step named `heldStepName` answers only once the test calls `heldStepReleases[0]()`. What handleRequest posts is in
    /// `postedMessages`, and the error answerRequest's promise ended with in `answerRequestError`.
    private static func installFakeChromeForATimedOutRequest(_ harness: ExtensionJavaScriptHarness, heldStepName: String) throws {
        try harness.loadServiceWorkerFunctions(["handleRequest", "readPasswordFieldValuesInPage", "loadWholePageInPage", "readPageOutlineInPage"])
        let heldStepNameLiteral = try Self.javaScriptStringLiteral(heldStepName)
        try harness.runScript("""
        globalThis.heldTimeouts = [];
        globalThis.setTimeout = (callback) => { heldTimeouts.push(callback); return heldTimeouts.length; };
        globalThis.clearTimeout = () => {};
        globalThis.postedMessages = [];
        globalThis.fakePort = { postMessage: (message) => { postedMessages.push(message); } };
        globalThis.calledChromeSteps = [];
        globalThis.heldStepReleases = [];
        globalThis.answerRequestError = null;
        // JavaScriptCore has no URL; runPageCode only reads a web address's host.
        if (typeof URL === "undefined") {
          globalThis.URL = class { constructor(address) { this.hostname = /^https?:\\/\\/([^/?#]+)/i.exec(address)[1]; } };
        }
        const originalAnswerRequest = answerRequest;
        answerRequest = (...requestArguments) => {
          const answerPromise = originalAnswerRequest(...requestArguments);
          answerPromise.catch((error) => { answerRequestError = String(error && error.message); });
          return answerPromise;
        };
        globalThis.answerStep = (stepName, answer) => {
          calledChromeSteps.push(stepName);
          if (stepName !== \(heldStepNameLiteral) || heldStepReleases.length > 0) return Promise.resolve(answer);
          return new Promise((resolve) => { heldStepReleases.push(() => resolve(answer)); });
        };
        globalThis.chrome = {
          storage: { session: { get: async (key) => ({ [key]: { "41": { openedAt: 1, tookFocus: false, ownWindowId: null } } }) } },
          tabs: { get: (tabIdentifier) => answerStep("tabs.get", { id: tabIdentifier, url: "https://www.linkedin.com/feed/" }) },
          scripting: {
            executeScript: (details) => answerStep(details.func ? details.func.name : "page_map.js",
              [{ frameId: 0, result: details.func === loadWholePageInPage ? { complete: true, endless: false } : [] }]),
          },
          userScripts: {
            getScripts: async () => [],
            configureWorld: async () => { calledChromeSteps.push("configureWorld"); },
            execute: async () => {
              calledChromeSteps.push("execute");
              return [{ result: { ok: true, json: "1", url: "https://www.linkedin.com/feed/" } }];
            },
          },
        };
        """)
    }

    @Test func aPageCommandWhosePasswordReadAnsweredAfterItsRequestTimedOutNeverRuns() throws {
        let harness = try ExtensionJavaScriptHarness()
        try Self.installFakeChromeForATimedOutRequest(harness, heldStepName: "readPasswordFieldValuesInPage")
        try harness.runScript("""
        handleRequest(fakePort, { id: 7, type: "runPageCode", tabId: 41, expectedHost: "www.linkedin.com", timeoutMilliseconds: 30000,
          code: "document.querySelector('button.withdraw').click(); return 1;" });
        """)
        // The read of the page's password fields before the run is still out when the request's time runs out.
        let stepsUpToTheRead = #"["tabs.get","page_map.js","page_map.js","readPasswordFieldValuesInPage"]"#
        #expect(try harness.readJSON("calledChromeSteps") == stepsUpToTheRead)
        #expect(try harness.readJSON("postedMessages") == "[]")
        try harness.runScript("heldTimeouts[0]();")
        #expect(try harness.readJSON("postedMessages") == #"[{"id":7,"ok":false,"error":"timed out"}]"#)
        // The read answers after elfhub was told the request failed: the code's world isn't set up and the code never runs.
        try harness.runScript("heldStepReleases[0]();")
        try harness.runScript("")
        #expect(try harness.readJSON("calledChromeSteps") == stepsUpToTheRead)
        #expect(try harness.readJSON("answerRequestError") == "\"the request timed out\"")
        #expect(try harness.readJSON("postedMessages") == #"[{"id":7,"ok":false,"error":"timed out"}]"#)
    }

    @Test func aPageCommandWhoseTabAnsweredAfterItsRequestTimedOutNeverLoadsThePage() throws {
        let harness = try ExtensionJavaScriptHarness()
        try Self.installFakeChromeForATimedOutRequest(harness, heldStepName: "tabs.get")
        try harness.runScript("""
        handleRequest(fakePort, { id: 8, type: "runPageCode", tabId: 41, expectedHost: "www.linkedin.com", timeoutMilliseconds: 30000,
          loadWholePageFirst: true, code: "return 1;" });
        """)
        #expect(try harness.readJSON("calledChromeSteps") == #"["tabs.get"]"#)
        try harness.runScript("heldTimeouts[0]();")
        #expect(try harness.readJSON("postedMessages") == #"[{"id":8,"ok":false,"error":"timed out"}]"#)
        // The tab answers late: the page is never scrolled through (the whole-page load), read or run in.
        try harness.runScript("heldStepReleases[0]();")
        try harness.runScript("")
        #expect(try harness.readJSON("calledChromeSteps") == #"["tabs.get"]"#)
        #expect(try harness.readJSON("answerRequestError") == "\"the request timed out\"")
    }

    @Test func aPageCommandWhosePageMapAnsweredAfterItsRequestTimedOutNeverLoadsThePage() throws {
        let harness = try ExtensionJavaScriptHarness()
        try Self.installFakeChromeForATimedOutRequest(harness, heldStepName: "page_map.js")
        try harness.runScript("""
        handleRequest(fakePort, { id: 9, type: "runPageCode", tabId: 41, expectedHost: "www.linkedin.com", timeoutMilliseconds: 30000,
          loadWholePageFirst: true, code: "return 1;" });
        """)
        // page_map.js goes in first (waiting for the page's document), and is still going in when the time runs out.
        #expect(try harness.readJSON("calledChromeSteps") == #"["tabs.get","page_map.js"]"#)
        try harness.runScript("heldTimeouts[0]();")
        #expect(try harness.readJSON("postedMessages") == #"[{"id":9,"ok":false,"error":"timed out"}]"#)
        // It goes in late: the whole-page load that would scroll the page and press its Show more buttons never starts.
        try harness.runScript("heldStepReleases[0]();")
        try harness.runScript("")
        #expect(try harness.readJSON("calledChromeSteps") == #"["tabs.get","page_map.js"]"#)
        #expect(try harness.readJSON("answerRequestError") == "\"the request timed out\"")
    }

    @Test func anOutlineWithLoadAllWhoseRequestTimedOutNeverLoadsThePage() throws {
        // Held: the tab, then page_map.js going in; either answers after the request's time ran out.
        let stepsByHeldStep = ["tabs.get": #"["tabs.get"]"#, "page_map.js": #"["tabs.get","page_map.js"]"#]
        for (heldStepName, expectedSteps) in stepsByHeldStep {
            let harness = try ExtensionJavaScriptHarness()
            try Self.installFakeChromeForATimedOutRequest(harness, heldStepName: heldStepName)
            try harness.runScript("""
            handleRequest(fakePort, { id: 10, type: "pageOutline", tabId: 41, expectedHost: "www.linkedin.com", within: "", loadAll: true });
            """)
            #expect(try harness.readJSON("calledChromeSteps") == expectedSteps, "\(heldStepName)")
            try harness.runScript("heldTimeouts[0]();")
            #expect(try harness.readJSON("postedMessages") == #"[{"id":10,"ok":false,"error":"timed out"}]"#, "\(heldStepName)")
            // The page is never scrolled through nor its Show more buttons pressed: the outline isn't read at all.
            try harness.runScript("heldStepReleases[0]();")
            try harness.runScript("")
            #expect(try harness.readJSON("calledChromeSteps") == expectedSteps, "\(heldStepName)")
            #expect(try harness.readJSON("answerRequestError") == "\"the request timed out\"", "\(heldStepName)")
        }
    }

    // MARK: - Tabs and windows the extension opened

    private func closeOpenedTab(
        harness: ExtensionJavaScriptHarness, tabIdentifier: Int
    ) throws -> [String: Any] {
        let result = try harness.callAsyncFunction("closeOpenedTab", argumentsJSON: "[\(tabIdentifier)]")
        return try #require(try result.get() as? [String: Any])
    }

    @Test func aWindowOfItsOwnIsClosedUnlessTheUserWentIntoIt() throws {
        let harness = try ExtensionJavaScriptHarness()
        try harness.installFakeChromeForOpenedTabs(
            storedRecordsJSON: """
            { "41": { "openedAt": 1, "tookFocus": false, "ownWindowId": 7 },
              "42": { "openedAt": 1, "tookFocus": false, "ownWindowId": null } }
            """,
            tabsJSON: """
            { "41": { "id": 41, "windowId": 7, "active": true }, "42": { "id": 42, "windowId": 3, "active": false } }
            """,
            windowsJSON: """
            { "7": { "id": 7, "type": "normal", "state": "minimized", "focused": false },
              "3": { "id": 3, "type": "normal", "state": "normal", "focused": true } }
            """
        )
        // A minimized window made for the tab (no normal window was open): nobody went into it, so it closes.
        let minimizedWindowAnswer = try closeOpenedTab(harness: harness, tabIdentifier: 41)
        #expect(minimizedWindowAnswer["closed"] as? Bool == true)
        #expect(try harness.readJSON("removedTabIdentifiers") == "[41]")
        #expect(try harness.readJSON("Object.keys(sessionStore.elfhubOpenedTabs || {})") == "[\"42\"]")

        // A tab in the user's window that they never went to closes too.
        let backgroundTabAnswer = try closeOpenedTab(harness: harness, tabIdentifier: 42)
        #expect(backgroundTabAnswer["closed"] as? Bool == true)
        #expect(try harness.readJSON("removedTabIdentifiers") == "[41,42]")
        #expect(try harness.readJSON("Object.keys(sessionStore.elfhubOpenedTabs || {})") == "[]")

        // The user brought that window in front: the tab is theirs, so it is kept and forgotten.
        try harness.installFakeChromeForOpenedTabs(
            storedRecordsJSON: "{ \"41\": { \"openedAt\": 1, \"tookFocus\": false, \"ownWindowId\": 7 } }",
            tabsJSON: "{ \"41\": { \"id\": 41, \"windowId\": 7, \"active\": true } }",
            windowsJSON: "{ \"7\": { \"id\": 7, \"type\": \"normal\", \"state\": \"normal\", \"focused\": true } }"
        )
        let wentIntoItAnswer = try closeOpenedTab(harness: harness, tabIdentifier: 41)
        #expect(wentIntoItAnswer["closed"] as? Bool == false)
        #expect(wentIntoItAnswer["keptForUser"] as? Bool == true)
        #expect(try harness.readJSON("removedTabIdentifiers") == "[]")
        #expect(try harness.readJSON("Object.keys(sessionStore.elfhubOpenedTabs || {})") == "[]")
    }

    @Test func aTabThatCouldNotBeRemovedStaysRememberedForTheSweep() throws {
        let harness = try ExtensionJavaScriptHarness()
        try harness.installFakeChromeForOpenedTabs(
            storedRecordsJSON: "{ \"41\": { \"openedAt\": 1, \"tookFocus\": false, \"ownWindowId\": 7 } }",
            tabsJSON: "{ \"41\": { \"id\": 41, \"windowId\": 7, \"active\": true } }",
            windowsJSON: "{ \"7\": { \"id\": 7, \"type\": \"popup\", \"state\": \"normal\", \"focused\": false } }",
            failsToRemove: true
        )
        let answer = try closeOpenedTab(harness: harness, tabIdentifier: 41)
        #expect(answer["closed"] as? Bool == false)
        #expect(try harness.readJSON("removedTabIdentifiers") == "[]")
        #expect(try harness.readJSON("Object.keys(sessionStore.elfhubOpenedTabs || {})") == "[\"41\"]")
    }

    /// What closing tab 41 does, for a record, the tab and its window (nil: the window can't be read).
    private func closingTab41(
        recordJSON: String, tabWindowIdentifier: Int, tabIsActive: Bool, windowJSON: String?
    ) throws -> (answer: [String: Any], removedTabIdentifiers: String, storedRecordIdentifiers: String) {
        let harness = try ExtensionJavaScriptHarness()
        try harness.installFakeChromeForOpenedTabs(
            storedRecordsJSON: "{ \"41\": \(recordJSON) }",
            tabsJSON: "{ \"41\": { \"id\": 41, \"windowId\": \(tabWindowIdentifier), \"active\": \(tabIsActive) } }",
            windowsJSON: windowJSON.map { "{ \"\(tabWindowIdentifier)\": \($0) }" } ?? "{}"
        )
        let answer = try closeOpenedTab(harness: harness, tabIdentifier: 41)
        return (
            answer,
            try harness.readJSON("removedTabIdentifiers"),
            try harness.readJSON("Object.keys(sessionStore.elfhubOpenedTabs || {})")
        )
    }

    private static let ownWindowRecordJSON = "{ \"openedAt\": 1, \"tookFocus\": false, \"ownWindowId\": 7 }"
    private static let focusTakingRecordJSON = "{ \"openedAt\": 1, \"tookFocus\": true, \"ownWindowId\": 7 }"

    @Test func aRestoredUnfocusedNormalWindowMadeForTheTabIsKeptForTheUser() throws {
        let outcome = try closingTab41(
            recordJSON: Self.ownWindowRecordJSON, tabWindowIdentifier: 7, tabIsActive: true,
            windowJSON: "{ \"id\": 7, \"type\": \"normal\", \"state\": \"normal\", \"focused\": false }")
        #expect(outcome.answer["closed"] as? Bool == false)
        #expect(outcome.answer["keptForUser"] as? Bool == true)
        #expect(outcome.removedTabIdentifiers == "[]")
        #expect(outcome.storedRecordIdentifiers == "[]")
    }

    @Test func aRestoredNormalWindowMadeForTheTabWithAnotherTabInFrontIsClosed() throws {
        let outcome = try closingTab41(
            recordJSON: Self.ownWindowRecordJSON, tabWindowIdentifier: 7, tabIsActive: false,
            windowJSON: "{ \"id\": 7, \"type\": \"normal\", \"state\": \"normal\", \"focused\": true }")
        #expect(outcome.answer["closed"] as? Bool == true)
        #expect(outcome.removedTabIdentifiers == "[41]")
        #expect(outcome.storedRecordIdentifiers == "[]")
    }

    @Test func aPopupMadeForTheTabIsKeptOnceTheUserWentIntoItAndClosedWhileMinimized() throws {
        let focusedPopup = try closingTab41(
            recordJSON: Self.ownWindowRecordJSON, tabWindowIdentifier: 7, tabIsActive: true,
            windowJSON: "{ \"id\": 7, \"type\": \"popup\", \"state\": \"normal\", \"focused\": true }")
        #expect(focusedPopup.answer["closed"] as? Bool == false)
        #expect(focusedPopup.answer["keptForUser"] as? Bool == true)
        #expect(focusedPopup.removedTabIdentifiers == "[]")
        #expect(focusedPopup.storedRecordIdentifiers == "[]")
        for isFocused in [false, true] {
            let minimizedPopup = try closingTab41(
                recordJSON: Self.ownWindowRecordJSON, tabWindowIdentifier: 7, tabIsActive: true,
                windowJSON: "{ \"id\": 7, \"type\": \"popup\", \"state\": \"minimized\", \"focused\": \(isFocused) }")
            #expect(minimizedPopup.answer["closed"] as? Bool == true)
            #expect(minimizedPopup.removedTabIdentifiers == "[41]")
            #expect(minimizedPopup.storedRecordIdentifiers == "[]")
        }
    }

    @Test func aStillMinimizedWindowMadeForTheTabIsClosedEvenWhenFocused() throws {
        for isFocused in [false, true] {
            let outcome = try closingTab41(
                recordJSON: Self.ownWindowRecordJSON, tabWindowIdentifier: 7, tabIsActive: true,
                windowJSON: "{ \"id\": 7, \"type\": \"normal\", \"state\": \"minimized\", \"focused\": \(isFocused) }")
            #expect(outcome.answer["closed"] as? Bool == true)
            #expect(outcome.removedTabIdentifiers == "[41]")
            #expect(outcome.storedRecordIdentifiers == "[]")
        }
    }

    @Test func aTabDraggedOutOfItsWindowIsKeptWhenActiveAndClosedWhenNot() throws {
        let userWindowJSON = "{ \"id\": 3, \"type\": \"normal\", \"state\": \"normal\", \"focused\": false }"
        let activeOutcome = try closingTab41(
            recordJSON: Self.ownWindowRecordJSON, tabWindowIdentifier: 3, tabIsActive: true, windowJSON: userWindowJSON)
        #expect(activeOutcome.answer["keptForUser"] as? Bool == true)
        #expect(activeOutcome.removedTabIdentifiers == "[]")
        #expect(activeOutcome.storedRecordIdentifiers == "[]")
        let inactiveOutcome = try closingTab41(
            recordJSON: Self.ownWindowRecordJSON, tabWindowIdentifier: 3, tabIsActive: false, windowJSON: userWindowJSON)
        #expect(inactiveOutcome.answer["closed"] as? Bool == true)
        #expect(inactiveOutcome.removedTabIdentifiers == "[41]")
    }

    @Test func aTabThatTookFocusIsClosedInItsOwnWindowAndKeptWhenDraggedIntoTheUsersWindow() throws {
        let inOwnWindow = try closingTab41(
            recordJSON: Self.focusTakingRecordJSON, tabWindowIdentifier: 7, tabIsActive: true,
            windowJSON: "{ \"id\": 7, \"type\": \"popup\", \"state\": \"normal\", \"focused\": true }")
        #expect(inOwnWindow.answer["closed"] as? Bool == true)
        #expect(inOwnWindow.removedTabIdentifiers == "[41]")
        #expect(inOwnWindow.storedRecordIdentifiers == "[]")
        let dragged = try closingTab41(
            recordJSON: Self.focusTakingRecordJSON, tabWindowIdentifier: 3, tabIsActive: true,
            windowJSON: "{ \"id\": 3, \"type\": \"normal\", \"state\": \"normal\", \"focused\": true }")
        #expect(dragged.answer["keptForUser"] as? Bool == true)
        #expect(dragged.removedTabIdentifiers == "[]")
        #expect(dragged.storedRecordIdentifiers == "[]")
    }

    @Test func aTabThatIsGoneIsForgottenAndAWindowThatCantBeReadKeepsTheRecord() throws {
        let harness = try ExtensionJavaScriptHarness()
        try harness.installFakeChromeForOpenedTabs(
            storedRecordsJSON: "{ \"41\": \(Self.ownWindowRecordJSON) }", tabsJSON: "{}", windowsJSON: "{}")
        let goneAnswer = try closeOpenedTab(harness: harness, tabIdentifier: 41)
        #expect(goneAnswer["closed"] as? Bool == false)
        #expect(try harness.readJSON("removedTabIdentifiers") == "[]")
        #expect(try harness.readJSON("Object.keys(sessionStore.elfhubOpenedTabs || {})") == "[]")

        // The tab is still in its own window but that window can't be read: nothing is removed, and the sweep retries.
        let unreadableWindow = try closingTab41(
            recordJSON: Self.ownWindowRecordJSON, tabWindowIdentifier: 7, tabIsActive: true, windowJSON: nil)
        #expect(unreadableWindow.answer["closed"] as? Bool == false)
        #expect(unreadableWindow.answer["keptForUser"] == nil)
        #expect(unreadableWindow.removedTabIdentifiers == "[]")
        #expect(unreadableWindow.storedRecordIdentifiers == "[\"41\"]")
    }

    @Test func aTabOpenedAfterTheRequestTimedOutIsClosedOnceItsAnswerArrives() throws {
        let harness = try ExtensionJavaScriptHarness()
        try harness.installFakeChromeForOpenedTabs(
            storedRecordsJSON: "{ \"41\": \(Self.ownWindowRecordJSON) }",
            tabsJSON: "{ \"41\": { \"id\": 41, \"windowId\": 7, \"active\": true } }",
            windowsJSON: "{ \"7\": { \"id\": 7, \"type\": \"normal\", \"state\": \"minimized\", \"focused\": false } }")
        try harness.loadServiceWorkerFunctions(["closeTabOnceOpened"])
        try harness.runScript("""
        globalThis.closeSettled = "pending";
        closeTabOnceOpened(Promise.resolve({ tabId: 41 })).then(() => { globalThis.closeSettled = "resolved"; }, () => { globalThis.closeSettled = "rejected"; });
        """)
        try harness.runScript("")
        #expect(try harness.readJSON("closeSettled") == "\"resolved\"")
        #expect(try harness.readJSON("removedTabIdentifiers") == "[41]")
        #expect(try harness.readJSON("Object.keys(sessionStore.elfhubOpenedTabs || {})") == "[]")

        // An open that failed has no tab to close: nothing is removed and the returned promise still resolves.
        try harness.runScript("""
        globalThis.closeSettled = "pending";
        closeTabOnceOpened(Promise.reject(new Error("the page didn't open"))).then(() => { globalThis.closeSettled = "resolved"; }, () => { globalThis.closeSettled = "rejected"; });
        """)
        try harness.runScript("")
        #expect(try harness.readJSON("closeSettled") == "\"resolved\"")
        #expect(try harness.readJSON("removedTabIdentifiers") == "[41]")
    }

    // MARK: - The visibility helper of a kit's hidden tab

    /// Loads `addVisibilityHelperAtCommit` with a fake chrome: session storage holding `storedRecordsJSON`, and
    /// userScripts.execute recording its calls and answering for the document it was asked for (or as
    /// `executeAnswerJavaScript`, a function of the injection, says). Tab 41 was opened hidden by this worker.
    private func visibilityHelperHarness(
        storedRecordsJSON: String, userScriptsAllowed: Bool = true,
        executeAnswerJavaScript: String = "(injection) => [{ frameId: 0, documentId: injection.target.documentIds[0] }]"
    ) throws -> ExtensionJavaScriptHarness {
        let harness = try ExtensionJavaScriptHarness()
        try harness.loadServiceWorkerFunctions(["addVisibilityHelperAtCommit", "pageHeldTheVisibilityHelper"])
        try harness.runScript("""
        globalThis.URL = class { constructor(address) { this.hostname = /^https?:\\/\\/([^/?#]+)/i.exec(address)[1]; } };
        globalThis.sessionStore = { elfhubOpenedTabs: \(storedRecordsJSON) };
        globalThis.storageReads = 0;
        globalThis.executeCalls = [];
        globalThis.executeAnswer = \(executeAnswerJavaScript);
        globalThis.chrome = {
          storage: { session: { get: async (key) => { storageReads += 1; return { [key]: JSON.parse(JSON.stringify(sessionStore[key] ?? {})) }; } } },
          userScripts: \(userScriptsAllowed ? """
            { getScripts: async () => [], execute: async (injection) => { executeCalls.push(injection); return executeAnswer(injection); } }
            """ : "undefined"),
        };
        KIT_TABS_OPENED_HIDDEN.add(41);
        """)
        return harness
    }

    /// What `addVisibilityHelperAtCommit` did for one top-frame commit: whether it said the page holds the helper, the
    /// userScripts.execute calls it made, as JSON, and the documents now known to hold it.
    private func visibilityHelperCommit(
        storedRecordsJSON: String, detailsJSON: String, userScriptsAllowed: Bool = true
    ) throws -> (added: Bool, executeCalls: String, documentsWithTheHelper: String) {
        let harness = try visibilityHelperHarness(storedRecordsJSON: storedRecordsJSON, userScriptsAllowed: userScriptsAllowed)
        let result = try harness.callAsyncFunction("addVisibilityHelperAtCommit", argumentsJSON: "[\(detailsJSON)]")
        return (
            try result.get() as? Bool == true,
            try harness.readJSON("executeCalls"),
            try harness.readJSON("Array.from(DOCUMENTS_GIVEN_THE_VISIBILITY_HELPER.keys())")
        )
    }

    private static let hiddenKitTabRecordJSON = """
        { "41": { "openedAt": 1, "tookFocus": false, "ownWindowId": null, "opensHidden": true, "openedHost": "www.linkedin.com",
                  "siteHosts": ["www.linkedin.com"] } }
        """
    private static let invitationsCommitJSON = """
        { "tabId": 41, "frameId": 0, "url": "https://www.linkedin.com/mynetwork/invitation-manager/", "documentId": "document-1" }
        """

    @Test func helperNotInjectedIntoAUsersOwnTab() throws {
        // A tab the extension opened hidden for a kit command gets it, in the page's own world, as early as Chrome allows,
        // in the one document that committed.
        let hiddenKitTab = try visibilityHelperCommit(storedRecordsJSON: Self.hiddenKitTabRecordJSON, detailsJSON: Self.invitationsCommitJSON)
        #expect(hiddenKitTab.added)
        #expect(hiddenKitTab.executeCalls
            == #"[{"target":{"tabId":41,"documentIds":["document-1"]},"world":"MAIN","injectImmediately":true,"js":[{"file":"kit-tab-visibility-helper.js"}]}]"#)
        #expect(hiddenKitTab.documentsWithTheHelper == #"["document-1"]"#)

        // The user's own tab: the extension never opened it.
        let usersOwnTab = try visibilityHelperCommit(
            storedRecordsJSON: Self.hiddenKitTabRecordJSON,
            detailsJSON: #"{ "tabId": 7, "frameId": 0, "url": "https://www.linkedin.com/feed/", "documentId": "document-7" }"#)
        #expect(!usersOwnTab.added)
        #expect(usersOwnTab.executeCalls == "[]")

        // A kit tab shown in a small window of its own, or put in front because the user said yes to seeing it, and a
        // record from before the extension kept how a tab was opened.
        for recordJSON in [
            #"{ "41": { "openedAt": 1, "tookFocus": false, "ownWindowId": 7, "opensHidden": false, "openedHost": "www.linkedin.com" } }"#,
            #"{ "41": { "openedAt": 1, "tookFocus": true, "ownWindowId": 7, "opensHidden": true, "openedHost": "www.linkedin.com" } }"#,
            #"{ "41": { "openedAt": 1, "tookFocus": false, "ownWindowId": null } }"#,
            #"{ "41": 1 }"#,
        ] {
            let outcome = try visibilityHelperCommit(storedRecordsJSON: recordJSON, detailsJSON: Self.invitationsCommitJSON)
            #expect(!outcome.added, "\(recordJSON)")
            #expect(outcome.executeCalls == "[]", "\(recordJSON)")
        }

        // A subframe's page load, a page that went to another site (a sign-in page), a subdomain the kit doesn't list, a
        // page that isn't a web page, a commit that names no document, and a browser that doesn't let the extension run
        // user scripts.
        for detailsJSON in [
            #"{ "tabId": 41, "frameId": 3, "url": "https://www.linkedin.com/frame", "documentId": "document-2" }"#,
            #"{ "tabId": 41, "frameId": 0, "url": "https://accounts.example.com/sign-in", "documentId": "document-2" }"#,
            #"{ "tabId": 41, "frameId": 0, "url": "https://notlinkedin.com/", "documentId": "document-2" }"#,
            #"{ "tabId": 41, "frameId": 0, "url": "https://ads.linkedin.com/", "documentId": "document-2" }"#,
            #"{ "tabId": 41, "frameId": 0, "url": "about:blank", "documentId": "document-2" }"#,
            #"{ "tabId": 41, "frameId": 0, "url": "https://www.linkedin.com/feed/" }"#,
        ] {
            let outcome = try visibilityHelperCommit(storedRecordsJSON: Self.hiddenKitTabRecordJSON, detailsJSON: detailsJSON)
            #expect(!outcome.added, "\(detailsJSON)")
            #expect(outcome.executeCalls == "[]", "\(detailsJSON)")
            #expect(outcome.documentsWithTheHelper == "[]", "\(detailsJSON)")
        }
        let withoutUserScripts = try visibilityHelperCommit(
            storedRecordsJSON: Self.hiddenKitTabRecordJSON, detailsJSON: Self.invitationsCommitJSON, userScriptsAllowed: false)
        #expect(!withoutUserScripts.added)
        #expect(withoutUserScripts.documentsWithTheHelper == "[]")

        // The kit's own site without "www." is still that site.
        let sameSite = try visibilityHelperCommit(
            storedRecordsJSON: Self.hiddenKitTabRecordJSON,
            detailsJSON: #"{ "tabId": 41, "frameId": 0, "url": "https://linkedin.com/mynetwork/", "documentId": "document-2" }"#)
        #expect(sameSite.added)
        // A record without the kit's sites (from an elfhub that didn't send them) allows only the host it opened.
        let openedHostOnlyRecordJSON = #"{ "41": { "openedAt": 1, "tookFocus": false, "ownWindowId": null, "opensHidden": true, "openedHost": "www.linkedin.com" } }"#
        #expect(try visibilityHelperCommit(storedRecordsJSON: openedHostOnlyRecordJSON, detailsJSON: Self.invitationsCommitJSON).added)
        #expect(!(try visibilityHelperCommit(
            storedRecordsJSON: openedHostOnlyRecordJSON,
            detailsJSON: #"{ "tabId": 41, "frameId": 0, "url": "https://ads.linkedin.com/", "documentId": "document-2" }"#).added))
    }

    @Test func aCommitInAnotherTabEndsBeforeAnyOtherWork() throws {
        let harness = try visibilityHelperHarness(storedRecordsJSON: Self.hiddenKitTabRecordJSON)
        try harness.loadServiceWorkerFunctions(["connectToElfhubAtStart"])
        try harness.runScript("""
        globalThis.connectCalls = 0;
        connectToElfhub = () => { connectCalls += 1; };
        globalThis.commitOutcome = "pending";
        addVisibilityHelperAtCommit({ tabId: 7, frameId: 0, url: "https://example.com/", documentId: "document-7" })
          .then((added) => { commitOutcome = added; });
        """)
        // Nothing read, nothing awaited, nothing injected.
        #expect(try harness.readJSON("storageReads") == "0")
        #expect(try harness.readJSON("executeCalls.length") == "0")
        #expect(try harness.readJSON("commitOutcome") == "false")
        // A worker woken for such a commit doesn't connect to elfhub for it (which would start elfhub's bridge program).
        #expect(try harness.readJSON("WORKER_WAKE.pageCommitOutsideKitTabs") == "true")
        try harness.runScript("connectToElfhubAtStart();")
        #expect(try harness.readJSON("connectCalls") == "0")
        // Woken for anything else, it connects as before.
        try harness.runScript("WORKER_WAKE.pageCommitOutsideKitTabs = false; connectToElfhubAtStart();")
        #expect(try harness.readJSON("connectCalls") == "1")
        // A commit in a subframe of any tab ends there too.
        try harness.runScript("WORKER_WAKE.pageCommitOutsideKitTabs = false; addVisibilityHelperAtCommit({ tabId: 41, frameId: 2, url: \"https://www.linkedin.com/\", documentId: \"document-9\" });")
        #expect(try harness.readJSON("storageReads") == "0")
    }

    @Test func theHelperGoesOnlyIntoTheDocumentThatCommittedAndIsReportedFromWhatRan() throws {
        // A newer page load in the tab while the helper was being added: the older document is no longer the tab's
        // latest, so the tab isn't written down as holding it.
        let raceHarness = try visibilityHelperHarness(
            storedRecordsJSON: Self.hiddenKitTabRecordJSON,
            executeAnswerJavaScript: """
            (injection) => {
              if (injection.target.documentIds[0] === "document-1") {
                return new Promise((resolve) => { globalThis.finishFirstInjection = () => resolve([{ frameId: 0, documentId: "document-1" }]); });
              }
              return [{ frameId: 0, documentId: injection.target.documentIds[0] }];
            }
            """)
        try raceHarness.runScript("""
        globalThis.outcomes = {};
        addVisibilityHelperAtCommit(\(Self.invitationsCommitJSON)).then((added) => { outcomes.first = added; });
        """)
        try raceHarness.runScript("""
        addVisibilityHelperAtCommit({ tabId: 41, frameId: 0, url: "https://www.linkedin.com/feed/", documentId: "document-2" })
          .then((added) => { outcomes.second = added; });
        """)
        try raceHarness.runScript("finishFirstInjection();")
        try raceHarness.runScript("")
        #expect(try raceHarness.readJSON("outcomes") == #"{"second":true,"first":false}"#)
        #expect(try raceHarness.readJSON("Array.from(DOCUMENTS_GIVEN_THE_VISIBILITY_HELPER.keys())") == #"["document-2"]"#)
        // A run says it had the helper only when the document its code ran in is one that got it.
        #expect(try raceHarness.readJSON(#"pageHeldTheVisibilityHelper({ frameId: 0, documentId: "document-2" })"#) == "true")
        #expect(try raceHarness.readJSON(#"pageHeldTheVisibilityHelper({ frameId: 0, documentId: "document-1" })"#) == "false")
        #expect(try raceHarness.readJSON("pageHeldTheVisibilityHelper({ frameId: 0 })") == "false")
        #expect(try raceHarness.readJSON("pageHeldTheVisibilityHelper(undefined)") == "false")

        // The injection didn't run there (Chrome's error, or no answer for that document): not written down.
        for executeAnswerJavaScript in [
            #"(injection) => [{ frameId: 0, documentId: injection.target.documentIds[0], error: "Frame with ID 0 was removed." }]"#,
            "(injection) => []",
            #"(injection) => [{ frameId: 0, documentId: "another-document" }]"#,
            "(injection) => { throw new Error(\"No document with id\"); }",
        ] {
            let harness = try visibilityHelperHarness(storedRecordsJSON: Self.hiddenKitTabRecordJSON, executeAnswerJavaScript: executeAnswerJavaScript)
            let result = try harness.callAsyncFunction("addVisibilityHelperAtCommit", argumentsJSON: "[\(Self.invitationsCommitJSON)]")
            #expect(try result.get() as? Bool == false, "\(executeAnswerJavaScript)")
            #expect(try harness.readJSON("DOCUMENTS_GIVEN_THE_VISIBILITY_HELPER.size") == "0", "\(executeAnswerJavaScript)")
        }

        // The same document committed again (restored from the back/forward cache) still holds the helper: it isn't
        // added twice.
        let restoredHarness = try visibilityHelperHarness(storedRecordsJSON: Self.hiddenKitTabRecordJSON)
        #expect(try restoredHarness.callAsyncFunction("addVisibilityHelperAtCommit", argumentsJSON: "[\(Self.invitationsCommitJSON)]").get() as? Bool == true)
        #expect(try restoredHarness.callAsyncFunction("addVisibilityHelperAtCommit", argumentsJSON: "[\(Self.invitationsCommitJSON)]").get() as? Bool == true)
        #expect(try restoredHarness.readJSON("executeCalls.length") == "1")
    }

    @Test func aPageThatCommitsBeforeItsTabIsWrittenDownStillGetsTheHelper() throws {
        let harness = try visibilityHelperHarness(storedRecordsJSON: "{}")
        try harness.runScript("""
        // openKitTab is still saving the tab's record when its page commits; the tab isn't in the worker's set yet.
        KIT_TABS_OPENED_HIDDEN.delete(41);
        let recordSaved;
        KIT_TAB_RECORDS_BEING_SAVED.add(new Promise((resolve) => { recordSaved = resolve; }));
        globalThis.commitOutcome = "pending";
        addVisibilityHelperAtCommit(\(Self.invitationsCommitJSON)).then((added) => { globalThis.commitOutcome = added; });
        """)
        try harness.runScript("")
        #expect(try harness.readJSON("commitOutcome") == "\"pending\"")
        try harness.runScript("""
        sessionStore.elfhubOpenedTabs = \(Self.hiddenKitTabRecordJSON);
        KIT_TABS_OPENED_HIDDEN.add(41);
        recordSaved();
        """)
        try harness.runScript("")
        #expect(try harness.readJSON("commitOutcome") == "true")
        #expect(try harness.readJSON("executeCalls.length") == "1")
    }

    @Test func aKitTabKeptForTheUserIsToldToStopTheHelper() throws {
        let harness = try ExtensionJavaScriptHarness()
        try harness.loadServiceWorkerFunctions(["sendVisibilityHelperStopInPage"])
        // The user went to the tab (it's the active one in their window): kept, and its helper told to stop.
        try harness.installFakeChromeForOpenedTabs(
            storedRecordsJSON: Self.hiddenKitTabRecordJSON,
            tabsJSON: #"{ "41": { "id": 41, "windowId": 1, "active": true }, "42": { "id": 42, "windowId": 1, "active": false } }"#,
            windowsJSON: #"{ "1": { "id": 1, "type": "normal", "state": "normal", "focused": true } }"#
        )
        try harness.runScript("""
        globalThis.scriptCalls = [];
        chrome.scripting = { executeScript: async (injection) => {
          scriptCalls.push({ target: injection.target, func: injection.func.name, args: injection.args, world: injection.world });
          return [];
        } };
        KIT_TABS_OPENED_HIDDEN.add(41);
        LATEST_COMMITTED_DOCUMENT_BY_TAB.set(41, "document-1");
        DOCUMENTS_GIVEN_THE_VISIBILITY_HELPER.set("document-1", 41);
        """)
        let kept = try harness.callAsyncFunction("closeOpenedTab", argumentsJSON: "[41]")
        #expect((try kept.get() as? [String: Any])?["keptForUser"] as? Bool == true)
        #expect(try harness.readJSON("scriptCalls") == #"[{"target":{"tabId":41,"documentIds":["document-1"]},"func":"sendVisibilityHelperStopInPage","args":["elfhub-kit-tab-visibility-helper-stop"]}]"#)
        // Its later page loads are the user's: no helper for them.
        #expect(try harness.readJSON("KIT_TABS_OPENED_HIDDEN.has(41)") == "false")

        // A tab that is closed, or one whose page never got the helper, isn't sent anything.
        try harness.runScript("""
        sessionStore.elfhubOpenedTabs = { "42": { "openedAt": 1, "tookFocus": false, "ownWindowId": null, "opensHidden": true } };
        KIT_TABS_OPENED_HIDDEN.add(42);
        """)
        _ = try harness.callAsyncFunction("closeOpenedTab", argumentsJSON: "[42]")
        #expect(try harness.readJSON("scriptCalls.length") == "1")
        #expect(try harness.readJSON("removedTabIdentifiers") == "[42]")
    }

    /// A fake page for the visibility helper: Chrome's own visibility getters on `Document.prototype` (reading
    /// `reallyHidden`), document events a test fires by hand, an IntersectionObserver that never reports by itself,
    /// and timers a test runs by hand.
    private static let fakePageForTheVisibilityHelper = """
        globalThis.symbolsBeforeTheHelper = Object.getOwnPropertySymbols(globalThis).length;
        globalThis.reallyHidden = true;
        globalThis.Document = function Document() {};
        Object.defineProperty(Document.prototype, "visibilityState", { configurable: true, get() { return reallyHidden ? "hidden" : "visible"; } });
        Object.defineProperty(Document.prototype, "hidden", { configurable: true, get() { return reallyHidden; } });
        globalThis.documentListeners = {};
        Document.prototype.addEventListener = function (type, listener) { (documentListeners[type] = documentListeners[type] || []).push(listener); };
        Document.prototype.removeEventListener = function (type, listener) {
          documentListeners[type] = (documentListeners[type] || []).filter((existing) => existing !== listener);
        };
        globalThis.fireDocumentEvent = (type) => { (documentListeners[type] || []).slice().forEach((listener) => listener({ type })); };
        globalThis.document = Object.create(Document.prototype);
        globalThis.pendingTimeouts = [];
        globalThis.intervals = new Map();
        let nextTimerIdentifier = 1;
        globalThis.setTimeout = (callback) => { pendingTimeouts.push(callback); return nextTimerIdentifier++; };
        globalThis.setInterval = (callback, milliseconds) => { const identifier = nextTimerIdentifier++; intervals.set(identifier, { callback, milliseconds }); return identifier; };
        globalThis.clearInterval = (identifier) => { intervals.delete(identifier); };
        globalThis.runTimeouts = () => { pendingTimeouts.splice(0).forEach((callback) => callback()); };
        globalThis.tickIntervals = () => { Array.from(intervals.values()).forEach(({ callback }) => callback()); };
        globalThis.targetsWatchedByChrome = [];
        globalThis.IntersectionObserver = class {
          constructor(callback, options) { this.options = options; }
          observe(target) { targetsWatchedByChrome.push(target.name); }
          unobserve() {}
          disconnect() {}
        };
        globalThis.pagesOwnIntersectionObserver = IntersectionObserver;
        const fakeElement = (name) => ({ name, isConnected: true, getBoundingClientRect: () => ({ top: 900, height: 40 }) });
        globalThis.lastItem = fakeElement("last item");
        globalThis.otherItem = fakeElement("other item");
        globalThis.reports = [];
        globalThis.observeWithAPageObserver = () => {
          globalThis.pageObserver = new IntersectionObserver((entries, observer) => {
            reports.push(entries.map((entry) => [entry.target.name, entry.isIntersecting, entry.intersectionRatio, observer === pageObserver]));
          }, { rootMargin: "200px" });
          pageObserver.observe(lastItem);
        };
        """

    @Test func helperReportsObservedTargetsAsVisibleWhileHidden() throws {
        let harness = try ExtensionJavaScriptHarness()
        try harness.loadVisibilityHelper(fakePageJavaScript: Self.fakePageForTheVisibilityHelper)
        // The page reads as visible, whatever Chrome says.
        #expect(try harness.readJSON("[document.visibilityState, document.hidden]") == #"["visible",false]"#)
        #expect(try harness.readJSON("IntersectionObserver.name") == "\"IntersectionObserver\"")
        // Nothing of its own is left on the page's globals: no mark, nothing in the symbol registry.
        #expect(try harness.readJSON("Object.getOwnPropertySymbols(globalThis).length === symbolsBeforeTheHelper") == "true")

        try harness.runScript("observeWithAPageObserver();")
        // Chrome's own observer still watches it, and the first report comes a moment later, as a real observer's does.
        #expect(try harness.readJSON("targetsWatchedByChrome") == #"["last item"]"#)
        #expect(try harness.readJSON("reports") == "[]")
        try harness.runScript("runTimeouts();")
        #expect(try harness.readJSON("reports") == #"[[["last item",true,1,true]]]"#)
        // Then every 500 ms, for everything it watches.
        #expect(try harness.readJSON("Array.from(intervals.values()).map((interval) => interval.milliseconds)") == "[500]")
        try harness.runScript("pageObserver.observe(otherItem); runTimeouts(); reports = []; tickIntervals();")
        #expect(try harness.readJSON("reports") == #"[[["last item",true,1,true],["other item",true,1,true]]]"#)

        // Out of sight still: what it stopped watching isn't reported, and once it watches nothing the timer stops.
        try harness.runScript("reports = []; pageObserver.unobserve(lastItem); tickIntervals();")
        #expect(try harness.readJSON("reports") == #"[[["other item",true,1,true]]]"#)
        try harness.runScript("pageObserver.disconnect(); reports = []; tickIntervals(); runTimeouts();")
        #expect(try harness.readJSON("reports") == "[]")
        #expect(try harness.readJSON("intervals.size") == "0")
        // A visibility change while the tab is still out of sight changes nothing.
        try harness.runScript("fireDocumentEvent(\"visibilitychange\");")
        #expect(try harness.readJSON("[document.visibilityState, IntersectionObserver === pagesOwnIntersectionObserver]") == #"["visible",false]"#)
    }

    /// Whether the page has its own visibility getters and IntersectionObserver back, and no helper timer runs, and
    /// an observer made before stops hearing anything from the helper.
    private func expectThePageHasItsOwnBack(_ harness: ExtensionJavaScriptHarness, _ comment: Comment) throws {
        try harness.runScript("reallyHidden = true;")
        #expect(try harness.readJSON("[document.visibilityState, document.hidden]") == #"["hidden",true]"#, comment)
        #expect(try harness.readJSON("IntersectionObserver === pagesOwnIntersectionObserver") == "true", comment)
        #expect(try harness.readJSON("intervals.size") == "0", comment)
        try harness.runScript("reports = []; pageObserver.observe(otherItem); runTimeouts(); tickIntervals();")
        #expect(try harness.readJSON("reports") == "[]", comment)
        #expect(try harness.readJSON("intervals.size") == "0", comment)
        // Nothing of the helper is still listening.
        #expect(try harness.readJSON("Object.values(documentListeners).reduce((count, listeners) => count + listeners.length, 0)") == "0", comment)
    }

    @Test func helperGivesThePageItsOwnBackOnceItIsOnScreenOrTheCommandEnded() throws {
        // The user went to the tab: the page is really on screen, so the helper gives it everything back at once.
        let shownHarness = try ExtensionJavaScriptHarness()
        try shownHarness.loadVisibilityHelper(fakePageJavaScript: Self.fakePageForTheVisibilityHelper)
        try shownHarness.runScript("observeWithAPageObserver(); runTimeouts(); reallyHidden = false; fireDocumentEvent(\"visibilitychange\");")
        try expectThePageHasItsOwnBack(shownHarness, "shown")

        // The command ended with the tab kept for the user: the extension's stop event does the same, hidden or not.
        let stoppedHarness = try ExtensionJavaScriptHarness()
        try stoppedHarness.loadVisibilityHelper(fakePageJavaScript: Self.fakePageForTheVisibilityHelper)
        try stoppedHarness.runScript("observeWithAPageObserver(); runTimeouts(); fireDocumentEvent(\"elfhub-kit-tab-visibility-helper-stop\");")
        try expectThePageHasItsOwnBack(stoppedHarness, "stopped")
    }

    @Test func helperLetsGoOfElementsThePageNoLongerHas() throws {
        let harness = try ExtensionJavaScriptHarness()
        // WeakRef that a test can empty, as the garbage collector would.
        try harness.loadVisibilityHelper(fakePageJavaScript: Self.fakePageForTheVisibilityHelper + """
            globalThis.weakReferences = [];
            globalThis.WeakRef = class {
              constructor(target) { this.target = target; this.collected = false; weakReferences.push(this); }
              deref() { return this.collected ? undefined : this.target; }
            };
            """)
        try harness.runScript("observeWithAPageObserver(); pageObserver.observe(otherItem); runTimeouts(); reports = [];")
        // Each watched element is held weakly.
        #expect(try harness.readJSON("weakReferences.map((reference) => reference.target.name)") == #"["last item","other item"]"#)
        // An element taken out of the page isn't reported again, or kept.
        try harness.runScript("otherItem.isConnected = false; tickIntervals();")
        #expect(try harness.readJSON("reports") == #"[[["last item",true,1,true]]]"#)
        // One already collected isn't either; with nothing left, the timer stops.
        try harness.runScript("reports = []; weakReferences[0].collected = true; tickIntervals();")
        #expect(try harness.readJSON("reports") == "[]")
        #expect(try harness.readJSON("intervals.size") == "0")
    }
}

struct ExtensionJavaScriptThrow: Error, Equatable {
    let message: String
}

/// Runs the extension's own JavaScript (the text embedded in `BrowserExtensionFiles`) in JavaScriptCore against a fake
/// page, so a test can check what the extension does without Chrome. Every wait is a fake clock that finishes at once.
@MainActor
final class ExtensionJavaScriptHarness {

    let context: JSContext
    private var loadedServiceWorkerFunctionNames: Set<String> = []

    init(pageAddress: String = "https://www.linkedin.com/feed/") throws {
        guard let context = JSContext() else {
            throw ExtensionJavaScriptThrow(message: "JavaScriptCore could not make a context")
        }
        self.context = context
        try evaluate(try Self.preludeJavaScript(pageAddress: pageAddress))
        try evaluate(try Self.parsedServiceWorker().constantDeclarations)
    }

    /// Runs `code` as the extension would on the page and returns the outcome object it resolves to.
    func runWrappedPageCode(
        _ code: String,
        inputs: [String: Any] = [:],
        timeoutMilliseconds: Int = 1000,
        expectedHost: String = "www.linkedin.com"
    ) throws -> [String: Any] {
        try loadServiceWorkerFunction(named: "wrappedPageCode")
        let codeLiteral = try Self.javaScriptLiteral(for: code)
        let inputsLiteral = try Self.javaScriptLiteral(for: inputs)
        let expectedHostLiteral = try Self.javaScriptLiteral(for: expectedHost)
        context.evaluateScript("globalThis.elfhubTestOutcome = undefined;")
        let wrappedText = try evaluateToString(
            "wrappedPageCode(\(codeLiteral), \(inputsLiteral), \(timeoutMilliseconds), \(expectedHostLiteral))"
        )
        try evaluate("(\(wrappedText)).then((outcome) => { globalThis.elfhubTestOutcome = JSON.stringify(outcome); })")
        var outcomeValue = context.objectForKeyedSubscript("elfhubTestOutcome")
        if outcomeValue?.isUndefined ?? true {
            // A JSContext drains its promise jobs when a script returns; one more empty script covers a late job.
            context.evaluateScript("")
            outcomeValue = context.objectForKeyedSubscript("elfhubTestOutcome")
        }
        try throwIfJavaScriptRaised()
        guard let outcomeText = outcomeValue?.toString(), outcomeValue?.isString == true,
              let outcomeData = outcomeText.data(using: .utf8),
              let outcome = try JSONSerialization.jsonObject(with: outcomeData) as? [String: Any] else {
            throw ExtensionJavaScriptThrow(message: "missing outcome")
        }
        return outcome
    }

    /// Calls a plain function of service_worker.js with the JSON array `argumentsJSON` spread as its arguments.
    func callServiceWorkerFunction(_ functionName: String, argumentsJSON: String) throws -> Result<Any, ExtensionJavaScriptThrow> {
        try loadServiceWorkerFunction(named: functionName)
        let callResultText = try evaluateToString("""
        (() => {
          try {
            const returnedValue = \(functionName)(...\(argumentsJSON));
            return JSON.stringify({ ok: true, value: returnedValue === undefined ? null : returnedValue });
          } catch (error) {
            return JSON.stringify({ ok: false, message: String(error && error.message !== undefined ? error.message : error) });
          }
        })()
        """)
        guard let callResultData = callResultText.data(using: .utf8),
              let callResult = try JSONSerialization.jsonObject(with: callResultData) as? [String: Any] else {
            throw ExtensionJavaScriptThrow(message: "the call result was not JSON")
        }
        if callResult["ok"] as? Bool == true {
            return .success(callResult["value"] ?? NSNull())
        }
        return .failure(ExtensionJavaScriptThrow(message: callResult["message"] as? String ?? ""))
    }

    /// Calls an async function of service_worker.js with the JSON array `argumentsJSON` spread as its arguments, and
    /// returns what its promise resolved to (or the error it rejected with).
    func callAsyncFunction(_ functionName: String, argumentsJSON: String) throws -> Result<Any, ExtensionJavaScriptThrow> {
        try loadServiceWorkerFunction(named: functionName)
        context.evaluateScript("globalThis.elfhubTestAsyncOutcome = undefined;")
        try evaluate("""
        \(functionName)(...\(argumentsJSON)).then(
          (returnedValue) => { globalThis.elfhubTestAsyncOutcome = JSON.stringify({ ok: true, value: returnedValue === undefined ? null : returnedValue }); },
          (error) => { globalThis.elfhubTestAsyncOutcome = JSON.stringify({ ok: false, message: String(error && error.message !== undefined ? error.message : error) }); }
        );
        """)
        var outcomeValue = context.objectForKeyedSubscript("elfhubTestAsyncOutcome")
        if outcomeValue?.isUndefined ?? true {
            // A JSContext drains its promise jobs when a script returns; one more empty script covers a late job.
            context.evaluateScript("")
            outcomeValue = context.objectForKeyedSubscript("elfhubTestAsyncOutcome")
        }
        try throwIfJavaScriptRaised()
        guard let outcomeText = outcomeValue?.toString(), outcomeValue?.isString == true,
              let outcomeData = outcomeText.data(using: .utf8),
              let outcome = try JSONSerialization.jsonObject(with: outcomeData) as? [String: Any] else {
            throw ExtensionJavaScriptThrow(message: "the promise did not settle")
        }
        if outcome["ok"] as? Bool == true {
            return .success(outcome["value"] ?? NSNull())
        }
        return .failure(ExtensionJavaScriptThrow(message: outcome["message"] as? String ?? ""))
    }

    /// Loads several service worker functions (each with the helpers it calls) so they can call one another.
    func loadServiceWorkerFunctions(_ functionNames: [String]) throws {
        for functionName in functionNames {
            try loadServiceWorkerFunction(named: functionName)
        }
    }

    /// Replaces `chrome` with a fake that keeps the opened-tab records in session storage and answers `tabs.get`,
    /// `tabs.remove`, `tabs.ungroup` and `windows.get` from the given dictionaries (by id). `removedTabIdentifiers` lists
    /// the tabs removed; with `failsToRemove`, `tabs.remove` rejects.
    func installFakeChromeForOpenedTabs(
        storedRecordsJSON: String, tabsJSON: String, windowsJSON: String, failsToRemove: Bool = false
    ) throws {
        try loadServiceWorkerFunctions(["closeOpenedTab"])
        try evaluate("""
        globalThis.sessionStore = { elfhubOpenedTabs: \(storedRecordsJSON) };
        globalThis.fakeTabs = \(tabsJSON);
        globalThis.fakeWindows = \(windowsJSON);
        globalThis.removedTabIdentifiers = [];
        globalThis.failsToRemove = \(failsToRemove);
        globalThis.chrome = {
          storage: { session: {
            get: async (key) => ({ [key]: JSON.parse(JSON.stringify(sessionStore[key] ?? {})) }),
            set: async (items) => { Object.assign(sessionStore, JSON.parse(JSON.stringify(items))); },
          } },
          tabs: {
            get: async (tabIdentifier) => { if (!(tabIdentifier in fakeTabs)) throw new Error("no such tab"); return fakeTabs[tabIdentifier]; },
            remove: async (tabIdentifier) => {
              if (failsToRemove) throw new Error("could not remove");
              removedTabIdentifiers.push(tabIdentifier);
              delete fakeTabs[tabIdentifier];
            },
            ungroup: async () => {},
          },
          windows: {
            get: async (windowIdentifier) => { if (!(windowIdentifier in fakeWindows)) throw new Error("no such window"); return fakeWindows[windowIdentifier]; },
          },
        };
        """)
    }

    /// Runs a script as it is (for a test that builds a promise in JavaScript) and raises what it throws.
    func runScript(_ script: String) throws {
        try evaluate(script)
    }

    /// The JSON text of a JavaScript expression, to check the fake chrome's state.
    func readJSON(_ expression: String) throws -> String {
        try evaluateToString("JSON.stringify(\(expression))")
    }

    /// Evaluates `fakePageJavaScript` (which sets up the fake page), then page_map.js.
    func loadPageMap(fakePageJavaScript: String) throws {
        try evaluate(fakePageJavaScript)
        guard let pageMapSource = BrowserExtensionFiles.files["page_map.js"] else {
            throw ExtensionJavaScriptThrow(message: "page_map.js is not embedded")
        }
        try evaluate(pageMapSource)
    }

    /// Evaluates `fakePageJavaScript` (which sets up the fake page), then the visibility helper.
    func loadVisibilityHelper(fakePageJavaScript: String) throws {
        try evaluate(fakePageJavaScript)
        guard let helperSource = BrowserExtensionFiles.files["kit-tab-visibility-helper.js"] else {
            throw ExtensionJavaScriptThrow(message: "kit-tab-visibility-helper.js is not embedded")
        }
        try evaluate(helperSource)
    }

    // MARK: - Loading the extension's source

    private static func serviceWorkerSource() throws -> String {
        guard let serviceWorkerSource = BrowserExtensionFiles.files["service_worker.js"] else {
            throw ExtensionJavaScriptThrow(message: "service_worker.js is not embedded")
        }
        return serviceWorkerSource
    }

    /// service_worker.js split up once for every harness: its constants, and each top-level function's source with the
    /// other top-level functions it calls. Reading the whole file again for every function (and every function it calls)
    /// took seconds of the main actor across the suite, which the rest of the suite waits on.
    private struct ParsedServiceWorker {
        let lines: [String]
        let topLevelFunctionNames: [String]
        let constantDeclarations: String
        var functionSourcesByName: [String: String] = [:]
        var calledFunctionNamesByName: [String: [String]] = [:]

        /// The function's source, from `function name(` (or `async function name(`) to its first closing line.
        func functionSource(named functionName: String) -> String? {
            guard let startIndex = lines.firstIndex(where: {
                $0.hasPrefix("function \(functionName)(") || $0.hasPrefix("async function \(functionName)(")
            }), let endIndex = lines[startIndex...].firstIndex(of: "}") else { return nil }
            return lines[startIndex...endIndex].joined(separator: "\n")
        }

        /// The other top-level functions the source calls, in the file's order.
        func calledFunctionNames(in functionSource: String) -> [String] {
            topLevelFunctionNames.filter { calledFunctionName in
                functionSource.range(of: "\\b\(calledFunctionName)\\(", options: .regularExpression) != nil
            }
        }
    }

    private static var cachedParsedServiceWorker: ParsedServiceWorker?

    private static func parsedServiceWorker() throws -> ParsedServiceWorker {
        if let cachedParsedServiceWorker { return cachedParsedServiceWorker }
        let serviceWorkerSource = try serviceWorkerSource()
        let parsedServiceWorker = ParsedServiceWorker(
            lines: serviceWorkerSource.components(separatedBy: "\n"),
            topLevelFunctionNames: topLevelFunctionNames(of: serviceWorkerSource),
            constantDeclarations: topLevelConstantDeclarations(of: serviceWorkerSource).joined(separator: "\n")
        )
        cachedParsedServiceWorker = parsedServiceWorker
        return parsedServiceWorker
    }

    /// A function's source and the top-level functions it calls, worked out once and kept for every later harness.
    private static func functionSourceAndCalledFunctionNames(named functionName: String) throws -> (source: String, calledFunctionNames: [String])? {
        var parsedServiceWorker = try parsedServiceWorker()
        if let functionSource = parsedServiceWorker.functionSourcesByName[functionName],
           let calledFunctionNames = parsedServiceWorker.calledFunctionNamesByName[functionName] {
            return (functionSource, calledFunctionNames)
        }
        guard let functionSource = parsedServiceWorker.functionSource(named: functionName) else { return nil }
        let calledFunctionNames = parsedServiceWorker.calledFunctionNames(in: functionSource)
        parsedServiceWorker.functionSourcesByName[functionName] = functionSource
        parsedServiceWorker.calledFunctionNamesByName[functionName] = calledFunctionNames
        cachedParsedServiceWorker = parsedServiceWorker
        return (functionSource, calledFunctionNames)
    }

    /// Every top-level `const NAME = literal;` line, and every `const NAME = [` … `];` list written over several lines;
    /// they are all literals, so they can run without the rest.
    private static func topLevelConstantDeclarations(of serviceWorkerSource: String) -> [String] {
        var declarations: [String] = []
        var openListLines: [String] = []
        for line in serviceWorkerSource.components(separatedBy: "\n") {
            if !openListLines.isEmpty {
                openListLines.append(line)
                if line == "];" {
                    declarations.append(openListLines.joined(separator: "\n"))
                    openListLines = []
                }
            } else if line.range(of: "^const [A-Z_]+ = .*;$", options: .regularExpression) != nil {
                declarations.append(line)
            } else if line.range(of: "^const [A-Z_]+ = \\[$", options: .regularExpression) != nil {
                openListLines = [line]
            }
        }
        return declarations
    }

    /// The names of the source's top-level functions (`function name(` or `async function name(` at the line's start).
    private static func topLevelFunctionNames(of serviceWorkerSource: String) -> [String] {
        serviceWorkerSource.components(separatedBy: "\n").compactMap { line in
            guard line.range(of: "^(async )?function [A-Za-z]+\\(", options: .regularExpression) != nil else { return nil }
            return line.components(separatedBy: "function ")[1].components(separatedBy: "(")[0]
        }
    }

    /// Loads the function and, so a function that calls a helper (pageCodeAnswer's holdsPasswordFieldText) can run, every
    /// other top-level function it calls.
    private func loadServiceWorkerFunction(named functionName: String) throws {
        if loadedServiceWorkerFunctionNames.contains(functionName) { return }
        guard let (functionSource, calledFunctionNames) = try Self.functionSourceAndCalledFunctionNames(named: functionName) else {
            throw ExtensionJavaScriptThrow(message: "service_worker.js has no function \(functionName)")
        }
        try evaluate(functionSource)
        loadedServiceWorkerFunctionNames.insert(functionName)
        for calledFunctionName in calledFunctionNames {
            try loadServiceWorkerFunction(named: calledFunctionName)
        }
    }

    // MARK: - Evaluating

    private func evaluate(_ script: String) throws {
        context.evaluateScript(script)
        try throwIfJavaScriptRaised()
    }

    private func evaluateToString(_ script: String) throws -> String {
        let value = context.evaluateScript(script)
        try throwIfJavaScriptRaised()
        guard let value, value.isString, let text = value.toString() else {
            throw ExtensionJavaScriptThrow(message: "the script did not return text")
        }
        return text
    }

    private func throwIfJavaScriptRaised() throws {
        if let exception = context.exception {
            context.exception = nil
            throw ExtensionJavaScriptThrow(message: exception.toString() ?? "a JavaScript exception")
        }
    }

    private static func javaScriptLiteral(for value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
        return String(decoding: data, as: UTF8.self)
    }

    private static func preludeJavaScript(pageAddress: String) throws -> String {
        let components = URLComponents(string: pageAddress)
        let hostname = components?.host ?? ""
        let origin = "\(components?.scheme ?? "https")://\(hostname)"
        return """
        globalThis.location = { hostname: \(try javaScriptLiteral(for: hostname)), href: \(try javaScriptLiteral(for: pageAddress)), origin: \(try javaScriptLiteral(for: origin)) };
        const fakeScrollingElement = { scrollHeight: 600 };
        globalThis.document = {
          visibilityState: "visible",
          title: "",
          scrollingElement: fakeScrollingElement,
          documentElement: fakeScrollingElement,
          querySelectorAll: () => [],
          querySelector: () => null,
          dispatchEvent() {}
        };
        globalThis.window = { scrollY: 0, innerHeight: 600, scrollBy() {} };
        globalThis.getComputedStyle = () => ({ overflowY: "visible" });
        let fakeNow = 1000000;
        Date.now = () => fakeNow;
        globalThis.setTimeout = (callback, milliseconds) => { fakeNow += (milliseconds || 0); callback(); return 0; };
        """
    }
}
