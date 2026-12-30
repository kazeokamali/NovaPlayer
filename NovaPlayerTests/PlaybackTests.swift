import XCTest
import UIKit
@testable import NovaPlayer

final class PlaybackTests: XCTestCase {
    func testTrackIDsAreNotArrayPositions() {
        let tracks = Track.list(ids: [-1, 6, 42, 42], names: ["Disabled", "中文", "English", "Duplicate"])
        XCTAssertEqual(tracks, [Track(id: 6, name: "中文"), Track(id: 42, name: "English")])
        XCTAssertEqual(Track.list(ids: [9], names: []).first?.name, "轨道 9")
    }

    func testTimeAndDelay() {
        XCTAssertEqual(PlaybackState.clock(-1), "00:00")
        XCTAssertEqual(PlaybackState.clock(62.9), "01:02")
        XCTAssertEqual(PlaybackState.clock(3601), "1:00:01")
        XCTAssertEqual(PlaybackState.delayUS(-100), -100_000)
        XCTAssertEqual(PlaybackState.delayUS(100), 100_000)
        XCTAssertEqual(PlaybackState.delayUS(70_000), 60_000_000)
    }

    func testImportTypes() {
        let movie = URL(fileURLWithPath: "/test.Movie.MKV")
        XCTAssertTrue(ImportKind.video.accepts(movie))
        XCTAssertFalse(ImportKind.subtitle.accepts(movie))
        XCTAssertTrue(ImportKind.subtitle.accepts(URL(fileURLWithPath: "/字幕.Ass")))
        XCTAssertFalse(ImportKind.video.accepts(URL(fileURLWithPath: "/movie.mp4.txt")))
    }

    @MainActor
    func testPackagedMediaAndTrackSelection() async throws {
        let engine = VLCEngine()
        let movie = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        let screen = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController?.view)
        engine.surface.frame = screen.bounds
        screen.addSubview(engine.surface)
        defer { engine.close(); engine.surface.removeFromSuperview() }
        engine.open(movie)
        try await waitFor(engine) {
            $0.phase == .playing && $0.canSeek && $0.elapsed > 0 && $0.audio.count == 2 && $0.subtitles.count == 2
        }
        engine.pause()
        try await waitFor(engine) { $0.phase == .paused }
        engine.play()
        try await waitFor(engine) { $0.phase == .playing }
        engine.seek(seconds: 4)
        try await waitFor(engine) { $0.elapsed >= 3.8 && $0.elapsed < 6 }
        let state = engine.snapshot()
        let audio = try XCTUnwrap(state.audio.first { $0.id != state.audioID })
        let subtitle = try XCTUnwrap(state.subtitles.first { $0.id != state.subtitleID })
        engine.selectAudio(audio.id)
        engine.selectSubtitle(subtitle.id)
        try await waitFor(engine) { $0.audioID == audio.id && $0.subtitleID == subtitle.id }
        engine.setDelay(milliseconds: 300)
        try await waitFor(engine) { $0.delayMS == 300 }
        engine.selectSubtitle(-1)
        try await waitFor(engine) { $0.subtitleID == -1 }
        for ext in ["srt", "ass"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: "External", withExtension: ext))
            let previous = engine.snapshot().subtitles.count
            XCTAssertTrue(engine.attachSubtitle(url))
            try await waitFor(engine) { $0.subtitles.count > previous && $0.subtitleID >= 0 }
        }
        engine.open(try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4")))
        try await waitFor(engine) {
            $0.elapsed > 0 && $0.audio.count == 1 && $0.subtitles.isEmpty && $0.delayMS == 0
        }
    }

    @MainActor
    private func waitFor(_ engine: VLCEngine, file: StaticString = #filePath, line: UInt = #line,
                         condition: (PlaybackState) -> Bool) async throws {
        for _ in 0..<80 {
            if condition(engine.snapshot()) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("Timed out: \(engine.snapshot())", file: file, line: line)
        throw CancellationError()
    }
}
