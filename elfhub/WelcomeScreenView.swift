//
//  WelcomeScreenView.swift
//  elfhub
//
//  The first thing a new user sees: the whole main window in Igloo Blue —
//  the one screen in the app where blue is the background — with the igloo,
//  the Mac line in Fraunces, the sentence that says an Elf is an AI agent,
//  "Set up your Elf" and three facts about where things live. MainAppView
//  shows it instead of the sidebar and onboarding until setup has begun
//  (MainAppView.showsWelcomeScreen). It looks the same in light and dark.
//
//  Its arrival is the only thing in the app that moves in by itself, once
//  per launch (WelcomeArrivalRecord): the heading rises, then the words and
//  button rise and fade in, then the igloo. Under Reduce Motion, and when
//  the welcome comes back later in the same launch, everything is simply
//  there.
//

import SwiftUI

// MARK: - Arrival

/// The three parts of the welcome that arrive one after another, and how
/// each one moves.
enum WelcomeArrival {
    case heading
    /// The sentence, "Set up your Elf" and the facts under it.
    case textAndButtons
    case igloo

    /// How far below its place the part starts, in points.
    var riseDistance: CGFloat {
        switch self {
        case .heading: return 12
        case .textAndButtons: return 8
        case .igloo: return 12
        }
    }

    /// Whether the part fades in as it rises. The heading only rises, so the
    /// first thing on screen is already readable.
    var fades: Bool {
        switch self {
        case .heading: return false
        case .textAndButtons: return true
        case .igloo: return true
        }
    }

    /// Seconds the part takes to come to rest.
    var duration: Double {
        switch self {
        case .heading: return 0.6
        case .textAndButtons: return 0.5
        case .igloo: return 0.6
        }
    }

    /// Seconds after the welcome appears before the part starts moving.
    var delay: Double {
        switch self {
        case .heading: return 0
        case .textAndButtons: return 0.12
        case .igloo: return 0.22
        }
    }

    /// Where the part starts, below its resting place: nowhere else under
    /// Reduce Motion.
    static func startingOffset(for part: WelcomeArrival, reduceMotion: Bool) -> CGFloat {
        reduceMotion ? 0 : part.riseDistance
    }

    /// How visible the part is before it arrives: fully, under Reduce Motion
    /// or for a part that only rises.
    static func startingOpacity(for part: WelcomeArrival, reduceMotion: Bool) -> Double {
        if reduceMotion || !part.fades { return 1 }
        return 0
    }

    /// How a welcome comes to rest when it appears. Every welcome comes to rest, so its parts can never stay
    /// hidden; only the one that claimed this launch's arrival moves there.
    enum OnAppear: Equatable {
        case arrivesWithItsMotion
        case comesToRestWithoutMoving
    }

    static func onAppear(claimedTheArrival: Bool) -> OnAppear {
        claimedTheArrival ? .arrivesWithItsMotion : .comesToRestWithoutMoving
    }
}

/// Whether the welcome's arrival has played in this launch of the app. It
/// plays once: a welcome shown again in the same launch ("Back" from the
/// first step, "Redo onboarding") is simply there, at rest.
@MainActor
final class WelcomeArrivalRecord {
    /// The record for this run of the app; it lives as long as the process.
    static let thisLaunch = WelcomeArrivalRecord()

    private(set) var hasPlayed: Bool

    init(hasPlayed: Bool = false) {
        self.hasPlayed = hasPlayed
    }

    /// True the first time only, and marks the arrival as played.
    func claimTheArrival() -> Bool {
        guard !hasPlayed else { return false }
        hasPlayed = true
        return true
    }
}

// MARK: - Welcome screen

struct WelcomeScreenView: View {
    /// "Set up your Elf": on to onboarding's first step.
    let onContinue: () -> Void
    private let arrivalRecord: WelcomeArrivalRecord

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// True once the parts are at rest; every part animates from its
    /// starting place to rest when it turns true. Starts true when the
    /// arrival already played in this launch, so nothing moves.
    @State private var hasArrived: Bool

