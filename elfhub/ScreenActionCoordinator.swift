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
    ///   - asksInEveryMode: a quit, lock, log out or app switch the user's
    ///     words didn't name (ConsentPolicy.systemCommand): it asks even
    ///     with "allow everything" on.
    func stepNeedsApproval(
        requiresExplicitConfirmation: Bool,
        isRunApproved: Bool,
        asksBeforeFirstStep: Bool,
        stepLeavesApprovedApplications: Bool,
        asksInEveryMode: Bool = false
    ) -> Bool {
        let backgroundTaskFirstStep = !isRunApproved && asksBeforeFirstStep
        switch self {
        case .allowEverythingWithoutAsking:
            return backgroundTaskFirstStep || asksInEveryMode
        case .autoFire:
            return requiresExplicitConfirmation || backgroundTaskFirstStep
        case .confirmEachAction:
            return requiresExplicitConfirmation || backgroundTaskFirstStep || !isRunApproved || stepLeavesApprovedApplications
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
    /// An effect the user chose "Always allow" for on an earlier card, in a
    /// turn that read no outside content (ElfEffectApprovalPolicy).
    case alwaysAllowedByUser
}

/// How the user's own mouse and keyboard stand during a run.
struct ComputerUseRunInputState: Equatable {
    /// The user used the mouse or keyboard during or between the run's
    /// element steps: they're working alongside it, in their own app.
    var userIsWorkingAlongside = false
    /// The user said "Go ahead" on the mouse card: pointer and key steps
    /// run as before until the next element step.
    var userHandedOverTheMouse = false
    /// The run's last fired step was an element step (press_control,
    /// set_text), which the user's input never stops.
    var lastStepWasElementStep = false

    enum InputVerdict: Equatable {
        /// Carry on (the user is working alongside, in their own app).
        case carryOn
        /// The user took over: the run pauses, as before.
        case userTookOver
    }

    /// The user's input arrived since the last step, before this one.
    /// Before an element step it means they work alongside (it never stops
    /// one); before a pointer or key step right after element steps, too
    /// (the mouse card asks next); otherwise it's taking over, as before.
    mutating func noteInputBeforeStep(isElementStep: Bool) -> InputVerdict {
        if isElementStep {
            userIsWorkingAlongside = true
            return .carryOn
        }
        if (lastStepWasElementStep || userIsWorkingAlongside) && !userHandedOverTheMouse {
            userIsWorkingAlongside = true
            return .carryOn
        }
        return .userTookOver
    }

    /// After a step fired. An element step ends a hand-over of the mouse.
    mutating func noteStepFired(isElementStep: Bool) {
        lastStepWasElementStep = isElementStep
        if isElementStep { userHandedOverTheMouse = false }
    }
}

/// Identifies one turn, so only the newest turn's actions may run.
typealias ScreenActionTurnToken = UUID

/// What happened to one action in a multi-step run.
enum ComputerUseActionOutcome: Equatable {
    case performed
    /// Not carried out, for a reason the model can work around (a key it
    /// couldn't press, the screen changed while waiting for the user).
    case notPerformed(reason: String)
    /// The user said no: the run ends.
    case declinedByUser
    /// The approval card went unanswered: the run pauses (it isn't a no).
    case approvalTimedOut
    /// Esc or a newer turn: the run ends.
    case stoppedByUser
    /// The user took the mouse or keyboard before the step fired: the run
    /// pauses, and "continue" carries it on.
    case userTookOver
    /// The same stop, but it came while the step was already being done (or
    /// right after): the click may have landed or the text be half typed.
    case stoppedWhileFiring
    /// The user's own step (a password, a private app), or acting isn't
    /// possible right now: the run ends and the reason is said.
    case handedToUser(reason: String)
    /// The step needs the mouse or keyboard while the user works alongside,
    /// and they said "Not now" or didn't answer the card: the run pauses,
    /// and "continue" carries it on.
    case waitingForTheMouse
    /// A high-impact step the user didn't approve on a card, held once for
    /// the screen agent to check (HighImpactStepCheck): nothing fired.
    case heldForCheck(effect: ConsentSensitiveEffect?)
    /// The user pressed push-to-talk to speak to the run while this step was
    /// being done: only the step stopped (the run goes on, and the model may
    /// do it again once it has read their words). `mayHavePartlyHappened`
    /// when events had already gone out (text half typed).
    case gaveWayToTheUsersWords(mayHavePartlyHappened: Bool)

    var endsTheRun: Bool {
        switch self {
        case .performed, .notPerformed, .heldForCheck, .gaveWayToTheUsersWords: return false
        case .declinedByUser, .approvalTimedOut, .stoppedByUser, .userTookOver, .stoppedWhileFiring, .handedToUser, .waitingForTheMouse:
            return true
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
    /// For a step held for a check: what it resolved to, so the same step
    /// sent again fires only while it still lands there.
    var heldStep: HighImpactHeldStep? = nil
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
    /// press_control / set_text: the control acted on through
    /// Accessibility (no pointer, no keys).
    var elementHandle: AccessibilityActionableElement? = nil
    /// browser_fill / browser_scroll_to: how the step is done through the
    /// browser extension once the gate allowed it (no pointer, no keys).
    var browserElementDelivery: (@MainActor () async -> BrowserElementStepDelivery)? = nil
    /// A menu path step: the item found at that path, when it was read.
    var chosenMenuItemFacts: AccessibilityElementFacts? = nil
    /// What the user allowed on the approval card for this step (a terminal
    /// line, a Save dialog's destination): checked again at the moment of
    /// delivery, and nothing is posted unless it's still exactly that (A2).
    var screenStepEffectAllowedOnItsCard: ScreenStepEffect? = nil
    /// A pointer step with no element read at its point: the app whose
    /// window is there (WindowOwnerAtPoint), for app levels.
    var windowOwnerBundleIdentifierAtTargetPoint: String? = nil
    /// The same for where a drag lets go.
    var windowOwnerBundleIdentifierAtDragEndPoint: String? = nil

    /// The quit, lock, log out, … this step would do, or nil.
    var systemCommand: SystemCommand? {
        ConsentPolicy.systemCommand(of: action, targetElementFacts: targetElementFacts, chosenMenuItemFacts: chosenMenuItemFacts)
    }

    /// Plain-English description for the consent card and narration. Prefers
    /// the real element's title over the model's label.
    // Not localized: also the action log's and the model's words for the step.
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
        case let .pressElement(_, listedTitle):
            return "press " + (targetName ?? listedTitle.map { "“\($0)”" } ?? "the control")
        case let .setElementText(_, text):
            return "fill " + (targetName ?? "the field") + " with \(text.count) characters"
        // The card shows the text, as typing's card does; what's kept (the
        // receipt, the action log, the trace) says only its length
        // (`descriptionWithoutTypedText`).
        case let .fillBrowserField(elementNumber, _, text):
            return "fill " + (targetName ?? "field \(elementNumber)") + " with \"\(text)\""
        case let .scrollBrowserElementIntoView(elementNumber, _):
            return "scroll " + (targetName ?? "element \(elementNumber)") + " into view"
        case let .withModifierKeys(modifierNames, innerAction):
            return modifierNames.joined(separator: "+") + "+" + description(of: innerAction, targetName: targetName)
        default:
            return action.humanReadableDescription
        }
    }

    /// `description(of:targetName:)` with a browser fill's text only as its
    /// length: for what's kept (the receipt, the action log, the trace).
    static func descriptionWithoutTypedText(of action: CompanionScreenAction, targetName: String?) -> String {
        if case let .fillBrowserField(elementNumber, _, text) = action {
            return "fill " + (targetName ?? "field \(elementNumber)") + " with \(text.count) characters"
        }
        return description(of: action, targetName: targetName)
    }

    var requiresExplicitConfirmation: Bool {
        if case .requiresExplicitConfirmation = consentDecision { return true }
        return false
    }

    /// A quit, force quit, lock, log out, app switch, shut down, restart or
    /// sleep the user's words didn't name, or a payment or send on a web
    /// page (WebCommitmentConsent): it asks in every mode, "allow
    /// everything" included.
    var asksInEveryMode: Bool {
        requiresExplicitConfirmation && (systemCommand != nil || runsWhatIsTypedInALauncher || webCommitment != nil)
    }

    /// The payment or send a click on a web page would make, if any.
    var webCommitment: WebCommitmentAction? {
        WebCommitmentConsent.commitment(of: action, targetElementFacts: targetElementFacts)
    }

    /// Return or a click that runs something in a launcher
    /// (ConsentPolicy.runsWhatIsTypedInALauncher).
    var runsWhatIsTypedInALauncher: Bool {
        ConsentPolicy.runsWhatIsTypedInALauncher(
            action,
            targetApplicationBundleIdentifier: targetElementFacts?.owningApplicationBundleIdentifier ?? frontmostApplicationBundleIdentifier,
            targetElementOwnerBundleIdentifier: targetElementFacts?.owningApplicationBundleIdentifier
        )
    }

    /// The words a spoken yes must say when it asks in every mode: only
    /// the action's own ("lock", "log out", "switch", "run"), never an
    /// effect's ("close" doesn't answer a quit).
    var everyModeConfirmationVerbKeywords: [String] {
        guard asksInEveryMode else { return [] }
        if let systemCommand { return systemCommand.confirmationVerbKeywords }
        if let webCommitment { return webCommitment.confirmationVerbKeywords }
        return ConsentPolicy.launcherReturnConfirmationVerbKeywords
    }

    /// True when the element under the target is still the one that was
    /// shown to the user: same role, title and app. An element step
    /// (press_control, set_text) must name the same control, with the same
    /// role and title as shown, an empty title included. Keystroke actions
    /// have no target point, so they always match here (they're re-judged
    /// by the focused element instead).
    func targetsSameElement(as shownResolvedAction: ResolvedScreenAction) -> Bool {
        if elementHandle != nil || shownResolvedAction.elementHandle != nil {
            guard let elementHandle, let shownElementHandle = shownResolvedAction.elementHandle,
                  elementHandle.isSameElement(as: shownElementHandle) else { return false }
            return targetElementFacts?.role == shownResolvedAction.targetElementFacts?.role
                && Self.comparableTitle(targetElementFacts?.title) == Self.comparableTitle(shownResolvedAction.targetElementFacts?.title)
        }
        guard appKitTargetPoint != nil || shownResolvedAction.appKitTargetPoint != nil else { return true }
        let currentFacts = targetElementFacts
        let shownFacts = shownResolvedAction.targetElementFacts
        if currentFacts == nil && shownFacts == nil { return true }
        guard let currentFacts, let shownFacts else { return false }
        return currentFacts.role == shownFacts.role
            && currentFacts.title == shownFacts.title
            && currentFacts.owningApplicationBundleIdentifier == shownFacts.owningApplicationBundleIdentifier
    }

    /// A title as compared: no title and an empty one are the same.
    private static func comparableTitle(_ title: String?) -> String {
        (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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

    /// What a spoken yes says, for the card and the voice: the action's own
    /// verb when it asks in every mode ("yes, lock"), else the effect's
    /// ("yes, send it"); nil when a plain "go" will do.
    var spokenYesPhrase: String? {
        if let everyModeVerb = resolvedActions.lazy.compactMap(\.everyModeConfirmationVerbKeywords.first).first {
            return "yes, \(everyModeVerb)"
        }
        return confirmationEffects.first.map { "yes, \($0.spokenVerb) it" }
    }

    /// Words that name those effects, for SpokenConfirmationParser.
    /// A quit, lock, log out or app switch asks for its own word too ("yes, lock it").
    var requiredConfirmationVerbKeywords: [String] {
        // A step that asks in every mode is answered only by its own verb:
        // when one is on the card, the effects' words don't count.
        let everyModeKeywords = resolvedActions.flatMap(\.everyModeConfirmationVerbKeywords)
        let keywords = everyModeKeywords.isEmpty
            ? confirmationEffects.flatMap { ConsentPolicy.utteranceKeywordsByEffect[$0] ?? [] }
            : everyModeKeywords
        var uniqueKeywords: [String] = []
        for keyword in keywords where !uniqueKeywords.contains(keyword) {
            uniqueKeywords.append(keyword)
        }
        return uniqueKeywords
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
    /// `preferences` holds action mode and the execution mode (tests pass a
    /// throwaway suite, so the user's own settings are never changed).
    init(wakeGuard: ComputerUseWakeGuarding? = nil, preferences: UserDefaults = .standard) {
        self.wakeGuard = wakeGuard ?? ComputerUseWakeGuards.forThisProcess()
        self.preferences = preferences
        self.isActionModeEnabled = preferences.bool(forKey: Self.actionModeEnabledKey)
        let storedMode = preferences.string(forKey: Self.executionModeKey).flatMap(ScreenActionExecutionMode.init(rawValue:)) ?? .confirmEachAction
        self.executionMode = storedMode.isSavedAcrossLaunches ? storedMode : .confirmEachAction
    }

    // MARK: - Preferences (persisted)

    private let preferences: UserDefaults

    @Published private(set) var isActionModeEnabled: Bool

    @Published private(set) var executionMode: ScreenActionExecutionMode

    private static let actionModeEnabledKey = "isScreenActionModeEnabled"
    private static let executionModeKey = "screenActionExecutionMode"

    func setActionModeEnabled(_ enabled: Bool) {
        isActionModeEnabled = enabled
        preferences.set(enabled, forKey: Self.actionModeEnabledKey)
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
            preferences.set(mode.rawValue, forKey: Self.executionModeKey)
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
    /// Set when the run's approval card went unanswered (not a no), read
    /// once by the step that was waiting on it.
    private var lastRunApprovalTimedOut = false
    /// Whether this run's sub-task is kept paused when its approval card goes
    /// unanswered (a chat's turn); a background task or an unsaved reply
    /// keeps nothing, so "say continue" isn't offered.
    private var computerUseRunKeepsPausedRunOnApprovalTimeout = false
    /// Set when the stop came from the user taking the mouse or keyboard
    /// (not Esc), so a step that hadn't fired pauses the run.
    private var stopRequestedBecauseUserTookControl = false
    /// Set while a multi-step run waits on the consent card: confirming or
    /// cancelling answers the run.
    private var pendingRunApprovalContinuation: CheckedContinuation<ScreenActionApprovalProvenance?, Never>?
    /// Where the pointer was when the current run started, so it goes back
    /// there at the end if the user hasn't moved it.
    private var pointerLocationBeforeComputerUseRun: CGPoint?
    /// Puts the pointer back when a run ends; replaced in tests so none is moved.
    var restorePointerIfUntouched: (CGPoint) -> Void = { originalPointerLocation in
        ScreenActionSynthesizer.restorePointerIfUntouched(to: originalPointerLocation)
    }
    private var isFiringComputerUseRunStep = false
    /// Push-to-talk went down to speak to the run while this step was being
    /// done: the step stops (it gives way to the words), the run doesn't.
    private var stopRequestedBecauseUserSpokeToTheRun = false
    /// The run in progress; an older run finishing late can't end it.
    private var currentComputerUseRunIdentifier: UUID?
    /// When the run's last step ended (or the user last okayed one): input
    /// from the user after this means they've taken over.
    private var computerUseRunLastStepEndedAt: Date?
    private var computerUseRunLastFocusChangingStepEndedAt: Date?

    /// Whether the user is using their mouse and keyboard alongside the
    /// run's steps; the run's controls list then keeps reading its own app.
    /// Internal (not private) so tests can set the user working alongside.
    var computerUseRunInputState = ComputerUseRunInputState()

    /// The mouse card on screen, while a step waits for the user's mouse
    /// and keyboard (MouseHandOffCard.swift); nil otherwise.
    @Published private(set) var pendingMouseHandOff: PendingMouseHandOff?
    /// A secret field waiting for the user (its card), and the turns whose
    /// Continue was pressed.
    @Published private(set) var pendingUsersTurn: PendingUsersTurn?
    var continuedUsersTurnIdentifiers: Set<UUID> = []
    private var mouseHandOffContinuation: (handOffIdentifier: UUID, continuation: CheckedContinuation<MouseHandOffAnswer, Never>)?
    /// How the card's minute is waited (tests answer at once).
    var mouseHandOffWait: @MainActor (TimeInterval) async throws -> Void = { seconds in
        try await Task.sleep(for: .seconds(seconds))
    }
    static let mouseHandOffTimeoutSeconds: TimeInterval = 60
    /// The app in front, as the run sees it (tests set their own).
    var frontmostRunApplication: @MainActor () -> ComputerUseRunApplication? = {
        AccessibilitySnapshotter.frontmostRunApplication()
    }
    /// Brings an app to the front and says whether it got there (tests set
    /// their own, so no real app is ever activated).
    var bringApplicationToFront: @MainActor (ComputerUseRunApplication) async -> Bool = { application in
        await ScreenActionCoordinator.activateAndWaitUntilInFront(application)
    }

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
    /// Sent after each run step that passed its consent gate went through,
    /// with the chat its turn was asked in (nil for background work). Only
    /// watched (the tour's one-step demo completes on it, for its own chat's
    /// turn); nothing that listens can answer or arm consent.
    let consentedStepPerformed = PassthroughSubject<UUID?, Never>()
    private var isStopRequested = false
    /// The unit-test host never taps the real keyboard and mouse: a step
    /// tests fire (an element step on a pretend control) watches nothing.
    private let userInterruptionMonitor = CompanionManager.isRunningUnitTests
        ? UserInterruptionMonitor(makeEventTap: { _, _ in nil })
        : UserInterruptionMonitor()

    /// Esc while elfhub is acting. This tap swallows the Esc, so the app's
    /// own listen-only Esc tap never sees it: without this, only the step
    /// stopped and the reply carried on. CompanionManager sets it to the
    /// same "stop everything" as Esc at any other time.
    var onEscapePressedWhileActing: (() -> Void)?

    private func handleEscapeWhileActing() {
        if let onEscapePressedWhileActing {
            onEscapePressedWhileActing()
        } else {
            stopRunningActions(spokenReason: String(localized: "stopped.", comment: "Spoken when Esc stops the Elf acting on screen."))
        }
    }

    /// The newest turn. Only its actions may be armed or fired.
    private var currentTurnToken: ScreenActionTurnToken?
    /// The chat the newest turn was asked in; nil for a background run's
    /// screen work or a turn outside a chat.
    private(set) var currentTurnConversationIdentifier: UUID?

    /// How long the pointer sits on a target before the action fires, so the
    /// user always sees where it will land.
    private static let previewBeforeFiringNanoseconds: UInt64 = 350_000_000

    // MARK: - Turns

    /// Called when a turn (voice or typed) starts. Stops whatever the
    /// previous turn was doing, drops its unanswered card, and makes this the
    /// only turn whose actions may run — so a voice turn and a chat turn that
    /// overlap can never both act.
    func beginTurn(conversationIdentifier: UUID? = nil) -> ScreenActionTurnToken {
        cancelPendingActions(speakDenial: false)
        stopRunningActions(spokenReason: nil)
        let turnToken = ScreenActionTurnToken()
        currentTurnToken = turnToken
        currentTurnConversationIdentifier = conversationIdentifier
        return turnToken
    }

    /// Whether this turn is still the one whose actions may run.
    func isCurrentTurn(_ turnToken: ScreenActionTurnToken) -> Bool {
        currentTurnToken == turnToken
    }

    /// Leaving the tour: the screen work of the turn asked in that chat stops
    /// — its run, its steps and its waiting card — while another chat's turn,
    /// or a background run that has taken the screen since, carries on.
    func stopScreenWork(ofTurnInConversationWithIdentifier conversationIdentifier: UUID) {
        guard currentTurnToken != nil, currentTurnConversationIdentifier == conversationIdentifier else { return }
        stopComputerUseRuns()
    }

    // MARK: - Arming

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

        // Not localized: the user answers with the English phrases ConsentPolicy reads, about English step summaries.
        let request: String
        if let firstEveryModeAction = resolvedActions.first(where: \.asksInEveryMode),
           let spokenYesPhrase = newPendingConsent.spokenYesPhrase {
            // Quit, lock, log out, switch apps, Return in a launcher: the
            // action's own verb must be said back.
            let reason = firstEveryModeAction.systemCommand?.confirmationReason ?? ConsentPolicy.launcherReturnConfirmationReason
            request = "i can \(newPendingConsent.summary). \(reason), so press return or say \"\(spokenYesPhrase)\"."
        } else if let firstConfirmationEffect = newPendingConsent.confirmationEffects.first {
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
            // A run waiting on this card pauses; say so rather than go quiet.
            // Said even with spoken updates off: the user didn't cause this
            // ending, and nothing else would tell them the work stopped.
            if pendingRunApprovalContinuation != nil {
                lastRunApprovalTimedOut = true
                // Not localized: "continue" is a word the run listens for in English.
                speak?(computerUseRunKeepsPausedRunOnApprovalTimeout
                    ? "i didn't hear a yes, so i paused there. say continue to carry on."
                    : "i didn't hear a yes, so i stopped there.")
            }
            cancelPendingActions(speakDenial: false)
        }
    }

    // MARK: - Confirm / Cancel

    /// Called by the consent card's Confirm button, or when the user says
    /// "go" (for a consequential action: "yes, send it"). The actions are
    /// re-checked against the live screen as they fire.
    func confirmPendingActions(approvalProvenance: ScreenActionApprovalProvenance = .userClickedConfirm) {
        guard pendingConsent != nil else { return }
        // Every card belongs to a run waiting for the answer; one without
        // (only tests arm a card directly) has nothing left to fire.
        guard let pendingRunApprovalContinuation else {
            clearPending()
            return
        }
        self.pendingRunApprovalContinuation = nil
        clearPending()
        pendingRunApprovalContinuation.resume(returning: approvalProvenance)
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
            // A step that asks in every mode: its own verb ("yes, lock");
            // else the effect's ("send it").
            let everyModeVerb = pendingConsent.resolvedActions.lazy.compactMap(\.everyModeConfirmationVerbKeywords.first).first
            let phraseToSay = everyModeVerb.map { "yes, \($0)" }
                ?? "\(pendingConsent.confirmationEffects.first?.spokenVerb ?? "do") it"
            speakWhileConsentIsPending("just to be sure, say \"\(phraseToSay)\" and i'll do it, or say no.", consentIdentifier: pendingConsent.id)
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
        // A mouse card still up goes with the stop.
        if let pendingMouseHandOff {
            finishMouseHandOff(pendingMouseHandOff.id, answer: .notNow)
        }
        guard isRunningActions, !isStopRequested else { return }
        isStopRequested = true
        if let spokenReason {
            speakUnlessScreenWorkIsQuiet(spokenReason)
        }
    }

    private enum ScreenActionDelivery: Equatable {
        case performed
        case notPerformed
        case refusedOwnWindow(reason: String, partiallyTyped: Bool)
        /// A modifier key stayed down through the wait: nothing was posted.
        case modifierKeysHeld
        /// A stop came while it waited for the keys: nothing was posted.
        case stoppedBeforeAnyEvent
        /// A browser step the extension didn't do, with why; the user's step
        /// for a secret field or a private website.
        case refusedWithReason(reason: String, isUsersStep: Bool)

        /// Whether nothing of the step went out.
        var postedNothing: Bool {
            switch self {
            case .modifierKeysHeld, .stoppedBeforeAnyEvent, .refusedWithReason: return true
            case let .refusedOwnWindow(_, partiallyTyped): return !partiallyTyped
            case .performed, .notPerformed: return false
            }
        }
    }

    /// Why a paste can't go now (Secure Event Input on, or the focused
    /// field a password field), read at the moment of pasting; nil to go.
    private func pasteRefusalAtDelivery() async -> String? {
        if IsSecureEventInputEnabled() {
            return Self.pasteRefusal(isSecureEventInputActive: true, focusedElementFacts: nil)
        }
        let focusedElementFacts = await AccessibilityElementLocator.focusedElementFacts()
        return Self.pasteRefusal(isSecureEventInputActive: false, focusedElementFacts: focusedElementFacts)
    }

    /// A paste types the clipboard's text, so it follows typing's rules.
    // Not localized: the refusal is the step's result the model reads.
    nonisolated static func pasteRefusal(isSecureEventInputActive: Bool, focusedElementFacts: AccessibilityElementFacts?) -> String? {
        if isSecureEventInputActive {
            return "secure keyboard entry is on right now, usually because a password field is active, so please paste that part yourself."
        }
        if focusedElementFacts?.isSecureTextField == true {
            return "that's a password field, so please fill it in yourself."
        }
        return nil
    }

    private func perform(_ resolvedAction: ResolvedScreenAction) async -> ScreenActionDelivery {
        // browser_fill / browser_scroll_to: through the extension only, once
        // allowed; its refusal comes back in its own words.
        if resolvedAction.action.isBrowserElementStep {
            guard let browserElementDelivery = resolvedAction.browserElementDelivery else { return .notPerformed }
            switch await browserElementDelivery() {
            case .done: return .performed
            case let .refused(reason): return .refusedWithReason(reason: reason, isUsersStep: false)
            case let .usersStep(reason): return .refusedWithReason(reason: reason, isUsersStep: true)
            }
        }
        // The user's own modifier keys (push-to-talk's ⌃⌥, a ⇧ held while they
        // work) would turn a click into a ⌃⌥-click or a letter into a
        // shortcut: a pointer or key step waits for them, and posts nothing
        // if one stays down.
        if Self.stepPostsKeyOrPointerEvents(resolvedAction.action) {
            guard await waitUntilNoModifierKeyIsHeld() else { return .modifierKeysHeld }
            if isStopRequested { return .stoppedBeforeAnyEvent }
        }
        // The last look before the keys go: a line a terminal would run is
        // still exactly the one allowed on its card (A2), and a Save dialog
        // still saves where its card said.
        if let deliveryRefusal = await refusalOfWhatTheStepWouldRunOrSave(resolvedAction) {
            return .refusedWithReason(reason: deliveryRefusal.reason, isUsersStep: deliveryRefusal.isUsersStep)
        }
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
                speak?(String(
                    localized: "secure keyboard entry is on right now, usually because a password field is active, so please type that part yourself.",
                    comment: "Spoken when the Elf won't type under Secure Event Input."
                ))
                return false
            }
            let focusedElementFacts = await AccessibilityElementLocator.focusedElementFacts()
            guard canDeliver() else { return false }
            if focusedElementFacts?.isSecureTextField == true {
                speak?(String(localized: "that's a password field, so please fill it in yourself.", comment: "Spoken when the Elf won't type into a password field."))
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
            // A paste types the clipboard's text: re-checked at the moment
            // of pasting, as typing is.
            if ComputerUseClipboardRules.isPaste(action) {
                if let pasteRefusal = await pasteRefusalAtDelivery() {
                    speak?(pasteRefusal)
                    return false
                }
                guard canDeliver() else { return false }
            }
            let didPressKeyCombo = await postKeyCombo(comboString)
            if !didPressKeyCombo {
                // In a run the model hears about it in the step's result
                // and can try another way.
                if !isFiringComputerUseRunStep {
                    speakUnlessScreenWorkIsQuiet(String(
                        localized: "i couldn't work out how to press \(comboString), so i stopped there.",
                        comment: "Spoken when a key combination couldn't be pressed; the argument is the keys."
                    ))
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
        case let .writeClipboard(text):
            // Judged like typing, and re-checked at the moment of writing.
            if IsSecureEventInputEnabled() {
                speak?(String(
                    localized: "secure keyboard entry is on right now, usually because a password field is active, so please do that part yourself.",
                    comment: "Spoken when the Elf won't write the clipboard under Secure Event Input."
                ))
                return false
            }
            guard canDeliver() else { return false }
            ComputerUsePasteboards.forThisProcess().setString(text)
        case .fillBrowserField, .scrollBrowserElementIntoView:
            // Done through the extension by perform(_ resolvedAction:).
            return false
        case .pressElement, .setElementText:
            // Through Accessibility only: the pointer never moves and no key
            // is pressed. set_text is re-checked at the moment of setting.
            guard let elementHandle = resolvedAction.elementHandle, canDeliver() else { return false }
            let delivery = await Self.deliverElementAction(action, to: elementHandle, isSecureEventInputActive: IsSecureEventInputEnabled())
            if let refusal = delivery.refusal { speak?(refusal) }
            return delivery.performed
        case let .chooseMenuItem(path):
            if ComputerUseClipboardRules.isPaste(action) {
                if let pasteRefusal = await pasteRefusalAtDelivery() {
                    speak?(pasteRefusal)
                    return false
                }
                guard canDeliver() else { return false }
            }
            // Pressed with Accessibility: no pointer, no keys.
            return await MenuBarCommandPerformer.chooseInFrontmostApplication(path: path)
        }
        return true
    }

    // MARK: - Terminal lines and protected saves (A2)

    /// Why the step mustn't be delivered now, read at the moment of
    /// delivery: a Return into a terminal whose line isn't the one allowed on
    /// its card (or can't be read), a typed line break or control character
    /// or any paste into a terminal, or a Save dialog whose protected
    /// destination changed since its card. Nil to go on.
    func refusalOfWhatTheStepWouldRunOrSave(_ resolvedAction: ResolvedScreenAction) async -> (reason: String, isUsersStep: Bool)? {
        let action = resolvedAction.action
        let pressesReturn = TerminalCommandRules.pressesReturn(action)
        let addsALineBreak = TerminalCommandRules.typesALineBreak(action)
        let typesAControlCharacter = TerminalCommandRules.typesAControlCharacter(action)
        // Any paste into a terminal, whatever the clipboard holds: what it
        // says can't be shown on a card before it lands. A right-click
        // pastes only in a terminal app it lands on; a clicked Paste item
        // pastes into the focus, like the keys.
        let mayPaste = TerminalCommandRules.mayPaste(action: action, targetElementFacts: resolvedAction.targetElementFacts)
        if mayPaste, TerminalApplications.isTerminalApplication(resolvedAction.targetElementFacts?.owningApplicationBundleIdentifier) {
            return (TerminalCommandRules.pasteReason, false)
        }
        let pastesIntoTheFocus: Bool
        if case .rightClick = action.withoutModifierKeys {
            pastesIntoTheFocus = false
        } else {
            pastesIntoTheFocus = mayPaste
        }
        if pressesReturn || addsALineBreak || typesAControlCharacter || pastesIntoTheFocus {
            let refusalOutsideAReturn: String = addsALineBreak
                ? TerminalCommandRules.lineBreakReason
                : (typesAControlCharacter ? TerminalCommandRules.controlCharacterReason : TerminalCommandRules.pasteReason)
            switch await terminalCommandLineReader.readLineReturnWouldRun() {
            case .notATerminal:
                // The line allowed on its card is no longer where Return goes.
                if pressesReturn, case .terminalCommand? = resolvedAction.screenStepEffectAllowedOnItsCard {
                    return (TerminalCommandRules.changedLineReason, false)
                }
            case .unreadable:
                return pressesReturn ? (TerminalCommandRules.unreadableLineReason, true) : (refusalOutsideAReturn, false)
            case let .line(currentLine):
                if !pressesReturn { return (refusalOutsideAReturn, false) }
                guard case let .terminalCommand(allowedLine)? = resolvedAction.screenStepEffectAllowedOnItsCard else {
                    return (TerminalCommandRules.noCardReason, false)
                }
                if allowedLine != currentLine { return (TerminalCommandRules.changedLineReason, false) }
                return nil
            }
        }
        if case let .protectedSave(allowedSave)? = resolvedAction.screenStepEffectAllowedOnItsCard {
            let currentDestination = await saveDialogDestinationReader.destination(forStep: resolvedAction)
            let currentSave = currentDestination.flatMap { destination in
                destination.protectedPlace.map { ProtectedSave.dialogSave(destination, protectedPlace: $0) }
            }
            if currentSave != allowedSave { return (SaveDialogRules.changedDestinationReason, false) }
        } else if SaveDialogRules.mayCommitASaveDialog(resolvedAction),
                  let destination = await saveDialogDestinationReader.destination(forStep: resolvedAction) {
            // A save into a protected place with no card behind it.
            if destination.protectedPlace != nil { return (SaveDialogRules.noCardReason, false) }
            if !destination.isReadable { return (SaveDialogRules.unreadableDestinationReason, true) }
        }
        return nil
    }

    /// What the step would run or save that asks on the approval card in
    /// every mode: the line in front of a Return in a terminal, or a Save
    /// dialog's protected destination. `.unreadable` when it's a terminal
    /// whose line can't be read.
    enum ScreenStepEffectCheck: Equatable {
        case none
        case unreadableTerminalLine
        /// A Save dialog's commit whose folder can't be read.
        case unreadableSaveDestination
        case asksOnTheCard(ScreenStepEffect)
    }

    func screenStepEffectCheck(for resolvedAction: ResolvedScreenAction) async -> ScreenStepEffectCheck {
        if TerminalCommandRules.pressesReturn(resolvedAction.action) {
            switch await terminalCommandLineReader.readLineReturnWouldRun() {
            case .notATerminal:
                break
            case .unreadable:
                return .unreadableTerminalLine
            case let .line(terminalCommandLine):
                return .asksOnTheCard(.terminalCommand(terminalCommandLine))
            }
        }
        if SaveDialogRules.mayCommitASaveDialog(resolvedAction),
           let destination = await saveDialogDestinationReader.destination(forStep: resolvedAction) {
            if let protectedPlace = destination.protectedPlace {
                return .asksOnTheCard(.protectedSave(ProtectedSave.dialogSave(destination, protectedPlace: protectedPlace)))
            }
            if !destination.isReadable { return .unreadableSaveDestination }
        }
        return .none
    }

    // MARK: - Multi-step runs (computer use)

    /// Called when a multi-step run starts: remembers where the pointer is.
    /// Returns the run's identifier, which `finishComputerUseRun` needs.
    @discardableResult
    func beginComputerUseRun(watchesForTakeoverFromStart: Bool = false, keepsRunPausedWhenApprovalTimesOut: Bool = false) -> UUID {
        let runIdentifier = UUID()
        currentComputerUseRunIdentifier = runIdentifier
        webPageControlFactsForPointerSteps = nil
        computerUseRunKeepsPausedRunOnApprovalTimeout = keepsRunPausedWhenApprovalTimesOut
        pointerLocationBeforeComputerUseRun = ScreenActionSynthesizer.currentPointerLocation()
        // Moving the mouse after asking, before elfhub has acted, is normal;
        // only input after a step counts as taking over. A background
        // task's run starts on its own, so the user's input counts from
        // the start.
        computerUseRunLastStepEndedAt = watchesForTakeoverFromStart ? computerUseRunClock() : nil
        computerUseRunLastFocusChangingStepEndedAt = nil
        computerUseRunInputState = ComputerUseRunInputState()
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
        // Cards on screen step aside until the run ends.
        emitCompanionEvent?(.computerUseRunStarted)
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
        // The mouse card goes too: its step pauses the run as waiting for
        // the mouse, and "continue" asks again once the screen is back.
        if let pendingMouseHandOff {
            finishMouseHandOff(pendingMouseHandOff.id, answer: .notNow)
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
    /// When a progress note was last spoken, so they're spoken at most
    /// every 45 s.
    private var progressNoteLastSpokenAt: Date?

    /// The screen agent's progress note, in the pill while a run is on, and
    /// spoken now and then with spoken updates on.
    func showComputerUseRunProgressNote(_ noteText: String, now: Date = Date()) {
        guard isComputerUseRunActive, !noteText.isEmpty else { return }
        emitCompanionEvent?(.actionsStarted(summary: noteText))
        if ScreenAgentProgressNoteSpeaker.shouldSpeak(
            lastSpokenAt: progressNoteLastSpokenAt,
            now: now,
            speaksUpdatesWhileActing: speaksUpdatesWhileActing()
        ) {
            progressNoteLastSpokenAt = now
            speak?(noteText)
        }
    }

    func showComputerUseRunWaiting(summary: String) {
        computerUseRunShowedWaiting = true
        emitCompanionEvent?(.actionsStarted(summary: summary))
    }

    // MARK: - The user's words to the run (ScreenAgentSteering)

    /// The user is speaking (push-to-talk) or typing in the chat to the
    /// running screen agent: its next step waits for their words, so the
    /// keys they press aren't read as taking over.
    struct UserAddressingTheRun: Equatable {
        enum Kind: Equatable {
            /// Push-to-talk is held, or its words are being transcribed.
            case speaking(keysReleasedAt: Date?)
            /// The chat's composer is being typed in.
            case typing
        }
        var kind: Kind
        let startedAt: Date
        var lastActivityAt: Date
    }
    @Published private(set) var userAddressingTheRun: UserAddressingTheRun?
    /// Typing that pauses this long sends nothing: the run goes on (and the
    /// keys typed are judged as taking over, as before).
    nonisolated static let quietTypingSecondsBeforeTheRunGoesOn: TimeInterval = 5
    /// After push-to-talk is let go, its words get this long to arrive.
    nonisolated static let secondsForSpokenWordsAfterKeysAreReleased: TimeInterval = 20
    /// No step waits longer than this for the user's words.
    nonisolated static let longestWaitForTheUsersWords: TimeInterval = 120
    /// How the hold checks again; replaced in tests so none really waits.
    var sleepWhileWaitingForTheUsersWords: @MainActor (_ seconds: Double) async throws -> Void = { seconds in
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Whether a step still waits for the user's words. Pure.
    nonisolated static func stillWaitsForTheUsersWords(_ addressing: UserAddressingTheRun, now: Date) -> Bool {
        if now.timeIntervalSince(addressing.startedAt) >= longestWaitForTheUsersWords { return false }
        switch addressing.kind {
        case let .speaking(keysReleasedAt):
            guard let keysReleasedAt else { return true }
            return now.timeIntervalSince(keysReleasedAt) < secondsForSpokenWordsAfterKeysAreReleased
        case .typing:
            return now.timeIntervalSince(addressing.lastActivityAt) < quietTypingSecondsBeforeTheRunGoesOn
        }
    }

    /// Push-to-talk went down while a sub-task that takes words runs.
    func noteUserStartedSpeakingToTheRun(now: Date = Date()) {
        guard isComputerUseRunActive else { return }
        userAddressingTheRun = UserAddressingTheRun(kind: .speaking(keysReleasedAt: nil), startedAt: now, lastActivityAt: now)
        // A step being done now stops, never with the push-to-talk keys
        // riding on it, and the model reads the words before going on. Only
        // that step: the run waits for the words, then carries on.
        if isFiringComputerUseRunStep, isRunningActions, !isStopRequested {
            stopRequestedBecauseUserSpokeToTheRun = true
            isStopRequested = true
        }
    }

    /// Push-to-talk came up: holding it isn't taking over (as for an
    /// approval card's spoken answer).
    func noteUserStoppedSpeakingToTheRun(now: Date = Date()) {
        guard var addressing = userAddressingTheRun, case .speaking = addressing.kind else { return }
        addressing.kind = .speaking(keysReleasedAt: now)
        addressing.lastActivityAt = now
        userAddressingTheRun = addressing
        forgiveTheUsersInputSoFar(now: now)
    }

    /// The draft changed in the chat whose sub-task takes words.
    func noteUserIsTypingToTheRun(now: Date = Date()) {
        guard isComputerUseRunActive else { return }
        if var addressing = userAddressingTheRun {
            addressing.lastActivityAt = now
            userAddressingTheRun = addressing
        } else {
            userAddressingTheRun = UserAddressingTheRun(kind: .typing, startedAt: now, lastActivityAt: now)
        }
    }

    /// The words arrived (or won't): the run goes on. When they reached
    /// the run, the keys and clicks that sent them aren't taking over.
    /// A push-to-talk take to the run ended with no words (nothing heard,
    /// a quick tap, an error): the run goes on at once. Typing to it isn't
    /// ended by this.
    func noteUsersTakeEndedWithoutWords() {
        guard case .speaking = userAddressingTheRun?.kind else { return }
        userAddressingTheRun = nil
    }

    func noteUserFinishedAddressingTheRun(wordsReachedTheRun: Bool, now: Date = Date()) {
        userAddressingTheRun = nil
        if wordsReachedTheRun {
            forgiveTheUsersInputSoFar(now: now)
        }
    }

    private func forgiveTheUsersInputSoFar(now: Date) {
        if computerUseRunLastStepEndedAt != nil {
            computerUseRunLastStepEndedAt = now
        }
    }

    /// Before a run's next call: waits while the user speaks or types to
    /// it (Esc and a newer turn end the wait). Returns how long it waited.
    func waitWhileTheUserAddressesTheRun() async -> TimeInterval {
        guard userAddressingTheRun != nil else { return 0 }
        let waitStartedAt = Date()
        showComputerUseRunWaiting(summary: Self.waitingForTheUsersWordsSummary)
        while let addressing = userAddressingTheRun, Self.stillWaitsForTheUsersWords(addressing, now: Date()) {
            do {
                try await sleepWhileWaitingForTheUsersWords(0.1)
            } catch {
                break
            }
            if Task.isCancelled { break }
        }
        // Words that never came: the run goes on, judged as before.
        if let addressing = userAddressingTheRun, !Self.stillWaitsForTheUsersWords(addressing, now: Date()) {
            userAddressingTheRun = nil
        }
        return Date().timeIntervalSince(waitStartedAt)
    }

    nonisolated static let waitingForTheUsersWordsSummary = String(
        localized: "Waiting for your words before the next step",
        comment: "Status pill while the screen agent waits for the user to finish speaking."
    )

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
        userAddressingTheRun = nil
        wakeGuard.allowSleep()
        wakeGuard.stopWatching()
        emitCompanionEvent?(.computerUseRunFinished)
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
        currentTurnConversationIdentifier = nil
    }

    /// Whether the user used the mouse or keyboard after the run's last
    /// step ended. Events in the first moment after a step are elfhub's
    /// own still arriving, so they don't count.
    nonisolated static func userTookOverBetweenSteps(secondsSinceLastPhysicalInput: Double, secondsSinceLastStep: Double) -> Bool {
        let ownEventsSettlingSeconds = 0.25
        return secondsSinceLastPhysicalInput < secondsSinceLastStep - ownEventsSettlingSeconds
    }

    /// The same, read from the system now.
    /// Element steps watch only Esc; every other step stops on the user's
    /// input too.
    static func interruptionMonitorMode(forElementStep isElementStep: Bool) -> UserInterruptionMonitor.MonitoringMode {
        isElementStep ? .watchEscapeWithoutConsuming : .stopActionsOnEscapeOrUserInput
    }

    /// Whether the user used the mouse or keyboard since the run's last step
    /// ended (false before its first): the app in front may then be theirs.
    func userUsedMouseOrKeyboardSinceLastComputerUseStep() -> Bool {
        userTookOverSinceLastComputerUseStep()
    }

    private func userTookOverSinceLastComputerUseStep() -> Bool {
        guard let computerUseRunLastStepEndedAt else { return false }
        return Self.userTookOverBetweenSteps(
            secondsSinceLastPhysicalInput: secondsSinceLastPhysicalInput(),
            secondsSinceLastStep: computerUseRunClock().timeIntervalSince(computerUseRunLastStepEndedAt)
        )
    }

    /// How long ago the user last used the mouse or keyboard (the system's
    /// own count). Replaced in tests.
    var secondsSinceLastPhysicalInput: () -> Double = {
        guard let anyInputEventType = CGEventType(rawValue: ~0) else { return .greatestFiniteMagnitude }
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInputEventType)
    }

    /// The clock the takeover check and the user's turn read. Replaced in tests.
    var computerUseRunClock: () -> Date = { Date() }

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
        /// What the user said to the screen agent while it worked, judged
        /// after `userUtterance` (ScreenAgentSteering).
        steeringWords: [String] = [],
        turnToken: ScreenActionTurnToken,
        runApproval: ComputerUseRunApproval,
        stepDescription: String,
        registeredElement: AccessibilityRegisteredElement? = nil,
        highImpactContext: ComputerUseHighImpactContext? = nil,
        /// The app the run works in (ComputerUseLiveScreen), or nil when
        /// it isn't known: after "Go ahead" its steps go to it.
        runApplication: ComputerUseRunApplication? = nil,
        /// browser_fill / browser_scroll_to: the outline's element, judged
        /// as it is, and how the extension does the step once allowed.
        browserElementTarget: BrowserElementStepTarget? = nil,
        /// browser_click: finds and hit-tests its element again after any
        /// card (the user took time); a reason means it changed, and
        /// nothing fires.
        recheckBrowserClickAfterAsking: (@MainActor () async -> String?)? = nil,
        /// The Elf's tool context the run works for: a terminal line or a
        /// protected save asks on the approval card in its name (A2).
        approvalCardContext: ElfToolContext? = nil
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
        // means they've taken over, just like during a step — unless the run
        // works through element steps, which leave the mouse and keyboard
        // to them: then they're working alongside it.
        if userTookOverSinceLastComputerUseStep(),
           computerUseRunInputState.noteInputBeforeStep(isElementStep: action.leavesThePointerAndKeysAlone) == .userTookOver {
            speakUnlessScreenWorkIsQuiet(String(localized: "okay, you've got it.", comment: "Spoken when the user takes over the screen."))
            return performance(.userTookOver)
        }
        // While the user works alongside, a step that needs the pointer or
        // the keyboard asks for them first; nothing is posted before "Go ahead".
        var askedTheUserForTheMouse = false
        if MouseHandOffDecision.needsToAsk(step: action, inputState: computerUseRunInputState) {
            // After "Go ahead" the step would go to the run's app: one its
            // level doesn't allow is refused before the card asks for nothing.
            if let runApplication, let runApplicationBundleIdentifier = runApplication.bundleIdentifier,
               Self.stepGoesToTheApplicationInFront(action) {
                let runApplicationLevel = appAccessLevelOfApplication(runApplicationBundleIdentifier)
                if !AppAccessLevelPolicy.allows(runApplicationLevel, action) {
                    // Logged like every other refusal; the step wasn't resolved yet.
                    recordAuditEntry(
                        for: ResolvedScreenAction(
                            action: action,
                            coreGraphicsTargetPoint: nil,
                            appKitTargetPoint: nil,
                            displayFrame: nil,
                            targetElementFacts: nil,
                            frontmostApplicationBundleIdentifier: runApplicationBundleIdentifier,
                            consentDecision: .proceedWithPreview,
                            consequentialEffect: nil
                        ),
                        approvalProvenance: runApproval.approvalProvenance,
                        outcome: .notPerformed
                    )
                    return performance(.notPerformed(reason: Self.appAccessLevelRefusalForTheScreenAgent(
                        AppAccessLevelPolicy.refusalText(
                            applicationName: applicationDisplayName(runApplicationBundleIdentifier),
                            level: runApplicationLevel
                        )
                    )))
                }
            }
            // The card waits on the user, like the approval card: its time
            // isn't the run's own, so the time limit leaves it out.
            let mouseHandOffRequestedAt = Date()
            let answer = await requestMouseHandOff(stepDescription: stepDescription)
            approvalWaitSeconds += Date().timeIntervalSince(mouseHandOffRequestedAt)
            guard turnToken == currentTurnToken, !Task.isCancelled else { return performance(.stoppedByUser) }
            guard answer == .goAhead else { return performance(.waitingForTheMouse) }
            askedTheUserForTheMouse = true
            computerUseRunInputState.userHandedOverTheMouse = true
            // Clicking "Go ahead" isn't taking over.
            if computerUseRunLastStepEndedAt != nil {
                computerUseRunLastStepEndedAt = computerUseRunClock()
            }
        }
        // While the user has handed over the mouse, a pointer, key or menu
        // step goes to the app in front, so the run's app is brought there
        // first (the user's app may still be in front); one that can't be
        // is refused before anything is posted. Opening an app or a site
        // brings its own app up.
        var consentApplicationBundleIdentifier: String?
        if computerUseRunInputState.userHandedOverTheMouse, let runApplication,
           Self.stepGoesToTheApplicationInFront(action) {
            if frontmostRunApplication()?.processIdentifier != runApplication.processIdentifier {
                let broughtToFront = await bringApplicationToFront(runApplication)
                guard turnToken == currentTurnToken, !Task.isCancelled else { return performance(.stoppedByUser) }
                guard broughtToFront, frontmostRunApplication()?.processIdentifier == runApplication.processIdentifier else {
                    return performance(.notPerformed(reason: Self.runApplicationNotInFrontReason(runApplication)))
                }
            }
            consentApplicationBundleIdentifier = runApplication.bundleIdentifier
        }

        let screenCaptures = [screenCapture]
        // press_control / set_text: judged by the element itself, in its
        // own app, read again now (it may have changed or gone).
        func resolveForThisRun() async -> ElementActionResolution {
            if action.isBrowserElementStep {
                guard let browserElementTarget else { return .refused(reason: BrowserStepRules.noOutlineYetReason) }
                return .resolved(Self.resolveBrowserElementStep(
                    action,
                    target: browserElementTarget,
                    userUtterance: userUtterance,
                    steeringWords: steeringWords,
                    isSecureEventInputActive: isSecureEventInputActive(),
                    isApplicationPrivacyBlocked: { ScreenCapturePrivacyBlocklist.shared.isBlocked(bundleIdentifier: $0) },
                    isWebsitePrivate: isWebsitePrivate
                ))
            }
            guard action.isElementAction else {
                if let consentApplicationBundleIdentifier {
                    // Judged in the run's app, which was just brought to the front.
                    return .resolved(await resolveSingleAction(
                        action,
                        screenCaptures: screenCaptures,
                        userUtterance: userUtterance,
                        steeringWords: steeringWords,
                        frontmostApplicationBundleIdentifier: consentApplicationBundleIdentifier
                    ))
                }
                return .resolved(await resolveSingleAction(action, screenCaptures: screenCaptures, userUtterance: userUtterance, steeringWords: steeringWords))
            }
            return await resolveElementActionNow(action, registeredElement: registeredElement, userUtterance: userUtterance, steeringWords: steeringWords)
        }
        var resolvedAction: ResolvedScreenAction
        switch await resolveForThisRun() {
        case let .refused(reason):
            return performance(.notPerformed(reason: reason))
        case let .resolved(resolution):
            resolvedAction = resolution
        }
        resolvedTargetScreenshotPixel = resolvedAction.appKitTargetPoint.map { screenCapture.screenshotPixel(fromAppKitGlobalPoint: $0) }
        guard turnToken == currentTurnToken, !Task.isCancelled else { return performance(.stoppedByUser) }

        if case let .usersStep(reason) = resolvedAction.consentDecision {
            previewTarget(of: resolvedAction)
            recordAuditEntry(for: resolvedAction, approvalProvenance: runApproval.approvalProvenance, outcome: .handedToUser)
            return performance(.handedToUser(reason: reason))
        }
        // The app's level (Settings): a step beyond it is refused in plain
        // words the agent passes on, before any card or hold.
        if let levelRefusal = appAccessLevelRefusal(for: resolvedAction, runApplication: runApplication) {
            recordAuditEntry(for: resolvedAction, approvalProvenance: runApproval.approvalProvenance, outcome: .notPerformed)
            return performance(.notPerformed(reason: levelRefusal))
        }
        // A browser click after the mouse card: its element, found again.
        if askedTheUserForTheMouse, let recheckBrowserClickAfterAsking {
            let recheckRefusal = await recheckBrowserClickAfterAsking()
            guard turnToken == currentTurnToken, !Task.isCancelled else { return performance(.stoppedByUser) }
            if let recheckRefusal {
                recordAuditEntry(for: resolvedAction, approvalProvenance: runApproval.approvalProvenance, outcome: .screenChanged)
                return performance(.notPerformed(reason: recheckRefusal))
            }
        }

        // A Return in a terminal runs the line in front of it, and a Save
        // dialog's Save may write where things run later: that line or that
        // place is shown on the approval card first, in every mode, and the
        // card stands in for the step's own (A2).
        switch await screenStepEffectCheck(for: resolvedAction) {
        case .none:
            break
        case .unreadableTerminalLine:
            recordAuditEntry(for: resolvedAction, approvalProvenance: runApproval.approvalProvenance, outcome: .handedToUser)
            return performance(.handedToUser(reason: TerminalCommandRules.unreadableLineReason))
        case .unreadableSaveDestination:
            recordAuditEntry(for: resolvedAction, approvalProvenance: runApproval.approvalProvenance, outcome: .handedToUser)
            return performance(.handedToUser(reason: SaveDialogRules.unreadableDestinationReason))
        case let .asksOnTheCard(screenStepEffect):
            guard let askOnTheApprovalCardBeforeAStep else {
                recordAuditEntry(for: resolvedAction, approvalProvenance: runApproval.approvalProvenance, outcome: .handedToUser)
                return performance(.handedToUser(reason: TerminalCommandRules.noApprovalCardReason))
            }
            let cardAskedAt = Date()
            let cardAnswer = await askOnTheApprovalCardBeforeAStep(screenStepEffect, approvalCardContext)
            approvalWaitSeconds += Date().timeIntervalSince(cardAskedAt)
            guard turnToken == currentTurnToken, !Task.isCancelled else { return performance(.stoppedByUser) }
            switch cardAnswer {
            case let .allowed(approvalProvenance):
                askedForApproval = approvalProvenance != .alwaysAllowedByUser
                // Clicking Allow isn't taking over.
                if computerUseRunLastStepEndedAt != nil {
                    computerUseRunLastStepEndedAt = computerUseRunClock()
                }
                // The card was answered in elfhub, and the user took their
                // time: as after the step's own card, the screen, the run's
                // app, the target, the user's-step lines, the app's level and
                // the line or destination itself are all checked again.
                if let unavailability = currentScreenUnavailability() {
                    return refusalForUnavailableScreen(unavailability, resolvedAction: resolvedAction)
                }
                if let runApplication, Self.stepGoesToTheApplicationInFront(action),
                   frontmostRunApplication()?.processIdentifier != runApplication.processIdentifier {
                    let broughtToFront = await bringApplicationToFront(runApplication)
                    guard turnToken == currentTurnToken, !Task.isCancelled else { return performance(.stoppedByUser) }
                    guard broughtToFront, frontmostRunApplication()?.processIdentifier == runApplication.processIdentifier else {
                        recordAuditEntry(for: resolvedAction, approvalProvenance: approvalProvenance, outcome: .notPerformed)
                        return performance(.notPerformed(reason: Self.runApplicationNotInFrontReason(runApplication)))
                    }
                }
                let freshlyResolvedAction: ResolvedScreenAction
                switch await resolveForThisRun() {
                case let .refused(reason):
                    return performance(.notPerformed(reason: reason))
                case let .resolved(resolution):
                    freshlyResolvedAction = resolution
                }
                guard turnToken == currentTurnToken, !Task.isCancelled else { return performance(.stoppedByUser) }
                guard freshlyResolvedAction.targetsSameElement(as: resolvedAction) else {
                    recordAuditEntry(for: freshlyResolvedAction, approvalProvenance: approvalProvenance, outcome: .screenChanged)
                    return performance(.notPerformed(reason: "the screen changed while waiting for the user's okay, so nothing was done. take a new screenshot."))
                }
                if case let .usersStep(reason) = freshlyResolvedAction.consentDecision {
                    recordAuditEntry(for: freshlyResolvedAction, approvalProvenance: approvalProvenance, outcome: .handedToUser)
                    return performance(.handedToUser(reason: reason))
                }
                // A Return isn't typing, so the consent check above doesn't
                // see a password prompt that came up meanwhile (sudo's).
                if isSecureEventInputActive() {
                    recordAuditEntry(for: freshlyResolvedAction, approvalProvenance: approvalProvenance, outcome: .handedToUser)
                    return performance(.handedToUser(reason: Self.secureKeyboardEntryAfterTheCardReason))
                }
                if let levelRefusal = appAccessLevelRefusal(for: freshlyResolvedAction, runApplication: runApplication) {
                    recordAuditEntry(for: freshlyResolvedAction, approvalProvenance: approvalProvenance, outcome: .notPerformed)
                    return performance(.notPerformed(reason: levelRefusal))
                }
                let effectNow = await screenStepEffectCheck(for: freshlyResolvedAction)
                guard turnToken == currentTurnToken, !Task.isCancelled else { return performance(.stoppedByUser) }
                guard effectNow == .asksOnTheCard(screenStepEffect) else {
                    recordAuditEntry(for: freshlyResolvedAction, approvalProvenance: approvalProvenance, outcome: .screenChanged)
                    if effectNow == .unreadableTerminalLine {
                        return performance(.handedToUser(reason: TerminalCommandRules.unreadableLineReason))
                    }
                    if effectNow == .unreadableSaveDestination {
                        return performance(.handedToUser(reason: SaveDialogRules.unreadableDestinationReason))
                    }
                    let changedReason: String
                    switch screenStepEffect {
                    case .terminalCommand: changedReason = TerminalCommandRules.changedLineReason
                    case .protectedSave: changedReason = SaveDialogRules.changedDestinationReason
                    }
                    return performance(.notPerformed(reason: changedReason))
                }
                resolvedAction = freshlyResolvedAction
                resolvedTargetScreenshotPixel = resolvedAction.appKitTargetPoint.map { screenCapture.screenshotPixel(fromAppKitGlobalPoint: $0) }
                var allowedAction = resolvedAction
                allowedAction.screenStepEffectAllowedOnItsCard = screenStepEffect
                let firedStep = await fireActionInComputerUseRun(
                    allowedAction,
                    approvalProvenance: approvalProvenance,
                    stepDescription: stepDescription,
                    turnToken: turnToken
                )
                var firedStepPerformance = performance(firedStep.outcome, receipt: firedStep.receipt)
                if case .handedToUser = firedStep.outcome {
                    firedStepPerformance.screenUnavailability = screenUnavailability
                }
                return firedStepPerformance
            case .notAllowed:
                askedForApproval = true
                recordAuditEntry(for: resolvedAction, approvalProvenance: runApproval.approvalProvenance, outcome: .declinedOrDropped)
                return performance(.declinedByUser)
            case .timedOut:
                askedForApproval = true
                recordAuditEntry(for: resolvedAction, approvalProvenance: runApproval.approvalProvenance, outcome: .declinedOrDropped)
                return performance(.approvalTimedOut)
            case .stopped:
                return performance(.stoppedByUser)
            case let .refused(reason):
                recordAuditEntry(for: resolvedAction, approvalProvenance: runApproval.approvalProvenance, outcome: .handedToUser)
                return performance(.handedToUser(reason: reason + " — your step"))
            }
        }

        let targetApplicationBundleIdentifier = resolvedAction.openedApplicationBundleIdentifier
            ?? resolvedAction.targetElementFacts?.owningApplicationBundleIdentifier
            ?? resolvedAction.frontmostApplicationBundleIdentifier
        // A drag into another app (onto the Dock's Trash, say) leaves too.
        let dropApplicationBundleIdentifier = resolvedAction.dragDropTargetElementFacts?.owningApplicationBundleIdentifier
        let stepLeavesApprovedApplications = runApproval.isApproved
            && (!runApproval.coversApplication(targetApplicationBundleIdentifier) || !runApproval.coversApplication(dropApplicationBundleIdentifier))
        var needsApproval = executionMode.stepNeedsApproval(
            requiresExplicitConfirmation: resolvedAction.requiresExplicitConfirmation,
            isRunApproved: runApproval.isApproved,
            asksBeforeFirstStep: runApproval.asksBeforeFirstStep,
            stepLeavesApprovedApplications: stepLeavesApprovedApplications,
            asksInEveryMode: resolvedAction.asksInEveryMode
        )
        // A high-impact step that won't be shown on a card is held once for
        // the screen agent to check; past three holds the user is asked.
        // The held step sent again fires only if it still resolves to the
        // same effect and target (a re-sorted list can put another control
        // under the same id or point).
        if !needsApproval, let highImpactContext {
            let isCheckedReissue = highImpactContext.heldStepBeingReissued.map { heldStep in
                HighImpactStepCheck.reissueStillMatches(
                    heldStep,
                    consequentialEffect: resolvedAction.consequentialEffect,
                    targetTitle: resolvedAction.targetElementFacts?.title,
                    targetRole: resolvedAction.targetElementFacts?.role
                )
            } ?? false
            if !isCheckedReissue {
                switch HighImpactStepCheck.shouldHold(
                    consequentialEffect: resolvedAction.consequentialEffect,
                    agentFlaggedHighImpact: highImpactContext.agentFlaggedHighImpact,
                    userApprovedThisStepOnACard: false,
                    holdsSoFarThisSubtask: highImpactContext.holdsSoFarThisSubtask
                ) {
                case .fire:
                    break
                case .hold:
                    var heldPerformance = performance(.heldForCheck(effect: resolvedAction.consequentialEffect))
                    heldPerformance.heldStep = HighImpactHeldStep(
                        consequentialEffect: resolvedAction.consequentialEffect,
                        targetTitle: resolvedAction.targetElementFacts?.title,
                        targetRole: resolvedAction.targetElementFacts?.role
                    )
                    return heldPerformance
                case .askTheUser:
                    needsApproval = true
                }
            }
        }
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
            approvalWaitSeconds += Date().timeIntervalSince(approvalRequestedAt)
            // The card was dropped because the Mac slept or locked.
            if let screenUnavailability {
                return refusalForUnavailableScreen(screenUnavailability, resolvedAction: resolvedAction)
            }
            guard let approvalProvenance else {
                let approvalTimedOut = lastRunApprovalTimedOut
                lastRunApprovalTimedOut = false
                return performance(approvalTimedOut ? .approvalTimedOut : .declinedByUser)
            }
            guard turnToken == currentTurnToken, !Task.isCancelled else { return performance(.stoppedByUser) }
            runApproval.recordApproval(approvalProvenance, applicationBundleIdentifier: targetApplicationBundleIdentifier)
            runApproval.recordApproval(approvalProvenance, applicationBundleIdentifier: dropApplicationBundleIdentifier)
            // Clicking Confirm or holding push-to-talk to answer isn't taking over.
            if computerUseRunLastStepEndedAt != nil {
                computerUseRunLastStepEndedAt = computerUseRunClock()
            }

            // A browser click: its element, found and hit-tested again.
            if let recheckBrowserClickAfterAsking {
                let recheckRefusal = await recheckBrowserClickAfterAsking()
                guard turnToken == currentTurnToken, !Task.isCancelled else { return performance(.stoppedByUser) }
                if let recheckRefusal {
                    recordAuditEntry(for: resolvedAction, approvalProvenance: approvalProvenance, outcome: .screenChanged)
                    return performance(.notPerformed(reason: recheckRefusal))
                }
            }
            // Approval is bound to what was shown: the target is checked
            // again now, since waiting for an answer takes time.
            let freshlyResolvedAction: ResolvedScreenAction
            switch await resolveForThisRun() {
            case let .refused(reason):
                return performance(.notPerformed(reason: reason))
            case let .resolved(resolution):
                freshlyResolvedAction = resolution
            }
            guard freshlyResolvedAction.targetsSameElement(as: resolvedAction) else {
                recordAuditEntry(for: freshlyResolvedAction, approvalProvenance: approvalProvenance, outcome: .screenChanged)
                return performance(.notPerformed(reason: "the screen changed while waiting for the user's okay, so nothing was done. take a new screenshot."))
            }
            if case let .usersStep(reason) = freshlyResolvedAction.consentDecision {
                recordAuditEntry(for: freshlyResolvedAction, approvalProvenance: approvalProvenance, outcome: .handedToUser)
                return performance(.handedToUser(reason: reason))
            }
            if let levelRefusal = appAccessLevelRefusal(for: freshlyResolvedAction, runApplication: runApplication) {
                recordAuditEntry(for: freshlyResolvedAction, approvalProvenance: approvalProvenance, outcome: .notPerformed)
                return performance(.notPerformed(reason: levelRefusal))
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
        } else if case let .writeClipboard(clipboardText) = firedAction.action.withoutModifierKeys {
            actionDescription = ComputerUseRunTraceStep.clipboardRecordLine(characterCount: clipboardText.count)
        } else {
            let cleanedTitle = targetElementFacts?.title
                .map { AccessibilitySnapshotFormatter.cleanedScreenText($0, hidesPersonalNumbers: hidesPersonalNumbers) }
                .flatMap { $0.isEmpty ? nil : $0 }
            actionDescription = ResolvedScreenAction.descriptionWithoutTypedText(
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
        lastRunApprovalTimedOut = false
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

    /// Why the step's apps' levels (Settings › Privacy and permissions)
    /// don't allow it, for the screen agent; nil when they do.
    func appAccessLevelRefusal(for resolvedAction: ResolvedScreenAction, runApplication: ComputerUseRunApplication?) -> String? {
        AppAccessLevelPolicy.refusal(
            for: resolvedAction,
            runApplicationBundleIdentifier: runApplication?.bundleIdentifier,
            levelOfApplication: { [appAccessLevelOfApplication] bundleIdentifier in appAccessLevelOfApplication(bundleIdentifier) },
            applicationName: applicationDisplayName,
            anyApplicationIsBelowFull: anyApplicationIsBelowFull()
        ).map(Self.appAccessLevelRefusalForTheScreenAgent)
    }

    /// A level refusal with what the agent should do about it.
    static func appAccessLevelRefusalForTheScreenAgent(_ refusalText: String) -> String {
        refusalText + " " + AppAccessLevelPolicy.screenAgentAdvice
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
        stopRequestedBecauseUserTookControl = false
        stopRequestedBecauseUserSpokeToTheRun = false
        isRunningActions = true
        isFiringComputerUseRunStep = true
        // Push-to-talk went down (or its words are on the way) after this
        // step was checked: it gives way before anything is posted.
        if case .speaking = userAddressingTheRun?.kind {
            stopRequestedBecauseUserSpokeToTheRun = true
            isStopRequested = true
        }
        emitCompanionEvent?(.actionsStarted(summary: stepDescription))
        userInterruptionMonitor.onEscapePressed = { [weak self] in
            self?.handleEscapeWhileActing()
        }
        userInterruptionMonitor.onUserTookControl = { [weak self] in
            guard let self, self.isRunningActions, !self.isStopRequested else { return }
            self.stopRequestedBecauseUserTookControl = true
            self.stopRunningActions(spokenReason: String(localized: "okay, you've got it.", comment: "Spoken when the user takes over the screen."))
        }
        userInterruptionMonitor.isInputForElfhubWhileAddressingTheRun = { [weak self] eventType, coreGraphicsLocation in
            self?.usersInputGoesToElfhubWhileAddressingTheRun(eventType: eventType, coreGraphicsLocation: coreGraphicsLocation) ?? false
        }
        // An element step never uses the pointer or keys, so the user's own
        // input doesn't stop it (Esc still does); it's noticed at the next
        // step instead, as working alongside.
        let isElementStep = resolvedAction.action.leavesThePointerAndKeysAlone
        // The first element step after the user handed over the mouse: it's
        // theirs again, and the pill says so.
        if isElementStep && computerUseRunInputState.userHandedOverTheMouse {
            emitCompanionEvent?(.actionsStarted(summary: String(
                localized: "back to you · \(stepDescription)",
                comment: "Status pill: the mouse is the user's again; the argument is the step."
            )))
        }
        let elementStepStartedAt = Date()
        userInterruptionMonitor.start(mode: Self.interruptionMonitorMode(forElementStep: isElementStep))
        defer {
            userInterruptionMonitor.stop()
            isRunningActions = false
            isFiringComputerUseRunStep = false
            computerUseRunLastStepEndedAt = isElementStep ? elementStepStartedAt : computerUseRunClock()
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
            // Nothing fired: the user speaking to the run lets it go on after
            // their words; a takeover pauses the run; Esc or a newer turn stops it.
            let isStillThisTurn = !Task.isCancelled && turnToken == currentTurnToken
            if stopRequestedBecauseUserSpokeToTheRun && isStillThisTurn {
                return (.gaveWayToTheUsersWords(mayHavePartlyHappened: false), nil)
            }
            let tookOverBeforeFiring = stopRequestedBecauseUserTookControl && isStillThisTurn
            return (tookOverBeforeFiring ? .userTookOver : .stoppedByUser, nil)
        }

        let delivery = await perform(resolvedAction)
        // Only a step that really went through changes how the user's input
        // stands (an element step gives the mouse back); one stopped before
        // its events or refused at delivery leaves it as it was.
        if delivery == .performed {
            computerUseRunInputState.noteStepFired(isElementStep: isElementStep)
            consentedStepPerformed.send(currentTurnConversationIdentifier)
        }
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
        let isStillThisTurn = !Task.isCancelled && turnToken == currentTurnToken
        if isStopRequested && stopRequestedBecauseUserSpokeToTheRun && isStillThisTurn {
            // Push-to-talk stopped only this step. One done in full before the
            // stop landed is a performed step like any other.
            if delivery != .performed {
                recordAuditEntry(
                    for: resolvedAction,
                    approvalProvenance: approvalProvenance,
                    outcome: delivery.postedNothing ? .stoppedByUser : .stoppedWhileFiring
                )
                return (.gaveWayToTheUsersWords(mayHavePartlyHappened: !delivery.postedNothing), nil)
            }
        } else if isStopRequested && delivery.postedNothing {
            // Stopped while it waited for the keys: nothing fired.
            recordAuditEntry(for: resolvedAction, approvalProvenance: approvalProvenance, outcome: .stoppedByUser)
            let tookOverBeforeFiring = stopRequestedBecauseUserTookControl && isStillThisTurn
            return (tookOverBeforeFiring ? .userTookOver : .stoppedByUser, nil)
        } else if isStopRequested {
            // The stop landed after the events may already have been posted,
            // so the model is told it may have happened, never "not executed".
            recordAuditEntry(for: resolvedAction, approvalProvenance: approvalProvenance, outcome: .stoppedWhileFiring)
            return (.stoppedWhileFiring, nil)
        }
        if delivery == .modifierKeysHeld {
            // The user kept a modifier key down: nothing was posted, and the
            // model may try again.
            recordAuditEntry(for: resolvedAction, approvalProvenance: approvalProvenance, outcome: .notPerformed)
            return (.notPerformed(reason: Self.modifierKeysHeldReason), nil)
        }
        if case let .refusedWithReason(reason, isUsersStep) = delivery {
            recordAuditEntry(for: resolvedAction, approvalProvenance: approvalProvenance, outcome: isUsersStep ? .handedToUser : .notPerformed)
            return (isUsersStep ? .handedToUser(reason: reason) : .notPerformed(reason: reason), nil)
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

    /// Resolves one action against the screen as it is right now: where it
    /// lands, which real element is there (or has keyboard focus, for
    /// keystrokes), which app is in front, and how much consent it needs.
    func resolveSingleAction(
        _ action: CompanionScreenAction,
        screenCaptures: [CompanionScreenCapture],
        userUtterance: String,
        /// What the user said to the screen agent since (ScreenAgentSteering).
        steeringWords: [String] = [],
        readElementFacts: @MainActor (CGPoint?) async -> AccessibilityElementFacts? = { coreGraphicsPoint in
            if let coreGraphicsPoint {
                return await AccessibilityElementLocator.elementFacts(atCoreGraphicsGlobalPoint: coreGraphicsPoint)
            }
            return await AccessibilityElementLocator.focusedElementFacts()
        },
        frontmostApplicationBundleIdentifier: String? = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
        /// A menu path's item in the front app's menu bar, with its
        /// shortcut: a quit or log out is known by it in any language.
        readChosenMenuItemFacts: @MainActor ([String]) async -> AccessibilityElementFacts? = { path in
            await MenuBarCommandPerformer.chosenMenuItemFactsInFrontmostApplication(path: path)
        },
        /// The app whose window is at a point, for a pointer step with no
        /// element read there (app levels).
        readWindowOwnerAtPoint: @MainActor (CGPoint) -> String? = { coreGraphicsPoint in
            WindowOwnerAtPoint.bundleIdentifier(atCoreGraphicsGlobalPoint: coreGraphicsPoint)
        }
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
        // What the latest browser outline said about the same control (a
        // secret field, a submit button's form): the pointer path keeps the
        // browser path's hard lines.
        if let webPageControlFactsForPointerSteps {
            targetElementFacts = targetElementFacts.map(webPageControlFactsForPointerSteps.enriched)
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

        var chosenMenuItemFacts: AccessibilityElementFacts?
        if case let .chooseMenuItem(path) = action {
            chosenMenuItemFacts = await readChosenMenuItemFacts(path)
        }

        // The app the keys or the menu go to, by name, for "quit Notes".
        let targetApplicationBundleIdentifier = targetElementFacts?.owningApplicationBundleIdentifier ?? frontmostApplicationBundleIdentifier
        var consentContext = ScreenActionConsentContext(
            action: action,
            targetElementFacts: targetElementFacts,
            frontmostApplicationBundleIdentifier: isOpenStep ? openedApplicationBundleIdentifier : frontmostApplicationBundleIdentifier,
            isTargetApplicationPrivacyBlocked: isTargetApplicationPrivacyBlocked,
            userUtterance: userUtterance,
            isSecureEventInputActive: isSecureEventInputActive(),
            dragDropTargetElementFacts: dragDropTargetElementFacts,
            isTargetWebsitePrivate: isWebsitePrivate(targetElementFacts?.webPageHost)
                || isWebsitePrivate(dragDropTargetElementFacts?.webPageHost)
                || isWebsitePrivate(openedWebsiteHost),
            targetApplicationName: targetApplicationBundleIdentifier.map(applicationDisplayName),
            steeringWords: steeringWords
        )
        consentContext.chosenMenuItemFacts = chosenMenuItemFacts
        if ConsentPolicy.systemCommand(of: action) == .switchApplication {
            consentContext.runningApplicationNames = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular }
                .compactMap(\.localizedName)
        }
        let consentJudgement = consentDecisionAndConsequentialEffect(
            for: consentContext,
            appKitTargetPoint: appKitTargetPoint,
            coreGraphicsDragEndPoint: coreGraphicsDragEndPoint
        )

        var resolvedAction = ResolvedScreenAction(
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
        resolvedAction.chosenMenuItemFacts = chosenMenuItemFacts
        if targetElementFacts == nil, let coreGraphicsTargetPoint {
            resolvedAction.windowOwnerBundleIdentifierAtTargetPoint = readWindowOwnerAtPoint(coreGraphicsTargetPoint)
        }
        if dragDropTargetElementFacts == nil, let coreGraphicsDragEndPoint {
            resolvedAction.windowOwnerBundleIdentifierAtDragEndPoint = readWindowOwnerAtPoint(coreGraphicsDragEndPoint)
        }
        return resolvedAction
    }

    // MARK: - elfhub's own window

    nonisolated static let ownWindowCoversTargetReason = "my own window is covering that spot, so i can't click there. move it aside and say continue."
    nonisolated static let ownWindowHasKeyboardReason = "my own window has the keyboard, so what i type would go into elfhub. click where it should go and say continue."

    /// Whether Secure Event Input is on now, as a step is judged. Replaced in tests.
    /// The latest browser outline's controls (WebPageControlFacts), set by
    /// the screen agent each time it reads one and kept after the user's
    /// turn: every step's target is matched against them. Cleared when a
    /// run begins.
    var webPageControlFactsForPointerSteps: WebPageControlFacts?

    var isSecureEventInputActive: () -> Bool = {
        IsSecureEventInputEnabled()
    }

    /// Whether the user keeps a website private (Settings), as a step is
    /// judged. Replaced in tests.
    var isWebsitePrivate: (String?) -> Bool = { host in
        PrivateWebsiteList.shared.isPrivate(host: host)
    }

    /// The level the user set for an app in Settings (full unless they
    /// lowered it). Replaced in tests.
    var appAccessLevelOfApplication: (String?) -> AppAccessLevel = { bundleIdentifier in
        AppAccessLevelStore.shared.level(forBundleIdentifier: bundleIdentifier)
    }

    /// Whether the user set any app below full. Replaced in tests.
    var anyApplicationIsBelowFull: () -> Bool = {
        !AppAccessLevelStore.shared.limitedApplications.isEmpty
    }

    /// An app's name, for level refusals and for "quit Notes" in the user's
    /// words. Replaced in tests.
    var applicationDisplayName: (String) -> String = { bundleIdentifier in
        ScreenCapturePrivacyBlocklist.displayName(forBundleIdentifier: bundleIdentifier)
    }

    /// Reads the line a Return would run in a terminal (A2). The unit-test
    /// host's never finds a terminal; tests put in their own.
    var terminalCommandLineReader: TerminalCommandLineReading = CompanionManager.isRunningUnitTests
        ? NoTerminalCommandLineReader()
        : LiveTerminalCommandLineReader()

    /// Reads where a Save dialog would save (A2). The unit-test host's never
    /// finds a dialog; tests put in their own.
    var saveDialogDestinationReader: SaveDialogDestinationReading = CompanionManager.isRunningUnitTests
        ? NoSaveDialogDestinationReader()
        : LiveSaveDialogDestinationReader()

    /// Asks on the approval card before a screen step that has one of its own
    /// (a terminal line, a protected save), for the Elf whose tool context it
    /// is (set by CompanionManager through ElfEffectApprovalGate; tests put
    /// in their own). Nil: no card can be shown, so such a step is the user's.
    var askOnTheApprovalCardBeforeAStep: (@MainActor (ScreenStepEffect, ElfToolContext?) async -> ElfEffectScreenStepAnswer)?

    /// Presses a key combo. Replaced in tests, which never post real events.
    var postKeyCombo: @MainActor (String) async -> Bool = { comboString in
        await ScreenActionSynthesizer.performKeyCombo(comboString: comboString)
    }

    /// The clipboard's text, for a paste into a terminal. Replaced in tests.
    var clipboardTextForPaste: @MainActor () -> String? = {
        ComputerUsePasteboards.forThisProcess().string()
    }

    /// Whether keys would go to elfhub: it is the frontmost app, or one of its non-activating panels is key. Replaced in tests.
    var ownWindowHasKeyboardFocus: () -> Bool = {
        NSApp.keyWindow != nil
            || NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
    }

    /// Waits up to half a second until the user holds no modifier key; false
    /// when one is still held (the step then posts nothing). Replaced in tests.
    var waitUntilNoModifierKeyIsHeld: @MainActor () async -> Bool = {
        await ScreenActionSynthesizer.waitUntilNoModifierKeyIsHeld()
    }

    /// Whether a step posts key or pointer events (a click may still be an
    /// Accessibility press, but can fall back to a real one), so it first
    /// waits for the user's modifier keys to come up. Element steps, menu
    /// items, opening an app or a site and the clipboard post none.
    nonisolated static func stepPostsKeyOrPointerEvents(_ action: CompanionScreenAction) -> Bool {
        switch action {
        case .click, .doubleClick, .tripleClick, .rightClick, .scroll, .drag, .moveMouse, .type, .key, .withModifierKeys:
            return true
        case .pressElement, .setElementText, .chooseMenuItem, .openApplication, .openWebsite, .writeClipboard,
             .fillBrowserField, .scrollBrowserElementIntoView:
            return false
        }
    }

    /// Why a step wasn't done when a modifier key stayed down, for the model.
    nonisolated static let modifierKeysHeldReason =
        "a modifier key (⌘, ⌃, ⌥, ⇧ or fn) was held down, so nothing was pressed. take a screenshot and try the step again."

    /// Whether elfhub's key window covers this Core Graphics global point. Replaced in tests.
    var ownKeyWindowContainsPoint: (_ coreGraphicsGlobalPoint: CGPoint) -> Bool = { coreGraphicsGlobalPoint in
        guard let keyWindow = NSApp.keyWindow else { return false }
        return keyWindow.frame.contains(GlobalCoordinateSpaceConversion.appKitPoint(fromCoreGraphicsGlobalPoint: coreGraphicsGlobalPoint))
    }

    /// Whether the user's input during a step goes to elfhub's own key
    /// window while they address the run (they focused the chat's composer
    /// or are typing there): keys while elfhub has the keyboard, a click or
    /// a move over its key window. Such input isn't taking over.
    func usersInputGoesToElfhubWhileAddressingTheRun(eventType: CGEventType, coreGraphicsLocation: CGPoint) -> Bool {
        guard userAddressingTheRun != nil else { return false }
        switch eventType {
        case .keyDown, .keyUp, .flagsChanged:
            return ownWindowHasKeyboardFocus()
        default:
            return ownKeyWindowContainsPoint(coreGraphicsLocation)
        }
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
        // A menu command goes to the app in front: never elfhub's own.
        case .type, .key, .writeClipboard, .chooseMenuItem:
            return ownWindowHasKeyboardFocus ? ownWindowHasKeyboardReason : nil
        // Opening an app or a website has no point to land on; an element
        // step acts on a control of the run's app (never elfhub's: its
        // window is never listed with ids).
        // A browser fill or scroll-to goes through the extension to the
        // browser's page, never to elfhub's window.
        case .moveMouse, .openApplication, .openWebsite, .pressElement, .setElementText, .fillBrowserField, .scrollBrowserElementIntoView:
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
        // Putting text on the clipboard is judged like typing: by the
        // focused element (a password field), the app and the page.
        // A menu command acts on the app in front and its focused element
        // (Paste into a password field), so it's judged the same way.
        case .type, .key, .writeClipboard, .chooseMenuItem: return true
        // An element step is judged by its own element, read when it fires.
        case .click, .doubleClick, .scroll, .rightClick, .tripleClick, .drag, .moveMouse, .openApplication, .openWebsite,
             .pressElement, .setElementText, .fillBrowserField, .scrollBrowserElementIntoView: return false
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
        case .type, .key, .openApplication, .openWebsite, .writeClipboard, .chooseMenuItem, .pressElement, .setElementText,
             .fillBrowserField, .scrollBrowserElementIntoView:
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
        case .type, .key, .openApplication, .openWebsite, .writeClipboard, .chooseMenuItem, .setElementText, .fillBrowserField:
            return nil
        case let .scrollBrowserElementIntoView(_, elementName):
            return elementName
        case let .pressElement(_, title):
            return title
        case let .withModifierKeys(_, innerAction):
            return modelLabel(of: innerAction)
        }
    }

    private func summarize(_ resolvedActions: [ResolvedScreenAction]) -> String {
        resolvedActions.map { $0.humanReadableDescription }.joined(separator: ", then ")
    }

    // MARK: - Action log

    /// Where action-log entries go. Replaced in tests.
    var recordComputerUseAuditEntry: (ComputerUseAuditEntry) -> Void = { auditEntry in
        ComputerUseAuditLog.shared.record(auditEntry)
    }

    private func recordAuditEntry(
        for resolvedAction: ResolvedScreenAction,
        approvalProvenance: ScreenActionApprovalProvenance?,
        outcome: ComputerUseAuditOutcome
    ) {
        recordComputerUseAuditEntry(ComputerUseAuditEntry(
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

// MARK: - Element steps (press_control, set_text)

/// An element step resolved against its control as it is now, or why it
/// can't run (the model is told and can try another way).
enum ElementActionResolution {
    case resolved(ResolvedScreenAction)
    case refused(reason: String)
}

extension CompanionScreenAction {
    /// press_control or set_text: acts through Accessibility on a listed
    /// control, without the pointer or the keyboard.
    var isElementAction: Bool {
        switch self {
        case .pressElement, .setElementText: return true
        default: return false
        }
    }

    /// browser_fill or browser_scroll_to: done through the browser extension.
    var isBrowserElementStep: Bool {
        switch self {
        case .fillBrowserField, .scrollBrowserElementIntoView: return true
        default: return false
        }
    }

    /// Uses neither the pointer nor the keys (an element step, a browser
    /// scroll-to): the user's own input doesn't stop it, and they count as
    /// working alongside rather than taking over. A browser fill takes the
    /// page's keyboard focus, so it counts as typing.
    var leavesThePointerAndKeysAlone: Bool {
        if case .fillBrowserField = self { return false }
        return isElementAction || isBrowserElementStep
    }

    /// The control's id, for press_control and set_text.
    var elementIdentifier: String? {
        switch self {
        case let .pressElement(identifier, _), let .setElementText(identifier, _): return identifier
        default: return nil
        }
    }
}

extension ScreenActionCoordinator {
    static let elementNotListedReason = "that id isn't in the latest controls list. take a new screenshot and use an id from its list."
    static let elementInWebContentReason = "that control is inside a web page; use click_element (after read_page) or click it."
    static let elementInBrowserReason = "in a browser, controls aren't pressed by id; use click_element (after read_page) or click."
    static let elementGoneReason = "that control isn't there any more. take a new screenshot."
    static let elementChangedReason = "that control changed since the list (its title isn't the same), so nothing was done. take a new screenshot."
    static let elementCantTakeTextReason = "set_text is for text fields; that control isn't one. click it and type, or use another control."

    /// Reads the control's facts now (off the main thread) and judges it.
    func resolveElementActionNow(
        _ action: CompanionScreenAction,
        registeredElement: AccessibilityRegisteredElement?,
        userUtterance: String,
        steeringWords: [String] = []
    ) async -> ElementActionResolution {
        guard let registeredElement else { return .refused(reason: Self.elementNotListedReason) }
        let elementHandle = registeredElement.handle
        let liveFacts = await Task.detached(priority: .userInitiated) { elementHandle.currentFacts() }.value
        return Self.resolveElementAction(
            action,
            registeredElement: registeredElement,
            liveFacts: liveFacts,
            userUtterance: userUtterance,
            steeringWords: steeringWords,
            isSecureEventInputActive: isSecureEventInputActive(),
            isApplicationPrivacyBlocked: { ScreenCapturePrivacyBlocklist.shared.isBlocked(bundleIdentifier: $0) },
            isWebsitePrivate: isWebsitePrivate
        )
    }

    /// The pure judgement: refused in web content, in a browser, when the
    /// control is gone or changed (or set_text on a control that takes no
    /// text); otherwise consent judged like a click (press) or typing
    /// (set_text) on that control, in its own app — not the app in front.
    static func resolveElementAction(
        _ action: CompanionScreenAction,
        registeredElement: AccessibilityRegisteredElement,
        liveFacts: AccessibilityElementFacts?,
        userUtterance: String,
        steeringWords: [String] = [],
        isSecureEventInputActive: Bool,
        isApplicationPrivacyBlocked: (String?) -> Bool,
        isWebsitePrivate: (String?) -> Bool
    ) -> ElementActionResolution {
        if registeredElement.isInWebContent || liveFacts?.isInsideWebContent == true {
            return .refused(reason: elementInWebContentReason)
        }
        let applicationBundleIdentifier = liveFacts?.owningApplicationBundleIdentifier
            ?? registeredElement.application.bundleIdentifier
        if AccessibilityElementLocator.isBrowser(bundleIdentifier: applicationBundleIdentifier) {
            return .refused(reason: elementInBrowserReason)
        }
        guard let liveFacts else { return .refused(reason: elementGoneReason) }
        // A password field is the user's step whatever its title says now.
        // (Only when both titles are known: an empty one can't be compared.)
        let listedTitle = normalizedTitle(registeredElement.element.title)
        let currentTitle = normalizedTitle(liveFacts.title)
        if !liveFacts.isSecureTextField, !listedTitle.isEmpty, !currentTitle.isEmpty, listedTitle != currentTitle {
            return .refused(reason: elementChangedReason)
        }
        if case .setElementText = action, !liveFacts.isSecureTextField, !acceptsText(role: liveFacts.role) {
            return .refused(reason: elementCantTakeTextReason)
        }
        let consentContext = ScreenActionConsentContext(
            action: action,
            targetElementFacts: liveFacts,
            frontmostApplicationBundleIdentifier: applicationBundleIdentifier,
            isTargetApplicationPrivacyBlocked: isApplicationPrivacyBlocked(applicationBundleIdentifier),
            userUtterance: userUtterance,
            isSecureEventInputActive: isSecureEventInputActive,
            isTargetWebsitePrivate: isWebsitePrivate(liveFacts.webPageHost),
            steeringWords: steeringWords
        )
        var resolvedAction = ResolvedScreenAction(
            action: action,
            coreGraphicsTargetPoint: nil,
            appKitTargetPoint: nil,
            displayFrame: nil,
            targetElementFacts: liveFacts,
            frontmostApplicationBundleIdentifier: applicationBundleIdentifier,
            consentDecision: ConsentPolicy.evaluate(consentContext),
            consequentialEffect: ConsentPolicy.consequentialEffect(of: consentContext)
        )
        resolvedAction.elementHandle = registeredElement.handle
        return .resolved(resolvedAction)
    }

    /// The pure judgement of a browser fill or scroll-to: consent judged on
    /// the outline's element as it is (typing for a fill, a scroll for a
    /// scroll-to), in the browser, on the page's site.
    static func resolveBrowserElementStep(
        _ action: CompanionScreenAction,
        target: BrowserElementStepTarget,
        userUtterance: String,
        steeringWords: [String] = [],
        isSecureEventInputActive: Bool,
        isApplicationPrivacyBlocked: (String?) -> Bool,
        isWebsitePrivate: (String?) -> Bool
    ) -> ResolvedScreenAction {
        let elementFacts = target.elementFacts
        let browserBundleIdentifier = elementFacts.owningApplicationBundleIdentifier
        let consentContext = ScreenActionConsentContext(
            action: action,
            targetElementFacts: elementFacts,
            frontmostApplicationBundleIdentifier: browserBundleIdentifier,
            isTargetApplicationPrivacyBlocked: isApplicationPrivacyBlocked(browserBundleIdentifier),
            userUtterance: userUtterance,
            isSecureEventInputActive: isSecureEventInputActive,
            isTargetWebsitePrivate: isWebsitePrivate(elementFacts.webPageHost),
            steeringWords: steeringWords
        )
        var resolvedAction = ResolvedScreenAction(
            action: action,
            coreGraphicsTargetPoint: nil,
            appKitTargetPoint: nil,
            displayFrame: nil,
            targetElementFacts: elementFacts,
            frontmostApplicationBundleIdentifier: browserBundleIdentifier,
            consentDecision: ConsentPolicy.evaluate(consentContext),
            consequentialEffect: ConsentPolicy.consequentialEffect(of: consentContext)
        )
        resolvedAction.browserElementDelivery = target.deliver
        return resolvedAction
    }

    /// Presses the control or sets its text — the only things an element
    /// step does (no pointer, no keys); set_text first re-checks Secure
    /// Event Input and the field.
    nonisolated static func deliverElementAction(
        _ action: CompanionScreenAction,
        to elementHandle: AccessibilityActionableElement,
        isSecureEventInputActive: Bool
    ) async -> (performed: Bool, refusal: String?) {
        switch action {
        case .pressElement:
            let didPress = await Task.detached(priority: .userInitiated) { elementHandle.press() }.value
            return (didPress, nil)
        case let .setElementText(_, text):
            if let refusal = await setTextRefusalAtDelivery(of: elementHandle, isSecureEventInputActive: isSecureEventInputActive) {
                return (false, refusal)
            }
            let didSetText = await Task.detached(priority: .userInitiated) { elementHandle.setTextValue(text) }.value
            return (didSetText, nil)
        default:
            return (false, nil)
        }
    }

    /// set_text at the moment of setting: never under Secure Event Input
    /// or into a password field.
    nonisolated static func setTextRefusalAtDelivery(of elementHandle: AccessibilityActionableElement, isSecureEventInputActive: Bool) async -> String? {
        if isSecureEventInputActive {
            return "secure keyboard entry is on right now, usually because a password field is active, so please type that part yourself."
        }
        let liveFacts = await Task.detached(priority: .userInitiated) { elementHandle.currentFacts() }.value
        if liveFacts?.isSecureTextField == true {
            return "that's a password field, so please fill it in yourself."
        }
        return nil
    }

    private static func normalizedTitle(_ title: String?) -> String {
        (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func acceptsText(role: String?) -> Bool {
        ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role ?? "")
    }
}

// MARK: - Asking for the mouse (the background lane)

/// The mouse card's question, while a step waits for the user's mouse and
/// keyboard.
/// A secret field is the user's turn (ComputerUseSession): its words for
/// the card, which has a Continue button the run reads.
struct PendingUsersTurn: Identifiable, Equatable {
    let id: UUID
    /// "Your turn: enter the password in shop.example — …", never a value.
    let text: String
}

struct PendingMouseHandOff: Identifiable, Equatable {
    let id = UUID()
    /// The step that needs them ("click “Save”"), for the card.
    let stepDescription: String
}

enum MouseHandOffAnswer: Equatable {
    case goAhead
    case notNow
    case timedOut
}

enum MouseHandOffDecision {
    /// True for a step that needs the pointer or the keyboard (a click,
    /// drag, scroll, key, typing, a menu command, or opening an app or a
    /// site, which takes the front) while the user works alongside and
    /// hasn't handed them over. Element steps and putting text on the
    /// clipboard never need them.
    static func needsToAsk(step: CompanionScreenAction, inputState: ComputerUseRunInputState) -> Bool {
        guard inputState.userIsWorkingAlongside, !inputState.userHandedOverTheMouse else { return false }
        switch step {
        // A browser scroll-to moves neither the pointer nor a key. A fill
        // takes the page's keyboard focus, so it asks as typing does.
        case .pressElement, .setElementText, .writeClipboard, .scrollBrowserElementIntoView:
            return false
        default:
            return true
        }
    }
}

extension ScreenActionCoordinator {
    /// Shows the mouse card and waits for "Go ahead", "Not now" or its
    /// minute to pass (answered only by a click, never by a model or a
    /// spoken sentence). A cancelled turn answers "Not now".
    func requestMouseHandOff(stepDescription: String) async -> MouseHandOffAnswer {
        if let earlierHandOff = pendingMouseHandOff {
            finishMouseHandOff(earlierHandOff.id, answer: .notNow)
        }
        let handOff = PendingMouseHandOff(stepDescription: stepDescription)
        pendingMouseHandOff = handOff
        let timeoutTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.mouseHandOffWait(Self.mouseHandOffTimeoutSeconds)
            } catch {
                return
            }
            self.finishMouseHandOff(handOff.id, answer: .timedOut)
        }
        defer { timeoutTask.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    pendingMouseHandOff = nil
                    continuation.resume(returning: .notNow)
                    return
                }
                mouseHandOffContinuation = (handOff.id, continuation)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finishMouseHandOff(handOff.id, answer: .notNow)
            }
        }
    }

    /// Steps that land in whichever app is in front: a pointer step, a key,
    /// typing, a menu command or a paste. Opening an app or a site, element
    /// steps and putting text on the clipboard don't.
    static func stepGoesToTheApplicationInFront(_ action: CompanionScreenAction) -> Bool {
        switch action {
        case .openApplication, .openWebsite, .pressElement, .setElementText, .writeClipboard,
             .fillBrowserField, .scrollBrowserElementIntoView:
            return false
        default:
            return true
        }
    }

    /// Secure keyboard entry came on while a terminal line's or a protected save's card waited (a password prompt).
    static let secureKeyboardEntryAfterTheCardReason = "secure keyboard entry is on right now, usually because a password prompt is active, so please do that part yourself."

    static func runApplicationNotInFrontReason(_ runApplication: ComputerUseRunApplication) -> String {
        "\(runApplication.name ?? "the app you work in") couldn't be brought to the front, so nothing was done. open the app first (open_application), then try the step again."
    }

    /// Activates the app, then waits up to a second for it to be in front.
    static func activateAndWaitUntilInFront(_ application: ComputerUseRunApplication) async -> Bool {
        guard let runningApplication = NSRunningApplication(processIdentifier: application.processIdentifier),
              !runningApplication.isTerminated else { return false }
        runningApplication.activate()
        for _ in 0..<20 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier
    }

    /// The user's turn at a secret field: the card shows `text` with
    /// Continue until the run ends the turn; the pill says it too.
    func beginUsersTurn(text: String) -> UUID {
        let turnIdentifier = UUID()
        pendingUsersTurn = PendingUsersTurn(id: turnIdentifier, text: text)
        emitCompanionEvent?(.actionsStarted(summary: text))
        return turnIdentifier
    }

    /// The card's Continue: the waiting run picks up at its next look.
    func continueUsersTurn() {
        guard let pendingUsersTurn else { return }
        continuedUsersTurnIdentifiers.insert(pendingUsersTurn.id)
    }

    func usersTurnWasContinued(_ turnIdentifier: UUID) -> Bool {
        continuedUsersTurnIdentifiers.contains(turnIdentifier)
    }

    /// `resumesTheRun`: the page moved on, or the user pressed Continue or
    /// said "go on". The keys and clicks of their turn (the password, Sign
    /// in) are theirs then, not a takeover, so the run goes on.
    func endUsersTurn(_ turnIdentifier: UUID, resumesTheRun: Bool) {
        continuedUsersTurnIdentifiers.remove(turnIdentifier)
        if pendingUsersTurn?.id == turnIdentifier {
            pendingUsersTurn = nil
        }
        if resumesTheRun {
            forgiveTheUsersInputSoFar(now: computerUseRunClock())
        }
    }

    /// The card's buttons.
    func answerMouseHandOff(goAhead: Bool) {
        guard let pendingMouseHandOff else { return }
        finishMouseHandOff(pendingMouseHandOff.id, answer: goAhead ? .goAhead : .notNow)
    }

    private func finishMouseHandOff(_ handOffIdentifier: UUID, answer: MouseHandOffAnswer) {
        guard let waitingHandOff = mouseHandOffContinuation, waitingHandOff.handOffIdentifier == handOffIdentifier else { return }
        mouseHandOffContinuation = nil
        pendingMouseHandOff = nil
        waitingHandOff.continuation.resume(returning: answer)
    }
}

