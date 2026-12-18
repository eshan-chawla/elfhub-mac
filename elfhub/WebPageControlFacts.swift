//
//  WebPageControlFacts.swift
//  elfhub
//
//  What the latest browser outline said about a page's controls, kept for
//  the screen agent's pointer steps (a click or typing at a screen point,
//  not by number): which fields are secret (password, one-time code, card,
//  identity number, bank details), which button submits a form and what
//  that part of the form is called, which button Return in a field
//  presses, and whether money shows on the page. Matched to the element
//  Accessibility finds by the page's host and the control's frame on
//  screen (a secret field also by its name, wherever the page scrolled
//  it), so the pointer path keeps the browser path's hard lines: typing
//  into a field the outline called secret is the user's step, after the
//  user's turn too. Kept until the next outline replaces it; never a
//  field's value.
//

import CoreGraphics
import Foundation

nonisolated struct WebPageControlFacts: Equatable, Sendable {

    nonisolated struct Control: Equatable, Sendable {
        /// On screen when the outline was read (nil when the page's web area
        /// couldn't be placed then).
        let frameInCoreGraphicsGlobalCoordinates: CGRect?
        /// The extension's role word ("button", "textbox", "link", …).
        let role: String
        let name: String?
        let sensitiveField: BrowserLaneSensitiveField?
        let formContext: String?
        let isSubmitButton: Bool
        let formSubmitName: String?
        let hasPriceNearby: Bool
    }

    let pageHost: String
    let controls: [Control]
    /// A card field, a payment processor's frame or a form named for paying
    /// is on the page: "Subscribe" or "Transfer" there commits money.
    let pageHasPaymentContext: Bool

    /// The facts of an outline, each control placed on screen with the
    /// page's web area (nil: names only).
    init(outline: BrowserLaneNumberedOutline, webAreaFrameInCoreGraphicsGlobalCoordinates webAreaFrame: CGRect?) {
        pageHost = outline.pageHost
        controls = outline.elements.map { element in
            Control(
                frameInCoreGraphicsGlobalCoordinates: webAreaFrame.flatMap { webAreaFrame in
                    ExtensionPageGeometry.globalFrame(
                        ofViewportRect: element.viewportRect,
                        viewportWidthInCSSPixels: Double(outline.viewportSizeInCSSPixels.width),
                        webAreaFrameInCoreGraphicsGlobalCoordinates: webAreaFrame
                    )
                },
                role: element.role,
                name: element.name,
                sensitiveField: BrowserStepRules.sensitiveField(of: element),
                formContext: element.formContext,
                isSubmitButton: element.isSubmitButton,
                formSubmitName: element.formSubmitName,
                hasPriceNearby: element.hasPriceNearby
            )
        }
        pageHasPaymentContext = controls.contains { control in
            if control.sensitiveField == .card { return true }
            guard let formContext = control.formContext else { return false }
            return [.pay, .buy, .placeOrder].contains(WebCommitmentConsent.commitment(inText: formContext))
        }
    }

    init(pageHost: String, controls: [Control], pageHasPaymentContext: Bool) {
        self.pageHost = pageHost
        self.controls = controls
        self.pageHasPaymentContext = pageHasPaymentContext
    }

    /// Accessibility's roles for a field text is typed into.
    static let textEntryRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    /// The outline's control Accessibility's element is: on the same site,
    /// at the same place on screen; a secret field also by its name when it
    /// has moved (the page scrolled since the outline).
    func control(matching elementFacts: AccessibilityElementFacts) -> Control? {
        guard let elementHost = elementFacts.webPageHost, BrowserLaneHosts.areTheSame(elementHost, pageHost) else { return nil }
        if let elementFrame = elementFacts.frameInCoreGraphicsGlobalCoordinates,
           let controlAtTheSamePlace = controls.first(where: { control in
               control.frameInCoreGraphicsGlobalCoordinates.map { BrowserStepRules.framesMatch($0, elementFrame) } ?? false
           }) {
            return controlAtTheSamePlace
        }
        guard let role = elementFacts.role, Self.textEntryRoles.contains(role),
              let elementName = Self.comparableName(elementFacts.title), !elementName.isEmpty else { return nil }
        return controls.first { control in
            control.sensitiveField != nil && Self.comparableName(control.name) == elementName
        }
    }

    /// Accessibility's facts with what the outline said about the same control.
    func enriched(_ elementFacts: AccessibilityElementFacts) -> AccessibilityElementFacts {
        guard let elementHost = elementFacts.webPageHost, BrowserLaneHosts.areTheSame(elementHost, pageHost) else { return elementFacts }
        var enrichedFacts = elementFacts
        enrichedFacts.webPageHasPaymentContext = pageHasPaymentContext
        enrichedFacts.webControlFromTheOutline = control(matching: elementFacts)
        return enrichedFacts
    }

    private static func comparableName(_ name: String?) -> String? {
        name.map { $0.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    }
}
