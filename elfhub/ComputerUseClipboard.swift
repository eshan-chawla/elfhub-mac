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
//  typing: it goes through the consent gate. When the run ends, the user's
//  clipboard is put back, unless they copied something else meanwhile.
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

    /// Steps that may change the clipboard: putting text there, and the
    /// copy and cut keys (⌘C, ⌘X).
    static func mayChangeClipboard(_ action: CompanionScreenAction) -> Bool {
        switch action {
        case .writeClipboard:
            return true
        case let .key(comboString):
            let canonicalCombo = ConsentPolicy.canonicalKeyCombo(comboString)
            return canonicalCombo == "cmd+c" || canonicalCombo == "cmd+x"
        case let .withModifierKeys(_, innerAction):
            return mayChangeClipboard(innerAction)
        default:
            return false
        }
    }
}

/// One screen-agent sub-task's clipboard: what the user had before the run
/// first changed it, the change counts the run produced, and putting the
/// user's back at the end.
@MainActor
final class ComputerUseClipboardKeeper {
    private let pasteboard: ComputerUsePasteboard
    private let sleep: (TimeInterval) async -> Void
    /// After a ⌘C / ⌘X, how long to wait for the app to fill the clipboard.
    static let copyWaitSeconds: TimeInterval = 0.5
    static let copyPollIntervalSeconds: TimeInterval = 0.05

    private var changeCountsThisRunProduced: Set<Int> = []
    private var lastChangeCountThisRunProduced: Int?
    /// What the user had, saved before the run first changed the clipboard;
    /// nil until then. An empty array: nothing to put back (it was empty,
    /// or concealed or transient, which is never saved).
    private var usersSavedItems: [[String: Data]]?

    init(
        pasteboard: ComputerUsePasteboard,
        sleep: @escaping (TimeInterval) async -> Void = { seconds in try? await Task.sleep(for: .seconds(seconds)) }
    ) {
        self.pasteboard = pasteboard
        self.sleep = sleep
    }

    /// Called before a step that may change the clipboard: saves the
    /// user's clipboard the first time. Returns the change count before
    /// the step, for `recordChange(after:changeCountBeforeStep:)`.
    func prepareForStep(_ action: CompanionScreenAction) -> Int? {
        guard ComputerUseClipboardRules.mayChangeClipboard(action) else { return nil }
        if usersSavedItems == nil {
            usersSavedItems = ComputerUseClipboardRules.isConcealedOrTransient(types: pasteboard.types)
                ? []
                : pasteboard.copyOfItems()
        }
        return pasteboard.changeCount
    }

    /// Called after such a step was performed: the clipboard's new change
    /// count is the run's. A copy key may fill the clipboard a moment
    /// later, so it is waited for briefly; a copy that changed nothing
    /// (nothing selected) records nothing.
    func recordChange(after action: CompanionScreenAction, changeCountBeforeStep: Int) async {
        var waitedSeconds: TimeInterval = 0
        while pasteboard.changeCount == changeCountBeforeStep && waitedSeconds < Self.copyWaitSeconds {
            await sleep(Self.copyPollIntervalSeconds)
            waitedSeconds += Self.copyPollIntervalSeconds
        }
        guard pasteboard.changeCount != changeCountBeforeStep else { return }
        changeCountsThisRunProduced.insert(pasteboard.changeCount)
        lastChangeCountThisRunProduced = pasteboard.changeCount
    }

    /// read_clipboard: the run's own text, cut and masked when masking is
    /// on, fenced as outside content — or why not.
    func read(hidesPersonalNumbers: Bool, fenceMarker: String = UntrustedContentFence.makeMarker()) -> ComputerUseScreenTextReading {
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

    /// At the run's end: puts the user's clipboard back, unless it changed
    /// since the run's last change (the user copied something meanwhile).
    func putBackUsersClipboard() {
        defer {
            usersSavedItems = nil
            changeCountsThisRunProduced = []
            lastChangeCountThisRunProduced = nil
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

    func copyOfItems() -> [[String: Data]] {
        (pasteboard.pasteboardItems ?? []).map { pasteboardItem in
            var dataByType: [String: Data] = [:]
            for itemType in pasteboardItem.types {
                if let itemData = pasteboardItem.data(forType: itemType) {
                    dataByType[itemType.rawValue] = itemData
                }
            }
            return dataByType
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
