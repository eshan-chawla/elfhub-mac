//
//  KitActCommandLine.swift
//  elfhub
//
//  `elfhub act …`: the app's own binary started from a screen command's
//  run.sh (through the `$ELFHUB_ACT` wrapper KitActServer writes). It runs
//  before AppKit starts (ElfhubEntryPoint), sends one step to the running
//  elfhub over KitActServer's socket with the run's token, prints what came
//  back and exits:
//    0  done (`state` prints on or off)
//    1  the step wasn't done (the reason goes to stderr)
//    2  the arguments were wrong
//    3  elfhub couldn't be reached, or this isn't inside a kit run
//  Plain blocking socket calls: it lives for one step.
//

import Darwin
import Foundation

nonisolated enum KitActCommandLine {
    static let tokenEnvironmentVariable = "ELFHUB_RUN_TOKEN"
    static let socketEnvironmentVariable = "ELFHUB_ACT_SOCKET"

    static let exitCodeDone: Int32 = 0
    static let exitCodeStepNotDone: Int32 = 1
    static let exitCodeUsage: Int32 = 2
    static let exitCodeUnreachable: Int32 = 3

    /// How long it waits beyond the step's own limit for elfhub to answer.
    static let answerGraceInSeconds = 10.0
    /// How long a `type` step may take per character, for the client's wait (the synthesizer paces at about 6 ms each).
    static let typingAllowanceInSecondsPerCharacter = 0.02

    static func run(arguments: [String], environment: [String: String]) -> Int32 {
        guard let token = environment[tokenEnvironmentVariable], !token.isEmpty else {
            writeToStandardError("elfhub act runs only inside a kit command that elfhub started.")
            return exitCodeUnreachable
        }
        let request: KitActRequest
        do {
            request = try KitActArguments.request(from: arguments, token: token)
        } catch let usageError as KitActArguments.UsageError {
            writeToStandardError(usageError.message)
            return exitCodeUsage
        } catch {
            writeToStandardError(KitActArguments.usage)
            return exitCodeUsage
        }

        let socketPath = environment[socketEnvironmentVariable] ?? KitActServer.productionSocketPath
        let answerTimeoutInSeconds = Self.answerTimeoutInSeconds(for: request)
        guard let requestData = try? JSONEncoder().encode(request),
              let responseData = exchange(NativeMessageFraming.frame(requestData), atSocketPath: socketPath, timeoutInSeconds: answerTimeoutInSeconds),
              let response = try? JSONDecoder().decode(KitActResponse.self, from: responseData) else {
            writeToStandardError("couldn't reach elfhub.")
            return exitCodeUnreachable
        }
        guard response.ok else {
            writeToStandardError(response.error ?? "the step wasn't done.")
            return exitCodeStepNotDone
        }
        if let value = response.value {
            FileHandle.standardOutput.write(Data((value + "\n").utf8))
        }
        return exitCodeDone
    }

    /// How long the client waits for elfhub's answer: the step's own limit (else the longest wait) plus the grace. A
    /// `type` step gets as long as its text takes, never past the longest run, so a long text isn't reported failed
    /// while elfhub is still typing it; the run's own deadline ends typing that goes on longer.
    static func answerTimeoutInSeconds(for request: KitActRequest) -> Double {
        if request.step == .type {
            let typingAllowanceInSeconds = Double((request.text ?? "").count) * typingAllowanceInSecondsPerCharacter
            let typingLimitInSeconds = min(Double(KitCommand.maximumTimeoutInSeconds), typingAllowanceInSeconds)
            return max(KitActRequest.maximumWaitInSeconds, typingLimitInSeconds) + answerGraceInSeconds
        }
        return (request.timeoutInSeconds ?? KitActRequest.maximumWaitInSeconds) + answerGraceInSeconds
    }

    private static func writeToStandardError(_ message: String) {
        FileHandle.standardError.write(Data(("elfhub act: " + message + "\n").utf8))
    }

    /// Connects, writes the framed request, reads one framed answer.
    private static func exchange(_ framedRequest: Data, atSocketPath socketPath: String, timeoutInSeconds: Double) -> Data? {
        var socketAddress = sockaddr_un()
        let socketPathBytes = Array(socketPath.utf8)
        guard socketPathBytes.count < MemoryLayout.size(ofValue: socketAddress.sun_path) else { return nil }
        socketAddress.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &socketAddress.sun_path) { pathBuffer in
            for (byteIndex, pathByte) in socketPathBytes.enumerated() {
                pathBuffer[byteIndex] = pathByte
            }
        }
        let socketFileDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard socketFileDescriptor >= 0 else { return nil }
        defer { close(socketFileDescriptor) }
        var noSignalOnBrokenPipe: Int32 = 1
        setsockopt(socketFileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignalOnBrokenPipe, socklen_t(MemoryLayout<Int32>.size))
        var receiveTimeout = timeval(tv_sec: Int(timeoutInSeconds), tv_usec: 0)
        setsockopt(socketFileDescriptor, SOL_SOCKET, SO_RCVTIMEO, &receiveTimeout, socklen_t(MemoryLayout<timeval>.size))
        let connectResult = withUnsafePointer(to: &socketAddress) { addressPointer in
            addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddressPointer in
                connect(socketFileDescriptor, socketAddressPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else { return nil }

        var bytesWritten = 0
        let requestBytes = [UInt8](framedRequest)
        while bytesWritten < requestBytes.count {
            let writeResult = requestBytes[bytesWritten...].withUnsafeBytes { remainingBytes in
                write(socketFileDescriptor, remainingBytes.baseAddress, remainingBytes.count)
            }
            guard writeResult > 0 else { return nil }
            bytesWritten += writeResult
        }

        var decoder = NativeMessageFraming.IncrementalDecoder()
        var readBuffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let readResult = read(socketFileDescriptor, &readBuffer, readBuffer.count)
            guard readResult > 0 else { return nil }
            guard let completedMessages = try? decoder.messages(appending: Data(readBuffer[0..<readResult])) else { return nil }
            if let firstMessage = completedMessages.first {
                return firstMessage
            }
        }
    }
}
