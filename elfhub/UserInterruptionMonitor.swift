//
//  UserInterruptionMonitor.swift
//  elfhub
//
//  Lets the user interrupt elfhub instantly. Two modes:
//
//  - While elfhub is ACTING (clicking/typing for the user), an active event
//    tap consumes Esc as a kill switch and treats any real (untagged) mouse
//    click, scroll, keypress or significant mouse movement as the user taking
//    back control. Synthetic events elfhub posts are tagged by
//    ScreenActionSynthesizer and ignored here.
//  - While elfhub is listening, thinking or talking, or the pointer/annotations
//    are VISIBLE, a listen-only tap watches for Esc to stop all of it — without
//    swallowing Esc, so the user's app still receives it.
//
//  Kept separate from the push-to-talk tap, which stays listen-only always.
//
//  Stopping doesn't remove the tap at once: an active tap holds each event
//  until its callback has run on the main run loop, so removing it the
//  moment a step returns dropped the click's mouse-up still queued in it —
//  apps were left thinking the button was held, and every later click and
//  scroll went nowhere. A stopped tap passes everything through and is
//  removed once events stop arriving; the next step reuses it meanwhile.
//

import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// One installed event tap; `remove()` takes it out of the event path.
@MainActor
protocol InterruptionEventTap: AnyObject {
    /// macOS switches a tap off when its callback is too slow; turn it back on.
    func reenable()
    func remove()
}

/// The real Core Graphics session tap, on the main run loop.
@MainActor
final class CoreGraphicsInterruptionEventTap: InterruptionEventTap {
    private let eventTap: CFMachPort
    private let eventTapRunLoopSource: CFRunLoopSource

    private init(eventTap: CFMachPort, eventTapRunLoopSource: CFRunLoopSource) {
        self.eventTap = eventTap
        self.eventTapRunLoopSource = eventTapRunLoopSource
    }

    /// `userInfo` is the monitor the callback hands each event to.
    static func make(mode: UserInterruptionMonitor.MonitoringMode, userInfo: UnsafeMutableRawPointer) -> InterruptionEventTap? {
        let monitoredEventTypes: [CGEventType]
        let tapOptions: CGEventTapOptions
        switch mode {
        case .stopActionsOnEscapeOrUserInput:
            // Releases are watched too, only so the matching key-up or
            // mouse-up of a press swallowed while elfhub holds modifier keys
            // is swallowed with it (see `shouldSwallowUsersEvent`).
            monitoredEventTypes = [
                .keyDown, .keyUp, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                .otherMouseDown, .otherMouseUp, .scrollWheel, .mouseMoved, .leftMouseDragged,
            ]
            // Must be an active (default) tap to be able to swallow Esc.
            tapOptions = .defaultTap
        case .watchEscapeWithoutConsuming:
            monitoredEventTypes = [.keyDown]
            tapOptions = .listenOnly
        }

        let eventMask = monitoredEventTypes.reduce(CGEventMask(0)) { currentMask, eventType in
            currentMask | (CGEventMask(1) << eventType.rawValue)
        }

        let eventTapCallback: CGEventTapCallBack = { _, eventType, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let userInterruptionMonitor = Unmanaged<UserInterruptionMonitor>
                .fromOpaque(userInfo)
                .takeUnretainedValue()
            return MainActor.assumeIsolated {
                userInterruptionMonitor.handleEventTap(eventType: eventType, event: event)
            }
        }

        guard let createdEventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: tapOptions,
            eventsOfInterest: eventMask,
            callback: eventTapCallback,
            userInfo: userInfo
        ) else {
            print("⚠️ User interruption monitor: couldn't create CGEvent tap")
            return nil
        }

