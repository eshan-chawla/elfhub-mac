//
//  ElfEffectApproval.swift
//  elfhub
//
//  The one approval card for effects: a calendar change, a connector tool
//  call, a shell command and its folder, an Elf's save into a place that
//  runs code or unlocks things later — and two screen steps' own effects,
//  the line a Return would run in a terminal and a Save dialog's save into
//  such a place (A2), which ScreenActionCoordinator asks about here on top
//  of the screen's own gate (ScreenActionCoordinator → ConsentPolicy). This
//  is its own judge beside that gate, because the two decide different
//  things — ConsentPolicy reads a real on-screen target and lets the user's
//  words authorize a send, while an effect here always asks unless the
//  user chose "Always allow" for it (never offered for a screen step's
//  effect: a screen step has always seen the screen).
//
//  Rules (ElfEffectApprovalPolicy, pure so they're easy to audit):
//   - The card shows what will happen in plain words and the exact payload,
//     and what runs is exactly that payload (ElfEffectApprovalGate performs
//     the request it showed, never a fresh copy from the model).
//   - The user's own words never skip the card: "just do it" or "skip the
//     confirmation" narrow or redirect a request, never approve it.
//   - Only the user's "Always allow" (a click or typed text on the
//     card, per Elf and per feature key) lets an effect run without asking,
//     and never in a turn — or a chat, or a background run — that read
//     outside content (a page, a file, a connector result, the screen):
//     the card comes back and offers no Always allow there, so text read
//     somewhere can't talk its way past the user.
//   - A background run that needs a yes parks on the card and waits for the
//     user (ElfTaskScheduler); it never times out into running. A screen
//     step's card never parks: it waits in the foreground and times out
//     like the screen's own card.
//   - A card is answered only by a click or typed text — never by the
//     model, and never by a spoken sentence (ElfEffectApprovalAnswerSource),
//     except a kind that names its own verb (only a terminal line's "run"):
//     there a spoken yes that says that verb answers Allow once, even with a
//     newer card of another kind up, and a spoken no declines (A2).
//

import Foundation

/// What kind of effect a card asks about. Each feature that asks names its
/// own kind ("calendar-change", "connector-tool-call", "shell-command"…), so
/// "Always allow" choices and action-log entries are kept apart by feature.
nonisolated struct ElfEffectKind: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }
}

/// What a feature says about its kind of effect: its structured payload,
/// how the card shows it, its payload-free plain words, and what "Always
/// allow" would store and cover. All pure, so card text, matching and
/// refusals can be audited and tested on their own.
protocol ElfEffectKindDefinition {
    /// The effect itself (an event's fields, a command and its folder), stored
    /// with the card and handed to the performer decoded — never parsed back
    /// out of the card's text.
    associatedtype Payload: Codable & Equatable & Sendable
    /// What "Always allow" stores: a narrow pattern the feature's own matcher
    /// reads (a calendar's identifier, an exact command), never a free string.
    associatedtype AlwaysAllowPattern: Codable & Equatable & Sendable

    static var kind: ElfEffectKind { get }
    /// The payload runs as a command (a shell line, a line typed into a
    /// terminal): a payload with control, format, bidi or zero-width
    /// characters, or an ANSI escape, is refused rather than shown.
    static var runsCommands: Bool { get }
    /// What will happen in plain words, in English: the model reads them (in
    /// a tool's result and a parked task's notes), the gate compares them with
    /// a fresh rendering, and saved records keep them. Built from the kind of
    /// change only, never from the payload's text (an event's title, a
    /// command's arguments). Not localized.
    static func plainWords(for payload: Payload) -> String
    /// The same plain words as the card and the status pill show them, in the
    /// app's language. Defaults to `plainWords`.
    static func shownPlainWords(for payload: Payload) -> String
    /// The exact payload as the card shows it, from the payload alone: every
    /// part that will run must appear in it. Each payload value (a command, a
    /// path, a title, arguments) goes in through `ElfEffectPayloadText.visible`
    /// or `visibleOnOneLine`, so its hidden characters show as code points;
    /// the card's own wording around them, which may be translated (Hindi
    /// writes conjuncts with zero-width joiners), is shown as written.
    static func displayText(for payload: Payload) -> String
    /// "Always allow" for this payload — the pattern to store and the label
    /// the card and the Elf page show — or nil when the feature has no narrow
    /// enough pattern to offer.
    static func alwaysAllowOffer(for payload: Payload) -> ElfEffectAlwaysAllowProposal<AlwaysAllowPattern>?
    /// Whether a stored pattern covers this payload. The feature's own rule:
    /// never a prefix match, so "git status" can't cover "git status && …".
    static func pattern(_ pattern: AlwaysAllowPattern, covers payload: Payload) -> Bool
    /// The verb a spoken yes must say to answer the card ("run"); empty (the
    /// default) when no spoken words answer it.
    static var spokenYesVerbKeywords: [String] { get }
}

