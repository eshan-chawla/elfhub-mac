//
//  SpeechCaptureTests.swift
//  elfhubTests
//
//  Phase 1 of speech-to-text: the microphone's audio waiting for a session
//  that's still connecting (in order, capped), the resampler's tail at the
//  end of a take, the silence check before an upload, and M4A for OpenAI
//  (WAV for any other server).
//

import AudioToolbox
import AVFoundation
import Foundation
import Testing
@testable import elfhub

@MainActor
struct SpeechCaptureTests {

    /// Records what a session was given, in order.
    private final class RecordingTranscriptionSession: BuddyStreamingTranscriptionSession {
        let finalTranscriptFallbackDelaySeconds: TimeInterval = 1
        private(set) var receivedFirstSamples: [Float] = []
        private(set) var receivedTextBeforeSpeech: String?

        func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
            receivedFirstSamples.append(audioBuffer.floatChannelData?[0][0] ?? .nan)
        }
        func requestFinalTranscript() {}
        func cancel() {}
        func provideTextBeforeSpeech(_ textBeforeSpeech: String) {
            receivedTextBeforeSpeech = textBeforeSpeech
        }
    }

    private func makeAudioBuffer(firstSample: Float, frameCount: AVAudioFrameCount = 4_800, sampleRate: Double = 48_000) -> AVAudioPCMBuffer {
        let audioFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let audioBuffer = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: frameCount)!
        audioBuffer.frameLength = frameCount
        for frameIndex in 0..<Int(frameCount) {
            audioBuffer.floatChannelData![0][frameIndex] = firstSample
        }
        return audioBuffer
    }

    private func makeSinePCM16(seconds: Double, sampleRate: Int, amplitude: Double) -> Data {
        let sampleCount = Int(seconds * Double(sampleRate))
        var pcm16Samples = [Int16](repeating: 0, count: sampleCount)
        for sampleIndex in 0..<sampleCount {
            let sineValue = sin(2 * Double.pi * 440 * Double(sampleIndex) / Double(sampleRate)) * amplitude
            pcm16Samples[sampleIndex] = Int16(sineValue * 32_767)
        }
        return pcm16Samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    // MARK: Microphone first

    @Test func audioHeardWhileConnectingGoesInFirstAndInOrder() {
        let captureFirstAudioBuffer = CaptureFirstAudioBuffer()
        captureFirstAudioBuffer.append(makeAudioBuffer(firstSample: 0.1))
        captureFirstAudioBuffer.append(makeAudioBuffer(firstSample: 0.2))
        #expect(abs(captureFirstAudioBuffer.bufferedSeconds - 0.2) < 0.001)

        let transcriptionSession = RecordingTranscriptionSession()
        captureFirstAudioBuffer.attach(transcriptionSession)
        captureFirstAudioBuffer.append(makeAudioBuffer(firstSample: 0.3))
        #expect(transcriptionSession.receivedFirstSamples == [0.1, 0.2, 0.3])
        #expect(captureFirstAudioBuffer.bufferedSeconds == 0)
    }

    @Test func waitingAudioIsACopyTheEngineCantOverwrite() {
        let captureFirstAudioBuffer = CaptureFirstAudioBuffer()
        let reusedAudioBuffer = makeAudioBuffer(firstSample: 0.1)
        captureFirstAudioBuffer.append(reusedAudioBuffer)
        reusedAudioBuffer.floatChannelData![0][0] = 0.9
        let transcriptionSession = RecordingTranscriptionSession()
        captureFirstAudioBuffer.attach(transcriptionSession)
        #expect(transcriptionSession.receivedFirstSamples == [0.1])
    }

    @Test func atMostThirtySecondsWait() {
        let captureFirstAudioBuffer = CaptureFirstAudioBuffer()
        // 31 one-second buffers.
        var couldEachBufferWait: [Bool] = []
        for _ in 0..<31 {
            couldEachBufferWait.append(captureFirstAudioBuffer.append(makeAudioBuffer(firstSample: 0.1, frameCount: 48_000)))
        }
        #expect(captureFirstAudioBuffer.bufferedSeconds <= CaptureFirstAudioBuffer.maximumBufferedSeconds)
        #expect(couldEachBufferWait.last == false, "the buffer that couldn't wait is reported")
        captureFirstAudioBuffer.reset()
        #expect(captureFirstAudioBuffer.bufferedSeconds == 0)
    }

    @Test func mostSessionsIgnoreTheTextBeforeSpeech() {
        final class PlainSession: BuddyStreamingTranscriptionSession {
            let finalTranscriptFallbackDelaySeconds: TimeInterval = 1
            func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {}
            func requestFinalTranscript() {}
            func cancel() {}
        }
        // Compiles and does nothing: the default.
        PlainSession().provideTextBeforeSpeech("Dear Juniper,")
        let recordingSession = RecordingTranscriptionSession()
        recordingSession.provideTextBeforeSpeech("Dear Juniper,")
        #expect(recordingSession.receivedTextBeforeSpeech == "Dear Juniper,")
    }

    // MARK: The resampler's tail

    @Test func theResamplersTailComesOutAtTheEnd() {
        let audioConverter = BuddyPCM16AudioConverter(targetSampleRate: 16_000)
        var convertedByteCount = 0
        for _ in 0..<10 {
            convertedByteCount += audioConverter.convertToPCM16Data(from: makeAudioBuffer(firstSample: 0.2, frameCount: 1_024))?.count ?? 0
        }
        let tailByteCount = audioConverter.flushRemainingAudio()?.count ?? 0
        // 10 × 1,024 frames at 48 kHz is 3,413 frames at 16 kHz: 6,826 bytes.
        let expectedByteCount = 10 * 1_024 / 3 * 2
        #expect(abs((convertedByteCount + tailByteCount) - expectedByteCount) <= 40)
        // The converter is ready for the next take.
        #expect((audioConverter.convertToPCM16Data(from: makeAudioBuffer(firstSample: 0.2, frameCount: 1_024))?.count ?? 0) > 0)
    }

    // MARK: Uploads

    @Test func aSilentTakeIsNeverUploaded() {
        let silence = Data(count: 16_000 * 2)
        #expect(AudioSilenceGate.isSilent(pcm16MonoAudio: silence, sampleRate: 16_000))
        let faintHum = makeSinePCM16(seconds: 1, sampleRate: 16_000, amplitude: 0.001)
        #expect(AudioSilenceGate.isSilent(pcm16MonoAudio: faintHum, sampleRate: 16_000))
        let speechLevel = makeSinePCM16(seconds: 1, sampleRate: 16_000, amplitude: 0.1)
        #expect(!AudioSilenceGate.isSilent(pcm16MonoAudio: speechLevel, sampleRate: 16_000))
        // One loud 100 ms window is enough.
        var mostlySilent = Data(count: 16_000 * 2)
        mostlySilent.append(makeSinePCM16(seconds: 0.1, sampleRate: 16_000, amplitude: 0.1))
        #expect(!AudioSilenceGate.isSilent(pcm16MonoAudio: mostlySilent, sampleRate: 16_000))
        #expect(AudioSilenceGate.isSilent(pcm16MonoAudio: Data(), sampleRate: 16_000))
    }

    @Test func openAIGetsCompressedAudioAndOtherServersGetWAV() throws {
        // 10 s: the M4A's fixed overhead (about 25 KB) matters little at
        // the length of a real take.
        let speech = makeSinePCM16(seconds: 10, sampleRate: 16_000, amplitude: 0.2)
        let openAIFile = TranscriptionAudioUpload.audioFile(
            fromPCM16MonoAudio: speech,
            sampleRate: 16_000,
            transcriptionsEndpointURL: try #require(URL(string: "https://api.openai.com/v1/audio/transcriptions"))
        )
        #expect(openAIFile.filename == "voice-input.m4a")
        #expect(openAIFile.mimeType == "audio/mp4")
        #expect(openAIFile.fileData.count < speech.count / 4, "AAC is far smaller than the PCM")
        #expect(String(data: openAIFile.fileData.subdata(in: 4..<8), encoding: .ascii) == "ftyp")

        let groqFile = TranscriptionAudioUpload.audioFile(
            fromPCM16MonoAudio: speech,
            sampleRate: 16_000,
            transcriptionsEndpointURL: try #require(URL(string: "https://api.groq.com/openai/v1/audio/transcriptions"))
        )
        #expect(groqFile.filename == "voice-input.wav")
        #expect(groqFile.fileData.count == speech.count + 44)
    }

    private func voiceTemporaryFileNames() -> Set<String> {
        let temporaryFileNames = (try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? []
        return Set(temporaryFileNames.filter { $0.hasPrefix("elfhub-voice-") })
    }

    @Test func aRecordingIsEncodedWithoutWritingAFile() {
        let voiceFilesBefore = voiceTemporaryFileNames()
        let tone = makeSinePCM16(seconds: 1, sampleRate: 16_000, amplitude: 0.2)
        let m4aData = TranscriptionAudioUpload.makeM4AData(fromPCM16MonoAudio: tone, sampleRate: 16_000)
        let wavData = TranscriptionAudioUpload.makeWAVData(fromPCM16MonoAudio: tone, sampleRate: 16_000)
        #expect(m4aData != nil)
        #expect(!wavData.isEmpty)
        #expect(voiceTemporaryFileNames().subtracting(voiceFilesBefore).isEmpty)
    }

    // 10 s, not 1 s: the M4A container has about 25 KB of fixed overhead.
    @Test func theInMemoryM4AIsAValidAACFileMuchSmallerThanTheWAV() throws {
        let tone = makeSinePCM16(seconds: 10, sampleRate: 16_000, amplitude: 0.2)
        let m4aData = try #require(TranscriptionAudioUpload.makeM4AData(fromPCM16MonoAudio: tone, sampleRate: 16_000))
        let wavData = TranscriptionAudioUpload.makeWAVData(fromPCM16MonoAudio: tone, sampleRate: 16_000)
        #expect(String(data: m4aData.subdata(in: 4..<8), encoding: .ascii) == "ftyp")
        #expect(m4aData.count < wavData.count / 4)

        // A file the container never finished (no header boxes) still starts
        // with "ftyp"; only opening it as audio shows it's broken.
        let openedAudioFile = try Self.openAudioFileFromMemory(m4aData)
        defer { AudioFileClose(openedAudioFile) }
        var fileFormat = AudioStreamBasicDescription()
        var fileFormatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        #expect(AudioFileGetProperty(openedAudioFile, kAudioFilePropertyDataFormat, &fileFormatSize, &fileFormat) == noErr)
        #expect(fileFormat.mFormatID == kAudioFormatMPEG4AAC)
        var durationSeconds: Double = 0
        var durationSize = UInt32(MemoryLayout<Double>.size)
        #expect(AudioFileGetProperty(openedAudioFile, kAudioFilePropertyEstimatedDuration, &durationSize, &durationSeconds) == noErr)
        #expect(abs(durationSeconds - 10) < 0.5)
    }

    /// Opens bytes as an audio file, read-only, without a file on disk.
    private static func openAudioFileFromMemory(_ fileBytes: Data) throws -> AudioFileID {
        final class Box { let bytes: Data; init(_ bytes: Data) { self.bytes = bytes } }
        let box = Box(fileBytes)
        // Leaked on purpose for the test's short life: the callbacks need it until the file closes.
        let clientData = Unmanaged.passRetained(box).toOpaque()
        var audioFileID: AudioFileID?
        let status = AudioFileOpenWithCallbacks(
            clientData,
            { clientData, position, requestCount, buffer, actualCount in
                let bytes = Unmanaged<Box>.fromOpaque(clientData).takeUnretainedValue().bytes
                let startIndex = Int(position)
                let readCount = max(0, min(Int(requestCount), bytes.count - startIndex))
                bytes.withUnsafeBytes { rawBuffer in
                    if readCount > 0 { buffer.copyMemory(from: rawBuffer.baseAddress! + startIndex, byteCount: readCount) }
                }
                actualCount.pointee = UInt32(readCount)
                return readCount < Int(requestCount) ? kAudioFileEndOfFileError : noErr
            },
            nil,
            { clientData in Int64(Unmanaged<Box>.fromOpaque(clientData).takeUnretainedValue().bytes.count) },
            nil,
            kAudioFileM4AType,
            &audioFileID
        )
        return try #require(status == noErr ? audioFileID : nil)
    }

    @Test func theWAVHeaderDescribesTheAudio() {
        let tone = makeSinePCM16(seconds: 1, sampleRate: 16_000, amplitude: 0.2)
        let wavData = TranscriptionAudioUpload.makeWAVData(fromPCM16MonoAudio: tone, sampleRate: 16_000)
        #expect(String(data: wavData.subdata(in: 0..<4), encoding: .ascii) == "RIFF")
        #expect(String(data: wavData.subdata(in: 8..<12), encoding: .ascii) == "WAVE")
        #expect(wavData.count == 44 + tone.count)
        let sampleRateBytes = wavData.subdata(in: 24..<28)
        let sampleRateInHeader = sampleRateBytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        #expect(sampleRateInHeader == 16_000)
    }
}
