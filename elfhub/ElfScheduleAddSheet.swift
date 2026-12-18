//
//  ElfScheduleAddSheet.swift
//  elfhub
//
//  The form behind the Scheduled card's Add button: a reminder, task or watch
//  made by hand, in any language, saved through the runner with no model call.
//  It belongs to the Elf whose card it is opened from. The checks live in
//  `ElfScheduleDraft`.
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
    private static func isWebOn(of elfHome: ElfHome, elfIdentifier: String) -> Bool {
        elfHome.readConfiguration().capabilities.isWebEnabled(isMainElf: elfIdentifier == ElfManager.mainElfIdentifier)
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
                LayerFieldLabel(text: "Kind")
                Picker("Kind", selection: $draft.kind) {
                    ForEach(ElfScheduleDraftKind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .pointerCursor()
            }
            VStack(alignment: .leading, spacing: 6) {
                LayerFieldLabel(text: "Name")
                TextField("Name", text: $draft.title, prompt: DS.fieldPrompt(nil))
                    .dsFieldChrome()
            }
            if draft.kind == .watch {
                watchFields
                VStack(alignment: .leading, spacing: 6) {
                    LayerFieldLabel(text: "What to do when it changes (optional)")
                    TextField("What to do when it changes (optional)", text: $draft.watchInstruction, prompt: DS.fieldPrompt(nil), axis: .vertical)
                        .lineLimit(2...5)
                        .dsFieldChrome(isMultiline: true)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    LayerFieldLabel(text: draft.kind == .reminder ? "Reminder" : "What to do")
                    TextField(draft.kind == .reminder ? "Reminder" : "What to do", text: $draft.text, prompt: DS.fieldPrompt(nil), axis: .vertical)
                        .lineLimit(2...5)
                        .dsFieldChrome(isMultiline: true)
                }
            }
            whenFields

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
            LayerFieldLabel(text: "Watch")
            Picker("Watch", selection: $draft.watchTargetChoice) {
                ForEach(ElfScheduleDraftWatchTargetChoice.allCases) { choice in
                    Text(choice.rawValue).tag(choice)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .pointerCursor()
            if draft.watchTargetChoice == .page {
                DSLabelledField(label: "Web address") {
                    TextField("Web address", text: $draft.watchPageAddress, prompt: DS.fieldPrompt("example.com/news"))
                        .dsFieldChrome()
                }
            } else {
                DSLabelledField(label: "Path of a text file in a folder you shared with \(elfName)") {
                    TextField("Path of a text file", text: $draft.watchFilePath, prompt: DS.fieldPrompt(nil))
                        .dsFieldChrome()
                }
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            LayerFieldLabel(text: "Notify me")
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
            LayerFieldLabel(text: "When")
            Picker("When", selection: $draft.repeatChoice) {
                ForEach(ElfScheduleRepeatChoice.allCases) { repeatChoice in
                    Text(repeatChoice.rawValue).tag(repeatChoice)
                }
            }
            .labelsHidden()
            .pointerCursor()
        }
        if draft.repeatChoice == .weekly {
            VStack(alignment: .leading, spacing: 6) {
                LayerFieldLabel(text: "Day")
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
                LayerFieldLabel(text: "Day")
                DatePicker("Day", selection: $draft.onceDay, displayedComponents: .date)
                    .labelsHidden()
                    .pointerCursor()
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            LayerFieldLabel(text: "Time")
            DatePicker("Time", selection: timeOfDayBinding, displayedComponents: .hourAndMinute)
                .labelsHidden()
                .pointerCursor()
        }
    }

    private func add() {
        // The moment and the Elf's schedule count are read when Add is pressed, not when the sheet opened.
        var draftToValidate = draft
        draftToValidate.now = Date()
        draftToValidate.isWebOn = Self.isWebOn(of: elfHome, elfIdentifier: elfIdentifier)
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
