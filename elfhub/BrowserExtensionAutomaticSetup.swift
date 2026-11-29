//
//  BrowserExtensionAutomaticSetup.swift
//  elfhub
//
//  "Set up for me" in the browser extension's Install list: elfhub loads its
//  own extension into a Chromium browser by driving the browser's extensions
//  page the way a person would, with the Accessibility permission computer
//  use already holds. Chrome lets no app add an extension silently, so these
//  are the user's own four steps, done for them:
//    1. open the browser on its extensions page;
//    2. turn Developer mode on (only when it's off);
//    3. press Load unpacked;
//    4. in the folder picker, Go to Folder (⌘⇧G) with the extension folder's
//       path, Return, then the picker's default button (Select).
//  Then it waits for the extension to connect to elfhub's bridge.
//
//  A fixed script written by elfhub, started only by the user's press — no
//  model, no turn, so not ScreenActionCoordinator's per-turn consent gate (see
//  architecture-decisions.md, "Extension setup"). It only ever touches that
//  browser's extensions page and the folder picker Load unpacked opens:
//    - before every press or keystroke the browser must still be in front,
//      on its extensions page, with the screen unlocked and no Stop pressed;
//    - page elements are found by their DOM id (AXDOMIdentifier: devMode,
//      loadUnpacked), which no language changes, then by the English title;
//      the picker's button by role (its AXDefaultButton), never by name;
//    - presses are AXPress (the pointer never moves); the only keys are
//      ⌘⇧G, ⌘A, the path and Return, posted while the browser is in front;
//    - every wait has a limit and the whole run 30 seconds.
//  Anything unexpected ends the run with a plain reason, and the list shows
//  the manual steps (the path is already copied). One entry goes to the
//  action log. The runner talks to the page only through
//  ExtensionsPageControlling, so tests drive it with a fake.
//

import AppKit
import ApplicationServices
import Foundation

// MARK: - The seam

/// Whether the Developer mode toggle is on, as the page shows it.
nonisolated enum ExtensionsPageToggleState: Equatable, Sendable {
    case on
    case off
    case notFound
}

/// Everything the run does to the browser. Each call finds its element
/// afresh (no element is kept between steps, so none can go stale).
@MainActor
protocol ExtensionsPageControlling: AnyObject {
    func openExtensionsPage(in knownBrowser: ChromiumBrowserList.KnownBrowser) async -> Bool
    func frontmostApplicationBundleIdentifier() -> String?
    /// The address of the page in the browser's focused window, or nil.
    func pageAddress(inBrowser bundleIdentifier: String) -> String?
    func isScreenUnavailable() -> Bool

    func developerModeToggleState(inBrowser bundleIdentifier: String) -> ExtensionsPageToggleState
    func pressDeveloperModeToggle(inBrowser bundleIdentifier: String) -> Bool
    func isLoadUnpackedButtonShown(inBrowser bundleIdentifier: String) -> Bool
    func pressLoadUnpackedButton(inBrowser bundleIdentifier: String) -> Bool

    func isFolderPickerOpen(inBrowser bundleIdentifier: String) -> Bool
    /// The Go to Folder field is focused, inside the picker.
    func isGoToFolderFieldShown(inBrowser bundleIdentifier: String) -> Bool
    /// Sets the field's text and reads it back; false when it didn't take.
    func setGoToFolderFieldText(_ folderPath: String, inBrowser bundleIdentifier: String) -> Bool
    func pressFolderPickerDefaultButton(inBrowser bundleIdentifier: String) -> Bool

    func postKeyCombo(_ comboString: String) async -> Bool
    func typeText(_ text: String) async -> Bool

    func isExtensionConnected(fromBrowser bundleIdentifier: String) -> Bool
}

// MARK: - The run

@MainActor
final class BrowserExtensionAutomaticSetup {

    /// What the list says while the run is on it.
    enum Step: Equatable {
        case openingExtensionsPage
        case turningOnDeveloperMode
        case openingFolderPicker
        case enteringFolderPath
        case confirmingFolder
        case waitingForConnection

        var progressText: String {
            switch self {
            case .openingExtensionsPage: return "Opening the extensions page…"
            case .turningOnDeveloperMode: return "Turning on Developer mode…"
            case .openingFolderPicker: return "Opening Load unpacked…"
            case .enteringFolderPath: return "Choosing elfhub's extension folder…"
            case .confirmingFolder: return "Selecting the folder…"
            case .waitingForConnection: return "Waiting for the extension to connect…"
            }
        }
    }

