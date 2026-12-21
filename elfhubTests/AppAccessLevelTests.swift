//
//  AppAccessLevelTests.swift
//  elfhubTests
//
//  App levels (Settings › Privacy and permissions): look only, click or
//  full per app, full by default. Each step kind needs a level; the app
//  judged is the step's own (the element's app, the app under the
//  pointer, the app the keys go to and the run's app, the app it opens);
//  a step beyond the level comes back as a plain refusal; the screen agent
//  is told the levels up front; kit screen steps obey them; the Dictate
//  key doesn't.
//

import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct AppAccessLevelTests {

    private static let notes = "com.apple.Notes"
    private static let mail = "com.apple.mail"
    private static let chrome = "com.google.Chrome"

    /// A store on its own preferences suite, removed when `body` ends.
    private static func withThrowawayStore(_ body: (AppAccessLevelStore) throws -> Void) rethrows {
        let suiteName = "elfhub-tests-app-access-levels-\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suiteName) ?? UserDefaults()
        defer { preferences.removePersistentDomain(forName: suiteName) }
        try body(AppAccessLevelStore(preferences: preferences))
    }

    private static let point = CGPoint(x: 100, y: 100)

    // MARK: - The table

    /// Every step kind against every level: look only allows none, click
    /// allows plain clicks, scrolls, pointer moves, pressing a control,
    /// opening a site and View / Window / Help menu items; full allows all.
    /// Opening an app is allowed at every level.
    @Test func eachLevelAllowsExactlyItsStepKinds() {
        let plainClicks: [CompanionScreenAction] = [
            .click(screenshotPixel: Self.point, label: "OK", screenNumber: nil),
            .doubleClick(screenshotPixel: Self.point, label: nil, screenNumber: nil),
            .tripleClick(screenshotPixel: Self.point, label: nil, screenNumber: nil),
            .rightClick(screenshotPixel: Self.point, label: nil, screenNumber: nil),
        ]
        let clickLevelSteps: [CompanionScreenAction] = plainClicks + [
            .scroll(screenshotPixel: Self.point, direction: .down, screenNumber: nil),
            .moveMouse(screenshotPixel: Self.point, screenNumber: nil),
            .pressElement(identifier: "c3", title: "Archive"),
            .openWebsite(url: URL(string: "https://example.com")!),
            .chooseMenuItem(path: ["View", "Zoom In"]),
            .chooseMenuItem(path: ["Window", "Minimize"]),
            .chooseMenuItem(path: ["Help", "Notes Help"]),
        ]
        let fullLevelSteps: [CompanionScreenAction] = [
            .type(text: "hello"),
            .key(comboString: "return"),
            .key(comboString: "cmd+c"),
            .setElementText(identifier: "c4", text: "hello"),
            .writeClipboard(text: "hello"),
            .drag(fromScreenshotPixel: Self.point, toScreenshotPixel: CGPoint(x: 300, y: 300), screenNumber: nil),
            .withModifierKeys(["cmd"], .click(screenshotPixel: Self.point, label: nil, screenNumber: nil)),
            .chooseMenuItem(path: ["File", "Export To", "PDF…"]),
            .chooseMenuItem(path: ["Edit", "Paste"]),
            // A View or Window item that closes, deletes or the like is no read.
            .chooseMenuItem(path: ["Window", "Close Window"]),
        ]
        let everyLevelSteps: [CompanionScreenAction] = [.openApplication(name: "Notes")]

        for step in clickLevelSteps {
            #expect(AppAccessLevelPolicy.minimumLevel(for: step) == .click, "\(step)")
            #expect(!AppAccessLevelPolicy.allows(.lookOnly, step), "\(step)")
            #expect(AppAccessLevelPolicy.allows(.click, step), "\(step)")
            #expect(AppAccessLevelPolicy.allows(.full, step), "\(step)")
        }
        for step in fullLevelSteps {
            #expect(AppAccessLevelPolicy.minimumLevel(for: step) == .full, "\(step)")
            #expect(!AppAccessLevelPolicy.allows(.lookOnly, step), "\(step)")
            #expect(!AppAccessLevelPolicy.allows(.click, step), "\(step)")
            #expect(AppAccessLevelPolicy.allows(.full, step), "\(step)")
        }
        for step in everyLevelSteps {
            #expect(AppAccessLevelPolicy.minimumLevel(for: step) == .lookOnly, "\(step)")
            #expect(AppAccessLevelPolicy.allows(.lookOnly, step), "\(step)")
        }
    }

    /// Kit steps by the same table: reading and opening an app at every
    /// level, a plain click, hover and open-url at click, keys, typing,
    /// drags and clicks with keys held only at full.
    @Test func kitStepsNeedTheSameLevels() throws {
        func level(_ arguments: [String]) throws -> AppAccessLevel {
            AppAccessLevelPolicy.minimumLevel(forKitRequest: try KitActArguments.request(from: arguments, token: "token"))
        }
        #expect(try level(["wait", "--app", Self.chrome, "--dom-id", "a"]) == .lookOnly)
        #expect(try level(["check", "--app", Self.chrome, "frontmost"]) == .lookOnly)
        #expect(try level(["open-app", "--app", Self.chrome]) == .lookOnly)
        #expect(try level(["click", "--app", Self.chrome, "--dom-id", "a"]) == .click)
        #expect(try level(["click", "--app", Self.chrome, "--dom-id", "a", "--count", "2"]) == .click)
        #expect(try level(["hover", "--app", Self.chrome, "--dom-id", "a"]) == .click)
        #expect(try level(["open-url", "--app", Self.chrome, "https://example.com"]) == .click)
        #expect(try level(["click", "--app", Self.chrome, "--dom-id", "a", "--keys", "cmd"]) == .full)
        #expect(try level(["keys", "--app", Self.chrome, "cmd+l"]) == .full)
        #expect(try level(["type", "--app", Self.chrome, "hello"]) == .full)
        #expect(try level(["drag", "--app", Self.chrome, "--dom-id", "a", "--by", "10,0"]) == .full)
        // A menu step needs what choosing that item needs: View, Window and Help items that only change the view at
        // click, everything else (and a paste or reload there) at full.
        #expect(try level(["menu", "--app", Self.chrome, "View", "Show Sidebar"]) == .click)
        #expect(try level(["menu", "--app", Self.chrome, "View", "Reload This Page"]) == .full)
        #expect(try level(["menu", "--app", Self.chrome, "Edit", "Select All"]) == .full)
    }

    // MARK: - The app judged

    private static func resolved(
        _ action: CompanionScreenAction,
        targetApplication: String? = nil,
        frontmostApplication: String? = nil,
        dropApplication: String? = nil,
        openedApplication: String? = nil
    ) -> ResolvedScreenAction {
        func facts(_ bundleIdentifier: String) -> AccessibilityElementFacts {
            FakeActionableElement.facts(role: "AXButton", title: "Thing", bundleIdentifier: bundleIdentifier)
        }
        return ResolvedScreenAction(
            action: action,
            coreGraphicsTargetPoint: nil,
            appKitTargetPoint: nil,
            displayFrame: nil,
            targetElementFacts: targetApplication.map(facts),
            frontmostApplicationBundleIdentifier: frontmostApplication,
            consentDecision: .proceedWithPreview,
            consequentialEffect: nil,
            dragDropTargetElementFacts: dropApplication.map(facts),
            openedApplicationBundleIdentifier: openedApplication
        )
    }

    @Test func eachStepKindIsJudgedInItsOwnApp() {
        let click = CompanionScreenAction.click(screenshotPixel: Self.point, label: nil, screenNumber: nil)
        // A click: the app under the pointer, not the one in front or the run's.
        #expect(AppAccessLevelPolicy.judgedApplicationBundleIdentifiers(
            of: Self.resolved(click, targetApplication: Self.notes, frontmostApplication: Self.mail),
            runApplicationBundleIdentifier: Self.chrome
        ) == [Self.notes])
        // Nothing under the pointer read and no window found there: no app
        // (AppAccessLevelTargetTests: refused while any app is lowered).
        #expect(AppAccessLevelPolicy.judgedApplicationBundleIdentifiers(
            of: Self.resolved(click, frontmostApplication: Self.mail),
            runApplicationBundleIdentifier: Self.chrome
        ).isEmpty)
        // A drag: where it starts and where it drops.
        #expect(AppAccessLevelPolicy.judgedApplicationBundleIdentifiers(
            of: Self.resolved(.drag(fromScreenshotPixel: Self.point, toScreenshotPixel: Self.point, screenNumber: nil),
                              targetApplication: Self.notes, frontmostApplication: Self.notes, dropApplication: "com.apple.dock"),
            runApplicationBundleIdentifier: nil
        ) == [Self.notes, "com.apple.dock"])
        // An element step: the element's own app.
        #expect(AppAccessLevelPolicy.judgedApplicationBundleIdentifiers(
            of: Self.resolved(.pressElement(identifier: "c3", title: nil), targetApplication: Self.notes, frontmostApplication: Self.notes),
            runApplicationBundleIdentifier: Self.mail
        ) == [Self.notes])
        // Keys and typing: the app they go to, and the run's app.
        for keystroke in [CompanionScreenAction.type(text: "hi"), .key(comboString: "return"), .writeClipboard(text: "hi"),
                          .chooseMenuItem(path: ["File", "Save"])] {
            #expect(AppAccessLevelPolicy.judgedApplicationBundleIdentifiers(
                of: Self.resolved(keystroke, targetApplication: Self.notes, frontmostApplication: Self.notes),
                runApplicationBundleIdentifier: Self.mail
            ) == [Self.notes, Self.mail], "\(keystroke)")
        }
        // Opening: the app it opens.
        #expect(AppAccessLevelPolicy.judgedApplicationBundleIdentifiers(
            of: Self.resolved(.openWebsite(url: URL(string: "https://example.com")!), frontmostApplication: Self.notes, openedApplication: Self.chrome),
            runApplicationBundleIdentifier: Self.notes
        ) == [Self.chrome])
    }

    // MARK: - The refusal

    @Test func aStepBeyondTheLevelIsRefusedInPlainWords() {
        let click = CompanionScreenAction.click(screenshotPixel: Self.point, label: nil, screenNumber: nil)
        let levels: [String: AppAccessLevel] = [Self.notes: .lookOnly, Self.mail: .click]
        func refusal(_ resolvedAction: ResolvedScreenAction, run: String? = nil) -> String? {
            AppAccessLevelPolicy.refusal(
                for: resolvedAction,
                runApplicationBundleIdentifier: run,
                levelOfApplication: { levels[$0] ?? .full },
                applicationName: { $0 == Self.notes ? "Notes" : "Mail" }
            )
        }
        let lookOnlyRefusal = refusal(Self.resolved(click, targetApplication: Self.notes))
        #expect(lookOnlyRefusal == "Notes is set to look only in Settings, so this step isn't allowed there (only looking is).")
        #expect(refusal(Self.resolved(.type(text: "hi"), targetApplication: Self.mail))
            == "Mail is set to click only in Settings, so this step isn't allowed there (only clicks, scrolls and pressing controls are).")
        #expect(refusal(Self.resolved(click, targetApplication: Self.mail)) == nil)
        #expect(refusal(Self.resolved(click, targetApplication: Self.chrome)) == nil)
        // Typing into a full app while the run's app is look only: refused, named by the stricter app.
        #expect(refusal(Self.resolved(.type(text: "hi"), targetApplication: Self.chrome), run: Self.notes)?.hasPrefix("Notes is set to look only") == true)
        // Kits' repairs read it as the Mac's state, not the script's fault.
        #expect(AppAccessLevelPolicy.isLevelRefusal(lookOnlyRefusal ?? ""))
        #expect(KitCommandSaver.isFailureOfTheMacsState(lookOnlyRefusal ?? ""))
        #expect(!AppAccessLevelPolicy.isLevelRefusal("couldn't find the button."))
    }

    /// Through the coordinator: press_control in a look-only app comes back
    /// as a refusal the agent can explain, and nothing is pressed; at click
    /// it fires; set_text at click is refused.
    @Test func theCoordinatorRefusesAnElementStepBeyondItsAppsLevel() async {
        let notesApplication = ComputerUseRunApplication(processIdentifier: 502, bundleIdentifier: Self.notes, name: "Notes")
        let handle = FakeActionableElement(facts: FakeActionableElement.facts(role: "AXTextField", title: "Title", bundleIdentifier: Self.notes))
        let listed = AccessibilityRegisteredElement(
            element: AccessibilitySnapshotElement(
                role: "AXTextField",
                title: "Title",
                value: nil,
                frameInCoreGraphicsGlobalCoordinates: CGRect(x: 100, y: 100, width: 60, height: 20),
                isEnabled: true,
                isSecureTextField: false
            ),
            application: notesApplication,
            isInWebContent: false,
            handle: handle
        )
        var notesLevel = AppAccessLevel.lookOnly
        let screenActionCoordinator = ScreenActionCoordinator.withThrowawayPreferences()
        screenActionCoordinator.setActionModeEnabled(true)
        screenActionCoordinator.hasAccessibilityPermission = { true }
        screenActionCoordinator.setExecutionMode(.allowEverythingWithoutAsking)
        screenActionCoordinator.appAccessLevelOfApplication = { $0 == Self.notes ? notesLevel : .full }
        screenActionCoordinator.applicationDisplayName = { $0 == Self.notes ? "Notes" : $0 }
        let turnToken = screenActionCoordinator.beginTurn()
        let runIdentifier = screenActionCoordinator.beginComputerUseRun()
        defer { screenActionCoordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        func perform(_ action: CompanionScreenAction) async -> ComputerUseStepPerformance {
            await screenActionCoordinator.performActionInComputerUseRun(
                action,
                screenCapture: FakeComputerUseScreen.capture(imageData: Data()),
                userUtterance: "tidy my notes",
                turnToken: turnToken,
                runApproval: ComputerUseRunApproval(),
                stepDescription: "a step",
                registeredElement: listed,
                runApplication: notesApplication
            )
        }

        let refusedPress = await perform(.pressElement(identifier: "c3", title: "Title"))
        #expect(refusedPress.outcome == .notPerformed(reason: AppAccessLevelPolicy.refusalText(applicationName: "Notes", level: .lookOnly)
            + " " + AppAccessLevelPolicy.screenAgentAdvice))
        #expect(handle.pressCount == 0)

        notesLevel = .click
        let firedPress = await perform(.pressElement(identifier: "c3", title: "Title"))
        #expect(firedPress.outcome == .performed)
        #expect(handle.pressCount == 1)

        let refusedSetText = await perform(.setElementText(identifier: "c3", text: "hello"))
        #expect(refusedSetText.outcome == .notPerformed(reason: AppAccessLevelPolicy.refusalText(applicationName: "Notes", level: .click)
            + " " + AppAccessLevelPolicy.screenAgentAdvice))
        #expect(handle.textValuesSet.isEmpty)
    }

    // MARK: - The screen agent is told

    @Test func theScreenAgentIsToldTheLevelsUpFront() {
        let promptLine = AppAccessLevelPolicy.screenAgentPromptLine(limitedApplications: [
            (name: "Notes", level: .lookOnly),
            (name: "Mail", level: .click),
        ])
        let unwrappedLine = promptLine ?? ""
        #expect(unwrappedLine.contains("Notes: look only"))
        #expect(unwrappedLine.contains("Mail: click only"))
        #expect(unwrappedLine.contains("every other app: full"))
        // Nothing set: no line, so the message is as it was.
        #expect(AppAccessLevelPolicy.screenAgentPromptLine(limitedApplications: []) == nil)

        let subtask = ScreenAgentSubtask(task: "read the shopping list in Notes", contextFromElf: "", doneWhen: "")
        let firstUserText = ScreenAgentPrompt.firstUserText(
            subtask: subtask,
            interfaceDescription: nil,
            limits: .standard,
            requestBudget: ComputerUseRequestBudget(totalSteps: 15, deadline: nil),
            appAccessLevelsLine: promptLine
        )
        #expect(firstUserText.contains(unwrappedLine))
        let resumeText = ScreenAgentPrompt.resumeText(
            pauseReason: .userTookOver,
            interfaceDescription: nil,
            limits: .standard,
            requestBudget: ComputerUseRequestBudget(totalSteps: 15, deadline: nil),
            appAccessLevelsLine: promptLine
        )
        #expect(resumeText.contains(unwrappedLine))
    }

    // MARK: - The store

    @Test func everyAppIsFullUntilTheUserSetsALevel() {
        Self.withThrowawayStore { store in
        #expect(store.level(forBundleIdentifier: Self.notes) == .full)
        #expect(store.level(forBundleIdentifier: nil) == .full)
        store.setLevel(.lookOnly, forBundleIdentifier: Self.notes)
        // Bundle identifiers compare without case, as the private apps list's do.
        #expect(store.level(forBundleIdentifier: "COM.APPLE.NOTES") == .lookOnly)
        #expect(store.limitedApplications.map(\.bundleIdentifier) == [Self.notes])
        // Kept per Mac: a new store on the same preferences reads it back.
        let reopenedStore = AppAccessLevelStore(preferences: store.preferences)
        #expect(reopenedStore.level(forBundleIdentifier: Self.notes) == .lookOnly)
        // Back to full: the app leaves the list.
        store.setLevel(.full, forBundleIdentifier: Self.notes)
        #expect(store.limitedApplications.isEmpty)
        }
    }

    /// The picker says why it didn't add an app: no bundle id, or one already listed.
    @Test func choosingAnAppSaysWhyItWasntAdded() {
        Self.withThrowawayStore { store in
            #expect(AppAccessLevelEditor.addChosenApplication(bundleIdentifier: nil, applicationName: "Thing", to: store)
                == AppAccessLevelEditor.noBundleIdentifierMessage(applicationName: "Thing"))
            #expect(AppAccessLevelEditor.addChosenApplication(bundleIdentifier: Self.notes, applicationName: "Notes", to: store) == nil)
            #expect(store.level(forBundleIdentifier: Self.notes) == .lookOnly)
            #expect(AppAccessLevelEditor.addChosenApplication(bundleIdentifier: Self.notes, applicationName: "Notes", to: store)
                == AppAccessLevelEditor.alreadyListedMessage(applicationName: "Notes"))
        }
    }

    // MARK: - Kits

    @Test func kitScreenStepsObeyLevels() async throws {
        let fakeScreen = AppLevelFakeKitScreen()
        let executor = KitScreenActionExecutor(controller: fakeScreen)
        let session = KitActSession(
            token: "token",
            commandReference: BuiltInKits.chromeLoadExtensionReference,
            deadline: Date().addingTimeInterval(60),
            stopSignal: KitRunStopSignal(),
            onProgress: { _ in }
        )
        func perform(_ arguments: [String]) async throws -> KitActResponse {
            await executor.perform(try KitActArguments.request(from: arguments, token: "token"), in: session)
        }

        fakeScreen.levels[Self.notes] = .lookOnly
        let refusedClick = try await perform(["click", "--app", Self.notes, "--dom-id", "button"])
        #expect(!refusedClick.ok)
        #expect(refusedClick.error == AppAccessLevelPolicy.refusalText(applicationName: Self.notes, level: .lookOnly))
        // Reading still works at look only.
        #expect(try await perform(["state", "--app", Self.notes, "--dom-id", "button"]).ok)

        fakeScreen.levels[Self.notes] = .click
        #expect(try await perform(["click", "--app", Self.notes, "--dom-id", "button"]).ok)
        let refusedKeys = try await perform(["keys", "--app", Self.notes, "cmd+n"])
        #expect(!refusedKeys.ok)
        #expect(refusedKeys.error == AppAccessLevelPolicy.refusalText(applicationName: Self.notes, level: .click))
        let refusedTyping = try await perform(["type", "--app", Self.notes, "hello"])
        #expect(!refusedTyping.ok)
        #expect(fakeScreen.actions == ["press"])

        // A menu step: an item that only changes the view at click, any other only at full.
        #expect(try await perform(["menu", "--app", Self.notes, "View", "Show Folders"]).ok)
        let refusedMenu = try await perform(["menu", "--app", Self.notes, "Edit", "Select All"])
        #expect(refusedMenu.error == AppAccessLevelPolicy.refusalText(applicationName: Self.notes, level: .click))
        #expect(fakeScreen.actions == ["press", "menu"])
        fakeScreen.levels[Self.notes] = .full
        #expect(try await perform(["menu", "--app", Self.notes, "Edit", "Select All"]).ok)
        #expect(fakeScreen.actions == ["press", "menu", "menu"])
    }

    // MARK: - The Dictate key

    /// The Dictate key types the user's own words: levels never apply. Its
    /// planner has no level to read, and none of its sources reads one.
    @Test func theDictateKeyIgnoresLevels() throws {
        let circumstances = DictationInsertionCircumstances(
            isTargetElfhubItself: false,
            isTargetApplicationStillFrontmost: true,
            isSecureEventInputEnabled: false,
            isScreenLockedOrAway: false,
            isTargetApplicationPrivacyBlocked: false,
            focusedElementRole: "AXTextArea",
            isFocusedElementSecure: false,
            isFocusedElementInsideWebContent: false,
            isSelectedTextRangeSettable: true,
            isPasteFallbackEnabled: false,
            areModifierKeysHeld: false
        )
        #expect(DictationInsertionPlanner.plan(text: "buy milk", circumstances: circumstances) == .tryInOrder([.accessibilityInsert, .typeCharacters]))

        let appSourceFolderURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("elfhub")
        for dictationSourceName in ["FocusedFieldTextInserter.swift", "FocusedFieldLiveTyper.swift", "FocusedFieldDictationController.swift",
                                    "DictationPrivacyGate.swift", "BuddyDictationManager.swift"] {
            let source = try String(contentsOf: appSourceFolderURL.appendingPathComponent(dictationSourceName), encoding: .utf8)
            #expect(!source.contains("AppAccessLevel"), "\(dictationSourceName)")
        }
    }
}

