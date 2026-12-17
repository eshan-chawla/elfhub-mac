//
//  FocusedFieldLiveTyper.swift
//  elfhub
//
//  Type as I speak for one Dictate take: each time the speech service
//  commits more words, the field is read again and `DictationTypingLedger`
//  decides whether to add the new words, hold them back (typed keys wait
//  while a modifier key is held) or stop for the take. At key-up it adds
//  the rest — or, with cleanup, swaps the typed words for the cleaned text
//  in one Accessibility step while they're untouched; if the swap fails,
//  the field is read again and the rest goes in once, only while the words
//  are still exactly as typed (never when the selection the failed swap
//  left couldn't be read). All decisions are the ledger's; this class only
//  reads the field and puts text in. Its key-up reads and writes, and every
//  addition's putting in, go through `LiveTypingFieldAccess`; the reads
//  while speaking call `AccessibilityElementLocator.liveTypingFieldReading`
//  directly.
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

/// The reads and writes a take makes on its field at key-up, and the
/// putting in of every addition: Accessibility and typed keys in the app
/// (`live`), a fake field in tests, so tests of `finish` never call live
/// Accessibility; the read before each addition while speaking goes through
/// it too (`readWhileSpeaking`).
struct LiveTypingFieldAccess {
    /// What one read of the field before an addition while speaking found.
    struct ReadWhileSpeaking {
        var circumstances: LiveTypingCircumstances
        var elementReference: AccessibilityElementReference
        /// Where the caret is now (UTF-16); nil when the app doesn't say.
        var caretLocation: Int?
    }

    /// The typed-into field, read again and judged for the take; nil when
    /// it can't be read.
    var readCircumstances: (_ typedElementReference: AccessibilityElementReference, _ target: DictationTarget) async
        -> LiveTypingCircumstances?
    /// The field's text in `range` (UTF-16).
    var readText: (_ range: NSRange, _ typedElementReference: AccessibilityElementReference) async -> String?
    /// Swaps the text in `range` for `replacementText` in one Accessibility
    /// step (`AccessibilityElementLocator.replaceText`).
    var replaceText: (_ range: NSRange, _ typedElementReference: AccessibilityElementReference, _ replacementText: String) async
        -> TextSpanReplacementResult
    /// Puts `text` in at the caret and says how many of its characters went in
    /// (all or none for an Accessibility insert; typed keys stop between
    /// characters when `shouldContinue` says so).
    var putText: (_ text: String, _ method: LiveTypingMethod, _ target: DictationTarget, _ shouldContinue: @escaping () -> Bool) async
        -> Int
    /// Whether a modifier key (fn, ctrl, option, shift, command) is down now.
    var areModifierKeysHeld: () -> Bool
    /// Waits up to half a second for the Dictate key's modifiers to come up.
    var waitForModifierKeysToBeReleased: () async -> Void
    /// The focused field read before an addition while speaking, compared
    /// with the element typed into so far (nil before the first addition).
    var readWhileSpeaking: (_ typedElementReference: AccessibilityElementReference?, _ target: DictationTarget) async
        -> ReadWhileSpeaking?

    static var live: LiveTypingFieldAccess {
        LiveTypingFieldAccess(
            readCircumstances: { typedElementReference, target in
                guard let reading = await AccessibilityElementLocator.liveTypingFieldReading(
                    comparedWith: typedElementReference,
                    maximumCharactersBeforeCaret: FocusedFieldTextInserter.maximumCharactersBeforeCaret
                ) else { return nil }
                return FocusedFieldLiveTyper.circumstances(from: reading, target: target)
            },
            readText: { range, typedElementReference in
                await AccessibilityElementLocator.text(inRange: range, of: typedElementReference)
            },
            replaceText: { range, typedElementReference, replacementText in
                await AccessibilityElementLocator.replaceText(inRange: range, of: typedElementReference, with: replacementText)
            },
            putText: { text, method, target, shouldContinue in
                switch method {
                case .accessibilityInsert:
                    return await AccessibilityElementActions.insertTextIntoFocusedElement(text) ? text.count : 0
                case .typeCharacters:
                    // typeText asks before each character, so every yes is a character typed.
                    var charactersTyped = 0
                    await ScreenActionSynthesizer.typeText(
                        text,
                        shouldContinue: {
                            let mayTypeNextCharacter = shouldContinue()
                                && NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier
                            if mayTypeNextCharacter { charactersTyped += 1 }
                            return mayTypeNextCharacter
                        }
                    )
                    return charactersTyped
                }
            },
            areModifierKeysHeld: { FocusedFieldLiveTyper.areModifierKeysHeld() },
            waitForModifierKeysToBeReleased: { await FocusedFieldLiveTyper.waitForModifierKeysToBeReleased() },
            readWhileSpeaking: { typedElementReference, target in
                guard let reading = await AccessibilityElementLocator.liveTypingFieldReading(
                    comparedWith: typedElementReference,
                    maximumCharactersBeforeCaret: FocusedFieldTextInserter.maximumCharactersBeforeCaret
                ) else { return nil }
                return ReadWhileSpeaking(
                    circumstances: FocusedFieldLiveTyper.circumstances(from: reading, target: target),
                    elementReference: reading.elementReference,
                    caretLocation: reading.caretLocation
                )
            }
        )
    }
}

