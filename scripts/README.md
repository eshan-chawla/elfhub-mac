# Release Scripts

## `icon/make-app-icon.swift` — Rebuild the app icon

```bash
swift -O scripts/icon/make-app-icon.swift
```

Builds every size in `elfhub/Assets.xcassets/AppIcon.appiconset` (16–1024 px) from `brand/source/elfhub-icon-source.jpg`. It removes the dark background, resizes the igloo inside the square (`iglooScaleWithinRoundedSquare`, now 0.85, using the cut-out in `brand/source/elfhub-igloo-cutout-source.png`), fits the rounded square to Apple's macOS icon grid (824 px on a 1024 px canvas, with a soft shadow), and writes `brand/elfhub-icon-1024.png` and `brand/elfhub-icon.svg`. It also writes `brand/elfhub-igloo-1024.png` and `brand/elfhub-igloo.svg` from the igloo cut-out. Run it after changing the source artwork.

## `icon/make-menu-bar-icon.swift` — Rebuild the menu bar icon

```bash
swift scripts/icon/make-menu-bar-icon.swift [preview.png]
```

Draws the one-colour igloo glyph (22 × 22 pt, the tallest that fits the menu bar) that matches the app icon. It writes the glyph as a single SVG path to `elfhub/Assets.xcassets/MenuBarIcon.imageset/` (a vector template image, so macOS tints it for light and dark menu bars) and to `brand/elfhub-menu-bar-igloo.svg`. Pass a path to also get a large preview PNG.

The icon artwork is all rights reserved, not AGPL — see `brand/LICENSE.md`.

## `kits/kit-registry.sh` — Check the official kit registry as elfhub reads it

```bash
scripts/kits/kit-registry.sh --check <elfhub-kits repo>   # index.json against the Kit Spec schema's required fields
scripts/kits/kit-registry.sh check <elfhub-kits repo>     # that, and every listed package as elfhub 0.3.0 verifies it
scripts/kits/kit-registry.sh index <registry folder>      # only a registry in elfhub's own 0.2.0 format
```

elfhub's official kits live in their own repo (`eshan-chawla/elfhub-kits`). elfhub reads its `index.json` from
`raw.githubusercontent.com/eshan-chawla/elfhub-kits/main/` once a day while "Keep official kits up to date" is on (the
default) and adds or updates the kits it lists. Kits aren't signed, so what's on `main` reaches every elfhub within a day:
review before adding.

elfhub reads `index.json` in either format, one entry at a time (`KitRegistryIndexReading`, which this tool compiles in
together with `KitStaticChecks`, so the tool and the app can't drift apart):

- **Kit Spec's `kit-registry`** (elfhub 0.3.0 and later; what the repo holds now): each kit at a path inside the repo
  relative to `index.json`, named `<slug>.kit` or `<slug>-<version>.kit` (the repo uses `packages/<slug>-<version>.kit`),
  with kit.json's fields copied beside its size and SHA-256. elfhub refuses a package whose size, SHA-256, manifest,
  name, version or any copied field (description, kitSpec, publisher, sites, apps, effects, commands, categories)
  disagrees with its entry, and never follows an entry's `url`. The repo's own build (`scripts/build.py` there) writes
  this index and the packages; this tool never writes it.
- **elfhub's own `com.elfhub.kit-registry`** (0.2.0): `index.json` and `kits/<slug>.kit`. `index` writes it exactly as
  before and refuses a folder holding a Kit Spec index or `packages/`. 0.2.0 reads only this format at the top of the
  repo, so it gets no updates from a Kit Spec registry (the kits it already has keep working).
  `kits/registry-template/` holds that format's first files.

`--check` reads no package: it checks the schema's required fields, their types and patterns (one of `file` and `url`,
lowercase SHA-256, known effects) and lists the entries elfhub leaves out and why. `check` adds, for every entry, the
package as elfhub will verify it, elfhub's blocking rules (`look at` lines are for the reviewer, not errors), and that no
newer `<slug>-<version>.kit` sits beside the one listed. Both write nothing and exit 1 on any problem.

### Publishing (the maintainer's step)

1. Change the kit in `kits/<slug>/` in the elfhub-kits repo and raise `version` in its `kit.json` (elfhub updates by
   version, semantically: `1.0.0` is `1.0`, so a kit that Macs hold as `1.0` must go out as `1.1.0` or later).
2. Build there: `.venv/bin/python scripts/build.py` (writes `packages/<slug>-<version>.kit` and `index.json`).
3. From this repo: `scripts/kits/kit-registry.sh check <elfhub-kits repo>`, then try the kit in elfhub.
4. Commit the kit folder, its new package and `index.json` together, and push to `main`.

## `extension/embed-browser-extension.swift` — Embed the browser extension

