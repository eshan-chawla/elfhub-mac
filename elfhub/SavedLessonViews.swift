//
//  SavedLessonViews.swift
//  elfhub
//
//  Lessons in chat (Show S5): under a reply with a kept lesson, Pin and
//  Replay ("Keep as lesson" while lessons aren't kept automatically), "Play
//  the original" under a reply that built on one, and the lesson's replay
//  card inside the reply — the stored screenshot with the Elf's marks drawn
//  in time with the stored voice, with play, pause and stop. The marks keep Annotation Orange (they
//  are what an Elf drew, through the overlay's own mark views); everything
//  else is the design system's. Nothing slides or fades in; with Reduce
//  Motion each mark appears whole as its sentence starts.
//
//  Everything shown comes from the lesson's own files: replay sends nothing.
//

import AppKit
import SwiftUI

// MARK: - Keep as lesson

/// Under a reply that drew this session: the press that keeps it, and why
/// it couldn't be kept when it couldn't.
struct KeepLessonRow: View {
    let lessonOffer: ReplyLessonOffer
    let lessonNotice: String?
    let onKeep: () -> Void

    private var helpText: String {
        switch lessonOffer {
        case .waitingForSpeech:
            return String(
                localized: "Available once it finishes speaking",
                comment: "Chat reply: help on Keep as lesson while the reply is spoken."
            )
        case .keeping: return String(localized: "Keeping the lesson", comment: "Chat reply: help on Keep as lesson while saving.")
        case .available, .none:
            return String(
                localized: "Keep this explanation to replay here, marks and voice together",
                comment: "Chat reply: help on the Keep as lesson button."
            )
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            if lessonOffer != .none {
                Button(action: onKeep) {
                    HStack(spacing: DS.Spacing.xs) {
                        Image(systemName: "graduationcap")
                        Text(
                            lessonOffer == .keeping
                                ? String(localized: "Keeping…", comment: "Chat reply: Keep as lesson button while saving.")
                                : String(localized: "Keep as lesson", comment: "Chat reply: button that keeps an explanation as a lesson.")
                        )
                    }
                }
                .buttonStyle(DSButtonStyle(kind: .ghost, size: .small))
                .disabled(lessonOffer != .available)
                .pointerCursor(isEnabled: lessonOffer == .available)
                .help(helpText)
            }
            if let lessonNotice {
                Text(lessonNotice)
                    .font(DS.Typography.micro)
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - A kept lesson's row

/// Under a reply with a kept lesson: Pin (a pinned lesson is never dropped
/// to make room) and Replay, which opens the replay card below and plays it.
struct KeptLessonRow: View {
    let isPinned: Bool
    let isReplayShown: Bool
    let onSetPinned: (Bool) -> Void
    let onShowReplay: () -> Void
    let onHideReplay: () -> Void

    var body: some View {
        HStack(spacing: DS.Spacing.xs) {
            Button(action: { isReplayShown ? onHideReplay() : onShowReplay() }) {
                HStack(spacing: DS.Spacing.xs) {
                    Image(systemName: isReplayShown ? "chevron.up" : "play.circle")
                    Text(isReplayShown
                        ? String(localized: "Hide lesson", comment: "Chat reply: button that closes the lesson's replay card.")
                        : String(localized: "Replay lesson", comment: "Chat reply: button that replays the lesson kept from this reply."))
                }
            }
            .buttonStyle(DSButtonStyle(kind: .ghost, size: .small))
            .pointerCursor()
            .help(isReplayShown
                ? String(localized: "Close the lesson", comment: "Chat reply: help on the Hide lesson button.")
                : String(localized: "Play this explanation again: its screenshot, marks and voice", comment: "Chat reply: help on the Replay button."))

            Button(action: { onSetPinned(!isPinned) }) {
                HStack(spacing: DS.Spacing.xs) {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                    Text(isPinned
                        ? String(localized: "Unpin", comment: "Chat reply: button that unpins the lesson kept from this reply.")
                        : String(localized: "Pin", comment: "Chat reply: button that pins the lesson kept from this reply."))
                }
            }
            .buttonStyle(DSButtonStyle(kind: .ghost, size: .small))
            .pointerCursor()
            .help(isPinned
                ? String(localized: "Pinned: this lesson is never removed to make room", comment: "Chat reply: help on Unpin.")
                : String(localized: "Keep this lesson when older ones make room for new ones", comment: "Chat reply: help on Pin."))
        }
        .foregroundColor(DS.Colors.textSecondary)
    }
}

/// Under a reply that replayed or built on a kept lesson: opens that
/// lesson's replay card.
struct PlayTheOriginalLessonRow: View {
    let isReplayShown: Bool
    let onShowReplay: () -> Void
    let onHideReplay: () -> Void

    var body: some View {
        Button(action: { isReplayShown ? onHideReplay() : onShowReplay() }) {
            HStack(spacing: DS.Spacing.xs) {
                Image(systemName: isReplayShown ? "chevron.up" : "play.circle")
                Text(isReplayShown
                    ? String(localized: "Hide lesson", comment: "Chat reply: button that closes the lesson's replay card.")
                    : String(localized: "Play the original", comment: "Chat reply: button that replays the lesson this reply built on."))
            }
        }
        .buttonStyle(DSButtonStyle(kind: .ghost, size: .small))
        .pointerCursor()
        .help(String(
            localized: "The earlier lesson this reply used, as it was said",
            comment: "Chat reply: help on Play the original."
        ))
        .foregroundColor(DS.Colors.textSecondary)
    }
}

// MARK: - Replay card

/// A kept lesson inside its reply.
struct SavedLessonReplayCard: View {
    let keptLesson: SavedLesson
    /// Nil for a lesson another reply keeps (one this reply replayed or
    /// built on): only its own reply offers Remove.
    let onRemove: (() -> Void)?
    /// Replay was asked for: the card plays once its window is on screen.
    let shouldStartPlaying: Bool
    /// Told when it starts on that request, so it starts only once.
    let onStartedPlayingOnRequest: () -> Void

    @StateObject private var replayPlayer: SavedLessonReplayPlayer
    @State private var screenshotImage: NSImage?
    @State private var isConfirmingRemoval = false
    @State private var isWindowVisible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The lesson's files are read once, when the card first appears (a
    /// state object's value is made only once), and everything the card
    /// shows and plays comes from them.
    init(
        keptLesson: SavedLesson,
        lessonFileReader: LessonFileReading,
        shouldStartPlaying: Bool = false,
        onStartedPlayingOnRequest: @escaping () -> Void = {},
        onRemove: (() -> Void)?
    ) {
        self.keptLesson = keptLesson
        self.onRemove = onRemove
        self.shouldStartPlaying = shouldStartPlaying
        self.onStartedPlayingOnRequest = onStartedPlayingOnRequest
        _replayPlayer = StateObject(wrappedValue: SavedLessonReplayPlayer(
            lessonFiles: SavedLessonFiles.load(lesson: keptLesson, from: lessonFileReader)
        ))
    }

    /// Plays on a request only while its window is on screen: a replay
    /// nobody can see doesn't start.
    private func startPlayingIfAsked() {
        guard shouldStartPlaying, isWindowVisible else { return }
        onStartedPlayingOnRequest()
        replayPlayer.play()
    }

    /// The card's picture, at most this wide in the reading column.
    static let maximumPictureWidth: CGFloat = 360

    /// How much bigger the marks' labels and notes are drawn so that, with
    /// the whole picture scaled down by `compositionScale`, a label still
    /// shows at the smallest size the app sets text at (`DS.Typography.nanoSize`).
    static func markTextScale(compositionScale: CGFloat) -> CGFloat {
        guard compositionScale > 0 else { return 1 }
        return max(1, DS.Typography.nanoSize / (DS.Typography.labelSize * compositionScale))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            header
            picture
                .frame(maxWidth: Self.maximumPictureWidth)
                .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.control, style: .continuous)
                        .stroke(DS.Colors.borderSubtle, lineWidth: 1)
                )
            controls
        }
        .padding(DS.Spacing.md)
        .frame(maxWidth: Self.maximumPictureWidth + DS.Spacing.md * 2, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                .fill(DS.Colors.surface1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 1)
        )
        .task(id: keptLesson.id) {
            guard let screenshotJPEGData = replayPlayer.lessonFiles.screenshotJPEGData else { return }
            screenshotImage = NSImage(data: screenshotJPEGData)
        }
        .onDisappear {
            replayPlayer.stop()
        }
        // Closing, minimizing or covering the window (or hiding elfhub)
        // stops the replay: nobody's watching it.
        .background(WindowHiddenObserver(
            onWindowHidden: {
                isWindowVisible = false
                replayPlayer.stop()
            },
            onWindowVisible: {
                isWindowVisible = true
                startPlayingIfAsked()
            }
        ))
        .onChange(of: shouldStartPlaying) { _, _ in
            startPlayingIfAsked()
        }
        .confirmationDialog("Remove this lesson?", isPresented: $isConfirmingRemoval, titleVisibility: .visible) {
            Button("Remove lesson", role: .destructive) {
                replayPlayer.stop()
                onRemove?()
            }
        } message: {
            Text("Its screenshot and voice are removed from this Mac. The reply stays.")
        }
    }

    private var header: some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(systemName: "graduationcap")
                .font(DS.Typography.micro)
            Text("Lesson")
                .font(DS.Typography.smallMedium)
            Text(summaryText)
                .font(DS.Typography.micro)
                .foregroundColor(DS.Colors.textTertiary)
            Spacer(minLength: DS.Spacing.sm)
            if onRemove != nil {
                Button(action: { isConfirmingRemoval = true }) {
                    Image(systemName: "trash")
                }
                .buttonStyle(DSButtonStyle(kind: .ghost, size: .small))
                .help("Remove lesson")
                .accessibilityLabel("Remove lesson")
                .pointerCursor()
            }
        }
        .foregroundColor(DS.Colors.textSecondary)
    }

    /// "3 sentences, 12 s" — and that it's silent when no voice was kept.
    private var summaryText: String {
        let sentenceCount = keptLesson.sentences.count
        let sentencesText = String(localized: "\(sentenceCount) sentences", comment: "Kept lesson: how many sentences it has.")
        let durationSeconds = Int(keptLesson.totalDurationSeconds.rounded())
        let secondsText = String(localized: "\(durationSeconds) s", comment: "Kept lesson: its length in seconds.")
        if keptLesson.hasSound {
            return String(localized: "\(sentencesText), \(secondsText)", comment: "Kept lesson summary: sentences, then length.")
        }
        return String(
            localized: "\(sentencesText), \(secondsText), no sound kept",
            comment: "Kept lesson summary: sentences, then length, for a lesson without its voice."
        )
    }

    private var picture: some View {
        let compositionSize = keptLesson.displaySizeInPoints.width > 0 && keptLesson.displaySizeInPoints.height > 0
            ? keptLesson.displaySizeInPoints
            : CGSize(width: 16, height: 10)
        return GeometryReader { geometry in
            let compositionScale = min(
                geometry.size.width / compositionSize.width,
                geometry.size.height / compositionSize.height
            )
            composition(
                compositionSize: compositionSize,
                markTextScale: Self.markTextScale(compositionScale: compositionScale)
            )
                .frame(width: compositionSize.width, height: compositionSize.height, alignment: .topLeading)
                .scaleEffect(compositionScale, anchor: .topLeading)
                .frame(
                    width: compositionSize.width * compositionScale,
                    height: compositionSize.height * compositionScale,
                    alignment: .topLeading
                )
                .clipped()
        }
        .aspectRatio(compositionSize.width / compositionSize.height, contentMode: .fit)
        .accessibilityLabel("The screenshot this lesson was drawn on")
    }

    /// Laid out at the display's size, the way the overlay drew it, then
    /// scaled to fit — the same as a saved screenshot with marks.
    private func composition(compositionSize: CGSize, markTextScale: CGFloat) -> some View {
        let markDrawProgress = replayPlayer.markDrawProgress(reduceMotion: reduceMotion)
        let placedAnnotations = keptLesson.placedAnnotations
        return ZStack(alignment: .topLeading) {
            if let screenshotImage {
                Image(nsImage: screenshotImage)
                    .resizable()
                    .frame(width: compositionSize.width, height: compositionSize.height)
            } else {
                Rectangle()
                    .fill(DS.Colors.contrastTint.opacity(0.04))
                    .frame(width: compositionSize.width, height: compositionSize.height)
            }
            // Indexed: the rebuilt marks get fresh ids on every render. Keyed
            // by the replay's run too, so Play starts the marks' views afresh
            // at nothing drawn rather than easing the poster's whole marks
            // back to nothing.
            ForEach(placedAnnotations.indices, id: \.self) { markIndex in
                ScreenAnnotationShapeView(
                    placedAnnotation: Self.placedAnnotation(
                        placedAnnotations[markIndex],
                        drawProgress: markDrawProgress.indices.contains(markIndex) ? markDrawProgress[markIndex] : 1
                    ),
                    screenFrame: keptLesson.localScreenFrame,
                    animatesAppearance: false,
                    textScale: markTextScale
                )
                .id(MarkViewIdentity(replayRunIdentifier: replayPlayer.replayRunIdentifier, markIndex: markIndex))
            }
            if let placedPointer = keptLesson.placedPointer {
                PointerAtTargetView(
                    placedPointer: placedPointer,
                    screenFrame: keptLesson.localScreenFrame,
                    animatesAppearance: false
                )
            }
        }
    }

    /// A mark's view belongs to one run of the replay.
    private struct MarkViewIdentity: Hashable {
        let replayRunIdentifier: UUID
        let markIndex: Int
    }

    private static func placedAnnotation(_ placedAnnotation: PlacedAnnotation, drawProgress: Double) -> PlacedAnnotation {
        var drawnAnnotation = placedAnnotation
        drawnAnnotation.drawProgress = drawProgress
        return drawnAnnotation
    }

    private var controls: some View {
        HStack(alignment: .center, spacing: DS.Spacing.sm) {
            Button(action: togglePlayback) {
                HStack(spacing: DS.Spacing.xs) {
                    Image(systemName: replayPlayer.playbackState == .playing ? "pause.fill" : "play.fill")
                    Text(playButtonTitle)
                }
            }
            .buttonStyle(DSButtonStyle(kind: .secondary, size: .small))
            .pointerCursor()

            Button(action: { replayPlayer.stop() }) {
                Image(systemName: "stop.fill")
            }
            .buttonStyle(DSButtonStyle(kind: .ghost, size: .small))
            .disabled(replayPlayer.playbackState == .notStarted)
            .pointerCursor(isEnabled: replayPlayer.playbackState != .notStarted)
            .help("Stop")
            .accessibilityLabel("Stop")

            if let currentSentenceText = replayPlayer.currentSentenceText {
                Text(currentSentenceText)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textSecondary)
                    .lineLimit(2)
            }
        }
    }

    private var playButtonTitle: String {
        switch replayPlayer.playbackState {
        case .playing: return String(localized: "Pause", comment: "Kept lesson: button that pauses the replay.")
        case .paused: return String(localized: "Resume", comment: "Kept lesson: button that resumes the replay.")
        case .notStarted, .finished: return String(localized: "Play", comment: "Kept lesson: button that plays the replay.")
        }
    }

    private func togglePlayback() {
        if replayPlayer.playbackState == .playing {
            replayPlayer.pause()
        } else {
            replayPlayer.play()
        }
    }
}

