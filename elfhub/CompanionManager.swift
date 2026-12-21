//
//  CompanionManager.swift
//  elfhub
//
//  Central state manager for the companion. Owns the push-to-talk pipeline
//  (dictation manager + global shortcut monitor), the turn pipeline
//  (screenshot → model → guidance decoding), and the overlay mounting.
//  On-screen guidance (pointer, annotations, status pill) is driven through
//  CompanionEventBus rather than by the overlay reading this object.
//

import AVFoundation
import Combine
import Foundation
import OSLog
import ScreenCaptureKit
import SwiftUI

enum CompanionVoiceState {
    case idle
    case listening
    case processing
    case responding
}

@MainActor
final class CompanionManager: ObservableObject {
    /// Single shared instance for the app lifetime — used by both the main
    /// window (Scene body) and the app-delegate-driven pipeline.
    @MainActor static let shared = CompanionManager()

    @Published private(set) var voiceState: CompanionVoiceState = .idle {
        didSet {
            guard voiceState != oldValue else { return }
            switch voiceState {
            case .listening: companionEventBus.emit(.listeningStarted)
            case .processing: companionEventBus.emit(.processingStarted)
            case .idle, .responding: break
            }
        }
    }
    /// The microphone level while push-to-talk records, for the overlay's
    /// listening dot only. Not @Published: it changes many times a second, and
    /// publishing it redrew every view that watches the manager.
    private let audioPowerLevelSubject = CurrentValueSubject<CGFloat, Never>(0)
    @Published private(set) var hasAccessibilityPermission = false
    @Published private(set) var hasScreenRecordingPermission = false
    @Published private(set) var hasMicrophonePermission = false
    @Published private(set) var hasScreenContentPermission = false

    /// Channel from this pipeline to the on-screen surfaces.
    let companionEventBus = CompanionEventBus()

    /// State for the overlay windows (pointer, annotations, status pill).
    lazy var screenGuidanceOverlayModel = ScreenGuidanceOverlayModel(
        eventBus: companionEventBus,
        audioPowerLevelPublisher: audioPowerLevelSubject.eraseToAnyPublisher()
    )

    /// Takes the Elf's lasting marks down when another app comes forward.
    private lazy var screenMarkPageTracker = ScreenMarkPageTracker(
        companionEventBus: companionEventBus,
        marksOnScreen: { [weak self] in self?.screenGuidanceOverlayModel.marksOnBoard ?? [] }
    )
    /// Keeps an Elf's marks on their element while its page scrolls (Show S3;
    /// needs Accessibility, reads every 0.1 s only while anchored marks are up).
    private lazy var screenMarkAnchorTracker = ScreenMarkAnchorTracker(
        companionEventBus: companionEventBus,
        elementReader: AccessibilityScreenMarkElementReader(),
        privacyEnvironment: .live(),
        markIdentifiersOnScreen: { [weak self] in
            self?.screenGuidanceOverlayModel.marksOnBoard.compactMap(\.markIdentifier) ?? []
        }
    )

    /// Watches for Esc while elfhub is listening, thinking, talking or showing
    /// guidance, so the user can stop all of it (see `stopEverythingOnEscape`).
    private let escapeStopMonitor = UserInterruptionMonitor()
    /// Times each turn's hops (transcript, first text, first speech, first
    /// action) into the local unified log.
    private let turnLatencyTimeline = CompanionTurnLatencyTimeline()
    private var escapeStopActivationCancellable: AnyCancellable?
    /// What Esc would stop now, so Esc leaves the tour only when it would
    /// stop nothing else (`GuidedTourEscapeFacts`).
    @Published private(set) var guidedTourEscapeFacts = GuidedTourEscapeFacts()
    private var guidedTourEscapeFactsCancellable: AnyCancellable?
    /// Reopening the chat from before the tour, waiting for a reply to settle.
    private var pendingTourReopenTask: Task<Void, Never>?
    /// "Stop" said out loud while a run acts (Settings › Tools and capabilities, off by default).
    private let spokenStopListener = SpokenStopListener()
    private var spokenStopListeningCancellable: AnyCancellable?

    let buddyDictationManager = BuddyDictationManager()
    let globalPushToTalkShortcutMonitor = GlobalPushToTalkShortcutMonitor()
    /// The Dictate key: the user's words typed into the field they're in,
    /// in any app (FocusedFieldDictationController.swift).
    lazy var focusedFieldDictationController = FocusedFieldDictationController(
        buddyDictationManager: buddyDictationManager,
        companionEventBus: companionEventBus
    )
    let overlayWindowManager = OverlayWindowManager()
    /// The floating notepad elfhub writes explanations into while it speaks.
    let notepadPanelManager = NotepadPanelManager()
    /// A spoken reply's checklist, table, chart and picture cards, floating
    /// on screen until the user closes them or presses Esc. Driven only by
    /// `companionEventBus` events; new cards open beside the notepad.
    lazy var screenCardPanelManager = ScreenCardPanelManager(otherOccupiedWindowFrames: { [weak self] in
        self?.notepadPanelManager.notepadWindowFrame.map { [$0] } ?? []
    })
    /// Offers to file an unexpected error as a GitHub issue (redacted, the
    /// user reads and edits it, nothing sent without them).
    let errorReportPresenter = ErrorReportPresenter()
    /// The popup that asks for the user's okay before an Elf acts on the
    /// screen (Return to go ahead, Esc to cancel).
    /// The card that asks for the mouse and keyboard while the user works
    /// alongside the screen agent (answered only by a click).
    private lazy var mouseHandOffCardManager = MouseHandOffCardManager(screenActionCoordinator: screenActionCoordinator)
    private lazy var screenActionApprovalPanelManager = ScreenActionApprovalPanelManager(
        screenActionCoordinator: screenActionCoordinator,
        askingElf: { [unowned self] in
            self.elfManager.elf(withIdentifier: self.elfScreenHolder.elfIdentifier) ?? self.elfManager.mainElf
        }
    )
    /// Owns real screen actions (click/type/scroll/key), the per-turn consent
    /// gate, and their preferences. CompanionManager only routes into it, keeping
    /// this file thin.
    let screenActionCoordinator = ScreenActionCoordinator()
    /// The approval card for effects that aren't screen steps (a calendar
    /// change, a connector call, a command): features register how their
    /// effect runs, tools ask through it, background tasks park on it.
    let effectApprovalGate = ElfEffectApprovalGate()
    /// Calendar, Reminders, Contacts and Messages: the stores (EventKit, Contacts and the Messages database in the app, memory in the
    /// unit-test host), their access and the change log with Undo.
    let macDataServices = MacDataServices.makeForThisProcess()
    /// The connector servers the user added (Settings › Tools and capabilities › Connectors). Lazy, so a Refresh can
    /// reach every Elf's Always allow list (a tool that changed loses its Always allow).
    /// Runs the command tool's lines (A3): a clean environment, the user's login shell PATH read once (never in the
    /// unit-test host), every process group stopped at quit with the connectors' commands.
    lazy var elfCommandRunner = ElfCommandRunner(
        loginShellPathReader: CompanionManager.isRunningUnitTests
            ? ConnectorFixedLoginShellPathReader(fixedPath: nil) as ConnectorLoginShellPathReading
            : ConnectorUsersLoginShellPathReader()
    )
    lazy var connectorServices = ConnectorServices.makeForThisProcess(alwaysAllowStoresProvider: { [weak self] in
        self?.elfManager.elfs.map { ElfEffectAlwaysAllowStore(home: $0.home) } ?? []
    })

    /// Which model the next turn uses: one of the user's own providers (a
    /// cloud API with their key, or a model on this Mac). Exposed so the
    /// Models UI can read/edit it.
    let providerConfigurationStore = ProviderConfigurationStore()
    private var providerConfigurationStoreCancellable: AnyCancellable?
    /// Rebuilds speech recognition when a saved key changes (Settings › Providers and keys).
    private var serviceAccountStoreCancellable: AnyCancellable?

    /// Every Elf's stream and the files beside its messages, saved only on this Mac.
    let chatConversationStore = ChatConversationStore()
    /// The elf the user talks to: its home folder, soul, profile, skills and config.
    let elfManager = ElfManager(elfsDirectory: CompanionManager.elfsDirectoryForThisProcess)

    /// The real Elfs folder, except inside the unit-test host, which gets a
    /// throwaway one: the host app starts this manager too, and must never
    /// create, move or change the user's real Elfs.
    private static var elfsDirectoryForThisProcess: URL {
        guard isRunningUnitTests else { return ElfHome.defaultElfsDirectory }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-test-host-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(ElfsFolderMigration.currentFolderName, isDirectory: true)
    }

    /// The kits every Elf shares (KitLibrary): the real Kits folder, or a
    /// throwaway one in the unit-test host.
    let kitLibrary = KitLibrary(directory: CompanionManager.kitsDirectoryForThisProcess)

    private static var kitsDirectoryForThisProcess: URL {
        guard isRunningUnitTests else { return KitLibrary.defaultKitsDirectory }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-test-host-kits-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Kits", isDirectory: true)
    }

    /// Runs kit commands; screen steps go through KitActServer and page
    /// code through the browser extension (neither in the unit-test host,
    /// so no command acts there).
    lazy var kitCommandRunner = KitCommandRunner(
        library: kitLibrary,
        sessionRegistry: CompanionManager.isRunningUnitTests ? nil : KitActServer.shared,
        isActionModeEnabled: { [weak self] in self?.screenActionCoordinator.isActionModeEnabled ?? false },
        hasAccessibilityPermission: { [weak self] in self?.hasAccessibilityPermission ?? false },
        pageCodeRunner: CompanionManager.isRunningUnitTests ? nil : KitPageCodeRunner(channel: LiveKitPageCodeChannel(bridge: .shared)),
        onScreenOrPageCommandStarting: { [weak self] in self?.focusedFieldDictationController.stopWatchingCorrections() }
    )

    /// Runs a high-impact kit command (publish, message, purchase, delete,
    /// account) once the user allowed it on its approval card.
    lazy var kitCommandRunPerformer = KitCommandRunPerformer(library: kitLibrary, runner: kitCommandRunner)

    /// Checks kits that aren't elfhub's own with the user's own language
    /// model (never in the unit-test host, which makes no requests).
    lazy var kitAuditor = KitAuditor(
        library: kitLibrary,
        modelReviewer: { [weak self] in
            guard let self, !CompanionManager.isRunningUnitTests,
                  let reviewConfiguration = self.providerConfigurationStore.configurationForNextTurn(),
                  let reviewProvider = try? self.providerConfigurationStore.makeProvider(for: reviewConfiguration) else { return nil }
            return KitModelReviewer(modelName: reviewConfiguration.model) { reviewRequest in
                try await reviewProvider.streamResponse(reviewRequest, onStreamEvent: { _ in }).text
            }
        }
    )

    /// Bumped whenever kits are added, removed, turned off or checked, so
    /// Settings › Kits reads the folder again.
    @Published private(set) var kitLibraryRevision = 0

    func noteKitLibraryChanged() {
        kitLibraryRevision += 1
    }

    /// Kit commands to repair in the background once the request that
    /// found them wanting is answered (KitRepair).
    lazy var kitRepairQueue = KitRepairQueue(
        library: kitLibrary,
        startRepair: { [weak self] repairRequest in self?.startKitRepair(repairRequest) ?? false },
        isRepairUnderway: { [weak self] commandReference in self?.elfTaskScheduler.isKitRepairUnderway(commandReference) ?? false }
    )

    /// The Elf a repair runs as: the one that ran the command, or the main Elf when it's gone.
    private func repairingElfIdentifier(for repairRequest: KitRepairRequest) -> String {
        elfManager.elf(withIdentifier: repairRequest.elfIdentifier) != nil ? repairRequest.elfIdentifier : ElfManager.mainElfIdentifier
    }

    /// An automatic repair whose background model is at a spend limit isn't asked for, so nothing promises it and
    /// the gate's reached notice is the only word; one the user asked for always goes ahead (it pauses at the limit).
    private func isKitRepairHeldBackAtSpendLimit(_ repairRequest: KitRepairRequest) -> Bool {
        KitRepairQueue.isHeldBackAtSpendLimit(wasAskedByUser: repairRequest.wasAskedByUser) {
            guard let repairingElf = elfManager.elf(withIdentifier: repairingElfIdentifier(for: repairRequest)) else { return nil }
            return spendLimitCheckForBackgroundWork(of: repairingElf)
        }
    }

    /// A repair as a background task for the Elf that ran the command,
    /// reporting into the chat it came from. Never in the unit-test host.
    /// Returns whether it was queued: an automatic repair held back at a
    /// spend limit isn't, so it isn't this code's one automatic repair and a
    /// later failure asks again. One the user asked for (fix_command) is
    /// queued whatever the limit: its task pauses with the spend-limit
    /// question, so the repair the Elf promised is never dropped.
    private func startKitRepair(_ repairRequest: KitRepairRequest) -> Bool {
        guard !CompanionManager.isRunningUnitTests,
              let (kit, command) = kitLibrary.command(repairRequest.commandReference),
              !isKitRepairHeldBackAtSpendLimit(repairRequest) else { return false }
        let repairTask = try? elfTaskScheduler.enqueue(
            elfIdentifier: repairingElfIdentifier(for: repairRequest),
            instruction: KitRepairInstruction.text(
                for: repairRequest,
                command: command,
                kit: kit,
                currentCode: kitLibrary.readScript(of: repairRequest.commandReference)
            ),
            originConversationIdentifier: repairRequest.conversationIdentifier,
            kitRepairCommand: repairRequest.commandReference.description,
            title: KitRepairInstruction.title(command: command, kit: kit)
        )
        return repairTask != nil
    }

    /// The kits and the `kit` tool for a turn or a background run: every
    /// kit the user hasn't turned off. Read once when the turn begins.
    func kitsForTurn() -> KitsForTurn {
        let commandSaver = kitCommandSaver
        let learnsCommandsAutomatically = KitLearningSettings.learnsCommandsAutomatically()
        return KitsForTurn(
            kits: kitLibrary.readKitsForPromptIndex(),
            commandSaver: commandSaver,
            learnsCommandsAutomatically: learnsCommandsAutomatically,
            isActionModeEnabled: screenActionCoordinator.isActionModeEnabled,
            isExtensionConnected: kitCommandRunner.pageCodeRunner?.isExtensionConnected ?? false,
            makeTools: { [weak self, kitLibrary] screenWork, reportKitActivity in
                let runner = self?.kitCommandRunner ?? KitCommandRunner(
                    library: kitLibrary, sessionRegistry: nil, isActionModeEnabled: { false }, hasAccessibilityPermission: { false }
                )
                return KitsForTurn.allKitTools(
                    library: kitLibrary,
                    runner: runner,
                    auditor: self?.kitAuditor,
                    commandSaver: commandSaver,
                    learnsCommandsAutomatically: learnsCommandsAutomatically,
                    isActionModeEnabled: { [weak self] in self?.screenActionCoordinator.isActionModeEnabled ?? false },
                    hasAccessibilityPermission: { [weak self] in self?.hasAccessibilityPermission ?? false },
                    screenWork: screenWork,
                    reportKitActivity: reportKitActivity,
                    requestRepair: { [weak self] repairRequest in
                        // Held back at a spend limit (automatic only): false, so no activity line or sentence promises it.
                        guard let self, !self.isKitRepairHeldBackAtSpendLimit(repairRequest) else { return false }
                        return self.kitRepairQueue.request(repairRequest)
                    },
                    highImpactApprovals: self.map { KitHighImpactApprovals(gate: $0.effectApprovalGate, performer: $0.kitCommandRunPerformer) }
                )
            }
        )
    }

    /// Saves the commands Elfs make into their own kits (KitCommandSaver),
    /// staging backups in a throwaway folder in the unit-test host.
    lazy var kitCommandSaver = KitCommandSaver(
        library: kitLibrary,
        auditor: kitAuditor,
        stagingDirectory: CompanionManager.isRunningUnitTests
            ? kitLibrary.directory.deletingLastPathComponent().appendingPathComponent("Imports", isDirectory: true)
            : ElfImporter.defaultImportsDirectory
    )

    // MARK: Official kits

    /// elfhub's official kit registry on GitHub (KitRegistry), read once a
    /// day while "Keep official kits up to date" is on and when the user
    /// presses Update now, Browse, Add or Update in Settings › Kits. None in the
    /// unit-test host, which makes no requests.
    let kitRegistryClient: KitRegistryClient? = CompanionManager.isRunningUnitTests ? nil : KitRegistryClient()

    /// Adds and updates official kits once a day while its switch is on
    /// (started in start()). None in the unit-test host.
    lazy var kitRegistryUpdater: KitRegistryUpdater? = kitRegistryClient.map { registryClient in
        KitRegistryUpdater(
            registryClient: registryClient,
            library: kitLibrary,
            installVerifiedPackage: { [weak self] verifiedPackage in
                guard let self else { throw CancellationError() }
                return try self.installOfficialKit(verifiedPackage)
            }
        )
    }

    /// Adds (or updates, keeping what the user changed) a registry kit
    /// whose .kit matched its entry; it runs without a check while its
    /// files stay as added.
    @discardableResult
    func installOfficialKit(_ verifiedPackage: KitVerifiedRegistryPackage) throws -> KitOfficialInstallResult {
        let installResult = try KitOfficialInstaller.install(
            verifiedPackage,
            library: kitLibrary,
            stagingDirectory: CompanionManager.isRunningUnitTests
                ? kitLibrary.directory.deletingLastPathComponent().appendingPathComponent("Imports", isDirectory: true)
                : ElfImporter.defaultImportsDirectory,
            trashItem: CompanionManager.isRunningUnitTests
                ? { itemURL in try FileManager.default.removeItem(at: itemURL) }
                : { itemURL in try FileManager.default.trashItem(at: itemURL, resultingItemURL: nil) }
        )
        noteKitLibraryChanged()
        return installResult
    }

    // MARK: Importing .kit files

    /// A .kit waiting for the user to look at what it would add.
    struct PendingKitImport: Identifiable {
        let id = UUID()
        let preview: KitImportPreview
    }

    @Published var pendingKitImport: PendingKitImport?
    /// Why the last .kit couldn't be read or added, for an alert.
    @Published var kitImportErrorMessage: String?
    private var queuedKitImportURLs: [URL] = []
    private var isPreparingKitImport = false

    /// Queues a .kit; each is read and checked off the main thread (writing
    /// nothing) and what it would add shown in the main window, one at a time.
    func requestKitImport(from packageURL: URL) {
        queuedKitImportURLs.append(packageURL)
        showNextKitImportIfReady()
    }

    private func showNextKitImportIfReady() {
        guard isReadyForElfImports, pendingKitImport == nil, kitImportErrorMessage == nil, !isPreparingKitImport,
              !queuedKitImportURLs.isEmpty else { return }
        let packageURL = queuedKitImportURLs.removeFirst()
        isPreparingKitImport = true
        MainWindowPresenter.showMainWindow()
        Task { @MainActor [weak self] in
            let validationResult = await Task.detached(priority: .userInitiated) { () -> Result<KitValidatedPackage, Error> in
                Result { try KitPackage.readAndValidate(packageURL: packageURL) }
            }.value
            guard let self else { return }
            self.isPreparingKitImport = false
            do {
                self.pendingKitImport = PendingKitImport(preview: try KitImporter.preview(
                    validatedPackage: try validationResult.get(),
                    library: self.kitLibrary
                ))
            } catch {
                self.kitImportErrorMessage = Self.unreadableImportFileAlertText(fileName: packageURL.lastPathComponent, error: error)
            }
        }
    }

    /// The alert's words for a .elf or .kit that couldn't be read: what was wrong with the file, then what to do. Only a
    /// wrong, damaged or changed file is helped by checking it; a refusal about what the file is (made by another build,
    /// too large, too many files) says what happened and stops — a newer elfhub's already says to update.
    nonisolated static func unreadableImportFileAlertText(fileName: String, error: Error) -> String {
        let errorDescription = error.localizedDescription
        guard checkingTheFileCanHelp(with: error) else {
            return String(localized: "\(fileName): \(errorDescription)",
                comment: "Alert text for an import file that couldn't be read: file name, then why.")
        }
        return String(
            localized: "\(fileName): \(errorDescription) Check the file and try again.",
            comment: "Alert text for an import file that couldn't be read, with what to do."
        )
    }

    nonisolated private static func checkingTheFileCanHelp(with error: Error) -> Bool {
        if let elfRejection = error as? ElfImportRejection {
            switch elfRejection {
            case .madeByAnEarlyTestBuild, .madeByANewerElfhub, .tooManyEntries, .tooLarge:
                return false
            case .notAnElfFile, .missingOrDamagedManifest, .unsupportedEntry, .unsafePath, .unexpectedEntry, .duplicateEntry,
                 .checksumMismatch:
                return true
            }
        }
        if let kitProblem = error as? KitImportProblem {
            let refusalsAboutWhatTheFileIs: [KitImportProblem] = [
                .madeByANewerElfhub,
                .tooLargeToRead,
                KitPackage.kitProblem(for: .tooManyEntries),
                KitPackage.kitProblem(for: .tooLarge),
            ]
            return !refusalsAboutWhatTheFileIs.contains(kitProblem)
        }
        return true
    }

    func cancelPendingKitImport() {
        pendingKitImport = nil
        showNextKitImportIfReady()
    }

    func dismissKitImportError() {
        kitImportErrorMessage = nil
        showNextKitImportIfReady()
    }

    /// Adds the previewed kit, opens Settings › Kits, and checks it right
    /// away (the user just chose to add it), so it's ready before an Elf
    /// first reaches for it.
    func installPendingKitImport() {
        guard let pendingKitImport else { return }
        self.pendingKitImport = nil
        do {
            let installedKitSlug = try KitImporter.install(pendingKitImport.preview, library: kitLibrary)
            noteKitLibraryChanged()
            if hasCompletedOnboarding {
                requestedMainAppSection = .settings(.kits)
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.kitAuditor.check(kitSlug: installedKitSlug)
                self.noteKitLibraryChanged()
            }
        } catch {
            kitImportErrorMessage = String(localized: "Couldn't add it: \(error.localizedDescription)",
                comment: "Alert text when a .kit file couldn't be added, with the error.")
        }
        showNextKitImportIfReady()
    }

    /// Downloads and manages models that run on this Mac (Ollama, Apple speech).
    let onDeviceModelAssistant = OnDeviceModelAssistant()

    /// Sparkle updates for the published app; created at launch so the daily
    /// check is scheduled straight away.
    let appUpdateController = AppUpdateController()

    /// The tour, offered at the end of onboarding and in Settings › General:
    /// live demos through the user's own services (GuidedTutorialController).
    lazy var guidedTutorialController: GuidedTutorialController = {
        let guidedTutorialController = GuidedTutorialController(
            companionEventBus: companionEventBus,
            consentedStepPerformed: screenActionCoordinator.consentedStepPerformed.eraseToAnyPublisher(),
            taskSnapshots: elfTaskScheduler.$tasks
                .map { elfTasks in
                    elfTasks.map { elfTask in
                        GuidedTourTaskSnapshot(
                            taskIdentifier: elfTask.id,
                            originConversationIdentifier: elfTask.originConversationIdentifier,
                            status: elfTask.status,
                            failureReason: elfTask.failureReason
                        )
                    }
                }
                .eraseToAnyPublisher(),
            host: GuidedTourHost(
                currentConversationIdentifier: { [weak self] in self?.textChatViewModel.activeConversation.id },
                openTourConversation: { [weak self] _ in
                    // The tour's stream lives in memory only: whatever it was, it opens afresh.
                    self?.textChatViewModel.openTourConversation()
                },
                stopTheToursWork: { [weak self] tourConversationIdentifier, tourTaskIdentifiers in
                    self?.stopTheToursWork(tourConversationIdentifier: tourConversationIdentifier, tourTaskIdentifiers: tourTaskIdentifiers)
                },
                reopenConversation: { [weak self] conversationIdentifier, tourConversationIdentifier in
                    self?.reopenConversationAfterTheTour(conversationIdentifier, tourConversationIdentifier: tourConversationIdentifier)
                },
                cancelReopeningTheEarlierChat: { [weak self] in
                    self?.pendingTourReopenTask?.cancel()
                    self?.pendingTourReopenTask = nil
                },
                conversationOfTheCurrentTurn: { [weak self] in
                    self?.screenActionCoordinator.currentTurnConversationIdentifier
                },
                isDictationTakeActive: { [weak self] in
                    self?.focusedFieldDictationController.isTakeActive ?? false
                },
                showStatusPillHint: { [weak self] hintText in
                    self?.companionEventBus.emit(.hintRequested(hintText))
                }
            ),
            progressStore: GuidedTourProgressStore(userDefaults: .standard)
        )
        guidedTutorialController.setupFacts = { [weak self] in
            self?.guidedTourSetupFacts() ?? GuidedTourSetupFacts()
        }
        guidedTutorialController.pushToTalkShortcutText = { [weak self] in
            self?.pushToTalkShortcutOption.displayText ?? BuddyPushToTalkShortcut.pushToTalkDisplayText
        }
        guidedTutorialController.dictateKeyText = { [weak self] in
            self?.focusedFieldDictationController.dictationShortcutOption?.displayText ?? String(localized: "the Dictate key",
                comment: "Guided tour fallback name for the Dictate key.")
        }
        return guidedTutorialController
    }()

    /// True inside the unit-test host, where the app's real data must not
    /// be acted on. Nonisolated so storage defaults can ask from any thread.
    nonisolated static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    /// The main Elf's memory: folds its stream's ended sessions into its user.md (see
    /// MainElfMemoryKeeper). Waits while the user is talking to an Elf.
    lazy var mainElfMemoryKeeper = makeMemoryKeeper(forElfWithIdentifier: ElfManager.mainElfIdentifier)

    /// Every other Elf's memory, the same way, each into its own user.md (see ElfMemoryKeepers).
    lazy var elfMemoryKeepers = ElfMemoryKeepers(makeKeeper: { [unowned self] elfIdentifier in
        self.makeMemoryKeeper(forElfWithIdentifier: elfIdentifier)
    })
    private var elfMemoryKeepersRosterCancellable: AnyCancellable?

    /// A keeper reading only that Elf's stream, asking that Elf's model (or a fallback from the user's list, through
    /// the spend limits), waiting while the user is talking to an Elf.
    private func makeMemoryKeeper(forElfWithIdentifier elfIdentifier: String) -> MainElfMemoryKeeper {
        MainElfMemoryKeeper(
            elfIdentifier: elfIdentifier,
            elfManager: elfManager,
            elfChatsProvider: { [weak self] in
                guard let self else { return [] }
                return await ElfMemorySessionReader.chats(ofElfWithIdentifier: elfIdentifier, streamLibrary: self.textChatViewModel.streamLibrary)
            },
            languageModelProvider: { [weak self] in
                self?.languageModelProviderForConversationSummary(ofElfWithIdentifier: elfIdentifier)
            },
            isUserBusy: { [weak self] in
                guard let self else { return true }
                return self.voiceState != .idle
                    || self.textChatViewModel.isResponding
                    || self.screenActionCoordinator.isRunningActions
            }
        )
    }

    /// The running summary of what falls out of each Elf's verbatim history (see ElfStreamSummarizer). Asked after
    /// each reply, only outside the unit-test host (`start()`), of the Elf's own model or a fallback from the user's
    /// list, through the spend limits.
    lazy var elfStreamSummarizer = ElfStreamSummarizer(
        streamLibrary: textChatViewModel.streamLibrary,
        languageModelProviderForElf: { [weak self] elfIdentifier in
            self?.languageModelProviderForConversationSummary(ofElfWithIdentifier: elfIdentifier)
        }
    )

    /// The model an Elf's conversation summary and its memory keeper are asked of: through the fallback list from the
    /// Elf's own model (the main one's for the main Elf), built so each request is checked against the spend limits and counted. Nil when
    /// none is set up or the Elf is no longer on the roster.
    private func languageModelProviderForConversationSummary(ofElfWithIdentifier elfIdentifier: String) -> LanguageModelProvider? {
        let preferredConfigurationIdentifier: UUID?
        if elfIdentifier == ElfManager.mainElfIdentifier {
            preferredConfigurationIdentifier = nil
        } else {
            guard let summarizedElf = elfManager.elf(withIdentifier: elfIdentifier) else { return nil }
            preferredConfigurationIdentifier = summarizedElf.home.readLocalSettings().languageModelConfigurationIdentifier
        }
        guard let summaryConfiguration = providerConfigurationStore.configurationForNextTurn(
            preferredConfigurationIdentifier: preferredConfigurationIdentifier
        ) else { return nil }
        return try? providerConfigurationStore.makeProvider(for: summaryConfiguration)
    }

