//
//  VisualSnapshotTests.swift
//  elfhubTests
//
//  Renders screens offscreen to PNG files so a change to the look can be
//  checked without running the app or granting Screen Recording: AppKit
//  draws the view hierarchy (real text fields, toggles and pickers) into a
//  bitmap. Skipped unless ELFHUB_SNAPSHOT_DIR is set — pass it to the test
//  runner as TEST_RUNNER_ELFHUB_SNAPSHOT_DIR=/some/folder with xcodebuild.
//

import AppKit
import SwiftUI
import Testing
@testable import elfhub

@MainActor
struct VisualSnapshotTests {

    nonisolated private static var snapshotDirectory: URL? {
        ProcessInfo.processInfo.environment["ELFHUB_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Hosts `view` in an offscreen window with the given appearance, lets
    /// SwiftUI lay it out and settle, and writes it as a PNG.
    private func writeSnapshot<Content: View>(
        of view: Content,
        named snapshotName: String,
        size: NSSize = NSSize(width: 1000, height: 760),
        appearanceName: NSAppearance.Name
    ) async throws {
        guard let snapshotDirectory = Self.snapshotDirectory else { return }
        try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)

        let hostingView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        hostingView.frame = NSRect(origin: .zero, size: size)
        let offscreenWindow = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        offscreenWindow.appearance = NSAppearance(named: appearanceName)
        offscreenWindow.contentView = hostingView
        offscreenWindow.orderFrontRegardless()
        // Let SwiftUI lay out, load images and run its entrance animation.
        try await Task.sleep(for: .milliseconds(700))
        hostingView.layoutSubtreeIfNeeded()

        let bitmap = try #require(hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds))
        hostingView.cacheDisplay(in: hostingView.bounds, to: bitmap)
        let pngData = try #require(bitmap.representation(using: .png, properties: [:]))
        let appearanceSuffix = appearanceName == .darkAqua ? "dark" : "light"
        try pngData.write(to: snapshotDirectory.appendingPathComponent("\(snapshotName)-\(appearanceSuffix).png"))
        offscreenWindow.orderOut(nil)
    }

    @Test(.enabled(if: VisualSnapshotTests.snapshotDirectory != nil))
    func onboardingSteps() async throws {
        for onboardingStep in OnboardingPane.OnboardingStep.allCases {
            let snapshotName = "onboarding-\(onboardingStep.rawValue)-\(onboardingStep.title.replacingOccurrences(of: " ", with: "-").lowercased())"
            for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
                if onboardingStep == .welcome {
                    // The welcome is the whole window (MainAppView shows it
                    // instead of the pane), also at the window's smallest size.
                    // At rest, as when it comes back later in a launch: an
                    // offscreen window doesn't reliably run the arrival, which
                    // would leave the fading parts unseen.
                    let welcomeAtRest = WelcomeScreenView(onContinue: {}, arrivalRecord: WelcomeArrivalRecord(hasPlayed: true))
                    try await writeSnapshot(of: welcomeAtRest, named: snapshotName, appearanceName: appearanceName)
                    try await writeSnapshot(
                        of: welcomeAtRest,
                        named: "\(snapshotName)-smallest",
                        size: NSSize(width: 860, height: 600),
                        appearanceName: appearanceName
                    )
                    continue
                }
                try await writeSnapshot(
                    of: OnboardingPane(companionManager: CompanionManager.shared, initialStep: onboardingStep),
                    named: snapshotName,
                    appearanceName: appearanceName
                )
            }
        }
    }

