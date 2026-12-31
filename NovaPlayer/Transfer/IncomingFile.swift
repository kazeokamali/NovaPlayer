import Foundation

struct TransferFailure: Error {
    let status: Int
    let message: String
    init(_ status: Int, _ message: String) { self.status = status; self.message = message }
}

struct TransferRequest {
    let method: String
    let path: String
    let fields: [String: String]

    init(header: Data, authority: String) throws {
        let invalid = TransferFailure(400, "无效的传输请求。")
        guard header.count <= 16_384, let text = String(data: header, encoding: .ascii) else { throw invalid }
        var lines = text.components(separatedBy: "\r\n")
        let parts = lines.removeFirst().split(separator: " ")
        guard parts.count == 3, parts[2] == "HTTP/1.1" else { throw invalid }
        method = String(parts[0])
        path = String(parts[1])
        var values: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), colon > line.startIndex else { throw invalid }
            let key = line[..<colon].lowercased()
            guard key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
                  values[key] == nil else { throw invalid }
            values[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard values["host"] == authority,
              values["origin"] == nil || values["origin"] == "http://" + authority else {
            throw TransferFailure(403, "请使用手机上显示的完整地址。")
        }
        guard values["transfer-encoding"] == nil, values["content-encoding"] == nil else { throw invalid }
        fields = values
    }

    func uploadDetails() throws -> (name: String, size: Int64) {
        guard let length = fields["content-length"], length.utf8.allSatisfy({ (48...57).contains($0) }),
              let bytes = Int64(length), bytes > 0 else { throw TransferFailure(400, "文件为空或大小未知。") }
        guard let encoded = fields["x-nova-name"], let name = encoded.removingPercentEncoding,
              !name.isEmpty, name.utf8.count <= 225, !name.hasPrefix("."),
              name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              !name.contains("/"), !name.contains("\\"), !name.contains(":") else {
            throw TransferFailure(400, "文件名过长或包含不允许的字符。")
        }
        let url = URL(fileURLWithPath: name)
        guard [ImportKind.video, .audio, .subtitle].contains(where: { $0.accepts(url) }) else {
            throw TransferFailure(415, "请选择支持的视频、音轨或字幕文件。")
        }
        return (name, bytes)
    }
}

/// Retain only a single network chunk in memory. The final name becomes visible
/// in Files only once the exact declared byte count has arrived.
final class IncomingFile {
    let name: String
    let size: Int64
    private(set) var received: Int64 = 0
    private let folder: URL
    private let staging: URL
    private var handle: FileHandle?

    init(request: TransferRequest, folder: URL) throws {
        let details = try request.uploadDetails()
        self.name = details.name
        self.size = details.size
        self.folder = folder
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        if let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, size > max(0, free - 64 * 1024 * 1024) {
            throw TransferFailure(507, "手机可用空间不足，请清理空间后重试。")
        }
        staging = manager.temporaryDirectory.appendingPathComponent("nova-transfer-\(UUID().uuidString).part")
        guard manager.createFile(atPath: staging.path, contents: nil) else { throw TransferFailure(507, "无法创建临时文件。") }
        do { handle = try FileHandle(forWritingTo: staging) }
        catch { try? manager.removeItem(at: staging); throw error }
    }

    deinit {
        try? handle?.close()
        try? FileManager.default.removeItem(at: staging)
    }

    func append(_ data: Data) throws {
        guard let handle, Int64(data.count) <= size - received else { throw TransferFailure(400, "文件大小不符。") }
        try handle.write(contentsOf: data)
        received += Int64(data.count)
    }

    func finish() throws -> String {
        guard received == size, let handle else { throw TransferFailure(400, "文件未传输完整。") }
        try handle.close()
        self.handle = nil
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        for copy in 0...999 {
            let result = copy == 0 ? name : "\(stem) (\(copy)).\(ext)"
            let target = folder.appendingPathComponent(result, isDirectory: false)
            do {
                try FileManager.default.moveItem(at: staging, to: target)
                return result
            } catch let error as CocoaError where error.code == .fileWriteFileExists { continue }
        }
        throw TransferFailure(409, "重名文件过多，请改名后重试。")
    }
}
