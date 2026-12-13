//
//  DictationSnippets.swift
//  elfhub
//
//  Spoken snippets (Settings › Controls › Dictate into any app): a phrase
//  the user says while dictating, like "my address", typed as the text they
//  saved for it. Kept on this Mac only, next to Words to recognize. The
//  phrases go to speech recognition with the user's words (keyterms) for
//  Dictate takes; talking to an Elf never expands them.
//
//  A take is expanded after cleanup, so the model only ever sees the phrase
//  and the saved text is typed exactly as saved. If cleanup lost a phrase
//  that was said, the words as heard are expanded and typed instead.
//

import Combine
import Foundation

struct DictationSnippet: Codable, Equatable, Identifiable {
    var id: UUID
    /// What the user says.
    var trigger: String
    /// What's typed for it.
    var expansion: String

    init(id: UUID = UUID(), trigger: String, expansion: String) {
        self.id = id
        self.trigger = trigger
        self.expansion = expansion
    }
}

/// Finds the phrases in a take and puts in their text. Pure.
enum DictationSnippetExpander {
    struct Expansion: Equatable {
        let text: String
        /// How many phrases were found.
        let expandedCount: Int
    }

    /// Between a phrase's words, the recognizer may put a space, comma or
    /// hyphen ("sign off", "sign, off", "sign-off").
    private static let wordSeparatorPattern = "[\\s,\\-]+"
    private static let wordSeparatorCharacters = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",-"))

    private static func triggerPattern(for trigger: String) -> String? {
        let triggerWords = trigger.components(separatedBy: wordSeparatorCharacters).filter { !$0.isEmpty }
        guard !triggerWords.isEmpty else { return nil }
        let escapedWords = triggerWords.map(NSRegularExpression.escapedPattern(for:))
        // Whole words only: "sig" isn't found in "signature".
        return "(?<![\\p{L}\\p{N}])" + escapedWords.joined(separator: wordSeparatorPattern) + "(?![\\p{L}\\p{N}])"
    }

    /// One pass over the text, longer phrases first where two could start
    /// at the same word, so a saved text is never searched again.
    static func expanded(_ text: String, snippets: [DictationSnippet]) -> Expansion {
        let snippetsWithPatterns = snippets
            .sorted { $0.trigger.count > $1.trigger.count }
            .compactMap { snippet in triggerPattern(for: snippet.trigger).map { (snippet, $0) } }
        guard !snippetsWithPatterns.isEmpty else { return Expansion(text: text, expandedCount: 0) }

        let combinedPattern = snippetsWithPatterns.map { "(\($0.1))" }.joined(separator: "|")
        guard let combinedExpression = try? NSRegularExpression(pattern: combinedPattern, options: [.caseInsensitive]) else {
            return Expansion(text: text, expandedCount: 0)
        }
        let textAsNSString = text as NSString
        let matches = combinedExpression.matches(in: text, range: NSRange(location: 0, length: textAsNSString.length))
        guard !matches.isEmpty else { return Expansion(text: text, expandedCount: 0) }

        var expandedText = ""
        var copiedUpToLocation = 0
        for match in matches {
            // The capture group that matched says which phrase it was.
            guard let snippetIndex = (0..<snippetsWithPatterns.count).first(where: { match.range(at: $0 + 1).location != NSNotFound }) else {
                continue
            }
            expandedText += textAsNSString.substring(with: NSRange(location: copiedUpToLocation, length: match.range.location - copiedUpToLocation))
            expandedText += snippetsWithPatterns[snippetIndex].0.expansion
            copiedUpToLocation = match.range.location + match.range.length
        }
        expandedText += textAsNSString.substring(from: copiedUpToLocation)
        return Expansion(text: expandedText, expandedCount: matches.count)
    }

    /// The text to type: the cleaned words expanded, or the words as heard
    /// expanded when cleanup lost a phrase.
    static func textToType(rawTranscript: String, cleanedText: String?, snippets: [DictationSnippet]) -> String {
        guard !snippets.isEmpty else { return cleanedText ?? rawTranscript }
        let rawExpansion = expanded(rawTranscript, snippets: snippets)
        guard let cleanedText else { return rawExpansion.text }
        let cleanedExpansion = expanded(cleanedText, snippets: snippets)
        if cleanedExpansion.expandedCount < rawExpansion.expandedCount {
            print("[Spoken snippets] Cleanup lost a phrase; typing the words as heard, expanded.")
            return rawExpansion.text
        }
        return cleanedExpansion.text
    }
}

/// The user's snippets, in a file on this Mac (a throwaway folder in the
/// unit-test host).
@MainActor
final class DictationSnippetStore: ObservableObject {
    static let shared = DictationSnippetStore(storageDirectoryURL: TranscriptionVocabularyStore.defaultStorageDirectoryURL)

    nonisolated static let maximumSnippetCount = 100

    @Published private(set) var snippets: [DictationSnippet]

    private let storageFileURL: URL

    init(storageDirectoryURL: URL) {
        storageFileURL = storageDirectoryURL.appendingPathComponent("dictation-snippets.json")
        if let savedData = try? Data(contentsOf: storageFileURL),
           let savedSnippets = try? JSONDecoder().decode([DictationSnippet].self, from: savedData) {
            snippets = Self.cleanedSnippets(savedSnippets)
        } else {
            snippets = []
        }
    }

    /// The phrases, for speech recognition's keyterms.
    var triggers: [String] {
        snippets.map(\.trigger)
    }

    func setSnippets(_ editedSnippets: [DictationSnippet]) {
        snippets = Self.cleanedSnippets(editedSnippets)
        do {
            try FileManager.default.createDirectory(at: storageFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snippets).write(to: storageFileURL, options: .atomic)
        } catch {
            print("[Spoken snippets] Couldn't save them: \(error.localizedDescription)")
        }
    }

    /// Trimmed; a snippet without a phrase or text, a phrase said already
    /// (ignoring case), or one too long for speech recognition's keyterms
    /// left out; at most 100. Pure.
    nonisolated static func cleanedSnippets(_ editedSnippets: [DictationSnippet]) -> [DictationSnippet] {
        var seenLowercasedTriggers = Set<String>()
        var cleanedSnippets: [DictationSnippet] = []
        for editedSnippet in editedSnippets {
            let trimmedTrigger = editedSnippet.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedExpansion = editedSnippet.expansion.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTrigger.isEmpty, !trimmedExpansion.isEmpty,
                  trimmedTrigger.count <= TranscriptionVocabularyStore.maximumWordLength,
                  seenLowercasedTriggers.insert(trimmedTrigger.lowercased()).inserted else {
                continue
            }
            cleanedSnippets.append(DictationSnippet(id: editedSnippet.id, trigger: trimmedTrigger, expansion: trimmedExpansion))
            if cleanedSnippets.count == maximumSnippetCount { break }
        }
        return cleanedSnippets
    }
}
