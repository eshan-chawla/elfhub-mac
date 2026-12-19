//
//  ElfScheduleAddSheet.swift
//  elfhub
//
//  The form behind the Scheduled card's Add button: a reminder, task or watch
//  made by hand, in any language, saved through the runner with no model call.
//  It belongs to the Elf whose card it is opened from. The checks live in
//  `ElfScheduleDraft`. Also the Morning brief sheet (`ElfMorningBriefSheet`):
//  a time and the Messages tick, everything else elfhub's own (`ElfMorningBriefDraft`).
//

import SwiftUI

struct ElfScheduleAddSheet: View {
    let elfIdentifier: String
    let elfName: String
    let elfHome: ElfHome
    @ObservedObject var elfScheduleRunner: ElfScheduleRunner

    @Environment(\.dismiss) private var dismiss
    @State private var draft: ElfScheduleDraft
    @State private var errorMessage: String?

    init(elfIdentifier: String, elfName: String, elfHome: ElfHome, elfScheduleRunner: ElfScheduleRunner) {
        self.elfIdentifier = elfIdentifier
        self.elfName = elfName
        self.elfHome = elfHome
        self.elfScheduleRunner = elfScheduleRunner
        let ownScheduleCount = elfScheduleRunner.schedules.filter { $0.elfIdentifier == elfIdentifier }.count
        _draft = State(initialValue: ElfScheduleDraft(
            elfIdentifier: elfIdentifier,
            existingScheduleCount: ownScheduleCount,
            fileTargetResolver: { typedPath in
                ElfScheduleWatchTargets.fileTarget(forPath: typedPath, grants: elfHome.readFolderGrants(), elfHome: elfHome)
            }
        ))
    }

    /// Read from the Elf's own settings each time, as the schedule tool does, so a change made since the sheet opened counts.
    private static func isWebOn(of elfHome: ElfHome) -> Bool {
        elfHome.readConfiguration().capabilities.isWebEnabled
    }

    private var weekdayNames: [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        return calendar.weekdaySymbols
    }

