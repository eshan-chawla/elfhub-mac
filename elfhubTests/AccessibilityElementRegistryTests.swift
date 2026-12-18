//
//  AccessibilityElementRegistryTests.swift
//  elfhubTests
//
//  The run's own app window, read front or not, with an id for each
//  control: tested on fake trees and fake elements (never a real app). A
//  background app's window is listed while the user works in another app,
//  ids resolve until the next list (the same control keeps its id), and
//  elfhub's own window and apps kept private are never read.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

/// A control that records what was done to it; never a real app's.
final class FakeActionableElement: AccessibilityActionableElement, @unchecked Sendable {
    var facts: AccessibilityElementFacts?
    var pressCount = 0
    var textValuesSet: [String] = []
    var pressSucceeds = true

    init(facts: AccessibilityElementFacts? = nil) {
        self.facts = facts
    }

    var identityHash: Int { ObjectIdentifier(self).hashValue }
    func isSameElement(as otherElement: AccessibilityActionableElement) -> Bool { otherElement === self }
    func press() -> Bool {
        pressCount += 1
        return pressSucceeds
    }
    func setTextValue(_ text: String) -> Bool {
        textValuesSet.append(text)
        return true
    }
    func currentFacts() -> AccessibilityElementFacts? { facts }

    static func facts(role: String, title: String?, bundleIdentifier: String, isSecureTextField: Bool = false, isInsideWebContent: Bool = false) -> AccessibilityElementFacts {
        AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: CGRect(x: 100, y: 100, width: 60, height: 20),
            role: role,
            subrole: isSecureTextField ? "AXSecureTextField" : nil,
            title: title,
            isSecureTextField: isSecureTextField,
            isDefaultButton: false,
            owningApplicationBundleIdentifier: bundleIdentifier,
            isInsideWebContent: isInsideWebContent
        )
    }
}

@MainActor
struct AccessibilityElementRegistryTests {
    typealias FakeNode = AccessibilitySnapshotWalkTests.FakeNode

    static let mail = ComputerUseRunApplication(processIdentifier: 501, bundleIdentifier: "com.apple.mail", name: "Mail")
    static let notes = ComputerUseRunApplication(processIdentifier: 502, bundleIdentifier: "com.apple.Notes", name: "Notes")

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

