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
        case .dictationRunning: availability.isDictationRunning = true
        case .modelDownloading: availability.isModelDownloading = true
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

    @Test func theMatrixCoversSevenThings() {
        #expect(AppRelaunchBlockingReason.allCases.count == 7)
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

    // MARK: - Review fixes

    @Test func aWaitingUpdateIsHandedToSparklesInstallWindowInsteadOfTheHelper() {
        #expect(AppRelauncher.relaunchMethod(isUpdateWaitingForQuit: true) == .showSparklesWaitingUpdate)
        #expect(AppRelauncher.relaunchMethod(isUpdateWaitingForQuit: false) == .waitForQuitThenOpen)
    }

    @MainActor
    @Test func relaunchSavesTheWalkBeforeSparkleOrTheHelper() {
        for isUpdateWaitingForQuit in [true, false] {
            var stepsTaken: [String] = []
            let didStart = AppRelauncher.relaunchForNewAppLanguage(
                isUpdateWaitingForQuit: isUpdateWaitingForQuit,
                steps: AppRelauncher.LanguageRelaunchSteps(
                    saveWalkBeforeRelaunch: { stepsTaken.append("save walk") },
                    showSparklesWaitingUpdate: { stepsTaken.append("sparkle") },
                    relaunchWithHelper: { stepsTaken.append("helper"); return true },
                    noteRelaunchFailed: { stepsTaken.append("failed") }
                )
            )
            #expect(didStart)
            #expect(stepsTaken == ["save walk", isUpdateWaitingForQuit ? "sparkle" : "helper"])
        }
    }

    @MainActor
    @Test func aHelperThatCantStartClearsTheWalksReopening() {
        var stepsTaken: [String] = []
        let didStart = AppRelauncher.relaunchForNewAppLanguage(
            isUpdateWaitingForQuit: false,
            steps: AppRelauncher.LanguageRelaunchSteps(
                saveWalkBeforeRelaunch: { stepsTaken.append("save walk") },
                showSparklesWaitingUpdate: { stepsTaken.append("sparkle") },
                relaunchWithHelper: { stepsTaken.append("helper"); return false },
                noteRelaunchFailed: { stepsTaken.append("failed") }
            )
        )
        #expect(!didStart)
        #expect(stepsTaken == ["save walk", "helper", "failed"])
    }

    @Test func aHelperThatCantStartLeavesElfhubOpen() {
        struct HelperCouldNotStart: Error {}
        var timesTerminated = 0
        let didRelaunch = AppRelauncher.relaunch(startHelper: { _ in throw HelperCouldNotStart() }, terminate: { timesTerminated += 1 })
        #expect(!didRelaunch)
        #expect(timesTerminated == 0)
        #expect(!AppRelauncher.helperCouldNotStartMessage.isEmpty)

        var startedCommands: [AppRelauncher.RelaunchCommand] = []
        let didRelaunchWithHelper = AppRelauncher.relaunch(startHelper: { startedCommands.append($0) }, terminate: { timesTerminated += 1 })
        #expect(didRelaunchWithHelper)
        #expect(startedCommands.count == 1)
        #expect(timesTerminated == 1)
    }

    @Test func aFailedOpenIsTriedOnceMoreHalfASecondLater() {
        let script = AppRelauncher.relaunchCommand(processIdentifier: 1, appBundlePath: "/A.app").arguments[1]
        #expect(script.components(separatedBy: "/usr/bin/open").count - 1 == 2)
        #expect(script.contains("&& exit 0"))
        #expect(script.contains("/bin/sleep 0.5"))
    }

    @Test func theReasonsAndTheRelaunchLineStayShortInEveryLanguage() throws {
        let entriesByKey = Dictionary(try StringCatalogScanner.loadCatalog().entries.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let catalogKeys = AppRelaunchBlockingReason.allCases.map(\.shownReason)
            + ["elfhub will use %@ after it relaunches.", AppRelauncher.helperCouldNotStartMessage]
        for catalogKey in catalogKeys {
            let entry = try #require(entriesByKey[catalogKey], "\(catalogKey)")
            #expect(SettingsTextScanner.wordCount(of: StringCatalogScanner.normalized(catalogKey: catalogKey)) <= 14, "\(catalogKey)")
            for language in ["es", "hi"] {
                let translatedValues = try #require(entry.valuesByLanguage[language], "[\(language)] \(catalogKey)")
                for translatedValue in translatedValues {
                    #expect(
                        SettingsTextScanner.wordCount(of: StringCatalogScanner.normalized(catalogKey: translatedValue)) <= 14,
                        "[\(language)] \(translatedValue)"
                    )
                }
            }
        }
    }
}
