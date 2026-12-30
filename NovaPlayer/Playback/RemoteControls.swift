import AVFAudio
import MediaPlayer
import SwiftUI

enum RemoteAction {
    case play, pause, toggle, position(Double)
}

@MainActor
final class RemoteControls {
    private let center = MPRemoteCommandCenter.shared()
    private var handlers: [(MPRemoteCommand, Any)] = []
    private var lastUpdate = Date.distantPast
    private var previousRate: Float?
    private var previousKey: String?

    private func listen(_ command: MPRemoteCommand, model: PlayerModel, action: RemoteAction) {
        let token = command.addTarget { [weak model] event in
            let requested: RemoteAction
            if let change = event as? MPChangePlaybackPositionCommandEvent {
                requested = .position(change.positionTime)
            } else { requested = action }
            Task { @MainActor in model?.remote(requested) }
            return .success
        }
        handlers.append((command, token))
    }

    func update(_ model: PlayerModel) {
        guard model.supportsRemoteControls else { stop(); return }
        if handlers.isEmpty {
            listen(center.playCommand, model: model, action: .play)
            listen(center.pauseCommand, model: model, action: .pause)
            listen(center.togglePlayPauseCommand, model: model, action: .toggle)
            listen(center.changePlaybackPositionCommand, model: model, action: .position(0))
        }
        let rate = model.state.phase == .playing ? model.rate : 0
        guard previousRate != rate || previousKey != model.currentKey || -lastUpdate.timeIntervalSinceNow >= 1 else { return }
        lastUpdate = Date()
        previousRate = rate
        previousKey = model.currentKey
        center.changePlaybackPositionCommand.isEnabled = model.canScrub
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: model.isNetwork ? "网络视频" : model.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: model.timelinePosition,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: model.rate
        ]
        if model.timelineDuration > 0 { info[MPMediaItemPropertyPlaybackDuration] = model.timelineDuration }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func stop() {
        guard !handlers.isEmpty else { return }
        for (command, token) in handlers { command.removeTarget(token) }
        handlers.removeAll()
        previousRate = nil
        previousKey = nil
        center.changePlaybackPositionCommand.isEnabled = true
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}

struct AudioLifecycle: ViewModifier {
    @ObservedObject var model: PlayerModel
    @State private var remote = RemoteControls()

    func body(content: Content) -> some View {
        content
            .task(id: model.supportsRemoteControls) {
                guard model.supportsRemoteControls else { remote.stop(); return }
                while !Task.isCancelled {
                    remote.update(model)
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                }
            }
            .onDisappear { remote.stop() }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
                .receive(on: RunLoop.main)) { event in
                let type = (event.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
                if type == AVAudioSession.InterruptionType.began.rawValue { model.audioInterrupted() }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
                .receive(on: RunLoop.main)) { event in
                let reason = (event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
                if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { model.audioInterrupted() }
            }
    }
}
