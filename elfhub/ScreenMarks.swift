//
//  ScreenMarks.swift
//  elfhub
//
//  Marks that last (Show S1). An Elf's marks carry ids ("save-arrow"), stay
//  on screen after the reply until their page changes, Esc, or a next turn
//  that draws new marks replaces them, and a follow-up can move, erase,
//  restyle or add to them by id. Marks stay declarative: the annotate tool
//  and the annotation tags only; no model-written drawing code runs.
//
//  Colours: what an Elf draws is Annotation Orange only (the brand rule), so
//  a follow-up can't recolour a mark. It can give it emphasis instead — a
//  bolder or dashed line — and the tool answers that colours aren't
//  available.
//
//  Pure apart from ScreenMarkPageTracker, which turns app switches (no
//  permission needed) into "these marks left their page" events.
//

import AppKit
import Combine
import CoreGraphics
import Foundation

// MARK: - Emphasis

/// How a mark's line is drawn. Never a colour: marks are the Elf's pen.
enum ScreenMarkEmphasis: String, Equatable, Codable, CaseIterable {
    case normal
    /// A heavier line, to make one mark stand out.
    case bold
    /// A dashed line, e.g. "this one is optional".
    case dashed
}

// MARK: - Edits

struct ScreenMarkEmphasisChange: Equatable {
    let markIdentifier: String
    let emphasis: ScreenMarkEmphasis
}

/// What a reply asked of the marks already on screen, beside drawing new ones.
struct ScreenMarkEdits: Equatable {
    var erasedMarkIdentifiers: [String] = []
    var emphasisChanges: [ScreenMarkEmphasisChange] = []
    /// The reply's new marks join the ones on screen instead of replacing them.
    var keepsOtherMarks = false

    static let none = ScreenMarkEdits()

    var isEmpty: Bool {
        erasedMarkIdentifiers.isEmpty && emphasisChanges.isEmpty && !keepsOtherMarks
    }

    mutating func addErasure(ofMarkIdentifier requestedIdentifier: String?) {
        guard let markIdentifier = ScreenMarkIdentifiers.sanitized(requestedIdentifier),
              !erasedMarkIdentifiers.contains(markIdentifier) else { return }
        erasedMarkIdentifiers.append(markIdentifier)
    }

    mutating func addEmphasisChange(ofMarkIdentifier requestedIdentifier: String?, emphasisName: String?) {
        guard let markIdentifier = ScreenMarkIdentifiers.sanitized(requestedIdentifier),
              let emphasisName,
              let emphasis = ScreenMarkEmphasis(rawValue: emphasisName.lowercased()) else { return }
        emphasisChanges.append(ScreenMarkEmphasisChange(markIdentifier: markIdentifier, emphasis: emphasis))
    }

    /// Edits from tags and from tool calls in one reply, together.
    func merged(with otherEdits: ScreenMarkEdits) -> ScreenMarkEdits {
        var mergedEdits = self
        for erasedMarkIdentifier in otherEdits.erasedMarkIdentifiers where !mergedEdits.erasedMarkIdentifiers.contains(erasedMarkIdentifier) {
            mergedEdits.erasedMarkIdentifiers.append(erasedMarkIdentifier)
        }
        mergedEdits.emphasisChanges += otherEdits.emphasisChanges
        mergedEdits.keepsOtherMarks = keepsOtherMarks || otherEdits.keepsOtherMarks
        return mergedEdits
    }
}

// MARK: - Identifiers

enum ScreenMarkIdentifiers {
    static let maximumIdentifierLength = 32
    /// Marks the model didn't name are "mark-1", "mark-2", …
    static let automaticIdentifierPrefix = "mark-"

    /// A short lowercase slug the model can say back: letters, digits, "-"
    /// and "_"; spaces become "-". Nil when nothing usable is left.
    static func sanitized(_ requestedIdentifier: String?) -> String? {
        guard let requestedIdentifier else { return nil }
        var slugCharacters: [Character] = []
        for character in requestedIdentifier.lowercased() {
            if character.isLetter || character.isNumber || character == "_" || character == "-" {
                slugCharacters.append(character)
            } else if character.isWhitespace, slugCharacters.last != "-" {
                slugCharacters.append("-")
            }
        }
        let slug = String(slugCharacters)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        guard !slug.isEmpty else { return nil }
        return String(slug.prefix(maximumIdentifierLength))
    }

