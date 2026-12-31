import Foundation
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
