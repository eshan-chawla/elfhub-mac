//
//  HandsFreeVoiceProcessingMicrophone.swift
//  elfhub
//
//  The microphone hands-free mode keeps open: its own AVAudioEngine, with
//  the system's voice processing (echo cancelling) switched on when asked,
//  so a reply playing on the Mac's speakers is taken out of what the
//  microphone hears. Per the SDK (AVAudioIONode.setVoiceProcessingEnabled):
//  it can only be switched while the engine is stopped, it puts the input
//  and output nodes in voice-processing mode together, and it works only
//  while the engine renders to the audio device — so the engine's output
//  side runs too, silently. Voice processing ducks "other audio" by default,
//  and to it the Elf's own voice is other audio: ducking is set to its
//  minimum, without advanced ducking.
//
//  Each buffer is cut to its first channel (voice processing can hand out
//  several; the first is the processed one) and copied into a ring made
//  when the microphone opens (`HandsFreeAudioRing`): the audio thread
//  allocates nothing. A dispatch source wakes the main actor, which drains
//  the ring and makes the buffers, in order. A route change (headphones plugged in or out, the
//  input device switched) stops the engine; it is started again with the
//  same settings, and if that fails the session hears that the microphone
//  stopped.
//
//  Never opened in the unit-test host.
//

import AVFoundation
import CoreAudio
import Foundation
import os

enum HandsFreeMicrophoneError: LocalizedError {
    case notInTheUnitTestHost
    case noInputDevice

    var errorDescription: String? {
        switch self {
        case .notInTheUnitTestHost:
            return "The microphone isn't opened in the unit-test host."
        case .noInputDevice:
            return String(localized: "No microphone was found.", comment: "Error when hands-free listening finds no microphone.")
        }
    }
}

@MainActor
final class HandsFreeVoiceProcessingMicrophone: HandsFreeMicrophone {
    private var audioEngine: AVAudioEngine?
    /// Wakes the main actor to drain the ring; `add(data:)` allocates nothing.
    private var audioArrivalSource: DispatchSourceUserDataAdd?
    private var configurationChangeObserver: NSObjectProtocol?
    private var onAudio: (@MainActor (AVAudioPCMBuffer) -> Void)?
    private var isEchoCancellingRequested = false
    var onStoppedUnexpectedly: (() -> Void)?
    /// Started again after a route change; with whether echo cancelling is on.
    var onRestartedAfterRouteChange: ((_ echoCancellingIsOn: Bool) -> Void)?

    var isOpen: Bool { audioEngine != nil }

    func open(requestingEchoCancelling: Bool, onAudio: @escaping @MainActor (AVAudioPCMBuffer) -> Void) throws -> Bool {
        close()
        guard !CompanionManager.isRunningUnitTests else { throw HandsFreeMicrophoneError.notInTheUnitTestHost }
        isEchoCancellingRequested = requestingEchoCancelling
        self.onAudio = onAudio
        do {
            return try startEngine()
        } catch {
            self.onAudio = nil
            throw error
        }
    }

