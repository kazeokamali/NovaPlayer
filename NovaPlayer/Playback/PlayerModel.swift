import AVFoundation
import SwiftUI

enum ImportKind {
    case video, subtitle, secondary, font, audio, folder, enqueue, relocate(UUID)

    func accepts(_ url: URL) -> Bool {
        if self == .secondary { return ["srt", "ass", "ssa", "vtt"].contains(url.pathExtension.lowercased()) }
        if self == .font { return ["ttf", "otf"].contains(url.pathExtension.lowercased()) }
        if self == .audio {
            return ["m4a", "aac", "mp3", "ac3", "eac3", "flac", "wav", "opus", "ogg", "mka", "dts", "ape", "alac", "wma"]
                .contains(url.pathExtension.lowercased())
        }
        let types = self == .subtitle
            ? ["srt", "ass", "ssa", "vtt", "sup", "idx", "sub"]
            : ["mp4", "mkv", "mov", "m4v", "avi", "webm", "ts", "m2ts", "flv", "mpg", "mpeg", "wmv", "mts", "vob", "ogv", "3gp", "3g2", "m2v", "asf", "divx", "rm", "rmvb"]
        return types.contains(url.pathExtension.lowercased())
    }
}

extension ImportKind: Equatable {}

struct PendingMovie {
    let file: OpenFile
    var movie: Movie
    var fromPlaylist = false
}

enum SleepPlan: Equatable {
    case endOfItem
    case deadline(ContinuousClock.Instant)

    var label: String {
        switch self {
        case .endOfItem: return "播完本片"
        case .deadline(let instant):
            let left = ContinuousClock.now.duration(to: instant).components
            return PlaybackState.clock(Double(max(0, left.seconds + (left.attoseconds > 0 ? 1 : 0))))
        }
    }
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
    @Published var presentingNetwork = false
    @Published var presentingSystemPlayer = false
    @Published private(set) var systemSession: SystemPlaybackSession?
    @Published private(set) var sleepPlan: SleepPlan?
    private var sleepTask: Task<Void, Never>?
    private var endedInSystem = false
    private var returnAfterNetwork: String?
    @Published private(set) var sourceMetadata: VideoMetadata?
    @Published private(set) var activeDecoder = DecoderOptions.Mode.auto
    @Published private(set) var decoderNote: String?
    private var metadataTask: Task<Void, Never>?
    private var triedNative = false
    private var retriedVLC = false
    private var lastVLCPosition = 0.0
    var decoderOptions: DecoderOptions { preferences.decoder ?? DecoderOptions() }

    func decoderStatus(_ probe: MediaProbe) -> String {
        switch probe.videoDecoder {
        case "videotoolbox": return activeDecoder == .preferHardware ? "硬件解码" : "VideoToolbox · 加速状态未知"
        case "dav1d", "aom", "vpx", "theora": return "软件解码"
        case "avcodec" where activeDecoder == .software: return "软件解码"
        default: return "软硬解未确认"
        }
    }

    func setDecoder(_ options: DecoderOptions, apply: Bool) {
        var copy = preferences
        copy.decoder = options
        setPreferences(copy)
        guard apply, let video, systemSession == nil else { return }
        let position = pendingSeek ?? state.elapsed
        let paused = state.phase == .paused
        resetDecoder()
        if options.prefersNative(url: video.url, hdr: sourceMetadata?.isHDR == true) {
            nativePlayback(at: position, playing: !paused)
        } else {
            restart(at: position)
            pauseAfterSeek = paused
        }
    }

    private func resetDecoder() {
        triedNative = false
        retriedVLC = false
        lastVLCPosition = 0
        decoderNote = decoderOptions.backend == .apple && !supportsSystemPlayback ? "此封装使用 VLC" : nil
        activeDecoder = decoderOptions.mode
    }

    private func nativePlayback(at seconds: Double, playing: Bool) {
        guard let video, systemSession == nil else { return }
        triedNative = true
        checkpoint()
        pendingSeek = nil
        pendingSegment = nil
        setLoop(false)
        systemSession = SystemPlaybackSession(file: video, position: seconds, playing: playing,
            mode: .native, rate: rate, processing: isNetwork ? PictureProcessing() : decoderOptions.processing)
        engine.close()
        state.phase = .paused
        presentingSystemPlayer = true
    }

    private func recoverDecoder() -> Bool {
        guard decoderOptions.fallback, foreground, !listeningInBackground else { return false }
        let position = pendingSeek ?? lastVLCPosition
        let paused = pauseAfterSeek || state.phase == .paused
        if !retriedVLC && activeDecoder != .software {
            retriedVLC = true
            activeDecoder = .software
            decoderNote = "播放失败，已改用软件解码"
            restart(at: position)
            pauseAfterSeek = paused
            return true
        }
        if !triedNative && decoderOptions.backend == .auto && decoderOptions.mode != .software && supportsSystemPlayback {
            decoderNote = "VLC 播放失败，尝试系统播放"
            nativePlayback(at: position, playing: !paused)
            return true
        }
        return false
    }

    var isNetwork: Bool { video?.url.isFileURL == false }
    var supportsSystemPlayback: Bool { video.map { NetworkMedia.supportsSystemPlayback($0.url) } ?? false }
    @Published var settings = PlaybackSettings() {
        didSet {
            guard video != nil, !restoring, settings != oldValue else { return }
            if settings.text.position != oldValue.text.position {
                reopenForMargin()
            } else {
                applySettings(after: oldValue)
            }
        }
    }
    @Published private(set) var loop = LoopRange()
    @Published private(set) var capturing = false
    @Published var frame: CapturedFrame?
    private var captureTask: Task<Void, Never>?
    private var restoring = false
    private var pauseAfterSeek = false
    private var loopSeekAt: Date?
    private var styleAvailable = true
    @Published private(set) var rate: Float = 1

    @Published private(set) var playingList = false
    @Published private(set) var currentKey: String?
    @Published private(set) var marks: [VideoMark] = []
    private var openGeneration = 0
    private var foreground = true
    private let storage: URL
    private var saveEnabled = true
    private var video: OpenFile?
    private var current: Movie?
    private var pendingSeek: Double?
    private var seekableDuration = 0.0
    private var lastVideoSize: CGSize = .zero
    @Published private var scrubWasPlaying: Bool?
    var isScrubbing: Bool { scrubWasPlaying != nil }
    private var listeningInBackground = false
    @Published private(set) var videoRestartPending = false
    private var languageAttempts = 0
    private var nextLanguageCheck = Date.distantPast
    private var languageAudio = false
    private var languageSubtitle = false
    @Published private(set) var externalAudio: [Int32: OpenFile] = [:]
    @Published private(set) var loadingAudio = false
    private var pendingAudio: (file: OpenFile, ids: Set<Int32>, deadline: Date)?
    private var reloadAudio: OpenFile?
    @Published private var scrubTarget: Double?
    private var scrubDeadline: ContinuousClock.Instant?
    private var pendingSegment: VideoMark?
    @Published var showingNavigator = false
    private var resumeAfterNavigator: String?
    private var seekRequestedAt: Date?
    private var lastSave = Date.distantPast
    private var restoreAudio: Int32?
    private var restoreSubtitle: Int32?
    private var restoreRate = false
    @Published private(set) var subtitleFiles: [String] = []
    @Published private(set) var externalTracks: [Int32: SubtitleSource] = [:]
    @Published private(set) var loadingSubtitle = false
    @Published var transcript: SubtitleSource?
    @Published private(set) var secondCaption: SecondaryCaption?
    @Published var secondDelay = 0
    @Published private(set) var bitmap: BitmapSubtitle?
    @Published private(set) var captionFonts: [CaptionFont] = []
    private var captionTask: Task<Void, Never>?
    private var secondaryTask: Task<Void, Never>?
    private var fontTask: Task<Void, Never>?
    private var converting: SubtitleSource?
    private var subtitleFolder: OpenFile?
    private var discoveryTask: Task<Void, Never>?
    private var autoRestore = false
    private var queuedSubtitle: SubtitleSource?
    private var pendingSubtitle: (source: SubtitleSource, ids: Set<Int32>, deadline: Date)?
    private var resumeAfterTranscript: String?
    var activeSubtitle: SubtitleSource? { externalTracks[state.subtitleID] }
    var isSample: Bool { current?.sample == true }
    var location: String { current.map { library.location(for: $0) } ?? "" }

