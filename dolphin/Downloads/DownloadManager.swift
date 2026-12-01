import CoreGraphics
import Foundation
import Observation
#if os(macOS)
import AppKit
#endif

/// Runs downloads with yt-dlp, in the embedded Python, and turns what it downloads into files
/// the user can play: it merges separate video and audio streams, and moves the result to the
/// Downloads folder (macOS) or the app's Documents folder, which shows in the Files app (iOS).
///
/// Finished downloads make up the library, which is kept between launches with a thumbnail for
/// each (see `LibraryRecord` and `Thumbnails`).
@Observable
final class DownloadManager {
    enum EngineState: Equatable {
        case starting
        case ready(version: String)
        case failed(String)

        var failureMessage: String? {
            if case .failed(let message) = self { return message }
            return nil
        }
    }

    private(set) var engine = EngineState.starting
    /// Newest first.
    private(set) var downloads: [Download] = []
    /// How many downloads finished, and failed, since launch: the app gives haptic feedback when
    /// these change.
    private(set) var finishedCount = 0
    private(set) var failedCount = 0

    private let runtime = PythonRuntime.shared
    private let fileManager = FileManager.default
    /// Fetches of the site's thumbnail, by download.
    @ObservationIgnored private var thumbnailTasks: [String: Task<Void, Never>] = [:]
    #if os(iOS)
    /// Keeps downloads going when the user leaves the app.
    @ObservationIgnored private let background = BackgroundDownloads()
    #endif

