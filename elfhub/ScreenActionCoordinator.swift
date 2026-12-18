//
//  ScreenActionCoordinator.swift
//  elfhub
//
//  Owns everything about elfhub actually acting on screen, so CompanionManager
//  stays a thin router. Holds the action-mode preferences, resolves each
//  action against the real UI, runs the consent gate, and drives the real
//  event posting via ScreenActionSynthesizer.
//
//  Consent model:
//   - Context is not consent: this coordinator is only ever handed actions when
//     action mode is on (CompanionManager only includes the action instructions
//     in the prompt then), and ConsentPolicy scopes each action to the user's
//     own words.
//   - Risk is judged from the REAL target (Accessibility title, password
//     fields, default buttons, the web page) and the frontmost app — never
//     from the label the model wrote, which on-screen text could manipulate.
//   - Approval is bound to what was shown: every action is re-checked against
//     the screen right before it fires. If the first target is no longer the
//     element the user approved, nothing fires; if an action turns out riskier
//     than when it was approved (an earlier click moved focus into Terminal),
//     the chain pauses and asks again.
//   - Show, then do: every targeted action is previewed with the pointer at
//     the exact spot before it fires.
//   - The user can always stop it: Esc (consumed) or simply touching the
//     mouse/keyboard halts the chain before the next event.
//   - Only the newest turn may act: starting a turn (voice or typed) stops
//     the previous chain and drops its pending card, and a turn that finishes
//     after a newer one started can't arm actions.
//   - Denial is a message, not an error: cancelling speaks what elfhub would
//     have done and never silently retries.
//   - Every decision and outcome is written to the local action log
//     (ComputerUseAuditLog), which never leaves the Mac.
//
//  Side effects it can't own (overlay events, speaking) are injected as
//  closures by CompanionManager, keeping this type free of overlay/TTS details.
//

import AppKit
import Carbon.HIToolbox
import Combine
import Foundation

enum ScreenActionExecutionMode: String, CaseIterable {
    /// Every turn shows a consent card before anything fires. Default.
    case confirmEachAction
    /// Standing per-session grant; fires without a card except for actions
    /// ConsentPolicy says need an explicit yes.
    case autoFire
    /// "Dangerously allow everything": nothing asks first — not the first
    /// step, not another app, not a send or delete — on the understanding
    /// that the user is watching and stops it with Esc (or by touching the
    /// mouse or keyboard). Still never done for the user: passwords and
    /// secure entry, privacy-blocked apps and private websites (their own
    /// step, ConsentPolicy.usersStep), and a background task's first step
    /// on the screen (it starts while the user may not be watching).
    /// Lasts until elfhub quits; it's never saved.
    case allowEverythingWithoutAsking = "dangerouslyAllowEverything"

    /// Whether a step needs the card. Pure, so the rules can be tested.
    /// - Parameters:
    ///   - requiresExplicitConfirmation: ConsentPolicy says this needs a yes
    ///     (a send, a delete, an app the user didn't name, …).
    ///   - isRunApproved: the user has already okayed this run.
    ///   - asksBeforeFirstStep: a background task's run.
    ///   - stepLeavesApprovedApplications: the step works in (or drops onto)
    ///     an app the user hasn't okayed in this run.
    func stepNeedsApproval(
        requiresExplicitConfirmation: Bool,
        isRunApproved: Bool,
        asksBeforeFirstStep: Bool,
        stepLeavesApprovedApplications: Bool
    ) -> Bool {
        let backgroundTaskFirstStep = !isRunApproved && asksBeforeFirstStep
        switch self {
        case .allowEverythingWithoutAsking:
            return backgroundTaskFirstStep
        case .autoFire:
            return requiresExplicitConfirmation || backgroundTaskFirstStep
        case .confirmEachAction:
            return requiresExplicitConfirmation || backgroundTaskFirstStep || !isRunApproved || stepLeavesApprovedApplications
        }
    }

    /// Whether a one-shot batch of actions (a model that acts with tags)
    /// fires without the card.
    func firesBatchWithoutAsking(includesActionNeedingExplicitConfirmation: Bool) -> Bool {
        switch self {
        case .allowEverythingWithoutAsking: return true
        case .autoFire: return !includesActionNeedingExplicitConfirmation
        case .confirmEachAction: return false
        }
    }

    /// The mode saved for the next launch: everything but "allow
    /// everything", which is chosen again each time on purpose.
    var isSavedAcrossLaunches: Bool { self != .allowEverythingWithoutAsking }
}

/// Who or what allowed a chain of actions to run, recorded with every action
/// in the local action log.
enum ScreenActionApprovalProvenance: String, Codable {
    case userClickedConfirm
    case userSaidYes
    case userTypedYes
    case autoFireMode
    /// Fired with nothing asked: "Dangerously allow everything" was on.
    case allowedEverythingWithoutAsking
    /// An approval card answered from the keyboard (ElfEffectApprovalGate).
    case userPressedKey
    /// An effect the user chose "Always allow" for on an earlier card, in a
    /// turn that read no outside content (ElfEffectApprovalPolicy).
    case alwaysAllowedByUser
}

/// Identifies one turn, so only the newest turn's actions may run.
typealias ScreenActionTurnToken = UUID

/// What happened to one action in a multi-step run.
enum ComputerUseActionOutcome: Equatable {
    case performed
    /// Not carried out, for a reason the model can work around (a key it
    /// couldn't press, the screen changed while waiting for the user).
    case notPerformed(reason: String)
    /// The user said no, or didn't answer in time: the run ends.
    case declinedByUser
    /// Esc, the user grabbing the mouse or keyboard, or a newer turn: the run ends.
    case stoppedByUser
    /// The same stop, but it came while the step was already being done (or
    /// right after): the click may have landed or the text be half typed.
    case stoppedWhileFiring
    /// The user's own step (a password, a private app), or acting isn't
    /// possible right now: the run ends and the reason is said.
    case handedToUser(reason: String)

    var endsTheRun: Bool {
        switch self {
        case .performed, .notPerformed: return false
        case .declinedByUser, .stoppedByUser, .stoppedWhileFiring, .handedToUser: return true
        }
    }
}

/// What a performed run step actually hit, told back to the model in place
/// of a bare "OK." so it knows whether the click landed where it meant.
/// Built from the step as it fired (never kept between steps), with typed
/// text only as its length and screen text cleaned and cut short.
nonisolated struct ComputerUseStepReceipt: Equatable, Sendable {
    /// "click “Export…”", "type 12 characters".
    var actionDescription: String
    /// "button", "text field"; nil when the role isn't one elfhub names.
    var targetRoleName: String? = nil
    var applicationName: String? = nil
    var applicationBundleIdentifier: String? = nil
    /// The web page the element sits in, when it's in a browser.
    var webPageHost: String? = nil
    /// The element as a kit command would find it again (KitRecording);
    /// never part of any line shown or logged.
    var kitTarget: KitRecordedTarget? = nil
    /// For a drag: what it dropped onto, and how far it moved (points).
    var kitDropTarget: KitRecordedTarget? = nil
    var kitDragOffset: CGSize? = nil

    /// "did: click “Export…” (button) in Numbers (example.com) ×3." —
    /// parts that aren't known are left out.
    func textForModel(repeatCount: Int) -> String {
        "did: " + recordLine(repeatCount: repeatCount) + "."
    }

    /// "click “Export…” (button) in Numbers (example.com) ×3": the step as
    /// the screen agent's audit record lists it.
    func recordLine(repeatCount: Int) -> String {
        var text = actionDescription
        if let targetRoleName {
            text += " (\(targetRoleName))"
        }
        if let applicationName {
            text += " in \(applicationName)"
        }
        if let webPageHost {
            text += " (\(webPageHost))"
        }
        if repeatCount > 1 {
            text += " ×\(repeatCount)"
        }
        return text
    }
}

/// How one run step went: its outcome, what it hit when it fired, and how
/// long the approval card waited for the user — reported for every
/// outcome, since time spent waiting on the user isn't the run's own time.
struct ComputerUseStepPerformance: Equatable {
    var outcome: ComputerUseActionOutcome
    var receipt: ComputerUseStepReceipt?
    var approvalWaitSeconds: TimeInterval
    var askedForApproval: Bool
    /// Set when the step was refused because the Mac slept, the screen
    /// locked or the user switched away (the outcome is then the user's step).
    var screenUnavailability: ComputerUseScreenUnavailability? = nil
    /// Where the step was aimed once resolved (snapped to the real control),
    /// in the screenshot's pixels — for the run trace's marker. Nil for
    /// steps without a point, or that never got that far.
    var resolvedTargetScreenshotPixel: CGPoint? = nil
}

/// What the user has allowed so far in one multi-step run: once they've
/// said go, ordinary steps in the same apps don't ask again; a step into
/// another app, or one ConsentPolicy says needs an explicit yes, still does.
@MainActor
final class ComputerUseRunApproval {
    /// A background task's run always shows the card before its first
    /// step, whatever the mode: it starts while the user may be doing
    /// something else.
    let asksBeforeFirstStep: Bool
    private(set) var approvalProvenance: ScreenActionApprovalProvenance?

    init(asksBeforeFirstStep: Bool = false) {
        self.asksBeforeFirstStep = asksBeforeFirstStep
    }
    private(set) var approvedApplicationBundleIdentifiers: Set<String> = []

    var isApproved: Bool { approvalProvenance != nil }

    func recordApproval(_ provenance: ScreenActionApprovalProvenance, applicationBundleIdentifier: String?) {
        if approvalProvenance == nil {
            approvalProvenance = provenance
        }
        if let applicationBundleIdentifier {
            approvedApplicationBundleIdentifiers.insert(applicationBundleIdentifier)
        }
    }

    func coversApplication(_ applicationBundleIdentifier: String?) -> Bool {
        guard let applicationBundleIdentifier else { return true }
        return approvedApplicationBundleIdentifiers.contains(applicationBundleIdentifier)
    }
}

/// One action with everything resolved before anything fires: where it lands,
/// what real element is there, and how much consent it needs.
struct ResolvedScreenAction {
    let action: CompanionScreenAction
    /// Where events are posted (Core Graphics global), snapped to the real
    /// control when Accessibility found one. Nil for type/key.
    let coreGraphicsTargetPoint: CGPoint?
    /// The same target in AppKit global coordinates, for the pointer preview.
    let appKitTargetPoint: CGPoint?
    let displayFrame: CGRect?
    /// The element the action lands on: under the target point for
    /// click/scroll, the focused element for type/key.
    let targetElementFacts: AccessibilityElementFacts?
    let frontmostApplicationBundleIdentifier: String?
    let consentDecision: ScreenActionConsentDecision
    /// The consequential effect (send, delete, …), if any — used to word the
    /// confirmation and to require the verb in a spoken yes.
    let consequentialEffect: ConsentSensitiveEffect?
    /// Where a drag lets go (Core Graphics global); nil for everything else.
    var coreGraphicsDragEndPoint: CGPoint? = nil
    /// What a drag would drop onto, when known.
    var dragDropTargetElementFacts: AccessibilityElementFacts? = nil
    /// The app an open step brings up (the app itself, or the browser a
    /// website opens in) — that's the app the step works in.
    var openedApplicationBundleIdentifier: String? = nil