    /// Background tasks the elfs work on (see ElfTaskScheduler).
    lazy var elfTaskScheduler: ElfTaskScheduler = ElfTaskScheduler(
        elfManager: elfManager,
        languageModelProviderForWorker: { [weak self] workingElf in
            self?.languageModelProviderForBackgroundWork(of: workingElf)
        },
        outsideToolsForElf: { [weak self] workingElf, workerRole in self?.outsideTools(for: workingElf, role: workerRole) ?? [] },
        screenAccessForWorker: { [weak self] workingElf, elfTask, _, screenWorkDeadline in
            guard let self else { return .unavailable(reason: "elfhub is closing.") }
            return await self.screenAccessForBackgroundTask(workingElf: workingElf, elfTask: elfTask, screenWorkDeadline: screenWorkDeadline)
        },
        kitsForTurnProvider: { [weak self] in self?.kitsForTurn() },
        // Reached lazily at call time, so the scheduler and the runner (each
        // lazy, each built from the other's work) never wait on each other.
        scheduledTaskMayStart: { [weak self] scheduledTask in self?.elfScheduleRunner.scheduledTaskMayStart(scheduledTask) ?? false },
        effectApprovalGate: effectApprovalGate,
        approvalNotificationPoster: notificationPoster
    )

    /// The schedules the user made (see ElfScheduleRunner). Started in
    /// `start()`, never in the unit-test host.
    lazy var elfScheduleRunner: ElfScheduleRunner = ElfScheduleRunner(
        elfManager: elfManager,
        elfTaskScheduler: elfTaskScheduler,
        firing: LiveElfScheduleFiring(
            elfManager: elfManager,
            elfTaskScheduler: elfTaskScheduler,
            notificationPoster: notificationPoster,
            presentReminder: { [weak self] reminderAnnouncement in self?.presentReminder(reminderAnnouncement) },
            conversationStillExists: { [weak self] conversationIdentifier in
                self?.textChatViewModel.streamIdentifier(forConversationIdentifier: conversationIdentifier) != nil
            },
            // The same fetcher as fetch_page, so a watch gets its redirect and private-address checks.
            watchReader: ElfScheduleWatchReader(
                pageFetcher: webPageFetcher, isNetworkPathSatisfied: { [networkPathStatus] in networkPathStatus.isSatisfied }
            ),
            // The model the run would work with, checked when it would be queued.
            spendLimitStopReason: { [weak self] elfIdentifier in
                guard let self, let scheduleElf = self.elfManager.elf(withIdentifier: elfIdentifier) else { return nil }
                return self.spendLimitStopForBackgroundWork(of: scheduleElf)?.shortReason
            }
        ),
        notificationPoster: notificationPoster,
        waitForNetwork: { await ElfScheduleRunner.waitForSatisfiedNetworkPath() }
    )

    /// Whether the Mac has a network path now, for a watch read that failed.
    private let networkPathStatus = ElfNetworkPathStatus(startsMonitoring: !CompanionManager.isRunningUnitTests)

    /// Fetches web pages for elfs (one shared ephemeral session).
    private let webPageFetcher = URLSessionWebPageFetcher()

    /// The folders the user granted this elf, and the web when it may use
    /// it: only in a background session (`role` is `.backgroundWorker`), so
    /// a foreground turn never has it.
    func outsideTools(for elf: Elf, role: ElfPromptRole) -> [ElfTool] {
        // A save into a protected place through a granted folder asks on the approval card (A2).
        let webAndFolderTools = Self.outsideTools(for: elf, role: role, makeWebTools: { [webPageFetcher] in
            let webSearchSetup = WebSearchSettings.currentSetup()
            return ElfWebTools.tools(
                pageFetcher: webPageFetcher,
                webSearchProvider: webSearchSetup.provider,
                prefersModelsOwnSearch: webSearchSetup.prefersModelsOwnSearch
            )
        }, protectedSaveGate: effectApprovalGate)
        // Calendar, Reminders, Contacts and Messages, for groups the user switched on (each tool
        // also checks the Elf's own switch), in the foreground and background alike — except
        // Messages, which a background run keeps only with the user's tick (ElfTaskScheduler).
        let macDataTools = MacDataTools.tools(
            switches: MacDataToolSwitches.current(),
            calendarDataSource: macDataServices.calendarDataSource,
            remindersDataSource: macDataServices.remindersDataSource,
            gate: effectApprovalGate,
            contactsDataSource: macDataServices.contactsDataSource,
            messagesDataSource: macDataServices.messagesDataSource,
            // Read again at every call: the switch may be off by now, and a task must still carry the user's tick.
            messagesRefusal: { [weak self] context in
                ContactsAndMessagesTools.messagesRefusal(
                    switches: MacDataToolSwitches.current(),
                    origin: context.origin,
                    taskIncludesMessages: { taskIdentifier in self?.elfTaskScheduler.task(withIdentifier: taskIdentifier)?.includesMessages ?? false }
                )
            }
        )
        // Connector tools, for every server the user added (each tool checks the Elf's own switch);
        // every call asks on the approval card, and a background run parks on it.
        let connectorTools = ConnectorTools.tools(services: connectorServices, gate: effectApprovalGate, elf: elf)
        // The command tool, for an Elf whose switch is on (off by default and on import); each run asks on the
        // approval card unless an allowed pattern covers it, and a background run parks on it after outside content.
        let commandTools = ElfCommandTools.tools(gate: effectApprovalGate, runner: elfCommandRunner, elf: elf)
        return webAndFolderTools + macDataTools + connectorTools + commandTools
    }

    /// `outsideTools(for:role:)` with the web tools made by `makeWebTools`
    /// (called only when they're offered), so tests can check the rule.
    static func outsideTools(
        for elf: Elf,
        role: ElfPromptRole,
        makeWebTools: () -> [ElfTool],
        protectedSaveGate: ElfEffectApprovalGate? = nil
    ) -> [ElfTool] {
        var outsideTools = ElfFolderTools.tools(grants: elf.home.readFolderGrants(), protectedSaveGate: protectedSaveGate)
        if offersWebTools(role: role, isWebEnabled: elf.configuration.capabilities.isWebEnabled) {
            outsideTools += makeWebTools()
        }
        return outsideTools
    }

    /// The web goes only to a background session of an elf whose web is on.
    static func offersWebTools(role: ElfPromptRole, isWebEnabled: Bool) -> Bool {
        isWebEnabled && ElfWebTools.isOfferedTheWeb(role: role)
    }

    /// Whether an elf can work in the background: it (or the main elf) has
    /// a model that can use tools, on its own or through the fallback list.
    func canWorkInBackground(_ workingElf: Elf) -> Bool {
        workerConfigurationForBackgroundWork(of: workingElf) != nil
    }

    /// The model an elf works with in the background: its own (when it has
    /// one set up) or the main one — whichever can use tools.
    private func languageModelProviderForBackgroundWork(of workingElf: Elf) -> LanguageModelProvider? {
        guard let workerConfiguration = workerConfigurationForBackgroundWork(of: workingElf) else { return nil }
        return try? providerConfigurationStore.makeProvider(for: workerConfiguration)
    }

    /// How an elf's background work picks its model when it starts: through the fallback list from the elf's own
    /// model (the main one's for the main elf), taking only fallbacks that use tools, when the model that answers
    /// uses tools; else the same from the main model; else none (`ElfTaskScheduler.workerConfiguration`'s rule).
    /// Background work never moves to another model mid-run: the next run picks again.
    private func workerSelectionForBackgroundWork(of workingElf: Elf) -> LanguageModelSelection? {
        let elfPreferredConfigurationIdentifier = workingElf.id == ElfManager.mainElfIdentifier
            ? nil
            : workingElf.home.readLocalSettings().languageModelConfigurationIdentifier
        if let elfSelection = providerConfigurationStore.selection(
            preferredConfigurationIdentifier: elfPreferredConfigurationIdentifier,
            requirement: .callsTools
        ), elfSelection.answering?.supportsToolCalling == true {
            return elfSelection
        }
        if let mainSelection = providerConfigurationStore.selection(preferredConfigurationIdentifier: nil, requirement: .callsTools),
           mainSelection.answering?.supportsToolCalling == true {
            return mainSelection
        }
        return nil
    }

    /// Why a hand-off to this elf can't start now, as the long-request route
    /// decides it: no model that can work in the background, or that model
    /// is at a spend limit (in the same words the turn's own stop uses).
    /// Nil when it can start.
    private func refusalForBackgroundWork(of workingElf: Elf) -> String? {
        guard let workerSelection = workerSelectionForBackgroundWork(of: workingElf) else {
            return ElfTaskScheduler.noModelForBackgroundWorkReason
        }
        // The same check and words as the long-request route (`longRequestHandOffAtSpendLimit`).
        guard case .stopped(let spendLimitReachedError) = workerSelection.answeringSpendLimitCheck else { return nil }
        return spendLimitReachedError.localizedDescription
    }

    private func workerConfigurationForBackgroundWork(of workingElf: Elf) -> ProviderConfiguration? {
        workerSelectionForBackgroundWork(of: workingElf)?.answering
    }

    /// The spend-limit check of this elf's background work now (its worker
    /// setup's), or nil when it has no model. Choosing is quiet; only a stop
    /// tells the user.
    private func spendLimitCheckForBackgroundWork(of workingElf: Elf) -> SpendLimitCheck? {
        workerSelectionForBackgroundWork(of: workingElf).map(providerConfigurationStore.spendLimitCheckTellingTheUserAtAStop(for:))
    }

    /// The spend limit that would stop this elf's background work now (its
    /// worker setup's check), or nil when it may run or has no model.
    private func spendLimitStopForBackgroundWork(of workingElf: Elf) -> SpendLimitReachedError? {
        guard case .stopped(let spendLimitReachedError) = spendLimitCheckForBackgroundWork(of: workingElf) else { return nil }
        return spendLimitReachedError
    }

    /// One turn of capture → model → guidance → consent → placement.
    lazy var companionTurnPipeline = CompanionTurnPipeline(
        providerConfigurationStore: providerConfigurationStore,
        screenActionCoordinator: screenActionCoordinator,
        companionEventBus: companionEventBus,
        elfPromptContextProvider: { [elfManager] answeringElf in await elfManager.promptContext(for: answeringElf) },
        elfForToolsProvider: { [elfManager] in elfManager.mainElf },
        backgroundTaskToolsProvider: { [weak self] in
            guard let self else { return [] }
            return ElfTaskTools.tools(
                elfManager: self.elfManager,
                scheduler: self.elfTaskScheduler,
                conversationHandOffProvider: { [weak self] originConversationIdentifier in
                    self?.conversationHandOffForBackgroundTask(originConversationIdentifier: originConversationIdentifier) ?? .none
                },
                backgroundWorkRefusal: { [weak self] assignedElf in self?.refusalForBackgroundWork(of: assignedElf) }
            ) + MainElfMemoryTools.tools()
        },
        outsideToolsProvider: { [weak self] elf, turnRole in self?.outsideTools(for: elf, role: turnRole) ?? [] },
        foregroundOnlyToolsProvider: { [weak self] elf in
            guard let self else { return [] }
            return [
                ScheduleTool(
                    scheduleRunner: self.elfScheduleRunner,
                    elfManager: self.elfManager,
                    elfWasImportedFromElfFile: elf.wasImportedFromElfFile,
                    companionEventBus: self.companionEventBus
                ),
                // Exact old turns of this Elf's own stream, never another's.
                RecallConversationTool(elfIdentifier: elf.id, streamLibrary: self.textChatViewModel.streamLibrary),
            ]
        },
        streamHistoryProvider: { [weak self] conversationIdentifier in
            guard let self else { return [] }
            return await self.textChatViewModel.historyTurns(
                forConversationWithIdentifier: conversationIdentifier,
                taskTitles: self.taskTitlesForStreamHistory()
            )
        },
        elfStatusProvider: { [weak self] elfIdentifier, conversationIdentifier in
            self?.elfStatusUpdate(forElfWithIdentifier: elfIdentifier, conversationIdentifier: conversationIdentifier)
        },
        onElfStatusDelivered: { [weak self] reportedTaskIdentifiers in
            self?.elfTaskScheduler.markReported(taskIdentifiers: reportedTaskIdentifiers)
        },
        kitsForTurnProvider: { [weak self] in self?.kitsForTurn() },
        onTurnEnded: { [weak self] in self?.kitRepairQueue.startWaitingRepairs() },
        conversationHasReadOutsideContent: { [weak self] conversationIdentifier in
            // Gone: counted as marked, never as clean.
            await self?.textChatViewModel.currentSessionHasReadOutsideContent(inConversationWithIdentifier: conversationIdentifier) ?? true
        },
        onConversationReadOutsideContent: { [weak self] conversationIdentifier, outsideContentKinds in
            self?.textChatViewModel.markTurnReadOutsideContent(inConversationWithIdentifier: conversationIdentifier, kinds: outsideContentKinds)
        },
        onTurnAdmittedUnderSpendLimits: { [weak self] admittedConfiguration in
            self?.takeDownSpendLimitStopOutdatedByTurn(admittedOn: admittedConfiguration)
        },
        marksOnScreenProvider: { [weak self] in self?.screenGuidanceOverlayModel.marksOnBoard ?? [] },
        lessonCatalogProvider: { [weak self] speakingElfIdentifier in
            await self?.textChatViewModel.lessonCatalog(forSpeakingElfIdentifier: speakingElfIdentifier) ?? []
        },
        currentAppNameProvider: {
            // Only an app the user is in: never elfhub itself or a privacy-blocked app.
            guard let frontmostApplication = NSWorkspace.shared.frontmostApplication,
                  frontmostApplication.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  !ScreenCapturePrivacyBlocklist.shared.isBlocked(bundleIdentifier: frontmostApplication.bundleIdentifier) else { return nil }
            return frontmostApplication.localizedName
        },
        appNameUnderGuidance: { placedPointer, placedAnnotations in
            CompanionTurnPipeline.appNameUnderGuidanceOnScreen(placedPointer: placedPointer, placedAnnotations: placedAnnotations)
        }
    )

    // MARK: Deleting an Elf

    /// Deletes an Elf the user chose to delete: its background work stops and is forgotten first (so no report or
    /// parked card of it lands later), its folder goes (to the Trash in the app), the main Elf is selected if it was
    /// the selected one, and its stream — the database, the files beside its messages and its lessons — is removed, so
    /// search finds none of it. The main Elf can't be deleted.
    func deleteElf(withIdentifier deletedElfIdentifier: String) async throws {
        guard deletedElfIdentifier != ElfManager.mainElfIdentifier else { throw ElfManagerError.cannotDeleteMainElf }
        await elfTaskScheduler.cancelAndForgetTasks(forElfIdentifier: deletedElfIdentifier)
        try elfManager.deleteElf(withIdentifier: deletedElfIdentifier)
        selectedElfStore.elfWasDeleted(withIdentifier: deletedElfIdentifier)
        elfAttention.elfWasDeleted(withIdentifier: deletedElfIdentifier)
        await textChatViewModel.removeStream(ofDeletedElfWithIdentifier: deletedElfIdentifier)
    }

    // MARK: Importing .elf files

    /// An import waiting for the user to look at its preview.
    struct PendingElfImport: Identifiable {
        let id = UUID()
        let preview: ElfImportPreview
    }

    @Published var pendingElfImport: PendingElfImport?
    /// Why the last import couldn't be read, for an alert.
    @Published var elfImportErrorMessage: String?

    /// .elf files waiting their turn (opened together, or before elfhub
    /// finished starting).
    private var queuedElfImportURLs: [URL] = []
    private var isReadyForElfImports = false
    private var isPreparingElfImport = false

    /// Queues a .elf; each is read and checked off the main thread (writing
    /// nothing) and its preview shown in the main window, one at a time.
    func requestElfImport(from packageURL: URL) {
        queuedElfImportURLs.append(packageURL)
        showNextElfImportIfReady()
    }

    private func showNextElfImportIfReady() {
        guard isReadyForElfImports, pendingElfImport == nil, elfImportErrorMessage == nil, !isPreparingElfImport,
              !queuedElfImportURLs.isEmpty else { return }
        let packageURL = queuedElfImportURLs.removeFirst()
        isPreparingElfImport = true
        MainWindowPresenter.showMainWindow()
        Task { @MainActor [weak self] in
            let validationResult = await Task.detached(priority: .userInitiated) { () -> Result<ElfValidatedPackage, Error> in
                Result { try ElfImporter.readAndValidate(packageURL: packageURL) }
            }.value
            guard let self else { return }
            self.isPreparingElfImport = false
            do {
                self.pendingElfImport = PendingElfImport(preview: try ElfImporter.preview(
                    validatedPackage: try validationResult.get(),
                    elfManager: self.elfManager,
                    configurations: self.providerConfigurationStore.configurations
                ))
            } catch {
                self.elfImportErrorMessage = Self.unreadableImportFileAlertText(fileName: packageURL.lastPathComponent, error: error)
            }
        }
    }

    func cancelPendingElfImport() {
        pendingElfImport = nil
        showNextElfImportIfReady()
    }

    func dismissElfImportError() {
        elfImportErrorMessage = nil
        showNextElfImportIfReady()
    }

    /// Adds the previewed elf and opens its page.
    func installPendingElfImport() {
        guard let pendingElfImport else { return }
        self.pendingElfImport = nil
        do {
            let importedElf = try ElfImporter.install(
                pendingElfImport.preview,
                elfManager: elfManager
            )
            if hasCompletedOnboarding {
                requestedMainAppSection = .elf(importedElf.id)
            }
        } catch {
            elfImportErrorMessage = String(localized: "Couldn't import it: \(error.localizedDescription)",
                comment: "Alert text when a .elf file couldn't be imported, with the error.")
        }
        showNextElfImportIfReady()
    }

    /// Whether finished background work is spoken when the user is idle
    /// (Settings › Controls); on by default.
    static let speaksTaskReportsDefaultsKey = "speaksFinishedTaskReports"
    var speaksTaskReports: Bool {
        get { UserDefaults.standard.object(forKey: Self.speaksTaskReportsDefaultsKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.speaksTaskReportsDefaultsKey)
            objectWillChange.send()
        }
    }

    /// Tells the user about a background task that finished or asks
    /// something: a soft sound and a pill line always, a bubble in the chat
    /// it came from, and — when the user is idle and spoken reports are on —
    /// the main elf says it. Otherwise the main elf mentions it at the start
    /// of its next reply (its status block).
    private func reportBackgroundTask(_ reportedTask: ElfTask) {
        guard reportedTask.status != .cancelled else { return }
        let elfName = reportedTask.elfIdentifier == ElfManager.mainElfIdentifier
            ? elfManager.mainElf.configuration.identity.name
            : ElfTaskTools.elfName(forIdentifier: reportedTask.elfIdentifier, in: elfManager)
        let reportText = ElfTaskReportText.report(for: reportedTask, elfName: elfName)
        switch reportedTask.status {
        case .done: CompanionEarcon.requestAccepted.play()
        case .failed: CompanionEarcon.failed.play()
        default: CompanionEarcon.needsConfirmation.play()
        }
        let appendedReport = textChatViewModel.appendTaskReport(reportText, for: reportedTask)
        // Only the selected Elf speaks: another Elf's report waits, unread, in its own stream, and is notified.
        if elfAttention.recordReport(of: reportedTask) == .unreadForAnElfNotSelected {
            if let notification = ElfNotificationPolicy.notification(
                forReportOfAnElfNotSelected: reportedTask, elfName: elfName, reportMessageIdentifier: appendedReport?.messageIdentifier
            ) {
                Task { _ = await notificationPoster.post(notification) }
            }
            return
        }
        if let notification = ElfNotificationPolicy.notification(forTaskReport: reportedTask, elfName: elfName, isAppActive: NSApp.isActive) {
            Task { _ = await notificationPoster.post(notification) }
        }
        let reportDelivery = ElfTaskReportPlanner.plan(
            isVoiceIdle: isUserIdleForTaskReports,
            isRecording: buddyDictationManager.isDictationInProgress,
            isReplyStreaming: textChatViewModel.isResponding,
            areActionsRunning: screenActionCoordinator.isRunningActions,
            speaksReports: speaksTaskReports
        )
        // The pill line waits while the user is talking, waiting on a reply
        // or watching actions, so it never covers that pill.
        showTaskReportHintWhenIdle(reportText)
        guard reportDelivery == .speakNow,
              let mainElfSpeechProvider = speechProviderForCurrentSettings() else { return }
        // After anything already being said, never cutting it off.
        streamingSpeechPlayer.speakAfterCurrentUtterance(reportText, using: mainElfSpeechProvider)
        // Told — so the main elf doesn't repeat it. With the voice off it
        // isn't, and the main elf mentions it in its next reply instead.
        if reportedTask.status == .done || reportedTask.status == .failed {
            elfTaskScheduler.markReported(taskIdentifiers: [reportedTask.id])
        }
    }

    /// A reminder came due: a soft sound and a pill line, and spoken when the
    /// user is idle. No chat bubble: a bubble would bump the chat's
    /// `updatedAt` and the memory keeper would fold that chat again (a model
    /// call per reminder). The user asked for the reminder, so it is spoken
    /// even with "Say when background work is done" off.
    private func presentReminder(_ reminderAnnouncement: ElfReminderAnnouncement) {
        CompanionEarcon.needsConfirmation.play()
        let reminderDelivery = ElfTaskReportPlanner.plan(
            isVoiceIdle: isUserIdleForTaskReports,
            isRecording: buddyDictationManager.isDictationInProgress,
            isReplyStreaming: textChatViewModel.isResponding,
            areActionsRunning: screenActionCoordinator.isRunningActions,
            speaksReports: true
        )
        showTaskReportHintWhenIdle(reminderAnnouncement.spokenLine)
        guard reminderDelivery == .speakNow else { return }
        let reminderSpeechProvider: SpeechSynthesisProvider?
        switch Self.reminderVoice(whenVoiceCheck: voiceSpendLimitCheck(answeredBy: nil)) {
        case .chosenVoice: reminderSpeechProvider = speechProviderForCurrentSettings()
        case .systemVoice: reminderSpeechProvider = systemSpeechProvider
        }
        guard let reminderSpeechProvider else { return }
        streamingSpeechPlayer.speakAfterCurrentUtterance(reminderAnnouncement.spokenLine, using: reminderSpeechProvider)
    }

    /// Idle for reports: no turn under way and nothing being said.
    private var isUserIdleForTaskReports: Bool {
        voiceState == .idle && !streamingSpeechPlayer.isSpeaking
    }

