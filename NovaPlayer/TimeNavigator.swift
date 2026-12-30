import SwiftUI

enum Timecode {
    // Accept seconds, M:SS or H:MM:SS, with up to three fractional digits.
    static func parse(_ input: String) -> Double? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "：", with: ":").replacingOccurrences(of: ",", with: ".")
        guard !value.isEmpty, value.count <= 22 else { return nil }
        let decimal = value.components(separatedBy: ".")
        let fields = decimal[0].components(separatedBy: ":")
        func digits(_ text: String) -> Bool { !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) } }
        guard fields.count <= 3, decimal.count <= 2, fields.allSatisfy(digits) else { return nil }
        var seconds = 0.0
        for (index, field) in fields.enumerated() {
            guard let number = Int(field), index == 0 || number < 60 else { return nil }
            seconds = seconds * 60 + Double(number)
        }
        if decimal.count == 2 {
            let fraction = decimal[1]
            guard digits(fraction), fraction.count <= 3, let part = Double("0." + fraction) else { return nil }
            seconds += part
        }
        return seconds <= 99_999_999 ? seconds : nil
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds <= 99_999_999 else { return "--:--" }
        let ms = Int((seconds * 1000).rounded())
        let clock = PlaybackState.clock(Double(ms / 1000))
        return ms % 1000 == 0 ? clock : clock + String(format: ".%03d", ms % 1000)
    }
}

// Never run more than one preview decoder. Cancelled requests waiting for this
// actor skip decoding, and the scoped file grant outlives the background work.
actor SeekPreview {
    static let shared = SeekPreview()

    func image(file: OpenFile, size: CGSize, time: Double) -> Data? {
        defer { withExtendedLifetime(file) {} }
        guard !Task.isCancelled, file.url.isFileURL, time.isFinite, time >= 0,
              size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, 480 / max(size.width, size.height))
        let width = max(2, Int((size.width * scale).rounded()) / 2 * 2)
        let height = max(2, Int((size.height * scale).rounded()) / 2 * 2)
        let url = CapturedFrame.destination()
        defer { try? FileManager.default.removeItem(at: url) }
        guard NovaDecodeFrame(file.url, time, width, height, url), !Task.isCancelled else { return nil }
        return try? Data(contentsOf: url)
    }
}

struct TimePreview: View {
    @ObservedObject var model: PlayerModel
    let time: Double
    @State private var image: UIImage?
    @State private var unavailable = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.88)
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if unavailable {
                Image(systemName: "film").font(.title2).foregroundStyle(.secondary)
                    .accessibilityLabel("画面预览不可用")
            } else {
                ProgressView()
            }
        }
        .overlay(alignment: .bottom) {
            Text(Timecode.format(time)).font(.caption.bold().monospacedDigit())
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.black.opacity(0.74), in: .capsule).padding(.bottom, 5)
        }
        .clipShape(.rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.18)))
        .task(id: time) {
            guard !Task.isCancelled else { return }
            image = nil
            unavailable = false
            do { try await Task.sleep(for: .milliseconds(230)) } catch { return }
            let data = await model.preview(at: time)
            guard !Task.isCancelled else { return }
            image = data.flatMap { UIImage(data: $0) }
            unavailable = image == nil
        }
    }
}

struct TimeNavigator: View {
    @ObservedObject var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @State private var start: String
    @State private var end: String
    @State private var segment = false
    @State private var editingEnd = false
    @State private var name = ""
    @State private var issue: String?
    @FocusState private var typing: Bool

    init(model: PlayerModel) {
        self.model = model
        let duration = model.state.duration
        let time = min(model.state.elapsed, max(0, duration - 0.001))
        _start = State(initialValue: Timecode.format(time))
        _end = State(initialValue: Timecode.format(min(time + 10, duration)))
    }

