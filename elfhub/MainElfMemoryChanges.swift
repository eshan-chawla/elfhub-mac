//
//  MainElfMemoryChanges.swift
//  elfhub
//
//  What the memory keeper may change in user.md, checked in code. The model
//  proposes additions and removals, each with a quote; nothing is kept unless
//  the quote is found in the user's own messages (never the Elf's replies),
//  the fact is one short line, and neither the fact nor the quote holds a key
//  or a personal number.
//

import Foundation

nonisolated enum MainElfMemorySection: String, Codable, Sendable {
    case aboutYou = "about_you"
    case talkedAbout = "talked_about"
}

/// What the model asked to add to and remove from user.md, before the checks.
nonisolated struct MainElfMemoryProposal: Equatable, Sendable {
    nonisolated struct Addition: Equatable, Sendable {
        let section: MainElfMemorySection
        let fact: String
        let quote: String
    }

    nonisolated struct Removal: Equatable, Sendable {
        let fact: String
        let quote: String
    }

    var additions: [Addition]
    var removals: [Removal]

    /// Reads the model's reply leniently: a code fence or words around the
    /// first "{" … last "}" are fine. Nil when there's no usable JSON.
    static func reading(modelReply: String) -> MainElfMemoryProposal? {
        guard let firstBraceIndex = modelReply.firstIndex(of: "{"),
              let lastBraceIndex = modelReply.lastIndex(of: "}"),
              firstBraceIndex < lastBraceIndex else { return nil }
        let jsonText = String(modelReply[firstBraceIndex...lastBraceIndex])
        guard let jsonData = jsonText.data(using: .utf8),
              let jsonObject = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else { return nil }

        let additionDictionaries = jsonObject["add"] as? [[String: Any]] ?? []
        let additions: [Addition] = additionDictionaries.compactMap { additionDictionary in
            guard let sectionName = additionDictionary["section"] as? String,
                  let section = MainElfMemorySection(rawValue: sectionName),
                  let fact = additionDictionary["fact"] as? String,
                  let quote = additionDictionary["quote"] as? String else { return nil }
            return Addition(section: section, fact: fact, quote: quote)
        }

        let removalDictionaries = jsonObject["remove"] as? [[String: Any]] ?? []
        let removals: [Removal] = removalDictionaries.compactMap { removalDictionary in
            guard let fact = removalDictionary["fact"] as? String,
                  let quote = removalDictionary["quote"] as? String else { return nil }
            return Removal(fact: fact, quote: quote)
        }

        return MainElfMemoryProposal(additions: additions, removals: removals)
    }
}

nonisolated enum MainElfMemoryChangeValidator {
    static let maximumFactCharacters = 300
    static let minimumQuoteCharacters = 6

    /// The proposal with every addition and removal that fails a check taken
    /// out. It never receives the Elf's replies, so a quote can only come
    /// from the user's own words.
    static func validated(
        _ proposal: MainElfMemoryProposal,
        usersOwnMessages: [String],
        currentUserNotes: String
    ) -> MainElfMemoryProposal {
        let normalizedCurrentUserNotes = normalized(currentUserNotes)

        let keptAdditions = proposal.additions.filter { addition in
            guard factIsAcceptable(addition.fact) else { return false }
            guard quoteIsInUsersOwnWords(addition.quote, usersOwnMessages: usersOwnMessages) else { return false }
            guard !holdsSomethingMemoryNeverKeeps(addition.fact), !holdsSomethingMemoryNeverKeeps(addition.quote) else { return false }
            return !normalizedCurrentUserNotes.contains(normalized(addition.fact))
        }

        let keptRemovals = proposal.removals.filter { removal in
            quoteIsInUsersOwnWords(removal.quote, usersOwnMessages: usersOwnMessages)
                && !holdsSomethingMemoryNeverKeeps(removal.quote)
        }

        return MainElfMemoryProposal(additions: keptAdditions, removals: keptRemovals)
    }

    /// True when the quote (long enough) appears inside one of the user's own
    /// messages, ignoring case, curly quotes and runs of whitespace.
    static func quoteIsInUsersOwnWords(_ quote: String, usersOwnMessages: [String]) -> Bool {
        let normalizedQuote = normalized(quote)
        guard normalizedQuote.count >= minimumQuoteCharacters else { return false }
        return usersOwnMessages.contains { normalized($0).contains(normalizedQuote) }
    }

    /// Keys, tokens, secret fields, card, health and insurance numbers (the
    /// same check schedules use, which leaves web addresses and phrases like
    /// "does basic stretching" alone), plus emails and phone numbers, which
    /// a schedule may hold but a remembered fact may not. Facts and quotes
    /// are short, so this runs on them directly, never on a whole transcript.
    static func holdsSomethingMemoryNeverKeeps(_ text: String) -> Bool {
        if ElfScheduleTextCheck.holdsASecretOrPersonalNumber(text) { return true }
        let redactedText = ErrorReportRedactor.redacted(text)
        return redactedText.contains(ErrorReportRedactor.Replacement.email)
            || redactedText.contains(ErrorReportRedactor.Replacement.phoneNumber)
    }

    private static func factIsAcceptable(_ fact: String) -> Bool {
        let trimmedFact = fact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFact.isEmpty, trimmedFact.count < maximumFactCharacters else { return false }
        return !trimmedFact.contains(where: \.isNewline)
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
