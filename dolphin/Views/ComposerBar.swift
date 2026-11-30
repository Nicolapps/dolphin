import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Where a download starts, in Liquid Glass: a field for the link, the options (the video's
/// quality, audio only, and subtitles in the video's language), and the download button. It's in
/// the toolbar on the Mac, as Safari's address field is, at the top of the screen on the iPad, and
/// at the bottom on the iPhone, within reach of a thumb.
///
/// At rest, it's only the field. The options and the download button come out of it when they're
/// needed: on iOS, once the field is being edited (the keyboard is up) or holds a link, pasted
/// with the paste button say; on the Mac, where the keyboard is always there, once the field holds
/// a link. They go beside the field when there's room for them (the Mac, the iPad, the iPhone Duo
/// unfolded, an iPhone in landscape), and in a second row under it otherwise, which is decided by
/// the composer's width rather than by the device, as an iPad in Slide Over or an iPhone Duo folded
/// leaves as little room as an iPhone.
struct ComposerBar: View {
    @Environment(DownloadManager.self) private var manager
    @AppStorage(DownloadOptions.audioOnlyKey) private var audioOnly = false
    @AppStorage(DownloadOptions.subtitlesKey) private var subtitles = false
    @AppStorage(DownloadOptions.resolutionKey) private var resolution = VideoResolution.best
    @AppStorage(DownloadOptions.h264OnlyKey) private var h264Only = false
    @State private var text = ""
    @FocusState private var isFocused: Bool
    @Namespace private var glass
    /// Whether the options fit beside the field, rather than in a second row. Always on the Mac:
    /// the toolbar has one row.
    @State private var isOneRow = true

    /// The link in the field, if there's one.
    private var link: URL? {
        URL.webLink(in: text)
    }

    /// Whether to show the options and the download button.
    private var isExpanded: Bool {
        #if os(macOS)
        link != nil
        #else
        isFocused || link != nil
        #endif
    }

    var body: some View {
        GlassEffectContainer(spacing: Self.spacing) {
            VStack(alignment: .leading, spacing: Self.spacing) {
                HStack(spacing: Self.spacing) {
                    field
                    if isExpanded {
                        if isOneRow {
                            options
                        }
                        downloadButton
                    }
                }
                if isExpanded && !isOneRow {
                    HStack(spacing: Self.spacing) {
                        options
                    }
                }
            }
        }
        .animation(.smooth(duration: 0.3), value: isExpanded)
        #if os(iOS)
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width >= Self.oneRowMinimumWidth
        } action: { fits in
            isOneRow = fits
        }
        #endif
    }

    #if os(iOS)
    /// How wide the composer must be for the options to sit beside the field and leave it room for
    /// a link: wider than an iPhone in portrait, iPhone Duo folded included, and than an iPad in
    /// Slide Over.
    private static let oneRowMinimumWidth: CGFloat = 540
    #endif

    @ViewBuilder
    private var options: some View {
        QualityMenu(resolution: $resolution, h264Only: $h264Only)
            // Audio has no resolution.
            .disabled(audioOnly)
            .glassEffectID("quality", in: glass)
        GlassToggle(title: "Audio Only", systemImage: "music.note", isOn: $audioOnly)
            .glassEffectID("audioOnly", in: glass)
        GlassToggle(title: "Subtitles in the Video’s Language", systemImage: "captions.bubble",
                    onSystemImage: "captions.bubble.fill", isOn: $subtitles)
            // Audio files have no room for subtitles.
            .disabled(audioOnly)
            .glassEffectID("subtitles", in: glass)
    }

    private static var spacing: CGFloat {
        #if os(macOS)
        10
        #else
        8
        #endif
    }

    private var field: some View {
        HStack(spacing: 10) {
            Button {
                isFocused = true
            } label: {
                Image(systemName: "link")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            #if os(iOS)
            // How ⌘L puts the cursor in the field with a hardware keyboard, as in Safari. On the
            // Mac, File > Open Location does (`DolphinApp`): focus doesn't reach a field in the
            // toolbar.
            .keyboardShortcut("l", modifiers: .command)
            #endif
            .accessibilityHidden(true)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .autocorrectionDisabled()
                .onSubmit(submit)
                #if os(iOS)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .submitLabel(.go)
                #endif

            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") {
                    text = ""
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)
            }
            #if os(iOS)
            if text.isEmpty {
                // Pastes without asking for permission, unlike reading the pasteboard.
                PasteButton(payloadType: String.self) { strings in
                    if let string = strings.first {
                        text = string
                    }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
            #endif
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: Design.composerHeight)
        .glassEffect(in: .capsule)
        .glassEffectID("field", in: glass)
    }

    private var placeholder: LocalizedStringKey {
        #if os(macOS)
        "Paste a link to a video"
        #else
        // The download button leaves less room beside the field on an iPhone.
        "Paste a link"
        #endif
    }

    private var downloadButton: some View {
        Button(action: submit) {
            Image(systemName: "arrow.down")
                .font(.system(size: Design.composerHeight * 0.4, weight: .bold))
                .foregroundStyle(link == nil ? Color.secondary : Color.white)
                .frame(width: Design.composerHeight, height: Design.composerHeight)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(link == nil ? Glass.regular : Glass.regular.tint(.accentColor).interactive(), in: .circle)
        .disabled(link == nil)
        .animation(.smooth(duration: 0.2), value: link == nil)
        .glassEffectID("download", in: glass)
        .help("Download")
        .accessibilityLabel("Download")
    }

    private func submit() {
        guard let link else { return }
        withAnimation(.snappy) {
            _ = manager.add(url: link.absoluteString, kind: audioOnly ? .audio : .video,
                            includesSubtitles: subtitles && !audioOnly,
                            maxHeight: resolution.effective.maxHeight, allowsAV1: !h264Only)
        }
        text = ""
        #if os(iOS)
        isFocused = false
        #endif
    }
}

/// The options for new downloads, which the app remembers between launches.
nonisolated enum DownloadOptions {
    static let audioOnlyKey = "audioOnly"
    static let subtitlesKey = "subtitles"
    static let resolutionKey = "resolution"
    static let h264OnlyKey = "h264Only"
}

/// An option of the composer, on or off: a disc of glass, with its symbol in the accent color
/// when it's on.
private struct GlassToggle: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: LocalizedStringKey
    let systemImage: String
    var onSystemImage: String?
    @Binding var isOn: Bool

    var body: some View {
        Button {
            withAnimation(.snappy) {
                isOn.toggle()
            }
        } label: {
            Image(systemName: isOn ? onSystemImage ?? systemImage : systemImage)
                .font(.system(size: Design.composerHeight * 0.36, weight: .semibold))
                .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Design.composerHeight, height: Design.composerHeight)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .opacity(isEnabled ? 1 : 0.45)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? Text("On") : Text("Off"))
    }
}