    enum Outcome: Equatable {
        case connected
        /// The user pressed Stop.
        case stopped
        /// Something didn't go as expected; the reason is shown above the
        /// manual steps.
        case fellBack(reason: String)
    }

    /// How long each wait may take, in seconds, and how often it checks.
    struct Limits: Equatable {
        var checkIntervalInSeconds: Double = 0.1
        /// A browser that wasn't running needs a moment to start.
        var pageToOpen: Double = 10
        var pageElementToAppear: Double = 3
        var developerModeToTurnOn: Double = 3
        var folderPickerToOpen: Double = 5
        var goToFolderField: Double = 3
        var folderPickerToClose: Double = 3
        var extensionToConnect: Double = 15
        /// The whole run, every wait included.
        var wholeRun: Double = 30
    }

    /// Why a check between steps stopped the run.
    private enum Interruption: Error {
        case stopRequested
        case fellBack(String)
    }

    private let controller: ExtensionsPageControlling
    private let limits: Limits
    /// Waits one check interval (Task.sleep in the app, nothing in tests).
    private let pauseForOneCheck: (Double) async -> Void
    private let recordAuditEntry: @MainActor (ComputerUseAuditEntry) -> Void

    private var isStopRequested = false
    /// Seconds spent waiting so far, against `limits.wholeRun`.
    private var secondsWaited: Double = 0

    init(
        controller: ExtensionsPageControlling,
        limits: Limits = Limits(),
        pauseForOneCheck: @escaping (Double) async -> Void = { seconds in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        },
        recordAuditEntry: @escaping @MainActor (ComputerUseAuditEntry) -> Void = { ComputerUseAuditLog.shared.record($0) }
    ) {
        self.controller = controller
        self.limits = limits
        self.pauseForOneCheck = pauseForOneCheck
        self.recordAuditEntry = recordAuditEntry
    }

    /// Stops before the next press, keystroke or check.
    func stop() {
        isStopRequested = true
    }

    /// Runs the steps for one browser. The extension's files must already be
    /// written (`BrowserExtensionSetup.setUp(chosenBrowser:)`).
    func run(
        for knownBrowser: ChromiumBrowserList.KnownBrowser,
        extensionFolderPath: String,
        onStep: (Step) -> Void
    ) async -> Outcome {
        let outcome: Outcome
        do {
            try await performSteps(for: knownBrowser, extensionFolderPath: extensionFolderPath, onStep: onStep)
            outcome = .connected
        } catch Interruption.stopRequested {
            outcome = .stopped
        } catch Interruption.fellBack(let reason) {
            outcome = .fellBack(reason: reason)
        } catch {
            outcome = .fellBack(reason: "Setup stopped unexpectedly.")
        }
        recordAuditEntry(Self.auditEntry(for: knownBrowser, outcome: outcome))
        return outcome
    }