```bash
swift scripts/extension/embed-browser-extension.swift           # rewrite elfhub/BrowserExtensionFiles.swift
swift scripts/extension/embed-browser-extension.swift --check   # write nothing; exit 1 if it would change
```

`browser-extension/` is the source. Setup writes the extension's files to a folder from `elfhub/BrowserExtensionFiles.swift`, which this script generates from them: run it after every change to `browser-extension/` and commit both. Never edit the Swift file by hand; `BrowserExtensionFilesTests` fails when the two differ.

## `docs/check-agent-docs.swift` — Check the agent docs

```bash
swift scripts/docs/check-agent-docs.swift   # write nothing; exit 1 and list what to fix
```

Checks that `docs/agents/key-files.md` has an entry for every Swift file in `elfhub/` (and none for a file that's gone), that each entry's "~N lines" is within 50 of the file's length, and that `docs/agents/tests.md` has an entry for every file in `elfhubTests/` (and none for a test file or suite that's gone). These are rules 1, 2 and 6 of "Self-Update Instructions" in `AGENTS.md`. The unit-test workflow runs it before building.

## `release.sh` — Ship a new version of elfhub

Automates the full release pipeline: build → sign → DMG → notarize → Sparkle signature + appcast → GitHub Release.

The published app updates itself with [Sparkle](https://sparkle-project.org): once a day it reads
`https://github.com/<repo>/releases/latest/download/appcast.xml`, so a release published as
**latest** with its `appcast.xml` is offered to everyone. Users see the notes with Install / Remind me
later / Skip; nothing installs without a click unless they switch on automatic installs. Xcode and
contributor builds (other bundle ids) never update themselves.

### Quick start

```bash
# The repo that hosts your releases
export ELFHUB_RELEASE_GITHUB_REPO=your-org/elfhub-releases

# Auto-bumps version and build number from the latest GitHub Release
./scripts/release.sh
```

Every release needs its notes, committed as `release-notes/v<version>.md` (e.g. `release-notes/v0.3.0.md`):
they become the GitHub Release text and the app's update window. The script stops before building when that
file is missing or empty, for `--local` runs too, since a local build's appcast is what gets published. To use
notes kept elsewhere, set `ELFHUB_RELEASE_NOTES_FILE=<path to a markdown file>`.

Every release from 0.3.0 on also needs its What's new, the pages people see once after they update: an entry
in `WhatsNewCatalog.releases` (`elfhub/WhatsNewCatalog.swift`), or, for a patch release with nothing to walk
through, its version in `WhatsNewCatalog.releasesWithoutPages`. The script stops before building when the
catalog names the version in neither place (`WhatsNewCatalogTests` checks the same against `release-notes/`).
"Release checklist: What's new" in `docs/agents/architecture.md` says how to write the pages; preview them in a
dev build's Developer › What's new.

The signing team comes from `Config/Local.xcconfig` (see `Config/Local.xcconfig.example`).
The bundle id is always the published `com.elfhub.os` — the script passes it on the
`xcodebuild` command line, so the id your Xcode builds use (e.g. `com.elfhub.os.dev`
in `Local.xcconfig`) never ends up in a release. Optional: `ELFHUB_RELEASE_APP_NAME`
(default `elfhub`), `ELFHUB_NOTARY_KEYCHAIN_PROFILE` (default `AC_PASSWORD`) and
`ELFHUB_DEVELOPER_ID_IDENTITY` (default `Developer ID Application`, used to sign the DMG).

The script checks GitHub for the latest release (e.g. `v0.2.0`, build 6 — read from its `appcast.xml`, because Sparkle only installs a higher build number) and automatically bumps to `v0.3.0`, build 7. You'll see a confirmation prompt before anything runs.

### Test the DMG before publishing

```bash
# Builds, signs, notarizes and staples releases/elfhub.dmg, signs it for Sparkle and
# writes releases/appcast.xml — publishes nothing
./scripts/release.sh --local 0.2.0
```

When you're happy with it, the script prints a `git tag … && git push origin refs/tags/…` line for the
commit it built from, then the `gh release create …` command that publishes that exact DMG and appcast, so
what you tested is what people download.

To test an update end to end before publishing, serve a newer DMG and an appcast pointing
at it from this Mac, and point the installed app at it (it still checks the EdDSA signature
and the Developer ID):

```bash
swift scripts/sparkle/make-appcast.swift --version 0.2.1 --build 4 \
    --download-url http://127.0.0.1:8000/elfhub.dmg \
    --ed-signature "$(build/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update -p <test>/elfhub.dmg)" \
    --length "$(stat -f%z <test>/elfhub.dmg)" --minimum-system-version 14.2.0 \
    --notes-file <test>/release-notes.md --output <test>/appcast.xml
(cd <test> && python3 -m http.server --bind 127.0.0.1 8000)
defaults write com.elfhub.os ElfhubUpdateFeedURL http://127.0.0.1:8000/appcast.xml
# …Check for updates… in the installed app, then:
defaults delete com.elfhub.os ElfhubUpdateFeedURL
```

### Override version or build

```bash
# Set a specific marketing version (auto-bumps build)
./scripts/release.sh 1.0.0

# Set both marketing version and build number
./scripts/release.sh 1.0.0 10
```

### Safety

- **Duplicate detection**: If the tag already exists on GitHub, the script exits with an error and suggests what to do.
- **Signing key check**: Stops before building if the Sparkle key in your Keychain doesn't match `SUPublicEDKey` in `elfhub/Info.plist` — a mismatch would publish an update no installed copy can accept.
- **Source checks**: The script refuses to run with uncommitted changes or a commit that isn't on GitHub, and tags the exact commit it built (`--local` prints the `git tag` and `gh release create … --verify-tag` commands, with the full commit hash).
- **Build numbers only go up**: An explicit build number at or below the latest release's is refused.
- **Release notes required**: No `release-notes/v<version>.md` (or `ELFHUB_RELEASE_NOTES_FILE`), or an empty one, stops the script before building.
- **What's new required**: A version from 0.3.0 on that `elfhub/WhatsNewCatalog.swift` neither has pages for (`WhatsNewRelease(version: "<version>", …)`) nor lists in `releasesWithoutPages` stops the script before building.
- **Confirmation prompt**: Shows the version, build, and previous release before proceeding. Press `y` to continue.

### What it does

1. Fetches the latest release from GitHub to determine version + build
2. Archives the app via `xcodebuild` as `com.elfhub.os`
3. Exports a signed `.app` with Developer ID
4. Creates a drag-to-Applications DMG with [dmgbuild](https://github.com/dmgbuild/dmgbuild), checks its window, and signs it. The window shows the app, an arrow and the Applications folder (`scripts/dmg/dmg-background.tiff`), with the app's icon on the volume. Layout lives in `scripts/dmg/dmg-settings.py`; `scripts/dmg/check-dmg-layout.py` stops the release before notarizing if the DMG wouldn't open to that window. After changing the window size or icon positions, change all three files together and regenerate the background with `swift scripts/dmg/make-dmg-background.swift`.
   (dmgbuild writes Finder's window settings itself. The earlier create-dmg asked Finder to save them through AppleScript, and Finder on macOS 26+ silently dropped the background, icon size and window size.)
5. Notarizes the DMG with Apple (Gatekeeper compliance)
6. Signs the stapled DMG with Sparkle's `sign_update` (EdDSA) and writes `appcast.xml` (`scripts/sparkle/make-appcast.swift`: version, build, minimum macOS, markdown notes, download URL for this tag)
7. Creates a GitHub Release with the DMG and `appcast.xml` attached

### One-time setup (prerequisites)

1. **Xcode** with your Developer ID Application certificate, selected as the developer directory:
   ```bash
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
   ```
2. **Homebrew tools** (Python 3.10 or later for the DMG tools):
   ```bash
   brew install gh python
   ```
   The script installs dmgbuild and its two helper packages, pinned with hashes in `scripts/dmg/requirements.txt`, into a venv at `~/Library/Caches/elfhub-release/dmgbuild-venv` the first time it runs (and again whenever that file changes). They're used only to build the DMG and never ship in the app.
3. **GitHub CLI auth**:
   ```bash
   gh auth login
   ```
4. **Apple notarization credentials** (stored in Keychain):
   ```bash
   xcrun notarytool store-credentials "AC_PASSWORD" \
       --apple-id YOUR_APPLE_ID \
       --team-id YOUR_TEAM_ID
   ```
   You'll be prompted for an app-specific password (generate one at [appleid.apple.com](https://appleid.apple.com)).
5. **Sparkle update-signing key** (EdDSA; one key for the life of the app). Sparkle's tools
   are in `build/SourcePackages/artifacts/sparkle/Sparkle/bin/` after the first release run
   or `xcodebuild -resolvePackageDependencies -project elfhub.xcodeproj -scheme elfhub -clonedSourcePackagesDirPath build/SourcePackages`:
   ```bash
   build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys      # creates it in your login Keychain, prints the public key
   build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys -x ~/elfhub-sparkle-private-key   # backup — store offline, then delete
   ```
   Put the printed public key in `SUPublicEDKey` in `elfhub/Info.plist` (already done for the
   published app). **Never lose the private key**: installed copies only accept updates signed
   with it. On a new Mac, import the backup with `generate_keys -f <backup file>`.
   Forks that publish their own builds need their own key, feed URL and bundle id.
