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
    func testVLCOriginalFrameAndAdjustments() async throws {
        let engine = VLCEngine()
        let destination = CapturedFrame.destination()
        let idle = await engine.capture(to: destination, at: 0)
        XCTAssertFalse(idle)
        let screen = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController?.view)
        engine.surface.frame = screen.bounds
        screen.addSubview(engine.surface)
        defer {
            engine.close()
            engine.surface.removeFromSuperview()
            try? FileManager.default.removeItem(at: destination)
        }
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        engine.open(url, margin: TextStyle.Position.raised.margin)
        try await waitFor(engine) { $0.phase == .playing && $0.elapsed > 0.5 && !$0.subtitles.isEmpty }
        var eq = EqualizerSettings()
        eq.apply(.speech)
        engine.setEqualizer(eq)
        eq.gains[2] = 2
        engine.setEqualizer(eq)
        engine.setEqualizer(EqualizerSettings())
        XCTAssertTrue(engine.setTextStyle(TextStyle(font: .song, ink: .yellow, bold: true)))
        engine.pause()
        try await waitFor(engine) { $0.phase == .paused }
        let time = engine.snapshot().elapsed
        let success = await engine.capture(to: destination, at: time)
        XCTAssertTrue(success)
        let image = CapturedFrame.read(destination, time: time)
        let frame = try XCTUnwrap(image)
        XCTAssertEqual(frame.width, 640)
        XCTAssertEqual(frame.height, 360)
        XCTAssertNotNil(UIImage(contentsOfFile: frame.url.path))
        let first = try Data(contentsOf: destination)
        let later = await engine.capture(to: destination, at: 8)
        XCTAssertTrue(later)
        XCTAssertNotEqual(first, try Data(contentsOf: destination))
        XCTAssertEqual(engine.snapshot().elapsed, time, accuracy: 0.35)
        engine.play()
        try await waitFor(engine) { $0.phase == .playing }
        engine.setFraming(Framing(aspect: .classic, crop: .square))
        engine.setFraming(Framing())
        engine.setAudioDelay(milliseconds: 200)
        try await waitFor(engine) { $0.audioDelayMS == 200 }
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


