import Foundation
import SwiftUI

/// A download in the library: its thumbnail, dimmed with its progress over it while it
/// downloads, and its title.
///
/// Once the download is finished, the thumbnail stands for the file: clicking it previews the
/// file with Quick Look, and dragging it drops the file into another app (Finder, Mail,
/// Messages, Slack, a browser's upload field, an editor's timeline).
struct DownloadCard: View {
    @Environment(DownloadManager.self) private var manager
    #if os(iOS)
    @Environment(\.openURL) private var openURL
    #endif
    let download: Download
    var preview: (URL) -> Void
    var showDetails: () -> Void

    @State private var isHovering = false
    @State private var confirmsDelete = false
    @State private var deleteError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            artwork
            caption
        }
        .contextMenu { menuItems }
        .task(id: download.id) {
            await manager.loadThumbnail(for: download)
        }
        .confirmationDialog("Delete “\(download.displayTitle)”?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive, action: deleteFile)
        } message: {
            Text("The file will be deleted from this device.")
        }
        .alert("The File Couldn’t Be Deleted", isPresented: showsDeleteError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
    }

    // MARK: - Thumbnail

    private var artwork: some View {
        ThumbnailView(download: download)
            .overlay { stateOverlay }
            .overlay(alignment: .bottomTrailing) { durationBadge }
            .overlay(alignment: .bottomLeading) { kindBadge }
            .clipShape(.rect(cornerRadius: Design.thumbnailCornerRadius, style: .continuous))
            .overlay {
                // A hairline, so that a light thumbnail doesn't bleed into a light window.
                RoundedRectangle(cornerRadius: Design.thumbnailCornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            }
            .overlay {
                // A layer of its own, rather than a modifier on the thumbnail only once it's
                // finished: that would make the thumbnail a new view, without the fade of its
                // progress, when the download finishes.
                if let file = download.file {
                    FileDragHandle(file: file, download: download)
                }
            }
            .contentShape(.rect(cornerRadius: Design.thumbnailCornerRadius, style: .continuous))
            .shadow(color: .black.opacity(isLifted ? 0.24 : 0.1), radius: isLifted ? 14 : 5, y: isLifted ? 8 : 2)
            .scaleEffect(isLifted ? 1.025 : 1)
            .animation(.smooth(duration: 0.25), value: isLifted)
            .animation(.smooth(duration: 0.3), value: download.state)
            .onHover { isHovering = $0 }
            .onTapGesture {
                if let file = download.file {
                    preview(file)
                }
            }
            .help(download.file == nil ? Text(verbatim: "") : Text("Click to preview. Drag into another app to use the file there."))
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(download.file == nil ? [] : .isButton)
            .accessibilityAction(named: "Preview") {
                if let file = download.file {
                    preview(file)
                }
            }
    }

    /// Hovered over, and finished: the thumbnail rises, ready to be clicked or dragged.
    private var isLifted: Bool {
        isHovering && download.file != nil
    }

    @ViewBuilder
    private var stateOverlay: some View {
        switch download.state {
        case .queued, .running, .merging:
            ZStack {
                Color.black.opacity(0.4)
                DownloadProgressControl(
                    progress: download.state == .running ? download.progress : nil,
                    cancel: canCancel ? { manager.cancel(download) } : nil
                )
            }
            .transition(.opacity)
        case .failed, .cancelled:
            ZStack {
                Color.black.opacity(0.5)
                Button("Try Again", systemImage: "arrow.clockwise", action: retry)
                    .buttonStyle(.glass)
            }
            .transition(.opacity)
        case .finished:
            if isHovering {
                Image(systemName: "play.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .glassEffect(.clear, in: .circle)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
    }

    private var canCancel: Bool {
        // Combining the video and audio at the end only takes seconds, and can't be stopped.
        download.state != .merging && !download.isCancelling
    }

    @ViewBuilder
    private var durationBadge: some View {
        if let duration = download.duration, duration > 0 {
            Text(Formatting.duration(duration))
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.black.opacity(0.55), in: .capsule)
                .padding(8)
        }
    }

    /// A note for audio, or CC, as on a video player, when subtitles came with the video.
    @ViewBuilder
    private var kindBadge: some View {
        if download.kind == .audio {
            Image(systemName: "music.note")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(.black.opacity(0.55), in: .circle)
                .padding(8)
                .accessibilityLabel("Audio")
        } else if !download.subtitles.isEmpty {
            Text(verbatim: "CC")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(.black.opacity(0.55), in: .rect(cornerRadius: 4, style: .continuous))
                .padding(8)
                .accessibilityLabel(Text(subtitlesDescription))
        }
    }

    /// "Subtitles in English and French"
    private var subtitlesDescription: String {
        let languages = download.subtitles.compactMap { file -> String? in
            // "Title.fr.srt"
            let code = file.deletingPathExtension().pathExtension
            return Locale.current.localizedString(forLanguageCode: code)
        }
        guard !languages.isEmpty else { return String(localized: "Subtitles") }
        return String(localized: "Subtitles in \(languages.formatted(.list(type: .and)))")
    }

    // MARK: - Title and details

    private var caption: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(download.displayTitle)
                .font(Design.cardTitleFont)
                .foregroundStyle(download.title == nil ? Color.secondary : Color.primary)
                .lineLimit(2, reservesSpace: true)
                .truncationMode(download.title == nil ? .middle : .tail)
            detailLine
                .font(Design.cardDetailFont)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var detailLine: some View {
        switch download.state {
        case .queued:
            manager.engine == .starting ? Text("Starting yt-dlp…") : Text("Waiting…")
        case .running:
            Text(download.progressDescription)
                .monospacedDigit()
        case .merging:
            Text("Finishing…")
        case .finished:
            Text(download.details)
        case .failed(let message):
            Label {
                Text(message)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            .labelStyle(CompactLabelStyle())
        case .cancelled:
            Text("Cancelled")
        }
    }

    // MARK: - Actions

    @ViewBuilder
    private var menuItems: some View {
        if let file = download.file {
            #if os(macOS)
            Button("Open", systemImage: "arrow.up.forward.app") { Platform.open(file) }
            Button("Quick Look", systemImage: "eye") { preview(file) }
            Button("Show in Finder", systemImage: "folder") { Platform.reveal(file) }
            #else
            Button("Preview", systemImage: "eye") { preview(file) }
            if let filesURL = Platform.filesAppURL(for: file) {
                Button("Show in Files", systemImage: "folder") { openURL(filesURL) }
            }
            #endif
            Divider()
            ShareLink(item: file)
            Button("Copy", systemImage: "doc.on.doc") { Platform.copy(file: file) }
            Button("Copy Link", systemImage: "link") { Platform.copy(download.url) }
            Divider()
            Button("Remove from List", systemImage: "minus.circle", action: remove)
            #if os(macOS)
            Button("Move to Trash", systemImage: "trash", role: .destructive, action: deleteFile)
            #else
            Button("Delete", systemImage: "trash", role: .destructive) { confirmsDelete = true }
            #endif
        } else if download.state.isActive {
            if canCancel {
                Button("Cancel Download", systemImage: "xmark") { manager.cancel(download) }
            }
            Button("Copy Link", systemImage: "link") { Platform.copy(download.url) }
        } else {
            Button("Try Again", systemImage: "arrow.clockwise", action: retry)
            if download.errorMessage != nil || !download.log.isEmpty {
                Button("Show Details", systemImage: "info.circle", action: showDetails)
            }
            Button("Copy Link", systemImage: "link") { Platform.copy(download.url) }
            Divider()
            Button("Remove", systemImage: "minus.circle", role: .destructive, action: remove)
        }
    }

    private func retry() {
        withAnimation(.snappy) {
            manager.retry(download)
        }
    }

    private func remove() {
        withAnimation(.snappy) {
            manager.remove(download)
        }
    }

    private func deleteFile() {
        do {
            try withAnimation(.snappy) {
                try manager.deleteFile(of: download)
            }
        } catch {
            deleteError = error.localizedDescription
        }
    }

    private var showsDeleteError: Binding<Bool> {
        Binding {
            deleteError != nil
        } set: { isPresented in
            if !isPresented { deleteError = nil }
        }
    }
}

/// A finished download's thumbnail as its file, for dragging into other apps: a clear layer over
/// the thumbnail.
private struct FileDragHandle: View {
    let file: URL
    let download: Download

    var body: some View {
        Color.clear
            .contentShape(.rect(cornerRadius: Design.thumbnailCornerRadius, style: .continuous))
            .onDrag {
                // The file itself, with its type, which apps that take files accept, and its URL,
                // which is what Finder and file pickers use.
                NSItemProvider(contentsOf: file) ?? NSItemProvider(object: file as NSURL)
            } preview: {
                ThumbnailView(download: download)
                    .frame(width: 220)
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
            }
    }
}

/// A label with its icon close to its title, for one line of small text.
private struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            configuration.title
        }
    }
}
