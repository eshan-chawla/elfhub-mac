//
//  AccessibilityControlSearch.swift
//  elfhub
//
//  Two reading tools for the screen agent that save steps in a native app:
//  find_control searches the whole window in front for controls whose name
//  or text holds a word (past the 100 rows the controls list beside each
//  screenshot stops at), and read_window_text reads the window's text (the
//  focused text area's, else its static texts in reading order) instead of
//  scrolling screenshots.
//
//  Both read through Accessibility only, act on nothing and use no step.
//  Neither runs in a browser (read_page reads pages, through the extension
//  and with the private-website rules), in elfhub's own window, in an app
//  kept private, or while Secure Event Input is on; neither ever reads a
//  password field's value. What they return is screen text: fenced so it
//  can't pose as instructions, and with personal numbers hidden when
//  masking is on, as screenshots are. The pure parts here are unit-tested
//  on fake trees; AccessibilitySnapshotter does the reading.
//

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// What find_control or read_window_text gives the screen agent: text for
/// the model, or why nothing was read.
enum ComputerUseScreenTextReading: Equatable {
    case read(String)
    case notRead(reason: String)
}

enum AccessibilityControlSearch {
    static let maximumSearchTextCharacters = 100
    static let defaultMatchLimit = 20
    static let windowTextCharacterLimit = 8_000

    // MARK: When the window isn't read

    static let browserReason = "in a browser, use read_page: it reads the whole page."
    static let secureEventInputReason = "secure keyboard entry is on (a password field is active), so the window isn't read now."
    static let ownWindowReason = "that's elfhub's own window."
    static let privateApplicationReason = "that app is kept private, so it isn't read."
    static let noWindowReason = "no window in front could be read through Accessibility; use the screenshot."

    /// Why the window in front isn't read, or nil when it may be. Checked
    /// before any Accessibility call.
    static func refusalReason(
        isSecureEventInputOn: Bool,
        isOwnApplication: Bool,
        isPrivacyBlocked: Bool,
        isBrowser: Bool
    ) -> String? {
        if isSecureEventInputOn { return secureEventInputReason }
        if isOwnApplication { return ownWindowReason }
        if isPrivacyBlocked { return privateApplicationReason }
        if isBrowser { return browserReason }
        return nil
    }

    // MARK: find_control

