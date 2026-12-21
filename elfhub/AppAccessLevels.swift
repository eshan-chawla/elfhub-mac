//
//  AppAccessLevels.swift
//  elfhub
//
//  App levels: how far elfhub may act in each app, set by the user in
//  Settings › Privacy and permissions beside the apps left out of
//  screenshots. Every app is full until the user lowers it, so nothing
//  changes until they set one.
//
//    | Step                                          | Look only | Click | Full |
//    |-----------------------------------------------|-----------|-------|------|
//    | open an app (bring it up to look at)          | yes       | yes   | yes  |
//    | click, double-, triple- or right-click        | no        | yes   | yes  |
//    | scroll, move the pointer                      | no        | yes   | yes  |
//    | press a listed control (press_control)        | no        | yes   | yes  |
//    | open a website (in that browser)              | no        | yes   | yes  |
//    | a View, Window or Help menu item that doesn't |           |       |      |
//    |   send, delete, close, quit or paste          | no        | yes   | yes  |
//    | any other menu item                           | no        | no    | yes  |
//    | type, press keys, set_text, write the         |           |       |      |
//    |   clipboard, paste, drag, click with keys held| no        | no    | yes  |
//
//  Reading (screenshots, read_page, find_control, read_window_text, the
//  clipboard the run copied, wait_until) is never a step, so every level
//  allows it. The app judged is the step's own: the element's app for an
//  element step, the app under the pointer for a pointer step (and where a
//  drag drops), the app the keys go to and the run's app for keys, typing,
//  the clipboard and menus, and the app an open step opens. The strictest
//  of them decides. A step beyond the level is refused in plain words the
//  screen agent passes on; it is enforced in ScreenActionCoordinator and,
//  for kit screen steps, in KitScreenActionExecutor. The Dictate key types
//  the user's own words, so levels never apply to it.
//
//  Kept per Mac in UserDefaults, keyed by bundle identifier; never part of
//  an exported Elf or kit.
//

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// How far elfhub may act in one app.
enum AppAccessLevel: String, CaseIterable, Codable {
    /// Screenshots and reading only: no step at all, except opening the app.
    case lookOnly
    /// Clicks, scrolls, pointer moves, pressing controls, opening a website
    /// and View, Window or Help menu items; no typing, keys or other changes.
    case click
    /// Everything the consent gate allows. The default for every app.
    case full

    /// Ordered from the least allowed to the most.
    var strictnessOrder: Int {
        switch self {
        case .lookOnly: return 0
        case .click: return 1
        case .full: return 2
        }
    }

    /// The level's name in Settings' picker.
    var settingsName: String {
        switch self {
        case .lookOnly: return String(localized: "Look only", comment: "Settings › Privacy: app level that lets Elfs only look.")
        case .click: return String(localized: "Click", comment: "Settings › Privacy: app level that lets Elfs click but not type.")
        case .full: return String(localized: "Full", comment: "Settings › Privacy: app level with no limit.")
        }
    }

    /// The level as said in a sentence: "Notes is set to look only".
    // Not localized: goes into refusals the screen agent's model reads.
    var nameInASentence: String {
        switch self {
        case .lookOnly: return "look only"
        case .click: return "click only"
        case .full: return "full"
        }
    }

    /// What the level still allows, as said after a refusal.
    var whatItAllows: String {
        switch self {
        case .lookOnly: return "only looking is"
        case .click: return "only clicks, scrolls and pressing controls are"
        case .full: return "everything is"
        }
    }

    /// What the level allows, for the screen agent's first message.
    var screenAgentDescription: String {
        switch self {
        case .lookOnly: return "look and read; no clicks, scrolls, keys, typing, menus or controls"
        case .click: return "clicks, scrolls, press_control, opening a website and View, Window or Help menu items; no typing, keys, set_text, clipboard, paste, drags, clicks with keys held or other menus"
        case .full: return "everything"
        }
    }

    func allows(atLeast neededLevel: AppAccessLevel) -> Bool {
        strictnessOrder >= neededLevel.strictnessOrder
    }
}

