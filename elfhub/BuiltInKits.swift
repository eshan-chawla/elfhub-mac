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
//  picker's parts by role (KitNamedElement). The folder is always elfhub's
//  own, given by the runner (ELFHUB_EXTENSION_FOLDER; there is no folder
//  input), and all three scripts refuse a browser not on the known list. It
//  ends by turning on "Allow User Scripts" when it can (a failure there still
//  leaves it loaded).
//
//  chrome — allow-user-scripts: turns on "Allow User Scripts" on elfhub's
//  extension's details page (its row's DOM id, allow-user-scripts), which
//  Chrome 138 and later need before the extension may run kits' page
//  commands. Before 138, Developer mode is enough, and it's on already.
//
//  chrome — reload-extension: presses Chrome's own Reload button on the
//  extensions page (DOM id dev-reload-button, shown only on extensions
//  loaded unpacked, as elfhub's is), for an extension too old to reload
//  itself when Settings' Reload button asks. With more than one unpacked
//  extension, the first one's button is the one found.
//

import Foundation

nonisolated enum BuiltInKits {
    static let all: [BuiltInKit] = [chrome]

    static let chromeLoadExtensionReference = KitCommandReference(kitSlug: "chrome", commandSlug: "load-extension")!
    static let chromeAllowUserScriptsReference = KitCommandReference(kitSlug: "chrome", commandSlug: "allow-user-scripts")!
    static let chromeReloadExtensionReference = KitCommandReference(kitSlug: "chrome", commandSlug: "reload-extension")!

    static let chrome = BuiltInKit(
        slug: "chrome",
        files: [
            Kit.fileName: chromeKitMarkdown,
            "\(Kit.commandsFolderName)/load-extension/\(KitCommand.fileName)": chromeLoadExtensionCommandMarkdown,
            "\(Kit.commandsFolderName)/load-extension/\(KitCommand.scriptFileName)": chromeLoadExtensionScript,
            "\(Kit.commandsFolderName)/allow-user-scripts/\(KitCommand.fileName)": chromeAllowUserScriptsCommandMarkdown,
            "\(Kit.commandsFolderName)/allow-user-scripts/\(KitCommand.scriptFileName)": chromeAllowUserScriptsScript,
            "\(Kit.commandsFolderName)/reload-extension/\(KitCommand.fileName)": chromeReloadExtensionCommandMarkdown,
            "\(Kit.commandsFolderName)/reload-extension/\(KitCommand.scriptFileName)": chromeReloadExtensionScript,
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
    description: Loads elfhub's browser extension into the browser, turning on Developer mode first when it's off, then lets it run page commands.
    kind: screen
    inputs: |
      browser: optional bundle id of the browser; com.google.Chrome when left out
    done_when: the extension connects to elfhub from that browser
    timeout: 90
    ---

    By hand: open chrome://extensions, turn on Developer mode at the top right, click Load unpacked, press ⌘⇧G, paste ~/Library/Application Support/elfhub/BrowserExtension, press Return, then Select. Then on the extension's Details, turn on Allow User Scripts.
    """#

    static let chromeLoadExtensionScript = #"""
    #!/bin/sh
    # Loads elfhub's extension into a Chromium browser through elfhub's own
    # screen steps (the act wrapper): real clicks, checked before each one.
    set -u
    BROWSER="${ELFHUB_INPUT_BROWSER:-com.google.Chrome}"
    case "$BROWSER" in
      \#(supportedBrowserCasePattern)) ;;
      *) echo "$BROWSER isn't a browser this command can set up." >&2; exit 1 ;;
    esac
    FOLDER="${ELFHUB_EXTENSION_FOLDER:-}"
    [ -n "$FOLDER" ] || { echo "elfhub didn't say where its extension is." >&2; exit 1; }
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

    # Kits' page commands need "Allow User Scripts" (Chrome 138 and later).
    # The extension is loaded either way, so a browser without the switch,
    # or a step that doesn't work, still ends the run as done.
    if act check browser-extension-user-scripts --app "$BROWSER" --timeout 2 2>/dev/null; then
      echo "Loaded elfhub's extension; it's connected."
      exit 0
    fi
    act progress "Letting it run page commands…"
    if act open-url --app "$BROWSER" "\#(extensionDetailsAddress)" 2>/dev/null \
      && act wait --app "$BROWSER" --dom-id allow-user-scripts --timeout 5 2>/dev/null \
      && act click --app "$BROWSER" --dom-id allow-user-scripts 2>/dev/null \
      && act check browser-extension-user-scripts --app "$BROWSER" --timeout 5 2>/dev/null; then
      echo "Loaded elfhub's extension; it's connected and may run your kits' page commands."
    else
      echo "Loaded elfhub's extension; it's connected. For kits' page commands, turn on Allow User Scripts on its Details."
    fi
    """#

    /// The browsers the Chrome kit may set up (the ones with automatic setup),
    /// sorted so the built-in scripts, trusted by their hash, are the same on every launch.
    static let supportedBrowserCasePattern: String =
        ChromiumBrowserList.KnownBrowser.bundleIdentifiersWithAutomaticSetup.sorted().joined(separator: "|")

    /// elfhub's extension's details page, where "Allow User Scripts" is.
    static let extensionDetailsAddress = KitPageCodeRules.extensionDetailsAddress

    static let chromeAllowUserScriptsCommandMarkdown = #"""
    ---
    name: Let elfhub's extension run page commands
    description: Turns on Allow User Scripts for elfhub's extension, so kits' page commands can run in this browser (Chrome 138 and later need it).
    kind: screen
    inputs: |
      browser: optional bundle id of the browser; com.google.Chrome when left out
    done_when: the extension says it may run page commands
    timeout: 40
    ---

    By hand: open elfhub's extension's details (chrome://extensions, then Details on elfhub) and turn on Allow User Scripts. Before Chrome 138 there's no such switch: Developer mode does it.
    """#

    static let chromeReloadExtensionCommandMarkdown = #"""
    ---
    name: Reload elfhub's extension
    description: Reloads elfhub's extension from the browser's extensions page, so a new version elfhub wrote takes effect.
    kind: screen
    inputs: |
      browser: optional bundle id of the browser; com.google.Chrome when left out
    done_when: the extension connects to elfhub again
    timeout: 40
    ---

    By hand: open chrome://extensions and press the round arrow (Reload) on elfhub's extension.
    """#

    static let chromeReloadExtensionScript = #"""
    #!/bin/sh
    # Presses Chrome's Reload button on elfhub's extension through elfhub's
    # own screen steps (the act wrapper). Chrome shows it only on extensions
    # loaded unpacked, with Developer mode on.
    set -u
    BROWSER="${ELFHUB_INPUT_BROWSER:-com.google.Chrome}"
    case "$BROWSER" in
      \#(supportedBrowserCasePattern)) ;;
      *) echo "$BROWSER isn't a browser this command can set up." >&2; exit 1 ;;
    esac
    act() { "$ELFHUB_ACT" "$@"; }

    act progress "Opening the extensions page…"
    act open-url --app "$BROWSER" "chrome://extensions" || exit 1
    act wait --app "$BROWSER" --dom-id devMode --timeout 10 || exit 1
    act wait --app "$BROWSER" --dom-id dev-reload-button --timeout 5 || exit 1
    act progress "Reloading elfhub's extension…"
    act click --app "$BROWSER" --dom-id dev-reload-button || exit 1
    act check browser-extension-connected --app "$BROWSER" --timeout 15 || exit 1
    echo "Reloaded elfhub's extension."
    """#

    static let chromeAllowUserScriptsScript = #"""
    #!/bin/sh
    # Turns on "Allow User Scripts" for elfhub's extension through elfhub's
    # own screen steps (the act wrapper). Its row is found by its DOM id.
    set -u
    BROWSER="${ELFHUB_INPUT_BROWSER:-com.google.Chrome}"
    case "$BROWSER" in
      \#(supportedBrowserCasePattern)) ;;
      *) echo "$BROWSER isn't a browser this command can set up." >&2; exit 1 ;;
    esac
    act() { "$ELFHUB_ACT" "$@"; }

    act check browser-extension-connected --app "$BROWSER" --timeout 5 || exit 1
    if act check browser-extension-user-scripts --app "$BROWSER" --timeout 1 2>/dev/null; then
      echo "elfhub's extension may already run page commands in this browser."
      exit 0
    fi
    act progress "Opening the extension's details…"
    act open-url --app "$BROWSER" "\#(extensionDetailsAddress)" || exit 1
    act wait --app "$BROWSER" --dom-id allow-user-scripts --timeout 10 || exit 1
    act progress "Turning on Allow User Scripts…"
    act click --app "$BROWSER" --dom-id allow-user-scripts || exit 1
    act check browser-extension-user-scripts --app "$BROWSER" --timeout 10 || exit 1
    echo "elfhub's extension may now run your kits' page commands in this browser."
    """#
}
