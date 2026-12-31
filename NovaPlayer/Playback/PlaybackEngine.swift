import Foundation
import UIKit

struct Picture: Equatable, Codable {
    var brightness: Float = 1
    var contrast: Float = 1
    var saturation: Float = 1
}

struct Track: Identifiable, Equatable {
    let id: Int32
    let name: String

    static func list(ids: [Any], names: [Any]) -> [Track] {
        // VLC includes a "disabled" entry. IDs are not positions in the array.
        var seen = Set<Int32>()
        return ids.enumerated().compactMap { offset, value in
            guard let id = (value as? NSNumber)?.int32Value,
                  id >= 0, seen.insert(id).inserted else { return nil }
            let name = names.indices.contains(offset) ? names[offset] as? String : nil
            let label = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Track(id: id, name: label.isEmpty ? "轨道 \(id)" : label)
        }
    }
}

struct PlaybackState: Equatable {
    enum Phase { case idle, loading, playing, paused, ended, failed }
    var phase: Phase = .idle
    var elapsed = 0.0
    var duration = 0.0
    var canSeek = false
    var videoSize: CGSize = .zero
    var chapters: [Chapter] = []
    var audio: [Track] = []
    var subtitles: [Track] = []
    var audioID: Int32 = -1
    var subtitleID: Int32 = -1
    var delayMS = 0
    var audioDelayMS = 0

    static func clock(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    static func delayUS(_ milliseconds: Int) -> Int {
        min(60_000, max(-60_000, milliseconds)) * 1000
    }
}

@MainActor
protocol PlaybackEngine: AnyObject {
    var surface: UIView { get }
    func configureDecoder(_ mode: DecoderOptions.Mode)
    func open(_ url: URL, margin: Int)
    func close()
    func snapshot() -> PlaybackState
    func mediaProbe() -> MediaProbe
    func play()
    func pause()
    func seek(seconds: Double)
    func selectAudio(_ id: Int32)
    func selectSubtitle(_ id: Int32)
    func attachAudio(_ url: URL) -> Bool
    func stepForward()
    // False on resume requests a fresh decoder at the current playback position.
    func suspendVideo(_ suspended: Bool) -> Bool
    func attachSubtitle(_ url: URL) -> Bool
    func setDelay(milliseconds: Int)
    func setAudioDelay(milliseconds: Int)
    func setRate(_ rate: Float)
    func setPicture(_ picture: Picture)
    func setEqualizer(_ settings: EqualizerSettings)
    func setFraming(_ framing: Framing)
    func setTextStyle(_ style: TextStyle) -> Bool
    func capture(to url: URL, at seconds: Double) async -> Bool
}

extension PlaybackEngine {
    func configureDecoder(_ mode: DecoderOptions.Mode) {}
    func mediaProbe() -> MediaProbe { MediaProbe() }
    func open(_ url: URL) { open(url, margin: 0) }
}
