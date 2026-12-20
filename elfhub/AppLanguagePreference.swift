//
//  AppLanguagePreference.swift
//  elfhub
//
//  The language elfhub's own text is shown in, chosen in Settings › General
//  (and on What's new's language page) instead of only in macOS System
//  Settings › Language & Region › Applications. The choices are the app
//  bundle's own localizations, so a language added later appears with no
//  code change; each is named in its own language ("Español", "हिन्दी").
//  The choice is kept where macOS keeps a per-app language — the app
//  domain's AppleLanguages, the same key System Settings writes — and takes
//  effect when elfhub next launches (AppRelauncher.swift offers that).
//  Spoken words elfhub listens for and speech-to-text don't change with it.
//

import Foundation

/// What the user picked: the Mac's own language order, or one of the app's
/// localizations.
nonisolated enum AppLanguageChoice: Hashable, Sendable {
    /// No per-app language: elfhub follows the Mac's languages.
    case system
    /// One of the bundle's localization codes ("en", "es", "hi").
    case localization(code: String)
}

/// The choices and the rules about them, all pure.
nonisolated enum AppLanguageCatalog {
    /// The bundle's folder for shared, unlocalized resources, which isn't a language.
    private static let baseLocalizationName = "Base"
    /// The development language, listed right after System.
    private static let developmentLocalizationCode = "en"

    /// The localizations a user can pick: the bundle's, without Base or
    /// repeats, English first and then the rest by code.
    static func availableLocalizationCodes(bundleLocalizations: [String]) -> [String] {
        var uniqueLocalizationCodes: [String] = []
        for localizationCode in bundleLocalizations where localizationCode != baseLocalizationName {
            if !uniqueLocalizationCodes.contains(localizationCode) {
                uniqueLocalizationCodes.append(localizationCode)
            }
        }
        return uniqueLocalizationCodes.sorted { firstCode, secondCode in
            if firstCode == developmentLocalizationCode { return secondCode != developmentLocalizationCode }
            if secondCode == developmentLocalizationCode { return false }
            return firstCode < secondCode
        }
    }

    /// System first, then every available localization.
    static func choices(bundleLocalizations: [String]) -> [AppLanguageChoice] {
        [.system] + availableLocalizationCodes(bundleLocalizations: bundleLocalizations).map { localizationCode in
            .localization(code: localizationCode)
        }
    }

    /// A language's name in that language, its first letter capitalized the
    /// way that language does it ("español (México)" → "Español (México)";
    /// only the first letter, so a lower-case "de" in a name stays so).
    static func ownLanguageName(forLocalizationCode localizationCode: String) -> String {
        let languagesOwnLocale = Locale(identifier: localizationCode)
        guard let foundationName = languagesOwnLocale.localizedString(forIdentifier: localizationCode),
              let firstCharacter = foundationName.first else {
            return localizationCode
        }
        return String(firstCharacter).uppercased(with: languagesOwnLocale) + foundationName.dropFirst()
    }

    /// The available localization a language code stands for: the same code,
    /// or the one with its language ("es-MX" → "es"); nil when the app
    /// doesn't have that language.
    static func matchingLocalizationCode(for languageCode: String, availableLocalizationCodes: [String]) -> String? {
        let normalizedLanguageCode = languageCode.replacingOccurrences(of: "_", with: "-")
        if let exactMatch = availableLocalizationCodes.first(where: { $0.caseInsensitiveCompare(normalizedLanguageCode) == .orderedSame }) {
            return exactMatch
        }
        let languagePart = languageOnly(of: normalizedLanguageCode)
        return availableLocalizationCodes.first { availableCode in
            languageOnly(of: availableCode).caseInsensitiveCompare(languagePart) == .orderedSame
        }
    }

    private static func languageOnly(of languageCode: String) -> String {
        String(languageCode.split(separator: "-", maxSplits: 1).first ?? Substring(languageCode))
    }

    /// The localization a choice shows elfhub in: the chosen one, or for
    /// System the first of the Mac's languages the app has (English when
    /// none is).
    static func effectiveLocalizationCode(
        for chosenLanguage: AppLanguageChoice,
        availableLocalizationCodes: [String],
        systemPreferredLanguages: [String]
    ) -> String {
        switch chosenLanguage {
        case .localization(let localizationCode):
            return localizationCode
        case .system:
            for systemPreferredLanguage in systemPreferredLanguages {
                if let matchingCode = matchingLocalizationCode(for: systemPreferredLanguage, availableLocalizationCodes: availableLocalizationCodes) {
                    return matchingCode
                }
            }
            return developmentLocalizationCode
        }
    }

    /// Whether the choice shows elfhub in another language than this launch
    /// runs in, so "Relaunch now" is worth offering.
    static func needsRelaunch(
        chosenLanguage: AppLanguageChoice,
        runningLocalizationCode: String,
        availableLocalizationCodes: [String],
        systemPreferredLanguages: [String]
    ) -> Bool {
        let effectiveCode = effectiveLocalizationCode(
            for: chosenLanguage,
            availableLocalizationCodes: availableLocalizationCodes,
            systemPreferredLanguages: systemPreferredLanguages
        )
        let runningCode = matchingLocalizationCode(for: runningLocalizationCode, availableLocalizationCodes: availableLocalizationCodes)
            ?? runningLocalizationCode
        return effectiveCode.caseInsensitiveCompare(runningCode) != .orderedSame
    }

    /// The language's own name for the line under the picker ("elfhub will
    /// use Español after it relaunches").
    static func languageNameAfterRelaunch(
        for chosenLanguage: AppLanguageChoice,
        availableLocalizationCodes: [String],
        systemPreferredLanguages: [String]
    ) -> String {
        ownLanguageName(forLocalizationCode: effectiveLocalizationCode(
            for: chosenLanguage,
            availableLocalizationCodes: availableLocalizationCodes,
            systemPreferredLanguages: systemPreferredLanguages
        ))
    }
}

