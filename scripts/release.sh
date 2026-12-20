#!/bin/bash
set -euo pipefail

# Add Homebrew to PATH so gh and Homebrew's python3 are available in non-interactive shells
export PATH="/opt/homebrew/bin:$PATH"

# =============================================================================
# release.sh — Automates the full release pipeline for elfhub
#
# What it does (in order):
#   1. Auto-detects version + build from the latest GitHub Release (the build
#      number comes from its appcast.xml, so it only ever goes up)
#   2. Archives the app via xcodebuild, always with the published bundle id
#   3. Exports a .app signed with your Developer ID Application certificate
#   4. Wraps it in a DMG (drag-to-Applications) and signs the DMG
#   5. Notarizes the DMG with Apple (so Gatekeeper won't block it)
#   6. Signs the stapled DMG for Sparkle (EdDSA) and writes appcast.xml
#   7. Creates a GitHub Release with the DMG and appcast.xml attached
#
# Updates: the app (Sparkle) reads
#   https://github.com/<repo>/releases/latest/download/appcast.xml
# once a day, so publishing a release as "latest" offers it to everyone.
# The Sparkle private key lives in your login Keychain (made once with
# Sparkle's generate_keys); the script stops if it doesn't match
# SUPublicEDKey in elfhub/Info.plist, since a mismatch would ship updates
# no installed app can accept.
#
# Usage:
#   ./scripts/release.sh                Auto-bumps: 0.2.0 → 0.3.0, build 6 → 7
#   ./scripts/release.sh 1.0.0          Sets marketing version to 1.0.0, auto-bumps build
#   ./scripts/release.sh 1.0.0 10       Sets both marketing version and build number
#   ./scripts/release.sh --local 0.2.0  Builds, signs, notarizes and staples the DMG
#                                     but publishes nothing — for testing it first
#
# Prerequisites (one-time setup):
#   - Xcode with your Developer ID Application certificate, selected with
#     `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`
#   - `brew install gh python` (Python 3.10 or later; the script installs the
#     pinned DMG tools from scripts/dmg/requirements.txt into its own venv)
#   - `gh auth login` (GitHub CLI authenticated)
#   - `xcrun notarytool store-credentials "AC_PASSWORD"` (Apple notarization credentials)
#   - Config/Local.xcconfig with your DEVELOPMENT_TEAM and ELFHUB_BUNDLE_IDENTIFIER
#     (see Config/Local.xcconfig.example)
#
# Required environment:
#   ELFHUB_RELEASE_GITHUB_REPO      owner/repo that hosts releases
# Optional environment:
#   ELFHUB_RELEASE_APP_NAME         defaults to "elfhub" (must match PRODUCT_NAME)
#   ELFHUB_NOTARY_KEYCHAIN_PROFILE  defaults to "AC_PASSWORD"
#   ELFHUB_DEVELOPER_ID_IDENTITY    certificate used to sign the DMG; defaults to
#                                  "Developer ID Application" (matches the one
#                                  in your keychain when you have just one)
#   ELFHUB_RELEASE_NOTES_FILE       markdown release notes, shown on the GitHub
#                                  Release and in the app's update window;
#                                  defaults to release-notes/v<version>.md, and
#                                  the script stops when that is missing or empty
# =============================================================================

# ── Configuration ────────────────────────────────────────────────────────────

SCHEME="elfhub"
APP_NAME="${ELFHUB_RELEASE_APP_NAME:-elfhub}"
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
XCODE_PROJECT_PATH="${PROJECT_DIR}/elfhub.xcodeproj"

