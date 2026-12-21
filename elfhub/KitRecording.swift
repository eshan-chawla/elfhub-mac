//
//  KitRecording.swift
//  elfhub
//
//  How Elfs make kit commands from their own work. While the screen agent
//  works, each step it performs is also kept as a KitRecordedStep: the
//  app, and the element as a kit finds it (DOM id, else role and name).
//  When the Elf asked for it (hand_to_screen_agent's save_as) and the
//  agent reported the job done, KitCommandWriter turns the steps into a
//  screen command's run.sh — a fixed conversion, no model — where typed
//  values become the command's inputs ($ELFHUB_INPUT_<NAME>). Typed text
//  lives only in memory until then and is never written: a value that
//  isn't one of the inputs becomes an input of its own.
//  Every pointer step the screen agent takes has an `elfhub act` step
//  (clicks with their count, button and held keys, hover, drag), and a
//  control with no id or name is found by its spot in its window.
//  KitCommandPlacement picks the kit: the one the Elf named, else a kit
//  for the same site or app (imported ones included), else a new kit named
//  after it — so LinkedIn work lands in a LinkedIn kit and Blender work in
//  a Blender kit; never one of elfhub's built-in kits. Saving (with its
//  check) is KitCommandSaver's.
//

import CoreGraphics
import Foundation

// MARK: - What a step hit

/// The element a step acted on, as a kit command finds it again.
nonisolated struct KitRecordedTarget: Equatable, Sendable {
    var applicationBundleIdentifier: String?
    var domIdentifier: String?
    var role: String?
    /// Its subrole: only to tell an app's Dock icon from the Trash or a folder there; never written into a script.
    var subrole: String?
    /// Its title, else its description (what KitScreenActionExecutor matches).
    var name: String?
    var webPageHost: String?
    /// Its centre, in points from the top-left of its window: how a
    /// control with no id or name is found again.
    var pointInWindow: CGPoint?

    init(
        applicationBundleIdentifier: String?,
        domIdentifier: String? = nil,
        role: String? = nil,
        subrole: String? = nil,
        name: String? = nil,
        webPageHost: String? = nil,
        pointInWindow: CGPoint? = nil
    ) {
        self.applicationBundleIdentifier = applicationBundleIdentifier
        self.domIdentifier = domIdentifier
        self.role = role
        self.subrole = subrole
        self.name = name
        self.webPageHost = webPageHost
        self.pointInWindow = pointInWindow
    }

    @MainActor
    init(elementFacts: AccessibilityElementFacts?, applicationBundleIdentifier: String?) {
        self.init(
            applicationBundleIdentifier: applicationBundleIdentifier,
            domIdentifier: elementFacts?.domIdentifier,
            role: elementFacts?.role,
            subrole: elementFacts?.subrole,
            name: elementFacts?.nameForKitMatching?.trimmingCharacters(in: .whitespacesAndNewlines),
            webPageHost: elementFacts?.webPageHost,
            pointInWindow: {
                guard let elementFrame = elementFacts?.frameInCoreGraphicsGlobalCoordinates,
                      let windowFrame = elementFacts?.windowFrameInCoreGraphicsGlobalCoordinates,
                      windowFrame.contains(CGPoint(x: elementFrame.midX, y: elementFrame.midY)) else { return nil }
                return CGPoint(x: (elementFrame.midX - windowFrame.minX).rounded(), y: (elementFrame.midY - windowFrame.minY).rounded())
            }()
        )
    }

    /// By DOM id when it has one, else by role and name, else (the last
    /// resort, for a control with neither) by its spot in its window,
    /// checked against its role; nil when none would find it again.
    var locator: KitElementLocator? {
        if let domIdentifier, !domIdentifier.isEmpty {
            // Found by the id alone (`AccessibilityElementMatching` looks no further). A control's role and name go with
            // it so the script says what it is, which a command's effects are read from (a Send or Delete button); a
            // row's, link's, cell's or text's name is content (a contact, a thread), never written into a script.
            guard let role, Self.controlRolesNamedByTheirLabels.contains(role) else {
                return KitElementLocator(domIdentifier: domIdentifier)
            }
            return KitElementLocator(domIdentifier: domIdentifier, role: role, title: name.flatMap { $0.isEmpty ? nil : $0 })
        }
        if let role, !role.isEmpty, let name, !name.isEmpty {
            // Where the control was, so of several with this name the same one is found again.
            return KitElementLocator(role: role, title: name, nearWindowPoint: pointInWindow)
        }
        if let pointInWindow {
            return KitElementLocator(role: role.flatMap { $0.isEmpty ? nil : $0 }, windowPoint: pointInWindow)
        }
        return nil
    }

    /// Roles whose names are labels, not content: buttons, menu items, checkboxes, radio buttons and tabs, pop-ups.
    static let controlRolesNamedByTheirLabels: Set<String> = [
        "AXButton", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXTab",
        "AXDisclosureTriangle",
    ]

    /// The locator as it finds the control, without where it was: two
    /// same-named controls at different spots are found "the same way".
    var locatorIgnoringNearPoint: KitElementLocator? {
        guard var locatorWithoutNearPoint = locator else { return nil }
        locatorWithoutNearPoint.nearWindowPointX = nil
        locatorWithoutNearPoint.nearWindowPointY = nil
        return locatorWithoutNearPoint
    }
}

// MARK: - Recorded steps

