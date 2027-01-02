import XCTest

/// 0.9.0: archive by swipe with Undo and a refusal said, the swipe actions chosen in Settings, the images button's
/// words, and the suite's new fields (a suggestion asked for one message and saved into the calendar picked, an
/// upload whose name the suite numbers). test60-62 run with no suite (CI): the made-up suite with `-HearthDemo090`.
extension HearthUITests {
    func demoSuite090() -> XCUIApplication {
        let app = launch(reset: true, extra: ["-HearthDemoAccounts", "-HearthDemoAddressBook", "-HearthDemoSuite", "-HearthDemoPhoneContacts", "-HearthDemo090", "-HearthBarSeconds", "60"])
        XCTAssertTrue(element(app, "mailList").waitForExistence(timeout: 30), describe(app))
        return app
    }

    /// A swipe on a row: a full swipe acts at once; when it only shows the button, the button is tapped.
    func swipeAct(_ app: XCUIApplication, _ r: XCUIElement, right: Bool, button: String) {
        XCTAssertTrue(r.waitForExistence(timeout: 15), describe(app))
        if right { r.swipeRight() } else { r.swipeLeft() }
        let b = app.buttons[button].firstMatch
        if b.waitForExistence(timeout: 2) && b.isHittable { b.tap() }
        sleep(1)
    }

    func barSays(_ app: XCUIApplication, _ s: String, timeout: TimeInterval = 10) -> Bool {
        waitLabel(element(app, "mailBarText"), contains: s, timeout: timeout)
    }

    func choose(_ app: XCUIApplication, picker: String, _ option: String) {
        let p = element(app, picker)
        for _ in 0..<4 where !(p.exists && p.isHittable) { app.swipeUp() }
        XCTAssertTrue(p.waitForExistence(timeout: 10), describe(app))
        p.tap()
        let o = app.buttons[option].firstMatch
        XCTAssertTrue(o.waitForExistence(timeout: 5), describe(app))
        o.tap()
        sleep(1)
    }

    func test60_archiveSwipeAndUndoOffline() throws {
        let app = demoSuite090()
        // swipe right: archived at once, "Archived" with Undo
        swipeAct(app, row(app, "Quarterly numbers"), right: true, button: "archiveConfirm")
        XCTAssertTrue(waitGone(row(app, "Quarterly numbers")), describe(app))
        XCTAssertTrue(barSays(app, "Archived"), describe(app))
        shot("400-archived-undo")
        let undo = app.buttons["mailBarUndo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5), describe(app))
        undo.tap()
        XCTAssertTrue(row(app, "Quarterly numbers").waitForExistence(timeout: 10), describe(app))
        XCTAssertFalse(element(app, "mailBar").exists && app.buttons["mailBarUndo"].exists)
        shot("401-undone")
        // a move the suite refuses: back in the list, the suite's sentence said
        swipeAct(app, row(app, "Your order has shipped"), right: true, button: "archiveConfirm")
        XCTAssertTrue(barSays(app, "refused to move that message"), describe(app))
        XCTAssertTrue(row(app, "Your order has shipped").waitForExistence(timeout: 10), describe(app))
        XCTAssertTrue(textShown(app, "Put back as it was"), describe(app))
        shot("402-refused")
        app.buttons["mailBarClose"].firstMatch.tap()
        // swipe left: the Trash, with Undo
        swipeAct(app, row(app, "Minutes of the meeting"), right: false, button: "swipeTrash")
        XCTAssertTrue(waitGone(row(app, "Minutes of the meeting")), describe(app))
        XCTAssertTrue(barSays(app, "Moved to Trash"), describe(app))
        shot("403-trashed-undo")
        app.buttons["mailBarUndo"].firstMatch.tap()
        XCTAssertTrue(row(app, "Minutes of the meeting").waitForExistence(timeout: 10), describe(app))
    }

    func test61_swipeSettingsAndImagesWordsOffline() throws {
        let app = demoSuite090()
        tab(app, "Settings")
        XCTAssertTrue(element(app, "settingsModifyDomains").waitForExistence(timeout: 15), describe(app))
        for _ in 0..<5 where !(element(app, "swipeLeftPicker").exists && element(app, "swipeLeftPicker").isHittable) { app.swipeUp(); sleep(1) }
        XCTAssertTrue(waitLabel(element(app, "swipeRightPicker"), contains: "Archive", timeout: 15), describe(app))
        XCTAssertTrue(element(app, "swipeLeftPicker").label.contains("Trash"), element(app, "swipeLeftPicker").label)
        choose(app, picker: "swipeRightPicker", "Flag")
        choose(app, picker: "swipeLeftPicker", "Nothing")
        XCTAssertTrue(waitLabel(element(app, "swipeRightPicker"), contains: "Flag"), describe(app))
        shot("410-swipe-settings")
        tab(app, "Mail")
        // swipe right now shows Flag, not Archive
        let r = row(app, "Minutes of the meeting")
        XCTAssertTrue(r.waitForExistence(timeout: 15), describe(app))
        r.swipeRight()
        let flag = app.buttons["swipeFlag"].firstMatch
        XCTAssertFalse(app.buttons["archiveConfirm"].firstMatch.exists, describe(app))
        if flag.waitForExistence(timeout: 2) && flag.isHittable { flag.tap() }
        XCTAssertTrue(r.waitForExistence(timeout: 5), describe(app))   // still in the list
        // swipe left: nothing
        r.swipeLeft()
        sleep(1)
        XCTAssertFalse(app.buttons["swipeTrash"].firstMatch.exists, describe(app))
        shot("411-swipes-as-chosen")
        // (a row with no swipe action takes the simulator's quick swipe as a tap: the message may be open)
        if isPhone && messageOpen(app) { goBack(app) }
        XCTAssertTrue(r.waitForExistence(timeout: 5), describe(app))
        // the remote content bar's menu (0.10.0, Roundcube's words): "Always allow from <sender>"
        row(app, "Lunch on Friday?").tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 20), "subject: \(element(app, "messageSubject").label) " + describe(app))
        let menu = app.buttons["remoteAllowMenu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 15), describe(app))
        menu.tap()
        let always = menuItem(app, "remoteAllowAlways", "Always allow from sender2@example.net")
        XCTAssertTrue(always.waitForExistence(timeout: 5), describe(app))
        XCTAssertTrue(always.label.contains("Always allow from sender2@example.net"), always.label)
        shot("412-always-show-images")
    }

