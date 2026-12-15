//
//  ScreenLookTool.swift
//  elfhub
//
//  The screen on request. A turn holds one screenshot, taken when the
//  user's request ended (push-to-talk released, or Send pressed), and sends
//  it to the Elf only when the Elf asks with look_at_screen — or when the
//  user drew on it, which always goes with the first message. The first
//  look gets the held screenshot; every later one takes a fresh capture of
//  the same display, since the screen may have changed. The screenshot the
//  screen agent sends back after a hand-over counts too: pointing and marks
//  always land on the newest screenshot the Elf saw, and nowhere when it
//  saw none. Models without tool calling can't ask, so they keep getting
//  the screenshot with the message (see CompanionTurnPipeline).
//

import CoreGraphics
import Foundation

/// A voice turn's held screenshot that may still be being taken: started at
/// push-to-talk's release, so the turn never waits for it unless it needs
/// it now. Which display it shows is known at once (the one under the
/// cursor at key-up).
struct PendingHeldScreenCapture {
    let displayID: CGDirectDisplayID?
    let captureTask: Task<[CompanionScreenCapture]?, Never>

    /// Whether the turn can still use it: the user hasn't moved the mouse to
    /// another monitor since key-up (an unknown screen keeps it).
    static func isStillOnTheUsersScreen(heldCaptureDisplayID: CGDirectDisplayID?, cursorDisplayIDWhenTurnIsSent: CGDirectDisplayID?) -> Bool {
        guard let heldCaptureDisplayID, let cursorDisplayIDWhenTurnIsSent else { return true }
        return heldCaptureDisplayID == cursorDisplayIDWhenTurnIsSent
    }
}

/// What one turn's Elf has been shown of the screen, and how it gets more.
@MainActor
final class ScreenLookForTurn {
    /// Taken when the request ended, kept in memory, and dropped with the
    /// turn unless the Elf was shown it. Empty while a voice turn's capture
    /// is still pending, until the first look awaits it.
    private(set) var heldCaptures: [CompanionScreenCapture]
    /// A voice turn's key-up capture the turn didn't wait for: the first look
    /// awaits it (a fresh capture when it failed, or doesn't fit the model).
    private var pendingHeldCapture: PendingHeldScreenCapture?
    private let heldCapturesFitTheModel: ([CompanionScreenCapture]) -> Bool
    /// A capture of the held capture's display (the one under the cursor
    /// when there's none) at the Elf's image size, with the same privacy
    /// checks as every screenshot that leaves the Mac.
    let captureFreshScreen: () async throws -> CompanionScreenCapture
    /// How the Elf gives coordinates, for each screenshot's description.
    let coordinateConvention: ModelCoordinateConvention
    /// The login session's state now (locked, or another user's): nothing
    /// is captured then. Never the run's remembered sleep, which would
    /// refuse a look after the user unlocked.
    private let currentScreenUnavailability: () -> ComputerUseScreenUnavailability?

    /// The newest screenshot the Elf saw: pointing and marks land on it.
    /// Nil before it saw any, and again when the screen agent changed the
    /// screen and no new screenshot could be taken.
    private(set) var latestCaptureShownToElf: CompanionScreenCapture?
    /// The screen as the user asked, as the Elf saw it — the held capture
    /// (or the inked one) — saved with the question in chat. Nil when it
    /// never saw that one: it never looked, the held capture failed, or its
    /// first look came after the screen agent changed the screen.
    private(set) var firstCaptureShownToElf: CompanionScreenCapture?
    /// The held capture still shows the screen the Elf should see: nothing
    /// was shown yet and the screen agent hasn't changed the screen.
    private(set) var mayShowHeldCapture = true

