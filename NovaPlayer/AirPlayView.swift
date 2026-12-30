import SwiftUI
import AVKit

@MainActor
final class AirPlaySession: ObservableObject, Identifiable {
    let id = UUID()
    let player = AVPlayer()
    let file: OpenFile
    let origin: Double
    let wasPlaying: Bool
    @Published private(set) var ready = false
    @Published private(set) var external = false
    @Published private(set) var failure: String?
    private var stopped = false

    init(file: OpenFile, position: Double, playing: Bool) {
        self.file = file
        origin = position
        wasPlaying = playing
        player.allowsExternalPlayback = true
        player.usesExternalPlaybackWhileExternalScreenIsActive = true
    }

    func prepare() async {
        guard !stopped, player.currentItem == nil else { return }
        let item = AVPlayerItem(url: file.url)
        player.replaceCurrentItem(with: item)
        do {
            for _ in 0..<150 {
                try Task.checkCancellation()
                guard !stopped else { return }
                if item.status == .failed { break }
                if item.status == .readyToPlay {
                    if origin > 0, item.duration.seconds.isFinite, item.duration.seconds > origin {
                        let target = CMTime(seconds: origin, preferredTimescale: 600)
                        _ = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                    guard !Task.isCancelled, !stopped else { return }
                    ready = true
                    if wasPlaying { player.play() }
                    return
                }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch { return }
        failure = "系统无法播放这个片源。可返回 NovaPlayer 继续观看，或使用屏幕镜像。"
    }

    func monitor() async {
        await prepare()
        while ready && !stopped && !Task.isCancelled {
            if player.currentItem?.status == .failed {
                failure = "系统播放中断，请返回播放器或检查接收设备。"
                break
            }
            if external != player.isExternalPlaybackActive { external = player.isExternalPlaybackActive }
            try? await Task.sleep(for: .milliseconds(400))
        }
    }

    var elapsed: Double? {
        let seconds = player.currentTime().seconds
        return ready && seconds.isFinite && seconds >= 0 ? seconds : nil
    }

    func stop() {
        stopped = true
        player.pause()
        player.allowsExternalPlayback = false
        player.replaceCurrentItem(with: nil)
    }
}

private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.tintColor = .white
        picker.activeTintColor = .systemMint
        return picker
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

struct AirPlayView: View {
    @ObservedObject var session: AirPlaySession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Label("AirPlay", systemImage: "airplayvideo").font(.headline)
                Spacer()
                Button("返回播放器") { dismiss() }.frame(minHeight: 44)
            }
            if let failure = session.failure {
                ContentUnavailableView("无法投送", systemImage: "airplayvideo", description: Text(failure))
            } else if session.ready {
                VideoPlayer(player: session.player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black)
                    .clipShape(.rect(cornerRadius: 14))
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(session.external ? "正在外部设备播放" : "选择 AirPlay 设备").font(.headline)
                        Text("点右侧图标，选择同一网络中的电视或 Apple TV。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    RoutePicker().frame(width: 54, height: 48)
                        .background(.mint.opacity(0.15), in: .rect(cornerRadius: 12))
                }
            } else {
                Spacer()
                ProgressView("正在准备系统播放…")
                Spacer()
            }
        }
        .padding()
        .task { await session.monitor() }
    }
}
