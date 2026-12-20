//
//  AppRelauncher.swift
//  elfhub
//
//  Quitting and opening elfhub again, so a new language choice
//  (AppLanguagePreference.swift) takes effect. Only ever when the user
//  presses "Relaunch now", never by itself, and only when nothing would be
//  cut off (`AppRelaunchAvailability`, from the same facts What's new's
//  quiet moment reads).
//
//  The new copy opens only after this one has quit: a small /bin/sh waits
//  for this process to end (up to 30 seconds) and then opens the app's
//  bundle. Two copies running at once, even briefly, would both hold the
//  push-to-talk key tap, the menu bar item and the browser extension's
//  socket.
//

import AppKit

/// Why "Relaunch now" is held back, in the order they're named: the most
/// visible work first.
nonisolated enum AppRelaunchBlockingReason: CaseIterable, Equatable, Sendable {
    case screenWorkRunning
    case replyRunning
    case handsFreeOn
    case backgroundTaskRunning
    case tourRunning

    /// The line under the disabled button.
    var shownReason: String {
        switch self {
        case .screenWorkRunning:
            return String(
                localized: "elfhub can relaunch once the work on your screen is done.",
                comment: "Settings › General › Language: why Relaunch now is unavailable; an Elf is working on the screen."
            )
        case .replyRunning:
            return String(
                localized: "elfhub can relaunch once the reply has finished.",
                comment: "Settings › General › Language: why Relaunch now is unavailable; a reply is on its way or push-to-talk is listening."
            )
        case .handsFreeOn:
            return String(
                localized: "Turn hands-free off to relaunch.",
                comment: "Settings › General › Language: why Relaunch now is unavailable; hands-free mode is on."
            )
        case .backgroundTaskRunning:
            return String(
                localized: "elfhub can relaunch once background tasks have finished.",
                comment: "Settings › General › Language: why Relaunch now is unavailable; a background task is running."
            )
        case .tourRunning:
            return String(
                localized: "Finish or leave the tour to relaunch.",
                comment: "Settings › General › Language: why Relaunch now is unavailable; the tour is running."
            )
        }
    }
}

/// What's going on, as "Relaunch now" reads it. CompanionManager fills it in
/// (`appRelaunchAvailability`) from the same facts What's new's quiet moment
/// reads, plus hands-free and background tasks, which a quit would end.
nonisolated struct AppRelaunchAvailability: Equatable, Sendable {
    /// A typed or spoken reply is on its way, or push-to-talk is listening.
    var isReplyRunning: Bool
    /// The screen agent or an approved screen step is working.
    var isScreenWorkRunning: Bool
    var isHandsFreeOn: Bool
    var isBackgroundTaskRunning: Bool
    var isTourActive: Bool

    /// The first thing a relaunch would cut off, or nil when nothing would.
    var blockingReason: AppRelaunchBlockingReason? {
        if isScreenWorkRunning { return .screenWorkRunning }
        if isReplyRunning { return .replyRunning }
        if isHandsFreeOn { return .handsFreeOn }
        if isBackgroundTaskRunning { return .backgroundTaskRunning }
        if isTourActive { return .tourRunning }
        return nil
    }

    var allowsRelaunch: Bool { blockingReason == nil }
}

enum AppRelauncher {
    /// A command line: the program and its arguments.
    nonisolated struct RelaunchCommand: Equatable, Sendable {
        let executablePath: String
        let arguments: [String]
    }

    /// How long the helper waits for this copy to quit before giving up
    /// (150 checks, 0.2 s apart: 30 seconds) without opening anything.
    private nonisolated static let waitScript = """
        process_identifier="$1"; app_bundle_path="$2"; checks=0
        while /bin/kill -0 "$process_identifier" 2>/dev/null; do
          checks=$((checks + 1))
          if [ "$checks" -gt 150 ]; then exit 1; fi
          /bin/sleep 0.2
        done
        /usr/bin/open "$app_bundle_path"
        """

    /// The helper's command: wait for `processIdentifier` to end, then open
    /// the bundle. Both go in as arguments ($1, $2), never into the script.
    nonisolated static func relaunchCommand(processIdentifier: Int32, appBundlePath: String) -> RelaunchCommand {
        RelaunchCommand(
            executablePath: "/bin/sh",
            arguments: ["-c", waitScript, "elfhub-relaunch", String(processIdentifier), appBundlePath]
        )
    }

    /// Starts the helper and quits. The caller checks
    /// `AppRelaunchAvailability` first; this never runs by itself.
    static func relaunch() {
        let relaunchCommand = relaunchCommand(
            processIdentifier: ProcessInfo.processInfo.processIdentifier,
            appBundlePath: Bundle.main.bundleURL.path
        )
        let helperProcess = Process()
        helperProcess.executableURL = URL(fileURLWithPath: relaunchCommand.executablePath)
        helperProcess.arguments = relaunchCommand.arguments
        do {
            try helperProcess.run()
        } catch {
            // Without the helper nothing would open elfhub again, so stay
            // open; the choice still applies at the next launch.
            print("⚠️ AppRelauncher: couldn't start the relaunch helper: \(error)")
            return
        }
        NSApp.terminate(nil)
    }
}
