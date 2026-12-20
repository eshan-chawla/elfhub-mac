//
//  AppRelaunchAvailabilityTests.swift
//  elfhubTests
//
//  "Relaunch now" after a language change: allowed only when nothing would
//  be cut off (a reply or push-to-talk, screen work, hands-free, a
//  background task, the tour), and when not, it says why, one reason at a
//  time. The relaunch itself waits for this copy of elfhub to quit before
//  opening the app again, so two never run at once; its command passes the
//  process id and the app's path as arguments, never inside the script.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct AppRelaunchAvailabilityTests {

    private static let nothingRunning = AppRelaunchAvailability(
        isReplyRunning: false,
        isScreenWorkRunning: false,
        isHandsFreeOn: false,
        isBackgroundTaskRunning: false,
        isTourActive: false
    )

    @Test func withNothingRunningARelaunchIsAllowed() {
        #expect(Self.nothingRunning.allowsRelaunch)
        #expect(Self.nothingRunning.blockingReason == nil)
    }

    /// Only the one thing that `expectedBlockingReason` names is running.
    private static func availabilityWithOnlyTheThingThatGives(_ expectedBlockingReason: AppRelaunchBlockingReason) -> AppRelaunchAvailability {
        var availability = nothingRunning
        switch expectedBlockingReason {
        case .replyRunning: availability.isReplyRunning = true
        case .screenWorkRunning: availability.isScreenWorkRunning = true
        case .handsFreeOn: availability.isHandsFreeOn = true
        case .backgroundTaskRunning: availability.isBackgroundTaskRunning = true
        case .tourRunning: availability.isTourActive = true
        }
        return availability
    }

    @Test(arguments: AppRelaunchBlockingReason.allCases)
    func eachRunningThingHoldsTheRelaunchBackWithItsOwnReason(expectedBlockingReason: AppRelaunchBlockingReason) {
        let availability = Self.availabilityWithOnlyTheThingThatGives(expectedBlockingReason)
        #expect(!availability.allowsRelaunch)
        #expect(availability.blockingReason == expectedBlockingReason)
    }

    @Test func theMatrixCoversFiveThings() {
        #expect(AppRelaunchBlockingReason.allCases.count == 5)
    }

    @Test func screenWorkIsNamedBeforeTheReplyThatAskedForIt() {
        var availability = Self.nothingRunning
        availability.isReplyRunning = true
        availability.isScreenWorkRunning = true
        availability.isBackgroundTaskRunning = true
        #expect(availability.blockingReason == .screenWorkRunning)
    }

    @Test func everyReasonHasWordsToShow() {
        for blockingReason in AppRelaunchBlockingReason.allCases {
            #expect(!blockingReason.shownReason.isEmpty)
        }
    }

    @Test func theRelaunchCommandWaitsForThisProcessThenOpensTheApp() {
        let relaunchCommand = AppRelauncher.relaunchCommand(
            processIdentifier: 4242,
            appBundlePath: "/Applications/elfhub \"beta\".app"
        )
        #expect(relaunchCommand.executablePath == "/bin/sh")
        #expect(relaunchCommand.arguments.first == "-c")
        let script = relaunchCommand.arguments[1]
        #expect(script.contains("kill -0"))
        #expect(script.contains("/usr/bin/open"))
        // The process id and the path go in as arguments, never into the script.
        #expect(!script.contains("4242"))
        #expect(!script.contains("elfhub \"beta\".app"))
        #expect(Array(relaunchCommand.arguments.suffix(2)) == ["4242", "/Applications/elfhub \"beta\".app"])
    }
}