    func localMediaDetails() async -> LocalMediaDetails? {
        guard let video, video.url.isFileURL else { return nil }
        // Retain the selected file and its security scope until both reads finish.
        defer { withExtendedLifetime(video) {} }
        if let sourceMetadata {
            let size = await Task.detached { try? video.url.resourceValues(forKeys: [.fileSizeKey]).fileSize }.value
            guard self.video === video, !Task.isCancelled else { return nil }
            return LocalMediaDetails(byteCount: size.map { Int64($0) }, video: sourceMetadata)
        }
        let details = await LocalMediaDetails.read(video.url)
        return self.video === video && !Task.isCancelled ? details : nil
    }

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

    func showNetwork() {
        returnAfterNetwork = state.phase == .playing ? currentKey : nil
        if returnAfterNetwork != nil { pause() }
        presentingNetwork = true
    }

    func dismissNetwork() {
        defer { returnAfterNetwork = nil }
        guard let key = returnAfterNetwork, key == currentKey, foreground, state.phase == .paused else { return }
        resumePlayback()
    }

    func favorite(_ source: NetworkMedia, name: String) {
        guard source.canSave else { return }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var entries = library.networkFavorites ?? []
        entries.removeAll { $0.url == source.url && $0.kind == source.kind }
        entries.insert(NetworkFavorite(name: label.isEmpty ? source.displayName : label,
                                       url: source.url, kind: source.kind), at: 0)
        library.networkFavorites = entries
        save()
    }

    func removeFavorite(_ id: UUID) {
        library.networkFavorites?.removeAll { $0.id == id }
        save()
    }

    func openStream(_ source: NetworkMedia) {
        guard source.kind == .stream else { return }
        returnAfterNetwork = nil
        // The URL can contain temporary credentials. Keep it only in this playback session.
        let movie = Movie(key: "network:" + UUID().uuidString, name: source.displayName,
                          location: source.url.host ?? "网络")
        start(PendingMovie(file: OpenFile(source.url), movie: movie), resume: false)
    }

    func beginSystemPlayback(_ mode: SystemPlaybackMode) {
        guard systemSession == nil, let video, state.phase == .playing || state.phase == .paused else { return }
        guard supportsSystemPlayback else {
            message = mode == .airPlay
                ? "这个格式请用屏幕镜像。让 iPhone 和电视连接同一 Wi-Fi，在控制中心点「屏幕镜像」，选择电视后回到这里播放。"
                : "这部影片可在“控制窗口 → 播放”开启后台听音频。系统画中画适用于能由系统解码的 MP4、MOV、M4V 和部分网络视频。"
            return
        }
        let playing = state.phase == .playing
        let position = state.canSeek ? (pendingSeek ?? state.elapsed) : 0
        checkpoint()
        pendingSeek = nil
        pendingSegment = nil
        setLoop(false)
        systemSession = SystemPlaybackSession(file: video, position: position, playing: playing, mode: mode, rate: rate)
        // Keep the file grant, but release VLC's decoder and network connection.
        engine.close()
        state.phase = .paused
        presentingSystemPlayer = true
    }

    private func recordSystemProgress(_ session: SystemPlaybackSession, force: Bool = false) {
        guard let elapsed = session.elapsed else { return }
        let ended = session.ended
        if ended && sleepPlan == .endOfItem { setSleepPlan(nil) }
        if session.mode == .native, let duration = session.player.currentItem?.duration.seconds, duration.isFinite, duration > 0 {
            state.duration = duration
            state.canSeek = true
            seekableDuration = duration
        }
        let changed = (state.phase == .ended) != ended
        guard force || changed || (Date().timeIntervalSince(lastSave) >= 5 && state.elapsed != elapsed) else { return }
        state.elapsed = ended && state.duration > 0 ? state.duration : elapsed
        state.phase = ended ? .ended : .paused
        checkpoint()
    }

    func finishSystemPlayback() {
        guard let session = systemSession else { return }
        recordSystemProgress(session, force: true)
        let elapsed = session.elapsed ?? session.origin
        let continuePlaying = session.ready && session.failure == nil ? session.player.rate > 0 : session.playWhenReady
        session.stop()
        systemSession = nil
        presentingSystemPlayer = false
        if state.phase == .ended {
            endedInSystem = true
            return
        }
        if session.mode == .native && session.failure != nil { decoderNote = "系统播放失败，已返回 VLC" }
        let target = state.canSeek ? min(elapsed, max(0, state.duration - 0.25)) : (session.mode == .native ? elapsed : 0)
        restart(at: target)
        pauseAfterSeek = !foreground || !continuePlaying
    }

    func setSleepPlan(_ plan: SleepPlan?) {
        sleepTask?.cancel()
        sleepTask = nil
        sleepPlan = plan
        if plan == .endOfItem { setLoop(false) }
        guard case .deadline(let instant) = plan else { return }
        sleepTask = Task { [weak self] in
            do { try await Task.sleep(until: instant, clock: .continuous) } catch { return }
            guard let self, !Task.isCancelled, self.sleepPlan == plan else { return }
            self.expireSleepTimer()
        }
    }

    private func expireSleepTimer() {
        setSleepPlan(nil)
        // A delayed file open or sheet dismissal must not resume playback.
        returnAfterNetwork = nil
        resumeAfterTranscript = nil
        resumeAfterNavigator = nil
        scrubWasPlaying = nil
        if busy { openGeneration += 1; busy = false }
        if let systemSession {
            systemSession.pause()
            recordSystemProgress(systemSession, force: true)
        } else {
            if state.phase == .loading || pendingSeek != nil { pauseAfterSeek = true }
            if state.phase == .playing { engine.pause() }
            refresh(allowAdvance: false)
            checkpoint()
        }
    }

    func setMode(_ mode: ResumeMode) {
        library.mode = mode
        save()
    }

    var preferences: PlayerPreferences { library.preferences ?? PlayerPreferences() }

    func setPreferences(_ value: PlayerPreferences) {
        guard PlayerPreferences.controlTimeouts.contains(value.controlTimeout),
              PlayerPreferences.rates.contains(value.defaultRate), value.audioLanguage != .off else { return }
        library.preferences = value
        save()
    }

    func setBackgroundAudio(_ enabled: Bool) {
        var options = preferences
        options.backgroundAudio = enabled
        setPreferences(options)
    }

    func resetDefaults() {
        library.preferences = nil
        library.defaults = nil
        library.mode = .ask
        library.skipSeconds = nil
        save()
    }

    func toggleFavorite(_ movie: Movie) {
        guard let i = library.movies.firstIndex(where: { $0.id == movie.id }) else { return }
        let value = library.movies[i].favorite != true
        library.movies[i].favorite = value
        if current?.id == movie.id { current?.favorite = value }
        save()
    }

