import SwiftUI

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