/// A kit screen with one native button in every app, and levels per app.
@MainActor
private final class AppLevelFakeKitScreen: KitScreenControlling {
    var levels: [String: AppAccessLevel] = [:]
    private(set) var actions: [String] = []

    func hasAccessibilityPermission() -> Bool { true }
    func frontmostApplicationBundleIdentifier() -> String? { "com.apple.Notes" }
    func isScreenUnavailable() -> Bool { false }
    func isSecureEventInputActive() -> Bool { false }
    func isFocusedElementSecureTextField() async -> Bool { false }
    func isApplicationPrivacyBlocked(_ bundleIdentifier: String) -> Bool { false }
    func isPrivateWebsite(host: String) -> Bool { false }
    func isWebBrowser(_ bundleIdentifier: String) -> Bool { false }
    func accessLevel(ofApplication bundleIdentifier: String) -> AppAccessLevel { levels[bundleIdentifier] ?? .full }
    func applicationName(ofApplication bundleIdentifier: String) -> String { bundleIdentifier }
    func openAddress(_ address: String, inApplication bundleIdentifier: String) async -> Bool { true }
    func openApplication(_ bundleIdentifier: String) async -> Bool { true }
    func pageAddress(inApplication bundleIdentifier: String) -> String? { nil }
    func pagesOfTheKeyboardFocus(inApplication bundleIdentifier: String) -> KitPageChain { .none }
    func pagesAtScreenPoint(_ screenPoint: CGPoint, inApplication bundleIdentifier: String) -> KitPageChain { .none }
    func findElement(_ locator: KitElementLocator, inApplication bundleIdentifier: String) -> KitFoundElement? {
        KitFoundElement(
            frame: CGRect(x: 100, y: 200, width: 40, height: 20), role: "AXCheckBox",
            isInsideWebContent: false, isOnTopAtItsCentre: true, toggleState: .on, handle: nil
        )
    }
    func isNamedElementShown(_ namedElement: KitNamedElement, inApplication bundleIdentifier: String) -> Bool { false }
    func scrollIntoView(_ element: KitFoundElement) async {}
    func pointerLocation() -> CGPoint? { nil }
    func clickWithPointer(at point: CGPoint) async { actions.append("pointer click") }
    func clickWithPointer(at point: CGPoint, style: KitClickStyle) async { actions.append("pointer click") }
    func movePointer(to point: CGPoint) async { actions.append("pointer move") }
    func dragWithPointer(from startPoint: CGPoint, to endPoint: CGPoint) async { actions.append("drag") }
    func pressWithAccessibility(_ element: KitFoundElement) -> Bool {
        actions.append("press")
        return true
    }
    func postKeyCombo(_ comboString: String) async -> Bool {
        actions.append("keys")
        return true
    }
    func typeText(_ text: String, shouldContinue: () -> Bool) async -> Bool {
        actions.append("type")
        return true
    }
    func isBrowserExtensionConnected(fromApplication bundleIdentifier: String) -> Bool { false }
    func areBrowserExtensionUserScriptsAllowed(fromApplication bundleIdentifier: String) async -> Bool { false }
    func pause(seconds: Double) async {}
    func menuItemFacts(path: [String], inApplication bundleIdentifier: String) async -> AccessibilityElementFacts? {
        AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: nil, role: ConsentPolicy.menuItemRole, subrole: nil, title: path.last,
            isSecureTextField: false, isDefaultButton: false, owningApplicationBundleIdentifier: bundleIdentifier
        )
    }
    func chooseMenuItem(path: [String], inApplication bundleIdentifier: String) async -> Bool {
        actions.append("menu")
        return true
    }
}
