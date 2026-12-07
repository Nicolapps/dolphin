import Foundation
import SwiftUI

/// The composer's options: a button that names only what differs from the defaults ("1080p ·
/// Subtitles", "Audio Only"), or shows only its symbol with the defaults, and opens the options in
/// a popover, laid out as in the share sheet.
struct OptionsButton: View {
    @Binding var options: DownloadOptions
    /// Whether there's room to name the options beside the symbol: not on an iPhone, where the
    /// field needs the room.
    var showsSummary = true
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: Design.composerHeight * 0.36, weight: .semibold))
                if showsSummary, let summary = options.summary {
                    Text(summary)
                        .font(.system(size: Design.composerHeight * 0.36, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                        .transition(.opacity)
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, hasSummary ? 14 : 0)
            .frame(minWidth: Design.composerHeight)
            .frame(height: Design.composerHeight)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .glassEffect(.regular.interactive(), in: .capsule)
        .animation(.smooth(duration: 0.2), value: options.summary)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            DownloadOptionsPopover(options: $options)
        }
        .help("Download Options")
        .accessibilityLabel("Download Options")
        .accessibilityValue(Text(options.summary ?? String(localized: "Default")))
    }

    private var hasSummary: Bool {
        showsSummary && options.summary != nil
    }
}

/// The options in the popover: the same rows as in the share sheet.
private struct DownloadOptionsPopover: View {
    @Binding var options: DownloadOptions

    var body: some View {
        Form {
            Section {
                DownloadOptionsFields(options: $options)
            }
        }
        .formStyle(.grouped)
        #if os(macOS)
        .frame(width: 340, height: VideoDecoding.supportsAV1 ? 244 : 194)
        #else
        .frame(idealWidth: 360, idealHeight: VideoDecoding.supportsAV1 ? 300 : 236)
        // A popover on the iPhone too, rather than a sheet: it's a few switches.
        .presentationCompactAdaptation(.popover)
        #endif
    }
}