    private func showTaskReportHintWhenIdle(_ reportText: String) {
        Task { @MainActor [weak self] in
            // Waits up to a minute for a quiet moment.
            for _ in 0..<60 {
                guard let self else { return }
                if self.isUserIdleForTaskReports, !self.buddyDictationManager.isDictationInProgress,
                   !self.textChatViewModel.isResponding, !self.screenActionCoordinator.isRunningActions {
                    self.companionEventBus.emit(.hintRequested(reportText))
                    return
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// What a side Elf does with a request at a spend limit, decided before
    /// the request is classified. `turnSpendLimitCheck` is the check of the
    /// model its turn would answer on (nil: no model), asked only when the
    /// background model is stopped.
    enum LongRequestHandOffAtSpendLimit: Equatable {
        /// Its background model may be used: a long request becomes a background task.
        case handOver
        /// The turn's own check says why (the same model, another one at a limit too, or none): answer as usual.
        case leaveToTheTurn
        /// The background model is at a limit while the turn's own model isn't: a long request ends the turn with
        /// this error, so the user reads and hears which limit held it back; a quick one is answered as usual.
        case refuseALongRequest(SpendLimitReachedError)
    }

    /// A side Elf whose own model can't use tools works in the background on
    /// the main model, while its turn answers on its own: when only the main
    /// model is at a limit, a long request would otherwise be answered in the
    /// foreground with no word about the limit.
    static func longRequestHandOffAtSpendLimit(
        backgroundWorkSpendLimitCheck: SpendLimitCheck,
        turnSpendLimitCheck: () -> SpendLimitCheck?
    ) -> LongRequestHandOffAtSpendLimit {
        guard case .stopped(let backgroundWorkSpendLimitReachedError) = backgroundWorkSpendLimitCheck else { return .handOver }
        guard case .allowed = turnSpendLimitCheck() else { return .leaveToTheTurn }
        return .refuseALongRequest(backgroundWorkSpendLimitReachedError)
    }

    /// What a task handed off from a chat takes from it: what was said just
    /// before in the chat the request came from (the elf's own chat when
    /// the user talked to it, else the one open), and that chat's
    /// outside-content mark. One place for every hand-off: a side elf's long
    /// request and start_background_task.
    func conversationHandOffForBackgroundTask(originConversationIdentifier: UUID?) -> ElfTaskConversationHandOff {
        let originConversation = originConversationIdentifier
            .flatMap(textChatViewModel.streamIdentifier(forConversationIdentifier:))
            .flatMap(textChatViewModel.loadedStreamWindow(forStreamIdentifier:))
            ?? textChatViewModel.activeConversation
        return Self.conversationHandOff(from: originConversation, taskTitles: taskTitlesForStreamHistory())
    }

    /// Each task's title, for the one line an earlier session's report becomes in a stream's history.
    func taskTitlesForStreamHistory() -> [UUID: String] {
        Dictionary(elfTaskScheduler.tasks.map { ($0.id, $0.displayTitle) }, uniquingKeysWith: { firstTitle, _ in firstTitle })
    }

    /// What a task handed off from a stream is told of it: its last exchanges as the model would see them (only clean
    /// turns from earlier sessions), and the current session's safety mark.
    static func conversationHandOff(from originConversation: ChatConversation, taskTitles: [UUID: String] = [:]) -> ElfTaskConversationHandOff {
        let recentExchanges = ElfStreamHistoryBuilder.carriedTurns(
            records: originConversation.recordsForHistory,
            currentSessionIdentifier: originConversation.currentSessionIdentifierForHistory,
            taskTitles: taskTitles
        )
            .suffix(ElfTaskConversationHandOff.maximumExchangeCount)
            .map { ElfTaskConversationTurn(userText: $0.userText, assistantText: $0.assistantText) }
        return ElfTaskConversationHandOff(
            excerpt: recentExchanges,
            chatHasReadOutsideContent: originConversation.hasReadOutsideContent,
            chatOutsideContentKinds: originConversation.outsideContentKindsRead
        )
    }

    /// When the user calls a side elf by name with something long ("Juniper,
    /// research flights to Lisbon"), the elf takes it on as a background
    /// task and says so; returns that short reply, or nil to answer the turn
    /// as usual (quick questions, and screen work — done in the foreground,
    /// step by step when action mode is on). Throws the spend limit that
    /// holds back a long request's background work when the turn's own model
    /// could still answer, so the turn ends with the foreground stop (its
    /// reply text, voice, banner and pill).
    /// A message carrying files is answered in the foreground, where the
    /// files are: a background task gets only the instruction's words, never
    /// the files (nor would it be told what they held).
    static func mayHandLongRequestToBackgroundTask(messageCarriesAttachments: Bool) -> Bool {
        !messageCarriesAttachments
    }

    private func turnResultIfHandedToBackgroundTask(
        speakingElf: Elf?,
        userText: String,
        originConversationIdentifier: UUID?
    ) async throws -> CompanionTurnPipeline.TurnResult? {
        guard let speakingElf, speakingElf.id != ElfManager.mainElfIdentifier else { return nil }
        // Without a model that can use tools, the elf answers now instead
        // of promising work it can't do.
        guard let workerSelection = workerSelectionForBackgroundWork(of: speakingElf) else { return nil }
        // The model the turn answers on, as the pipeline picks it.
        let turnSelection = providerConfigurationStore.selection(
            preferredConfigurationIdentifier: speakingElf.home.readLocalSettings().languageModelConfigurationIdentifier,
            requirement: .answersTurn
        )
        // Not at a spend limit, where the task would only pause at once. Both picks checked quietly, past any model at
        // its limit to a fallback that isn't: only a stop the user then meets tells them.
        let handOffAtSpendLimit = Self.longRequestHandOffAtSpendLimit(
            backgroundWorkSpendLimitCheck: workerSelection.answeringSpendLimitCheck,
            turnSpendLimitCheck: { turnSelection?.answeringSpendLimitCheck }
        )
        guard handOffAtSpendLimit != .leaveToTheTurn else { return nil }
        let requestText = userText
        // Its own session from this chat that ended in the last day, which long work may continue.
        let recentSession = ElfTaskClassifier.recentSessionToContinue(
            forElfIdentifier: speakingElf.id,
            originConversationIdentifier: originConversationIdentifier,
            among: elfTaskScheduler.tasks,
            now: Date()
        )
        let requestClassification: ElfTaskClassification
        if let decidedClassification = ElfTaskClassifier.classificationDecidedByAShortcutAlone(
            requestText: requestText, recentSessionTitle: recentSession?.displayTitle
        ) {
            // Long work with no session to follow (or quick work): no classifier model is made.
            requestClassification = decidedClassification
        } else if let classifierConfiguration = turnSelection?.answering,
           let classifierProvider = try? providerConfigurationStore.makeProvider(for: classifierConfiguration) {
            requestClassification = await ElfTaskClassifier.classifyConsideringARecentSession(
                requestText: requestText,
                languageModelProvider: classifierProvider,
                recentSessionTitle: recentSession?.displayTitle
            )
        } else {
            requestClassification = ElfTaskClassification(
                kind: ElfTaskClassifier.shortcutKind(for: requestText) ?? .quick, continuesRecentSession: false
            )
        }
        guard requestClassification.kind == .long else { return nil }
        // Long, and only the background model is at its limit: say so plainly rather than answer as if taken on.
        if case .refuseALongRequest = handOffAtSpendLimit,
           case .stopped(let spendLimitReachedError) = providerConfigurationStore.spendLimitCheckTellingTheUserAtAStop(for: workerSelection) {
            throw spendLimitReachedError
        }
        let conversationHandOff = conversationHandOffForBackgroundTask(originConversationIdentifier: originConversationIdentifier)
        // A follow-up to its recent session continues it; anything else, or a session that can't be continued, is new work.
        if requestClassification.continuesRecentSession, let recentSession,
           let continuedTask = try? elfTaskScheduler.continueTask(
               taskIdentifier: recentSession.id,
               followUp: userText,
               usersOwnWords: userText,
               originConversationIdentifier: originConversationIdentifier,
               influencedBy: conversationHandOff.taskInfluence(addingTurnInfluence: [])
           ) {
            return Self.backgroundTaskTurnResult(elfIdentifier: speakingElf.id, startedTaskIdentifier: continuedTask.id)
        }
        let startedTask: ElfTask
        do {
            startedTask = try elfTaskScheduler.enqueue(
                elfIdentifier: speakingElf.id,
                instruction: userText,
                conversationExcerpt: conversationHandOff.excerpt,
                originConversationIdentifier: originConversationIdentifier,
                influencedBy: conversationHandOff.taskInfluence(addingTurnInfluence: [])
            )
        } catch {
            return nil
        }
        return Self.backgroundTaskTurnResult(elfIdentifier: speakingElf.id, startedTaskIdentifier: startedTask.id)
    }

    /// The side elf's short reply when it took the request on in the
    /// background; the task's result page shows under it.
    private static func backgroundTaskTurnResult(elfIdentifier: String, startedTaskIdentifier: UUID) -> CompanionTurnPipeline.TurnResult {
        CompanionTurnPipeline.TurnResult(
            spokenText: String(localized: "on it. i'll let you know when it's done.",
                comment: "Spoken reply when a side Elf starts a background task."),
            consentCardIsPending: false,
            originalScreenshotJPEGData: nil,
            shownUserInk: nil,
            shownScreenGuidance: nil,
            shownNotepad: nil,
            elfIdentifier: elfIdentifier,
            startedTaskIdentifiers: [startedTaskIdentifier]
        )
    }

    /// What an Elf should hear about its own background work before the
    /// user's next message: results not yet told, work under way, questions.
    /// Never another Elf's sessions. `conversationIdentifier` is the chat the
    /// turn is in: a recent session's title from outside content is shown
    /// only there (ElfStatusBlock).
    private func elfStatusUpdate(forElfWithIdentifier elfIdentifier: String, conversationIdentifier: UUID?) -> ElfMainStatusUpdate? {
        Self.elfStatusUpdate(
            forElfWithIdentifier: elfIdentifier, among: elfTaskScheduler.tasks, conversationIdentifier: conversationIdentifier, now: Date()
        )
    }

    /// The status block an Elf's turn reads: only its own sessions, never another Elf's.
    static func elfStatusUpdate(
        forElfWithIdentifier elfIdentifier: String, among everyElfsTasks: [ElfTask], conversationIdentifier: UUID?, now: Date
    ) -> ElfMainStatusUpdate? {
        let allTasks = everyElfsTasks.filter { $0.elfIdentifier == elfIdentifier }
        let unreportedFinishedTasks = allTasks.filter { ($0.status == .done || $0.status == .failed) && !$0.reportedToUser }
        return ElfStatusBlock.update(
            unreportedFinishedTasks: unreportedFinishedTasks,
            runningTasks: allTasks.filter { $0.status == .running || $0.status == .queued },
            tasksWaitingForAnswers: allTasks.filter { $0.status == .needsInput },
            // So a follow-up can continue the session it follows (continue_task).
            recentlyEndedTasks: ElfStatusBlock.recentlyEndedSessions(among: allTasks, now: now),
            currentConversationIdentifier: conversationIdentifier,
            // Only its own sessions are listed: each is a background copy of it.
            elfNameForIdentifier: { _ in "a background copy of you" }
        )
    }

    /// The main-window section another surface (e.g. the menu bar panel)
    /// asked to show; MainAppView switches to it and clears the request.
    @Published var requestedMainAppSection: MainAppSection?

    /// The spend limit a "Raise limit" button asked to change; the Usage and
    /// limits page opens that limit's editor and clears the request.
    @Published var requestedSpendLimitScopeToEdit: SpendLimitScope?

    /// A side Elf whose settings (where its own model is chosen) a "Switch
    /// model" button asked for; MainAppView opens its page and settings and
    /// clears the request.
    @Published var requestedElfSettings: String?

    /// A language-model panel (ChatGPT plan, Ollama downloads) another page asked the Models page
    /// to open; ProviderSettingsView opens it once and clears the request.
    @Published var requestedLanguageModelPanel: LanguageModelPanelRequest?

    /// An Elf whose page, on its Work tab, a notification click asked for;
    /// MainAppView opens it and clears the request.
    @Published var requestedElfWorkPage: String?
    /// A side Elf's page to open on its Chat tab (a lesson replay there).
    @Published var requestedElfChatPage: String?
    /// Whether the main window's page is a chat now (the chat section, or a
    /// side Elf's page on Chat), set by MainAppView
    /// (`MainWindowChatVisibility`); read with the window's own visibility.
    var isMainWindowShowingTheOpenChat = false

    /// Never the real notification center in the unit-test host.
    lazy var notificationPoster: ElfNotificationPosting = Self.makeNotificationPoster(isRunningUnitTests: Self.isRunningUnitTests)

    static func makeNotificationPoster(isRunningUnitTests: Bool) -> ElfNotificationPosting {
        isRunningUnitTests ? SilentNotificationPoster() : UserNotificationCenterPoster()
    }

    /// A click on a notification: a chat route opens that Elf's stream (a side Elf's on its page's Chat tab; when the
    /// stream is unknown the chat section opens as it was); an Elf's result or question opens its Work tab (or, when
    /// the Elf is gone, the chat section); a message in a stream (another Elf's report) selects that Elf when
    /// switching is allowed and shows the message.
    func openNotificationRoute(_ route: ElfNotificationRoute) {
        switch route {
        case .chat(let conversationIdentifier):
            let streamIdentifier = textChatViewModel.streamIdentifier(forConversationIdentifier: conversationIdentifier)
            if let streamIdentifier, streamIdentifier != ElfManager.mainElfIdentifier,
               streamIdentifier != ElfStreamLibrary.guidedTourStreamIdentifier,
               elfManager.elf(withIdentifier: streamIdentifier) != nil {
                requestedElfChatPage = streamIdentifier
                MainWindowPresenter.showMainWindow()
                return
            }
            if streamIdentifier == ElfManager.mainElfIdentifier {
                textChatViewModel.showMainChat()
            }
            showMainWindow(section: .chat)
        case .elfWork(let elfIdentifier):
            if elfManager.elf(withIdentifier: elfIdentifier) != nil {
                requestedElfWorkPage = elfIdentifier
                MainWindowPresenter.showMainWindow()
            } else {
                showMainWindow(section: .chat)
            }
        case .streamMessage(let elfIdentifier, let messageIdentifier):
            guard selectedElfStore.isOnTheRoster(elfIdentifier) else {
                showMainWindow(section: .chat)
                return
            }
            if elfIdentifier == ElfManager.mainElfIdentifier {
                showMainWindow(section: .chat)
            } else {
                requestedElfChatPage = elfIdentifier
                MainWindowPresenter.showMainWindow()
            }
            // Selects that Elf (unless a turn or screen work runs, which keeps the selection) and shows the message.
            Task { await textChatViewModel.reveal(messageIdentifier: messageIdentifier, inElf: elfIdentifier) }
        }
    }

    // MARK: - Links and Services

    /// An `elfhub://` link that arrived before elfhub finished starting.
    private var queuedElfhubLinkURL: URL?

    /// An `elfhub://` link from any page or app: shows a chat, an Elf's page
    /// or a Settings page, and does nothing else (ElfhubLinkRouter.swift).
    /// Anything it can't read only brings the main window forward.
    func openElfhubLink(_ linkURL: URL) {
        guard isReadyForElfImports else {
            queuedElfhubLinkURL = linkURL
            return
        }
        open(elfhubLinkDestination: ElfhubLinkRouter.destination(for: linkURL))
    }

    /// Shows the page a link names, as `openElfhubLink` does; What's new's
    /// pages use it without a link's text.
    func open(elfhubLinkDestination: ElfhubLinkDestination?) {
        let linkOpening = ElfhubLinkRouter.opening(
            for: elfhubLinkDestination,
            hasCompletedOnboarding: hasCompletedOnboarding,
            // There are no saved chats to link to any more: a chat link only brings the window forward.
            linkedChat: { _ in .missing },
            elfExists: { [elfManager] elfIdentifier in elfManager.elf(withIdentifier: elfIdentifier) != nil }
        )
        switch linkOpening {
        case .bringMainWindowForward:
            showMainWindow()
        case .showSection(let mainAppSection):
            showMainWindow(section: mainAppSection)
        case .startNewChat:
            // Every Elf has one stream: a link for a new chat shows the chat that's there.
            showMainWindow(section: .chat)
        case .openChat:
            // Never reached (no chat link resolves); a chat can't be chosen from a page.
            showMainWindow()
        }
    }

    /// Services › Ask elfhub: the selection goes into the main window's
    /// composer as a quote, unsent (AskElfhubService.swift). Before setup is
    /// complete there is no chat to put it in, so only the window comes forward.
    func askElfhubAboutSelectedText(_ selectedText: String) {
        guard hasCompletedOnboarding else {
            showMainWindow()
            return
        }
        let sectionShowingTheComposer = textChatViewModel.placeServicesQuoteInComposer(selectedText: selectedText)
        if case .elf(let elfIdentifier) = sectionShowingTheComposer {
            // The quote stayed in the side Elf's chat that's open (the user
            // had typed there, or its reply is running): its page, on Chat.
            // The chat section would switch to the main Elf's chat instead.
            textChatViewModel.elfThreadToShowForTypedMessage = elfIdentifier
            showMainWindow()
        } else {
            showMainWindow(section: sectionShowingTheComposer)
        }
    }

    // MARK: - What's new

    /// The releases this launch found unseen (worked out once, the first
    /// time the main window asks) and the What's new sheet that's open.
    /// Never any in the unit-test host, whose defaults aren't a user's.
    lazy var whatsNewPresenter: WhatsNewPresenter = {
        let seenStore = WhatsNewSeenStore(
            userDefaults: WhatsNewRecordKeeping.userDefaultsForThisApp(isRunningUnitTests: Self.isRunningUnitTests),
            recordsAreWritable: WhatsNewRecordKeeping.thisAppsRecordsAreWritable
        )
        let pendingReleases = Self.isRunningUnitTests ? [] : WhatsNewPresentationPolicy.releasesToShow(
            currentVersion: Self.whatsNewCurrentVersion,
            lastSeenVersion: seenStore.lastSeenVersion,
            hasCompletedOnboarding: hasCompletedOnboarding,
            catalog: WhatsNewCatalog.releases
        )
        return WhatsNewPresenter(pendingReleases: pendingReleases, seenStore: seenStore)
    }()

    /// The release Settings › General and the Support sheet open again.
    var whatsNewReleaseToReopen: WhatsNewRelease? {
        WhatsNewPresentationPolicy.releaseToReopen(currentVersion: Self.whatsNewCurrentVersion, catalog: WhatsNewCatalog.releases)
    }

    /// The main window showed or came forward: opens What's new for an
    /// update if it's waiting and nothing would be interrupted — not during
    /// setup, the tour, a reply, push-to-talk, hands-free or screen work, nor
    /// over another sheet (`isAnotherSheetOpen`, which only MainAppView knows).
    func offerPendingWhatsNewAtQuietMoment(isSetupComplete: Bool, isAnotherSheetOpen: Bool) {
        whatsNewPresenter.showPendingReleasesIfQuiet(
            whatsNewQuietMomentFacts(isSetupComplete: isSetupComplete, isAnotherSheetOpen: isAnotherSheetOpen)
        )
    }

    /// What's going on now, as What's new's quiet moment reads it: the same
    /// facts as "Relaunch now" (`appRelaunchAvailability`).
    func whatsNewQuietMomentFacts(isSetupComplete: Bool, isAnotherSheetOpen: Bool) -> WhatsNewQuietMomentFacts {
        WhatsNewQuietMomentFacts(
            isSetupComplete: isSetupComplete,
            isAnotherSheetOpen: isAnotherSheetOpen,
            appActivity: appRelaunchAvailability
        )
    }

    /// A typed or spoken reply is on its way, or push-to-talk is listening
    /// (What's new waits for it; a relaunch would cut it off).
    var isReplyOrPushToTalkRunning: Bool {
        textChatViewModel.isResponding
            || voiceState == .listening || voiceState == .processing || voiceState == .responding
    }

    /// The screen agent or an approved screen step is working.
    var isScreenWorkRunning: Bool {
        screenActionCoordinator.isComputerUseRunActive || screenActionCoordinator.isRunningActions
    }

    // MARK: - Relaunch (a new app language)

    /// Whether "Relaunch now" (Settings › General › Language, and What's
    /// new's language page) may quit and reopen elfhub now: the facts What's
    /// new's quiet moment reads, plus hands-free and background tasks, which
    /// a quit would end.
    var appRelaunchAvailability: AppRelaunchAvailability {
        AppRelaunchAvailability(
            isReplyRunning: isReplyOrPushToTalkRunning,
            isScreenWorkRunning: isScreenWorkRunning,
            isHandsFreeOn: handsFreeSession.isOn,
            isDictationRunning: focusedFieldDictationController.isTakeActive,
            isModelDownloading: !onDeviceModelAssistant.activeDownloadProgressByModelName.isEmpty
                || !OnDeviceVoiceModelLayers.shared.store.downloadProgressByRepositoryIdentifier.isEmpty,
            isBackgroundTaskRunning: elfTaskScheduler.tasks.contains { $0.status == .running },
            isTourActive: guidedTutorialController.isActive
        )
    }

    /// Why the last "Relaunch now" left elfhub open (shown under the
    /// Language row); nil when it didn't fail.
    @Published private(set) var appRelaunchFailureMessage: String?

    /// "Relaunch now": quits and opens elfhub again, only when nothing would
    /// be cut off (checked again here, since the button's state can be up to
    /// a second old). Never called by itself.
    func relaunchForNewAppLanguage() {
        guard appRelaunchAvailability.allowsRelaunch, !Self.isRunningUnitTests else { return }
        // From What's new's language page: the walk opens again by itself
        // after the relaunch, on the page after this one.
        let didStartRelaunch = AppRelauncher.relaunchForNewAppLanguage(
            isUpdateWaitingForQuit: appUpdateController.isUpdateWaitingToInstallOnQuit,
            steps: AppRelauncher.LanguageRelaunchSteps(
                saveWalkBeforeRelaunch: { [whatsNewPresenter] in whatsNewPresenter.saveWalkBeforeRelaunch() },
                showSparklesWaitingUpdate: { [appUpdateController] in appUpdateController.showUpdateWaitingToInstallOnQuit() },
                relaunchWithHelper: { AppRelauncher.relaunch() },
                noteRelaunchFailed: { [whatsNewPresenter] in whatsNewPresenter.noteRelaunchFailed() }
            )
        )
        appRelaunchFailureMessage = didStartRelaunch ? nil : AppRelauncher.helperCouldNotStartMessage
    }

    /// Settings › General's and the Support sheet's "What's new in …": the
    /// newest release again, from its first page.
    func reopenWhatsNew() {
        guard let whatsNewReleaseToReopen else { return }
        whatsNewPresenter.reopen(whatsNewReleaseToReopen)
        showMainWindow()
    }

    /// Opens a release's What's new from a page (the first by default)
    /// without recording it as seen, so it can be checked as often as
    /// needed (Developer mode).
    func previewWhatsNew(release: WhatsNewRelease, startPageIndex: Int = 0) {
        whatsNewPresenter.preview(release, startPageIndex: startPageIndex)
        showMainWindow()
    }

    // MARK: - Developer mode

    /// Developer mode's "Show welcome screen": the welcome, to look at only.
    @Published var isShowingWelcomeDeveloperPreview = false
    /// Developer mode's "Open onboarding at step …" is showing onboarding
    /// in place (OnboardingDeveloperPreview).
    @Published private(set) var isOnboardingDeveloperPreviewRunning = OnboardingDeveloperPreview(userDefaults: .standard).isRunning

    /// The real onboarding again, in place, from a step, until Leave.
    func startOnboardingDeveloperPreview(atStep step: OnboardingPane.OnboardingStep) {
        guard !Self.isRunningUnitTests else { return }
        guidedTutorialController.leaveTour()
        guard OnboardingDeveloperPreview(userDefaults: .standard).start(atStep: step) else { return }
        isOnboardingDeveloperPreviewRunning = true
        objectWillChange.send()
        updateOverlayMounting()
        showMainWindow()
    }

    /// Leave: onboarding is done again, its resume step as it was, and
    /// Developer mode's Onboarding page shows (the chat, if Developer mode
    /// went away meanwhile).
    func leaveOnboardingDeveloperPreview() {
        guard OnboardingDeveloperPreview(userDefaults: .standard).leave() else { return }
        isOnboardingDeveloperPreviewRunning = false
        objectWillChange.send()
        updateOverlayMounting()
        showMainWindow(section: DeveloperModeAvailability.sectionAfterLeavingOnboardingPreview(
            isDeveloperModeAvailable: DeveloperModeAvailability.isAvailableInThisApp
        ))
    }

    /// At start: an onboarding preview a quit left running is undone, so
    /// elfhub opens set up. Returns whether there was one.
    @discardableResult
    func undoOnboardingDeveloperPreviewLeftRunning(_ onboardingDeveloperPreview: OnboardingDeveloperPreview) -> Bool {
        guard onboardingDeveloperPreview.leave() else { return false }
        isOnboardingDeveloperPreviewRunning = false
        return true
    }

    /// "Check now": works out What's new's releases again and runs the real
    /// quiet-moment check. Returns whether the sheet opened.
    @discardableResult
    func checkWhatsNewNowForDeveloperMode() -> Bool {
        whatsNewPresenter.recomputePendingReleases(
            currentVersion: Self.whatsNewCurrentVersion,
            hasCompletedOnboarding: hasCompletedOnboarding
        )
        return whatsNewPresenter.showPendingReleasesIfQuiet(whatsNewQuietMomentFacts(
            isSetupComplete: hasCompletedOnboarding && hasPermissionsRequiredForActiveModes,
            isAnotherSheetOpen: false
        ))
    }

    /// A What's new page's button. Each one closes the sheet (recording the
    /// release as seen, unless it's a preview) and shows where the feature
    /// is; none of them sends anything. A setup step is inline on its page
    /// and never comes here.
    func performWhatsNewAction(_ whatsNewAction: WhatsNewAction) {
        whatsNewPresenter.perform(whatsNewAction, hasCompletedOnboarding: hasCompletedOnboarding, host: whatsNewActionHost)
    }

    /// Where What's new's buttons lead in the app.
    private var whatsNewActionHost: WhatsNewActionHost {
        WhatsNewActionHost(
            placeExampleInComposer: { [weak self] exampleWords in
                guard let self else { return }
                let sectionShowingTheComposer = textChatViewModel.placeExampleInComposer(exampleWords: exampleWords)
                if case .elf(let elfIdentifier) = sectionShowingTheComposer {
                    // As for a Services quote: the example stayed in the side
                    // Elf's chat that's open, which lives on its page.
                    textChatViewModel.elfThreadToShowForTypedMessage = elfIdentifier
                    showMainWindow()
                } else {
                    showMainWindow(section: sectionShowingTheComposer)
                }
            },
            showSettingsPage: { [weak self] settingsCategory in
                self?.showMainWindow(section: .settings(settingsCategory))
            },
            openElfhubLink: { [weak self] linkURL in self?.openElfhubLink(linkURL) },
            startTour: { [weak self] in self?.startGuidedTutorial() },
            bringMainWindowForward: { [weak self] in self?.showMainWindow() }
        )
    }

    // MARK: - Shortcuts

    /// What the Shortcuts actions do (ElfhubShortcutActions.swift): Ask an
    /// Elf, Start a task and Run a schedule now, as background work, only
    /// while elfhub was already open and is set up.
    lazy var shortcutActions = ElfhubShortcutActions(
        elfManager: elfManager,
        elfTaskScheduler: elfTaskScheduler,
        elfScheduleRunner: elfScheduleRunner,
        readinessRefusal: { [weak self] in
            guard let self else { return ShortcutReadiness.openElfhubFirstMessage }
            // The process's own launch time: a run within seconds of it is
            // taken to be the run that started elfhub.
            return ShortcutReadiness.refusalMessage(
                appLaunchDate: ShortcutReadiness.launchDate(
                    recordedAtLaunch: ElfhubLaunchTime.recordedLaunchDate,
                    processLaunchDate: NSRunningApplication.current.launchDate
                ),
                now: Date(),
                hasFinishedStarting: self.isReadyForElfImports,
                hasCompletedOnboarding: self.hasCompletedOnboarding
            )
        },
        whyBackgroundWorkCantStart: { [weak self] workingElf in
            guard let self else { return ShortcutReadiness.openElfhubFirstMessage }
            guard self.workerSelectionForBackgroundWork(of: workingElf) != nil else {
                return String(localized: "\(workingElf.configuration.identity.name) has no model that can use tools. Choose one in Settings › Models.",
                    comment: "Shortcuts: why an Elf's background work can't start without a tool model.")
            }
            // The same words a turn shows at a spend limit; nothing is sent.
            if let spendLimitReachedError = self.spendLimitStopForBackgroundWork(of: workingElf) {
                return spendLimitReachedError.errorDescription ?? spendLimitReachedError.shortReason
            }
            return nil
        },
        selectedElfIdentifier: { [weak self] in self?.selectedElfStore.selectedElfIdentifier ?? ElfManager.mainElfIdentifier },
        conversationIdentifierForShortcutRun: { [weak self] workingElf in
            self?.textChatViewModel.conversationIdentifierForShortcutRun(elfIdentifier: workingElf.id) ?? UUID()
        },
        recordShortcutRunStarted: { [weak self] startedBubble in
            self?.textChatViewModel.recordShortcutRunStarted(startedBubble)
        }
    )

    /// The current setup, as an exported elf remembers it. Never includes keys.
    func preferredModelsForElfExport() -> ElfConfiguration.PreferredModels {
        let activeLanguageModelConfiguration = providerConfigurationStore.activeConfiguration
        let voiceName: String?
        switch speechOutputMode {
        case .system: voiceName = SystemVoiceSettings.selectedVoiceIdentifier
        case .elevenLabs: voiceName = elevenLabsVoiceIdentifier
        case .openAICompatibleSpeech: voiceName = OpenAICompatibleSpeechSettings.voiceName
        case .onDeviceModel:
            let onDeviceVoiceModelStore = OnDeviceVoiceModelLayers.shared.store
            voiceName = onDeviceVoiceModelStore.activeTextToSpeechModelIdentifier.flatMap(onDeviceVoiceModelStore.voiceIdentifier(forModelIdentifier:))
        case .off: voiceName = nil
        }
        return ElfConfiguration.PreferredModels(
            speechToText: transcriptionProviderChoice.rawValue,
            languageModelPreset: activeLanguageModelConfiguration?.presetIdentifier,
            languageModelName: activeLanguageModelConfiguration?.model,
            voiceOutput: speechOutputMode.rawValue,
            voiceName: voiceName
        )
    }

    /// Brings the main window forward, optionally on a specific section.
    func showMainWindow(section: MainAppSection? = nil) {
        NotificationCenter.default.post(name: .dismissCompanionPanel, object: nil)
        if let section {
            requestedMainAppSection = section
        }
        MainWindowPresenter.showMainWindow()
    }

    /// Opens model setup (Settings › Models in the main window).
    func openProviderSettings() {
        showMainWindow(section: .settings(.models))
    }

    // MARK: - Spend Limits

    /// Takes down a notice about a limit whose value changed (raised,
    /// lowered or removed in Settings › Usage and limits).
    private var spendLimitsChangeSubscription: AnyCancellable?

    /// Spend-limit notices (close to a limit, at it, or a month that couldn't
    /// be read) show above the open chat and as a pill line at a quiet
    /// moment; the banner's buttons open the page that fixes it.
    private func bindSpendLimitNotices() {
        textChatViewModel.onSpendLimitNoticeAction = { [weak self] spendLimitNoticeAction in
            self?.openSettingsPage(for: spendLimitNoticeAction)
        }
        // Never in the test host: the shared gate's notices there are nobody's
        // to see, and an unhandled notice stays unrecorded (SpendLimitGate).
        guard !Self.isRunningUnitTests else { return }
        SpendLimitGate.shared.onNotice = { [weak self] spendLimitNotice in
            guard let self else { return }
            self.textChatViewModel.showSpendLimitNotice(spendLimitNotice)
            if self.isHoldingBackNoticePillLine {
                self.heldBackNoticePillLine = spendLimitNotice.pillText
            } else {
                self.showTaskReportHintWhenIdle(spendLimitNotice.pillText)
            }
        }
        spendLimitsChangeSubscription = SpendLimitStore.shared.$limits
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] changedLimits in
                self?.textChatViewModel.takeDownSpendLimitNotice(outdatedByLimits: changedLimits)
            }
    }

    /// A turn was let through on this model: a stop the chat still shows for
    /// its provider (or the total, when it counts toward it) no longer holds.
    private func takeDownSpendLimitStopOutdatedByTurn(admittedOn admittedConfiguration: ProviderConfiguration) {
        let admittedProviderIdentity = UsageProviderIdentity.forLanguageModel(admittedConfiguration)
        textChatViewModel.takeDownSpendLimitNotice(
            outdatedByTurnAdmittedOn: admittedProviderIdentity,
            countsTowardTotal: SpendLimitGate.shared.countsTowardSpendLimits(admittedProviderIdentity)
        )
    }

    /// Where a spend-limit banner button leads, in the main window.
    func openSettingsPage(for spendLimitNoticeAction: SpendLimitNotice.Action) {
        switch spendLimitNoticeAction {
        case .raiseLimit(let spendLimitScope):
            // Set before the page appears, so it opens on this limit.
            requestedSpendLimitScopeToEdit = spendLimitScope
            showMainWindow(section: .settings(.usageAndLimits))
        case .switchModel:
            showMainWindow(section: .settings(.models))
        case .switchElfModel(let elfIdentifier):
            requestedElfSettings = elfIdentifier
            showMainWindow()
        case .openUsageAndLimits:
            showMainWindow(section: .settings(.usageAndLimits))
        }
    }

    /// A foreground turn a spend limit stopped: its reply already says which
    /// limit (and a voice turn says it aloud). The chat banner offers Raise
    /// limit and Switch model, and the pill says it once the turn is quiet —
    /// on every stopped turn, not only the first of the month that the
    /// gate's own notice covers.
    private func showSpendLimitStopIfALimitStoppedTheTurn(_ turnError: Error, speakingElf: Elf?) {
        guard let spendLimitReachedError = turnError as? SpendLimitReachedError else { return }
        // Hands-free would only send more sentences into the same stop. Its
        // line (which names the limit) is the one the pill shows, once the
        // turn is quiet, so the notice's line doesn't cover it.
        let handsFreeEnding: HandsFreeEndReason? = handsFreeSession.isOn
            ? .spendLimit(refusalText: spendLimitReachedError.pillText)
            : nil
        if let handsFreeEnding {
            handsFreeSession.end(handsFreeEnding, announcesReason: false)
        }
        let stoppedTurnNotice = SpendLimitNotice(
            stoppedBy: spendLimitReachedError,
            elfIdentifierAnsweringOnItsOwnModel: elfIdentifierAnsweringOnItsOwnModel(speakingElf, stoppedBy: spendLimitReachedError)
        )
        textChatViewModel.showSpendLimitNotice(stoppedTurnNotice)
        showTaskReportHintWhenIdle(Self.pillLineAfterSpendLimitStop(noticePillText: stoppedTurnNotice.pillText, handsFreeEnding: handsFreeEnding))
    }

    /// Pure: the pill's line after a turn stopped at a spend limit — the
    /// hands-free ending (which names the limit) when it ended the mode.
    static func pillLineAfterSpendLimitStop(noticePillText: String, handsFreeEnding: HandsFreeEndReason?) -> String {
        handsFreeEnding?.pillText ?? noticePillText
    }

    /// The side Elf whose own model the stop is for, read from the stop
    /// itself (`stoppedConfigurationIdentifier`, the model the turn's pick
    /// stopped), never picked again: the list may choose another model by now.
    private func elfIdentifierAnsweringOnItsOwnModel(
        _ speakingElf: Elf?,
        stoppedBy spendLimitReachedError: SpendLimitReachedError
    ) -> String? {
        guard let speakingElf, speakingElf.id != ElfManager.mainElfIdentifier else { return nil }
        return Self.elfIdentifierAnsweringOnItsOwnModel(
            speakingElfIdentifier: speakingElf.id,
            elfOwnModelConfigurationIdentifier: speakingElf.home.readLocalSettings().languageModelConfigurationIdentifier,
            turnConfigurationIdentifier: spendLimitReachedError.stoppedConfigurationIdentifier
        )
    }

    /// The side Elf whose own model answered (and so stopped) its turn, so
    /// "Switch model" leads to its settings, the only place that model is
    /// chosen. Nil leads to Settings › Models: the main Elf, a side Elf with
    /// no model of its own, or a stop on another model (its own model wasn't
    /// ready, so the main model answered, or a fallback was stopped).
    static func elfIdentifierAnsweringOnItsOwnModel(
        speakingElfIdentifier: String?,
        elfOwnModelConfigurationIdentifier: UUID?,
        turnConfigurationIdentifier: UUID?
    ) -> String? {
        guard let speakingElfIdentifier,
              speakingElfIdentifier != ElfManager.mainElfIdentifier,
              let elfOwnModelConfigurationIdentifier,
              turnConfigurationIdentifier == elfOwnModelConfigurationIdentifier else { return nil }
        return speakingElfIdentifier
    }

    // MARK: - Model Switch Notices

    /// The switch banner's button opens the place that fixes why the turn moved to a fallback.
    private func bindLanguageModelSwitchNoticeActions() {
        textChatViewModel.onLanguageModelSwitchNoticeAction = { [weak self] languageModelSwitchNoticeAction in
            self?.openPage(for: languageModelSwitchNoticeAction)
        }
    }

    /// Where a switch banner's button leads.
    func openPage(for languageModelSwitchNoticeAction: LanguageModelSwitchNoticeAction) {
        switch languageModelSwitchNoticeAction {
        case .manageChatGPTUsage:
            NSWorkspace.shared.open(ChatGPTPlanOAuthConstants.manageUsageURL)
        case .fixKey:
            showMainWindow(section: .settings(.providersAndKeys))
        case .signInToChatGPT:
            // Set before the page appears, so the Models page opens on the plan's panel.
            requestedLanguageModelPanel = .chatGPTPlan
            showMainWindow(section: .settings(.models))
        case .spendLimit(let spendLimitNoticeAction):
            openSettingsPage(for: spendLimitNoticeAction)
        case .openModelSettings:
            showMainWindow(section: .settings(.models))
        }
    }

    /// One chat for the whole app (main window and the standalone chat
    /// window), backed by the on-device conversation store.
    lazy var textChatViewModel = TextChatViewModel(
        companionManager: self,
        chatConversationStore: chatConversationStore,
        selectedElfStore: selectedElfStore
    )

    /// Which Elf the user is talking to, picked by hand (SelectedElfStore.swift): the one source every way in reads —
    /// typing, push-to-talk, hands-free, Services and a Shortcut with no Elf picked. Never the app's defaults in the
    /// unit-test host. Switching waits while a reply, push-to-talk or screen work runs.
    lazy var selectedElfStore: SelectedElfStore = {
        let selectedElfStore = SelectedElfStore(
            userDefaults: Self.isRunningUnitTests ? nil : .standard,
            elfExists: { [elfManager] elfIdentifier in elfManager.elf(withIdentifier: elfIdentifier) != nil }
        )
        selectedElfStore.isWorkRunning = { [weak self] in
            guard let self else { return false }
            return self.textChatViewModel.isAnyTurnUnderWay || self.voiceState != .idle || self.isScreenWorkRunning
        }
        return selectedElfStore
    }()

    /// What each Elf has waiting — parked cards, questions, reports that came while another Elf was selected
    /// (ElfAttention.swift) — for the switcher's badges. Selecting an Elf reads its reports.
    lazy var elfAttention: ElfAttention = ElfAttention(
        tasksPublisher: elfTaskScheduler.$tasks.eraseToAnyPublisher(),
        selectedElfIdentifierPublisher: selectedElfStore.$selectedElfIdentifier.eraseToAnyPublisher(),
        initiallySelectedElfIdentifier: selectedElfStore.selectedElfIdentifier,
        isOnTheRoster: { [selectedElfStore] elfIdentifier in selectedElfStore.isOnTheRoster(elfIdentifier) }
    )

    /// Manages the in-app text-chat window (the no-voice experience).
    private lazy var textChatWindowManager = TextChatWindowManager(textChatViewModel: textChatViewModel)

    /// Opens the text-chat window.
    func openTextChat() {
        textChatWindowManager.show()
    }

    // MARK: - Interaction Input Mode (voice vs text)

    /// How the user talks to elfhub: voice via push-to-talk, typed text in the
    /// chat surface, or both at once. Voice and text share the same pipeline
    /// (screenshot → provider → pointing/actions); this mode only switches what
    /// captures the user's message. Persisted so the choice survives restarts.
    enum InteractionInputMode: String, CaseIterable, Identifiable {
        case voice
        case textOnly
        case both

        var id: String { rawValue }

        var displayLabel: String {
            switch self {
            case .voice: return String(localized: "Voice", comment: "Interaction mode option: voice input only.")
            case .textOnly: return String(localized: "Text", comment: "Interaction mode option: text input only.")
            case .both: return String(localized: "Both", comment: "Interaction mode option: voice and text.")
            }
        }

        /// Whether the push-to-talk pipeline (mic capture + global shortcut
        /// monitor) should run for this mode. Text-only turns the whole mic
        /// pipeline off — the shortcut tap is removed, not just ignored.
        var isVoiceInputEnabled: Bool {
            self != .textOnly
        }
    }

    @Published var interactionInputMode: InteractionInputMode = {
        let stored = UserDefaults.standard.string(forKey: "interactionInputMode")
        return stored.flatMap(InteractionInputMode.init(rawValue:)) ?? .both
    }()

    func setInteractionInputMode(_ mode: InteractionInputMode) {
        guard interactionInputMode != mode else { return }
        interactionInputMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "interactionInputMode")

        // Switching to text-only mid-recording: stop any in-progress dictation
        // immediately so no mic session outlives the mode that started it.
        if !mode.isVoiceInputEnabled {
            // Text-only removes every way the microphone opens, hands-free too.
            handsFreeSession.end(.textOnlyMode)
            focusedFieldDictationController.cancelTake()
            buddyDictationManager.cancelCurrentDictation()
            if voiceState == .listening || voiceState == .processing {
                voiceState = .idle
            }
        }

        updatePushToTalkMonitorActivation()
        // Text-only mode drops the microphone requirement, which can change
        // whether elfhub is ready to show guidance.
        updateOverlayMounting()
    }

    /// Starts or stops the global shortcut monitor so it matches the current
    /// combination of input mode + accessibility permission. The monitor only
    /// installs its CGEvent tap when push-to-talk is both allowed and permitted.
    private func updatePushToTalkMonitorActivation() {
        let shouldMonitor = interactionInputMode.isVoiceInputEnabled && hasAccessibilityPermission
        if shouldMonitor {
            globalPushToTalkShortcutMonitor.start()
        } else {
            globalPushToTalkShortcutMonitor.stop()
            // No release event will come once the shortcut tap is gone, so
            // never leave the drawing tap swallowing clicks.
            userScreenInkRecorder.stopRecording()
        }
    }

    // MARK: - Speech Output (pluggable, optional)

    /// On-device voice: the "On-device" choice and the fallback when ElevenLabs fails.
    private lazy var systemSpeechProvider = SystemSpeechSynthesisProvider()

    /// Speaks replies sentence by sentence as they stream in.
    private lazy var streamingSpeechPlayer: StreamingSpeechPlayer = {
        let streamingSpeechPlayer = StreamingSpeechPlayer(onDeviceFallbackProvider: systemSpeechProvider)
        streamingSpeechPlayer.onSpeechStarted = { [weak self] in
            guard let self else { return }
            // The live voice takes over from a lesson replaying in a chat.
            SavedLessonReplayCoordinator.shared.stopActiveReplay()
            self.turnLatencyTimeline.mark(.firstSpeech)
            self.voiceState = .responding
            self.companionEventBus.emit(.speechStarted)
            self.handsFreeSession.noteElfSpoke()
        }
        streamingSpeechPlayer.onSpeechFinished = { [weak self] in
            guard let self else { return }
            if self.voiceState == .responding {
                self.voiceState = .idle
            }
            self.companionEventBus.emit(.speechFinished)
            self.handsFreeSession.noteElfSpoke()
        }
        // Speech cut off never finishes, so without this the state stayed on
        // .responding after an interrupt with an empty push-to-talk, or a
        // typed reply that failed after it started speaking: no listening
        // pill, the Esc tap left on, and background work told the user is busy.
        streamingSpeechPlayer.onSpeechStopped = { [weak self] in
            guard let self else { return }
            if self.voiceState == .responding {
                self.voiceState = .idle
            }
            // The Elf's pen pauses where it is.
            self.companionEventBus.emit(.replySpeechInterrupted)
        }
        streamingSpeechPlayer.onUtteranceFinished = { [weak self] in
            self?.companionEventBus.emit(.replySpeechEnded)
        }
        // Live captions follow the voice word by word — only when the user
        // turned them on (Settings › Controls); read at each word so the
        // switch takes effect mid-reply.
        streamingSpeechPlayer.onSentenceSpeechProgress = { [weak self] sentence, revealedCharacterCount in
            guard let self else { return }
            // The Elf's pen draws each mark as its sentence is said.
            let spokenFraction = sentence.isEmpty ? 1 : Double(revealedCharacterCount) / Double(sentence.count)
            self.companionEventBus.emit(.replySentenceSpoken(sentence: sentence, spokenFraction: spokenFraction))
            guard LiveCaptionSettings.showsSpokenCaptions(isEnabled: LiveCaptionSettings.isEnabled()) else { return }
            self.companionEventBus.emit(.spokenCaptionAdvanced(sentence: sentence, revealedCharacterCount: revealedCharacterCount))
        }
        return streamingSpeechPlayer
    }()

    /// How elfhub speaks replies. Persisted; defaults to the on-device voice.
    @Published private(set) var speechOutputMode: SpeechOutputMode = {
        let stored = UserDefaults.standard.string(forKey: "speechOutputMode")
        return stored.flatMap(SpeechOutputMode.init(rawValue:)) ?? .system
    }()

    func setSpeechOutputMode(_ mode: SpeechOutputMode) {
        speechOutputMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "speechOutputMode")
        if mode == .off { stopSpeech() }
        // A voice model loads as soon as it's chosen (the first reply would
        // otherwise wait for it) and leaves memory when another voice is.
        if mode == .onDeviceModel {
            OnDeviceVoiceModelLayers.shared.prepareActiveModel(kind: .textToSpeech)
        } else {
            OnDeviceVoiceModelLayers.shared.unloadModel(kind: .textToSpeech)
        }
    }

