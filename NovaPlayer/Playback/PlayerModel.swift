import AVFoundation
import SwiftUI

// Keep the document provider's grant alive while libVLC reads asynchronously.
private final class OpenFile {
    let url: URL
    private let scoped: Bool

    init(_ url: URL) {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
}

enum ImportKind {
    case video, subtitle

    func accepts(_ url: URL) -> Bool {
        let types = self == .video
            ? ["mp4", "mkv", "mov", "m4v", "avi", "webm", "ts", "m2ts", "flv", "mpg", "mpeg", "wmv"]
            : ["srt", "ass", "ssa", "vtt"]
        return types.contains(url.pathExtension.lowercased())
    }
}

@MainActor
final class PlayerModel: ObservableObject {
    let engine: any PlaybackEngine
    @Published private(set) var state = PlaybackState()
    @Published private(set) var title = ""
    @Published var message: String?
    private var video: OpenFile?
    var isSample: Bool { video?.url.deletingLastPathComponent().path == Bundle.main.bundlePath }
    private var sidecars: [OpenFile] = []
    private var pendingSubtitle: (ids: Set<Int32>, deadline: Date)?

    init(engine: any PlaybackEngine) { self.engine = engine }

    func open(_ url: URL, as kind: ImportKind) {
        guard kind.accepts(url) else {
            message = kind == .video ? "请选择 MP4、MKV 等视频文件。" : "请选择 SRT、ASS、SSA 或 VTT 字幕。"
            return
        }
        let file = OpenFile(url)
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            message = "无法读取文件。请确认文件已下载并重新选择。"
            return
        }
        switch kind {
        case .video:
            close()
            video = file
            title = url.lastPathComponent
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .moviePlayback)
                try session.setActive(true)
            } catch {
                message = "音频会话启动失败，可能无法输出声音。"
            }
            state.phase = .loading
            engine.open(url)
        case .subtitle:
            guard state.phase == .playing || state.phase == .paused else {
                message = "请在播放或暂停期间添加字幕。"
                return
            }
            let ids = Set(state.subtitles.map(\.id))
            guard engine.attachSubtitle(url) else {
                message = "字幕加载失败，请检查文件内容和编码。"
                return
            }
            sidecars.append(file)
            pendingSubtitle = (ids, Date().addingTimeInterval(5))
        }
    }

    func refresh() {
        guard video != nil else { return }
        let next = engine.snapshot()
        if next != state { state = next }
        if let pending = pendingSubtitle {
            if next.subtitles.contains(where: { !pending.ids.contains($0.id) }) {
                pendingSubtitle = nil
            } else if Date() >= pending.deadline {
                pendingSubtitle = nil
                message = "未检测到新字幕轨道，请检查字幕格式或恢复播放后重试。"
            }
        }
    }

    func toggle() {
        switch state.phase {
        case .playing: engine.pause()
        case .paused: engine.play()
        case .ended, .failed:
            guard let video else { return }
            state = PlaybackState(phase: .loading)
            engine.open(video.url)
            for file in sidecars { _ = engine.attachSubtitle(file.url) }
        default: break
        }
    }

    func close() {
        guard video != nil else { return }
        engine.close()
        video = nil
        sidecars.removeAll()
        pendingSubtitle = nil
        title = ""
        state = PlaybackState()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
