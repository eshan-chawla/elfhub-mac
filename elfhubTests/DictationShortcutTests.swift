//
//  DictationShortcutTests.swift
//  elfhubTests
//
//  The Dictate key: right Option by default (only the right-hand key), the
//  fn preset, which keys can't share with push-to-talk, the two shortcuts on
//  one event tap, and the warning about macOS's own fn (Globe) key setting.
//

import AppKit
import CoreGraphics
import Testing
@testable import elfhub

@MainActor
struct DictationShortcutTests {

    private typealias ShortcutOption = BuddyPushToTalkShortcut.ShortcutOption

    private let functionFlags = UInt64(NSEvent.ModifierFlags.function.rawValue)
    private let controlOptionFlags = UInt64(NSEvent.ModifierFlags([.control, .option]).rawValue)
    /// macOS sets the option flag for either Option key, plus a bit saying
    /// which one (NX_DEVICELALTKEYMASK 0x20, NX_DEVICERALTKEYMASK 0x40).
    private let leftOptionFlags = UInt64(NSEvent.ModifierFlags.option.rawValue) | 0x20
    private let rightOptionFlags = UInt64(NSEvent.ModifierFlags.option.rawValue) | 0x40
    private let bothOptionFlags = UInt64(NSEvent.ModifierFlags.option.rawValue) | 0x20 | 0x40

    @Test func rightOptionAloneIsAHeldKeyShortcut() {
        #expect(ShortcutOption.rightOption.displayText == "Right Option")
        #expect(ShortcutOption.rightOption.keyCapsuleLabels == ["Right Option"])
        #expect(ShortcutOption.rightOption.isModifierOnly)

        let pressed = BuddyPushToTalkShortcut.shortcutTransition(
            for: .flagsChanged, keyCode: 61, modifierFlagsRawValue: rightOptionFlags,
            wasShortcutPreviouslyPressed: false, shortcutOption: .rightOption
        )
        #expect(pressed == .pressed)
        let released = BuddyPushToTalkShortcut.shortcutTransition(
            for: .flagsChanged, keyCode: 61, modifierFlagsRawValue: 0,
            wasShortcutPreviouslyPressed: true, shortcutOption: .rightOption
        )
        #expect(released == .released)
    }

    @Test func theLeftOptionKeyIsNotTheDictateKey() {
        let leftOptionPressed = BuddyPushToTalkShortcut.shortcutTransition(
            for: .flagsChanged, keyCode: 58, modifierFlagsRawValue: leftOptionFlags,
            wasShortcutPreviouslyPressed: false, shortcutOption: .rightOption
        )
        #expect(leftOptionPressed == .none)
        // Right Option let go while the left one is still held.
        let rightLetGoLeftHeld = BuddyPushToTalkShortcut.shortcutTransition(
            for: .flagsChanged, keyCode: 61, modifierFlagsRawValue: leftOptionFlags,
            wasShortcutPreviouslyPressed: true, shortcutOption: .rightOption
        )
        #expect(rightLetGoLeftHeld == .released)
        let rightPressedLeftHeld = BuddyPushToTalkShortcut.shortcutTransition(
            for: .flagsChanged, keyCode: 61, modifierFlagsRawValue: bothOptionFlags,
            wasShortcutPreviouslyPressed: false, shortcutOption: .rightOption
        )
        #expect(rightPressedLeftHeld == .pressed)
    }