    /// The ElevenLabs voice the user picked for the main Elf; nil means
    /// automatic (the presets' main voice). 0.0.1's saved default counts as
    /// automatic too.
    @Published private(set) var chosenElevenLabsVoiceIdentifier: String? =
        ElevenLabsVoiceAssignment.chosenMainVoiceIdentifier(fromSavedValue: UserDefaults.standard.string(forKey: "elevenLabsVoiceIdentifier"))

    /// The ElevenLabs voice the main Elf speaks with: the one picked, or
    /// the presets' main voice.
    var elevenLabsVoiceIdentifier: String {
        chosenElevenLabsVoiceIdentifier ?? ElevenLabsVoicePresetCatalog.bundled.mainElfVoice
    }

    /// nil (or empty) goes back to automatic.
    func setElevenLabsVoiceIdentifier(_ voiceIdentifier: String?) {
        chosenElevenLabsVoiceIdentifier = ElevenLabsVoiceAssignment.chosenMainVoiceIdentifier(fromSavedValue: voiceIdentifier)
        if let chosenElevenLabsVoiceIdentifier {
            UserDefaults.standard.set(chosenElevenLabsVoiceIdentifier, forKey: "elevenLabsVoiceIdentifier")
        } else {
            UserDefaults.standard.removeObject(forKey: "elevenLabsVoiceIdentifier")
        }
    }

    /// The ElevenLabs voice a side Elf gets when nobody picked one for it:
    /// given once (the first in the presets' rotation that no other side Elf
    /// has) and kept in its per-Mac settings, so it always sounds the same.
    /// The main Elf gets the main voice.
    func automaticElevenLabsVoiceIdentifier(for elf: Elf) -> String {
        guard elf.id != ElfManager.mainElfIdentifier else { return elevenLabsVoiceIdentifier }
        let localSettings = elf.home.readLocalSettings()
        if let assignedVoiceIdentifier = localSettings.automaticElevenLabsVoiceIdentifier, !assignedVoiceIdentifier.isEmpty {
            return assignedVoiceIdentifier
        }
        let voicesTakenByOtherSideElfs = elfManager.elfs
            .filter { $0.id != elf.id && $0.id != ElfManager.mainElfIdentifier }
            .compactMap { $0.home.readLocalSettings().automaticElevenLabsVoiceIdentifier }
        guard let newVoiceIdentifier = ElevenLabsVoiceAssignment.sideElfVoiceIdentifier(
            catalog: .bundled,
            mainElfVoiceIdentifier: elevenLabsVoiceIdentifier,
            voicesTakenByOtherSideElfs: voicesTakenByOtherSideElfs
        ) else { return elevenLabsVoiceIdentifier }
        var updatedLocalSettings = localSettings
        updatedLocalSettings.automaticElevenLabsVoiceIdentifier = newVoiceIdentifier
        // A folder that's gone can't keep it; the voice is still used now.
        try? elf.home.writeLocalSettings(updatedLocalSettings)
        return newVoiceIdentifier
    }

    /// A speech provider for one ElevenLabs voice, or the on-device voice
    /// while there's no key.
    private func elevenLabsSpeechProvider(voiceIdentifier: String) -> SpeechSynthesisProvider {
        guard let elevenLabsAPIKey = ServiceAccountStore.shared.key(for: .elevenLabsVoice), !elevenLabsAPIKey.isEmpty else {
            return systemSpeechProvider
        }
        let elevenLabsTTSClient = ElevenLabsTTSClient(apiKey: elevenLabsAPIKey, voiceIdentifier: voiceIdentifier)
        return NetworkAudioSpeechSynthesisProvider(synthesizeSpeechAudio: { sentence in
            try await elevenLabsTTSClient.synthesizeSpeechAudio(for: sentence)
        })
    }

    /// Plays a short sample of an ElevenLabs voice, introducing the Elf by
    /// name (a few characters of the user's ElevenLabs quota).
    func previewElevenLabsVoice(_ voiceIdentifier: String, elfName: String) {
        stopSpeech()
        streamingSpeechPlayer.speakCompleteText(
            ElfVoicePreview.sentence(forElfName: elfName),
            using: elevenLabsSpeechProvider(voiceIdentifier: voiceIdentifier)
        )
    }

    /// Why the chosen voice can't be used yet (it then falls back to the
    /// on-device voice), or nil when it's ready.
    var speechOutputUnavailableExplanation: String? {
        switch speechOutputMode {
        case .system, .off:
            return nil
        case .elevenLabs:
            return ServiceAccountStore.shared.key(for: .elevenLabsVoice)?.isEmpty == false
                ? nil
                : String(localized: "Add your ElevenLabs key. Until then elfhub uses the on-device voice.",
                    comment: "Settings › Models: ElevenLabs voice needs a key.")
        case .openAICompatibleSpeech:
            return OpenAICompatibleSpeechSettings.isReady
                ? nil
                : String(localized: "Add your key (or a local speech server URL). Until then elfhub uses the on-device voice.",
                    comment: "Settings › Models: OpenAI-compatible voice needs a key or server URL.")
        case .onDeviceModel:
            return OnDeviceVoiceModelLayers.shared.unavailableExplanation(kind: .textToSpeech).map { modelUnavailableExplanation in
                String(
                    localized: "\(modelUnavailableExplanation) Until then elfhub uses Apple's on-device voice.",
                    comment: "Settings › Models: why the on-device voice model isn't ready, then the fallback."
                )
            }
        }
    }

    /// While a speech check runs, a notice it raises keeps its banner but holds back its pill line here: if the check stops, the
    /// caller's own refusal line is the pill's (so "speech-to-text is off" isn't replaced by the generic line); if it allows,
    /// the held line is shown as usual.
    private var isHoldingBackNoticePillLine = false
    private var heldBackNoticePillLine: String?

    private func checkHoldingBackNoticePillLine(_ check: () -> SpendLimitCheck) -> SpendLimitCheck {
        isHoldingBackNoticePillLine = true
        heldBackNoticePillLine = nil
        let spendLimitCheck = check()
        isHoldingBackNoticePillLine = false
        if let heldBackNoticePillLine, spendLimitCheck == .allowed {
            showTaskReportHintWhenIdle(heldBackNoticePillLine)
        }
        heldBackNoticePillLine = nil
        return spendLimitCheck
    }

    /// What the dictation manager's speech-to-text provider was built from. A change made during a take is deferred, so the
    /// setting can differ from the provider that really sends; key-down checks (and rebuilds) against this.
    private var transcriptionProviderBuiltFor: (choice: TranscriptionProviderChoice, whisperBaseURL: String)?

    /// The spend-limit check of the speech-to-text service a take would go to, asked at key-down by push-to-talk and Dictate.
    /// A setting changed during an earlier take is applied first (no take is under way at key-down), so the identity checked
    /// is the one of the provider that will send.
    private func speechToTextSpendLimitCheckForKeyDown() -> SpendLimitCheck {
        let currentWhisperBaseURL = WhisperTranscriptionSettings.baseURL
        if transcriptionProviderBuiltFor?.choice != transcriptionProviderChoice
            || transcriptionProviderBuiltFor?.whisperBaseURL != currentWhisperBaseURL {
            applyTranscriptionProviderChoice()
        }
        let choiceInUse = transcriptionProviderBuiltFor ?? (transcriptionProviderChoice, currentWhisperBaseURL)
        return checkHoldingBackNoticePillLine {
            SpendLimitGate.shared.checkSpeechToText(choiceInUse.choice, whisperBaseURL: choiceInUse.whisperBaseURL)
        }
    }

    /// Who the voice of this turn is billed under: nil when nothing paid is sent. `speakingElf` nil is the main Elf.
    private func paidVoiceProviderIdentity(answeredBy speakingElf: Elf?) -> UsageProviderIdentity? {
        let elfSpeechChoice = speakingElf.map {
            ElfSpeechChoice.choice(for: $0.home.readLocalSettings(), isMainElf: $0.id == ElfManager.mainElfIdentifier)
        } ?? .sameAsMain
        return SpeechLayerUsageIdentity.paidVoice(
            elfSpeechChoice: elfSpeechChoice,
            mainMode: speechOutputMode,
            openAICompatibleSpeechBaseURL: OpenAICompatibleSpeechSettings.baseURL,
            elevenLabsKeyIsSaved: ServiceAccountStore.shared.key(for: .elevenLabsVoice)?.isEmpty == false,
            openAICompatibleSpeechIsReady: OpenAICompatibleSpeechSettings.isReady
        )
    }

    /// The voice check decided when the current turn began, reused for everything that turn says (reply, action lines,
    /// consent prompts) so the voice is never re-judged mid-turn. Lines outside a turn check afresh.
    private var voiceDecisionForCurrentTurn: (turnToken: UUID, speakingElfIdentifier: String?, check: SpendLimitCheck)?

    /// Decides the voice for a turn that is starting and remembers it until `endVoiceDecision(forTurnToken:)`.
    private func decideVoiceForTurn(withToken turnToken: UUID, answeredBy speakingElf: Elf?) -> SpendLimitCheck {
        voiceDecisionForCurrentTurn = nil
        let voiceCheck = voiceSpendLimitCheck(answeredBy: speakingElf)
        voiceDecisionForCurrentTurn = (turnToken, normalizedSpeakingElfIdentifier(speakingElf), voiceCheck)
        return voiceCheck
    }

    /// Only the turn that decided clears it, so an older turn finishing late can't clear a newer turn's decision.
    private func endVoiceDecision(forTurnToken turnToken: UUID) {
        if voiceDecisionForCurrentTurn?.turnToken == turnToken {
            voiceDecisionForCurrentTurn = nil
        }
    }

    /// The main Elf is nil whichever way it was named.
    private func normalizedSpeakingElfIdentifier(_ speakingElf: Elf?) -> String? {
        speakingElf.flatMap { $0.id == ElfManager.mainElfIdentifier ? nil : $0.id }
    }

    /// The spend-limit check of the voice a reply answered by `speakingElf` (nil: the main Elf) would speak with: this
    /// turn's decision when one was made for that Elf, else a fresh check.
    private func voiceSpendLimitCheck(answeredBy speakingElf: Elf?) -> SpendLimitCheck {
        if let voiceDecisionForCurrentTurn,
           voiceDecisionForCurrentTurn.speakingElfIdentifier == normalizedSpeakingElfIdentifier(speakingElf) {
            return voiceDecisionForCurrentTurn.check
        }
        let providerIdentity = paidVoiceProviderIdentity(answeredBy: speakingElf)
        return checkHoldingBackNoticePillLine { SpendLimitGate.shared.checkVoice(providerIdentity) }
    }

    /// How a reminder is spoken: a reminder isn't a reply, so when its chosen voice is at a limit the free system voice reads it
    /// (as it does when a voice errors or isn't set up) instead of it going silent.
    enum ReminderVoice: Equatable {
        case chosenVoice
        case systemVoice
    }

    static func reminderVoice(whenVoiceCheck voiceCheck: SpendLimitCheck) -> ReminderVoice {
        voiceCheck == .allowed ? .chosenVoice : .systemVoice
    }

    /// The provider for the current voice setting, or nil when speech is off or its paid service is at a spend limit
    /// (the reply is shown, not spoken; task reports then wait for the next reply). A voice that isn't set up yet falls back to
    /// the on-device voice.
    private func speechProviderForCurrentSettings() -> SpeechSynthesisProvider? {
        guard voiceSpendLimitCheck(answeredBy: nil) == .allowed else { return nil }
        return speechProviderForCurrentSettingsWithoutSpendLimitCheck()
    }

    /// The same voice, never stopped by a limit: Settings' own "Preview" (the user presses it; it is still counted), and the
    /// builders above once their check has passed.
    private func speechProviderForCurrentSettingsWithoutSpendLimitCheck() -> SpeechSynthesisProvider? {
        switch speechOutputMode {
        case .off:
            return nil
        case .system:
            return systemSpeechProvider
        case .elevenLabs:
            return elevenLabsSpeechProvider(voiceIdentifier: elevenLabsVoiceIdentifier)
        case .openAICompatibleSpeech:
            guard OpenAICompatibleSpeechSettings.isReady else {
                return systemSpeechProvider
            }
            let openAICompatibleSpeechClient = OpenAICompatibleSpeechClient(
                baseURL: OpenAICompatibleSpeechSettings.baseURL,
                apiKey: ServiceAccountStore.shared.key(for: .openAICompatibleVoice),
                modelName: OpenAICompatibleSpeechSettings.modelName,
                voiceName: OpenAICompatibleSpeechSettings.voiceName
            )
            return NetworkAudioSpeechSynthesisProvider(synthesizeSpeechAudio: { sentence in
                try await openAICompatibleSpeechClient.synthesizeSpeechAudio(for: sentence)
            })
        case .onDeviceModel:
            return OnDeviceVoiceModelLayers.shared.makeSpeechProvider() ?? systemSpeechProvider
        }
    }

    /// The voice an elf speaks with: its own, set up on this Mac, or the
    /// voice in Settings › Models. A service that isn't ready falls back to
    /// the on-device voice. Nil when its voice is off or its paid service is
    /// at a spend limit (the reply is shown, not spoken).
    func speechProvider(for elf: Elf) -> SpeechSynthesisProvider? {
        guard voiceSpendLimitCheck(answeredBy: elf) == .allowed else { return nil }
        return speechProviderWithoutSpendLimitCheck(for: elf)
    }

    private func speechProviderWithoutSpendLimitCheck(for elf: Elf) -> SpeechSynthesisProvider? {
        let elfSpeechChoice = ElfSpeechChoice.choice(
            for: elf.home.readLocalSettings(),
            isMainElf: elf.id == ElfManager.mainElfIdentifier
        )
        let isSideElf = elf.id != ElfManager.mainElfIdentifier
        switch elfSpeechChoice {
        case .sameAsMain:
            // On ElevenLabs, each side Elf has its own voice so they don't
            // all sound like the main one.
            if isSideElf && speechOutputMode == .elevenLabs {
                return elevenLabsSpeechProvider(voiceIdentifier: automaticElevenLabsVoiceIdentifier(for: elf))
            }
            return speechProviderForCurrentSettingsWithoutSpendLimitCheck()
        case .off:
            return nil
        case let .system(voiceIdentifier):
            return SystemSpeechSynthesisProvider(voiceIdentifierOverride: voiceIdentifier)
        case let .elevenLabs(voiceIdentifier):
            return elevenLabsSpeechProvider(voiceIdentifier: voiceIdentifier ?? automaticElevenLabsVoiceIdentifier(for: elf))
        case let .openAICompatible(voiceName):
            guard OpenAICompatibleSpeechSettings.isReady else { return systemSpeechProvider }
            let openAICompatibleSpeechClient = OpenAICompatibleSpeechClient(
                baseURL: OpenAICompatibleSpeechSettings.baseURL,
                apiKey: ServiceAccountStore.shared.key(for: .openAICompatibleVoice),
                modelName: OpenAICompatibleSpeechSettings.modelName,
                voiceName: voiceName ?? OpenAICompatibleSpeechSettings.voiceName
            )
            return NetworkAudioSpeechSynthesisProvider(synthesizeSpeechAudio: { sentence in
                try await openAICompatibleSpeechClient.synthesizeSpeechAudio(for: sentence)
            })
        case let .onDeviceModel(voiceIdentifier):
            return OnDeviceVoiceModelLayers.shared.makeSpeechProvider(voiceIdentifierOverride: voiceIdentifier) ?? systemSpeechProvider
        }
    }

    /// The Elf that answers a turn, by its identifier (the selected Elf's, `TextChatViewModel.answeringElfIdentifier`),
    /// or nil for the main Elf — and for an Elf no longer on the roster, whose turn the main Elf answers. Names in what
    /// the user said never pick an Elf.
    func answeringElf(forElfIdentifier elfIdentifier: String) -> Elf? {
        elfIdentifier == ElfManager.mainElfIdentifier ? nil : elfManager.elf(withIdentifier: elfIdentifier)
    }

    /// The voice for a turn answered by `speakingElf` (nil: the main elf).
    private func speechProviderForTurn(answeredBy speakingElf: Elf?) -> SpeechSynthesisProvider? {
        guard let speakingElf else { return speechProviderForCurrentSettings() }
        return speechProvider(for: speakingElf)
    }

    /// Downloads onboarding's natural voice (Kokoro) in the background with
    /// the voice the user picked, and makes it the voice once it's ready —
    /// unless the user picked another voice meanwhile. Already downloaded:
    /// it becomes the voice right away. Only called when the user moves on
    /// from onboarding's voice step with the download box ticked.
    func startNaturalVoiceDownload(voiceIdentifier: String) {
        let onDeviceVoiceModelStore = OnDeviceVoiceModelLayers.shared.store
        let naturalVoiceModelIdentifier = OnboardingNaturalVoice.modelIdentifier
        onDeviceVoiceModelStore.setVoiceIdentifier(voiceIdentifier, forModelIdentifier: naturalVoiceModelIdentifier)
        let speechOutputModeWhenDownloadStarted = speechOutputMode

        let switchToTheNaturalVoice = { [weak self] in
            guard let self else { return }
            guard OnboardingNaturalVoice.shouldSwitchToDownloadedVoice(
                currentSpeechOutputMode: self.speechOutputMode,
                speechOutputModeWhenDownloadStarted: speechOutputModeWhenDownloadStarted
            ) else { return }
            onDeviceVoiceModelStore.setActiveModel(naturalVoiceModelIdentifier, kind: .textToSpeech)
            // Choosing the mode also loads the model, so the first reply
            // doesn't wait for it.
            self.setSpeechOutputMode(.onDeviceModel)
        }

        if onDeviceVoiceModelStore.isInstalled(naturalVoiceModelIdentifier) {
            switchToTheNaturalVoice()
            return
        }
        onDeviceVoiceModelStore.download(
            repositoryIdentifier: naturalVoiceModelIdentifier,
            kind: .textToSpeech,
            displayName: OnboardingNaturalVoice.recommendedModel?.displayName ?? "Kokoro 82M",
            onFinished: switchToTheNaturalVoice
        )
    }

