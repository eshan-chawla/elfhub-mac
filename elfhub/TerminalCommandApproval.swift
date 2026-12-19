//
//  TerminalCommandApproval.swift
//  elfhub
//
//  A2: a Return pressed by the screen agent in a terminal runs whatever line
//  is in front of it, so that line is read through Accessibility and shown
//  on the approval card (ElfEffectApprovalGate, kind `terminal-command`)
//  before Return is sent — in every mode, "allow everything" included.
//
//   - A terminal is a known terminal app (by bundle id), or the terminal
//     panel of a known editor when the focused element is that panel
//     (`TerminalApplications`). Anything else falls to the ordinary consent
//     and high-impact checks. An editor's panel (VS Code, Cursor) draws its
//     own text, so its line is never trusted: it's always the user's step.
//   - The line is the caret's line of the focused element's text. When it
//     can't be read reliably (no text, no caret, an empty caret line, text
//     after the caret (a shell's suggestion), text after the line, a
//     command over several lines: a line continued with "\", a continuation
//     prompt on the caret line or the one above, an open quote or a
//     heredoc) nothing is pressed: it's the user's step.
//   - The card shows the exact line with hidden characters made visible,
//     the app and the working folder when the window says it (never under
//     ssh or tmux, whose folder isn't the window's). It never
//     offers "Always allow": a screen step has always seen the screen, so
//     Always allow could never apply (patterns are the command tool's, A3).
//     A spoken yes must name "run".
//   - Return is sent only while the line is still exactly the one shown
//     (read again at the moment of pressing, ScreenActionCoordinator), and a
//     typed or pasted line break into a terminal is refused: it would run
//     the line without its card.
//   - Kit screen steps are the named exception and don't come here.
//

import AppKit
import ApplicationServices
import Foundation

/// The terminals elfhub knows.
nonisolated enum TerminalApplications {
    /// Terminal apps: every Return in them runs a line (lowercased).
    static let terminalBundleIdentifiers: Set<String> = [
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "dev.warp.warp-stable",
        "dev.warp.warp-beta",
        "dev.warp.warp-preview",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "io.alacritty",
        "com.github.wez.wezterm",
        "co.zeit.hyper",
    ]

    /// Editors with a terminal panel: Return runs a line only when the
    /// panel has the focus (lowercased).
    static let editorsWithTerminalPanelsBundleIdentifiers: Set<String> = [
        "com.microsoft.vscode",
        "com.microsoft.vscodeinsiders",
        "com.vscodium",
        "com.exafunction.windsurf",
        // Cursor
        "com.todesktop.230313mzl4w4u92",
    ]

    static func isTerminalApplication(_ bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return terminalBundleIdentifiers.contains(bundleIdentifier.lowercased())
    }

    static func isEditorWithATerminalPanel(_ bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return editorsWithTerminalPanelsBundleIdentifiers.contains(bundleIdentifier.lowercased())
    }

    /// Whether Return would go to a terminal: a terminal app, or an editor
    /// whose focused element is its terminal panel (a text area whose name
    /// says "terminal", as the editors' own panels name themselves).
    static func returnGoesToATerminal(applicationBundleIdentifier: String?, focusedElement: TerminalFocusedElement?) -> Bool {
        if isTerminalApplication(applicationBundleIdentifier) { return true }
        guard isEditorWithATerminalPanel(applicationBundleIdentifier), let focusedElement else { return false }
        guard focusedElement.role == kAXTextAreaRole as String else { return false }
        return focusedElement.labels.contains { $0.lowercased().contains("terminal") }
    }
}

/// What Accessibility says about the focused element where Return would go.
nonisolated struct TerminalFocusedElement: Equatable, Sendable {
    var role: String?
    /// Its title, description and help: how an editor's terminal panel is known.
    var labels: [String]
    /// Its whole text (a terminal's text area holds the screen and the scrollback).
    var value: String?
    /// Where the caret is, in UTF-16 units as Accessibility counts them.
    var caretLocationInUTF16: Int?
    /// The folder its window says it is in (a terminal's proxy icon), when it says one.
    var windowFolderPath: String?
    /// Its window's title, which names the program running in it ("ssh", "tmux").
    var windowTitle: String?

    init(role: String?, labels: [String] = [], value: String?, caretLocationInUTF16: Int?, windowFolderPath: String? = nil, windowTitle: String? = nil) {
        self.role = role
        self.labels = labels
        self.value = value
        self.caretLocationInUTF16 = caretLocationInUTF16
        self.windowFolderPath = windowFolderPath
        self.windowTitle = windowTitle
    }
}

