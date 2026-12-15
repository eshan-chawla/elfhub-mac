//
//  ComputerUseWakeGuard.swift
//  elfhub
//
//  A run on the user's screen keeps the Mac awake from its start to its
//  end — steps, waits, approval cards and the model's thinking — with one
//  power assertion that stops both display sleep and idle system sleep.
//  The Mac can still sleep or lock anyway (a closed lid, Sleep from the
//  Apple menu, low battery, ⌃⌘Q, switching to another user): the guard
//  watches for that during the run and tells ScreenActionCoordinator,
//  which then refuses every further step and ends any wait, so nothing
//  ever fires on the lock screen or in another user's session.
//
//  The real guard sits behind a protocol: the unit-test host gets an inert
//  one (never a real assertion or system observer) and tests use a fake.
//

import AppKit
import CoreGraphics
import Foundation
import IOKit.pwr_mgt
import os

/// Why the screen can't be worked on any more during a run.
enum ComputerUseScreenUnavailability: Equatable, Sendable {
    /// The Mac itself is going to sleep: the turn ends without another
    /// model request, which the sleep would cut off.
    case wentToSleep
    /// Only the display slept; the Mac is still awake.
    case displayWentToSleep
    case screenLocked
    case switchedToAnotherUser

    /// The reason the sub-task ends with, as the user's step: the Elf is
    /// told it and tells the user (nothing resumes on its own).
    var reason: String {
        switch self {
        case .wentToSleep, .displayWentToSleep: return "the Mac went to sleep."
        case .screenLocked: return "the screen locked."
        case .switchedToAnotherUser: return "you switched to another user."
        }
    }

    /// From the login session's state (CGSessionCopyCurrentDictionary):
    /// nil when the session is unlocked and on the console.
    static func fromSessionState(isScreenLocked: Bool, isOnConsole: Bool) -> ComputerUseScreenUnavailability? {
        if isScreenLocked { return .screenLocked }
        if !isOnConsole { return .switchedToAnotherUser }
        return nil
    }
}

/// Thrown by a run's wait that the Mac sleeping or locking ended early.
struct ComputerUseScreenUnavailableError: Error, Equatable {
    let unavailability: ComputerUseScreenUnavailability
}

/// Keeps the Mac awake during a run and reports the screen going away.
@MainActor
protocol ComputerUseWakeGuarding: AnyObject {
    /// Holds the keep-awake assertion; one that's still held is released first.
    func keepAwake()
    func allowSleep()
    func startWatching(onScreenBecameUnavailable: @escaping (ComputerUseScreenUnavailability) -> Void)
    func stopWatching()
    /// The login session right now: locked, or switched away from; nil when
    /// it can be worked on.
    func currentSessionUnavailability() -> ComputerUseScreenUnavailability?
}

enum ComputerUseWakeGuards {
    /// The real guard, except in the unit-test host, which must never hold
    /// the Mac awake or watch the real session.
    static func forThisProcess() -> ComputerUseWakeGuarding {
        CompanionManager.isRunningUnitTests ? InertComputerUseWakeGuard() : SystemComputerUseWakeGuard()
    }
}

/// Does nothing and always finds the session usable: the unit-test host's guard.
final class InertComputerUseWakeGuard: ComputerUseWakeGuarding {
    func keepAwake() {}
    func allowSleep() {}
    func startWatching(onScreenBecameUnavailable: @escaping (ComputerUseScreenUnavailability) -> Void) {}
    func stopWatching() {}
    func currentSessionUnavailability() -> ComputerUseScreenUnavailability? { nil }
}

/// The real guard: an IOKit power assertion, and NSWorkspace and
/// distributed notifications for sleep, lock and user switching.
final class SystemComputerUseWakeGuard: ComputerUseWakeGuarding {
    /// Shown by `pmset -g assertions` and Activity Monitor.
    static let assertionName = "elfhub is working on your screen"
    /// Posted by loginwindow when the screen locks (there's no public
    /// constant for it).
    static let screenIsLockedNotificationName = Notification.Name("com.apple.screenIsLocked")
    /// The session dictionary's lock flag (no public constant either).
    static let sessionScreenIsLockedKey = "CGSSessionScreenIsLocked"

    private var heldAssertionIdentifier: IOPMAssertionID?
    var isHoldingAssertion: Bool { heldAssertionIdentifier != nil }

    private var observations: [(notificationCenter: NotificationCenter, observerToken: NSObjectProtocol)] = []
    private var screenLockNotificationTarget: ScreenLockNotificationTarget?
    private var onScreenBecameUnavailable: ((ComputerUseScreenUnavailability) -> Void)?

