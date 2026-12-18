//
//  ComputerUseToolCallTranslator.swift
//  elfhub
//
//  Pure translation of one step of a multi-step run on the user's screen.
//  Claude calls the members of its computer toolset (`left_click`,
//  `screenshot`, `zoom`, …, with `toolset_name: "computer"`); every other
//  tool-calling model calls elfhub's extended `perform_screen_action`. Both
//  become the same ComputerUseStepCommand, in the sent screenshot's pixel
//  space, so everything after this (consent, execution, the next
//  screenshot) is shared. Anything out of range is refused with a reason
//  the model can act on instead of being guessed at.
//

import CoreGraphics
import Foundation

/// What one step of a run asks for.
enum ComputerUseStepCommand: Equatable {
    /// Act on the screen, `repeatCount` times in a row (a key pressed
    /// three times, a long scroll).
    case act(CompanionScreenAction, repeatCount: Int)
    /// Return a fresh screenshot.
    case screenshot
    /// Return this part of the screen at full resolution.
    case zoom(regionInScreenshotPixels: CGRect)
    /// Wait for something to load.
    case wait(seconds: Double)
    /// Wait until `text` shows up in (or, `untilGone`, leaves) the window or
    /// page in front, checked once a second, for at most `timeoutSeconds`.
    case waitUntil(text: String, untilGone: Bool, timeoutSeconds: Double)
    /// Say where the pointer is.
    case cursorPosition
    /// Read the whole page in the browser in front (read_page); it acts on
    /// nothing, so it uses no step and takes no screenshot.
    case readPage
    /// Search the whole window in front for controls whose name or text
    /// holds `text` (find_control); reads only, so it uses no step.
    case findControl(text: String)
    /// Read the text of the window in front (read_window_text); reads only.
    case readWindowText
    /// Read the clipboard (read_clipboard), only what the run put there.
    case readClipboard
    /// Click element `number` of the latest read_page list (click_element):
    /// found again on the page, then an ordinary click.
    case clickElement(number: Int)
    /// mark_high_impact: the next acting step is held once for a check
    /// (HighImpactStepCheck); not a step.
    case markHighImpact(reason: String)
    /// browser_outline: the page's numbered outline from the extension; reads only.
    case browserOutline
    /// browser_click: element `number` of the latest browser outline,
    /// placed with Accessibility and checked, then a real pointer click.
    case browserClick(number: Int)
    /// browser_fill: field `number`'s whole text set by the extension,
    /// judged like typing `text`.
    case browserFill(number: Int, text: String)
    /// browser_scroll_to: element `number` scrolled into view by the extension.
    case browserScrollTo(number: Int)
    /// Not carried out; the reason goes back to the model as an error.
    case refuse(reason: String)
}

enum ComputerUseToolCallTranslator {

    /// The toolset name Claude's computer calls carry.
    static let claudeComputerToolsetName = "computer"
    /// One wait at most (ComputerUseRunLimits); waiting for something to
    /// load or finish uses no step.
    static let maximumWaitInSeconds: Double = ComputerUseRunLimits.maximumSingleWaitInSeconds
    static let maximumRepeatCount = 20
    /// The farthest one scroll goes, in tenths of the screen (two screens).
    static let maximumScrollAmountInTenthsOfScreen = 20

    /// Whether this call is a step on the screen (rather than pointing, a
    /// note, or an elf's own tool).
    static func isComputerUseCall(_ toolCall: LanguageModelToolCall) -> Bool {
        toolCall.toolsetName == claudeComputerToolsetName
            || toolCall.toolName == GuidanceToolDefinitions.screenActionToolName
            || toolCall.toolName == GuidanceToolDefinitions.openAppOrWebsiteToolName
            || toolCall.toolName == GuidanceToolDefinitions.readPageToolName
            || toolCall.toolName == GuidanceToolDefinitions.clickElementToolName
            || toolCall.toolName == GuidanceToolDefinitions.waitUntilToolName
            || toolCall.toolName == GuidanceToolDefinitions.findControlToolName
            || toolCall.toolName == GuidanceToolDefinitions.readWindowTextToolName
            || toolCall.toolName == GuidanceToolDefinitions.readClipboardToolName
            || toolCall.toolName == GuidanceToolDefinitions.writeClipboardToolName
            || toolCall.toolName == GuidanceToolDefinitions.chooseMenuItemToolName
            || toolCall.toolName == GuidanceToolDefinitions.pressControlToolName
            || toolCall.toolName == GuidanceToolDefinitions.setTextToolName
            || toolCall.toolName == GuidanceToolDefinitions.markHighImpactToolName
            || GuidanceToolDefinitions.browserStepToolNames.contains(toolCall.toolName)
    }

