import Foundation
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// The app's one screen: the composer, to start downloads, over the library of downloads, in
/// progress and finished. Links dropped anywhere on it download too.
struct ContentView: View {
    @Environment(DownloadManager.self) private var manager
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.openURL) private var openURL
    #endif
    @AppStorage(DownloadFormat.storageKey) private var format = DownloadFormat.best
    @State private var filter = LibraryFilter.all
    @State private var previewURL: URL?
    @State private var detailsDownload: Download?
    @State private var isDropTargeted = false

    var body: some View {
        NavigationStack {
            library
                .navigationTitle("Dolphin")
                #if os(macOS)
                .navigationSubtitle(subtitle)
                #else
                // A large title and a bar under it don't mix: the bar's edge effect blurs the
                // title. With the composer at the top (iPad), the title stays in the toolbar.
                .navigationBarTitleDisplayMode(composerEdge == .top ? .inline : .large)
                #endif
                .toolbar { toolbar }
                .safeAreaBar(edge: composerEdge) {
                    ComposerBar()
                        .frame(maxWidth: 720)
                        .padding(.horizontal, Design.contentPadding)
                        .padding(.vertical, 10)
                }
        }
        .quickLookPreview($previewURL, in: manager.downloads.compactMap { $0.file })
        .sheet(item: $detailsDownload) { download in
            DownloadDetailsView(download: download)
        }
        .onChange(of: scenePhase) { _, phase in
            // Files can be moved or deleted while the app is in the background.
            if phase == .active {
                manager.removeMissingFiles()
            }
        }
        .sensoryFeedback(.success, trigger: manager.finishedCount)
        .sensoryFeedback(.error, trigger: manager.failedCount)
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 420)
        #endif
    }

    // MARK: - Library

    private var visibleDownloads: [Download] {
        manager.downloads.filter { filter.includes($0) }
    }

    private var library: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let failure = manager.engine.failureMessage {
                    EngineFailureBanner(message: failure)
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: Design.gridRowSpacing) {
                    ForEach(visibleDownloads) { download in
                        DownloadCard(download: download) { file in
                            previewURL = file
                        } showDetails: {
                            detailsDownload = download
                        }
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                    }
                }
            }
            .padding(.horizontal, Design.contentPadding)
            .padding(.vertical, 16)
            .animation(.snappy, value: visibleDownloads.map { $0.id })
        }
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if visibleDownloads.isEmpty {
                EmptyLibraryView(filter: filter)
            }
        }
        .onDrop(of: [.url], delegate: LinkDropDelegate(isTargeted: $isDropTargeted) { link in
            download(link)
        })
        .overlay {
            if isDropTargeted {
                DropTargetOverlay()
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.2), value: isDropTargeted)
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: cardMinimumWidth, maximum: 360), spacing: Design.gridSpacing, alignment: .top)]
    }

    private var cardMinimumWidth: CGFloat {
        #if os(macOS)
        210
        #else
        horizontalSizeClass == .compact ? 150 : 210
        #endif
    }

    private var composerEdge: VerticalEdge {
        #if os(macOS)
        .top
        #else
        horizontalSizeClass == .compact ? .bottom : .top
        #endif
    }

    /// Downloads a link dropped onto the library, in the format chosen in the composer.
    private func download(_ link: URL) {
        withAnimation(.snappy) {
            _ = manager.add(url: link.absoluteString, kind: format.kind, maxHeight: format.maxHeight)
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        #if os(macOS)
        ToolbarItem(placement: .primaryAction) {
            Button("Show in Finder", systemImage: "folder") {
                Platform.open(manager.outputDirectory)
            }
            .help("Show the Downloads folder in Finder")
        }
        #endif
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Picker("Show", selection: $filter) {
                    ForEach(LibraryFilter.allCases) { option in
                        Label(option.title, systemImage: option.systemImage)
                            .tag(option)
                    }
                }
                .pickerStyle(.inline)

                Section {
                    #if os(iOS)
                    if let filesURL = Platform.filesAppURL(for: manager.outputDirectory) {
                        Button("Show in Files", systemImage: "folder") {
                            openURL(filesURL)
                        }
                    }
                    #endif
                    Button("Clear List", systemImage: "xmark.circle") {
                        withAnimation(.snappy) {
                            manager.clearInactive()
                        }
                    }
                    .disabled(manager.downloads.allSatisfy { $0.state.isActive })
                }

                Section {
                    Text(engineDescription)
                }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .menuIndicator(.hidden)
        }
    }

    private var engineDescription: String {
        switch manager.engine {
        case .starting: "Starting yt-dlp…"
        case .ready(let version): "yt-dlp \(version)"
        case .failed: "yt-dlp couldn’t start"
        }
    }

    #if os(macOS)
    private var subtitle: Text {
        let active = manager.activeCount
        if active > 0 {
            return Text("Downloading ^[\(active) item](inflect: true)")
        }
        let count = manager.downloads.count
        return count > 0 ? Text("^[\(count) item](inflect: true)") : Text(verbatim: "")
    }
    #endif
}

/// Takes links dragged onto the library, from a browser for one, and downloads them. Files aren't
/// links to download: a finished download dragged out of the library, on its way to another app,
/// mustn't light up the library as a place to drop it.
private struct LinkDropDelegate: DropDelegate {
    @Binding var isTargeted: Bool
    let download: @MainActor (URL) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.url]) && !info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
        isTargeted = validateDrop(info: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard validateDrop(info: info) else { return false }
        // The item providers call back on a background queue.
        let handler = download
        for provider in info.itemProviders(for: [.url]) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    if url.isWebLink {
                        handler(url)
                    }
                }
            }
        }
        return true
    }
}
