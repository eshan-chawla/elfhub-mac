//
//  KitCommandRunApproval.swift
//  elfhub
//
//  A kit command whose effects (declared ∪ found by KitEffectInference)
//  include publish, message, purchase, delete or account asks on the
//  approval card every run (Kit Spec §5, "yes, every run"; the owner's
//  0.3.0 decision): kit commands are otherwise a named exception to the
//  consent gate and run without a per-run prompt.
//
//  The card (`KitCommandRunEffect`) says the kit, the command, those effects
//  in words and its site or app, and shows the exact inputs with their
//  hidden characters made visible — a secret input (a password format, a
//  name like token or PIN) masked. No Always allow is ever offered, and no
//  spoken verb answers it: a click or an exact typed answer only.
//
//  What runs is exactly the stored inputs, and only while the kit's files are
//  as they were when the card was asked (their fingerprint) and the kit may
//  still run (`KitCommandRunPerformer`'s precondition; the runner checks the
//  same with `KitHighImpactRunApproval`). In a turn, the kit tool attaches
//  its own run to the card and the performer carries out that one; a
//  background task parks on the card, and its answer runs the command here.
//  The gate writes the one action-log entry, never the inputs.
//

import Foundation

nonisolated enum KitCommandRunEffect: ElfEffectKindDefinition {
    struct Input: Codable, Equatable, Sendable {
        let name: String
        let value: String
        /// Shown masked; never kept in a parked card (`KitTool` refuses to park one).
        let isSecret: Bool
    }

    struct Payload: Codable, Equatable, Sendable {
        let kitSlug: String
        let commandSlug: String
        let kitName: String
        let commandName: String
        let commandKind: String
        let highImpactEffects: [KitEffect]
        /// The kit's sites and apps, as written in its files.
        let websiteHosts: [String]
        let applicationBundleIdentifiers: [String]
        /// In the command's own order, then any others by name: exactly what runs.
        let inputs: [Input]
        /// The kit's files when the card was asked: a change after refuses the run.
        let kitFingerprint: String
        /// A page command shown in front (the user said yes to seeing it).
        let showsPage: Bool

        var commandReference: KitCommandReference? {
            KitCommandReference(kitSlug: kitSlug, commandSlug: commandSlug)
        }

        var inputValues: [String: String] {
            Dictionary(inputs.map { ($0.name, $0.value) }, uniquingKeysWith: { first, _ in first })
        }
    }

    /// Never stored: Always allow is never offered for this kind.
    struct AlwaysAllowPattern: Codable, Equatable, Sendable {}

    static let kind = ElfEffectKind(rawValue: "kit-command-run")
    /// The inputs reach a script as values, never as a command line; their
    /// hidden characters are shown on the card rather than refused.
    static let runsCommands = false

    /// The payload for one run of a command, its inputs in the command's order.
    static func payload(
        command: KitCommand,
        of kit: Kit,
        reference commandReference: KitCommandReference,
        inputs inputValues: [String: String],
        highImpactEffects: [KitEffect],
        kitFingerprint: String,
        showsPage: Bool
    ) -> Payload {
        let declaredInputNames = command.inputs.map(\.name)
        let orderedInputNames = declaredInputNames.filter { inputValues[$0] != nil }
            + inputValues.keys.filter { !declaredInputNames.contains($0) }.sorted()
        let orderedInputs = orderedInputNames.map { inputName in
            let declaredInput = command.inputs.first { $0.name == inputName } ?? KitCommandInput(name: inputName, description: "")
            return Input(name: inputName, value: inputValues[inputName] ?? "", isSecret: declaredInput.isSecret)
        }
        return Payload(
            kitSlug: commandReference.kitSlug,
            commandSlug: commandReference.commandSlug,
            kitName: kit.name,
            commandName: command.name,
            commandKind: command.kind.rawValue,
            highImpactEffects: KitEffect.ordered(highImpactEffects),
            websiteHosts: kit.websiteHosts,
            applicationBundleIdentifiers: kit.applicationBundleIdentifiers,
            inputs: orderedInputs,
            kitFingerprint: kitFingerprint,
            showsPage: showsPage
        )
    }

    static func plainWords(for payload: Payload) -> String {
        "Run a kit command that " + KitEffectInference.plainWordsList(payload.highImpactEffects)
    }

    static func shownPlainWords(for payload: Payload) -> String {
        let effectsText = ListFormatter.localizedString(byJoining: KitEffect.ordered(payload.highImpactEffects).map(\.shownWords))
        return String(
            localized: "Run a kit command that \(effectsText)",
            comment: "Approval card and status pill: a kit command that asks every run; a list like “sends messages and deletes things”."
        )
    }

    /// Kit, command, place, effects, then every input exactly as it runs
    /// (a secret one masked). Payload values go in through `visibleOnOneLine`.
    static func displayText(for payload: Payload) -> String {
        let kitName = ElfEffectPayloadText.visibleOnOneLine(payload.kitName)
        let kitSlug = ElfEffectPayloadText.visibleOnOneLine(payload.kitSlug)
        let commandName = ElfEffectPayloadText.visibleOnOneLine(payload.commandName)
        let commandReferenceText = ElfEffectPayloadText.visibleOnOneLine("\(payload.kitSlug)/\(payload.commandSlug)")
        var displayLines = [
            String(localized: "Kit: \(kitName) (\(kitSlug))", comment: "Kit command approval card: the kit's name and its short name."),
            String(localized: "Command: \(commandName) (\(commandReferenceText))", comment: "Kit command approval card: the command's name and kit/command."),
        ]
        if !payload.websiteHosts.isEmpty {
            let sitesText = ElfEffectPayloadText.visibleOnOneLine(payload.websiteHosts.joined(separator: ", "))
            displayLines.append(String(localized: "Sites: \(sitesText)", comment: "Kit command approval card: the websites the kit works on."))
        }
        if !payload.applicationBundleIdentifiers.isEmpty {
            let appsText = ElfEffectPayloadText.visibleOnOneLine(payload.applicationBundleIdentifiers.joined(separator: ", "))
            displayLines.append(String(localized: "Apps: \(appsText)", comment: "Kit command approval card: the apps the kit works in (bundle identifiers)."))
        }
        let effectsText = ListFormatter.localizedString(byJoining: KitEffect.ordered(payload.highImpactEffects).map(\.shownWords))
        displayLines.append(String(localized: "It \(effectsText).", comment: "Kit command approval card: what the command does; a list like “sends messages”."))
        if payload.showsPage {
            displayLines.append(String(localized: "Shows its page in front.", comment: "Kit command approval card: a page command whose page is shown in front."))
        }
        if payload.inputs.isEmpty {
            displayLines.append(String(localized: "No inputs.", comment: "Kit command approval card: the command runs with no input values."))
        } else {
            displayLines.append(String(localized: "Inputs:", comment: "Kit command approval card: heading before the input values, one per line."))
            for input in payload.inputs {
                let inputName = ElfEffectPayloadText.visibleOnOneLine(input.name)
                if input.isSecret {
                    displayLines.append(String(
                        localized: "\(inputName): ●●●● (hidden)",
                        comment: "Kit command approval card: a secret input's value, never shown; the input's name."
                    ))
                } else {
                    displayLines.append(inputName + ": " + ElfEffectPayloadText.visibleOnOneLine(input.value))
                }
            }
        }
        return displayLines.joined(separator: "\n")
    }

    /// Never: these effects ask every run.
    static func alwaysAllowOffer(for payload: Payload) -> ElfEffectAlwaysAllowProposal<AlwaysAllowPattern>? {
        nil
    }

    static func pattern(_ pattern: AlwaysAllowPattern, covers payload: Payload) -> Bool {
        false
    }
}