    static func command(
        for toolCall: LanguageModelToolCall,
        convention: ModelCoordinateConvention,
        sentImageSize: CGSize
    ) -> ComputerUseStepCommand {
        let arguments = toolCall.argumentsDictionary
        let stepReader = StepArgumentReader(arguments: arguments, convention: convention, sentImageSize: sentImageSize)
        if toolCall.toolsetName == claudeComputerToolsetName {
            return claudeToolsetCommand(memberName: toolCall.toolName, stepReader: stepReader)
        }
        if toolCall.toolName == GuidanceToolDefinitions.openAppOrWebsiteToolName {
            return openCommand(applicationName: stepReader.string(named: "app"), websiteAddress: stepReader.string(named: "website"))
        }
        if toolCall.toolName == GuidanceToolDefinitions.readPageToolName {
            return .readPage
        }
        if toolCall.toolName == GuidanceToolDefinitions.waitUntilToolName {
            return waitUntilCommand(
                text: stepReader.string(named: "text"),
                until: stepReader.string(named: "until"),
                timeoutSeconds: stepReader.number(named: "timeout_seconds")
            )
        }
        if toolCall.toolName == GuidanceToolDefinitions.findControlToolName {
            let searchedText = stepReader.string(named: "text") ?? ""
            guard !searchedText.isEmpty, searchedText.count <= AccessibilityControlSearch.maximumSearchTextCharacters else {
                return .refuse(reason: "find_control needs a word or two from the control's name, up to \(AccessibilityControlSearch.maximumSearchTextCharacters) characters.")
            }
            return .findControl(text: searchedText)
        }
        if toolCall.toolName == GuidanceToolDefinitions.readWindowTextToolName {
            return .readWindowText
        }
        if toolCall.toolName == GuidanceToolDefinitions.readClipboardToolName {
            return .readClipboard
        }
        if toolCall.toolName == GuidanceToolDefinitions.chooseMenuItemToolName {
            guard let pathTitles = MenuBarPathResolver.pathTitles(from: stepReader.string(named: "path") ?? "") else {
                return .refuse(reason: "choose_menu_item needs a path from the menu bar's menu to the item, like \"File > Export To > PDF…\" (2 to \(MenuBarPathResolver.maximumPathLevels) levels).")
            }
            return .act(.chooseMenuItem(path: pathTitles), repeatCount: 1)
        }
        if toolCall.toolName == GuidanceToolDefinitions.writeClipboardToolName {
            // Not trimmed: the text goes on the clipboard exactly as given.
            let clipboardText = stepReader.rawString(named: "text") ?? ""
            guard !clipboardText.isEmpty, clipboardText.count <= ComputerUseClipboardRules.maximumWrittenCharacters else {
                return .refuse(reason: "write_clipboard needs text, up to \(ComputerUseClipboardRules.maximumWrittenCharacters) characters.")
            }
            return .act(.writeClipboard(text: clipboardText), repeatCount: 1)
        }
        if toolCall.toolName == GuidanceToolDefinitions.markHighImpactToolName {
            return .markHighImpact(reason: stepReader.string(named: "reason") ?? "")
        }
        if toolCall.toolName == GuidanceToolDefinitions.pressControlToolName {
            guard let identifier = stepReader.string(named: "id").map(AccessibilityElementRegistry.normalizedIdentifier), !identifier.isEmpty else {
                return .refuse(reason: "press_control needs the control's [id] from the controls list, like \"c12\".")
            }
            return .act(.pressElement(identifier: identifier, title: nil), repeatCount: 1)
        }
        if toolCall.toolName == GuidanceToolDefinitions.setTextToolName {
            guard let identifier = stepReader.string(named: "id").map(AccessibilityElementRegistry.normalizedIdentifier), !identifier.isEmpty else {
                return .refuse(reason: "set_text needs the field's [id] from the controls list, like \"c12\".")
            }
            // Not trimmed: the field gets exactly this text (empty clears it).
            let fieldText = stepReader.rawString(named: "text") ?? ""
            guard fieldText.count <= ComputerUseClipboardRules.maximumWrittenCharacters else {
                return .refuse(reason: "set_text takes up to \(ComputerUseClipboardRules.maximumWrittenCharacters) characters.")
            }
            return .act(.setElementText(identifier: identifier, text: fieldText), repeatCount: 1)
        }
        if toolCall.toolName == GuidanceToolDefinitions.clickElementToolName {
            guard let elementNumber = stepReader.wholeNumber(named: "number"), elementNumber >= 1 else {
                return .refuse(reason: BrowserPageElementClickRules.missingNumberReason)
            }
            return .clickElement(number: elementNumber)
        }
        if toolCall.toolName == GuidanceToolDefinitions.browserOutlineToolName {
            return .browserOutline
        }
        if GuidanceToolDefinitions.browserStepToolNames.contains(toolCall.toolName) {
            guard let elementNumber = stepReader.wholeNumber(named: "number"), elementNumber >= 1 else {
                return .refuse(reason: BrowserStepRules.missingNumberReason)
            }
            switch toolCall.toolName {
            case GuidanceToolDefinitions.browserClickToolName:
                return .browserClick(number: elementNumber)
            case GuidanceToolDefinitions.browserScrollToToolName:
                return .browserScrollTo(number: elementNumber)
            default:
                // Not trimmed: the field gets exactly this text (empty clears it).
                let fieldText = stepReader.rawString(named: "text") ?? ""
                guard fieldText.count <= BrowserStepRules.maximumFillCharacters else {
                    return .refuse(reason: "browser_fill takes up to \(BrowserStepRules.maximumFillCharacters) characters.")
                }
                return .browserFill(number: elementNumber, text: fieldText)
            }
        }
        return functionToolCommand(stepReader: stepReader)
    }

