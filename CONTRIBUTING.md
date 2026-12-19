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

## Licence of contributions

By opening a pull request you agree your contribution is licensed under AGPL-3.0, the project's licence. The app icon and brand artwork are not open for modification, see [`brand/LICENSE.md`](brand/LICENSE.md).

## Kits

Kits go to `eshan-chawla/elfhub-kits`, under MIT.

## Security

Report security problems privately, as [`SECURITY.md`](SECURITY.md) describes. Don't open a public issue.

## Commits

- Imperative mood, and say why the change is needed.
- Branch names: `feature/…` and `fix/…`.