    private func performSteps(
        for knownBrowser: ChromiumBrowserList.KnownBrowser,
        extensionFolderPath: String,
        onStep: (Step) -> Void
    ) async throws {
        let bundleIdentifier = knownBrowser.bundleIdentifier
        let browserName = knownBrowser.applicationName

        // 1. The extensions page, in front.
        onStep(.openingExtensionsPage)
        try throwIfStopRequested()
        guard await controller.openExtensionsPage(in: knownBrowser) else {
            throw Interruption.fellBack("Couldn't open \(browserName).")
        }
        try await waitUntil(limitInSeconds: limits.pageToOpen, otherwise: "\(browserName) didn't show its extensions page.") {
            self.controller.frontmostApplicationBundleIdentifier() == bundleIdentifier
                && Self.isExtensionsPageAddress(self.controller.pageAddress(inBrowser: bundleIdentifier), for: knownBrowser)
        }

        // 2. Developer mode, only when it's off. The page may still be
        // building its Accessibility tree, so the toggle gets a moment.
        onStep(.turningOnDeveloperMode)
        try await waitUntil(limitInSeconds: limits.pageElementToAppear, otherwise: "Couldn't find Developer mode on the page.") {
            self.controller.developerModeToggleState(inBrowser: bundleIdentifier) != .notFound
        }
        if controller.developerModeToggleState(inBrowser: bundleIdentifier) == .off {
            try checkStillOnExtensionsPage(knownBrowser)
            guard controller.pressDeveloperModeToggle(inBrowser: bundleIdentifier) else {
                throw Interruption.fellBack("Couldn't turn on Developer mode.")
            }
            try await waitUntil(limitInSeconds: limits.developerModeToTurnOn, otherwise: "Couldn't turn on Developer mode.") {
                self.controller.developerModeToggleState(inBrowser: bundleIdentifier) == .on
            }
        }

        // 3. Load unpacked, which opens the folder picker.
        onStep(.openingFolderPicker)
        try await waitUntil(limitInSeconds: limits.pageElementToAppear, otherwise: "Couldn't find Load unpacked on the page.") {
            self.controller.isLoadUnpackedButtonShown(inBrowser: bundleIdentifier)
        }
        try checkStillOnExtensionsPage(knownBrowser)
        guard controller.pressLoadUnpackedButton(inBrowser: bundleIdentifier) else {
            throw Interruption.fellBack("Couldn't press Load unpacked.")
        }
        try await waitUntil(limitInSeconds: limits.folderPickerToOpen, otherwise: "The folder picker didn't open.") {
            self.controller.isFolderPickerOpen(inBrowser: bundleIdentifier)
        }

        // 4. Go to Folder with the path, then the picker's default button.
        onStep(.enteringFolderPath)
        try checkStillInFolderPicker(knownBrowser)
        guard await controller.postKeyCombo("cmd+shift+g") else {
            throw Interruption.fellBack("Couldn't open Go to Folder.")
        }
        try await waitUntil(limitInSeconds: limits.goToFolderField, otherwise: "Couldn't open Go to Folder.") {
            self.controller.isGoToFolderFieldShown(inBrowser: bundleIdentifier)
        }
        try checkStillInFolderPicker(knownBrowser)
        if !controller.setGoToFolderFieldText(extensionFolderPath, inBrowser: bundleIdentifier) {
            // Setting the value was refused: select what's there and type it.
            try checkStillInFolderPicker(knownBrowser)
            guard controller.isGoToFolderFieldShown(inBrowser: bundleIdentifier),
                  await controller.postKeyCombo("cmd+a"),
                  await controller.typeText(extensionFolderPath) else {
                throw Interruption.fellBack("Couldn't enter the folder's path.")
            }
        }
        try checkStillInFolderPicker(knownBrowser)
        guard await controller.postKeyCombo("return") else {
            throw Interruption.fellBack("Couldn't enter the folder's path.")
        }
        try await waitUntil(limitInSeconds: limits.goToFolderField, otherwise: "The folder picker didn't go to the folder.") {
            !self.controller.isGoToFolderFieldShown(inBrowser: bundleIdentifier)
        }

        onStep(.confirmingFolder)
        try checkStillInFolderPicker(knownBrowser)
        guard controller.pressFolderPickerDefaultButton(inBrowser: bundleIdentifier) else {
            throw Interruption.fellBack("Couldn't select the folder.")
        }
        try await waitUntil(limitInSeconds: limits.folderPickerToClose, otherwise: "The folder picker didn't close.") {
            !self.controller.isFolderPickerOpen(inBrowser: bundleIdentifier)
        }

        // 5. The extension starts and says hello to the bridge.
        onStep(.waitingForConnection)
        try await waitUntil(limitInSeconds: limits.extensionToConnect, otherwise: "\(browserName) didn't load the extension.") {
            self.controller.isExtensionConnected(fromBrowser: bundleIdentifier)
        }
    }

    // MARK: Checks

    private func throwIfStopRequested() throws {
        if isStopRequested {
            throw Interruption.stopRequested
        }
    }

    /// Before a press on the page: not stopped, screen usable, the browser in
    /// front and still on its extensions page.
    private func checkStillOnExtensionsPage(_ knownBrowser: ChromiumBrowserList.KnownBrowser) throws {
        try checkBrowserStillInFront(knownBrowser)
        guard Self.isExtensionsPageAddress(controller.pageAddress(inBrowser: knownBrowser.bundleIdentifier), for: knownBrowser) else {
            throw Interruption.fellBack("Stopped: \(knownBrowser.applicationName) left its extensions page.")
        }
    }