// MARK: - The rules

/// The pure rules: which level a step needs, which apps it is judged in,
/// and what the agent is told. Unit-tested without any real app.
enum AppAccessLevelPolicy {

    /// The menus a click-level app may use: they change how things are
    /// shown, never the content.
    static let menusThatOnlyChangeTheView: Set<String> = ["view", "window", "help"]

    /// The lowest level at which `action` may run.
    static func minimumLevel(for action: CompanionScreenAction) -> AppAccessLevel {
        switch action {
        // Bringing an app up changes nothing in it, and lets the agent look.
        case .openApplication:
            return .lookOnly
        case .click, .doubleClick, .tripleClick, .rightClick, .scroll, .moveMouse, .pressElement, .openWebsite,
             .scrollBrowserElementIntoView:
            return .click
        case let .chooseMenuItem(path):
            return menuItemOnlyChangesTheView(path) ? .click : .full
        case .type, .key, .setElementText, .writeClipboard, .drag, .withModifierKeys, .fillBrowserField:
            return .full
        }
    }

    static func allows(_ level: AppAccessLevel, _ action: CompanionScreenAction) -> Bool {
        level.allows(atLeast: minimumLevel(for: action))
    }

    /// Items in those menus that change more than the view: reloading a
    /// page (it can send a form again) and Finder's Clean Up (it moves the
    /// icons).
    static let viewMenuItemPrefixesThatChangeMoreThanTheView = ["reload", "force reload", "clean up"]

    /// A View, Window or Help item that doesn't send, delete, close, quit,
    /// buy, submit, paste, reload or clean up.
    static func menuItemOnlyChangesTheView(_ path: [String]) -> Bool {
        guard let menuTitle = path.first, path.count >= 2,
              menusThatOnlyChangeTheView.contains(MenuBarPathResolver.comparableTitle(menuTitle)) else { return false }
        let hasConsequentialEffect = path.contains { ConsentPolicy.sensitiveEffect(forTargetText: $0) != nil }
        let isPaste = ComputerUseClipboardRules.isPaste(.chooseMenuItem(path: path))
        let changesMoreThanTheView = path.dropFirst().contains { itemTitle in
            let comparableItemTitle = MenuBarPathResolver.comparableTitle(itemTitle)
            return viewMenuItemPrefixesThatChangeMoreThanTheView.contains { comparableItemTitle.hasPrefix($0) }
        }
        return !hasConsequentialEffect && !isPaste && !changesMoreThanTheView
    }

    /// The lowest level at which a kit's screen step may run: waits,
    /// checks, reading a toggle and opening an app at every level; a plain
    /// click, a hover and opening an address at click; keys, typing, drags
    /// and clicks with keys held at full.
    static func minimumLevel(forKitRequest request: KitActRequest) -> AppAccessLevel {
        switch request.step {
        case .openApp, .wait, .state, .check, .progress:
            return .lookOnly
        case .click:
            let holdsKeys = !(request.clickStyle?.heldModifierKeys.isEmpty ?? true)
            return holdsKeys ? .full : .click
        case .hover, .openURL:
            return .click
        case .drag, .keys, .type:
            return .full
        // As the screen agent's choose_menu_item: a View, Window or Help item that only changes the view at click.
        case .menu:
            guard let menuPath = request.menuPath else { return .full }
            return menuItemOnlyChangesTheView(menuPath) ? .click : .full
        }
    }