    /// Plain-English description for the consent card and narration. Prefers
    /// the real element's title over the model's label.
    var humanReadableDescription: String {
        Self.description(of: action, targetName: targetElementFacts?.title.map { "“\($0)”" })
    }

    /// Prefers the real element's title over the model's label; keys held
    /// are named in front ("cmd+drag “Budget.numbers”").
    static func description(of action: CompanionScreenAction, targetName: String?) -> String {
        switch action {
        case let .click(_, label, _):
            return "click " + (targetName ?? label.map { "the \($0)" } ?? "here")
        case let .doubleClick(_, label, _):
            return "double-click " + (targetName ?? label.map { "the \($0)" } ?? "here")
        case let .rightClick(_, label, _):
            return "right-click " + (targetName ?? label.map { "the \($0)" } ?? "here")
        case let .tripleClick(_, label, _):
            return "triple-click " + (targetName ?? label.map { "the \($0)" } ?? "here")
        case .drag:
            return "drag " + (targetName ?? "from here")
        case let .withModifierKeys(modifierNames, innerAction):
            return modifierNames.joined(separator: "+") + "+" + description(of: innerAction, targetName: targetName)
        default:
            return action.humanReadableDescription
        }
    }

    var requiresExplicitConfirmation: Bool {
        if case .requiresExplicitConfirmation = consentDecision { return true }
        return false
    }

    /// True when the element under the target is still the one that was
    /// shown to the user: same role, title and app. Keystroke actions have
    /// no target point, so they always match here (they're re-judged by the
    /// focused element instead).
    func targetsSameElement(as shownResolvedAction: ResolvedScreenAction) -> Bool {
        guard appKitTargetPoint != nil || shownResolvedAction.appKitTargetPoint != nil else { return true }
        let currentFacts = targetElementFacts
        let shownFacts = shownResolvedAction.targetElementFacts
        if currentFacts == nil && shownFacts == nil { return true }
        guard let currentFacts, let shownFacts else { return false }
        return currentFacts.role == shownFacts.role
            && currentFacts.title == shownFacts.title
            && currentFacts.owningApplicationBundleIdentifier == shownFacts.owningApplicationBundleIdentifier
    }
}

/// A set of actions waiting on the user's explicit go-ahead. Rendered by the
/// approval popup (ScreenActionApprovalPanel.swift) and the consent card in
/// the menu bar panel.
struct PendingScreenActionConsent: Identifiable, Equatable {
    let id = UUID()
    let resolvedActions: [ResolvedScreenAction]
    /// One-line plain-English summary, e.g. "click “Save”, then press cmd+s".
    let summary: String
    /// True when at least one action is consequential (send, delete, …).
    let includesHighRiskAction: Bool
    /// The screenshots the actions' coordinates refer to, kept so every
    /// action can be re-checked against the live screen when it fires.
    let screenCaptures: [CompanionScreenCapture]
    /// What the user asked for, which scopes what they authorized.
    let userUtterance: String
    /// A background task's first step on the screen: asked even with
    /// "allow everything" on, since the user may not be watching.
    var isBackgroundTaskFirstStep: Bool = false

    /// Consequential effects in this batch that still need the user's
    /// explicit yes. A spoken yes must name one of them ("yes, send it").
    var confirmationEffects: [ConsentSensitiveEffect] {
        var uniqueEffects: [ConsentSensitiveEffect] = []
        for resolvedAction in resolvedActions where resolvedAction.requiresExplicitConfirmation {
            if let effect = resolvedAction.consequentialEffect, !uniqueEffects.contains(effect) {
                uniqueEffects.append(effect)
            }
        }
        return uniqueEffects
    }

    /// Words that name those effects, for SpokenConfirmationParser.
    var requiredConfirmationVerbKeywords: [String] {
        confirmationEffects.flatMap { ConsentPolicy.utteranceKeywordsByEffect[$0] ?? [] }
    }

    static func == (lhs: PendingScreenActionConsent, rhs: PendingScreenActionConsent) -> Bool {
        lhs.id == rhs.id
    }
}

@MainActor
final class ScreenActionCoordinator: ObservableObject {

    // MARK: - Injected side effects

    /// Sends overlay events (pointer previews, acting state) to the event bus.
    var emitCompanionEvent: ((CompanionEvent) -> Void)?
    /// Speaks a short line through the normal TTS path.
    var speak: ((String) -> Void)?
    /// Speaks a line only while it's still true when its turn to play comes
    /// (a consent prompt is skipped once its card has been answered).
    var speakWhileStillWanted: ((String, @escaping @MainActor () -> Bool) -> Void)?
    /// Live Accessibility check; posting synthetic events is impossible without it.
    var hasAccessibilityPermission: (() -> Bool)?
    /// Read live before each step: whether the pointer lands on the target
    /// (and rests there a moment) before the step fires. Off skips only that
    /// preview; the approval card's pointer and the user's own steps keep
    /// theirs, since they are part of a question to the user.
    var showsMarksWhileActing: () -> Bool = { true }
    /// Read live each time a line would be said while a run or an approval
    /// card is in progress: off leaves those lines unsaid (the card's
    /// prompt, the takeover, "stopped.", a declined card and the rest); the
    /// card's chime and its words on screen stand in for its prompt. A run
    /// that times out on its card still says so.
    var speaksUpdatesWhileActing: () -> Bool = { true }
    /// The "needs your okay" chime; replaced in tests so none plays.
    var playNeedsConfirmationChime: () -> Void = {
        CompanionEarcon.needsConfirmation.play()
    }
    /// The card the chime last played for, so one card chimes once — when
    /// its prompt was left unsaid, or when the turn that armed it ended.
    private var consentIdentifierLastChimedFor: UUID?
    /// Keeps the Mac awake during a run and reports sleep, lock and user
    /// switching. Inert in the unit-test host; its own deinit releases an
    /// assertion still held when this coordinator goes away.
    let wakeGuard: ComputerUseWakeGuarding

    /// Without a guard, the real one (an inert one in the unit-test host).
    init(wakeGuard: ComputerUseWakeGuarding? = nil) {
        self.wakeGuard = wakeGuard ?? ComputerUseWakeGuards.forThisProcess()
    }

    // MARK: - Preferences (persisted)

    @Published private(set) var isActionModeEnabled: Bool =
        UserDefaults.standard.bool(forKey: ScreenActionCoordinator.actionModeEnabledKey)

    @Published private(set) var executionMode: ScreenActionExecutionMode = {
        let stored = UserDefaults.standard.string(forKey: ScreenActionCoordinator.executionModeKey)
        let storedMode = stored.flatMap(ScreenActionExecutionMode.init(rawValue:)) ?? .confirmEachAction
        return storedMode.isSavedAcrossLaunches ? storedMode : .confirmEachAction
    }()

    private static let actionModeEnabledKey = "isScreenActionModeEnabled"
    private static let executionModeKey = "screenActionExecutionMode"

