//
//  GuidedTutorialPane.swift
//  elfhub
//
//  The tour's page in the main window (GuidedTutorialController runs it):
//  the list of four demos, the card of the one on screen, and — for the
//  demos that happen in a chat — the tour's own chat underneath, the real
//  chat with its consent, approval and spend-limit cards. Every card has
//  Leave tour (Esc); every demo has Skip; Next waits for the demo to work.
//

import SwiftUI

// MARK: - Tour Pane

struct GuidedTutorialPane: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var guidedTutorialController: GuidedTutorialController
    @ObservedObject var chatViewModel: TextChatViewModel
    var onSelectSection: (MainAppSection) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let readingColumnMaximumWidth: CGFloat = 720

    /// The tour's chat shows under the card while a chat demo is on screen.
    private var showsTheTourChat: Bool {
        guard case let .demo(currentDemo) = guidedTutorialController.phase else { return false }
        return currentDemo.usesTheTourChat
    }

    var body: some View {
        if showsTheTourChat {
            VStack(spacing: 0) {
                tourColumn
                    .padding(.horizontal, 28)
                    .padding(.top, 28)
                    .padding(.bottom, 16)
                    .frame(maxWidth: readingColumnMaximumWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .background(DS.Colors.background)
                Rectangle()
                    .fill(DS.Colors.borderSubtle)
                    .frame(height: 1)
                TextChatView(
                    viewModel: chatViewModel,
                    onOpenModelSettings: companionManager.isLanguageModelReady
                        ? nil
                        : { onSelectSection(.settings(.models)) },
                    headerIsInTitleBar: false,
                    // The tour's stream is its own: search would switch away from it.
                    showsStreamSearch: false
                )
            }
        } else {
            MainAppPage {
                tourColumn
            }
        }
    }

    private var tourColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            // A page title, like every other page's (MainAppPage).
            Text("Tour")
                .dsDisplayHeading(size: DS.Typography.DisplaySize.mainViewTitle)
                .foregroundColor(DS.Colors.textPrimary)

            // The natural voice chosen in onboarding may still be downloading.
            NaturalVoiceDownloadStatusRow(
                onDeviceVoiceModelStore: OnDeviceVoiceModelLayers.shared.store,
                onTryAgain: {
                    let naturalVoiceIdentifier = OnDeviceVoiceModelLayers.shared.store
                        .voiceIdentifier(forModelIdentifier: OnboardingNaturalVoice.modelIdentifier)
                        ?? OnboardingNaturalVoice.defaultVoiceIdentifier
                    companionManager.startNaturalVoiceDownload(voiceIdentifier: naturalVoiceIdentifier)
                }
            )

            switch guidedTutorialController.phase {
            case .introduction:
                introductionCard
            case let .demo(currentDemo):
                demoList
                demoCard(currentDemo)
            case .finished:
                demoList
                finishedCard
            }
        }
        // Never seen or focused; only its keyboard shortcut is used.
        .background { escapeLeavesTheTourShortcut }
    }

    // MARK: Cards

    private var introductionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardTitle(GuidedTourText.introductionTitle)
            cardText(GuidedTourText.introduction)
            if let tourConversationProblem = guidedTutorialController.tourConversationProblem {
                problemLine(tourConversationProblem)
            }
            HStack {
                leaveTourButton
                Spacer()
                Button(guidedTutorialController.progress.hasPassedIntroduction
                    ? String(localized: "Resume the tour", comment: "Tour: introduction button when a left tour is picked up again.")
                    : String(localized: "Start the tour", comment: "Tour: introduction button that starts the demos.")
                ) { guidedTutorialController.beginDemos() }
                    .dsPrimaryButtonStyle()
            }
        }
        .mainAppCard()
    }

    private func demoCard(_ currentDemo: GuidedTourDemo) -> some View {
        let availability = guidedTutorialController.availability(of: currentDemo)
        let isDone = guidedTutorialController.isCurrentDemoDone
        return VStack(alignment: .leading, spacing: 12) {
            cardTitle(currentDemo.title)

            if let examplePhrase = currentDemo.examplePhrase {
                // Shown for the user to say or type; never sent for them.
                Text("“\(examplePhrase)”")
                    .font(DS.Typography.interface(size: 13, weight: .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                    .textSelection(.enabled)
            }

            cardText(currentDemo.instruction(
                pushToTalkShortcutText: guidedTutorialController.pushToTalkShortcutText(),
                dictateKeyText: guidedTutorialController.dictateKeyText()
            ))

            if currentDemo == .dictation, availability == .ready {
                dictationField
            }

            switch availability {
            case .ready:
                if let backgroundTaskFailure = guidedTutorialController.backgroundTaskFailure {
                    problemLine(backgroundTaskFailure)
                } else {
                    demoStatusLine(isDone: isDone)
                }
            case let .notSetUp(reason, setUpIn):
                problemLine(reason)
                setUpLink(title: String(
                    localized: "Set up",
                    comment: "Tour: link to the Settings page that sets up a demo."
                ), settingsCategory: setUpIn)
            case let .atSpendLimit(reason):
                problemLine(reason)
                setUpLink(
                    title: String(localized: "Usage and limits", comment: "Tour: link to Settings › Usage and limits."),
                    settingsCategory: .usageAndLimits
                )
            }

            // Below the demo's text, never above its title: nothing sits
            // above a heading.
            Text("Demo \(demoNumber(of: currentDemo)) of \(GuidedTourDemo.allCases.count)")
                .font(DS.Typography.interface(size: 11, weight: .medium))
                .foregroundColor(DS.Colors.textTertiary)

            HStack {
                leaveTourButton
                Spacer()
                if availability == .ready {
                    if !isDone {
                        Button("Skip") { guidedTutorialController.skipCurrentDemo() }
                            .dsGhostButtonStyle()
                    }
                    if guidedTutorialController.backgroundTaskFailure != nil {
                        Button("Try again") { guidedTutorialController.tryTheBackgroundTaskAgain() }
                            .dsSecondaryButtonStyle()
                    }
                    wayOnButton(String(localized: "Next", comment: "Tour: moves on once the demo worked.")) {
                        guidedTutorialController.goToNextDemo()
                    }
                    .disabled(!isDone)
                } else {
                    // It can't run now, so skipping is the way on.
                    wayOnButton(String(localized: "Skip", comment: "Tour: passes over a demo that can't run now.")) {
                        guidedTutorialController.skipCurrentDemo()
                    }
                }
            }
        }
        .mainAppCard()
    }

    private var finishedCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardTitle(String(localized: "That's the tour.", comment: "Tour: title of the last card."))
            let pushToTalkShortcutText = companionManager.pushToTalkShortcutOption.displayText
            cardText(String(
                localized: "Hold \(pushToTalkShortcutText) anytime to talk, or use Chat. The tour's chat stays with your chats. You can take the tour again from Settings › General.",
                comment: "Tour: text of the last card; the push-to-talk shortcut."
            ))
            HStack {
                Spacer()
                Button("Close tour") { guidedTutorialController.finishTour() }
                    .dsPrimaryButtonStyle()
            }
        }
        .mainAppCard()
    }

    // MARK: Demo list

    /// Every demo with where it stands; one that wasn't set up says why and
    /// where to set it up, and can be tried once it is.
    private var demoList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(GuidedTourDemo.allCases) { demo in
                demoRow(demo)
            }
        }
        .mainAppCard()
    }

    private func demoRow(_ demo: GuidedTourDemo) -> some View {
        let outcome = guidedTutorialController.progress.outcomes[demo]
        let isCurrent = guidedTutorialController.currentDemo == demo
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: demoRowSymbol(outcome: outcome, isCurrent: isCurrent))
                .font(DS.Typography.interface(size: 12, weight: .medium))
                .foregroundColor(demoRowSymbolColor(outcome: outcome, isCurrent: isCurrent))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(demo.title)
                    .font(DS.Typography.interface(size: 13, weight: isCurrent ? .semibold : .medium))
                    .foregroundColor(DS.Colors.textPrimary)
                if outcome == .skipped {
                    Text("Skipped")
                        .font(DS.Typography.interface(size: 12))
                        .foregroundColor(DS.Colors.textTertiary)
                }
                if outcome == .notSetUp {
                    notSetUpDetail(demo)
                }
            }
            Spacer()
        }
    }

    @ViewBuilder
    private func notSetUpDetail(_ demo: GuidedTourDemo) -> some View {
        switch guidedTutorialController.availability(of: demo) {
        case let .notSetUp(reason, setUpIn):
            HStack(spacing: 8) {
                Text(reason)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textTertiary)
                setUpLink(title: String(
                    localized: "Set up",
                    comment: "Tour: link to the Settings page that sets up a demo."
                ), settingsCategory: setUpIn)
            }
        case .ready, .atSpendLimit:
            HStack(spacing: 8) {
                Text("Set up now.")
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.textTertiary)
                Button("Try it now") { guidedTutorialController.tryDemoAgain(demo) }
                    .dsGhostButtonStyle(size: .small)
            }
        }
    }

    private func demoRowSymbol(outcome: GuidedTourDemoOutcome?, isCurrent: Bool) -> String {
        switch outcome {
        case .done: return "checkmark.circle.fill"
        case .skipped: return "arrow.right.circle"
        case .notSetUp: return "exclamationmark.circle"
        case nil: return isCurrent ? "circle.inset.filled" : "circle"
        }
    }

    private func demoRowSymbolColor(outcome: GuidedTourDemoOutcome?, isCurrent: Bool) -> Color {
        switch outcome {
        case .done: return DS.Colors.success
        case .skipped, .notSetUp: return DS.Colors.textTertiary
        case nil: return isCurrent ? DS.Colors.accent : DS.Colors.textTertiary
        }
    }

    // MARK: Pieces

    /// The dictation demo's field: elfhub's own text view, so a take goes the
    /// Dictate key's in-app way. Its text stays in memory only.
    private var dictationField: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $guidedTutorialController.dictationFieldText)
                    .font(DS.Typography.interface(size: 14))
                    .foregroundColor(DS.Colors.textPrimary)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 90, maxHeight: 140)
                if guidedTutorialController.dictationFieldText.isEmpty {
                    // An example of what to say, never the field's name.
                    Text(verbatim: GuidedTourText.dictationFieldExample)
                        .foregroundColor(DSFieldChrome.promptColor)
                        .font(DS.Typography.interface(size: 14))
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .strokeBorder(DS.Colors.borderStrong, lineWidth: 1)
            )
            Text("Click the field, hold \(guidedTutorialController.dictateKeyText()) and say something.")
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func demoStatusLine(isDone: Bool) -> some View {
        HStack(spacing: 6) {
            if isDone {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(DS.Colors.success)
                Text("That worked.")
            } else {
                if GuidedTourMotion.showsSpinnerWhileWaiting(reduceMotion: reduceMotion) {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "ellipsis.circle")
                }
                Text("Waiting for you to try it…")
            }
        }
        .font(DS.Typography.interface(size: 12, weight: .medium))
        .foregroundColor(isDone ? DS.Colors.success : DS.Colors.textTertiary)
    }

    private func problemLine(_ problemText: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.circle")
            Text(problemText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(DS.Typography.interface(size: 12, weight: .medium))
        .foregroundColor(DS.Colors.warning)
    }

    private func setUpLink(title: String, settingsCategory: SettingsCategory) -> some View {
        Button(action: { onSelectSection(.settings(settingsCategory)) }) {
            HStack(spacing: 3) {
                Text(title)
                Image(systemName: "arrow.right")
                    .font(DS.Typography.interface(size: 10, weight: .semibold))
            }
            .font(DS.Typography.interface(size: 12, weight: .medium))
            .foregroundColor(DS.Colors.accentText)
        }
        .buttonStyle(.plain)
        .help("Opens Settings › \(settingsCategory.displayTitle)")
        .pointerCursor()
    }

    /// Next, or Skip when the demo can't run: the card's way on. One primary
    /// button per step, so it's secondary under a chat demo, whose Send is.
    @ViewBuilder
    private func wayOnButton(_ title: String, action: @escaping () -> Void) -> some View {
        if GuidedTourCardLayout.wayOnIsPrimary(showsTheTourChat: showsTheTourChat) {
            Button(title, action: action).dsPrimaryButtonStyle()
        } else {
            Button(title, action: action).dsSecondaryButtonStyle()
        }
    }

    /// Leave tour, on every card before the last.
    private var leaveTourButton: some View {
        Button("Leave tour") { guidedTutorialController.leaveTour() }
            .dsSecondaryButtonStyle()
    }

    /// Esc leaves the tour (closes it on the last card) only when nothing
    /// else would take it (`GuidedTourEscapeFacts`); otherwise this shortcut
    /// is off and Esc stops the reply, run, take, card or marks as anywhere.
    private var escapeLeavesTheTourShortcut: some View {
        Button("") {
            if guidedTutorialController.phase == .finished {
                guidedTutorialController.finishTour()
            } else {
                guidedTutorialController.leaveTour()
            }
        }
        .keyboardShortcut(.cancelAction)
        .disabled(!companionManager.guidedTourEscapeFacts.leavesTheTour)
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func cardTitle(_ titleText: String) -> some View {
        Text(titleText)
            .font(DS.Typography.interface(size: 18, weight: .semibold))
            .foregroundColor(DS.Colors.textPrimary)
    }

    private func cardText(_ bodyText: String) -> some View {
        Text(bodyText)
            .font(DS.Typography.interface(size: 13))
            .foregroundColor(DS.Colors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func demoNumber(of demo: GuidedTourDemo) -> Int {
        (GuidedTourDemo.allCases.firstIndex(of: demo) ?? 0) + 1
    }
}