    func removeMovie(_ movie: Movie) {
        library.removeHistory([movie.id])
        Cover.remove(movie.id)
        save()
    }

    func clearOrdinaryHistory() {
        guard video == nil else { return }
        let ids = Set(library.disposableHistory.map(\.id))
        library.removeHistory(ids)
        for id in ids { Cover.remove(id) }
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

    var playlist: Playlist { library.currentList }
    var listIndex: Int? { playlist.items.firstIndex { $0.key == currentKey } }

    private func switchList(_ change: (inout MediaLibrary) -> Bool) {
        guard !busy, pending == nil else { return }
        // Keep the current video playing, but don't advance into an unrelated list.
        if playingList { checkpoint() }
        guard change(&library) else { return }
        playingList = false
        save()
    }

    func selectList(_ id: String) {
        guard id != playlist.id else { return }
        switchList { $0.selectList(id) }
    }

    func createList(_ name: String) { switchList { $0.createList(name) } }
    func deleteList() { switchList { $0.deleteCurrentList() } }

    func renameList(_ name: String) {
        if library.renameList(name) { save() }
    }

    func copyItem(_ item: PlaylistItem, to id: String) {
        guard !item.key.hasPrefix("network:"),
              let i = library.otherPlaylists?.firstIndex(where: { $0.id == id }) else { return }
        library.otherPlaylists?[i].append([item])
        save()
    }

    func continuePlaylist() {
        guard let item = playlist.continuation(in: library) else { return }
        reopen(item.movie(in: library), mode: .resume, fromPlaylist: true)
    }

    private func commitList(_ updated: Playlist) {
        var list = updated
        if let key = list.lastPlayedKey, !list.items.contains(where: { $0.key == key }) { list.lastPlayedKey = nil }
        library.playlist = list
        if listIndex == nil { playingList = false }
        save()
    }

    func setOrder(_ order: PlayOrder) {
        var list = playlist
        list.order = order
        commitList(list)
    }

    func moveItem(_ key: String, by offset: Int) {
        var list = playlist
        list.move(key, by: offset)
        commitList(list)
    }

    func removeItem(_ key: String) {
        var list = playlist
        list.items.removeAll { $0.key == key }
        commitList(list)
    }

    func clearPlaylist() {
        var list = playlist
        list.items.removeAll()
        commitList(list)
    }

    func enqueue(_ movie: Movie) {
        guard !movie.key.hasPrefix("network:") else { return }
        var list = playlist
        list.append([PlaylistItem(movie)])
        commitList(list)
    }

    func includeCurrent() {
        guard !isNetwork, let current else { return }
        enqueue(current)
        playingList = true
        checkpoint()
    }

    func enqueueFiles(_ urls: [URL]) {
        let items = urls.compactMap { url -> PlaylistItem? in
            guard ImportKind.video.accepts(url) else { return nil }
            let sample = url.deletingLastPathComponent().path == Bundle.main.bundlePath
            let file = OpenFile(url)
            guard file.readable else { return nil }
            let key = sample ? "sample:" + url.lastPathComponent : url.standardizedFileURL.path
            let location = sample ? "内置测试片" : MediaLibrary.displayPath(url.deletingLastPathComponent())
            var movie = Movie(key: key, name: url.lastPathComponent, location: location)
            if !sample {
                guard let bookmark = try? file.bookmark() else { return nil }
                movie.bookmark = bookmark
            }
            return PlaylistItem(movie)
        }
        var list = playlist
        list.append(items)
        commitList(list)
        if items.count != urls.count {
            message = "已处理 \(items.count) 个视频。其余文件格式不支持、未下载或无法保存访问权限。"
        }
    }

    func enqueueDirectory() {
        guard let directory else { return }
        let items = directory.entries.filter { !$0.directory }.map { entry -> PlaylistItem in
            let relative = directory.relative(entry.name)
            let url = directory.root.url.appendingPathComponent(relative)
            var movie = Movie(key: url.standardizedFileURL.path, name: entry.name,
                              location: MediaLibrary.displayPath(url.deletingLastPathComponent()))
            movie.folderID = directory.place.id
            movie.relativePath = relative
            return PlaylistItem(movie)
        }
        var list = playlist
        list.append(items)
        commitList(list)
        self.directory = nil
    }

    func playItem(_ item: PlaylistItem, automatic: Bool = false) {
        guard !busy else { return }
        if item.key == currentKey {
            playingList = true
            checkpoint()
            if state.phase == .ended || state.phase == .failed { restart(at: 0) }
            return
        }
        // Manual selection respects the user's prompt. Unattended playback
        // continues unfinished items unless the user explicitly chose restart.
        let mode: ResumeMode? = automatic ? (library.mode == .restart ? .restart : .resume) : nil
        reopen(item.movie(in: library), mode: mode, fromPlaylist: true)
    }

    func neighbor(_ offset: Int) -> PlaylistItem? {
        guard let currentKey else { return nil }
        return playlist.target(from: currentKey, offset: offset, automatic: false)
    }

    private func advance() {
        guard foreground, playingList, !busy, pending == nil, let currentKey,
              let next = playlist.target(from: currentKey, automatic: true) else { return }
        playItem(next, automatic: true)
    }

    func setForeground(_ value: Bool) {
        foreground = value
        if value {
            if listeningInBackground {
                listeningInBackground = false
                refresh(allowAdvance: false)
                guard state.phase == .playing || state.phase == .paused else { return }
                if !engine.suspendVideo(false) {
                    // Do not briefly replay sound when returning after a remote pause,
                    // timer expiry, phone call or headphone disconnection.
                    if state.phase == .paused { videoRestartPending = true }
                    else { restart(at: state.elapsed) }
                }
            }
            return
        }
        resumeAfterNavigator = nil
        let wasScrubbing = isScrubbing
        scrubWasPlaying = nil
        openGeneration += 1
        busy = false
        if let systemSession {
            systemSession.enterBackground()
            recordSystemProgress(systemSession, force: true)
        } else if preferences.backgroundAudio, !wasScrubbing, pendingSeek == nil,
                  state.phase == .playing, state.audioID >= 0, engine.suspendVideo(true) {
            listeningInBackground = true
            checkpoint()
        } else {
            if state.phase == .loading || pendingSeek != nil { pauseAfterSeek = true }
            pause()
        }
    }

    func audioInterrupted() {
        guard video != nil else { return }
        resumeAfterNavigator = nil
        resumeAfterTranscript = nil
        returnAfterNetwork = nil
        scrubWasPlaying = nil
        if busy { openGeneration += 1; busy = false }
        if let session = systemSession {
            session.pause()
            recordSystemProgress(session, force: true)
        } else {
            if state.phase == .loading || pendingSeek != nil { pauseAfterSeek = true }
            engine.pause()
            refresh(allowAdvance: false)
            checkpoint()
        }
    }

    var supportsRemoteControls: Bool {
        preferences.backgroundAudio && systemSession == nil && !busy && pending == nil &&
            !isScrubbing && !showingNavigator && transcript == nil && !presentingNetwork &&
            (state.phase == .playing || state.phase == .paused) && (foreground || listeningInBackground)
    }

    func remote(_ action: RemoteAction) {
        guard supportsRemoteControls else { return }
        switch action {
        case .play where state.phase == .paused, .toggle where state.phase == .paused:
            try? AVAudioSession.sharedInstance().setActive(true)
            resumePlayback()
        case .pause, .toggle: pause()
        case .position(let time):
            if canScrub, time.isFinite { seek(min(timelineDuration, max(0, time))) }
        default: break
        }
    }

    static let skipOptions = [5, 10, 15, 30, 60]
    var skipSeconds: Int {
        guard let value = library.skipSeconds, Self.skipOptions.contains(value) else { return 10 }
        return value
    }

    func setSkipSeconds(_ value: Int) {
        guard Self.skipOptions.contains(value) else { return }
        library.skipSeconds = value
        save()
    }

    var timelineDuration: Double { state.duration > 0 ? state.duration : seekableDuration }
    var timelinePosition: Double {
        if state.phase == .ended { return timelineDuration }
        return scrubTarget ?? pendingSeek ?? state.elapsed
    }

    var canScrub: Bool {
        guard systemSession == nil, !busy, timelineDuration > 0 else { return false }
        switch state.phase {
        case .ended: return seekableDuration > 0 || !isNetwork
        case .playing, .paused: return state.canSeek
        default: return false
        }
    }

    // Pause the decoder while the finger is down. Keep the displayed timeline
    // stable even if the decoder is about to finish or sends a late pause event.
    func beginScrub() -> Bool {
        guard canScrub, scrubWasPlaying == nil, foreground else { return false }
        scrubWasPlaying = state.phase == .playing
        if scrubWasPlaying == true { engine.pause() }
        return true
    }

    func finishScrub(at time: Double?) {
        guard let resume = scrubWasPlaying else { return }
        scrubWasPlaying = nil
        guard foreground, video != nil else { return }
        if let time, time.isFinite {
            // VLC can end between touch-down and receiving pause. In that
            // case seeking the stopped decoder would have no effect.
            if state.phase != .ended, engine.snapshot().phase == .ended {
                refresh(allowAdvance: false)
            }
            let target = min(timelineDuration, max(0, time))
            if state.phase == .ended && target >= timelineDuration { return }
            seek(target)
            if state.phase == .loading { return }
            scrubTarget = target
            scrubDeadline = .now.advanced(by: .milliseconds(1500))
        }
        if resume && state.phase != .ended { resumePlayback() }
    }

    func skip(forward: Bool) {
        guard canScrub, !(forward && state.phase == .ended) else { return }
        let delta = Double(skipSeconds) * (forward ? 1 : -1)
        let base = state.phase == .ended ? timelineDuration : (scrubTarget ?? state.elapsed)
        seek(min(timelineDuration, max(0, base + delta)))
    }

    var canNavigate: Bool { canScrub && pendingSeek == nil && scrubWasPlaying == nil }

    func showNavigator() {
        guard canNavigate else { return }
        resumeAfterNavigator = state.phase == .playing ? currentKey : nil
        if resumeAfterNavigator != nil { pause() }
        if canNavigate { showingNavigator = true }
    }

    func endNavigation() {
        defer { resumeAfterNavigator = nil }
        guard let key = resumeAfterNavigator, currentKey == key, foreground, state.phase == .paused else { return }
        resumePlayback()
    }

    func preview(at time: Double) async -> Data? {
        guard let video, video.url.isFileURL, canScrub, time.isFinite, time >= 0,
              time < state.duration, !Task.isCancelled else { return nil }
        let data = await SeekPreview.shared.image(file: video, size: state.videoSize, time: time)
        guard !Task.isCancelled, self.video === video else { return nil }
        return data
    }

    func addMark() {
        if let issue = storeMark(at: state.elapsed) { message = issue }
    }

    func storeMark(at time: Double, end: Double? = nil, name: String = "") -> String? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var mark = VideoMark(name: clean, time: time, endTime: end)
        guard current != nil, canScrub, mark.isValid(duration: state.duration) else {
            return "请选择片内时间，循环片段至少需要 1 秒。"
        }
        let duplicate = marks.contains { previous in
            if let end, let other = previous.endTime {
                return abs(previous.time - time) < 0.001 && abs(other - end) < 0.001
            }
            return previous.endTime == nil && end == nil && abs(previous.time - time) < 0.5
        }
        guard !duplicate else { return end == nil ? "此处已有书签。" : "这个片段已保存。" }
        if clean.isEmpty { mark.name = (end == nil ? "书签 " : "片段 ") + PlaybackState.clock(time) }
        marks.append(mark)
        marks.sort { $0.time < $1.time }
        saveMarks()
        return nil
    }

