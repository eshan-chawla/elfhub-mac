//
//  HandsFreeIndicatorTests.swift
//  elfhubTests
//
//  While hands-free is on, the status pill and the menu bar glyph show it
//  the whole time: the pill never hides (it shows the mode when nothing
//  else, and the orange listening dot beside anything else), and the glyph
//  carries the dot. Both follow only the event bus.
//

import Combine
import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct HandsFreeIndicatorTests {

    private func makeOverlayModel() -> (CompanionEventBus, ScreenGuidanceOverlayModel) {
        let companionEventBus = CompanionEventBus()
        let overlayModel = ScreenGuidanceOverlayModel(
            eventBus: companionEventBus,
            audioPowerLevelPublisher: Just(CGFloat(0)).eraseToAnyPublisher(),
            // Hides fire only when a test says so: none here, so a hide can't race the checks.
            scheduleDelayedAction: { _, _ in Task {} }
        )
        return (companionEventBus, overlayModel)
    }

    /// The model receives events on the main queue; let them arrive.
    private func letEventsArrive() async {
        try? await Task.sleep(nanoseconds: 50_000_000)
    }

    @Test func thePillMovesToAScreenThatIsStillThereWhenDisplaysChange() async {
        let laptopScreen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let externalScreen = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
        let (companionEventBus, overlayModel) = makeOverlayModel()
        companionEventBus.emit(.handsFreeModeChanged(isOn: true))
        await letEventsArrive()
        // (Turning on puts the pill on this Mac's real screens; these tests use two made-up ones.)
        overlayModel.screensChanged(currentScreenFrames: [laptopScreen, externalScreen], preferredScreenFrame: externalScreen)
        #expect(overlayModel.statusPillScreenFrame != nil)
        overlayModel.screensChanged(currentScreenFrames: [externalScreen], preferredScreenFrame: externalScreen)
        #expect(overlayModel.statusPillScreenFrame == externalScreen)

        // The external display is unplugged: the pill must be on a screen that exists.
        overlayModel.screensChanged(currentScreenFrames: [laptopScreen], preferredScreenFrame: laptopScreen)
        #expect(overlayModel.statusPillPhase != .hidden)
        let pillScreenFrame = try? #require(overlayModel.statusPillScreenFrame)
        #expect(pillScreenFrame == laptopScreen)

        // A screen that is still there keeps the pill, at its new size.
        let resizedLaptopScreen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        overlayModel.screensChanged(currentScreenFrames: [externalScreen, resizedLaptopScreen], preferredScreenFrame: externalScreen)
        #expect(overlayModel.statusPillScreenFrame == resizedLaptopScreen)
    }

    @Test func turningTheModeOnPutsThePillOnACurrentScreen() {
        let laptopScreen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let goneScreen = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
        #expect(ScreenGuidanceOverlayModel.pillScreenFrame(goneScreen, onCurrentScreens: [laptopScreen], preferredScreenFrame: laptopScreen) == laptopScreen)
        #expect(ScreenGuidanceOverlayModel.pillScreenFrame(nil, onCurrentScreens: [laptopScreen], preferredScreenFrame: nil) == laptopScreen)
        #expect(ScreenGuidanceOverlayModel.pillScreenFrame(laptopScreen, onCurrentScreens: [goneScreen, laptopScreen], preferredScreenFrame: goneScreen) == laptopScreen)
    }

    @Test func thePillShowsTheModeWheneverNothingElseIs() async {
        let (companionEventBus, overlayModel) = makeOverlayModel()
        #expect(overlayModel.statusPillPhase == .hidden)

        companionEventBus.emit(.handsFreeModeChanged(isOn: true))
        await letEventsArrive()
        #expect(overlayModel.isHandsFreeModeOn)
        #expect(overlayModel.statusPillPhase == .handsFree)

        // A turn takes the pill and gives it back.
        companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: CGRect(x: 0, y: 0, width: 1000, height: 800)))
        companionEventBus.emit(.listeningStarted)
        await letEventsArrive()
        #expect(overlayModel.statusPillPhase == .listening)
        companionEventBus.emit(.processingStarted)
        await letEventsArrive()
        #expect(overlayModel.statusPillPhase == .thinking)
        companionEventBus.emit(.speechStarted)
        await letEventsArrive()
        #expect(overlayModel.statusPillPhase == .handsFree, "thinking hides when speech starts; hands-free stays")

        // Esc clears everything else, never the mode's pill.
        companionEventBus.emit(.allGuidanceDismissed)
        await letEventsArrive()
        #expect(overlayModel.statusPillPhase == .handsFree)

        companionEventBus.emit(.handsFreeModeChanged(isOn: false))
        await letEventsArrive()
        #expect(!overlayModel.isHandsFreeModeOn)
        #expect(overlayModel.statusPillPhase == .hidden)
    }

    @Test func theShownPhaseNeverHidesWhileTheModeIsOn() {
        let everyPhase: [CompanionStatusPillPhase] = [
            .hidden, .listening, .thinking, .transcribing, .acting(summary: "Clicking Save"), .hint("Hi"),
            .dictating(handsFreeStopHint: nil), .dictationWorking("Typing…"), .handsFree,
        ]
        for turnPhase in everyPhase {
            let shownPhase = ScreenGuidanceOverlayModel.shownStatusPillPhase(turnStatusPillPhase: turnPhase, isHandsFreeModeOn: true)
            #expect(shownPhase != .hidden)
            // On: the orange dot is in the pill, leading or trailing.
            let leadsWithTheListeningDot = shownPhase == .listening || shownPhase == .handsFree
            let hasTrailingDot = CompanionStatusPillView.showsTrailingHandsFreeDot(for: shownPhase, isHandsFreeModeOn: true)
            #expect(leadsWithTheListeningDot != hasTrailingDot, "exactly one hands-free dot for \(turnPhase)")
            // Off: unchanged, and no hands-free dot.
            #expect(ScreenGuidanceOverlayModel.shownStatusPillPhase(turnStatusPillPhase: turnPhase, isHandsFreeModeOn: false) == turnPhase)
            #expect(!CompanionStatusPillView.showsTrailingHandsFreeDot(for: turnPhase, isHandsFreeModeOn: false))
        }
    }

    @Test func thePillSaysTheModeIsOn() {
        #expect(CompanionStatusPillView.labelText(for: .handsFree) == "Hands-free on")
    }

    @Test func theMenuBarGlyphCarriesTheDotWhileTheModeIsOn() {
        let onAppearance = MenuBarStatusItemAppearance.forHandsFreeMode(isOn: true)
        #expect(onAppearance.showsHandsFreeDot)
        #expect(onAppearance.toolTip.localizedCaseInsensitiveContains("hands-free"))
        #expect(onAppearance.accessibilityLabel.localizedCaseInsensitiveContains("hands-free"))
        let offAppearance = MenuBarStatusItemAppearance.forHandsFreeMode(isOn: false)
        #expect(!offAppearance.showsHandsFreeDot)
        #expect(offAppearance.toolTip == "elfhub")
    }

    @Test func aSessionDrivesTheOverlayThroughTheBus() async {
        let (companionEventBus, overlayModel) = makeOverlayModel()
        let log = HandsFreeTestLog()
        // Kept here: the session holds its sink weakly.
        let utteranceSink = FakeHandsFreeUtteranceSink()
        let session = HandsFreeSession(
            microphone: FakeHandsFreeMicrophone(log: log),
            utteranceSink: utteranceSink,
            companionEventBus: companionEventBus,
            screenWatcher: FakeComputerUseWakeGuard(),
            startRepeatingTimer: { _, _ in {} }
        )
        #expect(session.start() == .started)
        await letEventsArrive()
        #expect(overlayModel.statusPillPhase == .handsFree)
        session.end(.turnedOffByUser)
        await letEventsArrive()
        #expect(overlayModel.statusPillPhase == .hint(HandsFreeEndReason.turnedOffByUser.pillText))
        #expect(!overlayModel.isHandsFreeModeOn)
    }
}
