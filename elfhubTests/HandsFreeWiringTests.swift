//
//  HandsFreeWiringTests.swift
//  elfhubTests
//
//  What CompanionManager decides around hands-free, as pure decisions (the
//  shared CompanionManager and the real microphone are never touched): a
//  hands-free sentence's words authorize no consequential screen step, so the
//  card always shows and only a key or a click answers it.
//

import CoreGraphics
import Foundation
import Testing
@testable import elfhub

@MainActor
struct HandsFreeWiringTests {

    private func sendButtonClick(consentWords: String) -> ScreenActionConsentDecision {
        ConsentPolicy.evaluate(ScreenActionConsentContext(
            action: .click(screenshotPixel: CGPoint(x: 10, y: 10), label: "send button", screenNumber: nil),
            targetElementFacts: AccessibilityElementFacts(
                frameInCoreGraphicsGlobalCoordinates: CGRect(x: 100, y: 100, width: 80, height: 24),
                role: "AXButton",
                subrole: nil,
                title: "Send",
                isSecureTextField: false,
                isDefaultButton: false,
                owningApplicationBundleIdentifier: "com.example.app"
            ),
            frontmostApplicationBundleIdentifier: "com.example.app",
            isTargetApplicationPrivacyBlocked: false,
            userUtterance: consentWords
        ))
    }

    // MARK: Consent

    @Test func aHandsFreeSentenceAuthorizesNoConsequentialStep() {
        let spokenWords = "send it to Sam and delete those drafts"
        let pushToTalkConsentWords = CompanionTurnPipeline.userWordsForScreenConsent(
            usersOwnWords: spokenWords, userWordsMayAuthorizeScreenEffects: true
        )
        let handsFreeConsentWords = CompanionTurnPipeline.userWordsForScreenConsent(
            usersOwnWords: spokenWords, userWordsMayAuthorizeScreenEffects: false
        )
        #expect(pushToTalkConsentWords == spokenWords)
        #expect(handsFreeConsentWords.isEmpty)
        #expect(ConsentPolicy.authorizedEffects(fromUserUtterance: handsFreeConsentWords).isEmpty)
        // Held-key words that name the effect let a Send click through with a
        // preview; the same words heard hands-free always bring the card.
        #expect(sendButtonClick(consentWords: pushToTalkConsentWords) == .proceedWithPreview)
        guard case .requiresExplicitConfirmation = sendButtonClick(consentWords: handsFreeConsentWords) else {
            Issue.record("a hands-free sentence must bring the card")
            return
        }
    }

    @Test func aHandsFreeSentenceNeverGoesToTheScreenAgentThroughAPressesFlag() {
        // The flag belongs to a push-to-talk press that spoke to the run.
        #expect(!CompanionManager.transcriptGoesToTheScreenAgent(takeAddressesTheScreenAgent: true, cameFromHandsFree: true))
        #expect(CompanionManager.transcriptGoesToTheScreenAgent(takeAddressesTheScreenAgent: true, cameFromHandsFree: false))
        #expect(!CompanionManager.transcriptGoesToTheScreenAgent(takeAddressesTheScreenAgent: false, cameFromHandsFree: false))
    }

    @Test func aTakeThatEndedLeavesNoFlagForALaterSentence() {
        // A take that spoke to the run and ended with no words leaves nothing
        // behind that would send the next words there.
        #expect(!CompanionManager.takeStillAddressesTheScreenAgent(takeAddressesTheScreenAgent: true, isDictationInProgress: false))
        #expect(CompanionManager.takeStillAddressesTheScreenAgent(takeAddressesTheScreenAgent: true, isDictationInProgress: true))
        #expect(!CompanionManager.takeStillAddressesTheScreenAgent(takeAddressesTheScreenAgent: false, isDictationInProgress: true))
    }

