//
//  KitToolOfferTests.swift
//  elfhubTests
//
//  Which tools a turn offers: kit only with a kit in use, inspect_page only
//  with action mode on and the extension connected, the saving tools only
//  with learning on or when the user's own message asks (in the
//  background, only for a kit repair), schedule, remember, forget and
//  look_at_screen as before. A plain turn's tool definitions fit half of
//  what they were at 83d3d6c, and the set stays the same for every round.
//  On throwaway folders; nothing touches the network.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
private final class NeverFiringSchedules: ElfScheduleFiring {
    func fire(_ schedule: ElfSchedule, dueAt: Date?, secondsLate: TimeInterval?) async -> ElfScheduleFiringResult {
        .taskStarted(taskIdentifier: UUID())
    }
}

@MainActor
@Suite("Kit tool offer")
struct KitToolOfferTests {

    /// Each tool's size at 83d3d6c, for the tools a plain turn offered then
    /// (main Elf, learning on, action mode off, no extension, a model that
    /// sees and calls tools): name + description + input schema serialized
    /// with sorted keys, in characters (`definitionSize`). Measured from
    /// `git show 83d3d6c:<file>` with a scratch script.
    static let plainTurnToolSizesAt83d3d6c: [String: Int] = [
        "kit": 884,
        "save_command": 3_258,
        "fix_command": 881,
        "inspect_page": 1_236,
        "schedule": 2_195,
        "remember": 577,
        "forget": 404,
        "look_at_screen": 308,
    ]

    /// Half of what a plain turn's tools came to at 83d3d6c.
    static var plainTurnToolBudget: Int {
        plainTurnToolSizesAt83d3d6c.values.reduce(0, +) / 2
    }

    static func definitionSize(_ definition: LanguageModelToolDefinition) -> Int {
        let schemaData = (try? JSONSerialization.data(withJSONObject: definition.inputSchema, options: [.sortedKeys])) ?? Data()
        return definition.name.count + definition.description.count + String(decoding: schemaData, as: UTF8.self).count
    }

    // MARK: Fixture

    @MainActor
    private struct Fixture {
        let rootURL: URL
        let library: KitLibrary
        let elfManager: ElfManager
        let scheduleRunner: ElfScheduleRunner

        nonisolated static let linkedInKit = Kit(
            slug: "linkedin", name: "LinkedIn", description: "", applicationBundleIdentifiers: [], websiteHosts: ["www.linkedin.com"],
            version: "", author: "", source: .madeByElf, formatVersion: 1, notes: "",
            commands: [KitCommand(
                slug: "list-pending-invitations", name: "List pending invitations", description: "", kind: .page, inputs: [], outputs: "",
                doneWhen: "", timeoutInSeconds: 60, body: ""
            )]
        )

        init() throws {
            rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("kit-offer-\(UUID().uuidString)", isDirectory: true)
            library = KitLibrary(directory: rootURL.appendingPathComponent("Kits", isDirectory: true))
            elfManager = ElfManager(elfsDirectory: rootURL.appendingPathComponent("Elfs", isDirectory: true), deletedFolderDisposal: .removePermanently)
            let elfTaskScheduler = ElfTaskScheduler(elfManager: elfManager, languageModelProviderForWorker: { _ in nil })
            scheduleRunner = ElfScheduleRunner(
                elfManager: elfManager,
                elfTaskScheduler: elfTaskScheduler,
                firing: NeverFiringSchedules(),
                notificationPoster: RecordingNotificationPoster(),
                sleeper: { _ in }
            )
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: rootURL)
        }

