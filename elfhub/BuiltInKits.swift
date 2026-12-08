//
//  BuiltInKits.swift
//  elfhub
//
//  The kits shipped inside elfhub, installed into the Kits folder (and
//  refreshed) at launch by KitLibrary.installBuiltInKits. Kept as text in
//  code, not as bundle resources: the app's resources are copied flat, so
//  every kit's KIT.md and run.sh would collide. Elfs never change them.
//
//  chrome — load-extension: loads elfhub's own extension into a Chromium
//  browser that uses Chrome's extensions page (Chrome, Chromium, Brave,
//  Vivaldi). Run by "Set up for me" in onboarding and Settings, and by an
//  Elf through the `kit` tool. The page's controls are found by their DOM
//  ids (devMode, loadUnpacked), which no language changes; the folder
//  picker's parts by role (KitNamedElement).
//

import Foundation

nonisolated enum BuiltInKits {
    static let all: [BuiltInKit] = [chrome]

    static let chromeLoadExtensionReference = KitCommandReference(kitSlug: "chrome", commandSlug: "load-extension")!

    static let chrome = BuiltInKit(
        slug: "chrome",
        files: [
            Kit.fileName: chromeKitMarkdown,
            "\(Kit.commandsFolderName)/load-extension/\(KitCommand.fileName)": chromeLoadExtensionCommandMarkdown,
            "\(Kit.commandsFolderName)/load-extension/\(KitCommand.scriptFileName)": chromeLoadExtensionScript,
        ]
    )

    static let chromeKitMarkdown = #"""
    ---
    name: Chrome
    description: Set up Chromium browsers that use Chrome's own extensions page (Chrome, Chromium, Brave, Vivaldi).
    apps: "com.google.Chrome, com.google.Chrome.beta, com.google.Chrome.canary, org.chromium.Chromium, com.brave.Browser, com.vivaldi.Vivaldi"
    version: 1
    author: elfhub
    source: built-in
    format_version: 1
    ---

    Built into elfhub. Its commands find the extensions page's controls by their DOM ids, so they work in any language.
    """#

    static let chromeLoadExtensionCommandMarkdown = #"""
    ---
    name: Load elfhub's extension
    description: Loads elfhub's browser extension into the browser, turning on Developer mode first when it's off.
    kind: screen
    inputs: |
      folder: the extension folder elfhub wrote (Application Support/elfhub/BrowserExtension)
      browser: optional bundle id of the browser; com.google.Chrome when left out
    done_when: the extension connects to elfhub from that browser
    timeout: 60
    ---

    By hand: open chrome://extensions, turn on Developer mode at the top right, click Load unpacked, press ⌘⇧G, paste the folder's path, press Return, then Select.
    """#

    static let chromeLoadExtensionScript = #"""
    #!/bin/sh
    # Loads elfhub's extension into a Chromium browser through elfhub's own
    # screen steps ($ELFHUB_ACT): real clicks, checked before each one.
    set -u
    BROWSER="${ELFHUB_INPUT_BROWSER:-com.google.Chrome}"
    FOLDER="$ELFHUB_INPUT_FOLDER"
    act() { "$ELFHUB_ACT" "$@"; }

    act progress "Opening the extensions page…"
    act open-url --app "$BROWSER" "chrome://extensions" || exit 1
    # The switch is there once the page has built its controls.
    act wait --app "$BROWSER" --dom-id devMode --timeout 10 || exit 1

    act progress "Turning on Developer mode…"
    DEVELOPER_MODE=$(act state --app "$BROWSER" --dom-id devMode 2>/dev/null || echo unknown)
    if [ "$DEVELOPER_MODE" != "on" ]; then
      # Load unpacked shows only in Developer mode, so it tells when the
      # switch itself can't say.
      if [ "$DEVELOPER_MODE" = "off" ] || ! act wait --app "$BROWSER" --dom-id loadUnpacked --timeout 2 2>/dev/null; then
        act click --app "$BROWSER" --dom-id devMode || exit 1
        act wait --app "$BROWSER" --dom-id loadUnpacked --timeout 5 || exit 1
      fi
    fi

    act progress "Opening Load unpacked…"
    act click --app "$BROWSER" --dom-id loadUnpacked || exit 1
    act wait --app "$BROWSER" --open-panel --timeout 10 || exit 1

    act progress "Going to the extension's folder…"
    act keys --app "$BROWSER" cmd+shift+g || exit 1
    act wait --app "$BROWSER" --go-to-folder-field --timeout 5 || exit 1
    act keys --app "$BROWSER" cmd+a || exit 1
    act type --app "$BROWSER" "$FOLDER" || exit 1
    act keys --app "$BROWSER" return || exit 1
    act wait --app "$BROWSER" --go-to-folder-field --gone --timeout 5 || exit 1

    act progress "Selecting the folder…"
    act keys --app "$BROWSER" return || exit 1
    act wait --app "$BROWSER" --open-panel --gone --timeout 5 || exit 1

    act progress "Waiting for the extension to connect…"
    act check browser-extension-connected --app "$BROWSER" --timeout 15 || exit 1
    echo "Loaded elfhub's extension; it's connected."
    """#
}