extension ElfEffectKindDefinition {
    static var spokenYesVerbKeywords: [String] { [] }

    static func shownPlainWords(for payload: Payload) -> String {
        plainWords(for: payload)
    }
}

/// A feature's offer of "Always allow" before it's stored: the pattern and its label.
nonisolated struct ElfEffectAlwaysAllowProposal<Pattern: Codable & Equatable & Sendable>: Equatable, Sendable {
    let pattern: Pattern
    /// "Add events to your “Home” calendar", "Run “git status”: exactly these words".
    let label: ElfEffectAlwaysAllowLabel
}

/// What an "Always allow" covers, in words. Saved as which label it is and its
/// values, never as translated text, and put into words in the app's language
/// each time it's shown (`shownText`): one saved in Spanish reads in Hindi
/// after the language changes.
nonisolated enum ElfEffectAlwaysAllowLabel: Codable, Equatable, Hashable, Sendable, ExpressibleByStringLiteral {
    case addEventsToCalendar(calendarTitle: String)
    case addRemindersToList(listTitle: String)
    case useConnectorTool(toolName: String, serverName: String)
    case runCommandPattern(patternText: String, allowsMoreArguments: Bool)
    /// A label saved as text before labels were saved this way (in the language
    /// of then), or a test kind's: shown as written.
    case written(String)

    init(stringLiteral value: String) {
        self = .written(value)
    }

    /// The label in the app's language; the values (a calendar's name, a command) with their hidden characters shown.
    var shownText: String {
        switch self {
        case let .addEventsToCalendar(calendarTitle):
            let shownCalendarTitle = ElfEffectPayloadText.visibleOnOneLine(calendarTitle)
            return String(
                localized: "Add events to your “\(shownCalendarTitle)” calendar",
                comment: "Always allow label on a calendar card; the calendar's name."
            )
        case let .addRemindersToList(listTitle):
            let shownListTitle = ElfEffectPayloadText.visibleOnOneLine(listTitle)
            return String(
                localized: "Add reminders to your “\(shownListTitle)” list",
                comment: "Always allow label on a reminders card; the list's name."
            )
        case let .useConnectorTool(toolName, serverName):
            let shownToolName = ElfEffectPayloadText.visibleOnOneLine(toolName)
            let shownServerName = ElfEffectPayloadText.visibleOnOneLine(serverName)
            return String(
                localized: "Use “\(shownToolName)” from \(shownServerName) with any arguments",
                comment: "Connector tool approval card: the Always allow choice; names the tool and connector."
            )
        case let .runCommandPattern(patternText, allowsMoreArguments):
            let shownPattern = ElfEffectPayloadText.visibleOnOneLine(patternText)
            return allowsMoreArguments
                ? String(
                    localized: "Run “\(shownPattern)”: those words, then any plain words (no options)",
                    comment: "Elf page and approval card: an allowed command pattern ending in *."
                )
                : String(
                    localized: "Run “\(shownPattern)”: exactly these words",
                    comment: "Elf page and approval card: an allowed command pattern of exact words."
                )
        case let .written(text):
            return text
        }
    }

    /// Saved as `{"label": "<which>", "values": [...]}`; a plain string (saved before) reads as `.written`.
    private struct StoredLabel: Codable {
        let label: String
        let values: [String]
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .addEventsToCalendar(calendarTitle):
            try container.encode(StoredLabel(label: "addEventsToCalendar", values: [calendarTitle]))
        case let .addRemindersToList(listTitle):
            try container.encode(StoredLabel(label: "addRemindersToList", values: [listTitle]))
        case let .useConnectorTool(toolName, serverName):
            try container.encode(StoredLabel(label: "useConnectorTool", values: [toolName, serverName]))
        case let .runCommandPattern(patternText, allowsMoreArguments):
            try container.encode(StoredLabel(label: "runCommandPattern", values: [patternText, allowsMoreArguments ? "more" : "exact"]))
        case let .written(text):
            try container.encode(text)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let writtenText = try? container.decode(String.self) {
            self = .written(writtenText)
            return
        }
        let storedLabel = try container.decode(StoredLabel.self)
        let values = storedLabel.values
        switch (storedLabel.label, values.count) {
        case ("addEventsToCalendar", 1): self = .addEventsToCalendar(calendarTitle: values[0])
        case ("addRemindersToList", 1): self = .addRemindersToList(listTitle: values[0])
        case ("useConnectorTool", 2): self = .useConnectorTool(toolName: values[0], serverName: values[1])
        case ("runCommandPattern", 2): self = .runCommandPattern(patternText: values[0], allowsMoreArguments: values[1] == "more")
        // A label a newer build added: its values, as written.
        default: self = .written(values.joined(separator: " "))
        }
    }
}

