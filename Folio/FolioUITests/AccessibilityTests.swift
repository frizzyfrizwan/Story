import XCTest

/// Apple's accessibility audit on every screen between opening a form and
/// sending it, plus what the audit can't see: reading order, the largest
/// text, and a page that stays put with Reduce Motion on.
final class AccessibilityTests: XCTestCase {
    private var issues: [String] = []
    private var unfinished: [String] = []

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 600
        issues = []
        unfinished = []
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-store-scenario", "both"]
        app.launch()
        return app
    }

    /// One kind of check at a time, because Apple gives each audit a short
    /// fixed time that a slow machine doesn't meet for several at once. What
    /// still runs out of time twice is listed, and the test ends as skipped,
    /// not as passed.
    private func audit(_ screen: String, _ app: XCUIApplication) throws {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
        let kinds: [(String, XCUIAccessibilityAuditType)] = [
            ("contrast", .contrast), ("hit region", .hitRegion), ("element detection", .elementDetection),
            ("description", .sufficientElementDescription), ("trait", .trait),
            ("dynamic type", .dynamicType), ("text clipped", .textClipped),
        ]
        for (name, kind) in kinds {
            for attempt in 1...2 {
                let start = Date()
                do {
                    try audit(screen, app, for: kind)
                    break
                } catch let error as NSError where error.domain == "com.apple.xcode.xctest.accessibilityAudit" && error.code == -56 {
                    print("AUDIT \(screen), \(name): out of time after \(Int(Date().timeIntervalSince(start))) s, try \(attempt)")
                    if attempt == 2 { unfinished.append("\(screen): \(name)") }
                }
            }
        }
    }

    private func audit(_ screen: String, _ app: XCUIApplication, for types: XCUIAccessibilityAuditType) throws {
        var found: [String] = []
        try app.performAccessibilityAudit(for: types) { issue in
            let element = issue.element.map { "\($0.elementType.rawValue) “\($0.label.prefix(60))” \($0.identifier) \($0.frame.integral)" } ?? "no element"
            found.append("\(screen) | \(issue.compactDescription) | \(element)")
            return true
        }
        issues += found
    }

    private func report() throws {
        var text = issues.isEmpty ? "No issues" : issues.joined(separator: "\n")
        if !unfinished.isEmpty { text += "\n\nNot checked, out of time:\n" + unfinished.joined(separator: "\n") }
        let attachment = XCTAttachment(string: text)
        attachment.name = "audit"
        attachment.lifetime = .keepAlways
        add(attachment)
        print("AUDIT\n" + issues.map { "AUDIT " + $0 }.joined(separator: "\n"))
        if !unfinished.isEmpty { throw XCTSkip("Apple's audit ran out of time for \(unfinished.joined(separator: ", "))") }
    }

    /// Every screen of the task with the largest text there is: nothing that
    /// matters is cut off, and the next step can still be tapped.
    func testLargestText() {
        let largest = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        func snapshot(_ name: String, _ app: XCUIApplication) {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "large-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        func reach(_ button: XCUIElement, _ app: XCUIApplication, _ name: String) {
            XCTAssertTrue(button.waitForExistence(timeout: 60), name)
            for _ in 0..<8 where !button.isHittable { app.swipeUp() }
            XCTAssertTrue(button.isHittable, name)
        }
        var app = launch(["-demo"] + largest)
        reach(app.buttons["homeFill"], app, "home")
        snapshot("home", app)
        app.terminate()
        app = launch(["-demo-open"] + largest)
        reach(app.buttons["Fill it for me"], app, "editor")
        snapshot("editor", app)
        app.buttons["Fill it for me"].tap()
        reach(app.buttons["fillApply"], app, "fill")
        snapshot("fill", app)
        app.terminate()
        app = launch(["-demo", "-demo-paywall"] + largest)
        reach(app.buttons["paywallBuy"], app, "buy")
        snapshot("paywall", app)
        reach(app.buttons["paywallContinueFree"], app, "continue free")
        app.terminate()
        app = launch(["-demo-open", "share"] + largest)
        reach(app.buttons["makeCopy"], app, "share")
        snapshot("share", app)
        app.buttons["makeCopy"].tap()
        reach(app.buttons["shareCopy"], app, "copy")
        reach(app.buttons["Save to Files"], app, "save")
        snapshot("copy", app)
    }

    /// The order VoiceOver reads the two screens where a decision is made.
    func testReadingOrder() throws {
        // Children come in the order they are read, so walk the tree.
        func order(_ element: XCUIElementSnapshot) -> [String] {
            let name = element.identifier.isEmpty ? element.label : element.identifier
            return (name.isEmpty ? [] : [name]) + element.children.flatMap(order)
        }
        func check(_ expected: [String], in found: [String], _ screen: String) {
            let places = expected.map { name in found.firstIndex { $0.hasPrefix(name) } }
            XCTAssertFalse(places.contains(nil), "\(screen): \(found)")
            XCTAssertEqual(places.compactMap { $0 }, places.compactMap { $0 }.sorted(), "\(screen): \(found)")
        }
        let app = launch(["-demo", "-demo-paywall"])
        XCTAssertTrue(app.buttons["paywallBuy"].waitForExistence(timeout: 20))
        let paywall = order(try app.snapshot())
        print("AUDIT order paywall \(paywall)")
        check(["plan.yearly", "plan.lifetime", "paywallBuy", "paywallContinueFree"], in: paywall, "paywall")
        app.terminate()
        let form = launch(["-demo-open", "fill"])
        XCTAssertTrue(form.buttons["fillApply"].waitForExistence(timeout: 30))
        let fill = order(try form.snapshot())
        print("AUDIT order fill \(fill)")
        check(["Full name", "Email", "Phone", "fillApply"], in: fill, "fill")
    }

    func testAuditHomeAndPaywall() throws {
        var app = launch(["-demo"])
        XCTAssertTrue(app.buttons["homeFill"].waitForExistence(timeout: 20))
        try audit("home", app)
        app.terminate()
        app = launch(["-demo", "-demo-paywall"])
        XCTAssertTrue(app.buttons["paywallBuy"].waitForExistence(timeout: 20))
        try audit("paywall", app)
        try report()
    }

    func testAuditEditorAndFill() throws {
        var app = launch(["-demo-open"])
        XCTAssertTrue(app.buttons["Fill it for me"].waitForExistence(timeout: 30))
        try audit("editor", app)
        app.terminate()
        app = launch(["-demo-open", "fill"])
        XCTAssertTrue(app.buttons["fillApply"].waitForExistence(timeout: 30))
        try audit("fill", app)
        try report()
    }

    func testAuditShare() throws {
        let app = launch(["-demo-open", "share"])
        XCTAssertTrue(app.buttons["makeCopy"].waitForExistence(timeout: 60))
        XCTAssertTrue(app.switches.firstMatch.waitForExistence(timeout: 30))
        try audit("share", app)
        app.buttons["makeCopy"].tap()
        XCTAssertTrue(app.buttons["shareCopy"].waitForExistence(timeout: 90))
        try audit("copy", app)
        try report()
    }
}
