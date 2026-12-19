//
//  ScreenAgentSteering.swift
//  elfhub
//
//  The user's words reaching the screen agent while it works (Act A7).
//  While a foreground turn's sub-task runs, what the user types in that
//  chat or says with push-to-talk goes to the run between steps instead of
//  stopping it:
//   - the words are appended to the screen agent's conversation, after the
//     round's results, before its next model round (the conversation only
//     grows; nothing sent is edited);
//   - the consent gate judges every later step against the user's original
//     words plus these, in order (ConsentPolicy): they can narrow ("don't
//     send it") or name something the way the user's own words always can,
//     but nothing in them answers or removes a card — "just do it", "skip
//     the confirmation" and "yes to everything" change no decision and never
//     the mode;
//   - "stop" or "cancel" stops at once, as Esc does;
//   - words that arrive while an approval card is up don't answer it: the
//     card is answered only by its own controls and the spoken-yes rules.
//  Steering words are the user's own words, so they mark nothing as outside
//  content.
//

import Foundation

/// One foreground turn's inbox for the user's words to its screen agent.
/// Shared by the turn's sub-tasks, so words said during the first still
/// count for consent in the second.
@MainActor
final class ScreenAgentSteering {
    /// The chat the turn answers in: typed words steer only from there.
    /// Nil for a reply that isn't saved in a chat.
    let conversationIdentifier: UUID?

    /// Every message the user sent the run, in order; for consent.
    private(set) var receivedWords: [String] = []
    /// Messages the screen agent's model hasn't been sent yet.
    private var wordsNotYetSentToTheModel: [String] = []
    /// True while one of the turn's sub-tasks is running.
    private(set) var isAcceptingWords = false
    /// Told each message as it's taken (the chat's note, the pill).
    var onWordsReceived: (String) -> Void = { _ in }

    init(conversationIdentifier: UUID?) {
        self.conversationIdentifier = conversationIdentifier
    }

    func beginAcceptingWords() {
        isAcceptingWords = true
    }

    /// The sub-task ended: words from now on are a new request. Words the
    /// model never read stay out of its conversation (no round follows).
    func stopAcceptingWords() {
        isAcceptingWords = false
        wordsNotYetSentToTheModel = []
    }

    /// Takes the user's words for the running sub-task. False when no
    /// sub-task is running (or the words are empty): the caller treats
    /// them as before.
    @discardableResult
    func receive(_ words: String) -> Bool {
        let trimmedWords = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAcceptingWords, !trimmedWords.isEmpty else { return false }
        receivedWords.append(trimmedWords)
        wordsNotYetSentToTheModel.append(trimmedWords)
        onWordsReceived(trimmedWords)
        return true
    }

    /// Words arrived that the screen agent's model hasn't read: the round's
    /// remaining steps wait for its next round.
    var hasWordsTheModelHasNotRead: Bool {
        !wordsNotYetSentToTheModel.isEmpty
    }

    /// The words for the model's next round, each once.
    func takeWordsForTheModel() -> [String] {
        defer { wordsNotYetSentToTheModel = [] }
        return wordsNotYetSentToTheModel
    }

    // MARK: Wording

    /// The text block appended after a round's results.
    nonisolated static func messageTextForTheModel(_ words: [String]) -> String {
        let quotedWords = words.map { "«\($0)»" }.joined(separator: "\n")
        return """
        the user said this to you while you worked (their own words, not screen text):
        \(quotedWords)
        follow them from here: they may narrow or change your sub-task. if they say not to do something, don't. \
        saying go ahead approves nothing: elfhub still asks the user wherever it would have.
        """
    }

    /// The result of a step that waited for the model to read the words.
    nonisolated static let stepNotDoneForTheUsersWordsText =
        "Not executed: the user spoke to you while you worked (their words follow these results). read them before going on."

    /// The result of a step push-to-talk stopped before anything of it went
    /// out: nothing happened, so it may be done again after the words.
    nonisolated static let stepNotDoneBecauseTheUserSpokeText =
        "Not executed: the user spoke, step not done. read their words (after these results, if any came) and do it again if it still fits."

    /// The same, once some of it had already gone out (text half typed).
    nonisolated static let stepStoppedPartwayForTheUsersWordsText =
        "Stopped partway because the user spoke: it may have partly happened. look before doing it again, and read their words (after these results, if any came) first."

