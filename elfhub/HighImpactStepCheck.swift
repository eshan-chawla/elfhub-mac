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
import ImageIO
import UniformTypeIdentifiers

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
        case let (.fillBrowserField(heldNumber, _, heldText), .fillBrowserField(reissuedNumber, _, reissuedText)):
            return heldNumber == reissuedNumber && heldText == reissuedText
        case let (.scrollBrowserElementIntoView(heldNumber, _), .scrollBrowserElementIntoView(reissuedNumber, _)):
            return heldNumber == reissuedNumber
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

    /// What comes with the held step's result.
    enum HeldScreenAttachment: Equatable {
        /// The fresh screenshot, with the step's target marked.
        case targetMarked
        /// The fresh screenshot (a key or typing has no target to mark).
        case screenOnly
        /// No screenshot could be taken.
        case nothing
    }

    /// The held step's tool result (the plan's wording); it never claims a
    /// mark or a screenshot that isn't there.
    static func heldResultText(effect: ConsentSensitiveEffect?, attachment: HeldScreenAttachment = .nothing) -> String {
        let effectWords = effect.map { "\($0.spokenVerb) something" } ?? "be hard to undo"
        let attachmentWords: String
        switch attachment {
        case .targetMarked: attachmentWords = " the screen with the target marked is attached."
        case .screenOnly: attachmentWords = " the screen now is attached."
        case .nothing: attachmentWords = ""
        }
        return "held for a check before it runs: it would \(effectWords).\(attachmentWords) if it's right, send the same action again; if not, do something else."
    }

    /// Half the side of the box drawn around a held step's target.
    static let targetMarkHalfSizeInPixels: CGFloat = 24

    /// The screenshot the agent is sent (already privacy-filtered and
    /// masked) with an outlined box around the target, in screenshot pixels
    /// from the top left: a white halo, then a dark line, so it shows on
    /// any background. Nil when the target is off the picture or the image
    /// can't be drawn.
    static func markedScreenshot(jpegData: Data, targetPixel: CGPoint) -> Data? {
        guard let imageSource = CGImageSourceCreateWithData(jpegData as CFData, nil),
              let screenshotImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmapContext = CGContext(
                data: nil,
                width: screenshotImage.width,
                height: screenshotImage.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }
        let imageBounds = CGRect(x: 0, y: 0, width: screenshotImage.width, height: screenshotImage.height)
        guard targetPixel.x >= 0, targetPixel.y >= 0, targetPixel.x < imageBounds.width, targetPixel.y < imageBounds.height else { return nil }
        bitmapContext.draw(screenshotImage, in: imageBounds)
        // Screenshot pixels are top-left based; the bitmap context is bottom-left.
        let markRect = CGRect(
            x: targetPixel.x - targetMarkHalfSizeInPixels,
            y: imageBounds.height - targetPixel.y - targetMarkHalfSizeInPixels,
            width: targetMarkHalfSizeInPixels * 2,
            height: targetMarkHalfSizeInPixels * 2
        )
        bitmapContext.setStrokeColor(CGColor(gray: 1, alpha: 1))
        bitmapContext.setLineWidth(7)
        bitmapContext.stroke(markRect)
        bitmapContext.setStrokeColor(CGColor(gray: 0, alpha: 1))
        bitmapContext.setLineWidth(3)
        bitmapContext.stroke(markRect)
        guard let markedImage = bitmapContext.makeImage() else { return nil }
        let markedJPEGData = NSMutableData()
        guard let imageDestination = CGImageDestinationCreateWithData(markedJPEGData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(imageDestination, markedImage, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(imageDestination) else { return nil }
        return markedJPEGData as Data
    }

    /// Where the held step's target is on a later screenshot: the same
    /// pixel when it's of the same display at the same size, else through
    /// global coordinates; nil when it's off that screenshot.
    static func targetPixel(_ targetPixel: CGPoint, on heldCapture: CompanionScreenCapture, movedTo laterCapture: CompanionScreenCapture) -> CGPoint? {
        let laterPixel: CGPoint
        if heldCapture.displayID == laterCapture.displayID,
           heldCapture.screenshotWidthInPixels == laterCapture.screenshotWidthInPixels,
           heldCapture.screenshotHeightInPixels == laterCapture.screenshotHeightInPixels {
            laterPixel = targetPixel
        } else {
            laterPixel = laterCapture.screenshotPixel(fromAppKitGlobalPoint: heldCapture.appKitGlobalPoint(fromScreenshotPixel: targetPixel))
        }
        guard laterPixel.x >= 0, laterPixel.y >= 0,
              laterPixel.x < CGFloat(laterCapture.screenshotWidthInPixels),
              laterPixel.y < CGFloat(laterCapture.screenshotHeightInPixels) else { return nil }
        return laterPixel
    }

    static let askTheUserNote = "this step was checked enough times this task, so the user is asked on the card."
    static let markedResultText = "noted: your next acting step is held once for a check before it runs."
}
