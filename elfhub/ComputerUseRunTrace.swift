//
//  ComputerUseRunTrace.swift
//  elfhub
//
//  A run trace: one screen agent sub-task kept step by step, with the
//  screenshot before and after each step, so the user can replay what the
//  screen agent did and see where each click landed. Off by default
//  (Settings › Tools and capabilities › "Record screen agent runs").
//
//  Privacy: traces stay in ~/Library/Application Support/elfhub/RunTraces,
//  apart from chats and Elfs (an .elf export never holds them; deleting
//  chats leaves them), and are never sent anywhere. Only the screenshots the
//  model could be sent are stored — privacy-filtered and with personal
//  numbers masked (`imageData`, never `comparisonImageData`). Typed steps keep
//  their length. The recorder redacts typed values and personal numbers from
//  the saved step lines and reasons. Whole traces are deleted oldest first
//  once they pass 1 GB together.
//
//  Three parts: the trace (Codable, decoded field by field with defaults),
//  the store (one folder per trace: trace.json plus NNN-before.jpg and
//  NNN-after.jpg) and the recorder ComputerUseSession tells about each step.
//

import AppKit
import Foundation
import os

/// Its own logger: writes happen off the main actor.
nonisolated private let runTraceLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "elfhub", category: "run-trace")

/// The setting that turns recording on (off by default).
nonisolated enum ComputerUseRunTraceSettings {
    static let recordsRunTracesKey = "recordsComputerUseRunTraces"

    static func recordsRunTraces(userDefaults: UserDefaults = .standard) -> Bool {
        userDefaults.bool(forKey: recordsRunTracesKey)
    }

    /// What an empty list of runs says: how runs get there. While recording is on, there is nothing to turn on.
    static func noRunsRecordedText(isRecordingRuns: Bool) -> String {
        isRecordingRuns
            ? String(
                localized: "No runs recorded yet. The screen agent's next runs are kept here.",
                comment: "Settings: empty list of recorded screen agent runs while recording is on."
            )
            : String(
                localized: "No runs recorded. Turn on Record screen agent runs under Tools and capabilities › More.",
                comment: "Settings: empty list of recorded screen agent runs while recording is off."
            )
    }
}

// MARK: - The trace

/// One screen agent sub-task, step by step.
nonisolated struct ComputerUseRunTrace: Codable, Equatable, Sendable, Identifiable {
    /// The sub-task's id in the request's audit record
    /// (`SavedScreenAgentSubtask.id`), and the trace's folder name.
    let id: UUID
    /// The request's audit record (`SavedScreenAgentRun.id`).
    var runIdentifier: UUID?
    var elfName: String
    /// The screen agent's model, as Settings › Models names it.
    var modelName: String
    /// The Elf's wording of the sub-task.
    var subtaskTask: String
    var startedAt: Date
    var finishedAt: Date?
    /// How the sub-task ended; nil when the trace was never finished.
    var ending: SavedScreenAgentSubtask.Ending?
    var endingReason: String?
    /// The display the run worked on.
    var displayWidthInPoints: Int
    var displayHeightInPoints: Int
    /// Its backing scale (2 on a Retina display); nil when unknown.
    var displayScaleFactor: Double?
    /// The screenshots' size: step points are in these pixels.
    var screenshotWidthInPixels: Int
    var screenshotHeightInPixels: Int
    var steps: [ComputerUseRunTraceStep]
    /// The sub-task's tokens, cost and dropped reasoning; nil on traces
    /// written before these were kept.
    var usageTotals: ScreenAgentUsageTotals?

    init(
        id: UUID,
        runIdentifier: UUID? = nil,
        elfName: String,
        modelName: String,
        subtaskTask: String,
        startedAt: Date,
        displayWidthInPoints: Int,
        displayHeightInPoints: Int,
        displayScaleFactor: Double? = nil,
        screenshotWidthInPixels: Int,
        screenshotHeightInPixels: Int,
        steps: [ComputerUseRunTraceStep] = []
    ) {
        self.id = id
        self.runIdentifier = runIdentifier
        self.elfName = elfName
        self.modelName = modelName
        self.subtaskTask = subtaskTask
        self.startedAt = startedAt
        self.finishedAt = nil
        self.ending = nil
        self.endingReason = nil
        self.displayWidthInPoints = displayWidthInPoints
        self.displayHeightInPoints = displayHeightInPoints
        self.displayScaleFactor = displayScaleFactor
        self.screenshotWidthInPixels = screenshotWidthInPixels
        self.screenshotHeightInPixels = screenshotHeightInPixels
        self.steps = steps
    }

    private enum CodingKeys: String, CodingKey {
        case id, runIdentifier, elfName, modelName, subtaskTask, startedAt, finishedAt, ending, endingReason
        case displayWidthInPoints, displayHeightInPoints, displayScaleFactor, screenshotWidthInPixels, screenshotHeightInPixels, steps
        case usageTotals
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        runIdentifier = try? container.decodeIfPresent(UUID.self, forKey: .runIdentifier)
        elfName = (try? container.decodeIfPresent(String.self, forKey: .elfName)) ?? ""
        modelName = (try? container.decodeIfPresent(String.self, forKey: .modelName)) ?? ""
        subtaskTask = (try? container.decodeIfPresent(String.self, forKey: .subtaskTask)) ?? ""
        startedAt = (try? container.decodeIfPresent(Date.self, forKey: .startedAt)) ?? Date(timeIntervalSince1970: 0)
        finishedAt = try? container.decodeIfPresent(Date.self, forKey: .finishedAt)
        // An ending a newer build wrote still ended.
        if let endingRawValue = try? container.decodeIfPresent(String.self, forKey: .ending) {
            ending = SavedScreenAgentSubtask.Ending(rawValue: endingRawValue) ?? .interrupted
        } else {
            ending = nil
        }
        endingReason = try? container.decodeIfPresent(String.self, forKey: .endingReason)
        displayWidthInPoints = (try? container.decodeIfPresent(Int.self, forKey: .displayWidthInPoints)) ?? 0
        displayHeightInPoints = (try? container.decodeIfPresent(Int.self, forKey: .displayHeightInPoints)) ?? 0
        displayScaleFactor = try? container.decodeIfPresent(Double.self, forKey: .displayScaleFactor)
        screenshotWidthInPixels = (try? container.decodeIfPresent(Int.self, forKey: .screenshotWidthInPixels)) ?? 0
        screenshotHeightInPixels = (try? container.decodeIfPresent(Int.self, forKey: .screenshotHeightInPixels)) ?? 0
        steps = (try? container.decodeIfPresent([ComputerUseRunTraceStep].self, forKey: .steps)) ?? []
        usageTotals = try? container.decodeIfPresent(ScreenAgentUsageTotals.self, forKey: .usageTotals)
    }
}