/// One effect's structured payload as it's stored with its card: which kind,
/// and the kind's own payload as JSON. The card's text is rendered from it
/// and the performer gets it back decoded, so what runs is what was shown.
nonisolated struct ElfEffectStructuredPayload: Codable, Equatable, Sendable {
    let kind: ElfEffectKind
    let encodedValue: Data

    init(kind: ElfEffectKind, encodedValue: Data) {
        self.kind = kind
        self.encodedValue = encodedValue
    }

    init<Payload: Encodable>(encoding payload: Payload, kind: ElfEffectKind) throws {
        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.sortedKeys]
        jsonEncoder.dateEncodingStrategy = .iso8601
        self.init(kind: kind, encodedValue: try jsonEncoder.encode(payload))
    }

    func decoded<Payload: Decodable>(as payloadType: Payload.Type) -> Payload? {
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        return try? jsonDecoder.decode(payloadType, from: encodedValue)
    }
}

/// "Always allow", where a feature offers it: the pattern it would store
/// (encoded, read only by the kind's own matcher) and how the card and the
/// Elf page name what it covers.
nonisolated struct ElfEffectAlwaysAllowOffer: Codable, Equatable, Hashable, Sendable {
    let encodedPattern: Data
    /// "Post messages to #general", "Run “git status”: exactly these words".
    let label: ElfEffectAlwaysAllowLabel

    init(encodedPattern: Data, label: ElfEffectAlwaysAllowLabel) {
        self.encodedPattern = encodedPattern
        self.label = label
    }

    init<Pattern>(proposal: ElfEffectAlwaysAllowProposal<Pattern>) throws {
        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.sortedKeys]
        jsonEncoder.dateEncodingStrategy = .iso8601
        self.init(encodedPattern: try jsonEncoder.encode(proposal.pattern), label: proposal.label)
    }
}

/// The cards one view has answered: a second click on a card it just
/// answered (a double click) is ignored, so it never reads as "Nothing was done".
nonisolated struct ElfEffectApprovalAnsweredCards: Equatable, Sendable {
    private var answeredCardIdentifiers: Set<UUID> = []

    /// True the first time; false for a card this view answered already.
    mutating func isFirstAnswer(toCardWithIdentifier cardIdentifier: UUID) -> Bool {
        answeredCardIdentifiers.insert(cardIdentifier).inserted
    }

    /// The answer didn't reach its card. Unless that's because the card was answered
    /// already (or its turn is gone), the user may answer it again: a lost answer
    /// mustn't leave a card that ignores every click.
    mutating func answerDidNotReach(cardWithIdentifier cardIdentifier: UUID, problem: ElfEffectApprovalAnswerProblem) {
        switch problem {
        case .answeredAlready, .cardIsGone:
            return
        case .didNotReach:
            answeredCardIdentifiers.remove(cardIdentifier)
        }
    }
}

/// Why an answer on a card didn't reach it. Decisions go by the case, never by its text,
/// which is translated.
nonisolated enum ElfEffectApprovalAnswerProblem: Equatable, Sendable {
    /// A parked task's card was answered already (or its task is gone).
    case answeredAlready
    /// A parked task's answer failed for another reason: it may be given again.
    case didNotReach
    /// A foreground card no turn waits on (answered already, or its turn stopped).
    case cardIsGone

    var plainSentence: String {
        switch self {
        case .answeredAlready:
            return String(
                localized: "That card was answered already, so nothing more was done.",
                comment: "Approval card: the user's answer came after the card was already answered."
            )
        case .didNotReach:
            return String(
                localized: "That answer didn't reach the card, so nothing was done. Try again from the task's row in the Elf's profile.",
                comment: "Approval card: the user's answer didn't reach the waiting task."
            )
        case .cardIsGone:
            return ElfEffectApprovalGate.cardIsGoneText
        }
    }

    static func problem(for answerError: Error) -> ElfEffectApprovalAnswerProblem {
        switch answerError as? ElfTaskError {
        case .notWaitingOnThatApprovalCard?, .unknownTask?: return .answeredAlready
        default: return .didNotReach
        }
    }
}

