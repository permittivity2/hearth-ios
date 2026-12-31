import XCTest

/// 0.11.0/0.12.0: recipient suggestions under To, Cc and Bcc -- all of them the suite's (mail-recipients, or
/// contacts-list and the copy of Sent) -- and the phone's contacts imported into the Hearth address book. test76 and
/// test78/79 run with the made-up suite (`-HearthDemo0110`), test77 with no suite at all. None needs the network (CI);
/// none is ever run on a real phone (`-HearthResetState`).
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

    /// A field's text, compared once it settles (address fields only).
    func waitValue(_ e: XCUIElement, _ s: String, timeout: TimeInterval = 5) -> Bool {
        let end = Date().addingTimeInterval(w(timeout))
        while Date() < end { if (e.value as? String) == s { return true }; usleep(200_000) }
        return false
    }

    func erase(_ e: XCUIElement, _ n: Int) { e.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: n)) }

    func demo0110(_ extra: [String] = []) -> XCUIApplication {
        let app = launch(reset: true, extra: ["-HearthDemoAccounts", "-HearthDemoAddressBook", "-HearthDemoSuite", "-HearthDemoPhoneContacts",
                                              "-HearthDemo0110", "-HearthDemoSentCopy"] + extra)
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: 30), describe(app))
        return app
    }

    /// Types `q` into a new message's To and answers whether `address` is suggested, then cancels the message.
    func suggested(_ app: XCUIApplication, _ q: String, _ address: String, wait: TimeInterval = 10) -> Bool {
        let to = openCompose0110(app)
        to.tap()
        to.typeText(q)
        let found = suggestion(app, address).waitForExistence(timeout: wait)
        if found { sleep(1); shot("78x-suggested-\(q)") }
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(waitGone(app.textFields["toField"].firstMatch), describe(app))
        return found
    }

    func test76_recipientSuggestionsOffline() throws {
        let app = demo0110()
        let to = openCompose0110(app)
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
        // Ann first: a favorite the account wrote to three times
        XCTAssertLessThan(ann.frame.minY, annie.frame.minY)
        // the fields keep their places
        XCTAssertTrue(app.textFields["ccField"].exists && app.textFields["bccField"].exists)
        XCTAssertTrue(ann.label.contains("Ann Other") && ann.label.contains("ann@example.net"), ann.label)
        sleep(1)
        shot("760-suggestions-to")
        ann.tap()
        XCTAssertTrue(waitValue(to, "ann@example.net, "), "\(to.value ?? "")")
        XCTAssertTrue(waitGone(annie), describe(app))
        // a card of the suite's address book, taken with Return
        to.typeText("bob")
        XCTAssertTrue(suggestion(app, "bob@example.net").waitForExistence(timeout: 10), describe(app))
        to.typeText("\n")
        XCTAssertTrue(waitValue(to, "ann@example.net, bob@example.net, "), "\(to.value ?? "")")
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
        // nothing from the phone's own contacts until they are imported into Hearth (test78)
        let bcc = app.textFields["bccField"].firstMatch
        bcc.tap()
        bcc.typeText("le")
        sleep(2)
        XCTAssertFalse(suggestion(app, "lee@live.example").exists, describe(app))
        app.buttons["Cancel"].firstMatch.tap()
    }

    func test77_recipientSuggestionsWithNoSuite() throws {
        let app = launch(reset: true, offline: true, extra: ["-HearthDemoAccounts", "-HearthDemoAddressBook", "-HearthDemoSentCopy", "-HearthAppearance", "dark"])
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: 30), describe(app))
        let to = openCompose0110(app)
        to.tap()
        to.typeText("an")
        // the copies of the address book and of Sent: Ann; the suite cannot be asked, so no Annie
        let ann = suggestion(app, "ann@example.net")
        XCTAssertTrue(ann.waitForExistence(timeout: 10), describe(app))
        sleep(2)
        XCTAssertFalse(suggestion(app, "annie@remote.example").exists, describe(app))
        XCTAssertFalse(suggestion(app, "shop-7f3@annabelle.longname.example.net").exists)
        shot("770-suggestions-offline-dark")
        erase(to, 2)
        to.typeText("sam")
        XCTAssertTrue(suggestion(app, "sam@sent.example").waitForExistence(timeout: 10), describe(app))
        suggestion(app, "sam@sent.example").tap()
        XCTAssertTrue(waitValue(to, "sam@sent.example, "), "\(to.value ?? "")")
        app.buttons["Cancel"].firstMatch.tap()
    }

    func openPhoneImport(_ app: XCUIApplication) {
        tab(app, "Contacts")
        XCTAssertTrue(element(app, "contactsList").waitForExistence(timeout: 15), describe(app))
        app.buttons["contactsFilterMenu"].firstMatch.tap()
        let item = menuItem(app, "phoneImportMenu", "Import my phone's contacts into Hearth")
        XCTAssertTrue(item.waitForExistence(timeout: 5), describe(app))
        item.tap()
        let promise = element(app, "phoneImportPromise")
        XCTAssertTrue(promise.waitForExistence(timeout: 10), describe(app))
        XCTAssertEqual(promise.label, "These contacts will be stored on your Hearth server in your address book.")
    }

    func switchValue(_ e: XCUIElement) -> String { e.value as? String ?? "" }

    func test78_phoneImportIntoHearthOffline() throws {
        let app = demo0110()
        // the phone's contacts are not suggested before the import
        XCTAssertFalse(suggested(app, "lee", "lee@live.example", wait: 4), describe(app))
        openPhoneImport(app)
        shot("780-import-intro")
        app.buttons["phoneImportStart"].firstMatch.tap()
        // the accounts: every one chosen, photos off
        let icloud = app.switches["container-iCloud"].firstMatch, google = app.switches["container-Google"].firstMatch
        XCTAssertTrue(icloud.waitForExistence(timeout: 10), describe(app))
        XCTAssertEqual(switchValue(icloud), "1"); XCTAssertEqual(switchValue(google), "1")
        XCTAssertEqual(switchValue(app.switches["phoneImportPhotos"].firstMatch), "0")
        google.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: google)], timeout: 5), .completed)
        sleep(1)
        shot("781-import-accounts")
        app.buttons["phoneImportNext"].firstMatch.tap()
        // the preview: all ticked; one unticked
        XCTAssertTrue(waitLabel(element(app, "phoneImportCount"), contains: "2 of 2 contacts selected"), describe(app))
        XCTAssertTrue(waitLabel(element(app, "phoneImportPlan"), contains: "2 new"), describe(app))
        element(app, "pick-Pat Phoneonly").tap()
        XCTAssertTrue(waitLabel(element(app, "phoneImportCount"), contains: "1 of 2 contacts selected"), describe(app))
        sleep(1)
        shot("782-import-preview")
        app.buttons["phoneImportUpload"].firstMatch.tap()
        XCTAssertTrue(waitLabel(element(app, "phoneImportResult"), contains: "1 added", timeout: 20), describe(app))
        shot("783-import-done")
        app.buttons["phoneImportDone"].firstMatch.tap()
        // now the address book's: Lee is suggested, Pat (left out) is not
        tab(app, "Mail")
        XCTAssertTrue(suggested(app, "lee", "lee@live.example"), describe(app))
        XCTAssertFalse(suggested(app, "pat", "pat@phone.example", wait: 4), describe(app))
        // again, every account: Lee is there as it was, the two others new
        openPhoneImport(app)
        app.buttons["phoneImportStart"].firstMatch.tap()
        XCTAssertTrue(app.buttons["phoneImportNext"].firstMatch.waitForExistence(timeout: 10), describe(app))
        app.buttons["phoneImportNext"].firstMatch.tap()
        XCTAssertTrue(waitLabel(element(app, "phoneImportPlan"), contains: "2 new, 0 changed since the last import, 1 already in Hearth"), describe(app))
        app.buttons["phoneImportUpload"].firstMatch.tap()
        XCTAssertTrue(waitLabel(element(app, "phoneImportResult"), contains: "2 added, 0 updated, 1 already in Hearth", timeout: 20), describe(app))
        app.buttons["phoneImportDone"].firstMatch.tap()
        tab(app, "Mail")
        XCTAssertTrue(suggested(app, "gil", "gil@google.example"), describe(app))
    }

    func test79_leftOnPhoneOfferedOnceOffline() throws {
        let app = demo0110(["-HearthDemoLeftOnPhone"])
        tab(app, "Contacts")
        let review = app.alerts.buttons["Review and upload"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 15), describe(app))
        sleep(1)
        shot("790-left-on-phone-offer")
        review.tap()
        // the preview comes first: nothing goes before Upload
        XCTAssertTrue(waitLabel(element(app, "phoneImportCount"), contains: "2 of 2 contacts selected"), describe(app))
        app.buttons["phoneImportUpload"].firstMatch.tap()
        XCTAssertTrue(waitLabel(element(app, "phoneImportResult"), contains: "2 added", timeout: 20), describe(app))
        app.buttons["phoneImportDone"].firstMatch.tap()
        sleep(1)
        // asked once: back on Contacts, no offer
        tab(app, "Mail")
        XCTAssertTrue(suggested(app, "pat", "pat@phone.example"), describe(app))
        tab(app, "Contacts")
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 3), describe(app))
    }
}

