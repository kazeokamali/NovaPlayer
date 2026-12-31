import SwiftUI
import UniformTypeIdentifiers

struct PlayerView: View {
    @StateObject private var model: PlayerModel

    init() {
        var storage = MediaLibrary.storageURL
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-NovaPlaybackUITest") {
            storage = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        }
        #endif
        _model = StateObject(wrappedValue: PlayerModel(engine: VLCEngine(), storage: storage))
    }
    @Environment(\.scenePhase) private var scenePhase
    @State private var importing = false
    @State private var kind = ImportKind.video
    @State private var showControls = true
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var lastTouch = 0
    @State private var panel: PanelPage?
    @State private var remember = false
    @State private var showInfoOverlay = false
    @State private var report = MediaReport()
    @State private var controlLock = ControlLock.unlocked
    private var locked: Bool { controlLock != .unlocked }

    private var state: PlaybackState { model.state }
    private var active: Bool { state.phase != .idle }

    private var controlsVisible: Bool { showControls || (state.phase != .playing && state.phase != .paused) }
    private var hideToken: Int? {
        guard showControls, !voiceOver, !locked, scenePhase == .active, state.phase == .playing,
              panel == nil, !importing, !model.isScrubbing, model.preferences.controlTimeout > 0,
              !model.busy, !model.capturing, model.frame == nil, model.message == nil,
              model.pending == nil, model.systemSession == nil else { return nil }
        return lastTouch
    }

    private var inspectionKey: String? {
        guard scenePhase == .active, !locked, model.systemSession == nil, !importing,
              !model.presentingNetwork, !model.showingNavigator, model.transcript == nil,
              model.frame == nil, model.pending == nil, !model.busy else { return nil }
        if panel == .info { return model.currentKey }
        guard showInfoOverlay, panel == nil, state.phase == .playing || state.phase == .paused else { return nil }
        return model.currentKey
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { geo in
                let framing = model.settings.framing
                let swapped = framing.turns % 2 != 0
                Surface(view: model.engine.surface)
                    .frame(width: swapped ? geo.size.height : geo.size.width,
                           height: swapped ? geo.size.width : geo.size.height)
                    .rotationEffect(.degrees(Double(framing.turns * 90)))
                    .scaleEffect(x: framing.mirror ? -1 : 1, y: 1)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            if !active {
                LibraryView(model: model, choose: choose)
            } else {
                // Keep input independent of VLC's changing UIKit drawable. Controls,
                // the lock and panels are separate siblings above this hit area.
                if !locked && panel == nil {
                    Button {
                        lastTouch &+= 1
                        if state.phase == .playing || state.phase == .paused { showControls.toggle() }
                        else { showControls = true }
                    } label: {
                        Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("player.surface")
                    .accessibilityLabel(controlsVisible ? "隐藏播放控件" : "显示播放控件")
                }
                CaptionOverlay(model: model, controls: controlsVisible && !locked)
                    .allowsHitTesting(false)
                if panel == nil, showInfoOverlay, inspectionKey != nil {
                    MediaOverlay(model: model, report: report, compact: controlsVisible)
                        .allowsHitTesting(false)
                }
                if locked {
                    Color.clear.ignoresSafeArea().contentShape(Rectangle())
                        .onTapGesture { controlLock.tapVideo() }
                        .accessibilityElement()
                        .accessibilityLabel("播放控件已锁定")
                        .accessibilityHint("轻点两下解除锁定")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { unlock() }
                    if controlLock == .revealed { unlockButton }
                } else if panel == nil && controlsVisible {
                    controls
                }
                if model.videoRestartPending && panel == nil {
                    Button { model.toggle() } label: {
                        Label("继续播放并恢复画面", systemImage: "play.fill")
                            .padding().background(.regularMaterial, in: .capsule)
                    }
                }
                if state.phase == .loading {
                    ProgressView("正在打开视频…").padding().background(.ultraThinMaterial, in: .capsule)
                }
                if state.phase == .failed {
                    VStack(spacing: 10) {
                        Text(model.isNetwork ? "无法播放网络视频，请检查连接和媒体地址。" : "无法播放，请检查格式和文件访问权限。")
                        if model.isNetwork {
                            HStack {
                                Button("重试") { model.toggle() }
                                Button("其他地址") { model.showNetwork() }
                            }.buttonStyle(.bordered)
                        }
                    }.padding().background(.regularMaterial, in: .rect(cornerRadius: 16))
                }
                if panel != nil {
                    ControlPanel(model: model, page: $panel, choose: choose, report: report,
                                 showInfoOverlay: $showInfoOverlay)
                }
            }
            if model.busy {
                Color.black.opacity(0.28).ignoresSafeArea()
                ProgressView("正在访问文件…").padding().background(.regularMaterial, in: .capsule)
            }
            if let request = model.pending { resumeCard(request.movie) }
        }
        .modifier(AudioLifecycle(model: model))
        #if DEBUG && targetEnvironment(simulator)
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-NovaPlaybackUITest"), !active,
               let url = Bundle.main.url(forResource: "Tracks", withExtension: "mkv") {
                // Keep the short fixture playing while XCUITest inspects the view hierarchy.
                model.setPreferences(PlayerPreferences(controlTimeout: 6, defaultRate: 0.5))
                model.open(url, as: .video)
            }
        }
        #endif
        .onOpenURL { url in
            guard !importing else { return }
            panel = nil
            showControls = true
            unlock()
            model.openDocument(url)
        }
        .task(id: hideToken) {
            guard let token = hideToken else { return }
            do { try await Task.sleep(for: .seconds(model.preferences.controlTimeout)) } catch { return }
            guard !Task.isCancelled, token == hideToken, !model.isScrubbing else { return }
            withAnimation(.easeOut(duration: 0.2)) { showControls = false }
        }
        .task(id: inspectionKey) {
            guard let key = inspectionKey else { report = MediaReport(); return }
            var meter = FrameRateMeter()
            while !Task.isCancelled && model.currentKey == key {
                let probe = model.engine.mediaProbe()
                let fps = meter.sample(state.phase == .playing ? probe.stats?.displayedPictures : nil,
                                       at: ProcessInfo.processInfo.systemUptime)
                report = MediaReport(probe: probe, device: DeviceMetrics.read(), displayedFPS: fps)
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        .onChange(of: showInfoOverlay) { _, enabled in
            if enabled && state.phase == .playing { showControls = false }
        }
        .task(id: controlLock) {
            guard controlLock == .revealed else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            if !Task.isCancelled { controlLock.hide() }
        }
        .onChange(of: active) { _, _ in
            controlLock = .unlocked
            showControls = true
            panel = nil
        }
        .sheet(isPresented: $model.showingNavigator, onDismiss: model.endNavigation) {
            TimeNavigator(model: model)
        }
        .sheet(isPresented: $model.presentingNetwork, onDismiss: model.dismissNetwork) {
            NetworkView(model: model)
        }
        .sheet(isPresented: $model.presentingSystemPlayer, onDismiss: model.finishSystemPlayback) {
            if let session = model.systemSession { SystemPlaybackView(session: session, model: model) }
        }
        .sheet(item: $model.transcript, onDismiss: model.endTranscript) { source in
            TranscriptView(source: source, position: state.elapsed, delay: model.settings.subtitleDelay,
                           duration: state.duration, canSeek: state.canSeek, jump: model.jump)
        }
        .sheet(item: $model.frame) { frame in
            CapturePreview(frame: frame)
                .onDisappear { try? FileManager.default.removeItem(at: frame.url) }
        }
        .statusBarHidden(active && (locked || !showControls) && state.phase == .playing)
        .onChange(of: state.phase) { _, phase in
            UIApplication.shared.isIdleTimerDisabled = phase == .playing && scenePhase == .active
            if phase == .failed || phase == .ended || phase == .paused {
                unlock()
                showControls = true
            }
        }
        .onChange(of: model.currentKey) { _, _ in
            showInfoOverlay = false
            showControls = true
            lastTouch &+= 1
            unlock()
            panel = nil
        }
        .task(id: active) {
            guard active else { return }
            while !Task.isCancelled {
                model.refresh()
                let precise = model.loop.enabled || model.secondCaption != nil || model.bitmap != nil
                try? await Task.sleep(for: .milliseconds(precise ? 80 : 250))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.setForeground(false); unlock() }
            if phase == .active { model.setForeground(true) }
            UIApplication.shared.isIdleTimerDisabled = phase == .active && state.phase == .playing
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            model.close()
        }
        // Some providers expose MKV and ASS only as generic data. Validate the extension on return.
        .fileImporter(isPresented: $importing, allowedContentTypes: kind == .folder ? [.folder] : [.data],
                      allowsMultipleSelection: kind == .enqueue || kind == .subtitle) { result in
            switch result {
            case .success(let urls):
                if kind == .enqueue { model.enqueueFiles(urls); return }
                guard let url = urls.first else { return }
                showControls = true
                if kind == .subtitle { model.openSubtitleFiles(urls) }
                else { model.open(url, as: kind) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { model.message = error.localizedDescription }
            }
        }
        .alert("找不到原视频", isPresented: Binding(
            get: { model.missing != nil }, set: { if !$0 { model.missing = nil } }
        ), presenting: model.missing) { movie in
            Button("重新定位文件") { choose(.relocate(movie.id)) }
            Button("取消", role: .cancel) {}
        } message: { movie in
            Text("记录和进度已保留。请连接存储设备、下载云端文件或重新选择「\(movie.name)」。")
        }
        .alert("NovaPlayer", isPresented: Binding(
            get: { model.message != nil }, set: { if !$0 { model.message = nil } }
        )) { Button("好", role: .cancel) {} } message: { Text(model.message ?? "") }
    }

    private func unlock() {
        guard locked else { return }
        controlLock = .unlocked
        showControls = true
    }

    private var unlockButton: some View {
        Button(action: unlock) {
            Image(systemName: "lock.fill")
                .font(.title3.weight(.semibold)).frame(width: 48, height: 48)
                .background(.black.opacity(0.65), in: .circle)
                .overlay(Circle().stroke(.white.opacity(0.35)))
        }.foregroundStyle(.white).accessibilityLabel("解除锁定")
            .padding(.trailing, 18)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func choose(_ type: ImportKind) {
        if state.phase == .playing { model.pause() }
        kind = type
        importing = true
    }

    private func resumeCard(_ movie: Movie) -> some View {
        ZStack {
            Color.black.opacity(0.65).ignoresSafeArea().onTapGesture { model.pending = nil }
            ViewThatFits(in: .vertical) {
                resumeOptions(movie)
                ScrollView { resumeOptions(movie) }
            }
            .padding(20).frame(maxWidth: 360)
            .background(.regularMaterial, in: .rect(cornerRadius: 22)).padding(12)
        }.onAppear { remember = false }
    }

    private func resumeOptions(_ movie: Movie) -> some View {
        VStack(spacing: 14) {
            HStack {
                Text(movie.name).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button { model.pending = nil } label: { icon("xmark", "取消") }
            }
            ProgressView(value: min(1, movie.elapsed / max(1, movie.duration)))
            Button { model.decide(resume: true, remember: remember) } label: {
                Label("从 \(PlaybackState.clock(movie.elapsed)) 继续播放", systemImage: "play.fill")
                    .frame(maxWidth: .infinity, minHeight: 32)
            }.buttonStyle(.borderedProminent).foregroundStyle(.black)
            Button { model.decide(resume: false, remember: remember) } label: {
                Text("从头开始").frame(maxWidth: .infinity, minHeight: 32)
            }.buttonStyle(.bordered)
            Toggle("记住选择，应用于所有视频", isOn: $remember).font(.footnote)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Button { model.close() } label: { icon("xmark", "关闭视频") }
                    .accessibilityIdentifier("player.close")
                Button { panel = .info } label: {
                    HStack(spacing: 6) {
                        Text(model.title).font(.headline).lineLimit(1).truncationMode(.middle)
                        Image(systemName: showInfoOverlay ? "info.circle.fill" : "info.circle")
                            .foregroundStyle(showInfoOverlay ? Color.mint : Color.white)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel("媒体信息，\(model.title)").accessibilityIdentifier("player.info")
                Spacer(minLength: 0)
                Button {
                    controlLock = .hidden
                } label: { icon("lock.open", "锁定播放控件") }
                    .disabled(state.phase != .playing)
                if model.isNetwork {
                    Button { model.beginSystemPlayback(.airPlay) } label: { icon("airplayvideo", "投屏") }
                        .disabled(state.phase != .playing && state.phase != .paused)
                } else {
                    Button { model.capture() } label: {
                        if model.capturing { ProgressView().frame(width: 44, height: 44) }
                        else { icon("camera", "视频截图") }
                    }.disabled(model.capturing || (state.phase != .playing && state.phase != .paused))
                }
                Button { panel = .video } label: { icon("slider.horizontal.3", "控制窗口") }
                Button { panel = .main } label: { icon("ellipsis.circle", "主菜单") }
                    .accessibilityIdentifier("player.menu")
            }
            .padding(.horizontal, 12).padding(.bottom, 14)
            .background(LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom))
            Spacer()
            VStack(spacing: 4) {
                if model.sleepPlan != nil {
                    SleepMenu(model: model, compact: true)
                        .font(.caption.bold()).padding(.horizontal, 10)
                        .background(.black.opacity(0.65), in: .capsule)
                }
                if model.loop.enabled {
                    Button("A–B 循环中 · 点击退出") { model.setLoop(false) }
                        .font(.caption.bold()).foregroundStyle(.mint).padding(6)
                        .background(.black.opacity(0.65), in: .capsule)
                }
                PlaybackTimeline(model: model)
                    .id(model.currentKey)
                    .zIndex(1)
                HStack(spacing: 0) {
                    Button { model.toggle() } label: {
                        switch state.phase {
                        case .playing: icon("pause.fill", "暂停")
                        case .ended, .failed: icon("arrow.counterclockwise", "重新播放")
                        default: icon("play.fill", "播放")
                        }
                    }.disabled(state.phase == .loading)
                    .accessibilityIdentifier("player.toggle")
                    .accessibilityValue(state.phase == .playing ? "正在播放" : (state.phase == .paused ? "已暂停" : ""))
                    Button { lastTouch &+= 1; model.skip(forward: false) } label: {
                        icon("gobackward.\(model.skipSeconds)", "后退 \(model.skipSeconds) 秒")
                    }.disabled(!model.canScrub)
                    Button { lastTouch &+= 1; model.skip(forward: true) } label: {
                        icon("goforward.\(model.skipSeconds)", "前进 \(model.skipSeconds) 秒")
                    }.disabled(!model.canScrub || state.phase == .ended)
                    Spacer(minLength: 0)
                    Button { panel = .playlist } label: { icon("list.bullet.rectangle", "播放列表") }
                    audioMenu
                    subtitleMenu
                    Button { panel = .points } label: { icon("bookmark", "章节与书签") }
                }
            }
            .padding(.horizontal, 6).padding(.top, 24).padding(.bottom, 6)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.88)], startPoint: .top, endPoint: .bottom))
        }
        .foregroundStyle(.white)
    }

    private func icon(_ symbol: String, _ title: String) -> some View {
        Image(systemName: symbol).font(.title3).frame(width: 44, height: 44)
            .contentShape(Rectangle()).accessibilityLabel(title)
    }

    private var audioMenu: some View {
        Menu {
            Button { choose(.audio) } label: { Label("加载外挂音轨", systemImage: "plus") }
                .disabled(model.loadingAudio)
            Button { panel = .sound } label: { Label("声音同步与均衡器", systemImage: "slider.horizontal.3") }
            Divider()
            ForEach(state.audio) { track in
                Button { model.selectAudio(track.id) } label: {
                    if track.id == state.audioID { Label(model.audioName(track), systemImage: "checkmark") }
                    else { Text(model.audioName(track)) }
                }
            }
        } label: { icon("waveform", "选择音轨") }
        .disabled(state.phase != .playing && state.phase != .paused)
    }

    private var subtitleMenu: some View {
        Menu {
            Button { panel = .subtitle } label: { Label("字幕同步与样式", systemImage: "timer") }
            Button { choose(.subtitle) } label: { Label("加载外挂字幕", systemImage: "plus") }
            Button { choose(.secondary) } label: { Label("加载第二字幕", systemImage: "text.bubble") }
            if model.secondCaption != nil { Button("关闭第二字幕") { model.clearSecondary() } }
            SubtitleActions(model: model)
            Divider()
            Button { model.selectSubtitle(-1) } label: {
                if state.subtitleID < 0 && model.bitmap == nil { Label("关闭主字幕", systemImage: "checkmark") }
                else { Text("关闭主字幕") }
            }
            ForEach(state.subtitles) { track in
                let name = model.externalTracks[track.id]?.name ?? track.name
                Button { model.selectSubtitle(track.id) } label: {
                    if track.id == state.subtitleID { Label(name, systemImage: "checkmark") }
                    else { Text(name) }
                }
            }
        } label: { icon("captions.bubble", "选择或加载字幕") }
        .disabled(state.phase != .playing && state.phase != .paused)
    }

}

