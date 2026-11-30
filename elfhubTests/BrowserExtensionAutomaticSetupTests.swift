//
//  BrowserExtensionAutomaticSetupTests.swift
//  elfhubTests
//
//  "Set up for me": the run's steps against a fake browser (no real browser,
//  Accessibility, keys or action log), the checks that stop it, how page
//  elements are found, which addresses count as the extensions page, and
//  which browsers offer it.
//

import Foundation
import Testing
@testable import elfhub

/// A browser on its extensions page, scripted per test. Every call the run
/// makes that changes something is recorded in `actions`.
@MainActor
private final class FakeExtensionsPageController: ExtensionsPageControlling {
    var opensPage = true
    var frontmostBundleIdentifier: String? = "com.google.Chrome"
    var currentPageAddress: String? = "chrome://extensions/"
    var screenUnavailable = false

    var developerMode: ExtensionsPageToggleState = .off
    var toggleTurnsOnWhenPressed = true
    var pickerOpensOnLoadUnpacked = true
    var goToFieldOpensOnShortcut = true
    var acceptsFieldValue = true
    /// The bundle the extension connects from once the folder is selected.
    var connectingBrowserBundleIdentifier: String? = "com.google.Chrome"

    private(set) var isPickerOpen = false
    private(set) var isGoToFieldShown = false
    private(set) var connectedBrowserBundleIdentifier: String?
    private(set) var enteredFolderPath: String?
    private(set) var actions: [String] = []
    /// Runs after each recorded action, to change the world mid-run.
    var afterAction: ((String) -> Void)?

    private func recordAction(_ action: String) {
        actions.append(action)
        afterAction?(action)
    }

    func openExtensionsPage(in knownBrowser: ChromiumBrowserList.KnownBrowser) async -> Bool {
        recordAction("open")
        return opensPage
    }

    func frontmostApplicationBundleIdentifier() -> String? { frontmostBundleIdentifier }
    func pageAddress(inBrowser bundleIdentifier: String) -> String? { currentPageAddress }
    func isScreenUnavailable() -> Bool { screenUnavailable }
    func developerModeToggleState(inBrowser bundleIdentifier: String) -> ExtensionsPageToggleState { developerMode }

    func pressDeveloperModeToggle(inBrowser bundleIdentifier: String) -> Bool {
        if toggleTurnsOnWhenPressed {
            developerMode = .on
        }
        recordAction("pressDeveloperMode")
        return true
    }

    func isLoadUnpackedButtonShown(inBrowser bundleIdentifier: String) -> Bool { developerMode == .on }

    func pressLoadUnpackedButton(inBrowser bundleIdentifier: String) -> Bool {
        isPickerOpen = pickerOpensOnLoadUnpacked
        recordAction("pressLoadUnpacked")
        return true
    }

    func isFolderPickerOpen(inBrowser bundleIdentifier: String) -> Bool { isPickerOpen }
    func isGoToFolderFieldShown(inBrowser bundleIdentifier: String) -> Bool { isGoToFieldShown }

    func setGoToFolderFieldText(_ folderPath: String, inBrowser bundleIdentifier: String) -> Bool {
        if acceptsFieldValue {
            enteredFolderPath = folderPath
        }
        recordAction("setPath")
        return acceptsFieldValue
    }

    func pressFolderPickerDefaultButton(inBrowser bundleIdentifier: String) -> Bool {
        guard isDefaultButtonReachable else { return false }
        selectFolderAndClosePicker()
        recordAction("pressDefaultButton")
        return true
    }

    /// False for a panel drawn by macOS's open-panel service, whose button
    /// Accessibility can't reach from the browser's window.
    var isDefaultButtonReachable = true

    /// The user pressed Cancel mid-run.
    func closePickerByHand() {
        isPickerOpen = false
        isGoToFieldShown = false
    }

    private func selectFolderAndClosePicker() {
        isPickerOpen = false
        connectedBrowserBundleIdentifier = connectingBrowserBundleIdentifier
    }

    func postKeyCombo(_ comboString: String) async -> Bool {
        if comboString == "cmd+shift+g" && isPickerOpen && goToFieldOpensOnShortcut {
            isGoToFieldShown = true
        }
        if comboString == "return" {
            // Return first closes Go to Folder; with it closed, it presses
            // the picker's default button.
            if isGoToFieldShown {
                isGoToFieldShown = false
            } else if isPickerOpen {
                selectFolderAndClosePicker()
            }
        }
        recordAction("key:\(comboString)")
        return true
    }

    func typeText(_ text: String) async -> Bool {
        enteredFolderPath = text
        recordAction("type")
        return true
    }