    func saveLoop() {
        guard let a = loop.a, let b = loop.b else { return }
        if let issue = storeMark(at: a, end: b) { message = issue }
    }

    func activateMark(_ mark: VideoMark) {
        guard mark.isValid(duration: state.duration) else {
            message = "书签时间超出当前视频范围。"
            return
        }
        guard let end = mark.endTime else { jump(to: mark.time); return }
        guard state.canSeek || state.phase == .ended else { return }
        loop.markStart(mark.time)
        loop.markEnd(end)
        if sleepPlan == .endOfItem { setSleepPlan(nil) }
        if state.phase == .ended { restart(at: mark.time) }
        else { setLoop(true) }
    }

    func renameMark(_ id: UUID, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let index = marks.firstIndex(where: { $0.id == id }) else { return }
        marks[index].name = clean
        saveMarks()
    }

    func deleteMark(_ id: UUID) {
        marks.removeAll { $0.id == id }
        saveMarks()
    }

    private func saveMarks() {
        current?.marks = marks
        if let current, let i = library.movies.firstIndex(where: { $0.id == current.id }) {
            library.movies[i].marks = marks
            save()
        } else { checkpoint() }
    }

    func jump(to time: Double) {
        if state.phase == .ended { restart(at: time) }
        else if state.canSeek { seek(time) }
    }

    func openMark(_ entry: MediaLibrary.SavedMark) {
        guard let movie = library.movies.first(where: { $0.id == entry.movie.id }),
              let mark = movie.marks?.first(where: { $0.id == entry.id }),
              mark.time.isFinite, mark.time >= 0 else { return }
        reopen(movie, mode: .restart, mark: mark)
    }

    func editSavedMark(_ entry: MediaLibrary.SavedMark, name: String?) {
        guard let i = library.movies.firstIndex(where: { $0.id == entry.movie.id }),
              var items = library.movies[i].marks,
              let j = items.firstIndex(where: { $0.id == entry.id }) else { return }
        if let name {
            let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            items[j].name = clean
        } else {
            items.remove(at: j)
        }
        library.movies[i].marks = items
        if current?.id == entry.movie.id { current?.marks = items; marks = items }
        save()
    }

    func reopen(_ movie: Movie, mode: ResumeMode? = nil, fromPlaylist: Bool = false, mark: VideoMark? = nil) {
        guard !busy else { return }
        let place = library.places.first { $0.id == movie.folderID }
        busy = true
        if state.phase == .playing { pause() }
        openGeneration += 1
        let generation = openGeneration
        Task {
            let file = await Task.detached(priority: .userInitiated) { OpenFile.reopen(movie, in: place) }.value
            guard generation == openGeneration else { return }
            busy = false
            guard let file else {
                if library.movies.contains(where: { $0.id == movie.id }) { missing = movie }
                else { message = "无法访问「\(movie.name)」。请重新连接设备或将原文件重新加入列表。" }
                return
            }
            prepare(file, previous: movie, place: place, relative: movie.relativePath, mode: mode,
                    fromPlaylist: fromPlaylist, mark: mark)
        }
    }

