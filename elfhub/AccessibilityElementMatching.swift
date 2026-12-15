//
//  AccessibilityElementMatching.swift
//  elfhub
//
//  How a kit command's step finds its element in an Accessibility tree
//  (KitScreenActionExecutor's real controller): by DOM id first — Chromium
//  exposes each web element's id as AXDOMIdentifier, which no language
//  changes — else by role and title; breadth first, within a depth and node
//  budget. Also how macOS's open panel is told apart from the browser's own
//  windows, how a toggle's value reads as on or off, and which page an
//  element or the keyboard focus is in. Generic over the node and pure, so
//  tests use plain values.
//

import CoreGraphics
import Foundation

/// A toggle as the page shows it.
nonisolated enum KitToggleState: String, Equatable, Sendable {
    case on
    case off
}

nonisolated enum AccessibilityElementMatching {

    /// The facts one node is matched on.
    struct NodeFacts: Equatable {
        var role: String?
        var domIdentifier: String?
        /// AXTitle, or AXDescription (where Chromium puts aria-label).
        var title: String?
    }

    /// The facts a window (or a window's sheet) is told apart by.
    struct WindowFacts: Equatable {
        var role: String?
        var subrole: String?
        var isModal = false
        var hasDefaultButton = false
        /// The window showing the app's page or document itself.
        var isPageWindow = false
    }

    static let maximumDepth = 60
    static let maximumNodeCount = 8_000

    /// Whether a window is the open panel a page's button opened. macOS
    /// draws the open panel's contents in its own service process, so the
    /// panel's window in the app may show Accessibility neither its buttons
    /// nor a nesting under the page's window: any sheet, dialog or modal
    /// window other than the page's own counts, and so does a window with a
    /// default button.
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
    static func toggleState(fromAccessibilityValue accessibilityValue: Any?) -> KitToggleState? {
        if let numberValue = accessibilityValue as? NSNumber {
            return numberValue.intValue == 0 ? .off : .on
        }
        if let textValue = (accessibilityValue as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if ["1", "true", "on"].contains(textValue) { return .on }
            if ["0", "false", "off"].contains(textValue) { return .off }
        }
        return nil
    }

    /// Whether a node is the one the locator means, by role and title (the
    /// DOM id is matched separately, first). A locator with only a role
    /// matches the first node with it; a title is compared without case
    /// and edge spaces.
    static func matchesRoleAndTitle(_ nodeFacts: NodeFacts, locator: KitElementLocator) -> Bool {
        guard locator.role != nil || locator.title != nil else { return false }
        if let wantedRole = locator.role, nodeFacts.role != wantedRole {
            return false
        }
        if let wantedTitle = locator.title?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard let nodeTitle = nodeFacts.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                  nodeTitle.caseInsensitiveCompare(wantedTitle) == .orderedSame else { return false }
        }
        return true
    }

    /// The first node (breadth first) with the locator's DOM id; without a
    /// DOM id in the locator, the first with its role and title.
    static func find<Node>(
        _ locator: KitElementLocator,
        under rootNode: Node,
        children: (Node) -> [Node],
        facts: (Node) -> NodeFacts
    ) -> Node? {
        if let wantedDomIdentifier = locator.domIdentifier {
            return firstNode(under: rootNode, children: children) { facts($0).domIdentifier == wantedDomIdentifier }
        }
        return firstNode(under: rootNode, children: children) { matchesRoleAndTitle(facts($0), locator: locator) }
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

    /// Every node, in `firstNode`'s order and within its budgets, that
    /// `matches`, up to `limit` of them.
    static func allNodes<Node>(
        under rootNode: Node,
        children: (Node) -> [Node],
        matches: (Node) -> Bool,
        limit: Int = 32
    ) -> [Node] {
        var matchingNodes: [Node] = []
        var nodesToVisit: [(node: Node, depth: Int)] = [(rootNode, 0)]
        var visitIndex = 0
        while visitIndex < nodesToVisit.count && visitIndex < maximumNodeCount && matchingNodes.count < limit {
            let (node, depth) = nodesToVisit[visitIndex]
            visitIndex += 1
            if matches(node) { matchingNodes.append(node) }
            guard depth < maximumDepth else { continue }
            for childNode in children(node) {
                nodesToVisit.append((childNode, depth + 1))
            }
        }
        return matchingNodes
    }

    /// The page a node is in: the nearest web area among it and its own
    /// parents (a frame's page before the page around it), looking no
    /// further up than `AccessibilityElementLocator.maximumAncestorDepthForWebArea`;
    /// nil outside web content.
    static func enclosingWebArea<Node>(of node: Node, parent: (Node) -> Node?, isWebArea: (Node) -> Bool) -> Node? {
        var currentNode = node
        for _ in 0..<AccessibilityElementLocator.maximumAncestorDepthForWebArea {
            if isWebArea(currentNode) { return currentNode }
            guard let parentNode = parent(currentNode) else { return nil }
            currentNode = parentNode
        }
        return nil
    }

    /// The page the keyboard focus is in, where keys and text land: the
    /// web area above the focused node, else (the focus in the address bar,
    /// a sheet such as the folder picker, or nowhere) the main window's
    /// first web area, the page that's showing.
    static func focusedPageWebArea<Node>(
        focusedNode: Node?,
        parent: (Node) -> Node?,
        isWebArea: (Node) -> Bool,
        mainWindowFirstWebArea: () -> Node?
    ) -> Node? {
        if let focusedNode, let focusedWebArea = enclosingWebArea(of: focusedNode, parent: parent, isWebArea: isWebArea) {
            return focusedWebArea
        }
        return mainWindowFirstWebArea()
    }

    /// How far from the recorded spot a control may be and still be the
    /// recorded one (a list that moved a little); further is "not found".
    static let nearPointToleranceInPoints: CGFloat = 24

    /// Which frame is nearest `point`: a frame's distance is 0 inside it,
    /// else the distance to its nearest edge. The smallest wins, the first
    /// on a tie; nil when none is within `tolerance`.
    static func indexOfFrame(
        nearest point: CGPoint,
        among frames: [CGRect],
        tolerance: CGFloat = nearPointToleranceInPoints
    ) -> Int? {
        var nearestIndex: Int?
        var nearestDistance = CGFloat.greatestFiniteMagnitude
        for (frameIndex, candidateFrame) in frames.enumerated() {
            let horizontalGap = max(candidateFrame.minX - point.x, 0, point.x - candidateFrame.maxX)
            let verticalGap = max(candidateFrame.minY - point.y, 0, point.y - candidateFrame.maxY)
            let distance = (horizontalGap * horizontalGap + verticalGap * verticalGap).squareRoot()
            if distance <= tolerance, distance < nearestDistance {
                nearestIndex = frameIndex
                nearestDistance = distance
            }
        }
        return nearestIndex
    }
}
