import Foundation
import LinkPresentation
import Observation
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if os(macOS)
typealias PlatformViewController = NSViewController
typealias PlatformImage = NSImage
#else
typealias PlatformViewController = UIViewController
typealias PlatformImage = UIImage
#endif

/// Dolphin in other apps' share sheets (Safari, YouTube, the Mac's Share menu): finds the link in
/// what's shared, a URL or text with a link in it, shows a preview of it with the options for the
/// download, and hands it to the app, which downloads it. See `Shared/SharedLinks.swift` for how
/// it reaches the app.
final class ShareViewController: PlatformViewController {
    private let model = ShareModel()
    private var isFinished = false

    private var shareView: ShareView {
        ShareView(model: model) { [weak self] in
            self?.download()
        } cancel: { [weak self] in
            self?.cancel()
        }
    }

    #if os(macOS)
    override func loadView() {
        view = NSHostingView(rootView: shareView)
        preferredContentSize = NSSize(width: 420, height: 400)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        Task { await read() }
    }
    #else
    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: shareView)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await read() }
    }
    #endif

    private func read() async {
        guard let link = await sharedLink() else {
            model.state = .noLink
            return
        }
        model.state = .ready(link)
        await model.loadPreview(of: link)
    }

    private func download() {
        guard case .ready(let link) = model.state else { return }
        let options = model.options
        #if os(macOS)
        // Opens Dolphin, launching it if needed, which then downloads the link.
        model.state = .sending(link)
        Task {
            if await open(AppLink.download(link, options: options)) {
                finish()
            } else {
                model.state = .failed
            }
        }
        #else
        // The link waits in the inbox, which Dolphin empties as it becomes active, or right away
        // if it's running beside the share sheet; then the share sheet opens Dolphin.
        do {
            try SharedInbox.add(SharedDownload(link: link, options: options))
        } catch {
            model.state = .failed
            return
        }
        model.state = .sending(link)
        Task {
            if await openApp(AppLink.shared) {
                finish()
            } else {
                // The link still waits for Dolphin to be opened.
                model.state = .added(link)
                try? await Task.sleep(for: .seconds(1.6))
                finish()
            }
        }
        #endif
    }

    private func finish() {
        guard !isFinished else { return }
        isFinished = true
        extensionContext?.completeRequest(returningItems: nil)
    }

    private func cancel() {
        guard !isFinished else { return }
        isFinished = true
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    #if os(macOS)
    /// Opens the app link for a web link with this extension's own app, rather than whichever
    /// copy of Dolphin Launch Services would pick (a build from Xcode, one from TestFlight).
    private func open(_ appLink: URL?) async -> Bool {
        guard let appLink else { return false }
        // Dolphin.app/Contents/PlugIns/DolphinShare.appex
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        if app.pathExtension == "app",
           (try? await NSWorkspace.shared.open([appLink], withApplicationAt: app,
                                               configuration: NSWorkspace.OpenConfiguration())) != nil {
            return true
        }
        return NSWorkspace.shared.open(appLink)
    }
    #else
    /// Opens Dolphin from the share sheet, which iOS doesn't let an extension do: `UIApplication`'s
    /// `shared` and `open(_:options:completionHandler:)` aren't available to extensions. The
    /// extension's process has an application object all the same, at the end of the responder
    /// chain, and it opens links like an app's. App Review would refuse this, but Dolphin isn't on
    /// the App Store. Asked through the Objective-C runtime, which the availability checks don't
    /// cover; `openURL:` alone no longer opens anything since iOS 18.
    ///
    /// False if it didn't open, in which case the link waits for Dolphin to be opened.
    private func openApp(_ url: URL) async -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder, !(current is UIApplication) {
            responder = current.next
        }
        let sharedSelector = NSSelectorFromString("sharedApplication")
        if responder == nil, (UIApplication.self as AnyObject).responds(to: sharedSelector) {
            responder = (UIApplication.self as AnyObject).perform(sharedSelector)?.takeUnretainedValue() as? UIApplication
        }
        guard let application = responder as? UIApplication, application.responds(to: selector) else {
            return false
        }

        typealias OpenURL = @convention(c) (AnyObject, Selector, NSURL, NSDictionary,
                                            @convention(block) (Bool) -> Void) -> Void
        let openURL = unsafeBitCast(application.method(for: selector), to: OpenURL.self)
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let resume = ResumeOnce(continuation)
            openURL(application, selector, url as NSURL, NSDictionary()) { opened in
                resume(opened)
            }
            // In case the system never answers.
            Task {
                try? await Task.sleep(for: .seconds(3))
                resume(false)
            }
        }
    }
    #endif

    // MARK: - Reading what's shared

    /// The web link in what's shared: from a URL first, then from text, as apps share links in
    /// either form, and some only in the item's own text.
    private func sharedLink() async -> URL? {
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        for type in [UTType.url, .plainText] {
            for provider in providers where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                if let text = await Self.text(in: provider, as: type), let link = URL.webLink(in: text) {
                    return link
                }
            }
        }
        for item in items {
            if let text = item.attributedContentText?.string, let link = URL.webLink(in: text) {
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

#if os(iOS)
/// Resumes a continuation with the first answer only: the system's, or the timeout's.
nonisolated private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func callAsFunction(_ value: Bool) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}
#endif

@Observable
final class ShareModel {
    enum State {
        case reading
        /// Showing the link, its preview and the options.
        case ready(URL)
        /// Opening Dolphin.
        case sending(URL)
        /// On iOS, when Dolphin couldn't be opened: the link waits for it.
        case added(URL)
        case noLink
        case failed
    }

    var state = State.reading
    /// The page's title and image, once the preview has loaded, if it has them.
    var title: String?
    var image: PlatformImage?

    /// Saved as they change (`ShareView`): on iOS, they're the composer's too.
    var options = DownloadOptions.saved

    /// The page's title and image, as Messages shows them.
    func loadPreview(of link: URL) async {
        let provider = LPMetadataProvider()
        provider.timeout = 10
        guard let metadata = try? await provider.startFetchingMetadata(for: link) else { return }
        title = metadata.title
        if let imageProvider = metadata.imageProvider ?? metadata.iconProvider {
            image = await Self.image(from: imageProvider)
        }
    }

    nonisolated private static func image(from provider: NSItemProvider) async -> PlatformImage? {
        await withCheckedContinuation { (continuation: CheckedContinuation<PlatformImage?, Never>) in
            _ = provider.loadObject(ofClass: PlatformImage.self) { image, _ in
                continuation.resume(returning: image as? PlatformImage)
            }
        }
    }
}

/// What the share sheet shows: a preview of the link, the options for the download, and the
/// download button. On iOS, it then opens Dolphin; on the Mac, Dolphin opens with the download.
struct ShareView: View {
    @Bindable var model: ShareModel
    let download: () -> Void
    let cancel: () -> Void

    var body: some View {
        Group {
            switch model.state {
            case .reading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready(let link), .sending(let link), .added(let link):
                content(link)
            case .noLink:
                message(systemImage: "link", title: "No Link to Download",
                        detail: "Share a page, or a link to a video.")
            case .failed:
                #if os(macOS)
                message(systemImage: "exclamationmark.triangle.fill", title: "Couldn’t Open Dolphin",
                        detail: "Open Dolphin once, then share the link again.")
                #else
                message(systemImage: "exclamationmark.triangle.fill", title: "Couldn’t Add the Link",
                        detail: "Paste the link into Dolphin instead.")
                #endif
            }
        }
        .animation(.snappy, value: model.state.phase)
        .onChange(of: model.options) {
            model.options.keepToH264Resolutions()
            model.options.save()
        }
    }

    // MARK: - The link and its options

    @ViewBuilder
    private func content(_ link: URL) -> some View {
        #if os(macOS)
        VStack(spacing: 0) {
            form(link)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Download", action: download)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.state.isReady)
            }
            .padding([.horizontal, .bottom], 20)
        }
        #else
        NavigationStack {
            form(link)
                .navigationTitle("Dolphin")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", systemImage: "xmark", role: .cancel, action: cancel)
                    }
                }
                .safeAreaBar(edge: .bottom) {
                    downloadButton
                }
        }
        #endif
    }

    private func form(_ link: URL) -> some View {
        Form {
            Section {
                preview(link)
            }
            Section {
                Picker("Download", selection: $model.options.audioOnly) {
                    Label("Video", systemImage: "film").tag(false)
                    Label("Audio Only", systemImage: "music.note").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Group {
                    Picker("Quality", selection: $model.options.resolution) {
                        ForEach(model.options.availableResolutions) { resolution in
                            Text(resolution.title).tag(resolution)
                        }
                    }
                    if VideoDecoding.supportsAV1 {
                        Toggle(isOn: $model.options.h264Only) {
                            Text("Most Compatible")
                            Text("H.264, plays everywhere, up to 1080p")
                        }
                    }
                    Toggle(isOn: $model.options.subtitles) {
                        Text("Subtitles")
                        Text("In the language spoken in the video")
                    }
                }
                // Audio has no resolution, and audio files have no room for subtitles.
                .disabled(model.options.audioOnly)
            }
        }
        .formStyle(.grouped)
        .disabled(!model.state.isReady)
    }

    private func preview(_ link: URL) -> some View {
        HStack(spacing: 14) {
            ZStack {
                Rectangle()
                    .fill(.quaternary)
                if let image = model.image {
                    previewImage(image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    Image(systemName: "play.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: previewWidth, height: previewWidth * 9 / 16)
            .clipShape(.rect(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 3) {
                Text(model.title ?? link.host() ?? link.absoluteString)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Label(displayHost(link), systemImage: "link")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(.smooth, value: model.title)
        .animation(.smooth, value: model.image)
        .accessibilityElement(children: .combine)
    }

    private var previewWidth: CGFloat {
        #if os(macOS)
        96
        #else
        112
        #endif
    }

    private func previewImage(_ image: PlatformImage) -> Image {
        #if os(macOS)
        Image(nsImage: image)
        #else
        Image(uiImage: image)
        #endif
    }

    private func displayHost(_ link: URL) -> String {
        let host = link.host() ?? link.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    #if os(iOS)
    private var downloadButton: some View {
        VStack(spacing: 10) {
            Button(action: download) {
                Group {
                    switch model.state {
                    case .sending:
                        ProgressView()
                    case .added:
                        Label("Added to Dolphin", systemImage: "checkmark")
                    default:
                        Label("Download", systemImage: "arrow.down")
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(!model.state.isReady)

            // Only when Dolphin couldn't be opened, and the link waits for it.
            if model.state.isAdded {
                Text("Starts as soon as you open Dolphin")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }
    #endif

    // MARK: - Messages

    private func message(systemImage: String, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 44, weight: .medium))
                .foregroundStyle(.tint)
            Text(title)
                .font(.headline)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Done", action: cancel)
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .padding(.top, 6)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
    }
}

private extension ShareModel.State {
    /// What the view animates between.
    var phase: Int {
        switch self {
        case .reading: 0
        case .ready: 1
        case .sending: 2
        case .added: 3
        case .noLink: 4
        case .failed: 5
        }
    }

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    var isAdded: Bool {
        if case .added = self { return true }
        return false
    }
}