    /// Controls the controls list would name (a known role) whose title, or
    /// value when it isn't a password field's, holds `searchedText` (case
    /// and accents ignored), in reading order, at most `limit`.
    static func matchingControls(
        in elements: [AccessibilitySnapshotElement],
        matching searchedText: String,
        limit: Int = defaultMatchLimit
    ) -> [AccessibilitySnapshotElement] {
        let trimmedSearchedText = searchedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSearchedText.isEmpty else { return [] }
        var matchingElements: [AccessibilitySnapshotElement] = []
        for element in elements where matchingElements.count < limit {
            guard AccessibilitySnapshotFormatter.readableRoleName(
                role: element.role,
                subrole: element.subrole,
                isSecureTextField: element.isSecureTextField
            ) != nil else { continue }
            let searchableTexts = [element.title, element.isSecureTextField ? nil : element.value].compactMap { $0 }
            let matches = searchableTexts.contains { searchableText in
                searchableText.range(of: trimmedSearchedText, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            if matches {
                matchingElements.append(element)
            }
        }
        return matchingElements
    }

    /// find_control's answer: the matching controls with the point to click
    /// on this screenshot, fenced like the controls list. Says so when none
    /// matched, or when the ones that did aren't on this screen.
    static func findControlResultText(
        matching searchedText: String,
        in wholeWindowSnapshot: AccessibilitySnapshot,
        screenCapture: CompanionScreenCapture,
        convention: ModelCoordinateConvention,
        fenceMarker: String = UntrustedContentFence.makeMarker(),
        hidesPersonalNumbers: Bool
    ) -> String {
        let matchingElements = matchingControls(in: wholeWindowSnapshot.elements, matching: searchedText)
        // The searched words are the model's, quoted back cleaned like screen text.
        let quotedSearchedText = AccessibilitySnapshotFormatter.cleanedScreenText(searchedText, hidesPersonalNumbers: hidesPersonalNumbers)
        guard !matchingElements.isEmpty else {
            return "no control in the window in front has “\(quotedSearchedText)” in its name or text."
                + (wholeWindowSnapshot.wasTruncated ? " (the window is very large; not all of it was searched.)" : "")
        }
        let matchingSnapshot = AccessibilitySnapshot(
            applicationName: wholeWindowSnapshot.applicationName,
            windowTitle: wholeWindowSnapshot.windowTitle,
            elements: matchingElements,
            wasTruncated: false,
            windowFrame: wholeWindowSnapshot.windowFrame
        )
        let listedText = AccessibilitySnapshotFormatter.promptText(
            for: matchingSnapshot,
            screenCapture: screenCapture,
            convention: convention,
            fenceMarker: fenceMarker,
            hidesPersonalNumbers: hidesPersonalNumbers,
            introduction: "controls matching “\(quotedSearchedText)” in the window in front"
        )
        guard !listedText.isEmpty else {
            return "\(matchingElements.count) control(s) match “\(quotedSearchedText)”, but none is on this screen now (scrolled out of the window, or in a part not shown): scroll to it, then call find_control again."
        }
        return listedText
    }

    // MARK: read_window_text

    /// The window's text: the focused text area's value when it has one
    /// (never a password field's), else the static texts and headings in
    /// reading order, one per line. Nil when there's no text.
    static func windowText(
        focusedElement: AccessibilitySnapshotElement?,
        elements: [AccessibilitySnapshotElement]
    ) -> String? {
        if let focusedElement, !focusedElement.isSecureTextField,
           focusedElement.role == "AXTextArea",
           let focusedValue = focusedElement.value,
           !focusedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return focusedValue
        }
        var textLines: [String] = []
        var characterCount = 0
        for element in elements where !element.isSecureTextField {
            guard element.role == "AXStaticText" || element.role == "AXHeading" else { continue }
            guard let elementText = (element.value ?? element.title)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !elementText.isEmpty else { continue }
            textLines.append(elementText)
            characterCount += elementText.count + 1
            // Enough to fill the cut; the rest would only be masked and dropped.
            if characterCount > windowTextCharacterLimit * 2 { break }
        }
        return textLines.isEmpty ? nil : textLines.joined(separator: "\n")
    }

    /// read_window_text's answer: the text cut to `characterLimit`, masked
    /// when masking is on, with no invisible formatting characters and no
    /// angle brackets, inside the outside-content fence.
    static func readWindowTextResultText(
        windowText: String,
        applicationName: String?,
        windowTitle: String?,
        characterLimit: Int = windowTextCharacterLimit,
        fenceMarker: String = UntrustedContentFence.makeMarker(),
        hidesPersonalNumbers: Bool,
        /// Where the text came from, said before the fence; nil: the window.
        sourceDescription givenSourceDescription: String? = nil
    ) -> String {
        // Bounded before masking (masking a huge text costs time), cut after
        // it, so a number at the cut is hidden whole.
        let boundedText = String(windowText.prefix(characterLimit * 2))
        var visibleText = String(String.UnicodeScalarView(boundedText.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        if hidesPersonalNumbers {
            for sensitiveRange in SensitiveIdentifierDetector.sensitiveRanges(in: visibleText).reversed() {
                visibleText.replaceSubrange(sensitiveRange, with: AccessibilitySnapshotFormatter.hiddenText)
            }
        }
        visibleText = visibleText
            .replacingOccurrences(of: "<", with: "‹")
            .replacingOccurrences(of: ">", with: "›")
        let wasCut = visibleText.count > characterLimit
        if wasCut {
            visibleText = String(visibleText.prefix(characterLimit)) + "\n(… cut here; scroll and read again for the rest)"
        }
        if let givenSourceDescription {
            return UntrustedContentFence.fenced(visibleText, describedAs: givenSourceDescription, marker: fenceMarker)
        }
        var sourceDescription = "the text of " + AccessibilitySnapshotFormatter.cleanedScreenText(applicationName ?? "the window in front", hidesPersonalNumbers: hidesPersonalNumbers)
        if let windowTitle {
            let cleanedWindowTitle = AccessibilitySnapshotFormatter.cleanedScreenText(windowTitle, hidesPersonalNumbers: hidesPersonalNumbers)
            if !cleanedWindowTitle.isEmpty {
                sourceDescription += " — “\(cleanedWindowTitle)”"
            }
        }
        return UntrustedContentFence.fenced(visibleText, describedAs: sourceDescription, marker: fenceMarker)
    }
}

extension AccessibilitySnapshotter {
    /// The frontmost app when its window may be read by find_control or
    /// read_window_text, or why not.
    static func frontmostApplicationForReading() -> (application: NSRunningApplication?, refusalReason: String?) {
        guard let frontmostApplication = NSWorkspace.shared.frontmostApplication else {
            return (nil, AccessibilityControlSearch.noWindowReason)
        }
        let refusalReason = AccessibilityControlSearch.refusalReason(
            isSecureEventInputOn: IsSecureEventInputEnabled(),
            isOwnApplication: frontmostApplication.processIdentifier == ProcessInfo.processInfo.processIdentifier,
            isPrivacyBlocked: ScreenCapturePrivacyBlocklist.shared.isBlocked(bundleIdentifier: frontmostApplication.bundleIdentifier),
            isBrowser: AccessibilityElementLocator.isBrowser(bundleIdentifier: frontmostApplication.bundleIdentifier)
        )
        return (frontmostApplication, refusalReason)
    }

    /// The whole focused window of the app with `processIdentifier`, every
    /// control walked (5,000 at most, 1 s), off the main thread. Nil when
    /// Accessibility isn't granted or the app has no window.
    static func wholeWindowSnapshot(ofApplicationWithProcessIdentifier processIdentifier: pid_t, applicationName: String?) async -> (snapshot: AccessibilitySnapshot, focusedElement: AccessibilitySnapshotElement?)? {
        await Task.detached(priority: .userInitiated) {
            guard AXIsProcessTrusted() else { return nil }
            let applicationElement = AXUIElementCreateApplication(processIdentifier)
            AXUIElementSetMessagingTimeout(applicationElement, AccessibilityElementLocator.messagingTimeoutInSeconds)
            AccessibilitySnapshotter.enableManualAccessibilityOnce(applicationElement: applicationElement, processIdentifier: processIdentifier)
            guard let windowElement = AccessibilitySnapshotter.focusedWindowElement(of: applicationElement) else { return nil }
            let walker = AccessibilitySnapshotter.accessibilityTreeWalker()
            let walkResult = walker.walkWholeWindow(windowNode: windowElement)
            let windowFrame = walker.readNode(windowElement)?.element?.frameInCoreGraphicsGlobalCoordinates
            var focusedElementReference: CFTypeRef?
            var focusedElement: AccessibilitySnapshotElement?
            if AXUIElementCopyAttributeValue(applicationElement, kAXFocusedUIElementAttribute as CFString, &focusedElementReference) == .success,
               let focusedElementReference, CFGetTypeID(focusedElementReference) == AXUIElementGetTypeID() {
                // Read like every other node: a password field's value never is.
                focusedElement = walker.readNode(focusedElementReference as! AXUIElement)?.element
            }
            let snapshot = AccessibilitySnapshot(
                applicationName: applicationName,
                windowTitle: AccessibilitySnapshotter.windowTitle(of: windowElement),
                elements: walkResult.elements,
                wasTruncated: walkResult.wasTruncated,
                windowFrame: windowFrame
            )
            return (snapshot, focusedElement)
        }.value
    }

    /// find_control: the controls of the app's whole window that match.
    static func findControls(
        matching searchedText: String,
        inApplicationWithProcessIdentifier processIdentifier: pid_t,
        applicationName: String?,
        limit: Int = AccessibilityControlSearch.defaultMatchLimit
    ) async -> AccessibilitySnapshot? {
        guard let wholeWindow = await wholeWindowSnapshot(ofApplicationWithProcessIdentifier: processIdentifier, applicationName: applicationName) else { return nil }
        let wholeWindowSnapshot = wholeWindow.snapshot
        return AccessibilitySnapshot(
            applicationName: wholeWindowSnapshot.applicationName,
            windowTitle: wholeWindowSnapshot.windowTitle,
            elements: AccessibilityControlSearch.matchingControls(in: wholeWindowSnapshot.elements, matching: searchedText, limit: limit),
            wasTruncated: wholeWindowSnapshot.wasTruncated,
            windowFrame: wholeWindowSnapshot.windowFrame
        )
    }

    /// read_window_text: the app's window text, or nil.
    static func windowText(
        ofApplicationWithProcessIdentifier processIdentifier: pid_t,
        applicationName: String?
    ) async -> (text: String, windowTitle: String?)? {
        guard let wholeWindow = await wholeWindowSnapshot(ofApplicationWithProcessIdentifier: processIdentifier, applicationName: applicationName),
              let windowText = AccessibilityControlSearch.windowText(focusedElement: wholeWindow.focusedElement, elements: wholeWindow.snapshot.elements) else { return nil }
        return (windowText, wholeWindow.snapshot.windowTitle)
    }
}