enum ControlLock: Equatable {
    case unlocked, hidden, revealed

    mutating func tapVideo() {
        switch self {
        case .hidden: self = .revealed
        case .revealed: self = .hidden
        case .unlocked: break
        }
    }

    mutating func hide() {
        if self == .revealed { self = .hidden }
    }
}

// Map both the visible thumb and touches to the same inset track. Grabbing
// the edge of the thumb keeps its initial offset instead of jumping on contact.
struct TimelineScale {
    let width: CGFloat
    let duration: Double
    var inset: CGFloat { min(10, max(0, width / 2)) }
    var length: CGFloat { max(0, width - 2 * inset) }

    func x(at time: Double) -> CGFloat {
        guard duration > 0 else { return inset }
        return inset + CGFloat(min(1, max(0, time / duration))) * length
    }

    func time(at x: CGFloat, startingAt start: CGFloat, position: Double) -> Double {
        guard length > 0, duration > 0 else { return 0 }
        if x <= inset { return 0 }
        if x >= width - inset { return duration }
        let offset = start - self.x(at: position)
        let adjusted = x - (abs(offset) <= 11 ? offset : 0)
        return duration * Double(min(1, max(0, (adjusted - inset) / length)))
    }
}

private struct PlaybackTimeline: View {
    @ObservedObject var model: PlayerModel
    @Environment(\.scenePhase) private var scenePhase
    @GestureState private var touching = false
    @State private var target: Double?
    @State private var origin = 0.0