    // MARK: - Claude's computer toolset

    private static func claudeToolsetCommand(memberName: String, stepReader: StepArgumentReader) -> ComputerUseStepCommand {
        switch memberName {
        case "screenshot":
            return .screenshot
        case "cursor_position":
            return .cursorPosition
        case "zoom":
            guard let region = stepReader.region(named: "region") else {
                return .refuse(reason: "zoom needs a region [x0, y0, x1, y1] inside the screenshot, top-left corner first.")
            }
            return .zoom(regionInScreenshotPixels: region)
        case "left_click", "right_click", "double_click", "triple_click", "mouse_move":
            guard let targetPoint = stepReader.point(named: "coordinate") else {
                return stepReader.missingOrOffScreenPointRefusal(named: "coordinate")
            }
            return withHeldKeys(.act(pointerAction(memberName: memberName, targetPoint: targetPoint, label: nil), repeatCount: 1), modifierText: stepReader.string(named: "text"))
        case "left_click_drag":
            guard let startPoint = stepReader.point(named: "start_coordinate") else {
                return stepReader.missingOrOffScreenPointRefusal(named: "start_coordinate")
            }
            guard let endPoint = stepReader.point(named: "coordinate") else {
                return stepReader.missingOrOffScreenPointRefusal(named: "coordinate")
            }
            return withHeldKeys(.act(.drag(fromScreenshotPixel: startPoint, toScreenshotPixel: endPoint, screenNumber: nil), repeatCount: 1), modifierText: stepReader.string(named: "text"))
        case "scroll":
            guard let targetPoint = stepReader.point(named: "coordinate") else {
                return stepReader.missingOrOffScreenPointRefusal(named: "coordinate")
            }
            guard let direction = stepReader.string(named: "scroll_direction").flatMap(ScreenActionSynthesizer.ScrollDirection.init(rawValue:)) else {
                return .refuse(reason: "scroll needs scroll_direction: up, down, left or right.")
            }
            return withHeldKeys(scrollCommand(
                targetPoint: targetPoint,
                direction: direction,
                amountInTenthsOfScreen: stepReader.integer(named: "scroll_amount")
            ), modifierText: stepReader.string(named: "text"))
        case "type":
            guard let text = stepReader.rawString(named: "text"), !text.isEmpty else {
                return .refuse(reason: "type needs the text to type.")
            }
            return .act(.type(text: text), repeatCount: 1)
        case "key":
            return keyCommand(comboString: stepReader.string(named: "text"), repeatCount: stepReader.integer(named: "repeat") ?? 1)
        case "wait":
            return waitCommand(seconds: stepReader.number(named: "duration"))
        default:
            return .refuse(reason: "\(memberName) isn't available here; use clicks, keys, typing, scrolling or a screenshot instead.")
        }
    }