    private func fakeWalker() -> AccessibilityTreeWalker<FakeNode> {
        AccessibilityTreeWalker<FakeNode>(
            readNode: { node in
                AccessibilityWalkedNode(
                    role: node.role,
                    element: AccessibilitySnapshotElement(
                        role: node.role,
                        title: node.title.isEmpty ? nil : node.title,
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

    private func registered(_ title: String, handle: FakeActionableElement = FakeActionableElement()) -> AccessibilityRegisteredElement {
        AccessibilityRegisteredElement(
            element: AccessibilitySnapshotElement(
                role: "AXButton",
                title: title,
                value: nil,
                frameInCoreGraphicsGlobalCoordinates: CGRect(x: 100, y: 100, width: 60, height: 20),
                isEnabled: true,
                isSecureTextField: false
            ),
            application: Self.mail,
            isInWebContent: false,
            handle: handle
        )
    }

    @Test func aBackgroundAppsWindowIsSnapshotted() {
        // The user is typing in Notes; the run's app is Mail, behind it.
        let runApplication = AccessibilityRunApplicationWindow.runApplication(
            current: Self.mail,
            frontmost: Self.notes,
            userIsWorkingAlongside: true,
            mayRead: { _ in true }
        )
        #expect(runApplication == Self.mail)
        // Nobody working alongside: the run follows the app in front, as before.
        #expect(AccessibilityRunApplicationWindow.runApplication(current: Self.mail, frontmost: Self.notes, userIsWorkingAlongside: false, mayRead: { _ in true }) == Self.notes)

        let sendButton = FakeNode(role: "AXButton", title: "Send", frame: CGRect(x: 2000, y: 100, width: 60, height: 20))
        let webArea = FakeNode(role: "AXWebArea", children: [FakeNode(role: "AXLink", title: "Unsubscribe", frame: CGRect(x: 120, y: 300, width: 80, height: 20))])
        let window = FakeNode(role: "AXWindow", children: [sendButton, webArea])
        var handledNodes: [FakeNode] = []
        let windowSnapshot = AccessibilityRunApplicationWindow.windowSnapshot(
            of: window,
            walker: fakeWalker(),
            application: Self.mail,
            windowTitle: "New Message",
            windowFrame: nil,
            isInFront: false,
            makeHandle: { node in
                handledNodes.append(node)
                return FakeActionableElement()
            }
        )
        #expect(!windowSnapshot.isInFront)
        #expect(windowSnapshot.snapshot.applicationName == "Mail")
        #expect(windowSnapshot.controls.map(\.element.title).contains("Send"))
        #expect(handledNodes.contains { $0 === sendButton })
        // The page's link is web content; the native button isn't.
        #expect(windowSnapshot.controls.first { $0.element.title == "Unsubscribe" }?.isInWebContent == true)
        #expect(windowSnapshot.controls.first { $0.element.title == "Send" }?.isInWebContent == false)

        // Listed with its id even though it's off this screen (no point).
        let registry = AccessibilityElementRegistry()
        var snapshot = windowSnapshot.snapshot
        snapshot.elementIdentifiers = registry.register(windowSnapshot.controls)
        let listText = AccessibilitySnapshotFormatter.promptText(
            for: snapshot,
            screenCapture: capture,
            convention: .imagePixels,
            fenceMarker: "f00d",
            introduction: AccessibilityRunApplicationWindow.notInFrontIntroduction
        )
        let sendIndex = windowSnapshot.controls.firstIndex { $0.element.title == "Send" } ?? 0
        let sendIdentifier = snapshot.elementIdentifiers[sendIndex] ?? ""
        #expect(listText.contains("- [\(sendIdentifier)] button “Send”\n"))
        #expect(listText.contains("press_control or set_text with its [id]"))
        #expect(listText.contains("not in front"))
    }

    @Test func rowsCarryIdsThatResolveUntilTheNextSnapshot() throws {
        let registry = AccessibilityElementRegistry()
        let sendHandle = FakeActionableElement()
        let deleteHandle = FakeActionableElement()
        let firstIdentifiers = registry.register([registered("Send", handle: sendHandle), registered("Delete", handle: deleteHandle)])
        #expect(firstIdentifiers == ["c1", "c2"])
        #expect(registry.element(for: "c1")?.element.title == "Send")
        #expect(registry.element(for: "[C2]")?.element.title == "Delete")

        // The next list: Send is still there (same element, same id), Delete
        // is gone (its id no longer resolves), a new control gets a new id.
        let replyHandle = FakeActionableElement()
        let secondIdentifiers = registry.register([registered("Reply", handle: replyHandle), registered("Send", handle: sendHandle)])
        #expect(secondIdentifiers == ["c3", "c1"])
        #expect(registry.element(for: "c1")?.handle === sendHandle)
        #expect(registry.element(for: "c2") == nil)
        #expect(registry.element(for: "c3")?.element.title == "Reply")

        // A list without ids: nothing resolves.
        registry.clear()
        #expect(registry.element(for: "c1") == nil)

        // The row shows its id before the role.
        var snapshot = AccessibilitySnapshot(
            applicationName: "Mail",
            windowTitle: nil,
            elements: [registered("Send").element],
            wasTruncated: false
        )
        snapshot.elementIdentifiers = ["c7"]
        let listText = AccessibilitySnapshotFormatter.promptText(for: snapshot, screenCapture: capture, convention: .imagePixels, fenceMarker: "f00d")
        #expect(listText.contains("- [c7] button “Send” at ("))
        // Without ids, rows read as before.
        snapshot.elementIdentifiers = []
        let plainText = AccessibilitySnapshotFormatter.promptText(for: snapshot, screenCapture: capture, convention: .imagePixels, fenceMarker: "f00d")
        #expect(plainText.contains("- button “Send” at ("))
        #expect(!plainText.contains("press_control"))
    }

    @Test func privacyBlockedAppsAreStillNeverRead() {
        let ownProcessIdentifier = ProcessInfo.processInfo.processIdentifier
        let elfhubItself = ComputerUseRunApplication(processIdentifier: ownProcessIdentifier, bundleIdentifier: "com.elfhub.os", name: "elfhub")
        let bank = ComputerUseRunApplication(processIdentifier: 777, bundleIdentifier: "com.example.bank", name: "Bank")
        #expect(AccessibilityRunApplicationWindow.refusalReason(for: elfhubItself, ownProcessIdentifier: ownProcessIdentifier, isPrivacyBlocked: false) != nil)
        #expect(AccessibilityRunApplicationWindow.refusalReason(for: bank, ownProcessIdentifier: ownProcessIdentifier, isPrivacyBlocked: true) != nil)
        #expect(AccessibilityRunApplicationWindow.refusalReason(for: Self.mail, ownProcessIdentifier: ownProcessIdentifier, isPrivacyBlocked: false) == nil)

        let mayRead: (ComputerUseRunApplication) -> Bool = { application in
            AccessibilityRunApplicationWindow.refusalReason(
                for: application,
                ownProcessIdentifier: ownProcessIdentifier,
                isPrivacyBlocked: application.bundleIdentifier == "com.example.bank"
            ) == nil
        }
        // A private app or elfhub in front never becomes the run's app, even
        // with nobody working alongside, and the run keeps its own.
        #expect(AccessibilityRunApplicationWindow.runApplication(current: Self.mail, frontmost: bank, userIsWorkingAlongside: false, mayRead: mayRead) == Self.mail)
        #expect(AccessibilityRunApplicationWindow.runApplication(current: Self.mail, frontmost: elfhubItself, userIsWorkingAlongside: false, mayRead: mayRead) == Self.mail)
        #expect(AccessibilityRunApplicationWindow.runApplication(current: nil, frontmost: bank, userIsWorkingAlongside: false, mayRead: mayRead) == nil)
    }
}
