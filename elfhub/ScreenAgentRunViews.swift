//
//  ScreenAgentRunViews.swift
//  elfhub
//
//  The "Screen agent" card under a reply and on a background task: every
//  sub-task the Elf handed to the screen agent, which model ran it, what
//  it reported, each step's receipt, how it ended, and what it used of the
//  request's steps, active time and waits. Collapsed to one line by
//  default. A sub-task whose run trace is still kept offers "Replay"
//  (ComputerUseRunReplayView). Everything read from the screen (updates, findings, receipts,
//  reasons) is shown as plain text — never as markdown or links.
//

import Combine
import SwiftUI

/// The words the card uses, apart from the view so they're tested.
enum ScreenAgentRunWording {
    /// What the card's Resume button sends: the same word the user would
    /// say, so the Elf resumes the paused sub-task as it would for them.
    // Not localized: sent as the user's own message, which the Elf reads as a resume.
    static let resumeMessageText = "continue"

    /// Resume shows under the newest reply whose last sub-task was paused,
    /// while that run is still kept (not after it expired or a relaunch).
    static func showsResumeButton(for run: SavedScreenAgentRun, isLatestReply: Bool, pausedRunIsStillKept: Bool) -> Bool {
        isLatestReply && pausedRunIsStillKept && run.subtasks.last?.ending == .paused
    }

    /// "Screen agent · 2 sub-tasks · 7 of 15 steps · 21 s active · waited 1 min 5 s · asked 1 time".
    static func headerText(for run: SavedScreenAgentRun) -> String {
        var parts = [
            String(localized: "Screen agent", comment: "Screen agent card header in chat."),
            String(localized: "\(run.subtasks.count) sub-tasks", comment: "Screen agent card header: how many sub-tasks."),
            String(
                localized: "\(run.stepsTaken) of \(run.stepsAllowed) steps",
                comment: "Screen agent card header: steps taken of steps allowed."
            ),
            String(
                localized: "\(compactDuration(seconds: run.activeSeconds)) active",
                comment: "Screen agent card: time spent acting, e.g. 21 s active."
            ),
            String(
                localized: "waited \(compactDuration(seconds: run.waitedSeconds))",
                comment: "Screen agent card: time spent waiting, e.g. waited 1 min."
            ),
        ]
        if run.approvalsAsked > 0 {
            parts.append(timesAskedWords(count: run.approvalsAsked))
        }
        return parts.joined(separator: " · ")
    }

    /// "0 s", "12 s", "2 min", "2 min 5 s" — whole seconds.
    static func compactDuration(seconds: TimeInterval) -> String {
        let wholeSeconds = Int(max(0, seconds).rounded())
        guard wholeSeconds >= 60 else {
            return String(localized: "\(wholeSeconds) s", comment: "A short duration in seconds, e.g. 12 s.")
        }
        let minutes = wholeSeconds / 60
        let secondsPastTheMinute = wholeSeconds % 60
        return secondsPastTheMinute == 0
            ? String(localized: "\(minutes) min", comment: "A short duration in minutes, e.g. 2 min.")
            : String(localized: "\(minutes) min \(secondsPastTheMinute) s", comment: "A short duration, e.g. 2 min 5 s.")
    }

    /// How many approval cards it showed: "asked 1 time", "asked 3 times".
    static func timesAskedWords(count: Int) -> String {
        String(localized: "asked \(count) times", comment: "Screen agent card: how many approval cards it showed.")
    }

    /// What one sub-task used: "3 steps · 4 s active · waited 0 s · asked 1 time".
    static func usageText(for subtask: SavedScreenAgentSubtask) -> String {
        var parts = [
            String(localized: "\(subtask.stepsTaken) steps", comment: "Screen agent card: what a sub-task used."),
            String(
                localized: "\(compactDuration(seconds: subtask.activeSeconds)) active",
                comment: "Screen agent card: time spent acting, e.g. 21 s active."
            ),
            String(
                localized: "waited \(compactDuration(seconds: subtask.waitedSeconds))",
                comment: "Screen agent card: time spent waiting, e.g. waited 1 min."
            ),
        ]
        if subtask.approvalsAsked > 0 {
            parts.append(timesAskedWords(count: subtask.approvalsAsked))
        }
        if let usageTotals = subtask.usageTotals {
            let totalTokens = usageTotals.totalInputTokens + usageTotals.outputTokens
            // A model that reported no usage (one on this Mac) shows none,
            // rather than "0 tokens · 0% from cache".
            if totalTokens > 0 {
                parts.append(tokenCountWords(totalTokens))
                let cachePercentage = Int((usageTotals.cacheReadShare * 100).rounded())
                parts.append(String(
                    localized: "\(cachePercentage)% from cache",
                    comment: "Screen agent card: share of input read from cache."
                ))
            }
            if let estimatedCostInDollars = usageTotals.estimatedCostInDollars {
                parts.append(costWords(dollars: estimatedCostInDollars))
            }
            // Claude found the run's history changed and worked on without
            // some of its earlier thinking; a clean run says nothing.
            if usageTotals.roundsThatLostEarlierThinking > 0 {
                let roundCount = usageTotals.roundsThatLostEarlierThinking
                parts.append(String(
                    localized: "lost earlier reasoning in \(roundCount) rounds",
                    comment: "Screen agent card: rounds where the model lost earlier thinking."
                ))
            }
        }
        return parts.joined(separator: " · ")
    }

