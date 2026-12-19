//
//  ComputerUseRunReplayView.swift
//  elfhub
//
//  Replaying a run trace (ComputerUseRunTrace.swift): a sheet that steps
//  through one screen agent sub-task — each step's receipt line on the
//  left, its screenshot before and after it on the right, with a marker on
//  where it clicked, dragged or scrolled — and plays it like a slideshow.
//  Opened from "Replay" on a sub-task in the "Screen agent" card (in chats
//  and on task rows) and from Settings › Privacy and permissions › Run traces
//  › "Replays…", which lists every trace kept on this Mac.
//
//  Everything read from the screen or written by the model (receipts,
//  reasons, the round's words) is shown as plain text, never as markdown or
//  links. A frame the 1 GB cap or "Delete all" removed shows a calm
//  placeholder instead.
//

import AppKit
import Combine
import SwiftUI

// MARK: - Playback

/// Where the replay is (a step and which side of it) and whether it plays.
/// Playing shows each step's before, then its after, then the next step,
/// about 1.5 s per frame; a side the trace has no screenshot for is skipped
/// (a screenshot call has only an after).
nonisolated struct ComputerUseRunReplayPlayback: Equatable, Sendable {
    enum FrameSide: Equatable, Sendable {
        case before
        case after
    }

    struct Frame: Equatable, Sendable {
        var stepIndex: Int
        var side: FrameSide
    }

    static let secondsPerFrame: Double = 1.5

    let stepCount: Int
    /// Every frame playing shows, in order.
    let playbackFrames: [Frame]
    /// 0-based, into the trace's steps.
    private(set) var stepIndex: Int
    /// Set by the Before / After switch too.
    var side: FrameSide
    private(set) var isPlaying = false

    init(steps: [ComputerUseRunTraceStep], initialStepIndex: Int = 0) {
        stepCount = steps.count
        playbackFrames = Self.playbackFrames(for: steps)
        stepIndex = 0
        side = .before
        showStep(at: min(max(0, initialStepIndex), max(0, steps.count - 1)))
    }

    /// Each step's before and after, when it has them. A step with neither
    /// still gets one frame, so playing passes through it.
    static func playbackFrames(for steps: [ComputerUseRunTraceStep]) -> [Frame] {
        steps.indices.flatMap { stepIndex -> [Frame] in
            var framesOfStep: [Frame] = []
            if steps[stepIndex].beforeImageFileName != nil {
                framesOfStep.append(Frame(stepIndex: stepIndex, side: .before))
            }
            if steps[stepIndex].afterImageFileName != nil {
                framesOfStep.append(Frame(stepIndex: stepIndex, side: .after))
            }
            if framesOfStep.isEmpty {
                framesOfStep.append(Frame(stepIndex: stepIndex, side: .before))
            }
            return framesOfStep
        }
    }

    var currentFrame: Frame {
        Frame(stepIndex: stepIndex, side: side)
    }

    var canGoToPreviousStep: Bool { stepIndex > 0 }
    var canGoToNextStep: Bool { stepIndex < stepCount - 1 }

    // Stepping by hand pauses: the user is looking at something.

    mutating func goToNextStep() {
        isPlaying = false
        guard canGoToNextStep else { return }
        showStep(at: stepIndex + 1)
    }

    mutating func goToPreviousStep() {
        isPlaying = false
        guard canGoToPreviousStep else { return }
        showStep(at: stepIndex - 1)
    }

    mutating func selectStep(at selectedStepIndex: Int) {
        isPlaying = false
        guard selectedStepIndex >= 0, selectedStepIndex < stepCount else { return }
        showStep(at: selectedStepIndex)
    }

    /// Play from here, or pause. Playing from the last frame starts over.
    mutating func togglePlaying() {
        if isPlaying {
            isPlaying = false
            return
        }
        guard let firstFrame = playbackFrames.first else { return }
        if frameAfterCurrentFrame() == nil {
            stepIndex = firstFrame.stepIndex
            side = firstFrame.side
        }
        isPlaying = true
    }

    /// The next frame, every `secondsPerFrame` while playing; past the last
    /// frame it stops there.
    mutating func advancePlaybackFrame() {
        guard isPlaying else { return }
        guard let nextFrame = frameAfterCurrentFrame() else {
            isPlaying = false
            return
        }
        stepIndex = nextFrame.stepIndex
        side = nextFrame.side
    }

    /// The first frame that comes after where the replay is — also when the
    /// switch shows a side the step has no screenshot for.
    private func frameAfterCurrentFrame() -> Frame? {
        playbackFrames.first { candidateFrame in
            candidateFrame.stepIndex > stepIndex
                || (candidateFrame.stepIndex == stepIndex && side == .before && candidateFrame.side == .after)
        }
    }

    private mutating func showStep(at newStepIndex: Int) {
        stepIndex = newStepIndex
        side = playbackFrames.first { $0.stepIndex == newStepIndex }?.side ?? .before
    }
}

