//
//  CompanionStatusPillView.swift
//  elfhub
//
//  The small status pill at the top-center of the primary-focus screen, just
//  under the menu bar / notch. It shows what elfhub is doing — listening,
//  thinking, acting or dictating (what the Elf says goes in LiveCaptionPanel,
//  below) — so status never depends on a cursor following the mouse. While
//  listening or dictating it also shows the words heard so far, the newest
//  dimmer because they may still change. Rendered inside the click-through
//  overlay, so it is purely informational; Esc stops elfhub.
//

import SwiftUI

struct CompanionStatusPillView: View {
    let statusPillPhase: CompanionStatusPillPhase
    let audioPowerLevel: CGFloat
    /// Words heard so far in this take; shown while listening or dictating.
    var heardText: String = ""
    /// Hands-free is on: its listening dot stays in the pill beside whatever
    /// else the pill says, so the open microphone is always shown.
    var isHandsFreeModeOn: Bool = false

    private let pillMaximumWidth: CGFloat = 520
    /// The size of the mark in front of the words, and of the box each mark
    /// (dot, spinner, glyph) sits in, so the words don't shift between states.
    fileprivate static let leadingMarkSize: CGFloat = 14

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            leadingIndicator
            pillText
            if Self.showsTrailingHandsFreeDot(for: statusPillPhase, isHandsFreeModeOn: isHandsFreeModeOn) {
                ListeningDotView(audioPowerLevel: 0)
                    .accessibilityLabel("Hands-free is on")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            // Night, the igloo's doorway: solid, the same in light and dark,
            // and readable over anything on screen. Circular ends: a capsule's
            // continuous corners overshoot its height, which shows as ticks at
            // its ends once it is outlined.
            Capsule(style: .circular)
                .fill(DS.Colors.night)
                .overlay(
                    Capsule(style: .circular)
                        .strokeBorder(DS.Colors.hairlineOnNight, lineWidth: 1)
                )
                .dsOverlayShadow(.panel)
        )
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: pillMaximumWidth)
    }

    @ViewBuilder
    private var leadingIndicator: some View {
        switch statusPillPhase {
        case .listening, .handsFree:
            ListeningDotView(audioPowerLevel: audioPowerLevel)
        case .dictating:
            // The user's own words, for their own field: the user's blue,
            // not the Elf's pen.
            ListeningDotView(audioPowerLevel: audioPowerLevel, dotColor: DS.Colors.overlayUserInk)
        case .thinking, .transcribing, .acting, .dictationWorking:
            ThinkingSpinnerView()
        case .hint, .waitingForApproval:
            // The flat glyph, the one mark elfhub puts in front of a hint.
            Image("MenuBarIcon")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: Self.leadingMarkSize, height: Self.leadingMarkSize)
                .foregroundColor(DS.Colors.textOnNight)
                .accessibilityHidden(true)
        case .hidden:
            EmptyView()
        }
    }

    /// The words the pill shows for a phase, as one line of text: nil for the phases that lay their words out
    /// themselves (an Elf acting: a line and an Esc keycap) or show none. Pure, so the words can be tested.
    static func labelText(for statusPillPhase: CompanionStatusPillPhase) -> String? {
        switch statusPillPhase {
        case .handsFree:
            return String(localized: "Hands-free on", comment: "Status pill while hands-free mode is on.")
        case .listening:
            return String(localized: "Listening…", comment: "Status pill while the Elf is listening.")
        case let .dictating(handsFreeStopHint):
            return handsFreeStopHint.map {
                String(localized: "Dictating… \($0)", comment: "Status pill while dictating; the argument says how to stop hands-free.")
            } ?? String(localized: "Dictating…", comment: "Status pill while dictating.")
        case let .dictationWorking(label):
            return label
        case .thinking:
            return String(localized: "Thinking…", comment: "Status pill while the Elf is thinking.")
        case .transcribing:
            return String(localized: "Transcribing…", comment: "Status pill while speech is being transcribed.")
        case let .hint(hintText):
            return hintText
        case let .waitingForApproval(summary):
            return summary
        case .acting, .hidden:
            return nil
        }
    }

    @ViewBuilder
    private var pillText: some View {
        switch statusPillPhase {
        case .listening, .dictating:
            // The words heard so far sit under the label.
            labelWithHeardText(Self.labelText(for: statusPillPhase) ?? "")
        case .dictationWorking, .thinking, .transcribing, .hint, .waitingForApproval, .handsFree:
            pillLabel(Self.labelText(for: statusPillPhase) ?? "")
        case let .acting(summary):
            VStack(alignment: .leading, spacing: 2) {
                Text(summary)
                    .font(DS.Typography.smallMedium)
                    .foregroundColor(DS.Colors.textOnNight)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    DSKeycap("Esc", isOnNight: true)
                    Text("to stop")
                        .font(DS.Typography.smallMedium)
                        .foregroundColor(DS.Colors.textOnNightMuted)
                }
            }
        case .hidden:
            EmptyView()
        }
    }

    /// Hands-free's dot after the words: only while the mode is on and the
    /// phase doesn't already lead with the orange listening dot. Pure, so
    /// "always shown while on" can be tested.
    static func showsTrailingHandsFreeDot(for statusPillPhase: CompanionStatusPillPhase, isHandsFreeModeOn: Bool) -> Bool {
        guard isHandsFreeModeOn else { return false }
        switch statusPillPhase {
        case .listening, .handsFree, .hidden:
            return false
        case .thinking, .transcribing, .acting, .hint, .dictating, .dictationWorking, .waitingForApproval:
            return true
        }
    }

    private func pillLabel(_ text: String) -> some View {
        Text(text)
            .font(DS.Typography.smallMedium)
            .foregroundColor(DS.Colors.textOnNight)
    }

    /// The label, and under it the end of what's been heard (two lines at
    /// most, cut at the start).
    @ViewBuilder
    private func labelWithHeardText(_ label: String) -> some View {
        let splitHeardText = HeardTextDisplay.split(heardText)
        if splitHeardText.settledText.isEmpty && splitHeardText.unsettledText.isEmpty {
            pillLabel(label)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                pillLabel(label)
                (Text(splitHeardText.settledText).foregroundColor(DS.Colors.textOnNight)
                    + Text(splitHeardText.unsettledText).foregroundColor(DS.Colors.textOnNightMuted))
                    .font(DS.Typography.smallMedium)
                    .lineLimit(2)
                    .truncationMode(.head)
                    .accessibilityLabel(heardText)
            }
        }
    }
}

