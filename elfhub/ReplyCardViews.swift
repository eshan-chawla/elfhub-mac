//
//  ReplyCardViews.swift
//  elfhub
//
//  How reply cards look (ReplyCard.swift has the kinds and the parser).
//  The frame, headings, ticks and buttons follow the design system; what the
//  Elf wrote inside is its content, always drawn as plain text: no HTML, no
//  links inside the text, no images inside the text, and nothing is ever
//  fetched. A files card opens only files `ElfHome` allows
//  (`ReplyCardFileLocator`), checked again at each click; a picture card
//  shows only a picture file `ElfHome` reads from the same places; a source
//  card opens its address only when clicked. Cards on screen
//  (ScreenCardPanelManager.swift) draw the same content inside their own
//  window (`ReplyCardContentView`).
//

import AppKit
import Charts
import ImageIO
import SwiftUI

// MARK: - A reply with cards

/// An Elf's reply as the chat draws it: its markdown as before
/// (`NotepadContentView`, `.chatReply`), with each card in its place. A
/// reply without cards is drawn exactly as it always was. The segments come
/// parsed (`ReplyCardSegmentsCache`), never parsed again while drawing.
struct ReplyMarkdownWithCardsView: View {
    let replySegments: [IdentifiedReplyMarkdownSegment]
    let fileLocator: ReplyCardFileLocator
    /// A chat reply, or a task's result page (ElfResultPageViews).
    var cardPlace: ReplyCardPlace = .chat

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(replySegments) { identifiedSegment in
                switch identifiedSegment.segment {
                case let .markdown(lines):
                    NotepadContentView(markdownLines: lines, textStyle: .chatReply)
                case let .card(replyCard):
                    ReplyCardView(replyCard: replyCard, fileLocator: fileLocator, cardPlace: cardPlace)
                }
            }
        }
        .environment(\.elfPageLinkOpener, openLinkedElfPage)
    }

    /// A link in the reply to one of the speaking Elf's own pages
    /// ("files/timer.html") opens it in elfhub's sandboxed window, judged
    /// by `ElfHome` at the click.
    private func openLinkedElfPage(_ linkURL: URL) -> Bool {
        guard let elfHome = fileLocator.elfHome,
              let linkedPage = ElfPageLink.page(forLinkURL: linkURL, in: elfHome) else { return false }
        ElfPageWindowPresenter.open(linkedPage, elfHome: elfHome)
        return true
    }
}

// MARK: - The card frame

struct ReplyCardView: View {
    let replyCard: ReplyCard
    let fileLocator: ReplyCardFileLocator
    var cardPlace: ReplyCardPlace = .chat

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let cardTitle = replyCard.title {
                HStack(spacing: 6) {
                    Image(systemName: replyCard.kind.symbolName)
                        .font(DS.Typography.interface(size: 11, weight: .medium))
                        .foregroundColor(DS.Colors.textTertiary)
                        .accessibilityHidden(true)
                    ReplyCardText(
                        text: cardTitle,
                        font: DS.Typography.interface(size: 13, weight: .semibold)
                    )
                }
            }
            ReplyCardContentView(replyCard: replyCard, fileLocator: fileLocator, cardPlace: cardPlace)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                .fill(DS.Colors.contrastTint.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.card, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 1)
        )
        // Only the Elf's words are selectable (`ReplyCardText`), never a
        // button's label, so a click on Open or Show in Finder stays a click.
        // A chart has no text to select: Copy gives every card as text
        // (a table's cells tab-separated, so it pastes into a spreadsheet).
        .contextMenu {
            Button("Copy") { NotepadClipboard.copy(replyCard.plainText) }
        }
    }

}

/// What a card holds, without its frame or title: the chat's card draws it
/// inside its quiet frame, a card on screen inside its own window.
/// `onToggleChecklistItem` makes a checklist's items tickable (on screen
/// only: in the chat a checklist shows what the Elf wrote).
struct ReplyCardContentView: View {
    let replyCard: ReplyCard
    let fileLocator: ReplyCardFileLocator
    /// A chat reply, or a task's result page: only in the chat does a
    /// question card say it is answered by replying.
    var cardPlace: ReplyCardPlace = .chat
    var onToggleChecklistItem: ((Int) -> Void)? = nil

