import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @State private var clear = false
    @State private var reset = false

    private func binding<T>(_ key: WritableKeyPath<PlayerPreferences, T>) -> Binding<T> {
        Binding(get: { model.preferences[keyPath: key] }, set: { value in
            var copy = model.preferences
            copy[keyPath: key] = value
            model.setPreferences(copy)
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        DecoderView(model: model, apply: false)
                    } label: { Label("解码与画质", systemImage: "cpu") }
                    .accessibilityIdentifier("settings.decoder")
                }
                Section("播放") {
                    Picker("再次打开视频", selection: Binding(get: { model.library.mode }, set: model.setMode)) {
                        ForEach(ResumeMode.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    Picker("新视频倍速", selection: binding(\.defaultRate)) {
                        ForEach(PlayerPreferences.rates, id: \.self) { Text(PlayerPreferences.speedLabel($0)) }
                    }
                    Picker("快进与后退", selection: Binding(get: { model.skipSeconds }, set: model.setSkipSeconds)) {
                        ForEach(PlayerModel.skipOptions, id: \.self) { Text("\($0) 秒") }
                    }
                    Picker("自动隐藏控件", selection: binding(\.controlTimeout)) {
                        ForEach(PlayerPreferences.controlTimeouts, id: \.self) { seconds in
                            Text(seconds == 0 ? "仅手动" : "\(seconds) 秒后")
                        }
                    }
                }
                Section {
                    Toggle("锁屏与后台继续听", isOn: binding(\.backgroundAudio))
                } footer: {
                    Text("普通播放时仅保留当前影片的声音，可从锁屏控制播放。片尾停止。使用系统画中画时，后台行为由系统播放页控制。")
                }
                Section {
                    Picker("首选音轨", selection: binding(\.audioLanguage)) {
                        ForEach(TrackPreference.allCases.filter { $0 != .off }, id: \.self) { Text($0.rawValue) }
                    }
                    Picker("首选内嵌字幕", selection: binding(\.subtitleLanguage)) {
                        ForEach(TrackPreference.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    Toggle("匹配同名外挂字幕", isOn: binding(\.autoSubtitles))
                } header: {
                    Text("语言与字幕")
                } footer: {
                    Text("优先沿用本片手动选择。新视频先匹配已授权目录的同名字幕。缺少语言标记或未匹配时沿用播放内核选择。")
                }
                Section {
                    LabeledContent("本地影片", value: "\(model.library.movies.count) 部")
                    LabeledContent("收藏", value: "\(model.library.movies.filter { $0.favorite == true }.count) 部")
                    Button("清理普通播放记录", role: .destructive) { clear = true }
                        .disabled(model.library.disposableHistory.isEmpty)
                    Button("恢复默认设置") { reset = true }
                } header: {
                    Text("资料库与隐私")
                } footer: {
                    Text("记录和缩略图保存在本机。清理会保留收藏、有书签的影片、播放列表和文件夹。视频文件不会被删除。")
                }
                Section("关于") {
                    LabeledContent("NovaPlayer", value: version)
                    LabeledContent("播放内核", value: "MobileVLCKit 3.7.5")
                    NavigationLink("使用说明与隐私") { help }
                    Link("VLCKit 源码与许可", destination: URL(string: "https://github.com/videolan/vlckit/tree/3.7.5")!)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .confirmationDialog("清理 \(model.library.disposableHistory.count) 部影片的进度和观看记录？",
                                isPresented: $clear, titleVisibility: .visible) {
                Button("清理记录", role: .destructive) { model.clearOrdinaryHistory() }
                Button("取消", role: .cancel) {}
            } message: { Text("此操作无法撤销。原视频、收藏、有书签的影片和播放列表都会保留。") }
            .confirmationDialog("恢复播放、语言和画面等默认设置？", isPresented: $reset, titleVisibility: .visible) {
                Button("恢复默认", role: .destructive) { model.resetDefaults() }
                Button("取消", role: .cancel) {}
            } message: { Text("已保存的单片设置、进度、收藏和书签会保留。") }
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }

    private var help: some View {
        List {
            Section("打开影片") {
                Text("在“文件”中选中视频，轻点分享，选择 NovaPlayer。也可以从“打开视频”直接选择。把视频保存到“我的 iPhone”里的 NovaPlayer 文件夹后，可从“位置”进入。")
                Text("首页「电脑传片」可选择 Wi-Fi 或 USB 数据线。用 iTunes 的「文件共享」或 Apple 设备的「文件」将视频添加到 NovaPlayer，再打开「位置 → 本机视频」。")
                Text("添加文件夹后可以给位置命名、置顶或匹配同名字幕。文件移动后可在最近播放的更多菜单中重新定位。")
            }
            Section("播放中") {
                Text("轻点画面显示控件。点片名看媒体信息，点左下角时间定位，点右上角调节按钮打开声音、视频、字幕和播放控制。")
                Text("锁定后轻点画面，点右侧小锁解除锁定。接听电话或断开耳机后，请手动继续播放。")
            }
            Section("解码、画质与字幕") {
                Text("播放中点「… → 解码与画质」可切换解码器。如果有声音没画面，试试强制软解。点片名查看当前策略、内核报告的模块和显示帧率。")
                Text("本地 MP4、MOV 和 M4V 可尝试原生 HDR、转 SDR 或画质滤镜。需要外挂字幕、音轨或均衡器时请返回 VLC。")
                Text("在字幕面板添加上方的第二条文字字幕，单独调整延迟。加载 IDX 时同时选中同名 SUB。字体只在本次播放中注册。")
            }
            Section("隐私与网络") {
                Text("本地播放无需账户。应用不上传观看记录。网络播放、浏览共享文件夹和访问云端文件会连接相应服务。网络播放不会自动写入最近记录。")
                Text("后台听音频开启时，系统锁屏可能显示本地片名。网络来源在锁屏上仅显示“网络视频”。使用截图保存到相册时才申请添加照片权限。")
            }
        }.navigationTitle("使用说明与隐私")
    }
}
