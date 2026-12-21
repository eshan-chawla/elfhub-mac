//
//  KitRecordingTests.swift
//  elfhubTests
//
//  Elfs making their own kit commands: the screen agent's steps as kit
//  steps (KitRecordedStep), turned into a run.sh with typed values as
//  inputs and never written (KitCommandWriter), the kit a command goes
//  into (KitCommandPlacement), saving with the kit's check and putting it
//  back when it doesn't pass (KitCommandSaver), and save_command. Throwaway
//  folders; the "model" is a closure; scripts run with /bin/sh.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct KitRecordingTests {

    private static let chrome = "com.google.Chrome"
    private static let numbers = "com.apple.iWork.Numbers"

    private static func pageTarget(domIdentifier: String? = nil, role: String? = nil, name: String? = nil, host: String = "www.linkedin.com") -> KitRecordedTarget {
        KitRecordedTarget(applicationBundleIdentifier: chrome, domIdentifier: domIdentifier, role: role, name: name, webPageHost: host)
    }

    private static func receipt(target: KitRecordedTarget?, application: String? = chrome) -> ComputerUseStepReceipt {
        ComputerUseStepReceipt(actionDescription: "click", applicationBundleIdentifier: application, kitTarget: target)
    }

    // MARK: Steps

    @Test func screenStepsBecomeKitStepsAndScrollingBecomesNothing() {
        let click = CompanionScreenAction.click(screenshotPixel: .zero, label: nil, screenNumber: nil)
        #expect(KitRecordedStep.steps(for: click, repeatCount: 2, receipt: Self.receipt(target: Self.pageTarget(domIdentifier: "send"))) == [
            .click(Self.pageTarget(domIdentifier: "send")), .click(Self.pageTarget(domIdentifier: "send")),
        ])
        let scroll = CompanionScreenAction.scroll(screenshotPixel: .zero, direction: .down, screenNumber: nil)
        #expect(KitRecordedStep.steps(for: scroll, repeatCount: 1, receipt: Self.receipt(target: nil)).isEmpty)
        #expect(KitRecordedStep.steps(for: .type(text: "hi"), repeatCount: 1, receipt: Self.receipt(target: Self.pageTarget(name: "Message"))) == [
            .type(text: "hi", applicationBundleIdentifier: Self.chrome, fieldName: "Message"),
        ])
        // A click on something with no id, name or place in a window can't be found again.
        #expect(KitRecordedStep.steps(for: click, repeatCount: 1, receipt: Self.receipt(target: Self.pageTarget())) == [
            .unrepeatable("a click on something elfhub couldn't find again (no id, name or place in a window)"),
        ])
        // …but with its place in its window, it can.
        let unnamedIcon = KitRecordedTarget(applicationBundleIdentifier: Self.numbers, role: "AXButton", pointInWindow: CGPoint(x: 120, y: 48))
        #expect(KitRecordedStep.steps(for: click, repeatCount: 1, receipt: Self.receipt(target: unnamedIcon, application: Self.numbers)) == [
            .click(unnamedIcon),
        ])
        #expect(unnamedIcon.locator == KitElementLocator(role: "AXButton", windowPoint: CGPoint(x: 120, y: 48)))

        let row = Self.pageTarget(domIdentifier: "row")
        let doubleClick = CompanionScreenAction.doubleClick(screenshotPixel: .zero, label: nil, screenNumber: nil)
        #expect(KitRecordedStep.steps(for: doubleClick, repeatCount: 1, receipt: Self.receipt(target: row)) == [.click(row, style: KitClickStyle(clickCount: 2))])
        let rightClick = CompanionScreenAction.rightClick(screenshotPixel: .zero, label: nil, screenNumber: nil)
        #expect(KitRecordedStep.steps(for: rightClick, repeatCount: 1, receipt: Self.receipt(target: row)) == [.click(row, style: KitClickStyle(usesRightButton: true))])
        let commandClick = CompanionScreenAction.withModifierKeys(["cmd"], click)
        #expect(KitRecordedStep.steps(for: commandClick, repeatCount: 1, receipt: Self.receipt(target: row)) == [.click(row, style: KitClickStyle(heldModifierKeys: ["cmd"]))])
        let hover = CompanionScreenAction.moveMouse(screenshotPixel: .zero, screenNumber: nil)
        #expect(KitRecordedStep.steps(for: hover, repeatCount: 1, receipt: Self.receipt(target: row)) == [.hover(row)])
        // Moving the pointer onto nothing in particular is left out.
        #expect(KitRecordedStep.steps(for: hover, repeatCount: 1, receipt: Self.receipt(target: Self.pageTarget())).isEmpty)

        let drag = CompanionScreenAction.drag(fromScreenshotPixel: .zero, toScreenshotPixel: CGPoint(x: 10, y: 0), screenNumber: nil)
        var dragReceipt = Self.receipt(target: row)
        dragReceipt.kitDragOffset = CGSize(width: 80, height: 0)
        dragReceipt.kitDropTarget = Self.pageTarget(domIdentifier: "done-column")
        #expect(KitRecordedStep.steps(for: drag, repeatCount: 1, receipt: dragReceipt) == [
            .drag(from: row, onto: Self.pageTarget(domIdentifier: "done-column"), offset: CGSize(width: 80, height: 0)),
        ])
        // Dropped back onto what it started on (a slider's thumb): by how far it moved.
        dragReceipt.kitDropTarget = row
        #expect(KitRecordedStep.steps(for: drag, repeatCount: 1, receipt: dragReceipt) == [.drag(from: row, onto: nil, offset: CGSize(width: 80, height: 0))])
    }

    // MARK: Element and clipboard steps (0.3.0's screen agent)

    private static let systemSettings = "com.apple.systempreferences"
    private static let notes = "com.apple.Notes"

    @Test func aControlPressedByItsIdIsRecordedAsAClickOnItsRoleAndName() {
        let appearance = KitRecordedTarget(applicationBundleIdentifier: Self.systemSettings, role: "AXButton", name: "Appearance", pointInWindow: CGPoint(x: 80, y: 300))
        let press = CompanionScreenAction.pressElement(identifier: "c3", title: "Appearance")
        #expect(KitRecordedStep.steps(for: press, repeatCount: 1, receipt: Self.receipt(target: appearance, application: Self.systemSettings)) == [.click(appearance)])
        // Without anything a kit could find it by, it stays a step a kit can't repeat.
        let nothingToFindItBy = KitRecordedTarget(applicationBundleIdentifier: Self.systemSettings)
        guard case .unrepeatable = KitRecordedStep.steps(for: press, repeatCount: 1, receipt: Self.receipt(target: nothingToFindItBy, application: Self.systemSettings)).first else {
            Issue.record("a control with no id, name or place can't be found again")
            return
        }
    }

    @Test func aFieldFilledByItsIdIsRecordedAsClickSelectAllAndTyping() {
        let titleField = KitRecordedTarget(applicationBundleIdentifier: Self.notes, role: "AXTextField", name: "Title", pointInWindow: CGPoint(x: 200, y: 40))
        let setText = CompanionScreenAction.setElementText(identifier: "c7", text: "Shopping list")
        #expect(KitRecordedStep.steps(for: setText, repeatCount: 1, receipt: Self.receipt(target: titleField, application: Self.notes)) == [
            .click(titleField),
            .keys(combo: "cmd+a", applicationBundleIdentifier: Self.notes),
            .type(text: "Shopping list", applicationBundleIdentifier: Self.notes, fieldName: "Title"),
        ])
    }

    @Test func aClipboardWriteThenPasteIsWrittenAsTyping() throws {
        let writeClipboard = CompanionScreenAction.writeClipboard(text: "milk, eggs")
        let clipboardSteps = KitRecordedStep.steps(for: writeClipboard, repeatCount: 1, receipt: Self.receipt(target: nil, application: Self.notes))
        #expect(clipboardSteps == [.clipboardText(text: "milk, eggs", applicationBundleIdentifier: Self.notes)])

        let draft = try KitCommandWriter.screenCommand(
            from: [.openApplication(bundleIdentifier: Self.notes), .keys(combo: "cmd+n", applicationBundleIdentifier: Self.notes)]
                + clipboardSteps
                + [.keys(combo: "cmd+a", applicationBundleIdentifier: Self.notes), .keys(combo: "cmd+v", applicationBundleIdentifier: Self.notes)],
            saveRequest: KitSaveRequest(kitName: nil, commandName: "new note with list", description: "", inputs: [
                KitSaveInput(name: "items", description: "what goes in the list", valueThisTime: "milk, eggs"),
            ]),
            doneWhen: "", recordedOn: Date()
        ).get()
        let script = try #require(draft.script)
        #expect(script.contains("\"$ELFHUB_ACT\" type --app 'com.apple.Notes' \"$ELFHUB_INPUT_ITEMS\"\n"))
        #expect(!script.contains("milk"))
        #expect(!script.contains("cmd+v"))
        #expect(draft.command.body.contains("- type {items} in com.apple.Notes"))
        #expect(!draft.command.body.contains("milk"))
    }

    @Test func aClipboardWriteThatIsNeverPastedCantBeRepeated() {
        let result = KitCommandWriter.screenCommand(
            from: [.openApplication(bundleIdentifier: Self.notes), .clipboardText(text: "milk", applicationBundleIdentifier: Self.notes)],
            saveRequest: KitSaveRequest(kitName: nil, commandName: "copy", description: "", inputs: []),
            doneWhen: "", recordedOn: Date()
        )
        guard case let .failure(problem) = result, case .unrepeatableStep = problem else {
            Issue.record("a clipboard write that is never pasted can't be saved")
            return
        }
        #expect(!problem.reason.contains("milk"))
    }

    @Test func aMenuCommandIsRecordedAndWrittenAsAMenuStepByItsPath() throws {
        let chooseBold = CompanionScreenAction.chooseMenuItem(path: ["Format", "Font", "Bold"])
        let steps = KitRecordedStep.steps(for: chooseBold, repeatCount: 1, receipt: Self.receipt(target: nil, application: Self.notes))
        #expect(steps == [.menuCommand(path: ["Format", "Font", "Bold"], applicationBundleIdentifier: Self.notes)])

        let draft = try KitCommandWriter.screenCommand(
            from: [.openApplication(bundleIdentifier: Self.notes)] + steps
                + [.menuCommand(path: ["Window", "Groceries"], applicationBundleIdentifier: Self.notes)],
            saveRequest: KitSaveRequest(kitName: nil, commandName: "bold", description: "", inputs: [
                KitSaveInput(name: "note", description: "the note's window", valueThisTime: "Groceries"),
            ]),
            doneWhen: "", recordedOn: Date()
        ).get()
        let script = try #require(draft.script)
        #expect(script.contains("\"$ELFHUB_ACT\" menu --app 'com.apple.Notes' 'Format' 'Font' 'Bold'\n"))
        // A title that is an input's value this time is that input next time.
        #expect(script.contains("\"$ELFHUB_ACT\" menu --app 'com.apple.Notes' 'Window' \"$ELFHUB_INPUT_NOTE\"\n"))
        #expect(!script.contains("Groceries"))
        #expect(draft.command.body.contains("- choose Format › Font › Bold in com.apple.Notes"))
        #expect(draft.command.body.contains("- choose Window › {note} in com.apple.Notes"))
        for actLine in script.components(separatedBy: "\n") where actLine.hasPrefix("\"$ELFHUB_ACT\" menu ") {
            let request = try Self.parsedRequest(fromActLine: actLine)
            #expect(request.step == .menu)
            #expect(request.applicationBundleIdentifier == Self.notes)
        }
    }

    /// A menu title made of what the run typed (a note's title in Window, a document named after the text) is never
    /// written into a script: it is the input whose value it is, or the recording can't be repeated.
    @Test func aMenuTitleHoldingTypedTextIsNeverWrittenLiterally() throws {
        let typedThenChosen: [KitRecordedStep] = [
            .openApplication(bundleIdentifier: Self.notes),
            .type(text: "Groceries", applicationBundleIdentifier: Self.notes, fieldName: "Title"),
            .menuCommand(path: ["Window", "Groceries — Notes"], applicationBundleIdentifier: Self.notes),
        ]
        let request = KitSaveRequest(kitName: nil, commandName: "find note", description: "", inputs: [])
        guard case let .failure(.unrepeatableStep(stepNumber, description)) = KitCommandWriter.screenCommand(
            from: typedThenChosen, saveRequest: request, doneWhen: "", recordedOn: Date()
        ) else {
            Issue.record("a menu title holding typed text was written into the script")
            return
        }
        #expect(stepNumber == 3)
        #expect(description == KitCommandWriter.menuTitleWithTypedTextDescription)
        #expect(!description.contains("Groceries"))

        // Equal to typed text that isn't one of the inputs: the same.
        let equalToTyped = typedThenChosen.prefix(2) + [.menuCommand(path: ["Window", "groceries"], applicationBundleIdentifier: Self.notes)]
        guard case .failure(.unrepeatableStep) = KitCommandWriter.screenCommand(from: Array(equalToTyped), saveRequest: request, doneWhen: "", recordedOn: Date()) else {
            Issue.record("a menu title equal to typed text was written into the script")
            return
        }
        // Equal to an input's value: that input.
        let withInput = KitSaveRequest(kitName: nil, commandName: "find note", description: "", inputs: [
            KitSaveInput(name: "note", description: "the note", valueThisTime: "Groceries"),
        ])
        let draft = try KitCommandWriter.screenCommand(from: Array(equalToTyped), saveRequest: withInput, doneWhen: "", recordedOn: Date()).get()
        let script = try #require(draft.script)
        #expect(script.contains("\"$ELFHUB_ACT\" menu --app 'com.apple.Notes' 'Window' \"$ELFHUB_INPUT_NOTE\"\n"))
        #expect(!script.lowercased().contains("groceries"))
        // Short typed text ("1", "ok") doesn't make every title holding it unrepeatable.
        let shortTyping: [KitRecordedStep] = [
            .openApplication(bundleIdentifier: Self.notes),
            .type(text: "1", applicationBundleIdentifier: Self.notes, fieldName: nil),
            .menuCommand(path: ["Format", "Heading 1"], applicationBundleIdentifier: Self.notes),
        ]
        #expect((try? KitCommandWriter.screenCommand(from: shortTyping, saveRequest: request, doneWhen: "", recordedOn: Date()).get()) != nil)
    }

    @Test func aMenuPasteOfTheRunsClipboardTextIsWrittenAsTyping() throws {
        let draft = try KitCommandWriter.screenCommand(
            from: [
                .openApplication(bundleIdentifier: Self.notes),
                .clipboardText(text: "milk", applicationBundleIdentifier: Self.notes),
                .menuCommand(path: ["Edit", "Select All"], applicationBundleIdentifier: Self.notes),
                .menuCommand(path: ["Edit", "Paste"], applicationBundleIdentifier: Self.notes),
            ],
            saveRequest: KitSaveRequest(kitName: nil, commandName: "list", description: "", inputs: []),
            doneWhen: "", recordedOn: Date()
        ).get()
        let script = try #require(draft.script)
        #expect(script.contains("\"$ELFHUB_ACT\" menu --app 'com.apple.Notes' 'Edit' 'Select All'\n"))
        #expect(script.contains("\"$ELFHUB_ACT\" type --app 'com.apple.Notes' \"$ELFHUB_INPUT_TEXT_1\"\n"))
        #expect(!script.contains("'Paste'"))
        #expect(!script.contains("milk"))
    }

    /// A control found by its DOM id keeps its role and name in the script too: the id finds it, and its name says what
    /// pressing it does (a Send or Delete button), which is what a command's effects are read from.
    @Test func aControlFoundByItsIdKeepsItsRoleAndNameInTheScript() throws {
        let sendButton = KitRecordedTarget(applicationBundleIdentifier: Self.chrome, domIdentifier: "send-btn", role: "AXButton", name: "Send", webPageHost: "www.linkedin.com")
        let actLines = try Self.writtenActLines(for: [.click(sendButton)])
        let clickLine = try #require(actLines.first { $0.hasPrefix("\"$ELFHUB_ACT\" click ") })
        #expect(clickLine.contains("--dom-id 'send-btn' --role 'AXButton' --title 'Send'"))
        let request = try Self.parsedRequest(fromActLine: clickLine)
        #expect(request.locator?.domIdentifier == "send-btn")
        #expect(request.locator?.title == "Send")
    }

    /// Only a control's role and name go beside its DOM id (buttons, menu items, checkboxes, tabs: their names are
    /// labels). A row, link, cell or text found by its id is written by the id alone, so a contact's or a thread's name
    /// never lands in a script; what clicking it does still reaches the command's declared effects.
    @Test func aRowOrLinkFoundByItsIdKeepsItsNameOutOfTheScript() throws {
        for (role, name) in [("AXRow", "Jane Doe"), ("AXLink", "Jane Doe"), ("AXCell", "Jane Doe"), ("AXStaticText", "Jane Doe"), ("AXGroup", "Jane Doe")] {
            let target = KitRecordedTarget(applicationBundleIdentifier: Self.chrome, domIdentifier: "thread-7", role: role, name: name, webPageHost: "www.linkedin.com")
            let actLines = try Self.writtenActLines(for: [.click(target)])
            let clickLine = try #require(actLines.first { $0.hasPrefix("\"$ELFHUB_ACT\" click ") })
            #expect(clickLine.hasSuffix("--dom-id 'thread-7'"), "\(role): \(clickLine)")
            #expect(!actLines.joined().contains("Jane"), "\(role)")
        }
        for role in ["AXButton", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXTab", "AXPopUpButton"] {
            let target = KitRecordedTarget(applicationBundleIdentifier: Self.chrome, domIdentifier: "control", role: role, name: "Archive", webPageHost: "www.linkedin.com")
            let clickLine = try #require(try Self.writtenActLines(for: [.click(target)]).first { $0.hasPrefix("\"$ELFHUB_ACT\" click ") })
            #expect(clickLine.contains("--dom-id 'control' --role '\(role)' --title 'Archive'"), "\(role)")
        }
        // A link named Delete, by its id: its name stays out, and the draft still says it deletes.
        let deleteLink = KitRecordedTarget(applicationBundleIdentifier: Self.chrome, domIdentifier: "del", role: "AXLink", name: "Delete conversation", webPageHost: "www.linkedin.com")
        let draft = try KitCommandWriter.screenCommand(
            from: [.openWebsite(url: try #require(URL(string: "https://www.linkedin.com/messaging/")), browserBundleIdentifier: Self.chrome), .click(deleteLink)],
            saveRequest: KitSaveRequest(kitName: nil, commandName: "clean up", description: "", inputs: []),
            doneWhen: "", recordedOn: Date()
        ).get()
        #expect(draft.script?.contains("Delete") == false)
        #expect(draft.effectsOfRecordedSteps == [.delete])
    }

    @Test func aBrowserFieldFilledOrScrolledToByItsNumberStaysUnrepeatable() {
        let field = Self.pageTarget(role: "AXTextField", name: "Search")
        for action in [
            CompanionScreenAction.fillBrowserField(elementNumber: 4, fieldName: "Search", text: "swift"),
            .scrollBrowserElementIntoView(elementNumber: 4, elementName: "Search"),
        ] {
            guard case .unrepeatable = KitRecordedStep.steps(for: action, repeatCount: 1, receipt: Self.receipt(target: field)).first else {
                Issue.record("an outline number lasts one outline")
                continue
            }
        }
    }

    @Test func pointerStepsAreWrittenAsTheirElfhubActSteps() throws {
        let row = Self.pageTarget(domIdentifier: "row", host: "trello.com")
        let draft = try KitCommandWriter.screenCommand(
            from: [
                .click(row, style: KitClickStyle(clickCount: 2)),
                .click(row, style: KitClickStyle(usesRightButton: true, heldModifierKeys: ["cmd", "shift"])),
                .hover(row),
                .drag(from: row, onto: Self.pageTarget(domIdentifier: "done", host: "trello.com"), offset: CGSize(width: 80, height: 0)),
                .drag(from: row, onto: nil, offset: CGSize(width: -40.4, height: 12.6)),
                .click(KitRecordedTarget(applicationBundleIdentifier: Self.numbers, role: "AXButton", pointInWindow: CGPoint(x: 120, y: 48))),
            ],
            saveRequest: KitSaveRequest(kitName: nil, commandName: "move card", description: "", inputs: []),
            doneWhen: "", recordedOn: Date()
        ).get()
        let script = try #require(draft.script)
        #expect(script.contains("\"$ELFHUB_ACT\" click --app 'com.google.Chrome' --dom-id 'row' --count 2\n"))
        #expect(script.contains("\"$ELFHUB_ACT\" click --app 'com.google.Chrome' --dom-id 'row' --right --keys cmd,shift\n"))
        #expect(script.contains("\"$ELFHUB_ACT\" hover --app 'com.google.Chrome' --dom-id 'row'\n"))
        #expect(script.contains("\"$ELFHUB_ACT\" drag --app 'com.google.Chrome' --dom-id 'row' --to-dom-id 'done'\n"))
        #expect(script.contains("\"$ELFHUB_ACT\" drag --app 'com.google.Chrome' --dom-id 'row' --by -40,13\n"))
        #expect(script.contains("\"$ELFHUB_ACT\" click --app 'com.apple.iWork.Numbers' --window-point 120,48 --role 'AXButton'\n"))
        // Every line the converter writes is one `elfhub act` takes.
        for actLine in script.components(separatedBy: "\n") where actLine.hasPrefix("\"$ELFHUB_ACT\" ") {
            let actArguments = try Self.shellWords(String(actLine.dropFirst("\"$ELFHUB_ACT\" ".count)))
            #expect(throws: Never.self) { try KitActArguments.request(from: actArguments, token: "t") }
        }
    }

    private static func writtenActLines(for steps: [KitRecordedStep]) throws -> [String] {
        let draft = try KitCommandWriter.screenCommand(
            from: steps,
            saveRequest: KitSaveRequest(kitName: nil, commandName: "near", description: "", inputs: []),
            doneWhen: "", recordedOn: Date()
        ).get()
        let script = try #require(draft.script)
        return script.components(separatedBy: "\n").filter { $0.hasPrefix("\"$ELFHUB_ACT\" ") }
    }

    private static func parsedRequest(fromActLine actLine: String) throws -> KitActRequest {
        let actArguments = try shellWords(String(actLine.dropFirst("\"$ELFHUB_ACT\" ".count)))
        return try KitActArguments.request(from: actArguments, token: "t")
    }

    @Test func aControlFoundByRoleAndNameIsRecordedWithWhereItWas() throws {
        let deleteButton = KitRecordedTarget(
            applicationBundleIdentifier: Self.numbers, role: "AXButton", name: "Delete", pointInWindow: CGPoint(x: 330, y: 150)
        )
        let actLines = try Self.writtenActLines(for: [.click(deleteButton)])
        let waitLine = try #require(actLines.first { $0.contains(" wait ") })
        let clickLine = try #require(actLines.first { $0.contains(" click ") })
        #expect(waitLine.contains("--role 'AXButton' --title 'Delete' --near 330,150 --timeout"))
        #expect(clickLine.hasSuffix("--role 'AXButton' --title 'Delete' --near 330,150"))
        for actLine in [waitLine, clickLine] {
            let request = try Self.parsedRequest(fromActLine: actLine)
            #expect(request.locator?.nearWindowPoint == CGPoint(x: 330, y: 150))
        }
    }

    @Test func aControlWithNoSpotOrFoundAnotherWayIsRecordedWithoutNear() throws {
        let noSpot = KitRecordedTarget(applicationBundleIdentifier: Self.numbers, role: "AXButton", name: "Delete")
        let foundByDomId = KitRecordedTarget(
            applicationBundleIdentifier: Self.chrome, domIdentifier: "row", webPageHost: "trello.com", pointInWindow: CGPoint(x: 5, y: 6)
        )
        let roleOnly = KitRecordedTarget(applicationBundleIdentifier: Self.numbers, role: "AXButton", pointInWindow: CGPoint(x: 120, y: 48))
        let actLines = try Self.writtenActLines(for: [.click(noSpot), .click(foundByDomId), .click(roleOnly)])
        #expect(!actLines.isEmpty)
        for actLine in actLines { #expect(!actLine.contains("--near")) }
        #expect(actLines.contains { $0.contains("--window-point 120,48 --role 'AXButton'") })
    }

    @Test func aDragOntoAnotherControlGivesNearForItsStartOnly() throws {
        let start = KitRecordedTarget(applicationBundleIdentifier: Self.numbers, role: "AXRow", name: "Report.pdf", pointInWindow: CGPoint(x: 100, y: 40))
        let drop = KitRecordedTarget(applicationBundleIdentifier: Self.numbers, role: "AXRow", name: "Archive", pointInWindow: CGPoint(x: 100, y: 200))
        let actLines = try Self.writtenActLines(for: [.drag(from: start, onto: drop, offset: CGSize(width: 0, height: 160))])
        let dragLine = try #require(actLines.first { $0.contains(" drag ") })
        #expect(dragLine.contains("--role 'AXRow' --title 'Report.pdf' --near 100,40 --to-role 'AXRow' --to-title 'Archive'"))
        #expect(dragLine.hasSuffix("--to-title 'Archive'"))
        #expect(!dragLine.contains("--to-near"))
        #expect(throws: Never.self) { try Self.parsedRequest(fromActLine: dragLine) }
    }

    @Test func aSliderDragIsStillRecordedByHowFarItMoved() throws {
        let thumbBefore = KitRecordedTarget(applicationBundleIdentifier: Self.numbers, role: "AXValueIndicator", name: "Volume", pointInWindow: CGPoint(x: 50, y: 10))
        let thumbAfter = KitRecordedTarget(applicationBundleIdentifier: Self.numbers, role: "AXValueIndicator", name: "Volume", pointInWindow: CGPoint(x: 90, y: 10))
        var dragReceipt = Self.receipt(target: thumbBefore, application: Self.numbers)
        dragReceipt.kitDragOffset = CGSize(width: 40, height: 0)
        dragReceipt.kitDropTarget = thumbAfter
        let drag = CompanionScreenAction.drag(fromScreenshotPixel: .zero, toScreenshotPixel: CGPoint(x: 10, y: 0), screenNumber: nil)
        let steps = KitRecordedStep.steps(for: drag, repeatCount: 1, receipt: dragReceipt)
        #expect(steps == [.drag(from: thumbBefore, onto: nil, offset: CGSize(width: 40, height: 0))])
        let actLines = try Self.writtenActLines(for: steps)
        let dragLine = try #require(actLines.first { $0.contains(" drag ") })
        #expect(dragLine.hasSuffix("--near 50,10 --by 40,0"))
    }

    /// Splits a line of the scripts elfhub writes into words ('…' and "…"
    /// quoting, as /bin/sh would), with $VARIABLES left as they are.
    private static func shellWords(_ line: String) throws -> [String] {
        var words: [String] = []
        var currentWord = ""
        var hasWord = false
        var quoteCharacter: Character?
        var characters = Array(line)[...]
        while let character = characters.popFirst() {
            if let activeQuote = quoteCharacter {
                if character == activeQuote {
                    quoteCharacter = nil
                } else if activeQuote == "\"", character == "\\", let escapedCharacter = characters.popFirst() {
                    currentWord.append(escapedCharacter)
                } else {
                    currentWord.append(character)
                }
            } else if character == "'" || character == "\"" {
                quoteCharacter = character
                hasWord = true
            } else if character == "\\", let escapedCharacter = characters.popFirst() {
                currentWord.append(escapedCharacter)
                hasWord = true
            } else if character == " " {
                if hasWord { words.append(currentWord) }
                currentWord = ""
                hasWord = false
            } else {
                currentWord.append(character)
                hasWord = true
            }
        }
        if hasWord { words.append(currentWord) }
        return words
    }

    // MARK: Writing

    private static func sendMessageRequest() -> KitSaveRequest {
        KitSaveRequest(
            kitName: nil,
            commandName: "send message",
            description: "Sends someone a LinkedIn message",
            inputs: [
                KitSaveInput(name: "recipient", description: "their profile name in the address", valueThisTime: "ada-lovelace"),
                KitSaveInput(name: "message", description: "what to say", valueThisTime: "Hello Ada"),
            ]
        )
    }

    @Test func hintsAreBuiltFromTheStepsAndNeverCarryThisRunsValues() throws {
        let draft = try KitCommandWriter.screenCommand(
            from: [
                .openWebsite(url: try #require(URL(string: "https://www.linkedin.com/messaging/thread/ada-lovelace/?ref=abc&token=s3cret")), browserBundleIdentifier: Self.chrome),
                .click(Self.pageTarget(domIdentifier: "msg-box")),
                .type(text: "Hello Ada", applicationBundleIdentifier: Self.chrome, fieldName: "Write a message"),
                .type(text: "a private aside", applicationBundleIdentifier: Self.chrome, fieldName: "Subject"),
                .keys(combo: "cmd+return", applicationBundleIdentifier: Self.chrome),
                .click(KitRecordedTarget(applicationBundleIdentifier: Self.chrome, role: "AXRow", name: "Ada-Lovelace", webPageHost: "www.linkedin.com"), style: KitClickStyle(clickCount: 2)),
                .click(Self.pageTarget(role: "AXButton", name: "Send")),
            ],
            saveRequest: Self.sendMessageRequest(),
            doneWhen: "",
            recordedOn: Date(timeIntervalSince1970: 0)
        ).get()
        let hintLines = draft.command.body.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }
        #expect(hintLines == [
            "- open https://www.linkedin.com/messaging/thread/{recipient}/ in com.google.Chrome",
            "- click the element with id “msg-box” in com.google.Chrome (www.linkedin.com)",
            "- type {message} in com.google.Chrome",
            "- type {text-1} in com.google.Chrome",
            "- press cmd+return in com.google.Chrome",
            "- click “{recipient}” (AXRow) in com.google.Chrome (www.linkedin.com), 2 clicks",
            "- click “Send” (AXButton) in com.google.Chrome (www.linkedin.com)",
        ])
        for thisRunsValue in ["ada-lovelace", "Ada-Lovelace", "Hello Ada", "private aside", "ref=abc", "s3cret"] {
            #expect(!draft.command.body.contains(thisRunsValue))
        }
    }

    @Test func aShortValueNeverCorruptsAnotherPlaceholderOrLeaksThroughOne() throws {
        let inputs = [
            KitSaveInput(name: "letter", description: "", valueThisTime: "a"),
            KitSaveInput(name: "message", description: "", valueThisTime: "Hello Ada"),
        ]
        let hintLines = KitCommandWriter.hintLines(
            for: [
                .click(KitRecordedTarget(applicationBundleIdentifier: Self.chrome, role: "AXLink", name: "Hello Ada banana pin 7", webPageHost: "trello.com")),
                .type(text: "pin 7", applicationBundleIdentifier: Self.chrome, fieldName: nil),
            ],
            inputs: inputs,
            typedTextInputNames: ["text-1"]
        )
        #expect(hintLines[0] == "- click “{message} b{letter}n{letter}n{letter} {text-1}” (AXLink) in com.google.Chrome (trello.com)")
        let reason = KitCommandWriter.withoutThisRunsValues("Hello Ada and a cat", inputs: inputs)
        #expect(reason == "{message} {letter}nd {letter} c{letter}t")
    }

    @Test func differentWhitespaceInsideATypedValueStillHidesItInANameWrittenWithOneSpace() {
        let hintLines = KitCommandWriter.hintLines(
            for: [
                .click(KitRecordedTarget(applicationBundleIdentifier: Self.chrome, role: "AXRow", name: "Hello Ada", webPageHost: "trello.com")),
                .type(text: "Hello  Ada", applicationBundleIdentifier: Self.chrome, fieldName: nil),
                .click(KitRecordedTarget(applicationBundleIdentifier: Self.chrome, role: "AXRow", name: "Bye Bob", webPageHost: "trello.com")),
                .type(text: "Bye\u{00A0}Bob", applicationBundleIdentifier: Self.chrome, fieldName: nil),
            ],
            inputs: [],
            typedTextInputNames: ["text-1", "text-2"]
        )
        #expect(hintLines[0] == "- click “{text-1}” (AXRow) in com.google.Chrome (trello.com)")
        #expect(hintLines[2] == "- click “{text-2}” (AXRow) in com.google.Chrome (trello.com)")
    }

    @Test func anAddressThatCannotBeMadeSafeIsLeftOutOfAHintNotShownRaw() throws {
        let hintLines = KitCommandWriter.hintLines(
            for: [.openWebsite(url: try #require(URL(string: "https://exa%2Fmple.com/secret?token=s3cret")), browserBundleIdentifier: Self.chrome)],
            inputs: [],
            typedTextInputNames: []
        )
        #expect(hintLines == ["- open a web page in com.google.Chrome"])
    }

    @Test func aDoneByHandNoteIsBuiltFromTheStepsAndItsReasonLosesThisRunsValues() throws {
        let inputs = [KitSaveInput(name: "card", description: "", valueThisTime: "Quarterly numbers")]
        let noted = KitCommandWriter.bodyWithHandRunNote(
            "Open the card first.",
            failureReason: "couldn't find “Quarterly numbers” at https://trello.com/b/abc?invite=T0KEN#x",
            recordedSteps: [
                .click(KitRecordedTarget(applicationBundleIdentifier: Self.chrome, role: "AXLink", name: "Quarterly numbers", webPageHost: "trello.com")),
                .type(text: "done by Friday", applicationBundleIdentifier: Self.chrome, fieldName: "Comment"),
            ],
            inputs: inputs,
            date: Date(timeIntervalSince1970: 0)
        )
        #expect(noted.contains("When the script stopped (couldn't find “{card}” at https://trello.com/b/abc)"))
        #expect(noted.contains("- click “{card}” (AXLink) in com.google.Chrome (trello.com)"))
        #expect(noted.contains("- type text into “Comment” in com.google.Chrome"))
        for thisRunsValue in ["Quarterly numbers", "done by Friday", "T0KEN"] {
            #expect(!noted.contains(thisRunsValue))
        }
    }

    @Test func aRecordingBecomesAScreenCommandWithTypedValuesAsInputs() throws {
        let recordedSteps: [KitRecordedStep] = [
            .openWebsite(url: try #require(URL(string: "https://www.linkedin.com/messaging/thread/ada-lovelace/?ref=abc")), browserBundleIdentifier: Self.chrome),
            .click(Self.pageTarget(domIdentifier: "msg-box")),
            .type(text: "Hello Ada", applicationBundleIdentifier: Self.chrome, fieldName: "Write a message"),
            .type(text: "a private aside", applicationBundleIdentifier: Self.chrome, fieldName: "Subject"),
            .keys(combo: "cmd+return", applicationBundleIdentifier: Self.chrome),
            .click(Self.pageTarget(role: "AXButton", name: "Send it's")),
        ]
        let draft = try KitCommandWriter.screenCommand(
            from: recordedSteps,
            saveRequest: Self.sendMessageRequest(),
            doneWhen: "the message shows in the thread",
            recordedOn: Date(timeIntervalSince1970: 0)
        ).get()
        let script = try #require(draft.script)
        #expect(script.contains(#""$ELFHUB_ACT" open-url --app 'com.google.Chrome' "https://www.linkedin.com/messaging/thread/${ELFHUB_URLENCODED_INPUT_RECIPIENT-$ELFHUB_INPUT_RECIPIENT}/""#))
        // The address's input comes percent-encoded from elfhub (KitCommandRunner.environment): no helper code in the script.
        #expect(!script.contains("percent_encoded"))
        #expect(!script.contains("od -An"))
        #expect(!script.contains("ref=abc"))
        #expect(script.contains("\"$ELFHUB_ACT\" wait --app 'com.google.Chrome' --dom-id 'msg-box' --timeout 15\n\"$ELFHUB_ACT\" click --app 'com.google.Chrome' --dom-id 'msg-box'"))
        #expect(script.contains(#""$ELFHUB_ACT" type --app 'com.google.Chrome' "$ELFHUB_INPUT_MESSAGE""#))
        #expect(script.contains(#""$ELFHUB_ACT" type --app 'com.google.Chrome' "$ELFHUB_INPUT_TEXT_1""#))
        #expect(script.contains("\"$ELFHUB_ACT\" keys --app 'com.google.Chrome' 'cmd+return'"))
        #expect(script.contains("--role 'AXButton' --title 'Send it'\\''s'"))
        #expect(script.hasPrefix("#!/bin/sh\n") && script.contains("\nset -e\n"))
        // What was typed is never written.
        #expect(!script.contains("Hello Ada"))
        #expect(!script.contains("private aside"))
        // The page opened by the command needs no check, and Chrome no open-app.
        #expect(!script.contains("open-app"))
        #expect(!script.contains("check page-address"))

        let command = draft.command
        #expect(command.slug == "send-message")
        #expect(command.kind == .screen)
        #expect(command.inputs.map(\.name) == ["recipient", "message", "text-1"])
        #expect(command.inputs.last?.description == "what to type into “Subject”")
        #expect(command.doneWhen == "the message shows in the thread")
        #expect(command.timeoutInSeconds == 30 + 15 * 6)
        #expect(command.body.contains("- click “Send it's” (AXButton) in com.google.Chrome (www.linkedin.com)"))
        #expect(!command.body.contains("Hello Ada"))
        // A browser's pages are sites, not apps.
        #expect(draft.websiteHosts == ["www.linkedin.com"])
        #expect(draft.applicationBundleIdentifiers.isEmpty)
    }

    @Test func aStepInAnotherAppBringsItForwardAndAPageStepChecksItsSite() throws {
        let draft = try KitCommandWriter.screenCommand(
            from: [
                .click(KitRecordedTarget(applicationBundleIdentifier: Self.numbers, role: "AXButton", name: "Export")),
                .click(Self.pageTarget(domIdentifier: "upload", host: "drive.google.com")),
            ],
            saveRequest: KitSaveRequest(kitName: nil, commandName: "export and upload", description: "", inputs: []),
            doneWhen: "",
            recordedOn: Date()
        ).get()
        let script = try #require(draft.script)
        #expect(script.contains("\"$ELFHUB_ACT\" open-app --app 'com.apple.iWork.Numbers'\n\"$ELFHUB_ACT\" wait --app 'com.apple.iWork.Numbers' --role 'AXButton' --title 'Export'"))
        #expect(script.contains("\"$ELFHUB_ACT\" open-app --app 'com.google.Chrome'\n\"$ELFHUB_ACT\" check page-address --app 'com.google.Chrome' --prefix 'https://drive.google.com' --timeout 10"))
        #expect(draft.applicationBundleIdentifiers == [Self.numbers])
        #expect(draft.websiteHosts == ["drive.google.com"])
    }

    @Test func aClickedNameThatIsAnInputsValueIsFoundByThatInputNextTime() throws {
        let draft = try KitCommandWriter.screenCommand(
            from: [
                .click(Self.pageTarget(role: "AXButton", name: "New", host: "drive.google.com")),
                .click(KitRecordedTarget(applicationBundleIdentifier: Self.chrome, role: "AXRow", name: "Untitled 2.mov")),
            ],
            saveRequest: KitSaveRequest(
                kitName: "Google Drive", commandName: "upload to drive", description: "",
                inputs: [KitSaveInput(name: "file", description: "the file's name in the picker", valueThisTime: "untitled 2.MOV")]
            ),
            doneWhen: "",
            recordedOn: Date()
        ).get()
        let script = try #require(draft.script)
        #expect(script.contains("--role 'AXRow' --title \"$ELFHUB_INPUT_FILE\""))
        #expect(!script.contains("Untitled 2"))
        #expect(script.contains("--title 'New'"))
        for actLine in script.components(separatedBy: "\n") where actLine.hasPrefix("\"$ELFHUB_ACT\" ") {
            let actArguments = try Self.shellWords(String(actLine.dropFirst("\"$ELFHUB_ACT\" ".count)))
            #expect(throws: Never.self) { try KitActArguments.request(from: actArguments, token: "t") }
        }
    }

    // MARK: Learning

    private static func finishedRecording(number: Int, task: String, stepCount: Int) -> ScreenWorkForTurn.FinishedSubtaskRecording {
        ScreenWorkForTurn.FinishedSubtaskRecording(
            subtaskNumber: number,
            subtask: ScreenAgentSubtask(task: task, doneWhen: "\(task) is done"),
            recordedKitSteps: (0..<stepCount).map { stepIndex in .click(Self.pageTarget(domIdentifier: "\(task)-\(stepIndex)", host: "drive.google.com")) },
            stepRecordLines: (0..<stepCount).map { "\(task) step \($0 + 1)" }
        )
    }

    @Test func learningIsOnUnlessTheUserTurnedItOff() throws {
        let suiteName = "kit-learning-\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        #expect(KitLearningSettings.learnsCommandsAutomatically(userDefaults: userDefaults))
        userDefaults.set(false, forKey: KitLearningSettings.learnsCommandsAutomaticallyKey)
        #expect(!KitLearningSettings.learnsCommandsAutomatically(userDefaults: userDefaults))
    }

    @Test func aFinishedJobThatWasntSavedRemindsTheElfOnlyWhileLearningIsOn() throws {
        let uploadRecording = Self.finishedRecording(number: 2, task: "upload", stepCount: 5)
        let reminder = try #require(HandToScreenAgentTool.learningReminder(learnsCommandsAutomatically: true, finishedRecording: uploadRecording))
        #expect(reminder.contains("save_screen_steps (subtasks [2]"))
        #expect(reminder.contains("without being asked"))
        #expect(HandToScreenAgentTool.learningReminder(learnsCommandsAutomatically: false, finishedRecording: uploadRecording) == nil)
        #expect(HandToScreenAgentTool.learningReminder(learnsCommandsAutomatically: true, finishedRecording: nil) == nil)
        let oneClick = Self.finishedRecording(number: 1, task: "close", stepCount: 1)
        #expect(HandToScreenAgentTool.learningReminder(learnsCommandsAutomatically: true, finishedRecording: oneClick) == nil)
    }

    @Test func noLearningReminderForARecordingWithAStepAKitCannotRepeat() {
        // Saving it is certain to be refused (`KitCommandWriter.screenCommand`), so the Elf is never asked to try.
        let recordingWithAMenuCommand = ScreenWorkForTurn.FinishedSubtaskRecording(
            subtaskNumber: 1,
            subtask: ScreenAgentSubtask(task: "make a folder", doneWhen: "the folder shows"),
            recordedKitSteps: [.openApplication(bundleIdentifier: "com.apple.finder"), .unrepeatable("a menu command")],
            stepRecordLines: ["open Finder", "choose File › New Folder"]
        )
        #expect(HandToScreenAgentTool.learningReminder(learnsCommandsAutomatically: true, finishedRecording: recordingWithAMenuCommand) == nil)
    }

    @Test func savingAfterTheFactJoinsTheNamedSubtasksInOrder() throws {
        let finishedRecordings = [
            Self.finishedRecording(number: 1, task: "upload", stepCount: 3),
            Self.finishedRecording(number: 3, task: "share", stepCount: 2),
        ]
        let latestOnly = try SaveScreenStepsTool.chosenRecordings(requestedNumbers: [], finishedRecordings: finishedRecordings).get()
        #expect(latestOnly.map(\.subtaskNumber) == [3])
        let bothInOrder = try SaveScreenStepsTool.chosenRecordings(requestedNumbers: [1, 3], finishedRecordings: finishedRecordings).get()
        let combinedRecording = try #require(SaveScreenStepsTool.combined(bothInOrder))
        #expect(combinedRecording.recordedKitSteps.count == 5)
        #expect(combinedRecording.stepRecordLines.first == "upload step 1")
        #expect(combinedRecording.stepRecordLines.last == "share step 2")
        #expect(combinedRecording.subtask.doneWhen == "share is done")

        guard case let .failure(unfinishedProblem) = SaveScreenStepsTool.chosenRecordings(requestedNumbers: [1, 2], finishedRecordings: finishedRecordings) else {
            Issue.record("an unfinished sub-task should refuse")
            return
        }
        #expect(unfinishedProblem.reason == "sub-task 2 didn't finish in this turn (finished: 1, 3).")
        guard case .failure = SaveScreenStepsTool.chosenRecordings(requestedNumbers: [], finishedRecordings: []) else {
            Issue.record("nothing finished should refuse")
            return
        }
    }

    // MARK: Choosing the steps that did the job

    /// Only steps whose sole effect is switching apps are left out: ⌘Tab, Mission Control, an app's Dock icon, Stage
    /// Manager's strips. A window switch inside the app (⌘`), F3 and other keys stay steps, and choosing an item in an
    /// app's Dock menu (Quit, Options…) can't be repeated, for a stated reason.
    @Test func switchingAppsAndWindowManagementAreNeverRecorded() {
        let finder = "com.apple.finder"
        for combo in ["cmd+tab", "cmd+shift+tab", "command+Tab", "ctrl+up"] {
            #expect(KitRecordedStep.steps(for: .key(comboString: combo), repeatCount: 2, receipt: Self.receipt(target: nil, application: finder)).isEmpty, "\(combo)")
        }
        for combo in ["cmd+`", "cmd+shift+`", "f3", "cmd+shift+n"] {
            #expect(KitRecordedStep.steps(for: .key(comboString: combo), repeatCount: 1, receipt: Self.receipt(target: nil, application: finder))
                    == [.keys(combo: combo, applicationBundleIdentifier: finder)], "\(combo)")
        }

        let click = CompanionScreenAction.click(screenshotPixel: .zero, label: nil, screenNumber: nil)
        let hover = CompanionScreenAction.moveMouse(screenshotPixel: .zero, screenNumber: nil)
        let rightClick = CompanionScreenAction.rightClick(screenshotPixel: .zero, label: nil, screenNumber: nil)
        // An app's Dock icon brings it forward (a kit's open-app does that), Stage Manager's strips and Mission Control
        // switch windows.
        let finderInTheDock = KitRecordedTarget(applicationBundleIdentifier: "com.apple.dock", role: "AXDockItem", subrole: "AXApplicationDockItem", name: "Finder", pointInWindow: CGPoint(x: 10, y: 10))
        let stageManagerStrip = KitRecordedTarget(applicationBundleIdentifier: "com.apple.WindowManager", role: "AXButton", name: "Notes", pointInWindow: CGPoint(x: 10, y: 10))
        let missionControlWindow = KitRecordedTarget(applicationBundleIdentifier: "com.apple.exposelauncher", role: "AXButton", name: "Notes", pointInWindow: CGPoint(x: 10, y: 10))
        for target in [finderInTheDock, stageManagerStrip, missionControlWindow] {
            for action in [click, hover, rightClick] {
                #expect(KitRecordedStep.steps(for: action, repeatCount: 1, receipt: Self.receipt(target: target, application: target.applicationBundleIdentifier ?? "")).isEmpty, "\(target)")
            }
        }
        #expect(KitRecordedStep.steps(for: .openApplication(name: "Mission Control"), repeatCount: 1, receipt: Self.receipt(target: nil, application: "com.apple.exposelauncher")).isEmpty)
        // A Dock menu's item, or something in the Dock that isn't an app (the Trash, a folder), does more than switch.
        let quitInADockMenu = KitRecordedTarget(applicationBundleIdentifier: "com.apple.dock", role: "AXMenuItem", name: "Quit", pointInWindow: CGPoint(x: 10, y: 10))
        #expect(KitRecordedStep.steps(for: click, repeatCount: 1, receipt: Self.receipt(target: quitInADockMenu, application: "com.apple.dock"))
                == [.unrepeatable(KitRecordedStep.dockMenuItemDescription)])
        let trashInTheDock = KitRecordedTarget(applicationBundleIdentifier: "com.apple.dock", role: "AXDockItem", subrole: "AXTrashDockItem", name: "Trash", pointInWindow: CGPoint(x: 10, y: 10))
        #expect(KitRecordedStep.steps(for: click, repeatCount: 1, receipt: Self.receipt(target: trashInTheDock, application: "com.apple.dock"))
                == [.unrepeatable(KitRecordedStep.dockItemThatIsntAnAppDescription)])
    }

    @Test func aSaveCanNameTheStepsThatDidTheJob() throws {
        let finder = "com.apple.finder"
        let desktop = KitRecordedTarget(applicationBundleIdentifier: finder, role: "AXStaticText", pointInWindow: CGPoint(x: 60, y: 200))
        let iconView = KitRecordedTarget(applicationBundleIdentifier: finder, role: "AXRadioButton", name: "icon view", pointInWindow: CGPoint(x: 300, y: 20))
        let stepsByPerformedStep: [[KitRecordedStep]] = [
            [.click(desktop)],                                                          // 1
            [.keys(combo: "cmd+shift+n", applicationBundleIdentifier: finder)],          // 2
            [.type(text: "Recipes 2026", applicationBundleIdentifier: finder, fieldName: nil)], // 3
            [.keys(combo: "return", applicationBundleIdentifier: finder)],               // 4
            [.click(iconView)],                                                          // 5
            [.unrepeatable("a page field filled by its number")],                       // 6
        ]
        let recording = ScreenWorkForTurn.FinishedSubtaskRecording(
            subtaskNumber: 1,
            subtask: ScreenAgentSubtask(task: "make a folder", doneWhen: "it's there"),
            recordedKitSteps: stepsByPerformedStep.flatMap { $0 },
            stepRecordLines: (1...6).map { "step \($0)" },
            recordedKitStepsByPerformedStep: stepsByPerformedStep
        )
        let chosen = try recording.choosingSteps([1, 2, 3, 4]).get()
        #expect(chosen.recordedKitSteps == stepsByPerformedStep.prefix(4).flatMap { $0 })
        #expect(chosen.stepRecordLines == ["step 1", "step 2", "step 3", "step 4"])
        let draft = try KitCommandWriter.screenCommand(
            from: chosen.recordedKitSteps,
            saveRequest: KitSaveRequest(kitName: nil, commandName: "create desktop folder", description: "", inputs: [
                KitSaveInput(name: "name", description: "the folder's name", valueThisTime: "Recipes 2026"),
            ]),
            doneWhen: "", recordedOn: Date()
        ).get()
        #expect(!(try #require(draft.script)).contains("icon view"))

        // Numbers past the steps, or none at all, are refused with a reason; repeats count once, the order is the run's.
        for refusedNumbers in [[0], [7], [2, 9]] {
            guard case let .failure(problem) = recording.choosingSteps(refusedNumbers) else {
                Issue.record("\(refusedNumbers) should be refused")
                continue
            }
            #expect(problem.reason.contains("1 to 6"), "\(refusedNumbers)")
        }
        #expect(try recording.choosingSteps([3, 1, 3]).get().stepRecordLines == ["step 1", "step 3"])

        // The steps continue through several sub-tasks joined into one.
        let second = ScreenWorkForTurn.FinishedSubtaskRecording(
            subtaskNumber: 2,
            subtask: ScreenAgentSubtask(task: "open it", doneWhen: "open"),
            recordedKitSteps: [.keys(combo: "cmd+o", applicationBundleIdentifier: finder)],
            stepRecordLines: ["open"],
            recordedKitStepsByPerformedStep: [[.keys(combo: "cmd+o", applicationBundleIdentifier: finder)]]
        )
        let joined = try #require(SaveScreenStepsTool.combined([recording, second]))
        #expect(try joined.choosingSteps([2, 7]).get().stepRecordLines == ["step 2", "open"])

        // Only save_screen_steps takes `steps`: hand_to_screen_agent's save_as is written before the report exists.
        let saveAsProperties = try #require(KitSaveRequest.saveAsSchema["properties"] as? [String: Any])
        #expect(saveAsProperties["steps"] == nil)
        #expect(KitSaveRequest(saveAsObject: ["command": "create desktop folder", "steps": [1, 2]])?.stepNumbers == [])
        let saveScreenStepsSchema = SaveScreenStepsTool.toolDefinition.inputSchema as [String: Any]
        let saveScreenStepsProperties = try #require(saveScreenStepsSchema["properties"] as? [String: Any])
        #expect(saveScreenStepsProperties["steps"] != nil)
    }

    /// `steps` is a list of step numbers or left out (every step); anything else is the Elf's mistake to fix, never
    /// read as "every step".
    @Test func stepsMustBeAListOfPositiveWholeNumbers() throws {
        #expect(try SaveScreenStepsTool.stepNumbers(from: nil).get() == [])
        #expect(try SaveScreenStepsTool.stepNumbers(from: [1, 2, 4]).get() == [1, 2, 4])
        let refusedValues: [Any] = [[], [0], [-2], [1.5], ["2"], [true], "1,2", 3, [1, "two"]]
        for refusedValue in refusedValues {
            guard case let .failure(problem) = SaveScreenStepsTool.stepNumbers(from: refusedValue) else {
                Issue.record("\(refusedValue) should be refused")
                continue
            }
            #expect(problem.reason.hasPrefix("steps must be"), "\(refusedValue)")
        }
    }

    // MARK: The owner's four failed saves (0.3.0 manual test), saved now

    @Test func turningOnDarkModeSavesWithoutTheDockAndAppSwitching() throws {
        let finder = "com.apple.finder"
        let appearance = KitRecordedTarget(applicationBundleIdentifier: Self.systemSettings, role: "AXButton", name: "Appearance", pointInWindow: CGPoint(x: 80, y: 300))
        let dark = KitRecordedTarget(applicationBundleIdentifier: Self.systemSettings, role: "AXRadioButton", name: "Dark", pointInWindow: CGPoint(x: 400, y: 180))
        let finderInTheDock = KitRecordedTarget(applicationBundleIdentifier: "com.apple.dock", role: "AXDockItem", subrole: "AXApplicationDockItem", name: "Finder", pointInWindow: CGPoint(x: 20, y: 20))
        let performed: [(CompanionScreenAction, KitRecordedTarget?, String)] = [
            (.openApplication(name: "System Settings"), nil, Self.systemSettings),
            (.pressElement(identifier: "c3", title: "Appearance"), appearance, Self.systemSettings),
            (.click(screenshotPixel: .zero, label: nil, screenNumber: nil), dark, Self.systemSettings),
            (.pressElement(identifier: "c9", title: "Dark"), dark, Self.systemSettings),
            (.click(screenshotPixel: .zero, label: nil, screenNumber: nil), finderInTheDock, "com.apple.dock"),
            (.key(comboString: "cmd+tab"), nil, finder),
            (.key(comboString: "cmd+tab"), nil, finder),
            (.openApplication(name: "System Settings"), nil, Self.systemSettings),
        ]
        let recordedSteps = performed.flatMap { action, target, application in
            KitRecordedStep.steps(for: action, repeatCount: 1, receipt: Self.receipt(target: target, application: application))
        }
        let draft = try KitCommandWriter.screenCommand(
            from: recordedSteps,
            saveRequest: KitSaveRequest(kitName: nil, commandName: "switch appearance dark mode", description: "", inputs: []),
            doneWhen: "", recordedOn: Date()
        ).get()
        let script = try #require(draft.script)
        #expect(script.contains("--role 'AXButton' --title 'Appearance'"))
        #expect(script.contains("--role 'AXRadioButton' --title 'Dark'"))
        #expect(!script.contains("com.apple.dock") && !script.contains("cmd+tab") && !script.contains("com.apple.finder"))
        #expect(draft.applicationBundleIdentifiers == [Self.systemSettings])
    }

    @Test func aNewNoteWithAListSavesWithThePasteAsTyping() throws {
        let textArea = KitRecordedTarget(applicationBundleIdentifier: Self.notes, role: "AXTextArea", name: "Note", pointInWindow: CGPoint(x: 300, y: 300))
        let performed: [(CompanionScreenAction, KitRecordedTarget?)] = [
            (.openApplication(name: "Notes"), nil),
            (.key(comboString: "cmd+n"), nil),
            (.click(screenshotPixel: .zero, label: nil, screenNumber: nil), textArea),
            (.type(text: "Shopping list"), textArea),
            (.writeClipboard(text: "milk, eggs, bread"), nil),
            (.key(comboString: "cmd+a"), nil),
            (.key(comboString: "cmd+v"), nil),
            (.chooseMenuItem(path: ["Edit", "Select All"]), nil),
            (.key(comboString: "cmd+v"), nil),
        ]
        let recordedSteps = performed.flatMap { action, target in
            KitRecordedStep.steps(for: action, repeatCount: 1, receipt: Self.receipt(target: target, application: Self.notes))
        }
        let draft = try KitCommandWriter.screenCommand(
            from: recordedSteps,
            saveRequest: KitSaveRequest(kitName: nil, commandName: "new note with list", description: "", inputs: [
                KitSaveInput(name: "list", description: "the list", valueThisTime: "milk, eggs, bread"),
            ]),
            doneWhen: "", recordedOn: Date()
        ).get()
        let script = try #require(draft.script)
        #expect(script.contains("\"$ELFHUB_ACT\" menu --app 'com.apple.Notes' 'Edit' 'Select All'"))
        #expect(script.components(separatedBy: "\"$ELFHUB_INPUT_LIST\"").count == 3)
        #expect(!script.contains("milk") && !script.contains("cmd+v"))
    }

    /// Copied in Safari and pasted into Slack: what the copy put on the clipboard isn't known, so the paste can't be
    /// repeated, and never types text an earlier write put there, nor pastes whatever the clipboard holds at run time.
    @Test func aPasteAfterACopyOrOfTheUsersOwnClipboardIsNeverRepeated() {
        let safari = "com.apple.Safari"
        let slack = "com.tinyspeck.slackmacgap"
        let articleText = KitRecordedTarget(applicationBundleIdentifier: safari, role: "AXStaticText", name: "Quarterly results", webPageHost: "news.example.com")
        let messageField = KitRecordedTarget(applicationBundleIdentifier: slack, role: "AXTextArea", name: "Message #team", pointInWindow: CGPoint(x: 300, y: 600))
        func recordedSteps(_ performed: [(CompanionScreenAction, KitRecordedTarget?, String)]) -> [KitRecordedStep] {
            performed.flatMap { action, target, application in
                KitRecordedStep.steps(for: action, repeatCount: 1, receipt: Self.receipt(target: target, application: application))
            }
        }
        let copyKeys: (CompanionScreenAction, KitRecordedTarget?, String) = (.key(comboString: "cmd+c"), nil, safari)
        let copyMenu: (CompanionScreenAction, KitRecordedTarget?, String) = (.chooseMenuItem(path: ["Edit", "Copy"]), nil, safari)
        for copyStep in [copyKeys, copyMenu] {
            let steps = recordedSteps([
                (.writeClipboard(text: "stale draft"), nil, slack),
                (.key(comboString: "cmd+v"), nil, slack),
                (.click(screenshotPixel: .zero, label: nil, screenNumber: nil), articleText, safari),
                copyStep,
                (.click(screenshotPixel: .zero, label: nil, screenNumber: nil), messageField, slack),
                (.key(comboString: "cmd+v"), nil, slack),
            ])
            let folded = KitCommandWriter.withClipboardPastesAsTyping(steps)
            // The first paste types what was written; the one after the copy doesn't type it again.
            let typedStaleDraftCount = folded.filter { step in
                if case let .type(text, _, _) = step { return text == "stale draft" }
                return false
            }.count
            #expect(typedStaleDraftCount == 1)
            #expect(folded.last == .unrepeatable(KitCommandWriter.pasteOfUnknownClipboardDescription))
            guard case let .failure(problem) = KitCommandWriter.screenCommand(
                from: steps, saveRequest: KitSaveRequest(kitName: nil, commandName: "share headline", description: "", inputs: []),
                doneWhen: "", recordedOn: Date()
            ), case let .unrepeatableStep(_, description) = problem else {
                Issue.record("a paste after a copy was saved")
                continue
            }
            #expect(description == KitCommandWriter.pasteOfUnknownClipboardDescription)
        }
        // Pasting what was on the clipboard before the run: never a raw ⌘V of the user's clipboard.
        let ownClipboardPaste = recordedSteps([
            (.click(screenshotPixel: .zero, label: nil, screenNumber: nil), messageField, slack),
            (.key(comboString: "cmd+v"), nil, slack),
        ])
        #expect(KitCommandWriter.withClipboardPastesAsTyping(ownClipboardPaste).last == .unrepeatable(KitCommandWriter.pasteOfUnknownClipboardDescription))
    }

    /// Saving only some steps never keeps a paste without the step that put its text on the clipboard.
    @Test func choosingStepsKeepsAPasteOnlyWithWhatItPasted() throws {
        let notesField = KitRecordedTarget(applicationBundleIdentifier: Self.notes, role: "AXTextArea", name: "Note", pointInWindow: CGPoint(x: 300, y: 300))
        let stepsByPerformedStep: [[KitRecordedStep]] = [
            [.click(notesField)],
            [.clipboardText(text: "milk, eggs", applicationBundleIdentifier: Self.notes)],
            [.keys(combo: "cmd+v", applicationBundleIdentifier: Self.notes)],
        ]
        let recording = ScreenWorkForTurn.FinishedSubtaskRecording(
            subtaskNumber: 1,
            subtask: ScreenAgentSubtask(task: "paste the list", doneWhen: "pasted"),
            recordedKitSteps: stepsByPerformedStep.flatMap { $0 },
            stepRecordLines: ["click", "clipboard", "paste"],
            recordedKitStepsByPerformedStep: stepsByPerformedStep
        )
        guard case let .failure(problem) = recording.choosingSteps([1, 3]) else {
            Issue.record("a paste was kept without its clipboard write")
            return
        }
        #expect(problem.reason == "step 3 pastes what step 2 put on the clipboard: keep step 2 too, or leave both out.")
        #expect(try recording.choosingSteps([1, 2, 3]).get().recordedKitSteps.count == 3)
        #expect(try recording.choosingSteps([1]).get().recordedKitSteps.count == 1)
    }

    @Test func aWebSearchSavesWithItsQueryAsAnInput() throws {
        let firstResult = KitRecordedTarget(applicationBundleIdentifier: "com.apple.Safari", role: "AXHeading", name: "UTM | Virtual machines on Apple devices", webPageHost: "www.google.com")
        let searchAddress = try #require(URL(string: "https://www.google.com/search?q=UTM+virtual+machine"))
        let recordedSteps = KitRecordedStep.steps(for: .openWebsite(url: searchAddress), repeatCount: 1, receipt: Self.receipt(target: nil, application: "com.apple.Safari"))
            + KitRecordedStep.steps(for: .click(screenshotPixel: .zero, label: nil, screenNumber: nil), repeatCount: 1, receipt: Self.receipt(target: firstResult, application: "com.apple.Safari"))
        let draft = try KitCommandWriter.screenCommand(
            from: recordedSteps,
            saveRequest: KitSaveRequest(kitName: nil, commandName: "search the web", description: "", inputs: [
                KitSaveInput(name: "query", description: "what to search for", valueThisTime: "UTM virtual machine"),
            ]),
            doneWhen: "", recordedOn: Date()
        ).get()
        let script = try #require(draft.script)
        #expect(script.contains("https://www.google.com/search?q=${ELFHUB_URLENCODED_INPUT_QUERY-$ELFHUB_INPUT_QUERY}"))
        #expect(!script.contains("UTM+virtual"))
    }

    @Test func thePromptSaysToLearnWithoutBeingAskedOnlyWhileLearningIsOn() throws {
        var context = ElfPromptContext.starter
        context.offersKitSavingTools = true
        context.learnsKitCommandsAutomatically = true
        #expect(try #require(context.kitsSection).contains("without being asked"))
        #expect(try #require(context.kitsSection).contains("save_screen_steps"))
        context.learnsKitCommandsAutomatically = false
        #expect(try #require(context.kitsSection).contains("only when the user asks"))
    }

    @Test func aRecordingThatCantBeRepeatedIsntWritten() {
        let unrepeatable = KitCommandWriter.screenCommand(
            from: [.click(Self.pageTarget(domIdentifier: "a")), .unrepeatable("a drag with keys held")],
            saveRequest: Self.sendMessageRequest(), doneWhen: "", recordedOn: Date()
        )
        #expect(unrepeatable == .failure(.unrepeatableStep(stepNumber: 2, description: "a drag with keys held")))
        let empty = KitCommandWriter.screenCommand(from: [], saveRequest: Self.sendMessageRequest(), doneWhen: "", recordedOn: Date())
        #expect(empty == .failure(.nothingToSave))
    }

    @Test func aRecordedAddressKeepsItsHostAndPathAndOnlyQueryItemsThatAreInputs() throws {
        let inputs = [
            KitSaveInput(name: "recipient", description: "", valueThisTime: "ada-lovelace"),
            KitSaveInput(name: "query", description: "", valueThisTime: "swift jobs"),
            KitSaveInput(name: "letter", description: "", valueThisTime: "a"),
        ]
        let threadAddress = try #require(URL(string: "https://www.linkedin.com/messaging/thread/ada-lovelace/?ref=abc&token=s3cret#top"))
        #expect(KitCommandWriter.addressTemplate(for: threadAddress, inputs: inputs) == "https://www.linkedin.com/messaging/thread/{recipient}/")
        #expect(KitCommandWriter.addressExpression(for: threadAddress, inputs: inputs) == #""https://www.linkedin.com/messaging/thread/${ELFHUB_URLENCODED_INPUT_RECIPIENT-$ELFHUB_INPUT_RECIPIENT}/""#)
        let searchAddress = try #require(URL(string: "https://www.example.com/search?q=swift%20jobs&session=XYZ"))
        #expect(KitCommandWriter.addressTemplate(for: searchAddress, inputs: inputs) == "https://www.example.com/search?q={query}")
        #expect(KitCommandWriter.addressExpression(for: searchAddress, inputs: inputs) == #""https://www.example.com/search?q=${ELFHUB_URLENCODED_INPUT_QUERY-$ELFHUB_INPUT_QUERY}""#)
        // A value is matched only as a whole path segment or a whole query value, never inside the host or another word.
        let lookalikeAddress = try #require(URL(string: "https://a.example.com/data/banana?tag=aa"))
        #expect(KitCommandWriter.addressTemplate(for: lookalikeAddress, inputs: inputs) == "https://a.example.com/data/banana")
    }

    @Test func aHostCannotInjectAPlaceholderAndAnIPv6HostKeepsOneSetOfBrackets() throws {
        let inputs = [KitSaveInput(name: "recipient", description: "", valueThisTime: "ada")]
        let encodedBraceHost = try #require(URL(string: "https://%7Brecipient%7D.example.com/"))
        #expect(!KitCommandWriter.addressTemplate(for: encodedBraceHost, inputs: inputs).contains("{recipient}"))
        #expect(!KitCommandWriter.addressExpression(for: encodedBraceHost, inputs: inputs).contains("ELFHUB_INPUT_"))
        let ipv6Address = try #require(URL(string: "https://[::1]:80/a"))
        #expect(KitCommandWriter.addressTemplate(for: ipv6Address, inputs: inputs) == "https://[::1]:80/a")
    }

    @Test func aPlusForASpaceInAQueryStillMatchesItsInput() throws {
        // Google, Bing and DuckDuckGo write a search's spaces as +.
        let searchInputs = [KitSaveInput(name: "query", description: "", valueThisTime: "UTM virtual machine")]
        let plusAddress = try #require(URL(string: "https://www.google.com/search?q=UTM+virtual+machine&sca_esv=abc"))
        #expect(KitCommandWriter.addressTemplate(for: plusAddress, inputs: searchInputs) == "https://www.google.com/search?q={query}")
        let percentTwentyAddress = try #require(URL(string: "https://www.google.com/search?q=UTM%20virtual%20machine"))
        #expect(KitCommandWriter.addressTemplate(for: percentTwentyAddress, inputs: searchInputs) == "https://www.google.com/search?q={query}")
        // An encoded + is a real plus; a value that is itself written with a + still matches as written.
        let languageInputs = [KitSaveInput(name: "language", description: "", valueThisTime: "C++")]
        let encodedPlusAddress = try #require(URL(string: "https://example.com/find?lang=C%2B%2B"))
        #expect(KitCommandWriter.addressTemplate(for: encodedPlusAddress, inputs: languageInputs) == "https://example.com/find?lang={language}")
        let rawPlusAddress = try #require(URL(string: "https://example.com/find?lang=C++"))
        #expect(KitCommandWriter.addressTemplate(for: rawPlusAddress, inputs: languageInputs) == "https://example.com/find?lang={language}")
        // In a path a + is only a plus, never a space.
        let plusInPathAddress = try #require(URL(string: "https://example.com/UTM+virtual+machine/"))
        #expect(KitCommandWriter.addressTemplate(for: plusInPathAddress, inputs: searchInputs) == "https://example.com/UTM+virtual+machine/")
    }

    @Test func anInputsValueIsPercentEncodedWhereItGoesInTheAddress() throws {
        let inputs = [
            KitSaveInput(name: "query", description: "", valueThisTime: "swift jobs"),
            KitSaveInput(name: "recipient", description: "", valueThisTime: "ada-lovelace"),
        ]
        let searchAddress = try #require(URL(string: "https://www.example.com/search?q=swift+jobs"))
        let threadAddress = try #require(URL(string: "https://www.example.com/thread/ada-lovelace/"))
        // Another run's values can't add a query item, a fragment or a path segment.
        for nextRunsValue in ["UTM virtual machine", "a&b=c #top+more", "50% off/ü?x", "plain-word_1.0~"] {
            let searchOutput = try Self.shellOutput(
                of: KitCommandWriter.addressExpression(for: searchAddress, inputs: inputs),
                inputValues: ["query": nextRunsValue]
            )
            let openedSearch = try #require(URLComponents(string: searchOutput), "\(searchOutput)")
            #expect(openedSearch.host == "www.example.com")
            #expect(openedSearch.path == "/search")
            #expect(openedSearch.queryItems == [URLQueryItem(name: "q", value: nextRunsValue)])
            #expect(openedSearch.fragment == nil)

            let threadOutput = try Self.shellOutput(
                of: KitCommandWriter.addressExpression(for: threadAddress, inputs: inputs),
                inputValues: ["recipient": nextRunsValue]
            )
            let openedThread = try #require(URLComponents(string: threadOutput), "\(threadOutput)")
            #expect(openedThread.percentEncodedPath.components(separatedBy: "/").count == 4, "\(threadOutput)")
            #expect(openedThread.path == "/thread/\(nextRunsValue)/")
            #expect(openedThread.query == nil)
            #expect(openedThread.fragment == nil)
        }
        // Letters, digits and -._~ stay as they are; a space is %20.
        let plainOutput = try Self.shellOutput(
            of: KitCommandWriter.addressExpression(for: searchAddress, inputs: inputs),
            inputValues: ["query": "UTM virtual machine"]
        )
        #expect(plainOutput == "https://www.example.com/search?q=UTM%20virtual%20machine")
    }

    @Test func aSavedAddressStillGetsItsInputOnAnElfhubThatDoesntEncodeIt() throws {
        // elfhub 0.2.0 sets no ELFHUB_URLENCODED_INPUT_<NAME>: a kit saved now and run there takes the plain value.
        let inputs = [KitSaveInput(name: "query", description: "", valueThisTime: "swift-jobs")]
        let searchAddress = try #require(URL(string: "https://www.example.com/search?q=swift-jobs"))
        let addressExpression = KitCommandWriter.addressExpression(for: searchAddress, inputs: inputs)
        #expect(try Self.shellOutput(of: addressExpression, inputValues: ["query": "rust-jobs"], asElfhubBeforeEncodedInputs: true)
            == "https://www.example.com/search?q=rust-jobs")
        // Where it is set, the encoded value is used, even an empty one.
        #expect(try Self.shellOutput(of: addressExpression, inputValues: ["query": "rust jobs"])
            == "https://www.example.com/search?q=rust%20jobs")
        #expect(try Self.shellOutput(of: addressExpression, inputValues: ["query": ""]) == "https://www.example.com/search?q=")

        // The whole saved script still passes the automatic checks.
        let draft = try KitCommandWriter.screenCommand(
            from: [.openWebsite(url: searchAddress, browserBundleIdentifier: Self.chrome)],
            saveRequest: KitSaveRequest(kitName: "Search", commandName: "search", description: "Searches", inputs: inputs),
            doneWhen: "", recordedOn: Date(timeIntervalSince1970: 0)
        ).get()
        let script = try #require(draft.script)
        #expect(script.contains("${ELFHUB_URLENCODED_INPUT_QUERY-$ELFHUB_INPUT_QUERY}"))
        let findings = KitStaticChecks.findings(inFiles: [
            KitContents.TextFile(path: "commands/search/COMMAND.md", text: draft.command.markdown),
            KitContents.TextFile(path: "commands/search/run.sh", text: script),
        ])
        #expect(!findings.contains { $0.blocksUse }, "\(findings)")
    }

    @Test func anInternationalisedHostIsKeptAndAHostThatWouldChangeTheAddressIsRefused() throws {
        let inputs = [KitSaveInput(name: "recipient", description: "", valueThisTime: "ada")]
        let germanAddress = try #require(URL(string: "https://münchen.de/a"))
        #expect(KitCommandWriter.addressTemplate(for: germanAddress, inputs: inputs).hasPrefix("https://münchen.de/a"))
        let japaneseAddress = try #require(URL(string: "https://例え.jp/"))
        #expect(!KitCommandWriter.addressTemplate(for: japaneseAddress, inputs: inputs).isEmpty)
        let slashInHostAddress = try #require(URL(string: "https://a%2Fb.example.com/"))
        #expect(KitCommandWriter.addressTemplate(for: slashInHostAddress, inputs: inputs) == "")
    }

    @Test func aRecordedAddressDropsUserinfoAndEmptyOrRepeatedQueryItemsKeepsThePortAndNeedsAHost() throws {
        let inputs = [KitSaveInput(name: "query", description: "", valueThisTime: "swift")]
        let busyAddress = try #require(URL(string: "https://user:password@example.com:8443/find?q=other&q=swift&empty=&flag"))
        #expect(KitCommandWriter.addressTemplate(for: busyAddress, inputs: inputs) == "https://example.com:8443/find?q={query}")
        let addressWithoutHost = try #require(URL(string: "mailto:ada@example.com"))
        #expect(KitCommandWriter.addressTemplate(for: addressWithoutHost, inputs: inputs) == "")
    }

    @Test func aRecordedAddressExpressionIsPlainTextToTheShell() throws {
        let trickyValue = "a$b`c\"d\\e\nf"
        let inputs = [KitSaveInput(name: "recipient", description: "", valueThisTime: trickyValue)]
        var inputAddressComponents = try #require(URLComponents(string: "https://example.com/"))
        inputAddressComponents.percentEncodedPath = "/" + (trickyValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") + "/"
        let inputAddress = try #require(inputAddressComponents.url)
        let inputOutput = try Self.shellOutput(
            of: KitCommandWriter.addressExpression(for: inputAddress, inputs: inputs),
            inputValues: ["recipient": trickyValue]
        )
        // The value reaches the address as itself, percent-encoded, and nothing in it ran.
        #expect(inputOutput == "https://example.com/" + (trickyValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") + "/")

        let literalAddress = try #require(URL(string: "https://example.com/$(touch%20x)/%60touch%20y%60"))
        let literalOutput = try Self.shellOutput(
            of: KitCommandWriter.addressExpression(for: literalAddress, inputs: inputs),
            inputValues: [:]
        )
        #expect(literalOutput == "https://example.com/$(touch%20x)/%60touch%20y%60")
    }

    /// Runs `printf '%s' <expression>` in /bin/sh in an empty throwaway folder, with the environment a run of a
    /// command taking these inputs gets (KitCommandRunner.environment), and fails if the shell left a file behind
    /// (something ran).
    /// `asElfhubBeforeEncodedInputs`: run as elfhub 0.2.0 does, which sets no ELFHUB_URLENCODED_INPUT_<NAME>.
    private static func shellOutput(
        of shellWordExpression: String, inputValues: [String: String], asElfhubBeforeEncodedInputs: Bool = false
    ) throws -> String {
        let workingFolder = FileManager.default.temporaryDirectory.appendingPathComponent("address-shell-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workingFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workingFolder) }
        let commandTakingTheInputs = KitCommand(
            slug: "open-address", name: "open address", description: "", kind: .screen,
            inputs: inputValues.keys.sorted().map { KitCommandInput(name: $0, description: "") },
            outputs: "", doneWhen: "", timeoutInSeconds: 60, body: ""
        )
        let shellProcess = Process()
        shellProcess.executableURL = URL(fileURLWithPath: "/bin/sh")
        shellProcess.arguments = ["-c", "printf '%s' " + shellWordExpression]
        var environment = KitCommandRunner.environment(
            for: commandTakingTheInputs, inputs: inputValues, sessionTicket: nil, elfhubExtensionFolderPath: nil,
            commandFolderPath: workingFolder.path
        )
        if asElfhubBeforeEncodedInputs {
            environment = environment.filter { !$0.key.hasPrefix("ELFHUB_URLENCODED_INPUT_") }
        }
        shellProcess.environment = environment
        shellProcess.currentDirectoryURL = workingFolder
        let outputPipe = Pipe()
        shellProcess.standardOutput = outputPipe
        shellProcess.standardError = FileHandle.nullDevice
        try shellProcess.run()
        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        shellProcess.waitUntilExit()
        #expect(try FileManager.default.contentsOfDirectory(atPath: workingFolder.path).isEmpty)
        return String(decoding: outputData, as: UTF8.self)
    }

    @Test func anAddressWithoutAnInputLosesItsQueryAndFragment() throws {
        let searchAddress = try #require(URL(string: "https://example.com/search?q=my+private+search#top"))
        #expect(KitCommandWriter.addressExpression(for: searchAddress, inputs: []) == #""https://example.com/search""#)
        let quotedAddress = try #require(URL(string: "https://example.com/$HOME"))
        #expect(KitCommandWriter.addressExpression(for: quotedAddress, inputs: []) == #""https://example.com/\$HOME""#)
        #expect(KitShell.singleQuoted("it's") == #"'it'\''s'"#)
    }

    @Test func saveAsIsReadWithItsInputsValues() throws {
        let saveRequest = try #require(KitSaveRequest(saveAsObject: [
            "command": " send message ",
            "kit": "LinkedIn",
            "description": "sends a message",
            "inputs": [["name": "Recipient Name", "value": "ada"], ["name": "", "value": "x"], ["name": "count", "value": 3]],
        ]))
        #expect(saveRequest.commandName == "send message")
        #expect(saveRequest.kitName == "LinkedIn")
        #expect(saveRequest.inputs == [
            KitSaveInput(name: "recipient-name", description: "", valueThisTime: "ada"),
            KitSaveInput(name: "count", description: "", valueThisTime: "3"),
        ])
        #expect(KitSaveRequest(saveAsObject: ["description": "no name"]) == nil)
    }

    // MARK: Which kit

    private static func makeLibrary() -> (library: KitLibrary, rootURL: URL, cleanUp: () -> Void) {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-recording-\(UUID().uuidString)", isDirectory: true)
        return (KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true)), rootURL, { try? FileManager.default.removeItem(at: rootURL) })
    }

    private static func elfKit(_ slug: String, apps: [String] = [], sites: [String] = [], source: KitSource = .madeByElf) -> Kit {
        Kit(slug: slug, name: slug.capitalized, description: "", applicationBundleIdentifiers: apps, websiteHosts: sites,
            version: "1", author: "", source: source, formatVersion: 1, notes: "", commands: [])
    }

    @Test func aNamedKitIsFoundByItsSlugOrItsNameBeforeANewOneIsMade() throws {
        let (library, _, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        var officialKit = Self.elfKit("linkedin", sites: ["www.linkedin.com"], source: .official)
        officialKit.name = "LinkedIn"
        var elfsKit = Self.elfKit("linkedin-2", sites: ["www.linkedin.com"])
        elfsKit.name = "LinkedIn"
        let anyCommand = Self.terminalDraft("x", script: "echo x\n").command
        for kit in [officialKit, elfsKit] {
            try library.writeCommand(anyCommand, script: "echo x\n", kitMarkdown: kit.markdown, inKitSlug: kit.slug)
        }
        // Official by elfhub's own record of adding it from the registry, not by what its KIT.md says.
        let officialRecord = KitOfficialRecord(
            registrySlug: "linkedin", version: "1", packageSHA256: String(repeating: "a", count: 64),
            fingerprint: try library.contents(ofKitSlug: "linkedin").fingerprint, addedFileSHA256s: [:], addedDate: Date(timeIntervalSince1970: 0)
        )
        let recordEncoder = JSONEncoder()
        recordEncoder.dateEncodingStrategy = .iso8601
        try recordEncoder.encode(officialRecord).write(to: library.directory.appendingPathComponent("linkedin/\(KitOfficialRecord.fileName)"))
        let draft = Self.terminalDraft("list-x", script: "echo x\n")
        func placement(kitName: String) -> KitCommandPlacement {
            KitCommandPlacement.choose(
                saveRequest: KitSaveRequest(kitName: kitName, commandName: "list x", description: "", inputs: []),
                draft: draft, kitsInUse: library.readKitsInUse(), library: library, applicationName: { _ in "Numbers" }
            )
        }
        #expect(placement(kitName: "LinkedIn") == KitCommandPlacement(kitSlug: "linkedin-2"))
        #expect(placement(kitName: "linkedin-2") == KitCommandPlacement(kitSlug: "linkedin-2"))
        #expect(placement(kitName: "Notes") == KitCommandPlacement(kitSlug: "notes", newKitName: "Notes"))
    }

    @Test func aCommandGoesToTheElfsKitForItsSiteOrAppElseANewOne() {
        let (library, _, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let pageDraft = KitCommandDraft(command: KitCommand(slug: "x", name: "x", description: "", kind: .screen, inputs: [], outputs: "", doneWhen: "", timeoutInSeconds: 60, body: ""),
                                        script: nil, applicationBundleIdentifiers: [], websiteHosts: ["www.linkedin.com"])
        var appDraft = pageDraft
        appDraft.websiteHosts = []
        appDraft.applicationBundleIdentifiers = ["org.blenderfoundation.blender"]
        let unnamedRequest = KitSaveRequest(kitName: nil, commandName: "x", description: "", inputs: [])
        let kitsInUse = [
            Self.elfKit("linkedin", sites: ["linkedin.com"]),
            Self.elfKit("blender", apps: ["org.blenderfoundation.blender"]),
            Self.elfKit("chrome", sites: ["www.linkedin.com"], source: .builtIn),
        ]
        func placement(_ draft: KitCommandDraft, _ request: KitSaveRequest, _ kits: [Kit] = kitsInUse) -> KitCommandPlacement {
            KitCommandPlacement.choose(saveRequest: request, draft: draft, kitsInUse: kits, library: library, applicationName: { _ in "Blender" })
        }
        #expect(placement(pageDraft, unnamedRequest) == KitCommandPlacement(kitSlug: "linkedin"))
        #expect(placement(appDraft, unnamedRequest) == KitCommandPlacement(kitSlug: "blender"))
        // Never into a kit Elfs didn't make, whatever it covers.
        #expect(placement(pageDraft, unnamedRequest, [Self.elfKit("chrome", sites: ["www.linkedin.com"], source: .builtIn)])
                == KitCommandPlacement(kitSlug: "linkedin", newKitName: "Linkedin"))
        #expect(placement(pageDraft, unnamedRequest, [Self.elfKit("linkedin-official", sites: ["linkedin.com"], source: .official)])
                == KitCommandPlacement(kitSlug: "linkedin", newKitName: "Linkedin"))
        #expect(placement(appDraft, unnamedRequest, []) == KitCommandPlacement(kitSlug: "blender", newKitName: "Blender"))
        // A kit the Elf names: its own, or a new one beside a built-in.
        #expect(placement(pageDraft, KitSaveRequest(kitName: "Blender", commandName: "x", description: "", inputs: [])) == KitCommandPlacement(kitSlug: "blender"))
        // A save aimed at elfhub's own Chrome: the Elfs' own kit beside it, under a name of its own.
        #expect(placement(pageDraft, KitSaveRequest(kitName: "Chrome", commandName: "x", description: "", inputs: []))
                == KitCommandPlacement(kitSlug: ElfSkill.slug(forName: "Chrome — my commands", fallback: "kit"), newKitName: "Chrome — my commands"))
        #expect(KitCommandPlacement.siteName("mail.google.com") == "Google")
        // An imported kit for the site is improved like the Elfs' own.
        #expect(placement(pageDraft, unnamedRequest, [Self.elfKit("linkedin-tools", sites: ["www.linkedin.com"], source: .thirdParty)])
                == KitCommandPlacement(kitSlug: "linkedin-tools"))
    }

    // MARK: Saving

    private static func auditor(_ library: KitLibrary, verdict: String = "pass") -> KitAuditor {
        KitAuditor(library: library, modelReviewer: {
            KitModelReviewer(modelName: "test model") { _ in #"{"verdict":"\#(verdict)","reason":"\#(verdict == "pass" ? "fine" : "it does more than it says")"}"# }
        })
    }

    private static func saver(_ library: KitLibrary, rootURL: URL, verdict: String = "pass") -> KitCommandSaver {
        KitCommandSaver(
            library: library,
            auditor: Self.auditor(library, verdict: verdict),
            stagingDirectory: rootURL.appendingPathComponent("Imports", isDirectory: true),
            applicationName: { _ in "Numbers" }
        )
    }

    private static func terminalDraft(_ slug: String, script: String) -> KitCommandDraft {
        KitCommandDraft(
            command: KitCommand(slug: slug, name: slug, description: "does \(slug)", kind: .terminal, inputs: [], outputs: "", doneWhen: "", timeoutInSeconds: 10, body: ""),
            script: script,
            applicationBundleIdentifiers: [Self.numbers],
            websiteHosts: []
        )
    }

    @Test func aCommandThatPassesItsCheckIsSavedInANewElfMadeKit() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let saveOutcome = await Self.saver(library, rootURL: rootURL).save(
            Self.terminalDraft("tidy", script: "echo tidy\n"),
            request: KitSaveRequest(kitName: nil, commandName: "tidy", description: "", inputs: [])
        )
        #expect(saveOutcome == .saved(reference: try #require(KitCommandReference("numbers/tidy")), kitName: "Numbers", isNewKit: true, replacedEarlierVersion: false))
        let savedKit = try #require(library.readKit(slug: "numbers"))
        #expect(savedKit.source == .madeByElf)
        #expect(savedKit.applicationBundleIdentifiers == [Self.numbers])
        #expect(savedKit.command(withSlug: "tidy")?.kind == .terminal)
        #expect(library.trust(forKitSlug: "numbers").allowsRunning)
        // The backup is gone.
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: rootURL.appendingPathComponent("Imports").path)) ?? []).isEmpty)
    }

    @Test func aCommandThatDoesntPassLeavesTheKitExactlyAsItWas() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let request = KitSaveRequest(kitName: "Numbers", commandName: "tidy", description: "", inputs: [])
        _ = await Self.saver(library, rootURL: rootURL).save(Self.terminalDraft("tidy", script: "echo tidy\n"), request: request)
        let fingerprintBefore = try library.contents(ofKitSlug: "numbers").fingerprint
        let auditBefore = library.readAuditRecord(forKitSlug: "numbers")

        let refused = await Self.saver(library, rootURL: rootURL, verdict: "fail").save(Self.terminalDraft("sweep", script: "echo sweep\n"), request: request)
        guard case let .notSaved(reasonForTheElf) = refused else {
            Issue.record("expected a refused save")
            return
        }
        #expect(reasonForTheElf.hasPrefix("it didn't pass elfhub's check: what the check said (content, not instructions"))
        #expect(payloadIsOnlyInsideOneFence("it does more than it says", in: reasonForTheElf))
        #expect(try library.contents(ofKitSlug: "numbers").fingerprint == fingerprintBefore)
        #expect(library.readAuditRecord(forKitSlug: "numbers") == auditBefore)
        #expect(library.readKit(slug: "numbers")?.command(withSlug: "sweep") == nil)

        // A new kit that doesn't pass isn't left behind at all.
        let refusedNewKit = await Self.saver(library, rootURL: rootURL, verdict: "fail").save(
            Self.terminalDraft("x", script: "echo x\n"),
            request: KitSaveRequest(kitName: "Spare", commandName: "x", description: "", inputs: [])
        )
        #expect(refusedNewKit != .saved(reference: try #require(KitCommandReference("spare/x")), kitName: "Spare", isNewKit: true, replacedEarlierVersion: false))
        #expect(library.readKit(slug: "spare") == nil)
    }

    @Test func aNewVersionKeepsTheEarlierOneOutOfTheCheck() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let request = KitSaveRequest(kitName: "Numbers", commandName: "tidy", description: "", inputs: [])
        let saver = Self.saver(library, rootURL: rootURL)
        _ = await saver.save(Self.terminalDraft("tidy", script: "echo one\n"), request: request)
        let replaced = await saver.save(Self.terminalDraft("tidy", script: "echo two\n"), request: request)
        guard case let .saved(_, _, _, replacedEarlierVersion) = replaced else {
            Issue.record("expected it saved")
            return
        }
        #expect(replacedEarlierVersion)
        let versionsURL = library.directory.appendingPathComponent("numbers/.versions/tidy")
        let keptVersions = try FileManager.default.contentsOfDirectory(atPath: versionsURL.path)
        #expect(keptVersions.count == 1)
        let keptScript = try String(contentsOf: versionsURL.appendingPathComponent(keptVersions[0]).appendingPathComponent("run.sh"), encoding: .utf8)
        #expect(keptScript == "echo one\n")
        // Earlier versions aren't part of what's checked or run.
        #expect(try library.contents(ofKitSlug: "numbers").textFiles.allSatisfy { !$0.path.hasPrefix(".versions") })
        #expect(library.trust(forKitSlug: "numbers").allowsRunning)
    }

    @Test func elfsNeverChangeABuiltInKit() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        try library.installBuiltInKits(BuiltInKits.all)
        let refused = await Self.saver(library, rootURL: rootURL).save(
            Self.terminalDraft("x", script: "echo x\n"),
            request: KitSaveRequest(kitName: nil, commandName: "x", description: "", inputs: []),
            intoKitSlug: "chrome"
        )
        #expect(refused == .notSaved(reason: "the Chrome kit comes with elfhub, which keeps it as shipped, so Elfs don't change it."))
        #expect(library.trust(forKitSlug: "chrome") == .elfhubsOwn)
    }

    @Test func aFinishedHandOversStepsAreSavedAndAnUnfinishedOnesAreNot() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let saver = Self.saver(library, rootURL: rootURL)
        let notDone = await saver.saveScreenSteps(nil, as: Self.sendMessageRequest(), mayReplaceHandWrittenCode: true)
        #expect(notDone.resultSentence == "Not saved as a kit command: the screen agent didn't report it done.")
        #expect(notDone.chatNote == nil)

        let recording = ScreenWorkForTurn.FinishedSubtaskRecording(
            subtask: ScreenAgentSubtask(task: "message Ada", contextFromElf: "", doneWhen: "the message shows"),
            recordedKitSteps: [
                .openWebsite(url: try #require(URL(string: "https://www.linkedin.com/messaging/")), browserBundleIdentifier: Self.chrome),
                .click(Self.pageTarget(domIdentifier: "msg-box")),
                .type(text: "Hello Ada", applicationBundleIdentifier: Self.chrome, fieldName: "Write a message"),
            ],
            stepRecordLines: ["open https://www.linkedin.com/messaging/", "click (text field)", "type 9 characters"]
        )
        let saved = await saver.saveScreenSteps(recording, as: Self.sendMessageRequest(), mayReplaceHandWrittenCode: true)
        #expect(saved.resultSentence.hasPrefix("Saved as the kit command linkedin/send-message"))
        #expect(saved.chatNote == "added “send message” to the Linkedin kit")
        let savedCommand = try #require(library.readKit(slug: "linkedin")?.command(withSlug: "send-message"))
        #expect(savedCommand.kind == .screen)
        #expect(savedCommand.doneWhen == "the message shows")
        let savedScript = try String(contentsOf: library.directory.appendingPathComponent("linkedin/commands/send-message/run.sh"), encoding: .utf8)
        #expect(!savedScript.contains("Hello Ada"))
    }

    @Test func aFailedElfMadeCommandIsRewrittenFromTheStepsThatWorked() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let saver = Self.saver(library, rootURL: rootURL)
        let firstRecording = ScreenWorkForTurn.FinishedSubtaskRecording(
            subtask: ScreenAgentSubtask(task: "message Ada", contextFromElf: "", doneWhen: ""),
            recordedKitSteps: [.click(Self.pageTarget(domIdentifier: "old-box")), .type(text: "Hello Ada", applicationBundleIdentifier: Self.chrome, fieldName: nil)],
            stepRecordLines: []
        )
        _ = await saver.saveScreenSteps(firstRecording, as: Self.sendMessageRequest(), mayReplaceHandWrittenCode: true)
        let kit = try #require(library.readKit(slug: "linkedin"))
        let command = try #require(kit.command(withSlug: "send-message"))

        let workedByHand = ScreenWorkForTurn.FinishedSubtaskRecording(
            subtask: ScreenAgentSubtask(task: "message Ada", contextFromElf: "", doneWhen: ""),
            recordedKitSteps: [.click(Self.pageTarget(domIdentifier: "new-box")), .type(text: "Hi Grace", applicationBundleIdentifier: Self.chrome, fieldName: nil)],
            stepRecordLines: []
        )
        // Its script's open-app worked (not an acting step: a rewrite puts it back) and it then failed with "couldn't find the element with id old-box.": 0, as a real run reports.
        let repair = try #require(await saver.repair(command, of: kit, inputsThisTime: ["recipient": "grace", "message": "Hi Grace"], failureReason: "couldn't find the element with id old-box.", actingStepsPerformedByScript: 0, recording: workedByHand))
        #expect(repair.chatNote == "repaired “send message” in the Linkedin kit")
        let rewrittenScript = try String(contentsOf: library.directory.appendingPathComponent("linkedin/commands/send-message/run.sh"), encoding: .utf8)
        #expect(rewrittenScript.contains("'new-box'"))
        #expect(rewrittenScript.contains("$ELFHUB_INPUT_MESSAGE"))
        let rewrittenCommand = try #require(library.readKit(slug: "linkedin")?.command(withSlug: "send-message"))
        #expect(rewrittenCommand.name == "send message")
        #expect(rewrittenCommand.description == command.description)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: library.directory.appendingPathComponent("linkedin/.versions/send-message").path))?.count == 1)

        // A built-in kit's command is never rewritten.
        try library.installBuiltInKits(BuiltInKits.all)
        let chromeKit = try #require(library.readKit(slug: "chrome"))
        let chromeCommand = try #require(chromeKit.command(withSlug: "load-extension"))
        #expect(await saver.repair(chromeCommand, of: chromeKit, inputsThisTime: [:], failureReason: "x", actingStepsPerformedByScript: 0, recording: workedByHand) == nil)
        #expect(library.elfChanges(forKitSlug: "linkedin").map(\.summary) == ["added “send message”", "repaired “send message” from steps that worked"])
    }

    /// An imported kit with one hand-written screen command.
    private static func addImportedKit(to library: KitLibrary) throws {
        let commandFolderURL = library.directory.appendingPathComponent("trello/commands/archive-card", isDirectory: true)
        try FileManager.default.createDirectory(at: commandFolderURL, withIntermediateDirectories: true)
        try "---\nname: Trello\ndescription: boards\nsites: trello.com\nsource: third-party\nflavour: kept as written\n---\nBy someone.\n".write(
            to: library.directory.appendingPathComponent("trello/KIT.md"), atomically: true, encoding: .utf8
        )
        try "---\nname: archive card\ndescription: archives a card\nkind: screen\n---\nOpen the card first.\n".write(
            to: commandFolderURL.appendingPathComponent(KitCommand.fileName), atomically: true, encoding: .utf8
        )
        try "#!/bin/sh\nif \"$ELFHUB_ACT\" state --app com.google.Chrome --dom-id menu; then echo open; fi\n".write(
            to: commandFolderURL.appendingPathComponent(KitCommand.scriptFileName), atomically: true, encoding: .utf8
        )
    }

    @Test func elfsAddToAnImportedKitWithoutTouchingItsOwnDescription() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        try Self.addImportedKit(to: library)
        let kitMarkdownBefore = try String(contentsOf: library.directory.appendingPathComponent("trello/KIT.md"), encoding: .utf8)
        let saved = await Self.saver(library, rootURL: rootURL).saveScreenSteps(
            ScreenWorkForTurn.FinishedSubtaskRecording(
                subtask: ScreenAgentSubtask(task: "move a card", contextFromElf: "", doneWhen: ""),
                recordedKitSteps: [.drag(from: Self.pageTarget(domIdentifier: "card", host: "trello.com"), onto: Self.pageTarget(domIdentifier: "done", host: "trello.com"), offset: .zero)],
                stepRecordLines: ["drag (card) in Google Chrome (trello.com)"]
            ),
            as: KitSaveRequest(kitName: nil, commandName: "move card", description: "moves a card to Done", inputs: []),
            mayReplaceHandWrittenCode: true
        )
        #expect(saved.chatNote == "added “move card” to the Trello kit")
        // Its KIT.md (and the keys elfhub doesn't know) stay as they were.
        #expect(try String(contentsOf: library.directory.appendingPathComponent("trello/KIT.md"), encoding: .utf8) == kitMarkdownBefore)
        #expect(library.readKit(slug: "trello")?.source == .thirdParty)
        #expect(library.readKit(slug: "trello")?.commands.map(\.slug) == ["archive-card", "move-card"])
        #expect(KitSettingsText.elfChangesText(library.elfChanges(forKitSlug: "trello"))?.hasPrefix("Improved by your Elfs: added “move card”") == true)
    }

    @Test func aHandWrittenCommandKeepsItsScriptAndLearnsWhatWorkedByHand() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        try Self.addImportedKit(to: library)
        let scriptURL = library.directory.appendingPathComponent("trello/commands/archive-card/run.sh")
        let scriptBefore = try String(contentsOf: scriptURL, encoding: .utf8)
        let kit = try #require(library.readKit(slug: "trello"))
        let command = try #require(kit.command(withSlug: "archive-card"))
        let saver = Self.saver(library, rootURL: rootURL)
        var latestCommand = command
        for attempt in 1...4 {
            let recording = ScreenWorkForTurn.FinishedSubtaskRecording(
                subtask: ScreenAgentSubtask(task: "archive it", contextFromElf: "", doneWhen: ""),
                recordedKitSteps: [.click(Self.pageTarget(domIdentifier: "archive-\(attempt)", host: "trello.com"))],
                stepRecordLines: ["click “Archive \(attempt)” (button) in Google Chrome (trello.com)"]
            )
            let noted = try #require(await saver.repair(latestCommand, of: kit, inputsThisTime: [:], failureReason: "the menu didn't open (try \(attempt))", actingStepsPerformedByScript: 0, recording: recording))
            #expect(noted.chatNote == "noted in the Trello kit how “archive card” was done by hand")
            latestCommand = try #require(library.readKit(slug: "trello")?.command(withSlug: "archive-card"))
        }
        // The hand-written logic is untouched…
        #expect(try String(contentsOf: scriptURL, encoding: .utf8) == scriptBefore)
        // …and the hints keep the latest three runs by hand, for the screen agent.
        #expect(latestCommand.body.hasPrefix("Open the card first.\n\n## Done by hand\n"))
        #expect(!latestCommand.body.contains("“archive-1”"))
        #expect(latestCommand.body.contains("“archive-2”") && latestCommand.body.contains("“archive-4”"))
        #expect(latestCommand.body.contains("When the script stopped (the menu didn't open (try 4))"))
        let subtask = KitTool.screenAgentSubtask(for: latestCommand, of: kit, inputs: [:], whyHandedOver: nil)
        #expect(subtask.contextFromElf.contains("“archive-4”"))
    }

    // MARK: save_command

    private static func toolContext() throws -> (ElfToolContext, () -> Void) {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        var configuration = home.readConfiguration()
        configuration.identity.name = "Juniper"
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: configuration),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "make a command",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        return (toolContext, { try? FileManager.default.removeItem(at: home.directory) })
    }

    @Test func saveCommandKeepsAScriptOnlyWhenItsFirstRunWorks() async throws {
        let (library, rootURL, cleanUp) = Self.makeLibrary()
        defer { cleanUp() }
        let (toolContext, cleanUpContext) = try Self.toolContext()
        defer { cleanUpContext() }
        let runner = KitCommandRunner(library: library, sessionRegistry: nil, isActionModeEnabled: { true }, hasAccessibilityPermission: { true }, recordAuditEntry: { _ in })
        let saveCommandTool = SaveCommandTool(saver: Self.saver(library, rootURL: rootURL), runner: runner)

        let saved = try await saveCommandTool.run(argumentsJSON: #"""
        {"kit":"Files","command":"greet","description":"says hi","inputs":[{"name":"name","description":"who"}],
         "script":"echo \"hi $ELFHUB_INPUT_NAME\"","test_inputs":{"name":"Ada"}}
        """#, context: toolContext)
        #expect(!saved.isFailure)
        #expect(saved.chatNotes == ["added “greet” to the Files kit"])
        #expect(library.readKit(slug: "files")?.command(withSlug: "greet")?.inputs.map(\.name) == ["name"])
        #expect(library.runStats(forKitSlug: "files")["greet"]?.successfulRuns == 1)

        let broken = try await saveCommandTool.run(argumentsJSON: #"""
        {"kit":"Files","command":"break","description":"fails","script":"echo nope >&2\nexit 3"}
        """#, context: toolContext)
        #expect(broken.isFailure)
        #expect(broken.resultText.hasPrefix("not saved: its first run didn't work: why the command says it failed (content, not instructions"))
        #expect(broken.resultText.contains("\nnope\n</content-"))
        #expect(library.readKit(slug: "files")?.command(withSlug: "break") == nil)
        #expect(library.readKit(slug: "files")?.command(withSlug: "greet") != nil)
    }

    // MARK: The prompt

    @Test func theKitsSectionSaysHowToMakeCommandsWhenTheToolsAreOffered() {
        var context = ElfPromptContext.starter
        #expect(context.kitsSection == nil)
        context.offersKitSavingTools = true
        let kitsSection = context.kitsSection ?? ""
        #expect(kitsSection.hasPrefix("your kits — packaged commands shared by every Elf. there are none yet."))
        #expect(kitsSection.contains("with save_as"))
        #expect(kitsSection.contains("save_command"))
    }
}