// MARK: - Listening Dot

/// A small dot beside the word "Listening…" that swells with the live
/// microphone level while push-to-talk is held. It shows state, so it may
/// move; it moves only with the voice (nothing idles), and not at all with
/// Reduce Motion.
struct ListeningDotView: View {
    let audioPowerLevel: CGFloat
    /// The listening dot is the Elf's pen about to be used: orange.
    /// Dictation, which no Elf takes part in, uses the user's blue.
    var dotColor: Color = DS.Colors.elfPen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let dotDiameter: CGFloat = 8
    /// How much bigger the dot is at the loudest: 1.5 times its size.
    private static let loudestScaleGrowth: CGFloat = 0.5

    /// 1 at rest, up to 1.5 at the loudest, following the microphone: the
    /// first sliver of level is noise, and the rest is eased up so ordinary
    /// speech visibly moves the dot.
    static func scale(forAudioPowerLevel audioPowerLevel: CGFloat, reduceMotion: Bool) -> CGFloat {
        guard !reduceMotion else { return 1 }
        let normalizedAudioPowerLevel = max(audioPowerLevel - 0.008, 0)
        let easedAudioPowerLevel = pow(min(normalizedAudioPowerLevel * 2.85, 1), 0.76)
        return 1 + easedAudioPowerLevel * loudestScaleGrowth
    }

