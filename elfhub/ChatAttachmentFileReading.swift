//
//  ChatAttachmentFileReading.swift
//  elfhub
//
//  Reads a dropped, pasted or picked file for the composer, safely. A
//  symlink is followed to the file it points at, which is held to the limit;
//  only an ordinary file is read — never a pipe, a device or a socket, where
//  a read could wait or run forever; a cloud file that isn't on this Mac yet
//  (iCloud, or another cloud folder's "dataless" file) is refused rather
//  than downloaded; and no more than one byte past the limit is ever read.
//  Slow on a big file or a network volume: ChatAttachmentIntake calls it off
//  the main thread.
//

import Darwin
import Foundation

nonisolated enum ChatAttachmentFileReading {
    enum Failure: Error, Equatable, Sendable {
        case isDirectory
        /// A pipe, a device, a socket (or a link to one).
        case notARegularFile
        /// In iCloud or another cloud folder, not downloaded to this Mac.
        case notDownloaded
        case tooLarge
        case unreadable
    }

    struct ReadFile: Equatable, Sendable {
        let data: Data
        /// The file that was read, symlinks followed: what its preview opens.
        let resolvedFileURL: URL
    }

    /// A file whose content isn't on this Mac: reading it would start a
    /// download, so it's refused instead.
    static func isPlaceholderNotYetDownloaded(
        isUbiquitousItem: Bool,
        downloadingStatus: URLUbiquitousItemDownloadingStatus?,
        fileFlags: UInt32
    ) -> Bool {
        if fileFlags & UInt32(SF_DATALESS) != 0 { return true }
        return isUbiquitousItem && downloadingStatus == .notDownloaded
    }

    static func readRegularFile(at fileURL: URL, maximumByteCount: Int) -> Result<ReadFile, Failure> {
        let resolvedFileURL = fileURL.resolvingSymlinksInPath()
        let resolvedFilePath = resolvedFileURL.path
        var fileStatus = stat()
        guard lstat(resolvedFilePath, &fileStatus) == 0 else { return .failure(.unreadable) }
        let fileType = fileStatus.st_mode & S_IFMT
        if fileType == S_IFDIR { return .failure(.isDirectory) }
        let cloudResourceValues = try? resolvedFileURL.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        if isPlaceholderNotYetDownloaded(
            isUbiquitousItem: cloudResourceValues?.isUbiquitousItem ?? false,
            downloadingStatus: cloudResourceValues?.ubiquitousItemDownloadingStatus,
            fileFlags: fileStatus.st_flags
        ) {
            return .failure(.notDownloaded)
        }
        guard fileType == S_IFREG else { return .failure(.notARegularFile) }
        guard fileStatus.st_size <= off_t(maximumByteCount) else { return .failure(.tooLarge) }

        // O_NONBLOCK: a file swapped for a pipe since the check above can't
        // make opening it wait for a writer. O_NOFOLLOW: nor for a symlink.
        let fileDescriptor = open(resolvedFilePath, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fileDescriptor >= 0 else { return .failure(.unreadable) }
        let fileHandle = FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: true)
        // What was opened is checked again: it must still be an ordinary file on this Mac.
        var openedFileStatus = stat()
        guard fstat(fileDescriptor, &openedFileStatus) == 0 else { return .failure(.unreadable) }
        guard openedFileStatus.st_mode & S_IFMT == S_IFREG else { return .failure(.notARegularFile) }
        if openedFileStatus.st_flags & UInt32(SF_DATALESS) != 0 { return .failure(.notDownloaded) }
        // An ordinary file reads the same either way; blocking keeps the read whole.
        let fileStatusFlags = fcntl(fileDescriptor, F_GETFL)
        if fileStatusFlags >= 0 {
            _ = fcntl(fileDescriptor, F_SETFL, fileStatusFlags & ~O_NONBLOCK)
        }
        do {
            // One byte more than the limit says whether it grew past it since the size was read.
            let fileData = try fileHandle.read(upToCount: maximumByteCount + 1) ?? Data()
            guard fileData.count <= maximumByteCount else { return .failure(.tooLarge) }
            return .success(ReadFile(data: fileData, resolvedFileURL: resolvedFileURL))
        } catch {
            return .failure(.unreadable)
        }
    }
}
