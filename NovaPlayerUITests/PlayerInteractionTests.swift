import XCTest

final class PlayerInteractionTests: XCTestCase {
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
