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
    static let minimumQuoteWordCount = 3
    static let minimumQuoteCharacters = 12
    static let minimumSharedWordCharacters = 4
    /// A longer message is likely pasted material (an article, a page), not
    /// something the user said, so it can back no quote.
    static let maximumQuotableMessageCharacters = 2_000

    /// The proposal with every addition and removal that fails a check taken
    /// out. It never receives the Elf's replies, so a quote can only come
    /// from the user's own words.
    static func validated(
        _ proposal: MainElfMemoryProposal,
        usersOwnMessages: [String],
        currentUserNotes: String
    ) -> MainElfMemoryProposal {

        let keptAdditions = proposal.additions.filter { addition in
            guard factIsAcceptable(addition.fact) else { return false }
            let backingMessages = messagesBackingQuote(addition.quote, usersOwnMessages: usersOwnMessages)
            guard !backingMessages.isEmpty else { return false }
            guard !holdsSomethingMemoryNeverKeeps(addition.fact), !holdsSomethingMemoryNeverKeeps(addition.quote) else { return false }
            // Additions only: a removal's quote may contradict its line.
            guard factSharesAWord(addition.fact, withAnyOf: backingMessages) else { return false }
            return !containsAsWholeWords(addition.fact, in: currentUserNotes)
        }

        let keptRemovals = proposal.removals.filter { removal in
            quoteIsInUsersOwnWords(removal.quote, usersOwnMessages: usersOwnMessages)
                && !holdsSomethingMemoryNeverKeeps(removal.quote)
        }

        return MainElfMemoryProposal(additions: keptAdditions, removals: keptRemovals)
    }

    /// The user's own messages that back the quote: short enough not to be
    /// pasted material, and holding every word of the quote, in order, next
    /// to each other, as whole words. The quote must have at least three
    /// words or twelve characters, so "thanks" or "help me" backs nothing.
    static func messagesBackingQuote(_ quote: String, usersOwnMessages: [String]) -> [String] {
        // Only the quote's words count toward its length, so punctuation
        // padding ("help me!!!!!") can't make a short quote long enough.
        let quoteWords = words(in: normalized(quote))
        guard quoteWords.count >= minimumQuoteWordCount
            || quoteWords.joined(separator: " ").count >= minimumQuoteCharacters else { return [] }
        return usersOwnMessages.filter { message in
            message.count <= maximumQuotableMessageCharacters && containsAsWholeWords(quote, in: message)
        }
    }

    /// True when the quote is backed by one of the user's own messages.
    static func quoteIsInUsersOwnWords(_ quote: String, usersOwnMessages: [String]) -> Bool {
        !messagesBackingQuote(quote, usersOwnMessages: usersOwnMessages).isEmpty
    }

    /// True when at least one significant word of the fact matches a word of
    /// one of the messages, so a fact can't be unrelated to what was quoted.
    static func factSharesAWord(_ fact: String, withAnyOf messages: [String]) -> Bool {
        let factWords = significantWords(of: fact)
        guard !factWords.isEmpty else { return false }
        return messages.contains { message in
            let messageWords = words(in: normalized(message))
            return factWords.contains { factWord in
                messageWords.contains { messageWord in wordsMatch(factWord, messageWord) }
            }
        }
    }

    /// True when every word of the fact of two or more characters, except
    /// those on `wordsRememberMayAddAfterOutsideContent`, is a word of the
    /// message or its inflection ("lives" for "live"): after outside text was
    /// read, the fact may carry only what the user said, never words that
    /// text could have slipped in. A fact with no word to check is refused.
    static func factUsesOnlyTheWords(of message: String, fact: String) -> Bool {
        let factWords = words(in: normalized(fact)).filter {
            $0.count >= 2 && !wordsRememberMayAddAfterOutsideContent.contains($0)
        }
        guard !factWords.isEmpty else { return false }
        let messageWords = words(in: normalized(message))
        return factWords.allSatisfy { factWord in
            messageWords.contains { messageWord in wordsAreTheSameOrInflections(factWord, messageWord) }
        }
    }

    /// Everyday English words that tie a fact to nothing ("is", "this",
    /// "please"): they are never significant when tying a fact to a message
    /// (rule 4). After outside content they still need matching, except
    /// those on `wordsRememberMayAddAfterOutsideContent`.
    private static let wordsThatTieNothing: Set<String> = [
        "a", "an", "the", "and", "or", "but", "of", "to", "in", "on", "at", "by", "for", "with", "from", "about", "as",
        "is", "are", "was", "were", "be", "been", "has", "have", "had", "do", "does", "did", "it", "its", "this", "that",
        "these", "those", "there", "their", "they", "them", "i", "me", "my", "you", "your", "we", "our", "he", "she",
        "his", "her", "not", "no", "so", "just", "also", "very", "will", "would", "could", "should", "can", "please",
        "what", "when", "which", "who", "how",
    ]

    /// The only words `remember` may add after outside content, so "live"
    /// can become "lives" and "am" can become "is". Negations, pronouns and
    /// modals are left out: adding them changes what the user said.
    private static let wordsRememberMayAddAfterOutsideContent: Set<String> = [
        "a", "an", "the", "and", "it", "its",
        "of", "to", "in", "on", "at", "by", "for", "with", "from", "about", "as",
        "is", "are", "was", "were", "be", "been", "has", "have", "had", "do", "does", "did",
    ]

    /// The fact's words that are not everyday words, of four or more
    /// characters; a fact with none ("has a dog") uses those of two or more.
    /// A fact with none at all has nothing to tie it, so it is refused.
    private static func significantWords(of fact: String) -> [String] {
        let uncommonWords = words(in: normalized(fact)).filter { $0.count >= 2 && !wordsThatTieNothing.contains($0) }
        let longUncommonWords = uncommonWords.filter { $0.count >= minimumSharedWordCharacters }
        return longUncommonWords.isEmpty ? uncommonWords : longUncommonWords
    }

    /// Equal, or one is the other plus one ending of an inflection. Stricter
    /// than `wordsMatch`, which would let "home" stand for "homeless".
    private static func wordsAreTheSameOrInflections(_ firstWord: String, _ secondWord: String) -> Bool {
        let shorterWord = firstWord.count <= secondWord.count ? firstWord : secondWord
        let longerWord = firstWord.count <= secondWord.count ? secondWord : firstWord
        guard longerWord.hasPrefix(shorterWord) else { return false }
        let ending = String(longerWord.dropFirst(shorterWord.count))
        return ["", "s", "es", "d", "ed", "ing"].contains(ending)
    }

    /// Equal, or both long enough and one starting the other ("likes" and "like").
    private static func wordsMatch(_ firstWord: String, _ secondWord: String) -> Bool {
        if firstWord == secondWord { return true }
        guard firstWord.count >= minimumSharedWordCharacters, secondWord.count >= minimumSharedWordCharacters else { return false }
        return firstWord.hasPrefix(secondWord) || secondWord.hasPrefix(firstWord)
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

    /// True when the phrase's words appear in order, next to each other, as
    /// whole words of the text ("tea" is not in "team", "likes cilantro" is
    /// not in "dislikes cilantro"). Case, curly quotes and spacing are ignored.
    static func containsAsWholeWords(_ phrase: String, in text: String) -> Bool {
        let phraseWords = words(in: normalized(phrase))
        let textWords = words(in: normalized(text))
        guard !phraseWords.isEmpty, textWords.count >= phraseWords.count else { return false }
        return (0...(textWords.count - phraseWords.count)).contains { startIndex in
            Array(textWords[startIndex..<(startIndex + phraseWords.count)]) == phraseWords
        }
    }

    /// Words by the system's word breaks, so accents ("café"), apostrophes
    /// ("i'm") and scripts without ASCII letters (Cyrillic, Chinese, Arabic)
    /// all work; `UtteranceWords` only knows a-z and is for English wording.
    private static func words(in normalizedText: String) -> [String] {
        var foundWords: [String] = []
        normalizedText.enumerateSubstrings(in: normalizedText.startIndex..., options: .byWords) { word, _, _, _ in
            if let word { foundWords.append(word) }
        }
        return foundWords
    }

    private static func factIsAcceptable(_ fact: String) -> Bool {
        let trimmedFact = fact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFact.isEmpty, trimmedFact.count < maximumFactCharacters else { return false }
        return !trimmedFact.contains(where: \.isNewline)
    }

    /// One normalization for quotes and removals alike: lowercase, curly
    /// quotes straight, whitespace collapsed.
    static func normalized(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

// MARK: - Writing the checked changes into user.md

/// Where a line the keeper wrote came from, kept per Mac (never in user.md's
/// text beyond the short comment) so the memory card can show it.
nonisolated struct MainElfMemoryLineRecord: Codable, Equatable, Sendable {
    let conversationTitle: String?
    let date: Date
    let quote: String
}

/// Applies validated additions and removals to user.md. It only adds lines,
/// each with a comment saying where it came from, and removes only a line it
/// wrote itself (its hash is in `keeperWrittenLines`) that nobody has changed
/// since: lines the user or the Elf wrote are never the keeper's to remove.
nonisolated enum MainElfMemoryEditor {
    /// The most lines of its own the keeper leaves under "What we've talked about".
    static let talkedAboutKeptKeeperLineCount = 40

    /// `<!-- from “Trip plans”, 2026-12-12 -->`, or `<!-- from a chat, … -->`
    /// when the chat has no title of its own.
    static func sourceComment(conversationTitle: String?, date: Date, timeZone: TimeZone = .current) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.calendar = Calendar(identifier: .gregorian)
        dateFormatter.timeZone = timeZone
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let dateText = dateFormatter.string(from: date)

        let safeTitle = lineSafeText(conversationTitle ?? "")
        let hasRealTitle = !safeTitle.isEmpty && safeTitle != ChatConversation.untitledConversationTitle
        if hasRealTitle {
            return "<!-- from \u{201C}\(safeTitle)\u{201D}, \(dateText) -->"
        }
        return "<!-- from a chat, \(dateText) -->"
    }

    /// The notes with the changes applied, and the keeper's records to save;
    /// nil when nothing would change or the additions can't fit.
    static func applying(
        _ changes: MainElfMemoryProposal,
        to userNotes: String,
        conversationTitle: String?,
        date: Date,
        keeperWrittenLines: [String: MainElfMemoryLineRecord],
        characterLimit: Int,
        timeZone: TimeZone = .current
    ) -> (userNotes: String, keeperWrittenLines: [String: MainElfMemoryLineRecord])? {
        // Windows line endings would leave a "\r" on every line, so headings wouldn't match and would be added again.
        let userNotes = userNotes.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var noteLines = userNotes.components(separatedBy: "\n")
        var records = keeperWrittenLines
        let aboutYouHeading = MainElfMemoryPlanner.aboutYouHeading
        let talkedAboutHeading = MainElfMemoryPlanner.talkedAboutHeading

        // 1. Both headings must exist.
        if headingIndex(of: talkedAboutHeading, in: noteLines) == nil {
            removeTrailingBlankLines(from: &noteLines)
            noteLines.append(contentsOf: ["", talkedAboutHeading, ""])
        }
        if headingIndex(of: aboutYouHeading, in: noteLines) == nil {
            if let talkedAboutIndex = headingIndex(of: talkedAboutHeading, in: noteLines) {
                noteLines.insert(contentsOf: [aboutYouHeading, ""], at: talkedAboutIndex)
            } else {
                noteLines.append(contentsOf: ["", aboutYouHeading, ""])
            }
        }

        // 2. Removals: only a keeper-written line that is still exactly as written.
        for removal in changes.removals {
            let normalizedRemovedFact = MainElfMemoryChangeValidator.normalized(lineSafeText(textWithoutComment(of: removal.fact)))
            guard let lineIndex = noteLines.firstIndex(where: { noteLine in
                let trimmedLine = noteLine.trimmingCharacters(in: .whitespaces)
                guard trimmedLine.hasPrefix("- "), records[lineHash(trimmedLine)] != nil else { return false }
                return MainElfMemoryChangeValidator.normalized(textWithoutComment(of: trimmedLine)) == normalizedRemovedFact
            }) else { continue }
            records[lineHash(noteLines[lineIndex].trimmingCharacters(in: .whitespaces))] = nil
            noteLines.remove(at: lineIndex)
        }

        // 3. Additions, each with its source comment and a record.
        let comment = sourceComment(conversationTitle: conversationTitle, date: date, timeZone: timeZone)
        var addedLines: [(section: MainElfMemorySection, line: String)] = []
        for addition in changes.additions {
            let safeFact = lineSafeText(addition.fact)
            guard !safeFact.isEmpty else { continue }
            let newLine = "- \(safeFact) \(comment)"
            records[lineHash(newLine)] = MainElfMemoryLineRecord(conversationTitle: conversationTitle, date: date, quote: addition.quote)
            addedLines.append((addition.section, newLine))
            insert(newLine, into: addition.section, of: &noteLines)
        }

        // 4. Keep only the newest 40 of the keeper's own talked-about lines.
        while let bottomLineIndex = talkedAboutKeeperLineIndices(in: noteLines, records: records).last,
              talkedAboutKeeperLineIndices(in: noteLines, records: records).count > talkedAboutKeptKeeperLineCount {
            noteLines.remove(at: bottomLineIndex)
        }

        // 5. Over the limit: take back the newest additions, talked-about first. A file that was already
        // longer than the limit (edited outside the app) may stay as long as it is, so removals still go
        // through; only a write that makes it longer is refused.
        let allowedCharacterCount = max(characterLimit, userNotes.count)
        func joinedNotes() -> String {
            var lines = noteLines
            removeTrailingBlankLines(from: &lines)
            return lines.joined(separator: "\n") + "\n"
        }
        let removalOrder = addedLines.filter { $0.section == .talkedAbout }.reversed()
            + addedLines.filter { $0.section == .aboutYou }.reversed()
        var remainingRemovalOrder = Array(removalOrder).makeIterator()
        while joinedNotes().count > allowedCharacterCount {
            guard let lineToTakeBack = remainingRemovalOrder.next() else { return nil }
            if let lineIndex = noteLines.firstIndex(of: lineToTakeBack.line) {
                noteLines.remove(at: lineIndex)
                records[lineHash(lineToTakeBack.line)] = nil
            }
        }

        // 6. Records only for lines still in the file.
        let remainingLineHashes = Set(noteLines.map { lineHash($0.trimmingCharacters(in: .whitespaces)) })
        records = records.filter { remainingLineHashes.contains($0.key) }

        let updatedUserNotes = joinedNotes()
        let notesUnchanged = updatedUserNotes.trimmingCharacters(in: .whitespacesAndNewlines)
            == userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if notesUnchanged { return nil }
        return (updatedUserNotes, records)
    }

    // MARK: - Helpers

    /// A fact or title as it may sit in a line with an HTML comment: no "--"
    /// (which ends or breaks a comment) and no angle brackets, on one line.
    private static func lineSafeText(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .replacingOccurrences(of: "--", with: "\u{2014}")
            .replacingOccurrences(of: "<", with: "")
            .replacingOccurrences(of: ">", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    static func lineHash(_ trimmedLine: String) -> String {
        ElfChangeLog.sha256(of: Data(trimmedLine.utf8))
    }

    /// A list line's (or a model's copy of it) text without its leading "- "
    /// and its trailing source comment.
    static func textWithoutComment(of lineText: String) -> String {
        var text = lineText.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("- ") { text = String(text.dropFirst(2)) }
        if text.hasSuffix("-->"), let commentStart = text.range(of: "<!--", options: .backwards) {
            text = String(text[..<commentStart.lowerBound])
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    private static func headingIndex(of heading: String, in noteLines: [String]) -> Int? {
        noteLines.firstIndex { $0.trimmingCharacters(in: .whitespaces) == heading }
    }

    private static func removeTrailingBlankLines(from noteLines: inout [String]) {
        while let lastLine = noteLines.last, lastLine.trimmingCharacters(in: .whitespaces).isEmpty {
            noteLines.removeLast()
        }
    }

    /// The lines after a heading up to the next heading, as indices.
    private static func sectionLineRange(of heading: String, in noteLines: [String]) -> Range<Int>? {
        guard let headingLineIndex = headingIndex(of: heading, in: noteLines) else { return nil }
        let firstLineIndex = headingLineIndex + 1
        let endLineIndex = noteLines[firstLineIndex...].firstIndex { $0.hasPrefix("#") } ?? noteLines.count
        return firstLineIndex..<endLineIndex
    }

    private static func insert(_ newLine: String, into section: MainElfMemorySection, of noteLines: inout [String]) {
        switch section {
        case .talkedAbout:
            guard let range = sectionLineRange(of: MainElfMemoryPlanner.talkedAboutHeading, in: noteLines) else { return }
            noteLines.insert(newLine, at: range.lowerBound)
        case .aboutYou:
            guard let range = sectionLineRange(of: MainElfMemoryPlanner.aboutYouHeading, in: noteLines) else { return }
            let lastFilledLineIndex = range.last { !noteLines[$0].trimmingCharacters(in: .whitespaces).isEmpty }
            noteLines.insert(newLine, at: (lastFilledLineIndex ?? range.lowerBound - 1) + 1)
        }
    }

    private static func talkedAboutKeeperLineIndices(
        in noteLines: [String],
        records: [String: MainElfMemoryLineRecord]
    ) -> [Int] {
        guard let range = sectionLineRange(of: MainElfMemoryPlanner.talkedAboutHeading, in: noteLines) else { return [] }
        return range.filter { records[lineHash(noteLines[$0].trimmingCharacters(in: .whitespaces))] != nil }
    }
}