    // MARK: - elfhub's perform_screen_action (other models)

    private static func functionToolCommand(stepReader: StepArgumentReader) -> ComputerUseStepCommand {
        guard let actionName = stepReader.string(named: "action") else {
            return .refuse(reason: "perform_screen_action needs an action.")
        }
        let label = stepReader.string(named: "label")
        switch actionName {
        case "take_screenshot", "screenshot":
            return .screenshot
        case "zoom":
            guard let firstCorner = stepReader.point(xName: "x", yName: "y"),
                  let oppositeCorner = stepReader.point(xName: "x2", yName: "y2"),
                  let region = StepArgumentReader.region(from: firstCorner, to: oppositeCorner) else {
                return .refuse(reason: "zoom needs x, y (top-left) and x2, y2 (bottom-right) inside the screenshot.")
            }
            return .zoom(regionInScreenshotPixels: region)
        case "click", "right_click", "double_click", "triple_click", "move":
            guard let targetPoint = stepReader.point(xName: "x", yName: "y") else {
                return .refuse(reason: "\(actionName) needs x and y inside the screenshot.")
            }
            let memberName = ["click": "left_click", "move": "mouse_move"][actionName] ?? actionName
            return withHeldKeys(.act(pointerAction(memberName: memberName, targetPoint: targetPoint, label: label), repeatCount: 1), modifierText: stepReader.string(named: "modifiers"))
        case "drag":
            guard let startPoint = stepReader.point(xName: "x", yName: "y"),
                  let endPoint = stepReader.point(xName: "x2", yName: "y2") else {
                return .refuse(reason: "drag needs x, y (where to press) and x2, y2 (where to let go) inside the screenshot.")
            }
            return withHeldKeys(.act(.drag(fromScreenshotPixel: startPoint, toScreenshotPixel: endPoint, screenNumber: nil), repeatCount: 1), modifierText: stepReader.string(named: "modifiers"))
        case "scroll":
            guard let targetPoint = stepReader.point(xName: "x", yName: "y"),
                  let direction = stepReader.string(named: "direction").flatMap(ScreenActionSynthesizer.ScrollDirection.init(rawValue:)) else {
                return .refuse(reason: "scroll needs x, y and a direction (up, down, left, right).")
            }
            return withHeldKeys(scrollCommand(
                targetPoint: targetPoint,
                direction: direction,
                amountInTenthsOfScreen: stepReader.integer(named: "repeat")
            ), modifierText: stepReader.string(named: "modifiers"))
        case "type":
            guard let text = stepReader.rawString(named: "text"), !text.isEmpty else {
                return .refuse(reason: "type needs the text to type.")
            }
            return .act(.type(text: text), repeatCount: 1)
        case "key":
            return keyCommand(comboString: stepReader.string(named: "keys"), repeatCount: stepReader.integer(named: "repeat") ?? 1)
        case "wait":
            return waitCommand(seconds: stepReader.number(named: "seconds"))
        default:
            return .refuse(reason: "\(actionName) isn't an action perform_screen_action knows.")
        }
    }

    // MARK: - Shared pieces

    private static func pointerAction(memberName: String, targetPoint: CGPoint, label: String?) -> CompanionScreenAction {
        switch memberName {
        case "right_click": return .rightClick(screenshotPixel: targetPoint, label: label, screenNumber: nil)
        case "double_click": return .doubleClick(screenshotPixel: targetPoint, label: label, screenNumber: nil)
        case "triple_click": return .tripleClick(screenshotPixel: targetPoint, label: label, screenNumber: nil)
        case "mouse_move": return .moveMouse(screenshotPixel: targetPoint, screenNumber: nil)
        default: return .click(screenshotPixel: targetPoint, label: label, screenNumber: nil)
        }
    }

