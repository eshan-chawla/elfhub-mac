//
//  StreamSearchBar.swift
//  elfhub
//
//  The stream's header band: the Elf's name and a magnifier. Clicking the
//  magnifier (or ⌘F) turns the band into a search field over every Elf's
//  stream (`StreamSearchModel`: debounced, at most 50 hits, newest first);
//  the results list hangs under the band, and choosing one selects its Elf
//  (when switching is allowed, else it says why) and reveals the message.
//  Esc or clearing the field closes it. Also the stream's quiet day and
//  session dividers (`StreamDivider`).
//

import Combine
import SwiftUI

extension ElfStreamSearchHit: Identifiable {
    /// A message is found once, so its identifier names its hit.
    var id: UUID { messageIdentifier }
}

// MARK: - The search model

/// The top band's search over every Elf's stream. Pure state: the searching and the revealing are given to it, so its
/// open, debounce, close and choose rules are checked on their own.
@MainActor
final class StreamSearchModel: ObservableObject {
    /// The most results the list shows, newest first.
    nonisolated static let maximumHitCount = 50
    /// How long typing must pause before the words are searched.
    nonisolated static let defaultDebounceInterval: Duration = .milliseconds(250)

    /// Whether the band shows the field (and the results under it) instead of the Elf's name.
    @Published private(set) var isOpen = false
    /// What is typed in the field. Typing searches after a pause; clearing the field closes it.
    @Published var words: String = "" {
        didSet { wordsDidChange(previousWords: oldValue) }
    }
    /// The newest results first, at most `maximumHitCount`.
    @Published private(set) var hits: [ElfStreamSearchHit] = []
    /// The words the shown `hits` were found for: nil while nothing was searched yet for what's typed.
    @Published private(set) var searchedWords: String?
    /// Why the chosen result couldn't be opened (a reply or screen work is running), shown above the results until
    /// the user types again.
    @Published private(set) var choiceRefusalMessage: String?

    private let searchStreams: (_ words: String, _ limit: Int) async -> [ElfStreamSearchHit]
    private let revealHit: (_ hit: ElfStreamSearchHit) async -> SelectedElfStore.SelectionRefusal?
    private let debounceInterval: Duration
    private var pendingSearchTask: Task<Void, Never>?

    init(
        searchStreams: @escaping (_ words: String, _ limit: Int) async -> [ElfStreamSearchHit],
        revealHit: @escaping (_ hit: ElfStreamSearchHit) async -> SelectedElfStore.SelectionRefusal?,
        debounceInterval: Duration = StreamSearchModel.defaultDebounceInterval
    ) {
        self.searchStreams = searchStreams
        self.revealHit = revealHit
        self.debounceInterval = debounceInterval
    }

    /// The search over every Elf on the roster, revealing a chosen message in the chat's view model.
    static func searchingEveryElf(for textChatViewModel: TextChatViewModel) -> StreamSearchModel {
        StreamSearchModel(
            searchStreams: { [weak textChatViewModel] words, limit in
                guard let textChatViewModel else { return [] }
                return await searchEveryElf(
                    words: words,
                    limit: limit,
                    streamLibrary: textChatViewModel.streamLibrary,
                    rosterElfIdentifiers: textChatViewModel.rosterElfIdentifiers
                )
            },
            revealHit: { [weak textChatViewModel] hit in
                await textChatViewModel?.reveal(messageIdentifier: hit.messageIdentifier, inElf: hit.elfIdentifier)
            }
        )
    }

    /// Every Elf still on the roster, newest first; an Elf that's gone (or the tour's stream) is never searched.
    static func searchEveryElf(
        words: String,
        limit: Int,
        streamLibrary: ElfStreamLibrary,
        rosterElfIdentifiers: [String]
    ) async -> [ElfStreamSearchHit] {
        await streamLibrary.search(words: words, elfIdentifiers: rosterElfIdentifiers, limit: limit)
    }

    /// The magnifier or ⌘F: the band becomes an empty field.
    func open() {
        guard !isOpen else { return }
        isOpen = true
        choiceRefusalMessage = nil
    }

    /// Esc, clearing the field or a result opened: the band shows the Elf's name again and a search still waiting
    /// never lands.
    func close() {
        guard isOpen else { return }
        isOpen = false
        pendingSearchTask?.cancel()
        pendingSearchTask = nil
        words = ""
        hits = []
        searchedWords = nil
        choiceRefusalMessage = nil
    }

    /// A result clicked (or the first one, on Return): its Elf is selected and the message revealed, then the field
    /// closes. Refused (a reply or screen work is running), the field stays open and says why.
    func choose(_ hit: ElfStreamSearchHit) async {
        if let selectionRefusal = await revealHit(hit) {
            choiceRefusalMessage = selectionRefusal.explanation
            return
        }
        close()
    }

    /// The search waiting for its pause, run to its end (tests).
    func waitForPendingSearch() async {
        await pendingSearchTask?.value
    }

    private func wordsDidChange(previousWords: String) {
        guard isOpen, words != previousWords else { return }
        choiceRefusalMessage = nil
        pendingSearchTask?.cancel()
        pendingSearchTask = nil
        if words.isEmpty {
            close()
            return
        }
        let trimmedWords = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWords.isEmpty else {
            hits = []
            searchedWords = nil
            return
        }
        let debounceInterval = debounceInterval
        pendingSearchTask = Task { [weak self] in
            try? await Task.sleep(for: debounceInterval)
            guard !Task.isCancelled, let self else { return }
            let foundHits = await self.searchStreams(trimmedWords, Self.maximumHitCount)
            guard !Task.isCancelled, self.isOpen else { return }
            self.hits = Array(foundHits.prefix(Self.maximumHitCount))
            self.searchedWords = trimmedWords
        }
    }
}