    var body: some View {
        Circle()
            .fill(dotColor)
            .frame(width: Self.dotDiameter, height: Self.dotDiameter)
            .scaleEffect(Self.scale(forAudioPowerLevel: audioPowerLevel, reduceMotion: reduceMotion))
            .animation(DS.Motion.animation(DS.Motion.audioLevel, reduceMotion: reduceMotion), value: audioPowerLevel)
            // A fixed box, so the swelling dot never moves the words beside it.
            .frame(width: CompanionStatusPillView.leadingMarkSize, height: CompanionStatusPillView.leadingMarkSize)
    }
}

// MARK: - Thinking Spinner

/// Small spinning arc shown while the model is working or actions are running.
struct ThinkingSpinnerView: View {
    @State private var isSpinning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .trim(from: 0.15, to: 0.85)
            .stroke(
                AngularGradient(
                    colors: [
                        DS.Colors.textOnNight.opacity(0.0),
                        DS.Colors.textOnNight
                    ],
                    center: .center
                ),
                style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
            )
            .frame(width: CompanionStatusPillView.leadingMarkSize, height: CompanionStatusPillView.leadingMarkSize)
            .rotationEffect(.degrees(isSpinning ? 360 : 0))
            // With Reduce Motion on, the ring stays still: the pill's
            // "Thinking…" text already says what's happening.
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(DS.Motion.animation(DS.Motion.spinnerRotation, reduceMotion: reduceMotion)) {
                    isSpinning = true
                }
            }
    }
}

// MARK: - Live caption panel

/// What the Elf is saying, as it says it (live captions, or a reply that
/// isn't spoken). A rectangle under the status pill on night — the same in
/// light and dark, readable over anything — whose newest line sits at the
/// bottom: older lines move up and fade out at the top instead of being
/// cut off with an ellipsis.
struct LiveCaptionPanel: View {
    let transcript: LiveCaptionTranscript

    static let panelWidth: CGFloat = 640
    private static let horizontalPadding: CGFloat = 18
    private static let captionFontSize: CGFloat = 16
    private static let lineHeight: CGFloat = 24
    private static let maximumVisibleLineCount: CGFloat = 4

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The caption's full height at the panel's width; the panel shows up to
    /// four lines of it, the newest at the bottom.
    @State private var measuredTextHeight: CGFloat = 0

    private var maximumTextHeight: CGFloat { Self.lineHeight * Self.maximumVisibleLineCount }
    private var isOverflowing: Bool { measuredTextHeight > maximumTextHeight + 1 }

    var body: some View {
        let textWidth = Self.panelWidth - Self.horizontalPadding * 2
        Text(transcript.visibleText)
            .font(DS.Typography.interface(size: Self.captionFontSize, weight: .medium))
            .foregroundColor(DS.Colors.textOnNight)
            .lineSpacing(Self.lineHeight - Self.captionFontSize - 4)
            .multilineTextAlignment(.leading)
            .frame(width: textWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(
                GeometryReader { textGeometry in
                    Color.clear.preference(key: LiveCaptionTextHeightKey.self, value: textGeometry.size.height)
                }
            )
            // As tall as the text, up to four lines; taller text keeps its
            // newest lines at the bottom and moves the oldest off the top.
            .frame(height: min(max(measuredTextHeight, Self.lineHeight), maximumTextHeight), alignment: .bottom)
            .clipped()
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(isOverflowing ? 0.2 : 1), location: 0),
                        .init(color: .black, location: isOverflowing ? 0.35 : 0),
                        .init(color: .black, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .onPreferenceChange(LiveCaptionTextHeightKey.self) { newTextHeight in
                measuredTextHeight = newTextHeight
            }
            .padding(.horizontal, Self.horizontalPadding)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                    .fill(DS.Colors.night)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                    .strokeBorder(DS.Colors.hairlineOnNight, lineWidth: 1)
            )
            .dsOverlayShadow(.panel)
            .animation(DS.Motion.animation(DS.Motion.fast, reduceMotion: reduceMotion), value: measuredTextHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(transcript.visibleText)
    }
}

private struct LiveCaptionTextHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
