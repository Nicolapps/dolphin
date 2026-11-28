import CoreMedia
import VideoToolbox

/// Which video codecs this device plays, beyond the H.264 that every Apple device does.
nonisolated enum VideoDecoding {
    /// Whether the device decodes AV1 in hardware: Macs with an M3 or later, and iPhones and iPads
    /// with an A17 Pro, M4 or later. YouTube serves 1440p and 4K only in VP9 and AV1, so the app
    /// downloads AV1 above 1080p on these (see `_video_format` in `python/dolphin_bridge.py`).
    /// There's no software AV1 decoder on Apple platforms, so elsewhere AV1 files don't play.
    static let supportsAV1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
}
