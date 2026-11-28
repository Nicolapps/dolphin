import Foundation
import SwiftUI

/// What the library shows when there's nothing in it.
struct EmptyLibraryView: View {
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "water.waves")
                .font(.system(size: 36, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .frame(width: 84, height: 84)
                .glassEffect(in: .circle)
            VStack(spacing: 6) {
                Text("No Downloads Yet")
                    .font(.title2.weight(.semibold))
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: 380)
        .padding(32)
    }

    private var message: LocalizedStringKey {
        #if os(macOS)
        "Paste a link to a video from YouTube, Vimeo, X or over a thousand other sites, or drop one onto this window."
        #else
        "Paste a link to a video from YouTube, Vimeo, X or over a thousand other sites."
        #endif
    }
}

/// Shown over the window while a link is dragged over it.
struct DropTargetOverlay: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [10, 7]))
            .background(Color.accentColor.opacity(0.08), in: .rect(cornerRadius: 24, style: .continuous))
            .overlay {
                Label("Drop to Download", systemImage: "arrow.down.circle.fill")
                    .font(.headline)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .glassEffect(in: .capsule)
            }
            .padding(12)
            .allowsHitTesting(false)
    }
}

/// Shown at the top of the library when Python or yt-dlp couldn't start, so nothing can download.
struct EngineFailureBanner: View {
    let message: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text("Downloads can’t start")
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.orange.opacity(0.12), in: .rect(cornerRadius: 14, style: .continuous))
    }
}