    init() {
        #if os(iOS)
        background.manager = self
        #endif
        runtime.onEvent = { [weak self] data in
            guard let self else { return }
            Task { @MainActor in self.handle(data) }
        }
        DownloadNotifications.shared.start()
        loadLibrary()
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "yt-dlp")
        runtime.start(cacheDirectory: caches)
    }

    /// Where finished files go.
    var outputDirectory: URL {
        #if os(macOS)
        fileManager.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        #else
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #endif
    }

    var activeCount: Int {
        downloads.filter { $0.state.isActive }.count
    }

    // MARK: - Downloads

    @discardableResult
    /// Downloads a link with the options of the composer or the share sheet.
    func add(url: String, options: DownloadOptions) -> Download {
        add(url: url, kind: options.audioOnly ? .audio : .video, includesSubtitles: options.includesSubtitles,
            maxHeight: options.maxHeight, allowsAV1: options.allowsAV1)
    }

    func add(url: String, kind: Download.Kind, includesSubtitles: Bool, maxHeight: Int? = nil,
             allowsAV1: Bool = true) -> Download {
        let download = Download(url: url.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind,
                                includesSubtitles: includesSubtitles, maxHeight: maxHeight, allowsAV1: allowsAV1)
        downloads.insert(download, at: 0)
        start(download)
        #if os(iOS)
        background.begin(download)
        #endif
        updateDockBadge()
        DownloadNotifications.shared.requestAuthorizationIfNeeded()
        return download
    }

    /// Starts a failed or cancelled download again, in its place in the list.
    func retry(_ download: Download) {
        guard !download.state.isActive, download.file == nil,
              let index = downloads.firstIndex(where: { $0.id == download.id }) else { return }
        let retried = Download(url: download.url, kind: download.kind, includesSubtitles: download.includesSubtitles,
                               maxHeight: download.maxHeight, allowsAV1: download.allowsAV1)
        retried.title = download.title
        retried.uploader = download.uploader
        retried.duration = download.duration
        retried.thumbnail = download.thumbnail
        forget(download)
        downloads[index] = retried
        start(retried)
        #if os(iOS)
        background.begin(retried)
        #endif
        updateDockBadge()
    }

    func cancel(_ download: Download) {
        // Combining the streams once they're downloaded can't be stopped, and only takes seconds.
        guard download.state == .queued || download.state == .running, !download.isCancelling else { return }
        if runtime.cancel(jobID: download.id) {
            // It hadn't started, so no event will come back.
            finish(download, state: .cancelled)
        } else {
            download.isCancelling = true
            download.status = "Cancelling…"
        }
    }

    #if os(iOS)
    /// Stops downloads right away when the system ends the background task they ran in (see
    /// `BackgroundDownloads`), and marks them cancelled, so that they can be tried again. yt-dlp
    /// stops at its next progress update, once the app runs again, and what it reports then is
    /// ignored. Combining streams that are already downloaded isn't stopped: it takes seconds.
    func stopForBackgroundExpiration(_ ids: [String]) {
        for download in downloads where ids.contains(download.id) {
            guard download.state == .queued || download.state == .running else { continue }
            runtime.cancel(jobID: download.id)
            finish(download, state: .cancelled)
        }
    }
    #endif

    /// Removes a download from the list. Its file, if it has one, stays where it is.
    func remove(_ download: Download) {
        cancel(download)
        downloads.removeAll { $0.id == download.id }
        forget(download)
        saveLibrary()
        updateDockBadge()
        #if os(iOS)
        background.update()
        #endif
    }

    /// Removes all but the downloads in progress from the list. The files stay where they are.
    func clearInactive() {
        let cleared = downloads.filter { !$0.state.isActive }
        downloads.removeAll { !$0.state.isActive }
        for download in cleared {
            forget(download)
        }
        saveLibrary()
    }

    /// Moves a finished download's file to the Trash on macOS, or deletes it on iOS, where apps'
    /// files have no Trash, and removes the download from the list.
    func deleteFile(of download: Download) throws {
        guard let file = download.file else { return }
        try delete(file)
        for subtitles in download.subtitles {
            try? delete(subtitles)
        }
        remove(download)
    }

    private func delete(_ file: URL) throws {
        #if os(macOS)
        try fileManager.trashItem(at: file, resultingItemURL: nil)
        #else
        try fileManager.removeItem(at: file)
        #endif
    }

    /// Removes finished downloads whose file was moved or deleted outside the app.
    func removeMissingFiles() {
        let missing = downloads.filter { download in
            guard let file = download.file else { return false }
            return !fileManager.fileExists(atPath: file.path)
        }
        guard !missing.isEmpty else { return }
        downloads.removeAll { download in missing.contains { $0.id == download.id } }
        for download in missing {
            forget(download)
        }
        saveLibrary()
    }

    /// Loads the cached thumbnail of a download from the library, the first time it's shown, or
    /// makes one from the video if there's none (the app quit before saving it).
    func loadThumbnail(for download: Download) async {
        guard download.thumbnail == nil, let file = download.file, !download.hasLoadedThumbnail else { return }
        download.hasLoadedThumbnail = true
        let cached = thumbnailFile(for: download.id)
        if let image = await Thumbnails.load(from: cached) {
            download.thumbnail = image
        } else if download.kind == .video, let frame = await Thumbnails.frame(of: file) {
            download.thumbnail = frame
            await Thumbnails.save(frame, to: cached)
        }
    }

    private func start(_ download: Download) {
        var job: [String: Any] = [
            "id": download.id,
            "action": "download",
            "url": download.url,
            "output_dir": workDirectory(forJob: download.id).path,
            "audio_only": download.kind == .audio,
            "subtitles": download.includesSubtitles,
            "av1": download.allowsAV1 && VideoDecoding.supportsAV1,
        ]
        if let maxHeight = download.maxHeight {
            job["max_height"] = maxHeight
        }
        runtime.run(job: job)
    }

    /// Drops what the app keeps about a download besides its file: its thumbnail.
    private func forget(_ download: Download) {
        thumbnailTasks.removeValue(forKey: download.id)?.cancel()
        try? fileManager.removeItem(at: thumbnailFile(for: download.id))
    }

    // MARK: - Events from Python

    private struct Event: Decodable {
        struct File: Decodable {
            let path: String
            let kind: String
            let ext: String?
        }

        struct Subtitles: Decodable {
            let path: String
            let language: String
        }

        let job: String?
        let type: String
        let message: String?
        let level: String?
        let version: String?
        let details: String?
        // info
        let title: String?
        let uploader: String?
        let duration: Double?
        let thumbnails: [String]?
        let height: Double?
        let size: Double?
        // progress
        let fraction: Double?
        let downloaded: Double?
        let total: Double?
        let speed: Double?
        let eta: Double?
        // done
        let files: [File]?
        let subtitles: [Subtitles]?
    }

    private func handle(_ data: Data) {
        guard let event = try? JSONDecoder().decode(Event.self, from: data) else { return }

        guard let jobID = event.job else {
            switch event.type {
            case "ready": engine = .ready(version: event.version ?? "?")
            case "failed": engine = .failed(event.message ?? "Python failed to start")
            default: break
            }
            return
        }
        guard let download = downloads.first(where: { $0.id == jobID }) else {
            // Removed from the list while it ran: throw away what it downloaded.
            if ["done", "error", "cancelled"].contains(event.type) {
                try? fileManager.removeItem(at: workDirectory(forJob: jobID))
            }
            return
        }
        guard download.state.isActive else {
            // Stopped without waiting for yt-dlp (see `stopForBackgroundExpiration`): what it
            // reports since is stale.
            if ["done", "error", "cancelled"].contains(event.type) {
                try? fileManager.removeItem(at: workDirectory(forJob: jobID))
            }
            return
        }
        #if os(iOS)
        defer { background.update() }
        #endif

        switch event.type {
        case "status":
            download.state = .running
            download.status = event.message ?? ""
        case "info":
            download.state = .running
            if let title = event.title, !title.isEmpty {
                download.title = title
            }
            download.uploader = event.uploader ?? download.uploader
            download.duration = event.duration ?? download.duration
            download.height = event.height.flatMap { Int(exactly: $0.rounded()) }
            download.totalBytes = event.size.flatMap { Int64(exactly: $0.rounded()) }
            fetchThumbnail(for: download, candidates: (event.thumbnails ?? []).compactMap { URL(string: $0) })
        case "progress":
            download.state = .running
            download.progress = event.fraction ?? download.progress
            download.downloadedBytes = event.downloaded.flatMap { Int64(exactly: $0.rounded()) }
            download.totalBytes = event.total.flatMap { Int64(exactly: $0.rounded()) } ?? download.totalBytes
            download.speed = event.speed
            download.timeRemaining = event.eta
            DockProgress.shared.setNeedsUpdate(from: self)
        case "log":
            if let message = event.message {
                download.log.append(message)
                if download.log.count > 500 { download.log.removeFirst(download.log.count - 500) }
            }
        case "done":
            if let title = event.title, !title.isEmpty {
                download.title = title
            }
            download.state = .merging
            download.progress = nil
            download.speed = nil
            download.timeRemaining = nil
            download.status = (event.files?.count ?? 0) > 1 ? "Combining video and audio" : "Saving"
            let files = (event.files ?? []).map { (url: URL(filePath: $0.path), kind: $0.kind) }
            let subtitles = (event.subtitles ?? []).map { (url: URL(filePath: $0.path), language: $0.language) }
            let title = download.title ?? "Video"
            Task { await finalize(download, files: files, subtitles: subtitles, title: title) }
        case "error":
            if let details = event.details { download.log.append(details) }
            finish(download, state: .failed(event.message ?? "Unknown error"))
        case "cancelled":
            finish(download, state: .cancelled)
        default:
            break
        }
    }

    private func finalize(
        _ download: Download, files: [(url: URL, kind: String)], subtitles: [(url: URL, language: String)], title: String
    ) async {
        do {
            let output: URL
            if let video = files.first(where: { $0.kind == "video" }), let audio = files.first(where: { $0.kind == "audio" }) {
                output = uniqueURL(named: title, extension: "mp4")
                try await MediaMerger.merge(video: video.url, audio: audio.url, to: output)
            } else if let file = files.first {
                let fileExtension = file.url.pathExtension.isEmpty ? "mp4" : file.url.pathExtension
                output = uniqueURL(named: title, extension: fileExtension)
                try fileManager.moveItem(at: file.url, to: output)
            } else {
                throw CocoaError(.fileNoSuchFile)
            }
            download.subtitles = moveSubtitles(subtitles, nextTo: output)
            download.totalBytes = fileSize(of: output) ?? download.totalBytes
            download.finishedAt = .now
            // Its thumbnail is settled below, rather than loaded from the cache by its card.
            download.hasLoadedThumbnail = true
            finish(download, state: .finished(output))
            saveLibrary()
            await makeThumbnail(for: download, from: output)
            await DownloadNotifications.shared.downloadFinished(download, thumbnail: thumbnailFile(for: download.id))
        } catch {
            finish(download, state: .failed(error.localizedDescription))
        }
    }

    private func finish(_ download: Download, state: Download.State) {
        download.state = state
        download.isCancelling = false
        download.progress = nil
        download.speed = nil
        download.timeRemaining = nil
        download.status = switch state {
        case .finished: "Done"
        case .failed(let message): message
        case .cancelled: "Cancelled"
        default: download.status
        }
        switch state {
        case .finished: finishedCount += 1
        case .failed: failedCount += 1
        default: break
        }
        try? fileManager.removeItem(at: workDirectory(forJob: download.id))
        updateDockBadge()
        if case .failed(let message) = state {
            Task { await DownloadNotifications.shared.downloadFailed(download, message: message) }
        }
        #if os(iOS)
        background.update()
        #endif
    }

    /// Shows how many downloads are running on the app's icon in the Dock, which is there even
    /// when the window is closed, and how far along they are (`DockProgress`).
    private func updateDockBadge() {
        #if os(macOS)
        let count = activeCount
        NSApplication.shared.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        #endif
        DockProgress.shared.setNeedsUpdate(from: self)
    }

    private func workDirectory(forJob id: String) -> URL {
        fileManager.temporaryDirectory.appending(path: "downloads/\(id)", directoryHint: .isDirectory)
    }

    private func fileSize(of file: URL) -> Int64? {
        guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return nil }
        return Int64(size)
    }

    /// A file name from the video's title that doesn't overwrite an existing file.
    private func uniqueURL(named title: String, extension fileExtension: String) -> URL {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        var name = title.components(separatedBy: forbidden).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if name.isEmpty { name = "Video" }
        name = String(name.prefix(150))

        try? fileManager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        var candidate = outputDirectory.appending(path: "\(name).\(fileExtension)")
        var counter = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = outputDirectory.appending(path: "\(name) \(counter).\(fileExtension)")
            counter += 1
        }
        return candidate
    }

    /// Moves the subtitles next to the video, named after it: "Title.mp4" gets "Title.fr.srt",
    /// which players such as IINA and VLC load with the video.
    private func moveSubtitles(_ subtitles: [(url: URL, language: String)], nextTo video: URL) -> [URL] {
        let name = video.deletingPathExtension().lastPathComponent
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        return subtitles.compactMap { subtitle -> URL? in
            let language = String(subtitle.language.unicodeScalars.filter { allowed.contains($0) })
            let destination = video.deletingLastPathComponent().appending(path: "\(name).\(language).srt")
            // The video's name is new, so a file with this name is a leftover.
            try? fileManager.removeItem(at: destination)
            do {
                try fileManager.moveItem(at: subtitle.url, to: destination)
                return destination
            } catch {
                return nil
            }
        }
    }

    // MARK: - Thumbnails

    /// Fetches the site's thumbnail as soon as yt-dlp has found it, so that it shows while the
    /// video downloads. The candidates are best first, and the best ones don't always exist.
    private func fetchThumbnail(for download: Download, candidates: [URL]) {
        guard download.thumbnail == nil, !candidates.isEmpty else { return }
        thumbnailTasks[download.id] = Task {
            for candidate in candidates {
                guard !Task.isCancelled else { return }
                if let image = await Thumbnails.fetch(candidate) {
                    download.thumbnail = image
                    return
                }
            }
        }
    }

    /// Settles on the thumbnail of a finished download, a frame from the video when the site's
    /// couldn't be fetched, and caches it for the library.
    private func makeThumbnail(for download: Download, from file: URL) async {
        if let task = thumbnailTasks.removeValue(forKey: download.id) {
            await task.value
        }
        if download.thumbnail == nil, download.kind == .video {
            download.thumbnail = await Thumbnails.frame(of: file)
        }
        // Unless it was removed from the list in the meantime.
        guard let thumbnail = download.thumbnail, downloads.contains(where: { $0.id == download.id }) else { return }
        await Thumbnails.save(thumbnail, to: thumbnailFile(for: download.id))
    }

    // MARK: - The library

    /// Application Support, which is the app's own (its container's) on both platforms.
    private var supportDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Dolphin", directoryHint: .isDirectory)
    }

    private var libraryFile: URL {
        supportDirectory.appending(path: "Library.json")
    }

    private var thumbnailsDirectory: URL {
        supportDirectory.appending(path: "Thumbnails", directoryHint: .isDirectory)
    }

    private func thumbnailFile(for id: String) -> URL {
        thumbnailsDirectory.appending(path: "\(id).jpg")
    }

    private func loadLibrary() {
        guard let data = try? Data(contentsOf: libraryFile),
              let records = try? JSONDecoder().decode([LibraryRecord].self, from: data) else { return }
        downloads = records.compactMap { record in
            let file = outputDirectory.appending(path: record.fileName)
            guard fileManager.fileExists(atPath: file.path) else { return nil }
            let download = Download(id: record.id, url: record.url, kind: record.kind ?? .video,
                                    includesSubtitles: !(record.subtitleFiles ?? []).isEmpty, createdAt: record.createdAt)
            download.title = record.title
            download.uploader = record.uploader
            download.duration = record.duration
            download.height = record.height
            download.totalBytes = record.fileSize
            download.finishedAt = record.finishedAt
            download.subtitles = (record.subtitleFiles ?? []).map { outputDirectory.appending(path: $0) }
            download.state = .finished(file)
            download.status = "Done"
            return download
        }
        removeOrphanedThumbnails()
        if downloads.count != records.count {
            saveLibrary()
        }
    }

    private func saveLibrary() {
        let records = downloads.compactMap { download -> LibraryRecord? in
            guard let file = download.file else { return nil }
            return LibraryRecord(
                id: download.id, url: download.url, kind: download.kind, title: download.title, uploader: download.uploader,
                duration: download.duration, height: download.height, fileName: file.lastPathComponent,
                subtitleFiles: download.subtitles.map(\.lastPathComponent), fileSize: download.totalBytes,
                createdAt: download.createdAt, finishedAt: download.finishedAt
            )
        }
        do {
            try fileManager.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
            try JSONEncoder().encode(records).write(to: libraryFile, options: .atomic)
        } catch {
            print("Couldn't save the library: \(error)")
        }
    }

    private func removeOrphanedThumbnails() {
        let known = Set(downloads.map { $0.id })
        let files = (try? fileManager.contentsOfDirectory(at: thumbnailsDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in files where !known.contains(file.deletingPathExtension().lastPathComponent) {
            try? fileManager.removeItem(at: file)
        }
    }
}

/// What the app remembers about a finished download between launches, in Library.json.
nonisolated struct LibraryRecord: Codable {
    var id: String
    var url: String
    /// Optional, as libraries saved by the version without audio downloads don't have it.
    var kind: Download.Kind?
    var title: String?
    var uploader: String?
    var duration: Double?
    var height: Int?
    /// The name of the file in the output directory. Not its path: the app's container, where the
    /// files are on iOS, moves when the app is reinstalled.
    var fileName: String
    /// The names of the SubRip files next to it. Optional, as libraries saved by earlier versions
    /// don't have them.
    var subtitleFiles: [String]?
    var fileSize: Int64?
    var createdAt: Date
    var finishedAt: Date?
}
