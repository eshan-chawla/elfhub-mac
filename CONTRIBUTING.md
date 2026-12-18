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

## Licence of contributions

By opening a pull request you agree your contribution is licensed under AGPL-3.0, the project's licence. The app icon and brand artwork are not open for modification, see [`brand/LICENSE.md`](brand/LICENSE.md).

## Kits

Kits go to `eshan-chawla/elfhub-kits`, under MIT.

## Security

Report security problems privately, as [`SECURITY.md`](SECURITY.md) describes. Don't open a public issue.

## Commits

- Imperative mood, and say why the change is needed.
- Branch names: `feature/…` and `fix/…`.