    private var duration: Double { model.timelineDuration }
    private var displayed: Double { target ?? model.timelinePosition }
    private var durationLabel: String {
        model.isNetwork && duration <= 0 ? "网络流" : PlaybackState.clock(duration)
    }

    var body: some View {
        HStack(spacing: 6) {
            Button { model.showNavigator() } label: {
                // Reserve the widest timestamp so the track never shifts at 1:00:00.
                Text(PlaybackState.clock(duration)).hidden()
                    .overlay(alignment: .leading) { Text(PlaybackState.clock(displayed)).fixedSize() }
                    .frame(minWidth: 44, minHeight: 44)
            }.disabled(!model.canNavigate)
                .accessibilityLabel("时间定位，当前 " + PlaybackState.clock(displayed))
            GeometryReader { geo in
                let scale = TimelineScale(width: geo.size.width, duration: duration)
                let x = scale.x(at: displayed)
                let height: CGFloat = target == nil ? 5 : 8
                let knob: CGFloat = target == nil ? 15 : 22
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.32))
                        .frame(width: scale.length, height: height).offset(x: scale.inset)
                    Capsule().fill(.mint)
                        .frame(width: max(0, x - scale.inset), height: height).offset(x: scale.inset)
                    if model.canScrub {
                        Circle().fill(.white).frame(width: knob, height: knob)
                            .shadow(color: .black.opacity(0.32), radius: 3, y: 1).offset(x: x - knob / 2)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
                .contentShape(Rectangle())
                .gesture(drag(scale))
                .overlay(alignment: .topLeading) {
                    if let target {
                        preview(at: target, x: x, width: geo.size.width)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: 48)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("播放位置")
            .accessibilityValue(PlaybackState.clock(displayed) + "，共 " + durationLabel)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: model.skip(forward: true)
                case .decrement: model.skip(forward: false)
                @unknown default: break
                }
            }
            .disabled(!model.canScrub)
            Text(durationLabel).fixedSize()
        }
        .font(.caption.monospacedDigit())
        .onChange(of: touching) { _, down in
            if !down && target != nil { cancel() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { target = nil }
        }
        .onDisappear { cancel() }
    }

