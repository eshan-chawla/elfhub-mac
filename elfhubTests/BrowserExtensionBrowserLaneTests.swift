//
//  BrowserExtensionBrowserLaneTests.swift
//  elfhubTests
//
//  The browser lane's requests to the extension (numberedOutline, locate,
//  fill) with the bridge faked (never a real browser or socket): the version
//  gate (older than 1.13.0 is told to reload, without being asked), the
//  private-website refusal before anything is asked and again on the answer,
//  the extension's refusals mapped to typed errors, the answers decoded
//  without ever a field's value, and the viewport placed on screen.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
private final class FakeBrowserLaneChannel: BrowserLaneExtensionChannel {
    var connections: [BrowserExtensionConnectionInfo]
    /// Every request sent: its type and fields.
    private(set) var sentRequests: [(type: String, fields: [String: Any])] = []
    /// Answers by request type; an error is thrown as the bridge would.
    var answersByType: [String: Result<[String: Any], Error>] = [:]

    init(extensionVersion: String?) {
        connections = [BrowserExtensionConnectionInfo(
            connectionIdentifier: Self.connectionIdentifier,
            browserProcessIdentifier: 501,
            browserBundleIdentifier: "com.google.Chrome",
            browserName: "Google Chrome",
            extensionVersion: extensionVersion,
            browserWindowFocusedAtHello: true
        )]
    }

    static let connectionIdentifier = UUID()

    var sentTypes: [String] { sentRequests.map(\.type) }

    func request(_ type: String, fields: [String: Any], on connectionIdentifier: UUID, timeoutSeconds: Double) async throws -> [String: Any] {
        sentRequests.append((type, fields))
        guard let answer = answersByType[type] else { throw BrowserExtensionBridgeError.timedOut }
        return try answer.get()
    }
}

@MainActor
struct BrowserExtensionBrowserLaneTests {

    private nonisolated static let pageAddress = "https://shop.example.com/checkout"

    private static func client(
        _ channel: FakeBrowserLaneChannel, privateHosts: Set<String> = [], backingScale: Double? = 2, hidesPersonalNumbers: Bool = true
    ) -> BrowserLaneClient {
        BrowserLaneClient(
            channel: channel,
            isPrivateHost: { host in host.map { privateHosts.contains($0) } ?? false },
            displayBackingScaleFactorAtPoint: { _ in backingScale },
            hidesPersonalNumbers: { hidesPersonalNumbers }
        )
    }

    private static func ping(url: String = pageAddress, focused: Bool = true) -> Result<[String: Any], Error> {
        .success(["browserWindowFocused": focused, "url": url, "userScriptsAllowed": true])
    }

    private static let outlinePayload: [String: Any] = [
        "url": pageAddress,
        "title": "Checkout",
        "viewport": ["width": 1200, "height": 700],
        "devicePixelRatio": 2,
        "outlineToken": "outline-1",
        "documentToken": "document-1",
        "headings": ["Your details"],
        "truncated": false,
        "elements": [
            ["number": 1, "role": "textbox", "name": "Email", "tagName": "input", "fieldType": "email",
             "fillable": true, "rect": ["x": 10, "y": 20, "width": 300, "height": 30],
             // An answer that carried a value anyway is never read.
             "value": "ada@example.com"],
            ["number": 2, "role": "textbox", "name": "Card number", "tagName": "input", "fieldType": "text",
             "sensitiveField": "card", "rect": ["x": 10, "y": 60, "width": 300, "height": 30]],
            ["number": 3, "role": "link", "name": "Terms", "tagName": "a", "href": "https://shop.example.com/terms",
             "rect": ["x": 10, "y": 100, "width": 60, "height": 20]],
            ["number": 4, "role": "checkbox", "name": "Keep me posted", "tagName": "input", "fieldType": "checkbox",
             "checked": true, "rect": ["x": 10, "y": 130, "width": 16, "height": 16]],
        ],
    ]

    private func readyChannel(version: String? = "1.13.0") -> FakeBrowserLaneChannel {
        let channel = FakeBrowserLaneChannel(extensionVersion: version)
        channel.answersByType["ping"] = Self.ping()
        channel.answersByType["numberedOutline"] = .success(Self.outlinePayload)
        return channel
    }

    // MARK: Version gate

