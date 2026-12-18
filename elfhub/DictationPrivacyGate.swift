//
//  DictationPrivacyGate.swift
//  elfhub
//
//  What the Dictate key may read from the field a take is in (up to 50
//  characters before the caret, which go only with the take's audio to the
//  speech service and set the spacing; Learn from my corrections' watch),
//  and whether it may type there. Judged by the app that owns the focused
//  field as well as the app in front: a non-activating panel (1Password's
//  Quick Access over Notes) has the focus while another app stays in front.
//   - A privacy-blocked app, owning the field or in front: nothing is read
//     and nothing is typed.
//   - A private website: nothing is read; typing is allowed, as the words
//     are the user's own and nothing on the screen is seen.
//   - A browser in front whose page host can't be read: nothing is read,
//     as the page may be a private website.
//  The two website lines hold only while "Keep private websites private"
//  is on (Settings › Privacy and permissions); a privacy-blocked app always
//  blocks.
//

import Foundation

@MainActor
enum DictationPrivacyGate {
    /// False for a privacy-blocked app (the field's owner or the app in
    /// front), a private website, or a browser in front whose page host
    /// can't be read: nothing is read from that field. Typing there is
    /// refused only for the privacy-blocked app (`isPrivacyBlockedApplication`).
    /// Websites count only while "Keep private websites private" is on.
    static func mayReadOrType(
        focusedElementOwnerBundleIdentifier: String?,
        frontmostBundleIdentifier: String?,
        browserPageHost: String?,
        isBrowserFrontmost: Bool
    ) -> Bool {
        mayReadOrType(
            focusedElementOwnerBundleIdentifier: focusedElementOwnerBundleIdentifier,
            frontmostBundleIdentifier: frontmostBundleIdentifier,
            browserPageHost: browserPageHost,
            isBrowserFrontmost: isBrowserFrontmost,
            isPrivateWebsiteGuardEnabled: PrivateWebsiteList.shared.isGuardEnabled
        )
    }

    /// The same, with the state of "Keep private websites private" given
    /// (`PrivateWebsiteList.isGuardEnabled`).
    static func mayReadOrType(
        focusedElementOwnerBundleIdentifier: String?,
        frontmostBundleIdentifier: String?,
        browserPageHost: String?,
        isBrowserFrontmost: Bool,
        isPrivateWebsiteGuardEnabled: Bool
    ) -> Bool {
        if isEitherApplicationPrivacyBlocked(
            focusedElementOwnerBundleIdentifier: focusedElementOwnerBundleIdentifier,
            frontmostBundleIdentifier: frontmostBundleIdentifier
        ) {
            return false
        }
        // With "Keep private websites private" off no website is private, so
        // a page whose host can't be read is like any other field.
        guard isPrivateWebsiteGuardEnabled else { return true }
        if PrivateWebsiteList.isPrivate(host: browserPageHost, domains: PrivateWebsiteList.shared.privateWebsiteDomains) {
            return false
        }
        let isBrowserPageHostUnreadable = browserPageHost?.isEmpty ?? true
        if isBrowserFrontmost && isBrowserPageHostUnreadable {
            return false
        }
        return true
    }

    /// Whether the focused field (its facts as Accessibility read them) may
    /// be read, with `frontmostBundleIdentifier` in front.
    static func mayReadField(focusedElementFacts: AccessibilityElementFacts?, frontmostBundleIdentifier: String?) -> Bool {
        mayReadOrType(
            focusedElementOwnerBundleIdentifier: focusedElementFacts?.owningApplicationBundleIdentifier,
            frontmostBundleIdentifier: frontmostBundleIdentifier,
            browserPageHost: focusedElementFacts?.webPageHost,
            isBrowserFrontmost: AccessibilityElementLocator.isBrowser(bundleIdentifier: frontmostBundleIdentifier)
        )
    }

    /// Whether typing into the focused field is refused: a privacy-blocked
    /// app owns it or is in front. Private websites are allowed for typing.
    static func isPrivacyBlockedApplication(focusedElementFacts: AccessibilityElementFacts?, frontmostBundleIdentifier: String?) -> Bool {
        isEitherApplicationPrivacyBlocked(
            focusedElementOwnerBundleIdentifier: focusedElementFacts?.owningApplicationBundleIdentifier,
            frontmostBundleIdentifier: frontmostBundleIdentifier
        )
    }

    /// The text before the caret that goes with the take's audio to the
    /// speech service (ElevenLabs' previous_text), from the field noted as
    /// the take began; nil when that field may not be read.
    static func textBeforeSpeech(for target: DictationTarget?) -> String? {
        guard let target,
              mayReadField(
                  focusedElementFacts: target.focusedTextFieldContext?.elementFacts,
                  frontmostBundleIdentifier: target.bundleIdentifier
              ) else { return nil }
        return target.isElfhubItself
            ? DictationTarget.textBeforeCaretInElfhubTextView(maximumCharacterCount: FocusedFieldTextInserter.maximumCharactersBeforeCaret)
            : target.focusedTextFieldContext?.textBeforeCaret
    }

    private static func isEitherApplicationPrivacyBlocked(
        focusedElementOwnerBundleIdentifier: String?,
        frontmostBundleIdentifier: String?
    ) -> Bool {
        let privacyBlocklist = ScreenCapturePrivacyBlocklist.shared
        return privacyBlocklist.isBlocked(bundleIdentifier: focusedElementOwnerBundleIdentifier)
            || privacyBlocklist.isBlocked(bundleIdentifier: frontmostBundleIdentifier)
    }
}