    /// Every mark gets a name: the model's (sanitized), or the lowest
    /// "mark-N" not used on screen or elsewhere in this reply, so a
    /// fresh mark is never mistaken for an edit of one already up. A name
    /// the reply gives twice goes to its first mark; the repeats become
    /// "save-2", "save-3", … (the next free), so each can be named back.
    static func assigningIdentifiers(to annotations: [ScreenAnnotation], identifiersOnScreen: Set<String>) -> [ScreenAnnotation] {
        let requestedIdentifiers = annotations.compactMap { sanitized($0.markIdentifier) }
        var identifiersInUse = identifiersOnScreen.union(requestedIdentifiers)
        var identifiersGivenInThisReply: Set<String> = []
        var nextAutomaticNumber = 1
        return annotations.map { annotation in
            var identifiedAnnotation = annotation
            if let requestedIdentifier = sanitized(annotation.markIdentifier),
               !identifiersGivenInThisReply.contains(requestedIdentifier) {
                identifiersGivenInThisReply.insert(requestedIdentifier)
                identifiedAnnotation.markIdentifier = requestedIdentifier
            } else if let repeatedIdentifier = sanitized(annotation.markIdentifier) {
                var repeatNumber = 2
                while identifiersInUse.contains(renamedRepeat(of: repeatedIdentifier, number: repeatNumber)) {
                    repeatNumber += 1
                }
                let renamedIdentifier = renamedRepeat(of: repeatedIdentifier, number: repeatNumber)
                identifiersInUse.insert(renamedIdentifier)
                identifiersGivenInThisReply.insert(renamedIdentifier)
                identifiedAnnotation.markIdentifier = renamedIdentifier
            } else {
                while identifiersInUse.contains(automaticIdentifierPrefix + String(nextAutomaticNumber)) {
                    nextAutomaticNumber += 1
                }
                let automaticIdentifier = automaticIdentifierPrefix + String(nextAutomaticNumber)
                identifiersInUse.insert(automaticIdentifier)
                identifiedAnnotation.markIdentifier = automaticIdentifier
            }
            return identifiedAnnotation
        }
    }

    /// "save" → "save-2", kept within the length limit.
    private static func renamedRepeat(of repeatedIdentifier: String, number repeatNumber: Int) -> String {
        let suffix = "-" + String(repeatNumber)
        return String(repeatedIdentifier.prefix(maximumIdentifierLength - suffix.count)) + suffix
    }
}

// MARK: - Board

/// The marks on screen, by name. One reply's marks replace the ones up,
/// unless the reply refers to them: it draws one again by its name (a move),
/// erases or restyles one, or keeps the others (adding beside them).
struct ScreenMarkBoard: Equatable {
    /// More than a handful of marks turns the screen into noise.
    static let maximumMarksOnScreen = ScreenAnnotationParser.maximumAnnotationsPerResponse

    private(set) var marks: [PlacedAnnotation] = []
    /// The marks the last `apply` took down to keep at most six on screen:
    /// the oldest ones that reply didn't draw or change.
    private(set) var markIdentifiersTakenDownToMakeRoom: [String] = []

    init(marks: [PlacedAnnotation] = []) {
        self.marks = marks
    }

    /// Which marks a reply would take down to make room, without changing
    /// the screen (for the reply's history note).
    static func markIdentifiersTakenDownToMakeRoom(
        marksOnScreen: [PlacedAnnotation],
        newMarks: [PlacedAnnotation],
        edits: ScreenMarkEdits
    ) -> [String] {
        var board = ScreenMarkBoard(marks: marksOnScreen)
        board.apply(newMarks: newMarks, edits: edits)
        return board.markIdentifiersTakenDownToMakeRoom
    }

    var markIdentifiers: [String] {
        marks.compactMap(\.markIdentifier)
    }

