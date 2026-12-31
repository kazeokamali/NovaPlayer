import SwiftUI

enum MediaTab: String, CaseIterable {
    case overview = "概览", tracks = "轨道", statistics = "统计"
}

struct MediaInfoView: View {
    @ObservedObject var model: PlayerModel
    let report: MediaReport
    let local: LocalMediaDetails?
    let tab: MediaTab
    let showingOverlay: Bool
    let toggleOverlay: () -> Void

    private var state: PlaybackState { model.state }
    private var duration: Double { model.timelineDuration }
    private var position: Double { model.timelinePosition }
    private var video: MediaProbe.Track? { report.video }
    private var audio: MediaProbe.Track? { report.track(.audio, id: state.audioID) }
    private var subtitle: MediaProbe.Track? { report.track(.subtitle, id: state.subtitleID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: toggleOverlay) {
                Label(showingOverlay ? "隐藏画面上的实时信息" : "在画面上显示实时信息",
                      systemImage: showingOverlay ? "eye.slash" : "rectangle.inset.topleft.filled")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.bordered).tint(.mint)
            .disabled(!showingOverlay && state.phase != .playing && state.phase != .paused)
            switch tab {
            case .overview: overview
            case .tracks: tracks
            case .statistics: statistics
            }
        }.font(.subheadline).monospacedDigit()
    }

    @ViewBuilder private var overview: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.title).font(.headline).textSelection(.enabled)
            if !model.location.isEmpty && model.location != model.title {
                Label(model.location, systemImage: model.isNetwork ? "network" : "folder")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if duration > 0 {
                ProgressView(value: min(1, max(0, position / duration))).tint(.mint)
            }
            Text(MediaReport.progress(position: position, duration: duration))
                .font(.subheadline.weight(.semibold))
        }
        block("播放", "play.circle") {
            field("来源", model.isNetwork ? "网络视频" : (model.isSample ? "内置示例" : "本地文件"))
            field("文件大小", local?.byteCount.map(MediaReport.bytes))
            field("平均总码率（估算）", MediaReport.bitrate(local?.averageBitrate(duration: duration)))
            if duration <= 0 { field("总时长", "未知或直播") }
            field("播放速度", String(format: "%g×", model.rate))
            field("轨道与章节", "\(state.audio.count) 音轨 · \(state.subtitles.count) 字幕 · \(state.chapters.count) 章节")
        }
        block("解码与输出", "cpu") {
            field("播放内核", "VLC")
            field("当前策略", model.activeDecoder.rawValue)
            field("视频解码模块", report.probe.videoDecoder ?? "未报告")
            field("解码方式", model.decoderStatus(report.probe))
            field("设备硬解能力", DecoderOptions.capability(video?.fourCC ?? local?.video?.fourCC))
            field("音频解码模块", report.probe.audioDecoder ?? "未报告")
            field("显示帧率（采样）", report.displayedFPS)
            field("切换记录", model.decoderNote)
        }
        block("视频", "film") {
            field("片源动态范围", local?.video?.dynamicRange ?? "未标记")
            field("编码", video?.codecLabel ?? local?.video?.fourCC ?? "未提供")
            field("文件编码标记", local?.video?.fourCC)
            field("分辨率", video?.dimensions ?? state.videoDimensions)
            field("显示宽高比", video?.displayAspect)
            field("像素宽高比", video?.pixelAspect)
            field("标称帧率", video?.frameRate)
            field("帧位置（估算）", MediaReport.estimatedFrames(position: position, duration: duration, fps: video?.fps))
            if let rate = video?.rateLabel { field("视频码率", rate) }
            else { field("视频码率（估算）", MediaReport.bitrate(local?.video?.estimatedDataRate)) }
            field("分量位深", local?.video?.bitDepth.map { "\($0) bit" })
            field("色度采样", local?.video?.chromaSubsampling)
            field("色彩原色", local?.video?.colorPrimaries)
            field("传递函数", local?.video?.transferFunction)
            field("YCbCr 矩阵", local?.video?.yCbCrMatrix)
            let framing = model.settings.framing
            field("画面设置", MediaReport.join(["比例 \(framing.aspect.label)", "裁剪 \(framing.crop.label)",
                                                framing.turns == 0 ? nil : "\(framing.turns * 90)°",
                                                framing.mirror ? "镜像" : nil]))
        }
        block("声音", "waveform") {
            field("当前音轨", model.externalAudio[state.audioID]?.url.lastPathComponent ?? state.audioLabel)
            field("音频编码", audio?.codecLabel)
            field("音源格式", audio?.audioFormat)
            field("音频码率", audio?.rateLabel)
            field("音频延迟", "\(state.audioDelayMS) ms")
            if let device = report.device {
                field("输出设备", device.audioRoute)
                field("系统输出", device.outputFormat)
            }
        }
        block("字幕", "captions.bubble") {
            field("当前字幕", model.bitmap?.name ?? model.activeSubtitle?.name ?? state.subtitleLabel)
            field("外挂字符集", model.activeSubtitle?.prepared?.encoding)
            if model.bitmap != nil { field("图形字幕", "PGS · \(model.settings.subtitleDelay) ms") }
            if let secondary = model.secondCaption {
                field("第二字幕", secondary.name)
                field("副字幕同步", "\(secondary.encoding) · \(model.secondDelay) ms")
            }
            if state.subtitleID >= 0 {
                field("字幕来源", model.activeSubtitle == nil ? "媒体轨道" : "外挂文件")
                field("编码", subtitle?.codecLabel)
                field("语言", subtitle?.language)
                field("字幕延迟", "\(state.delayMS) ms")
            }
        }
    }

    @ViewBuilder private var tracks: some View {
        let entries = report.probe.tracks
        if entries.isEmpty {
            Text("播放内核暂未提供轨道详情。").foregroundStyle(.secondary)
        }
        ForEach(Array(entries.enumerated()), id: \.offset) { _, track in
            let selected = isSelected(track)
            block("\(track.kindLabel)  #\(track.id)", selected ? "checkmark.circle.fill" : "circle") {
                if selected { Text("当前使用").font(.caption.bold()).foregroundStyle(.mint) }
                field("名称", trackName(track))
                field("编码", track.codecLabel ?? "未提供")
                field("语言", track.language)
                field("字符编码", track.encoding)
                field("尺寸", track.dimensions)
                field("显示宽高比", track.displayAspect)
                field("帧率", track.frameRate)
                field("音频格式", track.audioFormat)
                field("码率", track.rateLabel)
                field("Profile 编号", track.profile.map { String($0) })
                field("Level 编号", track.level.map { String($0) })
            }
        }
        // VLC can list external subtitles or stream tracks only in its playback menus.
        ForEach(state.audio.filter { report.track(.audio, id: $0.id) == nil }) { track in
            block("音频  #\(track.id)", track.id == state.audioID ? "checkmark.circle.fill" : "circle") {
                field(model.externalAudio[track.id] == nil ? "名称" : "外挂音轨", model.audioName(track))
            }
        }
        ForEach(state.subtitles.filter { report.track(.subtitle, id: $0.id) == nil }) { track in
            block("字幕  #\(track.id)", track.id == state.subtitleID ? "checkmark.circle.fill" : "circle") {
                field(model.externalTracks[track.id] == nil ? "名称" : "外挂文件",
                      model.externalTracks[track.id]?.name ?? track.name)
            }
        }
    }

    @ViewBuilder private var statistics: some View {
        if let s = report.probe.stats {
            block("视频帧", "film.stack") {
                field("已解码", "\(s.decodedVideo)")
                field("显示帧率（采样）", report.displayedFPS)
                field("已显示", "\(s.displayedPictures)")
                field("丢帧", "\(s.lostPictures)")
                let total = s.displayedPictures + s.lostPictures
                if total > 0 {
                    field("丢帧占比", String(format: "%.2f%%", 100 * Double(s.lostPictures) / Double(total)))
                }
            }
            block("音频", "speaker.wave.2") {
                field("已解码音频块", "\(s.decodedAudio)")
                field("播放 / 丢失缓冲块", "\(s.playedAudioBuffers) / \(s.lostAudioBuffers)")
            }
            block("数据读取", "arrow.down.circle") {
                field("输入速率", MediaReport.bitrate(s.inputBitrate))
                field("解复用速率", MediaReport.bitrate(s.demuxBitrate))
                field("输入已读", s.readBytes.map(MediaReport.bytes))
                field("解复用已读", s.demuxReadBytes.map(MediaReport.bytes))
                field("损坏 / 不连续", "\(s.demuxCorrupted) / \(s.demuxDiscontinuity)")
                Text("VLC 按本次播放累计。预读、跳转和缓存都会影响读取速率。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Text("播放内核暂未返回帧数和读取统计。").foregroundStyle(.secondary)
        }
        if let d = report.device {
            block("应用与设备", "cpu") {
                field("应用 CPU", d.cpuLabel)
                field("应用内存", d.memoryLabel)
                field("屏幕像素", "\(d.nativeWidth) × \(d.nativeHeight)")
                field("最高刷新率", "\(d.maximumFramesPerSecond) Hz")
                field("操作系统", "\(d.systemName) \(d.systemVersion)")
                field("NovaPlayer", "\(d.appVersion) (\(d.buildNumber))")
                field("播放内核", "MobileVLCKit 3.7.5")
                Text("每秒更新一次。CPU 以单核满载为 100%，多核并行时可超过 100%。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func isSelected(_ track: MediaProbe.Track) -> Bool {
        switch track.kind {
        case .audio: track.id == state.audioID
        case .subtitle: track.id == state.subtitleID
        default: track.selected
        }
    }

    private func trackName(_ track: MediaProbe.Track) -> String? {
        switch track.kind {
        case .audio: state.audio.first { $0.id == track.id }.map(model.audioName)
        case .subtitle: model.externalTracks[track.id]?.name ?? state.subtitles.first { $0.id == track.id }?.name
        default: nil
        }
    }

    private func block(_ title: String, _ icon: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.subheadline.bold()).foregroundStyle(.mint)
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(12).background(.white.opacity(0.065), in: .rect(cornerRadius: 12))
    }

    @ViewBuilder private func field(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(value).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }.accessibilityElement(children: .combine)
        }
    }
}

struct MediaOverlay: View {
    @ObservedObject var model: PlayerModel
    let report: MediaReport
    let compact: Bool

    private var state: PlaybackState { model.state }

    var body: some View {
        let video = report.video
        let audio = report.track(.audio, id: state.audioID)
        VStack(alignment: .leading, spacing: 4) {
            if !compact {
                HStack(spacing: 12) {
                    Text(model.title).fontWeight(.semibold).foregroundStyle(.yellow).truncationMode(.middle)
                    Text(Date.now, format: .dateTime.hour().minute().second()).foregroundStyle(.secondary)
                }
            }
            line("进度", MediaReport.join([MediaReport.progress(position: model.timelinePosition,
                                                              duration: model.timelineDuration),
                                         String(format: "%g×", model.rate)]))
            line("解码", MediaReport.join([report.probe.videoDecoder, model.decoderStatus(report.probe),
                                           model.sourceMetadata?.dynamicRange, report.displayedFPS]))
            line("视频", MediaReport.join([video?.shortCodec, video?.dimensions ?? state.videoDimensions,
                                         video?.frameRate, video?.rateLabel]))
            if let stats = report.probe.stats {
                line("渲染", MediaReport.join(["显示 \(stats.displayedPictures)", "丢帧 \(stats.lostPictures)",
                                             MediaReport.bitrate(stats.inputBitrate).map { "读取 \($0)" }]))
            }
            if !compact {
                line("音频", MediaReport.join([audio?.shortCodec, audio?.audioFormat, audio?.rateLabel])
                     ?? state.audioLabel)
                line("输出", MediaReport.join([report.probe.audioDecoder, report.device?.audioRoute, report.device?.outputFormat]))
                if state.subtitleID >= 0 {
                    line("字幕", "\(state.delayMS) ms · \(model.activeSubtitle?.name ?? state.subtitleLabel)")
                }
                if let device = report.device {
                    line("应用", MediaReport.join([device.cpuLabel.map { "CPU \($0)" },
                                                 device.memoryLabel.map { "内存 \($0)" }]))
                }
            }
        }
        .font(.caption.monospacedDigit()).dynamicTypeSize(...DynamicTypeSize.large)
        .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.84)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(.black.opacity(0.74), in: .rect(cornerRadius: 12))
        .frame(maxWidth: 440, alignment: .leading)
        .padding(.horizontal, 12).padding(.top, compact ? 54 : 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func line(_ label: String, _ value: String?) -> some View {
        if let value {
            HStack(spacing: 8) {
                Text(label).foregroundStyle(.mint).fontWeight(.semibold).fixedSize()
                Text(value)
            }.accessibilityElement(children: .combine)
        }
    }
}

private extension PlaybackState {
    var audioLabel: String {
        audio.first { $0.id == audioID }?.name ?? (audioID >= 0 ? "音轨 #\(audioID)" : "未启用")
    }

    var subtitleLabel: String {
        subtitles.first { $0.id == subtitleID }?.name ?? (subtitleID >= 0 ? "字幕 #\(subtitleID)" : "关闭")
    }

    var videoDimensions: String? {
        guard videoSize.width > 0, videoSize.height > 0 else { return nil }
        return String(format: "%.0f × %.0f", videoSize.width, videoSize.height)
    }
}

private extension DeviceMetrics {
    var outputFormat: String? {
        MediaReport.audioFormat(rate: outputSampleRate.map { Int($0.rounded()) }, channels: outputChannels)
    }
    var cpuLabel: String? { cpuPercent.map { String(format: "%.1f%%", $0) } }
    var memoryLabel: String? { memoryFootprintBytes.map { MediaReport.bytes(Int64(clamping: $0)) } }
}
