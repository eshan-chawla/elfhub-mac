import Foundation

// Picks the model that answers: the user's chosen model first, then their fallback list in its order. The chain is pure:
// whether a model is ready, cooling down or at a spend limit is asked through closures, so the store, the pipeline and
// the tests share one rule. Its spend-limit checks are quiet; `SpendLimitRouting.admitTurn` makes the one check that may
// raise a notice, on the model chosen here.

/// One model in the user's fallback list (Settings › Models), by its configuration's id.
struct LanguageModelFallbackEntry: Codable, Equatable, Identifiable {
    static let maximumCount = 3

    var configurationIdentifier: UUID
    /// Lets this cloud model answer for a model on this Mac or the user's network. Off by default: a private model's
    /// prompts and screenshots go to the cloud only when the user said so.
    var answersForModelsOnThisMacOrNetwork: Bool = false

    var id: UUID { configurationIdentifier }

    private enum CodingKeys: String, CodingKey {
        case configurationIdentifier, answersForModelsOnThisMacOrNetwork
    }
}

// In an extension, so the memberwise initializer stays.
extension LanguageModelFallbackEntry {
    /// A tick that's missing (an entry written before the tick existed) or doesn't read is off, the private choice.
    /// Keys a newer build adds are ignored.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        configurationIdentifier = try container.decode(UUID.self, forKey: .configurationIdentifier)
        answersForModelsOnThisMacOrNetwork = (try? container.decodeIfPresent(
            Bool.self,
            forKey: .answersForModelsOnThisMacOrNetwork
        )) ?? false
    }
}

extension ProviderConfiguration {
    /// Requests stay on this Mac or the user's own network, never on the internet. A cloud fallback answers for such a
    /// model only with its entry's tick.
    var keepsRequestsOffTheInternet: Bool {
        // Ollama serves a "-cloud" or ":cloud" model from localhost but sends its requests on to Ollama's cloud.
        if OllamaWireFormat.isCloudModelName(model) { return false }
        return runsLocally || isOnPrivateNetwork
    }
}

/// What a fallback must be able to do for the work it would take over. The primary is never judged on it: the code that
/// picks the primary for that work already does (`ElfTaskScheduler.workerConfiguration`, `ScreenAgentSettings`).
enum LanguageModelWorkRequirement: Equatable {
    /// A foreground turn: any model can answer, in text if it can't see the screen or call tools.
    case answersTurn
    /// Background tasks work through tools.
    case callsTools
    /// The screen agent sees the screen and acts through tools.
    case actsOnScreen

    func isMet(by configuration: ProviderConfiguration) -> Bool {
        switch self {
        case .answersTurn: return true
        case .callsTools: return configuration.supportsToolCalling
        case .actsOnScreen: return ScreenAgentSettings.canActOnScreen(configuration)
        }
    }
}

/// Why a model didn't answer.
enum LanguageModelPassOverReason: Equatable {
    /// Not set up: no key, or signed out. A fallback that isn't ready is never used; the ChatGPT plan as the primary is
    /// used last, so when nothing else can answer its own error asks the user to sign in.
    case notReady
    /// Failed a moment ago; used only when nothing else can answer.
    case coolingDown(LanguageModelCooldown)
    /// Its quiet spend-limit check stopped it on the way to a model that could answer.
    case spendLimitReached(SpendLimitReachedError)
    /// A fallback that can't call tools (background work) or can't see and act on the screen (screen work).
    case cannotDoTheWork
    /// A cloud fallback without the tick, for a model on this Mac or the user's network.
    case cloudNotAllowedForPrivateModel
    /// Left out by the caller: this turn already ran on it and it failed, or a restart could only meet the same failure
    /// on it (`CompanionTurnPipeline.configurationIdentifiersARestartLeavesOut`).
    case alreadyTriedThisTurn
}

struct LanguageModelPassedOver: Equatable {
    let configuration: ProviderConfiguration
    let reason: LanguageModelPassOverReason
}

/// The chain's answer: the model that answers, and why the models before it didn't.
struct LanguageModelSelection: Equatable {
    /// The user's chosen model, or a side Elf's own.
    let primary: ProviderConfiguration
    /// Nil only when every model was tried this turn or ruled out.
    let answering: ProviderConfiguration?
    /// The quiet check's result for `answering`. Stopped only when every model left is at a spend limit, so the first
    /// of them answers with its stop (phase 4's, the last resort). `.allowed` when `answering` is nil.
    let answeringSpendLimitCheck: SpendLimitCheck
    /// In the list's order, the primary first. A model ruled out this turn is always listed; a model stopped at its
    /// spend limit on the way is listed; a cooling or signed-out model is listed only when it comes before the model
    /// that answers. The model that answers is never listed.
    let passedOver: [LanguageModelPassedOver]

    var isOnFallback: Bool {
        guard let answering else { return false }
        return answering.id != primary.id
    }

