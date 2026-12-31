import SwiftUI

struct EqualizerView: View {
    @Binding var eq: EqualizerSettings
    @State private var selected = 4

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Toggle("均衡器", isOn: $eq.enabled).fixedSize().controlSize(.small)
                Spacer()
                Menu {
                    ForEach(EqualizerSettings.Preset.allCases, id: \.self) { preset in
                        Button(preset.rawValue) { eq.apply(preset) }
                    }
                } label: {
                    Label(eq.name, systemImage: "chevron.down").font(.footnote.bold()).foregroundStyle(.mint)
                }
            }
            if eq.enabled {
                HStack(spacing: 0) {
                    ForEach(EqualizerSettings.labels.indices, id: \.self) { i in
                        band(i)
                    }
                }
                .frame(height: 138)
                HStack {
                    Text(EqualizerSettings.labels[selected] + " Hz")
                    Spacer()
                    Text(String(format: "%+.1f dB", eq.gains[selected])).monospacedDigit()
                    Button("复位") { eq.gains[selected] = 0 }.foregroundStyle(.mint)
                }.font(.caption)
                Slider(value: $eq.gains[selected], in: -12...12, step: 0.5)
                    .accessibilityLabel("所选频段增益")
                HStack {
                    Text("前级增益")
                    Spacer()
                    Text(String(format: "%+.1f dB", eq.preamp)).monospacedDigit()
                }.font(.caption)
                Slider(value: $eq.preamp, in: -12...6, step: 0.5).accessibilityLabel("前级增益")
                if (eq.gains.max() ?? 0) + eq.preamp > 0 {
                    Text("增益较高，若声音失真请降低前级增益。").font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .padding(12).background(.white.opacity(0.055), in: .rect(cornerRadius: 14))
    }

    private func band(_ index: Int) -> some View {
        let gain = eq.gains[index]
        let tint = index == selected ? Color.mint : .white
        return VStack(spacing: 6) {
            Text(String(format: "%+.0f", gain)).foregroundStyle(tint)
            GeometryReader { geo in
                let h = max(1, geo.size.height - 12)
                let y = 6 + h * (0.5 - CGFloat(gain) / 24)
                ZStack {
                    Capsule().fill(.white.opacity(0.16)).frame(width: 3, height: h)
                    Capsule().fill(Color.mint).frame(width: 3, height: abs(y - geo.size.height / 2))
                        .offset(y: (y - geo.size.height / 2) / 2)
                    Rectangle().fill(.secondary.opacity(0.4)).frame(height: 1)
                    Circle().fill(tint).frame(width: 11, height: 11).offset(y: y - geo.size.height / 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { selected = index }
                .gesture(DragGesture(minimumDistance: 3).onChanged { drag in
                    selected = index
                    let raw = 12 - 24 * Float((drag.location.y - 6) / h)
                    eq.gains[index] = min(12, max(-12, (raw * 2).rounded() / 2))
                })
            }
            Text(EqualizerSettings.labels[index]).foregroundStyle(tint)
        }
        .font(.system(size: 10, weight: .medium, design: .rounded)).minimumScaleFactor(0.65)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(EqualizerSettings.labels[index] + " Hz")
        .accessibilityValue(String(format: "%+.1f dB", gain))
        .accessibilityAdjustableAction { direction in
            selected = index
            eq.gains[index] = min(12, max(-12, gain + (direction == .increment ? 0.5 : -0.5)))
        }
    }
}

struct FramingView: View {
    @Binding var framing: Framing

    var body: some View {
        VStack(spacing: 8) {
            ratio("画面比例", $framing.aspect)
            ratio("居中裁剪", $framing.crop)
            HStack {
                Button { framing.turns = (framing.turns + 1) % 4 } label: {
                    Label("旋转 \(framing.turns * 90)°", systemImage: "rotate.right")
                }.buttonStyle(.bordered)
                Spacer()
                Toggle("镜像", isOn: $framing.mirror).fixedSize().controlSize(.small)
            }
            Button("恢复原始构图") { framing = Framing() }
                .font(.footnote).foregroundStyle(.mint).frame(minHeight: 32)
        }
    }

    private func ratio(_ title: String, _ value: Binding<VideoRatio>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Picker(title, selection: value) {
                ForEach(VideoRatio.allCases, id: \.self) { Text($0.label).tag($0) }
            }.labelsHidden().tint(.mint)
        }
    }
}

struct SubtitleAppearance: View {
    @Binding var style: TextStyle
    let canReload: Bool

    private var ink: Color {
        let rgb = style.ink.rgb
        return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("文字字幕").font(.headline)
            Text("字幕预览  NovaPlayer")
                .font(.custom(style.family, size: 320 / CGFloat(style.divisor)))
                .fontWeight(style.bold ? .bold : .regular).foregroundStyle(ink)
                .lineLimit(1).minimumScaleFactor(0.5).frame(maxWidth: .infinity, minHeight: 58)
                .background(.black.opacity(0.5), in: .rect(cornerRadius: 10))
            HStack {
                Picker("字体", selection: Binding(get: { style.font }, set: { style.customFamily = nil; style.font = $0 })) {
                    ForEach(TextStyle.Typeface.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Spacer()
                Picker("颜色", selection: $style.ink) {
                    ForEach(TextStyle.Ink.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }.tint(.mint)
            Toggle("粗体", isOn: $style.bold).controlSize(.small)
            Picker("字号", selection: $style.divisor) {
                Text("小").tag(22)
                Text("标准").tag(16)
                Text("大").tag(13)
                Text("特大").tag(10)
            }.pickerStyle(.segmented)
            Picker("字幕位置", selection: $style.position) {
                ForEach(TextStyle.Position.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).disabled(!canReload)
            Text("位置变更会重新载入视频并返回当前进度。文字样式从后续字幕生效，ASS 自带样式和图像字幕可能不变。")
                .font(.caption).foregroundStyle(.secondary)
            Button("恢复默认字幕") { style = TextStyle() }.foregroundStyle(.mint)
                .disabled(!canReload && style.position != .bottom)
        }
    }
}

struct LoopView: View {
    @ObservedObject var model: PlayerModel
    @State private var position: Double?

    private func label(_ point: Double?) -> String {
        guard let point else { return "--:--" }
        return PlaybackState.clock(point) + String(format: ".%d", Int(point * 10) % 10)
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("A–B 循环").font(.headline)
                Spacer()
                Toggle("启用循环", isOn: Binding(get: { model.loop.enabled }, set: model.setLoop))
                    .labelsHidden().controlSize(.small).disabled(!model.loop.complete)
            }
            Text(label(position ?? model.state.elapsed)).font(.title3.monospacedDigit()).foregroundStyle(.mint)
            Slider(value: Binding(get: { min(position ?? model.state.elapsed, max(1, model.state.duration)) },
                                  set: { position = $0 }), in: 0...max(1, model.state.duration)) { editing in
                if !editing, let position { model.seek(position); self.position = nil }
            }.accessibilityLabel("定位循环点")
            HStack {
                Button("A  " + label(model.loop.a)) { model.markA() }.frame(maxWidth: .infinity)
                Button("B  " + label(model.loop.b)) { model.markB() }.frame(maxWidth: .infinity)
                    .disabled(model.loop.a == nil)
            }.buttonStyle(.bordered).font(.footnote.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            if model.loop.a != nil {
                HStack {
                    if model.loop.complete {
                        let saved = model.marks.contains { $0.time == model.loop.a && $0.endTime == model.loop.b }
                        Button(saved ? "已保存片段" : "保存片段书签") { model.saveLoop() }.disabled(saved)
                        Spacer()
                    }
                    Button("清除标记") { model.clearLoop() }
                }.font(.footnote).foregroundStyle(.mint)
            }
            Text("在起点点 A，至少 1 秒后点 B。跳出区间会暂停循环。")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(12).background(.white.opacity(0.055), in: .rect(cornerRadius: 14))
    }
}
