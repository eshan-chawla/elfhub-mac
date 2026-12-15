//
//  TranscriptionAudioUpload.swift
//  elfhub
//
//  What an upload-based transcription sends (OpenAIAudioTranscriptionSession):
//   - Nothing at all for a silent take: no 100 ms window got louder than
//     near-silence, and a model given silence can only make words up
//     ("Thank you for watching!"). `AudioSilenceGate`.
//   - To OpenAI itself and to ElevenLabs Scribe's batch endpoint, AAC in an M4A file (32 kbps mono): a minute is about
//     0.24 MB instead of 1.9 MB of WAV, so long takes upload quickly and
//     stay far under the 25 MB limit. Encoded by AudioToolbox into a buffer
//     in memory, no package.
//   - To any other server (Groq, a local Whisper), WAV, which every server
//     takes. Also the fallback if encoding fails.
//   - No recording is ever written to a file.
//

import AudioToolbox
import AVFoundation
import Foundation

/// Whether a take has any sound worth transcribing. Pure, so it can be
/// tested.
nonisolated enum AudioSilenceGate {
    /// Below this (on a 0…1 scale) the loudest 100 ms is near-silence.
    static let silentPeakRootMeanSquare: Float = 0.002
    static let windowSeconds: Double = 0.1

    /// The loudest 100 ms window's root mean square, 0…1.
    static func peakRootMeanSquare(ofPCM16MonoAudio pcm16AudioData: Data, sampleRate: Int) -> Float {
        let sampleCount = pcm16AudioData.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return 0 }
        let windowSampleCount = max(1, Int(Double(sampleRate) * windowSeconds))
        return pcm16AudioData.withUnsafeBytes { rawBuffer -> Float in
            let samples = rawBuffer.bindMemory(to: Int16.self)
            var peakRootMeanSquare: Float = 0
            var windowStartIndex = 0
            while windowStartIndex < sampleCount {
                let windowEndIndex = min(windowStartIndex + windowSampleCount, sampleCount)
                var summedSquares: Float = 0
                for sampleIndex in windowStartIndex..<windowEndIndex {
                    let normalizedSample = Float(Int16(littleEndian: samples[sampleIndex])) / 32_768
                    summedSquares += normalizedSample * normalizedSample
                }
                let windowRootMeanSquare = (summedSquares / Float(windowEndIndex - windowStartIndex)).squareRoot()
                peakRootMeanSquare = max(peakRootMeanSquare, windowRootMeanSquare)
                windowStartIndex = windowEndIndex
            }
            return peakRootMeanSquare
        }
    }

    static func isSilent(pcm16MonoAudio pcm16AudioData: Data, sampleRate: Int) -> Bool {
        peakRootMeanSquare(ofPCM16MonoAudio: pcm16AudioData, sampleRate: sampleRate) < silentPeakRootMeanSquare
    }
}