/// Why a tool's effect can't even be put on a card; the model reads it back.
nonisolated struct ElfEffectRequestRefusal: LocalizedError, Equatable, Sendable {
    let reason: String
    var errorDescription: String? { reason }

    static let hiddenCharactersInACommand = ElfEffectRequestRefusal(
        reason: "it has hidden characters (control, format, bidi or zero-width characters, or terminal escapes), which a command can't carry. write it with plain characters only."
    )
}

/// The card's payload text, with nothing hidden in it: control, format,
/// bidi and zero-width characters and the escape that starts an ANSI
/// sequence are each shown as their code point ("⟨U+202E⟩"); new lines and
/// tabs stay.
nonisolated enum ElfEffectPayloadText {
    static func isHidden(_ unicodeScalar: Unicode.Scalar) -> Bool {
        if unicodeScalar == "\n" || unicodeScalar == "\t" { return false }
        if invisibleLookingScalarValues.contains(unicodeScalar.value) { return true }
        switch unicodeScalar.value {
        // The combining grapheme joiner and variation selectors change nothing a reader sees.
        case 0x034F, 0xFE00...0xFE0F, 0xE0100...0xE01EF: return true
        default: break
        }
        switch unicodeScalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned:
            return true
        default:
            return false
        }
    }

    /// Letters and symbols that draw nothing: the Hangul fillers and the blank Braille pattern.
    private static let invisibleLookingScalarValues: Set<UInt32> = [0x115F, 0x1160, 0x3164, 0xFFA0, 0x2800]

    static func visible(_ text: String) -> String {
        var visibleText = ""
        visibleText.unicodeScalars.reserveCapacity(text.unicodeScalars.count)
        for unicodeScalar in text.unicodeScalars {
            if isHidden(unicodeScalar) {
                visibleText += "⟨U+" + String(format: "%04X", unicodeScalar.value) + "⟩"
            } else {
                visibleText.unicodeScalars.append(unicodeScalar)
            }
        }
        return visibleText
    }

    /// `visible`, for a field that is one line: new lines and tabs show as their code points too.
    static func visibleOnOneLine(_ text: String) -> String {
        visible(text)
            .replacingOccurrences(of: "\n", with: "⟨U+000A⟩")
            .replacingOccurrences(of: "\t", with: "⟨U+0009⟩")
    }

    static func containsHiddenCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isHidden)
    }

    /// Whether any string in the payload — every value and key, however deep — hides characters.
    static func containsHiddenCharacters(inStringsOf structuredPayload: ElfEffectStructuredPayload) -> Bool {
        guard let jsonValue = try? JSONSerialization.jsonObject(with: structuredPayload.encodedValue, options: [.fragmentsAllowed]) else {
            return true
        }
        return containsHiddenCharacters(inJSONValue: jsonValue)
    }

    private static func containsHiddenCharacters(inJSONValue jsonValue: Any) -> Bool {
        if let stringValue = jsonValue as? String { return containsHiddenCharacters(stringValue) }
        if let arrayValue = jsonValue as? [Any] { return arrayValue.contains { containsHiddenCharacters(inJSONValue: $0) } }
        if let dictionaryValue = jsonValue as? [String: Any] {
            return dictionaryValue.contains { key, value in containsHiddenCharacters(key) || containsHiddenCharacters(inJSONValue: value) }
        }
        return false
    }
}