    func isExtensionConnected(fromBrowser bundleIdentifier: String) -> Bool {
        connectedBrowserBundleIdentifier == bundleIdentifier
    }

    func diagnosticSummary(inBrowser bundleIdentifier: String) -> String { "fake page" }
}

@MainActor
struct BrowserExtensionAutomaticSetupTests {

    private static let extensionFolderPath = "/Users/someone/Library/Application Support/elfhub/BrowserExtension"

    private static func knownBrowser(_ bundleIdentifier: String) throws -> ChromiumBrowserList.KnownBrowser {
        try #require(ChromiumBrowserList.knownBrowsers.first { $0.bundleIdentifier == bundleIdentifier })
    }

    /// Runs against the fake with no real waiting; returns the outcome and
    /// the action-log entries it would have written.
    private static func run(
        _ fakeController: FakeExtensionsPageController,
        limits: BrowserExtensionAutomaticSetup.Limits = .init(),
        configure: (BrowserExtensionAutomaticSetup) -> Void = { _ in }
    ) async throws -> (BrowserExtensionAutomaticSetup.Outcome, [ComputerUseAuditEntry], [BrowserExtensionAutomaticSetup.Step]) {
        var recordedEntries: [ComputerUseAuditEntry] = []
        var reachedSteps: [BrowserExtensionAutomaticSetup.Step] = []
        let automaticSetup = BrowserExtensionAutomaticSetup(
            controller: fakeController,
            limits: limits,
            pauseForOneCheck: { _ in },
            recordAuditEntry: { recordedEntries.append($0) }
        )
        configure(automaticSetup)
        let outcome = await automaticSetup.run(for: try knownBrowser("com.google.Chrome"), extensionFolderPath: extensionFolderPath) { step in
            reachedSteps.append(step)
        }
        return (outcome, recordedEntries, reachedSteps)
    }

    // MARK: The whole run

