//
//  ChatAttachmentImageSafety.swift
//  elfhub
//
//  An attached image is limited by pixels as well as bytes: a small PNG can
//  claim to be 50,000 × 50,000 and ask for gigabytes when decoded. Its size
//  is read from the file's header (nothing decoded), and an image over 100
//  megapixels is refused at intake, and never sized or thumbnailed later
//  either (a chat file edited by hand could point at one). Thumbnails come
//  from ImageIO's thumbnail maker, at most 160 pixels on the long edge.
//

import CoreGraphics
import Foundation
import ImageIO

nonisolated enum ChatAttachmentImageSafety {
    /// About a 10,000 × 10,000 photo: more than any camera or screenshot.
    static let maximumPixelCount = 100_000_000
    static let maximumMegapixels = maximumPixelCount / 1_000_000
    /// A chip's picture is 28 points: 160 pixels is plenty on any screen.
    static let thumbnailMaximumPixelSize = 160

    /// The source, told not to keep decoded pixels around.
    private static func imageSource(fromImageData imageData: Data) -> CGImageSource? {
        CGImageSourceCreateWithData(imageData as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    /// The first image's size from its header, without decoding it.
    static func pixelSize(ofImageData imageData: Data) -> (widthInPixels: Int, heightInPixels: Int)? {
        guard let imageSource = imageSource(fromImageData: imageData) else { return nil }
        return pixelSize(of: imageSource)
    }

    static func pixelSize(of imageSource: CGImageSource) -> (widthInPixels: Int, heightInPixels: Int)? {
        guard let imageProperties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
              let widthInPixels = imageProperties[kCGImagePropertyPixelWidth] as? Int,
              let heightInPixels = imageProperties[kCGImagePropertyPixelHeight] as? Int,
              widthInPixels > 0, heightInPixels > 0 else { return nil }
        return (widthInPixels, heightInPixels)
    }

    static func isWithinPixelLimit(widthInPixels: Int, heightInPixels: Int) -> Bool {
        let (pixelCount, overflowed) = widthInPixels.multipliedReportingOverflow(by: heightInPixels)
        return !overflowed && pixelCount <= maximumPixelCount
    }

    /// False for an image over the limit, and for one whose size can't be read.
    static func isWithinPixelLimit(imageData: Data) -> Bool {
        guard let pixelSize = pixelSize(ofImageData: imageData) else { return false }
        return isWithinPixelLimit(widthInPixels: pixelSize.widthInPixels, heightInPixels: pixelSize.heightInPixels)
    }

    /// A small upright picture for a chip; nil for an image over the pixel
    /// limit or one that can't be decoded. Can take a moment on a big
    /// photo: call it off the main thread.
    static func thumbnail(fromImageData imageData: Data, maximumPixelSize: Int = thumbnailMaximumPixelSize) -> CGImage? {
        guard let imageSource = imageSource(fromImageData: imageData),
              let pixelSize = pixelSize(of: imageSource),
              isWithinPixelLimit(widthInPixels: pixelSize.widthInPixels, heightInPixels: pixelSize.heightInPixels) else { return nil }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        return CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbnailOptions as CFDictionary)
    }
}
