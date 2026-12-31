import XCTest
import Network
import AVFoundation
import AVKit
import UIKit
@testable import NovaPlayer

final class PlaybackTests: XCTestCase {
    func testDecoderPolicyAndSampling() throws {
        let movie = URL(fileURLWithPath: "/movie.mov")
        var settings = DecoderOptions()
        XCTAssertTrue(settings.prefersNative(url: movie, hdr: true))
        XCTAssertFalse(settings.prefersNative(url: movie, hdr: false))
        settings.backend = .apple
        XCTAssertFalse(settings.prefersNative(url: URL(fileURLWithPath: "/movie.mkv"), hdr: true))
        settings.mode = .software
        XCTAssertFalse(settings.prefersNative(url: movie, hdr: true))
        var meter = FrameRateMeter()
        XCTAssertNil(meter.sample(10, at: 1))
        XCTAssertEqual(meter.sample(46, at: 2.5), "24.0 fps")
        XCTAssertNil(meter.sample(0, at: 3.5))
        XCTAssertNil(meter.sample(50, at: 12))
        var metadata = VideoMetadata()
        metadata.bitDepth = 10
        XCTAssertNil(metadata.dynamicRange)
        metadata.transferFunction = "SMPTE_ST_2084_PQ"
        XCTAssertTrue(metadata.isHDR)
        metadata.dolbyVision = true
        XCTAssertEqual(metadata.dynamicRange, "Dolby Vision")
    }

