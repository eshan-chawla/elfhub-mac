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
//      the picker by role (a sheet, dialog or modal window other than the
//      page's), its button as its AXDefaultButton, never by name — or Return
//      when macOS's open-panel service, which draws the panel, hides it;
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

    /// What the page showed, for the console when a run falls back: the web
    /// area's address, how many elements were looked at, the ones whose id or
    /// name mentions developer mode or Load unpacked, and the browser's
    /// windows and the focused element by role. Only the browser's own
    /// extensions page is described, never page text or window titles.
    func diagnosticSummary(inBrowser bundleIdentifier: String) -> String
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
            print("⚠️ elfhub: Set up for me fell back in \(knownBrowser.applicationName) (\(reason)). "
                + controller.diagnosticSummary(inBrowser: knownBrowser.bundleIdentifier))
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
        if !controller.pressFolderPickerDefaultButton(inBrowser: bundleIdentifier) {
            // macOS draws the open panel in its own service process, so its
            // default button may not be reachable from the browser's window;
            // Return presses it there.
            try checkStillInFolderPicker(knownBrowser)
            guard await controller.postKeyCombo("return") else {
                throw Interruption.fellBack("Couldn't select the folder.")
            }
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

    static let maximumDepth = 60
    static let maximumNodeCount = 8_000

    /// The facts a browser window (or a window's sheet) is told apart by.
    struct WindowFacts: Equatable {
        var role: String?
        var subrole: String?
        var isModal = false
        var hasDefaultButton = false
        /// The window showing the extensions page itself.
        var isPageWindow = false
    }

    /// Whether a browser window is the folder picker Load unpacked opened.
    /// macOS draws the open panel's contents in its own service process, so
    /// the panel's window in the browser may show Accessibility neither its
    /// buttons nor a nesting under the page's window: any sheet, dialog or
    /// modal window other than the page's own counts, and so does a window
    /// with a default button.
    static func isFolderPickerWindow(_ windowFacts: WindowFacts) -> Bool {
        guard !windowFacts.isPageWindow else { return false }
        if windowFacts.role == "AXSheet" {
            return true
        }
        if let subrole = windowFacts.subrole, ["AXDialog", "AXSystemDialog"].contains(subrole) {
            return true
        }
        return windowFacts.isModal || windowFacts.hasDefaultButton
    }

    /// A toggle's AXValue as on or off: Chromium gives a number, but a
    /// boolean or "true"/"1" text is read too; nil when it can't be told.
    static func toggleState(fromAccessibilityValue accessibilityValue: Any?) -> ExtensionsPageToggleState? {
        if let numberValue = accessibilityValue as? NSNumber {
            return numberValue.intValue == 0 ? .off : .on
        }
        if let textValue = (accessibilityValue as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if ["1", "true", "on"].contains(textValue) { return .on }
            if ["0", "false", "off"].contains(textValue) { return .off }
        }
        return nil
    }

    /// Developer mode as the page shows it. The toggle's own value comes
    /// first. When it can't be read (or the toggle isn't found by id or
    /// title), a Load unpacked button on screen proves it's on: the page shows
    /// it only in developer mode. A toggle found without a readable value and
    /// no Load unpacked counts as off, so it gets pressed.
    static func developerModeState(
        isToggleFound: Bool,
        toggleValueState: ExtensionsPageToggleState?,
        isLoadUnpackedShown: Bool
    ) -> ExtensionsPageToggleState {
        if let toggleValueState {
            return toggleValueState
        }
        if isLoadUnpackedShown {
            return .on
        }
        return isToggleFound ? .off : .notFound
    }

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
        let toggleElement = pageElement(ExtensionsPageElementMatching.developerModeToggle, inBrowser: bundleIdentifier)
        let toggleValueState = toggleElement.flatMap { foundToggle in
            ExtensionsPageElementMatching.toggleState(fromAccessibilityValue: attribute(kAXValueAttribute, of: foundToggle))
        }
        // Load unpacked is looked for only when the toggle can't answer.
        let isLoadUnpackedShown = toggleValueState == nil && isLoadUnpackedButtonShown(inBrowser: bundleIdentifier)
        return ExtensionsPageElementMatching.developerModeState(
            isToggleFound: toggleElement != nil,
            toggleValueState: toggleValueState,
            isLoadUnpackedShown: isLoadUnpackedShown
        )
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

    private static let nodeFactAttributeNames = [
        kAXRoleAttribute, "AXDOMIdentifier", kAXTitleAttribute, kAXDescriptionAttribute,
    ] as CFArray

    /// Role, DOM id and name in one call per element (four separate calls
    /// made a search of a long extensions page too slow for its wait).
    private func nodeFacts(of element: AXUIElement) -> ExtensionsPageElementMatching.NodeFacts {
        var attributeValuesReference: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, Self.nodeFactAttributeNames, [], &attributeValuesReference) == .success,
              let attributeValues = attributeValuesReference as? [Any], attributeValues.count == 4 else {
            return ExtensionsPageElementMatching.NodeFacts()
        }
        // A missing attribute comes back as an AXValue error, which isn't a String.
        let titleText = (attributeValues[2] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (attributeValues[3] as? String)
        return ExtensionsPageElementMatching.NodeFacts(
            role: attributeValues[0] as? String,
            domIdentifier: attributeValues[1] as? String,
            title: titleText
        )
    }

    func diagnosticSummary(inBrowser bundleIdentifier: String) -> String {
        pageDiagnostic(inBrowser: bundleIdentifier) + " " + windowsDiagnostic(inBrowser: bundleIdentifier)
    }

    /// The browser's windows as the picker search sees them, and where the
    /// keyboard focus is — roles only, never window titles (they're page
    /// titles).
    private func windowsDiagnostic(inBrowser bundleIdentifier: String) -> String {
        guard let applicationElement = applicationElement(forBrowser: bundleIdentifier) else {
            return "Windows: browser not reachable."
        }
        let pageWindow = pageWindow(of: applicationElement)
        let windowDescriptions = folderPickerCandidates(of: applicationElement).prefix(10).map { candidateWindow in
            let candidateFacts = windowFacts(of: candidateWindow, pageWindow: pageWindow)
            return "[role \(candidateFacts.role ?? "none") subrole \(candidateFacts.subrole ?? "none") "
                + "modal \(candidateFacts.isModal) default button \(candidateFacts.hasDefaultButton) "
                + "page window \(candidateFacts.isPageWindow)]"
        }
        var focusDescription = "none"
        if let focusedElement = elementAttribute(kAXFocusedUIElementAttribute, of: systemWideElement()) {
            let focusedProcessIdentifier = processIdentifier(of: focusedElement)
            let owningProcessDescription = focusedProcessIdentifier == processIdentifier(of: applicationElement)
                ? "browser"
                : (Self.isOpenPanelServiceProcess(focusedProcessIdentifier) ? "open-panel service" : "another app")
            focusDescription = "role \(attribute(kAXRoleAttribute, of: focusedElement) as? String ?? "none") "
                + "subrole \(attribute(kAXSubroleAttribute, of: focusedElement) as? String ?? "none") in \(owningProcessDescription)"
        }
        return "Windows: \(windowDescriptions.isEmpty ? "none" : windowDescriptions.joined(separator: " ")); focus: \(focusDescription)"
    }

    private func pageDiagnostic(inBrowser bundleIdentifier: String) -> String {
        guard let webArea = pageWebArea(inBrowser: bundleIdentifier) else {
            return "No web area in the browser's main window."
        }
        var visitedElementCount = 0
        var mentionDescriptions: [String] = []
        _ = ExtensionsPageElementMatching.firstNode(under: webArea, children: children(of:)) { element in
            visitedElementCount += 1
            let elementFacts = nodeFacts(of: element)
            let searchableText = [elementFacts.domIdentifier, elementFacts.title].compactMap { $0 }.joined(separator: " ").lowercased()
            if mentionDescriptions.count < 12,
               searchableText.contains("dev") || searchableText.contains("unpacked") {
                let valueText = attribute(kAXValueAttribute, of: element).map { String(describing: $0).prefix(20) } ?? "none"
                let subroleText = attribute(kAXSubroleAttribute, of: element) as? String ?? "none"
                mentionDescriptions.append(
                    "[role \(elementFacts.role ?? "none") subrole \(subroleText) id \(elementFacts.domIdentifier ?? "none") "
                        + "name \(elementFacts.title.map { String($0.prefix(40)) } ?? "none") value \(valueText)]"
                )
            }
            return false
        }
        return "Page \(pageAddress(inBrowser: bundleIdentifier) ?? "unknown"); looked at \(visitedElementCount) elements; "
            + "mentions: \(mentionDescriptions.isEmpty ? "none" : mentionDescriptions.joined(separator: " "))"
    }

    /// The browser window showing the page: its main window (the picker is a
    /// panel, which never becomes main), else its focused window.
    private func pageWindow(of applicationElement: AXUIElement) -> AXUIElement? {
        elementAttribute(kAXMainWindowAttribute, of: applicationElement)
            ?? elementAttribute(kAXFocusedWindowAttribute, of: applicationElement)
    }

    /// The web area of the browser's page window: the extensions page.
    private func pageWebArea(inBrowser bundleIdentifier: String) -> AXUIElement? {
        guard let applicationElement = applicationElement(forBrowser: bundleIdentifier),
              let pageWindow = pageWindow(of: applicationElement) else { return nil }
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

    /// The open panel Load unpacked showed: a sheet, dialog or modal window of
    /// the browser's other than the page's own (`isFolderPickerWindow`).
    private func folderPicker(inBrowser bundleIdentifier: String) -> AXUIElement? {
        guard let applicationElement = applicationElement(forBrowser: bundleIdentifier) else { return nil }
        let pageWindow = pageWindow(of: applicationElement)
        return folderPickerCandidates(of: applicationElement).first { candidateWindow in
            ExtensionsPageElementMatching.isFolderPickerWindow(windowFacts(of: candidateWindow, pageWindow: pageWindow))
        }
    }

    /// Where the picker can show up: the browser's focused window, each of
    /// its windows, and the sheets attached to them.
    private func folderPickerCandidates(of applicationElement: AXUIElement) -> [AXUIElement] {
        var candidateWindows: [AXUIElement] = []
        if let focusedWindow = elementAttribute(kAXFocusedWindowAttribute, of: applicationElement) {
            candidateWindows.append(focusedWindow)
        }
        for browserWindow in (attribute(kAXWindowsAttribute, of: applicationElement) as? [AXUIElement]) ?? [] {
            candidateWindows.append(browserWindow)
            candidateWindows += children(of: browserWindow).filter { windowChild in
                attribute(kAXRoleAttribute, of: windowChild) as? String == "AXSheet"
            }
        }
        return candidateWindows
    }

    private func windowFacts(of windowElement: AXUIElement, pageWindow: AXUIElement?) -> ExtensionsPageElementMatching.WindowFacts {
        ExtensionsPageElementMatching.WindowFacts(
            role: attribute(kAXRoleAttribute, of: windowElement) as? String,
            subrole: attribute(kAXSubroleAttribute, of: windowElement) as? String,
            isModal: (attribute(kAXModalAttribute, of: windowElement) as? Bool) ?? false,
            hasDefaultButton: elementAttribute(kAXDefaultButtonAttribute, of: windowElement) != nil,
            isPageWindow: pageWindow.map { CFEqual($0, windowElement) } ?? false
        )
    }

    /// The focused text field, when it is the picker's Go to Folder field —
    /// never the address bar or a page field. The system-wide focus is asked
    /// first: it reaches into the open-panel service where macOS draws the
    /// panel, which the browser's own focus may stop short of.
    private func goToFolderField(inBrowser bundleIdentifier: String) -> AXUIElement? {
        guard let applicationElement = applicationElement(forBrowser: bundleIdentifier),
              let folderPicker = folderPicker(inBrowser: bundleIdentifier) else { return nil }
        let focusedElementCandidates = [
            elementAttribute(kAXFocusedUIElementAttribute, of: systemWideElement()),
            elementAttribute(kAXFocusedUIElementAttribute, of: applicationElement),
        ].compactMap { $0 }
        return focusedElementCandidates.first { focusedElement in
            isGoToFolderField(
                focusedElement,
                folderPicker: folderPicker,
                browserProcessIdentifier: processIdentifier(of: applicationElement)
            )
        }
    }

    private func isGoToFolderField(_ focusedElement: AXUIElement, folderPicker: AXUIElement, browserProcessIdentifier: pid_t) -> Bool {
        guard let focusedRole = attribute(kAXRoleAttribute, of: focusedElement) as? String,
              ["AXTextField", "AXComboBox"].contains(focusedRole),
              // The open panel's own search field isn't Go to Folder.
              attribute(kAXSubroleAttribute, of: focusedElement) as? String != "AXSearchField" else { return false }
        // Only the browser's own field or one in the open-panel service.
        let focusedProcessIdentifier = processIdentifier(of: focusedElement)
        let isInOpenPanelService = focusedProcessIdentifier != browserProcessIdentifier
            && Self.isOpenPanelServiceProcess(focusedProcessIdentifier)
        guard focusedProcessIdentifier == browserProcessIdentifier || isInOpenPanelService else { return false }

        var ancestorElement = elementAttribute(kAXParentAttribute, of: focusedElement)
        var levelsClimbed = 0
        while let currentAncestor = ancestorElement, levelsClimbed < 20 {
            if CFEqual(currentAncestor, folderPicker) { return true }
            let ancestorRole = attribute(kAXRoleAttribute, of: currentAncestor) as? String
            if ancestorRole == "AXWebArea" { return false }
            if ancestorRole == "AXSheet" || ancestorRole == "AXPopover"
                || attribute(kAXSubroleAttribute, of: currentAncestor) as? String == "AXDialog" {
                return true
            }
            ancestorElement = elementAttribute(kAXParentAttribute, of: currentAncestor)
            levelsClimbed += 1
        }
        // Everything the open-panel service shows is the panel, and the
        // picker is open (checked above).
        return isInOpenPanelService
    }

    private func systemWideElement() -> AXUIElement {
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, Self.messagingTimeoutInSeconds)
        return systemWideElement
    }

    private func processIdentifier(of element: AXUIElement) -> pid_t {
        var elementProcessIdentifier: pid_t = 0
        AXUIElementGetPid(element, &elementProcessIdentifier)
        return elementProcessIdentifier
    }

    /// macOS's open and save panel service (AppKit's
    /// com.apple.appkit.xpc.openAndSavePanelService), which draws the
    /// panel's contents for the browser.
    private static func isOpenPanelServiceProcess(_ processIdentifier: pid_t) -> Bool {
        guard processIdentifier > 0 else { return false }
        var executablePathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(processIdentifier, &executablePathBuffer, UInt32(executablePathBuffer.count)) > 0 else { return false }
        return String(cString: executablePathBuffer).contains("com.apple.appkit.xpc.openAndSavePanelService")
    }
}
