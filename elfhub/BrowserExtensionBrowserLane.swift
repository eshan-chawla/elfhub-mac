//
//  BrowserExtensionBrowserLane.swift
//  elfhub
//
//  The browser lane's three requests to the extension (1.13.0 on), for the
//  screen agent's browser steps: "numberedOutline" (the page's controls,
//  each with a number valid until the page navigates or the outline is asked
//  for again, never a field's value), "locate" (scroll element N into the
//  middle of the view and say where it is on screen and whether something
//  covers it) and "fill" (set a text field's whole text, never a password,
//  one-time-code or card field, never a hidden, disabled or read-only one).
//
//  This file only talks to the extension; it never clicks and decides
//  nothing about consent. Clicks stay real pointer clicks, and a fill is
//  sent only for a browser step ScreenActionCoordinator allowed
//  (ScreenAgentBrowserSteps.swift).
//
//  Before asking, BrowserLaneClient checks the connection's extension
//  version (an older one is told to reload, in words elfhub shows), pings
//  it for the focused window and its active tab, and refuses a private
//  website there: the extension is never asked about one. Every request
//  names the host it checked, which the page checks again before it acts,
//  and every answer's address is checked against the private websites
//  again. A fill's answer never carries the field's text back.
//

import AppKit
import Foundation

// MARK: - Typed results

/// One control of a numbered outline. Never a field's value: a field is
/// described by its type, its label and whether it may be filled.
nonisolated struct BrowserLaneNumberedElement: Equatable, Sendable {
    let number: Int
    /// The extension's role word ("link", "button", "textbox", "checkbox", …).
    let role: String
    let name: String?
    let tagName: String
    /// An input's type ("text", "email", "password", …); nil for other tags.
    let fieldType: String?
    /// A link's http(s) address.
    let linkAddress: String?
    /// A password, one-time-code or card field (the user's step, never filled).
    let sensitiveField: BrowserLaneSensitiveField?
    /// A text field fill may set (visible, enabled, not read-only, not sensitive).
    let isFillable: Bool
    /// A checkbox's, radio button's or switch's state.
    let isChecked: Bool?
    let isDisabled: Bool
    /// In the page's viewport, CSS pixels, when the outline was read.
    let viewportRect: CGRect
    /// A frame's origin (role "frame"): the frame is one opaque entry, its
    /// content never read or numbered. A payment processor's frame
    /// (`BrowserLanePaymentFrames`) is a card field: never typed into.
    var frameOrigin: String? = nil
    /// Its name had a personal number elfhub hid, so it isn't sent back as the name to expect.
    var nameHadPersonalNumbers = false
    /// The name of the part of a form a button or field is in (the form's
    /// label, else the nearest fieldset legend or heading in its own section),
    /// so a "Continue" in a "Pay with card" form is known as a payment. A
    /// field's is the part its form's default button is in.
    var formContext: String? = nil
    /// A button that submits its form: only such a button takes the form's
    /// name as what it does.
    var isSubmitButton = false
    /// A field in a form: the name of the button Return there presses (the
    /// form's first submit button).
    var formSubmitName: String? = nil
    /// A price shows next to a button or link whose words commit money only
    /// with money around them ("Subscribe", "Transfer").
    var hasPriceNearby = false
}

nonisolated enum BrowserLaneSensitiveField: String, Equatable, Sendable {
    case password
    case oneTimeCode = "one-time code"
    case card
    /// A national identity or tax number (a US SSN, a national ID or insurance number, a tax ID).
    case identityNumber = "identity number"
    /// Bank account details (an IBAN, an account, routing or sort code number).
    case bankAccount = "bank account"
}

nonisolated struct BrowserLaneNumberedOutline: Equatable, Sendable {
    let connectionIdentifier: UUID
    /// The host elfhub checked (not private) and the page was on.
    let pageHost: String
    let pageAddress: String
    let pageTitle: String?
    let headings: [String]
    let elements: [BrowserLaneNumberedElement]
    /// The page had more controls than the extension lists (1,000).
    let isTruncated: Bool
    let viewportSizeInCSSPixels: CGSize
    /// Names this outline's numbers; a newer outline (or another document) makes them stale.
    let outlineToken: String
    /// page_map.js's random token for the document it read.
    let documentToken: String
    /// The browser's id for the tab it was read in (an extension older
    /// than this field sends none): the user's turn is asked only there.
    var tabIdentifier: Int? = nil
}

/// The browser window's position and size in screen points (Chrome's
/// window.screenX / screenY / outerWidth / outerHeight, top-left origin,
/// the same as Core Graphics' global coordinates).
nonisolated struct BrowserLaneWindowMetrics: Equatable, Sendable {
    let screenX: Double
    let screenY: Double
    let outerWidth: Double
    let outerHeight: Double
}

