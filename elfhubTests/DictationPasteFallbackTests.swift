//
//  DictationPasteFallbackTests.swift
//  elfhubTests
//
//  Paste never pastes the old clipboard: once ⌘V is pressed and the app
//  hasn't read the paste, nothing is typed after it and the take says it may
//  still paste, with its words left for Copy; the promise answers every read
//  for 3 s after ⌘V and only then does the clipboard come back; while those
//  3 s are open no other paste borrows the clipboard (its words are typed
//  instead); and each paste has a generation, so an earlier paste's late
//  deadline never ends a later paste's wait. A stand-in clipboard, a ⌘V
//  counter and hand-released waits: the user's clipboard is never touched,
//  no key is pressed and nothing sleeps.
//

import AppKit
import Foundation
import Testing
@testable import elfhub

/// A clipboard of the test's own. It holds either plain items (what the user
/// had, or what was put back) or elfhub's promise; an app reading the
/// promise asks the promise's provider for the text, as AppKit would.
@MainActor
private final class StandInClipboard: PasteFallbackClipboard {
    private static let transientPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let concealedPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    private(set) var changeCount = 0
    private var plainItems: [ClipboardPasteInserter.SavedClipboardItem]
    private weak var promisedTextProvider: NSPasteboardItemDataProvider?
    /// Makes the promise's write fail, as a full or locked clipboard would.
    var refusesWrites = false

    init(userText: String) {
        plainItems = [[(.string, Data(userText.utf8))]]
    }

    var holdsPromise: Bool { promisedTextProvider != nil }

    /// The clipboard's text while it holds plain items (nil while it holds
    /// the promise).
    var plainText: String? {
        guard !holdsPromise else { return nil }
        return plainItems.first?.first(where: { $0.0 == .string }).map { String(decoding: $0.1, as: UTF8.self) }
    }

    func copyOfItems() -> [ClipboardPasteInserter.SavedClipboardItem] {
        guard holdsPromise else { return plainItems }
        // Copying a promise reads it, as copying the real clipboard does.
        var copiedPromise: ClipboardPasteInserter.SavedClipboardItem = [
            (Self.transientPasteboardType, Data()),
            (Self.concealedPasteboardType, Data())
        ]
        if let promisedText = appReadsThePaste() {
            copiedPromise.append((.string, Data(promisedText.utf8)))
        }
        return [copiedPromise]
    }

    func writePromisedText(from dataProvider: NSPasteboardItemDataProvider) -> Bool {
        guard !refusesWrites else { return false }
        changeCount += 1
        plainItems = []
        promisedTextProvider = dataProvider
        return true
    }

    func restoreItems(_ savedClipboardItems: [ClipboardPasteInserter.SavedClipboardItem]) {
        changeCount += 1
        promisedTextProvider = nil
        plainItems = savedClipboardItems
    }

    /// The user copies something of their own.
    func userCopies(_ copiedText: String) {
        changeCount += 1
        promisedTextProvider = nil
        plainItems = [[(.string, Data(copiedText.utf8))]]
    }

    /// What an app handling ⌘V now gets: the promise's answer, or the plain
    /// text on the clipboard.
    func appReadsThePaste() -> String? {
        guard let promisedTextProvider else { return plainText }
        let askedItem = NSPasteboardItem()
        promisedTextProvider.pasteboard(nil, item: askedItem, provideDataForType: .string)
        return askedItem.string(forType: .string)
    }
}

/// Counts ⌘V presses instead of pressing a key.
@MainActor
private final class CommandVKey {
    private(set) var pressCount = 0

    func press() {
        pressCount += 1
    }
}

/// Waits that end only when the test releases them.
@MainActor
private final class HandReleasedWaits {
    private var pendingWaits: [(milliseconds: Int, continuation: CheckedContinuation<Void, Never>)] = []

    var pendingMilliseconds: [Int] { pendingWaits.map(\.milliseconds) }

    func wait(milliseconds: Int) async {
        await withCheckedContinuation { continuation in
            pendingWaits.append((milliseconds, continuation))
        }
    }

    /// Ends the earliest pending wait of this length.
    func releaseEarliest(milliseconds: Int) {
        guard let waitIndex = pendingWaits.firstIndex(where: { $0.milliseconds == milliseconds }) else { return }
        pendingWaits.remove(at: waitIndex).continuation.resume()
    }

    func releaseAll() {
        let allWaits = pendingWaits
        pendingWaits.removeAll()
        allWaits.forEach { $0.continuation.resume() }
    }
}

/// A paste started in the background; its result is set when it returns.
@MainActor
private final class StartedPaste {
    private(set) var result: ClipboardPasteResult?

    init(_ text: String, by inserter: ClipboardPasteInserter) {
        Task { @MainActor in
            self.result = await inserter.paste(text)
        }
    }
}