    /// Speaks a short sample with the current voice settings ("Preview").
    func previewCurrentVoice() {
        stopSpeech()
        let previewSentence = ElfVoicePreview.sentence(forElfName: elfManager.mainElf.configuration.identity.name)
        streamingSpeechPlayer.speakCompleteText(previewSentence, using: speechProviderForCurrentSettingsWithoutSpendLimitCheck() ?? systemSpeechProvider)
    }

    /// Speaks a complete line (e.g. a consent prompt) after anything already
    /// being said; with that Elf's voice off, shows it as a caption instead.
    private func speakResponse(_ text: String, isStillWanted: (@MainActor () -> Bool)? = nil) {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else { return }
        // Said in the voice of the elf holding the screen (its consent
        // prompts and action lines), which is main's unless a side elf acts.
        let screenHoldingElf = elfManager.elf(withIdentifier: elfScreenHolder.elfIdentifier)
        guard let speechProvider = speechProviderForTurn(answeredBy: screenHoldingElf) else {
            let captionText = SpeakableMarkdownFilter.captionText(fromMarkdown: trimmedText)
            if !captionText.isEmpty {
                companionEventBus.emit(.unspokenCaptionAvailable(captionText))
            }
            return
        }
        streamingSpeechPlayer.speakAfterCurrentUtterance(trimmedText, using: speechProvider, isStillWanted: isStillWanted)
    }

    /// Stops any speech, including queued follow-ups.
    private func stopSpeech() {
        streamingSpeechPlayer.stop()
    }

    // MARK: - Language Model Readiness

    /// True when the active model can actually answer: one is configured,
    /// with its key if it needs one.
    var isLanguageModelReady: Bool {
        providerConfigurationStore.isActiveConfigurationReady
    }

    /// Whether the active model can see the screen (pointing, annotations,
    /// actions). Text-only models still talk and chat.
    var activeLanguageModelSeesScreen: Bool {
        providerConfigurationStore.activeConfiguration?.supportsVision ?? false
    }

    // MARK: - Push-to-talk Shortcut

    @Published private(set) var pushToTalkShortcutOption: BuddyPushToTalkShortcut.ShortcutOption =
        BuddyPushToTalkShortcut.currentShortcutOption

    func setPushToTalkShortcutOption(_ newShortcutOption: BuddyPushToTalkShortcut.ShortcutOption) {
        BuddyPushToTalkShortcut.setCurrentShortcutOption(newShortcutOption)
        pushToTalkShortcutOption = newShortcutOption
        // The Dictate key never shares keys with push-to-talk.
        focusedFieldDictationController.pushToTalkShortcutChanged(to: newShortcutOption)
    }

    // MARK: - Speech Recognition Choice

    /// Which speech-to-text backend push-to-talk uses. Persisted; defaults to
    /// on-device Apple recognition.
    @Published private(set) var transcriptionProviderChoice: TranscriptionProviderChoice = {
        let stored = UserDefaults.standard.string(forKey: "transcriptionProviderChoice")
        return stored.flatMap(TranscriptionProviderChoice.init(rawValue:)) ?? TranscriptionProviderChoice.defaultChoice
    }()

    func setTranscriptionProviderChoice(_ newTranscriptionProviderChoice: TranscriptionProviderChoice) {
        transcriptionProviderChoice = newTranscriptionProviderChoice
        UserDefaults.standard.set(newTranscriptionProviderChoice.rawValue, forKey: "transcriptionProviderChoice")
        applyTranscriptionProviderChoice()
        if newTranscriptionProviderChoice == .onDeviceModel {
            OnDeviceVoiceModelLayers.shared.prepareActiveModel(kind: .speechToText)
        } else {
            OnDeviceVoiceModelLayers.shared.unloadModel(kind: .speechToText)
        }
    }