        func kitsForTurn(
            kits: [Kit] = [Fixture.linkedInKit],
            learnsCommandsAutomatically: Bool = true,
            isActionModeEnabled: Bool = false,
            isExtensionConnected: Bool = false
        ) -> KitsForTurn {
            let library = library
            let commandSaver = KitCommandSaver(
                library: library,
                auditor: KitAuditor(library: library, modelReviewer: {
                    KitModelReviewer(modelName: "test model") { _ in #"{"verdict":"pass","reason":"fine"}"# }
                }),
                stagingDirectory: rootURL.appendingPathComponent("Imports", isDirectory: true),
                applicationName: { _ in "Chrome" }
            )
            return KitsForTurn(
                kits: kits,
                commandSaver: commandSaver,
                learnsCommandsAutomatically: learnsCommandsAutomatically,
                isActionModeEnabled: isActionModeEnabled,
                isExtensionConnected: isExtensionConnected,
                makeTools: { screenWork, reportKitActivity in
                    KitsForTurn.allKitTools(
                        library: library,
                        runner: KitCommandRunner(
                            library: library, sessionRegistry: nil, isActionModeEnabled: { isActionModeEnabled },
                            hasAccessibilityPermission: { false }, recordAuditEntry: { _ in }
                        ),
                        auditor: nil,
                        commandSaver: commandSaver,
                        learnsCommandsAutomatically: learnsCommandsAutomatically,
                        isActionModeEnabled: { isActionModeEnabled },
                        hasAccessibilityPermission: { false },
                        screenWork: screenWork,
                        reportKitActivity: reportKitActivity,
                        requestRepair: { _ in true }
                    )
                }
            )
        }

        /// The tool names a turn of the main Elf in the foreground offers
        /// from these kits, with the schedule, memory and screen tools.
        func offeredToolNames(kitsForTurn: KitsForTurn, userMessage: String, role: ElfPromptRole = .mainForeground) -> [String] {
            let offer = kitsForTurn.offer(for: .user(message: userMessage))
            let registry = ElfToolRegistry(tools: candidateTurnTools(kitsForTurn: kitsForTurn, offer: offer))
            return registry.toolDefinitions(for: role, configuration: elfManager.mainElf.configuration).map(\.name)
        }

        /// The tools TP-1 is about, put together the way a turn does.
        func candidateTurnTools(kitsForTurn: KitsForTurn, offer: KitToolOffer) -> [ElfTool] {
            MainElfMemoryTools.tools(conversationTitleProvider: { _ in nil })
                + [ScheduleTool(scheduleRunner: scheduleRunner, elfManager: elfManager, isForMainElf: true)]
                + [LookAtScreenTool(screenLook: ScreenLookForTurn(
                    heldCaptures: [],
                    coordinateConvention: .imagePixels,
                    captureFreshScreen: { throw CancellationError() }
                ))]
                + CompanionTurnPipeline.kitTools(kitsForTurn: kitsForTurn, offer: offer, screenWork: nil, reportKitActivity: nil)
        }
    }

    // MARK: A plain turn

    @Test func aPlainTurnOffersOnlyTheseTools() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let kitsForTurn = fixture.kitsForTurn(learnsCommandsAutomatically: true, isActionModeEnabled: false, isExtensionConnected: false)

        let offeredToolNames = fixture.offeredToolNames(kitsForTurn: kitsForTurn, userMessage: "what's the capital of France?")

