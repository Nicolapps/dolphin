import Foundation
import SwiftUI

/// What to download: the video, at most at a quality, or only its audio. The app remembers the
/// choice between launches, with `@AppStorage`. Plain data, so not isolated to the main actor.
nonisolated enum DownloadFormat: String, CaseIterable, Identifiable {
    case best
    case p1080
    case p720
    case p480
    case audio

    static let videoFormats: [DownloadFormat] = [.best, .p1080, .p720, .p480]
    static let storageKey = "downloadFormat"

    var id: Self { self }

    var kind: Download.Kind {
        self == .audio ? .audio : .video
    }

    var maxHeight: Int? {
        switch self {
        case .p1080: 1080
        case .p720: 720
        case .p480: 480
        case .best, .audio: nil
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .best: "Best Quality"
        case .p1080: "1080p"
        case .p720: "720p"
        case .p480: "480p"
        case .audio: "Audio Only"
        }
    }

    /// For the format button, where space is short.
    var shortTitle: LocalizedStringKey {
        switch self {
        case .best: "Best"
        case .p1080: "1080p"
        case .p720: "720p"
        case .p480: "480p"
        case .audio: "Audio"
        }
    }

    var systemImage: String {
        self == .audio ? "music.note" : "film"
    }
}

/// Which downloads the library shows.
enum LibraryFilter: String, CaseIterable, Identifiable {
    case all
    case videos
    case audio

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .all: "All Downloads"
        case .videos: "Videos"
        case .audio: "Audio"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "square.grid.2x2"
        case .videos: "film"
        case .audio: "music.note"
        }
    }

    func includes(_ download: Download) -> Bool {
        switch self {
        case .all: true
        case .videos: download.kind == .video
        case .audio: download.kind == .audio
        }
    }
}

/// Sizes and fonts, tuned for each platform: controls and text are smaller on the Mac.
enum Design {
    #if os(macOS)
    static let composerHeight: CGFloat = 40
    static let contentPadding: CGFloat = 24
    static let gridSpacing: CGFloat = 20
    static let gridRowSpacing: CGFloat = 26
    static let cardTitleFont = Font.body.weight(.semibold)
    static let cardDetailFont = Font.callout
    #else
    static let composerHeight: CGFloat = 48
    static let contentPadding: CGFloat = 16
    static let gridSpacing: CGFloat = 14
    static let gridRowSpacing: CGFloat = 22
    static let cardTitleFont = Font.subheadline.weight(.semibold)
    static let cardDetailFont = Font.footnote
    #endif
    static let thumbnailCornerRadius: CGFloat = 12
}
