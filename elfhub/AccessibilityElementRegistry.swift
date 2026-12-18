//
//  AccessibilityElementRegistry.swift
//  elfhub
//
//  The run's own app window, read through Accessibility whether it is in
//  front or not, with an id for each control ("[c12]") that press_control
//  and set_text name. That is the background lane: the screen agent works
//  in its app's window without the pointer or the keyboard while the user
//  works in another app.
//
//  The run's app is the app it works in: the one in front at its first
//  look, moved only by the run's own steps (opening an app, a click that
//  brought one up), never by the user switching apps. elfhub's own windows and apps kept private are never read, the
//  same exclusions as the controls list; a browser gets no ids (its pages
//  are read_page's and click_element's).
//
//  AccessibilityElementRegistry keeps, for one sub-task, the controls of
//  the latest list the model was shown. A control keeps its id from one
//  list to the next while it is the same Accessibility element, so the
//  same step asked again after a fresh screenshot names the same control;
//  an id whose control isn't in the newest list no longer resolves. The
//  pure parts are unit-tested with fake trees and fake elements.
//

import AppKit
import ApplicationServices
import Foundation

/// A control that can be acted on through Accessibility alone: pressed,
/// or its text set, without the pointer or the keyboard. Replaced by fakes
/// in tests, which never touch a real app.
nonisolated protocol AccessibilityActionableElement: AnyObject, Sendable {
    /// Equal for the same element (consistent with `isSameElement`).
    var identityHash: Int { get }
    func isSameElement(as otherElement: AccessibilityActionableElement) -> Bool
    /// AXPress; true when the app said it was done.
    func press() -> Bool
    /// Sets AXValue; true when the app took it.
    func setTextValue(_ text: String) -> Bool
    /// The element as it is now (title, role, password field, app), or nil
    /// when it's gone or can't be read.
    func currentFacts() -> AccessibilityElementFacts?
}

/// The app a run reads and acts in.
nonisolated struct ComputerUseRunApplication: Equatable, Sendable {
    let processIdentifier: pid_t
    let bundleIdentifier: String?
    let name: String?
}

/// One control of the run's app window as it was listed, with the handle
/// to act on it.
nonisolated struct AccessibilityRegisteredElement: Sendable {
    let element: AccessibilitySnapshotElement
    let application: ComputerUseRunApplication
    /// Inside a web area (a page, an Electron app's UI): press_control and
    /// set_text are refused there.
    let isInWebContent: Bool
    let handle: AccessibilityActionableElement
}

/// The run's app window as read for one screenshot: the snapshot and, in
/// the same order as its elements, each control's handle (empty when the
/// list has no ids: a browser, or the window in front read the old way).
nonisolated struct AccessibilityApplicationWindowSnapshot: Sendable {
    let snapshot: AccessibilitySnapshot
    let controls: [AccessibilityRegisteredElement]
    /// Whether the app was in front when it was read: a window behind the
    /// user's can't be clicked at its points.
    let isInFront: Bool
}

@MainActor
final class AccessibilityElementRegistry {
    static let identifierPrefix = "c"

    private var registeredElementsByIdentifier: [String: AccessibilityRegisteredElement] = [:]
    private var identifiersByIdentityHash: [Int: [String]] = [:]
    private var nextIdentifierNumber = 1

    /// Replaces what's registered with this list (the newest snapshot the
    /// model is shown) and returns each control's id, in order: the id it
    /// had in the list before when it's the same element, else a new one
    /// never used in this sub-task. Ids of controls not in this list stop
    /// resolving.
    func register(_ elements: [AccessibilityRegisteredElement]) -> [String] {
        let previousElementsByIdentifier = registeredElementsByIdentifier
        let previousIdentifiersByIdentityHash = identifiersByIdentityHash
        registeredElementsByIdentifier = [:]
        identifiersByIdentityHash = [:]
        var identifiers: [String] = []
        for element in elements {
            let identityHash = element.handle.identityHash
            let reusedIdentifier = previousIdentifiersByIdentityHash[identityHash]?.first { candidateIdentifier in
                guard registeredElementsByIdentifier[candidateIdentifier] == nil,
                      let previousElement = previousElementsByIdentifier[candidateIdentifier] else { return false }
                return previousElement.handle.isSameElement(as: element.handle)
            }
            let identifier = reusedIdentifier ?? makeNewIdentifier()
            registeredElementsByIdentifier[identifier] = element
            identifiersByIdentityHash[identityHash, default: []].append(identifier)
            identifiers.append(identifier)
        }
        return identifiers
    }