nonisolated struct BrowserLaneLocation: Equatable, Sendable {
    let elementNumber: Int
    let role: String
    let name: String?
    /// After scrolling, in the viewport (CSS pixels).
    let viewportRect: CGRect
    /// Its centre is inside the viewport.
    let isInViewport: Bool
    /// Something else is on top at its centre (a click there would reach that instead).
    let isCovered: Bool
    let viewportSizeInCSSPixels: CGSize
    let windowMetrics: BrowserLaneWindowMetrics
    let devicePixelRatio: Double
    let pageAddress: String
    /// Its frame and centre on screen (Core Graphics global coordinates), from
    /// the window metrics and the display's scale (BrowserLaneScreenGeometry).
    let frameInCoreGraphicsGlobalCoordinates: CGRect
    let centrePointInCoreGraphicsGlobalCoordinates: CGPoint
    /// The window's width matches the viewport's (no side panel): the left
    /// edge is then certain. When false, a click should be placed with the
    /// page's web area from Accessibility instead.
    let isHorizontalPlacementCertain: Bool
    /// A link's http(s) address as it is now (read again after a card, so
    /// a link the page pointed elsewhere meanwhile isn't clicked).
    var linkAddress: String? = nil
}

/// What a fill did. Never the field's text.
nonisolated struct BrowserLaneFillResult: Equatable, Sendable {
    let elementNumber: Int
    let role: String
    let name: String?
    /// The field reads back as the text given (a page may reformat or refuse it).
    let fieldHoldsTheText: Bool
    let pageAddress: String
}

/// Why the extension won't fill a field.
nonisolated enum BrowserLaneFieldRefusal: String, Equatable, Sendable {
    case password
    case oneTimeCode = "one-time code"
    case card
    case identityNumber = "identity number"
    case bankAccount = "bank account"
    case hidden
    case disabled
    case readOnly = "read-only"
    /// Something else is on top of the field at its centre (a person couldn't type into it there).
    case covered
    case notATextField = "not a text field"
    case longerThanTheFieldTakes = "longer than the field takes"
    case tooLong = "too long"

    /// The user's step: a secret elfhub never types.
    var isSensitiveField: Bool { [.password, .oneTimeCode, .card, .identityNumber, .bankAccount].contains(self) }
}

nonisolated enum BrowserLaneError: Error, Equatable {
    /// The connection's extension is older than the browser lane (or said
    /// nothing of its version): the user reloads it in Settings.
    case extensionNeedsReload(browserName: String, version: String?)
    case notConnected
    /// The tab in front is on a private website: the extension wasn't asked.
    case privateWebsite
    case browserWindowNotInFront
    case notAWebPage
    /// The page is on another site than the one elfhub checked.
    case tabMovedToAnotherSite
    /// The number is from an older outline, another document, or the element left the page.
    case elementGone
    /// The numbered element's role or name is no longer the outline's (the page reused it for something else).
    case elementChanged
    case fieldRefused(BrowserLaneFieldRefusal)
    case noAnswer
    case unexpectedAnswer
    case extensionReported(String)

    /// The words elfhub shows (or hands the screen agent).
    // Not localized: these reasons go to the screen agent's model as step results.
    var explanation: String {
        switch self {
        case let .extensionNeedsReload(browserName, version):
            return "elfhub's extension in \(browserName) is an older version (\(version ?? "unknown")) that can't take browser steps "
                + "(from \(BrowserLaneRules.minimumExtensionVersion)). Reload it in Settings › Tools and capabilities › Browser extension, then try again."
        case .notConnected: return "elfhub's extension isn't connected in this browser."
        case .privateWebsite: return BrowserPageReadingRules.keptPrivateReason
        case .browserWindowNotInFront: return "The browser window isn't the one in front."
        case .notAWebPage: return "The tab in front isn't a web page."
        case .tabMovedToAnotherSite: return "The tab in front is on another site now."
        case .elementGone: return "That element is gone; read the page's outline again."
        case .elementChanged: return "That element changed since the outline; read the page's outline again."
        case let .fieldRefused(refusal):
            switch refusal {
            case .password, .oneTimeCode, .card, .identityNumber, .bankAccount:
                let article = refusal == .identityNumber ? "an" : "a"
                return "That's \(article) \(refusal.rawValue) field: the user fills it in themselves."
            case .hidden, .disabled, .readOnly:
                return "That field is \(refusal.rawValue), so it can't be filled."
            case .covered: return "Something else covers that field, so it can't be filled."
            case .notATextField: return "That element isn't a text field."
            case .longerThanTheFieldTakes: return "The text is longer than that field takes."
            case .tooLong: return "The text is longer than elfhub fills in one step (\(BrowserLaneRules.fillMaximumCharacters) characters)."
            }
        case .noAnswer: return "The extension didn't answer."
        case .unexpectedAnswer: return "The extension's answer wasn't what elfhub expected."
        case let .extensionReported(words): return "The extension said: \(words)"
        }
    }
}

// MARK: - Rules (pure)

