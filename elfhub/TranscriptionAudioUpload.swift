//
//  TranscriptionAudioUpload.swift
//  elfhub
//
//  What an upload-based transcription sends (OpenAIAudioTranscriptionSession):
//   - Nothing at all for a silent take: no 100 ms window got louder than
//     near-silence, and a model given silence can only make words up
//     ("Thank you for watching!"). `AudioSilenceGate`.
//   - To OpenAI itself, AAC in an M4A file (32 kbps mono): a minute is about
//     0.24 MB instead of 1.9 MB of WAV, so long takes upload quickly and
//     stay far under the 25 MB limit. Encoded by AVFoundation, no package.
//   - To any other server (Groq, a local Whisper), WAV, which every server
//     takes. Also the fallback if encoding fails.
//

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
        let wavAudioData = BuddyWAVFileBuilder.buildWAVData(fromPCM16MonoAudio: pcm16AudioData, sampleRate: sampleRate)
        return TranscriptionAudioFile(fileData: wavAudioData, filename: "voice-input.wav", mimeType: "audio/wav")
    }

    /// AAC in an M4A file, through a temporary file that's deleted at once
    /// (AVAudioFile only writes to files). Nil if anything fails.
    static func makeM4AData(fromPCM16MonoAudio pcm16AudioData: Data, sampleRate: Int) -> Data? {
        let sampleCount = pcm16AudioData.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return nil }
        let temporaryFileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-voice-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: temporaryFileURL) }

        let didWrite: Bool = {
            // The bit rate is only honoured with the constant strategy (the
            // encoder's own choice ignores it).
            let encoderSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: Double(sampleRate),
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: compressedBitRate,
                AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_Constant,
            ]
            // The file closes (and finishes its header) when it goes out of
            // scope at the end of this closure.
            guard let audioFile = try? AVAudioFile(
                forWriting: temporaryFileURL,
                settings: encoderSettings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            ),
                let floatAudioBuffer = AVAudioPCMBuffer(
                    pcmFormat: audioFile.processingFormat,
                    frameCapacity: AVAudioFrameCount(sampleCount)
                ),
                let floatChannelData = floatAudioBuffer.floatChannelData else { return false }
            floatAudioBuffer.frameLength = AVAudioFrameCount(sampleCount)
            pcm16AudioData.withUnsafeBytes { rawBuffer in
                let samples = rawBuffer.bindMemory(to: Int16.self)
                for sampleIndex in 0..<sampleCount {
                    floatChannelData[0][sampleIndex] = Float(Int16(littleEndian: samples[sampleIndex])) / 32_768
                }
            }
            do {
                try audioFile.write(from: floatAudioBuffer)
                return true
            } catch {
                return false
            }
        }()

        guard didWrite, let m4aAudioData = try? Data(contentsOf: temporaryFileURL), !m4aAudioData.isEmpty else { return nil }
        return m4aAudioData
    }
}
