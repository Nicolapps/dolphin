import QuickLook
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct ContentView: View {
    @Environment(DownloadManager.self) private var manager

    @State private var url = ""
    @State private var kind = Download.Kind.video
    @State private var quality = Quality.best
    @State private var previewURL: URL?

    enum Quality: Int, CaseIterable, Identifiable {
        case best = 0
        case p1080 = 1080
        case p720 = 720
        case p480 = 480
        var id: Self { self }
        var label: String { self == .best ? "Best" : "\(rawValue)p" }
        var maxHeight: Int? { self == .best ? nil : rawValue }
    }

    private var canDownload: Bool {
        URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.hasPrefix("http") == true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Video URL", text: $url, prompt: Text("https://…"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .onSubmit(startDownload)
                    Picker("Download", selection: $kind) {
                        Text("Video").tag(Download.Kind.video)
                        Text("Audio only").tag(Download.Kind.audio)
                    }
                    .pickerStyle(.segmented)
                    if kind == .video {
                        Picker("Quality", selection: $quality) {
                            ForEach(Quality.allCases) { Text($0.label).tag($0) }
                        }
                    }
                    Button("Download", systemImage: "arrow.down.circle.fill", action: startDownload)
                        .disabled(!canDownload)
                } footer: {
                    EngineStatusView(engine: manager.engine)
                }

                if !manager.downloads.isEmpty {
                    Section {
                        ForEach(manager.downloads) { download in
                            DownloadRow(download: download, preview: { previewURL = $0 })
                        }
                    } header: {
                        HStack {
                            Text("Downloads")
                            Spacer()
                            if manager.downloads.contains(where: { !$0.state.isActive }) {
                                Button("Clear") { manager.clearInactive() }
                                    .font(.caption)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Dolphin")
            .quickLookPreview($previewURL)
        }
    }

    private func startDownload() {
        guard canDownload else { return }
        manager.add(url: url, kind: kind, maxHeight: kind == .video ? quality.maxHeight : nil)
        url = ""
    }
}

private struct EngineStatusView: View {
    let engine: DownloadManager.EngineState

    var body: some View {
        switch engine {
        case .starting:
            Label("Starting yt-dlp…", systemImage: "hourglass")
        case .ready(let version):
            Label("yt-dlp \(version)", systemImage: "checkmark.circle")
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
        }
    }
}

private struct DownloadRow: View {
    @Environment(DownloadManager.self) private var manager
    let download: Download
    let preview: (URL) -> Void

    @State private var showsLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: download.kind == .audio ? "music.note" : "film")
                    .foregroundStyle(.secondary)
                Text(download.title ?? download.url)
                    .lineLimit(2)
                    .font(.headline)
                Spacer()
                actions
            }

            switch download.state {
            case .queued, .running, .merging:
                if let progress = download.progress {
                    ProgressView(value: progress)
                } else if download.state != .queued {
                    ProgressView().progressViewStyle(.linear)
                }
                Text(download.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .finished(let file):
                Text(file.lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            case .cancelled:
                Text("Cancelled")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !download.log.isEmpty, !download.state.isActive {
                DisclosureGroup("Log", isExpanded: $showsLog) {
                    ScrollView(.horizontal) {
                        Text(download.log.joined(separator: "\n"))
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Copy URL", systemImage: "doc.on.doc") { copyToPasteboard(download.url) }
            Button("Remove", systemImage: "trash", role: .destructive) { manager.remove(download) }
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch download.state {
        case .queued, .running, .merging:
            Button("Cancel", systemImage: "xmark.circle.fill") { manager.cancel(download) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        case .finished(let file):
            Button("Preview", systemImage: "play.circle.fill") { preview(file) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            ShareLink(item: file) { Image(systemName: "square.and.arrow.up") }
                .buttonStyle(.borderless)
            #if os(macOS)
            Button("Show in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            #endif
        case .failed, .cancelled:
            Button("Remove", systemImage: "xmark.circle") { manager.remove(download) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
    }

    private func copyToPasteboard(_ string: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        #else
        UIPasteboard.general.string = string
        #endif
    }
}
