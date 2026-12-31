import AVFoundation
import SwiftUI

struct DecoderView: View {
    @ObservedObject var model: PlayerModel
    let apply: Bool
    let save: ((DecoderOptions) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var options: DecoderOptions
    @State private var hdr = AVPlayer.eligibleForHDRPlayback

    init(model: PlayerModel, apply: Bool, save: ((DecoderOptions) -> Void)? = nil) {
        self.save = save
        self.model = model
        self.apply = apply
        _options = State(initialValue: model.decoderOptions)
    }

    var body: some View {
        Form {
            if apply {
                Section {
                    LabeledContent("片源", value: model.sourceMetadata?.dynamicRange ?? model.title)
                    if !model.supportsSystemPlayback {
                        Text("本片使用 VLC，原生画质选项只对之后打开的兼容影片生效。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("保存为播放偏好并重载本片，直播将重新连接。")
                }
            }
            Section {
                Picker("播放内核", selection: $options.backend) {
                    ForEach(DecoderOptions.Backend.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented)
                Picker("VLC 解码", selection: $options.mode) {
                    ForEach(DecoderOptions.Mode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                Toggle("播放失败时自动切换", isOn: $options.fallback)
            } header: {
                Text("解码器")
            } footer: {
                Text("自动模式默认使用 VLC。Apple 原生支持系统可播的 MP4、MOV、M4V 和部分网络片源，使用系统音轨与字幕。MKV 仍用 VLC。强制软解会停用原生路径，耗电可能增加。")
            }
            Section {
                Toggle("HDR 优先用 Apple 原生", isOn: $options.nativeHDR).disabled(options.backend != .auto)
                Toggle("HDR 转 SDR（BT.709）", isOn: $options.processing.sdr)
                Toggle("亮度锐化", isOn: $options.processing.sharpen)
                Toggle("画面降噪", isOn: $options.processing.denoise)
                Toggle("低分辨率放大至最高 1080p", isOn: $options.processing.upscale)
            } header: {
                Text("本地原生画质")
            } footer: {
                Text("开启画质处理会将兼容的本地影片交给系统播放。放大使用 Lanczos 插值，最高 2 倍。滤镜会增加功耗，观看杜比视界、HDR10+ 时建议保留原画。点击返回播放器可继续使用 VLC 功能。")
            }.disabled(options.backend == .vlc || options.mode == .software)
            Section {
                ForEach(DecoderOptions.capabilities, id: \.0) { item in
                    LabeledContent(item.0, value: item.1 ? "支持硬解" : "未报告支持")
                }
                LabeledContent("当前 HDR 播放条件", value: hdr ? "满足" : "未满足")
            } header: {
                Text("设备能力")
            } footer: {
                Text("设备支持某种编码，不代表所有分辨率、位深和档次都能硬解。当前会话请查看媒体信息。")
            }
            Button("恢复自动选择") { options = DecoderOptions() }
        }
        .navigationTitle("解码与画质").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(apply ? "应用并重载" : "保存") {
                    if let save { save(options) }
                    else { model.setDecoder(options, apply: false) }
                    dismiss()
                }.accessibilityIdentifier("decoder.save")
            }
        }
        .onChange(of: options.backend) { _, new in
            if new == .apple && options.mode == .software { options.mode = .auto }
        }
        .onChange(of: options.mode) { _, new in
            if new == .software && options.backend == .apple { options.backend = .vlc }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayer.eligibleForHDRPlaybackDidChangeNotification)) { _ in
            hdr = AVPlayer.eligibleForHDRPlayback
        }
    }
}
