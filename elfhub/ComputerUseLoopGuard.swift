//
//  ComputerUseLoopGuard.swift
//  elfhub
//
//  Keeps a multi-step run on the user's screen from going on forever. Pure,
//  so every rule is unit-tested:
//   - budgets (ComputerUseRunLimits, Settings › Tools and capabilities): 15 steps by
//     default — up to 250 — with 12 seconds of active time per step (3
//     minutes at 15), pooled across every sub-task of one request
//     (ComputerUseRequestBudget). Active time is the app's own time on the
//     screen; the model's thinking and approval cards don't count, and a
//     wall-clock deadline per request is the backstop. Waiting for
//     something to load or finish is apart: a round that only waits uses
//     no step and no active time, up to 5 minutes a wait, 30 minutes and
//     30 such rounds per request;
//   - three failed steps in a row end the run.
//  Repeating an action is never a reason to stop: long work (a button
//  pressed once per page) repeats the same click legitimately.
//  A note goes back to the model with that step's result; a stop makes
//  the model sum up what it did, honestly, with no more steps.
//
//  ScreenshotFingerprint tells "the screen changed" from "nothing
//  happened", from a 16×16 grid of average brightness: a ticked checkbox
//  moves its cell, a blinking text cursor doesn't.
//

import CoreGraphics
import Foundation
import ImageIO

enum ComputerUseGuardVerdict: Equatable {
    /// Carry on; the note (when there is one) goes back to the model.
    case keepGoing(note: String?)
    /// No more steps: the model answers with what it did and didn't do.
    case stopAndSummarize(reason: String)
}

/// How long one run on the screen may go. Pure; the step count comes from
/// Settings › Tools and capabilities "Steps per task".
nonisolated struct ComputerUseRunLimits: Equatable, Sendable {
    static let maximumStepsKey = "computerUseMaximumSteps"
    static let defaultMaximumSteps = 15
    /// What Settings offers; anything else stored falls back to the default.
    static let stepChoices = [15, 30, 50, 100, 250]
    /// Active time per step (acting, settling, looking; not the model's
    /// thinking): 15 steps → 3 minutes, pooled across a request.
    static let secondsOfActiveTimePerStep: TimeInterval = 12
    /// Waiting for something to load or finish, apart from active time.
    static let maximumSingleWaitInSeconds: TimeInterval = 300
    static let maximumTotalWaitInSeconds: TimeInterval = 30 * 60
    /// Rounds that only waited; enough for long work, but tiny waits one
    /// after another (polling) still run out.
    static let maximumWaitOnlyRounds = 30
    /// Rounds that only read the page (read_page), per request: a page or
    /// two per step is plenty, and a model reading again and again (each
    /// read re-sends the whole page) still runs out.
    static let maximumPageReadOnlyRounds = 30

    let maximumSteps: Int

    init(maximumSteps: Int) {
        self.maximumSteps = Self.stepChoices.contains(maximumSteps) ? maximumSteps : Self.defaultMaximumSteps
    }

    static let standard = ComputerUseRunLimits(maximumSteps: defaultMaximumSteps)

    private init(exactMaximumSteps: Int) {
        self.maximumSteps = exactMaximumSteps
    }

    /// Limits for one sub-task of the screen agent: any step count from 1 to
    /// 250, not only the Settings choices (`init` would turn "7 steps left"
    /// into 15).
    static func forSubtask(maximumSteps: Int) -> ComputerUseRunLimits {
        ComputerUseRunLimits(exactMaximumSteps: min(max(maximumSteps, 1), 250))
    }

    static func current(userDefaults: UserDefaults = .standard) -> ComputerUseRunLimits {
        let storedMaximumSteps = userDefaults.object(forKey: maximumStepsKey) as? Int ?? defaultMaximumSteps
        return ComputerUseRunLimits(maximumSteps: storedMaximumSteps)
    }

    var maximumActiveDurationInSeconds: TimeInterval {
        Double(maximumSteps) * Self.secondsOfActiveTimePerStep
    }

    /// Active time plus waiting (a background task's run adds this to its
    /// own time).
    var maximumWholeRunDurationInSeconds: TimeInterval {
        maximumActiveDurationInSeconds + Self.maximumTotalWaitInSeconds
    }

    /// Model rounds a turn needs for the run: every step, every wait and
    /// every round of only reading the page, plus the summing-up round.
    var maximumModelRounds: Int {
        maximumSteps + Self.maximumWaitOnlyRounds + Self.maximumPageReadOnlyRounds + 1
    }

    /// "3 minutes", "50 minutes" — for the reason a run stopped.
    var activeDurationDescription: String {
        let minutes = Int((maximumActiveDurationInSeconds / 60).rounded())
        return String(localized: "\(minutes) minutes", comment: "Settings › Screen actions: the time limit per request, put into the limits sentence.")
    }
}