    /// With Apple's on-device recognition chosen (macOS 26+), its model for
    /// the user's language is downloaded now rather than on the first press.
    func prepareAppleSpeechRecognitionModelIfChosen() {
        // The unit-test host (which renders onboarding) never downloads.
        guard transcriptionProviderChoice == .appleOnDevice, !Self.isRunningUnitTests else { return }
        if #available(macOS 26, *) {
            SpeechAnalyzerTranscriptionProvider.prepareModelInBackground()
        }
    }

    /// Rebuilds the transcription backend from the current choice and keys.
    /// Call after keys or Whisper settings change too.
    func applyTranscriptionProviderChoice() {
        let transcriptionProvider = BuddyTranscriptionProviderFactory.makeProvider(for: transcriptionProviderChoice)
        if buddyDictationManager.replaceTranscriptionProvider(transcriptionProvider) {
            transcriptionProviderBuiltFor = (transcriptionProviderChoice, WhisperTranscriptionSettings.baseURL)
        } else {
            print("🎙️ Transcription: change deferred — a dictation is in progress")
        }
        objectWillChange.send()
    }

    /// Why push-to-talk can't transcribe yet (e.g. missing key), if so.
    var transcriptionUnavailableExplanation: String? {
        buddyDictationManager.transcriptionProviderUnavailableExplanation
    }

    /// Screenshot taken at push-to-talk key-up (the end of the request) and
    /// held for the turn; sent only if the Elf looks, the user drew, or the
    /// model can't ask for it.
    private let heldVoiceScreenCapture = HeldVoiceScreenCapture()
    /// Draws on the screen while push-to-talk is held.
    private let userScreenInkRecorder = UserScreenInkRecorder()
    /// What the user drew during the last push-to-talk, sent with its transcript.
    private var pendingUserInkStrokes: [UserInkStroke] = []

    /// The currently running AI response task, if any. Cancelled when the user
    /// speaks again so a new response can begin immediately.
    private var currentResponseTask: Task<Void, Never>?
    /// Identifies the response currently in flight; nil when none is. A token
    /// (rather than clearing currentResponseTask) so a cancelled older turn
    /// finishing late can't mark a newer turn as done.
    private var inFlightResponseIdentifier: UUID?
    /// The chat the spoken turn in flight was recorded in (leaving the tour
    /// stops a spoken turn only when it's in the tour's chat).
    private var inFlightSpokenTurnConversationIdentifier: UUID?

    private var shortcutTransitionCancellable: AnyCancellable?
    private var dictationShortcutEventCancellable: AnyCancellable?
    private var dictationShortcutOptionCancellable: AnyCancellable?
    private var voiceStateCancellable: AnyCancellable?
    private var dictationErrorCancellable: AnyCancellable?
    private var audioPowerCancellable: AnyCancellable?
    private var accessibilityCheckTimer: Timer?
    private var pendingKeyboardShortcutStartTask: Task<Void, Never>?

    /// True when all three required permissions (accessibility, screen recording,
    /// microphone) are granted. Used by the panel to show a single "all good" state.
    var allPermissionsGranted: Bool {
        hasAccessibilityPermission && hasScreenRecordingPermission && hasMicrophonePermission && hasScreenContentPermission
    }

    /// Permissions actually required for the user's current interaction modes.
    /// Text-only mode drops the microphone requirement since nothing listens —
    /// lets a voice-averse user hit a fully "Ready" state.
    var hasPermissionsRequiredForActiveModes: Bool {
        if interactionInputMode.isVoiceInputEnabled {
            return allPermissionsGranted
        }
        return hasAccessibilityPermission && hasScreenRecordingPermission && hasScreenContentPermission
    }

    /// Whether the user has completed onboarding at least once. Persisted
    /// to UserDefaults so the Start button only appears on first launch.
    var hasCompletedOnboarding: Bool {
        get { UserDefaults.standard.bool(forKey: "hasCompletedOnboarding") }
        set { UserDefaults.standard.set(newValue, forKey: "hasCompletedOnboarding") }
    }


    /// Which elf may point, annotate and act: whoever the user is talking to.
    @Published private(set) var elfScreenHolder = ElfScreenHolder()

    /// A turn starts: the elf answering it holds the screen, and the pill
    /// names it while it acts (nil: the main elf).
    /// Sets up a background task's run on the user's screen after the user
    /// said yes: its worker hands screen work to the screen agent, as a
    /// foreground Elf does. Only the user's own "yes" counts as their
    /// words, so anything consequential still asks. Nothing is captured or
    /// taken here: the run begins on the worker's first hand-over (on the
    /// display the pointer is on, the elf holding the screen and the pill
    /// naming it), which stops whatever was on screen before; a new turn,
    /// Esc, or the user touching the mouse or keyboard stops it.
    private func screenAccessForBackgroundTask(
        workingElf: Elf,
        elfTask: ElfTask,
        /// Set by the scheduler before the worker run's own deadline, so
        /// the worker can still read the last report.
        screenWorkDeadline: Date
    ) async -> ElfWorkerScreenAccessOutcome {
        guard screenActionCoordinator.isActionModeEnabled else {
            return .unavailable(reason: "acting on the screen is switched off (the user can turn it on in elfhub's menu bar panel).")
        }
        guard hasAccessibilityPermission else {
            return .unavailable(reason: "elfhub doesn't have Accessibility permission, which acting on the screen needs.")
        }
        let noScreenAgentModelReason = "no model that can act on the screen is set up."
        // The worker's model, and the user's own model it may be a fallback for,
        // which the screen agent's cloud tick is judged against.
        guard let workerSelection = workerSelectionForBackgroundWork(of: workingElf),
              let workerConfiguration = workerSelection.answering,
              providerConfigurationStore.screenAgentConfiguration(
                  elfTurnConfiguration: workerConfiguration,
                  elfPrimaryConfiguration: workerSelection.primary
              ) != nil else {
            return .unavailable(reason: noScreenAgentModelReason)
        }
        let workerPrimaryConfiguration = workerSelection.primary
        guard isScreenFreeForBackgroundWork else {
            return .unavailable(reason: Self.userIsBusyForBackgroundScreenWorkReason)
        }

        let backgroundScreenRun = BackgroundTaskScreenRun()
        // One approval for the whole task run, and the first step always
        // shows the card.
        let runApproval = ComputerUseRunApproval(asksBeforeFirstStep: true)
        let providerConfigurationStore = providerConfigurationStore
        let screenActionCoordinator = screenActionCoordinator
        let screenWork = ScreenWorkForTurn(
            totalStepsForRequest: ComputerUseRunLimits.current().maximumSteps,
            // No words of the user's authorize anything consequential: the
            // yes only lets the task use the screen, and the task's own
            // wording (written by a model) must never count as the user's.
            // Every send, delete or purchase asks.
            userWords: "",
            deadline: screenWorkDeadline,
            prepareScreenAgent: { [weak self] userWordsForConsent in
                guard let self else { return .failure(ScreenWorkUnavailable(reasonForElf: "elfhub is closing.")) }
                // Picked through the fallback list as each sub-task starts, so a
                // screen agent model that failed or is at its limit gives way.
                guard let screenAgentSelection = providerConfigurationStore.screenAgentSelection(
                    elfTurnConfiguration: workerConfiguration,
                    elfPrimaryConfiguration: workerPrimaryConfiguration
                ), let screenAgentConfiguration = screenAgentSelection.answering else {
                    return .failure(ScreenWorkUnavailable(reasonForElf: noScreenAgentModelReason))
                }
                // Before the first screenshot: at a limit nothing is captured
                // and no run on the screen begins.
                if let spendLimitRefusal = ScreenWorkForTurn.unavailableAtSpendLimit(
                    screenAgentConfiguration: screenAgentConfiguration,
                    spendLimitCheck: { _ in providerConfigurationStore.spendLimitCheckTellingTheUserAtAStop(for: screenAgentSelection) }
                ) {
                    return .failure(spendLimitRefusal)
                }
                let screenAgentProvider: LanguageModelProvider
                do {
                    screenAgentProvider = try providerConfigurationStore.makeProvider(for: screenAgentConfiguration)
                } catch {
                    return .failure(ScreenWorkUnavailable.screenAgentModelCouldNotBeSetUp(error))
                }
                let isFirstHandover = backgroundScreenRun.computerUseRunIdentifier == nil
                // Once the run has begun it is the one using the screen.
                if isFirstHandover, !self.isScreenFreeForBackgroundWork {
                    return .failure(ScreenWorkUnavailable(reasonForElf: Self.userIsBusyForBackgroundScreenWorkReason))
                }
                let firstCapture: CompanionScreenCapture
                do {
                    // The first hand-over captures the pointer's display;
                    // later ones stay on it.
                    firstCapture = try await CompanionScreenCaptureUtility.captureDisplayAsJPEG(
                        displayID: backgroundScreenRun.displayID,
                        visionProfile: screenAgentConfiguration.visionProfile
                    )
                } catch {
                    return .failure(ScreenWorkUnavailable(
                        reasonForElf: "the screen couldn't be captured (\(error.localizedDescription))."
                    ))
                }
                if isFirstHandover {
                    // The capture took a moment: the user may have started something.
                    guard self.isScreenFreeForBackgroundWork else {
                        return .failure(ScreenWorkUnavailable(reasonForElf: Self.userIsBusyForBackgroundScreenWorkReason))
                    }
                    backgroundScreenRun.turnToken = screenActionCoordinator.beginTurn()
                    backgroundScreenRun.computerUseRunIdentifier = screenActionCoordinator.beginComputerUseRun(watchesForTakeoverFromStart: true)
                    backgroundScreenRun.displayID = firstCapture.displayID
                    self.handOverScreen(to: workingElf)
                }
                guard let turnToken = backgroundScreenRun.turnToken else {
                    return .failure(ScreenWorkUnavailable(reasonForElf: Self.userIsBusyForBackgroundScreenWorkReason))
                }
                return .success(ScreenWorkForTurn.ScreenAgentSetup(
                    languageModelProvider: screenAgentProvider,
                    screen: ComputerUseLiveScreen(
                        screenActionCoordinator: screenActionCoordinator,
                        visionProfile: screenAgentConfiguration.visionProfile,
                        displayID: firstCapture.displayID,
                        userUtterance: userWordsForConsent,
                        turnToken: turnToken,
                        runApproval: runApproval
                    ),
                    firstCapture: firstCapture,
                    modelName: ScreenWorkForTurn.screenAgentModelName(for: screenAgentConfiguration)
                ))
            },
            // A task can start while the Mac is locked or another user is
            // on it: no hand-over then, so the lock screen is never captured.
            currentScreenUnavailability: { screenActionCoordinator.wakeGuard.currentSessionUnavailability() }
        )
        return .granted(ElfWorkerScreenAccess(
            screenWork: screenWork,
            finish: { [weak self] in
                // A run that never handed over took nothing, so there's
                // nothing to give back.
                guard let self, let computerUseRunIdentifier = backgroundScreenRun.computerUseRunIdentifier else { return }
                self.screenActionCoordinator.finishComputerUseRun(computerUseRunIdentifier, didTryToAct: screenWork.didTryToAct)
                if self.elfScreenHolder.returnToMainElf() {
                    self.companionEventBus.emit(.screenHolderChanged(elfName: nil))
                }
            }
        ))
    }

    private static let userIsBusyForBackgroundScreenWorkReason = "the user is busy with elfhub right now. try again in a moment, or finish and say what's left."

    /// A background task's run on the screen, begun on its first hand-over
    /// and shared by the later ones.
    @MainActor
    private final class BackgroundTaskScreenRun {
        var computerUseRunIdentifier: UUID?
        var turnToken: ScreenActionTurnToken?
        var displayID: CGDirectDisplayID?
    }

    /// Nothing else is using or about to use the screen: no voice turn, no
    /// typed reply, no run, no card waiting, no actions firing.
    private var isScreenFreeForBackgroundWork: Bool {
        voiceState == .idle
            && !textChatViewModel.isResponding
            && !screenActionCoordinator.isComputerUseRunActive
            && screenActionCoordinator.pendingConsent == nil
            && !screenActionCoordinator.isRunningActions
    }

    private func handOverScreen(to speakingElf: Elf?) {
        guard elfScreenHolder.beginTurn(answeredBy: speakingElf?.id) else { return }
        companionEventBus.emit(.screenHolderChanged(elfName: speakingElf?.configuration.identity.name))
    }

    func start() {
        // Developer mode's onboarding preview left running by a quit: undone,
        // so elfhub doesn't open in setup.
        if !Self.isRunningUnitTests {
            undoOnboardingDeveloperPreviewLeftRunning(OnboardingDeveloperPreview(userDefaults: .standard))
            // The chats from before streams go to the Trash once (never in the unit-test host).
            if let applicationSupportDirectoryURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                LegacyChatReset.runOnce(
                    applicationSupportDirectoryURL: applicationSupportDirectoryURL,
                    defaults: .standard,
                    moveToTrash: { legacyFolderURL in try FileManager.default.trashItem(at: legacyFolderURL, resultingItemURL: nil) }
                )
            }
            // Every Elf keeps its own notes now: the ones that read the main Elf's get a copy of them once.
            MainElfNotesCopy.copyMainElfNotesOnce(elfManager: elfManager, userDefaults: .standard)
        }
        // A downloaded model chosen for either layer loads in the background
        // now, so the first recording or sentence doesn't wait for it.
        if transcriptionProviderChoice == .onDeviceModel {
            OnDeviceVoiceModelLayers.shared.prepareActiveModel(kind: .speechToText)
        }
        if speechOutputMode == .onDeviceModel {
            OnDeviceVoiceModelLayers.shared.prepareActiveModel(kind: .textToSpeech)
        }
        if hasCompletedOnboarding && !Self.isRunningUnitTests {
            prepareAppleSpeechRecognitionModelIfChosen()
        }
        refreshAllPermissions()
        print("🔑 elfhub start — accessibility: \(hasAccessibilityPermission), screen: \(hasScreenRecordingPermission), mic: \(hasMicrophonePermission), screenContent: \(hasScreenContentPermission), onboarded: \(hasCompletedOnboarding)")
        startPermissionPolling()
        bindVoiceStateObservation()
        bindHandsFreeSession()
        bindAudioPowerLevel()
        bindShortcutTransitions()
        wireScreenActionCoordinator()
        wireEffectApprovalGate()
        bindEscapeStop()
        screenMarkPageTracker.start()
        screenMarkAnchorTracker.start()
        bindSpendLimitNotices()
        bindLanguageModelSwitchNoticeActions()
        // A lesson replay the user asked for brings the main window forward
        // when no chat window is on screen; never in the test host.
        if !Self.isRunningUnitTests {
            textChatViewModel.lessonReplayWindowPresenter = self
            // The running summary is a background request: never from the test host.
            textChatViewModel.onReplyCompletedInStream = { [weak self] streamIdentifier in
                Task { @MainActor [weak self] in
                    await self?.elfStreamSummarizer.foldIfNeeded(elfIdentifier: streamIdentifier)
                }
            }
        }
        // Unit tests run inside the app: never pick up (and run, or fail)
        // the user's real background tasks there.
        if !Self.isRunningUnitTests {
            if let userNotificationCenterPoster = notificationPoster as? UserNotificationCenterPoster {
                userNotificationCenterPoster.onOpen = { [weak self] route in self?.openNotificationRoute(route) }
                userNotificationCenterPoster.startHandlingClicks()
            }
            // At launch no import is in progress yet, so any staging folder
            // left in Imports/ is from one that never finished.
            Task.detached(priority: .utility) { ElfImporter.removeLeftoverStagingFolders() }
            // Likewise a lesson's audio work folder left by a quit mid-keep.
            Task.detached(priority: .utility) { SavedLessonAudioCompressor.removeLeftoverWorkFolders() }
            elfTaskScheduler.onTaskFinished = { [weak self] finishedTask in
                self?.reportBackgroundTask(finishedTask)
                self?.elfScheduleRunner.noteTaskFinished(finishedTask)
                // Repairs a background task asked for start once it's done.
                self?.kitRepairQueue.startWaitingRepairs()
            }
            elfTaskScheduler.onTaskNeedsInput = { [weak self] askingTask in self?.reportBackgroundTask(askingTask) }
            elfTaskScheduler.onTaskRunFailedWithError = { [weak self] error in
                self?.errorReportPresenter.offerReport(for: error, origin: .backgroundTask)
            }
            elfTaskScheduler.loadTasksAndResumeInterruptedOnes()
            // After the tasks load, so a run requeued at launch counts as active.
            elfScheduleRunner.start()
            mainElfMemoryKeeper.start()
            elfMemoryKeepers.start(elfIdentifiers: elfManager.elfs.map(\.id))
            elfMemoryKeepersRosterCancellable = elfManager.$elfs.sink { [weak self] rosterElfs in
                self?.elfMemoryKeepers.keepUpWithRoster(elfIdentifiers: rosterElfs.map(\.id))
            }
            // The socket the browser extension's native messaging host
            // connects to (never the test host's: it would take the real one).
            do {
                try BrowserExtensionBridge.shared.start()
            } catch {
                print("⚠️ elfhub: the browser extension bridge couldn't start: \(error)")
            }
            // A newer elfhub brings a newer extension: its files replace the ones on disk now, so that
            // "reload the extension" (the user's button, or an Elf's chrome/reload-extension) loads the
            // version this app expects. Nothing is written when it was never set up. Off the main thread.
            Task.detached(priority: .utility) {
                do {
                    try BrowserExtensionSetup().refreshIfAlreadySetUp()
                } catch {
                    print("⚠️ elfhub: the browser extension's files couldn't be refreshed: \(error)")
                }
            }
            // The built-in kits, written (or refreshed) into the Kits folder,
            // and the socket their screen steps reach elfhub through.
            do {
                try kitLibrary.installBuiltInKits(BuiltInKits.all)
            } catch {
                print("⚠️ elfhub: the built-in kits couldn't be installed: \(error)")
            }
            do {
                try KitActServer.shared.start()
            } catch {
                print("⚠️ elfhub: the kit step service couldn't start: \(error)")
            }
            // Official kits added and updated once a day (a while after launch).
            kitRegistryUpdater?.start()
        }
        // .elf files opened before elfhub finished starting.
        isReadyForElfImports = true
        showNextElfImportIfReady()
        showNextKitImportIfReady()
        // …and an elfhub:// link that launched it.
        if let queuedElfhubLinkURL {
            self.queuedElfhubLinkURL = nil
            openElfhubLink(queuedElfhubLinkURL)
        }
        notepadPanelManager.startListening(to: companionEventBus)
        screenCardPanelManager.startListening(to: companionEventBus)
        errorReportPresenter.currentSetupDescription = { [weak self] in
            guard let self else { return (nil, nil) }
            let activeConfiguration = providerConfigurationStore.activeConfiguration
            let modelDescription = activeConfiguration.map { configuration in
                (configuration.presetIdentifier ?? "custom") + (configuration.model.isEmpty ? "" : " · " + configuration.model)
            }
            let screenActionsDescription: String
            if screenActionCoordinator.isActionModeEnabled {
                switch screenActionCoordinator.executionMode {
                case .confirmEachAction: screenActionsDescription = "on (Ask first)"
                case .autoFire: screenActionsDescription = "on (Auto)"
                case .allowEverythingWithoutAsking: screenActionsDescription = "on (Allow all)"
                }
            } else {
                screenActionsDescription = "off"
            }
            return (modelDescription, screenActionsDescription)
        }
        // The test host never puts windows over the user's screen.
        if !Self.isRunningUnitTests {
            screenActionApprovalPanelManager.startShowingApprovals()
            mouseHandOffCardManager.startShowingCards()
        }
        bindProviderConfigurationStore()
        // OpenAI retires its older transcription models on 26 Feb 2027: a
        // saved one moves to gpt-transcribe before the provider is made
        // (never in the test host, which must not touch the user's settings).
        if !Self.isRunningUnitTests {
            WhisperTranscriptionSettings.migrateRetiredOpenAIModelIfNeeded()
        }
        applyTranscriptionProviderChoice()
        // Asks the local Ollama server for its version and models, so the test
        // host (which never touches network services) skips it.
        if !Self.isRunningUnitTests {
            Task {
                await onDeviceModelAssistant.refresh()
            }
        }

        // If permissions were revoked (e.g. signing change), the overlay stays
        // unmounted and the panel shows the permissions UI instead.
        updateOverlayMounting()
    }

    /// Keeps the overlay windows mounted exactly while elfhub is usable:
    /// onboarded and holding the permissions the active input modes need.
    /// The overlay draws nothing until there's guidance to show, so being
    /// mounted is invisible to the user.
    private func updateOverlayMounting() {
        let shouldMountOverlay = hasCompletedOnboarding && hasPermissionsRequiredForActiveModes
        if shouldMountOverlay {
            overlayWindowManager.mountOverlay(overlayModel: screenGuidanceOverlayModel)
        } else if overlayWindowManager.isOverlayMounted {
            if let handsFreeEnding = Self.handsFreeEndingForOverlay(shouldMountOverlay: shouldMountOverlay, isOverlayMounted: true) {
                handsFreeSession.end(handsFreeEnding)
            }
            overlayWindowManager.unmountOverlay()
        }
    }

    /// Pure: without the overlay there's no pill to show hands-free on, so
    /// unmounting it ends the mode.
    static func handsFreeEndingForOverlay(shouldMountOverlay: Bool, isOverlayMounted: Bool) -> HandsFreeEndReason? {
        !shouldMountOverlay && isOverlayMounted ? .indicatorUnavailable : nil
    }

    /// Mirrors the model store into this object so views observing only the
    /// manager (readiness, status) update when a model is added or switched.
    private func bindProviderConfigurationStore() {
        providerConfigurationStoreCancellable = providerConfigurationStore.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
        // The transcription backend holds its key, so it's rebuilt after an
        // account changes — on the next turn of the run loop, once the
        // store has the new value (objectWillChange fires before it does).
        serviceAccountStoreCancellable = ServiceAccountStore.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.applyTranscriptionProviderChoice()
            }
    }

    /// Finishes onboarding: mounts the overlay, then either starts the guided
    /// tutorial (the default) or shows a short getting-started hint.
    func completeOnboarding(startTutorial: Bool) {
        NotificationCenter.default.post(name: .dismissCompanionPanel, object: nil)

        // Mark onboarding as completed so setup won't appear again. Naming
        // the elf was part of it, so the one-time naming card never shows.
        hasCompletedOnboarding = true
        ElfNamingPrompt.markOffered()
        if isOnboardingDeveloperPreviewRunning {
            // Finish in Developer mode's preview: onboarding is really done,
            // and What's new's records stay as the developer set them.
            OnboardingDeveloperPreview(userDefaults: .standard).forgetAfterFinish()
            isOnboardingDeveloperPreviewRunning = false
        } else {
            // Onboarding showed this release as it is, so its What's new would
            // only repeat it: a new install never sees it, and one waiting since
            // launch (onboarding redone) doesn't show either (WhatsNew.swift).
            whatsNewPresenter.noteOnboardingCompleted(currentVersion: Self.whatsNewCurrentVersion)
        }
        objectWillChange.send()

        updateOverlayMounting()
        if startTutorial {
            startGuidedTutorial()
        } else {
            showGettingStartedHint()
        }
    }

    /// The version What's new works from: this app's own, or for an Xcode
    /// build (0.0.0) the newest release in the catalog.
    static var whatsNewCurrentVersion: String {
        WhatsNewPresentationPolicy.effectiveCurrentVersion(
            bundleShortVersion: AppVersion.currentBundleVersionText,
            catalog: WhatsNewCatalog.releases
        )
    }

    /// Shows every onboarding screen again from the welcome, as a new user
    /// sees them, for testing setup. Nothing is reset: each step reads the
    /// current settings (the main Elf's name and description, the models,
    /// voices, shortcut, permissions and data choices), so it opens filled in,
    /// and Finish marks onboarding done again. The overlay is unmounted
    /// meanwhile, as it is before a first setup.
    func redoOnboarding() {
        guidedTutorialController.leaveTour()
        UserDefaults.standard.removeObject(forKey: OnboardingPane.resumeStepDefaultsKey)
        hasCompletedOnboarding = false
        objectWillChange.send()
        updateOverlayMounting()
        // Where Finish lands (the tutorial opens its own page instead).
        showMainWindow(section: .chat)
    }

    /// Starts the tour from its introduction (a tour that was left is
    /// forgotten) and shows its page.
    func startGuidedTutorial() {
        guidedTutorialController.start()
        showMainWindow(section: .tutorial)
    }

    /// Picks a tour that was left up where it was.
    func resumeGuidedTutorial() {
        guidedTutorialController.resume()
        showMainWindow(section: .tutorial)
    }

    /// What the tour's demos need, read each time it asks. The spend limits
    /// are checked quietly: the demo says so, and the request itself would
    /// still pass `SpendLimitGate` (which tells the user) when it's sent.
    func guidedTourSetupFacts() -> GuidedTourSetupFacts {
        let toolUsingSelection = providerConfigurationStore.selection(preferredConfigurationIdentifier: nil, requirement: .callsTools)
        let toolUsingModel = toolUsingSelection?.answering.flatMap { answeringConfiguration in
            answeringConfiguration.supportsToolCalling ? answeringConfiguration : nil
        }
        // Asking about the screen needs only a model that sees: one without
        // tools points with tags.
        let answeringModel = providerConfigurationStore.selection(preferredConfigurationIdentifier: nil, requirement: .answersTurn)?.answering
        // The step is done by the screen agent's model: the one chosen for
        // screen work, else the Elf's own when it can act.
        let screenWorkModel = toolUsingModel.flatMap { toolUsingModel in
            providerConfigurationStore.primaryConfiguration(preferredConfigurationIdentifier: nil).flatMap { primaryConfiguration in
                providerConfigurationStore.screenAgentConfiguration(
                    elfTurnConfiguration: toolUsingModel,
                    elfPrimaryConfiguration: primaryConfiguration
                )
            }
        }
        var languageModelSpendLimitStop: String?
        if case .stopped(let spendLimitReachedError) = toolUsingSelection?.answeringSpendLimitCheck {
            languageModelSpendLimitStop = spendLimitReachedError.localizedDescription
        }
        var speechToTextSpendLimitStop: String?
        if let speechToTextProviderIdentity = SpeechLayerUsageIdentity.speechToText(
            transcriptionProviderChoice,
            whisperBaseURL: WhisperTranscriptionSettings.baseURL
        ), case .stopped(let spendLimitReachedError) = SpendLimitGate.shared.check(speechToTextProviderIdentity, raisingNotices: false) {
            speechToTextSpendLimitStop = spendLimitReachedError.localizedDescription
        }
        return GuidedTourSetupFacts(
            hasLanguageModel: isLanguageModelReady,
            languageModelCallsTools: toolUsingModel != nil,
            languageModelSeesScreen: answeringModel?.supportsVision ?? false,
            screenWorkModelCanAct: screenWorkModel != nil,
            hasScreenRecordingPermission: hasScreenRecordingPermission,
            isActionModeOn: screenActionCoordinator.isActionModeEnabled,
            hasAccessibilityPermission: hasAccessibilityPermission,
            isVoiceInputOn: interactionInputMode.isVoiceInputEnabled,
            hasMicrophonePermission: hasMicrophonePermission,
            speechToTextProblem: buddyDictationManager.transcriptionProviderUnavailableExplanation,
            isDictateKeySet: focusedFieldDictationController.dictationShortcutOption != nil,
            languageModelSpendLimitStop: languageModelSpendLimitStop,
            speechToTextSpendLimitStop: speechToTextSpendLimitStop
        )
    }

    /// Leaving the tour stops only what the tour's chat started
    /// (`GuidedTourWorkStopper`): its reply, that turn's screen work and
    /// cards, and the tasks the tour saw it start. A reply it stopped also
    /// loses its voice and its pointer and marks, as Esc's would.
    private func stopTheToursWork(tourConversationIdentifier: UUID, tourTaskIdentifiers: [UUID]) {
        let guidedTourWorkStopper = GuidedTourWorkStopper(
            screenActionCoordinator: screenActionCoordinator,
            textChatViewModel: textChatViewModel,
            elfTaskScheduler: elfTaskScheduler,
            stopSpokenTurn: { [weak self] conversationIdentifier in
                self?.stopSpokenTurn(inConversationWithIdentifier: conversationIdentifier) ?? false
            }
        )
        let stoppedTheToursReply = guidedTourWorkStopper.stopTheToursWork(
            tourConversationIdentifier: tourConversationIdentifier,
            tourTaskIdentifiers: tourTaskIdentifiers
        )
        guard stoppedTheToursReply else { return }
        let wasSpeaking = streamingSpeechPlayer.isSpeaking
        stopSpeech()
        voiceState = .idle
        if wasSpeaking {
            companionEventBus.emit(.speechFinished)
        }
        companionEventBus.emit(.turnFinished)
        companionEventBus.emit(.allGuidanceDismissed)
    }

    /// Cancels the spoken turn in flight when its question went into that
    /// chat (its task saves the reply as interrupted). True when one was.
    private func stopSpokenTurn(inConversationWithIdentifier conversationIdentifier: UUID) -> Bool {
        guard inFlightResponseIdentifier != nil,
              inFlightSpokenTurnConversationIdentifier == conversationIdentifier else { return false }
        currentResponseTask?.cancel()
        return true
    }

    /// Back to the chat that was open before the tour, once the stopped reply
    /// has saved itself (a chat can't be switched while one streams), while
    /// the tour's chat is still on screen. A new tour cancels it.
    private func reopenConversationAfterTheTour(_ conversationIdentifier: UUID?, tourConversationIdentifier: UUID?) {
        pendingTourReopenTask?.cancel()
        pendingTourReopenTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.textChatViewModel.returnFromTheTourConversation(tourConversationIdentifier, to: conversationIdentifier)
        }
    }

    private func showGettingStartedHint() {
        let hintText = interactionInputMode.isVoiceInputEnabled
            ? String(localized: "Hold \(BuddyPushToTalkShortcut.pushToTalkDisplayText) and ask me anything about your screen.",
                comment: "Status pill hint after setup when voice input is on.")
            : String(localized: "Open chat from the menu bar and ask me anything about your screen.",
                comment: "Status pill hint after setup when only text input is on.")
        companionEventBus.emit(.hintRequested(hintText))
    }

    /// Whether Esc should be watched: only while there is something to stop —
    /// guidance on screen, a voice turn listening / thinking / talking, a
    /// typed reply streaming, or a card on screen that Esc would close.
    /// When idle, no tap runs at all.
    static func shouldListenForEscape(
        hasVisibleGuidance: Bool,
        voiceState: CompanionVoiceState,
        isChatReplyStreaming: Bool,
        isComputerUseRunActive: Bool = false,
        isDictationTakeActive: Bool = false,
        hasScreenCards: Bool = false
    ) -> Bool {
        hasVisibleGuidance || voiceState != .idle || isChatReplyStreaming || isComputerUseRunActive || isDictationTakeActive
            || hasScreenCards
    }

    /// What Esc does now.
    enum EscapeResponse: Equatable {
        /// Something is going on: Esc stops it all (`stopEverythingOnEscape`).
        case stopEverything
        /// Cards on screen are the only reason Esc is watched: Esc closes
        /// them (but a checklist the user is ticking) and nothing else.
        case closeScreenCardsOnly
        case nothing
    }

    /// `hasScreenCardsEscapeCloses`: a card on screen that Esc would close.
    static func escapeResponse(
        hasVisibleGuidance: Bool,
        voiceState: CompanionVoiceState,
        isChatReplyStreaming: Bool,
        isComputerUseRunActive: Bool = false,
        isDictationTakeActive: Bool = false,
        hasScreenCardsEscapeCloses: Bool
    ) -> EscapeResponse {
        let hasSomethingElseToStop = shouldListenForEscape(
            hasVisibleGuidance: hasVisibleGuidance,
            voiceState: voiceState,
            isChatReplyStreaming: isChatReplyStreaming,
            isComputerUseRunActive: isComputerUseRunActive,
            isDictationTakeActive: isDictationTakeActive,
            hasScreenCards: false
        )
        if hasSomethingElseToStop { return .stopEverything }
        return hasScreenCardsEscapeCloses ? .closeScreenCardsOnly : .nothing
    }

    /// The listen-only Esc tap fired: stop everything, or, when cards on
    /// screen were all there was, close just the cards.
    private func respondToEscapePress() {
        let hasVisibleGuidance = screenGuidanceOverlayModel.activePointer != nil
            || !screenGuidanceOverlayModel.activeAnnotations.isEmpty
            || !screenGuidanceOverlayModel.activeUserInkStrokes.isEmpty
        let escapeResponse = Self.escapeResponse(
            hasVisibleGuidance: hasVisibleGuidance,
            voiceState: voiceState,
            isChatReplyStreaming: textChatViewModel.isResponding,
            isComputerUseRunActive: screenActionCoordinator.isComputerUseRunActive,
            isDictationTakeActive: focusedFieldDictationController.isTakeActive,
            hasScreenCardsEscapeCloses: screenCardPanelManager.screenCardsController.cardStack.hasCardsEscapeCloses
        )
        switch escapeResponse {
        case .stopEverything:
            stopEverythingOnEscape()
        case .closeScreenCardsOnly:
            companionEventBus.emit(.screenCardsDismissedOnEscape)
        case .nothing:
            break
        }
    }

    /// While elfhub is busy or showing guidance, Esc stops everything (see
    /// `stopEverythingOnEscape`). The tap is listen-only here, so the user's
    /// app still receives the Esc as well. While elfhub is acting,
    /// `ScreenActionCoordinator` runs its own tap that swallows Esc.
    private func bindEscapeStop() {
        escapeStopMonitor.onEscapePressed = { [weak self] in
            self?.respondToEscapePress()
        }
        screenActionCoordinator.onEscapePressedWhileActing = { [weak self] in
            self?.stopEverythingOnEscape()
        }
        // Saying "stop" during a run does what Esc does. The microphone is
        // on only while a run is on the screen (and only if switched on).
        spokenStopListener.onStopHeard = { [weak self] in
            guard let self else { return }
            // Asked before stopping: the run is still on, so "stopped." is a
            // spoken update like the run's others, left unsaid when they're off.
            let silencesSpokenUpdates = self.screenActionCoordinator.silencesSpokenUpdatesNow
            self.stopEverythingOnEscape()
            if !silencesSpokenUpdates {
                self.speakResponse("stopped.")
            }
        }
        spokenStopListener.isElfhubSpeaking = { [weak self] in
            self?.streamingSpeechPlayer.isSpeaking ?? false
        }
        // Checked again whenever a run starts or ends, push-to-talk starts
        // or finishes (answering a card mid-run), or the setting or input
        // mode changes — so listening comes back after a spoken "yes".
        let dictationActivityPublisher = buddyDictationManager.$isPreparingToRecord
            .combineLatest(buddyDictationManager.$isRecordingFromKeyboardShortcut, buddyDictationManager.$isRecordingFromMicrophoneButton, buddyDictationManager.$isFinalizingTranscript)
            .map { _ in () }
        let settingChangePublisher = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).map { _ in () }
        spokenStopListeningCancellable = screenActionCoordinator.$isComputerUseRunActive.map { _ in () }
            .merge(with: dictationActivityPublisher, settingChangePublisher, $interactionInputMode.map { _ in () }.eraseToAnyPublisher())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshSpokenStopListening() }
        userScreenInkRecorder.onStrokesChanged = { [weak self] userInkStrokes in
            self?.companionEventBus.emit(.userInkChanged(userInkStrokes))
        }
        let hasVisibleGuidancePublisher = screenGuidanceOverlayModel.$activePointer
            .combineLatest(screenGuidanceOverlayModel.$activeAnnotations, screenGuidanceOverlayModel.$activeUserInkStrokes)
            .map { activePointer, activeAnnotations, activeUserInkStrokes in
                activePointer != nil || !activeAnnotations.isEmpty || !activeUserInkStrokes.isEmpty
            }
            .combineLatest(screenCardPanelManager.screenCardsController.$cardStack.map(\.hasCardsEscapeCloses))
        // A multi-step run keeps Esc watched between steps too, while the
        // model thinks and nothing is speaking or pointing.
        escapeStopActivationCancellable = hasVisibleGuidancePublisher
            .combineLatest(
                $voiceState,
                textChatViewModel.$isResponding,
                screenActionCoordinator.$isComputerUseRunActive.combineLatest(focusedFieldDictationController.$isTakeActive)
            )
            .map { guidanceAndCards, voiceState, isChatReplyStreaming, runAndDictationActivity in
                let (hasVisibleGuidance, hasScreenCards) = guidanceAndCards
                let (isComputerUseRunActive, isDictationTakeActive) = runAndDictationActivity
                return Self.shouldListenForEscape(
                    hasVisibleGuidance: hasVisibleGuidance,
                    voiceState: voiceState,
                    isChatReplyStreaming: isChatReplyStreaming,
                    isComputerUseRunActive: isComputerUseRunActive,
                    isDictationTakeActive: isDictationTakeActive,
                    hasScreenCards: hasScreenCards
                )
            }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] shouldListenForEscape in
                guard let self else { return }
                if shouldListenForEscape && self.hasAccessibilityPermission {
                    self.escapeStopMonitor.start(mode: .watchEscapeWithoutConsuming)
                } else {
                    self.escapeStopMonitor.stop()
                }
            }
        bindGuidedTourEscapeFacts(hasVisibleGuidanceAndScreenCards: hasVisibleGuidancePublisher.eraseToAnyPublisher())
    }

    /// Keeps `guidedTourEscapeFacts` current from everything Esc stops or closes.
    private func bindGuidedTourEscapeFacts(hasVisibleGuidanceAndScreenCards: AnyPublisher<(Bool, Bool), Never>) {
        let screenWorkPublisher = screenActionCoordinator.$isComputerUseRunActive
            .combineLatest(screenActionCoordinator.$isRunningActions)
            .map { isComputerUseRunActive, isRunningActions in isComputerUseRunActive || isRunningActions }
        let waitingCardPublisher = screenActionCoordinator.$pendingConsent.map { $0 != nil }
            .combineLatest(
                screenActionCoordinator.$pendingMouseHandOff.map { $0 != nil },
                effectApprovalGate.$waitingCards.map { !$0.isEmpty }
            )
            .map { hasConsentCard, hasMouseCard, hasApprovalCard in hasConsentCard || hasMouseCard || hasApprovalCard }
        guidedTourEscapeFactsCancellable = hasVisibleGuidanceAndScreenCards
            .combineLatest($voiceState, textChatViewModel.$isResponding, focusedFieldDictationController.$isTakeActive)
            .combineLatest(screenWorkPublisher, waitingCardPublisher)
            .map { guidanceVoiceReplyAndTake, isScreenAgentRunning, hasWaitingCard in
                let (guidanceAndScreenCards, voiceState, isTypedReplyStreaming, isDictateTakeActive) = guidanceVoiceReplyAndTake
                let (hasVisibleGuidance, hasScreenCardsEscapeCloses) = guidanceAndScreenCards
                return GuidedTourEscapeFacts(
                    isReplyStreaming: isTypedReplyStreaming || voiceState == .processing || voiceState == .responding,
                    hasGuidanceOnScreen: hasVisibleGuidance,
                    isTakeRecording: isDictateTakeActive || voiceState == .listening,
                    isCardWaiting: hasWaitingCard || hasScreenCardsEscapeCloses,
                    isScreenAgentRunning: isScreenAgentRunning
                )
            }
            .removeDuplicates()
            .sink { [weak self] guidedTourEscapeFacts in
                self?.guidedTourEscapeFacts = guidedTourEscapeFacts
            }
    }

    /// Listens for "stop" only while a run is on the screen, the setting and
    /// voice input are on, and push-to-talk isn't using the microphone.
    private func refreshSpokenStopListening() {
        let shouldListen = screenActionCoordinator.isComputerUseRunActive
            && SpokenStopListener.isEnabled
            && interactionInputMode.isVoiceInputEnabled
            && !buddyDictationManager.isDictationInProgress
        if shouldListen && !spokenStopListener.isListening {
            spokenStopListener.startListeningForRun()
        } else if !shouldListen && spokenStopListener.isListening {
            spokenStopListener.stopListening()
        }
    }

    /// Esc stops whatever elfhub is doing: a push-to-talk recording (nothing
    /// is sent), a reply that is still thinking or streaming (voice or typed —
    /// the partial reply is saved in chat), speech, and the pointer and marks.
    /// Running screen actions are stopped by `ScreenActionCoordinator`'s own
    /// Esc tap.
    private func stopEverythingOnEscape() {
        // Esc hands the screen back to the main elf.
        if elfScreenHolder.returnToMainElf() {
            companionEventBus.emit(.screenHolderChanged(elfName: nil))
        }
        // Recording: drop it without sending. The key release that follows
        // does nothing, because the dictation session is already gone.
        pendingKeyboardShortcutStartTask?.cancel()
        pendingKeyboardShortcutStartTask = nil
        // A Dictate take is thrown away, and typing it stops.
        focusedFieldDictationController.cancelTakeOnEscape()
        heldVoiceScreenCapture.drop()
        if userScreenInkRecorder.isRecording {
            userScreenInkRecorder.stopRecording()
            companionEventBus.emit(.userInkFinished)
        }
        pendingUserInkStrokes = []
        if buddyDictationManager.isDictationInProgress {
            buddyDictationManager.cancelCurrentDictation(preserveDraftText: false)
        }

        // A run on the screen (a background task's too) stops before its
        // next step; the task itself carries on without the screen.
        screenActionCoordinator.stopComputerUseRuns()

        // Replies: cancelling saves what streamed so far as an interrupted reply.
        currentResponseTask?.cancel()
        textChatViewModel.stopCurrentReply()

        // Speech, then the status pill and everything on screen. A cancelled
        // turn never reports itself finished, so finish it here.
        let wasSpeaking = streamingSpeechPlayer.isSpeaking
        stopSpeech()
        voiceState = .idle
        if wasSpeaking {
            companionEventBus.emit(.speechFinished)
        }
        companionEventBus.emit(.turnFinished)
        companionEventBus.emit(.allGuidanceDismissed)
    }

    func stop() {
        handsFreeSession.end(.turnedOffByUser)
        globalPushToTalkShortcutMonitor.stop()
        focusedFieldDictationController.cancelTake()
        userScreenInkRecorder.stopRecording()
        buddyDictationManager.cancelCurrentDictation()
        overlayWindowManager.unmountOverlay()
        notepadPanelManager.closeNotepad()
        screenCardPanelManager.closeAllCards()
        escapeStopMonitor.stop()
        screenActionCoordinator.stopRunningActions(spokenReason: nil)
        BrowserExtensionBridge.shared.stop()
        KitActServer.shared.stop()
        // The unit-test host never starts the runner, so it never builds it here.
        if !Self.isRunningUnitTests { elfScheduleRunner.stop() }

        currentResponseTask?.cancel()
        currentResponseTask = nil
        shortcutTransitionCancellable?.cancel()
        dictationShortcutEventCancellable?.cancel()
        voiceStateCancellable?.cancel()
        dictationErrorCancellable?.cancel()
        audioPowerCancellable?.cancel()
        escapeStopActivationCancellable?.cancel()
        accessibilityCheckTimer?.invalidate()
        accessibilityCheckTimer = nil
    }

    func refreshAllPermissions() {
        let previouslyHadAccessibility = hasAccessibilityPermission
        let previouslyHadScreenRecording = hasScreenRecordingPermission
        let previouslyHadMicrophone = hasMicrophonePermission

        // This runs every 1.5 s. Each assignment to a @Published value
        // redraws every view watching the manager (the whole main window),
        // so a value is only assigned when it actually changed.
        let currentlyHasAccessibility = WindowPositionManager.hasAccessibilityPermission()
        if currentlyHasAccessibility != hasAccessibilityPermission {
            hasAccessibilityPermission = currentlyHasAccessibility
        }

        // Push-to-talk only runs while voice input is enabled AND accessibility
        // is granted — text-only mode removes the event tap entirely.
        updatePushToTalkMonitorActivation()

        let currentlyHasScreenRecording = WindowPositionManager.hasScreenRecordingPermission()
        if currentlyHasScreenRecording != hasScreenRecordingPermission {
            hasScreenRecordingPermission = currentlyHasScreenRecording
        }

        let currentlyHasMicrophone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        if currentlyHasMicrophone != hasMicrophonePermission {
            hasMicrophonePermission = currentlyHasMicrophone
        }

        if previouslyHadAccessibility != hasAccessibilityPermission
            || previouslyHadScreenRecording != hasScreenRecordingPermission
            || previouslyHadMicrophone != hasMicrophonePermission {
            companionLogger.info("Permissions changed — accessibility: \(self.hasAccessibilityPermission, privacy: .public), screen: \(self.hasScreenRecordingPermission, privacy: .public), mic: \(self.hasMicrophonePermission, privacy: .public)")
        }

        // Screen content permission is persisted — once the user has approved the
        // SCShareableContent picker, we don't need to re-check it.
        if !hasScreenContentPermission, UserDefaults.standard.bool(forKey: "hasScreenContentPermission") {
            hasScreenContentPermission = true
        }

        // Mount/unmount follows permissions live (e.g. granted after
        // onboarding, or revoked while running).
        updateOverlayMounting()
    }

    /// Triggers the macOS screen content picker by performing a dummy
    /// screenshot capture. Once the user approves, we persist the grant
    /// so they're never asked again during onboarding.
    @Published private(set) var isRequestingScreenContent = false

    func requestScreenContentPermission() {
        guard !isRequestingScreenContent else { return }
        isRequestingScreenContent = true
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first else {
                    await MainActor.run { isRequestingScreenContent = false }
                    return
                }
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let config = SCStreamConfiguration()
                config.width = 320
                config.height = 240
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                // Verify the capture actually returned real content — a 0x0 or
                // fully-empty image means the user denied the prompt.
                let didCapture = image.width > 0 && image.height > 0
                print("🔑 Screen content capture result — width: \(image.width), height: \(image.height), didCapture: \(didCapture)")
                await MainActor.run {
                    isRequestingScreenContent = false
                    guard didCapture else { return }
                    hasScreenContentPermission = true
                    UserDefaults.standard.set(true, forKey: "hasScreenContentPermission")

                    updateOverlayMounting()
                }
            } catch {
                print("⚠️ Screen content permission request failed: \(error)")
                await MainActor.run { isRequestingScreenContent = false }
            }
        }
    }

    // MARK: - Private

    /// Polls all permissions frequently so the UI updates live after the
    /// user grants them in System Settings. Screen Recording is the exception —
    /// macOS requires an app restart for that one to take effect.
    private func startPermissionPolling() {
        accessibilityCheckTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAllPermissions()
            }
        }
    }

    private func bindAudioPowerLevel() {
        audioPowerCancellable = buddyDictationManager.$currentAudioPowerLevel
            .receive(on: DispatchQueue.main)
            .sink { [weak self] powerLevel in
                self?.audioPowerLevelSubject.send(powerLevel)
            }
    }

    private func bindVoiceStateObservation() {
        // Push-to-talk that can't start or can't transcribe says why in the
        // pill, with the failed sound, instead of silently doing nothing. A
        // denied permission also opens its page in System Settings.
        dictationErrorCancellable = buddyDictationManager.$lastErrorMessage
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] dictationErrorMessage in
                guard let self else { return }
                self.companionEventBus.emit(.hintRequested(dictationErrorMessage))
                CompanionEarcon.failed.play()
                if self.buddyDictationManager.currentPermissionProblem != nil {
                    self.buddyDictationManager.openRelevantPrivacySettings()
                }
            }
        // A hands-free sentence listens and transcribes like push-to-talk.
        let isRecordingAnElfTurnPublisher = buddyDictationManager.$isRecordingFromKeyboardShortcut
            .combineLatest(buddyDictationManager.$isRecordingForHandsFree)
            .map { isRecordingFromKeyboardShortcut, isRecordingForHandsFree in
                isRecordingFromKeyboardShortcut || isRecordingForHandsFree
            }
        voiceStateCancellable = isRecordingAnElfTurnPublisher
            .combineLatest(
                buddyDictationManager.$isFinalizingTranscript,
                buddyDictationManager.$isPreparingToRecord
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isRecording, isFinalizing, isPreparing in
                guard let self else { return }
                // A Dictate take types into a field; it's no turn, so the
                // Elf's voice state, pill and held screenshot stay as they are.
                guard self.buddyDictationManager.currentTakePurpose == .elfTurn else { return }
                // Dictation ended without a transcript (nothing said, a quick
                // tap, an error): the key-up screenshot belongs to no turn. A
                // transcript takes it before this arrives (this is delivered
                // later on the main queue), and the live state is read, since
                // the values here can be a stale gap between recording and
                // finalizing.
                self.heldVoiceScreenCapture.dropIfNoTurnTookIt(
                    dictationIsInProgress: self.buddyDictationManager.isDictationInProgress
                )
                // The same for a take that spoke to the running screen agent:
                // with no transcript, its hold on the run ends now.
                self.releaseTheRunsHoldIfTheTakeEndedWithoutWords()
                // Don't override .responding — the AI response pipeline
                // manages that state directly until streaming finishes.
                guard self.voiceState != .responding else { return }

                if isFinalizing {
                    self.voiceState = .processing
                    // Until the words are in (a long upload can take a while)
                    // the pill says so; the turn's own start says "thinking".
                    if self.buddyDictationManager.isFinalizingTranscript {
                        self.companionEventBus.emit(.transcribingStarted)
                    }
                } else if isRecording {
                    self.voiceState = .listening
                } else if isPreparing {
                    self.voiceState = .processing
                } else {
                    self.voiceState = .idle
                    // If the user pressed and released the hotkey without
                    // saying anything, no response task runs — finish the turn
                    // here so the status pill doesn't get stuck on "listening".
                    // Only when no response is in flight, otherwise the brief
                    // idle gap between recording and processing would end it early.
                    if self.inFlightResponseIdentifier == nil {
                        self.companionEventBus.emit(.turnFinished)
                    }
                }
            }
    }

    private func bindShortcutTransitions() {
        shortcutTransitionCancellable = globalPushToTalkShortcutMonitor
            .shortcutTransitionPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] transition in
                self?.handleShortcutTransition(transition)
            }
        dictationShortcutEventCancellable = globalPushToTalkShortcutMonitor
            .dictationShortcutEventPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] dictationKeyEvent in
                guard let self else { return }
                // Like push-to-talk: a tap left over from voice mode never
                // starts a take in text-only mode.
                guard self.interactionInputMode.isVoiceInputEnabled || dictationKeyEvent != .pressed else { return }
                self.focusedFieldDictationController.handle(dictationKeyEvent)
            }
        wireFocusedFieldDictationController()
        focusedFieldDictationController.endCorrectionWatchWhenAComputerUseRunStarts(
            isRunActive: screenActionCoordinator.$isComputerUseRunActive.eraseToAnyPublisher()
        )
    }

    /// What a Dictate take needs from the rest of elfhub: when it may start,
    /// quieting the Elf, and cleanup with the user's model.
    private func wireFocusedFieldDictationController() {
        // Views that read the Dictate key through this manager (the push-to-
        // talk picker, the menu bar panel's instructions) follow it.
        dictationShortcutOptionCancellable = focusedFieldDictationController.$dictationShortcutOption
            .dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
        focusedFieldDictationController.currentPushToTalkShortcutOption = { [weak self] in
            self?.pushToTalkShortcutOption ?? BuddyPushToTalkShortcut.currentShortcutOption
        }
        focusedFieldDictationController.reasonDictationCannotStart = { [weak self] in
            guard let self else { return nil }
            if self.screenActionCoordinator.isComputerUseRunActive {
                return String(localized: "An Elf is using the screen. Dictate when it's done, or press Esc.",
                    comment: "Status pill: dictation refused while an Elf uses the screen.")
            }
            // The same speech-to-text service push-to-talk uses (and, for Scribe v3, the same ElevenLabs account).
            return self.speechToTextSpendLimitCheckForKeyDown().speechToTextRefusalPillText
        }
        focusedFieldDictationController.isElfUsingThePill = { [weak self] in
            guard let self else { return false }
            return self.voiceState != .idle
                || self.streamingSpeechPlayer.isSpeaking
                || self.screenActionCoordinator.isComputerUseRunActive
        }
        focusedFieldDictationController.prepareForTake = { [weak self] in
            guard let self else { return }
            // The microphone would hear the Elf. A reply still being written
            // carries on in its chat; only the voice stops.
            let wasSpeaking = self.streamingSpeechPlayer.isSpeaking
            self.stopSpeech()
            if wasSpeaking {
                self.companionEventBus.emit(.speechFinished)
            }
            self.spokenStopListener.stopListening()
            // The Dictate take needs the microphone hands-free holds.
            self.handsFreeSession.pause()
        }
        // Cleanup goes to the user's own chosen model, or the model on this
        // Mac they picked for it, only when they turned it on; never from the
        // unit-test host.
        focusedFieldDictationController.cleanUpTranscript = { [weak self] rawTranscript, dictationTarget in
            guard let self, !Self.isRunningUnitTests else {
                return DictationCleanupResult(
                    textToInsert: rawTranscript,
                    noteForThePill: String(localized: "No language model to clean up with. Typed as heard.",
                        comment: "Status pill: dictation typed without cleanup, no model available.")
                )
            }
            let runsOnThisMac = self.focusedFieldDictationController.cleanupModelChoice == .modelOnThisMac
            let cleanupConfiguration: ProviderConfiguration?
            if runsOnThisMac {
                cleanupConfiguration = self.focusedFieldDictationController.cleanupOllamaModelName.flatMap {
                    DictationCleanupOnThisMac.providerConfigurationForSavedPick(
                        ollamaModelName: $0,
                        localModelNamesReadThisSession: self.onDeviceModelAssistant.localModelNamesReadThisSession
                    )
                }
            } else {
                cleanupConfiguration = self.providerConfigurationStore.configurationForNextTurn()
            }
            let noCleanupModelResult = DictationCleanupResult(
                textToInsert: rawTranscript,
                noteForThePill: runsOnThisMac
                    ? String(localized: "No model on this Mac picked for cleanup. Typed as heard.",
                        comment: "Status pill: dictation typed without cleanup, no local model picked.")
                    : String(localized: "No language model to clean up with. Typed as heard.",
                        comment: "Status pill: dictation typed without cleanup, no model available.")
            )
            guard let cleanupConfiguration else { return noCleanupModelResult }
            // Checked before the provider is made, so the pill names the limit
            // instead of reading as a failed cleanup. The model on this Mac is free.
            if case .stopped(let spendLimitReachedError) = SpendLimitGate.shared.check(languageModel: cleanupConfiguration) {
                return DictationTranscriptCleaner.resultAtSpendLimit(rawTranscript: rawTranscript, error: spendLimitReachedError)
            }
            guard let cleanupLanguageModelProvider = try? self.providerConfigurationStore.makeProvider(for: cleanupConfiguration) else {
                return noCleanupModelResult
            }
            // Snippet phrases are listed so the model keeps them as said:
            // they're expanded after cleanup (DictationSnippets.swift).
            return await DictationTranscriptCleaner.cleanUp(
                rawTranscript: rawTranscript,
                userWords: TranscriptionVocabularyStore.shared.userWords + DictationSnippetStore.shared.triggers,
                toneCategory: DictationToneCategory.category(for: dictationTarget),
                languageModelProvider: cleanupLanguageModelProvider,
                runsOnThisMac: runsOnThisMac
            )
        }
        focusedFieldDictationController.warmUpCleanupModel = { [weak self] in
            guard let self, !Self.isRunningUnitTests,
                  self.focusedFieldDictationController.cleanupModelChoice == .modelOnThisMac,
                  let ollamaModelName = self.focusedFieldDictationController.cleanupOllamaModelName else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                // The pick is cleared only by this session's list from Ollama on
                // this Mac, so read it now if it hasn't been (or the read failed).
                if self.onDeviceModelAssistant.localModelNamesReadThisSession == nil {
                    await self.onDeviceModelAssistant.refreshInstalledLanguageModels()
                }
                guard DictationCleanupOnThisMac.providerConfigurationForSavedPick(
                    ollamaModelName: ollamaModelName,
                    localModelNamesReadThisSession: self.onDeviceModelAssistant.localModelNamesReadThisSession
                ) != nil else { return }
                DictationCleanupOnThisMac.warmUp(ollamaModelName: ollamaModelName)
            }
        }
    }

    /// Injects the side effects the screen-action coordinator can't own itself:
    /// the live Accessibility check, speaking through TTS, and overlay events
    /// (pointer previews, acting state). Keeps it free of overlay/TTS details.
    /// The approval card's pill line goes through the bus like everything the overlay shows.
    private func wireEffectApprovalGate() {
        effectApprovalGate.emitCompanionEvent = { [weak self] companionEvent in
            self?.companionEventBus.emit(companionEvent)
        }
        // Turning Messages off clears every task's and schedule's "Include Messages" tick.
        macDataServices.onMessagesSwitchedOff = { [weak self] in
            self?.elfTaskScheduler.clearIncludeMessagesTicks()
            self?.elfScheduleRunner.clearIncludeMessagesTicks()
        }
        // Calendar and Reminders changes are carried out only through their cards.
        effectApprovalGate.register(CalendarChangePerformer(dataSource: macDataServices.calendarDataSource, changeLog: macDataServices.changeLog))
        effectApprovalGate.register(ReminderChangePerformer(dataSource: macDataServices.remindersDataSource, changeLog: macDataServices.changeLog))
        effectApprovalGate.register(ConnectorToolCallPerformer(services: connectorServices))
        // A3: a command line, run exactly as its card showed it; a stopped task's command is stopped with it.
        effectApprovalGate.register(RunCommandPerformer(runner: elfCommandRunner))
        // A kit command that asks every run, allowed on its card.
        effectApprovalGate.register(kitCommandRunPerformer)
        elfTaskScheduler.stopEffectBeingCarriedOut = { [weak self] requestIdentifier in
            self?.elfCommandRunner.stop(runIdentifier: requestIdentifier)
            self?.kitCommandRunPerformer.stop(requestIdentifier: requestIdentifier)
        }
        // Asked again just before a command starts: a task stopped meanwhile never runs it.
        elfCommandRunner.isRunStopped = { [weak self] requestIdentifier in
            self?.elfTaskScheduler.isEffectOfAStoppedTask(requestIdentifier: requestIdentifier) ?? false
        }
        // A2: a terminal line before Return (pressed by the screen agent's own
        // step), and a save into a place that runs or unlocks things later.
        effectApprovalGate.registerScreenStepKind(TerminalCommandEffect.self)
        effectApprovalGate.register(ProtectedSavePerformer())
        screenActionCoordinator.askOnTheApprovalCardBeforeAStep = { [weak self] screenStepEffect, toolContext in
            guard let self else { return .stopped }
            guard let toolContext else {
                return .refused(reason: TerminalCommandRules.noApprovalCardReason)
            }
            let request: ElfEffectApprovalRequest
            do {
                request = try screenStepEffect.approvalRequest(context: toolContext)
            } catch {
                return .refused(reason: error.localizedDescription)
            }
            return await self.effectApprovalGate.askBeforeAScreenStep(
                request,
                home: toolContext.elf.home,
                timeoutSeconds: self.screenActionCoordinator.pendingConsentTimeoutSeconds
            )
        }
    }

    private func wireScreenActionCoordinator() {
        screenActionCoordinator.hasAccessibilityPermission = { [weak self] in
            self?.hasAccessibilityPermission ?? false
        }

        screenActionCoordinator.showsMarksWhileActing = {
            ComputerUseFeedbackSettings.showsMarksWhileActing()
        }
        screenActionCoordinator.speaksUpdatesWhileActing = {
            ComputerUseFeedbackSettings.speaksUpdatesWhileActing()
        }
        screenActionCoordinator.speak = { [weak self] textToSpeak in
            self?.speakResponse(textToSpeak)
        }
        screenActionCoordinator.speakWhileStillWanted = { [weak self] textToSpeak, isStillWanted in
            self?.speakResponse(textToSpeak, isStillWanted: isStillWanted)
        }

        screenActionCoordinator.emitCompanionEvent = { [weak self] companionEvent in
            if case .actionsStarted = companionEvent {
                self?.turnLatencyTimeline.mark(.firstScreenAction)
            }
            self?.companionEventBus.emit(companionEvent)
        }
    }

    // MARK: - Screen Action Voice Confirmation

    /// Handles a finalized push-to-talk transcript. If an action is waiting on
    /// consent, the utterance answers that prompt (see SpokenConfirmationParser:
    /// any "no" wins, and a consequential action needs its verb said back);
    /// otherwise it's a new request.
    private func handleFinalTranscript(_ finalTranscript: String, cameFromHandsFree: Bool = false) {
        turnLatencyTimeline.mark(.transcriptReady)
        companionLogger.info("Companion received a transcript of \(finalTranscript.count, privacy: .public) characters: \(finalTranscript, privacy: .private)")
        CompanionEarcon.requestAccepted.play()

        // Said to the running screen agent: appended to its run (or "stop"
        // stops it); a card that's up keeps its own spoken-yes rules below.
        if Self.transcriptGoesToTheScreenAgent(
            takeAddressesTheScreenAgent: currentTakeAddressesTheScreenAgent,
            cameFromHandsFree: cameFromHandsFree
        ) {
            currentTakeAddressesTheScreenAgent = false
            if takeUsersWordsForTheRunningScreenAgent(finalTranscript, from: .spoken) {
                heldVoiceScreenCapture.drop()
                return
            }
        }

        if let pendingConsent = screenActionCoordinator.pendingConsent {
            let spokenConfirmationAnswer = SpokenConfirmationParser.interpret(
                finalTranscript,
                requiredVerbKeywords: pendingConsent.requiredConfirmationVerbKeywords
            )
            switch spokenConfirmationAnswer {
            case .confirmed:
                // An answer to the card starts no turn, so its screenshot isn't kept.
                heldVoiceScreenCapture.drop()
                screenActionCoordinator.confirmPendingActions(approvalProvenance: .userSaidYes)
                return
            case .declined:
                heldVoiceScreenCapture.drop()
                screenActionCoordinator.cancelPendingActions()
                return
            case .needsVerbRestatement:
                heldVoiceScreenCapture.drop()
                screenActionCoordinator.askToRestateConsequentialVerb()
                return
            case .unrelated:
                // Not an answer: drop the pending action silently and treat
                // this as a brand-new request.
                screenActionCoordinator.cancelPendingActions(speakDenial: false)
            }
        }

        // A card whose kind names its own verb (a terminal line's "run") is
        // answered by a spoken yes that says it, or a spoken no (A2).
        // Never by words heard hands-free, which may be the room.
        if !cameFromHandsFree, answerEffectApprovalCardBySpokenVerb(finalTranscript) {
            heldVoiceScreenCapture.drop()
            return
        }

        // Spoken words never answer an approval card (ElfEffectApprovalGate.spokenWordsAnswerNoCard),
        // and they don't start a turn that would drop it: the card waits for a click or typed answer.
        // A hands-free mode must go through this same check.
        if ElfEffectApprovalGate.spokenWordsAnswerNoCard, effectApprovalGate.hasWaitingCard {
            heldVoiceScreenCapture.drop()
            // Kept up (unlike a hint, which fades) until the card is answered.
            companionEventBus.emit(.effectApprovalWaiting(summary: effectApprovalGate.spokenAnswerHint))
            return
        }

        sendTranscriptToClaudeWithScreenshot(transcript: finalTranscript, cameFromHandsFree: cameFromHandsFree)
    }

    /// Push-to-talk words to the cards whose kind names its own verb
    /// (ElfEffectApprovalGate.answerBySpokenWords); a yes without the verb
    /// shows what to say. False when they weren't for such a card.
    func answerEffectApprovalCardBySpokenVerb(_ spokenWords: String) -> Bool {
        switch effectApprovalGate.answerBySpokenWords(spokenWords) {
        case .answered:
            return true
        case let .needsItsVerb(verb):
            companionEventBus.emit(.effectApprovalWaiting(summary: ElfEffectApprovalGate.spokenYesNeedsItsVerbHint(verb: verb)))
            return true
        case .notAnAnswer:
            return false
        }
    }

    // MARK: - The user's words to a running screen agent (ScreenAgentSteering)

    /// Set at a push-to-talk press that spoke to the running screen agent:
    /// its transcript goes to the run, not to a new turn.
    private var currentTakeAddressesTheScreenAgent = false

    /// Whether a take that spoke to the run is over with no words for it:
    /// its dictation ended (nothing heard, an error, a quick tap) and no
    /// transcript took the take (a transcript clears the flag first).
    nonisolated static func takeEndedWithoutWordsForTheRun(takeAddressesTheScreenAgent: Bool, isDictationInProgress: Bool) -> Bool {
        takeAddressesTheScreenAgent && !isDictationInProgress
    }

    /// Pure: whether a transcript goes to the running screen agent through
    /// the press's flag. Only a push-to-talk press sets it; a hands-free
    /// sentence never goes there by it (its words become a turn, which never
    /// answers a card and authorizes nothing).
    static func transcriptGoesToTheScreenAgent(takeAddressesTheScreenAgent: Bool, cameFromHandsFree: Bool) -> Bool {
        takeAddressesTheScreenAgent && !cameFromHandsFree
    }

    /// Pure: whether the flag stays once dictation changed: a take that
    /// ended with no words leaves none behind for later words.
    static func takeStillAddressesTheScreenAgent(takeAddressesTheScreenAgent: Bool, isDictationInProgress: Bool) -> Bool {
        takeAddressesTheScreenAgent
            && !takeEndedWithoutWordsForTheRun(takeAddressesTheScreenAgent: takeAddressesTheScreenAgent, isDictationInProgress: isDictationInProgress)
    }

    /// Lets the run go on at once when the take that spoke to it ended with
    /// no words, instead of waiting out the time for words, and clears the
    /// flag: the take is over (a transcript takes the flag before this runs),
    /// so no later words go to the run by it.
    private func releaseTheRunsHoldIfTheTakeEndedWithoutWords() {
        guard Self.takeEndedWithoutWordsForTheRun(
            takeAddressesTheScreenAgent: currentTakeAddressesTheScreenAgent,
            isDictationInProgress: buddyDictationManager.isDictationInProgress
        ) else { return }
        screenActionCoordinator.noteUsersTakeEndedWithoutWords()
        currentTakeAddressesTheScreenAgent = Self.takeStillAddressesTheScreenAgent(
            takeAddressesTheScreenAgent: currentTakeAddressesTheScreenAgent,
            isDictationInProgress: buddyDictationManager.isDictationInProgress
        )
    }

    /// Whether the running turn's screen agent takes words typed in this chat now.
    func runningScreenAgentTakesTypedWords(inConversationIdentifier conversationIdentifier: UUID) -> Bool {
        guard let steering = companionTurnPipeline.activeScreenAgentSteering else { return false }
        return steering.isAcceptingWords && steering.conversationIdentifier == conversationIdentifier
    }

    /// The user's words while a turn's screen agent works. "stop" stops
    /// everything, as Esc does; other words are appended to the run and
    /// judged with the turn's words, and never answer a card that's up.
    /// Returns false when they weren't taken: a card's yes or no (answered
    /// by its own rules), or no sub-task running — handled as before.
    func takeUsersWordsForTheRunningScreenAgent(_ usersWords: String, from wordsSource: ScreenAgentSteering.WordsSource) -> Bool {
        let steering = companionTurnPipeline.activeScreenAgentSteering
        // An approval card waiting for the run (a terminal line, A2) is
        // answered by its own rules, never steered past: typed, its exact
        // answers; spoken, its verb.
        if effectApprovalGate.hasWaitingCard, case .typed = wordsSource,
           ElfEffectApprovalTypedAnswer.interpret(usersWords, cardOffersAlwaysAllow: true) != nil {
            screenActionCoordinator.noteUserFinishedAddressingTheRun(wordsReachedTheRun: true)
            return false
        }
        let route = ScreenAgentSteering.route(
            usersWords,
            from: wordsSource,
            steering: steering,
            pendingCardVerbKeywords: screenActionCoordinator.pendingConsent?.requiredConfirmationVerbKeywords
                ?? effectApprovalGate.newestCardAnsweredBySpokenVerb()?.verbKeywords
        )
        switch route {
        case .handledAsBefore, .answersTheCard:
            // A card's answer is the user's own input: not taking over.
            screenActionCoordinator.noteUserFinishedAddressingTheRun(wordsReachedTheRun: route != .handledAsBefore)
            return false
        case .stopsTheRun:
            screenActionCoordinator.noteUserFinishedAddressingTheRun(wordsReachedTheRun: false)
            stopEverythingOnEscape()
            return true
        case .steersTheRun:
            guard let steering, steering.receive(usersWords) else { return false }
            screenActionCoordinator.noteUserFinishedAddressingTheRun(wordsReachedTheRun: true)
            companionEventBus.emit(.actionsStarted(summary: ScreenAgentSteering.noteText(for: usersWords)))
            return true
        }
    }

    /// The user's answer on an approval card — a click, or what they typed
    /// into the chat (foreground cards only). A foreground turn's card resumes
    /// that turn; a parked task's carries out its parked request and queues the
    /// task again. When the answer can't reach the card (answered already, or
    /// its turn stopped), `onCouldNotAnswer` hears why instead of it being swallowed.
    func answerEffectApprovalCard(
        _ approvalCard: ElfEffectApprovalCard,
        with approvalAnswer: ElfEffectApprovalAnswer,
        source: ElfEffectApprovalAnswerSource,
        onCouldNotAnswer: @escaping (ElfEffectApprovalAnswerProblem) -> Void = { _ in }
    ) {
        guard let waitingTaskIdentifier = approvalCard.waitingTaskIdentifier else {
            if !effectApprovalGate.answer(requestIdentifier: approvalCard.id, with: approvalAnswer, source: source) {
                onCouldNotAnswer(.cardIsGone)
            }
            return
        }
        Task { [elfTaskScheduler] in
            do {
                try await elfTaskScheduler.answerEffectApproval(
                    taskIdentifier: waitingTaskIdentifier,
                    requestIdentifier: approvalCard.id,
                    answer: approvalAnswer,
                    source: source
                )
            } catch {
                onCouldNotAnswer(ElfEffectApprovalAnswerProblem.problem(for: error))
            }
        }
    }

    /// A typed message while an action waits for a yes or no (a typed run
    /// can't be answered by voice in text-only mode). Returns true when the
    /// message was the answer; anything else is left for a new turn.
    func answerPendingScreenActionConfirmation(typedText: String) -> Bool {
        guard let pendingConsent = screenActionCoordinator.pendingConsent else { return false }
        switch SpokenConfirmationParser.interpret(typedText, requiredVerbKeywords: pendingConsent.requiredConfirmationVerbKeywords) {
        case .confirmed:
            screenActionCoordinator.confirmPendingActions(approvalProvenance: .userTypedYes)
            return true
        case .declined:
            screenActionCoordinator.cancelPendingActions()
            return true
        case .needsVerbRestatement:
            screenActionCoordinator.askToRestateConsequentialVerb()
            return true
        case .unrelated:
            return false
        }
    }

    private func handleShortcutTransition(_ transition: BuddyPushToTalkShortcut.ShortcutTransition) {
        switch transition {
        case .pressed:
            // Text-only mode removes the event tap, but guard defensively here
            // too so a tap installed right before a mode switch can't start
            // an afterlife dictation session.
            guard interactionInputMode.isVoiceInputEnabled else { return }
            // A lesson replaying in a chat stops as soon as the user talks.
            SavedLessonReplayCoordinator.shared.stopActiveReplay()
            // Push-to-talk takes the microphone from hands-free (a sentence
            // it was hearing is thrown away, which also ends its take); the
            // mode resumes afterwards — at once when the press starts nothing.
            handsFreeSession.pause()
            guard !buddyDictationManager.isDictationInProgress else {
                refreshHandsFreeMicrophonePause()
                return
            }

            // The last Dictate take's field is no longer watched for corrections (a refused press ends the watch too).
            focusedFieldDictationController.stopWatchingCorrections()

            // A paid speech-to-text service at its spend limit is refused here, before anything is recorded, captured or
            // opened (a take already under way was let through by the guard above and is never asked again). The press
            // starts nothing, so push-to-talk stays idle.
            if let speechToTextRefusalPillText = speechToTextSpendLimitCheckForKeyDown().speechToTextRefusalPillText {
                companionEventBus.emit(.hintRequested(speechToTextRefusalPillText))
                refreshHandsFreeMicrophonePause()
                return
            }

            // Dismiss the menu bar panel so it doesn't cover the screen
            NotificationCenter.default.post(name: .dismissCompanionPanel, object: nil)
            // Push-to-talk needs the microphone for itself.
            spokenStopListener.stopListening()

            // Cancel any in-progress response, speech and running actions from
            // a previous utterance, and clear its pointer and annotations —
            // unless a multi-step run is waiting for a yes or no: then this
            // is the answer, and the run (and its pointer) waits for it —
            // or the turn's screen agent is working: then the words go to
            // it, and its next step waits for them.
            stopSpeech()
            currentTakeAddressesTheScreenAgent = companionTurnPipeline.activeScreenAgentSteering?.isAcceptingWords == true
            if currentTakeAddressesTheScreenAgent {
                screenActionCoordinator.noteUserStartedSpeakingToTheRun()
            }
            if !screenActionCoordinator.isComputerUseRunAwaitingApproval && !currentTakeAddressesTheScreenAgent {
                currentResponseTask?.cancel()
                // A typed reply still streaming stops too (kept as
                // interrupted), so two replies never speak over each other.
                textChatViewModel.stopCurrentReply()
                screenActionCoordinator.stopRunningActions(spokenReason: nil)
                companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: nil))
            }

            // While the keys are held, pressing and dragging the mouse draws
            // on the screen instead of clicking (see UserScreenInk.swift).
            pendingUserInkStrokes = []
            // Words to a running screen agent carry no drawing: the run's
            // screen stays as it is.
            if hasAccessibilityPermission && !currentTakeAddressesTheScreenAgent {
                userScreenInkRecorder.startRecording()
            }

            // A screenshot left from an earlier press isn't this request's.
            heldVoiceScreenCapture.drop()

            // The last thing said to the Elf gives speech recognition context
            // for names (ElevenLabs' previous_text). Only something spoken:
            // the speech service already heard it, so nothing new leaves.
            if let lastSpokenUserMessage = textChatViewModel.messages.last(where: { $0.role == .user }),
               lastSpokenUserMessage.inputSource == .spoken {
                buddyDictationManager.provideTextBeforeSpeechForCurrentTake(lastSpokenUserMessage.text)
            }

            pendingKeyboardShortcutStartTask?.cancel()
            pendingKeyboardShortcutStartTask = Task {
                await buddyDictationManager.startPushToTalkFromKeyboardShortcut(
                    currentDraftText: "",
                    updateDraftText: { _ in },
                    submitDraftText: { [weak self] finalTranscript in
                        self?.handleFinalTranscript(finalTranscript)
                    },
                    // What's heard so far shows under the pill's label.
                    onHeardTextUpdate: { [weak self] heardText in
                        self?.companionEventBus.emit(.heardTextUpdated(heardText))
                    }
                )
            }
        case .released:
            // Cancel the pending start task in case the user released the shortcut
            // before the async startPushToTalk had a chance to begin recording.
            // Without this, a quick press-and-release drops the release event and
            // leaves the listening pill stuck on screen indefinitely. Once the
            // microphone is on, the start carries on instead: what it caught
            // while speech recognition connected is still transcribed.
            if !buddyDictationManager.hasMicrophoneStartedForCurrentTake {
                pendingKeyboardShortcutStartTask?.cancel()
                // A tap too quick to record brings no words for the run.
                if currentTakeAddressesTheScreenAgent {
                    screenActionCoordinator.noteUsersTakeEndedWithoutWords()
                }
            }
            pendingKeyboardShortcutStartTask = nil
            turnLatencyTimeline.startTurn(trigger: .pushToTalkReleased)
            let pushToTalkWasRecording = buddyDictationManager.isDictationInProgress
            if currentTakeAddressesTheScreenAgent {
                screenActionCoordinator.noteUserStoppedSpeakingToTheRun()
            }
            finishUserInkRecording()
            // The request ends here, so the screenshot held for the turn is
            // taken now (before the transcript can arrive): it shows the
            // screen as the user left it, and is ready while the speech is
            // transcribed. After Esc there's no recording, and nothing to
            // take it for.
            if Self.takesHeldScreenshot(onShortcutTransition: transition, pushToTalkWasRecording: pushToTalkWasRecording),
               !currentTakeAddressesTheScreenAgent {
                heldVoiceScreenCapture.startCapture(
                    displayID: CompanionScreenCaptureUtility.displayIDOfScreenUnderCursor()
                ) { [companionTurnPipeline] in
                    try? await companionTurnPipeline.captureCursorScreenForActiveModel()
                }
            }
            buddyDictationManager.stopPushToTalkFromKeyboardShortcut()
            // A press let go before its take started leaves nothing that
            // would resume hands-free later: decided now (a take finishing
            // keeps it paused until the take ends).
            refreshHandsFreeMicrophonePause()
        case .none:
            break
        }
    }

    /// The screenshot a voice turn holds is taken when push-to-talk is
    /// released — the end of the request — not when it's pressed.
    static func takesHeldScreenshot(
        onShortcutTransition shortcutTransition: BuddyPushToTalkShortcut.ShortcutTransition,
        pushToTalkWasRecording: Bool
    ) -> Bool {
        shortcutTransition == .released && pushToTalkWasRecording
    }

    /// Ends drawing when push-to-talk ends; the strokes wait for the
    /// transcript and go out with that turn.
    private func finishUserInkRecording() {
        guard userScreenInkRecorder.isRecording else { return }
        pendingUserInkStrokes = userScreenInkRecorder.stopRecording()
        companionEventBus.emit(.userInkFinished)
    }

    // MARK: - Hands-free

    /// Hands-free mode (HandsFreeSession.swift): off by default, started only
    /// by the user's switch in the menu bar panel, never remembered.
    lazy var handsFreeSession: HandsFreeSession = {
        let handsFreeMicrophone = HandsFreeVoiceProcessingMicrophone()
        let handsFreeSession = HandsFreeSession(
            microphone: handsFreeMicrophone,
            utteranceSink: self,
            companionEventBus: companionEventBus,
            screenWatcher: ComputerUseWakeGuards.forThisProcess()
        )
        handsFreeMicrophone.onStoppedUnexpectedly = { [weak handsFreeSession] in
            handsFreeSession?.end(.microphoneStopped)
        }
        handsFreeMicrophone.onRestartedAfterRouteChange = { [weak handsFreeSession] echoCancellingIsOn in
            handsFreeSession?.microphoneRestarted(echoCancellingIsOn: echoCancellingIsOn)
        }
        // The same check a push-to-talk press makes, before each sentence.
        handsFreeSession.speechToTextRefusalText = { [weak self] in
            self?.speechToTextSpendLimitCheckForKeyDown().speechToTextRefusalPillText
        }
        handsFreeSession.isUtteranceAllowedNow = { [weak self] in
            self?.isHandsFreeSentenceAllowedNow ?? false
        }
        handsFreeSession.isReplySpeechPlaying = { [weak self] in
            Self.isReplySpeechPlaying(
                isLiveVoiceSpeaking: self?.streamingSpeechPlayer.isSpeaking ?? false,
                lessonReplayCoordinator: .shared
            )
        }
        // A lesson's voice is the Elf speaking too: the quiet minutes start over.
        SavedLessonReplayCoordinator.shared.onReplayVoiceStartedOrEnded = { [weak self] in
            self?.handsFreeSession.noteElfSpoke()
        }
        handsFreeSession.stopReplyVoiceForUserSpeech = { [weak self] in
            self?.stopReplyVoiceForHandsFreeSpeech()
        }
        handsFreeSession.isVoiceInputEnabled = { [weak self] in
            self?.interactionInputMode.isVoiceInputEnabled ?? false
        }
        handsFreeSession.isIndicatorSurfaceAvailable = { [weak self] in
            self?.overlayWindowManager.isOverlayMounted ?? false
        }
        handsFreeSession.isMicrophoneNeededElsewhere = { [weak self] in
            guard let self else { return true }
            return Self.handsFreeMicrophoneIsNeededElsewhere(self.handsFreeMicrophoneClaims)
        }
        return handsFreeSession
    }()

    private var handsFreeMicrophonePauseCancellable: AnyCancellable?

    /// The menu bar panel's switch: the only way the mode starts.
    func setHandsFreeModeOn(_ shouldBeOn: Bool) {
        if shouldBeOn {
            handsFreeSession.start()
        } else {
            handsFreeSession.end(.turnedOffByUser)
        }
        objectWillChange.send()
    }

    /// A sentence may become a turn only when nothing else is going on with
    /// the microphone or the screen: no push-to-talk or Dictate take, no run
    /// on the screen and no card waiting for a yes (hands-free never answers one).
    private var isHandsFreeSentenceAllowedNow: Bool {
        interactionInputMode.isVoiceInputEnabled
            && !focusedFieldDictationController.isTakeActive
            && !screenActionCoordinator.isComputerUseRunActive
            && screenActionCoordinator.pendingConsent == nil
    }

    /// The microphone goes back to hands-free once push-to-talk, a Dictate
    /// take or a run on the screen (whose spoken "stop" listens) is done.
    private func bindHandsFreeSession() {
        let pushToTalkOrDictationActivity = buddyDictationManager.$isPreparingToRecord
            .combineLatest(buddyDictationManager.$isRecordingFromKeyboardShortcut, buddyDictationManager.$isFinalizingTranscript)
            .map { _ in () }
        handsFreeMicrophonePauseCancellable = pushToTalkOrDictationActivity
            .merge(
                with: focusedFieldDictationController.$isTakeActive.map { _ in () }.eraseToAnyPublisher(),
                screenActionCoordinator.$isComputerUseRunActive.map { _ in () }.eraseToAnyPublisher()
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshHandsFreeMicrophonePause() }
    }

    /// What else may want the microphone hands-free holds.
    struct HandsFreeMicrophoneClaims: Equatable {
        /// A push-to-talk take (recording or finishing), not hands-free's own.
        var isAnotherVoiceTakeActive = false
        var isDictateTakeActive = false
        /// A run on the screen, whose spoken "stop" listens.
        var isComputerUseRunActive = false
        /// The push-to-talk key is down and its take is still starting.
        var isPushToTalkStartPending = false
    }

    /// Pure: whether hands-free must keep its microphone closed.
    static func handsFreeMicrophoneIsNeededElsewhere(_ claims: HandsFreeMicrophoneClaims) -> Bool {
        claims.isAnotherVoiceTakeActive || claims.isDictateTakeActive || claims.isComputerUseRunActive || claims.isPushToTalkStartPending
    }

    private var handsFreeMicrophoneClaims: HandsFreeMicrophoneClaims {
        HandsFreeMicrophoneClaims(
            isAnotherVoiceTakeActive: buddyDictationManager.isDictationInProgress && !buddyDictationManager.isHandsFreeTakeInProgress,
            isDictateTakeActive: focusedFieldDictationController.isTakeActive,
            isComputerUseRunActive: screenActionCoordinator.isComputerUseRunActive,
            isPushToTalkStartPending: pendingKeyboardShortcutStartTask != nil
        )
    }

    private func refreshHandsFreeMicrophonePause() {
        guard handsFreeSession.isOn else { return }
        if Self.handsFreeMicrophoneIsNeededElsewhere(handsFreeMicrophoneClaims) {
            handsFreeSession.pause()
        } else {
            handsFreeSession.resume()
        }
    }

    /// Reply speech as hands-free hears it: the live voice, or a saved
    /// lesson's voice replaying in a chat.
    static func isReplySpeechPlaying(isLiveVoiceSpeaking: Bool, lessonReplayCoordinator: SavedLessonReplayCoordinator) -> Bool {
        isLiveVoiceSpeaking || lessonReplayCoordinator.isReplayPlaying
    }

    /// Stops what hands-free heard speech over: the live voice
    /// (`stopLiveVoice` returns whether it was speaking, which it passes on)
    /// and a lesson replaying.
    static func stopReplySpeechForHandsFreeSpeech(
        stopLiveVoice: () -> Bool,
        lessonReplayCoordinator: SavedLessonReplayCoordinator
    ) -> Bool {
        let wasLiveVoiceSpeaking = stopLiveVoice()
        lessonReplayCoordinator.stopActiveReplay()
        return wasLiveVoiceSpeaking
    }

    /// Speech heard over a playing reply: its voice stops at once (the
    /// reply's text carries on in its chat until words arrive).
    private func stopReplyVoiceForHandsFreeSpeech() {
        let wasSpeaking = Self.stopReplySpeechForHandsFreeSpeech(
            stopLiveVoice: { [self] in
                let wasLiveVoiceSpeaking = streamingSpeechPlayer.isSpeaking
                stopSpeech()
                return wasLiveVoiceSpeaking
            },
            lessonReplayCoordinator: .shared
        )
        if wasSpeaking {
            companionEventBus.emit(.speechFinished)
        }
    }

    /// A hands-free sentence's words arrived: what a push-to-talk press does
    /// to the turn in progress, now that there is a new request.
    private func interruptTurnForHandsFreeSentence() {
        stopReplyVoiceForHandsFreeSpeech()
        if !screenActionCoordinator.isComputerUseRunAwaitingApproval {
            currentResponseTask?.cancel()
            textChatViewModel.stopCurrentReply()
            screenActionCoordinator.stopRunningActions(spokenReason: nil)
            companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: nil))
        }
    }

    enum HandsFreeTranscriptHandling: Equatable {
        /// Nothing heard, or the mode ended meanwhile: no turn.
        case drop
        /// A card waits for a yes: a sentence never answers it.
        case refuseToAnswerTheCard
        /// An approval card (ElfEffectApprovalGate) waits for a click or a
        /// typed answer: a sentence never answers it, and starts no turn
        /// that would stop the turn waiting on it.
        case refuseToAnswerTheApprovalCard
        case takeAsATurn
    }

    /// Pure: what a hands-free sentence's words become.
    static func handsFreeTranscriptHandling(
        transcript: String,
        isHandsFreeOn: Bool,
        hasPendingConsent: Bool,
        hasWaitingApprovalCard: Bool = false
    ) -> HandsFreeTranscriptHandling {
        guard isHandsFreeOn, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .drop }
        if hasPendingConsent { return .refuseToAnswerTheCard }
        return hasWaitingApprovalCard ? .refuseToAnswerTheApprovalCard : .takeAsATurn
    }

    /// Pure: what the pill shows when a hands-free sentence is refused: how to
    /// answer a consent card (a hint), or, for an approval card, its waiting
    /// line, kept up (unlike a hint, which fades) until the card is answered.
    static func handsFreeRefusalEvent(for handling: HandsFreeTranscriptHandling, pushToTalkShortcutText: String) -> CompanionEvent? {
        switch handling {
        case .refuseToAnswerTheCard:
            return .hintRequested(String(localized: "Answer the card with \(pushToTalkShortcutText) held, or click it.",
                comment: "Status pill hint: how to answer a consent card hands-free."))
        case .refuseToAnswerTheApprovalCard:
            return .effectApprovalWaiting(summary: ElfEffectApprovalGate.spokenAnswerRefusalHint)
        case .drop, .takeAsATurn:
            return nil
        }
    }

    /// Pure: a hands-free turn is answered in the turn, never handed to a
    /// background task, whose worker would judge its instruction as the
    /// user's words for consent.
    static func mayHandSpokenTurnToABackgroundTask(cameFromHandsFree: Bool) -> Bool {
        !cameFromHandsFree
    }

    /// A hands-free sentence's words: a turn, as push-to-talk's would be —
    /// except that they never answer a card waiting for a yes (that stays
    /// the key's or a click), and authorize no consequential screen step.
    private func handleHandsFreeTranscript(_ finalTranscript: String) {
        let handsFreeTranscriptHandling = Self.handsFreeTranscriptHandling(
            transcript: finalTranscript,
            isHandsFreeOn: handsFreeSession.isOn,
            hasPendingConsent: screenActionCoordinator.pendingConsent != nil,
            hasWaitingApprovalCard: ElfEffectApprovalGate.spokenWordsAnswerNoCard && effectApprovalGate.hasWaitingCard
        )
        switch handsFreeTranscriptHandling {
        case .drop:
            heldVoiceScreenCapture.drop()
        case .refuseToAnswerTheCard, .refuseToAnswerTheApprovalCard:
            heldVoiceScreenCapture.drop()
            if let refusalEvent = Self.handsFreeRefusalEvent(
                for: handsFreeTranscriptHandling,
                pushToTalkShortcutText: pushToTalkShortcutOption.displayText
            ) {
                companionEventBus.emit(refusalEvent)
            }
        case .takeAsATurn:
            // The user is there: the quiet minutes start over.
            handsFreeSession.noteSentenceBecameATurn()
            interruptTurnForHandsFreeSentence()
            handleFinalTranscript(finalTranscript, cameFromHandsFree: true)
        }
    }

    // MARK: - Turn Paths

    /// Voice path: push-to-talk transcript → streamed, spoken reply with
    /// guidance. Speech starts after the first sentence arrives.
    private func sendTranscriptToClaudeWithScreenshot(transcript: String, cameFromHandsFree: Bool = false) {
        currentResponseTask?.cancel()
        // One turn at a time: a typed reply still streaming is stopped (and
        // kept as interrupted) so the two never share the voice and history.
        textChatViewModel.stopCurrentReply()
        stopSpeech()

        let responseIdentifier = UUID()
        inFlightResponseIdentifier = responseIdentifier
        // Read now, while the user has just finished talking: if the mouse
        // moved to another monitor since key-up, that's the screen they mean,
        // and the key-up screenshot isn't used. Known without waiting for
        // the screenshot, which the turn only awaits when it needs it.
        let cursorDisplayIDWhenTurnIsSent = CompanionScreenCaptureUtility.displayIDOfScreenUnderCursor()
        let pendingHeldScreenCapture = heldVoiceScreenCapture.takeForTurn().flatMap { pendingHeldScreenCapture in
            PendingHeldScreenCapture.isStillOnTheUsersScreen(
                heldCaptureDisplayID: pendingHeldScreenCapture.displayID,
                cursorDisplayIDWhenTurnIsSent: cursorDisplayIDWhenTurnIsSent
            ) ? pendingHeldScreenCapture : nil
        }
        // Voice turns are part of the conversation history, next to typed
        // ones. Recorded before the turn runs, in the stream of the Elf that
        // answers.
        // The selected Elf answers (its model, voice, folder and history) and holds the screen for this turn, whatever
        // names were said.
        let speakingElf = answeringElf(forElfIdentifier: textChatViewModel.answeringElfIdentifier)
        handOverScreen(to: speakingElf)
        var recordedVoiceExchange = textChatViewModel.beginExchange(
            userText: transcript,
            inputSource: .spoken,
            speakingElfIdentifier: speakingElf?.id,
            wasHeardHandsFree: cameFromHandsFree
        )
        inFlightSpokenTurnConversationIdentifier = recordedVoiceExchange.conversationIdentifier
        let userInkStrokes = pendingUserInkStrokes
        pendingUserInkStrokes = []

        currentResponseTask = Task {
            // Still .processing from the wait for the transcript: say the
            // turn has started anyway, so the pill moves on from "transcribing".
            if voiceState == .processing {
                companionEventBus.emit(.processingStarted)
            }
            voiceState = .processing
            // Decided once, here: this turn's reply, action lines and consent prompts all follow it.
            let voiceCheckForThisTurn = decideVoiceForTurn(withToken: responseIdentifier, answeredBy: speakingElf)
            defer { endVoiceDecision(forTurnToken: responseIdentifier) }
            // A spoken reply's checklist, table, chart and picture cards
            // also open on screen; a picture only from the speaking Elf's
            // folder or, named `attachment:<name>`, the chat's own attachments.
            let screenCardFileLocator = ReplyCardFileLocator(
                elf: speakingElf ?? elfManager.mainElf,
                chatAttachments: textChatViewModel.replyCardChatAttachments(
                    inConversationWithIdentifier: recordedVoiceExchange.conversationIdentifier
                )
            )
            // With no screen to open a card on, the voice says it's in the chat.
            let screenCardsCanOpen: () -> Bool = { [weak self] in
                self?.screenCardPanelManager.screenCardsController.canOpenCards ?? false
            }
            var streamingReplyPresenter = StreamingReplyPresenter(
                companionEventBus: companionEventBus,
                streamingSpeechPlayer: streamingSpeechPlayer,
                speechProvider: speechProviderForTurn(answeredBy: speakingElf),
                replyCardPlace: .screen,
                replyCardFileLocator: screenCardFileLocator,
                screenCardsCanOpen: screenCardsCanOpen,
                replyIdentifier: responseIdentifier
            )
            // Kept for the presenter a fallback model's answer gets.
            var holdsSpeechForScreenWork = false
            var rawReplyText = ""
            var languageModelSwitchNotice: LanguageModelSwitchNotice?
            do {
                // A long request to a side elf becomes a background task:
                // the elf says it's on it, and the turn ends there.
                var turnResult: CompanionTurnPipeline.TurnResult
                if Self.mayHandSpokenTurnToABackgroundTask(cameFromHandsFree: cameFromHandsFree),
                   let backgroundTaskTurnResult = try await turnResultIfHandedToBackgroundTask(
                    speakingElf: speakingElf,
                    userText: transcript,
                    originConversationIdentifier: recordedVoiceExchange.conversationIdentifier
                ) {
                    streamingReplyPresenter.receive(replyTextDelta: backgroundTaskTurnResult.spokenText)
                    turnResult = backgroundTaskTurnResult
                } else {
                turnResult = try await companionTurnPipeline.runTurn(
                    userText: transcript,
                    pendingHeldScreenCapture: pendingHeldScreenCapture,
                    userInkStrokes: userInkStrokes,
                    isSpokenTurn: true,
                    speakingElf: speakingElf,
                    conversationIdentifier: recordedVoiceExchange.conversationIdentifier,
                    userWordsMayAuthorizeScreenEffects: !cameFromHandsFree,
                    onReplyTextDelta: { [textChatViewModel, turnLatencyTimeline] replyTextDelta in
                        turnLatencyTimeline.mark(.firstReplyText)
                        streamingReplyPresenter.receive(replyTextDelta: replyTextDelta)
                        rawReplyText += replyTextDelta
                        textChatViewModel.showStreamingReply(rawReplyText: rawReplyText, for: recordedVoiceExchange)
                    },
                    onModelRoundEnded: { calledToolNames in
                        // The model used a tool and may say more: speak what
                        // it said so far, and keep the rounds apart in chat.
                        streamingReplyPresenter.markEndOfModelRound(calledToolNames: calledToolNames)
                        rawReplyText += "\n"
                    },
                    onSpeechHeldForScreenWorkDecided: { holdsSpeechForScreenWorkThisTurn in
                        holdsSpeechForScreenWork = holdsSpeechForScreenWorkThisTurn
                        streamingReplyPresenter.holdsSpeechForScreenWork = holdsSpeechForScreenWorkThisTurn
                    },
                    onElfFileChanged: { [textChatViewModel] fileChange, elfIdentifier in
                        textChatViewModel.recordFileChange(fileChange, elfIdentifier: elfIdentifier, for: recordedVoiceExchange)
                    },
                    onTaskHandedOff: { [textChatViewModel] taskIdentifier in
                        textChatViewModel.recordStartedTask(taskIdentifier, for: recordedVoiceExchange)
                    },
                    onScreenAgentProgress: { [textChatViewModel] screenAgentProgress in
                        textChatViewModel.recordScreenAgentProgress(screenAgentProgress, for: recordedVoiceExchange)
                    },
                    onLanguageModelSwitched: { [weak self] switchNotice in
                        guard let self else { return }
                        languageModelSwitchNotice = switchNotice
                        self.companionEventBus.emit(.hintRequested(switchNotice.pillText))
                        self.textChatViewModel.showLanguageModelSwitchNotice(
                            switchNotice,
                            inConversationWithIdentifier: recordedVoiceExchange.conversationIdentifier
                        )
                        guard switchNotice.restartsTheReply else { return }
                        // The fallback answers from the start: stop what was
                        // being said, keep any partial reply as interrupted,
                        // and stream the new answer into a fresh reply.
                        streamingReplyPresenter.abandon()
                        recordedVoiceExchange = self.textChatViewModel.restartExchangeAfterLanguageModelSwitch(
                            recordedVoiceExchange,
                            userText: transcript,
                            inputSource: .spoken,
                            rawReplyTextSoFar: rawReplyText
                        )
                        rawReplyText = ""
                        streamingReplyPresenter = StreamingReplyPresenter(
                            companionEventBus: self.companionEventBus,
                            streamingSpeechPlayer: self.streamingSpeechPlayer,
                            speechProvider: self.speechProviderForTurn(answeredBy: speakingElf),
                            replyCardPlace: .screen,
                            replyCardFileLocator: screenCardFileLocator,
                            screenCardsCanOpen: screenCardsCanOpen,
                            // The same reply: its cards already shown stay as they are.
                            replyIdentifier: responseIdentifier
                        )
                        streamingReplyPresenter.holdsSpeechForScreenWork = holdsSpeechForScreenWork
                    }
                )
                }
                // Esc can land as a run ends on its own: the turn returns
                // instead of throwing. Nothing more is said after Esc, and
                // the reply is marked where it stopped.
                let wasStoppedByUser = Task.isCancelled
                if wasStoppedByUser {
                    streamingReplyPresenter.abandon()
                } else {
                    streamingReplyPresenter.finish(finalSpokenText: turnResult.spokenText)
                    // A reply was shown that would have been spoken: say why it wasn't, once the pill is quiet. Never for a
                    // turn a limit stopped (that has its own line) or one the user stopped.
                    if let voiceSkippedPillText = voiceCheckForThisTurn.voiceSkippedPillText,
                       !turnResult.spokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        showTaskReportHintWhenIdle(voiceSkippedPillText)
                    }
                }
                // The voice's audio goes with the reply, for its lesson.
                turnResult.replySpeechRecording = streamingReplyPresenter.speechRecording
                textChatViewModel.completeExchange(recordedVoiceExchange, with: turnResult, wasStoppedByUser: wasStoppedByUser)
                if turnResult.consentCardIsPending && !wasStoppedByUser {
                    // Not twice for one card: with spoken updates off it
                    // chimed already, in place of its spoken prompt.
                    screenActionCoordinator.playNeedsConfirmationChimeOncePerCard()
                }
            } catch where ReplyStopDetection.isStoppedByUser(error, taskIsCancelled: Task.isCancelled) {
                // Esc, or the user spoke again: keep what arrived and mark
                // where it stopped — not an error. A request stopped
                // mid-stream throws the network's own "cancelled" error,
                // not CancellationError.
                streamingReplyPresenter.abandon()
                textChatViewModel.saveInterruptedExchange(recordedVoiceExchange, rawReplyTextSoFar: rawReplyText)
            } catch {
                streamingReplyPresenter.abandon()
                print("⚠️ Companion response error: \(error)")
                textChatViewModel.failExchange(recordedVoiceExchange, with: error)
                speakResponseErrorFallback(for: error)
                showSpendLimitStopIfALimitStoppedTheTurn(error, speakingElf: speakingElf)
                errorReportPresenter.offerReport(for: error, origin: .voiceTurn)
            }

            if !Task.isCancelled {
                if voiceState == .processing {
                    voiceState = .idle
                }
                companionEventBus.emit(.turnFinished)
                // Shown again once the reply is done: while it streamed, the
                // caption took the pill's place. Not over actions, though:
                // "Esc to stop" matters more while elfhub is acting.
                if let languageModelSwitchNotice,
                   Self.shouldShowLanguageModelSwitchHintAfterTurn(
                       isRunningScreenActions: screenActionCoordinator.isRunningActions
                   ) {
                    companionEventBus.emit(.hintRequested(languageModelSwitchNotice.pillText))
                }
            }
            if inFlightResponseIdentifier == responseIdentifier {
                inFlightResponseIdentifier = nil
            }
        }
    }

    /// Text-chat path: a typed message → streamed reply text, with the turn's
    /// result (final text + the screenshot it sent) returned to the chat UI.
    /// Runs the same screenshot + guidance + actions pipeline, and speaks per
    /// the current voice setting.
    /// - Parameter onLanguageModelSwitched: the turn moved between the
    ///   model the user chose and a fallback. When the notice
    ///   `restartsTheReply`, the fallback starts over, so the chat keeps what
    ///   streamed so far as an interrupted reply.
    func respondToChatMessage(
        _ userText: String,
        chosenElfIdentifier: String? = nil,
        conversationIdentifier: UUID? = nil,
        /// The message carries a quote from Services › Ask elfhub: the turn
        /// has read outside content, and only the rest is the user's words.
        quotesOutsideText: Bool = false,
        attachments: [ChatAttachmentPayload] = [],
        onTextChunk: @escaping @MainActor @Sendable (String) -> Void,
        onElfFileChanged: @escaping @MainActor (_ fileChange: ElfChangeLogEntry, _ elfIdentifier: String) -> Void = { _, _ in },
        onTaskHandedOff: @escaping @MainActor (_ taskIdentifier: UUID) -> Void = { _ in },
        onAttachmentDeliveryNotesDecided: @escaping @MainActor ([UUID: String]) -> Void = { _ in },
        onScreenAgentProgress: @escaping @MainActor (ScreenAgentProgress) -> Void = { _ in },
        onLanguageModelSwitched: @escaping @MainActor (LanguageModelSwitchNotice) -> Void = { _ in }
    ) async throws -> CompanionTurnPipeline.TurnResult {
        // One turn at a time: a spoken reply still running is cancelled (its
        // task saves it as interrupted) so the two never interleave.
        currentResponseTask?.cancel()
        stopSpeech()
        screenActionCoordinator.stopRunningActions(spokenReason: nil)
        turnLatencyTimeline.startTurn(trigger: .chatMessageSent)
        companionEventBus.emit(.turnStarted(primaryFocusScreenFrame: nil))
        voiceState = .processing
        defer {
            if voiceState == .processing {
                voiceState = .idle
            }
            companionEventBus.emit(.turnFinished)
        }

        let speakingElf = answeringElf(forElfIdentifier: chosenElfIdentifier ?? textChatViewModel.answeringElfIdentifier)
        handOverScreen(to: speakingElf)
        // Decided once for this turn, like a spoken one.
        let chatTurnVoiceDecisionToken = UUID()
        _ = decideVoiceForTurn(withToken: chatTurnVoiceDecisionToken, answeredBy: speakingElf)
        defer { endVoiceDecision(forTurnToken: chatTurnVoiceDecisionToken) }
        var streamingReplyPresenter = StreamingReplyPresenter(
            companionEventBus: companionEventBus,
            streamingSpeechPlayer: streamingSpeechPlayer,
            speechProvider: speechProviderForTurn(answeredBy: speakingElf)
        )
        // Kept for the presenter a fallback model's answer gets.
        var holdsSpeechForScreenWork = false
        do {
            var turnResult: CompanionTurnPipeline.TurnResult
            // A message quoting another app's text is answered in the turn,
            // never handed to a background task, whose request would carry
            // the quote as if the user had asked for it; so is one with files.
            if !quotesOutsideText, Self.mayHandLongRequestToBackgroundTask(messageCarriesAttachments: !attachments.isEmpty),
               let backgroundTaskTurnResult = try await turnResultIfHandedToBackgroundTask(
                speakingElf: speakingElf,
                userText: userText,
                originConversationIdentifier: conversationIdentifier ?? textChatViewModel.activeConversation.id
            ) {
                streamingReplyPresenter.receive(replyTextDelta: backgroundTaskTurnResult.spokenText)
                onTextChunk(backgroundTaskTurnResult.spokenText)
                turnResult = backgroundTaskTurnResult
            } else {
            turnResult = try await companionTurnPipeline.runTurn(
                userText: userText,
                pendingHeldScreenCapture: nil,
                speakingElf: speakingElf,
                conversationIdentifier: conversationIdentifier,
                quotesOutsideText: quotesOutsideText,
                attachments: attachments,
                onReplyTextDelta: { [turnLatencyTimeline] replyTextDelta in
                    turnLatencyTimeline.mark(.firstReplyText)
                    streamingReplyPresenter.receive(replyTextDelta: replyTextDelta)
                    onTextChunk(replyTextDelta)
                },
                onModelRoundEnded: { calledToolNames in
                    streamingReplyPresenter.markEndOfModelRound(calledToolNames: calledToolNames)
                    onTextChunk("\n")
                },
                onSpeechHeldForScreenWorkDecided: { holdsSpeechForScreenWorkThisTurn in
                    holdsSpeechForScreenWork = holdsSpeechForScreenWorkThisTurn
                    streamingReplyPresenter.holdsSpeechForScreenWork = holdsSpeechForScreenWorkThisTurn
                },
                onElfFileChanged: onElfFileChanged,
                onTaskHandedOff: onTaskHandedOff,
                onAttachmentDeliveryNotesDecided: onAttachmentDeliveryNotesDecided,
                onScreenAgentProgress: onScreenAgentProgress,
                onLanguageModelSwitched: { [weak self] switchNotice in
                    guard let self else { return }
                    self.companionEventBus.emit(.hintRequested(switchNotice.pillText))
                    if switchNotice.restartsTheReply {
                        streamingReplyPresenter.abandon()
                        streamingReplyPresenter = StreamingReplyPresenter(
                            companionEventBus: self.companionEventBus,
                            streamingSpeechPlayer: self.streamingSpeechPlayer,
                            speechProvider: self.speechProviderForTurn(answeredBy: speakingElf)
                        )
                        streamingReplyPresenter.holdsSpeechForScreenWork = holdsSpeechForScreenWork
                    }
                    onLanguageModelSwitched(switchNotice)
                }
            )
            }
            streamingReplyPresenter.finish(finalSpokenText: turnResult.spokenText)
            if turnResult.consentCardIsPending {
                screenActionCoordinator.playNeedsConfirmationChimeOncePerCard()
            }
            // The voice's audio goes with the reply, for its lesson.
            turnResult.replySpeechRecording = streamingReplyPresenter.speechRecording
            return turnResult
        } catch {
            streamingReplyPresenter.abandon()
            // The chat shows the reply's error; the banner and pill come from here.
            showSpendLimitStopIfALimitStoppedTheTurn(error, speakingElf: speakingElf)
            throw error
        }
    }

    /// Whether the switch hint is shown again in the pill after a turn. The
    /// pill can show one thing; while actions run it says what elfhub is
    /// doing and how to stop it, and the chat notice still has the switch.
    nonisolated static func shouldShowLanguageModelSwitchHintAfterTurn(isRunningScreenActions: Bool) -> Bool {
        !isRunningScreenActions
    }

    /// What elfhub says when a turn fails.
    nonisolated static func spokenErrorUtterance(for error: Error) -> String {
        if case let LanguageModelProviderError.missingConfiguration(detail) = error {
            return String(localized: "I can't answer yet: \(detail).", comment: "Spoken error when no model is set up, with the reason.")
        } else if error is ClaudeAPIError {
            return String(localized: "The model declined that request.", comment: "Spoken error when the model refused the request.")
        } else if let planUsageError = error as? ChatGPTPlanUsageError {
            // No fallback model answered, so say what to do about the plan.
            return planUsageError.errorDescription ?? String(localized: "Your ChatGPT plan didn't answer. Check your connection and try again.",
                comment: "Spoken error when the ChatGPT plan didn't answer.")
        } else if let spendLimitReachedError = error as? SpendLimitReachedError {
            // Which limit stopped it; the chat banner says how to raise it.
            return spendLimitReachedError.spokenText
        } else {
            return String(localized: "I couldn't get a response. Check your connection or model settings and try again.",
                comment: "Spoken error when no response came back.")
        }
    }

    /// Speaks a short error with the on-device voice when a turn fails — the
    /// configured voice may be the thing that's unreachable — and says what
    /// to fix when the cause is a missing setup step.
    private func speakResponseErrorFallback(for error: Error) {
        CompanionEarcon.failed.play()
        let utterance = Self.spokenErrorUtterance(for: error)
        streamingSpeechPlayer.speakCompleteText(utterance, using: systemSpeechProvider)
    }
}

