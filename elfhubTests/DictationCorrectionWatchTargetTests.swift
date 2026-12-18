//
//  DictationCorrectionWatchTargetTests.swift
//  elfhubTests
//
//  Learn from my corrections watches the field the words went into, not
//  whatever is focused later, and ends on push-to-talk or a screen run.
//  Fakes only: an injected element and field reader, no live Accessibility.
//

import ApplicationServices
import Combine
import Foundation
import Testing
@testable import elfhub

@MainActor
struct DictationCorrectionWatchTargetTests {
    /// Stands in for the two fields of one app; reads are counted per field.
    @MainActor
    final class FakeFields {
        let typedField = AccessibilityElementReference(element: AXUIElementCreateApplication(4_242))
        let otherField = AccessibilityElementReference(element: AXUIElementCreateApplication(4_243))
        var factsReads: [AccessibilityElementReference] = []
        var textReads: [AccessibilityElementReference] = []
        /// Reads of the typed field that answer before it can't be read.
        var readableReadsOfTypedField = 2

        func access(parkBetweenPolls: Bool = false) -> DictationCorrectionFieldAccess {
            DictationCorrectionFieldAccess(
                frontmostProcessIdentifier: { 42 },
                readElementFacts: { [unowned self] elementReference in
                    factsReads.append(elementReference)
                    return Self.plainTextAreaFacts
                },
                readFieldText: { [unowned self] elementReference, _ in
                    textReads.append(elementReference)
                    if elementReference === otherField { return "the wrong field's words" }
                    guard readableReadsOfTypedField > 0 else { return nil }
                    readableReadsOfTypedField -= 1
                    return "hello there"
                },
                isScreenUnavailable: { false },
                waitForNextPoll: {
                    if parkBetweenPolls {
                        // Suspends until the watch is cancelled (an AsyncStream wait ends on cancel).
                        for await _ in AsyncStream<Void>.makeStream().stream { break }
                    } else {
                        await Task.yield()
                    }
                }
            )
        }

        static let plainTextAreaFacts = AccessibilityElementFacts(
            frameInCoreGraphicsGlobalCoordinates: nil,
            role: "AXTextArea",
            subrole: nil,
            title: nil,
            isSecureTextField: false,
            isDefaultButton: false,
            owningApplicationBundleIdentifier: "com.apple.Notes",
            webPageHost: nil,
            isInsideWebContent: false
        )
    }

    private func notesTarget() -> DictationTarget {
        DictationTarget(
            processIdentifier: 42,
            bundleIdentifier: "com.apple.Notes",
            applicationName: "Notes",
            isElfhubItself: false,
            focusedTextFieldContext: FocusedTextFieldContext(
                elementFacts: FakeFields.plainTextAreaFacts,
                isSelectedTextRangeSettable: true,
                textBeforeCaret: "",
                elementReference: nil
            )
        )
    }

    @Test func theWatchReadsOnlyTheElementItWasGiven() async {
        let fields = FakeFields()
        let correctionWatcher = DictationCorrectionWatcher(fieldAccess: fields.access())
        correctionWatcher.startWatching(
            insertedText: "hello there",
            target: notesTarget(),
            typedElementReference: fields.typedField
        )
        #expect(correctionWatcher.isWatching)
        await correctionWatcher.waitUntilWatchEnds()

        #expect(!fields.textReads.isEmpty, "the typed field was read")
        #expect(fields.textReads.allSatisfy { $0 === fields.typedField })
        #expect(fields.factsReads.allSatisfy { $0 === fields.typedField })
        #expect(!fields.textReads.contains { $0 === fields.otherField }, "the other field is never read")
        #expect(!fields.factsReads.contains { $0 === fields.otherField })
    }

    @Test func noCapturedElementMeansNoWatchAtAll() async {
        let fields = FakeFields()
        let correctionWatcher = DictationCorrectionWatcher(fieldAccess: fields.access())
        correctionWatcher.startWatching(insertedText: "hello there", target: notesTarget(), typedElementReference: nil)
        #expect(!correctionWatcher.isWatching, "never falls back to the focused field")
        await correctionWatcher.waitUntilWatchEnds()
        #expect(fields.factsReads.isEmpty)
        #expect(fields.textReads.isEmpty)
    }

