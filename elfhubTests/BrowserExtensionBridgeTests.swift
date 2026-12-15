//
//  BrowserExtensionBridgeTests.swift
//  elfhubTests
//
//  The bridge the browser extension reaches elfhub through: native
//  messaging's framing (4-byte little-endian length + JSON, split and
//  joined chunks, a declared length over 8 MB refused), who may connect
//  (/usr/bin/nc started by a Chromium browser, as the same user), the
//  Chromium browser list, and a round trip over a real socket in a short
//  temp path with a fake client standing in for nc (the peer check is
//  injected to accept it; never the real socket, a real browser or ~/Library).
//

import AppKit
import Darwin
import Foundation
import Testing
@testable import elfhub

// MARK: - Framing

struct NativeMessageFramingTests {

    private func jsonData(_ text: String) -> Data { Data(text.utf8) }

    @Test func aFramedMessageStartsWithItsLengthInLittleEndianAndDecodesBack() throws {
        let message = jsonData(#"{"type":"ping","id":"a"}"#)
        let framedMessage = NativeMessageFraming.frame(message)
        #expect(framedMessage.count == message.count + 4)
        #expect(Array(framedMessage.prefix(4)) == [UInt8(message.count), 0, 0, 0])

        var decoder = NativeMessageFraming.IncrementalDecoder()
        #expect(try decoder.messages(appending: framedMessage) == [message])
    }

    @Test func aMessageSplitAcrossChunksComesOutWholeOnce() throws {
        let message = jsonData(#"{"type":"pageMap","id":"b","text":"hello"}"#)
        let framedMessage = NativeMessageFraming.frame(message)
        var decoder = NativeMessageFraming.IncrementalDecoder()
        // Split inside the length and inside the body.
        #expect(try decoder.messages(appending: framedMessage.subdata(in: 0..<2)) == [])
        #expect(try decoder.messages(appending: framedMessage.subdata(in: 2..<10)) == [])
        #expect(try decoder.messages(appending: framedMessage.subdata(in: 10..<framedMessage.count)) == [message])
        #expect(try decoder.messages(appending: Data()) == [])
    }

    @Test func twoMessagesInOneChunkBothComeOutInOrder() throws {
        let firstMessage = jsonData(#"{"id":"1"}"#)
        let secondMessage = jsonData(#"{"id":"2","ok":true}"#)
        var decoder = NativeMessageFraming.IncrementalDecoder()
        var oneChunk = NativeMessageFraming.frame(firstMessage) + NativeMessageFraming.frame(secondMessage)
        // And the start of a third, which waits for the rest.
        let thirdMessage = jsonData(#"{"id":"3"}"#)
        let framedThirdMessage = NativeMessageFraming.frame(thirdMessage)
        oneChunk += framedThirdMessage.prefix(5)
        #expect(try decoder.messages(appending: oneChunk) == [firstMessage, secondMessage])
        #expect(try decoder.messages(appending: framedThirdMessage.dropFirst(5)) == [thirdMessage])
    }

    @Test func aDeclaredLengthOverEightMegabytesIsRefusedBeforeItArrives() {
        var decoder = NativeMessageFraming.IncrementalDecoder()
        let tooLargeLength = UInt32(NativeMessageFraming.maximumIncomingMessageBytes + 1)
        let header = Data([
            UInt8(tooLargeLength & 0xff), UInt8((tooLargeLength >> 8) & 0xff),
            UInt8((tooLargeLength >> 16) & 0xff), UInt8((tooLargeLength >> 24) & 0xff),
        ])
        #expect(throws: NativeMessageFraming.FramingError.self) {
            _ = try decoder.messages(appending: header)
        }
        #expect(NativeMessageFraming.maximumIncomingMessageBytes == 8 * 1024 * 1024)
    }

    @Test func exactlyEightMegabytesIsStillAccepted() throws {
        var decoder = NativeMessageFraming.IncrementalDecoder()
        let largestLength = UInt32(NativeMessageFraming.maximumIncomingMessageBytes)
        let header = Data([
            UInt8(largestLength & 0xff), UInt8((largestLength >> 8) & 0xff),
            UInt8((largestLength >> 16) & 0xff), UInt8((largestLength >> 24) & 0xff),
        ])
        #expect(try decoder.messages(appending: header) == [])
    }
}

// MARK: - Who may connect

struct BrowserExtensionBridgePeerRulesTests {

    private func facts(
        peerUserIdentifier: uid_t? = 501,
        peerExecutablePath: String? = "/usr/bin/nc",
        parentProcessIdentifier: pid_t? = 777,
        parentBundleIdentifier: String? = "com.google.Chrome",
        parentApplicationName: String? = "Google Chrome"
    ) -> BridgePeerFacts {
        BridgePeerFacts(
            peerUserIdentifier: peerUserIdentifier,
            ourUserIdentifier: 501,
            peerExecutablePath: peerExecutablePath,
            parentProcessIdentifier: parentProcessIdentifier,
            parentBundleIdentifier: parentBundleIdentifier,
            parentApplicationName: parentApplicationName
        )
    }

    @Test func netcatStartedByChromeAsTheSameUserIsAcceptedAsThatBrowser() {
        let acceptance = BrowserExtensionBridgePeerRules.acceptance(for: facts())
        #expect(acceptance == BridgePeerAcceptance(
            browserProcessIdentifier: 777,
            browserBundleIdentifier: "com.google.Chrome",
            browserName: "Google Chrome"
        ))
    }

    @Test func otherChromiumBrowsersAreAcceptedToo() {
        for bundleIdentifier in ["com.google.Chrome.canary", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser",
                                 "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "org.chromium.Chromium"] {
            #expect(BrowserExtensionBridgePeerRules.acceptance(for: facts(parentBundleIdentifier: bundleIdentifier)) != nil, "\(bundleIdentifier)")
        }
    }

    @Test func aBrowserWithoutAnAppNameIsNamedByItsBundleIdentifier() {
        let acceptance = BrowserExtensionBridgePeerRules.acceptance(for: facts(parentApplicationName: nil))
        #expect(acceptance?.browserName == "com.google.Chrome")
    }

    @Test func anotherExecutableIsRefused() {
        #expect(BrowserExtensionBridgePeerRules.acceptance(for: facts(peerExecutablePath: "/usr/bin/python3")) == nil)
        #expect(BrowserExtensionBridgePeerRules.acceptance(for: facts(peerExecutablePath: "/tmp/nc")) == nil)
        #expect(BrowserExtensionBridgePeerRules.acceptance(for: facts(peerExecutablePath: nil)) == nil)
    }

    @Test func aParentThatIsNotABrowserIsRefused() {
        #expect(BrowserExtensionBridgePeerRules.acceptance(for: facts(parentBundleIdentifier: "com.apple.Terminal")) == nil)
        #expect(BrowserExtensionBridgePeerRules.acceptance(for: facts(parentBundleIdentifier: nil)) == nil)
        #expect(BrowserExtensionBridgePeerRules.acceptance(for: facts(parentProcessIdentifier: nil)) == nil)
    }

    @Test func safariAndOtherNonChromiumBrowsersAreRefused() {
        for bundleIdentifier in ["com.apple.Safari", "org.mozilla.firefox", "app.zen-browser.zen", "com.kagi.kagimacos"] {
            #expect(BrowserExtensionBridgePeerRules.acceptance(for: facts(parentBundleIdentifier: bundleIdentifier)) == nil, "\(bundleIdentifier)")
        }
    }

    @Test func anotherUserIsRefused() {
        #expect(BrowserExtensionBridgePeerRules.acceptance(for: facts(peerUserIdentifier: 502)) == nil)
        #expect(BrowserExtensionBridgePeerRules.acceptance(for: facts(peerUserIdentifier: nil)) == nil)
    }
}

// MARK: - The Chromium browsers

struct ChromiumBrowserListTests {

    @Test func chromiumBrowsersAreTheBrowserListWithoutSafariFirefoxZenAndKagi() {
        #expect(Set(ChromiumBrowserList.bundleIdentifierPrefixes).isSubset(of: Set(AccessibilityElementLocator.browserBundleIdentifierPrefixes)))
        #expect(!ChromiumBrowserList.bundleIdentifierPrefixes.contains("com.apple.safari"))
        #expect(!ChromiumBrowserList.bundleIdentifierPrefixes.contains("org.mozilla.firefox"))
        #expect(ChromiumBrowserList.isChromiumBrowser(bundleIdentifier: "com.google.Chrome.beta"))
        #expect(!ChromiumBrowserList.isChromiumBrowser(bundleIdentifier: "com.apple.Safari"))
        #expect(!ChromiumBrowserList.isChromiumBrowser(bundleIdentifier: nil))
    }

    @Test func theChromiumPrefixesAreExactlyTheseSoANewNonChromiumBrowserFailsHere() {
        // A browser added to AccessibilityElementLocator's list later must be
        // sorted here on purpose: only Chromium ones may reach the bridge.
        #expect(Set(ChromiumBrowserList.bundleIdentifierPrefixes) == [
            "com.google.chrome", "org.chromium", "com.microsoft.edgemac", "com.brave.browser", "company.thebrowser",
            "com.operasoftware", "com.vivaldi",
        ])
    }

