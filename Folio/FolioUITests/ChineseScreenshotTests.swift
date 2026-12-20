import XCTest

/// The main screens with the interface in Simplified Chinese, found by
/// identifier so the checks don't depend on the translation. The text is
/// still waiting for a fluent reviewer.
final class ChineseScreenshotTests: XCTestCase {
    private let chinese = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + chinese
        app.launch()
        return app
    }

    private func snapshot(_ name: String, _ app: XCUIApplication) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.2))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testZh01Home() {
        let app = launch(["-demo", "-demo-zh"])
        XCTAssertTrue(app.buttons["homeFill"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["homeShare"].exists)
        XCTAssertFalse(app.staticTexts["Your documents"].exists, "The home screen is in Chinese")
        snapshot("zh-01-home", app)
    }

    func testZh02Fill() {
        let app = launch(["-demo-open", "fill", "-demo-zh"])
        XCTAssertTrue(app.buttons["fillApply"].waitForExistence(timeout: 40))
        snapshot("zh-02-fill", app)
    }

    func testZh03Share() {
        let app = launch(["-demo-open", "share", "-demo-zh"])
        XCTAssertTrue(app.buttons["makeCopy"].waitForExistence(timeout: 60))
        snapshot("zh-03-share", app)
    }

    func testZh04Paywall() {
        let app = launch(["-demo", "-demo-paywall", "-store-scenario", "both"])
        XCTAssertTrue(app.buttons["paywallBuy"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["paywallBuy"].isHittable, "Buy button on screen without scrolling")
        snapshot("zh-04-paywall", app)
    }

    func testZh05LargestTextDoesNotHideTheMainButton() {
        let app = launch(["-demo-open", "fill", "-demo-zh", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let apply = app.buttons["fillApply"]
        XCTAssertTrue(apply.waitForExistence(timeout: 40))
        XCTAssertTrue(apply.isHittable, "The final button stays reachable at the largest text size")
        snapshot("zh-05-fill-largest-text", app)
    }
}