    func close() {
        if let configurationChangeObserver {
            NotificationCenter.default.removeObserver(configurationChangeObserver)
            self.configurationChangeObserver = nil
        }
        if let audioEngine {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        audioEngine = nil
        audioArrivalSource?.cancel()
        audioArrivalSource = nil
        onAudio = nil
    }

    /// A fresh engine every time: voice processing can only be switched while it's stopped.
    private func startEngine() throws -> Bool {
        let newAudioEngine = AVAudioEngine()
        let inputNode = newAudioEngine.inputNode
        var echoCancellingIsOn = false
        if isEchoCancellingRequested {
            do {
                try inputNode.setVoiceProcessingEnabled(true)
                echoCancellingIsOn = inputNode.isVoiceProcessingEnabled
            } catch {
                companionLogger.info("Hands-free: echo cancelling isn't available (\(error.localizedDescription, privacy: .public))")
                echoCancellingIsOn = false
            }
            if echoCancellingIsOn {
                inputNode.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                    enableAdvancedDucking: false,
                    duckingLevel: .min
                )
                // Voice processing needs the output side rendering: the mixer
                // is connected to the output and plays nothing.
                newAudioEngine.mainMixerNode.outputVolume = 0
            }
        }

        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputFormat.sampleRate, channels: 1, interleaved: false)
        else {
            throw HandsFreeMicrophoneError.noInputDevice
        }
        // Two seconds of audio waiting at most; the main actor drains it every few milliseconds.
        let audioRing = HandsFreeAudioRing(
            sampleCapacity: Int(inputFormat.sampleRate * 2),
            chunkCapacity: 256
        )
        let newAudioArrivalSource = DispatchSource.makeUserDataAddSource(queue: .main)
        newAudioArrivalSource.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                for drainedChunk in audioRing.drainChunks() {
                    guard let monoBuffer = Self.pcmBuffer(from: drainedChunk, monoFormat: monoFormat) else { continue }
                    self?.onAudio?(monoBuffer)
                }
            }
        }
        newAudioArrivalSource.resume()
        inputNode.installTap(
            onBus: 0,
            bufferSize: 1024,
            format: inputFormat,
            block: Self.makeTapBlock(audioRing: audioRing, audioArrivalSource: newAudioArrivalSource)
        )
        newAudioEngine.prepare()
        do {
            try newAudioEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            newAudioArrivalSource.cancel()
            throw error
        }
        audioArrivalSource = newAudioArrivalSource
        audioEngine = newAudioEngine
        configurationChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: newAudioEngine,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartAfterConfigurationChange() }
        }
        companionLogger.info("Hands-free: microphone open, echo cancelling \(echoCancellingIsOn ? "on" : "off", privacy: .public)")
        return echoCancellingIsOn
    }

    private func restartAfterConfigurationChange() {
        guard let onAudio else { return }
        let keptOnAudio = onAudio
        close()
        self.onAudio = keptOnAudio
        do {
            let echoCancellingIsOn = try startEngine()
            // The output may now be speakers: the session checks its echo plan again.
            onRestartedAfterRouteChange?(echoCancellingIsOn)
        } catch {
            self.onAudio = nil
            onStoppedUnexpectedly?()
        }
    }

    /// Runs on the audio thread: copies the first channel into the ring
    /// (made beforehand) and wakes the main actor. Allocates nothing.
    nonisolated private static func makeTapBlock(
        audioRing: HandsFreeAudioRing,
        audioArrivalSource: DispatchSourceUserDataAdd
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let sourceChannels = buffer.floatChannelData else { return }
            if audioRing.write(sourceChannels[0], count: Int(buffer.frameLength)) {
                audioArrivalSource.add(data: 1)
            }
        }
    }

    /// On the main actor: one drained chunk as a mono buffer.
    nonisolated static func pcmBuffer(from samples: [Float], monoFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let monoBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(max(samples.count, 1))),
              let destinationChannels = monoBuffer.floatChannelData else { return nil }
        monoBuffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { samplePointer in
            if let sampleAddress = samplePointer.baseAddress {
                destinationChannels[0].update(from: sampleAddress, count: samples.count)
            }
        }
        return monoBuffer
    }

    // MARK: Headphones

    /// Whether replies play into headphones, read from the default output.
    func isOutputLikelyHeadphones() -> Bool {
        guard let outputDeviceIdentifier = Self.defaultOutputDeviceIdentifier() else { return false }
        return Self.outputCountsAsHeadphones(
            transportType: Self.uint32Property(kAudioDevicePropertyTransportType, scope: kAudioObjectPropertyScopeGlobal, of: outputDeviceIdentifier),
            dataSource: Self.uint32Property(kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput, of: outputDeviceIdentifier)
        )
    }

    /// Pure: headphones only when the output reports its headphones source
    /// ('hdpn': the built-in jack, or a device that says so). A Bluetooth
    /// output may be a speaker, so on its own it counts as speakers; so does
    /// anything unknown.
    nonisolated static func outputCountsAsHeadphones(transportType: UInt32?, dataSource: UInt32?) -> Bool {
        let headphonesDataSource: UInt32 = 0x6864_706E
        guard transportType != nil else { return false }
        return dataSource == headphonesDataSource
    }

    private static func defaultOutputDeviceIdentifier() -> AudioDeviceID? {
        let deviceIdentifier = uint32Property(
            kAudioHardwarePropertyDefaultOutputDevice,
            scope: kAudioObjectPropertyScopeGlobal,
            of: AudioObjectID(kAudioObjectSystemObject)
        )
        return deviceIdentifier.flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
    }

    private static func uint32Property(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope, of objectIdentifier: AudioObjectID) -> UInt32? {
        var propertyAddress = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(objectIdentifier, &propertyAddress) else { return nil }
        var value: UInt32 = 0
        var valueSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectIdentifier, &propertyAddress, 0, nil, &valueSize, &value)
        return status == noErr ? value : nil
    }
}

