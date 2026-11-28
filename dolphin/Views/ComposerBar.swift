import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Where a download starts, in Liquid Glass: a field for the link, the options (the video's
/// quality, audio only, and subtitles in the video's language), and the download button. It's in the toolbar on the Mac,
/// as Safari's address field is, at the top of the screen on the iPad, and at the bottom on the
/// iPhone, within reach of a thumb.
struct ComposerBar: View {
    @Environment(DownloadManager.self) private var manager
    @AppStorage(DownloadOptions.audioOnlyKey) private var audioOnly = false
    @AppStorage(DownloadOptions.subtitlesKey) private var subtitles = false
    @AppStorage(DownloadOptions.resolutionKey) private var resolution = VideoResolution.best
    @AppStorage(DownloadOptions.h264OnlyKey) private var h264Only = false
    @State private var text = ""
    @FocusState private var isFocused: Bool

    /// The link in the field, if there's one.
    private var link: URL? {
        URL.webLink(in: text)
    }

    var body: some View {
        GlassEffectContainer(spacing: Self.spacing) {
            HStack(spacing: Self.spacing) {
                field
                QualityMenu(resolution: $resolution, h264Only: $h264Only)
                    // Audio has no resolution.
                    .disabled(audioOnly)
                GlassToggle(title: "Audio Only", systemImage: "music.note", isOn: $audioOnly)
                GlassToggle(title: "Subtitles in the Video’s Language", systemImage: "captions.bubble",
                            onSystemImage: "captions.bubble.fill", isOn: $subtitles)
                    // Audio files have no room for subtitles.
                    .disabled(audioOnly)
                downloadButton
            }
        }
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
            // Also how ⌘L puts the cursor in the field, as in Safari.
            Button {
                isFocused = true
            } label: {
                Image(systemName: "link")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("l", modifiers: .command)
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
    }

    private var placeholder: LocalizedStringKey {
        #if os(macOS)
        "Paste a link to a video"
        #else
        // The options leave less room on an iPhone.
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
