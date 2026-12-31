import SwiftUI

enum PanelPage: String, CaseIterable {
    case main = "主菜单"
    case sound = "声音"
    case video = "视频"
    case subtitle = "字幕"
    case playback = "播放"
    case info = "媒体信息"
    case playlist = "播放列表"
    case points = "章节与书签"

    var icon: String {
        switch self {
        case .main: "list.bullet"
        case .sound: "waveform"
        case .video: "slider.horizontal.3"
        case .subtitle: "captions.bubble"
        case .playback: "play.circle"
        case .info: "info.circle"
        case .playlist: "list.bullet.rectangle"
        case .points: "bookmark"
        }
    }
}

struct ControlPanel: View {
    @ObservedObject var model: PlayerModel
    @Binding var page: PanelPage?
    let choose: (ImportKind) -> Void
    let report: MediaReport
    @Binding var showInfoOverlay: Bool
    @State private var infoTab = MediaTab.overview
    @State private var localDetails: LocalMediaDetails?
    @State private var pinned = false
    @State private var stored = false
    @State private var decoding = false
    @State private var decoderChange: DecoderOptions?

    private var tabs: [PanelPage] { [.sound, .video, .subtitle, .playback] }
    private var state: PlaybackState { model.state }
    private var ready: Bool { state.phase == .playing || state.phase == .paused }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width > proxy.size.height
            ZStack(alignment: wide ? .trailing : .bottom) {
                Color.black.opacity(0.12).ignoresSafeArea().contentShape(Rectangle())
                    .onTapGesture { if !pinned { page = nil } }
                VStack(spacing: 10) {
                    header
                    if let page, tabs.contains(page) {
                        Picker("调节类别", selection: Binding(get: { self.page ?? .sound }, set: { self.page = $0 })) {
                            ForEach(tabs, id: \.self) { tab in Text(tab.rawValue).tag(tab) }
                        }.pickerStyle(.segmented)
                    }
                    if page == .info {
                        Picker("媒体信息类别", selection: $infoTab) {
                            ForEach(MediaTab.allCases, id: \.self) { tab in Text(tab.rawValue).tag(tab) }
                        }.pickerStyle(.segmented)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            switch page {
                            case .main: mainMenu
                            case .sound: sound
                            case .video: video
                            case .subtitle: subtitles
                            case .playback: playback
                            case .playlist:
                                PlaylistView(model: model, addFiles: { page = nil; choose(.enqueue) },
                                             selected: { page = nil })
                            case .points: NavigationPointsView(model: model) { page = nil }
                            case .info:
                                MediaInfoView(model: model, report: report, local: localDetails, tab: infoTab,
                                              showingOverlay: showInfoOverlay) {
                                    showInfoOverlay.toggle()
                                    page = nil
                                }
                            case nil: EmptyView()
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.scrollIndicators(.automatic).id(page == .info ? infoTab.rawValue : page?.rawValue)
                }
                .padding(16)
                .frame(width: wide ? min(350, proxy.size.width * 0.53) : proxy.size.width,
                       height: wide ? proxy.size.height : min(430, proxy.size.height * 0.61))
                .background(.ultraThickMaterial, in: .rect(cornerRadius: 22))
                .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.12)))
            }
        }.foregroundStyle(.white)
        .task(id: page == .info ? model.currentKey : nil) {
            guard page == .info else { return }
            localDetails = nil
            let details = await model.localMediaDetails()
            if !Task.isCancelled { localDetails = details }
        }
        .sheet(isPresented: $decoding, onDismiss: {
            guard let options = decoderChange else { return }
            decoderChange = nil
            page = nil
            model.setDecoder(options, apply: true)
        }) {
            NavigationStack {
                DecoderView(model: model, apply: true) { decoderChange = $0 }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { decoding = false } } }
            }
        }
        .onChange(of: model.settings) { _, _ in stored = false }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if page != .main {
                Button { page = .main } label: { symbol("chevron.left", "主菜单") }
            }
            Text(tabs.contains(page ?? .main) ? "控制窗口" : (page?.rawValue ?? "")).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
            Spacer()
            Button { model.toggle() } label: {
                symbol(state.phase == .playing ? "pause.fill" : "play.fill", "播放或暂停")
            }.disabled(state.phase == .loading)
            Button { pinned.toggle() } label: {
                symbol(pinned ? "pin.fill" : "pin", pinned ? "取消固定" : "固定窗口")
                    .foregroundStyle(pinned ? Color.mint : Color.secondary)
            }
            Button { page = nil } label: { symbol("xmark", "关闭菜单") }
        }
    }

    private func symbol(_ image: String, _ name: String) -> some View {
        Image(systemName: image).frame(width: 36, height: 40).contentShape(Rectangle()).accessibilityLabel(name)
    }

    private func row(_ title: String, _ icon: String, _ detail: String = "", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 24).foregroundStyle(.mint)
                Text(title)
                Spacer()
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }.frame(minHeight: 40).contentShape(Rectangle())
        }
    }

    private var mainMenu: some View {
        VStack(spacing: 4) {
            row("媒体信息", PanelPage.info.icon, showInfoOverlay ? "实时显示中" : "轨道与实时统计") { page = .info }
            row("解码与画质", "cpu", model.activeDecoder.rawValue) { decoding = true }
                .accessibilityIdentifier("menu.decoder").disabled(model.capturing || state.phase == .loading)
            row("投屏", "airplayvideo", model.supportsSystemPlayback ? "AirPlay" : "屏幕镜像指南") {
                page = nil
                model.beginSystemPlayback(.airPlay)
            }.disabled(!ready || model.capturing)
            row("画中画与后台", "pip", model.supportsSystemPlayback ? "系统播放" : "格式说明") {
                page = nil
                model.beginSystemPlayback(.multitasking)
            }.disabled(!ready || model.capturing)
            SleepMenu(model: model).disabled(!ready)
            row("网络播放", "globe", "直链与 WebDAV") { page = nil; model.showNetwork() }
            row("播放列表", PanelPage.playlist.icon, "\(model.playlist.items.count) 部") { page = .playlist }
            row("时间定位", "clock", "跳转与循环片段") { page = nil; model.showNavigator() }
                .disabled(!model.canNavigate)
            row("章节与书签", PanelPage.points.icon, "\(model.marks.count) 个书签") { page = .points }
            row("打开视频", "folder") { page = nil; choose(.video) }
            row("视频截图", "camera", "原尺寸 PNG") { page = nil; model.capture() }
                .disabled(!ready || model.capturing || model.isNetwork)
            row("最近播放与位置", "clock.arrow.circlepath") { page = nil; model.close() }
            Divider()
            ForEach(tabs, id: \.self) { tab in
                row(tab.rawValue, tab.icon, detail(tab)) { page = tab }
            }
            Divider()
            row(stored ? "已保存为默认" : "设为默认", stored ? "checkmark.circle" : "square.and.arrow.down") {
                model.saveDefaults()
                stored = true
            }.disabled(!ready)
            Text(model.isNetwork ? "网络视频仅在本次播放保留书签和进度。截图仅用于本地视频。" : "自动记住本片的调节。默认设置仅将音效、画面色彩和文字样式应用到新视频。")
                .font(.caption).foregroundStyle(.secondary).padding(.vertical, 4)
        }
    }

    private func detail(_ tab: PanelPage) -> String {
        switch tab {
        case .sound: "\(state.audio.count) 条音轨"
        case .video: "构图与色彩"
        case .subtitle: model.secondCaption != nil ? "第二字幕已开" :
            (state.subtitleID == -1 && model.bitmap == nil ? "关闭" : "同步与轨道")
        case .playback: model.loop.enabled ? "A–B 循环" : "\(String(format: "%g", model.rate))×"
        default: ""
        }
    }

    private func track(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(text).multilineTextAlignment(.leading)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(.mint) }
            }.frame(minHeight: 36).contentShape(Rectangle())
        }
    }

    @ViewBuilder private var sound: some View {
        Button { page = nil; choose(.audio) } label: {
            Label(model.loadingAudio ? "正在加载音轨…" : "加载外挂音轨", systemImage: "plus.circle")
                .foregroundStyle(.mint)
        }.disabled(!ready || model.loadingAudio)
        if !model.externalAudio.isEmpty {
            Text("外挂音轨在本次播放期间有效。").font(.caption).foregroundStyle(.secondary)
        }
        if state.audio.isEmpty { Text("没有可用音轨").foregroundStyle(.secondary) }
        ForEach(state.audio) { item in
            track(model.audioName(item), selected: state.audioID == item.id) { model.selectAudio(item.id) }
        }
        Divider()
        sync(audio: true).disabled(state.audio.isEmpty)
        Divider()
        EqualizerView(eq: $model.settings.equalizer).disabled(!ready)
    }

    @ViewBuilder private var subtitles: some View {
        Button { page = nil; choose(.subtitle) } label: {
            Label("加载外挂字幕", systemImage: "plus.circle").foregroundStyle(.mint)
        }.disabled(!ready)
        SubtitleActions(model: model).disabled(!ready)
        if let bitmap = model.bitmap { Label(bitmap.name, systemImage: "checkmark.circle").foregroundStyle(.mint) }
        track("关闭主字幕", selected: state.subtitleID < 0 && model.bitmap == nil) { model.selectSubtitle(-1) }
        ForEach(state.subtitles) { item in
            track(model.externalTracks[item.id]?.name ?? item.name, selected: state.subtitleID == item.id) { model.selectSubtitle(item.id) }
        }
        Divider()
        sync(audio: false).disabled(state.subtitles.isEmpty && model.bitmap == nil)
        CaptionSettings(model: model) { kind in page = nil; choose(kind) }.disabled(!ready)
        Divider()
        SubtitleAppearance(style: $model.settings.text, canReload: state.canSeek).disabled(!ready)
    }

    private func sync(audio: Bool) -> some View {
        let delay = audio ? state.audioDelayMS : (model.bitmap == nil ? state.delayMS : model.settings.subtitleDelay)
        return VStack(spacing: 10) {
            HStack {
                Text(audio ? "声音同步" : "字幕同步")
                Spacer()
                Text(String(format: "%+.1f 秒", Double(delay) / 1000)).monospacedDigit()
            }
            HStack {
                Button("提前 0.1") { adjust(audio, delay - 100) }
                Button("复位") { adjust(audio, 0) }
                Button("延后 0.1") { adjust(audio, delay + 100) }
            }.buttonStyle(.bordered).font(.subheadline)
        }
    }

    private func adjust(_ audio: Bool, _ value: Int) {
        let delay = min(60_000, max(-60_000, value))
        if audio { model.settings.audioDelay = delay }
        else { model.settings.subtitleDelay = delay }
        model.refresh()
    }

    private var video: some View {
        VStack(spacing: 10) {
            Button { decoding = true } label: {
                Label("解码与画质", systemImage: "cpu").frame(maxWidth: .infinity, minHeight: 36)
            }.buttonStyle(.bordered).accessibilityIdentifier("player.decoder")
            FramingView(framing: $model.settings.framing)
            Divider()
            slider("画面亮度", \.brightness)
            slider("对比度", \.contrast)
            slider("饱和度", \.saturation)
            Button("恢复原画") { model.settings.picture = Picture() }
                .buttonStyle(.bordered)
        }.disabled(!ready)
    }

    private func slider(_ name: String, _ key: WritableKeyPath<Picture, Float>) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(name)
                Spacer()
                Text("\(Int((model.settings.picture[keyPath: key] * 100).rounded()))%").monospacedDigit()
            }
            Slider(value: Binding(get: { model.settings.picture[keyPath: key] }, set: { value in
                model.settings.picture[keyPath: key] = value
            }), in: 0...2, step: 0.01).accessibilityLabel(name)
        }
    }

    @ViewBuilder private var playback: some View {
        SleepMenu(model: model).disabled(!ready)
        Toggle("锁屏与后台继续听", isOn: Binding(get: { model.preferences.backgroundAudio },
                                              set: model.setBackgroundAudio))
        Text("普通播放时保留本片声音，片尾停止。开启后锁屏会显示本地片名。")
            .font(.caption).foregroundStyle(.secondary)
        Divider()
        row("时间定位", "clock", "跳转与循环片段") { page = nil; model.showNavigator() }
            .disabled(!model.canNavigate)
        HStack {
            Text("快进与后退")
            Spacer()
            Picker("步长", selection: Binding(get: { model.skipSeconds }, set: model.setSkipSeconds)) {
                ForEach(PlayerModel.skipOptions, id: \.self) { seconds in Text("\(seconds) 秒").tag(seconds) }
            }.labelsHidden().tint(.mint)
        }
        HStack {
            Button(state.phase == .playing ? "暂停逐帧查看" : "下一帧", systemImage: "forward.frame.fill") {
                if state.phase == .playing { model.pause() }
                else { model.stepForward() }
            }.disabled(!ready || state.videoSize == .zero || !model.canNavigate)
            Spacer()
            Text(Timecode.format(state.elapsed)).font(.caption.monospacedDigit())
        }
        LoopView(model: model).disabled(!state.canSeek)
        Text("播放速度").font(.subheadline)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 70))]) {
            ForEach(PlayerPreferences.rates, id: \.self) { speed in
                Button(String(format: "%g×", speed)) { model.setRate(speed) }
                    .buttonStyle(.bordered).tint(speed == model.rate ? Color.mint : Color.gray)
            }
        }.disabled(!ready)
        Button("从头播放", systemImage: "backward.end.fill") {
            model.setLoop(false)
            if state.phase == .ended { model.toggle() }
            else { model.seek(0); if state.phase == .paused { model.toggle() } }
        }.disabled(!state.canSeek && state.phase != .ended)
        Divider()
        Picker("再次打开", selection: Binding(get: { model.library.mode }, set: model.setMode)) {
            ForEach(ResumeMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        Text("再次打开视频时的默认操作").font(.caption).foregroundStyle(.secondary)
    }

}