/// Samples handed from the audio thread to the main actor without the audio
/// thread allocating anything: the storage is made once, when the microphone
/// opens; a chunk that doesn't fit is dropped whole (and counted), never cut.
/// One writer (the audio thread) and one reader (the main actor), under an
/// unfair lock held only for a copy.
nonisolated final class HandsFreeAudioRing: @unchecked Sendable {
    private let sampleCapacity: Int
    private let chunkCapacity: Int
    private let sampleStorage: UnsafeMutablePointer<Float>
    private let chunkLengthStorage: UnsafeMutablePointer<Int>
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var nextSampleWriteIndex = 0
    private var nextSampleReadIndex = 0
    private var storedSampleCount = 0
    private var nextChunkWriteIndex = 0
    private var nextChunkReadIndex = 0
    private var storedChunkCount = 0
    private var droppedChunks = 0

    init(sampleCapacity: Int, chunkCapacity: Int) {
        self.sampleCapacity = max(sampleCapacity, 1)
        self.chunkCapacity = max(chunkCapacity, 1)
        sampleStorage = UnsafeMutablePointer<Float>.allocate(capacity: self.sampleCapacity)
        sampleStorage.initialize(repeating: 0, count: self.sampleCapacity)
        chunkLengthStorage = UnsafeMutablePointer<Int>.allocate(capacity: self.chunkCapacity)
        chunkLengthStorage.initialize(repeating: 0, count: self.chunkCapacity)
        lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    deinit {
        sampleStorage.deallocate()
        chunkLengthStorage.deallocate()
        lock.deallocate()
    }

    /// Chunks dropped because the ring was full.
    var droppedChunkCount: Int {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return droppedChunks
    }

    /// The audio thread: copies a chunk in. False when it was dropped.
    func write(_ samples: UnsafePointer<Float>, count sampleCount: Int) -> Bool {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        guard sampleCount > 0 else { return false }
        guard storedChunkCount < chunkCapacity, storedSampleCount + sampleCount <= sampleCapacity else {
            droppedChunks += 1
            return false
        }
        let samplesBeforeTheEnd = min(sampleCount, sampleCapacity - nextSampleWriteIndex)
        (sampleStorage + nextSampleWriteIndex).update(from: samples, count: samplesBeforeTheEnd)
        if samplesBeforeTheEnd < sampleCount {
            sampleStorage.update(from: samples + samplesBeforeTheEnd, count: sampleCount - samplesBeforeTheEnd)
        }
        nextSampleWriteIndex = (nextSampleWriteIndex + sampleCount) % sampleCapacity
        storedSampleCount += sampleCount
        chunkLengthStorage[nextChunkWriteIndex] = sampleCount
        nextChunkWriteIndex = (nextChunkWriteIndex + 1) % chunkCapacity
        storedChunkCount += 1
        return true
    }

    /// The main actor: every stored chunk, oldest first; the ring is empty after.
    func drainChunks() -> [[Float]] {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        var drainedChunks: [[Float]] = []
        drainedChunks.reserveCapacity(storedChunkCount)
        while storedChunkCount > 0 {
            let chunkLength = chunkLengthStorage[nextChunkReadIndex]
            var chunk = [Float](repeating: 0, count: chunkLength)
            for sampleOffset in 0..<chunkLength {
                chunk[sampleOffset] = sampleStorage[(nextSampleReadIndex + sampleOffset) % sampleCapacity]
            }
            drainedChunks.append(chunk)
            nextSampleReadIndex = (nextSampleReadIndex + chunkLength) % sampleCapacity
            storedSampleCount -= chunkLength
            nextChunkReadIndex = (nextChunkReadIndex + 1) % chunkCapacity
            storedChunkCount -= 1
        }
        return drainedChunks
    }
}