nonisolated enum BrowserLaneRules {
    /// The extension that answers numberedOutline, locate and fill.
    static let minimumExtensionVersion = "1.13.0"
    /// The most text one fill sets (the extension refuses more too).
    static let fillMaximumCharacters = 20_000
    /// Each request is quick; the extension gives up after 5 s and says so.
    static let requestTimeoutSeconds = 6.0
    static let pingTimeoutSeconds = 2.0

    static let elementGoneWords = "element gone, ask for the outline again"
    static let elementChangedWords = "element changed, ask for the outline again"
    static let refusedPrefix = "refused: "

    static func needsReload(extensionVersion: String?) -> Bool {
        !KitPageCodeRules.isExtensionVersion(extensionVersion, atLeast: minimumExtensionVersion)
    }

    /// The error for the extension's own words when it answered "ok": false.
    static func error(forExtensionWords extensionWords: String, browserName: String, extensionVersion: String?) -> BrowserLaneError {
        if extensionWords == elementGoneWords { return .elementGone }
        if extensionWords == elementChangedWords { return .elementChanged }
        if extensionWords.hasPrefix(refusedPrefix) {
            let refusalWords = String(extensionWords.dropFirst(refusedPrefix.count))
            if let refusal = BrowserLaneFieldRefusal(rawValue: refusalWords) { return .fieldRefused(refusal) }
            return .extensionReported(extensionWords)
        }
        switch extensionWords {
        // An extension older than the lane doesn't know the request.
        case "unknown request type": return .extensionNeedsReload(browserName: browserName, version: extensionVersion)
        case "browser window not in front": return .browserWindowNotInFront
        case "the tab in front is on another site now": return .tabMovedToAnotherSite
        case "this page cannot be read (only http and https pages)", "no active tab": return .notAWebPage
        case "timed out": return .noAnswer
        default: return .extensionReported(extensionWords)
        }
    }

    static func error(forBridgeError bridgeError: Error, browserName: String, extensionVersion: String?) -> BrowserLaneError {
        switch bridgeError as? BrowserExtensionBridgeError {
        case let .extensionReported(extensionWords):
            return error(forExtensionWords: extensionWords, browserName: browserName, extensionVersion: extensionVersion)
        case .notConnected, .connectionClosed: return .notConnected
        case .timedOut: return .noAnswer
        default: return .noAnswer
        }
    }

    /// The text as elfhub returns it: with personal numbers (card, social
    /// security, health card numbers…) hidden while that's switched on, as in
    /// screenshots and inspect_page's outlines.
    static func shownText(_ text: String?, hidesPersonalNumbers: Bool) -> String? {
        guard hidesPersonalNumbers, let text else { return text }
        return SensitiveIdentifierDetector.textHidingPersonalNumbers(text)
    }

    /// A numbered outline from the extension's answer, or nil when the answer
    /// isn't one. Anything but the listed fields (a value, say) is never read.
    /// Every text it carries (names, headings, title, address, link
    /// addresses, frame origins) has its personal numbers hidden when
    /// `hidesPersonalNumbers`.
    static func numberedOutline(
        fromPayload payload: [String: Any], connectionIdentifier: UUID, pageHost: String, hidesPersonalNumbers: Bool
    ) -> BrowserLaneNumberedOutline? {
        guard let viewport = payload["viewport"] as? [String: Any],
              let viewportWidth = ExtensionPageMapBuilder.numberValue(viewport["width"]),
              let viewportHeight = ExtensionPageMapBuilder.numberValue(viewport["height"]),
              let rawElements = payload["elements"] as? [Any],
              let outlineToken = payload["outlineToken"] as? String, !outlineToken.isEmpty,
              let documentToken = payload["documentToken"] as? String, !documentToken.isEmpty,
              let pageAddress = payload["url"] as? String else { return nil }
        var elements: [BrowserLaneNumberedElement] = []
        for rawElement in rawElements {
            guard let fields = rawElement as? [String: Any],
                  let number = (fields["number"] as? NSNumber)?.intValue ?? fields["number"] as? Int, number >= 1,
                  let viewportRect = ExtensionPageMapBuilder.rect(from: fields["rect"]) else { continue }
            let role = (fields["role"] as? String ?? "").lowercased()
            let nameAsThePageGaveIt = ExtensionPageMapBuilder.shortText(fields["name"] as? String)
            let name = shownText(nameAsThePageGaveIt, hidesPersonalNumbers: hidesPersonalNumbers)
            let tagName = (fields["tagName"] as? String ?? "").lowercased()
            let fieldType = (fields["fieldType"] as? String)?.lowercased()
            // elfhub classifies a field again from its name and type, so a field the extension missed (or an older
            // extension's answer) is still the user's step.
            let frameOrigin = role == "frame" ? fields["frameOrigin"] as? String : nil
            // A payment processor's frame holds card fields elfhub can't see into: a card field, whatever the extension said.
            let paymentFrameField: BrowserLaneSensitiveField? = frameOrigin.map(BrowserLanePaymentFrames.isPaymentProcessorOrigin) == true
                ? .card : nil
            let sensitiveField = (fields["sensitiveField"] as? String).flatMap(BrowserLaneSensitiveField.init(rawValue:))
                ?? paymentFrameField
                ?? sensitiveFieldFromItsName(role: role, tagName: tagName, fieldType: fieldType, name: nameAsThePageGaveIt)
            var numberedElement = BrowserLaneNumberedElement(
                number: number,
                role: role,
                name: name,
                tagName: tagName,
                fieldType: fieldType,
                linkAddress: role == "link"
                    ? shownText(AccessibilitySnapshotter.webAddressText(from: fields["href"] as? String), hidesPersonalNumbers: hidesPersonalNumbers)
                    : nil,
                sensitiveField: sensitiveField,
                isFillable: fields["fillable"] as? Bool == true && fields["sensitiveField"] == nil && sensitiveField == nil,
                isChecked: fields["checked"] as? Bool,
                isDisabled: fields["disabled"] as? Bool == true,
                viewportRect: viewportRect,
                frameOrigin: shownText(frameOrigin, hidesPersonalNumbers: hidesPersonalNumbers),
                nameHadPersonalNumbers: name != nameAsThePageGaveIt
            )
            // A button's form, or a field's (the part its form's default button is in); a link's form says
            // nothing about where it goes.
            let isFormField = ["input", "textarea", "select"].contains(tagName)
            if role == "button" || isFormField {
                numberedElement.formContext = shownText(
                    ExtensionPageMapBuilder.shortText(fields["formContext"] as? String),
                    hidesPersonalNumbers: hidesPersonalNumbers
                )
            }
            numberedElement.isSubmitButton = role == "button" && fields["submitButton"] as? Bool == true
            if isFormField {
                numberedElement.formSubmitName = shownText(
                    ExtensionPageMapBuilder.shortText(fields["formSubmitName"] as? String),
                    hidesPersonalNumbers: hidesPersonalNumbers
                )
            }
            numberedElement.hasPriceNearby = fields["priceNearby"] as? Bool == true
            elements.append(numberedElement)
        }
        let headings = ((payload["headings"] as? [Any]) ?? []).compactMap {
            shownText(ExtensionPageMapBuilder.shortText($0 as? String), hidesPersonalNumbers: hidesPersonalNumbers)
        }
        return BrowserLaneNumberedOutline(
            connectionIdentifier: connectionIdentifier,
            pageHost: pageHost,
            pageAddress: shownText(pageAddress, hidesPersonalNumbers: hidesPersonalNumbers) ?? "",
            pageTitle: shownText(ExtensionPageMapBuilder.shortText(payload["title"] as? String), hidesPersonalNumbers: hidesPersonalNumbers),
            headings: headings,
            elements: elements,
            isTruncated: payload["truncated"] as? Bool == true,
            viewportSizeInCSSPixels: CGSize(width: viewportWidth, height: viewportHeight),
            outlineToken: outlineToken,
            documentToken: documentToken
        )
    }

    /// Roles of an element the user types into, as page_map.js counts them.
    static let typedTextRoles: Set<String> = ["textbox", "searchbox", "combobox", "spinbutton"]

    /// A form field's (or typing role's) kind from what the outline says of it: its name (its label) and input type.
    static func sensitiveFieldFromItsName(role: String, tagName: String, fieldType: String?, name: String?) -> BrowserLaneSensitiveField? {
        let isField = ["input", "textarea", "select"].contains(tagName) || typedTextRoles.contains(role)
        guard isField else { return nil }
        return BrowserLaneSensitiveFieldClassifier.sensitiveField(of: BrowserLaneSensitiveFieldClassifier.FieldDescription(
            tagName: tagName,
            inputType: fieldType,
            describingTexts: [name]
        ))
    }
}

