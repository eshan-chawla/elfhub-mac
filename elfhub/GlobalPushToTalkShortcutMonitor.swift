//
//  GlobalPushToTalkShortcutMonitor.swift
//  elfhub
//
//  Captures push-to-talk keyboard shortcuts while elfhub is running in the
//  background. Uses a listen-only CGEvent tap so modifier-only shortcuts like
//  ctrl + option behave more like a real system-wide voice tool.
//
//  The same tap watches the Dictate key (DictationSettings): whichever of
//  the two is pressed first wins until both are let go
//  (`ShortcutPressArbiter`), and another key pressed while the Dictate key
//  is held is reported, so fn + arrow stays a shortcut, not a dictation.
//

import AppKit
import Combine
import CoreGraphics
import Foundation

/// Decides which shortcut a key event presses when both are watched. Pure,
/// so it can be tested.
enum ShortcutPressArbiter {
    struct ResolvedTransitions: Equatable {
        let pushToTalkTransition: BuddyPushToTalkShortcut.ShortcutTransition
        let dictationTransition: BuddyPushToTalkShortcut.ShortcutTransition
    }

    /// A press only counts while the other shortcut isn't held; if one key
    /// completes both at once, push-to-talk wins (as before Dictate
    /// existed). A release only ever comes for a press that counted.
    static func resolve(
        pushToTalkTransition: BuddyPushToTalkShortcut.ShortcutTransition,
        dictationTransition: BuddyPushToTalkShortcut.ShortcutTransition,
        isPushToTalkPressed: Bool,
        isDictationPressed: Bool
    ) -> ResolvedTransitions {
        var resolvedPushToTalkTransition = pushToTalkTransition
        var resolvedDictationTransition = dictationTransition
        if resolvedPushToTalkTransition == .pressed && isDictationPressed {
            resolvedPushToTalkTransition = .none
        }
        if resolvedDictationTransition == .pressed && (isPushToTalkPressed || resolvedPushToTalkTransition == .pressed) {
            resolvedDictationTransition = .none
        }
        return ResolvedTransitions(
            pushToTalkTransition: resolvedPushToTalkTransition,
            dictationTransition: resolvedDictationTransition
        )
    }
}

final class GlobalPushToTalkShortcutMonitor: ObservableObject {
    let shortcutTransitionPublisher = PassthroughSubject<BuddyPushToTalkShortcut.ShortcutTransition, Never>()
    /// The Dictate key: pressed, released, or another key pressed while it's held.
    let dictationShortcutEventPublisher = PassthroughSubject<DictationKeyGesture.KeyEvent, Never>()

    private var globalEventTap: CFMachPort?
    private var globalEventTapRunLoopSource: CFRunLoopSource?
    /// Mutated exclusively from the CGEvent tap callback, which runs on
    /// `CFRunLoopGetMain()` and therefore always executes on the main thread.
    /// Published so the overlay can hide immediately on key release without
    /// waiting for the async dictation state pipeline to catch up.
    @Published private(set) var isShortcutCurrentlyPressed = false
    /// The Dictate key's pressed state, kept apart from push-to-talk's.
    private var isDictationShortcutCurrentlyPressed = false

    deinit {
        stop()
    }

    func start() {
        // If the event tap is already running, don't restart it.
        // Restarting resets isShortcutCurrentlyPressed, which would kill
        // the waveform overlay mid-press when the permission poller calls
        // refreshAllPermissions → start() every few seconds.
        guard globalEventTap == nil else { return }

        let monitoredEventTypes: [CGEventType] = [.flagsChanged, .keyDown, .keyUp]
        let eventMask = monitoredEventTypes.reduce(CGEventMask(0)) { currentMask, eventType in
            currentMask | (CGEventMask(1) << eventType.rawValue)
        }

        let eventTapCallback: CGEventTapCallBack = { _, eventType, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }

            let globalPushToTalkShortcutMonitor = Unmanaged<GlobalPushToTalkShortcutMonitor>
                .fromOpaque(userInfo)
                .takeUnretainedValue()

            return globalPushToTalkShortcutMonitor.handleGlobalEventTap(
                eventType: eventType,
                event: event
            )
        }