    /// "850 tokens", "10.5k tokens", "1.2M tokens".
    static func tokenCountWords(_ tokenCount: Int) -> String {
        switch tokenCount {
        case ..<1_000:
            return String(localized: "\(tokenCount) tokens", comment: "Screen agent card: tokens used, under a thousand.")
        case ..<1_000_000:
            let thousandsText = String(format: "%.1fk", Double(tokenCount) / 1_000).replacingOccurrences(of: ".0k", with: "k")
            return String(localized: "\(thousandsText) tokens", comment: "Screen agent card: tokens used, e.g. 10.5k tokens.")
        default:
            let millionsText = String(format: "%.1fM", Double(tokenCount) / 1_000_000).replacingOccurrences(of: ".0M", with: "M")
            return String(localized: "\(millionsText) tokens", comment: "Screen agent card: tokens used, e.g. 1.2M tokens.")
        }
    }

    /// An estimate from the usage ledger's prices: "$0.12", "under $0.01".
    static func costWords(dollars: Double) -> String {
        dollars < 0.005
            ? String(localized: "under $0.01", comment: "Screen agent card: estimated cost below one cent.")
            : String(format: "$%.2f", dollars)
    }

    /// The report's status in words; nil before it reported.
    static func statusWords(for status: String?) -> String? {
        switch status {
        case nil: return nil
        case "done": return String(localized: "Done", comment: "Screen agent card: badge when the sub-task reported done.")
        case "partly_done": return String(localized: "Partly done", comment: "Screen agent card: badge when the sub-task was partly done.")
        case "could_not": return String(
            localized: "Couldn't do it",
            comment: "Screen agent card: badge when the sub-task could not be done."
        )
        case let otherStatus?: return otherStatus
        }
    }

    /// How it ended. A sub-task still open reads "Running…" only while its
    /// reply streams or its task runs; otherwise it was cut off.
    static func endingWords(for ending: SavedScreenAgentSubtask.Ending?, isLive: Bool) -> String {
        switch ending {
        case nil:
            return isLive
                ? String(localized: "Running…", comment: "Screen agent card: a sub-task still running.")
                : String(localized: "Stopped", comment: "Screen agent card: a sub-task cut off without an ending.")
        case .reported: return String(localized: "Reported back", comment: "Screen agent: how a sub-task ended.")
        case .didNotReport: return String(localized: "Stopped without reporting", comment: "Screen agent: how a sub-task ended.")
        // Steps, time, waits or failures in a row: not always steps.
        case .outOfSteps: return String(localized: "Stopped at a limit", comment: "Screen agent: how a sub-task ended.")
        case .stoppedByUser: return String(localized: "You stopped it", comment: "Screen agent: how a sub-task ended.")
        case .usersStep: return String(localized: "The next step was yours", comment: "Screen agent: how a sub-task ended.")
        case .modelFailed: return String(localized: "Its model failed", comment: "Screen agent: how a sub-task ended.")
        case .interrupted: return String(localized: "Interrupted", comment: "Screen agent: how a sub-task ended.")
        case .paused: return String(localized: "Paused", comment: "Screen agent: how a sub-task ended.")
        }
    }

    static func statusTone(for subtask: SavedScreenAgentSubtask, isLive: Bool) -> DSStatusTone {
        switch subtask.ending {
        case nil: return isLive ? .info : .neutral
        case .stoppedByUser, .interrupted: return .neutral
        case .usersStep, .outOfSteps, .didNotReport, .paused: return .warning
        case .modelFailed: return .danger
        case .reported:
            switch subtask.status {
            case "done": return .success
            case "could_not": return .danger
            default: return .warning
            }
        }
    }
}

/// One request's screen work, collapsed to its header line until opened.
struct ScreenAgentRunCard: View {
    let run: SavedScreenAgentRun
    /// The reply is still streaming, or the task is still running: an open
    /// sub-task is really running, not cut off.
    let isLive: Bool
    /// The screen agent's newest progress note while it works; nil after.
    let progressNote: String?

