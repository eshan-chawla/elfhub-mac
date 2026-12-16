//
//  FocusedFieldLiveTyper.swift
//  elfhub
//
//  Type as I speak for one Dictate take: each time the speech service
//  commits more words, the field is read again and `DictationTypingLedger`
//  decides whether to add the new words, hold them back (typed keys wait
//  while a modifier key is held) or stop for the take. At key-up it adds
//  the rest — or, with cleanup, swaps the typed words for the cleaned text
//  in one Accessibility step while they're untouched. All decisions are the
//  ledger's; this class only reads the field and puts text in.
//
//  Commits that arrive while words are still going in wait: only the
//  latest committed text matters (it holds everything so far).
//

import AppKit
import Carbon
import Foundation

/// How a take typed as it was said ended up.
enum LiveTypingOutcome: Equatable {
    /// Nothing went in while speaking: the take is typed the usual way.
    case nothingTypedWhileSpeaking
    /// Every word is in the field (`textInField` is what the take put there).
    case finished(textInField: String)
    /// Some words went in, then typing stopped; the rest waits for Copy.
    case stoppedPartway(typedText: String, reason: LiveTypingStopReason)
}

@MainActor
final class FocusedFieldLiveTyper {
    private let targetCaptureTask: Task<DictationTarget?, Never>?
    private let lastTextInsertedIntoSameField: (DictationTarget) -> String?
    /// False once the take is thrown away (Esc): typing stops between characters.
    private let shouldContinue: () -> Bool

    private var ledger: DictationTypingLedger
    private var target: DictationTarget?
    /// The element the first words went into; later reads must find it focused.
    private var typedElementReference: AccessibilityElementReference?
    private var latestCommittedText = ""
    private var typingTask: Task<Void, Never>?

    init(
        targetCaptureTask: Task<DictationTarget?, Never>?,
        lastTextInsertedIntoSameField: @escaping (DictationTarget) -> String?,
        shouldContinue: @escaping () -> Bool,
        initialLedger: DictationTypingLedger = DictationTypingLedger(),
        initialTarget: DictationTarget? = nil
    ) {
        self.ledger = initialLedger
        self.target = initialTarget
        self.targetCaptureTask = targetCaptureTask
        self.lastTextInsertedIntoSameField = lastTextInsertedIntoSameField
        self.shouldContinue = shouldContinue
    }

    var hasTypedAnything: Bool { ledger.hasTypedAnything }
    var typedText: String { ledger.typedText }
    /// The app and field the words went into (nil until typing began).
    var targetTypedInto: DictationTarget? { target }

    /// Lets words already going in finish.
    func waitForTypingInProgress() async {
        await typingTask?.value
    }

    /// More words were committed (`committedText` is all of them so far).
    func committedTextChanged(_ committedText: String) {
        latestCommittedText = committedText
        guard typingTask == nil else { return }
        typingTask = Task { @MainActor [weak self] in
            await self?.typeUntilCaughtUp()
            self?.typingTask = nil
        }
    }

    /// Waits for words still going in, then puts in the rest of the take.
    /// `cleanedText` is the whole take cleaned up, or nil.
    func finish(finalText: String, cleanedText: String?) async -> LiveTypingOutcome {
        await typingTask?.value
        guard ledger.hasTypedAnything, let target, let typedElementReference else {
            return .nothingTypedWhileSpeaking
        }
        guard let reading = await AccessibilityElementLocator.liveTypingFieldReading(
            comparedWith: typedElementReference,
            maximumCharactersBeforeCaret: FocusedFieldTextInserter.maximumCharactersBeforeCaret
        ) else {
            return .stoppedPartway(typedText: ledger.typedText, reason: .fieldChanged)
        }
        let circumstances = Self.circumstances(from: reading, target: target)
        var textInTypedSpan: String?
        if cleanedText != nil, circumstances.takesAccessibilityInsert, let typedSpanRange = ledger.typedSpanRange {
            textInTypedSpan = await AccessibilityElementLocator.text(inRange: typedSpanRange, of: typedElementReference)
        }

        switch ledger.keyUpPlan(
            finalText: finalText,
            cleanedText: cleanedText,
            circumstances: circumstances,
            textInTypedSpan: textInTypedSpan
        ) {
        case .nothingLeft:
            return .finished(textInField: ledger.typedText)

        case let .replaceTypedSpan(range, replacementText):
            if await AccessibilityElementLocator.replaceText(inRange: range, of: typedElementReference, with: replacementText) {
                return .finished(textInField: replacementText)
            }
            // The app didn't take the replacement: the raw rest goes in.
            switch ledger.keyUpPlan(finalText: finalText, cleanedText: nil, circumstances: circumstances, textInTypedSpan: nil) {
            case let .appendRemainder(remainderText, method):
                return await appendRemainderAtKeyUp(remainderText, method: method, target: target)
            case .nothingLeft, .replaceTypedSpan:
                return .finished(textInField: ledger.typedText)
            case let .cannotFinish(reason):
                return .stoppedPartway(typedText: ledger.typedText, reason: reason)
            }

        case let .appendRemainder(remainderText, method):
            return await appendRemainderAtKeyUp(remainderText, method: method, target: target)

        case let .cannotFinish(reason):
            return .stoppedPartway(typedText: ledger.typedText, reason: reason)
        }
    }