// MARK: - The marker

/// What the replay draws over a frame to show a step's target, in the
/// screenshot's pixels (or, once placed, the view's points): a ring and
/// crosshair for clicks and pointer moves, a line for drags and scrolls.
nonisolated enum ComputerUseRunReplayMarker: Equatable, Sendable {
    case ring(center: CGPoint)
    case line(start: CGPoint, end: CGPoint)

    /// How far a scroll's line runs, as a part of the screenshot's height
    /// (or width, sideways) — it shows the way, not the distance.
    static let scrollLineLengthAsFractionOfScreenshot: CGFloat = 0.12

    /// The step's marker, from where it landed (snapped to the control) or
    /// the model's point; nil for steps without a point.
    static func marker(for step: ComputerUseRunTraceStep, screenshotSizeInPixels: CGSize) -> ComputerUseRunReplayMarker? {
        guard let targetScreenshotPixel = step.targetScreenshotPixel else { return nil }
        switch step.kind {
        case .click, .doubleClick, .tripleClick, .rightClick, .move:
            return .ring(center: targetScreenshotPixel)
        case .drag:
            guard let dragEndScreenshotPixel = step.dragEndScreenshotPixel else { return .ring(center: targetScreenshotPixel) }
            return .line(start: targetScreenshotPixel, end: dragEndScreenshotPixel)
        case .scroll:
            // The trace keeps the direction only in the receipt's words
            // ("scroll down", "cmd+scroll left in Safari").
            guard let scrollDirection = scrollDirection(inRecordLine: step.recordLine) else {
                return .ring(center: targetScreenshotPixel)
            }
            let verticalLength = screenshotSizeInPixels.height * scrollLineLengthAsFractionOfScreenshot
            let horizontalLength = screenshotSizeInPixels.width * scrollLineLengthAsFractionOfScreenshot
            let scrollLineEnd: CGPoint
            switch scrollDirection {
            case .down: scrollLineEnd = CGPoint(x: targetScreenshotPixel.x, y: targetScreenshotPixel.y + verticalLength)
            case .up: scrollLineEnd = CGPoint(x: targetScreenshotPixel.x, y: targetScreenshotPixel.y - verticalLength)
            case .right: scrollLineEnd = CGPoint(x: targetScreenshotPixel.x + horizontalLength, y: targetScreenshotPixel.y)
            case .left: scrollLineEnd = CGPoint(x: targetScreenshotPixel.x - horizontalLength, y: targetScreenshotPixel.y)
            }
            return .line(start: targetScreenshotPixel, end: scrollLineEnd)
        case .type, .key, .wait, .screenshot, .openAppOrWebsite, .clipboard, .menuCommand, .readPage, .other:
            return nil
        }
    }

    /// The words `ScreenActionSynthesizer.ScrollDirection` writes in a
    /// receipt — its own copy, since that one belongs to the main actor.
    private enum ScrollDirectionInRecordLine: String {
        case up
        case down
        case left
        case right
    }

    /// "scroll down" anywhere in the line (keys held come before it).
    private static func scrollDirection(inRecordLine recordLine: String) -> ScrollDirectionInRecordLine? {
        guard let scrollWordRange = recordLine.range(of: "scroll ") else { return nil }
        let wordsAfterScroll = recordLine[scrollWordRange.upperBound...]
        let directionWord = wordsAfterScroll.prefix { $0.isLetter }
        return ScrollDirectionInRecordLine(rawValue: String(directionWord))
    }

    /// The marker in a view that shows the whole screenshot at `viewSize`.
    func placed(fromScreenshotOfSize screenshotSize: CGSize, intoViewOfSize viewSize: CGSize) -> ComputerUseRunReplayMarker {
        guard screenshotSize.width > 0, screenshotSize.height > 0 else { return self }
        let horizontalScale = viewSize.width / screenshotSize.width
        let verticalScale = viewSize.height / screenshotSize.height
        func placedPoint(_ screenshotPoint: CGPoint) -> CGPoint {
            CGPoint(x: screenshotPoint.x * horizontalScale, y: screenshotPoint.y * verticalScale)
        }
        switch self {
        case let .ring(center):
            return .ring(center: placedPoint(center))
        case let .line(start, end):
            return .line(start: placedPoint(start), end: placedPoint(end))
        }
    }
}

