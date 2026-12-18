//
//  AppAccessLevelTargetTests.swift
//  elfhubTests
//
//  The A1 review's fixes to app levels: a click or a pressed control on a
//  menu item is judged like choosing that menu item (a click-level app may
//  use only View, Window and Help items that change the view, and Reload
//  Page or Clean Up don't count); a pointer step with no element read at
//  its point is judged in the app whose window is there, and refused while
//  any app is lowered when that can't be found; web apps inherit their
//  browser's level unless set themselves.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct AppAccessLevelTargetTests {

    private static let notes = "com.apple.Notes"
    private static let safari = "com.apple.Safari"
    private static let point = CGPoint(x: 10, y: 10)
    private static let click = CompanionScreenAction.click(screenshotPixel: point, label: nil, screenNumber: nil)

    private static func menuItem(_ title: String, menuBarMenuTitle: String?, in bundleIdentifier: String = notes) -> AccessibilityElementFacts {
        var facts = AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: CGRect(x: 0, y: 0, width: 120, height: 20),
            role: "AXMenuItem",
            subrole: nil,
            title: title,
            isSecureTextField: false,
            isDefaultButton: false,
            owningApplicationBundleIdentifier: bundleIdentifier
        )
        facts.menuBarMenuTitle = menuBarMenuTitle
        return facts
    }

    private static func resolved(
        _ action: CompanionScreenAction,
        target: AccessibilityElementFacts? = nil,
        frontmost: String? = notes,
        windowOwnerAtTargetPoint: String? = nil
    ) -> ResolvedScreenAction {
        var resolvedAction = ResolvedScreenAction(
            action: action,
            coreGraphicsTargetPoint: point,
            appKitTargetPoint: point,
            displayFrame: nil,
            targetElementFacts: target,
            frontmostApplicationBundleIdentifier: frontmost,
            consentDecision: .proceedWithPreview,
            consequentialEffect: nil
        )
        resolvedAction.windowOwnerBundleIdentifierAtTargetPoint = windowOwnerAtTargetPoint
        return resolvedAction
    }

    // MARK: - Ruling 5: menu items clicked or pressed

    @Test func aClickOnAMenuItemIsJudgedLikeChoosingIt() {
        let pointerAndElementSteps: [CompanionScreenAction] = [
            Self.click,
            .doubleClick(screenshotPixel: Self.point, label: nil, screenNumber: nil),
            .pressElement(identifier: "c1", title: nil),
        ]
        for step in pointerAndElementSteps {
            // An app's own menus that change content, a context menu, the Dock's menu: full.
            #expect(AppAccessLevelPolicy.minimumLevel(for: Self.resolved(step, target: Self.menuItem("Delete Note", menuBarMenuTitle: "File"))) == .full, "\(step)")
            #expect(AppAccessLevelPolicy.minimumLevel(for: Self.resolved(step, target: Self.menuItem("Delete", menuBarMenuTitle: nil))) == .full, "\(step)")
            #expect(AppAccessLevelPolicy.minimumLevel(for: Self.resolved(step, target: Self.menuItem("Options", menuBarMenuTitle: nil, in: "com.apple.dock"))) == .full, "\(step)")
            // View, Window and Help items that only change the view: click.
            #expect(AppAccessLevelPolicy.minimumLevel(for: Self.resolved(step, target: Self.menuItem("Zoom In", menuBarMenuTitle: "View"))) == .click, "\(step)")
            #expect(AppAccessLevelPolicy.minimumLevel(for: Self.resolved(step, target: Self.menuItem("Minimize", menuBarMenuTitle: "Window"))) == .click, "\(step)")
            // A plain button stays at click.
            var button = Self.menuItem("Archive", menuBarMenuTitle: nil)
            button = AccessibilityElementFacts(
                frameInCoreGraphicsGlobalCoordinates: button.frameInCoreGraphicsGlobalCoordinates, role: "AXButton", subrole: nil,
                title: "Archive", isSecureTextField: false, isDefaultButton: false, owningApplicationBundleIdentifier: Self.notes
            )
            #expect(AppAccessLevelPolicy.minimumLevel(for: Self.resolved(step, target: button)) == .click, "\(step)")
        }
        let clickLevelRefusal = AppAccessLevelPolicy.refusal(
            for: Self.resolved(Self.click, target: Self.menuItem("Delete Note", menuBarMenuTitle: "File")),
            runApplicationBundleIdentifier: nil,
            levelOfApplication: { _ in .click },
            applicationName: { _ in "Notes" }
        )
        #expect(clickLevelRefusal?.hasPrefix("Notes is set to click only") == true)
    }

    @Test func reloadPageAndCleanUpChangeMoreThanTheView() {
        #expect(AppAccessLevelPolicy.minimumLevel(for: .chooseMenuItem(path: ["View", "Reload Page"])) == .full)
        #expect(AppAccessLevelPolicy.minimumLevel(for: .chooseMenuItem(path: ["View", "Clean Up"])) == .full)
        #expect(AppAccessLevelPolicy.minimumLevel(for: .chooseMenuItem(path: ["View", "Clean Up By", "Name"])) == .full)
        #expect(AppAccessLevelPolicy.minimumLevel(for: Self.resolved(Self.click, target: Self.menuItem("Reload Page", menuBarMenuTitle: "View", in: Self.safari))) == .full)
        #expect(AppAccessLevelPolicy.minimumLevel(for: .chooseMenuItem(path: ["View", "Show Sidebar"])) == .click)
    }

    // MARK: - Ruling 7: the window at the point

    @Test func aPointerStepWithNoElementReadIsJudgedInTheWindowsApp() {
        // Nothing read at the point: the app whose window is there, not the app in front.
        #expect(AppAccessLevelPolicy.judgedApplicationBundleIdentifiers(
            of: Self.resolved(Self.click, frontmost: Self.safari, windowOwnerAtTargetPoint: Self.notes),
            runApplicationBundleIdentifier: nil
        ) == [Self.notes])
        let levels: [String: AppAccessLevel] = [Self.notes: .lookOnly]
        func refusal(_ resolvedAction: ResolvedScreenAction, anyApplicationIsBelowFull: Bool = true) -> String? {
            AppAccessLevelPolicy.refusal(
                for: resolvedAction,
                runApplicationBundleIdentifier: nil,
                levelOfApplication: { levels[$0] ?? .full },
                applicationName: { $0 == Self.notes ? "Notes" : "Safari" },
                anyApplicationIsBelowFull: anyApplicationIsBelowFull
            )
        }
        #expect(refusal(Self.resolved(Self.click, frontmost: Self.safari, windowOwnerAtTargetPoint: Self.notes))?.hasPrefix("Notes is set to look only") == true)
        // Neither an element nor a window found while an app is lowered: refused.
        let unknownRefusal = refusal(Self.resolved(Self.click, frontmost: Self.safari, windowOwnerAtTargetPoint: nil))
        #expect(unknownRefusal != nil)
        #expect(AppAccessLevelPolicy.isLevelRefusal(unknownRefusal ?? ""))
        // Every app full: nothing to refuse.
        #expect(refusal(Self.resolved(Self.click, frontmost: Self.safari, windowOwnerAtTargetPoint: nil), anyApplicationIsBelowFull: false) == nil)
    }

    @Test func theWindowAtAPointIsTheFrontmostOneHoldingIt() {
        let ownProcess: pid_t = 900
        let windows: [WindowOwnerAtPoint.WindowListEntry] = [
            // elfhub's own overlay covers everything and is skipped.
            .init(ownerProcessIdentifier: ownProcess, bounds: CGRect(x: 0, y: 0, width: 2000, height: 2000), alpha: 1),
            // An invisible window is skipped.
            .init(ownerProcessIdentifier: 501, bounds: CGRect(x: 0, y: 0, width: 500, height: 500), alpha: 0),
            .init(ownerProcessIdentifier: 502, bounds: CGRect(x: 0, y: 0, width: 300, height: 300), alpha: 1),
            .init(ownerProcessIdentifier: 503, bounds: CGRect(x: 0, y: 0, width: 800, height: 800), alpha: 1),
        ]
        #expect(WindowOwnerAtPoint.owningProcess(at: CGPoint(x: 100, y: 100), in: windows, ownProcessIdentifier: ownProcess) == 502)
        #expect(WindowOwnerAtPoint.owningProcess(at: CGPoint(x: 600, y: 600), in: windows, ownProcessIdentifier: ownProcess) == 503)
        #expect(WindowOwnerAtPoint.owningProcess(at: CGPoint(x: 1500, y: 1500), in: windows, ownProcessIdentifier: ownProcess) == nil)
        let windowInfo: [[String: Any]] = [[
            kCGWindowOwnerPID as String: 502,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: ["X": 10.0, "Y": 20.0, "Width": 30.0, "Height": 40.0],
        ]]
        #expect(WindowOwnerAtPoint.entries(fromWindowInfo: windowInfo) == [
            .init(ownerProcessIdentifier: 502, bounds: CGRect(x: 10, y: 20, width: 30, height: 40), alpha: 1),
        ])
    }

    /// Only apps' own windows (layer 0) say whose the point is: the Dock, the
    /// menu bar, a notification or a floating panel on top of it means the
    /// app can't be told, which is refused while any app is lowered.
    @Test func aWindowAboveTheAppsLayerAtThePointLeavesTheAppUnknown() {
        let ownProcess: pid_t = 900
        let windows: [WindowOwnerAtPoint.WindowListEntry] = [
            .init(ownerProcessIdentifier: ownProcess, bounds: CGRect(x: 0, y: 0, width: 2000, height: 2000), alpha: 1, layer: 25),
            // The Dock along the bottom, on its own layer.
            .init(ownerProcessIdentifier: 610, bounds: CGRect(x: 0, y: 800, width: 1440, height: 100), alpha: 1, layer: 20),
            .init(ownerProcessIdentifier: 502, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), alpha: 1, layer: 0),
        ]
        #expect(WindowOwnerAtPoint.owningProcess(at: CGPoint(x: 100, y: 100), in: windows, ownProcessIdentifier: ownProcess) == 502)
        // Over the Dock: not Notes beneath it, and not the Dock either.
        #expect(WindowOwnerAtPoint.owningProcess(at: CGPoint(x: 100, y: 850), in: windows, ownProcessIdentifier: ownProcess) == nil)
        let windowInfo: [[String: Any]] = [[
            kCGWindowOwnerPID as String: 610,
            kCGWindowAlpha as String: 1.0,
            kCGWindowLayer as String: 20,
            kCGWindowBounds as String: ["X": 0.0, "Y": 800.0, "Width": 1440.0, "Height": 100.0],
        ]]
        #expect(WindowOwnerAtPoint.entries(fromWindowInfo: windowInfo).first?.layer == 20)
    }

    // MARK: - Web apps

    @Test func webAppsInheritTheirBrowsersLevelUnlessSetThemselves() {
        let suiteName = "elfhub-tests-app-access-levels-\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suiteName) ?? UserDefaults()
        defer { preferences.removePersistentDomain(forName: suiteName) }
        let store = AppAccessLevelStore(preferences: preferences)
        store.setLevel(.lookOnly, forBundleIdentifier: "com.google.Chrome")
        store.setLevel(.click, forBundleIdentifier: Self.safari)
        #expect(store.level(forBundleIdentifier: "com.google.Chrome.app.abcdefghijklmnop") == .lookOnly)
        #expect(store.level(forBundleIdentifier: "com.apple.Safari.WebApp.3F2A1B4C-0000-0000-0000-000000000000") == .click)
        store.setLevel(.full, forBundleIdentifier: "com.google.Chrome.app.ownlevel")
        // Full is the default, so a web app set to full itself is stored as its own choice.
        #expect(store.level(forBundleIdentifier: "com.google.Chrome.app.ownlevel") == .full)
        store.setLevel(.click, forBundleIdentifier: "com.google.Chrome.app.clicky")
        #expect(store.level(forBundleIdentifier: "com.google.Chrome.app.clicky") == .click)
        // An ordinary app with ".app" in its id isn't a web app.
        #expect(store.level(forBundleIdentifier: "com.example.app") == .full)
    }
}
