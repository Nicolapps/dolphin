import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The pasteboard, and the app that shows files (Finder, Files), which work differently on each
/// platform.
enum Platform {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    /// Copies a file itself, so that it can be pasted into Finder, Mail, Messages and other apps.
    static func copy(file: URL) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([file as NSURL])
        #else
        if let provider = NSItemProvider(contentsOf: file) {
            UIPasteboard.general.itemProviders = [provider]
        }
        #endif
    }

    #if os(macOS)
    /// Opens a file in its default app.
    static func open(_ file: URL) {
        _ = NSWorkspace.shared.open(file)
    }

    static func reveal(_ file: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }
    #else
    /// A link that opens the Files app at a file's folder, or at a folder.
    static func filesAppURL(for file: URL) -> URL? {
        URL(string: file.absoluteString.replacingOccurrences(of: "file://", with: "shareddocuments://"))
    }
    #endif
}

extension URL {
    /// The first web link in some text: a link on its own, or with text around it, as some apps'
    /// share sheets add ("Check this out! https://…"). A link without its scheme counts too.
    static func webLink(in text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let url = URL(string: text), url.isWebLink {
            return url
        }
        guard let detector = linkDetector else { return nil }
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.lazy.compactMap { $0.url }.first { $0.isWebLink }
    }

    /// Made once: the composer looks for a link each time the text in its field changes.
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// An http or https URL, with a host.
    var isWebLink: Bool {
        guard let scheme = scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && host() != nil
    }
}