/// The marker's outline: a ring with crosshair arms, or a line with a dot
/// where it starts and an arrowhead where it ends. Points are the view's.
private struct ComputerUseRunReplayMarkerShape: Shape {
    let placedMarker: ComputerUseRunReplayMarker

    private static let ringRadius: CGFloat = 14
    private static let crosshairArmLength: CGFloat = 8
    private static let lineStartDotRadius: CGFloat = 4
    private static let arrowheadLength: CGFloat = 12
    private static let arrowheadSpreadInRadians: CGFloat = .pi / 7

    func path(in rect: CGRect) -> Path {
        var markerPath = Path()
        switch placedMarker {
        case let .ring(center):
            markerPath.addEllipse(in: CGRect(
                x: center.x - Self.ringRadius,
                y: center.y - Self.ringRadius,
                width: Self.ringRadius * 2,
                height: Self.ringRadius * 2
            ))
            // Arms from the ring's edge inward, so the point itself stays visible.
            let armOuterDistance = Self.ringRadius + 4
            let armInnerDistance = armOuterDistance - Self.crosshairArmLength - 4
            for (horizontalDirection, verticalDirection) in [(1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0)] as [(CGFloat, CGFloat)] {
                markerPath.move(to: CGPoint(
                    x: center.x + horizontalDirection * armOuterDistance,
                    y: center.y + verticalDirection * armOuterDistance
                ))
                markerPath.addLine(to: CGPoint(
                    x: center.x + horizontalDirection * armInnerDistance,
                    y: center.y + verticalDirection * armInnerDistance
                ))
            }
        case let .line(start, end):
            markerPath.addEllipse(in: CGRect(
                x: start.x - Self.lineStartDotRadius,
                y: start.y - Self.lineStartDotRadius,
                width: Self.lineStartDotRadius * 2,
                height: Self.lineStartDotRadius * 2
            ))
            markerPath.move(to: start)
            markerPath.addLine(to: end)
            let lineAngle = atan2(end.y - start.y, end.x - start.x)
            for arrowheadSide in [-1.0, 1.0] as [CGFloat] {
                let arrowheadAngle = lineAngle + .pi + arrowheadSide * Self.arrowheadSpreadInRadians
                markerPath.move(to: end)
                markerPath.addLine(to: CGPoint(
                    x: end.x + cos(arrowheadAngle) * Self.arrowheadLength,
                    y: end.y + sin(arrowheadAngle) * Self.arrowheadLength
                ))
            }
        }
        return markerPath
    }
}

/// The marker over a frame. Plain ink (`DS.Colors.textPrimary`) on a
/// contrasting edge (`DS.Colors.surface1`), so it reads on light and dark
/// screens — never Annotation Orange or the user's Igloo Blue ink, which mean
/// marks drawn on the live screen.
private struct ComputerUseRunReplayMarkerView: View {
    let placedMarker: ComputerUseRunReplayMarker