/// What one user request may spend on the screen, shared by every sub-task
/// it hands to the screen agent: steps, active time (the app's own time on
/// the screen — acting, settling, looking — never the model's thinking or
/// an approval card waiting for the user), waiting, and a wall-clock
/// deadline as the backstop for everything that isn't counted.
/// Deterministic: callers measure and pass in seconds, so every rule is
/// tested without a clock.
@MainActor
final class ComputerUseRequestBudget {
    /// The model's thinking isn't active time; the foreground deadline
    /// leaves it this long per step instead.
    static let modelSecondsAllowedPerStep: TimeInterval = 20

    let totalSteps: Int
    let deadline: Date?
    private(set) var stepsUsed = 0
    private(set) var activeSecondsUsed: TimeInterval = 0
    /// Time spent in waits the model asked for; not active time.
    private(set) var waitedSeconds: TimeInterval = 0
    private(set) var waitOnlyRoundsUsed = 0
    private(set) var pageReadOnlyRoundsUsed = 0
    var pageReadOnlyRoundsLeft: Int { max(0, ComputerUseRunLimits.maximumPageReadOnlyRounds - pageReadOnlyRoundsUsed) }
    /// Time approval cards waited for the user, and how many were shown.
    private(set) var approvalWaitSeconds: TimeInterval = 0
    private(set) var approvalsAsked = 0

    init(totalSteps: Int, deadline: Date?) {
        self.totalSteps = max(totalSteps, 0)
        self.deadline = deadline
    }

    /// A foreground request's deadline: its active time, every wait it may
    /// make, and time for the model to think about each step.
    nonisolated static func foregroundDeadline(startingAt requestStartedAt: Date, totalSteps: Int) -> Date {
        let stepCount = Double(max(totalSteps, 0))
        return requestStartedAt.addingTimeInterval(
            stepCount * ComputerUseRunLimits.secondsOfActiveTimePerStep
                + ComputerUseRunLimits.maximumTotalWaitInSeconds
                + stepCount * modelSecondsAllowedPerStep
        )
    }

    var activeSecondsAllowed: TimeInterval {
        Double(totalSteps) * ComputerUseRunLimits.secondsOfActiveTimePerStep
    }

    var activeSecondsLeft: TimeInterval { max(0, activeSecondsAllowed - activeSecondsUsed) }
    var waitingSecondsLeft: TimeInterval { max(0, ComputerUseRunLimits.maximumTotalWaitInSeconds - waitedSeconds) }
    var stepsLeft: Int { max(0, totalSteps - stepsUsed) }
    var hasRunOutOfActiveTime: Bool { activeSecondsUsed >= activeSecondsAllowed }

    func isPastDeadline(now: Date) -> Bool {
        guard let deadline else { return false }
        return now >= deadline
    }

    var outOfTimeReason: String {
        "it ran out of time (this request's \(Self.durationDescription(seconds: activeSecondsAllowed)) of work on the screen)"
    }