    /// Applies one reply's marks and edits. Returns whether anything changed.
    @discardableResult
    mutating func apply(newMarks: [PlacedAnnotation], edits: ScreenMarkEdits) -> Bool {
        let marksBefore = marks
        let identifiedNewMarks = Self.identified(newMarks, identifiersOnScreen: Set(markIdentifiers))
        let identifiersOnScreen = Set(markIdentifiers)
        // Only an edit of a mark still up refers to it: erasing or
        // restyling one already gone keeps nothing.
        let refersToMarksOnScreen = edits.keepsOtherMarks
            || edits.erasedMarkIdentifiers.contains { identifiersOnScreen.contains($0) }
            || edits.emphasisChanges.contains { identifiersOnScreen.contains($0.markIdentifier) }
            || identifiedNewMarks.contains { identifiersOnScreen.contains($0.markIdentifier ?? "") }

        if !identifiedNewMarks.isEmpty && !refersToMarksOnScreen {
            marks = identifiedNewMarks
        } else {
            for newMark in identifiedNewMarks {
                if let existingIndex = marks.firstIndex(where: { $0.markIdentifier == newMark.markIdentifier }) {
                    // Drawn again by name: moved or reshaped, in its place.
                    marks[existingIndex] = newMark
                } else {
                    marks.append(newMark)
                }
            }
            marks.removeAll { edits.erasedMarkIdentifiers.contains($0.markIdentifier ?? "") }
            for emphasisChange in edits.emphasisChanges {
                guard let markIndex = marks.firstIndex(where: { $0.markIdentifier == emphasisChange.markIdentifier }) else { continue }
                marks[markIndex].emphasis = emphasisChange.emphasis
            }
        }
        markIdentifiersTakenDownToMakeRoom = []
        // Over the limit, the oldest marks this reply didn't draw or change
        // come down first; the reply's own marks always stay.
        let markIdentifiersThisReplyTouched = Set(identifiedNewMarks.compactMap(\.markIdentifier))
            .union(edits.emphasisChanges.map(\.markIdentifier))
        while marks.count > Self.maximumMarksOnScreen {
            let indexToTakeDown = marks.firstIndex { !markIdentifiersThisReplyTouched.contains($0.markIdentifier ?? "") } ?? 0
            let takenDownMark = marks.remove(at: indexToTakeDown)
            if let takenDownIdentifier = takenDownMark.markIdentifier {
                markIdentifiersTakenDownToMakeRoom.append(takenDownIdentifier)
            }
        }
        return marks != marksBefore
    }

    @discardableResult
    mutating func removeMarks(withIdentifiers removedIdentifiers: Set<String>) -> Bool {
        let countBefore = marks.count
        marks.removeAll { removedIdentifiers.contains($0.markIdentifier ?? "") }
        return marks.count != countBefore
    }

    mutating func removeAll() {
        marks = []
    }

    /// Marks that came without a name (the tutorial, older callers) get one
    /// here, so every mark on the board can be named back.
    private static func identified(_ newMarks: [PlacedAnnotation], identifiersOnScreen: Set<String>) -> [PlacedAnnotation] {
        guard newMarks.contains(where: { $0.markIdentifier == nil }) else { return newMarks }
        var identifiersInUse = identifiersOnScreen.union(newMarks.compactMap(\.markIdentifier))
        var nextAutomaticNumber = 1
        return newMarks.map { newMark in
            guard newMark.markIdentifier == nil else { return newMark }
            var identifiedMark = newMark
            while identifiersInUse.contains(ScreenMarkIdentifiers.automaticIdentifierPrefix + String(nextAutomaticNumber)) {
                nextAutomaticNumber += 1
            }
            let automaticIdentifier = ScreenMarkIdentifiers.automaticIdentifierPrefix + String(nextAutomaticNumber)
            identifiersInUse.insert(automaticIdentifier)
            identifiedMark.markIdentifier = automaticIdentifier
            return identifiedMark
        }
    }
}

// MARK: - Words for the Elf

enum ScreenMarkSummary {

