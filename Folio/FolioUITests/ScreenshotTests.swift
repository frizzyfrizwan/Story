import XCTest

/// Drives the real app through its main screens, asserting each one appears
/// and attaching a screenshot. CI exports the attachments as PNGs, and the
/// App Store listing uses them in this order.
final class ScreenshotTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    private func snapshot(_ name: String, _ app: XCUIApplication) {
        // Let animations settle before capturing.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.2))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(labelled text: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", text))
            .firstMatch
    }

    func test01Brief() {
        let app = launch(["-demo-open"])
        XCTAssertTrue(app.buttons["Read"].waitForExistence(timeout: 15))
        XCTAssertTrue(element(labelled: "Rental application · 3 pages", in: app).waitForExistence(timeout: 30))
        XCTAssertTrue(element(labelled: "Return this application", in: app).exists)
        XCTAssertTrue(app.buttons["Fill it for me"].exists)
        XCTAssertTrue(app.buttons["Ask Folio"].exists)
        snapshot("01-brief", app)
    }

    func test02FillItForMe() {
        let app = launch(["-demo-open", "fill"])
        XCTAssertTrue(app.navigationBars["Fill it for me"].waitForExistence(timeout: 20))
        XCTAssertTrue(element(labelled: "Fill ", in: app).waitForExistence(timeout: 30))
        let name = app.textFields.matching(NSPredicate(format: "value == %@", "Jane Appleseed")).firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5), "The profile name should be ready to type into the form")
        snapshot("02-fill", app)
    }

    func test03AskFolio() {
        let app = launch(["-demo-open", "ask"])
        let field = app.descendants(matching: .any).matching(identifier: "askField").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        field.typeText("Sign page 3 and black out my account number")
        app.buttons["Next"].tap()
        XCTAssertTrue(element(labelled: "Folio will", in: app).waitForExistence(timeout: 20))
        XCTAssertTrue(element(labelled: "Sign page 3", in: app).exists)
        XCTAssertTrue(element(labelled: "Black out account number", in: app).exists)
        snapshot("03-ask", app)
    }

    func test04ShareSafely() {
        let app = launch(["-demo-open", "share"])
        XCTAssertTrue(app.navigationBars["Share safely"].waitForExistence(timeout: 20))
        XCTAssertTrue(element(labelled: "Account numbers", in: app).waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["Share without fixing"].exists)
        snapshot("04-share", app)
    }

    func test05SmartRedact() {
        let app = launch(["-demo-open", "redact"])
        XCTAssertTrue(app.navigationBars["Smart Redact"].waitForExistence(timeout: 15))
        XCTAssertTrue(element(labelled: "0042-7781-3309", in: app).waitForExistence(timeout: 20))
        snapshot("05-redact", app)
    }

    func test06MarkMode() {
        let app = launch(["-demo-open"])
        XCTAssertTrue(app.buttons["Mark"].waitForExistence(timeout: 15))
        app.buttons["Mark"].tap()
        XCTAssertTrue(app.buttons["Pen"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Highlighter"].exists)
        XCTAssertTrue(app.buttons["Eraser"].exists)
        snapshot("06-mark", app)
    }

    func test07PagesBoard() {
        let app = launch(["-demo-open"])
        XCTAssertTrue(app.buttons["Pages"].waitForExistence(timeout: 15))
        app.buttons["Pages"].tap()
        XCTAssertTrue(app.navigationBars["Pages"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Add pages"].waitForExistence(timeout: 5))
        snapshot("07-pages", app)
    }

    func test08Library() {
        let app = launch(["-demo"])
        XCTAssertTrue(element(labelled: "Rental application", in: app).waitForExistence(timeout: 15))
        XCTAssertTrue(element(labelled: "Welcome to Folio", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Add document"].waitForExistence(timeout: 5))
        snapshot("08-library", app)
    }

    func test09Find() {
        let app = launch(["-demo-open"])
        XCTAssertTrue(app.buttons["Find in document"].waitForExistence(timeout: 15))
        app.buttons["Find in document"].tap()
        let field = app.textFields["Find in document"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("rent")
        let count = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '1 of '")).firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 10), "Expected a match counter after searching")
        snapshot("09-find", app)
    }

    func test10MyDetails() {
        let app = launch(["-demo"])
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 15))
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        app.buttons["My details"].tap()
        XCTAssertTrue(app.navigationBars["My details"].waitForExistence(timeout: 5))
        snapshot("10-my-details", app)
    }

    func test12Paywall() {
        let app = launch(["-demo", "-demo-paywall"])
        XCTAssertTrue(element(labelled: "Folio Pro", in: app).waitForExistence(timeout: 20))
        XCTAssertTrue(element(labelled: "$19.99", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Restore purchases"].exists)
        snapshot("12-paywall", app)
    }

    func test11TextMode() {
        let app = launch(["-demo-open"])
        XCTAssertTrue(app.buttons["Text"].waitForExistence(timeout: 15))
        app.buttons["Text"].tap()
        XCTAssertTrue(app.staticTexts["Tap a line to retype it · Tap empty space to add text"].waitForExistence(timeout: 5))
    }
}
