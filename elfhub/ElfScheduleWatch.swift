//
//  ElfScheduleWatch.swift
//  elfhub
//
//  Watches: a schedule that checks one thing for change — a text file inside
//  a folder the user shared with the Elf, or a web page whose address the
//  user gave in their own words. This file holds what is watched, how a
//  target is accepted when the watch is made, how a check reads it (through
//  the same path and checks as the Elf's own file and page tools), and the
//  baseline a change is measured against. Kept text is redacted before it
//  is stored.
//

import Foundation
import Network

nonisolated struct ElfScheduleWatch: Codable, Equatable, Sendable {
    enum Target: Codable, Equatable, Sendable {
        /// The folder as the user granted it, and the file's path inside it;
        /// each check resolves them against the grants as they are now.
        case file(grantedFolderPath: String, relativePath: String)
        /// Always the https form of the address the user gave.
        case page(url: URL)
    }

    var target: Target
    var notifiesOnlyWhenChanged: Bool
}

/// What a watch last saw (the baseline) and what a started run is about to
/// make the new baseline. The baseline moves only when that run finishes.
nonisolated struct ElfScheduleWatchState: Codable, Equatable, Sendable {
    var baselineToken: String?
    var baselineText: String?
    var baselineCheckedAt: Date?
    var pendingToken: String?
    var pendingText: String?
    var pendingTaskIdentifier: UUID?
    var consecutiveOfflineReadCount: Int?
    var offlineRetryNotBefore: Date?
    /// Checks in a row that failed (an offline read being retried doesn't count). The first one of a streak
    /// notifies; a good check clears the streak.
    var consecutiveFailedCheckCount: Int?
}

nonisolated enum ElfScheduleWatchProblem: Error, Equatable, Sendable {
    case notInAGrantedFolder
    case notAReadableFile
    case notGivenByTheUser
    case privateAddress
    case webIsOff
    case fetchFailed(String)
    /// The Mac was offline (or lost its connection) while the page was read.
    case offline(String)

    var modelText: String {
        switch self {
        case .notInAGrantedFolder: ElfFolderTools.notGrantedMessage
        case .notAReadableFile: "there's no text file elfhub can read there."
        case .notGivenByTheUser: "you can only watch a page whose address the user gave you in this message."
        case .privateAddress: "that address is on the user's own Mac or network, which Elfs never open."
        case .webIsOff: "the web is switched off for you, so you can't watch a page."
        case .fetchFailed(let reason), .offline(let reason): reason
        }
    }
}

/// Accepts a target when the watch is made.
nonisolated enum ElfScheduleWatchTargets {
    static func fileTarget(
        forPath requestedPath: String,
        grants: [ElfFolderGrant],
        elfHome: ElfHome
    ) -> Result<ElfScheduleWatch.Target, ElfScheduleWatchProblem> {
        let resolvedFileURL: URL
        do {
            resolvedFileURL = try ElfFolderTools.resolvedURL(
                forUserPath: requestedPath, grants: grants, forWriting: false, forbiddenFolders: [elfHome.directory]
            )
        } catch {
            return .failure(.notInAGrantedFolder)
        }
        guard ElfScheduleWatchReader.isReadableRegularFile(at: resolvedFileURL) else { return .failure(.notAReadableFile) }

        // The deepest folder that holds the file, so the stored pair stays
        // meaningful if a parent folder is granted as well.
        let resolvedFilePath = resolvedFileURL.path
        let containingGrantPaths = grants
            .map { ElfHome.resolvedPath(of: URL(fileURLWithPath: $0.path, isDirectory: true)) }
            .filter { resolvedFilePath.hasPrefix($0 + "/") }
        guard let deepestResolvedGrantPath = containingGrantPaths.max(by: { $0.count < $1.count }),
              let grantedFolder = grants.first(where: {
                  ElfHome.resolvedPath(of: URL(fileURLWithPath: $0.path, isDirectory: true)) == deepestResolvedGrantPath
              })
        else { return .failure(.notInAGrantedFolder) }
        return .success(.file(
            grantedFolderPath: grantedFolder.path,
            relativePath: String(resolvedFilePath.dropFirst(deepestResolvedGrantPath.count + 1))
        ))
    }

    /// The page's address must be one the user wrote in `userUtterance`.
    static func pageTarget(
        forAddress address: String,
        userUtterance: String,
        isWebOn: Bool
    ) -> Result<ElfScheduleWatch.Target, ElfScheduleWatchProblem> {
        guard isWebOn else { return .failure(.webIsOff) }
        guard let pageURL = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let httpsPageURL = FetchPageURLPolicy.httpsURL(for: pageURL),
              let host = httpsPageURL.host else { return .failure(.notGivenByTheUser) }
        if FetchPageURLPolicy.isPrivateNetworkHost(host) { return .failure(.privateAddress) }
        var fetchPageURLPolicy = FetchPageURLPolicy()
        fetchPageURLPolicy.recordUserUtterance(userUtterance)
        guard fetchPageURLPolicy.allows(pageURL) else { return .failure(.notGivenByTheUser) }
        return .success(.page(url: httpsPageURL))
    }
}

