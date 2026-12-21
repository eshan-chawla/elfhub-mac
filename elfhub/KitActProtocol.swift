//
//  KitActProtocol.swift
//  elfhub
//
//  The steps a screen command's run.sh asks elfhub for, through
//  `"$ELFHUB_ACT" <step> …` (KitActCommandLine sends each one to the
//  running app over KitActServer's socket, where KitScreenActionExecutor
//  performs it). Requests and responses are JSON in the native-messaging
//  framing. Pure, so the argument parsing is unit-tested.
//
//    open-url  --app <bundle id> <address>
//    open-app  --app <bundle id>                    opens or brings it to the front
//    wait      --app <bundle id> <element> [--gone] [--timeout <seconds>]
//    state     --app <bundle id> <element>          prints on or off
//    click     --app <bundle id> <element> [--count 2|3] [--right] [--keys cmd,shift]
//    hover     --app <bundle id> <element>          moves the pointer onto it
//    drag      --app <bundle id> <element> (--to-dom-id … | --to-role … --to-title … | --to-window-point x,y | --by dx,dy)
//    keys      --app <bundle id> <combo>            cmd+shift+g, return
//    type      --app <bundle id> <text>
//    menu      --app <bundle id> <menu> <item> [<item in its submenu>…]
//                                                 chooses an app's menu command by its path
//    check     frontmost --app <bundle id>
//    check     page-address --app <bundle id> --prefix <address> [--timeout <seconds>]
//    check     browser-extension-connected --app <bundle id> [--timeout <seconds>]
//    check     browser-extension-user-scripts --app <bundle id> [--timeout <seconds>]
//                                                 the extension may run page commands
//    progress  <text>                               shown while the command runs
//
//  <element> is --dom-id <id>, or --role <AXRole> and/or --title <name>
//  (with --near <x,y>, in the same points, to pick the one nearest that
//  spot of several controls with that role and name),
//  or --window-point <x,y> (points from the top-left of the app's window,
//  for a control with no id or name; with --role, only when that's what's
//  there), or one of the folder picker's parts: --open-panel,
//  --go-to-folder-field.
//

import CoreGraphics
import Foundation

nonisolated enum KitActStep: String, Codable, CaseIterable, Sendable {
    case openURL = "open-url"
    case openApp = "open-app"
    case wait
    case state
    case click
    case hover
    case drag
    case keys
    case type
    /// An app's menu command by its path ("Format" "Font" "Bold"), chosen
    /// through Accessibility (MenuBarPathResolver): no pointer, no keys.
    case menu
    case check
    case progress
}

/// The parts of the macOS open panel a script can wait for (they have no
/// DOM id or stable title).
nonisolated enum KitNamedElement: String, Codable, Sendable {
    case openPanel = "open-panel"
    case goToFolderField = "go-to-folder-field"
}

nonisolated enum KitActCheck: String, Codable, Sendable {
    case frontmost
    case pageAddress = "page-address"
    case browserExtensionConnected = "browser-extension-connected"
    case browserExtensionUserScripts = "browser-extension-user-scripts"
}

/// Which element a step means: by DOM id (no language changes it), else
/// by role and title, or a named part of the folder picker.
nonisolated struct KitElementLocator: Codable, Equatable, Sendable {
    var domIdentifier: String?
    var role: String?
    var title: String?
    var namedElement: KitNamedElement?
    /// Points from the top-left of the app's window (main, else focused):
    /// the last resort for a control with no id or name.
    var windowPointX: Double?
    var windowPointY: Double?
    /// Where the control was when the step was recorded (same coordinates),
    /// for a role-and-title locator: of several matching controls, the one
    /// nearest this spot is meant. Optional, so a locator written without
    /// it still decodes.
    var nearWindowPointX: Double?
    var nearWindowPointY: Double?

    init(
        domIdentifier: String? = nil,
        role: String? = nil,
        title: String? = nil,
        namedElement: KitNamedElement? = nil,
        windowPoint: CGPoint? = nil,
        nearWindowPoint: CGPoint? = nil
    ) {
        self.domIdentifier = domIdentifier
        self.role = role
        self.title = title
        self.namedElement = namedElement
        self.windowPointX = windowPoint.map { Double($0.x) }
        self.windowPointY = windowPoint.map { Double($0.y) }
        self.nearWindowPointX = nearWindowPoint.map { Double($0.x) }
        self.nearWindowPointY = nearWindowPoint.map { Double($0.y) }
    }

    var windowPoint: CGPoint? {
        guard let windowPointX, let windowPointY else { return nil }
        return CGPoint(x: windowPointX, y: windowPointY)
    }

    var nearWindowPoint: CGPoint? {
        guard let nearWindowPointX, let nearWindowPointY else { return nil }
        return CGPoint(x: nearWindowPointX, y: nearWindowPointY)
    }

    /// `nearWindowPoint` is not counted: it only narrows a role or title.
    var isEmpty: Bool {
        domIdentifier == nil && role == nil && title == nil && namedElement == nil && windowPoint == nil
    }
}

