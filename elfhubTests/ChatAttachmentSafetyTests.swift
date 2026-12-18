//
//  ChatAttachmentSafetyTests.swift
//  elfhubTests
//
//  A hostile file can't crash or hang elfhub: an image's pixel count is read
//  from its header and a huge one refused before anything decodes it,
//  thumbnails are bounded, and a Word file that unpacks to more than its cap
//  (a zip bomb) is refused from its zip's central directory before it's
//  opened. Every fixture — a PNG header claiming a huge size, a zip whose
//  directory claims hundreds of megabytes — is made here, in memory.
//

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import elfhub

struct ChatAttachmentSafetyTests {

    // MARK: - Fixtures (made in the test, never a real file)

    /// The CRC-32 a PNG chunk and a zip entry carry.
    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func bigEndianBytes(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
    }

    private static func littleEndianBytes(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 24 & 0xFF)]
    }

    private static func littleEndianBytes(_ value: UInt16) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)]
    }

    private static func pngChunk(type chunkType: String, payload: [UInt8]) -> [UInt8] {
        let typeAndPayload = Array(chunkType.utf8) + payload
        return bigEndianBytes(UInt32(payload.count)) + typeAndPayload + bigEndianBytes(crc32(typeAndPayload))
    }

    /// A PNG whose header says it is `widthInPixels` × `heightInPixels`,
    /// with 2 MB of data behind it — a few megabytes is what such an image
    /// of one colour really packs to, and ImageIO reads the header of a file
    /// that size (it ignores a far tinier one). Decoding it would ask for
    /// gigabytes.
    static func makePNGHeaderClaiming(widthInPixels: UInt32, heightInPixels: UInt32) -> Data {
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        // 8 bits a channel, RGBA, deflate, no filter, no interlace.
        let headerPayload = bigEndianBytes(widthInPixels) + bigEndianBytes(heightInPixels) + [8, 6, 0, 0, 0]
        let pixelDataStandIn: [UInt8] = [0x78, 0x9C] + [UInt8](repeating: 0, count: 2_000_000)
        let pngBytes = pngSignature
            + pngChunk(type: "IHDR", payload: headerPayload)
            + pngChunk(type: "IDAT", payload: pixelDataStandIn)
            + pngChunk(type: "IEND", payload: [])
        return Data(pngBytes)
    }

    static func makePNGData(widthInPixels: Int, heightInPixels: Int) -> Data {
        let drawingContext = CGContext(
            data: nil,
            width: widthInPixels,
            height: heightInPixels,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        drawingContext.setFillColor(CGColor(gray: 0.5, alpha: 1))
        drawingContext.fill(CGRect(x: 0, y: 0, width: widthInPixels / 2, height: heightInPixels / 2))
        let pngData = NSMutableData()
        let imageDestination = CGImageDestinationCreateWithData(pngData as CFMutableData, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(imageDestination, drawingContext.makeImage()!, nil)
        CGImageDestinationFinalize(imageDestination)
        return pngData as Data
    }

    /// One entry of a hand-made zip: its name, what its directory record
    /// claims, and the bytes actually stored.
    struct ZipEntryFixture {
        var name: String
        var storedBytes: [UInt8]
        var claimedUncompressedSize: UInt32
        var compressionMethod: UInt16 = 8
    }

    /// A zip archive (local headers, data, central directory, end record)
    /// whose central directory says what each fixture claims.
    static func makeZipData(entries: [ZipEntryFixture], claimedEntryCount: UInt16? = nil) -> Data {
        var archiveBytes: [UInt8] = []
        var centralDirectoryBytes: [UInt8] = []
        for entry in entries {
            let localHeaderOffset = UInt32(archiveBytes.count)
            let nameBytes = Array(entry.name.utf8)
            let entryCRC = crc32(entry.storedBytes)
            archiveBytes += littleEndianBytes(UInt32(0x0403_4B50))
            archiveBytes += littleEndianBytes(UInt16(20)) // version needed
            archiveBytes += littleEndianBytes(UInt16(0)) // flags
            archiveBytes += littleEndianBytes(entry.compressionMethod)
            archiveBytes += littleEndianBytes(UInt16(0)) + littleEndianBytes(UInt16(0)) // time, date
            archiveBytes += littleEndianBytes(entryCRC)
            archiveBytes += littleEndianBytes(UInt32(entry.storedBytes.count))
            archiveBytes += littleEndianBytes(entry.claimedUncompressedSize)
            archiveBytes += littleEndianBytes(UInt16(nameBytes.count))
            archiveBytes += littleEndianBytes(UInt16(0)) // extra length
            archiveBytes += nameBytes
            archiveBytes += entry.storedBytes

            centralDirectoryBytes += littleEndianBytes(UInt32(0x0201_4B50))
            centralDirectoryBytes += littleEndianBytes(UInt16(20)) // version made by
            centralDirectoryBytes += littleEndianBytes(UInt16(20)) // version needed
            centralDirectoryBytes += littleEndianBytes(UInt16(0)) // flags
            centralDirectoryBytes += littleEndianBytes(entry.compressionMethod)
            centralDirectoryBytes += littleEndianBytes(UInt16(0)) + littleEndianBytes(UInt16(0)) // time, date
            centralDirectoryBytes += littleEndianBytes(entryCRC)
            centralDirectoryBytes += littleEndianBytes(UInt32(entry.storedBytes.count))
            centralDirectoryBytes += littleEndianBytes(entry.claimedUncompressedSize)
            centralDirectoryBytes += littleEndianBytes(UInt16(nameBytes.count))
            centralDirectoryBytes += littleEndianBytes(UInt16(0)) // extra length
            centralDirectoryBytes += littleEndianBytes(UInt16(0)) // comment length
            centralDirectoryBytes += littleEndianBytes(UInt16(0)) // disk number
            centralDirectoryBytes += littleEndianBytes(UInt16(0)) // internal attributes
            centralDirectoryBytes += littleEndianBytes(UInt32(0)) // external attributes
            centralDirectoryBytes += littleEndianBytes(localHeaderOffset)
            centralDirectoryBytes += nameBytes
        }
        let centralDirectoryOffset = UInt32(archiveBytes.count)
        archiveBytes += centralDirectoryBytes
        let entryCount = claimedEntryCount ?? UInt16(entries.count)
        archiveBytes += littleEndianBytes(UInt32(0x0605_4B50))
        archiveBytes += littleEndianBytes(UInt16(0)) + littleEndianBytes(UInt16(0)) // disk numbers
        archiveBytes += littleEndianBytes(entryCount) + littleEndianBytes(entryCount)
        archiveBytes += littleEndianBytes(UInt32(centralDirectoryBytes.count))
        archiveBytes += littleEndianBytes(centralDirectoryOffset)
        archiveBytes += littleEndianBytes(UInt16(0)) // comment length
        return Data(archiveBytes)
    }

    static func makeWordDocumentData(_ text: String) throws -> Data {
        let attributedText = NSAttributedString(string: text)
        return try attributedText.data(
            from: NSRange(location: 0, length: attributedText.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]
        )
    }

    // MARK: - Images: pixels, not just bytes

    @Test func anImageClaimingMoreThanTheMegapixelCapIsRefusedBeforeItsDecoded() {
        let hugeImageHeader = Self.makePNGHeaderClaiming(widthInPixels: 30_000, heightInPixels: 30_000)
        #expect(hugeImageHeader.count < ChatAttachmentLimits.maximumImageFileSizeInBytes, "the byte limit alone lets it in")

        let intakeResult = ChatAttachmentIntake.pendingAttachment(fromData: hugeImageHeader, fileName: "bomb.png", kind: .image, originalFileURL: nil)
        #expect(intakeResult == .failure(.tooManyPixels(fileName: "bomb.png")))
        let noticeText = ChatAttachmentIntake.noticeText(for: [.tooManyPixels(fileName: "bomb.png")])
        #expect(noticeText?.contains("bomb.png") == true)
        #expect(noticeText?.contains("100 megapixels") == true)

        #expect(ChatAttachmentIntake.pendingAttachment(fromPastedImageData: hugeImageHeader) == .failure(.tooManyPixels(fileName: "Pasted image.png")))
    }

    @Test func aHugeImageIsNeverSizedOrThumbnailedEvenFromAChatFile() {
        // A chat file edited by hand could point at such an image: sizing and
        // thumbnails check the header too, and give up instead of decoding.
        let hugeImageHeader = Self.makePNGHeaderClaiming(widthInPixels: 50_000, heightInPixels: 40_000)
        #expect(ChatAttachmentImageSafety.pixelSize(ofImageData: hugeImageHeader)?.widthInPixels == 50_000)
        #expect(!ChatAttachmentImageSafety.isWithinPixelLimit(imageData: hugeImageHeader))
        #expect(ChatAttachmentTurnPreparation.jpegDataSized(fromImageData: hugeImageHeader, fitting: .claudeHighResolution) == nil)
        #expect(ChatAttachmentImageSafety.thumbnail(fromImageData: hugeImageHeader) == nil)
    }

    @Test func anOrdinaryImageGetsASmallThumbnail() throws {
        let photoData = Self.makePNGData(widthInPixels: 1_600, heightInPixels: 1_200)
        #expect(ChatAttachmentImageSafety.isWithinPixelLimit(imageData: photoData))
        let thumbnail = try #require(ChatAttachmentImageSafety.thumbnail(fromImageData: photoData))
        #expect(max(thumbnail.width, thumbnail.height) <= ChatAttachmentImageSafety.thumbnailMaximumPixelSize)
    }

    // MARK: - Word files: refused from the zip's directory

    @Test func aWordFileThatUnpacksPastTheCapIsRefusedAtIntakeAndByTheReader() {
        let zipBomb = Self.makeZipData(entries: [
            ZipEntryFixture(name: "[Content_Types].xml", storedBytes: Array(repeating: 0x41, count: 40), claimedUncompressedSize: 40, compressionMethod: 0),
            ZipEntryFixture(name: "word/document.xml", storedBytes: Array(repeating: 0x00, count: 200_000), claimedUncompressedSize: 200_000_000),
        ])
        #expect(ZipArchiveInspector.inspect(zipBomb) == .refused(.unpacksTooLarge))

        let intakeResult = ChatAttachmentIntake.pendingAttachment(fromData: zipBomb, fileName: "report.docx", kind: .wordDocument, originalFileURL: nil)
        #expect(intakeResult == .failure(.unsafeArchive(fileName: "report.docx")))
        #expect(ChatAttachmentIntake.noticeText(for: [.unsafeArchive(fileName: "report.docx")])?.contains("100 MB") == true)

        #expect(AttachedDocumentTextReader.read(data: zipBomb, kind: .wordDocument) == .failure(.unsafeArchive))
    }

    @Test func aZipWithOneEntryCompressedFarTooWellIsRefused() {
        // Under the total cap, but 50 MB from 10 KB: only a bomb packs that well.
        let packedTooWell = Self.makeZipData(entries: [
            ZipEntryFixture(name: "word/document.xml", storedBytes: Array(repeating: 0x00, count: 10_000), claimedUncompressedSize: 50_000_000),
        ])
        #expect(ZipArchiveInspector.inspect(packedTooWell) == .refused(.suspiciousEntry))
    }

    @Test func aZipWithTooManyEntriesOrABrokenDirectoryIsRefused() {
        let manyEntries = (0..<(ZipArchiveInspector.maximumEntryCount + 1)).map { entryNumber in
            ZipEntryFixture(name: "part\(entryNumber).xml", storedBytes: [0x41], claimedUncompressedSize: 1, compressionMethod: 0)
        }
        #expect(ZipArchiveInspector.inspect(Self.makeZipData(entries: manyEntries)) == .refused(.tooManyEntries))

        // The end record says there are more entries than the directory holds.
        let lyingCount = Self.makeZipData(
            entries: [ZipEntryFixture(name: "a.xml", storedBytes: [0x41], claimedUncompressedSize: 1, compressionMethod: 0)],
            claimedEntryCount: 3
        )
        #expect(ZipArchiveInspector.inspect(lyingCount) == .refused(.malformed))

        // An unknown compression method.
        let unknownMethod = Self.makeZipData(entries: [
            ZipEntryFixture(name: "a.xml", storedBytes: [0x41], claimedUncompressedSize: 1, compressionMethod: 99),
        ])
        #expect(ZipArchiveInspector.inspect(unknownMethod) == .refused(.suspiciousEntry))

        // A zip64 size marker: real Word files never need one.
        let zip64Marker = Self.makeZipData(entries: [
            ZipEntryFixture(name: "a.xml", storedBytes: [0x41], claimedUncompressedSize: 0xFFFF_FFFF, compressionMethod: 0),
        ])
        #expect(ZipArchiveInspector.inspect(zip64Marker) == .refused(.unpacksTooLarge))

        #expect(ZipArchiveInspector.inspect(Data("PK\u{3}\u{4} not really a zip".utf8)) == .refused(.malformed))
    }

    @Test func aRealWordFilePassesTheCheckAndIsStillRead() throws {
        let wordDocumentData = try Self.makeWordDocumentData("Agenda\nBudget review")
        #expect(ZipArchiveInspector.inspect(wordDocumentData) == .acceptable)
        #expect(ChatAttachmentIntake.pendingAttachment(fromData: wordDocumentData, fileName: "agenda.docx", kind: .wordDocument, originalFileURL: nil).isSuccess)
        guard case let .success(reading) = AttachedDocumentTextReader.read(data: wordDocumentData, kind: .wordDocument) else {
            Issue.record("a real Word file should be read")
            return
        }
        #expect(reading.units.contains("Budget review"))
    }

    // MARK: - Files from disk: only ordinary files, read within the limit

    private static func makeTemporaryFolder() throws -> URL {
        let folderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("elfhub-attachment-safety-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        return folderURL
    }

    @Test(.timeLimit(.minutes(1))) func aFIFOOrADeviceBehindASymlinkIsRefusedWithoutBeingRead() async throws {
        let folderURL = try Self.makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folderURL) }
        // Reading either would never end: a pipe waits for a writer, /dev/zero never runs out.
        let fifoURL = folderURL.appendingPathComponent("pipe.txt")
        #expect(mkfifo(fifoURL.path, 0o600) == 0)
        let deviceLinkURL = folderURL.appendingPathComponent("zero.txt")
        try FileManager.default.createSymbolicLink(at: deviceLinkURL, withDestinationURL: URL(fileURLWithPath: "/dev/zero"))

        let intakeResults = await ChatAttachmentIntake.pendingAttachments(fromFilesAt: [fifoURL, deviceLinkURL])
        #expect(intakeResults == [
            .failure(.notARegularFile(fileName: "pipe.txt")),
            .failure(.notARegularFile(fileName: "zero.txt")),
        ])
        #expect(ChatAttachmentIntake.noticeText(for: [.notARegularFile(fileName: "pipe.txt")])?.contains("pipe.txt") == true)
    }

    @Test func aSymlinkIsHeldToTheLimitOfTheFileItPointsAt() async throws {
        let folderURL = try Self.makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folderURL) }
        let bigFileURL = folderURL.appendingPathComponent("big.txt")
        try Data(count: ChatAttachmentLimits.maximumDocumentFileSizeInBytes + 100).write(to: bigFileURL)
        let linkToBigFileURL = folderURL.appendingPathComponent("notes.txt")
        try FileManager.default.createSymbolicLink(at: linkToBigFileURL, withDestinationURL: bigFileURL)
        let smallFileURL = folderURL.appendingPathComponent("small.txt")
        try Data("hello".utf8).write(to: smallFileURL)
        let linkToSmallFileURL = folderURL.appendingPathComponent("hello.txt")
        try FileManager.default.createSymbolicLink(at: linkToSmallFileURL, withDestinationURL: smallFileURL)

        let intakeResults = await ChatAttachmentIntake.pendingAttachments(fromFilesAt: [linkToBigFileURL, linkToSmallFileURL])
        #expect(intakeResults.count == 2)
        #expect(intakeResults.first == .failure(.tooLarge(fileName: "notes.txt", limitInBytes: ChatAttachmentLimits.maximumDocumentFileSizeInBytes)))
        guard case let .success(pendingAttachment)? = intakeResults.last else {
            Issue.record("a link to a small ordinary file is taken")
            return
        }
        #expect(pendingAttachment.data == Data("hello".utf8))
        #expect(pendingAttachment.attachment.displayName == "hello.txt")
        // Its preview opens the real file, never the link.
        #expect(pendingAttachment.originalFileURL == smallFileURL.resolvingSymlinksInPath())
    }

    @Test func aFileIsReadNoFurtherThanOneByteOverItsLimit() throws {
        let folderURL = try Self.makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folderURL) }
        let fileURL = folderURL.appendingPathComponent("data.csv")
        try Data(repeating: 0x41, count: 1_000).write(to: fileURL)

        #expect(ChatAttachmentFileReading.readRegularFile(at: fileURL, maximumByteCount: 10) == .failure(.tooLarge))
        let readFile = ChatAttachmentFileReading.readRegularFile(at: fileURL, maximumByteCount: 1_000)
        #expect((try? readFile.get())?.data.count == 1_000)
        #expect(ChatAttachmentFileReading.readRegularFile(at: folderURL, maximumByteCount: 1_000) == .failure(.isDirectory))
        #expect(ChatAttachmentFileReading.readRegularFile(at: folderURL.appendingPathComponent("missing.txt"), maximumByteCount: 1_000) == .failure(.unreadable))
    }

    @Test func aCloudFileNotYetDownloadedIsRefusedWithoutDownloadingIt() {
        #expect(ChatAttachmentFileReading.isPlaceholderNotYetDownloaded(isUbiquitousItem: true, downloadingStatus: .notDownloaded, fileFlags: 0))
        #expect(!ChatAttachmentFileReading.isPlaceholderNotYetDownloaded(isUbiquitousItem: true, downloadingStatus: .current, fileFlags: 0))
        #expect(!ChatAttachmentFileReading.isPlaceholderNotYetDownloaded(isUbiquitousItem: true, downloadingStatus: .downloaded, fileFlags: 0))
        #expect(!ChatAttachmentFileReading.isPlaceholderNotYetDownloaded(isUbiquitousItem: false, downloadingStatus: nil, fileFlags: 0))
        // Other cloud folders (File Provider) leave "dataless" files whose read would download them.
        #expect(ChatAttachmentFileReading.isPlaceholderNotYetDownloaded(isUbiquitousItem: false, downloadingStatus: nil, fileFlags: UInt32(SF_DATALESS)))

        let noticeText = ChatAttachmentIntake.noticeText(for: [.notDownloaded(fileName: "plan.pdf")])
        #expect(noticeText?.contains("plan.pdf") == true)
        #expect(noticeText?.contains("Download it") == true)
    }
}

extension Result {
    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}
