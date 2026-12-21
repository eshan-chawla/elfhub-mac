//
//  KitActTests.swift
//  elfhubTests
//
//  `elfhub act`: its arguments as requests, who the socket lets in, the
//  wrapper script, and how elements are matched in an Accessibility tree
//  (AccessibilityElementMatching, on plain values). No socket, app or
//  Accessibility is touched.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

struct KitActArgumentTests {

    private static func request(_ arguments: [String]) throws -> KitActRequest {
        try KitActArguments.request(from: arguments, token: "token")
    }

    @Test func eachStepReadsItsArguments() throws {
        let clickRequest = try Self.request(["click", "--app", "com.google.Chrome", "--dom-id", "devMode"])
        #expect(clickRequest.step == .click)
        #expect(clickRequest.applicationBundleIdentifier == "com.google.Chrome")
        #expect(clickRequest.locator == KitElementLocator(domIdentifier: "devMode"))
        #expect(clickRequest.token == "token")

        let waitRequest = try Self.request(["wait", "--app", "com.google.Chrome", "--open-panel", "--gone", "--timeout", "7"])
        #expect(waitRequest.locator?.namedElement == .openPanel)
        #expect(waitRequest.waitsUntilGone)
        #expect(waitRequest.timeoutInSeconds == 7)

        let typeRequest = try Self.request(["type", "--app", "com.google.Chrome", "/Users/someone/My Folder"])
        #expect(typeRequest.text == "/Users/someone/My Folder")

        let checkRequest = try Self.request(["check", "page-address", "--app", "com.google.Chrome", "--prefix", "chrome://extensions"])
        #expect(checkRequest.check == .pageAddress)
        #expect(checkRequest.addressPrefix == "chrome://extensions")

        let progressRequest = try Self.request(["progress", "Turning", "on", "Developer", "mode…"])
        #expect(progressRequest.text == "Turning on Developer mode…")

        let roleRequest = try Self.request(["state", "--app", "com.apple.systempreferences", "--role", "AXCheckBox", "--title", "Wi-Fi"])
        #expect(roleRequest.locator == KitElementLocator(role: "AXCheckBox", title: "Wi-Fi"))
    }

    @Test func aMenuStepReadsItsAppAndItsPath() throws {
        let menuRequest = try Self.request(["menu", "--app", "com.apple.Notes", "Format", "Font", "Bold"])
        #expect(menuRequest.step == .menu)
        #expect(menuRequest.applicationBundleIdentifier == "com.apple.Notes")
        #expect(menuRequest.menuPath == ["Format", "Font", "Bold"])
        // A title may start with dashes after --.
        let dashedRequest = try Self.request(["menu", "--app", "com.apple.Notes", "--", "Edit", "--Odd"])
        #expect(dashedRequest.menuPath == ["Edit", "--Odd"])

        for refusedArguments in [
            ["menu", "Edit", "Select All"],                                          // no app
            ["menu", "--app", "com.apple.Notes", "Edit"],                            // a menu but no item
            ["menu", "--app", "com.apple.Notes", "A", "B", "C", "D", "E", "F", "G"], // deeper than a menu bar goes
            ["menu", "--app", "com.apple.Notes", "Edit", " "],                       // an empty title
            ["menu", "--app", "com.apple.Notes", "--dom-id", "x", "Edit", "Copy"],   // menus have no elements
        ] {
            #expect(throws: KitActArguments.UsageError.self, "\(refusedArguments)") { try Self.request(refusedArguments) }
        }
    }

    @Test func aWaitIsNeverLongerThanTheLongestWait() throws {
        let waitRequest = try Self.request(["wait", "--app", "a.b", "--dom-id", "x", "--timeout", "600"])
        #expect(waitRequest.timeoutInSeconds == KitActRequest.maximumWaitInSeconds)
    }

    @Test func wrongArgumentsAreRefusedWithAReason() {
        let refusedArgumentLists: [[String]] = [
            [],
            ["teleport"],
            ["click", "--dom-id", "devMode"],                       // no app
            ["click", "--app", "a.b"],                              // no element
            ["click", "--app", "a.b", "--open-panel"],              // the picker can only be waited for
            ["keys", "--app", "a.b"],                               // no combo
            ["type", "--app", "a.b", "two", "values"],              // unquoted text
            ["check", "everything", "--app", "a.b"],
            ["check", "page-address", "--app", "a.b"],              // no prefix
            ["wait", "--app", "a.b", "--dom-id", "x", "--timeout", "soon"],
            ["click", "--app", "a.b", "--dom-id", "x", "--force"],
            ["progress"],
        ]
        for refusedArguments in refusedArgumentLists {
            #expect(throws: KitActArguments.UsageError.self) { try Self.request(refusedArguments) }
        }
    }