nonisolated enum TranscriptionAudioUpload {
    static let compressedBitRate = 32_000

    /// Only OpenAI's own servers get compressed audio; a custom or local
    /// server may take only WAV.
    static func prefersCompressedAudio(transcriptionsEndpointURL: URL) -> Bool {
        transcriptionsEndpointURL.host?.lowercased() == "api.openai.com"
    }

    /// The file to upload: M4A when the server takes it and encoding works,
    /// else WAV.
    static func audioFile(
        fromPCM16MonoAudio pcm16AudioData: Data,
        sampleRate: Int,
        transcriptionsEndpointURL: URL
    ) -> TranscriptionAudioFile {
        if prefersCompressedAudio(transcriptionsEndpointURL: transcriptionsEndpointURL),
           let m4aAudioData = makeM4AData(fromPCM16MonoAudio: pcm16AudioData, sampleRate: sampleRate) {
            return TranscriptionAudioFile(fileData: m4aAudioData, filename: "voice-input.m4a", mimeType: "audio/mp4")
        }
        let wavAudioData = makeWAVData(fromPCM16MonoAudio: pcm16AudioData, sampleRate: sampleRate)
        return TranscriptionAudioFile(fileData: wavAudioData, filename: "voice-input.wav", mimeType: "audio/wav")
    }

    /// A 44-byte RIFF header and the samples, in memory.
    static func makeWAVData(fromPCM16MonoAudio pcm16AudioData: Data, sampleRate: Int) -> Data {
        BuddyWAVFileBuilder.buildWAVData(fromPCM16MonoAudio: pcm16AudioData, sampleRate: sampleRate)
    }

    /// The bytes an in-memory "file" grows into while the encoder writes it.
    private final class GrowingFileBytes {
        var bytes = Data()
    }

    /// AAC in an M4A file, built in memory: AudioToolbox writes through
    /// callbacks into a growing buffer, so no file is ever created. Nil if
    /// anything fails.
    static func makeM4AData(fromPCM16MonoAudio pcm16AudioData: Data, sampleRate: Int) -> Data? {
        let sampleCount = pcm16AudioData.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return nil }

        let growingFileBytes = GrowingFileBytes()
        let clientData = Unmanaged.passUnretained(growingFileBytes).toOpaque()

        // The container asks to read, write, learn its size and be resized
        // at arbitrary positions (it goes back to fill in the header).
        let readCallback: AudioFile_ReadProc = { clientData, position, requestCount, buffer, actualCount in
            let fileBytes = Unmanaged<GrowingFileBytes>.fromOpaque(clientData).takeUnretainedValue()
            let startIndex = Int(position)
            guard startIndex <= fileBytes.bytes.count else {
                actualCount.pointee = 0
                return kAudioFileEndOfFileError
            }
            let readCount = min(Int(requestCount), fileBytes.bytes.count - startIndex)
            fileBytes.bytes.withUnsafeBytes { rawBuffer in
                if readCount > 0 {
                    buffer.copyMemory(from: rawBuffer.baseAddress! + startIndex, byteCount: readCount)
                }
            }
            actualCount.pointee = UInt32(readCount)
            return readCount < Int(requestCount) ? kAudioFileEndOfFileError : noErr
        }
        let writeCallback: AudioFile_WriteProc = { clientData, position, requestCount, buffer, actualCount in
            let fileBytes = Unmanaged<GrowingFileBytes>.fromOpaque(clientData).takeUnretainedValue()
            let startIndex = Int(position)
            let endIndex = startIndex + Int(requestCount)
            if fileBytes.bytes.count < endIndex {
                fileBytes.bytes.append(Data(count: endIndex - fileBytes.bytes.count))
            }
            fileBytes.bytes.replaceSubrange(startIndex..<endIndex, with: UnsafeRawBufferPointer(start: buffer, count: Int(requestCount)))
            actualCount.pointee = requestCount
            return noErr
        }
        let getSizeCallback: AudioFile_GetSizeProc = { clientData in
            Int64(Unmanaged<GrowingFileBytes>.fromOpaque(clientData).takeUnretainedValue().bytes.count)
        }
        let setSizeCallback: AudioFile_SetSizeProc = { clientData, size in
            let fileBytes = Unmanaged<GrowingFileBytes>.fromOpaque(clientData).takeUnretainedValue()
            let newSize = Int(size)
            if newSize < fileBytes.bytes.count {
                fileBytes.bytes.removeSubrange(newSize...)
            } else if newSize > fileBytes.bytes.count {
                fileBytes.bytes.append(Data(count: newSize - fileBytes.bytes.count))
            }
            return noErr
        }

        var compressedFormat = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate),
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 0,
            mBytesPerFrame: 0,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        // The callbacks reach the buffer through an unretained pointer, so it
        // must outlive the last call into them, which is the close below.
        defer { withExtendedLifetime(growingFileBytes) {} }

        var audioFileID: AudioFileID?
        guard AudioFileInitializeWithCallbacks(
            clientData, readCallback, writeCallback, getSizeCallback, setSizeCallback,
            kAudioFileM4AType, &compressedFormat, AudioFileFlags(rawValue: 0), &audioFileID
        ) == noErr, let audioFileID else { return nil }
        // Only for the early returns: the success path closes the file itself
        // before reading the bytes.
        var isAudioFileClosed = false
        defer { if !isAudioFileClosed { AudioFileClose(audioFileID) } }

        var extendedAudioFile: ExtAudioFileRef?
        guard ExtAudioFileWrapAudioFileID(audioFileID, true, &extendedAudioFile) == noErr,
              let extendedAudioFile else { return nil }

        // What the samples already are: 16-bit mono, so they go in as they are.
        var sourceFormat = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        guard ExtAudioFileSetProperty(
            extendedAudioFile, kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &sourceFormat
        ) == noErr else {
            ExtAudioFileDispose(extendedAudioFile)
            return nil
        }

        // The bit rate is only honoured with the constant strategy (the
        // encoder's own choice ignores it). Any refusal means no M4A, so the
        // caller sends WAV rather than an unintended bit rate.
        var audioConverter: AudioConverterRef?
        var audioConverterSize = UInt32(MemoryLayout<AudioConverterRef?>.size)
        var constantStrategy = UInt32(kAudioCodecBitRateControlMode_Constant)
        var bitRate = UInt32(compressedBitRate)
        let uInt32Size = UInt32(MemoryLayout<UInt32>.size)
        var noConverterConfiguration: CFArray?
        let applyConverterChanges: () -> Bool = { withUnsafePointer(to: &noConverterConfiguration) { noConfigurationPointer in
            ExtAudioFileSetProperty(
                extendedAudioFile, kExtAudioFileProperty_ConverterConfig,
                UInt32(MemoryLayout<CFArray?>.size), UnsafeRawPointer(noConfigurationPointer)
            ) == noErr
        } }
        guard ExtAudioFileGetProperty(extendedAudioFile, kExtAudioFileProperty_AudioConverter, &audioConverterSize, &audioConverter) == noErr,
              let audioConverter,
              AudioConverterSetProperty(audioConverter, kAudioCodecPropertyBitRateControlMode, uInt32Size, &constantStrategy) == noErr,
              AudioConverterSetProperty(audioConverter, kAudioConverterEncodeBitRate, uInt32Size, &bitRate) == noErr,
              // A nil config makes the file take the converter's changes.
              applyConverterChanges()
        else {
            ExtAudioFileDispose(extendedAudioFile)
            return nil
        }

        // ExtAudioFileWrite only reads its input, so the take isn't copied.
        let didWrite: Bool = pcm16AudioData.withUnsafeBytes { rawBuffer in
            var audioBufferList = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(sampleCount * MemoryLayout<Int16>.size),
                    mData: UnsafeMutableRawPointer(mutating: rawBuffer.baseAddress)
                )
            )
            return ExtAudioFileWrite(extendedAudioFile, UInt32(sampleCount), &audioBufferList) == noErr
        }
        // Disposing flushes the encoder's last packets; closing the audio file
        // is what writes the container's header boxes, so the bytes are only
        // complete after both.
        let didDispose = ExtAudioFileDispose(extendedAudioFile) == noErr
        isAudioFileClosed = true
        let didClose = AudioFileClose(audioFileID) == noErr
        guard didWrite, didDispose, didClose, !growingFileBytes.bytes.isEmpty else { return nil }
        return growingFileBytes.bytes
    }
}
