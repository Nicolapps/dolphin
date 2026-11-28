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