    /// The time picker works in a Date; this reads and writes only the hour and minute.
    private var timeOfDayBinding: Binding<Date> {
        let calendar = Calendar(identifier: .gregorian)
        return Binding(
            get: { calendar.date(bySettingHour: draft.hour, minute: draft.minute, second: 0, of: Date()) ?? Date() },
            set: { pickedTime in
                draft.hour = calendar.component(.hour, from: pickedTime)
                draft.minute = calendar.component(.minute, from: pickedTime)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a schedule for \(elfName)")
                .font(DS.Typography.interface(size: 18, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)

            VStack(alignment: .leading, spacing: 6) {
                DSFieldLabel(String(localized: "Kind", comment: "Add schedule sheet: field label."))
                Picker("Kind", selection: $draft.kind) {
                    ForEach(ElfScheduleDraftKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .pointerCursor()
            }
            DSLabelledField(label: String(localized: "Name", comment: "Add schedule sheet: field label.")) {
                TextField("Name", text: $draft.title, prompt: DS.noFieldPrompt)
                    .dsFieldChrome()
            }
            if draft.kind == .watch {
                watchFields
                DSLabelledField(label: String(
                    localized: "What to do when it changes (optional)",
                    comment: "Add schedule sheet: field label."
                )) {
                    TextField("What to do when it changes (optional)", text: $draft.watchInstruction, prompt: DS.noFieldPrompt, axis: .vertical)
                        .lineLimit(2...5)
                        .dsFieldChrome(isMultiline: true)
                }
            } else {
                let textFieldLabel = draft.kind == .reminder
                    ? String(localized: "Reminder", comment: "Add schedule sheet: label of a reminder's text field.")
                    : String(localized: "What to do", comment: "Add schedule sheet: label of a task's instruction field.")
                DSLabelledField(label: textFieldLabel) {
                    TextField(textFieldLabel, text: $draft.text, prompt: DS.noFieldPrompt, axis: .vertical)
                        .lineLimit(2...5)
                        .dsFieldChrome(isMultiline: true)
                }
            }
            whenFields
            if draft.kind != .reminder {
                IncludeMessagesCheckbox(isOn: $draft.includesMessages)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.destructiveText)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .dsSecondaryButtonStyle()
                    .keyboardShortcut(.cancelAction)
                Button("Add", action: add)
                    .dsPrimaryButtonStyle()
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.hasTheWordsItNeeds)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(DS.Colors.background)
    }

    @ViewBuilder
    private var watchFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            DSFieldLabel(String(localized: "Watch", comment: "Add schedule sheet: field label."))
            Picker("Watch", selection: $draft.watchTargetChoice) {
                ForEach(ElfScheduleDraftWatchTargetChoice.allCases) { choice in
                    Text(choice.displayName).tag(choice)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .pointerCursor()
            if draft.watchTargetChoice == .page {
                DSLabelledField(label: String(localized: "Web address", comment: "Add schedule sheet: field label.")) {
                    TextField("Web address", text: $draft.watchPageAddress, prompt: DS.noFieldPrompt)
                        .dsFieldExample("example.com/news", isShown: draft.watchPageAddress.isEmpty)
                        .dsFieldChrome()
                }
            } else {
                DSLabelledField(label: String(
                    localized: "Path of a text file in a folder you shared with \(elfName)",
                    comment: "Add schedule sheet: field label; the Elf's name."
                )) {
                    TextField("Path of a text file", text: $draft.watchFilePath, prompt: DS.noFieldPrompt)
                        .dsFieldChrome()
                }
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            DSFieldLabel(String(localized: "Notify me", comment: "Add schedule sheet: field label."))
            Picker("Notify me", selection: $draft.notifiesOnlyWhenChanged) {
                Text("Only when it changes").tag(true)
                Text("After every check").tag(false)
            }
            .labelsHidden()
            .pointerCursor()
        }
    }

    @ViewBuilder
    private var whenFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            DSFieldLabel(String(localized: "When", comment: "Add schedule sheet: field label."))
            Picker("When", selection: $draft.repeatChoice) {
                ForEach(ElfScheduleRepeatChoice.allCases) { repeatChoice in
                    Text(repeatChoice.displayName).tag(repeatChoice)
                }
            }
            .labelsHidden()
            .pointerCursor()
        }
        if draft.repeatChoice == .weekly {
            VStack(alignment: .leading, spacing: 6) {
                DSFieldLabel(String(localized: "Day", comment: "Add schedule sheet: field label."))
                Picker("Day", selection: $draft.weekday) {
                    ForEach(1...7, id: \.self) { weekdayNumber in
                        Text(weekdayNames[weekdayNumber - 1]).tag(weekdayNumber)
                    }
                }
                .labelsHidden()
                .pointerCursor()
            }
        }
        if draft.repeatChoice == .once {
            VStack(alignment: .leading, spacing: 6) {
                DSFieldLabel(String(localized: "Day", comment: "Add schedule sheet: field label."))
                DatePicker("Day", selection: $draft.onceDay, displayedComponents: .date)
                    .labelsHidden()
                    .pointerCursor()
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            DSFieldLabel(String(localized: "Time", comment: "Add schedule sheet: field label."))
            DatePicker("Time", selection: timeOfDayBinding, displayedComponents: .hourAndMinute)
                .labelsHidden()
                .pointerCursor()
        }
    }

    private func add() {
        // The moment and the Elf's schedule count are read when Add is pressed, not when the sheet opened.
        var draftToValidate = draft
        draftToValidate.now = Date()
        draftToValidate.isWebOn = Self.isWebOn(of: elfHome)
        draftToValidate.existingScheduleCount = elfScheduleRunner.schedules.filter { $0.elfIdentifier == elfIdentifier }.count
        switch draftToValidate.validated() {
        case .failure(let problem):
            errorMessage = problem.message
        case .success(let newSchedule):
            do {
                try elfScheduleRunner.add(newSchedule)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// The Morning brief template: one click and a time make an ordinary schedule
/// for the main Elf, by hand, with elfhub's fixed instruction and no model call.
struct ElfMorningBriefSheet: View {
    let elfIdentifier: String
    @ObservedObject var elfScheduleRunner: ElfScheduleRunner

    @Environment(\.dismiss) private var dismiss
    @State private var draft: ElfMorningBriefDraft
    @State private var errorMessage: String?

    init(elfIdentifier: String, elfScheduleRunner: ElfScheduleRunner) {
        self.elfIdentifier = elfIdentifier
        self.elfScheduleRunner = elfScheduleRunner
        let ownScheduleCount = elfScheduleRunner.schedules.filter { $0.elfIdentifier == elfIdentifier }.count
        var initialDraft = ElfMorningBriefDraft(
            elfIdentifier: elfIdentifier, timeZone: .current, now: Date(), existingScheduleCount: ownScheduleCount
        )
        initialDraft.hasMorningBriefAlready = ElfMorningBrief.existingBrief(among: elfScheduleRunner.schedules, elfIdentifier: elfIdentifier) != nil
        _draft = State(initialValue: initialDraft)
    }

    /// The time picker works in a Date; this reads and writes only the hour and minute.
    private var timeOfDayBinding: Binding<Date> {
        let calendar = Calendar(identifier: .gregorian)
        return Binding(
            get: { calendar.date(bySettingHour: draft.hour, minute: draft.minute, second: 0, of: Date()) ?? Date() },
            set: { pickedTime in
                draft.hour = calendar.component(.hour, from: pickedTime)
                draft.minute = calendar.component(.minute, from: pickedTime)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(ElfMorningBrief.sheetHeading)
                .font(DS.Typography.interface(size: 18, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
            Text("Each morning a brief from today's calendar, due reminders, open tasks and connectors that only read, on its own page. It changes nothing and sends nothing.")
                .font(DS.Typography.interface(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                DSFieldLabel(String(localized: "When", comment: "Add schedule sheet: field label."))
                Picker("When", selection: $draft.repeatChoice) {
                    ForEach(ElfMorningBriefDraft.repeatChoices) { repeatChoice in
                        Text(repeatChoice.displayName).tag(repeatChoice)
                    }
                }
                .labelsHidden()
                .pointerCursor()
            }
            VStack(alignment: .leading, spacing: 6) {
                DSFieldLabel(String(localized: "Time", comment: "Add schedule sheet: field label."))
                DatePicker("Time", selection: timeOfDayBinding, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .pointerCursor()
            }
            IncludeMessagesCheckbox(isOn: $draft.includesMessages)

            if let errorMessage {
                Text(errorMessage)
                    .font(DS.Typography.interface(size: 12))
                    .foregroundColor(DS.Colors.destructiveText)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .dsSecondaryButtonStyle()
                    .keyboardShortcut(.cancelAction)
                Button("Add", action: add)
                    .dsPrimaryButtonStyle()
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(DS.Colors.background)
    }

    private func add() {
        // The moment and the Elf's schedule count are read when Add is pressed, not when the sheet opened.
        var draftToValidate = draft
        draftToValidate.now = Date()
        draftToValidate.existingScheduleCount = elfScheduleRunner.schedules.filter { $0.elfIdentifier == elfIdentifier }.count
        draftToValidate.hasMorningBriefAlready = ElfMorningBrief.existingBrief(among: elfScheduleRunner.schedules, elfIdentifier: elfIdentifier) != nil
        switch draftToValidate.validated() {
        case .failure(let problem):
            errorMessage = problem.message
        case .success(let newBrief):
            do {
                try elfScheduleRunner.add(newBrief)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