@MainActor
struct DictationPasteFallbackTests {

    private let usersOldClipboardText = "the user's old clipboard, maybe a password"

    private func makeInserter(
        clipboard: StandInClipboard,
        commandVKey: CommandVKey,
        waits: HandReleasedWaits
    ) -> ClipboardPasteInserter {
        ClipboardPasteInserter(
            clipboard: clipboard,
            pressCommandV: { commandVKey.press() },
            waitMilliseconds: { milliseconds in await waits.wait(milliseconds: milliseconds) }
        )
    }

    /// Lets the paste's own tasks run until `condition` holds (bounded, so a
    /// failing test ends instead of hanging).
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1_000 where !condition() {
            await Task.yield()
        }
    }

    /// Lets whatever is ready to run, run (for checking that nothing happens).
    private func letReadyWorkRun() async {
        for _ in 0..<100 {
            await Task.yield()
        }
    }

    /// What the inserter's promise answers if asked now (nil once it no
    /// longer answers).
    private func promiseAnswer(from inserter: ClipboardPasteInserter) -> String? {
        let askedItem = NSPasteboardItem()
        inserter.pasteboard(nil, item: askedItem, provideDataForType: .string)
        return askedItem.string(forType: .string)
    }

    /// Starts a paste and lets it run until its ⌘V is pressed and both its
    /// deadline and its 3 s are waiting.
    private func startPasteAndWaitForItsCommandV(
        _ text: String,
        by inserter: ClipboardPasteInserter,
        commandVKey: CommandVKey,
        waits: HandReleasedWaits
    ) async -> StartedPaste {
        let pressCountBefore = commandVKey.pressCount
        let paste = StartedPaste(text, by: inserter)
        await waitUntil {
            commandVKey.pressCount == pressCountBefore + 1
                && waits.pendingMilliseconds.contains(ClipboardRestoreTiming.pasteReadDeadlineMilliseconds)
                && waits.pendingMilliseconds.contains(ClipboardRestoreTiming.promiseAnswersForMilliseconds)
        }
        return paste
    }

    // MARK: The ladder

    @Test func nothingIsTypedAfterAnUnreadCommandV() async {
        var attemptedMethods: [DictationInsertionMethod] = []
        let outcome = await FocusedFieldTextInserter.insertByTheFirstMethodThatWorks(
            [.accessibilityInsert, .paste, .typeCharacters],
            insertedText: " hello there",
            attempt: { method in
                attemptedMethods.append(method)
                switch method {
                case .paste: return .pastePressedButUnread
                case .typeCharacters: return .inserted
                default: return .notInserted
                }
            },
            shouldContinue: { true }
        )
        #expect(outcome == .pastePressedButUnread, "the take says it may still paste, and its words wait for Copy")
        #expect(attemptedMethods == [.accessibilityInsert, .paste], "the app may still handle the ⌘V: typing now could put the words in twice")
    }

    @Test func aPasteThatNeverPressedCommandVStillFallsBackToTyping() async {
        var attemptedMethods: [DictationInsertionMethod] = []
        let outcome = await FocusedFieldTextInserter.insertByTheFirstMethodThatWorks(
            [.paste, .typeCharacters],
            insertedText: " hello there",
            attempt: { method in
                attemptedMethods.append(method)
                return method == .typeCharacters ? .inserted : .notInserted
            },
            shouldContinue: { true }
        )
        #expect(outcome == .inserted(method: .typeCharacters, insertedText: " hello there"))
        #expect(attemptedMethods == [.paste, .typeCharacters])
    }

    @Test func anUnreadPasteGetsItsOwnPillAndActionLogEntry() {
        let entry = DictationActionLogEntry.make(
            insertionOutcome: .pastePressedButUnread,
            textToInsert: "hello there",
            target: nil,
            wasTakeDiscarded: false,
            date: Date()
        )
        #expect(entry.actionSummary == "dictated 11 characters, ⌘V pressed but not read yet (it may still paste)")
        #expect(entry.outcome == .performed, "the ⌘V was posted")
        #expect(!entry.actionSummary.contains("hello"), "never the words")

        let discardedEntry = DictationActionLogEntry.make(
            insertionOutcome: .pastePressedButUnread,
            textToInsert: "hello there",
            target: nil,
            wasTakeDiscarded: true,
            date: Date()
        )
        #expect(discardedEntry.outcome == .stoppedWhileFiring, "stopped after the ⌘V was posted: it may still have pasted")

        #expect(DictationInsertionOutcome.unreadPastePillMessage == "It may still paste. If it doesn't, copy it from the menu bar.")
    }

    // MARK: One paste

    @Test func aReadPasteGoesInButTheClipboardComesBackOnlyAfterThreeSeconds() async {
        let clipboard = StandInClipboard(userText: usersOldClipboardText)
        let commandVKey = CommandVKey()
        let waits = HandReleasedWaits()
        let inserter = makeInserter(clipboard: clipboard, commandVKey: commandVKey, waits: waits)

        let paste = await startPasteAndWaitForItsCommandV("hello there", by: inserter, commandVKey: commandVKey, waits: waits)
        let changeCountAfterTheWrite = clipboard.changeCount

        // A clipboard manager reads the promise at once: the take counts as pasted.
        #expect(clipboard.appReadsThePaste() == "hello there")
        await waitUntil { paste.result != nil }
        #expect(paste.result == .pasted, "no typing follows a read")

        // The app itself reads it later, still within the 3 s: the words again.
        await letReadyWorkRun()
        #expect(clipboard.holdsPromise, "a read doesn't shorten the 3 s")
        #expect(clipboard.appReadsThePaste() == "hello there")
        await letReadyWorkRun()
        #expect(clipboard.changeCount == changeCountAfterTheWrite, "nothing was put back before the 3 s step")

        // The 3 s step: only now does the user's clipboard come back.
        waits.releaseEarliest(milliseconds: ClipboardRestoreTiming.promiseAnswersForMilliseconds)
        await waitUntil { !clipboard.holdsPromise }
        #expect(clipboard.plainText == usersOldClipboardText)
        waits.releaseAll()
    }

    @Test func anUnreadPasteFailsAndItsPromiseKeepsAnsweringForThreeSeconds() async {
        let clipboard = StandInClipboard(userText: usersOldClipboardText)
        let commandVKey = CommandVKey()
        let waits = HandReleasedWaits()
        let inserter = makeInserter(clipboard: clipboard, commandVKey: commandVKey, waits: waits)

        let paste = await startPasteAndWaitForItsCommandV("hello there", by: inserter, commandVKey: commandVKey, waits: waits)
        #expect(ClipboardRestoreTiming.promiseAnswersForMilliseconds == 3_000)
        #expect(commandVKey.pressCount == 1)

        // The app doesn't read the paste by the deadline.
        waits.releaseEarliest(milliseconds: ClipboardRestoreTiming.pasteReadDeadlineMilliseconds)
        await waitUntil { paste.result != nil }
        #expect(paste.result == .commandVPressedButUnread)

        // It handles the ⌘V late, within the 3 s: the words, never the old clipboard.
        #expect(clipboard.appReadsThePaste() == "hello there")
        #expect(clipboard.holdsPromise)

        // The 3 s are over: the user's clipboard comes back, and the promise is gone.
        waits.releaseEarliest(milliseconds: ClipboardRestoreTiming.promiseAnswersForMilliseconds)
        await waitUntil { !clipboard.holdsPromise }
        #expect(clipboard.plainText == usersOldClipboardText)
        #expect(commandVKey.pressCount == 1)
        waits.releaseAll()
    }

    @Test func somethingCopiedDuringTheThreeSecondsIsNeverOverwritten() async {
        let clipboard = StandInClipboard(userText: usersOldClipboardText)
        let commandVKey = CommandVKey()
        let waits = HandReleasedWaits()
        let inserter = makeInserter(clipboard: clipboard, commandVKey: commandVKey, waits: waits)

        let paste = await startPasteAndWaitForItsCommandV("hello there", by: inserter, commandVKey: commandVKey, waits: waits)
        waits.releaseEarliest(milliseconds: ClipboardRestoreTiming.pasteReadDeadlineMilliseconds)
        await waitUntil { paste.result != nil }
        #expect(paste.result == .commandVPressedButUnread)

        clipboard.userCopies("copied from the menu bar")
        let changeCountAfterTheUsersCopy = clipboard.changeCount
        #expect(promiseAnswer(from: inserter) == "hello there", "the 3 s aren't over yet")

        waits.releaseEarliest(milliseconds: ClipboardRestoreTiming.promiseAnswersForMilliseconds)
        await waitUntil { promiseAnswer(from: inserter) == nil }
        #expect(promiseAnswer(from: inserter) == nil, "the 3 s step ran: the promise no longer answers")
        #expect(clipboard.plainText == "copied from the menu bar")
        #expect(clipboard.changeCount == changeCountAfterTheUsersCopy, "and it put nothing back over the user's copy")
        waits.releaseAll()
    }

    @Test func aClipboardThatCantBeBorrowedNeverPressesCommandV() async {
        let clipboard = StandInClipboard(userText: usersOldClipboardText)
        clipboard.refusesWrites = true
        let commandVKey = CommandVKey()
        let waits = HandReleasedWaits()
        let inserter = makeInserter(clipboard: clipboard, commandVKey: commandVKey, waits: waits)

        let result = await inserter.paste("hello there")

        #expect(result == .commandVNotPressed, "nothing is pending, so typing may still be tried")
        #expect(commandVKey.pressCount == 0)
        #expect(clipboard.plainText == usersOldClipboardText)
        waits.releaseAll()
    }

    // MARK: While an earlier paste's 3 s are open

    @Test func aPasteDuringAnEarlierPastesThreeSecondsNeverTouchesTheClipboard() async {
        let clipboard = StandInClipboard(userText: usersOldClipboardText)
        let commandVKey = CommandVKey()
        let waits = HandReleasedWaits()
        let inserter = makeInserter(clipboard: clipboard, commandVKey: commandVKey, waits: waits)

        // Paste A: ⌘V pressed, not read by the deadline.
        let pasteA = await startPasteAndWaitForItsCommandV("first take", by: inserter, commandVKey: commandVKey, waits: waits)
        waits.releaseEarliest(milliseconds: ClipboardRestoreTiming.pasteReadDeadlineMilliseconds)
        await waitUntil { pasteA.result != nil }
        #expect(pasteA.result == .commandVPressedButUnread)
        let changeCountWithAsPromise = clipboard.changeCount

        // Paste B, inside A's 3 s.
        let pasteB = StartedPaste("second take", by: inserter)
        await waitUntil { pasteB.result != nil }

        #expect(pasteB.result == .commandVNotPressed, "nothing is pending for B, so its words are typed after A's ⌘V")
        #expect(commandVKey.pressCount == 1, "B presses no ⌘V")
        #expect(clipboard.changeCount == changeCountWithAsPromise, "B makes no clipboard write")
        #expect(clipboard.appReadsThePaste() == "first take", "A's ⌘V still gets A's words")
        waits.releaseAll()
    }

    @Test func anEarlierPastesLateReadDuringALaterTakeGetsItsOwnWords() async {
        let clipboard = StandInClipboard(userText: usersOldClipboardText)
        let commandVKey = CommandVKey()
        let waits = HandReleasedWaits()
        let inserter = makeInserter(clipboard: clipboard, commandVKey: commandVKey, waits: waits)

        let pasteA = await startPasteAndWaitForItsCommandV("first take", by: inserter, commandVKey: commandVKey, waits: waits)
        waits.releaseEarliest(milliseconds: ClipboardRestoreTiming.pasteReadDeadlineMilliseconds)
        await waitUntil { pasteA.result != nil }
        let changeCountWithAsPromise = clipboard.changeCount

        // A later take runs (and is typed) while A's 3 s are open.
        let pasteB = StartedPaste("second take", by: inserter)
        await waitUntil { pasteB.result != nil }

        // A's ⌘V is handled late: A's words, and nothing is put back early.
        #expect(clipboard.appReadsThePaste() == "first take")
        await letReadyWorkRun()
        #expect(clipboard.holdsPromise)
        #expect(clipboard.changeCount == changeCountWithAsPromise, "nothing is restored before A's 3 s end")

        waits.releaseEarliest(milliseconds: ClipboardRestoreTiming.promiseAnswersForMilliseconds)
        await waitUntil { !clipboard.holdsPromise }
        #expect(clipboard.plainText == usersOldClipboardText)
        waits.releaseAll()
    }

    // MARK: Generations

    @Test func anEarlierPastesLateDeadlineNeverEndsALaterPastesWait() async {
        let clipboard = StandInClipboard(userText: usersOldClipboardText)
        let commandVKey = CommandVKey()
        let waits = HandReleasedWaits()
        let inserter = makeInserter(clipboard: clipboard, commandVKey: commandVKey, waits: waits)

        // Paste A's 3 s end before its deadline fires (only a test can order them so).
        let pasteA = await startPasteAndWaitForItsCommandV("first take", by: inserter, commandVKey: commandVKey, waits: waits)
        waits.releaseEarliest(milliseconds: ClipboardRestoreTiming.promiseAnswersForMilliseconds)
        await waitUntil { pasteA.result != nil }
        #expect(pasteA.result == .commandVPressedButUnread, "the promise stopped answering, so A ends unread")
        #expect(clipboard.plainText == usersOldClipboardText)

        // Paste B borrows the clipboard; then A's deadline fires.
        let pasteB = await startPasteAndWaitForItsCommandV("second take", by: inserter, commandVKey: commandVKey, waits: waits)
        waits.releaseEarliest(milliseconds: ClipboardRestoreTiming.pasteReadDeadlineMilliseconds)
        await letReadyWorkRun()
        #expect(pasteB.result == nil, "A's deadline doesn't end B's wait")

        #expect(clipboard.appReadsThePaste() == "second take")
        await waitUntil { pasteB.result != nil }
        #expect(pasteB.result == .pasted)
        waits.releaseAll()
    }
}
