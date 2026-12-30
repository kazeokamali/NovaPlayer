import SwiftUI
import UniformTypeIdentifiers

struct PlayerView: View {
    @StateObject private var model = PlayerModel(engine: VLCEngine())
    @Environment(\.scenePhase) private var scenePhase
    @State private var importing = false
    @State private var kind = ImportKind.video
    @State private var showControls = true
    @State private var panel: PanelPage?
    @State private var remember = false
    @State private var locked = false
    @State private var unlockVisible = false
    @State private var unlockTimer: Task<Void, Never>?
    @State private var scrub: Double?

    private var state: PlaybackState { model.state }
    private var active: Bool { state.phase != .idle }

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
            .ignoresSafeArea().contentShape(Rectangle())
            .onTapGesture {
                if locked { revealUnlock() }
                else { withAnimation { showControls.toggle() } }
            }
            if !active {
                LibraryView(model: model, choose: choose)
            } else {
                if locked {
                    if unlockVisible { unlockButton }
                } else if panel == nil && (showControls || state.phase != .playing) {
                    controls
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
                if panel != nil { ControlPanel(model: model, page: $panel, choose: choose) }
            }
            if model.busy {
                Color.black.opacity(0.28).ignoresSafeArea()
                ProgressView("正在访问文件…").padding().background(.regularMaterial, in: .capsule)
            }
            if let request = model.pending { resumeCard(request.movie) }
        }
        .onChange(of: active) { _, _ in
            locked = false
            showControls = true
            scrub = nil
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
            if phase == .failed || phase == .ended || phase == .paused { unlock() }
        }
        .onChange(of: model.currentKey) { _, _ in
            scrub = nil
            panel = nil
        }
        .task(id: active) {
            guard active else { return }
            while !Task.isCancelled {
                model.refresh()
                try? await Task.sleep(for: .milliseconds(model.loop.enabled ? 80 : 250))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.setForeground(false); unlock() }
            if phase == .active { model.setForeground(true) }
            UIApplication.shared.isIdleTimerDisabled = phase == .active && state.phase == .playing
        }
        .onDisappear {
            unlockTimer?.cancel()
            UIApplication.shared.isIdleTimerDisabled = false
            model.close()
        }
        // Some providers expose MKV and ASS only as generic data. Validate the extension on return.
        .fileImporter(isPresented: $importing, allowedContentTypes: kind == .folder ? [.folder] : [.data],
                      allowsMultipleSelection: kind == .enqueue) { result in
            switch result {
            case .success(let urls):
                if kind == .enqueue { model.enqueueFiles(urls); return }
                guard let url = urls.first else { return }
                scrub = nil
                showControls = true
                model.open(url, as: kind)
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

    private func revealUnlock() {
        unlockTimer?.cancel()
        unlockVisible = true
        unlockTimer = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { unlockVisible = false }
        }
    }

    private func unlock() {
        guard locked else { return }
        locked = false
        unlockTimer?.cancel()
        unlockVisible = false
        showControls = true
    }

    private var unlockButton: some View {
        Button(action: unlock) {
            Label("解除锁定", systemImage: "lock.open.fill")
                .font(.subheadline.bold()).padding(.horizontal, 18).frame(height: 48)
                .background(.regularMaterial, in: .capsule)
        }.foregroundStyle(.white)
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
                Button { scrub = nil; model.close() } label: { icon("xmark", "关闭视频") }
                Text(model.title).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button {
                    locked = true
                    revealUnlock()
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
                Button { panel = .sound } label: { icon("slider.horizontal.3", "控制窗口") }
                Button { panel = .main } label: { icon("ellipsis.circle", "主菜单") }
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
                HStack {
                    Button { model.showNavigator() } label: {
                        Text(PlaybackState.clock(scrub ?? state.elapsed)).frame(minHeight: 36)
                    }.disabled(!model.canNavigate).accessibilityLabel("时间定位，当前 " + PlaybackState.clock(state.elapsed))
                    Slider(value: Binding(
                        get: { min(scrub ?? state.elapsed, max(1, state.duration)) },
                        set: { scrub = $0 }
                    ), in: 0...max(1, state.duration)) { editing in
                        if !editing, let position = scrub {
                            model.seek(position)
                            scrub = nil
                        }
                    }
                    .disabled(!state.canSeek).accessibilityLabel("播放位置")
                    .overlay(alignment: .top) {
                        if let scrub, !model.isNetwork {
                            TimePreview(model: model, time: min(scrub, max(0, state.duration - 0.05)))
                                .frame(width: 160, height: 90).offset(y: -94)
                                .allowsHitTesting(false)
                        }
                    }
                    Text(model.isNetwork && state.duration <= 0 ? "网络流" : PlaybackState.clock(state.duration))
                }.font(.caption.monospacedDigit())
                HStack(spacing: 0) {
                    Button { model.toggle() } label: {
                        switch state.phase {
                        case .playing: icon("pause.fill", "暂停")
                        case .ended, .failed: icon("arrow.counterclockwise", "重新播放")
                        default: icon("play.fill", "播放")
                        }
                    }.disabled(state.phase == .loading)
                    Button { model.skip(forward: false) } label: {
                        icon("gobackward.\(model.skipSeconds)", "后退 \(model.skipSeconds) 秒")
                    }.disabled(!state.canSeek)
                    Button { model.skip(forward: true) } label: {
                        icon("goforward.\(model.skipSeconds)", "前进 \(model.skipSeconds) 秒")
                    }.disabled(!state.canSeek)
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
            ForEach(state.audio) { track in
                Button { model.selectAudio(track.id) } label: {
                    if track.id == state.audioID { Label(track.name, systemImage: "checkmark") }
                    else { Text(track.name) }
                }
            }
        } label: { icon("waveform", "选择音轨") }
        .disabled(state.audio.isEmpty)
    }

    private var subtitleMenu: some View {
        Menu {
            Button { panel = .subtitle } label: { Label("字幕同步与样式", systemImage: "timer") }
            Button { choose(.subtitle) } label: { Label("加载外挂字幕", systemImage: "plus") }
            SubtitleActions(model: model)
            if model.isSample {
                Menu("试用外挂字幕") {
                    ForEach(["srt", "ass"], id: \.self) { ext in
                        Button(ext.uppercased()) {
                            if let url = Bundle.main.url(forResource: "External", withExtension: ext) {
                                model.open(url, as: .subtitle)
                            }
                        }
                    }
                }
            }
            Divider()
            Button { model.selectSubtitle(-1) } label: {
                if state.subtitleID < 0 { Label("关闭字幕", systemImage: "checkmark") }
                else { Text("关闭字幕") }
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

private struct Surface: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
