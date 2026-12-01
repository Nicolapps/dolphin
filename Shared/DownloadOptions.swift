import Foundation

// The options for new downloads, in both the app and the share extension: the composer shows
// them beside the link field, and the share sheet under the shared link.

/// The options for a download: what the composer and the share sheet offer, and which the app
/// remembers between launches.
nonisolated struct DownloadOptions: Codable, Equatable {
    var audioOnly = false
    var subtitles = false
    var resolution = VideoResolution.best
    var h264Only = false

    static let audioOnlyKey = "audioOnly"
    static let subtitlesKey = "subtitles"
    static let resolutionKey = "resolution"
    static let h264OnlyKey = "h264Only"
    private static let keys = [audioOnlyKey, subtitlesKey, resolutionKey, h264OnlyKey]

    /// Where they're kept. On iOS, in the app group, so that the share sheet shows and changes the
    /// composer's options. A Mac extension has no app group: it keeps the options chosen in it,
    /// and sends them with each link.
    static let store: UserDefaults = {
        #if os(iOS)
        UserDefaults(suiteName: SharedInbox.appGroup) ?? .standard
        #else
        .standard
        #endif
    }()

    /// The options as last chosen.
    static var saved: DownloadOptions {
        DownloadOptions(audioOnly: store.bool(forKey: audioOnlyKey),
                        subtitles: store.bool(forKey: subtitlesKey),
                        resolution: VideoResolution(rawValue: store.integer(forKey: resolutionKey)) ?? .best,
                        h264Only: store.bool(forKey: h264OnlyKey))
    }

    func save() {
        let store = Self.store
        store.set(audioOnly, forKey: Self.audioOnlyKey)
        store.set(subtitles, forKey: Self.subtitlesKey)
        store.set(resolution.rawValue, forKey: Self.resolutionKey)
        store.set(h264Only, forKey: Self.h264OnlyKey)
    }

    #if os(iOS)
    /// Moves the options that versions before the share sheet had its own kept in the app's
    /// defaults into the app group's, once. In the app.
    static func moveToAppGroup() {
        let old = UserDefaults.standard
        guard store !== old else { return }
        for key in keys {
            if let value = old.object(forKey: key) {
                if store.object(forKey: key) == nil {
                    store.set(value, forKey: key)
                }
                old.removeObject(forKey: key)
            }
        }
    }
    #endif

    // What a download takes.

    /// Audio files have no room for subtitles.
    var includesSubtitles: Bool {
        subtitles && !audioOnly
    }

    var maxHeight: Int? {
        audioOnly ? nil : resolution.effective.maxHeight
    }

    var allowsAV1: Bool {
        !h264Only
    }

    /// The resolutions to offer: those the device can download, up to 1080p with H.264 only.
    var availableResolutions: [VideoResolution] {
        VideoResolution.available.filter { !h264Only || !$0.needsAV1 }
    }

    /// H.264 stops at 1080p: a higher resolution chosen before would mean 1080p anyway.
    mutating func keepToH264Resolutions() {
        if h264Only, resolution.needsAV1 {
            resolution = .best
        }
    }
}

/// The highest resolution to download a video at: the best there is, or at most a resolution.
nonisolated enum VideoResolution: Int, CaseIterable, Identifiable, Codable {
    case best = 0
    case p2160 = 2160
    case p1440 = 1440
    case p1080 = 1080
    case p720 = 720
    case p480 = 480

    var id: Int { rawValue }

    /// The height of the video at most, in pixels, or nil for the best there is.
    var maxHeight: Int? {
        self == .best ? nil : rawValue
    }

    /// Above 1080p, YouTube serves only VP9 and AV1, and only AV1 merges without ffmpeg: these
    /// resolutions are for devices that decode AV1, when the user hasn't asked for H.264.
    var needsAV1: Bool {
        rawValue > 1080
    }

    var title: String {
        switch self {
        case .best: String(localized: "Best Available")
        case .p2160: String(localized: "4K (2160p)")
        case .p1440: String(localized: "1440p")
        case .p1080: String(localized: "1080p")
        case .p720: String(localized: "720p")
        case .p480: String(localized: "480p")
        }
    }

    /// For the menu's button, where space is short.
    var shortTitle: String {
        switch self {
        case .best: String(localized: "Best")
        case .p2160: String(localized: "4K")
        default: title
        }
    }

    /// The resolutions this device can download.
    static var available: [VideoResolution] {
        allCases.filter { !$0.needsAV1 || VideoDecoding.supportsAV1 }
    }

    /// What will be downloaded at most: a resolution this device can't download (chosen on
    /// another device, say) counts as the best there is.
    var effective: VideoResolution {
        Self.available.contains(self) ? self : .best
    }
}