    /// "24 seconds", "1 minute", "3 minutes" — never "0 minutes". Whole
    /// minutes round down, so time said to be left is never more than there is.
    // Not localized: these go into the screen agent's prompt and the reasons it reads.
    nonisolated static func durationDescription(seconds: TimeInterval) -> String {
        let wholeSeconds = Int(max(0, seconds).rounded())
        if wholeSeconds < 60 {
            return wholeSeconds == 1 ? "1 second" : "\(wholeSeconds) seconds"
        }
        let minutes = wholeSeconds / 60
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    /// Why a wait can't be done (too long, the request's waiting is used
    /// up, or it would end past the request's deadline), told to the model;
    /// nil when it can.
    func refusalForWait(seconds: TimeInterval, now: Date) -> String? {
        guard seconds > 0, seconds <= ComputerUseRunLimits.maximumSingleWaitInSeconds else {
            return "wait between 1 second and \(Int(ComputerUseRunLimits.maximumSingleWaitInSeconds / 60)) minutes at a time."
        }
        guard seconds <= waitingSecondsLeft else {
            return "this request has \(Self.durationDescription(seconds: waitingSecondsLeft)) of waiting left. wait less, or stop and tell the user what you're waiting for."
        }
        // Waiting past the deadline would only end in the request being cut
        // off mid-wait, with nothing reported.
        if let deadline {
            let secondsUntilDeadline = deadline.timeIntervalSince(now)
            guard seconds <= secondsUntilDeadline else {
                return "this request's time on the screen ends in \(Self.durationDescription(seconds: secondsUntilDeadline)), before that wait would. wait less, or stop and tell the user what you're waiting for."
            }
        }
        return nil
    }

    func recordActiveTime(seconds: TimeInterval) {
        activeSecondsUsed += max(0, seconds)
    }

    func recordWait(seconds: TimeInterval) {
        waitedSeconds += max(0, seconds)
    }

    func recordApprovalWait(seconds: TimeInterval, askedForApproval: Bool) {
        approvalWaitSeconds += max(0, seconds)
        if askedForApproval {
            approvalsAsked += 1
        }
    }

    func recordStep() {
        stepsUsed += 1
    }

    /// Counts a round that only read the page (read_page).
    func recordPageReadOnlyRound() {
        pageReadOnlyRoundsUsed += 1
    }

    /// Counts a round that only waited; true while the request may still
    /// have another (tiny waits one after another, polling, run out).
    func recordWaitOnlyRound() -> Bool {
        waitOnlyRoundsUsed += 1
        return waitOnlyRoundsUsed < ComputerUseRunLimits.maximumWaitOnlyRounds
    }
}

/// One sub-task's guard: its own step limit and failures in a row, against
/// the request's shared budget for time and waiting.
struct ComputerUseLoopGuard {
    static let maximumConsecutiveFailures = 3

    let limits: ComputerUseRunLimits
    let requestBudget: ComputerUseRequestBudget
    private(set) var stepsTaken = 0
    private var consecutiveFailureCount = 0

    /// Without a request budget, the sub-task gets one of its own sized by `limits`.
    init(limits: ComputerUseRunLimits = .standard, requestBudget: ComputerUseRequestBudget? = nil) {
        self.limits = limits
        self.requestBudget = requestBudget ?? ComputerUseRequestBudget(totalSteps: limits.maximumSteps, deadline: nil)
    }

    /// Counts one round as a step. A run calls it the moment a round's
    /// first action is performed, so a round the user ends partway (Esc, a
    /// declined card, a step that's theirs) still counts beside the action
    /// it listed; otherwise `recordStep` does when the round finishes.
    mutating func countRoundAsStep() {
        stepsTaken += 1
        requestBudget.recordStep()
    }

    /// A round that only read the page: no step, and the failures in a row
    /// stay as they were; it counts against the request's page reads (once
    /// they're used up, read_page is refused) and only its time stops the run.
    func recordPageReadOnlyRound() -> ComputerUseGuardVerdict {
        requestBudget.recordPageReadOnlyRound()
        if requestBudget.hasRunOutOfActiveTime {
            return .stopAndSummarize(reason: requestBudget.outOfTimeReason)
        }
        // Said once, with the last one, so the next read_page isn't a surprise.
        if requestBudget.pageReadOnlyRoundsLeft == 0 {
            return .keepGoing(note: BrowserPageReadingRules.noPageReadsLeftReason)
        }
        return .keepGoing(note: nil)
    }

