//
//  CaptureFirstAudioBuffer.swift
//  elfhub
//
//  The microphone starts the moment the key goes down; speech recognition
//  connects meanwhile (a websocket, a model loading). What the microphone
//  hears before the session is ready waits here, and goes to the session in
//  order the moment it's attached, so a word said right at key-down isn't
//  lost to the connection time. After that, audio goes straight through.
//
//  Called from the audio thread (append, like the tap's calls into the
//  sessions) and the main actor (attach, reset), so a lock keeps the two
//  apart; attaching holds it while draining, so no new buffer can overtake
//  the old ones.
//

import AVFoundation
import Foundation

final class CaptureFirstAudioBuffer {
    /// At most this much audio waits for a session that's slow to connect.
    static let maximumBufferedSeconds: Double = 30

    private let lock = NSLock()
    private var waitingAudioBuffers: [AVAudioPCMBuffer] = []
    private var waitingSeconds: Double = 0
    private var attachedSession: (any BuddyStreamingTranscriptionSession)?

    /// Seconds of audio waiting for a session (for tests and logs).
    var bufferedSeconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return waitingSeconds
    }

    /// From the audio tap: straight to the session once there is one, else
    /// a copy waits (the engine reuses its buffers).
    func append(_ audioBuffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        if let attachedSession {
            attachedSession.appendAudioBuffer(audioBuffer)
            return
        }
        let bufferSeconds = Double(audioBuffer.frameLength) / max(audioBuffer.format.sampleRate, 1)
        guard waitingSeconds + bufferSeconds <= Self.maximumBufferedSeconds,
              let copiedAudioBuffer = Self.copy(audioBuffer) else { return }
        waitingAudioBuffers.append(copiedAudioBuffer)
        waitingSeconds += bufferSeconds
    }

    /// The session is ready: everything waiting goes to it in order, then
    /// new audio goes straight through.
    func attach(_ transcriptionSession: any BuddyStreamingTranscriptionSession) {
        lock.lock()
        defer { lock.unlock() }
        for waitingAudioBuffer in waitingAudioBuffers {
            transcriptionSession.appendAudioBuffer(waitingAudioBuffer)
        }
        waitingAudioBuffers.removeAll()
        waitingSeconds = 0
        attachedSession = transcriptionSession
    }

    /// The take ended or a new one starts: nothing waits, nothing is attached.
    func reset() {
        lock.lock()
        defer { lock.unlock() }
        waitingAudioBuffers.removeAll()
        waitingSeconds = 0
        attachedSession = nil
    }

    static func copy(_ audioBuffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copiedAudioBuffer = AVAudioPCMBuffer(pcmFormat: audioBuffer.format, frameCapacity: audioBuffer.frameLength) else {
            return nil
        }
        copiedAudioBuffer.frameLength = audioBuffer.frameLength
        let sourceBufferList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: audioBuffer.audioBufferList))
        let destinationBufferList = UnsafeMutableAudioBufferListPointer(copiedAudioBuffer.mutableAudioBufferList)
        for (sourceBuffer, destinationBuffer) in zip(sourceBufferList, destinationBufferList) {
            guard let sourceData = sourceBuffer.mData, let destinationData = destinationBuffer.mData else { continue }
            let byteCount = min(sourceBuffer.mDataByteSize, destinationBuffer.mDataByteSize)
            memcpy(destinationData, sourceData, Int(byteCount))
        }
        return copiedAudioBuffer
    }
}