    /// `arrivalRecord` is the launch's own; the snapshot tests pass one that
    /// has already played, to draw the welcome at rest.
    init(onContinue: @escaping () -> Void, arrivalRecord: WelcomeArrivalRecord = .thisLaunch) {
        self.onContinue = onContinue
        self.arrivalRecord = arrivalRecord
        self._hasArrived = State(initialValue: arrivalRecord.hasPlayed)
    }

    /// The igloo is drawn 130 pt wide. Its artwork is cropped to the igloo's
    /// own edges, so the igloo itself is that wide, and is 260 and 520 px
    /// wide, so it stays crisp on every display.
    private static let iglooWidth: CGFloat = 130

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(
                colors: [DS.Colors.welcomeGroundTop, DS.Colors.welcomeGroundBottom],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            welcomeColumn
                // Below the title bar band, so the window buttons never sit
                // over the igloo or the heading, even at the smallest window.
                .padding(.top, MainWindowChrome.titleBarHeight)
                .padding(.bottom, 24)
                .padding(.horizontal, 40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // The title bar band over the blue: dragging it moves the window,
            // and the window buttons on it keep their clicks.
            WindowDragArea()
                .frame(height: MainWindowChrome.titleBarHeight)
        }
        .onAppear {
            switch WelcomeArrival.onAppear(claimedTheArrival: arrivalRecord.claimTheArrival()) {
            case .arrivesWithItsMotion:
                hasArrived = true
            case .comesToRestWithoutMoving:
                // Another welcome claimed the arrival after this one was made, so this one started away from
                // rest: put it at rest at once, with no animation.
                var restingWithoutMotion = Transaction()
                restingWithoutMotion.disablesAnimations = true
                withTransaction(restingWithoutMotion) { hasArrived = true }
            }
        }
    }

    private var welcomeColumn: some View {
        VStack(spacing: 0) {
            Image("IglooAlone")
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: Self.iglooWidth)
                .accessibilityHidden(true)
                .arriving(.igloo, hasArrived: hasArrived, reduceMotion: reduceMotion)
                .padding(.bottom, 16)

            Text("The place for Elfs to live on your machine.")
                .dsDisplayHeading(size: DS.Typography.DisplaySize.welcome)
                .foregroundColor(DS.Colors.textOnNight)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 520)
                .accessibilityAddTraits(.isHeader)
                .arriving(.heading, hasArrived: hasArrived, reduceMotion: reduceMotion)
                .padding(.bottom, 14)

            VStack(spacing: 28) {
                Text("Your Elf is an AI agent: it looks at your screen when you ask, points at what matters, and acts only when you say so.")
                    .font(DS.Typography.interface(size: 15))
                    .foregroundColor(DS.Colors.textOnNight)
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 460)

                Button("Set up your Elf", action: onContinue)
                    .dsInvertedButtonStyle()
                    .keyboardShortcut(.defaultAction)

                DSFactList(
                    facts: [
                        String(localized: "No elfhub account or server", comment: "Welcome screen: first fact under Set up your Elf."),
                        String(localized: "You choose the model", comment: "Welcome screen: second fact under Set up your Elf."),
                        String(localized: "Your chats stay on this Mac", comment: "Welcome screen: third fact under Set up your Elf."),
                    ],
                    textColor: DS.Colors.textOnNight
                )
            }
            .arriving(.textAndButtons, hasArrived: hasArrived, reduceMotion: reduceMotion)
        }
    }
}

private extension View {
    /// Holds `part` at its starting place until the welcome has arrived,
    /// then moves it to rest on the part's own beat (never under Reduce
    /// Motion, where the starting place is the resting one).
    func arriving(_ part: WelcomeArrival, hasArrived: Bool, reduceMotion: Bool) -> some View {
        self
            .offset(y: hasArrived ? 0 : WelcomeArrival.startingOffset(for: part, reduceMotion: reduceMotion))
            .opacity(hasArrived ? 1 : WelcomeArrival.startingOpacity(for: part, reduceMotion: reduceMotion))
            .animation(
                DS.Motion.animation(DS.Motion.arrival(duration: part.duration, delay: part.delay), reduceMotion: reduceMotion),
                value: hasArrived
            )
    }
}
