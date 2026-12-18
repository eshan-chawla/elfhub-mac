//
//  MenuBarPathResolver.swift
//  elfhub
//
//  choose_menu_item: the screen agent names a menu command by its path
//  ("File > Export To > PDF…") instead of opening menus and hunting for
//  small items in screenshots. The path is found in the front app's menu
//  bar through Accessibility (titles matched ignoring case and a trailing
//  "…"), and the item is pressed with Accessibility: the pointer never
//  moves and no key is pressed.
//
//  It is a screen action like any other: it goes through the consent gate
//  (a "Delete" or "Send" item asks like a button of that name would), and
//  never runs in elfhub's own menus or an app kept private. Before the
//  step, a path that isn't there, or is greyed out, is answered without a
//  step, with the titles that are there (fenced: they're screen text).
//
//  `MenuBarNode` is the seam: the pure parts are unit-tested on fake menus.
//

import AppKit
import ApplicationServices
import Foundation

/// A menu bar, menu or menu item: its title, whether it can be chosen,
/// what it holds (a menu bar its menus, a menu item its submenu's items).
nonisolated protocol MenuBarNode: AnyObject {
    var title: String { get }
    var isEnabled: Bool { get }
    var children: [MenuBarNode] { get }
    /// Presses it with Accessibility; true when the app took the press.
    func press() -> Bool
    /// Its keyboard shortcut in canonical form ("cmd+q"), or nil.
    var menuItemShortcut: String? { get }
}

extension MenuBarNode {
    var menuItemShortcut: String? { nil }
}

nonisolated enum MenuItemResolution {
    case found(MenuBarNode)
    /// The item (or a menu on its way) is greyed out.
    case disabled(title: String)
    /// No item at this level has `missingTitle`; `available` are the
    /// titles that are there.
    case notFound(missingTitle: String, available: [String])
    /// The path ends at a submenu, not a command; `available` is what it holds.
    case endsAtASubmenu(title: String, available: [String])
}