    /// The apps a resolved step is judged in, in order, without repeats.
    static func judgedApplicationBundleIdentifiers(
        of resolvedAction: ResolvedScreenAction,
        runApplicationBundleIdentifier: String?
    ) -> [String] {
        var judgedApplications: [String?]
        switch resolvedAction.action.withoutModifierKeysForLevels {
        case .openApplication, .openWebsite:
            judgedApplications = [resolvedAction.openedApplicationBundleIdentifier ?? resolvedAction.frontmostApplicationBundleIdentifier]
        // A browser step by number is judged in its browser.
        case .pressElement, .setElementText, .fillBrowserField, .scrollBrowserElementIntoView:
            judgedApplications = [resolvedAction.targetElementFacts?.owningApplicationBundleIdentifier
                ?? resolvedAction.frontmostApplicationBundleIdentifier]
        // A pointer step: the element's app, else the app whose window is
        // at the point (never just the app in front: the window under the
        // pointer may be another app's).
        case .click, .doubleClick, .tripleClick, .rightClick, .scroll, .moveMouse:
            judgedApplications = [resolvedAction.targetElementFacts?.owningApplicationBundleIdentifier
                ?? resolvedAction.windowOwnerBundleIdentifierAtTargetPoint]
        case .drag:
            judgedApplications = [
                resolvedAction.targetElementFacts?.owningApplicationBundleIdentifier ?? resolvedAction.windowOwnerBundleIdentifierAtTargetPoint,
                resolvedAction.dragDropTargetElementFacts?.owningApplicationBundleIdentifier ?? resolvedAction.windowOwnerBundleIdentifierAtDragEndPoint,
            ]
        // Keys, typing, the clipboard and menus go to the focused element's
        // app (the app in front), and the run works in its own app: both
        // are judged, the stricter deciding.
        case .type, .key, .writeClipboard, .chooseMenuItem, .withModifierKeys:
            judgedApplications = [
                resolvedAction.targetElementFacts?.owningApplicationBundleIdentifier ?? resolvedAction.frontmostApplicationBundleIdentifier,
                runApplicationBundleIdentifier,
            ]
        }
        var uniqueApplications: [String] = []
        for case let judgedApplication? in judgedApplications
        where !uniqueApplications.contains(where: { $0.caseInsensitiveCompare(judgedApplication) == .orderedSame }) {
            uniqueApplications.append(judgedApplication)
        }
        return uniqueApplications
    }

    /// The lowest level for a resolved step: a click or a pressed control
    /// on a menu item (in the menu bar, a context menu or the Dock's menu)
    /// needs what choosing that item needs, so the Click level's menu limit
    /// can't be passed by clicking the item.
    static func minimumLevel(for resolvedAction: ResolvedScreenAction) -> AppAccessLevel {
        let actionLevel = minimumLevel(for: resolvedAction.action)
        switch resolvedAction.action.withoutModifierKeysForLevels {
        case .click, .doubleClick, .tripleClick, .rightClick, .pressElement:
            guard let targetElementFacts = resolvedAction.targetElementFacts,
                  targetElementFacts.role == ConsentPolicy.menuItemRole else { return actionLevel }
            let menuItemPath = [targetElementFacts.menuBarMenuTitle, targetElementFacts.title].compactMap { $0 }
            let menuItemLevel: AppAccessLevel = menuItemPath.count == 2 && menuItemOnlyChangesTheView(menuItemPath) ? .click : .full
            return menuItemLevel.strictnessOrder > actionLevel.strictnessOrder ? menuItemLevel : actionLevel
        case let .chooseMenuItem(path):
            // The item found in the menu bar, by its real title, when it was read.
            guard let chosenTitle = resolvedAction.chosenMenuItemFacts?.title, let menuTitle = path.first else { return actionLevel }
            let chosenItemLevel: AppAccessLevel = menuItemOnlyChangesTheView([menuTitle, chosenTitle]) ? .click : .full
            return chosenItemLevel.strictnessOrder > actionLevel.strictnessOrder ? chosenItemLevel : actionLevel
        default:
            return actionLevel
        }
    }

