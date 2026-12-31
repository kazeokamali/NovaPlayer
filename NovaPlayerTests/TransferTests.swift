import XCTest
@testable import NovaPlayer

final class TransferTests: XCTestCase {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func request(_ name: String, size: String = "4") throws -> TransferRequest {
        let header = "PUT /upload HTTP/1.1\r\nHost: 127.0.0.1:4000\r\nX-Nova-Name: \(name)\r\nContent-Length: \(size)"
        return try TransferRequest(header: Data(header.utf8), authority: "127.0.0.1:4000")
    }

    func testFileSharingEnabledInHostApp() {
        for key in ["UIFileSharingEnabled", "LSSupportsOpeningDocumentsInPlace"] {
            XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: key) as? Bool, true, key)
        }
    }

    func testRefreshFindsExternallyCopiedVideoAndKeepsSidecar() throws {
        let dir = try temporaryFolder()
        let root = OpenFile(dir)
        let place = Place(path: dir.path, bookmark: try root.bookmark())
        let before = try DirectoryListing.read(place, root: root, components: [])
        XCTAssertTrue(before.entries.isEmpty)
        let source = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        try FileManager.default.copyItem(at: source, to: dir.appendingPathComponent("影片.mkv"))
        try Data("字幕".utf8).write(to: dir.appendingPathComponent("影片.srt"))
        let after = try DirectoryListing.read(before.place, root: before.root, components: before.components)
        XCTAssertEqual(after.entries.map(\.name), ["影片.mkv"])
        XCTAssertTrue(try XCTUnwrap(after.root.child("影片.srt")).readable)
    }

    func testNamesAndLengths() throws {
        for bad in ["..%2fclip.mkv", "%2fclip.mp4", "x%5Cclip.mov", "%2eclip.avi", "a%00.mp4",
                    "%0Aclip.mkv", "clip.exe", "a.mp4.html", "a%3ab.mp4", "a%zz.mp4"] {
            XCTAssertThrowsError(try request(bad).uploadDetails(), bad)
        }
        for bad in ["0", "-2", "0x10", "15\r\nContent-Length: 15", "100\r\nTransfer-Encoding: chunked"] {
            XCTAssertThrowsError(try request("a.mp4", size: bad).uploadDetails())
        }
        for name in ["Movie.MKV", "clip.mp4", "a.srt", "a.ass", "a.wav", "a.m4a"] {
            XCTAssertEqual(try request(name).uploadDetails().name, name)
        }
        XCTAssertEqual(try request("big.mkv", size: "8589934592").uploadDetails().size, 8_589_934_592)
        let header = "POST /pair HTTP/1.1\r\nHost: 127.0.0.1:4000\r\nOrigin: https://example.org"
        XCTAssertThrowsError(try TransferRequest(header: Data(header.utf8), authority: "127.0.0.1:4000"))
        XCTAssertThrowsError(try TransferRequest(header: Data("GET / HTTP/1.1\r\nHost: other".utf8), authority: "127.0.0.1:4000"))
    }

    func testPartialUploadsNeverAppearOrReplaceExistingFiles() throws {
        let root = try temporaryFolder()
        let file = try IncomingFile(request: request("clip.mp4"), folder: root)
        try file.append(Data([1, 2]))
        XCTAssertThrowsError(try file.finish())
        XCTAssertThrowsError(try file.append(Data([3, 4, 5])))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
        try file.append(Data([3, 4]))
        let original = root.appendingPathComponent("clip.mp4")
        try Data([8]).write(to: original)
        XCTAssertEqual(try file.finish(), "clip (1).mp4")
        XCTAssertEqual(try Data(contentsOf: original), Data([8]))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("clip (1).mp4")), Data([1, 2, 3, 4]))
    }

    func testBrowserPairingAndStreamedUploadOnLoopback() async throws {
        let root = try temporaryFolder()
        let ready = expectation(description: "Listening locally")
        let receiver = try WiFiReceiver(address: "127.0.0.1", folder: root) { event in
            if case .ready = event { ready.fulfill() }
        }
        receiver.start()
        defer { receiver.stop() }
        await fulfillment(of: [ready], timeout: 6)
        let base = "http://" + receiver.authority
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        func send(_ method: String, _ route: String, code: String? = nil, key: String? = nil,
                  bytes: Data? = nil) async throws -> (Int, String) {
            var req = URLRequest(url: try XCTUnwrap(URL(string: base + route)))
            req.httpMethod = method
            req.timeoutInterval = 8
            req.setValue(base, forHTTPHeaderField: "Origin")
            req.setValue(code, forHTTPHeaderField: "X-Nova-Code")
            req.setValue(key, forHTTPHeaderField: "X-Nova-Key")
            req.setValue("%E8%A7%86%E9%A2%91%20A.mkv", forHTTPHeaderField: "X-Nova-Name")
            req.httpBody = bytes
            let (data, response) = try await session.data(for: req)
            return (try XCTUnwrap(response as? HTTPURLResponse).statusCode, String(decoding: data, as: UTF8.self))
        }
        let page = try await send("GET", "/")
        XCTAssertEqual(page.0, 200)
        XCTAssertTrue(page.1.contains("NovaPlayer"))
        let wrong = try await send("POST", "/pair", code: "invalid")
        XCTAssertEqual(wrong.0, 403)
        let denied = try await send("PUT", "/upload", bytes: Data([1]))
        XCTAssertEqual(denied.0, 401)
        let pair = try await send("POST", "/pair", code: receiver.code)
        XCTAssertEqual(pair.0, 200)
        XCTAssertNotNil(UUID(uuidString: pair.1))
        let sample = try Data(contentsOf: XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv")))
        let result = try await send("PUT", "/upload", key: pair.1, bytes: sample)
        XCTAssertEqual(result.0, 201)
        XCTAssertEqual(result.1, "视频 A.mkv")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(result.1)), sample)
        let readback = try await send("GET", "/%E8%A7%86%E9%A2%91%20A.mkv", key: pair.1)
        XCTAssertEqual(readback.0, 404)
    }
}