/// How a click is made: how many times, which button, which keys held.
nonisolated struct KitClickStyle: Codable, Equatable, Sendable {
    var clickCount = 1
    var usesRightButton = false
    /// cmd, shift, opt, ctrl or fn, held around the click.
    var heldModifierKeys: [String] = []

    static let single = KitClickStyle()
    static let modifierKeyNames: Set<String> = ["cmd", "shift", "opt", "ctrl", "fn"]

    var isSingle: Bool { self == .single }

    /// "--count 2 --right --keys cmd,shift", for the scripts elfhub writes.
    var argumentsText: String {
        var argumentParts: [String] = []
        if clickCount > 1 { argumentParts.append("--count \(clickCount)") }
        if usesRightButton { argumentParts.append("--right") }
        if !heldModifierKeys.isEmpty { argumentParts.append("--keys " + heldModifierKeys.joined(separator: ",")) }
        return argumentParts.joined(separator: " ")
    }
}

nonisolated struct KitActRequest: Codable, Equatable, Sendable {
    var token: String
    var step: KitActStep
    var applicationBundleIdentifier: String?
    var locator: KitElementLocator?
    /// The address, key combo, text to type or progress line.
    var text: String?
    var check: KitActCheck?
    var addressPrefix: String?
    var waitsUntilGone = false
    var timeoutInSeconds: Double?
    /// A click's count, button and held keys (nil: a single left click).
    var clickStyle: KitClickStyle?
    /// Where a drag lets go: on this element…
    var dropLocator: KitElementLocator?
    /// …or this many points from where it started.
    var dragOffsetX: Double?
    var dragOffsetY: Double?
    /// A menu step's titles, the menu's first: a menu and an item at least.
    var menuPath: [String]?

    /// The longest a wait or check may take, whatever the script asks.
    static let maximumWaitInSeconds = 30.0
    static let defaultWaitInSeconds = 5.0
}

nonisolated struct KitActResponse: Codable, Equatable, Sendable {
    var ok: Bool
    /// What `state` read ("on" / "off").
    var value: String?
    /// Why the step wasn't done, in plain words for the script's stderr.
    var error: String?

    static func failure(_ reason: String) -> KitActResponse {
        KitActResponse(ok: false, value: nil, error: reason)
    }

    static let success = KitActResponse(ok: true, value: nil, error: nil)
}

