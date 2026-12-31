import XCTest

/// Contacts and Calendar (0.6.0). test30 runs with no suite (CI): a made-up account's copy (`-HearthDemoAddressBook`).
/// test31 and test32 run against the live suite as the signed-in account (test01 first), make what they test with
/// names carrying the run's stamp and remove it again.
extension HearthUITests {
    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    func waitGone(_ e: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let p = NSPredicate(format: "exists == false")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: e)], timeout: w(timeout)) == .completed
    }

    /// Back from a pushed page (the navigation bar's first button), on an iPhone; an iPad shows the page beside the list.
    func back(_ app: XCUIApplication) {
        guard UIDevice.current.userInterfaceIdiom != .pad else { return }
        let b = app.navigationBars.buttons.element(boundBy: 0)
        if b.exists { b.tap() }
    }

    /// A row added to the contact form (Add email, Add phone) and typed into; the button may sit under the keyboard (an
    /// iPad's sheet): the form is brought up and the button tried again.
    func addRow(_ app: XCUIApplication, _ button: String, field: String, text: String) {
        let f = app.textFields[field]
        for _ in 0..<3 {
            let b = app.buttons[button]
            if b.exists && b.isHittable { b.tap() }
            if f.waitForExistence(timeout: 3) { break }
            app.swipeUp()
        }
        if !f.exists { shot("fail-row-\(button)") }
        XCTAssertTrue(f.exists, describe(app))
        f.tap(); f.typeText(text)
    }

    func clearSearch(_ app: XCUIApplication) {
        for name in ["Cancel", "Close"] {
            let b = app.buttons[name].firstMatch
            if b.exists { b.tap(); return }
        }
        let clear = app.searchFields.firstMatch.buttons.firstMatch
        if clear.exists { clear.tap() }
    }

    func mode(_ app: XCUIApplication, _ name: String) {
        let seg = app.segmentedControls["calendarMode"].buttons[name]
        XCTAssertTrue(seg.waitForExistence(timeout: 10), describe(app))
        seg.tap()
    }

    // MARK: offline

    func test30_contactsAndCalendarOffline() throws {
        let app = launch(reset: true, offline: true, extra: ["-HearthDemoAccounts", "-HearthDemoAddressBook"])
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: 30), describe(app))

        // Contacts: Favorites, the letters, the index down the side
        tab(app, "Contacts")
        let ann = element(app, "contact-Ann Other")
        if !ann.waitForExistence(timeout: 15) { shot("fail-90-contacts") }
        XCTAssertTrue(ann.exists, describe(app))
        // iOS 18 reports the section header in capitals ("FAVORITES")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Favorites'")).firstMatch.exists, describe(app))
        XCTAssertTrue(element(app, "index-S").exists, "the section index\n\(describe(app))")
        sleep(1)
        shot("90-contacts-list")
        // the index jumps to a letter far down
        element(app, "index-V").tap()
        XCTAssertTrue(element(app, "contact-Vera Wolf").waitForExistence(timeout: 5))
        // search filters as one types
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap(); field.typeText("carla")
        XCTAssertTrue(element(app, "contact-Carla Diaz").waitForExistence(timeout: 5))
        XCTAssertTrue(waitGone(element(app, "contact-Bob Builder"), timeout: 5), describe(app))
        shot("91-contacts-search")
        clearSearch(app)
        let indexB = element(app, "index-B")
        XCTAssertTrue(indexB.waitForExistence(timeout: 5), describe(app))
        indexB.tap()
        XCTAssertTrue(element(app, "contact-Bob Builder").waitForExistence(timeout: 5), describe(app))
        element(app, "index-★").tap()   // back to the top: Ann's first row is the Favorites one

        // a card: the fields, a tap on the email opens a message to it
        element(app, "contact-Ann Other").tap()
        let name = app.staticTexts["contactName"].firstMatch
        if !name.waitForExistence(timeout: 10) { shot("fail-92-card") }
        XCTAssertTrue(name.exists, describe(app))
        XCTAssertEqual(name.label, "Ann Other")
        XCTAssertTrue(element(app, "email-ann@example.net").exists)
        XCTAssertTrue(element(app, "tel-+1 555 0100").exists)
        XCTAssertTrue(element(app, "birthday").exists)
        sleep(1)
        shot("92-contact-card")
        element(app, "email-ann@example.net").tap()
        let to = app.textFields["toField"]
        XCTAssertTrue(to.waitForExistence(timeout: 10), describe(app))
        XCTAssertEqual(to.value as? String, "ann@example.net")
        shot("93-contact-mail-compose")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(waitGone(to))
        back(app)

        // a new card while offline: shown at once, waiting to be sent
        let new = app.buttons["newContactButton"].firstMatch
        XCTAssertTrue(new.waitForExistence(timeout: 10), describe(app))
        new.tap()
        let given = app.textFields["givenField"]
        XCTAssertTrue(given.waitForExistence(timeout: 10))
        given.tap(); given.typeText("Zed")
        app.textFields["familyField"].tap(); app.textFields["familyField"].typeText("Offline")
        app.buttons["addEmail"].tap()
        let email = app.textFields["emailField-0"]
        if !email.waitForExistence(timeout: 5) {
            // the button sat under the keyboard (an iPad's sheet): bring it up and try again
            app.swipeUp()
            app.buttons["addEmail"].tap()
        }
        if !email.waitForExistence(timeout: 5) { shot("fail-94-email") }
        XCTAssertTrue(email.exists, describe(app))
        email.tap(); email.typeText("zed@example.net")
        shot("94-contact-new")
        app.buttons["saveContactButton"].tap()
        XCTAssertTrue(waitGone(given, timeout: 10), describe(app))
        element(app, "index-Z").tap()
        if !element(app, "contact-Zed Offline").waitForExistence(timeout: 10) { shot("fail-95-zed") }
        XCTAssertTrue(element(app, "contact-Zed Offline").exists, describe(app))
        for _ in 0..<4 { element(app, "contactsList").swipeDown() }
        XCTAssertTrue(element(app, "contactsWaiting").waitForExistence(timeout: 5), describe(app))
        sleep(1)
        shot("95-contacts-offline-waiting")

        // Calendar: the agenda, an event, the day, the week, the month, a calendar switched off
        tab(app, "Calendar")
        XCTAssertTrue(app.segmentedControls["calendarMode"].waitForExistence(timeout: 15), describe(app))
        mode(app, "Agenda")
        let dentist = element(app, "event-Dentist")
        XCTAssertTrue(dentist.waitForExistence(timeout: 10), describe(app))
        XCTAssertTrue(element(app, "event-Holiday").exists, describe(app))
        sleep(1)
        shot("96-calendar-agenda")
        dentist.tap()
        let title = app.staticTexts["eventTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), describe(app))
        XCTAssertEqual(title.label, "Dentist")
        XCTAssertTrue(element(app, "eventLocation").exists)
        shot("97-calendar-event")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        mode(app, "Day")
        XCTAssertTrue(element(app, "event-Team standup").waitForExistence(timeout: 10), describe(app))
        XCTAssertTrue(element(app, "event-Design review").exists, "overlapping events side by side")
        sleep(1)
        shot("98-calendar-day")
        mode(app, "Week")
        XCTAssertTrue(element(app, "timeGrid").waitForExistence(timeout: 10))
        sleep(1)
        shot("99-calendar-week")
        mode(app, "Month")
        XCTAssertTrue(element(app, "calendarTitle").waitForExistence(timeout: 10))
        sleep(1)
        shot("100-calendar-month")
        // Work off: its events go
        mode(app, "Agenda")
        XCTAssertTrue(element(app, "event-Team standup").waitForExistence(timeout: 10))
        app.buttons["calendarsMenu"].firstMatch.tap()
        // a menu's items carry their labels, not identifiers
        let work = app.buttons["Work"].firstMatch
        XCTAssertTrue(work.waitForExistence(timeout: 5), describe(app))
        work.tap()
        XCTAssertTrue(waitGone(element(app, "event-Team standup")), describe(app))
        XCTAssertTrue(element(app, "event-Dentist").exists)
        shot("101-calendar-work-off")
    }

    // MARK: live (the signed-in account; test01 first)

    func test31_contactsLive() throws {
        let app = launch()
        try requireSignedIn(app)
        let s = stamp
        let first = "iOS", last = "Contact \(s)"
        tab(app, "Contacts")
        let new = app.buttons["newContactButton"].firstMatch
        XCTAssertTrue(new.waitForExistence(timeout: 20), describe(app))
        // make one
        new.tap()
        let given = app.textFields["givenField"]
        XCTAssertTrue(given.waitForExistence(timeout: 10))
        given.tap(); given.typeText(first)
        app.textFields["familyField"].tap(); app.textFields["familyField"].typeText(last)
        addRow(app, "addEmail", field: "emailField-0", text: "ios-contact-\(s)@example.org")
        addRow(app, "addPhone", field: "telField-0", text: "5550142")
        app.swipeUp()
        if app.buttons["addAddress"].waitForExistence(timeout: 3) {
            app.buttons["addAddress"].tap()
            let street = app.textFields["streetField-0"]
            if street.waitForExistence(timeout: 3) { street.tap(); street.typeText("1 Infinite Loop") }
            let city = app.textFields["cityField-0"]
            if city.exists { city.tap(); city.typeText("Cupertino") }
        }
        shot("110-live-contact-new")
        app.buttons["saveContactButton"].tap()
        XCTAssertTrue(waitGone(given, timeout: 20), describe(app))
        // in the list, from the suite (no "waiting" line once sent)
        let rowId = "contact-\(first) \(last)"
        let field = app.searchFields.firstMatch
        if field.waitForExistence(timeout: 5) { field.tap(); field.typeText(s) }
        let row = element(app, rowId)
        XCTAssertTrue(row.waitForExistence(timeout: 20), describe(app))
        XCTAssertFalse(element(app, "contactsWaiting").exists, "the new card is still waiting to be sent")
        shot("111-live-contact-in-list")
        row.tap()
        let name = app.staticTexts["contactName"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 15), describe(app))
        XCTAssertTrue(element(app, "email-ios-contact-\(s)@example.org").waitForExistence(timeout: 10), describe(app))
        // edit: the company
        app.buttons["editContactButton"].firstMatch.tap()
        let org = app.textFields["orgField"]
        XCTAssertTrue(org.waitForExistence(timeout: 10))
        org.tap(); org.typeText("Hearth Test Co")
        app.buttons["saveContactButton"].tap()
        XCTAssertTrue(waitGone(org, timeout: 20), describe(app))
        XCTAssertTrue(app.staticTexts["Hearth Test Co"].firstMatch.waitForExistence(timeout: 20), describe(app))
        // a favorite
        app.buttons["contactStarButton"].firstMatch.tap()
        let starred = NSPredicate(format: "label == 'Unfavorite'")
        expectation(for: starred, evaluatedWith: app.buttons["contactStarButton"].firstMatch)
        waitForExpectations(timeout: 20)
        sleep(1)
        shot("112-live-contact-card")
        // to the trash, back, and to the trash again (the cleanup: the suite's trash keeps it for its days)
        deleteContact(app)
        if UIDevice.current.userInterfaceIdiom != .pad { XCTAssertTrue(waitGone(name, timeout: 15)) }
        XCTAssertTrue(waitGone(element(app, rowId), timeout: 20), describe(app))
        clearSearch(app)
        app.buttons["contactsFilterMenu"].firstMatch.tap()
        app.buttons["contactsTrashButton"].firstMatch.tap()
        let restore = app.buttons["restore-\(first) \(last)"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 20), describe(app))
        shot("113-live-contact-trash")
        restore.tap()
        XCTAssertTrue(waitGone(restore, timeout: 20))
        app.buttons["Done"].firstMatch.tap()
        let f2 = app.searchFields.firstMatch
        if f2.waitForExistence(timeout: 5) { f2.tap(); f2.typeText(s) }
        XCTAssertTrue(element(app, rowId).waitForExistence(timeout: 20), "restored\n\(describe(app))")
        element(app, rowId).tap()
        XCTAssertTrue(app.staticTexts["contactName"].firstMatch.waitForExistence(timeout: 15))
        deleteContact(app)
        XCTAssertTrue(waitGone(element(app, rowId), timeout: 20), describe(app))
        print("LIVE-PROOF contacts: made, listed, edited, starred, trashed, restored, trashed (\(first) \(last))")
    }

    /// A secondary action of the navigation bar: in the bar, or in its overflow menu ("More"), where a menu's item carries
    /// its label, not its identifier.
    func barAction(_ app: XCUIApplication, id: String, label: String) {
        let byId = app.buttons[id].firstMatch
        if byId.waitForExistence(timeout: 2) { byId.tap(); return }
        let overflow = app.navigationBars.buttons["More"].firstMatch
        if overflow.exists { overflow.tap() }
        let item = byId.exists ? byId : app.buttons[label].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), describe(app))
        item.tap()
    }

    func deleteContact(_ app: XCUIApplication) {
        barAction(app, id: "deleteContactButton", label: "Delete")
        let confirm = app.buttons["confirmDeleteContact"].firstMatch
        let byLabel = app.buttons["Move to Trash"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5) || byLabel.exists, describe(app))
        (confirm.exists ? confirm : byLabel).tap()
    }

    func eventAction(_ app: XCUIApplication, _ id: String) {
        barAction(app, id: id, label: "Delete")
    }

    func test32_calendarLive() throws {
        let app = launch()
        try requireSignedIn(app)
        let s = stamp
        tab(app, "Calendar")
        XCTAssertTrue(app.segmentedControls["calendarMode"].waitForExistence(timeout: 20), describe(app))
        // an account with no calendar yet makes one
        let make = app.buttons["makeCalendarButton"]
        if make.waitForExistence(timeout: 5) {
            make.tap()
            // the alert keeps its default name ("Calendar")
            let n = app.alerts.textFields.firstMatch
            XCTAssertTrue(n.waitForExistence(timeout: 5), describe(app))
            app.alerts.buttons["Make"].tap()
            XCTAssertTrue(waitGone(make, timeout: 20), describe(app))
        }
        app.buttons["calendarToday"].tap()
        // a single event today
        let one = "iOS Event \(s)"
        let add = app.buttons["newEventButton"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 20), describe(app))
        add.tap()
        let t = app.textFields["eventTitleField"]
        XCTAssertTrue(t.waitForExistence(timeout: 10))
        t.tap(); t.typeText(one)
        app.textFields["eventLocationField"].tap(); app.textFields["eventLocationField"].typeText("Room 1")
        shot("120-live-event-new")
        app.buttons["saveEventButton"].tap()
        XCTAssertTrue(waitGone(t, timeout: 20), describe(app))
        mode(app, "Day")
        let ev = element(app, "event-\(one)")
        XCTAssertTrue(ev.waitForExistence(timeout: 20), describe(app))
        sleep(1)
        shot("121-live-event-day")
        ev.tap()
        XCTAssertTrue(app.staticTexts["eventTitle"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts["eventTitle"].label, one)
        // change the title
        app.buttons["editEventButton"].tap()
        let t2 = app.textFields["eventTitleField"]
        XCTAssertTrue(t2.waitForExistence(timeout: 10))
        t2.tap(); t2.typeText(" edited")
        app.buttons["saveEventButton"].tap()
        XCTAssertTrue(waitGone(t2, timeout: 20), describe(app))
        let edited = NSPredicate(format: "label == %@", "\(one) edited")
        expectation(for: edited, evaluatedWith: app.staticTexts["eventTitle"]); waitForExpectations(timeout: 20)
        shot("122-live-event-edited")
        eventAction(app, "deleteEventButton")
        let confirm = app.buttons["confirmDeleteEvent"].firstMatch
        let confirmLabel = app.sheets.buttons["Delete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5) || confirmLabel.exists, describe(app))
        (confirm.exists ? confirm : confirmLabel).tap()
        XCTAssertTrue(waitGone(element(app, "event-\(one) edited"), timeout: 20), describe(app))

        // a weekly series: one occurrence changed on its own, one deleted on its own, then the series
        let weekly = "iOS Weekly \(s)"
        app.buttons["newEventButton"].firstMatch.tap()
        let t3 = app.textFields["eventTitleField"]
        XCTAssertTrue(t3.waitForExistence(timeout: 10))
        t3.tap(); t3.typeText(weekly)
        // the picker may sit under the keyboard (an iPad's sheet)
        let hide = app.buttons["Hide keyboard"].firstMatch
        if hide.exists { hide.tap() } else if app.keyboards.count > 0 { app.swipeUp() }
        let rep = element(app, "eventRepeatPicker")   // a button on an iPhone, a pop-up button on an iPad
        let repByLabel = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Repeat'")).firstMatch
        if rep.waitForExistence(timeout: 3) { rep.tap() }
        else if repByLabel.exists { repByLabel.tap() }
        else { app.staticTexts["Never"].firstMatch.tap() }
        let everyWeek = app.buttons["Every week"].firstMatch
        if !everyWeek.waitForExistence(timeout: 3) {
            // an iPad's form: the picker's value at the row's end opens its menu
            let label = app.staticTexts["Repeat"].firstMatch
            if label.exists { label.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 470, dy: 0)).tap() }
        }
        if !everyWeek.waitForExistence(timeout: 5) { shot("fail-123-repeat") }
        XCTAssertTrue(everyWeek.exists, describe(app))
        everyWeek.tap()
        app.buttons["saveEventButton"].tap()
        XCTAssertTrue(waitGone(t3, timeout: 20), describe(app))
        mode(app, "Agenda")
        let rows = app.descendants(matching: .any).matching(identifier: "event-\(weekly)")
        let enough = NSPredicate(format: "count >= 3")
        expectation(for: enough, evaluatedWith: rows); waitForExpectations(timeout: 30)
        sleep(1)
        shot("123-live-weekly-agenda")
        // the second occurrence: this event only
        rows.element(boundBy: 1).tap()
        XCTAssertTrue(app.staticTexts["eventTitle"].waitForExistence(timeout: 15))
        XCTAssertTrue(element(app, "eventRepeat").exists, describe(app))
        app.buttons["editEventButton"].tap()
        let onlyOne = app.buttons["scopeOne"].firstMatch
        let onlyOneLabel = app.buttons["This event only"].firstMatch
        XCTAssertTrue(onlyOne.waitForExistence(timeout: 5) || onlyOneLabel.exists, describe(app))
        (onlyOne.exists ? onlyOne : onlyOneLabel).tap()
        let t4 = app.textFields["eventTitleField"]
        XCTAssertTrue(t4.waitForExistence(timeout: 15), describe(app))
        t4.tap(); t4.typeText(" moved")
        app.buttons["saveEventButton"].tap()
        XCTAssertTrue(waitGone(t4, timeout: 20), describe(app))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element(app, "event-\(weekly) moved").waitForExistence(timeout: 20), describe(app))
        // the list is lazy: only the rows on screen are counted
        let left = app.descendants(matching: .any).matching(identifier: "event-\(weekly)")
        XCTAssertGreaterThanOrEqual(left.count, 1, "the rest of the series stays")
        shot("124-live-weekly-one-changed")
        // the third occurrence: deleted on its own
        let before = left.count
        left.element(boundBy: max(0, left.count - 1)).tap()
        XCTAssertTrue(app.staticTexts["eventTitle"].waitForExistence(timeout: 15))
        eventAction(app, "deleteEventButton")
        let delOne = app.buttons["deleteOne"].firstMatch
        let delOneLabel = app.buttons["Delete this event only"].firstMatch
        XCTAssertTrue(delOne.waitForExistence(timeout: 5) || delOneLabel.exists, describe(app)); (delOne.exists ? delOne : delOneLabel).tap()
        _ = before
        XCTAssertTrue(waitGone(app.staticTexts["eventTitle"], timeout: 20), describe(app))
        XCTAssertTrue(element(app, "event-\(weekly) moved").waitForExistence(timeout: 20), "the changed one stays")
        XCTAssertTrue(element(app, "event-\(weekly)").waitForExistence(timeout: 20), "the rest of the series stays")
        shot("125-live-weekly-one-deleted")
        // the whole series
        app.descendants(matching: .any).matching(identifier: "event-\(weekly)").element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["eventTitle"].waitForExistence(timeout: 15))
        eventAction(app, "deleteEventButton")
        let delAll = app.buttons["deleteAll"].firstMatch
        let delAllLabel = app.buttons["Delete all events in the series"].firstMatch
        XCTAssertTrue(delAll.waitForExistence(timeout: 5) || delAllLabel.exists, describe(app)); (delAll.exists ? delAll : delAllLabel).tap()
        XCTAssertTrue(waitGone(element(app, "event-\(weekly)"), timeout: 20), describe(app))
        XCTAssertTrue(waitGone(element(app, "event-\(weekly) moved"), timeout: 20), "the override goes with its series")
        shot("126-live-weekly-gone")
        print("LIVE-PROOF calendar: event made/edited/deleted; weekly series: one occurrence changed, one deleted, series deleted (\(s))")
    }
}