    func test62_suiteFieldsOffline() throws {
        let app = demoSuite090()
        // one message's suggestion, asked for it alone (the whole list is empty here): Edit calendar entry, saved
        // into the calendar picked
        longPress(row(app, "Lunch on Friday?"))
        menuItem(app, "createCalendarEntry", "Create calendar entry").tap()
        let title = app.textFields["eventTitleField"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15), describe(app))
        XCTAssertEqual(title.value as? String, "Lunch with Sender 2")
        XCTAssertTrue(app.navigationBars["Edit calendar entry"].exists, describe(app))
        choose(app, picker: "eventCalendarPicker", "Work")
        shot("420-suggestion-calendar-picked")
        app.buttons["saveEventButton"].firstMatch.tap()
        XCTAssertTrue(waitLabel(element(app, "toast"), contains: "Saved to Work"), describe(app))
        // Save to Drive twice: the suite numbers the second (on_conflict=rename)
        row(app, "Lunch on Friday?").tap()
        let one = app.buttons["attachmentToDrive-2"].firstMatch
        XCTAssertTrue(one.waitForExistence(timeout: 15), describe(app))
        for _ in 0..<3 where !one.isHittable { app.swipeUp() }
        one.tap()
        XCTAssertTrue(textShown(app, "menu.pdf is in Email Attachments."), describe(app))
        app.alerts.buttons["OK"].firstMatch.tap()
        sleep(1)
        one.tap()
        XCTAssertTrue(textShown(app, "menu (2).pdf is in Email Attachments."), describe(app))
        shot("421-renamed-by-the-suite")
        app.alerts.buttons["OK"].firstMatch.tap()
    }
}

