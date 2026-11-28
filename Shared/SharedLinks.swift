import Foundation
#if os(iOS)
import CoreFoundation
#endif

// How a link shared to Dolphin from another app's share sheet reaches the app, which downloads
// it: the share extension only finds the link. Downloads need the embedded Python, which is far
// more than an extension may hold in memory, and they must outlive the share sheet.
//
// - On the Mac, an extension can open its app, so the extension opens an app link
//   (`dolphin://download?url=…`), which launches Dolphin if it isn't running.
// - On iOS, an extension can't open its app. It drops the link into a folder of the app group
//   that both share (`SharedInbox`), and the app downloads what's there whenever it becomes
//   active, or right away if it's running beside the share sheet, as on an iPad.
//
// Either way, the app downloads the link with the composer's options.

/// Dolphin's own links: `dolphin://download?url=<link>` downloads a link with the composer's
/// options. Shortcuts and other apps can open them too.
enum AppLink {
    static let scheme = "dolphin"

    /// The app link that downloads a web link.
    static func download(_ link: URL) -> URL? {
        // Strictly encoded, so that a link's own query (`&`, `=`, `+`) stays whole.
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let value = link.absoluteString.addingPercentEncoding(withAllowedCharacters: unreserved) else {
            return nil
        }
        return URL(string: "\(scheme)://download?url=\(value)")
    }

    /// The web link that an app link downloads, if it's one.
    static func linkToDownload(in url: URL) -> URL? {
        guard url.scheme?.lowercased() == scheme, url.host()?.lowercased() == "download",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let value = components.queryItems?.first(where: { $0.name == "url" })?.value
        else { return nil }
        return URL.webLink(in: value)
    }
}

#if os(iOS)
/// Links shared to Dolphin on iPhone and iPad, waiting for the app: a file per link in the app
/// group's container, which the share extension adds and the app takes.
enum SharedInbox {
    static let appGroup = "group.dev.ettlin.nicolas.dolphin"
    /// Posted across processes when the share extension adds a link.
    private static let darwinNotification = "dev.ettlin.nicolas.dolphin.shared-link"
    private static let fileExtension = "link"

    private static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appending(path: "Shared Links", directoryHint: .isDirectory)
    }

    /// Adds a link, for the app to download. In the share extension.
    static func add(_ link: URL) throws {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        // Named after the time, in milliseconds, so the links sort in the order they came; and
        // written beside the inbox, then moved in, so that the app never reads half a file.
        let name = "\(Int(Date.now.timeIntervalSince1970 * 1000))-\(UUID().uuidString).\(fileExtension)"
        let temporary = directory.deletingLastPathComponent().appending(path: name)
        try Data(link.absoluteString.utf8).write(to: temporary)
        try fileManager.moveItem(at: temporary, to: directory.appending(path: name))

        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(darwinNotification as CFString), nil, nil, true)
    }

    /// Takes the links waiting, oldest first, out of the inbox. In the app.
    static func takeLinks() -> [URL] {
        let fileManager = FileManager.default
        guard let directory,
              let names = try? fileManager.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
        else { return [] }
        return names.filter { $0.hasSuffix(".\(fileExtension)") }.sorted().compactMap { name in
            let file = directory.appending(path: name)
            guard let data = try? Data(contentsOf: file),
                  // Removed first: a link that stayed would download again each time.
                  (try? fileManager.removeItem(at: file)) != nil
            else { return nil }
            return URL.webLink(in: String(decoding: data, as: UTF8.self))
        }
    }

    private static var isObserving = false

    /// Starts posting `sharedLinksDidArrive` when the share extension adds a link while the app is
    /// running, as it can on an iPad, with Safari beside Dolphin. In the app.
    static func startObserving() {
        guard !isObserving else { return }
        isObserving = true
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(center, nil, { _, _, _, _, _ in
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .sharedLinksDidArrive, object: nil)
            }
        }, darwinNotification as CFString, nil, .deliverImmediately)
    }
}

extension Notification.Name {
    /// The share extension added links to the inbox (`SharedInbox`).
    nonisolated static let sharedLinksDidArrive = Notification.Name("SharedLinksDidArrive")
}
#endif