    @Test func withDeveloperModeAlreadyOnItGoesStraightToLoadUnpacked() async throws {
        let fakeController = FakeExtensionsPageController()
        fakeController.developerMode = .on
        let (outcome, recordedEntries, reachedSteps) = try await Self.run(fakeController)

        #expect(outcome == .connected)
        #expect(fakeController.actions == [
            "open", "pressLoadUnpacked", "key:cmd+shift+g", "setPath", "key:return", "pressDefaultButton",
        ])
        #expect(fakeController.enteredFolderPath == Self.extensionFolderPath)
        #expect(reachedSteps == [
            .openingExtensionsPage, .turningOnDeveloperMode, .openingFolderPicker,
            .enteringFolderPath, .confirmingFolder, .waitingForConnection,
        ])
        #expect(recordedEntries.count == 1)
        #expect(recordedEntries.first?.actionSummary == "set up the browser extension in Google Chrome")
        #expect(recordedEntries.first?.outcome == .performed)
        #expect(recordedEntries.first?.consentDecision == "the user pressed Set up for me")
    }

    @Test func developerModeThatIsOffIsPressedExactlyOnce() async throws {
        let fakeController = FakeExtensionsPageController()
        let (outcome, _, _) = try await Self.run(fakeController)
        #expect(outcome == .connected)
        #expect(fakeController.actions.filter { $0 == "pressDeveloperMode" }.count == 1)
        #expect(fakeController.actions.prefix(3) == ["open", "pressDeveloperMode", "pressLoadUnpacked"])
    }

    @Test func developerModeThatNeverTurnsOnFallsBackBeforeLoadUnpacked() async throws {
        let fakeController = FakeExtensionsPageController()
        fakeController.toggleTurnsOnWhenPressed = false
        let (outcome, recordedEntries, _) = try await Self.run(fakeController)
        #expect(outcome == .fellBack(reason: "Couldn't turn on Developer mode."))
        #expect(!fakeController.actions.contains("pressLoadUnpacked"))
        #expect(recordedEntries.first?.outcome == .notPerformed)
    }

    @Test func aPageThatIsNotTheExtensionsPageIsNeverTouched() async throws {
        let fakeController = FakeExtensionsPageController()
        fakeController.currentPageAddress = "https://example.com/extensions"
        let (outcome, _, _) = try await Self.run(fakeController)
        #expect(outcome == .fellBack(reason: "Google Chrome didn't show its extensions page."))
        #expect(fakeController.actions == ["open"])
    }

    @Test func anotherAppInFrontStopsTheRunBeforeTheNextKey() async throws {
        let fakeController = FakeExtensionsPageController()
        fakeController.afterAction = { action in
            if action == "pressLoadUnpacked" {
                fakeController.frontmostBundleIdentifier = "com.apple.finder"
            }
        }
        let (outcome, _, _) = try await Self.run(fakeController)
        #expect(outcome == .fellBack(reason: "Stopped: Google Chrome was no longer in front."))
        #expect(!fakeController.actions.contains { $0.hasPrefix("key:") })
    }

    @Test func leavingTheExtensionsPageStopsTheRun() async throws {
        let fakeController = FakeExtensionsPageController()
        fakeController.developerMode = .on
        fakeController.afterAction = { action in
            if action == "pressLoadUnpacked" {
                fakeController.currentPageAddress = "https://example.com/"
            }
        }
        let (outcome, _, _) = try await Self.run(fakeController)
        #expect(outcome == .fellBack(reason: "Stopped: Google Chrome left its extensions page."))
        #expect(!fakeController.actions.contains { $0.hasPrefix("key:") })
    }

    @Test func aLockedScreenStopsTheRunBeforeAnyPress() async throws {
        let fakeController = FakeExtensionsPageController()
        fakeController.screenUnavailable = true
        let (outcome, _, _) = try await Self.run(fakeController)
        #expect(outcome == .fellBack(reason: "Stopped: the screen is locked."))
        #expect(fakeController.actions == ["open"])
    }

    @Test func aPickerThatNeverOpensOrNoGoToFolderFallsBackNamingTheStep() async throws {
        let pickerNeverOpens = FakeExtensionsPageController()
        pickerNeverOpens.pickerOpensOnLoadUnpacked = false
        let (pickerOutcome, _, _) = try await Self.run(pickerNeverOpens)
        #expect(pickerOutcome == .fellBack(reason: "The folder picker didn't open."))
        #expect(!pickerNeverOpens.actions.contains { $0.hasPrefix("key:") })

        let goToNeverOpens = FakeExtensionsPageController()
        goToNeverOpens.goToFieldOpensOnShortcut = false
        let (goToOutcome, _, _) = try await Self.run(goToNeverOpens)
        #expect(goToOutcome == .fellBack(reason: "Couldn't open Go to Folder."))
        #expect(!goToNeverOpens.actions.contains("setPath"))
        #expect(!goToNeverOpens.actions.contains("pressDefaultButton"))
    }

    @Test func aFieldThatRefusesTheValueGetsThePathTyped() async throws {
        let fakeController = FakeExtensionsPageController()
        fakeController.developerMode = .on
        fakeController.acceptsFieldValue = false
        let (outcome, _, _) = try await Self.run(fakeController)
        #expect(outcome == .connected)
        #expect(fakeController.actions == [
            "open", "pressLoadUnpacked", "key:cmd+shift+g", "setPath", "key:cmd+a", "type", "key:return", "pressDefaultButton",
        ])
        #expect(fakeController.enteredFolderPath == Self.extensionFolderPath)
    }

    @Test func aPickerWhoseDefaultButtonIsOutOfReachIsConfirmedWithReturn() async throws {
        let fakeController = FakeExtensionsPageController()
        fakeController.developerMode = .on
        fakeController.isDefaultButtonReachable = false
        let (outcome, _, _) = try await Self.run(fakeController)
        #expect(outcome == .connected)
        #expect(fakeController.actions == [
            "open", "pressLoadUnpacked", "key:cmd+shift+g", "setPath", "key:return", "key:return",
        ])
    }

    @Test func theConfirmingReturnIsNotSentOnceThePickerHasClosed() async throws {
        let fakeController = FakeExtensionsPageController()
        fakeController.developerMode = .on
        fakeController.isDefaultButtonReachable = false
        fakeController.afterAction = { action in
            if action == "setPath" {
                fakeController.closePickerByHand()
            }
        }
        let (outcome, _, _) = try await Self.run(fakeController)
        #expect(outcome == .fellBack(reason: "Stopped: the folder picker closed."))
        #expect(!fakeController.actions.contains("key:return"))
    }

    @Test func onlyAConnectionFromThatBrowserCounts() async throws {
        let fakeController = FakeExtensionsPageController()
        fakeController.connectingBrowserBundleIdentifier = "com.brave.Browser"
        let (outcome, _, _) = try await Self.run(fakeController)
        #expect(outcome == .fellBack(reason: "Google Chrome didn't load the extension."))
    }

    @Test func stopEndsTheRunBeforeTheNextPress() async throws {
        let fakeController = FakeExtensionsPageController()
        var runToStop: BrowserExtensionAutomaticSetup?
        fakeController.afterAction = { action in
            if action == "open" {
                runToStop?.stop()
            }
        }
        let (outcome, recordedEntries, _) = try await Self.run(fakeController) { automaticSetup in
            runToStop = automaticSetup
        }
        #expect(outcome == .stopped)
        #expect(fakeController.actions == ["open"])
        #expect(recordedEntries.first?.outcome == .stoppedByUser)
    }

    @Test func theWholeRunHasACap() async throws {
        let fakeController = FakeExtensionsPageController()
        fakeController.currentPageAddress = nil
        var shortLimits = BrowserExtensionAutomaticSetup.Limits()
        shortLimits.wholeRun = 1
        let (outcome, _, _) = try await Self.run(fakeController, limits: shortLimits)
        #expect(outcome == .fellBack(reason: "Setup took too long."))
    }

    // MARK: Pure helpers

    @Test func theExtensionsPageIsRecognizedByItsAddress() throws {
        let googleChrome = try Self.knownBrowser("com.google.Chrome")
        let braveBrowser = try Self.knownBrowser("com.brave.Browser")
        #expect(BrowserExtensionAutomaticSetup.isExtensionsPageAddress("chrome://extensions/", for: googleChrome))
        #expect(BrowserExtensionAutomaticSetup.isExtensionsPageAddress("chrome://extensions", for: googleChrome))
        #expect(BrowserExtensionAutomaticSetup.isExtensionsPageAddress("chrome://extensions/?id=abc", for: googleChrome))
        #expect(BrowserExtensionAutomaticSetup.isExtensionsPageAddress("brave://extensions/", for: braveBrowser))
        // Brave's page document is often still chrome://extensions.
        #expect(BrowserExtensionAutomaticSetup.isExtensionsPageAddress("chrome://extensions/", for: braveBrowser))
        #expect(!BrowserExtensionAutomaticSetup.isExtensionsPageAddress("brave://extensions/", for: googleChrome))
        #expect(!BrowserExtensionAutomaticSetup.isExtensionsPageAddress("chrome://extensions-internals/", for: googleChrome))
        #expect(!BrowserExtensionAutomaticSetup.isExtensionsPageAddress("https://chromewebstore.google.com/", for: googleChrome))
        #expect(!BrowserExtensionAutomaticSetup.isExtensionsPageAddress(nil, for: googleChrome))
    }

    @Test func onlyBrowsersWithChromiumsOwnExtensionsPageOfferSetUpForMe() {
        let offeringBundleIdentifiers = Set(ChromiumBrowserList.knownBrowsers.filter(\.supportsAutomaticSetup).map(\.bundleIdentifier))
        #expect(offeringBundleIdentifiers == [
            "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
            "org.chromium.Chromium", "com.brave.Browser", "com.vivaldi.Vivaldi",
        ])
    }
}