    func testNativeSDRComposition() async throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4"))
        let options = PictureProcessing(sdr: true, sharpen: true, denoise: true, upscale: true)
        let composition = try await options.composition(asset: AVURLAsset(url: url))
        XCTAssertEqual(composition.colorTransferFunction, AVVideoTransferFunction_ITU_R_709_2)
        XCTAssertEqual(composition.colorPrimaries, AVVideoColorPrimaries_ITU_R_709_2)
        XCTAssertEqual(composition.renderSize, CGSize(width: 1280, height: 720))
        XCTAssertEqual(options.scale(for: CGSize(width: 3840, height: 2160)), 1)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.videoComposition = composition
        let frame = try await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600))
        XCTAssertEqual(frame.image.width, 1280)
        XCTAssertEqual(frame.image.height, 720)
    }

    @MainActor
    func testRealSoftwareVideoDecoders() async throws {
        let engine = VLCEngine()
        let screen = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController?.view)
        engine.surface.frame = screen.bounds
        screen.addSubview(engine.surface)
        defer { engine.close(); engine.surface.removeFromSuperview() }
        engine.configureDecoder(.software)
        for (name, ext) in [("HEVC10", "mkv"), ("AV1", "mkv"), ("VP9", "webm")] {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext, subdirectory: "Codecs"))
            if name == "HEVC10" {
                let metadata = await VideoMetadata.read(url)
                XCTAssertEqual(metadata?.bitDepth, 10)
                XCTAssertEqual(metadata?.colorPrimaries, "BT.2020")
                XCTAssertTrue(metadata?.isHDR == true)
            }
            engine.open(url)
            try await waitFor(engine) { $0.videoSize.width == 320 && (engine.mediaProbe().stats?.displayedPictures ?? 0) > 0 }
            let module = try XCTUnwrap(engine.mediaProbe().videoDecoder, name)
            XCTAssertTrue(["avcodec", "vpx", "dav1d", "aom"].contains(module), module)
            engine.close()
        }
        engine.configureDecoder(.preferHardware)
        engine.open(try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4")))
        try await waitFor(engine) { $0.phase == .playing && $0.videoSize.width > 0 }
        XCTAssertNotNil(engine.mediaProbe().audioDecoder)
    }

    func testTrackIDsAreNotArrayPositions() {
        let tracks = Track.list(ids: [-1, 6, 42, 42], names: ["Disabled", "中文", "English", "Duplicate"])
        XCTAssertEqual(tracks, [Track(id: 6, name: "中文"), Track(id: 42, name: "English")])
        XCTAssertEqual(Track.list(ids: [9], names: []).first?.name, "轨道 9")
    }

    func testMediaReportDistinguishesRateUnitsAndFrameEstimates() throws {
        XCTAssertEqual(MediaProbe.bitsPerSecond(0.125), 1_000_000)
        XCTAssertNil(MediaProbe.bitsPerSecond(.nan))
        XCTAssertNil(MediaProbe.bitsPerSecond(-1))
        XCTAssertEqual(MediaReport.bitrate(1_000_000), "1.00 Mb/s")
        XCTAssertEqual(MediaReport.bitrate(48_000), "48.0 kb/s")
        XCTAssertNil(MediaReport.bitrate(.infinity))
        XCTAssertEqual(MediaReport.progress(position: 5, duration: 0), "00:05")
        XCTAssertEqual(MediaReport.progress(position: 5, duration: 10), "00:05 / 00:10  ·  50.0%")
        XCTAssertEqual(MediaReport.estimatedFrames(position: 5, duration: 12, fps: 24), "≈ 120 / 288")
        XCTAssertNil(MediaReport.estimatedFrames(position: 5, duration: 0, fps: 24))
        XCTAssertNil(MediaReport.estimatedFrames(position: 5, duration: 12, fps: nil))
        let file = LocalMediaDetails(byteCount: 250_000, video: nil)
        XCTAssertEqual(file.averageBitrate(duration: 2), 1_000_000)
        XCTAssertNil(file.averageBitrate(duration: 0))
    }

    func testVLCTrackMetadataHandlesNonSquarePixelsAndSparseIDs() throws {
        var raw: [String: Any] = ["id": 42, "type": "video", "codec": 0x34363268,
                                  "width": 720, "height": 576, "sar_num": 16, "sar_den": 15,
                                  "frame_rate_num": 24000, "frame_rate_den": 1001, "bitrate": 0]
        let track = try XCTUnwrap(MediaProbe.track(from: raw, videoID: 42, audioID: 2, subtitleID: -1))
        XCTAssertTrue(track.selected)
        XCTAssertEqual(track.fourCC, "h264")
        XCTAssertEqual(track.dimensions, "720 × 576")
        XCTAssertEqual(track.pixelAspect, "16:15")
        XCTAssertEqual(track.displayAspect, "4:3")
        XCTAssertEqual(try XCTUnwrap(track.fps), 23.976, accuracy: 0.001)
        XCTAssertNil(track.bitrate)
        raw["frame_rate_den"] = 0
        raw["sar_den"] = 0
        raw["language"] = "https://example.org/?token=secret"
        let partial = try XCTUnwrap(MediaProbe.track(from: raw, videoID: 3, audioID: 42, subtitleID: -1))
        XCTAssertNil(partial.fps)
        XCTAssertNil(partial.displayAspect)
        XCTAssertNil(partial.language)
        XCTAssertFalse(partial.selected)
        let report = MediaReport(probe: MediaProbe(tracks: [track]))
        XCTAssertNil(report.track(.audio, id: 42))
        XCTAssertEqual(report.track(.video, id: 42), track)
        XCTAssertNil(MediaProbe.fourCC(0))
    }

    func testHEVCConfigurationRequiresValidHeader() throws {
        var data = Data(repeating: 0, count: 23)
        data[0] = 1
        data[13] = 0xf0
        data[15] = 0xfc
        data[16] = 0xfd
        data[17] = 0xfa
        data[18] = 0xfa
        data[21] = 3
        let result = try XCTUnwrap(VideoMetadata.hevcFormat(data))
        XCTAssertEqual(result.bitDepth, 10)
        XCTAssertEqual(result.chromaSubsampling, "4:2:0")
        XCTAssertNil(VideoMetadata.hevcFormat(data.prefix(22)))
        data[18] = 0xf8
        XCTAssertNil(VideoMetadata.hevcFormat(data)?.bitDepth)
        data[16] = 1
        XCTAssertNil(VideoMetadata.hevcFormat(data))
    }

    func testSupplementalMetadataIsLocalAndFormatSpecific() async throws {
        let mp4 = try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4"))
        let mkv = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        let local = await LocalMediaDetails.read(mp4)
        let expected = try mp4.resourceValues(forKeys: [.fileSizeKey])
        XCTAssertEqual(local?.byteCount, expected.fileSize.map { Int64($0) })
        XCTAssertEqual(local?.video?.fourCC, "avc1")
        XCTAssertGreaterThan(local?.video?.estimatedDataRate ?? 0, 0)
        let other = await LocalMediaDetails.read(mkv)
        XCTAssertNil(other?.video)
        XCTAssertGreaterThan(other?.byteCount ?? 0, 0)
        let remote = try XCTUnwrap(URL(string: "https://example.org/tokenized.mp4?key=secret"))
        let ignored = await LocalMediaDetails.read(remote)
        XCTAssertNil(ignored)
    }

    @MainActor
    func testDeviceDiagnosticsUseRouteTypesAndScreenLimits() async {
        XCTAssertEqual(DeviceMetrics.routeLabel(.builtInSpeaker), "内置扬声器")
        XCTAssertEqual(DeviceMetrics.routeLabel(.bluetoothA2DP), "蓝牙音频（A2DP）")
        let device = DeviceMetrics.read()
        XCTAssertFalse(device.appVersion.isEmpty)
        XCTAssertGreaterThan(device.nativeWidth, 0)
        XCTAssertGreaterThan(device.maximumFramesPerSecond, 0)
        XCTAssertFalse(device.audioRoute.isEmpty)
    }

    func testLockStartsClearAndOnlyRevealsOnTap() {
        var lock = ControlLock.hidden
        lock.hide()
        XCTAssertEqual(lock, .hidden)
        lock.tapVideo()
        XCTAssertEqual(lock, .revealed)
        lock.hide()
        XCTAssertEqual(lock, .hidden)
        lock.tapVideo()
        lock.tapVideo()
        XCTAssertEqual(lock, .hidden)
        lock = .unlocked
        lock.hide()
        lock.tapVideo()
        XCTAssertEqual(lock, .unlocked)
    }

    func testScrubHitMappingClampsAndPreservesThumbOffset() {
        let track = TimelineScale(width: 220, duration: 100)
        XCTAssertEqual(track.x(at: 0), 10)
        XCTAssertEqual(track.x(at: 100), 210)
        XCTAssertEqual(track.time(at: 110, startingAt: 110, position: 0), 50)
        XCTAssertEqual(track.time(at: 119, startingAt: 119, position: 50), 50)
        XCTAssertEqual(track.time(at: 139, startingAt: 119, position: 50), 60)
        XCTAssertEqual(track.time(at: -100, startingAt: 110, position: 50), 0)
        XCTAssertEqual(track.time(at: 500, startingAt: 110, position: 50), 100)
        XCTAssertEqual(TimelineScale(width: 0, duration: 0).time(at: 1, startingAt: 2, position: 3), 0)
    }

    func testTimeAndDelay() {
        XCTAssertEqual(PlaybackState.clock(-1), "00:00")
        XCTAssertEqual(PlaybackState.clock(62.9), "01:02")
        XCTAssertEqual(PlaybackState.clock(3601), "1:00:01")
        XCTAssertEqual(PlaybackState.delayUS(-100), -100_000)
        XCTAssertEqual(PlaybackState.delayUS(100), 100_000)
        XCTAssertEqual(PlaybackState.delayUS(70_000), 60_000_000)
    }

    func testTimecodeFormatsAndBounds() {
        XCTAssertEqual(Timecode.parse("83.5"), 83.5)
        XCTAssertEqual(Timecode.parse(" 01：23,500 "), 83.5)
        XCTAssertEqual(Timecode.parse("1:02:03.125"), 3723.125)
        XCTAssertEqual(Timecode.parse("90:00"), 5400)
        XCTAssertEqual(Timecode.format(59.99999), "01:00")
        XCTAssertEqual(Timecode.format(3600.1), "1:00:00.100")
        for value in [0.0, 0.001, 65.12, 3601.7, 12345.678] {
            XCTAssertEqual(Timecode.parse(Timecode.format(value)) ?? -1, value, accuracy: 0.000001)
        }
        for invalid in ["", "1::3", "1:60", "1:65:02", "1:2:3:4", "1.1234", "-1", "1.", "1e5", "nan", "20秒", "999999999999"] {
            XCTAssertNil(Timecode.parse(invalid), invalid)
        }
        XCTAssertFalse(VideoMark(name: "", time: 12).isValid(duration: 12))
        XCTAssertFalse(VideoMark(name: "", time: 1, endTime: 1.9).isValid(duration: 12))
        XCTAssertTrue(VideoMark(name: "", time: 11, endTime: 12).isValid(duration: 12))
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
        try await waitFor(engine) { $0.chapters.count == 3 }
        let input = MediaReport(probe: engine.mediaProbe())
        XCTAssertEqual(input.video?.dimensions, "640 × 360")
        XCTAssertEqual(input.video?.fourCC, "h264")
        XCTAssertEqual(try XCTUnwrap(input.video?.fps), 24, accuracy: 0.05)
        XCTAssertEqual(input.probe.tracks.filter { $0.kind == .audio }.count, 2)
        XCTAssertEqual(input.probe.tracks.filter { $0.kind == .subtitle }.count, 2)
        XCTAssertEqual(input.track(.audio, id: engine.snapshot().audioID)?.sampleRate, 44_100)
        try await waitFor(engine) { state in
            state.elapsed > 0.7 && (engine.mediaProbe().stats?.decodedVideo ?? 0) > 0
        }
        XCTAssertEqual(engine.snapshot().chapters.map(\.name), ["开场", "中段", "结尾"])
        XCTAssertEqual(engine.snapshot().chapters.map(\.time), [0, 4, 8])
        engine.pause()
        try await waitFor(engine) { $0.phase == .paused }
        engine.play()
        try await waitFor(engine) { $0.phase == .playing }
        engine.seek(seconds: engine.snapshot().chapters[1].time)
        try await waitFor(engine) { $0.elapsed >= 3.8 && $0.elapsed < 6 }
        let state = engine.snapshot()
        let audio = try XCTUnwrap(state.audio.first { $0.id != state.audioID })
        let subtitle = try XCTUnwrap(state.subtitles.first { $0.id != state.subtitleID })
        engine.selectAudio(audio.id)
        engine.selectSubtitle(subtitle.id)
        try await waitFor(engine) { $0.audioID == audio.id && $0.subtitleID == subtitle.id }
        let changed = MediaReport(probe: engine.mediaProbe())
        XCTAssertEqual(changed.track(.audio, id: audio.id)?.selected, true)
        XCTAssertEqual(changed.track(.subtitle, id: subtitle.id)?.selected, true)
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
            $0.elapsed > 0 && $0.audio.count == 1 && $0.subtitles.isEmpty && $0.delayMS == 0 && $0.chapters.isEmpty
        }
        let mp4 = engine.mediaProbe()
        XCTAssertEqual(mp4.tracks.filter { $0.kind == .audio }.count, 1)
        XCTAssertFalse(mp4.tracks.contains { $0.kind == .subtitle })
        engine.close()
        XCTAssertEqual(engine.mediaProbe(), MediaProbe())
    }

    @MainActor
    func testRealMKVWithExternalAudioAndVideoSuspension() async throws {
        let movie = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        let screen = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController?.view)
        let engine = VLCEngine()
        engine.surface.frame = screen.bounds
        screen.addSubview(engine.surface)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = PlayerModel(engine: engine, storage: root.appendingPathComponent("library.json"))
        defer {
            model.close()
            engine.surface.removeFromSuperview()
            try? FileManager.default.removeItem(at: root)
        }
        // A silent 12-second mono WAV, created and consumed solely by this test.
        let wav = root.appendingPathComponent("Dub.wav")
        do {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 192000))
            buffer.frameLength = buffer.frameCapacity
            let samples = try XCTUnwrap(buffer.floatChannelData?[0])
            samples.update(repeating: 0, count: Int(buffer.frameLength))
            let file = try AVAudioFile(forWriting: wav, settings: format.settings)
            try file.write(from: buffer)
        }
        var prefs = model.preferences
        prefs.backgroundAudio = true
        prefs.subtitleLanguage = .english
        model.setPreferences(prefs)
        model.openDocument(movie)
        try await waitFor(engine) { state in
            model.refresh()
            return state.phase == .playing && state.elapsed > 0.4 && state.audio.count == 2 &&
                state.videoSize.width == 640 && state.subtitles.count == 2
        }
        let original = Set(model.state.audio.map(\.id))
        try await waitFor(engine) { state in
            model.refresh()
            return engine.mediaProbe().tracks.contains {
                $0.kind == .subtitle && $0.id == state.subtitleID && TrackPreference.english.matches($0.language)
            }
        }
        model.pause()
        try await waitFor(engine) { $0.phase == .paused }
        model.refresh()
        model.stepForward()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(engine.snapshot().phase, .paused)
        model.open(wav, as: .audio)
        model.toggle()
        try await waitFor(engine) { state in
            model.refresh()
            return state.phase == .playing && !original.contains(state.audioID) &&
                   model.externalAudio[state.audioID]?.url == wav
        }
        let start = model.state.elapsed
        model.setForeground(false)
        try await waitFor(engine) { state in
            model.refresh()
            return state.phase == .playing && state.elapsed > start + 0.4 && state.videoSize == .zero
        }
        model.setForeground(true)
        try await waitFor(engine) { state in
            model.refresh()
            return state.phase == .playing && state.videoSize.width == 640 && state.audio.count == 3 &&
                state.elapsed > start + 0.2 && model.externalAudio[state.audioID]?.url == wav && model.canNavigate
        }
        XCTAssertNil(model.message)
    }

    @MainActor
    func testActualMKVCanRewindAfterEndAndScrubWhilePaused() async throws {
        let engine = VLCEngine()
        let screen = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController?.view)
        engine.surface.frame = screen.bounds
        screen.addSubview(engine.surface)
        let store = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = PlayerModel(engine: engine, storage: store)
        defer {
            model.close()
            engine.surface.removeFromSuperview()
            try? FileManager.default.removeItem(at: store)
        }
        model.open(try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv")), as: .video)
        try await waitFor(engine) { $0.phase == .playing && $0.elapsed > 0.2 && $0.canSeek }
        model.refresh()
        model.seek(10.5)
        try await waitFor(engine) { _ in model.refresh(); return model.state.phase == .ended }
        XCTAssertTrue(model.canNavigate)
        XCTAssertEqual(model.timelinePosition, 12, accuracy: 0.15)
        model.setSkipSeconds(5)
        model.skip(forward: false)
        try await waitFor(engine) { state in
            model.refresh()
            return state.phase == .playing && state.elapsed > 6.6 && state.elapsed < 9 && model.canNavigate
        }
        model.pause()
        try await waitFor(engine) { $0.phase == .paused }
        model.refresh()
        XCTAssertTrue(model.beginScrub())
        model.finishScrub(at: 3)
        XCTAssertEqual(model.timelinePosition, 3)
        XCTAssertEqual(engine.snapshot().phase, .paused)
        model.toggle()
        try await waitFor(engine) { $0.phase == .playing && $0.elapsed > 2.7 && $0.elapsed < 5 }
    }

    @MainActor
    func testPreviewDecodesLocalMKVWithoutMovingPlayback() async throws {
        let engine = VLCEngine()
        let screen = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController?.view)
        engine.surface.frame = screen.bounds
        screen.addSubview(engine.surface)
        let store = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = PlayerModel(engine: engine, storage: store)
        defer {
            model.close()
            engine.surface.removeFromSuperview()
            try? FileManager.default.removeItem(at: store)
        }
        model.open(try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv")), as: .video)
        try await waitFor(engine) { $0.phase == .playing && $0.canSeek && $0.elapsed > 0.3 && $0.videoSize.width == 640 }
        model.refresh()
        model.showNavigator()
        try await waitFor(engine) { $0.phase == .paused }
        model.refresh()
        let original = model.state.elapsed
        let first = await model.preview(at: 2)
        let second = await model.preview(at: 8)
        let frame = try XCTUnwrap(UIImage(data: try XCTUnwrap(first)))
        XCTAssertEqual(frame.size.width, 480)
        XCTAssertEqual(frame.size.height, 270)
        XCTAssertNotNil(second)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(engine.snapshot().elapsed, original, accuracy: 0.35)
        XCTAssertEqual(engine.snapshot().phase, .paused)
        model.activateMark(VideoMark(name: "定位", time: 5.5))
        model.endNavigation()
        try await waitFor(engine) { $0.phase == .playing && $0.elapsed >= 5.1 && $0.elapsed < 7 }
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
    func testSavedMarkOpensRealMKVAtMarkedTime() async throws {
        let engine = VLCEngine()
        let screen = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController?.view)
        engine.surface.frame = screen.bounds
        screen.addSubview(engine.surface)
        let store = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var library = MediaLibrary()
        var movie = Movie(key: "sample:Tracks.mkv", name: "Tracks.mkv", location: "内置测试片")
        movie.marks = [VideoMark(name: "结尾", time: 8)]
        movie.duration = 12
        movie.elapsed = 4
        library.put(movie)
        try library.save(to: store)
        let model = PlayerModel(engine: engine, storage: store)
        defer {
            model.close()
            engine.surface.removeFromSuperview()
            try? FileManager.default.removeItem(at: store)
        }
        model.openMark(try XCTUnwrap(library.savedMarks(matching: "结尾").first))
        try await waitFor(engine) { state in
            model.refresh()
            return state.phase == .playing && state.elapsed >= 7.8 && state.elapsed < 10.5
        }
        XCTAssertNil(model.pending)
        XCTAssertEqual(model.library.mode, .ask)
        XCTAssertFalse(model.playingList)
        XCTAssertEqual(model.marks.first?.time, 8)
    }

    @MainActor
    func testRealSubtitleRestoresByFileAndHonorsOff() async throws {
        let store = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let engine = VLCEngine()
        let screen = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController?.view)
        engine.surface.frame = screen.bounds
        screen.addSubview(engine.surface)
        let model = PlayerModel(engine: engine, storage: store)
        defer {
            model.close()
            engine.surface.removeFromSuperview()
            try? FileManager.default.removeItem(at: store)
        }
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        let subtitle = try XCTUnwrap(Bundle.main.url(forResource: "External", withExtension: "srt"))
        model.setMode(.restart)
        model.open(url, as: .video)
        try await waitFor(engine) { $0.phase == .playing && $0.subtitles.count == 2 && $0.duration > 0 }
        model.refresh()
        model.open(subtitle, as: .subtitle)
        try await waitFor(engine) { _ in model.refresh(); return model.activeSubtitle != nil }
        XCTAssertEqual(model.activeSubtitle?.name, "External.srt")
        model.close()
        let saved = try MediaLibrary.load(from: store)
        XCTAssertEqual(saved.movies.first?.externalSubtitle, .sample("External.srt"))
        XCTAssertNil(saved.movies.first?.subtitleID)
        model.open(url, as: .video)
        try await waitFor(engine) { state in
            model.refresh()
            return state.subtitles.count == 3 && model.activeSubtitle?.name == "External.srt"
        }
        model.showTranscript()
        XCTAssertNotNil(model.transcript)
        model.transcript = nil
        model.endTranscript()
        model.selectSubtitle(-1)
        model.close()
        model.open(url, as: .video)
        try await waitFor(engine) { state in
            model.refresh()
            return state.phase == .playing && state.elapsed > 0.5 && state.subtitleID == -1
        }
        XCTAssertEqual(model.state.subtitles.count, 2)
        XCTAssertNil(model.activeSubtitle)
    }

    @MainActor
    func testLoopbackDirectoryAndHTTPPlayback() async throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4"))
        let ready = expectation(description: "Loopback server listening")
        let fixture = try MediaFixture(data: Data(contentsOf: url), ready: ready)
        defer { fixture.stop() }
        await fulfillment(of: [ready], timeout: 5)
        let root = try XCTUnwrap(URL(string: "http://127.0.0.1:\(fixture.port.rawValue)/movies/"))
        let entries = try await DAVClient().list(root)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.name, "Pattern.mp4")
        let engine = VLCEngine()
        let screen = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController?.view)
        engine.surface.frame = screen.bounds
        screen.addSubview(engine.surface)
        defer { engine.close(); engine.surface.removeFromSuperview() }
        engine.open(entry.url)
        try await waitFor(engine) {
            $0.phase == .playing && $0.elapsed > 0 && $0.duration >= 11 && $0.audio.count == 1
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


final class LibraryTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    @MainActor
    func testDecoderRetriesOnceAndKeepsPosition() throws {
        let engine = TestEngine()
        let model = PlayerModel(engine: engine, storage: try temporaryDirectory().appendingPathComponent("data"))
        defer { model.close() }
        model.open(try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv")), as: .video)
        engine.state = PlaybackState(phase: .playing, elapsed: 4, duration: 12, canSeek: true)
        model.refresh()
        engine.state.phase = .failed
        model.refresh()
        XCTAssertEqual(model.activeDecoder, .software)
        XCTAssertEqual(model.timelinePosition, 4)
        engine.state.phase = .failed
        model.refresh()
        XCTAssertEqual(model.state.phase, .failed)
        var options = DecoderOptions()
        options.fallback = false
        model.setDecoder(options, apply: true)
        engine.state.phase = .failed
        model.refresh()
        XCTAssertEqual(model.state.phase, .failed)
        XCTAssertEqual(model.activeDecoder, .auto)
    }

    @MainActor
    func testNativeSelectionHandsBackToVLCAndPersists() async throws {
        let store = try temporaryDirectory().appendingPathComponent("library.json")
        let model = PlayerModel(engine: TestEngine(), storage: store)
        defer { model.close() }
        let options = DecoderOptions(backend: .apple)
        model.setDecoder(options, apply: false)
        model.open(try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4")), as: .video)
        let session = try XCTUnwrap(model.systemSession)
        XCTAssertEqual(session.mode, .native)
        session.pause()
        await session.prepare()
        XCTAssertTrue(session.ready)
        model.finishSystemPlayback()
        XCTAssertNil(model.systemSession)
        XCTAssertEqual(model.state.phase, .loading)
        XCTAssertEqual(try MediaLibrary.load(from: store).preferences?.decoder, options)
    }

    @MainActor
    func testSecondarySubtitleClearedBetweenFilms() async throws {
        let model = PlayerModel(engine: TestEngine(), storage: try temporaryDirectory().appendingPathComponent("library"))
        defer { model.close() }
        model.open(try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4")), as: .video)
        model.open(try XCTUnwrap(Bundle.main.url(forResource: "External", withExtension: "ass")), as: .secondary)
        for _ in 0..<80 where model.secondCaption == nil { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertFalse(try XCTUnwrap(model.secondCaption).cues.isEmpty)
        model.secondDelay = 500
        model.open(try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv")), as: .video)
        XCTAssertNil(model.secondCaption)
        XCTAssertEqual(model.secondDelay, 0)
    }

    func testChineseSubtitlesAndSecondaryTiming() throws {
        let url = try temporaryDirectory().appendingPathComponent("字幕.srt")
        let prefix = Data("1\n00:00:01,000 --> 00:00:02,000\n".utf8)
        for suffix: [UInt8] in [[0xc4,0xe3,0xba,0xc3], [0xa7,0x41,0xa6,0x6e]] {
            try (prefix + Data(suffix)).write(to: url)
            let prepared = try PreparedCaption(OpenFile(url), encoding: .auto)
            let rows = try SubtitleCue.read(prepared.file)
            let secondary = SecondaryCaption(name: "字幕", encoding: prepared.encoding, cues: rows)
            XCTAssertEqual(secondary.text(at: 1.2), "你好")
            XCTAssertNil(secondary.text(at: 2))
            XCTAssertNil(secondary.text(at: 0.9))
            XCTAssertEqual(try Data(contentsOf: url), prefix + Data(suffix))
        }
    }

    func testPGSCompositionAndClear() throws {
        func packet(_ type: UInt8, _ payload: [UInt8], at t: UInt8 = 0) -> Data {
            Data([0x50, 0x47, 0, t, 0, 0, 0, 0, 0, 0, type, 0, UInt8(payload.count)] + payload)
        }
        var data = packet(0x16, [0,10,0,10,0,0,0,128,0,0,1,0,1,0,0,0,3,0,6])
        data += packet(0x14, [0,0,1,235,128,128,255])
        data += packet(0x15, [0,1,0,192,0,0,8,0,2,0,1,1,1,0,0])
        data += packet(0x80, [])
        data += packet(0x16, [0,10,0,10,0,0,1,0,0,0,0], at: 2)
        data += packet(0x80, [])
        let sub = try BitmapSubtitle.parse(data, name: "a.sup")
        XCTAssertEqual(sub.index(at: 0.5), 0)
        XCTAssertNil(sub.index(at: 2))
        let frame = sub.frames[0]
        XCTAssertEqual(frame.layers[0].1.image(palette: frame.palette)?.width, 2)
        XCTAssertThrowsError(try BitmapSubtitle.parse(data.prefix(18), name: "bad.sup"))
        XCTAssertNil(BitmapSubtitle.Object(width: 1, height: 1, runs: [0,255], complete: true).image(palette: [:]))
    }

    func testVobSubRequiresMatchingPair() throws {
        let dir = try temporaryDirectory()
        let files = try ["a.idx", "a.sub", "b.sub"].map { name in
            let url = dir.appendingPathComponent(name)
            try Data([0]).write(to: url)
            return OpenFile(url)
        }
        XCTAssertNotNil(VobSubPair([files[1], files[0]]))
        XCTAssertNil(VobSubPair([files[0], files[2]]))
        XCTAssertFalse(ImportKind.secondary.accepts(files[0].url))
        XCTAssertFalse(SubtitleDiscovery.matches("a.sub", video: "a.mkv"))
    }

    func testHistoryFiltersPreserveStarsBookmarksAndQueue() throws {
        var saved = Movie(key: "/movies/EP10.mp4", name: "EP10.mp4", location: "剧集")
        saved.favorite = true
        saved.duration = 88
        var marked = Movie(key: "/movies/EP2.mkv", name: "EP2.mkv", location: "剧集")
        marked.marks = [VideoMark(name: "练习", time: 2)]
        var ordinary = Movie(key: "/misc/Other.mkv", name: "Other.mkv", location: "下载")
        ordinary.finished = true
        var library = MediaLibrary(movies: [saved, marked, ordinary])
        library.playlist = Playlist(items: [PlaylistItem(ordinary)], lastPlayedKey: ordinary.key)
        XCTAssertEqual(library.history(matching: "剧集", folder: "/movies", filter: .all, order: .name).map(\.id),
                       [marked.id, saved.id])
        XCTAssertEqual(library.history(matching: "", folder: nil, filter: .favorites, order: .duration).map(\.id), [saved.id])
        XCTAssertEqual(library.history(matching: "  ", folder: nil, filter: .completed, order: .recent).count, 1)
        XCTAssertEqual(library.disposableHistory.map(\.id), [ordinary.id])
        library.removeHistory(Set(library.disposableHistory.map(\.id)))
        XCTAssertEqual(library.movies.map(\.id), [saved.id, marked.id])
        XCTAssertEqual(library.currentList.items.first?.key, ordinary.key)
        XCTAssertNil(library.currentList.lastPlayedKey)
    }

    @MainActor
    func testUpgradeAndRestorePreferencesWithoutLosingProgress() async throws {
        let store = try temporaryDirectory().appendingPathComponent("settings.json")
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        let engine = TestEngine()
        let model = PlayerModel(engine: engine, storage: store)
        var prefs = model.preferences
        XCTAssertFalse(prefs.backgroundAudio)
        prefs.defaultRate = 1.75
        prefs.controlTimeout = 0
        prefs.subtitleLanguage = .off
        model.setPreferences(prefs)
        model.openDocument(url)
        engine.state = PlaybackState(phase: .playing, elapsed: 6, duration: 12, canSeek: true,
                                     subtitles: [Track(id: 9, name: "Text")], subtitleID: 9)
        model.refresh()
        XCTAssertEqual(engine.rate, 1.75)
        XCTAssertEqual(engine.state.subtitleID, -1)
        model.selectSubtitle(9)
        model.close()
        model.toggleFavorite(try XCTUnwrap(model.library.movies.first))
        model.clearOrdinaryHistory()
        let fresh = PlayerModel(engine: engine, storage: store)
        XCTAssertEqual(fresh.preferences, prefs)
        XCTAssertEqual(fresh.library.movies.first?.favorite, true)
        XCTAssertEqual(fresh.library.movies.first?.resumeTime, 6)
        fresh.setMode(.restart)
        fresh.openDocument(url)
        engine.state = PlaybackState(phase: .playing, elapsed: 2, duration: 12, canSeek: true,
                                     subtitles: [Track(id: 9, name: "Text")], subtitleID: -1)
        fresh.refresh()
        XCTAssertEqual(engine.state.subtitleID, 9)
        fresh.close()
        fresh.resetDefaults()
        XCTAssertEqual(fresh.preferences, PlayerPreferences())
        XCTAssertEqual(fresh.library.movies.first?.subtitleID, 9)
        XCTAssertEqual(fresh.library.mode, .ask)
        fresh.openDocument(try XCTUnwrap(URL(string: "https://example.org/private.mp4")))
        XCTAssertNil(fresh.currentKey)
        XCTAssertNotNil(fresh.message)
    }

    func testLanguagePreferencesUseOnlyReportedTracks() {
        let probe = MediaProbe(tracks: [
            .init(kind: .subtitle, id: 15, selected: false, language: "zho"),
            .init(kind: .audio, id: 42, selected: false, language: "zh-Hans"),
            .init(kind: .audio, id: 33, selected: false, language: "eng")])
        let tracks = [Track(id: 42, name: "B"), Track(id: 15, name: "A")]
        XCTAssertEqual(TrackPreference.chinese.preferredID(in: probe, kind: .audio, available: tracks), 42)
        XCTAssertEqual(TrackPreference.chinese.preferredID(in: probe, kind: .subtitle, available: tracks), 15)
        XCTAssertNil(TrackPreference.english.preferredID(in: probe, kind: .audio, available: tracks))
        XCTAssertNil(TrackPreference.automatic.preferredID(in: probe, kind: .audio, available: tracks))
        XCTAssertTrue(TrackPreference.japanese.matches("ja-JP"))
        XCTAssertTrue(TrackPreference.korean.matches("kor"))
        XCTAssertFalse(TrackPreference.off.matches(nil))
    }

    @MainActor
    func testListeningSuspendsOnlyVideoAndRespectsPauseAndInterruption() async throws {
        let engine = TestEngine()
        let model = PlayerModel(engine: engine, storage: try temporaryDirectory().appendingPathComponent("a.json"))
        defer { model.close() }
        model.openDocument(try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv")))
        engine.state = PlaybackState(phase: .playing, elapsed: 5, duration: 12, canSeek: true, audioID: 4)
        model.refresh()
        model.setForeground(false)
        XCTAssertEqual(engine.state.phase, .paused)
        XCTAssertFalse(model.supportsRemoteControls)
        model.setForeground(true)
        var prefs = model.preferences
        prefs.backgroundAudio = true
        model.setPreferences(prefs)
        model.toggle()
        model.refresh()
        model.setForeground(false)
        XCTAssertTrue(model.supportsRemoteControls)
        XCTAssertTrue(engine.videoSuspended)
        XCTAssertEqual(engine.state.phase, .playing)
        model.remote(.position(8))
        XCTAssertEqual(engine.target, 8)
        model.remote(.pause)
        XCTAssertEqual(engine.state.phase, .paused)
        model.remote(.play)
        model.refresh()
        XCTAssertEqual(engine.state.phase, .playing)
        model.audioInterrupted()
        XCTAssertEqual(engine.state.phase, .paused)
        engine.requiresNewDecoder = true
        model.setForeground(true)
        XCTAssertFalse(engine.videoSuspended)
        XCTAssertEqual(model.state.phase, .paused)
        XCTAssertTrue(model.videoRestartPending)
        model.showNavigator()
        XCTAssertFalse(model.supportsRemoteControls)
        model.showingNavigator = false
        model.endNavigation()
        XCTAssertEqual(engine.state.phase, .paused)
        model.toggle()
        XCTAssertFalse(model.videoRestartPending)
        XCTAssertEqual(engine.state.phase, .loading)
        XCTAssertEqual(model.timelinePosition, 5)
    }

    @MainActor
    func testFrameSteppingAndTransientExternalAudio() async throws {
        let dir = try temporaryDirectory()
        let engine = TestEngine()
        let model = PlayerModel(engine: engine, storage: dir.appendingPathComponent("a.json"))
        let url = dir.appendingPathComponent("配音.FLAC")
        try Data([1]).write(to: url)
        XCTAssertTrue(ImportKind.audio.accepts(url))
        XCTAssertFalse(ImportKind.video.accepts(url))
        model.openDocument(try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv")))
        engine.state = PlaybackState(phase: .playing, elapsed: 3, duration: 12, canSeek: true,
            videoSize: CGSize(width: 640, height: 360), audio: [Track(id: 4, name: "原声")], audioID: 4)
        model.refresh()
        model.stepForward()
        XCTAssertEqual(engine.frameSteps, 0)
        model.pause()
        model.selectAudio(4)
        model.stepForward()
        XCTAssertEqual(engine.frameSteps, 1)
        model.open(url, as: .audio)
        XCTAssertTrue(model.loadingAudio)
        let external = Track(id: 18, name: "Audio")
        engine.state.audio.append(external)
        model.refresh()
        XCTAssertEqual(engine.state.audioID, 18)
        XCTAssertEqual(model.audioName(external), "配音.FLAC")
        XCTAssertFalse(model.loadingAudio)
        model.close()
        XCTAssertEqual(model.library.movies.first?.audioID, 4)
        XCTAssertTrue(model.externalAudio.isEmpty)
    }

    func testExternalSubtitleFormatsAndSeekDelay() throws {
        for ext in ["srt", "ass"] {
            let file = try XCTUnwrap(Bundle.main.url(forResource: "External", withExtension: ext))
            let cues = try SubtitleCue.read(OpenFile(file))
            XCTAssertEqual(cues.map(\.start), [0.5, 6])
            XCTAssertEqual(cues[1].target(delayMS: 300), 6.3, accuracy: 0.001)
            XCTAssertEqual(cues[0].target(delayMS: -800), 0)
            XCTAssertTrue(cues[1].text.contains(ext == "srt" ? "第二段" : "TOP 02"))
        }
        let vtt = "\u{feff}WEBVTT\r\n\r\nNOTE skip\r\n00:00.000 --> 00:01.000\r\nbad\r\n\r\n" +
            "id\r\n01:02.125 --> 01:03.400 align:start\r\n<i>A &amp; B</i>\r\n第二行"
        let cues = try SubtitleCue.parse(vtt, ext: "VTT")
        XCTAssertEqual(cues, [SubtitleCue(id: 0, start: 62.125, end: 63.4, text: "A & B\n第二行")])
        let ssa = #"Dialogue: Marked=0,0:00:02.30,0:00:05.00,Default,,0,0,0,,{\i1}你好,\N世界"#
        XCTAssertEqual(try SubtitleCue.parse(ssa, ext: "ssa").first?.text, "你好,\n世界")
        XCTAssertThrowsError(try SubtitleCue.parse("1\n00:60:01,000 --> 00:00:05,000\nbad", ext: "srt"))
        XCTAssertThrowsError(try SubtitleCue.parse("00:04.000 --> 00:03.000\nbad", ext: "vtt"))
    }

    func testSubtitleDiscoveryRespectsGrantsAndExplicitChoices() throws {
        let dir = try temporaryDirectory()
        let sub = dir.appendingPathComponent("第一季")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        for name in ["E01.mkv", "E01.zh-Hans.srt", "E01.en.ASS", "E010.srt", "E01.02.srt", "E01.txt"] {
            try Data([0]).write(to: sub.appendingPathComponent(name))
        }
        let grant = OpenFile(dir)
        let place = Place(path: dir.path, bookmark: try grant.bookmark())
        var movie = Movie(key: "test", name: "E01.mkv", location: "第一季", folderID: place.id, relativePath: "第一季/E01.mkv")
        let video = try XCTUnwrap(grant.child("第一季/E01.mkv"))
        XCTAssertTrue(SubtitleDiscovery.find(for: movie, video: video, place: nil).names.isEmpty)
        func discover() -> SubtitleDiscovery { SubtitleDiscovery.find(for: movie, video: video, place: place) }
        XCTAssertEqual(Set(discover().names), Set(["E01.zh-Hans.srt", "E01.en.ASS"]))
        XCTAssertNil(discover().restored)
        try Data([1]).write(to: sub.appendingPathComponent("E01.srt"))
        XCTAssertEqual(discover().restored?.name, "E01.srt")
        movie.subtitleID = -1
        XCTAssertNil(discover().restored)
        movie.subtitleID = 42
        XCTAssertNil(discover().restored)
        movie.subtitleID = nil
        movie.externalSubtitle = .sibling("E01.en.ASS")
        XCTAssertEqual(discover().restored?.name, "E01.en.ASS")
        movie.externalSubtitle = .sibling("gone.srt")
        XCTAssertTrue(discover().missing)
        XCTAssertNil(discover().restored)
        XCTAssertNil(SubtitleReference.sibling("../E01.srt").resolve(in: grant))
    }

    func testSubtitleBookmarkAndReadLimits() throws {
        let url = try temporaryDirectory().appendingPathComponent("翻译.srt")
        let text = "1\n00:00:00,200 --> 00:00:01,000\n你好"
        try text.write(to: url, atomically: true, encoding: .utf16)
        let ref = try XCTUnwrap(SubtitleReference.manual(OpenFile(url)))
        let decoded = try JSONDecoder().decode(SubtitleReference.self, from: JSONEncoder().encode(ref))
        let file = try XCTUnwrap(decoded.resolve(in: nil))
        XCTAssertEqual(try SubtitleCue.read(file).first?.text, "你好")
        try Data(repeating: 65, count: 8 * 1024 * 1024 + 1).write(to: url)
        XCTAssertThrowsError(try SubtitleCue.read(file))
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
    func testScrubFreezesTimelineAndReleasesOnceWithoutSnapBack() throws {
        let engine = TestEngine()
        let model = PlayerModel(engine: engine, storage: try temporaryDirectory().appendingPathComponent("rail.json"))
        defer { model.close() }
        model.open(try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv")), as: .video)
        engine.state = PlaybackState(phase: .playing, elapsed: 3, duration: 12, canSeek: true)
        model.refresh()
        XCTAssertTrue(model.beginScrub())
        XCTAssertFalse(model.beginScrub())
        XCTAssertEqual(engine.state.phase, .paused)
        engine.state.elapsed = 3.2
        model.refresh()
        XCTAssertEqual(model.timelinePosition, 3)
        XCTAssertNil(engine.target)
        model.finishScrub(at: 8)
        XCTAssertEqual(engine.state.phase, .playing)
        XCTAssertEqual(engine.target, 8)
        model.finishScrub(at: 11)
        model.refresh()
        XCTAssertEqual(engine.target, 8)
        XCTAssertEqual(model.timelinePosition, 8)
        engine.state.elapsed = 8.2
        model.refresh()
        XCTAssertEqual(model.timelinePosition, 8.2)
        engine.state.phase = .paused
        model.refresh()
        XCTAssertTrue(model.beginScrub())
        model.finishScrub(at: 4)
        XCTAssertEqual(engine.state.phase, .paused)
        XCTAssertEqual(engine.target, 4)
    }

    @MainActor
    func testStoppedDecoderRestartsAtUserSelectionAndRetainsTimeline() throws {
        let engine = TestEngine()
        let model = PlayerModel(engine: engine, storage: try temporaryDirectory().appendingPathComponent("tail.json"))
        defer { model.close() }
        model.open(try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4")), as: .video)
        engine.state = PlaybackState(phase: .playing, elapsed: 11.9, duration: 12, canSeek: true,
                                     videoSize: CGSize(width: 640, height: 360))
        model.refresh()
        engine.state = PlaybackState(phase: .ended)
        model.refresh()
        model.refresh()
        XCTAssertTrue(model.canNavigate)
        XCTAssertEqual(model.timelineDuration, 12)
        XCTAssertEqual(model.timelinePosition, 12)
        XCTAssertEqual(model.state.videoSize.width, 640)
        XCTAssertTrue(model.library.movies.first?.finished == true)
        model.skip(forward: true)
        XCTAssertEqual(model.state.phase, .ended)
        XCTAssertTrue(model.beginScrub())
        model.finishScrub(at: 4.25)
        XCTAssertEqual(model.state.phase, .loading)
        XCTAssertEqual(model.timelinePosition, 4.25)
        XCTAssertEqual(model.timelineDuration, 12)
        engine.state = PlaybackState(phase: .playing, elapsed: 0, duration: 12, canSeek: true)
        model.refresh()
        XCTAssertEqual(engine.target, 4.25)
        engine.state.elapsed = 4.4
        model.refresh()
        model.checkpoint()
        XCTAssertEqual(model.library.movies.first?.finished, false)
        XCTAssertEqual(model.library.movies.first?.elapsed, 4.4)
        model.close()
        model.openStream(try NetworkMedia("rtsp://example.org/live"))
        engine.state = PlaybackState(phase: .ended)
        model.refresh()
        XCTAssertFalse(model.canScrub)
        XCTAssertEqual(model.timelineDuration, 0)
    }

    @MainActor
    func testScrubCancellationAndLastFrameRaceDoNotAdvance() throws {
        let engine = TestEngine()
        let model = PlayerModel(engine: engine, storage: try temporaryDirectory().appendingPathComponent("race.json"))
        defer { model.close() }
        model.open(try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv")), as: .video)
        engine.state = PlaybackState(phase: .playing, elapsed: 11.7, duration: 12, canSeek: true)
        model.refresh()
        model.includeCurrent()
        model.setOrder(.repeatOne)
        XCTAssertTrue(model.beginScrub())
        model.finishScrub(at: nil)
        XCTAssertNil(engine.target)
        XCTAssertEqual(engine.state.phase, .playing)
        XCTAssertTrue(model.beginScrub())
        model.setForeground(false)
        model.finishScrub(at: 5)
        XCTAssertNil(engine.target)
        XCTAssertEqual(engine.state.phase, .paused)
        model.setForeground(true)
        engine.play()
        model.refresh()
        XCTAssertTrue(model.beginScrub())
        engine.state = PlaybackState(phase: .ended)
        model.refresh()
        XCTAssertEqual(model.state.phase, .playing)
        model.finishScrub(at: 6)
        XCTAssertEqual(model.timelinePosition, 6)
        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.state.phase, .loading)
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

    @MainActor
    func testNamedLoopBookmarkSurvivesReopeningAndSeeks() async throws {
        let engine = TestEngine()
        let store = try temporaryDirectory().appendingPathComponent("segments.json")
        let model = PlayerModel(engine: engine, storage: store)
        let video = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        model.open(video, as: .video)
        engine.state = PlaybackState(phase: .playing, elapsed: 6, duration: 12, canSeek: true)
        model.refresh()
        XCTAssertNotNil(model.storeMark(at: 2, end: 2.9))
        XCTAssertNotNil(model.storeMark(at: 2, end: 13))
        XCTAssertNil(model.storeMark(at: 2.5, end: 7.5, name: " 重点 "))
        XCTAssertNil(model.storeMark(at: 2.5))
        XCTAssertNotNil(model.storeMark(at: 2.5, end: 7.5))
        XCTAssertFalse(model.loop.enabled)
        XCTAssertNil(engine.target)
        model.close()
        let restored = PlayerModel(engine: engine, storage: store)
        let entry = try XCTUnwrap(restored.library.savedMarks(matching: "重点").first)
        XCTAssertEqual(entry.mark.endTime, 7.5)
        restored.openMark(entry)
        for _ in 0..<100 {
            if !restored.busy { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(restored.pending)
        engine.state = PlaybackState(phase: .playing, elapsed: 0, duration: 12, canSeek: true)
        restored.refresh()
        XCTAssertEqual(engine.target, 2.5)
        XCTAssertFalse(restored.loop.enabled)
        engine.state.elapsed = 2.6
        restored.refresh()
        XCTAssertEqual(restored.loop.a, 2.5)
        XCTAssertEqual(restored.loop.b, 7.5)
        XCTAssertTrue(restored.loop.enabled)
        restored.refresh()
        engine.target = nil
        engine.state.elapsed = 7.6
        restored.refresh()
        XCTAssertEqual(engine.target, 2.5)
        restored.seek(9)
        XCTAssertFalse(restored.loop.enabled)
        restored.setSleepPlan(.endOfItem)
        restored.activateMark(entry.mark)
        XCTAssertNil(restored.sleepPlan)
        restored.clearLoop()
        restored.close()
        XCTAssertEqual(try MediaLibrary.load(from: store).savedMarks(matching: "重点").count, 1)
    }

    @MainActor
    func testNavigationSkipSettingsAndPauseRules() async throws {
        let engine = TestEngine()
        let store = try temporaryDirectory().appendingPathComponent("steps.json")
        let model = PlayerModel(engine: engine, storage: store)
        let video = try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4"))
        model.open(video, as: .video)
        engine.state = PlaybackState(phase: .paused, elapsed: 6, duration: 12, canSeek: true)
        model.refresh()
        XCTAssertEqual(model.skipSeconds, 10)
        model.setSkipSeconds(77)
        XCTAssertEqual(model.skipSeconds, 10)
        model.setSkipSeconds(5)
        model.skip(forward: true)
        XCTAssertEqual(engine.target, 11)
        model.skip(forward: false)
        XCTAssertEqual(engine.target, 1)
        model.setSkipSeconds(30)
        model.skip(forward: false)
        XCTAssertEqual(engine.target, 0)
        model.skip(forward: true)
        XCTAssertEqual(engine.target, 12)
        model.showNavigator()
        XCTAssertTrue(model.showingNavigator)
        model.endNavigation()
        XCTAssertEqual(engine.state.phase, .paused)
        engine.state.phase = .playing
        model.refresh()
        model.showNavigator()
        XCTAssertEqual(engine.state.phase, .paused)
        model.setForeground(false)
        model.setForeground(true)
        model.endNavigation()
        XCTAssertEqual(engine.state.phase, .paused)
        model.close()
        XCTAssertEqual(PlayerModel(engine: engine, storage: store).skipSeconds, 30)
    }

    @MainActor
    func testNetworkSegmentsStayPrivateAndLiveStreamsDisableNavigation() async throws {
        let engine = TestEngine()
        let store = try temporaryDirectory().appendingPathComponent("network.json")
        let model = PlayerModel(engine: engine, storage: store)
        model.openStream(try NetworkMedia("https://example.org/demo.mp4?secret=local"))
        engine.state = PlaybackState(phase: .playing)
        model.refresh()
        model.showNavigator()
        XCTAssertFalse(model.showingNavigator)
        engine.state = PlaybackState(phase: .playing, elapsed: 3, duration: 12, canSeek: true)
        model.refresh()
        let preview = await model.preview(at: 3)
        XCTAssertNil(preview)
        model.markA()
        engine.state.elapsed = 8
        model.refresh()
        model.markB()
        model.saveLoop()
        XCTAssertEqual(model.marks.first?.endTime, 8)
        model.close()
        XCTAssertTrue(model.marks.isEmpty)
        XCTAssertTrue(try MediaLibrary.load(from: store).movies.isEmpty)
    }

    func testLegacyPointBookmarkHasNoLoop() throws {
        let data = Data(#"{"id":"5F1C25E2-6C1A-4B86-9847-BCA021F7522B","name":"旧书签","time":3.25}"#.utf8)
        let mark = try JSONDecoder().decode(VideoMark.self, from: data)
        XCTAssertNil(mark.endTime)
        XCTAssertTrue(mark.isValid(duration: 12))
        XCTAssertEqual(mark.timeLabel, "00:03.250")
    }

    func testChapterNamesAndMilliseconds() {
        let chapters = Chapter.list([
            ["VLCChapterDescriptionTimeOffset": 30500, "VLCChapterDescriptionName": "  "],
            ["VLCChapterDescriptionTimeOffset": 5000, "VLCChapterDescriptionName": "  开场 "],
            ["VLCChapterDescriptionTimeOffset": -1], ["unrelated": "not a chapter"]
        ])
        XCTAssertEqual(chapters.map(\.name), ["开场", "章节 1"])
        XCTAssertEqual(chapters.map(\.time), [5, 30.5])
    }

    func testV07PlaylistMigrationAndListNames() throws {
        let old = """
        {"movies":[],"places":[],"mode":"每次询问","playlist":{"order":"播完停止",
         "items":[{"key":"sample:Tracks.mkv","name":"Tracks.mkv","location":"内置测试片"}]}}
        """
        var library = try JSONDecoder().decode(MediaLibrary.self, from: Data(old.utf8))
        let original = library.currentList
        XCTAssertEqual(original.name, "默认列表")
        XCTAssertEqual(original.order, .stop)
        XCTAssertEqual(original.items.first?.name, "Tracks.mkv")
        XCTAssertFalse(library.createList("  "))
        XCTAssertFalse(library.createList(" 默认列表 "))
        XCTAssertFalse(library.createList(String(repeating: "字", count: 41)))
        XCTAssertFalse(library.renameList("无效"))
        XCTAssertFalse(library.deleteCurrentList())
        XCTAssertTrue(library.createList("  Swift  "))
        let swiftID = library.currentList.id
        XCTAssertEqual(library.currentList.name, "Swift")
        XCTAssertFalse(library.createList("swift"))
        XCTAssertTrue(library.createList("旅行"))
        XCTAssertFalse(library.renameList("Swift"))
        XCTAssertTrue(library.renameList("旅行 2"))
        let store = try temporaryDirectory().appendingPathComponent("migration.json")
        try library.save(to: store)
        library = try MediaLibrary.load(from: store)
        XCTAssertEqual(library.currentList.name, "旅行 2")
        XCTAssertEqual(library.playlists.count, 3)
        XCTAssertEqual(library.playlists.first?.id, original.id)
        XCTAssertTrue(library.deleteCurrentList())
        XCTAssertEqual(library.currentList.items.first?.name, "Tracks.mkv")
        XCTAssertTrue(library.selectList(swiftID))
        XCTAssertEqual(library.currentList.name, "Swift")
        XCTAssertEqual(library.playlists.count, 2)
    }

    func testListRelocationAndContinuationAcrossAllQueues() throws {
        var library = MediaLibrary()
        let old = Movie(key: "/old/a.mp4", name: "a.mp4", location: "old")
        var relocated = old
        relocated.key = "/new/a.mp4"
        relocated.location = "new"
        let next = Movie(key: "/new/b.mp4", name: "b.mp4", location: "new")
        let before = PlaylistItem(old)
        var list = Playlist()
        list.append([before, PlaylistItem(next)])
        list.lastPlayedKey = old.key
        library.playlist = list
        XCTAssertTrue(library.createList("课程"))
        library.playlist?.append([before, PlaylistItem(relocated), PlaylistItem(next)])
        library.playlist?.lastPlayedKey = old.key
        library.relocate(old.key, to: relocated)
        library.put(relocated)
        for queue in library.playlists {
            XCTAssertEqual(queue.items.map(\.key), [relocated.key, next.key])
            XCTAssertEqual(queue.lastPlayedKey, relocated.key)
            XCTAssertEqual(queue.continuation(in: library)?.key, relocated.key)
        }
        relocated.finished = true
        library.put(relocated)
        XCTAssertEqual(library.currentList.continuation(in: library)?.key, next.key)
        library.playlist?.order = .stop
        XCTAssertNil(library.currentList.continuation(in: library))
        library.playlist?.order = .repeatOne
        XCTAssertEqual(library.currentList.continuation(in: library)?.key, relocated.key)
    }

    @MainActor
    func testPlaylistIsolationCopyAndSwitchWhilePlaying() async throws {
        let engine = TestEngine()
        let store = try temporaryDirectory().appendingPathComponent("lists.json")
        let model = PlayerModel(engine: engine, storage: store)
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        let original = model.playlist.id
        model.setOrder(.repeatOne)
        model.createList("教学")
        let course = model.playlist.id
        model.setOrder(.stop)
        model.open(url, as: .video)
        engine.state = PlaybackState(phase: .playing, elapsed: 6, duration: 12, canSeek: true)
        model.refresh()
        model.addMark()
        model.includeCurrent()
        let first = try XCTUnwrap(model.playlist.items.first)
        model.copyItem(first, to: original)
        model.copyItem(first, to: original)
        XCTAssertTrue(model.playingList)
        model.selectList(original)
        XCTAssertFalse(model.playingList)
        XCTAssertEqual(model.title, "Tracks.mkv")
        XCTAssertEqual(engine.state.phase, .playing)
        XCTAssertEqual(model.playlist.order, .repeatOne)
        XCTAssertEqual(model.playlist.items.count, 1)
        XCTAssertNil(model.playlist.lastPlayedKey)
        model.close()
        model.selectList(course)
        model.renameList("课堂")
        let restored = PlayerModel(engine: engine, storage: store)
        XCTAssertEqual(restored.playlist.name, "课堂")
        XCTAssertEqual(restored.playlist.order, .stop)
        XCTAssertEqual(restored.playlist.lastPlayedKey, first.key)
        restored.continuePlaylist()
        for _ in 0..<100 {
            if !restored.busy { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(restored.pending)
        XCTAssertTrue(restored.playingList)
        engine.state = PlaybackState(phase: .playing, elapsed: 0, duration: 12, canSeek: true)
        restored.refresh()
        XCTAssertEqual(engine.target, 6)
        engine.state.elapsed = 6
        restored.refresh()
        restored.close()
        restored.clearPlaylist()
        XCTAssertEqual(restored.playlist.id, course)
        XCTAssertEqual(restored.playlist.order, .stop)
        XCTAssertNil(restored.playlist.lastPlayedKey)
        restored.deleteList()
        XCTAssertEqual(restored.playlist.id, original)
        XCTAssertEqual(restored.playlist.items.count, 1)
        XCTAssertEqual(restored.library.movies.first?.marks?.count, 1)
        XCTAssertEqual(restored.library.movies.first?.resumeTime, 6)
    }

    @MainActor
    func testSavedMarkSearchAndEditPreserveProgress() throws {
        let store = try temporaryDirectory().appendingPathComponent("search.json")
        var library = MediaLibrary()
        let place = Place(path: "/home", bookmark: Data(), alias: "网课")
        library.places = [place]
        var a = Movie(key: "a", name: "Swift.mp4", location: "home", folderID: place.id, relativePath: "基础/Swift.mp4")
        let b = Movie(key: "b", name: "movie.mkv", location: "资料", marks: [VideoMark(name: "开场", time: 1)])
        a.elapsed = 65
        a.duration = 100
        a.marks = [VideoMark(name: "开场", time: 0), VideoMark(name: "闭包", time: 20)]
        library.put(a)
        library.put(b)
        try library.save(to: store)
        let model = PlayerModel(engine: TestEngine(), storage: store)
        XCTAssertEqual(model.library.savedMarks(matching: " 开场 ").count, 2)
        XCTAssertEqual(model.library.savedMarks(matching: "swift").count, 2)
        XCTAssertEqual(model.library.savedMarks(matching: "网课").count, 2)
        XCTAssertEqual(model.library.savedMarks(matching: "基础").count, 2)
        let entry = try XCTUnwrap(model.library.savedMarks(matching: "闭包").first)
        model.editSavedMark(entry, name: "  语法  ")
        XCTAssertEqual(model.library.savedMarks(matching: "语法").first?.mark.name, "语法")
        model.editSavedMark(entry, name: nil)
        let loaded = try MediaLibrary.load(from: store)
        XCTAssertEqual(loaded.savedMarks(matching: "").count, 2)
        XCTAssertEqual(loaded.movies.map(\.key), ["b", "a"])
        XCTAssertEqual(loaded.movies.last?.resumeTime, 65)
        XCTAssertEqual(loaded.movies.last?.lastPlayed, a.lastPlayed)
    }

    func testPlaylistOrderingModesAndIndependentHistory() throws {
        var movie = Movie(key: "/A/movie.mkv", name: "movie.mkv", location: "A")
        movie.marks = [VideoMark(name: "开头", time: 5)]
        let a = PlaylistItem(movie)
        let b = PlaylistItem(Movie(key: "/B/movie.mkv", name: "movie.mkv", location: "B"))
        var list = Playlist()
        list.append([a, b, a])
        XCTAssertEqual(list.items.map(\.key), [a.key, b.key])
        XCTAssertEqual(list.target(from: a.key, automatic: true)?.key, b.key)
        XCTAssertNil(list.target(from: b.key, automatic: true))
        list.order = .repeatAll
        XCTAssertEqual(list.target(from: b.key, automatic: true)?.key, a.key)
        XCTAssertEqual(list.target(from: a.key, offset: -1, automatic: false)?.key, b.key)
        list.order = .repeatOne
        XCTAssertEqual(list.target(from: a.key, automatic: true)?.key, a.key)
        XCTAssertEqual(list.target(from: a.key, automatic: false)?.key, b.key)
        list.order = .stop
        XCTAssertNil(list.target(from: a.key, automatic: true))
        list.move(b.key, by: -1)
        XCTAssertEqual(list.items.map(\.key), [b.key, a.key])
        var library = MediaLibrary()
        library.playlist = list
        library.put(movie)
        let url = try temporaryDirectory().appendingPathComponent("queue.json")
        try library.save(to: url)
        let loaded = try MediaLibrary.load(from: url)
        XCTAssertEqual(loaded.playlist?.order, .stop)
        XCTAssertEqual(loaded.playlist?.items.map(\.key), [b.key, a.key])
        XCTAssertEqual(a.movie(in: loaded).marks?.first?.name, "开头")
        library.movies = []
        XCTAssertNil(a.movie(in: library).marks)
    }

    @MainActor
    func testBookmarksSurviveReopenAndSeek() async throws {
        let store = try temporaryDirectory().appendingPathComponent("marks.json")
        let engine = TestEngine()
        let video = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        let model = PlayerModel(engine: engine, storage: store)
        model.setMode(.restart)
        model.open(video, as: .video)
        engine.state = PlaybackState(phase: .playing, elapsed: 6, duration: 12, canSeek: true)
        model.refresh()
        model.addMark()
        let mark = try XCTUnwrap(model.marks.first)
        model.renameMark(mark.id, to: " 安装步骤 ")
        model.addMark()
        XCTAssertEqual(model.marks.count, 1)
        engine.state.elapsed = 2
        model.refresh()
        model.addMark()
        XCTAssertEqual(model.marks.map(\.time), [2, 6])
        model.close()
        let restored = PlayerModel(engine: engine, storage: store)
        restored.open(video, as: .video)
        engine.state = PlaybackState(phase: .paused, elapsed: 0, duration: 12, canSeek: true)
        restored.refresh()
        XCTAssertEqual(restored.marks.last?.name, "安装步骤")
        restored.jump(to: mark.time)
        XCTAssertEqual(engine.target, 6)
        restored.deleteMark(mark.id)
        XCTAssertEqual(try MediaLibrary.load(from: store).movies.first?.marks?.count, 1)
        restored.close()
    }

    @MainActor
    func testEndAdvancesOnlyWithPlaylistAndStopsAtLastItem() async throws {
        let engine = TestEngine()
        let store = try temporaryDirectory().appendingPathComponent("queue.json")
        let model = PlayerModel(engine: engine, storage: store)
        let mkv = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        let mp4 = try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4"))
        model.enqueueFiles([mkv, mp4])
        XCTAssertEqual(model.playlist.items.count, 2)
        XCTAssertTrue(model.library.movies.isEmpty)
        model.open(mkv, as: .video)
        engine.state = PlaybackState(phase: .ended, elapsed: 12, duration: 12)
        model.refresh()
        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.title, "Tracks.mkv")
        model.includeCurrent()
        model.toggle()
        engine.state = PlaybackState(phase: .playing, elapsed: 11, duration: 12, canSeek: true)
        model.refresh()
        engine.state.phase = .ended
        model.refresh()
        XCTAssertTrue(model.busy)
        for _ in 0..<100 {
            if !model.busy { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.title, "Pattern.mp4")
        XCTAssertTrue(model.playingList)
        XCTAssertEqual(model.library.movies.first?.finished, true)
        engine.state = PlaybackState(phase: .ended, elapsed: 12, duration: 12)
        model.refresh()
        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.state.phase, .ended)
        model.clearPlaylist()
        XCTAssertFalse(model.playingList)
        XCTAssertEqual(model.library.movies.count, 2)
        model.close()
    }

    @MainActor
    func testClosingAndBackgroundCancelPendingAdvance() async throws {
        let store = try temporaryDirectory().appendingPathComponent("advance.json")
        let engine = TestEngine()
        let model = PlayerModel(engine: engine, storage: store)
        let mkv = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        let mp4 = try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4"))
        model.enqueueFiles([mkv, mp4])
        model.open(mkv, as: .video)
        model.includeCurrent()
        engine.state = PlaybackState(phase: .ended, elapsed: 12, duration: 12)
        model.refresh()
        XCTAssertTrue(model.busy)
        model.setForeground(false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.title, "Tracks.mkv")
        XCTAssertFalse(model.busy)
        model.setForeground(true)
        model.close()
        XCTAssertEqual(model.state.phase, .idle)
    }

    func testNetworkAddressValidationAndAirPlayEligibility() throws {
        let direct = try NetworkMedia("  HTTPS://nas.local/电影/一.mp4  ")
        XCTAssertEqual(direct.url.lastPathComponent, "一.mp4")
        XCTAssertTrue(NetworkMedia.supportsSystemPlayback(direct.url))
        XCTAssertTrue(NetworkMedia.supportsSystemPlayback(try NetworkMedia("https://example.org/a.m3u8").url))
        XCTAssertFalse(NetworkMedia.supportsSystemPlayback(try NetworkMedia("rtsp://camera.local/live").url))
        XCTAssertFalse(NetworkMedia.supportsSystemPlayback(URL(fileURLWithPath: "/A.mkv")))
        for raw in ["file:///private/file", "ftp://host/movie", "http://", "rtsp://user:pw@host/camera",
                    "https://host:70000/file", "https://host/file\nextra"] {
            XCTAssertThrowsError(try NetworkMedia(raw))
        }
        XCTAssertThrowsError(try NetworkMedia("rtsp://nas.local/live", kind: .webDAV))
        XCTAssertThrowsError(try NetworkMedia("http://nas.local/a?key=x", kind: .webDAV))
        XCTAssertEqual(try NetworkMedia("http://nas.local/a", kind: .webDAV).url.absoluteString, "http://nas.local/a/")
    }

    func testWebDAVFiltersNonMediaAndForeignLinks() throws {
        let dir = try NetworkMedia("https://nas.local/video/", kind: .webDAV).url
        let xml = """
        <D:multistatus xmlns:D="DAV:">
          <D:response><D:href>/video/</D:href><D:collection/></D:response>
          <D:response><D:href>/video/Show%20A</D:href><D:propstat><D:prop><D:resourcetype>
          <D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>10.mp4</D:href></D:response>
          <D:response><D:href>/video/2.mkv</D:href></D:response>
          <D:response><D:href>/video/2.mkv</D:href></D:response>
          <D:response><D:href>/video/a.srt</D:href></D:response>
          <D:response><D:href>https://other.local/video/movie.mp4</D:href></D:response>
          <D:response><D:href>../escape.mp4</D:href></D:response>
          <D:response><D:href>/video/a/b.mov</D:href></D:response>
        </D:multistatus>
        """
        let files = try DAVClient.entries(Data(xml.utf8), at: dir)
        XCTAssertEqual(files.map(\.name), ["Show A", "2.mkv", "10.mp4"])
        XCTAssertTrue(try XCTUnwrap(files.first).url.hasDirectoryPath)
        XCTAssertThrowsError(try DAVClient.entries(Data("<html/>".utf8), at: dir))
        XCTAssertThrowsError(try DAVClient.entries(Data("<!DOCTYPE root><root/>".utf8), at: dir))
    }

    @MainActor
    func testStreamIsEphemeralAndFavoritesAreExplicit() async throws {
        let engine = TestEngine()
        let store = try temporaryDirectory().appendingPathComponent("library.json")
        let model = PlayerModel(engine: engine, storage: store)
        let link = try NetworkMedia("https://example.org/movie.mp4?token=temporary-code")
        XCTAssertFalse(link.canSave)
        model.favorite(link, name: "Do not save")
        XCTAssertNil(model.library.networkFavorites)
        model.openStream(link)
        engine.state = PlaybackState(phase: .playing, elapsed: 12, duration: 50, canSeek: true)
        model.refresh()
        XCTAssertTrue(model.isNetwork)
        XCTAssertEqual(model.title, "example.org")
        XCTAssertEqual(model.location, "example.org")
        let localDetails = await model.localMediaDetails()
        XCTAssertNil(localDetails)
        model.addMark()
        model.includeCurrent()
        model.close()
        XCTAssertTrue(model.playlist.items.isEmpty)
        XCTAssertTrue(model.library.movies.isEmpty)
        let address = try NetworkMedia("https://nas.local/media/", kind: .webDAV)
        model.favorite(address, name: "NAS")
        model.favorite(address, name: "电影")
        let loaded = try MediaLibrary.load(from: store)
        XCTAssertEqual(loaded.networkFavorites?.count, 1)
        XCTAssertEqual(loaded.networkFavorites?.first?.name, "电影")
        XCTAssertFalse(try String(contentsOf: store, encoding: .utf8).contains("temporary-code"))
        model.removeFavorite(try XCTUnwrap(loaded.networkFavorites?.first?.id))
        XCTAssertEqual(try MediaLibrary.load(from: store).networkFavorites?.count, 0)
    }

    @MainActor
    func testNativeHandoffRestoresPausedProgress() async throws {
        let engine = TestEngine()
        let store = try temporaryDirectory().appendingPathComponent("airplay.json")
        let model = PlayerModel(engine: engine, storage: store)
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4"))
        model.open(url, as: .video)
        engine.state = PlaybackState(phase: .paused, elapsed: 4, duration: 12, canSeek: true)
        model.refresh()
        model.beginSystemPlayback(.airPlay)
        let session = try XCTUnwrap(model.systemSession)
        await session.prepare()
        XCTAssertTrue(session.ready)
        XCTAssertTrue(session.player.allowsExternalPlayback)
        XCTAssertEqual(try XCTUnwrap(session.elapsed), 4, accuracy: 0.3)
        _ = await session.player.seek(to: CMTime(seconds: 7, preferredTimescale: 600),
                                      toleranceBefore: .zero, toleranceAfter: .zero)
        model.finishSystemPlayback()
        XCTAssertNil(model.systemSession)
        XCTAssertNil(session.player.currentItem)
        engine.state = PlaybackState(phase: .playing, elapsed: 0, duration: 12, canSeek: true)
        model.refresh()
        XCTAssertEqual(try XCTUnwrap(engine.target), 7, accuracy: 0.3)
        engine.state.elapsed = 7
        model.refresh()
        XCTAssertEqual(engine.state.phase, .paused)
        model.close()
    }

    @MainActor
    func testPictureInPictureCallbacksRestoreOnlyTheActiveSession() async throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4"))
        let session = SystemPlaybackSession(file: OpenFile(url), position: 0, playing: true,
                                            mode: .multitasking, rate: 1)
        let controller = AVPlayerViewController()
        controller.player = session.player
        defer { controller.player = nil; session.stop() }
        XCTAssertFalse(session.playerViewControllerShouldAutomaticallyDismissAtPictureInPictureStart(controller))
        session.backgroundAudio = false
        session.playerViewControllerWillStartPictureInPicture(controller)
        let restored = await withCheckedContinuation { continuation in
            session.playerViewController(controller, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler: {
                continuation.resume(returning: $0)
            })
        }
        XCTAssertTrue(restored)
        XCTAssertTrue(session.floating)
        session.enterBackground()
        XCTAssertTrue(session.playWhenReady)
        session.playerViewControllerDidStopPictureInPicture(controller)
        session.playerViewController(controller, failedToStartPictureInPictureWithError: URLError(.unknown))
        controller.player = nil
        let stale = await withCheckedContinuation { continuation in
            session.playerViewController(controller, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler: {
                continuation.resume(returning: $0)
            })
        }
        XCTAssertFalse(stale)
        XCTAssertFalse(session.floating)
        XCTAssertNotNil(session.pipIssue)
        session.enterBackground()
        XCTAssertFalse(session.playWhenReady)
    }

    @MainActor
    func testMultitaskingBackgroundPolicyAndTimer() async throws {
        let engine = TestEngine()
        let store = try temporaryDirectory().appendingPathComponent("system.json")
        let model = PlayerModel(engine: engine, storage: store)
        defer { model.close() }
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4"))
        model.open(url, as: .video)
        engine.state = PlaybackState(phase: .playing, elapsed: 3, duration: 12, canSeek: true)
        model.refresh()
        model.setRate(1.25)
        model.beginSystemPlayback(.multitasking)
        let session = try XCTUnwrap(model.systemSession)
        XCTAssertTrue(session.backgroundAudio)
        XCTAssertEqual(session.player.audiovisualBackgroundPlaybackPolicy, .continuesIfPossible)
        XCTAssertEqual(session.player.defaultRate, 1.25)
        XCTAssertFalse(session.player.allowsExternalPlayback)
        XCTAssertEqual(engine.state.phase, .idle)
        await session.prepare()
        XCTAssertTrue(session.ready)
        model.setForeground(false)
        XCTAssertTrue(session.playWhenReady)
        XCTAssertGreaterThan(session.player.rate, 0)
        model.setSleepPlan(.deadline(.now.advanced(by: .milliseconds(50))))
        try await waitForSleepExpiry(model)
        XCTAssertEqual(session.player.rate, 0)
        XCTAssertFalse(session.playWhenReady)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(MediaLibrary.load(from: store).movies.first?.elapsed), 2.9)
        model.setForeground(true)
        session.backgroundAudio = false
        XCTAssertEqual(session.player.audiovisualBackgroundPlaybackPolicy, .automatic)
        session.player.play()
        model.setForeground(false)
        XCTAssertEqual(session.player.rate, 0)
        model.setForeground(true)
        model.finishSystemPlayback()
        XCTAssertNil(session.player.currentItem)
        XCTAssertNil(model.systemSession)
    }

    @MainActor
    func testSystemTimerCanExpireBeforePreparationAndRejectsMKV() async throws {
        let engine = TestEngine()
        let model = PlayerModel(engine: engine, storage: try temporaryDirectory().appendingPathComponent("sleep.json"))
        defer { model.close() }
        let mkv = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        let mp4 = try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4"))
        model.open(mkv, as: .video)
        engine.state = PlaybackState(phase: .playing, elapsed: 2, duration: 12, canSeek: true)
        model.refresh()
        model.beginSystemPlayback(.multitasking)
        XCTAssertNil(model.systemSession)
        XCTAssertEqual(engine.state.phase, .playing)
        XCTAssertNotNil(model.message)
        model.setForeground(false)
        XCTAssertEqual(engine.state.phase, .paused)
        model.setForeground(true)
        model.open(mp4, as: .video)
        engine.state = PlaybackState(phase: .playing, elapsed: 2, duration: 12, canSeek: true)
        model.refresh()
        model.beginSystemPlayback(.multitasking)
        let session = try XCTUnwrap(model.systemSession)
        model.setSleepPlan(.deadline(.now))
        try await waitForSleepExpiry(model)
        await session.prepare()
        XCTAssertTrue(session.ready)
        XCTAssertEqual(session.player.rate, 0)
        XCTAssertFalse(session.playWhenReady)
    }

    @MainActor
    private func waitForSleepExpiry(_ model: PlayerModel) async throws {
        for _ in 0..<100 {
            if model.sleepPlan == nil { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Sleep timer did not fire")
    }

    @MainActor
    func testEndOfItemStopsLoopAndPlaylistOnce() async throws {
        let engine = TestEngine()
        let model = PlayerModel(engine: engine, storage: try temporaryDirectory().appendingPathComponent("end.json"))
        defer { model.close() }
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        model.open(url, as: .video)
        model.includeCurrent()
        model.setOrder(.repeatOne)
        engine.state = PlaybackState(phase: .playing, elapsed: 2, duration: 12, canSeek: true)
        model.refresh()
        model.markA()
        engine.state.elapsed = 6
        model.refresh()
        model.markB()
        XCTAssertTrue(model.loop.enabled)
        model.setSleepPlan(.endOfItem)
        XCTAssertFalse(model.loop.enabled)
        engine.state = PlaybackState(phase: .ended, elapsed: 12, duration: 12)
        model.refresh()
        XCTAssertEqual(model.state.phase, .ended)
        XCTAssertNil(model.sleepPlan)
        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.playlist.order, .repeatOne)
        model.toggle()
        engine.state = PlaybackState(phase: .playing, elapsed: 2, duration: 12, canSeek: true)
        model.refresh()
        engine.state.phase = .ended
        model.refresh()
        XCTAssertEqual(model.state.phase, .loading)
    }

    @MainActor
    func testCountdownSurvivesAdvanceAndCancelsOnClose() async throws {
        let engine = TestEngine()
        let model = PlayerModel(engine: engine, storage: try temporaryDirectory().appendingPathComponent("advance.json"))
        let mkv = try XCTUnwrap(Bundle.main.url(forResource: "Tracks", withExtension: "mkv"))
        let mp4 = try XCTUnwrap(Bundle.main.url(forResource: "Pattern", withExtension: "mp4"))
        model.enqueueFiles([mkv, mp4])
        model.open(mkv, as: .video)
        model.includeCurrent()
        let deadline = SleepPlan.deadline(.now.advanced(by: .seconds(300)))
        model.setSleepPlan(deadline)
        engine.state = PlaybackState(phase: .ended, elapsed: 12, duration: 12)
        model.refresh()
        for _ in 0..<100 {
            if !model.busy { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.title, "Pattern.mp4")
        XCTAssertEqual(model.sleepPlan, deadline)
        engine.state = PlaybackState(phase: .playing, elapsed: 2, duration: 12, canSeek: true)
        model.refresh()
        model.setSleepPlan(.deadline(.now))
        model.setSleepPlan(nil)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(engine.state.phase, .playing)
        model.setSleepPlan(.deadline(.now))
        try await waitForSleepExpiry(model)
        XCTAssertEqual(engine.state.phase, .paused)
        model.setSleepPlan(deadline)
        model.close()
        XCTAssertNil(model.sleepPlan)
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
    var videoSuspended = false
    var requiresNewDecoder = false
    var frameSteps = 0
    func suspendVideo(_ suspended: Bool) -> Bool {
        videoSuspended = suspended
        return suspended || !requiresNewDecoder
    }
    func stepForward() { frameSteps += 1 }
    func attachAudio(_ url: URL) -> Bool { true }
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


// A loopback-only, ephemeral fixture. No media or test traffic leaves the simulator.
private final class MediaFixture: @unchecked Sendable {
    private let listener: NWListener
    let port: NWEndpoint.Port
    private let data: Data

    init(data: Data, ready: XCTestExpectation) throws {
        self.data = data
        // An explicitly required local endpoint may still report port zero when
        // constructed with .any. Bind a concrete loopback endpoint and wait for ready.
        port = try XCTUnwrap(NWEndpoint.Port(rawValue: UInt16.random(in: 49152...65534)))
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        listener = try NWListener(using: params)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
            if case let .failed(error) = state { XCTFail("Loopback server failed: \(error)") }
        }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            self?.read(connection, prefix: Data())
        }
        listener.start(queue: .main)
    }

    func stop() { listener.cancel() }

    private func read(_ connection: NWConnection, prefix: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] chunk, _, done, error in
            guard let self, let chunk, error == nil else { connection.cancel(); return }
            let data = prefix + chunk
            guard let request = String(data: data, encoding: .utf8), data.count <= 32768 else {
                connection.cancel()
                return
            }
            if request.contains("\r\n\r\n") {
                self.serve(connection, request: request)
            } else if !done {
                self.read(connection, prefix: data)
            } else { connection.cancel() }
        }
    }

    private func serve(_ connection: NWConnection, request: String) {
        var status = "200 OK"
        var type = "video/mp4"
        var body = data
        var extra = ""
        if request.hasPrefix("PROPFIND /movies/ ") {
            status = "207 Multi-Status"
            type = "application/xml"
            body = Data(#"<multistatus xmlns="DAV:"><response><href>/movies/Pattern.mp4</href></response></multistatus>"#.utf8)
        } else if let range = request.range(of: "Range: bytes=", options: .caseInsensitive),
                  let start = Int(request[range.upperBound...].prefix(while: \.isNumber)), data.indices.contains(start) {
            status = "206 Partial Content"
            extra = "Content-Range: bytes \(start)-\(data.count - 1)/\(data.count)\r\n"
            body = data.subdata(in: start..<data.count)
        }
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n" +
                     "Accept-Ranges: bytes\r\n\(extra)Connection: close\r\n\r\n"
        let bytes = Data(header.utf8) + (request.hasPrefix("HEAD ") ? Data() : body)
        connection.send(content: bytes, completion: .contentProcessed { _ in connection.cancel() })
    }
}
