//
//  ElfPagesViews.swift
//  elfhub
//
//  Parts of an Elf's profile that aren't the editor cards (those stay in
//  ElfHubViews):
//    - ElfPageHeader: avatar, name and a line, at the top of the profile.
//    - ElfFilesSection + ElfFilePreviewSheet: everything in an Elf's folder,
//      for auditing what it keeps and changes.
//    - UserNotesSections: user.md split into its memory sections for display.
//

import AppKit
import SwiftUI

// MARK: - Header

struct ElfPageHeader<Trailing: View>: View {
    let elf: Elf
    let subtitle: String
    var avatarSize: CGFloat = 32
    @ViewBuilder let trailing: () -> Trailing

    /// The Elf's name: a main view's title beside a large avatar, a section heading beside a small one.
    @ViewBuilder
    private var elfNameHeading: some View {
        let elfName = elf.configuration.identity.name
        if avatarSize >= 48 {
            Text(elfName).dsDisplayHeading(size: DS.Typography.DisplaySize.mainViewTitle)
        } else {
            Text(elfName).font(DS.Typography.headingSmall)
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ElfAvatar(elf: elf, size: avatarSize)
            VStack(alignment: .leading, spacing: 2) {
                elfNameHeading
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            trailing()
        }
    }
}

// MARK: - Files

/// Everything in an Elf's folder, grouped by folder, newest first — so you
/// can see exactly what it keeps. Files it changed recently are marked.
struct ElfFilesSection: View {
    @ObservedObject var elfEditor: ElfEditor

    @State private var fileEntries: [ElfFileEntry] = []
    @State private var latestChangeDateByPath: [String: Date] = [:]
    @State private var collapsedFolderPaths: Set<String> = []
    @State private var previewedFileEntry: ElfFileEntry?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                LayerFieldLabel(text: String(localized: "Files", comment: "Elf page: heading of the Files card."))
                Spacer()
                Button("Show in Finder") { elfEditor.revealHomeInFinder() }
                    .dsGhostButtonStyle(size: .small)
            }
            Text("Everything in \(elfEditor.elf.configuration.identity.name)'s folder on this Mac. Click a file to read it.")
                .font(DS.Typography.small)
                .foregroundColor(DS.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            if fileEntries.isEmpty {
                Text("No files yet. Files this Elf writes show up here.")
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textTertiary)
                    .padding(.vertical, 4)
            }