    var body: some View {
        ZStack {
            ComputerUseRunReplayMarkerShape(placedMarker: placedMarker)
                .stroke(DS.Colors.surface1, style: StrokeStyle(lineWidth: 5.5, lineCap: .round, lineJoin: .round))
            ComputerUseRunReplayMarkerShape(placedMarker: placedMarker)
                .stroke(DS.Colors.textPrimary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Words

/// The words the replay uses, apart from the view so they're tested.
enum ComputerUseRunReplayWording {
    /// The step's receipt line; a type step reads "typed 12 characters".
    static func stepLine(for step: ComputerUseRunTraceStep) -> String {
        guard step.kind == .type, let typedCharacterCount = step.typedCharacterCount else { return step.recordLine }
        let typedWords = String(
            localized: "typed \(typedCharacterCount) characters",
            comment: "Run replay: a typing step's line. The argument is how many characters were typed."
        )
        // Keep what the receipt adds after it ("(text field) in Notes").
        let recordedTypeWords = "type \(typedCharacterCount) characters"
        if step.recordLine.hasPrefix(recordedTypeWords) {
            return typedWords + step.recordLine.dropFirst(recordedTypeWords.count)
        }
        return typedWords
    }

    /// The Mac sleeping or locking (or another user) that ended the run on
    /// this step: it's shown as the run's end, not as the step going wrong.
    static func screenUnavailability(endingStep step: ComputerUseRunTraceStep) -> ComputerUseScreenUnavailability? {
        guard step.outcome == .usersStep else { return nil }
        let everyScreenUnavailability: [ComputerUseScreenUnavailability] = [.wentToSleep, .screenLocked, .switchedToAnotherUser]
        return everyScreenUnavailability.first { $0.reason == step.outcomeReason }
    }

    static func outcomeWords(for step: ComputerUseRunTraceStep) -> String {
        if screenUnavailability(endingStep: step) != nil {
            return String(localized: "Run ended", comment: "Run replay: badge on a step where sleep or a lock ended the run.")
        }
        switch step.outcome {
        case .performed: return String(localized: "Done", comment: "Run replay: badge on a step that was carried out.")
        case .declined: return String(localized: "You said no", comment: "Run replay: badge on a step the user declined.")
        case .refused: return String(localized: "Held back", comment: "Run replay: badge on a step elfhub refused.")
        case .usersStep: return String(localized: "Your step", comment: "Run replay: badge on a step left to the user.")
        case .failed: return String(localized: "Didn't work", comment: "Run replay: badge on a step that failed.")
        case .stoppedByUser: return String(localized: "Stopped", comment: "Run replay: badge on a step the user stopped.")
        case .stoppedWhileFiring: return String(localized: "Stopped mid-step", comment: "Run replay: badge on a step stopped while it ran.")
        case .heldForCheck: return String(localized: "Held to check", comment: "Run replay: badge on a step held for a check.")
        }
    }

    static func outcomeTone(for step: ComputerUseRunTraceStep) -> DSStatusTone {
        if screenUnavailability(endingStep: step) != nil { return .neutral }
        switch step.outcome {
        case .performed: return .success
        case .declined, .refused, .usersStep, .stoppedWhileFiring: return .warning
        case .failed: return .danger
        case .stoppedByUser, .heldForCheck: return .neutral
        }
    }

    static func symbolName(for screenUnavailability: ComputerUseScreenUnavailability) -> String {
        switch screenUnavailability {
        case .wentToSleep, .displayWentToSleep: return "moon.zzz"
        case .screenLocked: return "lock"
        case .switchedToAnotherUser: return "person.2"
        }
    }

    /// "Reported back", "The next step was yours: the screen locked."
    static func endingText(for trace: ComputerUseRunTrace) -> String {
        let endingWords = ScreenAgentRunWording.endingWords(for: trace.ending, isLive: false)
        guard let endingReason = trace.endingReason, !endingReason.isEmpty else { return endingWords }
        return String(
            localized: "\(endingWords): \(endingReason)",
            comment: "Run replay: how a run ended, then why."
        )
    }

    /// "Claude · claude-opus-5-5 · 23 Nov 2026 at 14:02 · Reported back".
    static func headerDetailText(for trace: ComputerUseRunTrace) -> String {
        [trace.modelName, trace.startedAt.formatted(date: .abbreviated, time: .shortened), endingText(for: trace)]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    static func stepCountWords(_ stepCount: Int) -> String {
        String(localized: "\(stepCount) steps", comment: "Settings › Run traces list: how many steps a run took.")
    }

    /// One line in Settings' list: "9 steps · 23 Nov 2026 at 14:02 · 2.1 MB".
    static func listDetailText(for trace: ComputerUseRunTrace, sizeInBytes: Int64) -> String {
        [
            stepCountWords(trace.steps.count),
            trace.startedAt.formatted(date: .abbreviated, time: .shortened),
            ByteCountFormatter.string(fromByteCount: sizeInBytes, countStyle: .file),
        ].joined(separator: " · ")
    }

    static func missingFrameText(for side: ComputerUseRunReplayPlayback.FrameSide) -> String {
        switch side {
        case .before: return String(localized: "No screenshot from before this step", comment: "Run replay: frame placeholder.")
        case .after: return String(localized: "No screenshot from after this step", comment: "Run replay: frame placeholder.")
        }
    }
}

// MARK: - When "Replay" shows

/// "Replay" is offered only when the record says a trace was kept and the
/// trace is still on this Mac ("Delete all" or the 1 GB cap may have
/// removed it since). Reads the disk: call it off the main actor.
nonisolated enum ComputerUseRunReplayAvailability {
    static func showsReplayButton(for subtask: SavedScreenAgentSubtask, runTraceStore: ComputerUseRunTraceStore) -> Bool {
        subtask.hasTrace && runTraceStore.containsTrace(withIdentifier: subtask.id)
    }

    static func subtaskIdentifiersWithReplay(in run: SavedScreenAgentRun, runTraceStore: ComputerUseRunTraceStore) -> Set<UUID> {
        Set(run.subtasks.filter { showsReplayButton(for: $0, runTraceStore: runTraceStore) }.map(\.id))
    }
}

// MARK: - One frame

/// One step's screenshot, scaled to fit, with its marker. While the next
/// frame loads, the last one stays (without a marker) so playing doesn't
/// flash; a frame that's gone shows a quiet placeholder.
private struct ComputerUseRunReplayFrameView: View {
    let runTraceStore: ComputerUseRunTraceStore
    let traceIdentifier: UUID
    let imageFileName: String?
    let side: ComputerUseRunReplayPlayback.FrameSide
    /// In the screenshot's pixels.
    let marker: ComputerUseRunReplayMarker?
    /// The trace's screenshot size; zero when an older trace lacks it.
    let traceScreenshotSizeInPixels: CGSize

    private enum DisplayedFrame {
        case loaded(imageFileName: String, image: NSImage)
        case missing(imageFileName: String?)
    }

    @State private var displayedFrame: DisplayedFrame?

    private var placeholderAspectRatio: CGFloat {
        guard traceScreenshotSizeInPixels.width > 0, traceScreenshotSizeInPixels.height > 0 else { return 16.0 / 10.0 }
        return traceScreenshotSizeInPixels.width / traceScreenshotSizeInPixels.height
    }

    var body: some View {
        Group {
            switch displayedFrame {
            case let .loaded(loadedImageFileName, loadedImage):
                image(loadedImage, showsMarker: loadedImageFileName == imageFileName)
            case let .missing(missingImageFileName) where missingImageFileName == imageFileName:
                placeholder(text: ComputerUseRunReplayWording.missingFrameText(for: side))
            case .missing, nil:
                placeholder(text: nil)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: imageFileName) {
            await loadFrame()
        }
    }

    private func loadFrame() async {
        guard let imageFileName else {
            displayedFrame = .missing(imageFileName: nil)
            return
        }
        let runTraceStore = runTraceStore
        let traceIdentifier = traceIdentifier
        // The file may be gone (the cap, or "Delete all" while it recorded).
        let imageFileURL = await Task.detached(priority: .userInitiated) {
            runTraceStore.imageURL(forFileName: imageFileName, inTraceWithIdentifier: traceIdentifier)
        }.value
        guard !Task.isCancelled else { return }
        guard let imageFileURL,
              let frameCGImage = await SavedScreenshotImageLoader.loadCGImage(from: imageFileURL, maximumPixelSize: nil) else {
            guard !Task.isCancelled else { return }
            displayedFrame = .missing(imageFileName: imageFileName)
            return
        }
        guard !Task.isCancelled else { return }
        displayedFrame = .loaded(
            imageFileName: imageFileName,
            image: NSImage(cgImage: frameCGImage, size: NSSize(width: frameCGImage.width, height: frameCGImage.height))
        )
    }

    private func image(_ frameImage: NSImage, showsMarker: Bool) -> some View {
        // Step points are in the stored screenshot's pixels, which is the
        // image's size unless an older trace didn't say.
        let screenshotSizeInPixels = traceScreenshotSizeInPixels.width > 0 && traceScreenshotSizeInPixels.height > 0
            ? traceScreenshotSizeInPixels
            : frameImage.size
        return Image(nsImage: frameImage)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .overlay {
                if showsMarker, let marker {
                    GeometryReader { geometry in
                        ComputerUseRunReplayMarkerView(
                            placedMarker: marker.placed(fromScreenshotOfSize: screenshotSizeInPixels, intoViewOfSize: geometry.size)
                        )
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 1)
            )
    }

    private func placeholder(text: String?) -> some View {
        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
            .fill(DS.Colors.surface2)
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 1)
            )
            .overlay {
                if let text {
                    VStack(spacing: 6) {
                        Image(systemName: "photo")
                            .font(DS.Typography.interface(size: 18))
                        Text(verbatim: text)
                            .font(DS.Typography.small)
                    }
                    .foregroundColor(DS.Colors.textTertiary)
                }
            }
            .aspectRatio(placeholderAspectRatio, contentMode: .fit)
    }
}

// MARK: - The replay sheet

/// One sub-task's replay: header, steps on the left, the frame on the
/// right, and the controls. ← and → step, space plays or pauses, Esc closes.
struct ComputerUseRunReplayView: View {
    let trace: ComputerUseRunTrace
    let runTraceStore: ComputerUseRunTraceStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playback: ComputerUseRunReplayPlayback
    @State private var hoveredStepIndex: Int?

    init(trace: ComputerUseRunTrace, runTraceStore: ComputerUseRunTraceStore, initialStepIndex: Int = 0) {
        self.trace = trace
        self.runTraceStore = runTraceStore
        _playback = State(initialValue: ComputerUseRunReplayPlayback(steps: trace.steps, initialStepIndex: initialStepIndex))
    }

    private var currentStep: ComputerUseRunTraceStep? {
        trace.steps.indices.contains(playback.stepIndex) ? trace.steps[playback.stepIndex] : nil
    }

    private var traceScreenshotSizeInPixels: CGSize {
        CGSize(width: trace.screenshotWidthInPixels, height: trace.screenshotHeightInPixels)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().background(DS.Colors.borderSubtle)
            HStack(spacing: 0) {
                stepsList
                    .frame(width: 300)
                Divider().background(DS.Colors.borderSubtle)
                frameArea
            }
            Divider().background(DS.Colors.borderSubtle)
            controls
        }
        .frame(minWidth: 860, idealWidth: 1100, minHeight: 560, idealHeight: 720)
        .background(DS.Colors.background)
        // Plays on while `isPlaying` stays true; pausing or stepping by hand
        // ends this loop.
        .task(id: playback.isPlaying) {
            while playback.isPlaying {
                try? await Task.sleep(for: .seconds(ComputerUseRunReplayPlayback.secondsPerFrame))
                guard !Task.isCancelled else { return }
                playback.advancePlaybackFrame()
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "“\(trace.subtaskTask)”")
                    .font(DS.Typography.headingSmall)
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Text(verbatim: ComputerUseRunReplayWording.headerDetailText(for: trace))
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textSecondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 12)
            Button("Done") { dismiss() }
                .dsSecondaryButtonStyle(size: .small)
                .keyboardShortcut(.cancelAction)
                .pointerCursor()
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.md)
    }

    // MARK: Steps

    private var stepsList: some View {
        ScrollViewReader { scrollViewProxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(trace.steps.enumerated()), id: \.offset) { stepIndex, step in
                        stepRow(stepIndex: stepIndex, step: step)
                            .id(stepIndex)
                    }
                    runEndRow
                }
                .padding(DS.Spacing.sm)
            }
            .onChange(of: playback.stepIndex) { _, newStepIndex in
                withAnimation(DS.Motion.animation(DS.Motion.fast, reduceMotion: reduceMotion)) {
                    scrollViewProxy.scrollTo(newStepIndex, anchor: .center)
                }
            }
        }
        .background(DS.Colors.surface1)
    }