        guard let createdRunLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, createdEventTap, 0) else {
            CFMachPortInvalidate(createdEventTap)
            return nil
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), createdRunLoopSource, .commonModes)
        CGEvent.tapEnable(tap: createdEventTap, enable: true)
        return CoreGraphicsInterruptionEventTap(eventTap: createdEventTap, eventTapRunLoopSource: createdRunLoopSource)
    }

    func reenable() {
        CGEvent.tapEnable(tap: eventTap, enable: true)
    }

    func remove() {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), eventTapRunLoopSource, .commonModes)
        CFMachPortInvalidate(eventTap)
    }
}

@MainActor
final class UserInterruptionMonitor {

    enum MonitoringMode: Equatable {
        /// Actions are running: consume Esc; any real input means takeover.
        case stopActionsOnEscapeOrUserInput
        /// Listening, thinking, talking or showing marks: observe Esc (to stop
        /// all of it), never consume it.
        case watchEscapeWithoutConsuming
    }

    /// Called when Esc is pressed in either mode.
    var onEscapePressed: (() -> Void)?
    /// Called when the user physically uses the mouse/keyboard while acting.
    var onUserTookControl: (() -> Void)?

    private(set) var activeMonitoringMode: MonitoringMode?
    private var installedEventTap: InterruptionEventTap?
    /// The mode the installed tap was made for (its event types and whether
    /// it can hold events); it stays set while a stopped tap drains.
    private var installedEventTapMode: MonitoringMode?
    /// Where the pointer was when acting started (or where elfhub last moved
    /// it), to measure deliberate movement by the user.
    private var mouseLocationWhenMonitoringStarted: CGPoint?

    private let makeEventTap: @MainActor (MonitoringMode, UnsafeMutableRawPointer) -> InterruptionEventTap?
    /// A stopped tap is removed once no event has passed through it for this
    /// long — by then whatever was queued in it has reached the app.
    private let drainQuietSeconds: Double
    /// …or after this long at most, however busy the event stream is.
    private let maximumDrainSeconds: Double
    private var removeDrainedEventTapTask: Task<Void, Never>?
    private var lastEventPassedThroughEventTapAt: Date?

    /// A nudge of the mouse shouldn't abort a task; a deliberate move should.
    private static let mouseMovementTakeoverDistance: CGFloat = 40

    init(
        makeEventTap: @escaping @MainActor (MonitoringMode, UnsafeMutableRawPointer) -> InterruptionEventTap? = CoreGraphicsInterruptionEventTap.make,
        drainQuietSeconds: Double = 0.15,
        maximumDrainSeconds: Double = 1.0
    ) {
        self.makeEventTap = makeEventTap
        self.drainQuietSeconds = drainQuietSeconds
        self.maximumDrainSeconds = maximumDrainSeconds
    }

    /// Starts (or switches) monitoring. No-op if already in this mode.
    func start(mode: MonitoringMode) {
        guard activeMonitoringMode != mode else { return }

        // The tap a step just stopped is still letting its events through:
        // the next step keeps it rather than cutting those off.
        if installedEventTap != nil, installedEventTapMode == mode {
            removeDrainedEventTapTask?.cancel()
            removeDrainedEventTapTask = nil
            activeMonitoringMode = mode
            mouseLocationWhenMonitoringStarted = CGEvent(source: nil)?.location
            return
        }

        removeEventTapNow()
        guard let createdEventTap = makeEventTap(mode, Unmanaged.passUnretained(self).toOpaque()) else { return }
        installedEventTap = createdEventTap
        installedEventTapMode = mode
        activeMonitoringMode = mode
        mouseLocationWhenMonitoringStarted = CGEvent(source: nil)?.location
    }

    /// Stops reacting at once; the tap itself passes everything through and
    /// is removed once the events already in it have gone on to the app.
    func stop() {
        activeMonitoringMode = nil
        mouseLocationWhenMonitoringStarted = nil
        guard installedEventTap != nil else { return }
        removeEventTapOnceDrained()
    }

    /// Called for every event the tap sees, so draining waits for them to stop.
    func noteEventPassedThroughEventTap() {
        lastEventPassedThroughEventTapAt = Date()
    }

