//
//  ScreenAgentRunRecordTests.swift
//  elfhubTests
//
//  The audit record of a request's screen work: every sub-task an Elf
//  handed to the screen agent, with its model, report, steps and what it
//  used of the request's budget. Sent live as the work goes (so Esc or
//  quitting keeps it), saved with the reply and with background tasks,
//  never exported, and never able to make a chat or task unreadable.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ScreenAgentRunRecordTests {

    // MARK: - Helpers

    @MainActor private struct IsolatedChatStorage {
        let storageDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-screen-agent-record-tests-\(UUID().uuidString)", isDirectory: true)
        let userDefaultsSuiteName = "elfhub-screen-agent-record-tests-\(UUID().uuidString)"

        var userDefaults: UserDefaults { UserDefaults(suiteName: userDefaultsSuiteName)! }

        func makeStore() -> ChatConversationStore {
            ChatConversationStore(storageDirectoryURL: storageDirectoryURL, userDefaults: userDefaults)
        }

        func removeEverything() {
            try? FileManager.default.removeItem(at: storageDirectoryURL)
            userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        }
    }

    private func makeToolContext() throws -> (toolContext: ElfToolContext, home: ElfHome) {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "turn on dark mode",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        return (toolContext, home)
    }

    private func clickCall(_ identifier: String, x: Int) -> LanguageModelToolCall {
        LanguageModelToolCall(toolCallIdentifier: identifier, toolName: "left_click", argumentsJSON: "{\"coordinate\":[\(x),200]}", toolsetName: "computer")
    }

    private func clickRounds(_ count: Int, startingAt firstIndex: Int = 0) -> [LanguageModelResponse] {
        (firstIndex..<(firstIndex + count)).map { index in
            ScriptedLanguageModelProvider.toolCalls([clickCall("click-\(index)", x: 60 + index * 40)])
        }
    }

    private func reportBack(_ status: String, _ update: String, findings: String = "") -> LanguageModelResponse {
        ScriptedLanguageModelProvider.toolCalls([
            ScriptedLanguageModelProvider.toolCall("report_back", ["status": status, "update": update, "findings": findings]),
        ])
    }

    private static let sampleRunIdentifier = UUID(uuidString: "6B1C5A3E-0000-4000-8000-0000000000A1")!
    private static let sampleFinishedSubtaskIdentifier = UUID(uuidString: "6B1C5A3E-0000-4000-8000-0000000000B1")!
    private static let sampleOpenSubtaskIdentifier = UUID(uuidString: "6B1C5A3E-0000-4000-8000-0000000000B2")!

    /// A run with one finished and one still-open sub-task; the same every call.
    private func sampleRun(withOpenSubtask: Bool = true) -> SavedScreenAgentRun {
        var finishedSubtask = SavedScreenAgentSubtask(
            id: Self.sampleFinishedSubtaskIdentifier,
            task: "open Settings",
            contextFromElf: "it's in the Apple menu",
            doneWhen: "the Settings window is open",
            modelName: "Claude · claude-opus-5-5",
            startedAt: Date(timeIntervalSince1970: 1_000)
        )
        finishedSubtask.status = "done"
        finishedSubtask.update = "Settings is open"
        finishedSubtask.steps = ["click “Settings…”"]
        finishedSubtask.ending = .reported
        finishedSubtask.stepsTaken = 1
        finishedSubtask.activeSeconds = 1.5
        finishedSubtask.finishedAt = Date(timeIntervalSince1970: 1_010)
        var subtasks = [finishedSubtask]
        if withOpenSubtask {
            var openSubtask = SavedScreenAgentSubtask(id: Self.sampleOpenSubtaskIdentifier, task: "turn on dark mode", modelName: "Claude · claude-opus-5-5", startedAt: Date(timeIntervalSince1970: 1_020))
            openSubtask.steps = ["click “Appearance”"]
            openSubtask.stepsTaken = 1
            subtasks.append(openSubtask)
        }
        return SavedScreenAgentRun(
            id: Self.sampleRunIdentifier,
            stepsAllowed: 15,
            activeSecondsAllowed: 180,
            waitSecondsAllowed: 1_800,
            startedAt: Date(timeIntervalSince1970: 990),
            subtasks: subtasks
        )
    }

    // MARK: - Saved with the chat

    @Test func aRunRecordDecodesWithDefaultsAndABadRecordDoesNotBreakTheChat() throws {
        let jsonDecoder = ChatConversationStore.makeJSONDecoder()

        // Replies saved before the record existed.
        let legacyReplyJSON = #"{"id":"6B1C5A3E-0000-4000-8000-000000000001","role":"assistant","text":"done","createdAt":"2026-11-20T10:00:00Z","screenSteps":["click “Save”"]}"#
        let legacyReply = try jsonDecoder.decode(StoredChatMessage.self, from: Data(legacyReplyJSON.utf8))
        #expect(legacyReply.screenAgentRun == nil)
        #expect(legacyReply.screenSteps == ["click “Save”"])

        // A record with only some fields (an older or newer build): the rest get defaults.
        let sparseReplyJSON = """
        {"id":"6B1C5A3E-0000-4000-8000-000000000002","role":"assistant","text":"done","createdAt":"2026-11-20T10:00:00Z",
         "screenAgentRun":{"id":"6B1C5A3E-0000-4000-8000-0000000000AA","stepsAllowed":15,
           "subtasks":[{"id":"6B1C5A3E-0000-4000-8000-0000000000BB","task":"open Settings","ending":"somethingNewer","someFutureField":1}]}}
        """
        let sparseReply = try jsonDecoder.decode(StoredChatMessage.self, from: Data(sparseReplyJSON.utf8))
        let sparseRun = try #require(sparseReply.screenAgentRun)
        #expect(sparseRun.stepsAllowed == 15)
        #expect(sparseRun.activeSecondsAllowed == 0)
        #expect(sparseRun.subtasks.count == 1)
        let sparseSubtask = try #require(sparseRun.subtasks.first)
        #expect(sparseSubtask.task == "open Settings")
        #expect(sparseSubtask.modelName == "")
        #expect(sparseSubtask.steps.isEmpty)
        #expect(sparseSubtask.stepsTaken == 0)
        #expect(sparseSubtask.contextFromElf == nil)
        // An ending this build doesn't know isn't shown as still running.
        #expect(sparseSubtask.ending == .interrupted)

        // A damaged record: the reply and its chat still load, without it.
        let damagedReplyJSON = #"{"id":"6B1C5A3E-0000-4000-8000-000000000003","role":"assistant","text":"done","createdAt":"2026-11-20T10:00:00Z","screenAgentRun":{"subtasks":42}}"#
        let damagedReply = try jsonDecoder.decode(StoredChatMessage.self, from: Data(damagedReplyJSON.utf8))
        #expect(damagedReply.screenAgentRun == nil)
        #expect(damagedReply.text == "done")
        let wrongTypeReplyJSON = #"{"id":"6B1C5A3E-0000-4000-8000-000000000004","role":"assistant","text":"ok","createdAt":"2026-11-20T10:00:00Z","screenAgentRun":"garbage"}"#
        #expect(try jsonDecoder.decode(StoredChatMessage.self, from: Data(wrongTypeReplyJSON.utf8)).screenAgentRun == nil)

        // A full record survives the chat's own encoding.
        var reply = StoredChatMessage(role: .assistant, text: "on its way")
        reply.screenAgentRun = sampleRun()
        let encodedReply = try ChatConversationStore.makeJSONEncoder().encode(reply)
        let decodedReply = try jsonDecoder.decode(StoredChatMessage.self, from: encodedReply)
        #expect(decodedReply.screenAgentRun == sampleRun())
    }

    @Test func aRunAddsUpItsSubtasksAndClosesTheOpenOnes() {
        var run = sampleRun()
        #expect(run.stepsTaken == 2)
        #expect(run.activeSeconds == 1.5)
        #expect(run.hasOpenSubtask)
        run.closeOpenSubtasks(as: .stoppedByUser, at: Date(timeIntervalSince1970: 1_030))
        #expect(!run.hasOpenSubtask)
        #expect(run.subtasks.map(\.ending) == [.reported, .stoppedByUser])
        #expect(run.subtasks[1].finishedAt == Date(timeIntervalSince1970: 1_030))
        // A closed sub-task keeps how it ended.
        run.closeOpenSubtasks(as: .interrupted, at: Date(timeIntervalSince1970: 2_000))
        #expect(run.subtasks.map(\.ending) == [.reported, .stoppedByUser])
    }

    @Test func theCardSaysWhatTheRunUsed() {
        var run = sampleRun()
        #expect(ScreenAgentRunWording.headerText(for: run) == "Screen agent · 2 sub-tasks · 2 of 15 steps · 2 s active · waited 0 s")
        run.subtasks[1].waitedSeconds = 65
        run.subtasks[1].approvalsAsked = 2
        #expect(ScreenAgentRunWording.headerText(for: run) == "Screen agent · 2 sub-tasks · 2 of 15 steps · 2 s active · waited 1 min 5 s · asked 2 times")
        #expect(ScreenAgentRunWording.usageText(for: run.subtasks[1]) == "1 step · 0 s active · waited 1 min 5 s · asked 2 times")
        #expect(ScreenAgentRunWording.timesAskedWords(count: 1) == "asked 1 time")
        #expect(ScreenAgentRunWording.endingWords(for: .outOfSteps, isLive: false) == "Stopped at a limit")
        #expect(ScreenAgentRunWording.compactDuration(seconds: 120) == "2 min")
        #expect(ScreenAgentRunWording.usageText(for: run.subtasks[0]) == "1 step · 2 s active · waited 0 s")
        // An open sub-task is running only while its reply or task is.
        #expect(ScreenAgentRunWording.endingWords(for: nil, isLive: true) == "Running…")
        #expect(ScreenAgentRunWording.endingWords(for: nil, isLive: false) == "Stopped")
        #expect(ScreenAgentRunWording.statusWords(for: "partly_done") == "Partly done")
        #expect(ScreenAgentRunWording.statusWords(for: nil) == nil)
    }

    // MARK: - Sent live by the request's screen work

    @Test func subtaskRecordsAreSentLiveAndClosedOnEsc() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }

        var providersToHandOut = [
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(2) + [reportBack("done", "Settings is open", findings: "Appearance is in the sidebar")]),
            ScriptedLanguageModelProvider(scriptedResponses: clickRounds(3, startingAt: 2) + [reportBack("done", "should never be asked")]),
        ]
        let approvingScreen = FakeComputerUseScreen()
        // The first step showed an approval card.
        approvingScreen.scriptedApprovalWaitSeconds = [0.5]
        var screensToHandOut = [approvingScreen, FakeComputerUseScreen()]
        var progressEvents: [ScreenAgentProgress] = []
        var runsSeenByBackgroundHook: [SavedScreenAgentRun] = []
        final class TaskHolder { var handOverTask: Task<ElfToolOutcome, Error>? }
        let taskHolder = TaskHolder()
        var cancelsOnNextStep = false

        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "turn on dark mode",
            prepareScreenAgent: { _ in
                .success(ScreenWorkForTurn.ScreenAgentSetup(
                    languageModelProvider: providersToHandOut.removeFirst(),
                    screen: screensToHandOut.removeFirst(),
                    firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
                    modelName: "Claude · claude-opus-5-5"
                ))
            },
            onScreenAgentProgress: { progress in
                progressEvents.append(progress)
                // Esc right after the second sub-task's first step.
                if cancelsOnNextStep, case .stepPerformed = progress {
                    taskHolder.handOverTask?.cancel()
                }
            }
        )
        screenWork.onRunChanged = { changedRun in runsSeenByBackgroundHook.append(changedRun) }

        _ = try await HandToScreenAgentTool(screenWork: screenWork).run(
            argumentsJSON: #"{"task":"open Settings","context":"it's in the Apple menu","done_when":"the Settings window is open"}"#,
            context: toolContext
        )

        let runsSent = progressEvents.compactMap { progress -> SavedScreenAgentRun? in
            if case let .runChanged(run) = progress { return run }
            return nil
        }
        let stepsSent = progressEvents.compactMap { progress -> String? in
            if case let .stepPerformed(stepDescription) = progress { return stepDescription }
            return nil
        }
        #expect(stepsSent.count == 2)
        // Sent when it started (open, no steps), after each step, and when it finished.
        #expect(runsSent.count == 4)
        let startedRun = try #require(runsSent.first)
        #expect(startedRun.stepsAllowed == 15)
        #expect(startedRun.activeSecondsAllowed == screenWork.requestBudget.activeSecondsAllowed)
        #expect(startedRun.waitSecondsAllowed == ComputerUseRunLimits.maximumTotalWaitInSeconds)
        let startedSubtask = try #require(startedRun.subtasks.first)
        #expect(startedSubtask.ending == nil)
        #expect(startedSubtask.steps.isEmpty)
        #expect(startedSubtask.task == "open Settings")
        #expect(startedSubtask.contextFromElf == "it's in the Apple menu")
        #expect(startedSubtask.doneWhen == "the Settings window is open")
        #expect(startedSubtask.modelName == "Claude · claude-opus-5-5")
        #expect(runsSent[1].subtasks.first?.steps.count == 1)
        #expect(runsSent[2].subtasks.first?.steps.count == 2)
        let finishedSubtask = try #require(runsSent.last?.subtasks.first)
        #expect(finishedSubtask.ending == .reported)
        #expect(finishedSubtask.status == "done")
        #expect(finishedSubtask.update == "Settings is open")
        #expect(finishedSubtask.findings == "Appearance is in the sidebar")
        #expect(finishedSubtask.steps == stepsSent)
        #expect(finishedSubtask.stepsTaken == 2)
        #expect(finishedSubtask.approvalsAsked == 1)
        #expect(finishedSubtask.finishedAt != nil)
        // Every run sent is the same run.
        #expect(Set(runsSent.map(\.id)).count == 1)
        #expect(runsSeenByBackgroundHook == runsSent)

        // The second sub-task: the user presses Esc after its first step.
        progressEvents = []
        cancelsOnNextStep = true
        taskHolder.handOverTask = Task { @MainActor in
            try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: #"{"task":"turn on dark mode"}"#, context: toolContext)
        }
        let stoppedResult = await taskHolder.handOverTask!.result
        #expect(throws: CancellationError.self) { try stoppedResult.get() }

        let stoppedRun = try #require(screenWork.savedRun)
        #expect(stoppedRun.subtasks.count == 2)
        let stoppedSubtask = stoppedRun.subtasks[1]
        #expect(stoppedSubtask.ending == .stoppedByUser)
        #expect(stoppedSubtask.finishedAt != nil)
        #expect(stoppedSubtask.steps.count == 1)
        // Its numbers are its own, not the request's; the round Esc ended
        // still counts, beside the step it listed.
        #expect(stoppedSubtask.stepsTaken == 1)
        #expect(stoppedSubtask.approvalsAsked == 0)
        #expect(stoppedRun.subtasks[0].stepsTaken == 2)
        // The closed record went out before the error did.
        guard case let .runChanged(lastRunSent) = progressEvents.last else {
            Issue.record("the last thing sent should be the closed run")
            return
        }
        #expect(lastRunSent == stoppedRun)
    }

    @Test func recordedStepsNameTheRoleAppAndSiteWhileTheReportKeepsItsShortLines() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let receiptScreen = FakeComputerUseScreen()
        receiptScreen.receiptsToReturn = [
            ComputerUseStepReceipt(actionDescription: "click “Appearance”", targetRoleName: "button", applicationName: "System Settings"),
            ComputerUseStepReceipt(actionDescription: "click “Dark”", targetRoleName: "radio button", applicationName: "System Settings", webPageHost: "example.com"),
        ]
        var stepsSentLive: [String] = []
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "turn on dark mode",
            prepareScreenAgent: { _ in
                .success(ScreenWorkForTurn.ScreenAgentSetup(
                    languageModelProvider: ScriptedLanguageModelProvider(scriptedResponses: self.clickRounds(2) + [self.reportBack("done", "dark mode is on")]),
                    screen: receiptScreen,
                    firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
                ))
            },
            onScreenAgentProgress: { progress in
                if case let .stepPerformed(stepDescription) = progress { stepsSentLive.append(stepDescription) }
            }
        )
        _ = try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: #"{"task":"turn on dark mode"}"#, context: toolContext)

        let recordedSubtask = try #require(screenWork.savedRun?.subtasks.first)
        #expect(recordedSubtask.steps == [
            "click “Appearance” (button) in System Settings",
            "click “Dark” (radio button) in System Settings (example.com)",
        ])
        // The Elf's report and the reply's step list keep the short ones.
        #expect(screenWork.performedStepDescriptions == ["click “Appearance”", "click “Dark”"])
        #expect(stepsSentLive == screenWork.performedStepDescriptions)
        #expect(recordedSubtask.stepsTaken == 2)
    }

    @Test func aSubtaskThatCannotStartLeavesNoRecord() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        var progressEvents: [ScreenAgentProgress] = []
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "turn on dark mode",
            prepareScreenAgent: { _ in .failure(ScreenWorkUnavailable(reasonForElf: "no screen")) },
            onScreenAgentProgress: { progressEvents.append($0) }
        )
        _ = try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: #"{"task":"open Settings"}"#, context: toolContext)
        #expect(progressEvents.isEmpty)
        #expect(screenWork.savedRun == nil)
    }

    // MARK: - The reply keeps it

    @Test func anOpenRecordIsClosedWhenTheExchangeIsInterrupted() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)

        func savedReply(_ recordedExchange: TextChatViewModel.RecordedExchange) throws -> StoredChatMessage {
            let savedConversation = try #require(chatConversationStore.conversation(withIdentifier: recordedExchange.conversationIdentifier))
            return try #require(savedConversation.messages.first { $0.id == recordedExchange.assistantMessageIdentifier })
        }

        // Saved to disk as it changes, so quitting keeps it.
        let stoppedExchange = textChatViewModel.beginExchange(userText: "turn on dark mode", inputSource: .typed)
        textChatViewModel.recordScreenAgentRun(sampleRun(), for: stoppedExchange)
        #expect(try savedReply(stoppedExchange).screenAgentRun == sampleRun())
        #expect(try savedReply(stoppedExchange).screenAgentRun?.hasOpenSubtask == true)
        // The same run again replaces it, not adds to it.
        var advancedRun = sampleRun()
        advancedRun.subtasks[1].steps.append("click “Dark”")
        textChatViewModel.recordScreenAgentRun(advancedRun, for: stoppedExchange)
        #expect(try savedReply(stoppedExchange).screenAgentRun?.subtasks[1].steps.count == 2)

        // Esc: the open sub-task is closed as stopped.
        textChatViewModel.saveInterruptedExchange(stoppedExchange, rawReplyTextSoFar: "on it")
        let stoppedRun = try #require(try savedReply(stoppedExchange).screenAgentRun)
        #expect(stoppedRun.subtasks.map(\.ending) == [.reported, .stoppedByUser])
        #expect(stoppedRun.subtasks[1].finishedAt != nil)

        // Cut short for another reason (the ChatGPT plan's fallback): interrupted.
        let switchedExchange = textChatViewModel.beginExchange(userText: "turn on dark mode", inputSource: .typed)
        textChatViewModel.recordScreenAgentRun(sampleRun(), for: switchedExchange)
        textChatViewModel.saveInterruptedExchange(switchedExchange, rawReplyTextSoFar: "on it", wasStoppedByUser: false)
        #expect(try savedReply(switchedExchange).screenAgentRun?.subtasks.map(\.ending) == [.reported, .interrupted])

        // A reply that finishes with something still open closes it too.
        let completedExchange = textChatViewModel.beginExchange(userText: "turn on dark mode", inputSource: .typed)
        textChatViewModel.recordScreenAgentRun(sampleRun(), for: completedExchange)
        textChatViewModel.completeExchange(completedExchange, with: CompanionTurnPipeline.TurnResult(
            spokenText: "it's on.",
            consentCardIsPending: false,
            originalScreenshotJPEGData: nil,
            shownUserInk: nil,
            shownScreenGuidance: nil,
            shownNotepad: nil
        ))
        #expect(try savedReply(completedExchange).screenAgentRun?.subtasks.map(\.ending) == [.reported, .interrupted])

        // And a reply that failed.
        let failedExchange = textChatViewModel.beginExchange(userText: "turn on dark mode", inputSource: .typed)
        textChatViewModel.recordScreenAgentRun(sampleRun(), for: failedExchange)
        textChatViewModel.failExchange(failedExchange, with: URLError(.badServerResponse))
        #expect(try savedReply(failedExchange).screenAgentRun?.hasOpenSubtask == false)
    }

    @Test func aStepIsWrittenWithTheRecordChangeThatFollowsIt() throws {
        let isolatedChatStorage = IsolatedChatStorage()
        defer { isolatedChatStorage.removeEverything() }
        let chatConversationStore = isolatedChatStorage.makeStore()
        chatConversationStore.setSavingChatsEnabled(true)
        let textChatViewModel = TextChatViewModel(companionManager: CompanionManager.shared, chatConversationStore: chatConversationStore)
        let recordedExchange = textChatViewModel.beginExchange(userText: "turn on dark mode", inputSource: .typed)
        func savedReply() throws -> StoredChatMessage {
            let savedConversation = try #require(chatConversationStore.conversation(withIdentifier: recordedExchange.conversationIdentifier))
            return try #require(savedConversation.messages.first { $0.id == recordedExchange.assistantMessageIdentifier })
        }
        func replyInTheOpenChat() throws -> StoredChatMessage {
            try #require(textChatViewModel.activeConversation.messages.first { $0.id == recordedExchange.assistantMessageIdentifier })
        }

        // The step shows at once, but isn't written on its own…
        textChatViewModel.recordScreenAgentProgress(.stepPerformed("click “Appearance”"), for: recordedExchange)
        #expect(try replyInTheOpenChat().screenSteps == ["click “Appearance”"])
        #expect(try savedReply().screenSteps.isEmpty)
        // …the record's change that follows it writes both.
        textChatViewModel.recordScreenAgentProgress(.runChanged(sampleRun()), for: recordedExchange)
        #expect(try savedReply().screenSteps == ["click “Appearance”"])
        #expect(try savedReply().screenAgentRun == sampleRun())

        // Esc right after a step: the interrupted reply keeps it.
        textChatViewModel.recordScreenAgentProgress(.stepPerformed("click “Dark”"), for: recordedExchange)
        textChatViewModel.saveInterruptedExchange(recordedExchange, rawReplyTextSoFar: "on it")
        #expect(try savedReply().screenSteps == ["click “Appearance”", "click “Dark”"])
    }

    @Test func exportDropsTheRunRecord() throws {
        var conversation = ChatConversation()
        let exchangeIdentifiers = conversation.appendExchange(userText: "turn on dark mode", inputSource: .typed)
        conversation.messages[1].text = "it's on."
        conversation.recordScreenAgentRun(sampleRun(withOpenSubtask: false), assistantMessageIdentifier: exchangeIdentifiers.assistantMessageIdentifier)
        conversation.messages[1].screenSteps = ["click “Appearance”", "click “Dark”"]
        #expect(conversation.messages[1].screenAgentRun != nil)
        let exportedConversation = try #require(ElfExporter.conversationWithOnlyExchanges(of: ElfManager.mainElfIdentifier, from: conversation))
        #expect(exportedConversation.messages.count == 2)
        #expect(exportedConversation.messages.allSatisfy { $0.screenAgentRun == nil })
        // The steps listed under the reply go with it.
        #expect(exportedConversation.messages.allSatisfy { $0.screenSteps.isEmpty })
        #expect(exportedConversation.messages[1].text == "it's on.")
    }

    // MARK: - Background tasks keep theirs

    @Test func screenAgentRunsDecodeWithDefaultsAndSurviveALiveUpdateThenFinish() throws {
        let jsonDecoder = JSONDecoder()
        // Tasks saved before the record existed.
        let legacyTaskJSON = #"{"id":"6B1C5A3E-0000-4000-8000-000000000010","elfIdentifier":"juniper","instruction":"export my budget","status":"done"}"#
        #expect(try jsonDecoder.decode(ElfTask.self, from: Data(legacyTaskJSON.utf8)).screenAgentRuns.isEmpty)
        // A damaged record never makes the task unreadable.
        let damagedTaskJSON = #"{"id":"6B1C5A3E-0000-4000-8000-000000000011","elfIdentifier":"juniper","instruction":"export my budget","status":"done","screenAgentRuns":[{"subtasks":"x"}]}"#
        let damagedTask = try jsonDecoder.decode(ElfTask.self, from: Data(damagedTaskJSON.utf8))
        #expect(damagedTask.screenAgentRuns.isEmpty)
        #expect(damagedTask.instruction == "export my budget")

        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let taskStore = ElfTaskStore(home: home)
        var elfTask = ElfTask(elfIdentifier: "juniper", instruction: "export my budget")
        try elfTask.move(to: .running)

        // Live: the open run is saved, then replaced by the same run, finished.
        let liveRun = sampleRun()
        elfTask.recordScreenAgentRun(liveRun)
        try taskStore.save(elfTask)
        #expect(taskStore.tasks().first?.screenAgentRuns == [liveRun])
        var finishedRun = liveRun
        finishedRun.subtasks[1].ending = .reported
        finishedRun.subtasks[1].status = "done"
        elfTask.recordScreenAgentRun(finishedRun)
        // A second run (a later screen grant) is added after it.
        let secondRun = SavedScreenAgentRun(stepsAllowed: 15, activeSecondsAllowed: 180, waitSecondsAllowed: 1_800, startedAt: Date(), subtasks: [])
        elfTask.recordScreenAgentRun(secondRun)
        try taskStore.save(elfTask)
        let reloadedTask = try #require(taskStore.tasks().first)
        #expect(reloadedTask.screenAgentRuns == [finishedRun, secondRun])

        // Quit while running: the requeued task's open records read as interrupted.
        var interruptedTask = ElfTask(elfIdentifier: "juniper", instruction: "tidy my downloads")
        try interruptedTask.move(to: .running)
        interruptedTask.recordScreenAgentRun(sampleRun())
        try taskStore.save(interruptedTask)
        let requeuedTasks = try taskStore.requeueInterruptedTasks()
        let requeuedTask = try #require(requeuedTasks.first { $0.id == interruptedTask.id })
        #expect(requeuedTask.screenAgentRuns.first?.subtasks.map(\.ending) == [.reported, .interrupted])
    }

    // MARK: - Tokens, cost and dropped reasoning

    private func pricedClickRound(
        _ index: Int,
        usage roundUsage: LanguageModelUsage,
        costInDollars: Double?,
        droppedThinkingPaths: [String] = []
    ) -> LanguageModelResponse {
        var round = ScriptedLanguageModelProvider.toolCalls([clickCall("click-\(index)", x: 60 + index * 40)])
        round.usage = roundUsage
        round.pricedRequest = costInDollars.map { LanguageModelRequestPricing(costInDollars: $0, source: .priceList) }
        round.droppedThinkingBlocks = droppedThinkingPaths.map { droppedThinkingPath in
            LanguageModelDroppedThinkingBlock(messagePath: droppedThinkingPath, reason: LanguageModelDroppedThinkingBlock.changedHistoryReason)
        }
        return round
    }

    @Test func aSubtaskAddsUpItsRoundsUsage() async throws {
        let (toolContext, home) = try makeToolContext()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        var reportRound = reportBack("done", "dark mode is on")
        reportRound.usage = LanguageModelUsage(inputTokens: 50, outputTokens: 20, cacheReadInputTokens: 3_000, cacheCreationInputTokens: 0)
        // An unpriced round adds tokens but no dollars.
        reportRound.pricedRequest = nil
        // The same blocks dropped again: this round lost nothing new.
        reportRound.droppedThinkingBlocks = ["messages.1.content.0", "messages.3.content.0"].map { droppedThinkingPath in
            LanguageModelDroppedThinkingBlock(messagePath: droppedThinkingPath, reason: LanguageModelDroppedThinkingBlock.changedHistoryReason)
        }
        let scriptedRounds = [
            pricedClickRound(0, usage: LanguageModelUsage(inputTokens: 100, outputTokens: 40, cacheReadInputTokens: 0, cacheCreationInputTokens: 2_000), costInDollars: 0.01),
            // Claude drops a stale block again on every later request: a
            // round counts only when it lost a block no earlier round had.
            pricedClickRound(1, usage: LanguageModelUsage(inputTokens: 80, outputTokens: 30, cacheReadInputTokens: 2_000, cacheCreationInputTokens: 500), costInDollars: 0.02,
                             droppedThinkingPaths: ["messages.1.content.0"]),
            pricedClickRound(2, usage: LanguageModelUsage(inputTokens: 60, outputTokens: 10, cacheReadInputTokens: 2_500, cacheCreationInputTokens: 0), costInDollars: 0.03,
                             droppedThinkingPaths: ["messages.1.content.0", "messages.3.content.0"]),
            reportRound,
        ]
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: 15,
            userWords: "turn on dark mode",
            prepareScreenAgent: { _ in
                .success(ScreenWorkForTurn.ScreenAgentSetup(
                    languageModelProvider: ScriptedLanguageModelProvider(scriptedResponses: scriptedRounds),
                    screen: FakeComputerUseScreen(),
                    firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil))
                ))
            }
        )
        _ = try await HandToScreenAgentTool(screenWork: screenWork).run(argumentsJSON: #"{"task":"turn on dark mode"}"#, context: toolContext)

        let usageTotals = try #require(screenWork.savedRun?.subtasks.first?.usageTotals)
        #expect(usageTotals.inputTokens == 290)
        #expect(usageTotals.outputTokens == 100)
        #expect(usageTotals.cacheReadInputTokens == 7_500)
        #expect(usageTotals.cacheCreationInputTokens == 2_500)
        #expect(abs((usageTotals.estimatedCostInDollars ?? 0) - 0.06) < 0.000_001)
        #expect(usageTotals.roundsThatLostEarlierThinking == 2)
    }

    @Test func cacheReadShareIsCachedOverAllInput() {
        let usageTotals = ScreenAgentUsageTotals(
            inputTokens: 100,
            outputTokens: 999,
            cacheReadInputTokens: 600,
            cacheCreationInputTokens: 300,
            estimatedCostInDollars: nil,
            roundsThatLostEarlierThinking: 0
        )
        #expect(abs(usageTotals.cacheReadShare - 0.6) < 0.000_001)
        #expect(ScreenAgentUsageTotals().cacheReadShare == 0)
    }

    @Test func aRecordSavedBeforeThisChangeStillDecodes() throws {
        let olderSubtaskJSON = #"{"id":"6B1C5A3E-0000-4000-8000-0000000000BB","task":"open Settings","stepsTaken":2}"#
        let olderSubtask = try JSONDecoder().decode(SavedScreenAgentSubtask.self, from: Data(olderSubtaskJSON.utf8))
        #expect(olderSubtask.usageTotals == nil)
        #expect(olderSubtask.stepsTaken == 2)

        let olderTraceJSON = #"{"id":"6B1C5A3E-0000-4000-8000-0000000000CC","elfName":"Juniper","steps":[]}"#
        let olderTrace = try JSONDecoder().decode(ComputerUseRunTrace.self, from: Data(olderTraceJSON.utf8))
        #expect(olderTrace.usageTotals == nil)

        // Totals survive a round trip.
        var subtaskWithTotals = olderSubtask
        subtaskWithTotals.usageTotals = ScreenAgentUsageTotals(
            inputTokens: 1, outputTokens: 2, cacheReadInputTokens: 3, cacheCreationInputTokens: 4,
            estimatedCostInDollars: 0.5, roundsThatLostEarlierThinking: 1
        )
        let reencodedSubtask = try JSONDecoder().decode(SavedScreenAgentSubtask.self, from: JSONEncoder().encode(subtaskWithTotals))
        #expect(reencodedSubtask.usageTotals == subtaskWithTotals.usageTotals)
    }

    @Test func theCardSaysWhenReasoningWasDropped() {
        var subtask = sampleRun().subtasks[0]
        subtask.usageTotals = ScreenAgentUsageTotals(
            inputTokens: 1_000, outputTokens: 500, cacheReadInputTokens: 8_000, cacheCreationInputTokens: 1_000,
            estimatedCostInDollars: 0.123, roundsThatLostEarlierThinking: 2
        )
        let usageText = ScreenAgentRunWording.usageText(for: subtask)
        #expect(usageText.contains("10.5k tokens"))
        #expect(usageText.contains("80% from cache"))
        #expect(usageText.contains("$0.12"))
        #expect(usageText.contains("lost earlier reasoning in 2 rounds"))

        subtask.usageTotals?.roundsThatLostEarlierThinking = 1
        #expect(ScreenAgentRunWording.usageText(for: subtask).contains("lost earlier reasoning in 1 round"))
        // A clean run says nothing about reasoning; a record without totals says nothing about tokens.
        subtask.usageTotals?.roundsThatLostEarlierThinking = 0
        #expect(!ScreenAgentRunWording.usageText(for: subtask).contains("reasoning"))
        subtask.usageTotals = nil
        #expect(ScreenAgentRunWording.usageText(for: subtask) == "1 step · 2 s active · waited 0 s")
        // A model that reported no usage (one on this Mac): no token or cache words.
        subtask.usageTotals = ScreenAgentUsageTotals()
        #expect(ScreenAgentRunWording.usageText(for: subtask) == "1 step · 2 s active · waited 0 s")
    }
}
