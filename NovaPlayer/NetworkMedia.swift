import Foundation

enum NetworkIssue: LocalizedError {
    case address, credentials, directory, authentication, invalidReply, tooLarge, unavailable(Int)

    var errorDescription: String? {
        switch self {
        case .address: "请输入完整的 HTTP、HTTPS 或 RTSP 视频地址。"
        case .credentials: "请勿在地址里填写用户名或密码。需要登录的共享文件夹可通过「文件」连接。"
        case .directory: "请输入 HTTP 或 HTTPS 的 WebDAV 目录地址，不含查询参数。"
        case .authentication: "此目录需要授权。请使用允许读取的 WebDAV 地址，或通过「文件」连接 SMB 共享。"
        case .invalidReply: "服务器未返回有效的 WebDAV 目录，请检查共享路径。"
        case .tooLarge: "这个目录过大，请输入更具体的子目录地址。"
        case .unavailable(let code): "服务器返回 HTTP \(code)，请检查目录路径及 WebDAV 服务。"
        }
    }
}

struct NetworkMedia {
    enum Kind: String, Codable, CaseIterable { case stream = "视频地址", webDAV = "WebDAV" }
    let url: URL
    let kind: Kind

    init(_ input: String, kind: Kind = .stream) throws {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.count <= 8192, !raw.contains("\\"),
              raw.rangeOfCharacter(from: .controlCharacters) == nil,
              var parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(),
              ["https", "http", "rtsp"].contains(scheme), let host = parts.host, !host.isEmpty,
              host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              (1...65535).contains(parts.port ?? 1) else { throw NetworkIssue.address }
        guard parts.user == nil, parts.password == nil else { throw NetworkIssue.credentials }
        parts.scheme = scheme
        parts.fragment = nil
        if kind == .webDAV {
            guard scheme != "rtsp", parts.query == nil else { throw NetworkIssue.directory }
            if !parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath += "/" }
        }
        guard let address = parts.url else { throw NetworkIssue.address }
        self.url = address
        self.kind = kind
    }

    var canSave: Bool { url.query == nil }
    var displayName: String {
        if !canSave || url.lastPathComponent.isEmpty || url.lastPathComponent == "/" {
            return url.host ?? "网络视频"
        }
        return url.lastPathComponent
    }

    static func supportsSystemPlayback(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if url.isFileURL { return ["mp4", "mov", "m4v"].contains(ext) }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        return !["mkv", "avi", "wmv", "flv", "webm", "m2ts"].contains(ext)
    }
}

struct NetworkFavorite: Codable, Identifiable {
    var id = UUID()
    var name: String
    let url: URL
    let kind: NetworkMedia.Kind
}

private final class DAVParser: NSObject, XMLParserDelegate {
    private let directory: URL
    private var entries: [DAVEntry] = []
    private var seen = Set<URL>()
    private var href = ""
    private var inResponse = false
    private var inHref = false
    private var folder = false
    private var multistatus = false

    init(directory: URL) { self.directory = directory }

    func parse(_ data: Data) throws -> [DAVEntry] {
        guard data.count <= DAVClient.limit else { throw NetworkIssue.tooLarge }
        guard !data.isEmpty, !data.contains(0), data.range(of: Data("<!DOCTYPE".utf8)) == nil else {
            throw NetworkIssue.invalidReply
        }
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        guard parser.parse(), multistatus else { throw NetworkIssue.invalidReply }
        return entries.sorted {
            $0.folder == $1.folder ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.folder
        }
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        guard namespaceURI == "DAV:" else { return }
        switch element {
        case "multistatus": multistatus = true
        case "response":
            inResponse = true
            folder = false
            href = ""
        case "href" where inResponse && href.isEmpty: inHref = true
        case "collection" where inResponse: folder = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inHref { href += string }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        guard namespaceURI == "DAV:" else { return }
        if element == "href" { inHref = false }
        guard element == "response" else { return }
        inResponse = false
        let raw = href.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only accept direct children on the same server.
        guard !raw.isEmpty, let remote = URL(string: raw, relativeTo: directory)?.absoluteURL,
              remote.scheme?.lowercased() == directory.scheme?.lowercased(),
              remote.host?.lowercased() == directory.host?.lowercased(),
              remote.port == directory.port, remote.user == nil, remote.password == nil,
              remote.query == nil, remote.fragment == nil else { return }
        let base = directory.path.split(separator: "/")
        let path = remote.path.split(separator: "/")
        guard path.count == base.count + 1, path.starts(with: base),
              let leaf = path.last, leaf != ".", leaf != "..", !leaf.contains("\\"),
              !leaf.hasPrefix("."), !remote.absoluteString.lowercased().contains("%2f") else { return }
        let isFolder = folder || remote.hasDirectoryPath
        let url = directory.appendingPathComponent(String(leaf), isDirectory: isFolder)
        guard isFolder || ImportKind.video.accepts(url) || url.pathExtension.lowercased() == "m3u8",
              seen.insert(url).inserted else { return }
        entries.append(DAVEntry(url: url, folder: isFolder))
    }
}

struct DAVEntry: Identifiable {
    let url: URL
    let folder: Bool
    var name: String { url.lastPathComponent }
    var id: URL { url }
}

final class DAVClient: NSObject, URLSessionTaskDelegate {
    static let limit = 4 * 1024 * 1024

    static func entries(_ data: Data, at directory: URL) throws -> [DAVEntry] {
        try DAVParser(directory: directory).parse(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func list(_ directory: URL) async throws -> [DAVEntry] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: directory, timeoutInterval: 12)
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"<propfind xmlns="DAV:"><prop><resourcetype/></prop></propfind>"#.utf8)
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw NetworkIssue.invalidReply }
        switch http.statusCode {
        case 200, 207: break
        case 401, 403: throw NetworkIssue.authentication
        default: throw NetworkIssue.unavailable(http.statusCode)
        }
        guard response.expectedContentLength <= Self.limit else { throw NetworkIssue.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < Self.limit else { throw NetworkIssue.tooLarge }
            data.append(byte)
        }
        try Task.checkCancellation()
        return try Self.entries(data, at: directory)
    }
}
