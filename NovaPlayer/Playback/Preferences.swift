import Foundation

enum TrackPreference: String, Codable, CaseIterable {
    case automatic = "自动", off = "关闭", chinese = "中文", english = "英语", japanese = "日语", korean = "韩语"

    func matches(_ language: String?) -> Bool {
        guard let code = language?.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first else { return false }
        switch self {
        case .automatic, .off: return false
        case .chinese: return ["zh", "zho", "chi", "cmn", "yue", "chinese", "中文"].contains(String(code))
        case .english: return ["en", "eng", "english", "英语"].contains(String(code))
        case .japanese: return ["ja", "jpn", "japanese", "日语"].contains(String(code))
        case .korean: return ["ko", "kor", "korean", "韩语"].contains(String(code))
        }
    }

    func preferredID(in probe: MediaProbe, kind: MediaProbe.Kind, available: [Track]) -> Int32? {
        if self == .off && kind == .subtitle { return -1 }
        return probe.tracks.first { item in
            item.kind == kind && matches(item.language) && available.contains { $0.id == item.id }
        }?.id
    }
}

struct PlayerPreferences: Codable, Equatable {
    var decoder: DecoderOptions?
    var subtitleEncoding: SubtitleEncoding?
    var backgroundAudio = false
    var controlTimeout = 4
    var audioLanguage = TrackPreference.automatic
    var subtitleLanguage = TrackPreference.automatic
    var autoSubtitles = true
    var defaultRate: Float = 1
    static let controlTimeouts = [0, 3, 4, 6, 10]
    static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    static func speedLabel(_ rate: Float) -> String { String(format: "%g×", rate) }
}

enum HistoryFilter: String, CaseIterable {
    case all = "全部", favorites = "收藏", unfinished = "未看完", completed = "已看完"

    func includes(_ movie: Movie) -> Bool {
        switch self {
        case .all: true
        case .favorites: movie.favorite == true
        case .unfinished: !movie.finished
        case .completed: movie.finished
        }
    }
}

enum HistoryOrder: String, CaseIterable {
    case recent = "最近播放", name = "文件名", duration = "时长"
}

extension MediaLibrary {
    func history(matching query: String, folder: String?, filter: HistoryFilter, order: HistoryOrder) -> [Movie] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = movies.filter { movie in
            filter.includes(movie) && (folder == nil || (movie.key as NSString).deletingLastPathComponent == folder) &&
            (search.isEmpty || movie.name.localizedStandardContains(search) || location(for: movie).localizedStandardContains(search))
        }
        switch order {
        case .recent: return result
        case .name: return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .duration: return result.sorted { $0.duration > $1.duration }
        }
    }

    var disposableHistory: [Movie] {
        movies.filter { $0.favorite != true && ($0.marks ?? []).isEmpty }
    }

    mutating func removeHistory(_ ids: Set<UUID>) {
        let keys = Set(movies.filter { ids.contains($0.id) }.map(\.key))
        movies.removeAll { ids.contains($0.id) }
        if let key = playlist?.lastPlayedKey, keys.contains(key) { playlist?.lastPlayedKey = nil }
        if let indices = otherPlaylists?.indices {
            for i in indices {
                if let key = otherPlaylists?[i].lastPlayedKey, keys.contains(key) {
                    otherPlaylists?[i].lastPlayedKey = nil
                }
            }
        }
    }
}
