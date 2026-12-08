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
//    click     --app <bundle id> <element>
//    keys      --app <bundle id> <combo>            cmd+shift+g, return
//    type      --app <bundle id> <text>
//    check     frontmost --app <bundle id>
//    check     page-address --app <bundle id> --prefix <address> [--timeout <seconds>]
//    check     browser-extension-connected --app <bundle id> [--timeout <seconds>]
//    progress  <text>                               shown while the command runs
//
//  <element> is --dom-id <id>, or --role <AXRole> and/or --title <name>,
//  or one of the folder picker's parts: --open-panel, --go-to-folder-field.
//

import Foundation

nonisolated enum KitActStep: String, Codable, CaseIterable, Sendable {
    case openURL = "open-url"
    case openApp = "open-app"
    case wait
    case state
    case click
    case keys
    case type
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
}

/// Which element a step means: by DOM id (no language changes it), else
/// by role and title, or a named part of the folder picker.
nonisolated struct KitElementLocator: Codable, Equatable, Sendable {
    var domIdentifier: String?
    var role: String?
    var title: String?
    var namedElement: KitNamedElement?

    var isEmpty: Bool {
        domIdentifier == nil && role == nil && title == nil && namedElement == nil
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
      click    --app <bundle id> <element>
      keys     --app <bundle id> <combo>
      type     --app <bundle id> <text>
      check    frontmost | page-address --prefix <address> | browser-extension-connected  --app <bundle id> [--timeout <seconds>]
      progress <text>
    <element>: --dom-id <id> | --role <AXRole> --title <name> | --open-panel | --go-to-folder-field
    """

    static func request(from arguments: [String], token: String) throws -> KitActRequest {
        guard let stepName = arguments.first else { throw UsageError(message: usage) }
        guard let step = KitActStep(rawValue: stepName) else {
            throw UsageError(message: "unknown step \"\(stepName)\"\n" + usage)
        }
        var request = KitActRequest(token: token, step: step)
        var locator = KitElementLocator()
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
        if !locator.isEmpty { request.locator = locator }

        switch step {
        case .progress:
            guard !positionalArguments.isEmpty else { throw UsageError(message: "progress needs its text") }
            request.text = positionalArguments.joined(separator: " ")
        case .openApp:
            guard request.applicationBundleIdentifier != nil else { throw UsageError(message: "open-app needs --app") }
            guard positionalArguments.isEmpty else { throw UsageError(message: "open-app takes only --app") }
        case .openURL, .keys, .type:
            guard request.applicationBundleIdentifier != nil else { throw UsageError(message: "\(stepName) needs --app") }
            guard positionalArguments.count == 1 else { throw UsageError(message: "\(stepName) takes one value (quote it)") }
            request.text = positionalArguments[0]
        case .wait, .state, .click:
            guard request.applicationBundleIdentifier != nil else { throw UsageError(message: "\(stepName) needs --app") }
            guard request.locator != nil else { throw UsageError(message: "\(stepName) needs an element (--dom-id, --role/--title, --open-panel, --go-to-folder-field)") }
            if step != .wait, request.locator?.namedElement != nil {
                throw UsageError(message: "\(stepName) works on page and app controls, not on the folder picker's parts")
            }
        case .check:
            guard request.applicationBundleIdentifier != nil else { throw UsageError(message: "check needs --app") }
            guard positionalArguments.count == 1, let check = KitActCheck(rawValue: positionalArguments[0]) else {
                throw UsageError(message: "check takes one of: frontmost, page-address, browser-extension-connected")
            }
            if check == .pageAddress, request.addressPrefix == nil {
                throw UsageError(message: "check page-address needs --prefix")
            }
            request.check = check
        }
        return request
    }
}