    // MARK: While speaking

    private func typeUntilCaughtUp() async {
        if target == nil {
            target = await targetCaptureTask?.value
        }
        guard let target, !target.isElfhubItself else {
            // elfhub's own window types the usual way, when let go.
            ledger.stop(.caretUnknown)
            return
        }

        while shouldContinue() {
            let committedText = latestCommittedText
            guard let reading = await AccessibilityElementLocator.liveTypingFieldReading(
                comparedWith: typedElementReference,
                maximumCharactersBeforeCaret: FocusedFieldTextInserter.maximumCharactersBeforeCaret
            ) else {
                ledger.stop(.caretUnknown)
                return
            }
            let step = ledger.nextStep(
                forCommittedText: committedText,
                circumstances: Self.circumstances(from: reading, target: target),
                lastTextInsertedIntoSameField: lastTextInsertedIntoSameField(target)
            )
            switch step {
            case .nothingNew:
                // A newer commit came while the field was being read.
                if latestCommittedText != committedText { continue }
                return
            case .holdBack:
                // Held-back words go in with the next commit, or at key-up.
                return
            case let .stop(reason):
                print("🎙️ Type as I speak: stopped (\(reason))")
                ledger.stop(reason)
                return
            case let .append(textToAdd, method):
                guard await put(textToAdd, method: method, target: target) else {
                    ledger.stop(.insertFailed)
                    return
                }
                if typedElementReference == nil {
                    typedElementReference = reading.elementReference
                }
                ledger.recordAppend(
                    textToAdd,
                    committedTextNowTyped: committedText.trimmingCharacters(in: .whitespacesAndNewlines),
                    caretLocationBeforeAppend: reading.caretLocation ?? 0
                )
            }
            if latestCommittedText == committedText { return }
        }
    }

    // MARK: At key-up

    private func appendRemainderAtKeyUp(_ remainderText: String, method: LiveTypingMethod, target: DictationTarget) async -> LiveTypingOutcome {
        if method == .typeCharacters {
            await Self.waitForModifierKeysToBeReleased()
        }
        guard await put(remainderText, method: method, target: target) else {
            return .stoppedPartway(typedText: ledger.typedText, reason: .insertFailed)
        }
        return .finished(textInField: ledger.typedText + remainderText)
    }

    // MARK: Reading and typing

    private func put(_ text: String, method: LiveTypingMethod, target: DictationTarget) async -> Bool {
        switch method {
        case .accessibilityInsert:
            return await AccessibilityElementActions.insertTextIntoFocusedElement(text)
        case .typeCharacters:
            let shouldContinue = self.shouldContinue
            return await ScreenActionSynthesizer.typeText(
                text,
                shouldContinue: {
                    shouldContinue()
                        && NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier
                }
            )
        }
    }

    private static func circumstances(from reading: LiveTypingFieldReading, target: DictationTarget) -> LiveTypingCircumstances {
        let role = reading.elementFacts.role ?? ""
        let isSecure = reading.elementFacts.isSecureTextField
        let frontmostApplication = NSWorkspace.shared.frontmostApplication
        // Nothing from a private website sets the first words' spacing.
        let mayReadFocusedField = DictationPrivacyGate.mayReadField(
            focusedElementFacts: reading.elementFacts,
            frontmostBundleIdentifier: frontmostApplication?.bundleIdentifier
        )
        return LiveTypingCircumstances(
            isTargetApplicationStillFrontmost: frontmostApplication?.processIdentifier == target.processIdentifier,
            isSameFocusedElement: reading.isSameElement,
            caretLocation: reading.caretLocation,
            selectionLength: reading.selectionLength,
            isSecureEventInputEnabled: IsSecureEventInputEnabled(),
            isFocusedElementSecure: isSecure,
            isScreenLockedOrAway: ComputerUseWakeGuards.forThisProcess().currentSessionUnavailability() != nil,
            // The field's owner counts too: a panel over another app has
            // the focus while that app stays in front.
            isTargetApplicationPrivacyBlocked: DictationPrivacyGate.isPrivacyBlockedApplication(
                focusedElementFacts: reading.elementFacts,
                frontmostBundleIdentifier: frontmostApplication?.bundleIdentifier
            ),
            takesAccessibilityInsert: DictationInsertionPlanner.accessibilityInsertionRoles.contains(role)
                && !reading.elementFacts.isInsideWebContent
                && !isSecure,
            takesText: DictationInsertionPlanner.typingRoles.contains(role) || reading.isSelectedTextRangeSettable,
            areModifierKeysHeld: areModifierKeysHeld(),
            textBeforeCaret: mayReadFocusedField ? reading.textBeforeCaret : nil
        )
    }

    private static let modifierKeyMask: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]

    private static func areModifierKeysHeld() -> Bool {
        !CGEventSource.flagsState(.combinedSessionState).intersection(modifierKeyMask).isEmpty
    }

    /// The Dictate key may still be coming up; typed letters with a modifier
    /// held could be shortcuts. Waits up to half a second.
    private static func waitForModifierKeysToBeReleased() async {
        for _ in 0..<25 {
            if !areModifierKeysHeld() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
