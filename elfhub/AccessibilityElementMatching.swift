//
//  AccessibilityElementMatching.swift
//  elfhub
//
//  How a kit command's step finds its element in an Accessibility tree
//  (KitScreenActionExecutor's real controller): by DOM id first — Chromium
//  exposes each web element's id as AXDOMIdentifier, which no language
//  changes — else by role and title; breadth first, within a depth and node
//  budget. Also how macOS's open panel is told apart from the browser's own
//  windows, how a toggle's value reads as on or off, and which pages an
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

/// The pages something on screen is in, as the private-website line
/// judges them: the web area among its own parents (a frame's page), then
/// each page around it, read all the way up to the application element.
nonisolated struct KitPageChain: Equatable, Sendable {
    /// The addresses that could be read, nearest first.
    var readableAddresses: [String] = []
    /// A web area among them whose address couldn't be read (none, empty or
    /// not an address), or a walk up that stopped at its cap before the
    /// top: in a browser, a page that can't be told.
    var includesAPageThatCantBeTold = false

    /// Outside web content: no web area among its parents.
    static let none = KitPageChain()

    var isInsideWebContent: Bool { !readableAddresses.isEmpty || includesAPageThatCantBeTold }

    /// These pages, for an element a search found under a web area: that
    /// page is among its parents whatever the walk read, so a walk that
    /// found no web area (a parent that couldn't be read: an ancestor
    /// re-rendering, a read timing out) leaves web content whose page can't
    /// be told, never "outside web content", which would let it be pressed.
    func forAnElementFoundUnderAWebArea() -> KitPageChain {
        isInsideWebContent ? self : KitPageChain(includesAPageThatCantBeTold: true)
    }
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

    /// How many nodes the walk up to a node's pages reads, the node itself
    /// included: far more than a page nests, so it reaches the application
    /// element, and cheap (each node's role and parent are all it reads).
    static let maximumAncestorDepthForPages = 256

    /// Every page a node is in: each web area among it and its own parents,
    /// nearest first, past the window up to the application element, where
    /// the parents end (or where a parent can't be read: an element a page
    /// search found is then kept in a page by `forAnElementFoundUnderAWebArea`).
    /// A frame is judged with the pages around it, never instead of them,
    /// so a frame that isn't private (about:blank, a widget, a PDF viewer)
    /// can't stand in for a private page around it. A walk that reaches its
    /// cap first counts as web content whose page can't be told.
    static func pageChain<Node>(
        of node: Node,
        parent: (Node) -> Node?,
        isWebArea: (Node) -> Bool,
        addressValue: (Node) -> Any?
    ) -> KitPageChain {
        var pages = KitPageChain.none
        var currentNode: Node? = node
        var visitedNodeCount = 0
        while let visitedNode = currentNode {
            guard visitedNodeCount < maximumAncestorDepthForPages else {
                pages.includesAPageThatCantBeTold = true
                return pages
            }
            visitedNodeCount += 1
            if isWebArea(visitedNode) {
                if let readableAddress = readablePageAddress(fromAccessibilityValue: addressValue(visitedNode)) {
                    pages.readableAddresses.append(readableAddress)
                } else {
                    pages.includesAPageThatCantBeTold = true
                }
            }
            currentNode = parent(visitedNode)
        }
        return pages
    }

    /// A web area's AXURL as an address that tells the page: a URL, or
    /// text that reads as one (with a scheme); nil when it's missing, empty
    /// or not an address, which is a page that can't be told.
    static func readablePageAddress(fromAccessibilityValue accessibilityValue: Any?) -> String? {
        let addressText: String?
        if let pageURL = accessibilityValue as? URL {
            addressText = pageURL.absoluteString
        } else {
            addressText = accessibilityValue as? String
        }
        guard let trimmedAddressText = addressText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmedAddressText.isEmpty,
              let addressScheme = URL(string: trimmedAddressText)?.scheme, !addressScheme.isEmpty else { return nil }
        return trimmedAddressText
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