/// Hosts as the lane compares them: lowercased, an IPv6 address without its
/// brackets (a page's location.hostname keeps them; URL's host may not), the
/// same as page_map.js's comparableHost.
/// The active tab as one ping saw it, for the check after a browser step:
/// its address, the address it is loading (empty when none) and Chrome's
/// loading status ("loading", "complete", or empty when not sent). Used for
/// that check only, never kept or logged.
nonisolated struct BrowserLaneActiveTabReading: Equatable, Sendable {
    var address: String
    var pendingAddress: String
    var loadingStatus: String
}

/// While a secret field is the user's turn: where the page is and whether
/// the field is still there, holds something and has the focus — true or
/// false only, never what it holds.
nonisolated struct BrowserLaneUsersTurnState: Equatable, Sendable {
    var address: String
    var documentToken: String
    var fieldIsPresent: Bool
    var fieldHasValue: Bool
    var fieldHasFocus: Bool
    /// Another tab than the outline's is in front: nothing was asked, and
    /// the turn is still the user's (the other tab's page is never read
    /// as this one moving on).
    var anotherTabIsActive = false
}

nonisolated enum BrowserLaneHosts {
    static func comparableHost(_ host: String) -> String {
        let lowercasedHost = host.lowercased()
        guard lowercasedHost.hasPrefix("["), lowercasedHost.hasSuffix("]"), lowercasedHost.count >= 2 else { return lowercasedHost }
        return String(lowercasedHost.dropFirst().dropLast())
    }

    static func areTheSame(_ firstHost: String, _ secondHost: String) -> Bool {
        comparableHost(firstHost) == comparableHost(secondHost)
    }
}

// MARK: - Placing the viewport on screen (pure)

/// Pinch zoom's part of the layout viewport that shows: its top-left corner
/// in the layout viewport and how much larger it is drawn.
nonisolated struct BrowserLaneVisualViewport: Equatable, Sendable {
    let offsetLeft: Double
    let offsetTop: Double
    let scale: Double

    init?(payload: Any?) {
        guard let fields = payload as? [String: Any],
              let offsetLeft = ExtensionPageMapBuilder.numberValue(fields["offsetLeft"]),
              let offsetTop = ExtensionPageMapBuilder.numberValue(fields["offsetTop"]),
              let scale = ExtensionPageMapBuilder.numberValue(fields["scale"]), scale > 0 else { return nil }
        self.offsetLeft = offsetLeft
        self.offsetTop = offsetTop
        self.scale = scale
    }
}

