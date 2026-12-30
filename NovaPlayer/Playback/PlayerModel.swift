import AVFoundation
import SwiftUI

enum ImportKind {
    case video, subtitle, folder, relocate(UUID)

    func accepts(_ url: URL) -> Bool {
        let types = self == .subtitle
            ? ["srt", "ass", "ssa", "vtt"]
            : ["mp4", "mkv", "mov", "m4v", "avi", "webm", "ts", "m2ts", "flv", "mpg", "mpeg", "wmv"]
        return types.contains(url.pathExtension.lowercased())
    }
}

extension ImportKind: Equatable {}

struct PendingMovie {
    let file: OpenFile
    var movie: Movie
}

@MainActor
final class PlayerModel: ObservableObject {
    let engine: any PlaybackEngine
    @Published private(set) var state = PlaybackState()
    @Published private(set) var title = ""
    @Published private(set) var library = MediaLibrary()
    @Published private(set) var busy = false
    @Published var directory: DirectoryListing?
    @Published var pending: PendingMovie?
    @Published var missing: Movie?
    @Published var message: String?
    @Published var picture = Picture()
    @Published private(set) var rate: Float = 1

    private let storage: URL
    private var saveEnabled = true
    private var video: OpenFile?
    private var current: Movie?
    private var pendingSeek: Double?
    private var seekRequestedAt: Date?
    private var lastSave = Date.distantPast
    private var restoreAudio: Int32?
    private var restoreSubtitle: Int32?
    private var restoreRate = false
    private var sidecars: [OpenFile] = []
    private var pendingSubtitle: (ids: Set<Int32>, deadline: Date)?
    var isSample: Bool { current?.sample == true }
    var location: String { current.map { library.location(for: $0) } ?? "" }

    init(engine: any PlaybackEngine, storage: URL = MediaLibrary.storageURL) {
        self.engine = engine
        self.storage = storage
        do { library = try MediaLibrary.load(from: storage) }
        catch {
            saveEnabled = false
            message = "无法读取资料库。为保留原始记录，本次暂不写入。"
        }
    }

    private func save() {
        guard saveEnabled else { return }
        do { try library.save(to: storage) }
        catch { message = "无法保存资料库，请检查设备存储空间。" }
    }

    func setMode(_ mode: ResumeMode) {
        library.mode = mode
        save()
    }

    func removeMovie(_ movie: Movie) {
        library.movies.removeAll { $0.id == movie.id }
        Cover.remove(movie.id)
        save()
    }

    func editPlace(_ place: Place, alias: String? = nil, togglePin: Bool = false) {
        guard let i = library.places.firstIndex(where: { $0.id == place.id }) else { return }
        if let alias { library.places[i].alias = alias.trimmingCharacters(in: .whitespacesAndNewlines) }
        if togglePin { library.places[i].pinned.toggle() }
        save()
    }

    func removePlace(_ place: Place) {
        library.places.removeAll { $0.id == place.id }
        save()
    }