// MARK: - Lesson replays

/// A lesson replay the user asked for plays where its chat shows: when the
/// chat isn't showing, the main window comes forward on it, as from a link.
extension CompanionManager: LessonReplayWindowPresenting {
    func isShowingConversation(withIdentifier conversationIdentifier: UUID) -> Bool {
        // Both windows show the one chat that's open.
        guard textChatViewModel.activeConversation.id == conversationIdentifier else { return false }
        if textChatWindowManager.isWindowOnScreen { return true }
        return MainWindowPresenter.isMainWindowOnScreen && isMainWindowShowingTheOpenChat
    }

    /// The replay's chat opened (when the user went to another meanwhile),
    /// then the main window in front on its page: the chat section, or a
    /// side Elf's page on its Chat tab.
    func bringMainWindowForward(onConversationWithIdentifier conversationIdentifier: UUID, elfIdentifier: String?) {
        if textChatViewModel.activeConversation.id != conversationIdentifier,
           let streamIdentifier = textChatViewModel.streamIdentifier(forConversationIdentifier: conversationIdentifier),
           streamIdentifier != ElfStreamLibrary.guidedTourStreamIdentifier {
            textChatViewModel.selectElf(withIdentifier: streamIdentifier)
        }
        if let elfIdentifier, elfIdentifier != ElfManager.mainElfIdentifier {
            requestedElfChatPage = elfIdentifier
            showMainWindow()
        } else {
            showMainWindow(section: .chat)
        }
    }
}