nonisolated enum BrowserLaneScreenGeometry {
    /// Where a rect of the layout viewport shows under pinch zoom, in the
    /// layout viewport's own frame (what the window's web area maps):
    /// ((x − offsetLeft) × scale, (y − offsetTop) × scale, w × scale, h × scale).
    /// Unchanged without pinch zoom.
    static func visibleViewportRect(ofLayoutRect layoutRect: CGRect, visualViewport: BrowserLaneVisualViewport?) -> CGRect {
        guard let visualViewport else { return layoutRect }
        let scale = CGFloat(visualViewport.scale)
        return CGRect(
            x: (layoutRect.minX - CGFloat(visualViewport.offsetLeft)) * scale,
            y: (layoutRect.minY - CGFloat(visualViewport.offsetTop)) * scale,
            width: layoutRect.width * scale,
            height: layoutRect.height * scale
        )
    }

    /// Where the viewport's top-left corner is on screen and how many screen
    /// points one CSS pixel takes (the browser's zoom). The zoom is the device
    /// pixel ratio over the display's backing scale (2 at 100 % on Retina);
    /// without the display's scale, the window's width over the viewport's.
    /// The browser's toolbar is what the window has above the viewport; the
    /// viewport is taken to start at the window's left edge.
    static func viewportPlacement(
        windowMetrics: BrowserLaneWindowMetrics,
        viewportSizeInCSSPixels: CGSize,
        devicePixelRatio: Double,
        displayBackingScaleFactor: Double?
    ) -> (origin: CGPoint, pointsPerCSSPixel: Double, isHorizontalPlacementCertain: Bool)? {
        guard viewportSizeInCSSPixels.width > 0, viewportSizeInCSSPixels.height > 0,
              windowMetrics.outerWidth > 0, windowMetrics.outerHeight > 0 else { return nil }
        let pointsPerCSSPixel: Double
        if let displayBackingScaleFactor, displayBackingScaleFactor > 0, devicePixelRatio > 0 {
            pointsPerCSSPixel = devicePixelRatio / displayBackingScaleFactor
        } else {
            pointsPerCSSPixel = windowMetrics.outerWidth / Double(viewportSizeInCSSPixels.width)
        }
        guard pointsPerCSSPixel.isFinite, pointsPerCSSPixel > 0 else { return nil }
        let viewportWidthInPoints = Double(viewportSizeInCSSPixels.width) * pointsPerCSSPixel
        let viewportHeightInPoints = Double(viewportSizeInCSSPixels.height) * pointsPerCSSPixel
        let toolbarHeightInPoints = max(0, windowMetrics.outerHeight - viewportHeightInPoints)
        let horizontalGapInPoints = abs(windowMetrics.outerWidth - viewportWidthInPoints)
        return (
            CGPoint(x: windowMetrics.screenX, y: windowMetrics.screenY + toolbarHeightInPoints),
            pointsPerCSSPixel,
            horizontalGapInPoints <= 2
        )
    }

    static func screenFrame(ofViewportRect viewportRect: CGRect, viewportOrigin: CGPoint, pointsPerCSSPixel: Double) -> CGRect {
        let scale = CGFloat(pointsPerCSSPixel)
        return CGRect(
            x: viewportOrigin.x + viewportRect.minX * scale,
            y: viewportOrigin.y + viewportRect.minY * scale,
            width: viewportRect.width * scale,
            height: viewportRect.height * scale
        )
    }

    /// The backing scale of the display holding this point (Core Graphics
    /// global coordinates), or nil when none does.
    @MainActor
    static func displayBackingScaleFactor(atCoreGraphicsGlobalPoint point: CGPoint) -> Double? {
        guard let primaryScreenHeight = NSScreen.screens.first?.frame.height else { return nil }
        // NSScreen frames start at the primary display's bottom left; Core Graphics' at its top left.
        let appKitPoint = CGPoint(x: point.x, y: primaryScreenHeight - point.y)
        return NSScreen.screens.first { $0.frame.contains(appKitPoint) }.map { Double($0.backingScaleFactor) }
    }
}

// MARK: - The requests

/// What the browser lane needs from the bridge (faked in tests).
@MainActor
protocol BrowserLaneExtensionChannel: AnyObject {
    var connections: [BrowserExtensionConnectionInfo] { get }
    func request(_ type: String, fields: [String: Any], on connectionIdentifier: UUID, timeoutSeconds: Double) async throws -> [String: Any]
}

extension BrowserExtensionBridge: BrowserLaneExtensionChannel {}

@MainActor
final class BrowserLaneClient {
    private let channel: BrowserLaneExtensionChannel
    private let isPrivateHost: (String?) -> Bool
    private let displayBackingScaleFactorAtPoint: (CGPoint) -> Double?
    private let hidesPersonalNumbers: () -> Bool

    init(
        channel: BrowserLaneExtensionChannel,
        isPrivateHost: @escaping (String?) -> Bool,
        displayBackingScaleFactorAtPoint: @escaping (CGPoint) -> Double?,
        hidesPersonalNumbers: @escaping () -> Bool
    ) {
        self.channel = channel
        self.isPrivateHost = isPrivateHost
        self.displayBackingScaleFactorAtPoint = displayBackingScaleFactorAtPoint
        self.hidesPersonalNumbers = hidesPersonalNumbers
    }