    var body: some View {
        switch replyCard {
        case let .plan(plan):
            ReplyCardPlanView(plan: plan)
        case let .checklist(checklist):
            ReplyCardChecklistView(checklist: checklist, onToggleItem: onToggleChecklistItem)
        case let .table(table):
            ReplyCardTableView(table: table)
        case let .chart(chart):
            ReplyCardChartView(chart: chart)
        case let .files(files):
            ReplyCardFilesView(files: files, fileLocator: fileLocator)
        case let .question(question):
            ReplyCardQuestionView(question: question, cardPlace: cardPlace)
        case let .source(sources):
            ReplyCardSourcesView(sources: sources)
        case let .image(image):
            ReplyCardImageView(image: image, fileLocator: fileLocator)
        }
    }
}

/// The Elf's words inside a card: always plain text, never markdown, so a
/// cell can't carry a link or an image. The only selectable text in a card.
private struct ReplyCardText: View {
    let text: String
    var font: Font = DS.Typography.body
    var color: Color = DS.Colors.textPrimary

    var body: some View {
        Text(verbatim: text)
            .font(font)
            .foregroundColor(color)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

// MARK: - Plan and checklist

private struct ReplyCardPlanView: View {
    let plan: ReplyCardPlan

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(plan.steps.indices, id: \.self) { stepIndex in
                let step = plan.steps[stepIndex]
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: symbolName(for: step.status))
                        .font(DS.Typography.interface(size: 13, weight: .medium))
                        .foregroundColor(symbolColor(for: step.status))
                    ReplyCardText(
                        text: step.text,
                        color: step.status == .done ? DS.Colors.textSecondary : DS.Colors.textPrimary
                    )
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(statusWord(for: step.status)): \(step.text)")
            }
        }
    }

    private func symbolName(for status: ReplyCardPlanStep.Status) -> String {
        switch status {
        case .done: return "checkmark.circle.fill"
        case .doing: return "circle.lefthalf.filled"
        case .todo: return "circle"
        }
    }

    /// Done is success green; the step under way is "working", one of Igloo
    /// Blue's five meanings; the rest stay quiet.
    private func symbolColor(for status: ReplyCardPlanStep.Status) -> Color {
        switch status {
        case .done: return DS.Colors.success
        case .doing: return DS.Colors.accentText
        case .todo: return DS.Colors.textTertiary
        }
    }

    private func statusWord(for status: ReplyCardPlanStep.Status) -> String {
        switch status {
        case .done: return String(localized: "Done", comment: "Reply card plan: a step's status, read by VoiceOver.")
        case .doing: return String(localized: "In progress", comment: "Reply card plan: a step's status, read by VoiceOver.")
        case .todo: return String(localized: "To do", comment: "Reply card plan: a step's status, read by VoiceOver.")
        }
    }
}

private struct ReplyCardChecklistView: View {
    let checklist: ReplyCardChecklist
    /// Set on screen: each box becomes a button that ticks or unticks it.
    let onToggleItem: ((Int) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(checklist.items.indices, id: \.self) { itemIndex in
                let item = checklist.items[itemIndex]
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let onToggleItem {
                        ReplyCardTickBox(isDone: item.isDone, itemText: item.text) {
                            onToggleItem(itemIndex)
                        }
                    } else {
                        Image(systemName: item.isDone ? "checkmark.square.fill" : "square")
                            .font(DS.Typography.interface(size: 13, weight: .medium))
                            .foregroundColor(item.isDone ? DS.Colors.success : DS.Colors.textTertiary)
                    }
                    ReplyCardText(text: item.text, color: item.isDone ? DS.Colors.textSecondary : DS.Colors.textPrimary)
                }
                .accessibilityElement(children: onToggleItem == nil ? .combine : .contain)
                .accessibilityLabel(item.isDone
                    ? String(localized: "Done: \(item.text)", comment: "Reply card checklist: VoiceOver label of a ticked item.")
                    : String(localized: "Not done: \(item.text)", comment: "Reply card checklist: VoiceOver label of an unticked item."))
            }
        }
    }
}