/// `elfhub act`'s arguments as a request.
nonisolated enum KitActArguments {
    nonisolated struct UsageError: Error, Equatable {
        let message: String
    }

    static let usage = """
    usage: elfhub act <step> …
      open-url --app <bundle id> <address>
      open-app --app <bundle id>
      wait     --app <bundle id> <element> [--gone] [--timeout <seconds>]
      state    --app <bundle id> <element>
      click    --app <bundle id> <element> [--count 2|3] [--right] [--keys cmd,shift]
      hover    --app <bundle id> <element>
      drag     --app <bundle id> <element> (--to-dom-id <id> | --to-role <AXRole> --to-title <name> | --to-window-point <x,y> | --by <dx,dy>)
      keys     --app <bundle id> <combo>
      type     --app <bundle id> <text>
      menu     --app <bundle id> <menu> <item> [<item in its submenu>…]
      check    frontmost | page-address --prefix <address> | browser-extension-connected | browser-extension-user-scripts  --app <bundle id> [--timeout <seconds>]
      progress <text>
    <element>: --dom-id <id> | --role <AXRole> --title <name> [--near <x,y>] | --window-point <x,y> [--role <AXRole>] | --open-panel | --go-to-folder-field
    """

    /// "12,-40" as a point.
    static func pointValue(_ pointText: String, optionName: String) throws -> CGPoint {
        let pointParts = pointText.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard pointParts.count == 2, let horizontalValue = pointParts[0], let verticalValue = pointParts[1],
              horizontalValue.isFinite, verticalValue.isFinite else {
            throw UsageError(message: "\(optionName) takes two numbers, like 120,48")
        }
        return CGPoint(x: horizontalValue, y: verticalValue)
    }

    static func request(from arguments: [String], token: String) throws -> KitActRequest {
        guard let stepName = arguments.first else { throw UsageError(message: usage) }
        guard let step = KitActStep(rawValue: stepName) else {
            throw UsageError(message: "unknown step \"\(stepName)\"\n" + usage)
        }
        var request = KitActRequest(token: token, step: step)
        var locator = KitElementLocator()
        var dropLocator = KitElementLocator()
        var clickStyle = KitClickStyle()
        var positionalArguments: [String] = []

        var argumentIndex = 1
        func nextValue(for optionName: String) throws -> String {
            argumentIndex += 1
            guard argumentIndex < arguments.count else { throw UsageError(message: "\(optionName) needs a value") }
            return arguments[argumentIndex]
        }
        while argumentIndex < arguments.count {
            let argument = arguments[argumentIndex]
            switch argument {
            case "--app": request.applicationBundleIdentifier = try nextValue(for: argument)
            case "--dom-id": locator.domIdentifier = try nextValue(for: argument)
            case "--role": locator.role = try nextValue(for: argument)
            case "--title": locator.title = try nextValue(for: argument)
            case "--window-point":
                let windowPoint = try pointValue(try nextValue(for: argument), optionName: argument)
                locator.windowPointX = Double(windowPoint.x)
                locator.windowPointY = Double(windowPoint.y)
            case "--near":
                let nearWindowPoint = try pointValue(try nextValue(for: argument), optionName: argument)
                locator.nearWindowPointX = Double(nearWindowPoint.x)
                locator.nearWindowPointY = Double(nearWindowPoint.y)
            case "--to-dom-id": dropLocator.domIdentifier = try nextValue(for: argument)
            case "--to-role": dropLocator.role = try nextValue(for: argument)
            case "--to-title": dropLocator.title = try nextValue(for: argument)
            case "--to-window-point":
                let windowPoint = try pointValue(try nextValue(for: argument), optionName: argument)
                dropLocator.windowPointX = Double(windowPoint.x)
                dropLocator.windowPointY = Double(windowPoint.y)
            case "--by":
                let dragOffset = try pointValue(try nextValue(for: argument), optionName: argument)
                request.dragOffsetX = Double(dragOffset.x)
                request.dragOffsetY = Double(dragOffset.y)
            case "--count":
                guard let clickCount = Int(try nextValue(for: argument)), (1...3).contains(clickCount) else {
                    throw UsageError(message: "--count takes 1, 2 or 3")
                }
                clickStyle.clickCount = clickCount
            case "--right": clickStyle.usesRightButton = true
            case "--keys":
                let modifierKeyNames = try nextValue(for: argument).lowercased().split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                guard !modifierKeyNames.isEmpty, modifierKeyNames.allSatisfy(KitClickStyle.modifierKeyNames.contains) else {
                    throw UsageError(message: "--keys takes cmd, shift, opt, ctrl or fn, comma-separated")
                }
                clickStyle.heldModifierKeys = modifierKeyNames
            case "--open-panel": locator.namedElement = .openPanel
            case "--go-to-folder-field": locator.namedElement = .goToFolderField
            case "--gone": request.waitsUntilGone = true
            case "--prefix": request.addressPrefix = try nextValue(for: argument)
            case "--timeout":
                let timeoutText = try nextValue(for: argument)
                guard let timeoutInSeconds = Double(timeoutText), timeoutInSeconds > 0 else {
                    throw UsageError(message: "--timeout takes a number of seconds")
                }
                request.timeoutInSeconds = min(timeoutInSeconds, KitActRequest.maximumWaitInSeconds)
            case "--":
                positionalArguments.append(contentsOf: arguments[(argumentIndex + 1)...])
                argumentIndex = arguments.count
                continue
            default:
                if argument.hasPrefix("--") { throw UsageError(message: "unknown option \(argument)") }
                positionalArguments.append(argument)
            }
            argumentIndex += 1
        }
        if locator.nearWindowPoint != nil {
            let namesControlByRoleOrTitle = locator.role != nil || locator.title != nil
            guard namesControlByRoleOrTitle, locator.domIdentifier == nil, locator.windowPoint == nil,
                  locator.namedElement == nil else {
                throw UsageError(message: "--near goes with --role or --title")
            }
        }
        if !locator.isEmpty { request.locator = locator }
        if !dropLocator.isEmpty { request.dropLocator = dropLocator }
        if !clickStyle.isSingle {
            guard step == .click else { throw UsageError(message: "--count, --right and --keys are for click") }
            request.clickStyle = clickStyle
        }
        if step != .drag, request.dropLocator != nil || request.dragOffsetX != nil {
            throw UsageError(message: "--to-… and --by are for drag")
        }

        switch step {
        case .progress:
            guard !positionalArguments.isEmpty else { throw UsageError(message: "progress needs its text") }
            request.text = positionalArguments.joined(separator: " ")
        case .openApp:
            guard request.applicationBundleIdentifier != nil else { throw UsageError(message: "open-app needs --app") }
            guard positionalArguments.isEmpty else { throw UsageError(message: "open-app takes only --app") }
        case .menu:
            guard request.applicationBundleIdentifier != nil else { throw UsageError(message: "menu needs --app") }
            guard request.locator == nil else { throw UsageError(message: "menu takes the menu's path, not an element") }
            let menuTitles = positionalArguments.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard menuTitles.count >= 2, menuTitles.count <= MenuBarPathResolver.maximumPathLevels, !menuTitles.contains(where: \.isEmpty) else {
                throw UsageError(message: "menu takes the menu and its item, each quoted (\"Edit\" \"Select All\"), at most \(MenuBarPathResolver.maximumPathLevels) titles")
            }
            request.menuPath = menuTitles
        case .openURL, .keys, .type:
            guard request.applicationBundleIdentifier != nil else { throw UsageError(message: "\(stepName) needs --app") }
            guard positionalArguments.count == 1 else { throw UsageError(message: "\(stepName) takes one value (quote it)") }
            request.text = positionalArguments[0]
        case .wait, .state, .click, .hover, .drag:
            guard request.applicationBundleIdentifier != nil else { throw UsageError(message: "\(stepName) needs --app") }
            guard request.locator != nil else { throw UsageError(message: "\(stepName) needs an element (--dom-id, --role/--title, --open-panel, --go-to-folder-field)") }
            if step != .wait, request.locator?.namedElement != nil {
                throw UsageError(message: "\(stepName) works on page and app controls, not on the folder picker's parts")
            }
            if step == .drag {
                let hasDropElement = request.dropLocator != nil
                let hasDragOffset = request.dragOffsetX != nil
                guard hasDropElement != hasDragOffset else {
                    throw UsageError(message: "drag needs where to let go: an element (--to-dom-id, --to-role/--to-title, --to-window-point) or --by dx,dy")
                }
            }
        case .check:
            guard request.applicationBundleIdentifier != nil else { throw UsageError(message: "check needs --app") }
            guard positionalArguments.count == 1, let check = KitActCheck(rawValue: positionalArguments[0]) else {
                throw UsageError(message: "check takes one of: frontmost, page-address, browser-extension-connected, browser-extension-user-scripts")
            }
            if check == .pageAddress, request.addressPrefix == nil {
                throw UsageError(message: "check page-address needs --prefix")
            }
            request.check = check
        }
        return request
    }
}
