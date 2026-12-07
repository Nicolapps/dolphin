import Foundation
import LinkPresentation
import SwiftUI
#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
#else
import UIKit
typealias PlatformImage = UIImage
#endif

/// What a link leads to, as Messages shows it: the page's title and image. The share sheet shows
/// it above the options, and the composer in its field in place of the link.
struct LinkPreview {
    let link: URL
    var title: String?
    var image: PlatformImage?

    /// Loads the page's title and image. Nil if the page couldn't be read, or has neither.
    static func load(_ link: URL) async -> LinkPreview? {
        let provider = LPMetadataProvider()
        provider.timeout = 10
        guard let metadata = try? await provider.startFetchingMetadata(for: link) else { return nil }
        var preview = LinkPreview(link: link, title: metadata.title)
        if let imageProvider = metadata.imageProvider ?? metadata.iconProvider {
            preview.image = await image(from: imageProvider)
        }
        guard preview.title != nil || preview.image != nil else { return nil }
        return preview
    }

    nonisolated private static func image(from provider: NSItemProvider) async -> PlatformImage? {
        await withCheckedContinuation { (continuation: CheckedContinuation<PlatformImage?, Never>) in
            _ = provider.loadObject(ofClass: PlatformImage.self) { image, _ in
                continuation.resume(returning: image as? PlatformImage)
            }
        }
    }
}

extension Image {
    init(platformImage image: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: image)
        #else
        self.init(uiImage: image)
        #endif
    }
}

extension URL {
    /// The site, as people say it: youtube.com rather than www.youtube.com.
    var displayHost: String {
        let host = host() ?? absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