        guard let globalEventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: eventMask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            print("⚠️ Global push-to-talk: couldn't create CGEvent tap")
            return
        }

        guard let globalEventTapRunLoopSource = CFMachPortCreateRunLoopSource(
            kCFAllocatorDefault,
            globalEventTap,
            0
        ) else {
            CFMachPortInvalidate(globalEventTap)
            print("⚠️ Global push-to-talk: couldn't create event tap run loop source")
            return
        }

        self.globalEventTap = globalEventTap
        self.globalEventTapRunLoopSource = globalEventTapRunLoopSource

        CFRunLoopAddSource(CFRunLoopGetMain(), globalEventTapRunLoopSource, .commonModes)
        CGEvent.tapEnable(tap: globalEventTap, enable: true)
    }

    func stop() {
        isShortcutCurrentlyPressed = false
        isDictationShortcutCurrentlyPressed = false

        if let globalEventTapRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), globalEventTapRunLoopSource, .commonModes)
            self.globalEventTapRunLoopSource = nil
        }

        if let globalEventTap {
            CFMachPortInvalidate(globalEventTap)
            self.globalEventTap = nil
        }
    }

    private func handleGlobalEventTap(
        eventType: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if eventType == .tapDisabledByTimeout || eventType == .tapDisabledByUserInput {
            if let globalEventTap {
                CGEvent.tapEnable(tap: globalEventTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // elfhub's own key presses (keys held for a click) are never the
        // user pressing push-to-talk.
        if ScreenActionSynthesizer.isSyntheticEvent(event) {
            return Unmanaged.passUnretained(event)
        }

        let eventKeyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let pushToTalkTransition = BuddyPushToTalkShortcut.shortcutTransition(
            for: eventType,
            keyCode: eventKeyCode,
            modifierFlagsRawValue: event.flags.rawValue,
            wasShortcutPreviouslyPressed: isShortcutCurrentlyPressed
        )
        let dictationTransition = DictationSettings.currentShortcutOption.map { dictationShortcutOption in
            BuddyPushToTalkShortcut.shortcutTransition(
                for: eventType,
                keyCode: eventKeyCode,
                modifierFlagsRawValue: event.flags.rawValue,
                wasShortcutPreviouslyPressed: isDictationShortcutCurrentlyPressed,
                shortcutOption: dictationShortcutOption
            )
        } ?? (isDictationShortcutCurrentlyPressed ? .released : .none)
        let resolvedTransitions = ShortcutPressArbiter.resolve(
            pushToTalkTransition: pushToTalkTransition,
            dictationTransition: dictationTransition,
            isPushToTalkPressed: isShortcutCurrentlyPressed,
            isDictationPressed: isDictationShortcutCurrentlyPressed
        )

        switch resolvedTransitions.pushToTalkTransition {
        case .none:
            break
        case .pressed:
            isShortcutCurrentlyPressed = true
            shortcutTransitionPublisher.send(.pressed)
        case .released:
            isShortcutCurrentlyPressed = false
            shortcutTransitionPublisher.send(.released)
        }

        switch resolvedTransitions.dictationTransition {
        case .pressed:
            isDictationShortcutCurrentlyPressed = true
            dictationShortcutEventPublisher.send(.pressed)
        case .released:
            isDictationShortcutCurrentlyPressed = false
            dictationShortcutEventPublisher.send(.released)
        case .none:
            // Any other key while the Dictate key (held keys only) is down
            // means a shortcut like fn + arrow, not dictation.
            if eventType == .keyDown && isDictationShortcutCurrentlyPressed {
                dictationShortcutEventPublisher.send(.otherKeyPressedWhileHeld)
            }
        }

        return Unmanaged.passUnretained(event)
    }
}