    func browse(_ place: Place, components: [String] = [], grant: OpenFile? = nil) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let listing = try await Task.detached(priority: .userInitiated) {
                    let root = try grant ?? OpenFile.resolve(place.bookmark)
                    return try DirectoryListing.read(place, root: root, components: components)
                }.value
                let bookmark = (try? listing.root.bookmark()) ?? place.bookmark
                _ = library.register(listing.root.url, bookmark: bookmark, replacing: place.id)
                directory = listing
                save()
            } catch {
                message = "无法访问文件夹。请检查外接设备或云盘，必要时重新添加原文件夹。"
            }
        }
    }

    func select(_ entry: DirectoryListing.Entry) {
        guard let directory else { return }
        if entry.directory {
            browse(directory.place, components: directory.components + [entry.name], grant: directory.root)
        } else {
            let path = directory.relative(entry.name)
            guard let file = directory.root.child(path) else { message = "无法访问该文件。"; return }
            prepare(file, place: directory.place, relative: path)
        }
    }

    func reopen(_ movie: Movie, mode: ResumeMode? = nil) {
        guard !busy else { return }
        let place = library.places.first { $0.id == movie.folderID }
        busy = true
        Task {
            defer { busy = false }
            let file = await Task.detached(priority: .userInitiated) { OpenFile.reopen(movie, in: place) }.value
            guard let file else { missing = movie; return }
            prepare(file, previous: movie, place: place, relative: movie.relativePath, mode: mode)
        }
    }

    func open(_ url: URL, as kind: ImportKind) {
        let file = OpenFile(url)
        if kind == .folder {
            guard let data = try? file.bookmark() else {
                message = "无法保存文件夹授权，请重新选择。"
                return
            }
            let place = library.register(url, bookmark: data)
            browse(place, grant: file)
            return
        }
        guard kind.accepts(url) else {
            message = kind == .subtitle ? "请选择 SRT、ASS、SSA 或 VTT 字幕。" : "请选择 MP4、MKV 等视频文件。"
            return
        }
        if kind == .subtitle {
            guard file.readable else { message = "无法读取字幕，请先下载到设备。"; return }
            guard state.phase == .playing || state.phase == .paused else {
                message = "请在播放或暂停期间添加字幕。"
                return
            }
            let ids = Set(state.subtitles.map(\.id))
            guard engine.attachSubtitle(url) else {
                message = "字幕加载失败，请检查文件内容和编码。"
                return
            }
            restoreSubtitle = nil
            sidecars.append(file)
            pendingSubtitle = (ids, Date().addingTimeInterval(5))
        } else if case let .relocate(id) = kind {
            guard let old = library.movies.first(where: { $0.id == id }) else { return }
            guard !library.movies.contains(where: { $0.id != id && $0.key == url.standardizedFileURL.path }) else {
                message = "这个视频已有独立记录。请选择原视频，以免覆盖其他进度。"
                return
            }
            prepare(file, previous: old)
        } else {
            prepare(file)
        }
    }

    private func prepare(_ file: OpenFile, previous: Movie? = nil, place: Place? = nil,
                         relative: String? = nil, mode: ResumeMode? = nil) {
        guard file.readable else { message = "无法读取视频。请确认已下载并重新选择。"; return }
        let url = file.url
        let sample = url.deletingLastPathComponent().path == Bundle.main.bundlePath
        let key = sample ? "sample:" + url.lastPathComponent : url.standardizedFileURL.path
        if current?.key == key { pause() }
        let old = previous ?? library.movies.first { $0.key == key }
        var movie = old ?? Movie(key: key, name: url.lastPathComponent, location: "")
        if movie.key != key {
            movie.folderID = nil
            movie.relativePath = nil
            movie.bookmark = nil
        }
        movie.name = url.lastPathComponent
        movie.key = key
        movie.location = sample ? "内置测试片" : MediaLibrary.displayPath(url.deletingLastPathComponent())
        if let place, let relative {
            movie.folderID = place.id
            movie.relativePath = relative
        }
        if !sample { movie.bookmark = (try? file.bookmark()) ?? movie.bookmark }
        let request = PendingMovie(file: file, movie: movie)
        let behavior = mode ?? library.mode
        if movie.resumeTime != nil && behavior == .ask {
            pending = request
        } else {
            start(request, resume: behavior == .resume)
        }
    }

    func decide(resume: Bool, remember: Bool) {
        guard let request = pending else { return }
        pending = nil
        if remember { setMode(resume ? .resume : .restart) }
        start(request, resume: resume)
    }

    private func start(_ request: PendingMovie, resume: Bool) {
        close()
        directory = nil
        video = request.file
        current = request.movie
        title = request.movie.name
        pendingSeek = resume ? request.movie.resumeTime : nil
        restoreAudio = request.movie.audioID
        restoreSubtitle = request.movie.subtitleID
        rate = request.movie.rate
        restoreRate = rate != 1
        lastSave = .distantPast
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
        } catch { message = "音频会话启动失败，可能无法输出声音。" }
        state.phase = .loading
        engine.open(request.file.url)
        Cover.generate(for: request.movie.id, file: request.file)
    }

    func refresh() {
        guard video != nil else { return }
        let next = engine.snapshot()
        let changed = state.phase != next.phase
        if next != state { state = next }
        if next.phase == .playing || next.phase == .paused {
            if restoreRate { engine.setRate(rate); restoreRate = false }
            if let id = restoreAudio, next.audio.contains(where: { $0.id == id }) { selectAudio(id) }
            if let id = restoreSubtitle, !next.subtitles.isEmpty,
               id == -1 || next.subtitles.contains(where: { $0.id == id }) { selectSubtitle(id) }
            if let target = pendingSeek {
                if next.canSeek && target < next.duration {
                    if seekRequestedAt == nil {
                        engine.seek(seconds: target)
                        seekRequestedAt = Date()
                        return
                    }
                    if abs(next.elapsed - target) < 3 {
                        pendingSeek = nil
                        seekRequestedAt = nil
                    }
                }
                if pendingSeek != nil {
                    if next.elapsed > 5 || (seekRequestedAt?.timeIntervalSinceNow ?? 0) < -5 {
                        pendingSeek = nil
                        seekRequestedAt = nil
                        message = "无法跳转到上次位置，将从当前位置播放。"
                    } else { return }
                }
            }
        }
        if (changed && (next.phase == .paused || next.phase == .ended)) ||
            (next.phase == .playing && Date().timeIntervalSince(lastSave) >= 5) { checkpoint() }
        if let pending = pendingSubtitle {
            if next.subtitles.contains(where: { !pending.ids.contains($0.id) }) {
                pendingSubtitle = nil
            } else if Date() >= pending.deadline {
                pendingSubtitle = nil
                message = "未检测到新字幕轨道，请检查字幕格式或恢复播放后重试。"
            }
        }
    }

    func checkpoint() {
        guard var movie = current, pendingSeek == nil, state.duration > 0 || movie.duration > 0,
              state.phase == .playing || state.phase == .paused || state.phase == .ended else { return }
        movie.record(state)
        movie.lastPlayed = Date()
        current = movie
        library.put(movie)
        lastSave = Date()
        save()
    }

    func selectAudio(_ id: Int32) {
        restoreAudio = nil
        current?.audioID = id
        engine.selectAudio(id)
    }

    func selectSubtitle(_ id: Int32) {
        restoreSubtitle = nil
        if sidecars.isEmpty || id == -1 { current?.subtitleID = id }
        engine.selectSubtitle(id)
    }

    func setRate(_ value: Float) {
        rate = value
        current?.rate = value
        engine.setRate(value)
    }

    func seek(_ seconds: Double) {
        pendingSeek = nil
        seekRequestedAt = nil
        engine.seek(seconds: seconds)
    }

    func pause() {
        guard video != nil else { return }
        if state.phase == .playing || state.phase == .loading { engine.pause() }
        refresh()
        checkpoint()
    }

    func toggle() {
        switch state.phase {
        case .playing: pause()
        case .paused: engine.play()
        case .ended, .failed:
            guard let video else { return }
            pendingSeek = nil
            seekRequestedAt = nil
            restoreAudio = current?.audioID
            restoreSubtitle = current?.subtitleID
            restoreRate = rate != 1
            picture = Picture()
            state = PlaybackState(phase: .loading)
            engine.open(video.url)
            for file in sidecars { _ = engine.attachSubtitle(file.url) }
        default: break
        }
    }

    func close() {
        guard video != nil else { return }
        refresh()
        checkpoint()
        engine.close()
        video = nil
        current = nil
        sidecars.removeAll()
        pendingSeek = nil
        seekRequestedAt = nil
        pendingSubtitle = nil
        picture = Picture()
        title = ""
        state = PlaybackState()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
