import SwiftUI
import UniformTypeIdentifiers

struct PlayerView: View {
    @StateObject private var model = PlayerModel(engine: VLCEngine())
    @Environment(\.scenePhase) private var scenePhase
    @State private var importing = false
    @State private var kind = ImportKind.video
    @State private var showControls = true
    @State private var showDelay = false
    @State private var scrub: Double?

    private var state: PlaybackState { model.state }
    private var active: Bool { state.phase != .idle }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Surface(view: model.engine.surface)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { withAnimation { showControls.toggle() } }
            if !active {
                welcome
            } else {
                if showControls || state.phase != .playing {
                    controls
                }
                if state.phase == .loading {
                    ProgressView("正在打开视频…").padding().background(.ultraThinMaterial, in: .capsule)
                }
                if state.phase == .failed {
                    Text("无法播放，请检查格式和文件访问权限。")
                        .padding().background(.regularMaterial, in: .rect(cornerRadius: 16))
                }
            }
        }
        .statusBarHidden(active && !showControls && state.phase == .playing)
        .task(id: active) {
            guard active else { return }
            while !Task.isCancelled {
                model.refresh()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.engine.pause() }
        }
        .onDisappear { model.close() }
        // Some providers expose MKV and ASS only as generic data. Validate the extension on return.
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url):
                scrub = nil
                showControls = true
                model.open(url, as: kind)
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { model.message = error.localizedDescription }
            }
        }
        .alert("NovaPlayer", isPresented: Binding(
            get: { model.message != nil }, set: { if !$0 { model.message = nil } }
        )) { Button("好", role: .cancel) {} } message: { Text(model.message ?? "") }
    }

    private func choose(_ type: ImportKind) {
        if type == .subtitle && state.phase == .playing {
            model.engine.pause()
        }
        kind = type
        importing = true
    }

    private var welcome: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.05, green: 0.14, blue: 0.17), .black],
                           startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 66)).foregroundStyle(.mint)
                Text("NovaPlayer").font(.largeTitle.bold())
                Text("本地播放 · 多音轨 · 外挂字幕").font(.subheadline).foregroundStyle(.secondary)
                Button { choose(.video) } label: {
                    Label("打开视频", systemImage: "folder.fill")
                        .font(.headline).frame(maxWidth: 280).padding(.vertical, 9)
                }
                .buttonStyle(.borderedProminent).foregroundStyle(.black).buttonBorderShape(.capsule)
                Menu {
                    Button("MKV · 双音轨与中英字幕") { sample("Tracks", "mkv") }
                    Button("MP4 · 单音轨") { sample("Pattern", "mp4") }
                } label: { Label("播放测试片", systemImage: "film") }
            }.padding()
        }
    }

    private func sample(_ name: String, _ ext: String) {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext) else {
            model.message = "没有找到测试文件。"
            return
        }
        showControls = true
        model.open(url, as: .video)
    }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack {
                Button { scrub = nil; model.close() } label: { icon("xmark", "关闭视频") }
                Text(model.title).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button { choose(.video) } label: { icon("folder", "打开其他视频") }
            }
            .padding(.horizontal, 12).padding(.bottom, 14)
            .background(LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom))
            Spacer()
            VStack(spacing: 4) {
                HStack {
                    Text(PlaybackState.clock(scrub ?? state.elapsed))
                    Slider(value: Binding(
                        get: { min(scrub ?? state.elapsed, max(1, state.duration)) },
                        set: { scrub = $0 }
                    ), in: 0...max(1, state.duration)) { editing in
                        if !editing, let position = scrub {
                            model.engine.seek(seconds: position)
                            scrub = nil
                        }
                    }
                    .disabled(!state.canSeek).accessibilityLabel("播放位置")
                    Text(PlaybackState.clock(state.duration))
                }.font(.caption.monospacedDigit())
                HStack(spacing: 0) {
                    Button { model.toggle() } label: {
                        switch state.phase {
                        case .playing: icon("pause.fill", "暂停")
                        case .ended, .failed: icon("arrow.counterclockwise", "重新播放")
                        default: icon("play.fill", "播放")
                        }
                    }.disabled(state.phase == .loading)
                    Button { model.engine.seek(seconds: state.elapsed - 10) } label: {
                        icon("gobackward.10", "后退十秒")
                    }.disabled(!state.canSeek)
                    Button { model.engine.seek(seconds: state.elapsed + 10) } label: {
                        icon("goforward.10", "前进十秒")
                    }.disabled(!state.canSeek)
                    Spacer(minLength: 0)
                    audioMenu
                    subtitleMenu
                    Button { showDelay = true } label: { icon("timer", "字幕同步") }
                        .disabled(state.subtitles.isEmpty)
                        .popover(isPresented: $showDelay) { delayPanel }
                }
            }
            .padding(.horizontal, 16).padding(.top, 24).padding(.bottom, 6)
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
                Button { model.engine.selectAudio(track.id) } label: {
                    if track.id == state.audioID { Label(track.name, systemImage: "checkmark") }
                    else { Text(track.name) }
                }
            }
        } label: { icon("waveform", "选择音轨") }
        .disabled(state.audio.isEmpty)
    }

    private var subtitleMenu: some View {
        Menu {
            Button { choose(.subtitle) } label: { Label("加载外挂字幕", systemImage: "plus") }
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
            Button { model.engine.selectSubtitle(-1) } label: {
                if state.subtitleID < 0 { Label("关闭字幕", systemImage: "checkmark") }
                else { Text("关闭字幕") }
            }
            ForEach(state.subtitles) { track in
                Button { model.engine.selectSubtitle(track.id) } label: {
                    if track.id == state.subtitleID { Label(track.name, systemImage: "checkmark") }
                    else { Text(track.name) }
                }
            }
        } label: { icon("captions.bubble", "选择或加载字幕") }
        .disabled(state.phase != .playing && state.phase != .paused)
    }

    private var delayPanel: some View {
        VStack(spacing: 16) {
            Text("字幕同步").font(.headline)
            Text(String(format: "%+.1f 秒", Double(state.delayMS) / 1000))
                .font(.title.monospacedDigit())
            HStack {
                Button("提前 0.1 秒") { adjust(-100) }
                Button("延后 0.1 秒") { adjust(100) }
            }.buttonStyle(.bordered)
            Button("复位") { adjust(-state.delayMS) }
        }
        .padding(24).presentationCompactAdaptation(.popover)
    }

    private func adjust(_ delta: Int) {
        model.engine.setDelay(milliseconds: state.delayMS + delta)
        model.refresh()
    }
}

private struct Surface: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