            ForEach(ElfFileEntry.groupedByFolder(fileEntries), id: \.folderPath) { folderGroup in
                folderGroupView(folderPath: folderGroup.folderPath, fileEntries: folderGroup.fileEntries)
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reload() }
        .onChange(of: elfEditor.elfFileCount) { _, _ in reload() }
        .sheet(item: $previewedFileEntry) { fileEntry in
            ElfFilePreviewSheet(elfHome: elfEditor.home, fileEntry: fileEntry)
        }
    }

    private func folderGroupView(folderPath: String, fileEntries: [ElfFileEntry]) -> some View {
        let isExpanded = !collapsedFolderPaths.contains(folderPath)
        return VStack(alignment: .leading, spacing: 2) {
            if !folderPath.isEmpty {
                Button {
                    if isExpanded { collapsedFolderPaths.insert(folderPath) } else { collapsedFolderPaths.remove(folderPath) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(DS.Typography.interface(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 10)
                        Image(systemName: "folder")
                        Text(folderPath + "/")
                            .font(DS.Typography.code)
                        Text("\(fileEntries.count)")
                            .font(DS.Typography.micro)
                            .foregroundColor(DS.Colors.textTertiary)
                        Spacer()
                    }
                    .foregroundColor(DS.Colors.textSecondary)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerCursor()
            }
            if isExpanded {
                ForEach(fileEntries) { fileEntry in
                    ElfFileRow(
                        fileEntry: fileEntry,
                        latestChangeDate: latestChangeDateByPath[fileEntry.path],
                        isIndented: !folderPath.isEmpty,
                        onOpen: { previewedFileEntry = fileEntry }
                    )
                }
            }
        }
    }

    private func reload() {
        fileEntries = elfEditor.home.fileEntries()
        var latestChangeDates: [String: Date] = [:]
        for changeLogEntry in ElfChangeLog(home: elfEditor.home).entries() {
            for changedPath in [changeLogEntry.path] + [changeLogEntry.renamedToPath].compactMap({ $0 }) {
                if latestChangeDates[changedPath].map({ $0 < changeLogEntry.date }) ?? true {
                    latestChangeDates[changedPath] = changeLogEntry.date
                }
            }
        }
        latestChangeDateByPath = latestChangeDates
    }
}

private struct ElfFileRow: View {
    let fileEntry: ElfFileEntry
    /// When the Elf last changed it through its tools, if it did.
    let latestChangeDate: Date?
    let isIndented: Bool
    let onOpen: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .foregroundColor(DS.Colors.textTertiary)
                Text(fileEntry.fileName)
                    .font(DS.Typography.bodyMedium)
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let latestChangeDate {
                    let relativeChangeDateText = latestChangeDate.formatted(.relative(presentation: .named))
                    DSStatusBadge(
                        text: String(
                            localized: "Changed by the Elf \(relativeChangeDateText)",
                            comment: "Elf page › Files: badge on a file the Elf changed, with when."
                        ),
                        tone: .neutral
                    )
                }
                Spacer(minLength: 8)
                Text(fileEntry.modifiedAt.formatted(.relative(presentation: .named)))
                    .font(DS.Typography.small)
                    .foregroundColor(DS.Colors.textTertiary)
                Text(ByteCountFormatter.string(fromByteCount: fileEntry.byteCount, countStyle: .file))
                    .font(DS.Typography.small)
                    .monospacedDigit()
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(minWidth: 64, alignment: .trailing)
            }
            .padding(.leading, isIndented ? 22 : 0)
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .fill(isHovered ? DS.Colors.surface2 : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerCursor()
        .help(fileEntry.path)
    }
}

/// A file's text, read-only, with Show in Finder.
struct ElfFilePreviewSheet: View {
    let elfHome: ElfHome
    let fileEntry: ElfFileEntry

    @Environment(\.dismiss) private var dismiss

    /// Long files show their start, like read_file's first page.
    private static let previewCharacterLimit = 20_000

    private var fileURL: URL? {
        try? elfHome.resolvedURLInsideHome(fileEntry.path)
    }