    /// Why the step can't run at its apps' levels, or nil when it may.
    static func refusal(
        for resolvedAction: ResolvedScreenAction,
        runApplicationBundleIdentifier: String?,
        levelOfApplication: (String) -> AppAccessLevel,
        applicationName: (String) -> String,
        anyApplicationIsBelowFull: Bool = false
    ) -> String? {
        let neededLevel = minimumLevel(for: resolvedAction)
        let judgedApplications = judgedApplicationBundleIdentifiers(
            of: resolvedAction,
            runApplicationBundleIdentifier: runApplicationBundleIdentifier
        )
        // A pointer step whose app can't be told while some app is lowered:
        // it might be that app.
        if anyApplicationIsBelowFull, isPointerStep(resolvedAction.action),
           pointerStepHasAnUnknownApplication(resolvedAction) {
            return unknownApplicationRefusalText
        }
        let strictestApplication = judgedApplications
            .map { (bundleIdentifier: $0, level: levelOfApplication($0)) }
            .min { $0.level.strictnessOrder < $1.level.strictnessOrder }
        guard let strictestApplication, !strictestApplication.level.allows(atLeast: neededLevel) else { return nil }
        return refusalText(applicationName: applicationName(strictestApplication.bundleIdentifier), level: strictestApplication.level)
    }

    private static func isPointerStep(_ action: CompanionScreenAction) -> Bool {
        switch action.withoutModifierKeysForLevels {
        case .click, .doubleClick, .tripleClick, .rightClick, .scroll, .moveMouse, .drag: return true
        default: return false
        }
    }

    private static func pointerStepHasAnUnknownApplication(_ resolvedAction: ResolvedScreenAction) -> Bool {
        let startApplication = resolvedAction.targetElementFacts?.owningApplicationBundleIdentifier
            ?? resolvedAction.windowOwnerBundleIdentifierAtTargetPoint
        if startApplication == nil { return true }
        if case .drag = resolvedAction.action.withoutModifierKeysForLevels {
            return (resolvedAction.dragDropTargetElementFacts?.owningApplicationBundleIdentifier
                ?? resolvedAction.windowOwnerBundleIdentifierAtDragEndPoint) == nil
        }
        return false
    }

    static let unknownApplicationRefusalText = "elfhub couldn't tell which app is at that spot, and some apps are limited"
        + refusalMarker + " (any app might be one of them)."

    /// The part every level refusal shares, so a kit's repair can tell one
    /// from a failure of the script itself.
    static let refusalMarker = " in Settings, so this step isn't allowed there"

    /// "Notes is set to look only in Settings, so this step isn't allowed there (only looking is)."
    static func refusalText(applicationName: String, level: AppAccessLevel) -> String {
        "\(applicationName) is set to \(level.nameInASentence)\(refusalMarker) (\(level.whatItAllows))."
    }

    static func isLevelRefusal(_ text: String) -> Bool {
        text.contains(refusalMarker)
    }

    /// Added after a refusal in a screen agent's run: it explains, it
    /// doesn't look for a way round.
    static let screenAgentAdvice = "don't try another way round it: report back what the user would need to do or change."

    /// The line the screen agent's first message carries when any app is
    /// below full; nil when none is, so the message stays as it was.
    static func screenAgentPromptLine(limitedApplications: [(name: String, level: AppAccessLevel)]) -> String? {
        guard !limitedApplications.isEmpty else { return nil }
        let applicationLines = limitedApplications.map { limitedApplication in
            "\(limitedApplication.name): \(limitedApplication.level.nameInASentence) (\(limitedApplication.level.screenAgentDescription))"
        }
        return "app levels the user set in Settings: " + applicationLines.joined(separator: "; ")
            + "; every other app: full. a step beyond an app's level is refused; " + screenAgentAdvice
    }
}

private extension CompanionScreenAction {
    /// Keys held around a click are judged as their own kind (they need
    /// full); only the bare step decides which apps are judged.
    var withoutModifierKeysForLevels: CompanionScreenAction {
        if case let .withModifierKeys(_, innerAction) = self { return innerAction.withoutModifierKeysForLevels }
        return self
    }
}

// MARK: - The store

/// The user's levels, per Mac. Apps at full aren't stored.
@MainActor
final class AppAccessLevelStore: ObservableObject {
    static let shared = AppAccessLevelStore()

    private static let levelsKey = "appAccessLevelsByBundleIdentifier"