    @Test func anExtensionOlderThanOneThirteenIsToldToReloadWithoutBeingAsked() async {
        for olderVersion in ["1.12.0", "1.9.9", nil] as [String?] {
            let channel = readyChannel(version: olderVersion)
            await #expect(throws: BrowserLaneError.extensionNeedsReload(browserName: "Google Chrome", version: olderVersion)) {
                _ = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
            }
            #expect(channel.sentTypes.isEmpty)
        }
        let reloadWords = BrowserLaneError.extensionNeedsReload(browserName: "Google Chrome", version: "1.12.0").explanation
        #expect(reloadWords.contains("Reload it in Settings › Tools and capabilities › Browser extension"))
        #expect(reloadWords.contains("1.13.0"))
        #expect(BrowserLaneRules.needsReload(extensionVersion: "1.13.0") == false)
        #expect(BrowserLaneRules.needsReload(extensionVersion: "1.14.2") == false)
    }

    @Test func anExtensionThatDoesntKnowTheRequestIsToldToReload() async {
        let channel = readyChannel()
        channel.answersByType["numberedOutline"] = .failure(BrowserExtensionBridgeError.extensionReported("unknown request type"))
        await #expect(throws: BrowserLaneError.extensionNeedsReload(browserName: "Google Chrome", version: "1.13.0")) {
            _ = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        }
    }

    // MARK: Private websites

    @Test func aPrivateWebsiteInFrontIsRefusedBeforeTheExtensionIsAsked() async {
        let channel = readyChannel()
        await #expect(throws: BrowserLaneError.privateWebsite) {
            _ = try await Self.client(channel, privateHosts: ["shop.example.com"]).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        }
        #expect(channel.sentTypes == ["ping"])
    }

    /// The user's turn at a secret field: never asked on a private website, and only true or false for the field.
    @Test func theUsersTurnStateIsFlagsOnlyAndNeverAskedOnAPrivateWebsite() async throws {
        let channel = readyChannel()
        channel.answersByType["usersTurnState"] = .success([
            "url": Self.pageAddress, "documentToken": "document-1", "fieldPresent": true, "hasValue": true, "hasFocus": false,
        ])
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        let state = try await Self.client(channel).usersTurnState(elementNumber: 2, in: outline)
        #expect(state == BrowserLaneUsersTurnState(address: Self.pageAddress, documentToken: "document-1", fieldIsPresent: true,
                                                   fieldHasValue: true, fieldHasFocus: false))
        #expect(channel.sentTypes.last == "usersTurnState")
        let requestCountBefore = channel.sentTypes.count
        await #expect(throws: BrowserLaneError.privateWebsite) {
            _ = try await Self.client(channel, privateHosts: ["shop.example.com"]).usersTurnState(elementNumber: 2, in: outline)
        }
        #expect(!channel.sentTypes.dropFirst(requestCountBefore).contains("usersTurnState"))
    }

    /// The user's turn is pinned to the outline's tab: with another tab in front, the turn is still waiting —
    /// that tab is never asked about, and its site never reads as the page moving on.
    @Test func theUsersTurnStateIsPinnedToTheOutlinesTab() async throws {
        let channel = readyChannel()
        var payload = Self.outlinePayload
        payload["tabId"] = 7
        channel.answersByType["numberedOutline"] = .success(payload)
        channel.answersByType["ping"] = .success(["browserWindowFocused": true, "url": Self.pageAddress, "tabId": 7])
        channel.answersByType["usersTurnState"] = .success([
            "url": Self.pageAddress, "documentToken": "document-1", "fieldPresent": true, "hasValue": false, "hasFocus": true,
        ])
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        #expect(outline.tabIdentifier == 7)
        let sameTabState = try await Self.client(channel).usersTurnState(elementNumber: 2, in: outline)
        #expect(!sameTabState.anotherTabIsActive)
        #expect(channel.sentRequests.last?.type == "usersTurnState")
        #expect(channel.sentRequests.last?.fields["tabId"] as? Int == 7)

        // The user went to another tab (on another site): still their turn, nothing asked of that tab.
        channel.answersByType["ping"] = .success(["browserWindowFocused": true, "url": "https://mail.example.org/inbox", "tabId": 8])
        let requestCountBefore = channel.sentTypes.count
        let otherTabState = try await Self.client(channel).usersTurnState(elementNumber: 2, in: outline)
        #expect(otherTabState.anotherTabIsActive)
        #expect(channel.sentTypes.dropFirst(requestCountBefore) == ["ping"])

        // The extension says so itself when the tab changed between the ping and the request.
        channel.answersByType["ping"] = .success(["browserWindowFocused": true, "url": Self.pageAddress, "tabId": 7])
        channel.answersByType["usersTurnState"] = .success(["otherTabActive": true])
        #expect(try await Self.client(channel).usersTurnState(elementNumber: 2, in: outline).anotherTabIsActive)
    }

    @Test func anAnswerFromAPrivateWebsiteIsDropped() async {
        let channel = readyChannel()
        var payload = Self.outlinePayload
        payload["url"] = "https://bank.example.org/account"
        channel.answersByType["numberedOutline"] = .success(payload)
        await #expect(throws: BrowserLaneError.privateWebsite) {
            _ = try await Self.client(channel, privateHosts: ["bank.example.org"]).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        }
    }

    @Test func aFillIsNeverSentWhenTheTabMovedToAPrivateWebsite() async throws {
        let channel = readyChannel()
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        channel.answersByType["ping"] = Self.ping(url: "https://bank.example.org/account")
        channel.answersByType["fill"] = .success(["filled": true, "holdsTheText": true, "url": Self.pageAddress])
        await #expect(throws: BrowserLaneError.privateWebsite) {
            _ = try await Self.client(channel, privateHosts: ["bank.example.org"]).fill(elementNumber: 1, in: outline, text: "Ada")
        }
        #expect(!channel.sentTypes.contains("fill"))
    }

    @Test func eachRequestNamesTheHostElfhubChecked() async throws {
        let channel = readyChannel()
        _ = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        let outlineRequest = try #require(channel.sentRequests.first { $0.type == "numberedOutline" })
        #expect(outlineRequest.fields["expectedHost"] as? String == "shop.example.com")
    }

    /// The check after a step reads the tab's address, the address it's
    /// loading and whether it finished; a private one, loaded or pending,
    /// is refused without handing its address on.
    @Test func theActiveTabReadingCarriesThePendingAddressAndTheLoadingStatus() async throws {
        let channel = readyChannel()
        channel.answersByType["ping"] = .success([
            "browserWindowFocused": true, "url": Self.pageAddress, "pendingUrl": "https://pay.example.net/session", "status": "loading",
            "userScriptsAllowed": true,
        ])
        let reading = try await Self.client(channel).activeTabReading(on: FakeBrowserLaneChannel.connectionIdentifier)
        #expect(reading == BrowserLaneActiveTabReading(address: Self.pageAddress, pendingAddress: "https://pay.example.net/session", loadingStatus: "loading"))

        // An extension that sends neither: empty, never taken as settled.
        channel.answersByType["ping"] = Self.ping(url: "")
        let blankReading = try await Self.client(channel).activeTabReading(on: FakeBrowserLaneChannel.connectionIdentifier)
        #expect(blankReading == BrowserLaneActiveTabReading(address: "", pendingAddress: "", loadingStatus: ""))

        channel.answersByType["ping"] = .success([
            "browserWindowFocused": true, "url": Self.pageAddress, "pendingUrl": "https://bank.example.org/login", "status": "loading",
        ])
        await #expect(throws: BrowserLaneError.privateWebsite) {
            _ = try await Self.client(channel, privateHosts: ["bank.example.org"]).activeTabReading(on: FakeBrowserLaneChannel.connectionIdentifier)
        }
        channel.answersByType["ping"] = Self.ping(focused: false)
        await #expect(throws: BrowserLaneError.browserWindowNotInFront) {
            _ = try await Self.client(channel).activeTabReading(on: FakeBrowserLaneChannel.connectionIdentifier)
        }
    }

    @Test func aWindowNotInFrontIsRefusedBeforeAsking() async {
        let channel = readyChannel()
        channel.answersByType["ping"] = Self.ping(focused: false)
        await #expect(throws: BrowserLaneError.browserWindowNotInFront) {
            _ = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        }
        #expect(channel.sentTypes == ["ping"])
    }

    // MARK: Decoding

    @Test func theOutlineIsDecodedWithoutEverAFieldsValue() async throws {
        let channel = readyChannel()
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        #expect(outline.pageHost == "shop.example.com")
        #expect(outline.outlineToken == "outline-1")
        #expect(outline.headings == ["Your details"])
        #expect(outline.elements.map(\.number) == [1, 2, 3, 4])
        #expect(outline.elements[0].isFillable)
        #expect(outline.elements[0].fieldType == "email")
        #expect(outline.elements[1].sensitiveField == .card)
        #expect(!outline.elements[1].isFillable)
        #expect(outline.elements[2].linkAddress == "https://shop.example.com/terms")
        #expect(outline.elements[3].isChecked == true)
        #expect(!String(describing: outline).contains("ada@example.com"))
    }

    @Test func elfhubClassifiesAFieldAgainByItsNameWhenTheExtensionDidnt() async throws {
        let channel = readyChannel()
        var payload = Self.outlinePayload
        payload["elements"] = [
            ["number": 1, "role": "textbox", "name": "Contraseña", "tagName": "input", "fieldType": "text",
             "fillable": true, "rect": ["x": 10, "y": 20, "width": 300, "height": 30]],
            ["number": 2, "role": "textbox", "name": "Kartennummer", "tagName": "input", "fieldType": "text",
             "fillable": true, "rect": ["x": 10, "y": 60, "width": 300, "height": 30]],
            // A button's words never make it a field.
            ["number": 3, "role": "button", "name": "Show password", "tagName": "button",
             "rect": ["x": 10, "y": 100, "width": 60, "height": 20]],
            ["number": 4, "role": "textbox", "name": "City", "tagName": "input", "fieldType": "text",
             "fillable": true, "rect": ["x": 10, "y": 130, "width": 300, "height": 30]],
        ]
        channel.answersByType["numberedOutline"] = .success(payload)
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        #expect(outline.elements.map(\.sensitiveField) == [.password, .card, nil, nil])
        #expect(outline.elements.map(\.isFillable) == [false, false, false, true])
        await #expect(throws: BrowserLaneError.fieldRefused(.password)) {
            _ = try await Self.client(channel).fill(elementNumber: 1, in: outline, text: "hunter2")
        }
        #expect(!channel.sentTypes.contains("fill"))
    }

    @Test func identityAndBankNumbersAreRefusedAsTheUsersStep() async throws {
        let channel = readyChannel()
        var payload = Self.outlinePayload
        payload["elements"] = [
            ["number": 1, "role": "textbox", "name": "IBAN", "tagName": "input", "fieldType": "text",
             "fillable": true, "rect": ["x": 10, "y": 20, "width": 300, "height": 30]],
            ["number": 2, "role": "textbox", "name": "Social Security number", "tagName": "input", "fieldType": "text",
             "fillable": true, "rect": ["x": 10, "y": 60, "width": 300, "height": 30]],
        ]
        channel.answersByType["numberedOutline"] = .success(payload)
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        #expect(outline.elements.map(\.sensitiveField) == [.bankAccount, .identityNumber])
        await #expect(throws: BrowserLaneError.fieldRefused(.bankAccount)) {
            _ = try await Self.client(channel).fill(elementNumber: 1, in: outline, text: "DE89 3704 0044 0532 0130 00")
        }
        #expect(!channel.sentTypes.contains("fill"))
        let mapped = { (words: String) in
            BrowserLaneRules.error(forExtensionWords: words, browserName: "Google Chrome", extensionVersion: "1.13.0")
        }
        #expect(mapped("refused: identity number") == .fieldRefused(.identityNumber))
        #expect(mapped("refused: bank account") == .fieldRefused(.bankAccount))
        #expect(BrowserLaneFieldRefusal.identityNumber.isSensitiveField && BrowserLaneFieldRefusal.bankAccount.isSensitiveField)
        #expect(BrowserLaneError.fieldRefused(.identityNumber).explanation == "That's an identity number field: the user fills it in themselves.")
    }

    // MARK: Refusals

    @Test func theExtensionsWordsBecomeTypedErrors() {
        let mapped = { (words: String) in
            BrowserLaneRules.error(forExtensionWords: words, browserName: "Google Chrome", extensionVersion: "1.13.0")
        }
        #expect(mapped("element gone, ask for the outline again") == .elementGone)
        #expect(mapped("refused: password") == .fieldRefused(.password))
        #expect(mapped("refused: one-time code") == .fieldRefused(.oneTimeCode))
        #expect(mapped("refused: card") == .fieldRefused(.card))
        #expect(mapped("refused: hidden") == .fieldRefused(.hidden))
        #expect(mapped("refused: disabled") == .fieldRefused(.disabled))
        #expect(mapped("refused: read-only") == .fieldRefused(.readOnly))
        #expect(mapped("refused: not a text field") == .fieldRefused(.notATextField))
        #expect(mapped("refused: longer than the field takes") == .fieldRefused(.longerThanTheFieldTakes))
        #expect(mapped("browser window not in front") == .browserWindowNotInFront)
        #expect(mapped("the tab in front is on another site now") == .tabMovedToAnotherSite)
        #expect(mapped("this page cannot be read (only http and https pages)") == .notAWebPage)
        #expect(mapped("something else") == .extensionReported("something else"))
        #expect(BrowserLaneFieldRefusal.card.isSensitiveField && !BrowserLaneFieldRefusal.hidden.isSensitiveField)
        #expect(BrowserLaneError.fieldRefused(.password).explanation.contains("the user fills it in themselves"))
    }

    @Test func aStaleNumberSaysToReadTheOutlineAgain() async throws {
        let channel = readyChannel()
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        channel.answersByType["locate"] = .failure(BrowserExtensionBridgeError.extensionReported("element gone, ask for the outline again"))
        await #expect(throws: BrowserLaneError.elementGone) {
            _ = try await Self.client(channel).locate(elementNumber: 1, in: outline)
        }
        let locateRequest = try #require(channel.sentRequests.first { $0.type == "locate" })
        #expect(locateRequest.fields["outlineToken"] as? String == "outline-1")
        #expect(locateRequest.fields["elementNumber"] as? Int == 1)
    }

    @Test func locateAndFillNameTheOutlinesRoleAndNameAndAnElementThatChangedIsTyped() async throws {
        let channel = readyChannel()
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        let changedWords = BrowserExtensionBridgeError.extensionReported("element changed, ask for the outline again")
        channel.answersByType["locate"] = .failure(changedWords)
        channel.answersByType["fill"] = .failure(changedWords)
        await #expect(throws: BrowserLaneError.elementChanged) {
            _ = try await Self.client(channel).locate(elementNumber: 1, in: outline)
        }
        await #expect(throws: BrowserLaneError.elementChanged) {
            _ = try await Self.client(channel).fill(elementNumber: 1, in: outline, text: "grace@example.com")
        }
        for requestType in ["locate", "fill"] {
            let request = try #require(channel.sentRequests.first { $0.type == requestType })
            #expect(request.fields["expectedRole"] as? String == "textbox")
            #expect(request.fields["expectedName"] as? String == "Email")
        }
        #expect(BrowserLaneError.elementChanged.explanation.contains("outline again"))
    }

    @Test func aSensitiveFieldIsRefusedWithoutAskingAndAPasswordRefusalFromThePageIsTyped() async throws {
        let channel = readyChannel()
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        await #expect(throws: BrowserLaneError.fieldRefused(.card)) {
            _ = try await Self.client(channel).fill(elementNumber: 2, in: outline, text: "4111 1111 1111 1111")
        }
        #expect(!channel.sentTypes.contains("fill"))
        // The page decides too: a field that became a password field since the outline.
        channel.answersByType["fill"] = .failure(BrowserExtensionBridgeError.extensionReported("refused: password"))
        await #expect(throws: BrowserLaneError.fieldRefused(.password)) {
            _ = try await Self.client(channel).fill(elementNumber: 1, in: outline, text: "hunter2")
        }
    }

    @Test func textLongerThanOneFillTakesIsRefusedBeforeAsking() async throws {
        let channel = readyChannel()
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        await #expect(throws: BrowserLaneError.fieldRefused(.tooLong)) {
            _ = try await Self.client(channel).fill(elementNumber: 1, in: outline, text: String(repeating: "a", count: BrowserLaneRules.fillMaximumCharacters + 1))
        }
        #expect(!channel.sentTypes.contains("fill"))
    }

    // MARK: Fill

    @Test func aFillSendsTheTextAndItsResultNeverCarriesTheFieldsText() async throws {
        let channel = readyChannel()
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        channel.answersByType["fill"] = .success([
            "filled": true, "holdsTheText": true, "role": "textbox", "name": "Email",
            "url": Self.pageAddress, "documentToken": "document-1",
            // Even an answer that echoed the field's text is never carried.
            "value": "grace@example.com",
        ])
        let fillResult = try await Self.client(channel).fill(elementNumber: 1, in: outline, text: "grace@example.com")
        #expect(fillResult.fieldHoldsTheText)
        #expect(fillResult.name == "Email")
        #expect(!String(describing: fillResult).contains("grace@example.com"))
        let fillRequest = try #require(channel.sentRequests.first { $0.type == "fill" })
        #expect(fillRequest.fields["text"] as? String == "grace@example.com")
        #expect(fillRequest.fields["expectedHost"] as? String == "shop.example.com")
        #expect(fillRequest.fields["outlineToken"] as? String == "outline-1")
    }

    // MARK: Personal numbers

    @Test func personalNumbersAreHiddenInEveryOutlineTextElfhubReturns() async throws {
        let numberedAddress = "https://shop.example.com/orders/4111111111111111?ssn=123-45-6789"
        let channel = readyChannel()
        channel.answersByType["ping"] = Self.ping(url: numberedAddress)
        var payload = Self.outlinePayload
        payload["url"] = numberedAddress
        payload["title"] = "Order for card 4111 1111 1111 1111"
        payload["headings"] = ["SSN 123-45-6789"]
        payload["elements"] = [
            ["number": 1, "role": "button", "name": "Pay with 4111 1111 1111 1111", "tagName": "button",
             "rect": ["x": 10, "y": 20, "width": 300, "height": 30]],
            ["number": 2, "role": "link", "name": "Receipt", "tagName": "a", "href": "https://shop.example.com/receipt/4111111111111111",
             "rect": ["x": 10, "y": 60, "width": 60, "height": 20]],
        ]
        channel.answersByType["numberedOutline"] = .success(payload)
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        #expect(outline.pageHost == "shop.example.com")
        let outlineWords = String(describing: outline)
        #expect(!outlineWords.contains("4111") && !outlineWords.contains("123-45-6789"), "\(outlineWords)")
        #expect(outline.elements[0].name == "Pay with [hidden]")
        #expect(outline.elements[1].linkAddress == "https://shop.example.com/receipt/[hidden]")

        channel.answersByType["locate"] = .success([
            "rect": ["x": 100, "y": 200, "width": 40, "height": 20],
            "isInViewport": true, "isCovered": false, "role": "button", "name": "Pay with 4111 1111 1111 1111",
            "viewport": ["width": 1200, "height": 700],
            "window": ["screenX": 50, "screenY": 30, "outerWidth": 1200, "outerHeight": 787],
            "devicePixelRatio": 2, "url": numberedAddress, "documentToken": "document-1",
        ])
        let location = try await Self.client(channel).locate(elementNumber: 1, in: outline)
        #expect(!String(describing: location).contains("4111"))
        // A name elfhub hid isn't sent back as the one to expect: the page checks what it remembers.
        let locateRequest = try #require(channel.sentRequests.first { $0.type == "locate" })
        #expect(locateRequest.fields["expectedName"] == nil)
        #expect(locateRequest.fields["expectedRole"] as? String == "button")

        channel.answersByType["fill"] = .success([
            "filled": true, "holdsTheText": true, "role": "textbox", "name": "Card ending 4111 1111 1111 1111",
            "url": numberedAddress, "documentToken": "document-1",
        ])
        let fillResult = try await Self.client(channel).fill(elementNumber: 2, in: outline, text: "Ada")
        #expect(!String(describing: fillResult).contains("4111"))

        // With hiding switched off (Settings), the outline is as the page gave it.
        let shownOutline = try await Self.client(channel, hidesPersonalNumbers: false).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        #expect(shownOutline.elements[0].name == "Pay with 4111 1111 1111 1111")
    }

    // MARK: Frames

    @Test func aPaymentProcessorsFrameIsACardFieldEvenWhenTheExtensionDidntSaySo() async throws {
        let channel = readyChannel()
        var payload = Self.outlinePayload
        payload["elements"] = [
            ["number": 1, "role": "frame", "name": "Secure card number input frame", "tagName": "iframe",
             "frameOrigin": "https://js.stripe.com", "rect": ["x": 10, "y": 20, "width": 300, "height": 30]],
            ["number": 2, "role": "frame", "name": "Video", "tagName": "iframe",
             "frameOrigin": "https://www.youtube.com", "rect": ["x": 10, "y": 60, "width": 300, "height": 200]],
        ]
        channel.answersByType["numberedOutline"] = .success(payload)
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        #expect(outline.elements.map(\.frameOrigin) == ["https://js.stripe.com", "https://www.youtube.com"])
        #expect(outline.elements.map(\.sensitiveField) == [.card, nil])
        await #expect(throws: BrowserLaneError.fieldRefused(.card)) {
            _ = try await Self.client(channel).fill(elementNumber: 1, in: outline, text: "4242")
        }
        #expect(!channel.sentTypes.contains("fill"))
        for paymentOrigin in ["https://js.stripe.com", "https://checkoutshopper-live.adyen.com", "https://assets.braintreegateway.com",
                              "https://www.paypal.com", "https://web.squarecdn.com", "https://js.checkout.com"] {
            #expect(BrowserLanePaymentFrames.isPaymentProcessorOrigin(paymentOrigin), "\(paymentOrigin)")
        }
        for otherOrigin in ["https://evil-stripe.com", "https://stripe.com.example.org", "https://www.youtube.com", "null"] {
            #expect(!BrowserLanePaymentFrames.isPaymentProcessorOrigin(otherOrigin), "\(otherOrigin)")
        }
    }

    /// A button's or field's form name is kept (personal numbers hidden) for the gate; a link's never.
    @Test func aButtonsFormNameIsKeptForTheGate() async throws {
        let channel = readyChannel()
        var payload = Self.outlinePayload
        payload["elements"] = [
            ["number": 1, "role": "button", "name": "Continue", "tagName": "button", "formContext": "Pay with card",
             "rect": ["x": 10, "y": 20, "width": 80, "height": 30]],
            ["number": 2, "role": "link", "name": "Help", "tagName": "a", "href": "https://shop.example.com/help",
             "formContext": "Pay with card", "rect": ["x": 10, "y": 60, "width": 60, "height": 20]],
            ["number": 3, "role": "button", "name": "Go", "tagName": "button", "formContext": "Card 4242 4242 4242 4242",
             "rect": ["x": 10, "y": 100, "width": 60, "height": 20]],
            ["number": 4, "role": "button", "name": "Pay now", "tagName": "button", "formContext": "Pay with card", "submitButton": true,
             "rect": ["x": 10, "y": 140, "width": 60, "height": 20]],
            ["number": 5, "role": "textbox", "name": "Coupon", "tagName": "input", "fieldType": "text", "formContext": "Pay with card",
             "formSubmitName": "Pay now", "rect": ["x": 10, "y": 180, "width": 160, "height": 20]],
            ["number": 6, "role": "button", "name": "Subscribe", "tagName": "button", "priceNearby": true,
             "rect": ["x": 10, "y": 220, "width": 60, "height": 20]],
        ]
        channel.answersByType["numberedOutline"] = .success(payload)
        let outline = try await Self.client(channel, hidesPersonalNumbers: true).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        #expect(outline.elements[0].formContext == "Pay with card")
        #expect(outline.elements[1].formContext == nil)
        #expect(outline.elements[2].formContext?.contains("4242 4242") == false)
        // Which button submits its form, which button Return in a field presses, and a price next to a button.
        #expect(outline.elements.map(\.isSubmitButton) == [false, false, false, true, false, false])
        #expect(outline.elements[4].formContext == "Pay with card")
        #expect(outline.elements[4].formSubmitName == "Pay now")
        #expect(outline.elements.map(\.hasPriceNearby) == [false, false, false, false, false, true])
    }

    // MARK: Small guards

    @Test func anIPv6PageIsTheSameHostWithOrWithoutBracketsAndACoveredFieldIsTyped() async throws {
        let address = "http://[::1]:8080/form"
        let channel = readyChannel()
        channel.answersByType["ping"] = Self.ping(url: address)
        var payload = Self.outlinePayload
        payload["url"] = address
        channel.answersByType["numberedOutline"] = .success(payload)
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        #expect(outline.pageHost == "::1")
        channel.answersByType["fill"] = .success(["filled": true, "holdsTheText": true, "role": "textbox", "name": "Email", "url": address])
        _ = try await Self.client(channel).fill(elementNumber: 1, in: outline, text: "ada@example.com")
        let fillRequest = try #require(channel.sentRequests.first { $0.type == "fill" })
        #expect(fillRequest.fields["expectedHost"] as? String == "::1")
        #expect(BrowserLaneHosts.areTheSame("[::1]", "::1") && BrowserLaneHosts.areTheSame("Shop.Example.com", "shop.example.com"))

        let mapped = BrowserLaneRules.error(forExtensionWords: "refused: covered", browserName: "Google Chrome", extensionVersion: "1.13.0")
        #expect(mapped == .fieldRefused(.covered))
        #expect(BrowserLaneError.fieldRefused(.covered).explanation == "Something else covers that field, so it can't be filled.")
    }

    // MARK: Locate and the screen

    @Test func locateGivesTheElementsPointOnScreen() async throws {
        let channel = readyChannel()
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        channel.answersByType["locate"] = .success([
            "rect": ["x": 100, "y": 200, "width": 40, "height": 20],
            "isInViewport": true, "isCovered": false, "role": "button", "name": "Pay",
            "viewport": ["width": 1200, "height": 700],
            "window": ["screenX": 50, "screenY": 30, "outerWidth": 1200, "outerHeight": 787],
            "devicePixelRatio": 2, "url": Self.pageAddress, "documentToken": "document-1",
        ])
        let location = try await Self.client(channel).locate(elementNumber: 1, in: outline)
        // 100 %: the toolbar is the 87 points above the viewport.
        #expect(location.frameInCoreGraphicsGlobalCoordinates == CGRect(x: 150, y: 317, width: 40, height: 20))
        #expect(location.centrePointInCoreGraphicsGlobalCoordinates == CGPoint(x: 170, y: 327))
        #expect(location.isHorizontalPlacementCertain)
        #expect(!location.isCovered)
        #expect(location.linkAddress == nil)

        // A link's address as it is now, read again with every locate.
        var linkAnswer = try #require(try channel.answersByType["locate"]?.get())
        linkAnswer["href"] = "https://shop.example.com/terms"
        channel.answersByType["locate"] = .success(linkAnswer)
        #expect(try await Self.client(channel).locate(elementNumber: 1, in: outline).linkAddress == "https://shop.example.com/terms")

        // Another document since the outline: the number means nothing there.
        var otherDocument = try #require(try channel.answersByType["locate"]?.get())
        otherDocument["documentToken"] = "document-2"
        channel.answersByType["locate"] = .success(otherDocument)
        await #expect(throws: BrowserLaneError.elementGone) {
            _ = try await Self.client(channel).locate(elementNumber: 1, in: outline)
        }
    }

    /// Pinch zoom: the page's rect is in the layout viewport; what shows is
    /// the visual viewport, offset and scaled. The point is placed where the
    /// element shows.
    @Test func locateAccountsForPinchZoom() async throws {
        let channel = readyChannel()
        let outline = try await Self.client(channel).numberedOutline(on: FakeBrowserLaneChannel.connectionIdentifier)
        channel.answersByType["locate"] = .success([
            "rect": ["x": 150, "y": 100, "width": 40, "height": 10],
            "visualViewport": ["offsetLeft": 100, "offsetTop": 50, "scale": 2],
            "isInViewport": true, "isCovered": false, "role": "button", "name": "Pay",
            "viewport": ["width": 1200, "height": 700],
            "window": ["screenX": 50, "screenY": 30, "outerWidth": 1200, "outerHeight": 787],
            "devicePixelRatio": 2, "url": Self.pageAddress, "documentToken": "document-1",
        ])
        let location = try await Self.client(channel).locate(elementNumber: 1, in: outline)
        // (150 − 100) × 2, (100 − 50) × 2, 40 × 2, 10 × 2.
        #expect(location.viewportRect == CGRect(x: 100, y: 100, width: 80, height: 20))
        #expect(location.frameInCoreGraphicsGlobalCoordinates == CGRect(x: 150, y: 217, width: 80, height: 20))
        #expect(BrowserLaneScreenGeometry.visibleViewportRect(ofLayoutRect: CGRect(x: 10, y: 20, width: 30, height: 40), visualViewport: nil)
            == CGRect(x: 10, y: 20, width: 30, height: 40))
    }

    @Test func theViewportIsPlacedAtAnyZoomAndDisplayScale() throws {
        // 150 % on a Retina display: device pixel ratio 3, 800 CSS pixels across 1200 points.
        let zoomed = try #require(BrowserLaneScreenGeometry.viewportPlacement(
            windowMetrics: BrowserLaneWindowMetrics(screenX: 0, screenY: 25, outerWidth: 1200, outerHeight: 900),
            viewportSizeInCSSPixels: CGSize(width: 800, height: 540),
            devicePixelRatio: 3,
            displayBackingScaleFactor: 2
        ))
        #expect(zoomed.pointsPerCSSPixel == 1.5)
        #expect(zoomed.origin == CGPoint(x: 0, y: 25 + 900 - 810))
        #expect(zoomed.isHorizontalPlacementCertain)
        #expect(BrowserLaneScreenGeometry.screenFrame(ofViewportRect: CGRect(x: 10, y: 10, width: 20, height: 20), viewportOrigin: zoomed.origin, pointsPerCSSPixel: zoomed.pointsPerCSSPixel)
            == CGRect(x: 15, y: 130, width: 30, height: 30))

        // 100 % on a non-Retina display on the left of the main one.
        let plain = try #require(BrowserLaneScreenGeometry.viewportPlacement(
            windowMetrics: BrowserLaneWindowMetrics(screenX: -1920, screenY: 0, outerWidth: 1000, outerHeight: 800),
            viewportSizeInCSSPixels: CGSize(width: 1000, height: 720),
            devicePixelRatio: 1,
            displayBackingScaleFactor: 1
        ))
        #expect(plain.origin == CGPoint(x: -1920, y: 80))

        // A side panel takes width: the left edge is no longer certain.
        let withSidePanel = try #require(BrowserLaneScreenGeometry.viewportPlacement(
            windowMetrics: BrowserLaneWindowMetrics(screenX: 0, screenY: 0, outerWidth: 1400, outerHeight: 800),
            viewportSizeInCSSPixels: CGSize(width: 1000, height: 720),
            devicePixelRatio: 2,
            displayBackingScaleFactor: 2
        ))
        #expect(!withSidePanel.isHorizontalPlacementCertain)

        // Without the display's scale the window's width over the viewport's gives the zoom.
        let unknownDisplay = try #require(BrowserLaneScreenGeometry.viewportPlacement(
            windowMetrics: BrowserLaneWindowMetrics(screenX: 0, screenY: 0, outerWidth: 1200, outerHeight: 900),
            viewportSizeInCSSPixels: CGSize(width: 800, height: 540),
            devicePixelRatio: 3,
            displayBackingScaleFactor: nil
        ))
        #expect(unknownDisplay.pointsPerCSSPixel == 1.5)
    }
}
