//
//  ClipboardPasteInserter.swift
//  elfhub
//
//  Dictation's paste fallback (Settings › Controls › "Paste when it can't
//  type directly", off by default): for apps where inserting or typing
//  doesn't work. It borrows the clipboard as briefly as it can and puts back
//  what the user had there:
//   1. Keep a copy of everything on the clipboard.
//   2. Put a promise on it (marked transient and concealed, so clipboard
//      managers don't keep it, and current-host only, so it never reaches
//      Universal Clipboard): the text is handed over only when an app asks.
//   3. Press ⌘V — the "v" key found in the user's keyboard layout, so it
//      works in Dvorak or AZERTY — tagged as elfhub's own event.
//   4. When the app reads the promise, that's the proof the paste happened.
//      The old clipboard comes back max(50, 450 − read time) ms later (some
//      apps read twice), but only if nothing else changed it meanwhile.
//   5. Not read within a second: the paste counts as failed and nothing else
//      is tried (the app may still handle the ⌘V, so typing could put the
//      words in twice); the words wait in the menu bar for Copy. The promise
//      keeps answering with them until 3 s after ⌘V, so a late ⌘V pastes the
//      words, never the old clipboard; then the clipboard comes back, under
//      the same rule.
//  Each paste carries a generation: a newer paste puts back the clipboard an
//  older one saved, and the older one's late steps do nothing.
//  The idea and timings come from OpenWhispr (MIT; see NOTICE).
//

import AppKit
import Carbon
import Foundation

/// When to put the clipboard back. Pure, so it can be tested.
enum ClipboardRestoreTiming {
    /// How long the app has to read the pasted text.
    static let pasteReadDeadlineMilliseconds = 1_000

    /// How long after ⌘V the promise keeps answering with the words when the
    /// app hasn't read them by the deadline: an app that handles the ⌘V late
    /// still pastes the words, never the clipboard the user had.
    static let promiseAnswersForMilliseconds = 3_000

    /// Wait after the app read the text before restoring: apps that read
    /// slowly tend to read again, so give them up to ~450 ms in all.
    static func restoreDelayMilliseconds(afterReadTookMilliseconds readMilliseconds: Int) -> Int {
        max(50, 450 - readMilliseconds)
    }

    /// Only restore while the clipboard still holds elfhub's paste; if the
    /// user (or an app) copied something since, that stays.
    static func shouldRestore(currentChangeCount: Int, changeCountAfterOurWrite: Int) -> Bool {
        currentChangeCount == changeCountAfterOurWrite
    }
}

/// How a paste went.
enum ClipboardPasteResult: Equatable {
    /// The app read the promise: the words went in.
    case pasted
    /// The clipboard couldn't be borrowed, so ⌘V was never pressed: another
    /// way may still be tried.
    case commandVNotPressed
    /// ⌘V was pressed and the app hadn't read the words by the deadline. It
    /// may still handle the ⌘V late, so nothing else may be tried.
    case commandVPressedButUnread
}

/// The clipboard as the paste fallback uses it. The app's is the system
/// clipboard; tests stand in their own, so the user's clipboard is never
/// touched.
@MainActor
protocol PasteFallbackClipboard: AnyObject {
    var changeCount: Int { get }
    func copyOfItems() -> [ClipboardPasteInserter.SavedClipboardItem]
    /// Puts a promise of text on the clipboard (transient, concealed, this
    /// Mac only); `dataProvider` hands the text over when an app asks.
    func writePromisedText(from dataProvider: NSPasteboardItemDataProvider) -> Bool
    func restoreItems(_ savedClipboardItems: [ClipboardPasteInserter.SavedClipboardItem])
}

@MainActor
final class ClipboardPasteInserter: NSObject, NSPasteboardItemDataProvider {
    static let shared = ClipboardPasteInserter()

    typealias SavedClipboardItem = [(NSPasteboard.PasteboardType, Data)]

    /// What the user had on the clipboard, kept while a paste borrows it.
    private struct BorrowedClipboard {
        let savedClipboardItems: [SavedClipboardItem]
        /// While the clipboard still has this count, it holds the paste's
        /// promise.
        let changeCountAfterOurWrite: Int
    }

    private let clipboard: PasteFallbackClipboard
    /// Presses ⌘V in the app in front. Tests count the presses instead.
    private let pressCommandV: @MainActor () -> Void
    /// Waits the given milliseconds. Tests release the waits by hand.
    private let waitMilliseconds: @MainActor (Int) async -> Void

    /// Goes up by one with every paste. A paste's late steps (its deadline,
    /// the end of its 3 s, putting the clipboard back) carry the generation
    /// they belong to and do nothing once a newer paste has begun.
    private var latestPasteGeneration = 0

    // The latest paste's own state.