# The published app's bundle id — final, keep in sync with Config/Shared.xcconfig.
# Passed on the xcodebuild command line so a developer's Config/Local.xcconfig
# (e.g. com.elfhub.os.dev for Xcode builds) can never leak into a release.
RELEASE_BUNDLE_IDENTIFIER="com.elfhub.os"
DEVELOPER_ID_SIGNING_IDENTITY="${ELFHUB_DEVELOPER_ID_IDENTITY:-Developer ID Application}"
BUILD_DIR="${PROJECT_DIR}/build"
ARCHIVE_PATH="${BUILD_DIR}/${APP_NAME}.xcarchive"
EXPORT_DIR="${BUILD_DIR}/export"
DMG_OUTPUT_DIR="${BUILD_DIR}/dmg"
RELEASES_DIR="${PROJECT_DIR}/releases"  # where finished DMGs are kept
# Window background with the "drag to Applications" arrow. Made by
# scripts/dmg/make-dmg-background.swift for the window size and icon
# positions used in step 4 — regenerate it if you change those.
DMG_BACKGROUND="${PROJECT_DIR}/scripts/dmg/dmg-background.tiff"
# The DMG window is built with dmgbuild, which writes the window settings
# itself (create-dmg asks Finder to, and Finder on macOS 26+ silently drops
# the background, icon size and window size). It and its two helper packages
# are pinned with hashes in requirements.txt and installed into a venv in
# ~/Library/Caches — outside build/, which step 1 empties — only for releases.
DMG_SETTINGS_FILE="${PROJECT_DIR}/scripts/dmg/dmg-settings.py"
DMG_TOOLS_REQUIREMENTS_FILE="${PROJECT_DIR}/scripts/dmg/requirements.txt"
DMG_LAYOUT_CHECK_SCRIPT="${PROJECT_DIR}/scripts/dmg/check-dmg-layout.py"
DMG_TOOLS_VENV_DIR="${HOME}/Library/Caches/elfhub-release/dmgbuild-venv"
DMG_TOOLS_PYTHON="${DMG_TOOLS_VENV_DIR}/bin/python3"
# Swift packages are checked out here (kept between runs) so Sparkle's tools
# have a fixed path: generate_keys and sign_update.
SOURCE_PACKAGES_DIR="${BUILD_DIR}/SourcePackages"
SPARKLE_TOOLS_DIR="${SOURCE_PACKAGES_DIR}/artifacts/sparkle/Sparkle/bin"
MAKE_APPCAST_SCRIPT="${PROJECT_DIR}/scripts/sparkle/make-appcast.swift"
APP_INFO_PLIST="${PROJECT_DIR}/elfhub/Info.plist"
APPCAST_FILENAME="appcast.xml"

GITHUB_REPO="${ELFHUB_RELEASE_GITHUB_REPO:?Set ELFHUB_RELEASE_GITHUB_REPO=owner/repo for the repo that hosts releases}"
NOTARY_KEYCHAIN_PROFILE="${ELFHUB_NOTARY_KEYCHAIN_PROFILE:-AC_PASSWORD}"

# --local makes the exact DMG a release would ship (signed, notarized, stapled)
# without creating a GitHub Release, so it can be tested on this Mac first.
# The version and build arguments that follow it work as usual.
IS_LOCAL_ONLY_BUILD=false
if [ "${1:-}" = "--local" ]; then
    IS_LOCAL_ONLY_BUILD=true
    shift
fi

# ── Auto-detect version from latest GitHub Release ──────────────────────────
# Fetches the latest release tag (e.g. "v0.2.0") and build number from GitHub.
# If no arguments are provided, bumps the minor version by one (patch back to 0)
# and the build by 1. Versions always have three numbers: major.minor.patch.
# You can override either or both by passing arguments.