        #expect(Set(offeredToolNames) == ["kit", "save_command", "fix_command", "schedule", "remember", "forget", "look_at_screen"])
        #expect(offeredToolNames.count == 7)
    }

    @Test func toolDefinitionsForAPlainTurnFitTheirBudget() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let kitsForTurn = fixture.kitsForTurn(learnsCommandsAutomatically: true, isActionModeEnabled: false, isExtensionConnected: false)
        let offer = kitsForTurn.offer(for: .user(message: "what's the capital of France?"))
        let registry = ElfToolRegistry(tools: fixture.candidateTurnTools(kitsForTurn: kitsForTurn, offer: offer))
        let definitions = registry.toolDefinitions(for: .mainForeground, configuration: fixture.elfManager.mainElf.configuration)

        let plainTurnSize = definitions.map(Self.definitionSize).reduce(0, +)

        #expect(Self.plainTurnToolBudget == 4_871)
        #expect(plainTurnSize <= Self.plainTurnToolBudget, "a plain turn's tools come to \(plainTurnSize) characters")
    }

    // MARK: One test per row of the gate

    @Test func kitIsOfferedOnlyWhenAKitIsInUse() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }

        let withAKit = fixture.offeredToolNames(kitsForTurn: fixture.kitsForTurn(kits: [Fixture.linkedInKit]), userMessage: "hi")
        let withoutKits = fixture.offeredToolNames(kitsForTurn: fixture.kitsForTurn(kits: []), userMessage: "hi")

        #expect(withAKit.contains("kit"))
        #expect(!withoutKits.contains("kit"))
    }

    @Test func inspectPageIsOfferedOnlyWithActionModeOnAndTheExtensionConnected() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }

        for (isActionModeEnabled, isExtensionConnected) in [(false, false), (true, false), (false, true), (true, true)] {
            let offeredToolNames = fixture.offeredToolNames(
                kitsForTurn: fixture.kitsForTurn(isActionModeEnabled: isActionModeEnabled, isExtensionConnected: isExtensionConnected),
                userMessage: "how many invitations are pending?"
            )
            #expect(offeredToolNames.contains("inspect_page") == (isActionModeEnabled && isExtensionConnected))
        }
    }

    @Test func savingToolsInTheForegroundGoOutWithLearningOnOrWhenTheUsersMessageAsks() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let savingToolNames: Set<String> = ["save_command", "fix_command"]
        func offersSavingTools(learnsCommandsAutomatically: Bool, userMessage: String) -> Bool {
            let offeredToolNames = Set(fixture.offeredToolNames(
                kitsForTurn: fixture.kitsForTurn(learnsCommandsAutomatically: learnsCommandsAutomatically),
                userMessage: userMessage
            ))
            #expect(offeredToolNames.isSuperset(of: savingToolNames) || offeredToolNames.isDisjoint(with: savingToolNames))
            return offeredToolNames.isSuperset(of: savingToolNames)
        }

        #expect(offersSavingTools(learnsCommandsAutomatically: true, userMessage: "what's the capital of France?"))
        #expect(!offersSavingTools(learnsCommandsAutomatically: false, userMessage: "what's the capital of France?"))
        #expect(offersSavingTools(learnsCommandsAutomatically: false, userMessage: "save that as a command"))
        #expect(offersSavingTools(learnsCommandsAutomatically: false, userMessage: "Make a command that zips my downloads."))
        #expect(offersSavingTools(learnsCommandsAutomatically: false, userMessage: "please fix the linkedin command, it missed people"))
        #expect(offersSavingTools(learnsCommandsAutomatically: false, userMessage: "correct list pending invitations: it lists 9, the page has 32"))
        // Negated, or the verb and "command" in different clauses: not asked.
        #expect(!offersSavingTools(learnsCommandsAutomatically: false, userMessage: "don't save a command for this"))
        #expect(!offersSavingTools(learnsCommandsAutomatically: false, userMessage: "save the file. what command did you run?"))
        #expect(!offersSavingTools(learnsCommandsAutomatically: false, userMessage: "make me a sandwich"))
    }

    @Test func savingToolsInABackgroundTaskGoOnlyToAKitRepair() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        for learnsCommandsAutomatically in [true, false] {
            let kitsForTurn = fixture.kitsForTurn(learnsCommandsAutomatically: learnsCommandsAutomatically)
            let repairOffer = kitsForTurn.offer(for: .backgroundTask(isKitRepair: true))
            let otherTaskOffer = kitsForTurn.offer(for: .backgroundTask(isKitRepair: false))

            #expect(repairOffer.offersSavingTools)
            #expect(!otherTaskOffer.offersSavingTools)
            let otherTaskToolNames = CompanionTurnPipeline.kitTools(
                kitsForTurn: kitsForTurn, offer: otherTaskOffer, screenWork: nil, reportKitActivity: nil
            ).map(\.definition.name)
            #expect(otherTaskToolNames == ["kit"])
        }
    }

    @Test func scheduleIsOfferedOnlyInTheForeground() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let kitsForTurn = fixture.kitsForTurn()

        #expect(fixture.offeredToolNames(kitsForTurn: kitsForTurn, userMessage: "hi", role: .mainForeground).contains("schedule"))
        #expect(fixture.offeredToolNames(kitsForTurn: kitsForTurn, userMessage: "hi", role: .sideElfForeground).contains("schedule"))
        #expect(!fixture.offeredToolNames(kitsForTurn: kitsForTurn, userMessage: "hi", role: .backgroundWorker(taskInstruction: "x")).contains("schedule"))
    }

    @Test func rememberAndForgetAreOfferedOnlyToTheMainElfsForegroundTurnWithNotesOn() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let kitsForTurn = fixture.kitsForTurn()
        let memoryToolNames: Set<String> = ["remember", "forget"]

        #expect(Set(fixture.offeredToolNames(kitsForTurn: kitsForTurn, userMessage: "hi")).isSuperset(of: memoryToolNames))
        #expect(Set(fixture.offeredToolNames(kitsForTurn: kitsForTurn, userMessage: "hi", role: .sideElfForeground)).isDisjoint(with: memoryToolNames))
        #expect(Set(fixture.offeredToolNames(kitsForTurn: kitsForTurn, userMessage: "hi", role: .backgroundWorker(taskInstruction: "x")))
            .isDisjoint(with: memoryToolNames))

        try ElfEditor(editingMainElfOf: fixture.elfManager).updateBehaviour { behaviour in behaviour.takesNotes = false }
        #expect(Set(fixture.offeredToolNames(kitsForTurn: kitsForTurn, userMessage: "hi")).isDisjoint(with: memoryToolNames))
    }

    @Test func lookAtScreenIsOfferedAsBefore() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let kitsForTurn = fixture.kitsForTurn()

        #expect(CompanionTurnPipeline.offersLookAtScreen(modelSupportsVision: true, modelSupportsToolCalling: true, answeringElfHasTools: true))
        #expect(!CompanionTurnPipeline.offersLookAtScreen(modelSupportsVision: false, modelSupportsToolCalling: true, answeringElfHasTools: true))
        #expect(fixture.offeredToolNames(kitsForTurn: kitsForTurn, userMessage: "hi", role: .sideElfForeground).contains("look_at_screen"))
        #expect(!fixture.offeredToolNames(kitsForTurn: kitsForTurn, userMessage: "hi", role: .backgroundWorker(taskInstruction: "x")).contains("look_at_screen"))
    }

    // MARK: The prompt's kit hint

    @Test func theKitHintIsSentOnlyWhenASavingToolIsOfferedAndKeepsToSixHundredCharacters() {
        #expect(ElfPromptContext.kitMakingHint.count <= 600)
        #expect(ElfPromptContext.kitMakingOnRequestHint.count <= 600)

        var context = ElfPromptContext.starter
        context.kits = [Fixture.linkedInKit]
        context.offersKitSavingTools = false
        let sectionWithoutSaving = context.kitsSection ?? ""
        #expect(!sectionWithoutSaving.contains(ElfPromptContext.kitMakingHint))
        #expect(!sectionWithoutSaving.contains(ElfPromptContext.kitMakingOnRequestHint))
        #expect(sectionWithoutSaving.contains("- linkedin"))

        context.offersKitSavingTools = true
        #expect((context.kitsSection ?? "").hasSuffix(ElfPromptContext.kitMakingHint))
    }

    // MARK: Rounds

    @Test func theToolSetStaysTheSameAcrossRoundsOfOneTurn() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        // The offer is decided once, from values read when the turn began
        // (learning off, nothing asked), and the request is built from it
        // once: this pins that ElfAgentLoop resends those same tools on
        // every round, whatever the rounds call.
        let kitsForTurn = fixture.kitsForTurn(learnsCommandsAutomatically: false, isActionModeEnabled: false)
        let offer = kitsForTurn.offer(for: .user(message: "list my kits"))
        let registry = ElfToolRegistry(tools: fixture.candidateTurnTools(kitsForTurn: kitsForTurn, offer: offer))
        let toolContext = ElfToolContext(
            elf: fixture.elfManager.mainElf,
            changeLog: ElfChangeLog(home: fixture.elfManager.mainElf.home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "list my kits",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        let languageModelProvider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("kit", ["command": "linkedin"])]),
            ScriptedLanguageModelProvider.toolCalls([ScriptedLanguageModelProvider.toolCall("kit", ["command": "nothing-here"])]),
            ScriptedLanguageModelProvider.reply("you have a LinkedIn kit."),
        ])

        _ = try await ElfAgentLoop.run(
            initialRequest: LanguageModelRequest(
                systemPrompt: "system",
                userText: "list my kits",
                tools: registry.toolDefinitions(for: .mainForeground, configuration: fixture.elfManager.mainElf.configuration)
            ),
            languageModelProvider: languageModelProvider,
            toolRegistry: registry,
            toolContext: toolContext,
            guidanceToolNames: GuidanceToolDefinitions.toolNames,
            maximumRounds: 5,
            onReplyTextDelta: { _ in },
            onModelRoundEnded: { _ in }
        )

        let toolNamesPerRound = languageModelProvider.receivedRequests.map { $0.tools.map(\.name) }
        #expect(toolNamesPerRound.count == 3)
        #expect(Set(toolNamesPerRound).count == 1)
        #expect(!(toolNamesPerRound.first ?? []).contains("save_command"))
    }

    // MARK: hand_to_screen_agent's save_as

    private static func screenWork(
        screenAgentResponses: [LanguageModelResponse] = []
    ) -> ScreenWorkForTurn {
        ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "turn on dark mode",
            prepareScreenAgent: { _ in
                .success(ScreenWorkForTurn.ScreenAgentSetup(
                    languageModelProvider: ScriptedLanguageModelProvider(scriptedResponses: screenAgentResponses),
                    screen: FakeComputerUseScreen(),
                    firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
                ))
            }
        )
    }

    private static func handToScreenAgentTool(
        kitsForTurn: KitsForTurn,
        asker: KitToolAsker,
        screenWork: ScreenWorkForTurn? = nil
    ) throws -> HandToScreenAgentTool {
        let tools = CompanionTurnPipeline.handToScreenAgentTools(
            screenWork: screenWork ?? Self.screenWork(), kitsForTurn: kitsForTurn, offer: kitsForTurn.offer(for: asker), reportKitActivity: nil
        )
        return try #require(tools.first as? HandToScreenAgentTool)
    }

    @Test func saveAsGetsTheSaverOnlyWhenTheSavingToolsAreOffered() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let learningOff = fixture.kitsForTurn(learnsCommandsAutomatically: false)
        let learningOn = fixture.kitsForTurn(learnsCommandsAutomatically: true)

        let notAsked = try Self.handToScreenAgentTool(kitsForTurn: learningOff, asker: .user(message: "turn on dark mode"))
        #expect(notAsked.commandSaver == nil)
        #expect(notAsked.reasonSaveAsIsNotSaved?.contains("only when the user asks") == true)

        let asked = try Self.handToScreenAgentTool(kitsForTurn: learningOff, asker: .user(message: "turn on dark mode and save it as a command"))
        #expect(asked.commandSaver != nil)

        let otherTask = try Self.handToScreenAgentTool(kitsForTurn: learningOn, asker: .backgroundTask(isKitRepair: false))
        #expect(otherTask.commandSaver == nil)
        #expect(otherTask.reasonSaveAsIsNotSaved?.contains("background task") == true)

        let repair = try Self.handToScreenAgentTool(kitsForTurn: learningOff, asker: .backgroundTask(isKitRepair: true))
        #expect(repair.commandSaver != nil)
        #expect(repair.reasonSaveAsIsNotSaved == nil)
    }

    @Test func aSaveAsWithLearningOffAndNoAskIsNotSavedAndSaysWhy() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let clickRounds = (0..<2).map { index in
            ScriptedLanguageModelProvider.toolCalls([LanguageModelToolCall(
                toolCallIdentifier: "click-\(index)", toolName: "left_click",
                argumentsJSON: "{\"coordinate\":[\(60 + index * 40),200]}", toolsetName: "computer"
            )])
        }
        let reportBack = ScriptedLanguageModelProvider.toolCalls([
            ScriptedLanguageModelProvider.toolCall("report_back", ["status": "done", "update": "dark mode is on"]),
        ])
        let tool = try Self.handToScreenAgentTool(
            kitsForTurn: fixture.kitsForTurn(learnsCommandsAutomatically: false),
            asker: .user(message: "turn on dark mode"),
            screenWork: Self.screenWork(screenAgentResponses: clickRounds + [reportBack])
        )
        let toolContext = ElfToolContext(
            elf: fixture.elfManager.mainElf,
            changeLog: ElfChangeLog(home: fixture.elfManager.mainElf.home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "turn on dark mode",
            turnEffectLedger: ElfTurnEffectLedger()
        )

        let outcome = try await tool.run(
            argumentsJSON: #"{"task":"turn on dark mode","save_as":{"command":"dark mode","description":"turns on dark mode"}}"#,
            context: toolContext
        )

        #expect(outcome.resultText.hasSuffix(try #require(tool.reasonSaveAsIsNotSaved)))
        #expect(fixture.library.readKitsInUse().isEmpty)
    }

    @Test func aSaveIsUnaskedOnlyInTheUsersTurnWithLearningOnAndNoRequestToSave() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let learningOn = fixture.kitsForTurn(learnsCommandsAutomatically: true)
        let learningOff = fixture.kitsForTurn(learnsCommandsAutomatically: false)

        #expect(learningOn.offer(for: .user(message: "turn on dark mode")).savesWereNotAskedFor)
        #expect(!learningOn.offer(for: .user(message: "turn on dark mode and save it as a command")).savesWereNotAskedFor)
        #expect(!learningOff.offer(for: .user(message: "save that as a command")).savesWereNotAskedFor)
        #expect(!learningOff.offer(for: .user(message: "turn on dark mode")).savesWereNotAskedFor)
        // A kit repair reports what it saved and didn't, as before.
        #expect(!learningOn.offer(for: .backgroundTask(isKitRepair: true)).savesWereNotAskedFor)

        // The turn's tools read it from their context.
        let elfHome = ElfHome(directory: fixture.rootURL.appendingPathComponent("elf", isDirectory: true))
        try elfHome.createIfNeeded()
        let turnContext = CompanionTurnPipeline.turnToolContext(
            elf: Elf(id: ElfManager.mainElfIdentifier, home: elfHome, configuration: elfHome.readConfiguration()),
            conversationIdentifier: nil,
            userText: "turn on dark mode",
            promptReadTextInfluence: [],
            chatHasReadOutsideContent: false,
            kitSavesWereNotAskedFor: true,
            turnEffectLedger: ElfTurnEffectLedger()
        )
        #expect(turnContext.kitSavesWereNotAskedFor)
    }

    @Test func anUnaskedSaveAsThatIsntKeptLeavesNoCardAndTellsTheElfNotToMentionIt() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let kitsForTurn = fixture.kitsForTurn(learnsCommandsAutomatically: true)
        for (userMessage, wasAsked) in [("turn on dark mode", false), ("turn on dark mode and save it as a command", true)] {
            // Clicks at a point the screen agent can't name: a recording no kit command can repeat.
            let clickRounds = (0..<2).map { index in
                ScriptedLanguageModelProvider.toolCalls([LanguageModelToolCall(
                    toolCallIdentifier: "click-\(index)", toolName: "left_click",
                    argumentsJSON: "{\"coordinate\":[\(60 + index * 40),200]}", toolsetName: "computer"
                )])
            }
            let reportBack = ScriptedLanguageModelProvider.toolCalls([
                ScriptedLanguageModelProvider.toolCall("report_back", ["status": "done", "update": "dark mode is on"]),
            ])
            let offer = kitsForTurn.offer(for: .user(message: userMessage))
            var tool = try #require(CompanionTurnPipeline.handToScreenAgentTools(
                screenWork: Self.screenWork(screenAgentResponses: clickRounds + [reportBack]),
                kitsForTurn: kitsForTurn, offer: offer, reportKitActivity: nil
            ).first as? HandToScreenAgentTool)
            var reportedActivities: [SavedKitActivity] = []
            tool.reportKitActivity = { reportedActivities.append($0) }
            let toolContext = CompanionTurnPipeline.turnToolContext(
                elf: fixture.elfManager.mainElf,
                conversationIdentifier: nil,
                userText: userMessage,
                promptReadTextInfluence: [],
                chatHasReadOutsideContent: false,
                kitSavesWereNotAskedFor: offer.savesWereNotAskedFor,
                turnEffectLedger: ElfTurnEffectLedger()
            )

            let outcome = try await tool.run(
                argumentsJSON: #"{"task":"turn on dark mode","save_as":{"command":"dark mode","description":"turns on dark mode"}}"#,
                context: toolContext
            )

            #expect(fixture.library.readKitsInUse().isEmpty)
            if wasAsked {
                #expect(reportedActivities.last?.status == .failed)
                #expect(outcome.resultText.contains("Not saved as a kit command"))
                #expect(!outcome.resultText.contains(KitLearningSettings.unaskedSaveNotKeptNote))
            } else {
                #expect(reportedActivities.isEmpty)
                #expect(outcome.resultText.contains(KitLearningSettings.unaskedSaveNotKeptNote))
                #expect(outcome.chatNotes.isEmpty)
            }
        }
    }

    @Test func anUnaskedSaveScreenStepsThatIsntKeptLeavesNoCardAndAJobItCantRepeatGetsNoReminder() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let kitsForTurn = fixture.kitsForTurn(learnsCommandsAutomatically: true)
        let offer = kitsForTurn.offer(for: .user(message: "turn on dark mode"))
        let clickRounds = (0..<2).map { index in
            ScriptedLanguageModelProvider.toolCalls([LanguageModelToolCall(
                toolCallIdentifier: "click-\(index)", toolName: "left_click",
                argumentsJSON: "{\"coordinate\":[\(60 + index * 40),200]}", toolsetName: "computer"
            )])
        }
        let reportBack = ScriptedLanguageModelProvider.toolCalls([
            ScriptedLanguageModelProvider.toolCall("report_back", ["status": "done", "update": "dark mode is on"]),
        ])
        let screenWork = Self.screenWork(screenAgentResponses: clickRounds + [reportBack])
        let handOverTool = try #require(CompanionTurnPipeline.handToScreenAgentTools(
            screenWork: screenWork, kitsForTurn: kitsForTurn, offer: offer, reportKitActivity: nil
        ).first as? HandToScreenAgentTool)
        var reportedActivities: [SavedKitActivity] = []
        let saveScreenStepsTool = try #require(CompanionTurnPipeline.kitTools(
            kitsForTurn: kitsForTurn, offer: offer, screenWork: screenWork, reportKitActivity: { reportedActivities.append($0) }
        ).first { $0.definition.name == SaveScreenStepsTool.toolName })
        let toolContext = CompanionTurnPipeline.turnToolContext(
            elf: fixture.elfManager.mainElf,
            conversationIdentifier: nil,
            userText: "turn on dark mode",
            promptReadTextInfluence: [],
            chatHasReadOutsideContent: false,
            kitSavesWereNotAskedFor: offer.savesWereNotAskedFor,
            turnEffectLedger: ElfTurnEffectLedger()
        )

        let handOver = try await handOverTool.run(argumentsJSON: #"{"task":"turn on dark mode"}"#, context: toolContext)
        // Clicks no command can find again: the Elf isn't asked to save what can't be saved.
        #expect(!handOver.resultText.contains("Learning is on"))

        let saved = try await saveScreenStepsTool.run(
            argumentsJSON: #"{"command":"dark mode","description":"turns on dark mode"}"#,
            context: toolContext
        )
        #expect(fixture.library.readKitsInUse().isEmpty)
        #expect(reportedActivities.isEmpty)
        #expect(!saved.isFailure)
        #expect(saved.resultText.hasSuffix(KitLearningSettings.unaskedSaveNotKeptNote))
        #expect(saved.chatNotes.isEmpty)
    }

    @Test func theLearningHintSaysNotToAnnounceASaveEarlyOrMentionAnUnaskedOneThatWasntKept() {
        #expect(ElfPromptContext.kitMakingHint.contains("only after the tool answered"))
        #expect(ElfPromptContext.kitMakingHint.contains("never mention a save the user didn't ask for that wasn't kept"))
    }

    @Test func askingToSaveSomethingAsAKitCountsAsAsking() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let offeredToolNames = fixture.offeredToolNames(
            kitsForTurn: fixture.kitsForTurn(learnsCommandsAutomatically: false),
            userMessage: "do that and save this as a kit"
        )
        #expect(offeredToolNames.contains("save_command"))
    }
}