    init(
        heldCaptures: [CompanionScreenCapture],
        pendingHeldCapture: PendingHeldScreenCapture? = nil,
        heldCapturesFitTheModel: @escaping ([CompanionScreenCapture]) -> Bool = { _ in true },
        coordinateConvention: ModelCoordinateConvention,
        currentScreenUnavailability: @escaping () -> ComputerUseScreenUnavailability? = { nil },
        captureFreshScreen: @escaping () async throws -> CompanionScreenCapture
    ) {
        self.heldCaptures = heldCaptures
        self.pendingHeldCapture = heldCaptures.isEmpty ? pendingHeldCapture : nil
        self.heldCapturesFitTheModel = heldCapturesFitTheModel
        self.coordinateConvention = coordinateConvention
        self.currentScreenUnavailability = currentScreenUnavailability
        self.captureFreshScreen = captureFreshScreen
    }

    /// The pending key-up capture, awaited now; nothing is kept when it
    /// failed or was sized for another model.
    private func heldCapturesAwaitingThePendingOne() async -> [CompanionScreenCapture] {
        guard heldCaptures.isEmpty, let pendingHeldCapture else { return heldCaptures }
        self.pendingHeldCapture = nil
        let pendingCaptures = await pendingHeldCapture.captureTask.value ?? []
        if !pendingCaptures.isEmpty, heldCapturesFitTheModel(pendingCaptures) {
            heldCaptures = pendingCaptures
        }
        return heldCaptures
    }

    var hasShownTheElfTheScreen: Bool {
        latestCaptureShownToElf != nil
    }

    /// The screenshot went with the first message (the user drew on it, or
    /// the model can't ask for it): the Elf has seen it.
    func recordCaptureAttachedToFirstMessage(_ attachedCapture: CompanionScreenCapture) {
        recordShown(attachedCapture, showsTheScreenAsTheUserAsked: true)
    }

    /// The screen agent acted, so the screen may have changed: what the Elf
    /// saw after it (nil when no screenshot could be taken) is the newest.
    func recordScreenAfterScreenAgentWork(_ captureShownToElf: CompanionScreenCapture?) {
        mayShowHeldCapture = false
        latestCaptureShownToElf = captureShownToElf
    }

    /// look_at_screen: the held capture the first time, a fresh one after.
    func look(toolContext: ElfToolContext) async throws -> ElfToolOutcome {
        // A locked screen or another user's session: nothing is captured or
        // shown (the held screenshot no longer shows what the user sees).
        if let screenUnavailability = currentScreenUnavailability() {
            return .failure(LookAtScreenTool.screenUnavailableReason(screenUnavailability))
        }
        let capture: CompanionScreenCapture
        let whatTheImageIs: String
        let availableHeldCaptures = mayShowHeldCapture ? await heldCapturesAwaitingThePendingOne() : []
        try Task.checkCancellation()
        let showsTheHeldCapture = mayShowHeldCapture && !availableHeldCaptures.isEmpty
        if showsTheHeldCapture, let heldCapture = availableHeldCaptures.first {
            capture = heldCapture
            whatTheImageIs = "here's the user's screen as it was when they finished asking"
        } else {
            do {
                capture = try await captureFreshScreen()
            } catch {
                try Task.checkCancellation()
                return .failure(LookAtScreenTool.captureFailedReason(error.localizedDescription))
            }
            whatTheImageIs = "here's the user's screen as it is now"
        }
        try Task.checkCancellation()
        // Locked while the picture was taken: it may show the lock screen.
        if let screenUnavailability = currentScreenUnavailability() {
            return .failure(LookAtScreenTool.screenUnavailableReason(screenUnavailability))
        }
        recordShown(capture, showsTheScreenAsTheUserAsked: showsTheHeldCapture)
        // What's on the screen can steer what the Elf writes next.
        toolContext.influencedBy.insert(.screen)
        let coordinateDescription = coordinateConvention.screenshotLabelSuffix(
            sentImageWidthInPixels: capture.screenshotWidthInPixels,
            sentImageHeightInPixels: capture.screenshotHeightInPixels
        )
        return ElfToolOutcome(
            // Said in the text too: Claude drops an image's label inside a tool result.
            resultText: whatTheImageIs + "; point_at and annotate now refer to this screenshot" + coordinateDescription + ".",
            image: LanguageModelImage(data: capture.imageData, label: capture.label + coordinateDescription),
            // Pointing always targets the newest screenshot the Elf saw, so
            // anything made before this one would land on the wrong image.
            invalidatesEarlierGuidance: true
        )
    }