    func openDocument(_ url: URL) {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host?.lowercased() == "localhost",
              ImportKind.video.accepts(url) else {
            message = "请从“文件”选择可播放的视频。"
            return
        }
        guard !busy, systemSession == nil, !capturing else {
            message = "请先返回普通播放，再打开新视频。"
            return
        }
        pending = nil
        missing = nil
        transcript = nil
        showingNavigator = false
        presentingNetwork = false
        resumeAfterNavigator = nil
        resumeAfterTranscript = nil
        returnAfterNetwork = nil
        if state.phase == .playing { pause() }
        open(url, as: .video)
    }

    func open(_ url: URL, as kind: ImportKind) {
        let file = OpenFile(url)
        if kind == .folder {
            guard let data = try? file.bookmark() else {
                message = "无法保存文件夹授权，请重新选择。"
                return
            }
            var place = library.register(url, bookmark: data)
            if place.isDocumentsFolder {
                place.alias = "本机视频"
                if let index = library.places.firstIndex(where: { $0.id == place.id }) {
                    library.places[index] = place
                }
            }
            browse(place, grant: file)
            return
        }
        if kind == .secondary { loadSecondary(file); return }
        if kind == .font { loadFont(file); return }
        if kind == .audio {
            guard kind.accepts(url), url.isFileURL, file.readable else {
                message = "请选择可读的 M4A、AAC、MP3、FLAC、WAV、MKA 等音频文件。"
                return
            }
            attachAudio(file)
            return
        }
        guard kind.accepts(url) else {
            message = kind == .subtitle ? "请选择 SRT、ASS、SSA、VTT、SUP 或配套的 IDX 和 SUB。" : "请选择 MP4、MKV 等视频文件。"
            return
        }
        if kind == .subtitle {
            guard file.readable else { message = "无法读取字幕，请先下载到设备。"; return }
            guard state.phase == .playing || state.phase == .paused else {
                message = "请在播放或暂停期间添加字幕。"
                return
            }
            let reference = isNetwork ? nil : SubtitleReference.manual(file)
            attach(SubtitleSource(file: file, reference: reference))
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
                         relative: String? = nil, mode: ResumeMode? = nil, fromPlaylist: Bool = false, mark: VideoMark? = nil) {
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
        let request = PendingMovie(file: file, movie: movie, fromPlaylist: fromPlaylist)
        let behavior = mode ?? library.mode
        if let mark {
            start(request, resume: false, mark: mark)
        } else if movie.resumeTime != nil && behavior == .ask {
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

    private func start(_ request: PendingMovie, resume: Bool, mark: VideoMark? = nil) {
        let carryTimer = request.fromPlaylist && playingList && sleepPlan != .endOfItem ? sleepPlan : nil
        close()
        if let carryTimer { setSleepPlan(carryTimer) }
        directory = nil
        video = request.file
        current = request.movie
        currentKey = request.movie.key
        marks = request.movie.marks ?? []
        playingList = request.fromPlaylist
        title = request.movie.name
        pendingSeek = mark?.time ?? (resume ? request.movie.resumeTime : nil)
        pendingSegment = mark?.endTime == nil ? nil : mark
        languageAttempts = 0
        nextLanguageCheck = .distantPast
        languageAudio = request.movie.audioID == nil && preferences.audioLanguage != .automatic
        languageSubtitle = request.movie.subtitleID == nil && request.movie.externalSubtitle == nil &&
            preferences.subtitleLanguage != .automatic
        restoreAudio = request.movie.audioID
        restoreSubtitle = request.movie.subtitleID
        restoring = true
        settings = request.movie.settings ?? library.defaults ?? PlaybackSettings()
        settings.text.customFamily = nil
        rate = request.movie.duration > 0 ? request.movie.rate : preferences.defaultRate
        current?.rate = rate
        restoreRate = rate != 1
        lastSave = .distantPast
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
        } catch { message = "音频会话启动失败，可能无法输出声音。" }
        state.phase = .loading
        resetDecoder()
        let url = request.file.url
        if decoderOptions.prefersNative(url: url, hdr: false) && mark == nil {
            nativePlayback(at: pendingSeek ?? 0, playing: true)
        } else {
            engine.configureDecoder(activeDecoder)
            engine.open(url, margin: settings.text.position.margin)
        }
        if url.isFileURL {
            metadataTask = Task { [weak self, file = request.file] in
                let metadata = await VideoMetadata.read(file.url)
                guard !Task.isCancelled, let self, self.video === file else { return }
                self.sourceMetadata = metadata
                if metadata?.isHDR == true, self.foreground, !self.triedNative, !self.retriedVLC,
                   self.systemSession == nil, self.state.phase == .loading || self.state.phase == .playing,
                   self.decoderOptions.prefersNative(url: url, hdr: true), mark == nil,
                   self.activeSubtitle == nil, self.secondCaption == nil, self.bitmap == nil, self.externalAudio.isEmpty,
                   !self.loadingSubtitle, !self.loop.enabled, !self.isScrubbing, !self.capturing, self.pending == nil,
                   self.current?.externalSubtitle == nil, !self.presentingNetwork, !self.showingNavigator {
                    self.nativePlayback(at: self.timelinePosition, playing: true)
                }
            }
        }
        if request.file.url.isFileURL {
            Cover.generate(for: request.movie.id, file: request.file)
            discoverSubtitles(request)
        }
    }

    private func applySettings(after old: PlaybackSettings?) {
        if (old?.picture ?? Picture()) != settings.picture { engine.setPicture(settings.picture) }
        if old?.equalizer != settings.equalizer { engine.setEqualizer(settings.equalizer) }
        if (old?.framing ?? Framing()) != settings.framing { engine.setFraming(settings.framing) }
        if old?.text != settings.text {
            if !engine.setTextStyle(settings.text), styleAvailable {
                styleAvailable = false
                message = "当前播放内核无法更改文字字幕样式。"
            }
        }
        if old?.subtitleDelay != settings.subtitleDelay { engine.setDelay(milliseconds: settings.subtitleDelay) }
        if old?.audioDelay != settings.audioDelay { engine.setAudioDelay(milliseconds: settings.audioDelay) }
    }

    func saveDefaults() {
        library.defaults = settings.defaultsForOtherVideos
        library.defaults?.text.customFamily = nil
        save()
    }

    private func reopenForMargin() {
        guard video != nil else { return }
        let wasPaused = state.phase == .paused
        let position = pendingSeek ?? state.elapsed
        restart(at: position)
        pauseAfterSeek = wasPaused
    }

    private func restart(at position: Double) {
        guard let video else { return }
        videoRestartPending = false
        endedInSystem = false
        scrubTarget = nil
        scrubWasPlaying = nil
        pendingSeek = position > 0 ? position : nil
        pendingSegment = nil
        seekRequestedAt = nil
        pauseAfterSeek = false
        reloadAudio = pendingAudio?.file ?? externalAudio[state.audioID] ?? reloadAudio
        pendingAudio = nil
        loadingAudio = false
        externalAudio = [:]
        restoreAudio = reloadAudio == nil ? current?.audioID : nil
        languageAttempts = 0
        nextLanguageCheck = .distantPast
        languageAudio = reloadAudio == nil && restoreAudio == nil && preferences.audioLanguage != .automatic
        languageSubtitle = bitmap == nil && current?.subtitleID == nil && current?.externalSubtitle == nil &&
            preferences.subtitleLanguage != .automatic
        queuedSubtitle = converting ?? pendingSubtitle?.source ?? queuedSubtitle ?? activeSubtitle
        captionTask?.cancel()
        converting = nil
        pendingSubtitle = nil
        loadingSubtitle = false
        externalTracks = [:]
        restoreSubtitle = bitmap != nil ? -1 : (queuedSubtitle == nil ? current?.subtitleID : nil)
        restoreRate = rate != 1
        restoring = true
        state = PlaybackState(phase: .loading)
        engine.configureDecoder(activeDecoder)
        engine.open(video.url, margin: settings.text.position.margin)
    }

    func markA() {
        guard state.canSeek else { return }
        loop.markStart(state.elapsed)
        loopSeekAt = nil
    }

    func markB() {
        guard state.canSeek else { return }
        guard loop.markEnd(state.elapsed) else {
            message = "请先设 A 点，再选择至少 1 秒之后的位置作为 B 点。"
            return
        }
        setLoop(true)
    }

    func setLoop(_ enabled: Bool) {
        loop.enabled = enabled && loop.complete
        loopSeekAt = nil
        if loop.enabled, let a = loop.a {
            if sleepPlan == .endOfItem { setSleepPlan(nil) }
            seek(a)
            loopSeekAt = Date()
        }
    }

    func clearLoop() { loop = LoopRange(); loopSeekAt = nil }

    private func repeatIfNeeded(_ next: PlaybackState) -> Bool {
        guard loop.enabled, pendingSeek == nil else { return false }
        if let jump = loopSeekAt {
            if let a = loop.a, let b = loop.b, next.elapsed >= a - 0.35, next.elapsed < b {
                loopSeekAt = nil
            } else if Date().timeIntervalSince(jump) < 1.2 && next.phase != .ended { return true }
        }
        guard let target = loop.restartTime(next) else { return false }
        if next.phase == .ended { restart(at: target) }
        else { engine.seek(seconds: target) }
        loopSeekAt = Date()
        return true
    }

    func capture() {
        guard !isNetwork, !capturing, frame == nil, state.phase == .playing || state.phase == .paused else { return }
        let url = CapturedFrame.destination()
        let time = state.elapsed
        guard let video else { return }
        capturing = true
        captureTask = Task { [weak self, engine, video] in
            defer { withExtendedLifetime(video) {} }
            let ok = await engine.capture(to: url, at: time)
            let result = ok ? CapturedFrame.read(url, time: time) : nil
            guard !Task.isCancelled, let self else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            self.capturing = false
            if let result { self.frame = result }
            else {
                try? FileManager.default.removeItem(at: url)
                self.message = "无法解码该视频帧，请在画面显示后重试或更换时间点。"
            }
        }
    }

    func refresh(allowAdvance: Bool = true) {
        guard video != nil, !endedInSystem, scrubWasPlaying == nil else { return }
        if let systemSession {
            recordSystemProgress(systemSession)
            return
        }
        var next = engine.snapshot()
        // Some files keep playing audio after video decoder initialization fails.
        // Only retry once, on local inputs known to have a video track.
        if allowAdvance && next.phase == .playing && !isNetwork && next.videoSize == .zero &&
            lastVideoSize == .zero && next.elapsed > 5 && !retriedVLC && decoderOptions.fallback &&
            activeDecoder != .software && !listeningInBackground && pendingSeek == nil &&
            engine.mediaProbe().tracks.contains(where: { $0.kind == .video }) && recoverDecoder() { return }
        if next.phase == .failed && allowAdvance && recoverDecoder() { return }
        if next.phase == .playing || next.phase == .paused { lastVLCPosition = next.elapsed }
        if next.canSeek && next.duration > 0 { seekableDuration = next.duration }
        if next.videoSize != .zero { lastVideoSize = next.videoSize }
        if next.phase == .ended {
            // VLC may clear duration, position and seekability on teardown.
            // Preserve the last usable timeline until this video is closed.
            if next.duration <= 0 { next.duration = max(state.duration, seekableDuration) }
            if next.duration > 0 { next.elapsed = next.duration }
            if next.videoSize == .zero { next.videoSize = lastVideoSize }
            if next.chapters.isEmpty { next.chapters = state.chapters }
            if next.audio.isEmpty {
                next.audio = state.audio
                next.audioID = state.audioID
            }
            if next.subtitles.isEmpty {
                next.subtitles = state.subtitles
                next.subtitleID = state.subtitleID
            }
        }
        if let target = scrubTarget, let deadline = scrubDeadline,
           abs(next.elapsed - target) < 0.45 || .now >= deadline || next.phase == .ended || next.phase == .failed {
            scrubTarget = nil
            scrubDeadline = nil
        }
        let changed = state.phase != next.phase
        if next != state { state = next }
        if allowAdvance && foreground && repeatIfNeeded(next) { return }
        if next.phase == .playing || next.phase == .paused {
            if restoring {
                restoring = false
                applySettings(after: nil)
            }
            if restoreRate { engine.setRate(rate); restoreRate = false }
            updateSubtitles(next)
            updateAudio(next)
            applyLanguagePreferences(next)
            if let id = restoreAudio, next.audio.contains(where: { $0.id == id }) { selectAudio(id) }
            if let id = restoreSubtitle, !next.subtitles.isEmpty,
               id == -1 || next.subtitles.contains(where: { $0.id == id }) {
                if bitmap != nil { restoreSubtitle = nil; engine.selectSubtitle(-1) }
                else { selectSubtitle(id) }
            }
            if let target = pendingSeek {
                if next.canSeek && target < next.duration {
                    if seekRequestedAt == nil {
                        engine.seek(seconds: target)
                        seekRequestedAt = Date()
                        return
                    }
                    if abs(next.elapsed - target) < min(3, max(0.4, target / 2)) {
                        pendingSeek = nil
                        seekRequestedAt = nil
                        if let mark = pendingSegment, let end = mark.endTime {
                            pendingSegment = nil
                            if mark.isValid(duration: next.duration) {
                                loop.markStart(mark.time)
                                loop.markEnd(end)
                                loopSeekAt = Date()
                            } else { message = "视频时长已变化，已跳到起点并停用片段循环。" }
                        }
                    }
                }
                if pendingSeek != nil {
                    if next.elapsed > 5 || (seekRequestedAt?.timeIntervalSinceNow ?? 0) < -5 {
                        pendingSeek = nil
                        seekRequestedAt = nil
                        pendingSegment = nil
                        message = "无法跳转到指定时间，将从当前位置播放。"
                    } else { return }
                }
            }
            if pauseAfterSeek && pendingSeek == nil {
                pauseAfterSeek = false
                if next.phase == .playing { engine.pause() }
            }
        }
        if !foreground && !listeningInBackground && next.phase == .playing { engine.pause() }
        if (changed && (next.phase == .paused || next.phase == .ended)) ||
            (next.phase == .playing && Date().timeIntervalSince(lastSave) >= 5) { checkpoint() }
        if changed && next.phase == .ended {
            if sleepPlan == .endOfItem { setSleepPlan(nil) }
            else if allowAdvance { advance() }
        }
    }

    func stepForward() {
        guard systemSession == nil, foreground, state.phase == .paused, state.videoSize != .zero,
              pendingSeek == nil else { return }
        if loop.enabled { setLoop(false) }
        engine.stepForward()
    }

    func audioName(_ track: Track) -> String {
        externalAudio[track.id]?.url.lastPathComponent ?? track.name
    }

    private func attachAudio(_ file: OpenFile) {
        guard systemSession == nil, state.phase == .playing || state.phase == .paused,
              !loadingAudio else { message = "请在播放或暂停时添加音轨，并等待上一条音轨加载完成。"; return }
        if let id = externalAudio.first(where: { $0.value.url == file.url })?.key {
            selectAudio(id)
            return
        }
        guard engine.attachAudio(file.url) else { message = "音轨加载失败，请检查文件格式。"; return }
        languageAudio = false
        restoreAudio = nil
        pendingAudio = (file, Set(state.audio.map(\.id)), Date().addingTimeInterval(8))
        loadingAudio = true
    }

    private func updateAudio(_ next: PlaybackState) {
        if let file = reloadAudio {
            reloadAudio = nil
            attachAudio(file)
            return
        }
        guard let pending = pendingAudio else { return }
        let added = next.audio.filter { !pending.ids.contains($0.id) }
        if let track = added.first(where: { $0.id == next.audioID }) ?? (added.count == 1 ? added.first : nil) {
            externalAudio[track.id] = pending.file
            selectAudio(track.id)
        } else if Date() > pending.deadline {
            pendingAudio = nil
            loadingAudio = false
            message = "未检测到新音轨，请恢复播放后重试，或更换音频文件。"
        }
    }

    private func applyLanguagePreferences(_ next: PlaybackState) {
        guard languageAudio || languageSubtitle, languageAttempts < 6, Date() >= nextLanguageCheck else { return }
        nextLanguageCheck = Date().addingTimeInterval(0.8)
        languageAttempts += 1
        let probe = engine.mediaProbe()
        if languageAudio, let id = preferences.audioLanguage.preferredID(in: probe, kind: .audio, available: next.audio) {
            languageAudio = false
            if id != next.audioID { engine.selectAudio(id) }
        }
        if languageSubtitle, !loadingSubtitle, !next.subtitles.isEmpty,
           let id = preferences.subtitleLanguage.preferredID(in: probe, kind: .subtitle, available: next.subtitles) {
            languageSubtitle = false
            if id != next.subtitleID { engine.selectSubtitle(id) }
        }
    }

    private func discoverSubtitles(_ request: PendingMovie) {
        let movie = request.movie
        let place = library.places.first { $0.id == movie.folderID }
        guard place != nil || movie.externalSubtitle != nil else { return }
        autoRestore = true
        discoveryTask = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) {
                SubtitleDiscovery.find(for: movie, video: request.file, place: place)
            }.value
            guard !Task.isCancelled, let self, self.video === request.file else { return }
            self.subtitleFolder = found.folder
            self.subtitleFiles = found.names
            guard self.autoRestore else { return }
            if movie.externalSubtitle != nil || self.preferences.autoSubtitles {
                self.queuedSubtitle = found.restored
            }
            if found.missing { self.message = "上次的外挂字幕无法访问，请重新加载字幕。视频可继续播放。" }
        }
    }