/// The card's gate and performer, handed to the kit tool (nil: a
/// high-impact command can't run there).
struct KitHighImpactApprovals {
    let gate: ElfEffectApprovalGate
    let performer: KitCommandRunPerformer
}

/// Carries out an allowed kit command run: the kit tool's own run attached
/// to the card in a turn, or the command itself for a parked task's card.
@MainActor
final class KitCommandRunPerformer: ElfEffectPerforming {
    typealias Definition = KitCommandRunEffect

    private let library: KitLibrary
    private let runner: KitCommandRunner
    /// The kit tool's run for a foreground card, by request: it runs the command as the tool would, with the approval.
    private var attachedRunsByRequestIdentifier: [UUID: () async -> ElfEffectPerformanceResult] = [:]
    /// A parked card's run in progress, so stopping its task stops it.
    private var stopSignalsByRequestIdentifier: [UUID: KitRunStopSignal] = [:]

    init(library: KitLibrary, runner: KitCommandRunner) {
        self.library = library
        self.runner = runner
    }

    func attach(_ run: @escaping () async -> ElfEffectPerformanceResult, toApprovalRequestIdentifier requestIdentifier: UUID) {
        attachedRunsByRequestIdentifier[requestIdentifier] = run
    }

    func detachRun(fromApprovalRequestIdentifier requestIdentifier: UUID) {
        attachedRunsByRequestIdentifier.removeValue(forKey: requestIdentifier)
    }