/// What one check saw: a token that changes when the content does, and the
/// redacted text kept for comparison.
nonisolated struct ElfScheduleWatchReading: Equatable, Sendable {
    let token: String
    let text: String
}

/// The Mac's current network path, watched for as long as the app runs, so a
/// failed read can ask whether it failed offline. Used only by the app; tests
/// give the reader a fake check.
nonisolated final class ElfNetworkPathStatus: @unchecked Sendable {
    private let pathMonitor: NWPathMonitor?
    private let lock = NSLock()
    /// Satisfied until the monitor says otherwise, so a read is never called offline before the first update.
    private var pathIsSatisfied = true

    /// The unit-test host passes false: no real monitor starts there, and the path always answers "satisfied".
    init(startsMonitoring: Bool = true) {
        guard startsMonitoring else {
            pathMonitor = nil
            return
        }
        let pathMonitor = NWPathMonitor()
        self.pathMonitor = pathMonitor
        pathMonitor.pathUpdateHandler = { [weak self] networkPath in
            guard let self else { return }
            self.lock.withLock { self.pathIsSatisfied = networkPath.status == .satisfied }
        }
        pathMonitor.start(queue: DispatchQueue(label: "elfhub.schedule-network-path"))
    }

    deinit { pathMonitor?.cancel() }

    var isSatisfied: Bool { lock.withLock { pathIsSatisfied } }
}

@MainActor
struct ElfScheduleWatchReader {
    /// Kept text is cut here, after redaction.
    nonisolated static let keptTextCharacterCount = 20_000
    /// How much of the text is looked at for secrets; more than what is kept so a key at the cut is seen whole.
    nonisolated static let redactedTextCharacterCount = 40_000

    let pageFetcher: ElfWebPageFetcher
    var isNetworkPathSatisfied: () -> Bool = { true }

    nonisolated static func isReadableRegularFile(at fileURL: URL) -> Bool {
        guard let fileAttributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              fileAttributes[.type] as? FileAttributeType == .typeRegular,
              let fileSize = (fileAttributes[.size] as? NSNumber)?.intValue,
              fileSize <= ElfFolderTools.maximumReadableFileBytes else { return false }
        return true
    }

    func read(_ target: ElfScheduleWatch.Target, elf: Elf) async -> Result<ElfScheduleWatchReading, ElfScheduleWatchProblem> {
        switch target {
        case .file(let grantedFolderPath, let relativePath):
            return await readFile(grantedFolderPath: grantedFolderPath, relativePath: relativePath, elf: elf)
        case .page(let pageURL):
            return await readPage(at: pageURL, elf: elf)
        }
    }

    private func readFile(grantedFolderPath: String, relativePath: String, elf: Elf) async -> Result<ElfScheduleWatchReading, ElfScheduleWatchProblem> {
        let resolvedFileURL: URL
        do {
            resolvedFileURL = try ElfFolderTools.resolvedURL(
                forUserPath: (grantedFolderPath as NSString).appendingPathComponent(relativePath),
                grants: elf.home.readFolderGrants(),
                forWriting: false,
                forbiddenFolders: [elf.home.directory]
            )
        } catch {
            return .failure(.notInAGrantedFolder)
        }
        // The file must still be inside the folder the watch was made on.
        let resolvedGrantedFolderPath = ElfHome.resolvedPath(of: URL(fileURLWithPath: grantedFolderPath, isDirectory: true))
        guard resolvedFileURL.path.hasPrefix(resolvedGrantedFolderPath + "/") else { return .failure(.notInAGrantedFolder) }
        // Off the main actor: the file can be 10 MB of whatever is in it.
        let fileReading = await Task.detached(priority: .userInitiated) { Self.reading(ofFileAt: resolvedFileURL) }.value
        guard let fileReading else { return .failure(.notAReadableFile) }
        return .success(fileReading)
    }

    nonisolated private static func reading(ofFileAt fileURL: URL) -> ElfScheduleWatchReading? {
        guard isReadableRegularFile(at: fileURL), let fileBytes = try? Data(contentsOf: fileURL) else { return nil }
        return ElfScheduleWatchReading(
            token: ElfChangeLog.sha256(of: fileBytes),
            text: keptText(from: String(data: fileBytes, encoding: .utf8) ?? "")
        )
    }