    private var previewText: String {
        guard let fileURL, let fileData = try? Data(contentsOf: fileURL) else {
            return String(localized: "This file can't be read.", comment: "Elf file preview: the file couldn't be read.")
        }
        guard let fileText = String(data: fileData, encoding: .utf8) else {
            let fileSizeText = ByteCountFormatter.string(fromByteCount: fileEntry.byteCount, countStyle: .file)
            return String(
                localized: "This isn't a text file (\(fileSizeText)).",
                comment: "Elf file preview: the file isn't text; shows its size."
            )
        }
        guard fileText.count > Self.previewCharacterLimit else { return fileText }
        return String(fileText.prefix(Self.previewCharacterLimit)) + "\n\n" + String(
            localized: "… (open it in Finder for the rest)",
            comment: "Elf file preview: added after a long file's start."
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(fileEntry.fileName)
                        .font(DS.Typography.headingSmall)
                        .foregroundColor(DS.Colors.textPrimary)
                    Text(fileEntry.path)
                        .font(DS.Typography.code)
                        .foregroundColor(DS.Colors.textTertiary)
                }
                Spacer()
                Button("Show in Finder") {
                    if let fileURL { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }
                }
                .dsSecondaryButtonStyle(size: .small)
                Button("Done") { dismiss() }
                    .dsPrimaryButtonStyle(size: .small)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
            Divider().background(DS.Colors.borderSubtle)
            ScrollView {
                Text(previewText)
                    .font(DS.Typography.code)
                    .foregroundColor(DS.Colors.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
        }
        .frame(minWidth: 640, idealWidth: 720, minHeight: 480, idealHeight: 600)
        .background(DS.Colors.background)
    }
}

// MARK: - Memory lines

/// A memory line for display: its text without the list marker and the trailing source
/// comment, the line as written (the key of the keeper's record of it), and that comment.
nonisolated struct UserNotesLine: Equatable {
    let text: String
    let rawLine: String
    let source: UserNotesLineSource?
}

nonisolated struct UserNotesLineSource: Equatable {
    let conversationTitle: String?
    let dateText: String

    /// Only a comment at the very end of the line, in one of the two forms the keeper writes:
    /// `<!-- from “Title”, yyyy-MM-dd -->` or `<!-- from a chat, yyyy-MM-dd -->`.
    static func parsingTrailingComment(of displayedLine: String) -> (textWithoutComment: String, source: UserNotesLineSource)? {
        guard displayedLine.hasSuffix("-->"), let commentStart = displayedLine.range(of: "<!-- from ", options: .backwards) else { return nil }
        let commentBody = String(displayedLine[commentStart.upperBound...].dropLast(3)).trimmingCharacters(in: .whitespaces)
        let textWithoutComment = String(displayedLine[..<commentStart.lowerBound]).trimmingCharacters(in: .whitespaces)
        guard !textWithoutComment.isEmpty, !commentBody.contains("<!--"), commentBody.count >= 10 else { return nil }
        let dateText = String(commentBody.suffix(10))
        guard dateText.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        let beforeDate = commentBody.dropLast(10)
        guard beforeDate.hasSuffix(", ") else { return nil }
        let titlePart = String(beforeDate.dropLast(2))
        if titlePart == "a chat" {
            return (textWithoutComment, UserNotesLineSource(conversationTitle: nil, dateText: dateText))
        }
        guard titlePart.hasPrefix("\u{201C}"), titlePart.hasSuffix("\u{201D}"), titlePart.count >= 2 else { return nil }
        let title = String(titlePart.dropFirst().dropLast())
        return (textWithoutComment, UserNotesLineSource(conversationTitle: title, dateText: dateText))
    }
}

/// user.md split for display: the two memory sections and anything else
/// the Elf wrote. Lines keep their text, without list markers or source comments.
nonisolated struct UserNotesSections: Equatable {
    var aboutYouLines: [UserNotesLine] = []
    var talkedAboutLines: [UserNotesLine] = []
    var otherLines: [UserNotesLine] = []

    init(userNotesText: String) {
        enum CurrentSection { case other, aboutYou, talkedAbout }
        var currentSection = CurrentSection.other
        // Swift reads "\r\n" as one Character, so a Windows-style file would never split on "\n".
        let normalizedUserNotesText = userNotesText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for rawLine in normalizedUserNotesText.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmedLine = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmedLine.hasPrefix("#") {
                switch trimmedLine {
                case MainElfMemoryPlanner.aboutYouHeading: currentSection = .aboutYou
                case MainElfMemoryPlanner.talkedAboutHeading: currentSection = .talkedAbout
                default: if trimmedLine.hasPrefix("## ") { currentSection = .other }
                }
                continue
            }
            var displayedLine = trimmedLine
            for listMarker in ["- ", "* "] where displayedLine.hasPrefix(listMarker) {
                displayedLine = String(displayedLine.dropFirst(listMarker.count))
            }
            guard !displayedLine.isEmpty else { continue }
            let parsedComment = UserNotesLineSource.parsingTrailingComment(of: displayedLine)
            let memoryLine = UserNotesLine(
                text: parsedComment?.textWithoutComment ?? displayedLine,
                rawLine: trimmedLine,
                source: parsedComment?.source
            )
            switch currentSection {
            case .aboutYou: aboutYouLines.append(memoryLine)
            case .talkedAbout: talkedAboutLines.append(memoryLine)
            case .other: otherLines.append(memoryLine)
            }
        }
    }
}
