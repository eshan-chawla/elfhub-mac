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
//  plain window walk. The page's frame and how many controls came from it
//  are returned too, so the controls list can leave out page controls
//  centred outside the page (under the toolbar, behind a side panel).
//
//  read_page walks the same way, but only the page, much deeper and for
//  longer (walkWholePage), and keeps where each node sits in the tree so
//  BrowserPageMapBuilder can tell a link's own text from the page's.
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
    /// How many of `elements`, from the start, were read from the page.
    var pageElementCount: Int = 0
    /// The page's web area on screen (Core Graphics global), or nil outside
    /// a browser or when its frame couldn't be read.
    var pageFrameInCoreGraphicsGlobalCoordinates: CGRect? = nil
}

/// One node a walk read, with the entry of its parent (nil for where the
/// walk started), in reading order: a parent always comes before its children.
nonisolated struct AccessibilityWalkEntry<Node> {
    let node: Node
    let role: String?
    let element: AccessibilitySnapshotElement?
    let parentEntryIndex: Int?
}

/// One control of a window with the node it was read from (for acting on
/// it later by id) and whether it is web content.
nonisolated struct AccessibilityWalkedControl<Node> {
    let element: AccessibilitySnapshotElement
    let node: Node
    let isInsideWebArea: Bool
}