// MARK: - Window visibility

/// Calls `onWindowHidden` when the window holding this view stops being
/// visible: closed (the main window only hides), minimized, fully covered,
/// or elfhub hidden; and `onWindowVisible` when it is on screen (also when
/// the view first lands in a visible window).
private struct WindowHiddenObserver: NSViewRepresentable {
    let onWindowHidden: () -> Void
    var onWindowVisible: () -> Void = {}

    func makeNSView(context: Context) -> WindowHiddenObserverView {
        WindowHiddenObserverView()
    }

    func updateNSView(_ windowHiddenObserverView: WindowHiddenObserverView, context: Context) {
        windowHiddenObserverView.onWindowHidden = onWindowHidden
        windowHiddenObserverView.onWindowVisible = onWindowVisible
    }

    final class WindowHiddenObserverView: NSView {
        var onWindowHidden: (() -> Void)?
        var onWindowVisible: (() -> Void)?
        private var occlusionObserver: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let occlusionObserver {
                NotificationCenter.default.removeObserver(occlusionObserver)
                self.occlusionObserver = nil
            }
            guard let window else { return }
            if window.occlusionState.contains(.visible) {
                // After this layout pass: the card's state changes with it.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.window?.occlusionState.contains(.visible) == true else { return }
                    self.onWindowVisible?()
                }
            }
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window else { return }
                    if window.occlusionState.contains(.visible) {
                        self.onWindowVisible?()
                    } else {
                        self.onWindowHidden?()
                    }
                }
            }
        }

        deinit {
            if let occlusionObserver {
                NotificationCenter.default.removeObserver(occlusionObserver)
            }
        }
    }
}
