import Foundation

/// How durations, sizes and speeds read in the app.
enum Formatting {
    /// "4:05", "1:02:03"
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let whole = Int(seconds.rounded())
        let pattern: Duration.TimeFormatStyle.Pattern = whole >= 3600 ? .hourMinuteSecond : .minuteSecond
        return Duration.seconds(whole).formatted(.time(pattern: pattern))
    }

    /// "245 MB"
    static func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }

    /// "3.1 MB/s"
    static func speed(_ bytesPerSecond: Double) -> String {
        "\(size(Int64(bytesPerSecond)))/s"
    }

    /// "2 min left"
    static func timeRemaining(_ seconds: Double) -> String {
        let duration = Duration.seconds(max(Int(seconds.rounded()), 1))
        let text = duration.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 1))
        return "\(text) left"
    }

    /// "42%"
    static func percent(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    /// "1080p", "4K"
    static func resolution(height: Int) -> String {
        switch height {
        case 4320...: "8K"
        case 2160...: "4K"
        default: "\(height)p"
        }
    }
}

extension Download {
    /// What's known about a finished download: "MKBHD · 1080p · 245 MB".
    var details: String {
        var parts: [String] = []
        if let source = uploader ?? site {
            parts.append(source)
        }
        if kind == .audio {
            parts.append(String(localized: "Audio"))
        } else if let height {
            parts.append(Formatting.resolution(height: height))
        }
        if let totalBytes {
            parts.append(Formatting.size(totalBytes))
        }
        return parts.joined(separator: " · ")
    }

    /// How a running download is going: "42% · 3.1 MB/s · 2 min left", or what yt-dlp is doing
    /// before the download itself starts.
    var progressDescription: String {
        if isCancelling {
            return "Cancelling…"
        }
        guard let progress else {
            if status.isEmpty { return "Starting…" }
            return status.hasSuffix("…") ? status : "\(status)…"
        }
        var parts = [Formatting.percent(progress)]
        if let speed, speed > 0 {
            parts.append(Formatting.speed(speed))
        }
        if let timeRemaining, timeRemaining.isFinite, timeRemaining > 0 {
            parts.append(Formatting.timeRemaining(timeRemaining))
        }
        return parts.joined(separator: " · ")
    }
}
