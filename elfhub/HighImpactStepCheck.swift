//
//  HighImpactStepCheck.swift
//  elfhub
//
//  One more look before a step that sends, deletes, pays, submits or
//  quits. A high-impact step the user didn't approve on a card (they said
//  "send it", or "allow everything" is on) is held once: nothing fires,
//  and the screen agent is told what it would do and sent a fresh
//  screenshot, so it checks the target. Sending the same step again fires
//  it without a second hold; something else is just the next step. The
//  agent can also flag a step the rules miss (mark_high_impact). After
//  three holds in a sub-task, the next such step asks the user on the card
//  instead. A hold only appends to the conversation; nothing is edited.
//

import CoreGraphics
import Foundation

enum HoldDecision: Equatable {
    case fire
    case hold
    case askTheUser
}

/// What a held step resolved to when it was held: its effect and the
/// target it would have hit. Sent again, it fires only while it still
/// resolves to these.
struct HighImpactHeldStep: Equatable {
    var consequentialEffect: ConsentSensitiveEffect?
    var targetTitle: String?
    var targetRole: String?
}

/// What the session tells the gate about the step it is sending.
struct ComputerUseHighImpactContext: Equatable {
    /// The agent called mark_high_impact before this step.
    var agentFlaggedHighImpact = false
    /// Holds already used in this sub-task.
    var holdsSoFarThisSubtask = 0
    /// The step the last hold held, when this one is the same step sent
    /// again (same kind, id or point, and text): it fires if it still
    /// resolves to the same effect and target, else it's held again.
    var heldStepBeingReissued: HighImpactHeldStep? = nil

    var isReissueOfHeldStep: Bool { heldStepBeingReissued != nil }
}

enum HighImpactStepCheck {
    static let maximumHoldsPerSubtask = 3
    /// Same target, as a click: within this many screenshot pixels.
    static let sameTargetDistanceInPixels: CGFloat = 12

    static func shouldHold(
        consequentialEffect: ConsentSensitiveEffect?,
        agentFlaggedHighImpact: Bool,
        userApprovedThisStepOnACard: Bool,
        holdsSoFarThisSubtask: Int
    ) -> HoldDecision {
        if userApprovedThisStepOnACard { return .fire }
        guard consequentialEffect != nil || agentFlaggedHighImpact else { return .fire }
        return holdsSoFarThisSubtask >= maximumHoldsPerSubtask ? .askTheUser : .hold
    }

    /// The held step sent again: same kind and control id, or a target
    /// within 12 screenshot pixels, and the same text or keys.
    static func isSameStep(_ heldAction: CompanionScreenAction, _ reissuedAction: CompanionScreenAction) -> Bool {
        switch (heldAction, reissuedAction) {
        case let (.pressElement(heldIdentifier, _), .pressElement(reissuedIdentifier, _)):
            return heldIdentifier == reissuedIdentifier
        case let (.setElementText(heldIdentifier, heldText), .setElementText(reissuedIdentifier, reissuedText)):
            return heldIdentifier == reissuedIdentifier && heldText == reissuedText
        case let (.key(heldCombo), .key(reissuedCombo)):
            return ConsentPolicy.canonicalKeyCombo(heldCombo) == ConsentPolicy.canonicalKeyCombo(reissuedCombo)
        case let (.type(heldText), .type(reissuedText)):
            return heldText == reissuedText
        case let (.chooseMenuItem(heldPath), .chooseMenuItem(reissuedPath)):
            return heldPath.map(ComputerUseClipboardRules.normalizedMenuTitle) == reissuedPath.map(ComputerUseClipboardRules.normalizedMenuTitle)
        case let (.withModifierKeys(heldKeys, heldInner), .withModifierKeys(reissuedKeys, reissuedInner)):
            return Set(heldKeys) == Set(reissuedKeys) && isSameStep(heldInner, reissuedInner)
        default:
            guard ComputerUseRunTraceStep.kind(of: heldAction) == ComputerUseRunTraceStep.kind(of: reissuedAction),
                  let heldPixel = ComputerUseRunTraceStep.targetScreenshotPixel(of: heldAction),
                  let reissuedPixel = ComputerUseRunTraceStep.targetScreenshotPixel(of: reissuedAction) else { return false }
            return hypot(heldPixel.x - reissuedPixel.x, heldPixel.y - reissuedPixel.y) <= sameTargetDistanceInPixels
        }
    }

    /// The reissued step, resolved now, still has the held step's effect and
    /// lands on the same target (title, case and spaces aside, and role) —
    /// a list that re-sorted under the same id or point doesn't.
    static func reissueStillMatches(
        _ heldStep: HighImpactHeldStep,
        consequentialEffect: ConsentSensitiveEffect?,
        targetTitle: String?,
        targetRole: String?
    ) -> Bool {
        heldStep.consequentialEffect == consequentialEffect
            && comparableTitle(heldStep.targetTitle) == comparableTitle(targetTitle)
            && heldStep.targetRole == targetRole
    }

    private static func comparableTitle(_ title: String?) -> String {
        (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The held step's tool result.
    static func heldResultText(effect: ConsentSensitiveEffect?) -> String {
        let effectWords = effect.map { "\($0.spokenVerb) something" } ?? "be hard to undo"
        return "held for a check before it runs: it would \(effectWords). a fresh screenshot is attached: look at the target. if it's right, send the same action again; if not, do something else."
    }

    static let askTheUserNote = "this step was checked enough times this task, so the user is asked on the card."
    static let markedResultText = "noted: your next acting step is held once for a check before it runs."
}
