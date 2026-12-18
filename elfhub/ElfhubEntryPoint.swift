//
//  ElfhubEntryPoint.swift
//  elfhub
//
//  Where the process starts. Started as `elfhub act …` (a kit command's
//  run.sh, through the $ELFHUB_ACT wrapper), the binary is a small command
//  line tool that passes one step to the running app and exits before
//  AppKit starts (KitActCommandLine); otherwise it is the app. One binary
//  for both, so no helper has to be built, signed and shipped beside it,
//  and the socket can tell its own binary from any other program.
//

import Foundation
import SwiftUI

@main
enum ElfhubEntryPoint {
    static func main() {
        let launchArguments = CommandLine.arguments
        if launchArguments.count >= 2, launchArguments[1] == "act" {
            exit(KitActCommandLine.run(
                arguments: Array(launchArguments.dropFirst(2)),
                environment: ProcessInfo.processInfo.environment
            ))
        }
        // Before anything else, so a Shortcut run that launched elfhub is
        // told to run again (ShortcutReadiness).
        ElfhubLaunchTime.recordLaunch()
        elfhubApp.main()
    }
}
