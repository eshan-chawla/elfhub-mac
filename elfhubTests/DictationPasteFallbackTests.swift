//
//  DictationPasteFallbackTests.swift
//  elfhubTests
//
//  Paste never pastes the old clipboard: once ⌘V is pressed and the app
//  hasn't read the paste, nothing is typed after it and the take fails with
//  its words left for Copy; the promise keeps answering for 3 s after ⌘V
//  before the clipboard comes back; and each paste has a generation, so an
//  older paste's late restore or answer never lands on a newer paste. A
//  stand-in clipboard, a ⌘V counter and hand-released waits: the user's
//  clipboard is never touched, no key is pressed and nothing sleeps.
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

    /// Ends every pending wait shorter than the paste's read deadline: the
    /// short wait after the app read the paste.
    func releaseWaitsAfterTheRead() {
        let waitsAfterTheRead = pendingWaits.filter { $0.milliseconds < ClipboardRestoreTiming.pasteReadDeadlineMilliseconds }
        pendingWaits.removeAll { $0.milliseconds < ClipboardRestoreTiming.pasteReadDeadlineMilliseconds }
        waitsAfterTheRead.forEach { $0.continuation.resume() }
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
        #expect(outcome == .failed, "the take fails, so its words wait in the menu bar for Copy")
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

    // MARK: One paste

    @Test func aPasteTheAppReadsInTimeGoesInAndTheClipboardComesBack() async {
        let clipboard = StandInClipboard(userText: usersOldClipboardText)
        let commandVKey = CommandVKey()
        let waits = HandReleasedWaits()
        let inserter = makeInserter(clipboard: clipboard, commandVKey: commandVKey, waits: waits)

        let paste = StartedPaste("hello there", by: inserter)
        await waitUntil { commandVKey.pressCount == 1 && waits.pendingMilliseconds.contains(ClipboardRestoreTiming.pasteReadDeadlineMilliseconds) }
        #expect(clipboard.appReadsThePaste() == "hello there")
        await waitUntil { waits.pendingMilliseconds.contains { $0 < ClipboardRestoreTiming.pasteReadDeadlineMilliseconds } }
        waits.releaseWaitsAfterTheRead()
        await waitUntil { paste.result != nil }

        #expect(paste.result == .pasted)
        #expect(clipboard.plainText == usersOldClipboardText)
        waits.releaseAll()
    }

    @Test func anUnreadPasteFailsAndItsPromiseKeepsAnsweringForThreeSeconds() async {
        let clipboard = StandInClipboard(userText: usersOldClipboardText)
        let commandVKey = CommandVKey()
        let waits = HandReleasedWaits()
        let inserter = makeInserter(clipboard: clipboard, commandVKey: commandVKey, waits: waits)

        let paste = StartedPaste("hello there", by: inserter)
        await waitUntil {
            waits.pendingMilliseconds.contains(ClipboardRestoreTiming.pasteReadDeadlineMilliseconds)
                && waits.pendingMilliseconds.contains(ClipboardRestoreTiming.promiseAnswersForMilliseconds)
        }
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

        let paste = StartedPaste("hello there", by: inserter)
        await waitUntil { waits.pendingMilliseconds.contains(ClipboardRestoreTiming.promiseAnswersForMilliseconds) }
        waits.releaseEarliest(milliseconds: ClipboardRestoreTiming.pasteReadDeadlineMilliseconds)
        await waitUntil { paste.result != nil }
        #expect(paste.result == .commandVPressedButUnread)

        clipboard.userCopies("copied from the menu bar")
        waits.releaseEarliest(milliseconds: ClipboardRestoreTiming.promiseAnswersForMilliseconds)
        await letReadyWorkRun()
        #expect(clipboard.plainText == "copied from the menu bar")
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

    // MARK: Generations

    @Test func anOlderPastesLateRestoreAndAnswerNeverLandOnANewerPaste() async {
        let clipboard = StandInClipboard(userText: usersOldClipboardText)
        let commandVKey = CommandVKey()
        let waits = HandReleasedWaits()
        let inserter = makeInserter(clipboard: clipboard, commandVKey: commandVKey, waits: waits)

        // Paste A: ⌘V pressed, not read by the deadline.
        let pasteA = StartedPaste("first take", by: inserter)
        await waitUntil { waits.pendingMilliseconds.contains(ClipboardRestoreTiming.promiseAnswersForMilliseconds) }
        waits.releaseEarliest(milliseconds: ClipboardRestoreTiming.pasteReadDeadlineMilliseconds)
        await waitUntil { pasteA.result != nil }
        #expect(pasteA.result == .commandVPressedButUnread)

        // Paste B, before A's 3 s are over.
        let pasteB = StartedPaste("second take", by: inserter)
        await waitUntil { commandVKey.pressCount == 2 && waits.pendingMilliseconds.contains(ClipboardRestoreTiming.pasteReadDeadlineMilliseconds) }

        // A's 3 s end while B's ⌘V waits to be read.
        waits.releaseEarliest(milliseconds: ClipboardRestoreTiming.promiseAnswersForMilliseconds)
        await letReadyWorkRun()
        #expect(clipboard.holdsPromise, "A's late restore doesn't put the old clipboard back over B's paste")
        #expect(clipboard.appReadsThePaste() == "second take", "B's paste gets B's words: not A's, not the old clipboard")

        await waitUntil { waits.pendingMilliseconds.contains { $0 < ClipboardRestoreTiming.pasteReadDeadlineMilliseconds } }
        waits.releaseWaitsAfterTheRead()
        await waitUntil { pasteB.result != nil }
        #expect(pasteB.result == .pasted)
        #expect(clipboard.plainText == usersOldClipboardText, "the user's own clipboard comes back, not A's words")
        waits.releaseAll()
    }

    @Test func anOlderPastesDeadlineNeverEndsANewerPastesWait() async {
        let clipboard = StandInClipboard(userText: usersOldClipboardText)
        let commandVKey = CommandVKey()
        let waits = HandReleasedWaits()
        let inserter = makeInserter(clipboard: clipboard, commandVKey: commandVKey, waits: waits)

        // Paste A is still waiting to be read when paste B begins.
        let pasteA = StartedPaste("first take", by: inserter)
        await waitUntil { commandVKey.pressCount == 1 && waits.pendingMilliseconds.contains(ClipboardRestoreTiming.pasteReadDeadlineMilliseconds) }
        let pasteB = StartedPaste("second take", by: inserter)
        await waitUntil { commandVKey.pressCount == 2 && pasteA.result != nil }
        #expect(pasteA.result == .commandVPressedButUnread, "a newer paste ends the older one's wait as unread")

        // A's deadline passes: B is still waiting, and its paste gets its words.
        waits.releaseEarliest(milliseconds: ClipboardRestoreTiming.pasteReadDeadlineMilliseconds)
        await letReadyWorkRun()
        #expect(pasteB.result == nil)
        #expect(clipboard.appReadsThePaste() == "second take")

        await waitUntil { waits.pendingMilliseconds.contains { $0 < ClipboardRestoreTiming.pasteReadDeadlineMilliseconds } }
        waits.releaseWaitsAfterTheRead()
        await waitUntil { pasteB.result != nil }
        #expect(pasteB.result == .pasted)
        #expect(clipboard.plainText == usersOldClipboardText)
        waits.releaseAll()
    }
}