    var passedOverAtSpendLimit: [SpendLimitReachedError] {
        passedOver.compactMap { passedOverModel in
            if case .spendLimitReached(let spendLimitReachedError) = passedOverModel.reason { return spendLimitReachedError }
            return nil
        }
    }

    /// The reason a switch notice gives, or nil when the primary answers or was passed over for a reason no notice is
    /// about (already tried this turn: the restart that tried it says why).
    var reasonPrimaryWasPassedOver: LanguageModelFallbackReason? {
        guard let primaryPassedOver = passedOver.first(where: { $0.configuration.id == primary.id }) else { return nil }
        switch primaryPassedOver.reason {
        case .notReady: return .notReady
        case .coolingDown(let cooldown): return cooldown.reason
        case .spendLimitReached(let spendLimitReachedError): return .spendLimitReached(spendLimitReachedError)
        case .cannotDoTheWork, .cloudNotAllowedForPrivateModel, .alreadyTriedThisTurn: return nil
        }
    }

    /// Nothing could answer while an unticked cloud fallback was left, so the notice can say where to allow it.
    var cloudFallbacksWereHeldBack: Bool {
        answering == nil && passedOver.contains { $0.reason == .cloudNotAllowedForPrivateModel }
    }
}

enum LanguageModelFallbackChain {
    /// A model in the order it would be tried: the primary, then the list's entries.
    private struct Candidate {
        /// Its place in that order, so `passedOver` keeps the list's order whatever the tier.
        let position: Int
        let configuration: ProviderConfiguration
        /// Nil for the primary, which has no tick and is never judged on what it can do.
        let fallbackEntry: LanguageModelFallbackEntry?
    }

    /// Where a model goes before any spend limit is checked.
    private enum Placement {
        case ruledOut(LanguageModelPassOverReason)
        /// Ready and not cooling: tried in order.
        case firstTier
        /// Cooling, or the ChatGPT plan as the primary while signed out: tried only after every first-tier model. The
        /// reason is what it's listed under when a model it comes before answers instead.
        case lastTier(reasonIfPassedOver: LanguageModelPassOverReason)
    }

    /// Picks the first model that can answer under its spend limit, ready ones before cooling ones. When every model
    /// left is at a limit, the first of them answers with its stop. Spend limits are checked quietly here.
    /// `privacyOriginConfiguration` is the user's own model for the work, which the cloud tick is judged against when
    /// the chain starts from a fallback already answering in its place (the screen agent's pick for an Elf whose turn
    /// a fallback answers); nil when the primary is the user's own.
    static func select(
        primary: ProviderConfiguration,
        fallbackEntries: [LanguageModelFallbackEntry],
        configurations: [ProviderConfiguration],
        requirement: LanguageModelWorkRequirement,
        excludingConfigurationIdentifiers: Set<UUID>,
        privacyOriginConfiguration: ProviderConfiguration? = nil,
        isReady: (ProviderConfiguration) -> Bool,
        activeCooldown: (ProviderConfiguration) -> LanguageModelCooldown?,
        quietSpendLimitCheck: (ProviderConfiguration) -> SpendLimitCheck
    ) -> LanguageModelSelection {
        var passedOverWithPositions: [(position: Int, passedOver: LanguageModelPassedOver)] = []
        func recordPassedOver(_ candidate: Candidate, reason: LanguageModelPassOverReason) {
            passedOverWithPositions.append((
                position: candidate.position,
                passedOver: LanguageModelPassedOver(configuration: candidate.configuration, reason: reason)
            ))
        }

        var firstTierCandidates: [Candidate] = []
        var lastTierCandidates: [(candidate: Candidate, reasonIfPassedOver: LanguageModelPassOverReason)] = []
        for candidate in orderedCandidates(primary: primary, fallbackEntries: fallbackEntries, configurations: configurations) {
            let candidatePlacement = placement(
                of: candidate,
                privacyOriginConfiguration: privacyOriginConfiguration ?? primary,
                requirement: requirement,
                excludingConfigurationIdentifiers: excludingConfigurationIdentifiers,
                isReady: isReady,
                activeCooldown: activeCooldown
            )
            switch candidatePlacement {
            case .ruledOut(let reason):
                recordPassedOver(candidate, reason: reason)
            case .firstTier:
                firstTierCandidates.append(candidate)
            case .lastTier(let reasonIfPassedOver):
                lastTierCandidates.append((candidate: candidate, reasonIfPassedOver: reasonIfPassedOver))
            }
        }

        // First tier, then last tier, until a quiet check allows one.
        var answeringCandidate: Candidate?
        var candidatesStoppedOnTheWay: [(candidate: Candidate, spendLimitReachedError: SpendLimitReachedError)] = []
        var checkedPositions: Set<Int> = []
        let candidatesInTheOrderTried = firstTierCandidates
            + lastTierCandidates.map { lastTierCandidate in lastTierCandidate.candidate }
        for candidate in candidatesInTheOrderTried {
            checkedPositions.insert(candidate.position)
            if case .stopped(let spendLimitReachedError) = quietSpendLimitCheck(candidate.configuration) {
                candidatesStoppedOnTheWay.append((candidate: candidate, spendLimitReachedError: spendLimitReachedError))
                continue
            }
            answeringCandidate = candidate
            break
        }

        // Every model left is at a limit: the first stop stands, on the model it stopped.
        var answeringSpendLimitCheck = SpendLimitCheck.allowed
        if answeringCandidate == nil, let firstStop = candidatesStoppedOnTheWay.first {
            answeringCandidate = firstStop.candidate
            answeringSpendLimitCheck = .stopped(firstStop.spendLimitReachedError)
            candidatesStoppedOnTheWay.removeFirst()
        }
        for stoppedCandidate in candidatesStoppedOnTheWay {
            recordPassedOver(stoppedCandidate.candidate, reason: .spendLimitReached(stoppedCandidate.spendLimitReachedError))
        }

        // A cooling or signed-out model that comes before the one that answers was passed over; one after it was never
        // going to be asked.
        if let answeringCandidate {
            for lastTierCandidate in lastTierCandidates
            where !checkedPositions.contains(lastTierCandidate.candidate.position)
                && lastTierCandidate.candidate.position < answeringCandidate.position {
                recordPassedOver(lastTierCandidate.candidate, reason: lastTierCandidate.reasonIfPassedOver)
            }
        }

        return LanguageModelSelection(
            primary: primary,
            answering: answeringCandidate?.configuration,
            answeringSpendLimitCheck: answeringSpendLimitCheck,
            passedOver: passedOverWithPositions
                .sorted { earlierPassedOver, laterPassedOver in earlierPassedOver.position < laterPassedOver.position }
                .map { passedOverWithPosition in passedOverWithPosition.passedOver }
        )
    }