    let preferences: UserDefaults
    @Published private(set) var levelsByBundleIdentifier: [String: AppAccessLevel]

    /// `preferences` is the user's own; tests pass a throwaway suite.
    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        let storedLevels = preferences.dictionary(forKey: Self.levelsKey) as? [String: String] ?? [:]
        levelsByBundleIdentifier = storedLevels.compactMapValues(AppAccessLevel.init(rawValue:))
    }

    /// Full unless the user set the app lower (bundle ids compare without
    /// case). A web app (a Chromium browser's `….app.…`, Safari's
    /// `com.apple.Safari.WebApp.…`) has its browser's level unless it was
    /// set itself.
    func level(forBundleIdentifier bundleIdentifier: String?) -> AppAccessLevel {
        guard let bundleIdentifier else { return .full }
        if let ownLevel = storedLevel(forBundleIdentifier: bundleIdentifier) { return ownLevel }
        if let browserBundleIdentifier = Self.browserBundleIdentifier(ofWebApp: bundleIdentifier) {
            return storedLevel(forBundleIdentifier: browserBundleIdentifier) ?? .full
        }
        return .full
    }

    private func storedLevel(forBundleIdentifier bundleIdentifier: String) -> AppAccessLevel? {
        levelsByBundleIdentifier.first { storedBundleIdentifier, _ in
            storedBundleIdentifier.caseInsensitiveCompare(bundleIdentifier) == .orderedSame
        }?.value
    }

    /// The browser a web app belongs to, or nil for an ordinary app.
    static func browserBundleIdentifier(ofWebApp bundleIdentifier: String) -> String? {
        let lowercasedIdentifier = bundleIdentifier.lowercased()
        if lowercasedIdentifier.hasPrefix("com.apple.safari.webapp.") { return "com.apple.Safari" }
        // Chrome, Edge, Brave and other Chromium browsers: "<browser id>.app.<app id>".
        guard let appMarkerRange = bundleIdentifier.range(of: ".app.", options: .caseInsensitive),
              appMarkerRange.upperBound < bundleIdentifier.endIndex else { return nil }
        let browserBundleIdentifier = String(bundleIdentifier[..<appMarkerRange.lowerBound])
        return AccessibilityElementLocator.isBrowser(bundleIdentifier: browserBundleIdentifier) ? browserBundleIdentifier : nil
    }

    func setLevel(_ level: AppAccessLevel, forBundleIdentifier bundleIdentifier: String) {
        let matchingStoredIdentifiers = levelsByBundleIdentifier.keys.filter {
            $0.caseInsensitiveCompare(bundleIdentifier) == .orderedSame
        }
        for matchingStoredIdentifier in matchingStoredIdentifiers {
            levelsByBundleIdentifier.removeValue(forKey: matchingStoredIdentifier)
        }
        // Full is the default, so it isn't stored; a web app's full is
        // stored, since it would otherwise take its browser's level.
        if level != .full || Self.browserBundleIdentifier(ofWebApp: bundleIdentifier) != nil {
            levelsByBundleIdentifier[bundleIdentifier] = level
        }
        preferences.set(levelsByBundleIdentifier.mapValues(\.rawValue), forKey: Self.levelsKey)
    }

    /// The apps below full, sorted by bundle identifier.
    var limitedApplications: [(bundleIdentifier: String, level: AppAccessLevel)] {
        levelsByBundleIdentifier
            .filter { $0.value != .full }
            .map { (bundleIdentifier: $0.key, level: $0.value) }
            .sorted { $0.bundleIdentifier < $1.bundleIdentifier }
    }

    /// The screen agent's line for this Mac's levels, or nil when every app is full.
    func screenAgentPromptLine() -> String? {
        AppAccessLevelPolicy.screenAgentPromptLine(limitedApplications: limitedApplications.map { limitedApplication in
            (name: ScreenCapturePrivacyBlocklist.displayName(forBundleIdentifier: limitedApplication.bundleIdentifier), level: limitedApplication.level)
        })
    }
}

