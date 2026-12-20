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

    // MARK: - Review fixes: macOS's own matching, the Mac's languages, speech

    @Test func aNonListOrEmptyAppleLanguagesReadsAsSystem() {
        let (store, userDefaults, cleanUp) = makeThrowawayStore()
        defer { cleanUp() }
        userDefaults.set("es", forKey: AppLanguagePreferenceStore.appleLanguagesDefaultsKey)
        #expect(store.currentChoice == .system)
        userDefaults.set([String](), forKey: AppLanguagePreferenceStore.appleLanguagesDefaultsKey)
        #expect(store.currentChoice == .system)
    }

    @Test func systemUsesMacOSsOwnMatchingSoLatinHindiIsNotDevanagari() {
        let effectiveCode = AppLanguageCatalog.effectiveLocalizationCode(
            for: .system,
            availableLocalizationCodes: ["en", "es", "hi"],
            systemPreferredLanguages: ["hi-Latn-IN", "en-US"]
        )
        #expect(effectiveCode == "en")
        #expect(AppLanguageCatalog.languageNameAfterRelaunch(
            for: .system,
            availableLocalizationCodes: ["en", "es", "hi"],
            systemPreferredLanguages: ["hi-Latn-IN", "en-US"]
        ) != "हिन्दी")
        #expect(AppLanguageCatalog.effectiveLocalizationCode(
            for: .system, availableLocalizationCodes: ["en", "es", "hi"], systemPreferredLanguages: ["hi-IN"]
        ) == "hi")
    }

    @Test func aMacWithNoLanguagesListedFollowsEnglish() {
        #expect(AppLanguageCatalog.effectiveLocalizationCode(
            for: .system, availableLocalizationCodes: ["en", "es", "hi"], systemPreferredLanguages: []
        ) == "en")
    }

    @Test func theMacsLanguagesComeFromTheGlobalDomainThenTheAnyApplicationValue() {
        #expect(AppLanguagePreferenceStore.systemPreferredLanguages(globalDomainValue: ["es-ES", "en"], anyApplicationValue: { ["hi"] }) == ["es-ES", "en"])
        #expect(AppLanguagePreferenceStore.systemPreferredLanguages(globalDomainValue: nil, anyApplicationValue: { ["hi-IN"] }) == ["hi-IN"])
        #expect(AppLanguagePreferenceStore.systemPreferredLanguages(globalDomainValue: [String](), anyApplicationValue: { ["fr"] }) == ["fr"])
        #expect(AppLanguagePreferenceStore.systemPreferredLanguages(globalDomainValue: "en", anyApplicationValue: { 42 }).isEmpty)
        #expect(AppLanguagePreferenceStore.systemPreferredLanguages(globalDomainValue: nil, anyApplicationValue: { nil }).isEmpty)
    }

    @Test func speechDefaultsFollowTheMacsLanguageWithItsRegion() {
        let englishMac = MacLanguage.locale(systemPreferredLanguages: ["en-GB", "es"], regionCode: "GB")
        #expect(englishMac.language.languageCode?.identifier == "en")
        #expect(englishMac.region?.identifier == "GB")

        let hindiMac = MacLanguage.locale(systemPreferredLanguages: ["hi"], regionCode: "IN")
        #expect(hindiMac.language.languageCode?.identifier == "hi")
        #expect(hindiMac.region?.identifier == "IN")

        // A region in the language's own tag wins over the Mac's.
        let mexicanSpanishMac = MacLanguage.locale(systemPreferredLanguages: ["es-MX"], regionCode: "US")
        #expect(mexicanSpanishMac.language.languageCode?.identifier == "es")
        #expect(mexicanSpanishMac.region?.identifier == "MX")

        let noLanguages = MacLanguage.locale(systemPreferredLanguages: [], regionCode: nil)
        #expect(noLanguages.language.languageCode?.identifier == "en")
    }

    // MARK: - Speech and voice defaults (review ruling: System keeps the earlier behaviour)

    private static let shippedLocalizationCodes = ["en", "es", "hi"]

    @Test func withSystemChosenAGermanMacKeepsTheEnglishSpeechItHadIn020() {
        let speechLocale = MacLanguage.speechLocale(
            appLanguageChoice: .system,
            availableLocalizationCodes: Self.shippedLocalizationCodes,
            systemPreferredLanguages: ["de-DE", "en"],
            regionCode: "DE"
        )
        #expect(speechLocale.language.languageCode?.identifier == "en")
        #expect(speechLocale.region?.identifier == "DE")
    }

    @Test func withSystemChosenASpanishMacGetsSpanishSpeech() {
        let speechLocale = MacLanguage.speechLocale(
            appLanguageChoice: .system,
            availableLocalizationCodes: Self.shippedLocalizationCodes,
            systemPreferredLanguages: ["es-ES"],
            regionCode: "ES"
        )
        #expect(speechLocale.language.languageCode?.identifier == "es")
        #expect(speechLocale.region?.identifier == "ES")
    }

    @Test func choosingEspanolOnAnEnglishMacLeavesSpeechEnglish() {
        let speechLocale = MacLanguage.speechLocale(
            appLanguageChoice: .localization(code: "es"),
            availableLocalizationCodes: Self.shippedLocalizationCodes,
            systemPreferredLanguages: ["en-US"],
            regionCode: "US"
        )
        #expect(speechLocale.language.languageCode?.identifier == "en")
        #expect(speechLocale.region?.identifier == "US")
    }

    @Test func withSystemChosenAndNoRegionTheRunningLanguageStandsAlone() {
        let speechLocale = MacLanguage.speechLocale(
            appLanguageChoice: .system,
            availableLocalizationCodes: Self.shippedLocalizationCodes,
            systemPreferredLanguages: ["hi"],
            regionCode: nil
        )
        #expect(speechLocale.identifier == "hi")
    }
}