# The app reads its updates from the repository named in SUFeedURL. Releasing to
# any other repository would publish updates no installed app ever looks at.
APP_FEED_URL=$(/usr/libexec/PlistBuddy -c "Print :SUFeedURL" "${APP_INFO_PLIST}" 2>/dev/null || true)
if ! [[ "${APP_FEED_URL}" =~ ^https://github\.com/([^/]+/[^/]+)/releases/ ]]; then
    echo "❌ SUFeedURL in ${APP_INFO_PLIST} isn't a github.com/<owner>/<repo>/releases/… address, so the script can't tell which repository the app checks."
    exit 1
fi
APP_FEED_REPO="${BASH_REMATCH[1]}"
if [ "${GITHUB_REPO}" != "${APP_FEED_REPO}" ]; then
    echo "❌ ELFHUB_RELEASE_GITHUB_REPO is ${GITHUB_REPO}, but the app checks ${APP_FEED_REPO} for updates (SUFeedURL)."
    exit 1
fi

echo "🔍 Checking latest release on GitHub..."

# A failed lookup must stop the script: treating it as "no releases" would
# restart the build numbers at 1, and installed apps would never take the update.
if ! RELEASE_COUNT=$(gh api "repos/${GITHUB_REPO}/releases" --jq 'length'); then
    echo "❌ Couldn't ask GitHub for the releases of ${GITHUB_REPO}. Check 'gh auth status' and your connection."
    exit 1
fi

if [ "${RELEASE_COUNT}" != "0" ]; then
    if ! LATEST_TAG=$(gh release view --repo "${GITHUB_REPO}" --json tagName --jq '.tagName'); then
        echo "❌ Couldn't ask GitHub for the releases of ${GITHUB_REPO}. Check 'gh auth status' and your connection."
        exit 1
    fi
    # Strip the "v" prefix to get the version number (e.g. "v0.2.0" → "0.2.0")
    LATEST_VERSION="${LATEST_TAG#v}"

    # The build number is the latest release's sparkle:version, read from its
    # appcast.xml. Sparkle compares build numbers, so they must only ever go
    # up — counting releases could go backwards after one is deleted, so a
    # release without an appcast stops the script unless a build number was passed.
    PREVIOUS_APPCAST_DIR="$(mktemp -d)"
    LATEST_BUILD=""
    if gh release download "${LATEST_TAG}" --repo "${GITHUB_REPO}" --pattern "${APPCAST_FILENAME}" --dir "${PREVIOUS_APPCAST_DIR}" &>/dev/null; then
        LATEST_BUILD=$(sed -n 's:.*<sparkle\:version>\([0-9][0-9]*\)</sparkle\:version>.*:\1:p' "${PREVIOUS_APPCAST_DIR}/${APPCAST_FILENAME}" | sort -n | tail -1)
    fi
    rm -rf "${PREVIOUS_APPCAST_DIR}"
    if [ -z "${LATEST_BUILD}" ]; then
        if [ $# -ge 2 ]; then
            # The caller named the build number, so the previous one isn't needed.
            LATEST_BUILD=0
        else
            echo "❌ The latest release has no ${APPCAST_FILENAME}, so its build number is unknown. Pass the build number: ./scripts/release.sh <version> <build>"
            exit 1
        fi
    fi

    echo "   Latest release: ${LATEST_TAG} (build ${LATEST_BUILD})"
else
    LATEST_TAG=""
    LATEST_VERSION="0.0.0"
    LATEST_BUILD=0
    echo "   No previous releases found — starting from scratch"
fi

# Determine the next marketing version: minor plus one, patch 0, no carry into
# the major number. e.g. "0.1.0" → "0.2.0", "0.9.0" → "0.10.0"
if [ $# -ge 1 ]; then
    MARKETING_VERSION="$1"
else
    if ! [[ "${LATEST_VERSION}" =~ ^([0-9]+)\.([0-9]+)\.[0-9]+$ ]]; then
        echo "❌ The latest release tag \"${LATEST_TAG}\" isn't a three-part version; pass the version yourself."
        exit 1
    fi
    MAJOR="${BASH_REMATCH[1]}"
    MINOR="${BASH_REMATCH[2]}"
    MARKETING_VERSION="${MAJOR}.$((10#${MINOR} + 1)).0"
fi

# Sparkle and the tag both rely on a plain three-number version.
if ! [[ "${MARKETING_VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "❌ Version \"${MARKETING_VERSION}\" must look like 0.2.0 (three numbers)."
    exit 1
fi

# Determine the next build number: always increment by 1
if [ $# -ge 2 ]; then
    BUILD_NUMBER="$2"
else
    BUILD_NUMBER=$((LATEST_BUILD + 1))
fi

DMG_FILENAME="${APP_NAME}.dmg"
TAG="v${MARKETING_VERSION}"

# ── Source checks ────────────────────────────────────────────────────────────
# The DMG must be built from a commit that is on GitHub, and the release tag must
# point at that same commit, so the published source is the source of the DMG.
# These run before any xcodebuild so a refusal costs nothing.

RELEASE_COMMIT="$(git -C "${PROJECT_DIR}" rev-parse HEAD)"
RELEASE_COMMIT_SHORT="$(git -C "${PROJECT_DIR}" rev-parse --short "${RELEASE_COMMIT}")"

# Untracked files count too: a stray file can be compiled into the app.
if [ -n "$(git -C "${PROJECT_DIR}" status --porcelain)" ]; then
    echo "❌ The working tree has changes. Commit or stash them: a release is built from a commit."
    exit 1
fi

if ! git -C "${PROJECT_DIR}" fetch origin --quiet; then
    echo "❌ Could not fetch origin, so the script cannot tell whether HEAD (${RELEASE_COMMIT_SHORT}) is published."
    exit 1
fi
if [ -z "$(git -C "${PROJECT_DIR}" branch -r --contains "${RELEASE_COMMIT}")" ]; then
    echo "❌ HEAD (${RELEASE_COMMIT_SHORT}) is not on origin. Push it first, so the tag points at published source."
    exit 1
fi

EXISTING_TAG_COMMIT="$(git -C "${PROJECT_DIR}" rev-parse -q --verify "refs/tags/${TAG}^{commit}" || true)"
if [ -n "${EXISTING_TAG_COMMIT}" ] && [ "${EXISTING_TAG_COMMIT}" != "${RELEASE_COMMIT}" ]; then
    EXISTING_TAG_COMMIT_SHORT="$(git -C "${PROJECT_DIR}" rev-parse --short "${EXISTING_TAG_COMMIT}")"
    echo "❌ Tag ${TAG} already exists at ${EXISTING_TAG_COMMIT_SHORT}, not at HEAD."
    exit 1
fi

# ── Safety checks ────────────────────────────────────────────────────────────

# Installed apps only take an update whose build number is higher than theirs.
if ! [[ "${BUILD_NUMBER}" =~ ^[0-9]+$ ]] || [ "${BUILD_NUMBER}" -le "${LATEST_BUILD}" ]; then
    echo "❌ Build number ${BUILD_NUMBER} must be a whole number above the latest release's build (${LATEST_BUILD})."
    exit 1
fi

# Release notes go on the GitHub Release and into the app's update window, so
# every run needs them — a --local build's appcast is what gets published too.
# A file of only spaces and blank lines counts as missing.
RELEASE_NOTES_SOURCE="${ELFHUB_RELEASE_NOTES_FILE:-${PROJECT_DIR}/release-notes/v${MARKETING_VERSION}.md}"
if [ ! -s "${RELEASE_NOTES_SOURCE}" ] || ! grep -q '[^[:space:]]' "${RELEASE_NOTES_SOURCE}"; then
    echo "❌ No release notes at ${RELEASE_NOTES_SOURCE}. They become the GitHub Release text and the app's update window."
    exit 1
fi
# The notes are copied now, so moving or deleting the source during the long
# build and notarization can't fail the run after the DMG is made.
RELEASE_NOTES_SNAPSHOT="$(mktemp -t elfhub-release-notes)"
trap 'rm -f "${RELEASE_NOTES_SNAPSHOT}"' EXIT
cp "${RELEASE_NOTES_SOURCE}" "${RELEASE_NOTES_SNAPSHOT}"

# Every release from 0.3.0 on walks people who update through what changed
# (What's new), or says it has nothing to walk through (a patch release).
# WhatsNewCatalogTests checks the same thing against release-notes/; this
# stops a release whose version the catalog names in neither place.
WHATS_NEW_CATALOG_FILE="${PROJECT_DIR}/elfhub/WhatsNewCatalog.swift"
if [ ! -f "${WHATS_NEW_CATALOG_FILE}" ]; then
    echo "❌ ${WHATS_NEW_CATALOG_FILE} is missing, so the script can't check v${MARKETING_VERSION}'s What's new."
    exit 1
fi
# Read from the catalog itself (WhatsNewCatalog.firstVersionWithWhatsNew).
FIRST_VERSION_WITH_WHATS_NEW=$(sed -n 's/.*static let firstVersionWithWhatsNew = "\([0-9][0-9.]*\)".*/\1/p' "${WHATS_NEW_CATALOG_FILE}" | head -1)
if ! [[ "${FIRST_VERSION_WITH_WHATS_NEW}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "❌ Couldn't read WhatsNewCatalog.firstVersionWithWhatsNew from ${WHATS_NEW_CATALOG_FILE}."
    exit 1
fi
is_version_at_least() {
    local version_to_check="$1" minimum_version="$2"
    local check_major check_minor check_patch minimum_major minimum_minor minimum_patch
    IFS=. read -r check_major check_minor check_patch <<< "${version_to_check}"
    IFS=. read -r minimum_major minimum_minor minimum_patch <<< "${minimum_version}"
    if [ "$((10#${check_major}))" -ne "$((10#${minimum_major}))" ]; then
        [ "$((10#${check_major}))" -gt "$((10#${minimum_major}))" ]; return
    fi
    if [ "$((10#${check_minor}))" -ne "$((10#${minimum_minor}))" ]; then
        [ "$((10#${check_minor}))" -gt "$((10#${minimum_minor}))" ]; return
    fi
    [ "$((10#${check_patch}))" -ge "$((10#${minimum_patch}))" ]
}
if is_version_at_least "${MARKETING_VERSION}" "${FIRST_VERSION_WITH_WHATS_NEW}"; then
    # A release entry: WhatsNewRelease(version: "<version>", pages: …).
    HAS_WHATS_NEW_PAGES=false
    if grep -qF "WhatsNewRelease(version: \"${MARKETING_VERSION}\"" "${WHATS_NEW_CATALOG_FILE}"; then
        HAS_WHATS_NEW_PAGES=true
    fi
    # Or listed in releasesWithoutPages: from its declaration to the first "]".
    IS_LISTED_WITHOUT_PAGES=false
    if awk '/static let releasesWithoutPages/ { inside = 1 } inside { print } inside && /\]/ { exit }' "${WHATS_NEW_CATALOG_FILE}" \
        | grep -qF "\"${MARKETING_VERSION}\""; then
        IS_LISTED_WITHOUT_PAGES=true
    fi
    if [ "${HAS_WHATS_NEW_PAGES}" = false ] && [ "${IS_LISTED_WITHOUT_PAGES}" = false ]; then
        echo "❌ v${MARKETING_VERSION} has no What's new in elfhub/WhatsNewCatalog.swift."
        echo "   Add its pages to WhatsNewCatalog.releases (see \"Release checklist: What's new\" in docs/agents/architecture.md),"
        echo "   or, for a patch release with nothing to walk through, add \"${MARKETING_VERSION}\" to WhatsNewCatalog.releasesWithoutPages."
        exit 1
    fi
    if [ "${HAS_WHATS_NEW_PAGES}" = true ]; then
        echo "   ✅ What's new has pages for v${MARKETING_VERSION}"
    else
        echo "   ✅ v${MARKETING_VERSION} is listed as a release without What's new pages"
    fi
fi

# Sparkle's tools come from the Sparkle package, checked out into
# ${SOURCE_PACKAGES_DIR}; resolving is quick once it's there.
echo "🔑 Checking the Sparkle signing key..."
xcodebuild -resolvePackageDependencies \
    -project "${XCODE_PROJECT_PATH}" \
    -scheme "${SCHEME}" \
    -clonedSourcePackagesDirPath "${SOURCE_PACKAGES_DIR}" \
    >/dev/null
if [ ! -x "${SPARKLE_TOOLS_DIR}/sign_update" ] || [ ! -x "${SPARKLE_TOOLS_DIR}/generate_keys" ]; then
    echo "❌ Sparkle's sign_update / generate_keys weren't found in ${SPARKLE_TOOLS_DIR}."
    exit 1
fi
# generate_keys -p prints the public key of the private key in the Keychain
# (or an error line, still exiting 0), so compare its output, not its status.
KEYCHAIN_PUBLIC_ED_KEY=$("${SPARKLE_TOOLS_DIR}/generate_keys" -p 2>/dev/null | tail -1 || true)
APP_PUBLIC_ED_KEY=$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "${APP_INFO_PLIST}" 2>/dev/null || true)
if [ -z "${APP_PUBLIC_ED_KEY}" ] || [ "${KEYCHAIN_PUBLIC_ED_KEY}" != "${APP_PUBLIC_ED_KEY}" ]; then
    echo "❌ The Sparkle key in your Keychain doesn't match SUPublicEDKey in elfhub/Info.plist."
    echo "   Keychain: ${KEYCHAIN_PUBLIC_ED_KEY:-none}"
    echo "   App:      ${APP_PUBLIC_ED_KEY:-none}"
    echo "   Import the backed-up key with: ${SPARKLE_TOOLS_DIR}/generate_keys -f <backup file>"
    echo "   (Changing SUPublicEDKey instead would stop every installed copy from updating.)"
    exit 1
fi
echo "   ✅ Keychain key matches the app"

# The DMG window's background and tools, checked now so a missing piece stops
# the release before the long archive step rather than after it.
echo "💿 Checking the DMG tools..."
if [ ! -f "${DMG_BACKGROUND}" ]; then
    echo "❌ ${DMG_BACKGROUND} is missing — the DMG window would have no drag-to-Applications arrow."
    echo "   Make it with: swift scripts/dmg/make-dmg-background.swift"
    exit 1
fi
if ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' 2>/dev/null; then
    echo "❌ The DMG tools need Python 3.10 or later (found: $(python3 --version 2>&1 || echo none))."
    echo "   Install it with: brew install python"
    exit 1
fi
# (Re)install when the venv is missing or requirements.txt changed since the
# last install; a copy of the installed requirements sits in the venv.
INSTALLED_DMG_TOOLS_REQUIREMENTS="${DMG_TOOLS_VENV_DIR}/installed-requirements.txt"
if [ ! -x "${DMG_TOOLS_PYTHON}" ] || ! cmp -s "${DMG_TOOLS_REQUIREMENTS_FILE}" "${INSTALLED_DMG_TOOLS_REQUIREMENTS}"; then
    echo "   Installing the pinned DMG tools into ${DMG_TOOLS_VENV_DIR}..."
    rm -rf "${DMG_TOOLS_VENV_DIR}"
    mkdir -p "$(dirname "${DMG_TOOLS_VENV_DIR}")"
    python3 -m venv "${DMG_TOOLS_VENV_DIR}"
    "${DMG_TOOLS_PYTHON}" -m pip install --quiet --disable-pip-version-check \
        --require-hashes --only-binary :all: -r "${DMG_TOOLS_REQUIREMENTS_FILE}"
    cp "${DMG_TOOLS_REQUIREMENTS_FILE}" "${INSTALLED_DMG_TOOLS_REQUIREMENTS}"
fi
echo "   ✅ dmgbuild $("${DMG_TOOLS_PYTHON}" -c 'import importlib.metadata; print(importlib.metadata.version("dmgbuild"))') ready"

# Check if this tag already exists on GitHub to prevent accidental duplicates
if gh release view "${TAG}" --repo "${GITHUB_REPO}" &>/dev/null; then
    echo ""
    echo "❌ Release ${TAG} already exists on GitHub!"
    echo "   https://github.com/${GITHUB_REPO}/releases/tag/${TAG}"
    echo ""
    echo "   To release a new version, either:"
    echo "     • Run without arguments to auto-bump: ./scripts/release.sh"
    echo "     • Specify a higher version: ./scripts/release.sh $(echo "${MARKETING_VERSION}" | awk -F. '{ printf "%d.%d.0", $1, $2 + 1 }')"
    echo "     • Delete the existing release first: gh release delete ${TAG} --repo ${GITHUB_REPO} --yes"
    exit 1
fi

echo ""
if [ "${IS_LOCAL_ONLY_BUILD}" = true ]; then
    echo "🧪 Building ${APP_NAME} v${MARKETING_VERSION} (build ${BUILD_NUMBER}) for local testing — nothing will be published"
else
    echo "🚀 Releasing ${APP_NAME} v${MARKETING_VERSION} (build ${BUILD_NUMBER})"
fi
echo "   Previous: ${LATEST_TAG:-none}"
echo ""

# Confirm with the user before proceeding
read -p "   Proceed? (y/N) " -n 1 -r
echo ""
if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    echo "   Aborted."
    exit 0
fi
echo ""

# ── Step 1: Clean build directory ────────────────────────────────────────────

echo "🧹 Cleaning build directory and stale DMGs..."
# Everything in build/ except the package checkouts (Sparkle's tools live there).
find "${BUILD_DIR}" -mindepth 1 -maxdepth 1 ! -name "$(basename "${SOURCE_PACKAGES_DIR}")" -exec rm -rf {} + 2>/dev/null || true
# Remove the previous DMG (dmgbuild won't write over it), any temp DMGs an
# older create-dmg run left behind (rw.*.dmg), and the previous appcast and notes.
rm -f "${RELEASES_DIR}"/rw.*.dmg "${RELEASES_DIR}/${DMG_FILENAME}" "${RELEASES_DIR}/${APPCAST_FILENAME}" "${RELEASES_DIR}/release-notes.md"
mkdir -p "${BUILD_DIR}" "${EXPORT_DIR}" "${DMG_OUTPUT_DIR}" "${RELEASES_DIR}"

# ── Step 2: Archive ──────────────────────────────────────────────────────────

echo "📦 Archiving ${RELEASE_BUNDLE_IDENTIFIER}..."
# -allowProvisioningUpdates lets xcodebuild use the Xcode account to register
# the bundle id and fetch signing assets, as Xcode does for builds in the IDE.
xcodebuild archive \
    -project "${XCODE_PROJECT_PATH}" \
    -scheme "${SCHEME}" \
    -archivePath "${ARCHIVE_PATH}" \
    -clonedSourcePackagesDirPath "${SOURCE_PACKAGES_DIR}" \
    -allowProvisioningUpdates \
    ELFHUB_BUNDLE_IDENTIFIER="${RELEASE_BUNDLE_IDENTIFIER}" \
    MARKETING_VERSION="${MARKETING_VERSION}" \
    CURRENT_PROJECT_VERSION="${BUILD_NUMBER}" \
    2>&1 | tail -5

echo "✅ Archive created"

# ── Step 3: Export (signed with Developer ID) ────────────────────────────────

# Create an export options plist for Developer ID distribution.
# This tells xcodebuild to sign with your Developer ID Application certificate.
# It does not notarize — "destination: export" only writes the signed .app.
# Notarization happens in step 5, on the DMG, and covers the app inside it.
EXPORT_OPTIONS="${BUILD_DIR}/ExportOptions.plist"
cat > "${EXPORT_OPTIONS}" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>developer-id</string>
    <key>destination</key>
    <string>export</string>
</dict>
</plist>
PLIST

echo "📤 Exporting (signing with Developer ID)..."
xcodebuild -exportArchive \
    -archivePath "${ARCHIVE_PATH}" \
    -exportPath "${EXPORT_DIR}" \
    -exportOptionsPlist "${EXPORT_OPTIONS}" \
    -allowProvisioningUpdates \
    2>&1 | tail -5

echo "✅ Export complete (signed with Developer ID)"

# The update settings must be in the shipped app, and Sparkle's helpers
# (Autoupdate, Updater.app, its XPC services) must carry the same Developer ID
# signature as the app, or updates fail to install.
EXPORTED_APP_PATH="${EXPORT_DIR}/${APP_NAME}.app"
EXPORTED_APP_INFO_PLIST="${EXPORTED_APP_PATH}/Contents/Info.plist"
for REQUIRED_SPARKLE_KEY in SUFeedURL SUPublicEDKey SUEnableAutomaticChecks; do
    if ! /usr/libexec/PlistBuddy -c "Print :${REQUIRED_SPARKLE_KEY}" "${EXPORTED_APP_INFO_PLIST}" &>/dev/null; then
        echo "❌ ${REQUIRED_SPARKLE_KEY} is missing from the exported app's Info.plist."
        exit 1
    fi
done
if [ ! -d "${EXPORTED_APP_PATH}/Contents/Frameworks/Sparkle.framework" ]; then
    echo "❌ Sparkle.framework isn't embedded in the exported app."
    exit 1
fi
codesign --verify --deep --strict "${EXPORTED_APP_PATH}"
echo "✅ Update settings present and every nested signature checks out"

# ── Step 4: Create and sign the DMG ──────────────────────────────────────────

DMG_PATH="${RELEASES_DIR}/${DMG_FILENAME}"

# Finder opens the DMG's window when people open the file: the app on the
# left, the Applications folder on the right and the background's arrow and
# "Drag elfhub to Applications" caption between them. dmgbuild lays it out
# from scripts/dmg/dmg-settings.py (window size, icon size and positions —
# they must match the drawing in scripts/dmg/make-dmg-background.swift) and
# gives the volume the app's icon.
echo "💿 Creating DMG..."
"${DMG_TOOLS_PYTHON}" -m dmgbuild \
    -s "${DMG_SETTINGS_FILE}" \
    -D app_path="${EXPORT_DIR}/${APP_NAME}.app" \
    -D background="${DMG_BACKGROUND}" \
    "${APP_NAME}" \
    "${DMG_PATH}"

# Stop here, before the slow notarization, if the DMG wouldn't open to that
# window. (The 2026-11-18 DMG opened as a plain white window: create-dmg's
# Finder step saved only the icon positions and still reported success.)
"${DMG_TOOLS_PYTHON}" "${DMG_LAYOUT_CHECK_SCRIPT}" "${DMG_PATH}" "${APP_NAME}"

echo "🔏 Signing DMG with \"${DEVELOPER_ID_SIGNING_IDENTITY}\"..."
codesign --sign "${DEVELOPER_ID_SIGNING_IDENTITY}" --timestamp "${DMG_PATH}"
codesign --verify --strict "${DMG_PATH}"

echo "✅ DMG created and signed: ${DMG_PATH}"

# ── Step 5: Notarize the DMG ─────────────────────────────────────────────────
# The .app inside the DMG is already signed with Developer ID, but the DMG
# itself needs to be submitted to Apple for notarization so Gatekeeper
# allows users to open it without the "Apple could not verify" warning.
# Requires stored credentials: xcrun notarytool store-credentials "${NOTARY_KEYCHAIN_PROFILE}"

echo "🔏 Notarizing DMG with Apple (this may take a few minutes)..."
xcrun notarytool submit "${DMG_PATH}" \
    --keychain-profile "${NOTARY_KEYCHAIN_PROFILE}" \
    --wait

echo "📎 Stapling notarization ticket to DMG..."
xcrun stapler staple "${DMG_PATH}"

echo "✅ DMG notarized and stapled"

# ── Step 6: Sign the update for Sparkle and write the appcast ────────────────
# Stapling changed the DMG, so the EdDSA signature is made only now, on the
# exact file people download. Installed apps check it against SUPublicEDKey.

echo "✍️  Signing the DMG for Sparkle and writing ${APPCAST_FILENAME}..."
DMG_ED_SIGNATURE=$("${SPARKLE_TOOLS_DIR}/sign_update" -p "${DMG_PATH}")
DMG_LENGTH_IN_BYTES=$(stat -f%z "${DMG_PATH}")
# Sparkle wants a three-part version ("14.2" → "14.2.0").
APP_MINIMUM_SYSTEM_VERSION=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "${EXPORTED_APP_INFO_PLIST}")
while [ "$(echo "${APP_MINIMUM_SYSTEM_VERSION}" | tr -cd '.' | wc -c | tr -d ' ')" -lt 2 ]; do
    APP_MINIMUM_SYSTEM_VERSION="${APP_MINIMUM_SYSTEM_VERSION}.0"
done

RELEASE_NOTES_PATH="${RELEASES_DIR}/release-notes.md"
cp "${RELEASE_NOTES_SNAPSHOT}" "${RELEASE_NOTES_PATH}"

APPCAST_PATH="${RELEASES_DIR}/${APPCAST_FILENAME}"
swift "${MAKE_APPCAST_SCRIPT}" \
    --version "${MARKETING_VERSION}" \
    --build "${BUILD_NUMBER}" \
    --download-url "https://github.com/${GITHUB_REPO}/releases/download/${TAG}/${DMG_FILENAME}" \
    --ed-signature "${DMG_ED_SIGNATURE}" \
    --length "${DMG_LENGTH_IN_BYTES}" \
    --minimum-system-version "${APP_MINIMUM_SYSTEM_VERSION}" \
    --notes-file "${RELEASE_NOTES_PATH}" \
    --output "${APPCAST_PATH}"

# Prove the signature verifies with the key the app ships with.
"${SPARKLE_TOOLS_DIR}/sign_update" --verify "${DMG_PATH}" "${DMG_ED_SIGNATURE}"
echo "✅ Update signed and appcast written"

# ── Step 7: Create GitHub Release ────────────────────────────────────────────
# Publishing as --latest moves releases/latest/download/appcast.xml, which is
# what every installed copy checks — that's the moment the update goes out.

if [ "${IS_LOCAL_ONLY_BUILD}" = true ]; then
    echo ""
    echo "═══════════════════════════════════════════════════════════════"
    echo "🧪 Local build v${MARKETING_VERSION} (build ${BUILD_NUMBER}) ready — nothing was published"
    echo ""
    echo "   DMG:      ${DMG_PATH}"
    echo "   Appcast:  ${APPCAST_PATH}"
    echo "   Notes:    ${RELEASE_NOTES_PATH}"
    echo ""
    echo "   Test it, then tag the commit it was built from and publish these exact files with:"
    echo "   git -C \"${PROJECT_DIR}\" tag ${TAG} ${RELEASE_COMMIT} && git -C \"${PROJECT_DIR}\" push origin refs/tags/${TAG}"
    echo "   gh release create ${TAG} \"${DMG_PATH}\" \"${APPCAST_PATH}\" --repo ${GITHUB_REPO} --verify-tag --title v${MARKETING_VERSION} --notes-file \"${RELEASE_NOTES_PATH}\" --latest"
    echo "═══════════════════════════════════════════════════════════════"
    exit 0
fi

# Tag the exact commit the DMG was built from (never `git push --tags`), so gh
# doesn't tag whatever the remote branch happens to point at.
if [ -z "${EXISTING_TAG_COMMIT}" ]; then
    git -C "${PROJECT_DIR}" tag "${TAG}" "${RELEASE_COMMIT}"
fi
git -C "${PROJECT_DIR}" push origin "refs/tags/${TAG}"

echo "🏷️  Creating GitHub Release ${TAG}..."
gh release create "${TAG}" "${DMG_PATH}" "${APPCAST_PATH}" \
    --repo "${GITHUB_REPO}" \
    --verify-tag \
    --title "v${MARKETING_VERSION}" \
    --notes-file "${RELEASE_NOTES_PATH}" \
    --latest

echo ""
echo "═══════════════════════════════════════════════════════════════"
echo "✅ Release v${MARKETING_VERSION} (build ${BUILD_NUMBER}) complete!"
echo ""
echo "   DMG:      ${DMG_PATH}"
echo "   Release:  https://github.com/${GITHUB_REPO}/releases/tag/${TAG}"
echo ""
echo "   Download URL (always latest):"
echo "   https://github.com/${GITHUB_REPO}/releases/latest/download/${DMG_FILENAME}"
echo "   Update feed the app reads:"
echo "   https://github.com/${GITHUB_REPO}/releases/latest/download/${APPCAST_FILENAME}"
echo "═══════════════════════════════════════════════════════════════"