    @Test(.enabled(if: VisualSnapshotTests.snapshotDirectory != nil))
    func mainWindowPages() async throws {
        let companionManager = CompanionManager.shared
        let pages: [(String, MainAppSection)] = [
            ("chat", .chat),
            ("elf-main", .elf(ElfManager.mainElfIdentifier)),
            ("settings-general", .settings(.general)),
            ("settings-providers-and-keys", .settings(.providersAndKeys)),
            ("settings-usage-and-limits", .settings(.usageAndLimits)),
            ("settings-models", .settings(.models)),
            ("settings-tools", .settings(.tools)),
            ("settings-controls", .settings(.controls)),
            ("settings-privacy", .settings(.privacy)),
        ]
        for (pageName, section) in pages {
            for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
                try await writeSnapshot(
                    of: MainAppView(companionManager: companionManager, initialSection: section, showsPagesBeforeSetupForSnapshots: true),
                    named: "main-\(pageName)",
                    size: NSSize(width: 1100, height: 760),
                    appearanceName: appearanceName
                )
            }
        }
    }

    @Test(.enabled(if: VisualSnapshotTests.snapshotDirectory != nil))
    func accountsPageWithSavedKeys() async throws {
        // The test host's accounts are kept in memory; these are removed after.
        let serviceAccountStore = ServiceAccountStore.shared
        let sampleAccounts = [
            try serviceAccountStore.addAccount(kind: ServiceAccountKind(provider: .openAI), key: "sk-snapshot-openai-a1b2"),
            try serviceAccountStore.addAccount(kind: ServiceAccountKind(provider: .openRouter), key: "sk-or-snapshot-work-9f3c", name: "Work"),
            try serviceAccountStore.addAccount(kind: ServiceAccountKind(provider: .openRouter), key: "sk-or-snapshot-home-77d0", name: "Personal"),
            try serviceAccountStore.addAccount(kind: ServiceAccountKind(provider: .elevenLabs), key: "xi-snapshot-elevenlabs-5e21"),
            try serviceAccountStore.addAccount(kind: ServiceAccountKind(provider: .brave), key: "brave-snapshot-key-0c4d"),
        ]
        serviceAccountStore.markSetUp(.elevenLabsVoice, accountIdentifier: nil)
        defer {
            for sampleAccount in sampleAccounts { try? serviceAccountStore.removeAccount(withIdentifier: sampleAccount.id) }
            serviceAccountStore.clearSetUp(.elevenLabsVoice)
        }
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            try await writeSnapshot(
                of: MainAppView(companionManager: CompanionManager.shared, initialSection: .settings(.providersAndKeys), showsPagesBeforeSetupForSnapshots: true),
                named: "main-settings-providers-and-keys-with-keys",
                size: NSSize(width: 1100, height: 760),
                appearanceName: appearanceName
            )
            // The key control every editor uses: no key yet, one, and two.
            let keyPickers = VStack(alignment: .leading, spacing: 24) {
                AccountKeyPicker(kind: ServiceAccountKind(provider: .assemblyAI), chosenAccountIdentifier: nil, onChooseAccount: { _ in })
                AccountKeyPicker(kind: ServiceAccountKind(provider: .openAI), chosenAccountIdentifier: nil, onChooseAccount: { _ in })
                AccountKeyPicker(kind: ServiceAccountKind(provider: .openRouter), chosenAccountIdentifier: nil, onChooseAccount: { _ in })
            }
            .padding(24)
            .frame(width: 560)
            .background(DS.Colors.background)
            try await writeSnapshot(of: keyPickers, named: "account-key-picker", size: NSSize(width: 560, height: 320), appearanceName: appearanceName)
        }
    }

    @Test(.enabled(if: VisualSnapshotTests.snapshotDirectory != nil))
    func floatingSurfaces() async throws {
        let notepadPanelModel = NotepadPanelModel(secondsBetweenLines: 0)
        notepadPanelModel.open(title: "Rename every file in a folder")
        for markdownLine in ["## In Finder", "1. Select the files", "2. Right-click and choose **Rename…**", "```", "mv old.txt new.txt", "```"] {
            notepadPanelModel.append(markdownLine: markdownLine)
        }
        let approvalClick = ResolvedScreenAction(
            action: .click(screenshotPixel: CGPoint(x: 100, y: 100), label: "Export", screenNumber: nil),
            coreGraphicsTargetPoint: nil,
            appKitTargetPoint: nil,
            displayFrame: nil,
            targetElementFacts: nil,
            frontmostApplicationBundleIdentifier: "com.apple.Numbers",
            consentDecision: .proceedWithPreview,
            consequentialEffect: nil
        )
        let ordinaryApproval = PendingScreenActionConsent(
            resolvedActions: [approvalClick],
            summary: "click “Export” in Numbers",
            includesHighRiskAction: false,
            screenCaptures: [],
            userUtterance: "export this as a pdf"
        )
        let sendApproval = PendingScreenActionConsent(
            resolvedActions: [ResolvedScreenAction(
                action: .click(screenshotPixel: CGPoint(x: 100, y: 100), label: "Send", screenNumber: nil),
                coreGraphicsTargetPoint: nil,
                appKitTargetPoint: nil,
                displayFrame: nil,
                targetElementFacts: nil,
                frontmostApplicationBundleIdentifier: "com.apple.mail",
                consentDecision: .requiresExplicitConfirmation(reason: "this would send something"),
                consequentialEffect: .send
            )],
            summary: "click “Send”",
            includesHighRiskAction: true,
            screenCaptures: [],
            userUtterance: "reply to sam"
        )
        // Action mode on, so the picker shows; put back afterwards (this is
        // the test app's own settings, never the real app's).
        let screenActionCoordinatorForSnapshots = ScreenActionCoordinator()
        let actionModeWasEnabled = screenActionCoordinatorForSnapshots.isActionModeEnabled
        screenActionCoordinatorForSnapshots.setActionModeEnabled(true)
        defer { screenActionCoordinatorForSnapshots.setActionModeEnabled(actionModeWasEnabled) }
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            try await writeSnapshot(
                of: VStack(spacing: 0) {
                    ScreenActionApprovalPopupView(
                        pendingConsent: ordinaryApproval,
                        askingElf: CompanionManager.shared.elfManager.mainElf,
                        onGoAhead: {},
                        onCancel: {}
                    )
                    ScreenActionApprovalPopupView(
                        pendingConsent: sendApproval,
                        askingElf: CompanionManager.shared.elfManager.mainElf,
                        onGoAhead: {},
                        onCancel: {}
                    )
                }
                .padding(20)
                .background(Color.gray.opacity(0.35)),
                named: "approval-popup",
                size: NSSize(width: 500, height: 440),
                appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: VStack(alignment: .leading, spacing: 16) {
                    ForEach(ScreenActionExecutionMode.allCases, id: \.self) { executionMode in
                        Text(ScreenActionModeControls.explanation(for: executionMode))
                            .font(DS.Typography.small)
                    }
                    ScreenActionModeControls(coordinator: screenActionCoordinatorForSnapshots, isAccessibilityGranted: true)
                    ComputerUseStepLimitSettingsRow()
                }
                .frame(width: 320)
                .padding(20)
                .background(DS.Colors.background),
                named: "action-mode-controls",
                size: NSSize(width: 360, height: 470),
                appearanceName: appearanceName
            )
            // Settings › Tools and capabilities shows the chosen "Before acting" mode's short line.
            try await writeSnapshot(
                of: VStack(alignment: .leading, spacing: 16) {
                    ScreenActionModeControls(
                        coordinator: screenActionCoordinatorForSnapshots,
                        isAccessibilityGranted: true
                    )
                    .environment(\.usesSettingsListStyle, true)
                }
                .frame(width: 560)
                .padding(20)
                .background(DS.Colors.background),
                named: "action-mode-controls-settings",
                size: NSSize(width: 600, height: 240),
                appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: VStack(alignment: .leading, spacing: 18) {
                    ElevenLabsVoicePicker(
                        voiceDirectory: ElevenLabsVoiceDirectory.shared,
                        selectedVoiceIdentifier: nil,
                        automaticVoiceIdentifier: ElevenLabsVoicePresetCatalog.bundled.mainElfVoice,
                        automaticExplanation: "a natural, helpful voice for elf. Your other Elfs each get a different one",
                        onSelect: { _ in }
                    )
                    ElevenLabsVoicePicker(
                        voiceDirectory: ElevenLabsVoiceDirectory.shared,
                        selectedVoiceIdentifier: "EXAVITQu4vr4xnSDxMaL",
                        automaticVoiceIdentifier: "OZ0L6eISlOejga3XjDFt",
                        onSelect: { _ in },
                        onPreview: { _ in }
                    )
                }
                .padding(20)
                .frame(width: 460)
                .background(DS.Colors.background),
                named: "elevenlabs-voice-picker",
                size: NSSize(width: 460, height: 220),
                appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: ErrorReportView(
                    initialReport: ErrorReportComposer.compose(
                        ErrorReportContext(
                            errorDescription: #"Model API error (400): {"type":"error","error":{"type":"invalid_request_error","message":"messages.16.content.3.tool_result: all content must be type `text` if `is_error` is true"},"request_id":"req_011Ch97VbtYa6aopJvqL9K7L"}"#,
                            errorTypeName: "LanguageModelProviderError.httpError",
                            origin: .voiceTurn,
                            modelDescription: "anthropic · claude-opus-5-5",
                            screenActionsDescription: "on (Ask first)",
                            stackFrames: [
                                "elfhub.CompanionManager.(sendTranscriptToClaudeWithScreenshot in _A1B2)(transcript: Swift.String) -> () + 1840",
                                "elfhub.CompanionManager.handleFinalTranscript(Swift.String) -> () + 412",
                            ],
                            recentLogLines: [
                                "12:14:02.881 [companion] Computer use step 3: 2 calls, acting 412 ms, settling and looking 380 ms, whole step 1204 ms",
                                "12:14:03.120 [companion] loading /Users/[user]/Library/Application Support/elfhub with token=[REDACTED]",
                            ],
                            supportDiagnostics: SupportDiagnostics(appVersion: "0.0.2", appBuildNumber: "14", macOSVersion: "26.1.0")
                        )
                    ),
                    onOpenOnGitHub: { _ in },
                    onDismiss: {}
                ),
                named: "error-report",
                size: NSSize(width: ErrorReportView.width, height: ErrorReportView.height),
                appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: CompanionPanelView(companionManager: CompanionManager.shared),
                named: "menu-bar-panel",
                size: NSSize(width: 360, height: 560),
                appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: AboutView(),
                named: "about",
                size: NSSize(width: 360, height: 210),
                appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: FloatingNotepadView(
                    notepadPanelModel: notepadPanelModel,
                    maximumContentHeight: 400,
                    onClose: {},
                    onPreferredHeightChange: { _ in },
                    onHeaderDragChanged: { _ in },
                    onHeaderDragEnded: {}
                ),
                named: "notepad",
                size: NSSize(width: 460, height: 400),
                appearanceName: appearanceName
            )
            // The same steps as the notepad draws them (numbered circles) and as a chat reply does ("1." as text).
            let numberedStepLines = ["1. Select the files", "2. Right-click and choose **Rename…**", "10. Check the names"]
            try await writeSnapshot(
                of: HStack(alignment: .top, spacing: 24) {
                    NotepadContentView(markdownLines: numberedStepLines, textStyle: .notepad)
                        .frame(width: 240)
                    NotepadContentView(markdownLines: numberedStepLines, textStyle: .chatReply)
                        .frame(width: 240)
                }
                .padding(20)
                .background(DS.Colors.surface1),
                named: "notepad-numbered-steps",
                size: NSSize(width: 560, height: 120),
                appearanceName: appearanceName
            )
            // Every state of the pill's leading mark: the listening dot at rest and at its loudest, dictating in the
            // user's blue, the spinner, the flat glyph of a hint, and an Elf acting with its Esc keycap.
            try await writeSnapshot(
                of: VStack(alignment: .leading, spacing: 14) {
                    CompanionStatusPillView(statusPillPhase: .listening, audioPowerLevel: 0)
                    CompanionStatusPillView(statusPillPhase: .listening, audioPowerLevel: 1, heardText: "open the share menu and copy the link for me")
                    CompanionStatusPillView(statusPillPhase: .dictating(handsFreeStopHint: "Tap Fn to stop."), audioPowerLevel: 0.5, heardText: "see you at noon")
                    CompanionStatusPillView(statusPillPhase: .transcribing, audioPowerLevel: 0)
                    CompanionStatusPillView(statusPillPhase: .hint("Turn this one on, then you're done."), audioPowerLevel: 0)
                    CompanionStatusPillView(statusPillPhase: .acting(summary: "step 2 of 15 · clicking Share"), audioPowerLevel: 0)
                }
                .padding(30),
                named: "status-pill-states",
                size: NSSize(width: 520, height: 420),
                appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: VStack(spacing: 20) {
                    CompanionStatusPillView(statusPillPhase: .listening, audioPowerLevel: 0.5)
                    CompanionStatusPillView(statusPillPhase: .thinking, audioPowerLevel: 0)
                    LiveCaptionPanel(transcript: {
                        var transcript = LiveCaptionTranscript()
                        transcript.advance(sentence: "Open the Share menu in the top right of the window.", revealedCharacterCount: 52)
                        transcript.advance(sentence: "Then pick Copy link, and paste it into your message to the team.", revealedCharacterCount: 24)
                        return transcript
                    }())
                    LiveCaptionPanel(transcript: {
                        var transcript = LiveCaptionTranscript()
                        for sentence in [
                            "Open the Share menu in the top right of the window.",
                            "Then pick Copy link, and paste it into your message to the team.",
                            "If the menu isn't there, the document may still be saving, so give it a moment and look again.",
                            "When the link is in your message, press Return to send it.",
                        ] {
                            transcript.advance(sentence: sentence, revealedCharacterCount: sentence.count)
                        }
                        return transcript
                    }())
                    CompanionStatusPillView(statusPillPhase: .acting(summary: "step 2 of 15 · clicking Share"), audioPowerLevel: 0)
                }
                .padding(30),
                named: "status-pill",
                size: NSSize(width: 760, height: 560),
                appearanceName: appearanceName
            )
        }
    }

    /// The Elf's pen over a white page, a dark page and an orange one: every
    /// mark must stay readable on all three.
    @Test(.enabled(if: VisualSnapshotTests.snapshotDirectory != nil))
    func elfPenOnDifferentBackgrounds() async throws {
        // AppKit global coordinates, y up: a 700 × 420 "screen" at the origin.
        let screenFrame = CGRect(x: 0, y: 0, width: 700, height: 420)
        let pointer = PlacedPointer(
            appKitGlobalPoint: CGPoint(x: 120, y: 330),
            displayFrame: screenFrame,
            label: "Share",
            highlightedElementFrame: CGRect(x: 90, y: 315, width: 70, height: 26)
        )
        let annotations = [
            PlacedAnnotation(shape: .circle(center: CGPoint(x: 420, y: 320), radius: 40), label: "this one", displayFrame: screenFrame),
            PlacedAnnotation(shape: .highlight(frame: CGRect(x: 80, y: 170, width: 220, height: 50)), label: nil, displayFrame: screenFrame),
            PlacedAnnotation(shape: .arrow(tail: CGPoint(x: 560, y: 120), head: CGPoint(x: 460, y: 200)), label: nil, displayFrame: screenFrame),
            PlacedAnnotation(shape: .underline(start: CGPoint(x: 80, y: 120), end: CGPoint(x: 300, y: 120)), label: nil, displayFrame: screenFrame),
            PlacedAnnotation(shape: .note(anchor: CGPoint(x: 380, y: 100), text: "Pick Copy link, then paste it in the chat."), label: nil, displayFrame: screenFrame),
        ]
        let backgrounds: [(String, Color)] = [("white", .white), ("dark", Color(hex: "#111418")), ("orange", Color(hex: "#F97316"))]
        for (backgroundName, backgroundColor) in backgrounds {
            try await writeSnapshot(
                of: ZStack(alignment: .topLeading) {
                    backgroundColor
                    ForEach(annotations) { annotation in
                        ScreenAnnotationShapeView(placedAnnotation: annotation, screenFrame: screenFrame, animatesAppearance: false)
                    }
                    PointerAtTargetView(placedPointer: pointer, screenFrame: screenFrame, animatesAppearance: false)
                },
                named: "elf-pen-on-\(backgroundName)",
                size: NSSize(width: 700, height: 420),
                appearanceName: .aqua
            )
        }
    }

    /// The status pill and the captions over a white page, Igloo Blue, orange and a dark page: night must
    /// read on all four, and nothing but the person's own ink may be blue on their screen.
    @Test(.enabled(if: VisualSnapshotTests.snapshotDirectory != nil))
    func statusPillOnDifferentBackgrounds() async throws {
        var captionTranscript = LiveCaptionTranscript()
        captionTranscript.advance(sentence: "Open the Share menu in the top right of the window.", revealedCharacterCount: 52)
        let backgrounds: [(String, Color)] = [
            ("white", .white), ("blue", Color(hex: "#0D66DA")), ("orange", Color(hex: "#F97316")), ("dark", Color(hex: "#111418")),
        ]
        for (backgroundName, backgroundColor) in backgrounds {
            try await writeSnapshot(
                of: VStack(spacing: 12) {
                    CompanionStatusPillView(statusPillPhase: .listening, audioPowerLevel: 0.6, heardText: "open the share menu")
                    CompanionStatusPillView(statusPillPhase: .hint("Turn this one on, then you're done."), audioPowerLevel: 0)
                    CompanionStatusPillView(statusPillPhase: .acting(summary: "step 2 of 15 · clicking Share"), audioPowerLevel: 0)
                    LiveCaptionPanel(transcript: captionTranscript)
                }
                .padding(30)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(backgroundColor),
                named: "status-pill-on-\(backgroundName)",
                size: NSSize(width: 720, height: 400),
                appearanceName: .aqua
            )
        }
    }

    /// Every shared control in one picture: the button kinds, fields, badges on the page and on a
    /// quiet panel, keycaps, a fact list and tooltips, on the page, on night and on blue. (Keyboard
    /// focus can't be shown offscreen, so no focus ring appears.)
    @Test(.enabled(if: VisualSnapshotTests.snapshotDirectory != nil))
    func sharedControls() async throws {
        struct SharedControlsGallery: View {
            @State private var fieldText = "Quiet"
            @State private var emptyText = ""
            @State private var secretText = "sk-sample"

            var body: some View {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 8) {
                            Button("Primary") {}.dsPrimaryButtonStyle()
                            Button("Secondary") {}.dsSecondaryButtonStyle()
                            Button("Ghost") {}.dsGhostButtonStyle()
                            Button("Danger") {}.dsDangerButtonStyle()
                            Button("Delete all…") {}.dsDestructiveSecondaryButtonStyle()
                            Button("Disabled") {}.dsPrimaryButtonStyle().disabled(true)
                            Button("Small") {}.dsSecondaryButtonStyle(size: .small)
                            Button(action: {}) { Image(systemName: "xmark") }.dsIconButtonStyle(tooltip: "Close")
                        }
                        HStack(alignment: .top, spacing: 16) {
                            DSTextField(label: "Name", example: "Juniper", text: $emptyText)
                            DSTextField(label: "Prominent", example: "Search chats", text: $fieldText, isProminent: true)
                            DSTextField(label: "With an error", example: "https://", text: $emptyText, errorMessage: "Use a full web address.")
                            SecureField("Key", text: $secretText, prompt: DS.fieldPrompt(nil)).dsFieldChrome().frame(width: 180)
                        }
                        HStack(spacing: 8) {
                            ForEach([("Waiting", DSStatusTone.neutral), ("Running", .info), ("Done", .success),
                                     ("Needs you", .warning), ("Failed", .danger), ("Skill", .violet)], id: \.0) { word, tone in
                                DSStatusBadge(text: word, tone: tone)
                            }
                        }
                        HStack(spacing: 8) {
                            Text("On a quiet panel").font(DS.Typography.body).foregroundColor(DS.Colors.textPrimary)
                            DSStatusBadge(text: "Waiting", tone: .neutral)
                            DSStatusBadge(text: "Running", tone: .info)
                            Spacer()
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous).fill(DS.Colors.surface2))
                        HStack(spacing: 6) {
                            DSKeycap("Control"); DSKeycap("Option"); DSKeycap("Esc"); DSKeycap("esc"); DSKeycap("⌘[")
                        }
                        DSFactList(facts: ["Runs on your Mac", "Your keys stay in the Keychain", "Nothing leaves unless you ask"])
                        HStack(alignment: .top, spacing: 16) {
                            DSTooltipLabel(text: "Close")
                            DSTooltipLabel(text: "Stops the reply, clears the pointer and anything drawn, and returns the shortcut to listening")
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DS.Colors.background)

                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 8) {
                            Button("Inverted") {}.dsInvertedButtonStyle()
                            Button("Inverted outline") {}.dsInvertedOutlineButtonStyle()
                            DSKeycap("Esc", isOnNight: true)
                            DSFactList(facts: ["On night"], textColor: DS.Colors.textOnNight)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DS.Colors.night)

                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 8) {
                            Button("Inverted") {}.dsInvertedButtonStyle()
                            Button("Inverted outline") {}.dsInvertedOutlineButtonStyle()
                            Button("Disabled") {}.dsInvertedOutlineButtonStyle().disabled(true)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DS.Colors.welcomeGroundTop)
                }
            }
        }

        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            try await writeSnapshot(
                of: SharedControlsGallery(),
                named: "shared-controls",
                size: NSSize(width: 1000, height: 640),
                appearanceName: appearanceName
            )
        }
    }

    /// The sheets and rows that hold text fields: the add-model sheet at each step, the add-a-schedule form (its
    /// multi-line field), the new-Elf sheet, the voice chooser and the private-websites editor. A throwaway
    /// roster, throwaway defaults and a runner that never starts, so nothing real is touched.
    @Test(.enabled(if: VisualSnapshotTests.snapshotDirectory != nil))
    func sheetsWithTextFields() async throws {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-elfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: elfsDirectory) }
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        let juniper = try elfManager.createElf(identity: .init(name: "Juniper"))
        let elfTaskScheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in nil })
        let notificationPoster = SilentNotificationPoster()
        let elfScheduleRunner = ElfScheduleRunner(
            elfManager: elfManager,
            elfTaskScheduler: elfTaskScheduler,
            firing: LiveElfScheduleFiring(
                elfManager: elfManager,
                elfTaskScheduler: elfTaskScheduler,
                notificationPoster: notificationPoster,
                presentReminder: { _ in }
            ),
            notificationPoster: notificationPoster,
            sleeper: { _ in },
            workspaceNotificationCenter: NotificationCenter()
        )
        let privateWebsitesSuiteName = "snapshot-private-websites-\(UUID().uuidString)"
        let privateWebsitesDefaults = UserDefaults(suiteName: privateWebsitesSuiteName)!
        defer { privateWebsitesDefaults.removePersistentDomain(forName: privateWebsitesSuiteName) }
        let privateWebsiteList = PrivateWebsiteList(userDefaults: privateWebsitesDefaults)
        privateWebsiteList.addPrivateWebsite("mybank.com")

        let providerConfigurationStore = ProviderConfigurationStore()
        func addModelSheet(_ initialDraft: AddLanguageModelDraft) -> some View {
            AddLanguageModelSheet(
                store: providerConfigurationStore,
                initialDraft: initialDraft,
                onChooseChatGPTPlan: {},
                onChooseOllamaDownloads: {},
                onClose: {}
            )
        }
        var pickModelDraft = AddLanguageModelDraft.addingCustomAddress(typedAddress: "http://localhost:1234/v1")
        pickModelDraft.applyDetectedModels(
            ["gemma-3-12b", "gemma-3-27b", "llama-3.3-70b", "llama-3.2-3b", "mistral-small-24b", "qwen-3-32b", "qwen-3-8b", "phi-4", "deepseek-r1-14b"],
            workingBaseURL: "http://localhost:1234/v1"
        )

        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            try await writeSnapshot(
                of: addModelSheet(.choosing()), named: "sheet-add-model-choose",
                size: NSSize(width: 560, height: 560), appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: addModelSheet(.addingCustomAddress()), named: "sheet-add-model-connect",
                size: NSSize(width: 560, height: 320), appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: addModelSheet(pickModelDraft), named: "sheet-add-model-pick",
                size: NSSize(width: 560, height: 560), appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: ElfScheduleAddSheet(
                    elfIdentifier: juniper.id, elfName: "Juniper", elfHome: juniper.home, elfScheduleRunner: elfScheduleRunner
                ),
                named: "sheet-add-schedule", size: NSSize(width: 460, height: 560), appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: NewElfSheet(elfManager: elfManager, onCreated: { _ in }), named: "sheet-new-elf",
                size: NSSize(width: 460, height: 300), appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: SystemVoiceChooserSheet(selectedVoiceIdentifier: .constant(""), elfName: "Juniper"), named: "sheet-voice-chooser",
                size: NSSize(width: 520, height: 580), appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: PrivateWebsiteListEditor(privateWebsiteList: privateWebsiteList, hasAccessibilityPermission: true)
                    .padding(24)
                    .background(DS.Colors.background),
                named: "private-websites-editor", size: NSSize(width: 640, height: 360), appearanceName: appearanceName
            )
            // Without Accessibility the guard can't read a browser's site, and says so under its switch.
            try await writeSnapshot(
                of: PrivateWebsiteListEditor(privateWebsiteList: privateWebsiteList, hasAccessibilityPermission: false)
                    .padding(24)
                    .background(DS.Colors.background),
                named: "private-websites-editor-without-accessibility", size: NSSize(width: 640, height: 420),
                appearanceName: appearanceName
            )
            // Privacy and permissions' last two sections, empty, at the page's column width: what each empty row says.
            try await writeSnapshot(
                of: VStack(alignment: .leading, spacing: 0) {
                    SettingsSection(title: "Action log") {
                        ComputerUseAuditLogSettingsSection(computerUseAuditLog: ComputerUseAuditLog.shared)
                    }
                    SettingsSection(title: "Run traces") {
                        RunTraceStorageSettingsSection(runTraceStore: ComputerUseRunTraceStore.shared)
                    }
                }
                .padding(24)
                .background(DS.Colors.background),
                named: "privacy-action-log-and-run-traces", size: NSSize(width: 712, height: 380), appearanceName: appearanceName
            )
            // The sidebar's full chat list, which has the search field above it.
            try await writeSnapshot(
                of: ChatConversationSidebarList(
                    viewModel: CompanionManager.shared.textChatViewModel,
                    isExpanded: .constant(true),
                    isChatShowing: true,
                    isShowingAllChats: true,
                    onShowAllChats: {},
                    onShowFewerChats: {},
                    onShowChat: {}
                )
                .frame(width: 240)
                .background(DS.Colors.sidebar),
                named: "sidebar-all-chats", size: NSSize(width: 240, height: 200), appearanceName: appearanceName
            )
        }
    }

    /// The Scheduled card with a reminder, a task and a paused task: each row carries a kind badge
    /// (and "Paused"), so this is where badges sit beside a title and a switch. A throwaway roster
    /// and a runner that never starts, so nothing real is touched and nothing fires.
    @Test(.enabled(if: VisualSnapshotTests.snapshotDirectory != nil))
    func scheduledRows() async throws {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-elfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: elfsDirectory) }
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        let juniper = try elfManager.createElf(identity: .init(name: "Juniper"))
        let elfTaskScheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in nil })
        let notificationPoster = SilentNotificationPoster()
        let elfScheduleRunner = ElfScheduleRunner(
            elfManager: elfManager,
            elfTaskScheduler: elfTaskScheduler,
            firing: LiveElfScheduleFiring(
                elfManager: elfManager,
                elfTaskScheduler: elfTaskScheduler,
                notificationPoster: notificationPoster,
                presentReminder: { _ in }
            ),
            notificationPoster: notificationPoster,
            sleeper: { _ in },
            workspaceNotificationCenter: NotificationCenter()
        )
        let timeZoneIdentifier = TimeZone.current.identifier
        try elfScheduleRunner.add(ElfSchedule(
            elfIdentifier: juniper.id, title: "Stretch break", instruction: "Stand up and stretch",
            kind: .reminder(text: "Stand up and stretch"), timing: .weekdays(hour: 15, minute: 0), timeZoneIdentifier: timeZoneIdentifier
        ))
        try elfScheduleRunner.add(ElfSchedule(
            elfIdentifier: juniper.id, title: "Morning summary", instruction: "Summarise my unread email",
            kind: .task, timing: .daily(hour: 8, minute: 30), timeZoneIdentifier: timeZoneIdentifier
        ))
        try elfScheduleRunner.add(ElfSchedule(
            elfIdentifier: juniper.id, title: "Weekly review", instruction: "Write up the week",
            kind: .task, timing: .weekly(weekday: 6, hour: 16, minute: 0), timeZoneIdentifier: timeZoneIdentifier, isPaused: true
        ))
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            try await writeSnapshot(
                of: ElfSchedulesSection(
                    elfIdentifier: juniper.id,
                    elfName: "Juniper",
                    elfHome: juniper.home,
                    elfScheduleRunner: elfScheduleRunner,
                    elfTaskScheduler: elfTaskScheduler,
                    onOpenGeneralSettings: {}
                )
                .padding(24)
                .background(DS.Colors.background),
                named: "scheduled-rows",
                size: NSSize(width: 640, height: 600),
                appearanceName: appearanceName
            )
        }
    }

    /// The main Elf's page, a side Elf's Work view (with its files) and the
    /// settings sheet, with a side Elf and a few files set up in the test
    /// host's throwaway roster.
    /// The real window, title bar included: the window buttons over the
    /// sidebar's top band, no grey strip, the chat title beside them.
    @Test(.enabled(if: VisualSnapshotTests.snapshotDirectory != nil))
    func mainWindowTitleBar() async throws {
        guard let snapshotDirectory = Self.snapshotDirectory else { return }
        try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            // MainAppView's own minimum height is 600, so a shorter window would cut its content off.
            let windowSize = NSSize(width: 1100, height: 600)
            let titledWindow = SnapshotWindowKeepingItsSize(
                contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: windowSize),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            titledWindow.keptFrameSize = titledWindow.frame.size
            MainWindowPresenter.applyContentTitleBar(to: titledWindow)
            titledWindow.appearance = NSAppearance(named: appearanceName)
            let hostingView = NSHostingView(rootView: MainAppView(
                companionManager: CompanionManager.shared,
                initialSection: .chat,
                showsPagesBeforeSetupForSnapshots: true
            ))
            hostingView.safeAreaRegions = []
            titledWindow.contentView = hostingView
            titledWindow.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(700))
            // The theme frame holds the title bar's buttons as well as the content.
            let windowFrameView = try #require(titledWindow.contentView?.superview)
            windowFrameView.layoutSubtreeIfNeeded()
            let bitmap = try #require(windowFrameView.bitmapImageRepForCachingDisplay(in: windowFrameView.bounds))
            windowFrameView.cacheDisplay(in: windowFrameView.bounds, to: bitmap)
            let pngData = try #require(bitmap.representation(using: .png, properties: [:]))
            let appearanceSuffix = appearanceName == .darkAqua ? "dark" : "light"
            try pngData.write(to: snapshotDirectory.appendingPathComponent("main-window-title-bar-\(appearanceSuffix).png"))
            titledWindow.orderOut(nil)
        }
    }

    @Test(.enabled(if: VisualSnapshotTests.snapshotDirectory != nil))
    func elfPages() async throws {
        let companionManager = CompanionManager.shared
        let elfManager = companionManager.elfManager
        let sideElf = try elfManager.elf(withIdentifier: "wren")
            ?? elfManager.createElf(identity: .init(name: "Wren", description: "Looks things up and comes back with sources."))
        try FileManager.default.createDirectory(at: sideElf.home.filesDirectory.appendingPathComponent("research"), withIntermediateDirectories: true)
        try Data("# Flights to Lisbon\n".utf8).write(to: sideElf.home.filesDirectory.appendingPathComponent("research/lisbon-flights.md"))
        try Data("notes".utf8).write(to: sideElf.home.filesDirectory.appendingPathComponent("notes.md"))
        try elfManager.mainElf.home.writeUserNotes("""
        # user
        ## About you
        - builds a Mac app called elfhub
        - prefers short answers
        ## What we've talked about
        - 2026-11-16: renaming files in Finder
        """)

        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            try await writeSnapshot(
                of: MainAppView(companionManager: companionManager, initialSection: .elf(ElfManager.mainElfIdentifier), showsPagesBeforeSetupForSnapshots: true),
                named: "main-elf-captain",
                size: NSSize(width: 1100, height: 900),
                appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: ElfHubPage(
                    companionManager: companionManager,
                    elfIdentifier: sideElf.id,
                    selectedTab: .constant(.work),
                    onOpenElf: { _ in },
                    onOpenSettings: {},
                    onStartNewChat: {}
                ),
                named: "side-elf-work",
                size: NSSize(width: 860, height: 760),
                appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: ElfSettingsSheet(
                    companionManager: companionManager,
                    elfIdentifier: sideElf.id,
                    onOpenModelSettings: {},
                    onElfDeleted: {}
                ),
                named: "elf-settings-sheet",
                size: NSSize(width: 760, height: 680),
                appearanceName: appearanceName
            )
            // Settings › Usage and limits on made-up usage, in the Settings column's width and button style.
            try await writeSnapshot(
                of: Self.usagePageForSnapshot(
                    usageLedger: Self.sampleUsageLedger(),
                    speechUsageLedger: Self.sampleSpeechUsageLedger(),
                    spendLimitStore: Self.sampleSpendLimitStore(),
                    height: 1900
                ),
                named: "usage-and-cost",
                size: NSSize(width: 720, height: 1900),
                appearanceName: appearanceName
            )
            // Another period: its total beside the picker, and the limited card says which figure is which.
            try await writeSnapshot(
                of: Self.usagePageForSnapshot(
                    usageLedger: Self.sampleUsageLedger(),
                    speechUsageLedger: Self.sampleSpeechUsageLedger(),
                    spendLimitStore: Self.sampleSpendLimitStore(selectedPeriod: .lastSevenDays),
                    height: 1900
                ),
                named: "usage-and-cost-last-7-days",
                size: NSSize(width: 720, height: 1900),
                appearanceName: appearanceName
            )
            // Some of this month unreadable while a usage file couldn't be copied aside: "at least", no meter, the
            // banner (a total limit is set, so requests are stopped) and the note that nothing is being saved.
            try await writeSnapshot(
                of: Self.usagePageForSnapshot(
                    usageLedger: Self.sampleUsageLedger(isSavingSuspended: true),
                    speechUsageLedger: Self.sampleSpeechUsageLedger(),
                    spendLimitStore: Self.sampleSpendLimitStore(totalLimitDollars: 50),
                    height: 900
                ),
                named: "usage-and-cost-unreadable",
                size: NSSize(width: 720, height: 900),
                appearanceName: appearanceName
            )
            // The chart's hover readout on yesterday's bar, which hover alone would show.
            let sampleChartModel = try #require(UsagePageModel.build(
                languageModelEntries: Self.sampleUsageLedger().entries,
                speechEntries: Self.sampleSpeechUsageLedger().entries,
                period: .thisMonth,
                today: Date(),
                calendar: .current,
                limits: SpendLimits(dollarsByProviderStorageKey: [:], totalDollars: nil),
                providerStorageKeysMarkedFree: [],
                languageModelUserPrices: [:],
                speechServiceUserPrices: [:],
                isMonthSpendUnknown: false,
                locale: .current
            ).chart)
            try await writeSnapshot(
                of: UsageSpendChart(
                    chartModel: sampleChartModel,
                    periodDayRange: UsagePeriod.thisMonth.dayRange(today: Date(), calendar: .current),
                    today: Date(),
                    calendar: .current,
                    initiallySelectedDate: Self.sampleDate(daysAgo: 1)
                )
                .dsCard()
                .padding(28)
                .frame(width: 720, alignment: .topLeading)
                .background(DS.Colors.background),
                named: "usage-chart-readout",
                size: NSSize(width: 720, height: 340),
                appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: SupportSheet(),
                named: "support-sheet-shipped",
                size: NSSize(width: 520, height: 760),
                appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: SupportSheet(
                    supportLinks: SupportLinks(
                        gitHubNewIssueURL: SupportLinks.published.gitHubNewIssueURL,
                        websiteReportURL: URL(string: "https://example.com/report"),
                        discordInviteURL: SupportLinks.published.discordInviteURL,
                        supportEmailAddress: SupportLinks.published.supportEmailAddress
                    ),
                    supportDiagnostics: SupportDiagnostics(appVersion: "0.0.2", appBuildNumber: "14", macOSVersion: "26.1.0")
                ),
                named: "support-sheet",
                size: NSSize(width: 520, height: 900),
                appearanceName: appearanceName
            )
        }
    }

    /// The "Screen agent" card under a reply, folded and open: a sub-task
    /// that reported back with findings, and one still running.
    @Test(.enabled(if: VisualSnapshotTests.snapshotDirectory != nil))
    func screenAgentRunCard() async throws {
        var reportedSubtask = SavedScreenAgentSubtask(
            task: "open System Settings and go to Appearance",
            contextFromElf: "the user wants dark mode on",
            doneWhen: "the Appearance pane is showing",
            modelName: "Claude · claude-opus-5-5",
            startedAt: Date(timeIntervalSince1970: 1_000)
        )
        reportedSubtask.status = "done"
        reportedSubtask.update = "Appearance is open in System Settings."
        reportedSubtask.findings = "Current setting: Light. Options: Light, Dark, Auto."
        // The lines the record keeps, built the way a run builds them.
        reportedSubtask.steps = [
            ComputerUseStepReceipt(actionDescription: "open the app “System Settings”").recordLine(repeatCount: 1),
            ComputerUseStepReceipt(actionDescription: "click “Appearance”", targetRoleName: "row", applicationName: "System Settings").recordLine(repeatCount: 1),
        ]
        reportedSubtask.ending = .reported
        reportedSubtask.stepsTaken = 2
        reportedSubtask.activeSeconds = 6.4
        reportedSubtask.approvalsAsked = 1
        reportedSubtask.finishedAt = Date(timeIntervalSince1970: 1_020)
        // Its trace is kept (in a throwaway store), so it offers "Replay".
        reportedSubtask.hasTrace = true
        let runTraceStore = ComputerUseRunTraceStore(
            rootFolderURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("elfhub-snapshot-card-traces-\(UUID().uuidString)", isDirectory: true)
        )
        defer { try? FileManager.default.removeItem(at: runTraceStore.rootFolderURL) }
        try runTraceStore.writeTrace(ComputerUseRunTrace(
            id: reportedSubtask.id,
            elfName: "elf",
            modelName: reportedSubtask.modelName,
            subtaskTask: reportedSubtask.task,
            startedAt: reportedSubtask.startedAt,
            displayWidthInPoints: 1440,
            displayHeightInPoints: 900,
            screenshotWidthInPixels: 1280,
            screenshotHeightInPixels: 800
        ))
        var runningSubtask = SavedScreenAgentSubtask(
            task: "choose Dark",
            modelName: "Claude · claude-opus-5-5",
            startedAt: Date(timeIntervalSince1970: 1_030)
        )
        runningSubtask.steps = [
            ComputerUseStepReceipt(actionDescription: "click “Dark”", targetRoleName: "radio button", applicationName: "System Settings").recordLine(repeatCount: 1),
        ]
        runningSubtask.stepsTaken = 1
        runningSubtask.activeSeconds = 2.1
        runningSubtask.waitedSeconds = 65
        let run = SavedScreenAgentRun(
            stepsAllowed: 15,
            activeSecondsAllowed: 180,
            waitSecondsAllowed: 1_800,
            startedAt: Date(timeIntervalSince1970: 990),
            subtasks: [reportedSubtask, runningSubtask]
        )
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            for startsExpanded in [false, true] {
                try await writeSnapshot(
                    of: ScreenAgentRunCard(run: run, isLive: true, startsExpanded: startsExpanded, runTraceStore: runTraceStore)
                        .padding(20)
                        .frame(width: 600, alignment: .topLeading)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .background(DS.Colors.surface1),
                    named: startsExpanded ? "screen-agent-card-expanded" : "screen-agent-card-collapsed",
                    size: NSSize(width: 600, height: startsExpanded ? 560 : 80),
                    appearanceName: appearanceName
                )
            }
        }
    }

    /// A run trace's replay on a click step and on a drag step (each with
    /// its marker), and Settings' list of replays — from a throwaway store
    /// with made-up screens.
    @Test(.enabled(if: VisualSnapshotTests.snapshotDirectory != nil))
    func computerUseRunReplay() async throws {
        let runTraceStore = ComputerUseRunTraceStore(
            rootFolderURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("elfhub-snapshot-run-traces-\(UUID().uuidString)", isDirectory: true)
        )
        defer { try? FileManager.default.removeItem(at: runTraceStore.rootFolderURL) }
        let traceIdentifier = UUID()
        let screenshotSize = CGSize(width: 1280, height: 800)
        try runTraceStore.writeFrame(
            try Self.sampleScreenJPEG(size: screenshotSize, selectsAppearance: false, sliderPosition: 0.25),
            named: "001-before.jpg",
            inTraceWithIdentifier: traceIdentifier
        )
        try runTraceStore.writeFrame(
            try Self.sampleScreenJPEG(size: screenshotSize, selectsAppearance: true, sliderPosition: 0.25),
            named: "001-after.jpg",
            inTraceWithIdentifier: traceIdentifier
        )
        try runTraceStore.writeFrame(
            try Self.sampleScreenJPEG(size: screenshotSize, selectsAppearance: true, sliderPosition: 0.7),
            named: "002-after.jpg",
            inTraceWithIdentifier: traceIdentifier
        )
        var trace = ComputerUseRunTrace(
            id: traceIdentifier,
            elfName: "elf",
            modelName: "Claude · claude-opus-5-5",
            subtaskTask: "open System Settings and make the text a little bigger",
            startedAt: Date(timeIntervalSince1970: 1_790_000_000),
            displayWidthInPoints: 1440,
            displayHeightInPoints: 900,
            displayScaleFactor: 2,
            screenshotWidthInPixels: Int(screenshotSize.width),
            screenshotHeightInPixels: Int(screenshotSize.height)
        )
        trace.steps = [
            ComputerUseRunTraceStep(
                index: 1, round: 1, time: trace.startedAt, kind: .click,
                recordLine: "click “Appearance” (row) in System Settings", outcome: .performed,
                targetScreenshotPixel: CGPoint(x: 150, y: 270),
                beforeImageFileName: "001-before.jpg", afterImageFileName: "001-after.jpg",
                modelText: "Appearance is in the sidebar; I'll open it."
            ),
            ComputerUseRunTraceStep(
                index: 2, round: 2, time: trace.startedAt.addingTimeInterval(4), kind: .drag,
                recordLine: "drag “Text size” (slider) in System Settings", outcome: .performed,
                targetScreenshotPixel: CGPoint(x: 640, y: 420), dragEndScreenshotPixel: CGPoint(x: 856, y: 420),
                beforeImageFileName: "001-after.jpg", afterImageFileName: "002-after.jpg"
            ),
            ComputerUseRunTraceStep(
                index: 3, round: 3, time: trace.startedAt.addingTimeInterval(8), kind: .type,
                recordLine: "type 12 characters (text field) in System Settings", outcome: .performed,
                typedCharacterCount: 12,
                beforeImageFileName: "002-after.jpg", afterImageFileName: "002-after.jpg"
            ),
            ComputerUseRunTraceStep(
                index: 4, round: 4, time: trace.startedAt.addingTimeInterval(12), kind: .wait,
                recordLine: "wait 30 seconds", outcome: .usersStep,
                outcomeReason: ComputerUseScreenUnavailability.screenLocked.reason,
                secondsWaited: 9, beforeImageFileName: "002-after.jpg"
            ),
        ]
        trace.ending = .usersStep
        trace.endingReason = ComputerUseScreenUnavailability.screenLocked.reason
        trace.finishedAt = trace.startedAt.addingTimeInterval(21)
        try runTraceStore.writeTrace(trace)

        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            try await writeSnapshot(
                of: ComputerUseRunReplayView(trace: trace, runTraceStore: runTraceStore, initialStepIndex: 0),
                named: "run-replay-click",
                size: NSSize(width: 1100, height: 720),
                appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: ComputerUseRunReplayView(trace: trace, runTraceStore: runTraceStore, initialStepIndex: 1),
                named: "run-replay-drag",
                size: NSSize(width: 1100, height: 720),
                appearanceName: appearanceName
            )
            try await writeSnapshot(
                of: ComputerUseRunTraceListSheet(runTraceStore: runTraceStore),
                named: "run-trace-list",
                size: NSSize(width: 680, height: 440),
                appearanceName: appearanceName
            )
        }
    }

    /// A made-up System Settings window: a sidebar with "Appearance" (picked
    /// or not) and a "Text size" slider at `sliderPosition` (0…1).
    private static func sampleScreenJPEG(size: CGSize, selectsAppearance: Bool, sliderPosition: CGFloat) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let graphicsContext = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphicsContext
        // Screenshot pixels run top-down; AppKit draws bottom-up.
        func fill(_ topLeftRect: CGRect, _ color: NSColor, cornerRadius: CGFloat = 0) {
            color.setFill()
            let bottomUpRect = CGRect(x: topLeftRect.minX, y: size.height - topLeftRect.maxY, width: topLeftRect.width, height: topLeftRect.height)
            NSBezierPath(roundedRect: bottomUpRect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
        func write(_ text: String, at topLeftPoint: CGPoint, fontSize: CGFloat, color: NSColor = .black) {
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: color]
            (text as NSString).draw(at: CGPoint(x: topLeftPoint.x, y: size.height - topLeftPoint.y - fontSize * 1.2), withAttributes: attributes)
        }
        fill(CGRect(origin: .zero, size: size), NSColor(calibratedRed: 0.36, green: 0.52, blue: 0.72, alpha: 1))
        fill(CGRect(x: 0, y: 0, width: size.width, height: 30), NSColor(white: 0.95, alpha: 1))
        fill(CGRect(x: 60, y: 90, width: 1160, height: 650), .white, cornerRadius: 14)
        fill(CGRect(x: 60, y: 90, width: 260, height: 650), NSColor(white: 0.93, alpha: 1), cornerRadius: 14)
        for (rowIndex, rowTitle) in ["Wi-Fi", "Bluetooth", "Network", "Appearance", "Accessibility", "Displays"].enumerated() {
            let rowTop = CGFloat(140 + rowIndex * 40)
            let isSelectedRow = rowTitle == "Appearance" && selectsAppearance
            if isSelectedRow {
                fill(CGRect(x: 76, y: rowTop - 6, width: 228, height: 32), NSColor(calibratedRed: 0.2, green: 0.45, blue: 0.9, alpha: 1), cornerRadius: 6)
            }
            write(rowTitle, at: CGPoint(x: 96, y: rowTop), fontSize: 15, color: isSelectedRow ? .white : .black)
        }
        write(selectsAppearance ? "Appearance" : "Wi-Fi", at: CGPoint(x: 360, y: 120), fontSize: 26)
        if selectsAppearance {
            write("Text size", at: CGPoint(x: 360, y: 410), fontSize: 15)
            fill(CGRect(x: 520, y: 417, width: 480, height: 6), NSColor(white: 0.8, alpha: 1), cornerRadius: 3)
            fill(CGRect(x: 520 + 480 * sliderPosition - 12, y: 408, width: 24, height: 24), NSColor(white: 0.85, alpha: 1), cornerRadius: 12)
            write("Name", at: CGPoint(x: 360, y: 480), fontSize: 15)
            fill(CGRect(x: 520, y: 474, width: 300, height: 30), NSColor(white: 0.96, alpha: 1), cornerRadius: 6)
        }
        NSGraphicsContext.restoreGraphicsState()
        return try #require(bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]))
    }

    /// A day this many days before now, so the sample usage spreads over the chart's days.
    private static func sampleDate(daysAgo: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
    }

    /// A ledger with a few weeks of made-up usage, for the Usage and limits page.
    /// Settings › Usage and limits in the Settings column's width and button style.
    private static func usagePageForSnapshot(
        usageLedger: LanguageModelUsageLedger,
        speechUsageLedger: SpeechServiceUsageLedger,
        spendLimitStore: SpendLimitStore,
        height: CGFloat
    ) -> some View {
        UsageAndLimitsPage(usageLedger: usageLedger, speechUsageLedger: speechUsageLedger, spendLimitStore: spendLimitStore)
            .environment(\.usesSettingsListStyle, true)
            .buttonStyle(DSButtonStyle(kind: .secondary, size: .small))
            .tint(DS.Colors.controlTint)
            .padding(28)
            // Its top in view, however tall the page is: a taller page runs on past the snapshot's bottom.
            .frame(width: 720, height: height, alignment: .top)
            .clipped()
            .background(DS.Colors.background)
    }

    /// `isSavingSuspended`: the folder holds a usage file that isn't usage and can't be copied aside, so the ledger
    /// keeps what's used in memory only and this month's spend is unknown.
    private static func sampleUsageLedger(isSavingSuspended: Bool = false) -> LanguageModelUsageLedger {
        let storageDirectoryURL = FileManager.default.temporaryDirectory.appendingPathComponent("elfhub-snapshot-usage-\(UUID().uuidString)")
        if isSavingSuspended {
            try? FileManager.default.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
            try? Data("not json".utf8).write(to: storageDirectoryURL.appendingPathComponent(LanguageModelUsageLedger.storageFileName))
        }
        let usageLedger = LanguageModelUsageLedger(
            storageDirectoryURL: storageDirectoryURL,
            setAsideCopier: { sourceURL, destinationURL in
                if isSavingSuspended { throw CocoaError(.fileWriteNoPermission) }
                try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
            }
        )
        let claudeConfiguration = ProviderConfiguration(
            kind: .anthropic, displayName: "Claude", baseURL: "https://api.anthropic.com", model: "claude-opus-5-5",
            supportsVision: true, presetIdentifier: "anthropic"
        )
        let groqConfiguration = ProviderConfiguration(
            kind: .openAICompatible, displayName: "Groq", baseURL: "https://api.groq.com/openai/v1", model: "llama-4-scout",
            supportsVision: false, presetIdentifier: "groq"
        )
        let ollamaConfiguration = ProviderConfiguration(
            kind: .openAICompatible, displayName: "Ollama", baseURL: "http://localhost:11434/v1", model: "qwen3-vl:8b",
            supportsVision: true, presetIdentifier: LocalModelServerPreset.ollama.rawValue
        )
        let openAIConfiguration = ProviderConfiguration(
            kind: .openAICompatible, displayName: "OpenAI", baseURL: "https://api.openai.com/v1", model: "gpt-5.4",
            supportsVision: true, presetIdentifier: "openai"
        )
        // A model behind a proxy on the user's network: no list price, so it can be given one or marked free.
        let homeServerConfiguration = ProviderConfiguration(
            kind: .openAICompatible, displayName: "Home server", baseURL: "http://192.168.1.20:8080/v1", model: "qwen3-32b",
            supportsVision: false, presetIdentifier: nil
        )
        for requestNumber in 0..<120 {
            usageLedger.record(
                usage: LanguageModelUsage(inputTokens: 1_800, outputTokens: 420, cacheReadInputTokens: 14_000, cacheCreationInputTokens: requestNumber % 5 == 0 ? 6_000 : 0),
                webSearchCount: 0,
                configuration: claudeConfiguration,
                category: requestNumber % 4 == 0 ? .screenWork : .chat,
                date: sampleDate(daysAgo: requestNumber % 12)
            )
        }
        for requestNumber in 0..<30 {
            usageLedger.record(
                usage: LanguageModelUsage(inputTokens: 12_000, outputTokens: 1_500),
                webSearchCount: 0,
                configuration: openAIConfiguration,
                category: requestNumber % 3 == 0 ? .backgroundTask : .chat,
                date: sampleDate(daysAgo: (requestNumber * 3) % 10)
            )
        }
        usageLedger.record(usage: LanguageModelUsage(inputTokens: 9_000, outputTokens: 2_200), webSearchCount: 2, configuration: claudeConfiguration, category: .backgroundTask)
        usageLedger.record(usage: LanguageModelUsage(inputTokens: 5_000, outputTokens: 900), webSearchCount: 0, configuration: claudeConfiguration, category: .memory)
        usageLedger.record(usage: LanguageModelUsage(inputTokens: 3_200, outputTokens: 600), webSearchCount: 0, configuration: groqConfiguration, category: .chat, date: sampleDate(daysAgo: 4))
        usageLedger.record(usage: LanguageModelUsage(inputTokens: 2_400, outputTokens: 500), webSearchCount: 0, configuration: ollamaConfiguration, category: .chat)
        // A stopped reply that sent no token counts, and a model with no price.
        usageLedger.record(usage: nil, webSearchCount: 0, configuration: openAIConfiguration, category: .chat, date: sampleDate(daysAgo: 1))
        usageLedger.record(usage: LanguageModelUsage(inputTokens: 40_000, outputTokens: 6_000), webSearchCount: 0, configuration: homeServerConfiguration, category: .chat, date: sampleDate(daysAgo: 2))
        return usageLedger
    }

    /// Speech-to-text and voice beside the models: OpenAI transcription and ElevenLabs' voice.
    private static func sampleSpeechUsageLedger() -> SpeechServiceUsageLedger {
        let speechUsageLedger = SpeechServiceUsageLedger(
            storageDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("elfhub-snapshot-speech-usage-\(UUID().uuidString)")
        )
        let transcriptionTarget = SpeechServiceUsageTarget.speechToTextEndpoint(baseURL: "https://api.openai.com/v1", modelName: "gpt-transcribe")
        let voiceTarget = SpeechServiceUsageTarget.voiceEndpoint(baseURL: "https://api.elevenlabs.io", modelName: "eleven_flash_v2_5")
        // A voice the price list doesn't have, on the provider with a limit: its card says the limit can't count it.
        if let unpricedVoiceTarget = SpeechServiceUsageTarget.voiceEndpoint(baseURL: "https://api.openai.com/v1", modelName: "gpt-4o-mini-tts") {
            speechUsageLedger.record(unpricedVoiceTarget.report(characters: 12_000), date: sampleDate(daysAgo: 2))
        }
        for sendNumber in 0..<24 {
            if let transcriptionTarget {
                speechUsageLedger.record(transcriptionTarget.report(audioSeconds: 45), date: sampleDate(daysAgo: sendNumber % 8))
            }
            if let voiceTarget {
                speechUsageLedger.record(voiceTarget.report(characters: 2_400), date: sampleDate(daysAgo: sendNumber % 6))
            }
        }
        return speechUsageLedger
    }

    /// A store on a throwaway suite with one limit: OpenAI at $2 a month, past 80% by mid-month. The page reads its
    /// period from the same defaults.
    private static func sampleSpendLimitStore(selectedPeriod: UsagePeriod = .thisMonth, totalLimitDollars: Double? = nil) -> SpendLimitStore {
        let spendLimitStore = SpendLimitStore(userDefaults: UserDefaults(suiteName: "elfhub-tests-\(UUID().uuidString)") ?? UserDefaults())
        spendLimitStore.setLimit(2, for: .provider(.service(.openAI)))
        spendLimitStore.setLimit(totalLimitDollars, for: .total)
        spendLimitStore.userDefaults.set(selectedPeriod.rawValue, forKey: UsageAndLimitsPage.selectedPeriodStorageKey)
        return spendLimitStore
    }
}

/// A window that keeps the size it was given, so the title bar snapshot is the same on every screen. In the test host the
/// hosting view resizes its window after each layout pass (`NSHostingView.windowDidLayout`), adding the toolbar's 66
/// points each time, and neither `sizingOptions` nor the window's content min and max sizes stop it: a plain window grew
/// until the screen's edge, about 1,025 points.
private final class SnapshotWindowKeepingItsSize: NSWindow {
    /// Nil while AppKit sets the window up; from then on every frame change keeps this size and moves only the origin.
    var keptFrameSize: NSSize?

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        guard let keptFrameSize else {
            super.setFrame(frameRect, display: flag)
            return
        }
        super.setFrame(NSRect(origin: frameRect.origin, size: keptFrameSize), display: flag)
    }
}