// MARK: live (0.9.0), as the signed-in account: HEARTH_V9_A and HEARTH_V9_B name two messages in its INBOX (A is
// archived, put back by Undo, archived again; B is trashed and put back); HEARTH_V8_SUBJECT the HTML message whose
// inline image is marked as an attachment (the suite calls it inline since hearthd 0.124.0) and whose PDF is saved
// to the drive twice (the suite numbers the second).
extension HearthUITests {
    func test65_archiveUndoAndSuiteFieldsLive() throws {
        let app = launch()
        try requireSignedIn(app)
        guard let a = env["HEARTH_V9_A"], let b = env["HEARTH_V9_B"], !a.isEmpty, !b.isEmpty else { throw XCTSkip("no HEARTH_V9_A/B") }
        tab(app, "Mail")
        app.descendants(matching: .any)["mailList"].firstMatch.swipeDown()
        sleep(3)
        waitForRows(app, [a, b])
        // archive by swipe, Undo, archive again
        swipeAct(app, row(app, a), right: true, button: "archiveConfirm")
        XCTAssertTrue(waitGone(row(app, a)), describe(app))
        XCTAssertTrue(barSays(app, "Archived", timeout: 20), describe(app))
        print("V9-PROOF archive-bar=\(element(app, "mailBarText").label) undo=\(app.buttons["mailBarUndo"].exists)")
        shot("500-live-archived")
        app.buttons["mailBarUndo"].firstMatch.tap()
        XCTAssertTrue(row(app, a).waitForExistence(timeout: 20), describe(app))
        print("V9-PROOF undo-back=\(row(app, a).exists) notice=\(app.descendants(matching: .any)["mailNotice"].exists)")
        shot("501-live-undone")
        sleep(2)
        swipeAct(app, row(app, a), right: true, button: "archiveConfirm")
        XCTAssertTrue(waitGone(row(app, a)), describe(app))
        XCTAssertTrue(barSays(app, "Archived", timeout: 20), describe(app))
        app.buttons["mailBarClose"].firstMatch.tap()
        // a refresh does not bring it back
        app.descendants(matching: .any)["mailList"].firstMatch.swipeDown()
        sleep(4)
        print("V9-PROOF after-refresh-archived-row=\(row(app, a).exists)")
        XCTAssertFalse(row(app, a).exists, describe(app))
        // the Trash by swipe left, Undo
        swipeAct(app, row(app, b), right: false, button: "swipeTrash")
        XCTAssertTrue(waitGone(row(app, b)), describe(app))
        XCTAssertTrue(barSays(app, "Moved to Trash", timeout: 20), describe(app))
        print("V9-PROOF trash-bar=\(element(app, "mailBarText").label)")
        shot("502-live-trashed")
        app.buttons["mailBarUndo"].firstMatch.tap()
        XCTAssertTrue(row(app, b).waitForExistence(timeout: 20), describe(app))
        print("V9-PROOF trash-undo-back=\(row(app, b).exists)")
        // the HTML message: the inline image (marked attachment) not a file; the images button's words
        if let subj = env["HEARTH_V8_SUBJECT"], !subj.isEmpty {
            row(app, subj).tap()
            XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 20), describe(app))
            sleep(2)
            let atts = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'attachmentToDrive-'"))
            print("V9-PROOF attachments=\(atts.count) shot-png-listed=\(app.staticTexts["shot.png"].exists)")
            XCTAssertFalse(app.staticTexts["shot.png"].exists, describe(app))
            let always = app.buttons["alwaysImagesButton"].firstMatch
            if always.exists { print("V9-PROOF always=\(always.label)") }
            shot("503-live-html")
            // Save to Drive twice: the suite names the second
            let pdf = atts.element(boundBy: max(atts.count - 1, 0))
            for _ in 0..<3 where !pdf.isHittable { app.swipeUp() }
            for n in 1...2 {
                pdf.tap()
                let ok = app.alerts.buttons["OK"].firstMatch
                XCTAssertTrue(ok.waitForExistence(timeout: 40), describe(app))
                print("V9-PROOF saved\(n)=\(app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "))")
                shot("50\(3 + n)-live-saved-\(n)")
                ok.tap()
                sleep(1)
            }
        }
    }
}

extension HearthUITests {
    /// Live, iPhone: in the Trash a swipe left shows "Delete for good" and does nothing by itself (no full swipe).
    func test66_trashSwipeAsksLive() throws {
        let app = launch()
        try requireSignedIn(app)
        guard isPhone, let subj = env["HEARTH_V9_TRASHED"], !subj.isEmpty else { throw XCTSkip("iPhone with HEARTH_V9_TRASHED only") }
        tab(app, "Mail")
        app.buttons["folderMenu"].firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Trash'")).firstMatch.tap()
        let r = row(app, subj)
        XCTAssertTrue(r.waitForExistence(timeout: 20), describe(app))
        r.swipeLeft()
        sleep(2)
        let b = app.buttons["swipeTrash"].firstMatch
        print("V9-PROOF trash-swipe-button=\(b.exists ? b.label : "-") row-still-there=\(r.exists)")
        shot("510-live-trash-asks")
        XCTAssertTrue(r.exists, describe(app))
        XCTAssertTrue(b.exists && b.label.contains("Delete for good"), describe(app))
    }
}
