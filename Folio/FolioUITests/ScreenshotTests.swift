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
        XCTAssertTrue(app.buttons["Fill it for me"].waitForExistence(timeout: 10), "One line with the next step")
        XCTAssertFalse(element(labelled: "Add to Calendar", in: app).exists, "The details stay folded away until asked for")
        XCTAssertTrue(app.buttons["Ask Folio"].exists)
        snapshot("01-brief", app)
    }

    func test02FillItForMe() {
        let app = launch(["-demo-open", "fill"])
        XCTAssertTrue(app.navigationBars["Fill it for me"].waitForExistence(timeout: 20))
        XCTAssertTrue(element(labelled: "answers", in: app).waitForExistence(timeout: 30))
        let name = app.textFields.matching(NSPredicate(format: "value == %@", "Jane Appleseed")).firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5), "The profile name should be ready to type into the form")
        snapshot("02-fill", app)

        // Further down: the landlord's line, marked and left unticked.
        let landlord = element(labelled: "For landlord", in: app)
        for _ in 0..<8 where !landlord.exists { app.swipeUp() }
        XCTAssertTrue(landlord.exists, "The landlord's line is marked as someone else's")
        snapshot("02b-fill-landlord", app)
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

    func test04ShareReview() {
        let app = launch(["-demo-open", "share"])
        XCTAssertTrue(app.navigationBars["Share or save a copy"].waitForExistence(timeout: 20))
        XCTAssertTrue(element(labelled: "0042-7781-3309", in: app).waitForExistence(timeout: 60))
        XCTAssertTrue(element(labelled: "can miss things", in: app).exists, "The honest caveat is on screen next to the button, on every phone")
        XCTAssertEqual(app.switches.firstMatch.value as? String, "0", "Nothing is blacked out until the person chooses it")
        snapshot("04-share", app)

        app.switches.firstMatch.tap()
        app.buttons["makeCopy"].tap()
        XCTAssertTrue(app.navigationBars["Your copy"].waitForExistence(timeout: 90))
        XCTAssertTrue(element(labelled: "exactly what you'll send", in: app).exists)
        XCTAssertTrue(app.buttons["shareCopy"].exists)
        snapshot("04b-share-copy", app)
    }

    func test05SmartRedact() {
        let app = launch(["-demo-open", "redact"])
        XCTAssertTrue(app.navigationBars["Black out private text"].waitForExistence(timeout: 15))
        XCTAssertTrue(element(labelled: "0042-7781-3309", in: app).waitForExistence(timeout: 30))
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
        for tile in ["homeFill", "homeScan", "homeEdit", "homeShare"] {
            XCTAssertTrue(app.buttons[tile].exists, "\(tile) is on the home screen")
        }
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
        // On a slow machine the Settings sheet can still be settling when the
        // first tap lands. Tap once more if the screen didn't open.
        let row = app.buttons["My details"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        if !app.navigationBars["My details"].waitForExistence(timeout: 15), row.exists, row.isHittable {
            row.tap()
        }
        XCTAssertTrue(app.navigationBars["My details"].waitForExistence(timeout: 15))
        snapshot("10-my-details", app)
    }

    func test12Paywall() {
        let app = launch(["-demo", "-demo-paywall", "-store-scenario", "both"])
        XCTAssertTrue(element(labelled: "Folio Pro", in: app).waitForExistence(timeout: 20))
        XCTAssertTrue(element(labelled: "$19.99", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(element(labelled: "$29.99", in: app).exists)
        XCTAssertTrue(app.buttons["paywallBuy"].isHittable, "The buy button is on screen without scrolling")
        XCTAssertTrue(app.buttons["Restore purchases"].exists)
        XCTAssertFalse(element(labelled: "Most popular", in: app).exists)
        snapshot("12-paywall", app)
    }

    func test13PaywallWhenNothingIsForSale() {
        let app = launch(["-demo", "-demo-paywall", "-store-scenario", "none"])
        XCTAssertTrue(app.buttons["paywallRetry"].waitForExistence(timeout: 30), "A way to try again, not an endless spinner")
        XCTAssertFalse(app.buttons["paywallBuy"].exists, "Nothing can be bought, so nothing pretends to be")
        XCTAssertTrue(app.buttons["paywallContinueFree"].exists)
        XCTAssertFalse(element(labelled: "$", in: app).exists, "No price for a plan that isn't on sale")
        snapshot("13-paywall-unavailable", app)
    }

    func test14PracticeFormIsFreeFromStartToFinish() {
        let app = launch(["-demo", "-store-scenario", "none"])
        let sample = app.buttons["homeSample"]
        if sample.waitForExistence(timeout: 15) {
            sample.tap()
        } else {
            // Made earlier on this simulator. The Chinese one may be there too.
            element(labelled: "Sample rental application", in: app).tap()
        }
        XCTAssertTrue(app.buttons["Fill it for me"].waitForExistence(timeout: 30))
        app.buttons["Fill it for me"].tap()
        let apply = app.buttons["fillApply"]
        XCTAssertTrue(apply.waitForExistence(timeout: 30))
        XCTAssertFalse(element(labelled: "PRO", in: app).exists, "No Pro badge on the practice form")
        apply.tap()
        // Several signatures: Folio lists them and asks first.
        let sign = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sign in '")).firstMatch
        XCTAssertTrue(sign.waitForExistence(timeout: 5), "Folio asks before signing in more than one place")
        sign.tap()
        // The confirmation is a toast that fades, so look for it first.
        let done = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'answers added' OR label CONTAINS 'answer added'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 10), "Folio says how many answers it added")
        snapshot("14-practice-filled", app)
        XCTAssertFalse(app.navigationBars["Folio Pro"].exists, "No paywall on the practice form")
        XCTAssertFalse(element(labelled: "14 blanks", in: app).exists, "The brief counts what's left")
    }

    func test15ChinesePracticeForm() {
        let app = launch(["-demo-open", "fill", "-demo-zh", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"])
        XCTAssertTrue(app.buttons["fillApply"].waitForExistence(timeout: 40))
        let name = app.textFields.matching(NSPredicate(format: "value == %@", "张三")).firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10), "Chinese labels such as 姓名 are found and filled")
        snapshot("15-chinese-fill", app)
    }

    func test11TextMode() {
        let app = launch(["-demo-open"])
        XCTAssertTrue(app.buttons["Text"].waitForExistence(timeout: 15))
        app.buttons["Text"].tap()
        XCTAssertTrue(app.staticTexts["Tap a line to retype it · Tap empty space to add text"].waitForExistence(timeout: 5))
    }
}
