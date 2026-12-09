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
//   5. Not read within a second: the clipboard comes back at once and the
//      paste counts as failed, so dictation types the text instead.
//  The idea and timings come from OpenWhispr (MIT; see NOTICE).
//

import AppKit
import Carbon
import Foundation

/// When to put the clipboard back. Pure, so it can be tested.
enum ClipboardRestoreTiming {
    /// How long the app has to read the pasted text.
    static let pasteReadDeadlineMilliseconds = 1_000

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

@MainActor
final class ClipboardPasteInserter: NSObject, NSPasteboardItemDataProvider {
    static let shared = ClipboardPasteInserter()

    /// nspasteboard.org's markers: don't keep it in a history, don't show it.
    private static let transientPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let concealedPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    private var textBeingPasted: String?
    private var pasteStartTime: Date?
    private var pasteReadContinuation: CheckedContinuation<Int?, Never>?

    /// Pastes `text` into the app in front. True only when the app read it.
    func paste(_ text: String) async -> Bool {
        let pasteboard = NSPasteboard.general
        let savedClipboardItems = Self.copyOfClipboardItems(pasteboard)

        textBeingPasted = text
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let promisedItem = NSPasteboardItem()
        promisedItem.setDataProvider(self, forTypes: [.string])
        promisedItem.setData(Data(), forType: Self.transientPasteboardType)
        promisedItem.setData(Data(), forType: Self.concealedPasteboardType)
        guard pasteboard.writeObjects([promisedItem]) else {
            textBeingPasted = nil
            Self.restoreClipboardItems(savedClipboardItems, to: pasteboard)
            return false
        }
        let changeCountAfterOurWrite = pasteboard.changeCount

        pasteStartTime = Date()
        postCommandV()
        let readMilliseconds = await waitForTheAppToReadThePaste()

        if let readMilliseconds {
            let restoreDelayMilliseconds = ClipboardRestoreTiming.restoreDelayMilliseconds(afterReadTookMilliseconds: readMilliseconds)
            try? await Task.sleep(nanoseconds: UInt64(restoreDelayMilliseconds) * 1_000_000)
        }
        textBeingPasted = nil
        if ClipboardRestoreTiming.shouldRestore(currentChangeCount: pasteboard.changeCount, changeCountAfterOurWrite: changeCountAfterOurWrite) {
            Self.restoreClipboardItems(savedClipboardItems, to: pasteboard)
        }
        return readMilliseconds != nil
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

    private func provideTextBeingPasted(to item: NSPasteboardItem, forType type: NSPasteboard.PasteboardType) {
        guard type == .string, let textBeingPasted else { return }
        item.setString(textBeingPasted, forType: .string)
        let readMilliseconds = Int((Date().timeIntervalSince(pasteStartTime ?? Date())) * 1_000)
        pasteReadContinuation?.resume(returning: readMilliseconds)
        pasteReadContinuation = nil
    }

    nonisolated func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {}

    /// The milliseconds the app took to read the text, or nil if it didn't
    /// within the deadline.
    private func waitForTheAppToReadThePaste() async -> Int? {
        await withCheckedContinuation { continuation in
            pasteReadContinuation = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(ClipboardRestoreTiming.pasteReadDeadlineMilliseconds) * 1_000_000)
                guard let self, let pendingContinuation = self.pasteReadContinuation else { return }
                self.pasteReadContinuation = nil
                pendingContinuation.resume(returning: nil)
            }
        }
    }

    // MARK: ⌘V

    private func postCommandV() {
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

    // MARK: Saving and restoring the clipboard

    private typealias SavedClipboardItem = [(NSPasteboard.PasteboardType, Data)]

    private static func copyOfClipboardItems(_ pasteboard: NSPasteboard) -> [SavedClipboardItem] {
        (pasteboard.pasteboardItems ?? []).map { pasteboardItem in
            pasteboardItem.types.compactMap { pasteboardType in
                pasteboardItem.data(forType: pasteboardType).map { (pasteboardType, $0) }
            }
        }
    }

    private static func restoreClipboardItems(_ savedClipboardItems: [SavedClipboardItem], to pasteboard: NSPasteboard) {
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
