import Foundation

enum ResumeMode: String, Codable, CaseIterable {
    case ask = "每次询问"
    case resume = "自动续播"
    case restart = "从头开始"
}

struct Movie: Codable, Identifiable {
    var id = UUID()
    var key: String
    var name: String
    var location: String
    var bookmark: Data?
    var folderID: UUID?
    var relativePath: String?
    var lastPlayed = Date()
    var elapsed = 0.0
    var duration = 0.0
    var finished = false
    var audioID: Int32?
    var subtitleID: Int32?
    var externalSubtitle: SubtitleReference?
    var rate: Float = 1
    var settings: PlaybackSettings?
    var marks: [VideoMark]?
    var favorite: Bool?

    var sample: Bool { key.hasPrefix("sample:") }
    var resumeTime: Double? {
        guard !finished, duration > 0, elapsed >= min(5, duration * 0.2),
              duration - elapsed > min(10, duration * 0.05) else { return nil }
        return elapsed
    }

    mutating func record(_ state: PlaybackState) {
        if state.duration > 0 { duration = state.duration }
        finished = state.phase == .ended
        elapsed = finished ? duration : min(max(0, state.elapsed), duration)
    }
}

struct Place: Codable, Identifiable {
    var id = UUID()
    var path: String
    var bookmark: Data
    var alias = ""
    var pinned = false
    var visited = Date()
    var isDocumentsFolder: Bool { path == URL.documentsDirectory.standardizedFileURL.path }
    var name: String { alias.isEmpty ? (path as NSString).lastPathComponent : alias }
}

struct MediaLibrary: Codable {
    var movies: [Movie] = []
    var places: [Place] = []
    var mode: ResumeMode = .ask
    var defaults: PlaybackSettings?
    var playlist: Playlist?
    var otherPlaylists: [Playlist]?
    var networkFavorites: [NetworkFavorite]?
    var skipSeconds: Int?
    var preferences: PlayerPreferences?

    var currentList: Playlist { playlist ?? Playlist() }

    var playlists: [Playlist] {
        ([currentList] + (otherPlaylists ?? [])).sorted {
            if $0.identity == nil || $1.identity == nil { return $0.identity == nil && $1.identity != nil }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func listName(_ raw: String, except id: String? = nil) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 40, name.rangeOfCharacter(from: .controlCharacters) == nil,
              !playlists.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame })
        else { return nil }
        return name
    }

    @discardableResult
    mutating func selectList(_ id: String) -> Bool {
        guard var others = otherPlaylists, let index = others.firstIndex(where: { $0.id == id }) else { return false }
        let previous = currentList
        playlist = others[index]
        others[index] = previous
        otherPlaylists = others
        return true
    }

    @discardableResult
    mutating func createList(_ raw: String) -> Bool {
        guard let name = listName(raw) else { return false }
        let previous = currentList
        otherPlaylists = (otherPlaylists ?? []) + [previous]
        playlist = Playlist(identity: .init(name: name))
        return true
    }

    @discardableResult
    mutating func renameList(_ raw: String) -> Bool {
        guard currentList.identity != nil, let name = listName(raw, except: currentList.id) else { return false }
        playlist?.identity?.name = name
        return true
    }

    @discardableResult
    mutating func deleteCurrentList() -> Bool {
        let deleting = currentList
        guard deleting.identity != nil, selectList(Playlist().id) else { return false }
        otherPlaylists?.removeAll { $0.id == deleting.id }
        return true
    }

    mutating func relocate(_ key: String, to movie: Movie) {
        playlist?.relocate(key, to: movie)
        if let indices = otherPlaylists?.indices {
            for i in indices { otherPlaylists?[i].relocate(key, to: movie) }
        }
    }

    struct SavedMark: Identifiable {
        let movie: Movie
        let mark: VideoMark
        var id: UUID { mark.id }
    }

    func savedMarks(matching input: String) -> [SavedMark] {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return movies.flatMap { movie -> [SavedMark] in
            guard let marks = movie.marks, !marks.isEmpty else { return [] }
            let all = query.isEmpty || movie.name.localizedStandardContains(query) ||
                location(for: movie).localizedStandardContains(query)
            return marks.compactMap { mark in
                guard all || mark.name.localizedStandardContains(query) else { return nil }
                return SavedMark(movie: movie, mark: mark)
            }
        }
    }

    var orderedPlaces: [Place] {
        places.sorted { a, b in a.pinned == b.pinned ? a.visited > b.visited : a.pinned }
    }

    mutating func put(_ movie: Movie) {
        movies.removeAll { $0.id == movie.id || $0.key == movie.key }
        movies.insert(movie, at: 0)
    }

    mutating func register(_ url: URL, bookmark: Data, replacing id: UUID? = nil) -> Place {
        let path = url.standardizedFileURL.path
        var place = places.first { $0.id == id } ?? places.first { $0.path == path }
            ?? Place(path: path, bookmark: bookmark)
        place.path = path
        place.bookmark = bookmark
        place.visited = Date()
        places.removeAll { $0.id == place.id }
        places.append(place)
        return place
    }

    func location(for movie: Movie) -> String {
        guard let place = places.first(where: { $0.id == movie.folderID }),
              let relative = movie.relativePath else { return movie.location }
        return ([place.name] + relative.split(separator: "/").dropLast().map(String.init)).joined(separator: " › ")
    }

    static func displayPath(_ url: URL) -> String {
        let path = url.pathComponents
        if let i = path.firstIndex(of: "com~apple~CloudDocs") {
            return (["iCloud 云盘"] + Array(path.dropFirst(i + 1))).joined(separator: " › ")
        }
        let parts = path.suffix(3).filter { $0 != "/" && UUID(uuidString: $0) == nil }
        return parts.isEmpty ? "文件" : parts.joined(separator: " › ")
    }

    static var storageURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("NovaLibrary.json")
    }

    static func load(from url: URL) throws -> MediaLibrary {
        guard FileManager.default.fileExists(atPath: url.path) else { return MediaLibrary() }
        return try JSONDecoder().decode(MediaLibrary.self, from: Data(contentsOf: url))
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}