    private var duration: Double { model.state.duration }
    private var editing: Binding<String> { editingEnd ? $end : $start }
    private var point: Double? { Timecode.parse(editing.wrappedValue) }
    private var target: VideoMark? {
        guard let a = Timecode.parse(start) else { return nil }
        let b = segment ? Timecode.parse(end) : nil
        if segment && b == nil { return nil }
        let mark = VideoMark(name: name, time: a, endTime: b)
        return mark.isValid(duration: duration) ? mark : nil
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                if geo.size.width > geo.size.height && geo.size.width >= 580 && !model.isNetwork {
                    HStack(spacing: 18) {
                        preview.frame(width: geo.size.width * 0.39)
                        ScrollView { editor.padding(.vertical, 8) }.scrollDismissesKeyboard(.immediately)
                    }.padding(.horizontal)
                } else {
                    ScrollView {
                        VStack(spacing: 16) {
                            if !model.isNetwork { preview.frame(maxWidth: 410) }
                            editor
                        }.padding().frame(maxWidth: 530).frame(maxWidth: .infinity)
                    }.scrollDismissesKeyboard(.immediately)
                }
            }
            .navigationTitle("时间定位")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(segment ? "应用循环" : "跳转") {
                        guard let target else { return }
                        model.activateMark(target)
                        dismiss()
                    }.disabled(target == nil || !model.canNavigate)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { typing = false }
                }
            }
            .onChange(of: segment) { _, _ in editingEnd = false; typing = false; issue = nil }
            .onChange(of: start) { _, _ in issue = nil }
            .onChange(of: end) { _, _ in issue = nil }
        }
    }

    private var preview: some View {
        Color.clear.aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let point, point <= duration {
                    TimePreview(model: model, time: min(point, max(0, duration - 0.05)))
                } else {
                    Image(systemName: "clock.badge.exclamationmark").font(.title).foregroundStyle(.secondary)
                }
            }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 13) {
            Picker("定位方式", selection: $segment) {
                Text("时间点").tag(false)
                Text("循环片段").tag(true)
            }.pickerStyle(.segmented)
            if segment {
                HStack(spacing: 10) {
                    endpoint("A 起点", value: start, isEnd: false)
                    endpoint("B 终点", value: end, isEnd: true)
                }
            }
            HStack {
                TextField("00:00", text: editing)
                    .font(.title2.monospacedDigit().weight(.semibold))
                    .keyboardType(.numbersAndPunctuation).autocorrectionDisabled()
                    .focused($typing).onSubmit { typing = false }
                Button { editing.wrappedValue = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.accessibilityLabel("清空时间")
                Text("/ " + Timecode.format(duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }.padding(12).background(.white.opacity(0.08), in: .rect(cornerRadius: 12))
            Text("输入秒数或时:分:秒，可带毫秒，例如 83.5 或 01:23.500。")
                .font(.caption).foregroundStyle(.secondary)
            Slider(value: Binding(
                get: { min(duration, point ?? 0) },
                set: { change(to: $0) }
            ), in: 0...max(0.001, duration)).accessibilityLabel("选择时间")
            HStack(spacing: 6) {
                forStep(-1)
                forStep(-0.1)
                forStep(0.1)
                forStep(1)
            }
            if target == nil {
                Text(segment ? "请检查起止时间，片段至少 1 秒且不能超过片长。" : "请输入有效时间，目标应早于片尾。")
                    .font(.footnote).foregroundStyle(.orange)
            }
            Divider()
            TextField("书签名称（可选）", text: $name).textFieldStyle(.roundedBorder)
                .focused($typing)
            Button {
                guard let target else { return }
                issue = model.storeMark(at: target.time, end: target.endTime, name: name)
                if issue == nil { dismiss() }
            } label: {
                Label(segment ? "保存片段书签" : "保存时间书签", systemImage: "bookmark.fill")
                    .frame(maxWidth: .infinity, minHeight: 32)
            }.buttonStyle(.borderedProminent).foregroundStyle(.black).disabled(target == nil || !model.canNavigate)
            if let issue { Text(issue).font(.footnote).foregroundStyle(.orange) }
            Text(model.isNetwork ? "网络视频的书签仅本次有效。" : "保存不会改变播放位置。可从首页「书签」再次打开。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func endpoint(_ label: String, value: String, isEnd: Bool) -> some View {
        Button {
            typing = false
            editingEnd = isEnd
        } label: {
            VStack(spacing: 4) {
                Text(label).font(.caption)
                Text(value.isEmpty ? "--:--" : value).font(.subheadline.monospacedDigit()).lineLimit(1)
            }.frame(maxWidth: .infinity).padding(.vertical, 8)
                .background((editingEnd == isEnd ? Color.mint : .white).opacity(0.12), in: .rect(cornerRadius: 10))
        }.foregroundStyle(editingEnd == isEnd ? Color.mint : .secondary)
    }

    private func forStep(_ delta: Double) -> some View {
        Button { change(to: (point ?? 0) + delta) } label: {
            Text(String(format: "%+g", delta)).monospacedDigit().frame(maxWidth: .infinity, minHeight: 30)
        }.buttonStyle(.bordered).accessibilityLabel(String(format: "%+g 秒", delta))
    }

    private func change(to time: Double) {
        typing = false
        let limit = editingEnd ? duration : max(0, duration - 0.001)
        editing.wrappedValue = Timecode.format(min(limit, max(0, time)))
    }
}