/// A checklist box the user can tick on a card on screen. The tick changes
/// in place, with no animation; hovering darkens the empty box so it reads
/// as something to click.
private struct ReplyCardTickBox: View {
    let isDone: Bool
    let itemText: String
    let onToggle: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onToggle) {
            Image(systemName: isDone ? "checkmark.square.fill" : "square")
                .font(DS.Typography.interface(size: 13, weight: .medium))
                .foregroundColor(boxColor)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerCursor()
        .help(isDone
            ? String(localized: "Untick", comment: "Reply card checklist: help of a ticked box.")
            : String(localized: "Tick", comment: "Reply card checklist: help of an unticked box."))
        .accessibilityLabel(isDone
            ? String(localized: "Untick \(itemText)", comment: "Reply card checklist: VoiceOver label of a ticked box.")
            : String(localized: "Tick \(itemText)", comment: "Reply card checklist: VoiceOver label of an unticked box."))
    }

    private var boxColor: Color {
        if isDone { return DS.Colors.success }
        return isHovered ? DS.Colors.textSecondary : DS.Colors.textTertiary
    }
}

// MARK: - Table

private struct ReplyCardTableView: View {
    let table: ReplyCardTable

    /// A long cell wraps instead of stretching its column across the chat.
    private static let maximumCellWidth: CGFloat = 280

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    ForEach(table.columns.indices, id: \.self) { columnIndex in
                        cellText(table.columns[columnIndex].displayText, isHeader: true)
                    }
                }
                Rectangle()
                    .fill(DS.Colors.borderSubtle)
                    .frame(height: 1)
                    .gridCellUnsizedAxes(.horizontal)
                ForEach(table.rows.indices, id: \.self) { rowIndex in
                    GridRow {
                        ForEach(table.columns.indices, id: \.self) { columnIndex in
                            cellText(table.rows[rowIndex][columnIndex].displayText, isHeader: false)
                        }
                    }
                }
            }
            .padding(.bottom, 2)
        }
    }

    private func cellText(_ text: String, isHeader: Bool) -> some View {
        ReplyCardText(
            text: text,
            font: isHeader ? DS.Typography.label : DS.Typography.small,
            color: isHeader ? DS.Colors.textSecondary : DS.Colors.textPrimary
        )
        .frame(maxWidth: Self.maximumCellWidth, alignment: .leading)
    }
}

// MARK: - Chart

struct ReplyCardChartView: View {
    let chart: ReplyCardChart

    /// One series is drawn in a neutral ink; two or more take the reply
    /// chart slots in order, with a legend. Never blue (it means a link, a
    /// selection, "working"…) and never orange (the Elf's pen).
    private static let multipleSeriesColors: [Color] = [
        DS.Colors.replyChartSeries1, DS.Colors.replyChartSeries2, DS.Colors.replyChartSeries3, DS.Colors.replyChartSeries4,
    ]

    static func seriesColors(forSeriesCount seriesCount: Int) -> [Color] {
        if seriesCount <= 1 { return [DS.Colors.replyChartSingleSeries] }
        return Array(multipleSeriesColors.prefix(seriesCount))
    }

    private static let plotHeight: CGFloat = 200

    var body: some View {
        let seriesDisplayNames = chart.seriesDisplayNames
        let labelTexts = chart.labelTexts
        VStack(alignment: .leading, spacing: 8) {
            if let valueAxisTitle = chart.valueAxisTitle {
                ReplyCardText(text: valueAxisTitle, font: DS.Typography.micro, color: DS.Colors.textTertiary)
            }
            Chart {
                ForEach(chart.series.indices, id: \.self) { seriesIndex in
                    ForEach(labelTexts.indices, id: \.self) { labelIndex in
                        seriesMark(
                            label: labelTexts[labelIndex],
                            value: chart.series[seriesIndex].values[labelIndex],
                            seriesName: seriesDisplayNames[seriesIndex]
                        )
                    }
                }
            }
            .chartForegroundStyleScale(
                domain: seriesDisplayNames,
                range: Self.seriesColors(forSeriesCount: seriesDisplayNames.count)
            )
            .chartLegend(.hidden)
            .chartXScale(domain: labelTexts)
            .chartXAxis {
                AxisMarks { _ in
                    AxisValueLabel()
                        .font(DS.Typography.nano)
                        .foregroundStyle(DS.Colors.textTertiary)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1))
                        .foregroundStyle(DS.Colors.borderSubtle)
                    AxisValueLabel()
                        .font(DS.Typography.nano)
                        .foregroundStyle(DS.Colors.textTertiary)
                }
            }
            .frame(height: Self.plotHeight)
            .accessibilityLabel(chart.title ?? String(localized: "Chart", comment: "Reply card: VoiceOver label of an untitled chart."))

