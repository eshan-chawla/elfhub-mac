# Contributing to elfhub

Thank you for helping. This page is short on purpose.

## Build

Follow [Build from source](README.md#build-from-source) in the README.

## Tests

The unit tests use the `elfhub-OnlyUnitTest` scheme. Run them in Xcode (Product › Test), or from a terminal:

```bash
xcodebuild test -project elfhub.xcodeproj -scheme elfhub-OnlyUnitTest -destination 'platform=macOS' \
  ELFHUB_BUNDLE_IDENTIFIER=com.elfhub.os.tests
```

Every pull request runs them (`.github/workflows/unit-tests.yml`).

- New behaviour comes with a test.
- No test may touch real data, the Keychain or the network. Use throwaway folders and in-memory keys.

## Rules

- Read [`AGENTS.md`](AGENTS.md) › "Rules drawn from the architecture" before changing a subsystem. The details are in `docs/agents/`.
- A new, deleted or much longer source or test file gets its entry in `docs/agents/key-files.md` or `tests.md` updated. `swift scripts/docs/check-agent-docs.swift` says what's missing; every pull request runs it.
- Add no new packages, endpoints or analytics.

## Strings

- Text the user sees goes in the string catalog, `elfhub/Localizable.xcstrings`. A SwiftUI literal (`Text("Save")`) is already a key. A `String` built in code that reaches the screen, a notification or the voice is `String(localized: "…", comment: "Where it shows.")`.
- Put a number in as an `Int` (`"\(count) files"`) and give the catalog entry English plural variants. Never build a sentence from pieces.
- Text sent to a model, written to the log or a file, or parsed (stop words, consent phrases) stays a plain string and never goes in the catalog.
- Building in Xcode adds new keys to the catalog. From a terminal, run the unit tests once, then `swift scripts/strings/update-string-catalog.swift`. `StringCatalogTests` fails on a missing key, a stale entry, an entry without a comment or a translation whose arguments don't match.
- Leave room for longer languages: let text wrap, or cut it to one line only with the whole text in `.help(…)`. To see the app with every string doubled, tick `-NSDoubleLocalizedStrings YES` under the elfhub scheme's Run › Arguments.

## Add a language

elfhub ships in English, Spanish (`es`) and Hindi (`hi`). To add a language, or to fix a translation:

1. **Start from a glossary.** [`docs/translations/es.md`](docs/translations/es.md) and [`hi.md`](docs/translations/hi.md) are the terms each translation follows (Settings page names, Apple's own names for macOS places, button verbs, register). Write one for your language first, so every string uses the same words, and put it in `docs/translations/`.
2. **Translate into JSON**, one object of catalog key → translation. A plain string is `{"value": "…"}`. A key whose English has plural variants needs your language's forms, `{"plural": {"one": "…", "other": "…"}}`, every number specifier kept in each form. A key with several arguments whose count varies through a substitution is `{"value": "%1$lld de %#@steps@", "substitutions": {"steps": {"one": "%arg paso", "other": "%arg pasos"}}}`. Each entry's comment in the catalog says where the text shows; positional specifiers (`%2$@`) let you reorder arguments.
3. **Merge it**: `swift scripts/strings/apply-translations.swift <language> <file.json>…` (add `--catalog elfhub/InfoPlist.xcstrings` for the permission prompts, the app's name and the document type names, and `--catalog elfhub/ServicesMenu.xcstrings` for the Services menu's title). It refuses a key that isn't in the catalog, a shape that doesn't match how the English varies, specifiers that differ (in every plural and substitution variant too) and a Shortcuts summary's `${…}` placeholders not kept exactly, and lists the keys still untranslated; `--self-test` checks those rules on made-up entries.
4. **Add the language** to `knownRegions` in the project and to `StringCatalogTests.shippedTranslationLanguages`, then run the unit tests.

What must stay English, never translated:

- Product, service and model names, file names (`soul.md`, `user.md`), paths, code, key names, URLs.
- Words the app listens for (stop words, "go", "allow", "yes, run", "continue"): they come into the text as an argument from the app. Keep the `%@`; `StringCatalogTests` fails a translation that quotes one of them.
- Entries marked "Don't translate" in the catalog.

What the tests hold every language to:

- `StringCatalogTests`: every translatable key translated, the same arguments as the English, complete plural forms, no quoted matched word.
- `SettingsTextLengthTests`: a Settings row detail at most 14 words, a page subtitle or caption at most 80 characters, as in English. Shorten the wording; the full explanation lives in the ⓘ.
- To see layout with long text, tick `-NSDoubleLocalizedStrings YES` (or pick Double-Length Pseudolanguage under the scheme's Options › App Language); to see your language, pick it there.

Fonts: Fraunces, the display font, draws Latin only. In a language written in another script (Hindi's Devanagari), display headings switch to the system font by themselves (`DS.Typography.displayHeadingsUseFraunces`), so nothing is needed for a new script. A language that writes sentences with its own full stop (Hindi's "।") uses it in the translation, never inside a number, version, file name or address.

## Licence of contributions

By opening a pull request you agree your contribution is licensed under AGPL-3.0, the project's licence. The app icon and brand artwork are not open for modification, see [`brand/LICENSE.md`](brand/LICENSE.md).

## Kits

Kits go to `eshan-chawla/elfhub-kits`, under MIT.

## Security

Report security problems privately, as [`SECURITY.md`](SECURITY.md) describes. Don't open a public issue.

## Commits

- Imperative mood, and say why the change is needed.
- Branch names: `feature/…` and `fix/…`.
