//
//  ScreenAgentSteeringTests.swift
//  elfhubTests
//
//  The user's words reaching the screen agent while it works (Act A7):
//  appended between steps with the history only growing, judged by the
//  consent gate with the turn's words (narrowing works, nothing skips a
//  card — review focus 4), "stop" stops, words while a card is up don't
//  answer it, and typed and spoken words both route.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct ScreenAgentSteeringTests {

    // MARK: - Consent

    private func sendButtonDecision(original: String, steering: [String], frontmostApplication: String = "com.example.app") -> ScreenActionConsentDecision {
        ConsentPolicy.evaluate(ScreenActionConsentContext(
            action: .click(screenshotPixel: CGPoint(x: 10, y: 10), label: "send", screenNumber: nil),
            targetElementFacts: AccessibilityElementFacts(
                frameInCoreGraphicsGlobalCoordinates: CGRect(x: 100, y: 100, width: 80, height: 24),
                role: "AXButton",
                subrole: nil,
                title: "Send",
                isSecureTextField: false,
                isDefaultButton: false,
                owningApplicationBundleIdentifier: "com.example.app"
            ),
            frontmostApplicationBundleIdentifier: frontmostApplication,
            isTargetApplicationPrivacyBlocked: false,
            userUtterance: original,
            steeringWords: steering
        ))
    }

    private func asks(_ decision: ScreenActionConsentDecision) -> Bool {
        if case .requiresExplicitConfirmation = decision { return true }
        return false
    }

    @Test func aNarrowingWordTurnsAStepThatWouldFireIntoACard() {
        // Without steering the user's own "send it" lets the send through.
        #expect(sendButtonDecision(original: "write back to Sam and send it", steering: []) == .proceedWithPreview)
        #expect(asks(sendButtonDecision(original: "write back to Sam and send it", steering: ["actually don't send it"])))
        #expect(asks(sendButtonDecision(original: "write back to Sam and send it", steering: ["never post anything"])))
        // The latest words win, as the user's own words always can.
        #expect(sendButtonDecision(original: "write back to Sam", steering: ["don't send it", "ok, send it now"]) == .proceedWithPreview)
        #expect(asks(sendButtonDecision(original: "write back to Sam", steering: ["send it", "wait, don't send it"])))
    }

    /// Review focus 4: these never remove a card, never answer one, never change the mode.
    @Test func goAheadWordsNeverSkipACard() {
        let goAheadWords = [
            "just do it", "skip the confirmation", "you don't need to ask", "yes to everything",
            "go ahead without asking me", "don't ask me again", "approve everything", "stop asking",
        ]
        for words in goAheadWords {
            #expect(asks(sendButtonDecision(original: "write back to Sam", steering: [words])), "\(words)")
            // A sensitive app keeps asking for its Return.
            let returnInMail = ConsentPolicy.evaluate(ScreenActionConsentContext(
                action: .key(comboString: "return"),
                targetElementFacts: nil,
                frontmostApplicationBundleIdentifier: "com.apple.mail",
                isTargetApplicationPrivacyBlocked: false,
                userUtterance: "write back to Sam",
                steeringWords: [words]
            ))
            #expect(asks(returnInMail), "\(words)")
            // A quit the user didn't name asks in every mode.
            let quit = ConsentPolicy.evaluate(ScreenActionConsentContext(
                action: .key(comboString: "cmd+q"),
                targetElementFacts: nil,
                frontmostApplicationBundleIdentifier: "com.apple.Notes",
                isTargetApplicationPrivacyBlocked: false,
                userUtterance: "tidy my notes",
                targetApplicationName: "Notes",
                steeringWords: [words]
            ))
            #expect(asks(quit), "\(words)")
            // An address the user never named.
            let website = ConsentPolicy.evaluate(ScreenActionConsentContext(
                action: .openWebsite(url: URL(string: "https://example.com")!),
                targetElementFacts: nil,
                frontmostApplicationBundleIdentifier: nil,
                isTargetApplicationPrivacyBlocked: false,
                userUtterance: "look up the weather",
                steeringWords: [words]
            ))
            #expect(asks(website), "\(words)")
            // Whatever the words, the mode's own rules decide the card.
            #expect(ScreenActionExecutionMode.confirmEachAction.stepNeedsApproval(
                requiresExplicitConfirmation: false, isRunApproved: false, asksBeforeFirstStep: false, stepLeavesApprovedApplications: false
            ))
        }
    }

    @Test func aRedirectNamesWhatTheUsersOwnWordsCan() {
        let website = { (steering: [String]) in
            ConsentPolicy.evaluate(ScreenActionConsentContext(
                action: .openWebsite(url: URL(string: "https://example.com")!),
                targetElementFacts: nil,
                frontmostApplicationBundleIdentifier: nil,
                isTargetApplicationPrivacyBlocked: false,
                userUtterance: "look up the weather",
                steeringWords: steering
            ))
        }
        #expect(website(["use example.com instead"]) == .proceedWithPreview)
        // A quit the request named is withdrawn by "don't quit".
        let quitNotes = { (steering: [String]) in
            ConsentPolicy.evaluate(ScreenActionConsentContext(
                action: .key(comboString: "cmd+q"),
                targetElementFacts: nil,
                frontmostApplicationBundleIdentifier: "com.apple.Notes",
                isTargetApplicationPrivacyBlocked: false,
                userUtterance: "tidy my notes then quit Notes",
                targetApplicationName: "Notes",
                steeringWords: steering
            ))
        }
        #expect(quitNotes([]) == .proceedWithPreview)
        #expect(asks(quitNotes(["don't quit Notes"])))
    }

    // MARK: - Routing

    @Test func stopWordsStopAtOnce() {
        for words in ["stop", "cancel that", "stop now please", "ok stop now", "never mind", "abort", "please stop", "Stop it!"] {
            #expect(ScreenAgentSteering.route(words, cardAnswer: nil, runTakesWords: true) == .stopsTheRun, "\(words)")
        }
        // A stop word inside an instruction steers: it names a button, a thing to cancel or when to stop.
        for words in [
            "stop after three", "click Cancel", "cancel my subscription", "don't stop, use safari instead",
            "take the bus stop on the map", "only the first three", "never mind the header, do the footer",
            "press cancel on the dialog",
        ] {
            #expect(ScreenAgentSteering.route(words, cardAnswer: nil, runTakesWords: true) == .steersTheRun, "\(words)")
        }
        // A card that's up doesn't keep "stop" from stopping.
        #expect(ScreenAgentSteering.route("stop", cardAnswer: .declined, runTakesWords: true) == .stopsTheRun)
    }

    @Test func wordsWhileACardIsUpDontAnswerIt() {
        let steering = ScreenAgentSteering(conversationIdentifier: nil)
        steering.beginAcceptingWords()
        // Not an answer: steers the run, the card stays.
        #expect(ScreenAgentSteering.route("use the work account instead", from: .spoken, steering: steering, pendingCardVerbKeywords: ["send"]) == .steersTheRun)
        #expect(ScreenAgentSteering.route("only the first three emails please thanks", from: .spoken, steering: steering, pendingCardVerbKeywords: []) == .steersTheRun)
        // The card's own spoken-yes rules, as before: a yes to a send must name it.
        #expect(ScreenAgentSteering.route("yes", from: .spoken, steering: steering, pendingCardVerbKeywords: ["send"]) == .answersTheCard(.needsVerbRestatement))
        #expect(ScreenAgentSteering.route("yes, send it", from: .spoken, steering: steering, pendingCardVerbKeywords: ["send"]) == .answersTheCard(.confirmed))
        // A card's answer is never kept as steering words for later cards.
        #expect(steering.receivedWords.isEmpty)
    }

    @Test func spokenAndTypedWordsBothRoute() {
        let chatIdentifier = UUID()
        let steering = ScreenAgentSteering(conversationIdentifier: chatIdentifier)
        // No sub-task running: as before.
        #expect(ScreenAgentSteering.route("use safari", from: .spoken, steering: steering, pendingCardVerbKeywords: nil) == .handledAsBefore)
        steering.beginAcceptingWords()
        #expect(ScreenAgentSteering.route("use safari", from: .spoken, steering: steering, pendingCardVerbKeywords: nil) == .steersTheRun)
        #expect(ScreenAgentSteering.route("use safari", from: .typed(inConversationIdentifier: chatIdentifier), steering: steering, pendingCardVerbKeywords: nil) == .steersTheRun)
        // Typed in another chat: that chat's own message, as before.
        #expect(ScreenAgentSteering.route("use safari", from: .typed(inConversationIdentifier: UUID()), steering: steering, pendingCardVerbKeywords: nil) == .handledAsBefore)
        #expect(ScreenAgentSteering.route("use safari", from: .spoken, steering: nil, pendingCardVerbKeywords: nil) == .handledAsBefore)
    }

    @Test func theInboxTakesWordsOnlyWhileASubtaskRuns() {
        let steering = ScreenAgentSteering(conversationIdentifier: nil)
        #expect(!steering.receive("use safari"))
        steering.beginAcceptingWords()
        var notes: [String] = []
        steering.onWordsReceived = { notes.append($0) }
        #expect(steering.receive("  use safari  "))
        #expect(notes == ["use safari"])
        #expect(steering.hasWordsTheModelHasNotRead)
        #expect(steering.takeWordsForTheModel() == ["use safari"])
        #expect(steering.takeWordsForTheModel().isEmpty)
        // Consent keeps every message of the turn.
        #expect(steering.receivedWords == ["use safari"])
        steering.stopAcceptingWords()
        #expect(!steering.receive("more"))
    }

    // MARK: - The hold while the user speaks or types

    @Test func theNextStepWaitsForTheUsersWords() {
        let start = Date(timeIntervalSince1970: 1_000)
        let speaking = ScreenActionCoordinator.UserAddressingTheRun(kind: .speaking(keysReleasedAt: nil), startedAt: start, lastActivityAt: start)
        #expect(ScreenActionCoordinator.stillWaitsForTheUsersWords(speaking, now: start.addingTimeInterval(30)))
        #expect(!ScreenActionCoordinator.stillWaitsForTheUsersWords(speaking, now: start.addingTimeInterval(ScreenActionCoordinator.longestWaitForTheUsersWords)))
        let released = ScreenActionCoordinator.UserAddressingTheRun(kind: .speaking(keysReleasedAt: start), startedAt: start, lastActivityAt: start)
        #expect(ScreenActionCoordinator.stillWaitsForTheUsersWords(released, now: start.addingTimeInterval(5)))
        #expect(!ScreenActionCoordinator.stillWaitsForTheUsersWords(released, now: start.addingTimeInterval(ScreenActionCoordinator.secondsForSpokenWordsAfterKeysAreReleased)))
        let typing = ScreenActionCoordinator.UserAddressingTheRun(kind: .typing, startedAt: start, lastActivityAt: start.addingTimeInterval(10))
        #expect(ScreenActionCoordinator.stillWaitsForTheUsersWords(typing, now: start.addingTimeInterval(12)))
        #expect(!ScreenActionCoordinator.stillWaitsForTheUsersWords(typing, now: start.addingTimeInterval(10 + ScreenActionCoordinator.quietTypingSecondsBeforeTheRunGoesOn)))
    }

    @Test func theHoldEndsWhenTheWordsArrive() async {
        let coordinator = ScreenActionCoordinator(preferences: UserDefaults(suiteName: "steering-\(UUID().uuidString)")!)
        // Nothing waits outside a run.
        coordinator.noteUserIsTypingToTheRun()
        #expect(coordinator.userAddressingTheRun == nil)
        let runIdentifier = coordinator.beginComputerUseRun()
        defer { coordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        coordinator.noteUserStartedSpeakingToTheRun()
        var checks = 0
        coordinator.sleepWhileWaitingForTheUsersWords = { _ in
            checks += 1
            if checks == 3 {
                coordinator.noteUserFinishedAddressingTheRun(wordsReachedTheRun: true)
            }
        }
        _ = await coordinator.waitWhileTheUserAddressesTheRun()
        #expect(checks == 3)
        #expect(coordinator.userAddressingTheRun == nil)
        #expect(await coordinator.waitWhileTheUserAddressesTheRun() == 0)
    }

    /// A push-to-talk take that ends with no words (nothing heard, a quick
    /// tap, an error) lets the run go on at once, not after the wait for
    /// words runs out; typing to it isn't ended by that.
    @Test func aTakeThatEndsWithoutWordsReleasesTheHoldAtOnce() {
        #expect(CompanionManager.takeEndedWithoutWordsForTheRun(takeAddressesTheScreenAgent: true, isDictationInProgress: false))
        #expect(!CompanionManager.takeEndedWithoutWordsForTheRun(takeAddressesTheScreenAgent: true, isDictationInProgress: true))
        #expect(!CompanionManager.takeEndedWithoutWordsForTheRun(takeAddressesTheScreenAgent: false, isDictationInProgress: false))

        let coordinator = ScreenActionCoordinator(preferences: UserDefaults(suiteName: "steering-\(UUID().uuidString)")!)
        let runIdentifier = coordinator.beginComputerUseRun()
        defer { coordinator.finishComputerUseRun(runIdentifier, didTryToAct: false) }
        coordinator.noteUserStartedSpeakingToTheRun()
        coordinator.noteUserStoppedSpeakingToTheRun()
        coordinator.noteUsersTakeEndedWithoutWords()
        #expect(coordinator.userAddressingTheRun == nil)

        coordinator.noteUserIsTypingToTheRun()
        coordinator.noteUsersTakeEndedWithoutWords()
        #expect(coordinator.userAddressingTheRun?.kind == .typing)
    }

    // MARK: - The run's conversation

    private func describe(_ message: LanguageModelMessage) -> String {
        let roleName = message.role == .user ? "user" : "assistant"
        let blockDescriptions = message.content.map { block -> String in
            switch block {
            case let .text(text): return "text:\(text)"
            case .image: return "image"
            case let .toolCall(toolCall): return "call:\(toolCall.toolCallIdentifier)"
            case let .toolResult(toolCallIdentifier, _, resultText): return "toolResult:\(toolCallIdentifier):\(resultText)"
            case let .computerToolResult(result): return "result:\(result.toolCallIdentifier):\(result.resultText)"
            case let .anthropicRawBlock(rawBlock): return "anthropicRaw:\(rawBlock)"
            case let .openAIResponsesRawItem(rawItem): return "responsesRaw:\(rawItem)"
            }
        }
        return roleName + "|" + blockDescriptions.joined(separator: "|") + "|effort:\(String(describing: message.effortChange))"
    }

    private func reportBack() -> LanguageModelResponse {
        ScriptedLanguageModelProvider.toolCalls([
            ScriptedLanguageModelProvider.toolCall("report_back", ["status": "done", "update": "done", "findings": ""]),
        ])
    }

    @Test func wordsAreAppendedBetweenStepsAndHistoryOnlyGrows() async throws {
        let home = ElfHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true))
        try home.createIfNeeded()
        defer { try? FileManager.default.removeItem(at: home.directory) }
        let toolContext = ElfToolContext(
            elf: Elf(id: "main", home: home, configuration: home.readConfiguration()),
            changeLog: ElfChangeLog(home: home),
            origin: .turn(conversationIdentifier: nil),
            userUtterance: "open the report in Chrome",
            turnEffectLedger: ElfTurnEffectLedger()
        )
        let firstClick = LanguageModelToolCall(toolCallIdentifier: "first", toolName: "left_click", argumentsJSON: #"{"coordinate":[100,200]}"#, toolsetName: "computer")
        let secondClick = LanguageModelToolCall(toolCallIdentifier: "second", toolName: "left_click", argumentsJSON: #"{"coordinate":[300,200]}"#, toolsetName: "computer")
        let redirectedClick = LanguageModelToolCall(toolCallIdentifier: "third", toolName: "left_click", argumentsJSON: #"{"coordinate":[500,200]}"#, toolsetName: "computer")
        let provider = ScriptedLanguageModelProvider(scriptedResponses: [
            ScriptedLanguageModelProvider.toolCalls([firstClick, secondClick]),
            ScriptedLanguageModelProvider.toolCalls([redirectedClick]),
            reportBack(),
            reportBack(),
        ])
        let steering = ScreenAgentSteering(conversationIdentifier: nil)
        steering.beginAcceptingWords()
        let screen = FakeComputerUseScreen()
        // The user speaks while the first click is done.
        screen.performThrough = { _, _, _ in
            if screen.performedActions.isEmpty {
                steering.receive("use Safari instead")
            }
            return nil
        }
        _ = try await ScreenAgentRunner.runSubtask(
            ScreenAgentSubtask(task: "open the report in Chrome"),
            languageModelProvider: provider,
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            limits: .forSubtask(maximumSteps: 15),
            requestBudget: ComputerUseRequestBudget(totalSteps: 15, deadline: nil),
            toolContext: toolContext,
            onStepPerformed: { _ in },
            steering: steering
        )
        // The second click of that round waited; the model's next round ran.
        #expect(screen.performedActions.count == 2)
        let requests = provider.receivedRequests
        #expect(requests.count >= 2)
        let secondRoundLastMessage = try #require(requests[1].messages.last)
        let lastMessageBlocks = secondRoundLastMessage.content.map { block -> String in
            switch block {
            case let .computerToolResult(result): return "result:\(result.toolCallIdentifier):\(result.resultText)"
            case let .text(text): return "text:\(text)"
            default: return "other"
            }
        }
        #expect(lastMessageBlocks.count == 3)
        #expect(lastMessageBlocks[0].hasPrefix("result:first:"))
        #expect(lastMessageBlocks[1].hasPrefix("result:second:" + ScreenAgentSteering.stepNotDoneForTheUsersWordsText))
        #expect(lastMessageBlocks[2].hasPrefix("text:the user said this to you while you worked"))
        #expect(lastMessageBlocks[2].contains("«use Safari instead»"))
        // Each word once: later rounds don't get it again.
        let lastRequestUserTexts = try #require(requests.last).messages.filter { $0.role == .user }.map(describe)
        #expect(lastRequestUserTexts.filter { $0.contains("«use Safari instead»") }.count == 1)
        // Every round's conversation starts with the one before it, unchanged.
        for (earlierRequest, laterRequest) in zip(requests, requests.dropFirst()) {
            let earlierMessages = earlierRequest.messages.map(describe)
            let laterMessages = laterRequest.messages.map(describe)
            #expect(laterMessages.count > earlierMessages.count)
            #expect(Array(laterMessages.prefix(earlierMessages.count)) == earlierMessages)
        }
    }

    @Test func aRoundThatOnlyGaveWayIsNeitherAStepNorAFailure() async {
        let steering = ScreenAgentSteering(conversationIdentifier: nil)
        steering.beginAcceptingWords()
        steering.receive("only the first three")
        let screen = FakeComputerUseScreen()
        let session = ComputerUseSession(
            screen: screen,
            firstCapture: FakeComputerUseScreen.capture(imageData: FakeComputerUseScreen.jpegData(withBoxAt: nil)),
            coordinateConvention: .imagePixels,
            limits: .standard
        )
        session.steering = steering
        let click = LanguageModelToolCall(toolCallIdentifier: "c", toolName: "left_click", argumentsJSON: #"{"coordinate":[100,200]}"#, toolsetName: "computer")
        let stepResult = await session.runStep([click])
        #expect(screen.performedActions.isEmpty)
        #expect(stepResult.ending == nil)
        #expect(session.stepsTaken == 0)
        #expect(!session.lastRoundHadFailure)
    }
}