    func chooseSibling(_ name: String) {
        guard subtitleFiles.contains(name) else { return }
        let ref = SubtitleReference.sibling(name)
        guard let file = ref.resolve(in: subtitleFolder) else {
            message = "无法读取字幕，请确认文件已下载。"
            return
        }
        attach(SubtitleSource(file: file, reference: ref))
    }

    private func attach(_ source: SubtitleSource, reload: Bool = false) {
        guard !loadingSubtitle else { message = "正在加载上一份字幕，请稍后重试。"; return }
        autoRestore = false
        queuedSubtitle = nil
        if !reload, let existing = externalTracks.first(where: { $0.value.file.url == source.file.url }) {
            selectSubtitle(existing.key)
            return
        }
        let encoding = preferences.subtitleEncoding ?? .auto
        let ext = source.file.url.pathExtension.lowercased()
        let currentVideo = video
        converting = source
        loadingSubtitle = true
        captionTask = Task { [weak self] in
            do {
                if ext == "sup" {
                    let result = try await Task.detached(priority: .userInitiated) {
                        try BitmapSubtitle.read(source.file)
                    }.value
                    guard !Task.isCancelled, let self, self.video === currentVideo else { return }
                    self.selectSubtitle(-1)
                    self.bitmap = result
                    self.current?.externalSubtitle = source.reference
                    self.current?.subtitleID = nil
                    return
                }
                let prepared = try await Task.detached(priority: .userInitiated) { () throws -> SubtitleSource in
                    var prepared = source
                    if ext == "idx" || ext == "sub" {
                        let base = source.file.url.deletingPathExtension()
                        let other = source.companion ?? OpenFile(base.appendingPathExtension(ext == "idx" ? "sub" : "idx"),
                                                               parent: source.file.parent)
                        guard let pair = VobSubPair([source.file, other]) else { throw CocoaError(.fileReadNoSuchFile) }
                        prepared = SubtitleSource(file: pair.index,
                            reference: ext == "idx" ? source.reference : SubtitleReference.manual(pair.index),
                            companion: pair.data)
                    }
                    do { prepared.prepared = try PreparedCaption(prepared.file, encoding: encoding) }
                    catch SubtitleCue.Issue.tooLarge { prepared.prepared = nil } // VLC can stream larger text files.
                    catch where encoding == .auto { prepared.prepared = nil } // Preserve VLC's other charset support.
                    return prepared
                }.value
                guard !Task.isCancelled, let self, self.video === currentVideo else { return }
                self.converting = nil
                self.loadingSubtitle = false
                self.attachPrepared(prepared)
            } catch {
                guard !Task.isCancelled, let self, self.video === currentVideo else { return }
                self.converting = nil
                self.loadingSubtitle = false
                if ext == "idx" || ext == "sub" { self.message = "请同时选择同一文件夹内同名的 IDX 和 SUB 文件。" }
                else if ext == "sup" { self.message = "无法读取 PGS 字幕。请检查 SUP 格式和大小（最大 64 MB）。" }
                else { self.message = "无法按所选字符编码读取，请更换编码后重试。" }
            }
        }
    }