    /// "save-arrow (arrow, "Save")" — how a mark is named to the model.
    static func describe(_ placedAnnotation: PlacedAnnotation) -> String {
        let markIdentifier = placedAnnotation.markIdentifier ?? "mark"
        let kindName: String
        switch placedAnnotation.shape {
        case .highlight: kindName = "highlight"
        case .circle: kindName = "circle"
        case .arrow: kindName = "arrow"
        case .underline: kindName = "underline"
        case .note: kindName = "note"
        }
        var details = [kindName]
        if let label = placedAnnotation.label, !label.isEmpty {
            details.append("\"\(label)\"")
        } else if case let .note(_, noteText) = placedAnnotation.shape {
            details.append("\"\(noteText)\"")
        }
        if placedAnnotation.emphasis != .normal {
            details.append(placedAnnotation.emphasis.rawValue)
        }
        return markIdentifier + " (" + details.joined(separator: ", ") + ")"
    }

    /// Added to the user's message while the Elf's earlier marks are still
    /// up, so "make that arrow point at the other button" can name the mark.
    /// Nil when nothing is on screen.
    static func promptNote(marksOnScreen: [PlacedAnnotation], usesTools: Bool) -> String? {
        guard !marksOnScreen.isEmpty else { return nil }
        let markList = marksOnScreen.map(describe).joined(separator: "; ")
        let howToChange = usesTools
            ? "to move or reshape one, call annotate again with its id; to remove one, annotate with its id and erase: true; to make one stand out, give its id and an emphasis (bold or dashed). marks are always drawn in your pen's colour. new marks replace these unless you set keep_other_marks: true or change one of them."
            : "to move or reshape one, write its tag again with its id, like [ARROW#id:…]; [ERASE:id] removes one; [EMPHASIS:id:bold] or [EMPHASIS:id:dashed] makes one stand out. marks are always drawn in your pen's colour. new marks replace these unless you write [KEEP_MARKS] or change one of them."
        return "(marks you drew earlier are still on the screen: " + markList + ". " + howToChange + ")"
    }

    /// The history's note of the marks a turn left up, with their ids.
    /// Only named marks: a follow-up can refer to nothing else (the turn
    /// names every mark it places).
    /// Marks taken down to keep six on screen are named too.
    static func historyNote(placedAnnotations: [PlacedAnnotation], marksTakenDownToMakeRoom: [String] = []) -> String? {
        let namedMarks = placedAnnotations.filter { $0.markIdentifier != nil }
        guard !namedMarks.isEmpty else { return nil }
        var note = "(marks you drew: " + namedMarks.map(describe).joined(separator: "; ")
        if !marksTakenDownToMakeRoom.isEmpty {
            note += "; taken down to keep at most six on screen: " + marksTakenDownToMakeRoom.joined(separator: ", ")
        }
        return note + ")"
    }
}

// MARK: - Page watch (no permission needed)

/// Marks belong to the window they were drawn over. When another app or
/// another window of the same app comes to the front, or the user moves to
/// another Space, their page is gone. Bringing elfhub itself forward (to
/// type a follow-up) doesn't count. Marks drawn while elfhub was in front
/// belong to the next app and window brought forward.
struct ScreenMarkPageWatch: Equatable {
    let elfhubProcessIdentifier: pid_t
    private(set) var marksApplicationProcessIdentifier: pid_t?
    private(set) var marksWindowIdentifier: CGWindowID?
    private(set) var hasMarksOnScreen = false

    init(elfhubProcessIdentifier: pid_t) {
        self.elfhubProcessIdentifier = elfhubProcessIdentifier
    }

    mutating func marksPlaced(frontmostProcessIdentifier: pid_t?, frontmostWindowIdentifier: CGWindowID? = nil) {
        hasMarksOnScreen = true
        if let frontmostProcessIdentifier, frontmostProcessIdentifier != elfhubProcessIdentifier {
            if frontmostProcessIdentifier != marksApplicationProcessIdentifier {
                marksWindowIdentifier = nil
            }
            marksApplicationProcessIdentifier = frontmostProcessIdentifier
            if let frontmostWindowIdentifier {
                marksWindowIdentifier = frontmostWindowIdentifier
            }
        }
    }