    func keepAwake() {
        allowSleep()
        // Never from the unit-test host, even if this guard is made there.
        guard !CompanionManager.isRunningUnitTests else { return }
        var assertionIdentifier = IOPMAssertionID(0)
        // Display sleep held off also holds off idle system sleep.
        let creationResult = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            Self.assertionName as CFString,
            &assertionIdentifier
        )
        if creationResult == kIOReturnSuccess {
            heldAssertionIdentifier = assertionIdentifier
        } else {
            companionLogger.error("Couldn't keep the Mac awake for a run on the screen (IOKit error \(creationResult, privacy: .public))")
        }
    }

    func allowSleep() {
        guard let heldAssertionIdentifier else { return }
        IOPMAssertionRelease(heldAssertionIdentifier)
        self.heldAssertionIdentifier = nil
    }

    deinit {
        if let heldAssertionIdentifier {
            IOPMAssertionRelease(heldAssertionIdentifier)
        }
    }

    func startWatching(onScreenBecameUnavailable: @escaping (ComputerUseScreenUnavailability) -> Void) {
        stopWatching()
        guard !CompanionManager.isRunningUnitTests else { return }
        self.onScreenBecameUnavailable = onScreenBecameUnavailable
        let workspaceNotificationCenter = NSWorkspace.shared.notificationCenter
        let watchedWorkspaceNotifications: [(Notification.Name, ComputerUseScreenUnavailability)] = [
            (NSWorkspace.willSleepNotification, .wentToSleep),
            (NSWorkspace.screensDidSleepNotification, .displayWentToSleep),
            (NSWorkspace.sessionDidResignActiveNotification, .switchedToAnotherUser),
        ]
        for (notificationName, unavailability) in watchedWorkspaceNotifications {
            observe(notificationName, in: workspaceNotificationCenter, as: unavailability)
        }
        let screenLockNotificationTarget = ScreenLockNotificationTarget()
        screenLockNotificationTarget.onScreenLocked = { [weak self] in
            self?.onScreenBecameUnavailable?(.screenLocked)
        }
        DistributedNotificationCenter.default().addObserver(
            screenLockNotificationTarget,
            selector: #selector(ScreenLockNotificationTarget.screenDidLock(_:)),
            name: Self.screenIsLockedNotificationName,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        self.screenLockNotificationTarget = screenLockNotificationTarget
    }

    private func observe(_ notificationName: Notification.Name, in notificationCenter: NotificationCenter, as unavailability: ComputerUseScreenUnavailability) {
        let observerToken = notificationCenter.addObserver(forName: notificationName, object: nil, queue: .main) { [weak self] _ in
            // Delivered on the main queue: handled right away, before the
            // Mac goes to sleep, not in a task that would run after it wakes.
            MainActor.assumeIsolated {
                self?.onScreenBecameUnavailable?(unavailability)
            }
        }
        observations.append((notificationCenter, observerToken))
    }

    func stopWatching() {
        for observation in observations {
            observation.notificationCenter.removeObserver(observation.observerToken)
        }
        observations.removeAll()
        if let screenLockNotificationTarget {
            DistributedNotificationCenter.default().removeObserver(
                screenLockNotificationTarget,
                name: Self.screenIsLockedNotificationName,
                object: nil
            )
            self.screenLockNotificationTarget = nil
        }
        onScreenBecameUnavailable = nil
    }

    func currentSessionUnavailability() -> ComputerUseScreenUnavailability? {
        guard let sessionDictionary = CGSessionCopyCurrentDictionary() as? [String: Any] else { return nil }
        let isScreenLocked = (sessionDictionary[Self.sessionScreenIsLockedKey] as? Bool) ?? false
        let isOnConsole = (sessionDictionary[kCGSessionOnConsoleKey as String] as? Bool) ?? true
        return ComputerUseScreenUnavailability.fromSessionState(isScreenLocked: isScreenLocked, isOnConsole: isOnConsole)
    }
}

/// The lock notification's target. AppKit holds distributed notifications back for an app that isn't in
/// front, which elfhub isn't during a run, unless the observer asks for immediate delivery — and only the
/// target-and-selector registration can ask.
private final class ScreenLockNotificationTarget: NSObject {
    var onScreenLocked: (() -> Void)?
    @objc func screenDidLock(_ notification: Notification) {
        MainActor.assumeIsolated { onScreenLocked?() }
    }
}
