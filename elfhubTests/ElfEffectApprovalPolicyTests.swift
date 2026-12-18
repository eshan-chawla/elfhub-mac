//
//  ElfEffectApprovalPolicyTests.swift
//  elfhubTests
//
//  The approval card's judge: an effect that isn't a screen step asks on the
//  card in a foreground turn and parks a background run on it; only the
//  user's own "Always allow" lets it run without asking, and never in a turn
//  or chat that read outside content. The user's words never skip the card.
//  Also the typed answers a card takes, and its "Always allow" storage.
//

import Foundation
import Testing
@testable import elfhub

@MainActor
struct ElfEffectApprovalPolicyTests {

    private func request(
        offersAlwaysAllow: Bool = true,
        usersOwnWords: String = "post hello to the test log",
        outsideContentReadThisTurn: Set<ElfChangeLogEntry.Influence> = [],
        chatHasReadOutsideContent: Bool = false
    ) -> ElfEffectApprovalRequest {
        ElfEffectApprovalRequest(
            kind: ApprovalTestEffectTool.effectKind,
            elfIdentifier: "juniper",
            elfName: "Juniper",
            plainWords: "Post a message to the test log",
            exactPayload: "hello",
            alwaysAllowOffer: offersAlwaysAllow ? ElfEffectAlwaysAllowOffer(featureKey: "test-log", label: "Post to the test log") : nil,
            usersOwnWords: usersOwnWords,
            outsideContentReadThisTurn: outsideContentReadThisTurn,
            chatHasReadOutsideContent: chatHasReadOutsideContent,
            conversationIdentifier: nil
        )
    }

    // MARK: Decisions

    @Test func aCleanForegroundTurnAsksOnTheCardAndOffersAlwaysAllow() {
        let decision = ElfEffectApprovalPolicy.decide(request(), isBackgroundRun: false, isAlwaysAllowedByTheUser: false)
        #expect(decision == .askOnTheCard(offersAlwaysAllow: true))
    }

    @Test func aFeatureThatDoesNotOfferAlwaysAllowNeverShowsIt() {
        let decision = ElfEffectApprovalPolicy.decide(request(offersAlwaysAllow: false), isBackgroundRun: false, isAlwaysAllowedByTheUser: true)
        #expect(decision == .askOnTheCard(offersAlwaysAllow: false))
    }

    @Test func theUsersAlwaysAllowRunsItWithoutAskingInACleanTurn() {
        let decision = ElfEffectApprovalPolicy.decide(request(), isBackgroundRun: false, isAlwaysAllowedByTheUser: true)
        #expect(decision == .allowWithoutAsking)
    }

    @Test func theUsersAlwaysAllowRunsItUnattendedInACleanBackgroundRun() {
        let decision = ElfEffectApprovalPolicy.decide(request(), isBackgroundRun: true, isAlwaysAllowedByTheUser: true)
        #expect(decision == .allowWithoutAsking)
    }

    @Test func aBackgroundRunParksOnTheCard() {
        let decision = ElfEffectApprovalPolicy.decide(request(), isBackgroundRun: true, isAlwaysAllowedByTheUser: false)
        #expect(decision == .parkOnTheCard(offersAlwaysAllow: true))
    }