nonisolated enum MenuBarPathResolver {
    static let maximumPathLevels = 6

    /// "File > Export To > PDF…" (or with ›) as its titles; nil when it
    /// isn't at least a menu and an item, or is too deep.
    static func pathTitles(from pathText: String) -> [String]? {
        let titles = pathText
            .components(separatedBy: CharacterSet(charactersIn: ">›"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard titles.count >= 2, titles.count <= maximumPathLevels else { return nil }
        return titles
    }

    /// A title as it's compared: lowercased, spaces collapsed, without a
    /// trailing "…" or "...".
    static func comparableTitle(_ title: String) -> String {
        var comparable = title.lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        while comparable.hasSuffix("…") || comparable.hasSuffix(".") {
            comparable.removeLast()
        }
        return comparable.trimmingCharacters(in: .whitespaces)
    }

    static func resolve(path: [String], in menuBar: MenuBarNode) -> MenuItemResolution {
        var currentNode = menuBar
        for wantedTitle in path {
            let levelItems = currentNode.children
            let comparableWantedTitle = comparableTitle(wantedTitle)
            guard let matchingNode = levelItems.first(where: { comparableTitle($0.title) == comparableWantedTitle }) else {
                return .notFound(missingTitle: wantedTitle, available: availableTitles(in: levelItems))
            }
            guard matchingNode.isEnabled else {
                return .disabled(title: matchingNode.title)
            }
            currentNode = matchingNode
        }
        let itemsInside = currentNode.children
        if !itemsInside.isEmpty {
            return .endsAtASubmenu(title: currentNode.title, available: availableTitles(in: itemsInside))
        }
        return .found(currentNode)
    }

    /// Chooses the item at `path`: presses only the item itself, so no menu
    /// opens and the pointer never moves.
    static func choose(path: [String], in menuBar: MenuBarNode) -> Bool {
        guard case let .found(itemNode) = resolve(path: path, in: menuBar) else { return false }
        return itemNode.press()
    }

    /// The item at `path` as consent judges it: its title, its shortcut,
    /// and whether its menu is the menu bar's first (the Apple menu,
    /// whatever its title); nil when the path doesn't end at an item.
    static func chosenMenuItemFacts(path: [String], in menuBar: MenuBarNode, owningApplicationBundleIdentifier: String? = nil) -> AccessibilityElementFacts? {
        guard case let .found(itemNode) = resolve(path: path, in: menuBar), let menuTitle = path.first else { return nil }
        let topMenus = menuBar.children
        let comparableMenuTitle = comparableTitle(menuTitle)
        let topMenuIndex = topMenus.firstIndex { comparableTitle($0.title) == comparableMenuTitle }
        var facts = AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: nil,
            role: ConsentPolicy.menuItemRole,
            subrole: nil,
            title: itemNode.title,
            isSecureTextField: false,
            isDefaultButton: false,
            owningApplicationBundleIdentifier: owningApplicationBundleIdentifier
        )
        facts.menuItemShortcut = itemNode.menuItemShortcut
        facts.isInTheAppleMenu = topMenuIndex == 0
        facts.menuBarMenuTitle = topMenuIndex.map { topMenus[$0].title }
        return facts
    }

    private static func availableTitles(in levelItems: [MenuBarNode]) -> [String] {
        var seenTitles: Set<String> = []
        return levelItems.compactMap { levelItem in
            let trimmedTitle = levelItem.title.trimmingCharacters(in: .whitespacesAndNewlines)
            // Separators have no title.
            guard !trimmedTitle.isEmpty, seenTitles.insert(trimmedTitle).inserted else { return nil }
            return trimmedTitle
        }
    }
}

@MainActor
extension MenuBarPathResolver {
    /// In a browser, menus that open sites (History, Bookmarks or
    /// Favorites, and reopening a closed tab or window) are refused: a site
    /// the user didn't name is opened only through open_website, which asks.
    static func browserMenuRefusal(for path: [String], isBrowser: Bool) -> String? {
        guard isBrowser, let topMenuTitle = path.first else { return nil }
        let normalizedTopMenuTitle = ComputerUseClipboardRules.normalizedMenuTitle(topMenuTitle)
        let normalizedItemTitle = path.last.map(ComputerUseClipboardRules.normalizedMenuTitle) ?? ""
        let opensSites = ["history", "bookmarks", "favorites", "favourites"].contains(normalizedTopMenuTitle)
            || normalizedItemTitle.hasPrefix("reopen")
        guard opensSites else { return nil }
        return "in a browser, that menu opens websites, so it isn't used. to go to a site, call open_website with its address (it asks the user first when they didn't name it)."
    }

    // MARK: What the model is told before a step

    /// Why the path can't be chosen, for the model, or nil when it can.
    /// Titles are screen text: cleaned, masked when masking is on, fenced.
    /// In a browser the titles aren't listed (History and Bookmarks name
    /// the pages the user visited).
    static func refusalText(
        for resolution: MenuItemResolution,
        listsAvailableTitles: Bool,
        hidesPersonalNumbers: Bool,
        fenceMarker: String = UntrustedContentFence.makeMarker()
    ) -> String? {
        func cleaned(_ title: String) -> String {
            AccessibilitySnapshotFormatter.cleanedScreenText(title, hidesPersonalNumbers: hidesPersonalNumbers)
        }
        func listing(_ titles: [String], describedAs description: String) -> String {
            guard listsAvailableTitles, !titles.isEmpty else { return "" }
            let listedTitles = titles.prefix(60).map(cleaned).joined(separator: "\n")
            return " " + UntrustedContentFence.fenced(listedTitles, describedAs: description, marker: fenceMarker)
        }
        switch resolution {
        case .found:
            return nil
        case let .disabled(title):
            return "“\(cleaned(title))” is greyed out in that app's menu right now, so it can't be chosen (something may need to be selected first)."
        case let .notFound(missingTitle, available):
            return "there's no “\(cleaned(missingTitle))” there in the menu bar of the app in front."
                + listing(available, describedAs: "what is there")
        case let .endsAtASubmenu(title, available):
            return "“\(cleaned(title))” opens a submenu; name one of its items."
                + listing(available, describedAs: "its items")
        }
    }
}

// MARK: - The real menu bar

/// A menu bar element of a running app, read through Accessibility.
nonisolated final class AccessibilityMenuBarNode: MenuBarNode {
    private let element: AXUIElement

    init(element: AXUIElement) {
        self.element = element
    }

    /// The menu bar of the app with `processIdentifier`, or nil.
    static func menuBar(ofApplicationWithProcessIdentifier processIdentifier: pid_t) -> AccessibilityMenuBarNode? {
        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(applicationElement, AccessibilityElementLocator.messagingTimeoutInSeconds)
        var menuBarReference: CFTypeRef?
        guard AXUIElementCopyAttributeValue(applicationElement, kAXMenuBarAttribute as CFString, &menuBarReference) == .success,
              let menuBarReference, CFGetTypeID(menuBarReference) == AXUIElementGetTypeID() else { return nil }
        return AccessibilityMenuBarNode(element: menuBarReference as! AXUIElement)
    }

    var title: String {
        stringAttribute(kAXTitleAttribute) ?? ""
    }

    var isEnabled: Bool {
        var enabledReference: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabledReference) == .success else { return true }
        return (enabledReference as? Bool) ?? true
    }

    var children: [MenuBarNode] {
        let directChildren = childElements(of: element)
        // A menu bar item or a menu item holds its items inside one AXMenu.
        if directChildren.count == 1, roleOf(directChildren[0]) == (kAXMenuRole as String) {
            return childElements(of: directChildren[0]).map { AccessibilityMenuBarNode(element: $0) }
        }
        return directChildren.map { AccessibilityMenuBarNode(element: $0) }
    }

    func press() -> Bool {
        AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    var menuItemShortcut: String? {
        MenuItemShortcut.canonicalCombo(
            commandCharacter: stringAttribute(kAXMenuItemCmdCharAttribute),
            modifiers: numberAttribute(kAXMenuItemCmdModifiersAttribute),
            glyph: numberAttribute(kAXMenuItemCmdGlyphAttribute)
        )
    }

    private func numberAttribute(_ attributeName: String) -> Int? {
        var valueReference: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &valueReference) == .success else { return nil }
        return (valueReference as? NSNumber)?.intValue
    }

    private func stringAttribute(_ attributeName: String) -> String? {
        var valueReference: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &valueReference) == .success else { return nil }
        return valueReference as? String
    }

    private func childElements(of parentElement: AXUIElement) -> [AXUIElement] {
        var childrenReference: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parentElement, kAXChildrenAttribute as CFString, &childrenReference) == .success,
              let childArray = childrenReference as? [AnyObject] else { return [] }
        return childArray.compactMap { childObject in
            CFGetTypeID(childObject) == AXUIElementGetTypeID() ? (childObject as! AXUIElement) : nil
        }
    }

    private func roleOf(_ childElement: AXUIElement) -> String? {
        var roleReference: CFTypeRef?
        guard AXUIElementCopyAttributeValue(childElement, kAXRoleAttribute as CFString, &roleReference) == .success else { return nil }
        return roleReference as? String
    }
}