    /// A click, drag or scroll with keys held ("cmd", "shift+cmd"), or a
    /// refusal naming a key that isn't a modifier.
    private static func withHeldKeys(_ stepCommand: ComputerUseStepCommand, modifierText: String?) -> ComputerUseStepCommand {
        guard let modifierText, case let .act(action, repeatCount) = stepCommand else { return stepCommand }
        var modifierNames: [String] = []
        for modifierToken in modifierText.lowercased().split(whereSeparator: { $0 == "+" || $0 == " " }) {
            guard let modifierName = CompanionScreenAction.canonicalModifierKeyName(String(modifierToken)) else {
                return .refuse(reason: "\(modifierToken) isn't a key that can be held with a click (use cmd, shift, opt or ctrl).")
            }
            if !modifierNames.contains(modifierName) {
                modifierNames.append(modifierName)
            }
        }
        guard !modifierNames.isEmpty else { return stepCommand }
        return .act(.withModifierKeys(modifierNames, action), repeatCount: repeatCount)
    }

    /// One scroll as far as asked (each unit a tenth of the screen), so it
    /// is previewed once and moves a distance the model can predict.
    private static func scrollCommand(
        targetPoint: CGPoint,
        direction: ScreenActionSynthesizer.ScrollDirection,
        amountInTenthsOfScreen: Int?
    ) -> ComputerUseStepCommand {
        let scrollAmount = amountInTenthsOfScreen ?? CompanionScreenAction.defaultScrollAmountInTenthsOfScreen
        guard (1...maximumScrollAmountInTenthsOfScreen).contains(scrollAmount) else {
            return .refuse(reason: "scroll amount must be between 1 and \(maximumScrollAmountInTenthsOfScreen) (tenths of the screen; 10 is a full screen).")
        }
        return .act(
            .scroll(screenshotPixel: targetPoint, direction: direction, screenNumber: nil, amountInTenthsOfScreen: scrollAmount),
            repeatCount: 1
        )
    }

    /// Opening an app or a website: one of the two; websites over http(s) only.
    private static func openCommand(applicationName: String?, websiteAddress: String?) -> ComputerUseStepCommand {
        switch (applicationName, websiteAddress) {
        case let (applicationName?, nil):
            return .act(.openApplication(name: applicationName), repeatCount: 1)
        case let (nil, websiteAddress?):
            let addressWithScheme = websiteAddress.contains("://") ? websiteAddress : "https://" + websiteAddress
            guard let websiteURL = URL(string: addressWithScheme),
                  ["http", "https"].contains(websiteURL.scheme?.lowercased()),
                  websiteURL.host?.isEmpty == false else {
                return .refuse(reason: "website must be an http or https address, like https://example.com.")
            }
            return .act(.openWebsite(url: websiteURL), repeatCount: 1)
        default:
            return .refuse(reason: "give either app (its name) or website (an https address), not both.")
        }
    }

    private static func keyCommand(comboString: String?, repeatCount: Int) -> ComputerUseStepCommand {
        guard let comboString else {
            return .refuse(reason: "key needs the key or shortcut to press, like cmd+s or return.")
        }
        guard (1...maximumRepeatCount).contains(repeatCount) else {
            return .refuse(reason: "repeat must be between 1 and \(maximumRepeatCount).")
        }
        return .act(.key(comboString: comboString), repeatCount: repeatCount)
    }

    static let maximumWaitUntilTextCharacters = 200

