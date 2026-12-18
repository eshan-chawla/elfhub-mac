//
//  MenuBarPathResolverTests.swift
//  elfhubTests
//
//  choose_menu_item on fake menus (never a real app's): a path matches
//  ignoring case and a trailing "…", a greyed-out item is refused by name,
//  a missing level lists what's there (fenced, as screen text), a Delete
//  item asks like a Delete button, and choosing presses only the item —
//  the pointer never moves and nothing is typed.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct MenuBarPathResolverTests {

    final class FakeMenuNode: MenuBarNode {
        let title: String
        let isEnabled: Bool
        let fakeChildren: [FakeMenuNode]
        var pressCount = 0
        var children: [MenuBarNode] { fakeChildren }

        init(_ title: String, isEnabled: Bool = true, _ fakeChildren: [FakeMenuNode] = []) {
            self.title = title
            self.isEnabled = isEnabled
            self.fakeChildren = fakeChildren
        }

        func press() -> Bool {
            pressCount += 1
            return true
        }
    }

    private let exportAsPDF = FakeMenuNode("PDF…")
    private let deleteItem = FakeMenuNode("Move to Trash")
    private lazy var menuBar = FakeMenuNode("", [
        FakeMenuNode("Apple", [FakeMenuNode("About This Mac")]),
        FakeMenuNode("File", [
            FakeMenuNode("New"),
            FakeMenuNode(""),
            FakeMenuNode("Export To", [exportAsPDF, FakeMenuNode("Word…"), FakeMenuNode("Excel…", isEnabled: false)]),
            FakeMenuNode("Delete Document…"),
            deleteItem,
        ]),
        FakeMenuNode("Edit", [FakeMenuNode("Undo", isEnabled: false), FakeMenuNode("Copy")]),
    ])

    @Test mutating func aPathWithAnEllipsisMatches() throws {
        for writtenPath in ["File > Export To > PDF…", "file › export to › pdf...", "FILE>Export to>PDF"] {
            let path = try #require(MenuBarPathResolver.pathTitles(from: writtenPath))
            guard case let .found(node) = MenuBarPathResolver.resolve(path: path, in: menuBar) else {
                Issue.record("\(writtenPath) should be found")
                continue
            }
            #expect(node === exportAsPDF)
        }
        #expect(MenuBarPathResolver.pathTitles(from: "Export") == nil)
        #expect(MenuBarPathResolver.pathTitles(from: " > ") == nil)
    }

    @Test mutating func aGreyedOutItemIsRefusedByName() throws {
        let resolution = MenuBarPathResolver.resolve(path: ["File", "Export To", "Excel"], in: menuBar)
        guard case let .disabled(title) = resolution else {
            Issue.record("expected disabled, got \(resolution)")
            return
        }
        #expect(title == "Excel…")
        let refusal = try #require(MenuBarPathResolver.refusalText(for: resolution, listsAvailableTitles: true, hidesPersonalNumbers: false))
        #expect(refusal.contains("“Excel…” is greyed out"))
        #expect(!MenuBarPathResolver.choose(path: ["File", "Export To", "Excel"], in: menuBar))
    }

    @Test mutating func aMissingLevelListsWhatIsThere() throws {
        let resolution = MenuBarPathResolver.resolve(path: ["File", "Export As", "PDF"], in: menuBar)
        guard case let .notFound(missingTitle, available) = resolution else {
            Issue.record("expected notFound, got \(resolution)")
            return
        }
        #expect(missingTitle == "Export As")
        // Separators (no title) aren't listed.
        #expect(available == ["New", "Export To", "Delete Document…", "Move to Trash"])
        let refusal = try #require(MenuBarPathResolver.refusalText(for: resolution, listsAvailableTitles: true, hidesPersonalNumbers: false, fenceMarker: "beef"))
        #expect(refusal.contains("there's no “Export As”"))
        #expect(refusal.contains("<content-beef>"))
        #expect(refusal.contains("Export To"))
        // In a browser the titles aren't listed (History names visited pages).
        let browserRefusal = try #require(MenuBarPathResolver.refusalText(for: resolution, listsAvailableTitles: false, hidesPersonalNumbers: false))
        #expect(!browserRefusal.contains("Export To"))
        // A path that stops at a submenu says what it holds.
        guard case .endsAtASubmenu = MenuBarPathResolver.resolve(path: ["File", "Export To"], in: menuBar) else {
            Issue.record("a submenu isn't a command")
            return
        }
    }

    @Test func deleteInAMenuNeedsConfirmationLikeADeleteButton() {
        func decision(_ action: CompanionScreenAction) -> ScreenActionConsentDecision {
            ConsentPolicy.evaluate(ScreenActionConsentContext(
                action: action,
                targetElementFacts: nil,
                frontmostApplicationBundleIdentifier: "com.apple.iWork.Pages",
                isTargetApplicationPrivacyBlocked: false,
                userUtterance: "export this document as a pdf"
            ))
        }
        let menuDecision = decision(.chooseMenuItem(path: ["File", "Delete Document…"]))
        let buttonDecision = decision(.click(screenshotPixel: CGPoint(x: 10, y: 10), label: "Delete Document", screenNumber: nil))
        guard case let .requiresExplicitConfirmation(menuReason) = menuDecision,
              case let .requiresExplicitConfirmation(buttonReason) = buttonDecision else {
            Issue.record("both should ask: \(menuDecision), \(buttonDecision)")
            return
        }
        #expect(menuReason == buttonReason)
        #expect(decision(.chooseMenuItem(path: ["File", "Export To", "PDF…"])) == .proceedWithPreview)
        // The user's own words authorize it, as for a button.
        let authorized = ConsentPolicy.evaluate(ScreenActionConsentContext(
            action: .chooseMenuItem(path: ["File", "Delete Document…"]),
            targetElementFacts: nil,
            frontmostApplicationBundleIdentifier: "com.apple.iWork.Pages",
            isTargetApplicationPrivacyBlocked: false,
            userUtterance: "delete this document"
        ))
        #expect(authorized == .proceedWithPreview)
    }

    @Test mutating func choosingAMenuItemNeverMovesThePointer() {
        let action = CompanionScreenAction.chooseMenuItem(path: ["File", "Move to Trash"])
        // No point to aim at: no pointer preview, no click, no held keys.
        #expect(ComputerUseSession.clickTargetPixel(of: action) == nil)
        #expect(ComputerUseRunTraceStep.targetScreenshotPixel(of: action) == nil)
        // Only the item itself is pressed; no menu on the way is opened.
        #expect(MenuBarPathResolver.choose(path: ["file", "move to trash"], in: menuBar))
        #expect(deleteItem.pressCount == 1)
        #expect(menuBar.fakeChildren.allSatisfy { $0.pressCount == 0 })
        // elfhub's own window having the keyboard makes it the user's step.
        #expect(ScreenActionCoordinator.usersStepReasonForOwnWindow(action: action, ownWindowIsAtTargetPoint: false, ownWindowIsAtDragEndPoint: false, ownWindowHasKeyboardFocus: true) != nil)
    }

    @Test func aPathThatIsntThereIsAnsweredWithoutAStep() async throws {
        let screen = FakeComputerUseScreen()
        screen.menuPathRefusalToReturn = ("there's no “Export As” there.", true)
        let session = ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
        var readCount = 0
        session.onReadScreenText = { readCount += 1 }
        let menuCall = LanguageModelToolCall(toolCallIdentifier: "m", toolName: GuidanceToolDefinitions.chooseMenuItemToolName, argumentsJSON: #"{"path":"File > Export As > PDF"}"#)
        let stepResult = await session.runStep([menuCall])
        let results = stepResult.resultBlocks.compactMap { resultBlock -> LanguageModelComputerToolResult? in
            if case let .computerToolResult(toolResult) = resultBlock { return toolResult }
            return nil
        }
        let result = try #require(results.first)
        #expect(result.isError)
        #expect(result.resultText.contains("Export As"))
        #expect(screen.performedActions.isEmpty)
        #expect(readCount == 1)
        // Found: it goes through perform like any step.
        screen.menuPathRefusalToReturn = nil
        _ = await session.runStep([LanguageModelToolCall(toolCallIdentifier: "n", toolName: GuidanceToolDefinitions.chooseMenuItemToolName, argumentsJSON: #"{"path":"File > Export To > PDF…"}"#)])
        #expect(screen.performedActions == [.chooseMenuItem(path: ["File", "Export To", "PDF…"])])
    }

    // MARK: Review nits

    /// While the screen is locked, asleep or another user's, the menu bar's
    /// titles aren't read for a refusal: the step goes to the gate, which
    /// hands it to the user.
    @Test func aLockedScreensMenuTitlesAreNeverRead() async {
        let screen = FakeComputerUseScreen()
        screen.menuPathRefusalToReturn = ("there's no “Export As” there", true)
        screen.screenUnavailabilityToReturn = .screenLocked
        let session = ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
        var readCount = 0
        session.onReadScreenText = { readCount += 1 }
        _ = await session.runStep([LanguageModelToolCall(toolCallIdentifier: "m", toolName: GuidanceToolDefinitions.chooseMenuItemToolName, argumentsJSON: #"{"path":"File > Export As"}"#)])
        #expect(readCount == 0)
        #expect(screen.menuPathRefusalCallCount == 0)
    }

    /// In a browser, History and Bookmarks open sites: refused, with a
    /// pointer to open_website (which asks for an address the user didn't name).
    @Test func browserMenusThatOpenSitesAreRefused() {
        #expect(MenuBarPathResolver.browserMenuRefusal(for: ["History", "Example Bank"], isBrowser: true) != nil)
        #expect(MenuBarPathResolver.browserMenuRefusal(for: ["Bookmarks", "Favourites", "News"], isBrowser: true) != nil)
        #expect(MenuBarPathResolver.browserMenuRefusal(for: ["Favorites", "Mail"], isBrowser: true) != nil)
        #expect(MenuBarPathResolver.browserMenuRefusal(for: ["File", "Reopen Closed Tab"], isBrowser: true) != nil)
        #expect(MenuBarPathResolver.browserMenuRefusal(for: ["History", "Example Bank"], isBrowser: true)?.contains("open_website") == true)
        #expect(MenuBarPathResolver.browserMenuRefusal(for: ["File", "New Tab"], isBrowser: true) == nil)
        #expect(MenuBarPathResolver.browserMenuRefusal(for: ["History", "Show All History"], isBrowser: false) == nil)
    }
}