    private func drag(_ scale: TimelineScale) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($touching) { _, down, _ in down = true }
            .onChanged { value in
                if target == nil {
                    guard model.beginScrub() else { return }
                    origin = model.timelinePosition
                }
                target = scale.time(at: value.location.x, startingAt: value.startLocation.x, position: origin)
            }
            .onEnded { value in
                guard target != nil else { return }
                let time = scale.time(at: value.location.x, startingAt: value.startLocation.x, position: origin)
                target = nil
                model.finishScrub(at: time)
            }
    }

    private func cancel() {
        guard target != nil else { return }
        target = nil
        model.finishScrub(at: nil)
    }

    @ViewBuilder private func preview(at target: Double, x: CGFloat, width: CGFloat) -> some View {
        let w = min(164, max(80, width))
        let left = min(max(0, x - w / 2), max(0, width - w))
        if model.isNetwork {
            Text(Timecode.format(target)).font(.caption.bold().monospacedDigit())
                .frame(width: w, height: 34).background(.black.opacity(0.8), in: .capsule)
                .offset(x: left, y: -36)
        } else {
            TimePreview(model: model, time: min(target, max(0, duration - 0.05)))
                .frame(width: w, height: w * 9 / 16)
                .offset(x: left, y: -w * 9 / 16 - 4)
        }
    }
}

private struct Surface: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView {
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
