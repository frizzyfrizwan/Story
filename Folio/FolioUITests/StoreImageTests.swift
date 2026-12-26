import XCTest

/// Raw captures for the App Store images, all from one made-up application.
/// `fastlane/candidates/compose.swift` adds the captions. Skipped unless
/// asked for, because nothing here is a check of its own:
/// `TEST_RUNNER_FOLIO_STORE_IMAGES=en` or `zh`, `-dark` for a dark set, and
/// `-movie` for the two walkthroughs that are filmed from outside.
final class StoreImageTests: XCTestCase {
    private var mode = ""
    private var isChinese: Bool { mode.hasPrefix("zh") }
    private var formName: String { isChinese ? "房屋租赁申请表" : "Rental application" }

    override func setUpWithError() throws {
        continueAfterFailure = false
        mode = ProcessInfo.processInfo.environment["FOLIO_STORE_IMAGES"] ?? ""
        try XCTSkipIf(mode.isEmpty, "Only for making App Store images")
        XCUIDevice.shared.appearance = mode.hasSuffix("dark") ? .dark : .light
    }

    override func tearDown() { XCUIDevice.shared.appearance = .light }

    private func launch(_ arguments: [String], store: String = "both") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-fixture-reset", "-fixture-details", "-fixture-import", formName, "-store-scenario", store] + arguments
        app.launchArguments += isChinese
            ? ["-demo-zh", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
            : ["-AppleLanguages", "(en-US)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    private func snapshot(_ name: String, _ app: XCUIApplication, wait: TimeInterval = 1.5) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: wait))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "store-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openFill(_ app: XCUIApplication) {
        let fill = app.buttons[isChinese ? "帮我填写" : "Fill it for me"].firstMatch
        XCTAssertTrue(fill.waitForExistence(timeout: 60))
        fill.tap()
        XCTAssertTrue(app.buttons["fillApply"].waitForExistence(timeout: 60))
    }

    private func confirmSigning(_ app: XCUIApplication) {
        // "Sign in 3 places?" or, for one line, "Sign here?".
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH '?' OR label ENDSWITH '？'")).firstMatch.waitForExistence(timeout: 10))
        pause(1.5)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sign in ' OR label BEGINSWITH '在 ' OR label IN {'Sign', '签名'}"))
            .allElementsBoundByIndex.first { $0.isHittable }?.tap()
        XCTAssertTrue(app.buttons["fillApply"].waitForNonExistence(timeout: 20))
    }

    // MARK: Filmed walkthroughs

    private func pause(_ seconds: TimeInterval) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }
    private func mark(_ name: String) { print("MOVIE \(name) \(Date().timeIntervalSince1970)") }

    /// A form from another app, filled, signed, checked and ready to send.
    func testMovieForm() throws {
        try XCTSkipUnless(mode.hasSuffix("movie"), "Filmed with `simctl io recordVideo`")
        let app = launch([], store: "none")
        XCTAssertTrue(app.buttons[isChinese ? "帮我填写" : "Fill it for me"].firstMatch.waitForExistence(timeout: 60))
        pause(2)
        mark("form start")
        pause(1)
        openFill(app)
        pause(1.5)
        app.segmentedControls.buttons.element(boundBy: 1).tap()
        pause(2)
        app.buttons["fillApply"].tap()
        confirmSigning(app)
        pause(3)
        app.buttons[isChinese ? "更多" : "More"].firstMatch.tap()
        app.buttons[isChinese ? "分享或保存副本" : "Share or save a copy"].firstMatch.tap()
        XCTAssertTrue(app.buttons["makeCopy"].waitForExistence(timeout: 60))
        pause(2)
        app.buttons["makeCopy"].tap()
        XCTAssertTrue(app.buttons["shareCopy"].waitForExistence(timeout: 90))
        pause(3)
        mark("form end")
    }

    /// A photo of a printed form, read and filled on its own lines.
    func testMoviePaper() throws {
        try XCTSkipUnless(mode.hasSuffix("movie"), "Filmed with `simctl io recordVideo`")
        let app = launch(["-fixture-paper"], store: "none")
        XCTAssertTrue(app.buttons[isChinese ? "帮我填写" : "Fill it for me"].firstMatch.waitForExistence(timeout: 90))
        pause(2)
        mark("paper start")
        pause(2)
        openFill(app)
        app.segmentedControls.buttons.element(boundBy: 1).tap()
        pause(3)
        app.buttons["fillApply"].tap()
        confirmSigning(app)
        pause(5)
        mark("paper end")
    }

    // MARK: Captures

    /// 1: the same page before and after. 5: the copy that was saved.
    func testStore1FillAndSave() {
        let app = launch([])
        XCTAssertTrue(app.buttons[isChinese ? "帮我填写" : "Fill it for me"].firstMatch.waitForExistence(timeout: 60))
        snapshot("1-before", app, wait: 3)
        openFill(app)
        snapshot("1-list", app)
        app.buttons["fillApply"].tap()
        confirmSigning(app)
        // The toast has gone by then.
        snapshot("1-after", app, wait: 5)

        app.buttons[isChinese ? "更多" : "More"].firstMatch.tap()
        app.buttons[isChinese ? "分享或保存副本" : "Share or save a copy"].firstMatch.tap()
        XCTAssertTrue(app.buttons["makeCopy"].waitForExistence(timeout: 60))
        app.buttons["makeCopy"].tap()
        XCTAssertTrue(app.buttons["shareCopy"].waitForExistence(timeout: 90))
        snapshot("5-copy", app, wait: 3)

        // Saved, then opened again in Apple's own app.
        app.buttons[isChinese ? "保存到“文件”" : "Save to Files"].firstMatch.tap()
        // Apple's screen can stay in the system's language.
        let save = app.buttons.matching(NSPredicate(format: "identifier == 'DOCPicker.actionButton' OR label IN {'Save', '存储'}")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 30))
        // Folio's own screen closes once the file is really there.
        let done = app.buttons["shareCopy"], replace = app.buttons.matching(NSPredicate(format: "label IN {'Replace', '替换'}")).firstMatch
        for _ in 0..<12 where done.exists {
            if replace.exists { replace.tap() } else if save.exists, save.isHittable { save.tap() }
            if done.waitForNonExistence(timeout: 4) { break }
        }
        XCTAssertFalse(done.exists)
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.launchArguments = isChinese ? ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] : ["-AppleLanguages", "(en-US)", "-AppleLocale", "en_US"]
        files.launch()
        let saved = files.cells.matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier BEGINSWITH %@", formName, formName)).firstMatch
        let browse = files.buttons.matching(NSPredicate(format: "label IN {'Browse', '浏览'}")).firstMatch
        if browse.waitForExistence(timeout: 10), !saved.exists { browse.tap() }
        for place in ["On My i", "我的 i", "Folio"] where !saved.waitForExistence(timeout: 3) {
            let folder = files.cells.matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier BEGINSWITH %@", place, place)).firstMatch
            if folder.exists { folder.tap() }
        }
        if !saved.waitForExistence(timeout: 10) { print("TREE \(files.debugDescription)") }
        XCTAssertTrue(saved.exists)
        saved.tap()
        // iOS 27 opens it in Preview, so the whole screen is captured.
        let preview = XCUIApplication(bundleIdentifier: "com.apple.Preview")
        let banner = preview.buttons.matching(NSPredicate(format: "label IN {'Close', 'Dismiss', '关闭'} OR identifier CONTAINS[c] 'close'")).firstMatch
        if preview.wait(for: .runningForeground, timeout: 10), banner.waitForExistence(timeout: 5) { banner.tap() }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 4))
        print("PREVIEW \(preview.buttons.allElementsBoundByIndex.map { $0.label + "|" + $0.identifier })")
        let reopened = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        reopened.name = "store-5-reopened"
        reopened.lifetime = .keepAlways
        add(reopened)
        preview.terminate()
        files.terminate()
    }

    /// 2: the preview on the page, with the other party's line left alone.
    func testStore2Sign() {
        let app = launch([])
        openFill(app)
        app.segmentedControls.buttons.element(boundBy: 1).tap()
        let last = app.scrollViews.firstMatch
        for _ in 0..<(isChinese ? 2 : 3) { last.swipeUp() }
        if UIDevice.current.userInterfaceIdiom == .pad {
            // Back a little: the tenant's line sits above the landlord's.
            let from = last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            from.press(forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 170)))
        }
        snapshot("2-sign", app, wait: 2)
    }

    /// 3: what the check found, then the copy without it. Blacking out for
    /// you is part of Pro, and the image says so.
    func testStore3Check() {
        let app = launch([], store: "pro")
        XCTAssertTrue(app.buttons[isChinese ? "更多" : "More"].firstMatch.waitForExistence(timeout: 60))
        app.buttons[isChinese ? "更多" : "More"].firstMatch.tap()
        app.buttons[isChinese ? "分享或保存副本" : "Share or save a copy"].firstMatch.tap()
        XCTAssertTrue(app.buttons["makeCopy"].waitForExistence(timeout: 60))
        XCTAssertTrue(app.switches.firstMatch.waitForExistence(timeout: 20))
        for index in 0..<app.switches.count {
            let toggle = app.switches.element(boundBy: index)
            if toggle.value as? String == "0" { toggle.tap() }
            if toggle.value as? String == "0" { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        }
        XCTAssertEqual(app.switches.firstMatch.value as? String, "1")
        snapshot("3-check", app)
        app.buttons["makeCopy"].tap()
        XCTAssertTrue(app.buttons["shareCopy"].waitForExistence(timeout: 90))
        if UIDevice.current.userInterfaceIdiom == .pad {
            // The numbers are below the part an iPad sheet shows.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.475)), withVelocity: .slow, thenHoldForDuration: 0.5)
        }
        snapshot("3-copy", app, wait: 3)
    }

    /// 4: a photo of the printed form, then the blanks Folio read from it.
    func testStore4Paper() {
        let app = launch(["-fixture-paper"])
        XCTAssertTrue(app.buttons[isChinese ? "帮我填写" : "Fill it for me"].firstMatch.waitForExistence(timeout: 90))
        snapshot("4-paper", app, wait: 3)
        openFill(app)
        app.segmentedControls.buttons.element(boundBy: 1).tap()
        snapshot("4-suggestions", app, wait: 3)
    }
}
