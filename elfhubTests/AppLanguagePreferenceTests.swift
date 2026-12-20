//
//  AppLanguagePreferenceTests.swift
//  elfhubTests
//
//  The in-app language choice: the choices come from the bundle's own
//  localizations (Base left out), each named in its own language, the Mac's
//  language first; the choice is kept as the app domain's AppleLanguages
//  (System removes it), read back only from the app's own domain, never the
//  Mac's global one; and "Relaunch to apply" shows only when the choice
//  differs from what this launch runs in. Choices are saved to a throwaway
//  defaults suite, never the app's own.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct AppLanguagePreferenceTests {

    // MARK: - Choices

    @Test func theChoicesComeFromTheBundlesLocalizationsWithoutBase() {
        let choices = AppLanguageCatalog.choices(bundleLocalizations: ["Base", "hi", "en", "es"])
        #expect(choices == [.system, .localization(code: "en"), .localization(code: "es"), .localization(code: "hi")])
    }

    @Test func aLanguageAddedLaterAppearsWithNoCodeChangeEnglishFirstThenTheOthersByCode() {
        let choices = AppLanguageCatalog.choices(bundleLocalizations: ["fr", "Base", "en", "de", "en"])
        #expect(choices == [.system, .localization(code: "en"), .localization(code: "de"), .localization(code: "fr")])
    }

    @Test func eachLanguageIsNamedInItsOwnLanguage() {
        #expect(AppLanguageCatalog.ownLanguageName(forLocalizationCode: "en") == "English")
        #expect(AppLanguageCatalog.ownLanguageName(forLocalizationCode: "es") == "Español")
        #expect(AppLanguageCatalog.ownLanguageName(forLocalizationCode: "hi") == "हिन्दी")
    }

    @Test func onlyTheFirstLetterOfALanguagesNameIsCapitalized() {
        // Foundation names Mexican Spanish "español (México)"; a word-by-word
        // capitalization would also turn a lower-case "de" into "De".
        let mexicanSpanishName = AppLanguageCatalog.ownLanguageName(forLocalizationCode: "es-MX")
        #expect(mexicanSpanishName.hasPrefix("Español"))
        let foundationName = Locale(identifier: "es-MX").localizedString(forIdentifier: "es-MX") ?? ""
        #expect(mexicanSpanishName.dropFirst() == foundationName.dropFirst())
    }

    @Test func theShippedBundleOffersSpanishAndHindi() {
        let choices = AppLanguageCatalog.choices(bundleLocalizations: Bundle.main.localizations)
        #expect(choices.contains(.localization(code: "es")))
        #expect(choices.contains(.localization(code: "hi")))
        #expect(!choices.contains(.localization(code: "Base")))
    }

    // MARK: - The store

    private func makeThrowawayStore() -> (store: AppLanguagePreferenceStore, userDefaults: UserDefaults, cleanUp: () -> Void) {
        let userDefaultsSuiteName = "elfhub-tests-app-language-\(UUID().uuidString)"
        let throwawayUserDefaults = UserDefaults(suiteName: userDefaultsSuiteName)!
        let store = AppLanguagePreferenceStore(
            userDefaults: throwawayUserDefaults,
            persistentDomainName: userDefaultsSuiteName,
            availableLocalizationCodes: ["en", "es", "hi"]
        )
        return (store, throwawayUserDefaults, {
            UserDefaults().removePersistentDomain(forName: userDefaultsSuiteName)
        })
    }

    @Test func withNothingSavedTheChoiceIsTheMacsLanguageEvenThoughTheGlobalDomainHasOne() {
        let (store, _, cleanUp) = makeThrowawayStore()
        defer { cleanUp() }
        // A suite reads AppleLanguages through to the Mac's global domain;
        // the store must look at its own domain only.
        #expect(store.currentChoice == .system)
    }

    @Test func choosingALanguageWritesAppleLanguagesWithJustThatCode() {
        let (store, userDefaults, cleanUp) = makeThrowawayStore()
        defer { cleanUp() }
        store.save(.localization(code: "es"))
        #expect(userDefaults.stringArray(forKey: AppLanguagePreferenceStore.appleLanguagesDefaultsKey) == ["es"])
        #expect(store.currentChoice == .localization(code: "es"))
    }

    @Test func choosingSystemRemovesAppleLanguagesFromTheAppsOwnDomain() {
        let (store, userDefaults, cleanUp) = makeThrowawayStore()
        defer { cleanUp() }
        store.save(.localization(code: "hi"))
        store.save(.system)
        let appDomainValues = userDefaults.persistentDomain(forName: store.persistentDomainName) ?? [:]
        #expect(appDomainValues[AppLanguagePreferenceStore.appleLanguagesDefaultsKey] == nil)
        #expect(store.currentChoice == .system)
    }

    @Test func aRegionalCodeSavedBySystemSettingsReadsAsItsLanguage() {
        let (store, userDefaults, cleanUp) = makeThrowawayStore()
        defer { cleanUp() }
        userDefaults.set(["es-MX"], forKey: AppLanguagePreferenceStore.appleLanguagesDefaultsKey)
        #expect(store.currentChoice == .localization(code: "es"))
    }

    @Test func aSavedLanguageTheAppDoesntHaveReadsAsSystem() {
        let (store, userDefaults, cleanUp) = makeThrowawayStore()
        defer { cleanUp() }
        userDefaults.set(["fr"], forKey: AppLanguagePreferenceStore.appleLanguagesDefaultsKey)
        #expect(store.currentChoice == .system)
    }

    // MARK: - Whether a relaunch is needed

    @Test func choosingTheLanguageThisLaunchRunsInNeedsNoRelaunch() {
        #expect(!AppLanguageCatalog.needsRelaunch(
            chosenLanguage: .localization(code: "en"),
            runningLocalizationCode: "en",
            availableLocalizationCodes: ["en", "es", "hi"],
            systemPreferredLanguages: ["es-ES"]
        ))
    }

    @Test func choosingAnotherLanguageNeedsARelaunch() {
        #expect(AppLanguageCatalog.needsRelaunch(
            chosenLanguage: .localization(code: "hi"),
            runningLocalizationCode: "en",
            availableLocalizationCodes: ["en", "es", "hi"],
            systemPreferredLanguages: ["en-US"]
        ))
    }

    @Test func systemNeedsARelaunchOnlyWhenTheMacsLanguageDiffersFromTheRunningOne() {
        #expect(!AppLanguageCatalog.needsRelaunch(
            chosenLanguage: .system,
            runningLocalizationCode: "en",
            availableLocalizationCodes: ["en", "es", "hi"],
            systemPreferredLanguages: ["en-US", "fr-FR"]
        ))
        #expect(AppLanguageCatalog.needsRelaunch(
            chosenLanguage: .system,
            runningLocalizationCode: "es",
            availableLocalizationCodes: ["en", "es", "hi"],
            systemPreferredLanguages: ["en-GB"]
        ))
    }

    @Test func systemFollowsTheFirstOfTheMacsLanguagesTheAppHas() {
        #expect(AppLanguageCatalog.effectiveLocalizationCode(
            for: .system,
            availableLocalizationCodes: ["en", "es", "hi"],
            systemPreferredLanguages: ["fr-FR", "hi-IN", "en-US"]
        ) == "hi")
    }

    @Test func theRelaunchLineNamesTheLanguageInItsOwnName() {
        #expect(AppLanguageCatalog.languageNameAfterRelaunch(
            for: .system,
            availableLocalizationCodes: ["en", "es", "hi"],
            systemPreferredLanguages: ["es-ES"]
        ) == "Español")
    }
}