struct SleepMenu: View {
    @ObservedObject var model: PlayerModel
    var compact = false

    var body: some View {
        Menu {
            if model.sleepPlan != nil {
                Button("取消定时", systemImage: "xmark.circle", role: .destructive) { model.setSleepPlan(nil) }
                Divider()
            }
            Button("播完本片停止", systemImage: "stop.circle") {
                model.setSleepPlan(.endOfItem)
            }.disabled(model.state.duration <= 0 || model.state.phase == .ended)
            Section("倒计时 · 暂停时也计时") {
                ForEach([5, 10, 15, 30, 45, 60, 90, 120], id: \.self) { minutes in
                    Button("\(minutes) 分钟") {
                        model.setSleepPlan(.deadline(.now.advanced(by: .seconds(minutes * 60))))
                    }
                }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "moon.zzz").foregroundStyle(.mint).frame(width: 24)
                if !compact || model.sleepPlan == nil { Text("定时停止") }
                if !compact { Spacer() }
                if let plan = model.sleepPlan {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(plan.label).monospacedDigit().foregroundStyle(.mint)
                    }
                } else if !compact {
                    Text("未开启").font(.caption).foregroundStyle(.secondary)
                }
                if !compact { Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary) }
            }.frame(minHeight: compact ? 32 : 40).contentShape(Rectangle())
        }.accessibilityLabel("定时停止，\(model.sleepPlan?.label ?? "未开启")")
    }
}