    /// Before a key or press in the picker: the same, and the picker is open
    /// (its window sits over the extensions page, which is still checked).
    private func checkStillInFolderPicker(_ knownBrowser: ChromiumBrowserList.KnownBrowser) throws {
        try checkStillOnExtensionsPage(knownBrowser)
        guard controller.isFolderPickerOpen(inBrowser: knownBrowser.bundleIdentifier) else {
            throw Interruption.fellBack("Stopped: the folder picker closed.")
        }
    }

    private func checkBrowserStillInFront(_ knownBrowser: ChromiumBrowserList.KnownBrowser) throws {
        try throwIfStopRequested()
        if controller.isScreenUnavailable() {
            throw Interruption.fellBack("Stopped: the screen is locked.")
        }
        guard controller.frontmostApplicationBundleIdentifier() == knownBrowser.bundleIdentifier else {
            throw Interruption.fellBack("Stopped: \(knownBrowser.applicationName) was no longer in front.")
        }
    }

    /// Checks `condition` every interval until it holds; a stop, the
    /// whole-run cap or this wait's own limit ends it.
    private func waitUntil(limitInSeconds: Double, otherwise failureReason: String, condition: () -> Bool) async throws {
        var secondsWaitedHere: Double = 0
        while true {
            try throwIfStopRequested()
            if condition() { return }
            guard secondsWaitedHere < limitInSeconds else {
                throw Interruption.fellBack(failureReason)
            }
            guard secondsWaited < limits.wholeRun else {
                throw Interruption.fellBack("Setup took too long.")
            }
            await pauseForOneCheck(limits.checkIntervalInSeconds)
            secondsWaitedHere += limits.checkIntervalInSeconds
            secondsWaited += limits.checkIntervalInSeconds
        }
    }

    // MARK: Pure helpers

    /// The page is the browser's extensions page. Brave, Edge and Vivaldi
    /// show their own scheme but the page's document is often still
    /// chrome://extensions, so either counts; a subpage (…/?id=…) too.
    nonisolated static func isExtensionsPageAddress(_ pageAddress: String?, for knownBrowser: ChromiumBrowserList.KnownBrowser) -> Bool {
        guard let pageAddress = pageAddress?.lowercased() else { return false }
        let acceptedPrefixes = [knownBrowser.extensionsPageAddress.lowercased(), "chrome://extensions"]
        return acceptedPrefixes.contains { acceptedPrefix in
            pageAddress == acceptedPrefix
                || pageAddress.hasPrefix(acceptedPrefix + "/")
                || pageAddress.hasPrefix(acceptedPrefix + "?")
        }
    }

    static func auditEntry(
        for knownBrowser: ChromiumBrowserList.KnownBrowser,
        outcome: Outcome,
        date: Date = Date()
    ) -> ComputerUseAuditEntry {
        let auditOutcome: ComputerUseAuditOutcome
        switch outcome {
        case .connected: auditOutcome = .performed
        case .stopped: auditOutcome = .stoppedByUser
        case .fellBack: auditOutcome = .notPerformed
        }
        return ComputerUseAuditEntry(
            date: date,
            actionKind: "extensionSetup",
            actionSummary: "set up the browser extension in \(knownBrowser.applicationName)",
            targetRole: nil,
            targetTitle: nil,
            targetApplicationBundleIdentifier: knownBrowser.bundleIdentifier,
            webPageHost: nil,
            frontmostApplicationBundleIdentifier: knownBrowser.bundleIdentifier,
            consentDecision: "the user pressed Set up for me",
            approvalProvenance: nil,
            outcome: auditOutcome
        )
    }
}

// MARK: - Finding page elements (pure)

