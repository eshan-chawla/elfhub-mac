//
//  ComputerUseClipboard.swift
//  elfhub
//
//  The screen agent moves text through the clipboard (copy a value from one
//  app, put text on the clipboard for a paste) without ever reading what
//  the user copied. read_clipboard reads only while the clipboard still
//  holds something the run itself put there (its own ⌘C / ⌘X or a
//  write_clipboard), and never an item marked concealed or transient
//  (password managers mark theirs). write_clipboard is a screen action like
//  typing: it goes through the consent gate. The user's clipboard is saved
//  before the run's first step of any kind (a click on an app's Copy button
//  changes it too) and put back when the run ends — a moment after a last
//  paste, so the app pastes the run's text — unless they copied something
//  else meanwhile.
//  A concealed or transient item of the user's is never saved, so it is
//  never put back either: the run's own text is cleared instead.
//
//  The pasteboard is a seam: the unit-test host never touches the real one.
//

import AppKit
import Foundation

/// The clipboard as the screen agent sees it.
@MainActor
protocol ComputerUsePasteboard: AnyObject {
    var changeCount: Int { get }
    var types: [String] { get }
    func string() -> String?
    func setString(_ text: String)
    /// Every item, every type, as data: what the user had, to put back.
    func copyOfItems() -> [[String: Data]]
    /// Replaces the clipboard with `items` (nothing when empty).
    func replaceItems(with items: [[String: Data]])
}

enum ComputerUseClipboardRules {
    /// Password managers mark what they copy with these (nspasteboard.org).
    static let concealedType = "org.nspasteboard.ConcealedType"
    static let transientType = "org.nspasteboard.TransientType"

    static let maximumReadCharacters = 8_000
    static let maximumWrittenCharacters = 8_000

    static let notTheRunsReason = "the clipboard holds something you didn't put there (the user may have copied it), so it isn't read. copy what you need first (cmd+c), then read it."
    static let concealedReason = "what's on the clipboard is marked private (a password manager's), so it isn't read."
    static let emptyReason = "there's no text on the clipboard."

    /// True when the clipboard may be read: it holds what the run put there
    /// (its change count is one the run produced) and nothing marked
    /// concealed or transient.
    static func canRead(currentChangeCount: Int, changeCountsThisRunProduced: Set<Int>, types: [String]) -> Bool {
        guard changeCountsThisRunProduced.contains(currentChangeCount) else { return false }
        return !isConcealedOrTransient(types: types)
    }

    static func isConcealedOrTransient(types: [String]) -> Bool {
        types.contains(concealedType) || types.contains(transientType)
    }

    /// Steps that may change the clipboard: putting text there, the copy
    /// and cut keys (⌘C, ⌘X) and an app's Copy or Cut menu items.
    static func mayChangeClipboard(_ action: CompanionScreenAction) -> Bool {
        switch action {
        case .writeClipboard:
            return true
        case let .key(comboString):
            let canonicalCombo = ConsentPolicy.canonicalKeyCombo(comboString)
            return canonicalCombo == "cmd+c" || canonicalCombo == "cmd+x"
        case let .chooseMenuItem(path):
            guard let itemTitle = path.last.map(normalizedMenuTitle) else { return false }
            return itemTitle == "copy" || itemTitle == "cut"
                || itemTitle.hasPrefix("copy ") || itemTitle.hasPrefix("cut ")
        case let .withModifierKeys(_, innerAction):
            return mayChangeClipboard(innerAction)
        default:
            return false
        }
    }

    /// The paste keys (⌘V, and Paste and Match Style's ⌥⇧⌘V or ⇧⌘V) and
    /// any menu item whose title starts with Paste: they put the
    /// clipboard's text into the focused field, so they're judged like
    /// typing, and the user's clipboard is put back only after they land.
    static let pasteKeyCombos: Set<String> = ["cmd+v", "cmd+shift+v", "cmd+opt+shift+v", "cmd+opt+v"].reduce(into: []) { combos, combo in
        combos.insert(ConsentPolicy.canonicalKeyCombo(combo))
    }

    static func isPaste(_ action: CompanionScreenAction) -> Bool {
        switch action {
        case let .key(comboString):
            return pasteKeyCombos.contains(ConsentPolicy.canonicalKeyCombo(comboString))
        case let .chooseMenuItem(path):
            return path.last.map(normalizedMenuTitle)?.hasPrefix("paste") ?? false
        case let .withModifierKeys(_, innerAction):
            return isPaste(innerAction)
        default:
            return false
        }
    }

    /// A menu title as compared: lowercased, without an ellipsis or spaces
    /// around it.
    static func normalizedMenuTitle(_ title: String) -> String {
        title.replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}

/// One screen-agent sub-task's clipboard: what the user had before the
/// run's first step, the change counts the run produced, and putting the
/// user's back at the end.
@MainActor
final class ComputerUseClipboardKeeper {
    private let pasteboard: ComputerUsePasteboard
    private let sleep: (TimeInterval) async -> Void
    private let now: () -> Date
    /// After a ⌘C / ⌘X, how long to wait for the app to fill the clipboard.
    static let copyWaitSeconds: TimeInterval = 0.5
    static let copyPollIntervalSeconds: TimeInterval = 0.05
    /// After a paste, how long before the user's clipboard may go back (the
    /// app reads the clipboard a moment after the key).
    static let pasteLandingSeconds: TimeInterval = 1.0