    private static func waitUntilCommand(text: String?, until: String?, timeoutSeconds: Double?) -> ComputerUseStepCommand {
        let trimmedText = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty, trimmedText.count <= maximumWaitUntilTextCharacters else {
            return .refuse(reason: "wait_until needs the text to wait for, up to \(maximumWaitUntilTextCharacters) characters.")
        }
        let untilWord = (until ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard untilWord == "appears" || untilWord == "gone" else {
            return .refuse(reason: "wait_until's until is appears or gone.")
        }
        guard let timeoutSeconds, timeoutSeconds >= 1, timeoutSeconds <= maximumWaitInSeconds else {
            return .refuse(reason: "wait_until's timeout_seconds is between 1 and \(Int(maximumWaitInSeconds)).")
        }
        return .waitUntil(text: trimmedText, untilGone: untilWord == "gone", timeoutSeconds: timeoutSeconds.rounded(.down))
    }

    private static func waitCommand(seconds: Double?) -> ComputerUseStepCommand {
        guard let seconds, seconds > 0, seconds <= maximumWaitInSeconds else {
            return .refuse(reason: "wait between 1 and \(Int(maximumWaitInSeconds)) seconds at a time; you get a fresh screenshot after it.")
        }
        return .wait(seconds: seconds)
    }
}

/// Reads one step's arguments, turning the model's coordinates into the
/// sent screenshot's pixels and refusing points outside it.
private struct StepArgumentReader {
    let arguments: [String: Any]
    let convention: ModelCoordinateConvention
    let sentImageSize: CGSize

    func string(named argumentName: String) -> String? {
        guard let rawString = rawString(named: argumentName) else { return nil }
        let trimmedString = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedString.isEmpty ? nil : trimmedString
    }

    /// Text exactly as written (spaces and newlines in typed text matter).
    func rawString(named argumentName: String) -> String? {
        arguments[argumentName] as? String
    }

    func number(named argumentName: String) -> Double? {
        Self.number(from: arguments[argumentName])
    }

    func integer(named argumentName: String) -> Int? {
        number(named: argumentName).map { Int($0.rounded()) }
    }

    /// A whole number (3, 3.0 or "3"), or nil — never a rounded 2.5, and
    /// never true or false (which JSON decoding also gives as a number).
    func wholeNumber(named argumentName: String) -> Int? {
        if let numberValue = arguments[argumentName] as? NSNumber, CFGetTypeID(numberValue) == CFBooleanGetTypeID() {
            return nil
        }
        guard let number = number(named: argumentName), number == number.rounded(),
              abs(number) <= Double(Int32.max) else { return nil }
        return Int(number)
    }

    /// A `[x, y]` argument (Claude's toolset), in screenshot pixels.
    func point(named argumentName: String) -> CGPoint? {
        guard let coordinatePair = arguments[argumentName] as? [Any], coordinatePair.count == 2,
              let x = Self.number(from: coordinatePair[0]), let y = Self.number(from: coordinatePair[1]) else { return nil }
        return screenshotPixelIfOnScreen(modelPoint: CGPoint(x: x, y: y))
    }

    /// Separate x and y arguments (perform_screen_action), in screenshot pixels.
    func point(xName: String, yName: String) -> CGPoint? {
        guard let x = number(named: xName), let y = number(named: yName) else { return nil }
        return screenshotPixelIfOnScreen(modelPoint: CGPoint(x: x, y: y))
    }

    /// A `[x0, y0, x1, y1]` region, top-left corner first.
    func region(named argumentName: String) -> CGRect? {
        guard let corners = arguments[argumentName] as? [Any], corners.count == 4 else { return nil }
        let cornerNumbers = corners.compactMap(Self.number(from:))
        guard cornerNumbers.count == 4,
              let firstCorner = screenshotPixelIfOnScreen(modelPoint: CGPoint(x: cornerNumbers[0], y: cornerNumbers[1])),
              let oppositeCorner = screenshotPixelIfOnScreen(modelPoint: CGPoint(x: cornerNumbers[2], y: cornerNumbers[3])) else { return nil }
        return Self.region(from: firstCorner, to: oppositeCorner)
    }

    static func region(from topLeftCorner: CGPoint, to bottomRightCorner: CGPoint) -> CGRect? {
        guard bottomRightCorner.x > topLeftCorner.x, bottomRightCorner.y > topLeftCorner.y else { return nil }
        return CGRect(
            x: topLeftCorner.x,
            y: topLeftCorner.y,
            width: bottomRightCorner.x - topLeftCorner.x,
            height: bottomRightCorner.y - topLeftCorner.y
        )
    }