/// read_page's walk of one page: its web area first, then everything under it.
nonisolated struct AccessibilityPageWalkResult<Node> {
    let entries: [AccessibilityWalkEntry<Node>]
    /// The walk stopped early at its time or size limit: there's more than
    /// read. (Children past the depth limit are left out without setting it.)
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

    /// read_page reads the whole page, off screen too, so it goes far
    /// deeper and longer than the controls list beside each screenshot.
    nonisolated static var wholePageDepthLimit: Int { 40 }
    nonisolated static var wholePageElementLimit: Int { 4_000 }
    nonisolated static var wholePageTimeLimitInSeconds: TimeInterval { 1.5 }

    /// find_control and read_window_text read the whole window, past the
    /// controls list's 100 rows and its 0.3 s, but still within a bound.
    nonisolated static var wholeWindowDepthLimit: Int { 30 }
    nonisolated static var wholeWindowElementLimit: Int { 5_000 }
    nonisolated static var wholeWindowTimeLimitInSeconds: TimeInterval { 1 }

    nonisolated func walk(windowNode: Node, isBrowser: Bool) -> AccessibilityTreeWalkResult {
        let walkStartTime = currentTime()
        guard isBrowser, let pageWebArea = largestWebAreaWithFrame(in: windowNode) else {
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
            startingAt: pageWebArea.node,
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
            skippedNode: pageWebArea.node
        )
        return AccessibilityTreeWalkResult(
            elements: pageWalk.elements + windowWalk.elements,
            wasTruncated: pageWalk.wasTruncated || windowWalk.wasTruncated,
            pageElementCount: pageWalk.elements.count,
            // A page whose frame wasn't read keeps only the window's rule.
            pageFrameInCoreGraphicsGlobalCoordinates: pageWebArea.frame.isEmpty ? nil : pageWebArea.frame
        )
    }

    /// read_page: the page's web area and every node under it, or nil when
    /// no web area is found. The time limit counts the search too.
    nonisolated func walkWholePage(windowNode: Node) -> AccessibilityPageWalkResult<Node>? {
        let walkStartTime = currentTime()
        guard let pageWebAreaNode = largestWebArea(in: windowNode) else { return nil }
        let pageWalk = walkEntries(
            startingAt: pageWebAreaNode,
            depthLimit: Self.wholePageDepthLimit,
            elementLimit: Self.wholePageElementLimit,
            deadline: walkStartTime + Self.wholePageTimeLimitInSeconds,
            skippedNode: nil
        )
        return AccessibilityPageWalkResult(entries: pageWalk.entries, wasTruncated: pageWalk.wasTruncated)
    }

    /// find_control and read_window_text: every control of the window in
    /// reading order, deeper and longer than the controls list's walk.
    nonisolated func walkWholeWindow(windowNode: Node) -> AccessibilityTreeWalkResult {
        let wholeWindowWalk = collectElements(
            startingAt: windowNode,
            depthLimit: Self.wholeWindowDepthLimit,
            elementLimit: Self.wholeWindowElementLimit,
            deadline: currentTime() + Self.wholeWindowTimeLimitInSeconds,
            skippedNode: nil
        )
        return AccessibilityTreeWalkResult(elements: wholeWindowWalk.elements, wasTruncated: wholeWindowWalk.wasTruncated)
    }

    /// The run's app window, front or not (press_control and set_text name
    /// its controls by id): the controls list's plain walk and limits, each
    /// control kept with the node it was read from and whether it sits
    /// inside a web area (a page, an Electron app's UI), where Accessibility
    /// presses can report success without running the page's own handlers.
    nonisolated func walkWindowKeepingNodes(windowNode: Node) -> (controls: [AccessibilityWalkedControl<Node>], wasTruncated: Bool) {
        let walk = walkEntries(
            startingAt: windowNode,
            depthLimit: Self.plainWalkDepthLimit,
            elementLimit: Self.plainWalkElementLimit,
            deadline: currentTime() + Self.plainWalkTimeLimitInSeconds,
            skippedNode: nil
        )
        // A parent always comes before its children, so one pass knows
        // whether any ancestor was a web area.
        var entryIsInsideWebArea: [Bool] = []
        var controls: [AccessibilityWalkedControl<Node>] = []
        for entry in walk.entries {
            let ancestorIsWebArea = entry.parentEntryIndex.map { parentEntryIndex in
                entryIsInsideWebArea[parentEntryIndex] || walk.entries[parentEntryIndex].role == "AXWebArea"
            } ?? false
            entryIsInsideWebArea.append(ancestorIsWebArea)
            guard let element = entry.element else { continue }
            controls.append(AccessibilityWalkedControl(
                element: element,
                node: entry.node,
                isInsideWebArea: ancestorIsWebArea || entry.role == "AXWebArea"
            ))
        }
        return (controls, walk.wasTruncated)
    }

    /// click_element: the window's page as it is now, found the same way
    /// the walks find it, or nil.
    nonisolated func pageWebArea(in windowNode: Node) -> Node? {
        largestWebArea(in: windowNode)
    }

    nonisolated private func largestWebArea(in windowNode: Node) -> Node? {
        largestWebAreaWithFrame(in: windowNode)?.node
    }

    /// Breadth first, so the page near the top is found before deep nodes
    /// are read; the one with the largest on-screen area wins. Its frame is
    /// .zero when it wasn't read.
    nonisolated private func largestWebAreaWithFrame(in windowNode: Node) -> (node: Node, frame: CGRect)? {
        var nodesToVisit: [(node: Node, depth: Int)] = [(windowNode, 0)]
        var nextIndexToVisit = 0
        var largestWebArea: (node: Node, frame: CGRect)?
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
                    largestWebArea = (node, frame)
                }
                // A page's own frames are inside it; its depth isn't searched.
                continue
            }
            guard depth < Self.webAreaSearchDepthLimit else { continue }
            nodesToVisit += walkedNode.children.map { ($0, depth + 1) }
        }
        return largestWebArea
    }

    nonisolated private func collectElements(
        startingAt startNode: Node,
        depthLimit: Int,
        elementLimit: Int,
        deadline: TimeInterval,
        skippedNode: Node?
    ) -> (elements: [AccessibilitySnapshotElement], visitedElementCount: Int, wasTruncated: Bool) {
        let walk = walkEntries(
            startingAt: startNode,
            depthLimit: depthLimit,
            elementLimit: elementLimit,
            deadline: deadline,
            skippedNode: skippedNode
        )
        return (walk.entries.compactMap(\.element), walk.visitedElementCount, walk.wasTruncated)
    }

    /// Depth first, in reading order: every node read, with its parent's entry.
    nonisolated private func walkEntries(
        startingAt startNode: Node,
        depthLimit: Int,
        elementLimit: Int,
        deadline: TimeInterval,
        skippedNode: Node?
    ) -> (entries: [AccessibilityWalkEntry<Node>], visitedElementCount: Int, wasTruncated: Bool) {
        var walkedEntries: [AccessibilityWalkEntry<Node>] = []
        var nodesToVisit: [(node: Node, depth: Int, parentEntryIndex: Int?)] = [(startNode, 0, nil)]
        var visitedElementCount = 0
        var wasTruncated = false
        while let (node, depth, parentEntryIndex) = nodesToVisit.popLast() {
            if let skippedNode, isSameNode(node, skippedNode) { continue }
            if visitedElementCount >= elementLimit || currentTime() >= deadline {
                wasTruncated = true
                break
            }
            visitedElementCount += 1
            guard let walkedNode = readNode(node) else { continue }
            walkedEntries.append(AccessibilityWalkEntry(
                node: node,
                role: walkedNode.role,
                element: walkedNode.element,
                parentEntryIndex: parentEntryIndex
            ))
            let entryIndex = walkedEntries.count - 1
            guard depth < depthLimit else { continue }
            // Reversed so the walk keeps the window's reading order.
            for childNode in walkedNode.children.reversed() {
                nodesToVisit.append((childNode, depth + 1, entryIndex))
            }
        }
        return (walkedEntries, visitedElementCount, wasTruncated)
    }
}
