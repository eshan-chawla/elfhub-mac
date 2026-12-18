//
//  WelcomeScreenTests.swift
//  elfhubTests
//
//  The whole-window welcome shows only before setup has begun — never to
//  someone who quit in the middle of setup, nor to someone who finished it —
//  and its one arrival stands still under Reduce Motion.
//

import SwiftUI
import Testing
@testable import elfhub

@MainActor
struct WelcomeScreenTests {

    @Test func theWelcomeShowsOnlyBeforeSetupHasBegun() {
        #expect(MainAppView.showsWelcomeScreen(hasCompletedOnboarding: false, onboardingStepToResume: 0))
        // Quit and reopen in the middle of setup: straight back to that step.
        #expect(!MainAppView.showsWelcomeScreen(hasCompletedOnboarding: false, onboardingStepToResume: 4))
        // Setup done, permissions revoked later: the permissions list, never the welcome.
        #expect(!MainAppView.showsWelcomeScreen(hasCompletedOnboarding: true, onboardingStepToResume: 0))
    }

    @Test func aSavedStepThatIsNoStepOpensTheWelcome() {
        // The onboarding pane starts at its welcome for such a value, and its
        // welcome case draws nothing: the window would be empty without this.
        #expect(MainAppView.showsWelcomeScreen(hasCompletedOnboarding: false, onboardingStepToResume: 99))
        #expect(MainAppView.showsWelcomeScreen(hasCompletedOnboarding: false, onboardingStepToResume: -1))
        #expect(!MainAppView.showsWelcomeScreen(hasCompletedOnboarding: true, onboardingStepToResume: 99))
    }

    @Test func theArrivalStandsStillUnderReduceMotion() {
        for part in [WelcomeArrival.heading, .textAndButtons, .igloo] {
            #expect(WelcomeArrival.startingOffset(for: part, reduceMotion: true) == 0)
            #expect(WelcomeArrival.startingOpacity(for: part, reduceMotion: true) == 1)
        }
        #expect(WelcomeArrival.startingOffset(for: .heading, reduceMotion: false) == 12)
        #expect(WelcomeArrival.startingOpacity(for: .heading, reduceMotion: false) == 1)   // rises, never fades
        #expect(WelcomeArrival.startingOffset(for: .textAndButtons, reduceMotion: false) == 8)
        #expect(WelcomeArrival.startingOpacity(for: .igloo, reduceMotion: false) == 0)
    }

    @Test func eachPartArrivesOnItsOwnBeat() {
        #expect(WelcomeArrival.heading.duration == 0.6)
        #expect(WelcomeArrival.textAndButtons.duration == 0.5)
        #expect(WelcomeArrival.igloo.duration == 0.6)
        #expect(WelcomeArrival.heading.delay == 0)
        #expect(WelcomeArrival.textAndButtons.delay == 0.12)
        #expect(WelcomeArrival.igloo.delay == 0.22)
        #expect(WelcomeArrival.igloo.riseDistance == 12)
        #expect(!WelcomeArrival.heading.fades)
    }

    @Test func theArrivalPlaysOnlyTheFirstTimeInALaunch() {
        let arrivalRecord = WelcomeArrivalRecord()
        // First welcome of the launch: it starts away from rest and arrives.
        #expect(!arrivalRecord.hasPlayed)
        #expect(arrivalRecord.claimTheArrival())
        #expect(arrivalRecord.hasPlayed)
        // Back from the first step, or Redo onboarding: already at rest.
        #expect(!arrivalRecord.claimTheArrival())
        #expect(arrivalRecord.hasPlayed)
    }

    @Test func aWelcomeShownAgainStartsAtRest() {
        // The view starts at rest exactly when the record says it played.
        #expect(WelcomeArrivalRecord(hasPlayed: true).hasPlayed)
        #expect(!WelcomeArrivalRecord(hasPlayed: true).claimTheArrival())
        #expect(!WelcomeArrivalRecord().hasPlayed)
    }

    /// Two welcomes made before either appears both start away from rest; the second to appear finds the arrival
    /// already claimed. It must still come to rest (its words and button would otherwise stay invisible), only
    /// without moving.
    @Test func aWelcomeThatDidNotClaimTheArrivalStillComesToRestWithoutMoving() {
        let arrivalRecord = WelcomeArrivalRecord()
        let firstWelcomeOnAppear = WelcomeArrival.onAppear(claimedTheArrival: arrivalRecord.claimTheArrival())
        let secondWelcomeOnAppear = WelcomeArrival.onAppear(claimedTheArrival: arrivalRecord.claimTheArrival())
        #expect(firstWelcomeOnAppear == .arrivesWithItsMotion)
        #expect(secondWelcomeOnAppear == .comesToRestWithoutMoving)
    }

    @Test func theFooterCountsTheStepsAfterTheWelcome() {
        #expect(OnboardingPane.numberedStepCount == 7)
        #expect(OnboardingPane.stepPositionAccessibilityLabel(for: .yourElf) == "Step 1 of 7: Your Elf")
        #expect(OnboardingPane.stepPositionAccessibilityLabel(for: .yourData) == "Step 7 of 7: Your data")
    }
}
