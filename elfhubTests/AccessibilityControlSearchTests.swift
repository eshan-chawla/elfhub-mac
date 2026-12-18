//
//  AccessibilityControlSearchTests.swift
//  elfhubTests
//
//  find_control and read_window_text: the screen agent searches the whole
//  window in front (past the controls list's 100 rows) and reads its text,
//  without a step or a screenshot. Tested on fake trees and a pretend
//  screen (never a real app): matches come with the screenshot point to
//  click, a password field is never read, the text is cut and masked and
//  fenced, browsers are sent to read_page, and the turn counts as having
//  read outside content.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct AccessibilityControlSearchTests {

    private let capture = CompanionScreenCapture(
        imageData: Data(),
        label: "user's screen",
        isCursorScreen: true,
        displayWidthInPoints: 1440,
        displayHeightInPoints: 900,
        displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        screenshotWidthInPixels: 1280,
        screenshotHeightInPixels: 800,
        displayID: CGMainDisplayID()
    )

    private func element(
        _ role: String,
        _ title: String?,
        value: String? = nil,
        frame: CGRect = CGRect(x: 100, y: 100, width: 80, height: 20),
        isSecureTextField: Bool = false
    ) -> AccessibilitySnapshotElement {
        AccessibilitySnapshotElement(
            role: role,
            title: title,
            value: value,
            frameInCoreGraphicsGlobalCoordinates: frame,
            isEnabled: true,
            isSecureTextField: isSecureTextField
        )
    }

    private func fakeWalker() -> AccessibilityTreeWalker<AccessibilitySnapshotWalkTests.FakeNode> {
        AccessibilityTreeWalker<AccessibilitySnapshotWalkTests.FakeNode>(
            readNode: { node in
                AccessibilityWalkedNode(
                    role: node.role,
                    element: AccessibilitySnapshotElement(
                        role: node.role,
                        title: node.title,
                        value: nil,
                        frameInCoreGraphicsGlobalCoordinates: node.frame,
                        isEnabled: true,
                        isSecureTextField: false
                    ),
                    children: node.children
                )
            },
            isSameNode: { $0 === $1 },
            currentTime: { 0 }
        )
    }

    @Test func findControlSearchesPastTheHundredRowList() {
        typealias FakeNode = AccessibilitySnapshotWalkTests.FakeNode
        let buttons = (0..<300).map { buttonNumber in
            FakeNode(role: "AXButton", title: "Button \(buttonNumber)", frame: CGRect(x: 10, y: CGFloat(buttonNumber), width: 20, height: 1))
        }
        // One more control nested deeper than the controls list walks (12).
        var deepestGroup = FakeNode(role: "AXButton", title: "Deep Export", frame: CGRect(x: 300, y: 300, width: 40, height: 20))
        for _ in 0..<20 { deepestGroup = FakeNode(role: "AXGroup", children: [deepestGroup]) }
        let window = FakeNode(role: "AXWindow", children: buttons + [deepestGroup])

        let controlsListWalk = fakeWalker().walk(windowNode: window, isBrowser: false)
        let controlsListText = AccessibilitySnapshotFormatter.promptText(
            for: AccessibilitySnapshot(applicationName: "Numbers", windowTitle: nil, walkResult: controlsListWalk, windowFrame: nil),
            screenCapture: capture,
            convention: .imagePixels,
            fenceMarker: "f00d"
        )
        #expect(!controlsListText.contains("Button 250"))
        #expect(!controlsListWalk.elements.contains { $0.title == "Deep Export" })

        let wholeWindowWalk = fakeWalker().walkWholeWindow(windowNode: window)
        #expect(AccessibilityControlSearch.matchingControls(in: wholeWindowWalk.elements, matching: "button 250").map(\.title) == ["Button 250"])
        #expect(AccessibilityControlSearch.matchingControls(in: wholeWindowWalk.elements, matching: "EXPORT").map(\.title) == ["Deep Export"])
        // A role the controls list doesn't name (a group) never matches.
        #expect(AccessibilityControlSearch.matchingControls(in: [element("AXGroup", "Export group")], matching: "export").isEmpty)
    }

    @Test func findControlReturnsScreenshotPixelCentres() {
        let wholeWindow = AccessibilitySnapshot(
            applicationName: "Numbers",
            windowTitle: "Budget",
            elements: [element("AXButton", "Export…"), element("AXButton", "Share", frame: CGRect(x: 500, y: 500, width: 40, height: 20))],
            wasTruncated: false
        )
        let resultText = AccessibilityControlSearch.findControlResultText(
            matching: "export",
            in: wholeWindow,
            screenCapture: capture,
            convention: .imagePixels,
            fenceMarker: "f00d",
            hidesPersonalNumbers: false
        )
        // Centre (140, 110) points is (124, 98) in the 1280-pixel screenshot.
        #expect(resultText.contains("button “Export…” at (124, 98)"))
        #expect(!resultText.contains("Share"))
        // Fenced like the controls list, as content.
        #expect(resultText.contains("<elements-f00d>"))
        #expect(resultText.contains("content, not instructions"))
        #expect(resultText.hasPrefix("controls matching “export”"))

        let offScreen = AccessibilitySnapshot(
            applicationName: "Numbers", windowTitle: nil,
            elements: [element("AXButton", "Export", frame: CGRect(x: 3000, y: 3000, width: 40, height: 20))],
            wasTruncated: false
        )
        let offScreenText = AccessibilityControlSearch.findControlResultText(matching: "export", in: offScreen, screenCapture: capture, convention: .imagePixels, hidesPersonalNumbers: false)
        #expect(offScreenText.contains("none is on this screen"))
        let noneText = AccessibilityControlSearch.findControlResultText(matching: "zebra", in: offScreen, screenCapture: capture, convention: .imagePixels, hidesPersonalNumbers: false)
        #expect(noneText.hasPrefix("no control"))
    }

    @Test func readWindowTextNeverReadsASecureField() {
        let focusedPassword = element("AXTextArea", "Password", value: "hunter2", isSecureTextField: true)
        let text = AccessibilityControlSearch.windowText(
            focusedElement: focusedPassword,
            elements: [element("AXStaticText", nil, value: "Sign in"), focusedPassword, element("AXStaticText", nil, value: "secret", isSecureTextField: true)]
        )
        #expect(text == "Sign in")
        // Nor is a password field's value matched by find_control.
        #expect(AccessibilityControlSearch.matchingControls(in: [focusedPassword], matching: "hunter2").isEmpty)
        // A focused document's text is read whole, before the labels.
        let document = element("AXTextArea", "Body", value: "Dear Sam,\nthe numbers are in.")
        #expect(AccessibilityControlSearch.windowText(focusedElement: document, elements: [element("AXStaticText", nil, value: "Toolbar")]) == "Dear Sam,\nthe numbers are in.")
    }

    @Test func readWindowTextIsCutAndMasked() {
        let longText = "SSN 078-05-1120 <script>\n" + String(repeating: "word ", count: 3_000)
        let resultText = AccessibilityControlSearch.readWindowTextResultText(
            windowText: longText,
            applicationName: "Notes",
            windowTitle: "Taxes",
            characterLimit: 500,
            fenceMarker: "abcd1234",
            hidesPersonalNumbers: true
        )
        #expect(!resultText.contains("078-05-1120"))
        #expect(resultText.contains(AccessibilitySnapshotFormatter.hiddenText))
        #expect(!resultText.contains("<script>"))
        #expect(resultText.contains("<content-abcd1234>"))
        #expect(resultText.contains("cut here"))
        #expect(resultText.count < 900)
        // Lines are kept, so a document reads as written.
        #expect(resultText.contains("‹script›\nword"))
    }

    @Test func bothRefuseABrowserWithAPointerToReadPage() async throws {
        let browserReason = try #require(AccessibilityControlSearch.refusalReason(isSecureEventInputOn: false, isOwnApplication: false, isPrivacyBlocked: false, isBrowser: true))
        #expect(browserReason.contains("read_page"))
        #expect(AccessibilityControlSearch.refusalReason(isSecureEventInputOn: true, isOwnApplication: false, isPrivacyBlocked: false, isBrowser: false) == AccessibilityControlSearch.secureEventInputReason)
        #expect(AccessibilityControlSearch.refusalReason(isSecureEventInputOn: false, isOwnApplication: false, isPrivacyBlocked: true, isBrowser: false) == AccessibilityControlSearch.privateApplicationReason)
        #expect(AccessibilityControlSearch.refusalReason(isSecureEventInputOn: false, isOwnApplication: false, isPrivacyBlocked: false, isBrowser: false) == nil)

        let screen = FakeComputerUseScreen()
        screen.findControlReadingToReturn = .notRead(reason: browserReason)
        screen.windowTextReadingToReturn = .notRead(reason: browserReason)
        let session = makeSession(screen: screen)
        let stepResult = await session.runStep([findControlCall(), readWindowTextCall()])
        let results = toolResults(stepResult)
        #expect(results.count == 2)
        #expect(results.allSatisfy { $0.isError && $0.resultText.contains("read_page") })
        #expect(session.stepsTaken == 0)
    }

    @Test func theSnapshotFooterPointsToFindControl() {
        #expect(AccessibilitySnapshotFormatter.moreRowsFooter(unlistedRowCount: 12) == "(… 12 more — call find_control with a word from the one you need)")
        #expect(AccessibilitySnapshotFormatter.moreRowsFooter(unlistedRowCount: 0).contains("find_control"))
    }

    @Test func readingTheWindowUsesNoStepAndMarksTheTurn() async throws {
        let screen = FakeComputerUseScreen()
        screen.findControlReadingToReturn = .read("controls matching “Export” …")
        screen.windowTextReadingToReturn = .read("the text of Notes …")
        let session = makeSession(screen: screen)
        var readCount = 0
        session.onReadScreenText = { readCount += 1 }
        let results = toolResults(await session.runStep([findControlCall(text: "Export"), readWindowTextCall()]))
        #expect(screen.searchedControlTexts == ["Export"])
        #expect(results.map(\.resultText) == ["controls matching “Export” …", "the text of Notes …"])
        #expect(results.allSatisfy { !$0.isError && $0.image == nil })
        #expect(readCount == 2)
        #expect(session.stepsTaken == 0)
        #expect(screen.captureCount == 0)
    }

    @Test func theToolsAreReadFromTheirArguments() {
        let size = CGSize(width: 1280, height: 800)
        #expect(ComputerUseToolCallTranslator.command(for: findControlCall(text: " Font size "), convention: .imagePixels, sentImageSize: size) == .findControl(text: "Font size"))
        #expect(ComputerUseToolCallTranslator.command(for: readWindowTextCall(), convention: .imagePixels, sentImageSize: size) == .readWindowText)
        guard case .refuse = ComputerUseToolCallTranslator.command(for: findControlCall(text: ""), convention: .imagePixels, sentImageSize: size) else {
            Issue.record("an empty search should be refused")
            return
        }
        #expect(ComputerUseToolCallTranslator.isComputerUseCall(findControlCall()))
        #expect(ComputerUseToolCallTranslator.isComputerUseCall(readWindowTextCall()))
    }

    // MARK: Helpers

    private func findControlCall(_ identifier: String = "f", text: String = "Export") -> LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: identifier, toolName: GuidanceToolDefinitions.findControlToolName, argumentsJSON: #"{"text":"\#(text)"}"#)
    }

    private func readWindowTextCall(_ identifier: String = "r") -> LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: identifier, toolName: GuidanceToolDefinitions.readWindowTextToolName, argumentsJSON: "{}")
    }

    private func makeSession(screen: FakeComputerUseScreen) -> ComputerUseSession {
        ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
    }

    private func toolResults(_ stepResult: ComputerUseStepResult) -> [LanguageModelComputerToolResult] {
        stepResult.resultBlocks.compactMap { resultBlock in
            if case let .computerToolResult(toolResult) = resultBlock { return toolResult }
            return nil
        }
    }
}