/// One performed step, as a kit command can repeat it. Typed text is held
/// in memory only, to be matched to the command's inputs.
nonisolated enum KitRecordedStep: Equatable, Sendable {
    case openWebsite(url: URL, browserBundleIdentifier: String)
    case openApplication(bundleIdentifier: String)
    case click(KitRecordedTarget, style: KitClickStyle = .single)
    /// The pointer moved onto it (a menu that opens on hover).
    case hover(KitRecordedTarget)
    /// From one element onto another, or by an offset (a slider).
    case drag(from: KitRecordedTarget, onto: KitRecordedTarget?, offset: CGSize)
    case keys(combo: String, applicationBundleIdentifier: String)
    case type(text: String, applicationBundleIdentifier: String, fieldName: String?)
    /// Text the run put on the clipboard (memory only, like typed text). A
    /// paste of it later in the recording is written as typing it
    /// (`withClipboardPastesAsTyping`); one never pasted can't be repeated.
    case clipboardText(text: String, applicationBundleIdentifier: String)
    /// An app's menu command by its path ("Format", "Font", "Bold"), chosen
    /// again with `elfhub act menu`.
    case menuCommand(path: [String], applicationBundleIdentifier: String)
    /// A step a kit command can't repeat ("a double click"): the recording
    /// can't be saved.
    case unrepeatable(String)

    /// Stage Manager and Mission Control: a step in them only switches windows.
    static let windowSwitchingApplicationBundleIdentifiers: Set<String> = ["com.apple.WindowManager", "com.apple.exposelauncher"]

    /// Keys whose only effect is switching apps or opening Mission Control (⌘Tab, ⇧⌘Tab, ⌃↑), as compared. A window
    /// switch inside the app (⌘`), F3 and other keys stay steps: in an app they may do the job.
    static let appSwitchingKeyCombos: Set<String> = Set(["cmd+tab", "cmd+shift+tab", "ctrl+up"].map(ConsentPolicy.canonicalKeyCombo))

    /// An app's own icon in the Dock (what brings it forward), as Accessibility tells it from the Trash or a folder.
    static let applicationDockItemSubrole = "AXApplicationDockItem"
    static let dockMenuItemDescription = "choosing an item in an app's Dock menu (Quit, Options…)"
    static let dockItemThatIsntAnAppDescription = "a click in the Dock on something that isn't an app's icon (the Trash, a folder)"

    /// A step whose only effect is switching apps or windows: never recorded, so a saved command holds the job's own
    /// steps (a kit's open-app brings its app forward).
    static func isGettingAroundTheMac(_ action: CompanionScreenAction, target: KitRecordedTarget, applicationBundleIdentifier: String?) -> Bool {
        if case let .key(comboString) = action {
            return appSwitchingKeyCombos.contains(ConsentPolicy.canonicalKeyCombo(comboString))
        }
        guard let applicationBundleIdentifier else { return false }
        if windowSwitchingApplicationBundleIdentifiers.contains(applicationBundleIdentifier) { return true }
        guard applicationBundleIdentifier == ConsentPolicy.dockBundleIdentifier else { return false }
        switch action {
        case .moveMouse, .rightClick, .scroll:
            // Pointing at the Dock or opening an icon's menu does nothing yet; a menu item then chosen is judged below.
            return target.role != ConsentPolicy.menuItemRole
        case .click, .pressElement:
            return target.role != ConsentPolicy.menuItemRole && target.subrole == applicationDockItemSubrole
        default:
            return false
        }
    }

    /// The steps one performed screen action becomes. Scrolling becomes
    /// nothing (a kit's pointer step scrolls its element into view itself),
    /// and so does moving the pointer where nothing can be found again.
    @MainActor
    static func steps(
        for action: CompanionScreenAction,
        repeatCount: Int,
        receipt: ComputerUseStepReceipt
    ) -> [KitRecordedStep] {
        let target = receipt.kitTarget ?? KitRecordedTarget(applicationBundleIdentifier: receipt.applicationBundleIdentifier)
        let applicationBundleIdentifier = target.applicationBundleIdentifier ?? receipt.applicationBundleIdentifier
        // Getting around the Mac, not the job: a kit's own steps bring its app to the front (open-app).
        if isGettingAroundTheMac(action, target: target, applicationBundleIdentifier: applicationBundleIdentifier) { return [] }
        // Anything else in the Dock does more than switch apps, and the Dock isn't an app a kit steps in.
        if applicationBundleIdentifier == ConsentPolicy.dockBundleIdentifier, !(action.isPointerMoveOrScroll) {
            return [.unrepeatable(target.role == ConsentPolicy.menuItemRole ? dockMenuItemDescription : dockItemThatIsntAnAppDescription)]
        }
        func clicks(_ clickStyle: KitClickStyle) -> [KitRecordedStep] {
            guard applicationBundleIdentifier != nil, target.locator != nil else {
                return [.unrepeatable("a click on something elfhub couldn't find again (no id, name or place in a window)")]
            }
            return Array(repeating: .click(target, style: clickStyle), count: max(1, repeatCount))
        }
        switch action {
        case .scroll:
            return []
        case .moveMouse:
            guard applicationBundleIdentifier != nil, target.locator != nil else { return [] }
            return [.hover(target)]
        case .click:
            return clicks(.single)
        case .doubleClick:
            return clicks(KitClickStyle(clickCount: 2))
        case .tripleClick:
            return clicks(KitClickStyle(clickCount: 3))
        case .rightClick:
            return clicks(KitClickStyle(usesRightButton: true))
        case let .withModifierKeys(heldKeys, innerAction):
            switch innerAction {
            case .click: return clicks(KitClickStyle(heldModifierKeys: heldKeys))
            case .doubleClick: return clicks(KitClickStyle(clickCount: 2, heldModifierKeys: heldKeys))
            case .tripleClick: return clicks(KitClickStyle(clickCount: 3, heldModifierKeys: heldKeys))
            case .rightClick: return clicks(KitClickStyle(usesRightButton: true, heldModifierKeys: heldKeys))
            case .scroll: return []
            default: return [.unrepeatable("a drag with keys held")]
            }
        case .drag:
            guard applicationBundleIdentifier != nil, target.locator != nil, let dragOffset = receipt.kitDragOffset else {
                return [.unrepeatable("a drag from something elfhub couldn't find again")]
            }
            // Onto an element it can find again, unless that's what it
            // started on (a slider's thumb): then by how far it moved.
            let dropTarget = receipt.kitDropTarget.flatMap { dropTarget in
                dropTarget.locator != nil && dropTarget.locatorIgnoringNearPoint != target.locatorIgnoringNearPoint
                    && dropTarget.applicationBundleIdentifier == applicationBundleIdentifier ? dropTarget : nil
            }
            return [.drag(from: target, onto: dropTarget, offset: dragOffset)]
        case let .type(text):
            guard let applicationBundleIdentifier else { return [.unrepeatable("typing in an app elfhub couldn't tell")] }
            return Array(repeating: .type(text: text, applicationBundleIdentifier: applicationBundleIdentifier, fieldName: target.name), count: max(1, repeatCount))
        case let .key(comboString):
            guard let applicationBundleIdentifier else { return [.unrepeatable("keys in an app elfhub couldn't tell")] }
            return Array(repeating: .keys(combo: comboString, applicationBundleIdentifier: applicationBundleIdentifier), count: max(1, repeatCount))
        case let .openWebsite(url):
            guard let applicationBundleIdentifier else { return [.unrepeatable("opening a page in a browser elfhub couldn't tell")] }
            return [.openWebsite(url: url, browserBundleIdentifier: applicationBundleIdentifier)]
        case .openApplication:
            guard let applicationBundleIdentifier else { return [.unrepeatable("opening an app elfhub couldn't tell")] }
            return [.openApplication(bundleIdentifier: applicationBundleIdentifier)]
        // Kept in memory, like typed text: a paste of it later is written as typing it
        // (`KitCommandWriter.withClipboardPastesAsTyping`), so the text becomes an input, never part of a script.
        case let .writeClipboard(text):
            guard let applicationBundleIdentifier else { return [.unrepeatable("putting text on the clipboard in an app elfhub couldn't tell")] }
            return [.clipboardText(text: text, applicationBundleIdentifier: applicationBundleIdentifier)]
        // Chosen again by its path with `elfhub act menu`, through the same hard lines and refusals as any kit step.
        case let .chooseMenuItem(path):
            guard let applicationBundleIdentifier, path.count >= 2, path.count <= MenuBarPathResolver.maximumPathLevels else {
                return [.unrepeatable("a menu command in an app elfhub couldn't tell")]
            }
            return [.menuCommand(path: path, applicationBundleIdentifier: applicationBundleIdentifier)]
        // A control's id lasts one sub-task's list, but the receipt holds the control as a kit finds it again (role and
        // name, or its place in its window): a kit clicks it with the pointer. Element steps never run in web content.
        case .pressElement:
            guard applicationBundleIdentifier != nil, target.locator != nil else {
                return [.unrepeatable("a control pressed that elfhub couldn't find again (no name or place in a window)")]
            }
            return Array(repeating: .click(target), count: max(1, repeatCount))
        // A field set by its id: clicked, all of it selected, and the text typed over it (an input, never in the script).
        case let .setElementText(_, text):
            guard let applicationBundleIdentifier, target.locator != nil else {
                return [.unrepeatable("a field filled that elfhub couldn't find again (no name or place in a window)")]
            }
            return [
                .click(target),
                .keys(combo: "cmd+a", applicationBundleIdentifier: applicationBundleIdentifier),
                .type(text: text, applicationBundleIdentifier: applicationBundleIdentifier, fieldName: target.name),
            ]
        // An outline's number lasts until the page's next outline.
        case .fillBrowserField, .scrollBrowserElementIntoView:
            return [.unrepeatable("a page element filled or scrolled to by its number")]
        }
    }
}

