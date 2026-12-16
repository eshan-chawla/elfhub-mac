//
//  DiscardedDictateTakeActionLogTests.swift
//  elfhubTests
//
//  A Dictate take thrown away after "As you speak" already typed words still
//  changed a field, so it gets its one action-log entry (length only, never
//  the words). A discarded take that typed nothing logs nothing.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct DiscardedDictateTakeActionLogTests {

    private static let typedWords = "secret words that were typed"

    private static let target = DictationTarget(
        processIdentifier: 4242,
        bundleIdentifier: "com.example.notes",
        applicationName: "Notes",
        isElfhubItself: false,
        focusedTextFieldContext: nil
    )

    private func makeController(recordedEntries: RecordedEntries) -> FocusedFieldDictationController {
        let controller = FocusedFieldDictationController(
            buddyDictationManager: BuddyDictationManager(),
            companionEventBus: CompanionEventBus(),
            initialKeyBehavior: .holdToTalk,
            initialIsCleanupEnabled: false
        )
        controller.waitUntilKeyHasBeenHeldAlone = {}
        controller.currentUptimeSeconds = { 100 }
        controller.prepareForTake = {}
        controller.warmUpCleanupModel = {}
        controller.beginRecordingAndTargetCapture = { _ in }
        controller.recordActionLogEntry = { recordedEntries.entries.append($0) }
        return controller
    }

    private func typerThatTyped(_ words: String) -> FocusedFieldLiveTyper {
        var ledger = DictationTypingLedger()
        ledger.recordAppend(words, committedTextNowTyped: words, caretLocationBeforeAppend: 0)
        return FocusedFieldLiveTyper(
            targetCaptureTask: nil,
            lastTextInsertedIntoSameField: { _ in nil },
            shouldContinue: { true },
            initialLedger: ledger,
            initialTarget: Self.target
        )
    }

    private func typerThatTypedNothing() -> FocusedFieldLiveTyper {
        FocusedFieldLiveTyper(
            targetCaptureTask: nil,
            lastTextInsertedIntoSameField: { _ in nil },
            shouldContinue: { true }
        )
    }

    private func beginTake(_ controller: FocusedFieldDictationController, liveTyper: FocusedFieldLiveTyper) async {
        controller.handle(.pressed)
        await controller.takeStartGateTask?.value
        controller.liveTyper = liveTyper
    }

    private func expectOneLengthOnlyEntry(_ recordedEntries: RecordedEntries) {
        #expect(recordedEntries.entries.count == 1)
        guard let entry = recordedEntries.entries.first else { return }
        #expect(entry.actionKind == "dictate")
        #expect(entry.actionSummary.contains("\(Self.typedWords.count) characters"))
        #expect(!entry.actionSummary.contains("secret"))
        #expect(entry.targetApplicationBundleIdentifier == "com.example.notes")
        #expect(entry.outcome == .stoppedByUser)
    }

    @Test func escapeAfterWordsWereTypedLogsOneEntryWithTheLengthOnly() async {
        let recordedEntries = RecordedEntries()
        let controller = makeController(recordedEntries: recordedEntries)
        await beginTake(controller, liveTyper: typerThatTyped(Self.typedWords))

        controller.cancelTakeOnEscape()

        expectOneLengthOnlyEntry(recordedEntries)
        #expect(!controller.isTakeActive)
    }

    @Test func aMouseOrScrollDiscardAfterWordsWereTypedLogsOneEntry() async {
        let recordedEntries = RecordedEntries()
        let controller = makeController(recordedEntries: recordedEntries)
        await beginTake(controller, liveTyper: typerThatTyped(Self.typedWords))

        controller.handle(.mouseOrScrollWhileHeld)
        controller.cancelTake()

        expectOneLengthOnlyEntry(recordedEntries)
    }

    @Test func cancellingTwiceLogsTheTakeOnlyOnce() async {
        let recordedEntries = RecordedEntries()
        let controller = makeController(recordedEntries: recordedEntries)
        await beginTake(controller, liveTyper: typerThatTyped(Self.typedWords))

        controller.cancelTake()
        controller.cancelTake()

        #expect(recordedEntries.entries.count == 1)
    }

    @Test func aDiscardedTakeThatTypedNothingLogsNothing() async {
        let recordedEntries = RecordedEntries()
        let controller = makeController(recordedEntries: recordedEntries)
        await beginTake(controller, liveTyper: typerThatTypedNothing())

        controller.cancelTakeOnEscape()

        #expect(recordedEntries.entries.isEmpty)
        #expect(!controller.isTakeActive)
    }

    @Test func aDiscardedTakeWithoutALiveTyperLogsNothing() async {
        let recordedEntries = RecordedEntries()
        let controller = makeController(recordedEntries: recordedEntries)
        controller.handle(.pressed)
        await controller.takeStartGateTask?.value

        controller.cancelTake()

        #expect(recordedEntries.entries.isEmpty)
    }
}

@MainActor
private final class RecordedEntries {
    var entries: [ComputerUseAuditEntry] = []
}