/// One step of a trace: an action, a wait or a screenshot.
nonisolated struct ComputerUseRunTraceStep: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case click
        case doubleClick
        case tripleClick
        case rightClick
        case drag
        case scroll
        case type
        case key
        case move
        case wait
        case screenshot
        case openAppOrWebsite
        /// write_clipboard: kept only as how many characters it put there.
        case clipboard
        /// choose_menu_item.
        case menuCommand
        /// read_page: the page read, kept only as how many controls it had.
        case readPage
        /// A kind a newer build wrote.
        case other
    }

    enum Outcome: String, Codable, Sendable {
        case performed
        /// The user said no, or didn't answer the approval in time.
        case declined
        /// Not carried out by elfhub's own rule (a call it couldn't read, a
        /// target that changed since the screenshot, a wait over the limit).
        case refused
        /// The user's own step (a password, a private app, the Mac asleep or locked).
        case usersStep
        /// Tried, but it couldn't be done.
        case failed
        /// Esc, or the user took over the mouse or keyboard.
        case stoppedByUser
        /// The same, but while the step was being done: it may have happened.
        case stoppedWhileFiring
        /// A high-impact step held once for the screen agent to check its
        /// target (HighImpactStepCheck): nothing fired. Older traces never
        /// have it.
        case heldForCheck
    }

    static let maximumModelTextCharacters = 1_000
    static let declinedReason = "the user said no, or didn't answer the approval in time."

    /// 1-based, in the order the steps ran.
    var index: Int
    /// The screen agent's round it ran in (1-based).
    var round: Int
    var time: Date
    var kind: Kind
    /// Keys held around a click, drag or scroll ("cmd", "shift").
    var modifierKeys: [String]
    /// The receipt's line ("click “Export…” (button) in Numbers"); typed
    /// text only as its length.
    var recordLine: String
    var outcome: Outcome
    var outcomeReason: String?
    /// Where it landed, in screenshot pixels: where the click really went
    /// (snapped to the control), or the point the model gave.
    var targetScreenshotPixel: CGPoint?
    /// Where a drag let go, in screenshot pixels.
    var dragEndScreenshotPixel: CGPoint?
    /// How many characters a type step typed — never the text.
    var typedCharacterCount: Int?
    /// How long a wait waited.
    var secondsWaited: Double?
    /// Files in the trace's folder; a frame shared by two steps is one file.
    var beforeImageFileName: String?
    var afterImageFileName: String?
    /// What the screen agent wrote in this step's round, cut to 1,000 characters.
    var modelText: String?

    init(
        index: Int,
        round: Int,
        time: Date,
        kind: Kind,
        modifierKeys: [String] = [],
        recordLine: String,
        outcome: Outcome,
        outcomeReason: String? = nil,
        targetScreenshotPixel: CGPoint? = nil,
        dragEndScreenshotPixel: CGPoint? = nil,
        typedCharacterCount: Int? = nil,
        secondsWaited: Double? = nil,
        beforeImageFileName: String? = nil,
        afterImageFileName: String? = nil,
        modelText: String? = nil
    ) {
        self.index = index
        self.round = round
        self.time = time
        self.kind = kind
        self.modifierKeys = modifierKeys
        self.recordLine = recordLine
        self.outcome = outcome
        self.outcomeReason = outcomeReason
        self.targetScreenshotPixel = targetScreenshotPixel
        self.dragEndScreenshotPixel = dragEndScreenshotPixel
        self.typedCharacterCount = typedCharacterCount
        self.secondsWaited = secondsWaited
        self.beforeImageFileName = beforeImageFileName
        self.afterImageFileName = afterImageFileName
        self.modelText = modelText
    }

    private enum CodingKeys: String, CodingKey {
        case index, round, time, kind, modifierKeys, recordLine, outcome, outcomeReason, targetScreenshotPixel, dragEndScreenshotPixel
        case typedCharacterCount, secondsWaited, beforeImageFileName, afterImageFileName, modelText
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        index = (try? container.decodeIfPresent(Int.self, forKey: .index)) ?? 0
        round = (try? container.decodeIfPresent(Int.self, forKey: .round)) ?? 0
        time = (try? container.decodeIfPresent(Date.self, forKey: .time)) ?? Date(timeIntervalSince1970: 0)
        let kindRawValue = (try? container.decodeIfPresent(String.self, forKey: .kind)) ?? ""
        kind = Kind(rawValue: kindRawValue) ?? .other
        modifierKeys = (try? container.decodeIfPresent([String].self, forKey: .modifierKeys)) ?? []
        recordLine = (try? container.decodeIfPresent(String.self, forKey: .recordLine)) ?? ""
        // An outcome a newer build wrote didn't plainly work.
        let outcomeRawValue = (try? container.decodeIfPresent(String.self, forKey: .outcome)) ?? ""
        outcome = Outcome(rawValue: outcomeRawValue) ?? .failed
        outcomeReason = try? container.decodeIfPresent(String.self, forKey: .outcomeReason)
        targetScreenshotPixel = try? container.decodeIfPresent(CGPoint.self, forKey: .targetScreenshotPixel)
        dragEndScreenshotPixel = try? container.decodeIfPresent(CGPoint.self, forKey: .dragEndScreenshotPixel)
        typedCharacterCount = try? container.decodeIfPresent(Int.self, forKey: .typedCharacterCount)
        secondsWaited = try? container.decodeIfPresent(Double.self, forKey: .secondsWaited)
        beforeImageFileName = try? container.decodeIfPresent(String.self, forKey: .beforeImageFileName)
        afterImageFileName = try? container.decodeIfPresent(String.self, forKey: .afterImageFileName)
        modelText = try? container.decodeIfPresent(String.self, forKey: .modelText)
    }

    static func kind(of action: CompanionScreenAction) -> Kind {
        switch action {
        case .click: return .click
        case .doubleClick: return .doubleClick
        case .tripleClick: return .tripleClick
        case .rightClick: return .rightClick
        case .drag: return .drag
        case .scroll: return .scroll
        case .type: return .type
        case .key: return .key
        case .moveMouse: return .move
        case .openApplication, .openWebsite: return .openAppOrWebsite
        case .writeClipboard: return .clipboard
        case .chooseMenuItem: return .menuCommand
        case .pressElement: return .click
        case .setElementText, .fillBrowserField: return .type
        case .scrollBrowserElementIntoView: return .scroll
        case let .withModifierKeys(_, innerAction): return kind(of: innerAction)
        }
    }

    /// A call refused before it became an action, by the name the model
    /// gave it.
    static func kind(ofCallNamed callName: String) -> Kind {
        switch callName {
        case "left_click", "click": return .click
        case "double_click": return .doubleClick
        case "triple_click": return .tripleClick
        case "right_click": return .rightClick
        case "left_click_drag", "drag": return .drag
        case "scroll": return .scroll
        case "type": return .type
        case "key": return .key
        case "mouse_move", "move": return .move
        case "wait": return .wait
        case "screenshot", "take_screenshot": return .screenshot
        case "open_app_or_website": return .openAppOrWebsite
        case "read_page": return .readPage
        case "write_clipboard": return .clipboard
        case "choose_menu_item": return .menuCommand
        case "press_control": return .click
        case "set_text": return .type
        // A page element is clicked like any click.
        case "click_element", "browser_click": return .click
        case "browser_fill": return .type
        case "browser_scroll_to": return .scroll
        case "browser_outline": return .readPage
        default: return .other
        }
    }

    static func modifierKeys(of action: CompanionScreenAction) -> [String] {
        if case let .withModifierKeys(modifierNames, innerAction) = action {
            return modifierNames + modifierKeys(of: innerAction)
        }
        return []
    }

    /// The point the model gave (a drag: where it picks up), when the step
    /// has one.
    static func targetScreenshotPixel(of action: CompanionScreenAction) -> CGPoint? {
        switch action {
        case let .click(screenshotPixel, _, _), let .doubleClick(screenshotPixel, _, _),
             let .rightClick(screenshotPixel, _, _), let .tripleClick(screenshotPixel, _, _),
             let .scroll(screenshotPixel, _, _, _), let .moveMouse(screenshotPixel, _):
            return screenshotPixel
        case let .drag(startPixel, _, _):
            return startPixel
        case let .withModifierKeys(_, innerAction):
            return targetScreenshotPixel(of: innerAction)
        case .type, .key, .openApplication, .openWebsite, .writeClipboard, .chooseMenuItem, .pressElement, .setElementText,
             .fillBrowserField, .scrollBrowserElementIntoView:
            return nil
        }
    }

    static func dragEndScreenshotPixel(of action: CompanionScreenAction) -> CGPoint? {
        switch action {
        case let .drag(_, endPixel, _): return endPixel
        case let .withModifierKeys(_, innerAction): return dragEndScreenshotPixel(of: innerAction)
        default: return nil
        }
    }

    /// A type step's text, to keep it out of what's stored (never stored itself).
    @MainActor
    static func typedText(of action: CompanionScreenAction) -> String? {
        if case let .type(typedText) = action.withoutModifierKeys { return typedText }
        if case let .writeClipboard(clipboardText) = action.withoutModifierKeys { return clipboardText }
        if case let .setElementText(_, fieldText) = action.withoutModifierKeys { return fieldText }
        if case let .fillBrowserField(_, _, fieldText) = action.withoutModifierKeys { return fieldText }
        return nil
    }

    /// Typed text can be anything the user dictated, so only its length is kept.
    @MainActor
    static func typedCharacterCount(of action: CompanionScreenAction) -> Int? {
        if case let .type(typedText) = action.withoutModifierKeys { return typedText.count }
        if case let .writeClipboard(clipboardText) = action.withoutModifierKeys { return clipboardText.count }
        if case let .setElementText(_, fieldText) = action.withoutModifierKeys { return fieldText.count }
        if case let .fillBrowserField(_, _, fieldText) = action.withoutModifierKeys { return fieldText.count }
        return nil
    }

    /// The step's description when there's no receipt, typed text only as its length.
    @MainActor
    static func recordLineWithoutTypedText(of action: CompanionScreenAction) -> String {
        if case let .type(typedText) = action.withoutModifierKeys {
            return "type \(typedText.count) characters"
        }
        if case let .writeClipboard(clipboardText) = action.withoutModifierKeys {
            return clipboardRecordLine(characterCount: clipboardText.count)
        }
        if case let .setElementText(identifier, fieldText) = action.withoutModifierKeys {
            return "set the text of [\(identifier)] to \(fieldText.count) characters"
        }
        if case let .fillBrowserField(elementNumber, _, fieldText) = action.withoutModifierKeys {
            return "fill element \(elementNumber) with \(fieldText.count) characters"
        }
        return action.humanReadableDescription
    }

    /// write_clipboard as the trace and the action log keep it: its length.
    nonisolated static func clipboardRecordLine(characterCount: Int) -> String {
        "put \(characterCount) characters on the clipboard"
    }
}