    /// Change counts the run's copy steps produced: what read_clipboard
    /// may read.
    private var changeCountsThisRunProduced: Set<Int> = []
    /// The clipboard's change count after the run's latest step that
    /// changed it (any step: a click on an app's own Copy button too).
    private var lastChangeCountThisRunProduced: Int?
    /// A copy step whose copy hadn't landed when the wait ended: its change
    /// count before. The next change, if it's the only one, is the run's.
    private var changeCountBeforeCopyThatHadNotLanded: Int?
    private var lastPasteAt: Date?
    /// What the user had, saved before the run's first step; nil until
    /// then. An empty array: nothing to put back (it was empty, or
    /// concealed or transient, which is never saved).
    private var usersSavedItems: [[String: Data]]?

    init(
        pasteboard: ComputerUsePasteboard,
        sleep: @escaping (TimeInterval) async -> Void = { seconds in try? await Task.sleep(for: .seconds(seconds)) },
        now: @escaping () -> Date = { Date() }
    ) {
        self.pasteboard = pasteboard
        self.sleep = sleep
        self.now = now
    }

    /// Called before every step: saves the user's clipboard the first
    /// time (any step may change it: an app's own Copy button), and takes
    /// in a late copy. Returns the change count before the step, for
    /// `recordChange(after:changeCountBeforeStep:)`.
    func prepareForStep(_ action: CompanionScreenAction) -> Int {
        if usersSavedItems == nil {
            usersSavedItems = ComputerUseClipboardRules.isConcealedOrTransient(types: pasteboard.types)
                ? []
                : pasteboard.copyOfItems()
        }
        takeInLateCopy()
        return pasteboard.changeCount
    }

    /// Called after a step was performed: a new change count is the run's.
    /// A copy may fill the clipboard a moment later, so it is waited for
    /// briefly; a copy that changed nothing (nothing selected) records
    /// nothing, but a change that lands later, alone, is still the run's.
    func recordChange(after action: CompanionScreenAction, changeCountBeforeStep: Int) async {
        let isCopyStep = ComputerUseClipboardRules.mayChangeClipboard(action)
        if ComputerUseClipboardRules.isPaste(action) {
            lastPasteAt = now()
        }
        if isCopyStep {
            var waitedSeconds: TimeInterval = 0
            while pasteboard.changeCount == changeCountBeforeStep && waitedSeconds < Self.copyWaitSeconds {
                await sleep(Self.copyPollIntervalSeconds)
                waitedSeconds += Self.copyPollIntervalSeconds
            }
        }
        guard pasteboard.changeCount != changeCountBeforeStep else {
            if isCopyStep { changeCountBeforeCopyThatHadNotLanded = changeCountBeforeStep }
            return
        }
        changeCountBeforeCopyThatHadNotLanded = nil
        lastChangeCountThisRunProduced = pasteboard.changeCount
        // Only a copy step's change may be read: a click's could be a copy
        // the user made at the same moment.
        if isCopyStep {
            changeCountsThisRunProduced.insert(pasteboard.changeCount)
        }
    }

    /// A copy that landed after its wait: exactly one change since its
    /// step is the run's; more than one, and the user copied too, so
    /// nothing is taken in.
    private func takeInLateCopy() {
        guard let changeCountBeforeCopy = changeCountBeforeCopyThatHadNotLanded,
              pasteboard.changeCount != changeCountBeforeCopy else { return }
        changeCountBeforeCopyThatHadNotLanded = nil
        guard pasteboard.changeCount == changeCountBeforeCopy + 1 else { return }
        lastChangeCountThisRunProduced = pasteboard.changeCount
        changeCountsThisRunProduced.insert(pasteboard.changeCount)
    }

    /// read_clipboard: the run's own text, cut and masked when masking is
    /// on, fenced as outside content — or why not.
    func read(hidesPersonalNumbers: Bool, fenceMarker: String = UntrustedContentFence.makeMarker()) -> ComputerUseScreenTextReading {
        takeInLateCopy()
        if ComputerUseClipboardRules.isConcealedOrTransient(types: pasteboard.types) {
            return .notRead(reason: ComputerUseClipboardRules.concealedReason)
        }
        guard ComputerUseClipboardRules.canRead(
            currentChangeCount: pasteboard.changeCount,
            changeCountsThisRunProduced: changeCountsThisRunProduced,
            types: pasteboard.types
        ) else {
            return .notRead(reason: ComputerUseClipboardRules.notTheRunsReason)
        }
        guard let clipboardText = pasteboard.string(), !clipboardText.isEmpty else {
            return .notRead(reason: ComputerUseClipboardRules.emptyReason)
        }
        return .read(AccessibilityControlSearch.readWindowTextResultText(
            windowText: clipboardText,
            applicationName: nil,
            windowTitle: nil,
            characterLimit: ComputerUseClipboardRules.maximumReadCharacters,
            fenceMarker: fenceMarker,
            hidesPersonalNumbers: hidesPersonalNumbers,
            sourceDescription: "the clipboard (copied from the screen)"
        ))
    }