    /// A round whose only acting step was held for a check: no step, and
    /// the failures in a row stay as they were; only time stops the run.
    /// Holds are capped per sub-task (HighImpactStepCheck), so these can't
    /// go on without end.
    func recordHoldOnlyRound() -> ComputerUseGuardVerdict {
        if requestBudget.hasRunOutOfActiveTime {
            return .stopAndSummarize(reason: requestBudget.outOfTimeReason)
        }
        return .keepGoing(note: nil)
    }

    /// Records one step (one model round's batch) and says whether to go on.
    /// `actions` are what it did on screen (empty when it only looked);
    /// `screenChanged` is nil when that wasn't measured.
    /// `onlyWaited`: the round did nothing but wait — it uses no step.
    /// `alreadyCountedAsStep`: `countRoundAsStep` counted it already.
    mutating func recordStep(
        actions: [CompanionScreenAction],
        anyStepFailed: Bool,
        screenChanged: Bool?,
        onlyWaited: Bool = false,
        alreadyCountedAsStep: Bool = false
    ) -> ComputerUseGuardVerdict {
        if onlyWaited {
            if !requestBudget.recordWaitOnlyRound() {
                return .stopAndSummarize(reason: "it waited \(ComputerUseRunLimits.maximumWaitOnlyRounds) times")
            }
            if requestBudget.hasRunOutOfActiveTime {
                return .stopAndSummarize(reason: requestBudget.outOfTimeReason)
            }
            return .keepGoing(note: nil)
        }
        if !alreadyCountedAsStep {
            countRoundAsStep()
        }
        consecutiveFailureCount = anyStepFailed ? consecutiveFailureCount + 1 : 0

        if consecutiveFailureCount >= Self.maximumConsecutiveFailures {
            return .stopAndSummarize(reason: "the last \(Self.maximumConsecutiveFailures) steps failed")
        }
        if stepsTaken >= limits.maximumSteps {
            return .stopAndSummarize(reason: "it used all \(limits.maximumSteps) steps")
        }
        if requestBudget.hasRunOutOfActiveTime {
            return .stopAndSummarize(reason: requestBudget.outOfTimeReason)
        }
        if stepsTaken == limits.maximumSteps * 3 / 4 {
            return .keepGoing(note: "you have \(limits.maximumSteps - stepsTaken) steps left for this sub-task. finish it, or report back with what's left.")
        }
        return .keepGoing(note: nil)
    }
}

/// A screenshot reduced to a 16×16 grid of average brightness, to tell
/// whether the screen changed between two captures.
struct ScreenshotFingerprint: Equatable {
    static let gridSize = 16
    /// How far (0–255) one cell's average must move to count as a change.
    static let changedCellBrightnessThreshold = 4

    let cellBrightnessValues: [UInt8]

    init?(jpegData: Data) {
        guard let imageSource = CGImageSourceCreateWithData(jpegData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else { return nil }
        self.init(image: image)
    }

    init?(image: CGImage) {
        let gridSize = Self.gridSize
        var cellBrightnessValues = [UInt8](repeating: 0, count: gridSize * gridSize)
        let didDraw = cellBrightnessValues.withUnsafeMutableBytes { bufferPointer -> Bool in
            guard let context = CGContext(
                data: bufferPointer.baseAddress,
                width: gridSize,
                height: gridSize,
                bitsPerComponent: 8,
                bytesPerRow: gridSize,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            // Averaging, not sampling: each cell is the mean of its area.
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: gridSize, height: gridSize))
            return true
        }
        guard didDraw else { return nil }
        self.cellBrightnessValues = cellBrightnessValues
    }