    /// The words the promise hands over, while it answers.
    private var textBeingPasted: String?
    private var pasteStartTime: Date?
    private var pasteReadContinuation: CheckedContinuation<Int?, Never>?
    /// Set from writing the promise until the clipboard comes back.
    private var borrowedClipboard: BorrowedClipboard?

    init(
        clipboard: PasteFallbackClipboard = SystemPasteFallbackClipboard(),
        pressCommandV: @escaping @MainActor () -> Void = { ClipboardPasteInserter.postCommandV() },
        waitMilliseconds: @escaping @MainActor (Int) async -> Void = { milliseconds in
            try? await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000)
        }
    ) {
        self.clipboard = clipboard
        self.pressCommandV = pressCommandV
        self.waitMilliseconds = waitMilliseconds
        super.init()
    }

    /// Pastes `text` into the app in front.
    func paste(_ text: String) async -> ClipboardPasteResult {
        latestPasteGeneration += 1
        let pasteGeneration = latestPasteGeneration
        let savedClipboardItems = clipboardItemsToPutBack()
        // An older paste still waiting to be read ends as unread; its other
        // late steps do nothing from here.
        endTheWaitForTheRead(readMilliseconds: nil)
        borrowedClipboard = nil

        textBeingPasted = text
        guard clipboard.writePromisedText(from: self) else {
            textBeingPasted = nil
            clipboard.restoreItems(savedClipboardItems)
            return .commandVNotPressed
        }
        borrowedClipboard = BorrowedClipboard(
            savedClipboardItems: savedClipboardItems,
            changeCountAfterOurWrite: clipboard.changeCount
        )

        pasteStartTime = Date()
        pressCommandV()
        putTheClipboardBackWhenThePromiseEnds(forPasteOfGeneration: pasteGeneration)
        guard let readMilliseconds = await waitForTheAppToReadThePaste(ofGeneration: pasteGeneration) else {
            // The app may still handle the ⌘V: the promise keeps answering
            // with the words until its 3 s are over.
            return .commandVPressedButUnread
        }
        await waitMilliseconds(ClipboardRestoreTiming.restoreDelayMilliseconds(afterReadTookMilliseconds: readMilliseconds))
        stopAnsweringAndPutTheClipboardBack(forPasteOfGeneration: pasteGeneration)
        return .pasted
    }

    /// What the user had on the clipboard. While an older paste's promise is
    /// still on it (its 3 s aren't over), that's what the older paste saved:
    /// a copy now would copy the promise, and put the older words back
    /// instead of the user's clipboard.
    private func clipboardItemsToPutBack() -> [SavedClipboardItem] {
        if let borrowedClipboard, ClipboardRestoreTiming.shouldRestore(
            currentChangeCount: clipboard.changeCount,
            changeCountAfterOurWrite: borrowedClipboard.changeCountAfterOurWrite
        ) {
            return borrowedClipboard.savedClipboardItems
        }
        return clipboard.copyOfItems()
    }

    /// The promise answers until 3 s after ⌘V; then the clipboard comes back
    /// (if the app's read hasn't brought it back sooner).
    private func putTheClipboardBackWhenThePromiseEnds(forPasteOfGeneration pasteGeneration: Int) {
        let waitMilliseconds = self.waitMilliseconds
        Task { @MainActor [weak self] in
            await waitMilliseconds(ClipboardRestoreTiming.promiseAnswersForMilliseconds)
            self?.stopAnsweringAndPutTheClipboardBack(forPasteOfGeneration: pasteGeneration)
        }
    }

    /// The promise stops answering and the user's clipboard comes back,
    /// unless something else was copied meanwhile. Only for the latest
    /// paste: an older paste's late call does nothing, so it never takes a
    /// newer paste's words off the promise or puts the old clipboard over it.
    private func stopAnsweringAndPutTheClipboardBack(forPasteOfGeneration pasteGeneration: Int) {
        guard pasteGeneration == latestPasteGeneration, let borrowedClipboard else { return }
        self.borrowedClipboard = nil
        textBeingPasted = nil
        if ClipboardRestoreTiming.shouldRestore(
            currentChangeCount: clipboard.changeCount,
            changeCountAfterOurWrite: borrowedClipboard.changeCountAfterOurWrite
        ) {
            clipboard.restoreItems(borrowedClipboard.savedClipboardItems)
        }
    }

    // MARK: The promise

    nonisolated func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        // Asked for by the app pasting; AppKit calls this on the main thread.
        if Thread.isMainThread {
            MainActor.assumeIsolated { provideTextBeingPasted(to: item, forType: type) }
        } else {
            DispatchQueue.main.sync {
                MainActor.assumeIsolated { provideTextBeingPasted(to: item, forType: type) }
            }
        }
    }

    /// Only the latest paste's words, and only while its promise answers.
    private func provideTextBeingPasted(to item: NSPasteboardItem, forType type: NSPasteboard.PasteboardType) {
        guard type == .string, let textBeingPasted else { return }
        item.setString(textBeingPasted, forType: .string)
        let readMilliseconds = Int((Date().timeIntervalSince(pasteStartTime ?? Date())) * 1_000)
        endTheWaitForTheRead(readMilliseconds: readMilliseconds)
    }

    nonisolated func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {}

    /// The milliseconds the app took to read the text, or nil if it didn't
    /// by the deadline.
    private func waitForTheAppToReadThePaste(ofGeneration pasteGeneration: Int) async -> Int? {
        let waitMilliseconds = self.waitMilliseconds
        return await withCheckedContinuation { continuation in
            pasteReadContinuation = continuation
            Task { @MainActor [weak self] in
                await waitMilliseconds(ClipboardRestoreTiming.pasteReadDeadlineMilliseconds)
                // An older paste's deadline never ends a newer paste's wait.
                guard let self, self.latestPasteGeneration == pasteGeneration else { return }
                self.endTheWaitForTheRead(readMilliseconds: nil)
            }
        }
    }

    /// Ends the latest paste's wait for the read, if it's still waiting.
    private func endTheWaitForTheRead(readMilliseconds: Int?) {
        pasteReadContinuation?.resume(returning: readMilliseconds)
        pasteReadContinuation = nil
    }

    // MARK: ⌘V

    static func postCommandV() {
        let eventSource = CGEventSource(stateID: .hidSystemState)
        let virtualKeyCode = Self.keyCodeForV()
        for isKeyDown in [true, false] {
            guard let keyEvent = CGEvent(keyboardEventSource: eventSource, virtualKey: virtualKeyCode, keyDown: isKeyDown) else { continue }
            keyEvent.flags = .maskCommand
            ScreenActionSynthesizer.postTaggedKeyboardEvent(keyEvent)
        }
    }

    /// The key that types "v" in the user's ASCII-capable keyboard layout
    /// (what macOS matches ⌘ shortcuts against); the US key otherwise.
    private static func keyCodeForV() -> CGKeyCode {
        let usKeyCodeForV = CGKeyCode(kVK_ANSI_V)
        guard let inputSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layoutDataPointer = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else {
            return usKeyCodeForV
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(layoutDataPointer).takeUnretainedValue() as Data
        return layoutData.withUnsafeBytes { rawBuffer -> CGKeyCode in
            guard let keyboardLayout = rawBuffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else {
                return usKeyCodeForV
            }
            for candidateKeyCode in 0..<128 {
                var deadKeyState: UInt32 = 0
                var characters = [UniChar](repeating: 0, count: 4)
                var characterCount = 0
                let translateStatus = UCKeyTranslate(
                    keyboardLayout,
                    UInt16(candidateKeyCode),
                    UInt16(kUCKeyActionDisplay),
                    0,
                    UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysBit),
                    &deadKeyState,
                    characters.count,
                    &characterCount,
                    &characters
                )
                if translateStatus == noErr, characterCount == 1, characters[0] == UniChar(("v" as Unicode.Scalar).value) {
                    return CGKeyCode(candidateKeyCode)
                }
            }
            return usKeyCodeForV
        }
    }
}

