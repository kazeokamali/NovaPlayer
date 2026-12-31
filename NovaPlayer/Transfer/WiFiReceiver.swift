import Darwin
import Foundation
import Network

/// All connection state and disk writes run on one serial queue. Only the
/// upload page is readable. There are no routes to browse or fetch local files.
final class WiFiReceiver: @unchecked Sendable {
    enum Event: Sendable {
        case ready, paired
        case receiving(String, Int64, Int64)
        case saved(String)
        case interrupted(String)
        case stopped(String)
    }

    private final class Peer {
        let connection: NWConnection
        var header = Data()
        var file: IncomingFile?
        var lastData = Date()
        var lastProgress = Date.distantPast
        var responding = false
        init(_ connection: NWConnection) { self.connection = connection }
    }

    let authority: String
    let code = String(format: "%06d", Int.random(in: 0...999_999))
    private let key = UUID().uuidString
    private let folder: URL
    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.kazeokamali.NovaPlayer.transfer", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var peers: [ObjectIdentifier: Peer] = [:]
    private var failures = 0
    private var retryAfter = Date.distantPast
    private var lastActivity = Date()
    private var stopped = false
    private let notify: @Sendable (Event) -> Void

    static func wifiAddress() -> String? {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return nil }
        defer { freeifaddrs(first) }
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = current {
            let item = entry.pointee
            current = item.ifa_next
            guard String(cString: item.ifa_name) == "en0", let addr = item.ifa_addr,
                  Int32(addr.pointee.sa_family) == AF_INET else { continue }
            var result = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &result, socklen_t(result.count),
                           nil, 0, NI_NUMERICHOST) == 0 { return String(cString: result) }
        }
        return nil
    }

    init(address: String, folder: URL = .documentsDirectory, notify: @escaping @Sendable (Event) -> Void) throws {
        guard let ip = IPv4Address(address),
              let port = NWEndpoint.Port(rawValue: UInt16.random(in: 49152...65534)) else {
            throw TransferFailure(400, "没有可用的 Wi-Fi 地址。")
        }
        authority = "\(address):\(port.rawValue)"
        self.folder = folder
        self.notify = notify
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(ip), port: port)
        if address != "127.0.0.1" { params.requiredInterfaceType = .wifi }
        listener = try NWListener(using: params)
    }

    func start() {
        queue.async { [self] in
            guard !stopped, timer == nil else { return }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.stopped else { return }
                switch state {
                case .ready: self.notify(.ready)
                case .waiting, .failed: self.shutdown("无法开启传片。请检查 Wi-Fi 和本地网络权限，然后重试。")
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self, !self.stopped, self.peers.count < 8 else { connection.cancel(); return }
                let peer = Peer(connection)
                self.peers[ObjectIdentifier(peer)] = peer
                connection.start(queue: self.queue)
                self.read(peer)
            }
            listener.start(queue: queue)
            let clock = DispatchSource.makeTimerSource(queue: queue)
            clock.schedule(deadline: .now() + 5, repeating: 5)
            clock.setEventHandler { [weak self] in self?.checkTimeouts() }
            timer = clock
            clock.resume()
        }
    }

    func stop() { queue.async { [self] in shutdown(nil) } }

    private func shutdown(_ reason: String?) {
        guard !stopped else { return }
        stopped = true
        timer?.cancel()
        timer = nil
        listener.cancel()
        for peer in Array(peers.values) { close(peer) }
        if let reason { notify(.stopped(reason)) }
    }

    private func checkTimeouts() {
        if -lastActivity.timeIntervalSinceNow > 900 { shutdown("已闲置 15 分钟，传片已关闭。"); return }
        for peer in Array(peers.values) where -peer.lastData.timeIntervalSinceNow > (peer.file == nil ? 20 : 60) {
            close(peer)
        }
    }

    private func close(_ peer: Peer) {
        guard peers.removeValue(forKey: ObjectIdentifier(peer)) != nil else { return }
        if peer.file != nil && !stopped { notify(.interrupted("连接中断，未完成的文件已丢弃。")) }
        peer.file = nil
        peer.connection.cancel()
    }

    private func read(_ peer: Peer) {
        peer.connection.receive(minimumIncompleteLength: 1, maximumLength: 128 * 1024) {
            [weak self, weak peer] chunk, _, done, error in
            guard let self, let peer, !self.stopped, !peer.responding else { return }
            guard error == nil, let chunk, !chunk.isEmpty else { self.close(peer); return }
            peer.lastData = Date()
            do {
                if peer.file == nil { try self.acceptHeader(peer, chunk: chunk) }
                else { try self.consume(peer, chunk: chunk) }
                if !peer.responding {
                    if done { self.close(peer) }
                    else { self.read(peer) }
                }
            } catch let issue as TransferFailure {
                self.respond(peer, issue.status, text: issue.message)
            } catch {
                self.respond(peer, 507, text: "写入失败，请检查手机剩余空间。")
            }
        }
    }

    private func acceptHeader(_ peer: Peer, chunk: Data) throws {
        peer.header.append(chunk)
        guard let delimiter = peer.header.range(of: Data("\r\n\r\n".utf8)) else {
            if peer.header.count > 16_384 { throw TransferFailure(431, "请求头过长。") }
            return
        }
        let request = try TransferRequest(header: peer.header.prefix(upTo: delimiter.lowerBound), authority: authority)
        let body = peer.header.suffix(from: delimiter.upperBound)
        peer.header = Data()
        switch (request.method, request.path) {
        case ("GET", "/"):
            guard let url = Bundle.main.url(forResource: "Transfer", withExtension: "html"),
                  let page = try? String(contentsOf: url, encoding: .utf8) else {
                throw TransferFailure(500, "传片页面不可用。")
            }
            respond(peer, 200, text: page, html: true)
        case ("POST", "/pair"):
            guard Date() >= retryAfter else { throw TransferFailure(429, "尝试过多，请等 30 秒再连接。") }
            guard request.fields["x-nova-code"] == code else {
                failures += 1
                if failures >= 5 { failures = 0; retryAfter = Date().addingTimeInterval(30) }
                throw TransferFailure(403, "配对码不正确，请查看手机上的 6 位数字。")
            }
            failures = 0
            lastActivity = Date()
            notify(.paired)
            respond(peer, 200, text: key)
        case ("PUT", "/upload"):
            guard request.fields["x-nova-key"] == key else { throw TransferFailure(401, "请重新配对。") }
            guard !peers.values.contains(where: { $0.file != nil }) else {
                throw TransferFailure(409, "手机正在接收其他文件，请稍后重试。")
            }
            peer.file = try IncomingFile(request: request, folder: folder)
            if request.fields["expect"]?.lowercased() == "100-continue" {
                peer.connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
            }
            try consume(peer, chunk: body)
        default: throw TransferFailure(404, "未找到页面。")
        }
    }

    private func consume(_ peer: Peer, chunk: Data) throws {
        guard let file = peer.file else { return }
        try file.append(chunk)
        lastActivity = Date()
        if file.received == file.size {
            let savedName = try file.finish()
            peer.file = nil
            notify(.saved(savedName))
            respond(peer, 201, text: savedName)
        } else if -peer.lastProgress.timeIntervalSinceNow > 0.2 {
            peer.lastProgress = Date()
            notify(.receiving(file.name, file.received, file.size))
        }
    }

    private func respond(_ peer: Peer, _ status: Int, text: String, html: Bool = false) {
        if peer.file != nil {
            peer.file = nil
            notify(.interrupted(text))
        }
        peer.responding = true
        let type = html ? "text/html" : "text/plain"
        let header = "HTTP/1.1 \(status) \(status < 300 ? "OK" : "Error")\r\n" +
            "Connection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n" +
            "Content-Security-Policy: default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; " +
            "connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'\r\n" +
            "Content-Type: \(type); charset=utf-8\r\nContent-Length: \(text.utf8.count)\r\n\r\n"
        peer.connection.send(content: Data((header + text).utf8), completion: .contentProcessed { [weak self, weak peer] _ in
            if let peer { self?.close(peer) }
        })
    }
}