    private func readPage(at pageURL: URL, elf: Elf) async -> Result<ElfScheduleWatchReading, ElfScheduleWatchProblem> {
        let isMainElf = elf.id == ElfManager.mainElfIdentifier
        guard elf.home.readConfiguration().capabilities.isWebEnabled(isMainElf: isMainElf) else { return .failure(.webIsOff) }
        guard let host = pageURL.host, !FetchPageURLPolicy.isPrivateNetworkHost(host) else { return .failure(.privateAddress) }
        do {
            let readPage = try await ElfWebPageReader.readText(at: pageURL, using: pageFetcher)
            let pageText = readPage.text
            let pageReading = await Task.detached(priority: .userInitiated) {
                ElfScheduleWatchReading(token: ElfChangeLog.sha256(of: Data(pageText.utf8)), text: Self.keptText(from: pageText))
            }.value
            return .success(pageReading)
        } catch let readError as ElfWebPageReadError {
            return .failure(.fetchFailed(readError.message))
        } catch {
            let failureText = "couldn't open \(pageURL.absoluteString): \(error.localizedDescription)"
            // The live fetcher's host lookup fails with a code that also means "refused", so the path decides first.
            if !isNetworkPathSatisfied() || (error as? URLError).map({ Self.offlineURLErrorCodes.contains($0.code) }) == true {
                return .failure(.offline(failureText))
            }
            return .failure(.fetchFailed(failureText))
        }
    }

    /// The errors a page read gives when the Mac has no network, as opposed to a page that is gone or refuses.
    nonisolated private static let offlineURLErrorCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff, .dnsLookupFailed,
    ]

    /// Redacted first, so a key never reaches disk, then cut. Only the start
    /// is redacted (twice what is kept): redaction slows down with the square
    /// of hostile text, and the token already covers all of the content.
    nonisolated static func keptText(from fullText: String) -> String {
        ErrorReportRedactor.redactedPrefix(
            fullText, keepingCharacters: keptTextCharacterCount, redactingCharacters: redactedTextCharacterCount
        )
    }
}

nonisolated enum ElfScheduleWatchReason: Equatable, Sendable {
    case firstRun, changed, previousRunDidNotFinish
}

nonisolated enum ElfScheduleWatchDecision: Equatable, Sendable {
    case noChange
    case callModel(ElfScheduleWatchReason)
}

/// Decides whether a check needs a model at all. Pure, so the "nothing
/// changed, nothing called" rule is tested without a model.
nonisolated enum ElfScheduleWatchPlanner {
    /// `previousRunTaskStatus` is nil when there was no earlier run or its
    /// task has been forgotten; both count as finished.
    static func decision(
        currentToken: String,
        state: ElfScheduleWatchState,
        previousRunTaskStatus: ElfTaskStatus?
    ) -> ElfScheduleWatchDecision {
        guard let baselineToken = state.baselineToken else { return .callModel(.firstRun) }
        if previousRunTaskStatus == .failed || previousRunTaskStatus == .cancelled {
            return .callModel(.previousRunDidNotFinish)
        }
        return currentToken != baselineToken ? .callModel(.changed) : .noChange
    }
}

/// What a watch's run is told, in the task's `scheduledRunNote`. The watched
/// text is content, never the task's instruction, so links inside it open nothing.
nonisolated enum ElfScheduleWatchNote {
    static func text(
        target: ElfScheduleWatch.Target,
        reason: ElfScheduleWatchReason,
        previousText: String?,
        currentText: String,
        checkedAt: Date,
        timeZone: TimeZone
    ) -> String {
        let watchedPlace: String
        switch target {
        case .file(let grantedFolderPath, let relativePath):
            watchedPlace = (grantedFolderPath as NSString).appendingPathComponent(relativePath)
        case .page(let pageURL):
            watchedPlace = pageURL.absoluteString
        }
        let reasonLine: String
        switch reason {
        case .firstRun: reasonLine = "this is the first check, so there's nothing earlier to compare with."
        case .changed: reasonLine = "it changed since the last check."
        case .previousRunDidNotFinish: reasonLine = "the last run on a change didn't finish, so here it is again."
        }
        var noteParts = [
            "this run comes from a watch on \(watchedPlace), checked \(ElfScheduleDescription.dateAndClockText(checkedAt, timeZone: timeZone)).\n\(reasonLine)"
        ]
        if reason != .firstRun, let previousText {
            noteParts.append(UntrustedContentFence.fenced(previousText, describedAs: "text at the last check"))
        }
        noteParts.append(UntrustedContentFence.fenced(currentText, describedAs: "text now"))
        return noteParts.joined(separator: "\n\n")
    }
}