/// One effect an Elf wants to have, as the card shows it and as it will run.
nonisolated struct ElfEffectApprovalRequest: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let kind: ElfEffectKind
    let elfIdentifier: String
    let elfName: String
    /// What will happen, in plain words, without the payload's text ("Add an
    /// event to your calendar"), in English: what the model reads and the gate
    /// compares (`ElfEffectKindDefinition.plainWords`).
    let plainWords: String
    /// The same words in the app's language when the card was asked, for the
    /// card and the pill only; nil in a request saved before there were two.
    let shownPlainWords: String?
    /// The exact payload as the card shows it: rendered from `structuredPayload`
    /// by the kind's display function, which makes the payload values' hidden
    /// characters visible.
    let exactPayload: String
    /// What runs: the kind's own payload, handed to its performer decoded.
    let structuredPayload: ElfEffectStructuredPayload
    /// Nil when the feature doesn't offer "Always allow" for it.
    let alwaysAllowOffer: ElfEffectAlwaysAllowOffer?
    /// What the user said this turn (for a task: its instruction and the
    /// user's own follow-ups). Kept with the card; it never skips it.
    let usersOwnWords: String
    /// What this turn or run read that could steer it (`ElfToolContext.influencedBy`).
    let outsideContentReadThisTurn: Set<ElfChangeLogEntry.Influence>
        /// An earlier turn of the current session of this Elf's stream read outside content (the session's mark,
    /// mirrored in the loaded window's `ChatConversation.hasReadOutsideContent`).
    let chatHasReadOutsideContent: Bool
    /// The chat a foreground turn's card shows in; nil for a background run's
    /// (the task knows where it came from) or an unsaved chat's.
    let conversationIdentifier: UUID?
    let askedAt: Date
    /// The app's language when the card was asked (`currentAppLanguage`): a
    /// card parked across a language change renders differently, and is
    /// refused with its own reason. Nil in a request saved before this.
    let askedInLanguage: String?

    /// The language the app's text is in now.
    static var currentAppLanguage: String? { Bundle.main.preferredLocalizations.first }

    init(
        id: UUID = UUID(),
        kind: ElfEffectKind,
        elfIdentifier: String,
        elfName: String,
        plainWords: String,
        shownPlainWords: String? = nil,
        exactPayload: String,
        structuredPayload: ElfEffectStructuredPayload,
        alwaysAllowOffer: ElfEffectAlwaysAllowOffer?,
        usersOwnWords: String,
        outsideContentReadThisTurn: Set<ElfChangeLogEntry.Influence>,
        chatHasReadOutsideContent: Bool,
        conversationIdentifier: UUID?,
        askedAt: Date = Date(),
        askedInLanguage: String? = ElfEffectApprovalRequest.currentAppLanguage
    ) {
        self.id = id
        self.kind = kind
        self.elfIdentifier = elfIdentifier
        self.elfName = elfName
        self.plainWords = plainWords
        self.shownPlainWords = shownPlainWords
        self.exactPayload = exactPayload
        self.structuredPayload = structuredPayload
        self.alwaysAllowOffer = alwaysAllowOffer
        self.usersOwnWords = usersOwnWords
        self.outsideContentReadThisTurn = outsideContentReadThisTurn
        self.chatHasReadOutsideContent = chatHasReadOutsideContent
        self.conversationIdentifier = conversationIdentifier
        self.askedAt = askedAt
        self.askedInLanguage = askedInLanguage
    }

    /// Whether the turn, its chat or the run read outside content.
    var hasReadOutsideContent: Bool {
        !outsideContentReadThisTurn.isEmpty || chatHasReadOutsideContent
    }

    /// A request built from the kind's definition and the tool's context: the
    /// card's text is rendered from the payload, the plain words come from the
    /// kind, and the feature can't forget what the turn read, whose words they
    /// were or which chat it's in. Throws `ElfEffectRequestRefusal` when the
    /// kind runs commands and the payload hides characters.
    @MainActor
    static func make<Definition: ElfEffectKindDefinition>(
        _ definition: Definition.Type,
        payload: Definition.Payload,
        offersAlwaysAllow: Bool,
        context: ElfToolContext
    ) throws -> ElfEffectApprovalRequest {
        let structuredPayload = try ElfEffectStructuredPayload(encoding: payload, kind: Definition.kind)
        if Definition.runsCommands, ElfEffectPayloadText.containsHiddenCharacters(inStringsOf: structuredPayload) {
            throw ElfEffectRequestRefusal.hiddenCharactersInACommand
        }
        let alwaysAllowOffer = offersAlwaysAllow
            ? try Definition.alwaysAllowOffer(for: payload).map { try ElfEffectAlwaysAllowOffer(proposal: $0) }
            : nil
        let conversationIdentifier: UUID?
        if case let .turn(turnConversationIdentifier) = context.origin {
            conversationIdentifier = turnConversationIdentifier
        } else {
            conversationIdentifier = nil
        }
        return ElfEffectApprovalRequest(
            kind: Definition.kind,
            elfIdentifier: context.elf.id,
            elfName: context.elf.configuration.identity.name,
            plainWords: Definition.plainWords(for: payload),
            shownPlainWords: Definition.shownPlainWords(for: payload),
            exactPayload: Definition.displayText(for: payload),
            structuredPayload: structuredPayload,
            alwaysAllowOffer: alwaysAllowOffer,
            usersOwnWords: context.userUtterance,
            outsideContentReadThisTurn: context.influencedBy,
            chatHasReadOutsideContent: context.chatHasReadOutsideContent,
            conversationIdentifier: conversationIdentifier
        )
    }
}