/// Reads and saves the choice as the app domain's AppleLanguages. Reads only
/// the app's own domain: a plain read would fall through to the Mac's global
/// AppleLanguages and make every Mac look like it had picked a language.
nonisolated struct AppLanguagePreferenceStore {
    /// macOS's own key for an app's languages, the one System Settings ›
    /// Language & Region › Applications writes. Not ours to rename.
    static let appleLanguagesDefaultsKey = "AppleLanguages"

    let userDefaults: UserDefaults
    /// The domain `userDefaults` writes to (the app's bundle id, or a test
    /// suite's name), read on its own.
    let persistentDomainName: String
    let availableLocalizationCodes: [String]

    /// The app's own: `.standard`, its bundle id's domain, the bundle's
    /// localizations. The unit-test host never uses it.
    static func forThisApp() -> AppLanguagePreferenceStore {
        AppLanguagePreferenceStore(
            userDefaults: .standard,
            persistentDomainName: Bundle.main.bundleIdentifier ?? "",
            availableLocalizationCodes: AppLanguageCatalog.availableLocalizationCodes(bundleLocalizations: Bundle.main.localizations)
        )
    }

    /// What's saved: System when nothing is, or when the saved language is
    /// one the app doesn't have.
    var currentChoice: AppLanguageChoice {
        let appDomainValues = userDefaults.persistentDomain(forName: persistentDomainName) ?? [:]
        guard let savedLanguages = appDomainValues[Self.appleLanguagesDefaultsKey] as? [String],
              let firstSavedLanguage = savedLanguages.first,
              let matchingCode = AppLanguageCatalog.matchingLocalizationCode(
                  for: firstSavedLanguage,
                  availableLocalizationCodes: availableLocalizationCodes
              ) else {
            return .system
        }
        return .localization(code: matchingCode)
    }

    /// Saves a language as the only one in AppleLanguages; System removes
    /// the key so the Mac's order applies again.
    func save(_ chosenLanguage: AppLanguageChoice) {
        switch chosenLanguage {
        case .system:
            userDefaults.removeObject(forKey: Self.appleLanguagesDefaultsKey)
        case .localization(let localizationCode):
            userDefaults.set([localizationCode], forKey: Self.appleLanguagesDefaultsKey)
        }
    }

    /// The Mac's own language order (the global domain's), which System
    /// follows. Read from the global domain directly, since this app's
    /// AppleLanguages would otherwise come first.
    static func systemPreferredLanguages() -> [String] {
        let globalDomainValues = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain) ?? [:]
        return globalDomainValues[appleLanguagesDefaultsKey] as? [String] ?? Locale.preferredLanguages
    }
}
