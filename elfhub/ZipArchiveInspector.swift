//
//  ZipArchiveInspector.swift
//  elfhub
//
//  Looks inside a zip archive (a .docx is one) without unpacking it, so a
//  file built to unpack to gigabytes — a zip bomb — is refused before the
//  system's Word reader opens it. It reads only the archive's central
//  directory, which lists every entry with its packed and unpacked size,
//  and refuses an archive that would unpack past 100 MB in all, has more
//  than 5,000 entries, has an entry packed far better than real documents
//  pack (over 1,000 to 1), uses an unknown compression method or zip64
//  sizes, or whose directory doesn't hold together.
//
//  Hand-written on purpose: elfhub adds no packages. The sizes are what the
//  archive claims; a Word file whose real data doesn't match its directory
//  is damaged, and the system's reader fails on it.
//

import Foundation

nonisolated enum ZipArchiveInspector {
    enum Verdict: Equatable, Sendable {
        case acceptable
        case refused(RefusalReason)
    }

    enum RefusalReason: Equatable, Sendable {
        /// No end record, or a directory that runs past the file or doesn't
        /// match what the end record says.
        case malformed
        /// Over `maximumTotalUncompressedBytes` once unpacked, or zip64 sizes
        /// (over 4 GB), which no real Word file needs.
        case unpacksTooLarge
        case tooManyEntries
        /// Packed far better than real documents pack, or an unknown method.
        case suspiciousEntry
    }

    /// What every entry together may unpack to.
    static let maximumTotalUncompressedBytes: UInt64 = 100 * 1024 * 1024
    /// Real Word files have a few dozen entries.
    static let maximumEntryCount = 5_000
    /// Deflate tops out near 1,032 to 1; real document XML packs around 10
    /// to 1. Checked only for entries that unpack past 1 MB.
    static let maximumCompressionRatio: UInt64 = 1_000
    static let compressionRatioCheckedAboveBytes: UInt64 = 1024 * 1024

    private static let localFileHeaderSignature: UInt32 = 0x0403_4B50
    private static let centralDirectoryHeaderSignature: UInt32 = 0x0201_4B50
    private static let endOfCentralDirectorySignature: UInt32 = 0x0605_4B50
    private static let endOfCentralDirectoryFixedLength = 22
    private static let centralDirectoryHeaderFixedLength = 46
    /// The end record may be followed by a comment of up to 65,535 bytes.
    private static let maximumArchiveCommentLength = 65_535
    private static let storedCompressionMethod: UInt16 = 0
    private static let deflateCompressionMethod: UInt16 = 8

    /// Whether the data starts like a zip archive ("PK\3\4").
    static func looksLikeZipArchive(_ archiveData: Data) -> Bool {
        archiveData.count >= 4 && readUInt32(archiveData, at: 0) == localFileHeaderSignature
    }

    static func inspect(_ archiveData: Data) -> Verdict {
        guard let endRecordOffset = endOfCentralDirectoryOffset(in: archiveData) else { return .refused(.malformed) }
        let diskNumber = readUInt16(archiveData, at: endRecordOffset + 4)
        let centralDirectoryDiskNumber = readUInt16(archiveData, at: endRecordOffset + 6)
        let entryCountOnThisDisk = readUInt16(archiveData, at: endRecordOffset + 8)
        let totalEntryCount = readUInt16(archiveData, at: endRecordOffset + 10)
        let centralDirectorySize = readUInt32(archiveData, at: endRecordOffset + 12)
        let centralDirectoryOffset = readUInt32(archiveData, at: endRecordOffset + 16)
        // Split archives and zip64 end records: never a real Word file.
        guard diskNumber == 0, centralDirectoryDiskNumber == 0, entryCountOnThisDisk == totalEntryCount else {
            return .refused(.malformed)
        }
        if totalEntryCount == 0xFFFF || centralDirectorySize == 0xFFFF_FFFF || centralDirectoryOffset == 0xFFFF_FFFF {
            return .refused(.unpacksTooLarge)
        }
        guard Int(totalEntryCount) <= maximumEntryCount else { return .refused(.tooManyEntries) }
        let centralDirectoryEnd = Int(centralDirectoryOffset) + Int(centralDirectorySize)
        guard centralDirectoryEnd <= endRecordOffset else { return .refused(.malformed) }

        var totalUncompressedBytes: UInt64 = 0
        var headerOffset = Int(centralDirectoryOffset)
        for _ in 0..<Int(totalEntryCount) {
            guard headerOffset + centralDirectoryHeaderFixedLength <= centralDirectoryEnd,
                  readUInt32(archiveData, at: headerOffset) == centralDirectoryHeaderSignature else {
                return .refused(.malformed)
            }
            let compressionMethod = readUInt16(archiveData, at: headerOffset + 10)
            let compressedSize = readUInt32(archiveData, at: headerOffset + 20)
            let uncompressedSize = readUInt32(archiveData, at: headerOffset + 24)
            let fileNameLength = Int(readUInt16(archiveData, at: headerOffset + 28))
            let extraFieldLength = Int(readUInt16(archiveData, at: headerOffset + 30))
            let fileCommentLength = Int(readUInt16(archiveData, at: headerOffset + 32))
            let localHeaderOffset = readUInt32(archiveData, at: headerOffset + 42)

            // 0xFFFFFFFF means the real size is in a zip64 field: over 4 GB.
            if compressedSize == 0xFFFF_FFFF || uncompressedSize == 0xFFFF_FFFF || localHeaderOffset == 0xFFFF_FFFF {
                return .refused(.unpacksTooLarge)
            }
            guard compressionMethod == storedCompressionMethod || compressionMethod == deflateCompressionMethod else {
                return .refused(.suspiciousEntry)
            }
            guard Int(localHeaderOffset) < Int(centralDirectoryOffset) else { return .refused(.malformed) }
            let uncompressedByteCount = UInt64(uncompressedSize)
            if uncompressedByteCount > compressionRatioCheckedAboveBytes,
               uncompressedByteCount > UInt64(compressedSize) * maximumCompressionRatio {
                return .refused(.suspiciousEntry)
            }
            totalUncompressedBytes += uncompressedByteCount
            if totalUncompressedBytes > maximumTotalUncompressedBytes { return .refused(.unpacksTooLarge) }

            headerOffset += centralDirectoryHeaderFixedLength + fileNameLength + extraFieldLength + fileCommentLength
        }
        guard headerOffset <= centralDirectoryEnd else { return .refused(.malformed) }
        return .acceptable
    }

    /// The end record's position, searched backwards from the end (it may be
    /// followed by a comment).
    private static func endOfCentralDirectoryOffset(in archiveData: Data) -> Int? {
        guard archiveData.count >= endOfCentralDirectoryFixedLength else { return nil }
        let lastPossibleOffset = archiveData.count - endOfCentralDirectoryFixedLength
        let firstPossibleOffset = max(0, lastPossibleOffset - maximumArchiveCommentLength)
        var candidateOffset = lastPossibleOffset
        while candidateOffset >= firstPossibleOffset {
            if readUInt32(archiveData, at: candidateOffset) == endOfCentralDirectorySignature {
                return candidateOffset
            }
            candidateOffset -= 1
        }
        return nil
    }

    /// Little-endian, from the data's own start (a slice's indices may not start at 0).
    private static func readUInt16(_ archiveData: Data, at offset: Int) -> UInt16 {
        let startIndex = archiveData.startIndex + offset
        return UInt16(archiveData[startIndex]) | UInt16(archiveData[startIndex + 1]) << 8
    }

    private static func readUInt32(_ archiveData: Data, at offset: Int) -> UInt32 {
        let startIndex = archiveData.startIndex + offset
        return UInt32(archiveData[startIndex])
            | UInt32(archiveData[startIndex + 1]) << 8
            | UInt32(archiveData[startIndex + 2]) << 16
            | UInt32(archiveData[startIndex + 3]) << 24
    }
}