    @Test func rightOptionSharesNoKeysWithPushToTalksDefault() {
        // ctrl + option is pressed with the left Option key next to ctrl.
        #expect(!ShortcutOption.rightOption.conflicts(with: .controlOption))
        #expect(!ShortcutOption.controlOption.conflicts(with: .rightOption))
        #expect(!ShortcutOption.rightOption.conflicts(with: .controlOptionSpace))
        #expect(!ShortcutOption.rightOption.conflicts(with: .function))
        #expect(ShortcutOption.rightOption.conflicts(with: .rightOption))
        #expect(DictationSettings.resolvedShortcutOption(requestedShortcutOption: .rightOption, pushToTalkShortcutOption: .controlOption) == .rightOption)
        #expect(DictationSettings.resolvedShortcutOption(requestedShortcutOption: .rightOption, pushToTalkShortcutOption: .rightOption) == .function,
                "with right Option on push-to-talk, dictation falls back to fn")
    }

    @Test func pushToTalkOnRightOptionNeedsTheRightOptionKeyHeld() {
        let originalShortcutOption = BuddyPushToTalkShortcut.currentShortcutOption
        defer { BuddyPushToTalkShortcut.setCurrentShortcutOption(originalShortcutOption) }
        BuddyPushToTalkShortcut.setCurrentShortcutOption(.rightOption)
        #expect(BuddyPushToTalkShortcut.areShortcutModifiersHeld(modifierFlagsRawValue: rightOptionFlags))
        #expect(!BuddyPushToTalkShortcut.areShortcutModifiersHeld(modifierFlagsRawValue: leftOptionFlags))
    }

    @Test func everyShortcutIsWrittenOutTheWayTheBrandWritesKeys() {
        let expectedWordsByShortcut: [(shortcutOption: ShortcutOption, displayText: String, keyCapsuleLabels: [String])] = [
            (.function, "Fn", ["Fn"]),
            (.rightOption, "Right Option", ["Right Option"]),
            (.shiftFunction, "Shift + Fn", ["Shift", "Fn"]),
            (.controlOption, "Control + Option", ["Control", "Option"]),
            (.shiftControl, "Shift + Control", ["Shift", "Control"]),
            (.controlOptionSpace, "Control + Option + Space", ["Control", "Option", "Space"]),
            (.shiftControlSpace, "Shift + Control + Space", ["Shift", "Control", "Space"]),
        ]
        #expect(expectedWordsByShortcut.count == ShortcutOption.allCases.count)
        for expectedWords in expectedWordsByShortcut {
            #expect(expectedWords.shortcutOption.displayText == expectedWords.displayText)
            #expect(expectedWords.shortcutOption.keyCapsuleLabels == expectedWords.keyCapsuleLabels)
            // One cap per key: the caps joined by " + " are the written-out name.
            #expect(expectedWords.shortcutOption.keyCapsuleLabels.joined(separator: " + ") == expectedWords.shortcutOption.displayText)
        }
    }

    @Test func fnAloneIsAHeldKeyShortcut() {
        #expect(ShortcutOption.function.displayText == "Fn")
        #expect(ShortcutOption.function.keyCapsuleLabels == ["Fn"])
        #expect(ShortcutOption.function.isModifierOnly)
        #expect(!ShortcutOption.controlOptionSpace.isModifierOnly)

        let pressed = BuddyPushToTalkShortcut.shortcutTransition(
            for: .flagsChanged, keyCode: 63, modifierFlagsRawValue: functionFlags,
            wasShortcutPreviouslyPressed: false, shortcutOption: .function
        )
        #expect(pressed == .pressed)
        let released = BuddyPushToTalkShortcut.shortcutTransition(
            for: .flagsChanged, keyCode: 63, modifierFlagsRawValue: 0,
            wasShortcutPreviouslyPressed: true, shortcutOption: .function
        )
        #expect(released == .released)
    }

    @Test func anExplicitShortcutIsMatchedWhateverPushToTalkIsSetTo() {
        // ctrl + option held: push-to-talk's default, not fn.
        let forFunction = BuddyPushToTalkShortcut.shortcutTransition(
            for: .flagsChanged, keyCode: 58, modifierFlagsRawValue: controlOptionFlags,
            wasShortcutPreviouslyPressed: false, shortcutOption: .function
        )
        #expect(forFunction == .none)
        let forControlOption = BuddyPushToTalkShortcut.shortcutTransition(
            for: .flagsChanged, keyCode: 58, modifierFlagsRawValue: controlOptionFlags,
            wasShortcutPreviouslyPressed: false, shortcutOption: .controlOption
        )
        #expect(forControlOption == .pressed)
    }

    @Test func shortcutsWhoseKeysIncludeTheOthersConflict() {
        #expect(ShortcutOption.function.conflicts(with: .function))
        #expect(ShortcutOption.function.conflicts(with: .shiftFunction), "holding shift + fn presses fn first")
        #expect(ShortcutOption.controlOption.conflicts(with: .controlOptionSpace))
        #expect(ShortcutOption.controlOption.conflicts(with: .controlOption))
        #expect(!ShortcutOption.function.conflicts(with: .controlOption))
        #expect(!ShortcutOption.shiftControl.conflicts(with: .controlOption))
    }

    @Test func theDictateKeyMovesOffPushToTalksKeys() {
        #expect(DictationSettings.resolvedShortcutOption(requestedShortcutOption: .function, pushToTalkShortcutOption: .controlOption) == .function)
        #expect(DictationSettings.resolvedShortcutOption(requestedShortcutOption: .function, pushToTalkShortcutOption: .function) != .function)
        #expect(DictationSettings.resolvedShortcutOption(requestedShortcutOption: .function, pushToTalkShortcutOption: .shiftFunction)
                .map { !$0.conflicts(with: .shiftFunction) } == true)
        #expect(DictationSettings.resolvedShortcutOption(requestedShortcutOption: .controlOptionSpace, pushToTalkShortcutOption: .shiftControl)
                .map(\.isModifierOnly) == true, "a + space shortcut would type its space into the field")
    }

    @Test func dictationOffersOnlyHeldKeysWithRightOptionFirst() {
        #expect(Array(DictationSettings.selectableShortcutOptions.prefix(2)) == [.rightOption, .function])
        let everyOptionIsHeldKeysOnly = DictationSettings.selectableShortcutOptions.allSatisfy { $0.isModifierOnly }
        #expect(everyOptionIsHeldKeysOnly)
        #expect(DictationSettings.defaultShortcutOption == .rightOption)
        #expect(DictationSettings.defaultKeyBehavior == .holdToTalk)
    }

    @Test func whicheverShortcutIsPressedFirstWins() {
        let dictationWhilePushToTalkHeld = ShortcutPressArbiter.resolve(
            pushToTalkTransition: .none, dictationTransition: .pressed,
            isPushToTalkPressed: true, isDictationPressed: false
        )
        #expect(dictationWhilePushToTalkHeld.dictationTransition == .none)

        let pushToTalkWhileDictationHeld = ShortcutPressArbiter.resolve(
            pushToTalkTransition: .pressed, dictationTransition: .none,
            isPushToTalkPressed: false, isDictationPressed: true
        )
        #expect(pushToTalkWhileDictationHeld.pushToTalkTransition == .none)

        let bothAtOnce = ShortcutPressArbiter.resolve(
            pushToTalkTransition: .pressed, dictationTransition: .pressed,
            isPushToTalkPressed: false, isDictationPressed: false
        )
        #expect(bothAtOnce == ShortcutPressArbiter.ResolvedTransitions(pushToTalkTransition: .pressed, dictationTransition: .none),
                "push-to-talk keeps working as it did")

        let releases = ShortcutPressArbiter.resolve(
            pushToTalkTransition: .released, dictationTransition: .released,
            isPushToTalkPressed: true, isDictationPressed: true
        )
        #expect(releases == ShortcutPressArbiter.ResolvedTransitions(pushToTalkTransition: .released, dictationTransition: .released))
    }

    @Test func theGlobeKeyWarningOnlyAppearsWhenFnAloneAlsoDoesSomethingElse() {
        #expect(GlobeKeySystemSetting.warning(forDictationShortcutOption: .function, globeKeyAction: .doNothing) == nil)
        #expect(GlobeKeySystemSetting.warning(forDictationShortcutOption: .function, globeKeyAction: .showEmojiAndSymbols)?.contains("emoji") == true)
        #expect(GlobeKeySystemSetting.warning(forDictationShortcutOption: .function, globeKeyAction: .startDictation)?.contains("Do Nothing") == true)
        #expect(GlobeKeySystemSetting.warning(forDictationShortcutOption: .function, globeKeyAction: nil) != nil,
                "no stored setting: the Mac's default may act")
        #expect(GlobeKeySystemSetting.warning(forDictationShortcutOption: .shiftControl, globeKeyAction: .showEmojiAndSymbols) == nil)
        #expect(GlobeKeySystemSetting.warning(forDictationShortcutOption: nil, globeKeyAction: .showEmojiAndSymbols) == nil)
    }

    @Test func theGlobeKeyWarningWritesTheKeyAndQuotesTheSettingTheBrandWay() {
        let everyWarning = [Optional(GlobeKeySystemSetting.Action.changeInputSource), .showEmojiAndSymbols, .startDictation, nil].compactMap {
            GlobeKeySystemSetting.warning(forDictationShortcutOption: .function, globeKeyAction: $0)
        }
        #expect(everyWarning.count == 4)
        for warning in everyWarning {
            #expect(warning.contains("Set “Press 🌐 key to” to Do Nothing in Keyboard settings."), "\(warning)")
            #expect(!warning.contains("\""), "curly quotes only: \(warning)")
            #expect(warning.contains(" Fn."), "the key is written Fn: \(warning)")
        }
    }

    // MARK: Mouse and scroll events on the tap

    private let mouseAndScrollEventTypes: [CGEventType] = [
        .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel
    ]

    @Test func theTapWatchesMousePressesAndScrollsButNotMouseMovement() {
        let monitoredEventTypes = GlobalPushToTalkShortcutMonitor.monitoredEventTypes
        for eventType in mouseAndScrollEventTypes {
            #expect(monitoredEventTypes.contains(eventType), "\(eventType.rawValue) is in the mask")
        }
        #expect(!monitoredEventTypes.contains(.mouseMoved), "movement would cost work on every event")
        #expect(!monitoredEventTypes.contains(.leftMouseDragged))
    }

    @Test func aMousePressOrScrollWhileTheDictateKeyIsHeldIsReportedToTheGesture() {
        for eventType in mouseAndScrollEventTypes {
            #expect(GlobalPushToTalkShortcutMonitor.dictationGestureEvent(
                forInterruptingEventType: eventType, isDictationShortcutHeld: true
            ) == .mouseOrScrollWhileHeld)
            #expect(GlobalPushToTalkShortcutMonitor.dictationGestureEvent(
                forInterruptingEventType: eventType, isDictationShortcutHeld: false
            ) == nil, "the user's own clicking is none of dictation's business")
        }
        #expect(GlobalPushToTalkShortcutMonitor.dictationGestureEvent(
            forInterruptingEventType: .keyDown, isDictationShortcutHeld: true
        ) == .otherKeyPressedWhileHeld)
        #expect(GlobalPushToTalkShortcutMonitor.dictationGestureEvent(
            forInterruptingEventType: .keyUp, isDictationShortcutHeld: true
        ) == nil)
    }

    @Test func aMousePressOrScrollNeverChangesPushToTalk() {
        for eventType in mouseAndScrollEventTypes {
            for wasPressed in [false, true] {
                let transition = BuddyPushToTalkShortcut.shortcutTransition(
                    for: eventType, keyCode: 0, modifierFlagsRawValue: controlOptionFlags,
                    wasShortcutPreviouslyPressed: wasPressed, shortcutOption: .controlOption
                )
                #expect(transition == .none, "push-to-talk keeps doing what it did")
            }
        }
    }

    @Test func pushToTalkCompletingOnAVeryYoungDictateTakeDiscardsTheTakeAndGoesThrough() {
        // Right Option, then ctrl: the user meant ctrl + option push-to-talk.
        let justUnderTheLimit = DictationKeyGesture.shortestHoldSeconds - 0.01
        let resolved = ShortcutPressArbiter.resolve(
            pushToTalkTransition: .pressed, dictationTransition: .none,
            isPushToTalkPressed: false, isDictationPressed: true,
            dictationKeyHeldSeconds: justUnderTheLimit
        )
        #expect(resolved.pushToTalkTransition == .pressed)
        #expect(resolved.discardsDictationTake)
    }

    @Test func pushToTalkCompletingOnAnOlderDictateTakeStaysSuppressed() {
        for heldSeconds in [DictationKeyGesture.shortestHoldSeconds, 1.0] {
            let resolved = ShortcutPressArbiter.resolve(
                pushToTalkTransition: .pressed, dictationTransition: .none,
                isPushToTalkPressed: false, isDictationPressed: true,
                dictationKeyHeldSeconds: heldSeconds
            )
            #expect(resolved.pushToTalkTransition == .none, "a deliberate take is not interrupted")
            #expect(!resolved.discardsDictationTake)
        }
        let unknownAge = ShortcutPressArbiter.resolve(
            pushToTalkTransition: .pressed, dictationTransition: .none,
            isPushToTalkPressed: false, isDictationPressed: true
        )
        #expect(unknownAge.pushToTalkTransition == .none)
        #expect(!unknownAge.discardsDictationTake)
    }

    @Test func aVeryYoungDictateTakeIsDiscardedWithoutTheKeyGesturesHelpNoLongerStartingAnything() {
        var gesture = DictationKeyGesture()
        #expect(gesture.handle(.pressed, atTime: 10, keyBehavior: .holdToTalk) == .startTake)
        #expect(gesture.handle(.otherKeyPressedWhileHeld, atTime: 10.1, keyBehavior: .holdToTalk) == .discardTake)
        #expect(gesture.handle(.released, atTime: 10.5, keyBehavior: .holdToTalk) == .none)
    }

    @Test func onlyAScrollTheUserIsMakingDiscardsATake() {
        let freshScroll = GlobalPushToTalkShortcutMonitor.dictationGestureEvent(
            forInterruptingEventType: .scrollWheel, isDictationShortcutHeld: true, scrollMomentumPhase: 0
        )
        #expect(freshScroll == .mouseOrScrollWhileHeld)
        for momentumPhase in [1, 2, 3] as [Int64] {
            #expect(GlobalPushToTalkShortcutMonitor.dictationGestureEvent(
                forInterruptingEventType: .scrollWheel, isDictationShortcutHeld: true, scrollMomentumPhase: momentumPhase
            ) == nil, "a flick still coasting was not made while the key was held")
        }
        #expect(GlobalPushToTalkShortcutMonitor.dictationGestureEvent(
            forInterruptingEventType: .leftMouseDown, isDictationShortcutHeld: true, scrollMomentumPhase: 2
        ) == .mouseOrScrollWhileHeld, "momentum only means something for a scroll")
    }

    @Test func mouseAndScrollEventsTakeTheCheapPath() {
        for eventType in mouseAndScrollEventTypes {
            #expect(GlobalPushToTalkShortcutMonitor.isMouseOrScrollEvent(eventType))
        }
        for eventType in [CGEventType.flagsChanged, .keyDown, .keyUp] {
            #expect(!GlobalPushToTalkShortcutMonitor.isMouseOrScrollEvent(eventType))
        }
    }
}
