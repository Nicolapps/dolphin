import AVFoundation
import CoreMedia

/// Combines the separate video and audio streams that sites like YouTube serve into one MP4.
///
/// This is what yt-dlp would use ffmpeg for. The streams are H.264 and AAC in MP4 containers (see
/// the format selection in `python/dolphin_bridge.py`), so AVFoundation can copy them into a new
/// file as they are, without re-encoding: it takes seconds even for long videos.
nonisolated enum MediaMerger {
    nonisolated enum MergeError: LocalizedError {
        case noVideoTrack
        case cannotExport

        var errorDescription: String? {
            switch self {
            case .noVideoTrack: "The downloaded video stream has no video track."
            case .cannotExport: "The video and audio streams can't be combined."
            }
        }
    }

    static func merge(video videoURL: URL, audio audioURL: URL, to outputURL: URL) async throws {
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)
        guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first else {
            throw MergeError.noVideoTrack
        }
        let videoDuration = try await videoAsset.load(.duration)

        let composition = AVMutableComposition()
        guard let compositionVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw MergeError.cannotExport
        }
        try compositionVideo.insertTimeRange(CMTimeRange(start: .zero, duration: videoDuration), of: videoTrack, at: .zero)
        compositionVideo.preferredTransform = try await videoTrack.load(.preferredTransform)

        if let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first,
           let compositionAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let audioDuration = try await audioAsset.load(.duration)
            let duration = CMTimeMinimum(videoDuration, audioDuration)
            try compositionAudio.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: audioTrack, at: .zero)
        }

        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw MergeError.cannotExport
        }
        try? FileManager.default.removeItem(at: outputURL)
        try await session.export(to: outputURL, as: .mp4)
    }
}