// MARK: - Settings UI

/// Settings › Privacy and permissions: the apps the user set below full,
/// each with its level, and a button to choose another app.
struct AppAccessLevelEditor: View {
    @ObservedObject var appAccessLevelStore: AppAccessLevelStore
    /// Why the last app chosen wasn't added, shown under the button.
    @State private var chosenApplicationNotAddedMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                SettingsInfoLine(info: String(
                    localized: "Look only: elfhub can see the app but never clicks, types or chooses a menu there. Click: clicks, scrolls and buttons, but no typing, keys, drags or menus that change things. Full: anything you allow when it asks. Kit commands follow these levels: a page command that presses or changes its page needs its browser at Full, and one that only reads runs at any level. The Dictate key types your own words anywhere.",
                    comment: "Settings › Privacy: ⓘ text of App levels."
                )) {
                    Text("App levels")
                        .font(SettingsRowMetrics.titleFont(usesSettingsListStyle: true))
                        .foregroundColor(SettingsRowMetrics.titleColor(usesSettingsListStyle: true))
                }
                Text("How far Elfs may act in an app. Every other app is Full.")
                    .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: true))
                    .foregroundColor(SettingsRowMetrics.detailColor(usesSettingsListStyle: true))
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(appAccessLevelStore.limitedApplications, id: \.bundleIdentifier) { limitedApplication in
                HStack(spacing: 8) {
                    Image(systemName: limitedApplication.level == .lookOnly ? "eye" : "cursorarrow.click")
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.textTertiary)
                        .frame(width: 16)

                    Text(ScreenCapturePrivacyBlocklist.displayName(forBundleIdentifier: limitedApplication.bundleIdentifier))
                        .font(DS.Typography.interface(size: 12, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)

                    Spacer()

                    Picker("", selection: Binding(
                        get: { appAccessLevelStore.level(forBundleIdentifier: limitedApplication.bundleIdentifier) },
                        set: { appAccessLevelStore.setLevel($0, forBundleIdentifier: limitedApplication.bundleIdentifier) }
                    )) {
                        ForEach(AppAccessLevel.allCases, id: \.self) { level in
                            Text(level.settingsName).tag(level)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .pointerCursor()
                    .accessibilityLabel("Level for \(ScreenCapturePrivacyBlocklist.displayName(forBundleIdentifier: limitedApplication.bundleIdentifier))")
                }
                .padding(.vertical, 2)
            }

            Button(action: presentChooseAppPanel) {
                HStack(spacing: 6) {
                    Image(systemName: "plus.circle")
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                    Text("Set an app's level…")
                        .font(DS.Typography.interface(size: 12, weight: .medium))
                }
                .foregroundColor(DS.Colors.textSecondary)
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .padding(.top, 4)

            if let chosenApplicationNotAddedMessage {
                Text(chosenApplicationNotAddedMessage)
                    .font(SettingsRowMetrics.detailFont(usesSettingsListStyle: true))
                    .foregroundColor(SettingsRowMetrics.detailColor(usesSettingsListStyle: true))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 10)
    }

    static func noBundleIdentifierMessage(applicationName: String) -> String {
        String(
            localized: "\(applicationName) has no app identifier, so it can't get a level.",
            comment: "Settings › Privacy: why a chosen app wasn't added to App levels."
        )
    }

    static func alreadyListedMessage(applicationName: String) -> String {
        String(
            localized: "\(applicationName) is already listed; change its level above.",
            comment: "Settings › Privacy: chosen app is already in App levels."
        )
    }

    /// Adds the chosen app at Look only, the strictest; returns why it
    /// wasn't added (no bundle id, or already listed), or nil.
    static func addChosenApplication(bundleIdentifier: String?, applicationName: String, to appAccessLevelStore: AppAccessLevelStore) -> String? {
        guard let bundleIdentifier else { return noBundleIdentifierMessage(applicationName: applicationName) }
        let isAlreadyListed = appAccessLevelStore.levelsByBundleIdentifier.keys.contains {
            $0.caseInsensitiveCompare(bundleIdentifier) == .orderedSame
        }
        guard !isAlreadyListed else { return alreadyListedMessage(applicationName: applicationName) }
        appAccessLevelStore.setLevel(.lookOnly, forBundleIdentifier: bundleIdentifier)
        return nil
    }

    /// Lets the user pick any .app; it starts at Look only, the strictest,
    /// and its picker raises it.
    private func presentChooseAppPanel() {
        let openPanel = NSOpenPanel()
        openPanel.title = String(
            localized: "Choose an app to set its level",
            comment: "Settings › Privacy: title of the app chooser for App levels."
        )
        openPanel.directoryURL = URL(fileURLWithPath: "/Applications")
        openPanel.allowedContentTypes = [.applicationBundle]
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false

        guard openPanel.runModal() == .OK, let selectedApplicationURL = openPanel.url else { return }
        let selectedApplicationName = FileManager.default.displayName(atPath: selectedApplicationURL.path)
            .replacingOccurrences(of: ".app", with: "")
        chosenApplicationNotAddedMessage = Self.addChosenApplication(
            bundleIdentifier: Bundle(url: selectedApplicationURL)?.bundleIdentifier,
            applicationName: selectedApplicationName,
            to: appAccessLevelStore
        )
    }
}


/// The app whose window is at a point, from the window list.
nonisolated enum WindowOwnerAtPoint {
    struct WindowListEntry: Equatable {
        let ownerProcessIdentifier: pid_t
        let bounds: CGRect
        let alpha: Double
        /// The window's layer: 0 for apps' ordinary windows; the Dock, the
        /// menu bar, status items, notifications and floating panels sit on
        /// higher ones.
        var layer: Int = 0
    }

    /// The owner of the frontmost visible window holding the point (the
    /// list is front to back), never elfhub's own (its overlay covers every
    /// screen and lets clicks through). Only an app's ordinary window
    /// (layer 0) counts: when the topmost one there is on another layer (the
    /// Dock, the menu bar, a notification, a floating panel), the app the
    /// step reaches can't be told, and nil is returned.
    static func owningProcess(at coreGraphicsPoint: CGPoint, in windows: [WindowListEntry], ownProcessIdentifier: pid_t) -> pid_t? {
        let topmostWindowAtThePoint = windows.first { window in
            window.ownerProcessIdentifier != ownProcessIdentifier && window.alpha > 0 && window.bounds.contains(coreGraphicsPoint)
        }
        guard let topmostWindowAtThePoint, topmostWindowAtThePoint.layer == 0 else { return nil }
        return topmostWindowAtThePoint.ownerProcessIdentifier
    }

    /// CGWindowListCopyWindowInfo's dictionaries as entries, in order.
    static func entries(fromWindowInfo windowInfo: [[String: Any]]) -> [WindowListEntry] {
        windowInfo.compactMap { windowDictionary in
            guard let ownerProcessIdentifier = (windowDictionary[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
                    ?? (windowDictionary[kCGWindowOwnerPID as String] as? Int).map(pid_t.init),
                  let boundsDictionary = windowDictionary[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary) else { return nil }
            let alpha = (windowDictionary[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            let layer = (windowDictionary[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            return WindowListEntry(ownerProcessIdentifier: ownerProcessIdentifier, bounds: bounds, alpha: alpha, layer: layer)
        }
    }

    /// The bundle id of the app whose window is at the point now, or nil.
    @MainActor
    static func bundleIdentifier(atCoreGraphicsGlobalPoint coreGraphicsPoint: CGPoint) -> String? {
        guard let windowInfo = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let owningProcess = owningProcess(
                  at: coreGraphicsPoint,
                  in: entries(fromWindowInfo: windowInfo),
                  ownProcessIdentifier: ProcessInfo.processInfo.processIdentifier
              ) else { return nil }
        return NSRunningApplication(processIdentifier: owningProcess)?.bundleIdentifier
    }
}