    @Test func requestsAndResponsesTravelAsJSON() throws {
        let request = try Self.request(["wait", "--app", "a.b", "--go-to-folder-field", "--timeout", "3"])
        let decodedRequest = try JSONDecoder().decode(KitActRequest.self, from: JSONEncoder().encode(request))
        #expect(decodedRequest == request)
        let response = KitActResponse(ok: true, value: "on", error: nil)
        #expect(try JSONDecoder().decode(KitActResponse.self, from: JSONEncoder().encode(response)) == response)
    }

    @Test func withoutARunsTokenNothingIsSent() {
        #expect(KitActCommandLine.run(arguments: ["progress", "hi"], environment: [:]) == KitActCommandLine.exitCodeUnreachable)
    }

    @Test func theClientWaitsLongerForLongTextButNeverPastTheLongestRun() throws {
        func answerTimeout(_ arguments: [String]) throws -> Double {
            KitActCommandLine.answerTimeoutInSeconds(for: try KitActArguments.request(from: arguments, token: "t"))
        }
        #expect(try answerTimeout(["type", "--app", "a", "hello"]) == 40)
        #expect(try answerTimeout(["type", "--app", "a", String(repeating: "x", count: 5_000)]) == 110)
        #expect(try answerTimeout(["type", "--app", "a", String(repeating: "x", count: 100_000)]) == 310)
        #expect(try answerTimeout(["wait", "--app", "a", "--dom-id", "x", "--timeout", "5"]) == 15)
        #expect(try answerTimeout(["click", "--app", "a", "--dom-id", "x"]) == 40)
    }

    @Test func nearSaysWhichOfSeveralControlsWithOneNameIsMeant() throws {
        let request = try KitActArguments.request(
            from: ["click", "--app", "a", "--role", "AXButton", "--title", "Delete", "--near", "330,150"], token: "t"
        )
        #expect(request.locator == KitElementLocator(role: "AXButton", title: "Delete", nearWindowPoint: CGPoint(x: 330, y: 150)))
        #expect(throws: KitActArguments.UsageError(message: "--near goes with --role or --title")) {
            try KitActArguments.request(from: ["click", "--app", "a", "--dom-id", "x", "--near", "1,2"], token: "t")
        }
    }

    @Test func nearIsRefusedWithAWindowPointAFolderPickerPartOrNoRoleOrTitle() {
        let nearUsageError = KitActArguments.UsageError(message: "--near goes with --role or --title")
        let refusedArguments: [[String]] = [
            ["click", "--app", "a", "--role", "AXButton", "--window-point", "5,5", "--near", "1,2"],
            ["wait", "--app", "a", "--open-panel", "--near", "1,2"],
            ["wait", "--app", "a", "--go-to-folder-field", "--near", "1,2"],
            ["click", "--app", "a", "--near", "1,2"],
        ]
        for arguments in refusedArguments {
            #expect(throws: nearUsageError) { try KitActArguments.request(from: arguments, token: "t") }
        }
    }

    @Test func aMalformedNearValueSaysWhatItTakes() {
        #expect(throws: KitActArguments.UsageError(message: "--near takes two numbers, like 120,48")) {
            try KitActArguments.request(from: ["click", "--app", "a", "--title", "Delete", "--near", "1,"], token: "t")
        }
    }

    @Test func aLocatorWithoutNearKeysStillDecodesWithNoNearPoint() throws {
        let locatorJSON = Data(#"{"role":"AXButton","title":"Delete"}"#.utf8)
        let decodedLocator = try JSONDecoder().decode(KitElementLocator.self, from: locatorJSON)
        #expect(decodedLocator == KitElementLocator(role: "AXButton", title: "Delete"))
        #expect(decodedLocator.nearWindowPoint == nil)
    }

    @Test func aNearPointAloneDoesNotMakeALocatorNonEmpty() {
        #expect(KitElementLocator(nearWindowPoint: CGPoint(x: 1, y: 2)).isEmpty)
        #expect(!KitElementLocator(title: "Delete", nearWindowPoint: CGPoint(x: 1, y: 2)).isEmpty)
    }
}

struct KitActPeerRuleTests {
    private static func facts(executablePath: String?, userIdentifier: uid_t? = 501) -> BridgePeerFacts {
        BridgePeerFacts(
            peerUserIdentifier: userIdentifier,
            ourUserIdentifier: 501,
            peerExecutablePath: executablePath,
            parentProcessIdentifier: 42,
            parentBundleIdentifier: nil,
            parentApplicationName: nil
        )
    }