    private func attachPrepared(_ source: SubtitleSource) {
        guard engine.attachSubtitle(source.prepared?.file.url ?? source.file.url) else {
            message = "字幕加载失败，请检查文件内容和编码。"
            return
        }
        restoreSubtitle = nil
        loadingSubtitle = true
        pendingSubtitle = (source, Set(state.subtitles.map(\.id)), Date().addingTimeInterval(6))
    }

    private func updateSubtitles(_ next: PlaybackState) {
        if let source = queuedSubtitle {
            attach(source)
            return
        }
        guard let pending = pendingSubtitle else { return }
        // Commit a binding only after the engine actually reports the new track.
        let added = next.subtitles.filter { !pending.ids.contains($0.id) }
        if let track = added.first(where: { $0.id == next.subtitleID }) ?? (added.count == 1 ? added.first : nil) {
            pendingSubtitle = nil
            loadingSubtitle = false
            externalTracks[track.id] = pending.source
            selectSubtitle(track.id)
            if !isNetwork && pending.source.reference == nil {
                message = "字幕已加载，但无法保存文件授权，下次需要重新选择。"
            }
        } else if Date() >= pending.deadline {
            pendingSubtitle = nil
            loadingSubtitle = false
            message = "未检测到新字幕轨道，请检查字幕格式或恢复播放后重试。"
        }
    }

    func openSubtitleFiles(_ urls: [URL]) {
        if urls.count == 1, let url = urls.first { open(url, as: .subtitle); return }
        guard urls.count == 2, state.phase == .playing || state.phase == .paused,
              let pair = VobSubPair(urls.map { OpenFile($0) }) else {
            message = "请选一份字幕，或同时选择同名的 IDX 和 SUB。"
            return
        }
        attach(SubtitleSource(file: pair.index, reference: isNetwork ? nil : SubtitleReference.manual(pair.index),
                              companion: pair.data))
    }

    func changeEncoding(_ encoding: SubtitleEncoding) {
        var copy = preferences
        copy.subtitleEncoding = encoding
        setPreferences(copy)
        if let source = activeSubtitle, source.allowsSearch { attach(source, reload: true) }
    }