            if seriesDisplayNames.count > 1 {
                legend(seriesDisplayNames: seriesDisplayNames)
            }
        }
    }

    @ChartContentBuilder
    private func seriesMark(label: String, value: Double, seriesName: String) -> some ChartContent {
        switch chart.style {
        case .bar:
            BarMark(
                x: .value("Label", label),
                y: .value("Value", value)
            )
            .foregroundStyle(by: .value("Series", seriesName))
            // Several series stand side by side instead of stacking.
            .position(by: .value("Series", seriesName))
        case .line:
            LineMark(
                x: .value("Label", label),
                y: .value("Value", value)
            )
            .foregroundStyle(by: .value("Series", seriesName))
            .symbol(by: .value("Series", seriesName))
        }
    }

    /// Names in text colours; the swatch carries the colour.
    private func legend(seriesDisplayNames: [String]) -> some View {
        HStack(spacing: 14) {
            ForEach(seriesDisplayNames.indices, id: \.self) { seriesIndex in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: DS.CornerRadius.chartSwatch, style: .continuous)
                        .fill(Self.seriesColors(forSeriesCount: seriesDisplayNames.count)[seriesIndex])
                        .frame(width: 8, height: 8)
                    ReplyCardText(text: seriesDisplayNames[seriesIndex], font: DS.Typography.micro, color: DS.Colors.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Files

private struct ReplyCardFilesView: View {
    let files: ReplyCardFiles
    let fileLocator: ReplyCardFileLocator

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(files.files.indices, id: \.self) { fileIndex in
                ReplyCardFileRow(fileEntry: files.files[fileIndex], fileLocator: fileLocator)
            }
        }
    }
}

/// A file the card may reach is a link: click opens it (documents, images,
/// PDFs, media) or shows it in Finder (anything that could run); "Show in
/// Finder" is always beside it. Any other path is plain text. The disk is
/// asked when the row appears (not on every redraw) and again at each
/// click, so a file moved, swapped or turned into a link since is judged as
/// it is then.
private struct ReplyCardFileRow: View {
    let fileEntry: ReplyCardFileEntry
    let fileLocator: ReplyCardFileLocator

    @State private var reachableFile: ElfHomeReplyCardFile?
    /// Set when the file is an .html page in the Elf's folder, which opens
    /// inside elfhub (ElfPageWindow) rather than in a browser.
    @State private var elfPage: ElfPageLocation?
    @State private var isNameHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "doc.text")
                    .font(DS.Typography.interface(size: 11, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                    .accessibilityHidden(true)
                if let reachableFile {
                    Button {
                        openOrRevealAfterCheckingAgain()
                    } label: {
                        Text(verbatim: fileEntry.path)
                            .font(DS.Typography.small)
                            .foregroundColor(isNameHovered ? DS.Colors.accentTextHover : DS.Colors.accentText)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .onHover { isNameHovered = $0 }
                    .pointerCursor()
                    .help(elfPage != nil
                        ? String(localized: "Open page", comment: "Reply card file row: help when it opens an Elf page.")
                        : (reachableFile.opensWithDefaultApp
                            ? String(localized: "Open", comment: "Reply card file row: help when it opens the file.")
                            : String(localized: "Show in Finder", comment: "Reply card file row: help when it reveals the file.")))
                    if elfPage != nil {
                        Button("Open page") {
                            openPageAfterCheckingAgain()
                        }
                        .buttonStyle(DSButtonStyle(kind: .ghost, size: .small))
                        .pointerCursor()
                        .help("Opens inside elfhub, with no network")
                    }
                    Button("Show in Finder") {
                        revealAfterCheckingAgain()
                    }
                    .buttonStyle(DSButtonStyle(kind: .ghost, size: .small))
                    .pointerCursor()
                } else {
                    ReplyCardText(text: fileEntry.path, font: DS.Typography.small, color: DS.Colors.textSecondary)
                        .help("Only files in this Elf's folder or attached in this chat open here")
                }
            }
            if let note = fileEntry.note {
                ReplyCardText(text: note, font: DS.Typography.micro, color: DS.Colors.textTertiary)
                    .padding(.leading, 19)
            }
        }
        .task(id: fileEntry.path) {
            reachableFile = fileLocator.reachableFile(forCardPath: fileEntry.path)
            elfPage = fileLocator.elfPage(forCardPath: fileEntry.path)
        }
    }

    /// Resolved and judged again now: what opens is what the check saw.
    private func openOrRevealAfterCheckingAgain() {
        if elfPage != nil {
            openPageAfterCheckingAgain()
            return
        }
        reachableFile = fileLocator.reachableFile(forCardPath: fileEntry.path)
        guard let reachableFile else { return }
        if reachableFile.opensWithDefaultApp {
            NSWorkspace.shared.open(reachableFile.fileURL)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([reachableFile.fileURL])
        }
    }

    /// The page opens in elfhub's own sandboxed window, never a browser.
    private func openPageAfterCheckingAgain() {
        elfPage = fileLocator.elfPage(forCardPath: fileEntry.path)
        guard let elfPage, let elfHome = fileLocator.elfHome else { return }
        ElfPageWindowPresenter.open(elfPage, elfHome: elfHome)
    }

    private func revealAfterCheckingAgain() {
        reachableFile = fileLocator.reachableFile(forCardPath: fileEntry.path)
        guard let reachableFile else { return }
        NSWorkspace.shared.activateFileViewerSelecting([reachableFile.fileURL])
    }
}

