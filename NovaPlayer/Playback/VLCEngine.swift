import MobileVLCKit
import UIKit

@MainActor
final class VLCEngine: PlaybackEngine {
    let surface = UIView()
    private var player: VLCMediaPlayer?
    private var openedAt = Date()
    private var started = false

    func open(_ url: URL) {
        close()
        let next = VLCMediaPlayer()
        next.drawable = surface
        next.media = VLCMedia(url: url)
        player = next
        started = false
        openedAt = Date()
        next.play()
    }

    func close() {
        player?.stop()
        player?.drawable = nil
        player = nil
    }

    func snapshot() -> PlaybackState {
        guard let p = player else { return PlaybackState() }
        var state = PlaybackState()
        state.elapsed = max(0, Double(p.time.intValue) / 1000)
        state.duration = max(0, Double(p.media?.length.intValue ?? 0) / 1000)
        state.canSeek = p.isSeekable && state.duration > 0
        // VLCKit also reports temporary buffering / ES-added states while playing.
        if p.isPlaying || state.elapsed > 0 { started = true }
        switch p.state {
        case .error: state.phase = .failed
        case .ended: state.phase = .ended
        case .paused: state.phase = .paused
        case .stopped where started: state.phase = .ended
        default:
            if p.isPlaying { state.phase = .playing }
            else if !started && Date().timeIntervalSince(openedAt) > 30 { state.phase = .failed }
            else { state.phase = started ? .paused : .loading }
        }
        state.audio = Track.list(ids: p.audioTrackIndexes, names: p.audioTrackNames)
        state.subtitles = Track.list(ids: p.videoSubTitlesIndexes, names: p.videoSubTitlesNames)
        state.audioID = p.currentAudioTrackIndex
        state.subtitleID = p.currentVideoSubTitleIndex
        state.delayMS = p.currentVideoSubTitleDelay / 1000
        state.audioDelayMS = p.currentAudioPlaybackDelay / 1000
        return state
    }

    func play() { player?.play() }
    func pause() { player?.pause() }

    func seek(seconds: Double) {
        guard let p = player, p.isSeekable, let length = p.media?.length.intValue, length > 0 else { return }
        p.position = Float(min(1, max(0, seconds * 1000 / Double(length))))
    }

    func selectAudio(_ id: Int32) { player?.currentAudioTrackIndex = id }
    func selectSubtitle(_ id: Int32) { player?.currentVideoSubTitleIndex = id }

    func attachSubtitle(_ url: URL) -> Bool {
        player?.addPlaybackSlave(url, type: .subtitle, enforce: true) == 0
    }

    func setDelay(milliseconds: Int) {
        player?.currentVideoSubTitleDelay = PlaybackState.delayUS(milliseconds)
    }

    func setAudioDelay(milliseconds: Int) {
        player?.currentAudioPlaybackDelay = PlaybackState.delayUS(milliseconds)
    }

    func setRate(_ rate: Float) { player?.rate = rate }

    func setPicture(_ picture: Picture) {
        guard let filter = player?.adjustFilter else { return }
        filter.brightness.value = NSNumber(value: picture.brightness)
        filter.contrast.value = NSNumber(value: picture.contrast)
        filter.saturation.value = NSNumber(value: picture.saturation)
        filter.isEnabled = picture != Picture()
    }
}