@MainActor
final class FocusedFieldLiveTyper {
    private let targetCaptureTask: Task<DictationTarget?, Never>?
    private let lastTextInsertedIntoSameField: (DictationTarget) -> String?
    /// False once the take is thrown away (Esc): typing stops between characters.
    private let shouldContinue: () -> Bool
    private let fieldAccess: LiveTypingFieldAccess

    private var ledger: DictationTypingLedger
    private var target: DictationTarget?
    /// The element the first words went into; later reads must find it focused.
    private var typedElementReference: AccessibilityElementReference?
    private var latestCommittedText = ""
    private var typingTask: Task<Void, Never>?
    private var didAModifierStopTheLastPut = false

    init(
        targetCaptureTask: Task<DictationTarget?, Never>?,
        lastTextInsertedIntoSameField: @escaping (DictationTarget) -> String?,
        shouldContinue: @escaping () -> Bool,
        initialLedger: DictationTypingLedger = DictationTypingLedger(),
        initialTarget: DictationTarget? = nil,
        initialTypedElementReference: AccessibilityElementReference? = nil,
        // Nil: the live field access (tests pass a fake field's).
        fieldAccess: LiveTypingFieldAccess? = nil
    ) {
        self.ledger = initialLedger
        self.target = initialTarget
        self.typedElementReference = initialTypedElementReference
        self.targetCaptureTask = targetCaptureTask
        self.lastTextInsertedIntoSameField = lastTextInsertedIntoSameField
        self.shouldContinue = shouldContinue
        self.fieldAccess = fieldAccess ?? .live
    }