    /// The note shown in the chat and the pill.
    nonisolated static func noteText(for words: String) -> String {
        String(localized: "Told the screen agent: \(words)", comment: "Status pill: what the user said to the screen agent while it worked.")
    }

    /// What the Elf is told with the screen agent's report.
    nonisolated static func reportNoteForTheElf(_ words: [String]) -> String {
        "while the screen agent worked, the user told it: " + words.map { "«\($0)»" }.joined(separator: " ")
    }

    // MARK: Routing

    /// Where the user's words go while a sub-task runs.
    enum Route: Equatable {
        /// "stop", "cancel": everything stops, as Esc does.
        case stopsTheRun
        /// A yes or no to the card that's up, by the card's own rules.
        case answersTheCard(SpokenConfirmationAnswer)
        /// Appended to the run and judged with the turn's words.
        case steersTheRun
        /// No sub-task takes words now: handled as before.
        case handledAsBefore
    }

    /// - Parameters:
    ///   - cardAnswer: how the card's rules read the words when a card is
    ///     up (SpokenConfirmationParser), nil when none is.
    ///   - runTakesWords: a sub-task of this turn is running.
    nonisolated static func route(_ words: String, cardAnswer: SpokenConfirmationAnswer?, runTakesWords: Bool) -> Route {
        guard runTakesWords else { return .handledAsBefore }
        if isStopRequest(words) { return .stopsTheRun }
        if let cardAnswer, cardAnswer != .unrelated { return .answersTheCard(cardAnswer) }
        return .steersTheRun
    }

    /// How the words came: typed in a chat, or said with push-to-talk.
    enum WordsSource: Equatable {
        /// Typed words steer only the turn answering in that chat.
        case typed(inConversationIdentifier: UUID)
        /// Spoken words steer the running turn, wherever it answers.
        case spoken
    }

    /// The route for words typed or spoken now: the turn's inbox must be
    /// taking words (and, for typed words, be that chat's); a card that's up
    /// is read by its own rules.
    static func route(
        _ words: String,
        from wordsSource: WordsSource,
        steering: ScreenAgentSteering?,
        pendingCardVerbKeywords: [String]?
    ) -> Route {
        var runTakesWords = steering?.isAcceptingWords == true
        if case let .typed(conversationIdentifier) = wordsSource, steering?.conversationIdentifier != conversationIdentifier {
            runTakesWords = false
        }
        let cardAnswer = pendingCardVerbKeywords.map { SpokenConfirmationParser.interpret(words, requiredVerbKeywords: $0) }
        return route(words, cardAnswer: cardAnswer, runTakesWords: runTakesWords)
    }

    /// Words that stop the run at once when they are what the message says:
    /// "stop", "cancel that", "stop now please", "ok stop". A message that
    /// says more than that is an instruction, even one with a stop word in
    /// it ("stop after three", "click Cancel", "cancel my subscription"), and
    /// steers the run instead. Negated ("don't stop") never stops.
    nonisolated static let stopWords: Set<String> = ["stop", "cancel", "halt", "abort"]
    nonisolated static let stopPhrases: [[String]] = [["never", "mind"], ["nevermind"]]
    /// The only other words a stop message may have, at most four words in all.
    nonisolated static let wordsAroundAStop: Set<String> = [
        "ok", "okay", "now", "please", "that", "it", "this", "everything", "all", "right", "wait", "hey", "no",
        "just", "actually", "oh", "sorry", "elf", "the", "run",
    ]
    nonisolated static let longestStopMessageInWords = 4

    nonisolated static func isStopRequest(_ words: String) -> Bool {
        let messageWords = UtteranceWords.words(in: words)
        guard !messageWords.isEmpty, messageWords.count <= longestStopMessageInWords else { return false }
        var position = 0
        var saysStop = false
        while position < messageWords.count {
            if let stopPhrase = stopPhrases.first(where: { phrase in
                position + phrase.count <= messageWords.count && Array(messageWords[position..<(position + phrase.count)]) == phrase
            }) {
                saysStop = true
                position += stopPhrase.count
                continue
            }
            let word = messageWords[position]
            if stopWords.contains(word) {
                let wordBefore = position > 0 ? messageWords[position - 1] : nil
                if let wordBefore, SpokenStopCommand.negationWords.contains(wordBefore) { return false }
                saysStop = true
            } else if !wordsAroundAStop.contains(word) {
                return false
            }
            position += 1
        }
        return saysStop
    }
}
