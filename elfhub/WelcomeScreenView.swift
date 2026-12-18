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
//  Its arrival is the only thing in the app that moves in by itself: the
//  heading rises, then the words and button rise and fade in, then the
//  igloo. Under Reduce Motion everything is simply there.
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
}

// MARK: - Welcome screen

struct WelcomeScreenView: View {
    /// "Set up your Elf": on to onboarding's first step.
    let onContinue: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Set once the welcome is on screen; every part animates from its
    /// starting place to rest when it changes.
    @State private var hasArrived = false

    /// The igloo is drawn 130 pt wide (its artwork is 260 and 520 px, so it
    /// stays crisp on every display).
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
        .onAppear { hasArrived = true }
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
                    facts: ["No elfhub account or server", "You choose the model", "Your chats stay on this Mac"],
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