// MARK: - Hands-free sentences

/// A hands-free sentence goes through push-to-talk's take: the speech
/// service, the held screenshot taken when the sentence ends (as at
/// key-up), and its words handled as a turn.
extension CompanionManager: HandsFreeUtteranceSink {
    var isReadyForUtterance: Bool {
        !buddyDictationManager.isDictationInProgress
    }

    func beginUtterance(preRollBuffers: [AVAudioPCMBuffer]) {
        // As at a push-to-talk press: the last Dictate take's field is no
        // longer watched, and an earlier screenshot isn't this request's.
        focusedFieldDictationController.stopWatchingCorrections()
        heldVoiceScreenCapture.drop()
        if let lastSpokenUserMessage = textChatViewModel.messages.last(where: { $0.role == .user }),
           lastSpokenUserMessage.inputSource == .spoken {
            buddyDictationManager.provideTextBeforeSpeechForCurrentTake(lastSpokenUserMessage.text)
        }
        buddyDictationManager.startHandsFreeTake(
            preRollBuffers: preRollBuffers,
            submitTranscript: { [weak self] finalTranscript in
                self?.handleHandsFreeTranscript(finalTranscript)
            },
            onHeardTextUpdate: { [weak self] heardText in
                self?.companionEventBus.emit(.heardTextUpdated(heardText))
            }
        )
    }

    func appendUtteranceAudio(_ buffer: AVAudioPCMBuffer) {
        buddyDictationManager.appendHandsFreeAudio(buffer)
    }

    func finishUtterance() {
        guard buddyDictationManager.isHandsFreeTakeInProgress else { return }
        turnLatencyTimeline.startTurn(trigger: .handsFreeSentenceEnded)
        // The request ends here, as at key-up: the screenshot the turn holds
        // is taken now, and sent only as the screen-on-request rule allows.
        heldVoiceScreenCapture.startCapture(
            displayID: CompanionScreenCaptureUtility.displayIDOfScreenUnderCursor()
        ) { [companionTurnPipeline] in
            try? await companionTurnPipeline.captureCursorScreenForActiveModel()
        }
        buddyDictationManager.finishHandsFreeTake()
    }

    func cancelUtterance() {
        guard buddyDictationManager.isHandsFreeTakeInProgress else { return }
        buddyDictationManager.cancelCurrentDictation(preserveDraftText: false)
        heldVoiceScreenCapture.drop()
    }
}
