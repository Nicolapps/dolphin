import Foundation
import Observation

/// One URL the user asked to download.
@Observable
final class Download: Identifiable {
    enum Kind: String, CaseIterable, Identifiable {
        case video
        case audio
        var id: Self { self }
    }

    enum State: Equatable {
        case queued
        case running
        case merging
        case finished(URL)
        case failed(String)
        case cancelled

        var isActive: Bool {
            switch self {
            case .queued, .running, .merging: true
            default: false
            }
        }
    }

    let id = UUID().uuidString
    let url: String
    let kind: Kind
    let maxHeight: Int?

    var title: String?
    var state: State = .queued
    var status = "Waiting"
    /// 0...1 when known.
    var progress: Double?
    var log: [String] = []

    init(url: String, kind: Kind, maxHeight: Int?) {
        self.url = url
        self.kind = kind
        self.maxHeight = maxHeight
    }
}

/// Runs downloads with yt-dlp, in the embedded Python, and turns what it downloads into files
/// the user can play: it merges separate video and audio streams, and moves the result to the
/// Downloads folder (macOS) or the app's Documents folder, which shows in the Files app (iOS).
@Observable
final class DownloadManager {
    enum EngineState: Equatable {
        case starting
        case ready(version: String)
        case failed(String)
    }

    private(set) var engine = EngineState.starting
    private(set) var downloads: [Download] = []

    private let runtime = PythonRuntime.shared
    private let fileManager = FileManager.default

    init() {
        runtime.onEvent = { [weak self] data in
            guard let self else { return }
            Task { @MainActor in self.handle(data) }
        }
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

    func add(url: String, kind: Download.Kind, maxHeight: Int?) {
        let download = Download(url: url.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, maxHeight: maxHeight)
        downloads.insert(download, at: 0)
        var job: [String: Any] = [
            "id": download.id,
            "action": "download",
            "url": download.url,
            "kind": kind.rawValue,
            "output_dir": workDirectory(for: download).path,
        ]
        if let maxHeight {
            job["max_height"] = maxHeight
        }
        runtime.run(job: job)
    }

    func cancel(_ download: Download) {
        guard download.state.isActive else { return }
        if runtime.cancel(jobID: download.id) {
            // It hadn't started, so no event will come back.
            finish(download, state: .cancelled)
        } else {
            download.status = "Cancelling…"
        }
    }

    func remove(_ download: Download) {
        cancel(download)
        downloads.removeAll { $0.id == download.id }
    }

    func clearInactive() {
        downloads.removeAll { !$0.state.isActive }
    }

    // MARK: - Events from Python

    private struct Event: Decodable {
        struct File: Decodable {
            let path: String
            let kind: String
            let ext: String?
        }

        let job: String?
        let type: String
        let message: String?
        let level: String?
        let version: String?
        let details: String?
        let stream: Int?
        let streams: Int?
        let downloaded: Double?
        let total: Double?
        let title: String?
        let files: [File]?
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
        guard let download = downloads.first(where: { $0.id == jobID }) else { return }

        switch event.type {
        case "status":
            download.state = .running
            download.status = event.message ?? ""
        case "progress":
            download.state = .running
            let streams = Double(max(event.streams ?? 1, 1))
            if let downloaded = event.downloaded, let total = event.total, total > 0 {
                let streamFraction = min(downloaded / total, 1)
                download.progress = (Double(event.stream ?? 0) + streamFraction) / streams
            }
        case "log":
            if let message = event.message {
                download.log.append(message)
                if download.log.count > 500 { download.log.removeFirst(download.log.count - 500) }
            }
        case "done":
            download.title = event.title
            download.state = .merging
            download.progress = nil
            download.status = (event.files?.count ?? 0) > 1 ? "Combining video and audio" : "Saving"
            let files = (event.files ?? []).map { (url: URL(filePath: $0.path), kind: $0.kind) }
            let title = event.title ?? "Video"
            Task { await finalize(download, files: files, title: title) }
        case "error":
            if let details = event.details { download.log.append(details) }
            finish(download, state: .failed(event.message ?? "Unknown error"))
        case "cancelled":
            finish(download, state: .cancelled)
        default:
            break
        }
    }

    private func finalize(_ download: Download, files: [(url: URL, kind: String)], title: String) async {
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
            finish(download, state: .finished(output))
        } catch {
            finish(download, state: .failed(error.localizedDescription))
        }
    }

    private func finish(_ download: Download, state: Download.State) {
        download.state = state
        download.progress = nil
        download.status = switch state {
        case .finished: "Done"
        case .failed(let message): message
        case .cancelled: "Cancelled"
        default: download.status
        }
        try? fileManager.removeItem(at: workDirectory(for: download))
    }

    private func workDirectory(for download: Download) -> URL {
        fileManager.temporaryDirectory.appending(path: "downloads/\(download.id)", directoryHint: .isDirectory)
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
}
