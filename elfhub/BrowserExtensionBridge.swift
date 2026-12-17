//
//  BrowserExtensionBridge.swift
//  elfhub
//
//  How the browser extension reaches elfhub. Chrome (or another Chromium
//  browser) starts the extension's native messaging host, a two-line shell
//  script that runs `exec /usr/bin/nc -U "<socket path>"`; nc relays the
//  native-messaging bytes both ways between the browser and the Unix socket
//  elfhub listens on here. Each message is a 4-byte little-endian length
//  and UTF-8 JSON (NativeMessageFraming); elfhub reads at most 8 MB of one.
//
//  Only nc started by a Chromium browser, as this user, may connect
//  (BrowserExtensionBridgePeerRules, pure and tested): the socket is the
//  user's alone (0600), but any program of theirs could open it, and the
//  page map it would answer with goes straight to the model. What protects
//  the model is the browser's pid: each connection is filed under its nc's
//  parent, and a page is read only through a connection filed under the pid
//  of the app in front. A program that starts nc itself is nc's parent, so
//  its connection is never asked for the page in front, whatever bundle id
//  it shows. Connections of a browser that quits are dropped at once.
//
//  BrowserExtensionBridge keeps the open connections (one per browser, or
//  per profile of one browser), each with its browser and the extension's
//  hello, and sends requests ("ping", "pageMap", "scrollIntoView", and a
//  kit's "runPageCode") matched to their responses by id. Sockets are read and written on one serial
//  queue (BrowserExtensionSocketServer); everything else happens on the main
//  actor. It is started at launch (never in the unit-test host) and stopped
//  at quit; Settings tries again when it shows the row and it isn't
//  listening, and shows why it couldn't start. ExtensionBrowserPageSource
//  reads pages through it.
//

import AppKit
import Combine
import Darwin
import Foundation

// MARK: - Framing

/// Native messaging's framing: a 4-byte little-endian length, then that
/// many bytes of UTF-8 JSON.
nonisolated enum NativeMessageFraming {
    /// The extension may send up to 64 MB (Chrome's limit); elfhub never
    /// needs that much (a page map is text capped at 20,000 characters and
    /// 1,000 controls), so a longer declared length drops the connection.
    static let maximumIncomingMessageBytes = 8 * 1024 * 1024

    nonisolated enum FramingError: Error, Equatable {
        case declaredLengthTooLarge(Int)
    }

    static func frame(_ json: Data) -> Data {
        let length = UInt32(json.count)
        var framedMessage = Data([
            UInt8(length & 0xff), UInt8((length >> 8) & 0xff),
            UInt8((length >> 16) & 0xff), UInt8((length >> 24) & 0xff),
        ])
        framedMessage.append(json)
        return framedMessage
    }

    /// Takes the bytes as they arrive, in chunks of any size, and gives
    /// back each whole message once all of it is there.
    nonisolated struct IncrementalDecoder {
        private var bufferedBytes = Data()

        /// The messages completed by this chunk, in order. Throws as soon
        /// as a length over the limit is read (before its body arrives).
        mutating func messages(appending chunk: Data) throws -> [Data] {
            bufferedBytes.append(chunk)
            var completedMessages: [Data] = []
            while bufferedBytes.count >= 4 {
                let lengthStartIndex = bufferedBytes.startIndex
                let declaredLength = Int(bufferedBytes[lengthStartIndex])
                    | Int(bufferedBytes[lengthStartIndex + 1]) << 8
                    | Int(bufferedBytes[lengthStartIndex + 2]) << 16
                    | Int(bufferedBytes[lengthStartIndex + 3]) << 24
                guard declaredLength <= NativeMessageFraming.maximumIncomingMessageBytes else {
                    throw FramingError.declaredLengthTooLarge(declaredLength)
                }
                guard bufferedBytes.count >= 4 + declaredLength else { break }
                let bodyStartIndex = lengthStartIndex + 4
                completedMessages.append(Data(bufferedBytes[bodyStartIndex..<(bodyStartIndex + declaredLength)]))
                // A fresh copy keeps the indices starting at zero.
                bufferedBytes = Data(bufferedBytes[(bodyStartIndex + declaredLength)...])
            }
            return completedMessages
        }
    }
}

// MARK: - The Chromium browsers