    /// How long until the latest paste has surely landed; 0 without one.
    func secondsToWaitForLastPaste() -> TimeInterval {
        guard let lastPasteAt else { return 0 }
        return max(0, Self.pasteLandingSeconds - now().timeIntervalSince(lastPasteAt))
    }

    /// At the run's end: once a paste just before has landed, puts the
    /// user's clipboard back — only while it holds what the run put there
    /// (the user copied nothing meanwhile).
    func putBackUsersClipboard() async {
        let secondsToWait = secondsToWaitForLastPaste()
        if secondsToWait > 0 {
            await sleep(secondsToWait)
        }
        putBackUsersClipboardNow()
    }

    /// For a `defer`: puts it back now, or once a recent paste has landed.
    func putBackUsersClipboardWhenThePasteHasLanded() {
        guard secondsToWaitForLastPaste() > 0 else {
            putBackUsersClipboardNow()
            return
        }
        Task { @MainActor in
            await self.putBackUsersClipboard()
        }
    }

    private func putBackUsersClipboardNow() {
        takeInLateCopy()
        defer {
            usersSavedItems = nil
            changeCountsThisRunProduced = []
            lastChangeCountThisRunProduced = nil
            changeCountBeforeCopyThatHadNotLanded = nil
            lastPasteAt = nil
        }
        guard let usersSavedItems, let lastChangeCountThisRunProduced,
              pasteboard.changeCount == lastChangeCountThisRunProduced else { return }
        pasteboard.replaceItems(with: usersSavedItems)
    }
}

enum ComputerUsePasteboards {
    /// The real clipboard, or an in-memory one in the unit-test host (which
    /// never touches the user's clipboard).
    @MainActor
    static func forThisProcess() -> ComputerUsePasteboard {
        CompanionManager.isRunningUnitTests ? InMemoryComputerUsePasteboard() : SystemComputerUsePasteboard()
    }
}

/// A clipboard that lives only in memory: the unit-test host's.
@MainActor
final class InMemoryComputerUsePasteboard: ComputerUsePasteboard {
    private(set) var changeCount = 0
    private var items: [[String: Data]] = []

    var types: [String] { items.flatMap { $0.keys } }

    func string() -> String? {
        items.first?["public.utf8-plain-text"].flatMap { String(data: $0, encoding: .utf8) }
    }

    func setString(_ text: String) {
        replaceItems(with: [["public.utf8-plain-text": Data(text.utf8)]])
    }

    func copyOfItems() -> [[String: Data]] { items }

    func replaceItems(with items: [[String: Data]]) {
        self.items = items
        changeCount += 1
    }
}

/// The real clipboard, NSPasteboard.general.
@MainActor
final class SystemComputerUsePasteboard: ComputerUsePasteboard {
    private let pasteboard = NSPasteboard.general

    var changeCount: Int { pasteboard.changeCount }
    var types: [String] { (pasteboard.types ?? []).map(\.rawValue) }
    func string() -> String? { pasteboard.string(forType: .string) }

    func setString(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// Types copying apps write up front: asking for them doesn't make
    /// another app produce data it only promised.
    static let typesSavedWhenPresent: [String] = [
        "public.utf8-plain-text", "public.utf16-plain-text", "public.plain-text", "NSStringPboardType",
        "public.rtf", "com.apple.flat-rtfd", "public.html", "public.url", "public.file-url",
        "public.png", "public.tiff", "public.jpeg", "com.adobe.pdf",
    ]

    /// The item's types worth saving: those on the list above, in the
    /// item's order. A limit: macOS doesn't say whether another app's data
    /// is already on the clipboard or only promised (asking makes that app
    /// produce it, a file promise even writes the file), so only these are
    /// saved; file promises and other types (an app's own) aren't put back.
    static func typesToSave(from itemTypes: [String]) -> [String] {
        itemTypes.filter { typesSavedWhenPresent.contains($0) }
    }

    func copyOfItems() -> [[String: Data]] {
        (pasteboard.pasteboardItems ?? []).compactMap { pasteboardItem in
            var dataByType: [String: Data] = [:]
            for typeName in Self.typesToSave(from: pasteboardItem.types.map(\.rawValue)) {
                if let itemData = pasteboardItem.data(forType: NSPasteboard.PasteboardType(typeName)) {
                    dataByType[typeName] = itemData
                }
            }
            return dataByType.isEmpty ? nil : dataByType
        }
    }

    func replaceItems(with items: [[String: Data]]) {
        pasteboard.clearContents()
        let pasteboardItems = items.map { dataByType in
            let pasteboardItem = NSPasteboardItem()
            for (typeName, itemData) in dataByType {
                pasteboardItem.setData(itemData, forType: NSPasteboard.PasteboardType(typeName))
            }
            return pasteboardItem
        }
        if !pasteboardItems.isEmpty {
            pasteboard.writeObjects(pasteboardItems)
        }
    }
}
