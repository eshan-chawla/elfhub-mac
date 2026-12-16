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
//  is held is reported (as is a mouse press or scroll), so fn + arrow or Option-drag
//  stays a shortcut, not a dictation.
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
        /// Push-to-talk completed on a Dictate take that had only just begun
        /// (right Option, then ctrl): the take is thrown away.
        var discardsDictationTake = false
    }

    /// A press only counts while the other shortcut isn't held; if one key
    /// completes both at once, push-to-talk wins (as before Dictate
    /// existed). A release only ever comes for a press that counted. The one
    /// exception: push-to-talk completing while the Dictate key has been down
    /// for less than `DictationKeyGesture.shortestHoldSeconds` (right Option
    /// first, then ctrl) is push-to-talk after all; the take is discarded.
    static func resolve(
        pushToTalkTransition: BuddyPushToTalkShortcut.ShortcutTransition,
        dictationTransition: BuddyPushToTalkShortcut.ShortcutTransition,
        isPushToTalkPressed: Bool,
        isDictationPressed: Bool,
        dictationKeyHeldSeconds: TimeInterval? = nil
    ) -> ResolvedTransitions {
        var resolvedPushToTalkTransition = pushToTalkTransition
        var resolvedDictationTransition = dictationTransition
        var discardsDictationTake = false
        if resolvedPushToTalkTransition == .pressed && isDictationPressed {
            if let dictationKeyHeldSeconds, dictationKeyHeldSeconds < DictationKeyGesture.shortestHoldSeconds {
                discardsDictationTake = true
            } else {
                resolvedPushToTalkTransition = .none
            }
        }
        if resolvedDictationTransition == .pressed && (isPushToTalkPressed || resolvedPushToTalkTransition == .pressed) {
            resolvedDictationTransition = .none
        }
        return ResolvedTransitions(
            pushToTalkTransition: resolvedPushToTalkTransition,
            dictationTransition: resolvedDictationTransition,
            discardsDictationTake: discardsDictationTake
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
    /// When the Dictate key went down (system uptime), to tell a very young
    /// take (right Option, then ctrl) from a deliberate one.
    private var dictationKeyDownUptime: TimeInterval?

    deinit {
        stop()
    }

    /// Key events drive both shortcuts. Mouse presses and scrolls are watched
    /// only so a Dictate key held for another gesture (Option-drag) discards
    /// its take. Mouse movement and drags are left out: they'd add work on
    /// every event, and a drag always begins with a press.
    static let monitoredEventTypes: [CGEventType] = [
        .flagsChanged, .keyDown, .keyUp,
        .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel
    ]

    /// What an event other than the Dictate key's own transition tells the
    /// gesture while that key is held; nil when it tells it nothing.
    /// `scrollMomentumPhase` is the scroll event's momentum phase: non-zero
    /// means a trackpad flick still coasting, which the user isn't making.
    static func dictationGestureEvent(
        forInterruptingEventType eventType: CGEventType,
        isDictationShortcutHeld: Bool,
        scrollMomentumPhase: Int64 = 0
    ) -> DictationKeyGesture.KeyEvent? {
        guard isDictationShortcutHeld else { return nil }
        switch eventType {
        case .keyDown:
            return .otherKeyPressedWhileHeld
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            return .mouseOrScrollWhileHeld
        case .scrollWheel:
            return scrollMomentumPhase == 0 ? .mouseOrScrollWhileHeld : nil
        default:
            return nil
        }
    }

    /// Mouse presses and scrolls never press a shortcut; they get a cheap path.
    static func isMouseOrScrollEvent(_ eventType: CGEventType) -> Bool {
        switch eventType {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel: return true
        default: return false
        }
    }

    func start() {
        // If the event tap is already running, don't restart it.
        // Restarting resets isShortcutCurrentlyPressed, which would kill
        // the waveform overlay mid-press when the permission poller calls
        // refreshAllPermissions → start() every few seconds.
        guard globalEventTap == nil else { return }

        let eventMask = Self.monitoredEventTypes.reduce(CGEventMask(0)) { currentMask, eventType in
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
        dictationKeyDownUptime = nil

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

        // A mouse press or scroll matters only while the Dictate key is held;
        // otherwise skip the key work (this runs for every scroll event).
        if Self.isMouseOrScrollEvent(eventType) {
            if isDictationShortcutCurrentlyPressed, !ScreenActionSynthesizer.isSyntheticEvent(event) {
                let scrollMomentumPhase = eventType == .scrollWheel
                    ? event.getIntegerValueField(.scrollWheelEventMomentumPhase) : 0
                if let interruptingEvent = Self.dictationGestureEvent(
                    forInterruptingEventType: eventType,
                    isDictationShortcutHeld: true,
                    scrollMomentumPhase: scrollMomentumPhase
                ) {
                    dictationShortcutEventPublisher.send(interruptingEvent)
                }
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
            isDictationPressed: isDictationShortcutCurrentlyPressed,
            dictationKeyHeldSeconds: dictationKeyDownUptime.map { ProcessInfo.processInfo.systemUptime - $0 }
        )

        // Before push-to-talk starts, so the young take is gone first.
        if resolvedTransitions.discardsDictationTake {
            dictationShortcutEventPublisher.send(.otherKeyPressedWhileHeld)
        }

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
            dictationKeyDownUptime = ProcessInfo.processInfo.systemUptime
            dictationShortcutEventPublisher.send(.pressed)
        case .released:
            isDictationShortcutCurrentlyPressed = false
            dictationKeyDownUptime = nil
            dictationShortcutEventPublisher.send(.released)
        case .none:
            // Any other key while the Dictate key (held keys only) is down
            // means a shortcut like fn + arrow, not dictation; so does a
            // mouse press or scroll (Option-drag; handled above).
            if let interruptingEvent = Self.dictationGestureEvent(
                forInterruptingEventType: eventType,
                isDictationShortcutHeld: isDictationShortcutCurrentlyPressed
            ) {
                dictationShortcutEventPublisher.send(interruptingEvent)
            }
        }

        return Unmanaged.passUnretained(event)
    }
}
