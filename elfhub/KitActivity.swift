//
//  KitActivity.swift
//  elfhub
//
//  What an Elf did with its kits during a reply, shown under the reply like
//  the screen agent's card: each command it ran (with the steps it
//  reported, its result and how it ended), each command it saved, and each
//  page it inspected to write one. Reported as it happens through the
//  turn's progress (ScreenAgentProgress.kitActivityChanged), saved with the
//  reply, never sent to a model and never exported. A run still marked
//  running when its reply ends ended without saying how (Esc, an error).
//

import SwiftUI

nonisolated struct SavedKitActivity: Codable, Equatable, Sendable, Identifiable {
    enum Purpose: String, Codable, Sendable {
        /// A command run through the `kit` tool.
        case run
        /// A command saved (save_command, save_as, a repair or a note).
        case save
        /// A page's structure read with inspect_page.
        case inspect
    }

    enum Status: String, Codable, Sendable {
        case running
        case done
        case failed
        case stopped
        /// Its reply ended while it ran, without saying how.
        case interrupted
    }

    /// The most progress lines kept; the latest are kept.
    static let maximumProgressLines = 12
    static let maximumResultPreviewCharacters = 600

    let id: UUID
    var purpose: Purpose
    /// A title elfhub words itself, saved as which one and its values and put
    /// into words in the app's language when shown (`shownTitle`).
    enum WordedTitle: Codable, Equatable, Sendable {
        /// “pending-invitations” in LinkedIn: a command being saved.
        case commandInKit(commandName: String, kitName: String)
        /// An inspection of the browser's front page.
        case pageInFront

        var shownText: String {
            switch self {
            case let .commandInKit(commandName, kitName):
                return String(
                    localized: "“\(commandName)” in \(kitName)",
                    comment: "Kit activity card title: a command being saved, then its kit's name."
                )
            case .pageInFront:
                return String(
                    localized: "the page in front",
                    comment: "Kit activity card: title of an inspection of the browser's front page."
                )
            }
        }
    }

    /// "linkedin/pending-invitations", or the page's host for an inspection. Saved
    /// as is; a title elfhub words itself is saved in English, beside `wordedTitle`.
    var title: String
    /// Set when elfhub worded the title; nil for a name shown as written.
    var wordedTitle: WordedTitle?
    /// The title as the card shows it.
    var shownTitle: String { wordedTitle?.shownText ?? title }
    /// The command's kind in words ("Web page"), when it's a command.
    var kindName: String?
    var startedAt: Date
    var finishedAt: Date?
    var status: Status
    /// What it reported while running, and notes (its kit checked first).
    var progressLines: [String]
    /// The start of its result, or why it didn't work.
    var resultPreview: String
    /// It didn't work as a command, so the screen agent did the job.
    var wasHandedToScreenAgent: Bool

    init(
        id: UUID = UUID(),
        purpose: Purpose,
        title: String,
        wordedTitle: WordedTitle? = nil,
        kindName: String? = nil,
        startedAt: Date = Date(),
        status: Status = .running
    ) {
        self.id = id
        self.purpose = purpose
        self.title = title
        self.wordedTitle = wordedTitle
        self.kindName = kindName
        self.startedAt = startedAt
        self.finishedAt = nil
        self.status = status
        self.progressLines = []
        self.resultPreview = ""
        self.wasHandedToScreenAgent = false
    }

    mutating func addProgressLine(_ progressLine: String) {
        // A script's progress text can be huge and carries no fence: cut it before the helper, then to the card's size.
        let trimmedLine = UntrustedContentFence.textForPeople(String(progressLine.prefix(2_000))).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLine.isEmpty, progressLines.last != trimmedLine else { return }
        progressLines.append(String(trimmedLine.prefix(200)))
        if progressLines.count > Self.maximumProgressLines {
            progressLines.removeFirst(progressLines.count - Self.maximumProgressLines)
        }
    }

    mutating func finish(_ endingStatus: Status, result: String, at finishedAt: Date = Date()) {
        status = endingStatus
        // Whatever path built the text, the card is the user's: fenced words (for the model) show as plain ones.
        resultPreview = String(UntrustedContentFence.textForPeople(result).trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumResultPreviewCharacters))
        self.finishedAt = finishedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, purpose, title, wordedTitle, kindName, startedAt, finishedAt, status, progressLines, resultPreview, wasHandedToScreenAgent
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        purpose = (try? container.decodeIfPresent(Purpose.self, forKey: .purpose)) ?? .run
        title = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? ""
        wordedTitle = try? container.decodeIfPresent(WordedTitle.self, forKey: .wordedTitle)
        kindName = try? container.decodeIfPresent(String.self, forKey: .kindName)
        startedAt = (try? container.decodeIfPresent(Date.self, forKey: .startedAt)) ?? Date(timeIntervalSince1970: 0)
        finishedAt = try? container.decodeIfPresent(Date.self, forKey: .finishedAt)
        // A status from a later build reads as interrupted, never running.
        status = (try? container.decodeIfPresent(Status.self, forKey: .status)) ?? .interrupted
        progressLines = (try? container.decodeIfPresent([String].self, forKey: .progressLines)) ?? []
        resultPreview = (try? container.decodeIfPresent(String.self, forKey: .resultPreview)) ?? ""
        wasHandedToScreenAgent = (try? container.decodeIfPresent(Bool.self, forKey: .wasHandedToScreenAgent)) ?? false
    }
}