    private func stepRow(stepIndex: Int, step: ComputerUseRunTraceStep) -> some View {
        let isSelected = stepIndex == playback.stepIndex
        let isHovered = stepIndex == hoveredStepIndex
        let rowHasFill = isSelected || isHovered
        let screenUnavailability = ComputerUseRunReplayWording.screenUnavailability(endingStep: step)
        return Button(action: { playback.selectStep(at: stepIndex) }) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // Never the tertiary text color on a row that has a fill.
                Text(verbatim: "\(step.index).")
                    .font(DS.Typography.interface(size: 12, weight: .medium))
                    .foregroundColor(rowHasFill ? DS.Colors.textSecondary : DS.Colors.textTertiary)
                    .frame(minWidth: 22, alignment: .trailing)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: ComputerUseRunReplayWording.stepLine(for: step))
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(isSelected ? DS.Colors.accentSubtleText : DS.Colors.textPrimary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        if let screenUnavailability {
                            Image(systemName: ComputerUseRunReplayWording.symbolName(for: screenUnavailability))
                                .font(DS.Typography.interface(size: 10, weight: .medium))
                                .foregroundColor(DS.Colors.textSecondary)
                        }
                        DSStatusBadge(
                            text: ComputerUseRunReplayWording.outcomeWords(for: step),
                            tone: ComputerUseRunReplayWording.outcomeTone(for: step)
                        )
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Spacing.sm)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                    .fill(isSelected ? DS.Colors.accentSubtle : (isHovered ? DS.Colors.hoverWash : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering in
            if isHovering {
                hoveredStepIndex = stepIndex
            } else if hoveredStepIndex == stepIndex {
                hoveredStepIndex = nil
            }
        }
        .pointerCursor()
    }

