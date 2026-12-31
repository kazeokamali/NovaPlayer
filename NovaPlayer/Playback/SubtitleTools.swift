import SwiftUI
import CoreText
import CoreGraphics

enum SubtitleEncoding: String, Codable, CaseIterable {
    case auto = "自动", unicode = "UTF-8", gb = "GBK / GB18030", big5 = "Big5"

    func decode(_ data: Data) throws -> (String, String) {
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            guard let value = String(data: data, encoding: .utf16) else { throw SubtitleCue.Issue.unreadable }
            return (value, "UTF-16")
        }
        if self == .auto || self == .unicode || data.starts(with: [0xef, 0xbb, 0xbf]) {
            if let value = String(data: data, encoding: .utf8) { return (value, "UTF-8") }
            if self == .unicode { throw SubtitleCue.Issue.unreadable }
        }
        // A Big5 byte sequence can also be valid GB18030. Prefer the candidate
        // with more common Chinese characters, and always allow manual override.
        let common = Set("的一是不了我在人有他这這个個们們中来來上大为為和国國地到以说說时時要就出会會可也你对對生能而子那得于於着著下自之年过過发發后後作里裡用道行所然家种種事成方多去法学學如进進前面起看好没沒开開让讓都无無吗嗎什么麼很想知道她心爱愛请請影片字幕简簡体體繁测试測試谢谢謝再见見世界")
        var best: (String, String, Int)?
        for (choice, code) in [(Self.gb, UInt32(0x0632)), (.big5, UInt32(0x0a03))]
            where self == .auto || self == choice {
            let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(code))
            guard let value = String(data: data, encoding: encoding) else { continue }
            let score = value.prefix(8192).reduce(0) { $0 + (common.contains($1) ? 1 : 0) }
            if score > (best?.2 ?? -1) { best = (value, choice.rawValue, score) }
        }
        guard let best else { throw SubtitleCue.Issue.unreadable }
        return (best.0, best.1)
    }

    func read(_ file: OpenFile) throws -> (String, String) {
        defer { withExtendedLifetime(file) {} }
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        let limit = 8 * 1024 * 1024
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw SubtitleCue.Issue.tooLarge }
        return try decode(data)
    }
}

final class PreparedCaption {
    let file: OpenFile
    let encoding: String
    private let temporary: URL?

    init(_ source: OpenFile, encoding: SubtitleEncoding) throws {
        let ext = source.url.pathExtension.lowercased()
        if ["idx", "sup", "sub"].contains(ext) {
            file = source
            self.encoding = "图形字幕"
            temporary = nil
            return
        }
        let (text, label) = try encoding.read(source)
        self.encoding = label
        if label == "UTF-8" {
            file = source
            temporary = nil
        } else {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
            try text.write(to: url, atomically: true, encoding: .utf8)
            temporary = url
            file = OpenFile(url)
        }
    }

    deinit {
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
    }
}

struct SecondaryCaption {
    let name: String
    let encoding: String
    let cues: [SubtitleCue]
    func text(at time: Double) -> String? {
        var low = 0, high = cues.count
        while low < high {
            let mid = (low + high) / 2
            if cues[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        let visible = cues[max(0, low - 12)..<low].filter { $0.end > time }.suffix(3)
        return visible.isEmpty ? nil : visible.map(\.text).joined(separator: "\n")
    }
}

// Fonts are registered only in this process and released when the film closes.
final class CaptionFont {
    let font: CGFont
    let name: String
    init?(_ data: Data) {
        guard data.count <= 16 * 1024 * 1024, let provider = CGDataProvider(data: data as CFData),
              let font = CGFont(provider), let name = font.postScriptName as String?,
              CTFontManagerRegisterGraphicsFont(font, nil) else { return nil }
        self.font = font
        self.name = name
    }
    deinit { CTFontManagerUnregisterGraphicsFont(font, nil) }
}

struct CaptionOverlay: View {
    @ObservedObject var model: PlayerModel
    let controls: Bool
    var body: some View {
        if model.state.phase == .playing || model.state.phase == .paused {
            let time = model.state.elapsed
            if let bitmap = model.bitmap {
                BitmapOverlay(subtitle: bitmap, seconds: time - Double(model.settings.subtitleDelay) / 1000)
                    .id(bitmap.name).ignoresSafeArea()
            }
            if let text = model.secondCaption?.text(at: time - Double(model.secondDelay) / 1000) {
                let style = model.settings.text
                Text(text)
                    .font(.custom(style.family, size: 290 / CGFloat(style.divisor), relativeTo: .body))
                    .fontWeight(style.bold ? .bold : .medium)
                    .foregroundStyle(Color.yellow).multilineTextAlignment(.center)
                    .lineLimit(4).minimumScaleFactor(0.7)
                    .padding(.vertical, 4).padding(.horizontal, 9)
                    .background(.black.opacity(0.65), in: .rect(cornerRadius: 7))
                    .padding(.horizontal).padding(.top, controls ? 60 : 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
    }
}

struct CaptionSettings: View {
    @ObservedObject var model: PlayerModel
    let choose: (ImportKind) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("外挂字符编码", selection: Binding(get: { model.preferences.subtitleEncoding ?? .auto },
                                                   set: model.changeEncoding)) {
                ForEach(SubtitleEncoding.allCases, id: \.self) { Text($0.rawValue) }
            }.disabled(model.loadingSubtitle)
            Text("支持 SRT、ASS、SSA、VTT、蓝光 SUP 和同名 IDX + SUB。文字乱码时请切换编码，第二字幕需重新选择。")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Button { choose(.secondary) } label: { Label("加载第二字幕", systemImage: "text.bubble") }
            if let second = model.secondCaption {
                Text(second.name).lineLimit(1).truncationMode(.middle)
                Stepper(value: $model.secondDelay, in: -60000...60000, step: 100) {
                    Text(String(format: "第二字幕 %+.1f 秒", Double(model.secondDelay) / 1000)).monospacedDigit()
                }
                HStack {
                    Button("复位") { model.secondDelay = 0 }
                    Button("关闭第二字幕") { model.clearSecondary() }
                }.buttonStyle(.bordered)
            } else {
                Text("可选一份文字字幕，在顶部同步显示。ASS 第二字幕仅显示台词。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Menu {
                Button("添加 TTF / OTF 字体") { choose(.font) }
                if !model.isNetwork { Button("读取本片 MKV 字体") { model.loadEmbeddedFonts() } }
                ForEach(model.captionFonts, id: \.name) { font in
                    Button(font.name) { model.settings.text.customFamily = font.name }
                }
                if !model.captionFonts.isEmpty {
                    Button("使用内置字体") { model.settings.text.customFamily = nil }
                    Button("移除本片加载的字体", role: .destructive) { model.clearFonts() }
                }
            } label: {
                Label(model.settings.text.customFamily ?? "本片字体管理", systemImage: "textformat")
            }
            Text("字体仅本次播放有效。只加载可信字体，ASS 主字幕可能使用自带样式。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