// MARK: - Finding page elements

struct ExtensionsPageElementMatchingTests {

    /// A plain tree standing in for the Accessibility tree.
    private final class TreeNode {
        let name: String
        let facts: ExtensionsPageElementMatching.NodeFacts
        var children: [TreeNode]

        init(_ name: String, role: String? = nil, domIdentifier: String? = nil, title: String? = nil, children: [TreeNode] = []) {
            self.name = name
            self.facts = ExtensionsPageElementMatching.NodeFacts(role: role, domIdentifier: domIdentifier, title: title)
            self.children = children
        }
    }

    private static func find(_ wantedElement: ExtensionsPageElementMatching.WantedElement, under rootNode: TreeNode) -> String? {
        ExtensionsPageElementMatching.find(wantedElement, under: rootNode, children: \.children, facts: \.facts)?.name
    }

    @Test func theDomIdentifierWinsOverAnEarlierEnglishTitle() {
        let pageTree = TreeNode("webArea", role: "AXWebArea", children: [
            TreeNode("titleOnly", role: "AXCheckBox", title: "Developer mode"),
            TreeNode("toolbar", role: "AXGroup", children: [
                TreeNode("byIdentifier", role: "AXCheckBox", domIdentifier: "devMode", title: "Modo de desarrollador"),
            ]),
        ])
        #expect(Self.find(ExtensionsPageElementMatching.developerModeToggle, under: pageTree) == "byIdentifier")
    }

    @Test func theEnglishTitleIsUsedOnlyWithAFittingRole() {
        let pageTree = TreeNode("webArea", role: "AXWebArea", children: [
            TreeNode("heading", role: "AXStaticText", title: "Load unpacked"),
            TreeNode("button", role: "AXButton", title: " load unpacked "),
        ])
        #expect(Self.find(ExtensionsPageElementMatching.loadUnpackedButton, under: pageTree) == "button")

        let textOnlyTree = TreeNode("webArea", role: "AXWebArea", children: [
            TreeNode("heading", role: "AXStaticText", title: "Load unpacked"),
        ])
        #expect(Self.find(ExtensionsPageElementMatching.loadUnpackedButton, under: textOnlyTree) == nil)
    }

