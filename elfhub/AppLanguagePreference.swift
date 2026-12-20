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
    /// System the one macOS itself picks from the Mac's languages
    /// (`Bundle.preferredLocalizations`, so "hi-Latn" doesn't count as the
    /// Devanagari "hi"); English when the Mac lists none.
    static func effectiveLocalizationCode(
        for chosenLanguage: AppLanguageChoice,
        availableLocalizationCodes: [String],
        systemPreferredLanguages: [String]
    ) -> String {
        switch chosenLanguage {
        case .localization(let localizationCode):
            return localizationCode
        case .system:
            // With no preferences macOS would fall back to this process's own
            // languages, the per-app choice included; English is the app's own.
            guard !systemPreferredLanguages.isEmpty, !availableLocalizationCodes.isEmpty else { return developmentLocalizationCode }
            return Bundle.preferredLocalizations(from: availableLocalizationCodes, forPreferences: systemPreferredLanguages).first
                ?? developmentLocalizationCode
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
    /// AppleLanguages would otherwise come first; failing that, the
    /// any-application preference. Never `Locale.preferredLanguages`, which
    /// puts this app's own choice first.
    static func systemPreferredLanguages() -> [String] {
        let globalDomainValues = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain) ?? [:]
        return systemPreferredLanguages(
            globalDomainValue: globalDomainValues[appleLanguagesDefaultsKey],
            anyApplicationValue: { CFPreferencesCopyValue(
                appleLanguagesDefaultsKey as CFString,
                kCFPreferencesAnyApplication,
                kCFPreferencesCurrentUser,
                kCFPreferencesAnyHost
            ) }
        )
    }

    /// Pure: the global domain's list when it is a list of languages,
    /// else the any-application value's, else none.
    static func systemPreferredLanguages(globalDomainValue: Any?, anyApplicationValue: () -> Any?) -> [String] {
        if let globalLanguages = globalDomainValue as? [String], !globalLanguages.isEmpty {
            return globalLanguages
        }
        if let anyApplicationLanguages = anyApplicationValue() as? [String], !anyApplicationLanguages.isEmpty {
            return anyApplicationLanguages
        }
        return []
    }
}

/// The language for what follows the Mac rather than elfhub's text: Apple's
/// speech-to-text when no language is chosen, the default system voice, the
/// Mac's language named in Settings. While elfhub's language is System this
/// is exactly what it was before the picker (`Locale.current`: the
/// localization elfhub runs in, with the Mac's region — so a German Mac
/// keeps the English recognizer and voice it had in 0.2.0). Only after the
/// user picked a language for elfhub does it take the Mac's own first
/// language instead, so choosing Español on an English Mac doesn't make
/// speech Spanish.
nonisolated enum MacLanguage {
    /// The speech and voice default for an app-language choice. System: the
    /// localization elfhub runs in with the Mac's region. A chosen language:
    /// the Mac's own first language (`locale(systemPreferredLanguages:regionCode:)`).
    static func speechLocale(
        appLanguageChoice: AppLanguageChoice,
        availableLocalizationCodes: [String],
        systemPreferredLanguages: [String],
        regionCode: String?
    ) -> Locale {
        switch appLanguageChoice {
        case .localization:
            return locale(systemPreferredLanguages: systemPreferredLanguages, regionCode: regionCode)
        case .system:
            let runningLocalizationCode = AppLanguageCatalog.effectiveLocalizationCode(
                for: .system,
                availableLocalizationCodes: availableLocalizationCodes,
                systemPreferredLanguages: systemPreferredLanguages
            )
            guard let regionCode, !regionCode.isEmpty else { return Locale(identifier: runningLocalizationCode) }
            return Locale(identifier: "\(runningLocalizationCode)-\(regionCode)")
        }
    }

    /// The first of the Mac's languages, with this Mac's region when that
    /// language names none (US English when the Mac lists no language).
    static func locale(systemPreferredLanguages: [String], regionCode: String?) -> Locale {
        let firstLanguageTag = systemPreferredLanguages.first ?? "en-US"
        // A region added to the tag itself ("hi" → "hi-IN"), not as a
        // region override, so speech's locale matching reads it as one.
        guard Locale.Language(identifier: firstLanguageTag).region == nil, let regionCode, !regionCode.isEmpty else {
            return Locale(identifier: firstLanguageTag)
        }
        return Locale(identifier: "\(firstLanguageTag)-\(regionCode)")
    }

    /// This Mac's, for elfhub's saved choice: its language order, and the
    /// region from its settings (the region doesn't follow elfhub's language).
    static var currentLocale: Locale {
        let appLanguageStore = AppLanguagePreferenceStore.forThisApp()
        return speechLocale(
            appLanguageChoice: appLanguageStore.currentChoice,
            availableLocalizationCodes: appLanguageStore.availableLocalizationCodes,
            systemPreferredLanguages: AppLanguagePreferenceStore.systemPreferredLanguages(),
            regionCode: Locale.current.region?.identifier
        )
    }

    /// The speech and voice language code ("en", "es", "hi").
    static var currentLanguageCode: String {
        currentLocale.language.languageCode?.identifier ?? "en"
    }
}
