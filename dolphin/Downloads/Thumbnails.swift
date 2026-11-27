import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes, caches and loads the thumbnails of downloads: the site's own thumbnail when it can be
/// fetched, otherwise a frame from the downloaded video.
///
/// Decoding and encoding images takes a few milliseconds each, so these run off the main actor.
nonisolated enum Thumbnails {
    /// The longest side of a thumbnail, in pixels: enough for a large card on a Retina display.
    static let maxPixelSize = 960

    /// Downloads an image and scales it down, or returns nil if it isn't there or isn't an image.
    @concurrent
    static func fetch(_ url: URL) async -> CGImage? {
        let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 20)
        guard let result = try? await URLSession.shared.data(for: request) else { return nil }
        if let response = result.1 as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
            return nil
        }
        return image(from: result.0)
    }

    /// A frame from early in the video, past any fade from black at its start.
    @concurrent
    static func frame(of video: URL) async -> CGImage? {
        let asset = AVURLAsset(url: video)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        let seconds = duration.isFinite && duration > 0 ? min(duration * 0.1, 10) : 0
        return try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    @concurrent
    static func load(from file: URL) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    @concurrent
    static func save(_ image: CGImage, to file: URL) async {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            return
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        CGImageDestinationFinalize(destination)
    }

    /// Decodes image data (JPEG, PNG, WebP, …) at most `maxPixelSize` on its longest side.
    private static func image(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
