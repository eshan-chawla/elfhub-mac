//
//  ElfhubAppIntents.swift
//  elfhub
//
//  The Shortcuts actions: Ask an Elf, Start a task and Run a schedule now,
//  plus the Elf and schedule pickers they use. Each only hands its values to
//  CompanionManager.shared.shortcutActions (ElfhubShortcutActions.swift),
//  which decides whether it runs and what it says. App Intents need no
//  Info.plist key or entitlement: Xcode reads these types at build time.
//
//  There is no "Start dictation" action: App Intents gives an action no way to
//  know whether its Shortcut was run by hand or by a timed or triggered
//  automation, and a take must only ever start at the user's own hand.
//

import AppIntents
import Foundation

// MARK: - Elf picker

nonisolated struct ShortcutElfEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Elf" }
    static var defaultQuery: ShortcutElfQuery { ShortcutElfQuery() }

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

nonisolated struct ShortcutElfQuery: EntityQuery {
    func entities(for identifiers: [ShortcutElfEntity.ID]) async throws -> [ShortcutElfEntity] {
        await MainActor.run {
            CompanionManager.shared.shortcutActions.elfChoices()
                .filter { identifiers.contains($0.identifier) }
                .map { ShortcutElfEntity(id: $0.identifier, name: $0.name) }
        }
    }

    func suggestedEntities() async throws -> [ShortcutElfEntity] {
        await MainActor.run {
            CompanionManager.shared.shortcutActions.elfChoices()
                .map { ShortcutElfEntity(id: $0.identifier, name: $0.name) }
        }
    }
}

// MARK: - Schedule picker

nonisolated struct ShortcutScheduleEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Schedule" }
    static var defaultQuery: ShortcutScheduleQuery { ShortcutScheduleQuery() }

    let id: UUID
    let title: String
    let elfName: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(elfName)")
    }
}

nonisolated struct ShortcutScheduleQuery: EntityQuery {
    func entities(for identifiers: [ShortcutScheduleEntity.ID]) async throws -> [ShortcutScheduleEntity] {
        await MainActor.run {
            CompanionManager.shared.shortcutActions.scheduleChoices(includingPaused: true)
                .filter { identifiers.contains($0.identifier) }
                .map { ShortcutScheduleEntity(id: $0.identifier, title: $0.title, elfName: $0.elfName) }
        }
    }

    func suggestedEntities() async throws -> [ShortcutScheduleEntity] {
        await MainActor.run {
            CompanionManager.shared.shortcutActions.scheduleChoices()
                .map { ShortcutScheduleEntity(id: $0.identifier, title: $0.title, elfName: $0.elfName) }
        }
    }
}

// MARK: - Actions

struct AskAnElfIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask an Elf"
    static let description = IntentDescription(
        "Sends text to an Elf and returns its answer. Runs only while elfhub is open; the run shows in that Elf's chat."
    )

    @Parameter(title: "Elf", description: "Leave empty for the Elf you have selected in elfhub.")
    var elf: ShortcutElfEntity?

    @Parameter(title: "Text")
    var text: String

    static var parameterSummary: some ParameterSummary {
        Summary("Ask \(\.$elf): \(\.$text)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let answerText = await CompanionManager.shared.shortcutActions.askElf(elfIdentifier: elf?.id, text: text)
        return .result(value: answerText)
    }
}

struct StartAnElfTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Start a task"
    static let description = IntentDescription(
        "Gives an Elf a task to work on in the background. Runs only while elfhub is open; the report shows in that Elf's chat."
    )

    @Parameter(title: "Elf", description: "Leave empty for the Elf you have selected in elfhub.")
    var elf: ShortcutElfEntity?

    @Parameter(title: "Instruction")
    var instruction: String

    static var parameterSummary: some ParameterSummary {
        Summary("Have \(\.$elf) work on \(\.$instruction)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let startedText = CompanionManager.shared.shortcutActions.startTask(elfIdentifier: elf?.id, instruction: instruction)
        return .result(value: startedText)
    }
}

struct RunElfScheduleNowIntent: AppIntent {
    static let title: LocalizedStringResource = "Run a schedule now"
    static let description = IntentDescription(
        "Runs one of your Elfs' schedules once, now, as it would run on time. Runs only while elfhub is open."
    )

    @Parameter(title: "Schedule")
    var schedule: ShortcutScheduleEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$schedule) now")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let runText = await CompanionManager.shared.shortcutActions.runScheduleNow(scheduleIdentifier: schedule.id)
        return .result(value: runText)
    }
}
