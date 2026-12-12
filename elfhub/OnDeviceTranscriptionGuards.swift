//
//  OnDeviceTranscriptionGuards.swift
//  elfhub
//
//  Guards for speech models running on this Mac (MLX): Whisper's
//  "[BLANK_AUDIO]" is no words, and takes longer than 15 s are decoded in
//  pieces cut at pauses. A fixed cut lands mid-word, and each piece
//  decodes on its own, so the word at the cut came back garbled and a short
//  last piece could decode to nothing; each cut moves to the quietest
//  stretch in the 4 s before the limit, if one is clearly quieter than the
//  audio at the limit. The session (OnDeviceVoiceModelLayers.swift) also
//  skips a silent take and tries an empty answer to speech once more.
//
//  The cutting is ported from OpenWhispr's parakeetSegmentation.js (MIT;
//  see NOTICE).
//

import Foundation

nonisolated enum OnDeviceTranscriptGuards {
    /// Whisper's marker for a stretch with no speech.
    static let blankAudioMarker = "[BLANK_AUDIO]"

    /// The transcript without blank-audio markers, trimmed.
    static func cleanedTranscript(_ transcriptText: String) -> String {
        transcriptText
            .replacingOccurrences(of: blankAudioMarker, with: " ", options: .caseInsensitive)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// Where to cut a long take. Pure.
nonisolated enum PauseAwareAudioSplitter {
    static let maximumSegmentSeconds: Double = 15
    /// How far before the limit a pause is looked for.
    static let searchSeconds: Double = 4
    static let frameSeconds: Double = 0.01
    /// Ten frames (100 ms): long enough that a stop consonant inside a word
    /// doesn't pass for a pause.
    static let pauseFrameCount = 10
    /// A pause must be under half the energy at the limit, or the cut stays
    /// at the limit.
    static let pauseEnergyRatio: Float = 0.5
    /// A remainder this short would decode to nothing, so the last piece
    /// takes it instead.
    static let tailAllowanceSeconds: Double = 0.5

    /// Sample ranges that cover the take in order; each at most 15 s, the
    /// last up to half a second longer.
    static func segmentRanges(of samples: [Float], sampleRate: Int) -> [Range<Int>] {
        let maximumSegmentSampleCount = Int(maximumSegmentSeconds * Double(sampleRate))
        let searchSampleCount = Int(searchSeconds * Double(sampleRate))
        let frameSampleCount = max(1, Int((frameSeconds * Double(sampleRate)).rounded()))
        let tailAllowanceSampleCount = Int(tailAllowanceSeconds * Double(sampleRate))
        // An earlier cut must not cost an extra piece: that would leave a
        // short tail, which is what decodes to nothing.
        let segmentCount = Int((Double(samples.count - tailAllowanceSampleCount) / Double(maximumSegmentSampleCount)).rounded(.up))

        var segmentRanges: [Range<Int>] = []
        var segmentStart = 0
        while samples.count - segmentStart > maximumSegmentSampleCount + tailAllowanceSampleCount {
            let limit = segmentStart + maximumSegmentSampleCount
            let segmentsAfterCut = segmentCount - segmentRanges.count - 1
            let earliestCut = max(
                limit - searchSampleCount,
                samples.count - segmentsAfterCut * maximumSegmentSampleCount - tailAllowanceSampleCount
            )
            let cut = pauseCut(in: samples, from: earliestCut, to: limit, frameSampleCount: frameSampleCount)
            segmentRanges.append(segmentStart..<cut)
            segmentStart = cut
        }
        segmentRanges.append(segmentStart..<samples.count)
        return segmentRanges
    }

    /// The sample to cut at within `from...to`; `to` is the limit.
    private static func pauseCut(in samples: [Float], from: Int, to limit: Int, frameSampleCount: Int) -> Int {
        let frameCount = max(0, (limit - from) / frameSampleCount)
        guard frameCount >= pauseFrameCount else { return limit }
        let frameEnergies: [Float] = (0..<frameCount).map { frameIndex in
            let frameStart = from + frameIndex * frameSampleCount
            var energy: Float = 0
            for sampleIndex in frameStart..<(frameStart + frameSampleCount) {
                energy += samples[sampleIndex] * samples[sampleIndex]
            }
            return energy
        }
        func windowEnergy(startingAt startFrame: Int) -> Float {
            frameEnergies[startFrame..<(startFrame + pauseFrameCount)].reduce(0, +)
        }

        // Windows are summed afresh rather than slid, so equal stretches of
        // silence compare equal; a run of them is cut in its middle, away
        // from the words on either side.
        var quietestEnergy = Float.infinity
        var quietRunStart = 0
        var quietRunEnd = 0
        for windowStart in 0...(frameCount - pauseFrameCount) {
            let energy = windowEnergy(startingAt: windowStart)
            if energy < quietestEnergy {
                quietestEnergy = energy
                quietRunStart = windowStart
                quietRunEnd = windowStart
            } else if energy == quietestEnergy, quietRunEnd == windowStart - 1 {
                quietRunEnd = windowStart
            }
        }
        let energyAtLimit = windowEnergy(startingAt: frameCount - pauseFrameCount)
        guard quietestEnergy < energyAtLimit * pauseEnergyRatio else { return limit }
        return from + ((quietRunStart + quietRunEnd + pauseFrameCount) / 2) * frameSampleCount
    }
}