    /// A fresh capture shows the screen later than the question, so only the
    /// held (or inked) one is kept as the question's.
    private func recordShown(_ shownCapture: CompanionScreenCapture, showsTheScreenAsTheUserAsked: Bool) {
        mayShowHeldCapture = false
        if showsTheScreenAsTheUserAsked, firstCaptureShownToElf == nil {
            firstCaptureShownToElf = shownCapture
        }
        latestCaptureShownToElf = shownCapture
    }
}

/// A voice turn's held screenshot, from push-to-talk's release until the
/// turn it was taken for picks it up. When no turn does (nothing was said,
/// the words answered a consent card, Esc), it's dropped, so a screenshot is
/// never kept in memory past the press that made it.
@MainActor
final class HeldVoiceScreenCapture {
    private var heldCapture: PendingHeldScreenCapture?

    var isHoldingACapture: Bool {
        heldCapture != nil
    }

    /// Starts taking the screenshot of `displayID` (the display under the
    /// cursor now), replacing any held one.
    func startCapture(displayID: CGDirectDisplayID? = nil, _ capture: @escaping @MainActor () async -> [CompanionScreenCapture]?) {
        heldCapture?.captureTask.cancel()
        heldCapture = PendingHeldScreenCapture(displayID: displayID, captureTask: Task { await capture() })
    }

    /// The turn takes the screenshot (still being taken, perhaps); nothing
    /// is held after.
    func takeForTurn() -> PendingHeldScreenCapture? {
        let takenCapture = heldCapture
        heldCapture = nil
        return takenCapture
    }

    func drop() {
        heldCapture?.captureTask.cancel()
        heldCapture = nil
    }

    /// Called when dictation goes idle. A transcript hands the screenshot to
    /// its turn before that, so anything still held belongs to no turn.
    func dropIfNoTurnTookIt(dictationIsInProgress: Bool) {
        guard !dictationIsInProgress else { return }
        drop()
    }
}

/// The Elf's way to see the user's screen. Only put in a registry for a
/// foreground turn whose model sees images and calls tools; background
/// workers never get it.
struct LookAtScreenTool: ElfTool {
    static let toolName = "look_at_screen"

    static func captureFailedReason(_ errorDescription: String) -> String {
        "couldn't capture the screen: \(errorDescription)"
    }

    static func screenUnavailableReason(_ screenUnavailability: ComputerUseScreenUnavailability) -> String {
        "couldn't look: \(screenUnavailability.reason)"
    }

    static let toolDefinition = LanguageModelToolDefinition(
        name: toolName,
        description: "See the user's screen. The first call shows it as it was when they finished asking; later calls show it as it is now. Call it when the question is about what's on screen or where something is, and before pointing or annotating. Not needed for general questions.",
        inputSchema: ["type": "object", "properties": [:]]
    )

    let screenLook: ScreenLookForTurn
    let group = ElfToolGroup.screen
    let resultFeedsBackToModel = true
    var definition: LanguageModelToolDefinition { Self.toolDefinition }

    /// Nobody is watching a background worker's screen, so it never looks.
    func isAvailable(for role: ElfPromptRole, configuration: ElfConfiguration) -> Bool {
        if case .backgroundWorker = role { return false }
        return true
    }

    func run(argumentsJSON: String, context: ElfToolContext) async throws -> ElfToolOutcome {
        try await screenLook.look(toolContext: context)
    }
}