    /// How the run ended, after its last step: a lock or sleep shows here
    /// with its reason.
    private var runEndRow: some View {
        var endingSymbolName = "flag.checkered"
        if let lastStep = trace.steps.last,
           let endingStepUnavailability = ComputerUseRunReplayWording.screenUnavailability(endingStep: lastStep) {
            endingSymbolName = ComputerUseRunReplayWording.symbolName(for: endingStepUnavailability)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: endingSymbolName)
                .font(DS.Typography.interface(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
                .frame(minWidth: 22, alignment: .trailing)
            Text(verbatim: trace.steps.isEmpty
                 ? String(
                    localized: "No steps were recorded. \(ComputerUseRunReplayWording.endingText(for: trace))",
                    comment: "Run replay: end row of a run without steps. The argument is how it ended."
                 )
                 : ComputerUseRunReplayWording.endingText(for: trace))
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.horizontal, DS.Spacing.sm)
        .padding(.vertical, 8)
    }

    // MARK: Frame

    private var showsAfterBinding: Binding<Bool> {
        Binding(
            get: { playback.side == .after },
            set: { showsAfter in playback.side = showsAfter ? .after : .before }
        )
    }

    private var frameArea: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            if let currentStep {
                HStack(spacing: DS.Spacing.sm) {
                    Text(String(
                        localized: "Step \(playback.stepIndex + 1) of \(trace.steps.count)",
                        comment: "Run replay: which step is shown, of how many."
                    ))
                        .font(DS.Typography.smallMedium)
                        .foregroundColor(DS.Colors.textPrimary)
                    Spacer()
                    BeforeAfterPicker(
                        showsMarks: showsAfterBinding,
                        helpText: String(
                            localized: "Before: the screen the agent saw. After: the screen after the step.",
                            comment: "Run replay: help on the Before/After picker."
                        )
                    )
                }
                ComputerUseRunReplayFrameView(
                    runTraceStore: runTraceStore,
                    traceIdentifier: trace.id,
                    imageFileName: playback.side == .before ? currentStep.beforeImageFileName : currentStep.afterImageFileName,
                    side: playback.side,
                    marker: ComputerUseRunReplayMarker.marker(for: currentStep, screenshotSizeInPixels: traceScreenshotSizeInPixels),
                    traceScreenshotSizeInPixels: traceScreenshotSizeInPixels
                )
                stepCaption(for: currentStep)
            } else {
                Spacer()
                Text(String(localized: "No steps were recorded for this run.", comment: "Run replay: empty frame area."))
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(DS.Spacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The step in words under its frame: its line, why it went as it did,
    /// and what the screen agent wrote that round — all plain text.
    private func stepCaption(for step: ComputerUseRunTraceStep) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: ComputerUseRunReplayWording.stepLine(for: step))
                .font(DS.Typography.smallMedium)
                .foregroundColor(DS.Colors.textPrimary)
            if let outcomeReason = step.outcomeReason, !outcomeReason.isEmpty {
                Text(verbatim: outcomeReason)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textSecondary)
            }
            if let modelText = step.modelText, !modelText.isEmpty {
                Text(verbatim: modelText)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textTertiary)
                    .lineLimit(4)
            }
        }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: DS.Spacing.md) {
            Spacer()
            Button(action: { playback.goToPreviousStep() }) {
                Image(systemName: "chevron.left")
            }
            .dsIconButtonStyle(tooltip: String(localized: "Previous step (←)", comment: "Run replay: tooltip on the previous-step button."))
            .keyboardShortcut(.leftArrow, modifiers: [])
            .disabled(!playback.canGoToPreviousStep)
            .pointerCursor(isEnabled: playback.canGoToPreviousStep)

            Button(action: { playback.togglePlaying() }) {
                Label(
                    playback.isPlaying
                        ? String(localized: "Pause", comment: "Run replay: button that pauses playback.")
                        : String(localized: "Play", comment: "Run replay: button that plays the steps."),
                    systemImage: playback.isPlaying ? "pause.fill" : "play.fill")
                    .frame(minWidth: 64)
            }
            .dsPrimaryButtonStyle(size: .small)
            .keyboardShortcut(.space, modifiers: [])
            .disabled(trace.steps.isEmpty)
            .pointerCursor(isEnabled: !trace.steps.isEmpty)

            Button(action: { playback.goToNextStep() }) {
                Image(systemName: "chevron.right")
            }
            .dsIconButtonStyle(tooltip: String(localized: "Next step (→)", comment: "Run replay: tooltip on the next-step button."))
            .keyboardShortcut(.rightArrow, modifiers: [])
            .disabled(!playback.canGoToNextStep)
            .pointerCursor(isEnabled: playback.canGoToNextStep)
            Spacer()
        }
        .overlay(alignment: .trailing) {
            Text(String(localized: "← → step · space plays", comment: "Run replay: keyboard hint beside the controls."))
                .font(DS.Typography.micro)
                .foregroundColor(DS.Colors.textTertiary)
                .padding(.trailing, DS.Spacing.lg)
        }
        .padding(.vertical, DS.Spacing.md)
    }
}

