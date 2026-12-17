//
//  ClipboardPasteInserter.swift
//  elfhub
//
//  Dictation's paste fallback (Settings › Controls › "Paste when it can't
//  type directly", off by default): for apps where inserting or typing
//  doesn't work. It borrows the clipboard for 3 s after ⌘V and puts back
//  what the user had there:
//   1. Keep a copy of everything on the clipboard.
//   2. Put a promise on it (marked transient and concealed, so clipboard
//      managers don't keep it, and current-host only, so it never reaches
//      Universal Clipboard): the text is handed over only when an app asks.
//   3. Press ⌘V — the "v" key found in the user's keyboard layout, so it
//      works in Dvorak or AZERTY — tagged as elfhub's own event.
//   4. A read of the promise within a second counts as the paste: nothing
//      else is tried. It may be a clipboard manager's read rather than the
//      app's, so it doesn't end anything early.
//   5. Not read within a second: nothing else is tried either (the app may
//      still handle the ⌘V, so typing could put the words in twice); the
//      take says it may still paste, and the words wait in the menu bar for
//      Copy.
//   6. Either way, the promise answers every read with the words until 3 s
//      after ⌘V, so a late ⌘V pastes them, never the old clipboard. Only then
//      does the clipboard come back, and only if nothing else was copied
//      meanwhile.
//  While those 3 s are open, another paste never borrows the clipboard: it
//  presses no ⌘V and goes on down the ladder: typed where typing is in the
//  plan, else "copy it from the menu bar" (a target that isn't a text field
//  is paste-only). Each paste carries a generation, so an earlier paste's late deadline never
//  ends a later paste's wait.
//  The idea and the read deadline come from OpenWhispr (MIT; see NOTICE).
//

import AppKit
import Carbon
import Foundation

/// When to put the clipboard back. Pure, so it can be tested.
enum ClipboardRestoreTiming {
    /// How long the app has to read the pasted text.
    static let pasteReadDeadlineMilliseconds = 1_000

    /// How long after ⌘V the promise answers with the words, read or not:
    /// an app that handles the ⌘V late, or reads after a clipboard manager
    /// did, still pastes the words, never the clipboard the user had. The
    /// clipboard comes back only then.
    static let promiseAnswersForMilliseconds = 3_000

    /// Only restore while the clipboard still holds elfhub's paste; if the
    /// user (or an app) copied something since, that stays.
    static func shouldRestore(currentChangeCount: Int, changeCountAfterOurWrite: Int) -> Bool {
        currentChangeCount == changeCountAfterOurWrite
    }
}

/// How a paste went.
enum ClipboardPasteResult: Equatable {
    /// Something read the promise by the deadline (the app, or perhaps a
    /// clipboard manager): it counts as pasted, so nothing else is tried.
    case pasted
    /// The clipboard wasn't borrowed (an earlier paste's 3 s are still open,
    /// or the promise couldn't be written), so ⌘V was never pressed: another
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
    /// the end of its 3 s) carry the generation they belong to and do
    /// nothing once a later paste has begun.
    private var latestPasteGeneration = 0

    // The latest paste's own state.

    /// The words the promise hands over, while it answers.
    private var textBeingPasted: String?
    private var pasteReadContinuation: CheckedContinuation<Bool, Never>?
    /// Set from writing the promise until the end of its 3 s: while it's
    /// set, no other paste borrows the clipboard.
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
        // An earlier paste's 3 s are open: its ⌘V may still be handled and
        // must get its own words, and only its 3 s step may put the
        // clipboard back. This paste leaves the clipboard alone.
        guard borrowedClipboard == nil else { return .commandVNotPressed }

        latestPasteGeneration += 1
        let pasteGeneration = latestPasteGeneration
        let savedClipboardItems = clipboard.copyOfItems()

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

        pressCommandV()
        putTheClipboardBackWhenThePromiseEnds(forPasteOfGeneration: pasteGeneration)
        // Read or not, the promise keeps answering with the words until its
        // 3 s are over.
        let wasRead = await waitForTheAppToReadThePaste(ofGeneration: pasteGeneration)
        return wasRead ? .pasted : .commandVPressedButUnread
    }

    /// The promise answers until 3 s after ⌘V; only then does the clipboard
    /// come back.
    private func putTheClipboardBackWhenThePromiseEnds(forPasteOfGeneration pasteGeneration: Int) {
        let waitMilliseconds = self.waitMilliseconds
        Task { @MainActor [weak self] in
            await waitMilliseconds(ClipboardRestoreTiming.promiseAnswersForMilliseconds)
            self?.stopAnsweringAndPutTheClipboardBack(forPasteOfGeneration: pasteGeneration)
        }
    }

    /// The promise stops answering (a wait for its read ends as unread) and
    /// the user's clipboard comes back, unless something else was copied
    /// meanwhile.
    private func stopAnsweringAndPutTheClipboardBack(forPasteOfGeneration pasteGeneration: Int) {
        guard pasteGeneration == latestPasteGeneration, let borrowedClipboard else { return }
        self.borrowedClipboard = nil
        textBeingPasted = nil
        endTheWaitForTheRead(wasRead: false)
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

    /// The words, to every read while the promise answers.
    private func provideTextBeingPasted(to item: NSPasteboardItem, forType type: NSPasteboard.PasteboardType) {
        guard type == .string, let textBeingPasted else { return }
        item.setString(textBeingPasted, forType: .string)
        endTheWaitForTheRead(wasRead: true)
    }

    nonisolated func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {}

    /// True once something reads the promise, false if nothing did by the
    /// deadline.
    private func waitForTheAppToReadThePaste(ofGeneration pasteGeneration: Int) async -> Bool {
        let waitMilliseconds = self.waitMilliseconds
        return await withCheckedContinuation { continuation in
            pasteReadContinuation = continuation
            Task { @MainActor [weak self] in
                await waitMilliseconds(ClipboardRestoreTiming.pasteReadDeadlineMilliseconds)
                // An earlier paste's deadline never ends a later paste's wait.
                guard let self, self.latestPasteGeneration == pasteGeneration else { return }
                self.endTheWaitForTheRead(wasRead: false)
            }
        }
    }

    /// Ends the latest paste's wait for the read, if it's still waiting.
    private func endTheWaitForTheRead(wasRead: Bool) {
        pasteReadContinuation?.resume(returning: wasRead)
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
