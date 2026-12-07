#if os(iOS)
import BackgroundTasks
import Foundation

/// Keeps downloads going when the user leaves the app on iPhone and iPad, with a continued
/// processing task (iOS 26), whose progress the system shows in a Live Activity.
///
/// One task covers the whole queue rather than one per download. Python runs jobs one at a time,
/// so a task per download would leave every queued download with a task of its own that reports
/// no progress while it waits, which is what the system expires first, and a Live Activity for
/// each. And a task has to start from something the user does: a download that only starts once
/// the one before it finishes, perhaps with the app in the background, couldn't start its own.
/// So the first download the user starts submits a task, downloads they start while it runs join
/// it, and it ends once none of them is left to download.
///
/// Its identifiers are `<bundle ID>.downloads.<UUID>`, which the wildcard identifiers in the
/// Info.plist (`BGTaskSchedulerPermittedIdentifiers`) allow: a launch handler is registered once
/// per identifier, just before its request is submitted, and registering an identifier twice
/// would end the app. Xcode writes the bundle ID into those when it builds the app, so they read
/// `dev.ettlin.nicolas.dolphin.downloads.*` and `dev.ettlin.nicolas.dolphin.*`. The second is for
/// AltStore Classic, which installs the app under a bundle ID of its own,
/// `dev.ettlin.nicolas.dolphin.<team ID>` (see `AppGroup`), and doesn't change the Info.plist's
/// identifiers: the task's identifier still starts with the bundle ID the app runs as, as the
/// system wants, and the second wildcard still allows it.
///
/// If the system expires the task, or the user stops it from the Live Activity, the downloads it
/// covers stop and show as cancelled, so that they can be tried again.
final class BackgroundDownloads {
    weak var manager: DownloadManager?

    private enum Phase {
        case idle
        /// Submitted, and waiting for the system to start it.
        case submitted(identifier: String)
        case running(BGContinuedProcessingTask)
    }

    private var phase = Phase.idle
    /// The downloads the task covers, by ID, in the order they started.
    private var batch: [String] = []
    private var shownTitle = ""
    private var shownSubtitle = ""

    /// Each download counts for this many units of the task's progress.
    private static let unitsPerDownload: Int64 = 1000

    private static let identifierPrefix = "\(Bundle.main.bundleIdentifier ?? "dev.ettlin.nicolas.dolphin").downloads."

    /// Covers a download the user just started (or tried again), submitting a task if none is
    /// running or waiting to.
    func begin(_ download: Download) {
        if case .idle = phase {
            batch = [download.id]
            submit()
        } else {
            if !batch.contains(download.id) {
                batch.append(download.id)
            }
            update()
        }
    }

    /// Reports the downloads' progress to the system, and ends the task once they're done. Call
    /// it whenever a download's progress or state changes.
    func update() {
        guard !batch.isEmpty, let manager else { return }
        let downloads = Dictionary(manager.downloads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let covered = batch.compactMap { downloads[$0] }
        let active = covered.filter { $0.state.isActive }
        guard !active.isEmpty else {
            end(success: !covered.contains { $0.errorMessage != nil })
            return
        }
        guard case .running(let task) = phase else { return }

        // Removed and finished downloads count as done; one that's being combined with its audio
        // is all but done.
        let units = Self.unitsPerDownload
        let completed = batch.reduce(Int64(0)) { sum, id in
            guard let download = downloads[id] else { return sum + units }
            let done: Int64 = switch download.state {
            case .queued: 0
            case .running: Int64((download.progress ?? 0) * Double(units - 1))
            case .merging: units - 1
            case .finished, .failed, .cancelled: units
            }
            return sum + done
        }
        let progress = task.progress
        progress.totalUnitCount = Int64(batch.count) * units
        // yt-dlp's estimate can go back a little when it learns the size of a stream.
        progress.completedUnitCount = max(progress.completedUnitCount, completed)

        let (title, subtitle) = Self.describe(active)
        if title != shownTitle || subtitle != shownSubtitle {
            shownTitle = title
            shownSubtitle = subtitle
            task.updateTitle(title, subtitle: subtitle)
        }
    }

    // MARK: - The task

    private func submit() {
        guard let manager else { return }
        let identifier = Self.identifierPrefix + UUID().uuidString
        // On the main queue, where the downloads are.
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { @Sendable [weak self] task in
            MainActor.assumeIsolated {
                self?.launch(task)
            }
        }
        guard registered else {
            print("Couldn't register the background task \(identifier): is it allowed in the Info.plist?")
            return
        }

        let active = batch.compactMap { id in manager.downloads.first { $0.id == id } }
        let (title, subtitle) = Self.describe(active)
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        // If the system is already running as many tasks as it allows, start this one when it
        // can, rather than not at all. The downloads run in the meantime while the app is open.
        request.strategy = .queue
        do {
            try BGTaskScheduler.shared.submit(request)
            phase = .submitted(identifier: identifier)
            shownTitle = title
            shownSubtitle = subtitle
        } catch {
            // The downloads still run while the app is open.
            print("Couldn't submit the background task: \(error)")
        }
    }

    private func launch(_ task: BGTask) {
        guard case .submitted(let identifier) = phase, identifier == task.identifier,
              let task = task as? BGContinuedProcessingTask else {
            // The downloads it was for ended before the system started it.
            task.setTaskCompleted(success: true)
            return
        }
        phase = .running(task)
        // Called when the system needs the resources back, or when the user stops the task from
        // its Live Activity. Not necessarily on the main queue.
        task.expirationHandler = { @Sendable [weak self] in
            Task { @MainActor in
                self?.expire(identifier)
            }
        }
        task.progress.totalUnitCount = Int64(batch.count) * Self.unitsPerDownload
        task.progress.completedUnitCount = 0
        update()
    }

    /// Stops the downloads the task covers, as the app won't get to run them in the background.
    private func expire(_ identifier: String) {
        guard case .running(let task) = phase, task.identifier == identifier else { return }
        let stopped = batch
        phase = .idle
        batch = []
        manager?.stopForBackgroundExpiration(stopped)
        task.setTaskCompleted(success: false)
    }

    private func end(success: Bool) {
        switch phase {
        case .idle:
            break
        case .submitted(let identifier):
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        case .running(let task):
            if success {
                task.progress.completedUnitCount = task.progress.totalUnitCount
            }
            task.setTaskCompleted(success: success)
        }
        phase = .idle
        batch = []
    }

    /// The task's title and subtitle in the Live Activity: how many downloads are left, and the
    /// one under way.
    private static func describe(_ active: [Download]) -> (title: String, subtitle: String) {
        let title = switch active.count {
        case 0, 1: active.first?.kind == .audio ? "Downloading audio" : "Downloading a video"
        default: active.allSatisfy { $0.kind == .audio }
            ? "Downloading \(active.count) audio files" : "Downloading \(active.count) videos"
        }
        // Python runs one job at a time, the oldest first.
        let current = active.first { $0.state == .running || $0.state == .merging } ?? active.first
        let subtitle: String
        if let current {
            subtitle = current.state == .merging ? current.status
                : current.title ?? current.site.map { "From \($0)" } ?? current.url
        } else {
            subtitle = ""
        }
        return (title, subtitle)
    }
}
#endif