extension HearthUITests {
    /// 0.12.0: a pasted Outlook list (names with a comma, semicolons) goes as plain addresses; what is not an address is
    /// said under its line and Send waits.
    func test80_pastedOutlookListOffline() throws {
        let app = demo0110()
        let to = openCompose0110(app)
        to.tap()
        to.typeText("Gardner, Jeff <jeff@example.org>; Other, Ann <ann.other@example.org>;")
        let cc = app.textFields["ccField"].firstMatch
        cc.tap()
        cc.typeText("not an address")
        app.textFields["subjectField"].firstMatch.tap()
        app.textFields["subjectField"].firstMatch.typeText("Pasted list")
        // the line's words (iOS 18 reports a Label's identifier on an element without its text)
        let bad = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Not an address: not an address")).firstMatch
        XCTAssertTrue(bad.waitForExistence(timeout: 10), describe(app))
        XCTAssertFalse(element(app, "invalid-to").exists, "the pasted list reads whole: " + describe(app))
        XCTAssertFalse(app.buttons["sendButton"].isEnabled, describe(app))
        sleep(1)
        shot("800-outlook-list-and-a-bad-cc")
        cc.tap()
        erase(cc, 20)
        app.textFields["subjectField"].firstMatch.tap()
        XCTAssertTrue(waitGone(bad), describe(app))
        XCTAssertTrue(app.buttons["sendButton"].isEnabled, describe(app))
        app.buttons["sendButton"].tap()
        // the made-up suite refuses any entry that is not one plain address: the compose closes only when it went
        XCTAssertTrue(waitGone(app.textFields["toField"].firstMatch, timeout: 15), describe(app))
    }
}