    /// True when the front window is no longer the marks' window.
    mutating func frontmostWindowChanged(processIdentifier frontmostProcessIdentifier: pid_t, windowIdentifier: CGWindowID) -> Bool {
        guard hasMarksOnScreen, frontmostProcessIdentifier != elfhubProcessIdentifier else { return false }
        guard let marksApplicationProcessIdentifier else {
            marksApplicationProcessIdentifier = frontmostProcessIdentifier
            marksWindowIdentifier = windowIdentifier
            return false
        }
        guard frontmostProcessIdentifier == marksApplicationProcessIdentifier else { return true }
        guard let marksWindowIdentifier else {
            marksWindowIdentifier = windowIdentifier
            return false
        }
        return windowIdentifier != marksWindowIdentifier
    }

    /// True when marks were up: another Space is another page.
    func activeSpaceChanged() -> Bool {
        hasMarksOnScreen
    }

    /// True when the marks on screen left their page.
    mutating func applicationActivated(processIdentifier activatedProcessIdentifier: pid_t) -> Bool {
        guard hasMarksOnScreen, activatedProcessIdentifier != elfhubProcessIdentifier else { return false }
        guard let marksApplicationProcessIdentifier else {
            marksApplicationProcessIdentifier = activatedProcessIdentifier
            return false
        }
        return activatedProcessIdentifier != marksApplicationProcessIdentifier
    }

    mutating func marksCleared() {
        hasMarksOnScreen = false
        marksApplicationProcessIdentifier = nil
        marksWindowIdentifier = nil
    }
}

/// Takes the marks down when another app or window comes to the front or
/// the user moves to another Space. Listens to the bus for marks placed and
/// dismissed, to the system's app activations and Space changes, and while
/// marks are up checks which window is in front every
/// `frontmostWindowCheckIntervalSeconds` (the window list's numbers only: no
/// titles, no pixels, no permission); tells the overlay through the bus
/// (`.screenMarksLeftTheirPage`).
@MainActor
final class ScreenMarkPageTracker {
    /// How often the front window is checked while marks are up.
    static let frontmostWindowCheckIntervalSeconds: TimeInterval = 0.5

    typealias FrontmostWindow = (processIdentifier: pid_t, windowIdentifier: CGWindowID)

    private let companionEventBus: CompanionEventBus
    private let marksOnScreen: @MainActor () -> [PlacedAnnotation]
    private let frontmostProcessIdentifier: @MainActor () -> pid_t?
    private let activatedApplicationProcessIdentifiers: AnyPublisher<pid_t, Never>
    private let activeSpaceChanges: AnyPublisher<Void, Never>
    private let frontmostWindow: @MainActor () -> FrontmostWindow?
    private let sleep: (TimeInterval) async -> Void
    private var pageWatch: ScreenMarkPageWatch
    private var subscriptions: [AnyCancellable] = []
    private var frontmostWindowWatchTask: Task<Void, Never>?

    var isWatchingTheFrontmostWindow: Bool { frontmostWindowWatchTask != nil }

    init(
        companionEventBus: CompanionEventBus,
        marksOnScreen: @escaping @MainActor () -> [PlacedAnnotation],
        elfhubProcessIdentifier: pid_t = ProcessInfo.processInfo.processIdentifier,
        frontmostProcessIdentifier: @escaping @MainActor () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        /// Nil for the system's app activations (a default argument can't
        /// reach the main actor).
        activatedApplicationProcessIdentifiers: AnyPublisher<pid_t, Never>? = nil,
        /// Nil for the system's Space changes.
        activeSpaceChanges: AnyPublisher<Void, Never>? = nil,
        /// Nil for the front window from the system's window list.
        frontmostWindow: (@MainActor () -> FrontmostWindow?)? = nil,
        sleep: @escaping (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.companionEventBus = companionEventBus
        self.marksOnScreen = marksOnScreen
        self.frontmostProcessIdentifier = frontmostProcessIdentifier
        self.activatedApplicationProcessIdentifiers = activatedApplicationProcessIdentifiers ?? Self.systemActivatedApplications()
        self.activeSpaceChanges = activeSpaceChanges ?? Self.systemActiveSpaceChanges()
        self.frontmostWindow = frontmostWindow ?? { Self.systemFrontmostWindow() }
        self.sleep = sleep
        self.pageWatch = ScreenMarkPageWatch(elfhubProcessIdentifier: elfhubProcessIdentifier)
    }

    static func systemActiveSpaceChanges() -> AnyPublisher<Void, Never> {
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .map { _ in () }
            .eraseToAnyPublisher()
    }

    /// The front app's frontmost ordinary window, from the window list (its
    /// number and owner only).
    static func systemFrontmostWindow() -> FrontmostWindow? {
        guard let frontmostProcessIdentifier = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let windowInfoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for windowInfo in windowInfoList {
            guard (windowInfo[kCGWindowLayer as String] as? Int) == 0,
                  (windowInfo[kCGWindowOwnerPID as String] as? pid_t) == frontmostProcessIdentifier,
                  let windowNumber = windowInfo[kCGWindowNumber as String] as? CGWindowID else { continue }
            return (frontmostProcessIdentifier, windowNumber)
        }
        return nil
    }

    static func systemActivatedApplications() -> AnyPublisher<pid_t, Never> {
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .compactMap { notification in
                (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            }
            .eraseToAnyPublisher()
    }

    func start() {
        guard subscriptions.isEmpty else { return }
        companionEventBus.events
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in self?.handle(event) }
            .store(in: &subscriptions)
        activatedApplicationProcessIdentifiers
            .receive(on: DispatchQueue.main)
            .sink { [weak self] activatedProcessIdentifier in self?.applicationActivated(activatedProcessIdentifier) }
            .store(in: &subscriptions)
        activeSpaceChanges
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.activeSpaceChanged() }
            .store(in: &subscriptions)
    }

