import Foundation
import MobileVLCKit

/// Snapshot of the active VLC input. No source URL, title or arbitrary metadata is retained.
struct MediaProbe: Equatable {
    enum Kind: Hashable { case video, audio, subtitle, unknown }

    struct Track: Equatable {
        var kind: Kind
        var id: Int32
        var selected: Bool
        var codec: String?
        var fourCC: String?
        var language: String?
        var profile: Int?
        var level: Int?
        var bitrate: Int? // bits/s
        var width: Int?
        var height: Int?
        var sarNumerator: Int?
        var sarDenominator: Int?
        var fps: Double?
        var channels: Int?
        var sampleRate: Int?
        var encoding: String?
    }

    struct Stats: Equatable {
        var readBytes: Int64?
        var demuxReadBytes: Int64?
        var inputBitrate: Double? // bits/s
        var demuxBitrate: Double? // bits/s
        var decodedVideo: Int
        var decodedAudio: Int
        var displayedPictures: Int
        var lostPictures: Int
        var playedAudioBuffers: Int
        var lostAudioBuffers: Int
        var demuxCorrupted: Int
        var demuxDiscontinuity: Int
    }

    var tracks: [Track] = []
    var stats: Stats?
    var videoDecoder: String?
    var audioDecoder: String?

    @MainActor
    static func read(from player: VLCMediaPlayer) -> MediaProbe {
        guard let media = player.media else { return MediaProbe() }
        let videoID = player.currentVideoTrackIndex
        let audioID = player.currentAudioTrackIndex
        let subtitleID = player.currentVideoSubTitleIndex
        let tracks = media.tracksInformation.compactMap { raw -> Track? in
            guard let values = raw as? [String: Any] else { return nil }
            return track(from: values, videoID: videoID, audioID: audioID, subtitleID: subtitleID)
        }
        // VLCKit 3.7.5 doesn't expose libvlc_media_get_stats's success flag.
        // Wait for an active input before asking it for the counters.
        let active = player.isPlaying || player.state == .paused
        return MediaProbe(tracks: tracks, stats: active ? statistics(for: media) : nil)
    }

    static func track(from values: [String: Any], videoID: Int32, audioID: Int32, subtitleID: Int32) -> Track? {
        func integer(_ key: String, minimum: Int = 1) -> Int? {
            guard let value = values[key] as? NSNumber, let n = Int(exactly: value),
                  n >= minimum, n <= UInt32.max else { return nil }
            return n
        }
        func label(_ key: String) -> String? {
            guard let text = (values[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty, text.count <= 64, !text.contains("://"), !text.contains("@"),
                  text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return text
        }
        guard let type = values[VLCMediaTracksInformationType] as? String,
              let value = integer(VLCMediaTracksInformationId, minimum: 0),
              let id = Int32(exactly: value) else { return nil }
        var result = Track(kind: .unknown, id: id, selected: false)
        switch type {
        case VLCMediaTracksInformationTypeVideo:
            result.kind = .video
            result.selected = id == videoID
            result.width = integer(VLCMediaTracksInformationVideoWidth)
            result.height = integer(VLCMediaTracksInformationVideoHeight)
            if let num = integer(VLCMediaTracksInformationSourceAspectRatio),
               let den = integer(VLCMediaTracksInformationSourceAspectRatioDenominator) {
                result.sarNumerator = num
                result.sarDenominator = den
            }
            if let num = integer(VLCMediaTracksInformationFrameRate),
               let den = integer(VLCMediaTracksInformationFrameRateDenominator) {
                result.fps = Double(num) / Double(den)
            }
        case VLCMediaTracksInformationTypeAudio:
            result.kind = .audio
            result.selected = id == audioID
            result.channels = integer(VLCMediaTracksInformationAudioChannelsNumber)
            result.sampleRate = integer(VLCMediaTracksInformationAudioRate)
        case VLCMediaTracksInformationTypeText:
            result.kind = .subtitle
            result.selected = id == subtitleID
            result.encoding = label(VLCMediaTracksInformationTextEncoding)
        default:
            break
        }
        if let value = integer(VLCMediaTracksInformationCodec) {
            let code = UInt32(value)
            result.fourCC = fourCC(code)
            let name = NovaCodecName(code, type).trimmingCharacters(in: .whitespacesAndNewlines)
            result.codec = name.isEmpty ? nil : name
        }
        result.language = label(VLCMediaTracksInformationLanguage)
        result.profile = integer(VLCMediaTracksInformationCodecProfile, minimum: 0)
        result.level = integer(VLCMediaTracksInformationCodecLevel, minimum: 0)
        result.bitrate = integer(VLCMediaTracksInformationBitrate)
        return result
    }

    static func fourCC(_ code: UInt32) -> String? {
        // VLC stores the first character in the low byte on iOS.
        let bytes = (0..<4).map { UInt8(truncatingIfNeeded: code >> ($0 * 8)) }
        guard bytes.allSatisfy({ (32...126).contains($0) }) else { return nil }
        let tag = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return tag.isEmpty ? nil : tag
    }

    static func bitsPerSecond(_ rate: Float) -> Double? {
        // VLC 3.x measures bytes per microsecond. A full buffer can yield a real zero.
        guard rate.isFinite, rate >= 0 else { return nil }
        return Double(rate) * 8_000_000
    }

    private static func statistics(for media: VLCMedia) -> Stats? {
        let s = media.statistics
        let counters = [s.decodedVideo, s.decodedAudio, s.displayedPictures, s.lostPictures,
                        s.playedAudioBuffers, s.lostAudioBuffers, s.demuxCorrupted, s.demuxDiscontinuity]
        guard counters.allSatisfy({ $0 >= 0 }),
              s.readBytes > 0 || s.demuxReadBytes > 0 || counters.contains(where: { $0 > 0 }) else { return nil }
        // VLC 3.x exposes signed 32-bit byte counts. Don't present a negative overflow as a total.
        return Stats(readBytes: s.readBytes >= 0 ? Int64(s.readBytes) : nil,
                     demuxReadBytes: s.demuxReadBytes >= 0 ? Int64(s.demuxReadBytes) : nil,
                     inputBitrate: bitsPerSecond(s.inputBitrate),
                     demuxBitrate: bitsPerSecond(s.demuxBitrate),
                     decodedVideo: Int(s.decodedVideo), decodedAudio: Int(s.decodedAudio),
                     displayedPictures: Int(s.displayedPictures), lostPictures: Int(s.lostPictures),
                     playedAudioBuffers: Int(s.playedAudioBuffers), lostAudioBuffers: Int(s.lostAudioBuffers),
                     demuxCorrupted: Int(s.demuxCorrupted), demuxDiscontinuity: Int(s.demuxDiscontinuity))
    }
}