/// The user's answer on a card.
nonisolated enum ElfEffectApprovalAnswer: String, Codable, Equatable, Sendable {
    case allowOnce
    /// "Always allow": also this time. Remembered only where the policy lets it be.
    case allowAlways
    case dontAllow

    var allows: Bool { self != .dontAllow }
}

/// How the user answered. There is no case for the model, and none for a
/// key (the card has no keyboard shortcut, so an accidental Return can't
/// approve it). A spoken sentence answers only a kind that names its own
/// verb, and only when it says it (`spokenYesNamingItsVerb`, push-to-talk
/// in `CompanionManager.handleFinalTranscript`); other push-to-talk words
/// while a card waits are turned away, and a hands-free mode must never
/// add one (the hook it would use is `ElfEffectApprovalGate.spokenWordsAnswerNoCard`).
nonisolated enum ElfEffectApprovalAnswerSource: String, Codable, Equatable, Sendable {
    case click
    case typedText
    /// Push-to-talk words naming the kind's verb ("yes, run it"); never Always allow.
    case spokenYesNamingItsVerb

    /// How the action log names who approved it.
    var approvalProvenance: ScreenActionApprovalProvenance {
        switch self {
        case .click: return .userClickedConfirm
        case .typedText: return .userTypedYes
        case .spokenYesNamingItsVerb: return .userSaidYes
        }
    }
}

nonisolated enum ElfEffectApprovalDecision: Equatable, Sendable {
    /// The user's own "Always allow" covers it and nothing outside steered the turn.
    case allowWithoutAsking
    /// A foreground turn shows the card and waits for the user.
    case askOnTheCard(offersAlwaysAllow: Bool)
    /// A background run stops and waits on the card (ElfTaskScheduler parks it).
    case parkOnTheCard(offersAlwaysAllow: Bool)
}

nonisolated enum ElfEffectApprovalPolicy {

    /// What to do with one effect. The user's words aren't an input on
    /// purpose: nothing they (or text pretending to be them) say skips the card.
    static func decide(
        _ request: ElfEffectApprovalRequest,
        isBackgroundRun: Bool,
        isAlwaysAllowedByTheUser: Bool
    ) -> ElfEffectApprovalDecision {
        let alwaysAllowMayApply = mayAlwaysAllowApply(to: request)
        if alwaysAllowMayApply && isAlwaysAllowedByTheUser {
            return .allowWithoutAsking
        }
        return isBackgroundRun
            ? .parkOnTheCard(offersAlwaysAllow: alwaysAllowMayApply)
            : .askOnTheCard(offersAlwaysAllow: alwaysAllowMayApply)
    }

    /// The feature offers it and neither the turn, its chat nor the run read
    /// outside content (review focus 1: the card comes back).
    static func mayAlwaysAllowApply(to request: ElfEffectApprovalRequest) -> Bool {
        request.alwaysAllowOffer != nil && !request.hasReadOutsideContent
    }

    static func cardOffersAlwaysAllow(_ request: ElfEffectApprovalRequest) -> Bool {
        mayAlwaysAllowApply(to: request)
    }

    /// Whether an answer adds the effect to the Elf's "Always allow" list:
    /// only "Always allow", only on a card that offered it.
    static func remembersAlwaysAllow(after answer: ElfEffectApprovalAnswer, for request: ElfEffectApprovalRequest) -> Bool {
        answer == .allowAlways && mayAlwaysAllowApply(to: request)
    }
}