// MARK: - The store

/// The traces on this Mac: one folder per trace under RunTraces. Every
/// method is plain file work, safe from any thread; the recorder calls them
/// off the main actor.
nonisolated final class ComputerUseRunTraceStore: Sendable {
    static let shared = ComputerUseRunTraceStore()

    static let traceFileName = "trace.json"
    /// Posted (on any thread) when a trace is written or traces are
    /// deleted, so Settings can re-read the space used.
    static let tracesDidChangeNotification = Notification.Name("ComputerUseRunTraceStoreTracesDidChange")
    /// Past this, whole traces are deleted, oldest first.
    static let defaultMaximumTotalSizeInBytes: Int64 = 1_000_000_000

    let rootFolderURL: URL
    let maximumTotalSizeInBytes: Int64
    /// Traces a recorder is writing now: their frames are on disk before
    /// trace.json, so they aren't taken for leftovers.
    private let traceIdentifiersBeingRecorded = OSAllocatedUnfairLock<Set<UUID>>(initialState: [])

    init(
        rootFolderURL: URL = ComputerUseRunTraceStore.defaultRootFolderURL,
        maximumTotalSizeInBytes: Int64 = ComputerUseRunTraceStore.defaultMaximumTotalSizeInBytes
    ) {
        self.rootFolderURL = rootFolderURL
        self.maximumTotalSizeInBytes = maximumTotalSizeInBytes
    }

    static var defaultRootFolderURL: URL {
        // The unit-test host never writes to the user's real traces.
        if CompanionManager.isRunningUnitTests {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("elfhub-tests-run-traces-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        let applicationSupportDirectoryURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return applicationSupportDirectoryURL
            .appendingPathComponent("elfhub", isDirectory: true)
            .appendingPathComponent("RunTraces", isDirectory: true)
    }

    func folderURL(forTraceWithIdentifier traceIdentifier: UUID) -> URL {
        rootFolderURL.appendingPathComponent(traceIdentifier.uuidString, isDirectory: true)
    }

    // MARK: Writing

    func beginRecording(traceWithIdentifier traceIdentifier: UUID) {
        traceIdentifiersBeingRecorded.withLock { traceIdentifiers in _ = traceIdentifiers.insert(traceIdentifier) }
    }

    /// After trace.json is written, or couldn't be (its frames are then
    /// leftovers, removed with the next listing).
    func endRecording(traceWithIdentifier traceIdentifier: UUID) {
        traceIdentifiersBeingRecorded.withLock { traceIdentifiers in _ = traceIdentifiers.remove(traceIdentifier) }
    }

    func writeFrame(_ imageData: Data, named fileName: String, inTraceWithIdentifier traceIdentifier: UUID) throws {
        let traceFolderURL = folderURL(forTraceWithIdentifier: traceIdentifier)
        try FileManager.default.createDirectory(at: traceFolderURL, withIntermediateDirectories: true)
        try imageData.write(to: traceFolderURL.appendingPathComponent(fileName), options: .atomic)
    }

    func writeTrace(_ trace: ComputerUseRunTrace) throws {
        let traceFolderURL = folderURL(forTraceWithIdentifier: trace.id)
        try FileManager.default.createDirectory(at: traceFolderURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(trace).write(to: traceFolderURL.appendingPathComponent(Self.traceFileName), options: .atomic)
    }

    // MARK: Reading

    /// Every trace that loads, newest first.
    func listTraces() -> [ComputerUseRunTrace] {
        removeLeftoverTraceFolders()
        return traceFolderURLs()
            .compactMap { traceFolderURL in UUID(uuidString: traceFolderURL.lastPathComponent).flatMap(loadTrace(withIdentifier:)) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    func loadTrace(withIdentifier traceIdentifier: UUID) -> ComputerUseRunTrace? {
        let traceFileURL = folderURL(forTraceWithIdentifier: traceIdentifier).appendingPathComponent(Self.traceFileName)
        guard let traceData = try? Data(contentsOf: traceFileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ComputerUseRunTrace.self, from: traceData)
    }

    func containsTrace(withIdentifier traceIdentifier: UUID) -> Bool {
        FileManager.default.fileExists(
            atPath: folderURL(forTraceWithIdentifier: traceIdentifier).appendingPathComponent(Self.traceFileName).path
        )
    }

    /// A step's image file, or nil when it has none or the file is gone.
    func imageURL(forFileName imageFileName: String?, inTraceWithIdentifier traceIdentifier: UUID) -> URL? {
        // Only a plain name in the trace's own folder.
        guard let imageFileName, !imageFileName.isEmpty, !imageFileName.contains("/"), imageFileName != ".." else { return nil }
        let imageFileURL = folderURL(forTraceWithIdentifier: traceIdentifier).appendingPathComponent(imageFileName)
        return FileManager.default.fileExists(atPath: imageFileURL.path) ? imageFileURL : nil
    }

    func beforeImageURL(of step: ComputerUseRunTraceStep, inTraceWithIdentifier traceIdentifier: UUID) -> URL? {
        imageURL(forFileName: step.beforeImageFileName, inTraceWithIdentifier: traceIdentifier)
    }

    func afterImageURL(of step: ComputerUseRunTraceStep, inTraceWithIdentifier traceIdentifier: UUID) -> URL? {
        imageURL(forFileName: step.afterImageFileName, inTraceWithIdentifier: traceIdentifier)
    }

    func totalSizeInBytes() -> Int64 {
        removeLeftoverTraceFolders()
        return traceFolderURLs().reduce(0) { totalSizeInBytes, traceFolderURL in totalSizeInBytes + Self.sizeInBytes(ofFolder: traceFolderURL) }
    }

    /// One trace's space on disk (trace.json and its screenshots), for the
    /// list of replays in Settings.
    func sizeInBytes(ofTraceWithIdentifier traceIdentifier: UUID) -> Int64 {
        Self.sizeInBytes(ofFolder: folderURL(forTraceWithIdentifier: traceIdentifier))
    }

    // MARK: Deleting

    func deleteTrace(withIdentifier traceIdentifier: UUID) {
        try? FileManager.default.removeItem(at: folderURL(forTraceWithIdentifier: traceIdentifier))
        notifyTracesChanged()
    }

    func deleteAllTraces() {
        for traceFolderURL in traceFolderURLs() {
            try? FileManager.default.removeItem(at: traceFolderURL)
        }
        notifyTracesChanged()
    }

    func notifyTracesChanged() {
        NotificationCenter.default.post(name: Self.tracesDidChangeNotification, object: self)
    }

    /// Deletes whole traces, oldest first, until the total is under the cap.
    /// The trace just finished is never the one deleted.
    func deleteOldestTracesWhileOverSizeCap(keepingTraceWithIdentifier keptTraceIdentifier: UUID? = nil) {
        removeLeftoverTraceFolders()
        let traceFolderURLsOldestFirst = traceFolderURLs().sorted { firstFolderURL, secondFolderURL in
            Self.creationDate(of: firstFolderURL) < Self.creationDate(of: secondFolderURL)
        }
        var folderSizes = traceFolderURLsOldestFirst.map { traceFolderURL in (traceFolderURL, Self.sizeInBytes(ofFolder: traceFolderURL)) }
        var totalSizeInBytes = folderSizes.reduce(0) { $0 + $1.1 }
        while totalSizeInBytes >= maximumTotalSizeInBytes,
              let oldestIndex = folderSizes.firstIndex(where: { $0.0.lastPathComponent != keptTraceIdentifier?.uuidString }) {
            let (oldestFolderURL, oldestFolderSizeInBytes) = folderSizes.remove(at: oldestIndex)
            try? FileManager.default.removeItem(at: oldestFolderURL)
            totalSizeInBytes -= oldestFolderSizeInBytes
        }
    }

    @MainActor
    func revealInFinder() {
        try? FileManager.default.createDirectory(at: rootFolderURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(rootFolderURL)
    }

    // MARK: Helpers

    /// Frames with no trace.json (elfhub quit mid-run, or trace.json
    /// couldn't be written) can't be replayed and would only take space:
    /// they're removed, except the trace a recorder is writing now.
    private func removeLeftoverTraceFolders() {
        let traceIdentifiersBeingRecorded = traceIdentifiersBeingRecorded.withLock { $0 }
        for traceFolderURL in traceFolderURLs() {
            guard let traceIdentifier = UUID(uuidString: traceFolderURL.lastPathComponent),
                  !traceIdentifiersBeingRecorded.contains(traceIdentifier),
                  !FileManager.default.fileExists(atPath: traceFolderURL.appendingPathComponent(Self.traceFileName).path) else { continue }
            try? FileManager.default.removeItem(at: traceFolderURL)
        }
    }

    /// Only folders named like a trace: nothing else in the folder is touched.
    private func traceFolderURLs() -> [URL] {
        let folderContents = (try? FileManager.default.contentsOfDirectory(
            at: rootFolderURL,
            includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey]
        )) ?? []
        return folderContents.filter { folderURL in
            UUID(uuidString: folderURL.lastPathComponent) != nil
                && (try? folderURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }

    private static func creationDate(of folderURL: URL) -> Date {
        (try? folderURL.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
    }

    private static func sizeInBytes(ofFolder folderURL: URL) -> Int64 {
        guard let fileEnumerator = FileManager.default.enumerator(at: folderURL, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var totalSizeInBytes: Int64 = 0
        for case let fileURL as URL in fileEnumerator {
            totalSizeInBytes += Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return totalSizeInBytes
    }
}

// MARK: - The recorder

/// What a sub-task's trace is filed under, from the request's audit record.
struct ComputerUseRunTraceIdentity {
    /// The sub-task's `SavedScreenAgentSubtask.id`.
    var traceIdentifier: UUID
    var runIdentifier: UUID?
    var modelName: String
}

/// Builds one sub-task's trace as ComputerUseSession runs it. Made only
/// while recording is on: with it off there's no recorder, so no extra
/// capture is taken and nothing is written.
///
/// Frames: a step's before is the screenshot the model saw (or, for a later
/// step in the same round, the capture taken after the step before it); its
/// after is the round's settled capture, or that in-between capture, or —
/// when no look follows (the run ended, the report round) — a plain one.
/// Each frame is written once, off the main actor, as it arrives.
@MainActor
final class ComputerUseRunTraceRecorder {
    private(set) var trace: ComputerUseRunTrace
    private let store: ComputerUseRunTraceStore

    private var roundNumber = 0
    private var stepIndicesInRoundInProgress: [Int] = []
    /// The step (an index into `trace.steps`) whose after frame comes with
    /// the next capture.
    private var stepIndexAwaitingAfterFrame: Int?
    /// A capture taken in this round after an earlier step, which is the
    /// next step's before (the model's own screenshot stays as it was).
    private var frameTakenSinceModelScreenshot: Data?
    /// The newest frame written, so a frame shared by two steps is one file.
    private var lastWrittenFrame: (imageData: Data, fileName: String)?
    private var modelTextOfRoundBeingStreamed = ""
    /// The whole reply's words (cut only once typed text is taken out).
    private var textOfLastEndedModelRound: String?
    /// What this round's type steps typed — kept only in memory, so the
    /// round's words can be stored without it; never written.
    private var typedTextsInRoundInProgress: [String] = []
    /// What every type step of the whole run typed — kept only in memory and
    /// never written — because the model can mention it in a round before
    /// or after the one that typed it, or the sub-task can carry it.
    private var typedTextsInWholeRun: [String] = []
    /// Each step's round words before they were cut to 1,000 characters
    /// (only in memory), so `finish` takes typed text out before cutting and
    /// no half of a typed string is left at the cut.
    private var uncutModelTextByStepIndex: [Int: String] = [:]
    private var pendingWrites: Task<Void, Never>?
    private var hasFinished = false

    init(
        identity: ComputerUseRunTraceIdentity,
        elfName: String,
        subtaskTask: String,
        firstCapture: CompanionScreenCapture,
        store: ComputerUseRunTraceStore,
        startedAt: Date = Date()
    ) {
        self.store = store
        let displayScaleFactor = NSScreen.screens.first { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == firstCapture.displayID
        }.map { Double($0.backingScaleFactor) }
        self.trace = ComputerUseRunTrace(
            id: identity.traceIdentifier,
            runIdentifier: identity.runIdentifier,
            elfName: elfName,
            modelName: identity.modelName,
            subtaskTask: subtaskTask,
            startedAt: startedAt,
            displayWidthInPoints: firstCapture.displayWidthInPoints,
            displayHeightInPoints: firstCapture.displayHeightInPoints,
            displayScaleFactor: displayScaleFactor,
            screenshotWidthInPixels: firstCapture.screenshotWidthInPixels,
            screenshotHeightInPixels: firstCapture.screenshotHeightInPixels
        )
        // Before any frame is written, so they're never taken for leftovers.
        store.beginRecording(traceWithIdentifier: identity.traceIdentifier)
    }

    // MARK: The model's words

    func modelReplyTextArrived(_ textDelta: String) {
        // A new reply has begun: the last one's words belong to its own round.
        if modelTextOfRoundBeingStreamed.isEmpty {
            textOfLastEndedModelRound = nil
        }
        modelTextOfRoundBeingStreamed += textDelta
    }

    /// The round's reply broke off and is asked for again: the words that
    /// arrived belong to no reply, so they're set aside.
    func modelRoundWasAskedAgain() {
        modelTextOfRoundBeingStreamed = ""
    }

    /// The sub-task's usage so far, written with the trace when it finishes.
    func recordUsageTotals(_ usageTotals: ScreenAgentUsageTotals) {
        trace.usageTotals = usageTotals
    }

    /// The model's reply is in; its screen calls (if any) finish after this.
    func modelRoundEnded() {
        let trimmedText = modelTextOfRoundBeingStreamed.trimmingCharacters(in: .whitespacesAndNewlines)
        textOfLastEndedModelRound = trimmedText.isEmpty ? nil : trimmedText
        modelTextOfRoundBeingStreamed = ""
    }

    // MARK: Rounds and steps

    func beginRound() {
        roundNumber += 1
        stepIndicesInRoundInProgress = []
        typedTextsInRoundInProgress = []
        frameTakenSinceModelScreenshot = nil
    }

    /// Whether an earlier step in this round still needs its after frame —
    /// the session then takes one capture before the next step runs.
    var hasStepAwaitingAfterFrame: Bool { stepIndexAwaitingAfterFrame != nil }

    /// The capture taken after an earlier step in this round: that step's
    /// after, and the next step's before.
    func recordFrameAfterEarlierStep(_ capture: CompanionScreenCapture) {
        frameTakenSinceModelScreenshot = capture.imageData
        attachAfterFrame(capture.imageData)
    }

    /// A capture taken in this round for the next step to act on (the
    /// screen after click_element scrolled to its element): that step's
    /// before, without being any earlier step's after.
    func recordFrameTakenBeforeNextStep(_ capture: CompanionScreenCapture) {
        frameTakenSinceModelScreenshot = capture.imageData
    }

    /// Nothing more will come for the step waiting for its after frame.
    func giveUpOnAfterFrame() {
        stepIndexAwaitingAfterFrame = nil
    }

    /// One step. `screenshotTheModelSaw` is the session's latest capture;
    /// the before is that, or the capture taken since in this round.
    /// `hasBeforeFrame` false for a step that never reached the screen.
    /// `typedText` is a type step's text: it's never stored — only used to
    /// keep it out of the step's line and reason and the round's words.
    func recordStep(
        kind: ComputerUseRunTraceStep.Kind,
        modifierKeys: [String] = [],
        recordLine: String,
        outcome: ComputerUseRunTraceStep.Outcome,
        outcomeReason: String? = nil,
        targetScreenshotPixel: CGPoint? = nil,
        dragEndScreenshotPixel: CGPoint? = nil,
        typedCharacterCount: Int? = nil,
        secondsWaited: Double? = nil,
        screenshotTheModelSaw: CompanionScreenCapture,
        hasBeforeFrame: Bool,
        awaitsAfterFrame: Bool,
        typedText: String? = nil,
        time: Date = Date()
    ) {
        var storedRecordLine = recordLine
        var storedOutcomeReason = outcomeReason
        if let typedText, !typedText.isEmpty {
            // Whatever built these words, typed text never reaches the trace.
            // Only its quoted form counts ("type \"…\"", as the step's
            // description quotes it): a short typed string like "a" is inside
            // most reasons, and "the screen locked." must stay as it is.
            let lengthOnlyRecordLine = "type \(typedText.count) characters"
            if Self.containsQuoted(typedText, in: storedRecordLine) {
                storedRecordLine = lengthOnlyRecordLine
            }
            if let outcomeReason, Self.containsQuoted(typedText, in: outcomeReason) {
                storedOutcomeReason = outcome == .failed
                    ? lengthOnlyRecordLine + " didn't go through."
                    : lengthOnlyRecordLine + " wasn't carried out."
            }
            if typedText.count >= Self.minimumTypedTextCharactersKeptOutOfModelText {
                typedTextsInRoundInProgress.append(typedText)
            }
            typedTextsInWholeRun.append(typedText)
        }
        let stepIndex = trace.steps.count + 1
        var step = ComputerUseRunTraceStep(
            index: stepIndex,
            round: roundNumber,
            time: time,
            kind: kind,
            modifierKeys: modifierKeys,
            recordLine: storedRecordLine,
            outcome: outcome,
            outcomeReason: storedOutcomeReason,
            targetScreenshotPixel: targetScreenshotPixel,
            dragEndScreenshotPixel: dragEndScreenshotPixel,
            typedCharacterCount: typedCharacterCount,
            secondsWaited: secondsWaited
        )
        if hasBeforeFrame {
            step.beforeImageFileName = fileName(
                forFrame: frameTakenSinceModelScreenshot ?? screenshotTheModelSaw.imageData,
                preferredFileName: Self.frameFileName(stepIndex: stepIndex, side: "before")
            )
        }
        trace.steps.append(step)
        stepIndicesInRoundInProgress.append(trace.steps.count - 1)
        // A step that never reached the screen leaves an earlier step's
        // after to the next capture.
        if awaitsAfterFrame {
            stepIndexAwaitingAfterFrame = trace.steps.count - 1
        }
    }

    /// A screenshot call: no before; the new capture is its after, and the
    /// after of the step waiting for one.
    func recordScreenshot(newCapture: CompanionScreenCapture) {
        attachAfterFrame(newCapture.imageData)
        let stepIndex = trace.steps.count + 1
        var step = ComputerUseRunTraceStep(index: stepIndex, round: roundNumber, time: Date(), kind: .screenshot, recordLine: "take a screenshot", outcome: .performed)
        step.afterImageFileName = fileName(forFrame: newCapture.imageData, preferredFileName: Self.frameFileName(stepIndex: stepIndex, side: "after"))
        trace.steps.append(step)
        stepIndicesInRoundInProgress.append(trace.steps.count - 1)
        // The model saw this one: the next step's before is it.
        frameTakenSinceModelScreenshot = nil
    }

    /// The round is over: `settledCapture` is its fresh look (nil when it
    /// took none). Returns whether a step still waits for an after frame,
    /// for the session to take a plain capture.
    func finishRound(settledCapture: CompanionScreenCapture?) -> Bool {
        if let settledCapture {
            attachAfterFrame(settledCapture.imageData)
        }
        attachModelTextToRoundInProgress()
        stepIndicesInRoundInProgress = []
        typedTextsInRoundInProgress = []
        return stepIndexAwaitingAfterFrame != nil
    }

    /// The plain capture taken when the round took no look.
    func recordFinalAfterFrame(_ capture: CompanionScreenCapture) {
        attachAfterFrame(capture.imageData)
    }

    // MARK: Finishing

    /// Writes trace.json once every frame is on disk, then keeps the
    /// traces under the cap. Returns whether the trace was written; a
    /// failure is logged and never stops the run.
    @discardableResult
    func finish(ending: SavedScreenAgentSubtask.Ending, endingReason: String?, finishedAt: Date = Date()) async -> Bool {
        guard !hasFinished else { return false }
        hasFinished = true
        // A round stopped before it finished (Esc): its words so far,
        // even when the reply was still arriving.
        if !stepIndicesInRoundInProgress.isEmpty {
            if textOfLastEndedModelRound == nil {
                modelRoundEnded()
            }
            attachModelTextToRoundInProgress()
        }
        stepIndexAwaitingAfterFrame = nil
        takeTypedTextAndPersonalNumbersOutOfStoredWords()
        trace.ending = ending
        trace.endingReason = endingReason.map { reason in
            String(Self.storedStepWords(reason, typedTexts: typedTextsInWholeRun).prefix(ScreenAgentReport.maximumEndingReasonCharacters))
        }
        trace.finishedAt = finishedAt
        let finishedTrace = trace
        let store = store
        let framesWritten = pendingWrites
        return await Task.detached(priority: .utility) {
            await framesWritten?.value
            defer { store.endRecording(traceWithIdentifier: finishedTrace.id) }
            do {
                try store.writeTrace(finishedTrace)
            } catch {
                runTraceLogger.error("Run trace: couldn't write the trace: \(error.localizedDescription, privacy: .public)")
                return false
            }
            store.deleteOldestTracesWhileOverSizeCap(keepingTraceWithIdentifier: finishedTrace.id)
            store.notifyTracesChanged()
            return true
        }.value
    }

    // MARK: Helpers

    private static func frameFileName(stepIndex: Int, side: String) -> String {
        String(format: "%03d-%@.jpg", stepIndex, side)
    }

    private func attachAfterFrame(_ imageData: Data) {
        guard let stepIndexAwaitingAfterFrame else { return }
        self.stepIndexAwaitingAfterFrame = nil
        let stepNumber = trace.steps[stepIndexAwaitingAfterFrame].index
        trace.steps[stepIndexAwaitingAfterFrame].afterImageFileName = fileName(
            forFrame: imageData,
            preferredFileName: Self.frameFileName(stepIndex: stepNumber, side: "after")
        )
    }

    /// Typed strings this short are left in the round's words: replacing
    /// every "the" or "ok" would garble them, and they say little.
    nonisolated static let minimumTypedTextCharactersKeptOutOfModelText = 4
    nonisolated static let typedTextPlaceholder = "[typed text]"
    nonisolated static let personalNumberPlaceholder = "[hidden number]"

    private func textWithTypedTextAndPersonalNumbersReplaced(_ text: String) -> String {
        let longerTypedTexts = typedTextsInWholeRun.filter { $0.count >= Self.minimumTypedTextCharactersKeptOutOfModelText }
        return Self.storedStepWords(text, typedTexts: longerTypedTexts)
    }

    /// Run once the whole run's typed text is known: a round's words can
    /// mention what another round typed ("i'll type …" before, "typed …"
    /// after), and the Elf's wording of the sub-task can carry it too.
    private func takeTypedTextAndPersonalNumbersOutOfStoredWords() {
        for (stepIndex, uncutModelText) in uncutModelTextByStepIndex where trace.steps.indices.contains(stepIndex) {
            trace.steps[stepIndex].modelText = String(
                textWithTypedTextAndPersonalNumbersReplaced(uncutModelText).prefix(ComputerUseRunTraceStep.maximumModelTextCharacters)
            )
        }
        // A later step's line can quote what an earlier one typed (a field
        // labelled with its new value).
        for stepIndex in trace.steps.indices {
            trace.steps[stepIndex].recordLine = Self.storedStepWords(trace.steps[stepIndex].recordLine, typedTexts: typedTextsInWholeRun)
            trace.steps[stepIndex].outcomeReason = trace.steps[stepIndex].outcomeReason.map { reason in
                Self.storedStepWords(reason, typedTexts: typedTextsInWholeRun)
            }
        }
        trace.subtaskTask = textWithTypedTextAndPersonalNumbersReplaced(trace.subtaskTask)
    }

    /// The quotes the app's own lines and reasons put around content: the
    /// step's description ("type \"…\"") and a control's name (“…”).
    private nonisolated static let quotePairs: [(opening: String, closing: String)] = [("\"", "\""), ("“", "”")]

    static func containsQuoted(_ typedText: String, in text: String) -> Bool {
        quotePairs.contains { quotePair in text.contains(quotePair.opening + typedText + quotePair.closing) }
    }

    /// Find both kinds of text before changing anything so a typed fragment
    /// inside a personal number cannot prevent the whole number being masked.
    nonisolated static func storedStepWords(_ text: String, typedTexts: [String]) -> String {
        var typedRanges: [Range<String.Index>] = []
        for typedText in Set(typedTexts) where !typedText.isEmpty {
            if typedText.count >= minimumTypedTextCharactersKeptOutOfModelText {
                typedRanges += ranges(of: typedText, in: text)
                continue
            }
            for (opening, closing) in quotePairs {
                typedRanges += ranges(of: opening + typedText + closing, in: text).map { quotedRange in
                    let unquotedStart = text.index(quotedRange.lowerBound, offsetBy: opening.count)
                    let unquotedEnd = text.index(quotedRange.upperBound, offsetBy: -closing.count)
                    return unquotedStart..<unquotedEnd
                }
            }
            if (2...3).contains(typedText.count), typedText.allSatisfy(isDecimalDigit) {
                typedRanges += ranges(of: typedText, in: text).filter { typedRange in
                    let hasDigitBefore = typedRange.lowerBound > text.startIndex
                        && isDecimalDigit(text[text.index(before: typedRange.lowerBound)])
                    let hasDigitAfter = typedRange.upperBound < text.endIndex && isDecimalDigit(text[typedRange.upperBound])
                    return !hasDigitBefore && !hasDigitAfter
                }
            }
        }
        let additionalPersonalRanges = SensitiveIdentifierDetector.sensitiveRanges(in: text).filter { personalRange in
            !typedRanges.contains { typedRange in
                typedRange.lowerBound <= personalRange.lowerBound && personalRange.upperBound <= typedRange.upperBound
            }
        }
        let rangesToHide = (typedRanges.map { (range: $0, isPersonal: false) }
            + additionalPersonalRanges.map { (range: $0, isPersonal: true) })
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
        var mergedRanges: [(range: Range<String.Index>, isPersonal: Bool)] = []
        for match in rangesToHide {
            if let previous = mergedRanges.last, match.range.lowerBound < previous.range.upperBound {
                let combinedRange = previous.range.lowerBound..<max(previous.range.upperBound, match.range.upperBound)
                mergedRanges[mergedRanges.count - 1] = (combinedRange, previous.isPersonal || match.isPersonal)
            } else {
                mergedRanges.append(match)
            }
        }
        var redactedText = text
        for match in mergedRanges.reversed() {
            redactedText.replaceSubrange(match.range, with: match.isPersonal ? personalNumberPlaceholder : typedTextPlaceholder)
        }
        return redactedText
    }

    nonisolated private static func ranges(of textToFind: String, in text: String) -> [Range<String.Index>] {
        var matches: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while let match = text.range(of: textToFind, options: .caseInsensitive, range: searchStart..<text.endIndex),
              !match.isEmpty {
            matches.append(match)
            searchStart = match.upperBound
        }
        return matches
    }

    nonisolated private static func isDecimalDigit(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains)
    }

    /// The round's words, with what its type steps typed replaced (so "i'll
    /// type …" doesn't keep it), then cut to 1,000 characters.
    private func attachModelTextToRoundInProgress() {
        guard let textOfLastEndedModelRound else { return }
        var storedModelText = textOfLastEndedModelRound
        // Longest first, so a typed string inside another is replaced whole.
        for typedText in typedTextsInRoundInProgress.sorted(by: { $0.count > $1.count }) {
            storedModelText = storedModelText.replacingOccurrences(of: typedText, with: Self.typedTextPlaceholder)
        }
        storedModelText = String(storedModelText.prefix(ComputerUseRunTraceStep.maximumModelTextCharacters))
        for stepIndex in stepIndicesInRoundInProgress where trace.steps[stepIndex].modelText == nil {
            trace.steps[stepIndex].modelText = storedModelText
            uncutModelTextByStepIndex[stepIndex] = textOfLastEndedModelRound
        }
        self.textOfLastEndedModelRound = nil
    }

    /// The file a frame is kept in: the newest one written when it's the
    /// same frame, otherwise a new file written off the main actor, after
    /// the writes before it.
    private func fileName(forFrame imageData: Data, preferredFileName: String) -> String {
        if let lastWrittenFrame, lastWrittenFrame.imageData == imageData {
            return lastWrittenFrame.fileName
        }
        lastWrittenFrame = (imageData, preferredFileName)
        let store = store
        let traceIdentifier = trace.id
        let writesBefore = pendingWrites
        pendingWrites = Task.detached(priority: .utility) {
            await writesBefore?.value
            do {
                try store.writeFrame(imageData, named: preferredFileName, inTraceWithIdentifier: traceIdentifier)
            } catch {
                runTraceLogger.error("Run trace: couldn't write a frame: \(error.localizedDescription, privacy: .public)")
            }
        }
        return preferredFileName
    }
}