    /// The share (0–1) of cells whose brightness moved past the threshold.
    func changedCellFraction(comparedTo otherFingerprint: ScreenshotFingerprint) -> Double {
        guard cellBrightnessValues.count == otherFingerprint.cellBrightnessValues.count, !cellBrightnessValues.isEmpty else { return 1 }
        let changedCellCount = zip(cellBrightnessValues, otherFingerprint.cellBrightnessValues).filter { cellBrightness, otherCellBrightness in
            abs(Int(cellBrightness) - Int(otherCellBrightness)) >= Self.changedCellBrightnessThreshold
        }.count
        return Double(changedCellCount) / Double(cellBrightnessValues.count)
    }

    func differs(from otherFingerprint: ScreenshotFingerprint) -> Bool {
        guard cellBrightnessValues.count == otherFingerprint.cellBrightnessValues.count else { return true }
        return zip(cellBrightnessValues, otherFingerprint.cellBrightnessValues).contains { cellBrightness, otherCellBrightness in
            abs(Int(cellBrightness) - Int(otherCellBrightness)) >= Self.changedCellBrightnessThreshold
        }
    }
}

/// Whether the part of the screen around a click target changed between
/// the screenshot the model decided from and now — a dialog popped up, the
/// page moved on — so the click would land on something it never saw.
/// The pointer moving or a button lighting up under it changes too little
/// to count.
enum ScreenshotRegionComparison {
    /// Half the side of the square compared, in screen points (turned into
    /// screenshot pixels by the caller, so it means the same on every model).
    static let regionRadiusInPoints: CGFloat = 120
    /// This share of the region's cells changed means it's stale.
    static let changedFractionThatMeansStale = 0.3
    /// The patch right at the target: a small pop-up there (an autocomplete
    /// list) is a tenth of the region but most of this.
    static let targetPatchShareOfRadius: CGFloat = 0.3
    static let targetPatchChangedFractionThatMeansStale = 0.5

    /// Whether the click target's surroundings, or the patch right at it,
    /// changed enough that the click would land on something unseen.
    static func isStale(beforeJPEG: Data, afterJPEG: Data, aroundScreenshotPixel screenshotPixel: CGPoint, regionRadiusInPixels: CGFloat) -> Bool {
        if let regionChange = changedFraction(beforeJPEG: beforeJPEG, afterJPEG: afterJPEG, aroundScreenshotPixel: screenshotPixel, regionRadiusInPixels: regionRadiusInPixels),
           regionChange >= changedFractionThatMeansStale {
            return true
        }
        if let patchChange = changedFraction(beforeJPEG: beforeJPEG, afterJPEG: afterJPEG, aroundScreenshotPixel: screenshotPixel, regionRadiusInPixels: regionRadiusInPixels * targetPatchShareOfRadius),
           patchChange >= targetPatchChangedFractionThatMeansStale {
            return true
        }
        return false
    }

    /// The share (0–1) of the region's 16×16 cells whose brightness moved,
    /// or nil when an image can't be read.
    static func changedFraction(beforeJPEG: Data, afterJPEG: Data, aroundScreenshotPixel screenshotPixel: CGPoint, regionRadiusInPixels: CGFloat = 120) -> Double? {
        guard let beforeImage = decodedImage(beforeJPEG), let afterImage = decodedImage(afterJPEG),
              beforeImage.width == afterImage.width, beforeImage.height == afterImage.height else { return nil }
        let imageBounds = CGRect(x: 0, y: 0, width: beforeImage.width, height: beforeImage.height)
        let region = CGRect(
            x: screenshotPixel.x - regionRadiusInPixels,
            y: screenshotPixel.y - regionRadiusInPixels,
            width: regionRadiusInPixels * 2,
            height: regionRadiusInPixels * 2
        ).intersection(imageBounds).integral
        guard !region.isEmpty,
              let beforeRegion = beforeImage.cropping(to: region),
              let afterRegion = afterImage.cropping(to: region),
              let beforeFingerprint = ScreenshotFingerprint(image: beforeRegion),
              let afterFingerprint = ScreenshotFingerprint(image: afterRegion) else { return nil }
        return beforeFingerprint.changedCellFraction(comparedTo: afterFingerprint)
    }

    private static func decodedImage(_ jpegData: Data) -> CGImage? {
        guard let imageSource = CGImageSourceCreateWithData(jpegData as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
    }
}