    /// The page in front's controls, numbered. Refused before asking when
    /// the extension is too old, its window isn't focused, or its active tab
    /// is on a private website.
    func numberedOutline(on connectionIdentifier: UUID) async throws -> BrowserLaneNumberedOutline {
        let connection = try connectionReadyForTheLane(connectionIdentifier)
        let pageHost = try await checkedActiveTabHost(of: connection)
        let payload = try await send("numberedOutline", fields: ["expectedHost": pageHost], to: connection)
        let returnedHost = try checkedReturnedHost(payload, expectedHost: pageHost)
        guard var outline = BrowserLaneRules.numberedOutline(
            fromPayload: payload,
            connectionIdentifier: connectionIdentifier,
            pageHost: returnedHost,
            hidesPersonalNumbers: hidesPersonalNumbers()
        ) else { throw BrowserLaneError.unexpectedAnswer }
        outline.tabIdentifier = (payload["tabId"] as? NSNumber)?.intValue
        return outline
    }

    /// Scrolls element N of the outline into the middle of the view and says
    /// where it is on screen. Nothing is clicked.
    func locate(elementNumber: Int, in outline: BrowserLaneNumberedOutline) async throws -> BrowserLaneLocation {
        let connection = try connectionReadyForTheLane(outline.connectionIdentifier)
        try await checkActiveTabIsStillOn(outline.pageHost, connection: connection)
        let payload = try await send("locate", fields: [
            "elementNumber": elementNumber,
            "outlineToken": outline.outlineToken,
            "expectedHost": outline.pageHost,
        ].merging(Self.expectedIdentityFields(elementNumber: elementNumber, in: outline)) { requestValue, _ in requestValue }, to: connection)
        _ = try checkedReturnedHost(payload, expectedHost: outline.pageHost)
        guard payload["documentToken"] as? String == outline.documentToken else { throw BrowserLaneError.elementGone }
        guard let layoutViewportRect = ExtensionPageMapBuilder.rect(from: payload["rect"]),
              let viewport = payload["viewport"] as? [String: Any],
              let viewportWidth = ExtensionPageMapBuilder.numberValue(viewport["width"]),
              let viewportHeight = ExtensionPageMapBuilder.numberValue(viewport["height"]),
              let window = payload["window"] as? [String: Any],
              let screenX = ExtensionPageMapBuilder.numberValue(window["screenX"]),
              let screenY = ExtensionPageMapBuilder.numberValue(window["screenY"]),
              let outerWidth = ExtensionPageMapBuilder.numberValue(window["outerWidth"]),
              let outerHeight = ExtensionPageMapBuilder.numberValue(window["outerHeight"]),
              let devicePixelRatio = ExtensionPageMapBuilder.numberValue(payload["devicePixelRatio"]),
              let pageAddress = payload["url"] as? String else { throw BrowserLaneError.unexpectedAnswer }
        let windowMetrics = BrowserLaneWindowMetrics(screenX: screenX, screenY: screenY, outerWidth: outerWidth, outerHeight: outerHeight)
        let viewportSize = CGSize(width: viewportWidth, height: viewportHeight)
        // Under pinch zoom, where the element shows in the layout viewport's frame.
        let viewportRect = BrowserLaneScreenGeometry.visibleViewportRect(
            ofLayoutRect: layoutViewportRect,
            visualViewport: BrowserLaneVisualViewport(payload: payload["visualViewport"])
        )
        let windowCentre = CGPoint(x: screenX + outerWidth / 2, y: screenY + outerHeight / 2)
        guard let placement = BrowserLaneScreenGeometry.viewportPlacement(
            windowMetrics: windowMetrics,
            viewportSizeInCSSPixels: viewportSize,
            devicePixelRatio: devicePixelRatio,
            displayBackingScaleFactor: displayBackingScaleFactorAtPoint(windowCentre)
        ) else { throw BrowserLaneError.unexpectedAnswer }
        let screenFrame = BrowserLaneScreenGeometry.screenFrame(
            ofViewportRect: viewportRect,
            viewportOrigin: placement.origin,
            pointsPerCSSPixel: placement.pointsPerCSSPixel
        )
        let hidesNumbers = hidesPersonalNumbers()
        var location = BrowserLaneLocation(
            elementNumber: elementNumber,
            role: (payload["role"] as? String ?? "").lowercased(),
            name: BrowserLaneRules.shownText(ExtensionPageMapBuilder.shortText(payload["name"] as? String), hidesPersonalNumbers: hidesNumbers),
            viewportRect: viewportRect,
            isInViewport: payload["isInViewport"] as? Bool == true,
            isCovered: payload["isCovered"] as? Bool == true,
            viewportSizeInCSSPixels: viewportSize,
            windowMetrics: windowMetrics,
            devicePixelRatio: devicePixelRatio,
            pageAddress: BrowserLaneRules.shownText(pageAddress, hidesPersonalNumbers: hidesNumbers) ?? "",
            frameInCoreGraphicsGlobalCoordinates: screenFrame,
            centrePointInCoreGraphicsGlobalCoordinates: CGPoint(x: screenFrame.midX, y: screenFrame.midY),
            isHorizontalPlacementCertain: placement.isHorizontalPlacementCertain
        )
        location.linkAddress = BrowserLaneRules.shownText(
            AccessibilitySnapshotter.webAddressText(from: payload["href"] as? String),
            hidesPersonalNumbers: hidesNumbers
        )
        return location
    }