    @Test func onlyElfhubsOwnBinaryRunByThisUserIsLetIn() {
        let appExecutablePath = "/Applications/elfhub.app/Contents/MacOS/elfhub"
        #expect(KitActPeerRules.acceptance(for: Self.facts(executablePath: appExecutablePath), appExecutablePath: appExecutablePath) != nil)
        #expect(KitActPeerRules.acceptance(for: Self.facts(executablePath: "/usr/bin/nc"), appExecutablePath: appExecutablePath) == nil)
        #expect(KitActPeerRules.acceptance(for: Self.facts(executablePath: nil), appExecutablePath: appExecutablePath) == nil)
        #expect(KitActPeerRules.acceptance(for: Self.facts(executablePath: appExecutablePath, userIdentifier: 502), appExecutablePath: appExecutablePath) == nil)
        #expect(KitActPeerRules.acceptance(for: Self.facts(executablePath: appExecutablePath, userIdentifier: nil), appExecutablePath: appExecutablePath) == nil)
    }

    @Test func theWrapperScriptQuotesTheBinarysPath() {
        let wrapperText = KitActPeerRules.wrapperScriptText(appExecutablePath: "/Users/a \"b\"/$HOME/`x`/elfhub.app/Contents/MacOS/elfhub")
        #expect(wrapperText == "#!/bin/sh\nexec \"/Users/a \\\"b\\\"/\\$HOME/\\`x\\`/elfhub.app/Contents/MacOS/elfhub\" act \"$@\"\n")
    }
}

struct AccessibilityElementMatchingTests {

    /// A plain tree standing in for the Accessibility tree.
    private final class TreeNode {
        let name: String
        let facts: AccessibilityElementMatching.NodeFacts
        var children: [TreeNode]

        init(_ name: String, role: String? = nil, domIdentifier: String? = nil, title: String? = nil, children: [TreeNode] = []) {
            self.name = name
            self.facts = AccessibilityElementMatching.NodeFacts(role: role, domIdentifier: domIdentifier, title: title)
            self.children = children
        }
    }

    private static func find(_ locator: KitElementLocator, under rootNode: TreeNode) -> String? {
        AccessibilityElementMatching.find(locator, under: rootNode, children: \.children, facts: \.facts)?.name
    }

    @Test func aDomIdIsMatchedOnlyByItsId() {
        let tree = TreeNode("root", children: [
            TreeNode("titled", role: "AXButton", title: "Developer mode"),
            TreeNode("toolbar", children: [TreeNode("toggle", role: "AXCheckBox", domIdentifier: "devMode")]),
        ])
        #expect(Self.find(KitElementLocator(domIdentifier: "devMode"), under: tree) == "toggle")
        #expect(Self.find(KitElementLocator(domIdentifier: "missing"), under: tree) == nil)
    }

    @Test func aRoleAndTitleMatchIgnoresCaseAndEdgeSpaces() {
        let tree = TreeNode("root", children: [
            TreeNode("text", role: "AXStaticText", title: "Select"),
            TreeNode("button", role: "AXButton", title: "  select "),
        ])
        #expect(Self.find(KitElementLocator(role: "AXButton", title: "Select"), under: tree) == "button")
        #expect(Self.find(KitElementLocator(title: "Select"), under: tree) == "text")
        #expect(Self.find(KitElementLocator(role: "AXButton"), under: tree) == "button")
        #expect(Self.find(KitElementLocator(role: "AXCheckBox", title: "Select"), under: tree) == nil)
        // A locator with nothing in it matches nothing.
        #expect(Self.find(KitElementLocator(), under: tree) == nil)
    }

    @Test func ofSeveralIdenticalControlsTheOneNearestTheRecordedSpotIsChosenOrNone() {
        let rowFrames = [CGRect(x: 300, y: 100, width: 60, height: 20), CGRect(x: 300, y: 140, width: 60, height: 20),
                         CGRect(x: 300, y: 180, width: 60, height: 20)]
        #expect(AccessibilityElementMatching.indexOfFrame(nearest: CGPoint(x: 330, y: 150), among: rowFrames) == 1)
        #expect(AccessibilityElementMatching.indexOfFrame(nearest: CGPoint(x: 330, y: 205), among: rowFrames) == 2)
        // 60 points below the last row: the list is not where it was recorded.
        #expect(AccessibilityElementMatching.indexOfFrame(nearest: CGPoint(x: 330, y: 260), among: rowFrames) == nil)
        #expect(AccessibilityElementMatching.indexOfFrame(nearest: CGPoint(x: 330, y: 150), among: []) == nil)
        let tree = TreeNode("root", children: [
            TreeNode("delete-1", role: "AXButton", title: "Delete"), TreeNode("keep", role: "AXButton", title: "Keep"),
            TreeNode("row", children: [TreeNode("delete-2", role: "AXButton", title: "Delete")]),
        ])
        let deleteLocator = KitElementLocator(role: "AXButton", title: "Delete")
        let allMatches = AccessibilityElementMatching.allNodes(under: tree, children: \.children) {
            AccessibilityElementMatching.matchesRoleAndTitle($0.facts, locator: deleteLocator)
        }
        #expect(allMatches.map(\.name) == ["delete-1", "delete-2"])
    }

