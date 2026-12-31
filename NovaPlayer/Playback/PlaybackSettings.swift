import Foundation

struct EqualizerSettings: Equatable, Codable {
    enum Preset: String, CaseIterable {
        case flat = "平直", speech = "对白清晰", bass = "低音增强", night = "夜间轻听", cinema = "影院"

        var gains: [Float] {
            switch self {
            case .flat:   [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
            case .speech: [-4, -3, -1, 1, 3, 4, 2, 0, -1, -2]
            case .bass:   [5, 4, 2, 0, -1, 0, 0, 1, 1, 0]
            case .night:  [-6, -4, -2, 0, 2, 2, 0, -2, -3, -4]
            case .cinema: [4, 3, 1, -1, 0, 2, 3, 2, 1, 0]
            }
        }
    }

    static let labels = ["60", "170", "310", "600", "1k", "3k", "6k", "12k", "14k", "16k"]
    var enabled = false
    var gains = Preset.flat.gains
    var preamp: Float = 0

    var name: String {
        Preset.allCases.first { $0.gains == gains }?.rawValue ?? "自定义"
    }

    mutating func apply(_ preset: Preset) {
        enabled = true
        gains = preset.gains
        preamp = -(gains.max() ?? 0)
    }
}

enum VideoRatio: String, CaseIterable, Codable {
    case original = "原始", wide = "16:9", classic = "4:3", square = "1:1", cinema = "239:100", vertical = "9:16"
    var label: String { self == .cinema ? "2.39:1" : rawValue }
}

struct Framing: Equatable, Codable {
    var aspect = VideoRatio.original
    var crop = VideoRatio.original
    var turns = 0
    var mirror = false
}

struct TextStyle: Equatable, Codable {
    enum Typeface: String, CaseIterable, Codable {
        case ping = "苹方", song = "宋体", helvetica = "Helvetica", courier = "Courier"
        var family: String {
            switch self {
            case .ping: "PingFang SC"
            case .song: "Songti SC"
            default: rawValue
            }
        }
    }

    enum Ink: String, CaseIterable, Codable {
        case white = "白色", yellow = "明黄", mint = "薄荷", sky = "天蓝", rose = "粉色"
        var rgb: Int {
            switch self {
            case .white: 0xFFFFFF
            case .yellow: 0xFFE359
            case .mint: 0x78F3CF
            case .sky: 0x84D8FF
            case .rose: 0xFFABCD
            }
        }
    }

    enum Position: String, CaseIterable, Codable {
        case bottom = "底部", raised = "上移", higher = "再升高"
        var margin: Int {
            switch self {
            case .bottom: 0
            case .raised: 48
            case .higher: 96
            }
        }
    }

    var customFamily: String?
    var family: String { customFamily ?? font.family }
    var font = Typeface.ping
    var ink = Ink.white
    var bold = false
    // VLC FreeType uses a divisor of the output height.
    var divisor = 16
    var position = Position.bottom
}

struct PlaybackSettings: Equatable, Codable {
    var picture = Picture()
    var equalizer = EqualizerSettings()
    var framing = Framing()
    var text = TextStyle()
    var subtitleDelay = 0
    var audioDelay = 0

    var defaultsForOtherVideos: PlaybackSettings {
        var copy = self
        copy.framing = Framing()
        copy.audioDelay = 0
        copy.subtitleDelay = 0
        return copy
    }
}

struct LoopRange: Equatable {
    private(set) var a: Double?
    private(set) var b: Double?
    var enabled = false
    var complete: Bool { a != nil && b != nil }

    mutating func markStart(_ time: Double) {
        a = max(0, time)
        b = nil
        enabled = false
    }

    @discardableResult
    mutating func markEnd(_ time: Double) -> Bool {
        guard let a, time.isFinite, time >= a + 1 else { return false }
        b = time
        enabled = true
        return true
    }

    func restartTime(_ state: PlaybackState) -> Double? {
        guard enabled, let a, let b else { return nil }
        if state.phase == .ended { return a }
        guard state.phase == .playing, state.canSeek else { return nil }
        return state.elapsed >= b || state.elapsed + 0.35 < a ? a : nil
    }
}