// MARK: - Settings › Run traces › Replays…

/// A trace and its space on disk, for the list.
nonisolated struct ComputerUseRunTraceSummary: Identifiable, Sendable {
    let trace: ComputerUseRunTrace
    let sizeInBytes: Int64
    var id: UUID { trace.id }
}

/// Every trace on this Mac, newest first, each with Replay and Delete.
/// Runs whose chat wasn't saved can still be replayed from here.
struct ComputerUseRunTraceListSheet: View {
    let runTraceStore: ComputerUseRunTraceStore

    @Environment(\.dismiss) private var dismiss
    @State private var traceSummaries: [ComputerUseRunTraceSummary] = []
    @State private var hasLoadedTraces = false
    @AppStorage(ComputerUseRunTraceSettings.recordsRunTracesKey) private var recordsRunTraces = false
    @State private var traceSummaryAwaitingDeleteConfirmation: ComputerUseRunTraceSummary?
    @State private var replayedTrace: ComputerUseRunTrace?

    /// Reading every trace and adding up its screenshots reads the disk:
    /// off the main actor.
    private func reloadTraceSummaries() {
        let runTraceStore = runTraceStore
        Task { @MainActor in
            traceSummaries = await Task.detached(priority: .userInitiated) {
                runTraceStore.listTraces().map { trace in
                    ComputerUseRunTraceSummary(trace: trace, sizeInBytes: runTraceStore.sizeInBytes(ofTraceWithIdentifier: trace.id))
                }
            }.value
            hasLoadedTraces = true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Replays")
                    .font(DS.Typography.headingSmall)
                    .foregroundColor(DS.Colors.textPrimary)
                Spacer()
                Button("Done") { dismiss() }
                    .dsPrimaryButtonStyle(size: .small)
                    .keyboardShortcut(.cancelAction)
                    .pointerCursor()
            }
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.vertical, DS.Spacing.md)

