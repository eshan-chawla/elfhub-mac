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

import Foundation

/// What one turn's Elf has been shown of the screen, and how it gets more.
@MainActor
final class ScreenLookForTurn {
    /// Taken when the request ended, kept in memory, and dropped with the
    /// turn unless the Elf was shown it.
    let heldCaptures: [CompanionScreenCapture]
    /// A capture of the held capture's display (the one under the cursor
    /// when there's none) at the Elf's image size, with the same privacy
    /// checks as every screenshot that leaves the Mac.
    let captureFreshScreen: () async throws -> CompanionScreenCapture
    /// How the Elf gives coordinates, for each screenshot's description.
    let coordinateConvention: ModelCoordinateConvention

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
        coordinateConvention: ModelCoordinateConvention,
        captureFreshScreen: @escaping () async throws -> CompanionScreenCapture
    ) {
        self.heldCaptures = heldCaptures
        self.coordinateConvention = coordinateConvention
        self.captureFreshScreen = captureFreshScreen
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
        let capture: CompanionScreenCapture
        let whatTheImageIs: String
        let showsTheHeldCapture = mayShowHeldCapture && !heldCaptures.isEmpty
        if showsTheHeldCapture, let heldCapture = heldCaptures.first {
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
    private var captureTask: Task<[CompanionScreenCapture]?, Never>?

    var isHoldingACapture: Bool {
        captureTask != nil
    }

    /// Starts taking the screenshot, replacing any held one.
    func startCapture(_ capture: @escaping @MainActor () async -> [CompanionScreenCapture]?) {
        captureTask?.cancel()
        captureTask = Task { await capture() }
    }

    /// The turn takes the screenshot (still being taken, perhaps); nothing
    /// is held after.
    func takeForTurn() -> Task<[CompanionScreenCapture]?, Never>? {
        let takenCaptureTask = captureTask
        captureTask = nil
        return takenCaptureTask
    }

    func drop() {
        captureTask?.cancel()
        captureTask = nil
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
