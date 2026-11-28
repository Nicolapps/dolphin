import AVFoundation
import CoreMedia
import Foundation

/// Combines the separate video and audio streams that sites like YouTube serve into one MP4.
///
/// This is what yt-dlp would use ffmpeg for. The streams are H.264 (or, on devices that decode it,
/// AV1) and AAC in MP4 containers (see the format selection in `python/dolphin_bridge.py`), so
/// AVFoundation can copy them into a new file as they are, without re-encoding: it takes seconds
/// even for long videos.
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
        let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first

        let composition = AVMutableComposition()
        guard let compositionVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw MergeError.cannotExport
        }
        try compositionVideo.insertTimeRange(CMTimeRange(start: .zero, duration: videoDuration), of: videoTrack, at: .zero)
        compositionVideo.preferredTransform = try await videoTrack.load(.preferredTransform)

        if let audioTrack,
           let compositionAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let audioDuration = try await audioAsset.load(.duration)
            let duration = CMTimeMinimum(videoDuration, audioDuration)
            try compositionAudio.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: audioTrack, at: .zero)
        }

        try? FileManager.default.removeItem(at: outputURL)
        do {
            guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
                throw MergeError.cannotExport
            }
            try await session.export(to: outputURL, as: .mp4)
        } catch {
            // The export session may not take every codec it can't play back, such as AV1 on
            // some systems: copy the samples into the file directly instead.
            try? FileManager.default.removeItem(at: outputURL)
            var streams = [Stream(asset: videoAsset, track: videoTrack)]
            if let audioTrack {
                streams.append(Stream(asset: audioAsset, track: audioTrack))
            }
            do {
                try await remux(streams, duration: videoDuration, to: outputURL)
            } catch let remuxError {
                try? FileManager.default.removeItem(at: outputURL)
                throw remuxError
            }
        }
    }

    private struct Stream {
        let asset: AVAsset
        let track: AVAssetTrack
    }

    /// Copies the samples of each stream, as they are, into an MP4 with AVAssetReader and
    /// AVAssetWriter, up to `duration`.
    private static func remux(_ streams: [Stream], duration: CMTime, to outputURL: URL) async throws {
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        var copies: [SampleCopy] = []
        for stream in streams {
            let reader = try AVAssetReader(asset: stream.asset)
            reader.timeRange = CMTimeRange(start: .zero, duration: duration)
            let output = AVAssetReaderTrackOutput(track: stream.track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw MergeError.cannotExport }
            reader.add(output)

            let formatHint = try await stream.track.load(.formatDescriptions).first
            let input = AVAssetWriterInput(mediaType: stream.track.mediaType, outputSettings: nil, sourceFormatHint: formatHint)
            input.expectsMediaDataInRealTime = false
            if stream.track.mediaType == .video {
                input.transform = try await stream.track.load(.preferredTransform)
            }
            guard writer.canAdd(input) else { throw MergeError.cannotExport }
            writer.add(input)
            copies.append(SampleCopy(reader: reader, output: output, input: input))
        }

        guard writer.startWriting() else { throw writer.error ?? MergeError.cannotExport }
        writer.startSession(atSourceTime: .zero)
        for copy in copies where !copy.reader.startReading() {
            writer.cancelWriting()
            throw copy.reader.error ?? MergeError.cannotExport
        }
        // The writer interleaves the streams, so they're fed at the same time, each on its queue.
        await withTaskGroup(of: Void.self) { group in
            for copy in copies {
                group.addTask { await copy.run() }
            }
        }
        if let failed = copies.first(where: { $0.reader.status == .failed }) {
            writer.cancelWriting()
            throw failed.reader.error ?? MergeError.cannotExport
        }
        await writer.finishWriting()
        if writer.status != .completed {
            throw writer.error ?? MergeError.cannotExport
        }
    }

    /// Moves the samples of one stream from a reader to the writer's input.
    private final class SampleCopy: @unchecked Sendable {
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
        let input: AVAssetWriterInput
        private let queue = DispatchQueue(label: "MediaMerger.SampleCopy")
        /// Only used on `queue`.
        private var finished = false

        init(reader: AVAssetReader, output: AVAssetReaderTrackOutput, input: AVAssetWriterInput) {
            self.reader = reader
            self.output = output
            self.input = input
        }

        func run() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                input.requestMediaDataWhenReady(on: queue) { [self] in
                    guard !finished else { return }
                    while input.isReadyForMoreMediaData {
                        guard let sample = output.copyNextSampleBuffer(), input.append(sample) else {
                            finished = true
                            input.markAsFinished()
                            continuation.resume()
                            return
                        }
                    }
                }
            }
        }
    }
}
