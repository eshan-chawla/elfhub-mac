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
    /// Whether this input goes to elfhub's own key window while the user is
    /// addressing the run (typing to it in the chat): not taking over. Set
    /// by the coordinator for each step; nil counts no input as that.
    var isInputForElfhubWhileAddressingTheRun: ((_ eventType: CGEventType, _ coreGraphicsLocation: CGPoint) -> Bool)?

    private(set) var activeMonitoringMode: MonitoringMode?
    private var installedEventTap: InterruptionEventTap?
    /// The mode the installed tap was made for (its event types and whether
    /// it can hold events); it stays set while a stopped tap drains.
    private var installedEventTapMode: MonitoringMode?
    /// Where the pointer was when acting started (or where elfhub last moved
    /// it), to measure deliberate movement by the user.
    private var mouseLocationWhenMonitoringStarted: CGPoint?

    private let makeEventTap: @MainActor (MonitoringMode, UnsafeMutableRawPointer) -> InterruptionEventTap?
    private let drainPollSeconds: TimeInterval
    private let waitForDrainPoll: @MainActor (TimeInterval) async throws -> Void
    private var removeDrainedEventTapTask: Task<Void, Never>?
    private var eventCount = 0
    private var eventCountAtPreviousPoll = 0
    private var pollsSinceStop = 0
    private var consecutiveQuietPolls = 0

    /// Bounds a continuously busy tap to 30 seconds at the default interval.
    nonisolated static let maximumPollsWhileDraining = 400

    /// A nudge of the mouse shouldn't abort a task; a deliberate move should.
    private static let mouseMovementTakeoverDistance: CGFloat = 40

    init(
        makeEventTap: @escaping @MainActor (MonitoringMode, UnsafeMutableRawPointer) -> InterruptionEventTap? = CoreGraphicsInterruptionEventTap.make,
        drainPollSeconds: TimeInterval = 0.075,
        waitForDrainPoll: @escaping @MainActor (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(for: .seconds(seconds))
        }
    ) {
        self.makeEventTap = makeEventTap
        self.drainPollSeconds = drainPollSeconds
        self.waitForDrainPoll = waitForDrainPoll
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
        guard installedEventTap != nil, removeDrainedEventTapTask == nil else { return }
        eventCountAtPreviousPoll = eventCount
        pollsSinceStop = 0
        consecutiveQuietPolls = 0
        removeEventTapOnceDrained()
    }

    /// Count events rather than elapsed time while the main actor is busy.
    func noteEventPassedThroughEventTap() {
        eventCount &+= 1
    }

    private func removeEventTapOnceDrained() {
        // The tap's callback points at the monitor, so hold it until removal.
        removeDrainedEventTapTask = Task { @MainActor [self] in
            while !Task.isCancelled {
                do {
                    try await waitForDrainPoll(drainPollSeconds)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                pollStoppedEventTap()
            }
        }
    }

    nonisolated static func stoppedEventTapMayBeRemoved(pollsSinceStop: Int, consecutiveQuietPolls: Int) -> Bool {
        consecutiveQuietPolls >= 2 || pollsSinceStop >= maximumPollsWhileDraining
    }

    func pollStoppedEventTap() {
        guard activeMonitoringMode == nil, removeDrainedEventTapTask != nil,
              installedEventTap != nil else { return }
        pollsSinceStop += 1
        consecutiveQuietPolls = eventCount == eventCountAtPreviousPoll ? consecutiveQuietPolls + 1 : 0
        eventCountAtPreviousPoll = eventCount
        if Self.stoppedEventTapMayBeRemoved(pollsSinceStop: pollsSinceStop, consecutiveQuietPolls: consecutiveQuietPolls) {
            removeEventTapNow()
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
            // Typing to the run in elfhub's own chat (or clicking there) is
            // the user talking to it, not taking over. While elfhub holds
            // modifier keys their presses are still swallowed: a "w" would
            // reach the chat as ⌘W.
            if isInputForElfhubWhileAddressingTheRun?(eventType, event.location) == true {
                if Self.shouldSwallowUsersEvent(eventType: eventType, isHoldingModifierKeys: ScreenActionSynthesizer.isHoldingModifierKeys) {
                    return nil
                }
                return Unmanaged.passUnretained(event)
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