            Divider().background(DS.Colors.borderSubtle)

            if traceSummaries.isEmpty {
                VStack {
                    Spacer()
                    if hasLoadedTraces {
                        Text(ComputerUseRunTraceSettings.noRunsRecordedText(isRecordingRuns: recordsRunTraces))
                            .font(DS.Typography.small)
                            .foregroundColor(DS.Colors.textTertiary)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(traceSummaries) { traceSummary in
                            if traceSummary.id != traceSummaries.first?.id {
                                Rectangle()
                                    .fill(DS.Colors.borderSubtle)
                                    .frame(height: 1)
                            }
                            traceRow(traceSummary)
                        }
                    }
                    .padding(.horizontal, DS.Spacing.lg)
                }
            }
        }
        .frame(minWidth: 620, idealWidth: 680, minHeight: 420, idealHeight: 520)
        .background(DS.Colors.background)
        .onAppear { reloadTraceSummaries() }
        .onReceive(NotificationCenter.default.publisher(for: ComputerUseRunTraceStore.tracesDidChangeNotification).receive(on: RunLoop.main)) { _ in
            reloadTraceSummaries()
        }
        .sheet(item: $replayedTrace) { replayedTrace in
            ComputerUseRunReplayView(trace: replayedTrace, runTraceStore: runTraceStore)
        }
        .confirmationDialog(
            "Delete this run trace?",
            isPresented: Binding(
                get: { traceSummaryAwaitingDeleteConfirmation != nil },
                set: { isPresented in
                    if !isPresented { traceSummaryAwaitingDeleteConfirmation = nil }
                }
            ),
            titleVisibility: .visible,
            presenting: traceSummaryAwaitingDeleteConfirmation
        ) { traceSummary in
            Button("Delete trace", role: .destructive) {
                let runTraceStore = runTraceStore
                let traceIdentifier = traceSummary.id
                Task { @MainActor in
                    await Task.detached(priority: .userInitiated) { runTraceStore.deleteTrace(withIdentifier: traceIdentifier) }.value
                    reloadTraceSummaries()
                }
            }
        } message: { _ in
            Text("This removes the recorded run and its screenshots from this Mac. Your chats and action log stay. It can't be undone.")
        }
    }

    private func traceRow(_ traceSummary: ComputerUseRunTraceSummary) -> some View {
        HStack(alignment: .center, spacing: DS.Spacing.md) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: traceSummary.trace.elfName.isEmpty
                     ? String(localized: "Elf", comment: "Settings › Run traces list: name shown when a run has no Elf name.")
                     : traceSummary.trace.elfName)
                    .font(DS.Typography.interface(size: 12, weight: .semibold))
                    .foregroundColor(DS.Colors.textSecondary)
                Text(verbatim: "“\(traceSummary.trace.subtaskTask)”")
                    .font(DS.Typography.bodyMedium)
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(2)
                Text(verbatim: ComputerUseRunReplayWording.listDetailText(for: traceSummary.trace, sizeInBytes: traceSummary.sizeInBytes))
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textTertiary)
            }
            Spacer(minLength: DS.Spacing.md)
            Button("Replay") { replayedTrace = traceSummary.trace }
                .dsSecondaryButtonStyle(size: .small)
                .pointerCursor()
            Button("Delete…") { traceSummaryAwaitingDeleteConfirmation = traceSummary }
                .dsDestructiveSecondaryButtonStyle()
                .pointerCursor()
        }
        .padding(.vertical, DS.Spacing.md)
    }
}