// MARK: - Picture

/// A picture from a file the card may reach (`ReplyCardFileLocator`, which
/// asks `ElfHome`): the Elf's folder or the chat's attachments. Read when
/// the card appears, off the main thread, and drawn from a thumbnail no
/// larger than the card needs (kept per version of the file, so it is
/// decoded once); never loaded from an address. Under it, where it came
/// from and its path, both worked out by elfhub from where the file really
/// is. A path that can't be shown stays as text.
private struct ReplyCardImageView: View {
    let image: ReplyCardImage
    let fileLocator: ReplyCardFileLocator

    @State private var loadedPicture: ReplyCardLoadedPicture?
    @State private var hasLookedForThePicture = false

    /// The tallest a picture is drawn; the box keeps this height while it
    /// loads, so the card doesn't jump.
    static let pictureHeight: CGFloat = 240
    /// Enough pixels for the card on a Retina screen, and no more: a huge
    /// file is never decoded whole.
    private static let thumbnailMaximumPixelSize = 1200

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let loadedPicture {
                // Labelled (not decorative), so VoiceOver names the picture.
                Image(loadedPicture.thumbnail, scale: 1, label: Text(verbatim: image.title ?? String(localized: "Picture", comment: "Reply card: untitled picture.")))
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: Self.pictureHeight)
                    .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous))
                // Where it came from, said by elfhub, always whole; then the
                // file's real path, shortened in the middle if it must be.
                HStack(spacing: 0) {
                    Text(verbatim: loadedPicture.originDescription + " · ")
                        .fixedSize()
                    Text(verbatim: loadedPicture.displayPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(DS.Typography.micro)
                .foregroundColor(DS.Colors.textTertiary)
            } else if hasLookedForThePicture {
                ReplyCardText(text: image.path, font: DS.Typography.small, color: DS.Colors.textSecondary)
                    .help("Only pictures in this Elf's folder or attached in this chat show here")
            } else {
                Color.clear
                    .frame(height: Self.pictureHeight)
            }
            if let note = image.note {
                ReplyCardText(text: note, font: DS.Typography.micro, color: DS.Colors.textSecondary)
            }
        }
        .task(id: image.path) {
            let cardPath = image.path
            let fileLocator = self.fileLocator
            let maximumPixelSize = Self.thumbnailMaximumPixelSize
            let pictureLoading = Task.detached(priority: .userInitiated) { () -> ReplyCardLoadedPicture? in
                guard let reachableImage = fileLocator.reachableImage(forCardPath: cardPath),
                      !Task.isCancelled,
                      let thumbnail = ReplyCardPictureDecoder.thumbnail(for: reachableImage, maximumPixelSize: maximumPixelSize) else { return nil }
                return ReplyCardLoadedPicture(
                    thumbnail: thumbnail,
                    originDescription: reachableImage.originDescription,
                    displayPath: reachableImage.displayPath
                )
            }
            // The card went away (closed, scrolled off): the load stops too.
            let loadedPicture = await withTaskCancellationHandler {
                await pictureLoading.value
            } onCancel: {
                pictureLoading.cancel()
            }
            guard !Task.isCancelled else { return }
            self.loadedPicture = loadedPicture
            hasLookedForThePicture = true
        }
    }
}