    func setActionModeEnabled(_ enabled: Bool) {
        isActionModeEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.actionModeEnabledKey)
        if !enabled {
            cancelPendingActions(speakDenial: false)
            stopRunningActions(spokenReason: nil)
        }
    }

    func setExecutionMode(_ mode: ScreenActionExecutionMode) {
        executionMode = mode
        // "Allow everything" is never saved: the next launch is back to the
        // last mode that asks.
        if mode.isSavedAcrossLaunches {
            UserDefaults.standard.set(mode.rawValue, forKey: Self.executionModeKey)
        }
        // A card waiting right now is answered by the new mode too.
        if mode == .allowEverythingWithoutAsking, pendingConsent != nil, !(pendingConsent?.isBackgroundTaskFirstStep ?? false) {
            confirmPendingActions(approvalProvenance: .allowedEverythingWithoutAsking)
        }
    }

    // MARK: - Pending consent state (drives the consent card)

    @Published private(set) var pendingConsent: PendingScreenActionConsent?

    /// Auto-cancels a consent card the user never answers, so a stale prompt
    /// doesn't fire much later against a screen that has since changed.
    private var pendingConsentTimeoutTask: Task<Void, Never>?
    /// Set while a multi-step run waits on the consent card: confirming or
    /// cancelling answers the run instead of firing a stored chain.
    private var pendingRunApprovalContinuation: CheckedContinuation<ScreenActionApprovalProvenance?, Never>?
    /// Where the pointer was when the current run started, so it goes back
    /// there at the end if the user hasn't moved it.
    private var pointerLocationBeforeComputerUseRun: CGPoint?
    /// Puts the pointer back when a run ends; replaced in tests so none is moved.
    var restorePointerIfUntouched: (CGPoint) -> Void = { originalPointerLocation in
        ScreenActionSynthesizer.restorePointerIfUntouched(to: originalPointerLocation)
    }
    private var isFiringComputerUseRunStep = false
    /// The run in progress; an older run finishing late can't end it.
    private var currentComputerUseRunIdentifier: UUID?
    /// When the run's last step ended (or the user last okayed one): input
    /// from the user after this means they've taken over.
    private var computerUseRunLastStepEndedAt: Date?
    private var computerUseRunLastFocusChangingStepEndedAt: Date?

    /// True from the start of a multi-step run to its end, including while
    /// the model thinks between steps — so Esc is watched the whole time.
    @Published private(set) var isComputerUseRunActive = false
    /// True while a multi-step run is paused for the user's yes or no — a
    /// push-to-talk then answers it rather than cancelling the run.
    var isComputerUseRunAwaitingApproval: Bool { pendingRunApprovalContinuation != nil }
    /// Long enough to read the approval popup and decide; the target is
    /// checked again before anything fires, so waiting can't misfire.
    nonisolated static let pendingConsentTimeout: TimeInterval = 60
    /// The timeout used; shortened in tests so one can run out.
    var pendingConsentTimeoutSeconds: TimeInterval = ScreenActionCoordinator.pendingConsentTimeout

    // MARK: - Execution state

    @Published private(set) var isRunningActions = false
    private var isStopRequested = false
    private var actionExecutionTask: Task<Void, Never>?
    private let userInterruptionMonitor = UserInterruptionMonitor()

    /// Esc while elfhub is acting. This tap swallows the Esc, so the app's
    /// own listen-only Esc tap never sees it: without this, only the step
    /// stopped and the reply carried on. CompanionManager sets it to the
    /// same "stop everything" as Esc at any other time.
    var onEscapePressedWhileActing: (() -> Void)?

    private func handleEscapeWhileActing() {
        if let onEscapePressedWhileActing {
            onEscapePressedWhileActing()
        } else {
            stopRunningActions(spokenReason: "stopped.")
        }
    }

    /// The newest turn. Only its actions may be armed or fired.
    private var currentTurnToken: ScreenActionTurnToken?

    /// How long the pointer sits on a target before the action fires, so the
    /// user always sees where it will land.
    private static let previewBeforeFiringNanoseconds: UInt64 = 350_000_000
    /// Gap between chained actions so the target UI can settle.
    private static let gapBetweenActionsNanoseconds: UInt64 = 150_000_000

    // MARK: - Turns

    /// Called when a turn (voice or typed) starts. Stops whatever the
    /// previous turn was doing, drops its unanswered card, and makes this the
    /// only turn whose actions may run — so a voice turn and a chat turn that
    /// overlap can never both act.
    func beginTurn() -> ScreenActionTurnToken {
        cancelPendingActions(speakDenial: false)
        stopRunningActions(spokenReason: nil)
        let turnToken = ScreenActionTurnToken()
        currentTurnToken = turnToken
        return turnToken
    }

    // MARK: - Arming

    /// Entry point after a reply is decoded. Resolves each action against the
    /// real UI, applies ConsentPolicy, then fires (auto-fire, nothing
    /// consequential) or arms the consent card. Returns true if it took
    /// ownership of these actions.
    @discardableResult
    func handleParsedActions(
        _ actions: [CompanionScreenAction],
        screenCaptures: [CompanionScreenCapture],
        userUtterance: String,
        turnToken: ScreenActionTurnToken
    ) async -> Bool {
        guard isActionModeEnabled, !actions.isEmpty else { return false }
        guard turnToken == currentTurnToken else {
            print("🛑 Screen actions: ignoring actions from a turn that a newer turn replaced")
            return false
        }

        guard hasAccessibilityPermission?() == true else {
            speak?("i'd need accessibility permission to actually do that. you can turn it on from my menu bar panel.")
            return true
        }

        let resolvedActions = await resolve(actions, screenCaptures: screenCaptures, userUtterance: userUtterance)
        // A newer turn may have started while the Accessibility lookups ran.
        guard turnToken == currentTurnToken else { return false }

        // Anything that's the user's own step blocks the whole batch: acting
        // halfway (e.g. clicking into a password field, then stopping) is worse
        // than not acting.
        for resolvedAction in resolvedActions {
            if case let .usersStep(reason) = resolvedAction.consentDecision {
                previewTarget(of: resolvedAction)
                speak?(reason)
                recordAuditEntry(for: resolvedAction, approvalProvenance: nil, outcome: .handedToUser)
                return true
            }
        }

        let includesHighRisk = resolvedActions.contains { $0.requiresExplicitConfirmation }

        if executionMode.firesBatchWithoutAsking(includesActionNeedingExplicitConfirmation: includesHighRisk) {
            fireActions(
                resolvedActions,
                screenCaptures: screenCaptures,
                userUtterance: userUtterance,
                approvalProvenance: executionMode == .allowEverythingWithoutAsking ? .allowedEverythingWithoutAsking : .autoFireMode
            )
            return true
        }

        armPendingConsent(
            resolvedActions: resolvedActions,
            screenCaptures: screenCaptures,
            userUtterance: userUtterance,
            spokenIntroduction: nil
        )
        return true
    }

    /// Shows the consent card for these actions and asks out loud.
    /// Internal, not private, only so tests can drive it: it skips the
    /// turn-token, action-mode and Accessibility checks its callers make.
    func armPendingConsent(
        resolvedActions: [ResolvedScreenAction],
        screenCaptures: [CompanionScreenCapture],
        userUtterance: String,
        spokenIntroduction: String?,
        isBackgroundTaskFirstStep: Bool = false
    ) {
        let newPendingConsent = PendingScreenActionConsent(
            resolvedActions: resolvedActions,
            summary: summarize(resolvedActions),
            includesHighRiskAction: resolvedActions.contains { $0.requiresExplicitConfirmation },
            screenCaptures: screenCaptures,
            userUtterance: userUtterance,
            isBackgroundTaskFirstStep: isBackgroundTaskFirstStep
        )
        pendingConsent = newPendingConsent
        if let firstTargetedAction = resolvedActions.first(where: { $0.appKitTargetPoint != nil }) {
            previewTarget(of: firstTargetedAction)
        }

        let request: String
        if let firstConfirmationEffect = newPendingConsent.confirmationEffects.first {
            // Consequential: a reflexive "yes" isn't enough, the verb must be said back.
            request = "i can \(newPendingConsent.summary). that would \(firstConfirmationEffect.spokenVerb) something, so press return or say \"yes, \(firstConfirmationEffect.spokenVerb) it\"."
        } else if newPendingConsent.includesHighRiskAction {
            request = "i can \(newPendingConsent.summary). press return or say go and i'll do it. this one's a bigger deal, so double check."
        } else {
            request = "i can \(newPendingConsent.summary). press return or say go and i'll do it."
        }
        speakWhileConsentIsPending((spokenIntroduction ?? "") + request, consentIdentifier: newPendingConsent.id)

        startPendingConsentTimeout(for: newPendingConsent.id)
    }

    /// Whether a line said now would be a spoken update during screen work
    /// the user switched off: only while a run or an approval card is in
    /// progress. Lines outside screen work are said as always.
    var silencesSpokenUpdatesNow: Bool {
        (isComputerUseRunActive || pendingConsent != nil) && !speaksUpdatesWhileActing()
    }

    /// Says a line through the normal TTS path, unless spoken updates are
    /// off and it would be said during screen work. A line that hands a
    /// step to the user (a password, a missing permission) is always said
    /// with `speak` directly: they have to act on it.
    func speakUnlessScreenWorkIsQuiet(_ text: String) {
        guard !silencesSpokenUpdatesNow else { return }
        speak?(text)
    }

    /// Plays the "needs your okay" chime unless it already played for the
    /// card waiting now. With spoken updates off the card chimes as it's
    /// armed, so the chime at the end of the turn that armed it would be
    /// the same card's second one.
    func playNeedsConfirmationChimeOncePerCard() {
        if let pendingConsent, pendingConsent.id == consentIdentifierLastChimedFor { return }
        consentIdentifierLastChimedFor = pendingConsent?.id
        playNeedsConfirmationChime()
    }

    /// Asks out loud only while this card is still waiting: once the user has
    /// clicked Go ahead or Cancel, the prompt for it is no longer said. With
    /// spoken updates off it isn't said at all; the card chimes once instead.
    private func speakWhileConsentIsPending(_ text: String, consentIdentifier: UUID) {
        if silencesSpokenUpdatesNow {
            playNeedsConfirmationChimeOncePerCard()
            return
        }
        guard let speakWhileStillWanted else {
            speak?(text)
            return
        }
        speakWhileStillWanted(text) { [weak self] in
            self?.pendingConsent?.id == consentIdentifier
        }
    }

    private func startPendingConsentTimeout(for consentID: UUID?) {
        pendingConsentTimeoutTask?.cancel()
        pendingConsentTimeoutTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(pendingConsentTimeoutSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            // Only cancel if it's still the SAME pending card (the user didn't
            // already confirm/cancel or arm a newer one).
            guard pendingConsent?.id == consentID else { return }
            // A run waiting on this card stops; say so rather than go quiet.
            // Said even with spoken updates off: the user didn't cause this
            // ending, and nothing else would tell them the work stopped.
            if pendingRunApprovalContinuation != nil {
                speak?("i didn't hear a yes, so i stopped there.")
            }
            cancelPendingActions(speakDenial: false)
        }
    }

    // MARK: - Confirm / Cancel

    /// Called by the consent card's Confirm button, or when the user says
    /// "go" (for a consequential action: "yes, send it"). The actions are
    /// re-checked against the live screen as they fire.
    func confirmPendingActions(approvalProvenance: ScreenActionApprovalProvenance = .userClickedConfirm) {
        guard let pendingConsent else { return }
        if let pendingRunApprovalContinuation {
            self.pendingRunApprovalContinuation = nil
            clearPending()
            pendingRunApprovalContinuation.resume(returning: approvalProvenance)
            return
        }
        clearPending()
        fireActions(
            pendingConsent.resolvedActions,
            screenCaptures: pendingConsent.screenCaptures,
            userUtterance: pendingConsent.userUtterance,
            approvalProvenance: approvalProvenance
        )
    }

    /// The user said a bare "yes" to a consequential action. Ask them to name
    /// it, and give them the full time again to answer.
    func askToRestateConsequentialVerb() {
        guard let pendingConsent else { return }
        if silencesSpokenUpdatesNow {
            // With spoken updates off the card chimes again — past the
            // once-per-card rule — so the yes doesn't seem ignored; the card
            // already shows what to say ("yes, send it").
            playNeedsConfirmationChime()
        } else {
            let verb = pendingConsent.confirmationEffects.first?.spokenVerb ?? "do"
            speakWhileConsentIsPending("just to be sure, say \"\(verb) it\" and i'll do it, or say no.", consentIdentifier: pendingConsent.id)
        }
        startPendingConsentTimeout(for: pendingConsent.id)
    }

    /// Called by the consent card's Cancel button, a new push-to-talk, or a
    /// timeout. When speakDenial is true, speaks what elfhub would have done —
    /// denial is a message, not an error. Pass false
    /// when the user is simply moving on to a new request or turning the mode off.
    func cancelPendingActions(reason: String? = nil, speakDenial: Bool = true) {
        guard let pendingConsent else {
            clearPending()
            return
        }
        if speakDenial {
            speakUnlessScreenWorkIsQuiet(reason ?? "okay, i won't. i was going to \(pendingConsent.summary).")
        }
        for resolvedAction in pendingConsent.resolvedActions {
            recordAuditEntry(for: resolvedAction, approvalProvenance: nil, outcome: .declinedOrDropped)
        }
        clearPending()
        if let pendingRunApprovalContinuation {
            self.pendingRunApprovalContinuation = nil
            pendingRunApprovalContinuation.resume(returning: nil)
        }
    }

    private func clearPending() {
        pendingConsentTimeoutTask?.cancel()
        pendingConsentTimeoutTask = nil
        pendingConsent = nil
    }

    // MARK: - Execution

    /// Halts a running action chain before its next event. Called on Esc,
    /// when the user grabs the mouse/keyboard, or when a new turn starts.
    func stopRunningActions(spokenReason: String?) {
        guard isRunningActions, !isStopRequested else { return }
        isStopRequested = true
        if let spokenReason {
            speakUnlessScreenWorkIsQuiet(spokenReason)
        }
    }

    /// Fires the approved actions in order. Each one is re-resolved against
    /// the live screen first, because earlier actions (and time) change what
    /// is under the pointer and which app has focus.
    private func fireActions(
        _ approvedActions: [ResolvedScreenAction],
        screenCaptures: [CompanionScreenCapture],
        userUtterance: String,
        approvalProvenance: ScreenActionApprovalProvenance
    ) {
        guard hasAccessibilityPermission?() == true else { return }

        // One chain at a time, and the newest wins. A chain that was just told
        // to stop (beginTurn does that) may still be finishing its current
        // step, so the new chain waits for it instead of being dropped.
        let previousActionExecutionTask = actionExecutionTask
        stopRunningActions(spokenReason: nil)

        actionExecutionTask = Task { @MainActor in
            await previousActionExecutionTask?.value
            await runActionChain(
                approvedActions,
                screenCaptures: screenCaptures,
                userUtterance: userUtterance,
                approvalProvenance: approvalProvenance
            )
        }
    }

    /// Runs one approved chain from start to finish. Only ever runs after the
    /// previous chain has fully ended (see fireActions).
    private func runActionChain(
        _ approvedActions: [ResolvedScreenAction],
        screenCaptures: [CompanionScreenCapture],
        userUtterance: String,
        approvalProvenance: ScreenActionApprovalProvenance
    ) async {
        isStopRequested = false
        isRunningActions = true
        emitCompanionEvent?(.actionsStarted(summary: summarize(approvedActions)))

        userInterruptionMonitor.onEscapePressed = { [weak self] in
            self?.handleEscapeWhileActing()
        }
        userInterruptionMonitor.onUserTookControl = { [weak self] in
            self?.stopRunningActions(spokenReason: "okay, you've got it.")
        }
        userInterruptionMonitor.start(mode: .stopActionsOnEscapeOrUserInput)

        // The pointer goes back here afterwards if the user hasn't touched it,
        // so elfhub borrowing the mouse doesn't leave it somewhere unexpected.
        let pointerLocationBeforeChain = ScreenActionSynthesizer.currentPointerLocation()

        var actionsNeedingFreshApproval: [ResolvedScreenAction] = []

        for (actionIndex, approvedAction) in approvedActions.enumerated() {
            if isStopRequested {
                recordAuditEntry(for: approvedAction, approvalProvenance: approvalProvenance, outcome: .stoppedByUser)
                break
            }

            let currentAction = await resolveSingleAction(
                approvedAction.action,
                screenCaptures: screenCaptures,
                userUtterance: userUtterance
            )
            if isStopRequested {
                recordAuditEntry(for: currentAction, approvalProvenance: approvalProvenance, outcome: .stoppedByUser)
                break
            }

            // The first target is the one the user saw and approved. If
            // something else is under the pointer now, don't fire.
            if actionIndex == 0 && !currentAction.targetsSameElement(as: approvedAction) {
                speakUnlessScreenWorkIsQuiet("the screen changed since i checked, so i stopped before doing anything. ask me again if you still want it.")
                recordAuditEntry(for: currentAction, approvalProvenance: approvalProvenance, outcome: .screenChanged)
                break
            }

            if case let .usersStep(reason) = currentAction.consentDecision {
                previewTarget(of: currentAction)
                speak?(reason)
                recordAuditEntry(for: currentAction, approvalProvenance: approvalProvenance, outcome: .handedToUser)
                break
            }

            // Riskier than when it was approved: pause and ask again for
            // this action and everything after it.
            if executionMode != .allowEverythingWithoutAsking, ConsentPolicy.requiresFreshApproval(
                approvedDecision: approvedAction.consentDecision,
                currentDecision: currentAction.consentDecision
            ) {
                actionsNeedingFreshApproval = [currentAction] + approvedActions.dropFirst(actionIndex + 1)
                recordAuditEntry(for: currentAction, approvalProvenance: approvalProvenance, outcome: .pausedForFreshApproval)
                break
            }

            // Show, then do: the pointer lands on the exact target first.
            await previewTargetBeforeFiring(of: currentAction)
            if isStopRequested {
                recordAuditEntry(for: currentAction, approvalProvenance: approvalProvenance, outcome: .stoppedByUser)
                break
            }

            let delivery = await perform(currentAction)
            if case let .refusedOwnWindow(reason, partiallyTyped) = delivery {
                speak?(reason)
                recordAuditEntry(
                    for: currentAction,
                    approvalProvenance: approvalProvenance,
                    outcome: partiallyTyped ? .stoppedWhileFiring : .handedToUser
                )
                break
            }
            let didPerformAction = delivery == .performed
            recordAuditEntry(
                for: currentAction,
                approvalProvenance: approvalProvenance,
                outcome: didPerformAction ? .performed : .notPerformed
            )
            guard didPerformAction else { break }

            try? await Task.sleep(nanoseconds: Self.gapBetweenActionsNanoseconds)
        }

        let wasStoppedByUser = isStopRequested
        if let pointerLocationBeforeChain {
            ScreenActionSynthesizer.restorePointerIfUntouched(to: pointerLocationBeforeChain)
        }
        userInterruptionMonitor.stop()
        isRunningActions = false
        isStopRequested = false
        emitCompanionEvent?(.actionsFinished)

        if !actionsNeedingFreshApproval.isEmpty && !wasStoppedByUser {
            armPendingConsent(
                resolvedActions: actionsNeedingFreshApproval,
                screenCaptures: screenCaptures,
                userUtterance: userUtterance,
                spokenIntroduction: "before i keep going: "
            )
        }
    }

    private enum ScreenActionDelivery: Equatable {
        case performed
        case notPerformed
        case refusedOwnWindow(reason: String, partiallyTyped: Bool)
    }

    private func perform(_ resolvedAction: ResolvedScreenAction) async -> ScreenActionDelivery {
        var ownWindowRefusal: String?
        var hasStartedTyping = false
        let didPerform = await perform(
            resolvedAction.action,
            of: resolvedAction,
            mayPressWithAccessibility: true,
            canDeliver: {
                ownWindowRefusal = self.ownWindowReasonForActionAboutToFire(resolvedAction)
                return ownWindowRefusal == nil
            },
            willTypeCharacter: { hasStartedTyping = true }
        )
        if let ownWindowRefusal {
            let reason = hasStartedTyping
                ? "i stopped typing when my own window got the keyboard. check what went through before you continue."
                : ownWindowRefusal
            return .refusedOwnWindow(reason: reason, partiallyTyped: hasStartedTyping)
        }
        return didPerform ? .performed : .notPerformed
    }

    /// `action` is the resolved action's own, or (keys held) the action
    /// inside it; Accessibility presses ignore held keys, so they're off then.
    private func perform(
        _ action: CompanionScreenAction,
        of resolvedAction: ResolvedScreenAction,
        mayPressWithAccessibility: Bool,
        canDeliver: () -> Bool,
        willTypeCharacter: () -> Void
    ) async -> Bool {
        // A window can move or take focus while the pointer preview is up.
        guard canDeliver() else { return false }
        switch action {
        case let .withModifierKeys(modifierNames, innerAction):
            // Keys are only ever held around a click, drag or scroll.
            guard action.isPointerActionWithKeysHeld else { return false }
            return await ScreenActionSynthesizer.performWithModifierKeysHeld(modifierNames) {
                await perform(
                    innerAction,
                    of: resolvedAction,
                    mayPressWithAccessibility: false,
                    canDeliver: canDeliver,
                    willTypeCharacter: willTypeCharacter
                )
            }
        case .click:
            guard let coreGraphicsTargetPoint = resolvedAction.coreGraphicsTargetPoint else { return false }
            // Most precise channel first: a native button is pressed through
            // Accessibility (no pointer move, no focus steal). If that isn't
            // possible, a real click does it.
            if mayPressWithAccessibility,
               AccessibilityElementActions.shouldPressWithAccessibility(resolvedAction.targetElementFacts),
               await AccessibilityElementActions.pressElement(
                   atCoreGraphicsGlobalPoint: coreGraphicsTargetPoint,
                   expectedRole: resolvedAction.targetElementFacts?.role,
                   expectedTitle: resolvedAction.targetElementFacts?.title
               ) {
                return true
            }
            // A failed AX press can return after an elfhub window covered the target.
            guard canDeliver() else { return false }
            await ScreenActionSynthesizer.performSingleClick(at: coreGraphicsTargetPoint)
        case .doubleClick:
            guard let coreGraphicsTargetPoint = resolvedAction.coreGraphicsTargetPoint else { return false }
            await ScreenActionSynthesizer.performDoubleClick(at: coreGraphicsTargetPoint)
        case let .scroll(_, direction, _, amountInTenthsOfScreen):
            guard let coreGraphicsTargetPoint = resolvedAction.coreGraphicsTargetPoint else { return false }
            let displayHeightInPoints = resolvedAction.displayFrame?.height ?? CGDisplayBounds(CGMainDisplayID()).height
            await ScreenActionSynthesizer.performScroll(
                at: coreGraphicsTargetPoint,
                direction: direction,
                distanceInPoints: ScreenActionSynthesizer.scrollDistanceInPoints(
                    amountInTenthsOfScreen: amountInTenthsOfScreen,
                    displayHeightInPoints: displayHeightInPoints
                ),
                shouldContinue: { [weak self] in !(self?.isStopRequested ?? true) }
            )
        case let .type(text):
            // Focus is only known now (an earlier click may have moved it), so
            // the password rules are re-checked at the moment of typing.
            if IsSecureEventInputEnabled() {
                speak?("secure keyboard entry is on right now, usually because a password field is active, so please type that part yourself.")
                return false
            }
            let focusedElementFacts = await AccessibilityElementLocator.focusedElementFacts()
            guard canDeliver() else { return false }
            if focusedElementFacts?.isSecureTextField == true {
                speak?("that's a password field, so please fill it in yourself.")
                return false
            }
            // Long text goes into a native field in one step; anything else
            // (or a field that refuses) is typed character by character.
            if AccessibilityElementActions.shouldInsertTextWithAccessibility(text, into: focusedElementFacts),
               await AccessibilityElementActions.insertTextIntoFocusedElement(
                   text, excludingProcessIdentifier: ProcessInfo.processInfo.processIdentifier
               ) {
                return true
            }
            return await ScreenActionSynthesizer.typeText(text, shouldContinue: {
                guard !isStopRequested, canDeliver() else { return false }
                willTypeCharacter()
                return true
            })
        case let .key(comboString):
            let didPressKeyCombo = await ScreenActionSynthesizer.performKeyCombo(comboString: comboString)
            if !didPressKeyCombo {
                // In a run the model hears about it in the step's result
                // and can try another way.
                if !isFiringComputerUseRunStep {
                    speakUnlessScreenWorkIsQuiet("i couldn't work out how to press \(comboString), so i stopped there.")
                }
                return false
            }
        case .rightClick:
            guard let coreGraphicsTargetPoint = resolvedAction.coreGraphicsTargetPoint else { return false }
            await ScreenActionSynthesizer.performRightClick(at: coreGraphicsTargetPoint)
        case .tripleClick:
            guard let coreGraphicsTargetPoint = resolvedAction.coreGraphicsTargetPoint else { return false }
            await ScreenActionSynthesizer.performTripleClick(at: coreGraphicsTargetPoint)
        case .drag:
            guard let coreGraphicsStartPoint = resolvedAction.coreGraphicsTargetPoint,
                  let coreGraphicsEndPoint = resolvedAction.coreGraphicsDragEndPoint else { return false }
            await ScreenActionSynthesizer.performDrag(from: coreGraphicsStartPoint, to: coreGraphicsEndPoint, shouldContinue: { [weak self] in
                !(self?.isStopRequested ?? true)
            })
        case .moveMouse:
            guard let coreGraphicsTargetPoint = resolvedAction.coreGraphicsTargetPoint else { return false }
            ScreenActionSynthesizer.movePointer(to: coreGraphicsTargetPoint)
        case let .openApplication(name):
            return await ApplicationLocator.openApplication(named: name)
        case let .openWebsite(url):
            return await ApplicationLocator.openWebsite(url, inBrowserWithBundleIdentifier: resolvedAction.openedApplicationBundleIdentifier)
        }
        return true
    }

    // MARK: - Multi-step runs (computer use)

    /// Called when a multi-step run starts: remembers where the pointer is.
    /// Returns the run's identifier, which `finishComputerUseRun` needs.
    @discardableResult
    func beginComputerUseRun(watchesForTakeoverFromStart: Bool = false) -> UUID {
        let runIdentifier = UUID()
        currentComputerUseRunIdentifier = runIdentifier
        pointerLocationBeforeComputerUseRun = ScreenActionSynthesizer.currentPointerLocation()
        // Moving the mouse after asking, before elfhub has acted, is normal;
        // only input after a step counts as taking over. A background
        // task's run starts on its own, so the user's input counts from
        // the start.
        computerUseRunLastStepEndedAt = watchesForTakeoverFromStart ? Date() : nil
        computerUseRunLastFocusChangingStepEndedAt = nil
        isComputerUseRunActive = true
        computerUseRunShowedWaiting = false
        // The whole run — steps, waits, approval cards, the model thinking —
        // keeps the Mac awake. A run this one replaced without finishing
        // gives up its assertion here (keepAwake releases a held one first).
        screenUnavailability = nil
        wakeGuard.keepAwake()
        wakeGuard.startWatching { [weak self] unavailability in
            self?.screenBecameUnavailable(reason: unavailability)
        }
        return runIdentifier
    }

    /// Set when the Mac slept, the screen locked or the user switched to
    /// another user during the run; cleared when the next run begins.
    /// While it's set, every step is refused as the user's step.
    private(set) var screenUnavailability: ComputerUseScreenUnavailability?
    /// The run's waits in progress, ended at once when the screen goes away.
    private var computerUseRunWaitTasks: [UUID: Task<Void, Error>] = [:]
    /// Sleeps for a run's wait; replaced in tests so none really waits.
    var sleepInComputerUseRunWait: (_ seconds: Double) async throws -> Void = { seconds in
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// The Mac went to sleep, the screen locked, or the user switched away
    /// during the run: a waiting card is dropped, a step being fired stops
    /// before its next event, and a wait ends — each run step then ends as
    /// the user's step with the reason. The first reason is kept.
    func screenBecameUnavailable(reason unavailability: ComputerUseScreenUnavailability) {
        guard isComputerUseRunActive else { return }
        if screenUnavailability == nil {
            screenUnavailability = unavailability
        }
        // Answered with no provenance, not through cancelPendingActions:
        // the step then records itself as the user's step with the reason
        // instead of as declined.
        if let pendingRunApprovalContinuation {
            self.pendingRunApprovalContinuation = nil
            clearPending()
            pendingRunApprovalContinuation.resume(returning: nil)
        }
        if isFiringComputerUseRunStep {
            stopRunningActions(spokenReason: nil)
        }
        for waitTask in computerUseRunWaitTasks.values {
            waitTask.cancel()
        }
    }

    /// Why the screen can't be acted on right now: what the watchers saw
    /// during the run, or the session found locked or switched away from
    /// (checked before every step, so none fires on the lock screen even
    /// if a notification was missed).
    func currentScreenUnavailability() -> ComputerUseScreenUnavailability? {
        if let screenUnavailability { return screenUnavailability }
        guard let sessionUnavailability = wakeGuard.currentSessionUnavailability() else { return nil }
        if isComputerUseRunActive {
            screenUnavailability = sessionUnavailability
        }
        return sessionUnavailability
    }

    /// A run's wait (the model's `wait`): ends early, like Esc ends it, when
    /// the screen goes away — then it throws ComputerUseScreenUnavailableError.
    /// The session itself is checked when the wait starts and when it ends,
    /// so a lock whose notification never came still ends the run.
    func waitInComputerUseRun(seconds: Double) async throws {
        if let unavailability = currentScreenUnavailability() {
            throw ComputerUseScreenUnavailableError(unavailability: unavailability)
        }
        let waitIdentifier = UUID()
        let waitTask = Task<Void, Error> {
            try await self.sleepInComputerUseRunWait(seconds)
        }
        computerUseRunWaitTasks[waitIdentifier] = waitTask
        defer { computerUseRunWaitTasks[waitIdentifier] = nil }
        do {
            // Esc cancels the turn's task, which cancels this wait too.
            try await withTaskCancellationHandler {
                try await waitTask.value
            } onCancel: {
                waitTask.cancel()
            }
        } catch {
            if let screenUnavailability {
                throw ComputerUseScreenUnavailableError(unavailability: screenUnavailability)
            }
            throw error
        }
        if let unavailability = currentScreenUnavailability() {
            throw ComputerUseScreenUnavailableError(unavailability: unavailability)
        }
    }

    /// Whether the current run put "waiting … for the screen" in the pill.
    /// A run that only waited never tried to act, but the pill still has to
    /// be told the run is over, or it stays up and hides captions.
    private var computerUseRunShowedWaiting = false

    /// The pill says the run is waiting for the screen (the model's `wait`).
    func showComputerUseRunWaiting(summary: String) {
        computerUseRunShowedWaiting = true
        emitCompanionEvent?(.actionsStarted(summary: summary))
    }

    /// Called when the run ends however it ends: the pointer goes back if
    /// the user hasn't touched it, and the pill stops saying it's acting.
    /// Does nothing for a run a newer one replaced.
    func finishComputerUseRun(_ runIdentifier: UUID, didTryToAct: Bool = true) {
        guard runIdentifier == currentComputerUseRunIdentifier else { return }
        // Read while the run is still active, so the sleep or lock the run
        // saw counts as well as the session's state now.
        let screenIsUnavailable = currentScreenUnavailability() != nil
        currentComputerUseRunIdentifier = nil
        computerUseRunLastStepEndedAt = nil
        computerUseRunLastFocusChangingStepEndedAt = nil
        isComputerUseRunActive = false
        wakeGuard.allowSleep()
        wakeGuard.stopWatching()
        // Putting the pointer back is a synthetic event too: none is posted
        // on a sleeping or locked screen, or into another user's session.
        if didTryToAct && !screenIsUnavailable {
            if let pointerLocationBeforeComputerUseRun {
                restorePointerIfUntouched(pointerLocationBeforeComputerUseRun)
            }
        }
        if didTryToAct || computerUseRunShowedWaiting {
            emitCompanionEvent?(.actionsFinished)
        }
        computerUseRunShowedWaiting = false
        pointerLocationBeforeComputerUseRun = nil
    }

    /// Esc: every run on the screen stops before its next step, and a
    /// waiting card is dropped — a run's, or a one-shot card from a model
    /// that acts with text tags. Later turns get a new token from beginTurn.
    func stopComputerUseRuns() {
        guard isComputerUseRunActive || isRunningActions || pendingRunApprovalContinuation != nil || pendingConsent != nil else { return }
        cancelPendingActions(speakDenial: false)
        stopRunningActions(spokenReason: nil)
        currentTurnToken = nil
    }

    /// Whether the user used the mouse or keyboard after the run's last
    /// step ended. Events in the first moment after a step are elfhub's
    /// own still arriving, so they don't count.
    nonisolated static func userTookOverBetweenSteps(secondsSinceLastPhysicalInput: Double, secondsSinceLastStep: Double) -> Bool {
        let ownEventsSettlingSeconds = 0.25
        return secondsSinceLastPhysicalInput < secondsSinceLastStep - ownEventsSettlingSeconds
    }

    /// The same, read from the system now.
    private func userTookOverSinceLastComputerUseStep() -> Bool {
        guard let computerUseRunLastStepEndedAt, let anyInputEventType = CGEventType(rawValue: ~0) else { return false }
        let secondsSinceLastPhysicalInput = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInputEventType)
        return Self.userTookOverBetweenSteps(
            secondsSinceLastPhysicalInput: secondsSinceLastPhysicalInput,
            secondsSinceLastStep: Date().timeIntervalSince(computerUseRunLastStepEndedAt)
        )
    }

    /// One action of a multi-step run, resolved against the screen as it is
    /// now and judged like any other: the user's own step ends the run; an
    /// action ConsentPolicy flags, the first step (when every action needs
    /// a yes), and a step into an app the user hasn't okayed wait for the
    /// card; then it's previewed with the pointer and fired, stoppable with
    /// Esc or by touching the mouse or keyboard.
    func performActionInComputerUseRun(
        _ action: CompanionScreenAction,
        screenCapture: CompanionScreenCapture,
        userUtterance: String,
        turnToken: ScreenActionTurnToken,
        runApproval: ComputerUseRunApproval,
        stepDescription: String
    ) async -> ComputerUseStepPerformance {
        // How long the card waited for the user, returned with every
        // outcome (the run's time budget leaves it out).
        var approvalWaitSeconds: TimeInterval = 0
        var askedForApproval = false
        var resolvedTargetScreenshotPixel: CGPoint?
        func performance(_ outcome: ComputerUseActionOutcome, receipt: ComputerUseStepReceipt? = nil) -> ComputerUseStepPerformance {
            ComputerUseStepPerformance(
                outcome: outcome,
                receipt: receipt,
                approvalWaitSeconds: approvalWaitSeconds,
                askedForApproval: askedForApproval,
                resolvedTargetScreenshotPixel: resolvedTargetScreenshotPixel
            )
        }
        // Asleep, locked or another user's session: refused as the user's
        // step with the reason, so the sub-task ends and the Elf tells them.
        func refusalForUnavailableScreen(
            _ unavailability: ComputerUseScreenUnavailability,
            resolvedAction: ResolvedScreenAction?
        ) -> ComputerUseStepPerformance {
            recordAuditEntryForUnavailableScreen(
                action: action,
                resolvedAction: resolvedAction,
                approvalProvenance: runApproval.approvalProvenance,
                unavailability: unavailability
            )
            var refusal = performance(.handedToUser(reason: unavailability.reason))
            refusal.screenUnavailability = unavailability
            return refusal
        }

        // Checked first: after an unlock, the password the user typed must
        // never read as them taking over, and nothing fires on a lock screen.
        if let unavailability = currentScreenUnavailability() {
            return refusalForUnavailableScreen(unavailability, resolvedAction: nil)
        }
        guard isActionModeEnabled else {
            return performance(.handedToUser(reason: "acting on the screen is switched off."))
        }
        guard turnToken == currentTurnToken else { return performance(.stoppedByUser) }
        guard hasAccessibilityPermission?() == true else {
            return performance(.handedToUser(reason: "i'd need accessibility permission to actually do that. you can turn it on from my menu bar panel."))
        }
        // Calls in the same round can run before the click has activated
        // the other app. Give that transfer time before looking up focus.
        if let settleDelay = keyboardFocusSettleDelay(for: action, after: computerUseRunLastFocusChangingStepEndedAt) {
            do {
                try await waitInComputerUseRun(seconds: settleDelay)
            } catch let unavailable as ComputerUseScreenUnavailableError {
                return refusalForUnavailableScreen(unavailable.unavailability, resolvedAction: nil)
            } catch {
                return performance(.stoppedByUser)
            }
            guard turnToken == currentTurnToken, !Task.isCancelled else { return performance(.stoppedByUser) }
        }
        // The user moving the mouse or typing while the model was thinking
        // means they've taken over, just like during a step.
        if userTookOverSinceLastComputerUseStep() {
            speakUnlessScreenWorkIsQuiet("okay, you've got it.")
            return performance(.stoppedByUser)
        }

        let screenCaptures = [screenCapture]
        var resolvedAction = await resolveSingleAction(action, screenCaptures: screenCaptures, userUtterance: userUtterance)
        resolvedTargetScreenshotPixel = resolvedAction.appKitTargetPoint.map { screenCapture.screenshotPixel(fromAppKitGlobalPoint: $0) }
        guard turnToken == currentTurnToken, !Task.isCancelled else { return performance(.stoppedByUser) }

        if case let .usersStep(reason) = resolvedAction.consentDecision {
            previewTarget(of: resolvedAction)
            recordAuditEntry(for: resolvedAction, approvalProvenance: runApproval.approvalProvenance, outcome: .handedToUser)
            return performance(.handedToUser(reason: reason))
        }

        let targetApplicationBundleIdentifier = resolvedAction.openedApplicationBundleIdentifier
            ?? resolvedAction.targetElementFacts?.owningApplicationBundleIdentifier
            ?? resolvedAction.frontmostApplicationBundleIdentifier
        // A drag into another app (onto the Dock's Trash, say) leaves too.
        let dropApplicationBundleIdentifier = resolvedAction.dragDropTargetElementFacts?.owningApplicationBundleIdentifier
        let stepLeavesApprovedApplications = runApproval.isApproved
            && (!runApproval.coversApplication(targetApplicationBundleIdentifier) || !runApproval.coversApplication(dropApplicationBundleIdentifier))
        let needsApproval = executionMode.stepNeedsApproval(
            requiresExplicitConfirmation: resolvedAction.requiresExplicitConfirmation,
            isRunApproved: runApproval.isApproved,
            asksBeforeFirstStep: runApproval.asksBeforeFirstStep,
            stepLeavesApprovedApplications: stepLeavesApprovedApplications
        )
        let isBackgroundTaskFirstStep = !runApproval.isApproved && runApproval.asksBeforeFirstStep
        let provenanceWithoutAsking: ScreenActionApprovalProvenance = executionMode == .allowEverythingWithoutAsking
            ? .allowedEverythingWithoutAsking
            : .autoFireMode

        if needsApproval {
            askedForApproval = true
            let approvalRequestedAt = Date()
            let approvalProvenance = await requestApprovalInComputerUseRun(
                for: resolvedAction,
                screenCaptures: screenCaptures,
                userUtterance: userUtterance,
                spokenIntroduction: stepLeavesApprovedApplications ? "this next step is in another app. " : nil,
                isBackgroundTaskFirstStep: isBackgroundTaskFirstStep
            )
            approvalWaitSeconds = Date().timeIntervalSince(approvalRequestedAt)
            // The card was dropped because the Mac slept or locked.
            if let screenUnavailability {
                return refusalForUnavailableScreen(screenUnavailability, resolvedAction: resolvedAction)
            }
            guard let approvalProvenance else { return performance(.declinedByUser) }
            guard turnToken == currentTurnToken, !Task.isCancelled else { return performance(.stoppedByUser) }
            runApproval.recordApproval(approvalProvenance, applicationBundleIdentifier: targetApplicationBundleIdentifier)
            runApproval.recordApproval(approvalProvenance, applicationBundleIdentifier: dropApplicationBundleIdentifier)
            // Clicking Confirm or holding push-to-talk to answer isn't taking over.
            if computerUseRunLastStepEndedAt != nil {
                computerUseRunLastStepEndedAt = Date()
            }

            // Approval is bound to what was shown: the target is checked
            // again now, since waiting for an answer takes time.
            let freshlyResolvedAction = await resolveSingleAction(action, screenCaptures: screenCaptures, userUtterance: userUtterance)
            guard freshlyResolvedAction.targetsSameElement(as: resolvedAction) else {
                recordAuditEntry(for: freshlyResolvedAction, approvalProvenance: approvalProvenance, outcome: .screenChanged)
                return performance(.notPerformed(reason: "the screen changed while waiting for the user's okay, so nothing was done. take a new screenshot."))
            }
            if case let .usersStep(reason) = freshlyResolvedAction.consentDecision {
                recordAuditEntry(for: freshlyResolvedAction, approvalProvenance: approvalProvenance, outcome: .handedToUser)
                return performance(.handedToUser(reason: reason))
            }
            resolvedAction = freshlyResolvedAction
            resolvedTargetScreenshotPixel = resolvedAction.appKitTargetPoint.map { screenCapture.screenshotPixel(fromAppKitGlobalPoint: $0) }
        } else if !runApproval.isApproved {
            // Firing without a card: the standing "do it without asking" mode.
            runApproval.recordApproval(provenanceWithoutAsking, applicationBundleIdentifier: targetApplicationBundleIdentifier)
        } else {
            runApproval.recordApproval(runApproval.approvalProvenance ?? provenanceWithoutAsking, applicationBundleIdentifier: targetApplicationBundleIdentifier)
        }

        // The action log says who allowed this step. With "allow
        // everything" on, a step nobody was asked about says so, even in a
        // run the user okayed earlier.
        let firedStepApprovalProvenance: ScreenActionApprovalProvenance
        if !needsApproval && executionMode == .allowEverythingWithoutAsking {
            firedStepApprovalProvenance = .allowedEverythingWithoutAsking
        } else {
            firedStepApprovalProvenance = runApproval.approvalProvenance ?? provenanceWithoutAsking
        }

        let firedStep = await fireActionInComputerUseRun(
            resolvedAction,
            approvalProvenance: firedStepApprovalProvenance,
            stepDescription: stepDescription,
            turnToken: turnToken
        )
        var firedStepPerformance = performance(firedStep.outcome, receipt: firedStep.receipt)
        if case .handedToUser = firedStep.outcome {
            firedStepPerformance.screenUnavailability = screenUnavailability
        }
        return firedStepPerformance
    }

    /// What a fired step hit, from the action as it was resolved when it
    /// fired: the element's role and (cleaned, cut, numbers hidden when
    /// masking is on) title, the app and the web page. Typed text is only
    /// ever its length.
    static func stepReceipt(
        for firedAction: ResolvedScreenAction,
        hidesPersonalNumbers: Bool = ScreenshotSensitiveContentMasker.isEnabled
    ) -> ComputerUseStepReceipt {
        let targetElementFacts = firedAction.targetElementFacts
        let actionDescription: String
        if case let .type(typedText) = firedAction.action.withoutModifierKeys {
            actionDescription = "type \(typedText.count) characters"
        } else {
            let cleanedTitle = targetElementFacts?.title
                .map { AccessibilitySnapshotFormatter.cleanedScreenText($0, hidesPersonalNumbers: hidesPersonalNumbers) }
                .flatMap { $0.isEmpty ? nil : $0 }
            actionDescription = ResolvedScreenAction.description(
                of: firedAction.action,
                targetName: cleanedTitle.map { "“\($0)”" }
            )
        }
        let applicationBundleIdentifier = firedAction.openedApplicationBundleIdentifier
            ?? targetElementFacts?.owningApplicationBundleIdentifier
            ?? firedAction.frontmostApplicationBundleIdentifier
        let webPageHost = targetElementFacts?.webPageHost
            .map { AccessibilitySnapshotFormatter.cleanedScreenText($0, hidesPersonalNumbers: false) }
            .flatMap { $0.isEmpty ? nil : $0 }
        return ComputerUseStepReceipt(
            actionDescription: actionDescription,
            targetRoleName: AccessibilitySnapshotFormatter.readableRoleName(
                role: targetElementFacts?.role,
                subrole: targetElementFacts?.subrole,
                isSecureTextField: targetElementFacts?.isSecureTextField ?? false
            ),
            applicationName: applicationBundleIdentifier.map { ScreenCapturePrivacyBlocklist.displayName(forBundleIdentifier: $0) },
            applicationBundleIdentifier: applicationBundleIdentifier,
            webPageHost: webPageHost,
            kitTarget: KitRecordedTarget(elementFacts: targetElementFacts, applicationBundleIdentifier: applicationBundleIdentifier),
            kitDropTarget: firedAction.dragDropTargetElementFacts.map {
                KitRecordedTarget(elementFacts: $0, applicationBundleIdentifier: $0.owningApplicationBundleIdentifier ?? applicationBundleIdentifier)
            },
            kitDragOffset: {
                guard let dragStartPoint = firedAction.coreGraphicsTargetPoint, let dragEndPoint = firedAction.coreGraphicsDragEndPoint else { return nil }
                return CGSize(width: dragEndPoint.x - dragStartPoint.x, height: dragEndPoint.y - dragStartPoint.y)
            }()
        )
    }

    /// Shows the consent card for one run step and waits for the answer:
    /// the provenance of a yes, or nil for no, a timeout, a newer turn or
    /// the run being cancelled. Internal, not private, only so tests can
    /// drive it: it skips the checks `performActionInComputerUseRun` makes.
    func requestApprovalInComputerUseRun(
        for resolvedAction: ResolvedScreenAction,
        screenCaptures: [CompanionScreenCapture],
        userUtterance: String,
        spokenIntroduction: String?,
        isBackgroundTaskFirstStep: Bool
    ) async -> ScreenActionApprovalProvenance? {
        guard !Task.isCancelled else { return nil }
        // An older card (a run can't have two) is dropped first.
        cancelPendingActions(speakDenial: false)
        defer {
            // With marks off nothing else clears the card's pointer until the
            // run ends, so it would sit on this target through later steps.
            if !showsMarksWhileActing() {
                emitCompanionEvent?(.actionPreviewDismissed)
            }
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pendingRunApprovalContinuation = continuation
                armPendingConsent(
                    resolvedActions: [resolvedAction],
                    screenCaptures: screenCaptures,
                    userUtterance: userUtterance,
                    spokenIntroduction: spokenIntroduction,
                    isBackgroundTaskFirstStep: isBackgroundTaskFirstStep
                )
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelPendingActions(speakDenial: false)
            }
        }
    }

    /// Previews and fires one approved run step with the stop monitor on.
    private func fireActionInComputerUseRun(
        _ resolvedAction: ResolvedScreenAction,
        approvalProvenance: ScreenActionApprovalProvenance,
        stepDescription: String,
        turnToken: ScreenActionTurnToken
    ) async -> (outcome: ComputerUseActionOutcome, receipt: ComputerUseStepReceipt?) {
        // A newer turn may have started during the Accessibility lookups.
        guard turnToken == currentTurnToken, !Task.isCancelled else { return (.stoppedByUser, nil) }
        isStopRequested = false
        isRunningActions = true
        isFiringComputerUseRunStep = true
        emitCompanionEvent?(.actionsStarted(summary: stepDescription))
        userInterruptionMonitor.onEscapePressed = { [weak self] in
            self?.handleEscapeWhileActing()
        }
        userInterruptionMonitor.onUserTookControl = { [weak self] in
            self?.stopRunningActions(spokenReason: "okay, you've got it.")
        }
        userInterruptionMonitor.start(mode: .stopActionsOnEscapeOrUserInput)
        defer {
            userInterruptionMonitor.stop()
            isRunningActions = false
            isFiringComputerUseRunStep = false
            computerUseRunLastStepEndedAt = Date()
        }

        await previewTargetBeforeFiring(of: resolvedAction)
        // The last check before any event is posted.
        if let unavailability = currentScreenUnavailability() {
            recordAuditEntryForUnavailableScreen(
                action: resolvedAction.action,
                resolvedAction: resolvedAction,
                approvalProvenance: approvalProvenance,
                unavailability: unavailability
            )
            return (.handedToUser(reason: unavailability.reason), nil)
        }
        if isStopRequested || Task.isCancelled || turnToken != currentTurnToken {
            recordAuditEntry(for: resolvedAction, approvalProvenance: approvalProvenance, outcome: .stoppedByUser)
            return (.stoppedByUser, nil)
        }

        let delivery = await perform(resolvedAction)
        // Stopped partway because the Mac slept or locked.
        if isStopRequested, let screenUnavailability {
            recordAuditEntryForUnavailableScreen(
                action: resolvedAction.action,
                resolvedAction: resolvedAction,
                approvalProvenance: approvalProvenance,
                unavailability: screenUnavailability
            )
            return (.handedToUser(reason: screenUnavailability.reason), nil)
        }
        if isStopRequested {
            // The stop landed after the events may already have been posted,
            // so the model is told it may have happened, never "not executed".
            recordAuditEntry(for: resolvedAction, approvalProvenance: approvalProvenance, outcome: .stoppedWhileFiring)
            return (.stoppedWhileFiring, nil)
        }
        if case let .refusedOwnWindow(reason, partiallyTyped) = delivery {
            recordAuditEntry(
                for: resolvedAction,
                approvalProvenance: approvalProvenance,
                outcome: partiallyTyped ? .stoppedWhileFiring : .handedToUser
            )
            if partiallyTyped {
                speak?(reason)
                return (.stoppedWhileFiring, nil)
            }
            return (.handedToUser(reason: reason), nil)
        }
        let didPerformAction = delivery == .performed
        recordAuditEntry(
            for: resolvedAction,
            approvalProvenance: approvalProvenance,
            outcome: didPerformAction ? .performed : .notPerformed
        )
        guard didPerformAction else {
            // Typed text only as its length: the reason is kept in the run's
            // record and trace, not only told to the model.
            return (.notPerformed(reason: "\(ComputerUseAuditEntry.summaryWithoutTypedText(of: resolvedAction)) didn't go through."), nil)
        }
        if Self.canChangeKeyboardFocus(resolvedAction.action) {
            computerUseRunLastFocusChangingStepEndedAt = Date()
        }
        return (.performed, Self.stepReceipt(for: resolvedAction))
    }

    // MARK: - Resolution

    private func resolve(
        _ actions: [CompanionScreenAction],
        screenCaptures: [CompanionScreenCapture],
        userUtterance: String
    ) async -> [ResolvedScreenAction] {
        var resolvedActions: [ResolvedScreenAction] = []
        for action in actions {
            resolvedActions.append(await resolveSingleAction(action, screenCaptures: screenCaptures, userUtterance: userUtterance))
        }
        return resolvedActions
    }

    /// Resolves one action against the screen as it is right now: where it
    /// lands, which real element is there (or has keyboard focus, for
    /// keystrokes), which app is in front, and how much consent it needs.
    func resolveSingleAction(
        _ action: CompanionScreenAction,
        screenCaptures: [CompanionScreenCapture],
        userUtterance: String,
        readElementFacts: @MainActor (CGPoint?) async -> AccessibilityElementFacts? = { coreGraphicsPoint in
            if let coreGraphicsPoint {
                return await AccessibilityElementLocator.elementFacts(atCoreGraphicsGlobalPoint: coreGraphicsPoint)
            }
            return await AccessibilityElementLocator.focusedElementFacts()
        },
        frontmostApplicationBundleIdentifier: String? = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    ) async -> ResolvedScreenAction {
        var coreGraphicsTargetPoint: CGPoint?
        var appKitTargetPoint: CGPoint?
        var displayFrame: CGRect?
        var targetElementFacts: AccessibilityElementFacts?
        var coreGraphicsDragEndPoint: CGPoint?
        var dragDropTargetElementFacts: AccessibilityElementFacts?
        if case let .drag(_, toScreenshotPixel, screenNumber) = action.withoutModifierKeys,
           let dragEndCapture = CompanionScreenCapture.targetCapture(screenNumber: screenNumber, in: screenCaptures) {
            let dragEndPoint = dragEndCapture.coreGraphicsGlobalPoint(fromScreenshotPixel: toScreenshotPixel)
            coreGraphicsDragEndPoint = dragEndPoint
            dragDropTargetElementFacts = await readElementFacts(dragEndPoint)
        }

        if let actionTarget = Self.targetScreenshotPixel(of: action),
           let targetCapture = CompanionScreenCapture.targetCapture(screenNumber: actionTarget.screenNumber, in: screenCaptures) {
            let modelCoreGraphicsPoint = targetCapture.coreGraphicsGlobalPoint(fromScreenshotPixel: actionTarget.screenshotPixel)
            targetElementFacts = await readElementFacts(modelCoreGraphicsPoint)
            let resolvedCoreGraphicsPoint = Self.snappedClickPoint(
                for: action,
                modelCoreGraphicsPoint: modelCoreGraphicsPoint,
                targetElementFacts: targetElementFacts,
                displayBounds: CGDisplayBounds(targetCapture.displayID)
            ) ?? modelCoreGraphicsPoint
            coreGraphicsTargetPoint = resolvedCoreGraphicsPoint
            appKitTargetPoint = GlobalCoordinateSpaceConversion.appKitPoint(fromCoreGraphicsGlobalPoint: resolvedCoreGraphicsPoint)
            displayFrame = targetCapture.displayFrame
        } else if Self.isKeystrokeAction(action) {
            // Typed text and key presses land in the focused element, so
            // that's the element consent judges (password field, web page, app).
            targetElementFacts = await readElementFacts(nil)
        }

        // Opening an app or a website works in that app (or the browser).
        var openedApplicationBundleIdentifier: String?
        var openedWebsiteHost: String?
        switch action {
        case let .openApplication(name):
            openedApplicationBundleIdentifier = ApplicationLocator.bundleIdentifier(ofApplicationNamed: name)
        case let .openWebsite(url):
            openedApplicationBundleIdentifier = ApplicationLocator.browserBundleIdentifier(
                for: url,
                frontmostApplicationBundleIdentifier: frontmostApplicationBundleIdentifier
            )
            openedWebsiteHost = url.host
        default:
            break
        }

        let screenCapturePrivacyBlocklist = ScreenCapturePrivacyBlocklist.shared
        let isOpenStep = openedApplicationBundleIdentifier != nil || openedWebsiteHost != nil
        // An open step works in the app it opens, not the one in front.
        let isTargetApplicationPrivacyBlocked = isOpenStep
            ? screenCapturePrivacyBlocklist.isBlocked(bundleIdentifier: openedApplicationBundleIdentifier)
            : screenCapturePrivacyBlocklist.isBlocked(bundleIdentifier: targetElementFacts?.owningApplicationBundleIdentifier)
                || screenCapturePrivacyBlocklist.isBlocked(bundleIdentifier: frontmostApplicationBundleIdentifier)

        let consentContext = ScreenActionConsentContext(
            action: action,
            targetElementFacts: targetElementFacts,
            frontmostApplicationBundleIdentifier: isOpenStep ? openedApplicationBundleIdentifier : frontmostApplicationBundleIdentifier,
            isTargetApplicationPrivacyBlocked: isTargetApplicationPrivacyBlocked,
            userUtterance: userUtterance,
            isSecureEventInputActive: IsSecureEventInputEnabled(),
            dragDropTargetElementFacts: dragDropTargetElementFacts,
            isTargetWebsitePrivate: PrivateWebsiteList.shared.isPrivate(host: targetElementFacts?.webPageHost)
                || PrivateWebsiteList.shared.isPrivate(host: dragDropTargetElementFacts?.webPageHost)
                || PrivateWebsiteList.shared.isPrivate(host: openedWebsiteHost)
        )
        let consentJudgement = consentDecisionAndConsequentialEffect(
            for: consentContext,
            appKitTargetPoint: appKitTargetPoint,
            coreGraphicsDragEndPoint: coreGraphicsDragEndPoint
        )

        return ResolvedScreenAction(
            action: action,
            coreGraphicsTargetPoint: coreGraphicsTargetPoint,
            appKitTargetPoint: appKitTargetPoint,
            displayFrame: displayFrame,
            targetElementFacts: targetElementFacts,
            frontmostApplicationBundleIdentifier: frontmostApplicationBundleIdentifier,
            consentDecision: consentJudgement.consentDecision,
            consequentialEffect: consentJudgement.consequentialEffect,
            coreGraphicsDragEndPoint: coreGraphicsDragEndPoint,
            dragDropTargetElementFacts: dragDropTargetElementFacts,
            openedApplicationBundleIdentifier: openedApplicationBundleIdentifier
        )
    }

    // MARK: - elfhub's own window

    nonisolated static let ownWindowCoversTargetReason = "my own window is covering that spot, so i can't click there. move it aside and say continue."
    nonisolated static let ownWindowHasKeyboardReason = "my own window has the keyboard, so what i type would go into elfhub. click where it should go and say continue."

    /// Whether keys would go to elfhub: it is the frontmost app, or one of its non-activating panels is key. Replaced in tests.
    var ownWindowHasKeyboardFocus: () -> Bool = {
        NSApp.keyWindow != nil
            || NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
    }

    /// Whether a window of elfhub's that takes mouse events is the top window at the point. Replaced in tests.
    var ownWindowWouldReceivePointerEvent: (_ appKitGlobalPoint: CGPoint) -> Bool = { appKitGlobalPoint in
        ScreenActionCoordinator.defaultOwnWindowWouldReceivePointerEvent(atAppKitGlobalPoint: appKitGlobalPoint)
    }

    static func defaultOwnWindowWouldReceivePointerEvent(
        atAppKitGlobalPoint appKitGlobalPoint: CGPoint,
        windowNumberAtPoint: (CGPoint, Int) -> Int = { appKitGlobalPoint, belowWindowNumber in
            NSWindow.windowNumber(at: appKitGlobalPoint, belowWindowWithWindowNumber: belowWindowNumber)
        },
        ownWindowIgnoresMouseEvents: (Int) -> Bool? = { windowNumber in
            NSApp.window(withWindowNumber: windowNumber)?.ignoresMouseEvents
        }
    ) -> Bool {
        var belowWindowNumber = 0
        while true {
            let windowNumber = windowNumberAtPoint(appKitGlobalPoint, belowWindowNumber)
            // Only elfhub's own windows are found by number.
            guard windowNumber > 0, windowNumber != belowWindowNumber,
                  let ignoresMouseEvents = ownWindowIgnoresMouseEvents(windowNumber) else { return false }
            if !ignoresMouseEvents { return true }
            // If the window server returned the overlay, keep looking under it.
            belowWindowNumber = windowNumber
        }
    }

    func keyboardFocusSettleDelay(
        for action: CompanionScreenAction,
        after focusChangingStepEndedAt: Date?,
        now: Date = Date()
    ) -> TimeInterval? {
        guard Self.isKeystrokeAction(action), let focusChangingStepEndedAt else { return nil }
        let elapsed = max(0, now.timeIntervalSince(focusChangingStepEndedAt))
        let remaining = ComputerUseLiveScreen.firstSettleDelaySeconds - elapsed
        guard remaining > 0, ownWindowHasKeyboardFocus() else { return nil }
        return remaining
    }

    private static func canChangeKeyboardFocus(_ action: CompanionScreenAction) -> Bool {
        switch action.withoutModifierKeys {
        case .click, .doubleClick, .tripleClick, .rightClick, .drag, .openApplication, .openWebsite:
            return true
        default:
            return false
        }
    }

    /// The reason a pointer step is the user's, or nil. A pointer move touches nothing and is never held back.
    /// Typing and keys are the user's while elfhub has the keyboard, wherever the pointer is.
    nonisolated static func usersStepReasonForOwnWindow(
        action: CompanionScreenAction,
        ownWindowIsAtTargetPoint: Bool,
        ownWindowIsAtDragEndPoint: Bool,
        ownWindowHasKeyboardFocus: Bool
    ) -> String? {
        switch action {
        case .click, .doubleClick, .tripleClick, .rightClick, .scroll:
            return ownWindowIsAtTargetPoint ? ownWindowCoversTargetReason : nil
        // A drag picks up where it starts and drops where it lets go.
        case .drag:
            return ownWindowIsAtTargetPoint || ownWindowIsAtDragEndPoint ? ownWindowCoversTargetReason : nil
        case .type, .key:
            return ownWindowHasKeyboardFocus ? ownWindowHasKeyboardReason : nil
        // Opening an app or a website has no point to land on.
        case .moveMouse, .openApplication, .openWebsite:
            return nil
        // Keys held don't change where a step lands: judged like the step
        // itself. Unwrapped here rather than with withoutModifierKeys, which
        // is main-actor isolated and this function is not.
        case let .withModifierKeys(_, innerAction):
            return usersStepReasonForOwnWindow(
                action: innerAction,
                ownWindowIsAtTargetPoint: ownWindowIsAtTargetPoint,
                ownWindowIsAtDragEndPoint: ownWindowIsAtDragEndPoint,
                ownWindowHasKeyboardFocus: ownWindowHasKeyboardFocus
            )
        }
    }

    /// The consent a resolved step needs, and its consequential effect. A
    /// step that would land on elfhub's own window, or type while elfhub has
    /// the keyboard, is the user's step: Accessibility gives no facts for
    /// elfhub's own UI (AccessibilityElementLocator leaves it out), so
    /// ConsentPolicy would judge it blind. Anything else is ConsentPolicy's.
    func consentDecisionAndConsequentialEffect(
        for consentContext: ScreenActionConsentContext,
        appKitTargetPoint: CGPoint?,
        coreGraphicsDragEndPoint: CGPoint?
    ) -> (consentDecision: ScreenActionConsentDecision, consequentialEffect: ConsentSensitiveEffect?) {
        if let ownWindowReason = ownWindowUsersStepReason(
            for: consentContext.action,
            appKitTargetPoint: appKitTargetPoint,
            coreGraphicsDragEndPoint: coreGraphicsDragEndPoint
        ) {
            return (.usersStep(reason: ownWindowReason), nil)
        }
        return (ConsentPolicy.evaluate(consentContext), ConsentPolicy.consequentialEffect(of: consentContext))
    }

    func ownWindowReasonForActionAboutToFire(_ resolvedAction: ResolvedScreenAction) -> String? {
        ownWindowUsersStepReason(
            for: resolvedAction.action,
            appKitTargetPoint: resolvedAction.appKitTargetPoint,
            coreGraphicsDragEndPoint: resolvedAction.coreGraphicsDragEndPoint
        )
    }

    private func ownWindowUsersStepReason(
        for action: CompanionScreenAction,
        appKitTargetPoint: CGPoint?,
        coreGraphicsDragEndPoint: CGPoint?
    ) -> String? {
        let ownWindowIsAtTargetPoint = appKitTargetPoint.map { ownWindowWouldReceivePointerEvent($0) } ?? false
        let ownWindowIsAtDragEndPoint = coreGraphicsDragEndPoint.map { dragEndPoint in
            ownWindowWouldReceivePointerEvent(GlobalCoordinateSpaceConversion.appKitPoint(fromCoreGraphicsGlobalPoint: dragEndPoint))
        } ?? false
        return Self.usersStepReasonForOwnWindow(
            action: action,
            ownWindowIsAtTargetPoint: ownWindowIsAtTargetPoint,
            ownWindowIsAtDragEndPoint: ownWindowIsAtDragEndPoint,
            ownWindowHasKeyboardFocus: Self.isKeystrokeAction(action) && ownWindowHasKeyboardFocus()
        )
    }

    private static func isKeystrokeAction(_ action: CompanionScreenAction) -> Bool {
        switch action {
        case .type, .key: return true
        case .click, .doubleClick, .scroll, .rightClick, .tripleClick, .drag, .moveMouse, .openApplication, .openWebsite: return false
        case let .withModifierKeys(_, innerAction): return isKeystrokeAction(innerAction)
        }
    }

    private static func targetScreenshotPixel(of action: CompanionScreenAction) -> (screenshotPixel: CGPoint, screenNumber: Int?)? {
        switch action {
        case let .click(screenshotPixel, _, screenNumber),
             let .doubleClick(screenshotPixel, _, screenNumber),
             let .scroll(screenshotPixel, _, screenNumber, _),
             let .rightClick(screenshotPixel, _, screenNumber),
             let .tripleClick(screenshotPixel, _, screenNumber),
             let .moveMouse(screenshotPixel, screenNumber):
            return (screenshotPixel, screenNumber)
        // A drag is judged by where it starts: that's what it picks up.
        case let .drag(fromScreenshotPixel, _, screenNumber):
            return (fromScreenshotPixel, screenNumber)
        case .type, .key, .openApplication, .openWebsite:
            return nil
        case let .withModifierKeys(_, innerAction):
            return targetScreenshotPixel(of: innerAction)
        }
    }

    /// Clicks snap to the center of the real control they fall inside; scrolls
    /// never snap (where you scroll inside a list doesn't need to be precise).
    private static func snappedClickPoint(
        for action: CompanionScreenAction,
        modelCoreGraphicsPoint: CGPoint,
        targetElementFacts: AccessibilityElementFacts?,
        displayBounds: CGRect
    ) -> CGPoint? {
        switch action.withoutModifierKeys {
        case .click, .doubleClick, .rightClick, .tripleClick:
            guard let targetElementFacts,
                  let elementFrame = targetElementFacts.frameInCoreGraphicsGlobalCoordinates,
                  AccessibilitySnapping.isElementUsableForSnapping(
                      elementFrame: elementFrame,
                      role: targetElementFacts.role,
                      displayBounds: displayBounds
                  ) else { return nil }
            return AccessibilitySnapping.snappedTargetPoint(
                modelPoint: modelCoreGraphicsPoint,
                elementFrame: elementFrame,
                role: targetElementFacts.role
            )
        default:
            return nil
        }
    }

    // MARK: - Preview & summaries

    /// The pointer lands on the target and rests a moment before a step
    /// fires, so the user sees where it will land. Skipped when the user has
    /// marks switched off while acting; approval cards and the user's own
    /// steps preview through `previewTarget` directly and are not affected.
    func previewTargetBeforeFiring(of resolvedAction: ResolvedScreenAction) async {
        guard resolvedAction.appKitTargetPoint != nil, showsMarksWhileActing() else { return }
        previewTarget(of: resolvedAction)
        try? await Task.sleep(nanoseconds: Self.previewBeforeFiringNanoseconds)
    }

    private func previewTarget(of resolvedAction: ResolvedScreenAction) {
        guard let appKitTargetPoint = resolvedAction.appKitTargetPoint,
              let displayFrame = resolvedAction.displayFrame else { return }
        let highlightedElementFrame = resolvedAction.targetElementFacts?.frameInCoreGraphicsGlobalCoordinates
            .flatMap { elementFrame -> CGRect? in
                let displayBounds = CGRect(origin: .zero, size: displayFrame.size)
                guard AccessibilitySnapping.isElementUsableForSnapping(
                    elementFrame: elementFrame,
                    role: resolvedAction.targetElementFacts?.role,
                    displayBounds: displayBounds
                ) else { return nil }
                return GlobalCoordinateSpaceConversion.appKitRect(fromCoreGraphicsGlobalRect: elementFrame)
            }
        emitCompanionEvent?(.actionPreviewed(PlacedPointer(
            appKitGlobalPoint: appKitTargetPoint,
            displayFrame: displayFrame,
            label: resolvedAction.targetElementFacts?.title ?? Self.modelLabel(of: resolvedAction.action),
            highlightedElementFrame: highlightedElementFrame
        )))
    }

    private static func modelLabel(of action: CompanionScreenAction) -> String? {
        switch action {
        case let .click(_, label, _), let .doubleClick(_, label, _),
             let .rightClick(_, label, _), let .tripleClick(_, label, _):
            return label
        case .scroll:
            return "scroll here"
        case .drag:
            return "drag from here"
        case .moveMouse:
            return "pointer"
        case .type, .key, .openApplication, .openWebsite:
            return nil
        case let .withModifierKeys(_, innerAction):
            return modelLabel(of: innerAction)
        }
    }

    private func summarize(_ resolvedActions: [ResolvedScreenAction]) -> String {
        resolvedActions.map { $0.humanReadableDescription }.joined(separator: ", then ")
    }

    // MARK: - Action log

    private func recordAuditEntry(
        for resolvedAction: ResolvedScreenAction,
        approvalProvenance: ScreenActionApprovalProvenance?,
        outcome: ComputerUseAuditOutcome
    ) {
        ComputerUseAuditLog.shared.record(ComputerUseAuditEntry(
            resolvedAction: resolvedAction,
            approvalProvenance: approvalProvenance,
            outcome: outcome
        ))
    }

    /// A step refused because the Mac slept, the screen locked or the user
    /// switched away: logged as the user's step with that reason. Before
    /// the step was resolved, only the action itself is known.
    private func recordAuditEntryForUnavailableScreen(
        action: CompanionScreenAction,
        resolvedAction: ResolvedScreenAction?,
        approvalProvenance: ScreenActionApprovalProvenance?,
        unavailability: ComputerUseScreenUnavailability
    ) {
        let refusedAction = ResolvedScreenAction(
            action: resolvedAction?.action ?? action,
            coreGraphicsTargetPoint: resolvedAction?.coreGraphicsTargetPoint,
            appKitTargetPoint: resolvedAction?.appKitTargetPoint,
            displayFrame: resolvedAction?.displayFrame,
            targetElementFacts: resolvedAction?.targetElementFacts,
            frontmostApplicationBundleIdentifier: resolvedAction?.frontmostApplicationBundleIdentifier,
            consentDecision: .usersStep(reason: unavailability.reason),
            consequentialEffect: resolvedAction?.consequentialEffect,
            coreGraphicsDragEndPoint: resolvedAction?.coreGraphicsDragEndPoint,
            dragDropTargetElementFacts: resolvedAction?.dragDropTargetElementFacts,
            openedApplicationBundleIdentifier: resolvedAction?.openedApplicationBundleIdentifier
        )
        recordAuditEntry(for: refusedAction, approvalProvenance: approvalProvenance, outcome: .handedToUser)
    }
}
