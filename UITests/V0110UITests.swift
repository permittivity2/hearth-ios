import XCTest

/// 0.11.0: recipient suggestions under To, Cc and Bcc. test76 runs with the made-up suite (`-HearthDemo0110`:
/// mail-recipients answers, one answer being the account's own masked address), test77 with no suite at all (the
/// device's sources only). Both need no network (CI); neither is ever run on a real phone (`-HearthResetState`).
extension HearthUITests {
    func openCompose0110(_ app: XCUIApplication) -> XCUIElement {
        let c = app.buttons["composeButton"].firstMatch
        XCTAssertTrue(c.waitForExistence(timeout: 20), describe(app))
        c.tap()
        let to = app.textFields["toField"].firstMatch
        XCTAssertTrue(to.waitForExistence(timeout: 10), describe(app))
        return to
    }

    func suggestion(_ app: XCUIApplication, _ address: String) -> XCUIElement { element(app, "suggestion-\(address.lowercased())") }

    /// A field's text, compared once it settles (never printed for a password: these are address fields).
    func waitValue(_ e: XCUIElement, _ s: String, timeout: TimeInterval = 5) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if (e.value as? String) == s { return true }; usleep(200_000) }
        return false
    }

    func erase(_ e: XCUIElement, _ n: Int) { e.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: n)) }

    func test76_recipientSuggestionsOffline() throws {
        let app = launch(reset: true, extra: ["-HearthDemoAccounts", "-HearthDemoAddressBook", "-HearthDemoSuite", "-HearthDemoPhoneContacts",
                                              "-HearthDemo0110", "-HearthDemoSentCopy"])
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: 30), describe(app))
        var to = openCompose0110(app)
        to.tap()
        to.typeText("an")
        let ann = suggestion(app, "ann@example.net")
        XCTAssertTrue(ann.waitForExistence(timeout: 10), describe(app))
        // the suite's answer comes in (150 ms after the last key)
        let annie = suggestion(app, "annie@remote.example")
        XCTAssertTrue(annie.waitForExistence(timeout: 10), "the suite's answer: " + describe(app))
        // never the account's own masked address, though the suite and the Sent copy both list it
        XCTAssertFalse(suggestion(app, "shop-7f3@annabelle.longname.example.net").exists)
        XCTAssertTrue(waitLabel(element(app, "recipientSuggestions"), contains: "suggestions"), describe(app))
        // Ann first: a starred contact the account wrote to three times
        XCTAssertLessThan(ann.frame.minY, annie.frame.minY)
        // the fields keep their places
        XCTAssertTrue(app.textFields["ccField"].exists && app.textFields["bccField"].exists)
        XCTAssertTrue(ann.label.contains("Ann Other") && ann.label.contains("ann@example.net"), ann.label)
        sleep(1)
        shot("760-suggestions-to")
        ann.tap()
        XCTAssertTrue(waitValue(to, "ann@example.net, "), "\(to.value ?? "")")
        XCTAssertTrue(waitGone(annie), describe(app))
        // a contact imported from the phone (on this phone only), taken with Return
        to.typeText("pa")
        XCTAssertTrue(suggestion(app, "pat@phone.example").waitForExistence(timeout: 10), describe(app))
        to.typeText("\n")
        XCTAssertTrue(waitValue(to, "ann@example.net, pat@phone.example, "), "\(to.value ?? "")")
        // Cc: Ann is in To already, so not again; Sam from the Sent copy
        let cc = app.textFields["ccField"].firstMatch
        cc.tap()
        cc.typeText("an")
        XCTAssertTrue(suggestion(app, "annie@remote.example").waitForExistence(timeout: 10), describe(app))
        XCTAssertFalse(suggestion(app, "ann@example.net").exists, describe(app))
        erase(cc, 2)
        XCTAssertTrue(waitGone(suggestion(app, "annie@remote.example")), describe(app))
        cc.typeText("sa")
        let sam = suggestion(app, "sam@sent.example")
        XCTAssertTrue(sam.waitForExistence(timeout: 10), describe(app))
        sleep(1)
        shot("761-suggestions-cc")
        sam.tap()
        XCTAssertTrue(waitValue(cc, "sam@sent.example, "), "\(cc.value ?? "")")
        // the phone's own contacts: not until Settings says so
        let bcc = app.textFields["bccField"].firstMatch
        bcc.tap()
        bcc.typeText("le")
        sleep(2)
        XCTAssertFalse(suggestion(app, "lee@live.example").exists, describe(app))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(waitGone(app.textFields["toField"].firstMatch), describe(app))
        tab(app, "Settings")
        let toggle = app.switches["suggestPhoneContactsToggle"].firstMatch
        for _ in 0..<8 where !(toggle.exists && toggle.isHittable) { app.swipeUp(); sleep(1) }
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), describe(app))
        XCTAssertEqual(toggle.value as? String, "0", "off unless switched on")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let on = NSPredicate(format: "value == '1'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: on, object: toggle)], timeout: 5), .completed, describe(app))
        sleep(1)
        shot("762-settings-phone-suggestions")
        tab(app, "Mail")
        to = openCompose0110(app)
        to.tap()
        to.typeText("le")
        let lee = suggestion(app, "lee@live.example")
        XCTAssertTrue(lee.waitForExistence(timeout: 10), describe(app))
        XCTAssertTrue(lee.label.contains("this phone"), lee.label)
        lee.tap()
        XCTAssertTrue(waitValue(to, "lee@live.example, "), "\(to.value ?? "")")
        app.buttons["Cancel"].firstMatch.tap()
    }

    func test77_recipientSuggestionsWithNoSuite() throws {
        let app = launch(reset: true, offline: true, extra: ["-HearthDemoAccounts", "-HearthDemoAddressBook", "-HearthDemoSentCopy", "-HearthAppearance", "dark"])
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: 30), describe(app))
        let to = openCompose0110(app)
        to.tap()
        to.typeText("an")
        // the copy of the address book and of Sent: Ann; the suite cannot be asked, so no Annie
        let ann = suggestion(app, "ann@example.net")
        XCTAssertTrue(ann.waitForExistence(timeout: 10), describe(app))
        sleep(2)
        XCTAssertFalse(suggestion(app, "annie@remote.example").exists, describe(app))
        XCTAssertFalse(suggestion(app, "shop-7f3@annabelle.longname.example.net").exists)
        shot("770-suggestions-offline-dark")
        erase(to, 2)
        to.typeText("pat")
        XCTAssertTrue(suggestion(app, "pat@phone.example").waitForExistence(timeout: 10), describe(app))
        suggestion(app, "pat@phone.example").tap()
        XCTAssertTrue(waitValue(to, "pat@phone.example, "), "\(to.value ?? "")")
        app.buttons["Cancel"].firstMatch.tap()
    }
}
