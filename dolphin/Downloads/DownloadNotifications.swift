import CoreGraphics
import Foundation
import Observation
import UserNotifications
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Tells the user when a download finishes or fails while they're in another app, with a local
/// notification that shows the video's thumbnail. Tapping it brings Dolphin forward and previews
/// the file; on the Mac, it also has a Show in Finder button.
///
/// It asks for permission when the user starts their first download, rather than at launch, when
/// they don't know yet what the notifications would be for.
@Observable
final class DownloadNotifications {
    static let shared = DownloadNotifications()

    /// The download whose notification the user tapped, for the library to preview its file. The
    /// library sets it back to nil once it has.
    var previewRequest: String?

    @ObservationIgnored private let delegate = Delegate()
    @ObservationIgnored private var hasAskedForPermission = false

    private var center: UNUserNotificationCenter { .current() }

    nonisolated private static let finishedCategory = "finished"
    nonisolated private static let revealAction = "reveal"
    nonisolated private static let downloadKey = "download"
    nonisolated private static let fileKey = "file"

    /// Takes the taps on Dolphin's notifications. Called at launch, before the app has finished
    /// launching, so as not to miss the tap that launched it.
    func start() {
        delegate.owner = self
        center.delegate = delegate
        #if os(macOS)
        let reveal = UNNotificationAction(identifier: Self.revealAction, title: String(localized: "Show in Finder"))
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.finishedCategory, actions: [reveal], intentIdentifiers: []),
        ])
        #endif
    }

    /// Asks for permission to notify, the first time the user starts a download. The system only
    /// asks the user once: after that, it's in Settings.
    func requestAuthorizationIfNeeded() {
        guard !hasAskedForPermission else { return }
        hasAskedForPermission = true
        Task {
            guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }

    /// Notifies that a download finished, with its thumbnail, cached at `thumbnail` if it was.
    func downloadFinished(_ download: Download, thumbnail: URL) async {
        guard let file = download.file else { return }
        let content = UNMutableNotificationContent()
        content.title = download.displayTitle
        content.body = download.kind == .audio
            ? String(localized: "The audio finished downloading.")
            : String(localized: "The video finished downloading.")
        content.categoryIdentifier = Self.finishedCategory
        content.userInfo = [Self.downloadKey: download.id, Self.fileKey: file.path]
        await post(content, for: download, thumbnail: thumbnail)
    }

    /// Notifies that a download failed, with its error.
    func downloadFailed(_ download: Download, message: String) async {
        let content = UNMutableNotificationContent()
        content.title = download.displayTitle
        content.body = String(localized: "Couldn’t download: \(message)")
        content.userInfo = [Self.downloadKey: download.id]
        await post(content, for: download, thumbnail: nil)
    }

    private func post(_ content: UNMutableNotificationContent, for download: Download, thumbnail: URL?) async {
        guard !isAppInFront else { return }
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        content.sound = .default
        content.threadIdentifier = "downloads"
        if let attachment = await attachment(for: download, cached: thumbnail) {
            content.attachments = [attachment]
        }
        // By the download's ID, so that a retry's notification replaces the failure's.
        let request = UNNotificationRequest(identifier: download.id, content: content, trigger: nil)
        try? await center.add(request)
    }

    /// Whether the user is looking at Dolphin: there's no need to tell them, they can see it.
    private var isAppInFront: Bool {
        #if os(macOS)
        // With its window closed, the app can be active while the user can't see the library.
        NSApplication.shared.isActive && NSApplication.shared.windows.contains { $0.isVisible && $0.canBecomeMain }
        #else
        UIApplication.shared.applicationState == .active
        #endif
    }

    /// The thumbnail, for the notification. The system moves an attachment's file into its own
    /// store, so this is a copy of the cached one, or else the site's thumbnail, which a failed
    /// download may have, written out for the occasion.
    private func attachment(for download: Download, cached: URL?) async -> UNNotificationAttachment? {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appending(path: "Notifications", directoryHint: .isDirectory)
        let copy = directory.appending(path: "\(UUID().uuidString).jpg")
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            if let cached, fileManager.fileExists(atPath: cached.path) {
                try fileManager.copyItem(at: cached, to: copy)
            } else if let thumbnail = download.thumbnail {
                await Thumbnails.save(thumbnail, to: copy)
            }
            guard fileManager.fileExists(atPath: copy.path) else { return nil }
            return try UNNotificationAttachment(identifier: "thumbnail", url: copy, options: nil)
        } catch {
            try? fileManager.removeItem(at: copy)
            return nil
        }
    }

    // MARK: - Taps

    fileprivate func handle(action: String, downloadID: String?, filePath: String?) {
        #if os(macOS)
        if action == Self.revealAction {
            if let filePath {
                Platform.reveal(URL(filePath: filePath))
            }
            return
        }
        #endif
        guard action == UNNotificationDefaultActionIdentifier else { return }
        #if os(macOS)
        NSApplication.shared.activate()
        // Closing the window leaves the app running. Bring the window back, as clicking the app
        // in the Dock does, for the library to preview the file in.
        if !NSApplication.shared.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
            _ = NSApplication.shared.delegate?.applicationShouldHandleReopen?(NSApplication.shared, hasVisibleWindows: false)
        }
        #endif
        if filePath != nil {
            previewRequest = downloadID
        }
    }

    /// The notification center's delegate, which has to be an NSObject.
    private final class Delegate: NSObject, UNUserNotificationCenterDelegate {
        weak var owner: DownloadNotifications?

        /// The app only posts notifications while it isn't in front, so one that arrives while it
        /// is was posted just as the user came back: show it anyway, as they'd have missed it.
        nonisolated func userNotificationCenter(
            _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
        ) {
            completionHandler([.banner, .list, .sound])
        }

        nonisolated func userNotificationCenter(
            _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
            withCompletionHandler completionHandler: @escaping () -> Void
        ) {
            let userInfo = response.notification.request.content.userInfo
            let action = response.actionIdentifier
            let downloadID = userInfo[DownloadNotifications.downloadKey] as? String
            let filePath = userInfo[DownloadNotifications.fileKey] as? String
            Task { @MainActor in
                self.owner?.handle(action: action, downloadID: downloadID, filePath: filePath)
            }
            completionHandler()
        }
    }
}
