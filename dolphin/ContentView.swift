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
    @AppStorage(DownloadOptions.audioOnlyKey) private var audioOnly = false
    @AppStorage(DownloadOptions.subtitlesKey) private var subtitles = false
    @AppStorage(DownloadOptions.resolutionKey) private var resolution = VideoResolution.best
    @AppStorage(DownloadOptions.h264OnlyKey) private var h264Only = false
    @State private var previewURL: URL?
    @State private var detailsDownload: Download?
    @State private var isDropTargeted = false

    var body: some View {
        NavigationStack {
            library
                // The window's title, in the Window menu and Mission Control. The Mac's toolbar
                // shows the composer in its place, as Safari's shows the address field.
                .navigationTitle("Dolphin")
                #if os(macOS)
                .toolbar(removing: .title)
                #else
                // A large title and a bar under it don't mix: the bar's edge effect blurs the
                // title. With the composer at the top (iPad), the title stays in the toolbar.
                .navigationBarTitleDisplayMode(composerEdge == .top ? .inline : .large)
                #endif
                .toolbar { toolbar }
                #if os(iOS)
                .safeAreaBar(edge: composerEdge) {
                    ComposerBar()
                        .frame(maxWidth: 720)
                        .padding(.horizontal, Design.contentPadding)
                        .padding(.vertical, 10)
                }
                #endif
        }
        // Over everything, the composer included: dropping a link on the link field is the first
        // thing to try.
        .onDrop(of: LinkDropDelegate.types, delegate: LinkDropDelegate(isTargeted: $isDropTargeted) { link in
            download(link)
        })
        .overlay {
            if isDropTargeted {
                DropTargetOverlay()
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.2), value: isDropTargeted)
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
        // The user tapped a download's notification (`DownloadNotifications`). Initially too: the
        // tap may have launched the app, or brought its window back.
        .onChange(of: DownloadNotifications.shared.previewRequest, initial: true) { _, id in
            guard let id else { return }
            DownloadNotifications.shared.previewRequest = nil
            if let file = manager.downloads.first(where: { $0.id == id })?.file {
                detailsDownload = nil
                previewURL = file
            }
        }
        // Links shared from other apps (see Shared/SharedLinks.swift): on the Mac, the share
        // extension opens an app link; on iOS, it leaves the link in the shared inbox.
        .onOpenURL { url in
            if let link = AppLink.linkToDownload(in: url) {
                download(link)
            }
        }
        // In the window that's open, rather than in a new one.
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        #if os(iOS)
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                downloadSharedLinks()
            }
        }
        .task {
            SharedInbox.startObserving()
            for await _ in NotificationCenter.default.notifications(named: .sharedLinksDidArrive) {
                downloadSharedLinks()
            }
        }
        #endif
        .sensoryFeedback(.success, trigger: manager.finishedCount)
        .sensoryFeedback(.error, trigger: manager.failedCount)
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 420)
        #endif
    }

    // MARK: - Library

    private var library: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let failure = manager.engine.failureMessage {
                    EngineFailureBanner(message: failure)
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: Design.gridRowSpacing) {
                    ForEach(manager.downloads) { download in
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
            .animation(.snappy, value: manager.downloads.map { $0.id })
        }
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if manager.downloads.isEmpty {
                EmptyLibraryView()
            }
        }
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

    #if os(iOS)
    private var composerEdge: VerticalEdge {
        horizontalSizeClass == .compact ? .bottom : .top
    }
    #endif

    /// Downloads a link dropped onto the window or shared from another app, with the composer's
    /// options.
    private func download(_ link: URL) {
        withAnimation(.snappy) {
            _ = manager.add(url: link.absoluteString, kind: audioOnly ? .audio : .video,
                            includesSubtitles: subtitles && !audioOnly,
                            maxHeight: resolution.effective.maxHeight, allowsAV1: !h264Only)
        }
    }

    #if os(iOS)
    /// Downloads the links shared to Dolphin while it wasn't active, in the order they came.
    private func downloadSharedLinks() {
        for link in SharedInbox.takeLinks() {
            download(link)
        }
    }
    #endif

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        #if os(macOS)
        ToolbarItem(placement: .principal) {
            ComposerBar()
                .frame(minWidth: 300, idealWidth: 640, maxWidth: 760)
        }
        // The composer has glass of its own.
        .sharedBackgroundVisibility(.hidden)
        #endif
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Section {
                    #if os(macOS)
                    Button("Show in Finder", systemImage: "folder") {
                        Platform.open(manager.outputDirectory)
                    }
                    #else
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
}

/// Takes links dropped onto the window, from a browser's address bar or a page, and downloads
/// them.
///
/// It reads them as loosely as it can, as apps put links on the drag pasteboard in different
/// forms: a URL, its bytes, or text with a link in it. It only turns away drags of video or audio
/// files: a finished download dragged out of the library, on its way to another app, mustn't light
/// up the window as a place to drop it.
private struct LinkDropDelegate: DropDelegate {
    static let types: [UTType] = [.url, .plainText]

    @Binding var isTargeted: Bool
    let download: @MainActor (URL) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: Self.types) && !info.hasItemsConforming(to: [.audiovisualContent])
    }

    func dropEntered(info: DropInfo) {
        isTargeted = validateDrop(info: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .copy : .forbidden)
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard validateDrop(info: info) else { return false }
        let handler = download
        for provider in info.itemProviders(for: Self.types) {
            Task {
                if let link = await Self.link(in: provider) {
                    handler(link)
                }
            }
        }
        return true
    }

    /// The web link in a dropped item, from its URL or else from its text.
    private static func link(in provider: NSItemProvider) async -> URL? {
        for type in types where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            if let text = await text(in: provider, as: type), let link = URL.webLink(in: text) {
                return link
            }
        }
        return nil
    }

    /// Loads an item as text, whichever form it comes in: a URL, its bytes, or text. Not on the
    /// main actor: the item provider calls back on a queue of its own.
    nonisolated private static func text(in provider: NSItemProvider, as type: UTType) async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                var text = item as? String
                if let url = item as? URL {
                    text = url.absoluteString
                } else if let data = item as? Data {
                    text = String(data: data, encoding: .utf8)
                }
                continuation.resume(returning: text)
            }
        }
    }
}