    @Test func everyKnownBrowserIsAChromiumBrowserWithAName() {
        let knownBundleIdentifiers = ChromiumBrowserList.knownBrowsers.map(\.bundleIdentifier)
        #expect(knownBundleIdentifiers == [
            "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "org.chromium.Chromium",
            "com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev", "com.microsoft.edgemac.Canary",
            "com.brave.Browser", "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        ])
        for knownBrowser in ChromiumBrowserList.knownBrowsers {
            #expect(ChromiumBrowserList.isChromiumBrowser(bundleIdentifier: knownBrowser.bundleIdentifier))
            #expect(!knownBrowser.applicationName.isEmpty)
        }
    }

    @Test func theProductionSocketIsInElfhubsApplicationSupportFolder() {
        let productionSocketPath = BrowserExtensionBridge.productionSocketPath
        #expect(productionSocketPath.hasSuffix("/Library/Application Support/elfhub/browser-bridge.sock"))
        // sun_path holds 104 bytes with its terminating zero.
        #expect(productionSocketPath.utf8.count < 104)
    }
}

// MARK: - A real socket with a fake client

/// Stands in for /usr/bin/nc: a blocking Unix socket client, used only off
/// the main thread (the bridge delivers its events on the main queue).
nonisolated final class FakeNativeMessagingClient: @unchecked Sendable {
    let socketFileDescriptor: Int32
    private var decoder = NativeMessageFraming.IncrementalDecoder()
    private var receivedMessages: [Data] = []

    init(connectingTo socketPath: String) throws {
        socketFileDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard socketFileDescriptor >= 0 else { throw POSIXError(.EIO) }
        var noSignalOnBrokenPipe: Int32 = 1
        setsockopt(socketFileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignalOnBrokenPipe, socklen_t(MemoryLayout<Int32>.size))
        // Generous: the bridge sends from the main actor, which the whole suite can keep busy for seconds.
        var receiveTimeout = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(socketFileDescriptor, SOL_SOCKET, SO_RCVTIMEO, &receiveTimeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { pathBuffer in
            for (byteIndex, pathByte) in pathBytes.enumerated() { pathBuffer[byteIndex] = pathByte }
        }
        let connectResult = withUnsafePointer(to: &address) { addressPointer in
            addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddressPointer in
                connect(socketFileDescriptor, socketAddressPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            close(socketFileDescriptor)
            throw POSIXError(.ECONNREFUSED)
        }
    }

    func sendRaw(_ bytes: Data) {
        bytes.withUnsafeBytes { rawBuffer in
            _ = write(socketFileDescriptor, rawBuffer.baseAddress, rawBuffer.count)
        }
    }

    func send(_ jsonObject: [String: Any]) throws {
        sendRaw(NativeMessageFraming.frame(try JSONSerialization.data(withJSONObject: jsonObject)))
    }

    /// The next whole message, or nil when the socket closed or 30 s passed.
    func receiveMessage() -> [String: Any]? {
        while receivedMessages.isEmpty {
            var readBuffer = [UInt8](repeating: 0, count: 65_536)
            let bytesRead = read(socketFileDescriptor, &readBuffer, readBuffer.count)
            guard bytesRead > 0 else { return nil }
            guard let decodedMessages = try? decoder.messages(appending: Data(readBuffer.prefix(bytesRead))) else { return nil }
            receivedMessages += decodedMessages
        }
        let nextMessage = receivedMessages.removeFirst()
        return (try? JSONSerialization.jsonObject(with: nextMessage)) as? [String: Any]
    }

    /// Whether the other end has closed (a read gives end of file).
    func isClosedByOtherEnd() -> Bool {
        var readBuffer = [UInt8](repeating: 0, count: 16)
        return read(socketFileDescriptor, &readBuffer, readBuffer.count) == 0
    }

    func closeConnection() {
        close(socketFileDescriptor)
    }
}

/// Counts accept calls made on the socket queue.
nonisolated final class AcceptCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var callCount = 0

    func increment() {
        lock.lock()
        callCount += 1
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return callCount
    }
}

@MainActor
struct BrowserExtensionBridgeSocketTests {

    nonisolated private static let chromeAcceptance = BridgePeerAcceptance(
        browserProcessIdentifier: 4242,
        browserBundleIdentifier: "com.google.Chrome",
        browserName: "Google Chrome"
    )

    /// "/tmp/elfhub-test-1a2b3c4d.sock": short, since sun_path is 104 bytes.
    private func temporarySocketPath() -> String {
        let randomHex = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
        return "/tmp/elfhub-test-\(randomHex).sock"
    }

    /// The bridge watches this center for browsers quitting instead of NSWorkspace's real one.
    private let applicationNotificationCenter = NotificationCenter()

    private func makeBridge(
        socketPath: String,
        accepts: Bool = true,
        acceptance: BridgePeerAcceptance = Self.chromeAcceptance
    ) -> BrowserExtensionBridge {
        BrowserExtensionBridge(
            socketPath: socketPath,
            peerValidator: { _ in accepts ? acceptance : nil },
            applicationNotificationCenter: applicationNotificationCenter
        )
    }

    /// What NSWorkspace posts when an app quits, here for this test process's own app.
    private func postThisProcessTerminated() {
        applicationNotificationCenter.post(
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current]
        )
    }

    private func connectClient(to socketPath: String) async throws -> FakeNativeMessagingClient {
        try await Task.detached { try FakeNativeMessagingClient(connectingTo: socketPath) }.value
    }

    /// Lets the main queue deliver the bridge's events until `condition` holds
    /// (at most 30 s: generous, since the whole suite can hold the main actor for seconds).
    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(30)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return true
    }

    @Test func startingReplacesAStaleFileWithASocketOnlyTheUserCanUseAndStoppingRemovesIt() throws {
        let socketPath = temporarySocketPath()
        defer { unlink(socketPath) }
        FileManager.default.createFile(atPath: socketPath, contents: Data("stale".utf8))
        let bridge = makeBridge(socketPath: socketPath)
        try bridge.start()

        var fileStatus = stat()
        #expect(lstat(socketPath, &fileStatus) == 0)
        #expect(fileStatus.st_mode & S_IFMT == S_IFSOCK)
        #expect(fileStatus.st_mode & 0o777 == 0o600)

        bridge.stop()
        #expect(!FileManager.default.fileExists(atPath: socketPath))
    }

    @Test func aSocketAnotherElfhubIsServingIsLeftAloneAndThisBridgeStaysStopped() throws {
        let socketPath = temporarySocketPath()
        defer { unlink(socketPath) }
        let servingBridge = makeBridge(socketPath: socketPath)
        try servingBridge.start()
        defer { servingBridge.stop() }

        let secondBridge = makeBridge(socketPath: socketPath)
        #expect(throws: BrowserExtensionBridgeError.socketInUseByAnotherApp) {
            try secondBridge.start()
        }
        #expect(!secondBridge.isListening)
        // The first still has its socket and still answers on it.
        #expect(servingBridge.isListening)
        #expect(BrowserExtensionSocketServer.isSocketAnswering(at: socketPath))
    }

    @Test func theListeningStateAndTheLastStartErrorArePublishedForSettings() throws {
        let socketPath = temporarySocketPath()
        defer { unlink(socketPath) }
        let servingBridge = makeBridge(socketPath: socketPath)
        #expect(!servingBridge.isListening)
        #expect(servingBridge.lastStartError == nil)
        try servingBridge.start()
        #expect(servingBridge.isListening)
        #expect(servingBridge.lastStartError == nil)

        let secondBridge = makeBridge(socketPath: socketPath)
        #expect(throws: BrowserExtensionBridgeError.socketInUseByAnotherApp) {
            try secondBridge.start()
        }
        #expect(!secondBridge.isListening)
        #expect(secondBridge.lastStartError == .socketInUseByAnotherApp)

        // Once the other one quits, trying again (as Settings does) works and clears the error.
        servingBridge.stop()
        #expect(!servingBridge.isListening)
        try secondBridge.start()
        #expect(secondBridge.isListening)
        #expect(secondBridge.lastStartError == nil)
        secondBridge.stop()
    }

    @Test func aBrowserThatQuitsHasItsConnectionsDroppedAndItsRequestsFailed() async throws {
        let socketPath = temporarySocketPath()
        defer { unlink(socketPath) }
        // The browser behind this connection is, for the test, this very process.
        let thisProcessAsBrowser = BridgePeerAcceptance(
            browserProcessIdentifier: ProcessInfo.processInfo.processIdentifier,
            browserBundleIdentifier: "com.google.Chrome",
            browserName: "Google Chrome"
        )
        let bridge = makeBridge(socketPath: socketPath, acceptance: thisProcessAsBrowser)
        try bridge.start()
        defer { bridge.stop() }
        let client = try await connectClient(to: socketPath)
        defer { client.closeConnection() }
        #expect(await waitUntil { !bridge.connections.isEmpty })
        let connectionIdentifier = try #require(bridge.connections.first?.connectionIdentifier)

        // nc may outlive the browser (or its pid be reused), so the quit alone ends the connection.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            postThisProcessTerminated()
        }
        await #expect(throws: BrowserExtensionBridgeError.connectionClosed) {
            _ = try await bridge.request("ping", elementIdentifier: nil, on: connectionIdentifier, timeoutSeconds: 600)
        }
        #expect(bridge.connections.isEmpty)
        #expect(bridge.connectedBrowserNames.isEmpty)
        #expect(!bridge.isConnectionOpen(connectionIdentifier))
        // nc's end is closed too: after the ping that was sent, end of file.
        #expect(await Task.detached { () -> Bool in
            _ = client.receiveMessage()
            return client.isClosedByOtherEnd()
        }.value)
    }

    @Test func anotherAppQuittingLeavesTheConnectionsAlone() async throws {
        let socketPath = temporarySocketPath()
        defer { unlink(socketPath) }
        let bridge = makeBridge(socketPath: socketPath)
        try bridge.start()
        defer { bridge.stop() }
        let client = try await connectClient(to: socketPath)
        defer { client.closeConnection() }
        #expect(await waitUntil { !bridge.connections.isEmpty })

        // The connection's browser is pid 4242; this process is not it.
        postThisProcessTerminated()
        #expect(bridge.connections.count == 1)
    }

    @Test func aDeadSocketLeftBehindIsReplaced() throws {
        let socketPath = temporarySocketPath()
        defer { unlink(socketPath) }
        // Bound, then closed without unlinking: the file stays, nobody answers.
        let deadSocketFileDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        var socketAddress = sockaddr_un()
        socketAddress.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &socketAddress.sun_path) { pathBuffer in
            for (byteIndex, pathByte) in pathBytes.enumerated() { pathBuffer[byteIndex] = pathByte }
        }
        let bindResult = withUnsafePointer(to: &socketAddress) { addressPointer in
            addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddressPointer in
                bind(deadSocketFileDescriptor, socketAddressPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        #expect(bindResult == 0)
        close(deadSocketFileDescriptor)
        #expect(FileManager.default.fileExists(atPath: socketPath))
        #expect(!BrowserExtensionSocketServer.isSocketAnswering(at: socketPath))

        let bridge = makeBridge(socketPath: socketPath)
        try bridge.start()
        #expect(bridge.isListening)
        #expect(BrowserExtensionSocketServer.isSocketAnswering(at: socketPath))
        bridge.stop()
    }

    @Test func anAcceptThatKeepsFailingPausesInsteadOfSpinning() async throws {
        let socketPath = temporarySocketPath()
        defer { unlink(socketPath) }
        let acceptCallCounter = AcceptCallCounter()
        let socketServer = BrowserExtensionSocketServer(
            socketPath: socketPath,
            peerValidator: { _ in nil },
            eventHandler: { _ in },
            acceptConnection: { _ in
                acceptCallCounter.increment()
                errno = EMFILE
                return -1
            }
        )
        // Under load the test can run long, so the bound follows the time that
        // really passed since before anything could be accepted: one try per
        // pause, plus the first (spinning would be hundreds of thousands).
        let waitStartTime = Date()
        try socketServer.startListening()
        let client = try await connectClient(to: socketPath)
        defer { client.closeConnection() }
        // The waiting connection keeps the socket readable for the whole wait.
        try await Task.sleep(nanoseconds: 500_000_000)
        let acceptCallsDuringTheWait = acceptCallCounter.count
        let secondsWaited = Date().timeIntervalSince(waitStartTime)
        let mostAcceptCallsWithPauses = Int(secondsWaited / BrowserExtensionSocketServer.acceptFailurePauseSeconds) + 2
        #expect(acceptCallsDuringTheWait >= 1)
        #expect(acceptCallsDuringTheWait <= mostAcceptCallsWithPauses)
        // Stopping while paused still closes everything (no crash, no leak).
        socketServer.stop()
        #expect(!FileManager.default.fileExists(atPath: socketPath))
    }

    @Test func aRequestGetsTheResponseWithItsIdAndTheHelloIsKept() async throws {
        let socketPath = temporarySocketPath()
        defer { unlink(socketPath) }
        let bridge = makeBridge(socketPath: socketPath)
        try bridge.start()
        defer { bridge.stop() }

        let client = try await connectClient(to: socketPath)
        defer { client.closeConnection() }
        try client.send(["type": "hello", "extensionVersion": "1.0.0", "browserWindowFocused": true])
        #expect(await waitUntil { bridge.connections.first?.extensionVersion == "1.0.0" })
        let connection = try #require(bridge.connections.first)
        #expect(connection.browserProcessIdentifier == 4242)
        #expect(connection.browserBundleIdentifier == "com.google.Chrome")
        #expect(connection.browserWindowFocusedAtHello == true)
        #expect(bridge.connectedBrowserNames == ["Google Chrome"])
        #expect(bridge.connections(forBrowserProcessIdentifier: 4242).count == 1)
        #expect(bridge.connections(forBrowserProcessIdentifier: 1).isEmpty)

        // The fake extension reads the request, answers another id first, then this one.
        let answeringTask = Task.detached { () -> [String: String] in
            guard let request = client.receiveMessage() else { return [:] }
            let requestIdentifier = request["id"] as? String ?? ""
            try? client.send(["id": "some-other-request", "ok": true, "title": "wrong"])
            try? client.send(["id": requestIdentifier, "ok": true, "title": "Jobs"])
            return [
                "id": requestIdentifier,
                "type": request["type"] as? String ?? "",
                "elementId": request["elementId"] as? String ?? "(none)",
            ]
        }
        let response = try await bridge.request("scrollIntoView", elementIdentifier: "e12", on: connection.connectionIdentifier)
        let requestAsReceived = await answeringTask.value
        #expect(requestAsReceived["type"] == "scrollIntoView")
        #expect(requestAsReceived["elementId"] == "e12")
        #expect(requestAsReceived["id"]?.isEmpty == false)
        #expect(response["id"] as? String == requestAsReceived["id"])
        #expect(response["title"] as? String == "Jobs")
    }

    @Test func anErrorFromTheExtensionIsThrownWithItsWords() async throws {
        let socketPath = temporarySocketPath()
        defer { unlink(socketPath) }
        let bridge = makeBridge(socketPath: socketPath)
        try bridge.start()
        defer { bridge.stop() }
        let client = try await connectClient(to: socketPath)
        defer { client.closeConnection() }
        #expect(await waitUntil { !bridge.connections.isEmpty })
        let connectionIdentifier = try #require(bridge.connections.first?.connectionIdentifier)

        Task.detached {
            guard let request = client.receiveMessage() else { return }
            try? client.send(["id": request["id"] as? String ?? "", "ok": false, "error": "element not found"])
        }
        await #expect(throws: BrowserExtensionBridgeError.extensionReported("element not found")) {
            _ = try await bridge.request("scrollIntoView", elementIdentifier: "e9", on: connectionIdentifier)
        }
    }

    @Test func aRequestNobodyAnswersTimesOut() async throws {
        let socketPath = temporarySocketPath()
        defer { unlink(socketPath) }
        let bridge = makeBridge(socketPath: socketPath)
        try bridge.start()
        defer { bridge.stop() }
        let client = try await connectClient(to: socketPath)
        defer { client.closeConnection() }
        #expect(await waitUntil { !bridge.connections.isEmpty })
        let connectionIdentifier = try #require(bridge.connections.first?.connectionIdentifier)

        await #expect(throws: BrowserExtensionBridgeError.timedOut) {
            _ = try await bridge.request("ping", elementIdentifier: nil, on: connectionIdentifier, timeoutSeconds: 0.2)
        }
    }

    @Test func aClosedConnectionFailsItsPendingRequestAtOnceAndLeavesTheList() async throws {
        let socketPath = temporarySocketPath()
        defer { unlink(socketPath) }
        let bridge = makeBridge(socketPath: socketPath)
        try bridge.start()
        defer { bridge.stop() }
        let client = try await connectClient(to: socketPath)
        #expect(await waitUntil { !bridge.connections.isEmpty })
        let connectionIdentifier = try #require(bridge.connections.first?.connectionIdentifier)

        Task.detached {
            _ = client.receiveMessage()
            client.closeConnection()
        }
        // A timeout far past the test's run: failing with connectionClosed
        // (not timedOut) shows the close ended it, whatever the machine's load.
        await #expect(throws: BrowserExtensionBridgeError.connectionClosed) {
            _ = try await bridge.request("pageMap", elementIdentifier: nil, on: connectionIdentifier, timeoutSeconds: 600)
        }
        #expect(await waitUntil { bridge.connections.isEmpty })
        #expect(bridge.connectedBrowserNames.isEmpty)
        #expect(!bridge.isConnectionOpen(connectionIdentifier))
        await #expect(throws: BrowserExtensionBridgeError.notConnected) {
            _ = try await bridge.request("ping", elementIdentifier: nil, on: connectionIdentifier)
        }
    }

    @Test func aMessageDeclaringMoreThanEightMegabytesDropsTheConnection() async throws {
        let socketPath = temporarySocketPath()
        defer { unlink(socketPath) }
        let bridge = makeBridge(socketPath: socketPath)
        try bridge.start()
        defer { bridge.stop() }
        let client = try await connectClient(to: socketPath)
        defer { client.closeConnection() }
        #expect(await waitUntil { !bridge.connections.isEmpty })

        let tooLargeLength = UInt32(NativeMessageFraming.maximumIncomingMessageBytes + 1)
        client.sendRaw(Data([
            UInt8(tooLargeLength & 0xff), UInt8((tooLargeLength >> 8) & 0xff),
            UInt8((tooLargeLength >> 16) & 0xff), UInt8((tooLargeLength >> 24) & 0xff),
        ]))
        #expect(await waitUntil { bridge.connections.isEmpty })
        #expect(await Task.detached { client.isClosedByOtherEnd() }.value)
    }

    @Test func aRefusedPeerIsClosedAndNeverListed() async throws {
        let socketPath = temporarySocketPath()
        defer { unlink(socketPath) }
        let bridge = makeBridge(socketPath: socketPath, accepts: false)
        try bridge.start()
        defer { bridge.stop() }
        let client = try await connectClient(to: socketPath)
        defer { client.closeConnection() }
        #expect(await Task.detached { client.isClosedByOtherEnd() }.value)
        #expect(bridge.connections.isEmpty)
    }

    @Test func stoppingFailsPendingRequestsAndForgetsConnections() async throws {
        let socketPath = temporarySocketPath()
        defer { unlink(socketPath) }
        let bridge = makeBridge(socketPath: socketPath)
        try bridge.start()
        let client = try await connectClient(to: socketPath)
        defer { client.closeConnection() }
        #expect(await waitUntil { !bridge.connections.isEmpty })
        let connectionIdentifier = try #require(bridge.connections.first?.connectionIdentifier)

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            bridge.stop()
        }
        await #expect(throws: BrowserExtensionBridgeError.connectionClosed) {
            _ = try await bridge.request("ping", elementIdentifier: nil, on: connectionIdentifier, timeoutSeconds: 5)
        }
        #expect(bridge.connections.isEmpty)
        #expect(bridge.connectedBrowserNames.isEmpty)
    }

    @Test func closingAllConnectionsForgetsThemAndFailsWhatWasWaiting() async throws {
        let socketPath = temporarySocketPath()
        defer { unlink(socketPath) }
        let bridge = makeBridge(socketPath: socketPath)
        try bridge.start()
        defer { bridge.stop() }
        let client = try await connectClient(to: socketPath)
        defer { client.closeConnection() }
        #expect(await waitUntil { !bridge.connections.isEmpty })
        let connectionIdentifier = try #require(bridge.connections.first?.connectionIdentifier)

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            bridge.closeAllConnections()
        }
        await #expect(throws: BrowserExtensionBridgeError.connectionClosed) {
            _ = try await bridge.request("ping", elementIdentifier: nil, on: connectionIdentifier, timeoutSeconds: 600)
        }
        #expect(bridge.connections.isEmpty)
        #expect(bridge.connectedBrowserNames.isEmpty)
        // The socket stays open so an extension added again can connect.
        #expect(bridge.isListening)
    }
}