/// The browsers the extension runs in (Chromium ones), in one place for
/// the bridge's peer check and for setting up their native messaging hosts.
nonisolated enum ChromiumBrowserList {
    nonisolated struct KnownBrowser: Equatable, Sendable {
        let bundleIdentifier: String
        let applicationName: String
        /// The browser's own folder under ~/Library/Application Support (the
        /// parent of its NativeMessagingHosts folder). It exists only once the
        /// browser has run, so Setup treats it as "installed".
        let applicationSupportProfileFolder: String
        /// The browser's own extensions page, opened by Install so the user
        /// can turn on Developer mode and load elfhub's extension there.
        let extensionsPageAddress: String

        /// "Set up for me" drives this browser's extensions page; only
        /// browsers that use Chromium's own page, whose Developer mode toggle
        /// and Load unpacked button have known DOM ids (devMode,
        /// loadUnpacked). Edge, Arc and Opera have pages of their own.
        var supportsAutomaticSetup: Bool {
            Self.bundleIdentifiersWithAutomaticSetup.contains(bundleIdentifier)
        }

        static let bundleIdentifiersWithAutomaticSetup: Set<String> = [
            "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
            "org.chromium.Chromium", "com.brave.Browser", "com.vivaldi.Vivaldi",
        ]
    }

    /// The browsers Setup knows where to install the native messaging host for.
    static let knownBrowsers: [KnownBrowser] = [
        KnownBrowser(
            bundleIdentifier: "com.google.Chrome", applicationName: "Google Chrome",
            applicationSupportProfileFolder: "Google/Chrome",
            extensionsPageAddress: "chrome://extensions"
        ),
        KnownBrowser(
            bundleIdentifier: "com.google.Chrome.beta", applicationName: "Google Chrome Beta",
            applicationSupportProfileFolder: "Google/Chrome Beta",
            extensionsPageAddress: "chrome://extensions"
        ),
        KnownBrowser(
            bundleIdentifier: "com.google.Chrome.canary", applicationName: "Google Chrome Canary",
            applicationSupportProfileFolder: "Google/Chrome Canary",
            extensionsPageAddress: "chrome://extensions"
        ),
        KnownBrowser(
            bundleIdentifier: "org.chromium.Chromium", applicationName: "Chromium",
            applicationSupportProfileFolder: "Chromium",
            extensionsPageAddress: "chrome://extensions"
        ),
        KnownBrowser(
            bundleIdentifier: "com.microsoft.edgemac", applicationName: "Microsoft Edge",
            applicationSupportProfileFolder: "Microsoft Edge",
            extensionsPageAddress: "edge://extensions"
        ),
        KnownBrowser(
            bundleIdentifier: "com.microsoft.edgemac.Beta", applicationName: "Microsoft Edge Beta",
            applicationSupportProfileFolder: "Microsoft Edge Beta",
            extensionsPageAddress: "edge://extensions"
        ),
        KnownBrowser(
            bundleIdentifier: "com.microsoft.edgemac.Dev", applicationName: "Microsoft Edge Dev",
            applicationSupportProfileFolder: "Microsoft Edge Dev",
            extensionsPageAddress: "edge://extensions"
        ),
        KnownBrowser(
            bundleIdentifier: "com.microsoft.edgemac.Canary", applicationName: "Microsoft Edge Canary",
            applicationSupportProfileFolder: "Microsoft Edge Canary",
            extensionsPageAddress: "edge://extensions"
        ),
        KnownBrowser(
            bundleIdentifier: "com.brave.Browser", applicationName: "Brave Browser",
            applicationSupportProfileFolder: "BraveSoftware/Brave-Browser",
            extensionsPageAddress: "brave://extensions"
        ),
        KnownBrowser(
            bundleIdentifier: "company.thebrowser.Browser", applicationName: "Arc",
            applicationSupportProfileFolder: "Arc/User Data",
            extensionsPageAddress: "chrome://extensions"
        ),
        KnownBrowser(
            bundleIdentifier: "com.vivaldi.Vivaldi", applicationName: "Vivaldi",
            applicationSupportProfileFolder: "Vivaldi",
            extensionsPageAddress: "vivaldi://extensions"
        ),
        KnownBrowser(
            bundleIdentifier: "com.operasoftware.Opera", applicationName: "Opera",
            applicationSupportProfileFolder: "com.operasoftware.Opera",
            extensionsPageAddress: "opera://extensions"
        ),
    ]

    /// The browsers elfhub knows that aren't Chromium (no Chrome extensions).
    static let nonChromiumBundleIdentifierPrefixes: Set<String> = [
        "com.apple.safari", "org.mozilla.firefox", "app.zen-browser", "com.kagi.kagimacos", "com.duckduckgo.macos.browser",
        "org.mozilla.nightly", "org.torproject.torbrowser", "io.gitlab.librewolf-community", "net.librewolf", "net.waterfox",
        "org.waterfoxproject",
    ]

    /// Chromium browsers listed only so private websites stay private in
    /// them: elfhub's extension hasn't been tried there, so the bridge
    /// doesn't accept them.
    static let chromiumBundleIdentifierPrefixesTheBridgeDoesNotAccept: Set<String> = [
        "ai.perplexity.comet", "com.openai.atlas",
    ]

    /// AccessibilityElementLocator's browsers without the non-Chromium ones
    /// and those the bridge doesn't accept (lowercased prefixes: betas,
    /// canaries and other channels included).
    static let bundleIdentifierPrefixes: [String] = AccessibilityElementLocator.browserBundleIdentifierPrefixes
        .filter { !nonChromiumBundleIdentifierPrefixes.contains($0) }
        .filter { !chromiumBundleIdentifierPrefixesTheBridgeDoesNotAccept.contains($0) }

    static func isChromiumBrowser(bundleIdentifier: String?) -> Bool {
        guard let loweredBundleIdentifier = bundleIdentifier?.lowercased() else { return false }
        return bundleIdentifierPrefixes.contains { loweredBundleIdentifier.hasPrefix($0) }
    }
}