/// A card's answer typed into the chat's message box. Only an exact short
/// answer counts — "allow", "yes", "don't allow", "no" or "always allow",
/// ignoring case and trailing punctuation — and only for the foreground
/// card of the turn that's running: a parked task's card is answered only
/// by its buttons. Anything else is a new message, never swallowed, so a
/// message that merely starts with a yes ("go to my inbox", "sure, what
/// else?") or mentions "always allow" in a sentence approves nothing.
nonisolated enum ElfEffectApprovalTypedAnswer {
    /// The typed allow the pill's hint names, passed into the translated hint as an argument.
    static let typedAllowWord = "allow"
    /// Every typed answer that counts, for checks that no translated text names one.
    static let allTypedAnswers = [typedAllowWord, "yes", "don't allow", "no", "always allow"]

    static func interpret(_ typedText: String, cardOffersAlwaysAllow: Bool) -> ElfEffectApprovalAnswer? {
        switch normalizedAnswer(typedText) {
        case typedAllowWord, "yes":
            return .allowOnce
        case "don't allow", "no":
            return .dontAllow
        case "always allow":
            // The user plainly allowed it; where Always allow isn't offered, that's this once.
            return cardOffersAlwaysAllow ? .allowAlways : .allowOnce
        default:
            return nil
        }
    }

    /// The card a typed message answers, and how: the newest foreground card
    /// on screen (a turn waiting on it), never a parked task's.
    static func cardAnswered(
        byTypedText typedText: String,
        visibleCards: [ElfEffectApprovalCard],
        messageQuotesOutsideText: Bool = false
    ) -> (card: ElfEffectApprovalCard, answer: ElfEffectApprovalAnswer)? {
        // A Services quote is another app's text: it never answers a card.
        guard !messageQuotesOutsideText,
              let newestForegroundCard = visibleCards.last(where: { $0.waitingTaskIdentifier == nil }),
              let typedAnswer = interpret(typedText, cardOffersAlwaysAllow: newestForegroundCard.offersAlwaysAllow) else { return nil }
        return (newestForegroundCard, typedAnswer)
    }

    /// Lowercased, curly apostrophes straightened, inner spaces collapsed,
    /// and trailing punctuation dropped ("Don’t allow." → "don't allow").
    static func normalizedAnswer(_ typedText: String) -> String {
        let trailingPunctuation = CharacterSet(charactersIn: ".!?,;:")
        var normalizedText = typedText
            .lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        while let lastScalar = normalizedText.unicodeScalars.last, trailingPunctuation.contains(lastScalar) {
            normalizedText.removeLast()
            normalizedText = normalizedText.trimmingCharacters(in: .whitespaces)
        }
        return normalizedText
    }
}

/// What carrying out an approved effect came to.
nonisolated struct ElfEffectPerformanceResult: Equatable, Sendable {
    var happened: Bool
    /// What the Elf is told (what was made, or why it couldn't be).
    var resultText: String
    /// What the result carries in from outside (a connector's answer), which marks the turn.
    var influencedBy: Set<ElfChangeLogEntry.Influence> = []
    /// Sent, but no full answer came back (a timeout, a stop, an answer cut off): it may have happened, so the
    /// Elf is told to check before trying again and the action log says so. Only meaningful when `happened` is false.
    var mayHaveHappened = false
    /// Files it changed through the Elf's change list (a protected save), for the chat and Undo.
    var fileChanges: [ElfChangeLogEntry] = []
}

/// Carries out one kind of effect from its approved request, exactly as
/// the card showed it. Each feature registers one with the gate.
@MainActor
protocol ElfEffectPerforming: AnyObject {
    associatedtype Definition: ElfEffectKindDefinition
    /// Checked just before an approved request runs — it may have been
    /// approved long after it was asked (a parked task): nil when it still
    /// can run, else why not, and then nothing runs.
    func preconditionFailure(for payload: Definition.Payload, elf: Elf) async -> String?
    /// Carries out the stored payload, decoded: never anything read back
    /// from the card's text.
    func perform(_ payload: Definition.Payload, approvedRequest: ElfEffectApprovalRequest, elf: Elf) async -> ElfEffectPerformanceResult
}

/// A registered kind as the gate sees it: the definition's pure functions
/// and the performer, behind the stored (encoded) payload and patterns.
@MainActor
struct ElfEffectKindHandler {
    let runsCommands: Bool
    let spokenYesVerbKeywords: [String]
    /// The card's text for a stored payload (its values' hidden characters made visible); nil when it doesn't decode.
    let shownText: (ElfEffectStructuredPayload) -> String?
    let plainWords: (ElfEffectStructuredPayload) -> String?
    let patternCovers: (_ encodedPattern: Data, ElfEffectStructuredPayload) -> Bool
    private(set) var preconditionFailure: (ElfEffectStructuredPayload, Elf) async -> String?
    private(set) var perform: (ElfEffectStructuredPayload, ElfEffectApprovalRequest, Elf) async -> ElfEffectPerformanceResult

    init<Performer: ElfEffectPerforming>(performer: Performer) {
        typealias Definition = Performer.Definition
        self.init(definition: Definition.self)
        // The gate keeps its performers for as long as it lives.
        preconditionFailure = { structuredPayload, elf in
            guard let payload = structuredPayload.decoded(as: Definition.Payload.self) else { return "its details couldn't be read." }
            return await performer.preconditionFailure(for: payload, elf: elf)
        }
        perform = { structuredPayload, approvedRequest, elf in
            guard let payload = structuredPayload.decoded(as: Definition.Payload.self) else {
                return ElfEffectPerformanceResult(happened: false, resultText: "its details couldn't be read, so nothing was done.")
            }
            return await performer.perform(payload, approvedRequest: approvedRequest, elf: elf)
        }
    }