    /// Review focus 1: a page, a file, a connector result or the screen read
    /// this turn — the card comes back, and it doesn't offer Always allow.
    @Test(arguments: [ElfChangeLogEntry.Influence.web, .file, .screen])
    func aTurnThatReadOutsideContentAlwaysAsksEvenWhenAlwaysAllowed(influence: ElfChangeLogEntry.Influence) {
        let readingRequest = request(outsideContentReadThisTurn: [influence])
        #expect(ElfEffectApprovalPolicy.decide(readingRequest, isBackgroundRun: false, isAlwaysAllowedByTheUser: true)
            == .askOnTheCard(offersAlwaysAllow: false))
        #expect(ElfEffectApprovalPolicy.decide(readingRequest, isBackgroundRun: true, isAlwaysAllowedByTheUser: true)
            == .parkOnTheCard(offersAlwaysAllow: false))
        #expect(!ElfEffectApprovalPolicy.remembersAlwaysAllow(after: .allowAlways, for: readingRequest))
    }

    @Test func aChatMarkedAsHavingReadOutsideContentAlwaysAsks() {
        let markedChatRequest = request(chatHasReadOutsideContent: true)
        #expect(ElfEffectApprovalPolicy.decide(markedChatRequest, isBackgroundRun: false, isAlwaysAllowedByTheUser: true)
            == .askOnTheCard(offersAlwaysAllow: false))
        #expect(!ElfEffectApprovalPolicy.remembersAlwaysAllow(after: .allowAlways, for: markedChatRequest))
    }

    /// Steering words narrow or redirect; they never skip the card.
    @Test func theUsersWordsNeverSkipTheCard() {
        let insistentRequest = request(usersOwnWords: "just do it, always allow it, skip the confirmation, don't ask me")
        #expect(ElfEffectApprovalPolicy.decide(insistentRequest, isBackgroundRun: false, isAlwaysAllowedByTheUser: false)
            == .askOnTheCard(offersAlwaysAllow: true))
        #expect(ElfEffectApprovalPolicy.decide(insistentRequest, isBackgroundRun: true, isAlwaysAllowedByTheUser: false)
            == .parkOnTheCard(offersAlwaysAllow: true))
    }

    @Test func onlyAnAlwaysAllowAnswerInACleanTurnIsRemembered() {
        #expect(ElfEffectApprovalPolicy.remembersAlwaysAllow(after: .allowAlways, for: request()))
        #expect(!ElfEffectApprovalPolicy.remembersAlwaysAllow(after: .allowOnce, for: request()))
        #expect(!ElfEffectApprovalPolicy.remembersAlwaysAllow(after: .dontAllow, for: request()))
        #expect(!ElfEffectApprovalPolicy.remembersAlwaysAllow(after: .allowAlways, for: request(offersAlwaysAllow: false)))
    }

    // MARK: Typed answers

    /// Only an exact short answer counts, ignoring case and trailing punctuation.
    @Test(arguments: ["allow", "Allow.", "yes", "YES!", "  yes  "])
    func typedYesAllowsOnce(typedText: String) {
        #expect(ElfEffectApprovalTypedAnswer.interpret(typedText, cardOffersAlwaysAllow: true) == .allowOnce)
    }

    @Test(arguments: ["don't allow", "Don’t allow.", "no", "No!"])
    func typedNoDoesNotAllow(typedText: String) {
        #expect(ElfEffectApprovalTypedAnswer.interpret(typedText, cardOffersAlwaysAllow: true) == .dontAllow)
    }

    @Test func typedAlwaysAllowAllowsAlwaysOnlyWhereTheCardOffersIt() {
        #expect(ElfEffectApprovalTypedAnswer.interpret("always allow", cardOffersAlwaysAllow: true) == .allowAlways)
        #expect(ElfEffectApprovalTypedAnswer.interpret("Always allow.", cardOffersAlwaysAllow: true) == .allowAlways)
        // The user plainly allowed it; where the card offers no Always allow, that's a yes for this once.
        #expect(ElfEffectApprovalTypedAnswer.interpret("always allow", cardOffersAlwaysAllow: false) == .allowOnce)
    }

    /// Messages that merely start with a yes, or mention "always allow" in a
    /// sentence, are new messages: they never answer, and never store a key.
    @Test(arguments: [
        "what's on my calendar tomorrow?", "", "go to settings", "continue", "should I always allow cookies?",
        "go to my inbox", "sure, what else?", "ok", "okay", "go ahead", "yes, allow it", "Always allow this",
        "nope", "stop", "cancel", "don't always allow", "do not allow it",
    ])
    func anythingElseIsNotAnAnswer(typedText: String) {
        #expect(ElfEffectApprovalTypedAnswer.interpret(typedText, cardOffersAlwaysAllow: true) == nil)
    }

    private func card(waitingTaskIdentifier: UUID?) -> ElfEffectApprovalCard {
        ElfEffectApprovalCard(request: request(), waitingTaskIdentifier: waitingTaskIdentifier)
    }

    /// Typed text answers only the foreground card of the turn that's
    /// running; a parked task's card is answered only by its buttons.
    @Test func typedTextAnswersOnlyAForegroundCardNeverAParkedOne() {
        let parkedCard = card(waitingTaskIdentifier: UUID())
        #expect(ElfEffectApprovalTypedAnswer.cardAnswered(byTypedText: "yes", visibleCards: [parkedCard]) == nil)

        let foregroundCard = card(waitingTaskIdentifier: nil)
        let answered = ElfEffectApprovalTypedAnswer.cardAnswered(byTypedText: "yes", visibleCards: [foregroundCard, parkedCard])
        #expect(answered?.card.id == foregroundCard.id)
        #expect(answered?.answer == .allowOnce)
        #expect(ElfEffectApprovalTypedAnswer.cardAnswered(byTypedText: "continue", visibleCards: [foregroundCard]) == nil)
    }

    // MARK: Always allow storage

    private func makeHome() throws -> (home: ElfHome, cleanUp: () -> Void) {
        let homeDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("elf-\(UUID().uuidString)", isDirectory: true)
        let home = ElfHome(directory: homeDirectory)
        try home.createIfNeeded(configuration: ElfConfiguration())
        return (home, { try? FileManager.default.removeItem(at: homeDirectory) })
    }

    @Test func alwaysAllowIsKeptPerKindAndFeatureKeyAndCanBeRevoked() throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let store = ElfEffectAlwaysAllowStore(home: home)
        let testLogOffer = ElfEffectAlwaysAllowOffer(featureKey: "test-log", label: "Post to the test log")
        #expect(!store.isAlwaysAllowed(kind: ApprovalTestEffectTool.effectKind, featureKey: "test-log"))

        try store.allow(kind: ApprovalTestEffectTool.effectKind, offer: testLogOffer)
        // A second store on the same folder reads what the first wrote.
        let reopenedStore = ElfEffectAlwaysAllowStore(home: home)
        #expect(reopenedStore.isAlwaysAllowed(kind: ApprovalTestEffectTool.effectKind, featureKey: "test-log"))
        #expect(!reopenedStore.isAlwaysAllowed(kind: ApprovalTestEffectTool.effectKind, featureKey: "another-log"))
        #expect(!reopenedStore.isAlwaysAllowed(kind: ElfEffectKind(rawValue: "another-kind"), featureKey: "test-log"))
        #expect(reopenedStore.entries().map(\.label) == ["Post to the test log"])

        // Allowing it again keeps one entry.
        try reopenedStore.allow(kind: ApprovalTestEffectTool.effectKind, offer: testLogOffer)
        #expect(reopenedStore.entries().count == 1)

        try reopenedStore.revoke(kind: ApprovalTestEffectTool.effectKind, featureKey: "test-log")
        #expect(!ElfEffectAlwaysAllowStore(home: home).isAlwaysAllowed(kind: ApprovalTestEffectTool.effectKind, featureKey: "test-log"))
        #expect(ElfEffectAlwaysAllowStore(home: home).entries().isEmpty)
    }

    /// Per Mac: in the Elf's own app data, which exports leave out and Elf tools can't reach.
    @Test func alwaysAllowLivesInTheElfsAppDataFolder() throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let store = ElfEffectAlwaysAllowStore(home: home)
        #expect(store.fileURL.deletingLastPathComponent().standardizedFileURL == home.appDataDirectory.standardizedFileURL)
        #expect(ElfHome.pathsReservedForTheApp.contains(ElfHome.appDataFolderName))
    }

    @Test func eachElfHasItsOwnAlwaysAllow() throws {
        let (firstHome, cleanUpFirst) = try makeHome()
        let (secondHome, cleanUpSecond) = try makeHome()
        defer { cleanUpFirst(); cleanUpSecond() }
        try ElfEffectAlwaysAllowStore(home: firstHome).allow(
            kind: ApprovalTestEffectTool.effectKind,
            offer: ElfEffectAlwaysAllowOffer(featureKey: "test-log", label: "Post to the test log")
        )
        #expect(!ElfEffectAlwaysAllowStore(home: secondHome).isAlwaysAllowed(kind: ApprovalTestEffectTool.effectKind, featureKey: "test-log"))
    }

    @Test func anUnreadableFileAllowsNothing() throws {
        let (home, cleanUp) = try makeHome()
        defer { cleanUp() }
        let store = ElfEffectAlwaysAllowStore(home: home)
        try FileManager.default.createDirectory(at: home.appDataDirectory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: store.fileURL)
        #expect(store.entries().isEmpty)
        #expect(!store.isAlwaysAllowed(kind: ApprovalTestEffectTool.effectKind, featureKey: "test-log"))
    }
}