/// The system clipboard, for the app.
@MainActor
final class SystemPasteFallbackClipboard: PasteFallbackClipboard {
    /// nspasteboard.org's markers: don't keep it in a history, don't show it.
    private static let transientPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let concealedPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    private var pasteboard: NSPasteboard { .general }

    /// Holds nothing of its own, so it can be the inserter's default
    /// argument.
    nonisolated init() {}

    var changeCount: Int { pasteboard.changeCount }

    func copyOfItems() -> [ClipboardPasteInserter.SavedClipboardItem] {
        (pasteboard.pasteboardItems ?? []).map { pasteboardItem in
            pasteboardItem.types.compactMap { pasteboardType in
                pasteboardItem.data(forType: pasteboardType).map { (pasteboardType, $0) }
            }
        }
    }

    func writePromisedText(from dataProvider: NSPasteboardItemDataProvider) -> Bool {
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let promisedItem = NSPasteboardItem()
        promisedItem.setDataProvider(dataProvider, forTypes: [.string])
        promisedItem.setData(Data(), forType: Self.transientPasteboardType)
        promisedItem.setData(Data(), forType: Self.concealedPasteboardType)
        return pasteboard.writeObjects([promisedItem])
    }

    func restoreItems(_ savedClipboardItems: [ClipboardPasteInserter.SavedClipboardItem]) {
        pasteboard.clearContents()
        guard !savedClipboardItems.isEmpty else { return }
        let restoredItems = savedClipboardItems.map { savedItem -> NSPasteboardItem in
            let restoredItem = NSPasteboardItem()
            for (pasteboardType, itemData) in savedItem {
                restoredItem.setData(itemData, forType: pasteboardType)
            }
            return restoredItem
        }
        pasteboard.writeObjects(restoredItems)
    }
}