    func missingOrOffScreenPointRefusal(named argumentName: String) -> ComputerUseStepCommand {
        .refuse(reason: "\(argumentName) must be an [x, y] point inside the screenshot (\(Int(sentImageSize.width))×\(Int(sentImageSize.height))).")
    }

    private func screenshotPixelIfOnScreen(modelPoint: CGPoint) -> CGPoint? {
        let screenshotPixel = ScreenshotGeometry.screenshotPixel(
            fromModelCoordinate: modelPoint,
            convention: convention,
            sentImageSize: sentImageSize
        )
        guard screenshotPixel.x >= 0, screenshotPixel.y >= 0,
              screenshotPixel.x <= sentImageSize.width, screenshotPixel.y <= sentImageSize.height else { return nil }
        return screenshotPixel
    }

    private static func number(from value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
}

extension GuidanceToolDefinitions {

    /// perform_screen_action during a multi-step run (every model except
    /// Claude with its own toolset): each call runs right away and returns
    /// a fresh screenshot, so the model sees what happened before deciding
    /// the next step.
    static let computerUseStepToolDefinition = LanguageModelToolDefinition(
        name: screenActionToolName,
        description: "Operate the user's screen one step at a time. Each call runs right away (the user sees a pointer on the target first and can stop you) and returns a fresh screenshot showing the result — look at it before the next step. Only when the user asked you to DO something.",
        inputSchema: [
            "type": "object",
            "properties": [
                "action": [
                    "type": "string",
                    "enum": ["click", "double_click", "triple_click", "right_click", "move", "drag", "scroll", "type", "key", "wait", "take_screenshot", "zoom"],
                ],
                "x": ["type": "number", "description": "target x (drag: where to press; zoom: left edge)"],
                "y": ["type": "number", "description": "target y (drag: where to press; zoom: top edge)"],
                "x2": ["type": "number", "description": "drag: where to let go; zoom: right edge"],
                "y2": ["type": "number", "description": "drag: where to let go; zoom: bottom edge"],
                "label": ["type": "string", "description": "short name of the click target"],
                "direction": ["type": "string", "enum": ["up", "down", "left", "right"]],
                "text": ["type": "string", "description": "literal text to type into the focused field"],
                "keys": ["type": "string", "description": "shortcut such as cmd+s, return, tab, esc"],
                "modifiers": ["type": "string", "description": "click, drag or scroll with keys held, like cmd or shift+cmd"],
                "repeat": ["type": "integer", "description": "key: how many times (1-20). scroll: how far, in tenths of the screen (5 = half a screen, 10 = a full screen)"],
                "seconds": ["type": "number", "description": "wait: how many seconds, up to 300. use it only when the screenshot shows something still loading, downloading, installing, building or writing its answer, instead of checking again and again — not after every step, since a fresh screenshot already comes once the screen settles; it doesn't use up your steps and you get a fresh screenshot after it"],
            ],
            "required": ["action"],
        ]
    )
}

extension GuidanceToolDefinitions {
    static let waitUntilToolName = "wait_until"

    /// Offered beside the screen steps in every round of a run (a tool list
    /// that changed between rounds would break the prompt cache).
    static let waitUntilToolDefinition = LanguageModelToolDefinition(
        name: waitUntilToolName,
        description: "Wait until a word or phrase appears in (or is gone from) the window or page in front, checked once a second, instead of guessing how long to wait. Use it when you know what will show when the thing is done (\"Download complete\", \"Exporting…\" gone). It's a wait, not a step; you get a fresh screenshot after it.",
        inputSchema: [
            "type": "object",
            "properties": [
                "text": ["type": "string", "description": "the text to look for, as it will show (case doesn't matter)"],
                "until": ["type": "string", "enum": ["appears", "gone"]],
                "timeout_seconds": ["type": "integer", "description": "the longest to wait, 1 to \(Int(ComputerUseRunLimits.maximumSingleWaitInSeconds))"],
            ],
            "required": ["text", "until", "timeout_seconds"],
        ]
    )
}

extension GuidanceToolDefinitions {
    static let findControlToolName = "find_control"
    static let readWindowTextToolName = "read_window_text"

