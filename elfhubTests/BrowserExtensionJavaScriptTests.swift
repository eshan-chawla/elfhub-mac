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
        try evaluate(Self.topLevelConstantLines(of: Self.serviceWorkerSource()).joined(separator: "\n"))
    }

    /// Runs `code` as the extension would on the page and returns the outcome object it resolves to.
    func runWrappedPageCode(
        _ code: String,
        inputs: [String: String] = [:],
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

    /// Evaluates `fakePageJavaScript` (which sets up the fake page), then page_map.js.
    func loadPageMap(fakePageJavaScript: String) throws {
        try evaluate(fakePageJavaScript)
        guard let pageMapSource = BrowserExtensionFiles.files["page_map.js"] else {
            throw ExtensionJavaScriptThrow(message: "page_map.js is not embedded")
        }
        try evaluate(pageMapSource)
    }

    // MARK: - Loading the extension's source

    private static func serviceWorkerSource() throws -> String {
        guard let serviceWorkerSource = BrowserExtensionFiles.files["service_worker.js"] else {
            throw ExtensionJavaScriptThrow(message: "service_worker.js is not embedded")
        }
        return serviceWorkerSource
    }

    /// Every top-level `const NAME = literal;` line; they are all literals, so they can run without the rest.
    private static func topLevelConstantLines(of serviceWorkerSource: String) -> [String] {
        serviceWorkerSource.components(separatedBy: "\n").filter { line in
            line.range(of: "^const [A-Z_]+ = .*;$", options: .regularExpression) != nil
        }
    }

    private func loadServiceWorkerFunction(named functionName: String) throws {
        if loadedServiceWorkerFunctionNames.contains(functionName) { return }
        let lines = try Self.serviceWorkerSource().components(separatedBy: "\n")
        guard let startIndex = lines.firstIndex(where: {
            $0.hasPrefix("function \(functionName)(") || $0.hasPrefix("async function \(functionName)(")
        }), let endIndex = lines[startIndex...].firstIndex(of: "}") else {
            throw ExtensionJavaScriptThrow(message: "service_worker.js has no function \(functionName)")
        }
        try evaluate(lines[startIndex...endIndex].joined(separator: "\n"))
        loadedServiceWorkerFunctionNames.insert(functionName)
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