    @Test func theNearestFrameIsZeroAwayInsideTheFirstOnATieAndIncludedAtExactlyTheTolerance() {
        let frame = CGRect(x: 100, y: 100, width: 40, height: 20)
        #expect(AccessibilityElementMatching.indexOfFrame(nearest: CGPoint(x: 110, y: 110), among: [frame, frame]) == 0)
        // Inside the second frame (distance 0) beats the first one 10 points away.
        let neighbour = CGRect(x: 100, y: 130, width: 40, height: 20)
        #expect(AccessibilityElementMatching.indexOfFrame(nearest: CGPoint(x: 110, y: 140), among: [frame, neighbour]) == 1)
        // Equal distance from both: the first wins.
        #expect(AccessibilityElementMatching.indexOfFrame(nearest: CGPoint(x: 110, y: 125), among: [frame, neighbour]) == 0)
        // Exactly 24 points below the frame is still near; 25 is not.
        #expect(AccessibilityElementMatching.indexOfFrame(nearest: CGPoint(x: 110, y: 144), among: [frame]) == 0)
        #expect(AccessibilityElementMatching.indexOfFrame(nearest: CGPoint(x: 110, y: 145), among: [frame]) == nil)
    }

    @Test func aToggleValueIsReadAsANumberABooleanOrText() {
        #expect(AccessibilityElementMatching.toggleState(fromAccessibilityValue: NSNumber(value: 1)) == .on)
        #expect(AccessibilityElementMatching.toggleState(fromAccessibilityValue: NSNumber(value: 0)) == .off)
        #expect(AccessibilityElementMatching.toggleState(fromAccessibilityValue: true) == .on)
        #expect(AccessibilityElementMatching.toggleState(fromAccessibilityValue: " On ") == .on)
        #expect(AccessibilityElementMatching.toggleState(fromAccessibilityValue: "false") == .off)
        #expect(AccessibilityElementMatching.toggleState(fromAccessibilityValue: "maybe") == nil)
        #expect(AccessibilityElementMatching.toggleState(fromAccessibilityValue: nil) == nil)
    }

    @Test func theOpenPanelIsAnySheetDialogOrModalWindowOtherThanThePagesOwn() {
        typealias WindowFacts = AccessibilityElementMatching.WindowFacts
        #expect(AccessibilityElementMatching.isFolderPickerWindow(WindowFacts(role: "AXSheet")))
        #expect(AccessibilityElementMatching.isFolderPickerWindow(WindowFacts(role: "AXWindow", subrole: "AXDialog")))
        #expect(AccessibilityElementMatching.isFolderPickerWindow(WindowFacts(role: "AXWindow", subrole: "AXSystemDialog")))
        #expect(AccessibilityElementMatching.isFolderPickerWindow(WindowFacts(role: "AXWindow", subrole: "AXStandardWindow", isModal: true)))
        #expect(AccessibilityElementMatching.isFolderPickerWindow(WindowFacts(role: "AXWindow", hasDefaultButton: true)))
        #expect(!AccessibilityElementMatching.isFolderPickerWindow(WindowFacts(role: "AXWindow", subrole: "AXStandardWindow")))
        #expect(!AccessibilityElementMatching.isFolderPickerWindow(
            WindowFacts(role: "AXWindow", subrole: "AXDialog", isModal: true, hasDefaultButton: true, isPageWindow: true)
        ))
    }

    @Test func nothingDeeperThanTheLimitIsLookedAt() {
        var deepestNode = TreeNode("deep", domIdentifier: "devMode")
        for level in 0..<(AccessibilityElementMatching.maximumDepth + 1) {
            deepestNode = TreeNode("level-\(level)", children: [deepestNode])
        }
        #expect(Self.find(KitElementLocator(domIdentifier: "devMode"), under: deepestNode) == nil)
    }
}