/// The line a Return would run, as the card shows it and as it's checked
/// again at the moment of pressing.
nonisolated struct TerminalCommandLine: Codable, Equatable, Sendable {
    /// The caret's whole line, exactly as the terminal holds it (its prompt included).
    let commandLineText: String
    let applicationName: String
    let applicationBundleIdentifier: String
    /// The working folder, when the terminal's window says it.
    let workingFolderPath: String?
}

/// What reading the line in front of a Return came to.
nonisolated enum TerminalLineReading: Equatable, Sendable {
    /// Return goes somewhere that isn't a terminal: nothing to show.
    case notATerminal
    /// A terminal, but its line can't be read reliably: the user's step.
    case unreadable(applicationName: String)
    case line(TerminalCommandLine)
}

nonisolated enum TerminalCommandRules {
    // Not localized: these reasons go back to the screen agent's model.
    /// What the screen agent (and the user, through it) is told when the line can't be read.
    static let unreadableLineReason = "I can't read the command — your step"
    /// The line changed between the card and the moment of pressing.
    static let changedLineReason = "the command line changed after the user's card, so Return wasn't pressed. look again; a new card shows the line as it is now."
    /// Return in a terminal with no card behind it (a step that didn't come through the run's card).
    static let noCardReason = "a line in a terminal runs only after the user allowed it on its card, so Return wasn't pressed."
    /// A typed or pasted line break into a terminal.
    static let lineBreakReason = "a line break would run the line in the terminal without its card. type the command without it, then press Return: the user is asked first."
    /// A control character (⌃C, ⌃O, a tab's completion…) typed into a terminal: the shell acts on it.
    static let controlCharacterReason = "a control character typed into a terminal can run or change the line without its card. type plain text, then press Return: the user is asked first."
    /// Any paste into a terminal: what the clipboard holds may run.
    static let pasteReason = "pasting into a terminal can run what's pasted without its card. type the command instead, then press Return: the user is asked first."
    /// No card can be shown for this step (no Elf asked for it).
    static let noApprovalCardReason = "this needs the user's OK on a card, which can't be shown here — your step"

    /// The control keys a shell takes as "accept the line": ⌃M (a carriage
    /// return), ⌃J (a line feed) and ⌃O (bash's operate-and-get-next, zsh's
    /// accept-line-and-down-history).
    static let lineAcceptingControlKeyNames: Set<String> = ["m", "j", "o"]

    /// Return with any keys held, the keypad's Enter, and a control key that
    /// accepts the line (`lineAcceptingControlKeyNames`).
    static func pressesReturn(_ action: CompanionScreenAction) -> Bool {
        guard case let .key(comboString) = action else { return false }
        let canonicalCombo = ConsentPolicy.canonicalKeyCombo(comboString)
        let comboParts = canonicalCombo.split(separator: "+").map(String.init)
        guard let finalKeyName = comboParts.last else { return false }
        if finalKeyName == "return" { return true }
        let modifierNames = Set(comboParts.dropLast())
        return modifierNames.contains("ctrl") && lineAcceptingControlKeyNames.contains(finalKeyName)
    }

    /// Typed text with a C0 control character (or DEL) in it: a terminal
    /// takes each as a key (⌃C, ⌃O, a tab's completion), never as text.
    static func typesAControlCharacter(_ action: CompanionScreenAction) -> Bool {
        switch action {
        case let .type(text):
            return text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        case let .withModifierKeys(_, innerAction):
            return typesAControlCharacter(innerAction)
        default:
            return false
        }
    }

    /// Every way a step may paste: the paste keys and a Paste menu item
    /// chosen (`ComputerUseClipboardRules.isPaste`), a click on a menu item
    /// titled Paste (the Edit menu or a context menu, opened by hand), and a
    /// right-click, which pastes in some terminals (iTerm2's setting).
    static func mayPaste(action: CompanionScreenAction, targetElementFacts: AccessibilityElementFacts?) -> Bool {
        if ComputerUseClipboardRules.isPaste(action) { return true }
        switch action.withoutModifierKeys {
        case .rightClick:
            return true
        case .click, .doubleClick, .tripleClick:
            guard let targetElementFacts, targetElementFacts.role == kAXMenuItemRole as String,
                  let menuItemTitle = targetElementFacts.title else { return false }
            return ComputerUseClipboardRules.normalizedMenuTitle(menuItemTitle).hasPrefix("paste")
        default:
            return false
        }
    }

    /// Typed text with a line break in it: typed into a terminal, it would
    /// run what's before it.
    static func typesALineBreak(_ action: CompanionScreenAction) -> Bool {
        switch action {
        case let .type(text):
            return containsALineBreak(text)
        case let .withModifierKeys(_, innerAction):
            return typesALineBreak(innerAction)
        default:
            return false
        }
    }

    static func containsALineBreak(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0 == "\n" || $0 == "\r" || $0 == "\u{2028}" || $0 == "\u{2029}" || $0 == "\u{85}" }
    }

    /// The reading for the app the keys go to and its focused element.
    static func reading(
        applicationBundleIdentifier: String?,
        applicationName: String?,
        focusedElement: TerminalFocusedElement?
    ) -> TerminalLineReading {
        guard TerminalApplications.returnGoesToATerminal(applicationBundleIdentifier: applicationBundleIdentifier, focusedElement: focusedElement),
              let applicationBundleIdentifier else {
            return .notATerminal
        }
        let shownApplicationName = applicationName ?? applicationBundleIdentifier
        // An editor's terminal panel draws its text itself: what Accessibility
        // reports there isn't reliably the line Return would run.
        guard TerminalApplications.isTerminalApplication(applicationBundleIdentifier) else {
            return .unreadable(applicationName: shownApplicationName)
        }
        guard let focusedElement,
              let value = focusedElement.value,
              let caretLocationInUTF16 = focusedElement.caretLocationInUTF16,
              let commandLineText = promptLine(in: value, caretLocationInUTF16: caretLocationInUTF16) else {
            return .unreadable(applicationName: shownApplicationName)
        }
        // Under ssh or tmux the window's folder is this Mac's, not where the
        // line runs: no folder is shown rather than a wrong one.
        let workingFolderPath = runsUnderSSHOrTmux(windowTitle: focusedElement.windowTitle) ? nil : focusedElement.windowFolderPath
        return .line(TerminalCommandLine(
            commandLineText: commandLineText,
            applicationName: shownApplicationName,
            applicationBundleIdentifier: applicationBundleIdentifier,
            workingFolderPath: workingFolderPath
        ))
    }

    /// Whether the window's title names ssh or tmux as what runs in it.
    static func runsUnderSSHOrTmux(windowTitle: String?) -> Bool {
        guard let windowTitle else { return false }
        return windowTitle.range(of: #"(^|[^a-z0-9])(ssh|tmux)([^a-z0-9]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The caret's whole line, or nil when it can't be told for sure what a
    /// Return would run: a caret outside the text, an empty caret line,
    /// text after the caret on its line (a shell's grey suggestion, which
    /// Return may run too), more text after the caret's line (a full-screen
    /// program, or the caret isn't at the prompt), or a command over several
    /// lines (`isPartOfACommandOverSeveralLines`).
    static func promptLine(in value: String, caretLocationInUTF16: Int) -> String? {
        let utf16View = value.utf16
        guard caretLocationInUTF16 >= 0, caretLocationInUTF16 <= utf16View.count else { return nil }
        let caretIndex = utf16View.index(utf16View.startIndex, offsetBy: caretLocationInUTF16)
        // A caret in the middle of a character pair isn't a place in the text.
        guard let caretCharacterIndex = caretIndex.samePosition(in: value.unicodeScalars) else { return nil }
        let unicodeScalars = value.unicodeScalars
        func isLineBreak(_ unicodeScalar: Unicode.Scalar) -> Bool {
            unicodeScalar == "\n" || unicodeScalar == "\r" || unicodeScalar == "\u{2028}" || unicodeScalar == "\u{2029}" || unicodeScalar == "\u{85}"
        }
        var lineStart = caretCharacterIndex
        while lineStart > unicodeScalars.startIndex {
            let previousIndex = unicodeScalars.index(before: lineStart)
            if isLineBreak(unicodeScalars[previousIndex]) { break }
            lineStart = previousIndex
        }
        var lineEnd = caretCharacterIndex
        while lineEnd < unicodeScalars.endIndex, !isLineBreak(unicodeScalars[lineEnd]) {
            lineEnd = unicodeScalars.index(after: lineEnd)
        }
        let textAfterTheLine = String(unicodeScalars[lineEnd...])
        guard textAfterTheLine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let textAfterTheCaretOnItsLine = String(unicodeScalars[caretCharacterIndex..<lineEnd])
        guard textAfterTheCaretOnItsLine.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let textBeforeTheLine = String(unicodeScalars[unicodeScalars.startIndex..<lineStart])
        let lineBefore = textBeforeTheLine
            .split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" })
            .dropLast()
            .last
            .map(String.init) ?? ""
        let caretLine = String(unicodeScalars[lineStart..<lineEnd])
        guard !caretLine.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        if isPartOfACommandOverSeveralLines(caretLine: caretLine, lineBefore: lineBefore) { return nil }
        return caretLine
    }

    /// A Return here may only add a line to a command still being written,
    /// so the caret's line isn't what runs: the line before ends in "\", the
    /// caret's line or the one before starts with a shell's continuation
    /// prompt (bash's "> ", zsh's "dquote> ", "quote> ", "heredoc> ",
    /// "cmdsubst> ", "pipe> ", "then> "…), or the caret's line leaves a
    /// quote open or starts a heredoc.
    static func isPartOfACommandOverSeveralLines(caretLine: String, lineBefore: String) -> Bool {
        if lineBefore.trimmingCharacters(in: .whitespaces).hasSuffix("\\") { return true }
        if startsWithAContinuationPrompt(caretLine) || startsWithAContinuationPrompt(lineBefore) { return true }
        return leavesAQuoteOpen(caretLine) || startsAHeredoc(caretLine)
    }

    /// bash's PS2 ("> ") or zsh's ("%_> ": the open constructs' names, such
    /// as "dquote> ", "for dquote> ", "cmdsubst> ").
    static func startsWithAContinuationPrompt(_ line: String) -> Bool {
        line.range(of: #"^\s*([a-z]+ )*([a-z]+)?> "#, options: .regularExpression) != nil
            || line.trimmingCharacters(in: .whitespaces) == ">"
            || line.range(of: #"^\s*([a-z]+ )*[a-z]+>$"#, options: .regularExpression) != nil
    }

    /// Whether a quote is still open at the end of the line, as a shell reads
    /// it: a backslash escapes the next character outside single quotes.
    static func leavesAQuoteOpen(_ line: String) -> Bool {
        var openQuote: Character?
        var nextCharacterIsEscaped = false
        for character in line {
            if nextCharacterIsEscaped {
                nextCharacterIsEscaped = false
                continue
            }
            switch openQuote {
            case "'":
                if character == "'" { openQuote = nil }
            case "\"":
                if character == "\\" { nextCharacterIsEscaped = true } else if character == "\"" { openQuote = nil }
            default:
                if character == "\\" {
                    nextCharacterIsEscaped = true
                } else if character == "'" || character == "\"" {
                    openQuote = character
                }
            }
        }
        return openQuote != nil
    }

    /// "<<" or "<<-" (a heredoc, whose lines follow), not "<<<" (a here-string, on this line).
    static func startsAHeredoc(_ line: String) -> Bool {
        line.range(of: #"(^|[^<])<<(?!<)"#, options: .regularExpression) != nil
    }
}

/// The approval card's kind for a terminal line (registered with the gate
/// as a screen step's kind: the screen agent's own step presses Return).
nonisolated enum TerminalCommandEffect: ElfEffectKindDefinition {
    typealias Payload = TerminalCommandLine

    /// Kept so a pattern an older build stored still decodes; it covers nothing (see `pattern(_:covers:)`).
    struct AlwaysAllowPattern: Codable, Equatable, Sendable {
        let exactCommandLineText: String
    }

    static let kind = ElfEffectKind(rawValue: "terminal-command")
    /// The line is already on the screen: its hidden characters are shown
    /// as code points for the user to judge, rather than refused.
    static let runsCommands = false
    /// A spoken yes must say "run" ("yes, run it"); a plain "yes" doesn't answer.
    static let spokenYesVerbKeywords = ["run"]

    // Not localized: the model reads it (see ElfEffectKindDefinition.plainWords).
    static func plainWords(for payload: TerminalCommandLine) -> String {
        "Run a command in a terminal"
    }

    static func shownPlainWords(for payload: TerminalCommandLine) -> String {
        String(
            localized: "Run a command in a terminal",
            comment: "Approval card title for a line the screen agent would run in a terminal."
        )
    }

    static func displayText(for payload: TerminalCommandLine) -> String {
        let shownApplicationName = ElfEffectPayloadText.visibleOnOneLine(payload.applicationName)
        let shownLine = payload.commandLineText.isEmpty
            ? String(localized: "(an empty line)", comment: "Terminal approval card: shown in place of an empty command line.")
            : ElfEffectPayloadText.visibleOnOneLine(payload.commandLineText)
        if let workingFolderPath = payload.workingFolderPath {
            let shownWorkingFolderPath = ElfEffectPayloadText.visibleOnOneLine(workingFolderPath)
            return String(
                localized: "In \(shownApplicationName), in the folder \(shownWorkingFolderPath), Return would run this line:\n\(shownLine)",
                comment: "Terminal approval card: the app, its folder, then the line Return would run."
            )
        }
        return String(
            localized: "In \(shownApplicationName), Return would run this line:\n\(shownLine)",
            comment: "Terminal approval card: the app, then the line Return would run."
        )
    }

    /// Never offered: the screen agent read the screen to get here, and Always allow applies only where nothing
    /// outside steered the turn, so it could never apply to a terminal line.
    static func alwaysAllowOffer(for payload: TerminalCommandLine) -> ElfEffectAlwaysAllowProposal<AlwaysAllowPattern>? {
        nil
    }

    /// No stored pattern lets a line run without its card.
    static func pattern(_ pattern: AlwaysAllowPattern, covers payload: TerminalCommandLine) -> Bool {
        false
    }
}

/// Reads the line a Return would run, at the moment it's asked.
@MainActor
protocol TerminalCommandLineReading: AnyObject {
    func readLineReturnWouldRun() async -> TerminalLineReading
}

/// The unit-test host's reader: never a terminal, so tests read nothing real.
@MainActor
final class NoTerminalCommandLineReader: TerminalCommandLineReading {
    func readLineReturnWouldRun() async -> TerminalLineReading { .notATerminal }
}

/// Reads the focused element of the app the keys go to through
/// Accessibility, off the main thread.
@MainActor
final class LiveTerminalCommandLineReader: TerminalCommandLineReading {
    /// Terminals answer slowly when their scrollback is long.
    nonisolated private static let messagingTimeoutInSeconds: Float = 0.5

    func readLineReturnWouldRun() async -> TerminalLineReading {
        let frontmostApplication = NSWorkspace.shared.frontmostApplication
        let frontmostBundleIdentifier = frontmostApplication?.bundleIdentifier
        let frontmostName = frontmostApplication?.localizedName
        return await Task.detached(priority: .userInitiated) {
            Self.readSynchronously(frontmostBundleIdentifier: frontmostBundleIdentifier, frontmostName: frontmostName)
        }.value
    }

    nonisolated private static func readSynchronously(frontmostBundleIdentifier: String?, frontmostName: String?) -> TerminalLineReading {
        guard AXIsProcessTrusted() else {
            // Without Accessibility nothing can be read: a terminal in front is the user's step.
            return TerminalCommandRules.reading(applicationBundleIdentifier: frontmostBundleIdentifier, applicationName: frontmostName, focusedElement: nil)
        }
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, messagingTimeoutInSeconds)
        var focusedElementValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWideElement, kAXFocusedUIElementAttribute as CFString, &focusedElementValue) == .success,
              let focusedElementValue,
              CFGetTypeID(focusedElementValue) == AXUIElementGetTypeID() else {
            return TerminalCommandRules.reading(applicationBundleIdentifier: frontmostBundleIdentifier, applicationName: frontmostName, focusedElement: nil)
        }
        let focusedElement = focusedElementValue as! AXUIElement
        AXUIElementSetMessagingTimeout(focusedElement, messagingTimeoutInSeconds)
        // The keys go to the focused element's app, whichever is in front.
        var owningProcessIdentifier: pid_t = 0
        var applicationBundleIdentifier = frontmostBundleIdentifier
        var applicationName = frontmostName
        if AXUIElementGetPid(focusedElement, &owningProcessIdentifier) == .success,
           let owningApplication = NSRunningApplication(processIdentifier: owningProcessIdentifier) {
            applicationBundleIdentifier = owningApplication.bundleIdentifier
            applicationName = owningApplication.localizedName
        }
        func stringAttribute(_ element: AXUIElement, _ attributeName: String) -> String? {
            var attributeValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else { return nil }
            return attributeValue as? String
        }
        let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXRoleDescriptionAttribute]
            .compactMap { stringAttribute(focusedElement, $0 as String) }
        var caretLocationInUTF16: Int?
        var selectedRangeValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(focusedElement, kAXSelectedTextRangeAttribute as CFString, &selectedRangeValue) == .success,
           let selectedRangeValue, CFGetTypeID(selectedRangeValue) == AXValueGetTypeID() {
            var selectedRange = CFRange()
            if AXValueGetValue(selectedRangeValue as! AXValue, .cfRange, &selectedRange) {
                caretLocationInUTF16 = selectedRange.location
            }
        }
        var windowFolderPath: String?
        var windowTitle: String?
        var windowValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(focusedElement, kAXWindowAttribute as CFString, &windowValue) == .success,
           let windowValue, CFGetTypeID(windowValue) == AXUIElementGetTypeID() {
            let terminalWindow = windowValue as! AXUIElement
            windowTitle = stringAttribute(terminalWindow, kAXTitleAttribute as String)
            if let documentAddress = stringAttribute(terminalWindow, kAXDocumentAttribute as String),
               let documentURL = URL(string: documentAddress), documentURL.isFileURL {
                windowFolderPath = documentURL.path
            }
        }
        let terminalFocusedElement = TerminalFocusedElement(
            role: stringAttribute(focusedElement, kAXRoleAttribute as String),
            labels: labels,
            value: stringAttribute(focusedElement, kAXValueAttribute as String),
            caretLocationInUTF16: caretLocationInUTF16,
            windowFolderPath: windowFolderPath,
            windowTitle: windowTitle
        )
        return TerminalCommandRules.reading(
            applicationBundleIdentifier: applicationBundleIdentifier,
            applicationName: applicationName,
            focusedElement: terminalFocusedElement
        )
    }
}

/// A screen step's effect that asks on the approval card in every mode (A2).
nonisolated enum ScreenStepEffect: Equatable, Sendable {
    /// The line a Return would run in a terminal.
    case terminalCommand(TerminalCommandLine)
    /// A Save dialog's save into a protected place.
    case protectedSave(ProtectedSave)
}

extension ScreenStepEffect {
    /// The card's request, in the name of the Elf whose run it is. Neither
    /// kind offers Always allow: a screen step has always seen the screen.
    @MainActor
    func approvalRequest(context: ElfToolContext) throws -> ElfEffectApprovalRequest {
        switch self {
        case let .terminalCommand(terminalCommandLine):
            return try ElfEffectApprovalRequest.make(TerminalCommandEffect.self, payload: terminalCommandLine, offersAlwaysAllow: false, context: context)
        case let .protectedSave(protectedSave):
            return try ElfEffectApprovalRequest.make(ProtectedSaveEffect.self, payload: protectedSave, offersAlwaysAllow: false, context: context)
        }
    }
}