    /// Where the sub-tasks' run traces are kept, for "Replay".
    let runTraceStore: ComputerUseRunTraceStore
    /// Sends "continue" for a paused sub-task; nil shows no Resume button.
    let onResume: (() -> Void)?

    @State private var isExpanded: Bool
    @State private var isHeaderHovered = false
    /// Sub-tasks whose trace is still on this Mac (`hasTrace` alone can
    /// outlive a trace that "Delete all" or the 1 GB cap removed).
    @State private var subtaskIdentifiersWithReplay: Set<UUID> = []
    @State private var replayedTrace: ComputerUseRunTrace?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(run: SavedScreenAgentRun, isLive: Bool, progressNote: String? = nil, startsExpanded: Bool = false, runTraceStore: ComputerUseRunTraceStore = .shared, onResume: (() -> Void)? = nil) {
        self.run = run
        self.isLive = isLive
        self.progressNote = progressNote
        self.runTraceStore = runTraceStore
        self.onResume = onResume
        self._isExpanded = State(initialValue: startsExpanded)
    }

    /// Checking the trace folders reads the disk: off the main actor.
    private func refreshSubtasksWithReplay() async {
        let run = run
        let runTraceStore = runTraceStore
        subtaskIdentifiersWithReplay = await Task.detached(priority: .utility) {
            ComputerUseRunReplayAvailability.subtaskIdentifiersWithReplay(in: run, runTraceStore: runTraceStore)
        }.value
    }

    /// Loads the trace off the main actor and opens the replay; a trace
    /// deleted since just hides the button.
    private func openReplay(ofSubtaskWithIdentifier subtaskIdentifier: UUID) {
        let runTraceStore = runTraceStore
        Task { @MainActor in
            let loadedTrace = await Task.detached(priority: .userInitiated) {
                runTraceStore.loadTrace(withIdentifier: subtaskIdentifier)
            }.value
            if let loadedTrace {
                replayedTrace = loadedTrace
            } else {
                await refreshSubtasksWithReplay()
            }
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
                    Image(systemName: "cursorarrow.click.2")
                        .font(DS.Typography.interface(size: 10, weight: .medium))
                    Text(verbatim: ScreenAgentRunWording.headerText(for: run))
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(Text(verbatim: ScreenAgentRunWording.headerText(for: run)))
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
                    ? String(localized: "Hide what the screen agent did", comment: "Help on the screen agent card header when open.")
                    : String(localized: "Show what the screen agent did", comment: "Help on the screen agent card header when closed.")
            )
            .onHover { isHeaderHovered = $0 }
            .pointerCursor()

            if isLive, let progressNote {
                Text(verbatim: progressNote)
                    .font(DS.Typography.interface(size: 11, weight: .regular))
                    .foregroundColor(DS.Colors.textTertiary)
                    .lineLimit(2)
                    .padding(.horizontal, 6)
            }

            if let onResume {
                Button("Resume", action: onResume)
                    .buttonStyle(DSButtonStyle(kind: .secondary, size: .small))
                    .help("Carry on the paused screen work where it stopped")
                    .pointerCursor()
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(run.subtasks.enumerated()), id: \.element.id) { subtaskIndex, subtask in
                        if subtaskIndex > 0 {
                            Rectangle()
                                .fill(DS.Colors.borderSubtle)
                                .frame(height: 1)
                        }
                        ScreenAgentSubtaskSection(
                            subtaskNumber: subtaskIndex + 1,
                            subtask: subtask,
                            isLive: isLive,
                            showsReplayButton: subtaskIdentifiersWithReplay.contains(subtask.id),
                            onReplay: { openReplay(ofSubtaskWithIdentifier: subtask.id) }
                        )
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
        // Re-checked when a sub-task ends with a trace, and when traces are
        // written or deleted anywhere.
        .task(id: run.subtasks.filter(\.hasTrace).map(\.id)) {
            await refreshSubtasksWithReplay()
        }
        .onReceive(NotificationCenter.default.publisher(for: ComputerUseRunTraceStore.tracesDidChangeNotification).receive(on: RunLoop.main)) { _ in
            Task { await refreshSubtasksWithReplay() }
        }
        .sheet(item: $replayedTrace) { replayedTrace in
            ComputerUseRunReplayView(trace: replayedTrace, runTraceStore: runTraceStore)
        }
    }
}

/// One sub-task inside the card. Every text from the Elf or the screen is
/// `Text(verbatim:)`, so nothing in it is read as markdown or a link.
private struct ScreenAgentSubtaskSection: View {
    let subtaskNumber: Int
    let subtask: SavedScreenAgentSubtask
    let isLive: Bool
    /// Its run trace was kept and is still on this Mac.
    let showsReplayButton: Bool
    let onReplay: () -> Void

