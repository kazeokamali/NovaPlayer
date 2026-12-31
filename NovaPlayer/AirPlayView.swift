import SwiftUI
import AVKit

enum SystemPlaybackMode {
    case airPlay, multitasking, native
}

@MainActor
final class SystemPlaybackSession: NSObject, ObservableObject, Identifiable, AVPlayerViewControllerDelegate {
    let id = UUID()
    let player = AVPlayer()
    let file: OpenFile
    let origin: Double
    let mode: SystemPlaybackMode
    let processing: PictureProcessing
    private(set) var playWhenReady: Bool
    @Published private(set) var ready = false
    @Published private(set) var external = false
    @Published private(set) var failure: String?
    @Published private(set) var floating = false
    @Published private(set) var pipIssue: String?
    @Published var backgroundAudio: Bool {
        didSet { applyBackgroundPolicy() }
    }
    private var stopped = false
    private var endObserver: NSObjectProtocol?
    private var reachedEnd = false

    init(file: OpenFile, position: Double, playing: Bool, mode: SystemPlaybackMode, rate: Float,
         processing: PictureProcessing = PictureProcessing()) {
        self.processing = processing
        self.file = file
        origin = position
        playWhenReady = playing
        self.mode = mode
        backgroundAudio = mode == .multitasking
        super.init()
        player.allowsExternalPlayback = mode == .airPlay
        player.usesExternalPlaybackWhileExternalScreenIsActive = mode == .airPlay
        player.defaultRate = rate
        applyBackgroundPolicy()
    }

    private func applyBackgroundPolicy() {
        player.audiovisualBackgroundPlaybackPolicy = backgroundAudio ? .continuesIfPossible : .automatic
    }

    func enterBackground() {
        if !backgroundAudio && !floating { pause() }
    }

    func pause() {
        playWhenReady = false
        player.pause()
    }

    func prepare() async {
        guard !stopped, player.currentItem == nil else { return }
        let item = AVPlayerItem(url: file.url)
        if mode == .native && processing.enabled && file.url.isFileURL {
            do { item.videoComposition = try await processing.composition(asset: item.asset) }
            catch { failure = "无法应用画质处理，请尝试原画。"; return }
            guard !stopped, !Task.isCancelled else { return }
        }
        player.replaceCurrentItem(with: item)
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reachedEnd = true }
        }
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
                    if playWhenReady { player.play() }
                    return
                }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch { return }
        failure = "系统无法播放这个片源。请返回 NovaPlayer 继续观看。"
    }

    func monitor() async {
        await prepare()
        while ready && !stopped && !Task.isCancelled {
            if player.currentItem?.status == .failed {
                failure = "系统播放中断，请返回播放器或检查网络。"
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

    var ended: Bool {
        guard reachedEnd else { return false }
        if player.rate != 0 || (elapsed ?? 0) + 0.2 < (player.currentItem?.duration.seconds ?? 0) {
            reachedEnd = false
        }
        return reachedEnd
    }

    func stop() {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        stopped = true
        pause()
        player.allowsExternalPlayback = false
        player.replaceCurrentItem(with: nil)
    }

    nonisolated func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        DispatchQueue.main.async { [weak self] in
            self?.floating = true
            self?.pipIssue = nil
        }
    }

    nonisolated func playerViewControllerShouldAutomaticallyDismissAtPictureInPictureStart(
        _ playerViewController: AVPlayerViewController
    ) -> Bool { false }

    nonisolated func playerViewController(_ playerViewController: AVPlayerViewController,
                              failedToStartPictureInPictureWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.floating = false
            self?.pipIssue = "无法启动画中画，请检查设备支持和当前片源。仍可使用后台音频。"
        }
    }

    nonisolated func playerViewController(_ playerViewController: AVPlayerViewController,
                              restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
        // The inline player remains mounted in its sheet throughout PiP.
        DispatchQueue.main.async { [weak self] in
            guard let self else { completion(false); return }
            completion(!self.stopped && playerViewController.player === self.player)
        }
    }

    nonisolated func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        DispatchQueue.main.async { [weak self] in self?.floating = false }
    }
}

private struct NativePlayer: UIViewControllerRepresentable {
    let session: SystemPlaybackSession

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.delegate = session
        controller.player = session.player
        controller.allowsPictureInPicturePlayback = session.mode == .multitasking
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        controller.updatesNowPlayingInfoCenter = true
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.delegate = nil
        controller.player = nil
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

struct SystemPlaybackView: View {
    @ObservedObject var session: SystemPlaybackSession
    @ObservedObject var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var multitasking: Bool { session.mode == .multitasking }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Label(session.mode == .native ? "Apple 原生播放" : (multitasking ? "画中画与后台" : "AirPlay"),
                      systemImage: session.mode == .native ? "play.rectangle" : (multitasking ? "pip" : "airplayvideo"))
                    .font(.headline)
                Spacer()
                Button("返回播放器") { dismiss() }.frame(minHeight: 44).disabled(session.floating)
            }
            if let failure = session.failure {
                ContentUnavailableView("无法使用系统播放", systemImage: "play.slash", description: Text(failure))
            } else if session.ready {
                NativePlayer(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black)
                    .clipShape(.rect(cornerRadius: 14))
                if session.mode == .native {
                    HStack {
                        Text(MediaReport.join([model.sourceMetadata?.dynamicRange,
                            session.processing.sdr ? "映射至 SDR" : nil,
                            session.processing.sharpen ? "锐化" : nil,
                            session.processing.denoise ? "降噪" : nil,
                            session.processing.upscale ? "智能缩放" : nil,
                            "AVPlayer"]) ?? "AVPlayer").font(.caption)
                        Spacer()
                        SleepMenu(model: model, compact: true)
                    }
                } else if multitasking {
                    HStack(spacing: 14) {
                        Toggle("后台音频", isOn: $session.backgroundAudio).fixedSize()
                        Spacer(minLength: 0)
                        SleepMenu(model: model, compact: true)
                    }.font(.subheadline)
                    Text(instructions)
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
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
                }
            } else {
                Spacer()
                ProgressView("正在准备系统播放…")
                Spacer()
            }
        }
        .padding(.horizontal)
        .padding(.vertical, verticalSizeClass == .compact ? 0 : 12)
        .interactiveDismissDisabled(session.floating)
        .task { await session.monitor() }
        .onChange(of: session.failure) { _, failure in
            if failure != nil && session.mode == .native && model.decoderOptions.fallback { dismiss() }
        }
    }

    private var instructions: String {
        if let issue = session.pipIssue { return issue }
        if session.floating { return "正在画中画播放。点小窗中的还原按钮，回到这里切换播放器。" }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            return "当前设备不支持画中画。开启后台音频后可锁屏收听。"
        }
        return session.backgroundAudio
            ? "轻点视频，点系统画中画按钮开启小窗。锁屏或切换应用可继续听声音。"
            : "轻点视频，点系统画中画按钮开启小窗。未开启小窗时，切到后台会暂停。"
    }
}
