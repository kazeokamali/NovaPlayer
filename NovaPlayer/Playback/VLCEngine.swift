import MobileVLCKit
import UIKit

@MainActor
final class VLCEngine: PlaybackEngine {
    let surface: UIView = NovaVideoSurface(frame: .zero)
    private var player: VLCMediaPlayer?
    private var decoderMode = DecoderOptions.Mode.auto
    private var monitor = NovaDecoderMonitor()
    func configureDecoder(_ mode: DecoderOptions.Mode) { decoderMode = mode }
    private var openedAt = Date()
    private var suspendedVideoID: Int32?
    private var started = false
    private var chapters: [Chapter] = []
    private var chapterChecks = 0
    private var nextCheck = Date.distantPast

    func open(_ url: URL, margin: Int) {
        close()
        // A private library keeps preview decoders and other sessions out of this monitor.
        let next = VLCMediaPlayer(options: ["--sub-margin=\(margin)"] + decoderMode.options)
        monitor = NovaDecoderMonitor()
        monitor.observePlayer(next)
        next.drawable = surface
        let media = VLCMedia(url: url)
        // Let the app match only authorized siblings and restore explicit choices once.
        media.addOption("no-sub-autodetect-file")
        if !url.isFileURL { media.addOption("network-caching=1500") }
        next.media = media
        player = next
        started = false
        chapters = []
        chapterChecks = 0
        nextCheck = .distantPast
        openedAt = Date()
        next.play()
    }

    func close() {
        suspendedVideoID = nil
        player?.stop()
        player?.drawable = nil
        player = nil
    }

    func mediaProbe() -> MediaProbe {
        guard let player else { return MediaProbe() }
        var result = MediaProbe.read(from: player)
        result.videoDecoder = monitor.video
        result.audioDecoder = monitor.audio
        return result
    }

    func snapshot() -> PlaybackState {
        guard let p = player else { return PlaybackState() }
        var state = PlaybackState()
        state.elapsed = max(0, Double(p.time.intValue) / 1000)
        state.duration = max(0, Double(p.media?.length.intValue ?? 0) / 1000)
        state.canSeek = p.isSeekable && state.duration > 0
        if p.hasVideoOut { state.videoSize = p.videoSize }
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
        // Chapter metadata can appear shortly after the first decoded frame.
        if started && chapters.isEmpty && chapterChecks < 5 && Date() >= nextCheck {
            chapters = Chapter.list(NovaChapters(p))
            chapterChecks += 1
            nextCheck = Date().addingTimeInterval(1)
        }
        state.chapters = chapters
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

    func stepForward() { player?.gotoNextFrame() }

    func suspendVideo(_ suspended: Bool) -> Bool {
        guard let player else { return false }
        if suspended {
            guard player.currentAudioTrackIndex >= 0 else { return false }
            if suspendedVideoID != nil { return true }
            let id = player.currentVideoTrackIndex
            guard id >= 0 else { return false }
            suspendedVideoID = id
            player.currentVideoTrackIndex = -1
        } else if let id = suspendedVideoID {
            // MobileVLCKit 3.7 can report "playing" but never recreate the video
            // output after reselecting a disabled video track. Rebuild seekable
            // inputs at their saved clock. Live inputs must stay connected.
            if player.isSeekable && (player.media?.length.intValue ?? 0) > 0 { return false }
            player.currentVideoTrackIndex = id
            suspendedVideoID = nil
        }
        return true
    }

    func attachAudio(_ url: URL) -> Bool {
        player?.addPlaybackSlave(url, type: .audio, enforce: true) == 0
    }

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

    func setEqualizer(_ settings: EqualizerSettings) {
        guard let player else { return }
        guard settings.enabled else { player.equalizer = nil; return }
        let eq = player.equalizer ?? VLCAudioEqualizer()
        if eq.preAmplification != settings.preamp { eq.preAmplification = settings.preamp }
        for (band, gain) in zip(eq.bands, settings.gains) where band.amplification != gain {
            band.amplification = gain
        }
        if player.equalizer == nil { player.equalizer = eq }
    }

    func setFraming(_ framing: Framing) {
        guard let player else { return }
        // Both setters copy their input synchronously in libVLC.
        let aspect = framing.aspect == .original ? nil : strdup(framing.aspect.rawValue)
        let crop = framing.crop == .original ? nil : strdup(framing.crop.rawValue)
        defer { free(aspect); free(crop) }
        player.videoAspectRatio = aspect
        player.videoCropGeometry = crop
    }

    func setTextStyle(_ style: TextStyle) -> Bool {
        guard let player else { return false }
        return NovaSetTextStyle(player, style.family, style.divisor, style.ink.rgb, style.bold)
    }

    func capture(to url: URL, at seconds: Double) async -> Bool {
        guard let player, player.hasVideoOut, let source = player.media?.url else { return false }
        let size = player.videoSize
        guard size.width > 0, size.height > 0 else { return false }
        return await Task.detached(priority: .userInitiated) {
            NovaDecodeFrame(source, seconds, Int(size.width), Int(size.height), url)
        }.value
    }
}