// MARK: - Who may connect

/// What is known about the process at the other end of a connection.
nonisolated struct BridgePeerFacts: Equatable, Sendable {
    let peerUserIdentifier: uid_t?
    let ourUserIdentifier: uid_t
    let peerExecutablePath: String?
    let parentProcessIdentifier: pid_t?
    /// The parent's bundle identifier and name when it is a running app.
    let parentBundleIdentifier: String?
    let parentApplicationName: String?
}

/// An accepted connection's browser.
nonisolated struct BridgePeerAcceptance: Equatable, Sendable {
    let browserProcessIdentifier: pid_t
    let browserBundleIdentifier: String
    let browserName: String
}

nonisolated enum BrowserExtensionBridgePeerRules {
    /// What the native messaging host script runs (it `exec`s, so the
    /// browser is nc's parent).
    static let netcatExecutablePath = "/usr/bin/nc"

    /// The browser behind the connection, or nil to refuse it: only
    /// /usr/bin/nc, run by this user, started by a Chromium browser app.
    /// The bundle id only sorts out what clearly isn't a browser; the
    /// protection is the parent's pid kept with the connection, which
    /// readers match against the pid of the app in front.
    static func acceptance(for peerFacts: BridgePeerFacts) -> BridgePeerAcceptance? {
        guard let peerUserIdentifier = peerFacts.peerUserIdentifier,
              peerUserIdentifier == peerFacts.ourUserIdentifier,
              peerFacts.peerExecutablePath == netcatExecutablePath,
              let parentProcessIdentifier = peerFacts.parentProcessIdentifier,
              let parentBundleIdentifier = peerFacts.parentBundleIdentifier,
              ChromiumBrowserList.isChromiumBrowser(bundleIdentifier: parentBundleIdentifier) else { return nil }
        let parentApplicationName = peerFacts.parentApplicationName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return BridgePeerAcceptance(
            browserProcessIdentifier: parentProcessIdentifier,
            browserBundleIdentifier: parentBundleIdentifier,
            browserName: parentApplicationName.isEmpty ? parentBundleIdentifier : parentApplicationName
        )
    }

    /// Reads the facts for a connected Unix socket: the peer's user
    /// (getpeereid), its process (LOCAL_PEERPID), that process's executable
    /// (proc_pidpath) and its parent (proc_pidinfo), and whether the parent
    /// is a running app.
    static func facts(forConnectedSocket socketFileDescriptor: Int32) -> BridgePeerFacts {
        var peerUserIdentifier: uid_t = 0
        var peerGroupIdentifier: gid_t = 0
        let hasPeerUser = getpeereid(socketFileDescriptor, &peerUserIdentifier, &peerGroupIdentifier) == 0

        var peerProcessIdentifier: pid_t = 0
        var peerProcessIdentifierSize = socklen_t(MemoryLayout<pid_t>.size)
        let hasPeerProcess = getsockopt(
            socketFileDescriptor, SOL_LOCAL, LOCAL_PEERPID, &peerProcessIdentifier, &peerProcessIdentifierSize
        ) == 0 && peerProcessIdentifier > 0

        var peerExecutablePath: String?
        var parentProcessIdentifier: pid_t?
        if hasPeerProcess {
            // PROC_PIDPATHINFO_MAXSIZE (4 × MAXPATHLEN).
            var executablePathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            if proc_pidpath(peerProcessIdentifier, &executablePathBuffer, UInt32(executablePathBuffer.count)) > 0 {
                peerExecutablePath = String(cString: executablePathBuffer)
            }
            var processInfo = proc_bsdinfo()
            let processInfoSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            if proc_pidinfo(peerProcessIdentifier, PROC_PIDTBSDINFO, 0, &processInfo, processInfoSize) == processInfoSize,
               processInfo.pbi_ppid > 1 {
                parentProcessIdentifier = pid_t(processInfo.pbi_ppid)
            }
        }

        let parentApplication = parentProcessIdentifier.flatMap { NSRunningApplication(processIdentifier: $0) }
        return BridgePeerFacts(
            peerUserIdentifier: hasPeerUser ? peerUserIdentifier : nil,
            ourUserIdentifier: getuid(),
            peerExecutablePath: peerExecutablePath,
            parentProcessIdentifier: parentProcessIdentifier,
            parentBundleIdentifier: parentApplication?.bundleIdentifier,
            parentApplicationName: parentApplication?.localizedName
        )
    }
}

// MARK: - The bridge

