import XCTest

/// The whole job as a new person does it, on made-up forms: practice, one
/// real form for free, a cancelled share, a restart, and the next form.
final class FirstFormUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        // One long walk through the app; busy machines need the time.
        executionTimeAllowance = 600
    }

    /// The other tests open a form with the same name, and need it empty.
    override func tearDownWithError() throws {
        let app = launch(["-fixture-reset"])
        _ = app.buttons["homeFill"].waitForExistence(timeout: 20)
        app.terminate()
    }

    private func launch(_ arguments: [String], store: String = "both") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-store-scenario", store, "-task-log"]
        app.launch()
        return app
    }

    private func snapshot(_ name: String, _ app: XCUIApplication) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func text(_ part: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    /// Adds the answers, saying yes when Folio asks about signing.
    private func addAnswers(_ app: XCUIApplication) {
        let apply = app.buttons["fillApply"]
        XCTAssertTrue(apply.waitForExistence(timeout: 30))
        apply.tapWhenStill()
        let sign = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sign in '")).firstMatch
        if sign.waitForExistence(timeout: 4) { sign.tapWhenStill() }
        XCTAssertTrue(text("added", in: app).waitForExistence(timeout: 15))
    }

    private func makeCopy(_ app: XCUIApplication) {
        let share = app.buttons["Share or save a copy"]
        app.buttons["More"].tap()
        // A document that is still sliding in can swallow the first tap.
        if !share.waitForExistence(timeout: 5) { app.buttons["More"].tap() }
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        let make = app.buttons["makeCopy"]
        XCTAssertTrue(make.waitForExistence(timeout: 60))
        make.tap()
        XCTAssertTrue(app.navigationBars["Your copy"].waitForExistence(timeout: 90))
    }

    private func saveToFiles(_ app: XCUIApplication, cancel: Bool) {
        app.buttons["Save to Files"].tapWhenStill()
        // Apple shows Save only once it has read the folder.
        let save = app.buttons["Save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 90), "Apple's save screen")
        if cancel {
            // iOS 17 opens Apple's screen inside a folder, without Cancel.
            if app.buttons["Cancel"].firstMatch.exists { app.buttons["Cancel"].firstMatch.tap() } else { app.swipeDown(velocity: .fast) }
            XCTAssertTrue(app.navigationBars["Your copy"].waitForExistence(timeout: 10), "Cancelling comes back to the copy")
            return
        }
        // Apple's screen ignores Save while it is still reading the folder,
        // and asks about a name that is there from an earlier run.
        let copy = app.navigationBars["Your copy"], both = app.buttons["Keep Both"].firstMatch, replace = app.buttons["Replace"].firstMatch
        for _ in 0..<12 where copy.exists {
            if both.exists { both.tap() } else if replace.exists { replace.tap() } else if save.exists, save.isHittable { save.tap() }
            if copy.waitForNonExistence(timeout: 4) { break }
        }
        XCTAssertFalse(copy.exists)
    }

    func testAFirstFormIsFreeAndTheNextOneOffersPro() {
        // A new install: no paywall, and the offer is on the first screen.
        var app = launch(["-fixture-reset"])
        XCTAssertTrue(app.buttons["homeFill"].waitForExistence(timeout: 20))
        XCTAssertTrue(text("Your first form is free", in: app).exists)
        XCTAssertFalse(app.buttons["paywallBuy"].exists)
        snapshot("20-new-home", app)

        // The practice form, start to finish.
        app.buttons["homeSample"].tap()
        XCTAssertTrue(app.buttons["Fill it for me"].waitForExistence(timeout: 30))
        app.buttons["Fill it for me"].tapWhenStill()
        XCTAssertTrue(app.buttons["fillApply"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.staticTexts["fillOffer"].exists, "Practice is separate from the free form")
        addAnswers(app)
        makeCopy(app)
        saveToFiles(app, cancel: false)
        app.terminate()

        // A real form arrives from another app and opens straight away.
        app = launch(["-fixture-details", "-fixture-import", "Rental application"])
        XCTAssertTrue(text("Rental application", in: app).waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Fill it for me"].waitForExistence(timeout: 30))
        app.buttons["Fill it for me"].tapWhenStill()
        XCTAssertTrue(app.staticTexts["fillOffer"].waitForExistence(timeout: 30))
        XCTAssertEqual(app.staticTexts["fillOffer"].label, "Your first form is free. No trial or payment details.")
        XCTAssertFalse(text("PRO", in: app).exists)
        let name = app.textFields.matching(NSPredicate(format: "value == %@", "Jane Appleseed")).firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(" Reyes")
        snapshot("21-first-form", app)
        addAnswers(app)
        snapshot("22-first-form-filled", app)

        // Changing their mind about saving costs nothing.
        makeCopy(app)
        snapshot("23-first-copy", app)
        saveToFiles(app, cancel: true)
        app.terminate()

        // Folio is opened again: the answers are there and it is still free.
        app = launch([])
        XCTAssertTrue(text("Your first form is free", in: app).waitForExistence(timeout: 20))
        XCTAssertFalse(text("Not finished", in: app).exists, "Only other people's lines are left, so nothing asks to be continued")
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Rental application'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Rename Rental application"].waitForExistence(timeout: 20))
        makeCopy(app)
        saveToFiles(app, cancel: false)
        app.terminate()

        // The next real form: everything is shown, and Pro is offered.
        app = launch(["-fixture-import", "Lease renewal"])
        XCTAssertTrue(app.buttons["Fill it for me"].waitForExistence(timeout: 40))
        app.buttons["Fill it for me"].tapWhenStill()
        XCTAssertTrue(app.buttons["fillApply"].waitForExistence(timeout: 30))
        app.buttons["fillApply"].tapWhenStill()
        XCTAssertTrue(app.buttons["paywallBuy"].waitForExistence(timeout: 15))
        XCTAssertTrue(text("Fill your next form", in: app).exists)
        XCTAssertTrue(text("answers are ready for this form", in: app).exists)
        XCTAssertTrue(app.buttons["Start 7 days free"].exists || text("Start 7 days free", in: app).exists)
        XCTAssertTrue(text("then $19.99 a year", in: app).exists, "The full price is next to the button")
        snapshot("24-second-form-paywall", app)

        // No thanks: the answers are still listed, and the page can be typed on.
        app.buttons["paywallContinueFree"].tap()
        XCTAssertTrue(app.buttons["fillApply"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].firstMatch.tap()
        app.buttons["Text"].tap()
        XCTAssertTrue(text("Tap a line to retype it", in: app).waitForExistence(timeout: 10))
        app.buttons["Read"].tap()

        // Yes please: back to the answers, and signing is asked about first.
        app.buttons["Fill it for me"].tapWhenStill()
        XCTAssertTrue(app.buttons["fillApply"].waitForExistence(timeout: 30))
        app.buttons["fillApply"].tapWhenStill()
        XCTAssertTrue(app.buttons["paywallBuy"].waitForExistence(timeout: 15))
        app.buttons["paywallBuy"].tapWhenStill()
        let sign = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sign in '")).firstMatch
        XCTAssertTrue(sign.waitForExistence(timeout: 15), "Buying never signs by itself")
        snapshot("25-bought-and-asked", app)
        sign.tapWhenStill()
        XCTAssertTrue(text("added", in: app).waitForExistence(timeout: 15))
    }

    /// A photo of a form with a single line to sign. One place is asked
    /// about like several, and saying no adds nothing.
    func testOneSignatureIsAskedAboutToo() {
        let app = launch(["-fixture-reset", "-fixture-details", "-fixture-import", "Rental application", "-fixture-paper"])
        XCTAssertTrue(app.buttons["Fill it for me"].waitForExistence(timeout: 60))
        app.buttons["Fill it for me"].tapWhenStill()
        let apply = app.buttons["fillApply"], question = app.staticTexts["Sign here?"].firstMatch
        XCTAssertTrue(apply.waitForExistence(timeout: 60))
        apply.tapWhenStill()
        XCTAssertTrue(question.waitForExistence(timeout: 10), "Folio never signs without asking")
        snapshot("27-one-signature", app)
        // Newer systems show the question beside the button, without Cancel.
        let cancel = app.buttons.matching(identifier: "Cancel").allElementsBoundByIndex.last { $0.isHittable && $0.frame.minY > app.frame.midY }
        if let cancel {
            cancel.tap()
        } else {
            // Beside the question, wherever this system puts it.
            let box = app.popovers.firstMatch.exists ? app.popovers.firstMatch.frame : question.frame.insetBy(dx: -60, dy: -120)
            XCTAssertLessThan(abs(box.maxY - apply.frame.minY), 60, "The question is at the button that was tapped")
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: box.minY - 60)).tap()
        }
        XCTAssertTrue(question.waitForNonExistence(timeout: 10))
        XCTAssertTrue(apply.waitForExistence(timeout: 5), "Still on the answers, with nothing added")
        apply.tapWhenStill()
        XCTAssertTrue(question.waitForExistence(timeout: 10))
        app.buttons.matching(NSPredicate(format: "label == 'Sign'")).allElementsBoundByIndex.first { $0.isHittable }?.tapWhenStill()
        XCTAssertTrue(text("added", in: app).waitForExistence(timeout: 15))
    }

    /// The wrong form first: the offer moves to another one once, the first
    /// keeps its answers, and a third form says how to free the offer up.
    func testTheFreeFormCanMoveOnceAndThenSaysWhatToDo() {
        var app = launch(["-fixture-reset", "-fixture-details", "-fixture-import", "Rental application"])
        XCTAssertTrue(app.buttons["Fill it for me"].waitForExistence(timeout: 40))
        app.buttons["Fill it for me"].tapWhenStill()
        addAnswers(app)
        // The answers are on disk a moment later.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 4))
        app.terminate()

        app = launch(["-fixture-import", "Lease renewal"])
        XCTAssertTrue(app.buttons["Fill it for me"].waitForExistence(timeout: 40))
        app.buttons["Fill it for me"].tapWhenStill()
        XCTAssertTrue(app.staticTexts["fillOffer"].waitForExistence(timeout: 30))
        XCTAssertEqual(app.staticTexts["fillOffer"].label, "Your free form was started on “Rental application”.")
        app.buttons["fillApply"].tapWhenStill()
        let move = app.buttons["Use it here"].firstMatch
        XCTAssertTrue(move.waitForExistence(timeout: 10))
        snapshot("28-move-the-free-form", app)
        move.tapWhenStill()
        let sign = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sign in '")).firstMatch
        XCTAssertTrue(sign.waitForExistence(timeout: 10), "Moving the offer doesn't skip the question about signing")
        sign.tapWhenStill()
        XCTAssertTrue(text("added", in: app).waitForExistence(timeout: 15))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 4))
        app.terminate()

        app = launch([])
        XCTAssertTrue(app.buttons["homeFill"].waitForExistence(timeout: 20))
        XCTAssertFalse(text("Your first form is free", in: app).exists, "Home doesn't promise what the next form can't have")
        XCTAssertTrue(text("Rental application", in: app).exists)
        app.terminate()

        app = launch(["-fixture-import", "Parking permit"])
        XCTAssertTrue(app.buttons["Fill it for me"].waitForExistence(timeout: 40))
        app.buttons["Fill it for me"].tapWhenStill()
        XCTAssertTrue(app.staticTexts["fillOffer"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["fillOffer"].label.contains("Restore the original of one"))
        snapshot("29-free-form-on-two", app)
        app.buttons["fillApply"].tapWhenStill()
        XCTAssertTrue(app.buttons["paywallBuy"].waitForExistence(timeout: 15))
    }

    /// Someone with nothing saved: the form can be typed in directly.
    func testAFormCanBeFilledWithoutSavingAnyDetails() {
        let app = launch(["-fixture-reset", "-fixture-import", "Rental application"])
        XCTAssertTrue(app.buttons["Fill it for me"].waitForExistence(timeout: 40))
        app.buttons["Fill it for me"].tapWhenStill()
        XCTAssertTrue(app.staticTexts["fillOffer"].waitForExistence(timeout: 30))
        snapshot("26-no-details-yet", app)
    }
}

extension XCUIElement {
    /// One tap, once the element has stopped moving. iOS ignores a tap on a
    /// bar or a question that is still sliding in, and a slow machine takes
    /// seconds over that.
    func tapWhenStill(timeout: TimeInterval = 15) {
        let end = Date(timeIntervalSinceNow: timeout)
        var last = CGRect.null
        while Date() < end {
            let now = exists ? frame : .null
            if !now.isNull, now == last, isHittable { break }
            last = now
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
        }
        tap()
    }
}