enum MenuBarCommandPerformer {
    /// The front app's menu bar, when it may be used: not elfhub's own, not
    /// an app kept private. Nil otherwise (or without Accessibility).
    @MainActor
    static func frontmostMenuBarProcess() -> (processIdentifier: pid_t, isBrowser: Bool)? {
        guard AXIsProcessTrusted(), let frontmostApplication = NSWorkspace.shared.frontmostApplication,
              frontmostApplication.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !ScreenCapturePrivacyBlocklist.shared.isBlocked(bundleIdentifier: frontmostApplication.bundleIdentifier) else { return nil }
        return (frontmostApplication.processIdentifier, AccessibilityElementLocator.isBrowser(bundleIdentifier: frontmostApplication.bundleIdentifier))
    }

    /// How `path` resolves in the front app's menu bar, off the main thread.
    @MainActor
    static func resolveInFrontmostApplication(path: [String]) async -> (resolution: MenuItemResolution, isBrowser: Bool)? {
        guard let frontmostProcess = frontmostMenuBarProcess() else { return nil }
        let resolution = await Task.detached(priority: .userInitiated) { () -> MenuItemResolution? in
            guard let menuBar = AccessibilityMenuBarNode.menuBar(ofApplicationWithProcessIdentifier: frontmostProcess.processIdentifier) else { return nil }
            return MenuBarPathResolver.resolve(path: path, in: menuBar)
        }.value
        return resolution.map { ($0, frontmostProcess.isBrowser) }
    }

    /// The item at `path` in the front app's menu bar as consent judges it, off the main thread.
    @MainActor
    static func chosenMenuItemFactsInFrontmostApplication(path: [String]) async -> AccessibilityElementFacts? {
        guard let frontmostProcess = frontmostMenuBarProcess() else { return nil }
        let frontmostBundleIdentifier = NSRunningApplication(processIdentifier: frontmostProcess.processIdentifier)?.bundleIdentifier
        return await Task.detached(priority: .userInitiated) { () -> AccessibilityElementFacts? in
            guard let menuBar = AccessibilityMenuBarNode.menuBar(ofApplicationWithProcessIdentifier: frontmostProcess.processIdentifier) else { return nil }
            return MenuBarPathResolver.chosenMenuItemFacts(path: path, in: menuBar, owningApplicationBundleIdentifier: frontmostBundleIdentifier)
        }.value
    }

    /// Chooses `path` in the front app's menu bar; false when it isn't
    /// there, is greyed out, or the app didn't take the press.
    @MainActor
    static func chooseInFrontmostApplication(path: [String]) async -> Bool {
        guard let frontmostProcess = frontmostMenuBarProcess() else { return false }
        return await Task.detached(priority: .userInitiated) {
            guard let menuBar = AccessibilityMenuBarNode.menuBar(ofApplicationWithProcessIdentifier: frontmostProcess.processIdentifier) else { return false }
            return MenuBarPathResolver.choose(path: path, in: menuBar)
        }.value
    }
}
