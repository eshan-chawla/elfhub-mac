//
//  AccessibilityTreeWalker.swift
//  elfhub
//
//  The order and limits of the walk that gathers a window's controls for
//  the controls list. It is generic over the node type, with the reading of
//  a node and the clock injected, so the order and limits are unit-tested
//  on a fake tree; AccessibilitySnapshotter supplies the real Accessibility
//  adapter.
//
//  In a browser the tab strip, toolbar and bookmarks bar come first in the
//  tree and the page (an AXWebArea, several levels down, with deep DOM
//  nesting under it) would be cut off by depth or time. So the page is
//  found first (the largest web area: Chrome's side panels are web areas
//  too) and walked first and deeply, then the rest of the window, skipping
//  the page. Other apps, and browsers with no web area found, keep the
//  plain window walk.
//

import CoreGraphics
import Foundation

/// What reading one node gives: its role, the control it is (nil when it
/// has no role, position or size), and its children.
nonisolated struct AccessibilityWalkedNode<Node> {
    let role: String?
    let element: AccessibilitySnapshotElement?
    let children: [Node]
}

nonisolated struct AccessibilityTreeWalkResult {
    /// Page controls first (in a browser), then the rest of the window.
    let elements: [AccessibilitySnapshotElement]
    let wasTruncated: Bool
}

nonisolated struct AccessibilityTreeWalker<Node> {
    /// Reads one node; nil when it can't be read.
    let readNode: (Node) -> AccessibilityWalkedNode<Node>?
    /// Whether two nodes are the same one (to skip the page in the window walk).
    let isSameNode: (Node, Node) -> Bool
    /// Seconds from any fixed starting point.
    let currentTime: () -> TimeInterval

    nonisolated static var plainWalkDepthLimit: Int { 12 }
    nonisolated static var plainWalkElementLimit: Int { 1_500 }
    nonisolated static var plainWalkTimeLimitInSeconds: TimeInterval { 0.3 }

    nonisolated static var webAreaSearchDepthLimit: Int { 10 }
    nonisolated static var webAreaSearchElementLimit: Int { 300 }
    /// The search's own time cap, so a slow browser can't use up the walk's time before any control is read.
    nonisolated static var webAreaSearchTimeLimitInSeconds: TimeInterval { 0.1 }
    nonisolated static var pageDepthLimit: Int { 30 }
    nonisolated static var pageElementLimit: Int { 1_200 }
    nonisolated static var pageTimeLimitInSeconds: TimeInterval { 0.3 }
    nonisolated static var browserTotalElementLimit: Int { 1_500 }
    nonisolated static var browserTotalTimeLimitInSeconds: TimeInterval { 0.4 }

    nonisolated func walk(windowNode: Node, isBrowser: Bool) -> AccessibilityTreeWalkResult {
        let walkStartTime = currentTime()
        guard isBrowser, let pageWebAreaNode = largestWebArea(in: windowNode) else {
            // No web area found (or the search ran out of time): the plain walk, with a fresh
            // deadline that starts now, after any search, so a slow search costs it nothing.
            let plainWalk = collectElements(
                startingAt: windowNode,
                depthLimit: Self.plainWalkDepthLimit,
                elementLimit: Self.plainWalkElementLimit,
                deadline: currentTime() + Self.plainWalkTimeLimitInSeconds,
                skippedNode: nil
            )
            return AccessibilityTreeWalkResult(elements: plainWalk.elements, wasTruncated: plainWalk.wasTruncated)
        }

        let pageWalk = collectElements(
            startingAt: pageWebAreaNode,
            depthLimit: Self.pageDepthLimit,
            elementLimit: Self.pageElementLimit,
            deadline: walkStartTime + Self.pageTimeLimitInSeconds,
            skippedNode: nil
        )
        // The window's walk shares the total budget, and never visits the page again.
        let windowWalk = collectElements(
            startingAt: windowNode,
            depthLimit: Self.plainWalkDepthLimit,
            elementLimit: Self.browserTotalElementLimit - pageWalk.visitedElementCount,
            deadline: walkStartTime + Self.browserTotalTimeLimitInSeconds,
            skippedNode: pageWebAreaNode
        )
        return AccessibilityTreeWalkResult(
            elements: pageWalk.elements + windowWalk.elements,
            wasTruncated: pageWalk.wasTruncated || windowWalk.wasTruncated
        )
    }

    /// Breadth first, so the page near the top is found before deep nodes
    /// are read; the one with the largest on-screen area wins.
    nonisolated private func largestWebArea(in windowNode: Node) -> Node? {
        var nodesToVisit: [(node: Node, depth: Int)] = [(windowNode, 0)]
        var nextIndexToVisit = 0
        var largestWebAreaNode: Node?
        var largestWebAreaSize: CGFloat = -1
        let searchDeadline = currentTime() + Self.webAreaSearchTimeLimitInSeconds
        while nextIndexToVisit < nodesToVisit.count, nextIndexToVisit < Self.webAreaSearchElementLimit,
              currentTime() < searchDeadline {
            let (node, depth) = nodesToVisit[nextIndexToVisit]
            nextIndexToVisit += 1
            guard let walkedNode = readNode(node) else { continue }
            if walkedNode.role == "AXWebArea" {
                let frame = walkedNode.element?.frameInCoreGraphicsGlobalCoordinates ?? .zero
                let webAreaSize = frame.width * frame.height
                if webAreaSize > largestWebAreaSize {
                    largestWebAreaSize = webAreaSize
                    largestWebAreaNode = node
                }
                // A page's own frames are inside it; its depth isn't searched.
                continue
            }
            guard depth < Self.webAreaSearchDepthLimit else { continue }
            nodesToVisit += walkedNode.children.map { ($0, depth + 1) }
        }
        return largestWebAreaNode
    }

    nonisolated private func collectElements(
        startingAt startNode: Node,
        depthLimit: Int,
        elementLimit: Int,
        deadline: TimeInterval,
        skippedNode: Node?
    ) -> (elements: [AccessibilitySnapshotElement], visitedElementCount: Int, wasTruncated: Bool) {
        var collectedElements: [AccessibilitySnapshotElement] = []
        var nodesToVisit: [(node: Node, depth: Int)] = [(startNode, 0)]
        var visitedElementCount = 0
        var wasTruncated = false
        while let (node, depth) = nodesToVisit.popLast() {
            if let skippedNode, isSameNode(node, skippedNode) { continue }
            if visitedElementCount >= elementLimit || currentTime() >= deadline {
                wasTruncated = true
                break
            }
            visitedElementCount += 1
            guard let walkedNode = readNode(node) else { continue }
            if let element = walkedNode.element {
                collectedElements.append(element)
            }
            guard depth < depthLimit else { continue }
            // Reversed so the walk keeps the window's reading order.
            for childNode in walkedNode.children.reversed() {
                nodesToVisit.append((childNode, depth + 1))
            }
        }
        return (collectedElements, visitedElementCount, wasTruncated)
    }
}
