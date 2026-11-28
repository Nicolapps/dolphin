import Foundation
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
#else
typealias PlatformViewController = UIViewController
#endif

/// Dolphin in other apps' share sheets (Safari, YouTube, the Mac's Share menu): finds the link in
/// what's shared, a URL or text with a link in it, and hands it to the app, which downloads it
/// with the composer's options. See `Shared/SharedLinks.swift` for how it reaches the app.
final class ShareViewController: PlatformViewController {
    private let model = ShareModel()
    private var isFinished = false

    #if os(macOS)
    override func loadView() {
        view = NSHostingView(rootView: ShareView(model: model) { [weak self] in self?.finish() })
        preferredContentSize = NSSize(width: 340, height: 200)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        Task { await share() }
    }
    #else
    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareView(model: model) { [weak self] in self?.finish() })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await share() }
    }
    #endif

    private func share() async {
        guard let link = await sharedLink() else {
            model.state = .noLink
            return
        }
        #if os(macOS)
        // Opens Dolphin, launching it if needed, which then downloads the link.
        if await open(link) {
            finish()
        } else {
            model.state = .failed
        }
        #else
        // Dolphin downloads the link the next time it's active, or right away if it's running
        // beside the share sheet.
        do {
            try SharedInbox.add(link)
        } catch {
            model.state = .failed
            return
        }
        model.state = .added(link)
        try? await Task.sleep(for: .seconds(1.6))
        finish()
        #endif
    }

    private func finish() {
        guard !isFinished else { return }
        isFinished = true
        extensionContext?.completeRequest(returningItems: nil)
    }

    #if os(macOS)
    /// Opens the app link for a web link with this extension's own app, rather than whichever
    /// copy of Dolphin Launch Services would pick (a build from Xcode, one from TestFlight).
    private func open(_ link: URL) async -> Bool {
        guard let appLink = AppLink.download(link) else { return false }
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

@Observable
final class ShareModel {
    enum State {
        case reading
        /// On iOS, waiting for the app.
        case added(URL)
        case noLink
        case failed
    }

    var state = State.reading
}

/// What the share sheet shows: a moment while it reads what's shared, then, on iOS, that the
/// link is waiting for Dolphin. On the Mac, Dolphin opens with the download instead.
struct ShareView: View {
    let model: ShareModel
    let done: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            switch model.state {
            case .reading:
                ProgressView()
            case .added(let link):
                message(systemImage: "checkmark.circle.fill", title: "Added to Dolphin",
                        detail: "\(link.host() ?? link.absoluteString) downloads as soon as you open Dolphin, with the options you chose there.")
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
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.snappy, value: model.state.isReading)
    }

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
            Button("Done", action: done)
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .padding(.top, 6)
        }
        .transition(.opacity)
    }
}

private extension ShareModel.State {
    var isReading: Bool {
        if case .reading = self { return true }
        return false
    }
}