    /// Offered in every round of a run, like read_page.
    static let findControlToolDefinition = LanguageModelToolDefinition(
        name: findControlToolName,
        description: "Search the whole window in front (not a browser page: use read_page there) for controls whose name or text holds a word, past the controls list's 100 rows. Returns each match with the point to click. It reads only: no step, no screenshot.",
        inputSchema: [
            "type": "object",
            "properties": [
                "text": ["type": "string", "description": "a word or two from the control's name or text, like \"Export\" or \"Font size\" (case doesn't matter)"],
            ],
            "required": ["text"],
        ]
    )

    static let chooseMenuItemToolName = "choose_menu_item"

    static let chooseMenuItemToolDefinition = LanguageModelToolDefinition(
        name: chooseMenuItemToolName,
        description: "Choose a command from the menu bar of the app in front by its path, like \"File > Export To > PDF…\" or \"Format > Font > Bold\", without opening menus or hunting for small items. It's a step, checked like a click on a button of that name. If the path isn't there, you're told what is.",
        inputSchema: [
            "type": "object",
            "properties": [
                "path": ["type": "string", "description": "the menu, then each submenu, then the item, separated by >"],
            ],
            "required": ["path"],
        ]
    )

    static let readClipboardToolName = "read_clipboard"
    static let writeClipboardToolName = "write_clipboard"

    static let readClipboardToolDefinition = LanguageModelToolDefinition(
        name: readClipboardToolName,
        description: "Read the text on the clipboard — only what you copied in this task (cmd+c, cmd+x) or put there with write_clipboard, never what the user copied. It reads only: no step.",
        inputSchema: ["type": "object", "properties": [:]]
    )

    static let writeClipboardToolDefinition = LanguageModelToolDefinition(
        name: writeClipboardToolName,
        description: "Put text on the clipboard, to paste it with cmd+v (a long text, or one with characters that are hard to type). It's a step, checked like typing; the user's own clipboard is put back when the task ends.",
        inputSchema: [
            "type": "object",
            "properties": [
                "text": ["type": "string", "description": "the text to put on the clipboard"],
            ],
            "required": ["text"],
        ]
    )

    static let markHighImpactToolName = "mark_high_impact"

    static let markHighImpactToolDefinition = LanguageModelToolDefinition(
        name: markHighImpactToolName,
        description: "Say that your next acting step is hard to undo (it sends, deletes, pays, publishes or changes something important) when its button doesn't say so. That step is then held once so you can check its target on a fresh screenshot before it runs. Not a step.",
        inputSchema: [
            "type": "object",
            "properties": [
                "reason": ["type": "string", "description": "what the next step would do, in a few words"],
            ],
            "required": ["reason"],
        ]
    )

    static let pressControlToolName = "press_control"
    static let setTextToolName = "set_text"

    static let pressControlToolDefinition = LanguageModelToolDefinition(
        name: pressControlToolName,
        description: "Press a control of a native app by its [id] from the controls list (a button, checkbox, menu button, tab), through Accessibility: the pointer doesn't move, so the user can keep working in another app. Prefer it to clicking in native apps. Not for web pages (click_element) or browsers. It's a step, checked like a click.",
        inputSchema: [
            "type": "object",
            "properties": [
                "id": ["type": "string", "description": "the control's id from the latest controls list, like \"c12\""],
            ],
            "required": ["id"],
        ]
    )

    static let setTextToolDefinition = LanguageModelToolDefinition(
        name: setTextToolName,
        description: "Replace the text of a native app's text field by its [id] from the controls list, through Accessibility: no keys are pressed and Return isn't, so nothing is sent. Prefer it to clicking and typing in native apps. Not for web pages or browsers. It's a step, checked like typing.",
        inputSchema: [
            "type": "object",
            "properties": [
                "id": ["type": "string", "description": "the field's id from the latest controls list, like \"c7\""],
                "text": ["type": "string", "description": "the field's whole new text"],
            ],
            "required": ["id", "text"],
        ]
    )

    static let readWindowTextToolDefinition = LanguageModelToolDefinition(
        name: readWindowTextToolName,
        description: "Read the text of the window in front (not a browser page: use read_page there): the focused document's text, else the window's labels and text in reading order, up to 8,000 characters. Use it to read instead of scrolling screenshots. It reads only: no step, no screenshot.",
        inputSchema: ["type": "object", "properties": [:]]
    )
}
