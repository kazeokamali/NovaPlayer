import XCTest
import UIKit

final class PlayerInteractionTests: XCTestCase {
    // Check pixels from the visible player, not a separately decoded screenshot.
    // The test clip has large saturated bars; a black surface with controls fails.
    @MainActor
    private func showsColorBars(_ app: XCUIApplication) -> Bool {
        guard let image = app.screenshot().image.cgImage,
              let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        var saturated = 0
        for p in stride(from: 0, to: 64 * 256, by: 4) {
            let r = Int(data[p]), g = Int(data[p + 1]), b = Int(data[p + 2])
            if max(r, g, b) - min(r, g, b) > 90 { saturated += 1 }
        }
        return saturated > 200
    }

    @MainActor
    func testVideoSurfaceAndMenuOrder() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments.append("-NovaPlaybackUITest")
        app.launch()
        let toggle = app.buttons["player.toggle"]
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '正在播放'"), object: toggle)], timeout: 8)
        defer { XCUIDevice.shared.orientation = .portrait }
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let limit = Date().addingTimeInterval(5)
            var visible = false
            repeat {
                let frame = app.frame
                visible = (frame.width > frame.height) == orientation.isLandscape && showsColorBars(app)
            } while !visible && Date() < limit
            XCTAssertTrue(visible, "Missing test picture after rotation: \(orientation.rawValue)")
        }
        if !toggle.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        toggle.tap()
        app.buttons["player.menu"].tap()
        let items = ["menu.视频", "menu.声音", "menu.字幕", "menu.播放", "menu.decoder"].map { app.buttons[$0] }
        XCTAssertTrue(items[0].waitForExistence(timeout: 5))
        for (a, b) in zip(items, items.dropFirst()) {
            XCTAssertTrue(a.isHittable)
            XCTAssertLessThan(a.frame.midY, b.frame.midY)
        }
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH '媒体信息'")).allElementsBoundByIndex.contains {
            $0.identifier != "player.info"
        })
        items[0].tap()
        XCTAssertTrue(app.buttons["player.decoder"].waitForExistence(timeout: 4))
        app.buttons["关闭菜单"].tap()
        app.buttons["player.info"].tap()
        XCTAssertTrue(app.staticTexts["媒体信息"].waitForExistence(timeout: 4))
    }

    @MainActor
    func testDecoderPanelCanReloadPausedFilm() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments.append("-NovaPlaybackUITest")
        app.launch()
        let toggle = app.buttons["player.toggle"]
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '正在播放'"), object: toggle)], timeout: 8)
        toggle.tap()
        app.buttons["player.menu"].tap()
        let decoder = app.buttons["menu.decoder"]
        XCTAssertTrue(decoder.waitForExistence(timeout: 5))
        decoder.tap()
        let save = app.buttons["decoder.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND value == '已暂停'"), object: toggle)
        wait(for: [paused], timeout: 10)
        XCTAssertFalse(save.exists)
        app.buttons["player.close"].tap()
    }

    @MainActor
    func testUSBTransferOpensLocalVideos() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let transfer = app.buttons["library.transfer"]
        XCTAssertTrue(transfer.waitForExistence(timeout: 6))
        transfer.tap()
        XCTAssertTrue(app.buttons["transfer.wifi"].waitForExistence(timeout: 5))
        app.buttons["transfer.usb"].tap()
        let open = app.buttons["transfer.usb.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["重新开启"].exists)
        open.tap()
        let refresh = app.buttons["library.refresh"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 6))
        refresh.tap()
        let title = app.staticTexts["library.folder.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "本机视频")
    }

    @MainActor
    func testTapAfterAutoHideRestoresWorkingControls() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments.append("-NovaPlaybackUITest")
        app.launch()
        let toggle = app.buttons["player.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 6))
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: toggle)
        wait(for: [hidden], timeout: 12)

        // Use actual screen coordinates, so a control hidden behind VLC cannot pass.
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.tap()
        toggle.tap()
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '已暂停'"), object: toggle)
        wait(for: [paused], timeout: 5)
        app.buttons["player.menu"].tap()
        XCTAssertTrue(app.staticTexts["主菜单"].waitForExistence(timeout: 5))
        app.buttons["关闭菜单"].tap()
        center.tap()
        XCTAssertFalse(toggle.exists)
        center.tap()
        XCTAssertTrue(app.buttons["player.close"].waitForExistence(timeout: 4))
        app.buttons["player.close"].tap()
        XCTAssertTrue(app.buttons["library.transfer"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["播放测试片"].exists)
        XCTAssertFalse(app.buttons["library.samples"].exists)
    }
}