/// Picks an element out of an Accessibility tree, breadth first, within a
/// node budget. Generic over the node so tests use plain values.
nonisolated enum ExtensionsPageElementMatching {

    /// The facts one node is matched on.
    struct NodeFacts: Equatable {
        var role: String?
        var domIdentifier: String?
        /// AXTitle, or AXDescription (where Chromium puts aria-label).
        var title: String?
    }

    /// An element of Chromium's extensions page: its DOM id, which no
    /// language changes, and the English title with the roles it may have,
    /// tried only when no element has the id.
    struct WantedElement: Equatable {
        let domIdentifier: String
        let englishTitle: String
        let rolesForTitleMatch: Set<String>
    }

    static let developerModeToggle = WantedElement(
        domIdentifier: "devMode",
        englishTitle: "Developer mode",
        rolesForTitleMatch: ["AXCheckBox", "AXSwitch", "AXToggle", "AXButton"]
    )

    static let loadUnpackedButton = WantedElement(
        domIdentifier: "loadUnpacked",
        englishTitle: "Load unpacked",
        rolesForTitleMatch: ["AXButton"]
    )

    static let maximumDepth = 40
    static let maximumNodeCount = 3_000

    /// The first node (breadth first) whose DOM id is the wanted one; failing
    /// that, the first with the English title and a fitting role.
    static func find<Node>(
        _ wantedElement: WantedElement,
        under rootNode: Node,
        children: (Node) -> [Node],
        facts: (Node) -> NodeFacts
    ) -> Node? {
        var firstTitleMatch: Node?
        let identifierMatch = firstNode(under: rootNode, children: children) { node in
            let nodeFacts = facts(node)
            if nodeFacts.domIdentifier == wantedElement.domIdentifier {
                return true
            }
            if firstTitleMatch == nil,
               let nodeRole = nodeFacts.role, wantedElement.rolesForTitleMatch.contains(nodeRole),
               nodeFacts.title?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(wantedElement.englishTitle) == .orderedSame {
                firstTitleMatch = node
            }
            return false
        }
        return identifierMatch ?? firstTitleMatch
    }

    /// The first node, breadth first and the root included, that `matches`,
    /// looking no deeper than `maximumDepth` and at no more than
    /// `maximumNodeCount` nodes.
    static func firstNode<Node>(
        under rootNode: Node,
        children: (Node) -> [Node],
        matches: (Node) -> Bool
    ) -> Node? {
        var nodesToVisit: [(node: Node, depth: Int)] = [(rootNode, 0)]
        var visitIndex = 0
        while visitIndex < nodesToVisit.count && visitIndex < maximumNodeCount {
            let (node, depth) = nodesToVisit[visitIndex]
            visitIndex += 1
            if matches(node) { return node }
            guard depth < maximumDepth else { continue }
            for childNode in children(node) {
                nodesToVisit.append((childNode, depth + 1))
            }
        }
        return nil
    }
}

// MARK: - The real controller

/// Drives the browser through Accessibility and posted keys. Only created by
/// the list's "Set up for me" press in the app.
@MainActor
final class AccessibilityExtensionsPageController: ExtensionsPageControlling {
    private let browserExtensionBridge: BrowserExtensionBridge
    private let wakeGuard: ComputerUseWakeGuarding
    /// A little longer than the locator's: the extensions page's tree is
    /// built on demand the first time.
    private static let messagingTimeoutInSeconds: Float = 0.5

    init(
        browserExtensionBridge: BrowserExtensionBridge = .shared,
        wakeGuard: ComputerUseWakeGuarding = ComputerUseWakeGuards.forThisProcess()
    ) {
        self.browserExtensionBridge = browserExtensionBridge
        self.wakeGuard = wakeGuard
    }

    // MARK: The browser

