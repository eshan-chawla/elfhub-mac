//
//  BrowserPageReaderTests.swift
//  elfhubTests
//
//  read_page's reading of the whole browser page, on a fake Accessibility
//  tree through the walker seam (never a real browser): only the page's
//  links, buttons and fields are numbered, in reading order; a nameless
//  control takes the text inside it; headings and the page's own text are
//  gathered; at most 400 controls; only web addresses kept; and the reasons
//  a page isn't read.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct BrowserPageReaderTests {

    /// A fake Accessibility node.
    final class FakeNode {
        let role: String
        let subrole: String?
        let title: String?
        let value: String?
        let linkAddress: String?
        let frame: CGRect
        let isEnabled: Bool
        var children: [FakeNode]

        init(
            role: String,
            subrole: String? = nil,
            title: String? = nil,
            value: String? = nil,
            linkAddress: String? = nil,
            frame: CGRect = CGRect(x: 0, y: 200, width: 100, height: 20),
            isEnabled: Bool = true,
            children: [FakeNode] = []
        ) {
            self.role = role
            self.subrole = subrole
            self.title = title
            self.value = value
            self.linkAddress = linkAddress
            self.frame = frame
            self.isEnabled = isEnabled
            self.children = children
        }
    }

    private func makeWalker() -> AccessibilityTreeWalker<FakeNode> {
        AccessibilityTreeWalker<FakeNode>(
            readNode: { node in
                let isSecureTextField = node.subrole == "AXSecureTextField"
                return AccessibilityWalkedNode(
                    role: node.role,
                    element: AccessibilitySnapshotElement(
                        role: node.role,
                        title: node.title,
                        // As the real adapter: a password field's value is never read.
                        value: isSecureTextField ? nil : node.value,
                        frameInCoreGraphicsGlobalCoordinates: node.frame,
                        isEnabled: node.isEnabled,
                        isSecureTextField: isSecureTextField,
                        subrole: node.subrole,
                        linkAddress: node.linkAddress
                    ),
                    children: node.children
                )
            },
            isSameNode: { firstNode, secondNode in firstNode === secondNode },
            currentTime: { 0 }
        )
    }

    private func staticText(_ text: String) -> FakeNode { FakeNode(role: "AXStaticText", value: text) }
    private func button(_ title: String) -> FakeNode { FakeNode(role: "AXButton", title: title) }

    /// window → [toolbar → Back, group → web area → page nodes]
    private func browserWindow(pageAddress: String? = "https://jobs.apple.com/en-us/search", pageNodes: [FakeNode]) -> FakeNode {
        let webArea = FakeNode(
            role: "AXWebArea",
            linkAddress: pageAddress,
            frame: CGRect(x: 0, y: 100, width: 1200, height: 700),
            children: pageNodes
        )
        return FakeNode(role: "AXWindow", children: [
            FakeNode(role: "AXToolbar", children: [button("Back")]),
            FakeNode(role: "AXGroup", children: [webArea]),
        ])
    }

    private func readPage(_ windowNode: FakeNode, windowTitle: String? = "Jobs at Apple") -> BrowserPageReading {
        BrowserPageMapBuilder.reading(from: makeWalker().walkWholePage(windowNode: windowNode), windowTitle: windowTitle).reading
    }

    struct PageNotReadError: Error {}

    private func pageMap(_ windowNode: FakeNode) throws -> BrowserPageMap {
        guard case let .page(pageMap) = readPage(windowNode) else { throw PageNotReadError() }
        return pageMap
    }

    // MARK: - Reading the page

    @Test func onlyThePagesControlsAreNumberedInReadingOrder() throws {
        let window = browserWindow(pageNodes: [
            FakeNode(role: "AXHeading", title: "Jobs"),
            FakeNode(role: "AXGroup", children: [
                FakeNode(role: "AXLink", title: "Open", linkAddress: "https://jobs.apple.com/en-us/details/1"),
                staticText("Intro text"),
            ]),
            button("Apply"),
            FakeNode(role: "AXTextField", title: "Email", value: "ada@example.com"),
            FakeNode(role: "AXCheckBox", title: "Remember me", value: "1"),
            FakeNode(role: "AXImage", title: "Logo"),
        ])
        let pageMap = try pageMap(window)
        #expect(pageMap.elements.map(\.number) == [1, 2, 3, 4])
        #expect(pageMap.elements.map(\.roleName) == ["link", "button", "text field", "checkbox"])
        #expect(pageMap.elements.map(\.name) == ["Open", "Apply", "Email", "Remember me"])
        #expect(pageMap.elements[2].stateText == "= “ada@example.com”")
        #expect(pageMap.elements[3].stateText == "(checked)")
        // The browser's own toolbar isn't the page.
        #expect(!pageMap.elements.contains { $0.name == "Back" })
        #expect(!pageMap.hasMoreThanListed)
    }

    @Test func theWholePageIsReadNotOnlyWhatsOnScreen() throws {
        var deepestNode = button("Deep down")
        for _ in 0..<35 { deepestNode = FakeNode(role: "AXGroup", children: [deepestNode]) }
        let farBelow = FakeNode(role: "AXButton", title: "Far below", frame: CGRect(x: 0, y: 5_000, width: 100, height: 20))
        let pageMap = try pageMap(browserWindow(pageNodes: [deepestNode, farBelow]))
        #expect(pageMap.elements.map(\.name) == ["Deep down", "Far below"])
        #expect(pageMap.elements[1].frameInCoreGraphicsGlobalCoordinates == CGRect(x: 0, y: 5_000, width: 100, height: 20))
    }

    @Test func aNamelessControlTakesTheTextInsideIt() throws {
        let window = browserWindow(pageNodes: [
            FakeNode(role: "AXLink", linkAddress: "https://example.com/more", children: [
                FakeNode(role: "AXGroup", children: [staticText("Read more")]),
            ]),
            // Four levels down is too far to be its name.
            FakeNode(role: "AXButton", children: [
                FakeNode(role: "AXGroup", children: [
                    FakeNode(role: "AXGroup", children: [
                        FakeNode(role: "AXGroup", children: [staticText("Too deep")]),
                    ]),
                ]),
            ]),
        ])
        let pageMap = try pageMap(window)
        #expect(pageMap.elements.map(\.name) == ["Read more", nil])
    }

    @Test func headingsAndThePagesOwnTextAreGathered() throws {
        let window = browserWindow(pageNodes: [
            FakeNode(role: "AXHeading", children: [staticText("Software Engineer")]),
            staticText("Cupertino, California"),
            FakeNode(role: "AXLink", title: "Apply", linkAddress: "https://jobs.apple.com/apply", children: [staticText("Apply now")]),
            FakeNode(role: "AXHeading", title: "Benefits"),
            staticText("Health and wellness"),
        ])
        let pageMap = try pageMap(window)
        #expect(pageMap.headings == ["Software Engineer", "Benefits"])
        // Text inside a link is the link's, not the page's own text.
        #expect(pageMap.mainText == "Software Engineer · Cupertino, California · Health and wellness")
        #expect(pageMap.pageHost == "jobs.apple.com")
        #expect(pageMap.pageTitle == "Jobs at Apple")
        #expect(pageMap.pageFrameInCoreGraphicsGlobalCoordinates == CGRect(x: 0, y: 100, width: 1200, height: 700))
    }

    @Test func thePagesTextIsGatheredInWholePiecesUpToThreeThousandCharacters() throws {
        let longText = String(repeating: "a", count: 2_000)
        let pageMap = try pageMap(browserWindow(pageNodes: [staticText(longText), staticText(longText), staticText("never reached")]))
        // Whole pieces only (BrowserPageFormatter cuts after hiding numbers), and none once 3,000 is reached.
        #expect(pageMap.mainText == longText + " · " + longText)
    }

    @Test func aNumberAtTheThreeThousandCharacterMarkIsStillHidden() throws {
        let filler = String(repeating: "a", count: 2_990)
        let pageMap = try pageMap(browserWindow(pageNodes: [staticText(filler), staticText("4111 1111 1111 1111")]))
        let promptText = BrowserPageFormatter.promptText(for: pageMap, visibleFrame: nil, fenceMarker: "f00d", hidesPersonalNumbers: true)
        #expect(!promptText.contains("4111"))
        #expect(!promptText.contains("1111"))
    }

    @Test func aHugeTextIsCappedAndReadQuickly() throws {
        // A raw JSON view or a <pre> log is one multi-megabyte static text.
        let oneMegabyteOfText = String(repeating: "log line 12345 ", count: 70_000)
        let window = browserWindow(pageNodes: [
            FakeNode(role: "AXHeading", title: oneMegabyteOfText),
            staticText(oneMegabyteOfText),
            FakeNode(role: "AXButton", title: oneMegabyteOfText),
            FakeNode(role: "AXTextArea", title: "Log", value: oneMegabyteOfText),
        ])
        let startTime = Date()
        let pageMap = try pageMap(window)
        let promptText = BrowserPageFormatter.promptText(for: pageMap, visibleFrame: nil, fenceMarker: "f00d", hidesPersonalNumbers: true)
        let elapsedSeconds = Date().timeIntervalSince(startTime)

        #expect(pageMap.mainText.count <= BrowserPageReadingRules.maximumMainTextPieceCharacters)
        #expect(pageMap.headings.allSatisfy { $0.count <= BrowserPageReadingRules.maximumShortTextCharacters })
        #expect(pageMap.elements.allSatisfy { ($0.name?.count ?? 0) <= BrowserPageReadingRules.maximumShortTextCharacters })
        // The value plus its "= “" and "”".
        #expect(pageMap.elements.allSatisfy { ($0.stateText?.count ?? 0) <= BrowserPageReadingRules.maximumShortTextCharacters + 4 })
        #expect(promptText.count < 10_000)
        // A generous bound: the uncapped text took seconds on the main thread.
        #expect(elapsedSeconds < 1)
    }

    @Test func aNamelessPasswordFieldNeverTakesTheTextInsideIt() throws {
        let window = browserWindow(pageNodes: [
            FakeNode(role: "AXTextField", subrole: "AXSecureTextField", children: [staticText("hunter2")]),
        ])
        let pageMap = try pageMap(window)
        #expect(pageMap.elements.map(\.roleName) == ["password field"])
        #expect(pageMap.elements.first?.name == nil)
    }

    @Test func atMostFourHundredControlsAreListed() throws {
        let manyButtons = (1...450).map { button("Button \($0)") }
        let pageMap = try pageMap(browserWindow(pageNodes: manyButtons))
        #expect(pageMap.elements.count == 400)
        #expect(pageMap.elements.last?.number == 400)
        #expect(pageMap.elements.last?.name == "Button 400")
        #expect(pageMap.hasMoreThanListed)
    }

    @Test func atMostFortyHeadingsAreKept() throws {
        let manyHeadings = (1...50).map { FakeNode(role: "AXHeading", title: "Heading \($0)") }
        let pageMap = try pageMap(browserWindow(pageNodes: manyHeadings))
        #expect(pageMap.headings.count == 40)
    }

    @Test func onlyWebAddressesAreKeptForLinks() throws {
        let window = browserWindow(pageNodes: [
            FakeNode(role: "AXLink", title: "Script", linkAddress: "javascript:alert(1)"),
            FakeNode(role: "AXLink", title: "File", linkAddress: "file:///etc/passwd"),
            FakeNode(role: "AXLink", title: "Pricing", linkAddress: "https://example.com/pricing"),
        ])
        let pageMap = try pageMap(window)
        #expect(pageMap.elements.map(\.linkAddress) == [nil, nil, "https://example.com/pricing"])
    }

    @Test func aPasswordFieldIsListedWithoutItsValue() throws {
        let window = browserWindow(pageNodes: [
            FakeNode(role: "AXTextField", subrole: "AXSecureTextField", title: "Password", value: "hunter2"),
        ])
        let pageMap = try pageMap(window)
        #expect(pageMap.elements.map(\.roleName) == ["password field"])
        #expect(pageMap.elements.first?.stateText == nil)
    }

    @Test func aDisabledControlIsMarked() throws {
        let pageMap = try pageMap(browserWindow(pageNodes: [FakeNode(role: "AXButton", title: "Submit", isEnabled: false)]))
        #expect(pageMap.elements.first?.isEnabled == false)
    }

    @Test func theProductionSourceCanFindElementNumberNAgain() throws {
        let submitButton = button("Submit")
        let window = browserWindow(pageNodes: [button("Cancel"), submitButton])
        let builtReading = BrowserPageMapBuilder.reading(from: makeWalker().walkWholePage(windowNode: window), windowTitle: nil)
        #expect(builtReading.elementNodes.count == 2)
        #expect(builtReading.elementNodes[1] === submitButton)
    }

    // MARK: - Pages not read

    @Test func aWindowWithNoWebAreaIsNotRead() {
        let window = FakeNode(role: "AXWindow", children: [button("OK")])
        #expect(readPage(window) == .notRead(reason: BrowserPageReadingRules.couldNotReadReason))
    }

    @Test func theReasonsAPageIsntReadAreTheModelsToAct() async {
        #expect(BrowserPageReadingRules.notABrowserReason == "read_page works in a browser; use the screenshot and the controls list.")
        #expect(BrowserPageReadingRules.keptPrivateReason == "not read: this page is kept private.")
        #expect(BrowserPageReadingRules.couldNotReadReason == "couldn't read this page; use the screenshot and the controls list.")

        var privateWebsiteChecks = 0
        func refusalReason(isElfhubInFront: Bool = false, isBlocklistedApp: Bool = false, isBrowser: Bool = true, isPrivate: Bool = false) async -> String? {
            await BrowserPageReadingRules.refusalReason(
                isElfhubInFront: isElfhubInFront,
                isBlocklistedApp: isBlocklistedApp,
                isBrowser: isBrowser,
                isShowingPrivateWebsite: {
                    privateWebsiteChecks += 1
                    return isPrivate
                }
            )
        }
        #expect(await refusalReason() == nil)
        #expect(await refusalReason(isBrowser: false) == BrowserPageReadingRules.notABrowserReason)
        #expect(await refusalReason(isPrivate: true) == BrowserPageReadingRules.keptPrivateReason)
        #expect(await refusalReason(isBlocklistedApp: true) == BrowserPageReadingRules.keptPrivateReason)
        #expect(await refusalReason(isElfhubInFront: true, isBrowser: false) == BrowserPageReadingRules.keptPrivateReason)
        // Only a browser that may be read has its windows looked at.
        privateWebsiteChecks = 0
        _ = await refusalReason(isBrowser: false)
        _ = await refusalReason(isBlocklistedApp: true)
        #expect(privateWebsiteChecks == 0)
    }
}