    /// The primary, then each entry's model. An entry whose model no longer exists, a model listed twice and an entry for
    /// the primary itself are skipped.
    private static func orderedCandidates(
        primary: ProviderConfiguration,
        fallbackEntries: [LanguageModelFallbackEntry],
        configurations: [ProviderConfiguration]
    ) -> [Candidate] {
        var candidates = [Candidate(position: 0, configuration: primary, fallbackEntry: nil)]
        var listedConfigurationIdentifiers: Set<UUID> = [primary.id]
        for fallbackEntry in fallbackEntries {
            guard !listedConfigurationIdentifiers.contains(fallbackEntry.configurationIdentifier),
                  let configuration = configurations.first(where: { $0.id == fallbackEntry.configurationIdentifier }) else {
                continue
            }
            listedConfigurationIdentifiers.insert(configuration.id)
            candidates.append(Candidate(position: candidates.count, configuration: configuration, fallbackEntry: fallbackEntry))
        }
        return candidates
    }

    /// The first rule that matches, in this order.
    private static func placement(
        of candidate: Candidate,
        privacyOriginConfiguration: ProviderConfiguration,
        requirement: LanguageModelWorkRequirement,
        excludingConfigurationIdentifiers: Set<UUID>,
        isReady: (ProviderConfiguration) -> Bool,
        activeCooldown: (ProviderConfiguration) -> LanguageModelCooldown?
    ) -> Placement {
        let configuration = candidate.configuration
        if excludingConfigurationIdentifiers.contains(configuration.id) {
            return .ruledOut(.alreadyTriedThisTurn)
        }
        if let fallbackEntry = candidate.fallbackEntry {
            if !requirement.isMet(by: configuration) {
                return .ruledOut(.cannotDoTheWork)
            }
            // Judged against the user's own model, never a fallback answering in its place: a cloud fallback the
            // user ticked for a model on this Mac doesn't open the way to every other cloud model.
            let wouldSendAPrivateModelsWorkToTheCloud = privacyOriginConfiguration.keepsRequestsOffTheInternet
                && !configuration.keepsRequestsOffTheInternet
            if wouldSendAPrivateModelsWorkToTheCloud && !fallbackEntry.answersForModelsOnThisMacOrNetwork {
                return .ruledOut(.cloudNotAllowedForPrivateModel)
            }
            if !isReady(configuration) {
                return .ruledOut(.notReady)
            }
        } else if configuration.kind == .chatGPTPlan && !isReady(configuration) {
            // A signed-out plan gives way, but still answers last so its error asks the user to sign in. Any other
            // primary that isn't ready stays in the first tier: its missing-key error says what to add.
            return .lastTier(reasonIfPassedOver: .notReady)
        }
        if let cooldown = activeCooldown(configuration) {
            return .lastTier(reasonIfPassedOver: .coolingDown(cooldown))
        }
        return .firstTier
    }
}