// MARK: - What the Elf asks to save

/// One input of a command an Elf saves, with the value it had this time
/// (used only to find where it was typed; never written).
nonisolated struct KitSaveInput: Equatable, Sendable {
    var name: String
    var description: String
    var valueThisTime: String
}

/// hand_to_screen_agent's `save_as`: what to call the command, which kit
/// it belongs in (optional) and its inputs.
nonisolated struct KitSaveRequest: Equatable, Sendable {
    var kitName: String?
    var commandName: String
    var description: String
    var inputs: [KitSaveInput]
    /// The numbers (from 1, as the screen agent's report lists them) of the steps that did the job; empty: all of them.
    /// Only save_screen_steps sets it (`SaveScreenStepsTool.stepNumbers(from:)`): save_as is written before the report.
    var stepNumbers: [Int] = []

    /// The `save_as` object; nil when it has no command name.
    init?(saveAsObject: [String: Any]) {
        let commandName = (saveAsObject["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !commandName.isEmpty else { return nil }
        self.commandName = commandName
        let kitName = (saveAsObject["kit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.kitName = kitName.isEmpty ? nil : kitName
        self.description = (saveAsObject["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let inputObjects = (saveAsObject["inputs"] as? [[String: Any]]) ?? []
        self.inputs = inputObjects.compactMap { inputObject in
            let inputName = ElfSkill.slug(forName: inputObject["name"] as? String ?? "", fallback: "")
            guard KitCommandReference.isSlug(inputName) else { return nil }
            let valueThisTime: String
            if let stringValue = inputObject["value"] as? String {
                valueThisTime = stringValue
            } else if let numberValue = inputObject["value"] as? NSNumber {
                valueThisTime = numberValue.stringValue
            } else {
                valueThisTime = ""
            }
            return KitSaveInput(
                name: inputName,
                description: (inputObject["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                valueThisTime: valueThisTime
            )
        }
    }

    init(kitName: String?, commandName: String, description: String, inputs: [KitSaveInput]) {
        self.kitName = kitName
        self.commandName = commandName
        self.description = description
        self.inputs = inputs
    }

    /// The same command again, as a repair: its name and inputs, with the
    /// values they had in the run that worked.
    init(repairing command: KitCommand, inputsThisTime: [String: String]) {
        self.init(
            kitName: nil,
            commandName: command.slug,
            description: command.description,
            inputs: command.inputs.map { commandInput in
                KitSaveInput(name: commandInput.name, description: commandInput.description, valueThisTime: inputsThisTime[commandInput.name] ?? "")
            }
        )
    }

    /// `steps`, for save_screen_steps.
    static let stepsSchema: [String: Any] = [
        "type": "array",
        "items": ["type": "integer"],
        "description": "only these steps, by their numbers in the report's \"steps it took\" (with several sub-tasks, numbered on through them in order): the ones that did the job, leaving out looks, detours, mistakes and checks. Left out: every step",
    ]

    /// The JSON schema of `save_as`, for the hand-over tool.
    @MainActor
    static let saveAsSchema: [String: Any] = [
        "type": "object",
        "description": "Save these steps as a kit command, so the next time it's one kit call instead of a hand-over. Use it for a job likely to come back (the same steps, maybe with different values). It's saved only if the screen agent reports it done and it passes elfhub's check.",
        "properties": [
            "command": ["type": "string", "description": "the command's name, a few words: \"send message\""],
            "description": ["type": "string", "description": "what it does, in a sentence"],
            "kit": ["type": "string", "description": "the kit it belongs in (\"LinkedIn\"); left out, it's the kit for the site or app it worked in"],
            "inputs": [
                "type": "array",
                "description": "the values that change from one time to the next, each with the value it has this time: as typed, in an address, or the exact name of something clicked (a file picked, a person chosen), which is then found by this input next time",
                "items": [
                    "type": "object",
                    "properties": [
                        "name": ["type": "string"],
                        "description": ["type": "string"],
                        "value": ["type": "string", "description": "its value this time"],
                    ],
                    "required": ["name", "value"],
                ],
            ],
        ],
        "required": ["command", "description"],
    ]
}

// MARK: - Writing the command

/// A command ready to save: its COMMAND.md, its script, and where it
/// worked (for choosing its kit).
nonisolated struct KitCommandDraft: Equatable, Sendable {
    var command: KitCommand
    var script: String?
    /// Apps it worked in that aren't browsers (a browser's pages are sites).
    var applicationBundleIdentifiers: [String]
    var websiteHosts: [String]
    /// What a recording's controls' names say it does, whether or not the name is in the script
    /// (`KitCommandWriter.effectsOfRecordedSteps`).
    var effectsOfRecordedSteps: [KitEffect] = []
}

nonisolated enum KitCommandWriterProblem: Error, Equatable, Sendable {
    case nothingToSave
    case unrepeatableStep(stepNumber: Int, description: String)

    var reason: String {
        switch self {
        case .nothingToSave:
            return "the screen agent did nothing on the screen that a command could repeat."
        case let .unrepeatableStep(stepNumber, description):
            return "step \(stepNumber) was \(description), which a kit command can't repeat yet."
        }
    }
}

nonisolated enum KitCommandWriter {
    static let elementWaitSeconds = 15
    /// In every script elfhub writes from a recording, for people reading
    /// it. It decides nothing (a user's edit keeps it): whether a repair may
    /// rewrite a command is `KitCommandAuthorship`'s call, by the code's hash.
    static let recordedScriptMarker = "written by elfhub from the screen agent's steps"
    static let handRunNotesHeading = "## Done by hand"
    static let handRunNoteStart = "When the script stopped"
    static let maximumHandRunNotes = 3
    static let maximumAddressCharacters = 500

    /// Why text the run put on the clipboard and never pasted can't be repeated: a kit doesn't fill the clipboard.
    static let clipboardTextNeverPastedDescription = "putting text on the clipboard that was never pasted"
    /// A paste whose text the recording doesn't hold: after a copy or cut, or of what the clipboard had before the run.
    /// Typed again it would be stale text, and pressed again it would paste whatever the user's clipboard holds then.
    static let pasteOfUnknownClipboardDescription = "pasting text the recording doesn't hold (copied or cut on screen, or already on the clipboard)"
    static let menuTitleWithTypedTextDescription = "a menu command named after text the run typed (written into the script, it would keep this time's text)"

    /// Typed text shorter than this ("1", "ok") is too common to tell inside a longer menu title.
    static let shortestTypedTextFoundInsideATitle = 3

    /// A menu step whose title is, or holds, text the run typed or an input's value can't be written: a title equal to
    /// an input's value is that input (`KitShell.menuTitleArgument`), any other is unrepeatable, never literal text.
    static func withMenuTitlesHoldingTypedTextUnrepeatable(_ recordedSteps: [KitRecordedStep], inputs: [KitSaveInput]) -> [KitRecordedStep] {
        func compared(_ text: String) -> String { oneLine(text).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let inputValues = Set(inputs.map { compared($0.valueThisTime) }.filter { !$0.isEmpty })
        var typedTexts = inputValues
        for recordedStep in recordedSteps {
            if case let .type(text, _, _) = recordedStep, !compared(text).isEmpty { typedTexts.insert(compared(text)) }
        }
        return recordedSteps.map { recordedStep in
            guard case let .menuCommand(path, _) = recordedStep else { return recordedStep }
            let holdsTypedText = path.contains { title in
                let comparedTitle = compared(title)
                guard !inputValues.contains(comparedTitle) else { return false }
                return typedTexts.contains { typedText in
                    comparedTitle == typedText || (typedText.count >= shortestTypedTextFoundInsideATitle && comparedTitle.contains(typedText))
                }
            }
            return holdsTypedText ? .unrepeatable(menuTitleWithTypedTextDescription) : recordedStep
        }
    }

    /// What the recorded controls' and menu items' own names say the command does (a link named Delete found by its
    /// id, whose name isn't written into the script): a Kit Spec command declares them.
    static func effectsOfRecordedSteps(_ recordedSteps: [KitRecordedStep]) -> [KitEffect] {
        var namedTexts: [String] = []
        for recordedStep in recordedSteps {
            switch recordedStep {
            case let .click(target, _), let .hover(target):
                if let name = target.name { namedTexts.append(name) }
            case let .drag(from: startTarget, onto: dropTarget, _):
                namedTexts += [startTarget.name, dropTarget?.name].compactMap { $0 }
            case let .menuCommand(path, _):
                namedTexts += path
            default:
                continue
            }
        }
        return KitEffect.ordered(Array(namedTexts.reduce(into: Set<KitEffect>()) { effects, namedText in
            effects.formUnion(KitDeclaredEffects.effects(ofControlTitle: namedText))
        }))
    }

    /// The steps with each paste (⌘V and the other paste keys) of text the run itself put on the clipboard written as
    /// typing that text, so the text becomes an input like any typed text and the script never holds it. The clipboard
    /// write itself becomes nothing; one never pasted is a step a kit can't repeat. A paste with no clipboard write of the
    /// run's before it stays the keys it was (it pastes whatever the clipboard holds then).
    @MainActor
    static func withClipboardPastesAsTyping(_ recordedSteps: [KitRecordedStep]) -> [KitRecordedStep] {
        var foldedSteps: [KitRecordedStep] = []
        var latestClipboardText: String?
        // Where each clipboard write stands in `foldedSteps`, until a paste shows it was used.
        var unpastedClipboardWriteIndex: Int?
        var pastedClipboardWriteIndexes: Set<Int> = []
        for recordedStep in recordedSteps {
            if case let .clipboardText(text, _) = recordedStep {
                latestClipboardText = text
                unpastedClipboardWriteIndex = foldedSteps.count
                foldedSteps.append(.unrepeatable(clipboardTextNeverPastedDescription))
            } else if recordedStep.pastes {
                // Only text this recording put there is typed; a copy's or the user's own clipboard isn't known.
                guard let pastedText = latestClipboardText, let applicationBundleIdentifier = recordedStep.applicationBundleIdentifier else {
                    foldedSteps.append(.unrepeatable(pasteOfUnknownClipboardDescription))
                    continue
                }
                if let unpastedClipboardWriteIndex { pastedClipboardWriteIndexes.insert(unpastedClipboardWriteIndex) }
                unpastedClipboardWriteIndex = nil
                foldedSteps.append(.type(text: pastedText, applicationBundleIdentifier: applicationBundleIdentifier, fieldName: nil))
            } else {
                // A copy or cut replaces the clipboard with text the recording never sees.
                if recordedStep.copiesOrCuts { latestClipboardText = nil }
                foldedSteps.append(recordedStep)
            }
        }
        return foldedSteps.enumerated()
            .filter { !pastedClipboardWriteIndexes.contains($0.offset) }
            .map(\.element)
    }

    /// The screen command for these steps. Its hints, for the screen agent
    /// if it ever fails, are built from the steps themselves (`hintLines`),
    /// never from this run's address or typed text.
    @MainActor
    static func screenCommand(
        from stepsAsRecorded: [KitRecordedStep],
        saveRequest: KitSaveRequest,
        doneWhen: String,
        recordedOn recordingDate: Date
    ) -> Result<KitCommandDraft, KitCommandWriterProblem> {
        let recordedSteps = withMenuTitlesHoldingTypedTextUnrepeatable(withClipboardPastesAsTyping(stepsAsRecorded), inputs: saveRequest.inputs)
        guard !recordedSteps.isEmpty else { return .failure(.nothingToSave) }
        for (stepIndex, recordedStep) in recordedSteps.enumerated() {
            if case let .unrepeatable(description) = recordedStep {
                return .failure(.unrepeatableStep(stepNumber: stepIndex + 1, description: description))
            }
        }

        var commandInputs = saveRequest.inputs.map { KitCommandInput(name: $0.name, description: $0.description) }
        var typedTextInputCount = 0
        var typedTextInputNames: [String] = []
        var applicationBundleIdentifiers: [String] = []
        var websiteHosts: [String] = []
        func note(application applicationBundleIdentifier: String, host: String?) {
            if let host, !host.isEmpty {
                let lowercasedHost = host.lowercased()
                if !websiteHosts.contains(lowercasedHost) { websiteHosts.append(lowercasedHost) }
            } else if !applicationBundleIdentifiers.contains(applicationBundleIdentifier),
                      // A browser is never a kit's app, even on a step where its page can't be told: its pages are sites.
                      !AccessibilityElementLocator.isBrowser(bundleIdentifier: applicationBundleIdentifier) {
                applicationBundleIdentifiers.append(applicationBundleIdentifier)
            }
        }

        let commandSlug = ElfSkill.slug(forName: saveRequest.commandName, fallback: "command")
        var scriptLines = [
            "#!/bin/sh",
            "# \(oneLine(saveRequest.commandName)): \(recordedScriptMarker)",
            "# (\(recordingDate.formatted(.iso8601.year().month().day()))). Every step goes through elfhub's act wrapper, which checks it first.",
            "set -e",
            "\"$ELFHUB_ACT\" progress \(KitShell.doubleQuoted(oneLine(saveRequest.commandName)) + "…")",
        ]
        // The app the steps are in now: a step in another app brings that
        // one to the front first.
        var currentApplicationBundleIdentifier: String?
        var currentWebsiteHost: String?
        func bringToFront(_ applicationBundleIdentifier: String, host: String?) {
            if currentApplicationBundleIdentifier != applicationBundleIdentifier {
                scriptLines.append("\"$ELFHUB_ACT\" open-app --app \(KitShell.singleQuoted(applicationBundleIdentifier))")
                currentApplicationBundleIdentifier = applicationBundleIdentifier
                currentWebsiteHost = nil
            }
            // A page step on a site the command didn't open: it only goes
            // on when that site is the page in front.
            if let host, !host.isEmpty, currentWebsiteHost != host {
                scriptLines.append("\"$ELFHUB_ACT\" check page-address --app \(KitShell.singleQuoted(applicationBundleIdentifier)) --prefix \(KitShell.singleQuoted("https://" + host)) --timeout 10")
                currentWebsiteHost = host
            }
        }

        for recordedStep in recordedSteps {
            switch recordedStep {
            case let .openWebsite(url, browserBundleIdentifier):
                let addressExpression = addressExpression(for: url, inputs: saveRequest.inputs)
                scriptLines.append("\"$ELFHUB_ACT\" open-url --app \(KitShell.singleQuoted(browserBundleIdentifier)) \(addressExpression)")
                currentApplicationBundleIdentifier = browserBundleIdentifier
                currentWebsiteHost = url.host?.lowercased()
                note(application: browserBundleIdentifier, host: url.host)

            case let .openApplication(bundleIdentifier):
                scriptLines.append("\"$ELFHUB_ACT\" open-app --app \(KitShell.singleQuoted(bundleIdentifier))")
                currentApplicationBundleIdentifier = bundleIdentifier
                currentWebsiteHost = nil
                note(application: bundleIdentifier, host: nil)

            case let .click(target, clickStyle):
                guard let applicationBundleIdentifier = target.applicationBundleIdentifier, let locator = target.locator else { continue }
                bringToFront(applicationBundleIdentifier, host: target.webPageHost?.lowercased())
                let locatorArguments = KitShell.locatorArguments(locator, inputs: saveRequest.inputs)
                let appArgument = KitShell.singleQuoted(applicationBundleIdentifier)
                let styleArguments = clickStyle.isSingle ? "" : " " + clickStyle.argumentsText
                scriptLines.append("\"$ELFHUB_ACT\" wait --app \(appArgument) \(locatorArguments) --timeout \(elementWaitSeconds)")
                scriptLines.append("\"$ELFHUB_ACT\" click --app \(appArgument) \(locatorArguments)\(styleArguments)")
                note(application: applicationBundleIdentifier, host: target.webPageHost)

            case let .hover(target):
                guard let applicationBundleIdentifier = target.applicationBundleIdentifier, let locator = target.locator else { continue }
                bringToFront(applicationBundleIdentifier, host: target.webPageHost?.lowercased())
                let locatorArguments = KitShell.locatorArguments(locator, inputs: saveRequest.inputs)
                let appArgument = KitShell.singleQuoted(applicationBundleIdentifier)
                scriptLines.append("\"$ELFHUB_ACT\" wait --app \(appArgument) \(locatorArguments) --timeout \(elementWaitSeconds)")
                scriptLines.append("\"$ELFHUB_ACT\" hover --app \(appArgument) \(locatorArguments)")
                note(application: applicationBundleIdentifier, host: target.webPageHost)

            case let .drag(startTarget, dropTarget, dragOffset):
                guard let applicationBundleIdentifier = startTarget.applicationBundleIdentifier, let locator = startTarget.locator else { continue }
                bringToFront(applicationBundleIdentifier, host: startTarget.webPageHost?.lowercased())
                let locatorArguments = KitShell.locatorArguments(locator, inputs: saveRequest.inputs)
                let appArgument = KitShell.singleQuoted(applicationBundleIdentifier)
                let letGoArguments = dropTarget?.locator.map { KitShell.locatorArguments($0, optionPrefix: "--to-", inputs: saveRequest.inputs) }
                    ?? "--by \(Int(dragOffset.width.rounded())),\(Int(dragOffset.height.rounded()))"
                scriptLines.append("\"$ELFHUB_ACT\" wait --app \(appArgument) \(locatorArguments) --timeout \(elementWaitSeconds)")
                scriptLines.append("\"$ELFHUB_ACT\" drag --app \(appArgument) \(locatorArguments) \(letGoArguments)")
                note(application: applicationBundleIdentifier, host: startTarget.webPageHost)

            case let .keys(combo, applicationBundleIdentifier):
                bringToFront(applicationBundleIdentifier, host: nil)
                scriptLines.append("\"$ELFHUB_ACT\" keys --app \(KitShell.singleQuoted(applicationBundleIdentifier)) \(KitShell.singleQuoted(combo))")
                note(application: applicationBundleIdentifier, host: currentWebsiteHost)

            case let .type(text, applicationBundleIdentifier, fieldName):
                bringToFront(applicationBundleIdentifier, host: nil)
                let inputName: String
                if let matchingInput = saveRequest.inputs.first(where: { !$0.valueThisTime.isEmpty && $0.valueThisTime == text }) {
                    inputName = matchingInput.name
                } else {
                    // A value that isn't one of the inputs is never written
                    // into the script: it becomes an input of its own.
                    typedTextInputCount += 1
                    inputName = "text-\(typedTextInputCount)"
                    let fieldDescription = fieldName.map { "“\(oneLine($0))”" } ?? "the field in front"
                    commandInputs.append(KitCommandInput(name: inputName, description: "what to type into \(fieldDescription)"))
                }
                typedTextInputNames.append(inputName)
                let inputVariable = KitCommandInput(name: inputName, description: "").environmentVariableName
                scriptLines.append("\"$ELFHUB_ACT\" type --app \(KitShell.singleQuoted(applicationBundleIdentifier)) \"$\(inputVariable)\"")
                note(application: applicationBundleIdentifier, host: currentWebsiteHost)

            case let .menuCommand(path, applicationBundleIdentifier):
                bringToFront(applicationBundleIdentifier, host: nil)
                let titleArguments = path.map { KitShell.menuTitleArgument($0, inputs: saveRequest.inputs) }.joined(separator: " ")
                scriptLines.append("\"$ELFHUB_ACT\" menu --app \(KitShell.singleQuoted(applicationBundleIdentifier)) \(titleArguments)")
                note(application: applicationBundleIdentifier, host: currentWebsiteHost)

            case .unrepeatable, .clipboardText:
                continue
            }
        }
        scriptLines.append("echo \(KitShell.doubleQuoted("Done: " + oneLine(saveRequest.commandName) + "."))")

        let hintLines = ["Recorded from the screen agent's steps on \(recordingDate.formatted(date: .abbreviated, time: .omitted)):"]
            + Self.hintLines(for: recordedSteps, inputs: saveRequest.inputs, typedTextInputNames: typedTextInputNames)
        let command = KitCommand(
            slug: commandSlug,
            name: oneLine(saveRequest.commandName),
            description: oneLine(saveRequest.description.isEmpty ? saveRequest.commandName : saveRequest.description),
            kind: .screen,
            inputs: commandInputs,
            outputs: "",
            doneWhen: oneLine(doneWhen),
            timeoutInSeconds: min(KitCommand.maximumTimeoutInSeconds, 30 + 15 * recordedSteps.count),
            body: hintLines.joined(separator: "\n")
        )
        return .success(KitCommandDraft(
            command: command,
            script: scriptLines.joined(separator: "\n") + "\n",
            applicationBundleIdentifiers: applicationBundleIdentifiers,
            websiteHosts: websiteHosts,
            effectsOfRecordedSteps: effectsOfRecordedSteps(recordedSteps)
        ))
    }

    /// The address with this run's values taken out: scheme, host, port and path, a path segment that is an input's
    /// value as {input-name}, and only the query items whose whole value is an input's value (as name={input-name}).
    /// Every other query item and the fragment are left out: they can carry searches, tokens or someone's data.
    static func addressTemplate(for url: URL, inputs: [KitSaveInput]) -> String {
        guard let addressComponents = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = addressComponents.scheme,
              let host = addressComponents.host, !host.isEmpty,
              // The host is percent-decoded: one holding a character that would change the address or pose as a
              // {placeholder} is refused. Internationalised hosts (münchen.de) are ordinary and stay.
              !Self.hostHasUnsafeCharacter(host) else {
            return ""
        }
        let inputsWithValues = inputs.filter { !$0.valueThisTime.isEmpty }
        func inputNameMatching(wholeValue: String) -> String? {
            inputsWithValues.first { $0.valueThisTime == wholeValue }?.name
        }

        // Some systems return an IPv6 host with its brackets already, some without.
        let hostText = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        var addressText = scheme + "://" + hostText
        if let port = addressComponents.port {
            addressText += ":\(port)"
        }
        let pathSegments = addressComponents.percentEncodedPath
            .components(separatedBy: "/")
            .map { encodedSegment -> String in
                guard let decodedSegment = encodedSegment.removingPercentEncoding else { return encodedSegment }
                if let inputName = inputNameMatching(wholeValue: decodedSegment) {
                    return "{\(inputName)}"
                }
                return encodedSegment
            }
        addressText += pathSegments.joined(separator: "/")

        // A query item is kept only when its whole value is an input's value; one that can't be decided is dropped.
        let queryItemsThatAreInputs = (addressComponents.percentEncodedQueryItems ?? []).compactMap { queryItem -> String? in
            guard let encodedValue = queryItem.value else { return nil }
            // A form's + is a space in a query value (Google, Bing and DuckDuckGo write a search's spaces so), never
            // in a path; the value as written is tried too, for a value that holds a + itself.
            let formDecodedValue = encodedValue.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
            let plainDecodedValue = encodedValue.removingPercentEncoding
            guard let inputName = [formDecodedValue, plainDecodedValue]
                .compactMap({ $0 })
                .compactMap(inputNameMatching(wholeValue:))
                .first else { return nil }
            return "\(queryItem.name)={\(inputName)}"
        }
        if !queryItemsThatAreInputs.isEmpty {
            addressText += "?" + queryItemsThatAreInputs.joined(separator: "&")
        }
        return String(addressText.prefix(maximumAddressCharacters))
    }

    private static func hostHasUnsafeCharacter(_ host: String) -> Bool {
        let unsafeCharacters = CharacterSet(charactersIn: "{}/?#@\\%").union(.whitespacesAndNewlines).union(.controlCharacters)
        return host.unicodeScalars.contains { unsafeCharacters.contains($0) }
    }

    /// The address as a shell word: each {input-name} of its template becomes that input's percent-encoded variable
    /// (`KitCommandInput.percentEncodedEnvironmentVariableName`, which KitCommandRunner sets for every run), so a value
    /// with &, #, +, / or a space stays one query value or one path segment and can't change the rest of the address.
    /// The script holds no encoding code of its own. An elfhub that sets no encoded variable (0.2.0) gets the plain
    /// value instead (`${ELFHUB_URLENCODED_INPUT_Q-$ELFHUB_INPUT_Q}`, only while the encoded one is unset), so a kit
    /// saved now and run there still opens its page rather than one with the input left out.
    static func addressExpression(for url: URL, inputs: [KitSaveInput]) -> String {
        var quotedAddress = KitShell.escapedForDoubleQuotes(addressTemplate(for: url, inputs: inputs))
        // The path and query are percent-encoded, so a literal { can only be a placeholder.
        for addressInput in inputs {
            let commandInput = KitCommandInput(name: addressInput.name, description: "")
            let encodedOrPlainValue = "${\(commandInput.percentEncodedEnvironmentVariableName)-$\(commandInput.environmentVariableName)}"
            quotedAddress = quotedAddress.replacingOccurrences(of: "{\(addressInput.name)}", with: encodedOrPlainValue)
        }
        return "\"" + quotedAddress + "\""
    }

    /// The command's hints with a note of what worked by hand added under
    /// "## Done by hand", keeping the latest few notes.
    @MainActor
    static func bodyWithHandRunNote(
        _ body: String,
        failureReason: String,
        recordedSteps stepsAsRecorded: [KitRecordedStep],
        inputs: [KitSaveInput],
        date: Date
    ) -> String {
        let recordedSteps = withClipboardPastesAsTyping(stepsAsRecorded)
        let bodyParts = body.components(separatedBy: "\n" + handRunNotesHeading + "\n")
        let bodyWithoutNotes = (body.hasPrefix(handRunNotesHeading + "\n") ? "" : bodyParts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        let notesText = body.hasPrefix(handRunNotesHeading + "\n")
            ? String(body.dropFirst(handRunNotesHeading.count + 1))
            : (bodyParts.count > 1 ? bodyParts[1] : "")
        let earlierNotes = notesText
            .components(separatedBy: handRunNoteStart)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { handRunNoteStart + " " + $0 }
        // The reason is the failed run's own words: it can carry an input's value, typed text or an address's query.
        let reasonInputs = inputs + typedTextValues(of: recordedSteps, namedFor: [])
        let newNote = "\(handRunNoteStart) (\(withoutThisRunsValues(failureReason, inputs: reasonInputs))) on \(date.formatted(date: .abbreviated, time: .omitted)), the screen agent did it with:\n"
            + hintLines(for: recordedSteps, inputs: inputs, typedTextInputNames: []).joined(separator: "\n")
        let keptNotes = Array((earlierNotes + [newNote]).suffix(maximumHandRunNotes))
        return (bodyWithoutNotes.isEmpty ? "" : bodyWithoutNotes + "\n\n") + handRunNotesHeading + "\n" + keptNotes.joined(separator: "\n\n")
    }

    /// One line per step a script repeats, built from the recorded steps so it never carries this run's values:
    /// addresses as their template, an input's value as {input-name}, typed text never written (only the input
    /// that takes its place, or in a note the field's name).
    /// `typedTextInputNames` is, per typing step in order, the input the script uses for it (empty for a note).
    @MainActor
    static func hintLines(for stepsAsRecorded: [KitRecordedStep], inputs: [KitSaveInput], typedTextInputNames: [String]) -> [String] {
        let recordedSteps = withClipboardPastesAsTyping(stepsAsRecorded)
        // Anything a step's own words could hold of this run: the inputs' values and every typed text.
        let valuesToHide = inputs + typedTextValues(of: recordedSteps, namedFor: typedTextInputNames)

        func targetText(_ target: KitRecordedTarget) -> String {
            if let domIdentifier = target.domIdentifier, !domIdentifier.isEmpty {
                return "the element with id “\(replacingValues(in: oneLine(domIdentifier), with: valuesToHide))”"
            }
            if let role = target.role, !role.isEmpty, let name = target.name, !name.isEmpty {
                return "“\(replacingValues(in: oneLine(name), with: valuesToHide))” (\(oneLine(role)))"
            }
            let roleText = target.role.flatMap { $0.isEmpty ? nil : oneLine($0) } ?? "control"
            let pointText = target.pointInWindow.map { " at \(Int($0.x)),\(Int($0.y))" } ?? ""
            return "the \(roleText)\(pointText) in its window"
        }
        func placeText(application applicationBundleIdentifier: String, host: String?) -> String {
            let hostText = host.flatMap { $0.isEmpty ? nil : " (\(oneLine($0)))" } ?? ""
            return "in \(applicationBundleIdentifier)\(hostText)"
        }

        var hintLines: [String] = []
        var typingStepIndex = 0
        for recordedStep in recordedSteps {
            switch recordedStep {
            case let .openWebsite(url, browserBundleIdentifier):
                // An address that can't be made safe is left out, never shown raw.
                let template = addressTemplate(for: url, inputs: inputs)
                hintLines.append("- open \(template.isEmpty ? "a web page " : template + " ")in \(browserBundleIdentifier)")
            case let .openApplication(bundleIdentifier):
                hintLines.append("- open \(bundleIdentifier)")
            case let .click(target, clickStyle):
                guard let applicationBundleIdentifier = target.applicationBundleIdentifier, target.locator != nil else { continue }
                var line = "- click \(targetText(target)) \(placeText(application: applicationBundleIdentifier, host: target.webPageHost))"
                if clickStyle.clickCount > 1 { line += ", \(clickStyle.clickCount) clicks" }
                if clickStyle.usesRightButton { line += ", right button" }
                if !clickStyle.heldModifierKeys.isEmpty { line += ", holding " + clickStyle.heldModifierKeys.joined(separator: "+") }
                hintLines.append(line)
            case let .hover(target):
                guard let applicationBundleIdentifier = target.applicationBundleIdentifier, target.locator != nil else { continue }
                hintLines.append("- move the pointer onto \(targetText(target)) \(placeText(application: applicationBundleIdentifier, host: target.webPageHost))")
            case let .drag(startTarget, dropTarget, dragOffset):
                guard let applicationBundleIdentifier = startTarget.applicationBundleIdentifier, startTarget.locator != nil else { continue }
                let letGoText = dropTarget.flatMap { $0.locator == nil ? nil : "onto " + targetText($0) }
                    ?? "by \(Int(dragOffset.width.rounded())),\(Int(dragOffset.height.rounded()))"
                hintLines.append("- drag \(targetText(startTarget)) \(letGoText) \(placeText(application: applicationBundleIdentifier, host: startTarget.webPageHost))")
            case let .keys(combo, applicationBundleIdentifier):
                hintLines.append("- press \(oneLine(combo)) in \(applicationBundleIdentifier)")
            case let .type(text, applicationBundleIdentifier, fieldName):
                let inputName: String?
                if typingStepIndex < typedTextInputNames.count {
                    inputName = typedTextInputNames[typingStepIndex]
                } else {
                    inputName = inputs.first(where: { !$0.valueThisTime.isEmpty && $0.valueThisTime == text })?.name
                }
                typingStepIndex += 1
                if let inputName {
                    hintLines.append("- type {\(inputName)} in \(applicationBundleIdentifier)")
                } else {
                    let fieldText = fieldName.flatMap { oneLine($0).isEmpty ? nil : "“\(replacingValues(in: oneLine($0), with: valuesToHide))”" } ?? "the field in front"
                    hintLines.append("- type text into \(fieldText) in \(applicationBundleIdentifier)")
                }
            case let .menuCommand(path, applicationBundleIdentifier):
                let pathText = path.map { title in
                    let comparedTitle = oneLine(title).lowercased()
                    if let matchingInput = inputs.first(where: { !$0.valueThisTime.isEmpty && oneLine($0.valueThisTime).lowercased() == comparedTitle }) {
                        return "{\(matchingInput.name)}"
                    }
                    return replacingValues(in: oneLine(title), with: valuesToHide)
                }.joined(separator: " › ")
                hintLines.append("- choose \(pathText) in \(applicationBundleIdentifier)")
            case .unrepeatable, .clipboardText:
                continue
            }
        }
        return hintLines
    }

    /// Text from a failed run with each input's value as {input-name} and every address cut back to its host and
    /// path (its query and fragment can carry tokens and searches), on one line of at most 200 characters.
    static func withoutThisRunsValues(_ text: String, inputs: [KitSaveInput]) -> String {
        let withoutValues = replacingValues(in: text, with: inputs)
        let withoutQueries = withoutValues.replacingOccurrences(
            of: #"(https?://[^\s?#"”)]+)[?#][^\s"”)]*"#,
            with: "$1",
            options: .regularExpression
        )
        return String(oneLine(withoutQueries).prefix(200))
    }

    /// Every non-empty value as {its name}, in one pass over the text so a placeholder already written is never
    /// searched again (a one-character value is hidden too: it could be a PIN digit). The longest value is tried
    /// first at each spot, and runs of spaces, tabs, non-breaking spaces and line breaks count as one space.
    private static func replacingValues(in text: String, with valuesToHide: [KitSaveInput]) -> String {
        let valuesLongestFirst = valuesToHide
            .map { (name: $0.name, value: withSingleSpaces($0.valueThisTime)) }
            .filter { !$0.value.isEmpty }
            .sorted { $0.value.count > $1.value.count }
        let spacedText = withSingleSpaces(text)
        guard !valuesLongestFirst.isEmpty else { return spacedText }
        var nameForLowercasedValue: [String: String] = [:]
        for valueToHide in valuesLongestFirst where nameForLowercasedValue[valueToHide.value.lowercased()] == nil {
            nameForLowercasedValue[valueToHide.value.lowercased()] = valueToHide.name
        }
        let alternation = valuesLongestFirst.map { NSRegularExpression.escapedPattern(for: $0.value) }.joined(separator: "|")
        guard let valuesExpression = try? NSRegularExpression(pattern: alternation, options: .caseInsensitive) else {
            // Fail closed: text that can't be searched is left out.
            return ""
        }
        var replacedText = ""
        var copiedUpToIndex = spacedText.startIndex
        let wholeRange = NSRange(spacedText.startIndex..., in: spacedText)
        for match in valuesExpression.matches(in: spacedText, range: wholeRange) {
            guard let matchRange = Range(match.range, in: spacedText) else { continue }
            replacedText += spacedText[copiedUpToIndex..<matchRange.lowerBound]
            let matchedValue = String(spacedText[matchRange])
            replacedText += "{\(nameForLowercasedValue[matchedValue.lowercased()] ?? "typed text")}"
            copiedUpToIndex = matchRange.upperBound
        }
        replacedText += spacedText[copiedUpToIndex...]
        return replacedText
    }

    private static func withSingleSpaces(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The text of each typing step as a value to hide, named by the input its script uses (else "typed text").
    private static func typedTextValues(
        of recordedSteps: [KitRecordedStep],
        namedFor typedTextInputNames: [String]
    ) -> [KitSaveInput] {
        var typedValues: [KitSaveInput] = []
        var typingStepIndex = 0
        for recordedStep in recordedSteps {
            guard case let .type(text, _, _) = recordedStep else { continue }
            let name = typingStepIndex < typedTextInputNames.count ? typedTextInputNames[typingStepIndex] : "typed text"
            typingStepIndex += 1
            typedValues.append(KitSaveInput(name: name, description: "", valueThisTime: text))
        }
        return typedValues
    }

    static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// Shell quoting for the scripts elfhub writes.
nonisolated enum KitShell {
    /// 'text', with any ' closed, escaped and reopened.
    static func singleQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The characters that matter inside double quotes, escaped.
    static func escapedForDoubleQuotes(_ text: String) -> String {
        var escapedText = ""
        for character in text {
            if ["\\", "\"", "$", "`"].contains(character) { escapedText.append("\\") }
            escapedText.append(character)
        }
        return escapedText
    }

    static func doubleQuoted(_ text: String) -> String {
        "\"" + escapedForDoubleQuotes(text) + "\""
    }

    /// A menu title for `elfhub act menu`: quoted, or the input whose value it
    /// is this time ("Window" "$ELFHUB_INPUT_NOTE"), never this time's value.
    static func menuTitleArgument(_ title: String, inputs: [KitSaveInput]) -> String {
        let comparedTitle = KitCommandWriter.oneLine(title).lowercased()
        if let matchingInput = inputs.first(where: { !$0.valueThisTime.isEmpty && KitCommandWriter.oneLine($0.valueThisTime).lowercased() == comparedTitle }) {
            return "\"$\(KitCommandInput(name: matchingInput.name, description: "").environmentVariableName)\""
        }
        return singleQuoted(KitCommandWriter.oneLine(title))
    }

    /// "--dom-id 'x'", "--role 'AXButton' --title 'Send'" or
    /// "--window-point 120,48 --role 'AXButton'"; `optionPrefix` "--to-"
    /// for where a drag lets go.
    /// A recorded element's `elfhub act` locator. A name that is one of the
    /// inputs' values this time (the file picked, the person messaged) is
    /// found by that input next time, never by this time's value.
    static func locatorArguments(_ locator: KitElementLocator, optionPrefix: String = "--", inputs: [KitSaveInput] = []) -> String {
        var locatorParts: [String] = []
        if let domIdentifier = locator.domIdentifier {
            locatorParts.append(optionPrefix + "dom-id " + singleQuoted(domIdentifier))
        }
        if let windowPoint = locator.windowPoint {
            locatorParts.append(optionPrefix + "window-point \(Int(windowPoint.x)),\(Int(windowPoint.y))")
        }
        if let role = locator.role { locatorParts.append(optionPrefix + "role " + singleQuoted(role)) }
        if let title = locator.title {
            let comparedTitle = KitCommandWriter.oneLine(title).lowercased()
            if let matchingInput = inputs.first(where: { !$0.valueThisTime.isEmpty && KitCommandWriter.oneLine($0.valueThisTime).lowercased() == comparedTitle }) {
                let inputVariable = KitCommandInput(name: matchingInput.name, description: "").environmentVariableName
                locatorParts.append(optionPrefix + "title \"$\(inputVariable)\"")
            } else {
                locatorParts.append(optionPrefix + "title " + singleQuoted(KitCommandWriter.oneLine(title)))
            }
        }
        // Only the control's own spot, never a drop target's (`elfhub act` has no `--to-near`), and never beside an id.
        if optionPrefix == "--", locator.domIdentifier == nil, locator.role != nil, locator.title != nil, let nearWindowPoint = locator.nearWindowPoint {
            locatorParts.append("--near \(Int(nearWindowPoint.x)),\(Int(nearWindowPoint.y))")
        }
        return locatorParts.joined(separator: " ")
    }
}

nonisolated extension CompanionScreenAction {
    /// Moving the pointer or scrolling, which leave the screen as it was.
    var isPointerMoveOrScroll: Bool {
        switch self {
        case .moveMouse, .scroll: return true
        default: return false
        }
    }
}

// MARK: - The clipboard in a recording

nonisolated extension KitRecordedStep {
    /// A paste: the paste keys or a Paste menu item (`ComputerUseClipboardRules.isPaste`).
    var pastes: Bool {
        switch self {
        case let .keys(combo, _): return ComputerUseClipboardRules.isPaste(.key(comboString: combo))
        case let .menuCommand(path, _): return ComputerUseClipboardRules.isPaste(.chooseMenuItem(path: path))
        default: return false
        }
    }

    /// A copy or cut on screen (⌘C, ⌘X, a Copy or Cut menu item), which puts text the recording doesn't hold on the clipboard.
    var copiesOrCuts: Bool {
        switch self {
        case let .keys(combo, _): return ComputerUseClipboardRules.mayChangeClipboard(.key(comboString: combo))
        case let .menuCommand(path, _): return ComputerUseClipboardRules.mayChangeClipboard(.chooseMenuItem(path: path))
        default: return false
        }
    }

    /// Any step that changes the clipboard: a write, a copy or a cut.
    var changesTheClipboard: Bool {
        if case .clipboardText = self { return true }
        return copiesOrCuts
    }

    /// The app a keys or menu step went to.
    var applicationBundleIdentifier: String? {
        switch self {
        case let .keys(_, applicationBundleIdentifier), let .menuCommand(_, applicationBundleIdentifier): return applicationBundleIdentifier
        default: return nil
        }
    }
}

// MARK: - Which kit

/// Where a new command goes.
nonisolated struct KitCommandPlacement: Equatable, Sendable {
    var kitSlug: String
    /// Nil when the kit is already here.
    var newKitName: String?

    /// The kit the Elf named (or a new one by that name); else a kit for
    /// the same site, then the same app — an imported one as much as the
    /// Elfs' own; else a new kit named after the site or app. Never one of
    /// elfhub's built-in or official kits, nor someone else's Kit Spec kit: a
    /// request naming one ("Chrome") goes to "Chrome — my commands".
    static func choose(
        saveRequest: KitSaveRequest,
        draft: KitCommandDraft,
        kitsInUse: [Kit],
        library: KitLibrary,
        applicationName: (String) -> String
    ) -> KitCommandPlacement {
        // Every kit Elfs may change (not elfhub's built-in and official ones, nor a Kit Spec kit): Elfs improve
        // imported kits as well as their own.
        let improvableKits = kitsInUse.filter { $0.reasonElfsDontChangeIt == nil }
        if var requestedKitName = saveRequest.kitName {
            var requestedSlug = ElfSkill.slug(forName: requestedKitName, fallback: "kit")
            // A kit Elfs don't change (elfhub's own Chrome, an official or someone else's Kit Spec kit) by that name,
            // and no kit of the Elfs' own by it (one made before saves got their own name is still used): the command
            // goes into the Elfs' own kit beside it, named so the two never read the same.
            let kitsElfsDontChange = (kitsInUse + library.readKits()).filter { $0.reasonElfsDontChangeIt != nil }
            func isNamedLikeTheRequest(_ kit: Kit) -> Bool {
                kit.slug == requestedSlug || ElfSkill.slug(forName: kit.name, fallback: "kit") == requestedSlug
            }
            if !improvableKits.contains(where: isNamedLikeTheRequest), let kitNamedSo = kitsElfsDontChange.first(where: isNamedLikeTheRequest) {
                requestedKitName = kitNamedSo.name + " — my commands"
                requestedSlug = ElfSkill.slug(forName: requestedKitName, fallback: "kit")
            }
            if improvableKits.contains(where: { $0.slug == requestedSlug }) {
                return KitCommandPlacement(kitSlug: requestedSlug)
            }
            // A kit's slug can differ from its name's slug (the name was taken when it was made), so a request
            // by the name still finds it rather than making a second kit.
            if let kitNamedLikeTheRequest = improvableKits
                .filter({ ElfSkill.slug(forName: $0.name, fallback: "kit") == requestedSlug })
                .min(by: { $0.slug < $1.slug }) {
                return KitCommandPlacement(kitSlug: kitNamedLikeTheRequest.slug)
            }
            return KitCommandPlacement(kitSlug: library.uniqueSlug(startingFrom: requestedSlug), newKitName: requestedKitName)
        }
        let draftHosts = Set(draft.websiteHosts.map(Self.withoutWWW))
        if let siteKit = improvableKits.first(where: { kit in kit.websiteHosts.contains { draftHosts.contains(Self.withoutWWW($0)) } }) {
            return KitCommandPlacement(kitSlug: siteKit.slug)
        }
        // Never by a browser a kit lists (an older save may have put one there): every site's job happens in one.
        let draftApplications = Set(draft.applicationBundleIdentifiers.filter { !AccessibilityElementLocator.isBrowser(bundleIdentifier: $0) })
        if let appKit = improvableKits.first(where: { kit in kit.applicationBundleIdentifiers.contains { draftApplications.contains($0) } }) {
            return KitCommandPlacement(kitSlug: appKit.slug)
        }
        let newKitName = draft.websiteHosts.first.map(Self.siteName)
            ?? draft.applicationBundleIdentifiers.first(where: draftApplications.contains).map(applicationName)
            ?? "My commands"
        return KitCommandPlacement(
            kitSlug: library.uniqueSlug(startingFrom: ElfSkill.slug(forName: newKitName, fallback: "kit")),
            newKitName: newKitName
        )
    }

    static func withoutWWW(_ host: String) -> String {
        let lowercasedHost = host.lowercased()
        return lowercasedHost.hasPrefix("www.") ? String(lowercasedHost.dropFirst(4)) : lowercasedHost
    }

    /// "www.linkedin.com" → "Linkedin"; "mail.google.com" → "Google".
    static func siteName(_ host: String) -> String {
        let hostLabels = withoutWWW(host).split(separator: ".").map(String.init)
        let mainLabel = hostLabels.count >= 2 ? hostLabels[hostLabels.count - 2] : (hostLabels.first ?? host)
        return mainLabel.prefix(1).uppercased() + mainLabel.dropFirst()
    }
}
