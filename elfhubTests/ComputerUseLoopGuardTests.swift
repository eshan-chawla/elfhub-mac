//
//  ComputerUseLoopGuardTests.swift
//  elfhubTests
//
//  A multi-step run stops on its own: at the step and time budgets, after
//  three failed steps in a row. Doing the same thing again is fine (a
//  fixed "next page" button is pressed once per page).
//  The screenshot fingerprint tells "the screen changed" from "nothing
//  happened" without being fooled by a blinking text cursor.
//

import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ComputerUseLoopGuardTests {

    private func click(_ x: Int, _ y: Int) -> CompanionScreenAction {
        .click(screenshotPixel: CGPoint(x: x, y: y), label: nil, screenNumber: nil)
    }

    @Test func aLookingStepKeepsGoingWithoutANote() {
        var loopGuard = ComputerUseLoopGuard()
        #expect(loopGuard.recordStep(actions: [], anyStepFailed: false, screenChanged: false) == .keepGoing(note: nil))
    }

    @Test func stopsAtTheStepBudget() {
        var loopGuard = ComputerUseLoopGuard()
        var verdicts: [ComputerUseGuardVerdict] = []
        for stepNumber in 1...loopGuard.limits.maximumSteps {
            verdicts.append(loopGuard.recordStep(actions: [click(stepNumber * 40, 10)], anyStepFailed: false, screenChanged: true))
        }
        #expect(verdicts.dropLast().allSatisfy { if case .keepGoing = $0 { return true }; return false })
        guard case .stopAndSummarize = verdicts.last else {
            Issue.record("expected the last step to end the run, got \(String(describing: verdicts.last))")
            return
        }
    }

    @Test func stopsWhenTimeRunsOut() {
        var loopGuard = ComputerUseLoopGuard()
        #expect(loopGuard.requestBudget.activeSecondsAllowed == loopGuard.limits.maximumActiveDurationInSeconds)
        loopGuard.requestBudget.recordActiveTime(seconds: loopGuard.requestBudget.activeSecondsAllowed + 1)
        #expect(loopGuard.requestBudget.hasRunOutOfActiveTime)
        let lateVerdict = loopGuard.recordStep(actions: [click(1, 1)], anyStepFailed: false, screenChanged: true)
        guard case .stopAndSummarize = lateVerdict else {
            Issue.record("expected a time-out, got \(lateVerdict)")
            return
        }
    }

    @Test func theOutOfTimeReasonNamesTheRequestsAllowance() {
        let requestBudget = ComputerUseRequestBudget(totalSteps: 15, deadline: nil)
        #expect(requestBudget.activeSecondsAllowed == 180)
        #expect(requestBudget.outOfTimeReason.contains("this request"))
        #expect(requestBudget.outOfTimeReason.contains("3 minutes"))
        // A tiny request still names its allowance (not "0 minutes").
        #expect(ComputerUseRequestBudget(totalSteps: 2, deadline: nil).outOfTimeReason.contains("24 seconds"))
    }

    @Test func theDeadlineIsCheckedOnlyAgainstTheTimeGiven() {
        let deadline = Date(timeIntervalSince1970: 5_000)
        let requestBudget = ComputerUseRequestBudget(totalSteps: 15, deadline: deadline)
        #expect(!requestBudget.isPastDeadline(now: deadline.addingTimeInterval(-1)))
        #expect(requestBudget.isPastDeadline(now: deadline))
        #expect(!ComputerUseRequestBudget(totalSteps: 15, deadline: nil).isPastDeadline(now: .distantFuture))
        // Foreground: the active allowance, every wait, and 20 s a step for the model.
        let requestStart = Date(timeIntervalSince1970: 1_000)
        let foregroundDeadline = ComputerUseRequestBudget.foregroundDeadline(startingAt: requestStart, totalSteps: 15)
        #expect(foregroundDeadline.timeIntervalSince(requestStart) == 180 + ComputerUseRunLimits.maximumTotalWaitInSeconds + 15 * 20)
    }

    // MARK: - Limits from Settings

    @Test func theLimitIsFifteenStepsUnlessAnotherChoiceIsSaved() throws {
        let userDefaultsSuiteName = "ComputerUseLoopGuardTests-\(UUID().uuidString)"
        let isolatedUserDefaults = try #require(UserDefaults(suiteName: userDefaultsSuiteName))
        defer { isolatedUserDefaults.removePersistentDomain(forName: userDefaultsSuiteName) }
        #expect(ComputerUseRunLimits.current(userDefaults: isolatedUserDefaults).maximumSteps == 15)
        isolatedUserDefaults.set(100, forKey: ComputerUseRunLimits.maximumStepsKey)
        #expect(ComputerUseRunLimits.current(userDefaults: isolatedUserDefaults).maximumSteps == 100)
        isolatedUserDefaults.set(7, forKey: ComputerUseRunLimits.maximumStepsKey)
        #expect(ComputerUseRunLimits.current(userDefaults: isolatedUserDefaults).maximumSteps == 15, "only the offered choices")
        #expect(ComputerUseRunLimits.stepChoices.first == 15)
        #expect(ComputerUseRunLimits.stepChoices == ComputerUseRunLimits.stepChoices.sorted())
    }

    @Test func timeAndModelRoundsScaleWithTheSteps() {
        #expect(ComputerUseRunLimits.standard.maximumActiveDurationInSeconds == 180, "15 steps keep the old 3 minutes")
        #expect(ComputerUseRunLimits(maximumSteps: 100).maximumActiveDurationInSeconds == 1_200)
        #expect(ComputerUseRunLimits(maximumSteps: 100).activeDurationDescription == "20 minutes")
        let limits = ComputerUseRunLimits(maximumSteps: 50)
        #expect(ComputerUseRunLimits.maximumPageReadOnlyRounds == 30)
        #expect(limits.maximumModelRounds == 50 + ComputerUseRunLimits.maximumWaitOnlyRounds + ComputerUseRunLimits.maximumPageReadOnlyRounds + 1)
        #expect(limits.maximumWholeRunDurationInSeconds == limits.maximumActiveDurationInSeconds + ComputerUseRunLimits.maximumTotalWaitInSeconds)
    }

    @Test func aLongerLimitIsntStoppedAtFifteen() {
        var loopGuard = ComputerUseLoopGuard(limits: ComputerUseRunLimits(maximumSteps: 30))
        for stepNumber in 1...20 {
            let verdict = loopGuard.recordStep(actions: [click(stepNumber * 40, 10)], anyStepFailed: false, screenChanged: true)
            guard case .keepGoing = verdict else {
                Issue.record("step \(stepNumber) of 30 stopped the run: \(verdict)")
                return
            }
        }
    }

    // MARK: - Waiting

    @Test func waitingUsesNoStepsAndNoActiveTime() {
        var loopGuard = ComputerUseLoopGuard()
        // Ten four-minute waits: far past 3 minutes of clock time…
        for waitNumber in 1...10 {
            loopGuard.requestBudget.recordWait(seconds: 240)
            let verdict = loopGuard.recordStep(actions: [], anyStepFailed: false, screenChanged: true, onlyWaited: true)
            #expect(verdict == .keepGoing(note: nil), "wait \(waitNumber)")
        }
        // …but no active time and no steps.
        #expect(loopGuard.stepsTaken == 0)
        #expect(loopGuard.requestBudget.stepsUsed == 0)
        #expect(loopGuard.requestBudget.waitedSeconds == 2_400)
        #expect(loopGuard.requestBudget.activeSecondsUsed == 0)
        #expect(!loopGuard.requestBudget.hasRunOutOfActiveTime)
    }

    @Test func waitsAndWaitOnlyRoundsArePooledAcrossSubtasks() {
        let requestBudget = ComputerUseRequestBudget(totalSteps: 30, deadline: nil)
        var firstSubtaskGuard = ComputerUseLoopGuard(limits: .forSubtask(maximumSteps: 25), requestBudget: requestBudget)
        // The first sub-task waits a minute 29 times…
        for _ in 1...(ComputerUseRunLimits.maximumWaitOnlyRounds - 1) {
            requestBudget.recordWait(seconds: 60)
            #expect(firstSubtaskGuard.recordStep(actions: [], anyStepFailed: false, screenChanged: nil, onlyWaited: true) == .keepGoing(note: nil))
        }
        _ = firstSubtaskGuard.recordStep(actions: [click(1, 1)], anyStepFailed: false, screenChanged: true)
        // …so the next sub-task starts with a minute of waiting and one wait-only round left.
        var secondSubtaskGuard = ComputerUseLoopGuard(limits: .forSubtask(maximumSteps: 5), requestBudget: requestBudget)
        #expect(requestBudget.stepsLeft == 29)
        #expect(requestBudget.refusalForWait(seconds: 60, now: Date()) == nil)
        #expect(requestBudget.refusalForWait(seconds: 61, now: Date())?.contains("1 minute of waiting left") == true)
        requestBudget.recordWait(seconds: 10)
        guard case .stopAndSummarize = secondSubtaskGuard.recordStep(actions: [], anyStepFailed: false, screenChanged: nil, onlyWaited: true) else {
            Issue.record("expected the request's 30th wait-only round to end the second sub-task")
            return
        }
        #expect(requestBudget.waitOnlyRoundsUsed == ComputerUseRunLimits.maximumWaitOnlyRounds)
    }

    @Test func tooManyWaitsInARowStillEndTheRun() {
        var loopGuard = ComputerUseLoopGuard()
        var lastVerdict = ComputerUseGuardVerdict.keepGoing(note: nil)
        for _ in 1...ComputerUseRunLimits.maximumWaitOnlyRounds {
            loopGuard.requestBudget.recordWait(seconds: 1)
            lastVerdict = loopGuard.recordStep(actions: [], anyStepFailed: false, screenChanged: nil, onlyWaited: true)
        }
        guard case .stopAndSummarize = lastVerdict else {
            Issue.record("expected polling with tiny waits to run out, got \(lastVerdict)")
            return
        }
    }

    // MARK: - Reading the page

    @Test func roundsThatOnlyReadThePageUseNoStepsAndRunOutPerRequest() {
        let requestBudget = ComputerUseRequestBudget(totalSteps: 30, deadline: nil)
        var firstSubtaskGuard = ComputerUseLoopGuard(limits: .forSubtask(maximumSteps: 25), requestBudget: requestBudget)
        for _ in 1...(ComputerUseRunLimits.maximumPageReadOnlyRounds - 1) {
            #expect(firstSubtaskGuard.recordPageReadOnlyRound() == .keepGoing(note: nil))
        }
        #expect(firstSubtaskGuard.stepsTaken == 0)
        #expect(requestBudget.stepsUsed == 0)
        #expect(requestBudget.pageReadOnlyRoundsLeft == 1)
        // The request's last one carries on, saying the page won't be read again without another step.
        var secondSubtaskGuard = ComputerUseLoopGuard(limits: .forSubtask(maximumSteps: 5), requestBudget: requestBudget)
        #expect(secondSubtaskGuard.recordPageReadOnlyRound() == .keepGoing(note: BrowserPageReadingRules.noPageReadsLeftReason))
        #expect(requestBudget.pageReadOnlyRoundsLeft == 0)
        #expect(BrowserPageReadingRules.noPageReadsLeftReason.contains("\(ComputerUseRunLimits.maximumPageReadOnlyRounds)"))
    }

    @Test func waitsAreRefusedPastFiveMinutesOrPastTheRunsHalfHour() {
        let requestBudget = ComputerUseRequestBudget(totalSteps: 15, deadline: nil)
        #expect(requestBudget.refusalForWait(seconds: 300, now: Date()) == nil)
        #expect(requestBudget.refusalForWait(seconds: 301, now: Date()) != nil)
        #expect(requestBudget.refusalForWait(seconds: 0, now: Date()) != nil)
        requestBudget.recordWait(seconds: ComputerUseRunLimits.maximumTotalWaitInSeconds - 60)
        #expect(requestBudget.refusalForWait(seconds: 60, now: Date()) == nil)
        #expect(requestBudget.refusalForWait(seconds: 61, now: Date())?.contains("this request has 1 minute of waiting left") == true)
        // Under a minute left is said in seconds, never "0 minutes".
        requestBudget.recordWait(seconds: 15)
        let nearlyUsedUpRefusal = requestBudget.refusalForWait(seconds: 50, now: Date())
        #expect(nearlyUsedUpRefusal?.contains("45 seconds of waiting left") == true)
        #expect(nearlyUsedUpRefusal?.contains("0 minutes") == false)
    }

    @Test func aWaitThatWouldEndPastTheRequestsDeadlineIsRefused() {
        let now = Date(timeIntervalSince1970: 10_000)
        let requestBudget = ComputerUseRequestBudget(totalSteps: 15, deadline: now.addingTimeInterval(90))
        #expect(requestBudget.refusalForWait(seconds: 90, now: now) == nil)
        let pastDeadlineRefusal = requestBudget.refusalForWait(seconds: 120, now: now)
        #expect(pastDeadlineRefusal == "this request's time on the screen ends in 1 minute, before that wait would. wait less, or stop and tell the user what you're waiting for.")
        // Already past it: every wait is refused, in seconds.
        #expect(requestBudget.refusalForWait(seconds: 1, now: now.addingTimeInterval(100))?.hasPrefix("this request's time on the screen ends in 0 seconds") == true)
        // Without a deadline, only the waiting budget limits it.
        #expect(ComputerUseRequestBudget(totalSteps: 15, deadline: nil).refusalForWait(seconds: 300, now: now) == nil)
    }

    @Test func stopsAfterThreeFailedStepsInARow() {
        var loopGuard = ComputerUseLoopGuard()
        #expect(loopGuard.recordStep(actions: [click(1, 1)], anyStepFailed: true, screenChanged: false) == .keepGoing(note: nil))
        _ = loopGuard.recordStep(actions: [click(50, 1)], anyStepFailed: false, screenChanged: true)
        _ = loopGuard.recordStep(actions: [click(100, 1)], anyStepFailed: true, screenChanged: false)
        _ = loopGuard.recordStep(actions: [click(150, 1)], anyStepFailed: true, screenChanged: false)
        let thirdFailureVerdict = loopGuard.recordStep(actions: [click(200, 1)], anyStepFailed: true, screenChanged: false)
        guard case .stopAndSummarize = thirdFailureVerdict else {
            Issue.record("expected a stop after three failures in a row, got \(thirdFailureVerdict)")
            return
        }
    }

    @Test func theSameActionAgainAndAgainIsNeverNudgedOrStopped() {
        // 250 steps, so the three-quarters "steps left" note (at step 187) isn't reached in 20 steps.
        var loopGuard = ComputerUseLoopGuard(limits: .forSubtask(maximumSteps: 250))
        let nextPageClick = CompanionScreenAction.click(screenshotPixel: CGPoint(x: 900, y: 640), label: nil, screenNumber: nil)
        for _ in 1...20 {
            #expect(loopGuard.recordStep(actions: [nextPageClick], anyStepFailed: false, screenChanged: true) == .keepGoing(note: nil))
        }
    }

    @Test func anUnchangedScreenIsNotNudged() {
        var loopGuard = ComputerUseLoopGuard(limits: .forSubtask(maximumSteps: 25))
        let click = CompanionScreenAction.click(screenshotPixel: CGPoint(x: 10, y: 10), label: nil, screenNumber: nil)
        for _ in 1...6 {
            #expect(loopGuard.recordStep(actions: [click], anyStepFailed: false, screenChanged: false) == .keepGoing(note: nil))
        }
    }

    @Test func subtaskLimitsTakeAnyStepCount() {
        #expect(ComputerUseRunLimits.forSubtask(maximumSteps: 7).maximumSteps == 7)
        #expect(ComputerUseRunLimits.forSubtask(maximumSteps: 25).maximumSteps == 25)
        #expect(ComputerUseRunLimits.forSubtask(maximumSteps: 0).maximumSteps == 1)
        #expect(ComputerUseRunLimits.forSubtask(maximumSteps: 9_999).maximumSteps == 250)
    }

    // MARK: - Fingerprint

    private func jpegData(drawing draw: (CGContext) -> Void) -> Data {
        let context = CGContext(data: nil, width: 1280, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1280, height: 800))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        draw(context)
        let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.8])!
    }

    @Test func aPopUpOverTheTargetCountsAsChangedButThePointerDoesnt() throws {
        let before = jpegData { _ in }
        let pointerMoved = jpegData { $0.fill(CGRect(x: 640, y: 380, width: 14, height: 22)) }
        let dialogOpened = jpegData { $0.fill(CGRect(x: 450, y: 250, width: 380, height: 280)) }
        let target = CGPoint(x: 640, y: 400)
        let pointerChange = try #require(ScreenshotRegionComparison.changedFraction(beforeJPEG: before, afterJPEG: pointerMoved, aroundScreenshotPixel: target))
        let dialogChange = try #require(ScreenshotRegionComparison.changedFraction(beforeJPEG: before, afterJPEG: dialogOpened, aroundScreenshotPixel: target))
        #expect(pointerChange < ScreenshotRegionComparison.changedFractionThatMeansStale)
        #expect(dialogChange >= ScreenshotRegionComparison.changedFractionThatMeansStale)
        // Something changing elsewhere on screen doesn't matter.
        let elsewhere = jpegData { $0.fill(CGRect(x: 0, y: 0, width: 300, height: 200)) }
        let elsewhereChange = try #require(ScreenshotRegionComparison.changedFraction(beforeJPEG: before, afterJPEG: elsewhere, aroundScreenshotPixel: target))
        #expect(elsewhereChange == 0)
    }

    @Test func theFingerprintSeesACheckboxButNotABlinkingCursor() throws {
        let blankScreen = try #require(ScreenshotFingerprint(jpegData: jpegData { _ in }))
        let sameBlankScreen = try #require(ScreenshotFingerprint(jpegData: jpegData { _ in }))
        let tickedCheckbox = try #require(ScreenshotFingerprint(jpegData: jpegData { $0.fill(CGRect(x: 600, y: 400, width: 16, height: 16)) }))
        let textCursor = try #require(ScreenshotFingerprint(jpegData: jpegData { $0.fill(CGRect(x: 600, y: 400, width: 1, height: 16)) }))
        #expect(!blankScreen.differs(from: sameBlankScreen))
        #expect(blankScreen.differs(from: tickedCheckbox))
        #expect(!blankScreen.differs(from: textCursor))
        #expect(ScreenshotFingerprint(jpegData: Data([1, 2, 3])) == nil)
    }
}
