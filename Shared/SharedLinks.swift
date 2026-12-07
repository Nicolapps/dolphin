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
// - On iOS, an extension isn't meant to open its app. It drops the link into a folder of the app
//   group that both share (`SharedInbox`), and the app downloads what's there whenever it becomes
//   active, or right away if it's running beside the share sheet, as on an iPad. Then it opens
//   the app anyway, with a workaround App Review would refuse (see `ShareViewController`), which
//   makes it active.
//
// Either way, the app downloads the link with the options chosen in the share sheet.

/// A link shared to Dolphin, with the options chosen in the share sheet, if any: without, the
/// app downloads it with the composer's.
nonisolated struct SharedDownload: Codable {
    var link: URL
    var options: DownloadOptions?
}

/// Dolphin's own links: `dolphin://download?url=<link>` downloads a link with the composer's
/// options, which `audio`, `subtitles`, `resolution` and `h264` (`1` or `0`, and a height for
/// `resolution`) replace. Shortcuts and other apps can open them too. `dolphin://shared` only
/// opens the app, which then downloads the links waiting in the shared inbox.
enum AppLink {
    static let scheme = "dolphin"

    /// Opens the app, from the share extension on iOS.
    static let shared = URL(string: "\(scheme)://shared")!

    /// The app link that downloads a web link.
    static func download(_ link: URL, options: DownloadOptions? = nil) -> URL? {
        // Strictly encoded, so that a link's own query (`&`, `=`, `+`) stays whole.
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let value = link.absoluteString.addingPercentEncoding(withAllowedCharacters: unreserved) else {
            return nil
        }
        var string = "\(scheme)://download?url=\(value)"
        if let options {
            string += "&audio=\(options.audioOnly ? 1 : 0)&subtitles=\(options.subtitles ? 1 : 0)"
                + "&resolution=\(options.resolution.rawValue)&h264=\(options.h264Only ? 1 : 0)"
        }
        return URL(string: string)
    }

    /// The web link that an app link downloads, and its options, if it's one.
    static func sharedDownload(in url: URL) -> SharedDownload? {
        guard url.scheme?.lowercased() == scheme, url.host()?.lowercased() == "download",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let value = items.first(where: { $0.name == "url" })?.value,
              let link = URL.webLink(in: value)
        else { return nil }
        func item(_ name: String) -> String? {
            items.first { $0.name == name }?.value
        }
        // Options given in part fill in from the composer's.
        let names = ["audio", "subtitles", "resolution", "h264"]
        guard names.contains(where: { item($0) != nil }) else {
            return SharedDownload(link: link)
        }
        var options = DownloadOptions.saved
        if let audio = item("audio") { options.audioOnly = audio == "1" }
        if let subtitles = item("subtitles") { options.subtitles = subtitles == "1" }
        if let height = item("resolution").flatMap(Int.init) { options.resolution = VideoResolution(rawValue: height) ?? .best }
        if let h264 = item("h264") { options.h264Only = h264 == "1" }
        return SharedDownload(link: link, options: options)
    }
}

#if os(iOS)
/// Links shared to Dolphin on iPhone and iPad, waiting for the app: a file per link in the app
/// group's container, which the share extension adds and the app takes. Each holds a
/// `SharedDownload` in JSON, or, from versions before the share sheet had options, the bare link.
enum SharedInbox {
    nonisolated static let appGroup = AppGroup.identifier
    /// Posted across processes when the share extension adds a link. Named after the app group,
    /// so that another copy of Dolphin (one from TestFlight beside one from AltStore) isn't told.
    private static let darwinNotification = "\(appGroup).shared-link"
    private static let fileExtension = "link"

    private static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appending(path: "Shared Links", directoryHint: .isDirectory)
    }

    /// Adds a link, for the app to download. In the share extension.
    static func add(_ download: SharedDownload) throws {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        // Named after the time, in milliseconds, so the links sort in the order they came; and
        // written beside the inbox, then moved in, so that the app never reads half a file.
        let name = "\(Int(Date.now.timeIntervalSince1970 * 1000))-\(UUID().uuidString).\(fileExtension)"
        let temporary = directory.deletingLastPathComponent().appending(path: name)
        try JSONEncoder().encode(download).write(to: temporary)
        try fileManager.moveItem(at: temporary, to: directory.appending(path: name))

        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(darwinNotification as CFString), nil, nil, true)
    }

    /// Takes the links waiting, oldest first, out of the inbox. In the app.
    static func takeDownloads() -> [SharedDownload] {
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
            if let download = try? JSONDecoder().decode(SharedDownload.self, from: data) {
                return download
            }
            return URL.webLink(in: String(decoding: data, as: UTF8.self)).map { SharedDownload(link: $0) }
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