    /// Stops a parked card's run (its task was stopped while it ran).
    func stop(requestIdentifier: UUID) {
        stopSignalsByRequestIdentifier[requestIdentifier]?.stop()
    }

    /// The approval the runner checks, from the card's payload.
    static func runApproval(for payload: KitCommandRunEffect.Payload, commandReference: KitCommandReference) -> KitHighImpactRunApproval {
        KitHighImpactRunApproval(commandReference: commandReference, kitFingerprint: payload.kitFingerprint, inputs: payload.inputValues)
    }

    func preconditionFailure(for payload: KitCommandRunEffect.Payload, elf: Elf) async -> String? {
        guard let commandReference = payload.commandReference,
              !library.turnedOffKitSlugs().contains(commandReference.kitSlug),
              library.command(commandReference) != nil else {
            return "there's no command \(payload.kitSlug)/\(payload.commandSlug) any more."
        }
        if let reasonItCantRun = KitCommandRunner.reasonItCantRun(trust: library.trust(forKitSlug: commandReference.kitSlug), kitSlug: commandReference.kitSlug) {
            return reasonItCantRun
        }
        guard let kitFingerprintNow = try? library.contents(ofKitSlug: commandReference.kitSlug).fingerprint,
              kitFingerprintNow == payload.kitFingerprint else {
            return "the \(payload.kitName) kit's files changed since the card showed it, so \(commandReference) wasn't run."
        }
        return nil
    }

    func perform(_ payload: KitCommandRunEffect.Payload, approvedRequest: ElfEffectApprovalRequest, elf: Elf) async -> ElfEffectPerformanceResult {
        if let attachedRun = attachedRunsByRequestIdentifier.removeValue(forKey: approvedRequest.id) {
            return await attachedRun()
        }
        // A parked task's card: the run ended when it parked, so the command runs here, as a script or page code.
        guard let commandReference = payload.commandReference,
              let (_, command) = library.command(commandReference),
              command.kind == .terminal || command.kind == .screen || command.kind == .page else {
            return ElfEffectPerformanceResult(happened: false, resultText: "this command can only run while the user is here.")
        }
        let stopSignal = KitRunStopSignal()
        stopSignalsByRequestIdentifier[approvedRequest.id] = stopSignal
        defer { stopSignalsByRequestIdentifier.removeValue(forKey: approvedRequest.id) }
        let result = await runner.run(
            commandReference,
            inputs: payload.inputValues,
            startedBy: .elf(name: elf.configuration.identity.name),
            stopSignal: stopSignal,
            showsPageInFront: payload.showsPage && command.kind == .page,
            highImpactApproval: Self.runApproval(for: payload, commandReference: commandReference)
        )
        return Self.performanceResult(of: result, commandReference: commandReference, command: command)
    }

    /// What the gate and the Elf get from a run: done, refused before it
    /// started (nothing happened), or started and not finished (it may have).
    static func performanceResult(of result: KitCommandResult, commandReference: KitCommandReference, command: KitCommand) -> ElfEffectPerformanceResult {
        switch result.outcome {
        case .done:
            return ElfEffectPerformanceResult(
                happened: true,
                resultText: "\(commandReference) done: \(KitTool.resultForModel(of: command, result: result))",
                // What the command printed or read may steer what the Elf does next.
                influencedBy: [.web]
            )
        case .failed where result.wasRefusedBeforeStarting:
            return ElfEffectPerformanceResult(happened: false, resultText: result.summary)
        case .failed, .stopped:
            let endingText = result.outcome == .stopped ? "was stopped" : "didn't finish: \(KitTool.failureReasonForModel(result))"
            return ElfEffectPerformanceResult(
                happened: false,
                resultText: "\(commandReference) \(endingText)",
                influencedBy: [.web],
                mayHaveHappened: true
            )
        }
    }
}