    /// The control an id names in the newest list ("c12", also written
    /// "[c12]" or "C12"), or nil.
    func element(for identifier: String) -> AccessibilityRegisteredElement? {
        registeredElementsByIdentifier[Self.normalizedIdentifier(identifier)]
    }

    /// Nothing resolves until the next list with ids.
    func clear() {
        registeredElementsByIdentifier = [:]
        identifiersByIdentityHash = [:]
    }

    nonisolated static func normalizedIdentifier(_ identifier: String) -> String {
        identifier
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()
    }

    private func makeNewIdentifier() -> String {
        defer { nextIdentifierNumber += 1 }
        return Self.identifierPrefix + String(nextIdentifierNumber)
    }
}

// MARK: - Which window the run reads

enum AccessibilityRunApplicationWindow {
    /// Why this app's window is never read for the run, or nil when it may
    /// be: elfhub's own, or an app kept private.
    nonisolated static func refusalReason(
        for application: ComputerUseRunApplication,
        ownProcessIdentifier: pid_t,
        isPrivacyBlocked: Bool
    ) -> String? {
        if application.processIdentifier == ownProcessIdentifier { return AccessibilityControlSearch.ownWindowReason }
        if isPrivacyBlocked { return AccessibilityControlSearch.privateApplicationReason }
        return nil
    }

    /// The app the run works in after this look. It is fixed once chosen
    /// (the app in front at the run's first look) and moves only when one of
    /// the run's own steps brought another app up (open_application, a click
    /// or key that activated one); the user switching apps or typing never
    /// moves it. An app that may not be read (elfhub, an app kept private)
    /// never becomes the run's app.
    nonisolated static func runApplication(
        current currentRunApplication: ComputerUseRunApplication?,
        frontmost frontmostApplication: ComputerUseRunApplication?,
        broughtUpByRunsOwnStep applicationBroughtUpByRunsOwnStep: ComputerUseRunApplication?,
        mayRead: (ComputerUseRunApplication) -> Bool
    ) -> ComputerUseRunApplication? {
        if let applicationBroughtUpByRunsOwnStep, mayRead(applicationBroughtUpByRunsOwnStep) {
            return applicationBroughtUpByRunsOwnStep
        }
        if currentRunApplication == nil, let frontmostApplication, mayRead(frontmostApplication) {
            return frontmostApplication
        }
        return currentRunApplication
    }

    /// Whether a step of the run's own may have brought another app to the
    /// front: opening an app or a site, a click, a press, a key or a menu
    /// command. Typing, filling a field, scrolling and the clipboard don't.
    nonisolated static func mayBringAnotherApplicationUp(_ action: CompanionScreenAction) -> Bool {
        switch action {
        case .openApplication, .openWebsite, .click, .doubleClick, .rightClick, .tripleClick, .drag, .key,
             .chooseMenuItem, .pressElement:
            return true
        case .type, .scroll, .moveMouse, .writeClipboard, .setElementText, .fillBrowserField, .scrollBrowserElementIntoView:
            return false
        case let .withModifierKeys(_, innerAction):
            return mayBringAnotherApplicationUp(innerAction)
        }
    }

    /// The window's controls read the controls list's way, each kept with a
    /// handle (`makeHandle`) so it can be acted on by id.
    nonisolated static func windowSnapshot<Node>(
        of windowNode: Node,
        walker: AccessibilityTreeWalker<Node>,
        application: ComputerUseRunApplication,
        windowTitle: String?,
        windowFrame: CGRect?,
        isInFront: Bool,
        makeHandle: (Node) -> AccessibilityActionableElement
    ) -> AccessibilityApplicationWindowSnapshot {
        let walk = walker.walkWindowKeepingNodes(windowNode: windowNode)
        let snapshot = AccessibilitySnapshot(
            applicationName: application.name,
            windowTitle: windowTitle,
            elements: walk.controls.map(\.element),
            wasTruncated: walk.wasTruncated,
            windowFrame: windowFrame
        )
        let controls = walk.controls.map { walkedControl in
            AccessibilityRegisteredElement(
                element: walkedControl.element,
                application: application,
                isInWebContent: walkedControl.isInsideWebArea,
                handle: makeHandle(walkedControl.node)
            )
        }
        return AccessibilityApplicationWindowSnapshot(snapshot: snapshot, controls: controls, isInFront: isInFront)
    }