    /// The labels' column: as wide as the widest label, so the values line up
    /// across rows, between these bounds; a longer translated label wraps.
    static let labelColumnMinimumWidth: CGFloat = 66
    static let labelColumnMaximumWidth: CGFloat = 132
    @State private var labelColumnWidth = ScreenAgentSubtaskSection.labelColumnMinimumWidth

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "\(subtaskNumber).")
                    .font(DS.Typography.interface(size: 12, weight: .semibold))
                    .foregroundColor(DS.Colors.textTertiary)
                Text(verbatim: "“\(subtask.task)”")
                    .font(DS.Typography.interface(size: 12, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                DSStatusBadge(
                    text: ScreenAgentRunWording.statusWords(for: subtask.status)
                        ?? ScreenAgentRunWording.endingWords(for: subtask.ending, isLive: isLive),
                    tone: ScreenAgentRunWording.statusTone(for: subtask, isLive: isLive)
                )
            }

            if let contextFromElf = subtask.contextFromElf, !contextFromElf.isEmpty {
                labeledLine(label: String(
                    localized: "Context",
                    comment: "Screen agent card: label of what the Elf told it."
                ), value: contextFromElf)
            }
            if let doneWhen = subtask.doneWhen, !doneWhen.isEmpty {
                labeledLine(label: String(
                    localized: "Done when",
                    comment: "Screen agent card: label of when the sub-task is done."
                ), value: doneWhen)
            }
            if !subtask.modelName.isEmpty {
                labeledLine(label: String(
                    localized: "Model",
                    comment: "Screen agent card: label of the model used."
                ), value: subtask.modelName)
            }
            if !subtask.update.isEmpty {
                // Its own key: "Update" is also the official kits' button, a verb.
                labeledLine(label: String(
                    localized: "screen-agent-card.update-label",
                    defaultValue: "Update",
                    comment: "Screen agent card: label of the sub-task's update, a noun (the latest news on its work)."
                ), value: subtask.update)
            }
            if !subtask.findings.isEmpty {
                labeledLine(label: String(
                    localized: "Findings",
                    comment: "Screen agent card: label of what it found."
                ), value: subtask.findings)
            }
            // What the user said to it while it worked (ScreenAgentSteering).
            ForEach(Array(subtask.usersWords.enumerated()), id: \.offset) { _, usersWords in
                labeledLine(label: String(
                    localized: "You told it",
                    comment: "Screen agent card: label of the user's words to it."
                ), value: usersWords)
            }

            if !subtask.steps.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(subtask.steps.enumerated()), id: \.offset) { stepIndex, stepReceipt in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: "\(stepIndex + 1).")
                                .font(DS.Typography.interface(size: 11, weight: .medium))
                                .foregroundColor(DS.Colors.textTertiary)
                                .frame(minWidth: 18, alignment: .trailing)
                            Text(verbatim: stepReceipt)
                                .font(DS.Typography.interface(size: 11))
                                .foregroundColor(DS.Colors.textSecondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.leading, 2)
            }

            if showsReplayButton {
                Button(action: onReplay) {
                    Label("Replay", systemImage: "play.rectangle")
                }
                .dsSecondaryButtonStyle(size: .small)
                .help("Step through what the screen agent did, with the screen before and after each step")
                .pointerCursor()
            }

            labeledLine(
                label: String(localized: "Ended", comment: "Screen agent card: label of how the sub-task ended."),
                value: [ScreenAgentRunWording.endingWords(for: subtask.ending, isLive: isLive), subtask.endingReason]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: ": ")
            )
            labeledLine(
                label: String(localized: "Used", comment: "Screen agent card: label of what the sub-task used."),
                value: ScreenAgentRunWording.usageText(for: subtask)
            )
        }
        .onPreferenceChange(ScreenAgentCardLabelWidthKey.self) { widestLabelWidth in
            labelColumnWidth = min(max(widestLabelWidth.rounded(.up), Self.labelColumnMinimumWidth), Self.labelColumnMaximumWidth)
        }
    }

    private func labeledLine(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: label)
                .font(DS.Typography.interface(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: labelColumnWidth, alignment: .leading)
                // The label's own one-line width, measured unseen, sets the shared column.
                .background(alignment: .leading) {
                    Text(verbatim: label)
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                        .fixedSize()
                        .hidden()
                        .background(GeometryReader { labelGeometry in
                            Color.clear.preference(key: ScreenAgentCardLabelWidthKey.self, value: labelGeometry.size.width)
                        })
                }
            Text(verbatim: value)
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The widest label in a sub-task's card section, for its shared label column.
private struct ScreenAgentCardLabelWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