    func stop() {
        subscriptions.removeAll()
        stopWatchingTheFrontmostWindow()
    }

    /// One check of the front window (the watch calls it every 0.5 s).
    func checkFrontmostWindow() {
        guard let currentFrontmostWindow = frontmostWindow(),
              pageWatch.frontmostWindowChanged(
                processIdentifier: currentFrontmostWindow.processIdentifier,
                windowIdentifier: currentFrontmostWindow.windowIdentifier
              ) else { return }
        takeTheMarksDown()
    }

    private func handle(_ event: CompanionEvent) {
        switch event {
        case let .guidancePlaced(_, annotations, markEdits):
            guard !annotations.isEmpty || !markEdits.isEmpty else { return }
            let currentFrontmostWindow = frontmostWindow()
            pageWatch.marksPlaced(
                frontmostProcessIdentifier: frontmostProcessIdentifier(),
                frontmostWindowIdentifier: currentFrontmostWindow?.processIdentifier == frontmostProcessIdentifier()
                    ? currentFrontmostWindow?.windowIdentifier
                    : nil
            )
            startWatchingTheFrontmostWindow()
        case .allGuidanceDismissed:
            pageWatch.marksCleared()
            stopWatchingTheFrontmostWindow()
        default:
            break
        }
    }

    private func applicationActivated(_ activatedProcessIdentifier: pid_t) {
        guard pageWatch.applicationActivated(processIdentifier: activatedProcessIdentifier) else { return }
        takeTheMarksDown()
    }

    private func activeSpaceChanged() {
        guard pageWatch.activeSpaceChanged() else { return }
        takeTheMarksDown()
    }

    private func takeTheMarksDown() {
        let markIdentifiers = marksOnScreen().compactMap(\.markIdentifier)
        pageWatch.marksCleared()
        stopWatchingTheFrontmostWindow()
        guard !markIdentifiers.isEmpty else { return }
        companionEventBus.emit(.screenMarksLeftTheirPage(markIdentifiers: markIdentifiers))
    }

    private func startWatchingTheFrontmostWindow() {
        guard frontmostWindowWatchTask == nil else { return }
        frontmostWindowWatchTask = Task { [weak self, sleep] in
            while !Task.isCancelled {
                await sleep(Self.frontmostWindowCheckIntervalSeconds)
                guard !Task.isCancelled, let self else { return }
                // Marks taken down another way (Esc, all erased): stop.
                guard !self.marksOnScreen().isEmpty else {
                    self.pageWatch.marksCleared()
                    self.stopWatchingTheFrontmostWindow()
                    return
                }
                self.checkFrontmostWindow()
            }
        }
    }

    private func stopWatchingTheFrontmostWindow() {
        frontmostWindowWatchTask?.cancel()
        frontmostWindowWatchTask = nil
    }
}
