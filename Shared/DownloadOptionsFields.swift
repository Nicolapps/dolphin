import Foundation
import SwiftUI

/// The options for a download, as rows of a grouped form: video or audio only, then the video's
/// quality, whether to keep to H.264, and subtitles. The share sheet shows them under the shared
/// link, and the composer in the popover of its options button, so that they look and work the
/// same in both.
struct DownloadOptionsFields: View {
    @Binding var options: DownloadOptions

    var body: some View {
        Picker("Download", selection: $options.audioOnly) {
            Label("Video", systemImage: "film").tag(false)
            Label("Audio Only", systemImage: "music.note").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()

        Group {
            Picker("Quality", selection: $options.resolution) {
                ForEach(options.availableResolutions) { resolution in
                    Text(resolution.title).tag(resolution)
                }
            }
            if VideoDecoding.supportsAV1 {
                Toggle(isOn: $options.h264Only) {
                    Text("Most Compatible")
                    Text("H.264, plays everywhere, up to 1080p")
                }
            }
            Toggle(isOn: $options.subtitles) {
                Text("Subtitles")
                Text("In the language spoken in the video")
            }
        }
        // Audio has no resolution, and audio files have no room for subtitles.
        .disabled(options.audioOnly)
        .onChange(of: options.h264Only) {
            options.keepToH264Resolutions()
        }
    }
}

extension DownloadOptions {
    /// What differs from the defaults, for the composer's options button: "1080p · Subtitles", or
    /// "Audio Only", as quality and subtitles don't apply to audio. Nil with the defaults.
    var summary: String? {
        if audioOnly {
            return String(localized: "Audio Only")
        }
        var parts: [String] = []
        if resolution.effective != .best {
            parts.append(resolution.effective.shortTitle)
        }
        if h264Only && VideoDecoding.supportsAV1 {
            parts.append(String(localized: "H.264"))
        }
        if subtitles {
            parts.append(String(localized: "Subtitles"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