// A file selected inside a folder must retain the folder's grant for the whole VLC session.
final class OpenFile {
    let url: URL
    let parent: OpenFile?
    private let scoped: Bool

    init(_ url: URL, parent: OpenFile? = nil) {
        self.url = url
        self.parent = parent
        scoped = url.isFileURL && url.startAccessingSecurityScopedResource()
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }

    func bookmark() throws -> Data {
        try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func resolve(_ data: Data) throws -> OpenFile {
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [.withoutUI],
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        // Fresh bookmarks are created for both files and folders on successful access.
        return OpenFile(url)
    }

    var readable: Bool {
        FileManager.default.isReadableFile(atPath: url.path) &&
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    func child(_ relative: String) -> OpenFile? {
        let parts = relative.components(separatedBy: "/")
        guard !parts.contains(where: { $0 == ".." || $0 == "." || $0.isEmpty }) else { return nil }
        let child = url.appendingPathComponent(relative)
        guard child.resolvingSymlinksInPath().path.hasPrefix(url.resolvingSymlinksInPath().path + "/") else { return nil }
        return OpenFile(child, parent: self)
    }

    static func reopen(_ movie: Movie, in place: Place?) -> OpenFile? {
        if movie.sample, let url = Bundle.main.url(forResource: movie.name, withExtension: nil) {
            return OpenFile(url)
        }
        if let data = movie.bookmark, let file = try? resolve(data), file.readable { return file }
        if let place, let relative = movie.relativePath, let root = try? resolve(place.bookmark),
           let file = root.child(relative), file.readable { return file }
        return nil
    }
}

struct DirectoryListing {
    struct Entry: Identifiable {
        let name: String
        let directory: Bool
        var id: String { name }
    }

    let place: Place
    let root: OpenFile
    let components: [String]
    let entries: [Entry]

    func relative(_ name: String) -> String { (components + [name]).joined(separator: "/") }

    static func read(_ place: Place, root: OpenFile, components: [String]) throws -> DirectoryListing {
        let dir = components.isEmpty ? root : root.child(components.joined(separator: "/"))
        guard let dir else { throw CocoaError(.fileReadNoPermission) }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        let urls = try FileManager.default.contentsOfDirectory(at: dir.url, includingPropertiesForKeys: Array(keys),
                                                               options: [.skipsHiddenFiles])
        let entries = urls.compactMap { url -> Entry? in
            guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true else { return nil }
            let folder = values.isDirectory == true
            guard folder || (values.isRegularFile == true && ImportKind.video.accepts(url)) else { return nil }
            return Entry(name: url.lastPathComponent, directory: folder)
        }.sorted { a, b in
            if a.directory != b.directory { return a.directory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return DirectoryListing(place: place, root: root, components: components, entries: entries)
    }
}