    var hasTypedAnything: Bool { ledger.hasTypedAnything }
    var typedText: String { ledger.typedText }
    /// The app and field the words went into (nil until typing began).
    var targetTypedInto: DictationTarget? { target }
    /// The element the words went into (nil until typing began).
    var elementTypedInto: AccessibilityElementReference? { typedElementReference }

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
        guard let circumstances = await fieldAccess.readCircumstances(typedElementReference, target) else {
            return .stoppedPartway(typedText: ledger.typedText, reason: .fieldChanged)
        }
        var textInTypedSpan: String?
        if cleanedText != nil, circumstances.takesAccessibilityInsert, let typedSpanRange = ledger.typedSpanRange {
            textInTypedSpan = await fieldAccess.readText(typedSpanRange, typedElementReference)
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
            switch await fieldAccess.replaceText(range, typedElementReference, replacementText) {
            case .replaced:
                return .finished(textInField: replacementText)
            case .unknown:
                // The caret was put back blind: the field can't be judged.
                return .stoppedPartway(typedText: ledger.typedText, reason: .fieldChanged)
            case .notReplaced:
                break
            }
            // The app didn't take the replacement, or took it unseen. The
            // field is read again, and the raw rest goes in — once — only
            // while the typed words are exactly as typed.
            guard let circumstancesAfterFailedReplacement = await fieldAccess.readCircumstances(typedElementReference, target) else {
                return .stoppedPartway(typedText: ledger.typedText, reason: .fieldChanged)
            }
            let textInTypedSpanAfterFailedReplacement = await fieldAccess.readText(range, typedElementReference)
            switch ledger.keyUpPlanAfterFailedReplacement(
                finalText: finalText,
                circumstances: circumstancesAfterFailedReplacement,
                textInTypedSpan: textInTypedSpanAfterFailedReplacement
            ) {
            case let .appendRemainder(remainderText, method):
                return await appendRemainderAtKeyUp(
                    remainderText,
                    method: method,
                    target: target,
                    typedElementReference: typedElementReference,
                    finalText: finalText
                )
            case .nothingLeft, .replaceTypedSpan:
                return .finished(textInField: ledger.typedText)
            case let .cannotFinish(reason):
                return .stoppedPartway(typedText: ledger.typedText, reason: reason)
            }

        case let .appendRemainder(remainderText, method):
            return await appendRemainderAtKeyUp(
                remainderText,
                method: method,
                target: target,
                typedElementReference: typedElementReference,
                finalText: finalText
            )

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
            guard let reading = await fieldAccess.readWhileSpeaking(typedElementReference, target) else {
                ledger.stop(.caretUnknown)
                return
            }
            let step = ledger.nextStep(
                forCommittedText: committedText,
                circumstances: reading.circumstances,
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
                let charactersTyped = await put(textToAdd, method: method, target: target)
                if charactersTyped > 0, typedElementReference == nil {
                    typedElementReference = reading.elementReference
                }
                let committedTextNowTyped = committedText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard charactersTyped == textToAdd.count else {
                    // Whatever stopped it, exactly what went in is recorded, so the
                    // rest is never typed over it.
                    ledger.recordPartialAppend(
                        String(textToAdd.prefix(charactersTyped)),
                        addedText: textToAdd,
                        committedTextNowTyped: committedTextNowTyped,
                        caretLocationBeforeAppend: reading.caretLocation ?? 0
                    )
                    // A modifier going down (the Dictate stop tap) pauses: the rest
                    // goes in at key-up, after its own wait and checks.
                    if !didAModifierStopTheLastPut {
                        ledger.stop(await reasonAnAdditionStopped(afterTyping: charactersTyped, target: target))
                    }
                    return
                }
                ledger.recordAppend(
                    textToAdd,
                    committedTextNowTyped: committedTextNowTyped,
                    caretLocationBeforeAppend: reading.caretLocation ?? 0
                )
            }
            if latestCommittedText == committedText { return }
        }
    }

    // MARK: At key-up

    private func appendRemainderAtKeyUp(
        _ remainderText: String,
        method: LiveTypingMethod,
        target: DictationTarget,
        typedElementReference: AccessibilityElementReference,
        finalText: String
    ) async -> LiveTypingOutcome {
        if method == .typeCharacters {
            await fieldAccess.waitForModifierKeysToBeReleased()
        }
        // The plan was made on a read from before the wait (and before any
        // failed swap): the hard lines are judged again right before the
        // keys go, on a fresh read, and a field that can't be read gets nothing.
        // The field must also still be the one typed into, with the caret
        // right after the typed words.
        guard let circumstancesRightBeforeTyping = await fieldAccess.readCircumstances(typedElementReference, target) else {
            return .stoppedPartway(typedText: ledger.typedText, reason: .fieldChanged)
        }
        if let hardLineReason = DictationTypingLedger.hardLineReason(in: circumstancesRightBeforeTyping) {
            return .stoppedPartway(typedText: ledger.typedText, reason: hardLineReason)
        }
        if let fieldChangeReason = ledger.fieldChangeReason(in: circumstancesRightBeforeTyping) {
            return .stoppedPartway(typedText: ledger.typedText, reason: fieldChangeReason)
        }
        // The wait gives up after half a second: a modifier still down then
        // would turn the typed letters into shortcuts, so no keys go.
        if method == .typeCharacters && circumstancesRightBeforeTyping.areModifierKeysHeld {
            return .stoppedPartway(typedText: ledger.typedText, reason: .modifierKeysHeld)
        }
        let charactersTyped = await put(remainderText, method: method, target: target)
        guard charactersTyped == remainderText.count else {
            ledger.recordPartialAppend(
                String(remainderText.prefix(charactersTyped)),
                addedText: remainderText,
                committedTextNowTyped: finalText.trimmingCharacters(in: .whitespacesAndNewlines),
                caretLocationBeforeAppend: ledger.expectedCaretLocation ?? 0
            )
            let reason = didAModifierStopTheLastPut
                ? LiveTypingStopReason.modifierKeysHeld
                : await reasonAnAdditionStopped(afterTyping: charactersTyped, target: target)
            return .stoppedPartway(typedText: ledger.typedText, reason: reason)
        }
        return .finished(textInField: ledger.typedText + remainderText)
    }

    // MARK: Reading and typing

    private func put(_ text: String, method: LiveTypingMethod, target: DictationTarget) async -> Int {
        didAModifierStopTheLastPut = false
        // A modifier pressed after the first letters would turn the rest into
        // shortcuts (⌘W, ⌘Q), so typing stops between characters.
        let shouldContinueWhileNoModifierIsHeld: () -> Bool = { [fieldAccess, shouldContinue] in
            guard shouldContinue() else { return false }
            if fieldAccess.areModifierKeysHeld() {
                self.didAModifierStopTheLastPut = true
                return false
            }
            return true
        }
        return await fieldAccess.putText(text, method, target, shouldContinueWhileNoModifierIsHeld)
    }

    /// Why an addition that wasn't a modifier going down stopped: the field is
    /// read again, so the pill names the real reason (the front app changed,
    /// Secure Event Input, the field changed); nothing typed means the put itself failed.
    private func reasonAnAdditionStopped(afterTyping charactersTyped: Int, target: DictationTarget) async -> LiveTypingStopReason {
        guard charactersTyped > 0, let typedElementReference,
              let circumstances = await fieldAccess.readCircumstances(typedElementReference, target) else {
            return .insertFailed
        }
        return DictationTypingLedger.hardLineReason(in: circumstances)
            ?? ledger.fieldChangeReason(in: circumstances)
            ?? .insertFailed
    }

    fileprivate static func circumstances(from reading: LiveTypingFieldReading, target: DictationTarget) -> LiveTypingCircumstances {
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

    static func areModifierKeysHeld() -> Bool {
        !CGEventSource.flagsState(.combinedSessionState).intersection(modifierKeyMask).isEmpty
    }

    /// The Dictate key may still be coming up; typed letters with a modifier
    /// held could be shortcuts. Waits up to half a second.
    fileprivate static func waitForModifierKeysToBeReleased() async {
        for _ in 0..<25 {
            if !areModifierKeysHeld() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
