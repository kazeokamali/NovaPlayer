import Foundation

struct LocalMediaDetails: Sendable {
    let byteCount: Int64?
    let video: VideoMetadata?

    static func read(_ url: URL) async -> LocalMediaDetails? {
        guard url.isFileURL, !Task.isCancelled else { return nil }
        let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let video = await VideoMetadata.read(url)
        return LocalMediaDetails(byteCount: size.map { Int64($0) }, video: video)
    }

    func averageBitrate(duration: Double) -> Double? {
        guard let byteCount, byteCount > 0, duration.isFinite, duration > 0 else { return nil }
        return Double(byteCount) * 8 / duration
    }
}

struct MediaReport {
    var probe = MediaProbe()
    var device: DeviceMetrics?
    var displayedFPS: String?

    var video: MediaProbe.Track? {
        let candidates = probe.tracks.filter { $0.kind == .video }
        return candidates.first(where: \.selected) ?? (candidates.count == 1 ? candidates.first : nil)
    }

    func track(_ kind: MediaProbe.Kind, id: Int32) -> MediaProbe.Track? {
        guard id >= 0 else { return nil }
        return probe.tracks.first { $0.kind == kind && $0.id == id }
    }

    static func bitrate(_ value: Double?) -> String? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        if value >= 1_000_000 { return String(format: "%.2f Mb/s", value / 1_000_000) }
        if value >= 1_000 { return String(format: "%.1f kb/s", value / 1_000) }
        return String(format: "%.0f b/s", value)
    }

    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func progress(position: Double, duration: Double) -> String {
        let elapsed = PlaybackState.clock(position)
        guard duration.isFinite, duration > 0 else { return elapsed }
        let percent = String(format: "%.1f%%", min(1, max(0, position / duration)) * 100)
        return "\(elapsed) / \(PlaybackState.clock(duration))  ·  \(percent)"
    }

    // Presentation time multiplied by nominal FPS is only an estimate, particularly for VFR.
    static func estimatedFrames(position: Double, duration: Double, fps: Double?) -> String? {
        guard let fps, fps.isFinite, fps > 0, duration > 0, duration.isFinite, position.isFinite,
              duration * fps >= 1, duration * fps < 1e12 else { return nil }
        let elapsed = min(duration, max(0, position)) * fps
        return String(format: "≈ %.0f / %.0f", elapsed, duration * fps)
    }

    static func audioFormat(rate: Int?, channels: Int?) -> String? {
        join([rate.map { "\($0) Hz" }, channels.map { "\($0) 声道" }])
    }

    static func join(_ parts: [String?]) -> String? {
        let text = parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return text.isEmpty ? nil : text
    }
}

extension MediaProbe.Track {
    var kindLabel: String {
        switch kind {
        case .video: "视频"
        case .audio: "音频"
        case .subtitle: "字幕"
        case .unknown: "其他"
        }
    }

    var codecLabel: String? {
        guard let codec else { return fourCC }
        guard let fourCC, !codec.localizedCaseInsensitiveContains(fourCC) else { return codec }
        return "\(codec) (\(fourCC))"
    }

    var dimensions: String? {
        guard let width, let height else { return nil }
        return "\(width) × \(height)"
    }

    var pixelAspect: String? {
        guard let sarNumerator, let sarDenominator else { return nil }
        return "\(sarNumerator):\(sarDenominator)"
    }

    var displayAspect: String? {
        // VLC track dimensions and SAR fields are unsigned 32-bit values.
        guard let width, let height, width > 0, height > 0,
              let sarNumerator, let sarDenominator, sarNumerator > 0, sarDenominator > 0 else { return nil }
        let w = UInt64(width) * UInt64(sarNumerator)
        let h = UInt64(height) * UInt64(sarDenominator)
        var a = w, b = h
        while b > 0 { (a, b) = (b, a % b) }
        if w / a <= 999 && h / a <= 999 { return "\(w / a):\(h / a)" }
        return String(format: "%.3f:1", Double(w) / Double(h))
    }

    var frameRate: String? { fps.map { String(format: "%.6g fps", $0) } }
    var audioFormat: String? { MediaReport.audioFormat(rate: sampleRate, channels: channels) }
    var rateLabel: String? { MediaReport.bitrate(bitrate.map { Double($0) }) }
    var shortCodec: String? {
        switch fourCC?.lowercased() {
        case "h264", "avc1": return "H.264"
        case "hevc", "hvc1", "hev1": return "HEVC"
        case "av01": return "AV1"
        case "mp4a" where codec?.localizedCaseInsensitiveContains("AAC") == true: return "AAC"
        default: return fourCC?.uppercased() ?? codec
        }
    }
}
