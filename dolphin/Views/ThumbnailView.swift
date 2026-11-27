import Foundation
import SwiftUI

/// A download's thumbnail, in 16:9, filled edge to edge. Until there is one, a gradient in the
/// colors of the app's icon, which differs from one download to the next.
struct ThumbnailView: View {
    let download: Download

    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let thumbnail = download.thumbnail {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    ThumbnailPlaceholder(kind: download.kind, seed: download.url)
                        .transition(.opacity)
                }
            }
            .clipped()
            .animation(.easeOut(duration: 0.35), value: download.thumbnail != nil)
    }
}

struct ThumbnailPlaceholder: View {
    let kind: Download.Kind
    /// Picks the colors, so that a download keeps the same ones.
    let seed: String

    /// Deep water, a lagoon, dusk, a reef, kelp: around the blues of the app's icon.
    private static let palettes: [(Color, Color)] = [
        (Color(red: 0.16, green: 0.66, blue: 0.90), Color(red: 0.05, green: 0.25, blue: 0.55)),
        (Color(red: 0.17, green: 0.75, blue: 0.71), Color(red: 0.04, green: 0.36, blue: 0.47)),
        (Color(red: 0.43, green: 0.48, blue: 0.95), Color(red: 0.16, green: 0.18, blue: 0.56)),
        (Color(red: 0.95, green: 0.47, blue: 0.36), Color(red: 0.64, green: 0.23, blue: 0.36)),
        (Color(red: 0.36, green: 0.77, blue: 0.54), Color(red: 0.12, green: 0.42, blue: 0.35)),
    ]

    var body: some View {
        let colors = palette
        LinearGradient(colors: [colors.0, colors.1], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                Image(systemName: kind == .audio ? "waveform" : "play.rectangle.fill")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
            }
    }

    private var palette: (Color, Color) {
        // Not hashValue: it changes from one launch to the next.
        let hash = seed.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Self.palettes[hash % Self.palettes.count]
    }
}

/// A circular progress indicator in white, for the dimmed thumbnail of a running download. It
/// spins while there's no telling how far along the download is.
struct ProgressRing: View {
    /// 0...1, or nil when unknown.
    var progress: Double?
    var lineWidth: CGFloat = 3

    var body: some View {
        ZStack {
            Circle()
                .stroke(.white.opacity(0.28), lineWidth: lineWidth)
            if let progress {
                Circle()
                    .trim(from: 0, to: max(progress, 0.015))
                    .stroke(.white, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.smooth(duration: 0.4), value: progress)
            } else {
                TimelineView(.animation) { context in
                    let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                    Circle()
                        .trim(from: 0, to: 0.25)
                        .stroke(.white, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(turn * 360))
                }
            }
        }
    }
}

/// The progress of a running download, over its thumbnail, in a disc of glass. Clicking it
/// cancels the download, as with the App Store's download buttons.
struct DownloadProgressControl: View {
    var progress: Double?
    /// Nil when the download can't be cancelled.
    var cancel: (() -> Void)?

    var body: some View {
        if let cancel {
            Button(action: cancel) {
                ring
                    .overlay {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(.white)
                            .frame(width: 10, height: 10)
                    }
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.clear.interactive(), in: .circle)
            .help("Cancel Download")
            .accessibilityLabel("Cancel Download")
            .accessibilityValue(progress.map { Formatting.percent($0) } ?? "")
        } else {
            ring
                .glassEffect(.clear, in: .circle)
                .accessibilityLabel("In Progress")
        }
    }

    private var ring: some View {
        ProgressRing(progress: progress)
            .frame(width: 32, height: 32)
            .padding(8)
    }
}