    func clearSecondary() {
        secondaryTask?.cancel()
        secondCaption = nil
        secondDelay = 0
    }

    private func loadSecondary(_ file: OpenFile) {
        guard let video, ImportKind.secondary.accepts(file.url), file.readable else {
            message = "第二字幕请选择 SRT、ASS、SSA 或 VTT 文字文件。"
            return
        }
        let encoding = preferences.subtitleEncoding ?? .auto
        secondaryTask?.cancel()
        secondaryTask = Task { [weak self] in
            do {
                let track = try await Task.detached(priority: .userInitiated) {
                    let (text, label) = try encoding.read(file)
                    return SecondaryCaption(name: file.url.lastPathComponent, encoding: label,
                        cues: try SubtitleCue.parse(text, ext: file.url.pathExtension))
                }.value
                guard !Task.isCancelled, self?.video === video else { return }
                self?.secondCaption = track
                self?.secondDelay = 0
            } catch { if !Task.isCancelled { self?.message = error.localizedDescription } }
        }
    }

    func loadEmbeddedFonts() { loadFont(nil) }
    private func loadFont(_ file: OpenFile?) {
        guard let video else { return }
        if let file, !ImportKind.font.accepts(file.url) { message = "请选择 TTF 或 OTF 字体。"; return }
        guard file != nil || (video.url.isFileURL && video.url.pathExtension.lowercased() == "mkv") else {
            message = "仅支持从本地 MKV 读取字体附件。"
            return
        }
        fontTask?.cancel()
        fontTask = Task { [weak self] in
            let data = await Task.detached(priority: .utility) { () -> [Data] in
                if let file {
                    guard let handle = try? FileHandle(forReadingFrom: file.url) else { return [] }
                    defer { try? handle.close() }
                    return (try? handle.read(upToCount: 16 * 1024 * 1024 + 1)).map { [$0] } ?? []
                }
                return MatroskaInfo(VideoMetadata.prefix(video.url)).fontData()
            }.value
            guard !Task.isCancelled, let self, self.video === video else { return }
            let added = data.prefix(max(0, 24 - self.captionFonts.count)).compactMap(CaptionFont.init)
            if added.isEmpty { self.message = "未找到可注册的新字体。请检查格式、重复字体或附件位置。"; return }
            self.captionFonts += added
            if file != nil { self.settings.text.customFamily = added.first?.name }
        }
    }

    func clearFonts() {
        fontTask?.cancel()
        settings.text.customFamily = nil
        captionFonts = []
    }

    func showTranscript() {
        guard let source = activeSubtitle else { return }
        resumeAfterTranscript = state.phase == .playing ? currentKey : nil
        if resumeAfterTranscript != nil { pause() }
        transcript = source
    }

    func endTranscript() {
        defer { resumeAfterTranscript = nil }
        guard let key = resumeAfterTranscript, key == currentKey, foreground, state.phase == .paused else { return }
        resumePlayback()
    }

    func checkpoint() {
        guard !isNetwork, var movie = current, pendingSeek == nil, state.duration > 0 || movie.duration > 0,
              state.phase == .playing || state.phase == .paused || state.phase == .ended else { return }
        movie.settings = settings
        movie.settings?.text.customFamily = nil
        if let old = library.movies.first(where: { $0.id == movie.id }), old.key != movie.key {
            library.relocate(old.key, to: movie)
        }
        if playingList, listIndex != nil, playlist.lastPlayedKey != movie.key {
            library.playlist?.lastPlayedKey = movie.key
        }
        movie.record(state)
        movie.lastPlayed = Date()
        current = movie
        library.put(movie)
        lastSave = Date()
        save()
    }

    func selectAudio(_ id: Int32) {
        pendingAudio = nil
        loadingAudio = false
        languageAudio = false
        restoreAudio = nil
        // ID values assigned to external files are valid only for this VLC session.
        if externalAudio[id] == nil { current?.audioID = id }
        engine.selectAudio(id)
        if settings.audioDelay != 0 { engine.setAudioDelay(milliseconds: settings.audioDelay) }
    }

    func selectSubtitle(_ id: Int32) {
        captionTask?.cancel()
        converting = nil
        bitmap = nil
        languageSubtitle = false
        restoreSubtitle = nil
        autoRestore = false
        queuedSubtitle = nil
        pendingSubtitle = nil
        loadingSubtitle = false
        let source = externalTracks[id]
        current?.externalSubtitle = source?.reference
        current?.subtitleID = source == nil ? id : nil
        engine.selectSubtitle(id)
        if settings.subtitleDelay != 0 { engine.setDelay(milliseconds: settings.subtitleDelay) }
    }

    func setRate(_ value: Float) {
        rate = value
        current?.rate = value
        engine.setRate(value)
    }

    func seek(_ seconds: Double) {
        guard seconds.isFinite else { return }
        scrubTarget = nil
        scrubDeadline = nil
        if loop.enabled, let a = loop.a, let b = loop.b, seconds < a || seconds >= b { setLoop(false) }
        if state.phase == .ended {
            guard canScrub, seconds < timelineDuration else { return }
            restart(at: max(0, seconds))
            return
        }
        pendingSeek = nil
        pendingSegment = nil
        seekRequestedAt = nil
        engine.seek(seconds: seconds)
    }

    func pause() {
        guard video != nil else { return }
        if state.phase == .playing || state.phase == .loading { engine.pause() }
        refresh()
        checkpoint()
    }

    private func resumePlayback() {
        if videoRestartPending { restart(at: timelinePosition) }
        else { engine.play() }
    }

    func toggle() {
        switch state.phase {
        case .playing: pause()
        case .paused: resumePlayback()
        case .ended, .failed:
            restart(at: loop.enabled ? (loop.a ?? 0) : 0)
        default: break
        }
    }

    func close() {
        openGeneration += 1
        busy = false
        guard video != nil else { return }
        setSleepPlan(nil)
        scrubWasPlaying = nil
        if let systemSession {
            recordSystemProgress(systemSession, force: true)
            systemSession.stop()
            self.systemSession = nil
            presentingSystemPlayer = false
        } else { refresh(allowAdvance: false) }
        checkpoint()
        engine.close()
        metadataTask?.cancel()
        metadataTask = nil
        sourceMetadata = nil
        video = nil
        videoRestartPending = false
        listeningInBackground = false
        reloadAudio = nil
        pendingAudio = nil
        externalAudio = [:]
        loadingAudio = false
        seekableDuration = 0
        lastVideoSize = .zero
        scrubTarget = nil
        scrubDeadline = nil
        endedInSystem = false
        current = nil
        playingList = false
        currentKey = nil
        marks = []
        discoveryTask?.cancel()
        discoveryTask = nil
        autoRestore = false
        queuedSubtitle = nil
        captionTask?.cancel()
        captionTask = nil
        converting = nil
        bitmap = nil
        clearSecondary()
        fontTask?.cancel()
        captionFonts = []
        subtitleFolder = nil
        subtitleFiles = []
        loadingSubtitle = false
        externalTracks = [:]
        transcript = nil
        resumeAfterTranscript = nil
        showingNavigator = false
        resumeAfterNavigator = nil
        pendingSegment = nil
        pendingSeek = nil
        seekRequestedAt = nil
        pendingSubtitle = nil
        captureTask?.cancel()
        captureTask = nil
        capturing = false
        clearLoop()
        restoring = false
        pauseAfterSeek = false
        settings = PlaybackSettings()
        title = ""
        state = PlaybackState()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