/// A picture card's thumbnail and what is said under it.
nonisolated private struct ReplyCardLoadedPicture: Sendable {
    let thumbnail: CGImage
    let originDescription: String
    let displayPath: String
}

// MARK: - Question

/// Shown only: in a chat reply the user answers by replying in the chat.
/// On a task's result page it is the question the task waits on, and the
/// page puts the answer field under it (ElfResultPageView).
private struct ReplyCardQuestionView: View {
    let question: ReplyCardQuestion
    let cardPlace: ReplyCardPlace

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "questionmark.bubble")
                    .font(DS.Typography.interface(size: 11, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                    .accessibilityHidden(true)
                ReplyCardText(text: question.question, font: DS.Typography.bodyMedium)
            }
            if !question.options.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(question.options.indices, id: \.self) { optionIndex in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Text(verbatim: "•")
                                .foregroundColor(DS.Colors.textSecondary)
                            ReplyCardText(text: question.options[optionIndex], color: DS.Colors.textSecondary)
                        }
                    }
                }
            }
            if cardPlace == .chat {
                Text("Answer by replying in the chat.")
                    .font(DS.Typography.micro)
                    .foregroundColor(DS.Colors.textTertiary)
            }
        }
    }
}

// MARK: - Sources

private struct ReplyCardSourcesView: View {
    let sources: ReplyCardSources

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(sources.sources.indices, id: \.self) { sourceIndex in
                ReplyCardSourceRow(source: sources.sources[sourceIndex])
            }
        }
    }
}

/// The title (as the Elf wrote it) and, apart from it, the address as text;
/// nothing is loaded for it. The host always shows whole and in ASCII, so
/// the title can't pass for the site: only the path is cut short. "Open"
/// appears only for a web address and opens it in the user's own browser
/// when clicked.
private struct ReplyCardSourceRow: View {
    let source: ReplyCardSourceEntry

    @State private var isOpenHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title = source.title {
                ReplyCardText(text: title, font: DS.Typography.smallMedium)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "link")
                    .font(DS.Typography.interface(size: 10, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
                    .accessibilityHidden(true)
                addressText
                if ReplyCardSourceLink.openableURL(fromAddress: source.address) != nil {
                    Button("Open") {
                        // Checked again at the click: only a web address opens.
                        guard let openableURL = ReplyCardSourceLink.openableURL(fromAddress: source.address) else { return }
                        NSWorkspace.shared.open(openableURL)
                    }
                    .buttonStyle(.plain)
                    .font(DS.Typography.interface(size: 11, weight: .medium))
                    .foregroundColor(isOpenHovered ? DS.Colors.accentTextHover : DS.Colors.accentText)
                    .onHover { isOpenHovered = $0 }
                    .pointerCursor()
                    .help("Open this address in your browser")
                }
            }
            if let note = source.note {
                ReplyCardText(text: note, font: DS.Typography.micro, color: DS.Colors.textSecondary)
            }
        }
    }

    @ViewBuilder
    private var addressText: some View {
        if let displayedAddress = ReplyCardSourceLink.displayedAddress(fromAddress: source.address) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                ReplyCardText(text: displayedAddress.host, font: DS.Typography.micro, color: DS.Colors.textSecondary)
                    .fixedSize()
                    .layoutPriority(1)
                Text(verbatim: displayedAddress.pathAndQuery)
                    .font(DS.Typography.micro)
                    .foregroundColor(DS.Colors.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .accessibilityElement(children: .combine)
        } else {
            Text(verbatim: source.address)
                .font(DS.Typography.micro)
                .foregroundColor(DS.Colors.textTertiary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}
