import Foundation

struct Chapter: Identifiable, Equatable {
    let id: Int
    let name: String
    let time: Double

    static func list(_ items: [Any]) -> [Chapter] {
        items.enumerated().compactMap { index, item in
            guard let dict = item as? [String: Any],
                  let ms = dict["VLCChapterDescriptionTimeOffset"] as? NSNumber,
                  ms.doubleValue >= 0 else { return nil }
            let name = (dict["VLCChapterDescriptionName"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Chapter(id: index, name: name.isEmpty ? "章节 \(index + 1)" : name,
                           time: ms.doubleValue / 1000)
        }.sorted { $0.time < $1.time }
    }
}

struct VideoMark: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    let time: Double
    var endTime: Double?

    var timeLabel: String {
        let start = Timecode.format(time)
        guard let endTime else { return start }
        return start + " – " + Timecode.format(endTime)
    }

    func isValid(duration: Double) -> Bool {
        guard duration.isFinite, time.isFinite, time >= 0, time < duration else { return false }
        guard let endTime else { return true }
        return endTime.isFinite && endTime <= duration && endTime >= time + 1
    }
}

enum PlayOrder: String, Codable, CaseIterable {
    case sequential = "顺序连播"
    case stop = "播完停止"
    case repeatOne = "单片循环"
    case repeatAll = "列表循环"

    var symbol: String {
        switch self {
        case .sequential: "arrow.right"
        case .stop: "stop.circle"
        case .repeatOne: "repeat.1"
        case .repeatAll: "repeat"
        }
    }
}

// Queue entries hold file grants independently of watch history. Never copy progress
// or user marks into the queue, so removing a history entry really clears them.
struct PlaylistItem: Codable, Identifiable {
    var id: String { key }
    let key: String
    let name: String
    let location: String
    let bookmark: Data?
    let folderID: UUID?
    let relativePath: String?

    init(_ movie: Movie) {
        key = movie.key
        name = movie.name
        location = movie.location
        bookmark = movie.bookmark
        folderID = movie.folderID
        relativePath = movie.relativePath
    }

    func movie(in library: MediaLibrary) -> Movie {
        var movie = library.movies.first { $0.key == key } ?? Movie(key: key, name: name, location: location)
        if let bookmark { movie.bookmark = bookmark }
        if let folderID, library.places.contains(where: { $0.id == folderID }) {
            movie.folderID = folderID
            movie.relativePath = relativePath
        }
        return movie
    }
}

struct Playlist: Codable, Identifiable {
    // Legacy single queues decode with no identity and keep the stable default ID.
    struct Identity: Codable {
        var id = UUID()
        var name: String
    }

    var identity: Identity?
    var items: [PlaylistItem] = []
    var order: PlayOrder = .sequential
    var lastPlayedKey: String?
    var id: String { identity?.id.uuidString ?? "default" }
    var name: String { identity?.name ?? "默认列表" }

    mutating func relocate(_ oldKey: String, to movie: Movie) {
        guard let index = items.firstIndex(where: { $0.key == oldKey }) else { return }
        items[index] = PlaylistItem(movie)
        items = items.enumerated().filter { $0.offset == index || $0.element.key != movie.key }.map(\.element)
        if lastPlayedKey == oldKey { lastPlayedKey = movie.key }
    }

    func continuation(in library: MediaLibrary) -> PlaylistItem? {
        guard let key = lastPlayedKey, let item = items.first(where: { $0.key == key }),
              let movie = library.movies.first(where: { $0.key == key }) else { return nil }
        if movie.finished { return target(from: key, automatic: true) }
        return item
    }

    mutating func append(_ additions: [PlaylistItem]) {
        var indexes = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.key, $0) })
        for item in additions {
            if let index = indexes[item.key] { items[index] = item }
            else {
                indexes[item.key] = items.count
                items.append(item)
            }
        }
    }

    mutating func move(_ key: String, by offset: Int) {
        guard let index = items.firstIndex(where: { $0.key == key }),
              items.indices.contains(index + offset) else { return }
        let item = items.remove(at: index)
        items.insert(item, at: index + offset)
    }

    func target(from key: String, offset: Int = 1, automatic: Bool) -> PlaylistItem? {
        guard let index = items.firstIndex(where: { $0.key == key }) else { return nil }
        if automatic && order == .stop { return nil }
        if automatic && order == .repeatOne { return items[index] }
        let next = index + offset
        if items.indices.contains(next) { return items[next] }
        guard order == .repeatAll else { return nil }
        return offset > 0 ? items.first : items.last
    }
}