    @Test func aToggleValueIsReadAsANumberABooleanOrText() {
        #expect(ExtensionsPageElementMatching.toggleState(fromAccessibilityValue: NSNumber(value: 1)) == .on)
        #expect(ExtensionsPageElementMatching.toggleState(fromAccessibilityValue: NSNumber(value: 0)) == .off)
        #expect(ExtensionsPageElementMatching.toggleState(fromAccessibilityValue: true) == .on)
        #expect(ExtensionsPageElementMatching.toggleState(fromAccessibilityValue: " True ") == .on)
        #expect(ExtensionsPageElementMatching.toggleState(fromAccessibilityValue: "0") == .off)
        #expect(ExtensionsPageElementMatching.toggleState(fromAccessibilityValue: "Developer mode") == nil)
        #expect(ExtensionsPageElementMatching.toggleState(fromAccessibilityValue: nil) == nil)
    }

    @Test func loadUnpackedOnScreenProvesDeveloperModeWhenTheToggleCannotSay() {
        // The toggle's own value comes first.
        #expect(ExtensionsPageElementMatching.developerModeState(isToggleFound: true, toggleValueState: .off, isLoadUnpackedShown: true) == .off)
        #expect(ExtensionsPageElementMatching.developerModeState(isToggleFound: true, toggleValueState: .on, isLoadUnpackedShown: false) == .on)
        // No toggle found, or no readable value: Load unpacked decides.
        #expect(ExtensionsPageElementMatching.developerModeState(isToggleFound: false, toggleValueState: nil, isLoadUnpackedShown: true) == .on)
        #expect(ExtensionsPageElementMatching.developerModeState(isToggleFound: true, toggleValueState: nil, isLoadUnpackedShown: true) == .on)
        #expect(ExtensionsPageElementMatching.developerModeState(isToggleFound: true, toggleValueState: nil, isLoadUnpackedShown: false) == .off)
        #expect(ExtensionsPageElementMatching.developerModeState(isToggleFound: false, toggleValueState: nil, isLoadUnpackedShown: false) == .notFound)
    }

    @Test func thePickerIsAnySheetDialogOrModalWindowOtherThanThePagesOwn() {
        typealias WindowFacts = ExtensionsPageElementMatching.WindowFacts
        // As an attached sheet, a dialog window, a modal window (its buttons
        // drawn by macOS's open-panel service), or a window with a default
        // button.
        #expect(ExtensionsPageElementMatching.isFolderPickerWindow(WindowFacts(role: "AXSheet")))
        #expect(ExtensionsPageElementMatching.isFolderPickerWindow(WindowFacts(role: "AXWindow", subrole: "AXDialog")))
        #expect(ExtensionsPageElementMatching.isFolderPickerWindow(WindowFacts(role: "AXWindow", subrole: "AXSystemDialog")))
        #expect(ExtensionsPageElementMatching.isFolderPickerWindow(WindowFacts(role: "AXWindow", subrole: "AXStandardWindow", isModal: true)))
        #expect(ExtensionsPageElementMatching.isFolderPickerWindow(WindowFacts(role: "AXWindow", hasDefaultButton: true)))
        // A plain browser window isn't, and the page's own window never is.
        #expect(!ExtensionsPageElementMatching.isFolderPickerWindow(WindowFacts(role: "AXWindow", subrole: "AXStandardWindow")))
        #expect(!ExtensionsPageElementMatching.isFolderPickerWindow(
            WindowFacts(role: "AXWindow", subrole: "AXDialog", isModal: true, hasDefaultButton: true, isPageWindow: true)
        ))
    }

    @Test func nothingDeeperThanTheLimitIsLookedAt() {
        let rootNode = TreeNode("root", role: "AXWebArea")
        var deepestNode = rootNode
        for depth in 1...ExtensionsPageElementMatching.maximumDepth + 1 {
            let childNode = TreeNode("level\(depth)", role: "AXGroup")
            deepestNode.children = [childNode]
            deepestNode = childNode
        }
        deepestNode.children = [TreeNode("tooDeep", role: "AXButton", domIdentifier: "loadUnpacked")]
        #expect(Self.find(ExtensionsPageElementMatching.loadUnpackedButton, under: rootNode) == nil)
    }
}
