import Foundation

// Track IDs for external files are assigned anew by VLC on each open.
enum SubtitleReference: Codable, Equatable {
    case bookmark(Data)
    case sibling(String)
    case sample(String)

    static func manual(_ file: OpenFile) -> SubtitleReference? {
        if file.url.deletingLastPathComponent().path == Bundle.main.bundlePath {
            return .sample(file.url.lastPathComponent)
        }
        return (try? file.bookmark()).map(Self.bookmark)
    }

    func resolve(in folder: OpenFile?) -> OpenFile? {
        let file: OpenFile?
        switch self {
        case .bookmark(let data): file = try? OpenFile.resolve(data)
        case .sibling(let name):
            guard !name.contains("/") else { return nil }
            file = folder?.child(name)
        case .sample(let name):
            guard ["External.srt", "External.ass"].contains(name) else { return nil }
            file = Bundle.main.url(forResource: name, withExtension: nil).map { OpenFile($0) }
        }
        guard let file, file.url.isFileURL, ImportKind.subtitle.accepts(file.url), file.readable else { return nil }
        return file
    }
}

struct SubtitleSource: Identifiable {
    var id: URL { file.url }
    let file: OpenFile
    let reference: SubtitleReference?
    var name: String { file.url.lastPathComponent }
}

struct SubtitleDiscovery {
    var folder: OpenFile?
    var names: [String] = []
    var restored: SubtitleSource?
    var missing = false

    // Match a complete title, never a prefix such as Episode1 in Episode10.
    static func matches(_ filename: String, video: String) -> Bool {
        guard !filename.hasPrefix("."), ImportKind.subtitle.accepts(URL(fileURLWithPath: filename)) else { return false }
        let stem = (filename as NSString).deletingPathExtension.lowercased()
        let title = (video as NSString).deletingPathExtension.lowercased()
        guard !title.isEmpty else { return false }
        if stem == title { return true }
        guard stem.hasPrefix(title + ".") else { return false }
        let tags = stem.dropFirst(title.count + 1).split(separator: ".", omittingEmptySubsequences: false)
        return tags.allSatisfy { tag in
            !tag.isEmpty && tag.count <= 16 && tag.first?.isLetter == true &&
            tag.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        }
    }

    static func find(for movie: Movie, video: OpenFile, place: Place?) -> Self {
        var result = Self()
        if let place, let relative = movie.relativePath,
           let root = video.parent ?? (try? OpenFile.resolve(place.bookmark)),
           let expected = root.child(relative),
           expected.url.standardizedFileURL == video.url.standardizedFileURL {
            let path = (relative as NSString).deletingLastPathComponent
            result.folder = path.isEmpty ? root : root.child(path)
            if let folder = result.folder {
                let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
                let urls = try? FileManager.default.contentsOfDirectory(at: folder.url,
                    includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
                result.names = (urls ?? []).compactMap { url -> String? in
                    guard matches(url.lastPathComponent, video: movie.name),
                          let info = try? url.resourceValues(forKeys: keys),
                          info.isRegularFile == true, info.isSymbolicLink != true else { return nil }
                    return url.lastPathComponent
                }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            }
        }
        // An explicit embedded track or "off" always wins over auto detection.
        guard movie.subtitleID == nil else { return result }
        let exact = result.names.filter {
            ($0 as NSString).deletingPathExtension.caseInsensitiveCompare(
                (movie.name as NSString).deletingPathExtension) == .orderedSame
        }
        let preferred = exact.isEmpty ? result.names : exact
        let automatic: SubtitleReference? = preferred.count == 1 ? .sibling(preferred[0]) : nil
        if let ref = movie.externalSubtitle ?? automatic {
            if let file = ref.resolve(in: result.folder) {
                result.restored = SubtitleSource(file: file, reference: ref)
            } else { result.missing = movie.externalSubtitle != nil }
        }
        return result
    }
}

struct SubtitleCue: Identifiable, Equatable {
    let id: Int
    let start: Double
    let end: Double
    let text: String

    func target(delayMS: Int) -> Double { max(0, start + Double(delayMS) / 1000) }

    enum Issue: LocalizedError {
        case tooLarge, unreadable
        var errorDescription: String? {
            switch self {
            case .tooLarge: "字幕超过 8 MB 或 50,000 条，无法建立搜索列表。仍可正常使用播放器字幕。"
            case .unreadable: "没有读到台词，请检查字幕格式或将文件另存为 UTF-8。"
            }
        }
    }

    static func read(_ file: OpenFile) throws -> [Self] {
        defer { withExtendedLifetime(file) {} }
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        let limit = 8 * 1024 * 1024
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw Issue.tooLarge }
        let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
        guard let text = String(data: data, encoding: utf16 ? .utf16 : .utf8) else { throw Issue.unreadable }
        return try parse(text, ext: file.url.pathExtension)
    }

    private static func time(_ input: String) -> Double? {
        let parts = input.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            .components(separatedBy: ":")
        guard (2...3).contains(parts.count),
              let h = Int(parts.count == 3 ? parts[0] : "0"), (0...999).contains(h),
              let m = Int(parts[parts.count - 2]), (0..<60).contains(m),
              let s = Double(parts[parts.count - 1]), s >= 0, s < 60 else { return nil }
        return Double(h * 3600 + m * 60) + s
    }

    static func parse(_ source: String, ext: String) throws -> [Self] {
        let lines = source.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        let script = ["ass", "ssa"].contains(ext.lowercased())
        var cues: [Self] = []
        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            i += 1
            var start: Double?
            var end: Double?
            var text: String
            if script {
                guard line.lowercased().hasPrefix("dialogue:") else { continue }
                let fields = line.split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false)
                guard fields.count == 10 else { continue }
                start = time(String(fields[1]))
                end = time(String(fields[2]))
                text = String(fields[9]).replacingOccurrences(of: #"\{\\[^}]*\}"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\h", with: " ")
            } else {
                if line == "NOTE" || line.hasPrefix("NOTE ") || line == "STYLE" || line == "REGION" {
                    while i < lines.count && !lines[i].isEmpty { i += 1 }
                    continue
                }
                let pair = line.components(separatedBy: "-->")
                guard pair.count == 2, let finish = pair[1].split(whereSeparator: { $0.isWhitespace }).first else { continue }
                start = time(pair[0])
                end = time(String(finish))
                let first = i
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty { i += 1 }
                text = lines[first..<i].joined(separator: "\n")
                    .replacingOccurrences(of: #"<[^>\n]+>"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                    .replacingOccurrences(of: "&amp;", with: "&")
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let start, let end, end > start, !text.isEmpty else { continue }
            guard cues.count < 50_000 else { throw Issue.tooLarge }
            cues.append(Self(id: cues.count, start: start, end: end, text: text))
        }
        guard !cues.isEmpty else { throw Issue.unreadable }
        return cues.sorted { $0.start < $1.start }
    }
}
