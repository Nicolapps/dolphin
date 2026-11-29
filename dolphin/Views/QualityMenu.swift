import SwiftUI

/// The highest resolution to download a video at: the best there is, or at most a resolution.
nonisolated enum VideoResolution: Int, CaseIterable, Identifiable {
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

/// The composer's menu of video quality: the highest resolution, and on devices that decode AV1,
/// whether to keep to H.264, which plays on every device, or take AV1 above 1080p.
struct QualityMenu: View {
    @Environment(\.isEnabled) private var isEnabled
    @Binding var resolution: VideoResolution
    @Binding var h264Only: Bool

    var body: some View {
        Menu {
            Picker("Resolution", selection: $resolution) {
                ForEach(VideoResolution.available.filter { !h264Only || !$0.needsAV1 }) { resolution in
                    Text(resolution.title).tag(resolution)
                }
            }
            .pickerStyle(.inline)

            if VideoDecoding.supportsAV1 {
                Picker("Format", selection: $h264Only) {
                    Text("Highest Resolution (AV1 Above 1080p)").tag(false)
                    Text("Most Compatible (H.264, Up to 1080p)").tag(true)
                }
                .pickerStyle(.inline)
            }
        } label: {
            Text(resolution.effective.shortTitle)
                .font(.system(size: Design.composerHeight * 0.33, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(resolution.effective == .best && !h264Only ? Color.secondary : Color.accentColor)
                .padding(.horizontal, 12)
                .frame(minWidth: Design.composerHeight)
                .frame(height: Design.composerHeight)
                .contentShape(.capsule)
        }
        // Without the button style, the Mac draws a pop-up button's bezel around the label,
        // which makes the menu taller than the composer's other buttons and off-center in its glass.
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .glassEffect(.regular.interactive(), in: .capsule)
        .opacity(isEnabled ? 1 : 0.45)
        .help("Video Quality")
        .accessibilityLabel("Video Quality")
        .accessibilityValue(Text(resolution.effective.title))
        .onChange(of: h264Only) {
            // H.264 stops at 1080p: a higher resolution chosen before would mean 1080p anyway.
            if h264Only, resolution.needsAV1 {
                resolution = .best
            }
        }
    }
}