/// One open connection: its browser and what the extension said on hello.
nonisolated struct BrowserExtensionConnectionInfo: Equatable, Sendable {
    let connectionIdentifier: UUID
    let browserProcessIdentifier: pid_t
    let browserBundleIdentifier: String
    let browserName: String
    var extensionVersion: String?
    var browserWindowFocusedAtHello: Bool?
}

nonisolated enum BrowserExtensionBridgeError: Error, Equatable {
    case couldNotListen(String)
    /// Something (another elfhub: the published app beside an Xcode build)
    /// already answers on the socket, so this app's bridge stays stopped.
    case socketInUseByAnotherApp
    case notConnected
    case connectionClosed
    case timedOut
    /// The extension answered "ok": false, with its words ("element not found").
    case extensionReported(String)
}

/// A decoded JSON message, carried from the socket queue to the main actor
/// (it is only read there once it arrives).
nonisolated struct ReceivedNativeMessage: @unchecked Sendable {
    let jsonObject: [String: Any]
}

@MainActor
final class BrowserExtensionBridge: ObservableObject {
    static let shared = BrowserExtensionBridge(socketPath: BrowserExtensionBridge.productionSocketPath)

    /// ~/Library/Application Support/elfhub/browser-bridge.sock — what the
    /// native messaging host script connects nc to.
    nonisolated static var productionSocketPath: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("elfhub", isDirectory: true)
            .appendingPathComponent("browser-bridge.sock")
            .path
    }

    /// The open connections, oldest first.
    @Published private(set) var connections: [BrowserExtensionConnectionInfo] = []
    /// The connected browsers' names (Settings shows "Connected in …").
    @Published private(set) var connectedBrowserNames: [String] = []
    /// Whether the socket is open (Settings shows why when it isn't).
    @Published private(set) var isListening = false
    /// Why the latest start failed (another elfhub has the socket, say);
    /// nil once a start succeeds.
    @Published private(set) var lastStartError: BrowserExtensionBridgeError?

    private let socketPath: String
    private let peerValidator: @Sendable (BridgePeerFacts) -> BridgePeerAcceptance?
    private var socketServer: BrowserExtensionSocketServer? {
        didSet { isListening = socketServer != nil }
    }
    /// Watches for browsers quitting (see dropConnections(ofTerminatedBrowserProcessIdentifier:)).
    private var applicationTerminationObserver: NSObjectProtocol?
    /// Raised at every start and stop, so events still on their way from a
    /// stopped server are ignored.
    private var socketServerGeneration = 0

    private struct PendingRequest {
        let connectionIdentifier: UUID
        let continuation: CheckedContinuation<ReceivedNativeMessage, Error>
        let timeoutTask: Task<Void, Never>
    }
    private var pendingRequestsByIdentifier: [String: PendingRequest] = [:]

    /// `applicationNotificationCenter` is NSWorkspace's in the app; tests
    /// pass their own to post a browser quitting.
    init(
        socketPath: String,
        peerValidator: @escaping @Sendable (BridgePeerFacts) -> BridgePeerAcceptance? = BrowserExtensionBridgePeerRules.acceptance(for:),
        applicationNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.socketPath = socketPath
        self.peerValidator = peerValidator
        applicationTerminationObserver = applicationNotificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let terminatedApplication = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let terminatedProcessIdentifier = terminatedApplication?.processIdentifier else { return }
            MainActor.assumeIsolated {
                self?.dropConnections(ofTerminatedBrowserProcessIdentifier: terminatedProcessIdentifier)
            }
        }
    }

    /// Starts listening (does nothing while already listening). A failure
    /// is thrown and also kept in `lastStartError` for Settings.
    func start() throws {
        guard socketServer == nil else { return }
        do {
            try startSocketServer()
            lastStartError = nil
        } catch let bridgeError as BrowserExtensionBridgeError {
            lastStartError = bridgeError
            throw bridgeError
        } catch {
            let bridgeError = BrowserExtensionBridgeError.couldNotListen(error.localizedDescription)
            lastStartError = bridgeError
            throw bridgeError
        }
    }

    private func startSocketServer() throws {
        socketServerGeneration += 1
        let generation = socketServerGeneration
        let newSocketServer = BrowserExtensionSocketServer(
            socketPath: socketPath,
            peerValidator: peerValidator,
            eventHandler: { [weak self] socketEvent in
                // The main queue keeps the events in the order they happened.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.handle(socketEvent, fromGeneration: generation)
                    }
                }
            }
        )
        try newSocketServer.startListening()
        socketServer = newSocketServer
    }

    /// Stops listening, closes every connection and fails what's pending.
    func stop() {
        socketServer?.stop()
        socketServer = nil
        socketServerGeneration += 1
        for requestIdentifier in Array(pendingRequestsByIdentifier.keys) {
            finishPendingRequest(requestIdentifier, with: .failure(BrowserExtensionBridgeError.connectionClosed))
        }
        connections = []
        updateConnectedBrowserNames()
    }

    func connections(forBrowserProcessIdentifier browserProcessIdentifier: pid_t) -> [BrowserExtensionConnectionInfo] {
        connections.filter { $0.browserProcessIdentifier == browserProcessIdentifier }
    }

    func isConnectionOpen(_ connectionIdentifier: UUID) -> Bool {
        connections.contains { $0.connectionIdentifier == connectionIdentifier }
    }

    /// Sends {"id", "type", "elementId"?} and waits for the response with
    /// the same id. Throws when the extension answers "ok": false, when it
    /// doesn't answer in time, or at once when the connection closes.
    func request(
        _ type: String,
        elementIdentifier: String?,
        on connectionIdentifier: UUID,
        timeoutSeconds: Double = 5
    ) async throws -> [String: Any] {
        try await request(
            type,
            fields: elementIdentifier.map { ["elementId": $0] } ?? [:],
            on: connectionIdentifier,
            timeoutSeconds: timeoutSeconds
        )
    }

    /// Sends {"id", "type", ...fields} (JSON values: a kit's page code and
    /// its inputs for "runPageCode") and waits as above.
    func request(
        _ type: String,
        fields: [String: Any],
        on connectionIdentifier: UUID,
        timeoutSeconds: Double
    ) async throws -> [String: Any] {
        guard let socketServer, isConnectionOpen(connectionIdentifier) else {
            throw BrowserExtensionBridgeError.notConnected
        }
        let requestIdentifier = UUID().uuidString
        var requestObject = fields
        requestObject["id"] = requestIdentifier
        requestObject["type"] = type
        let framedRequest = NativeMessageFraming.frame(try JSONSerialization.data(withJSONObject: requestObject))

        let receivedMessage = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ReceivedNativeMessage, Error>) in
                let timeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(max(timeoutSeconds, 0) * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    self?.finishPendingRequest(requestIdentifier, with: .failure(BrowserExtensionBridgeError.timedOut))
                }
                pendingRequestsByIdentifier[requestIdentifier] = PendingRequest(
                    connectionIdentifier: connectionIdentifier,
                    continuation: continuation,
                    timeoutTask: timeoutTask
                )
                socketServer.send(framedRequest, toConnection: connectionIdentifier)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finishPendingRequest(requestIdentifier, with: .failure(CancellationError()))
            }
        }

        let response = receivedMessage.jsonObject
        guard response["ok"] as? Bool == true else {
            throw BrowserExtensionBridgeError.extensionReported(response["error"] as? String ?? "")
        }
        return response
    }

    /// A browser that quit takes its connections with it: nc can outlive
    /// it (holding the socket open) and its pid can later be another app's,
    /// so they are forgotten now, their requests failed and nc's end closed.
    func dropConnections(ofTerminatedBrowserProcessIdentifier terminatedProcessIdentifier: pid_t) {
        let droppedConnectionIdentifiers = connections
            .filter { $0.browserProcessIdentifier == terminatedProcessIdentifier }
            .map(\.connectionIdentifier)
        for droppedConnectionIdentifier in droppedConnectionIdentifiers {
            forgetConnection(droppedConnectionIdentifier)
            socketServer?.closeConnectionFromApp(droppedConnectionIdentifier)
        }
    }

    /// Remove in Settings: the extension is no longer wanted, so every
    /// connection is forgotten, its requests failed and nc's end closed. The
    /// socket keeps listening, so an extension added again can connect.
    func closeAllConnections() {
        let closedConnectionIdentifiers = connections.map(\.connectionIdentifier)
        for closedConnectionIdentifier in closedConnectionIdentifiers {
            forgetConnection(closedConnectionIdentifier)
            socketServer?.closeConnectionFromApp(closedConnectionIdentifier)
        }
    }

    private func forgetConnection(_ connectionIdentifier: UUID) {
        connections.removeAll { $0.connectionIdentifier == connectionIdentifier }
        updateConnectedBrowserNames()
        let requestIdentifiersOnConnection = pendingRequestsByIdentifier
            .filter { $0.value.connectionIdentifier == connectionIdentifier }
            .map(\.key)
        for requestIdentifier in requestIdentifiersOnConnection {
            finishPendingRequest(requestIdentifier, with: .failure(BrowserExtensionBridgeError.connectionClosed))
        }
    }

    private func finishPendingRequest(_ requestIdentifier: String, with result: Result<ReceivedNativeMessage, Error>) {
        guard let pendingRequest = pendingRequestsByIdentifier.removeValue(forKey: requestIdentifier) else { return }
        pendingRequest.timeoutTask.cancel()
        pendingRequest.continuation.resume(with: result)
    }

    private func handle(_ socketEvent: BrowserExtensionSocketEvent, fromGeneration generation: Int) {
        guard generation == socketServerGeneration else { return }
        switch socketEvent {
        case let .connectionOpened(connectionIdentifier, acceptance):
            connections.append(BrowserExtensionConnectionInfo(
                connectionIdentifier: connectionIdentifier,
                browserProcessIdentifier: acceptance.browserProcessIdentifier,
                browserBundleIdentifier: acceptance.browserBundleIdentifier,
                browserName: acceptance.browserName,
                extensionVersion: nil,
                browserWindowFocusedAtHello: nil
            ))
            updateConnectedBrowserNames()

        case let .messageReceived(connectionIdentifier, receivedMessage):
            let jsonObject = receivedMessage.jsonObject
            if let requestIdentifier = jsonObject["id"] as? String,
               let pendingRequest = pendingRequestsByIdentifier[requestIdentifier],
               pendingRequest.connectionIdentifier == connectionIdentifier {
                finishPendingRequest(requestIdentifier, with: .success(receivedMessage))
            } else if jsonObject["type"] as? String == "hello",
                      let connectionIndex = connections.firstIndex(where: { $0.connectionIdentifier == connectionIdentifier }) {
                connections[connectionIndex].extensionVersion = jsonObject["extensionVersion"] as? String
                connections[connectionIndex].browserWindowFocusedAtHello = jsonObject["browserWindowFocused"] as? Bool
            }
            // Anything else (a late answer to a request that timed out) is dropped.

        case let .connectionClosed(connectionIdentifier):
            forgetConnection(connectionIdentifier)
        }
    }

    private func updateConnectedBrowserNames() {
        let browserNames = Array(Set(connections.map(\.browserName))).sorted()
        if browserNames != connectedBrowserNames {
            connectedBrowserNames = browserNames
        }
    }
}