final class LibraryTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testOldLibraryAndPresets() throws {
        let old = """
        {"mode":"每次询问","places":[],"movies":[{"id":"97B9979A-2C9E-42E7-BD04-8D29F284E687",
        "name":"A.mkv","key":"/videos/A.mkv","location":"videos","lastPlayed":0,
        "elapsed":60,"duration":120,"finished":false,"rate":1.5}]}
        """
        let library = try JSONDecoder().decode(MediaLibrary.self, from: Data(old.utf8))
        XCTAssertNil(library.defaults)
        XCTAssertNil(library.movies.first?.settings)
        XCTAssertEqual(library.movies.first?.resumeTime, 60)
        for preset in EqualizerSettings.Preset.allCases {
            var eq = EqualizerSettings()
            eq.apply(preset)
            XCTAssertTrue(eq.enabled)
            XCTAssertEqual(eq.gains.count, 10)
            XCTAssertEqual(eq.name, preset.rawValue)
            XCTAssertLessThanOrEqual((eq.gains.max() ?? 0) + eq.preamp, 0)
        }
    }

    @MainActor
    func testSettingsRestoreAndMarginRestart() async throws {
        let engine = TestEngine()
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        let store = try temporaryDirectory().appendingPathComponent("settings.json")
        let model = PlayerModel(engine: engine, storage: store)
        model.open(url, as: .video)
        engine.state = PlaybackState(phase: .paused, elapsed: 5, duration: 12, canSeek: true)
        model.refresh()
        model.settings.equalizer.apply(.bass)
        model.settings.framing.turns = 1
        model.settings.framing.mirror = true
        model.settings.text.ink = .mint
        model.settings.audioDelay = -200
        model.settings.subtitleDelay = 300
        XCTAssertTrue(engine.framing.mirror)
        model.settings.text.position = .raised
        XCTAssertEqual(engine.margin, 48)
        engine.state = PlaybackState(phase: .playing, elapsed: 0, duration: 12, canSeek: true)
        model.refresh()
        XCTAssertEqual(engine.target, 5)
        engine.state.elapsed = 5
        model.refresh()
        XCTAssertEqual(engine.state.phase, .paused)
        model.saveDefaults()
        let expected = model.settings
        model.setMode(.restart)
        model.close()
        let fresh = PlayerModel(engine: engine, storage: store)
        fresh.open(url, as: .video)
        engine.state = PlaybackState(phase: .playing, elapsed: 0, duration: 12, canSeek: true)
        fresh.refresh()
        XCTAssertEqual(fresh.settings, expected)
        XCTAssertEqual(engine.eq.name, "低音增强")
        XCTAssertEqual(engine.state.delayMS, 300)
        XCTAssertEqual(engine.state.audioDelayMS, -200)
        XCTAssertEqual(engine.text.ink, .mint)
        XCTAssertEqual(fresh.library.defaults?.framing, Framing())
        XCTAssertEqual(fresh.library.defaults?.audioDelay, 0)
        XCTAssertEqual(fresh.library.defaults?.equalizer, expected.equalizer)
        fresh.close()
    }

    @MainActor
    func testLoopAndOutsideSeek() async throws {
        var loop = LoopRange()
        XCTAssertFalse(loop.markEnd(3))
        loop.markStart(3)
        XCTAssertFalse(loop.markEnd(3.5))
        XCTAssertTrue(loop.markEnd(7))
        XCTAssertNil(loop.restartTime(PlaybackState(phase: .paused, elapsed: 7, canSeek: true)))
        XCTAssertEqual(loop.restartTime(PlaybackState(phase: .ended)), 3)
        let engine = TestEngine()
        let model = PlayerModel(engine: engine, storage: try temporaryDirectory().appendingPathComponent("loop.json"))
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        model.open(url, as: .video)
        engine.state = PlaybackState(phase: .playing, elapsed: 3, duration: 12, canSeek: true)
        model.refresh()
        model.markA()
        engine.state.elapsed = 7
        model.refresh()
        model.markB()
        XCTAssertEqual(engine.target, 3)
        engine.state.elapsed = 3.2
        model.refresh()
        engine.target = nil
        engine.state.elapsed = 7.1
        model.refresh()
        XCTAssertEqual(engine.target, 3)
        model.seek(9)
        XCTAssertFalse(model.loop.enabled)
        XCTAssertEqual(engine.target, 9)
        model.close()
        XCTAssertFalse(model.loop.complete)
    }

    func testIdentityAndPersistence() throws {
        var library = MediaLibrary()
        var a = Movie(key: "/a/movie.mp4", name: "movie.mp4", location: "a")
        let b = Movie(key: "/b/movie.mp4", name: "movie.mp4", location: "b")
        library.put(a)
        library.put(b)
        a.record(PlaybackState(phase: .paused, elapsed: 11, duration: 40))
        a.subtitleID = -1
        a.rate = 1.5
        library.put(a)
        library.mode = .resume
        let file = try temporaryDirectory().appendingPathComponent("library.json")
        try library.save(to: file)
        let loaded = try MediaLibrary.load(from: file)
        XCTAssertEqual(loaded.movies.map(\.id), [a.id, b.id])
        XCTAssertEqual(loaded.movies.first?.resumeTime, 11)
        XCTAssertEqual(loaded.movies.first?.rate, 1.5)
        XCTAssertEqual(loaded.movies.first?.subtitleID, -1)
        XCTAssertEqual(loaded.mode, .resume)
    }

    func testResumeThresholdsAndEnd() {
        var movie = Movie(key: "sample:Tracks.mkv", name: "Tracks.mkv", location: "内置测试片")
        movie.record(PlaybackState(phase: .paused, elapsed: 1, duration: 12))
        XCTAssertNil(movie.resumeTime)
        movie.record(PlaybackState(phase: .paused, elapsed: 5, duration: 12))
        XCTAssertEqual(movie.resumeTime, 5)
        movie.record(PlaybackState(phase: .paused, elapsed: 11.8, duration: 12))
        XCTAssertNil(movie.resumeTime)
        movie.record(PlaybackState(phase: .ended))
        XCTAssertTrue(movie.finished)
        XCTAssertNil(movie.resumeTime)
        XCTAssertEqual(movie.elapsed, 12)
    }

    func testFolderGrantAndSubdirectories() throws {
        let dir = try temporaryDirectory()
        let sub = dir.appendingPathComponent("剧集")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        for name in ["10.MKV", "2.mp4", ".hidden.mp4", "notes.txt", "字幕.srt"] {
            try Data([0]).write(to: sub.appendingPathComponent(name))
        }
        let grant = OpenFile(dir)
        var library = MediaLibrary()
        let original = library.register(dir, bookmark: try grant.bookmark())
        library.places[0].pinned = true
        library.places[0].alias = "追剧"
        let place = library.register(dir, bookmark: try grant.bookmark())
        XCTAssertEqual(place.id, original.id)
        XCTAssertEqual(place.name, "追剧")
        XCTAssertTrue(place.pinned)
        XCTAssertEqual(library.places.count, 1)
        let root = try OpenFile.resolve(place.bookmark)
        let listing = try DirectoryListing.read(place, root: root, components: ["剧集"])
        XCTAssertEqual(listing.entries.map(\.name), ["2.mp4", "10.MKV"])
        XCTAssertNil(root.child("../outside.mp4"))
        var movie = Movie(key: "video", name: "2.mp4", location: "剧集")
        movie.folderID = place.id
        movie.relativePath = listing.relative(movie.name)
        XCTAssertEqual(library.location(for: movie), "追剧 › 剧集")
        XCTAssertTrue(try XCTUnwrap(OpenFile.reopen(movie, in: place)).readable)
        XCTAssertNil(OpenFile.reopen(movie, in: nil))
    }

    @MainActor
    func testResumeWaitsForSeekableVideoAndKeepsProgressUntilConfirmed() async throws {
        let engine = TestEngine()
        let store = try temporaryDirectory().appendingPathComponent("test.json")
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        let model = PlayerModel(engine: engine, storage: store)
        model.open(url, as: .video)
        engine.state = PlaybackState(phase: .playing, elapsed: 6, duration: 12, canSeek: true)
        model.refresh()
        model.setRate(1.5)
        model.close()
        let restored = PlayerModel(engine: engine, storage: store)
        restored.open(url, as: .video)
        XCTAssertEqual(restored.pending?.movie.resumeTime, 6)
        restored.decide(resume: true, remember: true)
        engine.state = PlaybackState(phase: .playing, elapsed: 0, duration: 12)
        restored.refresh()
        XCTAssertEqual(engine.rate, 1.5)
        XCTAssertNil(engine.target)
        engine.state.canSeek = true
        restored.refresh()
        XCTAssertEqual(engine.target, 6)
        restored.checkpoint()
        XCTAssertEqual(restored.library.movies.first?.elapsed, 6)
        engine.state.elapsed = 7
        restored.pause()
        restored.close()
        XCTAssertEqual(restored.library.movies.first?.elapsed, 7)
        XCTAssertEqual(try MediaLibrary.load(from: store).mode, .resume)
        restored.setMode(.ask)
        restored.open(url, as: .video)
        restored.decide(resume: false, remember: true)
        engine.state = PlaybackState(phase: .playing, elapsed: 0, duration: 12, canSeek: true)
        restored.refresh()
        XCTAssertNil(engine.target)
        XCTAssertEqual(restored.library.mode, .restart)
        restored.close()
        restored.removeMovie(try XCTUnwrap(restored.library.movies.first))
        XCTAssertTrue(try MediaLibrary.load(from: store).movies.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}

@MainActor
private final class TestEngine: PlaybackEngine {
    let surface = UIView()
    var state = PlaybackState()
    var target: Double?
    var rate: Float = 1
    var margin = 0
    var eq = EqualizerSettings()
    var framing = Framing()
    var text = TextStyle()
    func open(_ url: URL, margin: Int) {
        self.margin = margin
        state = PlaybackState(phase: .loading)
        target = nil
        rate = 1
    }
    func close() { state = PlaybackState() }
    func snapshot() -> PlaybackState { state }
    func play() { state.phase = .playing }
    func pause() { state.phase = .paused }
    func seek(seconds: Double) { target = seconds }
    func selectAudio(_ id: Int32) { state.audioID = id }
    func selectSubtitle(_ id: Int32) { state.subtitleID = id }
    func attachSubtitle(_ url: URL) -> Bool { false }
    func setDelay(milliseconds: Int) { state.delayMS = milliseconds }
    func setAudioDelay(milliseconds: Int) { state.audioDelayMS = milliseconds }
    func setRate(_ rate: Float) { self.rate = rate }
    func setPicture(_ picture: Picture) {}
    func setEqualizer(_ settings: EqualizerSettings) { eq = settings }
    func setFraming(_ framing: Framing) { self.framing = framing }
    func setTextStyle(_ style: TextStyle) -> Bool { text = style; return true }
    func capture(to url: URL, at seconds: Double) async -> Bool { false }
}