    /// A kind carried out by a screen step of its own (a terminal line's
    /// Return): shown, matched and answered like any card, but nothing here
    /// performs it — the step does, once it's allowed (`askBeforeAScreenStep`).
    init<Definition: ElfEffectKindDefinition>(definitionCarriedOutByAScreenStep definition: Definition.Type) {
        self.init(definition: definition)
        preconditionFailure = { _, _ in nil }
        perform = { _, _, _ in
            ElfEffectPerformanceResult(happened: false, resultText: "this is done by the screen agent's own step, once allowed.")
        }
    }

    /// The definition's pure parts; `preconditionFailure` and `perform` are set by the caller.
    private init<Definition: ElfEffectKindDefinition>(definition: Definition.Type) {
        runsCommands = Definition.runsCommands
        spokenYesVerbKeywords = Definition.spokenYesVerbKeywords
        shownText = { structuredPayload in
            structuredPayload.decoded(as: Definition.Payload.self).map { Definition.displayText(for: $0) }
        }
        plainWords = { structuredPayload in
            structuredPayload.decoded(as: Definition.Payload.self).map { Definition.plainWords(for: $0) }
        }
        patternCovers = { encodedPattern, structuredPayload in
            let jsonDecoder = JSONDecoder()
            jsonDecoder.dateDecodingStrategy = .iso8601
            guard let pattern = try? jsonDecoder.decode(Definition.AlwaysAllowPattern.self, from: encodedPattern),
                  let payload = structuredPayload.decoded(as: Definition.Payload.self) else { return false }
            return Definition.pattern(pattern, covers: payload)
        }
        preconditionFailure = { _, _ in nil }
        perform = { _, _, _ in ElfEffectPerformanceResult(happened: false, resultText: ElfEffectApprovalGate.nothingCarriesThisOutText) }
    }
}

/// A card waiting for the user: a foreground turn's, or a parked task's.
nonisolated struct ElfEffectApprovalCard: Identifiable, Equatable, Sendable {
    let request: ElfEffectApprovalRequest
    /// The task parked on it; nil while a foreground turn waits.
    let waitingTaskIdentifier: UUID?

    var id: UUID { request.id }
    var offersAlwaysAllow: Bool { ElfEffectApprovalPolicy.cardOffersAlwaysAllow(request) }
    var title: String { String(localized: "\(request.elfName) needs your OK", comment: "Approval card title; the Elf's name.") }
    /// What it asks, in the app's language (the English words for a card saved before there were two).
    var shownPlainWords: String { request.shownPlainWords ?? request.plainWords }
    /// What Always allow would cover, shown with its button so the user sees its scope.
    var alwaysAllowScopeText: String? {
        guard offersAlwaysAllow, let alwaysAllowOffer = request.alwaysAllowOffer else { return nil }
        return String(
            localized: "Always allow covers: \(alwaysAllowOffer.label.shownText)",
            comment: "Approval card: what the Always allow button would cover."
        )
    }
    /// Shown when the feature offers Always allow but this turn read something, so the user knows why it's missing.
    var withheldAlwaysAllowNote: String? {
        guard request.alwaysAllowOffer != nil, !offersAlwaysAllow else { return nil }
        return String(
            localized: "Always allow is off here: this chat or task read something from outside (a page, a file, your screen or your data).",
            comment: "Approval card: why Always allow isn't offered."
        )
    }

    /// The card of a task parked on one; nil for any other task.
    static func parkedCard(for elfTask: ElfTask) -> ElfEffectApprovalCard? {
        guard elfTask.status == .needsInput, let parkedRequest = elfTask.pendingEffectApproval else { return nil }
        return ElfEffectApprovalCard(request: parkedRequest, waitingTaskIdentifier: elfTask.id)
    }

    /// Whether the card belongs in the chat on screen: a foreground turn's in
    /// its own chat (an unsaved chat's anywhere), a parked task's in the chat
    /// it came from — else its Elf's own chat, or any main chat for the main Elf.
    func isShown(
        inConversationWithIdentifier conversationIdentifier: UUID,
        conversationElfIdentifier: String?,
        taskOriginConversationIdentifier: UUID?
    ) -> Bool {
        if waitingTaskIdentifier == nil {
            return request.conversationIdentifier.map { $0 == conversationIdentifier } ?? true
        }
        if let taskOriginConversationIdentifier {
            return taskOriginConversationIdentifier == conversationIdentifier
        }
        if request.elfIdentifier == ElfManager.mainElfIdentifier {
            return conversationElfIdentifier == nil
        }
        return conversationElfIdentifier == request.elfIdentifier
    }
}