    private func makeController(
        correctionWatcher: DictationCorrectionWatcher,
        companionEventBus: CompanionEventBus? = nil
    ) -> FocusedFieldDictationController {
        let controller = FocusedFieldDictationController(
            buddyDictationManager: BuddyDictationManager(),
            companionEventBus: companionEventBus ?? CompanionEventBus(),
            initialKeyBehavior: .holdToTalk,
            initialIsCleanupEnabled: false,
            initialLearnsFromCorrections: true,
            correctionWatcher: correctionWatcher
        )
        controller.recordActionLogEntry = { _ in }
        return controller
    }

    /// A take typed as it was said, in the fake `fields.typedField`, ready to be delivered at key-up.
    private func controllerWithAFinishedLiveTake(
        fields: FakeFields,
        correctionWatcher: DictationCorrectionWatcher,
        companionEventBus: CompanionEventBus? = nil
    ) -> FocusedFieldDictationController {
        let controller = makeController(correctionWatcher: correctionWatcher, companionEventBus: companionEventBus)
        var ledger = DictationTypingLedger()
        ledger.recordAppend(" zzqx", committedTextNowTyped: "zzqx", caretLocationBeforeAppend: 5)
        let target = notesTarget()
        let fieldAccess = LiveTypingFieldAccess(
            readCircumstances: { _, _ in
                LiveTypingCircumstances(
                    isTargetApplicationStillFrontmost: true,
                    isSameFocusedElement: true,
                    caretLocation: 10,
                    selectionLength: 0,
                    isSecureEventInputEnabled: false,
                    isFocusedElementSecure: false,
                    isScreenLockedOrAway: false,
                    isTargetApplicationPrivacyBlocked: false,
                    takesAccessibilityInsert: true,
                    takesText: true,
                    areModifierKeysHeld: false,
                    textBeforeCaret: nil
                )
            },
            readText: { _, _ in nil },
            replaceText: { _, _, _ in .notReplaced },
            putText: { text, _, _, _ in text.count },
            areModifierKeysHeld: { false },
            waitForModifierKeysToBeReleased: {},
            readWhileSpeaking: { _, _ in nil }
        )
        controller.liveTyper = FocusedFieldLiveTyper(
            targetCaptureTask: nil,
            lastTextInsertedIntoSameField: { _ in nil },
            shouldContinue: { true },
            initialLedger: ledger,
            initialTarget: target,
            initialTypedElementReference: fields.typedField,
            fieldAccess: fieldAccess
        )
        controller.targetCaptureTask = Task { target }
        return controller
    }

    @Test func aFinishedLiveTakeHandsTheElementItTypedIntoToTheWatch() async {
        let fields = FakeFields()
        let correctionWatcher = DictationCorrectionWatcher(fieldAccess: fields.access())
        let controller = controllerWithAFinishedLiveTake(fields: fields, correctionWatcher: correctionWatcher)

        await controller.deliver("zzqx")
        #expect(correctionWatcher.isWatching, "a watch started for the typed take")
        await correctionWatcher.waitUntilWatchEnds()

        #expect(!fields.textReads.isEmpty, "the typed element was read")
        #expect(fields.textReads.allSatisfy { $0 === fields.typedField })
    }

    @Test func aTypedTakeSaysTypingThenWhereItWentInASentence() async {
        let fields = FakeFields()
        let correctionWatcher = DictationCorrectionWatcher(fieldAccess: fields.access())
        let companionEventBus = CompanionEventBus()
        var pillWorkingLabels: [String] = []
        var pillResultMessages: [String?] = []
        let subscription = companionEventBus.events.sink { event in
            switch event {
            case let .dictationWorking(label): pillWorkingLabels.append(label)
            case let .dictationFinished(resultMessage): pillResultMessages.append(resultMessage)
            default: break
            }
        }
        defer { subscription.cancel() }
        let controller = controllerWithAFinishedLiveTake(
            fields: fields,
            correctionWatcher: correctionWatcher,
            companionEventBus: companionEventBus
        )

        await controller.deliver("zzqx")

        #expect(pillWorkingLabels == ["Typing…"])
        #expect(pillResultMessages == ["Typed into Notes."])
    }

