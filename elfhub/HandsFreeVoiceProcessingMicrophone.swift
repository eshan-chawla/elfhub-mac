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
//  several; the first is the processed one) and copied, then handed to the
//  main actor in order. A route change (headphones plugged in or out, the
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
            return "No microphone was found."
        }
    }
}

@MainActor
final class HandsFreeVoiceProcessingMicrophone: HandsFreeMicrophone {
    private var audioEngine: AVAudioEngine?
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
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat, block: Self.makeTapBlock(monoFormat: monoFormat) { [weak self] monoBuffer in
            self?.onAudio?(monoBuffer)
        })
        newAudioEngine.prepare()
        do {
            try newAudioEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw error
        }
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

    /// Runs on the audio thread: copies the first channel and hands it to the main actor, in order.
    nonisolated private static func makeTapBlock(
        monoFormat: AVAudioFormat,
        deliver: @escaping @MainActor (AVAudioPCMBuffer) -> Void
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let monoBuffer = firstChannelCopy(of: buffer, monoFormat: monoFormat) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { deliver(monoBuffer) }
            }
        }
    }

    nonisolated static func firstChannelCopy(of buffer: AVAudioPCMBuffer, monoFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let sourceChannels = buffer.floatChannelData,
              let monoBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
              let destinationChannels = monoBuffer.floatChannelData else { return nil }
        monoBuffer.frameLength = buffer.frameLength
        memcpy(destinationChannels[0], sourceChannels[0], Int(buffer.frameLength) * MemoryLayout<Float>.size)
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