    /// Sets text field N's whole text. Only for a browser step the gate
    /// allowed (browser_fill); the extension refuses a password, one-time-code or card
    /// field and a hidden, disabled or read-only one. The answer never
    /// carries the field's text.
    func fill(elementNumber: Int, in outline: BrowserLaneNumberedOutline, text: String) async throws -> BrowserLaneFillResult {
        // Counted as the extension counts (UTF-16), so both refuse the same text.
        guard text.utf16.count <= BrowserLaneRules.fillMaximumCharacters else {
            throw BrowserLaneError.fieldRefused(.tooLong)
        }
        if let listedElement = outline.elements.first(where: { $0.number == elementNumber }),
           let sensitiveField = listedElement.sensitiveField {
            throw BrowserLaneError.fieldRefused(BrowserLaneFieldRefusal(rawValue: sensitiveField.rawValue) ?? .password)
        }
        let connection = try connectionReadyForTheLane(outline.connectionIdentifier)
        try await checkActiveTabIsStillOn(outline.pageHost, connection: connection)
        let payload = try await send("fill", fields: [
            "elementNumber": elementNumber,
            "outlineToken": outline.outlineToken,
            "expectedHost": outline.pageHost,
            "text": text,
        ].merging(Self.expectedIdentityFields(elementNumber: elementNumber, in: outline)) { requestValue, _ in requestValue }, to: connection)
        _ = try checkedReturnedHost(payload, expectedHost: outline.pageHost)
        guard payload["filled"] as? Bool == true, let pageAddress = payload["url"] as? String else {
            throw BrowserLaneError.unexpectedAnswer
        }
        let hidesNumbers = hidesPersonalNumbers()
        return BrowserLaneFillResult(
            elementNumber: elementNumber,
            role: (payload["role"] as? String ?? "").lowercased(),
            name: BrowserLaneRules.shownText(ExtensionPageMapBuilder.shortText(payload["name"] as? String), hidesPersonalNumbers: hidesNumbers),
            fieldHoldsTheText: payload["holdsTheText"] as? Bool == true,
            pageAddress: BrowserLaneRules.shownText(pageAddress, hidesPersonalNumbers: hidesNumbers) ?? ""
        )
    }

    // MARK: Checks before and after

    /// The active tab's host, once it is known to be a web page that isn't
    /// private, in the focused window, through an extension new enough for
    /// the lane: a browser step's check before and after it.
    func activeTabHost(on connectionIdentifier: UUID) async throws -> String {
        let connection = try connectionReadyForTheLane(connectionIdentifier)
        return try await checkedActiveTabHost(of: connection)
    }

    /// The active tab after a browser step: its address, the address it is
    /// loading and whether it finished, in the focused window. Throws
    /// BrowserLaneError.privateWebsite when either address is on a private
    /// website (neither is handed on then).
    /// The user's turn at a secret field: the page's address and document,
    /// and true or false for the field (there, holding something, focused).
    /// Asked only after the ping found the outline's host in front (never a
    /// private website); the answer's own address is checked again.
    /// Pinned to the outline's tab: with another tab in front, nothing is
    /// asked and the answer says so (the turn is still the user's).
    func usersTurnState(elementNumber: Int, in outline: BrowserLaneNumberedOutline) async throws -> BrowserLaneUsersTurnState {
        let anotherTabIsActiveState = BrowserLaneUsersTurnState(address: "", documentToken: "", fieldIsPresent: false, fieldHasValue: false,
                                                                fieldHasFocus: false, anotherTabIsActive: true)
        let connection = try connectionReadyForTheLane(outline.connectionIdentifier)
        if let outlineTabIdentifier = outline.tabIdentifier {
            let pingAnswer = try await send("ping", fields: [:], to: connection, timeoutSeconds: BrowserLaneRules.pingTimeoutSeconds)
            if let activeTabIdentifier = (pingAnswer["tabId"] as? NSNumber)?.intValue, activeTabIdentifier != outlineTabIdentifier {
                return anotherTabIsActiveState
            }
        }
        try await checkActiveTabIsStillOn(outline.pageHost, connection: connection)
        var requestFields: [String: Any] = [
            "elementNumber": elementNumber,
            "outlineToken": outline.outlineToken,
            "expectedHost": outline.pageHost,
        ]
        if let outlineTabIdentifier = outline.tabIdentifier {
            requestFields["tabId"] = outlineTabIdentifier
        }
        let payload = try await send("usersTurnState", fields: requestFields, to: connection)
        if payload["otherTabActive"] as? Bool == true {
            return anotherTabIsActiveState
        }
        _ = try checkedReturnedHost(payload, expectedHost: outline.pageHost)
        return BrowserLaneUsersTurnState(
            address: payload["url"] as? String ?? "",
            documentToken: payload["documentToken"] as? String ?? "",
            fieldIsPresent: payload["fieldPresent"] as? Bool == true,
            fieldHasValue: payload["hasValue"] as? Bool == true,
            fieldHasFocus: payload["hasFocus"] as? Bool == true
        )
    }

    func activeTabReading(on connectionIdentifier: UUID) async throws -> BrowserLaneActiveTabReading {
        let connection = try connectionReadyForTheLane(connectionIdentifier)
        let pingAnswer = try await send("ping", fields: [:], to: connection, timeoutSeconds: BrowserLaneRules.pingTimeoutSeconds)
        guard pingAnswer["browserWindowFocused"] as? Bool == true else { throw BrowserLaneError.browserWindowNotInFront }
        let reading = BrowserLaneActiveTabReading(
            address: pingAnswer["url"] as? String ?? "",
            pendingAddress: pingAnswer["pendingUrl"] as? String ?? "",
            loadingStatus: pingAnswer["status"] as? String ?? ""
        )
        if isPrivateHost(BrowserPageMapBuilder.pageHost(fromWebAreaAddress: reading.address))
            || isPrivateHost(BrowserPageMapBuilder.pageHost(fromWebAreaAddress: reading.pendingAddress)) {
            throw BrowserLaneError.privateWebsite
        }
        return reading
    }