    @Test func refusingToAnswerAnApprovalCardKeepsItsWaitingLineUp() {
        guard case let .effectApprovalWaiting(summary) = CompanionManager.handsFreeRefusalEvent(
            for: .refuseToAnswerTheApprovalCard, pushToTalkShortcutText: "Control + Option"
        ) else {
            Issue.record("the approval card's refusal must keep its waiting line up")
            return
        }
        #expect(summary == ElfEffectApprovalGate.spokenAnswerRefusalHint)
        guard case let .hintRequested(hintText) = CompanionManager.handsFreeRefusalEvent(
            for: .refuseToAnswerTheCard, pushToTalkShortcutText: "Control + Option"
        ) else {
            Issue.record("the consent card's refusal says how to answer it")
            return
        }
        #expect(hintText == "Answer the card with Control + Option held, or click it.")
        #expect(CompanionManager.handsFreeRefusalEvent(for: .takeAsATurn, pushToTalkShortcutText: "Fn") == nil)
        #expect(CompanionManager.handsFreeRefusalEvent(for: .drop, pushToTalkShortcutText: "Fn") == nil)
    }

    @Test func aHandsFreeSentenceIsNeverAnsweredAsTheCard() {
        #expect(CompanionManager.handsFreeTranscriptHandling(transcript: "yes, send it", isHandsFreeOn: true, hasPendingConsent: true)
            == .refuseToAnswerTheCard)
        #expect(CompanionManager.handsFreeTranscriptHandling(transcript: "what's this?", isHandsFreeOn: true, hasPendingConsent: false)
            == .takeAsATurn)
    }

    /// An approval card (a terminal line, a calendar change) waits for a
    /// click or typed answer: a hands-free sentence neither answers it — not
    /// even "yes, run" — nor starts a turn that would stop the turn waiting on it.
    @Test func aHandsFreeSentenceNeitherAnswersAnApprovalCardNorStopsItsTurn() {
        #expect(CompanionManager.handsFreeTranscriptHandling(
            transcript: "yes, run",
            isHandsFreeOn: true,
            hasPendingConsent: false,
            hasWaitingApprovalCard: true
        ) == .refuseToAnswerTheApprovalCard)
        #expect(CompanionManager.handsFreeTranscriptHandling(
            transcript: "",
            isHandsFreeOn: true,
            hasPendingConsent: false,
            hasWaitingApprovalCard: true
        ) == .drop)
    }

    @Test func wordsThatArriveAfterTheModeEndedMakeNoTurn() {
        #expect(CompanionManager.handsFreeTranscriptHandling(transcript: "send it", isHandsFreeOn: false, hasPendingConsent: false) == .drop)
    }

    @Test func onlyWordsCancelTheTurnInProgress() {
        // Noise heard as a sentence (no words) mustn't cancel a turn under way.
        #expect(CompanionManager.handsFreeTranscriptHandling(transcript: "  ", isHandsFreeOn: true, hasPendingConsent: false) == .drop)
        #expect(CompanionManager.handsFreeTranscriptHandling(transcript: "", isHandsFreeOn: true, hasPendingConsent: true) == .drop)
    }

    // MARK: Who holds the microphone

    @Test func theMicrophoneGoesBackToHandsFreeOnlyWhenNothingElseNeedsIt() {
        let nothingElse = CompanionManager.HandsFreeMicrophoneClaims()
        #expect(!CompanionManager.handsFreeMicrophoneIsNeededElsewhere(nothingElse))
        var pushToTalkTake = nothingElse
        pushToTalkTake.isAnotherVoiceTakeActive = true
        #expect(CompanionManager.handsFreeMicrophoneIsNeededElsewhere(pushToTalkTake))
        var dictateTake = nothingElse
        dictateTake.isDictateTakeActive = true
        #expect(CompanionManager.handsFreeMicrophoneIsNeededElsewhere(dictateTake))
        var runOnTheScreen = nothingElse
        runOnTheScreen.isComputerUseRunActive = true
        #expect(CompanionManager.handsFreeMicrophoneIsNeededElsewhere(runOnTheScreen))
        // The key is down and push-to-talk is still starting: its own
        // microphone is about to open, so hands-free mustn't reopen in between.
        var pushToTalkStarting = nothingElse
        pushToTalkStarting.isPushToTalkStartPending = true
        #expect(CompanionManager.handsFreeMicrophoneIsNeededElsewhere(pushToTalkStarting))
    }

    @Test func aSpendLimitStopSaysHandsFreeEndedAndWhichLimit() {
        let noticeLine = "OpenAI is at its monthly spend limit. Raise it in Usage and limits."
        let handsFreeEnding = HandsFreeEndReason.spendLimit(refusalText: "OpenAI is at its monthly spend limit.")
        let lineWithHandsFree = CompanionManager.pillLineAfterSpendLimitStop(noticePillText: noticeLine, handsFreeEnding: handsFreeEnding)
        #expect(lineWithHandsFree == handsFreeEnding.pillText)
        #expect(lineWithHandsFree.contains("OpenAI is at its monthly spend limit"))
        #expect(CompanionManager.pillLineAfterSpendLimitStop(noticePillText: noticeLine, handsFreeEnding: nil) == noticeLine)
    }

    // MARK: The microphone's ring (the audio thread allocates nothing)

    private func write(_ samples: [Float], into audioRing: HandsFreeAudioRing) -> Bool {
        samples.withUnsafeBufferPointer { samplePointer in
            audioRing.write(samplePointer.baseAddress!, count: samples.count)
        }
    }

    @Test func theRingHandsOverEveryChunkInOrder() {
        let audioRing = HandsFreeAudioRing(sampleCapacity: 10, chunkCapacity: 4)
        #expect(write([1, 2, 3], into: audioRing))
        #expect(write([4, 5], into: audioRing))
        #expect(audioRing.drainChunks() == [[1, 2, 3], [4, 5]])
        #expect(audioRing.drainChunks().isEmpty)
        // Round the end of its storage and back.
        #expect(write([6, 7, 8, 9], into: audioRing))
        #expect(write([10, 11, 12, 13], into: audioRing))
        #expect(audioRing.drainChunks() == [[6, 7, 8, 9], [10, 11, 12, 13]])
    }

    @Test func aFullRingDropsWholeChunksAndCountsThem() {
        let audioRing = HandsFreeAudioRing(sampleCapacity: 6, chunkCapacity: 2)
        #expect(write([1, 2, 3], into: audioRing))
        #expect(write([4, 5, 6], into: audioRing))
        #expect(!write([7], into: audioRing))
        #expect(audioRing.droppedChunkCount == 1)
        #expect(audioRing.drainChunks() == [[1, 2, 3], [4, 5, 6]])
        // A chunk larger than the whole ring is dropped too, never cut.
        #expect(!write([Float](repeating: 1, count: 7), into: audioRing))
        #expect(audioRing.drainChunks().isEmpty)
    }

    @Test func losingTheOverlayEndsTheMode() {
        // No overlay, no pill to show the mode on.
        #expect(CompanionManager.handsFreeEndingForOverlay(shouldMountOverlay: false, isOverlayMounted: true) == .indicatorUnavailable)
        #expect(CompanionManager.handsFreeEndingForOverlay(shouldMountOverlay: true, isOverlayMounted: true) == nil)
        #expect(CompanionManager.handsFreeEndingForOverlay(shouldMountOverlay: true, isOverlayMounted: false) == nil)
        // Never mounted: the mode can't have started (it needs the overlay), so nothing to end.
        #expect(CompanionManager.handsFreeEndingForOverlay(shouldMountOverlay: false, isOverlayMounted: false) == nil)
    }

    @Test func aHandsFreeTurnsToolsKnowItsWordsAuthorizeNothing() {
        let elfsDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elfs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: elfsDirectory) }
        let elfManager = ElfManager(elfsDirectory: elfsDirectory, deletedFolderDisposal: .removePermanently)
        func toolContext(userWordsMayAuthorizeScreenEffects: Bool) -> ElfToolContext {
            CompanionTurnPipeline.turnToolContext(
                elf: elfManager.mainElf,
                conversationIdentifier: nil,
                userText: "yes, go ahead",
                promptReadTextInfluence: [],
                chatHasReadOutsideContent: false,
                userWordsMayAuthorizeScreenEffects: userWordsMayAuthorizeScreenEffects,
                turnEffectLedger: ElfTurnEffectLedger()
            )
        }
        #expect(!toolContext(userWordsMayAuthorizeScreenEffects: false).userWordsMayAuthorizeScreenEffects)
        #expect(toolContext(userWordsMayAuthorizeScreenEffects: true).userWordsMayAuthorizeScreenEffects)
    }

    @Test func aHandsFreeTurnIsNeverHandedToABackgroundTask() {
        // A task's worker would take its instruction as the user's words for consent.
        #expect(!CompanionManager.mayHandSpokenTurnToABackgroundTask(cameFromHandsFree: true))
        #expect(CompanionManager.mayHandSpokenTurnToABackgroundTask(cameFromHandsFree: false))
    }
}