    @Test func aTakeWithCleanupSaysCleaningUpAndAFieldNotFoundInASentence() async {
        let correctionWatcher = DictationCorrectionWatcher(fieldAccess: FakeFields().access())
        let companionEventBus = CompanionEventBus()
        var pillWorkingLabels: [String] = []
        var pillResultMessages: [String?] = []
        let subscription = companionEventBus.events.sink { event in
            switch event {
            case let .dictationWorking(label): pillWorkingLabels.append(label)
            case let .dictationFinished(resultMessage): pillResultMessages.append(resultMessage)
            default: break
            }
        }
        defer { subscription.cancel() }
        let controller = FocusedFieldDictationController(
            buddyDictationManager: BuddyDictationManager(),
            companionEventBus: companionEventBus,
            initialKeyBehavior: .holdToTalk,
            initialIsCleanupEnabled: true,
            initialLearnsFromCorrections: false,
            correctionWatcher: correctionWatcher
        )
        controller.recordActionLogEntry = { _ in }
        controller.cleanUpTranscript = { rawTranscript, _ in
            DictationCleanupResult(textToInsert: rawTranscript, noteForThePill: nil)
        }

        // No target was captured, so there is no field to type into.
        await controller.deliver("zzqx")

        #expect(pillWorkingLabels == ["Cleaning up…"])
        // The saved Paste setting decides whether it suggests turning Paste on; either way it is one sentence.
        let pillResultMessage = pillResultMessages.first ?? nil
        #expect(pillResultMessage?.hasPrefix("Couldn't find a text field here. Copy it from the menu bar") == true)
        #expect(pillResultMessage?.hasSuffix(".") == true)
    }

    @Test func noWatchStartsWhileAnElfIsUsingThePillOrARunIsActive() async {
        let fields = FakeFields()
        let correctionWatcher = DictationCorrectionWatcher(fieldAccess: fields.access())
        let controller = controllerWithAFinishedLiveTake(fields: fields, correctionWatcher: correctionWatcher)
        controller.isElfUsingThePill = { true }

        await controller.deliver("zzqx")
        #expect(!correctionWatcher.isWatching)
        #expect(fields.factsReads.isEmpty && fields.textReads.isEmpty)
    }

    @Test func anElfTurnStartingEndsTheWatch() {
        let fields = FakeFields()
        let correctionWatcher = DictationCorrectionWatcher(fieldAccess: fields.access(parkBetweenPolls: true))
        let companionEventBus = CompanionEventBus()
        let controller = makeController(correctionWatcher: correctionWatcher, companionEventBus: companionEventBus)
        correctionWatcher.startWatching(insertedText: "hello there", target: notesTarget(), typedElementReference: fields.typedField)
        #expect(correctionWatcher.isWatching)

        companionEventBus.emit(.processingStarted)
        #expect(correctionWatcher.isWatching, "other events don't end it")
        companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: nil))
        #expect(!correctionWatcher.isWatching, "a typed or spoken Elf turn started")
        withExtendedLifetime(controller) {}
    }

    @Test func aPushToTalkPressEndsTheWatch() {
        let fields = FakeFields()
        let correctionWatcher = DictationCorrectionWatcher(fieldAccess: fields.access(parkBetweenPolls: true))
        let controller = makeController(correctionWatcher: correctionWatcher)
        correctionWatcher.startWatching(insertedText: "hello there", target: notesTarget(), typedElementReference: fields.typedField)
        #expect(correctionWatcher.isWatching)

        controller.stopWatchingCorrections()
        #expect(!correctionWatcher.isWatching)
    }

    @Test func aComputerUseRunStartingEndsTheWatchButARunEndingDoesNot() {
        let fields = FakeFields()
        let correctionWatcher = DictationCorrectionWatcher(fieldAccess: fields.access(parkBetweenPolls: true))
        let controller = makeController(correctionWatcher: correctionWatcher)
        let isComputerUseRunActive = CurrentValueSubject<Bool, Never>(false)
        controller.endCorrectionWatchWhenAComputerUseRunStarts(isRunActive: isComputerUseRunActive.eraseToAnyPublisher())

        correctionWatcher.startWatching(insertedText: "hello there", target: notesTarget(), typedElementReference: fields.typedField)
        #expect(correctionWatcher.isWatching, "no run yet")
        isComputerUseRunActive.send(true)
        #expect(!correctionWatcher.isWatching, "the run started")

        correctionWatcher.startWatching(insertedText: "hello again", target: notesTarget(), typedElementReference: fields.typedField)
        isComputerUseRunActive.send(false)
        #expect(correctionWatcher.isWatching, "a run ending is not a reason to stop")
        correctionWatcher.stopWatching()
    }
}