    /// The role and name the outline gave element N, so the page refuses an element it reused for something else
    /// ("element changed"). Nothing when the number isn't in the outline, and no name when elfhub hid a personal
    /// number in it (the page still checks what it remembers).
    private static func expectedIdentityFields(elementNumber: Int, in outline: BrowserLaneNumberedOutline) -> [String: Any] {
        guard let listedElement = outline.elements.first(where: { $0.number == elementNumber }) else { return [:] }
        if listedElement.nameHadPersonalNumbers { return ["expectedRole": listedElement.role] }
        return ["expectedRole": listedElement.role, "expectedName": listedElement.name ?? ""]
    }

    private func connectionReadyForTheLane(_ connectionIdentifier: UUID) throws -> BrowserExtensionConnectionInfo {
        guard let connection = channel.connections.first(where: { $0.connectionIdentifier == connectionIdentifier }) else {
            throw BrowserLaneError.notConnected
        }
        if BrowserLaneRules.needsReload(extensionVersion: connection.extensionVersion) {
            throw BrowserLaneError.extensionNeedsReload(browserName: connection.browserName, version: connection.extensionVersion)
        }
        return connection
    }

    /// The active tab's host from a ping, once it is known to be a web page
    /// that isn't private, in the focused window.
    private func checkedActiveTabHost(of connection: BrowserExtensionConnectionInfo) async throws -> String {
        let pingAnswer = try await send("ping", fields: [:], to: connection, timeoutSeconds: BrowserLaneRules.pingTimeoutSeconds)
        guard pingAnswer["browserWindowFocused"] as? Bool == true else { throw BrowserLaneError.browserWindowNotInFront }
        // Used for this check only, never kept or logged.
        let activeTabHost = BrowserPageMapBuilder.pageHost(fromWebAreaAddress: pingAnswer["url"] as? String)
        if isPrivateHost(activeTabHost) { throw BrowserLaneError.privateWebsite }
        guard let activeTabHost else { throw BrowserLaneError.notAWebPage }
        return BrowserLaneHosts.comparableHost(activeTabHost)
    }

    private func checkActiveTabIsStillOn(_ pageHost: String, connection: BrowserExtensionConnectionInfo) async throws {
        let activeTabHost = try await checkedActiveTabHost(of: connection)
        guard BrowserLaneHosts.areTheSame(activeTabHost, pageHost) else { throw BrowserLaneError.tabMovedToAnotherSite }
    }

    /// The answer's own address: never a private website, and still the host asked about.
    private func checkedReturnedHost(_ payload: [String: Any], expectedHost: String) throws -> String {
        let returnedHost = BrowserPageMapBuilder.pageHost(fromWebAreaAddress: payload["url"] as? String)
        if isPrivateHost(returnedHost) { throw BrowserLaneError.privateWebsite }
        guard let returnedHost else { throw BrowserLaneError.unexpectedAnswer }
        guard BrowserLaneHosts.areTheSame(returnedHost, expectedHost) else { throw BrowserLaneError.tabMovedToAnotherSite }
        return BrowserLaneHosts.comparableHost(returnedHost)
    }

    private func send(
        _ type: String,
        fields: [String: Any],
        to connection: BrowserExtensionConnectionInfo,
        timeoutSeconds: Double = BrowserLaneRules.requestTimeoutSeconds
    ) async throws -> [String: Any] {
        do {
            return try await channel.request(type, fields: fields, on: connection.connectionIdentifier, timeoutSeconds: timeoutSeconds)
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch {
            throw BrowserLaneRules.error(forBridgeError: error, browserName: connection.browserName, extensionVersion: connection.extensionVersion)
        }
    }
}

// MARK: - On the bridge

extension BrowserExtensionBridge {
    /// The browser lane through this bridge, with the user's private websites
    /// and the real displays.
    var browserLane: BrowserLaneClient {
        BrowserLaneClient(
            channel: self,
            isPrivateHost: { host in PrivateWebsiteList.shared.isPrivate(host: host) },
            displayBackingScaleFactorAtPoint: { point in BrowserLaneScreenGeometry.displayBackingScaleFactor(atCoreGraphicsGlobalPoint: point) },
            hidesPersonalNumbers: { ScreenshotSensitiveContentMasker.isEnabled }
        )
    }

    func numberedOutline(on connectionIdentifier: UUID) async throws -> BrowserLaneNumberedOutline {
        try await browserLane.numberedOutline(on: connectionIdentifier)
    }

    func locate(elementNumber: Int, in outline: BrowserLaneNumberedOutline) async throws -> BrowserLaneLocation {
        try await browserLane.locate(elementNumber: elementNumber, in: outline)
    }

    func fill(elementNumber: Int, in outline: BrowserLaneNumberedOutline, text: String) async throws -> BrowserLaneFillResult {
        try await browserLane.fill(elementNumber: elementNumber, in: outline, text: text)
    }
}
