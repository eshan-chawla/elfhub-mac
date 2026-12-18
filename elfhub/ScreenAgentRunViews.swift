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
    static let resumeMessageText = "continue"

    /// Resume shows under the newest reply whose last sub-task was paused,
    /// while that run is still kept (not after it expired or a relaunch).
    static func showsResumeButton(for run: SavedScreenAgentRun, isLatestReply: Bool, pausedRunIsStillKept: Bool) -> Bool {
        isLatestReply && pausedRunIsStillKept && run.subtasks.last?.ending == .paused
    }

    /// "Screen agent · 2 sub-tasks · 7 of 15 steps · 21 s active · waited 1 min 5 s · asked 1 time".
    static func headerText(for run: SavedScreenAgentRun) -> String {
        var parts = [
            "Screen agent",
            run.subtasks.count == 1 ? "1 sub-task" : "\(run.subtasks.count) sub-tasks",
            "\(run.stepsTaken) of \(run.stepsAllowed) steps",
            "\(compactDuration(seconds: run.activeSeconds)) active",
            "waited \(compactDuration(seconds: run.waitedSeconds))",
        ]
        if run.approvalsAsked > 0 {
            parts.append(timesAskedWords(count: run.approvalsAsked))
        }
        return parts.joined(separator: " · ")
    }

    /// "0 s", "12 s", "2 min", "2 min 5 s" — whole seconds.
    static func compactDuration(seconds: TimeInterval) -> String {
        let wholeSeconds = Int(max(0, seconds).rounded())
        guard wholeSeconds >= 60 else { return "\(wholeSeconds) s" }
        let minutes = wholeSeconds / 60
        let secondsPastTheMinute = wholeSeconds % 60
        return secondsPastTheMinute == 0 ? "\(minutes) min" : "\(minutes) min \(secondsPastTheMinute) s"
    }

    /// How many approval cards it showed: "asked 1 time", "asked 3 times".
    static func timesAskedWords(count: Int) -> String {
        count == 1 ? "asked 1 time" : "asked \(count) times"
    }

    /// What one sub-task used: "3 steps · 4 s active · waited 0 s · asked 1 time".
    static func usageText(for subtask: SavedScreenAgentSubtask) -> String {
        var parts = [
            subtask.stepsTaken == 1 ? "1 step" : "\(subtask.stepsTaken) steps",
            "\(compactDuration(seconds: subtask.activeSeconds)) active",
            "waited \(compactDuration(seconds: subtask.waitedSeconds))",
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
                parts.append("\(Int((usageTotals.cacheReadShare * 100).rounded()))% from cache")
            }
            if let estimatedCostInDollars = usageTotals.estimatedCostInDollars {
                parts.append(costWords(dollars: estimatedCostInDollars))
            }
            // Claude found the run's history changed and worked on without
            // some of its earlier thinking; a clean run says nothing.
            if usageTotals.roundsThatLostEarlierThinking > 0 {
                let roundCount = usageTotals.roundsThatLostEarlierThinking
                parts.append(roundCount == 1 ? "lost earlier reasoning in 1 round" : "lost earlier reasoning in \(roundCount) rounds")
            }
        }
        return parts.joined(separator: " · ")
    }

    /// "850 tokens", "10.5k tokens", "1.2M tokens".
    static func tokenCountWords(_ tokenCount: Int) -> String {
        switch tokenCount {
        case ..<1_000:
            return "\(tokenCount) tokens"
        case ..<1_000_000:
            return String(format: "%.1fk tokens", Double(tokenCount) / 1_000).replacingOccurrences(of: ".0k", with: "k")
        default:
            return String(format: "%.1fM tokens", Double(tokenCount) / 1_000_000).replacingOccurrences(of: ".0M", with: "M")
        }
    }

    /// An estimate from the usage ledger's prices: "$0.12", "under $0.01".
    static func costWords(dollars: Double) -> String {
        dollars < 0.005 ? "under $0.01" : String(format: "$%.2f", dollars)
    }

    /// The report's status in words; nil before it reported.
    static func statusWords(for status: String?) -> String? {
        switch status {
        case nil: return nil
        case "done": return "Done"
        case "partly_done": return "Partly done"
        case "could_not": return "Couldn't do it"
        case let otherStatus?: return otherStatus
        }
    }

    /// How it ended. A sub-task still open reads "Running…" only while its
    /// reply streams or its task runs; otherwise it was cut off.
    static func endingWords(for ending: SavedScreenAgentSubtask.Ending?, isLive: Bool) -> String {
        switch ending {
        case nil: return isLive ? "Running…" : "Stopped"
        case .reported: return "Reported back"
        case .didNotReport: return "Stopped without reporting"
        // Steps, time, waits or failures in a row: not always steps.
        case .outOfSteps: return "Stopped at a limit"
        case .stoppedByUser: return "You stopped it"
        case .usersStep: return "The next step was yours"
        case .modelFailed: return "Its model failed"
        case .interrupted: return "Interrupted"
        case .paused: return "Paused"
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
            .help(isExpanded ? "Hide what the screen agent did" : "Show what the screen agent did")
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
                labeledLine(label: "Context", value: contextFromElf)
            }
            if let doneWhen = subtask.doneWhen, !doneWhen.isEmpty {
                labeledLine(label: "Done when", value: doneWhen)
            }
            if !subtask.modelName.isEmpty {
                labeledLine(label: "Model", value: subtask.modelName)
            }
            if !subtask.update.isEmpty {
                labeledLine(label: "Update", value: subtask.update)
            }
            if !subtask.findings.isEmpty {
                labeledLine(label: "Findings", value: subtask.findings)
            }
            // What the user said to it while it worked (ScreenAgentSteering).
            ForEach(Array(subtask.usersWords.enumerated()), id: \.offset) { _, usersWords in
                labeledLine(label: "You told it", value: usersWords)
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
                label: "Ended",
                value: [ScreenAgentRunWording.endingWords(for: subtask.ending, isLive: isLive), subtask.endingReason]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: ": ")
            )
            labeledLine(label: "Used", value: ScreenAgentRunWording.usageText(for: subtask))
        }
    }

    private func labeledLine(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: label)
                .font(DS.Typography.interface(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)
                .frame(width: 66, alignment: .leading)
            Text(verbatim: value)
                .font(DS.Typography.interface(size: 11))
                .foregroundColor(DS.Colors.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