// MARK: - The band's field and results

/// The field the band turns into: focused as it opens, Esc closes it, Return opens the first result.
struct StreamSearchField: View {
    @ObservedObject var searchModel: StreamSearchModel
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            let searchFieldName = String(
                localized: "Search every Elf",
                comment: "The chat's top-band search field: its name for VoiceOver."
            )
            let searchFieldExample = String(
                localized: "hotel in Porto",
                comment: "The chat's top-band search field: an example of words to search for, shown while it is empty."
            )
            TextField(searchFieldName, text: $searchModel.words, prompt: DS.noFieldPrompt)
                .dsFieldExample(searchFieldExample, isShown: searchModel.words.isEmpty)
                .accessibilityLabel(searchFieldName)
                .dsFieldChrome(hasSearchGlyph: true, focusState: $isFieldFocused)
                .autocorrectionDisabled()
                .onSubmit {
                    guard let firstHit = searchModel.hits.first else { return }
                    Task { await searchModel.choose(firstHit) }
                }
                .onExitCommand { searchModel.close() }
                .onAppear { isFieldFocused = true }
            Button {
                searchModel.close()
            } label: {
                Image(systemName: "xmark")
            }
            .dsIconButtonStyle(size: 24, tooltip: String(localized: "Close search", comment: "Tooltip of the button that closes the chat's top-band search."), tooltipAlignment: .trailing)
        }
    }
}

/// The results under the band: the Elf, the date and a snippet with the match in bold, newest first.
struct StreamSearchResultsList: View {
    @ObservedObject var searchModel: StreamSearchModel
    /// The name shown for an Elf's identifier.
    let elfName: (String) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let choiceRefusalMessage = searchModel.choiceRefusalMessage {
                Text(choiceRefusalMessage)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, DS.Spacing.md)
                    .padding(.vertical, DS.Spacing.sm)
                Divider().background(DS.Colors.borderSubtle)
            }
            if searchModel.hits.isEmpty {
                if searchModel.searchedWords != nil {
                    Text("No messages found", comment: "Shown under the chat's top-band search when nothing matched.")
                        .font(DS.Typography.small)
                        .foregroundColor(DS.Colors.textTertiary)
                        .padding(DS.Spacing.md)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(searchModel.hits) { hit in
                            StreamSearchResultRow(hit: hit, elfName: elfName(hit.elfIdentifier)) {
                                Task { await searchModel.choose(hit) }
                            }
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                .fill(DS.Colors.surface1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous))
        .dsShadow(.medium)
    }
}

private struct StreamSearchResultRow: View {
    let hit: ElfStreamSearchHit
    let elfName: String
    let onChoose: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onChoose) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DS.Spacing.sm) {
                    Text(verbatim: elfName)
                        .font(DS.Typography.smallMedium)
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(hit.createdAt, format: .dateTime.day().month(.abbreviated).year().hour().minute())
                        .font(DS.Typography.small)
                        .foregroundColor(DS.Colors.textTertiary)
                        .lineLimit(1)
                }
                Text(Self.snippetWithMatchesInBold(hit))
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textSecondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .help(hit.snippet)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DS.Spacing.md)
            .padding(.vertical, DS.Spacing.sm)
            .background(isHovered ? DS.Colors.surface2 : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .onHover { hovering in isHovered = hovering }
    }

    static func snippetWithMatchesInBold(_ hit: ElfStreamSearchHit) -> AttributedString {
        var snippetText = AttributedString(hit.snippet)
        for matchedRange in hit.matchedRanges {
            guard let attributedRange = Range(matchedRange, in: snippetText) else { continue }
            snippetText[attributedRange].inlinePresentationIntent = .stronglyEmphasized
        }
        return snippetText
    }
}

// MARK: - Dividers

/// The quiet line before a message that starts a day (the date) or a new session of the same day (the time).
enum StreamDivider: Equatable {
    case day(Date)
    case session(Date)

    /// A day divider before the first message and each message on a later day than the one before it; a session
    /// divider before a message whose session differs from the one before it on the same day. A message whose session
    /// isn't known yet (said just now) draws none.
    static func divider(
        beforeMessageAt messageDate: Date,
        inSession sessionIdentifier: UUID?,
        previousMessageAt previousMessageDate: Date?,
        previousSession previousSessionIdentifier: UUID?,
        calendar: Calendar = .current
    ) -> StreamDivider? {
        guard let previousMessageDate else { return .day(messageDate) }
        if !calendar.isDate(messageDate, inSameDayAs: previousMessageDate) {
            return .day(messageDate)
        }
        if let sessionIdentifier, let previousSessionIdentifier, sessionIdentifier != previousSessionIdentifier {
            return .session(messageDate)
        }
        return nil
    }
}

struct StreamDividerView: View {
    let divider: StreamDivider

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            line
            label
                .font(DS.Typography.small)
                .foregroundColor(DS.Colors.textTertiary)
                .lineLimit(1)
                .fixedSize()
            line
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var line: some View {
        Rectangle()
            .fill(DS.Colors.borderSubtle)
            .frame(height: 1)
    }

    @ViewBuilder
    private var label: some View {
        switch divider {
        case .day(let dayDate):
            if Calendar.current.isDateInToday(dayDate) {
                Text("Today", comment: "Day divider in an Elf's stream: messages from today follow.")
            } else if Calendar.current.isDateInYesterday(dayDate) {
                Text("Yesterday", comment: "Day divider in an Elf's stream: messages from yesterday follow.")
            } else {
                Text(dayDate, format: .dateTime.weekday(.wide).day().month(.wide).year())
            }
        case .session(let sessionStartDate):
            Text(sessionStartDate, format: .dateTime.hour().minute())
        }
    }
}
