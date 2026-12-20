//
//  AppLanguageSettingsRow.swift
//  elfhub
//
//  Settings › General's "Language" row, also shown inline on What's new's
//  language page: a menu of the app's languages (AppLanguagePreference.swift)
//  and, once the choice differs from what this launch runs in, a line saying
//  so with "Relaunch now". The button is disabled, with the reason under it,
//  while a relaunch would cut something off (`AppRelaunchAvailability`); it
//  never relaunches by itself.
//

import Combine
import SwiftUI

struct AppLanguageSettingsRow: View {
    /// Not observed: the body reads nothing of it; the relaunch line checks
    /// it once a second while shown.
    let companionManager: CompanionManager

    /// The localization this launch shows its text in.
    private let runningLocalizationCode = Bundle.main.preferredLocalizations.first ?? "en"

    /// The store and the Mac's language order are read when the row appears
    /// (and again when defaults change, so Settings' row and What's new's
    /// agree), not on every redraw.
    @State private var languageStore: AppLanguagePreferenceStore?
    @State private var systemPreferredLanguages: [String] = []
    @State private var chosenLanguage: AppLanguageChoice = .system

    init(companionManager: CompanionManager) {
        self.companionManager = companionManager
    }

    /// Reads the saved choice and the Mac's languages again.
    private func readSavedChoice() {
        let currentLanguageStore = languageStore ?? AppLanguagePreferenceStore.forThisApp()
        languageStore = currentLanguageStore
        let currentSystemPreferredLanguages = AppLanguagePreferenceStore.systemPreferredLanguages()
        if currentSystemPreferredLanguages != systemPreferredLanguages { systemPreferredLanguages = currentSystemPreferredLanguages }
        let savedChoice = currentLanguageStore.currentChoice
        if savedChoice != chosenLanguage { chosenLanguage = savedChoice }
    }

    private var availableLocalizationCodes: [String] {
        languageStore?.availableLocalizationCodes ?? []
    }

    private var languageChoices: [AppLanguageChoice] {
        [.system] + availableLocalizationCodes.map { localizationCode in .localization(code: localizationCode) }
    }

    private var needsRelaunch: Bool {
        AppLanguageCatalog.needsRelaunch(
            chosenLanguage: chosenLanguage,
            runningLocalizationCode: runningLocalizationCode,
            availableLocalizationCodes: availableLocalizationCodes,
            systemPreferredLanguages: systemPreferredLanguages
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsLabeledRow(
                title: String(localized: "Language", comment: "Settings › General: row title; the language elfhub's own text is shown in."),
                detail: String(
                    localized: "The language of elfhub's menus, settings and messages.",
                    comment: "Settings: detail of “Language”."
                ),
                info: String(
                    localized: "This changes elfhub's own text only, after a relaunch. The spoken words elfhub listens for, such as “\(SpokenStopCommand.primaryStopWord)”, “\(SpokenConfirmationParser.plainSpokenYes)” and “\(ScreenAgentRunWording.resumeMessageText)”, stay in English, and speech-to-text keeps its own settings.",
                    comment: "Settings: info of “Language”. The three arguments are English words the app listens for (“stop”, “yes”, “continue”): they are matched in English, so the app fills them in and they are never translated."
                )
            ) {
                Picker("", selection: Binding(
                    get: { chosenLanguage },
                    set: { newChoice in
                        chosenLanguage = newChoice
                        languageStore?.save(newChoice)
                    }
                )) {
                    ForEach(languageChoices, id: \.self) { languageChoice in
                        Text(menuName(for: languageChoice)).tag(languageChoice)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .pointerCursor()
                .accessibilityLabel(String(localized: "Language", comment: "Settings › General: row title; the language elfhub's own text is shown in."))
            }
            if needsRelaunch {
                AppLanguageRelaunchLine(
                    companionManager: companionManager,
                    languageNameAfterRelaunch: AppLanguageCatalog.languageNameAfterRelaunch(
                        for: chosenLanguage,
                        availableLocalizationCodes: availableLocalizationCodes,
                        systemPreferredLanguages: systemPreferredLanguages
                    )
                )
                .padding(.bottom, DS.Spacing.md)
            }
        }
        .onAppear { readSavedChoice() }
        // Defaults change often (every setting elfhub saves): a burst of
        // changes is read once, a moment after the last, and the row's state
        // changes only when what it shows did.
        .onReceive(
            NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
                .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
        ) { _ in
            readSavedChoice()
        }
    }

    /// A language in its own name; System with the Mac's language after it.
    private func menuName(for languageChoice: AppLanguageChoice) -> String {
        switch languageChoice {
        case .localization(let localizationCode):
            return AppLanguageCatalog.ownLanguageName(forLocalizationCode: localizationCode)
        case .system:
            let macsLanguageName = AppLanguageCatalog.languageNameAfterRelaunch(
                for: .system,
                availableLocalizationCodes: availableLocalizationCodes,
                systemPreferredLanguages: systemPreferredLanguages
            )
            return String(
                localized: "Same as this Mac (\(macsLanguageName))",
                comment: "Settings › General › Language: the menu item that follows the Mac's language; the argument is that language's own name, such as Español."
            )
        }
    }
}

/// "elfhub will use … after it relaunches" and "Relaunch now", checked once
/// a second while shown, so the button turns on when the work holding it
/// back ends.
private struct AppLanguageRelaunchLine: View {
    /// Read once a second by the timeline below, not observed.
    let companionManager: CompanionManager
    let languageNameAfterRelaunch: String

    private static let availabilityCheckIntervalInSeconds: TimeInterval = 1

    var body: some View {
        TimelineView(.periodic(from: .now, by: Self.availabilityCheckIntervalInSeconds)) { _ in
            let relaunchAvailability = companionManager.appRelaunchAvailability
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.md) {
                    SettingsRowDetail(text: String(
                        localized: "elfhub will use \(languageNameAfterRelaunch) after it relaunches.",
                        comment: "Settings › General › Language: shown after the language changes; the argument is the language's own name, such as Español."
                    ))
                    Spacer(minLength: DS.Spacing.sm)
                    Button(String(localized: "Relaunch now", comment: "Settings › General › Language: quits elfhub and opens it again in the chosen language.")) {
                        companionManager.relaunchForNewAppLanguage()
                    }
                    .dsSecondaryButtonStyle(size: .small)
                    .disabled(!relaunchAvailability.allowsRelaunch)
                    .help(relaunchAvailability.blockingReason?.shownReason ?? String(
                        localized: "Quits elfhub and opens it again in the chosen language.",
                        comment: "Settings › General › Language: tooltip of Relaunch now."
                    ))
                    .pointerCursor(isEnabled: relaunchAvailability.allowsRelaunch)
                }
                if let blockingReason = relaunchAvailability.blockingReason {
                    SettingsRowDetail(text: blockingReason.shownReason)
                } else if let appRelaunchFailureMessage = companionManager.appRelaunchFailureMessage {
                    SettingsRowDetail(text: appRelaunchFailureMessage)
                }
            }
        }
    }
}
