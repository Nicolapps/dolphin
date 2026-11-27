import CoreGraphics
import Foundation
import Observation

/// One URL the user asked to download, from the moment it's queued until it's removed from the
/// library. Finished downloads are kept between launches (see `LibraryRecord`).
@Observable
final class Download: Identifiable {
    nonisolated enum Kind: String, Codable, CaseIterable, Identifiable {
        case video
        case audio
        var id: Self { self }
    }

    enum State: Equatable {
        case queued
        case running
        case merging
        case finished(URL)
        case failed(String)
        case cancelled

        var isActive: Bool {
            switch self {
            case .queued, .running, .merging: true
            default: false
            }
        }
    }

    let id: String
    let url: String
    let kind: Kind
    let maxHeight: Int?
    let createdAt: Date

    var title: String?
    var uploader: String?
    /// In seconds.
    var duration: Double?
    /// The height of the video, in pixels.
    var height: Int?
    var state: State = .queued
    var status = "Waiting"
    /// The user asked to cancel it, and yt-dlp will stop at its next progress update.
    var isCancelling = false
    /// 0...1 when known.
    var progress: Double?
    var downloadedBytes: Int64?
    /// The expected size of everything being downloaded, then the size of the finished file.
    var totalBytes: Int64?
    /// In bytes per second.
    var speed: Double?
    /// In seconds.
    var timeRemaining: Double?
    var finishedAt: Date?
    /// A frame from the video (or the site's thumbnail for it), at most `Thumbnails.maxPixelSize`.
    var thumbnail: CGImage?
    var log: [String] = []

    /// Whether the app has tried to load the cached thumbnail of a finished download.
    @ObservationIgnored var hasLoadedThumbnail = false

    init(id: String = UUID().uuidString, url: String, kind: Kind, maxHeight: Int?, createdAt: Date = .now) {
        self.id = id
        self.url = url
        self.kind = kind
        self.maxHeight = maxHeight
        self.createdAt = createdAt
    }

    /// The downloaded file, once finished.
    var file: URL? {
        if case .finished(let file) = state { return file }
        return nil
    }

    var errorMessage: String? {
        if case .failed(let message) = state { return message }
        return nil
    }

    /// The site the video is from, for display: "youtube.com".
    var site: String? {
        guard var host = URL(string: url)?.host()?.lowercased() else { return nil }
        for prefix in ["www.", "m.", "mobile."] where host.hasPrefix(prefix) {
            host.removeFirst(prefix.count)
            break
        }
        return host
    }

    /// The title once yt-dlp has found it, until then the link.
    var displayTitle: String {
        title ?? url
    }
}