    func openExtensionsPage(in knownBrowser: ChromiumBrowserList.KnownBrowser) async -> Bool {
        guard let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: knownBrowser.bundleIdentifier),
              let extensionsPageURL = URL(string: knownBrowser.extensionsPageAddress) else { return false }
        let openConfiguration = NSWorkspace.OpenConfiguration()
        openConfiguration.activates = true
        do {
            _ = try await NSWorkspace.shared.open([extensionsPageURL], withApplicationAt: applicationURL, configuration: openConfiguration)
            return true
        } catch {
            return false
        }
    }

    func frontmostApplicationBundleIdentifier() -> String? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    func isScreenUnavailable() -> Bool {
        wakeGuard.currentSessionUnavailability() != nil
    }

    func isExtensionConnected(fromBrowser bundleIdentifier: String) -> Bool {
        browserExtensionBridge.connections.contains { $0.browserBundleIdentifier == bundleIdentifier }
    }

    // MARK: The page

    func pageAddress(inBrowser bundleIdentifier: String) -> String? {
        guard let webArea = pageWebArea(inBrowser: bundleIdentifier) else { return nil }
        if let pageURL = attribute("AXURL", of: webArea) as? URL {
            return pageURL.absoluteString
        }
        return attribute("AXURL", of: webArea) as? String
    }

    func developerModeToggleState(inBrowser bundleIdentifier: String) -> ExtensionsPageToggleState {
        guard let toggleElement = pageElement(ExtensionsPageElementMatching.developerModeToggle, inBrowser: bundleIdentifier) else {
            return .notFound
        }
        guard let toggleValue = attribute(kAXValueAttribute, of: toggleElement) as? NSNumber else { return .notFound }
        return toggleValue.intValue == 0 ? .off : .on
    }

    func pressDeveloperModeToggle(inBrowser bundleIdentifier: String) -> Bool {
        guard let toggleElement = pageElement(ExtensionsPageElementMatching.developerModeToggle, inBrowser: bundleIdentifier) else {
            return false
        }
        return AXUIElementPerformAction(toggleElement, kAXPressAction as CFString) == .success
    }

    func isLoadUnpackedButtonShown(inBrowser bundleIdentifier: String) -> Bool {
        guard let loadUnpackedButton = pageElement(ExtensionsPageElementMatching.loadUnpackedButton, inBrowser: bundleIdentifier) else {
            return false
        }
        // The developer toolbar can be in the tree while folded away.
        return (frame(of: loadUnpackedButton)?.height ?? 0) > 1
    }

    func pressLoadUnpackedButton(inBrowser bundleIdentifier: String) -> Bool {
        guard let loadUnpackedButton = pageElement(ExtensionsPageElementMatching.loadUnpackedButton, inBrowser: bundleIdentifier) else {
            return false
        }
        return AXUIElementPerformAction(loadUnpackedButton, kAXPressAction as CFString) == .success
    }

    // MARK: The folder picker

    func isFolderPickerOpen(inBrowser bundleIdentifier: String) -> Bool {
        folderPicker(inBrowser: bundleIdentifier) != nil
    }

    func isGoToFolderFieldShown(inBrowser bundleIdentifier: String) -> Bool {
        goToFolderField(inBrowser: bundleIdentifier) != nil
    }

    func setGoToFolderFieldText(_ folderPath: String, inBrowser bundleIdentifier: String) -> Bool {
        guard let goToFolderField = goToFolderField(inBrowser: bundleIdentifier) else { return false }
        guard AXUIElementSetAttributeValue(goToFolderField, kAXValueAttribute as CFString, folderPath as CFString) == .success else {
            return false
        }
        return attribute(kAXValueAttribute, of: goToFolderField) as? String == folderPath
    }

    func pressFolderPickerDefaultButton(inBrowser bundleIdentifier: String) -> Bool {
        guard let folderPicker = folderPicker(inBrowser: bundleIdentifier),
              let defaultButtonValue = attribute(kAXDefaultButtonAttribute, of: folderPicker),
              CFGetTypeID(defaultButtonValue) == AXUIElementGetTypeID() else { return false }
        let defaultButton = defaultButtonValue as! AXUIElement
        return AXUIElementPerformAction(defaultButton, kAXPressAction as CFString) == .success
    }

    // MARK: Keys

    func postKeyCombo(_ comboString: String) async -> Bool {
        await ScreenActionSynthesizer.performKeyCombo(comboString: comboString)
    }

    func typeText(_ text: String) async -> Bool {
        await ScreenActionSynthesizer.typeText(text)
    }

    // MARK: Accessibility helpers

    private func applicationElement(forBrowser bundleIdentifier: String) -> AXUIElement? {
        guard AXIsProcessTrusted(),
              let runningBrowser = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first else { return nil }
        let applicationElement = AXUIElementCreateApplication(runningBrowser.processIdentifier)
        AXUIElementSetMessagingTimeout(applicationElement, Self.messagingTimeoutInSeconds)
        // Chromium builds its web content's tree only when asked.
        AccessibilitySnapshotter.enableManualAccessibilityOnce(
            applicationElement: applicationElement,
            processIdentifier: runningBrowser.processIdentifier
        )
        return applicationElement
    }

    private func attribute(_ attributeName: String, of element: AXUIElement) -> CFTypeRef? {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else { return nil }
        return attributeValue
    }

    private func elementAttribute(_ attributeName: String, of element: AXUIElement) -> AXUIElement? {
        guard let attributeValue = attribute(attributeName, of: element),
              CFGetTypeID(attributeValue) == AXUIElementGetTypeID() else { return nil }
        return (attributeValue as! AXUIElement)
    }

    private func children(of element: AXUIElement) -> [AXUIElement] {
        (attribute(kAXChildrenAttribute, of: element) as? [AXUIElement]) ?? []
    }

    private func frame(of element: AXUIElement) -> CGRect? {
        guard let positionValue = attribute(kAXPositionAttribute, of: element),
              let sizeValue = attribute(kAXSizeAttribute, of: element) else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: position, size: size)
    }

    private func nodeFacts(of element: AXUIElement) -> ExtensionsPageElementMatching.NodeFacts {
        let titleText = (attribute(kAXTitleAttribute, of: element) as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (attribute(kAXDescriptionAttribute, of: element) as? String)
        return ExtensionsPageElementMatching.NodeFacts(
            role: attribute(kAXRoleAttribute, of: element) as? String,
            domIdentifier: attribute("AXDOMIdentifier", of: element) as? String,
            title: titleText
        )
    }

    /// The web area of the browser's focused window: the extensions page.
    private func pageWebArea(inBrowser bundleIdentifier: String) -> AXUIElement? {
        guard let applicationElement = applicationElement(forBrowser: bundleIdentifier),
              let focusedWindow = elementAttribute(kAXFocusedWindowAttribute, of: applicationElement) else { return nil }
        // With the picker open as its own dialog window, the page is in the
        // main window.
        let pageWindow = elementAttribute(kAXMainWindowAttribute, of: applicationElement) ?? focusedWindow
        return ExtensionsPageElementMatching.firstNode(under: pageWindow, children: children(of:)) { element in
            attribute(kAXRoleAttribute, of: element) as? String == "AXWebArea"
        }
    }

    /// A page element, searched for only inside the extensions page's web
    /// area — never in the browser's toolbar or another app.
    private func pageElement(
        _ wantedElement: ExtensionsPageElementMatching.WantedElement,
        inBrowser bundleIdentifier: String
    ) -> AXUIElement? {
        guard let webArea = pageWebArea(inBrowser: bundleIdentifier) else { return nil }
        return ExtensionsPageElementMatching.find(wantedElement, under: webArea, children: children(of:), facts: nodeFacts(of:))
    }

    /// The open panel Load unpacked showed: a sheet on the browser window, or
    /// a dialog window of the browser's, with a default button.
    private func folderPicker(inBrowser bundleIdentifier: String) -> AXUIElement? {
        guard let applicationElement = applicationElement(forBrowser: bundleIdentifier) else { return nil }
        let browserWindows = (attribute(kAXWindowsAttribute, of: applicationElement) as? [AXUIElement]) ?? []
        for browserWindow in browserWindows {
            if attribute(kAXSubroleAttribute, of: browserWindow) as? String == "AXDialog",
               elementAttribute(kAXDefaultButtonAttribute, of: browserWindow) != nil {
                return browserWindow
            }
            for windowChild in children(of: browserWindow)
            where attribute(kAXRoleAttribute, of: windowChild) as? String == "AXSheet" {
                return windowChild
            }
        }
        return nil
    }

    /// The focused text field, when it sits inside the folder picker (the
    /// Go to Folder sheet over the open panel) — never the address bar.
    private func goToFolderField(inBrowser bundleIdentifier: String) -> AXUIElement? {
        guard let applicationElement = applicationElement(forBrowser: bundleIdentifier),
              folderPicker(inBrowser: bundleIdentifier) != nil,
              let focusedElement = elementAttribute(kAXFocusedUIElementAttribute, of: applicationElement),
              let focusedRole = attribute(kAXRoleAttribute, of: focusedElement) as? String,
              ["AXTextField", "AXComboBox"].contains(focusedRole),
              // The open panel's own search field isn't Go to Folder.
              attribute(kAXSubroleAttribute, of: focusedElement) as? String != "AXSearchField" else { return nil }
        var ancestorElement = elementAttribute(kAXParentAttribute, of: focusedElement)
        var levelsClimbed = 0
        while let currentAncestor = ancestorElement, levelsClimbed < 12 {
            let ancestorRole = attribute(kAXRoleAttribute, of: currentAncestor) as? String
            if ancestorRole == "AXWebArea" { return nil }
            if ancestorRole == "AXSheet" || ancestorRole == "AXPopover"
                || attribute(kAXSubroleAttribute, of: currentAncestor) as? String == "AXDialog" {
                return focusedElement
            }
            ancestorElement = elementAttribute(kAXParentAttribute, of: currentAncestor)
            levelsClimbed += 1
        }
        return nil
    }
}