    /// What the controls list is called when its app isn't in front.
    static let notInFrontIntroduction = "the window of the app you work in (not in front: the user is in another app, so its points may land on their window — use the [id]s) and its controls"
}

extension AccessibilitySnapshotter {
    /// The focused (else main) window of `application`, in front or not,
    /// with a handle for each control; nil when Accessibility isn't
    /// granted, the app is elfhub or one kept private, or it has no window.
    /// Read off the main thread, within the controls list's limits.
    static func snapshot(ofApplication application: ComputerUseRunApplication, isInFront: Bool) async -> AccessibilityApplicationWindowSnapshot? {
        guard AccessibilityRunApplicationWindow.refusalReason(
            for: application,
            ownProcessIdentifier: ProcessInfo.processInfo.processIdentifier,
            isPrivacyBlocked: ScreenCapturePrivacyBlocklist.shared.isBlocked(bundleIdentifier: application.bundleIdentifier)
        ) == nil else { return nil }
        return await Task.detached(priority: .userInitiated) {
            guard AXIsProcessTrusted() else { return nil }
            let applicationElement = AXUIElementCreateApplication(application.processIdentifier)
            AXUIElementSetMessagingTimeout(applicationElement, AccessibilityElementLocator.messagingTimeoutInSeconds)
            AccessibilitySnapshotter.enableManualAccessibilityOnce(applicationElement: applicationElement, processIdentifier: application.processIdentifier)
            guard let windowElement = AccessibilitySnapshotter.focusedWindowElement(of: applicationElement) else { return nil }
            let walker = AccessibilitySnapshotter.accessibilityTreeWalker()
            return AccessibilityRunApplicationWindow.windowSnapshot(
                of: windowElement,
                walker: walker,
                application: application,
                windowTitle: AccessibilitySnapshotter.windowTitle(of: windowElement),
                windowFrame: walker.readNode(windowElement)?.element?.frameInCoreGraphicsGlobalCoordinates,
                isInFront: isInFront,
                makeHandle: { AccessibilityLiveActionableElement(element: $0) }
            )
        }.value
    }

    /// The app in front as the run sees it, or nil.
    static func frontmostRunApplication() -> ComputerUseRunApplication? {
        NSWorkspace.shared.frontmostApplication.map(runApplication(for:))
    }

    /// A running app with this bundle id (the one open_application opened), or nil.
    static func runningRunApplication(bundleIdentifier: String) -> ComputerUseRunApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first.map(runApplication(for:))
    }

    private static func runApplication(for runningApplication: NSRunningApplication) -> ComputerUseRunApplication {
        ComputerUseRunApplication(
            processIdentifier: runningApplication.processIdentifier,
            bundleIdentifier: runningApplication.bundleIdentifier,
            name: runningApplication.localizedName
        )
    }
}

/// A real app's control, acted on through Accessibility.
nonisolated final class AccessibilityLiveActionableElement: AccessibilityActionableElement, @unchecked Sendable {
    // Accessibility elements are thread-safe handles.
    let element: AXUIElement

    init(element: AXUIElement) {
        self.element = element
    }

    var identityHash: Int { Int(bitPattern: UInt(CFHash(element))) }

    func isSameElement(as otherElement: AccessibilityActionableElement) -> Bool {
        guard let otherLiveElement = otherElement as? AccessibilityLiveActionableElement else { return false }
        return CFEqual(element, otherLiveElement.element)
    }

    func press() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        AXUIElementSetMessagingTimeout(element, AccessibilityElementLocator.messagingTimeoutInSeconds)
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    func setTextValue(_ text: String) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        AXUIElementSetMessagingTimeout(element, AccessibilityElementLocator.messagingTimeoutInSeconds)
        return AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFString) == .success
    }

    func currentFacts() -> AccessibilityElementFacts? {
        AccessibilityElementLocator.elementFactsSynchronously(of: element)
    }
}
