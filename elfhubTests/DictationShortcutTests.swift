//
//  DictationShortcutTests.swift
//  elfhubTests
//
//  The Dictate key: the fn preset, which keys can't share with push-to-talk,
//  the two shortcuts on one event tap, and the warning about macOS's own
//  fn (Globe) key setting.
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

    @Test func fnAloneIsAHeldKeyShortcut() {
        #expect(ShortcutOption.function.displayText == "fn")
        #expect(ShortcutOption.function.keyCapsuleLabels == ["fn"])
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

    @Test func dictationOffersOnlyHeldKeysWithFnFirst() {
        #expect(DictationSettings.selectableShortcutOptions.first == .function)
        let everyOptionIsHeldKeysOnly = DictationSettings.selectableShortcutOptions.allSatisfy { $0.isModifierOnly }
        #expect(everyOptionIsHeldKeysOnly)
        #expect(DictationSettings.defaultShortcutOption == .function)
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
}
