import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Where a download starts: a field for the link and the download button, in Liquid Glass. It
/// sits at the top of the window on the Mac and the iPad, and at the bottom of the screen on the
/// iPhone, within reach of a thumb. Downloads are the best video there is, with subtitles.
struct ComposerBar: View {
    @Environment(DownloadManager.self) private var manager
    @State private var text = ""
    @FocusState private var isFocused: Bool

    /// The link in the field, if there's one.
    private var link: URL? {
        URL.webLink(in: text)
    }

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                field
                downloadButton
            }
        }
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

            TextField("Paste a link to a video", text: $text)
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
            _ = manager.add(url: link.absoluteString)
        }
        text = ""
        #if os(iOS)
        isFocused = false
        #endif
    }
}
