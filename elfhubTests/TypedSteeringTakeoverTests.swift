//
//  TypedSteeringTakeoverTests.swift
//  elfhubTests
//
//  Typing to the running screen agent in elfhub's own chat is not taking
//  over: focusing the composer during a run already counts as addressing
//  the run (not only once the draft changes), and while the user addresses
//  it, the step's interruption monitor ignores keys that go to elfhub's
//  key window and clicks over it. Input anywhere else still takes over.
//  Events are made, never posted.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
private final class NeverInstalledEventTap: InterruptionEventTap {
    func reenable() {}
    func remove() {}
}

@MainActor
struct TypedSteeringTakeoverTests {

    @Test func focusingTheComposerDuringTheChatsRunAddressesTheRun() {
        #expect(TextChatViewModel.focusingTheComposerAddressesTheRun(
            isFocused: true, isResponding: true, isComputerUseRunActive: true, runTakesTypedWordsFromThisChat: true
        ))
        // Losing focus, no run, or a run that takes words from another chat: nothing.
        #expect(!TextChatViewModel.focusingTheComposerAddressesTheRun(
            isFocused: false, isResponding: true, isComputerUseRunActive: true, runTakesTypedWordsFromThisChat: true
        ))
        #expect(!TextChatViewModel.focusingTheComposerAddressesTheRun(
            isFocused: true, isResponding: true, isComputerUseRunActive: false, runTakesTypedWordsFromThisChat: true
        ))
        #expect(!TextChatViewModel.focusingTheComposerAddressesTheRun(
            isFocused: true, isResponding: true, isComputerUseRunActive: true, runTakesTypedWordsFromThisChat: false
        ))
        #expect(!TextChatViewModel.focusingTheComposerAddressesTheRun(
            isFocused: true, isResponding: false, isComputerUseRunActive: true, runTakesTypedWordsFromThisChat: true
        ))
    }

    @Test func inputToElfhubsKeyWindowCountsOnlyWhileTheUserAddressesTheRun() {
        let coordinator = ScreenActionCoordinator.withThrowawayPreferences()
        coordinator.ownWindowHasKeyboardFocus = { true }
        let composerFrame = CGRect(x: 0, y: 0, width: 400, height: 300)
        coordinator.ownKeyWindowContainsPoint = { composerFrame.contains($0) }
        let runIdentifier = coordinator.beginComputerUseRun()
        defer { coordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }

        // Not addressing the run: the same keys and clicks take over, as before.
        #expect(!coordinator.usersInputGoesToElfhubWhileAddressingTheRun(eventType: .keyDown, coreGraphicsLocation: .zero))
        #expect(!coordinator.usersInputGoesToElfhubWhileAddressingTheRun(eventType: .leftMouseDown, coreGraphicsLocation: CGPoint(x: 10, y: 10)))

        coordinator.noteUserIsTypingToTheRun()
        #expect(coordinator.usersInputGoesToElfhubWhileAddressingTheRun(eventType: .keyDown, coreGraphicsLocation: .zero))
        #expect(coordinator.usersInputGoesToElfhubWhileAddressingTheRun(eventType: .leftMouseDown, coreGraphicsLocation: CGPoint(x: 10, y: 10)))
        // A click outside elfhub's key window is still taking over.
        #expect(!coordinator.usersInputGoesToElfhubWhileAddressingTheRun(eventType: .leftMouseDown, coreGraphicsLocation: CGPoint(x: 900, y: 900)))
        // Keys that go to another app (elfhub hasn't got the keyboard) too.
        coordinator.ownWindowHasKeyboardFocus = { false }
        #expect(!coordinator.usersInputGoesToElfhubWhileAddressingTheRun(eventType: .keyDown, coreGraphicsLocation: .zero))
    }

    @Test func theMonitorIgnoresInputToElfhubWhileTheUserAddressesTheRun() throws {
        let monitor = UserInterruptionMonitor(makeEventTap: { _, _ in NeverInstalledEventTap() }, waitForDrainPoll: { _ in throw CancellationError() })
        var takeovers = 0
        monitor.onUserTookControl = { takeovers += 1 }
        monitor.start(mode: .stopActionsOnEscapeOrUserInput)
        defer { monitor.stop() }

        let letterKey = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        let click = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: CGPoint(x: 10, y: 10), mouseButton: .left))

        var goesToElfhub = true
        monitor.isInputForElfhubWhileAddressingTheRun = { _, _ in goesToElfhub }
        #expect(monitor.handleEventTap(eventType: .keyDown, event: letterKey) != nil)
        #expect(monitor.handleEventTap(eventType: .leftMouseDown, event: click) != nil)
        #expect(takeovers == 0)

        // Anywhere else it is taking over, as before.
        goesToElfhub = false
        _ = monitor.handleEventTap(eventType: .keyDown, event: letterKey)
        #expect(takeovers == 1)
    }
}