// MARK: - The socket

nonisolated enum BrowserExtensionSocketEvent: Sendable {
    case connectionOpened(connectionIdentifier: UUID, acceptance: BridgePeerAcceptance)
    case messageReceived(connectionIdentifier: UUID, message: ReceivedNativeMessage)
    case connectionClosed(connectionIdentifier: UUID)
}

/// The listening socket and its connections. Every socket call and every
/// piece of mutable state here is on `socketQueue` (except listening's
/// setup, before any source runs); events go out through `eventHandler`.
nonisolated final class BrowserExtensionSocketServer: @unchecked Sendable {
    private let socketPath: String
    private let peerValidator: @Sendable (BridgePeerFacts) -> BridgePeerAcceptance?
    private let eventHandler: @Sendable (BrowserExtensionSocketEvent) -> Void
    private let socketQueue = DispatchQueue(label: "com.elfhub.browser-extension-bridge")

    nonisolated private final class OpenConnection {
        let socketFileDescriptor: Int32
        let readSource: DispatchSourceRead
        var decoder = NativeMessageFraming.IncrementalDecoder()

        init(socketFileDescriptor: Int32, readSource: DispatchSourceRead) {
            self.socketFileDescriptor = socketFileDescriptor
            self.readSource = readSource
        }
    }

    private var acceptSource: DispatchSourceRead?
    /// Set while accepting is paused after a failure (see acceptWaitingConnections).
    private var isAcceptSourceSuspended = false
    private var openConnectionsByIdentifier: [UUID: OpenConnection] = [:]
    /// The socket file this server made, so stopping removes only it (not
    /// one another elfhub put at the same path since).
    private var socketFileIdentity: (device: dev_t, inode: ino_t)?
    private var readBuffer = [UInt8](repeating: 0, count: 65_536)
    /// accept(2), behind a seam so a test can make it fail.
    private let acceptConnection: @Sendable (Int32) -> Int32

    /// How long accepting pauses after accept fails for a reason that
    /// won't clear at once (out of file descriptors, say): the listening
    /// socket stays readable meanwhile, so retrying straight away would spin.
    static let acceptFailurePauseSeconds = 1.0

    init(
        socketPath: String,
        peerValidator: @escaping @Sendable (BridgePeerFacts) -> BridgePeerAcceptance?,
        eventHandler: @escaping @Sendable (BrowserExtensionSocketEvent) -> Void,
        acceptConnection: @escaping @Sendable (Int32) -> Int32 = { listeningSocketFileDescriptor in
            accept(listeningSocketFileDescriptor, nil, nil)
        }
    ) {
        self.socketPath = socketPath
        self.peerValidator = peerValidator
        self.eventHandler = eventHandler
        self.acceptConnection = acceptConnection
    }

    /// Whether something accepts a connection on `socketPath` now (a live
    /// socket, not one left behind by an app that didn't quit cleanly).
    static func isSocketAnswering(at socketPath: String) -> Bool {
        var socketAddress = sockaddr_un()
        let socketPathBytes = Array(socketPath.utf8)
        guard socketPathBytes.count < MemoryLayout.size(ofValue: socketAddress.sun_path) else { return false }
        socketAddress.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &socketAddress.sun_path) { pathBuffer in
            for (byteIndex, pathByte) in socketPathBytes.enumerated() {
                pathBuffer[byteIndex] = pathByte
            }
        }
        let probeSocketFileDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probeSocketFileDescriptor >= 0 else { return false }
        defer { close(probeSocketFileDescriptor) }
        var noSignalOnBrokenPipe: Int32 = 1
        setsockopt(probeSocketFileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignalOnBrokenPipe, socklen_t(MemoryLayout<Int32>.size))
        let connectResult = withUnsafePointer(to: &socketAddress) { addressPointer in
            addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddressPointer in
                connect(probeSocketFileDescriptor, socketAddressPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return connectResult == 0
    }

    /// Creates the folder, removes a stale socket, binds, makes the socket
    /// the user's alone (0600) and listens.
    func startListening() throws {
        let socketFolderPath = (socketPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: socketFolderPath, withIntermediateDirectories: true)

        var socketAddress = sockaddr_un()
        let socketPathBytes = Array(socketPath.utf8)
        let socketPathCapacity = MemoryLayout.size(ofValue: socketAddress.sun_path)
        guard socketPathBytes.count < socketPathCapacity else {
            throw BrowserExtensionBridgeError.couldNotListen("the socket path is too long")
        }
        socketAddress.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &socketAddress.sun_path) { pathBuffer in
            for (byteIndex, pathByte) in socketPathBytes.enumerated() {
                pathBuffer[byteIndex] = pathByte
            }
        }

        // A live socket belongs to another elfhub that is running: taking
        // its path would cut its extension off, so this one stays stopped.
        // A dead one was left by an elfhub that didn't quit cleanly.
        if Self.isSocketAnswering(at: socketPath) {
            throw BrowserExtensionBridgeError.socketInUseByAnotherApp
        }
        unlink(socketPath)
        let listeningSocketFileDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listeningSocketFileDescriptor >= 0 else {
            throw BrowserExtensionBridgeError.couldNotListen("socket failed (\(errno))")
        }
        func failListening(_ step: String) -> BrowserExtensionBridgeError {
            let errorNumber = errno
            close(listeningSocketFileDescriptor)
            return BrowserExtensionBridgeError.couldNotListen("\(step) failed (\(errorNumber))")
        }
        // Programs elfhub starts never inherit the socket.
        _ = fcntl(listeningSocketFileDescriptor, F_SETFD, FD_CLOEXEC)
        let bindResult = withUnsafePointer(to: &socketAddress) { addressPointer in
            addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddressPointer in
                bind(listeningSocketFileDescriptor, socketAddressPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else { throw failListening("bind") }
        guard chmod(socketPath, 0o600) == 0 else {
            unlink(socketPath)
            throw failListening("chmod")
        }
        guard listen(listeningSocketFileDescriptor, 8) == 0 else {
            unlink(socketPath)
            throw failListening("listen")
        }
        _ = fcntl(listeningSocketFileDescriptor, F_SETFL, fcntl(listeningSocketFileDescriptor, F_GETFL) | O_NONBLOCK)
        var socketFileStatus = stat()
        let createdSocketFileIdentity: (device: dev_t, inode: ino_t)? = lstat(socketPath, &socketFileStatus) == 0
            ? (socketFileStatus.st_dev, socketFileStatus.st_ino)
            : nil

        socketQueue.sync {
            socketFileIdentity = createdSocketFileIdentity
            let newAcceptSource = DispatchSource.makeReadSource(fileDescriptor: listeningSocketFileDescriptor, queue: socketQueue)
            newAcceptSource.setEventHandler { [weak self] in
                self?.acceptWaitingConnections(listeningSocketFileDescriptor: listeningSocketFileDescriptor)
            }
            newAcceptSource.setCancelHandler {
                close(listeningSocketFileDescriptor)
            }
            acceptSource = newAcceptSource
            newAcceptSource.resume()
        }
    }

    /// Stops accepting, closes every connection (without events: the
    /// bridge forgets them itself) and removes the socket file it made.
    func stop() {
        socketQueue.sync {
            acceptSource?.cancel()
            // A suspended source only finishes cancelling once resumed.
            if isAcceptSourceSuspended {
                acceptSource?.resume()
                isAcceptSourceSuspended = false
            }
            acceptSource = nil
            for openConnection in openConnectionsByIdentifier.values {
                openConnection.readSource.cancel()
            }
            openConnectionsByIdentifier.removeAll()
            var socketFileStatus = stat()
            if let socketFileIdentity, lstat(socketPath, &socketFileStatus) == 0,
               socketFileStatus.st_dev == socketFileIdentity.device, socketFileStatus.st_ino == socketFileIdentity.inode {
                unlink(socketPath)
            }
            socketFileIdentity = nil
        }
    }

    func send(_ framedMessage: Data, toConnection connectionIdentifier: UUID) {
        socketQueue.async { [weak self] in
            guard let self, let openConnection = openConnectionsByIdentifier[connectionIdentifier] else { return }
            if !writeCompletely(framedMessage, to: openConnection.socketFileDescriptor) {
                closeConnection(connectionIdentifier)
            }
        }
    }

    /// Closes one connection the app no longer wants (its browser quit).
    func closeConnectionFromApp(_ connectionIdentifier: UUID) {
        socketQueue.async { [weak self] in
            self?.closeConnection(connectionIdentifier)
        }
    }

    // MARK: On the socket queue

    private func acceptWaitingConnections(listeningSocketFileDescriptor: Int32) {
        while true {
            let connectionSocketFileDescriptor = acceptConnection(listeningSocketFileDescriptor)
            if connectionSocketFileDescriptor < 0 {
                let acceptErrorNumber = errno
                switch acceptErrorNumber {
                case EAGAIN, EWOULDBLOCK:
                    // Nobody else is waiting.
                    return
                case EINTR, ECONNABORTED:
                    continue
                default:
                    // Out of descriptors or memory: the waiting connection
                    // keeps the socket readable, so pause instead of spinning.
                    pauseAccepting()
                    return
                }
            }
            _ = fcntl(connectionSocketFileDescriptor, F_SETFD, FD_CLOEXEC)
            // Reads never block the queue; writes wait a moment when the
            // socket is full (writeCompletely).
            _ = fcntl(connectionSocketFileDescriptor, F_SETFL, fcntl(connectionSocketFileDescriptor, F_GETFL) | O_NONBLOCK)
            var noSignalOnBrokenPipe: Int32 = 1
            setsockopt(connectionSocketFileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignalOnBrokenPipe, socklen_t(MemoryLayout<Int32>.size))

            let peerFacts = BrowserExtensionBridgePeerRules.facts(forConnectedSocket: connectionSocketFileDescriptor)
            guard let acceptance = peerValidator(peerFacts) else {
                close(connectionSocketFileDescriptor)
                continue
            }

            let connectionIdentifier = UUID()
            let readSource = DispatchSource.makeReadSource(fileDescriptor: connectionSocketFileDescriptor, queue: socketQueue)
            readSource.setEventHandler { [weak self] in
                self?.readAvailableBytes(connectionIdentifier: connectionIdentifier)
            }
            readSource.setCancelHandler {
                close(connectionSocketFileDescriptor)
            }
            openConnectionsByIdentifier[connectionIdentifier] = OpenConnection(
                socketFileDescriptor: connectionSocketFileDescriptor,
                readSource: readSource
            )
            eventHandler(.connectionOpened(connectionIdentifier: connectionIdentifier, acceptance: acceptance))
            readSource.resume()
        }
    }

    private func pauseAccepting() {
        guard let acceptSource, !isAcceptSourceSuspended else { return }
        acceptSource.suspend()
        isAcceptSourceSuspended = true
        socketQueue.asyncAfter(deadline: .now() + Self.acceptFailurePauseSeconds) { [weak self] in
            // Stopped meanwhile (stop resumes it itself), or another source since.
            guard let self, isAcceptSourceSuspended, self.acceptSource === acceptSource else { return }
            isAcceptSourceSuspended = false
            acceptSource.resume()
        }
    }

    private func readAvailableBytes(connectionIdentifier: UUID) {
        guard let openConnection = openConnectionsByIdentifier[connectionIdentifier] else { return }
        let bytesRead = read(openConnection.socketFileDescriptor, &readBuffer, readBuffer.count)
        if bytesRead < 0, errno == EAGAIN || errno == EINTR { return }
        guard bytesRead > 0 else {
            // End of file (nc exited: the browser closed the port) or an error.
            closeConnection(connectionIdentifier)
            return
        }
        let completedMessages: [Data]
        do {
            completedMessages = try openConnection.decoder.messages(appending: Data(readBuffer[0..<bytesRead]))
        } catch {
            // Declared more than elfhub reads: the connection is dropped.
            closeConnection(connectionIdentifier)
            return
        }
        for completedMessage in completedMessages {
            guard let jsonObject = (try? JSONSerialization.jsonObject(with: completedMessage)) as? [String: Any] else { continue }
            eventHandler(.messageReceived(connectionIdentifier: connectionIdentifier, message: ReceivedNativeMessage(jsonObject: jsonObject)))
        }
    }

    private func closeConnection(_ connectionIdentifier: UUID) {
        guard let openConnection = openConnectionsByIdentifier.removeValue(forKey: connectionIdentifier) else { return }
        openConnection.readSource.cancel()
        eventHandler(.connectionClosed(connectionIdentifier: connectionIdentifier))
    }

    /// Writes all of it; a full socket is given up to a second at a time.
    private func writeCompletely(_ bytes: Data, to socketFileDescriptor: Int32) -> Bool {
        bytes.withUnsafeBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress else { return true }
            var bytesWritten = 0
            while bytesWritten < rawBuffer.count {
                let writeResult = write(socketFileDescriptor, baseAddress + bytesWritten, rawBuffer.count - bytesWritten)
                if writeResult > 0 {
                    bytesWritten += writeResult
                    continue
                }
                guard writeResult < 0, errno == EAGAIN || errno == EINTR else { return false }
                var pollRequest = pollfd(fd: socketFileDescriptor, events: Int16(POLLOUT), revents: 0)
                guard poll(&pollRequest, 1, 1_000) > 0 else { return false }
            }
            return true
        }
    }
}