/// Keeps one activity's record and sends each change to the reply.
@MainActor
final class KitActivityReport {
    private(set) var activity: SavedKitActivity
    private let send: (SavedKitActivity) -> Void
    /// A save the user didn't ask for (learning on): its card is kept back
    /// until something shows it (`showHeldBackCard`, a trial run starting)
    /// or it ends saved, so one that isn't kept leaves nothing in the chat.
    private(set) var isHeldBack: Bool

    /// Sends the new record at once, so the card shows while it runs, unless
    /// `holdsBackUntilShown`.
    init(_ activity: SavedKitActivity, send: ((SavedKitActivity) -> Void)?, holdsBackUntilShown: Bool = false) {
        self.activity = activity
        self.send = send ?? { _ in }
        self.isHeldBack = holdsBackUntilShown
        sendUnlessHeldBack()
    }

    /// Shows a held-back card from now on, with what it recorded so far.
    func showHeldBackCard() {
        guard isHeldBack else { return }
        isHeldBack = false
        send(activity)
    }

    func addProgressLine(_ progressLine: String) {
        activity.addProgressLine(progressLine)
        sendUnlessHeldBack()
    }

    func markHandedToScreenAgent() {
        activity.wasHandedToScreenAgent = true
        activity.addProgressLine(String(
            localized: "handed to the screen agent",
            comment: "Kit activity card: a step line when the kit's work went to the screen agent."
        ))
        sendUnlessHeldBack()
    }

    /// A held-back card shows only when it ends done.
    func finish(_ endingStatus: SavedKitActivity.Status, result: String) {
        activity.finish(endingStatus, result: result)
        if endingStatus == .done {
            isHeldBack = false
        }
        sendUnlessHeldBack()
    }

    private func sendUnlessHeldBack() {
        guard !isHeldBack else { return }
        send(activity)
    }
}

// MARK: - Words

/// The card's words, apart from the view so they're tested.
enum KitActivityWording {
    /// "Ran linkedin/pending-invitations · Web page · 2 s".
    static func headerText(for activity: SavedKitActivity) -> String {
        let activityTitle = activity.shownTitle
        let verbAndTitle: String
        switch activity.purpose {
        case .run:
            verbAndTitle = activity.status == .running
                ? String(localized: "Running \(activityTitle)", comment: "Kit activity card header: a kit command is running.")
                : String(localized: "Ran \(activityTitle)", comment: "Kit activity card header: a kit command ran.")
        case .save:
            if activity.status == .running {
                verbAndTitle = String(localized: "Saving \(activityTitle)", comment: "Kit activity card header: a kit command is being saved.")
            } else if activity.status == .done {
                verbAndTitle = String(localized: "Saved \(activityTitle)", comment: "Kit activity card header: a kit command was saved.")
            } else {
                verbAndTitle = String(
                    localized: "Tried to save \(activityTitle)",
                    comment: "Kit activity card header: saving a kit command didn't work."
                )
            }
        case .inspect:
            verbAndTitle = activity.status == .running
                ? String(localized: "Inspecting \(activityTitle)", comment: "Kit activity card header: a page is being inspected.")
                : String(localized: "Inspected \(activityTitle)", comment: "Kit activity card header: a page was inspected.")
        }
        var parts = [verbAndTitle]
        if let kindName = activity.kindName { parts.append(kindName) }
        if let finishedAt = activity.finishedAt {
            parts.append(ScreenAgentRunWording.compactDuration(seconds: finishedAt.timeIntervalSince(activity.startedAt)))
        }
        return parts.joined(separator: " · ")
    }