    private func removeEventTapOnceDrained() {
        removeDrainedEventTapTask?.cancel()
        let drainStartedAt = Date()
        // Holds the monitor until its tap is gone: the tap's callback points
        // at it, so it must not be freed while the tap is still installed.
        removeDrainedEventTapTask = Task { @MainActor [self, drainQuietSeconds, maximumDrainSeconds] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(drainQuietSeconds / 2 * 1_000_000_000))
                guard !Task.isCancelled else { return }
                let lastActivityAt = max(drainStartedAt, self.lastEventPassedThroughEventTapAt ?? drainStartedAt)
                let now = Date()
                let hasBeenQuiet = now.timeIntervalSince(lastActivityAt) >= drainQuietSeconds
                let hasDrainedLongEnough = now.timeIntervalSince(drainStartedAt) >= maximumDrainSeconds
                if hasBeenQuiet || hasDrainedLongEnough {
                    self.removeEventTapNow()
                    return
                }
            }
        }
    }

    private func removeEventTapNow() {
        removeDrainedEventTapTask?.cancel()
        removeDrainedEventTapTask = nil
        installedEventTap?.remove()
        installedEventTap = nil
        installedEventTapMode = nil
    }

    /// While elfhub holds modifier keys (a cmd-click), the user's own key
    /// or click would get them too — their "w" would arrive as cmd+W. Those
    /// presses are swallowed; they still count as taking over.
    nonisolated static func shouldSwallowUsersEvent(eventType: CGEventType, isHoldingModifierKeys: Bool) -> Bool {
        guard isHoldingModifierKeys else { return false }
        return [.keyDown, .keyUp, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .scrollWheel].contains(eventType)
    }

    /// Internal (not private) so tests can hand it events directly.
    func handleEventTap(eventType: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if eventType == .tapDisabledByTimeout || eventType == .tapDisabledByUserInput {
            installedEventTap?.reenable()
            return Unmanaged.passUnretained(event)
        }
        noteEventPassedThroughEventTap()

        // elfhub's own clicks/keys must never count as the user interrupting.
        // When elfhub moves the pointer itself, re-anchor the movement baseline
        // there, so a small real nudge afterwards isn't mistaken for a takeover.
        if ScreenActionSynthesizer.isSyntheticEvent(event) {
            if eventType == .mouseMoved || eventType == .leftMouseDragged {
                mouseLocationWhenMonitoringStarted = event.location
            }
            return Unmanaged.passUnretained(event)
        }

        let isEscapeKeyDown = eventType == .keyDown
            && event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Escape)

        switch activeMonitoringMode {
        case .stopActionsOnEscapeOrUserInput:
            if isEscapeKeyDown {
                onEscapePressed?()
                // Swallow it: this Esc was meant for elfhub, not the app.
                return nil
            }
            if eventType == .mouseMoved || eventType == .leftMouseDragged {
                if let mouseLocationWhenMonitoringStarted,
                   hypot(event.location.x - mouseLocationWhenMonitoringStarted.x,
                         event.location.y - mouseLocationWhenMonitoringStarted.y) > Self.mouseMovementTakeoverDistance {
                    onUserTookControl?()
                }
                return Unmanaged.passUnretained(event)
            }
            // A release on its own isn't the user taking over: it may be the
            // end of the press that sent the request (Return in the chat, the
            // push-to-talk keys). It's only swallowed with its press.
            let isRelease = [.keyUp, .leftMouseUp, .rightMouseUp, .otherMouseUp].contains(eventType)
            if !isRelease {
                onUserTookControl?()
            }
            if Self.shouldSwallowUsersEvent(eventType: eventType, isHoldingModifierKeys: ScreenActionSynthesizer.isHoldingModifierKeys) {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .watchEscapeWithoutConsuming:
            if isEscapeKeyDown {
                onEscapePressed?()
            }
            return Unmanaged.passUnretained(event)

        case nil:
            return Unmanaged.passUnretained(event)
        }
    }
}
