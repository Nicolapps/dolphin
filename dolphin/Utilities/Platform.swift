import Foundation
import UniformTypeIdentifiers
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
        UIPasteboard.general.itemProviders = [itemProvider(for: file)]
        #endif
    }

    /// A file as an item provider, to drag or copy it into another app.
    ///
    /// On macOS, it holds the file's URL too, which is what Finder and file pickers use. On iOS,
    /// it holds only the file's data: with a file URL as well, as `NSItemProvider(contentsOf:)`
    /// adds, apps such as Messages and Mail take the URL and paste a `file://` link instead of the
    /// video.
    static func itemProvider(for file: URL) -> NSItemProvider {
        #if os(macOS)
        return NSItemProvider(contentsOf: file) ?? NSItemProvider(object: file as NSURL)
        #else
        let type = (try? file.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: file.pathExtension)
            ?? .data
        let provider = NSItemProvider()
        provider.suggestedName = file.deletingPathExtension().lastPathComponent
        provider.registerFileRepresentation(for: type, visibility: .all, openInPlace: false) { completion in
            completion(file, false, nil)
            return nil
        }
        return provider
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