    static func statusWords(for activity: SavedKitActivity) -> String {
        switch activity.status {
        case .running: return String(localized: "Running…", comment: "Kit activity card status badge.")
        case .done:
            return activity.wasHandedToScreenAgent
                ? String(localized: "Done by the screen agent", comment: "Kit activity card status badge.")
                : String(localized: "Done", comment: "Kit activity card status badge.")
        case .failed: return String(localized: "Didn't work", comment: "Kit activity card status badge.")
        case .stopped: return String(localized: "You stopped it", comment: "Kit activity card status badge.")
        case .interrupted: return String(localized: "Interrupted", comment: "Kit activity card status badge.")
        }
    }

    static func statusTone(for activity: SavedKitActivity) -> DSStatusTone {
        switch activity.status {
        case .running: return .info
        case .done: return activity.wasHandedToScreenAgent ? .warning : .success
        case .failed: return .danger
        case .stopped, .interrupted: return .neutral
        }
    }
}

// MARK: - The card

/// One kit activity under a reply: a line with its status, opened to show
/// its steps and result. Everything in it is `Text(verbatim:)`, so nothing
/// from a page or a command reads as markdown or a link.
struct KitActivityCard: View {
    let activity: SavedKitActivity

    @State private var isExpanded = false
    @State private var isHeaderHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var iconName: String {
        switch activity.purpose {
        case .run: return "shippingbox"
        case .save: return "square.and.arrow.down"
        case .inspect: return "doc.text.magnifyingglass"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: {
                withAnimation(DS.Motion.animation(DS.Motion.fast, reduceMotion: reduceMotion)) {
                    isExpanded.toggle()
                }
            }) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(DS.Typography.interface(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Image(systemName: iconName)
                        .font(DS.Typography.interface(size: 10, weight: .medium))
                    Text(verbatim: KitActivityWording.headerText(for: activity))
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(Text(verbatim: KitActivityWording.headerText(for: activity)))
                    DSStatusBadge(
                        text: KitActivityWording.statusWords(for: activity),
                        tone: KitActivityWording.statusTone(for: activity)
                    )
                }
                .foregroundColor(isHeaderHovered ? DS.Colors.textSecondary : DS.Colors.textTertiary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(DS.Colors.contrastTint.opacity(isHeaderHovered ? 0.06 : 0))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(
                isExpanded
                    ? String(localized: "Hide what the kit did", comment: "Tooltip of an open kit activity card's header.")
                    : String(localized: "Show what the kit did", comment: "Tooltip of a closed kit activity card's header.")
            )
            .onHover { isHeaderHovered = $0 }
            .pointerCursor()

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    if !activity.progressLines.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(activity.progressLines.enumerated()), id: \.offset) { _, progressLine in
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(verbatim: "•")
                                        .foregroundColor(DS.Colors.textTertiary)
                                    Text(verbatim: progressLine)
                                        .foregroundColor(DS.Colors.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .font(DS.Typography.interface(size: 12))
                            }
                        }
                    }
                    if !activity.resultPreview.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(
                                verbatim: activity.status == .done
                                    ? String(localized: "Result", comment: "Kit activity card: heading over a finished command's result.")
                                    : String(localized: "Why", comment: "Kit activity card: heading over why a command didn't finish.")
                            )
                                .font(DS.Typography.interface(size: 11, weight: .semibold))
                                .foregroundColor(DS.Colors.textTertiary)
                            Text(verbatim: activity.resultPreview)
                                .font(DS.Typography.mono(size: 11))
                                .foregroundColor(DS.Colors.textPrimary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: 520, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                        .fill(DS.Colors.contrastTint.opacity(0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                        .stroke(DS.Colors.borderSubtle, lineWidth: 1)
                )
                .transition(.opacity)
            }
        }
    }
}
