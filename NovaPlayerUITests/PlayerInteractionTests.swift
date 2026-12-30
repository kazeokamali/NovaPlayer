import XCTest

final class PlayerInteractionTests: XCTestCase {
    @MainActor
    func testTapAfterAutoHideRestoresWorkingControls() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let samples = app.buttons["library.samples"]
        XCTAssertTrue(samples.waitForExistence(timeout: 10))
        samples.tap()
        let movie = app.buttons["MKV · 双音轨与中英字幕"]
        XCTAssertTrue(movie.waitForExistence(timeout: 4))
        movie.tap()
        let toggle = app.buttons["player.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 6))
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: toggle)
        wait(for: [hidden], timeout: 8)

        // Use actual screen coordinates, so a control hidden behind VLC cannot pass.
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 1.5))
        XCTAssertTrue(toggle.isHittable)
        XCTAssertEqual(toggle.value as? String, "正在播放")
        toggle.tap()
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '已暂停'"), object: toggle)
        wait(for: [paused], timeout: 2)
        app.buttons["player.menu"].tap()
        XCTAssertTrue(app.staticTexts["主菜单"].waitForExistence(timeout: 2))
        app.buttons["关闭菜单"].tap()
        toggle.tap()
        let playing = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '正在播放'"), object: toggle)
        wait(for: [playing], timeout: 2)
        center.tap()
        XCTAssertFalse(toggle.exists)
        center.tap()
        XCTAssertTrue(app.buttons["player.close"].waitForExistence(timeout: 1.5))
        app.buttons["player.close"].tap()
        XCTAssertTrue(samples.waitForExistence(timeout: 3))
    }
}
